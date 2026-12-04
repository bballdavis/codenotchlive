package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/fxamacker/cbor/v2"
)

// Apple's sample from the Attestation Object Validation Guide, made for
// 1234567890.com.example.myapp. Its authenticator data has the iOS 27 layout:
// the distribution claims follow the COSE key with the extensions flag clear,
// and the launch category is four bytes. Its category is 1 (a system binary).
func TestAppleSampleAttestation(t *testing.T) {
	encoded, err := os.ReadFile("testdata/apple-sample-attestation.b64")
	if err != nil {
		t.Fatal(err)
	}
	sample, err := base64.StdEncoding.DecodeString(strings.Join(strings.Fields(string(encoded)), ""))
	if err != nil {
		t.Fatal(err)
	}
	const keyID = "zgSY9YSD+7TaDXssY6WlOPVS1K3Lmk+pFhlcSWE+ZV0="
	// The guide passed its challenge to attestKey as it is, not hashed.
	challenge := []byte("example_server_challenge")
	// The leaf certificate was valid from 20 to 23 April 2026.
	during := time.Date(2026, 4, 21, 12, 0, 0, 0, time.UTC)

	refused := func(err error, reason string) {
		t.Helper()
		if err == nil || err.Error() != reason {
			t.Fatalf("got %v, wanted the refusal %q", err, reason)
		}
	}
	for _, development := range []bool{false, true} {
		attest, err := newAppAttest("1234567890.com.example.myapp", "1", development)
		if err != nil {
			t.Fatal(err)
		}
		refused(attest.verify(keyID, sample, challenge, during), "launch category 1 is not accepted")
	}

	attest, err := newAppAttest("1234567890.com.example.myapp", "1", false)
	if err != nil {
		t.Fatal(err)
	}
	attest.categories = append(attest.categories, 1)
	if err := attest.verify(keyID, sample, challenge, during); err != nil {
		t.Fatalf("Apple's sample was refused: %v", err)
	}
	refused(attest.verify(keyID, sample, []byte("another_challenge"), during), "attestation was made for another enrollment")
	refused(attest.verify(keyID, sample, challenge, time.Now()), "certificate chain is not Apple's App Attest chain")
	refused(attest.verify("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", sample, challenge, during), "certificate is for another key")

	attest.minBuild = []int{2}
	refused(attest.verify(keyID, sample, challenge, during), "build 1 is older than the minimum")

	other, err := newAppAttest("1234567890.com.example.other", "1", true)
	if err != nil {
		t.Fatal(err)
	}
	refused(other.verify(keyID, sample, challenge, during), "attestation is for another app ID")
}

func TestLaunchCategories(t *testing.T) {
	const appID = "ABCDEFGHIJ.com.example.app"
	id := bytes.Repeat([]byte{7}, sha256.Size)
	coseKey, err := cbor.Marshal(map[int]any{1: 2, 3: -7})
	if err != nil {
		t.Fatal(err)
	}
	authData := func(flags byte, aaguid []byte, extensions any) []byte {
		rpID := sha256.Sum256([]byte(appID))
		data := append(rpID[:], flags, 0, 0, 0, 0)
		data = append(data, aaguid...)
		data = binary.BigEndian.AppendUint16(data, sha256.Size)
		data = append(append(data, id...), coseKey...)
		if extensions != nil {
			encoded, err := cbor.Marshal(extensions)
			if err != nil {
				t.Fatal(err)
			}
			data = append(data, encoded...)
		}
		return data
	}
	claims := func(category uint32, build string) map[string]any {
		return map[string]any{
			"apple_validation_category_01": binary.LittleEndian.AppendUint32(nil, category),
			"apple_bundle_version_01":      build,
		}
	}
	distributed, err := newAppAttest(appID, "5", false)
	if err != nil {
		t.Fatal(err)
	}
	development, err := newAppAttest(appID, "5", true)
	if err != nil {
		t.Fatal(err)
	}

	for _, test := range []struct {
		name              string
		data              []byte
		distributed, both bool
	}{
		{"TestFlight", authData(0x40, productionAAGUID, claims(categoryTestFlight, "5")), true, true},
		{"App Store", authData(0x40, productionAAGUID, claims(categoryAppStore, "7.1")), true, true},
		{"claims with the extensions flag set", authData(0xC0, productionAAGUID, claims(categoryTestFlight, "5")), true, true},
		{"no claims, before iOS 27", authData(0x40, productionAAGUID, nil), true, true},
		{"Xcode build", authData(0x40, productionAAGUID, claims(categoryDevelopment, "5")), false, true},
		{"Xcode build in the development environment", authData(0x40, developmentAAGUID, claims(categoryDevelopment, "5")), false, true},
		{"development environment, no claims", authData(0x40, developmentAAGUID, nil), false, true},
		{"development environment, TestFlight claims", authData(0x40, developmentAAGUID, claims(categoryTestFlight, "5")), false, true},
		{"category as an integer", authData(0x40, productionAAGUID, map[string]any{
			"apple_validation_category_01": categoryTestFlight, "apple_bundle_version_01": "5"}), true, true},
		{"system binary", authData(0x40, productionAAGUID, claims(1, "5")), false, false},
		{"ad hoc build", authData(0x40, productionAAGUID, claims(5, "5")), false, false},
		{"build below the minimum", authData(0x40, productionAAGUID, claims(categoryTestFlight, "4")), false, false},
		{"extensions flag without claims", authData(0xC0, productionAAGUID, nil), false, false},
		{"category of three bytes", authData(0x40, productionAAGUID, map[string]any{
			"apple_validation_category_01": []byte{2, 0, 0}, "apple_bundle_version_01": "5"}), false, false},
		{"category of five bytes", authData(0x40, productionAAGUID, map[string]any{
			"apple_validation_category_01": []byte{2, 0, 0, 0, 0}, "apple_bundle_version_01": "5"}), false, false},
		{"claims are null", authData(0x40, productionAAGUID, cbor.RawMessage{0xf6}), false, false},
		{"unreadable build number", authData(0x40, productionAAGUID, claims(categoryTestFlight, "5a")), false, false},
		{"claims without a category", authData(0x40, productionAAGUID, map[string]any{"apple_bundle_version_01": "5"}), false, false},
		{"trailing data", append(authData(0x40, productionAAGUID, claims(categoryTestFlight, "5")), 0), false, false},
		{"attested data flag clear", authData(0x00, productionAAGUID, claims(categoryTestFlight, "5")), false, false},
		{"another credential", func() []byte {
			data := authData(0x40, productionAAGUID, claims(categoryTestFlight, "5"))
			data[60] ^= 1
			return data
		}(), false, false},
		{"counter above zero", func() []byte {
			data := authData(0x40, productionAAGUID, claims(categoryTestFlight, "5"))
			data[36] = 1
			return data
		}(), false, false},
	} {
		if got := distributed.checkAuthData(test.data, id) == nil; got != test.distributed {
			t.Errorf("%s, distributed builds only: accepted %v, wanted %v", test.name, got, test.distributed)
		}
		if got := development.checkAuthData(test.data, id) == nil; got != test.both {
			t.Errorf("%s, development builds allowed: accepted %v, wanted %v", test.name, got, test.both)
		}
	}
}
