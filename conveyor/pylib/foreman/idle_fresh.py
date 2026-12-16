# SPDX-License-Identifier: Apache-2.0
"""idle-fresh.sh -- run by waiter.sh deliver, after lib.sh pending_fresh, before it relays the pending wakes. A wake's
idle line (any form from idle.py idlerow(), including any count waiting for release) whose record's snapshot
(`conveyor.sh snapshot`), read now, shows it busy, or gives its idle row another text
(a pause, a resume or a new count since), is taken out, and "idle" with it from that repo's part of the wake's
first line; a wake left with no other line is removed. A wake can wait in pending through a whole turn (the held
waiter) and a /restart, and a `control release` or a `shut --done` in that time makes an issue ready to pick: relayed
as it was put, the wake told the Foreman that Conveyor was idle when it was not. Prints the wakes it listed (below),
then, on the last line, the number of wakes removed whole.
Only a snapshot shown built after the last change of the control record and the card records (controlNewer and
recordsNewer both false, commands/snapshot.sh) tells: the kept one, read first, can be older than a release made while
the wake waited, and its empty queue then reads idle; an engine pinned from before controlNewer gives no controlNewer.
Any other one is read again with --fresh. A record whose snapshot does not read, or is no JSON object, keeps its line:
the watcher marked the idle key reported when it put the wake (watch_conveyor.py putnow), so a line taken out on a guess
would never wake again while the project stays idle. A record whose fresh read fails too (past ask's limit, as a long
rebuild is) has only a snapshot that can be stale: its line is neither relayed nor lost, but held back (below). A line
held back so stays held back while its record does not read: no read has shown that project idle.
The records are read one after another, and a release can come while a later record is read: as in reidle, no read of
another record may come between an idle line's last read and the relay. So only the idle line of the record read last
goes now: the last one read idle is read again until it is the last read. Each other idle line is held back: it
leaves its wake and goes in a file of its own, pending/<name>.later, which the next run puts back in pending, as
<name>.wake, before it reads, so the next stop reads it again. deliver runs this last.
A wake the watcher puts after the list below (during a record's read, or after the last one) was read by no check
here, and a release can have come since its idle line was put: it is not changed here, and pending_run (given the
list) does not relay it when it has an idle line; the next deliver reads it. `idle-fresh.sh --text` prints the pattern
of the end of such a line (IDLERE) alone, which waiter.sh reads at its start for pending_run: idle.py holds the one copy.
fd 7 (the waiter's waiter.lock) is closed first: a read of a kept snapshot that is due starts its rebuild in the
background (commands/snapshot.sh), which would hold the lock past the waiter's end, and the next stop would wait on it."""
import glob
import locale
import os
import re
import sys
import time

from ..rowsview import g
from ..snapshot.facts import writeatomic
from . import common, relheld
from .flaky_fresh import split
from .idle import IDLERE, hasrow, idleline, jq_e
from .watch_conveyor import wake

REPO = re.compile(r"[A-Za-z0-9._-]+")
# An idle line of any form (idle.py idlerow()): its repo, then IDLERE.
LINE = re.compile(f"(?P<repo>{REPO.pattern})" + IDLERE)


def lineof(s):
    """(repo, text) of a wake's idle line, None for any other line."""
    m = LINE.match(s)
    return (m["repo"], s[len(m["repo"]) + 2:]) if m else None


def cat(paths):
    """`cat <paths>` as text, a file that does not read left out."""
    b = b""
    for p in paths:
        try:
            with open(p, "rb") as f:
                b += f.read()
        except OSError:
            pass
    return b.decode("utf-8", "replace")


def idlelines(paths):
    """(repo, text) of each idle line of the files, in their order, repeats kept."""
    return [x for x in map(lineof, split(cat(paths), "\n")) if x]


def idlerepos(paths):
    """The repos of the idle lines of the files, in their order, repeats kept."""
    return [r for r, _ in idlelines(paths)]


def current(v):
    """`.controlNewer == false and .recordsNewer == false` of one value."""
    return g(v, "controlNewer") is False and g(v, "recordsNewer") is False


def fresh_ok(v):
    """`type == "object" and .controlNewer != true and .recordsNewer != true` of one value."""
    return isinstance(v, dict) and v.get("controlNewer") is not True and v.get("recordsNewer") is not True


def busy(repo, held):
    """(code, text): code 0 when its snapshot, built after the last change, has no idle row by the watcher's idle test
    (idle.py idleline()); 1 when it has one, text that row's text now (IDLETEXT, the paused line with its count, or
    the held line with the released-but-held parts, relheld.names());
    2 when no snapshot reads; 3 when the one that reads is not shown built after the last change and no fresh one
    reads, or when none reads and the repo's line was held back before. text is None with each code but 1."""
    unread = (3 if repo in held else 2), None
    main_ = common.recmain(repo)
    if not main_:
        return unread
    rc, snap = common.ask(repo, main_, "snapshot", limit=10)
    if rc != 0 or not jq_e(snap, lambda v: isinstance(v, dict)):
        return unread
    if not jq_e(snap, current):
        rc, snap = common.ask(repo, main_, "snapshot", "--fresh")
        if rc != 0 or not jq_e(snap, fresh_ok):
            return 3, None
    if hasrow(snap):
        rel, newer = relheld.names_snap(repo)
        if newer is not None:
            if not jq_e(newer, fresh_ok):
                return 3, None
            snap = newer
        t = idleline(snap, rel)
    else:
        t = None
    return (0, None) if t is None else (1, t)


def headline(h, gone):
    """The wake's first line with "idle" taken out of the part of each repo of gone, a part left with nothing dropped."""
    if not h.startswith("Conveyor: "):
        return h
    parts = []
    for p in split(h.removeprefix("Conveyor: "), " | "):
        i = p.find(": ")
        if i >= 0 and p[:i] in gone:
            k = [x for x in split(p[i + 2:], "; ") if x != "idle"]
            if k:
                parts.append(f"{p[:i]}: {'; '.join(k)}")
        else:
            parts.append(p)
    return "Conveyor: " + " | ".join(parts)


def stale(s, gone):
    """Whether s is an idle line to take out: gone maps a repo to None (each of its idle lines goes) or to its idle
    row's text now (each of its idle lines with another text goes: a pause, a resume or a new count since)."""
    x = lineof(s)
    return x is not None and x[0] in gone and gone[x[0]] != x[1]


def taken(text, gone):
    """The wake's text with each stale idle line (stale()) taken out (and "idle" from the first line's part of each
    repo left with no idle line); "" when no other line is left. No last newline."""
    ls = text.split("\n")
    if ls[-1] == "":
        ls.pop()
    out = [s for s in ls[1:] if stale(s, gone)]
    if not out:
        return "\n".join(ls).rstrip("\n")
    keep = [s for s in ls[1:] if s not in out]
    if not keep:
        return ""
    left = {x[0] for x in map(lineof, keep) if x}
    return "\n".join([headline(ls[0], {lineof(s)[0] for s in out} - left)] + keep).rstrip("\n")


def holdback(lines):
    """Writes the held-back idle lines ((repo, text) each), as the watcher's wake (watch_conveyor.wake()) of idle rows
    alone, to pending/<name>.later; False when it is not written."""
    f = f"{common.PENDING}/{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{os.getpid()}-idle"
    return writeatomic(f + ".later", wake([f"{r}\tidle\tidle\t\t{t}" for r, t in sorted(set(lines))]))


def collated(xs):
    """xs sorted as bash's glob and `sort` sort them, by the collation of the locale (LC_ALL, LC_COLLATE, LANG); by
    the C locale's when that one is not installed, as bash and sort then do. Which idle record is read last, and so
    which idle line goes now, follows this order."""
    try:
        locale.setlocale(locale.LC_COLLATE, "")
    except locale.Error:
        locale.setlocale(locale.LC_COLLATE, "C")
    return sorted(xs, key=locale.strxfrm)


def putback():
    """The repos of the lines held back before, each .later file put back in pending as its .wake. Such a line was held
    back as its snapshot could be stale, so a record that does not read now (busy's 2) holds it back again, in place of
    keeping it, as no read has shown the project idle."""
    laters = collated(glob.glob(glob.escape(common.PENDING) + "/*.later"))
    held = set(idlerepos(laters))
    for f in laters:
        if os.path.isfile(f):
            try:
                os.replace(f, f[:-len(".later")] + ".wake")
            except OSError:
                pass
    return held


def readall(repos, held):
    """(gone, later): gone, as stale() reads it, maps each repo read busy to None and the one read idle last to its idle
    row's text now; later, the repos held back: each not shown current, and each read idle but the one read last. The
    last one read idle is read again until it is the last read."""
    gone, later, idles, texts, last = {}, [], [], {}, ""

    def read(r):
        c, t = busy(r, held)
        if c == 0:
            gone[r] = None
        elif c == 1:
            idles.append(r)
            texts[r] = t
        elif c == 3:
            later.append(r)

    for repo in repos:
        read(repo)
        last = repo
    while idles and idles[-1] != last:
        r = idles[-1]
        idles[:] = [x for x in idles if x != r]
        read(r)
        last = r
    if idles:
        gone[idles[-1]] = texts[idles[-1]]
    return gone, later + idles[:-1]


def takeout(wakes, out):
    """Takes the stale idle lines (stale(), out its gone) from the wakes (taken); the number of wakes removed whole."""
    n = 0
    for f in wakes:
        try:
            with open(f, "rb") as fh:
                raw = fh.read()
        except OSError:
            continue
        if not any(stale(s, out) for s in raw.decode("utf-8", "replace").split("\n")):
            continue
        t = taken(raw.decode("utf-8", "replace"), out)
        try:
            if not t:
                os.unlink(f)
                n += 1
            elif t.encode("utf-8", "surrogateescape") != raw.rstrip(b"\n"):
                writeatomic(f, t + "\n")
        except OSError:
            pass
    return n


def main():
    if sys.argv[1:] == ["--text"]:
        print(IDLERE)
        return 0
    try:
        os.close(7)
    except OSError:
        pass
    common.init()
    held = putback()
    # The wakes read here, listed before any snapshot read: printed, a path a line, for deliver's pending_run.
    wakes = collated(glob.glob(glob.escape(common.PENDING) + "/*.wake"))
    for f in wakes:
        if os.path.isfile(f):
            print(f, flush=True)
    repos = collated({r for r in idlerepos(wakes) if REPO.fullmatch(r)})
    if not repos:
        print(0)
        return 0
    gone, later = readall(repos, held)
    if later and not holdback([x for x in idlelines(wakes) if x[0] in later]):
        later = []
    out = {**gone, **dict.fromkeys(later)}
    print(takeout(wakes, out) if out else 0)
    return 0


if __name__ == "__main__":
    sys.exit(main())
