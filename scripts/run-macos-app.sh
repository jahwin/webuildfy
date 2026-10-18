#!/bin/bash
# Dev entry: build Webuildfy + embedded Rust sidecars, then launch.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACOS="$ROOT/apps/macos"

"$ROOT/scripts/ensure-macos-resources.sh"

"$ROOT/apps/macos/scripts/build-app.sh" debug
exec "$ROOT/dist/Webuildfy.app/Contents/MacOS/Webuildfy" "$@"
