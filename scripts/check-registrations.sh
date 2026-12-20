#!/bin/bash
# Fails if macOS knows an app or an extension that lies inside this repository.
#
# Why: Launch Services registers every app bundle it comes across, Spotlight feeds it. A
# registered build in dist/ once became the handler for .latchfold packages and latchfold://
# links, and its Finder extension ran next to the installed one (every menu entry twice).
# Builds are therefore written to folders ending in .noindex, which Spotlight skips, the debug
# build has its own identity, and this check proves after every build and every end-to-end
# run that nothing of the repository is registered.
#
# Usage: scripts/check-registrations.sh
set -euo pipefail

cd "$(dirname "$0")/.."

readonly REPOSITORY="$PWD"
readonly LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# grep -F: the path is text, not a pattern. The trailing slash keeps sibling folders out.
apps="$("$LSREGISTER" -dump | grep '^path:' | grep -F " $REPOSITORY/" || true)"
extensions="$(pluginkit -m -A -D -v 2> /dev/null | grep -F "$REPOSITORY/" || true)"

if [[ -n $apps || -n $extensions ]]; then
    echo "FAIL: macOS has builds of this repository registered:" >&2
    [[ -z $apps ]] || echo "$apps" >&2
    [[ -z $extensions ]] || echo "$extensions" >&2
    echo "Remove them with: lsregister -u <app>, pluginkit -r <appex>" >&2
    exit 1
fi
echo "OK: no app or extension of $REPOSITORY is registered with macOS."
