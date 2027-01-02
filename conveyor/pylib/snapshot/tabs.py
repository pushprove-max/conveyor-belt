# SPDX-License-Identifier: Apache-2.0
"""Compact facts for live readers and the two panels built on request."""
import os
import re
import sys

from . import heals, parts, suite, testkeys, testmap, tests
from .acts import actrecords, markdead
from .facts import PackError, readjson, writeatomic
from .jqv import enc, g, loads, sort_by
from .linesum import sha
from .suitefiles import suitehistory
from .testfiles import testowners, testtracked
from .testhist import (
    Owners,
    fromstart,
    optimize,
    startlines,
    suitetimed,
    testruns,
)
from .testkeys import files, stats


def digest(*values):
    return sha(enc(values).encode("utf-8", "surrogateescape"))


def details(f, t):
    tails = {}
    for row in (t or {}).get("files", []):
        for step in row["failures"]:
            text = step.pop("tail", None)
            if isinstance(text, str) and text.strip():
                key = digest(text)
                tails[key] = text
                step["tailId"] = key
    if tails and not writeatomic(os.path.join(f.st, parts.PARTS, "tails.json"), enc(tails)):
        raise OSError("cannot keep test failure output in snapparts/tails.json")


def detail(st, ident):
    if re.fullmatch("[0-9a-f]{12}", ident):
        return testmap.actiontext(st, ident)
    if re.fullmatch("[0-9a-f]{64}", ident):
        text = (readjson(os.path.join(st, parts.PARTS, "tails.json")) or {}).get(ident)
        if isinstance(text, str) and digest(text) == ident:
            return {"text": text}
    raise ValueError("no test output for this id")


if __name__ == "__main__":
    if sys.argv[1] == "project":
        from .panels_hist import _panel_declined
        from .panels_views import _tests_of
        rec = loads(sys.argv[3])
        rec["snap"] = loads(sys.stdin.read())
        mode = sys.argv[2]
        if mode == "tests":
            print(enc(_tests_of(rec)))
        else:
            row = _panel_declined([rec], None)["data"]["heals"][0]
            print(enc({"tests": _tests_of(rec), "heals": row} if mode == "export" else row))
    else:
        print(enc(detail(*sys.argv[1:])))


def summary(f, ctl, paths, owners, lines):
    """Compute badge and removal facts without building test rows, scans or failure histories."""
    start = (ctl or {}).get("testsFrom") or ""
    cr = sort_by([loads(x) for x in lines], lambda x: x.get("time"))
    ls = startlines([x for x in cr if x.get("step") == "test"], start)
    su = suitehistory(f)
    w = suitetimed([x for x in su if fromstart(start, x)])
    runs = {}
    for x in testruns(ls, su) + tests.testsurvey(f):
        if fromstart(start, x) and x.get("cpu") is not None:
            runs.setdefault(x["file"], []).append(x)
    sh, rn, mn = (tests.argjson(f, f"test.slower.{x}") for x in ("share", "runs", "minRuns"))
    settings = f.get("test.files") or {}
    warn = set()
    for path, rows in runs.items():
        cpu = [x["cpu"] for x in sort_by(rows, lambda x: x.get("time"))]
        if tests.slowdown(cpu, int(rn), mn, sh, g(settings, path, "wholeOnly") is True)[1]:
            warn.add(path)
    flaky = tests.first(os.path.join(f.st, "flaky.json"), {})
    for x in tests.objs(tests.arr(flaky.get("entries"))):
        if isinstance(x.get("case"), str) and fromstart(start, x):
            warn.update(owners.caseowners(x["case"]))
    acts = os.path.join(f.st, "testactions")
    filings = testkeys.filed(f)
    tracked = set(paths)
    removed = set()
    untaken = set()
    for x in filings + (tests.tacards(os.path.join(acts, "cards.json")) or []):
        if isinstance(x.get("file"), str):
            o = optimize(x, [], cr, [])
            if o["state"] == "open" and o["issue"] is not None:
                untaken.add(o["issue"])
            if x["file"] not in tracked and o["state"] == "landed" and o["fix"] in ("deleted", "merged"):
                removed.add(x["file"])
    return {"untaken": sorted(untaken), "active": len(paths), "warnings": len(warn & tracked), "removed": sorted(removed),
            "suite": None if w is None else {"time": w["time"], "cpu": w["cpu"]},
            "spine": tests.spine(f.get("test.cardSpine"), su, ctl), "noTestsYet": f.get("test.command") == ""}


def commonkey(f, day):
    """Take the action file stamps before a panel reads the shared records."""
    acts = os.path.join(f.st, "testactions")
    return digest(stats([f.pack, f.host, *testkeys.engine(f), *files(acts, "*.json"),
                         *files(os.path.dirname(f.pack), "test-map*.json")]), day)


def revisions(f, k, c, common):
    acts = os.path.join(f.st, "testactions")
    records = str(k.revs["selfheals"]) if k.revs else digest(k.cards, k.retried, k.ended)
    active = parts.keyed(f, "activeActions", common, lambda: [
        x for x in (k.actions if hasattr(k, "actions") else actrecords(acts)).valid if x.get("state") in ("queued", "running")])
    running = [x for x in markdead(active) if x.get("state") in ("queued", "running")]
    runners = [readjson(os.path.join(f.st, name)) for name in ("healscheck.json", "healsfix.json")]
    states = [heals.ranout(x).get("state") for x in runners if isinstance(x, dict)]
    live_ids = [x.get("id") for x in running if str(x.get("action")).endswith("-audit") or x.get("action") == "pattern-scan"]
    live_logs = [os.path.join(acts, f"{i}.txt") for i in live_ids if isinstance(i, str)]
    hs = digest(common, states, live_ids,
                (c or {}).get("heals"), ((c or {}).get("rules") or {}).get("healsdays"),
                (c or {}).get("audits"), (c or {}).get("tests"),
                stats([*files(f.st, "heals*json*"), *files(f.st, "selfheals.jsonl"),
                       *files(f.st, "docsdrift.jsonl"), *files(acts, "*/*.json"),
                       *files(acts, "*/*.facts"), *files(acts, "*.usage"), *live_logs]))
    return records, hs, running


def live(f, k, c, day):
    common = commonkey(f, day)
    records, hs, running = revisions(f, k, c, common)
    acts = os.path.join(f.st, "testactions")
    rounds = [{n: x.get(n) for n in ("round", "file", "state")} for x in running if x.get("action") == "debug" and x.get("round")]
    active = sorted({x["file"] for x in running if x.get("state") == "running" and x.get("action") == "run"
                     and isinstance(x.get("file"), str)})
    filings = stats([os.path.join(acts, n) for n in ("filed.jsonl", "cards.json")])
    sh = parts.keyed(f, "healSummary", digest(hs, records), lambda: heals.summary(f, k.cards, k.ended))
    testrev = k.revs.get("tests", records)
    rev = parts.keyed(f, "testRecords", digest(testrev, filings, common), lambda: digest(
        list(testkeys.relevant(f, testkeys.lines(f, k, compact=True)))))
    base = digest(rev, filings, testkeys.controls(c), stats([os.path.join(f.st, n) for n in ("flaky.json", "suiteruns.jsonl")]),
                  parts.git(f, "log", "-1", "--format=%H", "--", ".conveyor/test-times.json"))
    try:
        paths = testtracked(f)
        key = testkeys.ownerskey(f, paths)
        defs, refs = parts.keyed(f, "owners", key, lambda: list(testowners(f)))
        t = parts.keyed(f, "testSummary", digest(base, key), lambda: summary(
            f, c, paths, Owners(defs, refs), testkeys.relevant(f, testkeys.lines(f, k))))
        tm = testmap.mapstate(f, f.text("test.map"))
    except PackError:
        t, tm, key, defs, refs = None, None, None, {}, {}
    extra = stats([*files(acts, "mutations/*"), *files(acts, "*.txt"), *files(f.st, "testrules.*"),
                   *files(f.st, "suite*.json"), *files(f.st, "testsreset.json"), *files(f.st, "teststrim*.json"),
                   *files(f.st, "trimcards.jsonl"), *files(f.st, "slow.json"),
                   *files(f.st, "survey.json"), *files(acts, "patterns/*")])
    return {"testSummary": {**t, "debug": rounds, "running": active, "survey": suite.surveystate(f)} if t else None,
            "testMap": tm, "selfheals": sh,
            "partRevs": {"tests": digest(base, key, common, extra, tm, running, testkeys.flakynow(f)),
                         "heals": digest(hs, records)}}, defs, refs


def finish(record):
    """Fold in the live rows once snapmain has built the queue and open issues."""
    revs = record["partRevs"]
    harms = record["selfheals"].pop("harms")
    revs["heals"] = digest(revs["heals"], heals.harmstates(harms, record))
    untaken = record["testSummary"].pop("untaken") if record["testSummary"] else []
    issues = g(record, "open", "issues")
    if untaken and isinstance(issues, list):
        opened = {g(x, "issue") for x in issues}
        revs["tests"] = digest(revs["tests"], [n for n in untaken if n not in opened])
