#!/bin/bash
# The search paths for libraries (LC_RPATH) of the programs in the app bundle.
#
# Allowed are the Swift folder of the system, which only the system can write, and the
# Frameworks folder of the bundle itself. Everything else is a place where a library with the
# right name would be loaded into LatchFold: the app loads Sparkle by search path, and with an
# ad-hoc signature it cannot have the hardened runtime check who signed a library.
#
#   --prune <program>...   removes every other search path (before signing)
#   --check <program>...   fails if a program has another search path
#
# Usage: scripts/library-search-paths.sh --prune|--check <program>...
set -euo pipefail

[[ $# -ge 2 && ($1 == --prune || $1 == --check) ]] \
    || { echo "usage: scripts/library-search-paths.sh --prune|--check <program>..." >&2; exit 2; }
readonly MODE="$1"
shift

readonly ALLOWED=("/usr/lib/swift" "@executable_path/../Frameworks")

# One search path per line.
search_paths() {
    local listing
    listing="$(otool -l "$1")"
    sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p' <<< "$listing"
}

status=0
for program in "$@"; do
    [[ -f $program ]] || { echo "error: $program is missing" >&2; exit 2; }
    while IFS= read -r path; do
        [[ -n $path && " ${ALLOWED[*]} " != *" $path "* ]] || continue
        if [[ $MODE == --prune ]]; then
            install_name_tool -delete_rpath "$path" "$program" 2> /dev/null
        else
            echo "FAIL: $program searches for libraries in $path" >&2
            status=1
        fi
    done < <(search_paths "$program")
done
exit "$status"
