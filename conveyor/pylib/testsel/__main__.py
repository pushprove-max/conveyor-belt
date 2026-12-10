# SPDX-License-Identifier: Apache-2.0
"""python3 -S -m pylib.testsel <select | rerun | cov | narrow | readers | move>, run in conveyor/, one JSON request object on
stdin.

select prints the <worktree>.testlist object (lib/cardlist.sh listcmd(), listown()): its mode, files, by, age,
reasons, left, why, cases, notTests, noCase and sharedRead; why's sentences are lib/prompts.sh's texts, read from
there. Its request:
  worktree: the card's worktree (a test file is one only while it is there);
  changes: [[status, file]] of the staged change; fs: testsel()'s narrow list; by: {by, age}, used only with no own; own: the card's own
  test files (owntests()); owncases: {file: [case]}, the cases the change adds or changes of each own file
  (owncases(); a file it names none of runs whole); nocase: NOCASEOFF; also: ALSOADD's lines, [file] or [file,
  case], test files alone (nocaseask()); suiteRunners; testRunners: TESTRUNNERS; cardFiles; cardLinked
  (CARDLINKED); failed: the test files that failed most recently, newest first; selected: the changed-tests
  command's list, or null; narrowed: its capnarrow;
  coverage: {map: <coverage.jsonl>, files: [{file, fns, ranges: {fn: [s, e]}, hunks: [[start, count]], main:
  [[old start, old count, new start, new count, changes code]], guards: {line: [line]}}]}: the files the map
  selects go after selected, and the list is narrowed; a file it selects only by cases runs those cases;
  links: <.conveyor/test-links.json>; passes: <$TESTCACHE>;
  testlines: <$TESTLINES>; hunks: <ranlines.jq's $d>; whole: cachewhole(); tests: of the changes' files, the passes'
  test files and the links' keys, the project's test files (testpaths(): lib/testlines.sh cachetests(), a list the
  request must hold); shared: the test map's shared files;
  sources: the test map's sources; testPaths: the changed files that are test files; mainChanged: the files main
  changed since the list was tested (MAINFROM).
rerun prints the list for a run again (rerunsince()): its request names rerun: <worktree>.rerun, change, head,
tree, and the Facts of rerun.py by their names, with passes, testlines, hunks, whole and tests as above; exit 1 or 2 as
rerunsince() fails, its why on stderr. lib/testlist.sh rerunsince() runs it.
cov prints covof's math of one changed shell file (cov(), below; .conveyor/test-changed.sh covpy runs it): its request
names map, file, fns (the functions the map stands on), old (the changed functions TXFROM has) with their sums there,
and ranges, hunks, main and guards as a coverage file of select's.
narrow prints the narrowing decisions of .conveyor/test-changed.sh (narrow(), below; its narrowpy runs it): which
linked engine case files run whole, cnarrow, and the runner cases of a file main changed.
readers prints readersin()'s math (readers(), below; lib/testlist.sh readersin() runs it): the test files whose last
pass read a changed file that the list adds, those on it that run whole, the changed files most tests read, and from,
the first changed file each added one read.
move prints, a line for each row of the file its request names as rows (`<test>\t<source>\t<blob>\t<lines>\t<gaps>`),
the row's `<lines>\t<gaps>` moved by the hunks of the file it names as hunks (ranlines.jq's $d of each source and
blob against the new blob: readers.py moved_lines()), or an empty line for a row with no hunks on record, which stays as it is
(lib/testlines.sh linesmove() runs it).
A request or file of a shape it does not know: exit 3, naming the line.
"""
import json
import os
import re
import shlex
import sys

from . import readers as rd
from . import rerun as rr
from . import select as sl
from .readers import Refused

PROMPTS = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "lib",
                       "prompts.sh")
NOTE = ("NONELINKED", "LINKED", "SELLINKED", "SELCAPPED", "LINKKEPT", "READLINKED", "OWNCASES", "OWNWHOLE", "MAPOWN",
        "MAPLEFT", "MAPREAD", "ALSONAMED", "ALSOCHOSE", "READCHOSE", "SHAREDREAD", "RUNNERFIX")
SETS = re.compile(f"({'|'.join(NOTE)})='")


def _text(path: str | None) -> str:
    if not path or not os.path.isfile(path):
        return ""
    with open(path, encoding="utf-8") as f:
        return f.read()


def texts(text: str, name: str) -> dict[str, str]:
    """The note's texts (NOTE) of lib/prompts.sh: each line that sets one is shell words, NAME='...' a word."""
    out: dict[str, str] = {}
    for n, line in enumerate(text.split("\n"), 1):
        if not SETS.match(line):
            continue
        try:
            words = shlex.split(line)
        except ValueError:
            raise Refused(f"{name} line {n}: no line of shell words") from None
        for w in words:
            k, sep, v = w.partition("=")
            if not sep or k not in NOTE:
                raise Refused(f"{name} line {n}: {w[:40]} is no text of the note")
            out.setdefault(k, v)
    if missing := [k for k in NOTE if k not in out]:
        raise Refused(f"{name}: no line sets {missing[0]}")
    return out


def _put(t: str, *kv) -> str:
    """bash ${t/<k>/v}, each in turn: the first <k> of t is v."""
    for i in range(0, len(kv), 2):
        t = t.replace(f"<{kv[i]}>", str(kv[i + 1]), 1)
    return t


def _s(n: int) -> str:
    return "" if n == 1 else "s"


def _readers(req: dict):
    last = rd.passes(_text(req.get("passes")), "testpasses.tsv")
    rec = rd.testlines(_text(req.get("testlines")), "testlines.tsv") or None
    hs = rd.hunks(_text(req.get("hunks")), "the ranlines hunks")
    whole = int(req.get("whole", 50))
    tests = set(_strs(req.get("tests"), "tests"))
    return last, whole, lambda ch, ls=last: set(rd.readers(ch, ls, whole, tests, rec, hs)), tests


def _lines(rows: sl.Rows, c: dict) -> tuple[dict[str, dict], list[str]]:
    """covlines of one file (c: {file, ranges, hunks, main, guards}, as select's coverage files): ({fn: {u, b}}, the
    units that ran its changed lines; the functions whose changed lines stand at the map's commit: COVSAME)."""
    q = {}
    for fn, (s, e) in c.get("ranges", {}).items():
        lines = sl.changed_lines([tuple(h) for h in c.get("hunks", [])], s, e)
        at = sl.lines_at([tuple(h) for h in c.get("main", [])], s, e, lines) if lines else None
        if at:
            q[fn] = {"lo": at[0], "hi": at[1], "lines": at[2]}
    return sl.line_units(rows, c["file"], q, c.get("guards", {})), list(q)


def cov(req: dict) -> dict:
    """covof's math of one changed file (.conveyor/test-changed.sh covpy): covlines (_lines) on the request's file,
    then the map's units of its functions (fns) or of their changed lines, and the drift of those TXFROM has (old,
    with their sums there). Each unit is [function, test file, case], the function that selected it first. held false
    names why the map cannot stand for the change (NotHeld), with no units."""
    rows = sl.read_map(_text(req.get("map")), "coverage.jsonl")
    lu, same = _lines(rows, req)
    out = {"lines": sorted(lu), "branch": sorted(k for k, v in lu.items() if v["b"]), "same": same}
    try:
        got = sl.cov_units(rows, req["file"], req.get("fns", []), {k: v["u"] for k, v in lu.items()})
    except sl.NotHeld as e:
        return out | {"held": False, "why": str(e)}
    stale = sl.cov_stale(rows, req["file"], req.get("old", []), req.get("sums", {}), same)
    return out | {"held": True, "units": [list(p) for p in got], "stale": stale}


def _strs(v, name: str) -> list[str]:
    if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
        raise Refused(f"the request: {name} is no list of strings")
    return v


def narrow(req: dict) -> dict:
    """The narrowing decisions of .conveyor/test-changed.sh (narrowpy), each of the request's keys answered:
    linked ({map, files: {file: {by, cases}}, picked}): whole, the linked engine case files that run whole (pickend);
    cnarrow ({covsel, areawhole, runner, cases}): cnarrow, a bool; fresh ({cases, full}): cases, those of a file main
    changed that run, null when none (freshen)."""
    out: dict = {}
    if (lk := req.get("linked")) is not None:
        fs = lk["files"]
        if not isinstance(fs, dict):
            raise Refused("the request: linked files is no object")
        for t, v in fs.items():
            _strs(v["by"], f"the files that link {t}")
            if v["cases"] is not None:
                _strs(v["cases"], f"the cases of {t}")
        out["whole"] = sl.linked_whole(fs, _strs(lk["picked"], "picked"),
                                       lambda: sl.runner_cases(sl.read_map(_text(lk.get("map")), "coverage.jsonl")))
    if (c := req.get("cnarrow")) is not None:
        if not all(isinstance(c[k], bool) for k in ("covsel", "areawhole", "runner")):
            raise Refused("the request: cnarrow's covsel, areawhole and runner are no bools")
        out["cnarrow"] = sl.case_narrow(c["covsel"], c["areawhole"], c["runner"], _strs(c["cases"], "cnarrow cases"))
    if (f := req.get("fresh")) is not None:
        out["cases"] = sl.fresh_cases(_strs(f["cases"], "fresh cases"), _strs(f["full"], "fresh full"))
    return out


def _coverage(req: dict, exists) -> list[tuple[str, str]] | None:
    """The (test file, case) pairs the coverage map selects for the change (case "": the whole file), None when it
    holds none of its files (NotHeld)."""
    cov = req.get("coverage")
    if not cov:
        return None
    rows, out = sl.read_map(_text(cov.get("map")), "coverage.jsonl"), []
    for c in cov.get("files", []):
        f = c["file"]
        lov = {k: v["u"] for k, v in _lines(rows, c)[0].items()}
        try:
            got = [(t, k) for _, t, k in sl.cov_units(rows, f, c["fns"], lov)]
        except sl.NotHeld as e:
            print(f"testsel: {f}: the coverage map does not hold it: {e}", file=sys.stderr)
            return None
        if not all(exists(t) for t, _ in got):
            return None
        out += [p for p in got if p not in out]
    return out


def _also(req: dict) -> list[tuple[str, str]]:
    """ALSOADD's lines, (file, case "" for the whole file); a line of another shape is refused, named."""
    out = []
    for i, a in enumerate(req.get("also") or [], 1):
        if not (isinstance(a, list) and 1 <= len(a) <= 2 and all(isinstance(x, str) and x for x in a)):
            raise Refused(f"the request's also line {i}: no [file] or [file, case]")
        out.append((a[0], a[1] if len(a) == 2 else ""))
    return list(dict.fromkeys(out))


def _first_sources(changes, shared, last, add, readers_of) -> dict[str, str]:
    """Each file of <add> with the first change of <changes> (less those <shared> names, in order) whose readers hold
    it, read from the passes (<last>) of the <add> files alone. Bug: listreasons() scanned the whole pass cache again
    (cachereaders()) for each changed line. readers() gives it as from, _reasons() as reader:<src>."""
    out: dict[str, str] = {}
    left = {f: last[f] for f in add if f in last}
    for c in rd.less_shared(changes, shared):
        if not left:
            break
        for f in sorted(readers_of([c], left)):
            out[f] = c[1]
            del left[f]
    return out


def _reasons(req, fs, pairs, add, also, readers_of, last):
    """listreasons(): own, link:<key>, reader:<src> (_first_sources()), also, else cov:<src>."""
    ch = [p for _, p in req.get("changes", [])]
    own, src, tests = set(req.get("own", [])), req.get("sources", {}), set(req.get("testPaths", []))
    lk: dict[str, str] = {}
    for x, p in pairs:
        lk.setdefault(x.split("#")[0], "link:" + p)
    tc = _first_sources([(s, p) for s, p in req.get("changes", [])], req.get("shared", []), last, add, readers_of)
    out = {}
    for f in fs:
        if f in own:
            out[f] = "own"
        elif f in lk:
            out[f] = lk[f]
        elif f in add:
            out[f] = "reader:" + tc.get(f, ch[0] if ch else "")
        elif f in also:
            out[f] = "also"
        else:
            cs = [c for c in ch if f in (src.get(c) or [])] + [c for c in ch if c not in tests] + ch
            out[f] = "cov:" + (cs[0] if cs else "")
    return out


def _readers_in(changes, shared, last, readers_of, exists, nocase, fs, case_files) -> dict | None:
    """readersin()'s math: readers, the test files whose last pass read a file of <changes> less those most tests read
    (<shared>, the test map's); of them, each still there and not in <nocase>: add, those not on the list (<fs>);
    whole, those on it with only some of their cases (<case_files>), which run whole; and shared, the changed files
    <shared> names. None when there are no passes or no changes; read false when each change is a shared file:
    readersin() adds nothing."""
    if not (last and changes):
        return None
    ps = set(shared)
    sh = sorted({p for _, p in changes if p in ps})
    ch = rd.less_shared(changes, sh)
    if not ch:
        return {"readers": [], "shared": sh, "add": [], "whole": [], "read": False}
    rs, add, whole, fs, case_files = sorted(readers_of(ch)), [], [], set(fs), set(case_files)
    for f in rs:
        if not exists(f) or f in nocase:
            continue
        if f in fs:
            if f in case_files:
                whole.append(f)
            continue
        add.append(f)
    return {"readers": rs, "shared": sh, "add": add, "whole": whole, "read": True}


def readers(req: dict) -> dict:
    """readersin() (lib/testlist.sh): _readers_in() of the request's changes ([[status, file]]), shared, fs, cases
    (the files on the list with only some cases), nocase, with passes, testlines, hunks, whole and tests as select's, and
    worktree, where a test file is one only while it is there. read false: it adds nothing (readersin() returns)."""
    last, _, readers_of, _ = _readers(req)
    changes = [(s, p) for s, p in req.get("changes", [])]

    def exists(p):
        return os.path.isfile(os.path.join(req["worktree"], p))
    got = _readers_in(changes, _strs(req.get("shared", []), "shared"), last, readers_of, exists,
                      set(_strs(req.get("nocase", []), "nocase")), _strs(req.get("fs", []), "fs"),
                      _strs(req.get("cases", []), "cases"))
    if not got:
        return {"readers": [], "shared": [], "add": [], "whole": [], "read": False, "from": {}}
    # from: listreasons()' reader:<src> of each file of add (lib/cardlist.sh).
    got["from"] = _first_sources(changes, got["shared"], last, got["add"], readers_of)
    return got


class _List:
    """listcmd()'s list as it is made: fs, TEST_CASES (cases), CAPNOTE (note) and the counts the note reads."""

    def __init__(self, req: dict, exists):
        self.req, self.exists, self.tx = req, exists, texts(_text(PROMPTS), "lib/prompts.sh")
        self.changes = [(s, p) for s, p in req.get("changes", [])]
        self.own = list(dict.fromkeys(req.get("own", [])))
        self.nocase = sorted(set(req.get("nocase", [])) - set(self.own))
        self.n, self.failed = int(req.get("cardFiles", 50)), req.get("failed", [])
        self.cl = int(req.get("cardLinked", 5))
        self.fs: list[str] = []
        self.cases: list[tuple[str, str]] = []
        self.linkcases: list[tuple[str, str]] = []
        self.note, self.capd, self.ma = "", 0, []
        self.radd: list[str] = []  # READADD, READOUT, READLINKS
        self.rout: list[str] = []
        self.rlinks = 0
        self.readcap, self.readwhole, self.shared = "", False, []

    def case_files(self) -> set[str]:
        return {f for f, _ in self.cases}

    def whole(self, f: str):
        self.cases = [x for x in self.cases if x[0] != f]

    def readers_in(self, readers_of, last: dict, lk: list[str]):
        """readersin(), readcap()."""
        got = _readers_in(self.changes, self.req.get("shared", []), last, readers_of, self.exists, self.nocase,
                          self.fs, self.case_files())
        if got is None:
            return
        self.shared, rs = got["shared"], got["add"]
        for f in got["whole"]:
            self.whole(f)
            self.readwhole = True
        r = sl.read_cap(rs, self.req.get("suiteRunners", []), self.n, self.failed, lk)
        self.radd, self.rout, self.rlinks = list(r["add"]), list(r["out"]), int(r["links"])
        self.fs += self.radd
        if self.rout:
            self.readcap = _put(self.tx["READCHOSE"], "all", r["all"], "k", len(self.radd))

    def link_cases_in(self, link_cases: list[tuple[str, str]]):
        """linkcasesin()."""
        for f, c in link_cases:
            if f not in self.fs:
                self.fs.append(f)
            elif f not in self.case_files():
                continue
            if (f, c) not in self.cases:
                self.cases.append((f, c))
                self.linkcases.append((f, c))

    def sentence(self, t: str):
        """capsentence()."""
        self.note = t if not self.note else f"{self.note} {t}" if self.note.endswith(".") else f"{self.note}. {t}"

    def left(self, *more: list[str]) -> int:
        """leftout()."""
        return len({f for x in (self.ma, *more) for f in x if f and f not in self.fs})


def _first(lst: _List, fs: list[str], sel, narrowed: bool, off: set[str]):
    """selfirst(), then testcap() at CARDLINKED, more for a narrowed list: (the capped list, the list, selfirst())."""
    s = sl.sel_first(fs, sel, narrowed, lst.own, off, lst.exists, lst.n, lst.failed)
    got = [f for f in s["files"] if f not in lst.own and f not in lst.nocase]
    mx = s["seln"] if s["selall"] and s["seln"] > lst.cl else lst.cl
    return sl.cap(got, mx, lst.failed, s["seln"]), got, s, mx


def _linked(lst: _List, narrow, sel, narrowed, off, live, link_cases, readers_of, last):
    """listcmd()'s list of a card with no test file of its own, and its note (LINKED and the sentences after it)."""
    lk = [f for f in narrow if f not in lst.nocase]
    lst.fs, got, s, _ = _first(lst, narrow, sel, narrowed, off)
    lst.ma, ln = got + s["out"], len(lst.fs)
    lst.capd = len(got) - ln + len(s["out"])
    selx = sum(f not in lk for f in s["out"])
    kept, by_case = 0, {f for f, _ in link_cases}
    for f in sl.change_links(live, lst.nocase):
        if f in lk and f not in lst.fs and f not in by_case:
            lst.fs.append(f)
            kept += 1
    lst.readers_in(readers_of, last, lk)
    lst.link_cases_in(link_cases)
    if not (lk and ln):
        return
    tx, k = lst.tx, s["seln"]
    lst.note = _put(tx["LINKED"], "n", len(lk) - lst.capd + selx, "all", len(lk))
    lst.note += _put(tx["SELLINKED"], "k", k if s["selall"] or k < lst.cl else lst.cl) if k else ""
    lst.note += _put(tx["SELCAPPED"], "k", len(s["out"]), "max", k) if s["out"] else ""
    lst.note += _put(tx["LINKKEPT"], "k", kept) if kept else ""
    lst.note += _put(tx["READLINKED"], "k", lst.rlinks) if lst.rlinks else ""


def _ownlist(lst: _List, narrow, sel, narrowed, off, live, link_cases, readers_of, last) -> dict:
    """listown(): the card's own files, their changed cases, the map's files past them; the note's counts."""
    linked = set(sl.change_links(live))
    fs, ms, mall, mmax = [f for f in narrow if f not in linked], [], 0, 0
    if fs:
        ms, got, s, mmax = _first(lst, fs, sel, narrowed, off)
        lst.ma, mall = got + s["out"], len(got) + len(s["out"])
        lst.capd = len(got) - len(ms) + len(s["out"])
    oc = lst.req.get("owncases") or {}
    lst.cases = [(f, c) for f in lst.own for c in dict.fromkeys(oc.get(f) or [])]
    nf = len(lst.case_files())
    nw = len(lst.own) - nf
    lst.fs = lst.own + ms
    by_case = {f for f, _ in link_cases}
    lk = [f for f in sl.change_links(live, lst.nocase) if f not in by_case]
    for f in lk:
        if f in lst.fs:
            lst.whole(f)
        else:
            lst.fs.append(f)
    lst.link_cases_in(link_cases)
    lst.readers_in(readers_of, last, lk)
    mran = len(ms) + sum(f in lst.ma for f in lst.radd)
    mine = [x for x in lst.cases if x not in lst.linkcases]
    if lk or lst.radd or lst.readwhole:
        nf = len({f for f, _ in mine})
        nw = len(lst.fs) - len(lst.case_files()) - mran
    if nf:
        lst.note = _put(lst.tx["OWNCASES"], "n", len(mine), "s", _s(len(mine)), "m", nf, "s", _s(nf))
        lst.note += _put(lst.tx["OWNWHOLE"], "w", nw, "s", _s(nw)) if nw else ""
    return {"ms": ms, "mall": mall, "mmax": mmax, "mran": mran}


def select(req: dict) -> dict:
    def exists(p):
        return os.path.isfile(os.path.join(req["worktree"], p))
    lst = _List(req, exists)
    paths = [p for _, p in lst.changes]
    last, whole, readers_of, tests = _readers(req)
    links = json.loads(_text(req.get("links")) or "{}")
    if not isinstance(links, dict):
        raise Refused(".conveyor/test-links.json line 1: no JSON object")
    live = sl.links_to(sl.links_live(links, [f for f, i in last.items() if len(i) <= whole], tests), paths, exists,
                       lambda m: print(m, file=sys.stderr))
    alls = sl.links_to(links, paths, exists, lambda m: None)  # warned once, by the live links above
    off = set(sl.change_links(alls)) - set(sl.change_links(live)) - set(lst.nocase)
    runners = set(req.get("suiteRunners", []))
    narrow = [f for f in dict.fromkeys(x.removeprefix("./") for x in req.get("fs", [])) if f not in runners]
    cov = _coverage(req, exists)
    covf = list(dict.fromkeys(f for f, _ in cov or []))
    sel = None if req.get("selected") is None and cov is None else (req.get("selected") or []) + covf
    narrowed = bool(req.get("narrowed")) or cov is not None
    link_cases = sl.change_cases(live, lst.nocase)
    step = _ownlist if lst.own else _linked
    m = step(lst, narrow, sel, narrowed, off, live, link_cases, readers_of, last) or {}
    ml = sl.main_links(links, req.get("mainChanged", []), exists) if lst.fs else []
    lst.fs += [f for f in ml if f not in lst.nocase and f not in lst.fs]
    alsof, alsooff = _also_in(lst, _also(req))
    _mapnote(lst, m, lst.left() if lst.own else 0)  # after alsoin(): a file of ma it adds ran
    left = lst.left(alsooff, lst.rout)
    if alsof:
        c = _put(lst.tx["ALSONAMED"], "k", len(alsof), "s", _s(len(alsof)))
        c += _put(lst.tx["ALSOCHOSE"], "all", len(alsof) + len(alsooff), "max", len(alsof)) if alsooff else ""
        n = lst.note
        lst.note = f"the card ran {c}" if not n else f"{n} It also ran {c}." if n.endswith(".") else f"{n}, and {c}"
    if lst.readcap:
        lst.sentence(lst.readcap)
    if lst.shared:
        lst.sentence(_put(lst.tx["SHAREDREAD"], "files", ", ".join(lst.shared)))
    pairs = live + [(f, "main:" + c) for c in req.get("mainChanged", []) for f in ml if f in (links.get("main:" + c) or [])]
    rs = _reasons(req, lst.fs, pairs, lst.radd, set(alsof), readers_of, last) if lst.fs else {}
    whole_cov = {f for f, c in cov or [] if not c}
    # A file the map selects by its cases alone, and no other rule lists, runs those cases; so does one a link of the
    # change also lists (the map holds its cases: .conveyor/test-changed-lines.test.sh). A link of main's lists it whole.
    for f, c in cov or []:
        r = rs.get(f, "")
        if c and f not in whole_cov and (r.startswith("cov:") or r.startswith("link:") and f not in ml) and (f, c) not in lst.cases:
            lst.cases.append((f, c))
    rn = [p for p in paths if p in set(req.get("testRunners", []))]
    # listcmd(): a card with test files of its own is by own with no map age; only one with none takes testsel()'s by
    by = {"by": "own", "age": None} if lst.own else req.get("by") or {"by": "map", "age": None}
    return _shape(lst, by, rs, left, rn)


def _also_in(lst: _List, also: list[tuple[str, str]]) -> tuple[list[str], list[str]]:
    """alsoin(): (the files it adds, at most test.cardFiles; ALSOOFF, the rest), the cases of each all of whose lines
    name a case added to the list's."""
    cs = [f for f in sorted({f for f, _ in also}) if lst.exists(f) and f not in lst.fs and f not in lst.nocase]
    got = sl.cap(cs, lst.n, lst.failed) if cs else []
    lst.fs += got
    for f in got:
        ls = [x for x in also if x[0] == f]
        lst.cases += [x for x in ls if x not in lst.cases] if all(c for _, c in ls) else []
    return got, [f for f in cs if f not in got]


def _mapnote(lst: _List, m: dict, mleft: int):
    """listcmd()'s MAPOWN, MAPLEFT and MAPREAD of the map's files of a card with test files of its own."""
    if not m.get("ms"):
        return
    tx, k = lst.tx, m["mran"] - len(m["ms"])
    c = _put(tx["MAPOWN"], "k", len(m["ms"]), "s", _s(len(m["ms"])))
    c += _put(tx["MAPLEFT"], "left", mleft, "all", m["mall"], "max", m["mmax"]) if mleft else ""
    c += _put(tx["MAPREAD"], "k", k, "max", m["mmax"], "its", "its" if k == 1 else "their") if k else ""
    lst.note = f"{lst.note}, and {c}" if lst.note else f"the card ran {c}"


def _shape(lst: _List, by: dict, rs: dict, left: int, rn: list[str]) -> dict:
    """listcmd()'s .testlist object."""
    fs, tx = lst.fs, lst.tx
    out: dict = {"mode": "changed", "files": len(fs), "by": by.get("by")}
    out |= {"age": by["age"]} if by.get("age") is not None else {}
    out |= {"reasons": rs} if fs else {}
    if not fs:
        out["why"] = tx["NONELINKED"]
    elif left:
        out |= {"left": left, "why": lst.note}
    elif lst.capd or lst.readcap:
        out["why"] = lst.note
    out |= {"cases": [{"file": f, "case": c} for f, c in lst.cases], "why": lst.note} if lst.cases else {}
    out |= {"notTests": [{"file": f, "why": tx["RUNNERFIX"]} for f in rn]} if rn else {}
    out |= {"noCase": lst.nocase} if lst.nocase else {}
    return out | ({"sharedRead": lst.shared} | ({"why": lst.note} if fs else {}) if lst.shared else {})


def rerun(req: dict) -> tuple[int, str, str]:
    old = rr.read(_text(req.get("rerun")), req.get("rerun") or ".rerun")
    names = rr.Facts.__dataclass_fields__
    facts = rr.Facts(**{k: v for k, v in req.items() if k in names})
    if facts.status is not None:
        facts.status = [(s, p) for s, p in facts.status]
    _, _, readers_of, _ = _readers(req)
    rc, new, why, _ = rr.since(old, req.get("change", ""), req.get("head", ""), req.get("tree", ""), facts, readers_of)
    return rc, rr.write(new) if new else "", why


def move(req: dict) -> str:
    rows = rd._tsv(_text(req.get("rows")), "the rows to move", 5, "`<test file>\\t<source>\\t<blob>\\t<lines>\\t<gaps>`", 5)
    hs = rd.hunks(_text(req.get("hunks")), "the ranlines hunks")
    return "".join(("" if m is None else f"{m[0]}\t{m[1]}") + "\n" for m in rd.moved_lines([(t, s, b, ln, g) for t, s, b, ln, g in rows], hs))


def main(argv: list[str]) -> int:
    run = {"select": select, "cov": cov, "narrow": narrow, "readers": readers}
    if len(argv) != 1 or argv[0] not in (*run, "rerun", "move"):
        print("usage: python3 -S -m pylib.testsel <select | rerun | cov | narrow | readers | move> < request.json", file=sys.stderr)
        return 3
    try:
        req = json.load(sys.stdin)
        if not isinstance(req, dict):
            raise Refused("the request line 1: no JSON object")
        if argv[0] == "move":
            sys.stdout.write(move(req))
            return 0
        if argv[0] != "rerun":
            print(json.dumps(run[argv[0]](req), separators=(",", ":"), ensure_ascii=False))
            return 0
        rc, text, why = rerun(req)
    except (ValueError, KeyError, TypeError) as e:  # Refused and NotHeld are ValueErrors
        print(f"testsel: {e}", file=sys.stderr)
        return 3
    if rc:
        print(why, file=sys.stderr)
    sys.stdout.write(text)
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
