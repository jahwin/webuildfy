#!/usr/bin/env bash
# Live smoke test: load Cursor credentials from webuildfy.db, verify a tool-free reply.
# Override AGENT_TEST_TASK and AGENT_TEST_EXPECT to check greetings or simple questions.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-debug}"
BIN="$ROOT/target/$PROFILE/webuildfy-agent"
TIMEOUT_SEC="${AGENT_TEST_TIMEOUT:-120}"
PROJECT_PATH="${AGENT_TEST_PROJECT:-$ROOT}"

# shellcheck disable=SC1091
source "$ROOT/scripts/ensure-rust-toolchain.sh"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
BIN="$CARGO_TARGET_DIR/$PROFILE/webuildfy-agent"
if [[ "${AGENT_TEST_SKIP_BUILD:-0}" != "1" ]]; then
  "$ROOT/scripts/build-sidecars.sh" "$PROFILE"
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required for this test script." >&2
  exit 1
fi

export ROOT BIN TIMEOUT_SEC PROJECT_PATH PROFILE
exec python3 - <<'PY'
import json
import os
import sqlite3
import subprocess
import sys
import time
import threading

ROOT = os.environ["ROOT"]
BIN = os.environ["BIN"]
TIMEOUT_SEC = int(os.environ["TIMEOUT_SEC"])
PROJECT_PATH = os.environ["PROJECT_PATH"]
DB = os.path.expanduser("~/Library/Application Support/com.webuildfy.macos/webuildfy.db")

if not os.path.isfile(DB):
    print(f"FAIL: database not found at {DB}", file=sys.stderr)
    sys.exit(1)

con = sqlite3.connect(DB)
row = con.execute("SELECT value FROM app_settings WHERE key='ai_settings'").fetchone()
if not row:
    print("FAIL: ai_settings missing in app_settings", file=sys.stderr)
    sys.exit(1)

settings = json.loads(row[0])
coding = (settings.get("credentials") or {}).get("coding") or {}
api_key = (coding.get("cursorApiKey") or "").strip()
model = (coding.get("cursorAgentModel") or "composer-2.5").strip()
interaction = (coding.get("cursorInteractionPolicy") or "approve").strip()
web_fetch = (coding.get("cursorWebFetch") or "allow").strip()

if not api_key:
    print("FAIL: cursorApiKey empty in Settings → Coding Agent", file=sys.stderr)
    sys.exit(1)

print(f"Using DB credentials (key length {len(api_key)}, model {model})")
print(f"Workspace: {PROJECT_PATH}")

project_id = 900001
project = {
    "projectId": project_id,
    "projectName": os.path.basename(PROJECT_PATH.rstrip("/")) or "workspace",
    "projectPath": PROJECT_PATH,
    "primaryProjectPath": PROJECT_PATH,
    "isWorkspace": False,
    "workspaceName": "",
    "workspaceFolders": [{"name": os.path.basename(PROJECT_PATH.rstrip("/")) or "root", "path": PROJECT_PATH}],
}

credentials = {
    "runtime": os.environ.get("AGENT_TEST_RUNTIME", coding.get("cursorRuntime") or "rust"),
    "apiKey": api_key,
    "model": model,
    "interactionPolicy": interaction,
    "webFetch": web_fetch,
}

if credentials["runtime"] == "bridge":
    credentials.update(interactionPolicy="approve", webFetch="allow", outsideCommands="")

task = os.environ.get("AGENT_TEST_TASK") or (
    "Smoke test only. Reply with exactly the single word PONG and nothing else. "
    "Do not run shell, read files, or use any tools."
)
expected = os.environ.get("AGENT_TEST_EXPECT", "PONG").strip()
context_items = json.loads(os.environ.get("AGENT_TEST_CONTEXT_ITEMS", "[]"))
preview_url = os.environ.get("AGENT_TEST_PREVIEW_URL", "")

proc = subprocess.Popen(
    [BIN],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    text=True,
    bufsize=1,
    cwd=ROOT,
)

lines: list[str] = []

def read_stdout():
    assert proc.stdout is not None
    for line in proc.stdout:
        lines.append(line.rstrip("\n"))

reader = threading.Thread(target=read_stdout, daemon=True)
reader.start()

def send(msg: dict):
    assert proc.stdin is not None
    proc.stdin.write(json.dumps(msg) + "\n")
    proc.stdin.flush()

t0 = time.perf_counter()

send({"cmd": "prepare", "id": "prepare", "project": project, "credentials": credentials})

prepare_ok = False
configure_ok = False
run_sent = False
run_ok = False
run_id = None
first_activity = None
task_sent_at = None
task_accepted_at = None
cursor_received_at = None
finished = False
summary = ""
error_msg = ""
final_status = ""
processed = 0
seen_bridge_ready = False
unexpected_tools = set()

deadline = t0 + TIMEOUT_SEC

while time.perf_counter() < deadline:
    while processed < len(lines):
        raw = lines[processed]
        processed += 1
        try:
            evt = json.loads(raw)
        except json.JSONDecodeError:
            continue
        kind = evt.get("kind")
        if kind == "ready":
            continue
        if kind == "reply":
            rid = evt.get("id")
            if rid == "prepare" and evt.get("ok"):
                if not prepare_ok:
                    prepare_ok = True
                    print(f"project session ready (+{(time.perf_counter()-t0):.2f}s)")
                    send({"cmd": "configure", "id": "cfg", "project": project, "credentials": credentials})
            elif rid == "prepare" and not evt.get("ok"):
                error_msg = evt.get("error") or "project preparation failed"
                finished = True
                break
            elif rid == "cfg" and evt.get("ok"):
                if not configure_ok:
                    configure_ok = True
                    print(f"configure OK (+{(time.perf_counter()-t0):.2f}s)")
                if not run_sent:
                    run_sent = True
                    task_sent_at = time.perf_counter()
                    send({"cmd": "run", "id": "run", "projectId": project_id, "task": task,
                          "contextItems": context_items, "previewUrl": preview_url})
            elif rid == "run" and evt.get("ok"):
                if not run_ok:
                    run_ok = True
                    data = evt.get("data") or {}
                    run_id = data.get("runId")
                    task_accepted_at = time.perf_counter()
                    print(f"run accepted runId={run_id} (+{(task_accepted_at-task_sent_at):.3f}s after send)")
            elif rid == "run" and not evt.get("ok"):
                error_msg = evt.get("error") or "run rejected"
                finished = True
                break
        elif kind == "event":
            payload = evt.get("payload") or {}
            if payload.get("type") == "webuildfy-ui":
                for activity in payload.get("activities") or []:
                    if activity.get("title") == "Cursor is working" and cursor_received_at is None:
                        cursor_received_at = time.perf_counter()
                        print(f"Cursor accepted task (+{(cursor_received_at-task_sent_at):.3f}s after send)")
                    if activity.get("kind") == "tool" and activity.get("id") != "connection":
                        unexpected_tools.add(activity.get("title") or activity.get("id") or "Unknown tool")
                if first_activity is None:
                    first_activity = time.perf_counter() - t0
                    print(f"first UI activity (+{first_activity:.2f}s)")
                status = payload.get("lastCommandSummaryStatus")
                if status in ("done", "error"):
                    summary = payload.get("lastCommandSummary") or ""
                    finished = True
                    final_status = status
                    print(f"run finished status={status} (+{(time.perf_counter()-t0):.2f}s)")
                    if summary:
                        preview = summary.strip().replace("\n", " ")[:160]
                        print(f"summary: {preview}")
                    break
            if payload.get("type") == "webuildfy-bridge-setup":
                phase = payload.get("phase")
                if phase == "ready" and not seen_bridge_ready:
                    seen_bridge_ready = True
                    print(f"bridge setup: {phase}")
    if finished:
        break
    time.sleep(0.05)

if run_id:
    send({"cmd": "stop", "id": "stop", "projectId": project_id, "runId": run_id})
send({"cmd": "shutdown", "id": "shutdown"})

try:
    proc.wait(timeout=15)
except subprocess.TimeoutExpired:
    proc.kill()

reader.join(timeout=2)
elapsed = time.perf_counter() - t0

if proc.stderr:
    err_tail = proc.stderr.read() or ""
    if err_tail.strip():
        print("stderr (tail):", err_tail.strip()[-12000:], file=sys.stderr)

print("")
print("--- timing ---")
print(f"total: {elapsed:.2f}s")
if first_activity is not None:
    print(f"time_to_first_activity: {first_activity:.2f}s")
if task_sent_at is not None and task_accepted_at is not None:
    print(f"ui_task_accept: {task_accepted_at-task_sent_at:.3f}s")
if task_sent_at is not None and cursor_received_at is not None:
    print(f"cursor_task_accept: {cursor_received_at-task_sent_at:.3f}s")

ok = (
    prepare_ok
    and configure_ok
    and run_ok
    and finished
    and not error_msg
    and final_status == "done"
    and expected.casefold() in summary.casefold()
    and bool(summary.strip())
    and not unexpected_tools
)
if not ok:
    print("FAIL: agent smoke test did not complete successfully", file=sys.stderr)
    if error_msg:
        print(f"error: {error_msg}", file=sys.stderr)
    if unexpected_tools:
        print(f"Unexpected tool activity: {', '.join(sorted(unexpected_tools))}", file=sys.stderr)
    sys.exit(1)

if elapsed > 90:
    print("WARN: run slower than 90s — check network or model load", file=sys.stderr)

print("PASS: coding agent replied without tool activity")
PY
