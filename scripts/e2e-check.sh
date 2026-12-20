#!/bin/bash
# End-to-end check of the built app, without touching anything of the user.
#
# It builds the debug bundle (dist/debug.noindex/LatchFoldDebug.app), which contains a test
# hook that the release build does not have, and drives the real service through it: real
# Argon2id, real Secure Enclave key for the configuration, real encrypted disk images.
#
# The debug bundle is a different app for macOS (see scripts/build-app.sh): own bundle ids, no
# URL scheme, no document type, own notification names. An installed LatchFold and its Finder
# extension are not involved and not changed: the script compares the state of the installed
# extension before and after, and ends with scripts/check-registrations.sh.
#
#   1. lock a test folder, check that only the encrypted package is left,
#   2. wrong password is counted, right password unlocks, the files are back and identical,
#   3. the running app receives latchfold:// URLs: hostile ones are rejected and change
#      nothing, "lock-now" for the unlocked folder locks it,
#   4. an eject from outside, as Finder > Eject does it, ends in a clean lock,
#   5. remove protection, the plain folder is back and identical,
#   6. nothing stays mounted, the temporary folder is removed.
#
# Everything lives in a fresh temporary folder: the test folder and the app's storage
# (LATCHFOLD_E2E_STORAGE). The real settings in ~/Library/Application Support/LatchFold are
# never read or written. Only the process started here is stopped.
#
# With --with-extension the Finder extension of the debug bundle is additionally registered
# and enabled for a moment, to see that Finder loads it. It is disabled and unregistered
# again before the script ends. It shows no menu, so nothing appears twice in Finder.
#
# With --snapshots every window is additionally drawn into PNG files under dist/snapshots/,
# in English and German, without showing anything on screen. For a visual review of the UI.
#
# With --with-window the app is additionally started the way a user starts it, once in English
# and once in German, with the test folder blocked by five wrong passwords. The settings window
# must appear locked. The test hook then enters the app password and walks through all five
# sections of the real window: every view must lie inside the window and the lists must show
# their rows. The folder list is measured at the default width and at 1200 pt: no cell may be
# cut off and the columns must fill the table. Finally the hook lifts the block the way the
# Unblock button does. Pictures go to dist/snapshots/window/<language>/. This shows one
# LatchFold window on screen for about twenty seconds per language, then the app is stopped.
#
# Usage: scripts/e2e-check.sh [--with-extension] [--with-window] [--snapshots]
set -euo pipefail

cd "$(dirname "$0")/.."

with_extension=0
with_snapshots=0
with_window=0
for argument in "$@"; do
    case "$argument" in
        --with-extension) with_extension=1 ;;
        --snapshots) with_snapshots=1 ;;
        --with-window) with_window=1 ;;
        *) echo "usage: scripts/e2e-check.sh [--with-extension] [--with-window] [--snapshots]" >&2; exit 2 ;;
    esac
done

readonly APP="$PWD/dist/debug.noindex/LatchFoldDebug.app"
readonly BINARY="$APP/Contents/MacOS/LatchFold"
readonly APPEX="$APP/Contents/PlugIns/LatchFoldFinder.appex"
readonly EXTENSION_ID="ch.bebamu.latchfold.debug.finder"
readonly INSTALLED_EXTENSION_ID="ch.bebamu.latchfold.finder"
readonly LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

scripts/build-app.sh --debug --no-gate > /dev/null

# The path is used as macOS hands it out (/var/folders/...): a path through a symbolic link,
# /var points to /private/var. LatchFold keeps the folder under its resolved path
# ($REAL_FOLDER) and must find it under both. Mount tables are searched for the unique folder
# name instead.
readonly TEMP_ROOT="${TMPDIR:-/tmp}"
readonly WORK="$(mktemp -d "${TEMP_ROOT%/}/latchfold-e2e.XXXXXX")"
readonly WORK_NAME="$(basename "$WORK")"
readonly FOLDER="$WORK/home/Tax 2026"
readonly PACKAGE="$FOLDER.latchfold"
mkdir -p "$WORK/home"
readonly REAL_FOLDER="$(cd "$WORK/home" && pwd -P)/Tax 2026"
[[ $REAL_FOLDER != "$FOLDER" ]] || echo "note: the temporary folder has no symbolic link in its path here"
readonly LOG="$WORK/presentations.log"
export LATCHFOLD_E2E_STORAGE="$WORK/support"
export LATCHFOLD_E2E_PASSWORD="e2e correct horse battery"
agent_pid=""
extension_registered=0

# Whether the user has the installed extension switched on (+), off (-) or not at all.
installed_extension() { pluginkit -m -v -i "$INSTALLED_EXTENSION_ID" 2> /dev/null || true; }
readonly INSTALLED_EXTENSION_BEFORE="$(installed_extension)"

# Whether the output of a command mentions this run. The output is taken into a variable
# first: in a pipe, grep -q stops at the first match, the writer can die of SIGPIPE, and with
# pipefail a negated check would then pass exactly when it should fail.
mentions_this_run() {
    local output
    output="$("$@")"
    grep -qF "$WORK_NAME" <<< "$output"
}

cleanup() {
    local status=$?
    if [[ -n $agent_pid ]] && kill -0 "$agent_pid" 2> /dev/null; then
        kill "$agent_pid" 2> /dev/null || true
    fi
    if [[ $extension_registered == 1 ]]; then
        pluginkit -e ignore -i "$EXTENSION_ID" 2> /dev/null || true
        pluginkit -r "$APPEX" 2> /dev/null || true
    fi
    # A failed run may leave the test image attached. Detach only what lives in our folder.
    if [[ -d $FOLDER ]] && mentions_this_run mount; then
        hdiutil detach "$FOLDER" > /dev/null 2>&1 || true
    fi
    # Starting the app made macOS register it. Nothing of this repository stays registered.
    "$LSREGISTER" -u "$APP" > /dev/null 2>&1 || true
    pluginkit -r "$APPEX" > /dev/null 2>&1 || true
    [[ $WORK == */latchfold-e2e.* ]] && rm -rf "$WORK"
    scripts/check-registrations.sh || status=1
    if [[ "$(installed_extension)" != "$INSTALLED_EXTENSION_BEFORE" ]]; then
        echo "FAIL: the installed Finder extension changed during the run:" >&2
        echo "  before: $INSTALLED_EXTENSION_BEFORE" >&2
        echo "  after:  $(installed_extension)" >&2
        status=1
    fi
    if [[ $status == 0 ]]; then
        echo "E2E OK"
    else
        echo "E2E FAILED" >&2
    fi
    exit "$status"
}
trap cleanup EXIT

step() { echo "--- $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
hook() { "$BINARY" --e2e "$@"; }
# Hidden entries at the top level belong to the volume (.fseventsd, the volume icon), not to
# the content, and are left out.
checksums() { (cd "$1" && find . -path './.*' -prune -o -type f -exec shasum -a 256 {} + | sort -k 2); }

# Waits up to 20 seconds until the given command succeeds.
wait_for() {
    for _ in $(seq 1 40); do
        "$@" > /dev/null 2>&1 && return 0
        sleep 0.5
    done
    return 1
}

mkdir -p "$FOLDER/sub"
echo "secret-content-of-a" > "$FOLDER/a.txt"
head -c 300000 /dev/urandom > "$FOLDER/sub/b.bin"
readonly BEFORE="$(checksums "$FOLDER")"

step "first run: set the app password"
hook setup

step "lock"
hook lock "$FOLDER"
[[ -d $PACKAGE ]] || fail "the package is missing"
[[ ! -e $FOLDER ]] || fail "the plain folder is still there"
[[ -f $PACKAGE/header.json ]] || fail "the package has no header"
! grep -rqa "secret-content-of-a" "$WORK/home" || fail "plain text found in the package"
! grep -rqa "Tax 2026" "$LATCHFOLD_E2E_STORAGE" || fail "the folder name is readable in the configuration"

step "wrong password is counted"
hook wrong-password "$FOLDER" | tee "$WORK/wrong.txt"
grep -q "wrongSecret(remainingAttempts: 4)" "$WORK/wrong.txt" || fail "unexpected answer to a wrong password"
[[ ! -e $FOLDER ]] || fail "a wrong password unlocked the folder"

step "unlock"
hook unlock "$FOLDER"
[[ "$(checksums "$FOLDER")" == "$BEFORE" ]] || fail "unlocked content differs from the original"

step "a URL starts the app in the background: hostile URLs are rejected"
: > "$LOG"
send() { open -g -a "$APP" "$1"; }
encoded() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1"; }
expect_logged() { wait_for grep -qF "$1" "$LOG" || { cat "$LOG"; fail "expected in the log: $1"; }; }

# The debug app declares no URL scheme, so every URL is handed to it by name ("open -a").
# It arrives the same way as a link opened anywhere else: as a URL event.
# The first URL launches the app, the way a click in the Finder menu does when LatchFold is not
# running. Started by a URL it must stay in the background and open no window.
[[ -z "$(pgrep -f "$BINARY" || true)" ]] || fail "a debug LatchFold is already running"
open -g -n --env "LATCHFOLD_E2E_STORAGE=$LATCHFOLD_E2E_STORAGE" --env "LATCHFOLD_E2E_LOG=$LOG" -a "$APP" \
    "latchfold://remove-protection?path=$(encoded "$FOLDER/../Tax 2026")"
wait_for pgrep -f "$BINARY" || fail "the app did not start"
agent_pid="$(pgrep -f "$BINARY" | head -1)"
expect_logged "rejected(LatchFoldAppKit.RequestRejection.pathNotStandardized)"
! grep -qE "^(settings|firstRun)" "$LOG" || fail "the app opened a window although a URL started it"
send "latchfold://change-password?path=$(encoded "home/Tax 2026")"
expect_logged "rejected(LatchFoldAppKit.RequestRejection.relativePath)"
send "latchfold://lock-now?path=$(encoded "$WORK/home")"
expect_logged "rejected(LatchFoldAppKit.RequestRejection.notRegistered)"
send "latchfold://lock?path=/"
expect_logged "rejected(LatchFoldAppKit.RequestRejection.forbiddenLocation)"
send "latchfold://destroy?path=$(encoded "$FOLDER")"
expect_logged "rejected(LatchFoldAppKit.RequestRejection.malformedURL)"
[[ "$(pgrep -f "$BINARY" | wc -l | tr -d ' ')" == 1 ]] || fail "a second app instance was started"
[[ "$(checksums "$FOLDER")" == "$BEFORE" ]] || fail "a rejected URL changed the folder"
[[ -d $PACKAGE ]] || fail "a rejected URL removed the package"

step "running app: lock-now URL locks the unlocked folder"
send "latchfold://lock-now?path=$(encoded "$FOLDER")"
expect_logged "lockNow(folderID:"
wait_for test ! -e "$FOLDER" || fail "the folder was not locked"

if [[ $with_extension == 1 ]]; then
    step "Finder loads the extension"
    pluginkit -a "$APPEX"
    extension_registered=1
    pluginkit -e use -i "$EXTENSION_ID"
    wait_for pgrep -f "$APPEX/Contents/MacOS/LatchFoldFinder" || fail "Finder did not start the extension"
    pluginkit -m -i "$EXTENSION_ID"
    pluginkit -e ignore -i "$EXTENSION_ID"
    pluginkit -r "$APPEX"
    extension_registered=0
fi

stop_agent() {
    kill "$agent_pid"
    wait_for bash -c "! kill -0 $agent_pid" || fail "the app did not stop"
    agent_pid=""
}
stop_agent

step "running app: an eject from outside (Finder > Eject) ends in a clean lock"
hook unlock "$FOLDER" > /dev/null
[[ "$(stat -f %Sf "$PACKAGE")" == *hidden* ]] || fail "the package of an unlocked folder is not hidden"
open -g -n --env "LATCHFOLD_E2E_STORAGE=$LATCHFOLD_E2E_STORAGE" --env "LATCHFOLD_E2E_LOG=$LOG" -a "$APP" \
    "latchfold://lock?path=/"
wait_for pgrep -f "$BINARY" || fail "the app did not start"
agent_pid="$(pgrep -f "$BINARY" | head -1)"
diskutil eject "$FOLDER" > /dev/null
wait_for test ! -e "$FOLDER" || fail "the empty folder was left behind after the eject"
wait_for bash -c '[[ "$(stat -f %Sf "$1")" != *hidden* ]]' _ "$PACKAGE" || fail "the package stayed hidden after the eject"
! mentions_this_run hdiutil info || fail "the image is still attached after the eject"
stop_agent

step "state after the app has quit"
hook list | tee "$WORK/list.txt"
grep -qF "$REAL_FOLDER locked" "$WORK/list.txt" || fail "the folder is not listed as locked under its resolved path"

if [[ $with_window == 1 ]]; then
    cat > "$WORK/windows.swift" <<'SWIFT'
import CoreGraphics
import Foundation
// Nennt die normalen Fenster eines Prozesses, die auf dem Bildschirm sind.
let pid = Int(CommandLine.arguments[1]) ?? 0
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where window[kCGWindowOwnerPID as String] as? Int == pid
    && window[kCGWindowLayer as String] as? Int == 0 {
    print(window[kCGWindowNumber as String] as? Int ?? 0)
}
SWIFT
    swiftc -O -o "$WORK/windows" "$WORK/windows.swift"
    rm -rf dist/snapshots/window
    mkdir -p dist/snapshots/window

    # Once per language: German texts are longer and wrap or get cut off where English fits.
    for language in en de; do
        step "started like a user ($language): gate, every section, wide window, unblock"
        # Five wrong passwords block the folder: the list then shows "Blocked until ..." and
        # the Unblock button, the widest row there is.
        for _ in 1 2 3 4 5; do hook wrong-password "$FOLDER" > "$WORK/blocked.txt"; done
        grep -q "^blocked(until:" "$WORK/blocked.txt" || fail "five wrong passwords did not block the folder"
        : > "$LOG"
        window_shots="$WORK/window-$language"
        mkdir -p "$window_shots"
        open -g -n --env "LATCHFOLD_E2E_STORAGE=$LATCHFOLD_E2E_STORAGE" --env "LATCHFOLD_E2E_LOG=$LOG" \
            --env "LATCHFOLD_E2E_PASSWORD=$LATCHFOLD_E2E_PASSWORD" \
            --env "LATCHFOLD_E2E_WINDOW_SNAPSHOTS=$window_shots" -a "$APP" --args -AppleLanguages "($language)"
        wait_for pgrep -f "$BINARY" || fail "the app did not start"
        agent_pid="$(pgrep -f "$BINARY" | head -1)"
        expect_logged "settings"
        # The window is checked from the inside: the gate comes first, then the hook enters the
        # app password and measures every section of the real window.
        expect_logged "window ok gate"
        window_ids="$("$WORK/windows" "$agent_pid")"
        echo "windows on screen: $(echo "$window_ids" | grep -c .)"
        [[ "$(echo "$window_ids" | grep -c .)" == 1 ]] || fail "expected exactly one window"
        expect_logged "window ok folders"
        # A picture of the screen itself, if this terminal may record the screen.
        screencapture -x -o -l "$window_ids" "$window_shots/screen-folders.png" 2> /dev/null \
            || echo "note: screen capture is not permitted here, only the app's own pictures exist"
        expect_logged "window check finished"
        grep -E "^(window|table)" "$LOG"
        ! grep -q "^window broken" "$LOG" || fail "the settings window is laid out wrongly"
        # The gate, five sections, the wide folder list, the lifted block and the list after it.
        [[ "$(grep -c "^window ok" "$LOG")" == 9 ]] || fail "expected nine passed window checks"
        grep -q "^window ok folders-wide .* width=1200" "$LOG" || fail "the window was not measured at 1200 pt"
        grep -q "^window ok unblock" "$LOG" || fail "the block was not lifted from the settings"
        grep -q "window check finished gate=unlocked folders=1" "$LOG" || fail "the folder list is not loaded"
        cp -R "$window_shots" "dist/snapshots/window/$language"
        stop_agent
        # Unblocking lifts the block and nothing else: the folder is still locked.
        hook list | grep -qF "$REAL_FOLDER locked" || fail "the folder is not locked after unblocking"
        [[ ! -e $FOLDER ]] || fail "unblocking opened the folder"
    done
fi

step "remove protection"
# Locked through the path with the symbolic link, removed through the resolved one.
hook remove-protection "$REAL_FOLDER"
[[ "$(checksums "$FOLDER")" == "$BEFORE" ]] || fail "restored content differs from the original"
[[ ! -e $PACKAGE ]] || fail "the package is still there"

if [[ $with_snapshots == 1 ]]; then
    step "snapshots of every window"
    for language in en de; do
        rm -rf "dist/snapshots/$language"
        snapshot_work="$WORK/snapshots-$language"
        mkdir -p "$snapshot_work" "dist/snapshots"
        LATCHFOLD_E2E_STORAGE="$snapshot_work/support" hook snapshots "$snapshot_work" -AppleLanguages "($language)"
        cp -R "$snapshot_work/snapshots" "dist/snapshots/$language"
    done
    echo "see dist/snapshots/"
fi

step "nothing stays mounted"
! mentions_this_run hdiutil info || fail "an image of this run is still attached"
! mentions_this_run mount || fail "a volume of this run is still mounted"
