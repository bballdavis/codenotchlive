package main

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"
)

var (
	errMacDeclined = errors.New("the computer declined the Phone Link request")
	errMacBusy     = errors.New("the computer is busy; try again shortly")
)

type MacClient struct {
	Networks []netip.Prefix
	HTTP     *http.Client
	// Wait carries the requests a Mac holds open until its readings change,
	// so a phone following along never takes a connection a refresh needs.
	Wait *http.Client
}

func newMacClient(networks []netip.Prefix) MacClient {
	noRedirect := func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	return MacClient{Networks: networks, HTTP: &http.Client{
		Timeout:       29 * time.Second,
		Transport:     &http.Transport{MaxIdleConns: 16, MaxConnsPerHost: 4, IdleConnTimeout: 30 * time.Second},
		CheckRedirect: noRedirect,
	}, Wait: &http.Client{
		Timeout:       29 * time.Second,
		Transport:     &http.Transport{MaxIdleConns: waitSlots, MaxConnsPerHost: waitSlots, IdleConnTimeout: 30 * time.Second},
		CheckRedirect: noRedirect,
	}}
}

func (c MacClient) allowed(host string) bool {
	ip, err := netip.ParseAddr(host)
	if err != nil || !ip.Is4() || !ip.IsPrivate() {
		return false
	}
	for _, network := range c.Networks {
		if network.Contains(ip) {
			return true
		}
	}
	return false
}

// parseLink reads a Codenotch Phone Link v3 pairing link and picks the first
// advertised address inside the relay's configured networks.
func (c MacClient) parseLink(link string) (string, []byte, error) {
	u, err := url.Parse(strings.TrimSpace(link))
	if err != nil || u.Scheme != "codenotch" || u.Host != "pair" || u.User != nil {
		return "", nil, errors.New("paste a fresh Codenotch Phone Link QR link")
	}
	q := u.Query()
	hosts := strings.Split(q.Get("h"), ",")
	var host string
	for _, candidate := range hosts {
		if c.allowed(candidate) {
			host = candidate
			break
		}
	}
	port, err := strconv.Atoi(q.Get("p"))
	code, codeErr := hex.DecodeString(q.Get("c"))
	if q.Get("v") != "3" || host == "" || port < 1 || port > 65535 || err != nil || codeErr != nil || len(code) != 16 {
		return "", nil, errors.New("the computer’s address must be in the relay’s configured private network, and Phone Link v3 is required")
	}
	return fmt.Sprintf("%s:%d", host, port), code, nil
}

func (c MacClient) pair(ctx context.Context, link string) (Mac, error) {
	address, code, err := c.parseLink(link)
	if err != nil {
		return Mac{}, err
	}
	device := randomBytesHex(16)
	name := "CodeNotchLive Relay"
	input, _ := json.Marshal(map[string]string{"deviceId": device, "name": name, "platform": "web"})
	path := "/api/v3/pair"
	plain, err := c.request(ctx, c.HTTP, address, device, path, "", http.MethodPost, input, code, true)
	if err != nil {
		return Mac{}, err
	}
	var reply struct {
		Paired   bool
		API      int
		DeviceID string
		Server   string
	}
	if json.Unmarshal(plain, &reply) != nil || !reply.Paired || reply.API != 3 || reply.DeviceID != device {
		return Mac{}, errors.New("could not verify the computer’s pairing response")
	}
	secret := macHMAC(code, []byte("codenotch-device-v3:"+device))
	hostname := strings.TrimSpace(reply.Server)
	if hostname == "" {
		hostname = "Computer"
	}
	return Mac{ID: randomToken(16), Name: hostname, Address: address, DeviceID: device, Secret: secret}, nil
}

func (c MacClient) snapshot(ctx context.Context, mac Mac, refresh bool) ([]byte, error) {
	host := strings.SplitN(mac.Address, ":", 2)[0]
	if !c.allowed(host) {
		return nil, errors.New("the computer is outside the configured network")
	}
	method, path := http.MethodGet, "/api/v3/snapshot"
	if refresh {
		method, path = http.MethodPost, "/api/v3/refresh"
	}
	return c.request(ctx, c.HTTP, mac.Address, mac.DeviceID, path, "", method, nil, mac.Secret, false)
}

// next asks the Mac for its snapshot once its revision differs from after.
// The Mac holds the request up to 20 seconds, then answers with the current
// one. A Codenotch from before revisions answers at once.
func (c MacClient) next(ctx context.Context, mac Mac, after string) ([]byte, error) {
	host := strings.SplitN(mac.Address, ":", 2)[0]
	if !c.allowed(host) {
		return nil, errors.New("the computer is outside the configured network")
	}
	client := c.Wait
	if client == nil {
		client = c.HTTP
	}
	return c.request(ctx, client, mac.Address, mac.DeviceID, "/api/v3/snapshot", "after="+after,
		http.MethodGet, nil, mac.Secret, false)
}

// request signs and sends one Phone Link call. The query is part of the
// signed URI but not of the encryption's associated data, as Codenotch reads
// them.
func (c MacClient) request(ctx context.Context, client *http.Client, address, device, path, query, method string,
	payload, key []byte, pairing bool) ([]byte, error) {
	uri := path
	if query != "" {
		uri += "?" + query
	}
	ts, nonce := strconv.FormatInt(time.Now().Unix(), 10), randomBytesHex(16)
	purpose := ""
	if pairing {
		purpose = "pair-"
	}
	signKey, err := hkdf.Key(sha256.New, key, nil, "codenotch/v3/"+purpose+"sig", 32)
	if err != nil {
		return nil, err
	}
	encKey, err := hkdf.Key(sha256.New, key, nil, "codenotch/v3/"+purpose+"enc", 32)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(encKey)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}

	var body []byte
	if pairing {
		gcmNonce := make([]byte, gcm.NonceSize())
		rand.Read(gcmNonce)
		aad := strings.Join([]string{"v3", "pair-req", ts, nonce, method, path, device}, "|")
		raw := gcm.Seal(gcmNonce, gcmNonce, payload, []byte(aad))
		body = []byte(base64.StdEncoding.EncodeToString(raw))
	}
	digest := sha256.Sum256(body)
	signing := strings.Join([]string{ts, nonce, method, uri, hex.EncodeToString(digest[:])}, ".")
	req, err := http.NewRequestWithContext(ctx, method, "http://"+address+uri, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("X-CN-Device", device)
	req.Header.Set("X-CN-Timestamp", ts)
	req.Header.Set("X-CN-Nonce", nonce)
	req.Header.Set("X-CN-Signature", hex.EncodeToString(macHMAC(signKey, []byte(signing))))
	if pairing {
		req.Header.Set("Content-Type", "application/codenotch-v3")
	}
	reply, err := client.Do(req)
	if err != nil {
		return nil, errors.New("the relay could not reach the computer")
	}
	defer reply.Body.Close()
	switch reply.StatusCode {
	case http.StatusOK:
	case http.StatusUnauthorized, http.StatusForbidden:
		// Codenotch answers 401 once the relay's pairing is removed and 403 while
		// phone access is switched off, so the operator has something to fix.
		return nil, fmt.Errorf("%w (HTTP %d)", errMacDeclined, reply.StatusCode)
	case http.StatusTooManyRequests:
		return nil, errMacBusy
	default:
		return nil, fmt.Errorf("the computer could not answer the Phone Link request (HTTP %d)", reply.StatusCode)
	}
	encoded, err := io.ReadAll(io.LimitReader(reply.Body, 1024*1024+1))
	if err != nil || len(encoded) > 1024*1024 {
		return nil, errors.New("invalid Phone Link response size")
	}
	raw, err := base64.StdEncoding.DecodeString(string(encoded))
	if err != nil || len(raw) < gcm.NonceSize()+gcm.Overhead() {
		return nil, errors.New("invalid encrypted Phone Link response")
	}
	aad := strings.Join([]string{"v3", purpose + "res", ts, nonce, method, path, device, "200"}, "|")
	plain, err := gcm.Open(nil, raw[:gcm.NonceSize()], raw[gcm.NonceSize():], []byte(aad))
	if err != nil {
		return nil, errors.New("could not authenticate the computer’s response")
	}
	return plain, nil
}

func macHMAC(key, data []byte) []byte {
	m := hmac.New(sha256.New, key)
	m.Write(data)
	return m.Sum(nil)
}

func randomBytesHex(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}
