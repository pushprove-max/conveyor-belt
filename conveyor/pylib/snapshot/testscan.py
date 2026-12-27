# SPDX-License-Identifier: Apache-2.0
"""What the tests part reads in main's test files (lib/testfiles.sh): the cases each file defines (CASESCAN for a shell
file, TABLECASES by TESTEDIT_TABLE's row for another), the hollow cases of a JavaScript or TypeScript file
(testhollow(), HOLLOW_AWK), the lines that start another test file or poll a real process (testproxy(), PROXY_AWK),
and why a file with no run never ran (neverwhy(), with testrunner() of lib/issues.sh). The awk programs read bytes,
as awk does with LC_ALL=C: each file is read as latin-1 here, a character a byte, and what is printed is read back
as UTF-8, as jq -R reads awk's output."""
import fnmatch
import os
import re
import shutil
import subprocess

from .facts import PackError, readjson, writeatomic
from .jqv import JqError, enc, gsub, loads, rx, tostring, unique
from .parts import git
from .testfiles import runnerfiles, testpaths, tracked
from .testproxy import Proxy

# TESTEDIT_TABLE's rows (lib/testfiles.sh): the endings each reads, and its skip and case regular expressions.
TABLE = [
    (("sh", "bash", "bats"), r"^\s*skip\b", r"^\s*(function\s+)?(t_|test)[A-Za-z0-9_]*\s*\(\)|^\s*@test\s"),
    (("js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx"),
     r"\b(it|test|describe|suite)\.(skip|only|todo)\b|\b[xf](it|describe|test)\s*\(|\bt\.(skip|todo)\s*\(|[{,]\s*(skip|only|todo)\s*:\s*(true|[\"'`])",
     r"^\s*[xf]?(it|test)(\.[A-Za-z]+)?\s*\(\s*([\"\x27]|`(?![^`]*\$\{))"),
    (("py",), r"@pytest\.mark\.(skip|skipif|xfail)\b|\bpytest\.(skip|xfail)\s*\(|@unittest\.(skip|skipIf|skipUnless|expectedFailure)\b|\bself\.skipTest\s*\(",
     r"^\s*(async\s+)?def\s+test[A-Za-z0-9_]*\s*\("),
    (("go",), r"\bt\.(Skip|Skipf|SkipNow)\s*\(", r"^func\s+Test([A-Z0-9_][A-Za-z0-9_]*)?\s*\("),
]
CASE = re.compile(r"^t_[a-z0-9]+\(\) \{")
HOLLOWFILES = re.compile(r"\.test\.[cm]?[jt]sx?\Z")
HOOK = re.compile(r"^[ \t]*((it|test|describe|suite)([.](only|skip|todo|concurrent|each|failing|sequential))*|before|after|beforeEach|afterEach|beforeAll|afterAll)[ \t]*\(")
NAMED = ("it", "test", "it.only", "test.only", "it.concurrent", "test.concurrent")


def row(f):
    """The table's row of the file f by its ending, None for none."""
    m = re.search(r"\.([^./]+)\Z", f)
    x = m[1].lower() if m else ""
    return next((t for t in TABLE if x in t[0]), None)


def lines(text):
    """The records awk (and jq -R) reads of a text: its lines, a last newline ending the last."""
    ls = text.split("\n")
    if ls[-1] == "":
        ls.pop()
    return ls


def raw(main, p):
    """The file's bytes as latin-1 (awk's characters), None when it cannot be read."""
    try:
        with open(os.path.join(main, p), "rb") as fh:
            return fh.read().decode("latin-1")
    except OSError:
        return None


def utf8(s):
    return s.encode("latin-1").decode("utf-8", "replace")


class Quotes:
    """CASESCAN's opener() (lib/casescan.awk, by shscan(), lib/shscan.awk): the quotes a line leaves open (QS, QT) and the end word of a heredoc it opens."""

    def __init__(self):
        self.qs, self.qt, self.dash = ["N"], 0, False

    def inq(self):
        return any(q != "P" for q in self.qs[1:self.qt + 1])

    def push(self, q):
        self.qt += 1
        self.qs[self.qt:self.qt + 1] = [q]

    def opener(self, s):
        if not self.inq():
            self.qt = 0
        self.qs[0] = "N"
        i, n = 0, len(s)
        while i < n:
            c, t = s[i], self.qs[self.qt]
            if t in ("S", "A", "D"):
                i = self.quoted(s, i, c, t)
            else:
                i, end = self.plain(s, i, c)
                if end is not None:
                    return end
            i += 1
        return ""

    def quoted(self, s, i, c, t):
        """One character c at i inside a quote of kind t (S, A or D): the position of the last character it reads."""
        if t == "S":
            if c == "'":
                self.qt -= 1
        elif c == "\\":
            i += 1
        elif c == ("'" if t == "A" else '"'):
            self.qt -= 1
        elif t == "D" and s[i:i + 2] == "$(":
            self.push("P")
            i += 1
        return i

    def plain(self, s, i, c):
        """One character c at i outside quotes: (the position of the last character it reads, the line's result:
        "" at a comment, a heredoc's end word, None to read on)."""
        if c == "\\":
            i += 1
        elif s[i:i + 2] == "$'":
            self.push("A")
            i += 1
        elif c in "'\"(":
            self.push({"'": "S", '"': "D", "(": "P"}[c])
        elif c == ")":
            self.qt -= self.qt > 0
        elif c == "#" and (i == 0 or s[i - 1] in " \t;|&("):
            return i, ""
        elif s[i:i + 3] == "<<<":
            i += 2
        elif s[i:i + 2] == "<<" and s[:i].count("((") <= s[:i].count("))") \
                and (m := re.match(r"<<-?[ \t]*[\"'\\]?[A-Za-z_][A-Za-z_0-9.-]*[\"']?", s[i:])):
            # As shscan() (lib/shscan.awk): a << inside an open (( is a shift, and the word may hold . and -.
            h = m[0]
            self.dash = h.startswith("<<-")
            self.qt = 0
            return i, re.sub(r"[\"']$", "", re.sub(r"^<<-?[ \t]*[\"'\\]?", "", h))
        return i, None


def casescan(text):
    """CASESCAN: the `t_<case>() {` cases of a shell file, outside its heredocs."""
    q, end, out = Quotes(), "", []
    for y in lines(text):
        if end != "":
            if (re.sub(r"^\t+", "", y) if q.dash else y) == end:
                end = ""
            continue
        if CASE.match(y):
            out.append(re.sub(r"\(.*", "", y[2:], flags=re.DOTALL))
            q.qt = 0
        end = q.opener(y)
    return out


def tablecases(text, t):
    """TABLECASES of one file by its row t: the names of its cases; JqError where its jq stops."""
    out = []
    for l in lines(text):
        m = rx(t[2]).search(l)
        if m is None:
            continue
        head, rest = l[:m.end()], l[m.end():]
        # A name right after the quote the case pattern ends in, or else in double quotes after it.
        if ((head[-1:] in ("\"", "'", "`") and (q := re.match(r"^(?P<n>(\\.|[^\\" + head[-1] + "])*)", rest)))
                or (q := re.match(r"^\s*\"(?P<n>(\\.|[^\\\"])*)", rest))):
            n = q["n"]
        else:
            w = re.findall(r"[A-Za-z0-9_]+", head)
            n = w[-1] if w else None
        if n is None:
            raise JqError("null (null) cannot be matched, as it is not a string")
        out.append(gsub(n, r"\\(?<c>.)", lambda d: d["c"]))
    return out


def cases(f, tf, cache=None):
    """Keep both scans per blob. TABLECASES is all or none across the current set of files."""
    out = {} if cache is None else cache
    for p in tf:
        shell, table, failed = None, None, False
        t = raw(f.main, p)
        if t is not None and any(CASE.match(y) for y in lines(t)):
            got = unique(casescan(t))
            if got:
                shell = [utf8(x) for x in got]
        if not p.endswith((".sh", ".bash")):
            try:
                with open(os.path.join(f.main, p), encoding="utf-8", errors="replace") as fh:
                    text = fh.read()
                kind = row(p)
                if kind is not None and text:
                    table = unique(tablecases(text, kind))
            except (OSError, JqError):
                failed = True
        out[p] = [shell, table, failed]
    failed = any(bad for _, _, bad in out.values())
    return {p: shell if failed or table is None else table for p, (shell, table, _) in out.items()
            if shell is not None or (not failed and table is not None)}


def hcount(s):
    """HOLLOW_AWK's counts on a line: (expect calls, assert calls, toBeDefined or toBeTruthy calls)."""
    return (len(re.findall(r"(^|[^A-Za-z0-9_$])expect[ \t]*\(", s)), len(re.findall(r"(^|[^A-Za-z0-9_$])assert", s)),
            len(re.findall(r"\.toBe(Defined|Truthy)[ \t]*\(", s)))


def hflush(found, name, e, a, d):
    """HOLLOW_AWK's flush(): the case just read, when it is hollow."""
    if name != "" and e + a == 0:
        found.append((name, "no-assert"))
    elif name != "" and a == 0 and d >= e:
        found.append((name, "defined-only"))


def hollow(f, tf):
    """testhollow(): each JavaScript or TypeScript test file's hollow cases, [{case, kind, reason}]."""
    fs = [p for p in tf if HOLLOWFILES.search(p) and os.path.isfile(os.path.join(f.main, p))]
    out = {p: [] for p in fs}
    for p in fs:
        name, e, a, d = "", 0, 0, 0
        found = []
        for y in lines(raw(f.main, p) or ""):
            m = HOOK.match(y)
            if m:
                hflush(found, name, e, a, d)
                name, e, a, d = "", 0, 0, 0
                w = re.sub(r"[ \t]*\($", "", m[0].lstrip(" \t"))
                rest = y[m.end():].lstrip(" \t")
                q = rest[:1]
                if w in NAMED and q in ("'", '"', "`"):
                    i = rest[1:].find(q) + 1
                    if i > 1:
                        name = rest[1:i].replace("\t", " ")
                        e, a, d = hcount(rest[i + 1:])
                continue
            if name != "":
                x = hcount(y)
                e, a, d = e + x[0], a + x[1], d + x[2]
        hflush(found, name, e, a, d)
        for n, k in found:
            out[p].append({"case": utf8(n), "kind": k, "reason": "no expect or assert call" if k == "no-assert"
                           else "its only assertions are toBeDefined or toBeTruthy"})
    return out


def testrunner(cmd, folder):
    """testrunner(): `<mode> <runner>` of a test command (args, runner, or named with the word it names); None for a
    runner it does not know."""
    s = cmd
    m = re.fullmatch(r"(npm|yarn|pnpm|bun)\s+(run\s+)?([A-Za-z0-9:_-]+)\s*", cmd)
    if m:
        v = readjson(os.path.join(folder, "package.json"))
        sc = v.get("scripts") if isinstance(v, dict) else None
        s = (sc.get(m[3]) if isinstance(sc, dict) else None) if isinstance(v, dict) else None
        if not isinstance(s, str):
            return None
        s = s.rstrip("\n")
    m = re.search(r"(^|[;&|\s])(node(\s+-\S+)*\s+--test|vitest|jest|mocha|pytest|rspec)(\s|\Z)", s)
    if m:
        r = "node --test" if m[2].startswith("node") else m[2]
        s = s[s.find(m[0]) + len(m[0]):]
        for w in re.split(r"[;&|)]", s, maxsplit=1)[0].split():
            w = re.sub("[\"']", "", w)
            if w.startswith("-") or (r == "vitest" and w in ("run", "watch", "related")):
                continue
            if re.search(r"[*?/]", w) or os.path.exists(os.path.join(folder, w)):
                return f"named {r} {w}"
        return f"args {r}"
    m = re.search(r"(^|[;&|\s])(go\s+test|cargo\s+test)(\s|\Z)", s)
    return f"runner {m[2]}" if m else None


def loaderr(f, p):
    """Why loading the file p fails (its location line and error line, cut to 300), "" when it loads."""
    cmd = None
    if p.endswith((".sh", ".bash")):
        cmd, no = ["bash", "-n", p], "bash -n failed"
    elif p.endswith((".js", ".mjs", ".cjs")):
        if shutil.which("node"):
            cmd, no = ["node", "--check", p], "node --check failed"
    elif p.endswith(".py"):
        cmd = ["python3", "-c", ('import ast, sys\ntry: ast.parse(open(sys.argv[1], "rb").read(), sys.argv[1])\n'
                                 'except SyntaxError as x: print(f"{sys.argv[1]}: line {x.lineno}: {x.msg}"); sys.exit(1)'), p]
        no = "python3 could not parse it"
    if cmd is None:
        return ""
    try:
        r = subprocess.run(cmd, cwd=f.main, stdin=subprocess.DEVNULL, capture_output=True, timeout=120, check=False)
        e, rc = (r.stdout + r.stderr).decode("utf-8", "replace").rstrip("\n"), r.returncode
    except (OSError, subprocess.TimeoutExpired):
        e, rc = "", 1
    if rc != 0 and e == "":
        e = no
    e = e.replace(f.main + "/", "")
    l1 = e.split("\n")[0]
    le = next((y for y in e.split("\n") if re.search("error", y, re.IGNORECASE)), "")
    if le and le != l1:
        l1 += " " + le
    return l1[:300]


def skipmarks(f, p):
    t = row(p)
    if t is None:
        return ""
    try:
        with open(os.path.join(f.main, p), encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        return ""
    ms = [re.sub(r"^[\s{,]+|[\s(:]+$", "", m[0]) for y in text.split("\n") for m in rx(t[1]).finditer(y)]
    return ", ".join(unique([m for m in ms if "only" not in m]))


def blob(f, p):
    return (git(f, "hash-object", "--", p) or "").strip()


def loadwhy(f, p, ld):
    """neverwhy()'s load and skip checks of a file p its patterns match: ({kind, reason} or None, whether ld, the load
    errors by content, got a new entry)."""
    bl, new = blob(f, p), False
    if bl and ld.get(bl) is not None and ld.get(bl) is not False:
        e = tostring(ld[bl]).rstrip("\n")
    else:
        e = loaderr(f, p)
        if bl:
            ld[bl], new = e, True
    if e:
        return {"kind": "load", "reason": f"loading it fails: {e}"}, new
    sk = skipmarks(f, p)
    return ({"kind": "skipped", "reason": f"it is skipped: {sk}"} if sk else None), new


def neverwhy(f, fs, acts):
    """neverwhy(): why each file of fs with no run on record never ran, {file: {kind, reason}}; acts the test actions'
    folder, whose neverloads keeps the load errors by each file's content."""
    if not fs:
        return {}
    cmd = f.text("test.command")
    rn = testrunner(cmd, f.main) or ""
    w = rn.rsplit(" ", 1)[-1] if rn.startswith("named ") else ""
    tr = tracked(f)
    pat = set(testpaths(f, fs, testpaths(f, runnerfiles(f, tr))))
    nl = os.path.join(acts, "neverloads")
    v = readjson(nl)
    ld, new, out = (v if isinstance(v, dict) else {}), False, {}
    for p in fs:
        if not os.path.isfile(os.path.join(f.main, p)):
            continue
        x = None
        if p not in pat:
            x = {"kind": "patterns", "reason": "the pack's tests.patterns do not match it"}
        elif w and not (p == w or (re.search(r"[*?[]", w) and fnmatch.fnmatchcase(p, w))
                        or (os.path.isdir(os.path.join(f.main, w)) and p.startswith(w.removesuffix("/") + "/"))):
            x = {"kind": "patterns", "reason": f"the test command ({cmd}) runs {w}, which does not match it"}
        else:
            x, kept = loadwhy(f, p, ld)
            new = new or kept
        if x is not None:
            out[p] = x
    if new:
        try:
            os.makedirs(acts, exist_ok=True)
            writeatomic(nl, enc(ld) + "\n")
        except OSError:
            pass
    return out


def plainfile(main, p):
    """proxy()'s test of a file p: a file, with no link on its path under main."""
    at = main
    for x in p.split("/"):
        at = os.path.join(at, x)
        if os.path.islink(at):
            return False
    return os.path.isfile(at)


def proxy(f, tf):
    """testproxy(): each test file's lines that start another test file or the suite runner (runs) or poll a real
    process (polls), [{line, kind, text, why}]; None when the pack cannot be read."""
    fs = [p for p in tf if plainfile(f.main, p)]
    if not fs:
        return {}
    try:
        for k in ("test.command", "test.full", "test.pollHelpers"):
            f.get(k)
    except PackError:
        return None
    try:
        pol = loads(f.text("test.pollHelpers"))
    except ValueError:
        pol = []
    pols = "\n".join(x for x in (pol if isinstance(pol, list) else pol.values() if isinstance(pol, dict) else []) if isinstance(x, str))
    runs = f"{f.text('test.command')}\n{f.text('test.full')}\nconveyor/conveyor.test.sh\n.conveyor/test-full.sh"
    pr = Proxy(runs.split("\n"), pols.split("\n") if pols else [])
    out = {p: [] for p in fs}
    for p in fs:
        for n, k, t, why in pr.scan(raw(f.main, p) or ""):
            out[p].append({"line": n, "kind": k, "text": utf8(t), "why": utf8(why) if why != "" else None})
    return out
