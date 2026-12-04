package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/sha256"
	"crypto/x509"
	_ "embed"
	"encoding/asn1"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"io"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/fxamacker/cbor/v2"
)

//go:embed apple-app-attest-root.pem
var appleAppAttestRoot []byte

var (
	appIDPattern     = regexp.MustCompile(`^[A-Z0-9]{10}\.[A-Za-z0-9.-]+$`)
	attestNonceOID   = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 8, 2}
	productionAAGUID = []byte("appattest\x00\x00\x00\x00\x00\x00\x00")
)

type appAttest struct {
	appID    string
	minBuild []int
	roots    *x509.CertPool
	decoder  cbor.DecMode
}

type attestationObject struct {
	Format string `cbor:"fmt"`
	Data   []byte `cbor:"authData"`
	Proof  struct {
		Chain [][]byte `cbor:"x5c"`
	} `cbor:"attStmt"`
}

func newAppAttest(appID, minBuild string) (*appAttest, error) {
	floor, ok := buildNumber(minBuild)
	if !appIDPattern.MatchString(appID) || !ok {
		return nil, errors.New("set RELAY_APP_ATTEST_APP_ID and RELAY_APP_ATTEST_MIN_BUILD for the distributed iOS app")
	}
	opts := cbor.DecOptions{
		DupMapKey: cbor.DupMapKeyEnforcedAPF, IndefLength: cbor.IndefLengthForbidden,
		TagsMd: cbor.TagsForbidden, MaxNestedLevels: 8, MaxArrayElements: 16, MaxMapPairs: 16,
	}
	decoder, err := opts.DecMode()
	if err != nil {
		return nil, err
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(appleAppAttestRoot) {
		return nil, errors.New("invalid Apple App Attestation Root CA")
	}
	return &appAttest{appID: appID, minBuild: floor, roots: roots, decoder: decoder}, nil
}

func (a *appAttest) verify(keyID string, raw []byte, challenge [32]byte, now time.Time) bool {
	id, err := base64.StdEncoding.DecodeString(keyID)
	if err != nil || len(id) != sha256.Size || len(raw) == 0 {
		return false
	}
	var object attestationObject
	if a.decoder.Unmarshal(raw, &object) != nil || object.Format != "apple-appattest" || len(object.Proof.Chain) != 2 ||
		!a.validAuthData(object.Data, id) {
		return false
	}

	leaf, err := x509.ParseCertificate(object.Proof.Chain[0])
	if err != nil {
		return false
	}
	intermediate, err := x509.ParseCertificate(object.Proof.Chain[1])
	if err != nil {
		return false
	}
	intermediates := x509.NewCertPool()
	intermediates.AddCert(intermediate)
	if _, err := leaf.Verify(x509.VerifyOptions{
		Roots: a.roots, Intermediates: intermediates, CurrentTime: now,
		KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny},
	}); err != nil {
		return false
	}
	key, ok := leaf.PublicKey.(*ecdsa.PublicKey)
	if !ok || key.Curve != elliptic.P256() {
		return false
	}
	point, err := key.Bytes()
	if err != nil {
		return false
	}
	digest := sha256.Sum256(point)
	if !bytes.Equal(id, digest[:]) {
		return false
	}

	expected := sha256.New()
	expected.Write(object.Data)
	expected.Write(challenge[:])
	for _, extension := range leaf.Extensions {
		if extension.Id.Equal(attestNonceOID) {
			var value struct {
				Nonce []byte `asn1:"explicit,tag:1"`
			}
			rest, err := asn1.Unmarshal(extension.Value, &value)
			return err == nil && len(rest) == 0 && bytes.Equal(value.Nonce, expected.Sum(nil))
		}
	}
	return false
}

func (a *appAttest) validAuthData(data, id []byte) bool {
	const (
		credentialStart = 55
		credentialEnd   = credentialStart + sha256.Size
		attestedData    = 0x40
		hasExtensions   = 0x80
	)
	rpID := sha256.Sum256([]byte(a.appID))
	if len(data) <= credentialEnd || data[32]&attestedData == 0 ||
		!bytes.Equal(data[:32], rpID[:]) || binary.BigEndian.Uint32(data[33:37]) != 0 ||
		!bytes.Equal(data[37:53], productionAAGUID) ||
		binary.BigEndian.Uint16(data[53:55]) != sha256.Size || !bytes.Equal(data[credentialStart:credentialEnd], id) {
		return false
	}

	// The credential ID is followed by a CBOR COSE key and, on newer iOS
	// versions, a second object describing the executable's distribution.
	decoder := a.decoder.NewDecoder(bytes.NewReader(data[credentialEnd:]))
	var coseKey map[int]cbor.RawMessage
	if decoder.Decode(&coseKey) != nil || len(coseKey) == 0 {
		return false
	}
	if data[32]&hasExtensions != 0 {
		var claims struct {
			Category uint32 `cbor:"apple_validation_category_01"`
			Build    string `cbor:"apple_bundle_version_01"`
		}
		if decoder.Decode(&claims) != nil {
			return false
		}
		// Apple's categories: 2 is TestFlight and 4 is the App Store. A minimum
		// build lets operators refuse old builds without blocking each release.
		build, ok := buildNumber(claims.Build)
		if (claims.Category != 2 && claims.Category != 4) || !ok || slices.Compare(build, a.minBuild) < 0 {
			return false
		}
	}
	return decoder.Decode(new(cbor.RawMessage)) == io.EOF
}

// buildNumber parses a dotted numeric bundle version such as "42" or "1.2.3".
// Trailing zero components are dropped so that "1.0" and "1" compare equal.
func buildNumber(value string) ([]int, bool) {
	if value == "" || len(value) > 32 {
		return nil, false
	}
	var parts []int
	for _, part := range strings.Split(value, ".") {
		n, err := strconv.Atoi(part)
		if err != nil || n < 0 || part != strconv.Itoa(n) {
			return nil, false
		}
		parts = append(parts, n)
	}
	for len(parts) > 1 && parts[len(parts)-1] == 0 {
		parts = parts[:len(parts)-1]
	}
	return parts, true
}
