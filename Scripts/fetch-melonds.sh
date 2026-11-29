#!/usr/bin/env bash
#
# Downloads the prebuilt melonDS DS libretro core for iOS into Vendor/melonds/.
#
# The app does not link this library: it is copied into Prism.app/Frameworks
# and opened with dlopen at load time. The core is GPLv3; its licence text is
# shipped next to the dylib by the release archive (see Vendor/melonds).
#
# Pinned on purpose. The libretro ABI is stable, but core options and defaults
# are not, and this adapter answers a fixed set of them. Bump VERSION and both
# hashes together, then re-run the adapter smoke test.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${MELONDS_VERSION:-v1.4.0}"
ZIP_NAME="melondsds_libretro-ios-Release.zip"
ZIP_SHA256="${MELONDS_ZIP_SHA256:-cc0c0b22b94ad27b9cc79e4f8ac62b2447153f74f17826c93b25d1f874c871de}"
CORE_SHA256="${MELONDS_CORE_SHA256:-168475bc0d789b0f24a61b2690d08c1bbf2062019d3a12ec059a2dc62e57506c}"
URL="https://github.com/JesseTG/melonds-ds/releases/download/${VERSION}/${ZIP_NAME}"
DEST="$ROOT/Vendor/melonds"
TARGET="$DEST/melondsds_libretro.dylib"

hash_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

if [[ -f "$TARGET" && "$(hash_file "$TARGET")" == "$CORE_SHA256" ]]; then
  echo "==> melonDS DS $VERSION already vendored"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Downloading melonDS DS $VERSION (iOS arm64)"
curl -fL --retry 3 --retry-delay 2 -o "$TMP/$ZIP_NAME" "$URL"

GOT="$(hash_file "$TMP/$ZIP_NAME")"
if [[ "$GOT" != "$ZIP_SHA256" ]]; then
  echo "error: $ZIP_NAME has sha256 $GOT, expected $ZIP_SHA256" >&2
  exit 1
fi

unzip -q -o "$TMP/$ZIP_NAME" -d "$TMP/core"
CORE="$(find "$TMP/core" -name melondsds_libretro.dylib -type f | head -1)"
if [[ -z "$CORE" ]]; then
  echo "error: the archive does not contain melondsds_libretro.dylib" >&2
  exit 1
fi

GOT="$(hash_file "$CORE")"
if [[ "$GOT" != "$CORE_SHA256" ]]; then
  echo "error: melondsds_libretro.dylib has sha256 $GOT, expected $CORE_SHA256" >&2
  exit 1
fi

mkdir -p "$DEST"
ditto "$CORE" "$TARGET" 2>/dev/null || cp "$CORE" "$TARGET"
chmod 644 "$TARGET"

LICENSE="$(find "$TMP/core" -name 'melondsds-LICENSE.txt' -type f | head -1)"
if [[ -n "$LICENSE" ]]; then
  cp "$LICENSE" "$DEST/melondsds-LICENSE.txt"
fi

echo "==> Vendored melondsds_libretro.dylib ($(du -h "$TARGET" | cut -f1))"
