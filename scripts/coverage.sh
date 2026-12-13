#!/usr/bin/env bash
# Runs the tests with coverage and fails if LindenCore's line coverage drops
# below the floor. Everything in LindenCore is meant to be unit-tested; the
# app and command-line tool are thin and not counted.
set -euo pipefail
cd "$(dirname "$0")/.."

MIN_COVERAGE="${MIN_COVERAGE:-85}"

swift test --force-resolved-versions --enable-code-coverage "$@"
BIN_PATH="$(swift build --force-resolved-versions --show-bin-path)"
PROFILE="$BIN_PATH/codecov/default.profdata"
TESTS="$BIN_PATH/LindenPackageTests.xctest/Contents/MacOS/LindenPackageTests"

REPORT="$(xcrun llvm-cov report "$TESTS" -instr-profile "$PROFILE" -ignore-filename-regex='(Tests|\.build)/' \
  | sed 's|^.*/Sources/|Sources/|')"
echo "$REPORT"
mkdir -p .build/coverage
echo "$REPORT" > .build/coverage/report.txt
xcrun llvm-cov export "$TESTS" -instr-profile "$PROFILE" -ignore-filename-regex='(Tests|\.build)/' \
  -format=lcov > .build/coverage/lcov.info

TOTAL="$(echo "$REPORT" | awk '$1 == "TOTAL" { print $10 }' | tr -d '%')"
echo "LindenCore line coverage: ${TOTAL}% (minimum ${MIN_COVERAGE}%)"
awk -v total="$TOTAL" -v min="$MIN_COVERAGE" 'BEGIN { exit !(total + 0 >= min + 0) }' \
  || { echo "coverage: below ${MIN_COVERAGE}%" >&2; exit 1; }
