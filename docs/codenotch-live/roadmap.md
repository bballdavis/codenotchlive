---
title: Delivery plan
---

## V1 self-hosted companion

- Keep the provider pipeline, pairing server, and preferences on the computer.
- Share the existing ring components and data contract across the app and
  extension.
- Use foreground refresh and best-effort background refresh. Keep a local
  last reading and expose stale state.
- Validate the iPhone client against the v3 protocol, use simulator demos
  for fast iteration, and complete a physical-device pairing and Island pass.
- Take provider improvements by moving the `codenotch` submodule forward.

The test release is ready for broader device testing when a freshly installed
phone can pair, start the activity, select the right provider from the Island,
and recover after the computer goes offline. Run the scenario once on a local
network and once through the managed relay from a cellular connection. The
managed relay release gate includes TestFlight app attestation, dashboard
isolation, phone revocation, and hybrid TLS verification at the deployed edge. Treat iOS
background delivery as an observed result. A delayed refresh must leave a
stale indicator and a way to reconnect by opening the app.

Review each Codenotch update against the same device checklist. A Codenotch
release can change provider definitions, headline choices, or the pairing
schema independently of the iPhone build.

## Encrypted push delivery

The managed relay pushes Live Activity updates when its operator turns push
on and supplies the publisher's APNs key. See
[Push Live Activity updates](managed-relay.md#push-live-activity-updates).
The iPhone registers each activity's token with a per-pairing content key.
The relay builds and seals a trimmed snapshot, and the widget opens it while
the phone is locked. APNs sees only delivery metadata. The relay rations
high-priority pushes, drops registrations that APNs refuses or that outlive
iOS's eight-hour limit, and forgets them when a phone is revoked.

Next:

- Restart the activity with a push-to-start token (iOS 17.2 and later) after
  iOS ends it. Never restart one the person dismissed.
- Have the computer seal the payload with a key the relay never holds, so the
  relay forwards ciphertext as well. Today the relay is a trusted Phone Link
  client and reads the snapshot anyway.
