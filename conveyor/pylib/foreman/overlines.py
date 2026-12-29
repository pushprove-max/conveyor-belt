# SPDX-License-Identifier: Apache-2.0
"""overlines() of the Foreman's state stop (stop.py state): of the open lines of state.md, each whose own words name a
wait that is over, as `"<its first 50 characters>": <why>`, joined by "; "; "" when none is.
An issue it waits on ("after|once|when|until #<n> lands|landed|closes|is closed", or "close #<n>") that no kept
snapshot of this Foreman's records (mine: for each of its projects, $FD/conveyor-snapshot-<repo>.json, open.issues)
holds open; a snapshot whose open.issues is empty holds none open, and when a project has no snapshot with the list (or
one does not read, or mine does not read), no issue is judged, as the issue can be that project's; nor is an issue above
the highest number one snapshot names (open or landed; any issue, when it names none) on a line that may be newer than
that snapshot (its item's "YYYY-MM-DD HH:MM ET" time is not a full minute before that snapshot's snapshotAt, or one of
the two does not read). Each project's snapshot is held to its own numbers: a line names no repository, and issue
numbers are per repository, so the issue may be a new one of any project. A wait on several issues (waits) is over
only when each of them is judged and none is open. A commit it waits on ("once origin has <sha>") that a branch of
origin holds, in the main checkout on this machine of one of its projects (onorigin). A path it says to remove
("remove [the] [worktree|clone|folder|file] <path>") that is gone: from this machine, and from the host file's ssh target
when it names one (askrun: the build host's folders are not on this machine); when that host does not answer in 10 s,
no path is judged. An owed-check line (common.owed_is) is never named.
Bug (the owner, 2026-11-27): finished items stayed open in state.md until it filled its cap again, as nothing but its
size was checked."""
import datetime
import os
import re
import shlex
import subprocess
import zoneinfo

from ..cardruns import epoch
from ..snapshot.acts import Bad, values
from ..snapshot.jqv import JqError, g, isnum, opt, tostring
from . import common

WAITS = re.compile(r"(?:after|once|when|until|till) #[0-9]+ (?:lands|landed|closes|is closed)|close #[0-9]+"
                   r"|after #[0-9]+(?:(?:,|,? and) #[0-9]+)+ lands?(?:[\W_]|$)|after (?:it|both|each) lands?(?:[\W_]|$)",
                   re.IGNORECASE)
SHA = re.compile(r"once origin has `?[0-9a-f]{7,40}(?:[\W_]|$)", re.IGNORECASE)
RMPATH = re.compile(r"remove (?:the )?(?:worktree |clone |folder |file )?(?:~|/)[^ ,;:()]*", re.IGNORECASE)
ITEM = re.compile(r"- ([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}) ET[: ]")


def waits(line):
    """Each wait on issues the line names, a list apiece of its issue numbers: "after|once|when|until #<n>
    lands|landed|closes|is closed" and "close #<n>" (one issue), "after #<a>, #<b> and #<c> land(s)" (the issues
    listed), and "after it lands", "after both land", "after each lands" (every issue the line names: none, so an empty
    list, when it names none). Bug (#2042): only the first two were read, so "after both land" stayed open in state.md."""
    every = {}
    for n in re.findall(r"#([0-9]+)", line):
        every.setdefault(int(n), n)
    every = [every[k] for k in sorted(every)]
    return [every if re.match(r"after (it|both|each) ", m.lower()) else re.findall(r"[0-9]+", m)
            for m in (x.group(0) for x in WAITS.finditer(line))]


def issue_range(v, issues):
    """Open issue numbers and the upper bound and build time for closed()."""
    ids = {tostring(opt(x, "issue")) for x in issues if isnum(opt(x, "issue"))}
    land = opt(v, "landed")
    ns = [x for x in (opt(y, "issue") for y in issues + (land if isinstance(land, list) else [])) if isnum(x)]
    top = max(ns) if ns else None
    return ids, (top if isinstance(top, int) else None, epoch(opt(v, "snapshotAt")))


def snaps(paths):
    """The kept snapshots' open issues (each number as jq -r writes it) and their limits, [(top, built)]: the highest
    issue number each names (open or landed; None for none) and its snapshotAt in epoch seconds (None when it does not
    read). Each project of a group has its own snapshot and its own numbers, so each snapshot is a limit of its own (bug:
    beta's #20 was the limit for alpha too). (None, []) when no issue is judged: no snapshot, or one with no open list to
    read (open null: gh did not list them) or that does not read, as its record may hold any issue open (bug: alpha's
    open null let beta's 10:10 ET snapshot judge its #12)."""
    ids, lims = set(), []
    for p in paths:
        try:
            vs = values(common._read(p))
            arrs = [g(v, "open", "issues") for v in vs]
        except (Bad, JqError):
            return None, []
        if not any(isinstance(a, list) for a in arrs):
            return None, []
        for v, a in zip(vs, arrs):
            opened, bound = issue_range(v, a if isinstance(a, list) else [])
            ids.update(opened)
            lims.append(bound)
    return (ids, lims) if paths else (None, [])


def closed(n, ids, lims, at):
    """Whether issue #n is judged (each snapshot built after the line's minute ended, or naming a number at or above
    n) and no snapshot holds it open. An issue above a snapshot's top, on a line written after that snapshot was built,
    may be filed after it, so its absence there says nothing (bug: #1840, filed 15 min after the snapshot, was named
    "no longer open"). A snapshot that names no issue has no top, so only its time can say (bug: alpha's empty snapshot
    let its #12, filed after it, be named "no longer open")."""
    for top, built in lims:
        if not (at is not None and built is not None and at + 60 <= built or top is not None and int(n) <= top):
            return False
    return bool(lims) and n not in ids


def onorigin(sha, mains):
    """Whether a branch of origin (refs/remotes/origin/*, as last fetched) holds the commit, in one of the checkouts
    on this machine of the Foreman's projects (each project's ledger() checkout). A commit no checkout has, or a sha
    that names none, is not. Bug: with the belt on a host, the record's main is the host's path, so no checkout was
    read."""
    for m in mains:
        refs = common._out(["git", "-C", m, "for-each-ref", "--format=%(refname)", "refs/remotes/origin"]) or ""
        for ref in refs.split("\n"):
            if ref and ref != "refs/remotes/origin/HEAD" and subprocess.run(
                    ["git", "-C", m, "merge-base", "--is-ancestor", sha, ref], stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode == 0:
                return True
    return False


def rmpaths(text):
    """The paths the text says to remove, ~ as $HOME, sorted, once each. Each line is read alone, as grep reads it: a
    path never runs on into the next line."""
    out = set()
    for m in (m for x in text.split("\n") for m in RMPATH.finditer(x)):
        p = re.split(r"[ \t]+", m.group(0).strip(" \t"))[-1].removesuffix(".")
        out.add(os.environ.get("HOME", "") + p[1:] if p.startswith("~") else p)
    return sorted(out)


def lost(text):
    """The paths of rmpaths that are gone: not here, and, with an ssh build host, not there either (none judged when
    it does not answer in 10 s)."""
    miss = [p for p in rmpaths(text) if p and not os.path.exists(p)]
    host = common.host_ssh()
    if not miss or not host:
        return miss
    rc, gone = common.askrun("for p in " + " ".join(shlex.quote(p) for p in miss)
                             + " ; do [ -e \"$p\" ] || printf '%s\\n' \"$p\"; done", 10)
    gone = gone.split("\n")
    return [p for p in miss if p in gone] if rc == 0 else []


def et(s):
    """A "YYYY-MM-DD HH:MM" time of New York in epoch seconds; None for one that does not read or that the clock
    skips."""
    try:
        tz = zoneinfo.ZoneInfo("America/New_York")
        d = datetime.datetime.strptime(s, "%Y-%m-%d %H:%M")
    except (ValueError, zoneinfo.ZoneInfoNotFoundError):
        return None
    t = int(d.replace(tzinfo=tz).timestamp())
    return t if datetime.datetime.fromtimestamp(t, tz).replace(tzinfo=None) == d else None


def why(line, ids, lims, at, mains, gone):
    """Why the open line's wait is over: each issue no longer open, commit on origin, path gone."""
    out = []
    for grp in waits(line) if ids is not None else []:
        if grp and all(closed(n, ids, lims, at) for n in grp):
            out += [w for w in dict.fromkeys(f"#{n} is no longer open" for n in grp) if w not in out]
    for m in sorted({x.group(0) for x in SHA.finditer(line)}):
        # The match ends with the character after the sha (a space, a period, a backtick) or with the line: cut it first.
        s = m if re.match(r"[0-9a-fA-F]", m[-1]) else m[:-1]
        s = s.rsplit(" ", 1)[-1].removeprefix("`")
        out += [f"{s} is on origin"] if onorigin(s, mains) else []
    return out + [f"{p} is gone" for p in rmpaths(line) for x in gone if x == p]


def overlines(text):
    mine = common.mine(quiet=True) or []
    # The snapshot of each project mine names, not the files on disk: a project of the group with no snapshot yet can
    # own the issue, and a project that left the group does not (bug: with only beta's snapshot, alpha's new #13 was
    # named "no longer open").
    ids, lims = snaps([f"{common.FD}/conveyor-snapshot-{r}.json" for r, _ in mine if r])
    mains = [m for m in (common.ledger(r, x) for r, x in mine) if m is not None]
    gone, res, itemat = lost(text), [], None
    for line in text.split("\n"):
        # The time of the item the line is in: an indented line continues the item above it, so it has that item's
        # time (bug: `after #12 lands` on a continuation of a dated item was let through as written after the snapshot).
        if not re.match(r"\s", line):
            m = ITEM.match(line)
            itemat = et(m.group(1)) if m else None
        # An owed-check line is not over when its issue lands: the check is still to do.
        w = [] if common.owed_is(line) else why(line, ids, lims, itemat, mains, gone)
        res += [f'"{line[:50]}": ' + ", ".join(w)] if w else []
    return "; ".join(res)
