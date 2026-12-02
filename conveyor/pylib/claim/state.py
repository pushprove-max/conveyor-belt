# SPDX-License-Identifier: Apache-2.0
"""The state of the claims (lib/claim.sh says what a claim is and how a card waits): each card's claim (<card>.claim
in the cards folder), the landing turn (land.turn), a batch's marks (<card>.batch) and the order of the cards that
wait on one card (after). claim.sh decides what a card waits on; this module writes what follows, each file to
<file>.new and then over <file>, under the lock on the card records file (locked(), lib/records.sh): claim.sh holds
it as it runs this module, and a Python caller names that file (lock=) for the call to take it (pylib/locks.py).
Usage: state.py <command> <cards folder> <arg>...
  live <card>                                claim()'s other live claims (live()), its files the JSON list on stdin  claim <card> <worktree> <pid> <kh> <kn> <away> <apart>   the end of claim(); on stdin its files' JSON list, its wait
  giveway <card> <worktree> <kind> <cap>     giveway(); kind fixing, fix, red or empty. Exit 1: it did not give way
  turnon                                     the card that has the landing turn; exit 1 when none has it
  turntake <card> <pid>                      turntake(); exit 1 when another card has the turn
  turnfree <card>                            turnfree()
  waiting <card>                             each card waits() names: the cards orderfix() reads readysince() of
  orderfix <card> <order> <ms> <rdy>         orderfix(), the card records on stdin
  gather <card> <worktree> <pid> <max> <order>   gather() after its turn is taken, the card records on stdin
Exit 2 on a call this module does not understand, naming the argument; 1 when a file could not be read or written.
"""
import contextlib
import functools
import glob
import json
import os
import subprocess
import sys

from .. import locks
from ..state import dumps, objects
from .args import DIGITS, ID, KIND, NUM, PID, Refused, js, pair, rdyarg, word

NONE = {"for": []}  # claim()'s give-way of a card that did not give way


def locking(f):
    """f run under the lock on the file a Python caller names (lock=); a call from claim.sh holds it and names none."""
    @functools.wraps(f)
    def call(*args, lock=None):
        with locks.held(lock) if lock is not None else contextlib.nullcontext():
            return f(*args)
    return call


def load(path):
    """The JSON object in the file at path; None when it is missing or not one JSON object."""
    try:
        with open(path, encoding="utf-8") as f:
            o = json.load(f)
    except (OSError, ValueError):
        return None
    return o if isinstance(o, dict) else None


def put(path, o):
    """o written whole to path, one line as jq -c writes it: to <path>.new, then moved over it."""
    with open(path + ".new", "w", encoding="utf-8") as f:
        f.write(dumps(o) + "\n")
    os.replace(path + ".new", path)


def alive(pid):
    """Whether the process runs, as kill -0 tells it (one of another user does not)."""
    try:
        return isinstance(pid, int) and not isinstance(pid, bool) and pid > 0 and os.kill(pid, 0) is None
    except OSError:
        return False


def shares(a, b):
    """Whether two lists of files have one in common: jq's (a - (a - b)) != []."""
    return any(x in b for x in a)


def jqkey(v):
    """v's place in jq's order (sort_by, unique): null, false, true, numbers, strings, arrays, objects."""
    if v is None or isinstance(v, bool):
        return (0 if v is None else 1 + v,)
    if isinstance(v, (int, float)):
        return (3, v)
    if isinstance(v, str):
        return (4, v)
    return (5, tuple(jqkey(x) for x in v)) if isinstance(v, list) else (6, dumps(v))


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
        if card != skip and c is not None and isinstance(c.get("paths"), list) and alive(c.get("pid")):
            out.append(dict(c, card=card))
    return out


def stacked(cards, o, card):
    """Whether card o is stacked on card: its worktree on the stack's base (stackto()), the HEAD git reads there."""
    s = load(path(cards, o, ".stack"))
    if s is None or s.get("on") != card:
        return False
    r = subprocess.run(["git", "-C", path(cards, o, ""), "rev-parse", "HEAD"], capture_output=True, text=True, check=False)
    return s.get("base") == r.stdout.strip()


def common(paths, mine):
    """The files of paths that mine holds, in the order of paths: jq's paths - (paths - mine)."""
    m = {p for p in mine if isinstance(p, str)}
    return [p for p in paths if isinstance(p, str) and p in m]


def live(cards, card, mine):
    """claim()'s other claims: each live claim but card's (claims()) and those of a card stacked on card (it lands
    after card), each with the files of mine it holds (shared, common())."""
    return [dict(c, shared=common(c["paths"], mine)) for c in claims(cards, card) if not stacked(cards, c["card"], card)]


def record(pid, paths, wait, kh, kn, away):
    """claim()'s claim: its pid, files and held, then what it keeps of the claim before it (kh when held, kn when not).
    Not held: turn when it waits on the card with the landing turn, the card it waits on (on, for orderfix()), the
    card it lands after when orderfix() fixed its turn (after), and its give-way, back."""
    if "on" not in wait:
        return {"pid": pid, "paths": paths, "held": True, **kh}
    c = {"pid": pid, "paths": paths, "held": False, **kn}
    if wait.get("turn") is True:
        c["turn"] = True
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


@locking
def turnon(cards):
    """The card that has the landing turn: its process runs and its claim is there. None when no card has it."""
    t = load(os.path.join(cards, "land.turn")) or {}
    c, p = t.get("card"), t.get("pid")
    if isinstance(p, str) and p.isascii() and p.isdigit():
        p = int(p)
    return c if isinstance(c, str) and c and alive(p) and os.path.exists(path(cards, c, ".claim")) else None


@locking
def turntake(cards, card, pid):
    """The landing turn taken by card; False when another card has it."""
    if turnon(cards) not in (None, card):
        return False
    put(os.path.join(cards, "land.turn"), {"card": card, "pid": pid})
    return True


@locking
def turnfree(cards, card):
    """card's landing turn ended: land.turn removed when it names card."""
    t = os.path.join(cards, "land.turn")
    if (load(t) or {}).get("card") == card:
        os.remove(t)


def forced(cards, card, kind):
    """Whether a give-way of kind goes past the cap: red, or a fix round while a card is stacked on card (stackto())."""
    if kind == "red":
        return True
    return kind in ("fixing", "fix") and any((load(p) or {}).get("on") == card for _, p in files(cards, ".stack"))


@locking
def giveway(cards, card, wt, kind, cap):
    """giveway() of lib/claim.sh (its comment says when a card gives way): False when it did not give way."""
    turnfree(cards, card)
    p = wt + ".claim"
    c = load(p)
    s = forced(cards, card, kind)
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
    put(p, {"pid": c.get("pid"), "paths": mine, "held": False, "away": True, "gave": g + 1, "for": f, "to": None,
            "fixing": kind == "fixing", "fix": kind == "fix", "red": kind == "red"})
    return True


def waits(c, card):
    """Whether claim c waits on card for its files (on; not turn) with no place in the order (after)."""
    return c.get("held") is not True and c.get("on") == card and c.get("after") is None and c.get("turn") is not True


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


def joinable(c, held):
    """Whether a batch may take the card of claim c: it waits (not held, passed, or away unless back), no batch took
    it, its tests passed and it may land with others (ready: not alone), and no card holds a file of it."""
    r = c["ready"]
    return (c.get("held") is not True and c.get("passed") is not True and (c.get("away") is not True or c.get("back") is True)
            and not c["taken"] and isinstance(r, dict) and r.get("tested") is True and r.get("alone") is not True
            and not shares(c["paths"], held))


@locking
def gather(cards, card, wt, pid, most, order, lines):
    """gather() of lib/claim.sh after its turn is taken (its comment says which cards a batch takes): the batch's cards
    in order, the card among them, each other one marked taken, the card's claim on the batch's files; [] when it
    takes no other card."""
    me, r = load(wt + ".claim"), load(wt + ".ready")
    if me is None or r is None or not isinstance(me.get("paths"), list):
        raise OSError(f"card {card}: its claim or its ready record is not one JSON object with its files")
    gone = {o.get("card") for o in objects((l,) for l in lines) if o.get("step") in ("landed", "closed", "blocked")}
    o = [c for c in claims(cards, card) if c["card"] not in gone]
    for c in o:
        c.update(ready=load(path(cards, c["card"], ".ready")), taken=os.path.exists(path(cards, c["card"], ".batch")),
                 stack=(load(path(cards, c["card"], ".stack")) or {}).get("on"))  # the card it is stacked on (stackto())
    held = [p for c in o if c.get("held") is True for p in c["paths"]]
    def rank(c):
        i = (c["ready"] or {}).get("issue")
        return order.index(i) if i is not None and i in order else len(order)
    pick = sorted((c for c in o if joinable(c, held)), key=lambda c: jqkey([rank(c), c["ready"].get("since")]))
    ps, b = list(me["paths"]), []
    while len(b) < most - 1:
        i = next((i for i, c in enumerate(pick) if c.get("turn") is True or shares(c["paths"], ps)), None)
        if i is None:
            break
        ps += pick[i]["paths"]
        b.append(pick.pop(i))
    if not b:
        return []
    batch = [{"card": card, "paths": me["paths"], "ready": r, "stack": None}, *b]
    ids = [c["card"] for c in batch]
    cs = [c["card"] for c in sorted(batch, key=lambda c: jqkey([c["stack"] in ids, rank(c), (c["ready"] or {}).get("since")]))]
    put(wt + ".claim", dict(me, paths=[v for _, v in sorted({jqkey(p): p for p in ps}.items())]))
    for m in cs:
        if m != card:
            put(path(cards, m, ".batch"), {"by": card, "pid": pid})
    return cs


def records():
    """The card records' lines, on stdin."""
    return sys.stdin.read().splitlines()


def show(v):
    for x in v:
        print(x)
    return 0


FIXED = "conveyor: card {} lands after card {}: the order of the cards that wait on card {} is fixed as it starts its Test step"
CALLS = {  # each command: its count of arguments, and its call, which gives the exit code
    "claim": (7, lambda d, a: claim(d, word(a[0], "card"), a[1], int(word(a[2], "pid", PID)), *pair(sys.stdin.read()),
                                    js(a[3], "kh", dict), js(a[4], "kn", dict), js(a[5], "away", dict), js(a[6], "apart", list)) or 0),
    "live": (1, lambda d, a: print(dumps(live(d, word(a[0], "card"), js(sys.stdin.read(), "paths", list)))) or 0),    "turnon": (0, lambda d, a: show([turnon(d)]) if turnon(d) else 1),
    "orderfix": (4, lambda d, a: show(FIXED.format(x, y, a[0]) for x, y in orderfix(
        d, word(a[0], "card"), js(a[1], "order", list), float(word(a[2], "ms", NUM)) if a[2] else None, rdyarg(a[3]), records()))),
    "giveway": (4, lambda d, a: 0 if giveway(d, word(a[0], "card"), a[1], word(a[2], "kind", KIND), int(word(a[3], "cap", DIGITS))) else 1),
    "turntake": (2, lambda d, a: 0 if turntake(d, word(a[0], "card"), int(word(a[1], "pid", PID))) else 1),
    "turnfree": (1, lambda d, a: turnfree(d, word(a[0], "card")) or 0),
    "waiting": (1, lambda d, a: show(c["card"] for c in claims(d, word(a[0], "card")) if waits(c, a[0]))),
    "gather": (5, lambda d, a: show(gather(d, word(a[0], "card"), a[1], int(word(a[2], "pid", PID)),
                                           int(word(a[3], "max", DIGITS)), js(a[4], "order", list), records()))),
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
    except OSError as e:
        print(f"claim state: {argv[0]}: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
