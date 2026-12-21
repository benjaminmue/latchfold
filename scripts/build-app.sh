#!/bin/bash
# Builds dist/release.noindex/LatchFold.app with the Finder Sync extension inside.
#
# Order:
#   1. scripts/check-coverage.sh: all tests plus the coverage gate. A failure stops the build.
#   2. swift build in release configuration.
#   3. Assemble LatchFold.app and Contents/PlugIns/LatchFoldFinder.appex, with Info.plists,
#      texts in English and German, icons rendered from the SVG files in Resources/, and
#      Sparkle.framework under Contents/Frameworks (without it the app does not start).
#   4. Ad-hoc code signature with the hardened runtime, from the inside out: Sparkle's XPC
#      services, its Updater.app and Autoupdate, the framework, the extension (sandboxed),
#      then the app.
#   5. Unregister the bundle from macOS and check that nothing of this repository is registered
#      (scripts/check-registrations.sh).
#
# Usage: scripts/build-app.sh [--distribution | --debug [--no-gate]]
#
#   --distribution  The build that is handed out (scripts/make-dmg.sh, the release workflow).
#                   Fails unless Resources/SparklePublicKey.txt holds the public update key,
#                   so no release can ship without one.
#   --debug         Debug configuration, written to dist/debug.noindex/LatchFoldDebug.app.
#                   Contains the test hook used by scripts/e2e-check.sh. Never install or hand
#                   out this bundle.
#   --no-gate       Skip step 1. Accepted only together with --debug.
#
# Updates:
#   - Sparkle verifies every update against the public EdDSA key in the Info.plist. The key
#     comes from Resources/SparklePublicKey.txt through scripts/sparkle-public-key.sh.
#   - Without --distribution, a release build with the placeholder still builds, for local
#     use: the feed URL and the key are then left out, and the app shows that it does not
#     update itself. The debug bundle never has a feed.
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
distribution=0
for argument in "$@"; do
    case "$argument" in
        --debug) configuration=debug ;;
        --no-gate) run_gate=0 ;;
        --distribution) distribution=1 ;;
        *) echo "usage: scripts/build-app.sh [--distribution | --debug [--no-gate]]" >&2; exit 2 ;;
    esac
done
if [[ $configuration == release && $run_gate == 0 ]]; then
    echo "error: --no-gate is only accepted together with --debug" >&2
    exit 2
fi
if [[ $configuration == debug && $distribution == 1 ]]; then
    echo "error: --distribution and --debug exclude each other" >&2
    exit 2
fi

# The public update key. Checked before anything is built: a distribution build without a
# key stops here, with the reason from scripts/sparkle-public-key.sh.
update_key=""
if [[ $configuration == release ]]; then
    if [[ $distribution == 1 ]]; then
        update_key="$(scripts/sparkle-public-key.sh)"
    else
        update_key="$(scripts/sparkle-public-key.sh 2> /dev/null || true)"
    fi
fi

readonly VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
# Sparkle offers an update only for a higher build number. A shallow clone would count one
# commit, so a build for distribution needs the whole history.
if [[ $distribution == 1 && "$(git rev-parse --is-shallow-repository)" != false ]]; then
    echo "error: a build for distribution needs the whole Git history for its build number (git fetch --unshallow)." >&2
    exit 1
fi
readonly BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if [[ $configuration == release ]]; then
    readonly APP="dist/release.noindex/LatchFold.app"
else
    readonly APP="dist/debug.noindex/LatchFoldDebug.app"
fi
readonly APPEX="$APP/Contents/PlugIns/LatchFoldFinder.appex"
readonly SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
readonly SPARKLE_SOURCE=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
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

# The linker also writes search paths that mean nothing on another Mac: the folder of the
# program itself and the Swift folder of the Xcode it was built with, under /Applications.
# The app loads Sparkle by search path and, being ad-hoc signed, without library validation.
# A Sparkle.framework planted in one of those places would be loaded in its stead. Only the
# system's Swift folder and the bundle's own Frameworks folder stay.
scripts/library-search-paths.sh --prune "$APP/Contents/MacOS/LatchFold" "$APPEX/Contents/MacOS/LatchFoldFinder"

# Info.plists with the build number filled in.
sed "s/BUILD_NUMBER/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"
sed "s/BUILD_NUMBER/$BUILD_NUMBER/" Resources/Extension/Info.plist > "$APPEX/Contents/Info.plist"
plist() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
if [[ -n $update_key ]]; then
    plist "Set :SUPublicEDKey $update_key" "$APP/Contents/Info.plist"
else
    # No key, no updates: without both entries the app never starts the updater.
    plist "Delete :SUFeedURL" "$APP/Contents/Info.plist"
    plist "Delete :SUPublicEDKey" "$APP/Contents/Info.plist"
fi
if [[ $configuration == debug ]]; then
    # A different app for macOS: own ids, and nothing that lets it handle links or packages.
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

# Sparkle. The loader looks for it under @rpath/Sparkle.framework, and the app's rpath points
# to Contents/Frameworks (see Package.swift). ditto keeps the symbolic links of the framework.
[[ -d $SPARKLE_SOURCE ]] || { echo "error: $SPARKLE_SOURCE is missing" >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_SOURCE" "$SPARKLE"

echo "==> Signing (ad-hoc, hardened runtime)"
# codesign reports every replaced signature on stderr. Shown only if signing fails.
sign() {
    local output
    output="$(codesign --force --sign - --timestamp=none --options runtime "$@" 2>&1)" \
        || { echo "$output" >&2; return 1; }
}
# From the inside out: signing a bundle seals what is inside it, so anything signed later
# would break the seal of its container. Sparkle's XPC services keep their entitlements.
for service in "$SPARKLE"/Versions/B/XPCServices/*.xpc; do
    sign --preserve-metadata=entitlements "$service"
done
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE"
sign --entitlements Resources/Extension/LatchFoldFinder.entitlements "$APPEX"
# The app needs one entitlement to load Sparkle at all. The hardened runtime only lets a
# process load libraries signed by Apple or by its own team, and an ad-hoc signature has no
# team: without the exception dyld refuses the framework ("different Team IDs") and the app
# does not start. Everything else of the hardened runtime stays in force.
sign --entitlements Resources/LatchFold.entitlements "$APP"
codesign --verify --deep --strict "$APP"

# A distribution build must carry exactly the key from the repository.
if [[ $distribution == 1 ]] \
    && [[ "$(plist 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")" != "$update_key" ]]; then
    echo "error: the bundle does not carry the public update key" >&2
    exit 1
fi
if grep -q "SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"; then
    echo "error: the bundle still carries the placeholder of the update key" >&2
    exit 1
fi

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
if [[ $configuration == release && -z $update_key ]]; then
    echo "Note: built without the public update key. This bundle does not update itself and"
    echo "      must not be handed out. See scripts/sparkle-generate-key.sh."
fi
if [[ $configuration == release ]]; then
    echo "Install for the current user: scripts/install-local.sh"
fi
