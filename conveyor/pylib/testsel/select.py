# SPDX-License-Identifier: Apache-2.0
"""The selection math of a card's tests, with no git and no shell: each function takes what the engine has read
(the coverage map, the links, the change's hunks) and gives what its shell twin gives.

  coverage map (.conveyor/test-changed.sh covof, covlines): read_map, cov_units, cov_stale, changed_lines, lines_at,
    line_units
  readers: readers.py
  links (.conveyor/test-links.json: lib/testlist.sh linkslive(), jq/linkslive.jq, linksto(), changelinks(),
    changecases(), mainlinks()): links_live, links_to, change_links, change_cases, main_links
  caps (test.cardFiles: lib/testrun.sh testcap(), lib/cardlist.sh readcap(), lib/testlist.sh selfirst()): cap,
    read_cap, sel_first

read_map refuses a line of a shape it does not know with Refused, which names the line. NotHeld is covof()'s
failure: the map cannot stand for the change, and the rules after it pick.
"""
import json
import re
from collections.abc import Callable, Iterable

from .readers import Refused, eng, src, tst

HUB = 50  # covlines: a changed line that more units ran is a hub line; the lines its condition guards stand for it
CASE = re.compile(r"[A-Za-z0-9_-]+")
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
    whole file). NotHeld when a test file or unit number is named twice: two maps were merged."""
    paths: dict[str, str] = {}
    units: dict[str, tuple[str | None, str]] = {}
    for n, r in rows:
        if "testfile" in r and "path" in r:
            if _key(r["testfile"]) in paths:
                raise NotHeld(f"line {n}: test file number {_key(r['testfile'])} is named twice")
            paths[_key(r["testfile"])] = r["path"]
    for n, r in rows:
        if "unit" in r:
            if _key(r["unit"]) in units:
                raise NotHeld(f"line {n}: unit number {_key(r['unit'])} is named twice")
            c = r.get("case")
            units[_key(r["unit"])] = (paths.get(_key(r.get("testfile"))), "" if c in (None, False) else str(c))
    return units


def cov_units(rows: Rows, path: str, fns: Iterable[str], lov: dict | None = None) -> list[tuple[str, str]]:
    """covof's lookup: the (test file, case) pairs of the units the map lists for each function of <fns> in <path>,
    or of the units that ran its changed lines (<lov>: {fn: [unit]}), each once, in the map's order; case "" is a
    whole test file. NotHeld when a number is named twice (_numbers()), a function has no row with a unit, or a row
    names a unit, or a unit a test file, that the map does not name."""
    fns, lov, units = list(fns), lov or {}, _numbers(rows)
    mine = [(n, r) for n, r in rows if r.get("file") == path and "sum" in r]
    for fn in fns:
        if not any(r.get("fn") == fn and r.get("units") for _, r in mine):
            raise NotHeld(f"{path}: the map lists no case for {fn}")
    out: list[tuple[str, str]] = []
    for n, r in mine:
        if r.get("fn") not in fns:
            continue
        got = lov.get(r["fn"])
        for u in (r.get("units") or []) if got is None else got:
            t = units.get(_key(u))
            if t is None or t[0] is None:
                raise NotHeld(f"line {n}: unit {_key(u)} of {r['fn']} names no test file of the map")
            if (t[0], t[1]) not in out:
                out.append((t[0], t[1]))
    if not out:
        raise NotHeld(f"{path}: the map lists no case for the change")
    return out


def cov_stale(rows: Rows, path: str, fns: Iterable[str], sums: dict[str, str], same: Iterable[str] = ()) -> list[str]:
    """Coverage drift (covof's COVSTALE): of <fns> (functions the old side has, <sums>: their sums there, sumsof),
    those whose row's sum is not their sum, less <same> (main changed only their comment lines: covlines)."""
    first: dict = {}
    for _, r in rows:
        if r.get("file") == path and "sum" in r:
            first.setdefault(r.get("fn"), r["sum"])
    same = set(same)
    return [f for f in fns if f in sums and f not in same and str(sums[f]) != str(first.get(f, ""))]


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
    than HUB units ran) whose condition <guards> ({line: [line]}) names, as the rows of the lines it guards (b)."""
    out = {}
    for fn, v in q.items():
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


def links_live(links: dict, passed: Iterable[str]) -> dict:
    """jq/linkslive.jq: the links less each to a test file with a pass on record (<passed>), but a `main:` key's, an
    engine case or library file's to an engine case file, and a test file's to another test file."""
    p = set(passed)
    return {k: v if k.startswith("main:") or not isinstance(v, list) else [
        x for x in v if isinstance(x, str) and (x not in p or (eng(x) and src(k)) or (tst(x) and tst(k) and x != k))]
        for k, v in links.items()}


def links_to(links: dict, paths: Iterable[str], exists: Callable[[str], bool],
             warn: Callable[[str], None]) -> list[tuple[str, str]]:
    """linksto(): (link, key) of each link of each of <paths> (a key with * matches any characters but /), those whose
    file is there, sorted; a file's link to itself is left out, and a link whose case is not of letters, digits, _
    and - is left out with a warning that names it."""
    pats = [(str(k), v, re.compile("[^/]*".join(re.escape(x) for x in str(k).split("*"))))
            for k, v in links.items() if isinstance(v, list)]
    out = set()
    for k in paths:
        for p, v, rx in pats:
            if p == k or ("*" in p and rx.fullmatch(k)):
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
    """mainlinks(): the test files linked under `main:<file>` for each file main changed, those there, sorted."""
    out = set()
    for f in changed:
        v = links.get("main:" + f)
        if isinstance(v, list):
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
