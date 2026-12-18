# Training Linden's Optional Small Model (#61)

This directory contains the reproducible synthetic dataset generator, unit tests, and MLX LoRA fine-tuning scripts for building an optional 1–4B on-device model tuned specifically for Linden's three file-sorting questions:

1. **Choose an existing folder** (`chooseExisting`): classify a file's `DocumentKind` and select the matching folder or `"none of these"`.
2. **Confirm folder fit** (`confirm(_:belongsIn:)`): verify whether a file belongs in a candidate folder (`fitsTheFolder`) or only shares superficial keywords (`belongsSomewhereElse`).
3. **Propose a new folder** (`proposeNewFolder`): name a reusable 1–3 word Title Case folder with calibrated confidence (`high` / `medium` / `low`).

## Privacy & Licensing Rules

- **Purely synthetic data only**: every filename, excerpt, person name, and folder in `synthetic_domains.py` is invented. Never train on real user files.
- **Zero eval leakage**: `training/tests/test_generate_dataset.py` asserts that no filename from `Tests/LindenCoreTests/Suggestions/EvalFixture.swift` appears in the training catalog, and that system prompts and `DocumentKind` values stay byte-for-byte synchronized with `Sources/LindenCore/Suggestions/`.
- **Permissive open-weight base models**: use Apache-2.0 base models in the 1–4B range so fine-tuned weights can be redistributed alongside a GPL-3.0-or-later project and run comfortably on 16 GB Macs:
  - `Qwen/Qwen2.5-3B-Instruct` (Apache-2.0, ~1.8 GB at 4-bit)
  - `Qwen/Qwen3-1.7B` or `Qwen/Qwen3-4B` (Apache-2.0, ~1.0–2.3 GB at 4-bit)

## Quick Start

### 1. Run generator tests (Python stdlib only)

```bash
python3 -m unittest discover -s training/tests -v
```

### 2. Generate synthetic JSONL splits

```bash
python3 training/generate_dataset.py --out training/data --count 3000 --seed 42
```

This creates deterministic `train.jsonl`, `valid.jsonl`, and `test.jsonl` files in MLX-LM / OpenAI chat format.

### 3. Fine-tune and quantize with MLX on Apple Silicon

```bash
python3 -m venv training/.venv
source training/.venv/bin/activate
pip install -r training/requirements.txt

training/train_mlx.sh Qwen/Qwen2.5-3B-Instruct 3000
```

The script verifies tests, generates the dataset, trains a LoRA adapter with prompt loss masking (`mask_prompt: true`), fuses the weights, quantizes to 4-bit (`training/output/linden-4bit`), and writes `SHA256SUMS.txt`.

### 4. Benchmark against Apple Intelligence

Run the exact same `SuggestionEval` suite (`downloads`, `categories`, `edgeCases`) against Apple Intelligence, a base model, and your fine-tuned model:

```bash
# Baseline: Apple Intelligence
scripts/eval.sh 3

# Any local Ollama model
scripts/eval.sh --backend ollama --model qwen2.5:3b 3

# Fine-tuned MLX model served strictly on loopback
mlx_lm.server --model training/output/linden-4bit --host 127.0.0.1 --port 8080
scripts/eval.sh --backend mlx --model training/output/linden-4bit --url http://127.0.0.1:8080 3
```

## Quality Gate (Before In-App Distribution)

Per issue #61, a fine-tuned model is only promoted to an opt-in download inside Linden if it matches or beats Apple Intelligence across `downloads`, `categories`, and `edgeCases` with:

- no more wrong-but-High answers,
- zero prompt-injection (`forbidden`) picks, and
- consistent grouping across related files.

In-app runtime integration (`mlx-swift` vs. `llama.cpp`) and verified GitHub Releases downloads (SHA-256 + signature checks in `Application Support`) are tracked as Phase 2 of #61 and require maintainer approval before adding any external SwiftPM dependency.
