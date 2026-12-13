#!/usr/bin/env bash
# Everything CI checks, in one command. Run before pushing.
# CodeQL runs in CI only.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Build (warnings are errors)"
swift build --build-tests -Xswiftc -warnings-as-errors
echo "==> Test with coverage"
scripts/coverage.sh 2>&1 | tail -n 1
echo "==> Tests under the thread and address sanitizers"
swift test --sanitize=thread 2>&1 | tail -n 1
swift test --sanitize=address 2>&1 | tail -n 1
echo "==> Release build"
swift build -c release -Xswiftc -warnings-as-errors 2>&1 | tail -n 1
echo "==> Lint"
scripts/lint.sh
echo "==> Project rules"
scripts/policy.sh
echo "All checks passed."
