#!/bin/bash
# Dev entry: build Webuildfy + embedded Rust sidecars, then launch.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/apps/macos/scripts/build-app.sh" debug
SWIFT_BIN="$(cd "$ROOT/apps/macos" && swift build -c debug --show-bin-path)"
exec "$SWIFT_BIN/Webuildfy" "$@"
