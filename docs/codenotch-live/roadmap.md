---
title: Delivery plan
---

## V1 self-hosted companion

- Keep the provider pipeline, pairing server, and preferences on the Mac.
- Share the existing ring components and data contract across the app and
  extension.
- Use foreground refresh and best-effort background refresh. Keep a local
  last reading and expose stale state.
- Validate the iPhone client against the v3 protocol, use simulator demos
  for fast iteration, and complete a physical-device pairing and Island pass.
- Bring provider improvements in with reviewed upstream merges.

The test release is ready for broader device testing when a freshly installed
phone can pair, start the activity, select the right provider from the Island,
and recover after the Mac goes offline. Run the scenario once on a local
network and once through the managed relay from a cellular connection. The
managed relay release gate includes TestFlight app attestation, dashboard
isolation, phone revocation, and hybrid TLS verification at the deployed edge. Treat iOS
background delivery as an observed result. A delayed refresh must leave a
stale indicator and a way to reconnect by opening the app.

Review the first upstream merge against the same device checklist. A Mac
release can change provider definitions, headline choices, or the pairing
schema independently of the iPhone build.

## Optional encrypted push delivery

Keep the self-hosted connection as the default. Prototype a compact,
authenticated encrypted payload for ring values and reset times. The paired
bridge and iPhone own the content key. The relay and APNs can see delivery
metadata such as destination and timing. First prove the widget extension
can decrypt and render while the iPhone is locked and the app is suspended.

If the prototype passes, use a relay that keeps the app-specific APNs key on
infrastructure controlled by the publisher. Bind each sender to an
iPhone-registered active destination. Have the relay construct the quiet
ActivityKit update itself. Reject expired or replayed submissions, combine
queued updates, enforce per-pair and service-wide rate limits, and support
revocation. Retain routing state and queued ciphertext only as long as
delivery requires. The phone continues to read detailed usage directly from
the user’s bridge.
