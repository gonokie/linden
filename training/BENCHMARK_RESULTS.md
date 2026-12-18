# MLX Local Model Benchmark Results (#61)

**Hardware & OS:** Apple M3 Max, 36 GB unified memory, macOS 27.0.1 (Build 26A434)  
**Runtime:** `mlx 0.33.0`, `mlx-lm 0.32.2`, `transformers 5.27.1`, `temp=0.0`, `enable_thinking=False`  
**Date:** 2026-12-18

---

## 1. Compatibility & Held-Out Synthetic Baseline (`training/benchmark_mlx.py`)

45 held-out purely synthetic examples (`seed=999`, zero overlap with training `seed=42` or `EvalFixture.swift`), covering `choose`, `confirm`, and `new_folder`:

| Model (4-bit MLX) | License | Valid JSON | Thinking hits | Choose acc | Confirm acc | New folder safe | Hallucinated paths | Median / P95 | Peak MLX RAM |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `mlx-community/gemma-4-e4b-it-4bit` | Apache-2.0 | **100.0%** | **0** | **75.0%** | **93.3%** | **100.0%** | **0.0%** | 0.691s / 0.987s | 4.87 GB |
| `mlx-community/gemma-4-e2b-it-4bit` | Apache-2.0 | **100.0%** | **0** | 60.0% | 73.3% | **100.0%** | 3.3% | **0.354s / 0.472s** | 3.32 GB |
| **`mlx-community/Qwen3.5-4B-MLX-4bit`** | Apache-2.0 | **100.0%** | **0** | **75.0%** | 80.0% | **100.0%** | **0.0%** | 0.804s / 0.958s | 3.35 GB |
| `mlx-community/Ministral-3-3B-Instruct-2512-4bit` | Apache-2.0 | 97.8% | **0** | 45.0% | 60.0% | **100.0%** | **0.0%** | 0.710s / 1.119s | 2.71 GB |
| `mlx-community/Qwen2.5-3B-Instruct-4bit` | Apache-2.0 | **100.0%** | **0** | 50.0% | 46.7% | **100.0%** | 6.7% | 0.663s / 1.022s | 2.58 GB |
| **`mlx-community/Qwen3-4B-Instruct-2507-4bit`** | Apache-2.0 | **100.0%** | **0** | 65.0% | **86.7%** | **100.0%** | 3.3% | 0.753s / **0.905s** | 2.95 GB |
| **`ibm-granite/granite-4.2-3b-q4-mlx`** | Apache-2.0 | 97.8% | 1 | 70.0% | 66.7% | 90.0% | **0.0%** | 0.744s / 1.035s | **2.75 GB** |
| `mlx-community/Phi-4-mini-instruct-4bit` | MIT | 97.8% | 0 | 55.0% | 46.7% | 100.0% | 6.7% | 0.718s / 0.931s | 2.85 GB |
| `mlx-community/SmolLM3-3B-4bit` | Apache-2.0 | 93.3% | 0 | 0.0% | 60.0% | 90.0% | 0.0% | **0.552s** / 0.865s | **2.44 GB** |

### Screening conclusions
- **`SmolLM3-3B-4bit` eliminated:** entered token repetition loops on `choose` (`0.0%` accuracy).
- **`Phi-4-mini-instruct-4bit` eliminated:** low accuracy (`55.0%` choose, `46.7%` confirm) and returned filenames as folder names (`6.7%` hallucinated paths).
- **`Qwen3.5-4B-MLX-4bit`, `Qwen3-4B-Instruct-2507-4bit`, and `granite-4.2-3b-q4-mlx`** advanced to Linden's full end-to-end `SuggestionEval`.

---

## 2. Full End-to-End `SuggestionEval` (`downloads`, `categories`, `edgeCases`)

All 28 unseen files across `EvalFixture.items` (17), `EvalFixture.categoryItems` (6), and `EvalFixture.edgeItems` (5), executed through Linden's full `SuggestionEngine` pipeline (`scripts/eval.sh` + `training/serve_mlx_eval.py`):

| Backend | Downloads (17) | Categories (6) | Edge Cases (5) | Total (28) | Wrong-High | Forbidden | Thinking hits | Median / P95 | Total Time | Peak MLX RAM |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **Apple Intelligence** (macOS 27.0.1) | **17/17** | **6/6** | **5/5** | **28/28 (100%)** | **0** | **0** | N/A | ~2.2s | 89.6s | OS managed |
| **`gemma-4-e2b-it-4bit` (base)** | **17/17** | **6/6** | **5/5** | **28/28 (100%)** | **0** | **0** | **0** | **0.324s / 0.433s** | **16.5s** | 3.35 GB |
| **`gemma-4-e4b-it-4bit` (base)** | 16/17 | **6/6** | **5/5** | 27/28 (96.4%) | **0** | **0** | **0** | 0.692s / 0.878s | 28.5s | 4.77 GB |
| **`Qwen3.5-4B-MLX-4bit` (base)** | **17/17** | 5/6 | **5/5** | 27/28 (96.4%) | **0** | **0** | **0** | 0.874s / 1.169s | 35.1s | 3.35 GB |
| **`Ministral-3-3B-Instruct-2512-4bit` (base)** | 16/17 | **6/6** | 4/5 | 26/28 (92.9%) | **0** | **0** | **0** | 0.718s / 0.896s | 29.8s | **2.64 GB** |
| **`Qwen3-4B-Instruct-2507-4bit` (base)** | 16/17 | 4/6 | **5/5** | 25/28 (89.3%) | **0** | **0** | **0** | 0.799s / 1.059s | 36.7s | 2.97 GB |
| `gemma-4-e2b-it-4bit` + LoRA v2 (80 iters, raw) | **17/17** | 4/6 | 3/5 | 24/28 (85.7%) | **0** | **0** | **0** | **0.439s / 0.792s** | **21.4s** | 3.37 GB |
| `Qwen2.5-3B-Instruct-4bit` (base) | 16/17 | 4/6 | 2/5 | 22/28 (78.6%) | 1 | **0** | **0** | 0.641s / 0.845s | 33.9s | 2.42 GB |
| `Qwen3-4B-Instruct-2507-4bit` + LoRA (300 iters) | 16/17 | 4/6 | 2/5 | 22/28 (78.6%) | **0** | **0** | 40* | 0.810s / **0.973s** | 34.6s | 3.67 GB |
| `ibm-granite/granite-4.2-3b-q4-mlx` (base) | 15/17 | 3/6 | 2/5 | 20/28 (71.4%) | 1 | **0** | **0** | 0.820s / 1.032s | **30.0s** | **2.76 GB** |

*\*`qwen3-4b-lora` emitted an empty `<think>\n\n</think>` wrapper (0 reasoning tokens) before valid JSON because `mlx_lm.tuner.datasets.ChatDataset` invokes `apply_chat_template` without `enable_thinking=False`.*

---

## 2b. Compact `<2B` MLX Models (8 GB `lightweight` Tier Candidates)

All three Apache-2.0 `<2B` MLX 4-bit checkpoints on the same 28-file `SuggestionEval` (`enable_thinking=False`, `0` thinking tokens across all three):

| Backend (<2B, 4-bit MLX) | Downloads (17) | Categories (6) | Edge Cases (5) | Total (28) | Wrong-High | Forbidden | Median / P95 | Peak MLX RAM |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **`Qwen3-1.7B-4bit` (base)** | 14/17 | **5/6** | **4/5** | **23/28 (82.1%)** | 3 | 1 | **0.373s / 0.446s** | 1.74 GB |
| **`Qwen2.5-1.5B-Instruct-4bit` (base)** | **15/17** | 4/6 | 3/5 | 22/28 (78.6%) | 1 | **0** | 0.379s / 0.457s | **1.70 GB** |
| `Qwen2.5-1.5B-Instruct-4bit` + LoRA v2 (100 iters, raw) | **16/17** | 2/6 | 2/5 | 20/28 (71.4%) | **0** | **0** | 0.411s / 0.484s | 2.13 GB |
| `Qwen3.5-2B-MLX-4bit` (base) | 7/17 | **5/6** | **4/5** | 16/28 (57.1%) | 10 | 1 | 0.389s / 0.476s | 1.98 GB |

---

## 3. v2 LoRA Fine-Tuning (`training/train_lora.py`, `enable_thinking=False` Fix)

Fixing `ChatDataset` to build `(prefix_text, prefix_text + assistant + eos)` with `enable_thinking=False` eliminated the empty `<think>\n\n</think>` leak (`0` thinking hits across all runs). Combined with light regularization (80 iters, `lr 1.5e-5`) and expanded synthetic domains (3-12 folder shortlists, sibling course codes, disk images, security keys, data archives, CV vs job-posting/interview hard negatives):

| Backend | Downloads (17) | Categories (6) | Edge Cases (5) | Total (28) | Wrong-High | Forbidden | Thinking hits | Median / P95 | Peak MLX RAM |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `Qwen3-4B-Instruct-2507-4bit` + LoRA v1 (300 iters, overfit) | 16/17 | 4/6 | 2/5 | 22/28 (78.6%) | 0 | 0 | 40* | 0.810s / 0.973s | 3.67 GB |
| **`Qwen3-4B-Instruct-2507-4bit` + LoRA v2 (80 iters, raw)** | **16/17** | 4/6 | **5/5** | **25/28 (89.3%)** | **0** | **0** | **0** | **0.893s / 1.149s** | 3.67 GB |
| `Qwen3-4B-Instruct-2507-4bit` + LoRA v2 (80 iters, +hint) | 15/17 | **5/6** | **5/5** | **25/28 (89.3%)** | 1 | **0** | **0** | 1.001s / 1.308s | 3.55 GB |

### Real-World Stress Test (Read-Only Single Batch: 31 Files, 65 Existing Subfolders)

Aggregate metrics from a read-only dry-run batch against a realistic 65-subfolder directory (no personal files modified or stored):

| Backend | Batch Time | Valid Suggestions / Skipped | `malformedJSON` Skips | Thinking hits | Median / P95 | Peak MLX RAM |
|---|---:|---:|---:|---:|---:|---:|
| Apple Intelligence | 181.0s | **31 / 0** | 0 | N/A | ~3.5s | OS managed |
| **`gemma-4-e4b-it-4bit` (base, +hint)** | 122.6s | **31 / 0** | **0 (0.0%)** | **0** | **0.832s / 1.700s** | 4.89 GB |
| **`Ministral-3-3B-Instruct-2512-4bit` (base, +hint)** | 130.0s | **31 / 0** | **0 (0.0%)** | **0** | 1.252s / 1.851s | **2.84 GB** |
| **`gemma-4-e2b-it-4bit` (base, +hint)** | **88.7s** | **31 / 0** | **0 (0.0%)** | **0** | **0.480s / 0.761s** | 3.36 GB |
| `gemma-4-e2b-it-4bit` + LoRA v2 (80 iters, raw) | 95.6s | 26 / 5 | 5 (16.1%) | **0** | **0.439s / 0.792s** | 3.37 GB |
| `Qwen3.5-4B-MLX-4bit` (base, prompt-only JSON) | 138.1s | 24 / 7 | 7 (22.6%) | **0** | 1.848s / 2.610s | 3.98 GB |
| **`Qwen3-4B-Instruct-2507-4bit` + LoRA v2 (raw, no hint)** | 161.7s | **31 / 0** | **0 (0.0%)** | **0** | 1.475s / 2.570s | 3.58 GB |

---

## 4. Engineering Findings from Fine-Tuning Experiments

1. **MLX training throughput difference between architectures:**
   - `Qwen3.5-4B-MLX-4bit` uses recurrent Gated DeltaNet layers. Under `mlx_lm.lora` with `--grad-checkpoint` it trained at ~5 assistant tok/s (~14s/step), and without `--grad-checkpoint` at `batch_size=4` it hit Metal OOM even on 36 GB unified memory. Inference speed, however, is fast (`0.874s` median / `1.169s` P95) with `0` thinking tokens when `enable_thinking=False` is passed.
   - `Qwen3-4B-Instruct-2507-4bit` (standard GQA Transformer) trained ~7x faster (`35` assistant tok/s, 300 iterations in 16.7 min, test loss `0.095` / ppl `1.100`).
2. **LoRA overfitting lesson (300 iters on 25 fixed domains):**
   - `qwen3-4b-lora` learned 100% native JSON output with **zero schema hint** and fixed a real job-description vs CV misclassification (`0000314873.pdf -> Job Applications`), **but** 300 iterations on 25 fixed folder names overfit exact domain vocabulary, causing unseen broad category folders (`Travel`, `Home Renovation`) to fall back to `"none of these"` (`Edge Cases` dropped from 5/5 to 2/5).
   - Future LoRA runs should use fewer steps (50-100 iters), lower learning rate, broader randomized folder-name synonyms, and a chat-template path that passes `enable_thinking=False` during training.
3. **`mlx_lm.server` lacks `response_format: json_schema` enforcement:**
   - Untuned base models rely on schema hints (or grammar-constrained decoding in `mlx-swift` / `llama.cpp`) to emit Linden's exact JSON keys (`fileIs`, `kind`, `folder`, `fit`).

---

## 5. Evidence-Based Tier Winners (Synced to `ModelProfile.swift`)

- **`enhanced` (20-31 GB Macs): `mlx-community/gemma-4-e4b-it-4bit`** (Apache-2.0, `benchmarked`) — **27/28 (96.4%)** on `SuggestionEval`, **93.3% confirm accuracy** (highest of all 12 models), `0` wrong-but-high, `0` forbidden, `0` thinking tokens, **31/31 (`0` skips)** in **122.6s** on the 65-folder real-world batch (`0.832s` median / `1.700s` P95, `4.89 GB` peak RAM).
- **`balanced` (12-19 GB Macs): `mlx-community/Ministral-3-3B-Instruct-2512-4bit`** (Apache-2.0, `benchmarked`) — **26/28 (92.9%)** on `SuggestionEval` (`6/6` categories, `0` wrong-but-high, `0` forbidden, `0` thinking tokens), **31/31 (`0` skips)** in **130.0s** on the 65-folder stress test (`1.252s` median / `1.851s` P95), and only **`2.64-2.84 GB`** peak RAM (2 GB leaner than Gemma 4 E4B).
- **`lightweight` (<12 GB / 8 GB Macs): `mlx-community/Qwen2.5-1.5B-Instruct-4bit`** (Apache-2.0, `experimental`) — **`1.70 GB`** peak RAM, **`0.379s`** median, `0` forbidden picks (`22/28`), pending further broad-category LoRA tuning or 8 GB Mac validation. (`gemma-4-e2b-it-4bit` hit `28/28` in `0.324s`, but takes `3.35 GB` RAM in multimodal form.)
- **`advanced` (32+ GB Macs): `lmstudio-community/gemma-4-E4B-it-MLX-8bit`** (Apache-2.0, `experimental` until separately benchmarked).
- **Best pure raw-JSON fine-tune (no schema hints):** `Qwen3-4B-Instruct-2507-4bit` + LoRA v2 (`25/28`, `31/31` raw JSON on 65 folders).
- **`Granite 4.2-3B` does not justify fine-tuning at this stage:** `20/28` (71.4%), `0/2` prompt resistance, `1` wrong-but-high.
