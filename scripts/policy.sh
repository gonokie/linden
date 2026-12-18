#!/usr/bin/env bash
# Checks the project's rules from docs/OBJECTIVES.md and CLAUDE.md that a
# compiler can't: licence headers, on-device only, layout, nothing paid,
# and commit authorship. Pass a commit range (base..head) to also check
# the commits in a pull request.
set -euo pipefail
cd "$(dirname "$0")/.."

failures=0
fail() { echo "policy: $*" >&2; failures=$((failures + 1)); }

# Every Swift file carries the GPL notice.
while IFS= read -r file; do
  head -5 "$file" | grep -q "SPDX-License-Identifier: GPL-3.0-or-later" \
    || fail "$file has no 'SPDX-License-Identifier: GPL-3.0-or-later' header"
done < <(git ls-files '*.swift')

# On-device and private: networking is allowed only in Sources/LindenModels
# (loopback local servers and opt-in model downloads), nowhere else.
if hits=$(git grep -nE 'import Network\b|URLSession|NWConnection|NSURLConnection|CFSocket|CFStream|WKWebView' -- Sources ':!Sources/LindenModels'); then
  fail "networking code outside Sources/LindenModels (Linden works on-device only):"$'\n'"$hits"
fi
if hits=$(git grep -nE 'WKWebView|NSURLConnection|CFSocket|CFStream' -- Sources/LindenModels); then
  fail "disallowed networking API in Sources/LindenModels:"$'\n'"$hits"
fi
while IFS= read -r file; do
  grep -q "com.apple.security.network" "$file" && fail "$file grants network access"
done < <(git ls-files '*.entitlements')

# All logic lives in LindenCore and LindenModels, with no UI frameworks.
if hits=$(git grep -nE '^import (SwiftUI|AppKit|UIKit)\b' -- Sources/LindenCore Sources/LindenModels); then
  fail "UI framework imported in LindenCore or LindenModels:"$'\n'"$hits"
fi

# Everything is free: no purchases, licence keys, or Pro gating.
if hits=$(git grep -niE 'StoreKit|\bisPro\b|proFeature|licen[cs]eKey|paywall|trialDays|in-app purchase' -- Sources); then
  fail "paid-feature code in Sources (every feature is free):"$'\n'"$hits"
fi

# Synthetic training prompts, DocumentKind list, and eval isolation stay in sync with Swift.
if [[ -d training/tests ]]; then
  if ! python3 -I -m unittest discover -s training/tests >/dev/null 2>&1; then
    fail "training/tests failed (run: python3 -m unittest discover -s training/tests -v)"
  fi
fi

# Commits are the maintainer's own: no co-author or AI attribution lines.
if [[ $# -gt 0 ]]; then
  if hits=$(git log --format='%h %B' "$1" | grep -iE 'Co-Authored-By:|Generated with \[?Claude'); then
    fail "co-author or AI attribution lines in commits $1:"$'\n'"$hits"
  fi
fi

if (( failures > 0 )); then
  echo "policy: $failures problem(s)" >&2
  exit 1
fi
echo "Policy checks passed."
