package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html/template"
	"io"
	"log"
	"maps"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	_ "time/tzdata" // the image has no zoneinfo, and the dashboard's time zone needs it
	"unicode"
	"unicode/utf8"

	qrcode "github.com/skip2/go-qrcode"
)

//go:embed web/*
var web embed.FS
var page = template.Must(template.New("admin.html").Funcs(template.FuncMap{"when": when, "city": city}).ParseFS(web, "web/admin.html"))

// city names a time zone the way people say it: America/Chicago is Chicago.
func city(zone string) string {
	return strings.ReplaceAll(zone[strings.LastIndex(zone, "/")+1:], "_", " ")
}

// when writes a time for the dashboard in the zone it's set to, or in UTC
// while each computer uses its own. The script rewrites it in the browser,
// where it knows the computer's zone; the instant it rewrites from is the
// datetime, which is always UTC.
func when(zone string, t time.Time) template.HTML {
	if t.IsZero() {
		return "<time>Never</time>"
	}
	location := time.UTC
	if zone != "" {
		if loaded, err := time.LoadLocation(zone); err == nil {
			location = loaded
		}
	}
	return template.HTML(fmt.Sprintf(`<time datetime="%s" data-when>%s</time>`, t.UTC().Format(time.RFC3339),
		template.HTMLEscapeString(t.In(location).Format("Jan 2, 2006 · 15:04 MST"))))
}

// dashboardZone checks a time zone sent from the dashboard: an IANA name the
// relay knows, or empty for each computer's own. "Local" is refused, since
// it would be the relay's zone, not anyone's.
func dashboardZone(name string) (string, bool) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", true
	}
	if len(name) > 64 || strings.EqualFold(name, "Local") {
		return "", false
	}
	_, err := time.LoadLocation(name)
	return name, err == nil
}

type App struct {
	Store        *Store
	Mac          MacClient
	DeviceOrigin string
	AdminOrigin  string
	AdminHost    string
	AdminToken   string
	Attest       *appAttest
	// Live Activity pushes, configured in the dashboard. Nil in tests that
	// don't exercise them.
	Push *Pusher
	// Suggested in the dashboard's push settings: the attested app's team and
	// bundle identifier.
	DefaultTeam, DefaultBundle string
	// newAPNs builds the APNs client; tests point it at a local server.
	newAPNs       func(PushSettings) (*APNs, error)
	upstreamSlots chan struct{}
	// waitSlots bounds the waits held open at Macs — one per Mac and
	// revision, however many phones share it — apart from upstreamSlots so
	// phones following along never crowd out a refresh.
	waitSlots chan struct{}
	waitsMu   sync.Mutex
	waits     map[string]*sharedWait
	// macNext waits at a Mac; tests replace it. Nil means Mac.next.
	macNext     func(ctx context.Context, mac Mac, after string) ([]byte, error)
	inviteLimit minuteLimit
	busyMu      sync.Mutex
	busy        map[string]bool
}

func (a *App) makeAPNs(settings PushSettings) (*APNs, error) {
	if a.newAPNs != nil {
		return a.newAPNs(settings)
	}
	return newAPNs(settings)
}

// touchMac records that the relay read a Mac, for the dashboard's last-used
// time. It writes at most once a minute.
func (a *App) touchMac(mac Mac) {
	if time.Since(mac.LastUsed) < time.Minute {
		return
	}
	_ = a.Store.update(func(records *Records) error {
		current, ok := records.Macs[mac.ID]
		if !ok {
			return errRemoved
		}
		current.LastUsed = time.Now()
		records.Macs[mac.ID] = current
		return nil
	})
}

// claimUpstream allows one Mac request in flight per phone, so a single phone
// cannot take every upstream slot from the others.
func (a *App) claimUpstream(id string) (release func(), ok bool) {
	a.busyMu.Lock()
	defer a.busyMu.Unlock()
	if a.busy == nil {
		a.busy = map[string]bool{}
	}
	if a.busy[id] {
		return nil, false
	}
	a.busy[id] = true
	return func() {
		a.busyMu.Lock()
		delete(a.busy, id)
		a.busyMu.Unlock()
	}, true
}

type minuteLimit struct {
	mu    sync.Mutex
	start time.Time
	count int
}

func (l *minuteLimit) allow(now time.Time, max int) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if now.Sub(l.start) >= time.Minute {
		l.start, l.count = now, 0
	}
	if l.count >= max {
		return false
	}
	l.count++
	return true
}

func origin(value string, allowHTTP bool) (*url.URL, error) {
	u, err := url.Parse(strings.TrimSpace(value))
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" ||
		(u.Path != "/" && u.Path != "") || u.Opaque != "" {
		return nil, errors.New("an origin must contain only the scheme, host and optional port")
	}
	if u.Scheme != "https" {
		ip, err := netip.ParseAddr(u.Hostname())
		if !allowHTTP || u.Scheme != "http" || err != nil || (!ip.IsLoopback() && !ip.IsPrivate()) {
			return nil, errors.New("HTTPS is required outside the private local test environment")
		}
	}
	u.Path = ""
	return u, nil
}

// adminAccess keeps the dashboard, which has no sign-in of its own, on loopback
// unless a sign-in proxy fronts it over HTTPS and adds the shared admin token.
func adminAccess(u *url.URL, token string) error {
	if token != "" && len(token) < 32 {
		return errors.New("RELAY_ADMIN_TOKEN must be at least 32 characters")
	}
	ip, err := netip.ParseAddr(u.Hostname())
	if err == nil && ip.IsLoopback() {
		return nil
	}
	if u.Scheme != "https" || token == "" {
		return errors.New("a dashboard origin other than loopback must be HTTPS behind a sign-in proxy that adds RELAY_ADMIN_TOKEN")
	}
	return nil
}

func main() {
	local := os.Getenv("RELAY_LOCAL_DEV") == "1"
	device, err := origin(os.Getenv("RELAY_DEVICE_ORIGIN"), local)
	if err != nil {
		log.Fatal("device origin: ", err)
	}
	var attest *appAttest
	if local {
		if device.Scheme != "http" {
			log.Fatal("local test mode requires a private HTTP device origin")
		}
	} else {
		var development bool
		switch os.Getenv("RELAY_APP_ATTEST_ALLOW_DEVELOPMENT") {
		case "", "0":
		case "1":
			development = true
			log.Print("device attestation also accepts development builds installed from Xcode")
		default:
			log.Fatal("RELAY_APP_ATTEST_ALLOW_DEVELOPMENT must be 0 or 1")
		}
		attest, err = newAppAttest(os.Getenv("RELAY_APP_ATTEST_APP_ID"), os.Getenv("RELAY_APP_ATTEST_MIN_BUILD"), development)
		if err != nil {
			log.Fatal("device attestation: ", err)
		}
	}
	admin, err := origin(os.Getenv("RELAY_ADMIN_ORIGIN"), true)
	if err != nil {
		log.Fatal("admin origin: ", err)
	}
	adminToken := os.Getenv("RELAY_ADMIN_TOKEN")
	if err := adminAccess(admin, adminToken); err != nil {
		log.Fatal("admin access: ", err)
	}
	var networks []netip.Prefix
	for _, entry := range strings.Split(os.Getenv("RELAY_MAC_NETWORKS"), ",") {
		network, err := netip.ParsePrefix(strings.TrimSpace(entry))
		if err != nil || !network.Addr().Is4() || !network.Masked().Addr().IsPrivate() {
			log.Fatal("RELAY_MAC_NETWORKS must contain private IPv4 CIDRs")
		}
		networks = append(networks, network)
	}
	store, err := newStore("/state/relay.json")
	if err != nil {
		log.Fatal("cannot open relay state: ", err)
	}
	app := &App{Store: store, Mac: newMacClient(networks), DeviceOrigin: device.String(),
		AdminOrigin: admin.String(), AdminHost: admin.Host, AdminToken: adminToken, Attest: attest, upstreamSlots: make(chan struct{}, 8),
		waitSlots: make(chan struct{}, waitSlots)}
	if team, bundle, ok := strings.Cut(os.Getenv("RELAY_APP_ATTEST_APP_ID"), "."); ok {
		app.DefaultTeam, app.DefaultBundle = team, bundle
	}
	app.Push = newPusher(app)
	go app.Push.run(context.Background())
	if store.view().Push.active() {
		log.Print("Live Activity push is on")
	}

	adminServer := newServer(":8081", app.adminHandler())
	deviceServer := newServer(":8080", app.deviceHandler())
	go func() { log.Fatal(adminServer.ListenAndServe()) }()
	log.Print("relay started with separate device and admin listeners")
	log.Fatal(deviceServer.ListenAndServe())
}

func newServer(address string, handler http.Handler) *http.Server {
	return &http.Server{Addr: address, Handler: handler, ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout: 10 * time.Second, WriteTimeout: 35 * time.Second, IdleTimeout: 45 * time.Second, MaxHeaderBytes: 8192}
}

func (a *App) deviceHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /v1/device/enroll", a.enroll)
	mux.HandleFunc("GET /v1/device/sources", a.authorized(a.sources))
	mux.HandleFunc("PUT /v1/device/source", a.authorized(a.selectSource))
	mux.HandleFunc("GET /v1/device/snapshot", a.authorized(a.snapshot))
	mux.HandleFunc("POST /v1/device/refresh", a.authorized(a.snapshot))
	mux.HandleFunc("POST /v1/device/wait", a.authorized(a.wait))
	mux.HandleFunc("PUT /v1/device/activity", a.authorized(a.registerActivity))
	mux.HandleFunc("DELETE /v1/device/activity", a.authorized(a.unregisterActivity))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		if r.URL.RawQuery != "" {
			http.Error(w, "query parameters are unsupported", 400)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

func (a *App) enroll(w http.ResponseWriter, r *http.Request) {
	now := time.Now()
	var input struct {
		Code             string
		Name             string
		PublicKey        []byte
		AttestationKeyID string
		Attestation      []byte
	}
	if decode(w, r, &input) != nil || len(input.Code) != 43 || len(input.PublicKey) != ed25519.PublicKeySize {
		http.Error(w, "invalid enrollment request", 400)
		return
	}
	name := strings.TrimSpace(input.Name)
	if name == "" || utf8.RuneCountInString(name) > 80 {
		http.Error(w, "invalid device name", 400)
		return
	}
	phone := Phone{ID: randomToken(16), Name: name, Key: input.PublicKey, LastUsed: now}
	// Unknown codes are 256-bit random and cheap to reject, so they must not
	// spend the shared budget that protects attestation checks.
	if !a.Store.validInvite(input.Code, now) {
		http.Error(w, "invalid or expired invite", 401)
		return
	}
	if !a.inviteLimit.allow(now, 40) {
		http.Error(w, "please try again later", 429)
		return
	}
	if a.Attest != nil {
		challenge := sha256.Sum256([]byte("codenotchlive/attest/v1\n" + input.Code + "\n" + base64.StdEncoding.EncodeToString(input.PublicKey)))
		if err := a.Attest.verify(input.AttestationKeyID, input.Attestation, challenge[:], now); err != nil {
			// A failed attestation spends the invite: the phone asks for a fresh code.
			log.Print("enrollment refused: ", err)
			a.Store.dropInvite(input.Code)
			http.Error(w, "this iPhone could not verify the app", 403)
			return
		}
		phone.AppID = a.Attest.appID
	}
	if err := a.Store.enroll(input.Code, phone, now); err != nil {
		if errors.Is(err, errInvite) {
			http.Error(w, "invalid or expired invite", 401)
			return
		}
		http.Error(w, "could not enroll the device", 409)
		return
	}
	writeJSON(w, 201, map[string]string{"id": phone.ID})
}

type deviceHandler func(http.ResponseWriter, *http.Request, Phone, []byte)

func (a *App) authorized(next deviceHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.Header.Get("X-Relay-Device")
		nonce := r.Header.Get("X-Relay-Nonce")
		ts := r.Header.Get("X-Relay-Timestamp")
		unix, timeErr := strconv.ParseInt(ts, 10, 64)
		sig, sigErr := base64.StdEncoding.DecodeString(r.Header.Get("X-Relay-Signature"))
		nonceBytes, nonceErr := hex.DecodeString(nonce)
		now := time.Now()
		if len(id) != 22 || nonceErr != nil || len(nonceBytes) != 16 ||
			nonce != hex.EncodeToString(nonceBytes) || timeErr != nil || ts != strconv.FormatInt(unix, 10) ||
			unix < now.Unix()-60 || unix > now.Unix()+60 || sigErr != nil {
			http.Error(w, "device authentication required", 401)
			return
		}
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 4096))
		if err != nil {
			http.Error(w, "invalid request body", 400)
			return
		}
		sum := sha256.Sum256(body)
		message := strings.Join([]string{"codenotchlive/device/v1", id, r.Method, r.URL.EscapedPath(),
			ts, nonce, hex.EncodeToString(sum[:])}, "\n")
		phone, ok := a.Store.view().Phones[id]
		if !ok || len(phone.Key) != ed25519.PublicKeySize ||
			(a.Attest != nil && phone.AppID != a.Attest.appID) ||
			!ed25519.Verify(ed25519.PublicKey(phone.Key), []byte(message), sig) {
			http.Error(w, "device authentication required", 401)
			return
		}
		phone, ok = a.Store.recordRequest(id, nonce, now)
		if !ok {
			http.Error(w, "device request expired or already used", 401)
			return
		}
		next(w, r, phone, body)
	}
}

type Source struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

func (a *App) sources(w http.ResponseWriter, r *http.Request, phone Phone, _ []byte) {
	records := a.Store.view()
	sources := make([]Source, 0, len(records.Macs))
	for _, mac := range records.Macs {
		sources = append(sources, Source{mac.ID, mac.Name})
	}
	slices.SortFunc(sources, func(a, b Source) int {
		if names := strings.Compare(a.Name, b.Name); names != 0 {
			return names
		}
		return strings.Compare(a.ID, b.ID)
	})
	writeJSON(w, 200, struct {
		Sources  []Source `json:"sources"`
		Selected string   `json:"selectedId"`
		// Whether the relay pushes Live Activity updates. The phone reads it
		// on every refresh to know how long its activity stays current.
		Push bool `json:"push"`
	}{sources, phone.MacID, records.Push.active()})
}

func (a *App) selectSource(w http.ResponseWriter, r *http.Request, phone Phone, body []byte) {
	var input struct{ ID string }
	if json.Unmarshal(body, &input) != nil || len(input.ID) != 22 {
		http.Error(w, "invalid Mac", 400)
		return
	}
	err := a.Store.update(func(records *Records) error {
		current, ok := records.Phones[phone.ID]
		if !ok {
			return errRemoved
		}
		if _, ok := records.Macs[input.ID]; !ok {
			return errors.New("unknown Mac")
		}
		current.MacID = input.ID
		records.Phones[phone.ID] = current
		return nil
	})
	if err != nil {
		http.Error(w, "could not select this Mac", 409)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (a *App) snapshot(w http.ResponseWriter, r *http.Request, phone Phone, body []byte) {
	if len(body) != 0 {
		http.Error(w, "unexpected request body", 400)
		return
	}
	mac, ok := a.Store.view().Macs[phone.MacID]
	if !ok {
		http.Error(w, "select a Mac first", 409)
		return
	}
	release, ok := a.claimUpstream(phone.ID)
	if !ok {
		http.Error(w, "a request from this phone is already in progress", 429)
		return
	}
	defer release()
	select {
	case a.upstreamSlots <- struct{}{}:
		defer func() { <-a.upstreamSlots }()
	default:
		http.Error(w, "relay is busy", 429)
		return
	}
	data, err := a.Mac.snapshot(r.Context(), mac, r.Method == http.MethodPost)
	a.answerSnapshot(w, phone, mac, data, err)
}

// waitSlots is how many requests the relay holds open at Macs at once.
const waitSlots = 32

// wait answers with the Mac's snapshot once it differs from the revision the
// phone holds, or after about 20 seconds with the current one. It runs beside
// the phone's other requests, so a pull to refresh is never refused because
// the phone is already waiting.
func (a *App) wait(w http.ResponseWriter, r *http.Request, phone Phone, body []byte) {
	var input struct {
		After string `json:"after"`
	}
	if decodeStrict(body, &input) != nil || !isRevision(input.After) {
		http.Error(w, "after must be a snapshot revision", 400)
		return
	}
	mac, ok := a.Store.view().Macs[phone.MacID]
	if !ok {
		http.Error(w, "select a Mac first", 409)
		return
	}
	release, ok := a.claimUpstream(phone.ID + "/wait")
	if !ok {
		http.Error(w, "this phone is already waiting", 429)
		return
	}
	defer release()
	data, err := a.nextShared(r.Context(), mac, input.After)
	if errors.Is(err, errRelayBusy) {
		http.Error(w, err.Error(), 429)
		return
	}
	a.answerSnapshot(w, phone, mac, data, err)
}

// isRevision reports whether s is a revision as Codenotch writes them: 32
// lowercase hex digits.
func isRevision(s string) bool {
	if len(s) != 32 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func (a *App) answerSnapshot(w http.ResponseWriter, phone Phone, mac Mac, data []byte, err error) {
	switch {
	case errors.Is(err, errMacDeclined):
		// 424: the relay accepted the phone, but the Mac refused the relay.
		http.Error(w, err.Error(), http.StatusFailedDependency)
		return
	case errors.Is(err, errMacBusy):
		http.Error(w, err.Error(), http.StatusTooManyRequests)
		return
	case err != nil:
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	records := a.Store.view()
	phoneNow, ok := records.Phones[phone.ID]
	if !ok || phoneNow.MacID != mac.ID {
		http.Error(w, "device access changed", 401)
		return
	}
	snapshot, err := parseSnapshot(data)
	if err != nil {
		http.Error(w, err.Error(), 502)
		return
	}
	// Last-use metadata is useful for the dashboard, even without a snapshot cache.
	a.touchMac(mac)
	writeJSON(w, 200, snapshot.phoneJSON())
}

// registerActivity stores where to push a phone's Live Activity. The relay
// takes registrations while push is off too, so switching it on in the
// dashboard reaches activities that are already running.
func (a *App) registerActivity(w http.ResponseWriter, r *http.Request, phone Phone, body []byte) {
	var input struct {
		Token          string
		Environment    string
		Key            []byte
		IslandTrailing string
		PinnedID       *string
		Background     string
		StartedAt      int64
	}
	now := time.Now()
	err := decodeStrict(body, &input)
	token, tokenOK := pushToken(input.Token)
	started := time.Unix(input.StartedAt, 0)
	pinned := ""
	if input.PinnedID != nil {
		pinned = *input.PinnedID
	}
	if err != nil || !tokenOK ||
		(input.Environment != "sandbox" && input.Environment != "production") || len(input.Key) != 32 ||
		(input.IslandTrailing != "secondRing" && input.IslandTrailing != "percentage") ||
		(input.Background != "backdrop" && input.Background != "glass") ||
		(input.PinnedID != nil && (pinned == "" || len(pinned) > 64 || !utf8.ValidString(pinned) ||
			strings.IndexFunc(pinned, unicode.IsControl) >= 0)) ||
		started.Before(now.Add(-activityLife)) || started.After(now.Add(time.Minute)) {
		http.Error(w, "invalid Live Activity registration", 400)
		return
	}
	activity := LiveActivity{Token: token, Environment: input.Environment, Key: input.Key,
		IslandTrailing: input.IslandTrailing, PinnedID: pinned, Background: input.Background, StartedAt: started}
	if err := a.Store.setActivity(phone.ID, activity); err != nil {
		if errors.Is(err, errRemoved) {
			http.Error(w, "device authentication required", 401)
			return
		}
		http.Error(w, "could not register the Live Activity", 500)
		return
	}
	push := a.Store.view().Push.active()
	if push && a.Push != nil {
		a.Push.wake(phone.ID)
	}
	writeJSON(w, 200, map[string]bool{"push": push})
}

// unregisterActivity forgets a phone's Live Activity. With a token in the
// body, only that activity goes: the phone forgets an activity that ended
// while it may already be registering the one that replaced it, and the two
// requests can arrive in either order.
func (a *App) unregisterActivity(w http.ResponseWriter, r *http.Request, phone Phone, body []byte) {
	token := ""
	if len(body) != 0 {
		var input struct{ Token string }
		var ok bool
		err := decodeStrict(body, &input)
		if token, ok = pushToken(input.Token); err != nil || !ok {
			http.Error(w, "invalid Live Activity", 400)
			return
		}
	}
	if err := a.Store.clearActivity(phone.ID, token); err != nil {
		http.Error(w, "could not forget the Live Activity", 500)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// decodeStrict reads one JSON value with no unknown fields and nothing after it.
func decodeStrict(body []byte, v any) error {
	d := json.NewDecoder(bytes.NewReader(body))
	d.DisallowUnknownFields()
	if err := d.Decode(v); err != nil {
		return err
	}
	if d.Decode(new(any)) != io.EOF {
		return errors.New("unexpected data after request")
	}
	return nil
}

// pushToken normalizes an APNs device token: hex, 16 to 100 bytes.
func pushToken(token string) (string, bool) {
	token = strings.ToLower(token)
	raw, err := hex.DecodeString(token)
	return token, err == nil && len(raw) >= 16 && len(raw) <= 100
}

type Page struct {
	Phones   []Phone
	Macs     []Mac
	Push     PushView
	Error    string
	Settings bool   // open the Settings sheet, with any error shown in it
	Linking  bool   // open the Link a computer sheet, with any error shown in it
	Zone     string // the time zone times are shown in; empty for each computer's own
	Invite   string
	QR       template.URL
	draft    *PushSettings // push settings as submitted, shown back after a failed save
}

// PushView is what the dashboard shows of the push settings: never the key.
type PushView struct {
	Enabled, Active, HasKey bool
	TeamID, KeyID, BundleID string
	Checked                 time.Time
	Live                    int // phones with a registered Live Activity
}

func (a *App) adminHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) { a.show(w, Page{}, 200) })
	assets := http.FileServer(http.FS(web))
	for _, file := range []string{"/web/styles.css", "/web/dashboard.js", "/web/orbitron.ttf"} {
		mux.Handle("GET "+file, assets)
	}
	mux.HandleFunc("GET /admin/revision", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"revision": revision(a.Store.view())})
	})
	mux.HandleFunc("POST /admin/invite", a.adminInvite)
	mux.HandleFunc("POST /admin/mac", a.adminMac)
	mux.HandleFunc("POST /admin/revoke", a.adminRevoke)
	mux.HandleFunc("POST /admin/push", a.adminPush)
	mux.HandleFunc("POST /admin/timezone", a.adminTimeZone)
	safe := http.NewCrossOriginProtection().Handler(mux)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.EqualFold(r.Host, a.AdminHost) {
			http.Error(w, "unknown admin host", 421)
			return
		}
		if a.AdminToken != "" && subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Relay-Admin-Token")), []byte(a.AdminToken)) != 1 {
			http.Error(w, "open the dashboard through its sign-in proxy", 403)
			return
		}
		if r.Method == http.MethodPost && (r.URL.RawQuery != "" || r.Header.Get("Origin") != a.AdminOrigin) {
			http.Error(w, "invalid admin request origin", 403)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		// Browsers send "Origin: null" on form posts from a no-referrer page, which the
		// Origin check above would reject. same-origin keeps it and leaks nothing cross-site.
		w.Header().Set("Referrer-Policy", "same-origin")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'self'; img-src data:; font-src 'self'; script-src 'self'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
		safe.ServeHTTP(w, r)
	})
}

// adminInvite answers the dashboard script with JSON, so the code opens in a
// sheet and reloading the page never posts again. Without the script, the
// form post gets the page back with the sheet open.
func (a *App) adminInvite(w http.ResponseWriter, r *http.Request) {
	script := r.Header.Get("Accept") == "application/json"
	fail := func(message string, status int) {
		if script {
			writeJSON(w, status, map[string]string{"error": message})
		} else {
			a.show(w, Page{Error: message}, status)
		}
	}
	code, err := a.Store.invite(time.Now())
	if err != nil {
		fail(err.Error(), 429)
		return
	}
	values := url.Values{"url": {a.DeviceOrigin}, "code": {code}}
	link := "codenotchlive://relay-pair?" + values.Encode()
	png, err := qrcode.Encode(link, qrcode.Medium, 236)
	if err != nil {
		fail("Could not create a pairing QR code.", 500)
		return
	}
	qr := "data:image/png;base64," + base64.StdEncoding.EncodeToString(png)
	if script {
		// No phone can have used the code yet, so this revision is the one to watch from.
		writeJSON(w, 200, map[string]any{"link": link, "qr": qr, "expiresIn": int(inviteLifetime.Seconds()),
			"revision": revision(a.Store.view())})
		return
	}
	a.show(w, Page{Invite: link, QR: template.URL(qr)}, 200)
}

// revision changes whenever a phone or Mac is added or removed. While a
// pairing code is open, the dashboard polls it and reloads on a change.
func revision(records Records) string {
	digest := sha256.New()
	for _, id := range slices.Sorted(maps.Keys(records.Phones)) {
		fmt.Fprintf(digest, "phone %s\n", id)
	}
	for _, id := range slices.Sorted(maps.Keys(records.Macs)) {
		fmt.Fprintf(digest, "mac %s\n", id)
	}
	return hex.EncodeToString(digest.Sum(nil)[:12])
}

func (a *App) adminMac(w http.ResponseWriter, r *http.Request) {
	if parseForm(w, r) != nil {
		a.show(w, Page{Error: "Invalid pairing link.", Linking: true}, 400)
		return
	}
	// Check capacity before pairing spends the Mac's one-time code. Re-linking a
	// Mac that is already linked replaces its pairing, so it never counts as new.
	address, _, err := a.Mac.parseLink(r.PostForm.Get("link"))
	if err != nil {
		a.show(w, Page{Error: err.Error(), Linking: true}, 400)
		return
	}
	if macs := a.Store.view().Macs; len(macs) >= 20 && !slices.ContainsFunc(slices.Collect(maps.Values(macs)),
		func(mac Mac) bool { return mac.Address == address }) {
		a.show(w, Page{Error: "This relay already has 20 computers.", Linking: true}, 409)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	mac, err := a.Mac.pair(ctx, r.PostForm.Get("link"))
	if err == nil {
		err = a.Store.linkMac(mac, 20)
	}
	if err != nil {
		a.show(w, Page{Error: err.Error(), Linking: true}, 400)
		return
	}
	http.Redirect(w, r, "/", http.StatusSeeOther)
}

func (a *App) adminRevoke(w http.ResponseWriter, r *http.Request) {
	if parseForm(w, r) != nil {
		a.show(w, Page{Error: "Invalid revoke request."}, 400)
		return
	}
	err := a.Store.update(func(records *Records) error {
		id := r.PostForm.Get("id")
		switch r.PostForm.Get("kind") {
		case "phone":
			delete(records.Phones, id)
		case "mac":
			delete(records.Macs, id)
			for key, phone := range records.Phones {
				if phone.MacID == id {
					phone.MacID = ""
					records.Phones[key] = phone
				}
			}
		default:
			return errors.New("invalid revoke request")
		}
		return nil
	})
	if err != nil {
		a.show(w, Page{Error: "Could not revoke access."}, 400)
		return
	}
	http.Redirect(w, r, "/", http.StatusSeeOther)
}

var errPushChanged = errors.New("push settings changed")

// adminPush saves the APNs settings. Turning push on checks the key with
// Apple first, so a mistake shows here rather than as silent phones.
func (a *App) adminPush(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 32<<10)
	err := r.ParseMultipartForm(32 << 10)
	if errors.Is(err, http.ErrNotMultipart) {
		err = r.ParseForm()
	}
	if err != nil {
		a.show(w, Page{Error: "Invalid push settings.", Settings: true}, 400)
		return
	}
	if r.PostForm.Get("action") == "remove" {
		if err := a.Store.update(func(records *Records) error { records.Push = PushSettings{}; return nil }); err != nil {
			a.show(w, Page{Error: "Could not remove the key.", Settings: true}, 500)
			return
		}
		log.Print("Live Activity push is off and its key was removed")
		http.Redirect(w, r, "/#settings", http.StatusSeeOther)
		return
	}
	before := a.Store.view().Push
	next := before
	next.Enabled = r.PostForm.Get("enabled") == "on"
	next.TeamID = strings.ToUpper(strings.TrimSpace(r.PostForm.Get("team")))
	next.KeyID = strings.ToUpper(strings.TrimSpace(r.PostForm.Get("keyId")))
	next.BundleID = strings.TrimSpace(r.PostForm.Get("bundle"))
	if file, _, err := r.FormFile("key"); err == nil {
		data, err := io.ReadAll(io.LimitReader(file, 8<<10))
		file.Close()
		if err != nil {
			a.show(w, Page{Error: "Could not read the key file.", Settings: true, draft: &next}, 400)
			return
		}
		if len(bytes.TrimSpace(data)) > 0 {
			if _, err := parseAPNsKey(data); err != nil {
				a.show(w, Page{Error: err.Error(), Settings: true, draft: &next}, 400)
				return
			}
			next.Key, next.Checked = data, time.Time{}
		}
	}
	if next.Enabled {
		client, err := a.makeAPNs(next)
		if err == nil {
			ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
			err = client.check(ctx)
			cancel()
		}
		if err != nil {
			a.show(w, Page{Error: err.Error() + ".", Settings: true, draft: &next}, 400)
			return
		}
		next.Checked = time.Now()
	}
	// Apple's check takes a moment. Settings saved or removed in another
	// window meanwhile win, rather than being quietly put back.
	err = a.Store.update(func(records *Records) error {
		if records.Push.Enabled != before.Enabled || records.Push.fingerprint() != before.fingerprint() {
			return errPushChanged
		}
		records.Push = next
		return nil
	})
	if errors.Is(err, errPushChanged) {
		a.show(w, Page{Error: "The push settings changed in another window while Apple checked the key. Look them over and save again.", Settings: true}, 409)
		return
	}
	if err != nil {
		a.show(w, Page{Error: "Could not save the push settings.", Settings: true, draft: &next}, 500)
		return
	}
	if next.Enabled {
		log.Printf("Live Activity push is on for %s", next.BundleID)
		if a.Push != nil {
			a.Push.wake("")
		}
	} else {
		log.Print("Live Activity push is off")
	}
	http.Redirect(w, r, "/#settings", http.StatusSeeOther)
}

// adminTimeZone sets the zone the dashboard shows times in. The script posts
// it and changes the times in place; without the script, the page comes back
// with Settings open.
func (a *App) adminTimeZone(w http.ResponseWriter, r *http.Request) {
	script := r.Header.Get("Accept") == "application/json"
	fail := func(message string, status int) {
		if script {
			writeJSON(w, status, map[string]string{"error": message})
		} else {
			a.show(w, Page{Error: message, Settings: true}, status)
		}
	}
	if parseForm(w, r) != nil {
		fail("Invalid time zone.", 400)
		return
	}
	zone, ok := dashboardZone(r.PostForm.Get("zone"))
	if !ok {
		fail("The relay doesn’t know that time zone.", 400)
		return
	}
	if err := a.Store.update(func(records *Records) error { records.TimeZone = zone; return nil }); err != nil {
		fail("Could not save the time zone.", 500)
		return
	}
	if script {
		writeJSON(w, 200, map[string]string{"zone": zone})
		return
	}
	http.Redirect(w, r, "/#settings", http.StatusSeeOther)
}

func (a *App) show(w http.ResponseWriter, view Page, status int) {
	records := a.Store.view()
	view.Zone = records.TimeZone
	push := records.Push
	view.Push = PushView{Enabled: push.Enabled, Active: push.active(), HasKey: len(push.Key) > 0,
		TeamID: push.TeamID, KeyID: push.KeyID, BundleID: push.BundleID, Checked: push.Checked}
	if view.Push.TeamID == "" && view.Push.BundleID == "" {
		view.Push.TeamID, view.Push.BundleID = a.DefaultTeam, a.DefaultBundle
	}
	if d := view.draft; d != nil {
		view.Push.Enabled, view.Push.TeamID, view.Push.KeyID, view.Push.BundleID = d.Enabled, d.TeamID, d.KeyID, d.BundleID
	}
	for _, phone := range records.Phones {
		view.Phones = append(view.Phones, phone)
		if phone.Activity.registered() {
			view.Push.Live++
		}
	}
	for _, mac := range records.Macs {
		view.Macs = append(view.Macs, mac)
	}
	slices.SortFunc(view.Phones, func(a, b Phone) int { return b.LastUsed.Compare(a.LastUsed) })
	slices.SortFunc(view.Macs, func(a, b Mac) int { return strings.Compare(a.Name, b.Name) })
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(status)
	if err := page.Execute(w, view); err != nil {
		log.Print("admin template error")
	}
}

func decode(w http.ResponseWriter, r *http.Request, output any) error {
	if r.Header.Get("Content-Type") != "application/json" {
		return errors.New("expected JSON")
	}
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32<<10))
	d.DisallowUnknownFields()
	if err := d.Decode(output); err != nil {
		return err
	}
	if err := d.Decode(new(any)); err != io.EOF {
		return errors.New("unexpected data after request")
	}
	return nil
}

func parseForm(w http.ResponseWriter, r *http.Request) error {
	r.Body = http.MaxBytesReader(w, r.Body, 4096)
	return r.ParseForm()
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
