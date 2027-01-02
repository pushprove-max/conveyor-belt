# SPDX-License-Identifier: Apache-2.0
"""The Tests snapshot's survey settings, suite plan, suite speed and pattern scan."""
import calendar
import math
import os
import re
import sys
import time

from . import procs, records
from .acts import Bad, markdead, values
from .facts import PackError, readtext
from .jqv import (
    JqError,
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
from .parts import branch, git, keyed
from .testhist import fromstart, jsonl, r3, suitetimed
from .tests import stream

SHA = r"^[0-9a-f]{7,64}$"
TREND_MAX = 20
DIFF_PREVIEW = 10
SLOWER_MAX = 5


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
    """tests.settings.survey is None for invalid settings. Otherwise on is off, weekly or monthly and hour is
    test.surveyHour. last holds the period (month in older records), issue and at from survey.json, or None
    if no survey was filed. next is the local date (YYYY-MM-DD) of the next Monday or first of the month
    whose period differs from last, including today until the filing hour ends. It is None when off.
    hours gives the start of each local hour on that date (today when off) in milliseconds since the epoch,
    with None for an hour the build machine's clock skips."""
    try:
        on, hour = surveyon(packtext(f, "test.survey")), packtext(f, "test.surveyHour")
    except PackError:
        return None
    if on is None or not re.fullmatch("1?[0-9]|2[0-3]", hour):
        return None
    hour = int(hour)
    ss = stream(readtext(os.path.join(f.st, "survey.json")) or "")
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
    # Resolve each wall hour separately. A clock change can skip an hour on this date.
    day = d if nx else t
    hours = []
    for i in range(24):
        at = time.mktime((*day[:3], i, 0, 0, 0, 0, -1))
        hours.append(int(at * 1000) if time.localtime(at)[:4] == (*day[:3], i) else None)
    return {"on": on, "hour": hour, "last": last, "next": nx, "hours": hours}


# lib/suiteplan.sh

def short(r):
    """{time, wall, cpu} of a suitetimed() run."""
    return None if r is None else {"time": r["time"], "wall": r["wall"], "cpu": r["cpu"]}


def newestplan(records):
    """The newest suite plan that ended done, None with none or malformed JSON."""
    ps = [x for x in records if x.get("action") == "suite-plan" and x.get("state") == "done"]
    if not ps:
        return None
    p = sort_by(ps, lambda x: [x.get("start"), x.get("asked")])[-1]
    fd = p.get("filed")
    return {"id": p.get("id"), "start": p.get("start"), "end": p.get("end"), "commit": p.get("commit"), "target": p.get("target"),
            "toggles": alt(p.get("toggles"), []), "cards": alt(p.get("cards"), []), "skipped": alt(p.get("skipped"), []),
            "accelerators": alt(p.get("accelerators"), {}),
            "filed": {k: v for k, v in fd.items() if isinstance(v, str)} if isinstance(fd, dict) else {}}


def planlines(f, k, filed):
    """The landed and picked lines spsnap() reads: the copy's records, the ended list, then the landed list."""
    fields = ("step", "card", "entry", "issue", "time", "sha")
    if hasattr(k, "db"):
        def selected():
            out = []
            for src in ("cards", "ended"):
                for v in set(filed.values()):
                    if v.startswith("#"):
                        where, value = "issue=?", tonumber(v[1:])
                    else:
                        where, value = """card=?1 OR json_extract(line,'$.entry')=?1 OR card IN (
                            SELECT card FROM cards WHERE step='picked' AND json_extract(line,'$.entry')=?1
                            UNION SELECT card FROM ended WHERE step='picked' AND json_extract(line,'$.entry')=?1)""", v
                    query = f"""SELECT step,card,json_extract(line,'$.entry'),issue,json_extract(line,'$.time'),json_extract(line,'$.sha')
                                FROM {src} WHERE step IN ('picked','landed') AND ({where})"""
                    out.extend(dict(zip(fields, row)) for row in k.db.execute(query, (value,)))
            return out
        out = keyed(f, "suiteCards", repr((k.revs["tests"], sorted(filed.values()))), selected)
    else:
        ys = [y for y in [*k.cards, *(k.ended or "").split("\n")] if '"landed"' in y or '"picked"' in y]
        out = [{x: o.get(x) for x in fields} for o in records.loads(ys) if o.get("step") in ("landed", "picked")]
    for y in (readtext(os.path.join(f.st, "landed.tsv")) or "").split("\n"):
        p = y.split("\t")
        if len(p) >= 4:
            out.append({"step": "landed", "card": p[0], "entry": None, "issue": tonumber(p[1]), "time": p[3], "sha": p[2]})
    return out


def landedof(p, ls):
    """Each filed card's landed lines, including retries of cards filed without an issue."""
    ld = [x for x in ls if x["step"] == "landed"]
    by = []
    for v in p["filed"].values():
        n = tonumber(v.removeprefix("#"))
        cs = [v] + [x["card"] for x in ls if x["step"] == "picked" and jcmp(x["entry"], v) == 0]
        by.append([x for x in ld if (n is not None and jcmp(x["issue"], n) == 0 if v.startswith("#")
                                     else jin(x["card"], cs) or jcmp(x["entry"], v) == 0)])
    return by


def after(f, shas, runs):
    """The first (oldest) run whose commit holds each of the shas, None with none."""
    for r in runs:
        if all(git(f, "-C", f.main, "merge-base", "--is-ancestor", s, r["sha"]) is not None for s in shas):
            return r["run"]
    return None


def spsnap(f, k, c):
    """tests.suitePlan: the newest completed plan, or None. It includes the target, toggles, accelerator
    settings, cards, skipped items and filed issue or card references. Before is the newest whole-suite run
    at or before the start. Landed is the last landing time once all filed cards have landed. After is the
    first later whole-suite run whose commit contains all those landings. Both runs give time, wall and cpu.
    Only runs since the start of test history count. Missing runs or landing times are None."""
    p = newestplan(k.actions.plans)
    if p is None:
        return None
    su = suiteruns(f, c)
    ls = planlines(f, k, p["filed"]) if p["filed"] != {} else []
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
                            and isinstance(x.get("time"), str) and jcmp(x["time"], p["landed"]) > 0], lambda x: x.get("time"))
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


def _nonneg_int(v):
    """v when it is a non-negative whole JSON number, else None."""
    return int(v) if isnum(v) and v >= 0 and math.floor(v) == v else None


def _eligible_whole(su):
    """Whole-suite runs from suiteruns() (already JSON objects >= historyStart) matching suitewhole() with numeric
    wall and non-hand how, ordered oldest first."""
    return sort_by([x for x in su if isnum(x.get("wall")) and x.get("how") != "hand"],
                   lambda x: alt(x.get("time"), ""))


def _trend_entry(x):
    """Bounded summary of one whole-suite run: {time, sha, wall, cpu, files, yieldSec}, with no per-file map."""
    t = suitetimed([x])
    if t is None:
        return None
    sha = x.get("sha")
    return {"time": t["time"], "sha": sha if isinstance(sha, str) and sha else None, "wall": t["wall"],
            "cpu": t["cpu"], "files": t["files"], "yieldSec": t["yieldSec"]}


def _file_result(entry):
    """Normalized file result ('ok' or 'fail'), else None (unknown)."""
    if not isinstance(entry, dict):
        return None
    r = entry.get("result")
    return r if r in ("ok", "fail") else None


def _timing_pair(prev, cur):
    """Comparable (previous, latest, metric) for a file present in both runs with valid non-negative timings, else None.
    Prefers cpu when numeric in both runs; falls back to sec."""
    if not isinstance(prev, dict) or not isinstance(cur, dict):
        return None
    for metric in ("cpu", "sec"):
        pv, cv = prev.get(metric), cur.get(metric)
        if isnum(pv) and pv >= 0 and isnum(cv) and cv >= 0:
            return r3(pv), r3(cv), metric
    return None


def _skip_coverage(latest_files, latest_is_dict):
    """Latest-run skip/todo totals keeping missing or null counts as None (never 0) and counting files with any count."""
    skipped_vals, todo_vals, reporting_files = [], [], 0
    for v in latest_files.values():
        sk = _nonneg_int(v.get("skipped")) if isinstance(v, dict) else None
        td = _nonneg_int(v.get("todo")) if isinstance(v, dict) else None
        if sk is not None:
            skipped_vals.append(sk)
        if td is not None:
            todo_vals.append(td)
        if sk is not None or td is not None:
            reporting_files += 1
    return {
        "skipped": sum(skipped_vals) if skipped_vals else None,
        "todo": sum(todo_vals) if todo_vals else None,
        "reportingFiles": reporting_files,
        "totalFiles": len(latest_files) if latest_is_dict else None,
    }


def _suite_comparison(eligible):
    """Compare the two newest eligible whole-suite runs (previous, latest); None with fewer than two.
    Unknown results (neither 'ok' nor 'fail') are excluded from passes and transitions; missing or null skip/todo counts
    stay None and are excluded from reportingFiles; files in only one run go under added/absent."""
    if len(eligible) < 2:
        return None
    prev_run, latest_run = eligible[-2], eligible[-1]
    prev_raw, latest_raw = prev_run.get("files"), latest_run.get("files")
    prev_is_dict, latest_is_dict = isinstance(prev_raw, dict), isinstance(latest_raw, dict)
    prev_files = prev_raw if prev_is_dict else {}
    latest_files = latest_raw if latest_is_dict else {}
    prev_keys, latest_keys = set(prev_files), set(latest_files)
    common = sorted(prev_keys & latest_keys)
    added = sorted(latest_keys - prev_keys)
    absent = sorted(prev_keys - latest_keys)
    started_failing, passed_again, slower = [], [], []
    unknown_common = 0
    for fl in common:
        pr, lr = _file_result(prev_files[fl]), _file_result(latest_files[fl])
        if pr is None or lr is None:
            unknown_common += 1
        elif pr == "ok" and lr == "fail":
            started_failing.append(fl)
        elif pr == "fail" and lr == "ok":
            passed_again.append(fl)
        pair = _timing_pair(prev_files[fl], latest_files[fl])
        if pair is not None:
            pv, cv, metric = pair
            delta = r3(cv - pv)
            if delta is not None and delta > 0:
                slower.append({"file": fl, "previous": pv, "latest": cv, "delta": delta, "metric": metric})
    slower.sort(key=lambda e: (-e["delta"], e["file"]))
    latest_unknown = sum(1 for v in latest_files.values() if _file_result(v) is None)
    return {
        "previous": _trend_entry(prev_run),
        "latest": _trend_entry(latest_run),
        "populationChanged": bool(added) or bool(absent) or prev_is_dict != latest_is_dict,
        "counts": {
            "startedFailing": len(started_failing),
            "passedAgain": len(passed_again),
            "added": len(added),
            "absent": len(absent),
            "unknown": unknown_common,
            "latestUnknown": latest_unknown,
        },
        "skip": _skip_coverage(latest_files, latest_is_dict),
        "preview": {
            "startedFailing": started_failing[:DIFF_PREVIEW],
            "passedAgain": passed_again[:DIFF_PREVIEW],
            "added": added[:DIFF_PREVIEW],
            "absent": absent[:DIFF_PREVIEW],
        },
        "slower": slower[:SLOWER_MAX],
    }


def spnow(f, c, pool, key=None):
    """tests.suiteNow describes the build machine for the Suite speed box, even before a plan runs.
    run holds time, wall, yieldSec, cpu and the file count (files) for the newest timed whole-suite run
    since historyStart, or None if there is none. cores excludes the cores reserved for the user.
    Each entry in accelerators gives the setting's value and whether it is on. testTmpfs defaults to auto
    and is on when testtmpfs() selects a folder other than /tmp. test.poolCommand is on for a nonblank
    command and test.cache for manifest. Unreadable settings have None for both value and on.
    trend shows recent runs and comparison compares the latest two. Both exclude hand runs, non-numeric
    wall and times before historyStart. snaptail.suitein() adds weeklyCardCost via withweekly()."""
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
    def history():
        su = suiteruns(f, c)
        eligible = _eligible_whole(su)
        return {"run": suitetimed(su), "trend": [_trend_entry(x) for x in eligible[-TREND_MAX:]],
                "comparison": _suite_comparison(eligible)}

    past = keyed(f, "suiteHistory", key, history) if key else history()
    return {"run": past["run"], "cores": cores, "accelerators": {
        "testTmpfs": {"value": tv, "on": on},
        "test.poolCommand": {"value": pc or None, "on": re.search(r"\S", pc) is not None} if pk else {"value": None, "on": None},
        "test.cache": {"value": cm or "off", "on": cm == "manifest"} if pk else {"value": None, "on": None}},
        "trend": past["trend"], "comparison": past["comparison"]}


PSKEYS = ("id", "start", "end", "commit", "cli", "model", "effort", "mode", "since", "area", "diffSpec", "diffs", "source")
PSHEALKEYS = ("promoteHarm", "dropStale", "escalationRadar", "clusters")
PSNONE = {"watermarkSha": None, "lastScanId": None, "lastScanAt": None, "patterns": []}


def psrecords(records):
    """The pattern scans in file order, excluding the patterns store."""
    return [x for x in records if x.get("action") == "pattern-scan"]


def psheals(acts, i):
    """latest's selfHeals (psnap()): {promoteHarm, dropStale, escalationRadar, clusters} of the selfHeals of the scan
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


def audit_head(f):
    return (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{branch(f)}^{{commit}}") or "").strip()


def checkpoint_revision_reason(run, head):
    if not head:
        return "Cannot read the current revision."
    if not run.get("commit"):
        return "The checkpoint has no saved revision."
    if run["commit"] != head:
        return "The current revision differs from the saved revision."
    return None


def psnap(f, records, prices=None):
    """tests.patternScan: {running: of all the pattern scans' records, the one running
    now (not one whose runner is gone), else the queued one asked first, else None; latest: the one that ended done
    last (by end or start, then asked and id), with its selfHeals (psheals()) and filed, each card filed ({"<n>": its issue or card}, the text
    values alone; {} with none), else None}, then from the patterns store: watermarkSha, commitsSinceWatermark (the
    commits on main after it, None with no watermark or one main does not hold), lastScanId, lastScanAt and patterns,
    and tracked (the count of each landed pattern, pstracked()). With no store, those of the empty store; with a store that does not read (PSSTOREOK: one object whose
    patterns are objects with an id), each of them None."""
    from . import auditcost
    acts = os.path.join(f.st, "testactions")
    ps = markdead(psrecords(records.scans))
    r = [x for x in ps if x.get("state") == "running"] \
        + sort_by([x for x in ps if x.get("state") == "queued"], lambda x: x.get("asked"))

    def ended_order(v):
        return [v.get("end") or v.get("start"), v.get("asked"), v.get("id")]

    x = max_by([x for x in ps if x.get("state") == "done"], ended_order)
    s = None if x is None else {
        **{k: x.get(k) for k in PSKEYS},
        **{k: x[k] for k in ("scannedCommits", "reviewed", "remaining", "total", "continueId") if k in x},
        **{k: alt(x.get(k), []) for k in ("patterns", "cards", "skipped", "promoteHarm", "dropStale", "clusterBatches")},
        "filed": {k: v for k, v in x["filed"].items() if isinstance(v, str)} if isinstance(x.get("filed"), dict) else {},
        "selfHeals": psheals(acts, x.get("id"))}

    if records.store is None:
        w = PSNONE
    else:
        w = records.store[0] if len(records.store) == 1 else None
        if not isinstance(w, dict) or not isinstance(w.get("patterns"), list) \
                or not all(isinstance(p, dict) and isinstance(p.get("id"), str) for p in w["patterns"]):
            w = {**PSNONE, "patterns": None}
    h, n, m = w.get("watermarkSha"), None, None
    if isinstance(h, str) and re.fullmatch(r"[0-9a-f]{40,64}", h):
        m = audit_head(f)
        if m and git(f, "merge-base", "--is-ancestor", h, m) is not None:
            c = (git(f, "rev-list", "--count", f"{h}..{m}") or "").strip()
            n = int(c) if c.isdigit() else None
    p = w.get("patterns")
    ended = max_by([v for v in ps if v.get("state") not in ("running", "queued")], ended_order)
    status = {}
    # Legacy successes already appear in latest. A failure before discovery has no totals.
    if ended and ("total" in ended or ended.get("state") != "done"):
        status["status"] = {k: ended.get(k) for k in ("id", "start", "state", "scannedCommits", "total", "reviewed",
                                                     "remaining", "activeWindow", "partialReason", "canContinue")}
        summary = status["status"]
        summary.update({k: ended[k] for k in (*PSKEYS, "reason", "continueId") if k in ended})
        key, count = ended.get("checkpoint"), ended.get("reviewed")
        if summary["canContinue"]:
            if not isinstance(key, str) or not re.fullmatch("[0-9a-f]{64}", key):
                reason = "The checkpoint key is missing or invalid."
            elif type(count) is not int or type(ended.get("total")) is not int or not 0 < count < ended["total"]:
                reason = "The saved window counts do not show a partial review."
            else:
                reason = checkpoint_revision_reason(ended, m if m is not None else audit_head(f))
                folder = os.path.join(acts, f"pattern-{key}")
                if not reason and not all(os.path.isfile(os.path.join(folder, str(i))) for i in range(1, count + 1)):
                    reason = "Conveyor cannot find all the saved evidence windows."
            summary["canContinue"] = reason is None
            if reason:
                summary["checkpointReason"] = reason
    running = r[0] if r else None
    if running is not None:
        rcost = auditcost.read_cost(acts, running.get("id"), running, prices=prices)
        if rcost is not None:
            running = {**running, "cost": rcost}
    if s is not None:
        scost = auditcost.read_cost(acts, s.get("id"), {**s, "state": "done"}, prices=prices)
        if scost is not None:
            s["cost"] = scost
    if "status" in status:
        st_cost = auditcost.read_cost(acts, status["status"].get("id"), status["status"], prices=prices)
        if st_cost is not None:
            status["status"]["cost"] = st_cost
    return {**status, "running": running, "latest": s, "watermarkSha": h, "commitsSinceWatermark": n,
            "lastScanId": w.get("lastScanId"), "lastScanAt": w.get("lastScanAt"),
            "patterns": p, "tracked": None if p is None else [t for t in map(pstracked, p) if t is not None]}


def pstracked(q):
    """The tracked entry of the stored pattern q (psnap()), or None: a landed one a scan counted (it has before, and an
    outcome that is a string) with estimate None; one with only the old rates a week (both numbers, no before) with
    before, after and outcome None and estimate {baselinePerWeek, afterPerWeek}."""
    if q.get("status") != "landed":
        return None
    if "before" in q:
        return {"id": q["id"], "landedSha": q.get("landedSha"), "before": q["before"], "after": q.get("after"),
                "outcome": q["outcome"], "estimate": None} if isinstance(q.get("outcome"), str) else None
    if all(isnum(q.get(k)) for k in ("baselinePerWeek", "afterPerWeek")):
        return {"id": q["id"], "landedSha": q.get("landedSha"), "before": None, "after": None, "outcome": None,
                "estimate": {"baselinePerWeek": q["baselinePerWeek"], "afterPerWeek": q["afterPerWeek"]}}
    return None


def withweekly(sn, wcc):
    """suiteNow with weeklyCardCost attached when both sn and wcc are dicts."""
    return {**sn, "weeklyCardCost": wcc} if isinstance(sn, dict) and isinstance(wcc, dict) else sn


def parts(f, k, c, pool, key=None):
    """{survey, suitePlan, suiteNow, patternScan} of the state folder now (k: the records' copy, c: the control
    record)."""
    return {"survey": surveystate(f), "suitePlan": spsnap(f, k, c), "suiteNow": spnow(f, c, pool, key),
            "patternScan": psnap(f, k.actions)}
