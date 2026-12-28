# SPDX-License-Identifier: Apache-2.0
"""Count Codex approval checks for one exec turn, without recording tool inputs."""
import json
import sys
from collections import Counter, defaultdict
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


def local_time(stamp):
    # Python 3.9 and 3.10 require a numeric UTC offset.
    if stamp.endswith("Z"):
        stamp = stamp[:-1] + "+00:00"
    return datetime.fromisoformat(stamp).astimezone()


def reviewers(folder, roll=None):
    for path in folder.glob("rollout-*.jsonl"):
        try:
            stream = path.open("rb")
        except FileNotFoundError:
            continue  # Another step removed its own rollout.
        with stream:
            header = stream.readline()
            if b'"parent_thread_id"' not in header or not header.endswith(b"\n"):
                continue
            meta = json.loads(header)["payload"]
            if meta.get("thread_source") != "guardian_review" and not (
                "thread_source" not in meta and meta.get("source") == {"subagent": {"other": "guardian"}}
            ):
                continue
            if roll and not roll.name.endswith("-" + meta["parent_thread_id"] + ".jsonl"):
                continue
            yield meta, stream


def turns(stream, causes=None, wanted=None):
    # A reviewer file can cover several parent turns. Only the final cumulative
    # reading for each turn counts, even when one check needed several responses.
    groups = {}
    turn = None
    for line in stream:
        if not any(k in line for k in (b'"task_started"', b'"turn_context"', b'"token_count"', b'APPROVAL REQUEST START')):
            continue
        row = json.loads(line)
        event = row["payload"]
        if event.get("type") == "task_started":
            turn = event["turn_attribution"]["parent_turn_id"]
            group = groups.setdefault(turn, {"time": row.get("timestamp"), "checks": 0})
            group["checks"] += 1
            active = turn == wanted
        elif turn is not None:
            if row.get("type") == "turn_context":
                group["model"] = event["model"]
            elif event.get("type") == "token_count" and event.get("info"):
                group["total"] = event["info"]["total_token_usage"]
            elif active and causes is not None and event.get("role") == "user" and b'APPROVAL REQUEST START' in line:
                causes[cause(event["content"])] += 1
                active = False
    previous = Counter()
    for turn, group in groups.items():
        if "total" not in group:
            continue
        u = group.pop("total")
        read, write = u.get("cached_input_tokens", 0), u.get("cache_write_input_tokens", 0)
        total = Counter(input=max(0, u["input_tokens"] - read - write), read=read, write=write, output=u["output_tokens"])
        if any(type(n) is not int or n < previous[k] for k, n in total.items()):
            raise ValueError(f"{stream.name}: invalid cumulative reviewer usage")
        group["usage"] = {k: n - previous[k] for k, n in total.items()}
        previous = total
        if not group.get("model"):
            raise ValueError(f"{stream.name}: missing reviewer model")
        yield turn, group.pop("time"), group


def history(root):
    result = defaultdict(list)
    for folder in root.glob("????/??/??"):
        if folder.relative_to(root).as_posix() < "2026/12/01":
            continue
        for meta, stream in reviewers(folder):
            for _, stamp, part in turns(stream):
                result[meta["parent_thread_id"]].append((Path(meta["cwd"]).name, local_time(stamp).timestamp(), part))
    return result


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
        day, last = local_time(started).date(), local_time(json.loads(line)["timestamp"]).date()
        while day <= last:
            folders.add(roll.parents[3] / day.strftime("%Y/%m/%d"))
            day += timedelta(days=1)
    causes = Counter()
    parts = []
    for folder in folders:
        for _, stream in reviewers(folder, roll):
            parts.extend(part for parent, _, part in turns(stream, causes, turn) if parent == turn)
    result = {"checks": sum(causes.values()), "causes": causes}
    if parts:
        result["parts"] = parts
    return result


if __name__ == "__main__":
    print(json.dumps(checks(Path(sys.argv[1]))))
