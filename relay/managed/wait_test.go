package main

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ed25519"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// A wait names the revision in the signed URI, and the Mac's answer is bound
// to the path alone, as Codenotch reads both.
func TestWaitSignsTheRevisionIntoTheURI(t *testing.T) {
	secret := make([]byte, 32)
	rand.Read(secret)
	device := randomBytesHex(16)
	revision := strings.Repeat("0a", 16)
	snapshot := []byte(`{"server":{"revision":"` + strings.Repeat("0b", 16) + `"},"providers":[]}`)
	mac := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		signKey, _ := hkdf.Key(sha256.New, secret, nil, "codenotch/v3/sig", 32)
		encKey, _ := hkdf.Key(sha256.New, secret, nil, "codenotch/v3/enc", 32)
		ts, nonce := r.Header.Get("X-CN-Timestamp"), r.Header.Get("X-CN-Nonce")
		empty := sha256.Sum256(nil)
		signing := strings.Join([]string{ts, nonce, r.Method, r.URL.RequestURI(), hex.EncodeToString(empty[:])}, ".")
		if r.URL.Path != "/api/v3/snapshot" || r.URL.RawQuery != "after="+revision ||
			r.Header.Get("X-CN-Signature") != hex.EncodeToString(macHMAC(signKey, []byte(signing))) {
			http.Error(w, "unexpected request", 400)
			return
		}
		block, _ := aes.NewCipher(encKey)
		gcm, _ := cipher.NewGCM(block)
		gcmNonce := make([]byte, gcm.NonceSize())
		rand.Read(gcmNonce)
		aad := strings.Join([]string{"v3", "res", ts, nonce, r.Method, r.URL.Path, device, "200"}, "|")
		w.Write([]byte(base64.StdEncoding.EncodeToString(gcm.Seal(gcmNonce, gcmNonce, snapshot, []byte(aad)))))
	}))
	defer mac.Close()

	client := newMacClient(nil)
	got, err := client.request(context.Background(), client.Wait, strings.TrimPrefix(mac.URL, "http://"), device,
		"/api/v3/snapshot", "after="+revision, http.MethodGet, nil, secret, false)
	if err != nil || string(got) != string(snapshot) {
		t.Fatalf("wait returned %q, %v", got, err)
	}
}

// The wait route checks what it is given, and holds a claim of its own: a
// phone that is waiting can still refresh, but can't wait twice.
func TestWaitRouteRunsBesideAPhonesOtherRequests(t *testing.T) {
	store, err := newStore(filepath.Join(t.TempDir(), "relay.json"))
	if err != nil {
		t.Fatal(err)
	}
	public, private, _ := ed25519.GenerateKey(rand.Reader)
	phone := Phone{ID: randomToken(16), Name: "Test iPhone", Key: public, LastUsed: time.Now()}
	mac := Mac{ID: randomToken(16), Name: "Test Mac", Address: "192.168.1.9:8788"}
	if err := store.update(func(r *Records) error {
		r.Phones[phone.ID] = phone
		r.Macs[mac.ID] = mac
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	// No networks: the Mac is out of reach, so a wait that gets past its
	// checks fails at the Mac with 502 rather than being refused.
	app := &App{Store: store, Mac: newMacClient(nil), upstreamSlots: make(chan struct{}, 8),
		waitSlots: make(chan struct{}, waitSlots)}
	device := app.deviceHandler()
	wait := func(body string, wanted int) {
		t.Helper()
		request := httptest.NewRequest("POST", "/v1/device/wait", strings.NewReader(body))
		timestamp, nonce := strconv.FormatInt(time.Now().Unix(), 10), randomBytesHex(16)
		sum := sha256.Sum256([]byte(body))
		message := strings.Join([]string{"codenotchlive/device/v1", phone.ID, "POST", "/v1/device/wait",
			timestamp, nonce, hex.EncodeToString(sum[:])}, "\n")
		request.Header.Set("X-Relay-Device", phone.ID)
		request.Header.Set("X-Relay-Nonce", nonce)
		request.Header.Set("X-Relay-Timestamp", timestamp)
		request.Header.Set("X-Relay-Signature", base64.StdEncoding.EncodeToString(ed25519.Sign(private, []byte(message))))
		result := httptest.NewRecorder()
		device.ServeHTTP(result, request)
		if result.Code != wanted {
			t.Fatalf("wait %s returned %d, wanted %d", body, result.Code, wanted)
		}
	}
	revision := strings.Repeat("0a", 16)
	valid := `{"after":"` + revision + `"}`

	wait(`{"after":"`+strings.ToUpper(revision)+`"}`, 400)
	wait(`{"after":"`+revision[:30]+`"}`, 400)
	wait(`{"after":"`+revision+`","extra":1}`, 400)
	wait(``, 400)
	wait(valid, 409) // no Mac chosen yet

	if err := store.update(func(r *Records) error {
		current := r.Phones[phone.ID]
		current.MacID = mac.ID
		r.Phones[phone.ID] = current
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	release, _ := app.claimUpstream(phone.ID) // a refresh in flight
	wait(valid, http.StatusBadGateway)
	release()
	release, _ = app.claimUpstream(phone.ID + "/wait")
	wait(valid, http.StatusTooManyRequests)
	release()
}

// Phones waiting on one Mac from one revision share a single wait there; the
// wait is dropped only once all of them have gone.
func TestPhonesWaitingOnOneMacShareOneWait(t *testing.T) {
	var mu sync.Mutex
	calls := map[string]int{}
	release := make(chan struct{})
	upstreamGone := make(chan string, 4)
	app := &App{waitSlots: make(chan struct{}, 2)}
	app.macNext = func(ctx context.Context, mac Mac, after string) ([]byte, error) {
		mu.Lock()
		calls[after]++
		mu.Unlock()
		select {
		case <-release:
			return []byte(after), nil
		case <-ctx.Done():
			upstreamGone <- after
			return nil, ctx.Err()
		}
	}
	waiters := func(after string) int {
		app.waitsMu.Lock()
		defer app.waitsMu.Unlock()
		for key, shared := range app.waits {
			if strings.HasSuffix(key, "|"+after) {
				return shared.waiters
			}
		}
		return 0
	}
	settle := func(what string, done func() bool) {
		t.Helper()
		for deadline := time.Now().Add(2 * time.Second); !done(); time.Sleep(time.Millisecond) {
			if time.Now().After(deadline) {
				t.Fatalf("timed out waiting for %s", what)
			}
		}
	}
	mac := Mac{ID: "mac", Address: "192.168.1.9:8788"}
	first, second := strings.Repeat("0a", 16), strings.Repeat("0b", 16)

	type answer struct {
		data []byte
		err  error
	}
	answers := make(chan answer, 2)
	for range 2 {
		go func() {
			data, err := app.nextShared(context.Background(), mac, first)
			answers <- answer{data, err}
		}()
	}
	settle("two phones on one wait", func() bool { return waiters(first) == 2 })

	// A phone gone from a wait others still hold leaves it open.
	leaving, leave := context.WithCancel(context.Background())
	left := make(chan error, 1)
	go func() { _, err := app.nextShared(leaving, mac, first); left <- err }()
	settle("a third phone", func() bool { return waiters(first) == 3 })
	leave()
	if err := <-left; !errors.Is(err, context.Canceled) {
		t.Fatalf("leaving phone got %v", err)
	}

	// Another revision is another wait, and the relay's slots are now full.
	alone, stop := context.WithCancel(context.Background())
	stopped := make(chan error, 1)
	go func() { _, err := app.nextShared(alone, mac, second); stopped <- err }()
	settle("a second wait", func() bool { return waiters(second) == 1 })
	if _, err := app.nextShared(context.Background(), mac, strings.Repeat("0c", 16)); !errors.Is(err, errRelayBusy) {
		t.Fatalf("third wait got %v, wanted errRelayBusy", err)
	}

	// The last phone leaving a wait drops it at the Mac.
	stop()
	<-stopped
	if gone := <-upstreamGone; gone != second {
		t.Fatalf("dropped the wait for %s", gone)
	}

	close(release)
	for range 2 {
		if got := <-answers; got.err != nil || string(got.data) != first {
			t.Fatalf("shared wait answered %q, %v", got.data, got.err)
		}
	}
	mu.Lock()
	defer mu.Unlock()
	if calls[first] != 1 || calls[second] != 1 {
		t.Fatalf("Mac saw %v, wanted one wait for each revision", calls)
	}
	settle("slots freed", func() bool { return len(app.waitSlots) == 0 })
}
