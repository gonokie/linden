#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Makes the README screenshots in docs/images from a made-up demo folder,
# so no real file names ever appear. Needs Screen Recording permission for
# the terminal (to capture the window) and Apple Intelligence (for the
# Suggestions page). Builds the app with scripts/package.sh first.
set -euo pipefail
cd "$(dirname "$0")/.."
repo="$PWD"

demo="/Users/Shared/Linden Demo"
data="$(mktemp -d)"
trap 'pkill -f "package/Linden.app/Contents/MacOS/Linden" 2>/dev/null || true; rm -rf "$demo" "$data"' EXIT
rm -rf "$demo"
downloads="$demo/Downloads"
scripts/demo-folder.sh "$downloads"

# Rules, without a catch-all, so some files are left for the AI.
python3 -I - "$data" "$downloads" "$repo/docs/examples/downloads.rules.json" <<'PY'
import json, sys, uuid
data, downloads, example = sys.argv[1:]
rules = [r for r in json.load(open(example)) if r["name"] in ("Invoices", "Screenshots", "Old installers")]
for rule in rules:
    rule.setdefault("id", str(uuid.uuid4()).upper())
    rule.setdefault("isEnabled", True)
folder = {"id": str(uuid.uuid4()).upper(), "url": "file://" + downloads.replace(" ", "%20") + "/",
          "rules": rules, "isEnabled": True}
json.dump({"version": 1, "folders": [folder]}, open(data + "/config.json", "w"))
PY

VERSION="${VERSION:-0.0.0}" scripts/package.sh >/dev/null
app=".build/package/Linden.app"

# Ask the model now, so the Suggestions page shows its answers at once.
python3 -I -c "import json, sys; c = json.load(open(sys.argv[1])); json.dump(c['folders'][0]['rules'], open(sys.argv[2], 'w'))" \
  "$data/config.json" "$data/rules.json"
LINDEN_DATA_DIR="$data" "$app/Contents/Helpers/linden" suggest "$downloads" "$data/rules.json" >/dev/null

window_id() {
  swift - <<'SWIFT'
import CoreGraphics
let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let main = all.first { ($0[kCGWindowOwnerName as String] as? String) == "Linden"
    && ($0[kCGWindowLayer as String] as? Int) == 0
    && ((($0[kCGWindowBounds as String] as? [String: Any])?["Height"] as? Double) ?? 0) > 200 }
print(main?[kCGWindowNumber as String] as? Int ?? 0)
SWIFT
}

capture() {  # capture <page> <seconds to wait>
  local page="$1"
  open -n -g --env LINDEN_DATA_DIR="$data" --env LINDEN_SCREENSHOT_PAGE="$page" "$app"
  sleep "$2"
  id="$(window_id)"
  [[ "$id" != 0 ]] || { echo "no Linden window for $page" >&2; exit 1; }
  screencapture -x -l "$id" "docs/images/$page.png"
  pkill -f "package/Linden.app/Contents/MacOS/Linden"
  sleep 1
}

mkdir -p docs/images
capture preview 6
capture suggestions 30   # long enough for remembered answers to load
echo "Made docs/images/preview.png and suggestions.png"
