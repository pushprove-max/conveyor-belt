# SPDX-License-Identifier: Apache-2.0
"""The control record's core actions in Python (part 1 of the port of lib/control.sh's control()): pause, resume,
stop, cap, guard, hold, release, now, order, unpin and rules. Each one reads the record and checks it whole
(core.py: its fields' types by load_control(), pylib/controlrecord.py; checks.py the rest), changes it as control() does (core.py, rules.py), refuses a record whose test rules cannot hold
together (rules.testrulesbad()), and writes it as ctlput() does when it changed, each hold it drops logged. It prints
the record as it now stands. control() (lib/control.sh) runs it for these actions, under the records' lock, after
its own reads of GitHub and before its own side effects; the other actions are control()'s alone.

Usage: python3 -S -m pylib.control <state folder> apply <control file> <defaults file> <key>=<value>... -- <action> [<arg>...]
(the engine runs it as PYMOD does, lib/records.sh; the daemon serves it as the module control, pylib/daemon.py).

The keys, each a value the caller has (the daemon has not the caller's environment):
  cap0, nowmax, lanesmax, lanekinds, cardidre, serena  the engine's facts: CAP0 (lib/paths.sh), NOWMAX, LANESMAX,
                                                       LANEKINDS (a JSON list), CARDIDRE (lib/control.sh) and
                                                       SERENAROLES (lib/serena.sh); each one needed
  holdlog, by                                          the hold log (HOLDLOG) and who a hold this drops is logged as
                                                       dropped by; both needed
  clock, releaseby, unlabeled                          CONVEYOR_NOW, CONVEYOR_RELEASEBY and CONVEYOR_UNLABELED
  sums                                                 for the owner's release and now (no releaseby): relsums()'s
                                                       JSON object
  open                                                 for now: the open issues' numbers (nowrefuse()), a JSON list
  prefix                                               for rules: the pack's area prefix (labels.areaPrefix)

Exit 0 with the record on stdout; 1 when the record does not read or cannot be written; 2 for a bad action, argument
or key, or one refused, and nothing is written. Each refusal is one line on stderr.
"""
import json
import re
import sys

from . import core, rules
from .core import Refused

ACTIONS = {"pause": core.mode, "resume": core.mode, "stop": core.mode, "cap": core.cap, "guard": core.guard,
           "hold": core.hold, "release": core.release, "now": core.release, "order": core.order, "unpin": core.order,
           "rules": rules.rules}
NEEDED = ("cap0", "nowmax", "lanesmax", "lanekinds", "cardidre", "serena", "holdlog", "by")
KEYS = (*NEEDED, "clock", "releaseby", "unlabeled", "sums", "open", "prefix")
USAGE = ("usage: python3 -S -m pylib.control <state folder> apply <control file> <defaults file> <key>=<value>... "
         "-- <action> [<arg>...]")


def value(k, v):
    """The key k's value v as the actions read it; None when it is not of k's shape."""
    if k in ("cap0", "nowmax", "lanesmax"):
        return int(v) if re.fullmatch("[0-9]{1,9}", v) else None
    if k in ("lanekinds", "sums", "open"):
        try:
            x = json.loads(v)
        except ValueError:
            return None
        ok = {"lanekinds": lambda: type(x) is list and all(type(i) is str for i in x),
              "open": lambda: type(x) is list and all(type(i) is int for i in x),
              "sums": lambda: type(x) is dict and all(core.ISSUE.fullmatch(i) and type(s) is str and re.fullmatch("[0-9a-f]{64}", s)
                                                     for i, s in x.items())}[k]()
        return x if ok else None
    return v.split("|") if k == "serena" else v


def options(words):
    """The <key>=<value> words as a dict of the keys' values; Refused (2) for a key not in KEYS, a value not of its
    shape, a key given twice, or a needed key left out."""
    o = {}
    for w in words:
        k, eq, v = w.partition("=")
        if not eq or k not in KEYS or k in o:
            raise Refused(f"pylib.control: {w} is not a <key>=<value> it takes, once each: {' '.join(KEYS)}", 2)
        o[k] = value(k, v)
        if o[k] is None:
            raise Refused(f"pylib.control: {k}={v} is not of the shape the key {k} takes", 2)
    if any(k not in o for k in NEEDED):
        raise Refused(f"pylib.control: each of {' '.join(NEEDED)} is needed", 2)
    return o


def apply(path, dpath, o, a, args, err):
    """The action a with args on the record at path (the defaults at dpath): the record as it now stands, printed as
    ctl() prints it, written when it changed; Refused when it does not read, is refused, or cannot be written."""
    c, held = core.read(path, core.defaults(dpath), o)
    old, before = core.dump(c), rules.trio(c)
    ACTIONS[a](c, a, args, o)
    why = rules.testrulesbad(c, None if rules.namestest(a, args) else before)
    if why:
        raise Refused(f"conveyor: control {a}: {why}; nothing changed", 2)
    return core.write(path, old, c, held, (o["holdlog"], o["by"], core.clock(o.get("clock"))), err)


def main(argv, mine=lambda p: p):
    """The call argv (see the usage); mine checks each path it is given (daemon.mine() in the daemon)."""
    try:
        cut = argv.index("--", 5) if len(argv) > 5 and argv[2] == "apply" and "--" in argv[5:] else -1
        if cut < 0 or cut + 1 >= len(argv) or argv[cut + 1] not in ACTIONS:
            raise Refused(f"{USAGE}\nthe actions: {' '.join(ACTIONS)}", 2)
        o = options(argv[5:cut])
        for p in (argv[1], argv[3], argv[4], o["holdlog"]):
            mine(p)
        print(apply(argv[3], argv[4], o, argv[cut + 1], argv[cut + 2:], sys.stderr))
    except Refused as e:
        print(e, file=sys.stderr)
        return e.code
    return 0


def run(folder, args, mine=lambda p: p):
    """The daemon's call (pylib/daemon.py): main() of the state folder and args."""
    return main(["pylib.control", folder, *args], mine)
