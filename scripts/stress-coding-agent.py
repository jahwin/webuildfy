#!/usr/bin/env python3
"""Live stress of webuildfy-agent against a real workspace."""
from __future__ import annotations

import json
import os
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(os.environ["ROOT"])
BIN = os.environ["BIN"]
PROJECT_PATH = os.environ["PROJECT_PATH"]
TIMEOUT_SEC = float(os.environ.get("AGENT_TEST_TIMEOUT", "180"))
DB = Path.home() / "Library/Application Support/com.webuildfy.macos/webuildfy.db"
IMAGE = ROOT / "crates/cursor-sdk/tests/fixtures/red-blue.png"
PROBE = Path(PROJECT_PATH) / "webuildfy-agent-probe.txt"
PROJECT_ID = 910001


def load_credentials() -> dict:
    settings = json.loads(sqlite3.connect(DB).execute("SELECT value FROM app_settings WHERE key='ai_settings'").fetchone()[0])
    coding = (settings.get("credentials") or {}).get("coding") or {}
    key = (coding.get("cursorApiKey") or "").strip()
    if not key:
        raise SystemExit("cursorApiKey empty in Settings → Coding Agent")
    return {
        "apiKey": key,
        "model": (coding.get("cursorAgentModel") or "composer-2.5").strip(),
        "interactionPolicy": (coding.get("cursorInteractionPolicy") or "approve").strip(),
        "webFetch": (coding.get("cursorWebFetch") or "allow").strip(),
    }


class Agent:
    def __init__(self) -> None:
        env = os.environ.copy()
        extra = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/Applications/Cursor.app/Contents/Resources/app/node_modules/@vscode/ripgrep/bin",
        ]
        env["PATH"] = os.pathsep.join(extra + [env.get("PATH", "")])
        self.proc = subprocess.Popen(
            [BIN],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
            cwd=str(ROOT),
            env=env,
        )
        self.lines: list[str] = []
        self.err: list[str] = []
        threading.Thread(target=self._read, args=(self.proc.stdout, self.lines), daemon=True).start()
        threading.Thread(target=self._read, args=(self.proc.stderr, self.err), daemon=True).start()
        self.processed = 0
        self.seq = 0
        self.t0 = time.perf_counter()

    @staticmethod
    def _read(stream, bucket: list[str]) -> None:
        for line in stream:
            bucket.append(line.rstrip("\n"))

    def elapsed(self) -> float:
        return time.perf_counter() - self.t0

    def send(self, msg: dict, req_id: str | None = None) -> str:
        self.seq += 1
        req_id = req_id or f"r{self.seq}"
        msg = dict(msg)
        msg["id"] = req_id
        assert self.proc.stdin is not None
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()
        return req_id

    def wait_reply(self, req_id: str, timeout: float = 60) -> dict:
        deadline = time.perf_counter() + timeout
        while time.perf_counter() < deadline:
            for evt in self.drain():
                if evt.get("kind") == "reply" and evt.get("id") == req_id:
                    return evt
            time.sleep(0.02)
        raise TimeoutError(f"no reply for {req_id}")

    def drain(self) -> list[dict]:
        out = []
        while self.processed < len(self.lines):
            raw = self.lines[self.processed]
            self.processed += 1
            try:
                out.append(json.loads(raw))
            except json.JSONDecodeError:
                continue
        return out

    def collect_until(self, pred, timeout: float) -> tuple[list[dict], bool]:
        events: list[dict] = []
        deadline = time.perf_counter() + timeout
        while time.perf_counter() < deadline:
            batch = self.drain()
            events.extend(batch)
            if pred(events):
                return events, True
            time.sleep(0.03)
        return events, False

    def shutdown(self) -> None:
        try:
            self.send({"cmd": "shutdown"}, "shutdown")
            self.proc.wait(timeout=12)
        except Exception:
            self.proc.kill()


def project_payload() -> dict:
    name = Path(PROJECT_PATH).name
    return {
        "projectId": PROJECT_ID,
        "projectName": name,
        "projectPath": PROJECT_PATH,
        "primaryProjectPath": PROJECT_PATH,
        "isWorkspace": False,
        "workspaceName": "",
        "workspaceFolders": [{"name": name, "path": PROJECT_PATH}],
    }


def ui_events(events: list[dict], run_id: str | None = None) -> list[dict]:
    out = []
    for e in events:
        if e.get("kind") != "event":
            continue
        payload = e.get("payload") or {}
        if payload.get("type") != "webuildfy-ui":
            continue
        if run_id and payload.get("runId") != run_id:
            continue
        out.append(e)
    return out


def last_ui(events: list[dict], run_id: str | None = None) -> dict:
    items = ui_events(events, run_id)
    return (items[-1].get("payload") or {}) if items else {}


def activities(events: list[dict], run_id: str | None = None) -> list[dict]:
    out: list[dict] = []
    for payload in (e.get("payload") or {} for e in ui_events(events, run_id)):
        out.extend(payload.get("activities") or [])
    return out


def tool_names(events: list[dict], run_id: str | None = None) -> list[str]:
    names = []
    for act in activities(events, run_id):
        if act.get("kind") == "tool" and act.get("id") not in {"connection", "start", "submit", "attachments"}:
            names.append(act.get("title") or act.get("id") or "tool")
    return names


def finished(events: list[dict], run_id: str | None = None) -> bool:
    payload = last_ui(events, run_id)
    return payload.get("lastCommandSummaryStatus") in {"done", "error"}


def cursor_working(events: list[dict], run_id: str | None = None) -> bool:
    return any(a.get("title") == "Cursor is working" for a in activities(events, run_id))


def summarize(label: str, t_send: float, events: list[dict], extra: str = "", run_id: str | None = None) -> dict:
    payload = last_ui(events, run_id)
    status = payload.get("lastCommandSummaryStatus") or payload.get("status") or ""
    summary = (payload.get("lastCommandSummary") or "").strip().replace("\n", " ")[:180]
    tools = tool_names(events, run_id)
    row = {
        "label": label,
        "send_to_done_s": round(time.perf_counter() - t_send, 3) if status else None,
        "status": status,
        "summary": summary,
        "tools": tools[:12],
        "tool_count": len(tools),
        "extra": extra,
    }
    print(f"\n[{label}] status={status or 'running'} tools={len(tools)} {extra}")
    if summary:
        print(f"  summary: {summary}")
    return row


def main() -> int:
    creds = load_credentials()
    print(f"workspace: {PROJECT_PATH}")
    print(f"model: {creds['model']}")
    print(f"agent: {BIN}")
    results: list[dict] = []
    failures: list[str] = []
    agent = Agent()
    project = project_payload()

    try:
        t_prep = time.perf_counter()
        prep = agent.wait_reply(agent.send({"cmd": "prepare", "project": project, "credentials": creds}, "prepare"), 90)
        prep_s = time.perf_counter() - t_prep
        print(f"prepare: ok={prep.get('ok')} in {prep_s:.2f}s data={prep.get('data')}")
        if not prep.get("ok"):
            failures.append(f"prepare failed: {prep.get('error')}")
            return 1
        results.append({"label": "prepare", "send_to_done_s": round(prep_s, 3), "status": "done", "summary": str(prep.get("data")), "tools": [], "tool_count": 0, "extra": ""})

        cfg = agent.wait_reply(agent.send({"cmd": "configure", "project": project, "credentials": creds}, "cfg"), 20)
        print(f"configure: ok={cfg.get('ok')} in {agent.elapsed():.2f}s")
        reset = agent.wait_reply(agent.send({"cmd": "reset", "projectId": PROJECT_ID}, "reset"), 20)
        print(f"reset: ok={reset.get('ok')} err={reset.get('error')}")

        # 1) Fast text-only ping after warm.
        ping = "Reply with exactly the single word PONG. Do not use tools or read files."
        t_send = time.perf_counter()
        reply = agent.wait_reply(agent.send({"cmd": "run", "projectId": PROJECT_ID, "task": ping}, "ping"), 20)
        accept_s = time.perf_counter() - t_send
        ping_id = (reply.get("data") or {}).get("runId")
        print(f"ping accepted in {accept_s:.3f}s runId={ping_id}")
        if not reply.get("ok"):
            failures.append(f"ping run rejected: {reply.get('error')}")
        events, ok = agent.collect_until(lambda ev: finished(ev, ping_id), 90)
        row = summarize("ping", t_send, events, extra=f"ui_accept={accept_s:.3f}s", run_id=ping_id)
        row["ui_accept_s"] = round(accept_s, 3)
        results.append(row)
        if not ok or last_ui(events, ping_id).get("lastCommandSummaryStatus") != "done":
            failures.append("ping did not finish successfully")
        elif "pong" not in (last_ui(events, ping_id).get("lastCommandSummary") or "").casefold():
            failures.append("ping reply did not contain PONG")

        # 2) Image attach.
        if not IMAGE.is_file():
            failures.append(f"missing fixture {IMAGE}")
        else:
            t_send = time.perf_counter()
            img_task = (
                "Look at the attached image. Reply with the two colors from left to right, "
                "exactly like: left=COLOR right=COLOR. Do not use tools."
            )
            reply = agent.wait_reply(
                agent.send(
                    {
                        "cmd": "run",
                        "projectId": PROJECT_ID,
                        "task": img_task,
                        "contextItems": [{"kind": "image", "label": "probe.png", "path": str(IMAGE)}],
                    },
                    "image",
                ),
                30,
            )
            accept_s = time.perf_counter() - t_send
            image_id = (reply.get("data") or {}).get("runId")
            print(f"image accepted in {accept_s:.3f}s ok={reply.get('ok')} err={reply.get('error')} runId={image_id}")
            if not reply.get("ok"):
                failures.append(f"image run rejected: {reply.get('error')}")
            events, ok = agent.collect_until(lambda ev: finished(ev, image_id), 120)
            row = summarize("image", t_send, events, extra=f"ui_accept={accept_s:.3f}s", run_id=image_id)
            row["ui_accept_s"] = round(accept_s, 3)
            results.append(row)
            summary = (last_ui(events, image_id).get("lastCommandSummary") or "").casefold()
            if not ok or last_ui(events, image_id).get("lastCommandSummaryStatus") != "done":
                failures.append("image task did not finish")
            elif "red" not in summary or "blue" not in summary:
                failures.append(f"image answer missed colors: {summary[:120]}")

        # 3) Start a tool-heavy inspect, stop it, then ping again.
        inspect = (
            "Inspect src/components/common/Button.tsx and "
            "src/app/dashboard-new/reports/ReportsPage.tsx. "
            "Name the exported React components and the Button variants. "
            "Read those files; do not modify anything."
        )
        t_send = time.perf_counter()
        reply = agent.wait_reply(agent.send({"cmd": "run", "projectId": PROJECT_ID, "task": inspect}, "inspect"), 20)
        inspect_id = (reply.get("data") or {}).get("runId")
        print(f"inspect started runId={inspect_id} ok={reply.get('ok')}")
        events, saw_tools = agent.collect_until(
            lambda ev: bool(tool_names(ev, inspect_id)) or cursor_working(ev, inspect_id), 40
        )
        wait_s = time.perf_counter() - t_send
        print(f"inspect activity after {wait_s:.2f}s tools={tool_names(events, inspect_id)[:6]}")
        t_stop = time.perf_counter()
        stop = agent.wait_reply(
            agent.send({"cmd": "stop", "projectId": PROJECT_ID, "runId": inspect_id or "", "reason": "stress-test"}, "stop1"),
            20,
        )
        stop_s = time.perf_counter() - t_stop
        print(f"stop: ok={stop.get('ok')} data={stop.get('data')} in {stop_s:.3f}s")
        results.append(
            summarize(
                "stop-mid-inspect",
                t_send,
                events,
                extra=f"stop_rpc={stop_s:.3f}s saw_tools={saw_tools} stop_ok={stop.get('ok')}",
                run_id=inspect_id,
            )
        )
        if not stop.get("ok") or not (stop.get("data") or {}).get("stopped"):
            failures.append(f"stop did not report stopped: {stop}")

        # Follow-up immediately after stop — this is the reconnect/stack path.
        t_send = time.perf_counter()
        reply = agent.wait_reply(
            agent.send({"cmd": "run", "projectId": PROJECT_ID, "task": ping}, "ping2"),
            30,
        )
        accept_s = time.perf_counter() - t_send
        ping2_id = (reply.get("data") or {}).get("runId")
        print(f"post-stop ping accepted in {accept_s:.3f}s ok={reply.get('ok')} err={reply.get('error')} runId={ping2_id}")
        if not reply.get("ok"):
            failures.append(f"post-stop ping rejected: {reply.get('error')}")
        events, ok = agent.collect_until(lambda ev: finished(ev, ping2_id), 90)
        row = summarize("post-stop-ping", t_send, events, extra=f"ui_accept={accept_s:.3f}s", run_id=ping2_id)
        row["ui_accept_s"] = round(accept_s, 3)
        results.append(row)
        ping2_summary = (last_ui(events, ping2_id).get("lastCommandSummary") or "")
        if not ok or last_ui(events, ping2_id).get("lastCommandSummaryStatus") != "done":
            failures.append("post-stop ping did not finish")
        elif "pong" not in ping2_summary.casefold():
            failures.append(f"post-stop ping reply was {ping2_summary!r}")

        # 4) Empty task should fail fast.
        t_send = time.perf_counter()
        reply = agent.wait_reply(agent.send({"cmd": "run", "projectId": PROJECT_ID, "task": "   "}, "empty"), 10)
        empty_s = time.perf_counter() - t_send
        print(f"empty task: ok={reply.get('ok')} err={reply.get('error')} in {empty_s:.3f}s")
        results.append({"label": "empty-task", "send_to_done_s": round(empty_s, 3), "status": "rejected" if not reply.get("ok") else "ok", "summary": reply.get("error") or "", "tools": [], "tool_count": 0, "extra": ""})
        if reply.get("ok"):
            failures.append("empty task should have been rejected")

        # 5) Stop with nothing running.
        stop = agent.wait_reply(agent.send({"cmd": "stop", "projectId": PROJECT_ID, "reason": "noop"}, "stop2"), 10)
        print(f"stop-idle: {stop.get('data')}")
        if (stop.get("data") or {}).get("stopped"):
            failures.append("idle stop claimed a running task")
        results.append({"label": "stop-idle", "send_to_done_s": 0, "status": "ok", "summary": str(stop.get("data")), "tools": [], "tool_count": 0, "extra": ""})

        # 6) Complicated write: unique probe file, then delete it.
        nonce = f"probe-{int(time.time())}"
        if PROBE.exists():
            PROBE.unlink()
        write_task = (
            f"Create the file webuildfy-agent-probe.txt in the project root containing exactly "
            f"this one line and nothing else: {nonce}\n"
            "Do not change any other files. After writing, stop."
        )
        t_send = time.perf_counter()
        reply = agent.wait_reply(agent.send({"cmd": "run", "projectId": PROJECT_ID, "task": write_task}, "write"), 20)
        accept_s = time.perf_counter() - t_send
        write_id = (reply.get("data") or {}).get("runId")
        print(f"write accepted in {accept_s:.3f}s ok={reply.get('ok')} runId={write_id}")
        events, ok = agent.collect_until(lambda ev: finished(ev, write_id), 150)
        row = summarize("complicated-write", t_send, events, extra=f"ui_accept={accept_s:.3f}s", run_id=write_id)
        row["ui_accept_s"] = round(accept_s, 3)
        results.append(row)
        contents = PROBE.read_text() if PROBE.exists() else ""
        print(f"probe file exists={PROBE.exists()} contents={contents!r}")
        if nonce not in contents:
            failures.append("complicated write did not create the probe file with the nonce")
        if PROBE.exists():
            PROBE.unlink()

        # 7) Concurrent overflow: fire 5 inspect-style runs without waiting.
        started = 0
        rejected = 0
        run_ids = []
        t_burst = time.perf_counter()
        for i in range(5):
            rid = agent.send(
                {
                    "cmd": "run",
                    "projectId": PROJECT_ID,
                    "task": f"Count to {i+1} then reply with BURST{i}. You may read README if needed.",
                },
                f"burst{i}",
            )
            reply = agent.wait_reply(rid, 15)
            if reply.get("ok"):
                started += 1
                run_ids.append((reply.get("data") or {}).get("runId"))
            else:
                rejected += 1
                print(f"  burst{i} rejected: {reply.get('error')}")
        burst_s = time.perf_counter() - t_burst
        print(f"burst: started={started} rejected={rejected} in {burst_s:.3f}s")
        results.append({"label": "burst-5", "send_to_done_s": round(burst_s, 3), "status": "ok", "summary": f"started={started} rejected={rejected}", "tools": [], "tool_count": 0, "extra": ""})
        if started > 4:
            failures.append(f"burst started {started} runs; cap is 4")
        stop = agent.wait_reply(agent.send({"cmd": "stop", "projectId": PROJECT_ID, "all": True, "reason": "burst"}, "stop-all"), 20)
        print(f"stop-all: {stop.get('data')}")
        agent.collect_until(lambda ev: True, 1.0)

    except Exception as exc:
        failures.append(f"harness exception: {exc}")
        print(f"FAIL exception: {exc}", file=sys.stderr)
    finally:
        if PROBE.exists():
            PROBE.unlink()
        agent.shutdown()

    print("\n======== RESULTS ========")
    for row in results:
        print(
            f"{row['label']:22} {str(row.get('send_to_done_s')):>8}s  "
            f"status={row.get('status') or '-':<10} tools={row.get('tool_count', 0)}  {row.get('extra','')}"
        )
        if row.get("summary"):
            print(f"{'':22} {row['summary'][:160]}")

    err = "\n".join(agent.err)[-4000:]
    if err.strip():
        print("\n--- agent stderr (tail) ---")
        print(err)

    if failures:
        print("\nFAILURES:")
        for item in failures:
            print(f" - {item}")
        return 1
    print("\nPASS: stress scenarios completed")
    return 0


def main_three() -> int:
    creds = load_credentials()
    print(f"workspace: {PROJECT_PATH}")
    print(f"model: {creds['model']}")
    failures: list[str] = []
    agent = Agent()
    project = project_payload()
    try:
        prep = agent.wait_reply(agent.send({"cmd": "prepare", "project": project, "credentials": creds}, "prepare"), 90)
        print(f"prepare: ok={prep.get('ok')} in {agent.elapsed():.2f}s")
        agent.wait_reply(agent.send({"cmd": "configure", "project": project, "credentials": creds}, "cfg"), 20)
        reset = agent.wait_reply(agent.send({"cmd": "reset", "projectId": PROJECT_ID}, "reset"), 20)
        print(f"reset: ok={reset.get('ok')} err={reset.get('error')}")

        tasks = [
            {
                "id": "a",
                "task": "Reply with exactly the single word ALPHA. Do not use tools or read files.",
                "expect": "alpha",
                "contextItems": [],
            },
            {
                "id": "b",
                "task": (
                    "Read src/components/common/Button.tsx. Reply with exactly: "
                    "BUTTON variants=N where N is the number of variant class names. Do not edit files."
                ),
                "expect": "button",
                "contextItems": [],
            },
            {
                "id": "c",
                "task": "Look at the attached image. Reply with exactly: left=red right=blue. Do not use tools.",
                "expect": "red",
                "contextItems": [{"kind": "image", "label": "probe.png", "path": str(IMAGE)}],
            },
        ]

        launched = []
        t_burst = time.perf_counter()
        for spec in tasks:
            payload = {"cmd": "run", "projectId": PROJECT_ID, "task": spec["task"]}
            if spec["contextItems"]:
                payload["contextItems"] = spec["contextItems"]
            reply = agent.wait_reply(agent.send(payload, spec["id"]), 20)
            accept = time.perf_counter() - t_burst
            run_id = (reply.get("data") or {}).get("runId")
            print(f"  {spec['id']} accepted={reply.get('ok')} at +{accept:.3f}s runId={run_id} err={reply.get('error')}")
            if not reply.get("ok"):
                failures.append(f"{spec['id']} rejected: {reply.get('error')}")
            launched.append({**spec, "run_id": run_id, "accept_s": round(accept, 3), "t_send": t_burst})

        if len([row for row in launched if row.get("run_id")]) < 3:
            failures.append("did not start 3 concurrent tasks")

        events, ok = agent.collect_until(
            lambda ev: all(finished(ev, row["run_id"]) for row in launched if row.get("run_id")),
            180,
        )
        live: set[str] = set()
        max_overlap = 0
        for evt in ui_events(events):
            payload = evt.get("payload") or {}
            rid = payload.get("runId")
            if not rid:
                continue
            if payload.get("status") == "working":
                live.add(rid)
            elif payload.get("lastCommandSummaryStatus") in {"done", "error"}:
                live.discard(rid)
            max_overlap = max(max_overlap, len(live))

        print(f"\n--- three concurrent finishes ok={ok} peak_overlap={max_overlap} ---")
        for row in launched:
            payload = last_ui(events, row["run_id"])
            summary = (payload.get("lastCommandSummary") or "").strip().replace("\n", " ")
            status = payload.get("lastCommandSummaryStatus") or payload.get("status") or ""
            tools = tool_names(events, row["run_id"])
            print(
                f"{row['id']}: status={status} tools={len(tools)} accept={row['accept_s']}s "
                f"summary={summary[:120]!r}"
            )
            if status != "done":
                failures.append(f"{row['id']} did not finish (status={status})")
            elif row["expect"] not in summary.casefold():
                failures.append(f"{row['id']} missing {row['expect']!r} in {summary!r}")

        # Phase 2: three slow inspects, stop only the middle one.
        print("\n--- stop one of three ---")
        inspects = []
        t_burst = time.perf_counter()
        for i, path in enumerate([
            "src/components/common/Button.tsx",
            "src/app/dashboard-new/reports/ReportsPage.tsx",
            "package.json",
        ]):
            task = (
                f"Read {path} thoroughly. Quote the first import and the last export. "
                f"Then reply with the word KEEP{i} plus that export name. Do not edit files."
            )
            reply = agent.wait_reply(
                agent.send({"cmd": "run", "projectId": PROJECT_ID, "task": task}, f"s{i}"),
                20,
            )
            run_id = (reply.get("data") or {}).get("runId")
            print(f"  inspect{i} ok={reply.get('ok')} +{time.perf_counter()-t_burst:.3f}s runId={run_id}")
            inspects.append({"i": i, "run_id": run_id, "expect": f"keep{i}"})

        agent.collect_until(
            lambda ev: sum(1 for row in inspects if tool_names(ev, row["run_id"]) or cursor_working(ev, row["run_id"])) >= 2,
            25,
        )
        middle = inspects[1]
        t_stop = time.perf_counter()
        stop = agent.wait_reply(
            agent.send({"cmd": "stop", "projectId": PROJECT_ID, "runId": middle["run_id"], "reason": "stop-one"}, "stop-mid"),
            20,
        )
        print(f"stop middle: {stop.get('data')} in {time.perf_counter()-t_stop:.3f}s")
        events, _ = agent.collect_until(
            lambda ev: all(finished(ev, row["run_id"]) for row in inspects),
            120,
        )
        for row in inspects:
            payload = last_ui(events, row["run_id"])
            summary = (payload.get("lastCommandSummary") or "").strip().replace("\n", " ")
            status = payload.get("lastCommandSummaryStatus") or payload.get("status") or ""
            print(f"  inspect{row['i']}: status={status} summary={summary[:100]!r}")
            if row["i"] == 1:
                if "stop" not in summary.casefold() and status not in {"done", "error"}:
                    failures.append(f"middle task was not stopped: {summary!r}")
            else:
                if "stop" in summary.casefold():
                    failures.append(f"inspect{row['i']} was killed by stopping the middle task: {summary!r}")
                elif row["expect"] not in summary.casefold() and status != "done":
                    failures.append(f"inspect{row['i']} did not survive (status={status} summary={summary!r})")

        agent.wait_reply(agent.send({"cmd": "stop", "projectId": PROJECT_ID, "all": True, "reason": "cleanup"}, "stop-all"), 15)
    except Exception as exc:
        failures.append(f"harness exception: {exc}")
        print(f"FAIL exception: {exc}", file=sys.stderr)
    finally:
        agent.shutdown()

    if failures:
        print("\nFAILURES:")
        for item in failures:
            print(f" - {item}")
        return 1
    print("\nPASS: three concurrent tasks stayed independent")
    return 0


def main_tools() -> int:
    creds = load_credentials()
    print(f"workspace: {PROJECT_PATH}")
    print(f"model: {creds['model']}")
    failures: list[str] = []
    agent = Agent()
    project = project_payload()
    try:
        agent.wait_reply(agent.send({"cmd": "prepare", "project": project, "credentials": creds}, "prepare"), 90)
        agent.wait_reply(agent.send({"cmd": "configure", "project": project, "credentials": creds}, "cfg"), 20)
        agent.wait_reply(agent.send({"cmd": "reset", "projectId": PROJECT_ID}, "reset"), 20)

        task = (
            "Read src/components/common/Button.tsx only. "
            "Reply with exactly: BUTTON variants=N where N is the number of variant class names. "
            "Do not read other files, list directories, search the repo, or start subagents."
        )
        t_send = time.perf_counter()
        reply = agent.wait_reply(
            agent.send(
                {
                    "cmd": "run",
                    "projectId": PROJECT_ID,
                    "task": task,
                    "previewUrl": "http://localhost:5173/login?tab=danger",
                },
                "tools",
            ),
            20,
        )
        run_id = (reply.get("data") or {}).get("runId")
        print(f"accepted in {time.perf_counter()-t_send:.3f}s runId={run_id}")
        events, ok = agent.collect_until(lambda ev: finished(ev, run_id), 90)
        payload = last_ui(events, run_id)
        items = [
            item
            for item in (payload.get("items") or [])
            if item.get("id") not in {"connection", "start", "submit", "attachments", "done", "status"}
        ]
        unique = []
        seen = set()
        for item in items:
            key = (item.get("id"), item.get("label"))
            if key in seen:
                continue
            seen.add(key)
            unique.append(item)
        summary = (payload.get("lastCommandSummary") or "").strip().replace("\n", " ")
        print(f"status={payload.get('lastCommandSummaryStatus')} final_items={len(items)} unique={len(unique)}")
        for item in unique:
            print(f"  step id={item.get('id')} status={item.get('status')} {item.get('label')}")
        print(f"summary: {summary[:200]!r}")
        if not ok or payload.get("lastCommandSummaryStatus") != "done":
            failures.append("named-file task did not finish")
        elif "button" not in summary.casefold():
            failures.append(f"reply missing BUTTON: {summary!r}")
        extra_paths = {
            (item.get("label") or "")
            for item in unique
            if "Button.tsx" not in (item.get("label") or "")
            and (item.get("label") or "").startswith(("read ", "Using "))
        }
        if extra_paths:
            failures.append(f"read extra files: {sorted(extra_paths)}")
        if len(unique) > 4:
            failures.append(f"final step list has {len(unique)} tools for a named-file read")
        agent.wait_reply(agent.send({"cmd": "stop", "projectId": PROJECT_ID, "all": True, "reason": "cleanup"}, "stop-all"), 15)
    except Exception as exc:
        failures.append(f"harness exception: {exc}")
        print(f"FAIL exception: {exc}", file=sys.stderr)
    finally:
        agent.shutdown()

    if failures:
        print("\nFAILURES:")
        for item in failures:
            print(f" - {item}")
        return 1
    print("\nPASS: named-file task stayed on a few tools")
    return 0


if __name__ == "__main__":
    if os.environ.get("AGENT_TEST_ONLY") == "three":
        sys.exit(main_three())
    if os.environ.get("AGENT_TEST_ONLY") == "tools":
        sys.exit(main_tools())
    sys.exit(main())
