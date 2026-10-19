#!/usr/bin/env bash
# macOS system media APIs, with no Node/Python runtime dependencies.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${1:?Output directory required}"
mkdir -p "$DEST"
swiftc "$ROOT/apps/macos/Helpers/AudioTranscriber.swift" -o "$DEST/webuildfy-transcribe" -framework Speech -framework Foundation -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$ROOT/apps/macos/Helpers/TranscriberInfo.plist"
swiftc "$ROOT/apps/macos/Helpers/MediaProcessor.swift" -o "$DEST/webuildfy-media" -framework AppKit -framework PDFKit -framework AVFoundation
