# SPDX-License-Identifier: Apache-2.0
"""The card parts of the snapshot, each as the jq of lib/snapshot.sh made it:

  queue(upall, rw, area, fu)    queue's order, holding, skipped and waiting, of the whole pick list (upnext ... all)
  waitson(q, ...)               q with waitsOn on each waiting issue: the state of each issue it waits on (depstate)
  tcqueue(e, ...), queuecards   queue's cards: each card with no GitHub issue waiting to be picked (TCQUEUE), then
                                its release and its part
  nextup(upall, rw)             next: the first 10 issues pick would take, the release's held ones in the room left
  built(issues, label, since)   built: the open issues with the built label
  places(rows, every, tid)      where each split part is in its split; partof() gives a row its part: {n, of[, grown]}
  inflight(rows)                inFlight: each open card with the accounts it started on
  seatsof(row)                  a card row's seats: the seats its pick set, each with who set it (by)
  accounts(host)                accounts: the names of the host file's accounts (acctnames(), lib/paths.sh)

rw is the release limit ({issues, cards, version}, or None while it is off); area the pack's labels.areaPrefix; fu the
follow-up label (FOLLOWUP); rows the snapshot's rows ($c), every the rows and the retried ones ($all[0]), tid the
cards' record by entry id ({<id>: {card, all}}: assemble.tacards()'s tid); e the record of the cards with no GitHub issue
($tt[0].queued), iss and issues the open issues (None while not listed), cf and cp queuedfar()'s and queuedparents()'s
answers, shuts [SHUT, OWNSHUT, ENGSHUT], rules the control record's rules, prio the pack's priority labels."""
import re

from ..control.jq import Fails
from ..control.routes import readjson
from ..rowsview import JqError, alt, each, g, isnum, jadd, jtype, text, truth, unique
from ..views import enc
from .jqv import capture

RELEASE = re.compile(r"(^|\n)[ \t]*Release fix:[ \t]*\S")
PART = re.compile(r"^Split part of #([1-9][0-9]*)$")
# DEPS (lib/prompts.sh): a `Depends on:` line, the #N it names (owner/repo#N, repo #N), a near form of the line, a line
# of one card id, and the card ids a line names; FROMLINE: fromline (OPENEDBY, lib/paths.sh).
DEPREPO = r"(?<![A-Za-z0-9_./#-])(?=[0-9_.-]*[A-Za-z])([A-Za-z0-9_.-]+)[ \t]+"
DEPREF = re.compile(rf"(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)|{DEPREPO})?#([0-9]+)(?![A-Za-z0-9_])")
DEPLINE = re.compile(r"^\s*Depends on:")
NEARDEP = re.compile(r"^\s*(?:[-*+]\s+)?(?:\*\*|__)?\s*depends\s+on\b", re.IGNORECASE)
DEPID = r"c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+"
CARDDEP = re.compile(rf"^Depends on:\s*{DEPID}\s*$")
CARDID = re.compile(rf"{DEPID}(?![A-Za-z0-9_])")
CARDNUM = re.compile(r"-([1-9][0-9]*)$")
FROMLINE = re.compile(r"^From: ([A-Za-z0-9][A-Za-z0-9-]*(?:\[bot\])?), who opened the issue this follows up\.$", re.MULTILINE)
HEAL = "Conveyor's self-heals list holds the findings"
# splitnote (SPLITUNREC, lib/splithelpers.sh), on a line of a body: p the parent, c the card its split note names (None for a
# grown slice's note).
SLICE = r"^\s*Follow-up of #(?<p>[0-9]+): slice (?:[0-9]+ of [0-9]+\. Conveyor card (?<c>[^ ]+) split #)?"


def tostring(v):
    return v if isinstance(v, str) else enc(v)


def followup(x):
    """Whether entry x is a review follow-up: (.label | strings) // "" | startswith("Review follow-up of ")."""
    lb = g(x, "label")
    return isinstance(lb, str) and lb.startswith("Review follow-up of ")


def tadone(r, shuts):
    """TADONE (lib/paths.sh): a landed line, or one closed not by a shut."""
    return r.get("step") == "landed" or (r.get("step") == "closed" and alt(r.get("reason"), "") not in shuts)


def labels(x):
    return [y.get("name") if isinstance(y, dict) else y for y in each(alt(x.get("labels"), []))]


def unrecorded(lines):
    """unrecorded (SPLITUNREC, lib/splithelpers.sh) of the card lines (the live and the retried records): each card whose plan
    of a split (a start line with plan) no split line records, neither its own nor that of a card that finished it
    (split.resumed)."""
    rec = {y for x in lines if x.get("step") == "split"
           for y in (x.get("card"), x["split"].get("resumed") if isinstance(x.get("split"), dict) else None) if isinstance(y, str)}
    return {x["card"] for x in lines if x.get("step") == "start" and x.get("plan") is not None
            and isinstance(x.get("card"), str) and x["card"] not in rec}


def cardkind(x, fu):
    """CARDKIND (lib/cardlanes.sh): the lane kind of an issue, a queued card or a picked line x."""
    k = tostring(x.get("label") if truth(x.get("label")) else "")
    b = tostring(x.get("body") if truth(x.get("body")) else "")
    if k.startswith("Self-heals batch") or b.startswith(HEAL):
        return "heal"
    if isinstance(x.get("branch"), str) or k.startswith("Branch: "):
        return "hand"
    if RELEASE.search(b):
        return "release"
    if isinstance(x.get("mainRed"), str):
        return "red"
    if isinstance(x.get("file"), str) or isinstance(x.get("testFile"), str) \
            or tostring(x.get("title") if truth(x.get("title")) else "").startswith(("Flaky test: ", "Flaky tests: ")):
        return "test"
    if x.get("number") is None and fu in labels(x) and not k.startswith("Split part of"):
        return "followup"
    return "issue"


def title(x):
    t = x.get("title") if truth(x.get("title")) else ""
    if not isinstance(t, str):
        raise JqError(f"issue {x.get('number')}: cannot slice {jtype(t)} title")
    return t[:200]


def pickable(x):
    """Whether pick would take x now: none holds it, no rule skips it, it waits on nothing (or is forced past it) and
    waits for no yes before its build."""
    return not truth(x.get("hold")) and x.get("rule") is None and (x.get("waits") == [] or truth(x.get("forced"))) \
        and not truth(x.get("before"))


def relwait(o, rw):
    """relwait: the release an issue waits for, while the release limit keeps it off the belt."""
    if rw is not None and o["issue"] not in each(rw.get("issues")):
        o["release"] = rw.get("version")
    return o


def entry(x, area, fu):
    """An issue of the pick list as each list of queue starts from it."""
    names = [n for n in (g(y, "name") for y in each(x.get("labels"))) if isinstance(n, str) and n.startswith(area)]
    return {"issue": x.get("number"), "title": title(x), "priority": x.get("p"), "followup": not truth(x.get("later")),
            "retried": x.get("again"), "created": x.get("createdAt"), "areas": sorted(names), "cardKind": cardkind(x, fu),
            "hold": x.get("hold"), "rule": x.get("rule"), "waits": x.get("waits"), "before": x.get("before"), "forced": x.get("forced")}


def drop(o, *ks):
    return {k: v for k, v in o.items() if k not in ks}


def queue(upall, rw, area, fu):
    """queue's order, holding, skipped and waiting, of the pick list upall; None for none."""
    if upall is None:
        return None
    es = [entry(x, area, fu) for x in upall]
    order = [relwait(drop({**e, "waitsFor": e["waits"]} if truth(e["forced"]) else drop(e, "forced"), "hold", "rule", "waits", "before"), rw)
             for e in es if pickable(e)]
    holding = [drop({**e, "waitsFor": e["waits"]} if truth(e["forced"]) else drop({**e, "waitsFor": e["waits"]}, "forced"),
                    "hold", "rule", "waits", "areas", "before") for e in es if truth(e["hold"])]
    skipped = [{"issue": e["issue"], "title": e["title"], "rule": e["rule"]} for e in es if e["rule"] is not None]
    waiting = [drop({**drop(e, "hold", "rule", "areas", "before"), "waitsFor": e["waits"]}, "waits") for e in es
               if e["waits"] != [] and not truth(e["hold"]) and e["rule"] is None and not truth(e["before"])]
    return {"order": order, "holding": holding, "skipped": skipped, "waiting": waiting}


def depstate(n, k, e, d):
    """depstate($n): why the open issue n that others wait on does not move. k: its newest card row, e: its entry of
    the pick list, d: the facts waitson() reads once."""
    if k is not None and k.get("result") == "":
        return "building"
    if n in d["now"]:
        return d["now"][n]
    if k is not None and k.get("step") == "closed" and k.get("reason") in d["shuts"][1:]:
        return "shut"
    if n in d["held"]:
        return "held"
    if k is not None and k.get("step") == "blocked":
        return "waiting for a yes" if text(alt(k.get("reason"), "")).startswith((d["yes"], d["lintyes"])) else "blocked"
    if any(x.get("number") == n and any(g(y, "name") == d["builtl"] for y in each(x.get("labels"))) for x in d["open"]):
        return "held"
    if g(e, "rule") is not None:
        return "skipped by a rule"
    if truth(g(e, "before")):
        return "waiting for a yes"
    w = alt(g(e, "waits"), [])
    if w != [] and not truth(g(e, "forced")):
        return "waiting for " + ", ".join(f"#{enc(y)}" if isnum(y) else tostring(y) for y in each(w))
    return "queued" if n in d["order"] else "open, no card"


def waitson(q, rows, upall, ctl, issues, builtl, shuts, yes, lintyes, now=None):
    """q (queue()) with waitsOn on each waiting issue: {issue, state: depstate} of each issue number it waits on. now:
    filingstates() of the card lines, the issues that hold their dependents open or closed while they file their
    follow-ups, each with its state."""
    if q is None or q.get("waiting") is None:
        return q
    d = {"shuts": shuts, "now": dict(now or {}), "held": each(alt(g(alt(ctl, {}), "held"), [])), "yes": yes, "lintyes": lintyes, "builtl": builtl,
         "open": each(alt(issues, [])), "order": [g(x, "issue") for x in each(alt(q.get("order"), []))]}

    def state(n):
        k = ([r for r in rows if r.get("issue") == n] or [None])[-1]
        return depstate(n, k, next((x for x in alt(upall, []) if x.get("number") == n), None), d)
    return {**q, "waiting": [{**w, "waitsOn": [{"issue": n, "state": state(n)} for n in each(w["waitsFor"]) if isnum(n)]}
                             for w in q["waiting"]]}


def deplines(body, line=DEPLINE):
    return [y for y in re.split(r"\r?\n", text(alt(body, ""))) if line.search(y)]


def needs(body):
    """needs and farneeds (DEPS): the issues of this repository the `Depends on:` lines of body name, and those of
    other repositories, as "owner/repo#N" or "repo #N"."""
    rs = [m.groups() for y in deplines(body) for m in DEPREF.finditer(y)]
    return unique([int(n) for a, b, n in rs if a is None and b is None]), \
        unique([f"{a}#{int(n)}" if a is not None else f"{b} #{int(n)}" for a, b, n in rs if a is not None or b is not None])


def carddeps(body):
    """carddeps (DEPS): each card id the `Depends on:` lines of body name."""
    return unique([y for line in deplines(body) for y in CARDID.findall(line)])


def baddeps(body):
    """baddeps (DEPS): each `Depends on:` line, or near form of one, that is no list of #N, its leading space cut."""
    out = []
    for y in (re.sub(r"^\s+", "", y) for y in deplines(body, NEARDEP)):
        rest = y[len("Depends on:"):] if y.startswith("Depends on:") else None
        if (re.search("#[0-9]", y) is None or re.search("[0-9#]", DEPREF.sub("", rest))) if rest is not None else re.search("#[0-9]", y):
            out.append(y)
    return out


def cardbaddeps(body):
    """cardbaddeps (DEPS): baddeps less a line of one card id."""
    return [y for y in baddeps(body) if not CARDDEP.search(y)]


def badrule(body):
    """cardbaddeps | badrule (DEPS): the rule that names the first `Depends on:` line, or near form of one, that is
    no list of #N nor one card id; None for none."""
    y = next(iter(cardbaddeps(body)), None)
    return None if y is None else f'the line "{y[:200]}", not a list of issues in the form #N'


def ups(fc, o):
    """ups($cards; $o) (DEPS): the issues o with the follow-ups filed from them, and theirs, the whole chain."""
    s, n = None, unique(o)
    while n != s:
        s, n = n, unique(n + [f for x in fc if x["issue"] in n for f in each(x["followups"])])
    return s


def landstate(rows):
    """landstate($cards) (DEPS): each issue's newest card, whether it has a landed or pushed line, and its filing:
    "now" (a landed line with filing), "failed" (a blocked line after that), the time of its filed line, or None; fu,
    the follow-ups its filed line names."""
    acc = {}
    for r in (r for r in rows if isnum(r.get("issue"))):
        c, done, step = r.get("card"), r.get("step") in ("landed", "pushed"), r.get("step")
        f = ("now" if step == "landed" and r.get("filing") is True else (r.get("time") if isinstance(r.get("time"), str) else "")
             if step == "filed" else "failed" if step == "blocked" else None)
        fu = ([x for x in r["followups"] if isnum(x)] if isinstance(r.get("followups"), list) else []) if step == "filed" else None
        o = acc.setdefault(enc(r["issue"]), {"n": r["issue"]})
        if o.get("card") == c:
            o["done"] = truth(o.get("done")) or done
            if f is not None and (f != "failed" or o.get("filing") == "now"):
                o["filing"] = f
            if fu is not None:
                o["fu"] = fu
        elif c not in o.setdefault("seen", set()):
            o["seen"].add(c)
            o.update(card=c, done=done, filing=None if f == "failed" else f, fu=fu)
    return acc.values()


def landedof(s):
    """landedof($s) (DEPS): of landstate()'s issues, those whose newest card has a landed or pushed line, and no landed
    line with filing that no filed line of that card follows yet."""
    return [o["n"] for o in s if o.get("done") and o.get("filing") not in ("now", "failed")]


def landed(rows):
    """landed($cards) (DEPS): landedof() of the card lines."""
    return landedof(landstate(rows))


def filingnow(rows, at):
    """filingnow($cards; $at) (DEPS): the issues that hold their dependents, open or not: the newest card's landed line
    with filing has no filed or blocked line after it, or its filed line names follow-ups and is not older than at, the
    open issues' readat; with no at (a list with no readAt, as an empty one), while a follow-up its filed line names has
    not landed."""
    return list(filingstates(rows, at))


# The states of filingstates(): an issue whose card files its follow-ups now, one whose filed line names follow-ups and
# is not older than the open issues' read (the list may lack a follow-up it filed), and one whose follow-ups have not
# landed (no read time).
FILING, FILEDREAD, FILEDWAIT = "filing its follow-ups", "waiting for a fresh issue list", "waiting for its follow-ups to land"


def filingstates(rows, at):
    """filingnow()'s issues, in its order, each with why it holds its dependents (depstate()): FILING, FILEDREAD or
    FILEDWAIT. Bug: an issue whose filed line came after the read began was said to be filing still; a filed line with
    no follow-ups (wontclose() asked-only) held dependents for a fresh issue list."""
    return landed_filing(rows, at)[1]


def landed_filing(rows, at):
    """Compute the landed issues and filing waits from one pass over the card history."""
    s = landstate(rows)
    d = landedof(s)
    out = {}
    for o in s:
        f = o.get("filing")
        if f == "now":
            out[o["n"]] = FILING
        elif isinstance(f, str) and f != "failed":
            fu = each(alt(o.get("fu"), []))
            if isinstance(at, str):
                if fu and f >= at:
                    out[o["n"]] = FILEDREAD
            elif any(x not in d for x in fu):
                out[o["n"]] = FILEDWAIT
    return d, out


ISSUESREADAT = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z")


def issuesread(path):
    """issuesreadat (lib/paths.sh): the readAt of the file at path (ISSUESREAD), when the last full read of the open issues
    that found none began; None when it is missing or does not read."""
    try:
        v = g(readjson(path), "readAt") if path else None
    except (Fails, JqError):
        return None
    return v if isinstance(v, str) and ISSUESREADAT.fullmatch(v) else None


def readat(issues, read=None):
    """readat (DEPS): when the read of the open issues began, the oldest readAt of the list; of an empty list, the
    readAt of the file read (ISSUESREAD: issuesread()); None for none. Bug: an empty list had none, so a card that
    depends on #7 waited for good on a follow-up of #7 closed without landing."""
    if isinstance(issues, list) and not issues:
        return issuesread(read)
    return min((x["readAt"] for x in each(alt(issues, [])) if isinstance(x, dict) and isinstance(x.get("readAt"), str)), default=None)


def depwaits(body, d):
    """What body's `Depends on:` lines wait on: its open issues here, with their follow-ups, not landed, and those
    still filing their follow-ups (filingnow()), then the issues of other repositories not read as closed."""
    here, far = needs(body)
    return [n for n in ups(d["fc"], here) if n in d["now"] or ((d["open"] is None or n in d["open"]) and n not in d["done"])] \
        + [r for r in far if g(d["far"], r, "open") is not False]


def cardwaits(body, d):
    """The card ids body's `Depends on:` lines name that have not ended, an issue's card as its issue number.
    ended($d): the card of the entry a line names (by its id, card or a card given back), else that id, landed or closed;
    an id no entry names (a trimmed entry) has ended too when a card picked with it as its entry landed, as testpick()'s
    cardlanded() reads it ($entrylanded, lib/testaction.sh). Bug: that card was shown waiting on it for good."""
    def ended(y):
        e = next((e for e in d["e"] if y in (e.get("id"), e.get("card"), *each(alt(e.get("was"), [])))), None)
        return alt(e.get("card"), y) in d["ended"] if e is not None else y in d["ended"] or y in d["entrylanded"]
    return [int(m.group(1)) if (m := CARDNUM.search(y)) else y for y in carddeps(body) if not ended(y)]


def pins(x, iss):
    """pins: the entry's ids, its parent and the parent's umbrellas among the open issues."""
    out = [y for y in (x.get("id"), x.get("card"), *each(alt(x.get("was"), []))) if isinstance(y, str)]
    p = x.get("parent")
    if isnum(p):
        out.append(p)
        for i in each(alt(iss, [])):
            if any(g(y, "number") == p for y in each(alt(i.get("parts"), []))):
                out.append(i.get("number"))
            if i.get("number") == p and isnum(i.get("umbrella")):
                out.append(i["umbrella"])
    return unique(out)


def tcrule(x, lb, d):
    """rule: the area label never built, "follow-ups", or a `Depends on:` line that is neither one card id nor a list of #N."""
    never = unique([y for y in each(lb) if y in each(alt(g(d["rules"], "never"), []))])
    fu = "follow-ups" if g(d["rules"], "followups") is False and d["fu"] in each(lb) else None
    return alt(alt(never[0] if never else None, fu), badrule(x.get("body")))


def tcentry(x, d):
    """One card of tcqueue."""
    lb = alt(x.get("labels"), [d["prio"][-1]])
    pk, cp = tostring(x.get("parent")), alt(d["cp"], {})
    has = followup(x) and pk in cp
    pu = has and not isinstance(cp[pk], str)
    # The parent's lines hold a follow-up on a card they name too, as testpick() does (lib/testaction.sh).
    pw = depwaits(cp[pk] if has and not pu else None, d) + cardwaits(cp[pk] if has and not pu else None, d)
    own = cardwaits(x.get("body"), d)
    # A slice whose split note names a card with a plan no split line records waits on its parent, as testpick() holds
    # it ($unrec, lib/testaction.sh).
    own += [int(c["p"]) for c in (capture(y, SLICE) for y in text(alt(x.get("body"), "")).split("\n"))
            if c is not None and (c["c"] or "") in d["unrec"]]
    lv = next((i for i, p in enumerate(d["prio"]) if p in each(lb)), len(d["prio"]))  # level($l; $prio), LEVEL in lib/prompts.sh
    o = {"card": x.get("id"), "title": title(x), "kind": alt(x.get("label"), "Tests page" if x.get("file") is not None else "Card"),
         "cardKind": cardkind(x, d["fu"]), "priority": "P3" if lv == len(d["prio"]) else f"P{min(lv, 3)}", "created": x.get("time"), "held": x.get("held") is True,
         "file": x["file"] if isinstance(x.get("file"), str) else None, "pins": pins(x, d["iss"]),
         "waitsFor": unique(depwaits(x.get("body"), d) + own + pw + ([x.get("parent")] if pu else [])), "rule": tcrule(x, lb, d)}
    if isinstance(o["kind"], str) and PART.fullmatch(o["kind"]) and (deps := carddeps(x.get("body"))):
        o["dependsOn"] = deps
    m = FROMLINE.search(text(alt(x.get("body"), "")))
    if m:
        o["from"] = m.group(1)
    if pu:
        o["fromParent"] = {"parent": x.get("parent"), "waitsFor": [], "unread": True}
    elif pw:
        o["fromParent"] = {"parent": x.get("parent"), "waitsFor": unique(pw)}
    return o


def tcqueue(e, rows, iss, cf, cp, shuts, fu, rules, prio, now=(), off=(), rp=(), unrec=(), allowed=None):
    """tcqueue (TCQUEUE): each card of e with no GitHub issue that waits to be picked, in record order; None for no
    record. now: filingnow() of the card lines, or filingstates() (its keys) (the rows do not keep a landed line's filing). off: the landed commits
    main does not hold (offmain(), parts.onmain()): a card landed so has not ended, as testpick() reads it. rp: the
    slices a grown change's filing closed, with those filed in their place (growwaits.replaced()), which testpick()'s
    follow-up chains hold beside the filed follow-ups ($fw). Bug: a card that depends on such a slice showed no wait.
    unrec: unrecorded() of the card lines; a slice card whose split note names one of them waits on its parent."""
    if e is None:
        return None
    far, off = {}, set(off)
    for f in [alt(x.get("far"), {}) for x in each(alt(iss, []))] + [alt(cf, {})]:
        far = jadd(far, f)
    ended = {r.get("card") for r in rows if tadone(r, shuts) and not (r.get("step") == "landed" and isinstance(r.get("sha"), str) and r["sha"] in off)}
    d = {"e": each(e), "iss": iss, "cp": cp, "fu": fu, "rules": rules, "prio": prio, "far": far, "done": landed(rows), "now": list(now),
         "open": None if iss is None else [x.get("number") for x in each(iss)],
         "fc": [{"issue": r.get("issue"), "followups": g(r, "x", "followups")} for r in rows if truth(g(r, "x", "followups"))] + list(rp),
         "ended": ended, "entrylanded": {g(r, "x", "entry") for r in rows if isinstance(g(r, "x", "entry"), str) and r.get("card") in ended},
         "unrec": set(unrec)}
    have = {r.get("card") for r in rows}
    picked = {g(r, "x", "entry") for r in rows if isinstance(g(r, "x", "entry"), str)}
    xs = [x for x in d["e"] if x.get("id") not in picked and (x.get("card") is None or x.get("card") not in have)]
    out = [tcentry(x, d) for x in xs]
    if allowed is not None:
        for x, item in zip(xs, out):
            if x.get("parent") not in allowed:
                item["rule"] = "--only"
    return splitwaits(xs, out, rows)


def splitwaits(xs, out, rows):
    """out (tcentry() of each entry of xs) with each review follow-up of #N also waiting on the split parts of #N that
    testpick() holds it for (splitwait, lib/partwait.sh): each card of a row named "Split part of #N" that has not
    landed, been pushed, closed or blocked, and each entry of xs so labelled that is not held and waits on nothing."""
    fly = {}
    for r in rows:
        m = PART.match(r["name"]) if isinstance(r.get("name"), str) else None
        if m and isinstance(r.get("card"), str) and r.get("step") not in ("landed", "pushed", "closed", "blocked"):
            fly.setdefault(m.group(1), []).append(r["card"])
    ready = [(x.get("label"), x.get("id")) for x, o in zip(xs, out)
             if not truth(x.get("held")) and o["waitsFor"] == [] and o["rule"] is None and isinstance(x.get("id"), str)]
    for x, o in zip(xs, out):
        p = x.get("parent")
        if followup(x) and isnum(p):
            n = tostring(p)
            w = fly.get(n, []) + [c for lb, c in ready if lb == f"Split part of #{n}"]
            if w:
                o["waitsFor"] = unique(o["waitsFor"] + w)
    return out


def queuecards(tc, rw, place, fuch=None):
    """queue's cards: tcqueue's, each with the release it waits for while the release limit keeps it off the belt (no
    pin of it is one of the release's cards) and its part of a split; and a held follow-up whose file changed on main
    since it was made, its fileChanged (fuch: parts.fufiles(), by card id)."""
    def rel(o):
        return o if rw is None or any(isinstance(p, str) and p in each(rw.get("cards")) for p in o["pins"]) else {**o, "release": rw.get("version")}

    def ch(o):
        return {"fileChanged": fuch[o["card"]]} if fuch and o.get("card") in fuch else {}
    return None if tc is None else [{**rel(o), **partof(o, o["kind"], place), **ch(o)} for o in tc]


def nextup(upall, rw):
    """next: 10 issues of upall that pick would take, in its order; None while the pick list is not read. The ten are
    the first 10 the release limit lets through, then the first ones it holds (release) in the room left, all kept in
    upall's order: held ones ahead of them in the order never push a ready one (a release fix) out of the ten."""
    if upall is None:
        return None
    out = []
    for x in [x for x in upall if pickable(x)]:
        o = {"issue": x.get("number"), "title": title(x), "priority": x.get("p"), "followup": not truth(x.get("later")),
             "retried": x.get("again")}
        if truth(x.get("forced")):
            o.update(forced=True, waitsFor=x.get("waits"))
        out.append(relwait(o, rw))
    ready = [i for i, o in enumerate(out) if "release" not in o][:10]
    keep = set(ready + [i for i, o in enumerate(out) if "release" in o][:10 - len(ready)])
    return [o for i, o in enumerate(out) if i in keep]


def built(issues, label, since):
    """built: each open issue labelled label, {issue, title, since: when it got the label (since, by issue)}, by number."""
    out = sorted(({"issue": x.get("number"), "title": title(x)} for x in issues
                  if any(g(y, "name") == label for y in each(x.get("labels")))), key=lambda o: o["issue"])
    return [{**o, "since": alt(since.get(tostring(o["issue"])), None)} for o in out]


def cardsof(tid, d, none):
    """$tid[0][$d].all // none: the card ids of the entry d (itself, the card it has now and those `retry` gave back)."""
    return each(alt(g(g(tid, d), "all"), none))


def splitgrown(ids, grown, tid):
    """SPLITGROWN (lib/splithelpers.sh): the entry ids with the cards each one's grown change was cut into, theirs in turn."""
    while True:
        k = [c for d in ids for c in [d, *cardsof(tid, d, [])]]
        n = list(ids)
        for c in (c for x in grown if x["card"] in k for c in each(x["cards"])):
            if c not in n:
                n.append(c)
        if len(n) == len(ids):
            return ids
        ids = n


def places(rows, every, tid):
    """$places: "<split issue> <card>" to {n, of}, the place of the card's entry in that issue's slice cards. A part cut
    from a grown change (not in the split line's cards) also has grown: true: no split line names it, so
    partamendon() (lib/partwait.sh) refuses its Change Done-when."""
    grown = [{"card": r.get("card"), "cards": y["grown"]["cards"]} for r in every for y in each(g(r, "x", "log"), optional=True)
             if isinstance(g(y, "grown", "cards"), list)]
    last = {}
    for r in rows:
        sc = g(r, "x", "split", "cards")
        if isinstance(sc, list) and sc != []:
            last[r.get("issue")] = sc
    out = {}
    for issue, sc in last.items():
        ids = splitgrown(sc, grown, tid)
        for i, d in enumerate(ids):
            for c in cardsof(tid, d, [d]):
                out[f"{tostring(issue)} {tostring(c)}"] = {"n": i + 1, "of": len(ids), **({} if d in sc else {"grown": True})}
    return out


def partof(row, label, place):
    """partof($label): {part: {n, of[, grown]}} for a row labelled "Split part of #<n>" whose card has a place in the
    split of #<n> (places(): a card of its split line, or one cut from a grown change of those, with grown: true), else {}."""
    m = PART.match(label) if isinstance(label, str) else None
    p = place.get(f"{m.group(1)} {row['card']}") if m and isinstance(row.get("card"), str) else None
    return {} if p is None else {"part": p}


def inflight(rows):
    """inFlight: each open card on the belt with the accounts its worktree line names."""
    return [{"card": r.get("card"), "issue": r.get("issue"), "step": g(r, "x", "at"), **g(r, "x", "accounts")}
            for r in rows if r.get("result") == "" and g(r, "x", "accounts") is not None]


def me(v, by):
    return {"model": v.get("model"), "effort": v.get("effort"), "by": by}


def seat(a, k, on):
    """The reviewer's or the judge's seat of seatsof."""
    return me(a[k], "judge") if on and isinstance(g(a, k, "model"), str) else None


def builder(p, a, c, on):
    """The builder's seat of seatsof, of the pick's choice c."""
    b = a.get("builder")
    if p.get("by") == "owner":
        return {**c, "by": "card"}
    if on and (p.get("judged") is True or (p.get("judged") is None and {**c, "by": 0} == (me(b, 0) if isinstance(b, dict) else None))):
        return {**c, "by": "judge"}
    return None


def seatsof(row):
    """seatsof: the seats of a card row, the Judge's asked of its pick with the pick's mode and the seats it runs on
    that the rule set, each {model, effort, by}; None with no such pick or no builder chosen (jq's empty $c). A row
    whose x is no object stops it, as it stops the jq (JqError)."""
    p = g(row, "x", "pick")
    a, c = (p.get("asked"), p.get("choice")) if isinstance(p, dict) else (None, None)
    if not isinstance(a, dict) or not isinstance(c, dict) or not isinstance(c.get("model"), str):
        return None
    on = p.get("mode") == "on" and not isinstance(a.get("failed"), str) and not isinstance(a.get("guard"), str)
    c = {"model": c["model"], "effort": c.get("effort")}
    run = {"builder": builder(p, a, c, on), "reviewer": seat(a, "reviewer", on), "judge": seat(a, "judge", on)}
    return {**a, "mode": p.get("mode"), "run": run}


def accounts(host):
    """acctnames(): the names of the host file's accounts; [] when it does not read."""
    try:
        return [y["name"] for y in each(alt(g(readjson(host), "accounts"), [])) if isinstance(y, dict) and isinstance(y.get("name"), str)]
    except (Fails, JqError):
        return []
