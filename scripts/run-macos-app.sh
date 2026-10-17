#!/bin/bash
# Dev entry: build Webuildfy + embedded Rust sidecars, then launch.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACOS="$ROOT/apps/macos"
ELECTRON="$ROOT/../webuildfy-electron"

# Same asset sync as scripts/build-macos-app.sh, so debug runs pick up UI sounds.
ICON_PNG="$ELECTRON/public/app-icon.png"
if [[ -f "$ICON_PNG" ]]; then
  mkdir -p "$MACOS/Sources/Resources"
  cp "$ICON_PNG" "$MACOS/Sources/Resources/app-icon.png"
fi

EFFECTS_SRC="$ELECTRON/public/effects"
EFFECTS_DST="$MACOS/Sources/Resources/effects"
if [[ -d "$EFFECTS_SRC" ]]; then
  mkdir -p "$EFFECTS_DST"
  cp "$EFFECTS_SRC"/*.mp3 "$EFFECTS_DST/"
  echo "==> Synced UI sounds into $EFFECTS_DST"
else
  echo "Missing Electron UI sounds: $EFFECTS_SRC" >&2
  exit 1
fi

"$ROOT/apps/macos/scripts/build-app.sh" debug
exec "$ROOT/dist/Webuildfy.app/Contents/MacOS/Webuildfy" "$@"
