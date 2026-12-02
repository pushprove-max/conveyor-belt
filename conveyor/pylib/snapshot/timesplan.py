# SPDX-License-Identifier: Apache-2.0
"""health's timesPlan (timesadd(), lib/setup.sh): while the last card test runs recorded no test times, the plan of
Record test times: the runner's report the test command can give (reportguess()), the wrapper of its one test file
(cpuplan(), lib/testfiles.sh), the test script to wrap (timingscripts(), timinghint()), or any change of the command."""
import os
import re

from .facts import PackError, readjson, readtext

DOCS = re.compile(r"\.([Mm][Dd]|[Tt][Xx][Tt]|[Rr][Ss][Tt])$")
RUNNER = re.compile(r"(^|[;&|\s])(node(\s+-\S+)*\s+--test|vitest|jest|mocha|pytest|rspec|go\s+test|cargo\s+test)(\s|$)")


def rxq(s):
    return re.sub(r"([][\\.^$|?*+(){}])", r"\\\1", s)


def globrx(p):
    a = "^" if p.startswith("/") else "(^|/)"
    d = p.endswith("/")
    out = []
    for t in re.findall(r"\*\*/|\*\*|\*|\?|[^*?]+", p.removeprefix("/")):
        out.append({"**/": "([^/]*/)*", "**": "(/|[^/])*", "*": "[^/]*", "?": "[^/]"}.get(t) or rxq(t))
    return a + "".join(out) + ("" if d else "$")


def globsrx(ps):
    """TESTRX (names(), lib/prompts.sh): tests.patterns as one regular expression of a path."""
    return "(" + "|".join(globrx(p) for p in ps) + ")"


def istest(f, path):
    """testpaths with no runner list: a path tests.patterns matches that is no doc."""
    try:
        ps = f.get("tests.patterns") or []
    except PackError:
        return False
    return bool(path) and re.search(globsrx(ps), path) is not None and not DOCS.search(path)


def _cut(s):
    return re.split(r"[;&|)]", s, maxsplit=1)[0]


def _script(f, cmd):
    """(the command a package manager's script runs, the manager); (None, "") when the script is not in package.json."""
    m = re.match(r"^(npm|yarn|pnpm|bun)\s+(run\s+)?([A-Za-z0-9:_-]+)\s*$", cmd)
    if not m:
        return cmd, ""
    sc = (readjson(os.path.join(f.main, "package.json")) or {})
    sc = sc.get("scripts") if isinstance(sc, dict) else None
    s = sc.get(m[3]) if isinstance(sc, dict) else None
    return (s, m[1]) if isinstance(s, str) else (None, "")


def _args(s):
    """The options of a command's words up to its first ; & | or ): each option's values, each after a space."""
    ws = _cut(s).split()
    a = {}
    for i, x in enumerate(ws):
        x = re.sub("[\"']", "", x)
        v = re.sub("[\"']", "", ws[i + 1]) if i + 1 < len(ws) else ""
        if x.startswith("-") and "=" in x:
            k, _, val = x.partition("=")
            a[k] = a.get(k, "") + " " + val
        elif x.startswith("-") and not v.startswith("-"):
            a[x] = a.get(x, "") + " " + v
        else:
            a[x] = a.get(x, "") + " "
    return a


# Each runner's reader of its options a: (the report's path, its format, the options that ask for one).
def _node(a):
    p = fm = ""
    rp, rd = a.get("--test-reporter", "").split(), a.get("--test-reporter-destination", "").split()
    for i, x in enumerate(rp):
        dst = rd[i] if i < len(rd) else "stdout"
        if x == "junit" and not re.fullmatch("std(out|err)", dst):
            p, fm = dst, "junit"
    return p, fm, "--test-reporter=spec --test-reporter-destination=stdout --test-reporter=junit --test-reporter-destination=<file>"


def _vitest(a):
    p = fm = ""
    rep = f" {a.get('--reporter', '')} "
    if " json " in rep:
        p, fm = a.get("--outputFile.json") or a.get("--outputFile", ""), "jest-json"
    elif " junit " in rep:
        p, fm = a.get("--outputFile.junit") or a.get("--outputFile", ""), "junit"
    return p, fm, "--reporter=default --reporter=json --outputFile.json=<file>"


def _jest(a):
    p, fm = (a.get("--outputFile", ""), "jest-json") if "--json" in a else ("", "")
    return p, fm, "--json --outputFile=<file>"


def _mocha(a):
    p = fm = ""
    if " xunit " in f" {a.get('--reporter', '')}{a.get('-R', '')} ":
        q = a.get("--reporter-option") or a.get("--reporter-options", "")
        if "output=" in q:
            p, fm = q.rsplit("output=", 1)[1], "junit"
        else:
            p = q
    return p, fm, "--reporter xunit --reporter-option output=<file>"


def _pytest(a):
    p = a.get("--junitxml") or a.get("--junit-xml", "")
    return p, "junit" if p else "pytest-durations" if a.get("--durations") == " 0" else "", "--junitxml=<file>"


def _gotest(a):
    return "", "go-json" if "-json" in a else "go-text" if "-v" in a else "", ""


def _rspec(a):
    p = fm = ""
    if " json " in f" {a.get('--format', '')}{a.get('-f', '')} ":
        p, fm = a.get("--out") or a.get("-o", ""), "rspec-json"
    return p, fm, "--format progress --format json --out <file>"


READERS = {"node --test": _node, "vitest": _vitest, "jest": _jest, "mocha": _mocha, "pytest": _pytest, "go test": _gotest,
           "cargo test": lambda a: ("", "cargo", ""), "rspec": _rspec}


def _asked(r, a, s, pm, o):
    """The report a runner that gives none can be asked for: {format, args or env}; None when none can."""
    has = lambda *ks: any(k in a for k in ks)
    e, fm = None, ""
    if r == "node --test" and not has("--test-reporter"):
        fm, e = "junit", {"NODE_OPTIONS": o}
    elif r == "pytest" and not has("--junitxml", "--junit-xml"):
        fm, e = "junit", {"PYTEST_ADDOPTS": o}
    elif r == "rspec" and not has("--out", "-o"):
        fm, e = "rspec-json", {"SPEC_OPTS": o}
    elif r == "go test":
        fm, e = "go-text", {"GOFLAGS": "-v"}
    elif r == "mocha":
        fm, e = "mocha-times", {"NODE_OPTIONS": "--require <mochatimes>", "CONVEYOR_MOCHA_REPORT": "<file>"}
    elif r in ("vitest", "jest") and _cut(s) == s and not has("--json", "--reporter", "--outputFile", "--outputFile.json"):
        fm = "jest-json"
        o = f"-- {o}" if pm == "npm" else o
    if not fm:
        return None
    return {"runner": r, "format": fm, **({"args": o} if e is None else {"env": e})}


def reportguess(f, cmd):
    """reportguess(): the runner's report the test command gives or can be asked for; None when it names no runner."""
    s, pm = _script(f, cmd)
    m = None if s is None else RUNNER.search(s)
    if s is None or not m:
        return None
    r = m[2]
    r = "node --test" if r.startswith("node") else "go test" if r.startswith("go") else "cargo test" if r.startswith("cargo") else r
    w = s[s.index(m[0]) + len(m[0]):]
    s = f"{m[0]} {w}" if r == "node --test" else w
    a = _args(s)
    p, fm, o = READERS[r](a) if r in READERS else ("", "", "")
    p = p.removeprefix(" ")
    p = p.rsplit(" ", 1)[-1]
    p = p.removeprefix("./")
    if re.search(r"[$*?{]", p):
        fm = ""
    if not p and fm not in ("go-json", "go-text", "cargo", "pytest-durations"):
        fm = ""
    if not fm:
        asked = _asked(r, a, s, pm, o)
        if asked is not None:
            return asked
    if fm:
        return {"runner": r, "format": fm, **({"path": p} if p else {})}
    return {"runner": r, "option": o}


def bashq(s):
    """printf %q of a plain word: each character a shell reads as special after a backslash."""
    return "".join(c if re.match(r"[A-Za-z0-9_@%+=:,./-]", c) else "\\" + c for c in s) or "''"


def cputwrap(q, cmd):
    return ("conveyor_cputime() { local o r; o=$(mktemp); \"$CONVEYOR_TEST_TIME\" " + q + " -- " + cmd + " \"$@\" > \"$o\" 2>&1; "
            "r=$?; cat \"$o\"; grep '^TESTRUN sec' \"$o\" >> \"$CONVEYOR_TEST_LOG/cputime\"; rm -f \"$o\"; return $r; }; conveyor_cputime")


PLAIN = re.compile(r"[;&|<>$`\"'(){}\\\n]")


def cpuplan(f):
    cmd, lm, fc = f.text("test.command"), f.text("test.list"), f.text("test.fileCommand")
    no = ("No report option gives CPU time: a runner's report gives clock seconds only. The wrapper "
          "conveyor/tools/testtime.sh does not apply either:")
    how = "wrap each test file's run with it in your test script (conveyor/README.md, Test file times)."
    if "testtime.sh" in cmd or "CONVEYOR_TEST_TIME" in cmd:
        return {"why": "The test command already runs conveyor/tools/testtime.sh, and its runs give no CPU seconds for this "
                       "file: check that the wrapper names this file."}
    if lm and lm != "none":
        return {"why": f"{no} the test command is given the test files of each card's change (test.list {lm}), and one "
                       f"wrapper around it gives one time for all of them: {how}"}
    if PLAIN.search(cmd):
        return {"why": f"{no} the test command is not one plain command, so Conveyor cannot wrap it safely: {how}"}
    ps = [w for w in cmd.split() if not w.startswith("-") and os.path.exists(os.path.join(f.main, w))]
    if len(ps) != 1 or not os.path.isfile(os.path.join(f.main, ps[0])) or not istest(f, ps[0]):
        return {"why": f"{no} the test command runs more than one test file, or a folder or script, and one wrapper around "
                       f"it gives one time for all of them: {how}"}
    if fc and (PLAIN.search(fc) or "testtime.sh" in fc):
        return {"why": f"{no} test.fileCommand, which a card runs each test file with, is not one plain command, so "
                       f"Conveyor cannot wrap it safely: {how}"}
    out = {"file": ps[0], "was": cmd, "command": cputwrap(bashq(ps[0]), cmd)}
    if fc:
        out["fileCommand"] = cputwrap('"$CONVEYOR_TEST_FILE"', fc)
    return out


def timingscripts(f):
    out = []
    for w in f.text("test.command").split():
        w = _cut(re.sub("[\"']", "", w))
        if not w.endswith(".sh"):
            continue
        p = w if w.startswith("/") else os.path.join(f.main, w)
        t = readtext(p) if os.path.isfile(p) else None
        if t is not None and not re.search(r"TESTRUN sec|testtime\.sh", t):
            out.append(w)
    return out


def timinghint(f):
    out = []
    for w in timingscripts(f):
        out += [f"conveyor: the test command runs {w}, which prints no `TESTRUN sec` lines, so cards record no test times.",
                f"  If it runs the test files one by one, copy {f.code}/tools/testtime.sh into the project and wrap each file's run",
                "  with it, writing its line to the script's log in $CONVEYOR_TEST_LOG before the file's `-- ok|FAIL <file>` line:",
                "    ./testtime.sh \"$f\" -- <the file's command> > \"$out\" 2>&1; rc=$?; cat \"$out\"; grep '^TESTRUN sec' \"$out\" >> \"$CONVEYOR_TEST_LOG/<its log>\"",
                "  conveyor/README.md, Test file times, says more."]
    return "\n".join(out)


def timesplan(f):
    try:
        f.packread()
    except PackError:
        return None
    cmd, fmt = f.text("test.command"), f.text("test.report.format")
    if not cmd:
        return None
    if not fmt:
        r = reportguess(f, cmd)
        if isinstance(r, dict) and r.get("format"):
            return {"kind": "report", "report": r}
    p = cpuplan(f)
    if "file" in p:
        return {"kind": "wrap", **p}
    ts = timingscripts(f)
    if ts:
        return {"kind": "card", "file": ts[0], "title": f"Record test times: wrap each test file's run in {ts[0]}", "body": timinghint(f)}
    return {"kind": "any", "command": cmd, "title": "Record test times: change the test command so that it prints test times",
            "body": f"The test command `{cmd}` prints no `TESTRUN sec` lines, and Conveyor reads no report of its runner, so "
                    "cards record no test times. Change it so that each test file's run prints its `TESTRUN sec` line, or its "
                    "runner writes a report that Conveyor reads: the section \"Test file times\" in conveyor/README.md tells how."}


def timesadd(f, h):
    """health with timesPlan: the plan while untimed is not 0, else None."""
    p = None
    if (h.get("untimed") or 0) != 0:
        p = timesplan(f)
    return {**h, "timesPlan": p}
