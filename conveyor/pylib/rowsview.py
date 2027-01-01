# SPDX-License-Identifier: Apache-2.0
"""The view rows of pylib/views.py: every card of the card lines as one row, as jq/rows.jq makes it (rows(),
lib/views.sh; that file's comments say what each field of a row is). A card's lines, push lines left out, are folded
one by one into the card's state (fold()), and the state then made a row (row()). Given the states kept of some cards
(snaprows(), lib/snapshot.sh), the lines are the ones past each state, and the answer is [row, state] of each card.

Each value is read as jq reads it (the helpers below): a field of null is null, of another value that is no object is
an error (JqError), which fails the view where jq fails rows(); a number jq computes is a float (views.py writes it as
jq does), and one it only passes on is kept as it was read.
"""
import functools
import json
import math
import os
import re

from .cardruns import epoch, isnum
from .schema import PAST_CALLS

MARKS = ("start", "filed", "pushed", "issue")
SESSIONS = ("seats", "build", "review", "test", "fix", "rebase", "whole", "ask")
ENDS = ("landed", "closed", "blocked", "pushed")
# The lines that are not a card's last stage line (l): its closing lines, the calls beside the review, and a refused
# landing or a fit (land, fit: landrefused() and fitrec(), lib/claim.sh), and a loopend line (the stop of the review
# before it: cardfix(), lib/card.sh), and the parent's whole-feature review (wrrec(), lib/whole.sh), written after its
# card ended, and release notes written after landing.
NOTL = ("landed", "closed", "blocked", "judge", "warm", "land", "fit", "loopend", "whole", "relnotes", *PAST_CALLS)
# The lines of a call that ran beside the review (a judge, a keep-warm ping): they move no clock, their seconds are their sec.
CALLS = ("judge", "warm")
FIRST = ("card", "issue", "mainRed", "testFile", "noIssue", "title", "time", "branch", "base", "beyond", "lane", "cardKind", "origin", "entry")
ENDLINE = ("step", "result", "sha", "reason", "retriedWhy", "tail", "kept", "time", "retriedAt", "followups", "rollout",
           "diff", "paths", "batch", "limit", "waitsOn", "filing", "open")
# How each block of a failed filing's reason starts, and the sentence each has (landfile(), lib/cardland.sh; FILINGGONE).
FILINGWHY, FILINGKEPT = "the card landed, but ", "The findings are in the kept review"
VIEWSSH = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "lib", "views.sh")


@functools.cache
def reviewblock():
    """lib/views.sh's REVIEWBLOCK, the jq regex of the reason of a card blocked by its review; read from that file, as
    packgone() (pack.py) reads its fact. ValueError unless the file sets it once, in single quotes on one line."""
    with open(VIEWSSH, encoding="utf-8") as f:
        sets = re.findall(r"^REVIEWBLOCK='([^'\n]+)'$", f.read(), re.MULTILINE)
    if len(sets) != 1:
        raise ValueError(f"{VIEWSSH}: REVIEWBLOCK='...' is set {len(sets)} times, not once")
    return sets[0]


def filingfail(x):
    """rows.jq filingfail: a blocked line of a filing that failed after the card landed (landfile(), lib/cardland.sh;
    revivefiling(), lib/gonewt.sh). Its filing, or, on a line written before blocked lines had filing, none and the
    reason each such block gives."""
    r = g(x, "reason")
    return g(x, "step") == "blocked" and (g(x, "filing") is True or (g(x, "filing") is None and isinstance(r, str)
                                                                      and r.startswith(FILINGWHY) and FILINGKEPT in r))


def issuepick(card, issue):
    """Manual seat choices share an issue's spend record and have no running card."""
    return card == f"seats-{issue}"


def wholeend(x):
    """rows.jq wholeend: the whole line of a whole-feature review that ended, the closing line of a card it is the
    first line of (whole-<parent>); health's ending() (pylib/snapshot/health.py) reads it too. Issue 3246."""
    return g(x, "step") == "whole" and g(x, "result") in ("kept", "none", "failed")


STAGES = {"picked": 0, "build": 1, "decision": 1, "fix": 3, "github": 4, "fit": 5, "land": 5, "landing": 5}
START_STEP = {"build": "build", "lint": "lint", "review": "review", "fix": "fix", "test": "tests", "github": "github", "fit": "fit", "land": "landing"}
KINDS = ("harm", "self-heals", "cleanup", "already guarded", "docs drift")
# A judged line of a GO review's tail (rows.jq tail): a finding outside the change, sorted to its list or declined.
OUTSIDE = re.compile(r"(^|\n)(OUTSIDE|SELFHEALS|DECLINED): ", re.MULTILINE)
NOFINDING = re.compile(r"^(NEW CARD|UNPROVEN|DECLINED):|^\s*$")
KEPT = re.compile(r"kept patch of card (?P<c>c[A-Za-z0-9-]+)")


class JqError(ValueError):
    """A value jq stops on: rows.jq fails there, and so does the view."""


def jtype(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "boolean"
    return {int: "number", float: "number", str: "string", list: "array", dict: "object"}.get(type(v), "number")


def g(v, *ks):
    """jq's .k1.k2...: null of null, an error of a value that is no object."""
    for k in ks:
        if v is None:
            return None
        if not isinstance(v, dict):
            raise JqError(f'cannot index {jtype(v)} with "{k}"')
        v = v.get(k)
    return v


def opt(v, k):
    """jq's .k? : nothing (None) of a value that is no object."""
    return v.get(k) if isinstance(v, dict) else None


def truth(v):
    return v is not None and v is not False


def alt(a, b):
    """jq's a // b."""
    return a if truth(a) else b


def each(v, optional=False):
    """jq's .[] (with optional, .[]?): the items of an array, the values of an object."""
    if isinstance(v, list):
        return v
    if isinstance(v, dict):
        return list(v.values())
    if optional:
        return []
    raise JqError(f"cannot iterate over {jtype(v)}")


def rank(v):
    if v is None or isinstance(v, bool):
        return 0 if v is None else 1 + v
    return 3 if isnum(v) else {str: 4, list: 5}.get(type(v), 6)


def jcmp(a, b):
    """jq's order of two values: -1, 0 or 1."""
    ra, rb = rank(a), rank(b)
    if ra != rb or ra < 3:
        return (ra > rb) - (ra < rb)
    if ra == 6:
        ka, kb = sorted(a), sorted(b)
        return jcmp(ka, kb) or jcmp([a[k] for k in ka], [b[k] for k in kb])
    if ra == 5:
        return next((c for c in map(jcmp, a, b) if c), (len(a) > len(b)) - (len(a) < len(b)))
    return (a > b) - (a < b)


def jlen(v):
    """jq's length."""
    if isnum(v):
        return abs(v)
    if v is None:
        return 0
    if isinstance(v, bool):
        raise JqError(f"boolean ({json.dumps(v)}) has no length")
    return len(v)


def jadd(a, b):
    """jq's a + b: null adds nothing; two numbers give the number jq computes (a float, but for a small whole one)."""
    if a is None or b is None:
        return a if b is None else b
    if isnum(a) and isnum(b):
        if type(a) is int and type(b) is int and abs(a + b) < 2 ** 53:
            return a + b
        return float(a) + float(b)
    if type(a) is type(b) and isinstance(a, (str, list)):
        return a + b
    if isinstance(a, dict) and isinstance(b, dict):
        return {**a, **b}
    raise JqError(f"{jtype(a)} and {jtype(b)} cannot be added")


def fromdate(v):
    """jq's fromdate of a time the engine writes (epoch(), pylib/cardruns.py); any other stops the view, as one jq
    cannot read stops rows.jq."""
    t = epoch(v)
    if t is None:
        raise JqError(f"date {json.dumps(v)} does not match format \"%Y-%m-%dT%H:%M:%SZ\"")
    return t


def text(v):
    """A value that jq's string filters (test, split, startswith) read: an error of one that is no string."""
    if not isinstance(v, str):
        raise JqError(f"{jtype(v)} cannot be matched, as it is not a string")
    return v


class Unkeyed(Exception):
    """A value no sort key orders as jcmp() does: a NaN (jcmp finds it equal to every number) or no JSON value."""


def jkey(v):
    """A key of v that Python orders as jcmp() orders v (< and == alike), its rank worked out once for the value and
    not in each comparison (rank(), once for each key); Unkeyed for a value it cannot order so."""
    r = rank(v)
    if r < 3:
        return (r,)
    if r == 3:
        if isinstance(v, float) and math.isnan(v):
            raise Unkeyed
        return (3, v)
    if r == 4:
        return (4, v)
    if r == 5:
        return (5, tuple(map(jkey, v)))
    if isinstance(v, dict):
        ks = sorted(v)
        return (6, tuple(map(jkey, ks)), tuple(jkey(v[k]) for k in ks))
    raise Unkeyed


def keysorted(xs, f):
    """[(key, x)] of the list xs in jq's order of f(x), stable (f called once for each x); None when a value has no
    key (jkey()): the caller then sorts by jcmp()."""
    try:
        ks = [jkey(f(x)) for x in xs]
    except Unkeyed:
        return None
    return sorted(zip(ks, xs), key=lambda p: p[0])


def sort_by(xs, f=lambda x: x):
    """jq's sort_by(f): stable, in jq's order of f's value (its key worked out once for each x: keysorted())."""
    xs = list(xs)
    got = keysorted(xs, f)
    if got is not None:
        return [x for _, x in got]
    return sorted(xs, key=lambda x: _order(f(x)))


def group_by(xs, f=lambda x: x):
    """jq's group_by(f): the groups in jq's order of f's value, each in its first order."""
    xs = list(xs)
    got = keysorted(xs, f)
    if got is not None:
        out = []
        for i, (k, x) in enumerate(got):
            if i and k == got[i - 1][0]:
                out[-1].append(x)
            else:
                out.append([x])
        return out
    out = []
    for x in sorted(xs, key=lambda x: _order(f(x))):
        if out and jcmp(f(out[-1][0]), f(x)) == 0:
            out[-1].append(x)
        else:
            out.append([x])
    return out


def unique(vs):
    vs = list(vs)
    got = keysorted(vs, lambda v: v)
    if got is not None:
        return [v for i, (k, v) in enumerate(got) if not i or k != got[i - 1][0]]
    out = []
    for v in sorted(vs, key=_order):
        if not out or jcmp(out[-1], v):
            out.append(v)
    return out


_order = functools.cmp_to_key(jcmp)


def nonull(d):
    """jq's with_entries(select(.value != null))."""
    return {k: v for k, v in d.items() if v is not None}


# The log entry of a line (rows.jq logline): each field and how it is read of the line x, the line's place i in the
# card's lines and the time pt of the line before it. A field of null is left out.
def _step(x):
    return x.get("step")


def _failedtest(x):
    return _step(x) == "test" and x.get("result") != "pass"


def _firstpass(x):
    return (_step(x) == "test" and x.get("result") == "pass" and x.get("before") is None and x.get("rerun") is None
            and x.get("reused") is not True)


def _reasonkept(x):
    s = _step(x)
    return ((s == "issue" and x.get("result") != "ok") or s == "test" or (s == "review" and x.get("result") in ("fail", "stopped"))
            or (s in ("judge", "relnotes") and x.get("result") == "failed") or s in ("blocked", "fix", "worktree", "lint"))


def _tail(x):
    s = _step(x)
    if s == "blocked" or _failedtest(x) or (s == "review" and x.get("result") == "NO-GO"):
        return x.get("tail")
    if s == "review" and OUTSIDE.search(text(alt(x.get("tail"), ""))):
        return x.get("tail")
    return None


def _list(x):
    lst = x.get("list")
    if _step(x) == "test" and jcmp(alt(opt(lst, "files"), 0), 0) > 0 and opt(lst, "why") is not None:
        return {"left": g(lst, "left"), "why": g(lst, "why")}
    return None


def _again(x):
    if not (_step(x) == "test" and x.get("result") == "pass" and x.get("before") == "review" and x.get("rerun") is not None):
        return None
    rc = x.get("ranCases") if isinstance(x.get("ranCases"), dict) else {}
    f = g(x.get("rerun"), "failures")
    got = [{"file": g(e, "file"), "cases": [g(c, "name") for c in each(alt(g(e, "cases"), []))]} for e in each(alt(g(f, "files"), []))]
    more = list(each(alt(g(f, "ownLimit"), [])))
    t = alt(g(f, "timeout", "file"), None)
    for n in more + ([t] if t is not None else []):
        if not isinstance(n, str):
            raise JqError(f"cannot index object with {jtype(n)}")
        got.append({"file": n, "cases": rc.get(n) if isinstance(rc.get(n), list) else []})
    return [{"file": grp[0]["file"], "cases": [] if any(e["cases"] == [] for e in grp) else unique([c for e in grp for c in e["cases"]])}
            for grp in group_by(got, lambda e: e["file"])]


def _stop(x, s):
    if _step(x) != "blocked":
        return None
    r = text(x.get("reason"))
    if r.startswith(s["nodeps"]):
        return "deps"
    if r.startswith("worktree:"):
        return "worktree"
    if r.startswith("brief:"):
        return "brief"
    return "yes" if r.startswith((s["yes"], s["lintyes"])) else None


def _kinds(j):
    xs = [{"finding": g(e, "finding"), "effect": g(e, "effect"), "reason": g(e, "reason")} for e in each(g(j, "accepted")) if isinstance(e, dict)]
    xs += [{"finding": e.get("finding"), "effect": e.get("effect"), "reason": e.get("reason"), "outside": True}
           for e in each(alt(g(j, "outside"), []), optional=True) if isinstance(e, dict)]
    return [e for e in xs if e["effect"] in KINDS and isinstance(e["effect"], str)]


def _judge(x):
    if _step(x) != "review":
        return None
    j = x.get("judge")
    acc = g(j, "accepted")
    if isinstance(acc, list):
        out = {"ran": True, "accepted": len(acc), "declined": jlen(g(j, "declined")), "go": x.get("result") == "GO" and len(acc) == 0}
        for k in ("outside", "selfheals"):
            n = jlen(alt(g(j, k), []))
            if jcmp(n, 0) > 0:
                out[k] = n
        kinds = _kinds(j)
        return {**out, "kinds": kinds} if kinds else out
    if truth(g(j, "failed")):
        return {"ran": False, "why": g(j, "failed")}
    if x.get("result") not in ("GO", "NO-GO") or not isinstance(x.get("result"), str):
        return {"ran": False, "why": "the review did not end with a verdict"}
    r = text(alt(x.get("reason"), ""))
    if any(not NOFINDING.search(p) for p in (r.split("\n") if r else [])):
        return {"ran": False, "why": "the judge is off"}
    return {"ran": False, "why": "the review had no finding"}


def loopend(x):
    return {"stop": x.get("stop"), "own": x.get("pass"), "rounds": x.get("rounds")} if isinstance(x.get("stop"), str) else None


def _grown(x):
    if _step(x) != "grown":
        return None
    gr = x.get("grown")
    out = {"files": g(gr, "files"), "after": alt(g(gr, "after"), None), "mode": g(gr, "mode"), "filed": g(gr, "filed"), "why": g(gr, "why")}
    return {**out, "cards": gr["cards"]} if isinstance(g(gr, "cards"), list) else out


def _took(x, c):
    return None if c["i"] == 0 or _step(x) in CALLS else fromdate(x.get("time")) - fromdate(c["pt"])


def _when(cond, key):
    return lambda x, c: x.get(key) if cond(x) else None


def _is(*steps):
    return lambda x: _step(x) in steps and isinstance(_step(x), str)


LOG = [(k, lambda x, c, k=k: x.get(k)) for k in ("step", "of", "result", "time", "counts", "created")] + [
    ("sec", _when(_is("pushed", "fit", *CALLS), "sec")),
    ("judgedAt", _when(_is("judge"), "judgedAt")),
    ("pingedAt", _when(_is("warm"), "pingedAt")),
    # A ping's model (warmstop()), for the track when the ping has no usage and so no priced step (track.py lmodel()).
    ("model", _when(_is("warm"), "model")),
    ("pr", _when(_is("pushed"), "pr")),
    ("flaky", _when(_is("pushed"), "flaky")),
    ("failed", lambda x, c: g(x.get("spent"), "step") if _step(x) == "blocked" else None),
    # The CLI the seat ran the line's session, review or judge on (a blocked line's: its spent session's), for the track's records.
    ("cli", lambda x, c: g(x.get("spent"), "cli") if _step(x) == "blocked" else x.get("cli")),
    ("n", lambda x, c: jlen(x.get("followups")) + jlen(x.get("asked")) if _step(x) == "filed" else None),
    ("reason", _when(_reasonkept, "reason")),
    ("gate", lambda x, c: g(x.get("lint"), "gate") if _step(x) == "lint" else None),
    ("lintCommands", lambda x, c: g(x.get("lint"), "commands") if _step(x) == "lint" else None),
    ("tail", lambda x, c: _tail(x)),
    ("outside", _when(_is("filed"), "outside")),
    ("failures", _when(_failedtest, "failures")),
    ("verdicts", _when(_is("test"), "verdicts")),
    ("mainSec", lambda x, c: g(x.get("mainRun"), "sec") if _is("test", "start")(x) else None),
    ("brokeMain", _when(_is("test"), "brokeMain")),
    ("class", _when(_is("blocked"), "class")),
    ("rerun", lambda x, c: True if _step(x) == "test" and x.get("rerun") is not None else None),
    ("list", lambda x, c: _list(x)),
    ("reused", lambda x, c: True if _step(x) == "test" and x.get("reused") is True else None),
    ("again", lambda x, c: _again(x)),
    ("ranFiles", lambda x, c: alt(x.get("ran"), []) if _firstpass(x) else None),
    ("ranCases", lambda x, c: alt(x.get("ranCases"), {}) if _firstpass(x) else None),
    ("ranWhole", lambda x, c: alt(x.get("ranWhole"), []) if _firstpass(x) else None),
    # rows.jq before: a test line's, and that of a test or lint start line (the lint's: lintgate(), lib/lint.sh).
    ("before", _when(lambda x: _step(x) == "test" or (_step(x) == "start" and x.get("of") in ("test", "lint")), "before")),
    ("waitFor", _when(_is("start"), "waitFor")),
    ("healsFix", _when(_is("start"), "healsFix")),
    # The waits a line holds, each {name, sec}, on every line that may hold them (HOLDSWAITS, lib/waits.sh, which the
    # line's record checks): the timeline's "between steps" row, or the row of the step they were in (snapshot/track.py records()).
    ("waits", lambda x, c: x.get("waits")),
    ("checkFailed", lambda x, c: True if _is("build", "fix", "rebase")(x) and jcmp(jlen(alt(opt(x.get("doneWhen"), "failed"), [])), 0) > 0 else None),
    ("stop", _stop),
    ("judge", lambda x, c: _judge(x)),
    ("survived", _when(_is("review"), "survived")),
    # A Test step's run of the issue's hidden test files (hiddentest(), lib/hidden.sh), a blocked line's copy of it marked
    # seen (hiddenblocked()), and a landed line's landedDiffers (hiddenlanded()): the Board's Hidden tests pill.
    ("hidden", _when(_is("test", "blocked"), "hidden")),
    ("landedDiffers", _when(_is("landed"), "landedDiffers")),
    # A failed run on GitHub that gets a fix round, for the belt row of the card in that fix (snapbelt.py githubfix()).
    ("githubFix", lambda x, c: {k: x.get(k) for k in ("workflow", "job", "jobStep", "fixRound", "fixRounds", "url")}
     if _step(x) == "github" and x.get("fixRound") is not None else None),
    ("loopEnd", lambda x, c: loopend(x) if _is("review", "filed", "loopend")(x) else None),
    ("grown", lambda x, c: _grown(x)),
    ("took", _took),
]
def logline(x, i, pt, consts):
    """The log entry of line x: i its place in the card's lines, pt the time of the line before it, consts rows()'s."""
    c = {**consts, "i": i, "pt": pt}
    return nonull({k: f(x, c) for k, f in LOG})


def _statsof(f):
    st = alt(g(f, "stats"), {})
    return nonull({"byModel": g(st, "byModel"), "models": g(st, "models")})


def firstused(x):
    """rows.jq firstused: a failed first try's usage, as BOTHTRIES now keeps it."""
    f = alt(g(x, "firstTry", "spent"), {})
    if not isinstance(g(f, "usage"), dict) or x.get("alsoUsed") is not None:
        return x
    if g(f, "model") is not None and jcmp(g(f, "model"), x.get("model")):
        s = _statsof(f)
        return {**x, "alsoUsed": [{"model": g(f, "model"), "usage": g(f, "usage"), **({"stats": s} if s else {})}]}
    if isinstance(x.get("usage"), dict):
        return x
    s = _statsof(f)
    y = {**x, "usage": g(f, "usage")}
    if y.get("stats") is None and not s:
        return y
    base = alt(y.get("stats"), {})
    if not isinstance(base, dict):
        raise JqError(f"cannot delete fields of {jtype(base)}")
    y["stats"] = {**{k: v for k, v in base.items() if k not in ("byModel", "models")}, **s}
    return y


def _writes(j):
    u = g(j, "usage") if isinstance(j, dict) else None
    if not isinstance(u, dict):
        return None
    w, w1 = (u.get(k) if isnum(u.get(k)) else 0 for k in ("write", "write1h"))
    return {"model": j.get("model"), "write": w, "write1h": w1} if jcmp(jadd(w, w1), 0) > 0 else None


def _resumed(x):
    """A fix step's resumedFix and resumeLost, true only, else None (rows.jq resumed): a step line's or a failed one's."""
    return {k: True if _step(x) == "fix" and x.get(k) is True else None for k in ("resumedFix", "resumeLost")}


def stepline(x, pt):
    """A step of a line that is no mark and not the card's first such line (rows.jq stepline): a line's own sec goes in
    ran, which Metrics reads first; a whole line with ran: false keeps False in ran so pricing treats it as no model
    run. A warm line moves no clock (see fold()) and may carry no sec, so its sec stays its own call's sec, not the
    time since pt."""
    x = firstused(x)
    sec = x.get("sec") if _step(x) == "warm" else fromdate(x.get("time")) - fromdate(pt)
    out = {"step": _step(x), "time": x.get("time"), "sec": sec, "tokens": x.get("tokens"), "usage": x.get("usage")}
    if truth(x.get("model")):
        out["model"] = x["model"]
    more = {k: x.get(k) for k in ("result", "effort", "counts", "tests", "stats", "unread", "alsoUsed")}
    if isinstance(x.get("account"), str) and x["account"]:
        more["account"] = x["account"]
    if isinstance(x.get("attemptAccounts"), list) and len(x["attemptAccounts"]) > 1:
        more["attemptAccounts"] = x["attemptAccounts"]
        if isinstance(x.get("attemptReasons"), list) and x["attemptReasons"]:
            more["attemptReasons"] = x["attemptReasons"]
    more.update(ran=False if _step(x) == "whole" and x.get("ran") is False else x.get("sec"), route=x.get("route"), wait=alt(x.get("slotWait"), x.get("wait")) if _step(x) == "test" else None,
                waitAt=x.get("slotWaitAt") if _step(x) == "test" else None, runEnd=x.get("runEnd") if _step(x) == "test" else None,
                judgeWrites=_writes(x.get("judge")), **_resumed(x))
    return {**out, **nonull(more)}


def spentline(x, pt):
    sp = firstused(x["spent"])
    tk = g(sp, "tokens")
    out = {"step": sp.get("step"), "time": x.get("time"), "sec": fromdate(x.get("time")) - fromdate(pt),
           "tokens": {"claude": alt(g(tk, "claude"), 0), "codex": alt(g(tk, "codex"), 0)}, "usage": sp.get("usage")}
    if truth(sp.get("model")):
        out["model"] = sp["model"]
    more = {"result": "fail", **{k: sp.get(k) for k in ("effort", "stats", "unread", "alsoUsed")}, "ran": sp.get("sec"), "route": sp.get("route"),
            **_resumed(sp)}
    if isinstance(sp.get("account"), str) and sp["account"]:
        more["account"] = sp["account"]
    if isinstance(sp.get("attemptAccounts"), list) and len(sp["attemptAccounts"]) > 1:
        more["attemptAccounts"] = sp["attemptAccounts"]
        if isinstance(sp.get("attemptReasons"), list) and sp["attemptReasons"]:
            more["attemptReasons"] = sp["attemptReasons"]
    return {**out, **nonull(more)}


def start(k):
    """The state of card k before its first line (rows.jq start)."""
    return {"k": k, "an": 0, "at": None, "log": [], "le": None, "lc": None, "lb": None, "n": 0, "gt": None, "first": None, "l": None,
            "r": 0, "s1": [], "s2": [], "wl": False, "wr": False, "rf": False, "tc": None, "tx": None, "dep": None, "wt": None,
            "vis": None, "dw": None, "st": None, "sp": None, "pk": None}


def _kept(reason, head):
    return isinstance(reason, str) and reason.startswith(head)


def _bystep(s, x):
    step = _step(x)
    if step == "review":
        s["r"], s["vis"] = jadd(s.get("r"), 1), x.get("visible")
    elif step == "brief":
        s["dep"] = alt(x.get("depth"), None)
    elif step == "split":
        s["sp"] = {"result": x.get("result"), "split": x.get("split")}
    elif step == "worktree":
        if not truth(s.get("wt")):
            s["wt"] = {k: x.get(k) for k in ("reason", "account", "reviewAccount", "limit")}
        s["wl"] = truth(s.get("wl")) or _kept(x.get("reason"), "landing from the kept patch")
        s["wr"] = truth(s.get("wr")) or _kept(x.get("reason"), "reviewing the kept patch")


def _nomark(s, x, gt):
    step = _step(x)
    first = s.get("n") == 0 and isnum(s.get("n"))
    if first:
        s["first"] = {k: x.get(k) for k in FIRST}
    # A whole review, ask call, or manual seat choice can be the first line. Time each press on its own.
    manual = step == "seats" and issuepick(x.get("card"), x.get("issue"))
    if first and step not in ("whole", "ask") and not manual:
        pass
    elif _is(*SESSIONS)(x) or (step in ("judge", "split", "grown") and "sec" in x) or (step in ("warm", "fit", "relnotes", *PAST_CALLS) and isinstance(x.get("usage"), dict)) \
            or (step in ("fit", "relnotes", *PAST_CALLS) and isinstance(x.get("unread"), str)):
        s["s1"] = jadd(s.get("s1"), [stepline(x, x.get("time") if first or manual else gt)])
        # A whole review keeps its judge inline, without a separate judge record.
        if step == "whole" and isinstance(x.get("judge"), dict) and "sec" in x["judge"]:
            judge = {**x["judge"], "step": "judge", "time": x["time"]}
            s["s1"].append(stepline(judge, x["time"]))
            s["tc"] = jadd(s.get("tc"), g(judge, "tokens", "claude"))
            s["tx"] = jadd(s.get("tx"), g(judge, "tokens", "codex"))
    elif step == "blocked" and isinstance(x.get("spent"), dict):
        s["s2"] = jadd(s.get("s2"), [spentline(x, gt)])
    s["n"], s["gt"] = jadd(s.get("n"), 1), gt if step in CALLS else x.get("time")
    if not _is(*NOTL)(x):
        s["l"] = {"step": step, "result": x.get("result"), **({"before": x["before"]} if truth(x.get("before")) else {}),
                  **({"decision": x.get("decision")} if step == "decision" else {})}
    s["tc"], s["tx"] = jadd(s.get("tc"), g(x.get("tokens"), "claude")), jadd(s.get("tx"), g(x.get("tokens"), "codex"))
    s["st"] = jadd(s.get("st"), alt(x.get("stalls"), 0))
    s["rf"] = truth(s.get("rf")) or step == "rebase" or (step == "test" and x.get("result") == "fail" and x.get("before") != "review")
    _bystep(s, x)
    if truth(x.get("doneWhen")):
        s["dw"] = x["doneWhen"]
    if isinstance(x.get("pick"), dict):
        s["pk"] = x["pick"]


def fold(s, x, consts):
    """The state s after one more line x of its card (rows.jq fold)."""
    i, pt, gt, step = s.get("an"), s.get("at"), s.get("gt"), _step(x)
    if isinstance(s.get("log"), list):
        s["log"].append(logline(x, i, pt, consts))
    else:
        s["log"] = jadd(s.get("log"), [logline(x, i, pt, consts)])
    s["an"], s["at"] = jadd(i, 1), pt if step in CALLS else x.get("time")
    # A pushed line does not follow a blocked line of a failed filing (rows.jq endline): the card landed, then its filing failed.
    if _is(*ENDS)(x) and not (step == "pushed" and filingfail(s.get("le"))):
        s["le"] = {k: x.get(k) for k in ENDLINE}
    if _is("landed", "closed")(x) or (i == 0 and wholeend(x)):
        s["lc"] = {k: x.get(k) for k in ENDLINE}
    if step == "landed" and x.get("notesMissing"):
        s["releaseNotes"] = {"status": "failed", "reason": x["notesMissing"]}
    elif step == "relnotes":
        s["releaseNotes"] = {"status": "ok", **x["releaseNotes"]} if x["result"] == "ok" else {"status": "failed", "reason": x["reason"]}
    # A card files its follow-ups after it lands (cardland(), lib/cardland.sh): a filed line after its landed line
    # gives that landed line its follow-ups. A landed line that names its own (written before that order) keeps them.
    if step == "filed" and isinstance(s.get("lc"), dict) and s["lc"].get("step") == "landed" and s["lc"].get("followups") is None:
        s["lc"] = {**s["lc"], "followups": x.get("followups")}
    # So too its asked: what the owner's FILE answers filed (landfile(), lib/cardland.sh), each an issue number or a card id.
    if step == "filed" and isinstance(s.get("lc"), dict) and s["lc"].get("step") == "landed" and s["lc"].get("asked") is None:
        s["lc"] = {**s["lc"], "asked": x.get("asked")}
    if step == "blocked":
        s["lb"] = x.get("time")
    if not _is(*MARKS)(x):
        _nomark(s, x, gt)
    return s


def latest_start(log):
    """Keep a step through its result until the next start. A different result without a start is an older record."""
    finished = None
    for line in reversed(log):
        step = line.get("step")
        if step == "start":
            name = line.get("of")
            if isinstance(name, str) and name in START_STEP and finished in (None, name):
                return line, finished is not None
            break
        if step in ("decision", "brief", "rebase", "picked", "blocked"):
            break
        if step in START_STEP:
            if finished:
                break
            finished = step
    return None, False


def _at(s, consts):
    f, l = s.get("first"), s.get("l")
    ls = g(l, "step")
    if ls == "brief":
        return next(a for t, a in ((g(f, "branch"), "review"), (s.get("wl"), "landing"), (s.get("wr"), "review"), (True, "build")) if truth(t))
    if ls in ("build", "fix", "rebase") and isinstance(ls, str):
        return "review"
    if ls == "test":
        return "fix" if g(l, "result") == "fail" else "review" if g(l, "before") == "review" else "landing"
    if ls == "github":
        return "fix" if g(l, "result") == "fail" else "landing"
    if ls == "decision":
        log = s.get("log") or []
        if not isinstance(log, list):
            raise JqError(f"cannot index {jtype(log)} with number")
        return "decision" if g(log[-1] if log else None, "step") == "decision" else "build"
    if ls != "review":
        return "picked"
    res = g(l, "result")
    if res in ("GO", "NO-GO") and isinstance(res, str):
        return "landing" if res == "GO" or jcmp(s.get("r"), consts["max"]) >= 0 or truth(s.get("rf")) else "fix"
    return "review"


def _name(f):
    for k, form in (("mainRed", "Main is red ({})"), ("testFile", "Tests page: {}")):
        v = g(f, k)
        if isinstance(v, str):
            return form.format(v[:12] if k == "mainRed" else v)
    if truth(g(f, "noIssue")):
        return g(f, "noIssue")
    b = g(f, "branch")
    return f"Branch: {b}" if jcmp(g(f, "issue"), 0) == 0 and isinstance(b, str) else None


def _from(wt):
    r = text(alt(g(wt, "reason"), ""))
    m = None if re.search("built from nothing", r) else KEPT.search(r)
    return m["c"] if m else None


def _x(s, at, end, consts, review):
    f, wt, sp = s.get("first"), s.get("wt"), s.get("sp")
    ls = g(s.get("l"), "step")
    closed = g(end, "step") == "closed" and g(end, "reason") in consts["shut"] and isinstance(g(end, "reason"), str)
    return {"at": "brief" if at == "picked" else "tests" if at == "landing" and ls != "test" else START_STEP.get(at, at),
            "review": review,
            "decision": alt(g(s.get("l"), "decision"), None) if at == "decision" else None,
            "releaseNotes": s.get("releaseNotes"),
            "tokens": {"claude": s.get("tc"), "codex": s.get("tx")},
            "endAt": alt(g(end, "time"), None), "retriedAt": alt(g(end, "retriedAt"), None), "retriedWhy": alt(g(end, "retriedWhy"), None),
            "waitsOn": g(end, "waitsOn") if g(end, "step") == "blocked" and isinstance(g(end, "waitsOn"), str) else None,
            "open": len(end["open"]) if g(end, "step") == "landed" and isinstance(g(end, "open"), list) and end["open"] else None,
            "blockedAt": s.get("lb") if closed else None, "followups": alt(g(end, "followups"), []), "asked": alt(g(end, "asked"), []), "rollout": alt(g(end, "rollout"), []),
            "branch": alt(g(f, "branch"), None), "base": alt(g(f, "base"), None),
            **{k: alt(g(end, k), None) for k in ("diff", "paths", "batch")}, "depth": s.get("dep"), "from": _from(wt),
            "accounts": None if wt is None else {k: alt(g(wt, k), None) for k in ("account", "reviewAccount")},
            "limit": {"before": alt(g(wt, "limit"), None), "after": alt(g(end, "limit"), None)},
            "visible": alt(s.get("vis"), ""), "doneWhen": s.get("dw"), "stalls": s.get("st"), "beyond": alt(g(f, "beyond"), None),
            "lane": alt(g(f, "lane"), None), "cardKind": alt(g(f, "cardKind"), None), "origin": alt(g(f, "origin"), None),
            "entry": alt(g(f, "entry"), None),
            "split": None if sp is None else {"result": g(sp, "result"), "slices": jlen(alt(g(sp, "split", "slices"), [])),
                                              "filed": alt(g(sp, "split", "filed"), None), "cards": alt(g(sp, "split", "cards"), None),
                                              **({"held": True} if g(sp, "split", "held") is True else {})},
            "pick": s.get("pk"), "log": s.get("log")}


def _reason(end):
    why = alt(g(end, "retriedWhy"), "")
    return jadd(alt(g(end, "reason"), ""), "" if why == "" else jadd("; ", why))


def row(s, consts):
    """The card's row of its state s (rows.jq row)."""
    f, r = s.get("first"), s.get("r")
    end = s.get("le") if g(s.get("le"), "step") == "blocked" else s.get("lc")
    begun, finished = latest_start(s["log"]) if end is None else (None, False)
    at = begun["of"] if begun else _at(s, consts)
    review = jadd(r, 0 if finished else 1) if begun and at == "review" else None
    stage = STAGES[at] if at in STAGES else 4 if jcmp(jadd(r, 0 if g(s.get("l"), "step") == "review" else 1), 1) > 0 else 2
    return {"card": g(f, "card"), "issue": g(f, "issue"), "name": _name(f), "title": alt(g(f, "title"), ""), "step": alt(g(end, "step"), at),
            "stage": stage, "reviews": r, "startedAt": g(f, "time"), "stepAt": begun["time"] if begun else s.get("gt"), "steps": jadd(s.get("s1"), s.get("s2")),
            "result": alt(g(end, "result"), ""), "sha": alt(g(end, "sha"), ""), "reason": _reason(end),
            "tail": alt(g(end, "tail"), ""), "kept": alt(g(end, "kept"), ""), "x": _x(s, at, end, consts, review)}


def rows(lines, consts, kept=None):
    """The rows of the card lines (each a Line of pylib/views.py, read through its CardRecord), each card's as rows.jq gives it; with kept (the states given), [row,
    state] of each card the lines name, its kept state folded on. consts: max, the reviews a card has; nodeps, yes,
    lintyes, the reasons' starts; shut, the reasons of a card shut."""
    groups = group_by((o for o in lines if o.get("step") != "push"), lambda o: o.get("card"))
    ks ={json.dumps(g(st, "k")): st for st in kept or []}
    out = []
    for grp in groups:
        k = grp[0].get("card")
        s = alt(ks.get(json.dumps(k)), None) if kept is not None else None
        if s is not None and not isinstance(s, dict):
            raise JqError(f"cannot index {jtype(s)} with \"an\"")
        s = s if s is not None else start(k)
        for x in grp:
            s = fold(s, x, consts)
        out.append(row(s, consts) if kept is None else [row(s, consts), s])
    return out
