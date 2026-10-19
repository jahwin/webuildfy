#!/usr/bin/env bash
# Run webuildfy-agent in the foreground (stdin JSON commands). For debugging only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-debug}"

if [[ "$PROFILE" != "debug" && "$PROFILE" != "release" ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 1
fi

"$ROOT/scripts/build-sidecars.sh" "$PROFILE"
BIN="$ROOT/target/$PROFILE/webuildfy-agent"

echo "Running $BIN (expects JSON lines on stdin; CURSOR_API_KEY from env or configure cmd)." >&2
exec "$BIN"
