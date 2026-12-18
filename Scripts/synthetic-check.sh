#!/bin/bash
# Does the Mac app as it stands in the `codenotch` submodule still work with the
# relay and the iPhone app? The Mac's own snapshot builder writes the snapshot
# a Mac would send; the relay builds a push from it, and the phone reads it.
#
#   Scripts/synthetic-check.sh
#
# Needs macOS with Xcode, xcodegen and Go. The Mac app is built in a scratch
# copy, so the submodule is left as it is. Set WORK to keep the files.
set -euo pipefail
root=${ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
work=${WORK:-$(mktemp -d)}
snapshot="$work/mac-snapshot.json"
mkdir -p "$work"
echo "synthetic check: working in $work"

# Test hosts hang on files on an external disk, so everything runs from a copy.
mkdir -p "$work/repo"
rsync -a --delete --exclude .git --exclude build --exclude site --exclude '*.xcodeproj' \
  "$root/codenotch" "$root/iOS" "$root/relay" "$root/Scripts" "$root/Config" "$work/repo/"

echo "== 1/3 The Mac writes a snapshot"
cp "$root/Scripts/synthetic/SyntheticSnapshotExport.swift" "$work/repo/codenotch/Tests/"
(
  cd "$work/repo/codenotch"
  xcodegen generate >/dev/null
  TEST_RUNNER_CNL_SYNTHETIC_OUT="$snapshot" xcodebuild -project Codenotch.xcodeproj -scheme Codenotch \
    -destination 'platform=macOS' CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" CODE_SIGN_STYLE=Automatic \
    -only-testing:CodenotchTests/SyntheticSnapshotExport \
    -only-testing:CodenotchTests/PhoneLinkTests -only-testing:CodenotchTests/SnapshotTests \
    -derivedDataPath "$work/mac-build" \
    COMPILER_INDEX_STORE_ENABLE=NO test
)
test -s "$snapshot" || { echo "the Mac wrote no snapshot" >&2; exit 1; }

echo "== 2/3 The relay builds a push from it"
(cd "$work/repo/relay/managed" && CNL_SYNTHETIC_SNAPSHOT="$snapshot" go test -count=1 -run Synthetic -v ./...)

echo "== 3/3 The iPhone app reads it"
(
  cd "$work/repo/iOS"
  xcodegen generate >/dev/null
  device=$(xcrun simctl list --json devices available | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
for runtime in reversed(sorted(runtimes)):
    if "iOS" not in runtime:
        continue
    for device in runtimes[runtime]:
        if device["isAvailable"] and "iPhone" in device["name"]:
            print(device["udid"]); sys.exit(0)
sys.exit("No iPhone simulator is available")')
  xcrun simctl bootstatus "$device" -b >/dev/null 2>&1 || { xcrun simctl boot "$device"; xcrun simctl bootstatus "$device" -b; }
  TEST_RUNNER_CNL_SYNTHETIC_SNAPSHOT="$snapshot" xcodebuild -project CodeNotchLive.xcodeproj \
    -scheme CodeNotchLive -destination "id=$device" -derivedDataPath "$work/ios-build" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO \
    -parallel-testing-enabled NO -only-testing:CodeNotchLiveTests/SyntheticSnapshotTests test
)
echo "synthetic check passed"
