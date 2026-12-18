package main

import (
	"bytes"
	"compress/flate"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"time"
)

// usageSnapshot is a Mac snapshot that passed the relay's checks, reduced to
// the top-level fields phones read.
type usageSnapshot struct {
	Server       json.RawMessage
	Providers    []map[string]json.RawMessage
	Sessions     []map[string]json.RawMessage
	RingSettings json.RawMessage
}

var errInvalidSnapshot = errors.New("invalid usage snapshot")

func parseSnapshot(data []byte) (usageSnapshot, error) {
	var top map[string]json.RawMessage
	var s usageSnapshot
	if json.Unmarshal(data, &top) != nil || len(top["server"]) == 0 ||
		json.Unmarshal(top["providers"], &s.Providers) != nil || s.Providers == nil ||
		(top["sessions"] != nil && json.Unmarshal(top["sessions"], &s.Sessions) != nil) {
		return usageSnapshot{}, errInvalidSnapshot
	}
	if s.Sessions == nil {
		s.Sessions = []map[string]json.RawMessage{}
	}
	s.Server, s.RingSettings = top["server"], top["ringSettings"]
	return s, nil
}

// phoneJSON is what a phone gets on the Mac's network: quotas, token history,
// project costs and live sessions. Only known top-level fields pass.
func (s usageSnapshot) phoneJSON() map[string]any {
	clean := map[string]any{"server": s.Server, "providers": s.Providers, "sessions": s.Sessions}
	if s.RingSettings != nil {
		clean["ringSettings"] = s.RingSettings
	}
	return clean
}

// The fields the Live Activity reads. RingActivity.ContentState is built on
// the phone from a snapshot holding only these, so a push carries no token
// history, project costs, sessions or icons. CompanionTests checks the slim
// snapshot gives the same Live Activity as the full one.
var (
	slimProviderKeys = []string{"id", "displayName", "fidelity", "headlineId", "block", "glyph",
		"fiveHourId", "weeklyId", "compactWeeklyId", "weeklyExhausted",
		// The Mac's own headline text, for a provider with no percentage
		// (DeepSeek's balance): without it the chip would read "—".
		"headlineReading"}
	// paceMarker is where the window's pace tick sits on its ring, sent only
	// while the Mac shows pace.
	slimWindowKeys = []string{"id", "label", "usedFraction", "resetsAt", "bandOverride", "paceMarker"}
	// Windows the Live Activity can draw: the headline, the weekly ring and
	// the two limits the compact ring picks between.
	slimWindowRefs = []string{"headlineId", "weeklyId", "fiveHourId", "compactWeeklyId"}
)

func pick(from map[string]json.RawMessage, keys []string) map[string]json.RawMessage {
	out := make(map[string]json.RawMessage, len(keys))
	for _, key := range keys {
		if value, ok := from[key]; ok {
			out[key] = value
		}
	}
	return out
}

func slimProvider(provider map[string]json.RawMessage) map[string]json.RawMessage {
	out := pick(provider, slimProviderKeys)
	var status struct {
		Kind string `json:"kind"`
	}
	if json.Unmarshal(provider["status"], &status) == nil {
		out["status"], _ = json.Marshal(status)
	} else if raw, ok := provider["status"]; ok {
		out["status"] = raw
	}
	referenced := map[string]bool{}
	headless := true
	for _, key := range slimWindowRefs {
		var id *string
		if json.Unmarshal(provider[key], &id) == nil && id != nil {
			referenced[*id] = true
			if key == "headlineId" {
				headless = false
			}
		}
	}
	var windows []map[string]json.RawMessage
	_ = json.Unmarshal(provider["windows"], &windows)
	kept := []map[string]json.RawMessage{}
	for i, window := range windows {
		var id string
		_ = json.Unmarshal(window["id"], &id)
		// Without a headline ID the phone falls back to the first window.
		if referenced[id] || (i == 0 && headless) {
			kept = append(kept, pick(window, slimWindowKeys))
		}
	}
	out["windows"], _ = json.Marshal(kept)
	return out
}

// activityPayload is the plaintext inside a sealed push: the slim snapshot
// and the island settings the phone registered.
type activityPayload struct {
	V              int            `json:"v"`
	Snapshot       map[string]any `json:"snapshot"`
	IslandTrailing string         `json:"islandTrailing"`
	PinnedID       *string        `json:"pinnedId"`
	Background     string         `json:"background"`
}

func newActivityPayload(s usageSnapshot, providers []map[string]json.RawMessage, a LiveActivity) activityPayload {
	snapshot := map[string]any{"server": s.Server, "providers": providers, "sessions": []any{}}
	if s.RingSettings != nil {
		snapshot["ringSettings"] = s.RingSettings
	}
	var pinned *string
	if a.PinnedID != "" {
		pinned = &a.PinnedID
	}
	return activityPayload{V: 1, Snapshot: snapshot, IslandTrailing: a.IslandTrailing, PinnedID: pinned,
		Background: a.Background}
}

const (
	sealAAD      = "codenotchlive/activity/v1"
	sealVersion  = 1
	sealBlock    = 256
	maxPushBytes = 4096 // APNs refuses larger Live Activity payloads
)

// sealActivity compresses the plaintext, pads it to a multiple of 256 bytes
// so its length says little, and encrypts it with the phone's key:
//
//	0x01 || nonce(12) || AES-256-GCM(uint16 length || raw DEFLATE || zeros) || tag
func sealActivity(key, plaintext []byte, random io.Reader) ([]byte, error) {
	var deflated bytes.Buffer
	writer, err := flate.NewWriter(&deflated, flate.BestCompression)
	if err != nil {
		return nil, err
	}
	if _, err := writer.Write(plaintext); err != nil {
		return nil, err
	}
	if err := writer.Close(); err != nil {
		return nil, err
	}
	if deflated.Len() > 0xffff {
		return nil, errors.New("Live Activity payload is too large")
	}
	size := (2 + deflated.Len() + sealBlock - 1) / sealBlock * sealBlock
	inner := make([]byte, size)
	binary.BigEndian.PutUint16(inner, uint16(deflated.Len()))
	copy(inner[2:], deflated.Bytes())
	gcm, err := activityCipher(key)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := io.ReadFull(random, nonce); err != nil {
		return nil, err
	}
	sealed := append([]byte{sealVersion}, nonce...)
	return gcm.Seal(sealed, nonce, inner, []byte(sealAAD)), nil
}

// openActivity reverses sealActivity. The phone does this in Swift; the relay
// only needs it to test the format.
func openActivity(key, sealed []byte) ([]byte, error) {
	gcm, err := activityCipher(key)
	if err != nil {
		return nil, err
	}
	if len(sealed) < 1+gcm.NonceSize()+gcm.Overhead() || sealed[0] != sealVersion {
		return nil, errors.New("not a sealed Live Activity")
	}
	nonce := sealed[1 : 1+gcm.NonceSize()]
	inner, err := gcm.Open(nil, nonce, sealed[1+gcm.NonceSize():], []byte(sealAAD))
	if err != nil {
		return nil, err
	}
	if len(inner) < 2 {
		return nil, errors.New("malformed sealed Live Activity")
	}
	length := int(binary.BigEndian.Uint16(inner))
	if length == 0 || length > len(inner)-2 {
		return nil, errors.New("malformed sealed Live Activity")
	}
	reader := flate.NewReader(bytes.NewReader(inner[2 : 2+length]))
	defer reader.Close()
	return io.ReadAll(io.LimitReader(reader, 1<<20))
}

func activityCipher(key []byte) (cipher.AEAD, error) {
	if len(key) != 32 {
		return nil, errors.New("a Live Activity key is 32 bytes")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

// activityDigest says whether a push would show anything new: the providers,
// ring settings and island settings, but not when the Mac took the reading.
// Nor where the pace ticks are: they move with the clock, not with usage, and
// the heartbeat carries them on once a minute.
func activityDigest(s usageSnapshot, providers []map[string]json.RawMessage, a LiveActivity) [32]byte {
	data, _ := json.Marshal(map[string]any{"providers": withoutPace(providers), "ringSettings": s.RingSettings,
		"islandTrailing": a.IslandTrailing, "pinnedId": a.PinnedID, "background": a.Background})
	return sha256.Sum256(data)
}

// withoutPace copies slim providers with their windows' pace ticks taken out.
func withoutPace(providers []map[string]json.RawMessage) []map[string]json.RawMessage {
	out := make([]map[string]json.RawMessage, len(providers))
	for i, provider := range providers {
		var windows []map[string]json.RawMessage
		if json.Unmarshal(provider["windows"], &windows) != nil {
			out[i] = provider
			continue
		}
		for _, window := range windows {
			delete(window, "paceMarker")
		}
		copied := make(map[string]json.RawMessage, len(provider))
		for key, value := range provider {
			copied[key] = value
		}
		copied["windows"], _ = json.Marshal(windows)
		out[i] = copied
	}
	return out
}

// buildPush makes the APNs body for one phone's Live Activity. It drops
// trailing providers in the rare case the sealed rings would not fit 4 KB.
func buildPush(s usageSnapshot, a LiveActivity, now, stale time.Time, random io.Reader) ([]byte, [32]byte, error) {
	providers := make([]map[string]json.RawMessage, len(s.Providers))
	for i, provider := range s.Providers {
		providers[i] = slimProvider(provider)
	}
	digest := activityDigest(s, providers, a)
	for count := len(providers); count >= 0; count-- {
		plaintext, err := json.Marshal(newActivityPayload(s, providers[:count], a))
		if err != nil {
			return nil, digest, err
		}
		sealed, err := sealActivity(a.Key, plaintext, random)
		if err != nil {
			return nil, digest, err
		}
		body, err := json.Marshal(map[string]any{"aps": map[string]any{
			"timestamp":     now.Unix(),
			"event":         "update",
			"content-state": map[string]string{"sealed": base64.StdEncoding.EncodeToString(sealed)},
			"stale-date":    stale.Unix(),
		}})
		if err != nil {
			return nil, digest, err
		}
		if len(body) <= maxPushBytes {
			return body, digest, nil
		}
	}
	return nil, digest, errors.New("the Live Activity does not fit in a push")
}
