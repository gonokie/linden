#!/usr/bin/env python3
# Linden — open-source file organizer for macOS
# Copyright (C) 2026 Linden contributors
# SPDX-License-Identifier: GPL-3.0-or-later
"""MLX LoRA trainer wrapper that enforces enable_thinking=False during training.

`mlx_lm.tuner.datasets.ChatDataset` calls `apply_chat_template` without
`enable_thinking=False`, which causes Qwen3 / Qwen3.5 fine-tunes to learn an
empty `<think>\\n\\n</think>` prefix before JSON. This wrapper injects
`enable_thinking=False` into both the full-sequence and prompt-masking calls
when the tokenizer supports it, so assistant loss is computed strictly on the
raw JSON response.
"""

from __future__ import annotations

import functools
import sys

from mlx_lm import lora as mlx_lora
from mlx_lm.tuner import datasets as mlx_datasets


def _patch_chat_dataset_disable_thinking() -> None:
    original_process = mlx_datasets.ChatDataset.process

    @functools.wraps(original_process)
    def process_no_thinking(self, d):
        messages = d[self.chat_key]
        tools = d.get("tools", None)
        apply = self.tokenizer.apply_chat_template
        if messages and messages[-1].get("role") == "assistant":
            try:
                prefix_text = apply(
                    messages[:-1],
                    tools=tools,
                    tokenize=False,
                    add_generation_prompt=True,
                    enable_thinking=False,
                )
                full_text = apply(
                    messages,
                    tools=tools,
                    tokenize=False,
                    enable_thinking=False,
                )
            except TypeError:
                prefix_text = apply(
                    messages[:-1],
                    tools=tools,
                    tokenize=False,
                    add_generation_prompt=True,
                )
                full_text = apply(
                    messages,
                    tools=tools,
                    tokenize=False,
                )
            if full_text.startswith(prefix_text):
                suffix = full_text[len(prefix_text):]
                for tag in ("<think>\n\n</think>\n\n", "<think>\n\n</think>\n", "<think>\n\n</think>"):
                    if suffix.startswith(tag):
                        suffix = suffix[len(tag):]
                        break
                full_text = prefix_text + suffix
            else:
                eos = self.tokenizer.eos_token or ""
                full_text = prefix_text + messages[-1]["content"] + eos
            prompt_tokens = self.tokenizer.encode(prefix_text, add_special_tokens=False)
            full_tokens = self.tokenizer.encode(full_text, add_special_tokens=False)
            return (full_tokens, len(prompt_tokens) if self.mask_prompt else 0)
        return original_process(self, d)

    mlx_datasets.ChatDataset.process = process_no_thinking


def main() -> None:
    _patch_chat_dataset_disable_thinking()
    sys.exit(mlx_lora.main())


if __name__ == "__main__":
    main()
