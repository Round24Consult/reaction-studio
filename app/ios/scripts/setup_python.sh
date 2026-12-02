#!/bin/bash
# Fetches what the on-device download engine needs and that is not committed:
#   - Python.xcframework: BeeWare's Python 3.14 support package for iOS (checksum-verified)
#   - python/app_packages: yt-dlp and certifi (pure Python)
# Run it once before building the iOS app (CI runs it too). It does nothing when up to date.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PY_TAG="3.14-b14"
PY_ASSET="Python-3.14-iOS-support.b14.tar.gz"
PY_SHA256="703ff822529f46edcbcd8b88096b2544f6990f3109ad38b4b4b61bb489a7c1ee"
REQUIREMENTS="yt-dlp==2026.11.23 certifi==2026.11.20"

marker="$IOS_DIR/.python-support-version"
if [ ! -d "$IOS_DIR/Python.xcframework" ] || [ "$(cat "$marker" 2>/dev/null)" != "$PY_ASSET" ]; then
  echo "Fetching $PY_ASSET"
  tmp="$(mktemp -d)"
  curl -fsSL -o "$tmp/$PY_ASSET" \
    "https://github.com/beeware/Python-Apple-support/releases/download/$PY_TAG/$PY_ASSET"
  echo "$PY_SHA256  $tmp/$PY_ASSET" | shasum -a 256 -c -
  tar -xzf "$tmp/$PY_ASSET" -C "$tmp" Python.xcframework
  rm -rf "$IOS_DIR/Python.xcframework"
  mv "$tmp/Python.xcframework" "$IOS_DIR/Python.xcframework"
  echo "$PY_ASSET" > "$marker"
  rm -rf "$tmp"
fi

packages="$IOS_DIR/python/app_packages"
if [ "$(cat "$packages/.requirements" 2>/dev/null)" != "$REQUIREMENTS" ]; then
  echo "Installing $REQUIREMENTS"
  tmp="$(mktemp -d)"
  python3 -m venv "$tmp/venv"
  rm -rf "$packages"
  # shellcheck disable=SC2086
  "$tmp/venv/bin/pip" install --quiet --disable-pip-version-check --no-deps \
    --only-binary=:all: --target "$packages" $REQUIREMENTS
  rm -rf "$packages/bin" "$packages/share" "$tmp"
  echo "$REQUIREMENTS" > "$packages/.requirements"
fi
echo "Python for iOS is ready."
