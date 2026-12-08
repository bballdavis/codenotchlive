---
title: Contributing
description: How changes reach dev, and how releases reach main.
---

Thanks for helping. CodeNotchLive is a fork of
[Codenotch](https://github.com/vinzdg/codenotch): the iPhone app and the relay
live here, along with the Phone Link fields they need. Provider work belongs
upstream, where every
Codenotch user gets it.

## Branches

| Branch | What it holds | Who writes to it |
| --- | --- | --- |
| `dev` | Everything merged and tested, ahead of the next release | Pull requests |
| `main` | The latest release. The docs site, the relay image's `latest` tag and TestFlight builds come from here | Release pull requests from `dev` only |
| `feature/…`, `fix/…`, `docs/…` | One change each | You |
| `upstream/sync/…` | One upstream Codenotch merge | The upstream sync tooling |

`main` is protected: it takes no direct pushes and needs a passing
**Companion CI** run.

## Make a change

1. Branch from `dev` with a short topic name, such as `fix/stale-ring-colour`
   or `feature/relay-health-check`.
2. Keep iPhone work in `iOS/` and relay work in `relay/`. Limit Mac changes to
   Phone Link, shared ring rendering and the fork's build identity, so upstream
   merges stay easy. See [Upstream updates](upstream.md).
3. Run the checks in [Build and test](testing.md) that cover what you touched:

   ```sh
   make test-ci                              # Mac app
   xcodegen generate --spec iOS/project.yml  # then test the CodeNotchLive scheme
   (cd relay/managed && go test ./...)       # relay
   npm ci --prefix docs && npm run build --prefix docs
   ```

4. Open a pull request **into `dev`**. Say what changed and how you checked it;
   include a screenshot for anything you can see.

## Keys, hosts and other private values

Nothing private goes in the repository: no hostnames, LAN addresses, tokens,
APNs keys or signing identities.

- The relay reads its settings from the environment. Copy
  `relay/.env.example` to `relay/.env` and fill it in; `.env` and `.env.*`
  are ignored.
- Xcode signing comes from `Config/Signing.local.xcconfig`, which
  `Scripts/local-signing.sh` writes from your keychain and which is ignored.
- An APNs key is uploaded in the relay dashboard and stays in the relay's
  state volume.

If you find a secret in the history, report it privately through GitHub's
**Security → Report a vulnerability** rather than in an issue.

## Cut a release

1. Make sure `dev` is green and the device checklist in
   [Build and test](testing.md#verification) passes on a real iPhone.
2. Open a pull request from `dev` into `main` titled `Release vX.Y.Z`, and
   merge it with a merge commit.
3. Tag the merge commit `vX.Y.Z` and publish a GitHub release with its notes.
   The tag publishes `ghcr.io/bballdavis/codenotchlive-relay:X.Y.Z`; the
   push to `main` moves `latest` and redeploys the docs.
4. Upload the iPhone build to TestFlight from the same commit.
