---
title: Local relay
---

Use a relay when you want the iPhone to reach Codenotch through a container
you run. A direct pairing is still available. The container forwards Phone
Link v3 requests to the Mac. The Mac keeps the pairing registry and provider
credentials. The phone and Mac encrypt readings end to end, so the relay
does not need a pairing secret, a database, or an Apple developer key.
For internet access and a separate device dashboard, see the
[Managed relay](managed-relay.md).

## Run on the same Mac

Start the fork’s Mac app and enable **Allow phones on this network** under
**Settings → Phone**. Then run the container from the repository root.

```sh
export CODENOTCH_RELAY_BIND_IP="$(ipconfig getifaddr en0)"
docker compose -f relay/compose.yml up -d
```

Use the private IPv4 address of your active interface if it is not `en0`.
The default published port is `8789`. Docker Desktop forwards to
`host.docker.internal:8788` by default. If Codenotch uses a different
port, set `CODENOTCH_PHONE_LINK_UPSTREAM` to the corresponding host and
port before starting the container. For a relay on another private-network
host, use the Mac’s private address in that variable and bind the container
to the relay host’s private address.

## Link the relay, then add a phone

1. In Codenotch, enter the relay’s private address and port under
   **Settings → Phone → Relay**, then click **Link Relay**.
2. Check that the pane shows **Linked to** the address. Codenotch verifies
   that the relay can reach a Phone Link v3 server before saving it.
3. Click **Connect a Phone…** and scan the QR code in CodeNotchLive on iPhone.
   In Simulator, use **Copy Link** and paste it into the pairing field.
   New pairings use the relay address. Re-pair an existing phone if you want
   it to use a different address.

The relay accepts the health, pairing, snapshot and manual refresh routes.
It uses the existing signed Phone Link requests and encrypted responses.
Run it on a private network or a private VPN route. This container supports
the V1 reading flow. For Live Activity updates on a locked phone, use the
[managed relay](managed-relay.md#push-live-activity-updates) with push on.
