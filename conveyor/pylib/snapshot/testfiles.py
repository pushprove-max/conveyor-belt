# SPDX-License-Identifier: Apache-2.0
"""main's test files as the snapshot reads them: the paths tests.patterns names (testpaths(), lib/issues.sh), the
runner files no per-file run runs (runnerfiles(), RUNNERAWK, lib/prompts.sh), main's tracked test files (testtracked())
and who owns each test case (testowners(), OWNERS, lib/testfiles.sh)."""
import os
import re
import stat
import subprocess

from .facts import PackError, readjson
from .timesplan import DOCS, globsrx

NO = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
WRAP = {"exec", "env", "command", "nohup", "time", "timeout", "then", "do", "else", "!", "bash", "sh", "zsh", "dash", "node", "python",
        "python3"}
DEF = re.compile(r"^(t_)?([A-Za-z0-9_]+)\(\)")
REF = re.compile(r"[A-Za-z0-9_.-]+\.test\.[A-Za-z0-9]+")
PYUNIT = re.compile(r"(^|/)test_[A-Za-z0-9_]+\.py\Z")
SHAREDDIR = re.compile(r"(^|/)(__mocks__|__fixtures__|fixtures?|helpers?|support|testdata|mocks?|stubs?)/", re.IGNORECASE)


def git(f, *args):
    try:
        r = subprocess.run(["git", "-C", f.main, "-c", "core.quotePath=false", *args], capture_output=True,
                           stdin=subprocess.DEVNULL, timeout=60, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.decode("utf-8", "surrogateescape") if r.returncode == 0 else None


def pack(f, k, d=None):
    try:
        v = f.get(k)
    except PackError:
        return d
    return d if v is None else v


def testrx(f):
    return globsrx(pack(f, "tests.patterns", []))


def testpaths(f, paths, runners=()):
    """testpaths: the paths tests.patterns matches that are no doc and no runner file."""
    rx, rn = re.compile(testrx(f)), set(runners)
    return [p for p in paths if p and rx.search(p) and not DOCS.search(p) and p not in rn]


class Runner:
    """RUNNERAWK: the words of the test commands, the scripts they run and the package scripts, three files deep."""

    def __init__(self, main, ps, tf, haspj):
        self.main, self.ps, self.tf, self.haspj = main, ps, tf, haspj
        self.seen, self.said, self.q, self.out = set(), set(), [], []

    def script(self, w):
        if "F:" + w in self.seen:
            return
        try:
            with open(os.path.join(self.main, w), encoding="utf-8", errors="replace") as fh:
                ls = fh.read().split("\n")
        except OSError:
            return
        if ls and ls[-1] == "":
            ls = ls[:-1]
        if not w.endswith(".sh") and not (ls and re.search(r"^#!.*[/ ](ba)?sh(\s|$)", ls[0])):
            return
        self.seen.add("F:" + w)
        self.q.append(("F", "".join(re.sub(r"(^|\s)#.*", "", y, count=1) + "\n" for y in ls)))

    def pscript(self, s):
        if s in self.seen:
            return
        self.seen.add(s)
        if self.ps.get(s, ""):
            self.q.append(("W", self.ps[s]))

    def words(self, m, c):
        for s in re.split(r"\n", re.sub(r"[;|()]", "\n", c.replace("&&", "\n").replace("||", "\n"))):
            s = s.strip(" \t")
            if not s:
                continue
            ws = re.split(r"[ \t]+", s)
            if m == "F":
                if ws[0].startswith("#"):
                    continue
                i = 0
                while i < len(ws) and (ws[i] in WRAP or re.match(r"^([A-Za-z_].*=|-)", ws[i]) or re.fullmatch(r"[0-9.]+[smhd]?", ws[i])):
                    i += 1
                ws = [ws[i]] if i < len(ws) else []
            for w in ws:
                w = re.sub("[\"']", "", w)
                if re.match(r"^-.*=", w):
                    w = re.sub(r"^[^=]*=", "", w, count=1)
                w = w.removeprefix("./")
                if w == "" or w[0] in "-/" or re.search(r"[$*?]", w) or (m == "F" and w in self.tf):
                    continue
                if w not in self.said:
                    self.said.add(w)
                    self.out.append(w)
                self.script(w)
            self.package(ws)

    def package(self, ws):
        i = 0
        while i < len(ws) and re.match(r"^[A-Za-z_].*=", ws[i]):
            i += 1
        if i >= len(ws) or ws[i] not in ("npm", "pnpm", "yarn", "bun"):
            return
        r = [w for w in ws[i + 1:] if not w.startswith("-")]
        w = r[0] if r else ""
        w = (r[1] if len(r) > 1 else "") if w in ("run", "run-script") else "test" if w == "t" else w
        if w and self.haspj:
            for s in ("pre" + w, w, "post" + w):
                self.pscript(s)

    def run(self, cmds):
        self.q = [("W", c) for c in cmds]
        for _ in range(4):
            if not self.q:
                break
            q, self.q = self.q, []
            for m, t in q:
                self.words(m, t)
        return self.out


def runnerfiles(f, tracked):
    """runnerfiles(): the tracked files the test commands (and the scripts they run) name, in git's order."""
    try:
        c = [f.text(k) for k in ("test.command", "test.full", "test.main", "test.fileCommand")]
        e = f.get("test.wholeCommands") or []
    except PackError:
        return []
    cs = [w.removeprefix("./") for w in e if isinstance(w, str) and w]
    pj = os.path.join(f.main, "package.json")
    ps = {}
    if os.path.isfile(pj):
        v = readjson(pj)
        sc = v.get("scripts") if isinstance(v, dict) else None
        if isinstance(sc, dict):
            ps = {k: x.replace("\n", ";") for k, x in sc.items() if isinstance(x, str) and re.fullmatch(r"[^\t\n]+", k)}
    cs += Runner(f.main, ps, set(testpaths(f, tracked)), os.path.isfile(pj)).run(c)
    if not cs:
        return []
    want = set(cs)
    return list(dict.fromkeys(p for p in tracked if p in want))


def tracked(f):
    t = git(f, "ls-files", "-z")
    return list(dict.fromkeys(x for x in (t or "").split("\0") if x))


def testtracked(f, fs=None):
    """testtracked(): main's test files, sorted as LC_ALL=C sort sorts them."""
    fs = tracked(f) if fs is None else fs
    if not fs:
        return []
    pk = readjson(f.pack)
    if isinstance(pk, dict) and isinstance((pk.get("tests") or {}).get("patterns"), list):
        rn = testpaths(f, runnerfiles(f, fs))
        return sorted({p for p in fs if ".test." in p} | set(testpaths(f, fs, rn)), key=lambda s: s.encode("utf-8", "surrogateescape"))
    py = [p for p in fs if PYUNIT.search(p) and not SHAREDDIR.search(p)]
    rn = set(runnerfiles(f, fs)) if py else set()
    return sorted({p for p in fs if ".test." in p} | {p for p in py if p not in rn},
                  key=lambda s: s.encode("utf-8", "surrogateescape"))


def read(top, path):
    """A file below the folder open as top, None when a part is a link or it is not a regular file (nofollow.py)."""
    parts, fds = path.split("/"), []
    if any(p in ("", ".", "..") for p in parts):
        return None
    try:
        for p in parts[:-1]:
            fds.append(os.open(p, NO | os.O_DIRECTORY, dir_fd=fds[-1] if fds else top))
        fds.append(os.open(parts[-1], NO, dir_fd=fds[-1] if fds else top))
        if not stat.S_ISREG(os.fstat(fds[-1]).st_mode):
            return None
        with os.fdopen(os.dup(fds[-1]), "rb") as fh:
            return fh.read().decode("utf-8", "surrogateescape")
    except OSError:
        return None
    finally:
        for fd in fds:
            os.close(fd)


def testowners(f, paths=None):
    """(defs, refs): each function a test file defines, by name, with the files that define it; each test file with
    the *.test.* names it holds."""
    ts = testtracked(f) if paths is None else paths
    if not ts:
        return {}, {}
    top = os.open(f.main, os.O_RDONLY | os.O_DIRECTORY)
    defs, refs = {}, {}
    try:
        for p in ts:
            t = read(top, p)
            if t is None:
                continue
            for y in t.split("\n"):
                m = DEF.match(y)
                if m:
                    defs.setdefault(m[2], set()).add(p)
                for r in REF.findall(y):
                    refs.setdefault(p, set()).add(r)
    finally:
        os.close(top)
    return {k: sorted(v) for k, v in sorted(defs.items())}, {k: sorted(v) for k, v in sorted(refs.items())}


def owners(defs, refs, fl, c):
    """owners($f; $c): the files the case c of the file fl counts for."""
    d = defs.get(c if c is not None else "") or []
    n = fl.split("/")[-1]
    if c is None or fl in d:
        return [fl]
    return [fl] + [x for x in d if n in (refs.get(x) or [])]


def caseowners(defs, refs, s):
    i = s.find(": ")
    return [s] if i < 0 else owners(defs, refs, s[:i], s[i + 2:])
