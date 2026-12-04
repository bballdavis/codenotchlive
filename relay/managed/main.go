package main

import (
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
	"unicode/utf8"

	qrcode "github.com/skip2/go-qrcode"
)

//go:embed web/*
var web embed.FS
var page = template.Must(template.New("admin.html").Funcs(template.FuncMap{
	"when": func(t time.Time) string {
		if t.IsZero() {
			return "Never"
		}
		return t.UTC().Format("Jan 2, 2006 · 15:04 UTC")
	},
}).ParseFS(web, "web/admin.html"))

type App struct {
	Store         *Store
	Mac           MacClient
	DeviceOrigin  string
	AdminOrigin   string
	AdminHost     string
	AdminToken    string
	Attest        *appAttest
	upstreamSlots chan struct{}
	inviteLimit   minuteLimit
	busyMu        sync.Mutex
	busy          map[string]bool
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
		AdminOrigin: admin.String(), AdminHost: admin.Host, AdminToken: adminToken, Attest: attest, upstreamSlots: make(chan struct{}, 8)}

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
	}{sources, phone.MacID})
}

func (a *App) selectSource(w http.ResponseWriter, r *http.Request, phone Phone, body []byte) {
	var input struct{ ID string }
	if json.Unmarshal(body, &input) != nil || len(input.ID) != 22 {
		http.Error(w, "invalid Mac", 400)
		return
	}
	err := a.Store.update(func(records Records) error {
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
	// The phone gets what it would get on the Mac's network: quotas, token
	// history, project costs and live sessions. Only known top-level fields pass.
	var snapshot map[string]json.RawMessage
	var providers, sessions []map[string]json.RawMessage
	if json.Unmarshal(data, &snapshot) != nil || len(snapshot["server"]) == 0 ||
		json.Unmarshal(snapshot["providers"], &providers) != nil || providers == nil ||
		(snapshot["sessions"] != nil && json.Unmarshal(snapshot["sessions"], &sessions) != nil) {
		http.Error(w, "invalid usage snapshot", 502)
		return
	}
	if sessions == nil {
		sessions = []map[string]json.RawMessage{}
	}
	clean := map[string]any{
		"server": snapshot["server"], "providers": providers, "sessions": sessions,
	}
	if settings := snapshot["ringSettings"]; settings != nil {
		clean["ringSettings"] = settings
	}
	// Last-use metadata is useful for the dashboard, even without a snapshot cache.
	if time.Since(mac.LastUsed) >= time.Minute {
		_ = a.Store.update(func(records Records) error {
			current, ok := records.Macs[mac.ID]
			if !ok {
				return errRemoved
			}
			current.LastUsed = time.Now()
			records.Macs[mac.ID] = current
			return nil
		})
	}
	writeJSON(w, 200, clean)
}

type Page struct {
	Phones []Phone
	Macs   []Mac
	Error  string
	Invite string
	QR     template.URL
}

func (a *App) adminHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) { a.show(w, Page{}, 200) })
	assets := http.FileServer(http.FS(web))
	for _, file := range []string{"/web/styles.css", "/web/dashboard.js"} {
		mux.Handle("GET "+file, assets)
	}
	mux.HandleFunc("GET /admin/revision", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]string{"revision": revision(a.Store.view())})
	})
	mux.HandleFunc("POST /admin/invite", a.adminInvite)
	mux.HandleFunc("POST /admin/mac", a.adminMac)
	mux.HandleFunc("POST /admin/revoke", a.adminRevoke)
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
		w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'self'; img-src data:; script-src 'self'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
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
		a.show(w, Page{Error: "Invalid Mac pairing link."}, 400)
		return
	}
	// Check capacity before pairing spends the Mac's one-time code. Re-linking a
	// Mac that is already linked replaces its pairing, so it never counts as new.
	address, _, err := a.Mac.parseLink(r.PostForm.Get("link"))
	if err != nil {
		a.show(w, Page{Error: err.Error()}, 400)
		return
	}
	if macs := a.Store.view().Macs; len(macs) >= 20 && !slices.ContainsFunc(slices.Collect(maps.Values(macs)),
		func(mac Mac) bool { return mac.Address == address }) {
		a.show(w, Page{Error: "This relay already has 20 Macs."}, 409)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	mac, err := a.Mac.pair(ctx, r.PostForm.Get("link"))
	if err == nil {
		err = a.Store.linkMac(mac, 20)
	}
	if err != nil {
		a.show(w, Page{Error: err.Error()}, 400)
		return
	}
	http.Redirect(w, r, "/", http.StatusSeeOther)
}

func (a *App) adminRevoke(w http.ResponseWriter, r *http.Request) {
	if parseForm(w, r) != nil {
		a.show(w, Page{Error: "Invalid revoke request."}, 400)
		return
	}
	err := a.Store.update(func(records Records) error {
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

func (a *App) show(w http.ResponseWriter, view Page, status int) {
	records := a.Store.view()
	for _, phone := range records.Phones {
		view.Phones = append(view.Phones, phone)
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
