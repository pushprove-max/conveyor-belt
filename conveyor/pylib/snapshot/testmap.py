# SPDX-License-Identifier: Apache-2.0
"""The Tests page's Test map part (mapboard(), the snapshot's testMap) and the test actions' records
it lists (testacts(): testActions.actions). The comments of mapboard() and testacts() say what each
field holds."""
import fcntl
import os
import subprocess

from .acts import Bad, markdead, values
from .auditskips import non_accepted_skips
from .facts import PackError, readtext
from .heals import AUDITS, mapsources
from .jqv import JqError, each, g, group_by, isnum, jlen, jround, sort_by, unique
from .parts import git
from .procs import kill0
from .testhist import suitewhole

STOPPED = "its run stopped before it ended"
# Action window, log tail in characters, and older debug rounds per file.
SHOWN, TEXTMAX, DEBUGKEPT = 20, 16000, 5


def first(path):
    """jq -ce 'objects' <file>, as its first object: None when the file has none or does not read."""
    try:
        vs = values(readtext(path) or "")
    except Bad:
        return None
    return next((v for v in vs if isinstance(v, dict)), None)


def mapread(f, m):
    """mapread() of main's checkout with test.map m: (the map {sources, age}, or None for no map; why it cannot be
    read, or None)."""
    if m == "off":
        return None, None
    p = os.path.join(os.path.dirname(f.pack), "test-map.json") if m == "" else os.path.join(f.main, m)
    if m == "" and not (os.path.isfile(p) and os.path.getsize(p) > 0):
        return None, None
    try:
        with open(p, encoding="utf-8", errors="replace") as fh:
            t = fh.read()
    except OSError as e:
        return None, f"jq: error: Could not open {p}: {e.strerror}"
    age = None
    if m == "":
        try:
            vs = values(t)
        except Bad:
            vs = []
        sha = vs[0].get("commit") if len(vs) == 1 and isinstance(vs[0], dict) else None
        if isinstance(sha, str) and sha != "":
            n = (git(f, "rev-list", "--count", f"{sha}..HEAD") or "").strip()
            age = int(n) if n and n.isdigit() else None
    try:
        vs = values(t)
    except Bad as e:
        return None, f"jq: parse error: {e}"
    try:
        got = mapsources(f, vs, m or p)
    except JqError as e:
        return None, str(e)
    return {"sources": got["sources"], "age": age}, None


def mapstate(f, m):
    """mapstate(): the map's state, None when the map's sources do not count."""
    p = first(os.path.join(os.path.dirname(f.pack), "test-map.run.json"))
    pid = p.get("pid") if p is not None and isnum(p.get("pid")) else None
    if pid is not None and kill0(pid):
        return {"state": "running", "done": p.get("done"), "of": p.get("of"), "started": p.get("started")}
    if m == "off":
        return {"state": "off"}
    if p is not None:
        return {"state": "failed", "why": STOPPED} if pid is not None else \
            {"state": "failed", "why": p.get("failed") if isinstance(p.get("failed"), str) else ""}
    out, why = mapread(f, m)
    if why is not None:
        return {"state": "failed", "why": why}
    if out is None:
        return {"state": "none"}
    src = out["sources"]
    return {"state": "made", "sources": jlen(src), "tests": len(unique([x for v in each(src) for x in each(v)])), "age": out["age"]}


def maptool(f, lang):
    """maptool(): (the coverage tool, why there is none), each looked for and run on the caller's PATH (f.which(),
    f.binpath): a build in the daemon has not the caller's PATH."""
    main = f.main
    if lang == "node":
        return ("V8 coverage", "") if f.which("node") else ("", "node is not installed")
    if lang == "python":
        return ("coverage.py", "") if f.which("coverage") else ("", "coverage.py (the coverage command) is not installed")
    if lang == "go":
        return ("go test -coverprofile", "") if f.which("go") else ("", "go is not installed")
    if lang in ("rust", "ruby"):
        cmd = ["cargo", "llvm-cov", "--version"] if lang == "rust" else \
            (["bundle", "exec"] if os.path.exists(os.path.join(main, "Gemfile")) else []) + ["ruby", "-e", 'require "simplecov"']
        exe = f.which(cmd[0])
        try:
            ok = exe is not None and subprocess.run([exe, *cmd[1:]], cwd=main, stdin=subprocess.DEVNULL, capture_output=True, timeout=120,
                                                    check=False, env={**os.environ, "PATH": f.binpath}).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            ok = False
        return ("cargo llvm-cov", "") if lang == "rust" and ok else ("SimpleCov", "") if ok else \
            ("", "cargo-llvm-cov is not installed" if lang == "rust" else "SimpleCov is not installed")
    return "", "its language has no coverage tool the test map knows (Node, Python, Go, Rust or Ruby)"


def maplang(main):
    def has(*ns):
        return any(os.path.exists(os.path.join(main, n)) for n in ns)
    return "go" if has("go.mod") else "rust" if has("Cargo.toml") else "ruby" if has("Gemfile", ".rspec") else \
        "node" if has("package.json") else "python" if has("pyproject.toml", "setup.py", "setup.cfg", "pytest.ini", "tox.ini") else ""


def mapheld(f):
    """mapheld(): test-map.lock is there and another process holds it."""
    p = os.path.join(os.path.dirname(f.pack), "test-map.lock")
    if not os.path.exists(p):
        return False
    try:
        fd = os.open(p, os.O_RDONLY | os.O_CLOEXEC)
    except OSError:
        return True
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return True
    finally:
        os.close(fd)
    return False


def suitesec(f):
    """mapsuitesec(): the seconds of the last whole-suite run recorded (suitewhole(): a newer line with no wall, a run of
    chosen files or one written by hand, is not one), None with none."""
    try:
        w = suitewhole(values(readtext(os.path.join(f.st, "suiteruns.jsonl")) or ""))
        if w is None or not isinstance(w.get("files"), dict):
            return None
        s = [x for x in (g(v, "sec") for v in each(w["files"])) if isnum(x)]
        return int(jround(sum(s))) if s else None
    except (Bad, JqError):
        return None


def mapboard(f, tool=None):
    """Return the snapshot's testMap, or None if the pack cannot be read or the map's sources cannot be counted.
    Pass the (tool, why) pair from testkeys.mapkey() to reuse its probe. None runs the probe here if needed.

    mapstate() gives state and the fields for that state:
    - off or none means the map is off or has not been made yet.
    - running gives the start time (started), number completed (done) and total (of).
    - failed gives why. If a previous map remains, age gives its commits behind HEAD.
    - made gives the counts of sources and distinct tests, age in commits behind HEAD (null if unknown), creation time
      (made), run time (seconds), last update (updated with at, seconds and ran, or null), and files the run
      could not map (notMapped, a list of {file, why}). For a project-maintained map, made, seconds and
      updated are null and notMapped is empty.

    own is true when the project maintains the map. tool names the coverage tool or is null. toolWhy explains
    why no tool is available or why Conveyor cannot build the project's own map. Both are null when off.
    suiteSec gives the last recorded whole-suite run time in seconds. build holds the last manual build or
    update record. A runner that has gone away or lost its lock counts as failed. Missing records give null."""
    try:
        m = f.get("test.map")
    except PackError:
        return None
    m = f.text("test.map")
    try:
        s = mapstate(f, m)
        t = tw = ""
        own = False
        if s["state"] != "off":
            if m != "":
                own = True
                tw =f"the pack's test.map names a map the project keeps itself ({m}): Conveyor does not make it"
            else:
                t, tw = tool if tool is not None else maptool(f, maplang(f.main))
        if s["state"] == "failed" and m == "":
            out, _ = mapread(f, m)
            if out is not None and isnum(out["age"]):
                s = {**s, "age": out["age"]}
        b = first(os.path.join(os.path.dirname(f.pack), "test-map.build.json"))
        if b is not None and isnum(b.get("pid")) and (not kill0(b["pid"]) or not mapheld(f)):
            b = {k: v for k, v in {**b, "state": "failed", "reason": STOPPED}.items() if k != "pid"}
        if s["state"] == "made":
            # A map the project keeps itself (m set) is not read: its made, seconds and updated are null, notMapped [].
            vs = values(readtext(os.path.join(os.path.dirname(f.pack), "test-map.json")) or "") if m == "" else []
            m0 = vs[0] if vs else None
            s = {**s, "made": g(m0, "made"), "seconds": g(m0, "seconds"), "updated": g(m0, "updated"),
                 "notMapped": [{"file": g(x, "file"), "why": g(x, "why")} for x in each(g(m0, "notMapped"), optional=True)]}
            for k in ("made", "seconds", "updated"):
                s[k] = s[k] if s[k] is not None and s[k] is not False else None
        return {**s, "tool": t or None, "toolWhy": tw or None, "own": own, "suiteSec": suitesec(f), "build": b}
    except (Bad, JqError):
        return None


def testacts(st, records):
    """List the newest SHOWN actions first, marking running actions with dead runners as failed.
    Keep older queued and running actions, each file's last completed judge with a verdict, and the latest
    cached KEEP or unbuilt OPTIMIZE plan. Include whole debug rounds across the cut and the newest DEBUGKEPT
    rounds per file among older records. Each action has hasText. Only detail and export read the log.
    Omit ended trims because tests.trim has their results."""
    d = os.path.join(st, "testactions")
    a = [x for x in markdead(sort_by(records, lambda x: x.get("start"))[::-1])
         if x.get("action") != "trim" or x.get("state") in ("queued", "running")]
    top, old = a[:SHOWN], a[SHOWN:]
    rs = [x["round"] for x in top if x.get("action") == "debug" and isinstance(x.get("round"), str)]
    for grp in group_by([x for x in old if x.get("action") == "debug" and isinstance(x.get("round"), str)], lambda x: x.get("file")):
        r = []
        for x in grp:
            if x["round"] not in r:
                r.append(x["round"])
        rs += r[:DEBUGKEPT]
    judged = [grp[0] for grp in group_by([x for x in old if x.get("action") == "judge" and x.get("state") == "done"
                                          and isinstance(x.get("verdict"), str) and x["verdict"] != "no verdict"], lambda x: x.get("file"))]
    debug = [x for x in old if x.get("action") == "debug" and isinstance(x.get("round"), str) and x["round"] in rs]
    # Each older one queued or running too (a debug one once): the Board counts every queued one ahead of another.
    live = [x for x in old if x.get("state") in ("queued", "running") and not any(x is y for y in debug)]
    # Keep the latest cached KEEP or unbuilt OPTIMIZE plan available after newer actions fill the window.
    plans = [x for x in a if x.get("action") == "optimize" and x.get("state") == "done"]
    kept = [p for p, *_ in group_by(plans, lambda x: x.get("file")) if p not in top and
            (p.get("verdict") == "KEEP" or (p.get("verdict") == "OPTIMIZE" and not p.get("built")))]
    out = sort_by(top + judged + debug + live + kept, lambda x: x.get("start"))[::-1]
    out = [x.copy() for x in out]
    for x in out:
        if x.get("action") in AUDITS and isinstance(x.get("skipped"), list):
            x["skipped"] = non_accepted_skips(x["skipped"])
        x["hasText"] = hastext(d, x.get("id"))
    return out


def hastext(d, ident):
    """True when test action ident is a 12-hex id whose .txt log file exists in directory d."""
    return (isinstance(ident, str) and len(ident) == 12
            and all(c in "0123456789abcdef" for c in ident)
            and os.path.isfile(os.path.join(d, ident + ".txt")))


def actiontext(st, ident):
    with open(os.path.join(st, "testactions", ident + ".txt"), encoding="utf-8", errors="replace") as fh:
        t = fh.read()
    return {"text": t[-TEXTMAX:], "textCut": len(t) > TEXTMAX}


def exportactions(st, actions):
    for x in actions:
        x.update(actiontext(st, x["id"]) if x.pop("hasText") else {"text": None, "textCut": False})
    return actions
