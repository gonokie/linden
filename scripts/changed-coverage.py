#!/usr/bin/env python3
# Linden — open-source file organizer for macOS
# Copyright (C) 2026 Linden contributors
# SPDX-License-Identifier: GPL-3.0-or-later
"""Fails if too few of the lines a change adds to LindenCore are tested.

Usage: scripts/changed-coverage.py BASE LCOV [MINIMUM_PERCENT]

BASE is the commit the change is compared with (for a pull request, its
base). LCOV is the report scripts/coverage.sh writes. Only executable lines
(those the coverage report knows about) count; comments and blank lines
don't. No third-party packages.
"""

import re
import subprocess
import sys
from pathlib import Path

SOURCES = ("Sources/LindenCore/", "Sources/LindenModels/")


def added_lines(base: str) -> dict[str, set[int]]:
    pathspecs = [f"{prefix}*.swift" for prefix in SOURCES]
    diff = subprocess.run(
        ["git", "diff", "--unified=0", "--no-color", f"{base}...HEAD", "--", *pathspecs],
        check=True, capture_output=True, text=True,
    ).stdout
    added: dict[str, set[int]] = {}
    path = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            path = line[6:] if line.startswith("+++ b/") else None
        elif line.startswith("@@") and path:
            match = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            if match:
                start, count = int(match.group(1)), int(match.group(2) or "1")
                added.setdefault(path, set()).update(range(start, start + count))
    return added


def line_hits(lcov: Path) -> dict[str, dict[int, int]]:
    hits: dict[str, dict[int, int]] = {}
    current = None
    for line in lcov.read_text().splitlines():
        if line.startswith("SF:"):
            source = line[3:]
            current = None
            for prefix in SOURCES:
                index = source.find(prefix)
                if index >= 0:
                    current = hits.setdefault(source[index:], {})
                    break
        elif line.startswith("DA:") and current is not None:
            number, count = line[3:].split(",")[:2]
            current[int(number)] = current.get(int(number), 0) + int(count)
    return hits


def main() -> int:
    if len(sys.argv) not in (3, 4):
        print(__doc__, file=sys.stderr)
        return 2
    base, lcov = sys.argv[1], Path(sys.argv[2])
    minimum = float(sys.argv[3]) if len(sys.argv) == 4 else 80.0
    hits = line_hits(lcov)
    executable = covered = 0
    missing: list[str] = []
    for path, lines in sorted(added_lines(base).items()):
        known = hits.get(path, {})
        for number in sorted(lines):
            if number not in known:
                continue
            executable += 1
            if known[number] > 0:
                covered += 1
            else:
                missing.append(f"{path}:{number}")
    if executable == 0:
        print("Changed-line coverage: no new executable lines in LindenCore.")
        return 0
    percent = 100.0 * covered / executable
    print(f"Changed-line coverage: {covered}/{executable} new lines in LindenCore tested "
          f"({percent:.1f}%, minimum {minimum:.0f}%).")
    for location in missing:
        print(f"  not tested: {location}")
    return 0 if percent >= minimum else 1


if __name__ == "__main__":
    sys.exit(main())
