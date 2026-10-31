#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACOS="$ROOT/apps/macos"
RESOURCES="$MACOS/Sources/Resources"
ICON_PNG="$RESOURCES/app-icon.png"
ICON_ICNS="$RESOURCES/AppIcon.icns"

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift toolchain not found. Install Xcode Command Line Tools: xcode-select --install"
  exit 1
fi

"$ROOT/scripts/check-dev-env.sh"

# SwiftPM build (SwiftTerm + app) and embed Rust sidecars — see apps/macos/scripts/build-app.sh
"$MACOS/scripts/build-app.sh" release

APP="$ROOT/dist/Webuildfy.app"

cp "$MACOS/Info.plist" "$APP/Contents/Info.plist"
cp "$ICON_PNG" "$APP/Contents/Resources/app-icon.png"
if [[ -f "$ICON_ICNS" ]]; then
  cp "$ICON_ICNS" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "Note: $ICON_ICNS not found; Dock icon will use the default."
fi

codesign --force --sign - "$APP/Contents/MacOS/Webuildfy"
codesign --force --sign - "$APP/Contents/MacOS/webuildfy-agent"
codesign --force --sign - "$APP/Contents/MacOS/webuildfy-actions"
if [[ -f "$APP/Contents/MacOS/codex" ]]; then
  codesign --force --sign - "$APP/Contents/MacOS/codex"
fi
codesign --force --deep --sign - "$APP"

echo "Built $APP"
