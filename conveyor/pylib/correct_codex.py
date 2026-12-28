# SPDX-License-Identifier: Apache-2.0
"""Offline correction of Codex thread totals. Run with all project writers stopped."""
import argparse
import gzip
import json
import os
import sqlite3
from collections import defaultdict
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace

from . import locks, nofollow, schema, state, tables, views
from .snapshot import healthin, parts, records

ENGINE_REPO = Path(__file__).resolve().parents[2]
ROUND_FIX = "5d274526488dec1f99f2dcb837c7106d271440b5"


def fixed_engines(commits):
    if not commits:
        return set()
    repo = SimpleNamespace(main=ENGINE_REPO)
    if parts.git(repo, "rev-parse", "--is-shallow-repository") != "false\n":
        raise ValueError(f"{ENGINE_REPO}: need a full Conveyor Git checkout to check engine ancestry")
    descendants = parts.git(repo, "rev-list", "--ancestry-path", f"^{ROUND_FIX}", "--stdin",
                            data="".join(c + "\n" for c in commits).encode())
    if descendants is None:
        raise ValueError(f"{ENGINE_REPO}: git rev-list failed for the recorded engines and {ROUND_FIX}")
    return {ROUND_FIX, *descendants.splitlines()}


def incoming(u):
    return u["input"] + u.get("write", 0) + u["read"]


def thread_id(step, plan_output):
    thread = step.get("cxThread") or step.get("thread") or step.get("thread_id") or step.get("threadId")
    if isinstance(thread, dict):
        thread = thread["id"]
    if not thread and plan_output and plan_output.exists():
        with plan_output.open() as stream:
            for line in stream:
                event = json.loads(line)
                if event.get("type") == "thread.started":
                    return event["thread_id"]
    return thread


def correct(step, history, thread, price, windows):
    original = step.get("codexCorrection", {})
    u = original.get("usage", step["usage"])
    stats = step.get("stats") or {}
    calls = stats.get("calls") or step.get("calls") or sum(stats.get("tools", {}).values())
    window = step.get("model_context_window") or stats.get("model_context_window") or windows[step["model"]]
    if type(window) is not int or window <= 0 or type(calls) is not int or calls < 0:
        raise ValueError("invalid Codex context window or call count")
    limit = max(1, calls) * window
    previous = history[-1][0] if history else None
    # Older Codex review records predate cache writes.
    counts = {"write": 0, "write1h": 0, **u}
    if any(type(x) is not int or x < 0 for x in counts.values()):
        raise ValueError("invalid Codex token count")
    history.append((counts, incoming(u) / max(1, calls)))
    if original:
        return
    over = incoming(u) > limit
    delta = None
    if previous and all(counts[k] >= previous[k] for k in previous):
        delta = {k: counts[k] - previous[k] for k in u}
    growth = len(history) >= 3 and history[-1][1] > history[-2][1] + history[-3][1]
    proved = delta is not None and (thread or (calls and (over or growth)))
    missing = not previous and (step.get("fixSession") == "resume" or step.get("resumedFix"))
    if not over and delta is None and not missing:
        return
    info = {"usage": u, "tokens": step["tokens"], "usd": step["usd"] if "usd" in step else price(step)}
    step["codexCorrection"] = info
    if proved:
        step["usage"] = delta
        step["tokens"] = dict(step["tokens"], codex=delta["input"] + delta.get("write", 0) + delta["output"])
        if "cacheHit" in stats:
            info["cacheHit"] = stats["cacheHit"]
            total = incoming(delta)
            stats["cacheHit"] = round(delta["read"] / total, 3) if total else None
    if not proved or incoming(step["usage"]) > limit:
        low = delta if delta is not None and incoming(delta) <= limit else dict.fromkeys(u, 0)
        info.update(estimate=True, lower=low, upper=u, lowerUsd=price(dict(step, usage=low)), upperUsd=info["usd"])
    if proved and "usd" in step:
        step["usd"] = price(step)


def rounds(row):
    if isinstance(row.get("step"), dict):
        yield row["step"]
        return
    step = row.get("spent") or row
    yield step
    if isinstance(step.get("judge"), dict):
        yield step["judge"]
    yield from step.get("alsoUsed") or []


def backup(path, data=None):
    base = path.with_name(path.name + ".before-codex")
    dest = base
    generation = 0
    while True:
        try:
            out = dest.open("xb")
            break
        except FileExistsError:
            generation += 1
            dest = base.with_name(f"{base.name}.{generation}")
    with out:
        os.fchmod(out.fileno(), 0o600)
        if data is None:
            # Include committed WAL pages in the database copy.
            with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as src, closing(sqlite3.connect(dest)) as db:
                src.backup(db)
        else:
            out.write(data)
            out.flush()
        tables.flushed(out.fileno())
    tables.dirflushed(path.parent)


def migrate(folder, prices, windows):
    dashboard = healthin.dashboard(SimpleNamespace(code=str(Path(__file__).resolve().parents[1])))

    def price(step):
        result = dashboard.work_cost({"steps": [step], "prices": prices, "exact": True})
        return result["usd"] if result["state"] == "known" else None

    archive = folder / "archive"
    plans = folder / "plans"
    ledger = plans / "spend.jsonl"
    paths = [archive / name for src in ("cards", "retried") for name in records.archnames(archive, src)]
    paths.extend([folder / "cards.jsonl", folder / "retried.jsonl", archive / "ended.jsonl",
                  archive / "recent.jsonl", ledger])
    changes = defaultdict(dict)
    copies = defaultdict(list)
    cards = defaultdict(dict)
    engines = defaultdict(dict)
    stamps = {}
    for source_index, path in enumerate(paths):
        if not path.exists():
            continue
        stamps[path] = records.archstat(path)
        with (gzip.open if path.suffix == ".gz" else open)(path, "rb") as stream:
            for n, raw in enumerate(stream, 1):
                if not raw.strip():
                    continue
                try:
                    row = json.loads(raw)
                    if not isinstance(row, dict):
                        raise TypeError("expected an object")
                    if not row.get("step"):
                        continue
                    if not schema.date(row["time"]):
                        raise ValueError("invalid time")
                    if row["time"] < "2026-12-02":
                        continue
                    if path != ledger and row.get("card") and row["step"] in (*views.daysteps(), "blocked", "landed"):
                        key = (row["time"], row["step"], row.get("model"), row.get("sec"))
                        cards[row["card"]][key] = row
                    if row["step"] in ("worktree", "start") and "engine" in row:
                        if not schema.commit(row["engine"]):
                            raise ValueError("invalid engine commit")
                        engines[row["card"]][row["time"], source_index, n] = row["engine"]
                        continue
                    for i, step in enumerate(rounds(row)):
                        if not step.get("usage") or not (step.get("cli") == "codex" or
                                (not step.get("cli") and (step.get("tokens") or {}).get("codex"))):
                            continue
                        key = (row["time"], row.get("card"), row.get("plan"), row.get("run"),
                               row.get("review"), row.get("seat"), step.get("step"), step.get("model"),
                               step.get("sec"), i)
                        copies[key].append((path, n, row, step))
                except (KeyError, ValueError, TypeError, AttributeError) as e:
                    raise ValueError(f"{path}:{n}: {e}") from e

    fixed = fixed_engines({sha for changeset in engines.values() for sha in changeset.values()})
    histories = defaultdict(list)
    affected = set()
    estimates = []
    plan_costs = {}
    for key in sorted(copies, key=lambda k: k[0]):
        path, n, row, step = copies[key][0]
        try:
            # A worktree keeps its engine until a start line records a switch.
            versions = engines.get(row.get("card"), {})
            position = row["time"], paths.index(path), n
            at = max((t for t in versions if t <= position), default=None)
            if step.get("cxThread") or (at is not None and versions[at] in fixed):
                continue
            output = None
            if path == ledger and "run" in row:
                if not row["plan"].isalnum() or type(row["run"]) is not int:
                    raise ValueError("invalid plan or run")
                output = plans / row["plan"] / "runs" / f"{row['run']}.out"
            thread = thread_id(step, output)
            kind = step.get("step")
            group = thread or (row.get("card"), row.get("plan"), step.get("model"),
                               "build" if kind == "fix" else kind)
            history = histories[group]
            if not thread and (kind not in ("fix", "plan") or step.get("fixSession") in ("fresh", "lost")
                               or step.get("resumeLost") or "review" in row):
                history.clear()
            correct(step, history, thread, price, windows)
            info = step.get("codexCorrection")
            if not info:
                continue
            if info.get("estimate"):
                estimates.append(info)
            if path == ledger:
                cost = row["usd"]
                if step["usage"] != info["usage"] and "originalUsd" not in row:
                    cost = price(step)
                    cost = round(cost, 4) if cost is not None else None
                if output and step["usage"] != info["usage"]:
                    plan_costs[row["plan"], row["run"]] = cost
            else:
                affected.add(row["card"])
            for source, number, record, part in copies[key]:
                if part is not step:
                    for field in ("usage", "tokens", "stats", "codexCorrection", "usd"):
                        if field in step:
                            part[field] = step[field]
                if source == ledger:
                    record.setdefault("originalUsd", record["usd"])
                    record["usd"] = cost
                changes[source][number] = record
        except (KeyError, ValueError, TypeError, AttributeError) as e:
            raise ValueError(f"{path}:{n}: {e}") from e

    for plan in {p for p, run in plan_costs}:
        for name in ("messages.jsonl", "events.jsonl"):
            path = plans / plan / name
            if not path.exists():
                continue
            stamps[path] = records.archstat(path)
            with path.open() as stream:
                for n, raw in enumerate(stream, 1):
                    item = json.loads(raw)
                    pair = plan, item.get("run")
                    if pair in plan_costs and "usd" in item and item["usd"] != plan_costs[pair]:
                        item["originalUsd"] = item["usd"]
                        item["usd"] = plan_costs[pair]
                        changes[path][n] = item

    for card in sorted(affected):
        lines = sorted(cards[card].values(), key=lambda r: r["time"])
        landed = next((r["time"] for r in lines if r["step"] == "landed"), None)
        steps = views.steps(views.records(b"\n".join(json.dumps(r).encode() for r in lines)))
        costs = [price(s) for s in steps]
        if None in costs:
            print(card, "unpriced", [(s["step"], s.get("model")) for s, c in zip(steps, costs) if c is None])
            continue
        terms = [f"{s['step']} ${c:.8f}" for s, c in zip(steps, costs)]
        print(card, " + ".join(terms), f"= ${sum(costs):.2f}")
        if landed:
            print(card, f"through landing ${sum(c for s, c in zip(steps, costs) if s['time'] <= landed):.2f}")
    print(folder, len(estimates), "estimates", round(sum(x["upperUsd"] for x in estimates if x["upperUsd"] is not None), 2),
          "USD,", sum(x["upperUsd"] is None for x in estimates), "unpriced")
    changed = 0
    for path, updates in changes.items():
        data = path.read_bytes()
        compressed = path.suffix == ".gz"
        lines = (gzip.decompress(data) if compressed else data).splitlines(keepends=True)
        count = 0
        for n, row in updates.items():
            if json.loads(lines[n-1]) != row:
                lines[n-1] = (json.dumps(row, separators=(",", ":")) + "\n").encode()
                count += 1
        if not count:
            continue
        if stamps[path] != records.archstat(path):
            raise ValueError(f"{path} changed during correction")
        if not changed and (folder / "state.db").exists():
            backup(folder / "state.db")
        backup(path, data)
        body = b"".join(lines)
        fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            nofollow.replace_atomic(fd, path.name, gzip.compress(body) if compressed else body,
                                    sync=tables.flushed, mode=path.stat().st_mode & 0o777, check_existing=True)
        finally:
            os.close(fd)
        changed += count
    if changed and (folder / "state.db").exists() and state.main(["state.py", str(folder), "--rebuild"]):
        raise ValueError(f"{folder}: state --rebuild failed")
    print(folder, changed, "lines changed")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", help="Codex models_cache.json")
    parser.add_argument("--project", nargs=2, metavar=("STATE", "PACK"), action="append", required=True)
    args = parser.parse_args(argv)
    windows = {}
    for model in json.loads(Path(args.models).read_text())["models"]:
        window = model["context_window"]
        if "effective_context_window_percent" in model:
            window = window * model["effective_context_window_percent"] // 100
        windows[model["slug"]] = window
    for directory, pack in args.project:
        folder = Path(directory).resolve()
        prices = json.loads(Path(pack).read_text()).get("prices", {})
        if not (folder / "cards.jsonl").is_file():
            parser.error(f"{folder}: missing cards.jsonl")
        with locks.held(folder / "cards.jsonl", wait=False):
            migrate(folder, prices, windows)


if __name__ == "__main__":
    main()
