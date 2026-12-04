---
slug: /
title: CodeNotchLive
---

CodeNotchLive puts your Mac’s Codenotch usage rings on iPhone. The Mac runs
Codenotch’s provider integrations and its built-in Phone Link server. Pair the
iPhone once to see those readings in the app, on the Lock Screen and in the
Dynamic Island.

## Get started

1. On Mac, run the fork and open **Settings → Phone → Connect a Phone**.
2. On iPhone, open CodeNotchLive and scan the QR code or paste the pairing link.
   Allow local-network access. Both devices need a route to the Mac’s private
   address. For an initial test, put both on the same network.
3. Tap a ring to see that provider’s windows and reset times.
4. Tap **Start Live Activity**. Tap its compact ring to open the large summary
   in the app, or touch and hold it to open the system’s expanded Island.

To pair the phone to your own dashboard first and reach your Mac away from
home, use the [Managed relay](managed-relay.md). The simpler
[Local relay](relay.md) forwards Phone Link on your LAN or VPN.

Use **Try demo rings** to exercise the interface before connecting to a Mac.
See [Build and test](testing.md) for Xcode and device steps.

V1 is self-hosted. The Mac can be reached away from home through a private VPN
with a route to its LAN address. The iPhone refreshes when CodeNotchLive is
active and when iOS grants background time. A reset countdown can continue
locally while an old usage reading is marked stale.

## Build these docs

Run `npm ci --prefix docs` followed by `npm run build --prefix docs` from the
repository root. The generated site is in `docs/build`. Use
`npm start --prefix docs` for the local preview. Set `DOCS_URL` and
`DOCS_BASE_URL` for a different host or repository path.
