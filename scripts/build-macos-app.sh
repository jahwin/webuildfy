#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACOS="$ROOT/apps/macos"
ELECTRON="$ROOT/../webuildfy-electron"
ICON_PNG="$ELECTRON/public/app-icon.png"
ICON_ICNS="$ELECTRON/build_resources/icon.icns"

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift toolchain not found. Install Xcode Command Line Tools: xcode-select --install"
  exit 1
fi

if [[ -f "$ICON_PNG" ]]; then
  mkdir -p "$MACOS/Sources/Resources"
  cp "$ICON_PNG" "$MACOS/Sources/Resources/app-icon.png"
else
  echo "Missing Electron app icon: $ICON_PNG"
  exit 1
fi

EFFECTS_SRC="$ELECTRON/public/effects"
EFFECTS_DST="$MACOS/Sources/Resources/effects"
if [[ -d "$EFFECTS_SRC" ]]; then
  mkdir -p "$EFFECTS_DST"
  cp "$EFFECTS_SRC"/*.mp3 "$EFFECTS_DST/"
else
  echo "Missing Electron UI sounds: $EFFECTS_SRC"
  exit 1
fi

# SwiftPM build (SwiftTerm + app) and embed Rust sidecars — see apps/macos/scripts/build-app.sh
"$MACOS/scripts/build-app.sh" release

APP="$ROOT/dist/Webuildfy.app"

cp "$MACOS/Info.plist" "$APP/Contents/Info.plist"
cp "$ICON_PNG" "$APP/Contents/Resources/app-icon.png"
if [[ -f "$ICON_ICNS" ]]; then
  cp "$ICON_ICNS" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "Note: $ICON_ICNS not found; run 'pnpm run generate:icons' in webuildfy-electron for a Dock icon."
fi

codesign --force --sign - "$APP/Contents/MacOS/Webuildfy"
codesign --force --sign - "$APP/Contents/MacOS/webuildfy-agent"
codesign --force --sign - "$APP/Contents/MacOS/webuildfy-actions"
codesign --force --deep --sign - "$APP"

echo "Built $APP"
