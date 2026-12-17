#!/usr/bin/env bash
# Runs SwiftLint at a pinned version, verified by checksum, so CI and every
# contributor lint with exactly the same binary. Nothing is installed globally:
# the tool is cached in .build/tools.
set -euo pipefail

SWIFTLINT_VERSION="0.65.1"
SWIFTLINT_MACOS_SHA256="c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0"   # portable_swiftlint.zip
SWIFTLINT_LINUX_AMD64_SHA256="caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d"   # swiftlint_linux_amd64.zip

cd "$(dirname "$0")/.."
OS="$(uname -s)"
ARCH="$(uname -m)"
TOOLS=".build/tools/swiftlint-$SWIFTLINT_VERSION-$OS-$ARCH"
BIN="$TOOLS/swiftlint"

if [[ ! -x "$BIN" ]]; then
  mkdir -p "$TOOLS"
  case "$OS" in
    Darwin)
      ASSET="portable_swiftlint.zip"
      SHA256="$SWIFTLINT_MACOS_SHA256"
      CHECK_CMD=(shasum -a 256 --check --quiet)
      ;;
    Linux)
      ASSET="swiftlint_linux_amd64.zip"
      SHA256="$SWIFTLINT_LINUX_AMD64_SHA256"
      CHECK_CMD=(sha256sum --check --quiet)
      ;;
    *)
      echo "lint.sh: unsupported OS '$OS'" >&2
      exit 1
      ;;
  esac
  ZIP="$TOOLS/$ASSET"
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
    -o "$ZIP" "https://github.com/realm/SwiftLint/releases/download/$SWIFTLINT_VERSION/$ASSET"
  echo "$SHA256  $ZIP" | "${CHECK_CMD[@]}"
  unzip -q -o "$ZIP" swiftlint -d "$TOOLS"
  chmod +x "$BIN"
  rm "$ZIP"
fi

"$BIN" lint --strict --quiet "$@"
