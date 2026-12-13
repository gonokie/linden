#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Fills <folder> with a made-up Downloads folder: a few topic folders that
# already hold files, and new downloads (PDFs with real text) for the
# rules and the AI to sort. Used for screenshots and for trying out
# suggestions without real files.
#
#   scripts/demo-folder.sh <folder>
set -euo pipefail
downloads="${1:?folder to create}"
[[ ! -e "$downloads" ]] || { echo "$downloads already exists" >&2; exit 1; }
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

