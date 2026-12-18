#!/usr/bin/env bash
# Runs the live suggestion eval suite against Apple Intelligence or a loopback
# local model server (Ollama, LM Studio, or mlx_lm.server).
#
# Usage:
#   scripts/eval.sh [runs]
#   scripts/eval.sh --backend ollama --model qwen2.5:3b [runs]
#   scripts/eval.sh --backend mlx --model linden-3b-4bit --url http://127.0.0.1:8080 [runs]
set -euo pipefail
cd "$(dirname "$0")/.."

backend="${LINDEN_EVAL_BACKEND:-apple}"
model="${LINDEN_EVAL_MODEL:-}"
url="${LINDEN_EVAL_URL:-}"
runs="1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backend) backend="${2:?missing value for --backend}"; shift 2 ;;
    --model)   model="${2:?missing value for --model}"; shift 2 ;;
    --url)     url="${2:?missing value for --url}"; shift 2 ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      runs="$1"
      shift
      ;;
  esac
done

echo "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), backend: $backend${model:+, model: $model}, runs: $runs"
for ((i = 1; i <= runs; i++)); do
  echo "--- Run $i/$runs ---"
  LINDEN_LIVE_MODEL_TESTS=1 \
  LINDEN_EVAL_BACKEND="$backend" \
  LINDEN_EVAL_MODEL="$model" \
  LINDEN_EVAL_URL="$url" \
    swift test --filter SuggestionEval
done
