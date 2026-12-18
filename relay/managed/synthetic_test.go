package main

import (
	"crypto/rand"
	"os"
	"testing"
	"time"
)

// What the Mac sends today, run through the relay. `Scripts/synthetic-check.sh`
// has the Mac's own builder write the snapshot and points this at it; without
// one the test has nothing to check and skips.
func TestSyntheticMacSnapshotMakesAValidPush(t *testing.T) {
	path := os.Getenv("CNL_SYNTHETIC_SNAPSHOT")
	if path == "" {
		t.Skip("CNL_SYNTHETIC_SNAPSHOT is not set")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	snapshot, err := parseSnapshot(data)
	if err != nil {
		t.Fatalf("the relay cannot read what the Mac sends: %v", err)
	}
	if len(snapshot.Providers) < 2 {
		t.Fatalf("the Mac sent %d providers, wanted 2", len(snapshot.Providers))
	}
	activity := LiveActivity{Key: vectorKey(), IslandTrailing: "secondRing", Background: "backdrop"}
	now := time.Unix(1_800_000_000, 0)
	body, _, err := buildPush(snapshot, activity, now, now.Add(pushStale), rand.Reader)
	if err != nil {
		t.Fatalf("the relay cannot build a push from it: %v", err)
	}
	if len(body) > maxPushBytes {
		t.Fatalf("push of %d bytes exceeds the APNs limit", len(body))
	}
}
