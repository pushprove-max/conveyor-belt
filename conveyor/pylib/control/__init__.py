# SPDX-License-Identifier: Apache-2.0
"""The control record's actions in Python (the port of lib/control.sh's control()): pause, resume, stop, cap, guard,
hold, release, now, order, unpin and rules (part 1), and the seats' and accounts' model, reviewer, judge, tests, fix, test-fix, card,
heals, account and review-account (part 2). Each one reads the record and checks it whole
(core.py: its fields' types by load_control(), pylib/controlrecord.py; checks.py the rest), changes it as control()
does (core.py, rules.py, seats.py, routes.py), refuses a record whose test rules cannot hold
together (rules.testrulesbad()), and writes it as ctlput() does when it changed, each hold it drops logged. It prints
the record as it now stands. control() (lib/control.sh) runs it for these actions, under the records' lock, after
its own reads of GitHub and before its own side effects; the other actions are control()'s alone.

Usage: python3 -S -m pylib.control <state folder> apply <control file> <defaults file> <key>=<value>... -- <action> [<arg>...]
(the engine runs it as PYMOD does, lib/records.sh; the daemon serves it as the module control, pylib/daemon.py).

The keys, each a value the caller has (the daemon has not the caller's environment):
  cap0, nowmax, lanesmax, lanekinds, cardidre  the engine's facts: CAP0 (lib/paths.sh), NOWMAX, LANESMAX,
                                               LANEKINDS (a JSON list) and CARDIDRE (lib/control.sh); each one needed
  holdlog, by                                          the hold log (HOLDLOG) and who a hold this drops is logged as
                                                       dropped by; both needed
  clock, releaseby, unlabeled                          CONVEYOR_NOW, CONVEYOR_RELEASEBY and CONVEYOR_UNLABELED
  holdby                                               for hold: owner for an explicit control hold,
                                                       tracker for a new local issue or a tracker switch,
                                                       split when a split holds its umbrella
                                                       (CONVEYOR_HOLDBY=split), ask for a card's question
                                                       (CONVEYOR_HOLDBY=ask), or plan when plan file --queue
                                                       holds its parent (CONVEYOR_HOLDBY=plan); split and ask
                                                       keep its released entry, plan also adds startSeen and
                                                       planHeld
  sums                                                 for the owner's release and now (no releaseby): relsums()'s
                                                       JSON object
  ovlsums                                              for release and now of an issue held in covered: ovlsums()'s
                                                       JSON object of present [title, body] sha256 sums
  umbrellas                                            for the owner's release: the umbrellas of splits into cards
                                                       (splitrefuse --cards), a JSON list: dated, and still held
  benefit                                              for the owner's release and now: unheld issues held by a
                                                       benefit claim (benefitunheld()), a JSON list: dated in released
  open                                                 for now: the open issues' numbers and the card ids of now
                                                       that count (nowrefuse()), a JSON list
  prefix                                               for rules: the pack's area prefix (labels.areaPrefix)
  reviews                                              for rules: the pack's review.maxReviews and review.minReviews,
                                                       as `<max> <min>` (rules.reviewsbad())
  clinames, efforts                                    for a seat set to a CLI, and a card's seat, the light judge
                                                       or a Self-heals step set to a model: CLINAMES (words) and
                                                       EFFORTS (lib/paths.sh)
  clis                                                 for a seat set to a CLI: the host's report (hostclis())
  catalog                                              for a card's seat, the light judge or a Self-heals step set
                                                       to a model: the model catalogue in force (modelcatalog()), as
                                                       JSON text
  host                                                 for an account named, and each preset action: the host
                                                       file (HOST, lib/paths.sh)
  ctlheld                                              1 when the caller holds the control record's lock
                                                       (CTLHELD, ctllocked(), lib/control.sh): the write does not
                                                       take it again (core.write())

Exit 0 with the record on stdout; 1 when the record does not read or cannot be written; 2 for a bad action, argument
or key, or one refused, and nothing is written. Each refusal is one line on stderr.

`conveyor.sh preset` list, show, diff, apply, putback and undo (presets.py), as lib/preset.sh makes them:
  python3 -S -m pylib.control <state folder> preset <control file> <defaults file> <key>=<value>... -- <action> [<arg>...]
with the keys cap0, nowmax, lanesmax, lanekinds, cardidre and holdlog above (each needed), clock, and those presets.py
names. Its exit is the shell's: 3, with nothing written, when its apply, putback or undo needs top=, 4 when it
needs collab= and 5 when its diff or apply needs boxes= (presets.py).

The seats, routes and accounts a session runs on (seats.py, routes.py), each a question asked with what lib/control.sh
and lib/paths.sh have to work it out, its texts as they have them:
  python3 -S -m pylib.control <state folder> ask <question> <key>=<value>...
  seats a= c= n= e= pick= picks=          seat(): the builder's, reviewer's, judge's, fix's and testFix's seats, each
                                          as JSON ("": none) and ended by a NUL; exit 1 where its input fails
  catalog report=                        modelcatalog()'s per-CLI catalogue, as JSON; exit 1 where it fails
  settings a= c= e= h=                    modelsettings()'s answer, as JSON; null where it fails
  route host= pack= cli= role= now=       proxyroute(): proxy, subscription, or nothing
  cliproxy host= cli=                     cliproxy(): the fallback route of antigravity or opencode, as JSON, or
                                          nothing; exit 1 where the host file or its proxy does not read
  proxyrole proxy= role= cli=             proxyrole() of that proxy: subscription, fallback or proxy; exit 1 where its
                                          roles do not read
  acctgroup cli= model=                   acctgroup(): gemini or third-party for antigravity, else nothing
  routekey route= settings= service= cwd= routekey(): the key, where it was found, and the variable for the shell to
                                          read in the environment Conveyor started in, each ended by a NUL
  codexroute host= role= now=             codexargs()'s route: its base URL, key variable, kind and proxy, each ended by
                                          a NUL; nothing on Codex's own login
  acctdir host= name= home=               acctdir(): the account's folder; exit 1 for a name the host file does not list
  acctenv host= name= home=               acctenv(): the same, else why not on stdout, exit 1
"""
import json
import re
import sys

from . import core, presets, routes, rules, seats
from .core import Refused
from .jq import Fails

ACTIONS = {"pause": core.mode, "resume": core.mode, "stop": core.mode, "cap": core.cap, "guard": core.guard,
           "guard-5h": core.guard, "codex-guard": core.guard, "codex-guard-5h": core.guard,
           "hold": core.hold, "release": core.release, "now": core.release, "order": core.order, "unpin": core.order,
           "rules": rules.rules, "model": seats.seat, "reviewer": seats.seat, "judge": seats.seat, "tests": seats.seat, "relnotes": seats.seat,
           "fix": seats.seat, "test-fix": seats.seat, "card": seats.card, "heals": seats.heals, "audits": seats.audits, "account": routes.account,
           "review-account": routes.account, "account-order": routes.account_order,
           "account-policy": routes.account_policy}
PRESETACTIONS = ("list", "show", "diff", "apply", "putback", "undo")
NEEDED = ("cap0", "nowmax", "lanesmax", "lanekinds", "cardidre", "holdlog", "by")
PRESETNEEDED = ("cap0", "nowmax", "lanesmax", "lanekinds", "cardidre", "holdlog", "presets0", "presets", "presettop",
                "presetrules", "efforts", "clinames", "missing", "host", "suitetag")
KEYS = (*NEEDED, "clock", "releaseby", "unlabeled", "holdby", "sums", "ovlsums", "open", "prefix", "reviews", "clinames", "efforts", "clis", "catalog", "host", "home", "data", "st", "ctlheld",
        "presets0", "presets", "presettop", "presetrules", "missing", "top", "collab", "suitetag", "member", "boxes",
        "umbrellas", "benefit", "repo")
USAGE = ("usage: python3 -S -m pylib.control <state folder> apply|preset <control file> <defaults file> <key>=<value>... "
         "-- <action> [<arg>...] | ask <question> <key>=<value>...")


def value(k, v):
    """The key k's value v as the actions read it; None when it is not of k's shape."""
    if k in ("cap0", "nowmax", "lanesmax", "top"):
        return int(v) if re.fullmatch("[0-9]{1,9}", v) else None
    if k == "member":
        return v if v == "1" else None
    if k == "holdby":
        return v if v in ("split", "ask", "plan", "owner", "tracker") else None
    if k in ("lanekinds", "sums", "ovlsums", "open", "efforts", "clis", "presettop", "presetrules", "collab", "boxes", "umbrellas", "benefit"):
        try:
            x = json.loads(v)
        except ValueError:
            return None
        def iss_sums():
            return type(x) is dict and all(core.ISSUE.fullmatch(i) and type(s) is str and re.fullmatch("[0-9a-f]{64}", s)
                                           for i, s in x.items())
        ok = {"lanekinds": lambda: type(x) is list and all(type(i) is str for i in x),
              "open": lambda: type(x) is list and all(type(i) in (int, str) for i in x),
              "sums": iss_sums,
              "ovlsums": iss_sums,
              "efforts": lambda: type(x) is dict and all(type(e) is list and all(type(i) is str for i in e) for e in x.values()),
              "clis": lambda: type(x) is dict,
              "collab": lambda: type(x) is list and all(type(i) is int for i in x),
              "umbrellas": lambda: type(x) is list and all(type(i) is int for i in x),
              "benefit": lambda: type(x) is list and all(type(i) is int for i in x)}.get(k, lambda: type(x) is list and all(type(i) is str for i in x))()
        return x if ok else None
    if k == "reviews":
        m = re.fullmatch("([1-9][0-9]{0,8}) ([1-9][0-9]{0,8})", v)
        return (int(m[1]), int(m[2])) if m else None
    if k == "clinames":
        return v.split(" ") if re.fullmatch("[a-z]+( [a-z]+)*", v) else None
    if k == "missing":
        return v.split(" ") if re.fullmatch("[a-z]+( [a-z]+)*", v) else [] if v == "" else None
    return v


def options(words, needed=NEEDED):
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
    if any(k not in o for k in needed):
        raise Refused(f"pylib.control: each of {' '.join(needed)} is needed", 2)
    # open's strings are card ids of cards with no GitHub issue (cardidre, ending in -0), as the record's now takes.
    for x in o.get("open") or []:
        if type(x) is str and ("\n" in x or not re.search(o["cardidre"], x) or not x.endswith("-0")):
            raise Refused(f"pylib.control: open= lists {json.dumps(x)}, not a card id of a card with no GitHub issue", 2)
    return o


def nul(xs):
    """Each of the texts xs ended by a NUL, as the shell's mapfile -d '' reads them."""
    return "".join(f"{x}\0" for x in xs)


def line(x):
    """x as jq -r or echo prints it: with a newline; nothing for ""."""
    return f"{x}\n" if x else ""


def settings(q):
    try:
        return line(seats.settings(q["a"], q["c"], q["e"], q["h"]))
    except (Fails, Refused):
        return "null\n"


def account(q, mine, why):
    """acctdir() (why False) or acctenv() (True) of the account q's name: (its folder, else why not, exit)."""
    d = routes.folder(mine(q["host"]), q["name"], q["home"])
    if d is not None:
        return line(d), 0
    return (f"the account {q['name']} this card started on is not in the host file's accounts ({q['host']})\n" if why else ""), 1


def codexdir_ask(q, mine):
    """Resolve and validate a named Codex account's credential home from host.json."""
    try:
        d = routes.codex_home(mine(q["host"]), q["name"], q["home"], q.get("data", ""), q.get("st", ""))
    except Fails as exc:
        return f"{exc}\n", 1
    if d is not None:
        return line(d), 0
    return f"Codex account '{q['name']}' is not listed in codexAccounts of {q['host']}\n", 1


def codexauth_ask(q, mine):
    """Resolve and validate optional host.json codexAuthHome for the default Codex account."""
    try:
        d = routes.codex_auth_home(mine(q["host"]), q["home"], q.get("data", ""), q.get("st", ""))
    except Fails as exc:
        return f"{exc}\n", 1
    return (line(d), 0) if d is not None else ("", 1)


# Each question: the keys it needs, and its answer as (the text it prints, its exit) from them and mine.
QUESTIONS = {
    "seats": (("a", "c", "n", "e", "pick", "picks"),
              lambda q, mine: (nul("" if x is None else core.dump(x) for x in seats.seats(q["a"], q["c"], q["n"], q["e"], q["pick"], q["picks"])), 0)),
    "catalog": (("report",), lambda q, mine: (line(seats.catalog(q["report"])), 0)),
    "settings": (("a", "c", "e", "h"), lambda q, mine: (settings(q), 0)),
    "route": (("host", "pack", "cli", "role", "now"),
              lambda q, mine: (line(routes.route(mine(q["host"]), q["pack"], q["cli"], q["role"], q["now"])), 0)),
    "cliproxy": (("host", "cli"), lambda q, mine: (line(p) if (p := routes.cliproxy(mine(q["host"]), q["cli"])) else "", 0)),
    "proxyrole": (("proxy", "role", "cli"), lambda q, mine: (line(w := routes.role(q["proxy"], q["role"], q["cli"])), 0 if w else 1)),
    "acctgroup": (("cli", "model"), lambda q, mine: (line(seats.acctgroup(q["cli"], q["model"])), 0)),
    "routekey": (("route", "settings", "service", "cwd"),
                 lambda q, mine: (nul(routes.routekey(q["route"], q["settings"], q["service"], mine(q["cwd"]), mine)), 0)),
    "codexroute": (("host", "role", "now"), lambda q, mine: (nul(routes.codexroute(mine(q["host"]), q["role"], q["now"]) or []), 0)),
    "acctdir": (("host", "name", "home"), lambda q, mine: account(q, mine, False)),
    "acctenv": (("host", "name", "home"), lambda q, mine: account(q, mine, True)),
    "codexdir": (("host", "name", "home", "data", "st"), codexdir_ask),
    "codexauth": (("host", "home", "data", "st"), codexauth_ask),
    "pauseuntil": (("flag", "val", "clock", "cmd"),
                   lambda q, mine: (line(core.pauseuntil([q["flag"], q["val"]], q["clock"], q["cmd"])), 0)),
}


def ask(args, mine):
    """The question args[0] with its <key>=<value> words: its exit, its answer printed; Refused (2) for a question
    or a key it does not take, a key given twice or one left out."""
    if not args or args[0] not in QUESTIONS:
        raise Refused(f"{USAGE}\nthe questions: {' '.join(QUESTIONS)}", 2)
    keys, f = QUESTIONS[args[0]]
    q = {}
    for w in args[1:]:
        k, eq, v = w.partition("=")
        if not eq or k not in keys or k in q:
            raise Refused(f"pylib.control: ask {args[0]} takes {'= '.join(keys)}=, once each: not {w}", 2)
        q[k] = v
    if len(q) != len(keys):
        raise Refused(f"pylib.control: ask {args[0]} needs each of {'= '.join(keys)}=", 2)
    out, rc = f(q, mine)
    sys.stdout.write(out)
    return rc


def apply(path, dpath, o, a, args, err):
    """The action a with args on the record at path (the defaults at dpath): the record as it now stands, printed as
    ctl() prints it, written when it changed; Refused when it does not read, is refused, or cannot be written."""
    c, held = core.read(path, core.defaults(dpath), o)
    old, before = core.dump(c), rules.trio(c)
    ACTIONS[a](c, a, args, o)
    why = rules.testrulesbad(c, None if rules.namestest(a, args) else before)
    if why:
        raise Refused(f"conveyor: control {a}: {why}; nothing changed", 2)
    why = rules.reviewsbad(c, a, args, o.get("reviews"))
    if why:
        raise Refused(f"conveyor: control {a}: {why}; nothing changed", 2 if o.get("reviews") else 1)
    return core.write(path, old, c, held, (o["holdlog"], o["by"], core.clock(o.get("clock"))), err, o.get("ctlheld") == "1")


def main(argv, mine=lambda p: p):
    """The call argv (see the usage); mine checks each path it is given (daemon.mine() in the daemon)."""
    try:
        if argv[2:3] == ["ask"]:
            return ask(argv[3:], mine)
        verb = argv[2] if len(argv) > 5 and argv[2] in ("apply", "preset") else ""
        acts = PRESETACTIONS if verb == "preset" else ACTIONS
        cut = argv.index("--", 5) if verb and "--" in argv[5:] else -1
        if cut < 0 or cut + 1 >= len(argv) or argv[cut + 1] not in acts:
            raise Refused(f"{USAGE}\nthe actions: {' '.join(ACTIONS)}; of preset: {' '.join(PRESETACTIONS)}", 2)
        o = options(argv[5:cut], PRESETNEEDED if verb == "preset" else NEEDED)
        for p in (argv[1], argv[3], argv[4], o["holdlog"], *(o[k] for k in ("host", "presets0", "presets") if k in o)):
            mine(p)
        if verb == "apply":
            print(apply(argv[3], argv[4], o, argv[cut + 1], argv[cut + 2:], sys.stderr))
            return 0
        if argv[cut + 1] in ("show", "diff", "apply") and len(argv) < cut + 3:
            raise Refused(f"pylib.control: preset {argv[cut + 1]} needs a preset's id", 2)
        print(presets.run({**o, "control": argv[3], "defaults": core.defaults(argv[4])}, argv[cut + 1], argv[cut + 2:], sys.stderr))
    except Refused as e:
        if str(e):
            print(e, file=sys.stderr)
        return e.code
    except Fails as e:
        print(f"pylib.control: {e}", file=sys.stderr)
        return 1
    return 0


def run(folder, args, mine=lambda p: p):
    """The daemon's call (pylib/daemon.py): main() of the state folder and args."""
    return main(["pylib.control", folder, *args], mine)
