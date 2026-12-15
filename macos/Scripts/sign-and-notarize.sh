#!/usr/bin/env bash
set -euo pipefail

# Signs CCRec.app bottom-up with Developer ID Application + Hardened Runtime (never using --deep),
# submits to Apple Notarization via notarytool, and staples the ticket.
#
# Required environment variables:
#   CODESIGN_IDENTITY     e.g. "Developer ID Application: Example Corp (TEAMID)"
#
# Optional (required for notarization):
#   APPLE_NOTARY_PROFILE  keychain profile created with `xcrun notarytool store-credentials`
#   OR APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD
#
# Usage:
#   macos/Scripts/sign-and-notarize.sh <path/to/CCRec.app> [--skip-notarize]

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
APP_DIR="${1:-}"
SKIP_NOTARIZE=0
if [[ "${2:-}" == "--skip-notarize" ]]; then
  SKIP_NOTARIZE=1
fi

if [[ -z "$APP_DIR" || ! -d "$APP_DIR" ]]; then
  echo "Usage: $0 <path/to/CCRec.app> [--skip-notarize]" >&2
  exit 2
fi

IDENTITY="${CODESIGN_IDENTITY:?CODESIGN_IDENTITY is required}"
APP_ENT="$ROOT_DIR/macos/Entitlements/CCRecApp.entitlements"
JRE_ENT="$ROOT_DIR/macos/Entitlements/JavaRuntime.entitlements"
CONTENTS="$APP_DIR/Contents"
RES="$CONTENTS/Resources"

sign_bin() {
  local target="$1"
  local ent="${2:-}"
  if [[ -n "$ent" ]]; then
    codesign --force --options runtime --timestamp --entitlements "$ent" --sign "$IDENTITY" "$target"
  else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$target"
  fi
}

echo "==> Signing native libraries..."
if [[ -d "$RES/engine/native" ]]; then
  find "$RES/engine/native" -type f \( -name '*.dylib' -o -name '*.jnilib' \) -print0 | while IFS= read -r -d '' f; do
    sign_bin "$f"
  done
fi

echo "==> Signing bundled JRE dylibs and helper binaries..."
find "$RES/runtime" -type f \( -name '*.dylib' -o -name 'jspawnhelper' \) -print0 | while IFS= read -r -d '' f; do
  sign_bin "$f"
done

echo "==> Signing bundled JRE executables with JVM entitlements..."
find "$RES/runtime/bin" -type f -perm +111 -print0 | while IFS= read -r -d '' f; do
  sign_bin "$f" "$JRE_ENT"
done

if [[ -d "$CONTENTS/Frameworks" ]]; then
  echo "==> Signing embedded frameworks..."
  find "$CONTENTS/Frameworks" -name '*.xpc' -o -name '*.app' -o -name '*.framework' | sort -r | while IFS= read -r fw; do
    sign_bin "$fw"
  done
fi

echo "==> Signing native Swift CLI and main app bundle..."
sign_bin "$RES/bin/ccrec" "$APP_ENT"
sign_bin "$CONTENTS/MacOS/CCRec" "$APP_ENT"
sign_bin "$APP_DIR" "$APP_ENT"

echo "==> Verifying signature..."
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

if [[ "$SKIP_NOTARIZE" -eq 1 ]]; then
  echo "==> Skipping notarization (--skip-notarize)"
  exit 0
fi

TMP_ZIP="$(mktemp -u).zip"
trap 'rm -f "$TMP_ZIP"' EXIT
echo "==> Zipping for Apple Notarization..."
ditto -c -k --keepParent "$APP_DIR" "$TMP_ZIP"

if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$TMP_ZIP" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
else
  : "${APPLE_ID:?APPLE_ID or APPLE_NOTARY_PROFILE is required}"
  : "${APPLE_TEAM_ID:?APPLE_TEAM_ID is required}"
  : "${APPLE_APP_SPECIFIC_PASSWORD:?APPLE_APP_SPECIFIC_PASSWORD is required}"
  xcrun notarytool submit "$TMP_ZIP" \
    --apple-id "$APPLE_ID" \
    --team-id "$APPLE_TEAM_ID" \
    --password "$APPLE_APP_SPECIFIC_PASSWORD" \
    --wait
fi

echo "==> Stapling notarization ticket..."
xcrun stapler staple "$APP_DIR"
spctl --assess --type exec --verbose=2 "$APP_DIR"
echo "==> Signed and notarized: $APP_DIR"
