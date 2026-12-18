package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"io"
	"math/big"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

var updateVectors = flag.Bool("update", false, "rewrite testdata/activity-seal-vectors.json")

const vectorPath = "testdata/activity-seal-vectors.json"

type sealVector struct {
	Name           string  `json:"name"`
	IslandTrailing string  `json:"islandTrailing"`
	PinnedID       *string `json:"pinnedId"`
	Background     string  `json:"background"`
	Plaintext      string  `json:"plaintext"`
	Sealed         string  `json:"sealed"`
}

type sealVectors struct {
	Note  string       `json:"note"`
	Key   string       `json:"key"`
	Cases []sealVector `json:"cases"`
}

func fixtureSnapshot(t *testing.T) usageSnapshot {
	t.Helper()
	data, err := os.ReadFile("testdata/activity-snapshot.json")
	if err != nil {
		t.Fatal(err)
	}
	snapshot, err := parseSnapshot(data)
	if err != nil {
		t.Fatal(err)
	}
	return snapshot
}

func vectorKey() []byte {
	key := make([]byte, 32)
	for i := range key {
		key[i] = byte(i + 1)
	}
	return key
}

// The vectors are the contract with the iPhone: CompanionTests opens each
// sealed payload with the same key and checks the Live Activity it builds
// matches the one built from the full fixture snapshot.
func TestSealVectors(t *testing.T) {
	snapshot := fixtureSnapshot(t)
	key := vectorKey()
	codex := "codex"
	cases := []sealVector{
		{Name: "defaults", IslandTrailing: "secondRing", Background: "backdrop"},
		{Name: "pinned percentage on glass", IslandTrailing: "percentage", PinnedID: &codex, Background: "glass"},
	}
	for i, c := range cases {
		activity := LiveActivity{Key: key, IslandTrailing: c.IslandTrailing, Background: c.Background}
		if c.PinnedID != nil {
			activity.PinnedID = *c.PinnedID
		}
		providers := make([]map[string]json.RawMessage, len(snapshot.Providers))
		for j, provider := range snapshot.Providers {
			providers[j] = slimProvider(provider)
		}
		plaintext, err := json.Marshal(newActivityPayload(snapshot, providers, activity))
		if err != nil {
			t.Fatal(err)
		}
		for _, banned := range []string{"tokenHistory", "projects", "customIcon", "account", "Live Activity push",
			"credits", "fable", "monthly", "summary", "headlinePace", "weeklyPace", "paceSummary"} {
			if bytes.Contains(plaintext, []byte(banned)) {
				t.Fatalf("the slim snapshot still carries %q", banned)
			}
		}
		cases[i].Plaintext = string(plaintext)
		sealed, err := sealActivity(key, plaintext, bytes.NewReader(bytes.Repeat([]byte{byte(i + 7)}, 12)))
		if err != nil {
			t.Fatal(err)
		}
		cases[i].Sealed = base64.StdEncoding.EncodeToString(sealed)
		if (len(sealed)-1-12-16)%sealBlock != 0 {
			t.Fatalf("sealed body of %d bytes is not padded to %d", len(sealed), sealBlock)
		}
		opened, err := openActivity(key, sealed)
		if err != nil || !bytes.Equal(opened, plaintext) {
			t.Fatalf("sealed payload did not open to its plaintext: %v", err)
		}
		tampered := bytes.Clone(sealed)
		tampered[len(tampered)-1] ^= 1
		if _, err := openActivity(key, tampered); err == nil {
			t.Fatal("a tampered seal opened")
		}
	}
	if *updateVectors {
		data, _ := json.MarshalIndent(sealVectors{
			Note: "Written by `go test -run TestSealVectors -update` in relay/managed; read by iOS CompanionTests.",
			Key:  base64.StdEncoding.EncodeToString(key), Cases: cases}, "", "  ")
		if err := os.WriteFile(vectorPath, append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	var stored sealVectors
	data, err := os.ReadFile(vectorPath)
	if err != nil || json.Unmarshal(data, &stored) != nil || len(stored.Cases) != len(cases) {
		t.Fatalf("missing or unreadable %s; run go test -run TestSealVectors -update", vectorPath)
	}
	for i, c := range stored.Cases {
		if c.Plaintext != cases[i].Plaintext {
			t.Fatalf("vector %q is out of date; run go test -run TestSealVectors -update", c.Name)
		}
		sealed, _ := base64.StdEncoding.DecodeString(c.Sealed)
		if opened, err := openActivity(key, sealed); err != nil || string(opened) != c.Plaintext {
			t.Fatalf("stored vector %q does not open: %v", c.Name, err)
		}
	}
}

func TestSlimProviderKeepsOnlyTheWindowsTheActivityDraws(t *testing.T) {
	snapshot := fixtureSnapshot(t)
	ids := func(provider map[string]json.RawMessage) string {
		var windows []struct{ ID string }
		_ = json.Unmarshal(slimProvider(provider)["windows"], &windows)
		var out []string
		for _, w := range windows {
			out = append(out, w.ID)
		}
		return strings.Join(out, ",")
	}
	for i, want := range []string{"five,week", "five,week", "daily", "premium", "five,week", "plan"} {
		if got := ids(snapshot.Providers[i]); got != want {
			t.Fatalf("provider %d kept windows %q, wanted %q", i, got, want)
		}
	}
}

// The pace ticks ride along in the push, but a tick moving with the clock
// isn't a change: the heartbeat carries it.
func TestDigestIgnoresPaceTicks(t *testing.T) {
	snapshot := fixtureSnapshot(t)
	slim := func(edit func(window map[string]any)) []map[string]json.RawMessage {
		providers := make([]map[string]json.RawMessage, len(snapshot.Providers))
		for i, provider := range snapshot.Providers {
			providers[i] = slimProvider(provider)
			var windows []map[string]any
			_ = json.Unmarshal(providers[i]["windows"], &windows)
			for _, window := range windows {
				edit(window)
			}
			providers[i]["windows"], _ = json.Marshal(windows)
		}
		return providers
	}
	activity := LiveActivity{IslandTrailing: "secondRing", Background: "backdrop"}
	base := activityDigest(snapshot, slim(func(map[string]any) {}), activity)
	if !bytes.Contains(mustJSON(t, slim(func(map[string]any) {})), []byte(`"paceMarker"`)) {
		t.Fatal("the slim snapshot dropped the pace ticks")
	}
	moved := activityDigest(snapshot, slim(func(w map[string]any) {
		if _, ok := w["paceMarker"]; ok {
			w["paceMarker"] = 0.9
		}
	}), activity)
	if moved != base {
		t.Fatal("a pace tick moving counted as a change")
	}
	used := activityDigest(snapshot, slim(func(w map[string]any) { w["usedFraction"] = 0.99 }), activity)
	if used == base {
		t.Fatal("usage changing didn't count as a change")
	}
}

func mustJSON(t *testing.T, value any) []byte {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestPushFitsAPNsLimit(t *testing.T) {
	snapshot := fixtureSnapshot(t)
	// Forty providers with long names cannot all fit; the push drops the tail.
	for i := range 40 {
		provider := map[string]json.RawMessage{}
		for k, v := range snapshot.Providers[i%len(snapshot.Providers)] {
			provider[k] = v
		}
		provider["id"], _ = json.Marshal("p" + strconv.Itoa(i))
		provider["displayName"], _ = json.Marshal(strings.Repeat(string(rune('a'+i%26)), 48) + strconv.Itoa(i))
		snapshot.Providers = append(snapshot.Providers, provider)
	}
	activity := LiveActivity{Key: vectorKey(), IslandTrailing: "secondRing", Background: "backdrop"}
	now := time.Unix(1_800_000_000, 0)
	body, _, err := buildPush(snapshot, activity, now, now.Add(pushStale), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	if len(body) > maxPushBytes {
		t.Fatalf("push of %d bytes exceeds the APNs limit", len(body))
	}
}

// fakeAPNs answers like APNs and records what it was sent.
type fakeAPNs struct {
	mu       sync.Mutex
	requests []apnsRequest
	answer   func(environment, token string) (int, string)
	server   *httptest.Server
}

type apnsRequest struct {
	Environment, Token string
	Header             http.Header
	Body               []byte
}

func newFakeAPNs(t *testing.T) *fakeAPNs {
	f := &fakeAPNs{answer: func(string, string) (int, string) { return 200, "" }}
	f.server = httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		environment, token, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/"), "/3/device/")
		body, _ := io.ReadAll(r.Body)
		f.mu.Lock()
		f.requests = append(f.requests, apnsRequest{environment, token, r.Header.Clone(), body})
		status, reason := f.answer(environment, token)
		f.mu.Unlock()
		if r.ProtoMajor != 2 {
			status, reason = 400, "NotHTTP2"
		}
		w.WriteHeader(status)
		if reason != "" {
			_ = json.NewEncoder(w).Encode(map[string]string{"reason": reason})
		}
	}))
	f.server.EnableHTTP2 = true
	f.server.StartTLS()
	t.Cleanup(f.server.Close)
	return f
}

func (f *fakeAPNs) take() []apnsRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	taken := f.requests
	f.requests = nil
	return taken
}

func (f *fakeAPNs) client(settings PushSettings) (*APNs, error) {
	client, err := newAPNs(settings)
	if err != nil {
		return nil, err
	}
	client.client = f.server.Client()
	client.hosts = map[string]string{"production": f.server.URL + "/production", "sandbox": f.server.URL + "/sandbox"}
	return client, nil
}

func testPushSettings(t *testing.T) (PushSettings, *ecdsa.PublicKey) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	return PushSettings{Enabled: true, TeamID: "TEAM123456", KeyID: "KEY1234567", BundleID: "com.example.notch",
		Key: pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})}, &key.PublicKey
}

func verifyJWT(t *testing.T, header string, public *ecdsa.PublicKey) {
	t.Helper()
	token, ok := strings.CutPrefix(header, "bearer ")
	parts := strings.Split(token, ".")
	if !ok || len(parts) != 3 {
		t.Fatalf("authorization %q is not a bearer JWT", header)
	}
	var head, claims map[string]any
	h, _ := base64.RawURLEncoding.DecodeString(parts[0])
	c, _ := base64.RawURLEncoding.DecodeString(parts[1])
	signature, _ := base64.RawURLEncoding.DecodeString(parts[2])
	if json.Unmarshal(h, &head) != nil || json.Unmarshal(c, &claims) != nil || len(signature) != 64 ||
		head["alg"] != "ES256" || head["kid"] != "KEY1234567" || claims["iss"] != "TEAM123456" || claims["iat"] == nil {
		t.Fatalf("unexpected JWT %s.%s", h, c)
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	r, s := new(big.Int).SetBytes(signature[:32]), new(big.Int).SetBytes(signature[32:])
	if !ecdsa.Verify(public, digest[:], r, s) {
		t.Fatal("the JWT signature does not verify with the APNs key")
	}
}

type pushRig struct {
	app    *App
	pusher *Pusher
	apns   *fakeAPNs
	public *ecdsa.PublicKey
	clock  time.Time
	mac    []byte
	macErr error
	phone  string
	key    []byte
}

func newPushRig(t *testing.T) *pushRig {
	t.Helper()
	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	rig := &pushRig{apns: newFakeAPNs(t), clock: time.Unix(1_800_000_000, 0), phone: randomToken(16), key: vectorKey()}
	rig.mac, _ = os.ReadFile("testdata/activity-snapshot.json")
	settings, public := testPushSettings(t)
	rig.public = public
	mac := Mac{ID: randomToken(16), Name: "Test Mac", LastUsed: time.Now()}
	if err := store.update(func(r *Records) error {
		r.Macs[mac.ID] = mac
		r.Phones[rig.phone] = Phone{ID: rig.phone, Name: "Test iPhone", MacID: mac.ID, LastUsed: time.Now(),
			Activity: LiveActivity{Token: strings.Repeat("ab", 32), Environment: "sandbox", Key: rig.key,
				IslandTrailing: "secondRing", Background: "backdrop", StartedAt: rig.clock.Add(-time.Hour)}}
		r.Push = settings
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	rig.app = &App{Store: store, upstreamSlots: make(chan struct{}, 8), newAPNs: rig.apns.client}
	rig.pusher = newPusher(rig.app)
	rig.pusher.now = func() time.Time { return rig.clock }
	rig.pusher.fetch = func(context.Context, Mac) ([]byte, error) { return rig.mac, rig.macErr }
	rig.app.Push = rig.pusher
	return rig
}

func (rig *pushRig) tick(t *testing.T, after time.Duration) []apnsRequest {
	t.Helper()
	rig.clock = rig.clock.Add(after)
	rig.pusher.tick(context.Background(), "")
	return rig.apns.take()
}

func (rig *pushRig) setFraction(t *testing.T, fraction float64) {
	t.Helper()
	var snapshot map[string]any
	_ = json.Unmarshal(rig.mac, &snapshot)
	window := snapshot["providers"].([]any)[0].(map[string]any)["windows"].([]any)[0].(map[string]any)
	window["usedFraction"] = fraction
	rig.mac, _ = json.Marshal(snapshot)
}

func TestPusherSendsSealedLiveActivityUpdates(t *testing.T) {
	rig := newPushRig(t)
	sent := rig.tick(t, 0)
	if len(sent) != 1 {
		t.Fatalf("first tick sent %d pushes, wanted 1", len(sent))
	}
	push := sent[0]
	if push.Environment != "sandbox" || push.Token != strings.Repeat("ab", 32) {
		t.Fatalf("push went to %s/%s", push.Environment, push.Token)
	}
	for header, want := range map[string]string{"apns-push-type": "liveactivity", "apns-priority": "10",
		"apns-topic": "com.example.notch.push-type.liveactivity", "content-type": "application/json",
		"apns-expiration": strconv.FormatInt(rig.clock.Add(pushStale).Unix(), 10)} {
		if got := push.Header.Get(header); got != want {
			t.Fatalf("%s is %q, wanted %q", header, got, want)
		}
	}
	verifyJWT(t, push.Header.Get("Authorization"), rig.public)
	if len(push.Body) > maxPushBytes {
		t.Fatalf("push body is %d bytes", len(push.Body))
	}
	var body struct {
		APS struct {
			Timestamp    int64  `json:"timestamp"`
			Event        string `json:"event"`
			StaleDate    int64  `json:"stale-date"`
			ContentState struct {
				Sealed []byte `json:"sealed"`
			} `json:"content-state"`
		} `json:"aps"`
	}
	if err := json.Unmarshal(push.Body, &body); err != nil {
		t.Fatal(err)
	}
	if body.APS.Event != "update" || body.APS.Timestamp != rig.clock.Unix() ||
		body.APS.StaleDate != rig.clock.Add(pushStale).Unix() {
		t.Fatalf("unexpected aps %s", push.Body)
	}
	if bytes.Contains(push.Body, []byte("Claude")) {
		t.Fatal("a provider name reached APNs in the clear")
	}
	plaintext, err := openActivity(rig.key, body.APS.ContentState.Sealed)
	if err != nil {
		t.Fatal(err)
	}
	var payload struct {
		V              int
		IslandTrailing string
		Background     string
		Snapshot       struct{ Providers []map[string]any }
	}
	if err := json.Unmarshal(plaintext, &payload); err != nil || payload.V != 1 ||
		payload.IslandTrailing != "secondRing" || len(payload.Snapshot.Providers) != 6 {
		t.Fatalf("unexpected sealed payload %s", plaintext)
	}

	if sent := rig.tick(t, 30*time.Second); len(sent) != 0 {
		t.Fatal("an unchanged activity was pushed again before its heartbeat")
	}
	rig.setFraction(t, 0.32)
	if sent := rig.tick(t, 30*time.Second); len(sent) != 1 || sent[0].Header.Get("apns-priority") != "5" {
		t.Fatal("a change within five minutes of a high-priority push should go out at priority 5")
	}
	rig.setFraction(t, 0.40)
	if sent := rig.tick(t, 5*time.Minute); len(sent) != 1 || sent[0].Header.Get("apns-priority") != "10" {
		t.Fatal("a change after the gap should go out at priority 10")
	}
	if sent := rig.tick(t, pushHeartbeat); len(sent) != 1 || sent[0].Header.Get("apns-priority") != "5" {
		t.Fatal("the heartbeat did not refresh the stale date at priority 5")
	}

	// A Mac that can't be read leaves the activity to go stale.
	rig.macErr = errors.New("offline")
	rig.setFraction(t, 0.5)
	if sent := rig.tick(t, pushHeartbeat); len(sent) != 0 {
		t.Fatal("pushed without a reading from the Mac")
	}
	rig.macErr = nil

	// Switching push off in the dashboard stops pushes at once.
	_ = rig.app.Store.update(func(r *Records) error { r.Push.Enabled = false; return nil })
	if sent := rig.tick(t, pushHeartbeat); len(sent) != 0 {
		t.Fatal("pushed while push is off")
	}
}

func TestPusherFollowsAPNsAnswers(t *testing.T) {
	rig := newPushRig(t)
	token := strings.Repeat("ab", 32)
	// A sandbox token that is really a production one moves for good.
	rig.apns.answer = func(environment, _ string) (int, string) {
		if environment == "sandbox" {
			return 400, "BadDeviceToken"
		}
		return 200, ""
	}
	if sent := rig.tick(t, 0); len(sent) != 2 || sent[1].Environment != "production" {
		t.Fatalf("expected a retry in production, got %d requests", len(sent))
	}
	if env := rig.app.Store.view().Phones[rig.phone].Activity.Environment; env != "production" {
		t.Fatalf("environment is %q after APNs accepted the production retry", env)
	}

	// 429 pauses that phone.
	rig.apns.answer = func(string, string) (int, string) { return 429, "TooManyRequests" }
	rig.setFraction(t, 0.7)
	if sent := rig.tick(t, time.Minute); len(sent) != 1 {
		t.Fatal("expected one throttled push")
	}
	rig.setFraction(t, 0.71)
	if sent := rig.tick(t, time.Minute); len(sent) != 0 {
		t.Fatal("pushed during the back-off")
	}

	// Any other refusal pauses the phone too, rather than repeating every minute.
	rig.apns.answer = func(string, string) (int, string) { return 403, "BadEnvironmentKeyInToken" }
	rig.setFraction(t, 0.72)
	if sent := rig.tick(t, 5*time.Minute); len(sent) != 1 {
		t.Fatal("expected one refused push")
	}
	rig.setFraction(t, 0.73)
	if sent := rig.tick(t, time.Minute); len(sent) != 0 {
		t.Fatal("pushed again within a minute of a refusal")
	}

	// An ended activity (410) is forgotten.
	rig.apns.answer = func(string, string) (int, string) { return 410, "Unregistered" }
	if sent := rig.tick(t, 5*time.Minute); len(sent) != 1 {
		t.Fatal("expected one push to the ended activity")
	}
	if rig.app.Store.view().Phones[rig.phone].Activity.registered() {
		t.Fatal("410 did not forget the activity")
	}
	if sent := rig.tick(t, pushHeartbeat); len(sent) != 0 {
		t.Fatal("pushed to a forgotten activity")
	}

	// Registrations older than iOS's eight-hour limit are dropped unsent.
	_ = rig.app.Store.setActivity(rig.phone, LiveActivity{Token: token, Environment: "sandbox", Key: rig.key,
		IslandTrailing: "secondRing", Background: "backdrop", StartedAt: rig.clock.Add(-activityLife - time.Minute)})
	if sent := rig.tick(t, 0); len(sent) != 0 || rig.app.Store.view().Phones[rig.phone].Activity.registered() {
		t.Fatal("an expired activity was pushed or kept")
	}
}

func TestPusherSkipsPhonesRevokedWhileItReadsTheMac(t *testing.T) {
	rig := newPushRig(t)
	for name, change := range map[string]func(r *Records, phoneID string){
		"phone":    func(r *Records, id string) { delete(r.Phones, id) },
		"mac":      func(r *Records, _ string) { clear(r.Macs) },
		"push off": func(r *Records, _ string) { r.Push.Enabled = false },
		"replaced": func(r *Records, id string) {
			phone := r.Phones[id]
			phone.Activity.Token = strings.Repeat("cd", 32)
			r.Phones[id] = phone
		},
	} {
		rig := newPushRig(t)
		rig.pusher.fetch = func(context.Context, Mac) ([]byte, error) {
			_ = rig.app.Store.update(func(r *Records) error { change(r, rig.phone); return nil })
			return rig.mac, nil
		}
		if sent := rig.tick(t, 0); len(sent) != 0 {
			t.Fatalf("%s changed during the read, but the push went out", name)
		}
	}
	// Settings changed during the read reach the push.
	rig.pusher.fetch = func(context.Context, Mac) ([]byte, error) {
		_ = rig.app.Store.update(func(r *Records) error {
			phone := r.Phones[rig.phone]
			phone.Activity.IslandTrailing = "percentage"
			r.Phones[rig.phone] = phone
			return nil
		})
		return rig.mac, nil
	}
	sent := rig.tick(t, 0)
	if len(sent) != 1 {
		t.Fatalf("%d pushes", len(sent))
	}
	var body struct {
		APS struct {
			ContentState struct{ Sealed []byte } `json:"content-state"`
		} `json:"aps"`
	}
	_ = json.Unmarshal(sent[0].Body, &body)
	plaintext, err := openActivity(rig.key, body.APS.ContentState.Sealed)
	if err != nil || !bytes.Contains(plaintext, []byte(`"islandTrailing":"percentage"`)) {
		t.Fatalf("the push used the settings from before the read: %s %v", plaintext, err)
	}
}

func TestAPNsKeyCheck(t *testing.T) {
	fake := newFakeAPNs(t)
	settings, _ := testPushSettings(t)
	client, err := fake.client(settings)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name       string
		production string
		sandbox    string
		wanted     string // "" when the key passes
	}{
		{"both", "BadDeviceToken", "BadDeviceToken", ""},
		{"rejected", "InvalidProviderToken", "InvalidProviderToken", "Apple rejected the key"},
		{"topic", "TopicDisallowed", "TopicDisallowed", "won't let this key push"},
		{"production only", "BadDeviceToken", "BadEnvironmentKeyInToken", "not the sandbox (403 BadEnvironmentKeyInToken)"},
		{"sandbox only", "InvalidProviderToken", "BadDeviceToken", "not production"},
	} {
		fake.answer = func(environment, _ string) (int, string) {
			reason := map[string]string{"production": tc.production, "sandbox": tc.sandbox}[environment]
			if reason == "BadDeviceToken" || reason == "TopicDisallowed" {
				return 400, reason
			}
			return 403, reason
		}
		err := client.check(context.Background())
		if (err == nil) != (tc.wanted == "") || (err != nil && !strings.Contains(err.Error(), tc.wanted)) {
			t.Fatalf("%s: check returned %v", tc.name, err)
		}
		// A token signed moments ago is never signed again on a refusal.
		if sent := fake.take(); len(sent) != 2 || sent[0].Environment != "production" || sent[1].Environment != "sandbox" {
			t.Fatalf("%s: %d requests", tc.name, len(sent))
		}
	}
	if _, err := newAPNs(PushSettings{TeamID: "TEAM123456", KeyID: "KEY1234567", BundleID: "com.example.notch",
		Key: []byte("-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n")}); err == nil {
		t.Fatal("a broken .p8 was accepted")
	}
}

func TestAPNsRenewsRefusedTokensAtMostEveryTwentyMinutes(t *testing.T) {
	fake := newFakeAPNs(t)
	settings, _ := testPushSettings(t)
	client, err := fake.client(settings)
	if err != nil {
		t.Fatal(err)
	}
	clock := time.Unix(1_800_000_000, 0)
	client.now = func() time.Time { return clock }
	fake.answer = func(string, string) (int, string) { return 403, "InvalidProviderToken" }
	send := func() []apnsRequest {
		t.Helper()
		if _, err := client.send(context.Background(), "sandbox", strings.Repeat("ab", 32), []byte("{}"), 5, time.Time{}); err != nil {
			t.Fatal(err)
		}
		return fake.take()
	}
	first := send()
	if len(first) != 1 {
		t.Fatalf("a refused new token was signed again at once: %d requests", len(first))
	}
	clock = clock.Add(10 * time.Minute)
	if sent := send(); len(sent) != 1 {
		t.Fatalf("a refused token was renewed within 20 minutes: %d requests", len(sent))
	}
	clock = clock.Add(11 * time.Minute)
	sent := send()
	if len(sent) != 2 || sent[1].Header.Get("Authorization") == first[0].Header.Get("Authorization") {
		t.Fatalf("a refused token 21 minutes old was not renewed once: %d requests", len(sent))
	}
	// The renewed token is the one used from now on.
	if again := send(); len(again) != 1 || again[0].Header.Get("Authorization") != sent[1].Header.Get("Authorization") {
		t.Fatal("the renewed token was not kept")
	}
}

func signedDeviceRequest(t *testing.T, phoneID string, key ed25519.PrivateKey, method, path, body string) *http.Request {
	t.Helper()
	request := httptest.NewRequest(method, path, strings.NewReader(body))
	timestamp, nonce := strconv.FormatInt(time.Now().Unix(), 10), randomBytesHex(16)
	sum := sha256.Sum256([]byte(body))
	message := strings.Join([]string{"codenotchlive/device/v1", phoneID, method, path, timestamp, nonce,
		hex.EncodeToString(sum[:])}, "\n")
	request.Header.Set("X-Relay-Device", phoneID)
	request.Header.Set("X-Relay-Nonce", nonce)
	request.Header.Set("X-Relay-Timestamp", timestamp)
	request.Header.Set("X-Relay-Signature", base64.StdEncoding.EncodeToString(ed25519.Sign(key, []byte(message))))
	return request
}

func TestActivityRegistration(t *testing.T) {
	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	public, private, _ := ed25519.GenerateKey(rand.Reader)
	phoneID := randomToken(16)
	_ = store.update(func(r *Records) error {
		r.Phones[phoneID] = Phone{ID: phoneID, Name: "Test iPhone", Key: public, LastUsed: time.Now()}
		return nil
	})
	app := &App{Store: store}
	device := app.deviceHandler()
	call := func(method, path, body string, wanted int) string {
		t.Helper()
		result := httptest.NewRecorder()
		device.ServeHTTP(result, signedDeviceRequest(t, phoneID, private, method, path, body))
		if result.Code != wanted {
			t.Fatalf("%s %s %s returned %d, wanted %d: %s", method, path, body, result.Code, wanted, result.Body)
		}
		return result.Body.String()
	}
	registration := func(change func(map[string]any)) string {
		fields := map[string]any{"token": strings.Repeat("AB", 32), "environment": "sandbox",
			"key": base64.StdEncoding.EncodeToString(vectorKey()), "islandTrailing": "secondRing",
			"pinnedId": "claude", "background": "glass", "startedAt": time.Now().Unix()}
		if change != nil {
			change(fields)
		}
		data, _ := json.Marshal(fields)
		return string(data)
	}

	if body := call("PUT", "/v1/device/activity", registration(nil), 200); !strings.Contains(body, `"push":false`) {
		t.Fatalf("push is off, but the relay said %s", body)
	}
	activity := store.view().Phones[phoneID].Activity
	if activity.Token != strings.Repeat("ab", 32) || activity.PinnedID != "claude" || activity.Background != "glass" ||
		!bytes.Equal(activity.Key, vectorKey()) {
		t.Fatalf("registration stored as %+v", activity)
	}
	if body := call("GET", "/v1/device/sources", "", 200); !strings.Contains(body, `"push":false`) {
		t.Fatalf("sources did not report push: %s", body)
	}
	for name, change := range map[string]func(map[string]any){
		"environment":   func(f map[string]any) { f["environment"] = "staging" },
		"short key":     func(f map[string]any) { f["key"] = base64.StdEncoding.EncodeToString(make([]byte, 16)) },
		"token":         func(f map[string]any) { f["token"] = "zz" },
		"short token":   func(f map[string]any) { f["token"] = "abcd" },
		"trailing":      func(f map[string]any) { f["islandTrailing"] = "both" },
		"background":    func(f map[string]any) { f["background"] = "pink" },
		"empty pin":     func(f map[string]any) { f["pinnedId"] = "" },
		"control pin":   func(f map[string]any) { f["pinnedId"] = "a\nb" },
		"old":           func(f map[string]any) { f["startedAt"] = time.Now().Add(-9 * time.Hour).Unix() },
		"future":        func(f map[string]any) { f["startedAt"] = time.Now().Add(time.Hour).Unix() },
		"unknown field": func(f map[string]any) { f["extra"] = true },
	} {
		_ = name
		call("PUT", "/v1/device/activity", registration(change), 400)
	}
	call("PUT", "/v1/device/activity", registration(func(f map[string]any) { f["pinnedId"] = nil }), 200)
	if store.view().Phones[phoneID].Activity.PinnedID != "" {
		t.Fatal("a null pin was stored")
	}

	settings, _ := testPushSettings(t)
	_ = store.update(func(r *Records) error { r.Push = settings; return nil })
	if body := call("PUT", "/v1/device/activity", registration(nil), 200); !strings.Contains(body, `"push":true`) {
		t.Fatalf("push is on, but the relay said %s", body)
	}
	if body := call("GET", "/v1/device/sources", "", 200); !strings.Contains(body, `"push":true`) {
		t.Fatalf("sources did not report push: %s", body)
	}
	call("DELETE", "/v1/device/activity", "x", 400)
	call("DELETE", "/v1/device/activity", `{"token":"zz"}`, 400)
	call("DELETE", "/v1/device/activity", `{"token":"`+strings.Repeat("ab", 32)+`","extra":1}`, 400)
	// A late DELETE for an activity that ended leaves the one that replaced it.
	call("DELETE", "/v1/device/activity", `{"token":"`+strings.Repeat("cd", 32)+`"}`, 204)
	if !store.view().Phones[phoneID].Activity.registered() {
		t.Fatal("a DELETE for another activity's token forgot this one")
	}
	call("DELETE", "/v1/device/activity", `{"token":"`+strings.Repeat("AB", 32)+`"}`, 204)
	if store.view().Phones[phoneID].Activity.registered() {
		t.Fatal("DELETE with the activity's token did not forget it")
	}
	call("PUT", "/v1/device/activity", registration(nil), 200)
	call("DELETE", "/v1/device/activity", "", 204)
	if store.view().Phones[phoneID].Activity.registered() {
		t.Fatal("DELETE did not forget the activity")
	}

	// Revoking the phone takes its registration with it, and other writes
	// keep the push settings.
	call("PUT", "/v1/device/activity", registration(nil), 200)
	_ = store.update(func(r *Records) error { delete(r.Phones, phoneID); return nil })
	restored, err := newStore(store.path)
	if err != nil || len(restored.view().Phones) != 0 || !restored.view().Push.active() {
		t.Fatal("push settings or revocation did not persist")
	}
}

func TestDashboardPushSettings(t *testing.T) {
	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	fake := newFakeAPNs(t)
	app := &App{Store: store, AdminOrigin: "http://127.0.0.1:8795", AdminHost: "127.0.0.1:8795",
		DefaultTeam: "TEAM123456", DefaultBundle: "com.example.notch", newAPNs: fake.client}
	admin := app.adminHandler()
	settings, _ := testPushSettings(t)
	post := func(fields map[string]string, key []byte, wanted int) string {
		t.Helper()
		var body bytes.Buffer
		form := multipart.NewWriter(&body)
		for name, value := range fields {
			_ = form.WriteField(name, value)
		}
		if key != nil {
			part, _ := form.CreateFormFile("key", "AuthKey_KEY1234567.p8")
			_, _ = part.Write(key)
		}
		_ = form.Close()
		request := httptest.NewRequest("POST", app.AdminOrigin+"/admin/push", &body)
		request.Header.Set("Content-Type", form.FormDataContentType())
		request.Header.Set("Origin", app.AdminOrigin)
		result := httptest.NewRecorder()
		admin.ServeHTTP(result, request)
		if result.Code != wanted {
			t.Fatalf("POST /admin/push returned %d, wanted %d: %s", result.Code, wanted, result.Body)
		}
		return result.Body.String()
	}
	page := func() string {
		result := httptest.NewRecorder()
		admin.ServeHTTP(result, httptest.NewRequest("GET", app.AdminOrigin+"/", nil))
		return result.Body.String()
	}

	if html := page(); !strings.Contains(html, `value="com.example.notch"`) || !strings.Contains(html, `class="badge">Off`) {
		t.Fatal("the dashboard should suggest the attested app and show push off")
	}
	fields := map[string]string{"enabled": "on", "team": "team123456", "keyId": "KEY1234567", "bundle": "com.example.notch"}
	post(fields, []byte("not a key"), 400)
	fake.answer = func(string, string) (int, string) { return 403, "InvalidProviderToken" }
	if html := post(fields, settings.Key, 400); !strings.Contains(html, "Apple rejected the key") {
		t.Fatal("a rejected key should be reported on the page")
	} else if !strings.Contains(html, `id="settings" aria-labelledby="settings-title" closedby="any" data-open>`) ||
		!strings.Contains(html, `name="keyId" value="KEY1234567"`) || !strings.Contains(html, `role="switch" checked>`) ||
		strings.Contains(html, `class="panel alert"`) {
		t.Fatal("a failed save should reopen Settings with the error in it and the fields as they were sent")
	}
	if store.view().Push.Enabled {
		t.Fatal("push was switched on with a key Apple rejected")
	}
	fake.answer = func(environment, _ string) (int, string) {
		if environment == "sandbox" {
			return 403, "BadEnvironmentKeyInToken"
		}
		return 400, "BadDeviceToken"
	}
	if html := post(fields, settings.Key, 400); !strings.Contains(html, "Sandbox &amp; Production") {
		t.Fatal("a key limited to production should be reported on the page")
	}
	fake.answer = func(string, string) (int, string) { return 400, "BadDeviceToken" }
	post(fields, settings.Key, 303)
	saved := store.view().Push
	if !saved.active() || saved.TeamID != "TEAM123456" || saved.Checked.IsZero() {
		t.Fatalf("push settings saved as %+v", saved)
	}
	html := page()
	if !strings.Contains(html, `class="badge on">On`) || strings.Contains(html, "PRIVATE KEY") ||
		strings.Contains(html, base64.StdEncoding.EncodeToString(saved.Key)[:20]) {
		t.Fatal("the dashboard must show push on and never the key")
	}
	if !strings.Contains(html, `class="saved-key"`) || strings.Contains(html, `type="file"`) {
		t.Fatal("with a key saved, the page should say so in place of the file field")
	}
	// Saving without a file keeps the key; switching off keeps it too.
	post(map[string]string{"team": "TEAM123456", "keyId": "KEY1234567", "bundle": "com.example.notch"}, nil, 303)
	if p := store.view().Push; p.Enabled || len(p.Key) == 0 {
		t.Fatal("switching push off should keep the key")
	}
	post(map[string]string{"action": "remove"}, nil, 303)
	if p := store.view().Push; p.Enabled || len(p.Key) != 0 || p.TeamID != "" {
		t.Fatal("removing the key should clear the push settings")
	}
	if html := page(); strings.Contains(html, `class="saved-key"`) || !strings.Contains(html, `type="file"`) {
		t.Fatal("with no key saved, the page should offer the file field")
	}

	// A key removed in another window while Apple checks this one stays removed.
	post(fields, settings.Key, 303)
	fake.answer = func(string, string) (int, string) {
		_ = store.update(func(r *Records) error { r.Push = PushSettings{}; return nil })
		return 400, "BadDeviceToken"
	}
	post(fields, nil, 409)
	if p := store.view().Push; len(p.Key) != 0 {
		t.Fatal("saving put back a key removed meanwhile")
	}
}

// New provider and top-level fields reach the dashboard unchanged, while
// the sealed push remains constrained to the Live Activity's data.
func TestSnapshotForwardsFutureFields(t *testing.T) {
	data := []byte(`{"server":{"name":"Mac"},"providers":[{"id":"new-provider","future":{"value":42},"windows":[]}],"futureTopLevel":{"items":[1,2,3]}}`)
	snapshot, err := parseSnapshot(data)
	if err != nil {
		t.Fatal(err)
	}
	forwarded := snapshot.phoneJSON()
	if string(forwarded["futureTopLevel"]) != `{"items":[1,2,3]}` || string(forwarded["providers"]) != `[{"id":"new-provider","future":{"value":42},"windows":[]}]` {
		t.Fatalf("future fields lost: %v", forwarded)
	}
	if string(forwarded["sessions"]) != "[]" {
		t.Fatal("missing sessions did not default to an empty array")
	}
	slim := slimProvider(snapshot.Providers[0])
	if _, ok := slim["future"]; ok {
		t.Fatal("unneeded provider data entered the Live Activity projection")
	}
}
