#!/usr/bin/env bash
# Load rustup/cargo into PATH for non-interactive shells (CI, Xcode, Cursor).
set -euo pipefail

if command -v cargo >/dev/null 2>&1; then
  return 0 2>/dev/null || exit 0
fi

if [[ -f "${HOME}/.cargo/env" ]]; then
  # shellcheck disable=SC1091
  source "${HOME}/.cargo/env"
fi

if ! command -v cargo >/dev/null 2>&1; then
  echo "Rust toolchain not found. Install from https://rustup.rs" >&2
  return 1 2>/dev/null || exit 1
fi
