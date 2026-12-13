# SPDX-License-Identifier: Apache-2.0
"""Codex app-server fixture. Hold the stream at two page boundaries."""
import json
import os
import sys
from pathlib import Path

root = Path(os.environ["STUB"])
mode = (root / "mode").read_text().strip()
if "generate-json-schema" in sys.argv:
    with (root / "probes").open("a") as log:
        print("probe", file=log)
    Path(sys.argv[-1], "ServerNotification.json").write_text('["item/agentMessage/delta"]')
    sys.exit()


def notify(method, **params):
    print(json.dumps({"method": method, "params": params}), flush=True)


home = Path(os.environ["CODEX_HOME"])
assert not (home / "config.toml").exists()
assert (home / "sessions").is_symlink()
(root / "server").write_text(json.dumps({"args": sys.argv, "cwd": os.getcwd(),
                                        "server": os.getpid(), "adapter": os.getppid()}))
for line in sys.stdin:
    request = json.loads(line)
    method = request["method"]
    (root / method.replace("/", "-")).write_text(line)
    if method == "initialize" and mode == "fallback":
        print(json.dumps({"id": request["id"], "error": {"code": -1}}), flush=True)
        break
    if method == "initialized":
        continue
    if method == "turn/interrupt":
        break
    if method == "turn/start" and mode == "drop":
        break
    print(json.dumps({"id": request["id"], "result": {"thread": {"id": "th-live"},
                                                       "turn": {"id": "turn"}}}), flush=True)
    if method != "turn/start":
        continue
    for name in ("a.txt", ".conveyor/test-links.json"):
        notify("item/completed", item={"id": name, "type": "commandExecution", "command": "cat " + name,
                                       "exitCode": 0, "aggregatedOutput": "read"})
    for i in range(50):
        notify("item/agentMessage/delta", itemId="page",
               delta=("<html><style></style><body>" if not i else "") + f"<p>{i}</p>")
        if mode == "stop":
            break
        if mode == "live" and i in (0, 25):
            with (root / f"gate{i}").open() as gate:
                gate.readline()
    if mode == "stop":
        continue
    notify("item/completed", item={"type": "agentMessage", "id": "page", "text": (root / "pl-answer").read_text()})
    resumed = (root / "thread-resume").exists()
    notify("thread/tokenUsage/updated", tokenUsage={"total": {"inputTokens": 1100 if resumed else 1000,
                                                             "cachedInputTokens": 200,
                                                             "outputTokens": 110 if resumed else 100}})
    notify("turn/completed", turn={"id": "turn", "status": "completed"})
    break
