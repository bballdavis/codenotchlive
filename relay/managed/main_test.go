package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestRelayPairingAccessAndRevocation(t *testing.T) {
	path := filepath.Join(t.TempDir(), "relay.json")
	store, err := newStore(path)
	if err != nil {
		t.Fatal(err)
	}
	app := &App{Store: store, DeviceOrigin: "http://192.168.1.2:8794",
		AdminOrigin: "http://127.0.0.1:8795", AdminHost: "127.0.0.1:8795"}
	device, admin := app.deviceHandler(), app.adminHandler()
	send := func(handler http.Handler, request *http.Request, wanted int) *httptest.ResponseRecorder {
		t.Helper()
		result := httptest.NewRecorder()
		handler.ServeHTTP(result, request)
		if result.Code != wanted {
			t.Fatalf("%s %s returned %d, wanted %d", request.Method, request.URL.Path, result.Code, wanted)
		}
		return result
	}
	adminPost := func(path, origin string, body url.Values) *http.Request {
		request := httptest.NewRequest("POST", app.AdminOrigin+path, strings.NewReader(body.Encode()))
		request.Header.Set("Origin", origin)
		request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		return request
	}

	send(device, httptest.NewRequest("GET", "/", nil), 404)
	send(device, adminPost("/admin/invite", app.AdminOrigin, nil), 404)
	send(admin, httptest.NewRequest("GET", app.AdminOrigin+"/v1/device/sources", nil), 404)
	send(admin, httptest.NewRequest("GET", "http://other.invalid/", nil), 421)
	// With Referrer-Policy: no-referrer, browsers send "Origin: null" on the
	// dashboard's own form posts, and the Origin check rejects every action.
	if policy := send(admin, httptest.NewRequest("GET", app.AdminOrigin+"/", nil), 200).
		Header().Get("Referrer-Policy"); policy != "same-origin" {
		t.Fatalf("dashboard Referrer-Policy is %q, wanted same-origin", policy)
	}
	send(admin, httptest.NewRequest("GET", app.AdminOrigin+"/web/dashboard.js", nil), 200)
	send(admin, httptest.NewRequest("GET", app.AdminOrigin+"/web/orbitron.ttf", nil), 200)
	send(admin, adminPost("/admin/invite", "https://other.invalid", nil), 403)
	result := send(admin, adminPost("/admin/invite", app.AdminOrigin, nil), 200)
	link := regexp.MustCompile(`id="invite" readonly value="([^"]+)"`).FindStringSubmatch(result.Body.String())
	if len(link) != 2 || !strings.Contains(result.Body.String(), "data:image/png;base64,") ||
		!strings.Contains(result.Body.String(), `id="invite-sheet" aria-labelledby="invite-title" closedby="any" open>`) {
		t.Fatal("private dashboard did not generate a QR invitation")
	}
	invite, err := url.Parse(strings.ReplaceAll(link[1], "&amp;", "&"))
	if err != nil || invite.Query().Get("url") != app.DeviceOrigin {
		t.Fatal("invalid relay link")
	}
	code := invite.Query().Get("code")
	publicKey, privateKey, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	enroll := func(code string) *http.Request {
		body, _ := json.Marshal(map[string]any{"code": code, "name": "Test iPhone", "publicKey": []byte(publicKey)})
		request := httptest.NewRequest("POST", "/v1/device/enroll", bytes.NewReader(body))
		request.Header.Set("Content-Type", "application/json")
		return request
	}
	expired, err := store.invite(time.Now().Add(-6 * time.Minute))
	if err != nil {
		t.Fatal(err)
	}
	send(device, enroll(expired), 401)
	// Unknown codes are rejected before the shared enrollment budget, so a
	// stream of junk requests cannot lock out a real invite.
	for range 60 {
		send(device, enroll(randomToken(32)), 401)
	}
	attest, err := newAppAttest("ABCDEFGHIJ.com.example.app", "1", false)
	if err != nil {
		t.Fatal(err)
	}
	app.Attest = attest
	send(device, enroll(code), 403)
	app.Attest = nil
	send(device, enroll(code), 401) // a failed attestation spends the invite
	// The dashboard script gets the code as JSON, then polls the revision
	// until a phone pairs.
	scripted := adminPost("/admin/invite", app.AdminOrigin, nil)
	scripted.Header.Set("Accept", "application/json")
	result = send(admin, scripted, 200)
	var issued struct {
		Link, QR, Revision string
		ExpiresIn          int
	}
	if json.Unmarshal(result.Body.Bytes(), &issued) != nil || !strings.HasPrefix(issued.QR, "data:image/png;base64,") ||
		issued.ExpiresIn != 300 || issued.Revision == "" {
		t.Fatalf("dashboard script did not get a pairing code: %s", result.Body)
	}
	if policy := result.Header().Get("Content-Security-Policy"); !strings.Contains(policy, "connect-src 'self'") {
		t.Fatalf("dashboard CSP %q blocks its own requests", policy)
	}
	revisionNow := func() string {
		var reply struct{ Revision string }
		body := send(admin, httptest.NewRequest("GET", app.AdminOrigin+"/admin/revision", nil), 200).Body.Bytes()
		if json.Unmarshal(body, &reply) != nil {
			t.Fatal("invalid revision response")
		}
		return reply.Revision
	}
	if revisionNow() != issued.Revision {
		t.Fatal("the revision changed before a phone paired")
	}
	invite, err = url.Parse(issued.Link)
	if err != nil || invite.Query().Get("url") != app.DeviceOrigin {
		t.Fatal("invalid relay link")
	}
	code = invite.Query().Get("code")
	result = send(device, enroll(code), 201)
	if revisionNow() == issued.Revision {
		t.Fatal("pairing a phone did not change the revision")
	}
	send(device, enroll(code), 401)
	var registration struct{ ID string }
	if json.Unmarshal(result.Body.Bytes(), &registration) != nil || len(registration.ID) != 22 {
		t.Fatal("invalid enrollment response")
	}

	mac := Mac{ID: randomToken(16), Name: "Test Mac"}
	if err := store.update(func(r *Records) error { r.Macs[mac.ID] = mac; return nil }); err != nil {
		t.Fatal(err)
	}
	sign := func(method, path, body, nonce string) *http.Request {
		request := httptest.NewRequest(method, path, strings.NewReader(body))
		timestamp := strconv.FormatInt(time.Now().Unix(), 10)
		sum := sha256.Sum256([]byte(body))
		message := strings.Join([]string{"codenotchlive/device/v1", registration.ID, method,
			path, timestamp, nonce, hex.EncodeToString(sum[:])}, "\n")
		request.Header.Set("X-Relay-Device", registration.ID)
		request.Header.Set("X-Relay-Nonce", nonce)
		request.Header.Set("X-Relay-Timestamp", timestamp)
		request.Header.Set("X-Relay-Signature", base64.StdEncoding.EncodeToString(ed25519.Sign(privateKey, []byte(message))))
		return request
	}
	nonce := "11223344556677889900112233445566"
	const sources = "/v1/device/sources"
	send(device, httptest.NewRequest("GET", sources, nil), 401)
	result = send(device, sign("GET", sources, "", nonce), 200)
	if !strings.Contains(result.Body.String(), "Test Mac") {
		t.Fatal("paired phone did not receive the Mac list")
	}
	send(device, sign("GET", sources, "", nonce), 401)
	app.Attest = attest
	send(device, sign("GET", sources, "", randomBytesHex(16)), 401)
	app.Attest = nil
	choice := `{"id":"` + mac.ID + `"}`
	tampered := sign("PUT", "/v1/device/source", choice, randomBytesHex(16))
	tampered.Body = http.NoBody
	send(device, tampered, 401)
	send(device, sign("PUT", "/v1/device/source", choice, randomBytesHex(16)), 204)

	restored, err := newStore(path)
	if err != nil || restored.view().Phones[registration.ID].MacID != mac.ID {
		t.Fatal("selected Mac did not persist")
	}
	send(admin, adminPost("/admin/revoke", app.AdminOrigin, url.Values{"kind": {"mac"}, "id": {mac.ID}}), 303)
	send(device, sign("GET", "/v1/device/snapshot", "", randomBytesHex(16)), 409)
	send(admin, adminPost("/admin/revoke", app.AdminOrigin, url.Values{"kind": {"phone"}, "id": {registration.ID}}), 303)
	send(device, sign("GET", sources, "", randomBytesHex(16)), 401)
}

func TestMacRefusalsAreReported(t *testing.T) {
	for _, tc := range []struct {
		status int
		want   error
	}{{401, errMacDeclined}, {403, errMacDeclined}, {429, errMacBusy}} {
		mac := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			w.WriteHeader(tc.status)
		}))
		client := newMacClient(nil)
		_, err := client.request(context.Background(), client.HTTP, strings.TrimPrefix(mac.URL, "http://"),
			randomBytesHex(16), "/api/v3/snapshot", "", http.MethodGet, nil, make([]byte, 32), false)
		mac.Close()
		if !errors.Is(err, tc.want) {
			t.Fatalf("HTTP %d from the Mac gave %v, wanted %v", tc.status, err, tc.want)
		}
	}
}

func TestRelinkingAMacKeepsPhoneSelections(t *testing.T) {
	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	first := Mac{ID: randomToken(16), Name: "Studio", Address: "192.168.1.50:8788", DeviceID: "old", Secret: []byte("old")}
	if err := store.linkMac(first, 2); err != nil {
		t.Fatal(err)
	}
	again := Mac{ID: randomToken(16), Name: "Studio", Address: first.Address, DeviceID: "new", Secret: []byte("new")}
	if err := store.linkMac(again, 2); err != nil {
		t.Fatal(err)
	}
	macs := store.view().Macs
	if len(macs) != 1 || macs[first.ID].DeviceID != "new" || string(macs[first.ID].Secret) != "new" {
		t.Fatalf("relinking the same Mac should re-key it in place, got %+v", macs)
	}
	if err := store.linkMac(Mac{ID: randomToken(16), Address: "192.168.1.51:8788"}, 2); err != nil {
		t.Fatal(err)
	}
	if err := store.linkMac(Mac{ID: randomToken(16), Address: "192.168.1.52:8788"}, 2); err == nil {
		t.Fatal("the Mac limit was not enforced")
	}
}

func TestDashboardOutsideLoopbackNeedsProxyToken(t *testing.T) {
	token := strings.Repeat("t", 32)
	for _, tc := range []struct {
		origin, token string
		ok            bool
	}{
		{"http://127.0.0.1:8795", "", true},
		{"http://192.168.1.10:8795", "", false},
		{"http://192.168.1.10:8795", token, false},
		{"https://relay-admin.example.net", "", false},
		{"https://relay-admin.example.net", "short", false},
		{"https://relay-admin.example.net", token, true},
	} {
		u, err := origin(tc.origin, true)
		if err != nil {
			t.Fatal(err)
		}
		if err := adminAccess(u, tc.token); (err == nil) != tc.ok {
			t.Fatalf("adminAccess(%s, %q) = %v, wanted ok=%v", tc.origin, tc.token, err, tc.ok)
		}
	}

	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	app := &App{Store: store, AdminOrigin: "https://relay-admin.example.net",
		AdminHost: "relay-admin.example.net", AdminToken: token}
	request := func(header string) int {
		r := httptest.NewRequest("GET", app.AdminOrigin+"/", nil)
		if header != "" {
			r.Header.Set("X-Relay-Admin-Token", header)
		}
		w := httptest.NewRecorder()
		app.adminHandler().ServeHTTP(w, r)
		return w.Code
	}
	if request("") != 403 || request(strings.Repeat("x", 32)) != 403 || request(token) != 200 {
		t.Fatal("the dashboard must require the proxy token when one is configured")
	}
}

func TestNonceLimitIsPerPhone(t *testing.T) {
	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	busy, quiet := randomToken(16), randomToken(16)
	if err := store.update(func(r *Records) error {
		r.Phones[busy] = Phone{ID: busy, LastUsed: now}
		r.Phones[quiet] = Phone{ID: quiet, LastUsed: now}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	for range maxNoncesPerPhone {
		if _, ok := store.recordRequest(busy, randomBytesHex(16), now); !ok {
			t.Fatal("a phone was refused below its nonce limit")
		}
	}
	if _, ok := store.recordRequest(busy, randomBytesHex(16), now); ok {
		t.Fatal("the per-phone nonce limit was not enforced")
	}
	if _, ok := store.recordRequest(quiet, randomBytesHex(16), now); !ok {
		t.Fatal("one busy phone locked out another")
	}
	nonce := randomBytesHex(16)
	store.recordRequest(quiet, nonce, now)
	// The latest acceptable replay is 121 s after first use (timestamp window
	// of +/-60 s plus rounding), so the nonce must still be remembered then.
	if _, ok := store.recordRequest(quiet, nonce, now.Add(121*time.Second)); ok {
		t.Fatal("a nonce was forgotten while its timestamp could still pass")
	}
	if _, ok := store.recordRequest(busy, randomBytesHex(16), now.Add(4*time.Minute)); !ok {
		t.Fatal("expired nonces were not pruned")
	}
}

func TestBuildNumbers(t *testing.T) {
	floor, _ := buildNumber("12")
	for build, want := range map[string]bool{"12": true, "12.0": true, "13": true, "12.1": true,
		"11": false, "9.99": false, "": false, "12a": false, "1.-2": false, "012": false} {
		parsed, ok := buildNumber(build)
		if got := ok && slices.Compare(parsed, floor) >= 0; got != want {
			t.Fatalf("build %q against minimum 12: got %v, wanted %v", build, got, want)
		}
	}
}

func TestDashboardTimeZone(t *testing.T) {
	path := filepath.Join(t.TempDir(), "relay.json")
	store, err := newStore(path)
	if err != nil {
		t.Fatal(err)
	}
	used := time.Date(2026, 12, 6, 16, 15, 0, 0, time.UTC)
	if err := store.update(func(records *Records) error {
		records.Phones["phone"] = Phone{ID: "phone", Name: "iPhone", LastUsed: used}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	app := &App{Store: store, AdminOrigin: "http://127.0.0.1:8795", AdminHost: "127.0.0.1:8795"}
	admin := app.adminHandler()
	page := func() string {
		result := httptest.NewRecorder()
		admin.ServeHTTP(result, httptest.NewRequest("GET", app.AdminOrigin+"/", nil))
		return result.Body.String()
	}
	post := func(zone string, script bool, origin string) *httptest.ResponseRecorder {
		request := httptest.NewRequest("POST", app.AdminOrigin+"/admin/timezone", strings.NewReader(url.Values{"zone": {zone}}.Encode()))
		request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		request.Header.Set("Origin", origin)
		if script {
			request.Header.Set("Accept", "application/json")
		}
		result := httptest.NewRecorder()
		admin.ServeHTTP(result, request)
		return result
	}

	html := page()
	if !strings.Contains(html, `<time datetime="2026-12-06T16:15:00Z" data-when>Dec 6, 2026 · 16:15 UTC</time>`) ||
		!strings.Contains(html, `<body data-zone="">`) || !strings.Contains(html, `id="zone-badge">Automatic<`) {
		t.Fatal("with no zone set, times should be written in UTC for the script to show in each computer's zone")
	}
	if result := post("America/Chicago", false, "https://elsewhere.example"); result.Code != 403 {
		t.Fatalf("a cross-origin post returned %d", result.Code)
	}
	if result := post("America/Chicago", false, app.AdminOrigin); result.Code != 303 || result.Header().Get("Location") != "/#settings" {
		t.Fatalf("saving a zone returned %d to %q", result.Code, result.Header().Get("Location"))
	}
	html = page()
	if !strings.Contains(html, `data-when>Dec 6, 2026 · 10:15 CST</time>`) || !strings.Contains(html, `<body data-zone="America/Chicago">`) ||
		!strings.Contains(html, `id="zone-badge">Chicago<`) || !strings.Contains(html, `<option value="America/Chicago" selected>`) {
		t.Fatal("a saved zone should set the times, the badge and the menu")
	}
	for _, zone := range []string{"Mars/Olympus_Mons", "Local", "local", "../../etc/passwd", "/etc/localtime", strings.Repeat("A", 65)} {
		result := post(zone, true, app.AdminOrigin)
		var reply map[string]string
		if result.Code != 400 || json.Unmarshal(result.Body.Bytes(), &reply) != nil || reply["error"] == "" {
			t.Fatalf("zone %q returned %d: %s", zone, result.Code, result.Body)
		}
	}
	if result := post(" Asia/Kolkata ", true, app.AdminOrigin); result.Code != 200 || !strings.Contains(result.Body.String(), `{"zone":"Asia/Kolkata"}`) {
		t.Fatalf("the script's save returned %d: %s", result.Code, result.Body)
	}
	reopened, err := newStore(path)
	if err != nil || reopened.view().TimeZone != "Asia/Kolkata" {
		t.Fatalf("the zone wasn't kept: %v", err)
	}
	if result := post("", true, app.AdminOrigin); result.Code != 200 || store.view().TimeZone != "" {
		t.Fatalf("going back to Automatic returned %d", result.Code)
	}
	if html := page(); !strings.Contains(html, "16:15 UTC") {
		t.Fatal("Automatic should go back to UTC stand-ins")
	}
}
