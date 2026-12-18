# SPDX-License-Identifier: Apache-2.0
"""The state of the claims (lib/claim.sh says what a claim is and how a card waits): each card's claim (<card>.claim
in the cards folder), the landing turn (land.turn) and the order of the cards that wait on one card (after). claim.sh decides what a card waits on; this module writes what follows via exclusive temp files and atomic replacement, under the lock on the card records file (locked(), lib/records.sh): claim.sh holds
it as it runs this module, and a Python caller names that file (lock=) for the call to take it (pylib/locks.py).
Usage: state.py <command> <cards folder> <arg>...
  read <path>                                claimread() (lib/claim.sh): prints the claim JSON object, empty if missing
  live <card>                                claim()'s other live claims (live()), its files the JSON list on stdin
  claim <card> <worktree> <pid> <kh> <kn> <away> <apart>   the end of claim(); on stdin its files' JSON list, its wait
  giveway <card> <worktree> <kind> <cap>     giveway(); kind fixing, fix, red or empty. Exit 1: it did not give way
  turnon                                     the card that has the landing turn; exit 1 when none, 3 when unsafe/corrupt
  turntake <card> <pid>                      turntake(); exit 1 when another card has the turn
  turnfree <card>                            turnfree()
  waiting <card>                             each card waits() names: the cards orderfix() reads readysince() of
  orderfix <card> <order> <ms> <rdy>         orderfix(), the card records on stdin
Exit 2 on a call this module does not understand, naming the argument; 1 when a file could not be read or written
(for turnon: 1 when none has it, 3 when land.turn or its claim is unsafe or corrupt).
"""
import contextlib
import functools
import glob
import json
import os
import sys

from .. import locks, nofollow
from ..snapshot import procs
from ..state import dumps, objects
from ..tables import flushed
from .args import DIGITS, ID, KIND, NUM, PID, Refused, js, pair, rdyarg, word

NONE = {"for": []}  # claim()'s give-way of a card that did not give way
LIMIT = 1_048_576  # max bytes for one .claim or land.turn record


class UnsafeState(OSError):
    """A claim or landing-turn file is unsafe (symlink, FIFO, hard link, oversized) or corrupt."""


def locking(f):
    """f run under the lock on the file a Python caller names (lock=); a call from claim.sh holds it and names none."""
    @functools.wraps(f)
    def call(*args, lock=None, **kwargs):
        with locks.held(lock) if lock is not None else contextlib.nullcontext():
            return f(*args, **kwargs)
    return call


def load(path, *, strict=False):
    """The JSON object in the single-link regular file at path, bounded to LIMIT bytes without following symlinks.
    None when missing (and on corrupt/non-object JSON unless strict is True); raises UnsafeState on unsafe files."""
    folder, name = os.path.split(path)
    try:
        with nofollow.directory(folder) as fd:
            raw = nofollow.read_regular_file(fd, name, LIMIT, label="claim state")
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as exc:
        raise UnsafeState(str(exc)) from exc
    try:
        o = json.loads(raw.decode("utf-8"))
    except ValueError as exc:
        if strict:
            raise UnsafeState(f"claim state {path!r}: invalid JSON") from exc
        return None
    if not isinstance(o, dict):
        if strict:
            raise UnsafeState(f"claim state {path!r}: expected a JSON object")
        return None
    return o


def put(path, o):
    """o written whole to path, one line as jq -c writes it, via an exclusive temp file and atomic replacement."""
    folder, name = os.path.split(path)
    data = (dumps(o) + "\n").encode("utf-8")
    if len(data) > LIMIT:
        raise UnsafeState(f"claim state {path!r}: exceeds {LIMIT}-byte cap")
    try:
        with nofollow.directory(folder) as fd:
            nofollow.replace_atomic(fd, name, data, sync=flushed, prefix=".claim-", check_existing=True, label="claim state")
    except (OSError, ValueError) as exc:
        raise UnsafeState(str(exc)) from exc


def alive(pid, started=None):
    """Whether the process runs (matching started when recorded, rejecting zombies and reused PIDs)."""
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return False
    if started is not None:
        return isinstance(started, str) and bool(started) and procs.alive(pid, started)
    try:
        return os.kill(pid, 0) is None
    except OSError:
        return False


def shares(a, b):
    """Whether two lists of files have one in common: jq's (a - (a - b)) != []."""
    return any(x in b for x in a)


def path(cards, card, ext):
    return os.path.join(cards, card + ext)


def files(cards, ext):
    """(card, path) of each <card><ext> file of the cards folder, by name."""
    return [(os.path.basename(p)[: -len(ext)], p) for p in sorted(glob.glob(os.path.join(glob.escape(cards), "*" + ext)))]


def claims(cards, skip):
    """Each live claim but skip's, the card named in it (card): its process runs and its files are a list."""
    out = []
    for card, p in files(cards, ".claim"):
        c = load(p)
        if card != skip and c is not None and isinstance(c.get("paths"), list) and alive(c.get("pid"), c.get("started")):
            out.append(dict(c, card=card))
    return out


def common(paths, mine):
    """The files of paths that mine holds, in the order of paths: jq's paths - (paths - mine)."""
    m = {p for p in mine if isinstance(p, str)}
    return [p for p in paths if isinstance(p, str) and p in m]


def live(cards, card, mine):
    """claim()'s other claims: each live claim but card's (claims()), each with the files of mine it holds (shared,
    common())."""
    return [dict(c, shared=common(c["paths"], mine)) for c in claims(cards, card)]


def record(pid, paths, wait, kh, kn, away):
    """claim()'s claim: its pid (and start time when available), files and held, then what it keeps of the claim before it
    (kh when held, kn when not). Not held: the card it waits on (on, for orderfix()), the card it lands after when
    orderfix() fixed its turn (after), and its give-way, back."""
    st = procs.started(pid)
    head = {"pid": pid, **({"started": st} if st else {}), "paths": paths}
    if "on" not in wait:
        return {**head, "held": True, **kh}
    c = {**head, "held": False, **kn}
    for k in ("on", "after"):
        if isinstance(wait.get(k), str) and ID.fullmatch(wait[k]):
            c[k] = wait[k]
    if away != NONE:
        c.update(away, back=True)
    return c


def mark(cards, card, fit):
    """card's claim marked passed (as jq's `. + {passed: true} | del(.fit)`), or with fit marked fit too unless it was
    passed before and not fit; nothing when it is not one JSON object."""
    p = path(cards, card, ".claim")
    c = load(p) if ID.fullmatch(card) else None
    if c is None:
        return
    if fit:
        c.update(fit=c.get("passed") is not True or c.get("fit") is True, passed=True)
    else:
        c["passed"] = True
        c.pop("fit", None)
    put(p, c)


@locking
def claim(cards, card, wt, pid, paths, wait, kh, kn, away, apart):
    """The end of claim() (lib/claim.sh), its wait decided (wait: {on, ...} when it waits, else {past, fit}): the claims
    an ordered card went past (past) marked passed, those only a ready card went past (fit) fit too; its own claim
    written (record()), its change (<worktree>.cpatch.new) to <worktree>.cpatch; and each claim away that shares a file
    with it, names no card yet and is not of a card whose change applies with its own (apart), named on it (to: its
    issue, toCard), for the Board."""
    if "on" not in wait:
        for o in wait.get("past", []):
            mark(cards, o, False)
        for o in wait.get("fit", []):
            mark(cards, o, True)
    os.replace(wt + ".cpatch.new", wt + ".cpatch")
    put(wt + ".claim", record(pid, paths, wait, kh, kn, away))
    n = card.rsplit("-", 1)[-1]
    if "on" in wait or not n.isascii() or not n.isdigit():
        return
    for o, p in files(cards, ".claim"):
        c = load(p)
        if o == card or o in apart or c is None or c.get("away") is not True or c.get("to") is not None:
            continue
        if isinstance(c.get("paths"), list) and shares(c["paths"], paths):
            c["to"], c["toCard"] = int(n), card
            put(p, c)


def _turn_pid(t):
    p = t.get("pid")
    if isinstance(p, str) and p.isascii() and p.isdigit():
        p = int(p)
    if not isinstance(p, int) or isinstance(p, bool) or p <= 0:
        raise UnsafeState("land.turn: invalid pid")
    return p


def _load_turn(cards):
    """land.turn as a validated dict, or None when missing; raises UnsafeState when unsafe or corrupt."""
    t = load(os.path.join(cards, "land.turn"), strict=True)
    if t is None:
        return None
    c = t.get("card")
    if not isinstance(c, str) or not ID.fullmatch(c):
        raise UnsafeState("land.turn: invalid card")
    p = _turn_pid(t)
    s = t.get("started")
    if s is not None and (not isinstance(s, str) or not s):
        raise UnsafeState("land.turn: invalid started")
    return {"card": c, "pid": p, **({"started": s} if s is not None else {})}


@locking
def turnon(cards):
    """The card that has the landing turn: its process runs (matching started when recorded) and its claim is a regular
    file. None when no card has it; raises UnsafeState when land.turn or its claim is unsafe or corrupt."""
    t = _load_turn(cards)
    if t is None or not alive(t["pid"], t.get("started")):
        return None
    try:
        with nofollow.directory(cards) as fd:
            os.close(nofollow.open_regular(fd, t["card"] + ".claim", label="claim state"))
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as exc:
        raise UnsafeState(str(exc)) from exc
    return t["card"]


@locking
def turntake(cards, card, pid):
    """The landing turn taken by card, recording process start identity when available; False when another card has it."""
    if turnon(cards) not in (None, card):
        return False
    st = procs.started(pid)
    put(os.path.join(cards, "land.turn"), {"card": card, "pid": pid, **({"started": st} if st else {})})
    return True


@locking
def turnfree(cards, card, pid=None, started=None):
    """card's landing turn ended: land.turn removed when it names card and matches the recorded owner identity."""
    t = _load_turn(cards)
    if t is None or t["card"] != card:
        return False
    if pid is not None and t["pid"] != pid:
        return False
    ts = t.get("started")
    if ts is not None:
        if started is not None:
            if started != ts:
                return False
        elif procs.started(t["pid"]) != ts:
            return False
    try:
        with nofollow.directory(cards) as fd:
            os.unlink("land.turn", dir_fd=fd)
    except FileNotFoundError:
        return False
    except (OSError, ValueError) as exc:
        raise UnsafeState(str(exc)) from exc
    return True


@locking
def giveway(cards, card, wt, kind, cap):
    """giveway() of lib/claim.sh (its comment says when a card gives way): False when it did not give way. A give-way
    of kind red goes past the cap."""
    p = wt + ".claim"
    c = load(p, strict=True)
    if c is not None:
        turnfree(cards, card, pid=c.get("pid"), started=c.get("started"))
    else:
        turnfree(cards, card)
    s = kind == "red"
    if s and c is not None and c.get("away") is True:
        c[kind] = True
        put(p, c)
        return False
    g = 0 if c is None or c.get("gave") is None else c["gave"]
    if c is None or c.get("held") is not True or isinstance(g, bool) or not isinstance(g, (int, float)) or not (g < cap or s):
        return False
    mine = c.get("paths")
    f = [o["card"] for o in claims(cards, card)
         if o.get("held") is not True and o.get("away") is not True and isinstance(mine, list) and shares(o["paths"], mine)]
    kept = {"started": c["started"]} if "started" in c else {}
    put(p, {"pid": c.get("pid"), **kept, "paths": mine, "held": False, "away": True, "gave": g + 1, "for": f, "to": None,
            "fixing": kind == "fixing", "fix": kind == "fix", "red": kind == "red"})
    return True


def waits(c, card):
    """Whether claim c waits on card for its files (on) with no place in the order (after)."""
    return c.get("held") is not True and c.get("on") == card and c.get("after") is None


def ranks(order, lines):
    """rank(<card>): the place in the order of the issue of the card's picked line (the order's length when it has
    none), and at(<card>): the place of its picked line in the card records (1e9 when none)."""
    first, at = {}, {}
    for o in objects((l,) for l in lines):
        if o.get("step") == "picked" and isinstance(o.get("card"), str):
            first.setdefault(o["card"], o.get("issue"))
            at.setdefault(o["card"], len(at))
    def rank(c):
        i = first.get(c)
        return order.index(i) if i is not None and i in order else len(order)
    return rank, lambda c: at.get(c, 1e9)


@locking
def orderfix(cards, card, order, ms, rdy, lines):
    """orderfix() of lib/claim.sh (its comment says how the order is fixed), with ms when the tests of card passed
    (None: they have not) and rdy {card: since} of the waiting cards that are ready: (card, the card it lands after)
    of each card that joined the order, its claim naming that card (after)."""
    o = [c for c in claims(cards, card) if c.get("held") is not True]
    rank, at = ranks(order, lines)
    def fit(c):
        return c in rdy and rank(c) == rank(card) and (ms is None or ms > rdy[c])
    chain = []  # the cards in the order after card already, each after the one before it (100 at most)
    while len(chain) < 100:
        x = [c for c in o if c.get("after") == (chain[-1]["card"] if chain else card)][:1]
        if not x:
            break
        chain += x
    out = []
    for c in sorted((c for c in o if waits(c, card) and not fit(c["card"])), key=lambda c: (rank(c["card"]), at(c["card"]))):
        a = ([x["card"] for x in chain if shares(x["paths"], c["paths"])] or [card])[-1]
        chain.append(c)
        if ID.fullmatch(c["card"]) and ID.fullmatch(a):
            c0 = load(path(cards, c["card"], ".claim"))
            if c0 is None:
                raise OSError(f"card {c['card']}: its claim could not be read")
            put(path(cards, c["card"], ".claim"), dict(c0, after=a))
            out.append((c["card"], a))
    return out


def records():
    """The card records' lines, on stdin."""
    return sys.stdin.read().splitlines()


def show(v):
    for x in v:
        print(x)
    return 0


def read_cmd(p):
    """Print the claim JSON object at p, or nothing when missing; raise UnsafeState when unsafe or corrupt."""
    o = load(p, strict=True)
    if o is not None:
        print(dumps(o))
    return 0


def turnon_cmd(cards):
    c = turnon(cards)
    return show([c]) if c else 1


def turnfree_cmd(cards, card):
    turnfree(cards, card)
    return 0


FIXED = "conveyor: card {} lands after card {}: the order of the cards that wait on card {} is fixed as it starts its Test step"
CALLS = {  # each command: its count of arguments, and its call, which gives the exit code
    "read": (1, lambda d, a: read_cmd(a[0])),
    "claim": (7, lambda d, a: claim(d, word(a[0], "card"), a[1], int(word(a[2], "pid", PID)), *pair(sys.stdin.read()),
                                    js(a[3], "kh", dict), js(a[4], "kn", dict), js(a[5], "away", dict), js(a[6], "apart", list)) or 0),
    "live": (1, lambda d, a: print(dumps(live(d, word(a[0], "card"), js(sys.stdin.read(), "paths", list)))) or 0),
    "turnon": (0, lambda d, a: turnon_cmd(d)),
    "orderfix": (4, lambda d, a: show(FIXED.format(x, y, a[0]) for x, y in orderfix(
        d, word(a[0], "card"), js(a[1], "order", list), float(word(a[2], "ms", NUM)) if a[2] else None, rdyarg(a[3]), records()))),
    "giveway": (4, lambda d, a: 0 if giveway(d, word(a[0], "card"), a[1], word(a[2], "kind", KIND), int(word(a[3], "cap", DIGITS))) else 1),
    "turntake": (2, lambda d, a: 0 if turntake(d, word(a[0], "card"), int(word(a[1], "pid", PID))) else 1),
    "turnfree": (1, lambda d, a: turnfree_cmd(d, word(a[0], "card"))),
    "waiting": (1, lambda d, a: show(c["card"] for c in claims(d, word(a[0], "card")) if waits(c, a[0]))),
}


def main(argv):
    if len(argv) < 2 or argv[0] not in CALLS or len(argv) - 2 != CALLS[argv[0]][0]:
        print("claim state: usage: state.py <command> <cards folder> <arg>... (see its usage)", file=sys.stderr)
        return 2
    try:
        return CALLS[argv[0]][1](argv[1], argv[2:])
    except Refused as e:
        print(f"claim state: {argv[0]}: {e}", file=sys.stderr)
        return 2
    except UnsafeState as e:
        print(f"claim state: {argv[0]}: {e}", file=sys.stderr)
        return 3 if argv[0] == "turnon" else 1
    except OSError as e:
        print(f"claim state: {argv[0]}: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
