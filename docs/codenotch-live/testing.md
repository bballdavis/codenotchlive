---
title: Build and test
---

## Requirements

- Xcode with the iOS Simulator runtime and the macOS SDK Codenotch requires.
- A clone with its submodule: `git clone --recurse-submodules`. See
  [Codenotch on your computer](codenotch.md).
- XcodeGen. Install it with `brew install xcodegen`.
- The iPhone app targets iOS 17 or later. Pick an Island-equipped iPhone for
  compact and expanded presentation tests.

## Local builds

Run these commands from the repository root.

```sh
make -C codenotch build        # the Mac app with Phone Link
xcodegen generate --spec iOS/project.yml
open iOS/CodeNotchLive.xcodeproj
```

Use the **CodeNotchLive** scheme to build the app and embedded widget extension.
On a physical iPhone, choose your development team in Signing & Capabilities
for both targets. A distributed build would be signed by its publisher.

The Mac build uses Codenotch's own bundle identity, so it reads your existing
preferences and provider profiles. Quit any installed copy of Codenotch
before launching it.

## Verification

The **CodeNotchLive** scheme includes the companion tests. On a simulator
with an available iPhone, run `xcodebuild test -project
iOS/CodeNotchLive.xcodeproj -scheme CodeNotchLive -destination
'platform=iOS Simulator,name=iPhone 17 Pro'`, substituting an installed device
name. The Mac’s `PhoneLinkTests`, in Codenotch, cover the server and crypto
protocol: run `make -C codenotch test-ci`. The relay's tests run with
`go test ./...` in `relay/managed`.

Use demo data for the first visual pass, then repeat with a paired computer.
The generated Simulator target has its own Keychain entitlement. Hardware
uses the normal Xcode provisioning profile.

For a relay pass, use a deployed [Managed relay](managed-relay.md) and a
real iPhone, because the Simulator has no App Attest. Pair the phone, choose
the computer, and relaunch the app. A successful relaunch should retain both.

| Check | Expected result |
| --- | --- |
| Demo compact activity | Codex’s 88% weekly window wins over the lower five-hour limits. |
| Tap the compact Island | The app opens its large ring card and selects Codex. |
| Touch and hold / Lock Screen | The system renders the activity card: a notch hanging from a black band, each ring with its percentage beside it, and a green dot. With more than three providers, the fullest three show and a grey count stands for the rest. |
| Change an appearance setting in Codenotch | Refresh copies used/remaining, weekly placement, dash and label settings. |
| Manual refresh | The phone asks the computer to refresh its providers, then displays the resulting snapshot. |
| App open on the dashboard, usage changes on the computer | The phone shows the computer's new figure within about a second of the computer, directly or through a managed relay. |
| Quit or sleep the computer | The phone retains the last reading and marks it stale when its freshness window expires. |
| Reopen the iPhone app / wake the computer | The next successful fetch clears the stale indication for fresh provider readings. |
| Remove the pairing on the computer | The old phone credential can no longer fetch; the user can pair again with a fresh QR code. |
| Kill and relaunch the app while offline | The last verified reading for the current pairing is still available. |
| Managed relay with push on: start the activity, lock the phone, change usage on the computer | The Island and Lock Screen update within about two minutes. The relay log shows no APNs errors. |
| Same, then kill the app | Updates continue. |
| End the activity in the app, or revoke the phone in the dashboard | The relay stops pushing to it. |
| End the activity and start a new one straight away, then lock the phone | The new activity keeps updating. |
| Sleep the computer while pushing | About five minutes after the last push, the activity marks itself stale and its green dot gives way to the reading's age, which keeps counting. |

Complete a physical-device pass before distributing. Check the camera QR
flow, the local-network permission, lock and unlock behavior, and actual
Island gestures. Simulator results are useful for the visuals and routing,
but iOS background scheduling should be observed on the device.
