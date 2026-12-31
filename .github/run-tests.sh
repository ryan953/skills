#!/bin/bash
# Runs every skills/*/scripts/*.test.sh and test_*.py, and fails if any of them
# does. New tests are picked up by their name. On macOS, /bin/bash is bash 3.2.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

ran=0 failed=()
for test in skills/*/scripts/*.test.sh skills/*/scripts/test_*.py; do
    [ -f "$test" ] || continue
    ran=$((ran + 1))
    echo "== $test"
    case "$test" in
        *.py) python3 "$test" ;;
        *) /bin/bash "$test" ;;
    esac || failed+=("$test")
done

[ "$ran" -gt 0 ] || { echo "No tests found"; exit 1; }
echo "$ran test files, ${#failed[@]} failed"
[ "${#failed[@]}" -eq 0 ] || { printf 'FAILED %s\n' "${failed[@]}"; exit 1; }
