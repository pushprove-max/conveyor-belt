# SPDX-License-Identifier: Apache-2.0
"""The control record's read and write, as lib/control.sh's ctlread(), ctlcheck() and ctlput() make them, byte for
byte: the record read is the defaults' keys under the file's (jq's `*`), each field of its type (load_control(),
pylib/controlrecord.py, read from pylib/schema.py) and checked whole (unwhole(), checks.py), and printed as jq -c
prints it (dump()); a record changed is written whole beside the file and moved into place, and each hold it drops
gets a line in the hold log. A record with no file, or an empty one, is the defaults.

The reader is an allowlist. A number is kept when it is at most 2^53 either way, and either has at most 15
significant digits or is a value a double holds exactly (a smaller one but 0 is not kept). Such a number written with
a fraction or an exponent, or -0, is kept with its text as jq writes it back (Num: 50.0, 5E+1); with those bounds, jq's
tests of it and Python's agree. A record that holds any other number is refused, with the place of that number named.
Text that is not UTF-8, a lone surrogate, and anything ctlcheck() refuses, are refused too.

The write runs under the caller's records' lock (locked(), lib/records.sh), as ctlput() does: it does not take that
lock, since a second flock of that file from the same caller would wait for ever. It takes the control record's own
lock (CONTROL.lock), as ctlput() does, unless the caller holds it (`control pause`: ctllocked(), lib/control.sh).
ctlput()'s sync (CTLSYNC) stays the caller's (ctlsync(), lib/control.sh).
"""
import contextlib
import json
import math
import os
import re
import subprocess
import time
from datetime import datetime, timedelta, timezone
from decimal import Decimal

from .. import locks, tables
from ..cardruns import epoch
from ..schema import SchemaError, load_control
from .checks import isnum, lanes, unwhole

UTC = timezone(timedelta(0))  # datetime.UTC needs Python 3.11
# The most a number of the record may be, either way: past it jq compares two numbers as the same double.
BIG = 2**53
# The most significant digits of a number a double does not hold exactly (DBL_DIG): two such numbers, and such a
# number and a whole one, compare as doubles as they do as decimals. The least such a number but 0 may be.
DIGITS = 15
LEAST = Decimal("1e-300")


class Refused(Exception):
    """A record or an action this module does not take: the line for stderr, and the exit (1: a record that does not
    read or cannot be written; 2: a bad action or argument, which changes nothing)."""

    def __init__(self, msg, code=1):
        super().__init__(msg)
        self.code = code


class Odd:
    """A number of a shape the reader does not keep (see the module's usage), with its text as written."""

    def __init__(self, text):
        self.text = text


class Num(float):
    """A number written with a fraction or an exponent, or -0, kept (number()): its value, and its text as jq 1.7 and
    later write it back while it is not changed (decNumber's, which Decimal's str is: 50.0, 5E+1, 1.00 for 100e-2)."""
    text: str

    def __new__(cls, d):
        n = super().__new__(cls, float(d))
        n.text = str(d)
        return n

    def __repr__(self):
        return self.text

    __str__ = __repr__


def number(text):
    """A JSON number as this reader keeps it (the module's usage): an int when it is written as one, else a Num; Odd
    for any other."""
    if re.fullmatch("-?[0-9]+", text) and text != "-0":
        return int(text) if abs(int(text)) <= BIG else Odd(text)
    d = Decimal(text)
    exact = d == 0 or (abs(d) >= LEAST and (len(d.normalize().as_tuple().digits) <= DIGITS or Decimal(float(d)) == d))
    return Num(d) if abs(d) <= BIG and exact else Odd(text)


def where(path):
    """A place in the record as jq names it: .rules.P1, .held[2]; . for the record."""
    return "".join(f"[{p}]" if isinstance(p, int) else f".{p}" for p in path) or "."


def plain(v, path=()):
    """v, or Refused naming the first place in it that holds an Odd number or a string with a lone surrogate."""
    if isinstance(v, Odd):
        raise Refused(f"{where(path)} is {v.text}: this reader keeps a number only of at most 2^53 either way, with at most "
                      f"{DIGITS} significant digits or a value a double holds exactly")
    if isinstance(v, str):
        try:
            v.encode("utf-8")
        except UnicodeEncodeError as e:
            raise Refused(f"{where(path)} holds a lone surrogate, which is not text") from e
    elif isinstance(v, dict):
        for k, x in v.items():
            plain(k, path)
            plain(x, (*path, k))
    elif isinstance(v, list):
        for i, x in enumerate(v):
            plain(x, (*path, i))
    return v


def load(text):
    """The JSON value of text, read as plain() keeps it; Refused when it is not one whole JSON value."""
    try:
        v = json.loads(text, parse_int=number, parse_float=number, parse_constant=Odd)
    except ValueError as e:
        raise Refused(f"it is not one JSON value: {e}") from e
    return plain(v)


def dump(v):
    """v as jq -c prints it: compact, the keys in their order, text as UTF-8, DEL written as \\u007f as jq writes it, a
    Num as its text, and a double worked out here (nowAsked + 1) as jq prints one: whole, with no fraction."""
    if isinstance(v, dict):
        return "{" + ",".join(f"{dump(k)}:{dump(x)}" for k, x in v.items()) + "}"
    if isinstance(v, list):
        return "[" + ",".join(dump(x) for x in v) + "]"
    if isinstance(v, Num):
        return v.text
    if type(v) is float:
        return str(int(v)) if v.is_integer() and abs(v) <= BIG else repr(v)
    return json.dumps(v, ensure_ascii=False).replace("\x7f", "\\u007f")


def merge(a, b):
    """jq's a * b: b's keys over a's, a value that is an object in both merged the same way, a's keys first."""
    out = dict(a)
    for k, v in b.items():
        out[k] = merge(out[k], v) if isinstance(out.get(k), dict) and isinstance(v, dict) else v
    return out


def readfile(path):
    """The bytes of the file at path; b"" when it is not there."""
    try:
        with open(path, "rb") as f:
            return f.read()
    except FileNotFoundError:
        return b""


def defaults(path):
    """The defaults (control-defaults.json), which ctlread() reads as CTL0."""
    try:
        d = load(readfile(path).decode("utf-8"))
    except (OSError, UnicodeDecodeError, Refused) as e:
        raise Refused(f"conveyor: the control record's defaults, {path}, cannot be read: {e}") from e
    if not isinstance(d, dict):
        raise Refused(f"conveyor: the control record's defaults, {path}, are not a JSON object")
    d.pop("defaults", None)  # Model defaults stay out of the control record, as in lib/control.sh.
    return d


def rule_maps(record):
    """Rules objects in record, its applied preset, and both sets of values available through Undo."""
    for path in ((), ("preset", "set"), ("preset", "was"), ("preset", "was", "preset", "set")):
        obj = record
        for key in (*path, "rules"):
            obj = obj.get(key) if isinstance(obj, dict) else None
        if isinstance(obj, dict):
            yield obj


def old_picks(record):
    """Include the applied preset and both sets of values available through Undo."""
    for rules in rule_maps(record):
        if rules.get("pick") == "shadow":
            yield rules


def read(path, d, facts):
    """(the record at path as ctlread() reads it, the held list of the file's own text, which ctlput() counts the holds
    it drops from), d the defaults; Refused naming what does not read. facts: the engine's (checks.py)."""
    try:
        raw = readfile(path)
    except OSError as e:
        raise Refused(f"conveyor: {path} cannot be read: {e}") from e
    return parse(raw, path, d, facts)


def parse(raw, path, d, facts):
    """read() of raw, the bytes already read from the record at path (the snapshot reads them before the card
    records: snapcopy(), lib/snapshot.sh)."""
    if not raw:
        return d, []
    try:
        r = load(raw.decode("utf-8"))
        if not isinstance(r, dict):
            raise Refused("it is not a JSON object")
        r.pop("picks", None)
        r.pop("pickBack", None)
        r.pop("noMockup", None)
        if isinstance(r.get("rules"), dict):
            r["rules"].pop("hiddenauthor", None)
            r["rules"].pop("overlap", None)
        for rules in rule_maps(r):
            rules.pop("serena", None)
            if rules.get("pick") == "shadow":
                rules["pick"] = "off"
        c = merge(d, r)
        load_control(c)
        why = unwhole(c, facts)
        if why:
            raise Refused(why)
    except SchemaError as e:
        raise Refused(f"conveyor: {path} is not a whole control record; nothing is picked while it stands: {e}") from e
    except UnicodeDecodeError as e:
        raise Refused(f"conveyor: {path} is not a whole control record; nothing is picked while it stands: it is not UTF-8: {e}") from e
    except Refused as e:
        raise Refused(f"conveyor: {path} is not a whole control record; nothing is picked while it stands: {e}") from e
    migrate_parents(c, os.path.dirname(path), facts.get("repo"))
    return c, r.get("held") or []


def clock(raw):
    """Now as jq's todate writes it: the whole seconds of raw (CONVEYOR_NOW) when it is a number, else of the time."""
    t = float(raw) if re.fullmatch(r"-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?", raw or "") else time.time()
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(math.floor(t)))


def holdlog(path, dropped, by, at, err):
    """holdlog(), lib/control.sh: a line {at, issue, by} in the hold log at path for each issue in dropped. One that
    cannot be written is said on err; the record is written already, so it does not fail."""
    try:
        with open(path, "ab") as f:
            f.write("".join(dump({"at": at, "issue": n, "by": by}) + "\n" for n in dropped).encode("utf-8"))
    except OSError:
        holds = ", ".join(f"#{n}" for n in dropped)
        print(f"conveyor: cannot write {path}; the hold of {holds} was dropped by {by} with no line there", file=err)


HELDAT = ".heldat"
HELDATRE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\n")


def holdlists(c):
    """What a hold or a release of the control record c changes: held, startSeen and released, as one text."""
    return json.dumps([c.get("held"), c.get("startSeen"), c.get("released")], sort_keys=True)


def stamp(path, at):
    """ctlstamp(), lib/control.sh: at (clock()), the time of a write that changes holdlists() (or, with none yet, of
    the record's last write: write()), in the file beside the
    record at path (HELDAT), synced to disk before the record is written. The snapshot reads it after the record
    (heldat()), so a time before its list of open issues was read means no hold or release since that read
    (listsseen(), pylib/snapshot/records.py). Refused when it cannot be written or synced: the record is then unchanged."""
    p = path + HELDAT
    try:
        with open(p + ".new", "w", encoding="utf-8") as f:
            f.write(at + "\n")
        os.replace(p + ".new", p)
    except OSError as e:
        raise Refused(f"conveyor: cannot write {p}; the control record is unchanged") from e
    if tables.syncfile(p) != 0:
        raise Refused(f"conveyor: {p} could not be synced to disk; the control record is unchanged")


def filetime(path, at):
    """The time of the last write of the file at path, as clock() writes it; at when it has none (no file)."""
    try:
        return clock(str(os.stat(path).st_mtime))
    except OSError:
        return at


def heldat(path):
    """The time (epoch seconds) stamp() keeps beside the control record at path; None when there is none. ValueError,
    naming the file and its line, when it is not one line of a time as clock() writes it, or cannot be read."""
    p = path + HELDAT
    try:
        with open(p, encoding="utf-8", errors="replace") as f:
            t = f.read(64)
    except FileNotFoundError:
        return None
    except OSError as e:
        raise ValueError(f"conveyor: {p} cannot be read: {e}") from None
    at = epoch(t[:-1]) if HELDATRE.fullmatch(t) else None
    if at is None:
        raise ValueError(f"conveyor: {p}: line 1 is {t.split(chr(10))[0][:40]!r}, not a time as YYYY-MM-DDTHH:MM:SSZ")
    return at


def write(path, old, rec, held, log, err, lockheld=False):
    """ctlput(), lib/control.sh, but its sync: the record rec at path, printed by dump(), unless that is old, the
    record as read (dump()). held: the file's own held list (read()); each issue of it rec does not hold is logged
    (holdlog()), log being (its path, by, at). A record whose holdlists() differ from old's is stamped (stamp()) at at
    first; one with the same lists and no stamp yet (a record from before stamps) at the file's own time (filetime()),
    which its lists are no newer than. Bug: `control cap` after an upgrade left no stamp and made the file newer than a
    list read before it, so the snapshot kept a closed issue in startSeen (listsseen(), pylib/snapshot/records.py).
    Returns the record printed; Refused when it cannot be written, and the record is then unchanged.
    The write is made under the control record's own lock (ctllocked(), lib/control.sh; not taken again when the
    caller holds it: lockheld, the key ctlheld, as the daemon has not the caller's CTLHELD), and keeps the mode on disk as ctlput() does (keepmode())."""
    if isinstance(rec, dict) and ("handHeld" in rec or "planHeld" in rec):
        handheld(rec)
    new = dump(rec)
    if new == old:
        return new
    try:
        was = json.loads(old)
    except (TypeError, ValueError):
        was = None
    with contextlib.ExitStack() as s:
        if not lockheld:
            try:
                s.enter_context(locks.held(path + ".lock"))
            except OSError as e:
                raise Refused(f"conveyor: the control record's lock {path}.lock could not be taken; nothing changed") from e
        return written(path, old, was, rec, held, log, err)


def keepmode(path, was, rec):
    """The mode and pauseUntil on disk put in rec, when they differ from the record as read (was) and rec keeps the
    ones read: a `control pause` saved after the writer's read (it takes no card records' lock) is not undone. A writer
    that sets the mode or pauseUntil itself wins. Return the disk record for migration reporting."""
    try:
        disk = json.loads(readfile(path))
    except (OSError, ValueError):
        return
    if not isinstance(was, dict) or not isinstance(disk, dict):
        return
    if rec.get("mode") != was.get("mode"):
        return disk
    dm, dp = disk.get("mode"), disk.get("pauseUntil")
    if isinstance(dm, str) and dm != was.get("mode"):
        rec["mode"] = dm
    if (dp is None or isinstance(dp, str)) and dp != was.get("pauseUntil") and rec.get("pauseUntil") == was.get("pauseUntil"):
        rec["pauseUntil"] = dp
    return disk


def written(path, old, was, rec, held, log, err):
    """write() under the control record's lock."""
    disk = keepmode(path, was, rec)
    new = dump(rec)
    if not isinstance(was, dict) or holdlists(was) != holdlists(rec):
        stamp(path, log[2])
    elif not os.path.exists(path + HELDAT):
        stamp(path, filetime(path, log[2]))
    keep = rec.get("held") or []
    dropped = [n for n in held if isnum(n) and n not in keep]
    try:
        with open(path + ".new", "wb") as f:
            f.write(new.encode("utf-8") + b"\n")
        os.replace(path + ".new", path)
    except OSError as e:
        raise Refused(f"conveyor: cannot write {path}; the control record is unchanged") from e
    if any(old_picks(disk)):
        print(f"conveyor: {path}: Pick settings was Shadow. Conveyor reads it as Off.", file=err)
    if dropped:
        holdlog(log[0], dropped, log[1], log[2], err)
    return new


# The actions: each one changes the record c as control() does, given its name a, its args and the caller's options o
# (pylib/control/__init__.py), or is Refused with 2 and changes nothing.
ISSUE = re.compile("[1-9][0-9]{0,8}")
PERCENT = re.compile("100|[1-9][0-9]?|off")


def bad(a, args):
    raise Refused(f"conveyor: control {a} {' '.join(args)}: not an action with arguments it takes (conveyor.sh control "
                  "shows them); nothing changed", 2)


def issues(a, args):
    """args as issue numbers; Refused when there are none, or one is not an issue number."""
    if not args or not all(ISSUE.fullmatch(x) for x in args):
        bad(a, args)
    return [int(x) for x in args]


PAUSE_FOR = re.compile(r"([1-9][0-9]{0,3})([mh])")
PAUSE_UTC = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
PAUSE_HHMM = re.compile(r"([01][0-9]|2[0-3]):([0-5][0-9])")


def pausefor(val, now, cmd):
    """--for <N>m (1-1440) or <N>h (1-168) as UTC ISO-8601; Refused (2) for any other value."""
    m = PAUSE_FOR.fullmatch(val)
    if not m:
        raise Refused(f"conveyor: {cmd} --for {val}: expected <N>m (1-1440) or <N>h (1-168); nothing changed", 2)
    n, unit = int(m[1]), m[2]
    if (unit == "m" and n > 1440) or (unit == "h" and n > 168):
        raise Refused(f"conveyor: {cmd} --for {val}: must be 1-1440m or 1-168h; nothing changed", 2)
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now + n * (60 if unit == "m" else 3600)))


def pauseat(val, now, cmd):
    """--until <YYYY-MM-DDTHH:MM:SSZ|HH:MM> (UTC) as UTC ISO-8601; Refused (2) for any other value."""
    if PAUSE_UTC.fullmatch(val):
        try:
            target = int(datetime.strptime(val, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC).timestamp())
        except ValueError as e:
            raise Refused(f"conveyor: {cmd} --until {val}: not a valid UTC timestamp; nothing changed", 2) from e
        if target <= now:
            raise Refused(f"conveyor: {cmd} --until {val}: must be in the future; nothing changed", 2)
        if target > now + 7 * 86400:
            raise Refused(f"conveyor: {cmd} --until {val}: must be within 7 days; nothing changed", 2)
        return val
    m = PAUSE_HHMM.fullmatch(val)
    if not m:
        raise Refused(f"conveyor: {cmd} --until {val}: expected YYYY-MM-DDTHH:MM:SSZ or HH:MM (UTC); nothing changed", 2)
    cur = datetime.fromtimestamp(now, UTC)
    target = int(cur.replace(hour=int(m[1]), minute=int(m[2]), second=0, microsecond=0).timestamp())
    if target <= now:
        target += 86400
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(target))


def pauseuntil(args, clock_raw=None, cmd="control pause"):
    """args for `pause` ([] or [--for <N>m|<N>h] or [--until <YYYY-MM-DDTHH:MM:SSZ|HH:MM>]) as a UTC ISO-8601
    pauseUntil string, or None for a plain pause; Refused (2) for any other shape, range or date."""
    if not args:
        return None
    if len(args) != 2 or args[0] not in ("--for", "--until"):
        raise Refused(f"conveyor: {cmd} {' '.join(args)}: expected --for <N>m|<N>h or --until <YYYY-MM-DDTHH:MM:SSZ|HH:MM>; nothing changed", 2)
    now = epoch(clock(clock_raw))
    return pausefor(args[1], now, cmd) if args[0] == "--for" else pauseat(args[1], now, cmd)


def mode(c, a, args, o):
    """pause [--for <N>m|<N>h | --until <UTC|HH:MM>], resume or stop; plain pause, resume and stop clear pauseUntil,
    and resume clears the sign-in pause too."""
    if a != "pause":
        if args:
            bad(a, args)
        c["mode"] = {"resume": "run", "stop": "stop"}[a]
        c["pauseUntil"] = None
        if a == "resume":
            c["signin"] = None
        return
    c["pauseUntil"] = pauseuntil(args, o.get("clock"))
    c["mode"] = "pause"


def lanelist(text, o, edit):
    """text as a list of lanes, as `control lanes` takes one (at most lanesmax, each a list of lanekinds with none
    twice); with edit, as `control lanes edit` takes one (1 to lanesmax items, each such a lane or null). None when it
    is not one."""
    try:
        v = json.loads(text)
    except ValueError:
        return None
    shape = type(v) is list and (bool(v) or not edit) and all((edit and x is None) or (type(x) is list and all(type(k) is str for k in x)) for x in v)
    # The kinds, each once, and the length: checks.lanes(), each null (an edit's lane kept) as an empty lane.
    return v if shape and lanes([x or [] for x in v], o) else None


def cap(c, a, args, o):
    """cap <1-100|off> [keep]: a lower cap drops the lanes past it; with keep, a cap that would drop a lane with kinds
    is refused. cap <n> keep edit <lanes> from <lanes> (the Board's Undo of a lower cap) also makes `lanes edit <lanes>
    from <lanes>` (lib/control.sh) in the same write, as `cap <n> keep` then that edit: refused whole when the record's
    lanes are not the from list, or when the cap with keep is refused, so a save made since never leaves one of the two
    made alone. The edit is not cut to the cap: a lane saved past it before the cap was lowered comes back with it."""
    six = len(args) == 6 and args[1:3] == ["keep", "edit"] and args[4] == "from"
    if not (six or (len(args) in (1, 2) and args[1:] in ([], ["keep"]))) or not PERCENT.fullmatch(args[0]):
        bad(a, args)
    n = o["cap0"] if args[0] == "off" else int(args[0])
    ls = c.get("lanes")
    # keep reads the lanes in force, before the edit (`cap <n> keep` runs first).
    cut = [f"Card {i + 1}" for i, lane in enumerate(ls or []) if i >= n and lane]
    if six:
        e, w = lanelist(args[3], o, True), lanelist(args[5], o, False)
        if e is None or w is None:
            bad(a, args)
        if (ls or []) != w:
            raise Refused(f"conveyor: control cap {args[0]} keep edit: the lanes are {dump(ls or [])} now, not {args[5]}: they changed since; nothing changed", 2)
        r = ls or []
        ls = [x if x is not None else r[i] if i < len(r) else [] for i, x in enumerate(e)] + r[len(e):]
    if args[1:] and cut:
        raise Refused(f"conveyor: control cap {args[0]} keep: it would cut the kinds of {', '.join(cut)} (control lanes); nothing changed", 2)
    c["cap"] = None if args[0] == "off" else n
    if ls is not None:
        c["lanes"] = ls if six else ls[:n]


def guard(c, a, args, o):
    if len(args) != 1 or not PERCENT.fullmatch(args[0]):
        bad(a, args)
    key = {"guard": "guard", "guard-5h": "guard5h", "codex-guard": "codexGuard", "codex-guard-5h": "codexGuard5h"}[a]
    c[key] = None if args[0] == "off" else int(args[0])


def hold(c, a, args, o):
    """The issues held; their entries of released go, unless a split holds them as its umbrella (o's holdby is split)
    or a card's question does (ask): the entry keeps the sum of the text the owner said yes to, which the split's parts,
    and the card given back after the answer, read (relbody(), lib/pick.sh). A plan parent joins held, startSeen
    and planHeld in one write so the Board never calls it new."""
    v = issues(a, args)
    c["held"] = sorted({*c["held"], *v})
    if o.get("holdby") in ("split", "ask"):
        return
    c["released"] = {k: x for k, x in c["released"].items() if k not in args}
    if o.get("holdby") in ("plan", "tracker"):
        c["startSeen"] = sorted({*c["startSeen"], *v})
    if o.get("holdby") == "plan":
        handheld(c, plan=v)
    elif o.get("holdby") == "tracker":
        handheld(c, new=v)
    elif o.get("holdby") == "owner":
        handheld(c, hand=v)


def handheld(c, hand=(), plan=(), new=()):
    """Keep one origin per hold. Like ctlwrite(), forget both origins on release or closure."""
    held = set(c.get("held") or [])
    for key, add, remove in (("handHeld", hand, plan), ("planHeld", plan, hand)):
        nums = sorted(({*(c.get(key) or []), *add} - set(remove) - set(new)) & held)
        # An empty planHeld distinguishes current owner holds from legacy mixed holds.
        if nums or (key == "planHeld" and c.get("handHeld") and (hand or key in c)):
            c[key] = nums
        else:
            c.pop(key, None)


def rulings_log(main=None):
    """Use the picker logger's Foreman folder, including its project group resolution."""
    override = os.environ.get("CONVEYOR_RULING_LOG")
    if override:
        return override
    engine = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    lib = os.path.join(engine, "guards", "lib", "rulings.sh")
    env = dict(os.environ, CONVEYOR_MAIN=main) if main else None
    result = subprocess.run(["bash", "-c", '. "$1" && rulings_log', "_", lib],
                            env=env, stdout=subprocess.PIPE, text=True, check=False)
    if result.returncode:
        raise OSError(f"cannot locate the Foreman ruling log (rulings_log exited {result.returncode})")
    return result.stdout.rstrip("\n")


def owner_holds(path, repo):
    """Count legacy rulings without a project and scoped rulings for this project."""
    for line, raw in enumerate(readfile(path).splitlines(), 1):
        try:
            row = json.loads(raw)
        except ValueError as e:
            raise Refused(f"conveyor: {path} line {line}: {e}") from e
        if not isinstance(row, dict):
            raise Refused(f"conveyor: {path} line {line}: expected a ruling object")
        if row.get("repo", repo) != repo or row.get("source") != "dashboard" or row.get("void"):
            continue
        words = str(row.get("question")).split()
        if words[:3] == ["Board", "control:", "hold"]:
            yield from (int(n) for n in words[3:] if ISSUE.fullmatch(n))


def migrate_parents(c, folder, repo, opened=None):
    """Older plan filings used handHeld. Snapshot adoption sees parts before issues.json is updated."""
    if not c.get("handHeld") or "planHeld" in c:
        return
    path = os.path.join(folder, "issues.json")
    try:
        if opened is None:
            raw = readfile(path)
            if not raw:
                return
            opened = json.loads(raw)
            if not isinstance(opened, list) or not all(isinstance(x, dict) and isnum(x.get("number")) for x in opened):
                raise ValueError("expected a list of numbered issues")
        parents = {x["number"] for x in opened if isinstance(x.get("parts"), list) and x["parts"]}
        parents.intersection_update(c["handHeld"])
        if not parents:
            return
        path = "the Foreman ruling log"
        path = rulings_log()
        parents.difference_update(owner_holds(path, repo))
        # Mixed handHeld records predate the move of Board rulings to the Foreman folder.
        if parents and not os.environ.get("CONVEYOR_RULING_LOG"):
            path = os.path.expanduser("~/.claude/rulings/conveyor.jsonl")
            parents.difference_update(owner_holds(path, repo))
    except (OSError, ValueError) as e:
        raise Refused(f"conveyor: cannot read parent holds from {path}: {e}") from e
    if parents:
        handheld(c, plan=parents)


def dated(c, v, o):
    """The owner's release: each issue of v the record holds (each of v when o's unlabeled is set, or each in o's
    benefit) dated in released, with the sum of its body (o's sums, relsums()) when it has one."""
    if o.get("sums") is None:
        raise Refused("conveyor: control release: the owner's release needs the sums of the bodies it dates (sums=); nothing changed", 2)
    t = clock(o.get("clock"))
    bf = o.get("benefit") or ()
    add = {}
    for n in v:
        if n in c["held"] or o.get("unlabeled") or n in bf:
            s = o["sums"].get(str(n))
            add[str(n)] = t if s is None else {"at": t, "sum": s}
    c["released"] = {**c["released"], **add}


def nowlist(c, v, o):
    """control now: the issue or card id joins now, which keeps only its open issues and the card ids that count (o's
    open: a shut card's leaves). Keep request order and the issue read cutoff separately from the Board clock."""
    c["now"] = [x for x in c["now"] if x in o["open"]] + list(v)
    since = c.get("nowSince") or {}
    c["nowSince"] = {str(x): since[str(x)] for x in c["now"] if str(x) in since}
    c["nowSince"][str(v[0])] = clock(o.get("clock"))
    c["nowAsked"] = (c.get("nowAsked") or 0) + 1
    at = {k: x for k, x in (c.get("nowAt") or {}).items() if int(k) in c["now"]}
    c["nowAt"] = {**at, **{str(n): c["nowAsked"] for n in v if type(n) is not str}}


def release(c, a, args, o):
    """release <issue>..., release --undo <UTC time> <issue>..., now <issue>, and now --undo <UTC time> <issue>...:
    the owner's (no releaseby) dated (dated()); each issue unheld and seen, but o's umbrellas, which the split still
    holds (lib/control.sh: control() releases their parts). --undo removes only released entries (and, for now, now
    entries) still at that UTC time on unheld issues, never adding a hold. now <card id> (a card with no GitHub issue:
    cardidre, ending in -0) only joins now."""
    if args[:1] == ["--undo"]:
        if len(args) < 3 or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", args[1]):
            bad(a, args)
        v = issues(a, args[2:])
        t = args[1]
        rel = c["released"]
        kept = []
        for n in v:
            e = rel.get(str(n))
            at = e.get("at") if isinstance(e, dict) else e
            if n in c["held"] or at != t or (n in c["now"]) != (a == "now"):
                kept.append(f"#{n}")
        if kept:
            what = "Start now" if a == "now" else "release"
            raise Refused(f"conveyor: control {a} --undo: {', '.join(kept)} changed since that {what}; nothing changed", 2)
        drop = {str(n) for n in v}
        c["released"] = {k: x for k, x in rel.items() if k not in drop}
        if a == "now":
            c["now"] = [x for x in c["now"] if x not in v]
            if "nowSince" in c:
                c["nowSince"] = {k: x for k, x in c["nowSince"].items() if k not in drop}
            if "nowAt" in c:
                c["nowAt"] = {k: x for k, x in c["nowAt"].items() if k not in drop}
        return
    if a == "now" and o.get("open") is None:
        raise Refused("conveyor: control now needs the open issues (open=); nothing changed", 2)
    if a == "now" and len(args) == 1 and "\n" not in args[0] and re.search(o["cardidre"], args[0]) and args[0].endswith("-0"):
        if args[0] in c["now"]:
            return
        nowlist(c, args, o)
        return
    v = issues(a, args)
    if a == "now" and len(v) != 1:
        bad(a, args)
    if a == "now" and v[0] in c["now"]:
        return
    if not o.get("releaseby"):
        dated(c, v, o)
    keep = o.get("umbrellas") or []
    cov = [str(n) for n in v if n not in keep and str(n) in c.get("covered", {})]
    ov = o.get("ovlsums")
    if cov and ov is None:
        raise Refused(f"conveyor: control {a}: releasing a covered issue needs the sums of its present text (ovlsums=); nothing changed", 2)
    for k in cov:
        c["covered"].pop(k)
        s = ov.get(k) if ov is not None else None
        if s is not None:
            c.setdefault("ovlBuild", {})[k] = s
        elif "ovlBuild" in c:
            c["ovlBuild"].pop(k, None)
    c["held"] = [x for x in c["held"] if x not in v or x in keep]
    c["startSeen"] = sorted({*c["startSeen"], *v})
    if a == "now":
        nowlist(c, v, o)


def was(c, text, a="order"):
    """order/unpin --was <pins>: Refused unless the record's order is the JSON list of pins text (each a string)."""
    try:
        w = json.loads(text)
    except ValueError:
        w = None
    if type(w) is not list or not all(type(x) is str for x in w):
        raise Refused(f'conveyor: control {a} --was: "{text}" is not a JSON list of pins; nothing changed', 2)
    if [x if type(x) is str else str(x) for x in c["order"]] != w:
        raise Refused(f"conveyor: control {a}: the pins changed since this order was worked out; nothing changed", 2)


def order(c, a, args, o):
    """order [--was <pins>] <issue | card id>...: the whole order, each once; unpin [--was <pins>] <issue | card id>...: those out."""
    if args[:1] == ["--was"]:
        if len(args) < 3:
            bad(a, args)
        was(c, args[1], a)
        args = args[2:]
    if not args:
        bad(a, args)
    pins = []
    for x in args:
        if not ISSUE.fullmatch(x) and ("\n" in x or not re.search(o["cardidre"], x)):
            raise Refused(f'conveyor: control {a}: "{x}" is not an issue number or a card id; nothing changed', 2)
        pins.append(int(x) if ISSUE.fullmatch(x) else x)
    if a == "unpin":
        c["order"] = [x for x in c["order"] if x not in pins]
    else:
        c["order"] = [x for i, x in enumerate(pins) if x not in pins[:i]]
