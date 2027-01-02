# SPDX-License-Identifier: Apache-2.0
"""The Release panel's parts and the other parts read beside the records: the whole-suite runs (suites(), suiteprog(),
fulldead(), lib/fulltest.sh), main as the release sees it (releasemain(), kept in STATE.release, with reldrafts()),
the drift watch (driftof(), bench/drift.sh, kept in STATE.drift), the pack's check run (checkrun(), checkok(),
checkshow()), the main-red entries queued (redqueued()) and the release bodies (relbodies())."""
import contextlib
import fcntl
import glob
import math
import os
import re
import subprocess
import sys
import tempfile
import time

from ..views import enc
from . import procs
from .facts import PackError, readjson, readtext, writeatomic
from .githubjobs import RECENT_WINDOW_SEC
from .jqv import fromdate_or, isnum, jmin, jround, loads, sort_by, todate
from .linesum import sha
from .livefiles import redtitle
from .metrics import tok

ANSI = re.compile(r"\x1b\[[0-9;]*m")
SEMVER = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")


def git(f, *args, timeout=60):
    try:
        r = subprocess.run(["git", *args], capture_output=True, stdin=subprocess.DEVNULL, timeout=timeout, cwd=f.main, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None


def branch(f):
    try:
        return f.o.get("branch") or f.get("defaultBranch") or ""
    except PackError:
        return f.o.get("branch") or ""


def _open_lock(path, create):
    if create:
        return open(path, "a")
    return os.fdopen(os.open(path, os.O_RDONLY | os.O_CLOEXEC), "rb")


def freelock(path, shared=False, create=True):
    """Whether the lock at path is free (flock -n). With create=False, a missing lock file is free without creating it."""
    try:
        with _open_lock(path, create) as lk:
            fcntl.flock(lk, (fcntl.LOCK_SH if shared else fcntl.LOCK_EX) | fcntl.LOCK_NB)
            return True
    except FileNotFoundError:
        return not create
    except BlockingIOError:
        return False
    except OSError:
        return False


def _lock_free_reread(lock_path, rec_path, create=True):
    """If lock_path is free (flock -n), reread rec_path and its mtime while holding the lock.
    Returns (True, rec_dict_or_none, mtime_or_none) when free, or (False, None, None) when held."""
    def _read():
        fresh = readjson(rec_path)
        if not isinstance(fresh, dict) or fresh.get("kind") != "release":
            return None, None
        try:
            t = int(os.stat(rec_path).st_mtime)
        except OSError:
            t = None
        return fresh, t

    try:
        with _open_lock(lock_path, create) as lk:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fresh, t = _read()
            return True, fresh, t
    except FileNotFoundError:
        if create:
            return False, None, None
        fresh, t = _read()
        return True, fresh, t
    except (BlockingIOError, OSError):
        return False, None, None


def _finalize_coverage(r):
    return {**{k: v for k, v in r.items() if k not in ("coverage", "endState")}, "state": r.get("endState") or r.get("state")}


def heldlock(path, create=True):
    """Whether another process holds the lock at path; False when it is free, missing (create=False), or cannot be
    opened (freelock() reads that as held)."""
    try:
        with _open_lock(path, create) as lk:
            fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return False
    except FileNotFoundError:
        return False
    except BlockingIOError:
        return True
    except OSError:
        return False


def runs(pid, start=None):
    """Whether the process pid (a record's number) runs, started at start when given (a record's text, p_started's
    form) and is no zombie: a pid the host gave to another process since has another start."""
    if not (isinstance(pid, int) and not isinstance(pid, bool) and pid > 0):
        return False
    if start is not None:
        return isinstance(start, str) and procs.alive(pid, start)
    s = procs.state(pid)
    return s is not None and s != "Z"


def _files(d):
    try:
        return [os.path.join(d, x) for x in os.listdir(d) if os.path.isfile(os.path.join(d, x))]
    except OSError:
        return []


def suiteprog(wt):
    """suiteprog(): the progress of a suite run in the worktree wt, from its logs and its case marks."""
    logs = _files(wt + ".testlog") or [wt + ".test"]
    n = fn = None
    ls = []
    for p in logs:
        for y in ANSI.sub("", readtext(p) or "").split("\n"):
            m = re.match(r"^TESTRUN cases=([0-9]+)", y)
            if m:
                n = (n or 0) + int(m[1])
            m = re.match(r"^TESTRUN files=([0-9]+)", y)
            if m:
                fn = (fn or 0) + int(m[1])
            if y.startswith("-- ok "):
                ls.append(("ok", re.sub(r" \(cached\)$", "", y[6:], count=1)))
            elif y.startswith("-- FAIL "):
                ls.append(("failed", y[8:]))
    d = wt + ".testlog/cases"
    ms = [(k, os.path.basename(p)) for k in ("ok", "failed", "timedout") for p in _files(os.path.join(d, k))]
    late = [c for k, c in ms if k == "timedout"]
    ms = [x for x in ms if x[0] != "timedout"]
    fl = sorted(c for k, c in ms if k == "failed")
    return {"done": len(ms), "of": n, "failed": len(fl), "cases": fl, "timedout": sorted(c for c in fl if c in late),
            "files": {"done": len({c for _, c in ls}), "of": fn, "failed": sorted({c for k, c in ls if k == "failed"})}}


def logmoved(wt):
    ts = []
    for p in [wt + ".test", *glob.glob(glob.escape(wt + ".testlog") + "/**", recursive=True), wt + ".testlog"]:
        with contextlib.suppress(OSError):
            ts.append(int(os.stat(p).st_mtime))
    return max(ts) if ts else None


def fulldead(f):
    p = f.path("FULLTEST") + ".running"
    try:
        t = int(os.stat(p).st_mtime)
    except OSError:
        return None
    m = readjson(p)
    if not isinstance(m, dict):
        if (readtext(p) or "x").strip():
            return None
        m = {}
    pid = f" ({enc(m['pid'])})" if m.get("pid") else ""
    since = f"its running marker of {m['since']}" if m.get("since") else "an empty running marker"
    return {"time": todate(t), "id": m.get("id"), "kind": "run", "push": m.get("how") == "push", "sha": m.get("sha"), "state": "error",
            "reason": f"the run ended without a result: its process{pid} is gone, and it left {since}", "exit": None, "cases": [],
            "pushed": None}


def _release(f, rec_name="run.json", lock_name="lock", create_lock=True):
    """A release run record (CARDS/release/<rec_name>) and its lock (<lock_name>) as the panel shows it; None with none."""
    rd = os.path.join(f.cards, "release")
    rec_path = os.path.join(rd, rec_name)
    lock_path = os.path.join(rd, lock_name)
    r = readjson(rec_path)
    if not isinstance(r, dict) or r.get("kind") != "release":
        return None
    pid, start = r.get("pid"), r.get("started")
    r = {k: v for k, v in r.items() if k not in ("pid", "started")}
    if r.get("ended") is None:
        free, fresh, t = _lock_free_reread(lock_path, rec_path, create=create_lock)
        if free:
            if fresh is None:
                return None
            pid, start = fresh.get("pid"), fresh.get("started")
            r = {k: v for k, v in fresh.items() if k not in ("pid", "started")}
            if r.get("ended") is None:
                if t is None:
                    return r
                r = {**{k: v for k, v in {**r, **(r.get("counts") or {})}.items() if k not in ("counts", "coverage")}, "state": "stopped",
                     "ended": todate(t)}
            elif (r.get("coverage") is None and r.get("endState") is not None) or r.get("coverage") == "running":
                r = _finalize_coverage(r)
        elif r.get("state") == "running" and r.get("sha") is not None:
            r = running(f, r, rd, rec_name=rec_name)
    elif r.get("coverage") is None and r.get("endState") is not None:
        r = _finalize_coverage(r)
    elif r.get("coverage") == "running":
        free, fresh, _t = _lock_free_reread(lock_path, rec_path, create=create_lock)
        if free:
            if fresh is None:
                return None
            pid, start = fresh.get("pid"), fresh.get("started")
            r = {k: v for k, v in fresh.items() if k not in ("pid", "started")}
            if (r.get("coverage") is None and r.get("endState") is not None) or r.get("coverage") == "running":
                r = _finalize_coverage(r)
    # closing: the end is written and no map is under way, but the run's process (its pid and started, relstart(): the
    # process that took the release lock and holds it until it ends, releasego() or rellock() in
    # commands/release-prep.sh) still runs: it gives back its box and removes its worktree (hostfinish(), relsuite()),
    # and release-run refuses a new run until it ends. The Release panel holds its buttons meanwhile. The record keeps
    # its pid after the run ends, so the process must also have started when the record says: the host can give the
    # pid to another process. Of a record with its pid and started the lock is never probed: a probe takes a free lock
    # for a moment, and a release-run that tries it then is refused. A pre-upgrade record with pid but no started skips
    # the probe whenever that pid is already gone, and probes only if the pid is still live (closing, or reused). Only a
    # record with no pid at all probes unconditionally.
    if r.get("ended") is not None and r.get("coverage") is None and (
            runs(pid, start) if pid is not None and start is not None
            else (runs(pid) and heldlock(lock_path, create=create_lock)) if pid is not None
            else heldlock(lock_path, create=create_lock)):
        r = {**r, "closing": True}
    return _with_areas(f, r)


def _read_active_prep(f, r, now=None):
    if not os.path.isfile(os.path.join(f.cards, "release", "prep.json")):
        return None
    prep = _release(f, "prep.json", "prep.lock", create_lock=False)
    if not isinstance(prep, dict):
        return None
    if _prep_active_beside(r, prep):
        return prep
    if _fresh_actions_prep_pass(prep, time.time() if now is None else now):
        # Retained only to keep the recent Actions pass visible; its old scan belongs to no active run and
        # release-scan (commands/release-scan.sh) reads only run.json.
        return {k: v for k, v in prep.items() if k != "patternWarnings"}
    return None


def release(f, now=None):
    """The release's run (CARDS/release/run.json) as the panel shows it; None with none.
    Attaches concurrent release-prep (CARDS/release/prep.json, relbesiderec() in lib/reldeploy.sh) under prep
    when active beside it."""
    r = _release(f)
    if r is None:
        return None
    prep = _read_active_prep(f, r, now=now)
    if prep is not None:
        r = {**r, "prep": {k: v for k, v in prep.items() if k != "main"}}
    return r


AREASSH = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))), "lib", "areas.sh")


def _areas_for(f, paths, m):
    """Resolve path -> area label using the canonical areaof($m) in conveyor/lib/areas.sh."""
    if not paths or not isinstance(m, dict):
        return {}
    env = {**os.environ, "PATH": f.binpath} if getattr(f, "binpath", None) else None
    script = (
        'gh_run() { :; }; . "$1" && jq -cn --argjson m "$2" --argjson ps "$3" '
        '"$AREAJQ"\'reduce $ps[] as $p ({}; .[$p] = ($p | areaof($m)))\''
    )
    try:
        r = subprocess.run(
            ["bash", "-c", script, "_", AREASSH, enc(m), enc(paths)],
            capture_output=True, stdin=subprocess.DEVNULL, timeout=10, env=env, check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        print(f"release areas not resolved: {e}", file=sys.stderr)
        return {}
    if r.returncode != 0:
        err = r.stderr.decode("utf-8", "replace").strip().split("\n", 1)[0]
        print(f"release areas not resolved: {err or f'exit {r.returncode}'}", file=sys.stderr)
        return {}
    try:
        got = loads(r.stdout.decode("utf-8", "replace"))
    except ValueError as e:
        print(f"release areas not resolved: {e}", file=sys.stderr)
        return {}
    return got if isinstance(got, dict) else {}


def _display_area(label, prefix):
    if not isinstance(label, str) or not label:
        return None
    best = label[len(prefix):].lstrip(":/") if prefix and label.startswith(prefix) else label
    head = best.split("/", 1)[0].strip()
    return head[:1].upper() + head[1:] if head else None


def _path_of_case(c):
    if isinstance(c, dict):
        return c.get("file") if isinstance(c.get("file"), str) and c.get("file") else (
            c["case"].split(": ", 1)[0] if isinstance(c.get("case"), str) else None)
    return c.split(": ", 1)[0] if isinstance(c, str) and c else None


def _with_areas(f, r):
    raw_alone, raw_cases, raw_files = r.get("alone"), r.get("cases"), r.get("files")
    alone = raw_alone if isinstance(raw_alone, list) else []
    cases = raw_cases if isinstance(raw_cases, list) else []
    raw_failed = raw_files.get("failed") if isinstance(raw_files, dict) else None
    failed_files = raw_failed if isinstance(raw_failed, list) else []
    if not alone and not cases and not failed_files:
        return r
    from .heals import areamap
    m = areamap(f)
    if not isinstance(m, dict):
        return r
    try:
        prefix = f.get("labels.areaPrefix") or ""
    except PackError:
        prefix = ""
    if not isinstance(prefix, str):
        prefix = ""
    want = []
    seen = set()
    for p in ([_path_of_case(c) for c in alone if isinstance(c, dict) and not c.get("area")]
              + [_path_of_case(c) for c in cases if isinstance(c, str)]
              + [p for p in failed_files if isinstance(p, str)]):
        if isinstance(p, str) and p and p not in seen:
            seen.add(p)
            want.append(p)
    if not want:
        return r
    raw = _areas_for(f, want, m)
    file_areas = {}
    for p in want:
        a = _display_area(raw.get(p), prefix)
        if a:
            file_areas[p] = a
    if not file_areas:
        return r
    out, changed = [], False
    for c in alone:
        if isinstance(c, dict) and not c.get("area"):
            a = file_areas.get(_path_of_case(c))
            if a:
                c = {**c, "area": a}
                changed = True
        out.append(c)
    res = {**r, "fileAreas": file_areas}
    if changed:
        res["alone"] = out
    return res


def running(f, r, rd, rec_name="run.json"):
    wt = os.path.join(rd, "wt")
    lg = logmoved(wt)
    # Concurrent prep shares release/wt with the primary release: do not read logs that predate prep's own suite start.
    stale_wt = False
    if rec_name == "prep.json":
        suite_started = fromdate_or(r.get("suiteStarted")) if isinstance(r.get("suiteStarted"), str) else None
        stale_wt = suite_started is None or lg is None or lg < suite_started
    if stale_wt:
        p_files = {"done": 0, "of": None, "failed": []}
        p = {"done": 0, "of": None, "failed": 0, "cases": [], "timedout": [], "files": p_files}
        lv = None
    else:
        p = suiteprog(wt)
        p_files = p["files"]
        lv = readjson(os.path.join(rd, "wt.live"))
    at = lv.get("progress") if isinstance(lv, dict) and lv.get("progress") else ""
    again = readjson(os.path.join(rd, rec_name))
    h = (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{branch(f)}^{{commit}}") or "").strip()
    if r.get("counts") is not None and isinstance(r.get("rerun"), dict) and isinstance(again, dict) and again.get("rerun") == r["rerun"]:
        ts = [x for x in (r["rerun"].get("since"), at, todate(lg) if lg is not None else None) if isinstance(x, str) and x]
        r = {**r, "rerun": {**r["rerun"], "done": p["done"], "failed": p["failed"], "files": p_files, "at": max(ts) if ts else None}}
    cn = r.get("counts")
    # A suite result release kept from the run it took over (suiteResult, relstart() in commands/release-prep.sh) keeps
    # that run's counts, the cases judged flaky left out: the worktree's logs still count those as failed. The totals and
    # the test files done still come from those logs, as relstart() copies no files of a passed run; the failed files
    # are the record's (none for a passed run): its files of a failed prep, or the red run's files, all relstart() keeps
    # through a refused `release --anyway`. Bug: all of p was dropped, and the panel lost its Test files measure.
    kept = p
    if r.get("suiteResult") in ("passed", "failed"):
        rf, red = r.get("files"), r.get("red")
        failed = rf.get("failed") if isinstance(rf, dict) else red.get("files") if isinstance(red, dict) else None
        kept = {"of": p["of"], "files": {**p_files, "failed": failed if isinstance(failed, list) else []}}
    r = {k: v for k, v in {**r, **(cn if isinstance(cn, dict) else kept)}.items() if k != "counts"}
    if r.get("main") is not None and h and r["main"] != h:
        r["moved"] = True
    return r


def _fresh_actions_prep_pass(prep, now):
    """Whether a completed concurrent Actions prep passed within RECENT_WINDOW_SEC of now."""
    machine = prep.get("machine")
    if not isinstance(machine, dict) or machine.get("kind") != "actions":
        return False
    passed = prep.get("suiteResult") == "passed" or (
        prep.get("suiteResult") is None and prep.get("state") == "passed"
    )
    if not passed:
        return False
    suite_ended = prep.get("suiteEnded")
    if isinstance(suite_ended, str) and suite_ended:
        end_s = suite_ended
    elif not isinstance(prep.get("deploy"), dict) and prep.get("step") in (None, "release-prep"):
        ended = prep.get("ended")
        end_s = ended if isinstance(ended, str) and ended else None
    else:
        return False
    end_ts = fromdate_or(end_s) if end_s else None
    return end_ts is not None and now - end_ts < RECENT_WINDOW_SEC


def _prep_active_beside(r, prep):
    """Keep a concurrent prep entry while it runs, or while it ran beside the current release's deployment test."""
    if not isinstance(prep, dict):
        return False
    if prep.get("ended") is None or prep.get("state") == "running" or prep.get("closing") is True or prep.get("coverage") == "running":
        return True
    if not isinstance(r, dict) or not isinstance(r.get("deploy"), dict):
        return False
    r_since = fromdate_or(r.get("since")) if isinstance(r.get("since"), str) else None
    if r_since is not None:
        p_since = fromdate_or(prep.get("since")) if isinstance(prep.get("since"), str) else None
        if p_since is not None and p_since < r_since:
            return False
        p_ended = fromdate_or(prep.get("ended")) if isinstance(prep.get("ended"), str) else None
        if p_ended is not None and p_ended < r_since:
            return False
    return True


def suites(f, now=None):
    """suites(): the release's run, any concurrent release-prep run beside it, and the full test's, each in the panel's shape."""
    r = release(f, now=now)
    prep = r.get("prep") if isinstance(r, dict) else _read_active_prep(f, None, now=now)
    p = f.path("FULLTEST")
    m = readtext(p + ".running")
    free = freelock(p + ".lock", shared=True)
    fr = readjson(p + ".running") if not free else None
    if not free and isinstance(fr, dict):
        pr = suiteprog(os.path.join(f.cards, "fulltest", "wt"))
        fr = {"kind": "full test", "version": None, "step": fr.get("how"), "id": fr.get("id"), "sha": fr.get("sha"), "since": fr.get("since"), "ended": None,
              "state": "running", "moved": False, "reasons": [], **(fr.get("counts") if fr.get("counts") is not None else pr)}
    else:
        dead = fulldead(f) if free and m and readtext(p + ".running") == m else None
        if dead is None:
            t = (readtext(p) or "").rstrip("\n").split("\n")[-1]
            with contextlib.suppress(ValueError):
                dead = loads(t) if t else None
            dead = dead if isinstance(dead, dict) and dead.get("kind") == "run" else None
        fr = None if dead is None else {
            "kind": "full test", "version": None, "step": "push" if dead.get("push") else "run", "id": dead.get("id"), "sha": dead.get("sha"), "since": dead.get("started"),
            "ended": dead.get("time"), "state": dead.get("state"), "done": None, "failed": len(dead.get("cases") or []),
            "cases": [c.get("case") for c in dead.get("cases") or []], "moved": False, "reasons": [dead["reason"]] if dead.get("reason") else []}
    return [{k: v for k, v in x.items() if k != "main"} for x in (r, prep, fr) if isinstance(x, dict)]


def vkey(v):
    return tuple(int(x) for x in v.split("."))


def releasemain(f):
    """releasemain(): main since the last release tag, kept in STATE.release while main, the tag and docs/releases
    stay; with drafts (reldrafts())."""
    h = (git(f, "rev-parse", "-q", "--verify", f"refs/heads/{branch(f)}^{{commit}}") or "").strip()
    if not h:
        return None
    tag = to = ""
    for y in (git(f, "tag", "-l", "--sort=-version:refname", "--format=%(refname) %(objectname)", "v*") or "").split("\n"):
        t, _, o = y.partition(" ")
        t = t.removeprefix("refs/tags/")
        if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", t):
            tag, to = t, o
            break
    k = f"{h} {tag} {to} {(git(f, 'rev-parse', '-q', '--verify', f'{h}:docs/releases') or '').strip()}"
    kept = (readtext(f.state + ".release") or "").split("\n")
    if len(kept) >= 2 and kept[0] == k and kept[1].startswith("{") and kept[1].endswith("}"):
        with contextlib.suppress(ValueError):
            return drafts(f, loads(kept[1]))
    c = made(f, h, tag)
    if c is None:
        return None
    with contextlib.suppress(OSError):
        writeatomic(f.state + ".release", f"{k}\n{enc(c)}\n")
    return drafts(f, c)


def made(f, h, tag):
    base = tag[1:] if tag else "0.0.0"
    ls = (git(f, "ls-tree", "--name-only", h, "docs/releases/") or "").split("\n")
    rel = any(ls[:-1] if ls and ls[-1] == "" else ls)
    w = sorted((t.removeprefix("docs/releases/")[:-3] for t in ls if t.endswith(".md") and SEMVER.fullmatch(t.removeprefix("docs/releases/")[:-3])), key=vkey)
    v = w[-1] if w else ""
    if v and v != base and vkey(v) > vkey(base):
        nxt = v
    else:
        a, b, _ = base.split(".")
        nxt = f"{a}.{int(b) + 1}.0"
    rng = f"{tag}..{h}" if tag else h
    lg = git(f, "log", "-n", "50", "--format=%H%x09%s", rng)
    n = git(f, "rev-list", "--count", rng)
    if lg is None:
        return None
    cs = [{"sha": y.split("\t")[0], "subject": "\t".join(y.split("\t")[1:])} for y in lg.split("\n") if y != ""]
    return {"tag": tag or None, "count": int(n) if n and n.strip().isdigit() else None, "commits": cs, "next": nxt, "notes": nxt in w,
            "written": w, "head": h, "releases": rel}


def withwarnings(rl, su):
    """releasemain()'s object with patternWarnings: the release run record's of suites() (release-prep's diff scan,
    lib/relscan.sh), else None; None stays None (lib/snapshot.sh's release)."""
    if rl is None:
        return None
    w = next((x["patternWarnings"] for x in su if isinstance(x, dict) and x.get("kind") == "release"
              and isinstance(x.get("patternWarnings"), dict)), None)
    return {**rl, "patternWarnings": w}


def version_command_missing(f, head):
    try:
        if f.get("release.versionCommand"):
            return False
    except PackError as e:
        print(f"release.versionCommand not checked: {e}", file=sys.stderr)
        return False
    manifests = [".claude-plugin/marketplace.json", ".claude-plugin/plugin.json"]
    files = git(f, "ls-tree", "--name-only", head, "--", *manifests)
    if files is None:
        print("release.versionCommand not checked: could not list the tracked plugin files", file=sys.stderr)
        return False
    return files.splitlines() != manifests


def drafts(f, c):
    d = os.path.join(f.st, "release")
    revisions = {}
    for p in sorted(glob.glob(os.path.join(glob.escape(d), "*.md"))):
        v = os.path.basename(p)[:-3]
        if SEMVER.fullmatch(v):
            text = readtext(p) or ""
            if re.search(r"\S", text):
                revisions[v] = sha(text.encode("utf-8", "surrogateescape"))
    return {**c, "drafts": list(revisions), "draftRevisions": revisions,
            "versionCommandMissing": version_command_missing(f, c["head"])}


def _crctable():
    t = []
    for i in range(256):
        c = i << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) if c & 0x80000000 else c << 1
        t.append(c & 0xFFFFFFFF)
    return t


CRCT = _crctable()


def cksum(b):
    """What POSIX cksum prints of the bytes b, less its newline: `<crc> <count>`."""
    if len(b) > 64 * 1024:
        try:
            out = subprocess.run(["cksum"], input=b, capture_output=True, check=True).stdout
            crc, count = out.split()
            if not crc.isdigit() or int(crc) > 0xFFFFFFFF or count != str(len(b)).encode():
                raise ValueError("invalid checksum or byte count")
            return f"{crc.decode('ascii')} {len(b)}"
        except (OSError, subprocess.CalledProcessError, ValueError) as e:
            print(f"cksum failed: {e}. Using the Python loop.", file=sys.stderr)
    c = 0
    for x in b:
        c = ((c << 8) & 0xFFFFFFFF) ^ CRCT[(c >> 24) ^ x]
    n = len(b)
    while n:
        c = ((c << 8) & 0xFFFFFFFF) ^ CRCT[(c >> 24) ^ (n & 0xFF)]
        n >>= 8
    return f"{~c & 0xFFFFFFFF} {len(b)}"


DRIFTSTEP = re.compile(r'"step":"(worktree|landed|closed|blocked)"|"approvals"\s*:')


def driftkey(cards, retried):
    """driftof()'s key: the cksum of its card lines as DRIFTLINE gives them (jq -cR: each line a JSON string; the
    shell's $(<) leaves one newline after the last) and the retried lines whole, so the shell and the port share
    STATE.drift."""
    a = "\n".join(enc(y) for y in cards if DRIFTSTEP.search(y)) + "\n"
    lines = a + "".join(y + "\n" for y in retried if DRIFTSTEP.search(y))
    # Earlier totals omitted checks on blocked lines even though the key included those lines.
    if '"spent"' in lines or r'\"spent\"' in lines:
        lines = "spent checks\n" + lines
    return cksum(lines.encode("utf-8"))


def driftin(o):
    """Keep the line's tokens and safety checks, the worktree engine and the closing wait."""
    r = {q: o.get(q) for q in ("card", "step", "time", "tokens")}
    session = o["spent"] if o.get("step") == "blocked" and isinstance(o.get("spent"), dict) else o
    if "stats" in session:
        r["stats"] = session["stats"]
    if o.get("step") == "worktree":
        r["engine"] = o.get("engine")
    elif o.get("step") in ("landed", "closed", "blocked"):
        r["waitSec"] = o.get("waitSec")
    return r


def driftkept(v):
    """Whether a kept STATE.drift value has the shape drift() gives now: null, or two groups that each count their
    waits (waited). A value kept before that count has none, and the Board cannot judge Minutes waited from it."""
    return v is None or (isinstance(v, dict) and all(isinstance(v.get(g), dict) and "waited" in v[g] for g in ("before", "after")))


def driftof(f, cards, retried):
    """driftof(): the drift watch of the records, kept in STATE.drift while the lines it reads stay and its value has
    the current shape (driftkept())."""
    k = driftkey(cards, retried)
    kept = (readtext(f.state + ".drift") or "").split("\n")
    if len(kept) >= 2 and kept[0] == k and (kept[1] == "null" or kept[1].startswith("{")):
        with contextlib.suppress(ValueError):
            v = loads(kept[1])
            if driftkept(v):
                return v
    records = (_obj(y) for lines in (cards, retried) for y in lines)
    v = drift(o for o in records if isinstance(o, dict))
    with contextlib.suppress(OSError):
        writeatomic(f.state + ".drift", f"{k}\n{enc(v)}\n")
    return v


def _obj(y):
    try:
        return loads(y) if y else None
    except ValueError:
        return None


def _mean(xs):
    xs = [x for x in xs if isnum(x)]
    return None if not xs else jround(sum(xs) / len(xs) * 10) / 10


def _sd(xs):
    xs = [x for x in xs if isnum(x)]
    if len(xs) < 2:
        return None
    m = sum(xs) / len(xs)
    return jround(math.sqrt(sum((x - m) ** 2 for x in xs) / (len(xs) - 1)) * 10) / 10


def drift_engines(runs):
    """The two latest commits by first worktree time, breaking ties by commit id."""
    starts = {}
    for run in runs:
        starts.setdefault(run["engine"], []).append(run.get("time"))
    return sort_by(sorted(starts), lambda e: jmin(starts[e]))[-2:]


def drift(rs):
    """bench/drift.sh --json: the cards of the latest engine commit against those of the commit before it."""
    by = {}
    for o in rs:
        if isinstance(o.get("card"), str):
            by.setdefault(o["card"], []).append(driftin(o))
    al = []
    for c in sorted(by):
        ls = sort_by(by[c], lambda o: o.get("time"))
        w = next((o for o in ls if o.get("step") == "worktree" and isinstance(o.get("engine"), str)), None)
        e = next((o for o in ls if o.get("step") in ("landed", "closed", "blocked")), None)
        if w is None:
            continue
        x: dict = {"engine": w["engine"], "time": w.get("time"), "ended": e is not None}
        if e is not None:
            ws = e.get("waitSec")
            x.update(landed=e["step"] == "landed", blocked=e["step"] == "blocked",
                     tokens=sum(map(tok, ls)),
                     minutes=(fromdate_or(e.get("time")) - fromdate_or(ls[0].get("time"))) / 60,
                     reviews=sum(o.get("step") == "review" for o in ls), fixes=sum(o.get("step") == "fix" for o in ls),
                     wait=ws / 60 if isnum(ws) else None)
        al.append(x)
    order = drift_engines(al)
    i = len(order) - 1
    if i < 1:
        return None
    cs = [x for x in al if x["ended"]]

    def group(e):
        g = [x for x in cs if x["engine"] == e]
        ld = [x for x in g if x["landed"]]
        t = _mean([x["tokens"] for x in g])
        return {"engine": e, "cards": len(g), "landed": len(ld), "blocked": sum(x["blocked"] for x in g),
                "tokens": None if t is None else jround(t), "minutes": _mean([x["minutes"] for x in g]),
                "reviews": _mean([x["reviews"] for x in ld]), "fixes": _mean([x["fixes"] for x in g]), "waits": _mean([x["wait"] for x in g]),
                "waited": sum(isnum(x["wait"]) for x in g),
                "spread": {"tokens": _sd([x["tokens"] for x in g]), "minutes": _sd([x["minutes"] for x in g]),
                           "reviews": _sd([x["reviews"] for x in ld]), "fixes": _sd([x["fixes"] for x in g]), "waits": _sd([x["wait"] for x in g])}}
    o = {"before": group(order[i - 1]), "after": group(order[i])}
    return {**o, "small": [k for k in ("before", "after") if o[k]["cards"] < 5]}


def stamp(s):
    return fromdate_or(re.sub(r"\.[0-9]+Z$", "Z", s, count=1)) if isinstance(s, str) else None


def checkok(out):
    """CHECKRUN_OK: the progress command's answer as a check run, else why it is not one."""
    try:
        from .issues import docs
        vs = docs(out)
    except ValueError as e:
        return {"error": str(e)[:200]}

    def at(x):
        return stamp(x) is not None

    def lane(x):
        return isinstance(x, dict) and "started" in x and "sec" in x and isinstance(x.get("name"), str) \
            and x.get("state") in ("queued", "running", "passed", "failed", "reused") \
            and (x["started"] is None or at(x["started"])) and (x["sec"] is None or isnum(x["sec"]))
    v = vs[0] if len(vs) == 1 else None
    if isinstance(v, dict) and "ended" in v and "result" in v and isinstance(v.get("name"), str) and isinstance(v.get("sha"), str) \
            and at(v.get("started")) and (v["ended"] is None or at(v["ended"])) and v["result"] in (None, "pass", "fail") \
            and isinstance(v.get("lanes"), list) and all(lane(x) for x in v["lanes"]):
        return {"run": v}
    return {"error": "it printed JSON that does not match the check-run shape"}


def took(s):
    s = int(max(s, 0) // 1)
    if s < 60:
        return f"{s}s"
    if s < 3600:
        return f"{s // 60}m"
    return f"{s // 3600}h {s % 3600 // 60:02d}m"


def checkshow(v, now):
    """CHECKRUN_SHOW: the check run as the Board shows it."""
    if not isinstance(v, dict):
        return {"checkRun": {"error": "check run: progress unreadable: its last answer cannot be read"}}
    if v.get("error"):
        return {"checkRun": {"error": f"check run: progress unreadable: {v['error']}"}}
    r = v.get("run")
    if r is None or (r.get("ended") is not None and now - stamp(r["ended"]) >= 3600):
        return {"checkRun": None}
    s = [x.get("state") for x in r["lanes"]]

    def n(k):
        return s.count(k)
    done, al = n("passed") + n("failed") + n("reused"), len(s)
    secs = [x["sec"] for x in r["lanes"] if x.get("state") in ("passed", "failed", "reused") and isnum(x.get("sec"))]
    left = jround(sum(secs) / len(secs) * (al - done) / max(n("running"), 1)) if r.get("ended") is None and done < al and done * 4 >= al and secs else None
    end = stamp(r["ended"]) if isinstance(r.get("ended"), str) else now
    head = f"CHECK RUN {r['name']} {r['sha'][:7]} · {done}/{al} lanes · {took(end - stamp(r['started']))}"
    head += f" · ~{took(left)} left" if left is not None else f" · {r.get('result') or 'ended'}" if r.get("ended") is not None else ""
    lines = [head, f"✓ {n('passed')} ✗ {n('failed')} ▶ {n('running')} … {n('queued')}"]
    lines += [f"  ✗ {x['name']}" for x in r["lanes"] if x.get("state") == "failed"][:3]
    lines += [f"  ▶ {x['name']}" + (f" {took(now - stamp(x['started']))}" if x.get("started") is not None else "")
              for x in r["lanes"] if x.get("state") == "running"][:3]
    return {"checkRun": {**r, "counts": {k: n(k) for k in ("passed", "failed", "running", "queued", "reused")}, "done": done, "all": al,
                         "leftSec": left, "lines": lines}}


def checkrun(f):
    """checkrun(): the pack's check run's progress, {} when the pack names no progress command."""
    try:
        c = f.get("checks")
    except PackError:
        c = None
    cmd = c.get("progress") if isinstance(c, dict) and c.get("progress") else ""
    if not cmd:
        return {}
    p = os.path.join(f.st, "checkrun.json")
    with open(p + ".lock", "a") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        try:
            fresh = os.path.getsize(p) > 0 and time.time() - os.stat(p).st_mtime <= 10
        except OSError:
            fresh = False
        if not fresh:
            with contextlib.suppress(OSError):
                writeatomic(p, enc(progress(f, cmd)) + "\n")
    v = readjson(p)
    return checkshow(v, time.time()) if isinstance(v, dict) else checkshow(None, 0)


def progress(f, cmd):
    """The progress command's answer, run in main for 5 s at most. Its output goes to files, not pipes: a child it
    leaves in the background keeps a pipe open past the 5 s, and reading the pipe to its end waited for that child.
    It runs on the snapshot's main, cards folder and PATH, not on the process's own: in the state daemon (pylib/daemon.py)
    those are the daemon's, so a conveyor command it ran read another checkout's state."""
    env = os.environ.copy()
    env.update(CONVEYOR_MAIN=f.main, CONVEYOR_CARDS=f.cards, PATH=f.binpath)
    try:
        with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
            try:
                r = subprocess.run(["bash", "-c", cmd], cwd=f.main, env=env, stdout=out, stderr=err, stdin=subprocess.DEVNULL, timeout=5, check=False)
            except subprocess.TimeoutExpired:
                return {"error": "it took over 5 s"}
            out.seek(0)
            err.seek(0)
            so, se = (x.read().decode("utf-8", "replace") for x in (out, err))
    except OSError as e:
        return {"error": str(e)[:200]}
    if r.returncode != 0:
        e = next((y for y in se.split("\n") if y), "")[:200]
        return {"error": e or f"exit {r.returncode}"}
    if not so.strip():
        return {"run": None}
    return checkok(so)


def relbodies(f, c):
    out = {}
    rel = c.get("released") if isinstance(c, dict) and isinstance(c.get("released"), dict) else {}
    for n, v in rel.items():
        if isinstance(v, dict) and v.get("changed") is not None:
            t = readtext(os.path.join(f.st, "released-bodies", f"{n}.md"))
            if t is not None:
                out[n] = t
    return out


def pendingreds(reds, on, ended, pushed):
    """As in redpick, remove document cases and pushes the remote already has before choosing a repair."""
    queued = []
    for red in reds:
        if red.get("card") in on or red.get("card") in ended:
            continue
        cases = [c for c in red.get("cases") or [] if not (c.get("file") or "").lower().endswith((".md", ".txt", ".rst"))]
        entry = {**red, "cases": cases}
        if entry.get("push") is not None and pushed(entry["sha"]):
            del entry["push"]
        if cases or entry.get("push") is not None or entry.get("post") is not None:
            queued.append(entry)
    return queued


def redqueued(f, reds, on, ended, nt):
    def pushed(sha):
        return any(git(f, "merge-base", "--is-ancestor", sha, a) is not None for a in nt)

    return [{**r, "title": redtitle(r)} for r in pendingreds(reds, on, ended, pushed)]
