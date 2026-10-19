#!/usr/bin/env bash
# Full native stack: DB FFI, sidecars (cursor-sdk + agent + actions), release app bundle.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-release}"

"$ROOT/scripts/check-dev-env.sh"
"$ROOT/scripts/build-rust.sh" "$PROFILE"
"$ROOT/scripts/build-macos-app.sh"

echo ""
echo "Done. Run: open $ROOT/dist/Webuildfy.app"
