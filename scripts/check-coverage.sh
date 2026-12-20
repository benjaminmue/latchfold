#!/bin/bash
# Test and coverage gate for all LatchFold library targets.
#
# Runs the test suite with coverage and fails unless
#   - every test passes,
#   - no disk image of the engine tests is left attached,
#   - every directory under Sources/ is either a gated target or an excluded one listed below,
#   - per gated target: function coverage is 100 % and line coverage is at least 95 %.
#
# All logic lives in the gated library targets. Excluded are only the two executables, which
# hold windows and system glue and cannot run inside a test process; each has its reason next
# to its name. What they do is covered by scripts/e2e-check.sh and scripts/owner-test-app.sh.
# The one library step that cannot run in automation, unwrapping with a Touch ID bound key,
# is a CryptoKit call and no function of this package (see scripts/owner-test-touchid.sh).
#
# On a Mac without a Secure Enclave (virtual machines, so every hosted CI runner) the suites
# that create a real Secure Enclave key are skipped by the tests themselves. The two files
# that exist only to talk to it (SECURE_ENCLAVE_FILES) then cannot be covered and are left
# out of the sums, with a notice. Everything else is gated exactly as on a real Mac. Whether
# the Mac has one is measured, there is no switch to pretend.
#
# Usage: scripts/check-coverage.sh
set -euo pipefail

readonly TARGETS=(LatchFoldCore LatchFoldCrypto LatchFoldEngine LatchFoldBridge LatchFoldAppKit)
# Not gated, one reason each.
readonly EXCLUDED=(
    "LatchFold:app entry, AppKit windows and SwiftUI views; needs a window server and user input"
    "LatchFoldFinder:FIFinderSync subclass; only Finder can load and call it"
)
# Paths below Sources/ that only run with a Secure Enclave.
readonly SECURE_ENCLAVE_FILES=(
    "LatchFoldCrypto/SecureEnclaveKeyProvider.swift"
    "LatchFoldAppKit/Service/ServiceEnvironment.swift"
)
readonly MIN_FUNCTION_PERCENT=100
readonly MIN_LINE_PERCENT=95
# Name prefix of the temporary folders the engine tests mount their images in.
readonly TEST_IMAGE_MARKER="latchfold-engine-tests-"

cd "$(dirname "$0")/.."

command -v jq >/dev/null || { echo "error: jq is required" >&2; exit 2; }

# A target that is missing from both lists would escape the gate without anyone noticing.
excluded_names=" "
for entry in "${EXCLUDED[@]}"; do
    excluded_names+="${entry%%:*} "
done
for directory in Sources/*/; do
    name="$(basename "$directory")"
    [[ " ${TARGETS[*]} " == *" $name "* || "$excluded_names" == *" $name "* ]] \
        || { echo "error: Sources/$name is neither gated nor excluded with a reason" >&2; exit 2; }
done

for file in "${SECURE_ENCLAVE_FILES[@]}"; do
    [[ -f "Sources/$file" ]] || { echo "error: Sources/$file is listed but does not exist" >&2; exit 2; }
done
# JSON list of the files left out of the sums: empty on a Mac with a Secure Enclave.
ungated_files='[]'
if ! swift scripts/secure-enclave-available.swift; then
    ungated_files="$(printf '%s\n' "${SECURE_ENCLAVE_FILES[@]}" | jq -R . | jq -sc .)"
    echo "NOTICE: this Mac has no Secure Enclave. Not gated in this run: ${SECURE_ENCLAVE_FILES[*]}" >&2
fi
readonly ungated_files

# A failing test makes swift test exit non-zero, and set -e stops the script right here.
swift test --enable-code-coverage

if hdiutil info | grep -F "$TEST_IMAGE_MARKER" >&2; then
    echo "FAIL: the tests left a disk image attached (listed above)." >&2
    exit 1
fi

report="$(swift test --show-codecov-path)"
[[ -s "$report" ]] || { echo "error: coverage report not found at $report" >&2; exit 2; }

# Prints the table of one target and returns non-zero if it misses a threshold.
check_target() {
    local target="$1" dir="Sources/$1" rows
    local fn_covered fn_total line_covered line_total fn_percent line_percent result=0

    # One row per source file: path, functions covered/total, lines covered/total.
    rows="$(jq -r --arg dir "/$dir/" --arg target "$target" --argjson ungated "$ungated_files" '
        .data[0].files[]
        | select(.filename | contains($dir))
        | select(($target + "/" + (.filename | split($dir)[1])) as $file | $ungated | index($file) | not)
        | [ (.filename | split($dir)[1]),
            .summary.functions.covered, .summary.functions.count,
            .summary.lines.covered, .summary.lines.count ]
        | @tsv' "$report" | sort)"

    # An empty selection would otherwise read as "nothing uncovered".
    [[ -n "$rows" ]] || { echo "error: no files under $dir in the coverage report" >&2; exit 2; }

    echo
    printf '%-52s %12s %12s\n' "$target" "Functions" "Lines"
    printf '%-52s %12s %12s\n' "----" "---------" "-----"
    while IFS=$'\t' read -r file fn_covered fn_total line_covered line_total; do
        printf '%-52s %12s %12s\n' "$file" "$fn_covered/$fn_total" "$line_covered/$line_total"
    done <<<"$rows"

    read -r fn_covered fn_total line_covered line_total < <(
        awk -F'\t' '{ fc += $2; ft += $3; lc += $4; lt += $5 } END { print fc, ft, lc, lt }' <<<"$rows"
    )
    (( fn_total > 0 && line_total > 0 )) || { echo "error: $target has no functions or lines in the report" >&2; exit 2; }

    fn_percent="$(awk -v c="$fn_covered" -v t="$fn_total" 'BEGIN { printf "%.2f", c * 100 / t }')"
    line_percent="$(awk -v c="$line_covered" -v t="$line_total" 'BEGIN { printf "%.2f", c * 100 / t }')"

    printf '%-52s %12s %12s\n' "----" "---------" "-----"
    printf '%-52s %12s %12s\n' "Total" "$fn_covered/$fn_total" "$line_covered/$line_total"
    printf '%-52s %11s%% %11s%%\n' "" "$fn_percent" "$line_percent"

    # Integer comparison on the raw counts, so rounding can never turn 99.99 % into a pass.
    if (( fn_covered * 100 < fn_total * MIN_FUNCTION_PERCENT )); then
        echo "FAIL: $target function coverage $fn_percent % is below $MIN_FUNCTION_PERCENT %. Uncovered functions:" >&2
        jq -r --arg dir "/$dir/" --arg target "$target" --argjson ungated "$ungated_files" '
            .data[0].functions[]
            | select(.count == 0)
            | select(.filenames[0] | contains($dir))
            | select(($target + "/" + (.filenames[0] | split($dir)[1])) as $file | $ungated | index($file) | not)
            | "  \(.filenames[0] | split($dir)[1]):\(.regions[0][0])  \(.name)"' "$report" | sort -u >&2
        result=1
    fi

    if (( line_covered * 100 < line_total * MIN_LINE_PERCENT )); then
        echo "FAIL: $target line coverage $line_percent % is below $MIN_LINE_PERCENT %." >&2
        result=1
    fi

    (( result == 0 )) && echo "OK: $target function coverage $fn_percent %, line coverage $line_percent %."
    return "$result"
}

status=0
for target in "${TARGETS[@]}"; do
    check_target "$target" || status=1
done
echo
echo "Excluded from the gate:"
for entry in "${EXCLUDED[@]}"; do
    printf '  %-18s %s\n' "${entry%%:*}" "${entry#*:}"
done
if [[ "$ungated_files" != '[]' ]]; then
    echo "NOTICE: reduced gate, no Secure Enclave. Not gated: ${SECURE_ENCLAVE_FILES[*]}"
fi
echo
exit "$status"
