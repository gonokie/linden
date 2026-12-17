#!/usr/bin/env bash
# Runs the live suggestion eval suite (requires Apple Intelligence).
# Usage: scripts/eval.sh [runs]
set -euo pipefail
cd "$(dirname "$0")/.."

runs="${1:-1}"
echo "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), runs: $runs"
for ((i = 1; i <= runs; i++)); do
  echo "--- Run $i/$runs ---"
  LINDEN_LIVE_MODEL_TESTS=1 swift test --filter SuggestionEval
done
