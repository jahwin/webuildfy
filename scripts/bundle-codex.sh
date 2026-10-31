#!/usr/bin/env bash
# Optional native Codex sidecar. No package manager or JS runtime is required.
set -euo pipefail

DESTINATION="${1:?Usage: bundle-codex.sh destination-directory}"
CODEX_SOURCE="${WEBUILDFY_CODEX_BIN:-}"
if [[ -z "$CODEX_SOURCE" ]]; then
  echo "Codex is not bundled. Users can install the official native Codex CLI or set its path in Coding Agent settings."
  exit 0
fi
if [[ "$CODEX_SOURCE" != /* || ! -f "$CODEX_SOURCE" || ! -x "$CODEX_SOURCE" ]]; then
  echo "WEBUILDFY_CODEX_BIN must point to the official native Codex executable using an absolute path." >&2
  exit 1
fi
if [[ "$(file -Lb "$CODEX_SOURCE")" != *Mach-O* ]]; then
  echo "Bundle the official native macOS Codex binary, not a package-manager launcher." >&2
  exit 1
fi
"$CODEX_SOURCE" --version
mkdir -p "$DESTINATION"
cp -L "$CODEX_SOURCE" "$DESTINATION/codex"
chmod +x "$DESTINATION/codex"
# A copied Mach-O must have a valid signature at its destination, including for
# direct SwiftPM development launches. Release packaging can sign it again.
codesign --force --sign - "$DESTINATION/codex"
"$DESTINATION/codex" --version
echo "Bundled native Codex in $DESTINATION/codex"
