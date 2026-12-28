#!/bin/bash
# Builds and runs every test, or those matching --filter.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/swift.sh build --build-tests
log=$(mktemp)
trap 'rm -f "$log"' EXIT
if [[ $# -gt 0 ]]; then
    scripts/swift.sh test --skip-build "$@" 2>&1 | tee "$log"
else
    # Drawing Macs keeps the main thread busy, and other tests would wait for it until they give up.
    scripts/swift.sh test --skip-build --skip "^WaftStageTests" 2>&1 | tee "$log"
    scripts/swift.sh test --skip-build --filter "^WaftStageTests" 2>&1 | tee -a "$log"
fi

# A test that ends its process early leaves no failure behind, only a missing last line.
started=$(grep -c "Test run started" "$log" || true)
passed=$(grep -c "Test run with .* passed after" "$log" || true)
if [[ $started -eq 0 || $passed -ne $started ]]; then
    echo "Only $passed of $started groups of tests finished and passed." >&2
    exit 1
fi
