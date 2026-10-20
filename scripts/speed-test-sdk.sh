#!/usr/bin/env bash
# Time the Rust local agent vs vendored @cursor/sdk for create/warm/send/image.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/scripts/ensure-rust-toolchain.sh"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"

if [[ -z "${CURSOR_API_KEY:-}" ]]; then
  DB="$HOME/Library/Application Support/com.webuildfy.macos/webuildfy.db"
  if [[ -f "$DB" ]]; then
    eval "$(python3 - "$DB" <<'PY'
import json, os, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
row = con.execute("SELECT value FROM app_settings WHERE key='ai_settings'").fetchone()
if not row:
    raise SystemExit("ai_settings missing")
settings = json.loads(row[0])
coding = (settings.get("credentials") or {}).get("coding") or {}
key = (coding.get("cursorApiKey") or "").strip()
model = (coding.get("cursorAgentModel") or "composer-2.5").strip()
if not key:
    raise SystemExit("cursorApiKey empty")
print(f"export CURSOR_API_KEY={json.dumps(key)}")
print(f"export CURSOR_MODEL={json.dumps(model)}")
PY
)"
  fi
fi

if [[ -z "${CURSOR_API_KEY:-}" ]]; then
  echo "CURSOR_API_KEY is required (or Settings → Coding Agent)." >&2
  exit 1
fi

unset CURSOR_SDK_TRACE

echo "=== Rust cursor-sdk ==="
cargo run -p cursor-sdk --example speed_test

NODE_BIN=""
for candidate in \
  "${NVM_DIR:-$HOME/.nvm}/versions/node/v22.23.2/bin/node" \
  "${NVM_DIR:-$HOME/.nvm}/versions/node/v24.18.1/bin/node" \
  /opt/homebrew/opt/node@22/bin/node \
  /opt/homebrew/opt/node/bin/node \
  "$(command -v node || true)"; do
  if [[ -x "$candidate" ]] && "$candidate" -e 'process.exit(Number(process.versions.node.split(".")[0]) < 22)'; then
    NODE_BIN="$candidate"
    break
  fi
done

if [[ -n "$NODE_BIN" ]]; then
  if [[ -z "${CURSOR_SDK_ROOT:-}" && ! -d "$ROOT/sdk/vendor/@cursor/sdk/node_modules" ]]; then
    TS_TMP="${TMPDIR:-/tmp}/cursor-sdk-ts-speed"
    mkdir -p "$TS_TMP"
    if [[ ! -d "$TS_TMP/node_modules/@cursor/sdk" ]]; then
      echo "Installing @cursor/sdk@1.0.38 for the TypeScript comparison..."
      (cd "$TS_TMP" && PATH="$(dirname "$NODE_BIN"):$PATH" npm init -y >/dev/null && PATH="$(dirname "$NODE_BIN"):$PATH" npm install @cursor/sdk@1.0.38 zod@3 --silent)
    fi
    export CURSOR_SDK_ROOT="$TS_TMP/node_modules/@cursor/sdk"
  fi
  echo ""
  echo "=== TypeScript @cursor/sdk 1.0.38 ($("$NODE_BIN" -v)) ==="
  "$NODE_BIN" "$ROOT/scripts/speed-test-ts-sdk.mjs"
else
  echo ""
  echo "skip TypeScript speed test (Node 22+ missing)"
fi
