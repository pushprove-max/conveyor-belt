# SPDX-License-Identifier: Apache-2.0
"""The snapshot's tests.settings.survey (surveystate(), lib/survey.sh), tests.suitePlan (spsnap() and spafter(),
lib/suiteplan.sh), tests.suiteNow (spnow(), lib/suiteplan.sh, with testtmpfs(), lib/testtmpfs.sh) and
tests.patternScan (pssnap(), lib/patternscan.sh), each as the shell makes it from the same files; the comments there
say what each field holds. Each is None where the shell's gives null."""
import calendar
import math
import os
import re
import sys
import time

from . import procs, records
from .acts import Bad, values
from .facts import PackError, readtext
from .jqv import (
    JqError,
    add,
    alt,
    isnum,
    jcmp,
    jin,
    jmax,
    max_by,
    sort_by,
    test,
    tonumber,
    tostring,
    unique,
)
from .metrics import r3
from .parts import branch, git
from .testhist import fromstart, jsonl
from .testmap import kill0
from .tests import globbed

SHA = r"^[0-9a-f]{7,64}$"


def packtext(f, field):
    """packget <field> as its variable holds it: a string as it is, false or none as "", any other value as JSON;
    PackError when the pack does not read."""
    v = f.get(field)
    return "" if v is None or v is False else tostring(v)


def histstart(c):
    """histstart(): the control record's testsFrom, "" with none or when the record does not read."""
    return tostring(alt(c.get("testsFrom"), "")) if isinstance(c, dict) else ""


def suiteruns(f, c):
    """$SUITERUNS' objects on or after the test history's start."""
    hs = histstart(c)
    return [x for x in jsonl(readtext(os.path.join(f.st, "suiteruns.jsonl"))) if fromstart(hs, x)]


# lib/survey.sh

def surveyon(v):
    """surveyon(): off, weekly or monthly; None for a value survey() does not take."""
    return {"": "off", "false": "off", "true": "monthly", "monthly": "monthly", "weekly": "weekly"}.get(v)


def surveyday(on, t):
    """SURVEYJQ's surveyday($on) of the broken-down day t: the period a survey filed that day keeps, None for none."""
    if on == "weekly":
        return time.strftime("%G-W%V", t) if time.strftime("%u", t) == "1" else None
    return time.strftime("%Y-%m", t) if time.strftime("%d", t) == "01" else None


def surveystate(f):
    """The survey for the Board's Test settings: {on, hour, last, next}; None where the shell prints nothing."""
    try:
        on, hour = surveyon(packtext(f, "test.survey")), packtext(f, "test.surveyHour")
    except PackError:
        return None
    if on is None or not re.fullmatch("1?[0-9]|2[0-3]", hour):
        return None
    hour = int(hour)
    try:
        ss = [v for v in values(readtext(os.path.join(f.st, "survey.json")) or "", whole=False) if isinstance(v, dict)]
    except Bad:
        ss = []
    s = ss[0] if ss else None
    last = None
    if s is not None:
        p = alt(s.get("period"), s.get("month"))
        last = {"period": p if isinstance(p, str) else None, "issue": s["issue"] if isnum(s.get("issue")) else None,
                "at": s["at"] if isinstance(s.get("at"), str) else None}
    t = time.localtime(math.floor(f.clock()))
    h = int(time.strftime("%H", t))
    nx = None
    if on != "off":
        noon = calendar.timegm(time.strptime(time.strftime("%Y-%m-%dT12:00:00Z", t), "%Y-%m-%dT%H:%M:%SZ"))
        lp = None if last is None else last["period"]
        for i in range(40):
            d = time.gmtime(noon + i * 86400)
            p = surveyday(on, d)
            if p is not None and p != lp and (i > 0 or h <= hour):
                nx = time.strftime("%Y-%m-%d", d)
                break
        else:
            return None
    return {"on": on, "hour": hour, "last": last, "next": nx}


# lib/suiteplan.sh

def suitetimed(xs):
    """SPTIMED's suitetimed: the newest run that has a wall, {time, wall, yieldSec, cpu, files}; None with none."""
    w = max_by([x for x in xs if isinstance(x, dict) and isnum(x.get("wall"))], lambda x: alt(x.get("time"), ""))
    if w is None:
        return None
    y, fs = w.get("yieldSec"), w.get("files")
    cs = [v["cpu"] for v in (fs.values() if isinstance(fs, dict) else []) if isinstance(v, dict) and isnum(v.get("cpu"))]
    return {"time": w.get("time"), "wall": w["wall"],
            "yieldSec": y if isnum(y) and y >= 0 and math.floor(y) == y else None,
            "cpu": r3(add(cs)) if cs else None, "files": len(fs) if isinstance(fs, dict) else None}


def short(r):
    """{time, wall, cpu} of a suitetimed() run."""
    return None if r is None else {"time": r["time"], "wall": r["wall"], "cpu": r["cpu"]}


def newestplan(f):
    """spsnap()'s first jq: the newest suite plan that ended done, None with none or when a record does not read."""
    acts = os.path.join(f.st, "testactions")
    try:
        vs = values(globbed(acts, ".json"))
    except Bad:
        return None
    ps = [x for x in vs if isinstance(x, dict) and x.get("action") == "suite-plan" and x.get("state") == "done"]
    if not ps:
        return None
    p = sort_by(ps, lambda x: [x.get("start"), x.get("asked")])[-1]
    fd = p.get("filed")
    return {"id": p.get("id"), "start": p.get("start"), "end": p.get("end"), "commit": p.get("commit"), "target": p.get("target"),
            "toggles": alt(p.get("toggles"), []), "cards": alt(p.get("cards"), []), "skipped": alt(p.get("skipped"), []),
            "accelerators": alt(p.get("accelerators"), {}),
            "filed": {k: v for k, v in fd.items() if isinstance(v, str)} if isinstance(fd, dict) else {}}


def planlines(f, k):
    """The landed and picked lines spsnap() reads: the copy's records, the ended list, then the landed list."""
    ys = [y for y in [*k.cards, *(k.ended or "").split("\n")] if '"landed"' in y or '"picked"' in y]
    out = [{x: o.get(x) for x in ("step", "card", "entry", "issue", "time", "sha")}
           for o in records.loads(ys) if o.get("step") in ("landed", "picked")]
    for y in (readtext(os.path.join(f.st, "landed.tsv")) or "").split("\n"):
        p = y.split("\t")
        if len(p) >= 4:
            out.append({"step": "landed", "card": p[0], "entry": None, "issue": tonumber(p[1]), "time": p[3], "sha": p[2]})
    return out


def landedof(p, ls):
    """Each filed card's landed lines ($by of spsnap())."""
    ld = [x for x in ls if x["step"] == "landed"]
    by = []
    for v in p["filed"].values():
        n = tonumber(v.removeprefix("#"))
        cs = [v] + [x["card"] for x in ls if x["step"] == "picked" and jcmp(x["entry"], v) == 0]
        by.append([x for x in ld if (n is not None and jcmp(x["issue"], n) == 0 if v.startswith("#")
                                     else jin(x["card"], cs) or jcmp(x["entry"], v) == 0)])
    return by


def after(f, shas, runs):
    """spafter(): the newest run whose commit holds each of the shas, None with none."""
    for r in runs:
        if all(git(f, "-C", f.main, "merge-base", "--is-ancestor", s, r["sha"]) is not None for s in shas):
            return r["run"]
    return None


def spsnap(f, k, c):
    """tests.suitePlan: the newest suite plan that ended done, with before, landed and after; None with none."""
    p = newestplan(f)
    if p is None:
        return None
    su = suiteruns(f, c)
    ls = planlines(f, k) if p["filed"] != {} else []
    try:
        s = alt(p["start"], "")
        p["before"] = short(suitetimed([x for x in su if isinstance(x.get("time"), str) and jcmp(x["time"], s) <= 0]))
        by = landedof(p, ls)
        ms = [jmax([x["time"] for x in b if isinstance(x["time"], str)]) for b in by]
        p["landed"] = jmax(ms) if ms and all(m is not None for m in ms) else None
        p["after"] = None
        if p["landed"] is not None:
            shas = unique([x["sha"] for b in by for x in b])
            runs = sort_by([x for x in su if isnum(x.get("wall")) and isinstance(x.get("sha"), str) and test(x["sha"], SHA)
                            and isinstance(x.get("time"), str) and jcmp(x["time"], p["landed"]) > 0], lambda x: x.get("time"))[::-1]
            if all(isinstance(s, str) and test(s, SHA) for s in shas):
                p["after"] = after(f, shas, [{"sha": x["sha"], "run": short(suitetimed([x]))} for x in runs])
    except (JqError, TypeError):
        return None
    return p


def hosttext(f):
    """The host file's text, None when there is none; Bad when it is there and cannot be read."""
    if not os.path.exists(f.host):
        return None
    t = readtext(f.host)
    if t is None:
        raise Bad(f.host)
    return t


def testtmpfs(f, n):
    """testtmpfs(): the folder a test run's TMPDIR is in, None where the shell fails (the host file's value not taken)."""
    try:
        t = hosttext(f)
        vs = [None] if t is None else values(t)
    except Bad:
        return None
    if len(vs) != 1 or (vs[0] is not None and not isinstance(vs[0], dict)):
        return None
    v = vs[0] or {}
    tf = v.get("testTmpfs")
    tf = ("auto" if tf is None else "false" if tf is False else tf if isinstance(tf, str) and (tf == "auto" or tf.startswith("/"))
          else "?")
    mb = tostring(alt(v.get("testTmpMB"), 2048))
    if not re.fullmatch("[1-9][0-9]{0,6}", mb):
        return None
    if tf == "false":
        return "/tmp"
    if tf == "auto":
        shm = os.environ.get("CONVEYOR_TEST_SHM") or "/dev/shm"
        fk = procs.dfk(shm)
        ok = (sys.platform.startswith("linux") and os.path.isdir(shm) and os.access(shm, os.W_OK) and fk is not None
              and fk >= 2 * n * int(mb) * 1024)
        return shm if ok else "/tmp"
    if tf.startswith("/"):
        home = f.home or "/nonexistent"
        if (tf.removesuffix("/") + "/").startswith(home + "/") or not (os.path.isdir(tf) and os.access(tf, os.W_OK)):
            return None
        return tf
    return None


def spnow(f, c, pool):
    """tests.suiteNow: {run, cores, accelerators} of this machine now; None where the shell's jq does not start."""
    n = procs.ncpu()
    cores = n - len(procs.reserved(procs.hostjson(f), n))
    # The host file's testTmpfs: "auto" with no file or no value, None when the file does not read or holds no object;
    # with two objects the shell's jq is given two values for one and does not start.
    try:
        t = hosttext(f)
        os_ = [{}] if t is None else [x for x in values(t) if isinstance(x, dict)]
    except Bad:
        os_ = []
    if len(os_) > 1:
        return None
    tv = None if not os_ else "auto" if os_[0].get("testTmpfs") is None else os_[0]["testTmpfs"]
    on = None
    if tv is not None:
        d = testtmpfs(f, pool.n if pool is not None else 1)
        on = d not in (None, "", "/tmp")
    try:
        pc, cm, pk = packtext(f, "test.poolCommand"), packtext(f, "test.cache"), True
    except PackError:
        pc, cm, pk = "", "", False
    return {"run": suitetimed(suiteruns(f, c)), "cores": cores, "accelerators": {
        "testTmpfs": {"value": tv, "on": on},
        "test.poolCommand": {"value": pc or None, "on": re.search(r"\S", pc) is not None} if pk else {"value": None, "on": None},
        "test.cache": {"value": cm or "off", "on": cm == "manifest"} if pk else {"value": None, "on": None}}}


PSKEYS = ("id", "start", "end", "commit", "cli", "model", "effort", "mode", "since", "area", "diffSpec", "diffs", "source")
PSHEALKEYS = ("promoteHarm", "dropStale", "escalationRadar", "clusters")
PSNONE = {"watermarkSha": None, "lastScanId": None, "lastScanAt": None, "patterns": []}


def psrecords(acts):
    """The pattern scans' records of the test actions' folder acts, each file's objects in the order of the files'
    names (each .json file but the store, patterns.json), as pssnap() reads them with jq -s: none when a file does not
    read."""
    try:
        names = sorted(n for n in os.listdir(acts) if n.endswith(".json") and not n.startswith(".") and n != "patterns.json")
    except OSError:
        return []
    a = []
    for n in names:
        if not os.path.exists(os.path.join(acts, n)):
            continue  # a link to nothing, which the shell's [ -e ] leaves out
        t = readtext(os.path.join(acts, n))
        if t is None:
            return []
        try:
            a += [v for v in values(t) if isinstance(v, dict)]
        except Bad:
            return []
    return [x for x in a if x.get("action") == "pattern-scan"]


def psheals(acts, i):
    """latest's selfHeals (pssnap()): {promoteHarm, dropStale, escalationRadar, clusters} of the selfHeals of the scan
    i's dossier (<acts>/<i>.facts), None when the dossier has none or does not read as one object."""
    if not isinstance(i, str) or not re.fullmatch(r"[0-9a-f]{12}", i):
        return None
    t = readtext(os.path.join(acts, f"{i}.facts"))
    try:
        vs = values(t) if t is not None else []
    except Bad:
        return None
    sh = vs[0].get("selfHeals") if len(vs) == 1 and isinstance(vs[0], dict) else None
    return {k: sh.get(k) for k in PSHEALKEYS} if isinstance(sh, dict) else None


def psnap(f):
    """tests.patternScan (pssnap(), lib/patternscan.sh): {running: of all the pattern scans' records, the one running
    now (not one whose runner is gone), else the queued one asked first, else None; latest: the one that ended done
    last (the greatest end), with its selfHeals (psheals()) and filed, each card filed ({"<n>": its issue or card}, the text
    values alone; {} with none), else None}, then from the patterns store: watermarkSha, commitsSinceWatermark (the
    commits on main after it, None with no watermark or one main does not hold), lastScanId, lastScanAt and patterns,
    and tracked (each landed pattern with a number in baselinePerWeek and afterPerWeek, with delta, the second less the
    first). With no store, those of the empty store; with a store that does not read (PSSTOREOK: one object whose
    patterns are objects with an id), each of them None."""
    acts = os.path.join(f.st, "testactions")
    ps = psrecords(acts)
    dead = [x["pid"] for x in ps if x.get("state") == "running" and isnum(x.get("pid")) and not kill0(x["pid"])]
    r = [x for x in ps if x.get("state") == "running" and not (isnum(x.get("pid")) and x["pid"] in dead)] \
        + sort_by([x for x in ps if x.get("state") == "queued"], lambda x: x.get("asked"))
    x = max_by([x for x in ps if x.get("state") == "done"], lambda x: x.get("end"))
    s = None if x is None else {
        **{k: x.get(k) for k in PSKEYS},
        **{k: alt(x.get(k), []) for k in ("patterns", "cards", "skipped", "promoteHarm", "dropStale", "clusterBatches")},
        "filed": {k: v for k, v in x["filed"].items() if isinstance(v, str)} if isinstance(x.get("filed"), dict) else {},
        "selfHeals": psheals(acts, x.get("id"))}

    def one(name):
        try:
            vs = values(readtext(os.path.join(acts, name)) or "")
        except Bad:
            return None
        return vs[0] if len(vs) == 1 and isinstance(vs[0], dict) else None

    if not os.path.exists(os.path.join(acts, "patterns.json")):
        w = PSNONE
    else:
        w = one("patterns.json")
        if w is None or not isinstance(w.get("patterns"), list) \
                or not all(isinstance(p, dict) and isinstance(p.get("id"), str) for p in w["patterns"]):
            w = {**PSNONE, "patterns": None}
    h, n = w.get("watermarkSha"), None
    if isinstance(h, str) and re.fullmatch(r"[0-9a-f]{40,64}", h):
        m = (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{branch(f)}^{{commit}}") or "").strip()
        if m and git(f, "merge-base", "--is-ancestor", h, m) is not None:
            c = (git(f, "rev-list", "--count", f"{h}..{m}") or "").strip()
            n = int(c) if c.isdigit() else None
    p = w.get("patterns")
    return {"running": r[0] if r else None, "latest": s, "watermarkSha": h, "commitsSinceWatermark": n,
            "lastScanId": w.get("lastScanId"), "lastScanAt": w.get("lastScanAt"),
            "patterns": p, "tracked": None if p is None else [
                {"id": q["id"], "landedSha": q.get("landedSha"), "baselinePerWeek": q["baselinePerWeek"],
                 "afterPerWeek": q["afterPerWeek"], "delta": q["afterPerWeek"] - q["baselinePerWeek"]}
                for q in p if q.get("status") == "landed" and all(
                    isinstance(q.get(k), (int, float)) and not isinstance(q.get(k), bool) for k in ("baselinePerWeek", "afterPerWeek"))]}


def parts(f, k, c, pool):
    """{survey, suitePlan, suiteNow, patternScan} of the state folder now (k: the records' copy, c: the control
    record)."""
    return {"survey": surveystate(f), "suitePlan": spsnap(f, k, c), "suiteNow": spnow(f, c, pool), "patternScan": psnap(f)}
