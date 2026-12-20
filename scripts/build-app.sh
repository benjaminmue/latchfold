#!/bin/bash
# Builds dist/release.noindex/LatchFold.app with the Finder Sync extension inside.
#
# Order:
#   1. scripts/check-coverage.sh: all tests plus the coverage gate. A failure stops the build.
#   2. swift build in release configuration.
#   3. Assemble LatchFold.app and Contents/PlugIns/LatchFoldFinder.appex, with Info.plists,
#      texts in English and German, and icons rendered from the SVG files in Resources/.
#   4. Ad-hoc code signature from the inside out: first the extension (sandboxed), then the app.
#   5. Unregister the bundle from macOS and check that nothing of this repository is registered
#      (scripts/check-registrations.sh).
#
# Usage: scripts/build-app.sh [--debug [--no-gate]]
#
#   --debug    Debug configuration, written to dist/debug.noindex/LatchFoldDebug.app. Contains the
#              test hook used by scripts/e2e-check.sh. Never install or hand out this bundle.
#   --no-gate  Skip step 1. Accepted only together with --debug.
#
# Where the bundles go, and why:
#   - Both folders end in .noindex. Spotlight skips such folders, and with it Launch Services
#     no longer learns about the bundles on its own. The release bundle has the same identity
#     as the installed app: registered, it would compete for .latchfold packages and
#     latchfold:// links, and its Finder extension would run next to the installed one.
#   - The debug bundle is a different app for macOS: its own bundle ids
#     (ch.bebamu.latchfold.debug, ch.bebamu.latchfold.debug.finder), no URL scheme, no
#     .latchfold document type, its own notification names (derived from the bundle id), and
#     it refuses to start without LATCHFOLD_E2E_STORAGE. Even registered it can never stand in
#     for the installed app.
set -euo pipefail

cd "$(dirname "$0")/.."

configuration=release
run_gate=1
for argument in "$@"; do
    case "$argument" in
        --debug) configuration=debug ;;
        --no-gate) run_gate=0 ;;
        *) echo "usage: scripts/build-app.sh [--debug [--no-gate]]" >&2; exit 2 ;;
    esac
done
if [[ $configuration == release && $run_gate == 0 ]]; then
    echo "error: --no-gate is only accepted together with --debug" >&2
    exit 2
fi

readonly VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
readonly BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if [[ $configuration == release ]]; then
    readonly APP="dist/release.noindex/LatchFold.app"
else
    readonly APP="dist/debug.noindex/LatchFoldDebug.app"
fi
readonly APPEX="$APP/Contents/PlugIns/LatchFoldFinder.appex"
readonly DEBUG_APP_ID="ch.bebamu.latchfold.debug"
readonly LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Takes a bundle out of Launch Services and its extension out of PlugInKit.
unregister() {
    "$LSREGISTER" -u "$PWD/$1" > /dev/null 2>&1 || true
    pluginkit -r "$PWD/$1/Contents/PlugIns/LatchFoldFinder.appex" > /dev/null 2>&1 || true
}

# Bundles of earlier versions of this script lay in folders that Spotlight indexes.
for legacy in dist/LatchFold.app dist/debug/LatchFold.app; do
    if [[ -e $legacy ]]; then
        unregister "$legacy"
        rm -rf "$legacy"
    fi
done
rmdir dist/debug 2> /dev/null || true

if [[ $run_gate == 1 ]]; then
    echo "==> Tests and coverage gate"
    scripts/check-coverage.sh
fi

echo "==> Building ($configuration)"
swift build -c "$configuration" --product LatchFold
swift build -c "$configuration" --product LatchFoldFinder
readonly BIN="$(swift build -c "$configuration" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"

cp "$BIN/LatchFold" "$APP/Contents/MacOS/LatchFold"
cp "$BIN/LatchFoldFinder" "$APPEX/Contents/MacOS/LatchFoldFinder"

# Info.plists with the build number filled in.
sed "s/BUILD_NUMBER/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"
sed "s/BUILD_NUMBER/$BUILD_NUMBER/" Resources/Extension/Info.plist > "$APPEX/Contents/Info.plist"
if [[ $configuration == debug ]]; then
    # A different app for macOS: own ids, and nothing that lets it handle links or packages.
    plist() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
    plist "Set :CFBundleIdentifier $DEBUG_APP_ID" "$APP/Contents/Info.plist"
    plist "Set :CFBundleName LatchFoldDebug" "$APP/Contents/Info.plist"
    plist "Set :CFBundleDisplayName LatchFold Debug" "$APP/Contents/Info.plist"
    for key in CFBundleURLTypes UTExportedTypeDeclarations CFBundleDocumentTypes; do
        plist "Delete :$key" "$APP/Contents/Info.plist"
    done
    plist "Set :CFBundleIdentifier $DEBUG_APP_ID.finder" "$APPEX/Contents/Info.plist"
    plist "Set :CFBundleDisplayName LatchFold Debug" "$APPEX/Contents/Info.plist"
fi
plutil -lint "$APP/Contents/Info.plist" "$APPEX/Contents/Info.plist" > /dev/null

# Texts.
for language in en de; do
    cp -R "Resources/$language.lproj" "$APP/Contents/Resources/"
    cp -R "Resources/Extension/$language.lproj" "$APPEX/Contents/Resources/"
done

# Resource bundles of dependencies, if the build produced any.
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;

# Icons: the app itself and the locked folder (document icon of .latchfold packages).
swift scripts/make-icon.swift Resources/AppIcon.svg Resources/AppIcon-small.svg "$APP/Contents/Resources/AppIcon.icns"
swift scripts/make-icon.swift Resources/VaultIcon.svg Resources/VaultIcon-small.svg "$APP/Contents/Resources/VaultIcon.icns"

echo "==> Signing (ad-hoc, hardened runtime)"
codesign --force --sign - --timestamp=none --options runtime \
    --entitlements Resources/Extension/LatchFoldFinder.entitlements "$APPEX"
codesign --force --sign - --timestamp=none --options runtime "$APP"
codesign --verify --deep --strict "$APP"

# The test hook must never reach a release bundle.
if [[ $configuration == release ]] && grep -q "LATCHFOLD_E2E" "$APP/Contents/MacOS/LatchFold"; then
    echo "error: the release binary contains the end-to-end test hook" >&2
    exit 1
fi

# The debug bundle must never be able to stand in for the installed app.
if [[ $configuration == debug ]] && grep -qE "latchfold</string>|ch\.bebamu\.latchfold</string>|ch\.bebamu\.latchfold\.finder</string>|ch\.bebamu\.latchfold\.vault" \
    "$APP/Contents/Info.plist" "$APPEX/Contents/Info.plist"; then
    echo "error: the debug bundle carries the identity, the URL scheme or the document type of the release" >&2
    exit 1
fi

# Signing and verifying can make macOS notice the bundle. Nothing in this repository stays registered.
unregister "$APP"
scripts/check-registrations.sh

echo
echo "Built $APP (version $VERSION, build $BUILD_NUMBER, $configuration)"
if [[ $configuration == release ]]; then
    echo "Install for the current user: scripts/install-local.sh"
fi
