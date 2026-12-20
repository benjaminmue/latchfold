#!/bin/bash
# Creates the EdDSA key pair that signs LatchFold updates. Run once, by the owner, by hand.
#
# What it does:
#   1. Runs Sparkle's generate_keys (from the SwiftPM artifacts, the exact Sparkle version
#      pinned in Package.swift). The tool creates the private key and stores it in the login
#      keychain, as "Private key for signing Sparkle updates", account "ch.bebamu.latchfold".
#      macOS may ask for permission to use the keychain.
#   2. Asks the tool for the public key (-p) and writes it to Resources/SparklePublicKey.txt.
#      scripts/build-app.sh puts that key into the Info.plist of the app.
#   3. Prints what is left to do by hand: export the private key, store it in 1Password and
#      as the GitHub secret SPARKLE_ED_PRIVATE_KEY.
#
# What it never does:
#   - It never prints, reads or exports the private key. The only modes of generate_keys
#     used here are the default one and -p; both print the public key only. The export (-x)
#     is a command the owner runs himself, see the instructions at the end.
#   - It never replaces a key. If the keychain already has a key for the account, that key
#     is used. If Resources/SparklePublicKey.txt already holds a key, no key is created at
#     all: the keychain is only read and compared, and the script stops if it has no key or
#     another one. Installed copies of LatchFold accept updates signed with the key they
#     were built with and nothing else, so a second key would cut them off from updates.
#
# An own keychain account keeps this key apart from keys of other apps (Sparkle's default
# account is "ed25519").
#
# Usage: scripts/sparkle-generate-key.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# shellcheck source=scripts/sparkle-common.sh
source scripts/sparkle-common.sh

readonly ACCOUNT="$SPARKLE_ACCOUNT"
readonly KEY_FILE="Resources/SparklePublicKey.txt"
readonly TOOL="$SPARKLE_BIN/generate_keys"
readonly REPOSITORY="benjaminmue/latchfold"

require_sparkle_tool generate_keys

# The key the repository already carries, empty for the placeholder.
committed="$(scripts/sparkle-public-key.sh 2> /dev/null || true)"

if [[ -z $committed ]]; then
    echo "==> Creating the key pair in the login keychain (account $ACCOUNT), or reusing it"
    # In this mode the tool prints how to edit an Info.plist by hand, with the public key in
    # it. Not needed, the build does that. On failure it prints the reason, which is shown.
    output="$("$TOOL" --account "$ACCOUNT")" || { echo "$output" >&2; exit 1; }
else
    # The repository already names its key. Creating another one would never be right, so
    # the keychain is only read. A Mac without the key gets it from 1Password:
    #   generate_keys --account $SPARKLE_ACCOUNT -f <exported private key file>
    echo "==> $KEY_FILE already holds a key, comparing it with the keychain (account $ACCOUNT)"
fi

public="$("$TOOL" --account "$ACCOUNT" -p)" || { echo "$public" >&2; exit 1; }
# The same check that every later use of the key goes through, on a copy outside the
# repository: the file in the repository changes only if the key is good.
candidate="$(mktemp "${TMPDIR:-/tmp}/latchfold-public-key.XXXXXX")"
trap 'rm -f "$candidate"' EXIT
printf '%s\n' "$public" > "$candidate"
checked="$(LATCHFOLD_SPARKLE_PUBLIC_KEY_FILE="$candidate" scripts/sparkle-public-key.sh)"

if [[ -n $committed && $committed != "$checked" ]]; then
    echo "error: $KEY_FILE holds a different public key than the keychain account $ACCOUNT." >&2
    echo "       Nothing was changed. Releases signed with the keychain key would be rejected" >&2
    echo "       by every copy built with the key in the file." >&2
    exit 1
fi

printf '%s\n' "$checked" > "$KEY_FILE"
echo "==> Public key written to $KEY_FILE:"
echo "    $checked"

cat <<EOF

Next steps, by hand. The private key never has to appear on screen.

1. Commit the public key:

     git add $KEY_FILE
     git commit -m "Add the public update key"

2. Export the private key into a file only you can read. Choose a place outside the
   repository; the file must not exist yet:

     (umask 077 && "$PWD/$TOOL" --account $ACCOUNT -x "\$HOME/latchfold-sparkle-private.key")

3. Store it in 1Password (vault Private). The file is uploaded as it is:

     op document create "\$HOME/latchfold-sparkle-private.key" --vault Private --title "LatchFold Sparkle API"

4. Store it as the secret of the release workflow, read from the file, not typed:

     gh secret set SPARKLE_ED_PRIVATE_KEY --repo $REPOSITORY < "\$HOME/latchfold-sparkle-private.key"

5. Delete the file:

     rm "\$HOME/latchfold-sparkle-private.key"

Keep the 1Password entry. Without the private key no further update can be signed, and
without an Apple Developer ID there is no way to rotate to a new key: every user would
have to install the next version by hand.
EOF
