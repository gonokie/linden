#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds MLX's GPU shader library and prints its path. Command-line SwiftPM
# can't compile Metal shaders, so this uses xcodebuild. The result is kept
# per Package.resolved, so it's built again only when MLX changes.
#
#   export LINDEN_MLX_METALLIB="$(scripts/mlx-metallib.sh)"
set -euo pipefail
cd "$(dirname "$0")/.."

KEY="$(shasum -a 256 Package.resolved | cut -c1-16)"
OUT=".build/mlx-metallib/$KEY/mlx.metallib"
if [[ ! -f "$OUT" ]]; then
  # Xcode 26 ships the Metal compiler as a separate download.
  if ! xcrun metal -v >/dev/null 2>&1; then
    xcodebuild -downloadComponent MetalToolchain >&2
  fi
  DERIVED=.build/mlx-metallib/xcode
  # Macro validation is skipped for the pinned mlx-swift-lm macro package,
  # which xcodebuild otherwise asks to trust interactively.
  mkdir -p "$DERIVED"
  LOG="$DERIVED/build.log"
  if ! xcodebuild build -scheme LindenModels -destination 'platform=macOS,arch=arm64' -configuration Release \
    -derivedDataPath "$DERIVED" -skipPackagePluginValidation -skipMacroValidation -quiet >"$LOG" 2>&1; then
    tail -n 40 "$LOG" >&2
    echo "mlx-metallib: xcodebuild failed; full log in $LOG" >&2
    exit 1
  fi
  LIB="$(find "$DERIVED/Build/Products" -path '*mlx-swift_Cmlx.bundle/*' -name default.metallib | head -n 1)"
  [[ -n "$LIB" ]] || { echo "mlx-metallib: xcodebuild made no default.metallib" >&2; exit 1; }
  mkdir -p "$(dirname "$OUT")"
  cp "$LIB" "$OUT"
fi
echo "$PWD/$OUT"
