package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"sync"
	"time"
)

// APNs hosts for each environment. Builds installed from Xcode get sandbox
// tokens; TestFlight and App Store builds get production tokens.
var apnsHosts = map[string]string{
	"production": "https://api.push.apple.com",
	"sandbox":    "https://api.sandbox.push.apple.com",
}

var (
	appleIDPattern  = regexp.MustCompile(`^[A-Z0-9]{10}$`)
	bundleIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]{0,154}$`)
)

// parseAPNsKey reads the .p8 file Apple hands out for token-based APNs
// authentication: a PKCS #8 P-256 private key in PEM.
func parseAPNsKey(data []byte) (*ecdsa.PrivateKey, error) {
	block, _ := pem.Decode(bytes.TrimSpace(data))
	if block == nil || block.Type != "PRIVATE KEY" {
		return nil, errors.New("choose the .p8 key file Apple gave you for APNs")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	key, ok := parsed.(*ecdsa.PrivateKey)
	if err != nil || !ok || key.Curve != elliptic.P256() {
		return nil, errors.New("the .p8 file does not hold an APNs key")
	}
	return key, nil
}

func validPushSettings(p PushSettings) error {
	switch {
	case !appleIDPattern.MatchString(p.TeamID):
		return errors.New("the team ID is the 10 characters shown under Membership in your Apple Developer account")
	case !appleIDPattern.MatchString(p.KeyID):
		return errors.New("the key ID is the 10 characters shown next to the APNs key in your Apple Developer account")
	case !bundleIDPattern.MatchString(p.BundleID):
		return errors.New("enter the app's bundle identifier, such as com.example.codenotchlive")
	case len(p.Key) == 0:
		return errors.New("choose the APNs key file (.p8)")
	}
	_, err := parseAPNsKey(p.Key)
	return err
}

// APNs sends Live Activity pushes with one set of credentials.
type APNs struct {
	teamID, keyID, topic string
	key                  *ecdsa.PrivateKey
	client               *http.Client
	hosts                map[string]string
	now                  func() time.Time

	mu    sync.Mutex
	jwt   string
	jwtAt time.Time
}

func newAPNs(settings PushSettings) (*APNs, error) {
	if err := validPushSettings(settings); err != nil {
		return nil, err
	}
	key, _ := parseAPNsKey(settings.Key)
	return &APNs{
		teamID: settings.TeamID, keyID: settings.KeyID, key: key,
		topic: settings.BundleID + ".push-type.liveactivity",
		client: &http.Client{Timeout: 15 * time.Second, Transport: &http.Transport{
			ForceAttemptHTTP2: true, MaxIdleConns: 4, IdleConnTimeout: 5 * time.Minute,
			TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12},
		}},
		hosts: apnsHosts, now: time.Now,
	}, nil
}

// fingerprint identifies credentials, so the pusher rebuilds its client only
// when the dashboard changes them.
func (p PushSettings) fingerprint() [32]byte {
	return sha256.Sum256(fmt.Appendf(nil, "%s\n%s\n%s\n%x", p.TeamID, p.KeyID, p.BundleID, p.Key))
}

// providerToken returns the signed JWT APNs authenticates with. Apple rejects
// tokens older than an hour and refuses new ones issued more often than every
// 20 minutes, so one is kept for 40 minutes. After APNs refuses a token, send
// passes it back as refused: the answer is a newer token if another push
// already signed one, a fresh one if the refused token is at least 20 minutes
// old, and otherwise "", since signing again so soon would only be refused.
func (a *APNs) providerToken(refused string) (string, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	now := a.now()
	age := now.Sub(a.jwtAt)
	switch {
	case refused != "" && a.jwt != refused:
		return a.jwt, nil
	case refused != "" && age < 20*time.Minute:
		return "", nil
	case refused == "" && a.jwt != "" && age >= 0 && age < 40*time.Minute:
		return a.jwt, nil
	}
	encode := func(v any) string {
		data, _ := json.Marshal(v)
		return base64.RawURLEncoding.EncodeToString(data)
	}
	input := encode(map[string]string{"alg": "ES256", "kid": a.keyID}) + "." +
		encode(map[string]any{"iss": a.teamID, "iat": now.Unix()})
	digest := sha256.Sum256([]byte(input))
	r, s, err := ecdsa.Sign(rand.Reader, a.key, digest[:])
	if err != nil {
		return "", err
	}
	signature := make([]byte, 64)
	r.FillBytes(signature[:32])
	s.FillBytes(signature[32:])
	a.jwt, a.jwtAt = input+"."+base64.RawURLEncoding.EncodeToString(signature), now
	return a.jwt, nil
}

type apnsResult struct {
	Status int
	Reason string
}

func (r apnsResult) String() string {
	if r.Reason == "" {
		return strconv.Itoa(r.Status)
	}
	return fmt.Sprintf("%d %s", r.Status, r.Reason)
}

// send delivers one Live Activity push. An error means the request never got
// an answer from APNs; a refusal comes back as a result.
func (a *APNs) send(ctx context.Context, environment, token string, body []byte, priority int, expires time.Time) (apnsResult, error) {
	host, ok := a.hosts[environment]
	if !ok {
		return apnsResult{}, fmt.Errorf("unknown APNs environment %q", environment)
	}
	jwt, err := a.providerToken("")
	if err != nil {
		return apnsResult{}, err
	}
	result, err := a.post(ctx, host, jwt, token, body, priority, expires)
	if err == nil && result.Status == http.StatusForbidden &&
		(result.Reason == "ExpiredProviderToken" || result.Reason == "InvalidProviderToken") {
		// A clock step, or a token Apple stopped honoring: try once more with
		// a new one, if Apple would take one yet.
		if renewed, err := a.providerToken(jwt); err == nil && renewed != "" {
			return a.post(ctx, host, renewed, token, body, priority, expires)
		}
	}
	return result, err
}

func (a *APNs) post(ctx context.Context, host, jwt, token string, body []byte, priority int, expires time.Time) (apnsResult, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, host+"/3/device/"+token, bytes.NewReader(body))
	if err != nil {
		return apnsResult{}, err
	}
	request.Header.Set("Authorization", "bearer "+jwt)
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("apns-push-type", "liveactivity")
	request.Header.Set("apns-topic", a.topic)
	request.Header.Set("apns-priority", strconv.Itoa(priority))
	if !expires.IsZero() {
		// An update that arrives after its stale date only misleads, so APNs
		// may drop it rather than hold it for an offline phone.
		request.Header.Set("apns-expiration", strconv.FormatInt(expires.Unix(), 10))
	}
	reply, err := a.client.Do(request)
	if err != nil {
		return apnsResult{}, errors.New("could not reach APNs")
	}
	defer reply.Body.Close()
	var answer struct{ Reason string }
	_ = json.NewDecoder(io.LimitReader(reply.Body, 4096)).Decode(&answer)
	return apnsResult{Status: reply.StatusCode, Reason: answer.Reason}, nil
}

// check asks APNs to deliver to a token that can't exist, in both
// environments. Apple answers BadDeviceToken only once it has accepted the key,
// team and topic, so that answer means the credentials work. Xcode builds get
// sandbox tokens and TestFlight builds production ones, so a key Apple limits
// to one environment would leave the other's phones silently unpushed.
func (a *APNs) check(ctx context.Context) error {
	body := []byte(`{"aps":{"timestamp":0,"event":"update","content-state":{}}}`)
	works := func(r apnsResult) bool { return r.Reason == "BadDeviceToken" || r.Reason == "DeviceTokenNotForTopic" }
	var results [2]apnsResult
	for i, environment := range []string{"production", "sandbox"} {
		result, err := a.send(ctx, environment, "00000000000000000000000000000000000000000000000000000000000000ff", body, 5, time.Time{})
		if err != nil {
			return errors.New("could not reach Apple to check the key. Check the relay's internet connection and try again")
		}
		results[i] = result
	}
	production, sandbox := results[0], results[1]
	switch {
	case works(production) && works(sandbox):
		return nil
	case works(production):
		return fmt.Errorf("Apple accepted the key for production but not the sandbox (%s), so builds installed from Xcode would get no pushes. Make a key for Sandbox & Production", sandbox)
	case works(sandbox):
		return fmt.Errorf("Apple accepted the key for the sandbox but not production (%s), so TestFlight and App Store builds would get no pushes. Make a key for Sandbox & Production", production)
	}
	switch production.Reason {
	case "InvalidProviderToken", "ExpiredProviderToken", "MissingProviderToken":
		return errors.New("Apple rejected the key. Check the team ID, the key ID and the .p8 file")
	case "BadTopic", "TopicDisallowed", "MissingTopic":
		return errors.New("Apple won't let this key push to that bundle identifier")
	case "TooManyProviderTokenUpdates":
		return errors.New("Apple asked the relay to slow down. Wait 20 minutes and save again")
	}
	return fmt.Errorf("Apple refused the key check (%s)", production)
}
