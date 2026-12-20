# Shared by the scripts that call Sparkle's command line tools. Sourced, not run.
#
# The tools come from the SwiftPM artifacts, so they always have the Sparkle version that
# Package.swift pins. The keychain account keeps LatchFold's signing key apart from keys of
# other apps (Sparkle's default account is "ed25519").

# shellcheck shell=bash disable=SC2034
readonly SPARKLE_ACCOUNT="ch.bebamu.latchfold"
readonly SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"

# Makes sure the tools are there. The artifacts appear with the first build or resolve.
require_sparkle_tool() {
    if [[ ! -x $SPARKLE_BIN/$1 ]]; then
        echo "==> Fetching Sparkle (swift package resolve)"
        swift package resolve
    fi
    [[ -x $SPARKLE_BIN/$1 ]] || { echo "error: $SPARKLE_BIN/$1 is missing" >&2; exit 1; }
}
