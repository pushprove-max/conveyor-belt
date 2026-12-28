# SPDX-License-Identifier: Apache-2.0
"""Count CLI calls made in a card directory during one step."""
import datetime as dt
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from statistics import median

from .locks import held
from .snapshot.facts import writeatomic

METRICS = ("calls", "tokens", "seconds")


def timestamp(value):
    return dt.datetime.fromisoformat(value).timestamp()


def rollouts(home, folder, start, end, resumed=""):
    day = dt.date.fromtimestamp(start)
    paths = {Path(resumed)} if resumed else set()
    while day <= dt.date.fromtimestamp(end):
        paths.update((home / "sessions" / day.strftime("%Y/%m/%d")).glob("rollout-*.jsonl"))
        day += dt.timedelta(days=1)
    for path in paths:
        yield from rollout(path, folder, start, end)


def rollout(path, folder, start, end):
    try:
        if path.stat().st_mtime < start:
            return
        stream = path.open()
    except FileNotFoundError:
        # Other cards remove their completed rollouts during the scan.
        return
    with stream:
        line = stream.readline()
        if folder not in line:
            return
        meta = json.loads(line)["payload"]
        if meta["cwd"] != folder:
            return
        source = meta["source"]
        if isinstance(source, dict):
            source = source.get("subagent", source)
            if isinstance(source, dict):
                source = source.get("other", json.dumps(source, sort_keys=True))
        began = None
        for line in stream:
            if '"token_usage_record"' not in line and '"task_started"' not in line:
                continue
            event = json.loads(line)
            at = timestamp(event["timestamp"])
            if event["type"] == "event_msg" and event["payload"].get("type") == "task_started":
                began = at
            elif event["type"] == "token_usage_record":
                if start <= at <= end:
                    if began is None:
                        raise ValueError(f"{path}: missing task_started")
                    yield source, event["payload"]["usage"]["total_tokens"], at - began
                began = at


def streamed(cli, path, start, end, project):
    """The CLI streams even when session persistence is off. Claude can also save sidechains."""
    paths = [path]
    if cli == "claude" and project:
        paths.extend(p for p in Path(project).rglob("*.jsonl") if p.stat().st_mtime >= start)
    messages = {}
    for file in paths:
        began = start
        session = None
        with file.open() as stream:
            for line in stream:
                event = json.loads(line)
                typ = event.get("type")
                stamp = event.get("timestamp") or event.get("written_at")
                at = (timestamp(stamp) if isinstance(stamp, str) else stamp / 1000) if stamp else end
                if file != path and not start <= at <= end:
                    continue
                if typ in ("step_start", "user"):
                    began = at
                if cli == "claude" and typ == "assistant":
                    msg = event["message"]
                    kind = "subagent" if event.get("parent_tool_use_id") or event.get("isSidechain") else "exec"
                    u = msg["usage"]
                    tokens = sum(u.get(k, 0) for k in ("input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
                    key = msg["id"]
                    messages[key] = kind, tokens, messages[key][2] if key in messages else max(0, at - began)
                    began = at
                elif cli == "opencode" and typ == "step_finish":
                    session = session or event["sessionID"]
                    u = event["part"]["tokens"]
                    tokens = u["input"] + u["output"] + u["reasoning"] + u["cache"]["read"] + u["cache"]["write"]
                    yield "exec" if session == event["sessionID"] else "subagent", tokens, at - began
                elif cli == "antigravity" and event.get("event") == "step_update":
                    step = event["step_update"]
                    if step["state"] == "DONE" and step.get("usage"):
                        u = step["usage"]
                        tokens = u["input_tokens"] + u["output_tokens"]
                        if u.get("cache_read_tokens", 0) > u["input_tokens"]:
                            tokens += u["cache_read_tokens"]
                        yield step.get("agent") or "exec", tokens, at - began
                        began = at
    yield from messages.values()


def counts(events):
    result = {}
    for kind, tokens, seconds in events:
        row = result.setdefault(kind, dict.fromkeys(METRICS, 0))
        row["calls"] += 1
        row["tokens"] += tokens
        row["seconds"] += seconds
    return result


def compare(before, after):
    old, new = ({k: median(r[k] for r in rows) for k in METRICS} for rows in (before, after))
    return {k: [old[k], new[k]] for k in METRICS if new[k] > 1.25 * old[k]}


def notice(alert):
    if "rise" in alert:
        reason = ", ".join(f"{k} from {a:g} to {b:g}" for k, (a, b) in alert["rise"].items())
        reason += ". Engine commits " + ", ".join(alert["landings"])
    else:
        reason = f"{alert['calls']} calls, {alert['tokens']:,} tokens, {alert['seconds']:.3f} seconds waiting"
    return {**alert, "reason": reason}


def sample(rows, card, engine):
    row = next((r for r in rows if r["card"] == card), None)
    if row is None:
        row = dict.fromkeys(METRICS, 0)
        row.update(card=card, engine=engine)
        rows.append(row)
        del rows[:-40]
    return row


def record(state, card, step, cli, engine, kinds, main):
    rows = state.setdefault("history", {}).setdefault(f"{cli} {step}", [])
    alerts = state.setdefault("alerts", {})
    row = sample(rows, card, engine)
    # A CLI introduced by the update has no earlier same-CLI samples. Measure its
    # extra sessions per card across the switch, separately from the main session.
    steps = state.setdefault("children", {}).setdefault(step, [])
    children = sample(steps, card, engine).setdefault("tools", {}).setdefault(cli, dict.fromkeys(METRICS, 0))
    for kind, amounts in kinds.items():
        for key in METRICS:
            row[key] += amounts[key]
        name = f"{cli} {step} {kind}"
        if kind == "exec":
            continue
        for key in METRICS:
            children[key] += amounts[key]
        if name in state.get("allowed", []):
            continue
        alert = alerts.setdefault(name, dict.fromkeys(METRICS, 0) | {"card": card, "title": name})
        if alert["card"] == card:
            for key in METRICS:
                alert[key] += amounts[key]
    check_rise(state, rows, f"{cli} {step}", main)
    if len(steps) == 40 and steps[29]["engine"] != steps[30]["engine"]:
        for tool in {key for r in steps[30:] for key in r["tools"]}:
            if not any(tool in r["tools"] for r in steps[:30]):
                samples = [dict(r, **r["tools"].get(tool, {})) for r in steps]
                check_rise(state, samples, f"{tool} {step} child sessions", main)


def check_rise(state, rows, label, main):
    if len(rows) != 40 or rows[29]["engine"] == rows[30]["engine"]:
        return
    rise = compare(rows[:30], rows[30:])
    name = f"{label} rise {rows[30]['engine']}"
    alerts = state["alerts"]
    if rise and name not in alerts and state.get("dismissed", {}).get(name) != rows[30]["card"]:
        span = f"{rows[29]['engine']}..{rows[30]['engine']}"
        commits = subprocess.run(["git", "-C", main, "log", "--first-parent", "--format=%h %s", span],
                                 capture_output=True, text=True, check=False)
        landings = commits.stdout.splitlines() if commits.returncode == 0 else [f"{span} ({commits.stderr.strip()})"]
        alerts[name] = {"title": name, "card": rows[30]["card"], "rise": rise, "landings": landings}


def update(path, change):
    with held(str(path) + ".lock"):
        state = json.loads(path.read_text()) if path.exists() else {}
        change(state)
        if not writeatomic(path, json.dumps(state, allow_nan=False)):
            raise OSError(f"could not save {path}")


if __name__ == "__main__":
    file = Path(sys.argv[1])
    if sys.argv[2] == "allow":
        def allow(state):
            name = sys.argv[3]
            if name not in state.get("alerts", {}):
                sys.exit(f"No open cost notice for {name}")
            alert = state["alerts"].pop(name)
            if "rise" in alert:
                state.setdefault("dismissed", {})[name] = alert["card"]
            else:
                state.setdefault("allowed", []).append(name)
        update(file, allow)
    else:
        folder, step, since, revision, cli, output, resumed, project, main = sys.argv[2:]
        if cli == "codex":
            root = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex"))
            observed = counts(rollouts(root, folder, float(since), time.time(), resumed))
        else:
            observed = counts(streamed(cli, Path(output), float(since), time.time(), project))
        if not observed:
            sys.exit(f"No {cli} session usage for {folder} {step} ({output})")
        update(file, lambda state: record(state, Path(folder).name, step, cli, revision, observed, main))
