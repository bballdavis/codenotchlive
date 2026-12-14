# Syncing with upstream Codenotch

CodeNotchLive builds on [vinzdg/codenotch](https://github.com/vinzdg/codenotch).
The Mac app lives in the `codenotch/` submodule, which points at our fork
(`bballdavis/codenotch`, branch `feature/phone-link-companion-detail`). The
iPhone app in `iOS/` compiles a list of the Mac app's files directly
(`iOS/project.yml`), so a change to one of those files is a change to both apps.

Most of what upstream ships needs nothing from us. The work is in the places
where the two apps touch, and this page is the map of them. Last synced:
**1.29.0** (2026-12-14).

## The idea: keep our changes in few, small places

Every line we change in a file upstream also edits is a future conflict. So:

- **Add, don't edit.** Our additions go in files upstream doesn't have
  (`PhoneLinkSnapshotRevision.swift`, `iOS/Shared/UsageSnapshot.swift`).
- **Where an edit is unavoidable, make it one line and say why in a comment.**
- **Take upstream's shape and names** for anything both sides do (the Phone
  Link snapshot fields, types and wire keys), then adapt the iPhone app to it.
  Upstream's `PHONE-LINK-V3.md` is the contract.
- If something of ours would help upstream, offer it as a PR (`bballdavis`
  already landed the snapshot detail as #640). Whatever they accept stops being
  our delta.

## What we carry, and where

### Edits inside files upstream also changes

| File | Our edit |
|---|---|
| `Sources/PhoneLink/PhoneLinkSnapshot.swift` | `ServerInfo.revision`, and `server` is `var` so the revision can be stamped on |
| `Sources/PhoneLink/PhoneLinkSnapshotBuilder.swift` | `paceNow` (pace read on the minute) with `quantizedPace(...)` around the three pace values; the session state `"success"` (upstream sends `"idle"`) |
| `Sources/App/AppDelegate.swift` | the two Phone Link closures call `currentData(...)`, not `current(...)` plus an encode |
| `Sources/PhoneLink/PhoneLinkRequestHandler.swift`, `PhoneLinkServer.swift` | the long poll: `?after=<revision>` waits for the next change |
| `Sources/Features/ProviderRing.swift` | compiles for iOS too: `#if os(macOS)` around Mac-only parts, `customIconData`, `glows`, `UnderRingReading`, a clock-driven arc and pulse |
| `Sources/Features/TooltipCard.swift` | the shared card pieces moved out (below) |
| `Sources/Model/UsageModel.swift` | `Percent` moved out to `Model/Percent.swift` so the iPhone can use it |
| `Sources/Settings/AccentColor.swift` and other small settings types | `#if os(macOS)` around AppKit, so they compile for iOS |

### Files that exist only for us

- `Sources/PhoneLink/PhoneLinkSnapshotRevision.swift`: the revision hash, the
  shared build for phones that read together, `currentData`.
- `Sources/Features/UsageCardComponents.swift` and `TooltipTail.swift`: code
  **moved** out of `TooltipCard.swift` so the iPhone can use it.
- `Sources/Notch/NotchSurface.swift`, `Sources/Model/Percent.swift`.
- `iOS/Shared/UsageSnapshot.swift`: the phone's `Identifiable` conformances,
  reset-credit date helpers, and short initialisers for the demo readings.

### Where we differ on the wire

Only one thing differs from upstream's documented contract, and it is additive:
session `state` can be `"success"`. `server.revision` is an extra field. Upstream
clients ignore both.

## The routine

```bash
cd codenotch
git remote add upstream https://github.com/vinzdg/codenotch.git   # once
git fetch upstream
git checkout feature/phone-link-companion-detail
git merge upstream/main
```

Then, in this order:

1. **Look before you resolve.** `git diff --name-only --diff-filter=U` and
   `git diff --stat HEAD...upstream/main -- Sources/PhoneLink Sources/Features`
   tell you what upstream touched in our areas. Read `PHONE-LINK-V3.md`'s diff.
2. **Localizable.xcstrings**: never by hand.
   `../Scripts/merge-xcstrings.py upstream/main`
   (three-way by key, upstream's formatting; it refuses if the format changes).
3. **PhoneLink data files** (`PhoneLinkSnapshot`, `PhoneLinkSnapshotBuilder`,
   `PhoneLinkRingSettings`, `CustomEndpoint`, `CostModel`, `AppDelegate`): take
   upstream's file (`git checkout --theirs <file>`), then re-apply the table
   above. That is the whole job; do not merge hunk by hunk.
4. **Views** (`ProviderRing`, `TooltipCard`): resolve toward our version, then
   port what upstream changed. If upstream edited code we moved (a pace-tick
   width in `TooltipCard.swift` really lives in `UsageCardComponents.swift`),
   make the same edit there. If upstream added a property a view reads (the
   focus clock's `isFocusClock`), thread it through `UnderRingReading`.
5. **Compile the Mac app, then the iPhone app** (below). The compiler finds
   what step 4 missed.
6. Commit the merge, push the fork branch, then in this repo
   `git add codenotch` on a branch such as `chore/sync-upstream-<version>`.

## Building and testing

Run from a copy on the internal disk: test hosts hang on files on MegaDrive.

```bash
rsync -a --delete --exclude .git --exclude build --exclude site --exclude '*.xcodeproj' \
  codenotch/ ~/cnl-build/codenotch/
cd ~/cnl-build/codenotch && xcodegen generate
xcodebuild -project Codenotch.xcodeproj -scheme Codenotch -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" CODE_SIGN_STYLE=Automatic test
```

```bash
# iPhone app: build in place, test from a copy
xcodegen generate --spec iOS/project.yml
xcodebuild -project iOS/CodeNotchLive.xcodeproj -scheme CodeNotchLive \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- \
  CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build-for-testing
```

Last result: Mac 3,139 tests, iPhone 33 tests, no failures.

## What breaks, and the fix

| Symptom | Cause | Fix |
|---|---|---|
| `has no member 'providerID'` | upstream names it `providerId` | use `providerId` (Swift name and wire key) |
| `missing arguments for parameters 'since', 'why'` (iOS demo) | upstream's snapshot structs have no defaults | add a short initialiser in `iOS/Shared/UsageSnapshot.swift`; do not edit upstream's struct |
| `argument 'x' must precede argument 'y'` | upstream reordered the memberwise fields | reorder the call |
| `cannot find 'someFlag' in scope` in `UnderRingReading` | upstream's `ProviderReading` gained state our extracted view needs | add it as a parameter on `UnderRingReading`, pass it from `ProviderReading` |
| `ForEach` wants `Identifiable` | upstream dropped the conformance | extension in `iOS/Shared/UsageSnapshot.swift` |
| Mac-only API in a file listed in `iOS/project.yml` | upstream used AppKit in a shared file | wrap in `#if os(macOS)`; if it is new Mac-only behaviour, leave the iPhone out of it |
| Revision never settles / long poll never waits | a new field changes with the clock | quantise it like the pace markers, or leave it out of the revision |

## When upstream adds a field to the Phone Link snapshot

It lands in `PHONE-LINK-V3.md`. Decode it on the phone only if the phone should
show it (the structs ignore unknown keys, so nothing breaks if not). If our
`revision` is meant to change when it changes, it already does: the hash covers
every field except `generatedAt`.
