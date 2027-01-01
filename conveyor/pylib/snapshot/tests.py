# SPDX-License-Identifier: Apache-2.0
"""The snapshot's tests, testMap and testActions (after reviewerRates): the tests part of
each test file's figures, the test settings and the totals (testspart(), lib/testfiles.sh, whose comments say what
each field holds; spine, the Card Spine, is this part's alone: spine()), the Test map part (mapboard(), testmap.py)
and the test actions (testacts(), testmap.py, with the Tests seat and the limits of a debug run). tests is None when the pack cannot be read or the shell's jq stops on a
value. Its settings.survey, suitePlan and suiteNow are suite.py's, put in by snaptail.py (with weeklyCardCost from
weeklycardcost(), passed through the cached part as _weeklyCardCost and stripped by snaptail.suitein()). The tests,
testMap and owners parts are kept between builds under keys of what they read (keys(), parts.keyed())."""
import json
import math
import os

from ..views import PrintedRow, enc
from . import procs, testkeys, testsreset, teststrim
from .acts import Bad, values
from .facts import PackError, readtext
from .jqv import (
    JqError,
    add,
    alt,
    fromdate_or,
    g,
    group_by,
    isnum,
    jcmp,
    jin,
    jlen,
    jmax,
    loads,
    local,
    max_by,
    opt,
    sort_by,
    test,
    todate,
)
from .linesum import sha
from .metrics import med as median
from .metrics import r3
from .parts import git, keyed
from .suitefiles import suitehistory
from .testfiles import testowners, testtracked
from .testhist import (
    Owners,
    alledits,
    arr,
    fromstart,
    ix,
    jsonl,
    objs,
    optimize,
    startlines,
    strs,
    suitetimed,
    testruns,
)
from .testmap import exportactions, mapboard, testacts
from .testscan import cases, hollow, neverwhy, proxy
from .timesplan import cpuplan

# lib/testfiles.sh TESTKEEP: the newest runs, failures with their tail and edits a file keeps; lib/testrules.sh
# TESTRULES_SHOWN: the lines of the rules' log the part holds.
KEEP, SHOWN, WEEK_DAYS, WEEKLY_TOP = 5, 50, 7, 5
PACKED = ("test.slowIssues", "test.slower.share", "test.slower.runs", "test.slower.minRuns", "test.files")


def objsof(path, whole=True):
    """The objects of the file's values (jq -c 'objects' <file>); with whole, None when a value does not read, else
    those before it."""
    try:
        return [v for v in values(readtext(path) or "", whole=whole) if isinstance(v, dict)]
    except Bad:
        return None


def first(path, none=None):
    """`jq -ce 'objects' <file> || <none>`, as the part reads it: its first object."""
    vs = objsof(path)
    return vs[0] if vs else none


def globbed(d, end):
    """`cat <d>/*<end>`: the text of each such file of the folder d, joined in the glob's order."""
    try:
        ns = sorted(n for n in os.listdir(d) if n.endswith(end) and not n.startswith("."))
    except OSError:
        return ""
    return "".join(readtext(os.path.join(d, n)) or "" for n in ns)


def stream(text):
    """`jq -c objects` of a text: its objects up to the first value that does not read."""
    return [v for v in values(text, whole=False) if isinstance(v, dict)]


def argjson(f, k):
    """packget <k> given to jq with --argjson: ValueError when it is no JSON."""
    return loads(f.text(k))


def rules(f):
    """testrulesettings(), lib/testrules.sh: the test rules' switch, guards and rules; None when they do not read."""
    try:
        for k in ("on", "perDay", "maxOpen", "quietDays", "burst", "list"):
            f.get(f"test.rules.{k}")
        return {"on": f.text("test.rules.on") == "true", "perDay": argjson(f, "test.rules.perDay"), "maxOpen": argjson(f, "test.rules.maxOpen"),
                "quietDays": argjson(f, "test.rules.quietDays"), "burst": f.text("test.rules.burst") != "false",
                "list": argjson(f, "test.rules.list")}
    except (PackError, ValueError):
        return None


def testsurvey(f):
    """testsurvey(): the times the latest test-speed survey saved, each a run of its file with no card."""
    t = (git(f, "log", "-1", "--format=%ct", "--", ".conveyor/test-times.json", timeout=120) or "").strip()
    s = git(f, "show", "HEAD:.conveyor/test-times.json", timeout=120)
    try:
        v = loads(s) if t and s is not None else None
        at = todate(int(t)) if v is not None else None
    except ValueError:
        return []
    fs = v.get("files") if isinstance(v, dict) else None
    out = []
    for k, x in (fs.items() if isinstance(fs, dict) else []):
        if isinstance(x, dict):
            c, sec = (x.get(n) if isnum(x.get(n)) else None for n in ("cpu", "sec"))
            if c is not None or sec is not None:
                out.append({"file": k, "cpu": c, "sec": sec, "card": None, "time": at, "whole": False, "survey": True})
    return out


def changed(f, cr, ls):
    """ch: the files each landed commit of a card with a failed test step changed, by its sha (one git call; a commit
    main's checkout does not have is left out)."""
    fail = [x.get("card") for x in ls if x.get("result") == "fail"]
    want = sorted({x["sha"] for x in cr if x.get("step") == "landed" and jin(x.get("card"), fail) and isinstance(x.get("sha"), str)
                   and test(x["sha"], "^[0-9a-f]{40}$")})
    if not want:
        return {}
    out = git(f, "diff-tree", "--stdin", "-r", "--root", "--name-only", "--no-renames", "-z", data=("\n".join(want) + "\n").encode(),
              timeout=120) or ""
    k, m = None, {}
    for x in out.split("\0"):
        if x in want:
            k, m[x] = x, []
        elif x != "" and k is not None:
            m[k].append(x)
    return m


def tacards(path):
    """tc: the Tests page cards of no issue ($TACARDS), each {file, time, card, id, issue: null}; None for a record with
    no value, on which the part's jq stops."""
    if not os.path.exists(path):
        return []
    t = readtext(path)
    vs = values(t or "", whole=False)
    if not vs:
        try:
            values(t or "")
        except Bad:
            return []
        return None
    v = vs[0]
    if not isinstance(v, dict):
        return []
    return [{"file": x["file"], "time": x.get("time"), "card": strs(x.get("card")), "id": strs(x.get("id")), "issue": None} for x in objs(arr(v.get("cards")))
            if isinstance(x.get("file"), str)]


def day(t):
    """(.time | fromdate? | strflocaltime("%Y-%m-%d")) // "" """
    e = fromdate_or(t)
    return "" if e is None else local(e, "%Y-%m-%d")


def gt0(v):
    return v is not None and jcmp(v, 0) > 0


def nums(xs):
    return [x for x in xs if isnum(x)]


def slowdown(c, rn, mn, sh, whole):
    usual = median(c[:-rn]) if len(c) >= mn and len(c) > rn else None
    return usual, not whole and usual is not None and all(x > usual * (1 + sh) for x in c[-rn:])


class Part:
    """testspart()'s program: its inputs read once, then each file's row (row()) and the part (make()). lines: the
    record lines it reads (testlines(), read once by keys(); the part sorts them by time)."""

    def __init__(self, f, lines, ctl, since, defs, refs, previous, judges):
        for x in PACKED:
            f.get(x)
        self.f, self.since = f, since
        self.st = st = alt(ctl.get("testsFrom") if isinstance(ctl, dict) else None, "")
        self.si = f.text("test.slowIssues")
        self.sh, self.rn, self.mn = (argjson(f, f"test.slower.{x}") for x in ("share", "runs", "minRuns"))
        ft = f.text("test.files")
        self.fs = loads(ft) if ft != "" else None
        self.tf = testtracked(f)
        self.stamps = {fl: testkeys.stats([os.path.join(f.main, fl)]) for fl in self.tf}
        fl = first(os.path.join(f.st, "flaky.json"), {})
        if isinstance(fl.get("entries"), list):
            fl = {**fl, "entries": [x for x in fl["entries"] if fromstart(st, x)]}
        self.fl, self.sf = fl, first(os.path.join(f.st, "slow.json"), {})
        self.acts = acts = os.path.join(f.st, "testactions")
        muts = os.path.join(acts, "mutations")
        self.mu = stream(globbed(muts, ".json"))
        self.place = {}
        for i, y in enumerate(y for y in (readtext(os.path.join(muts, "asked")) or "").split("\n") if y != ""):
            self.place[y] = i + 1
        self.su = suitehistory(f)
        self.sv = testsurvey(f)
        rl = readtext(os.path.join(f.st, "testrules.jsonl")) or ""
        rs = rl.split("\n")
        self.lg = jsonl("\n".join((rs[:-1] if rs[-1] == "" else rs)[-SHOWN:]))[::-1]
        lv = objsof(os.path.join(f.st, "testrules.json"), whole=False)
        self.last = lv[0] if lv else None
        tfl = [x for x in jsonl(readtext(os.path.join(acts, "filed.jsonl"))) if x.get("event") == "filed"]
        self.fd = [x for x in jsonl(rl) + tfl if x.get("event") == "filed"]
        self.ta = [x for x in tfl if isinstance(x.get("file"), str) and isnum(x.get("issue"))]
        self.tc = tacards(os.path.join(acts, "cards.json"))
        self.tj = [{"file": x.get("file"), "end": x.get("end"), "waits": x.get("waits")} for x in judges
                   if x.get("action") == "judge" and x.get("state") == "done" and isinstance(x.get("file"), str) and isinstance(x.get("waits"), list)]
        self.code = sha(testkeys.stats(testkeys.engine(f)).encode("utf-8", "surrogateescape"))
        self.scan(previous.get("_scans", {}), defs is None)
        self.o = Owners(*self.scans["owners"]) if defs is None else Owners(defs, refs)
        if callable(lines):
            self.cr, self.lf = lines(st)
        else:
            self.cr = sort_by(lines, lambda x: x.get("time"))
            self.lf = startlines([x for x in self.cr if x.get("step") == "test"], st)
        self.ls = [x for x in self.cr if x.get("step") == "test"]
        self.ch = changed(f, self.cr, self.lf)

    def scan(self, old, owners):
        f = self.f
        settings = [self.code, *[f.text(k) for k in ("test.command", "test.full", "test.pollHelpers")]]
        if old.get("settings") != settings:
            old = {}
        stamps, blobs = old.get("stamps", {}), old.get("blobs", {})
        current, dirty = {}, []
        for path, stamp in self.stamps.items():
            if stamp and stamp == stamps.get(path):
                current[path] = blobs[path]
                continue
            try:
                with open(os.path.join(f.main, path), "rb") as stream:
                    current[path] = sha(stream.read())
            except OSError:
                current[path] = None
            if not current[path] or current[path] != blobs.get(path):
                dirty.append(path)
        keep = set(current).difference(dirty)

        def update(name, reader):
            result = {p: v for p, v in old.get(name, {}).items() if p in keep}
            if dirty:
                result.update(reader(f, dirty) or {})
            return result

        names = {p: v for p, v in old.get("cases", {}).items() if p in keep}
        self.cs = cases(f, dirty, names)
        self.hv, self.px = update("hollow", hollow), update("proxy", proxy)
        self.blobs = current
        self.scans = {"settings": settings, "stamps": self.stamps, "blobs": current, "cases": names, "hollow": self.hv, "proxy": self.px}
        if owners:
            # Owner lookups also depend on the path being a regular file (testfiles.read).
            same = {p for p in keep if self.stamps[p] == stamps.get(p)} if "owners" in old else set()
            defs, refs = testowners(f, [p for p in self.tf if p not in same])
            prior, links = old.get("owners", ({}, {}))
            for name, paths in prior.items():
                retained = same.intersection(paths)
                if retained:
                    defs[name] = sorted(retained.union(defs.get(name, ())))
            refs.update({p: v for p, v in links.items() if p in same})
            self.scans["owners"] = [defs, refs]

    def make(self, previous):
        o, st, cr, lf = self.o, self.st, self.cr, self.lf
        failed, catch, flaky = {}, {}, {}
        for l in lf[::-1]:
            fr = o.failedrun(l)
            for fl in o.failedfiles(fr) if fr is not None else []:
                failed.setdefault(fl, []).append(o.failure(fr, fl))
        land = {x["card"]: x.get("sha") for x in cr if x.get("step") == "landed" and isinstance(x.get("card"), str)}
        for l in lf:
            s = land.get(l["card"]) if l.get("result") == "fail" and isinstance(l.get("card"), str) else None
            d = self.ch.get(s) if isinstance(s, str) else None
            for fl in o.failedfiles(l) if d is not None else []:
                if o.notown(l, fl):  # no card change's failure: it counts neither way
                    continue
                n = "changed" if jin(fl, d) else "caught"
                catch.setdefault(fl, {})[n] = catch.get(fl, {}).get(n, 0) + 1
        for x in objs(arr(self.fl.get("entries"))):
            for fl in o.caseowners(x["case"]) if isinstance(x.get("case"), str) else []:
                flaky[fl] = flaky.get(fl, 0) + 1
        tr = [x for x in testruns(lf, self.su) if fromstart(st, x)]
        named = [*self.tf, *(x["file"] for x in self.ta), *(x["file"] for x in self.tc)]
        rows = {x: True for x in [*named, *(x["file"] for x in tr)]}
        ever = {} if st == "" else {n: True for n in [*(x["file"] for x in testruns(self.ls, self.su)), *(g(x, "file") for x in self.sv)]
                                    if isinstance(n, str)}
        allr = tr + [x for x in self.sv if rows.get(x["file"]) is True and fromstart(st, x)] + [{"file": n, "none": True} for n in named]
        files = self.rows(allr, failed, catch, flaky, ever, previous)
        files = sort_by(files, lambda x: [-alt(x["cpu"], -1), x["file"]])
        wk = [x for x in lf if x.get("reused") is not True and jcmp(day(x.get("time")), self.since) >= 0]
        self.wk = wk
        n, edits = {}, []
        for e in alledits(cr):
            if n.get(e["file"], 0) < KEEP:
                edits.append(e)
                n[e["file"]] = n.get(e["file"], 0) + 1
        ru = rules(self.f)
        kept = [x for x in files if not x["removed"]]
        return {"settings": {"slowIssues": self.si == "true", "historyStart": None if st == "" else st,
                             "slower": {"share": self.sh, "runs": self.rn, "minRuns": self.mn}, "files": self.fs},
                "rules": None if ru is None else {**ru, "last": self.last, "log": self.lg},
                "files": files, "slower": [x["file"] for x in files if x["slower"]], "edits": edits,
                "totals": {"files": len([x for x in kept if x["timedRuns"] > 0]), "slower": len([x for x in kept if x["slower"]]),
                           "steps": {"count": len(wk), "waitSec": r3(alt(add(nums(x.get("wait") for x in wk)), 0)),
                                     "runSec": r3(alt(add(nums(x.get("run") for x in wk)), 0))}}}

    def rows(self, allr, failed, catch, flaky, ever, previous):
        old = {x["file"]: x for x in previous.get("files", [])}
        keys = previous.get("_rowKeys", {})
        self.keys = {}
        issues, cards = {}, {}
        for x in self.cr:
            # Optimize only needs the test step's position and identity, never another file's timings.
            if x["step"] == "test":
                x = {k: x[k] for k in ("step", "issue", "card")}
            issues.setdefault(x["issue"], []).append(x)
            cards.setdefault(x["card"], []).append(x)
        groups = {}
        for x in allr:
            groups.setdefault(x["file"], []).append(x)
        files = []
        for fl, grp in groups.items():
            ta = [g[0] for g in group_by([x for x in self.ta if x["file"] == fl], lambda x: x.get("issue"))]
            filings = sort_by(ta + [x for x in self.tc if x["file"] == fl], lambda x: x.get("time"))[::-1]
            history = [(x, issues.get(x["issue"], []) if x["issue"] is not None else
                        cards.get(x["card"], []) if x["card"] is not None else []) for x in filings]
            muts = [x for x in self.mu if jcmp(x.get("file"), fl) == 0]
            js = max_by([x for x in self.tj if x["file"] == fl], lambda x: alt(x.get("end"), ""))
            facts = {"tracked": fl in self.stamps, "flaky": flaky.get(fl, 0),
                     "flakyAgain": self.o.again(fl, self.fl, self.f.clock(), self.f.flakydays),
                     "issue": jmax([x["issue"] for x in [*objs(arr(g(self.sf, "filed"))), *self.fd]
                                    if jcmp(x.get("file"), fl) == 0 and isnum(x.get("issue"))]),
                     "mutationPlace": self.place.get(fl), "waits": None if js is None or js.get("waits") == [] else js.get("waits"),
                     "cases": self.cs.get(fl), "hollow": alt(self.hv.get(fl), None), "proxy": alt(self.px.get(fl), None)}
            inputs = [grp, failed.get(fl, []), catch.get(fl, {}), ever.get(fl), alt(ix(self.fs, fl), {}), facts, muts, history]
            key = sha(json.dumps([self.code, self.blobs.get(fl), self.sh, self.rn, self.mn, inputs]).encode())
            self.keys[fl] = key
            files.append(old[fl] if keys.get(fl) == key else self.row(*inputs))
        return files

    def row(self, grp, fs, catch, ever, own, facts, muts, history):
        fl = grp[0]["file"]
        r = sort_by([x for x in grp if x.get("none") is not True], lambda x: x.get("time"))
        c = nums(x.get("cpu") for x in r)
        m, now, rn = median(c), c[-1] if c else None, int(self.rn)
        wo = g(own, "wholeOnly") is True
        usual, slower = slowdown(c, rn, self.mn, self.sh, wo)
        last = None
        if r:
            x = r[-1]
            last = {"sec": x.get("sec"), "cpu": x.get("cpu"),
                    "clockPerCpu": r3(x["sec"] / x["cpu"]) if x.get("sec") is not None and gt0(x.get("cpu")) else None,
                    "time": x.get("time"), "whole": x.get("whole"), **({"survey": True} if x.get("survey") is True else {}),
                    **({"hand": True} if x.get("hand") is True else {})}
        mut = max_by(muts, lambda x: x.get("at"))
        cs = facts["cases"]
        out = {"file": fl, "cpu": now, "median": r3(m), "change": r3((now - m) / m) if gt0(m) else None,
               "runs": [{k: v for k, v in x.items() if k != "file"} for x in r[-KEEP:][::-1]], "lastRun": last, "timedRuns": len(c),
               "runsOnRecord": len(r), "everRun": r != [] or ever is True, "wholeOnly": wo, "failedSteps": len(fs),
               "failures": [x if i < KEEP else {**x, "tail": None} for i, x in enumerate(fs)],
               "caught": catch.get("caught", 0), "changedToPass": catch.get("changed", 0),
               "flaky": facts["flaky"], "flakyAgain": facts["flakyAgain"], "issue": facts["issue"],
               "slowOnPurpose": alt(g(own, "slowOnPurpose"), None), "usual": r3(usual),
               "slower": slower,
               "hollow": facts["hollow"], "proxy": facts["proxy"],
               "mutation": None if mut is None else {**{k: mut.get(k) for k in ("file", "at", "sha", "seed", "state", "reason")},
                                                     "of": jlen(mut.get("mutants")),
                                                     **{k: mut.get(k) for k in ("tried", "killed", "survived", "noresult", "notMutated", "end")},
                                                     **({"runs": mut["runs"]} if mut.get("runs") is not None else {})},
               "mutationPlace": facts["mutationPlace"], "cases": alt(cs, []) if test(fl, r"\.(sh|bash)$") else cs,
               "waits": facts["waits"]}
        out["optimize"] = [optimize(x, r, lines, muts) for x, lines in history]
        out["removed"] = not facts["tracked"] and any(x["state"] == "landed" and x["fix"] in ("deleted", "merged") for x in out["optimize"])
        # tracked: main's checkout has the file (testtracked()); a file deleted with no Optimize card keeps its row for
        # its runs, with removed false, and `tests spine add` refuses it (the Board's Card Spine picker leaves it out).
        out["tracked"] = facts["tracked"]
        return out


def testspart(f, lines, ctl, since, defs, refs, judges, previous=None):
    """testspart(): the tests part, None when the pack cannot be read or its jq stops on a value; lines the test lines
    (testkeys.lines())."""
    try:
        p = Part(f, lines, ctl, since, defs, refs, previous or {}, judges)
        out = None if p.tc is None else p.make(previous or {})
        if out is not None and f.get("test.command") == "":
            out["noTestsYet"] = True
        rt = None if out is None else releasetier(f, p.tf, p.su)
        rp = f.text("test.report")
        rp = loads(rp) if rp != "" else None
    except (PackError, ValueError, TypeError, JqError):
        return None
    if out is None:
        return None
    nv = neverwhy(f, [x["file"] for x in out["files"] if not x["everRun"] and not x["removed"]], p.acts)
    for x in out["files"]:
        x["neverRun"] = nv.get(x["file"])
    out["settings"].update(report=rp, cpuTime=cpuplan(f))
    hs = alt(out["settings"]["historyStart"], "")
    # The last whole-suite run: a line with a number in wall only; a run of chosen files or a stopped run (wall null) never.
    w = suitetimed([x for x in p.su if fromstart(hs, x)])
    out["suite"] = None if w is None else {"time": w["time"], "cpu": w["cpu"]}
    sj = f.get("test.cardSpine")
    out["spine"] = spine(sj, p.su, ctl)
    out["_weeklyCardCost"] = weeklycardcost(p.wk, p.tf, sj)
    if rt is not None:
        out["releaseTier"] = rt
    if previous is not None:
        out["_rowKeys"] = p.keys
        out["_scans"] = p.scans
    return out


def weeklycardcost(wk, tracked, sj):
    """The top WEEKLY_TOP tracked test files by summed recorded card-test CPU seconds across the 7-day card-step window
    wk (already filtered by historyStart and reused != True). Surveys, hand runs and whole-suite runs never enter wk;
    skipped steps (result == "skipped") and failed test.checkCommand lines (checks is True), where no test ran, and
    carried entries (even if present in times) are skipped. Qualifying card runs in wk with no non-carried finite
    non-negative numeric CPU entry count toward unmeasuredRuns."""
    allow = set(tracked)
    sp = {x for x in (sj if isinstance(sj, list) else []) if isinstance(x, str)}
    totals, runs, unmeasured = {}, {}, 0
    for l in wk:
        if l.get("result") == "skipped" or l.get("checks") is True:
            continue
        carried = {x for x in arr(l.get("carried")) if isinstance(x, str)}
        t = l.get("times")
        measured = False
        if isinstance(t, dict):
            for fl, v in t.items():
                if not isinstance(fl, str) or fl in carried or not isnum(v) or not math.isfinite(v) or v < 0:
                    continue
                measured = True
                if fl in allow:
                    totals[fl] = totals.get(fl, 0.0) + v
                    runs[fl] = runs.get(fl, 0) + 1
        if not measured:
            unmeasured += 1
    top = [{"file": fl, "cpu": r3(total), "runs": runs[fl], "spine": fl in sp}
           for fl, total in sorted(totals.items(), key=lambda kv: (-kv[1], kv[0]))[:WEEKLY_TOP]]
    return {"days": WEEK_DAYS, "top": top, "unmeasuredRuns": unmeasured}


def spine(sj, su, ctl):
    """The Card Spine as `conveyor.sh tests spine` (spineshow(), lib/spine.sh) reads it: files, each file of the pack's
    test.cardSpine sj (once, in its order) with sec, the median of its `sec` in the suite runs su (null with none);
    total, the sum of the medians as recorded, not rounded; runs, false when the control record's rules.testskip is on
    (no card runs it)."""
    fs = []
    for x in sj if isinstance(sj, list) else []:
        if isinstance(x, str) and x not in fs:
            fs.append(x)
    # The total sums the medians as recorded and is not rounded, as spineshow() tests it against 120 s: a rounding
    # before or after the sum can move it to the other side of that limit.
    ms = [median(nums(opt(opt(r.get("files"), x), "sec") for r in su)) for x in fs]
    rows = [{"file": x, "sec": r3(m)} for x, m in zip(fs, ms)]
    return {"files": rows, "total": alt(add(nums(ms)), 0),
            "runs": opt(opt(ctl, "rules"), "testskip") is not True}


def releasetier(f, tf, su):
    """tests.releaseTier, with test.cardSpine a list of one file or more: files, the count of main's tracked test
    files (tf, testtracked()) the Spine does not name; lastWhole, the time of the last whole-suite run of su (the lines
    of suiteruns.jsonl; suitetimed(): the newest with a number in wall, whatever the test history's start, as doctor
    reads it, releasedoctor() in lib/spine.sh), None with none; and staleDays, the days after which the Board calls
    that run old (the fact releasestale). None with no Spine: the part then has no releaseTier. The age is judged by
    the Board, not here: the part is kept between builds (testkeys.py), and the clock is not in its key."""
    sp = f.get("test.cardSpine")
    if not isinstance(sp, list) or not sp:
        return None
    w, d, s = suitetimed(su), f.o.get("releasestale"), set(sp)
    return {"files": len([x for x in tf if x not in s]), "lastWhole": None if w is None else w["time"],
            "staleDays": int(d) if isinstance(d, str) and d.isdigit() else None}


def parts(f, ks, ctl, since, defs, refs, records):
    """(tests, testMap, the test actions' records) of the state folder now: tests and testMap kept in
    <state>/snapparts under their keys ks (testkeys.keys(), read before this reads any input), else computed and
    kept. The build's pause point tests (procs.snaphook()) is just after the tests part read its inputs, before it is
    kept. tests.reset (testsreset.py) and tests.trim (teststrim.py) are read on each build, after the kept part: they
    are in no key."""
    previous = {}

    def made():
        if "files" in previous:
            previous["files"] = [loads(x["printed"]) if "printed" in x else x for x in previous["files"]]
        lines = ks.lines if callable(ks.lines) else [loads(line) for line in ks.lines]
        t = testspart(f, lines, ctl, since, defs, refs, records.prefix, previous)
        if t is not None and callable(lines):
            # Failure tails still need extraction. The remaining rows can go straight to the wire.
            t["files"] = [x if x["failures"] else {"file": x["file"], "printed": enc(x)} for x in t["files"]]
        procs.snaphook(f, "tests")
        return t
    t = keyed(f, "tests", ks.tests, made, previous=previous)
    if t is not None:
        count = readtext(os.path.join(f.st, "unkept"))
        if count is not None:
            t["unkept"] = int(count)
        del t["_rowKeys"]
        del t["_scans"]
        if callable(ks.lines):
            t["files"] = [PrintedRow(x["printed"], {"file": x["file"], "failures": []}) if "printed" in x else x
                          for x in t["files"]]
    r = None if t is None else testsreset.reset(f)
    if r is not None:
        t["reset"] = r
    r = None if t is None else teststrim.trim(f, records.valid, testtracked(f))
    if r is not None:
        t["trim"] = r
    actions = testacts(f.st, records.actions)
    if f.o.get("panel") != "tests":
        exportactions(f.st, actions)
    return t, keyed(f, "testMap", ks.map, lambda: mapboard(f, ks.tool)), actions


def testactions(f, r, acts):
    """testActions of the record r: the Tests seat, the time limit of an action (TESTACTION_TIMEOUT: the pack's
    tunables.testActionTimeout, else the schema's default; null when the pack cannot be read), the actions' records,
    the models the Board offers for a CLI that lists none, and the limits of a debug run. JqError where the shell's jq
    stops."""
    ms = r.get("modelSettings")
    return {"seat": alt(g(alt(r.get("control"), {}), "tests"), None), "limit": f.tun("testActionTimeout"), "actions": acts,
            "models": alt(g(ms, "builder", "models") if isinstance(ms, dict) else None, None),
            "debug": {"max": f.tadebugmax, "limit": f.tadebuglimit, "places": f.tamax}}
