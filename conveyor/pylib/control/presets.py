# SPDX-License-Identifier: Apache-2.0
"""`conveyor.sh preset` list, show, diff, apply, putback and undo in Python, as lib/preset.sh makes them (presetlist(),
presetget(), presetdiff(), presetapply(), presetputback(), presetundo()): the same answer, and the same write of the
control record (core.write(), as ctlput() writes it). A value is checked as presetcheck() checks it: by the control
record's own checks (core: load_control() and unwhole(), as ctlcheck()) and a seat as `control model` checks it.

What the files cannot tell is the caller's (the keys of pylib/control/__init__.py): presets0 and presets (PRESETS0 and
PRESETS), presettop and presetrules (PRESETTOP and PRESETRULES), efforts and clinames (EFFORTS and CLINAMES), missing
(the CLIs not installed on this host, presetdiff()'s), host (HOST: the accounts it lists, acctdir()'s), clock
(CONVEYOR_NOW), cap0 (CAP0), suitetag (this project's devbox tag, suitetag()), member (set for a Board member,
CONVEYOR_PRESET_MEMBER), top (the newest issue's number), collab (the open issues a collaborator opened) and boxes (the
names of the account's devboxes). An apply, putback or undo that opens or ends a New issues span with no top= exits 3
and changes nothing: the caller reads that number from GitHub (presetnewest(), lib/preset.sh) and asks again with it.
One that moves startCollaborator from queue to held with no collab= exits 4 the same way (collabopen(),
lib/control.sh); a diff or apply that sets a suite machine of a named devbox with no boxes= exits 5 (presetboxes()).
"""
import os
import re

from ..schema import SchemaError, load_control
from .checks import isnum, unwhole
from .core import Refused, clock, dump, load, merge, old_picks, read, readfile, write
from .jq import Fails, alt, canon, dot, first, getpath, index, same, setpath, text
from .routes import folder
from .rules import SOLOBAD, TESTSKIPBAD, reviewsbad, testrulesbad, trio
from .seats import KIND, MODEL

PRESETID = r"^[a-z0-9][a-z0-9-]{0,63}$"
SEATS = ("model", "reviewer", "judge", "tests", "fix", "testFix")
FIXSEATS = ("fix", "testFix")
NEEDTOP = 3
NEEDCOLLAB = 4
NEEDBOXES = 5


def pflat(s):
    """PRESETJQ's pflat: the set s as [{key, path, value}], its top keys first, then its rules."""
    r = alt(dot(s, "rules"), {})
    if not isinstance(s, dict) or not isinstance(r, dict):
        raise Fails("a set is an object whose rules are an object")
    return [*({"key": k, "path": [k], "value": v} for k, v in s.items() if k != "rules"),
            *({"key": k, "path": ["rules", k], "value": v} for k, v in r.items())]


def pset(es):
    """PRESETJQ's pset: the entries es as a set again."""
    s = {}
    for e in es:
        s = setpath(s, e["path"], e["value"])
    return s


def pseat(e):
    return len(e["path"]) == 1 and e["path"][0] in SEATS


def whole(c, o):
    """ctlcheck(), lib/control.sh: whether the record c, the defaults' keys under it, is whole."""
    c = merge(o["defaults"], c)
    try:
        load_control(c)
    except SchemaError:
        return False
    return unwhole(c, o) is None


def seatwhy(e, o):
    """presetcheck()'s why of the seat entry e; None when it is taken."""
    v = e["value"]
    if v is None:
        return None
    # A fix or testFix seat can name a model alone (resolved by catalogue or prefix, as `control` writes it).
    if e["key"] in FIXSEATS and isinstance(v, dict) and sorted(set(v) - {"effort"}) == ["model"] \
            and (v.get("effort") is None or isinstance(v["effort"], str)):
        return None if isinstance(v["model"], str) and re.search(f"^{MODEL.pattern}$", v["model"]) else "not a model name"
    if not isinstance(v, dict) or sorted(set(v) - {"effort"}) != ["cli", "model"] or not isinstance(v["cli"], str) \
            or v["cli"] not in o["clinames"]:
        return "not a seat: it names a CLI Conveyor runs, a model and an effort"
    if not isinstance(v["model"], str) or not re.search(f"^{MODEL.pattern}$", v["model"]):
        return "not a model name"
    ef = v.get("effort")
    if ef is not None and index(alt(dot(o["efforts"], v["cli"]), []), ef) is None:
        return f"{v['cli']} takes no effort {text(ef, dump)}"
    return None


def nodup(v):
    """jq's length == (unique | length) of the list v."""
    return len(v) == len({canon(x) for x in v})


def why(e, o, d):
    """presetcheck()'s why the entry e of a set is left out; None when it is taken."""
    k, p, v = e["key"], e["path"], e["value"]
    if p[0] == "rules" and k not in o["presetrules"] or p[0] != "rules" and k not in o["presettop"]:
        held = len(p) == 1 and k in d or p[0] == "rules" and k in d["rules"]
        return "a preset never holds it: it belongs to one project or one machine" if held else "this version of Conveyor has no such rule"
    bad = f"not a value this rule takes: {dump(v)}"
    if pseat(e):
        return seatwhy(e, o)
    if k == "start":
        return None if v in ("queue", "held") else "not queue or held"
    if k == "guard" and v is not None and not (isnum(v) and v == int(v)):
        return bad
    if k == "suiteAtOnce" and not (isnum(v) and v == int(v) and v <= 999):
        return bad
    if k == "judgeAlways" and (not isinstance(v, list) or not nodup(v)
                               # search with ^ and $, as jq's test() in lib/preset.sh: both let a last newline pass.
                               or any(not isinstance(x, str) or not re.search(f"^{KIND.pattern}$", x) for x in v)):
        return "not a list of finding kinds, each 1 to 40 letters, digits, - or _, none twice"
    if k == "judgeRare" and (not isinstance(v, list) or not nodup(v)):
        return "not a list of P0 to P3, none twice"
    return None


def check(s, o):
    """presetcheck(): {set: the set s's rules taken, skipped: [{key, why}]}; Fails when s is not a set."""
    d = o["defaults"]
    es = []
    for e in pflat(s):
        e = {**e, "why": why(e, o, d)}
        if e["why"] is None and pseat(e) and e["value"] is not None:
            v = e["value"]
            e["value"] = {**({"cli": v["cli"]} if "cli" in v else {}), "model": v["model"], "effort": alt(v.get("effort"), None)}
        # A devbox suite machine with no setupAt: when its box last ran the setup is that box's, never a preset's.
        if e["why"] is None and e["path"] == ["suiteMachine"] and isinstance(e["value"], dict):
            e["value"] = {k: x for k, x in e["value"].items() if k != "setupAt"}
        es.append(e)
    if any(e["path"] == ["rules", "teststep"] and e["value"] == "solo" and e["why"] is None for e in es):
        es = [{**e, "why": SOLOBAD} if e["path"] == ["rules", "teststeponly"] and e["value"] is True else e for e in es]
    rest = [e for e in es if e["why"] is None and e["key"] != "start" and not pseat(e)]
    bad = []
    if not whole(merge(d, pset(rest)), o):
        bad = [e["key"] for e in rest if not whole(setpath(d, e["path"], e["value"]), o)]
    es = [{**e, "why": f"not a value this rule takes: {dump(e['value'])}"} if e["why"] is None and e["key"] in bad else e for e in es]
    return {"set": pset([e for e in es if e["why"] is None]), "skipped": [{"key": e["key"], "why": e["why"]} for e in es if e["why"] is not None]}


def ispreset(p):
    """presetsmine()'s test of a preset of yours: an id, a name, a version and a set."""
    return isinstance(p, dict) and isinstance(p.get("id"), str) and re.search(PRESETID, p["id"]) is not None \
        and isinstance(p.get("name"), str) and len(p["name"]) > 0 and isnum(p.get("version")) and p["version"] >= 1 \
        and p["version"] == int(p["version"]) and isinstance(p.get("set"), dict)


def readvalue(path):
    """The JSON value of the file at path (core.load()); None when it does not read as one."""
    try:
        return load(readfile(path).decode("utf-8"))
    except (OSError, UnicodeDecodeError, Refused):
        return None


def mine(o):
    """presetsmine(): your presets, checked: {presets, unread, skipped: [{id, key, why}]}. No file yet is no preset of
    yours, not a file that cannot be read: unread is None."""
    path = o["presets"]
    if not os.path.exists(path):
        return {"presets": [], "unread": None, "skipped": []}
    f = readvalue(path)
    if not (isinstance(f, dict) and same(f.get("conveyorPreset"), 1) and isinstance(f.get("presets"), list)):
        return {"presets": [], "unread": f"{path} cannot be read: it is not a presets file, so only the built-in presets are listed", "skipped": []}
    out, sk = [], []
    for p in f["presets"]:
        if not ispreset(p):
            pid = p.get("id") if isinstance(p, dict) and isinstance(p.get("id"), str) else None
            sk.append({"id": pid, "key": None, "why": "not a whole preset: it needs an id, a name, a version and a set"})
            continue
        try:
            for rules in old_picks(p["set"]):
                rules["pick"] = "off"
            c = check(p["set"], o)
        except Fails:
            continue
        what, src = alt(p.get("what"), ""), alt(p.get("from"), None)
        out.append({**{k: v for k, v in p.items() if k != "versions"}, "set": c["set"], "builtin": False,
                    "what": what if isinstance(what, str) else "", "from": src if isinstance(src, str) else None})
        sk += [{"id": p["id"], **x} for x in c["skipped"]]
    return {"presets": out, "unread": None, "skipped": sk}


def factory(p, o):
    """The built-in preset p; Factory default with the batch size a new project has, read from the defaults
    (control-defaults.json), not kept a second time in presets.json."""
    s = p.get("set")
    r = s.get("rules") if isinstance(s, dict) else None
    if p.get("id") != "factory-default" or not isinstance(r, dict):
        return p
    return {**p, "set": {**s, "rules": {**r, "batchsize": o["defaults"]["rules"]["batchsize"]}}}


def builtins(o):
    """The built-in presets (PRESETS0), each marked builtin; Refused (1) when they cannot be read."""
    try:
        ps = dot(readvalue(o["presets0"]), "presets")
        if not isinstance(ps, (list, dict)):
            raise Fails("no list of presets")
        out = []
        for p in ps.values() if isinstance(ps, dict) else ps:
            if p is not None and not isinstance(p, dict):
                raise Fails("a preset is not an object")
            out.append({**factory(p or {}, o), "builtin": True})
        return out
    except Fails as e:
        raise Refused(f"conveyor: the built-in presets, {o['presets0']}, cannot be read") from e


def record(o):
    """The control record as ctl prints it, and its file's own held list (core.read())."""
    return read(o["control"], o["defaults"], o)


def deleted(o):
    """The ids of the built-in presets that a release deleted: the strings of PRESETS0's gone list; [] when it has
    none."""
    g = dot(readvalue(o["presets0"]), "gone")
    return [x for x in g if isinstance(x, str)] if isinstance(g, list) else []


def listing(o):
    """presetlist(): {file, unread, presets (the built-ins first), skipped, here (the preset in force, or null)}.
    here's note: "no longer a built-in preset" when no preset of the list has its id and it is a built-in preset that
    a release deleted (deleted()); else null."""
    b, m = builtins(o), mine(o)
    try:
        c = record(o)[0]
    except Refused:
        c = None
    every, h = b + m["presets"], alt(dot(c, "preset"), None)
    here = None
    if h is not None:
        p = first([x for x in every if same(x.get("id"), dot(h, "id"))])
        s = dot(h, "set")
        changed = [] if p is None or not isinstance(s, dict) else [e["key"] for e in pflat(s) if not same(getpath(c, e["path"]), e["value"])]
        here = {"id": dot(h, "id"), "version": dot(h, "version"), "at": dot(h, "at"),
                "name": None if p is None else alt(p.get("name"), None), "now": None if p is None else alt(p.get("version"), None),
                "changed": changed,
                "note": "no longer a built-in preset" if p is None and any(same(x, dot(h, "id")) for x in deleted(o)) else None}
    return {"file": o["presets"], "unread": m["unread"], "presets": every, "skipped": m["skipped"], "here": here}


def get(o, i):
    """presetget(): the preset of the id i, as the list has it; Refused (1) when there is none."""
    nonesuch = f"conveyor: there is no preset {i} (conveyor.sh preset list names them); nothing changed"
    try:
        p = first([x for x in listing(o)["presets"] if same(x.get("id"), i)])
    except Refused as e:
        raise Refused(f"{e}\n{nonesuch}") from e
    if not isinstance(p, dict):
        raise Refused(nonesuch)
    return p


def pairkept(c, x, k, v, why):
    """PRESETSOLO's pairkept(c; x; k; v; why): the changes x with each one that would make the record c hold the rule
    k at v and teststeponly on together kept, with why."""
    def aft(r):
        m = [e for e in x if e["kept"] is None and e["path"] == ["rules", r]]
        return m[0]["after"] if m else getpath(c, ["rules", r])
    if not (same(aft(k), v) and same(aft("teststeponly"), True)):
        return x
    return [{**e, "kept": why} if e["kept"] is None and (e["path"] == ["rules", k] and same(e["after"], v)
                                                        or e["path"] == ["rules", "teststeponly"] and same(e["after"], True)) else e for e in x]


def suitekeep(m, o):
    """SUITEKEEP's suitekeep($o), lib/control.sh: the devbox suite machine m with the setupAt of the record's machine
    o when it is the same box."""
    if isinstance(o, dict) and same(o.get("kind"), "devbox") and same(o.get("tag"), m.get("tag")) \
            and same(alt(o.get("box"), ""), alt(m.get("box"), "")) and (not same(alt(m.get("box"), ""), "") or same(o.get("size"), m.get("size"))) \
            and alt(o.get("setupAt"), False) is not False:
        return {**m, "setupAt": o["setupAt"]}
    return m


def pmachine(e, c, o):
    """PRESETJQ's pmachine($c; $tag): the entry e with a devbox suite machine as the record c's project's (its tag
    suitetag=), its setupAt that of the record's when it is the same box, else none."""
    v = e["value"]
    if e["path"] != ["suiteMachine"] or not isinstance(v, dict) or not same(v.get("kind"), "devbox"):
        return e
    m = {k: x for k, x in v.items() if k != "setupAt"}
    return {**e, "value": suitekeep({**m, "tag": o["suitetag"]}, c.get("suiteMachine"))}


def boxed(e, c):
    """Whether the entry e sets a devbox suite machine of a named box that the record c does not hold."""
    v = e["value"]
    return e["path"] == ["suiteMachine"] and isinstance(v, dict) and same(v.get("kind"), "devbox") \
        and isinstance(v.get("box"), str) and not same(v, c.get("suiteMachine"))


def keptwhy(e, o):
    """Why presetdiff() keeps the record's value for the entry e (a `kept: ...` text), or None when apply writes it."""
    v = e["value"]
    if o.get("member"):
        if e["path"] == ["suiteMachine"]:
            return "kept: only an admin changes where the release suite runs"
        if e["path"] == ["guard"]:
            return "kept: only an admin changes the usage guard"
        if e["path"] in (["account"], ["reviewAccount"]):
            return "kept: only an admin changes the account"
    if pseat(e) and v is not None and dot(v, "cli") in o["missing"]:
        return "kept: the CLI is not installed"
    if e["path"] in (["account"], ["reviewAccount"]):
        if isinstance(v, str) and folder(o["host"], v, "") is None:
            return "kept: the host file lists no such account"
    elif e["path"] == ["suiteMachine"] and isinstance(v, dict) and same(v.get("kind"), "devbox"):
        if "devbox" in o["missing"]:
            return "kept: the devbox command is not installed"
        if isinstance(v.get("box"), str) and v["box"] not in o["boxes"]:
            return "kept: the account has no devbox of that name"
    return None


def dropped(now, v):
    """The lanes of now (1-based, with their kinds) that the lanes v drop while they still hold kinds."""
    n = len(v) if isinstance(v, list) else 0
    return [{"lane": i + 1, "kinds": k} for i, k in enumerate(now if isinstance(now, list) else []) if i >= n and k != []]


def diff(c, p, o):
    """presetdiff(): what applying the preset p to the record c would change. Refused with NEEDBOXES when it needs
    the account's devboxes and the caller gave none."""
    f, ch = [pmachine(e, c, o) for e in pflat(dot(p, "set"))], []
    if not o.get("member") and "devbox" not in o["missing"] and o.get("boxes") is None and any(boxed(e, c) for e in f):
        raise Refused("", NEEDBOXES)
    for e in f:
        now, v = getpath(c, e["path"]), e["value"]
        if not same(now, v):
            x = {"key": e["key"], "path": e["path"], "now": now, "after": v, "kept": keptwhy(e, o)}
            if e["path"] == ["lanes"]:
                x["removed"] = dropped(now, v)
            ch.append(x)
    ch = pairkept(c, pairkept(c, ch, "teststep", "solo", f"kept: refused, {SOLOBAD}"), "testskip", True, f"kept: refused, {TESTSKIPBAD}")
    return {"id": p["id"], "name": p.get("name"), "version": p.get("version"), "changes": ch,
            "same": [e["key"] for e in f if same(getpath(c, e["path"]), e["value"])], "notin": len(o["presettop"]) + len(o["presetrules"]) - len(f)}


def newest(c, x, o):
    """presettop(): the newest issue's number (top=) when the entries x open or end a New issues span, else 0;
    Refused with NEEDTOP when they do and the caller gave none."""
    if not any(e["path"] == ["start"] and not same(e["after"], c["start"]) for e in x):
        return 0
    if o.get("top") is None:
        raise Refused("", NEEDTOP)
    return o["top"]


def seen(c, x, o):
    """presetseen(): when the entries x move startCollaborator from queue to held, the open issues a collaborator
    opened (collab=), but those opened after the filing hooks' mark, as `control start collaborator held` adds them
    to startSeen; else []. Refused with NEEDCOLLAB when they do and the caller gave none."""
    if not same(c.get("startCollaborator"), "queue") or not any(e["path"] == ["startCollaborator"] and same(e["after"], "held") for e in x):
        return []
    if o.get("collab") is None:
        raise Refused("", NEEDCOLLAB)
    m = c.get("filing")
    return [n for n in o["collab"] if m is None or n <= m]


def put(c, x, top, pf, sn=()):
    """presetput(): the record c with the entries x written into it (start through its span), the issues sn (seen())
    added to startSeen and its preset pf."""
    if sn:
        c = {**c, "startSeen": sorted({*c["startSeen"], *sn})}
    for e in x:
        if e["path"] != ["start"]:
            c = setpath(c, e["path"], e["after"])
        elif same(e["after"], "held") and not same(c["start"], "held"):
            c = {**c, "start": "held", "startHeld": [*c["startHeld"], {"from": top, "to": None}]}
        elif not same(c["start"], e["after"]):
            if not c["startHeld"]:
                raise Fails("Out of bounds negative array index")
            c = {**c, "start": "queue", "startHeld": [*c["startHeld"][:-1], setpath(c["startHeld"][-1], ["to"], top)]}
    return {**c, "preset": pf}


def save(o, c, new, held, what, err):
    """presetwrite(): the new record, checked as control checks one, written once (core.write()); Refused (2) when
    the checks refuse it, or refuse its review rules as `control rules` does (reviewspair())."""
    if not whole(new, o):
        raise Refused(f"conveyor: preset {what}: the control record it would make is refused by the record's checks; nothing changed", 2)
    w = testrulesbad(new, trio(c)) or reviewspair(c, new, o.get("reviews"))
    if w:
        raise Refused(f"conveyor: preset {what}: {w}; nothing changed", 2)
    return write(o["control"], dump(c), new, held, (o["holdlog"], f"preset {what}", clock(o.get("clock"))), err)


def reviewspair(c, new, pack):
    """presetreviewsbad(): why the record new is refused for its review rules, a reviewsmin in force over the
    reviewsmax in force (rules.reviewsbad(), pack the reviews= key); None when it holds, or when new keeps the record
    c's reviewsmax and reviewsmin (as `control rules` checks only a command that sets one)."""
    if all(same(new["rules"].get(k), c["rules"].get(k)) for k in ("reviewsmax", "reviewsmin")):
        return None
    return reviewsbad(new, "rules", ["reviewsmax="], pack)


def lanesbad(c, x, o):
    """presetlanesbad(): when the entries x write the cap or the lanes and the record c with them written would have
    more lanes than its cap (cap0 when that is null), the words that say so; else None."""
    if not any(e["path"] in (["cap"], ["lanes"]) for e in x):
        return None
    after = c
    for e in x:
        after = setpath(after, e["path"], e["after"])
    n, ls = alt(after.get("cap"), o["cap0"]), after.get("lanes")
    return f"the record would have {len(ls)} lanes, more than its cap of {text(n, dump)}" if isinstance(ls, list) and len(ls) > n else None


def applied(o, c, held, p, w, sk, err):
    """presetapply_(): the changes of the preset p ({id, version, set}) but the rules sk, written once, the record's
    preset field set; w is apply or putback. One that writes the cap or the lanes is refused whole when the record
    it would make has more lanes than its cap (cap0 when that is null), whichever of the two it writes or leaves as it
    is; the cap is written first."""
    d = diff(c, p, o)
    x = [{**e, "kept": "skipped" if e["key"] in sk else None} for e in d["changes"] if e["kept"] is None]
    x = [{"key": e["key"], "path": e["path"], "after": e["after"]}
         for e in pairkept(c, pairkept(c, x, "teststep", "solo", "refused"), "testskip", True, "refused") if e["kept"] is None]
    x = [e for e in x if e["path"] == ["cap"]] + [e for e in x if e["path"] != ["cap"]]
    y = lanesbad(c, x, o)
    if y:
        raise Refused(f"conveyor: preset {w} {text(p['id'], dump)}: {y}; nothing changed", 2)
    top = newest(c, x, o)
    sn = seen(c, x, o)
    st = p["set"]
    if w == "apply":
        left = [e["path"] for e in d["changes"] if e["path"] not in [y["path"] for y in x]]
        st = pset([e for e in (pmachine(e, c, o) for e in pflat(p["set"])) if e["path"] not in left])
    pre = dot(c, "preset")
    if pre is not None and not isinstance(pre, dict):
        raise Fails("cannot delete a field of a preset that is not an object")
    was = {"preset": None if pre is None else {k: v for k, v in pre.items() if k != "was"}}
    for e in x:
        was = setpath(was, e["path"], getpath(c, e["path"]))
    pf = {"id": p["id"], "version": p.get("version"), "at": clock(o.get("clock")), "set": st, "was": was}
    return save(o, c, put(c, x, top, pf, sn), held, f"{w} {text(p['id'], dump)}", err)


def apply(o, args, err):
    """presetapply(): apply <id> [--version <n>] [--skip <rule>]..."""
    p, rest, sk, v = get(o, args[0]), args[1:], [], ""
    while len(rest) >= 2 and (rest[0] == "--skip" or rest[0] == "--version" and re.fullmatch("[1-9][0-9]{0,8}", rest[1])):
        sk, v = (sk + [rest[1]], v) if rest[0] == "--skip" else (sk, rest[1])
        rest = rest[2:]
    if rest:
        raise Refused("usage: conveyor.sh preset apply <id> [--version <n>] [--skip <rule>]...", 2)
    if v and text(p.get("version"), dump) != v:
        raise Refused(f"conveyor: preset {text(p['id'], dump)} is at version {text(p.get('version'), dump)} now, not the version "
                      f"{v} that was previewed: preview it again; nothing changed", 2)
    c, held = record(o)
    return applied(o, c, held, p, "apply", sk, err)


def putback(o, args, err):
    """presetputback(): put back each rule named (none named: every rule) of the set the preset in force applied."""
    c, held = record(o)
    pre = dot(c, "preset")
    if not isinstance(pre, dict) or not isinstance(pre.get("set"), dict):
        raise Refused("conveyor: no preset in force to put back; nothing changed")
    p = {"id": pre.get("id"), "version": pre.get("version"), "set": pre["set"]}
    try:
        keys = [e["key"] for e in pflat(p["set"])]
    except Fails:
        keys = []
    return applied(o, c, held, p, "putback", [k for k in keys if k not in args] if args else [], err)


def undo(o, args, err):
    """presetundo(): each rule the last apply changed back to its value before, and the preset in force before; refused
    whole when the record it would make has more lanes than its cap (lanesbad())."""
    if args and (len(args) != 2 or args[0] != "--at"):
        raise Refused("usage: conveyor.sh preset undo [--at <time>]", 2)
    c, held = record(o)
    pre = dot(c, "preset")
    if args and not same(dot(pre, "at"), args[1]):
        said = "no preset is in force" if pre is None else f"the apply in force is {text(pre.get('id'), dump)} at {text(pre.get('at'), dump)}"
        raise Refused(f"conveyor: the last preset apply is not the one made at {args[1]}: {said}; nothing changed", 2)
    was = dot(pre, "was")
    # Only an admin changes suiteMachine, guard, account, or reviewAccount (diff()): a Board member's Undo never puts one back.
    if o.get("member") and isinstance(was, dict):
        if "suiteMachine" in was:
            raise Refused("conveyor: preset undo: only an admin undoes an apply that changed where the release suite runs; nothing changed", 2)
        if "guard" in was:
            raise Refused("conveyor: preset undo: only an admin undoes an apply that changed the usage guard; nothing changed", 2)
        if "account" in was or "reviewAccount" in was:
            raise Refused("conveyor: preset undo: only an admin undoes an apply that changed the account; nothing changed", 2)
    try:
        if not isinstance(was, dict):
            raise Fails("no was")
        x = [{"key": e["key"], "path": e["path"], "after": e["value"]} for e in pflat({k: v for k, v in was.items() if k != "preset"})]
    except Fails as e:
        raise Refused("conveyor: no preset apply to undo; nothing changed") from e
    y = lanesbad(c, x, o)
    if y:
        raise Refused(f"conveyor: preset undo: {y}; nothing changed", 2)
    new = put(c, x, newest(c, x, o), was.get("preset"), seen(c, x, o))
    return save(o, c, new, held, "undo", err)


def run(o, a, args, err):
    """The preset action a with args: the text it prints."""
    if a == "list":
        return dump(listing(o))
    if a == "show":
        return dump(get(o, args[0]))
    if a == "diff":
        p = get(o, args[0])
        return dump(diff(record(o)[0], p, o))
    return {"apply": apply, "putback": putback, "undo": undo}[a](o, args, err)
