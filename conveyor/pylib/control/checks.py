# SPDX-License-Identifier: Apache-2.0
"""ctlcheck(), lib/control.sh, in Python, past the types: whether a control record, the defaults' keys under the
file's, is whole, once each of its fields is of its type (load_control(), pylib/controlrecord.py, which core.read()
calls first). Each test here is what ctlcheck() tests of a key that its type does not hold: a range, a whole number
(jq's `. == floor`: jsontype.whole()), a pattern, a length, and what joins two fields. A pattern is matched as jq's
test() matches it (re.search: ^ at the start, $ at the end or before a last newline). The first key that fails is
named (unwhole()).

facts: the engine's own (lib/control.sh, given by the caller): lanekinds (LANEKINDS), lanesmax (LANESMAX), nowmax
(NOWMAX) and cardidre (CARDIDRE).
"""
import re

from ..jsontype import whole

ISSUEKEY = r"^[1-9][0-9]{0,8}$"
NAME = r"^[A-Za-z0-9][A-Za-z0-9._-]*$"
WF_PATH = r"^\.github/workflows/[A-Za-z0-9._-]+\.(yml|yaml)$"
UTC = r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"
QUIET = r"([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]"


def quietok(v):
    """A recurring UTC quiet-hours window HH:MM-HH:MM with distinct start and end."""
    return isinstance(v, str) and re.fullmatch(QUIET, v) is not None and v[:5] != v[6:]


def isnum(v):
    """A number of the record (true and false are not)."""
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def within(v, lo, hi=None, step=False):
    """A number from lo (to hi); a whole one too with step."""
    return isnum(v) and v >= lo and (hi is None or v <= hi) and (not step or whole(v))


def test(p, v):
    return isinstance(v, str) and re.search(p, v) is not None


def nullor(v, f):
    return v is None or f(v)


def lanes(v, f):
    return v is None or (len(v) <= f["lanesmax"] and all(all(k in f["lanekinds"] for k in lane) and len(lane) == len(set(lane)) for lane in v))


def counts(v, lo, hi=None):
    """An object of issue numbers' counts: each key an issue number, each value a whole number from lo (to hi)."""
    return all(test(ISSUEKEY, k) and within(x, lo, hi, True) for k, x in v.items())


def now(v, f):
    """Issue numbers and card ids of cards with no GitHub issue (cardidre, ending in -0), each once, NOWMAX at most."""
    return (len(v) <= f["nowmax"] and all(within(x, 1, step=True) or (test(f["cardidre"], x) and x.endswith("-0")) for x in v)
            and len(v) == len(set(v)))


def startheld(c):
    s = c["startHeld"]
    return (c["start"] == "held") == (len(s) > 0 and s[-1]["to"] is None)


def rulesok(r):
    """The rules: each range and pattern of ctlcheck()'s .rules, in its order; the name of the first that fails, else
    None."""
    tests = (("healsdays", lambda: within(r.get("healsdays"), 1, 3650, True)),
             ("batchsize", lambda: within(r.get("batchsize"), 1, 20, True)),
             ("followupdepth", lambda: within(r.get("followupdepth"), 1, 5, True)),
             ("blockrun", lambda: within(r.get("blockrun"), 0, 100, True)),
             ("cardusd, issueusd or dayusd", lambda: all(within(r.get(k), 0, 100000, True) for k in ("cardusd", "issueusd", "dayusd"))),
             ("pushbatchwhen", lambda: within(r.get("pushbatchwhen"), 1, 100, True) or test("^([01][0-9]|2[0-3]):[0-5][0-9]$", r.get("pushbatchwhen"))),
             ("reviewsmax or reviewsmin", lambda: all(nullor(r.get(k), lambda v: within(v, 1, 50, True)) for k in ("reviewsmax", "reviewsmin"))),
             ("minorstop", lambda: nullor(r.get("minorstop"), lambda v: isinstance(v, bool))),
             ("quiet", lambda: nullor(r.get("quiet"), quietok)))
    return next((name for name, t in tests if not t()), None)


def utc(v):
    """A UTC time jq's fromdate reads: its month, day, hour, minute and second in range (a second up to 61)."""
    if not test(UTC, v):
        return False
    _, mo, d, h, mi, s = (int(x) for x in re.findall("[0-9]+", v)[:6])
    return 1 <= mo <= 12 and 1 <= d <= 31 and h <= 23 and mi <= 59 and s <= 61


def machine(v):
    """suiteMachine: a local, actions, devbox or ssh target, each with the patterns ctlcheck() takes."""
    if v["kind"] == "actions":
        return within(v.get("machines"), 1, 256, True)
    if v["kind"] == "devbox":
        return (nullor(v.get("box"), lambda x: test(NAME, x)) and nullor(v.get("setupAt"), lambda x: test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$", x))
                and test(NAME, v["size"]) and test("^conveyor-suite-[A-Za-z0-9._-]+$", v["tag"]) and test("^[1-9][0-9]*[smh]$", v["idleStop"]))
    return v["kind"] == "local" or (test("^[A-Za-z0-9._][A-Za-z0-9._@-]*$", v["target"]) and test("^(~$|~/|/)", v["dir"]) and "\n" not in v["dir"])


def account_order_ok(v, acct):
    """accountOrder: null, or {claude?, codex?} with each value null or a non-empty unique list of null or account names."""
    if v is None:
        return True
    if not set(v.keys()).issubset({"claude", "codex"}):
        return False
    for pool in v.values():
        if pool is None:
            continue
        if not pool or len(pool) != len(set(pool)):
            return False
        if not all(nullor(x, lambda s: test(acct, s)) for x in pool):
            return False
    return True


def review_account_ok(c):
    """When accountOrder.claude is a list, reviewAccount must be null, in it, or 'default' when null is in it."""
    order = c.get("accountOrder")
    pool = order.get("claude") if isinstance(order, dict) else None
    ra = c.get("reviewAccount")
    if ra == "default":
        return isinstance(pool, list) and None in pool
    if not isinstance(pool, list) or ra is None:
        return True
    return ra in pool


def tests(f):
    """ctlcheck()'s tests of the record c past its types, in its order: (the key named when it fails, the test of c)."""
    acct = r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"
    return (
        ("cap", lambda c: nullor(c.get("cap"), lambda v: within(v, 1, 100, True))),
        ("lanes", lambda c: lanes(c.get("lanes"), f)),
        ("usdraise", lambda c: nullor(c.get("usdraise"), lambda v: counts(v, 1, 100000))),
        ("guard", lambda c: nullor(c.get("guard"), lambda v: within(v, 1, 100))),
        ("guard5h", lambda c: nullor(c.get("guard5h"), lambda v: within(v, 1, 100, True))),
        ("codexGuard", lambda c: nullor(c.get("codexGuard"), lambda v: within(v, 1, 100, True))),
        ("codexGuard5h", lambda c: nullor(c.get("codexGuard5h"), lambda v: within(v, 1, 100, True))),
        ("now", lambda c: now(c["now"], f)),
        ("nowAsked", lambda c: nullor(c.get("nowAsked"), lambda v: within(v, 1, step=True))),
        ("nowAt", lambda c: nullor(c.get("nowAt"), lambda v: counts(v, 1))),
        ("nowSince", lambda c: nullor(c.get("nowSince"), lambda v: all(
            (test(ISSUEKEY, k) or (test(f["cardidre"], k) and k.endswith("-0"))) and utc(t) for k, t in v.items()))),
        ("order", lambda c: all(isnum(x) or test(f["cardidre"], x) for x in c["order"])),
        ("startHeld", startheld),
        ("rules", lambda c: rulesok(c["rules"]) is None),
        ("tests", lambda c: c.get("tests") is None or c["tests"].get("cli") is not None),
        ("relnotes", lambda c: c.get("relnotes") is None or c["relnotes"].get("cli") is not None),
        ("cards", lambda c: all(test(ISSUEKEY, k) and len(x) > 0 for k, x in c["cards"].items())),
        ("audits", lambda c: c.get("audits") is None or all(
            test(r"^(default|[a-z][a-z0-9-]{0,31})$", k)
            and x["model"].get("cli") is not None
            and (x.get("skeptic") is None or x["skeptic"].get("cli") is not None)
            and len(x.get("fallbacks", ())) <= 2
            and all(fb.get("cli") is not None for fb in x.get("fallbacks", ()))
            for k, x in c["audits"].items())),
        ("released", lambda c: all(test(ISSUEKEY, k) and (isinstance(x, str) or test("^[0-9a-f]{64}$", x["sum"])) for k, x in c["released"].items())),
        ("suiteAtOnce", lambda c: within(c["suiteAtOnce"], 1, step=True)),
        ("testsFrom", lambda c: nullor(c.get("testsFrom"), utc)),
        ("pauseUntil", lambda c: nullor(c.get("pauseUntil"), utc)),
        ("suiteMachine", lambda c: machine(c["suiteMachine"])),
        ("pushTestsOn", lambda c: c.get("pushTestsOn") in ("local", "actions")),
        ("account", lambda c: all(nullor(c.get(k), lambda v: test(acct, v)) for k in ("account", "reviewAccount"))),
        ("accountOrder", lambda c: account_order_ok(c.get("accountOrder"), acct)),
        ("reviewAccount", review_account_ok),
        ("cardChecksWorkflow", lambda c: nullor(c.get("cardChecksWorkflow"), lambda v: test(WF_PATH, v))),
        ("cardChecksPaths", lambda c: isinstance(c.get("cardChecksPaths"), list) and all(isinstance(x, str) and len(x) > 0 and "\n" not in x and "\r" not in x for x in c["cardChecksPaths"])),
        ("cardChecksWait", lambda c: within(c.get("cardChecksWait"), 1, 20, True)),
        ("cardChecksRepair", lambda c: isinstance(c.get("cardChecksRepair"), bool)),
        ("deployChecksWorkflow", lambda c: nullor(c.get("deployChecksWorkflow"), lambda v: test(WF_PATH, v))),
        ("pushChecks", lambda c: isinstance(c.get("pushChecks"), list) and all(isinstance(x, str) and len(x) > 0 and not x[0].isspace() and "\n" not in x and "\r" not in x for x in c["pushChecks"])),
    )


# The keys ctlcheck() needs, of any value: a record that leaves one out (with defaults that do not have it) fails.
NEEDED = ("mode", "held", "now", "order", "start", "startCollaborator", "startSeen", "startHeld", "rules", "cards", "judgeOn",
          "judgeSkipP01", "judgeAlways", "judgeRare", "depGuard", "forced", "released", "suiteAtOnce", "suiteMode", "suiteMachine",
          "fixSession")
# The rules ctlcheck() needs, each of its type (a field of Rules, which may leave one out).
RULES = ("never", "P0", "P1", "P2", "P3", "p3fix", "followups", "push", "visible", "lint", "willcheck", "failfast", "teststeponly", "testskip",
         "pushbatch", "flakyheld", "docsweeps", "harmbatch", "healbatch", "nightly", "testissues", "foremanissues", "followupissues", "releaseissues",
         "relnotes", "splitissues", "split", "pick", "pushbatchtests", "teststep", "p2followups")


def unwhole(c, f):
    """None when the record c, each field of its type (load_control()), is whole as ctlcheck() tests it; else why not,
    naming the first key that fails, and for the rules the rule."""
    gone = next((k for k in NEEDED if k not in c), None) or next((f"rules.{k}" for k in RULES if k not in c["rules"]), None)
    if gone:
        return f"it has no {gone}"
    for name, t in tests(f):
        if not t(c):
            why = rulesok(c["rules"]) if name == "rules" else None
            return f"its {name}{f' ({why})' if why else ''} is not as this engine reads it"
    return None
