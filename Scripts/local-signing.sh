#!/bin/bash
# Writes Config/Signing.local.xcconfig, the per-machine signing settings that
# Config/Signing.xcconfig includes, from the Apple Development certificate in
# this Mac's keychain. XcodeGen runs it before generating the iPhone project, so
# a fresh clone or worktree builds in the Xcode app with no team to set by hand.
#
# An existing file is never touched: edit it to pick another team, delete it to
# have it detected again. With no usable certificate nothing is written, and
# the project keeps the settings in iOS/project.yml, which is what CI relies on.
set -u

cd "$(dirname "$0")/.."
out=Config/Signing.local.xcconfig
[ -e "$out" ] && exit 0

identity=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
[ -n "$identity" ] || exit 0

# The Team ID is the certificate subject's OU. The code in brackets in its name
# is the developer's own id, which only sometimes matches it.
team=$(security find-certificate -c "$identity" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt sep_multiline 2>/dev/null \
    | sed -n 's/^ *OU=\([A-Z0-9]*\)$/\1/p' | head -1)
[ -n "$team" ] || exit 0

{
    echo "// Written by Scripts/local-signing.sh from the Apple Development certificate"
    echo "// in this Mac's keychain. Not committed. Edit it, or delete it to detect again."
    echo "DEVELOPMENT_TEAM = $team"
} > "$out"

echo "Wrote $out (team $team)"
