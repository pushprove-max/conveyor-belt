# SPDX-License-Identifier: Apache-2.0
"""The control record's seat actions in Python (part 2 of the port of lib/control.sh's control()): model, reviewer,
judge and tests (the project's seats, and the judge's on, always, rare and light), card (one issue's own seats,
checked as cardok() checks them, as are the light judge and heals) and heals (the Self-heals steps' models). Each changes the record as control() does, or is Refused with 2 and changes nothing.

What the record cannot tell is the caller's, given as keys (pylib/control/__init__.py): clinames (CLINAMES) and
efforts (EFFORTS, lib/paths.sh), the engine's; clis, the host's report (hostclis(), lib/control.sh), for a seat set to
a CLI; allowed, the models.allowed in force (modelsallowed()), for a card's seat set to a model.

The seats in force, as lib/control.sh works them out, each from the texts its caller gives (the questions seats,
allowed and settings of pylib/control/__init__.py): seats() is seat()'s jq (SEATNOW, JUDGENOW, PERCARD and FIXSEAT,
with PICKSEAT and PICKSEATS), allowed() is modelsallowed()'s and settings() is modelsettings()'s (SETTINGS). Each
gives what that jq prints, and Fails where it fails.
"""
import json
import re

from .core import ISSUE, Refused, bad, dump, load
from .jq import Fails, alt, dot, first, getpath, index, same, setpath

# A model a seat is set to with its CLI: one word that starts with a letter or a digit, so no CLI reads it as an option.
MODEL = re.compile(r"[A-Za-z0-9][\]A-Za-z0-9._:/@\[-]{0,191}")
KIND = re.compile("[A-Za-z0-9][A-Za-z0-9_-]{0,39}")
LEVEL = re.compile("P[0-3]")
SEATS = ("builder", "reviewer", "judge")


def need(o, a, *keys):
    """o's values of keys; Refused (2) naming the first key o has not."""
    for k in keys:
        if k not in o:
            raise Refused(f"conveyor: control {a} needs {k}= from its caller; nothing changed", 2)
    return [o[k] for k in keys]


def strs(x):
    """jq's `x // [] | map(strings)`: x's strings, x being a list or an object (its values), or null or false (none);
    Refused (1) for any other, on which jq fails."""
    if x is None or x is False:
        return []
    if isinstance(x, (list, dict)):
        return [v for v in (x.values() if isinstance(x, dict) else x) if isinstance(v, str)]
    raise Refused("conveyor: the models.allowed in force is not lists of models; nothing changed")


def okmodels(a, s):
    """OKMODELS' okmodels(s) (lib/paths.sh) of the models.allowed a: the pack's models for the seat s, by CLI."""
    if a is not None and not isinstance(a, dict):
        raise Refused("conveyor: the models.allowed in force is not a JSON object; nothing changed")
    a = a or {}

    def match(p, k):
        return [m for m in strs(a.get(k)) if re.search(p, m)]

    agy = match("^[A-Za-z0-9][A-Za-z0-9._:-]*$", "antigravity")
    if s == "builder":
        return {"claude": strs(a.get("claude")), "opencode": match("^opencode:[^/]+/.", "opencode"),
                "codex": strs(a.get("codex-builder")), "antigravity": agy}
    return {"codex": [m for m in strs(a.get("codex")) if not m.startswith("opencode:")],
            "claude": [m for m in strs(a.get("claude-reviewer")) if not m.startswith("opencode:")],
            "opencode": match(r"^opencode:[^/\s]+/\S+$", "opencode"), "antigravity": agy}


def allowedin(o, a):
    """o's allowed (the models.allowed in force, as JSON text) read; Refused (2) when o has none, (1) when not JSON."""
    text = need(o, a, "allowed")[0]
    try:
        return json.loads(text)
    except ValueError as e:
        raise Refused(f"conveyor: the models.allowed in force (allowed=) is not JSON: {e}; nothing changed") from e


def cardok(a, efforts, s, m, f, kind=None):
    """cardok(), lib/control.sh: why the seat s of one card is refused for the model m at the effort f ("": none),
    given the models.allowed a and EFFORTS; "" when it is taken. kind, the okmodels() list s takes: by default builder
    for the builder, else reviewer."""
    kind = kind or ("builder" if s == "builder" else "reviewer")
    ok = okmodels(a, kind)
    g = next((k for k, v in ok.items() if m in v), None)
    if g is None:
        every = [x for v in ok.values() for x in v]
        codex = "" if kind == "builder" else (", with the Codex models that Codex reports when it sets no list or its codex "
                                           "list has a model in it,")
        listed = "it lists none" if not every else "it allows " + ", ".join(every)
        return f"{m} is not one of the models the pack's models.allowed{codex} lets the {s} run: {listed}"
    if f == "":
        return ""
    takes = efforts.get(g)
    if takes is None:
        raise Refused(f"conveyor: the efforts (efforts=) name none for {g}; nothing changed")
    if f not in takes:
        return f"{g} takes no effort {f} (it takes {', '.join(takes)})"
    return ""


def judgelight(c, args, o):
    """judge light <model> [effort]|default: the light judge (judgeLight), a model the pack's models.allowed (o's
    allowed) lists for the review, at an effort its CLI takes, as cardok() checks a card's judge; default clears it."""
    if args[1:] == ["default"]:
        c["judgeLight"] = None
        return
    if not 2 <= len(args) <= 3:
        bad("judge", args)
    why = cardok(allowedin(o, "judge"), need(o, "judge", "efforts")[0], "judge", args[1], args[2] if len(args) == 3 else "")
    if why:
        raise Refused(f"conveyor: {why}; nothing changed", 2)
    c["judgeLight"] = {"model": args[1], **({"effort": args[2]} if len(args) == 3 else {})}


def judgeway(c, args, o):
    """judge on|off, judge always [<kind>...], judge rare <P0-P3>...|none and judge light (judgelight()); False for
    any other judge action."""
    if args[0] == "light":
        judgelight(c, args, o)
    elif args[0] in ("on", "off"):
        if len(args) != 1:
            bad("judge", args)
        c["judgeOn"] = args[0] == "on"
    elif args[0] == "always":
        if not all(KIND.fullmatch(x) for x in args[1:]):
            bad("judge", args)
        c["judgeAlways"] = [x for i, x in enumerate(args[1:]) if x not in args[1:i + 1]]
    elif args[0] == "rare":
        if args[1:] == ["none"]:
            c["judgeRare"] = []
        elif len(args) < 2 or not all(LEVEL.fullmatch(x) for x in args[1:]):
            bad("judge", args)
        else:
            c["judgeRare"] = sorted(set(args[1:]))
    else:
        return False
    return True


def seat(c, a, args, o):
    """model, reviewer, judge, tests, fix or test-fix <cli> <model> [effort], or default: the seat (test-fix's key is
    testFix) on that CLI, model and effort (one the CLI takes; an OpenCode one's as its model's variant), the CLI
    installed on this host (o's clis); default clears it."""
    if a == "judge" and args and judgeway(c, args, o):
        return
    if not 1 <= len(args) <= 3 or (args[0] == "default" and len(args) != 1):
        bad(a, args)
    k = "testFix" if a == "test-fix" else a
    if args[0] == "default":
        c[k] = None
        return
    names, efforts, clis = need(o, a, "clinames", "efforts", "clis")
    if len(args) < 2 or args[0] not in names or not MODEL.fullmatch(args[1]):
        bad(a, args)
    g = args[0]
    if g not in clis:
        name = "antigravity (agy)" if g == "antigravity" else g
        raise Refused(f"conveyor: {name} is not installed on this host (not on PATH); nothing changed", 2)
    # The model's own efforts (modeleffs(): an Antigravity model's are those the host's report lists it with).
    takes = (modeleffs(args[1], g, efforts, clis) if g in efforts else None) or []
    if len(args) == 3 and args[2] not in takes:
        said = ", ".join(takes) if takes else "none: name the model alone"
        who = g if takes in ([], efforts.get(g)) else args[1]
        raise Refused(f"conveyor: {who} takes no effort {args[2]} (it takes {said}); nothing changed", 2)
    c[k] = {"cli": g, "model": args[1], "effort": args[2] if len(args) == 3 else None}


# The Self-heals steps `control heals` sets (healsmodel(), lib/healscheck.sh), each with the okmodels() list it takes:
# a step that reads only takes a model the pack allows the reviewer, and one that changes files (the fix's fixer and
# second model) a model it allows the builder.
HEALSTEPS = {"check.first": "reviewer", "check.second": "reviewer", "fix.fixer": "builder", "fix.judge": "reviewer",
             "fix.second": "builder"}


def heals(c, a, args, o):
    """heals <step> <model> [effort] | heals <step> default: the model of a Self-heals step (heals.check.first or
    second, heals.fix.fixer, judge or second), a model the pack's models.allowed (o's allowed) lists for the step's
    kind (HEALSTEPS) on Claude, Codex or OpenCode, at an effort its CLI takes (cardok()); default takes it off."""
    if not 2 <= len(args) <= 3 or args[0] not in HEALSTEPS or (args[1] == "default" and len(args) != 2):
        bad(a, args)
    ks = HEALSTEPS[args[0]]
    kind, step = args[0].split(".")
    h = dict(c.get("heals") or {})
    part = dict(h.get(kind) or {})
    if args[1] == "default":
        part.pop(step, None)
    else:
        al = allowedin(o, a)
        f = args[2] if len(args) == 3 else ""
        why = cardok(al, need(o, a, "efforts")[0], f"Self-heals {args[0]} step", args[1], f, ks)
        if why:
            raise Refused(f"conveyor: {why}; nothing changed", 2)
        g = of(okmodels(al, ks), args[1])
        if g not in ("claude", "codex", "opencode"):
            raise Refused(f"conveyor: {args[1]} runs on {g}, and a Self-heals step runs on claude, codex or opencode; nothing changed", 2)
        part[step] = {"model": args[1], "effort": f or None}
    if part:
        h[kind] = part
    else:
        h.pop(kind, None)
    if h:
        c["heals"] = h
    else:
        c.pop("heals", None)


def card(c, a, args, o):
    """card <issue> clear, card <issue> <builder|reviewer|judge> clear, card <issue> <seat> <model> [effort]: one
    issue's own seats, each a model the pack's models.allowed (o's allowed) lists for the seat, at an effort its CLI
    takes (cardok()); clear takes one seat off, or all of them."""
    if len(args) < 2 or not ISSUE.fullmatch(args[0]):
        bad(a, args)
    n, s = args[0], args[1]
    cards = c.get("cards") or {}
    if s == "clear":
        if len(args) != 2:
            bad(a, args)
        cards.pop(n, None)
    elif s not in SEATS or not 3 <= len(args) <= 4 or (args[2] == "clear" and len(args) != 3):
        bad(a, args)
    elif args[2] == "clear":
        if cards.get(n) is not None:
            cards[n].pop(s, None)
            if cards[n] == {}:
                del cards[n]
    else:
        why = cardok(allowedin(o, a), need(o, a, "efforts")[0], s, args[2], args[3] if len(args) == 4 else "")
        if why:
            raise Refused(f"conveyor: {why}; nothing changed", 2)
        one = cards.get(n) or {}
        one[s] = {"model": args[2], **({"effort": args[3]} if len(args) == 4 else {})}
        cards[n] = one
    c["cards"] = cards


def flat(ok):
    """[okmodels(s)[][]]: every model of okmodels()'s answer, in its order."""
    return [m for v in ok.values() for m in v]


def of(ok, m):
    """The first CLI of okmodels()'s answer ok that lists m; None with none."""
    return next((k for k, v in ok.items() if index(v, m) is not None), None)


def attempt(f):
    """jq's [try f] | first: f(), or None when it fails."""
    try:
        return f()
    except (Fails, Refused):
        return None


def ocmark(x):
    """SEATNOW's ocmark: an OpenCode seat's model with its opencode: mark."""
    if x["agent"] == "opencode":
        if not isinstance(x["model"], str):
            raise Fails("startswith() requires string inputs")
        if not x["model"].startswith("opencode:"):
            x["model"] = "opencode:" + x["model"]
    return x


def seatnow(a, s, c):
    """SEATNOW's seatnow(s; c) of the models.allowed a: the seat s of the record c, {model, effort, agent}; None
    when it has none (jq's empty)."""
    ok = okmodels(a, s)
    o = alt(dot(alt(c, {}), {"builder": "model", "reviewer": "reviewer"}[s]), {})
    if not (dot(o, "model") is not None and (dot(o, "cli") is not None or index(flat(ok), dot(o, "model")) is not None)):
        o = {}
    m = alt(dot(o, "model"), first(flat(ok)))
    x = ocmark({"model": m, "effort": alt(dot(o, "effort"), "medium"), "agent": alt(dot(o, "cli"), of(ok, m))})
    if x["agent"] == "antigravity" or (s == "builder" and x["agent"] == "opencode"):
        x["effort"] = alt(dot(o, "effort"), "")
    return x if isinstance(x["model"], str) and isinstance(x["effort"], str) and x["agent"] is not None else None


def judgenow(a, c, r):
    """JUDGENOW's judgenow(c; r): the review's judge of the record c beside the reviewer's seat r; None with none."""
    al = okmodels(a, "reviewer")
    if not isinstance(dot(r, "agent"), str):
        raise Fails("cannot delete a field of null")
    ok = {k: v for k, v in al.items() if k != r["agent"]}
    o = alt(dot(alt(c, {}), "judge"), {})
    g = None if dot(o, "model") is None else alt(dot(o, "cli"), of(al, o["model"]))
    if g is not None:
        return ocmark({"model": o["model"], "effort": alt(dot(o, "effort"), "" if g == "antigravity" else "medium"), "agent": g})
    m = first(flat(ok))
    if m is None:
        return None
    g = of(ok, m)
    return {"model": m, "effort": "" if g == "antigravity" else "medium", "agent": g}


def cardset(c, n):
    """PERCARD's cardset(c; n): the seats the record c keeps for the issue n."""
    return alt(dot(alt(dot(alt(c, {}), "cards"), {}), n), {})


def percard(a, c, n):
    """PERCARD's percard(c; n): the record c with the issue n's own seats in place of the project's."""
    p = cardset(c, n)
    ok = {"builder": flat(okmodels(a, "builder")), "reviewer": flat(okmodels(a, "reviewer"))}
    for k, f, s in (("builder", "model", "builder"), ("reviewer", "reviewer", "reviewer"), ("judge", "judge", "reviewer")):
        m = dot(dot(p, k), "model")
        if m is not None and index(ok[s], m) is not None:
            ef = dot(p[k], "effort")
            c = setpath(c, [f], {"model": m, "effort": dot(alt(dot(c, f), {}), "effort") if ef is None or ef is False else ef})
    return c


def cardfit(x, c, n, e, k):
    """PERCARD's cardfit(c; n; e; k) of the seat x: medium (an Antigravity one "") for a card's seat k that took the
    project's effort and whose CLI does not take it. A card's OpenCode builder takes none of the project's ("": no
    variant): OpenCode's variants differ by model, so another model's effort may be one it refuses (issue 3066)."""
    o = dot(cardset(c, n), k)
    if x is None or dot(o, "model") is None or dot(o, "effort") is not None or x["effort"] is None \
            or (x["agent"] in ("antigravity", "opencode") and x["effort"] == ""):
        return x
    if k == "builder" and x["agent"] == "opencode":
        return {**x, "effort": ""}
    if index(alt(dot(e, alt(x["agent"], "")), []), x["effort"]) is None:
        return {**x, "effort": "" if x["agent"] == "antigravity" else "medium"}
    return x


def fixseat(a, c, k, b):
    """FIXSEAT's fixseat(c; k; b): the record c's own seat k (fix or testFix), else the builder's b."""
    o = dot(alt(c, {}), k)
    if o is not None and (dot(o, "cli") is not None or index(flat(okmodels(a, "builder")), dot(o, "model")) is not None):
        return attempt(lambda: seatnow(a, "builder", {"model": o}))
    return b


def picked(a, c, n, seats):
    """seat()'s PICKSEAT and PICKSEATS: the record c with each (key, seat) of seats as the issue n's own seat key,
    unless the owner set one whose model the pack allows that seat."""
    for k, v in seats:
        x = getpath(c, ["cards", n, k])
        own = x is not None and dot(x, "model") is not None \
            and index(flat(okmodels(a, "builder" if k == "builder" else "reviewer")), x["model"]) is not None
        c = setpath(c, ["cards", n, k], x if own else v)
    return c


def seats(a, c, n, e, pick="", picks=""):
    """seat()'s seats of the record c (text) for the issue n ("": the project's), given the texts of models.allowed
    a, EFFORTS e, PICKSEAT pick and PICKSEATS picks: the builder's, reviewer's, judge's, fix's and testFix's, each
    {model, effort, agent} or None."""
    text = c
    a, c, e = load(a), load(c), load(e)
    if pick and n:
        c = picked(a, c, n, [("builder", load(pick))])
        text = dump(c)
    if picks and n:
        p = load(picks)
        if not isinstance(p, dict) and p != []:
            raise Fails("PICKSEATS is not an object")
        c = picked(a, c, n, list(p.items()) if p else [])
        text = dump(c)
    # A record whose text has no key "<issue>" keeps no seats for the card: the project's.
    if f'"{n}":' not in text:
        n = ""
    pc = percard(a, c, n)
    b = cardfit(attempt(lambda: seatnow(a, "builder", pc)), c, n, e, "builder")
    r = cardfit(attempt(lambda: seatnow(a, "reviewer", pc)), c, n, e, "reviewer")
    rj = attempt(lambda: seatnow(a, "reviewer", c))
    j = None if rj is None else cardfit(attempt(lambda: judgenow(a, pc, rj)), c, n, e, "judge")
    return [b, r, j, fixseat(a, c, "fix", b), fixseat(a, c, "testFix", b)]


def allowed(pack, report, models0):
    """modelsallowed()'s answer, as jq -c prints it, from the texts of the pack's models.allowed ("": none), the host's
    report (HOST_R; "": none) and MODELS0: "" when it prints nothing; Fails where its jq fails."""
    h = load(report or "null")
    if pack:
        p = load(pack)
        if h is not None and not isinstance(h, dict):
            return ""
        x = dot(h, "codex")
        if isinstance(p, dict) and isinstance(x, list) and isinstance(p.get("codex"), list) and p["codex"]:
            out = []
            for m in p["codex"] + x:
                if index(out, m) is None:
                    out.append(m)
            p = {**p, "codex": out}
        return dump(p)
    d, x = load(models0), dot(h, "codex")
    if isinstance(x, list) and x:
        d = {**d, "codex": x}
    elif isinstance(h, dict) and "codex" not in h:
        d = {**d, "codex": []}
    return dump(d)


def missing(x, h):
    """MISSING's missing(h) of the seat x: why its CLI cannot start on this host; None when it can."""
    if x is None or x["agent"] is None:
        return None
    if not isinstance(h, dict):
        raise Fails("has() of a report that is not an object")
    if x["agent"] in h:
        return None
    return f"{'antigravity (agy)' if x['agent'] == 'antigravity' else x['agent']} is not installed on this host (not on PATH)"


def offer(s, e, h):
    """SETTINGS' offer(s; h): each CLI of the host's report h with its models and the efforts it takes in seat s (jq's
    with_entries reads an empty list as {})."""
    if h == []:
        return {}
    if not isinstance(h, dict):
        raise Fails("the host's report is not an object")
    return {k: {"models": v, "efforts": dot(e, k)} for k, v in h.items()}


def agylisted(h):
    """The host's report h's antigravity list (jq's (h | objects | .antigravity) // [] | arrays); [] with none."""
    x = h.get("antigravity") if isinstance(h, dict) else None
    return x if isinstance(x, list) else []


def modeleffs(m, g, e, h):
    """OKMODELS' modeleffs(g; e; h) (lib/paths.sh) of the model m of the CLI g: an Antigravity model's efforts are those
    the host's report h lists a slug for (its name with no effort at its end, then -<effort>); none listed, and a model
    of another CLI, its CLI's EFFORTS (e)."""
    if g != "antigravity":
        return dot(e, g)
    every = e["antigravity"]
    s, listed = re.sub("-(" + "|".join(every) + ")$", "", m), agylisted(h)
    return [f for f in every if f"{s}-{f}" in listed] or every


def byagy(ok, e, h):
    """SETTINGS' byagy(ok): {<model>: its efforts (modeleffs)} for each Antigravity model of ok and of the report h,
    each of the report's by its slug and by its name with no effort at its end. EFFORTS' antigravity list is read only
    for a model, as the jq reads it: efforts with no antigravity key and no Antigravity model give {}."""
    out, cut = {}, lambda: "-(" + "|".join(e["antigravity"]) + ")$"
    for m in ok["antigravity"] + [y for x in agylisted(h) if isinstance(x, str) for y in (x, re.sub(cut(), "", x))]:
        out[m] = modeleffs(m, "antigravity", e, h)
    return out


def bycli(ok):
    """SETTINGS' bycli: okmodels()'s answer with each OpenCode model's opencode: mark left out."""
    return {k: [re.sub("^opencode:", "", m, count=1) for m in v] for k, v in ok.items()}


def one(a, c, e, h, s, now):
    """SETTINGS' one(s; k; now): the settings of the seat s (builder or reviewer), now being its seat in force."""
    ok = okmodels(a, s)
    o = alt(dot(alt(c, {}), {"builder": "model", "reviewer": "reviewer"}[s]), {})
    put = dot(o, "model") is not None and (dot(o, "cli") is not None or index(flat(ok), dot(o, "model")) is not None)
    g = dot(now, "agent")
    return {"model": alt(dot(now, "model"), None), "effort": alt(dot(now, "effort"), None),
            "modelFrom": "control" if put else "seed", "effortFrom": "control" if put and dot(o, "effort") is not None else "seed",
            "choices": flat(ok), "allowed": bycli(ok),
            "efforts": dot(e, alt(g, {"builder": "claude", "reviewer": "codex"}[s])),
            "agent": alt(g, None), "modelEfforts": byagy(ok, e, h), "clis": offer(s, e, h), "missing": missing(now, h)}


def judging(a, c, e, h, r):
    """SETTINGS' judge: the settings of the review's judge beside the reviewer's seat r."""
    al = okmodels(a, "reviewer")
    j = judgenow(a, c, r)
    o = alt(dot(alt(c, {}), "judge"), {})
    put = j is not None and dot(o, "model") is not None and (dot(o, "cli") is None or same(o["cli"], j["agent"])) \
        and same(ocmark({"model": o["model"], "agent": j["agent"]})["model"], j["model"])
    return {**(j or {"model": None, "effort": None, "agent": None}),
            "modelFrom": "control" if put else "seed", "effortFrom": "control" if put and dot(o, "effort") is not None else "seed",
            "choices": flat(al), "allowed": bycli(al), "efforts": [] if j is None else dot(e, j["agent"]),
            "default": first([m for k, v in al.items() if k != r["agent"] for m in v]), "modelEfforts": byagy(al, e, h),
            "clis": offer("judge", e, h),
            "missing": missing(j, h)}


def settings(a, c, e, h):
    """modelsettings()'s answer (SETTINGS' settings(c; e; h)), as jq -c prints it, from the texts of models.allowed
    a, the control record c, EFFORTS e and the host's report h: "" when a is none; Fails where its jq fails."""
    c, e, h = load(c), load(e), load(h)
    if not a.strip():
        return ""
    a = load(a)
    b, r = seatnow(a, "builder", c), seatnow(a, "reviewer", c)
    return dump({"builder": one(a, c, e, h, "builder", b), "reviewer": one(a, c, e, h, "reviewer", r),
                 "judge": None if r is None else judging(a, c, e, h, r)})
