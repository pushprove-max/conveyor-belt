# SPDX-License-Identifier: Apache-2.0
"""`control rules <rule>=<value>...` in Python, as control() (lib/control.sh) makes it: each argument checked against
the rules it takes, then each set on the record in turn; and testrulesbad(), the refusal of a record whose test rules
cannot hold together. The texts of the refusals are lib/control.sh's (TESTSKIPBAD, SOLOBAD)."""
import re

from .checks import quietok
from .core import Refused

TESTSKIPBAD = ("testskip=on with teststeponly=on is refused: with no Test step, the sessions must run the tests. "
               "Turn one of the two off first")
SOLOBAD = ("teststep=solo with teststeponly=on is refused: with no Test step, the sessions must run the tests. "
           "Turn one of the two back")
# The rules that are on or off; an area rule (the pack's area prefix and a name) is on or off too.
ONOFF = ("P[0-3]|p3fix|followups|push|visible|lint|willcheck|docsfix|bugproof|failfast|teststeponly|testskip|pushbatch|mutidle|flakyheld|overlap|docsweeps|harmbatch|healbatch|nightly"
         "|testissues|foremanissues|followupissues|releaseissues|relnotes|splitissues|minorstop")
FORMS = (rf"({ONOFF})=(on|off)", "(split|grown)=(off|shadow|on)", "pick=(off|on)",
         "healsdays=([1-9][0-9]{0,2}|[1-2][0-9]{3}|3[0-5][0-9]{2}|36[0-4][0-9]|3650)", "batchsize=([1-9]|1[0-9]|20)", "followupdepth=[1-5]",
         "blockrun=(0|[1-9][0-9]?|100)", "(cardusd|issueusd|dayusd)=([1-9][0-9]{0,4}|100000|off)",
         "pushbatchwhen=([1-9][0-9]?|100|([01][0-9]|2[0-3]):[0-5][0-9])", "pushbatchtests=(linked|all)",
         "teststep=(on|solo)", "p2followups=(queue|hold|batch)", "mutwhen=(off|test|build|both)", "mutmin=([1-9][0-9]?|100)",
         "(reviewsmax|reviewsmin)=([1-9]|[1-4][0-9]|50)")
NUMBERS = ("healsdays", "batchsize", "followupdepth", "blockrun", "pushbatchwhen", "mutmin", "reviewsmax", "reviewsmin")
USD = ("cardusd", "issueusd", "dayusd")
WORDS = ("split", "grown", "pick", "pushbatchtests", "teststep", "mutwhen", "p2followups")
TESTRULES = ("teststep", "teststeponly", "testskip")


def ruleok(x, prefix, serena):
    """Whether x is a <rule>=<value> control rules takes: prefix is the pack's area prefix, serena the roles that may
    start with Serena (SERENAROLES)."""
    if x.startswith("quiet="):
        v = x[6:]
        return v == "off" or quietok(v)
    roles = "|".join(re.escape(s) for s in serena)
    if any(re.fullmatch(p, x) for p in (*FORMS, rf"serena=(off|({roles})(,({roles}))*)")):
        return True
    return x.startswith(prefix) and re.fullmatch(r"[^= \t\n\r\f\v]+=(on|off)", x[len(prefix):]) is not None


def setrule(c, k, v, prefix):
    """The rule k set to v on the record c: a number, a word, a list of roles, true or false, or an area rule's place
    in rules.never (off adds it, on takes it out)."""
    r = c["rules"]
    if k in NUMBERS:
        r[k] = int(v) if v.isdigit() else v
    elif k in USD:
        r[k] = 0 if v == "off" else int(v)
    elif k in WORDS:
        r[k] = v
    elif k == "serena":
        r[k] = [] if v == "off" else sorted(set(v.split(",")))
    elif k == "quiet":
        r[k] = None if v == "off" else v
    elif not k.startswith(prefix):
        r[k] = v == "on"
    elif v == "off":
        r["never"] = sorted({*r["never"], k})
    else:
        r["never"] = [n for n in r["never"] if n != k]


def rules(c, a, args, o):
    """control rules: each of args (<rule>=<value>) set on c in turn; Refused (2) when one is not a rule it takes, or
    o has no prefix. A nightly= rule clears the nightly run's note (nightlyask(), lib/control.sh)."""
    if not args or o.get("prefix") is None:
        raise Refused(f"conveyor: control {a} takes <rule>=<value>... and the pack's area prefix (prefix=); nothing changed", 2)
    for x in args:
        if not ruleok(x, o["prefix"], o["serena"]):
            if x.startswith("pick="):
                raise Refused("conveyor: control rules: use pick=off or pick=on", 2)
            raise Refused(f"conveyor: control {a}: {x} is not a rule and a value it takes; nothing changed", 2)
    for x in args:
        k, _, v = x.partition("=")
        setrule(c, k, v, o["prefix"])
    if any(x.startswith("nightly=") for x in args):
        c.pop("nightlyNote", None)


def trio(c):
    """The record c's test rules: teststep, teststeponly and testskip."""
    return [c["rules"].get(k) for k in TESTRULES]


def testrulesbad(new, old=None):
    """testrulesbad(), lib/control.sh: why the record new is refused for its test rules, TESTSKIPBAD and SOLOBAD, each
    that holds; "" when neither holds, or when old (trio() of the record as read) is given and new's are the same."""
    if old is not None and trio(new) == old:
        return ""
    r = new["rules"]
    w = [TESTSKIPBAD] if r.get("testskip") is True and r.get("teststeponly") is True else []
    if r.get("teststep") == "solo" and r.get("teststeponly") is True:
        w.append(SOLOBAD)
    return "; ".join(w)


def reviewsbad(c, a, args, pack):
    """Why the record c is refused for its review rules: a rules action that
    sets reviewsmax or reviewsmin, whose reviewsmin in force is over its reviewsmax in force (each the record's, else
    the pack's: pack is (review.maxReviews, review.minReviews), the reviews= key); None when it holds, or the action
    sets neither."""
    if a != "rules" or not any(re.match("reviewsm(ax|in)=", x) for x in args):
        return None
    if pack is None:
        return "the review rules could not be read (the control record or the pack's review fields)"
    r = c["rules"]
    mx = pack[0] if r.get("reviewsmax") is None else r["reviewsmax"]
    mn = pack[1] if r.get("reviewsmin") is None else r["reviewsmin"]
    return f"reviewsmin {mn} is more than reviewsmax {mx}" if mn > mx else None


def namestest(a, args):
    """Whether the action a with args names a test rule: then its record is checked whole (testrulesbad() with no old)."""
    return a == "rules" and any(re.match("(teststep|teststeponly|testskip)=", x) for x in args)
