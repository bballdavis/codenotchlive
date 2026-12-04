package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	_ "embed"
	"encoding/asn1"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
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
	appIDPattern      = regexp.MustCompile(`^[A-Z0-9]{10}\.[A-Za-z0-9.-]+$`)
	attestNonceOID    = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 8, 2}
	productionAAGUID  = []byte("appattest\x00\x00\x00\x00\x00\x00\x00")
	developmentAAGUID = []byte("appattestdevelop")
	errMalformed      = errors.New("malformed attestation")
)

// Apple's launch categories (apple_validation_category_01) for the builds a
// relay can accept. The others are system binaries, enterprise and ad hoc
// builds, Developer ID and unknown signers.
const (
	categoryTestFlight  = 2
	categoryDevelopment = 3
	categoryAppStore    = 4
)

type appAttest struct {
	appID      string
	minBuild   []int
	categories []uint32
	aaguids    [][]byte
	roots      *x509.CertPool
	decoder    cbor.DecMode
	// Reads the distribution claims, which Apple signed, so it needs none of
	// the limits that guard the attestation object itself.
	claims cbor.DecMode
}

type attestationObject struct {
	Format string `cbor:"fmt"`
	Data   []byte `cbor:"authData"`
	Proof  struct {
		Chain [][]byte `cbor:"x5c"`
	} `cbor:"attStmt"`
}

// newAppAttest accepts TestFlight and App Store builds of appID. With
// allowDevelopment it also accepts builds a developer of the same team installs
// from Xcode, in either App Attest environment. Only iOS 27 and later say how a
// build was distributed: earlier versions are held to the app ID and the
// environment alone, so any production-environment build of the app enrolls.
func newAppAttest(appID, minBuild string, allowDevelopment bool) (*appAttest, error) {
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
	claims, err := cbor.DecOptions{DupMapKey: cbor.DupMapKeyEnforcedAPF}.DecMode()
	if err != nil {
		return nil, err
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(appleAppAttestRoot) {
		return nil, errors.New("invalid Apple App Attestation Root CA")
	}
	a := &appAttest{appID: appID, minBuild: floor, roots: roots, decoder: decoder, claims: claims,
		categories: []uint32{categoryTestFlight, categoryAppStore}, aaguids: [][]byte{productionAAGUID}}
	if allowDevelopment {
		a.categories = append(a.categories, categoryDevelopment)
		a.aaguids = append(a.aaguids, developmentAAGUID)
	}
	return a, nil
}

// verify checks an attestation for keyID made over clientDataHash. Apple's
// signature over the authenticator data is checked before anything in it, so
// the reason returned for a refusal describes data Apple actually signed.
func (a *appAttest) verify(keyID string, raw, clientDataHash []byte, now time.Time) error {
	id, err := base64.StdEncoding.DecodeString(keyID)
	if err != nil || len(id) != sha256.Size || len(raw) == 0 {
		return errMalformed
	}
	var object attestationObject
	if a.decoder.Unmarshal(raw, &object) != nil || object.Format != "apple-appattest" || len(object.Proof.Chain) != 2 {
		return errMalformed
	}

	leaf, err := x509.ParseCertificate(object.Proof.Chain[0])
	if err != nil {
		return errMalformed
	}
	intermediate, err := x509.ParseCertificate(object.Proof.Chain[1])
	if err != nil {
		return errMalformed
	}
	intermediates := x509.NewCertPool()
	intermediates.AddCert(intermediate)
	if _, err := leaf.Verify(x509.VerifyOptions{
		Roots: a.roots, Intermediates: intermediates, CurrentTime: now,
		KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny},
	}); err != nil {
		return errors.New("certificate chain is not Apple's App Attest chain")
	}
	key, ok := leaf.PublicKey.(*ecdsa.PublicKey)
	if !ok || key.Curve != elliptic.P256() {
		return errMalformed
	}
	point, err := key.Bytes()
	if err != nil {
		return errMalformed
	}
	digest := sha256.Sum256(point)
	if !bytes.Equal(id, digest[:]) {
		return errors.New("certificate is for another key")
	}

	expected := sha256.New()
	expected.Write(object.Data)
	expected.Write(clientDataHash)
	nonce := slices.IndexFunc(leaf.Extensions, func(e pkix.Extension) bool { return e.Id.Equal(attestNonceOID) })
	if nonce < 0 {
		return errMalformed
	}
	var value struct {
		Nonce []byte `asn1:"explicit,tag:1"`
	}
	rest, err := asn1.Unmarshal(leaf.Extensions[nonce].Value, &value)
	if err != nil || len(rest) != 0 || !bytes.Equal(value.Nonce, expected.Sum(nil)) {
		return errors.New("attestation was made for another enrollment")
	}
	return a.checkAuthData(object.Data, id)
}

func (a *appAttest) checkAuthData(data, id []byte) error {
	const (
		credentialStart = 55
		credentialEnd   = credentialStart + sha256.Size
		attestedData    = 0x40
		hasExtensions   = 0x80
	)
	if len(data) <= credentialEnd || data[32]&attestedData == 0 || binary.BigEndian.Uint32(data[33:37]) != 0 ||
		binary.BigEndian.Uint16(data[53:55]) != sha256.Size || !bytes.Equal(data[credentialStart:credentialEnd], id) {
		return errMalformed
	}
	rpID := sha256.Sum256([]byte(a.appID))
	if !bytes.Equal(data[:32], rpID[:]) {
		return errors.New("attestation is for another app ID")
	}
	if !slices.ContainsFunc(a.aaguids, func(aaguid []byte) bool { return bytes.Equal(data[37:53], aaguid) }) {
		return fmt.Errorf("App Attest environment %q is not accepted", bytes.TrimRight(data[37:53], "\x00"))
	}

	// The credential ID is followed by a CBOR COSE key. iOS 27 and later then
	// append a map describing how the executable was distributed, usually
	// without setting the extensions flag.
	var coseKey map[int]cbor.RawMessage
	rest, err := a.decoder.UnmarshalFirst(data[credentialEnd:], &coseKey)
	if err != nil || len(coseKey) == 0 {
		return errMalformed
	}
	if len(rest) == 0 {
		if data[32]&hasExtensions != 0 {
			return errors.New("extensions flag is set without distribution claims")
		}
		return nil // Earlier iOS versions make no claim about distribution.
	}
	var claims struct {
		Category cbor.RawMessage `cbor:"apple_validation_category_01"`
		Build    string          `cbor:"apple_bundle_version_01"`
	}
	if err := a.claims.Unmarshal(rest, &claims); err != nil {
		return fmt.Errorf("unreadable distribution claims: %v", err)
	}
	category, ok := a.launchCategory(claims.Category)
	if !ok {
		return errors.New("distribution claims carry no readable launch category")
	}
	if !slices.Contains(a.categories, category) {
		return fmt.Errorf("launch category %d is not accepted", category)
	}
	// A minimum build lets operators refuse old builds without blocking each release.
	build, ok := buildNumber(claims.Build)
	if !ok {
		return fmt.Errorf("unreadable build number %q", claims.Build)
	}
	if slices.Compare(build, a.minBuild) < 0 {
		return fmt.Errorf("build %s is older than the minimum", claims.Build)
	}
	return nil
}

// launchCategory reads apple_validation_category_01, a UInt32 that Apple
// sends as four bytes, least significant first. A plain integer is taken too.
func (a *appAttest) launchCategory(raw cbor.RawMessage) (uint32, bool) {
	var four []byte
	if a.claims.Unmarshal(raw, &four) == nil {
		if len(four) != 4 {
			return 0, false
		}
		return binary.LittleEndian.Uint32(four), true
	}
	var number uint32
	return number, a.claims.Unmarshal(raw, &number) == nil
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
