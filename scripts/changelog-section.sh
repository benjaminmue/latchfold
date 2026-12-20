#!/bin/bash
# Prints the section of one version from CHANGELOG.md, without its heading.
#
# The release workflow uses it twice: as the text of the GitHub release and as the release
# notes inside the appcast (scripts/make-appcast.sh). Fails if the version has no section or
# an empty one, so a release without notes cannot be published.
#
# Usage: scripts/changelog-section.sh <version>
set -euo pipefail

[[ $# == 1 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: scripts/changelog-section.sh <version>" >&2; exit 2; }

cd "$(dirname "$0")/.."

# A section runs from "## <version>" (a date may follow) to the next "## ".
section="$(awk -v heading="## $1" '
    index($0, heading) == 1 && (length($0) == length(heading) || substr($0, length(heading) + 1, 1) == " ") { found = 1; next }
    found && /^## / { exit }
    found { print }
' CHANGELOG.md)"

[[ -n "${section//[[:space:]]/}" ]] || { echo "error: CHANGELOG.md has no notes for version $1" >&2; exit 1; }
printf '%s\n' "$section"
