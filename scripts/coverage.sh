#!/usr/bin/env bash
# Runs the tests with coverage and fails if LindenCore's line coverage drops
# below the floor. Everything in LindenCore is meant to be unit-tested; the
# app and command-line tool are thin and not counted.
set -euo pipefail
cd "$(dirname "$0")/.."

MIN_COVERAGE="${MIN_COVERAGE:-85}"

swift test --force-resolved-versions --enable-code-coverage "$@"
# Where the tests ran differs by toolchain: Xcode 26 builds one
# LindenPackageTests bundle, the newer build system a LindenCoreTests one,
# in another folder. Ask SwiftPM rather than guessing.
CODECOV="$(dirname "$(swift test --force-resolved-versions --show-codecov-path)")"
PROFILE="$CODECOV/default.profdata"
BUNDLE="$(find "$(dirname "$CODECOV")" -maxdepth 1 -name '*Tests.xctest' | head -n 1)"
[[ -n "$BUNDLE" && -f "$PROFILE" ]] || { echo "coverage: no test bundle or profile under $(dirname "$CODECOV")" >&2; exit 1; }
TESTS="$BUNDLE/Contents/MacOS/$(basename "$BUNDLE" .xctest)"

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
