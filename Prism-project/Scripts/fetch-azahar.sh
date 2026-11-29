#!/usr/bin/env bash
#
# Downloads the prebuilt Azahar libretro core for iOS into Vendor/azahar/.
#
# The app does not link this library: it is copied into Prism.app/Frameworks
# and opened with dlopen at launch. Nothing else in the build needs Azahar's
# source tree, so a phone-only workflow stays possible.
#
# Pinned on purpose. The libretro ABI is stable, but core options and defaults
# are not, and this adapter answers a fixed set of them. Bump VERSION and both
# hashes together, then re-run the adapter smoke test.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${AZAHAR_VERSION:-2127.0.1}"
ZIP_NAME="azahar-libretro-ios-arm64-${VERSION}.zip"
ZIP_SHA256="${AZAHAR_ZIP_SHA256:-b05098a2266f037c52a10018a8485e8fce063d47b324ff90122f6957018575e9}"
CORE_SHA256="${AZAHAR_CORE_SHA256:-718bab3fd08fa6a15087d898d225c84f4f7afd261fedc5e5cc85ff57e2e5b103}"
URL="https://github.com/azahar-emu/azahar/releases/download/${VERSION}/${ZIP_NAME}"
DEST="$ROOT/Vendor/azahar"
TARGET="$DEST/azahar_libretro.dylib"

hash_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

if [[ -f "$TARGET" && "$(hash_file "$TARGET")" == "$CORE_SHA256" ]]; then
  echo "==> Azahar $VERSION already vendored"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Downloading Azahar $VERSION (iOS arm64)"
curl -fL --retry 3 --retry-delay 2 -o "$TMP/$ZIP_NAME" "$URL"

GOT="$(hash_file "$TMP/$ZIP_NAME")"
if [[ "$GOT" != "$ZIP_SHA256" ]]; then
  echo "error: $ZIP_NAME has sha256 $GOT, expected $ZIP_SHA256" >&2
  exit 1
fi

unzip -q -o "$TMP/$ZIP_NAME" -d "$TMP/core"
CORE="$(find "$TMP/core" -name azahar_libretro.dylib -type f | head -1)"
if [[ -z "$CORE" ]]; then
  echo "error: the archive does not contain azahar_libretro.dylib" >&2
  exit 1
fi

GOT="$(hash_file "$CORE")"
if [[ "$GOT" != "$CORE_SHA256" ]]; then
  echo "error: azahar_libretro.dylib has sha256 $GOT, expected $CORE_SHA256" >&2
  exit 1
fi

mkdir -p "$DEST"
ditto "$CORE" "$TARGET" 2>/dev/null || cp "$CORE" "$TARGET"
chmod 644 "$TARGET"
echo "==> Vendored azahar_libretro.dylib ($(du -h "$TARGET" | cut -f1))"
