#!/bin/bash
# Writes Config/Signing.local.xcconfig, the per-machine signing settings that
# Config/Signing.xcconfig includes, from the Apple Development certificate in
# this Mac's keychain. XcodeGen runs it before generating either project, so a
# fresh clone or worktree builds in the Xcode app with no team to set by hand.
#
# An existing file is never touched: edit it to pick another team, delete it to
# have it detected again. With no usable certificate nothing is written, and
# the projects keep the settings in project.yml, which is what CI and the
# maintainer's release builds rely on.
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

# The Mac app is signed by hand with the maintainer's Developer ID identity,
# which no other machine has, so Xcode builds sign with the Apple Development
# certificate instead, as the Makefile does on the command line. Skipped where
# the maintainer's own identity is present: swapping it out there would throw
# away the keychain "Always Allow" grant that its stable identity keeps alive.
project_team=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml | head -1)
if ! security find-identity -v -p codesigning 2>/dev/null \
    | grep -q "Developer ID Application: .*($project_team)"; then
    {
        echo "CODE_SIGN_STYLE[sdk=macosx*] = Manual"
        echo "CODE_SIGN_IDENTITY[sdk=macosx*] = Apple Development"
        echo "PROVISIONING_PROFILE_SPECIFIER[sdk=macosx*] ="
    } >> "$out"
fi

echo "Wrote $out (team $team)"
