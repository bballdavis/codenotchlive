---
title: Upstream updates
---

## Branches and remotes

| Name | Purpose |
| --- | --- |
| `origin` | The CodeNotchLive fork. Work lands on `dev`; `main` holds releases. See [Contributing](contributing.md). |
| `upstream` | `https://github.com/vinzdg/codenotch.git`, the original Codenotch repository. |
| `upstream/sync/<revision>` | A temporary branch integrating one upstream revision into the current fork. |

Merge upstream changes into the fork so Git retains the shared ancestry.
Provider fixes then arrive through normal merges. Keep mobile work in
`iOS/` and limit desktop diffs to Phone Link, shared ring rendering, and the
fork’s build identity. Avoid copying provider implementations.

## Bring in a release

```sh
Scripts/sync-upstream.sh check
Scripts/sync-upstream.sh prepare
```

`check` fetches and compares the two remotes. `prepare` creates a separate
worktree and a candidate merge from the remote fork’s `dev`. Set
`SYNC_BASE=main` to compare against the release branch instead. It reports the
directory to enter. If an upstream edit conflicts, resolve it there and
finish the merge. The original working tree stays available for feature work.

Review the upstream log and the fork delta, especially the snapshot fields
and ring appearance. Run desktop, iOS, and docs checks before pushing the
candidate and opening a PR into the fork’s `dev`. Merge the PR with a merge
commit so the imported upstream commits remain ancestors. The next check
will then report the new upstream base, and the merge reaches `main` with the
next release. GitHub’s scheduled upstream check
writes the current status to its job summary; the preparation step is also
available locally any time.

## Update distribution

Repository sync is how the wrapper inherits changes. Test builds keep
Sparkle’s upstream appcast disabled so installing an upstream release cannot
replace the fork and remove its Phone Link additions. Use the fork’s built
artifact for testing. If the fork later ships an automatic updater, give it an
appcast and signing key controlled by the fork.


## GitHub workflows

**Companion upstream sync** checks every Monday once the workflow is on the
default branch and Actions is enabled for the fork. Its run summary lists
upstream commits that the fork still needs.

Run it manually with **Prepare a candidate and open a sync PR** to open a PR
for a clean merge. Set the repository variable `COMPANION_AUTO_SYNC` to
`true` to request the same behavior on the weekly run. GitHub’s *Allow GitHub
Actions to create and approve pull requests* setting must allow PR creation,
and GitHub may require workflow approval for a bot-created PR. Conflicts are
reported in the run and can be resolved using the local worktree flow above.

**Companion CI** tests the original Mac app and the iPhone wrapper and builds
the Docusaurus site. It attaches the built docs as a workflow artifact.
