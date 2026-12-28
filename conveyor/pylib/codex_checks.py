# SPDX-License-Identifier: Apache-2.0
"""Count Codex approval checks for one exec turn, without recording tool inputs."""
import json
import sys
from collections import Counter
from datetime import datetime, timedelta
from pathlib import Path


def cause(content):
    for i in range(len(content) - 2, -1, -1):
        if content[i].get("text") == "Planned action JSON:\n":
            # Codex splits large patches across consecutive text blocks.
            parts = []
            for block in content[i + 1:]:
                if block["text"] == ">>> APPROVAL REQUEST END\n":
                    break
                parts.append(block["text"])
            action = json.loads("".join(parts))
            if action["tool"] == "apply_patch":
                return "patch"
            if action.get("sandbox_permissions") == "require_escalated":
                return "outside the sandbox"
            if action["tool"] == "exec_command":
                return "command in the sandbox"
            return "other tool"
    raise ValueError("Codex approval request has no planned action")


def local_day(stamp):
    # Python 3.9 and 3.10 require a numeric UTC offset.
    if stamp.endswith("Z"):
        stamp = stamp[:-1] + "+00:00"
    return datetime.fromisoformat(stamp).astimezone().date()


def checks(roll):
    # A resumed fix appends its turn to the build's file.
    turn = None
    with roll.open("rb") as stream:
        for line in stream:
            if b'"task_started"' in line:
                row = json.loads(line)
                event = row["payload"]
                if event.get("type") == "task_started":
                    turn = event["turn_id"]
                    started = row["timestamp"]
    if not turn:
        return
    folders = {roll.parent}
    if roll.parent.name.isdigit() and len(roll.parent.name) == 2:
        # Guardian files use the local date of the check, even across midnight.
        day, last = local_day(started), local_day(json.loads(line)["timestamp"])
        while day <= last:
            folders.add(roll.parents[3] / day.strftime("%Y/%m/%d"))
            day += timedelta(days=1)
    causes = Counter()
    for folder in folders:
        for path in folder.glob("rollout-*.jsonl"):
            try:
                stream = path.open("rb")
            except FileNotFoundError:
                continue  # Another step removed its own rollout.
            with stream:
                header = stream.readline()
                if b'"guardian"' not in header or b'"parent_thread_id"' not in header or not header.endswith(b"\n"):
                    continue
                meta = json.loads(header)["payload"]
                if meta["source"] != {"subagent": {"other": "guardian"}}:
                    continue
                if not roll.name.endswith("-" + meta["parent_thread_id"] + ".jsonl"):
                    continue
                active = False
                for line in stream:
                    event = json.loads(line)["payload"]
                    if event.get("type") == "task_started":
                        active = event["turn_attribution"]["parent_turn_id"] == turn
                    elif active and event.get("role") == "user" and b'APPROVAL REQUEST START' in line:
                        causes[cause(event["content"])] += 1
                        active = False
    return {"checks": sum(causes.values()), "causes": causes}


if __name__ == "__main__":
    print(json.dumps(checks(Path(sys.argv[1]))))
