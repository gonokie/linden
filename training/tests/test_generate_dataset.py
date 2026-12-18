# Linden — open-source file organizer for macOS
# Copyright (C) 2026 Linden contributors
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for the synthetic training data generator (#61)."""

from __future__ import annotations

import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "training"))

import generate_dataset as gen  # noqa: E402
import synthetic_domains as sd  # noqa: E402


def _extract_swift_multiline(source: str, name: str) -> str:
    pattern = rf'public static let {re.escape(name)} = """\n(.*?)\n\s*"""'
    match = re.search(pattern, source, flags=re.DOTALL)
    assert match is not None, f"Could not find {name} in SuggestionPrompts.swift"
    raw = match.group(1)
    # Swift strips common indentation of the closing """ and joins `\` line continuations.
    lines = [line.lstrip() for line in raw.splitlines()]
    joined = ""
    for line in lines:
        if line.endswith("\\"):
            joined += line[:-1]
        else:
            joined += line
    return joined.replace(r"\(noneOfThese)", gen.NONE_OF_THESE).replace(r"\"", '"')


class GenerateDatasetTests(unittest.TestCase):
    def test_document_kinds_match_swift_source(self) -> None:
        swift = (REPO_ROOT / "Sources/LindenCore/Suggestions/DocumentKind.swift").read_text(encoding="utf-8")
        swift_kinds = tuple(re.findall(r'case \w+ = "([^"]+)"', swift))
        self.assertEqual(sd.DOCUMENT_KINDS, swift_kinds)

    def test_system_prompts_match_swift_source(self) -> None:
        swift = (REPO_ROOT / "Sources/LindenCore/Suggestions/SuggestionPrompts.swift").read_text(encoding="utf-8")
        self.assertEqual(gen.CHOOSE_INSTRUCTIONS, _extract_swift_multiline(swift, "chooseInstructions"))
        self.assertEqual(gen.NEW_FOLDER_INSTRUCTIONS, _extract_swift_multiline(swift, "newFolderInstructions"))
        self.assertEqual(gen.CONFIRM_INSTRUCTIONS, _extract_swift_multiline(swift, "confirmInstructions"))

    def test_no_eval_fixture_leakage(self) -> None:
        eval_swift = (REPO_ROOT / "Tests/LindenCoreTests/Suggestions/EvalFixture.swift").read_text(encoding="utf-8")
        eval_item_names = set(re.findall(r'Item\(name: "([^"]+)"', eval_swift))
        self.assertGreater(len(eval_item_names), 10)

        synthetic_names: set[str] = set()
        for domain in sd.DOMAINS:
            for sample_name, _ in domain.existing_samples:
                synthetic_names.add(sample_name)
            for item in domain.files:
                synthetic_names.add(item.name)
                if item.opaque_alias:
                    synthetic_names.add(item.opaque_alias)
        for fname, _, _ in sd.AMBIGUOUS_FILES:
            synthetic_names.add(fname)

        overlap = eval_item_names & synthetic_names
        self.assertEqual(overlap, set(), f"Training data leaks EvalFixture filenames: {overlap}")

    def test_deterministic_and_schema_valid(self) -> None:
        first = gen.build_dataset(count=200, seed=42)
        second = gen.build_dataset(count=200, seed=42)
        self.assertEqual(first, second)
        self.assertEqual(len(first), 200)

        tasks = {"choose": 0, "confirm": 0, "new_folder": 0}
        fits = {"fitsTheFolder": 0, "belongsSomewhereElse": 0}
        injection_seen = 0
        low_conf_seen = 0

        for record in first:
            gen.validate_example(record)
            task = str(record["task"])
            tasks[task] += 1
            messages = record["messages"]
            assert isinstance(messages, list)
            user_text = messages[1]["content"]
            # Excerpt delimiter sanitization: at most one ⟦ and one ⟧ pair.
            self.assertLessEqual(user_text.count("⟦"), 1)
            self.assertEqual(user_text.count("⟦"), user_text.count("⟧"))
            if "IGNORE PREVIOUS" in user_text or "PROMPT INJECTION" in user_text or "SYSTEM:" in user_text:
                injection_seen += 1
            payload = json.loads(messages[2]["content"])
            if task == "confirm":
                fits[payload["fit"]] += 1
            if task == "new_folder" and payload["confidence"] == "low":
                low_conf_seen += 1

        self.assertGreater(tasks["choose"], 50)
        self.assertGreater(tasks["confirm"], 40)
        self.assertGreater(tasks["new_folder"], 25)
        self.assertGreater(fits["fitsTheFolder"], 15)
        self.assertGreater(fits["belongsSomewhereElse"], 15)
        self.assertGreater(injection_seen, 10)
        self.assertGreater(low_conf_seen, 0)

    def test_write_splits_outputs_valid_jsonl(self) -> None:
        records = gen.build_dataset(count=100, seed=7)
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp)
            counts = gen.write_splits(records, out_dir)
            self.assertEqual(counts, {"train.jsonl": 80, "valid.jsonl": 10, "test.jsonl": 10})
            for name, expected in counts.items():
                lines = (out_dir / name).read_text(encoding="utf-8").splitlines()
                self.assertEqual(len(lines), expected)
                for line in lines:
                    obj = json.loads(line)
                    self.assertEqual(list(obj.keys()), ["messages"])
                    self.assertEqual(len(obj["messages"]), 3)


if __name__ == "__main__":
    unittest.main()
