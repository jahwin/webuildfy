#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-debug}"

if ! command -v cargo >/dev/null 2>&1; then
  if [ -f "$HOME/.cargo/env" ]; then
    # shellcheck disable=SC1091
    source "$HOME/.cargo/env"
  fi
fi

if ! command -v cargo >/dev/null 2>&1; then
  echo "Rust toolchain not found. Install from https://rustup.rs"
  echo "The macOS app runs without Rust; this script is only for optional crates/ CLI."
  exit 1
fi

cd "$ROOT"
if [ "$PROFILE" = "release" ]; then
  cargo build --release -p webuildfy-db-ffi
else
  cargo build -p webuildfy-db-ffi
fi
cargo test -p webuildfy-db

echo "Rust artifacts in $ROOT/target/$PROFILE"
