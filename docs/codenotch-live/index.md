---
slug: /
title: CodeNotchLive
hide_title: true
description: Your Mac's Codenotch usage rings on your iPhone, on the Lock Screen and in the Dynamic Island.
---

<h1 className="cnl-hero" aria-label="CodeNotchLive">codenotch<span className="cnl-live">live</span></h1>

CodeNotchLive puts your Mac's [Codenotch](https://github.com/vinzdg/codenotch)
usage rings on your iPhone. The Mac keeps doing the work: it reads Claude
Code, Codex, Cursor, Antigravity and the other providers Codenotch knows, and
serves those readings over its built-in Phone Link. The iPhone shows them in
the app, on the Lock Screen and in the Dynamic Island.

![CodeNotchLive on iPhone: the ring dashboard, the Lock Screen card and the Dynamic Island](/img/readme/banner.webp)

## What you need

| Piece | What it does | Where to get it |
| --- | --- | --- |
| **Codenotch for Mac** | Reads your providers and runs Phone Link | Build it from the `codenotch` submodule for now: see [Codenotch and the Mac](codenotch.md) |
| **CodeNotchLive for iPhone** | Shows the rings, the Live Activity and each provider's detail | [TestFlight](https://testflight.apple.com/join/CODENOTCHLIVE) (opening soon) |
| **A relay** (optional) | Reaches your Mac when your phone is away from home | One Docker container: see [Run a relay](managed-relay.md) |

## Get started

1. On the Mac, run Codenotch and open **Settings → Phone → Connect a Phone**.
2. On the iPhone, open CodeNotchLive and scan the QR code or paste the pairing
   link. Allow local-network access. For a first test, keep both devices on
   the same network.
3. Tap a ring to see that provider's windows, reset times, pace and what used
   it.
4. Tap **Start Live Activity**. Tap the compact ring to open the large summary
   in the app, or touch and hold it to open the expanded Island.

Not ready to pair? **Try demo rings** shows the whole interface with sample
readings.

## Away from home

On your home network the phone talks to the Mac directly. To keep the rings
current anywhere, run the [relay](managed-relay.md): a small container on a
host that can reach your Mac, behind your own HTTPS hostname. The phone pairs
with the relay's dashboard, then picks one of the Macs linked there. With
push turned on, the relay keeps the Live Activity current while the phone is
locked.

A private VPN with a route to the Mac's LAN address works too, with nothing
extra to run.

## How fresh are the readings?

With the app open, the phone shows a change within about a second of the Mac.
In the background it refreshes when iOS allows, or every minute or so through a
relay with push. A reset countdown keeps running on the phone, and a reading
past its freshness window is marked stale until the next one arrives.

## Privacy

Readings travel from your Mac to your phone, directly or through a relay you
run. Pairing uses per-device keys; relay pushes are sealed so Apple sees only
that a push was delivered. Nothing is sent to the app's publisher.
