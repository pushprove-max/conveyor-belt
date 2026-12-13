# SPDX-License-Identifier: Apache-2.0
"""Translate one Codex app-server turn to exec JSON. Exit 3 only before turn/start."""
import json
import os
import re
import signal
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


def capable(state):
    version = subprocess.check_output(["codex", "--version"], stdin=subprocess.DEVNULL, text=True, timeout=10).split()[-1]
    if not re.fullmatch(r"[\w.+-]+", version):
        return False
    key = Path(state, "codexstream." + version)
    if key.is_file():
        value = key.read_text()
        if value in ("yes", "no"):
            return value == "yes"
    with TemporaryDirectory() as folder:
        subprocess.run(["codex", "app-server", "generate-json-schema", "--out", folder],
                       check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, timeout=20)
        schemas = list(Path(folder).rglob("*.json"))
        if not schemas:
            return False
        found = any('"item/agentMessage/delta"' in f.read_text() for f in schemas)
    key.write_text("yes" if found else "no")
    return found


def emit(kind, **fields):
    print(json.dumps(dict(type=kind, **fields)), flush=True)


def notifications(lines, thread, turn):
    for line in lines:
        msg = json.loads(line)
        p = msg.get("params", {})
        if p.get("threadId", thread) == thread and p.get("turnId", turn) == turn:
            yield msg.get("method"), p


def events(lines, thread, turn, before):
    usage = answer = None
    for method, p in notifications(lines, thread, turn):
        if method == "item/agentMessage/delta":
            emit("item.delta", item={"type": "agent_message", "id": p["itemId"], "delta": p["delta"]})
        elif method == "item/completed":
            item = p["item"]
            if item["type"] == "commandExecution":
                answer = None
                emit("item.completed", item={"type": "command_execution", "id": item["id"],
                     "command": item["command"], "exit_code": item.get("exitCode"),
                     "aggregated_output": item.get("aggregatedOutput") or ""})
            elif item["type"] == "agentMessage":
                answer = {"type": "agent_message", "id": item["id"], "text": item["text"]}
        elif method == "thread/tokenUsage/updated":
            total = p["tokenUsage"]["total"]
            usage = {"input_tokens": total["inputTokens"], "cached_input_tokens": total["cachedInputTokens"],
                     "output_tokens": total["outputTokens"]}
            # App-server reports the thread total, exec reports just this turn.
            usage = {k: v - before.get(k, 0) for k, v in usage.items()}
        elif method == "turn/completed" and p["turn"]["id"] == turn:
            if p["turn"]["status"] != "completed":
                raise ValueError(p["turn"].get("error") or p["turn"]["status"])
            if answer:
                emit("item.completed", item=answer)
            emit("turn.completed", usage=usage)
            return
    raise EOFError("server closed before turn/completed")


class Rpc:
    def __init__(self, server):
        self.server = server

    def send(self, method, params, ident=None):
        msg = {"method": method, "params": params}
        if ident is not None:
            msg["id"] = ident
        print(json.dumps(msg), file=self.server.stdin, flush=True)

    def call(self, ident, method, **params):
        self.send(method, params, ident)
        for line in self.server.stdout:
            msg = json.loads(line)
            if msg.get("id") == ident:
                if "error" in msg:
                    raise ValueError(msg["error"])
                return msg["result"]
        raise EOFError(method)


def session(server, base, model, effort, resume):
    rpc = Rpc(server)

    def stop(*_):
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        try:
            if turn:
                rpc.send("turn/interrupt", {"threadId": thread, "turnId": turn}, 4)
                server.wait(timeout=5)
        except (OSError, subprocess.TimeoutExpired):
            pass
        raise SystemExit(1)

    def timeout(*_):
        raise TimeoutError("server setup timed out")

    turn = thread = ""
    failure = 3
    signal.signal(signal.SIGTERM, stop)
    try:
        signal.signal(signal.SIGALRM, timeout)
        signal.alarm(30)
        before = (json.loads(Path(base + ".out.cxbase").read_text())["total"] or {}) if resume else {}
        rpc.call(1, "initialize", clientInfo={"name": "conveyor", "version": "1"})
        rpc.send("initialized", {})
        params = {"model": model, "cwd": os.getcwd(), "sandbox": "read-only", "approvalPolicy": "never",
                  "config": {"web_search": "disabled"}}
        if resume:
            params["threadId"] = resume
        thread = rpc.call(2, "thread/resume" if resume else "thread/start", **params)["thread"]["id"]
        signal.alarm(0)
        if not re.fullmatch(r"[a-zA-Z0-9-]+", thread) or (resume and thread != resume):
            raise ValueError("invalid thread id")
        Path(base + ".streams").touch()
        emit("thread.started", thread_id=thread)
        failure = 1
        turn = rpc.call(3, "turn/start", threadId=thread, effort=effort,
                        input=[{"type": "text", "text": sys.stdin.read()}])["turn"]["id"]
        emit("turn.started")
        events(server.stdout, thread, turn, before)
        return 0
    except (OSError, EOFError, ValueError, KeyError, TypeError, AttributeError) as exc:
        print("codex app-server:", exc, file=sys.stderr)
        return failure
    finally:
        signal.alarm(0)
        server.stdin.close()
        try:
            server.wait(timeout=1)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()


def main(state, base, model, effort, resume, *args):
    with TemporaryDirectory() as folder:
        try:
            if not capable(state):
                return 3
            # app-server rejects exec's ignore flags. Share only login and persistent rollouts.
            home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
            (home / "sessions").mkdir(parents=True, exist_ok=True)
            for name in ("auth.json", "sessions"):
                Path(folder, name).symlink_to(home / name)
            flags = [a for a in args if a not in ("--ignore-user-config", "--ignore-rules")]
            # The group gets TERM together. Let the adapter interrupt the turn first.
            mask = signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGTERM])
            try:
                server = subprocess.Popen(["codex", "app-server", *flags, "-c", "project_doc_max_bytes=0"],
                                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                                          env=dict(os.environ, CODEX_HOME=folder))
            finally:
                signal.pthread_sigmask(signal.SIG_SETMASK, mask)
        except (OSError, subprocess.SubprocessError, ValueError, IndexError) as exc:
            print("codex app-server:", exc, file=sys.stderr)
            return 3
        return session(server, base, model, effort, resume)


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
