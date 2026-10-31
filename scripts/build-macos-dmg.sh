#!/usr/bin/env bash
# Builds a installable .dmg with ad-hoc (local-only) code signing — no Apple ID, no notarization.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/Webuildfy.app"
STAGING="$DIST/dmg-staging"

# Ad-hoc signature ("-"). Override only if you intentionally use a local dev certificate.
SIGN_ID="${CODESIGN_ID:--}"

if [[ "$SIGN_ID" != "-" ]]; then
  echo "Note: Using identity '$SIGN_ID'. This script does not notarize; Gatekeeper may still block unknown IDs."
fi

sign_app_adhoc() {
  local app="$1"
  local macos="$app/Contents/MacOS"

  codesign --force --sign "$SIGN_ID" "$macos/Webuildfy"
  codesign --force --sign "$SIGN_ID" "$macos/webuildfy-agent"
  codesign --force --sign "$SIGN_ID" "$macos/webuildfy-actions"
  if [[ -f "$macos/codex" ]]; then
    codesign --force --sign "$SIGN_ID" "$macos/codex"
  fi
  codesign --force --deep --sign "$SIGN_ID" "$app"
}

echo "==> Building Webuildfy.app…"
"$ROOT/scripts/build-macos-app.sh"

if [[ ! -d "$APP" ]]; then
  echo "Expected app bundle at $APP" >&2
  exit 1
fi

# build-macos-app.sh already ad-hoc signs; re-sign if a custom CODESIGN_ID was set.
if [[ "$SIGN_ID" != "-" ]]; then
  echo "==> Re-signing app with $SIGN_ID…"
  sign_app_adhoc "$APP"
fi

echo "==> Verifying app signature…"
codesign --verify --deep --strict --verbose=2 "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || echo "0.0.0")"
DMG_NAME="Webuildfy-${VERSION}.dmg"
DMG_PATH="$DIST/$DMG_NAME"
DMG_TMP="$DIST/.Webuildfy-dmg-temp.dmg"
VOLNAME="Webuildfy"

cleanup() {
  rm -rf "$STAGING" "$DIST/dmg-mount"
  if [[ -f "$DMG_TMP" ]]; then
    rm -f "$DMG_TMP"
  fi
}
trap cleanup EXIT

echo "==> Staging disk image contents…"
rm -rf "$STAGING"
mkdir -p "$STAGING"
ditto "$APP" "$STAGING/Webuildfy.app"
ln -sf /Applications "$STAGING/Applications"

rm -f "$DMG_PATH" "$DMG_TMP"

# Sized read-write image, then compress to UDZO for distribution.
ESTIMATE_KB="$(du -sk "$STAGING" | awk '{print $1}')"
SIZE_MB=$(( (ESTIMATE_KB / 1024) + 64 ))

echo "==> Creating disk image ($DMG_NAME)…"
hdiutil create \
  -size "${SIZE_MB}m" \
  -fs HFS+ \
  -volname "$VOLNAME" \
  -ov \
  "$DMG_TMP" >/dev/null

MOUNT_DIR="$DIST/dmg-mount"
mkdir -p "$MOUNT_DIR"
if ! hdiutil attach "$DMG_TMP" -nobrowse -noverify -noautoopen -mountpoint "$MOUNT_DIR" >/dev/null; then
  echo "Failed to mount temporary DMG" >&2
  exit 1
fi

detach_dmg() {
  if [[ -n "${MOUNT_DIR:-}" && -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force
  fi
}
trap 'detach_dmg; cleanup' EXIT

ditto "$STAGING/Webuildfy.app" "$MOUNT_DIR/Webuildfy.app"
ln -sf /Applications "$MOUNT_DIR/Applications"

# Finder layout hint (optional; ignored if SetFile/bless unavailable).
if command -v SetFile >/dev/null 2>&1; then
  SetFile -a C "$MOUNT_DIR" 2>/dev/null || true
fi

detach_dmg
unset MOUNT_DIR
trap cleanup EXIT

hdiutil convert "$DMG_TMP" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null
rm -f "$DMG_TMP"

echo "==> Signing disk image (ad-hoc)…"
codesign --force --sign "$SIGN_ID" "$DMG_PATH"
codesign --verify --verbose=2 "$DMG_PATH"

echo ""
echo "Built $DMG_PATH"
echo "Install: open the DMG and drag Webuildfy into Applications."
echo "Local ad-hoc signing only — first launch: right-click → Open, or allow in Privacy & Security."
