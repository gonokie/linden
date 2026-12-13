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
mkdir -p "$downloads"/{Travel,Recipes,"Home Renovation",Invoices}

# Text files become PDFs so they look like real downloads.
pdf() {  # pdf <path.pdf> <text>
  local txt; txt="$(mktemp).txt"
  printf '%s\n' "$2" > "$txt"
  cupsfilter -m application/pdf "$txt" > "$1" 2>/dev/null
  rm -f "$txt"
}

# Folders that already have a few files, so the AI can see what goes where.
pdf "$downloads/Travel/Lisbon hotel confirmation.pdf" "Hotel Alfama. Booking confirmation 48213. Check-in 12 May, 3 nights."
pdf "$downloads/Travel/Train tickets Porto.pdf" "Comboios de Portugal. Lisboa Santa Apolonia to Porto Campanha, 2 adults."
pdf "$downloads/Recipes/Shakshuka.pdf" "Shakshuka. 6 eggs, 2 cans tomatoes, 1 red pepper, cumin, paprika. Simmer 10 minutes."
pdf "$downloads/Recipes/Sourdough starter.pdf" "Sourdough starter. Equal parts flour and water, feed daily for a week."
pdf "$downloads/Home Renovation/Kitchen quote.pdf" "Quote for kitchen worktops and cabinets. Oak finish. Installation included."
pdf "$downloads/Home Renovation/Paint colours.pdf" "Paint colours: living room Sage Mist, hallway Warm Linen, bedroom Dusk Blue."
pdf "$downloads/Invoices/Invoice 2026-081 Northwind.pdf" "Northwind Studio. Invoice 2026-081. Design work, April."

# New downloads: the rules handle some, the AI suggests homes for the rest.
pdf "$downloads/Invoice 2026-114 Northwind.pdf" "Northwind Studio. Invoice 2026-114. Design work, June."
pdf "$downloads/boarding-pass-LIS-OPO.pdf" "Boarding pass. Flight TP1944 Lisbon to Porto. Seat 14C. Gate closes 07:40."
pdf "$downloads/banana-bread.pdf" "Banana bread. 3 ripe bananas, 250 g flour, 100 g butter, 2 eggs. Bake 55 minutes at 180 C."
pdf "$downloads/tile-samples-bathroom.pdf" "Bathroom tile samples: terracotta hexagon, white metro, green zellige. Prices per square metre."
pdf "$downloads/porto-walking-tour.pdf" "Walking tour of Porto: Ribeira, Livraria Lello, Clerigos Tower, Dom Luis I bridge."
pdf "$downloads/electrician-estimate.pdf" "Estimate: rewire kitchen sockets and add under-cabinet lights."
printf 'x' > "$downloads/Screenshot 2026-06-02 at 09.14.22.png"
printf 'x' > "$downloads/Screenshot 2026-06-03 at 17.40.03.png"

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
