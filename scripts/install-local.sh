#!/bin/bash
# Installs dist/release.noindex/LatchFold.app for the current user, without administrator rights.
#
#   - copies the app to ~/Applications/LatchFold.app (not /Applications),
#   - registers it with Launch Services, so that .latchfold packages and latchfold:// links
#     open with it,
#   - registers the Finder extension with macOS. Enabling it stays your decision.
#
# Build first: scripts/build-app.sh
# Remove again: scripts/uninstall-local.sh
#
# Usage: scripts/install-local.sh
set -euo pipefail

cd "$(dirname "$0")/.."

readonly SOURCE="dist/release.noindex/LatchFold.app"
readonly TARGET="$HOME/Applications/LatchFold.app"
readonly APPEX="$TARGET/Contents/PlugIns/LatchFoldFinder.appex"
readonly LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

[[ -d $SOURCE ]] || { echo "error: $SOURCE is missing, run scripts/build-app.sh first" >&2; exit 1; }

# A running copy is asked to quit first. It locks all unlocked folders on the way out.
if pgrep -f "$TARGET/Contents/MacOS/LatchFold" > /dev/null; then
    echo "Quitting the running LatchFold..."
    osascript -e 'tell application id "ch.bebamu.latchfold" to quit' || true
    for _ in $(seq 1 20); do
        pgrep -f "$TARGET/Contents/MacOS/LatchFold" > /dev/null || break
        sleep 0.5
    done
fi

mkdir -p "$HOME/Applications"
rm -rf "$TARGET"
cp -R "$SOURCE" "$TARGET"

# Only the installed copy handles latchfold:// links and .latchfold packages, not the builds.
for build in "$PWD/dist/release.noindex/LatchFold.app" "$PWD/dist/debug.noindex/LatchFoldDebug.app"; do
    "$LSREGISTER" -u "$build" > /dev/null 2>&1 || true
    pluginkit -r "$build/Contents/PlugIns/LatchFoldFinder.appex" > /dev/null 2>&1 || true
done
"$LSREGISTER" -f "$TARGET"
pluginkit -a "$APPEX"

cat <<TEXT

Installed: $TARGET

Next steps:
  1. Open LatchFold from ~/Applications. On the first start it asks for an app password.
  2. Enable the Finder extension: System Settings > General > Login Items & Extensions >
     Extensions > Finder (or File Providers) > LatchFold.
     From the terminal:  pluginkit -e use -i ch.bebamu.latchfold.finder
  3. Right-click a folder in Finder and choose "Lock with LatchFold...".

Uninstall: scripts/uninstall-local.sh
TEXT
