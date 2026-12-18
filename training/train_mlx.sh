#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# Copyright (C) 2026 Linden contributors
# SPDX-License-Identifier: GPL-3.0-or-later
#
# End-to-end synthetic dataset generation, MLX LoRA fine-tuning, fusion, and
# 4-bit quantization for Linden's optional small file-sorting model (#61).
#
# Usage:
#   training/train_mlx.sh [base_model] [example_count]
# Example:
#   training/train_mlx.sh Qwen/Qwen2.5-3B-Instruct 3000
set -euo pipefail
cd "$(dirname "$0")/.."

BASE_MODEL="${1:-Qwen/Qwen2.5-3B-Instruct}"
COUNT="${2:-3000}"
DATA_DIR="training/data"
ADAPTER_DIR="training/adapters"
FUSED_DIR="training/output/fused"
QUANT_DIR="training/output/linden-4bit"

if ! command -v mlx_lm.lora >/dev/null 2>&1; then
  echo "error: mlx_lm.lora not found. Create a venv and run:" >&2
  echo "  python3 -m venv training/.venv && source training/.venv/bin/activate && pip install -r training/requirements.txt" >&2
  exit 1
fi

echo "==> 1/5 Verifying dataset generator tests"
python3 -m unittest discover -s training/tests -v

echo "==> 2/5 Generating $COUNT synthetic chat examples (seed 42)"
python3 training/generate_dataset.py --out "$DATA_DIR" --count "$COUNT" --seed 42

echo "==> 3/5 Running MLX LoRA fine-tuning on $BASE_MODEL (enable_thinking=False)"
rm -rf "$ADAPTER_DIR" "$FUSED_DIR" "$QUANT_DIR"
python3 training/train_lora.py \
  --config training/lora_config.yaml \
  --model "$BASE_MODEL" \
  --data "$DATA_DIR" \
  --adapter-path "$ADAPTER_DIR" \
  --train \
  --test

echo "==> 4/5 Fusing LoRA adapters and quantizing to 4-bit"
mlx_lm.fuse \
  --model "$BASE_MODEL" \
  --adapter-path "$ADAPTER_DIR" \
  --save-path "$FUSED_DIR" \
  --de-quantize

mlx_lm.convert \
  --hf-path "$FUSED_DIR" \
  --mlx-path "$QUANT_DIR" \
  -q \
  --q-bits 4 \
  --q-group-size 64

echo "==> 5/5 Recording SHA-256 checksums for quantized artifacts"
(cd "$QUANT_DIR" && find . -maxdepth 2 -type f ! -name SHA256SUMS.txt | sort | xargs shasum -a 256 > SHA256SUMS.txt)

echo ""
echo "Done. Quantized model saved to: $QUANT_DIR"
echo "Serve it on loopback and run Linden's live eval suite:"
echo "  mlx_lm.server --model $QUANT_DIR --host 127.0.0.1 --port 8080"
echo "  scripts/eval.sh --backend mlx --model $QUANT_DIR --url http://127.0.0.1:8080 3"
