# MLX Local Model Benchmark Results (#61)

**Hardware & OS:** Apple M3 Max, 36 GB unified memory, macOS 27.0.1 (Build 26A434)  
**Runtime:** `mlx 0.33.0`, `mlx-lm 0.32.2`, `transformers 5.27.1`, `temp=0.0`, `enable_thinking=False`  
**Date:** 2026-12-18

---

## 1. Compatibility & Held-Out Synthetic Baseline (`training/benchmark_mlx.py`)

45 held-out purely synthetic examples (`seed=999`, zero overlap with training `seed=42` or `EvalFixture.swift`), covering `choose`, `confirm`, and `new_folder`:

| Model (4-bit MLX) | License | Valid JSON | Thinking hits | Choose acc | Confirm acc | New folder safe | Hallucinated paths | Median / P95 | Peak MLX RAM |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **`mlx-community/Qwen3.5-4B-MLX-4bit`** | Apache-2.0 | **100.0%** | **0** | **75.0%** | 80.0% | **100.0%** | **0.0%** | 0.804s / 0.958s | 3.35 GB |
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
| **`Qwen3.5-4B-MLX-4bit` (base)** | **17/17** | **5/6** | **5/5** | **27/28 (96.4%)** | **0** | **0** | **0** | 0.874s / 1.169s | 35.1s | 3.35 GB |
| **`Qwen3-4B-Instruct-2507-4bit` (base)** | 16/17 | 4/6 | **5/5** | 25/28 (89.3%) | **0** | **0** | **0** | **0.799s** / 1.059s | 36.7s | 2.97 GB |
| `Qwen3-4B-Instruct-2507-4bit` + LoRA (300 iters) | 16/17 | 4/6 | 2/5 | 22/28 (78.6%) | **0** | **0** | 40* | 0.810s / **0.973s** | 34.6s | 3.67 GB |
| `ibm-granite/granite-4.2-3b-q4-mlx` (base) | 15/17 | 3/6 | 2/5 | 20/28 (71.4%) | 1 | **0** | **0** | 0.820s / 1.032s | **30.0s** | **2.76 GB** |

*\*`qwen3-4b-lora` emitted an empty `<think>\n\n</think>` wrapper (0 reasoning tokens) before valid JSON because `mlx_lm.tuner.datasets.ChatDataset` invokes `apply_chat_template` without `enable_thinking=False`.*

---

## 3. Engineering Findings from Fine-Tuning Experiments

1. **MLX training throughput difference between architectures:**
   - `Qwen3.5-4B-MLX-4bit` uses recurrent Gated DeltaNet layers. Under `mlx_lm.lora` with `--grad-checkpoint` it trained at ~5 assistant tok/s (~14s/step), and without `--grad-checkpoint` at `batch_size=4` it hit Metal OOM even on 36 GB unified memory. Inference speed, however, is fast (`0.874s` median / `1.169s` P95) with `0` thinking tokens when `enable_thinking=False` is passed.
   - `Qwen3-4B-Instruct-2507-4bit` (standard GQA Transformer) trained ~7x faster (`35` assistant tok/s, 300 iterations in 16.7 min, test loss `0.095` / ppl `1.100`).
2. **LoRA overfitting lesson (300 iters on 25 fixed domains):**
   - `qwen3-4b-lora` learned 100% native JSON output with **zero schema hint** and fixed a real job-description vs CV misclassification (`0000314873.pdf -> Job Applications`), **but** 300 iterations on 25 fixed folder names overfit exact domain vocabulary, causing unseen broad category folders (`Travel`, `Home Renovation`) to fall back to `"none of these"` (`Edge Cases` dropped from 5/5 to 2/5).
   - Future LoRA runs should use fewer steps (50-100 iters), lower learning rate, broader randomized folder-name synonyms, and a chat-template path that passes `enable_thinking=False` during training.
3. **`mlx_lm.server` lacks `response_format: json_schema` enforcement:**
   - Untuned base models rely on schema hints (or grammar-constrained decoding in `mlx-swift` / `llama.cpp`) to emit Linden's exact JSON keys (`fileIs`, `kind`, `folder`, `fit`).

---

## 4. Evidence-Based Recommendation

- **Recommended primary candidate:** **`Qwen3.5-4B-MLX-4bit`** (Apache-2.0). Even without fine-tuning, it scored **27/28 (96.4%)** on `SuggestionEval` (matching Apple Intelligence on `downloads` 17/17 and `edgeCases` 5/5), with **0 wrong-but-high**, **0 forbidden picks**, **0 thinking tokens**, **0.874s median / 1.169s P95** latency (meeting the `<1s` median and `<2s` P95 targets), and **2.6x faster** total runtime than Apple Intelligence (`35.1s` vs `89.6s`).
- **Secondary / lower-RAM candidate:** **`Qwen3-4B-Instruct-2507-4bit`** (Apache-2.0, 25/28, 2.97 GB peak RAM, 0.799s median, fast MLX LoRA training).
- **`Granite 4.2-3B` does not justify fine-tuning at this stage:** despite the lowest RAM (2.76 GB), its baseline scored 20/28 (71.4%), failed both prompt-resistance items (`0/2`), and produced 1 wrong-but-high answer.
- **Next measurements needed before shipping in-app (Phase 2 of #61):**
  - Measure `Qwen3.5-4B` and a compact `<2B` candidate on an 8 GB Mac.
  - Evaluate grammar-constrained JSON decoding in the chosen in-app runtime (`mlx-swift` vs `llama.cpp`).
