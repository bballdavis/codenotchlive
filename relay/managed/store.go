package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type Phone struct {
	ID       string
	Name     string
	Key      []byte
	AppID    string `json:",omitempty"`
	MacID    string
	LastUsed time.Time
	// The phone's running Live Activity, if it registered one. Kept with the
	// phone so revoking the phone forgets it too.
	Activity LiveActivity `json:",omitzero"`
}

// LiveActivity is what the relay needs to push one phone's Live Activity:
// where APNs delivers it, the key its widget opens the sealed rings with, and
// the island settings that live on the phone.
type LiveActivity struct {
	Token          string // hex APNs push token for this activity
	Environment    string // "sandbox" for Xcode builds, "production" otherwise
	Key            []byte // AES-256 key the widget opens pushes with
	IslandTrailing string
	PinnedID       string `json:",omitempty"`
	Background     string
	StartedAt      time.Time
}

func (a LiveActivity) registered() bool { return a.Token != "" }

// PushSettings holds the publisher's APNs credentials, set in the dashboard.
// Push is off until the operator turns it on. The key never leaves the relay.
type PushSettings struct {
	Enabled  bool
	TeamID   string
	KeyID    string
	BundleID string
	Key      []byte    `json:",omitempty"` // the .p8 file, PKCS #8 PEM
	Checked  time.Time `json:",omitzero"`  // when Apple last accepted the key
}

// active reports whether the relay should push: switched on, with a full set
// of credentials.
func (p PushSettings) active() bool {
	return p.Enabled && p.TeamID != "" && p.KeyID != "" && p.BundleID != "" && len(p.Key) > 0
}

type Mac struct {
	ID       string
	Name     string
	Address  string
	DeviceID string
	Secret   []byte
	LastUsed time.Time
}

type Records struct {
	Phones map[string]Phone
	Macs   map[string]Mac
	Push   PushSettings `json:",omitzero"`
	// TimeZone is the IANA zone the dashboard shows times in. Empty means
	// each computer's own.
	TimeZone string `json:",omitempty"`
}

type Store struct {
	mu      sync.Mutex
	records Records
	invites map[[32]byte]time.Time
	nonces  map[string]map[string]time.Time // phone ID -> nonce -> expiry
	path    string
}

func newStore(path string) (*Store, error) {
	s := &Store{
		records: Records{Phones: map[string]Phone{}, Macs: map[string]Mac{}},
		invites: map[[32]byte]time.Time{}, nonces: map[string]map[string]time.Time{}, path: path,
	}
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(data, &s.records); err != nil {
		return nil, err
	}
	if s.records.Phones == nil || s.records.Macs == nil {
		return nil, errors.New("invalid relay state")
	}
	return s, nil
}

// Caller holds the mutex. Only install the new records after durable storage succeeds.
func (s *Store) save(records Records) error {
	data, err := json.Marshal(records)
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(s.path), ".relay-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(data); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Rename(file.Name(), s.path); err != nil {
		return err
	}
	// Sync the directory so a revocation that was reported as done survives a crash.
	if dir, err := os.Open(filepath.Dir(s.path)); err == nil {
		err = dir.Sync()
		dir.Close()
		if err != nil {
			return err
		}
	}
	s.records = records
	return nil
}

func (s *Store) update(change func(*Records) error) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.updateLocked(change)
}

func (s *Store) updateLocked(change func(*Records) error) error {
	records := s.cloneLocked()
	if err := change(&records); err != nil {
		return err
	}
	return s.save(records)
}

func (s *Store) cloneLocked() Records {
	return Records{Phones: maps.Clone(s.records.Phones), Macs: maps.Clone(s.records.Macs), Push: s.records.Push,
		TimeZone: s.records.TimeZone}
}

// linkMac stores a newly paired Mac. Linking a Mac at an address that is already
// linked replaces its pairing secret but keeps its ID, so phones that chose it
// keep working after the Mac's Phone settings drop and re-add the relay.
func (s *Store) linkMac(mac Mac, max int) error {
	return s.update(func(records *Records) error {
		for id, existing := range records.Macs {
			if existing.Address == mac.Address {
				mac.ID, mac.LastUsed = id, existing.LastUsed
				records.Macs[id] = mac
				return nil
			}
		}
		if len(records.Macs) >= max {
			return fmt.Errorf("this relay already has %d Macs", max)
		}
		records.Macs[mac.ID] = mac
		return nil
	})
}

func (s *Store) view() Records {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.cloneLocked()
}

// setActivity records the Live Activity a phone is running.
func (s *Store) setActivity(phoneID string, activity LiveActivity) error {
	return s.update(func(r *Records) error {
		phone, ok := r.Phones[phoneID]
		if !ok {
			return errRemoved
		}
		phone.Activity = activity
		r.Phones[phoneID] = phone
		return nil
	})
}

// clearActivity forgets a phone's Live Activity. With a token, only that
// registration goes, so a late APNs answer can't drop a newer one.
func (s *Store) clearActivity(phoneID, token string) error {
	return s.update(func(r *Records) error {
		phone, ok := r.Phones[phoneID]
		if !ok || !phone.Activity.registered() || (token != "" && phone.Activity.Token != token) {
			return nil
		}
		phone.Activity = LiveActivity{}
		r.Phones[phoneID] = phone
		return nil
	})
}

// setEnvironment moves a registration to the APNs environment that accepted it.
func (s *Store) setEnvironment(phoneID, token, environment string) error {
	return s.update(func(r *Records) error {
		phone, ok := r.Phones[phoneID]
		if !ok || phone.Activity.Token != token {
			return nil
		}
		phone.Activity.Environment = environment
		r.Phones[phoneID] = phone
		return nil
	})
}

func (s *Store) invite(now time.Time) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	prune(s.invites, now)
	if len(s.invites) >= 32 || len(s.records.Phones) >= 100 {
		return "", errors.New("too many active invites or devices")
	}
	code := randomToken(32)
	s.invites[sha256.Sum256([]byte(code))] = now.Add(inviteLifetime)
	return code, nil
}

const inviteLifetime = 5 * time.Minute

var errInvite = errors.New("invalid or expired invite")
var errRemoved = errors.New("unknown device")

func (s *Store) validInvite(code string, now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.invites[sha256.Sum256([]byte(code))].After(now)
}

func (s *Store) dropInvite(code string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.invites, sha256.Sum256([]byte(code)))
}

func (s *Store) enroll(code string, phone Phone, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	key := sha256.Sum256([]byte(code))
	if !s.invites[key].After(now) {
		return errInvite
	}
	if len(s.records.Phones) >= 100 {
		return errors.New("too many devices")
	}
	for _, existing := range s.records.Phones {
		if string(existing.Key) == string(phone.Key) {
			return errors.New("device key already enrolled")
		}
	}
	if err := s.updateLocked(func(r *Records) error {
		r.Phones[phone.ID] = phone
		return nil
	}); err != nil {
		return err
	}
	delete(s.invites, key)
	return nil
}

func (s *Store) recordRequest(id, nonce string, now time.Time) (Phone, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	phone, ok := s.records.Phones[id]
	if !ok {
		return Phone{}, false
	}
	for phoneID, seen := range s.nonces {
		if prune(seen, now); len(seen) == 0 {
			delete(s.nonces, phoneID)
		}
	}
	seen := s.nonces[id]
	if seen == nil {
		seen = map[string]time.Time{}
		s.nonces[id] = seen
	}
	// Timestamps are accepted up to 60 s either side of now, so a nonce must
	// outlive any timestamp that could still pass: 3 minutes covers both edges.
	// The per-phone cap stops one phone from crowding out the others.
	if _, used := seen[nonce]; used || len(seen) >= maxNoncesPerPhone {
		return Phone{}, false
	}
	seen[nonce] = now.Add(3 * time.Minute)
	if now.Sub(phone.LastUsed) >= time.Minute {
		phone.LastUsed = now
		// Refreshing the display timestamp is auxiliary to authorizing the read.
		_ = s.updateLocked(func(r *Records) error { r.Phones[id] = phone; return nil })
	}
	return phone, true
}

const maxNoncesPerPhone = 64

func prune[K comparable](values map[K]time.Time, now time.Time) {
	for key, expiry := range values {
		if !expiry.After(now) {
			delete(values, key)
		}
	}
}

func randomToken(n int) string {
	bytes := make([]byte, n)
	rand.Read(bytes)
	return base64.RawURLEncoding.EncodeToString(bytes)
}
