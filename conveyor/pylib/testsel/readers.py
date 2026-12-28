# SPDX-License-Identifier: Apache-2.0
"""Test files whose latest manifest names a path a fix changes."""
import re
from collections.abc import Iterable

ENG = re.compile(r"^conveyor/tests/[^/]+\.test\.sh$")
LIB = re.compile(r"^conveyor/lib/[^/]+\.sh$")
Change = tuple[str, str]


class Refused(ValueError):
    """A line of a shape the reader does not know."""


def eng(p: str) -> bool:
    """An engine case file."""
    return bool(ENG.match(p))


def src(p: str) -> bool:
    """An engine case file or library file."""
    return eng(p) or bool(LIB.match(p))


def passes(text: str, name: str) -> dict[str, list[str]]:
    """Read the manifest export, one row per test file."""
    out = {}
    for n, line in enumerate(text.split("\n"), 1):
        if not line:
            continue
        fields = line.split("\t")
        if len(fields) < 4 or not all(fields):
            raise Refused(f"{name} line {n}: expected hash, commit, test file and inputs")
        out[fields[2]] = fields[3:]
    return out


def less_shared(changes: list[Change], shared: Iterable[str]) -> list[Change]:
    """lessshared(): the changes less those of a file the test map marks as shared."""
    s = set(shared)
    return [c for c in changes if c[1] not in s]


def _marks(changes: list[Change], tests: set[str]) -> tuple[set[str], set[str], set[str]]:
    """Changed paths, excluding other tests for ct and engine sources too for cx."""
    ch, ct, cx = set(), set(), set()

    def mark(p, e, t):
        ch.add(p)
        if not t:
            ct.add(p)
            if not e:
                cx.add(p)
    for st, p in changes:
        e = src(p)
        mark(p, e, p in tests)
        if st.startswith(("A", "D")):
            mark(p[:p.rfind("/") + 1] or "./", e, False)
    return ch, ct, cx


def readers(changes: list[Change], last: dict[str, list[str]], whole: int, tests: Iterable[str]) -> list[str]:
    """Tests to reconsider on retry, including reads of a changed folder."""
    tests = set(tests)
    ch, ct, cx = _marks(changes, tests)

    def hit(p, e, t, f):
        return (p in cx) if e else ((p in ct) or (p == f and p in ch)) if t else (p in ch)
    found = []
    for f, ins in last.items():
        if len(ins) > whole:
            continue
        e, t = eng(f), f in tests
        if any(hit(a, e, t, f) or (not a.endswith("/") and hit(a + "/", e, t, f)) for a in ins):
            found.append(f)
    return sorted(found)
