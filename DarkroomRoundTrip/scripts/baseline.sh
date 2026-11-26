#!/bin/zsh
# Baseline gate for the app: RoundTripKit must not regress, then the app builds
# and its tests pass. All with -warnings-as-errors. Exit non-zero on any failure.
set -euo pipefail
root="${0:A:h:h}"
kit="${root:h}/RoundTripKit"
min_kit_tests="${RTK_MIN_TESTS:-79}"
log="$(mktemp -t darkroom-baseline)"
trap 'rm -f "$log"' EXIT

echo "[baseline] RoundTripKit: swift test -Xswiftc -warnings-as-errors (expect >= $min_kit_tests tests)"
(cd "$kit" && swift test -Xswiftc -warnings-as-errors) 2>&1 | tee "$log"
kit_tests="$(grep -E 'Executed [0-9]+ tests' "$log" | tail -1 | sed -E 's/.*Executed ([0-9]+) tests.*/\1/')"
if [[ -z "$kit_tests" ]] || (( kit_tests < min_kit_tests )); then
  echo "[baseline] RoundTripKit regressed: ${kit_tests:-0} tests < $min_kit_tests"
  exit 1
fi

cd "$root"
echo "[baseline] DarkroomRoundTrip: swift build -Xswiftc -warnings-as-errors"
swift build -Xswiftc -warnings-as-errors
echo "[baseline] DarkroomRoundTrip: swift test -Xswiftc -warnings-as-errors"
swift test -Xswiftc -warnings-as-errors
echo "[baseline] green (RoundTripKit $kit_tests tests)"
