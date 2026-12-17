#!/usr/bin/env bash
set -euo pipefail

# Packages CCRec.app into a compressed DMG and ZIP for distribution, and optionally signs/notarizes the DMG.
#
# Usage:
#   macos/Scripts/create-dmg.sh --app <path/to/CCRec.app> --arch arm64|x86_64 --version <semver> --out <dir>

APP_DIR=""
ARCH="$(uname -m)"
VERSION="1.8.0"
OUT_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP_DIR="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$APP_DIR" || ! -d "$APP_DIR" || -z "$OUT_DIR" ]]; then
  echo "Usage: $0 --app <path/to/CCRec.app> --arch arm64|x86_64 --version <semver> --out <dir>" >&2
  exit 2
fi

mkdir -p "$OUT_DIR"
DMG_PATH="$OUT_DIR/CCRec-${VERSION}-${ARCH}.dmg"
ZIP_PATH="$OUT_DIR/CCRec-${VERSION}-${ARCH}.zip"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

cp -R "$APP_DIR" "$STAGING/CCRec.app"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG_PATH" "$ZIP_PATH"

echo "==> Creating $DMG_PATH..."
hdiutil create \
  -volname "CCRec $VERSION" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> Creating $ZIP_PATH (for Sparkle updates)..."
ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  echo "==> Signing DMG..."
  codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG_PATH"
  if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
  elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
    xcrun notarytool submit "$DMG_PATH" \
      --apple-id "$APPLE_ID" \
      --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" \
      --wait
    xcrun stapler staple "$DMG_PATH"
  fi
fi

shasum -a 256 "$DMG_PATH" "$ZIP_PATH" > "$OUT_DIR/CCRec-${VERSION}-${ARCH}.sha256"
echo "==> Created artifacts:"
ls -lh "$DMG_PATH" "$ZIP_PATH"
cat "$OUT_DIR/CCRec-${VERSION}-${ARCH}.sha256"
