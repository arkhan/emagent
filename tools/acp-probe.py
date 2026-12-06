#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Probe an ACP agent: initialize, session/new, and optionally one prompt.

Stdlib only. Each step waits for the reply to the step before it.
Writes the raw traffic as JSONL to --out and prints a summary.

  tools/acp-probe.py --out probe.jsonl -- npx -y @agentclientprotocol/codex-acp
  tools/acp-probe.py --prompt "say hi" -- agy acp
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import threading
import queue
import time

CLIENT_CAPS = {
    "fs": {"readTextFile": True, "writeTextFile": True},
    "terminal": True,
    "session": {"configOptions": {"boolean": {}}},
}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="probe.jsonl")
    ap.add_argument("--cwd", default=None)
    ap.add_argument("--prompt", default=None)
    ap.add_argument("--timeout", type=float, default=60)
    ap.add_argument("--allow", action="store_true", help="answer permission requests with allow_once (default: reject_once)")
    ap.add_argument("--client-meta", default=None, help="JSON object for clientCapabilities._meta")
    ap.add_argument("--no-terminal", action="store_true", help="do not advertise the terminal capability")
    ap.add_argument("--linger", type=float, default=3, help="seconds to collect updates after session/new")
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.cmd[1:] if a.cmd[:1] == ["--"] else a.cmd
    caps = json.loads(json.dumps(CLIENT_CAPS))
    if a.no_terminal:
        caps.pop("terminal")
    if a.client_meta:
        caps["_meta"] = json.loads(a.client_meta)
    cwd = a.cwd or tempfile.mkdtemp(prefix="acp-probe-")
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, bufsize=1)
    inbox: "queue.Queue[dict]" = queue.Queue()
    log = open(a.out, "w")

    def reader() -> None:
        for line in proc.stdout:
            log.write(line)
            log.flush()
            try:
                inbox.put(json.loads(line))
            except json.JSONDecodeError:
                print("NON-JSON stdout:", line[:200], file=sys.stderr)

    threading.Thread(target=reader, daemon=True).start()
    threading.Thread(target=lambda: [None for _ in proc.stderr], daemon=True).start()

    next_id = [0]

    def send(method: str, params: dict) -> int:
        i = next_id[0]
        next_id[0] += 1
        msg = {"jsonrpc": "2.0", "id": i, "method": method, "params": params}
        line = json.dumps(msg)
        log.write(line + "\n")
        proc.stdin.write(line + "\n")
        proc.stdin.flush()
        return i

    def reply_to(m: dict) -> None:
        # Answer agent requests so the turn can continue.
        method = m["method"]
        if method == "session/request_permission":
            opts = m["params"]["options"]
            want = "allow_once" if a.allow else "reject_once"
            pick = next((o for o in opts if o["kind"] == want), opts[0])
            result = {"outcome": {"outcome": "selected", "optionId": pick["optionId"]}}
            print(f"  permission: {m['params']['toolCall'].get('title')!r} -> {pick['optionId']}")
            resp = {"jsonrpc": "2.0", "id": m["id"], "result": result}
        else:
            resp = {"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": f"probe: {method}"}}
        line = json.dumps(resp)
        log.write(line + "\n")
        proc.stdin.write(line + "\n")
        proc.stdin.flush()

    def wait(i: int, deadline: float):
        while time.monotonic() < deadline:
            try:
                m = inbox.get(timeout=0.2)
            except queue.Empty:
                if proc.poll() is not None:
                    return None
                continue
            if "method" in m and "id" in m:
                reply_to(m)
            elif "method" in m:
                summarize(m)
            elif m.get("id") == i:
                return m
        return None

    def summarize(m: dict) -> None:
        if m["method"] != "session/update":
            print("  notify", m["method"])
            return
        u = m["params"]["update"]
        k = u["sessionUpdate"]
        if k == "available_commands_update":
            print("  update", k, [c["name"] for c in u["availableCommands"]][:25])
        elif k.endswith("_chunk"):
            c = u.get("content", {})
            print("  update", k, repr(c.get("text", c.get("type")))[:80])
        else:
            print("  update", k, json.dumps(u)[:200])

    try:
        r = wait(send("initialize", {"protocolVersion": 1, "clientCapabilities": caps,
                                     "clientInfo": {"name": "acp-probe", "version": "0"}}),
                 time.monotonic() + a.timeout)
        if not r or "error" in r:
            print("initialize failed:", r)
            return 1
        res = r["result"]
        print("initialize:", json.dumps({k: res.get(k) for k in ("protocolVersion", "agentInfo", "agentCapabilities")})[:1500])
        print("authMethods:", [m.get("id") for m in res.get("authMethods", [])])
        r = wait(send("session/new", {"cwd": cwd, "mcpServers": []}), time.monotonic() + a.timeout)
        if not r or "error" in r:
            print("session/new failed:", r)
            return 1
        res = r["result"]
        sid = res["sessionId"]
        print("session/new keys:", list(res))
        for o in res.get("configOptions", []):
            vals = [x.get("value") for x in o.get("options", [])]
            print(f"  option {o['id']} {o['type']} {o.get('category')} current={o['currentValue']!r} {vals[:8]}")
        if "modes" in res:
            print("  modes", res["modes"]["currentModeId"], [x["id"] for x in res["modes"]["availableModes"]])
        wait(-1, time.monotonic() + a.linger)
        if a.prompt:
            t0 = time.monotonic()
            r = wait(send("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": a.prompt}]}),
                     time.monotonic() + a.timeout)
            print(f"prompt reply after {time.monotonic() - t0:.1f}s:", json.dumps(r)[:400])
        return 0
    finally:
        try:
            proc.stdin.close()
        except OSError:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.terminate()
        log.close()


if __name__ == "__main__":
    sys.exit(main())
