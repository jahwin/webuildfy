#!/bin/bash
# Rust workspace: DB FFI, cursor-sdk, coding agent + project-actions sidecars.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-debug}"

# shellcheck disable=SC1091
source "$ROOT/scripts/ensure-rust-toolchain.sh"

cd "$ROOT"
if [ "$PROFILE" = "release" ]; then
  cargo build --release -p webuildfy-db-ffi
else
  cargo build -p webuildfy-db-ffi
fi

"$ROOT/scripts/build-sidecars.sh" "$PROFILE"

cargo test -p webuildfy-db

echo "Rust artifacts in $ROOT/target/$PROFILE"
echo "  webuildfy-agent   — coding agent (cursor-sdk, embedded in .app)"
echo "  webuildfy-actions — project actions host"
