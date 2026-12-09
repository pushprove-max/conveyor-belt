# SPDX-License-Identifier: Apache-2.0
"""The test files whose last pass read a file a change touches ($TESTCACHE, $TESTLINES: lib/testlines.sh
cachereaders(), lineshit(), jq/ranlines.jq; lib/testlist.sh sharedin(), lessshared()), with no git: the change's
hunks against each blob a pass ran come in as ranlines.jq's $d text. Each reader of a file refuses a line of a shape
it does not know with Refused, which names the file and the line."""
import re
from collections.abc import Iterable

ENG = re.compile(r"^conveyor/tests/[^/]+\.test\.sh$")
LIB = re.compile(r"^conveyor/lib/[^/]+\.sh$")
TREE = re.compile(r"^([0-9a-f]{40}|[0-9a-f]{64})$")
HUNK = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+\d+(?:,(\d+))? @@")
Change = tuple[str, str]
Hunks = dict[str, list[tuple[int, int, int]] | None]


class Refused(ValueError):
    """A line of a shape the reader does not know."""


def eng(p: str) -> bool:
    """An engine case file."""
    return bool(ENG.match(p))


def src(p: str) -> bool:
    """An engine case file or library file."""
    return eng(p) or bool(LIB.match(p))


def _tsv(text: str, name: str, least: int, shape: str, most: int = 0) -> list[list[str]]:
    out = []
    for n, line in enumerate(text.split("\n"), 1):
        if line == "":
            continue
        f = line.split("\t")
        if len(f) < least or (most and len(f) > most) or any(x == "" for x in f[:least]):
            raise Refused(f"{name} line {n}: no {shape} line")
        out.append(f)
    return out


def passes(text: str, name: str) -> dict[str, list[str]]:
    """$TESTCACHE: each test file's inputs in its last pass."""
    return {f[2]: f[3:] for f in _tsv(text, name, 3, "`<hash>\\t<commit>\\t<file>\\t<input>...`")}


def testlines(text: str, name: str) -> dict[tuple[str, str], tuple[str, str, str]]:
    """$TESTLINES: (test file, source) to (blob, lines, gaps). A sixth field, when there is one, is the tree of the
    run (lineskeep()), which only linesoff() reads, with git: rerunsince() gives a copy less the rows it puts off."""
    shape = "`<test file>\\t<source>\\t<blob>\\t<lines>\\t<gaps>[\\t<tree>]`"
    rows = _tsv(text, name, 5, shape, 6)
    for n, line in enumerate(text.split("\n"), 1):
        f = line.split("\t")
        if len(f) > 5 and not TREE.match(f[5]):
            raise Refused(f"{name} line {n}: no {shape} line")
    return {(f[0], f[1]): (f[2], f[3], f[4]) for f in rows}


def hunks(text: str, name: str) -> Hunks:
    """ranlines.jq's $d: for each `K\\t<source>\\t<blob>` line, the hunks (old start, old count, new count) of the
    lines after it, or None after a `!` line (the blob cannot be read)."""
    out: Hunks = {}
    k = None
    for n, line in enumerate(text.split("\n"), 1):
        if line == "":
            continue
        if line.startswith("K\t"):
            k = line[2:]
            out[k] = []
            continue
        m = HUNK.match(line)
        if k is None or not (m or line == "!"):
            raise Refused(f"{name} line {n}: no `K`, `!` or `@@ -a,b +c,d @@` line after a `K` line")
        hs = out[k]
        if not m:
            out[k] = None
        elif hs is not None:
            hs.append((int(m.group(1)), int(m.group(2) or 1), int(m.group(3) or 1)))
    return out


def _spans(s: str) -> list[tuple[int, int]]:
    out = []
    for part in s.split(","):
        if part[:1].isdigit():
            a = part.split("-")
            out.append((int(a[0]), int(a[1]) if len(a) > 1 else int(a[0])))
    return out


def ran_lines(rows: Iterable[tuple[str, str, str, str, str]], hs: Hunks) -> list[str]:
    """jq/ranlines.jq: the test file of each row (test, source, blob, lines, gaps) that the change's hunks touch: a
    hunk changes or removes a line the test ran or, adding lines, stands after a line whose end the test ran (or before
    line 1). A row with no hunks on record, or a blob that cannot be read, is touched; so is each row when one cannot
    be read (lineshit()'s cut -f1)."""
    rows = list(rows)

    def touches(sp, a, b):
        return any(x <= b and a <= y for x, y in sp)
    try:
        out = []
        for t, s, b, ln, g in rows:
            h, L, G = hs.get(f"{s}\t{b}"), _spans(ln), _spans(g)
            if h is None or any((n > 0 and touches(L, a, a + n - 1)) or (m > n and any(
                    x == 0 or touches(G, x, x) for x in ([a] if n == 0 else [a - 1, a + n - 1]))) for a, n, m in h):
                out.append(t)
        return out
    except ValueError:
        return [r[0] for r in rows]


def moved_lines(rows: Iterable[tuple[str, str, str, str, str]], hs: Hunks) -> list[tuple[str, str] | None]:
    """lib/testlines.sh linesmove(): the lines and gaps of each row (test, source, blob, lines, gaps) as the new blob
    has them, moved by the hunks of its source and blob (hunks(): of that blob against the new one). A line after a
    hunk's old lines (after line a, for a hunk that only adds) moves by the new count less the old. A line a hunk
    changes becomes each of the hunk's new lines, or, for a hunk that only removes, the line before them: the row then
    claims more lines than the test ran, never fewer, so a later change near them still runs the test. Bug: such a row
    stayed of the old tree (a fix of whitespace alone keeps the pass, codesame()), and linesoff() put it off at the
    next fix, so the test ran again though no fix touched a line it ran. None for a row whose hunks are not on record
    (a `!`) or whose ranges cannot be read: the row stays as it is."""
    res: list[tuple[str, str] | None] = []
    for _, s, b, ln, g in rows:
        h = hs.get(f"{s}\t{b}")
        try:
            res.append(None if h is None else (_moved(ln, h), _moved(g, h)))
        except ValueError:
            res.append(None)
    return res


def _moved(sp: str, h: list[tuple[int, int, int]]) -> str:
    """moved_lines() of one range list (`3-7,12`, `-` for none) by the hunks (old start, old count, new count) h."""
    to: set[int] = set()
    for x0, y in _spans(sp):
        for x in range(x0, y + 1):
            d = 0
            for a, n, m in h:
                if n > 0 and a <= x < a + n:
                    to.update(range(a + d, a + d + m) if m else [a + d - 1])
                    break
                if a < x if n == 0 else a + n - 1 < x:
                    d += m - n
            else:
                to.add(x + d)
    out: list[list[int]] = []
    for x in sorted(v for v in to if v > 0):
        if out and out[-1][1] + 1 == x:
            out[-1][1] = x
        else:
            out.append([x, x])
    return ",".join(str(a) if a == b else f"{a}-{b}" for a, b in out) or "-"


def less_shared(changes: list[Change], shared: Iterable[str]) -> list[Change]:
    """lessshared(): the changes less those of a file the test map marks as shared."""
    s = set(shared)
    return [c for c in changes if c[1] not in s]


def _marks(changes: list[Change], tests: set[str]) -> tuple[set[str], set[str], set[str], set[str]]:
    """cachereaders()'s ch (what the change touches), ct (less what a test file of it, one of <tests>, touches), cx
    (less what an engine case or library file touches too) and ed (the files it edits). A file added or deleted marks
    its folder."""
    ch, ct, cx, ed = set(), set(), set(), set()

    def mark(p, e, t):
        ch.add(p)
        if not t:
            ct.add(p)
            if not e:
                cx.add(p)
    for st, p in changes:
        e = src(p)
        mark(p, e, p in tests)
        if st.startswith("M"):
            ed.add(p)
        if st.startswith(("A", "D")):
            mark(p[:p.rfind("/") + 1] or "./", e, False)
    return ch, ct, cx, ed


def readers(changes: list[Change], last: dict[str, list[str]], whole: int, tests: Iterable[str],
            rec: dict | None = None, hs: Hunks | None = None) -> list[str]:
    """cachereaders(): the test files whose last pass (<last>, passes()) read a file of <changes> ((status, path)): an
    input, a folder it listed that a file is added to or deleted from, a path it looked for that a file is added under.
    An engine case or library file brings no engine case file; a test file (one of <tests>: the project's,
    cachetests() in lib/testlines.sh) brings no other test file; a pass of more than <whole> inputs is not read. With
    <rec> (testlines()) and <hs> (hunks()), a reader only by a file the change edits whose lines its pass ran on record
    is one when the change touches one of them (ran_lines())."""
    tests = set(tests)
    ch, ct, cx, ed = _marks(changes, tests)

    def hit(p, e, t, f):
        return (p in cx) if e else ((p in ct) or (p == f and p in ch)) if t else (p in ch)
    sure, maybe = set(), []
    for f, ins in last.items():
        if len(ins) > whole:
            continue
        e, t, q = eng(f), f in tests, []
        for a in ins:
            own = hit(a, e, t, f)
            if not own and (a.endswith("/") or not hit(a + "/", e, t, f)):
                continue
            if own and a in ed and rec and (f, a) in rec:
                q.append((f, a, *rec[(f, a)]))
            else:
                sure.add(f)
                break
        else:
            maybe += q
    return sorted(sure | set(ran_lines(maybe, hs or {}) if maybe else ()))
