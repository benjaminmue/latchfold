#!/bin/bash
# Removes the LatchFold installed by scripts/install-local.sh.
#
#   - quits the running app (it locks all unlocked folders first),
#   - removes the login item, disables and unregisters the Finder extension,
#   - unregisters the app from Launch Services and deletes ~/Applications/LatchFold.app.
#
# Never touched: your locked folders (.latchfold packages) and the settings in
# ~/Library/Application Support/LatchFold. Without the app the packages stay locked. Install
# LatchFold again to open them, or remove their protection before you uninstall.
#
# Usage: scripts/uninstall-local.sh
set -euo pipefail

cd "$(dirname "$0")/.."

readonly TARGET="$HOME/Applications/LatchFold.app"
readonly BINARY="$TARGET/Contents/MacOS/LatchFold"
readonly APPEX="$TARGET/Contents/PlugIns/LatchFoldFinder.appex"
readonly EXTENSION_ID="ch.bebamu.latchfold.finder"
readonly LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if pgrep -f "$BINARY" > /dev/null; then
    echo "Quitting the running LatchFold..."
    osascript -e 'tell application id "ch.bebamu.latchfold" to quit' || true
    for _ in $(seq 1 20); do
        pgrep -f "$BINARY" > /dev/null || break
        sleep 0.5
    done
    if pgrep -f "$BINARY" > /dev/null; then
        echo "error: LatchFold is still running. Close its windows, then run this script again." >&2
        exit 1
    fi
fi

pluginkit -e ignore -i "$EXTENSION_ID" 2> /dev/null || true
if [[ -d $TARGET ]]; then
    "$BINARY" --unregister-login-item || true
    pluginkit -r "$APPEX" 2> /dev/null || true
    "$LSREGISTER" -u "$TARGET" || true
    rm -rf "$TARGET"
    echo "Removed $TARGET"
else
    echo "$TARGET is not installed."
fi

# Builds in dist/ that macOS registered on its own.
for build in "$PWD/dist/release.noindex/LatchFold.app" "$PWD/dist/debug.noindex/LatchFoldDebug.app"; do
    "$LSREGISTER" -u "$build" > /dev/null 2>&1 || true
    pluginkit -r "$build/Contents/PlugIns/LatchFoldFinder.appex" > /dev/null 2>&1 || true
done

echo "Locked folders and ~/Library/Application Support/LatchFold were left untouched."
