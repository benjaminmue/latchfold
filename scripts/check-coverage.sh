#!/bin/bash
# Test and coverage gate for LatchFoldCore.
#
# Runs the test suite with coverage and fails unless
#   - every test passes,
#   - function coverage of Sources/LatchFoldCore is 100 %,
#   - line coverage of Sources/LatchFoldCore is at least 95 %.
#
# Usage: scripts/check-coverage.sh
set -euo pipefail

readonly SOURCE_DIR="Sources/LatchFoldCore"
readonly MIN_FUNCTION_PERCENT=100
readonly MIN_LINE_PERCENT=95

cd "$(dirname "$0")/.."

command -v jq >/dev/null || { echo "error: jq is required" >&2; exit 2; }

# A failing test makes swift test exit non-zero, and set -e stops the script right here.
swift test --enable-code-coverage

report="$(swift test --show-codecov-path)"
[[ -s "$report" ]] || { echo "error: coverage report not found at $report" >&2; exit 2; }

# One row per source file: path, functions covered/total, lines covered/total.
rows="$(jq -r --arg dir "/$SOURCE_DIR/" '
    .data[0].files[]
    | select(.filename | contains($dir))
    | [ (.filename | split($dir)[1]),
        .summary.functions.covered, .summary.functions.count,
        .summary.lines.covered, .summary.lines.count ]
    | @tsv' "$report" | sort)"

# An empty selection would otherwise read as "nothing uncovered".
[[ -n "$rows" ]] || { echo "error: no files under $SOURCE_DIR in the coverage report" >&2; exit 2; }

echo
printf '%-40s %12s %12s\n' "File" "Functions" "Lines"
printf '%-40s %12s %12s\n' "----" "---------" "-----"
while IFS=$'\t' read -r file fn_covered fn_total line_covered line_total; do
    printf '%-40s %12s %12s\n' "$file" "$fn_covered/$fn_total" "$line_covered/$line_total"
done <<<"$rows"

read -r fn_covered fn_total line_covered line_total < <(
    awk -F'\t' '{ fc += $2; ft += $3; lc += $4; lt += $5 } END { print fc, ft, lc, lt }' <<<"$rows"
)
(( fn_total > 0 && line_total > 0 )) || { echo "error: coverage report contains no functions or lines" >&2; exit 2; }

fn_percent="$(awk -v c="$fn_covered" -v t="$fn_total" 'BEGIN { printf "%.2f", c * 100 / t }')"
line_percent="$(awk -v c="$line_covered" -v t="$line_total" 'BEGIN { printf "%.2f", c * 100 / t }')"

printf '%-40s %12s %12s\n' "----" "---------" "-----"
printf '%-40s %12s %12s\n' "Total" "$fn_covered/$fn_total" "$line_covered/$line_total"
printf '%-40s %11s%% %11s%%\n' "" "$fn_percent" "$line_percent"
echo

status=0

# Integer comparison on the raw counts, so rounding can never turn 99.99 % into a pass.
if (( fn_covered * 100 < fn_total * MIN_FUNCTION_PERCENT )); then
    echo "FAIL: function coverage $fn_percent % is below $MIN_FUNCTION_PERCENT %. Uncovered functions:" >&2
    jq -r --arg dir "/$SOURCE_DIR/" '
        .data[0].functions[]
        | select(.count == 0)
        | select(.filenames[0] | contains($dir))
        | "  \(.filenames[0] | split($dir)[1]):\(.regions[0][0])  \(.name)"' "$report" | sort -u >&2
    status=1
fi

if (( line_covered * 100 < line_total * MIN_LINE_PERCENT )); then
    echo "FAIL: line coverage $line_percent % is below $MIN_LINE_PERCENT %." >&2
    status=1
fi

(( status == 0 )) && echo "OK: function coverage $fn_percent %, line coverage $line_percent %."
exit "$status"
