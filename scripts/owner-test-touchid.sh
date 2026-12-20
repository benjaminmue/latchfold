#!/bin/bash
# Owner test: unlock a folder key with Touch ID.
#
# Everything around the Touch ID slot is covered by the automated tests: creating the Secure
# Enclave key, wrapping the folder key to it, and the same unwrapping math with a software key.
# The one step that needs a finger is the key agreement inside the Secure Enclave. This script
# runs that step once, with a real biometry bound key.
#
# What happens:
#   1. A vault header and a Secure Enclave key bound to the current fingerprints are created.
#   2. macOS shows a Touch ID prompt. Touch the sensor.
#   3. The folder key from the Touch ID slot must equal the original one.
#
# Expected output: "Test unlocksTheTouchIDSlotWithAFinger() passed".
# Cancelling the prompt, or a Mac without Touch ID, makes the test fail. Nothing is stored:
# the key blob only exists in memory and is gone when the test ends.
#
# Usage: scripts/owner-test-touchid.sh
set -euo pipefail

cd "$(dirname "$0")/.."

echo "A Touch ID prompt appears in a moment. Touch the sensor to continue."
LATCHFOLD_OWNER_TEST=touchid swift test --filter OwnerTouchIDTests
