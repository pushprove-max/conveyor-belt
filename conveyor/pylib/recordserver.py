# SPDX-License-Identifier: Apache-2.0
"""Card histories and the loop's questions about the current records."""
import contextlib
import hashlib
import json
import os
import re
import sqlite3
import sys
from pathlib import Path
from types import SimpleNamespace

from . import pickhist, progress, rowsview, schema, tables, views
from .snapshot.upnext import END, priorities, redfix, urgent

SOURCES = {"cards": tables.TABLES["cards"], **pickhist.SOURCES}
# Only progress at the top level is inert. A blocked line can name a failed step inside spent.
PICK_INERT = re.compile(rb'^\{"card":"[^"]*","issue":[0-9]+,"step":"((lint|test|review|judge|fix|rebase|fit|build|brief|worktree|deps|proof|relnotes)"|start",.*"of":"(lint|test|review|fix|rebase|fit|build|land)")')


def refresh(path, cache):
    """Called under tables.turn. A rewrite in place can leave both edges used by state.since unchanged."""
    stamp, prefix, first, cards, lines, digest = cache.get(path, (None, b"", 1, {}, [], None))
    with open(path, "rb") as f:
        st = os.fstat(f.fileno())
        key = (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
        if key == stamp:
            return cards, lines
        data = f.read()
    data = data[:data.rfind(b"\n") + 1]
    if not data.startswith(prefix):
        prefix, first, cards, lines, digest = b"", 1, {}, [], None
    added = data[len(prefix):]
    for line in views.records(added, first, required=("card",)):
        if line.get("step") != "ask":  # Spend only, never a card to revive or advance.
            cards.setdefault(line["card"], []).append(line)
        lines.append(line)
        progress()
    if os.path.basename(path) == SOURCES["cards"]:
        if digest is None:
            digest = hashlib.sha256()
        for raw in added.splitlines(keepends=True):
            if not PICK_INERT.match(raw):
                digest.update(raw)
    cache[path] = key, data, first + added.count(b"\n"), cards, lines, digest
    return cards, lines


def read(folder, cache, source):
    path = os.path.join(folder, SOURCES[source])
    try:
        return refresh(path, cache)
    except FileNotFoundError:
        cache.pop(path, None)
        return {}, []
    except (OSError, views.Refused) as e:
        raise views.Refused(f"{path}: {e}") from e


def filingopen(rows):
    return (any(r.get("step") == "landed" and r.get("filing") for r in rows)
            and not any(r.get("step") in ("filed", "closed", "blocked") for r in rows))


def openstep(rows, proc):
    """The last step stuckcard reads, with the process that owns it (STEPLINE and PIDLINE)."""
    last = next((r for r in reversed(rows) if r.get("step") != "push" and not
                 (r.get("step") == "start" and r.get("of") in ("fit", "lint"))), None)
    if last:
        out = {k: last[k] for k in ("card", "issue", "step", "of", "time", "result") if k in last}
        if proc:
            out.update(pid=proc["pid"], started=proc["started"])
        print(views.enc(out))


def processes(cards, question):
    from .snapshot.acts import tsv

    for card in sorted(cards):
        progress()
        rows = cards[card]
        if rowsview.issuepick(card, rows[0].get("issue")):
            continue
        filing = question == "revivefiling"
        if filing:
            if not filingopen(rows):
                continue
        elif any(r.get("step") in END for r in rows):
            continue
        proc = next((r for r in reversed(rows) if (r.get("step") == "worktree" or
                     (not filing and r.get("step") == "start" and r.get("of") == "split"))
                     and r.get("pid") is not None and isinstance(r.get("started"), str)), None)
        if question == "turncards":
            if not any(r.get("step") == "pushed" for r in rows):
                openstep(rows, proc)
        elif proc:
            fields = [card, proc["issue"], proc["pid"], proc["started"]]
            if question == "revive":
                last = rows[-1]
                fields.extend([last.get("of") if last.get("step") == "start" else last.get("step"),
                               any(r.get("step") == "split" and (r.get("split") or {}).get("filed") is not None
                                   for r in rows)])
            print("\t".join(map(tsv, fields)))


def ovlended(cards, retried, entries, issues):
    groups = {c: cards.get(c, []) + retried.get(c, []) for c in cards.keys() | retried.keys()}
    latest = {}
    for c in sorted(groups):
        first = groups[c][0]
        n = first.get("issue")
        if rowsview.issuepick(c, n):
            continue
        if n not in latest or (first.get("time") or "") >= (groups[latest[n]][0].get("time") or ""):
            latest[n] = c
    opened = {x["number"] for x in issues} if issues is not None else None
    for entry in entries:
        for dep in entry.get("ovlDeps") or []:
            number = isinstance(dep, (float, int)) and not isinstance(dep, bool)
            if not number and not isinstance(dep, str):
                continue
            steps = {r.get("step") for r in groups.get(latest.get(dep) if number else dep, ())}
            if (number and (dep == entry.get("parent") or (opened is not None and dep not in opened))) or (
                    steps & {"blocked", "closed"} and "landed" not in steps):
                print(f'{entry["id"]}\t{dep}')


def pushes(q, lines, args):
    if q == "owed":
        for r in reversed(lines):
            if r.get("step") == "landed" and r.get("sha"):
                print(r["time"], r["card"], r["issue"], r["sha"])
                break
        return
    tip, ran, prefix, on, allchecks, disabled = args
    # A push that push-stop ended says nothing of the checks: the result before it stands. Push anyway went past it.
    p = next((r for r in reversed(lines) if (r.get("step") == "push" and r.get("result") != "stopped") or r.get("testsSkipped")), {})
    reason = p.get("reason") or ""
    if p.get("batchChecks"):
        on, disabled = "true", ""
    held = p.get("result") == "fail" and p.get("kind") == "check" and (
        not disabled or not reason.startswith(disabled)) and (
        not reason.startswith(ran) or (on == "true" and (allchecks == "true" or prefix not in reason)))
    if q == "batchcheck" and held and p.get("sha") != tip:
        print(views.enc({k: p[k] for k in ("sha", "check", "failedChecks") if k in p}))
    else:
        print(views.enc(held and p.get("sha") == tip))


def current(folder, cache, unknown):
    """Like skipunknown, check the marked lines again in case a rewrite moved them."""
    cards, lines = read(folder, cache, "cards")
    if unknown:
        marked = set(map(int, unknown.split(",")))
        lines = [r for n, r in enumerate(lines, 1)
                 if n not in marked or schema.good(r) or schema.kind(r) != "unknown"]
        cards = {}
        for r in lines:
            cards.setdefault(r["card"], []).append(r)
    return cards, lines


def pickhistory(folder, cache):
    """The pick index survives a Board rebuild. A dry pick must never create or repair it."""
    path = Path(folder, "state.db")
    history = {}
    if path.exists():
        with contextlib.closing(sqlite3.connect(path.absolute().as_uri() + "?mode=ro", uri=True)) as db:
            db.execute("BEGIN")
            for source in pickhist.SOURCES:
                if pickhist.ensure(db, folder, source, check=True):
                    # A cached answer must not bypass file permissions.
                    name = pickhist.source_path(folder, source)
                    if os.path.exists(name):
                        with open(name, "rb"):
                            pass
                    history[source] = [json.loads(line) for line in pickhist.query_lines(db, source)]
                    progress()
    for source in pickhist.SOURCES:
        if source not in history:
            history[source] = read(folder, cache, source)[1]
    return history["ended"], history["retried"]


def nextcards(folder, cache, cards, lines, request):
    from .snapshot.parts import offlanded
    from .snapshot.records import landedtsv
    from .snapshot.release import pendingreds
    from .snapshot.upnext import check_inputs, pickanswer, upnext
    archive, old = pickhistory(folder, cache)
    ended = {r["card"] for r in archive}
    # Picking seats spends money but does not claim the issue.
    history = landedtsv(SimpleNamespace(st=folder)) + archive + [
        r for r in lines if not rowsview.issuepick(r["card"], r.get("issue"))]
    old = [r for r in old if not rowsview.issuepick(r.get("card"), r.get("issue"))]
    progress()
    if "branch" in request:
        f = SimpleNamespace(main=request["main"], o=request)
        request["off"] = offlanded(f, [r["sha"] for r in history if r.get("issue") == 0
                                       and r.get("step") == "landed" and r.get("sha")])
    progress()
    if "all" in request:
        rows = upnext(request["issues"], history, old, request)
        limit = request["release"]
        return rows if limit is None else [x for x in rows if x["number"] in limit["issues"]]
    check_inputs(request)
    reds = pendingreds(request["reds"], cards, ended, lambda sha: sha in request["pushed"])
    priority = priorities(cards, ended, history, old, request["issues"], request.get("only"), request["live"],
                          request["own"], request["reds"], reds, request["entries"], request["nowMax"],
                          request.get("offCap", ()), request.get("others", ()))
    priority["held"].update(request.get("held", ()))
    progress()
    return pickanswer(history, old, request, reds, priority)


def priority(q, cards, data, arg, folder, cache):
    if q == "urgent":
        numbers = urgent(cards, json.loads(data), json.loads(arg))
        if numbers:
            print(views.enc(numbers))
    else:
        reds, live = json.loads(data)
        sha = redfix(cards, read(folder, cache, "ended")[0], reds["reds"], live, arg.splitlines())
        if sha:
            print(sha)


def queued_lines(folder, cache, cards, entries, live):
    """Only the queued cards and the siblings their blocks name can affect retry and parent checks."""
    if live:
        wanted = {c for entry in entries for c in entry.get("was") or []}
        sources = [cards]
    else:
        wanted = {entry["card"] for entry in entries if entry.get("card")}
        sources = [cards, read(folder, cache, "ended")[0]]
        wanted.update({r["waitsOn"] for source in sources for c in wanted
                       for r in source.get(c, ()) if r.get("waitsOn")})
    for source in sources:
        for c in wanted:
            for row in source.get(c, ()):
                if source is not cards or row.get("issue") == 0:
                    print(views.enc(row))


def answer(folder, cache, args, data, unknown):
    q, *a = args
    cards, lines = read(folder, cache, q) if q in SOURCES else current(folder, cache, unknown)
    progress()
    if q in ("turncards", "revive", "cardsother", "revivefiling"):
        processes(cards, q)
    elif q == "filingopen":
        print(views.enc(filingopen(cards.get(a[0], ()))))
    elif q in ("owed", "checkheld", "batchcheck"):
        pushes(q, lines, a)
    elif q in ("urgent", "redfix"):
        priority(q, cards, data, a[0], folder, cache)
    elif q == "pickstamp":
        print(cache[os.path.join(folder, SOURCES["cards"])][-1].hexdigest())
    elif q in ("landedissues", "filingissues"):
        from .snapshot.records import filingissues, landedissues
        if q == "landedissues":
            for number in landedissues(SimpleNamespace(st=folder), lines):
                print(views.enc(number))
        else:
            print(views.enc(filingissues(lines)))
    elif q in ("queued", "queuedwas"):
        queued_lines(folder, cache, cards, json.loads(data), q == "queuedwas")
    elif q == "slices":
        ended, retried = pickhistory(folder, cache)
        print(views.enc(sorted({n for source in (ended, lines, retried) for r in source
                                if r.get("step") == "split" for n in (r.get("split") or {}).get("filed") or []
                                if type(n) in (int, float)})))
    elif q == "upnext":
        print(views.enc(nextcards(folder, cache, cards, lines, json.loads(data))))
    elif q == "ovlended":
        entries, issues = json.loads(data)
        ovlended(cards, read(folder, cache, "retried")[0], entries["cards"], issues)
    elif q == "dayspent":
        from . import daycost, summaries
        from .snapshot.healthin import dashboard
        repo, start, end = a
        steps = views.issue(lines + read(folder, cache, "retried")[1], repo)
        lo, hi = int(start), int(end)
        today = [x for x in steps if (t := views.epoch(x.get("time"))) is not None and lo <= t < hi]
        code = os.path.dirname(os.path.dirname(__file__))
        prices = json.loads(data)
        dash = dashboard(SimpleNamespace(code=code))
        with summaries.PRICE_LOCK:  # the daemon's work module and the snapshot put other prices in the same tables
            work = dash.work_cost({"steps": today, "live": None, "prices": prices})
        print(views.enc(daycost.total(folder, work["usd"] or 0, work["unpriced"], lo, hi, prices, dash)))
    else:
        for line in cards.get(a[0], ()):
            print(views.enc(line))


ARITY = {"queued": 0, "queuedwas": 0, "slices": 0,
         "pickstamp": 0, "landedissues": 0, "filingissues": 0,
         "turncards": 0, "revive": 0, "revivefiling": 0, "filingopen": 1, "cardsother": 0, "owed": 0,
         "checkheld": 6, "batchcheck": 6, "urgent": 1, "redfix": 1, "upnext": 0, "ovlended": 0, "dayspent": 3}


def run(folder, args, data=b""):
    q = args[0] if args else ""
    unknown = ""
    if q in SOURCES:
        valid = len(args) == 2 and bool(args[1])
    else:
        if args and args[-1].startswith("--unknown="):
            unknown = args[-1].split("=", 1)[1]
            args = args[:-1]
        valid = ARITY.get(q) == len(args) - 1
    if not valid:
        print("records: expected a card question or a source and card ID", file=sys.stderr)
        return 2
    with tables.turn(folder) as cache:
        try:
            answer(folder, cache, args, data, unknown)
        except (OSError, sqlite3.Error, ValueError, TypeError, AttributeError, KeyError) as e:
            print(f"records: {args[0]}: {e}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(run(sys.argv[1], sys.argv[2:], sys.stdin.buffer.read()))
