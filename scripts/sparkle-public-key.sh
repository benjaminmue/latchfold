#!/bin/bash
# Prints the public EdDSA key that Sparkle uses to verify updates, or fails.
#
# The key lives in one file, Resources/SparklePublicKey.txt. The repository ships a
# placeholder there until the owner has run scripts/sparkle-generate-key.sh. This script is
# the one place that decides whether the file holds a usable key: exactly one line, base64,
# 32 bytes after decoding (an Ed25519 public key). Everything that needs the key calls it:
# scripts/build-app.sh, scripts/make-dmg.sh and scripts/make-appcast.sh.
#
# LATCHFOLD_SPARKLE_PUBLIC_KEY_FILE names another file to read. It exists for one purpose:
# testing the release steps with a throw-away key outside the repository.
#
# Usage: scripts/sparkle-public-key.sh
# Exit status: 0 and the key on stdout, or 1 and the reason on stderr.
set -euo pipefail

cd "$(dirname "$0")/.."

readonly KEY_FILE="${LATCHFOLD_SPARKLE_PUBLIC_KEY_FILE:-Resources/SparklePublicKey.txt}"

[[ -f $KEY_FILE ]] || { echo "error: $KEY_FILE is missing" >&2; exit 1; }
key="$(tr -d '[:space:]' < "$KEY_FILE")"

if [[ $key == SPARKLE_PUBLIC_KEY_PLACEHOLDER ]]; then
    echo "error: $KEY_FILE still holds the placeholder. Run scripts/sparkle-generate-key.sh first." >&2
    exit 1
fi
# 32 bytes are 43 base64 characters and one "=".
if [[ ! $key =~ ^[A-Za-z0-9+/]{43}=$ ]] || [[ "$(printf '%s' "$key" | base64 -d 2> /dev/null | wc -c | tr -d ' ')" != 32 ]]; then
    echo "error: $KEY_FILE does not hold an Ed25519 public key (base64 of 32 bytes)" >&2
    exit 1
fi
printf '%s\n' "$key"
