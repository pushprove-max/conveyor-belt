# SPDX-License-Identifier: Apache-2.0
"""The snapshot's selfheals (healssnap(), lib/snapshot.sh): the self-heals list and the docs list, each open entry
newest first with its areas, the lines a batch card holds (batched, plus fixed-by-batch dropped {id: filed} entries so
capping dropped keeps batch-fix history), the bounded dropped entries (all 30-day harm entries from dropped or expired
marks, all entries from the latest heals fix run, and up to the newest DROPPED_CAP remaining entries) with
droppedTotal and droppedByReason (overall and per-reason counts before capping), the last sort,
the record of the last `heals check` (check;
each entry's own check, as its line holds it but an old reader name, checkby()) and of the last `heals fix` with its entries (fix), what a start
of `heals fix` takes now (fixable), and the default model of each step (stepModels). Each self-heals entry carries where it points, as
a batch packs it (healspos(), HEALSPOSJQ, lib/healspos.sh): the file its finding names (fileof(), AREAJQ,
lib/areas.sh), the line of it, and the test files the test map gives that file (healsmap(): mapread(),
lib/testmap.sh, read only while the list has a line). Each entry of both lists carries its way of healing (healof(),
HEALOFJQ, lib/heals.sh). None when the shell's jq stops on a value it cannot read."""
import json
import math
import os
import re
import subprocess
import sys

from ..rowsview import issuepick, wholeend
from . import auditprio, auditskips, procs
from .acts import Bad, actrecords, markdead, values
from .declined import one as _one
from .facts import PackError, lastline, readjson, readtext
from .jqv import (
    JqError,
    each,
    enc,
    fromdate_or,
    g,
    group_by,
    isnum,
    jcmp,
    jin,
    jlen,
    sort_by,
    test,
    tonumber,
    tostring,
    unique,
)
from .records import loads
from .release import branch, freelock, git
from .testfiles import runnerfiles, testpaths, tracked

LINE = re.compile(r"([A-Za-z0-9_./-]+):([0-9]{1,9})")
TICK = re.compile(r"`([A-Za-z0-9_./-]+)(?=`)")
PLAIN = re.compile(r"(?<![A-Za-z0-9_./:-])([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]*)?\.[A-Za-z][A-Za-z0-9]*)(?![A-Za-z0-9_/-])")


def stream(path):
    """jq -c 'objects' <file>: each object of the file's values, up to the first that does not read."""
    return [v for v in values(readtext(path) or "", whole=False) if isinstance(v, dict)]


def repopath(p, c):
    """AREAJQ's repopath($c): p as a path from the repository's root (one under the cards folder c read in its card's
    worktree); None when it is no path of a file."""
    p = p.removeprefix("./")
    if p.startswith("/"):
        if c == "" or not p.startswith(c + "/"):
            return None
        p = re.sub("^[^/]+/", "", p[len(c) + 1:], count=1)
    if p == "" or re.search(r"/\.\.?/", "/" + p + "/") or not re.search(r"/|\.[A-Za-z][A-Za-z0-9]*$", p):
        return None
    return p


def fileof(t, m, c):
    """AREAJQ's fileof($m; $c): the first file the text t names, None for none."""
    def known(f):
        return "/" in f or (isinstance(m, dict) and isinstance(m.get("paths"), dict) and f in m["paths"])
    cands = [x[1] for x in LINE.finditer(t)]
    cands += [x[1] for x in TICK.finditer(t) if known(x[1])]
    cands += [x[1] for x in PLAIN.finditer(t) if known(x[1])]
    if re.search(r"^[A-Za-z0-9_./-]+$", t):
        cands.append(t)
    for x in cands:
        p = repopath(x, c)
        if p is not None:
            return p
    return None


def areamap(f):
    """areamap(): the pack's labels.areaPaths, None when it has none or the pack does not read."""
    try:
        v = f.get("labels.areaPaths")
    except PackError:
        return None
    return None if v == "" else v


def mapsources(f, vals, name=""):
    """mapread()'s {sources, shared} of the map's values; JqError where its jq stops, with the error mapread() gives,
    the map named name in it."""
    def tfile(n):
        if "/" in n:
            return n
        got = ix.get(n.split("/")[-1], [])
        if len(got) != 1:
            raise JqError(f"{name}: {n} is named, but there is no one tracked test file of that name")
        return got[0]
    ix = {}
    if any(isinstance(v, dict) and isinstance(v.get("test"), str) and "/" not in v["test"] for v in vals):
        fs = tracked(f)
        for t in testpaths(f, fs, runnerfiles(f, fs)):
            ix.setdefault(t.split("/")[-1], []).append(t)
    one = vals[0] if len(vals) == 1 and isinstance(vals[0], dict) else None
    if one is not None and isinstance(one.get("sources"), dict):
        src, n, al = one["sources"], jlen(one.get("tests") if one.get("tests") not in (None, False) else []), []
    elif one is not None and all(isinstance(v, list) for v in one.values()):
        src, al = one, []
        n = len(unique([x for v in one.values() for x in v]))
    else:
        src, n, al = arealines(vals, tfile, name)
    shared = unique(al + [k for k, v in src.items() if jlen(v) * 2 > n])
    return {"sources": src, "shared": [x for x in shared if isinstance(x, str)]}


def arealines(vals, tfile, name=""):
    """mapread()'s map of lines of areas: (sources, how many tests, the sources of areas with tests all)."""
    areas = {}
    for l in vals:
        if isinstance(l, dict) and list(l) == ["outside"]:
            continue
        if not (isinstance(l, dict) and isinstance(l.get("area"), str) and len(l) == 2):
            raise JqError(f"{name}: not a line of the map: {enc(l)}")
        a = areas.setdefault(l["area"], {"files": [], "tests": []})
        if isinstance(l.get("file"), str):
            a["files"].append(l["file"])
        elif isinstance(l.get("test"), str):
            a["tests"].append(tfile(l["test"]))
        elif l.get("tests") == "all":
            a["all"] = True
        elif not isinstance(l.get("why"), str):
            raise JqError(f"{name}: not a line of the map: {enc(l)}")
    src = {}
    for a in areas.values():
        for s in a["files"]:
            src[s] = unique(src.get(s, []) + a["tests"])
    return ({k: v for k, v in src.items() if v != []}, len(unique([t for a in areas.values() for t in a["tests"]])),
            [s for a in areas.values() if a.get("all") for s in a["files"]])


def healsmap(f):
    """healsmap(): the test map a batch reads, {sources, shared}; None with test.map off, no map made, or one that
    cannot be read."""
    try:
        m = f.get("test.map")
    except PackError:
        return None
    m = "" if m is None else m
    if m == "off":
        return None
    p = os.path.join(os.path.dirname(f.pack), "test-map.json") if m == "" else os.path.join(f.main, m)
    t = readtext(p)
    if t is None or (m == "" and t == ""):
        return None
    try:
        return mapsources(f, values(t))
    except (ValueError, JqError, AttributeError, TypeError):
        return None


def healsnamed(tm):
    t = tm if isinstance(tm, dict) else {}
    src, sh = t.get("sources"), t.get("shared")
    src = src if isinstance(src, dict) else {}
    fs = [y for k, v in src.items() for y in [k, *([x for x in v if isinstance(x, str)] if isinstance(v, list) else [])]]
    fs += [x for x in (sh if isinstance(sh, list) else []) if isinstance(x, str)]
    return {x: True for x in fs}


def healspos(e, m, c, tm, nm):
    """healspos($m; $c; $tm; $named) of the entry e: {file, line, tests}."""
    t = tostring(e.get("finding") if e.get("finding") not in (None, False) else "")
    f = fileof(t, m, c)
    line = None
    if f is not None and nm.get(f) is not None:
        line = next((int(x[2]) for x in LINE.finditer(t) if repopath(x[1], c) == f), None)
    tests = []
    if f is not None and isinstance(tm, dict) and isinstance(tm.get("sources"), dict) and isinstance(tm["sources"].get(f), list):
        tests = [x for x in tm["sources"][f] if isinstance(x, str)]
    return {"file": f, "line": line, "tests": tests}


HEALWAYS = (("wait", r"\b(waits?|waited|waiting|longer|later|delay(?:ed|s)?|slow(?:er)?|time ?outs?|time limit)\b"),
            ("again", r"\b(again|retr(?:y|ies|ied)|re-?runs?|next (?:turn|run|pass|tick|pick|round))\b"),
            ("text", r"\b(text|label|message|wording|says|shown|display(?:s|ed)?|polls?)\b"),
            ("extra", r"\b(extra|wasted?|costs?|redundant|more work)\b"), ("docs", r"\b(docs?|comments?|readme|guide)\b"))


def healof(e):
    """HEALOFJQ's healof (lib/heals.sh) of the entry e: its heal when that is one of the five ways, else the first way
    whose words its why (a string) holds, else None."""
    if jin(e.get("heal"), [w for w, _ in HEALWAYS]):
        return e["heal"]
    w = e.get("why") if isinstance(e.get("why"), str) else ""
    return next((k for k, p in HEALWAYS if test(w, p, "i")), None)


def _open(es):
    return sort_by([x for x in es if x.get("batched") is None], lambda x: x.get("time"))[::-1]


def _held(es):
    """{id: batched} of each line a batch card or docs sweep card holds (its issue number or card id), so the Board can
    tell which card holds an entry that left the open list."""
    return {x["id"]: x["batched"] for x in es if x.get("batched") is not None and isinstance(x.get("id"), str)}


def _areas(es):
    return sort_by([{"area": grp[0].get("area"), "count": len(grp)} for grp in group_by(es, lambda x: x.get("area"))], lambda x: -x["count"])


def sortpart(s):
    """The last sort, as the Self-heals tab shows it; None for none."""
    if not isinstance(s, dict):
        return None
    its = each(s.get("items"), True)
    r = {"time": s.get("time"), "ended": s.get("ended"), "items": sum(1 for x in its if g(x, "moved") is None),
         "moved": sum(1 for x in its if (g(x, "effect") if g(x, "effect") not in (None, False) else "harm") != "harm"
                      and g(x, "done") not in (None, False))}
    fl = g(s, "judge", "failed")
    if fl not in (None, False):
        r["failed"] = fl
    return r


def _harms(x):
    """The keys (dropped, expired) of x's harm marks."""
    return [k for k in ("dropped", "expired") if isinstance(x.get(k), dict) and x[k].get("why") == "harm"]


def cardsended(ls):
    """healscardsended (HEALSENDEDJQ, lib/healsharmbatch.sh): of the lines of one issue's cards, whether it has a card and each
    of its cards a landed, closed or completed whole-feature review line."""
    gs = group_by([x for x in ls if not issuepick(x.get("card"), x.get("issue"))], lambda x: x.get("card"))
    return len(gs) > 0 and all(any(jin(x.get("step"), ("landed", "closed")) or wholeend(x) for x in grp) for grp in gs)


def _rows(r, *ks):
    """The objects of the snapshot record r's list at ks (none where r has none, or no object on the way)."""
    for k in ks:
        r = r.get(k) if isinstance(r, dict) else None
    return [x for x in each(r, True) if isinstance(x, dict)]


def healsended(f, es, cards, ended, snap=None):
    """healsended(): {<filed, as text>: state} of the harm marks of es (the dropped record's and the list's lines) that
    name a card; {} when none does. The state is landed or closed when the card has ended, in the card lines cards or
    the ended list's text ended (landed when one of its cards landed); else, by the snapshot record snap's rows, in
    flight (inFlight, or belt's open cards not landed: a picked card before its worktree line), blocked (needsYou's blocked or waiting), queued (queue's next, order, holding, skipped, waiting,
    or its cards of no GitHub issue), in that order; else no record. An entry with no GitHub issue has ended when its
    card in testactions/cards.json, or a card whose picked line names it as its entry (tcput() trims a picked entry out
    of the queue), has a landed or closed line; its cards are those, and its queue row is the one of its id."""
    return harmstates(harmrecords(f, es, cards, ended), snap)


def harmids(es):
    return unique([tostring(x[k]["filed"]) for x in es for k in _harms(x) if isnum(x[k].get("filed")) or isinstance(x[k].get("filed"), str)])


def harmrecords(f, es, cards, ended):
    """Keep ended states and the issue numbers or card names still to find in the live rows."""
    ids = harmids(es)
    if not ids:
        return {}
    v = readjson(os.path.join(f.st, "testactions", "cards.json"))
    try:
        tc = {} if v is None else {x["id"]: x["card"] for x in each(g(v, "cards"), True)
                                   if isinstance(x, dict) and isinstance(x.get("id"), str) and isinstance(x.get("card"), str)}
    except JqError:
        tc = {}
    no = [i for i in ids if not test(i, "^[0-9]+$")]
    ls = [o for o in loads((ended or "").split("\n") + list(cards or ()))
          if (isnum(o.get("issue")) and tostring(o["issue"]) in ids) or (no and isinstance(o.get("card"), str) and (
              jin(o.get("step"), ("landed", "closed")) or (o.get("step") == "picked" and isinstance(o.get("entry"), str) and o["entry"] in no)))]
    over = {x["card"] for x in ls if isinstance(x.get("card"), str) and jin(x.get("step"), ("landed", "closed"))}
    landed = {x["card"] for x in ls if isinstance(x.get("card"), str) and x.get("step") == "landed"}

    def state(i):
        if test(i, "^[0-9]+$"):
            n = tonumber(i)
            mine = [x for x in ls if jcmp(x.get("issue"), n) == 0]
            if cardsended(mine):
                return "landed" if any(x.get("step") == "landed" for x in mine) else "closed"
            return n
        cs = ([tc[i]] if i in tc else []) + [x["card"] for x in ls if x.get("step") == "picked" and x.get("entry") == i and isinstance(x.get("card"), str)]
        if any(c in over for c in cs):
            return "landed" if any(c in landed for c in cs) else "closed"
        return cs
    return {i: state(i) for i in ids}


def harmstates(records, snap):
    if not records:
        return {}
    fly = _rows(snap, "inFlight") + [x for x in _rows(snap, "belt") if x.get("landed") is not True]
    stop = _rows(snap, "needsYou", "blocked") + _rows(snap, "needsYou", "waiting")
    wait = [x for k in ("next", "order", "holding", "skipped", "waiting") for x in _rows(snap, "queue", k)]

    def state(i, target):
        if isinstance(target, str):
            return target
        if isnum(target):
            hit = [target != 0 and any(jcmp(x.get("issue"), target) == 0 for x in rs) for rs in (fly, stop, wait)]
        else:
            cs = target
            hit = [any(isinstance(x.get("card"), str) and x["card"] in cs for x in rs) for rs in (fly, stop)]
            hit.append(any(x.get("card") == i for x in _rows(snap, "queue", "cards")))
        return next((s for s, h in zip(("in flight", "blocked", "queued"), hit) if h), "no record")
    return {i: state(i, target) for i, target in records.items()}


def harmends(es, en):
    """healssnap's harmends: each harm mark of es with ended, whether en (healsended()) says its filed landed or closed,
    and state, the state en gives its filed (no record when it gives none: no card filed)."""
    out = []
    for x in es:
        for k in _harms(x):
            s = en.get(tostring(x[k].get("filed")), "no record")
            x = {**x, k: {**x[k], "ended": s in ("landed", "closed"), "state": s}}
        out.append(x)
    return out


DROPPED_CAP = 200
HARM_DAYS = 30


def _id_ok(v):
    """True when v is a non-empty string or a finite JSON number (matching heals-sheet.js)."""
    return (isinstance(v, str) and v != "") or (isnum(v) and math.isfinite(v))


def _is_harm_30d(x, cutoff):
    """True when x's primary harm mark (_harms(x), matching harmMark() in heals-page.js) has a valid time >= cutoff."""
    ks = _harms(x)
    if not ks:
        return False
    mt = x[ks[0]].get("time")
    ts = fromdate_or(mt) if isinstance(mt, str) else None
    return ts is not None and ts >= cutoff


def _bound_dropped(xs, now, fix_id):
    """Keep all 30-day harm entries (matching harmMark(): dropped first, else expired), all entries from the latest
    heals fix run (fix.run == fix_id), and up to the newest DROPPED_CAP remaining entries; returns
    (kept_newest_first, total, by_reason, dropped_batched), with totals before capping, including entries without a reason in total.
    dropped_batched maps {id: filed} for every dropped fixed-by-batch entry so capping never drops batch-fix state."""
    # Sort valid ISO timestamps ahead of malformed strings (e.g. "not-a-date") so bad dates cannot displace real rows.
    def sort_key(x):
        raw = g(x, "dropped", "time")
        s = raw if raw not in (None, False) else ""
        ts = fromdate_or(s) if isinstance(s, str) else None
        return [1, ts, s] if ts is not None else [0, 0, s]

    ordered = sort_by(xs, sort_key)[::-1]
    cutoff = now - HARM_DAYS * 86400
    kept, rest, total, by_reason, dropped_batched = [], 0, 0, {}, {}
    for x in ordered:
        d = x.get("dropped")
        is_entry = isinstance(d, dict)
        if is_entry:
            total += 1
            why = d.get("why")
            if isinstance(why, str):
                by_reason[why] = by_reason.get(why, 0) + 1
            if (isinstance(x.get("id"), str) and d.get("why") == "fixed"
                    and _id_ok(d.get("batch")) and _id_ok(d.get("filed"))):
                dropped_batched.setdefault(x["id"], d["filed"])
        is_harm_30d = is_entry and _is_harm_30d(x, cutoff)
        fx = x.get("fix")
        is_fix_run = bool(fix_id) and isinstance(fx, dict) and fx.get("run") == fix_id
        if is_harm_30d or is_fix_run:
            kept.append(x)
        elif rest < DROPPED_CAP:
            kept.append(x)
            rest += 1
    return kept, total, by_reason, dropped_batched


def summary(f, cards, ended):
    es = stream(os.path.join(f.st, "selfheals.jsonl"))
    ds = stream(os.path.join(f.st, "docsdrift.jsonl"))
    xs = stream(os.path.join(f.st, "healsdropped.jsonl"))
    fix = readjson(os.path.join(f.st, "healsfix.json"))
    kept, _, _, batched = _bound_dropped(xs, f.clock(), g(fix, "id"))
    opened = _open(es)
    return {"harms": harmrecords(f, kept + es, cards, ended),
            "openIds": [x["id"] for x in opened if isinstance(x.get("id"), str)],
            "areas": _areas(opened), "batched": {**batched, **_held(es), **_held(ds)},
            "sorted": sortpart(lastline(os.path.join(f.st, "healssort.jsonl"))), "stepModels": stepmodels(f)}


def healssnap(f, cards=(), ended=None, snap=None, actions=None):
    """healssnap(): the selfheals part, with the card lines cards and the ended list's text ended (the snapshot's copy
    of each) for whether each move up to harm's card has ended, and the snapshot record snap ($d/out: its inFlight,
    belt, needsYou and queue) for where it is now; None where the shell's jq stops."""
    sh = os.path.join(f.st, "selfheals.jsonl")
    try:
        m = areamap(f)
        tm = healsmap(f) if os.path.getsize(sh) > 0 else None
    except OSError:
        tm = None
    try:
        nm = healsnamed(tm)
        es, xs = [checkby(x) for x in stream(sh)], [checkby(x) for x in stream(os.path.join(f.st, "healsdropped.jsonl"))]
        fix = fixpart(f)
        fix_id = fix.get("id") if isinstance(fix, dict) and isinstance(fix.get("id"), str) and fix["id"] else None
        kept, dropped_total, by_reason, dropped_batched = _bound_dropped(xs, f.clock(), fix_id)
        en = healsended(f, kept + es, cards, ended, snap)
        o = [{**x, **healspos(x, m, f.cards or "", tm, nm)} for x in _open(es)]
        o = harmends([{**x, "heal": healof(x)} for x in o], en)
        ds = stream(os.path.join(f.st, "docsdrift.jsonl"))
        do = [{**x, "heal": healof(x)} for x in _open(ds)]
        dropped = harmends(kept, en)
        acts = os.path.join(f.st, "testactions")
        audits = AUDITS
        records = {action: [] for action in audits}
        if actions is None:
            actions = actrecords(acts)
        for record in actions.valid:
            action = record.get("action")
            if isinstance(action, str) and action in records:
                records[action].append(record)
        from . import healthin, suite, testmap
        prices = healthin.prices(f) if hasattr(f, "host") and hasattr(f, "pack") else None
        ps = suite.psnap(f, actions, prices=prices)
        if isinstance(ps.get("running"), dict):
            run = ps["running"]
            ps = {**ps, "running": {**run, "hasText": testmap.hastext(acts, run.get("id"))}}
        parts = {subdir: auditpart(acts, records[action], subdir, f.clock(), prices=prices, project=getattr(f, "repo", None)) for action, subdir in audits.items()}
        candidates = [p["run"] for p in parts.values() if p["run"] and p["run"].get("canContinue")]
        if candidates:
            head = suite.audit_head(f)
            for candidate in candidates:
                reason = suite.checkpoint_revision_reason(candidate, head)
                if reason:
                    candidate["canContinue"] = False
                    candidate["checkpointReason"] = reason
        return {"entries": o, "areas": _areas(o), "batched": {**dropped_batched, **_held(es)}, "docs": {"entries": do, "areas": _areas(do), "batched": _held(ds)}, "dropped": dropped,
                "droppedTotal": dropped_total,
                "droppedByReason": by_reason,
                "sorted": sortpart(lastline(os.path.join(f.st, "healssort.jsonl"))), "check": checkpart(f), "fix": fix,
                "fixable": fixable(f, es, m), "stepModels": stepmodels(f),
                "patternScan": ps,
                **parts}
    except JqError:
        return None


def stepmodels(f):
    """healssnap's stepModels: the model each Self-heals step runs on when the control record's heals sets none, as
    healsmodel() (lib/healscheck.sh) reads it: a fix step's pack heals.fix.<step> when it names one, else the step's
    model of the fact healsdefault (control-defaults.json); None when the snapshot is not given that fact. The
    Board's Models page and Self-heals page name it for a step left at the default."""
    if f.healsdefault is None:
        return None
    out = {}
    for k, d in f.healsdefault.items():
        try:
            v = f.get(f"heals.{k}") if k.startswith("fix.") else None
        except PackError:
            v = None
        out[k] = v if isinstance(v, str) and v else d
    return out


def fixentries(es, m, fixre, files):
    """The one eligibility rule of `heals fix` (healsfixentries(), lib/healsfix.sh) and the snapshot's fixable(): the
    open cleanup entries of es whose finding holds one of fixre (case ignored) and names a file (fileof(m, "")) listed
    by files() (called only when an entry could be taken; None when main's files could not be read). Returns
    [{id, file, finding}] with whitespace folded (_one()), or None when files() returns None."""
    pat = re.compile(fixre, re.IGNORECASE)
    cands = [(x["id"], p, _one(x["finding"])) for x in es
             if isinstance(x, dict) and x.get("batched") is None and isinstance(x.get("id"), str)
             and x.get("effect") == "cleanup" and isinstance(x.get("finding"), str) and pat.search(x["finding"])
             for p in [fileof(x["finding"], m, "")] if p is not None]
    if not cands:
        return []
    ls = files()
    if ls is None:
        return None
    on = set(ls.split("\n"))
    return [{"id": i, "file": p, "finding": t} for i, p, t in cands if p in on]


def fixable(f, es, m):
    """healssnap's fixable: what a start of `heals fix` takes now, for the Board's button: ids, the ids of the entries
    of es that fixentries() gives against the head of main (open, effect cleanup, a finding that holds one of the fact
    healsfixre, HEALSFIXRE, case ignored, and names a file, fileof($m; ""), that git lists there); estimate, the pack's
    heals.fix.estimate (the fact healsfixest, HEALSFIXEST, when not set; None when it is no number, which the engine
    refuses). git reads main's files only when an entry could be taken; ids is None when it cannot read them, or the
    snapshot is not given healsfixre; estimate None when the pack sets none and the snapshot is not given
    healsfixest."""
    try:
        v = f.get("heals.fix.estimate")
    except PackError:
        v = None
    est = f.healsfixest if v in (None, "") else v if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0 else None
    if f.healsfixre is None:
        return {"ids": None, "estimate": est}
    picked = fixentries(_open(es), m, f.healsfixre, lambda: git(f, "ls-tree", "-r", "--name-only", f"refs/heads/{branch(f)}^{{commit}}"))
    return {"ids": None if picked is None else [x["id"] for x in picked], "estimate": est}


def checkpart(f):
    """healssnap's check: the record of the last `heals check` (healscheck.json, lib/healscheck.sh) as it is, its old step
    names read as first and second (checknames(); an entry's check.by too, checkby()), None when
    there is none or it is no object. One that says running whose runner (its pid, started at its pidStarted: procs.alive,
    so a pid used again by another process is not it) has ended says failed, with why: the machine or the engine stopped
    it before it could write its end, and the Board would show it running for ever."""
    v = readjson(os.path.join(f.st, "healscheck.json"))
    if not isinstance(v, dict):
        return None
    return ranout(checknames(v))


# The check's steps as a record written before they were named first and second calls them.
OLDSTEP = {"haiku": "first", "sonnet": "second"}


def checknames(v):
    """A check's record v with the old step names (steps[].name, models.haiku, models.sonnet) read as first and second;
    a record with the new names, or a part that is not of the shape it reads, as it is."""
    s, m = v.get("steps"), v.get("models")
    if isinstance(s, list):
        v = {**v, "steps": [{**x, "name": OLDSTEP[x["name"]]} if isinstance(x, dict) and x.get("name") in OLDSTEP else x for x in s]}
    if isinstance(m, dict):
        v = {**v, "models": {OLDSTEP.get(k, k) if OLDSTEP.get(k) not in m else k: x for k, x in m.items()}}
    return v


def checkby(x):
    """Entry x with the reader of its check (check.by) of an old name read as first or second; else as it is."""
    c = x.get("check")
    return {**x, "check": {**c, "by": OLDSTEP[c["by"]]}} if isinstance(c, dict) and c.get("by") in OLDSTEP else x


def ranout(v):
    """A run's record v as it is, or, when it says running and its runner (pid, started at pidStarted) has ended, as
    failed with why."""
    p = v.get("pid")
    if v.get("state") == "running" and type(p) is int and p > 0 and not procs.alive(p, v.get("pidStarted")):
        return {**v, "state": "failed", "reason": "its runner ended with no record of how: the machine or the engine stopped it"}
    return v


def _fixland(f, rid, ls):
    """Normalize pre-update (#3130) no-op landings saved with landed: true and main's tip sha (no nothing flag):
    when main holds that commit and its message is neither of run rid nor its branch, mark nothing: True."""
    if not (isinstance(ls, list) and isinstance(rid, str) and re.fullmatch("[0-9a-f]{12}", rid)):
        return ls
    out = []
    for x in ls:
        if isinstance(x, dict) and x.get("landed") is True and x.get("nothing") is not True:
            sha = x.get("sha")
            if isinstance(sha, str) and re.fullmatch("[0-9a-f]{7,40}", sha):
                msg = git(f, "show", "-s", "--format=%B", f"{sha}^{{commit}}")
                br = x.get("branch")
                if msg is not None and f"Self-heals fix {rid}:" not in msg and not (isinstance(br, str) and br and f"branch {br}" in msg):
                    out.append({**{k: v for k, v in x.items() if k != "sha"}, "nothing": True})
                    continue
        out.append(x)
    return out


def fixpart(f):
    """healssnap's fix: the record of the last `heals fix` (healsfix.json, lib/healsfix.sh), with a running one whose
    runner has ended said failed (ranout()), pre-update no-op landings marked nothing: true (_fixland()), and entries:
    the objects of its run's file, healsfix-<id>.jsonl (none for an id that is not 12 hex digits). None when there is
    no record or it is no object."""
    v = readjson(os.path.join(f.st, "healsfix.json"))
    if not isinstance(v, dict):
        return None
    i = v.get("id")
    es = stream(os.path.join(f.st, f"healsfix-{i}.jsonl")) if isinstance(i, str) and re.fullmatch("[0-9a-f]{12}", i) else []
    r = ranout(v)
    # The launcher holds the check lock before it publishes a saved run and hands it to the runner.
    if es and r.get("state") == "running" and r.get("pid") is None and freelock(os.path.join(f.st, "healscheck.lock")):
        r = {**r, "state": "failed", "reason": "The saved landing stopped before the runner recorded its process ID"}
    if "landing" in r:
        r = {**r, "landing": _fixland(f, i, r["landing"])}
        if r.get("state") != "running" and isinstance(i, str) and re.fullmatch("[0-9a-f]{12}", i) and isinstance(r["landing"], list):
            refs = git(f, "for-each-ref", "--format=%(refname:strip=4)", f"refs/heads/heals-fix/{i}/")
            if refs is None:
                r["landing"].append({"landed": False, "reason": "Git could not list the saved branches"})
            else:
                # A stopped machine can leave a branch without a landing result.
                failed = {x["step"]: x for x in r["landing"] if isinstance(x, dict) and
                          x.get("landed") is False and isinstance(x.get("step"), str)}
                for step in refs.splitlines():
                    if not re.fullmatch("judge|second|retry[0-9]*", step):
                        continue
                    if step not in failed:
                        failed[step] = {"step": step, "landed": False, "reason": "The landing did not finish"}
                        r["landing"].append(failed[step])
                    failed[step]["kept"] = True
            for item in r["landing"]:
                if not isinstance(item, dict) or item.get("landed") is not False:
                    continue
                # Old failures include git's stage lines, sometimes cut short after the first file.
                reason = item.get("reason")
                if item.get("step") in ("judge", "second") and isinstance(reason, str) and "rebase it on main first" in reason:
                    files = {e["file"] for e in es if isinstance(e.get("file"), str) and
                             ("second" if e.get("second") else "judge") == item["step"]}
                    changed = sorted(path for path in files if re.search(r"\t" + re.escape(path) + r"(?:\n|; its branch|$)", reason))
                    item.update(reason="Files changed on main during the run", changed=changed, total=len(files))
                    for e in es:
                        if e.get("file") in changed:
                            e["changed"] = True
                        if "rebase it on main first" in str(e.get("why")):
                            e["why"] = item["reason"]
    return {**r, "entries": es}


AUDIT_RUN_KEYS = ("id", "state", "start", "asked", "end", "commit", "area", "cli", "model", "effort", "fallbacks", "skeptic", "modelSkipped", "watermarkHeld", "reason")
AUDIT_FILED_STATES = ("Filed", "Landed", "Verified", "Still present", "Could not verify")
AUDIT_HELD_STATES = ("Dismissed",) + AUDIT_FILED_STATES
AUDITS = {"ssot-audit": "ssot", "fallback-audit": "fallbacks", "guard-audit": "guards", "deadcode-audit": "deadcode", "contract-audit": "contracts", "security-audit": "security", "leak-audit": "leaks", "concurrency-audit": "concurrency", "perf-audit": "perf"}
AUDIT_OPEN_CAP = 200
AUDIT_CORR_VERDICTS = ("confirmed", "disputed", "unavailable")
AUDIT_PERF_KEYS = ("resource", "complexity", "amplifier", "invariant", "measured", "profileState")
AUDIT_RESOURCES = ("CPU", "RAM", "Disk I/O", "Responsiveness")
AUDIT_MEASURED = ("hot", "measured", "context", "stale")  # the states of measure() (tools/perfprofile.py)


def _audit_cov(v):
    """Normalized audit coverage/truncation stats from a store or action record, None when v is not an object
    or lacks a numeric scannedFiles count."""
    if not isinstance(v, dict) or not isnum(v.get("scannedFiles")):
        return None
    sk = v.get("skipped")
    out = {
        "scannedFiles": v["scannedFiles"],
        "skipped": {k: n for k, n in sk.items() if isinstance(k, str) and isnum(n)} if isinstance(sk, dict) else {},
        "truncated": v.get("truncated") is True,
        "truncationReason": v["truncationReason"] if isinstance(v.get("truncationReason"), str) else None,
    }
    if isinstance(v.get("incompleteReason"), str):
        out["incompleteReason"] = v["incompleteReason"]
    for k in ("candidateGroupsTotal", "includedGroups", "handledGroups", "batchCount", "expectedPairs",
              "findingCount", "submittedPairs", "reviewedPairs", "remainingPairs", "reviewedGroups", "remainingGroups"):
        val = v.get(k)
        if type(val) is int and val >= 0:
            out[k] = val
    return out


def _audit_corroboration(v):
    """Project bounded corroboration fields from a finding, None when absent or invalid."""
    if not isinstance(v, dict) or v.get("mode") != "skeptic" or v.get("verdict") not in AUDIT_CORR_VERDICTS:
        return None
    out = {
        "mode": "skeptic",
        "verdict": v["verdict"],
        "by": v["by"] if isinstance(v.get("by"), str) else "",
        "note": v["note"] if isinstance(v.get("note"), str) else "",
    }
    if v["verdict"] == "disputed":
        if isinstance(v.get("counterLoc"), str) and v["counterLoc"]:
            out["counterLoc"] = v["counterLoc"]
        if isinstance(v.get("counterQuote"), str) and v["counterQuote"]:
            out["counterQuote"] = v["counterQuote"]
    return out


def _audit_perf(x, now):
    """The checked fields of a performance finding, with profileState: none (no measured cost), stale (an old profile, or
    a file that changed since) or fresh. It is None when the measured cost does not read. A stale cost has no text."""
    out = {"resource": x["resource"]} if x.get("resource") in AUDIT_RESOURCES else {}
    for k in ("complexity", "amplifier", "invariant"):
        v = x.get(k)
        if isinstance(v, str):
            out[k] = v
    m = x.get("measured")
    if m is None:
        return {**out, "profileState": "none"}
    until = fromdate_or(m.get("freshUntil"), None) if isinstance(m, dict) else None
    if until is None or m.get("state") not in AUDIT_MEASURED or not isinstance(m.get("text"), str):
        return {**out, "profileState": None}
    # As ca_rank() (lib/codeaudit-profile.sh) at a filing: a profile expires after its audit too.
    if m["state"] == "stale" or int(now) > until:
        return {**out, "profileState": "stale", "measured": {"state": "stale", "freshUntil": m["freshUntil"]}}
    return {**out, "profileState": "fresh",
            "measured": {"state": m["state"], "text": m["text"], "freshUntil": m["freshUntil"]}}


def _audit_perf_counts(items):
    """The Board's filter counts of the performance findings, taken before the list is cut."""
    return {"resourceCounts": {r: sum(x.get("resource") == r for x in items) for r in AUDIT_RESOURCES},
            "signalCounts": {"hot": sum(x.get("measured", {}).get("state") == "hot" for x in items),
                             "stale": sum(x["profileState"] == "stale" for x in items),
                             "disputed": sum(x.get("corroboration", {}).get("verdict") == "disputed" for x in items)}}


def _audit_filed_counts(items):
    """Counts of every tracked status in Filed & Landed, taken before any cap or page cut."""
    return {status: sum(x.get("status") == status for x in items) for status in AUDIT_FILED_STATES}


def _audit_preview(item):
    """Limit the snapshot copy of each location and card, including standalone run cards."""
    item = {k: dict(v) if isinstance(v, dict) else v for k, v in item.items()}
    corr = item.get("corroboration")
    for obj, key, limit in ((item, "quote", 1024),
                            *((v, "quote", 1024) for v in item.values() if isinstance(v, dict)),
                            (corr, "counterQuote", 1024), (corr, "counterLoc", 260), (corr, "by", 240), (corr, "note", 400),
                            (item.get("measured"), "text", 240),
                            *((item, k, 400) for k in ("complexity", "amplifier", "invariant")),
                            (item, "body", 3000), (item.get("card"), "body", 3000)):
        if not isinstance(obj, dict):
            continue
        value = obj.get(key)
        if isinstance(value, str) and len(value) > limit:
            item["previewCut"] = True
            obj[key] = value[:limit] if key in ("counterLoc", "by", "note", "text") else value[:limit - 1] + "…"
            if key == "body":
                obj["bodyCut"] = True
    return item


def _audit_run(r, folder, now, filed_cap=AUDIT_OPEN_CAP, prices=None):
    """Use the run's own coverage or its pre-scanner facts while it runs. Only a run with a profile needs now."""
    from . import auditcost
    out = {k: r.get(k) for k in AUDIT_RUN_KEYS}
    # The live judge can differ from the original chain shown for Continue.
    if r.get("state") in ("queued", "running") and isinstance(r.get("retry"), dict):
        for key in ("cli", "model", "effort"):
            out[key] = r["retry"].get(key)
    for k in ("batch", "batches"):
        val = r.get(k)
        if type(val) is int and val > 0:
            out[k] = val
    prof = r.get("profile")
    if isinstance(prof, dict):  # {used, warning, freshUntil} of ca_profile(), which never names the profile
        warn, until = prof.get("warning"), fromdate_or(prof.get("freshUntil"), None)
        # A profile that is not used has no freshUntil, and its state is None, as is that of one that does not read.
        out["profile"] = {"used": prof.get("used") is True, "warning": warn[:400] if isinstance(warn, str) else None,
                          "state": None if until is None else "stale" if int(now) > until else "fresh"}
    rid = r.get("id")
    rcov = _audit_cov(r.get("coverage"))
    if rcov is None and r.get("state") == "running" and isinstance(rid, str) and re.fullmatch("[0-9a-f]{12}", rid):
        rcov = _audit_cov(readjson(os.path.join(folder, f"{rid}.facts")))
    out["coverage"] = rcov
    if r.get("resumedFrom"):
        out["resumedFrom"] = r["resumedFrom"]
    if isinstance(r.get("findings"), list):
        out["findingCount"] = len(r["findings"])
    for key in ("cards", "skipped"):
        items = [c for c in r[key] if isinstance(c, dict)] if isinstance(r.get(key), list) else []
        if key == "skipped":
            items = auditskips.non_accepted_skips(items)
        out[key] = [_audit_preview(c) for c in items[:AUDIT_OPEN_CAP]]
        if len(items) > AUDIT_OPEN_CAP:
            out[key + "Total"] = len(items)
    filed = r.get("filed")
    pairs = [(k, v) for k, v in filed.items() if isinstance(v, str)] if isinstance(filed, dict) else []
    if filed_cap is None:
        out["filed"] = dict(pairs)
    else:
        out["filed"] = dict(pairs[:filed_cap])
        if len(pairs) > filed_cap:
            out["filedTotal"] = len(pairs)
    cost = auditcost.read_cost(os.path.dirname(folder), rid, out, prices=prices)
    if cost is not None:
        out["cost"] = cost
    return out


def _audit_card_numbers(recs):
    """Index all cards before capping the run preview so older findings remain fileable."""
    card_ns = {}
    for r in recs:
        rid = r.get("id")
        if isinstance(rid, str) and isinstance(r.get("cards"), list):
            for c in r["cards"]:
                if isinstance(c, dict) and isinstance(c.get("pairId"), str) and type(c.get("n")) is int:
                    card_ns[(rid, c["pairId"])] = c["n"]
    return card_ns


def _repo_visibility(st):
    """Read cached repository visibility from privacy-visibility.json; fail closed to 'public'."""
    data = readjson(os.path.join(st, "privacy-visibility.json"))
    if (isinstance(data, dict) and set(data.keys()) == {"repo", "visibility", "at"}
            and isinstance(data.get("repo"), str) and isinstance(data.get("at"), str)
            and data.get("visibility") == "private"):
        return "private"
    return "public"


def _ssot_held_map_fn():
    import importlib
    tools = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "tools")
    if tools not in sys.path:
        sys.path.insert(0, tools)
    return importlib.import_module("ssotaudit_gate").ssot_held_map


def _ssot_rereview(item, expected, held_by_pair):
    if expected is None:
        return None
    pid = item["pairId"]
    cn, cp = item["canonical"].get("path", ""), item["copy"].get("path", "")
    held = held_by_pair.get(expected)
    if expected != pid:
        note = ""
        if held is not None and held[1] != pid:
            st, owner = held
            note = f" (already {st})" if owner == expected else f" (already {st} under `{owner}`)"
        return {"needsRereview": True,
                "rereviewReason": f"Cited pair ({cn} and {cp}) matches `{expected}`{note}, not `{pid}`; re-review required."}
    if item.get("status") == "Open" and held is not None and held[1] != pid:
        st, owner = held
        return {"needsRereview": True,
                "rereviewReason": f"Cited pair ({cn} and {cp}) is already {st} under `{owner}`; re-review required."}
    return None


def audit_groups(store, recs, subdir, now, project=None):
    card_ns = _audit_card_numbers(recs)
    proj_by_scan = {r["id"]: r["project"] for r in recs
                    if isinstance(r.get("id"), str) and isinstance(r.get("project"), str) and r["project"]}
    opened, dismissed, filed = [], [], []
    raw_fs = store.get("findings")
    raw_leg = store.get("legacyFindings") if subdir == "ssot" else None
    raw_list = [(False, x) for x in (raw_fs if isinstance(raw_fs, list) else ())
                if isinstance(x, dict) and isinstance(x.get("pairId"), str)]
    raw_list += [(True, x) for x in (raw_leg if isinstance(raw_leg, list) else ())
                 if isinstance(x, dict) and isinstance(x.get("pairId"), str)]
    ssot_exp, held_by_pair = {}, {}
    if subdir == "ssot":
        ssot_exp, held_by_pair = _ssot_held_map_fn()(
            [x for _, x in raw_list],
            lambda x: (proj_by_scan.get(x.get("scanId")) if isinstance(x.get("scanId"), str) else None) or project,
        )
    for idx, (is_legacy, x) in enumerate(raw_list):
        sid = x.get("scanId")
        cn = card_ns.get((sid, x["pairId"])) if isinstance(sid, str) and not is_legacy else None
        item = {**x, "cardN": cn} if cn is not None else dict(x)
        if is_legacy:
            item["legacy"] = True
        if subdir == "ssot":
            flag = _ssot_rereview(item, ssot_exp.get(idx), held_by_pair)
            if flag:
                item.update(flag)
        if "corroboration" in x:
            corr = _audit_corroboration(x.get("corroboration"))
            if corr is None:
                item.pop("corroboration", None)
            else:
                item["corroboration"] = corr
        if subdir == "perf":
            item = {**{k: v for k, v in item.items() if k not in AUDIT_PERF_KEYS}, **_audit_perf(x, now)}
        st = x.get("status")
        if st == "Open" and not is_legacy:
            opened.append(item)
        elif st == "Dismissed":
            dismissed.append(item)
        elif st in AUDIT_FILED_STATES or (is_legacy and (x.get("filedIssue") is not None or x.get("filedIssues"))):
            filed.append(item)
    return {"open": opened, "dismissed": dismissed, "filed": filed}


def _audit_checkpoint(run, store, subdir=None):
    cov = run.get("coverage")
    if not isinstance(cov, dict) or cov.get("resumable") is not True or run.get("profile") is not None \
            or not run.get("end") or run.get("state") == "done" or cov.get("truncated") \
            or type(cov.get("remainingPairs")) is not int or cov["remainingPairs"] <= 0:
        return False
    saved = store.get("continuations")
    if not isinstance(saved, dict) or not re.fullmatch("[0-9a-f]{12}", str(run.get("id"))):
        return False
    targets = [run["id"]]
    resumed = run.get("resumedFrom")
    if isinstance(resumed, str) and resumed != run["id"] and re.fullmatch("[0-9a-f]{12}", resumed):
        targets.append(resumed)
    for target in targets:
        for item in saved.values():
            if not isinstance(item, dict) or item.get("scanId") != target:
                continue
            if subdir == "ssot" and item.get("pairBinding") != 1:
                return False
            result = item.get("result")
            try:
                digest = json.loads(item.get("digest"))
            except (TypeError, ValueError):
                return False
            return (isinstance(digest, list) and len(digest) == 2 and isinstance(digest[0], str)
                    and digest[1] == [run.get(k) for k in ("cli", "model", "effort", "fallbacks", "profile")]
                    and isinstance(result, dict) and all(isinstance(result.get(k), list) for k in ("cards", "findings", "skipped")))
    return False


def auditpart(acts, recs, subdir, now=None, prices=None, project=None):
    """Project one audit's findings and action records into the live snapshot. Only perf needs now, in epoch seconds."""
    folder = os.path.join(acts, subdir)
    recs = markdead(recs)
    running = sort_by([r for r in recs if r.get("state") == "running"], lambda r: [r.get("start"), r.get("asked")])
    queued = sort_by([r for r in recs if r.get("state") == "queued"], lambda r: [r.get("asked"), r.get("start")])
    ended = sort_by([r for r in recs if r.get("state") not in ("running", "queued")], lambda r: [r.get("end") or r.get("start"), r.get("start"), r.get("asked")])
    raw_run = running[-1] if running else queued[0] if queued else ended[-1] if ended else None
    store, store_err = auditskips.read_findings_store(os.path.join(folder, "findings.json"))
    run = None if raw_run is None else _audit_run(raw_run, folder, now, prices=prices)
    if run is not None:
        skips_meta = auditskips.audit_skips_meta(store, run, error=store_err)
        if skips_meta is not None:
            run["acceptedSkips"] = skips_meta
    same = run is None or store.get("lastScanId") == run["id"]
    cov = run and run["coverage"]
    if run and _audit_checkpoint(raw_run, store, subdir):
        run["canContinue"] = True
    if cov is None and not (running or queued) and (same or not store.get("lastScanId")):
        cov = _audit_cov(store.get("lastCoverage"))
    groups = audit_groups(store, recs, subdir, now, project=project)
    opened, dismissed, filed = groups["open"], groups["dismissed"], groups["filed"]
    store_u = store.get("unjudged")
    run_u = raw_run.get("unjudged") if raw_run is not None else None
    raw_u = run_u if isinstance(run_u, list) else (
        store_u if isinstance(store_u, list) and (same or not (running or queued or store.get("lastScanId"))) else [])
    unjudged = [dict(x) for x in raw_u if isinstance(x, dict) and isinstance(x.get("pairId"), str)]
    wh = (raw_run.get("watermarkHeld") is True if raw_run is not None and isinstance(raw_run.get("watermarkHeld"), bool)
          else bool(unjudged))
    ep = cov.get("expectedPairs") if isinstance(cov, dict) and type(cov.get("expectedPairs")) is int else None
    dp = cov.get("reviewedPairs") if cov else None
    if cov and dp is not None and "remainingPairs" in cov:
        ep = dp + cov["remainingPairs"]
    out = {"run": run, "coverage": cov,
           "unjudged": unjudged, "watermarkHeld": wh, "expectedPairs": ep, "decidedPairs": dp,
           "filedCounts": _audit_filed_counts(filed),
           "priorities": dict(auditprio.load_priorities(required=AUDITS.values())[subdir])}
    if subdir == "security":
        out["repoVisibility"] = _repo_visibility(os.path.dirname(acts))
    if subdir == "perf":
        out.update(_audit_perf_counts(opened))
    needs_page = False
    for key, items, cap in (("open", opened, AUDIT_OPEN_CAP), ("dismissed", dismissed, 100), ("filed", filed, 100)):
        if key == "open":
            # Sort a copy so groups["open"] stays in store order for the revision shared with auditpage.
            if len(items) > cap:
                out[key + "Total"] = len(items)
            items = auditprio.sort_open(list(items), subdir, required=AUDITS.values())
        elif len(items) > cap:
            out[key + "Total"] = len(items)
            # Keep the store order for the revision shared with auditpage.
            items = items[::-1]
            items.sort(key=auditprio.recent, reverse=True)
        previews = [_audit_preview(x) for x in items[:cap]]
        out[key] = previews
        if len(items) > cap or any(x.get("previewCut") for x in previews):
            needs_page = True
    if needs_page:
        from .tabs import digest
        out["findingsRev"] = digest(groups)
    return out


def main(argv):
    """CLI entry point for healsfixentries() (lib/healsfix.sh):
    python3 -S -m pylib.snapshot.heals fixentries <selfheals> <main> <sha> <areamap-json> <fixre>"""
    if len(argv) != 6 or argv[0] != "fixentries" or not argv[3] or argv[3].startswith("-"):
        print("usage: python3 -S -m pylib.snapshot.heals fixentries <selfheals> <main> <sha> <areamap-json> <fixre>",
              file=sys.stderr)
        return 2
    path, maindir, sha, amap, fixre = argv[1:]
    try:
        m = json.loads(amap) if amap else None
        try:
            with open(path, encoding="utf-8", errors="surrogateescape") as fh:
                text = fh.read()
        except FileNotFoundError:
            text = ""
        es = values(text, whole=True)

        def ls():
            r = subprocess.run(["git", "-C", maindir, "ls-tree", "-r", "--name-only", sha],
                               stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False)
            return r.stdout if r.returncode == 0 else None

        picked = fixentries(es, m, fixre, ls)
        if picked is None:
            return 1
        for x in picked:
            print(enc(x))
        return 0
    except (OSError, ValueError, re.error, Bad) as e:
        print(f"heals fixentries: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
