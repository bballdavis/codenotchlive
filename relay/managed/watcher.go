package main

import (
	"context"
	"crypto/rand"
	"errors"
	"io"
	"log"
	"net/http"
	"sync"
	"time"
)

const (
	pushInterval  = 20 * time.Second // how often the relay reads each Mac with a Live Activity on it
	pushHeartbeat = time.Minute      // an unchanged activity still gets a low-priority push this often, so the time it shows stays current
	pushStale     = 5 * time.Minute  // a push keeps the activity current this long; the card shows the reading's age past it
	urgentGap     = 5 * time.Minute  // at most one high-priority push per activity this often
	refusalPause  = 5 * time.Minute  // after APNs refuses a push, that phone waits this long
	activityLife  = 8 * time.Hour    // iOS ends a Live Activity after eight hours
)

var errMacSlots = errors.New("relay is busy")

// Pusher keeps registered Live Activities current while their phones are
// locked: it reads each Mac every 20 seconds, pushes what changed, and
// otherwise moves the time the activity shows on once a minute.
type Pusher struct {
	app    *App
	kick   chan string
	now    func() time.Time
	random io.Reader
	// fetch reads a Mac's snapshot; tests replace it.
	fetch func(context.Context, Mac) ([]byte, error)

	mu          sync.Mutex
	client      *APNs
	fingerprint [32]byte
	phones      map[string]*pushState
}

// pushState is the relay's memory of what it last sent one phone. It lives in
// memory only: after a restart, every activity simply gets a fresh push.
type pushState struct {
	token   string
	digest  [32]byte
	sent    time.Time
	urgent  time.Time
	backoff time.Time
}

func newPusher(app *App) *Pusher {
	return &Pusher{app: app, kick: make(chan string, 16), now: time.Now, random: rand.Reader,
		phones: map[string]*pushState{},
		fetch:  func(ctx context.Context, mac Mac) ([]byte, error) { return app.Mac.snapshot(ctx, mac, false) }}
}

func (p *Pusher) run(ctx context.Context) {
	ticker := time.NewTicker(pushInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			p.tick(ctx, "")
		case id := <-p.kick:
			p.tick(ctx, id)
		}
	}
}

// wake pushes to one phone now, after it registers or changes its settings.
func (p *Pusher) wake(phoneID string) {
	select {
	case p.kick <- phoneID:
	default: // a tick is already due; it covers this phone too
	}
}

func (p *Pusher) apns(settings PushSettings) (*APNs, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if fingerprint := settings.fingerprint(); p.client == nil || fingerprint != p.fingerprint {
		client, err := p.app.makeAPNs(settings)
		if err != nil {
			return nil, err
		}
		p.client, p.fingerprint = client, fingerprint
	}
	return p.client, nil
}

// tick reads each Mac that has a phone with a registered Live Activity and
// pushes to those phones. With only set, it handles just that phone.
func (p *Pusher) tick(ctx context.Context, only string) {
	records := p.app.Store.view()
	now := p.now()
	byMac := map[string][]Phone{}
	for id, phone := range records.Phones {
		if !phone.Activity.registered() {
			continue
		}
		if now.Sub(phone.Activity.StartedAt) > activityLife {
			_ = p.app.Store.clearActivity(id, phone.Activity.Token)
			continue
		}
		if _, ok := records.Macs[phone.MacID]; ok && (only == "" || id == only) {
			byMac[phone.MacID] = append(byMac[phone.MacID], phone)
		}
	}
	p.forget(records)
	if !records.Push.active() || len(byMac) == 0 {
		return
	}
	client, err := p.apns(records.Push)
	if err != nil {
		log.Print("live activity push: ", err)
		return
	}
	for macID, phones := range byMac {
		snapshot, err := p.read(ctx, records.Macs[macID])
		if err != nil {
			// No push: the activity goes stale on its own at its stale date.
			continue
		}
		// Reading the Mac takes a while. A phone or Mac revoked meanwhile, a
		// registration replaced, or push switched off gets nothing from it.
		latest := p.app.Store.view()
		if _, ok := latest.Macs[macID]; !ok || !latest.Push.active() {
			continue
		}
		for _, phone := range phones {
			current, ok := latest.Phones[phone.ID]
			if !ok || current.MacID != macID || current.Activity.Token != phone.Activity.Token {
				continue
			}
			p.push(ctx, client, snapshot, current, now, only != "")
		}
	}
}

// forget drops what the relay remembers about phones that no longer have a
// registered activity.
func (p *Pusher) forget(records Records) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for id := range p.phones {
		if phone, ok := records.Phones[id]; !ok || !phone.Activity.registered() {
			delete(p.phones, id)
		}
	}
}

func (p *Pusher) state(phoneID, token string) *pushState {
	p.mu.Lock()
	defer p.mu.Unlock()
	state := p.phones[phoneID]
	if state == nil || state.token != token {
		state = &pushState{token: token}
		p.phones[phoneID] = state
	}
	return state
}

// read fetches a Mac's current snapshot without asking it to refresh its
// providers. It never waits for an upstream slot: a busy relay skips a tick.
func (p *Pusher) read(ctx context.Context, mac Mac) (usageSnapshot, error) {
	select {
	case p.app.upstreamSlots <- struct{}{}:
		defer func() { <-p.app.upstreamSlots }()
	default:
		return usageSnapshot{}, errMacSlots
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	data, err := p.fetch(ctx, mac)
	if err != nil {
		return usageSnapshot{}, err
	}
	snapshot, err := parseSnapshot(data)
	if err == nil {
		p.app.touchMac(mac)
	}
	return snapshot, err
}

func (p *Pusher) push(ctx context.Context, client *APNs, snapshot usageSnapshot, phone Phone, now time.Time, forced bool) {
	activity := phone.Activity
	state := p.state(phone.ID, activity.Token)
	if now.Before(state.backoff) {
		return
	}
	stale := now.Add(pushStale)
	body, digest, err := buildPush(snapshot, activity, now, stale, p.random)
	if err != nil {
		log.Printf("live activity push for phone %s: %v", phone.ID, err)
		return
	}
	changed := digest != state.digest
	if !forced && !changed && now.Sub(state.sent) < pushHeartbeat {
		return
	}
	// High priority shows a change at once but spends the activity's budget,
	// so it is kept for changes and rationed. Heartbeats only move the time
	// shown and the stale date, at low priority, which iOS doesn't ration.
	priority := 5
	if changed && now.Sub(state.urgent) >= urgentGap {
		priority = 10
	}
	result, err := client.send(ctx, activity.Environment, activity.Token, body, priority, stale)
	if err == nil && result.Status == http.StatusBadRequest && result.Reason == "BadDeviceToken" {
		// The token belongs to the other environment: a Release build run from
		// Xcode, or a Debug build signed for distribution.
		other := map[string]string{"sandbox": "production", "production": "sandbox"}[activity.Environment]
		if result, err = client.send(ctx, other, activity.Token, body, priority, stale); err == nil && result.Status == http.StatusOK {
			_ = p.app.Store.setEnvironment(phone.ID, activity.Token, other)
		}
	}
	switch {
	case err != nil:
		log.Printf("live activity push for phone %s: %v", phone.ID, err)
	case result.Status == http.StatusOK:
		if state.sent.IsZero() {
			log.Printf("live activity push for phone %s: APNs accepted the first push", phone.ID)
		}
		state.digest, state.sent = digest, now
		if priority == 10 {
			state.urgent = now
		}
	case result.Status == http.StatusGone || (result.Status == http.StatusBadRequest && result.Reason == "BadDeviceToken"):
		// The activity ended, or the token is no good in either environment.
		log.Printf("live activity push for phone %s: APNs %s, forgetting the activity", phone.ID, result)
		_ = p.app.Store.clearActivity(phone.ID, activity.Token)
	default:
		// Throttling, or a refusal that would only repeat every minute: a key
		// Apple won't take for this environment, or an outage. Pausing keeps
		// one phone from spending the provider token's renewals for the rest.
		log.Printf("live activity push for phone %s: APNs %s, pausing for 5 minutes", phone.ID, result)
		state.backoff = now.Add(refusalPause)
	}
}
