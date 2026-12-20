#!/bin/bash
# Owner test of the app and the Finder extension. To be run by a person, step by step.
#
# The automated checks cover the logic and the full lock/unlock cycle (scripts/build-app.sh,
# scripts/e2e-check.sh). What only a person can confirm is what happens on screen: the Finder
# menu, the windows, the Touch ID sheet, the badge, the macOS permission prompts.
#
# The script installs LatchFold for the current user, creates the test folder ~/LatchFoldTest
# and then walks through the steps. It waits for Return after each one. It never touches any
# other folder. Use a test password, not a real one.
#
# Clean up afterwards: remove the protection from the test folder (last step), then
#   scripts/uninstall-local.sh
#   rm -r ~/LatchFoldTest
# The app password and settings stay in ~/Library/Application Support/LatchFold. Delete that
# folder as well if you want the first-run setup again.
#
# Usage: scripts/owner-test-app.sh
set -euo pipefail

cd "$(dirname "$0")/.."

readonly TEST_ROOT="$HOME/LatchFoldTest"
readonly TEST_FOLDER="$TEST_ROOT/Tax 2026"

step() {
    echo
    echo "=== $1"
    shift
    printf '    %s\n' "$@"
    read -r -p "    Press Return when done (Ctrl-C to stop) "
}

[[ -d dist/release.noindex/LatchFold.app ]] || { echo "error: run scripts/build-app.sh first" >&2; exit 1; }
scripts/install-local.sh

# Den Testordner nur anlegen, wenn es weder ihn noch sein gesperrtes Paket gibt.
# Sonst stünde ein leerer Ordner gleichen Namens dem Entsperren im Weg.
if [[ -e "$TEST_FOLDER.latchfold" ]]; then
    echo
    echo "Test folder is locked: $TEST_FOLDER.latchfold (kept as it is)"
else
    mkdir -p "$TEST_FOLDER/sub"
    [[ -f "$TEST_FOLDER/a.txt" ]] || echo "LatchFold owner test" > "$TEST_FOLDER/a.txt"
    [[ -f "$TEST_FOLDER/sub/b.txt" ]] || echo "second file" > "$TEST_FOLDER/sub/b.txt"
    echo
    echo "Test folder: $TEST_FOLDER"
fi

step "1. First run" \
    "Open LatchFold from ~/Applications (Finder > Go > Home > Applications)." \
    "Expected: the window 'Set up LatchFold'. A Dock icon appears while the window is open." \
    "Set an app password of at least 12 characters. A shorter one or a mismatch must not continue."

step "2. Enable the Finder extension" \
    "In the setup window click 'Open System Settings...' and switch on LatchFold under" \
    "General > Login Items & Extensions > Extensions > Finder (or File Providers)." \
    "Expected: within a second the setup window shows 'The Finder extension is enabled.'" \
    "Expected: the line about starting at login has a green check mark." \
    "Click Done. Expected: the window closes and the Dock icon disappears."

open "$TEST_ROOT"
step "3. Finder menu on a plain folder" \
    "A Finder window with ~/LatchFoldTest is open. Right-click the folder 'Tax 2026'." \
    "Expected: exactly one LatchFold entry, 'Lock with LatchFold...'." \
    "Choose it."

step "4. Lock wizard" \
    "Expected: 3 steps with a progress bar." \
    "Step 1: password and confirmation, strength meter, Continue only when valid." \
    "Step 2: the warning box. Continue stays disabled until 'I have saved this password...'" \
    "        is ticked. Leave 'Allow Touch ID...' ticked." \
    "Step 3: 8 recovery codes in two columns. Try Copy, Save as file... and Print... (cancel" \
    "        the print dialog). Note one code for later. Tick the box, click 'Lock folder'." \
    "Expected: a progress bar, then '\"Tax 2026\" is locked.'" \
    "Expected in Finder: 'Tax 2026' is now one item with the locked-folder icon." \
    "Note: with Finder > Settings > Advanced > 'Show all filename extensions' enabled, the" \
    "item is shown as 'Tax 2026.latchfold'. That is expected, here and in the next steps."

step "5. Double-click and Touch ID" \
    "Double-click 'Tax 2026' (or 'Tax 2026.latchfold', see the note in step 4) in Finder." \
    "Expected: the panel 'Unlock \"Tax 2026\"' with 'Unlock with Touch ID' on top." \
    "Click it and touch the sensor. Expected: the system sheet names LatchFold and the folder." \
    "Expected: the folder opens in Finder with a.txt and sub/b.txt, and carries a green badge." \
    "The icon and the badge change without leaving the Finder window." \
    "Note: Finder treats an unlocked folder as a volume and offers 'Eject'. Try it: expected" \
    "the folder is the locked item again within a few seconds, as after 'Lock now'." \
    "Do NOT choose 'Erase Disk...': it deletes the contents. Then unlock again for step 6."

step "6. Lock now" \
    "Right-click the unlocked 'Tax 2026' (in the Finder window of ~/LatchFoldTest)." \
    "Expected entries: Lock now, Change password..., New recovery codes..., Remove protection..." \
    "Choose 'Lock now'. Expected: the folder is the locked item again, without any question." \
    "Variant: unlock again. TextEdit does not keep a file open, so use Terminal instead:" \
    "  tail -f \"$TEST_ROOT/Tax 2026/a.txt\"" \
    "Leave it running and choose 'Lock now'." \
    "Expected: a message that the folder is in use and names 'tail'. Nothing is forced." \
    "Stop tail with Control-C. Expected: the folder locks by itself within half a minute" \
    "(or at once with 'Lock now')." \
    "(A Terminal that did 'cd' into the folder holds it too: the message then names 'zsh'.)"

step "7. Wrong password five times" \
    "Double-click 'Tax 2026' and enter a wrong password five times." \
    "Expected each time: red field border and 'Wrong password. N attempts left.' (4, 3, 2, 1)." \
    "Expected after the fifth: '5 wrong passwords. \"Tax 2026\" is blocked until HH:mm.'," \
    "one hour from now. The right password and Touch ID are refused during the block."

step "8. Settings gate" \
    "Open LatchFold from ~/Applications again." \
    "Expected: 'LatchFold settings are locked'. A wrong app password is refused." \
    "Enter the app password. Expected: five sections in the sidebar." \
    "Locked folders: 'Tax 2026' is listed with State 'Blocked until HH:mm', shown in full." \
    "  Location reads '~/LatchFoldTest'. At the end of the row: the link 'Unblock' and a" \
    "  magnifier button (tooltip 'Reveal in Finder')." \
    "Locked folders: drag the window wider. Expected: Folder and Location grow with it, the" \
    "  table always fills the window, nothing is cut off. Make it narrow again: same." \
    "Wrong password: Standard is selected and its fields (5, 1, hours) are NOT greyed out." \
    "  Change 5 to 4 and press Tab. Expected: the selection switches to Custom and keeps 4." \
    "  Choose Standard (5 again), then Custom: expected the 4 from before. Add a stage and" \
    "  remove it again with the minus button. Every stage stays on one line, also in German." \
    "  Switch back to Standard." \
    "Wrong password: tick 'Destroy the folder after...':" \
    "  expected a confirmation that asks for the app password. Cancel it." \
    "Auto-lock: the first two boxes are ticked and disabled." \
    "Security: tick 'Allow Touch ID for these settings', close the window, open LatchFold" \
    "  again. Expected: the gate now offers 'Unlock with Touch ID'." \
    "Updates: 'Check now' is disabled, with the note 'Updates arrive in a later version'."

step "8b. Unblock from the settings" \
    "Locked folders: click 'Unblock' in the row of 'Tax 2026'." \
    "Expected: a sheet 'Lift the block on \"Tax 2026\"?' that asks for the app password" \
    "  (and offers Touch ID, since step 8 allowed it). Click Cancel: still blocked." \
    "Click 'Unblock' again and enter a wrong app password: refused, still blocked." \
    "Enter the app password. Expected: State changes to 'Locked', the Unblock link is gone." \
    "Expected in Finder: 'Tax 2026' is still the locked item, nothing was opened." \
    "Double-click it and enter a wrong password once. Expected: '4 attempts left', the count" \
    "  started over. Close the panel."

step "9. Recovery code" \
    "Double-click 'Tax 2026', click 'Use recovery code', enter the noted code." \
    "Expected: the folder opens and the panel shows 'Code used. 7 codes left.'"

step "10. Auto-lock" \
    "With the folder unlocked, lock the screen (Control-Command-Q) and log in again." \
    "Expected: 'Tax 2026' is locked again." \
    "Optional: set 'no longer in use' to 1 minute in the settings, unlock the folder, close" \
    "all its Finder windows and wait. Expected: locked after about a minute."

step "11. Change password, new recovery codes, remove protection" \
    "Right-click the locked 'Tax 2026' and try 'Change password...' and 'New recovery codes...'." \
    "Expected: each asks for the current password or Touch ID first." \
    "Finally choose 'Remove protection...'. Expected: after the password the folder is an" \
    "ordinary folder again, with a.txt and sub/b.txt unchanged."

cat <<TEXT

Done. Clean up:
  scripts/uninstall-local.sh
  rm -r "$TEST_ROOT"
TEXT
