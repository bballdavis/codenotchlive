---
title: Architecture
---

## Data flow

| Layer | Responsibility |
| --- | --- |
| Codenotch on the computer | Provider sign-ins, polling, quota normalization, session detection, ring order, and appearance preferences. |
| Built-in Phone Link server | Private-network pairing, request authentication, and encrypted snapshot responses. |
| CodeNotchLive on iPhone | QR pairing, secure local storage, foreground and best-effort background refresh, details, and ActivityKit updates. |
| WidgetKit extension | Render the ActivityKit snapshot on the Lock Screen and in the compact, minimal, and expanded Island. |

```text
Provider sessions → Codenotch UsageStore → Desktop ring presentation
                             │
                             └─ Phone Link v3 → iPhone snapshot
                                                    ├─ Ring details
                                                    └─ ActivityKit → Island and Lock Screen
```

The iPhone receives the same provider IDs and usage windows the desktop
already computes. The computer applies its headline choices before sending a
snapshot. It also sends the original five-hour and weekly window IDs so the
compact Island can choose the highest spent percentage even when the computer’s
main ring uses a different window. The app and widget use the same activity
projection. The full app shows all delivered providers in the computer's order, and the
activity card shows as many rings as fit with a count for the rest.

## Codenotch code

The iOS targets compile Codenotch’s Phone Link crypto, quota
colors, ring arc, percentage formatting, and provider glyphs from the
[`codenotch` submodule](codenotch.md). Changes to provider adapters, sign-in,
and polling reach the computer through Codenotch itself. The iPhone consumes those readings
without adding a provider SDK, account login, or separate computer daemon.
The computer remains the authority for Phone Link pairing and provider readings.
The app and widget own a compatible v3 JSON decoder, accepting unknown fields,
both legacy and ISO-8601 reset-credit dates, both session ownership keys, and
missing or incompatible optional presentation fields. New providers can use
the existing window model and fall back to their display name when their glyph
is unfamiliar. The relay forwards the full authenticated snapshot to the app.
Live Activity pushes retain a separate compact projection for the APNs size
limit. Future producer changes should preserve existing v3 fields and their
types, with incompatible protocol changes explicitly versioned.
The [managed relay](managed-relay.md) adds its own phone enrollment, computer
selection and private dashboard. It connects to the computer using the same
Phone Link protocol and gives the iPhone a single HTTPS endpoint.

Mobile additions to the v3 JSON are optional. They carry window IDs, provider
glyphs, and the subset of the computer’s preferences that controls the iPhone usage
arcs and labels. Old v3 snapshots still render using their headline and
defaults. The desktop’s window positioning, custom icons, pace marks, agent animations and local-runtime
cells belong to the computer in v1. Phone Link’s current scope is provider quota
readings.

## Phone Link

| Request | When the iPhone uses it |
| --- | --- |
| `POST /api/v3/pair` | A user scans or pastes the one-time QR link from the computer. |
| `GET /api/v3/snapshot` | Opening the app, or an iOS background refresh. |
| `GET /api/v3/snapshot?after=…` | While the app is open: the computer answers once its snapshot's revision differs, or after 20 seconds. |
| `POST /api/v3/refresh` | Pull-to-refresh or the explicit refresh button. |

Every snapshot carries `server.revision`, a digest of everything in it except
`generatedAt`. While the app is open it sends the revision it holds back as
`?after=`, which is part of the signed URI. The computer rebuilds the snapshot every
half second until the revision differs, so the dashboard changes within about
a second of the computer's, and the 20-second ceiling keeps `generatedAt` fresh
while nothing moves. Pace is read on the minute, so the clock alone changes
the revision at most once a minute. The app starts waits at least 4 seconds
apart: while an agent works the readings change every couple of seconds, and
the relay accepts 64 signed requests per phone in any 3 minutes. A managed
relay passes the same wait through as `POST /v1/device/wait`. Phones waiting
on one computer from the same revision share a single wait there, because all relay
traffic reaches a computer from one address. Against a computer or relay without
revisions the app polls every 30 seconds.

Phone Link v3 authenticates requests and encrypts responses with keys derived
for the pairing. The phone keeps the connection credential in Keychain. The
last verified reading stays local to that pairing and can be shown with a
stale indication while the computer is unreachable. The computer keeps all provider
credentials. The computer can revoke a phone from its Phone settings.

The phone only accepts the private IPv4 hosts advertised by Phone Link. If
the computer’s address changes, generate a fresh QR code. A VPN subnet route can
make the same private address reachable from outside the home network.

Pairing starts at the computer’s window and closes on success or expiry. A phone
request signs its method, path, timestamp, nonce, and body. The client verifies
the encrypted response before applying or caching it. If an unauthenticated
error or a network failure arrives, the app keeps the current pairing and
last verified reading. Disconnect on iPhone deletes its local pairing and
cache. Remove the device on the computer to revoke its server-side access.

[Upstream v3 protocol and test vectors](https://github.com/vinzdg/codenotch/blob/main/PHONE-LINK-V3.md)

## Activity lifecycle

The user starts one Live Activity from the app. Foreground fetches can supply
new ActivityKit content immediately. When the app is suspended, iOS
schedules any background fetches. The widget renders its provided content
and local timer. It cannot open a network connection. A successful snapshot
advances the stale date. iOS controls the lifetime of a Live Activity.

Through a [managed relay](managed-relay.md#push-live-activity-updates) with
push on, the relay also updates the activity while the app is suspended. The
app starts the activity with an ActivityKit push token and registers it
with the relay. The registration carries the island settings and a
per-pairing AES-256 key from a file in the App Group the app shares with its
widget. The widget that draws a Live Activity can't reach the Keychain, so the
key isn't kept there. The relay reads the computer every 20 seconds and trims the snapshot to the
windows the activity draws. It seals that snapshot with the key and pushes
`{"sealed": …}` as the activity's content state. When the widget decodes the
content state, it opens the seal and builds the state with the same
`activityContent` the app uses. Ring selection stays in one place, and APNs
carries only ciphertext. A reading stays live for five minutes, whether a
push or an app refresh brought it. While it's live, the card shows a green
dot; after that the activity goes stale, and the card shows the reading's age
instead.

[Apple’s Live Activity update model](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
