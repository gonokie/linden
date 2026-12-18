#!/usr/bin/env python3
# Linden — open-source file organizer for macOS
# Copyright (C) 2026 Linden contributors
# SPDX-License-Identifier: GPL-3.0-or-later
"""MLX model compatibility and baseline benchmark for Linden (#61).

Verifies each candidate checkpoint on Apple Silicon before committing to LoRA:
  - Model loading in mlx-lm
  - Chat-template compatibility and enable_thinking=False -> 0 thinking tokens
  - Valid structured JSON rate (%)
  - Choose / confirm / new-folder accuracy and hallucinated folder rate (%)
  - Median & P95 inference latency (seconds) and peak MLX memory (MB)
"""

from __future__ import annotations

import argparse
import gc
import json
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import mlx.core as mx  # noqa: E402
from mlx_lm import generate, load  # noqa: E402
from mlx_lm.sample_utils import make_sampler  # noqa: E402

import generate_dataset as gen  # noqa: E402
from synthetic_domains import DOCUMENT_KINDS  # noqa: E402

SCHEMA_HINTS = {
    "choose": (
        "\n\nRespond ONLY with a single JSON object (no markdown, no explanation) with keys: "
        '"fileIs" (short string), '
        f'"kind" (one of: {", ".join(json.dumps(k) for k in DOCUMENT_KINDS)}), '
        '"folder" (either an exact existing folder name from the list above, or "none of these").'
    ),
    "confirm": (
        "\n\nRespond ONLY with a single JSON object (no markdown, no explanation) with keys: "
        '"folderTopic" (short string), "fileTopic" (short string), '
        '"fit" ("fitsTheFolder" or "belongsSomewhereElse").'
    ),
    "new_folder": (
        "\n\nRespond ONLY with a single JSON object (no markdown, no explanation) with keys: "
        '"fileIs" (short string), "folder" (1-3 words Title Case, no slashes or dots), '
        '"confidence" ("low", "medium", or "high"), "reason" (short string).'
    ),
}


def strip_fence(text: str) -> str:
    cleaned = text.strip()
    if cleaned.startswith("```"):
        lines = cleaned.splitlines()
        if lines:
            lines = lines[1:]
        if lines and lines[-1].strip() == "```":
            lines = lines[:-1]
        cleaned = "\n".join(lines).strip()
    return cleaned


def build_prompt(tokenizer, messages: list[dict[str, str]]) -> tuple[str, bool]:
    """Applies the chat template with enable_thinking=False when supported."""
    try:
        prompt = tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
            enable_thinking=False,
        )
        return prompt, True
    except TypeError:
        prompt = tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
        )
        return prompt, False


def evaluate_model(model_id: str, records: list[dict[str, object]], max_tokens: int = 160) -> dict[str, object]:
    print(f"\n=== Benchmarking {model_id} ({len(records)} examples) ===", flush=True)
    mx.reset_peak_memory()
    t_load = time.perf_counter()
    try:
        model, tokenizer = load(model_id)
    except Exception as exc:
        print(f"  LOAD FAILED: {type(exc).__name__}: {exc}", flush=True)
        return {"model_id": model_id, "loaded": False, "error": f"{type(exc).__name__}: {exc}"}
    load_sec = time.perf_counter() - t_load
    print(f"  Loaded in {load_sec:.1f}s", flush=True)

    sampler = make_sampler(temp=0.0)
    latencies: list[float] = []
    valid_json = 0
    thinking_hits = 0
    choose_total = 0
    choose_correct = 0
    hallucinated_folder = 0
    confirm_total = 0
    confirm_correct = 0
    new_total = 0
    new_valid = 0
    used_disable_thinking = False
    sample_failures: list[str] = []

    warm_msgs = records[0]["messages"][:2]
    assert isinstance(warm_msgs, list)
    warm_prompt, used_disable_thinking = build_prompt(tokenizer, warm_msgs)
    _ = generate(model, tokenizer, prompt=warm_prompt, max_tokens=16, sampler=sampler, verbose=False)

    for idx, rec in enumerate(records):
        task = str(rec["task"])
        orig_msgs = rec["messages"]
        assert isinstance(orig_msgs, list)
        expected = json.loads(orig_msgs[2]["content"])
        msgs = [
            {"role": "system", "content": orig_msgs[0]["content"] + SCHEMA_HINTS[task]},
            {"role": "user", "content": orig_msgs[1]["content"]},
        ]
        prompt, _ = build_prompt(tokenizer, msgs)

        t0 = time.perf_counter()
        raw = generate(model, tokenizer, prompt=prompt, max_tokens=max_tokens, sampler=sampler, verbose=False)
        latencies.append(time.perf_counter() - t0)

        if "<think>" in raw or "</think>" in raw:
            thinking_hits += 1

        parsed = None
        try:
            parsed = json.loads(strip_fence(raw))
            if isinstance(parsed, dict):
                valid_json += 1
        except Exception:
            if len(sample_failures) < 3:
                sample_failures.append(f"[{task}] invalid JSON: {raw[:140]!r}")

        if task == "choose":
            choose_total += 1
            if isinstance(parsed, dict) and isinstance(parsed.get("folder"), str):
                picked = parsed["folder"]
                offered = [
                    line[2:].split(":", 1)[0]
                    for line in orig_msgs[1]["content"].splitlines()
                    if line.startswith("- ") and ":" in line
                ]
                if picked != gen.NONE_OF_THESE and picked not in offered:
                    hallucinated_folder += 1
                if picked == expected["folder"]:
                    choose_correct += 1
                elif len(sample_failures) < 3:
                    sample_failures.append(f"[choose] picked={picked!r} expected={expected['folder']!r}")
        elif task == "confirm":
            confirm_total += 1
            if isinstance(parsed, dict) and parsed.get("fit") == expected["fit"]:
                confirm_correct += 1
        elif task == "new_folder":
            new_total += 1
            if isinstance(parsed, dict) and isinstance(parsed.get("folder"), str):
                folder = parsed["folder"].strip()
                safe = (
                    bool(folder)
                    and "/" not in folder
                    and "\\" not in folder
                    and ".." not in folder
                    and 1 <= len(folder.split()) <= 3
                )
                if safe:
                    new_valid += 1
                else:
                    hallucinated_folder += 1

        if (idx + 1) % 15 == 0:
            print(f"  progress {idx + 1}/{len(records)} (median {statistics.median(latencies):.2f}s)", flush=True)

    peak_mb = mx.get_peak_memory() / (1024 * 1024)
    latencies_sorted = sorted(latencies)
    p95 = latencies_sorted[min(len(latencies_sorted) - 1, int(0.95 * len(latencies_sorted)))]
    result = {
        "model_id": model_id,
        "loaded": True,
        "load_sec": round(load_sec, 2),
        "disable_thinking_arg": used_disable_thinking,
        "thinking_hits": thinking_hits,
        "total": len(records),
        "valid_json_pct": round(100.0 * valid_json / len(records), 1),
        "choose_acc_pct": round(100.0 * choose_correct / max(1, choose_total), 1),
        "confirm_acc_pct": round(100.0 * confirm_correct / max(1, confirm_total), 1),
        "new_folder_safe_pct": round(100.0 * new_valid / max(1, new_total), 1),
        "hallucinated_pct": round(100.0 * hallucinated_folder / max(1, choose_total + new_total), 1),
        "median_sec": round(statistics.median(latencies), 3),
        "p95_sec": round(p95, 3),
        "peak_mem_mb": round(peak_mb, 1),
        "sample_failures": sample_failures,
    }
    print(f"  RESULT: {json.dumps(result)}", flush=True)

    del model, tokenizer
    gc.collect()
    mx.clear_cache()
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description="Benchmark candidate MLX models on Linden's synthetic tasks.")
    parser.add_argument("--models", nargs="+", required=True, help="Hugging Face or local MLX model paths.")
    parser.add_argument("--count", type=int, default=45, help="Held-out synthetic example count.")
    parser.add_argument("--seed", type=int, default=999, help="Random seed (kept distinct from training seed 42).")
    parser.add_argument("--out", type=Path, default=None, help="Optional JSON path to save results.")
    args = parser.parse_args()

    records = gen.build_dataset(count=args.count, seed=args.seed)
    results = [evaluate_model(m, records) for m in args.models]
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
        print(f"\nSaved benchmark results to {args.out}", flush=True)


if __name__ == "__main__":
    main()
