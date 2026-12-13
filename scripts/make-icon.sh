#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Regenerates the app icon from packaging/icon/make-icon.swift:
# packaging/icon/Linden.icns (used by scripts/package.sh), the 1024-pixel
# master, and docs/images/icon.png for the README. Run it after changing
# the drawing, and commit the results.
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
master="packaging/icon/Linden-1024.png"
swift packaging/icon/make-icon.swift "$master"

set="$work/Linden.iconset"
mkdir -p "$set"
for points in 16 32 128 256 512; do
  sips -z "$points" "$points" "$master" --out "$set/icon_${points}x${points}.png" >/dev/null
  double=$((points * 2))
  sips -z "$double" "$double" "$master" --out "$set/icon_${points}x${points}@2x.png" >/dev/null
done
iconutil --convert icns "$set" --output packaging/icon/Linden.icns

mkdir -p docs/images
sips -z 256 256 "$master" --out docs/images/icon.png >/dev/null
echo "Made packaging/icon/Linden.icns and docs/images/icon.png"
