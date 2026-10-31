#!/usr/bin/env bash
# Builds a self-contained Webuildfy.app with webuildfy-agent and webuildfy-actions embedded.
set -euo pipefail

CONFIG="${1:-release}"
if [[ "$CONFIG" != "debug" && "$CONFIG" != "release" ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RUST_ROOT="$(cd "$MACOS_DIR/../.." && pwd)"
CARGO_TARGET_DIR="$RUST_ROOT/target"

export CARGO_TARGET_DIR

echo "==> Building Rust sidecars ($CONFIG)…"
"$RUST_ROOT/scripts/build-sidecars.sh" "$CONFIG"

echo "==> Building Webuildfy ($CONFIG)…"
(
  cd "$MACOS_DIR"
  swift build -c "$CONFIG"
)

SWIFT_BIN="$(cd "$MACOS_DIR" && swift build -c "$CONFIG" --show-bin-path)"
RUST_BIN="$CARGO_TARGET_DIR/$CONFIG"

for helper in webuildfy-agent webuildfy-actions cursor-shell-supervisor webuildfy-transcribe webuildfy-media; do
  if [[ ! -f "$RUST_BIN/$helper" ]]; then
    echo "Missing $RUST_BIN/$helper" >&2
    exit 1
  fi
  cp "$RUST_BIN/$helper" "$SWIFT_BIN/"
  chmod +x "$SWIFT_BIN/$helper"
done

bash "$RUST_ROOT/scripts/bundle-codex.sh" "$SWIFT_BIN"

echo "==> Embedded helpers in $SWIFT_BIN"

APP_NAME="Webuildfy"
DIST_DIR="$RUST_ROOT/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
MACOS_EXE="$APP_BUNDLE/Contents/MacOS"
RES_DIR="$APP_BUNDLE/Contents/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_EXE" "$RES_DIR"

cp "$SWIFT_BIN/Webuildfy" "$MACOS_EXE/"
cp "$SWIFT_BIN/webuildfy-agent" "$MACOS_EXE/"
cp "$SWIFT_BIN/webuildfy-actions" "$MACOS_EXE/"
cp "$SWIFT_BIN/cursor-shell-supervisor" "$MACOS_EXE/"
cp "$SWIFT_BIN/webuildfy-transcribe" "$MACOS_EXE/"
cp "$SWIFT_BIN/webuildfy-media" "$MACOS_EXE/"
if [[ -n "${WEBUILDFY_CODEX_BIN:-}" ]]; then
  cp "$SWIFT_BIN/codex" "$MACOS_EXE/codex"
  chmod +x "$MACOS_EXE/codex"
  codesign --force --sign - "$MACOS_EXE/codex"
  mkdir -p "$RES_DIR/CodexNotices"
  cp "$RUST_ROOT/assets/codex/LICENSE" "$RUST_ROOT/assets/codex/NOTICE" "$RES_DIR/CodexNotices/"
fi
chmod +x "$MACOS_EXE/Webuildfy" "$MACOS_EXE/webuildfy-agent" "$MACOS_EXE/webuildfy-actions" "$MACOS_EXE/cursor-shell-supervisor"

BUNDLE_ID="com.webuildfy.macos"
VERSION="0.1.0"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>Webuildfy</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Webuildfy transcribes audio attachments so the coding agent can use their contents.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Webuildfy uses the microphone so the voice agent can hear you and run project actions.</string>
</dict>
</plist>
PLIST

ICON_SRC="$MACOS_DIR/Sources/Resources/app-icon.png"
if [[ -f "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$RES_DIR/app-icon.png"
fi

# Keep resources inside Contents so the app can be signed. AppResourceBundle
# resolves this location before falling back to SwiftPM's development bundle.
RESOURCE_BUNDLE="$SWIFT_BIN/WebuildfyMac_WebuildfyMac.bundle"
if [[ -d "$RESOURCE_BUNDLE" ]]; then
  cp -R "$RESOURCE_BUNDLE" "$RES_DIR/WebuildfyMac_WebuildfyMac.bundle"
  mkdir -p "$RES_DIR/effects"
  find "$RESOURCE_BUNDLE" -name '*.mp3' -exec cp {} "$RES_DIR/effects/" \;
fi

echo "==> Created $APP_BUNDLE"
echo "    Share this .app — coding agent and project actions are in Contents/MacOS/"
