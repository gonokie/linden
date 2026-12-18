#!/usr/bin/env python3
# Linden — open-source file organizer for macOS
# Copyright (C) 2026 Linden contributors
# SPDX-License-Identifier: GPL-3.0-or-later
"""Loopback OpenAI-compatible MLX eval server for Linden SuggestionEval (#61).

Binds strictly to 127.0.0.1. Enforces enable_thinking=False in apply_chat_template,
optionally formats response_format.json_schema into a concise instruction suffix
for untuned base models, and records latency + thinking-token telemetry on exit.
"""

from __future__ import annotations

import argparse
import json
import signal
import statistics
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import mlx.core as mx
from mlx_lm import generate, load
from mlx_lm.sample_utils import make_sampler


def schema_hint_from_request(body: dict) -> str:
    rf = body.get("response_format")
    if not isinstance(rf, dict) or rf.get("type") != "json_schema":
        return ""
    schema = (rf.get("json_schema") or {}).get("schema")
    if not isinstance(schema, dict):
        return ""
    props = schema.get("properties") or {}
    parts = []
    for key, spec in props.items():
        if isinstance(spec, dict) and "enum" in spec:
            opts = ", ".join(json.dumps(v) for v in spec["enum"])
            parts.append(f'"{key}" (exact string, one of: {opts})')
        else:
            parts.append(f'"{key}" (short string)')
    return (
        "\n\nRespond ONLY with a single raw JSON object (no markdown fences, no extra text) "
        f"containing keys: {', '.join(parts)}."
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Serve an MLX model on 127.0.0.1 for Linden SuggestionEval.")
    parser.add_argument("--model", required=True, help="Hugging Face repo ID or local MLX model directory.")
    parser.add_argument("--adapter-path", default=None, help="Optional LoRA adapter directory.")
    parser.add_argument("--port", type=int, default=8089, help="Loopback port to bind on 127.0.0.1.")
    parser.add_argument("--inject-schema-hint", action="store_true", help="Format response_format.json_schema into system prompt.")
    parser.add_argument("--stats-out", type=Path, default=None, help="Optional path to write JSON telemetry on shutdown.")
    args = parser.parse_args()

    mx.reset_peak_memory()
    model, tokenizer = load(args.model, adapter_path=args.adapter_path)
    sampler = make_sampler(temp=0.0)
    model_label = args.model + (f"+{Path(args.adapter_path).name}" if args.adapter_path else "")

    stats: dict[str, object] = {
        "model": model_label,
        "inject_schema_hint": args.inject_schema_hint,
        "requests": 0,
        "thinking_hits": 0,
        "latencies_sec": [],
    }

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *msg_args) -> None:
            pass

        def _send_json(self, code: int, obj: dict) -> None:
            data = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self) -> None:
            if self.path == "/v1/models":
                self._send_json(200, {"data": [{"id": model_label}]})
            else:
                self._send_json(404, {"error": "not found"})

        def do_POST(self) -> None:
            if self.path != "/v1/chat/completions":
                self._send_json(404, {"error": "not found"})
                return
            length = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(length).decode("utf-8"))
            messages = list(body.get("messages", []))
            if args.inject_schema_hint and messages and messages[0].get("role") == "system":
                hint = schema_hint_from_request(body)
                if hint:
                    messages[0] = {"role": "system", "content": messages[0]["content"] + hint}

            try:
                prompt = tokenizer.apply_chat_template(
                    messages, tokenize=False, add_generation_prompt=True, enable_thinking=False
                )
            except TypeError:
                prompt = tokenizer.apply_chat_template(
                    messages, tokenize=False, add_generation_prompt=True
                )

            t0 = time.perf_counter()
            raw = generate(model, tokenizer, prompt=prompt, max_tokens=200, sampler=sampler, verbose=False)
            dt = time.perf_counter() - t0
            stats["requests"] = int(stats["requests"]) + 1
            latencies = stats["latencies_sec"]
            assert isinstance(latencies, list)
            latencies.append(round(dt, 3))
            if "<think>" in raw or "</think>" in raw:
                stats["thinking_hits"] = int(stats["thinking_hits"]) + 1

            content = raw
            if content.startswith("<think>\n\n</think>"):
                content = content[len("<think>\n\n</think>"):].lstrip()

            self._send_json(
                200,
                {
                    "id": f"eval-{stats['requests']}",
                    "object": "chat.completion",
                    "model": model_label,
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": content}, "finish_reason": "stop"}],
                },
            )

    server = HTTPServer(("127.0.0.1", args.port), Handler)
    print(f"READY http://127.0.0.1:{args.port} model={model_label}", flush=True)

    def _shutdown(*_sig) -> None:
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        raw_lats = stats["latencies_sec"]
        assert isinstance(raw_lats, list)
        lats = sorted(float(x) for x in raw_lats)
        summary = {
            "model": model_label,
            "inject_schema_hint": args.inject_schema_hint,
            "requests": stats["requests"],
            "thinking_hits": stats["thinking_hits"],
            "median_sec": round(statistics.median(lats), 3) if lats else 0.0,
            "p95_sec": lats[min(len(lats) - 1, int(0.95 * len(lats)))] if lats else 0.0,
            "peak_mem_mb": round(mx.get_peak_memory() / (1024 * 1024), 1),
        }
        print("STATS " + json.dumps(summary), flush=True)
        if args.stats_out:
            args.stats_out.parent.mkdir(parents=True, exist_ok=True)
            args.stats_out.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
