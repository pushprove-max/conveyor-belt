# SPDX-License-Identifier: Apache-2.0
"""The Tests page's Test map part (mapboard(), lib/testmap.sh: the snapshot's testMap) and the test actions' records
it lists (testacts(), lib/testaction.sh: testActions.actions). The comments of mapboard() and testacts() say what each
field holds."""
import fcntl
import os
import subprocess

from .acts import Bad, values
from .facts import PackError, readtext
from .heals import mapsources
from .jqv import JqError, each, g, group_by, isnum, jlen, jround, sort_by, unique
from .parts import git
from .testhist import suitewhole

STOPPED = "its run stopped before it ended"
# testacts(): the newest records listed whole (TATEXT_SHOWN, with each older one queued or running), the end of each
# text (TATEXT_MAX) and the debug rounds of a file kept listed (TADEBUGKEPT), lib/testaction.sh.
SHOWN, TEXTMAX, DEBUGKEPT = 20, 16000, 5


def kill0(p):
    """kill -0 <p> of a pid as jq prints it: the process is there and may be signalled (a number jq prints with a
    point, or too large, is no pid kill takes)."""
    if not isinstance(p, int) or isinstance(p, bool):
        return False
    try:
        os.kill(p, 0)
    except (OSError, OverflowError):
        return False
    return True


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
    """mapboard(): the Test map part; None when the pack cannot be read (or the map's sources do not count). tool: the
    (tool, why) maptool() gave the part's key (testkeys.mapkey()), so a build runs its probe once; None runs it here."""
    try:
        m = f.get("test.map")
    except PackError:
        return None
    m = f.text("test.map")
    try:
        s = mapstate(f, m)
        t = tw = ""
        own = False  # a map the project keeps itself (mapboard() in lib/testmap.sh)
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


def actrecords(d, skip=None):
    """The objects of the test actions' records in the folder d, in the order of the files' names: each .json file not
    hidden, as `jq -s` reads them; [] when the folder or a file does not read. With skip (a file's name, as pssnap()
    leaves out the store), that file and each link to nothing (the shell's [ -e ]) are left out."""
    try:
        names = sorted(n for n in os.listdir(d) if n.endswith(".json") and not n.startswith(".") and n != skip)
    except OSError:
        return []
    a = []
    for n in names:
        if skip is not None and not os.path.exists(os.path.join(d, n)):
            continue
        try:
            with open(os.path.join(d, n), encoding="utf-8", errors="replace") as fh:
                a += [v for v in values(fh.read()) if isinstance(v, dict)]
        except (OSError, Bad):
            return []
    return a


def deadpids(a):
    """The pids of the records of a that say running whose runner is gone (kill0())."""
    return [x["pid"] for x in a if x.get("state") == "running" and isnum(x.get("pid")) and not kill0(x["pid"])]


def testacts(st):
    """testacts(): the test actions' records, newest first, each with the end of its text."""
    d = os.path.join(st, "testactions")
    a = sort_by(actrecords(d), lambda x: x.get("start"))[::-1]
    dead = deadpids(a)
    a = [{**x, "state": "failed", "reason": "its session ended with no record of how: the engine running it was ended"}
         if x.get("state") == "running" and x.get("pid") in dead and isnum(x.get("pid")) else x for x in a]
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
    out = sort_by(top + judged + debug + live, lambda x: x.get("start"))[::-1]
    for x in out:
        i = x.get("id")
        t = None
        if isinstance(i, str) and len(i) == 12 and all(c in "0123456789abcdef" for c in i):
            try:
                with open(os.path.join(d, i + ".txt"), encoding="utf-8", errors="replace") as fh:
                    t = fh.read()
            except OSError:
                t = None
        x.update({"text": t[-TEXTMAX:], "textCut": len(t) > TEXTMAX} if t is not None else {"text": None, "textCut": False})
    return out
