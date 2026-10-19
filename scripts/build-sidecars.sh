#!/usr/bin/env bash
# Build webuildfy-agent + webuildfy-actions (pulls in cursor-sdk).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-debug}"

if [[ "$PROFILE" != "debug" && "$PROFILE" != "release" ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 1
fi

# shellcheck disable=SC1091
source "$ROOT/scripts/ensure-rust-toolchain.sh"

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"

cd "$ROOT"
if [[ "$PROFILE" == "release" ]]; then
  cargo build --release -p cursor-sdk -p webuildfy-agent -p webuildfy-actions
else
  cargo build -p cursor-sdk -p webuildfy-agent -p webuildfy-actions
fi

if [[ "$(uname -s)" == "Darwin" ]]; then
  "$ROOT/scripts/build-media-helpers.sh" "$CARGO_TARGET_DIR/$PROFILE"
fi

for bin in webuildfy-agent webuildfy-actions cursor-shell-supervisor; do
  if [[ ! -x "$CARGO_TARGET_DIR/$PROFILE/$bin" ]]; then
    echo "Missing $CARGO_TARGET_DIR/$PROFILE/$bin" >&2
    exit 1
  fi
done

echo "Sidecars ready: $CARGO_TARGET_DIR/$PROFILE/{webuildfy-agent,webuildfy-actions}"
