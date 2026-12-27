# SPDX-License-Identifier: Apache-2.0
"""The test history as the snapshot's tests part reads it (lib/testfiles.sh): the record lines it keeps (TESTLINE),
the test history's start (HISTFROM: fromstart, startlines), the runs and test edits on record (RUNDEFS), the files a
failed test step counts for and its failure as the Board shows it (OWNERS, FAILURE), a file flaky again (FLAKYAGAIN,
lib/flaky.sh) and a Board filing as its cards left it (optimize). Each value is read as jq reads it: a field of a
value that is no object raises JqError where jq stops, which fails the tests part as it fails testspart()."""
import math
import re

from .jqv import (
    JqError,
    add,
    alt,
    capture,
    each,
    fromdate_or,
    g,
    isnum,
    jcmp,
    jlen,
    jtype,
    loads,
    max_by,
    sort_by,
    tostring,
    unique,
)
from .metrics import med as median
from .metrics import r3
from .testfiles import caseowners, owners

STEP = re.compile(r'"step":"(test|picked|bugproof|blocked|closed|landed|review)"')
COVERED = re.compile(r"^COVERED-BY: [^\s:]+: ")


def ix(v, k):
    """jq's .[k] of an object (null of null; an error of another value, or of a key that is no string)."""
    if v is None:
        return None
    if not isinstance(v, dict) or not isinstance(k, str):
        raise JqError(f"cannot index {jtype(v)} with {jtype(k)}")
    return v.get(k)


def strs(v):
    return v if isinstance(v, str) else None


def arr(v):
    return v if isinstance(v, list) else []


def objs(v):
    return [x for x in v if isinstance(x, dict)]


def jsonl(text):
    """JSONL's jsonl: each line of the text that reads as a JSON object."""
    out = []
    for y in (text or "").split("\n"):
        try:
            v = loads(y)
        except ValueError:
            continue
        if isinstance(v, dict):
            out.append(v)
    return out


def _cut(v):
    return v[-1500:] if isinstance(v, str) else v


def _testpart(l, out):
    """TESTLINE's fields of a test line l, added to out (plus checks: true so weeklycardcost() skips failed
    test.checkCommand lines where no test file ran)."""
    out.update({k: l.get(k) for k in ("times", "clocks", "timed", "carried", "partial", "reused", "wait", "run")})
    if l.get("checks") is True:
        out["checks"] = True
    if l.get("result") == "fail" or l.get("rerun") is not None:
        rr = l.get("rerun")
        if isinstance(rr, dict) and "tail" in rr:
            rr = {**rr, "tail": _cut(rr["tail"])}
        out.update(verdicts=l.get("verdicts"), failures=l.get("failures"), rerun=rr, tail=_cut(l.get("tail")))


def testline(text):
    """TESTLINE: a record line as the tests part keeps it; None for a line it does not keep."""
    if not STEP.search(text):
        return None
    try:
        l = loads(text)
    except ValueError:
        return None
    if not isinstance(l, dict):
        return None
    s = l.get("step")
    out = {k: l.get(k) for k in ("card", "issue", "step", "time", "result")}
    if s == "test":
        _testpart(l, out)
    elif s == "landed":
        out.update(sha=l.get("sha"), testedits=l.get("testedits"))
    elif s == "bugproof":
        out["speed"] = l.get("speed")
    elif s == "blocked":
        out["reason"] = l.get("reason")
    elif s == "review":
        r = l.get("reason")
        out["reason"] = "\n".join(y for y in r.split("\n") if COVERED.search(y)) if isinstance(r, str) else r
    return out


def fromstart(st, x):
    """HISTFROM's fromstart($s): x is on or after the start (all are, with none)."""
    return st == "" or (isinstance(g(x, "time"), str) and jcmp(x["time"], st) >= 0)


def suitewhole(xs):
    """The line of xs (suiteruns.jsonl) of the last whole-suite run, SPTIMED's choice: the newest that has a number in
    wall (a run of chosen files, a run by hand or a line written by hand has none); None with none."""
    return max_by([x for x in xs if isinstance(x, dict) and isnum(x.get("wall"))], lambda x: alt(x.get("time"), ""))


def suitetimed(xs):
    """SPTIMED's suitetimed: the newest run that has a wall (suitewhole()), {time, wall, yieldSec, cpu, files}; None with none."""
    w = suitewhole(xs)
    if w is None:
        return None
    y, fs = w.get("yieldSec"), w.get("files")
    cs = [v["cpu"] for v in (fs.values() if isinstance(fs, dict) else []) if isinstance(v, dict) and isnum(v.get("cpu"))]
    return {"time": w.get("time"), "wall": w["wall"],
            "yieldSec": y if isnum(y) and y >= 0 and math.floor(y) == y else None,
            "cpu": r3(add(cs)) if cs else None, "files": len(fs) if isinstance(fs, dict) else None}


def ranon(o, k, st):
    """startlines' test of a file k: its run time in o is on or after the start st."""
    return isinstance(o.get(k), str) and jcmp(o[k], st) >= 0


def timedon(o, x, st):
    """startlines' test of a timed entry x: ranon of its file, after $o[$k] (an error of a key that is no string, as jq's)."""
    k = g(x, "file")
    ix(o, k)
    return ranon(o, k, st)


def startlines(ls, st, history=None):
    """HISTFROM's startlines($s): the card test lines on or after the start, each with the times of a run on or after it
    (a carried file's time is that of the card's last line that ran it whole)."""
    if st == "":
        return ls
    h, out = history if history is not None else {}, []
    for l in ls:
        c = tostring(g(l, "card"))
        cf = l.get("carried") if isinstance(l.get("carried"), list) else []
        o = {}
        ks = [k for v in (l.get("times"), l.get("clocks")) if isinstance(v, dict) for k in sorted(v)]
        ks += [x["file"] for x in objs(arr(l.get("timed"))) if isinstance(x.get("file"), str)]
        for fl in ks + cf:
            if not isinstance(fl, str):
                raise JqError(f"cannot index object with {jtype(fl)}")
            if any(jcmp(x, fl) == 0 for x in cf):
                was = [x for x in h.get(c) or [] if x["r"] is not True and not any(y == fl for y in x["c"]) and not any(y == fl for y in x["p"])]
                o[fl] = was[-1]["t"] if was else None
            else:
                o[fl] = l.get("time")
        if isinstance(l.get("time"), str) and jcmp(l["time"], st) >= 0:
            n = dict(l)
            for key in ("times", "clocks"):
                if isinstance(n.get(key), dict):
                    n[key] = {k: v for k, v in n[key].items() if ranon(o, k, st)}
            if isinstance(n.get("timed"), list):
                n["timed"] = [x for x in n["timed"] if timedon(o, x, st)]
            out.append(n)
        h.setdefault(c, []).append({"t": l.get("time"), "c": cf, "p": l.get("partial") if isinstance(l.get("partial"), list) else [],
                                    "r": l.get("reused") is True})
    return out


def testruns(ls, su):
    """RUNDEFS' testruns($ls; $su): each run of a test file on record, a card's and a suite run line's (a line with
    `how: "hand"`, a run of chosen files, is no whole-suite run: whole false, hand true, with its result)."""
    out = []
    for l in ls:
        t = l.get("times")
        if not isinstance(t, dict):
            continue
        k = l.get("clocks") if isinstance(l.get("clocks"), dict) else {}
        for fl in sorted({**t, **k}):
            if isnum(t.get(fl)) or isnum(k.get(fl)):
                out.append({"file": fl, "cpu": t.get(fl) if isnum(t.get(fl)) else None, "sec": k.get(fl) if isnum(k.get(fl)) else None,
                            "card": l.get("card"), "time": l.get("time"), "whole": False})
    for w in su:
        fs, hand = w.get("files"), w.get("how") == "hand"
        for fl, v in (fs.items() if isinstance(fs, dict) else []):
            if isinstance(v, dict):
                out.append({"file": fl, "cpu": v.get("cpu") if isnum(v.get("cpu")) else None, "sec": v.get("sec") if isnum(v.get("sec")) else None,
                            "card": None, "time": w.get("time"), "whole": not hand, "result": strs(v.get("result")),
                            **({"hand": True} if hand else {})})
    return out


def alledits(cr):
    """RUNDEFS' alledits($cr): each test edit of a landed line, newest first, with its card, issue and time."""
    out = []
    for l in reversed(cr):
        if l.get("step") == "landed" and isinstance(l.get("testedits"), list):
            out += [{"card": l.get("card"), "issue": l.get("issue"), "time": l.get("time"), **e} for e in objs(l["testedits"])
                    if isinstance(e.get("file"), str)]
    return out


class Owners:
    """OWNERS: the files a case, a flaky entry or a failed test line counts for, from the test owners (defs, refs)."""

    def __init__(self, defs, refs):
        self.defs, self.refs = defs, refs

    def owners(self, fl, c):
        return owners(self.defs, self.refs, fl, c)

    def caseowners(self, s):
        return caseowners(self.defs, self.refs, s)

    def failedfiles(self, l):
        out = []
        for x in objs(arr(g(l, "failures", "files"))):
            fl = strs(x.get("file"))
            if fl is None:
                continue
            cs = x.get("cases")
            if isinstance(cs, list) and cs:
                for c in cs:
                    n = g(c, "name")
                    if isinstance(n, str):
                        out += self.owners(fl, n)
            else:
                out.append(fl)
        fa = g(l, "failures")
        to = fa.get("timeout") if isinstance(fa, dict) else None
        if isinstance(to, dict) and isinstance(to.get("file"), str):
            out.append(to["file"])
        ol = fa.get("ownLimit") if isinstance(fa, dict) else None
        out += [x for x in arr(ol) if isinstance(x, str)]
        return unique(out)

    def failedrun(self, l):
        """FAILURE's failedrun: a test line as a failed step, None for a line that is none."""
        rf = g(l, "rerun", "failures")
        if l.get("result") == "fail":
            if not isinstance(rf, dict):
                return l
            n = {**l, "again": self.failedfiles(l), "ownFiles": arr(g(l, "failures", "files"))}
            to = rf.get("timeout")
            more = ([to["file"]] if isinstance(to, dict) and isinstance(to.get("file"), str) else []) + [x for x in arr(rf.get("ownLimit")) if isinstance(x, str)]
            fs = [*arr(g(l, "failures", "files")), *arr(rf.get("files")), *({"file": x, "cases": []} for x in more)]
            fa = g(n, "failures")
            n["failures"] = {**(fa or {}), "files": fs}
            return n
        if l.get("result") == "pass" and isinstance(rf, dict):
            return {**l, "failures": {k: v for k, v in rf.items() if k != "timeout"}, "tail": g(l, "rerun", "tail")}
        return None

    def fverdicts(self, l, fl):
        """FAILURE's fverdicts($f): the verdicts of one failed step's cases that count for the file fl."""
        return [x["verdict"] for x in objs(arr(l.get("verdicts"))) if any(o == fl for o in (self.caseowners(x["case"]) if isinstance(x.get("case"), str) else []))
                and isinstance(x.get("verdict"), str)]

    def fverdict(self, l, fl):
        """FAILURE's fverdict($f): the verdict of one failed step for the file fl: main, slow, flaky, card or None."""
        v = self.fverdicts(l, fl)
        return next((w for w in ("main", "slow", "flaky", "card") if w in v), None)

    def notown(self, l, fl):
        """FAILURE's notown($f): the step failed in fl on main too, slow or flaky, with no case of the card's own there."""
        v = self.fverdicts(l, fl)
        return any(w in ("main", "slow", "flaky") for w in v) and "card" not in v

    def failure(self, l, fl):
        """FAILURE's failure($f): one failed step as a failure of the file fl."""
        vs = objs(arr(l.get("verdicts")))
        verdict = self.fverdict(l, fl)
        cases = []
        for x in objs(arr(g(l, "failures", "files"))):
            if not isinstance(x.get("file"), str):
                continue
            for c in arr(x.get("cases")):
                n = g(c, "name")
                if isinstance(n, str) and fl in self.owners(x["file"], n):
                    cases.append(n)
        cv = {}
        for x in vs:
            c = x.get("case")
            if not isinstance(c, str) or ": " not in c:
                continue
            i = c.index(": ")
            if fl in self.owners(c[:i], c[i + 2:]) and isinstance(x.get("verdict"), str):
                cv[c[i + 2:]] = x["verdict"]
        return {"card": l.get("card"), "issue": l.get("issue"), "time": l.get("time"), "verdict": verdict, "cases": unique(cases),
                "caseVerdicts": cv, "tail": self.tail(l, fl)}

    def tail(self, l, fl):
        ag = l.get("again")
        rf = g(l, "rerun", "failures")
        if not isinstance(ag, list):
            fs = g(l, "failures", "files")
        elif any(x == fl for x in ag):
            fs = l.get("ownFiles")
        else:
            fs = g(rf, "files")
        t = next((x["output"] for x in objs(arr(fs)) if jcmp(x.get("file"), fl) == 0 and isinstance(x.get("output"), str)), None)
        if t is None:
            t = g(l, "rerun", "tail") if isinstance(ag, list) and not any(x == fl for x in ag) else l.get("tail")
        return t[-1500:] if isinstance(t, str) else None

    def again(self, fl, flaky, t, d):
        """FLAKYAGAIN's again($f; $t; $d): the issue last filed for the file when it is flaky again, else None."""
        def mine(x):
            return isinstance(x.get("case"), str) and fl in self.caseowners(x["case"])
        es = sort_by([x for x in objs(arr(g(flaky, "entries"))) if mine(x) and alt(fromdate_or(x.get("time")), 0) > t - d * 86400],
                     lambda x: x.get("time"))
        fd = [x for x in objs(arr(g(flaky, "filed"))) if mine(x) and isnum(x.get("issue"))]
        i = fd[-1] if fd else None
        if len(unique([x.get("source") for x in es])) >= 2 and i is not None and jcmp(tostring(alt(i.get("time"), "")), es[-1].get("time")) < 0:
            return i["issue"]
        return None


def mutsaid(m):
    return None if m is None else {"at": g(m, "at"), "killed": g(m, "killed"), "of": jlen(g(m, "mutants"))}


def optimize(o, r, cr, mu):
    """optimize($r): a Board filing (or a Tests page card of no issue) as its cards left it, given the runs of its file r."""
    if o.get("issue") is None:
        c = [x for x in cr if o.get("card") is not None and jcmp(x.get("card"), o.get("card")) == 0]
    else:
        c = [x for x in cr if jcmp(x.get("issue"), o.get("issue")) == 0]
    ld = next((x for x in c if x.get("step") == "landed"), None)
    ps = [x for x in c if x.get("step") == "bugproof" and isinstance(x.get("speed"), dict) and (ld is None or jcmp(x.get("card"), ld.get("card")) == 0)]
    p = alt(ps[-1]["speed"], {}) if ps else {}
    rv = [x for x in c if x.get("step") == "review" and ld is not None and jcmp(x.get("card"), ld.get("card")) == 0]
    why = (strs(rv[-1].get("reason")) if rv else None) or ""
    cov = unique([m["f"] for m in (capture(y, r"^COVERED-BY: (?<f>[^\s:]+): ") for y in why.split("\n")) if m])
    ns = [x for x in c if x.get("step") not in ("closed", "landed", "review")]
    n = ns[-1] if ns else None
    since = None if ld is None else [x["cpu"] for x in r if jcmp(x.get("time"), ld.get("time")) > 0 and isnum(x.get("cpu"))]
    st = "landed" if ld is not None else "closed" if any(x.get("step") == "closed" for x in c) else "open" if n is None \
        else "blocked" if n.get("step") == "blocked" else "building"

    def mut(after):
        if ld is None:
            return None
        ms = [m for m in mu if jcmp(m.get("file"), o.get("file")) == 0 and m.get("state") == "done"
              and jcmp(m.get("at"), ld.get("time")) == (1 if after else -1)]
        return mutsaid(max_by(ms, lambda m: m.get("at")))
    out = {"issue": o.get("issue"), "time": o.get("time"), "state": st, "reason": n.get("reason") if st == "blocked" and n else None,
           "sha": alt(g(ld, "sha"), None), "landed": alt(g(ld, "time"), None), "fix": alt(g(p, "fix"), None),
           "into": cov if g(p, "fix") == "deleted" else alt(g(p, "into"), []), "before": alt(g(p, "before"), None),
           "after": alt(g(p, "after"), None), "since": None if since is None else r3(median(since)), "sinceRuns": jlen(since),
           "mutantsBefore": mut(False), "mutantsAfter": mut(True)}
    if "outcome" in p:
        out["speed"] = p
    if o.get("issue") is None:
        out.update(card=o.get("card"), name="No issue", id=o.get("id"))
    return out


__all__ = ["Owners", "alledits", "arr", "each", "fromstart", "ix", "jsonl", "median", "mutsaid", "objs", "optimize", "r3",
           "startlines", "strs", "testline", "testruns"]
