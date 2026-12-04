package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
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
}

type Store struct {
	mu      sync.Mutex
	records Records
	invites map[[32]byte]time.Time
	nonces  map[string]time.Time
	path    string
}

func newStore(path string) (*Store, error) {
	s := &Store{
		records: Records{Phones: map[string]Phone{}, Macs: map[string]Mac{}},
		invites: map[[32]byte]time.Time{}, nonces: map[string]time.Time{}, path: path,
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
	if err = os.Rename(file.Name(), s.path); err == nil {
		s.records = records
	}
	return err
}

func (s *Store) update(change func(Records) error) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.updateLocked(change)
}

func (s *Store) updateLocked(change func(Records) error) error {
	records := Records{Phones: maps.Clone(s.records.Phones), Macs: maps.Clone(s.records.Macs)}
	if err := change(records); err != nil {
		return err
	}
	return s.save(records)
}

func (s *Store) view() Records {
	s.mu.Lock()
	defer s.mu.Unlock()
	return Records{Phones: maps.Clone(s.records.Phones), Macs: maps.Clone(s.records.Macs)}
}

func (s *Store) invite(now time.Time) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	prune(s.invites, now)
	if len(s.invites) >= 32 || len(s.records.Phones) >= 100 {
		return "", errors.New("too many active invites or devices")
	}
	code := randomToken(32)
	s.invites[sha256.Sum256([]byte(code))] = now.Add(5 * time.Minute)
	return code, nil
}

var errInvite = errors.New("invalid or expired invite")
var errRemoved = errors.New("unknown device")

func (s *Store) validInvite(code string, now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.invites[sha256.Sum256([]byte(code))].After(now)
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
	if err := s.updateLocked(func(r Records) error {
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
	prune(s.nonces, now)
	key := id + ":" + nonce
	if _, seen := s.nonces[key]; seen || len(s.nonces) >= 4096 {
		return Phone{}, false
	}
	s.nonces[key] = now.Add(2 * time.Minute)
	if now.Sub(phone.LastUsed) >= time.Minute {
		phone.LastUsed = now
		// Refreshing the display timestamp is auxiliary to authorizing the read.
		_ = s.updateLocked(func(r Records) error { r.Phones[id] = phone; return nil })
	}
	return phone, true
}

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
