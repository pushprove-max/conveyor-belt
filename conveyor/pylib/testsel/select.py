# SPDX-License-Identifier: Apache-2.0
"""The selection math of a card's tests, with no git and no shell: each function takes what the engine has read
(the coverage map, the links, the change's hunks) and gives what its shell twin gives.

  coverage map (.conveyor/test-changed.sh covof, covlines): read_map, cov_units, cov_stale, changed_lines, lines_at,
    line_units
  narrowing (.conveyor/test-changed.sh narrowpy: pickend, cnarrow, freshen): runner_cases, linked_whole,
    case_narrow, fresh_cases
  readers: readers.py
  links (.conveyor/test-links.json: lib/testlist.sh linkslive(), jq/linkslive.jq, linksto(), changelinks(),
    changecases(), mainlinks()): links_live, links_to, change_links, change_cases, main_links
  caps (test.cardFiles: lib/testrun.sh testcap(), lib/cardlist.sh readcap(), lib/testlist.sh selfirst()): cap,
    read_cap, sel_first

read_map refuses a line of a shape it does not know with Refused, which names the line; so does cov_units a line
whose numbers cannot be trusted (a number named twice, or one the map does not name). NotHeld
is covof()'s failure: the map lists no case for the change, and the rules after it pick.
"""
import json
import re
from collections.abc import Callable, Iterable

from .readers import Refused, eng, src

HUB = 50  # covlines: a changed line that more units ran is a hub line; the lines its condition guards stand for it
CASE = re.compile(r"[A-Za-z0-9_-]+")
RUNNER = "conveyor/conveyor.test.sh"  # the engine's runner: a unit of it is one engine case
Rows = list[tuple[int, dict]]


class NotHeld(ValueError):
    """The coverage map cannot stand for the change (covof() fails)."""


def _key(v) -> str:
    """jq's tostring of a unit or test file number: 3 and 3.0 are "3"."""
    if isinstance(v, float) and v.is_integer():
        return str(int(v))
    return v if isinstance(v, str) else json.dumps(v)


def read_map(text: str, name: str) -> Rows:
    """The coverage map (coverage.jsonl, .conveyor/coverage.sh): its objects with their line numbers."""
    out = []
    for n, line in enumerate(text.split("\n"), 1):
        if not line.strip():
            continue
        try:
            v = json.loads(line)
        except ValueError:
            raise Refused(f"{name} line {n}: no JSON") from None
        if not isinstance(v, dict):
            raise Refused(f"{name} line {n}: no JSON object")
        out.append((n, v))
    return out


def _numbers(rows: Rows) -> dict[str, tuple[str | None, str]]:
    """The map's units by number: (its test file's path, None for a number the map does not name; its case, "" for a
    whole file). Refused, naming the line, when a test file or unit number is named twice: two maps were merged."""
    paths: dict[str, str] = {}
    units: dict[str, tuple[str | None, str]] = {}
    for n, r in rows:
        if "testfile" in r and "path" in r:
            if _key(r["testfile"]) in paths:
                raise Refused(f"coverage.jsonl line {n}: test file number {_key(r['testfile'])} is named twice")
            paths[_key(r["testfile"])] = r["path"]
    for n, r in rows:
        if "unit" in r:
            if _key(r["unit"]) in units:
                raise Refused(f"coverage.jsonl line {n}: unit number {_key(r['unit'])} is named twice")
            c = r.get("case")
            units[_key(r["unit"])] = (paths.get(_key(r.get("testfile"))), "" if c in (None, False) else str(c))
    return units


def _units(n: int, r: dict) -> list[int]:
    """A row's units (none: []): a list of unit numbers, else Refused naming the line. Bug: a string's characters
    were read as unit numbers, so "7" selected unit 7 alone where the bash selector held no map."""
    u = r.get("units", [])
    if not isinstance(u, list) or not all(isinstance(x, int) and not isinstance(x, bool) for x in u):
        raise Refused(f"coverage.jsonl line {n}: the units of {r.get('fn')} are no list of unit numbers")
    return u


def _row_pairs(n: int, r: dict, us: Iterable, units: dict[str, tuple[str | None, str]]) -> list[tuple[str, str]]:
    """cov_units' lookup of one row (line <n>): the (test file, case) pair of each unit of <us>, in order; Refused,
    naming the line, when a unit is not in <units> (_numbers()) or names no test file of the map."""
    out: list[tuple[str, str]] = []
    for u in us:
        t = units.get(_key(u))
        if t is None or t[0] is None:
            raise Refused(f"coverage.jsonl line {n}: unit {_key(u)} of {r['fn']} names no test file of the map")
        out.append((t[0], t[1]))
    return out


def cov_units(rows: Rows, path: str, fns: Iterable[str], lov: dict | None = None) -> list[tuple[str, str, str]]:
    """covof's lookup: the (test file, case) pairs of the units the map lists for each function of <fns> in <path>,
    or of the units that ran its changed lines (<lov>: {fn: [unit]}), each once, in the map's order; case "" is a
    whole test file. Each pair comes after the function whose row selected it first, (function, test file, case): the
    reason covof writes (CONVEYOR_TEST_WHY). NotHeld when a function has no row with a unit, or none is selected;
    Refused, naming the line, when a number is named twice (_numbers()), a row names a unit, or a unit a test file,
    that the map does not name (_row_pairs()), or a row of <fns> has units of another shape (_units())."""
    fns, lov, units = list(fns), lov or {}, _numbers(rows)
    mine = [(n, r) for n, r in rows if r.get("file") == path and "sum" in r]
    for n, r in mine:
        if r.get("fn") in fns:
            _units(n, r)
    for fn in fns:
        if not any(r.get("fn") == fn and r.get("units") for _, r in mine):
            raise NotHeld(f"{path}: the map lists no case for {fn}")
    out: dict[tuple[str, str], str] = {}
    for n, r in mine:
        if r.get("fn") in fns:
            got = lov.get(r["fn"])
            for pair in _row_pairs(n, r, (r.get("units") or []) if got is None else got, units):
                out.setdefault(pair, r["fn"])
    if not out:
        raise NotHeld(f"{path}: the map lists no case for the change")
    return [(fn, t, c) for (t, c), fn in out.items()]


def cov_stale(rows: Rows, path: str, fns: Iterable[str], sums: dict[str, str], same: Iterable[str] = ()) -> list[str]:
    """Coverage drift (covof's COVSTALE): of <fns> (functions the old side has, <sums>: their sums there, sumsof),
    those whose row's sum is not their sum, less <same> (main changed only their comment lines: covlines)."""
    first: dict = {}
    for _, r in rows:
        if r.get("file") == path and "sum" in r:
            first.setdefault(r.get("fn"), r["sum"])
    same = set(same)
    return [f for f in fns if f in sums and f not in same and str(sums[f]) != str(first.get(f, ""))]


def runner_cases(rows: Rows) -> set[str]:
    """mapcases' COVCASES: the cases the map holds as units of the engine's runner (RUNNER)."""
    ns = {_key(r.get("testfile")) for _, r in rows if r.get("path") == RUNNER}
    return {r["case"] for _, r in rows if "unit" in r and isinstance(r.get("case"), str) and r["case"]
            and _key(r.get("testfile")) in ns}


def linked_whole(linked: dict[str, dict], picked: Iterable[str], held: Callable[[], set[str]]) -> list[str]:
    """pickend's linked engine case files ({file: {by: [the changed files that link it], cases: [its t_ cases], None
    when it is not there}}): those that run whole (area), sorted. One runs by the map's cases alone when the map
    picked the change of each file that links it (<picked>: covpick) and holds each of its cases (<held>(), read
    once: runner_cases(); none held, none so)."""
    p, got, out = set(picked), None, []
    for t in sorted(linked):
        v = linked[t]
        if all(f in p for f in v["by"]) and v["cases"] is not None:
            got = held() if got is None else got
            if got and set(v["cases"]) <= got:
                continue
        out.append(t)
    return out


def case_narrow(covsel: bool, areawhole: bool, runner: bool, cases: list[str]) -> bool:
    """cnarrow (issue 1723): a listed engine case file brings none of its cases, as the coverage map chose the tests
    of a changed file (<covsel>), the selection holds no engine file's whole area (<areawhole>) and nothing chose the
    runner whole (<runner> chosen with no <cases>)."""
    return covsel and not areawhole and not (runner and not cases)


def fresh_cases(cases: list[str], full: list[str]) -> list[str] | None:
    """freshen's runner cases of a file main changed, within the change's selection (<full>: its runner cases, none:
    the runner whole): <cases> (none: the runner whole) less those it does not hold, sorted; None, the file brings no
    case, when none is left."""
    if not full:
        return cases
    if not cases:
        return full
    return sorted(set(cases) & set(full)) or None


def changed_lines(hunks: Iterable[tuple[int, int | None]], s: int, e: int) -> list[int]:
    """covlines: the lines of a function (<s> to <e>, old side) that the change's hunks (old start, count; None for 1)
    touch; a hunk that removes none touches the line before its place and the line after."""
    out = set()
    for start, c in hunks:
        c = 1 if c is None else c
        out.update(i for i in range(start, (start + 1 if c == 0 else start + c - 1) + 1) if s <= i <= e)
    return sorted(out)


def lines_at(main: list[tuple[int, int, int, int, bool]], s: int, e: int, lines: list[int]):
    """covlines: each of a function's lines <s>, <e> and <lines> as the map's commit had it, given main's hunks since
    (old start, old count, new start, new count, changes code): None when such a hunk of code is in the function. A
    line of a comment hunk main added stands at the hunk's place (half a line after the line before, for none)."""
    for _, _, ns, nc, code in main:
        if code and ((s <= ns < e) if nc == 0 else (ns <= e and ns + nc - 1 >= s)):
            return None

    def at(line: int) -> float:
        d = 0
        for os_, oc, ns, nc, _ in main:
            if nc == 0:
                if ns < line:
                    d -= oc
            elif ns + nc - 1 < line:
                d += nc - oc
            elif ns <= line:
                return os_ if oc else os_ + 0.5
        return line - d
    return at(s), at(e), [at(x) for x in lines]


def line_units(rows: Rows, path: str, q: dict, guards: dict[str, list[int]]) -> dict[str, dict]:
    """covlines: for each function of <q> ({fn: {lines, lo, hi}}, at the map's commit), the units that ran its changed
    lines, {fn: {u: [unit], b: bool}}: a line with no row stands as the rows on each side of it; a hub line (one more
    than HUB units ran) whose condition <guards> ({line: [line]}) names, as the rows of the lines it guards (b).
    Refused when a line row of <q> has no line number, or no units or units that are no list of numbers (_units())."""
    out = {}
    for fn, v in q.items():
        for n, r in rows:
            if r.get("file") == path and "line" in r and r.get("fn") == fn:
                if not isinstance(r["line"], int) or isinstance(r["line"], bool) or "units" not in r:
                    raise Refused(f"coverage.jsonl line {n}: a line row of {fn} with no line number or no units")
                _units(n, r)
        lr = sorted((r for _, r in rows if r.get("file") == path and "line" in r and r.get("fn") == fn
                     and v["lo"] <= r["line"] <= v["hi"]), key=lambda r: r["line"])
        if not lr:
            continue
        us, branch = set(), False
        for ln in v["lines"]:
            x = [r for r in lr if r["line"] == ln]
            g = guards.get(_key(ln))
            if not x:
                near = [r for r in lr if r["line"] < ln][-1:] + [r for r in lr if r["line"] > ln][:1]
                us.update(u for r in near for u in r["units"])
            elif len(x[0]["units"]) > HUB and g is not None:
                b = [u for k in g for r in lr if r["line"] == k for u in r["units"]]
                us.update(b or x[0]["units"])
                branch = branch or bool(b)
            else:
                us.update(x[0]["units"])
        if us:
            out[fn] = {"u": sorted(us), "b": branch}
    return out


def links_live(links: dict, passed: Iterable[str], tests: Iterable[str]) -> dict:
    """jq/linkslive.jq: the links less each to a test file with a pass on record (<passed>), but a `main:` key's, an
    engine case or library file's to an engine case file, a test file's (one of <tests>: the project's,
    testpaths()) to another test file, and a key's with a * that link_rx() reads (src/x/**), as a file added under it
    is one no pass read."""
    p, t = set(passed), set(tests)
    return {k: v if k.startswith("main:") or not isinstance(v, list) else [
        x for x in v if isinstance(x, str) and (x not in p or ("*" in k and link_rx(k) is not None)
                                                or (eng(x) and src(k)) or (x in t and k in t and x != k))]
        for k, v in links.items()}


def link_rx(key: str) -> re.Pattern | None:
    """LINKRX's linkrx (lib/prompts.sh): a key of the links as a pattern of a whole path, * any characters but / and
    a ** path part zero or more folders; None for a key whose ** is not a whole part (a/b**)."""
    parts = key.split("/")
    if any("**" in x and x != "**" for x in parts):
        return None
    # linkparts: ** parts in a row as one, as they match the same paths (a/**/** matches a, as a/** does).
    parts = [x for i, x in enumerate(parts) if x != "**" or not i or parts[i - 1] != "**"]
    rx = ""
    for i, x in enumerate(parts):
        d = "/" if i and parts[i - 1] != "**" else ""
        if x != "**":
            rx += d + "[^/]*".join(re.escape(y) for y in x.split("*"))
        elif i < len(parts) - 1:
            rx += d + "([^/]*/)*"
        else:
            rx += "(/[^/]*)*" if d else "([^/]*/)*[^/]*"
    return re.compile(rx)


def links_to(links: dict, paths: Iterable[str], exists: Callable[[str], bool],
             warn: Callable[[str], None]) -> list[tuple[str, str]]:
    """linksto(): (link, key) of each link of each of <paths> (link_rx(): a key with * matches any characters but /,
    a ** part any number of folders), those whose file is there, sorted; a file's link to itself is left out, a link
    whose case is not of letters, digits, _ and - is left out with a warning that names it, and a key whose ** is not
    a whole part links only a file of that very name, with a warning that names it."""
    pats = [(str(k), v, link_rx(str(k))) for k, v in links.items() if isinstance(v, list)]
    for p, _, rx in pats:
        if rx is None:
            warn(f".conveyor/test-links.json: the key {p} has ** inside a path part, so it links only a file of that"
                 " very name: ** stands only as a whole part (a/**, a/**/b.ts)")
    out = set()
    for k in paths:
        for p, v, rx in pats:
            if p == k or ("*" in p and rx is not None and rx.fullmatch(k)):
                out.update((x, p) for x in v if isinstance(x, str) and x and (x != k or p != k))
    res = []
    for x, p in sorted(out):
        f, sep, c = x.partition("#")
        if not exists(f):
            continue
        if sep and not CASE.fullmatch(c):
            warn(f".conveyor/test-links.json: the link {x} is no <file>#<case>, the case of letters, digits, _ and -")
            continue
        res.append((x, p))
    return res


def change_links(pairs: list[tuple[str, str]], nocase: Iterable[str] = ()) -> list[str]:
    """changelinks(): the test files of the links, a case link as its file, each once, less <nocase>."""
    off = set(nocase)
    return sorted({x.split("#")[0] for x, _ in pairs} - off)


def change_cases(pairs: list[tuple[str, str]], nocase: Iterable[str] = ()) -> list[tuple[str, str]]:
    """changecases(): the (file, case) the case links name, of each file no link names whole and <nocase> does not."""
    off, whole, cs = set(nocase), set(), set()
    for x, _ in pairs:
        f, sep, c = x.partition("#")
        if not sep:
            whole.add(x)
        elif f not in off:
            cs.add((f, c))
    return sorted(fc for fc in cs if fc[0] not in whole)


def main_links(links: dict, changed: Iterable[str], exists: Callable[[str], bool]) -> list[str]:
    """mainlinks(): the test files linked under `main:<key>` for each file main changed, those there, sorted. <key>
    matches as links_to() matches a key (link_rx(): main:src/x/** links each file under src/x)."""
    pats = [(k[5:], v, link_rx(k[5:]) if "*" in k else None) for k, v in links.items() if k.startswith("main:") and isinstance(v, list)]
    out = set()
    for f in changed:
        for p, v, rx in pats:
            if p == f or (rx is not None and rx.fullmatch(f)):
                out.update(x for x in v if isinstance(x, str))
    return sorted(x for x in out if exists(x))


def cap(files: list[str], n: int, failed: list[str], first: int = 0) -> list[str]:
    """testcap()'s CAPFILES: all of <files> up to <n>; of more, <n>: the first <first> in order, then those that failed
    most recently (<failed>, newest first), then the rest in order."""
    if len(files) <= n:
        return list(files)
    rest = files[first:]
    have = set(rest)
    f = list(dict.fromkeys(x for x in failed if x in have))
    fs = set(f)
    got = (files[:first] + f + [x for x in rest if x not in fs])[:n]
    return got if len(got) == n else files[:n]


def read_cap(files: list[str], runners: Iterable[str], n: int, failed: list[str], linked: Iterable[str]) -> dict:
    """readcap(): of the readers to add, each suite runner (runners: no place of the cap) and up to <n> of the rest
    (cap()): {runners, add, out, links: how many of add are <linked>, all: how many the cap chose from}."""
    rn = set(runners)
    run = [f for f in files if f.removeprefix("./") in rn]
    rs = [f for f in files if f.removeprefix("./") not in rn]
    add = cap(rs, n, failed) if rs else []
    lk = set(linked)
    return {"runners": run, "add": add, "out": [f for f in rs if f not in add] if len(add) < len(rs) else [],
            "links": sum(f in lk for f in add), "all": len(rs)}


def sel_first(fs: list[str], sel: list[str] | None, narrowed: bool, own: Iterable[str], off: Iterable[str],
              exists: Callable[[str], bool], n: int, failed: list[str]) -> dict:
    """selfirst(): the linked files <fs> with those the changed-tests command selects (<sel>, its list) first, in its
    order. SELALL (selall): the command narrowed the list (<narrowed>, or it left out a linked file not the card's
    <own>), so each it selects that is not linked but there and not only a dead link's (<off>) runs too, and a cap of
    3 times test.cardFiles (<n>) chooses of those it selects; SELOUT (out): the rest. A list that misses a linked file
    it does not leave out, or no list, leaves the order."""
    keep = {"files": list(fs), "seln": 0, "selall": False, "out": []}
    if not fs or sel is None:
        return keep
    lf, mine, gone = set(fs), set(own), set(off)
    seen = list(dict.fromkeys(x for x in sel if x))
    o = [("s" if x in lf else "x", x) for x in seen] + [("r", x) for x in fs if x not in set(seen)]
    if sum(k != "x" for k, _ in o) != len(fs):
        return keep
    r = narrowed or any(x not in mine for k, x in o if k == "r")
    files, by = [], {"s": [], "x": [], "r": []}
    for k, x in o:
        if x in mine or (k == "x" and not (r and exists(x) and x not in gone)):
            continue
        files.append(x)
        by[k].append(x)
    chosen, out = by["s"] + by["x"], []  # the cap reads the linked ones it selects, then the others
    if r and len(chosen) > 3 * n:
        got = cap(chosen, 3 * n, failed)
        files, out, chosen = got + by["r"], [x for x in chosen if x not in got], got
    return {"files": files, "seln": len(chosen), "selall": r, "out": out}
