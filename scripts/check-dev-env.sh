#!/usr/bin/env bash
# Preflight before building or running the macOS app + coding agent.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WARN_ONLY="${CHECK_DEV_ENV_WARN_ONLY:-0}"

fail() {
  echo "$1" >&2
  if [[ "$WARN_ONLY" == "1" ]]; then
    echo "(continuing; CHECK_DEV_ENV_WARN_ONLY=1)" >&2
    return 0
  fi
  exit 1
}

warn() {
  echo "warning: $1" >&2
}

"$ROOT/scripts/ensure-macos-resources.sh"

if ! command -v swift >/dev/null 2>&1; then
  fail "Swift not found. Install Xcode Command Line Tools: xcode-select --install"
fi

# shellcheck disable=SC1091
source "$ROOT/scripts/ensure-rust-toolchain.sh"

if ! command -v rg >/dev/null 2>&1; then
  warn "ripgrep (rg) not in PATH — Cursor local grep/glob tools in webuildfy-agent will fail until rg is installed (brew install ripgrep)."
fi

if [[ -z "${CURSOR_API_KEY:-}" ]]; then
  warn "CURSOR_API_KEY is not set in this shell. The app reads the key from Settings → Coding Agent; env is optional for CLI agent tests."
fi

echo "Dev environment OK (Swift + Rust + macOS resources)."
