#!/bin/bash
# Checks a LatchFold disk image from the outside, the way a user's Mac will see it.
#
#   1. The image is a compressed, read-only one (UDZO) and mounts read-only.
#   2. It holds LatchFold.app, the link to /Applications and the window layout: the
#      .DS_Store must carry the icon view settings (icvp) and the icon positions (Iloc),
#      and the background picture must be there.
#   3. The app's code signature is intact, with the hardened runtime, and the app carries
#      exactly the public update key of the repository (scripts/sparkle-public-key.sh).
#   4. The program starts from inside the image and loads Sparkle ("LatchFold --version").
#      That starts no app, opens no window and reads no configuration.
#
# The image is attached at a mount point of its own, hidden from Finder, and detached again.
# Nothing else is detached, ever.
#
# Prints the facts the appcast needs as the last lines: version=, build=, minimum=.
#
# Usage: scripts/verify-dmg.sh <LatchFold-version.dmg>
set -euo pipefail

[[ $# == 1 && -f $1 ]] || { echo "usage: scripts/verify-dmg.sh <LatchFold-version.dmg>" >&2; exit 2; }
readonly DMG="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"

cd "$(dirname "$0")/.."

readonly KEY="$(scripts/sparkle-public-key.sh)"
# The path as the kernel spells it (/private/var/...), which is how mount lists it.
readonly MOUNT="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/latchfold-dmg.XXXXXX")" && pwd -P)"
attached=0

cleanup() {
    if [[ $attached == 1 ]]; then
        hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet || true
    fi
    rmdir "$MOUNT" 2> /dev/null || true
}
trap cleanup EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$MOUNT/LatchFold.app/Contents/Info.plist"; }

# Output is taken into a variable before it is searched. In a pipe, grep -q stops reading at
# the first match, the writer dies of SIGPIPE, and with pipefail a match reads as a failure.
image_info="$(hdiutil imageinfo "$DMG" 2> /dev/null)"
grep -q "^Format: UDZO" <<< "$image_info" || fail "the image is not a compressed read-only image (UDZO)"

# Attached without -readonly: that the volume is read-only has to come from the image itself.
hdiutil attach "$DMG" -nobrowse -noautoopen -mountpoint "$MOUNT" -quiet
attached=1
mounted="$(mount)"
grep -F " on $MOUNT " <<< "$mounted" | grep -q "read-only" || fail "the image is not mounted read-only"
! touch "$MOUNT/probe" 2> /dev/null || fail "the mounted image is writable"

[[ -d $MOUNT/LatchFold.app ]] || fail "LatchFold.app is missing"
[[ "$(readlink "$MOUNT/Applications")" == /Applications ]] || fail "the link to /Applications is missing"
[[ -s $MOUNT/.background.png ]] || fail "the background picture is missing"
for record in icvp Iloc; do
    grep -qa "$record" "$MOUNT/.DS_Store" || fail "the window layout is missing ($record not in .DS_Store)"
done

codesign --verify --deep --strict "$MOUNT/LatchFold.app" || fail "the code signature of the app is broken"
signature="$(codesign -d --verbose=2 "$MOUNT/LatchFold.app" 2>&1)"
grep -q "flags=.*runtime" <<< "$signature" || fail "the app is not signed with the hardened runtime"
scripts/library-search-paths.sh --check "$MOUNT/LatchFold.app/Contents/MacOS/LatchFold" \
    "$MOUNT/LatchFold.app/Contents/PlugIns/LatchFoldFinder.appex/Contents/MacOS/LatchFoldFinder" \
    || fail "a program in the image searches for libraries outside the system and the bundle"
[[ "$(plist CFBundleIdentifier)" == ch.bebamu.latchfold ]] || fail "unexpected bundle identifier"
[[ "$(plist SUPublicEDKey)" == "$KEY" ]] || fail "the app does not carry the public update key of the repository"
[[ "$(plist SUFeedURL)" == https://* ]] || fail "the update feed is not an https address"
! grep -qa "LATCHFOLD_E2E" "$MOUNT/LatchFold.app/Contents/MacOS/LatchFold" || fail "the app contains the end-to-end test hook"

readonly VERSION="$(plist CFBundleShortVersionString)"
[[ "$(basename "$DMG")" == "LatchFold-$VERSION.dmg" ]] || fail "the file name does not match version $VERSION"
started="$("$MOUNT/LatchFold.app/Contents/MacOS/LatchFold" --version)" || fail "the program does not start from the image"
[[ $started == "LatchFold $VERSION "*", Sparkle "* ]] || fail "unexpected answer of the program: $started"

echo "OK: $(basename "$DMG") mounts read-only, has its layout, a valid signature and the update key."
echo "    $started"
echo "version=$VERSION"
echo "build=$(plist CFBundleVersion)"
echo "minimum=$(plist LSMinimumSystemVersion)"
