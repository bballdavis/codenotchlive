package main

import (
	"context"
	"errors"
)

var errRelayBusy = errors.New("relay is busy")

// sharedWait is one wait held open at a Mac for every phone waiting on that
// Mac from the same revision. Phones following one Mac settle on the same
// revision, so the Mac sees about one wait however many phones follow it.
// That matters because all relay traffic reaches a Mac from one address,
// inside the Mac's per-address request limit.
type sharedWait struct {
	done    chan struct{}
	data    []byte
	err     error
	waiters int
	cancel  context.CancelFunc
}

// nextShared returns the Mac's snapshot once it differs from after, joining
// a wait already open for the same Mac and revision. The wait at the Mac is
// abandoned only when every phone on it has gone. It fails with errRelayBusy
// when it would open a wait and waitSlots are full.
func (a *App) nextShared(ctx context.Context, mac Mac, after string) ([]byte, error) {
	key := mac.ID + "|" + mac.Address + "|" + after
	a.waitsMu.Lock()
	if a.waits == nil {
		a.waits = map[string]*sharedWait{}
	}
	shared, ok := a.waits[key]
	if !ok {
		select {
		case a.waitSlots <- struct{}{}:
		default:
			a.waitsMu.Unlock()
			return nil, errRelayBusy
		}
		upstream, cancel := context.WithCancel(context.Background())
		shared = &sharedWait{done: make(chan struct{}), cancel: cancel}
		a.waits[key] = shared
		next := a.macNext
		if next == nil {
			next = a.Mac.next
		}
		go func() {
			defer func() { <-a.waitSlots }()
			data, err := next(upstream, mac, after)
			cancel()
			a.waitsMu.Lock()
			if a.waits[key] == shared {
				delete(a.waits, key)
			}
			shared.data, shared.err = data, err
			a.waitsMu.Unlock()
			close(shared.done)
		}()
	}
	shared.waiters++
	a.waitsMu.Unlock()

	select {
	case <-shared.done:
		return shared.data, shared.err
	case <-ctx.Done():
		a.waitsMu.Lock()
		if shared.waiters--; shared.waiters == 0 {
			shared.cancel()
			// A phone arriving now starts afresh rather than joining a
			// cancelled wait.
			if a.waits[key] == shared {
				delete(a.waits, key)
			}
		}
		a.waitsMu.Unlock()
		return nil, ctx.Err()
	}
}
