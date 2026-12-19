#!/usr/bin/env bash
# Linden — open-source file organizer for macOS
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds Linden.app (with the `linden` tool inside) and Linden-<version>.dmg
# in .build/package. Universal (Apple silicon and Intel), hardened runtime,
# no entitlements.
#
#   VERSION=0.1.0 scripts/package.sh
#
# SIGN_IDENTITY picks the certificate, for example
# "Developer ID Application: Your Name (TEAMID)". Without it the app is
# signed ad hoc: fine for testing on this Mac, not for anyone else.
# Notarizing is done by the release workflow, not here.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.0.0}"
BUILD="${BUILD:-$(git rev-list --count HEAD)}"
IDENTITY="${SIGN_IDENTITY:--}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION must look like 1.2.3, got '$VERSION'" >&2; exit 64; }

OUT=.build/package
APP="$OUT/Linden.app"
DMG="$OUT/Linden-$VERSION.dmg"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers"

echo "==> Building $VERSION ($BUILD), universal, release"
# Its own build folder: a universal build would otherwise change where
# `swift build` puts the everyday debug build (and break coverage.sh).
SCRATCH=.build/universal
swift build --scratch-path "$SCRATCH" --force-resolved-versions -c release --arch arm64 --arch x86_64 -Xswiftc -warnings-as-errors
BIN="$(swift build --scratch-path "$SCRATCH" -c release --arch arm64 --arch x86_64 --show-bin-path)"

echo "==> Assembling Linden.app"
cp "$BIN/LindenApp" "$APP/Contents/MacOS/Linden"
# Not in MacOS/: "linden" and "Linden" are the same name on most Mac disks.
cp "$BIN/linden" "$APP/Contents/Helpers/linden"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" packaging/Info.plist > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp packaging/icon/Linden.icns "$APP/Contents/Resources/Linden.icns"
# MLX's GPU shaders for Linden's own models; SwiftPM can't build them.
cp "$(scripts/mlx-metallib.sh)" "$APP/Contents/Resources/mlx.metallib"

echo "==> Signing with ${IDENTITY/#-/an ad hoc signature}"
sign() {
  if [[ "$IDENTITY" == "-" ]]; then
    codesign --force --options runtime --sign - "$@"
  else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"
  fi
}
sign "$APP/Contents/Helpers/linden"
sign "$APP"
codesign --verify --strict --deep "$APP"

# On-device only: the signed app must carry no entitlements at all.
if [[ -n "$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)" ]]; then
  echo "Linden.app has entitlements; none are expected (docs/OBJECTIVES.md)" >&2
  exit 1
fi

echo "==> Making $(basename "$DMG")"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Linden $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
rm -rf "$STAGE"
[[ "$IDENTITY" == "-" ]] || codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "Built $APP and $DMG"
