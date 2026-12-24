# SPDX-License-Identifier: Apache-2.0
"""A card's list of what its last run passed (<worktree>.rerun: lib/testlist.sh rerunlist()) and the list for its run
again (rerunsince(), rerunkeep() in lib/testlines.sh), with no git: the files that differ between the trees and the
commits come in as lists (Facts).

The list is one line a fact, tab-separated: `change`, `base`, `tree`, `tested` and `from` (one each, `change` first);
`pass <file>`; `ok <file> <case>`; `fail <file> [<case>]`; `off <file> [<case>]` (flakyoff(), lib/testrun.sh);
`changed <file>` and `main <file>`. read() refuses any other line, naming it.
"""
import re
from collections.abc import Callable
from dataclasses import dataclass, field

from .readers import Refused, less_shared

HEADS = ("change", "base", "tree", "tested", "from")
# The fields each kind of line holds, kind included: (least, most).
ROWS = {"pass": (2, 2), "ok": (3, 3), "fail": (2, 3), "off": (2, 3), "changed": (2, 2), "main": (2, 2)}
KEEP = ("pass", "ok", "fail")
# jq @tsv escapes only these four characters. Decode once so a literal \t stays literal.
ESCAPES = {"\\": "\\\\", "\t": "\\t", "\n": "\\n", "\r": "\\r"}
UNESCAPE = {v: k for k, v in ESCAPES.items()}
Readers = Callable[[list[tuple[str, str]]], set[str]]


@dataclass
class Rerun:
    heads: dict[str, str] = field(default_factory=dict)
    rows: list[list[str]] = field(default_factory=list)


@dataclass
class Facts:
    """What git gives rerunsince(), each None when it could not be read. changed: the files that differ between the
    tree last tested and the tree now; main: between the commit last tested on and HEAD; card: the card's change as
    it was (that commit to that tree) and as it is (HEAD to the tree now); status: (status, file) of the first;
    same: of those, the files changed in comments or whitespace alone (lib/testlines.sh codesame()); fastfit: the files the fast
    resolver merged (fastfitonly()), None when it did not run or failed; shared: the files most tests read (sharedin());
    owncases: of each test file the fix edited, the cases it edited (owncases()), absent when they cannot be named."""
    changed: list[str] | None = None
    main: list[str] | None = None
    card: list[str] | None = None
    status: list[tuple[str, str]] | None = None
    same: list[str] = field(default_factory=list)
    fastfit: list[str] | None = None
    shared: list[str] = field(default_factory=list)
    owncases: dict[str, list[str]] = field(default_factory=dict)


def read(text: str, name: str) -> Rerun:
    """The list, refusing a line of another kind or field count, a head named twice, or `change` not first."""
    out = Rerun()
    for n, line in enumerate(text.split("\n"), 1):
        if line == "":
            continue
        f = line.split("\t")
        if f[0] in HEADS and len(f) == 2:
            if f[0] in out.heads:
                raise Refused(f"{name} line {n}: a second `{f[0]}` line")
            if (f[0] == "change") != (n == 1):
                raise Refused(f"{name} line {n}: the `change` line is the first line, and only it")
            out.heads[f[0]] = f[1]
            continue
        least, most = ROWS.get(f[0], (0, -1))
        if not least <= len(f) <= most or f[1] == "" or (f[0] == "ok" and f[2] == ""):
            raise Refused(f"{name} line {n}: no line of the list (`{line[:80]}`)")
        if len(f) == 3:
            try:
                f[2] = re.sub(r"\\.?|\r", lambda m: UNESCAPE[m[0]], f[2])
            except KeyError as e:
                raise Refused(f"{name} line {n}: invalid case escape {e.args[0]!r}") from e
        out.rows.append(f)
    return out


def write(r: Rerun) -> str:
    """The list's text: its heads in HEADS order, then its rows."""
    lines = [f"{k}\t{r.heads[k]}\n" for k in HEADS if k in r.heads]
    for row in r.rows:
        if len(row) == 3:
            row = [row[0], row[1], row[2].translate(str.maketrans(ESCAPES))]
        lines.append("\t".join(row) + "\n")
    return "".join(lines)


def keep(old: Rerun, changes: list[tuple[str, str]], readers: Readers, owncases: dict[str, list[str]]) -> list[list[str]]:
    """rerunkeep(): the `pass`, `ok` and `fail` lines a run after a fix keeps, given <changes> ((status, file) between
    the tree last tested and the tree now): none of a test file whose last pass read one of them (<readers>). A test
    file the fix edited (M) inside some of its cases alone (<owncases>), of which the list keeps `ok` lines and no
    `pass` line, and whose pass read no other changed file, keeps its `fail` lines and the `ok` lines of each case the
    fix left: the run again runs the edited cases and the failed ones alone. Of any file, a case an `off` line names
    keeps no `ok` line: flakyoff() kept it off, it did not pass, and this list keeps no `off` line to show that, so its
    `ok` line would keep it off once its flaky entry has aged out. flakyoff(), after this, adds both again while the
    entry keeps the case off."""
    kc: dict[str, set[str]] = {}
    off = {(x[1], x[2]) for x in old.rows if x[0] == "off" and len(x) == 3}
    for st, f in changes:
        kinds = {x[0] for x in old.rows if x[1] == f}
        if st.startswith("M") and "ok" in kinds and "pass" not in kinds and owncases.get(f):
            kc[f] = set(owncases[f])
    rd = readers(changes)
    if kc:
        other = readers([c for c in changes if c[1] not in kc])
        kc = {f: c for f, c in kc.items() if f not in other}
    out = []
    for x in old.rows:
        if x[0] not in KEEP or (x[0] == "ok" and (x[1], x[2]) in off):
            continue
        if x[1] in kc:
            if not (x[0] == "ok" and x[2] in kc[x[1]]):
                out.append(x)
        elif x[1] not in rd:
            out.append(x)
    return out


def _moved(facts: Facts, ob: str, ch: list[str]) -> tuple[int, str, list[str], list[str], list[str]]:
    """rerunsince() on a HEAD that moved: (rc, why, changed, main, ff): the changed files of the card's change alone,
    rc 2 when one of them is not a file main changed; with the fast resolver's files, only they are main's."""
    if facts.main is None or facts.card is None:
        return 1, f"the commit last tested on ({ob}) cannot be compared with HEAD", [], [], []
    m, card = list(facts.main), set(facts.card)
    ch = [x for x in ch if x in card]
    if any(x not in set(m) for x in ch):
        return 2, "a file of the card's change that main did not change differs", [], [], []
    ff: list[str] = []
    if facts.fastfit:  # an empty list of merged files narrows nothing, as grep -f of an empty line matches all
        ff = list(facts.fastfit)
        m = [x for x in m if x in set(ff)]
    return 0, "", ch, m, ff


def since(old: Rerun | None, change: str, head: str, tree: str, facts: Facts,
          readers: Readers) -> tuple[int, Rerun | None, str, list[str]]:
    """rerunsince(): (rc, the list for the run now, RERUN_WHY, RERUN_FF). rc 0: the list, the old one as it is for the
    same change on the same HEAD; else its heads, the lines keep() keeps, a `changed` line for each file whose code
    differs between the tree last tested and the tree now, and, on another HEAD, `from` and a `main` line for each file
    main changed. rc 1: no list can be made (no list, no change id, trees or commits that cannot be compared). rc 2: on
    another HEAD, a file of the card's change that main did not change differs (a merge in doubt)."""
    why = "no list of what the last run passed"
    if not change or old is None or not (old.heads or old.rows):
        return 1, None, why, []
    ot, ob = old.heads.get("tree", ""), old.heads.get("base", "")
    if old.heads.get("change") == change and ob == head:
        return 0, old, why, []
    if not (head and tree and ot and ob):
        return 1, None, "the last run's list names no tree or commit to compare with", []
    if facts.changed is None:
        return 1, None, f"the tree last tested ({ot}) cannot be compared with the tree now", []
    ch, m, ff = list(facts.changed), [], []
    if ob != head:
        rc, why, ch, m, ff = _moved(facts, ob, ch)
        if rc:
            return rc, None, why, []
    if facts.status is None:
        return 1, None, f"the files that differ between the tree last tested ({ot}) and the tree now cannot be read", ff
    co = set(facts.same) | ({f for _, f in facts.status} - set(ff) if ff else set())
    rd = less_shared([c for c in facts.status if c[1] not in co], facts.shared)
    ch = [x for x in ch if x not in co]
    new = Rerun({"change": change, "base": head, "tree": tree, "tested": ot}, [])
    if ob != head:
        new.heads["from"] = ob
    new.rows = keep(old, rd, readers, facts.owncases) + [["changed", x] for x in ch if x] + [["main", x] for x in m if x]
    return 0, new, why, ff
