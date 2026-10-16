#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACOS="$ROOT/apps/macos"
SOURCES="$MACOS/Sources"
ELECTRON="$ROOT/../webuildfy-electron"
ICON_PNG="$ELECTRON/public/app-icon.png"
ICON_ICNS="$ELECTRON/build_resources/icon.icns"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install Xcode Command Line Tools: xcode-select --install"
  exit 1
fi

APP="$ROOT/dist/Webuildfy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ ! -f "$ICON_PNG" ]]; then
  echo "Missing Electron app icon: $ICON_PNG"
  exit 1
fi

cp "$MACOS/Info.plist" "$APP/Contents/Info.plist"
cp "$ICON_PNG" "$MACOS/Sources/Resources/app-icon.png"
cp "$ICON_PNG" "$APP/Contents/Resources/app-icon.png"
if [[ -f "$ICON_ICNS" ]]; then
  cp "$ICON_ICNS" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "Note: $ICON_ICNS not found; run 'pnpm run generate:icons' in webuildfy-electron for a Dock icon."
fi

SWIFT_FILES=()
while IFS= read -r file; do
  SWIFT_FILES+=("$file")
done < <(find "$SOURCES" -name '*.swift' | sort)

swiftc \
  -swift-version 5 \
  -O \
  -parse-as-library \
  -target arm64-apple-macos14.0 \
  -lsqlite3 \
  -framework SwiftUI \
  -framework AppKit \
  -o "$APP/Contents/MacOS/Webuildfy" \
  "${SWIFT_FILES[@]}"

codesign --force --sign - "$APP/Contents/MacOS/Webuildfy"
codesign --force --deep --sign - "$APP"

echo "Built $APP"
