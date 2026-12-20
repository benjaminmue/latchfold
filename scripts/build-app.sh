#!/bin/bash
# Builds dist/LatchFold.app with the Finder Sync extension inside.
#
# Order:
#   1. scripts/check-coverage.sh: all tests plus the coverage gate. A failure stops the build.
#   2. swift build in release configuration.
#   3. Assemble LatchFold.app and Contents/PlugIns/LatchFoldFinder.appex, with Info.plists,
#      texts in English and German, and icons rendered from the SVG files in Resources/.
#   4. Ad-hoc code signature from the inside out: first the extension (sandboxed), then the app.
#
# Usage: scripts/build-app.sh [--debug [--no-gate]]
#
#   --debug    Debug configuration, written to dist/debug/LatchFold.app. Contains the test hook
#              used by scripts/e2e-check.sh. Never install or hand out this bundle.
#   --no-gate  Skip step 1. Accepted only together with --debug.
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
    readonly APP="dist/LatchFold.app"
else
    readonly APP="dist/debug/LatchFold.app"
fi
readonly APPEX="$APP/Contents/PlugIns/LatchFoldFinder.appex"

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

# macOS registers every app bundle it comes across. The copy in dist/ must not become the
# handler for latchfold:// links or .latchfold packages; that is the installed app's job.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -u "$PWD/$APP" > /dev/null 2>&1 || true
pluginkit -r "$PWD/$APPEX" > /dev/null 2>&1 || true

echo
echo "Built $APP (version $VERSION, build $BUILD_NUMBER, $configuration)"
if [[ $configuration == release ]]; then
    echo "Install for the current user: scripts/install-local.sh"
fi
