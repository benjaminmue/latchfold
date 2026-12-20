#!/bin/bash
# Packs dist/release.noindex/LatchFold.app into dist/LatchFold-<version>.dmg: the app, a link
# to /Applications and a window with a background picture that shows what to do.
#
#   1. The app must be a distribution build (scripts/build-app.sh --distribution). This
#      script does not build: it refuses a bundle without the public update key.
#   2. The background is drawn from Resources/AppIcon.svg (scripts/make-dmg-background.swift).
#   3. dmgbuild writes the image and its window layout (scripts/dmg-settings.py). It writes
#      the .DS_Store directly. The usual way through AppleScript and Finder stores nothing,
#      and a CI runner has no Finder. dmgbuild runs through pipx at one fixed version.
#   4. The image gets an ad-hoc signature and is checked from the outside
#      (scripts/verify-dmg.sh): mounts read-only, layout present, app intact and startable.
#
# Usage: scripts/make-dmg.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# Fixed version, kept current by hand (PyPI is not covered by Dependabot here).
readonly DMGBUILD_VERSION="2.0.0"
readonly APP="dist/release.noindex/LatchFold.app"
readonly WORK="dist/dmg"

[[ -d $APP ]] || { echo "error: $APP is missing. Run scripts/build-app.sh --distribution first." >&2; exit 1; }
readonly KEY="$(scripts/sparkle-public-key.sh)"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist" 2> /dev/null)" != "$KEY" ]]; then
    echo "error: $APP is not a distribution build. Run scripts/build-app.sh --distribution first." >&2
    exit 1
fi
command -v pipx > /dev/null || { echo "error: pipx is required (brew install pipx)" >&2; exit 2; }

readonly VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
readonly DMG="dist/LatchFold-$VERSION.dmg"

rm -rf "$WORK" "$DMG"
mkdir -p "$WORK"

echo "==> Drawing the background"
swift scripts/make-dmg-background.swift Resources/AppIcon.svg "$WORK/background.png"

echo "==> Building $DMG (dmgbuild $DMGBUILD_VERSION)"
pipx run --spec "dmgbuild==$DMGBUILD_VERSION" dmgbuild \
    -s scripts/dmg-settings.py -D "app=$PWD/$APP" -D "background=$PWD/$WORK/background.png" \
    "LatchFold $VERSION" "$DMG"
rm -rf "$WORK"

codesign --force --sign - --timestamp=none "$DMG"

echo "==> Checking the image"
scripts/verify-dmg.sh "$DMG"

# Building the image made macOS look at the app inside. Nothing of this repository stays registered.
scripts/check-registrations.sh
echo
echo "Built $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
