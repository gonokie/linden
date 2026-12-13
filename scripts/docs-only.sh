#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Prints "true" if every file changed between two commits is documentation
# (Markdown or the licence), so CI can skip builds, tests and CodeQL;
# otherwise prints "false". Anything it can't tell about counts as code.
#
#   scripts/docs-only.sh <base> <head>
set -euo pipefail
base="${1:?base commit}"
head="${2:?head commit}"

changed="$(git diff --name-only "$base...$head")" || { echo false; exit 0; }
if [[ -z "$changed" ]]; then
  echo false
  exit 0
fi
while IFS= read -r file; do
  case "$file" in
    *.md|LICENSE) ;;
    *) echo false; exit 0 ;;
  esac
done <<< "$changed"
echo true
