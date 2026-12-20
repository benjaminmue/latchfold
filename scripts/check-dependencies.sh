#!/bin/bash
# Checks everything this repository pulls in from outside: Swift packages and GitHub Actions.
#
#   1. Package.swift pins every package to one exact version, and Package.resolved lists
#      exactly those packages, each with a full commit.
#   2. Every action in .github/workflows is pinned to a full commit SHA with the version in a
#      comment behind it. A tag or a branch can be moved by whoever owns the action.
#   3. No package and no action comes from an archived repository (asked from the GitHub API,
#      read-only). Skipped with a notice when --offline is given.
#
# Known vulnerabilities are a separate step: the CI runs osv-scanner on Package.resolved.
#
# Needs: jq, and gh with a token (GH_TOKEN in the CI) unless --offline.
#
# Usage: scripts/check-dependencies.sh [--offline]
set -euo pipefail

cd "$(dirname "$0")/.."

offline=0
case "${1:-}" in
    "") ;;
    --offline) offline=1 ;;
    *) echo "usage: scripts/check-dependencies.sh [--offline]" >&2; exit 2 ;;
esac
command -v jq >/dev/null || { echo "error: jq is required" >&2; exit 2; }

status=0
fail() {
    echo "FAIL: $1" >&2
    status=1
}

# owner/name of every repository that is checked for being archived.
repositories=()

# 1. Swift packages.
declared="$(grep -E '^[[:space:]]*\.package\(' Package.swift || true)"
[[ -n "$declared" ]] || { echo "error: no .package( line found in Package.swift" >&2; exit 2; }
while IFS= read -r line; do
    [[ "$line" =~ url:\ \"https://github\.com/([^\"]+)\",\ exact:\ \"([0-9]+\.[0-9]+\.[0-9]+)\" ]] \
        || { fail "not pinned with exact: to a GitHub repository: $line"; continue; }
    repository="${BASH_REMATCH[1]%.git}"
    version="${BASH_REMATCH[2]}"
    repositories+=("$repository")
    resolved="$(jq -r --arg url "https://github.com/$repository" '
        .pins[] | select((.location | ascii_downcase | rtrimstr(".git")) == ($url | ascii_downcase))
        | "\(.state.version) \(.state.revision)"' Package.resolved)"
    if [[ "$resolved" =~ ^([^ ]+)\ ([0-9a-f]{40})$ && "${BASH_REMATCH[1]}" == "$version" ]]; then
        echo "OK: package $repository $version at ${BASH_REMATCH[2]}"
    else
        fail "Package.resolved does not hold $repository at $version with a full commit (found: ${resolved:-nothing})"
    fi
done <<<"$declared"
declared_count="$(wc -l <<<"$declared" | tr -d ' ')"
resolved_count="$(jq '.pins | length' Package.resolved)"
[[ "$declared_count" == "$resolved_count" ]] \
    || fail "Package.swift declares $declared_count packages, Package.resolved pins $resolved_count: a transitive package needs a review"

# 2. GitHub Actions.
shopt -s nullglob
workflows=(.github/workflows/*.yml .github/workflows/*.yaml)
shopt -u nullglob
(( ${#workflows[@]} > 0 )) || { echo "error: no workflow found in .github/workflows" >&2; exit 2; }
for workflow in "${workflows[@]}"; do
    while IFS= read -r line; do
        if [[ "$line" =~ uses:\ ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/[^@[:space:]]+)?@([0-9a-f]{40})\ +#\ v[0-9]+(\.[0-9]+)* ]]; then
            repositories+=("${BASH_REMATCH[1]}")
            echo "OK: action ${BASH_REMATCH[1]} at ${BASH_REMATCH[3]} in $workflow"
        else
            fail "$workflow: action not pinned to a full commit SHA with a version comment: ${line#"${line%%[![:space:]]*}"}"
        fi
    done < <(grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' "$workflow" || true)
done

# 3. Archived repositories.
if (( offline )); then
    echo "NOTICE: --offline, not asked whether a repository is archived: ${repositories[*]}"
else
    command -v gh >/dev/null || { echo "error: gh is required (or pass --offline)" >&2; exit 2; }
    while IFS= read -r repository; do
        archived="$(gh api "repos/$repository" --jq '.archived')" \
            || { fail "could not read the state of $repository"; continue; }
        if [[ "$archived" == "false" ]]; then
            echo "OK: $repository is not archived"
        else
            fail "$repository is archived (archived=$archived)"
        fi
    done < <(printf '%s\n' "${repositories[@]}" | sort -u)
fi

exit "$status"
