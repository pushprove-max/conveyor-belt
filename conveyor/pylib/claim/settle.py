# SPDX-License-Identifier: Apache-2.0
"""The merge of a card's change onto main at its landing claim (settle(), lib/claim.sh, says when it runs and what
follows each outcome): the move of the staged change onto main, the check that a merge changed only its conflicts
(inconflicts()) and the git and text work of the fast resolver (fastfit()), which calls pylib/fastfit.py in this
process, and the give-way of a card a session fits onto main. Each merge reads the merge drivers of the repository's
own .gitattributes alone: no file, a test file either, is given a merge driver of the engine's (a union merge of two
cases added at one place left a test file with both, which git calls clean: issue 2994).
Programs of their own: git alone (a change's id is made as cardpatch() of lib/claim.sh makes it, with git);
the judge call stays in claim.sh, between fastprep and fastapply. A merge that leaves a change whose tests did not
pass takes its test pass off <worktree>.ready under <worktree>.ready.lock (pylib/locks.py), as tested() writes it;
giveway takes the lock on the card records file it is given, as claim() writes each claim under it. settle() runs
each call outside that lock: no other call takes it.

Usage: python3 -S -m pylib.claim <cards folder> <command> <arg>...
  move, markers and fastapply also take trailing screenshot exclusions from mockupexcludes().
  move <worktree> <onto> <old>                     settle()'s move of the staged change onto <onto>; exit below
  inconflicts <worktree> <tree> <conflicts>        inconflicts(); exit 0 when the change is inside them, else 1
  markers <worktree> <conflicts>                   the files of <conflicts> whose staged change adds a conflict
                                                   marker, one a line; exit 1 when one does, 0 when none does
  fastprep <worktree> <folder> <onto> <conflicts>  the merge marked diff3 style, its files kept in <folder>, the
                                                   worktree back on <onto>; prints the judge's prompt. Exit 1: none
  fastapply <worktree> <folder> <tree>             the judge's answer (<worktree>.judge) in place of each conflict,
                                                   staged; <worktree>.fastfit written, the test pass taken off
                                                   <worktree>.ready. Exit 1: it does not fit
  giveway <card> <worktree> <cap> <records file>   giveway() with no kind, under the lock on <records file>. Exit 1:
                                                   it did not give way
A list (<conflicts>) is one name a line. move exits 0 when the patch applied as it is, 3 when a clean three-way merge
left the same change, 5 when conflicts are left
(stdout: the merge with its markers, a tree, then the files that conflict, one a line; the worktree is on <onto>), 6
when the change could not be moved onto <onto> and 7 when the merge could not be cleared (stdout: git's words). Exit 2
on a call this module does not understand, naming the argument.
"""
import contextlib
import os
import re
import shutil
import subprocess
import sys

from .. import fastfit, locks
from . import state as cs
from .args import DIGITS, Refused, word

MOVED, MERGED, CONFLICTS, NOMOVE, NOCLEAR = 0, 3, 5, 6, 7
DIFF3 = ("merge.conflictStyle=diff3",)
# A conflict marker that a merge left on an added line.
MARKER = re.compile(rb"^\+(<{7}|\|{7}|={7}|>{7})( |$)", re.MULTILINE)
# The lines of a `git diff -U0` of one file that inconflicts() reads; any other line (a mode change, a binary change)
# is a change outside the conflicts.
DIFFLINE = re.compile(rb"^(diff --git |index |--- |\+\+\+ |@@ |[-+\\])")
LEAD = re.compile(rb"[+-]?[0-9]+")


def git(wt, *args, conf=()):
    """git -C <wt> [-c <conf>]... <args>, its stdin empty: the CompletedProcess, stdout and stderr as bytes."""
    c = [x for kv in conf for x in ("-c", kv)]
    return subprocess.run(["git", "-C", wt, *c, *args], stdin=subprocess.DEVNULL, capture_output=True, check=False)


def ok(wt, *args, conf=()):
    return git(wt, *args, conf=conf).returncode == 0


def lines(text):
    """The names of a list argument or file, one a line; an empty line names nothing."""
    return [x for x in text.split("\n") if x]


def gone(path):
    with contextlib.suppress(FileNotFoundError):
        os.remove(path)


def cardpatch(wt):
    """cardpatch() of lib/claim.sh, with git alone: the id of the change staged at wt, as diffid() (lib/portable.sh)
    makes it of its `git diff -U0`: the hash of its lines but the @@ and index ones, so the ids the engine keeps
    (testedhere()) are the same. "" when git fails or the change is empty."""
    d = git(wt, "diff", "--cached", "--binary", "--no-renames", "-U0", "HEAD", "--")
    if d.returncode:
        return ""
    ls = d.stdout.split(b"\n")
    if ls[-1] == b"":
        ls.pop()
    kept = b"".join(x + b"\n" for x in ls if not x.startswith((b"@@", b"index ")))
    if not kept:
        return ""
    r = subprocess.run(["git", "-C", wt, "hash-object", "--stdin"], input=kept, capture_output=True, check=False)
    return r.stdout.decode().strip() if r.returncode == 0 else ""


def untested(wt):
    """<wt>.ready without its test pass (readyput "<wt>" 'del(.tested)', lib/claim.sh, else its removal), under
    <wt>.ready.lock, the lock that tested() and readyrm() take: a merge's change is not the one whose tests passed.
    Nothing when it has none."""
    p = wt + ".ready"
    if not os.path.exists(p):
        return
    with locks.held(p + ".lock"):
        if not os.path.exists(p):
            return
        r = cs.load(p)
        try:
            if r is None:
                raise OSError("not one JSON object")
            r.pop("tested", None)
            cs.put(p, r)
        except OSError:
            gone(p)


def num(b):
    """awk's number of the bytes b: its leading integer, 0 when it has none."""
    m = LEAD.match(b)
    return int(m.group()) if m else 0


def inside(marked, diff):
    """Whether each hunk of diff (a `git diff -U0` of one file) lies inside a conflict of marked, the file as the merge
    left it: from a `<<<<<<< ` line to its `>>>>>>> ` line, a line added just before or after one counting as inside.
    A diff with no hunk, or with a line of another kind, is not."""
    spans, a = [], 0
    for i, line in enumerate(marked.split(b"\n"), 1):
        if line.startswith(b"<<<<<<< "):
            a = i
        elif line.startswith(b">>>>>>> ") and a:
            spans.append((a, i))
            a = 0
    parts = diff.split(b"\n")
    if parts[-1] == b"":
        parts.pop()
    hunks = 0
    for line in parts:
        if not DIFFLINE.match(line):
            return False
        if line.startswith(b"@@ "):
            f = line.split()
            o = f[1][1:].split(b",") if len(f) > 1 else [b""]
            b, c = num(o[0]), num(o[1]) if len(o) > 1 else 1
            hunks += 1
            if not any((s <= b and b + c - 1 <= e) if c else (s - 1 <= b <= e) for s, e in spans):
                return False
    return hunks > 0


def inconflicts(wt, tree, conflicts):
    """Whether the change staged at wt differs from tree (a merge with its conflict markers) only inside its conflicts,
    in the files of the list conflicts (inconflicts(), lib/claim.sh)."""
    r = git(wt, "diff", "--cached", "--name-only", "--no-renames", "-z", tree, "--")
    if r.returncode:
        return False
    for f in (os.fsdecode(n) for n in r.stdout.split(b"\0") if n):
        if f not in conflicts:
            return False
        marked = git(wt, "show", f"{tree}:{f}").stdout
        if not inside(marked, git(wt, "diff", "--cached", "--no-renames", "--no-color", "-U0", tree, "--", ":(literal)" + f).stdout):
            return False
    return True


def markers(wt, conflicts, *excludes):
    """The files of the list conflicts whose change, all of wt's staged against its HEAD (main), adds a conflict-marker
    line (MARKER): a fitting session that left one did not fit (settle(), lib/claim.sh). Prints them, one a line: exit
    1 when there is one, 0 when there is none, 3 when git could not stage or diff the change (git's words)."""
    r = git(wt, "add", "-A", "--", *excludes)
    if r.returncode:
        words(r)
        return 3
    left = []
    for f in conflicts:
        r = git(wt, "diff", "--cached", "--no-renames", "--no-color", "-U0", "HEAD", "--", ":(literal)" + f)
        if r.returncode:
            words(r)
            return 3
        if MARKER.search(r.stdout):
            left.append(f)
    print("\n".join(left))
    return 1 if left else 0


def words(r):
    """What a failed git call said, for the block reason that settle() writes."""
    print((r.stdout + r.stderr).decode(errors="replace").rstrip("\n"))


def move(wt, onto, old, *excludes):
    """settle()'s move of the change staged at wt onto onto (the usage gives its exits). The change goes to
    <wt>.patch and old, the commit it was made on, to <wt>.base, which goes once the change is on onto; a list of the
    fast resolver's from an earlier move (<wt>.fastfit) goes first. A conflict, in a test file too, is left to the fast
    resolver or the session that fits the change (exit 5)."""
    patch = wt + ".patch"
    gone(wt + ".fastfit")
    cid = cardpatch(wt)
    d = git(wt, "diff", "--cached", "--binary", "--no-renames")
    if d.returncode:
        words(d)
        return NOMOVE
    with open(patch, "wb") as f:
        f.write(d.stdout)
    with open(wt + ".base", "w", encoding="utf-8") as f:
        f.write(old + "\n")
    r = git(wt, "reset", "-q", "--hard", onto)
    if r.returncode:
        words(r)
        return NOMOVE
    if ok(wt, "apply", "--index", patch):
        gone(wt + ".base")
        return MOVED
    # A three-way merge that leaves no conflict and the same change: only the lines around the card's own moved.
    if ok(wt, "apply", "--3way", "--index", patch) and cid and cardpatch(wt) == cid:
        gone(wt + ".base")
        return MERGED
    cf = [os.fsdecode(n) for n in git(wt, "diff", "--name-only", "--diff-filter=U", "-z").stdout.split(b"\0") if n]
    mt = ""
    if cf and ok(wt, "add", "-A", "--", *excludes):
        t = git(wt, "write-tree")
        mt = t.stdout.decode().strip() if t.returncode == 0 else ""
    r = git(wt, "reset", "-q", "--hard", onto)
    if r.returncode:
        words(r)
        return NOCLEAR
    print(mt)
    print("\n".join(cf))
    return CONFLICTS


def fastprep(wt, folder, onto, conflicts):
    """The fast resolver's first half (fastfit(), lib/claim.sh): the merge again, its conflicts marked diff3 style, the
    files that conflict kept in <folder>/t (their list in <folder>/files) before the worktree goes back on onto for the
    judge call; prints the judge's prompt (pylib/fastfit.py). False when a file could not be kept or no conflict is
    found."""
    listing = os.path.join(folder, "files")
    with open(listing, "w", encoding="utf-8") as f:
        f.write("\n".join(conflicts) + "\n")
    git(wt, "apply", "--3way", "--index", wt + ".patch", conf=DIFF3)
    for name in conflicts:
        to = os.path.join(folder, "t", name)
        os.makedirs(os.path.dirname(to), exist_ok=True)
        shutil.copyfile(os.path.join(wt, name), to)
    if not ok(wt, "reset", "-q", "--hard", onto):
        return False
    fastfit.prompt(os.path.join(folder, "t"), listing)
    return True


def fastapply(wt, folder, tree, *excludes):
    """The fast resolver's second half: the merge again, the judge's answer (<wt>.judge) written in place of each
    conflict (pylib/fastfit.py), all of it staged. It fits when no conflict marker is added, the change differs from
    tree (the merge with its markers) only inside the conflicts (inconflicts()), and a change is left. Its tree and the
    files it merged then go to <wt>.fastfit: `tree<TAB><id>`, then a name a line (testkeep(), lib/testrun.sh)."""
    listing = os.path.join(folder, "files")
    with open(listing, encoding="utf-8") as f:
        conflicts = lines(f.read())
    git(wt, "apply", "--3way", "--index", wt + ".patch", conf=DIFF3)
    fastfit.apply(wt, os.path.join(folder, "t"), listing, wt + ".judge")
    if (not ok(wt, "add", "-A", "--", *excludes) or MARKER.search(git(wt, "diff", "--cached", "-U0").stdout)
            or not inconflicts(wt, tree, conflicts) or ok(wt, "diff", "--cached", "--quiet")):
        return False
    t = git(wt, "write-tree")
    try:
        if t.returncode:
            raise OSError("its tree could not be written")
        with open(wt + ".fastfit", "w", encoding="utf-8") as f:
            f.write(f"tree\t{t.stdout.decode().strip()}\n" + "".join(n + "\n" for n in conflicts))
    except OSError:
        gone(wt + ".fastfit")
    untested(wt)
    return True


def giveway(cards, card, wt, cap, lock):
    """The fitting path's give-way (giveway(), lib/claim.sh): card's claim given up while a session fits it onto main,
    under the lock on the card records file lock (locked(), lib/records.sh), which claim() writes each claim under."""
    return cs.giveway(cards, card, wt, "", cap, lock=lock)


def rev(text, what):
    """A commit or tree argument: refused when it is empty or reads as an option of git."""
    if not text or text.startswith("-"):
        raise Refused(f"{what}: not a commit or tree: {text[:200]!r}")
    return text


def code(b):
    return 0 if b else 1


CALLS = {  # each command: its count of arguments, and its call (cards folder, args, mine), which gives the exit code
    "move": (3, lambda d, a, m: move(m(a[0]), rev(a[1], "onto"), rev(a[2], "old"), *a[3:])),
    "inconflicts": (3, lambda d, a, m: code(inconflicts(m(a[0]), rev(a[1], "tree"), lines(a[2])))),
    "markers": (2, lambda d, a, m: markers(m(a[0]), lines(a[1]), *a[2:])),
    "fastprep": (4, lambda d, a, m: code(fastprep(m(a[0]), m(a[1]), rev(a[2], "onto"), lines(a[3])))),
    "fastapply": (3, lambda d, a, m: code(fastapply(m(a[0]), m(a[1]), rev(a[2], "tree"), *a[3:]))),
    "giveway": (4, lambda d, a, m: code(giveway(m(d), word(a[0], "card"), m(a[1]), int(word(a[2], "cap", DIGITS)), m(a[3])))),
}


def main(argv, mine=lambda p: p):
    """The call argv, [<cards folder>, <command>, <arg>...] (see the usage); mine checks each path it is given
    (daemon.mine() in the daemon)."""
    command = argv[1] if len(argv) >= 2 else ""
    count = CALLS[command][0] + 2 if command in CALLS else 0
    extra = argv[count:]
    if (not count or len(argv) < count
            or (extra and command not in ("move", "markers", "fastapply"))
            or any(not s.startswith(":(exclude,literal)") for s in extra)):
        print("claim settle: usage: python3 -S -m pylib.claim <cards folder> <command> <arg>... (see "
              f"pylib/claim/settle.py); the commands: {' '.join(CALLS)}", file=sys.stderr)
        return 2
    try:
        return CALLS[argv[1]][1](argv[0], argv[2:], mine)
    except Refused as e:
        print(f"claim settle: {argv[1]}: {e}", file=sys.stderr)
        return 2
    except (OSError, ValueError, UnicodeDecodeError) as e:
        print(f"claim settle: {argv[1]}: {e}", file=sys.stderr)
        return 1
