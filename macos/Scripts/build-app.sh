#!/usr/bin/env bash
set -euo pipefail

# Builds CCRec.app bundle for a target architecture (arm64 or x86_64):
# - Compiles Swift CCRecApp + ccrec CLI in release mode
# - Generates AppIcon.icns from engine/src/main/resources/ui/icon-180.png (or icon.svg via magick if available)
# - Invokes build-runtime.sh to embed minimal JRE + extracted sqlite-jdbc native library + AppCDS
#
# Usage:
#   macos/Scripts/build-app.sh [--arch arm64|x86_64] [--out <dist-dir>] [--version <semver>] [--jmods <path>]

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
ARCH="$(uname -m)"
OUT_DIR="$ROOT_DIR/macos/dist"
VERSION="$(node -p "require('$ROOT_DIR/package.json').version" 2>/dev/null || echo "1.8.0")"
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-1}"
JMODS_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --build-number) BUILD_NUMBER="$2"; shift 2 ;;
    --jmods) JMODS_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

APP_DIR="$OUT_DIR/CCRec.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "==> Building Swift binaries ($ARCH, release)..."
SWIFT_FLAGS=(-c release --arch "$ARCH" --package-path "$ROOT_DIR/macos")
if [[ "$(xcode-select -p 2>/dev/null || true)" == *CommandLineTools* ]]; then
  XCODE_PLUGINS="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
  if [[ -d "$XCODE_PLUGINS" ]]; then
    SWIFT_FLAGS+=(-Xswiftc -plugin-path -Xswiftc "$XCODE_PLUGINS")
  fi
fi

swift build "${SWIFT_FLAGS[@]}" --product CCRecApp
swift build "${SWIFT_FLAGS[@]}" --product ccrec
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"

echo "==> Assembling $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR/bin"

# Place the CLI under Contents/Resources/bin/ccrec so it never collides with Contents/MacOS/CCRec
# on case-insensitive APFS volumes.
cp "$BIN_DIR/CCRecApp" "$MACOS_DIR/CCRec"
cp "$BIN_DIR/ccrec" "$RES_DIR/bin/ccrec"
chmod 755 "$MACOS_DIR/CCRec" "$RES_DIR/bin/ccrec"

if ! otool -L "$MACOS_DIR/CCRec" | grep -q "SwiftUI.framework"; then
  echo "Error: $MACOS_DIR/CCRec does not link SwiftUI.framework!" >&2
  exit 1
fi

sed \
  -e "s/__VERSION__/$VERSION/g" \
  -e "s/__BUILD_NUMBER__/$BUILD_NUMBER/g" \
  "$ROOT_DIR/macos/Resources/Info.plist.template" > "$CONTENTS/Info.plist"

# Generate AppIcon.icns from icon.svg (if ImageMagick exists) or icon-180.png via macOS sips + iconutil
TMP_ICON="$(mktemp -d)"
trap 'rm -rf "$TMP_ICON"' EXIT
ICONSET="$TMP_ICON/AppIcon.iconset"
mkdir -p "$ICONSET"
BASE_PNG="$TMP_ICON/base-1024.png"
if command -v magick >/dev/null 2>&1; then
  magick -background none -density 1024 "$ROOT_DIR/engine/src/main/resources/ui/icon.svg" -resize 1024x1024 "$BASE_PNG"
else
  sips -z 1024 1024 "$ROOT_DIR/engine/src/main/resources/ui/icon-180.png" --out "$BASE_PNG" >/dev/null
fi
for sz in 16 32 128 256 512; do
  sips -z "$sz" "$sz" "$BASE_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z "$sz2" "$sz2" "$BASE_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
if command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns"
fi

# Bundle custom JRE + stripped engine JAR + native lib + AppCDS
RUNTIME_ARGS=(--arch "$ARCH" --out "$RES_DIR")
if [[ -n "$JMODS_DIR" ]]; then
  RUNTIME_ARGS+=(--jmods "$JMODS_DIR")
fi
"$ROOT_DIR/macos/Scripts/build-runtime.sh" "${RUNTIME_ARGS[@]}"

# Ad-hoc sign locally so arm64 macOS LaunchServices launches the unsigned dev bundle cleanly.
# Release builds overwrite this with Developer ID signing in sign-and-notarize.sh.
codesign --force --sign - "$RES_DIR/bin/ccrec" >/dev/null 2>&1 || true
codesign --force --sign - "$MACOS_DIR/CCRec" >/dev/null 2>&1 || true
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "==> Built $APP_DIR ($ARCH, v$VERSION)"
du -sh "$APP_DIR"
