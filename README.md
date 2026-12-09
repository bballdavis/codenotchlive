<a href="https://bballdavis.github.io/codenotchlive/">
  <img src="docs/static/img/readme/banner.webp" alt="CodeNotchLive: your AI usage rings, live on iPhone. The ring dashboard, the Lock Screen card and the Dynamic Island on iPhone." width="100%" />
</a>

<p align="center">
  <b>Your computer's Claude, Codex, Cursor and Antigravity usage rings, live on your iPhone.</b><br />
  In the app, on the Lock Screen and in the Dynamic Island: at home over Wi-Fi, anywhere through a relay you run.
</p>

<p align="center">
  <a href="https://bballdavis.github.io/codenotchlive/"><img alt="Docs: bballdavis.github.io/codenotchlive" src="https://img.shields.io/badge/docs-bballdavis.github.io%2Fcodenotchlive-5EC8FF?style=for-the-badge&labelColor=050506&logo=docusaurus&logoColor=5EC8FF" /></a>
  <a href="https://testflight.apple.com/join/JcvzQpMr"><img alt="iPhone: TestFlight opening soon" src="https://img.shields.io/badge/iPhone-TestFlight%20soon-4ED98A?style=for-the-badge&labelColor=050506&logo=apple&logoColor=white" /></a>
  <a href="relay/compose.yaml"><img alt="Relay: one Docker container" src="https://img.shields.io/badge/relay-docker%20compose-FFD84D?style=for-the-badge&labelColor=050506&logo=docker&logoColor=FFD84D" /></a>
  <a href="https://github.com/vinzdg/codenotch"><img alt="Built on Codenotch" src="https://img.shields.io/badge/built%20on-Codenotch-FF8F4D?style=for-the-badge&labelColor=050506" /></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-FF5C9A?style=for-the-badge&labelColor=050506" /></a>
</p>

<h3 align="center">
  <a href="https://bballdavis.github.io/codenotchlive/">Read the guide at bballdavis.github.io/codenotchlive</a>
</h3>

<p align="center">
  <a href="https://bballdavis.github.io/codenotchlive/">Get started</a> ·
  <a href="https://bballdavis.github.io/codenotchlive/tour/">Visual tour</a> ·
  <a href="https://bballdavis.github.io/codenotchlive/managed-relay/">Run a relay</a> ·
  <a href="https://bballdavis.github.io/codenotchlive/architecture/">Architecture</a> ·
  <a href="https://bballdavis.github.io/codenotchlive/testing/">Build and test</a> ·
  <a href="https://bballdavis.github.io/codenotchlive/contributing/">Contributing</a>
</p>

---

## Highlights

<table>
  <tr>
    <td width="33%" valign="top">
      <img src="docs/static/img/readme/card-live.webp" width="260" alt="CodeNotchLive live on iPhone: rings in the Dynamic Island, a notch of rings and percentages on the Lock Screen, and the Go Live button in the app." />
      <br />
      <b>Live on the Lock Screen</b><br />
      Start a Live Activity and your fullest limits ride along in the Dynamic Island and on the Lock Screen, colour-coded as they fill.
    </td>
    <td width="33%" valign="top">
      <img src="docs/static/img/readme/card-detail.webp" width="260" alt="A provider card on iPhone: Claude's session, weekly and model limits with reset times, pace and token history." />
      <br />
      <b>Every limit, one tap away</b><br />
      Tap a ring for each window's reset time, your pace against it, token history, and what used it. Then jump straight into Claude or ChatGPT.
    </td>
    <td width="33%" valign="top">
      <img src="docs/static/img/readme/card-relay.webp" width="260" alt="A terminal setting two relay values in .env and running docker compose up, under the CodeNotchLive Relay notch." />
      <br />
      <b>Anywhere, on your own relay</b><br />
      One container on your home server reaches your computer when you're out. Phones enroll with App Attest, and Live Activity pushes are sealed so Apple sees only that one arrived.<br />
      <a href="https://bballdavis.github.io/codenotchlive/managed-relay/">Run a relay →</a>
    </td>
  </tr>
</table>

<p align="center"><b><a href="https://bballdavis.github.io/codenotchlive/tour/">See every screen and setting in the visual tour →</a></b></p>

## Get the app

| | |
|---|---|
| **iPhone** | [Join the TestFlight beta](https://testflight.apple.com/join/JcvzQpMr) *(opening soon)*. iOS 17 or later; the Live Activity needs a Dynamic Island or Lock Screen. |
| **Computer** | [Codenotch](https://github.com/vinzdg/codenotch) with Phone Link, which today means a Mac: Codenotch's Windows and Linux app doesn't have Phone Link yet. Until its next release carries the fields the app reads, build it from the `codenotch` submodule: `make -C codenotch build` ([why](https://bballdavis.github.io/codenotchlive/codenotch/)). |

Then on the computer open **Settings → Phone → Connect a Phone**, and scan the code with CodeNotchLive. Want a look first? Tap **Try demo rings**.

## Run the relay

At home the phone talks to your computer directly. To see your rings from anywhere, run the relay on any Docker host that can reach your computer, behind your own HTTPS hostname:

```bash
mkdir codenotchlive-relay && cd codenotchlive-relay
curl -fsSLO https://raw.githubusercontent.com/bballdavis/codenotchlive/main/relay/compose.yaml
curl -fsSL -o .env https://raw.githubusercontent.com/bballdavis/codenotchlive/main/relay/.env.example
```

Set two values in `.env`:

```dotenv
RELAY_DEVICE_ORIGIN=https://rings.example.net   # your HTTPS hostname for phones
RELAY_MAC_NETWORKS=192.168.1.50/32              # your computer's LAN address
```

```bash
docker compose up -d
```

Point your reverse proxy at `127.0.0.1:8794`, open the dashboard at `http://127.0.0.1:8795`, and add your phone and your computer. The [relay guide](https://bballdavis.github.io/codenotchlive/managed-relay/) has Caddy and Traefik examples, sign-in proxies and Live Activity push.

<details>
<summary>What's in <code>compose.yaml</code></summary>

```yaml
services:
  relay:
    image: ghcr.io/bballdavis/codenotchlive-relay:latest
    ports:
      - "127.0.0.1:8794:8080" # device API: forward HTTPS here from your proxy
      - "127.0.0.1:8795:8081" # dashboard
    environment:
      RELAY_DEVICE_ORIGIN: ${RELAY_DEVICE_ORIGIN:?set RELAY_DEVICE_ORIGIN in .env}
      RELAY_ADMIN_ORIGIN: ${RELAY_ADMIN_ORIGIN:-http://127.0.0.1:8795}
      RELAY_ADMIN_TOKEN: ${RELAY_ADMIN_TOKEN:-}
      RELAY_MAC_NETWORKS: ${RELAY_MAC_NETWORKS:?set RELAY_MAC_NETWORKS in .env}
      RELAY_APP_ATTEST_APP_ID: ${RELAY_APP_ATTEST_APP_ID:-Z8F9MLDQGX.com.bballdavis.codenotchlive}
      RELAY_APP_ATTEST_MIN_BUILD: ${RELAY_APP_ATTEST_MIN_BUILD:-1}
      RELAY_APP_ATTEST_ALLOW_DEVELOPMENT: ${RELAY_APP_ATTEST_ALLOW_DEVELOPMENT:-0}
    volumes:
      - state:/state
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    restart: unless-stopped

volumes:
  state:
```

</details>

## How it fits together

```mermaid
flowchart LR
  P["Claude · Codex · Cursor · Antigravity · …"] --> M["Codenotch on your computer<br/>Phone Link"]
  M -- "home Wi-Fi" --> I["CodeNotchLive<br/>on iPhone"]
  M -- LAN --> R["Your relay<br/>(Docker)"]
  R -- "HTTPS, anywhere" --> I
  R -. "sealed Live Activity pushes" .-> I
```

The computer does all the reading; your phone only ever talks to your computer or your relay. More in [Architecture](https://bballdavis.github.io/codenotchlive/architecture/).

## Build from source

```bash
git clone --recurse-submodules https://github.com/bballdavis/codenotchlive.git && cd codenotchlive
brew install xcodegen
make -C codenotch build                      # Codenotch for the Mac
xcodegen generate --spec iOS/project.yml     # the iPhone app
open iOS/CodeNotchLive.xcodeproj
```

Signing is picked up from the Apple Development certificate in your keychain. See [Build and test](https://bballdavis.github.io/codenotchlive/testing/).

## Contributing

Pull requests go into **`dev`**; `main` only moves on a release. Phone Link and provider changes go to [Codenotch](https://github.com/vinzdg/codenotch). Keep private values (hostnames, addresses, keys) in ignored `.env` files. Start with [Contributing](https://bballdavis.github.io/codenotchlive/contributing/).

## Credits

CodeNotchLive is built on [**Codenotch**](https://github.com/vinzdg/codenotch) by Vinz, the macOS app that pins your AI usage limits to the notch. Every provider integration and Phone Link itself are Codenotch's; this repository adds the iPhone app and the relay, and shares Codenotch's ring drawing through the [`codenotch`](codenotch) submodule. MIT licensed, like Codenotch.

The wordmark and headings are set in [Orbitron](https://github.com/theleagueof/orbitron), the open face nearest Codenotch's own wordmark, under the SIL Open Font License ([`fonts/OFL.txt`](fonts/OFL.txt)); the app, relay dashboard and docs each carry a copy.
