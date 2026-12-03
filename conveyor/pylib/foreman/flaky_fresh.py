# SPDX-License-Identifier: Apache-2.0
"""flaky-fresh.sh -- run by lib.sh pending_fresh before a stop relays the pending wakes. A wake's flaky push line
(watch-conveyor.sh, health pushFlaky: "<repo>: push went on: ..., flaky: passed alone[; flaky issue: #a, ...]; held
for the owner: #b, ...") is said again as the control record (`conveyor.sh control`, its held list) holds that push's
issues now: one it no longer holds (released since the watcher put the wake, which can wait through a /restart) is a
flaky issue, not held. No later poll would say it: the watcher wakes once a push (its key is the push time).
The push's issues are read from the wake's first line ("<repo>: ...; push flaky: #a #b"), which is not cut: the
watcher cuts the line itself to 240 characters, which can clip its last issue number (#2001 to #200). A line is said
again only when its issues are those of the first line: all of them, at any length, or each one it shows whole when
it is the watcher's cut (240 characters: its last one may be clipped). The line said again is not cut: a cut could
clip a number still held (#2002 to #200), and the waiter relays a wake whole. So it is said again at a later stop
too. A record whose control record does not read, or holds no list of numbers, and a line or first line of any other
shape, keep the line as it is."""
import glob
import json
import os
import re
import sys

from ..cardruns import isnum
from . import common

# The line; its held list as cut at any character (a whole list is one form of it), checked against the length below.
LINE = re.compile(r"(?P<r>[A-Za-z0-9._-]+): (?P<h>push went on: the pre-push hook failed naming .*, flaky: passed alone)"
                  r"(?:; flaky issue: (?P<fi>#[0-9]+(?:, #[0-9]+)*))?; held for the owner: (?P<hi>(?:#[0-9]+, )*(?:#(?:[0-9]+,?)?)?)")
PART = re.compile(r"(?P<r>[A-Za-z0-9._-]+): (?P<k>.*)")
FLAKY = re.compile(r"push flaky: (?P<i>#[0-9]+(?: #[0-9]+)*)")
CUT = 240


def split(s, sep):
    """jq's split(sep): [] of ""."""
    return s.split(sep) if s else []


def pushed(first):
    """{repo: [#n, ...]}: each repo's push flaky issues on the wake's first line ("Conveyor: <repo>: ...; push flaky:
    #a #b | ..."), a repo left out whose part has no such item or more than one; a later part of a repo wins."""
    out = {}
    for part in split(first.removeprefix("Conveyor: "), " | "):
        m = PART.fullmatch(part)
        if m is None:
            continue
        v = [f.group("i").split(" ") for f in map(FLAKY.fullmatch, split(m.group("k"), "; ")) if f]
        if len(v) == 1:
            out[m.group("r")] = v[0]
    return out


def said(s, now, p):
    """The line s said again as now (repo: its held numbers) holds the issues p gives its repo; s as it is when it is
    of no other shape, or its repo is in neither."""
    c = LINE.fullmatch(s)
    if c is None or now.get(c.group("r")) is None or p.get(c.group("r")) is None:
        return s
    r, i = c.group("r"), p[c.group("r")]
    n = len(s) - len(r) - 2
    f, hs = split(c.group("fi") or "", ", "), split(c.group("hi"), ", ")
    if not (sorted(f + hs) == sorted(i) or n == CUT and all(x in i for x in f + hs[:-1])):
        return s
    hi = [x for x in i if int(x[1:]) in now[r]]
    fi = [x for x in i if x not in hi]
    return (f"{r}: {c.group('h')}" + (f"; flaky issue: {', '.join(fi)}" if fi else "")
            + (f"; held for the owner: {', '.join(hi)}" if hi else ""))


def fresh(text, now):
    """The wake's text with each flaky push line said again (said), its first line kept; no last newline."""
    ls = text.split("\n")
    if ls[-1] == "":
        ls.pop()
    p = pushed(ls[0] if ls else "")
    return "\n".join(ls[:1] + [said(s, now, p) for s in ls[1:]])


def held(out):
    """The held list of `conveyor.sh control`'s last line, when it is a list of numbers; else None."""
    try:
        v = json.loads(out.split("\n")[-1])
    except ValueError:
        return None
    h = v.get("held") if isinstance(v, dict) else None
    return h if isinstance(h, list) and all(isnum(x) for x in h) else None


def held_now(wakes):
    """{repo: its held numbers}, as the control record of each repo with a flaky push line in a wake holds them now; a
    repo whose record or control record does not read is left out."""
    text = b""
    for f in wakes:
        try:
            with open(f, "rb") as fh:
                text += fh.read()
        except OSError:
            pass
    repos = sorted({m.group("r") for m in map(LINE.fullmatch, split(text.decode("utf-8", "replace"), "\n")) if m})
    now = {}
    for repo in repos:
        main_ = common.recmain(repo)
        if not main_:
            continue
        # `conveyor.sh control` with no action takes no engine lock (commands/control.sh), so a command that holds it
        # while GitHub answers does not run this read past its limit.
        rc, out = common.ask(repo, main_, "control", limit=10)
        h = held(out.rstrip("\n")) if rc == 0 else None
        if h is not None:
            now[repo] = h
    return now


def main():
    common.init()
    wakes = sorted(glob.glob(glob.escape(common.PENDING) + "/*.wake"))
    now = held_now(wakes)
    if not now:
        return 0
    for f in wakes:
        try:
            with open(f, "rb") as fh:
                old = fh.read().decode("utf-8", "replace")
        except OSError:
            continue
        t = fresh(old, now).rstrip("\n")
        if t != old.rstrip("\n"):
            try:
                with open(f + ".tmp", "w", encoding="utf-8") as fh:
                    fh.write(t + "\n")
                os.replace(f + ".tmp", f)
            except OSError:
                pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
