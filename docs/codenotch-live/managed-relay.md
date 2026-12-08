---
title: Managed relay
---

Use the managed relay to reach Codenotch from outside your home network. The
relay reaches your computer over the LAN and gives your iPhone a single HTTPS
origin. One small container serves both interfaces on separate ports.

| Listener | Who uses it | Container port |
| --- | --- | --- |
| Device API | CodeNotchLive on an enrolled iPhone | `8080` |
| Device dashboard | The relay operator, on the relay host's loopback address or through a sign-in proxy over HTTPS | `8081` |

The dashboard lists paired phones and linked computers with when each was last
used. You can add a phone, link a computer, revoke a phone, or unlink a computer. Every
phone paired to this relay can choose from its linked computers. Use separate relay
instances for separate groups of people or computers.

Times show in the zone chosen under **Time zone** in the dashboard's Settings
sheet. **Automatic**, the default, shows each computer its own time. With a
zone chosen, a computer in a different zone sees each time marked with that
zone, can point at it to see its own time, and Settings says how far apart
the two are.

The dashboard has no sign-in of its own. The relay refuses to start with a
dashboard origin other than loopback unless that origin is HTTPS and
`RELAY_ADMIN_TOKEN` is set. Your sign-in proxy adds that token to each
dashboard request after the operator signs in.

## Deploy the relay

Run the relay on a host that can reach your computer over the LAN and that your
reverse proxy can reach. Enable **Allow phones on this network** in
**Codenotch → Settings → Phone**. The repository's
[`relay/compose.yaml`](https://github.com/bballdavis/codenotchlive/blob/main/relay/compose.yaml)
runs the published image and reads your values from a `.env` file beside it,
so your hostnames and addresses never enter the repository:

```sh
mkdir codenotchlive-relay && cd codenotchlive-relay
curl -fsSLO https://raw.githubusercontent.com/bballdavis/codenotchlive/main/relay/compose.yaml
curl -fsSL -o .env https://raw.githubusercontent.com/bballdavis/codenotchlive/main/relay/.env.example
$EDITOR .env
docker compose up -d
```

The file it runs:

```yaml
services:
  relay:
    image: ghcr.io/bballdavis/codenotchlive-relay:latest
    ports:
      - "127.0.0.1:8794:8080" # device API
      - "127.0.0.1:8795:8081" # dashboard
    environment:
      RELAY_DEVICE_ORIGIN: ${RELAY_DEVICE_ORIGIN}      # https://rings.example.net
      RELAY_ADMIN_ORIGIN: ${RELAY_ADMIN_ORIGIN}        # http://127.0.0.1:8795
      RELAY_ADMIN_TOKEN: ${RELAY_ADMIN_TOKEN}          # only behind a sign-in proxy
      RELAY_MAC_NETWORKS: ${RELAY_MAC_NETWORKS}        # 192.168.1.50/32
      RELAY_APP_ATTEST_APP_ID: ${RELAY_APP_ATTEST_APP_ID}
      RELAY_APP_ATTEST_MIN_BUILD: ${RELAY_APP_ATTEST_MIN_BUILD}
    volumes:
      - state:/state
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    restart: unless-stopped

volumes:
  state:
```

To build the image from a checkout instead, replace `image:` with
`build: ./managed` and run Compose from `relay/`.

Set `RELAY_DEVICE_ORIGIN` to the public HTTPS hostname used in invitations.
Set `RELAY_MAC_NETWORKS` to the computer's private IPv4 address with `/32`. For
multiple computers, enter a comma-separated list of private CIDRs. Reserve the
addresses on your router so they remain stable.

With this file, the dashboard opens at `http://127.0.0.1:8795/` on the relay
host. From another computer, forward the port over SSH with
`ssh -L 8795:127.0.0.1:8795 <relay-host>` and open the same address.

`RELAY_APP_ATTEST_APP_ID` defaults to the TestFlight and App Store build,
`Z8F9MLDQGX.com.bballdavis.codenotchlive`. If you sign and ship your own build,
use its exact App ID prefix and bundle identifier instead. `RELAY_APP_ATTEST_MIN_BUILD` is the
oldest signed bundle build number the relay accepts. Raise it to retire
older builds. Newer builds keep enrolling without a relay change. Set
`RELAY_APP_ATTEST_ALLOW_DEVELOPMENT=1` to also accept development builds that a
developer on the same team installs from Xcode on iOS 27 and later. Earlier
iOS versions don't say how a build was distributed, so there the relay checks
only the app ID and the App Attest environment, and any production-environment
build of the app enrolls whatever this setting says. The app publisher provisions and distributes
CodeNotchLive with App Attest. People running a relay use the publisher's App
ID. They need no Apple Developer account. Pushing Live Activity updates is
optional and needs the publisher's APNs key, as
[Push Live Activity updates](#push-live-activity-updates) describes.

## Expose the device API

Terminate TLS at your internet-facing reverse proxy and forward only the
seven device routes to the device listener. This Caddy example assumes Caddy
runs on the same host as the Compose ports. Keep the upstream on loopback or
a private container network. Preserve request methods and paths because the
iPhone signs them. Keep the computer's Phone Link port and dashboard port off the
public listener.

```caddyfile
rings.example.net {
    tls {
        protocols tls1.3
        curves x25519mlkem768 x25519
    }

    @device path /v1/device/enroll /v1/device/sources /v1/device/source /v1/device/snapshot /v1/device/refresh /v1/device/wait /v1/device/activity
    handle @device {
        reverse_proxy 127.0.0.1:8794
    }

    handle {
        respond 404
    }
}
```

### Traefik with Pocket ID or Authentik

This file-provider example uses two hostnames on one Traefik entry point. It
assumes Traefik and the relay share a Docker network, so drop the host port
bindings from the Compose file. Only the seven device routes reach the device
listener, and they skip sign-in. The dashboard hostname reaches the admin
listener only through your sign-in middleware. Set `RELAY_ADMIN_ORIGIN` to
`https://relay-admin.example.net` for this layout. Generate a token with
`openssl rand -hex 32`, set it as `RELAY_ADMIN_TOKEN`, and put the same value
in the `relay-admin-token` middleware. Traefik adds it only after sign-in,
so a container that reaches the admin listener directly is still refused.

```yaml
tls:
  options:
    codenotchlive-device:
      minVersion: VersionTLS13
      curvePreferences: [X25519MLKEM768, X25519]

http:
  routers:
    codenotchlive-device:
      rule: Host(`rings.example.net`) && PathRegexp(`^/v1/device/(enroll|sources|source|snapshot|refresh|wait|activity)$`)
      entryPoints: [websecure]
      service: codenotchlive-device
      tls:
        certResolver: letsencrypt
        options: codenotchlive-device
    codenotchlive-admin:
      rule: Host(`relay-admin.example.net`)
      entryPoints: [websecure]
      middlewares: [authentik, relay-admin-token]
      service: codenotchlive-admin
      tls:
        certResolver: letsencrypt
    codenotchlive-admin-outpost:
      rule: Host(`relay-admin.example.net`) && PathPrefix(`/outpost.goauthentik.io/`)
      entryPoints: [websecure]
      service: authentik-outpost
      tls:
        certResolver: letsencrypt

  middlewares:
    authentik:
      forwardAuth:
        address: http://authentik-server:9000/outpost.goauthentik.io/auth/traefik
        trustForwardHeader: true
    relay-admin-token:
      headers:
        customRequestHeaders:
          X-Relay-Admin-Token: "<value of RELAY_ADMIN_TOKEN>"

  services:
    codenotchlive-device:
      loadBalancer:
        servers: [{url: "http://relay:8080"}]
    codenotchlive-admin:
      loadBalancer:
        servers: [{url: "http://relay:8081"}]
    authentik-outpost:
      loadBalancer:
        servers: [{url: "http://authentik-server:9000/outpost.goauthentik.io"}]
```

The outpost router carries Authentik's sign-in callback for the dashboard
hostname. Configure the Authentik proxy provider as forward auth for a single
application with `https://relay-admin.example.net` as its external host. For
Pocket ID, put OAuth2 Proxy or another forward-auth service in front of the
dashboard and point the middleware at it. Traefik keeps the original Host
header by default, which the dashboard requires. Keep the Docker network
limited to Traefik and the relay. The device listener accepts only enrolled
phones and new invites, and the admin listener requires the token. Traefik 3.8 accepts `X25519MLKEM768`. With only that group listed,
it refuses clients that cannot negotiate the hybrid group.

Keep the device hostname outside browser sign-in middleware. For dashboard
access through a proxy, give it a separate hostname, set
`RELAY_ADMIN_ORIGIN` to its exact HTTPS origin, and route to the admin
listener only after authentication. Have the proxy add the
`X-Relay-Admin-Token` header with the value of `RELAY_ADMIN_TOKEN`, and keep
the original dashboard Host and Origin headers intact. Pocket ID can provide OIDC sign-in through OAuth2 Proxy.
Authentik supports forward auth with an outpost. Apply the sign-in policy to
the entire admin hostname and restrict it to your operators.
[Pocket ID proxy services](https://pocket-id.org/docs/guides/proxy-services),
[Authentik forward auth](https://docs.goauthentik.io/add-secure-apps/providers/proxy/forward_auth/)

## Pair iPhone, then choose a computer

1. Open the dashboard and select the plus button next to **Phones**. In
   CodeNotchLive, select **Pair Device** and scan the dashboard QR code. The
   link can enroll one installation within five minutes.
2. On the computer, open **Codenotch → Settings → Phone → Connect a Phone…** and
   select **Copy Link**. In the dashboard, select the plus button next to
   **Computers**, paste this fresh Codenotch link and select **Link**. Repeat
   this step for any other computers.
3. In CodeNotchLive, select the computer. If the list was already open, pull
   to refresh. Open **Settings → Choose a computer** in the iPhone app to switch
   later.

The computer sees a Phone Link entry named **CodeNotchLive Relay**. Revoking a
phone in the dashboard stops future readings for that installation. Unlinking
a computer removes it for every paired phone. The dashboard asks before either one.
To revoke the relay itself, remove its entry from the computer's Phone settings.
CodeNotchLive then reports that the computer declined the relay. To restore
access, link a fresh Codenotch link the same way. The relay replaces
the pairing for that computer's address, so phones keep their selected computer.

## Push Live Activity updates

Without push, a phone's Live Activity changes only while CodeNotchLive is
open, plus the occasional background refresh iOS allows. With push on, the
relay reads each computer that has a running Live Activity every 20 seconds. It
pushes the change to the phone through Apple Push Notification service
(APNs), so the Dynamic Island and Lock Screen stay current while the phone
is locked.

Push is off until you turn it on under **Live Activity push** in the
dashboard's Settings sheet, which the button on the right of its notch opens.
You need the app publisher's APNs key:

1. In the Apple Developer account, open **Certificates, Identifiers &
   Profiles → Keys**. Add a key with **Apple Push Notifications service
   (APNs)**, set to **Sandbox & Production**, and download its `.p8` file.
   Apple offers it once. Note its Key ID.
2. In Settings, enter the Team ID from **Membership details**, the Key ID
   and the app's bundle identifier. When `RELAY_APP_ATTEST_APP_ID` is set,
   the relay fills in the team and bundle for you.
3. Choose the `.p8` file, turn on **Push updates** and select **Save**. The
   relay sends Apple a push for a token that can't exist, in the sandbox and
   in production. Apple answers `BadDeviceToken` only after it accepts the
   key, team and topic, so Settings reports a wrong key before saving,
   including one limited to a single environment, and keeps what you
   entered. Without that answer from both, push stays off.

The phone registers its Live Activity's push token when it starts the
activity and on each refresh. The relay keeps the registration with the
phone, so revoking the phone forgets it. It sends Xcode builds' tokens to
the APNs sandbox and other builds' tokens to production, and moves a token
to the other environment if APNs refuses it. TestFlight is not required.
When the activity ends, the phone asks the relay to forget that activity's
token, so a newer activity's registration stays. If APNs refuses a push for
another reason, the relay pauses that phone for five minutes.

Each push carries the rings sealed with AES-256-GCM, under a key the phone
generates for this relay pairing and keeps in the App Group it shares with
its widget, readable after the first unlock and never backed up. The widget opens
it on the phone. Apple sees when a push is delivered and roughly how large
it is, but not the providers, readings or reset times inside. The relay
pushes a change within about a minute. Changes go at high priority at most
every five minutes, and at low priority in between. A low-priority push every
minute keeps the time an unchanged activity shows current; iOS doesn't ration
those. The rings carry the computer's pace ticks while it shows pace. A tick moving
with the clock isn't a change, so the one-minute push moves it along. Each push keeps the activity current for five minutes. If the computer goes quiet, the activity goes stale, and the card shows the reading's age in place of its green dot.

The dashboard never shows the key again. It stays in the relay's data volume
with the computer pairing secrets, and it can push to every app on the
publisher's team, so protect the volume and its backups. **Remove key**
turns push off and erases it. iOS still ends a Live Activity after about
eight hours. Opening the app starts a new one.

## What the security checks cover

- An operator-created one-time invitation authorizes enrollment. For public
  HTTPS enrollment, the relay verifies Apple App Attest against its pinned
  Apple root, the configured app identity, the one-time code, and the
  installation's request-signing public key. On iOS versions that include
  distribution and build claims (iOS 27 and later), the relay requires a
  TestFlight or App Store build at or above `RELAY_APP_ATTEST_MIN_BUILD`, or
  also an Xcode development build with `RELAY_APP_ATTEST_ALLOW_DEVELOPMENT=1`.
  A failed attestation spends the invitation, and the relay logs why. Previously enrolled Debug installations cannot
  authenticate in HTTPS mode.
  [Apple's server validation guide](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server)
- Later requests are signed with the installation's Ed25519 key, stored in
  iOS Keychain. Each proof covers the method, path, timestamp, nonce, and
  body. The relay checks freshness, rejects repeat nonces, and checks
  revocation before serving readings. Each phone may send 64 signed requests
  in three minutes and have one computer request in progress. One installation
  cannot crowd out the others or exhaust the computer's Phone Link rate limit.
- TLS 1.3 with X25519MLKEM768 adds hybrid post-quantum key exchange between
  iPhone and TLS proxy. Apple's URLSession supports this from iOS 26 when
  the other end supports it. The example keeps conventional X25519 as a
  fallback. To require hybrid negotiation, remove `x25519` and test all
  supported phones. The final TLS terminator controls the actual handshake.
  [Caddy TLS settings](https://caddyserver.com/docs/caddyfile/directives/tls),
  [Apple's TLS support](https://developer.apple.com/videos/play/wwdc2025/314/?time=900),
  [RFC 10024](https://datatracker.ietf.org/doc/html/rfc10024)
- Device request signatures use Ed25519, which is not post-quantum. The
  phone's public key travels only at enrollment, inside the TLS connection,
  and stays in the relay's data volume. Hybrid TLS keeps a recorded
  enrollment from revealing it later. Revoke phones you no longer use.
- The relay reaches the computer with Phone Link v3. Requests carry HMAC-SHA256
  signatures, and responses use AES-256-GCM with keys derived from the
  pairing secret. These symmetric primitives do not depend on the key
  exchange that hybrid TLS protects. Keep this hop on your LAN.
- The relay itself is a trusted Phone Link client. It verifies and decrypts
  the computer's response, then returns the usage snapshot to the phone, with the
  same token history, project costs and session names a phone on the computer's
  network would see. Provider login credentials stay on the computer.
  The relay data volume holds revocable computer pairing secrets and device
  metadata. Protect the volume and its backups. Serve the relay behind the
  proxy on the same host or keep the proxy-to-relay connection private.

Before forwarding internet traffic, validate a TestFlight build on a physical
iPhone over cellular. Verify the public root and dashboard paths return 404,
an unsigned device request returns 401, and a revoked phone can no longer
refresh. On a machine with hybrid-capable OpenSSL, check the deployed TLS
edge with `openssl s_client -connect rings.example.net:443 -servername rings.example.net -tls1_3 -groups X25519MLKEM768`.

The managed relay feeds the same foreground and best-effort iOS refresh
paths as direct pairing. With push on, it also keeps running Live Activities
current while the phone is locked. See
[Push Live Activity updates](#push-live-activity-updates).
