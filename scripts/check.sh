#!/usr/bin/env bash
# Everything CI checks, in one command. Run before pushing.
# Pass --fast for quick local iteration (strict build, tests, lint, policy).
set -euo pipefail
cd "$(dirname "$0")/.."

FAST=false
if [[ "${1:-}" == "--fast" ]]; then
  FAST=true
fi

echo "==> MLX GPU shaders"
LINDEN_MLX_METALLIB="$(scripts/mlx-metallib.sh)"
export LINDEN_MLX_METALLIB

echo "==> Build (warnings are errors)"
swift build --force-resolved-versions --build-tests -Xswiftc -warnings-as-errors

if [[ "$FAST" == "true" ]]; then
  echo "==> Tests (fast)"
  swift test --force-resolved-versions --skip-build 2>&1 | tail -n 1
else
  echo "==> Test with coverage"
  scripts/coverage.sh 2>&1 | tail -n 1
  python3 -I scripts/changed-coverage.py "$(git merge-base origin/main HEAD)" .build/coverage/lcov.info 80 | head -n 1
  echo "==> Tests under the thread and address sanitizers"
  swift test --force-resolved-versions --sanitize=thread 2>&1 | tail -n 1
  swift test --force-resolved-versions --sanitize=address 2>&1 | tail -n 1
  echo "==> Release build"
  swift build --force-resolved-versions -c release -Xswiftc -warnings-as-errors 2>&1 | tail -n 1
fi

echo "==> Lint"
scripts/lint.sh
echo "==> Project rules"
scripts/policy.sh
echo "All checks passed."
