#!/usr/bin/env bash
# Verify bundled macOS UI assets (icons + UI sounds) live in-repo under apps/macos.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RESOURCES="$ROOT/apps/macos/Sources/Resources"
EFFECTS="$RESOURCES/effects"
ICON_PNG="$RESOURCES/app-icon.png"

if [[ ! -f "$ICON_PNG" ]]; then
  echo "Missing app icon: $ICON_PNG" >&2
  echo "Copy app-icon.png from a Webuildfy.app bundle into that path." >&2
  exit 1
fi

if [[ ! -d "$EFFECTS" ]] || ! compgen -G "$EFFECTS/*.mp3" >/dev/null; then
  echo "Missing UI sounds: expected $EFFECTS/*.mp3" >&2
  echo "Copy the effects folder from Webuildfy.app/Contents/Resources/effects/ into the repo." >&2
  exit 1
fi
