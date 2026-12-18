package main

import (
	"encoding/json"
	"testing"
)

// A balance has no percentage, so the Live Activity draws the Mac's own text;
// the push has to carry it or the chip reads a dash.
func TestSlimProviderKeepsTheMacsHeadlineText(t *testing.T) {
	provider := map[string]json.RawMessage{
		"id":              json.RawMessage(`"deepseek"`),
		"headlineId":      json.RawMessage(`"balance"`),
		"headlineReading": json.RawMessage(`"$12"`),
		"windows":         json.RawMessage(`[{"id":"balance","label":"Credit balance"}]`),
	}
	if got := string(slimProvider(provider)["headlineReading"]); got != `"$12"` {
		t.Fatalf("the push dropped the headline text: %q", got)
	}
}
