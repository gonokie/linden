#!/usr/bin/env bash
# Everything CI checks, in one command. Run before pushing.
# Pass --fast for quick local iteration (strict build, tests, lint, policy).
set -euo pipefail
cd "$(dirname "$0")/.."

FAST=false
if [[ "${1:-}" == "--fast" ]]; then
  FAST=true
fi

LOGS=.build/check-logs
mkdir -p "$LOGS"

# Runs a step with its output kept in $LOGS/<name>.log. On success, prints
# its last line. On failure, prints the failing tests and the end of the
# output, and keeps the whole log, so a one-off failure can still be read.
quiet() {
  local name=$1
  shift
  local log="$LOGS/$name.log"
  if "$@" > "$log" 2>&1; then
    tail -n 1 "$log"
  else
    local status=$?
    grep -E '✘|error:|Fatal error|SUMMARY: (Address|Thread)Sanitizer' "$log" | head -n 40 || true
    echo "--- last 30 lines of $log ---"
    tail -n 30 "$log"
    echo "$name failed (exit $status). Full output: $log"
    return "$status"
  fi
}

echo "==> MLX GPU shaders"
LINDEN_MLX_METALLIB="$(scripts/mlx-metallib.sh)"
export LINDEN_MLX_METALLIB

echo "==> Build (warnings are errors)"
swift build --force-resolved-versions --build-tests -Xswiftc -warnings-as-errors

if [[ "$FAST" == "true" ]]; then
  echo "==> Tests (fast)"
  quiet tests swift test --force-resolved-versions --skip-build
else
  echo "==> Test with coverage"
  quiet coverage scripts/coverage.sh
  python3 -I scripts/changed-coverage.py "$(git merge-base origin/main HEAD)" .build/coverage/lcov.info 80 | head -n 1
  echo "==> Tests under the thread and address sanitizers"
  quiet thread-sanitizer swift test --force-resolved-versions --sanitize=thread
  quiet address-sanitizer swift test --force-resolved-versions --sanitize=address
  echo "==> Release build"
  quiet release-build swift build --force-resolved-versions -c release -Xswiftc -warnings-as-errors
fi

echo "==> Lint"
scripts/lint.sh
echo "==> Project rules"
scripts/policy.sh
echo "All checks passed."
