#!/usr/bin/env bash
#
# Builds Prism and packages a clean, unsigned .ipa for KSign / Sideloadly /
# AltStore / SideStore.
#
#   ./Scripts/build-ipa.sh            -> unsigned, no entitlements (default)
#   ./Scripts/build-ipa.sh full       -> keeps Prism.entitlements (needs a
#                                        provisioning profile that contains them)
#   ./Scripts/build-ipa.sh troll      -> ad-hoc signs with Prism.entitlements so
#                                        get-task-allow + the memory entitlements
#                                        land in the binary. Use this for
#                                        TrollStore / jailbroken installs (JIT).
#
# Requirements: macOS + Xcode (full install), XcodeGen for the project file.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT="${PROJECT:-Prism.xcodeproj}"
SCHEME="${SCHEME:-Prism}"
CONFIGURATION="${CONFIGURATION:-Release}"
BUILD_DIR="${BUILD_DIR:-build}"
OUT="${OUT:-Prism-unsigned.ipa}"
MODE="${1:-none}"
ENTITLEMENTS=""
ADHOC_ENTITLEMENTS=""

case "$MODE" in
  none) ;;
  full) ENTITLEMENTS="$ROOT/Prism/Prism.entitlements" ;;
  # TrollStore and jailbroken installs preserve the entitlements that are
  # already inside the binary, so we sign ad-hoc on this Mac and ship them.
  troll|jailbreak) ADHOC_ENTITLEMENTS="$ROOT/Prism/Prism.entitlements" ;;
  *) echo "usage: $0 [none|full|troll]" >&2; exit 2 ;;
esac

if [[ ! -d "$PROJECT" ]]; then
  if command -v xcodegen >/dev/null 2>&1; then
    echo "==> Generating $PROJECT with XcodeGen"
    xcodegen generate --spec project.yml
  else
    echo "error: $PROJECT not found and xcodegen is not installed (brew install xcodegen)" >&2
    exit 1
  fi
fi

echo "==> Building $SCHEME ($CONFIGURATION, arm64, unsigned)"
rm -rf "$BUILD_DIR" Payload "$OUT" "$OUT.sha256"

xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGN_ENTITLEMENTS="$ENTITLEMENTS" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  DEVELOPMENT_TEAM="" \
  ENABLE_BITCODE=NO \
  ONLY_ACTIVE_ARCH=NO \
  VALIDATE_PRODUCT=NO \
  build

APP="$BUILD_DIR/Build/Products/$CONFIGURATION-iphoneos/$SCHEME.app"
if [[ ! -d "$APP" ]]; then
  echo "error: $APP was not produced" >&2
  exit 1
fi

echo "==> Assembling Payload/"
mkdir -p Payload
# ditto preserves symlinks, permissions and extended attributes; cp -R does not.
ditto "$APP" "Payload/$SCHEME.app"

echo "==> Stripping signatures and provisioning junk"
find Payload -type d -name "_CodeSignature" -print0 | xargs -0 rm -rf
find Payload -name "embedded.mobileprovision" -print0 | xargs -0 rm -f
find Payload -name "*.xcent" -print0 | xargs -0 rm -f
codesign --remove-signature "Payload/$SCHEME.app" 2>/dev/null || true

if [[ -d "Payload/$SCHEME.app/Frameworks" ]]; then
  find "Payload/$SCHEME.app/Frameworks" -maxdepth 1 -name "*.framework" -print0 |
    while IFS= read -r -d '' framework; do
      find "$framework" -type d -name "_CodeSignature" -print0 | xargs -0 rm -rf
      codesign --remove-signature "$framework" 2>/dev/null || true
    done
  find "Payload/$SCHEME.app/Frameworks" -maxdepth 1 -name "*.dylib" -print0 |
    while IFS= read -r -d '' dylib; do
      codesign --remove-signature "$dylib" 2>/dev/null || true
    done
fi

# The 3DS core is an embedded dylib: iOS refuses to dlopen an unsigned
# Mach-O, so it gets its own ad-hoc signature before the app is signed (or
# before the sideload tool re-signs everything it finds in Frameworks).
AZAHAR_CORE="Payload/$SCHEME.app/Frameworks/azahar_libretro.dylib"
VENDORED_CORE="$ROOT/Vendor/azahar/azahar_libretro.dylib"
CORE_SIZE="not embedded"
if [[ -f "$VENDORED_CORE" ]]; then
  # The dylib is vendored, so shipping without it is a packaging bug, not a
  # configuration choice. Catch it here instead of on the phone.
  if [[ ! -f "$AZAHAR_CORE" ]]; then
    echo "error: $VENDORED_CORE exists but was not copied into $APP" >&2
    echo "       Check the target's post-build script and FRAMEWORKS_FOLDER_PATH." >&2
    exit 1
  fi
  INSTALL_NAME="$(otool -D "$AZAHAR_CORE" | tail -n 1)"
  if [[ "$INSTALL_NAME" != "@rpath/azahar_libretro.dylib" ]]; then
    echo "error: the embedded core has install name '$INSTALL_NAME'," >&2
    echo "       so the adapter's @rpath load would fail." >&2
    exit 1
  fi
  echo "==> Ad-hoc signing the embedded Azahar core"
  codesign --force --sign - "$AZAHAR_CORE"
  CORE_SIZE="$(du -h "$AZAHAR_CORE" | cut -f1)"
else
  echo "warning: Vendor/azahar/azahar_libretro.dylib is missing." >&2
  echo "         This IPA ships without the 3DS core. Run Scripts/fetch-azahar.sh first." >&2
fi

# The DS core is embedded the same way and needs its own ad-hoc signature;
# iOS refuses to dlopen an unsigned Mach-O.
MELONDS_CORE="Payload/$SCHEME.app/Frameworks/melondsds_libretro.dylib"
MELONDS_VENDORED="$ROOT/Vendor/melonds/melondsds_libretro.dylib"
DS_SIZE="not embedded"
if [[ -f "$MELONDS_VENDORED" ]]; then
  if [[ ! -f "$MELONDS_CORE" ]]; then
    echo "error: $MELONDS_VENDORED exists but was not copied into $APP" >&2
    exit 1
  fi
  echo "==> Ad-hoc signing the embedded melonDS core"
  codesign --force --sign - "$MELONDS_CORE"
  DS_SIZE="$(du -h "$MELONDS_CORE" | cut -f1)"
else
  echo "warning: Vendor/melonds/melondsds_libretro.dylib is missing." >&2
  echo "         This IPA ships without the DS core. Run Scripts/fetch-melonds.sh first." >&2
fi

# The adapter also tries @executable_path/Frameworks, so a missing rpath is a
# warning rather than a failure; it is still worth knowing about.
if ! otool -l "Payload/$SCHEME.app/$SCHEME" | grep -q '@executable_path/Frameworks'; then
  echo "warning: the app has no @executable_path/Frameworks rpath;" >&2
  echo "         the core will be found through the adapter's fallback path." >&2
fi

if [[ -n "$ADHOC_ENTITLEMENTS" ]]; then
  echo "==> Ad-hoc signing with $(basename "$ADHOC_ENTITLEMENTS")"
  codesign --force --sign - --entitlements "$ADHOC_ENTITLEMENTS" "Payload/$SCHEME.app"
  echo "--- entitlements embedded in the binary:"
  codesign --display --entitlements - "Payload/$SCHEME.app" 2>/dev/null || true
fi

echo "==> Zipping $OUT"
ditto -c -k --sequesterRsrc --keepParent Payload "$OUT"
shasum -a 256 "$OUT" | tee "$OUT.sha256"

SIZE="$(du -h "$OUT" | cut -f1)"
ARCHS="$(lipo -archs "Payload/$SCHEME.app/$SCHEME" 2>/dev/null || echo unknown)"
echo
echo "IPA:    $OUT ($SIZE)"
echo "3DS:    $CORE_SIZE"
echo "DS:     $DS_SIZE"
echo "Archs:  $ARCHS"
if [[ -n "$ADHOC_ENTITLEMENTS" ]]; then
  echo "Next:   install with TrollStore (or ipainstaller on a jailbroken device), then Launch with JIT."
else
  echo "Next:   open KSign, pick $OUT, choose your certificate + provisioning profile, sign, install."
fi
