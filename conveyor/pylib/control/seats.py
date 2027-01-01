# SPDX-License-Identifier: Apache-2.0
"""The control record's seat actions in Python (part 2 of the port of lib/control.sh's control()): model, reviewer,
judge and tests (the project's seats, and the judge's on, skip-p01, always, rare and light), card (one issue's own seats,
checked as seatok() checks them, as are the light judge and heals) and heals (the Self-heals steps' models). Each
changes the record as control() does, or is Refused with 2 and changes nothing.

What the record cannot tell is the caller's, given as keys (pylib/control/__init__.py): clinames (CLINAMES) and
efforts (EFFORTS, lib/paths.sh), the engine's; clis, the host's report (hostclis(), lib/control.sh); catalog, the
per-CLI model catalog in force (modelcatalog()).

The seats in force, as lib/control.sh works them out, each from the texts its caller gives (the questions seats,
catalog and settings of pylib/control/__init__.py): seats() works out builder, reviewer, judge, fix and testFix,
catalog() builds the model catalog from the host's report, and settings() produces modelSettings.
Each gives what the engine prints, and Fails where its input is invalid.
"""
import json
import re

from .core import ISSUE, Refused, bad, dump, load
from .jq import Fails, alt, dot, first, getpath, index, same, setpath

# A model a seat is set to with its CLI: one word that starts with a letter or a digit, so no CLI reads it as an option.
MODEL = re.compile(r"[A-Za-z0-9][\]A-Za-z0-9._:/@\[-]{0,191}")
KIND = re.compile("[A-Za-z0-9][A-Za-z0-9_-]{0,39}")
LEVEL = re.compile("P[23]")
SEATS = ("builder", "reviewer", "judge")
CLIS = ("claude", "codex", "opencode", "antigravity")
SEAT_ORDER = {
    "builder": ("claude", "opencode", "codex", "antigravity"),
    "reviewer": ("codex", "claude", "opencode", "antigravity"),
    "judge": ("codex", "claude", "opencode", "antigravity"),
}
PREFIX_CLI = (("claude-", "claude"), ("gpt-", "codex"), ("opencode:", "opencode"), ("gemini-", "antigravity"))
HEALSTEPS = {"check.first": "reviewer", "check.second": "reviewer", "fix.fixer": "builder", "fix.judge": "reviewer",
             "fix.second": "builder"}


def acctgroup(cli, model):
    """The account part of the key of a model's usage limit: "", the default login, but on Antigravity, whose account
    has one limit for its Gemini models and one for its third-party models (Claude and GPT): gemini or third-party."""
    if cli != "antigravity":
        return ""
    return "gemini" if isinstance(model, str) and model.lower().startswith("gemini") else "third-party"


def need(o, a, *keys):
    """o's values of keys; Refused (2) naming the first key o has not."""
    for k in keys:
        if k not in o:
            raise Refused(f"conveyor: control {a} needs {k}= from its caller; nothing changed", 2)
    return [o[k] for k in keys]


def _norm_one(cli, raw):
    """Normalize one raw model string for cli, or return None if invalid for that CLI."""
    if not isinstance(raw, str) or not raw:
        return None
    if cli == "opencode":
        m = raw if raw.startswith("opencode:") else f"opencode:{raw}"
        return m if re.search(r"^opencode:[^/\s]+/\S+$", m) else None
    if cli == "antigravity":
        return raw if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:-]*", raw) else None
    if cli == "codex" and raw.startswith("opencode:"):
        return None
    return raw


def _norm_models(cli, items):
    """Normalized, deduplicated model strings for one CLI from its report."""
    out = []
    for raw in items if isinstance(items, list) else ():
        m = _norm_one(cli, raw)
        if m is not None and m not in out:
            out.append(m)
    return out


def _as_catalog(cat):
    """Validate that cat is a dict of {cli: [model, ...]}."""
    if cat is not None and not isinstance(cat, dict):
        raise Refused("conveyor: the model catalog in force is not a JSON object; nothing changed")
    out = {}
    for k, v in (cat or {}).items():
        if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
            raise Refused("conveyor: the model catalog in force is not lists of models; nothing changed")
        out[k] = v
    return out


def catalog(report):
    """Only the installed CLIs and their reported models, in answer order."""
    h = load(report)
    if not isinstance(h, dict):
        return ""
    return dump({k: _norm_models(k, h[k]) for k in CLIS if k in h})


def resolve_cli(cat, model, cli=None):
    """One shared CLI resolver: explicit cli first, then the CLI whose catalog lists model, then prefix fallback
    (claude- -> claude, gpt- -> codex, opencode: -> opencode, gemini- -> antigravity); None when unresolved."""
    if isinstance(cli, str) and cli:
        return cli
    if not isinstance(model, str) or not model:
        return None
    c = _as_catalog(cat)
    for k in CLIS:
        if model in c.get(k, ()):
            return k
    for prefix, k in PREFIX_CLI:
        if model.startswith(prefix):
            return k
    return None


def catalogin(o, a):
    """o's catalog (the model catalog in force, as JSON text) read; Refused (2) when missing, (1) when not JSON."""
    text = need(o, a, "catalog")[0]
    try:
        return json.loads(text)
    except ValueError as e:
        raise Refused(f"conveyor: the model catalog in force (catalog=) is not JSON: {e}; nothing changed") from e


def seatok(cat, efforts, s, m, f, cli=None, clis=None):
    """Why seat s is refused for model m at effort f ("": none), optionally with explicit cli and host clis report;
    "" when taken. Never refuses a model because a list lacks it."""
    c = _as_catalog(cat)
    if not isinstance(m, str) or not MODEL.fullmatch(m):
        return f"{m} is not a well-formed model name"
    if cli and cli not in CLIS:
        return f"unknown CLI {cli} (use {', '.join(CLIS)})"
    g = resolve_cli(c, m, cli)
    if g is None:
        return f"cannot tell which CLI runs {m}: name its CLI ({', '.join(CLIS)})"
    if isinstance(clis, dict) and g not in clis:
        name = "antigravity (agy)" if g == "antigravity" else g
        return f"{name} is not installed on this host (not on PATH)"
    if f == "":
        return ""
    takes = (modeleffs(m, g, efforts, clis if isinstance(clis, dict) else {}) if g in efforts else None) or []
    if f not in takes:
        said = ", ".join(takes) if takes else "none: name the model alone"
        who = g if takes in ([], efforts.get(g)) else m
        return f"{who} takes no effort {f} (it takes {said})"
    return ""


def _parse_model_args(args, names):
    """Parse [<cli>] <model> [<effort>] from args (length 1..3): returns (cli_or_None, model, effort_or_empty) or None."""
    if not 1 <= len(args) <= 3:
        return None
    if len(args) >= 2 and args[0] in names:
        return args[0], args[1], (args[2] if len(args) == 3 else "")
    if len(args) == 3:
        return None
    return None, args[0], (args[1] if len(args) == 2 else "")


def judgelight(c, args, o):
    """judge light [<cli>] <model> [effort]|default: the light judge (judgeLight); default clears it."""
    if args[1:] == ["default"]:
        c["judgeLight"] = None
        return
    names, efforts = need(o, "judge", "clinames", "efforts")
    parsed = _parse_model_args(args[1:], names)
    if parsed is None:
        bad("judge", args)
    cli, model, effort = parsed
    cat = catalogin(o, "judge")
    why = seatok(cat, efforts, "judge", model, effort, cli=cli, clis=o.get("clis"))
    if why:
        raise Refused(f"conveyor: {why}; nothing changed", 2)
    g = resolve_cli(cat, model, cli)
    c["judgeLight"] = {"cli": g, "model": model, **({"effort": effort} if effort else {})}


def judgeway(c, args, o):
    """judge [skip-p01] on|off, judge always [<kind>...], judge rare <P2|P3>...|none and judge light (judgelight()); False for
    any other judge action."""
    if args[0] == "light":
        judgelight(c, args, o)
    elif args[0] in ("on", "off", "skip-p01"):
        skip = args[0] == "skip-p01"
        if len(args) != (2 if skip else 1) or args[-1] not in ("on", "off"):
            bad("judge", args)
        c["judgeSkipP01" if skip else "judgeOn"] = args[-1] == "on"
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
    takes = (modeleffs(args[1], g, efforts, clis) if g in efforts else None) or []
    if len(args) == 3 and args[2] not in takes:
        said = ", ".join(takes) if takes else "none: name the model alone"
        who = g if takes in ([], efforts.get(g)) else args[1]
        raise Refused(f"conveyor: {who} takes no effort {args[2]} (it takes {said}); nothing changed", 2)
    c[k] = {"cli": g, "model": args[1], "effort": args[2] if len(args) == 3 else None}


def heals(c, a, args, o):
    """heals <step> [<cli>] <model> [effort] | heals <step> default: the model of a Self-heals step (heals.check.first
    or second, heals.fix.fixer, judge or second); default takes it off."""
    if len(args) < 2 or args[0] not in HEALSTEPS or (args[1] == "default" and len(args) != 2):
        bad(a, args)
    kind, step = args[0].split(".")
    h = dict(c.get("heals") or {})
    part = dict(h.get(kind) or {})
    if args[1] == "default":
        part.pop(step, None)
    else:
        names, efforts = need(o, a, "clinames", "efforts")
        parsed = _parse_model_args(args[1:], names)
        if parsed is None:
            bad(a, args)
        cli, model, effort = parsed
        cat = catalogin(o, a)
        why = seatok(cat, efforts, f"Self-heals {args[0]} step", model, effort, cli=cli, clis=o.get("clis"))
        if why:
            raise Refused(f"conveyor: {why}; nothing changed", 2)
        g = resolve_cli(cat, model, cli)
        part[step] = {"cli": g, "model": model, "effort": effort or None}
    if part:
        h[kind] = part
    else:
        h.pop(kind, None)
    if h:
        c["heals"] = h
    else:
        c.pop("heals", None)


AUDIT_KEY = re.compile(r"default|[a-z][a-z0-9-]{0,31}")


def _parse_audit_spec(spec, names, efforts, clis, what):
    """Parse and validate <cli>:<model>:<effort> (colon-safe: split first and last ':') for control audits."""
    cli, sep1, rest = spec.partition(":")
    model, sep2, effort = rest.rpartition(":")
    if not (sep1 and sep2 and cli in names and effort):
        raise Refused(f'conveyor: "{spec}" is no {what}: give it as <cli>:<model>:<effort>; nothing changed', 2)
    why = seatok({}, efforts, what, model, effort, cli=cli, clis=clis)
    if why:
        raise Refused(f"conveyor: {why}; nothing changed", 2)
    return {"cli": cli, "model": model, "effort": effort}


def audits(c, a, args, o):
    """audits <scanner|default> [--model <spec>] [--fallback <spec>]... [--skeptic <spec>|off] [--reset]: save or clear one audit's model chain."""
    if not args or not AUDIT_KEY.fullmatch(args[0]):
        bad(a, args)
    key = args[0]
    rest = args[1:]
    saved = dict(c.get("audits") or {})
    if rest == ["--reset"]:
        saved.pop(key, None)
        c["audits"] = saved
        return
    if not rest or len(rest) % 2 != 0:
        bad(a, args)
    names, efforts = need(o, a, "clinames", "efforts")
    clis = o.get("clis")
    primary = None
    fallbacks = []
    skeptic = None
    skeptic_set = False
    for i in range(0, len(rest), 2):
        flag, val = rest[i], rest[i + 1]
        if flag == "--model":
            if primary is not None:
                raise Refused("conveyor: --model is given twice; nothing changed", 2)
            primary = _parse_audit_spec(val, names, efforts, clis, "audit model")
        elif flag == "--fallback":
            if len(fallbacks) >= 2:
                raise Refused("conveyor: at most 2 --fallback models may be given; nothing changed", 2)
            fallbacks.append(_parse_audit_spec(val, names, efforts, clis, "audit fallback"))
        elif flag == "--skeptic":
            if skeptic_set:
                raise Refused("conveyor: --skeptic is given twice; nothing changed", 2)
            skeptic_set = True
            skeptic = None if val == "off" else _parse_audit_spec(val, names, efforts, clis, "audit skeptic")
        else:
            bad(a, args)
    if primary is None:
        if skeptic_set and isinstance(saved.get(key), dict) and isinstance(saved[key].get("model"), dict) and not fallbacks:
            entry = dict(saved[key])
            if skeptic is None:
                entry.pop("skeptic", None)
            else:
                entry["skeptic"] = skeptic
            saved[key] = entry
            c["audits"] = saved
            return
        raise Refused("conveyor: control audits needs --model <cli>:<model>:<effort> or --reset; nothing changed", 2)
    entry = {"model": primary, "fallbacks": fallbacks}
    if skeptic_set and skeptic is not None:
        entry["skeptic"] = skeptic
    saved[key] = entry
    c["audits"] = saved


def card(c, a, args, o):
    """card <issue> clear, card <issue> <builder|reviewer|judge> clear, card <issue> <seat> [<cli>] <model> [effort]:
    one issue's own seats, keeping cli alongside model; clear takes one seat off, or all of them."""
    if len(args) < 2 or not ISSUE.fullmatch(args[0]):
        bad(a, args)
    n, s = args[0], args[1]
    cards = c.get("cards") or {}
    if s == "clear":
        if len(args) != 2:
            bad(a, args)
        cards.pop(n, None)
    elif s not in SEATS or len(args) < 3 or (args[2] == "clear" and len(args) != 3):
        bad(a, args)
    elif args[2] == "clear":
        if cards.get(n) is not None:
            cards[n].pop(s, None)
            if cards[n] == {}:
                del cards[n]
    else:
        names, efforts = need(o, a, "clinames", "efforts")
        parsed = _parse_model_args(args[2:], names)
        if parsed is None:
            bad(a, args)
        cli, model, effort = parsed
        cat = catalogin(o, a)
        why = seatok(cat, efforts, s, model, effort, cli=cli, clis=o.get("clis"))
        if why:
            raise Refused(f"conveyor: {why}; nothing changed", 2)
        g = resolve_cli(cat, model, cli)
        one = cards.get(n) or {}
        one[s] = {"cli": g, "model": model, **({"effort": effort} if effort else {})}
        cards[n] = one
    c["cards"] = cards


def flat(cat, s):
    """Every model of the catalog cat in seat s's CLI order."""
    c = _as_catalog(cat)
    return [m for k in SEAT_ORDER.get(s, CLIS) for m in c.get(k, ())]


def attempt(f):
    """jq's [try f] | first: f(), or None when it fails."""
    try:
        return f()
    except (Fails, Refused):
        return None


def ocmark(x):
    """An OpenCode seat's model with its opencode: mark."""
    if x["agent"] == "opencode":
        if not isinstance(x["model"], str):
            raise Fails("startswith() requires string inputs")
        if not x["model"].startswith("opencode:"):
            x["model"] = "opencode:" + x["model"]
    return x


def seatnow(cat, s, c):
    """The seat s of the record c from catalog cat, {model, effort, agent}; None when it has none."""
    c_map = _as_catalog(cat)
    o = alt(dot(alt(c, {}), {"builder": "model", "reviewer": "reviewer"}[s]), {})
    om = dot(o, "model")
    oc = dot(o, "cli")
    g = resolve_cli(c_map, om, oc) if isinstance(om, str) and om else None
    # A seat with no explicit cli (e.g. control-defaults.json's reviewer gpt-6.1-sol) falls back to the
    # catalog order when its resolved CLI is absent from this host.
    if g is not None and (oc is not None or g in c_map):
        m = om
    else:
        o = {}
        m = first(flat(c_map, s))
        g = resolve_cli(c_map, m) if m is not None else None
    if m is None or g is None:
        return None
    x = ocmark({"model": m, "effort": alt(dot(o, "effort"), "medium"), "agent": g})
    if x["agent"] == "antigravity" or (s == "builder" and x["agent"] == "opencode"):
        x["effort"] = alt(dot(o, "effort"), "")
    return x if isinstance(x["model"], str) and isinstance(x["effort"], str) and x["agent"] is not None else None


def judgenow(cat, c, r):
    """The review's judge of the record c beside the reviewer's seat r; None with none."""
    c_map = _as_catalog(cat)
    if not isinstance(dot(r, "agent"), str):
        raise Fails("cannot delete a field of null")
    o = alt(dot(alt(c, {}), "judge"), {})
    om = dot(o, "model")
    oc = dot(o, "cli")
    if isinstance(om, str) and om:
        g = resolve_cli(c_map, om, oc)
        if g is not None and (oc is not None or g in c_map):
            return ocmark({"model": om, "effort": alt(dot(o, "effort"), "" if g == "antigravity" else "medium"), "agent": g})
    other = {k: v for k, v in c_map.items() if k != r["agent"]}
    m = first(flat(other, "judge"))
    if m is None:
        return None
    g = resolve_cli(other, m)
    if g is None:
        return None
    return {"model": m, "effort": "" if g == "antigravity" else "medium", "agent": g}


def cardset(c, n):
    """The seats the record c keeps for the issue n."""
    return alt(dot(alt(dot(alt(c, {}), "cards"), {}), n), {})


def percard(cat, c, n):
    """The record c with the issue n's own seats in place of the project's (preserving cli when set)."""
    c_map = _as_catalog(cat)
    p = cardset(c, n)
    for k, f in (("builder", "model"), ("reviewer", "reviewer"), ("judge", "judge")):
        seat_o = dot(p, k)
        m = dot(seat_o, "model")
        if isinstance(m, str) and m:
            g = resolve_cli(c_map, m, dot(seat_o, "cli"))
            if g is None:
                raise Refused(f"conveyor: card #{n} {k} names {m} with no CLI, and cannot tell which CLI runs {m}: name its CLI ({', '.join(CLIS)})")
            ef = dot(seat_o, "effort")
            entry = {"cli": g, "model": m, "effort": dot(alt(dot(c, f), {}), "effort") if ef is None or ef is False else ef}
            c = setpath(c, [f], entry)
    return c


def cardfit(x, c, n, e, k):
    """medium (an Antigravity one "") for a card's seat k that took the project's effort and whose CLI does not take
    it. A card's OpenCode builder takes none of the project's ("": no variant)."""
    o = dot(cardset(c, n), k)
    if x is None or dot(o, "model") is None or dot(o, "effort") is not None or x["effort"] is None \
            or (x["agent"] in ("antigravity", "opencode") and x["effort"] == ""):
        return x
    if k == "builder" and x["agent"] == "opencode":
        return {**x, "effort": ""}
    if index(alt(dot(e, alt(x["agent"], "")), []), x["effort"]) is None:
        return {**x, "effort": "" if x["agent"] == "antigravity" else "medium"}
    return x


def fixseat(cat, c, k, b):
    """The record c's own seat k (fix or testFix), else the builder's b."""
    c_map = _as_catalog(cat)
    o = dot(alt(c, {}), k)
    m = dot(o, "model")
    if isinstance(o, dict) and isinstance(m, str) and m:
        g = resolve_cli(c_map, m, dot(o, "cli"))
        if g is None:
            raise Refused(f"conveyor: {k} names {m} with no CLI, and cannot tell which CLI runs {m}: name its CLI ({', '.join(CLIS)})")
        return seatnow(c_map, "builder", {"model": {**o, "cli": g}})
    return b


def picked(cat, c, n, seats):
    """The record c with each (key, seat) of seats as the issue n's own seat key, unless the owner set one."""
    c_map = _as_catalog(cat)
    for k, v in seats:
        x = getpath(c, ["cards", n, k])
        own = isinstance(x, dict) and isinstance(dot(x, "model"), str) and bool(dot(x, "model")) \
            and resolve_cli(c_map, x["model"], dot(x, "cli")) is not None
        c = setpath(c, ["cards", n, k], x if own else v)
    return c


def seats(cat, c, n, e, pick="", picks=""):
    """seat()'s seats of the record c (text) for the issue n ("": the project's), given the texts of catalog cat,
    EFFORTS e, PICKSEAT pick and PICKSEATS picks: builder, reviewer, judge, fix and testFix."""
    text = c
    cat, c, e = load(cat), load(c), load(e)
    if pick and n:
        c = picked(cat, c, n, [("builder", load(pick))])
        text = dump(c)
    if picks and n:
        p = load(picks)
        if not isinstance(p, dict) and p != []:
            raise Fails("PICKSEATS is not an object")
        c = picked(cat, c, n, list(p.items()) if p else [])
        text = dump(c)
    if f'"{n}":' not in text:
        n = ""
    pc = percard(cat, c, n)
    b = cardfit(attempt(lambda: seatnow(cat, "builder", pc)), c, n, e, "builder")
    r = cardfit(attempt(lambda: seatnow(cat, "reviewer", pc)), c, n, e, "reviewer")
    rj = attempt(lambda: seatnow(cat, "reviewer", c))
    j = None if rj is None else cardfit(attempt(lambda: judgenow(cat, pc, rj)), c, n, e, "judge")
    return [b, r, j, fixseat(cat, c, "fix", b), fixseat(cat, c, "testFix", b)]


def missing(x, h):
    """Why seat x's CLI cannot start on this host; None when it can."""
    if x is None or x["agent"] is None:
        return None
    if not isinstance(h, dict):
        raise Fails("has() of a report that is not an object")
    if x["agent"] in h:
        return None
    return f"{'antigravity (agy)' if x['agent'] == 'antigravity' else x['agent']} is not installed on this host (not on PATH)"


def offer(s, e, h):
    """Each CLI of the host's report h with its models and the efforts it takes in seat s."""
    if h == []:
        return {}
    if not isinstance(h, dict):
        raise Fails("the host's report is not an object")
    return {k: {"models": v, "efforts": dot(e, k)} for k, v in h.items()}


def agylisted(h):
    """The host's report h's antigravity list; [] with none."""
    x = h.get("antigravity") if isinstance(h, dict) else None
    return x if isinstance(x, list) else []


def agybase(m, e):
    return re.sub("-(" + "|".join(e["antigravity"]) + ")$", "", m)


def modeleffs(m, g, e, h):
    """The efforts model m of CLI g takes from EFFORTS (e) and host report h."""
    if g != "antigravity":
        return dot(e, g)
    every = e["antigravity"]
    s, listed = agybase(m, e), agylisted(h)
    return [f for f in every if f"{s}-{f}" in listed] or every


def byagy(cat, e, h):
    """{<model>: its efforts (modeleffs)} for each Antigravity model of cat and of the report h."""
    out = {}
    for m in list(cat.get("antigravity") or ()) + [y for x in agylisted(h) if isinstance(x, str) for y in (x, agybase(x, e))]:
        out[m] = modeleffs(m, "antigravity", e, h)
    return out


def bycli(cat):
    """The catalog with each OpenCode model's opencode: mark left out."""
    return {k: [re.sub("^opencode:", "", m, count=1) for m in v] for k, v in cat.items()}


def one(cat, c, e, h, s, now):
    """The settings of the seat s (builder or reviewer), now being its seat in force."""
    c_map = _as_catalog(cat)
    o = alt(dot(alt(c, {}), {"builder": "model", "reviewer": "reviewer"}[s]), {})
    om = dot(o, "model")
    oc = dot(o, "cli")
    g_o = resolve_cli(c_map, om, oc) if isinstance(om, str) and om else None
    put = g_o is not None and (oc is not None or g_o in c_map)
    g = dot(now, "agent")
    return {"model": alt(dot(now, "model"), None), "effort": alt(dot(now, "effort"), None),
            "modelFrom": "control" if put else "seed", "effortFrom": "control" if put and dot(o, "effort") is not None else "seed",
            "choices": flat(c_map, s), "models": bycli(c_map),
            "efforts": dot(e, alt(g, {"builder": "claude", "reviewer": "codex"}[s])),
            "agent": alt(g, None), "modelEfforts": byagy(c_map, e, h), "clis": offer(s, e, h), "missing": missing(now, h)}


def judging(cat, c, e, h, r):
    """The settings of the review's judge beside the reviewer's seat r."""
    c_map = _as_catalog(cat)
    j = judgenow(c_map, c, r)
    o = alt(dot(alt(c, {}), "judge"), {})
    put = j is not None and dot(o, "model") is not None and (dot(o, "cli") is None or same(o["cli"], j["agent"])) \
        and same(ocmark({"model": o["model"], "agent": j["agent"]})["model"], j["model"])
    other = {k: v for k, v in c_map.items() if k != r["agent"]}
    return {**(j or {"model": None, "effort": None, "agent": None}),
            "modelFrom": "control" if put else "seed", "effortFrom": "control" if put and dot(o, "effort") is not None else "seed",
            "choices": flat(c_map, "judge"), "models": bycli(c_map), "efforts": [] if j is None else dot(e, j["agent"]),
            "default": first(flat(other, "judge")), "modelEfforts": byagy(c_map, e, h),
            "clis": offer("judge", e, h),
            "missing": missing(j, h)}


def settings(cat, c, e, h, faults=None, read=None):
    """modelsettings()'s answer as JSON text, from catalog cat, control record c, EFFORTS e and host report h."""
    c, e, h = load(c), load(e), load(h)
    if not cat.strip():
        return ""
    c_map = _as_catalog(load(cat))
    b, r = seatnow(c_map, "builder", c), seatnow(c_map, "reviewer", c)
    result = {"builder": one(c_map, c, e, h, "builder", b), "reviewer": one(c_map, c, e, h, "reviewer", r),
              "judge": None if r is None else judging(c_map, c, e, h, r)}
    for seat in result.values():
        if seat is None:
            continue
        for cli, entry in seat["clis"].items():
            if faults and cli in faults:
                entry["fault"] = faults[cli]
                if read and cli in read:
                    entry["read"] = f"read {read[cli]}"
        agent = seat["agent"]
        model = seat["model"]
        if agent == "antigravity" and model == agybase(model, e):
            efforts = seat["modelEfforts"].get(model)
            if efforts and (not seat["effort"] or seat["effort"] in efforts):
                continue
        if agent in c_map and model not in c_map[agent]:
            seat["notReported"] = f"not reported by {agent}"
    return dump(result)
