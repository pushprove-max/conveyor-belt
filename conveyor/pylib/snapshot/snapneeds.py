# SPDX-License-Identifier: Apache-2.0
"""What needs the owner, as the snapshot gives it (needsYou), and the groups of the rule Pick settings that had trial
cards ($pg). The comments in lib/snapshot.sh say what each item means."""
import re

from . import cards
from .cards import needs, waitson
from .health import privshut
from .jqv import (
    JqError,
    alt,
    capture,
    each,
    fromdate,
    g,
    group_by,
    isnum,
    jcmp,
    ltrimstr,
    r4,
    sort_by,
    sub,
    test,
    tonumber,
    tostring,
    truth,
)
from .metrics import landed
from .snapdefs import dollars, seatsof, usd
from .snapopen import onbelt, queued, shutcard
from .track import reviews


def pickcard(s, c):
    rs = alt(s.runsOf.get(c.get("card")), [c])
    ps = [g(r, "x", "pick") for r in rs if isinstance(g(r, "x", "pick"), dict)]
    if not any(p.get("by") == "auto" for p in ps):
        return None
    tp = [p for p in ps if p.get("trial") is True or p.get("promoted") is True]
    chc = tp[-1].get("choice") if tp else None
    cm = [g(chc, "model"), g(chc, "effort")]

    def other(r):
        p = g(r, "x", "pick")
        return isinstance(p, dict) and (p.get("trial") is True or p.get("promoted") is True) and [g(p, "choice", "model"), g(p, "choice", "effort")] != cm

    st = [{**x, "usd": None} if x.get("estimate") is not None else x for r in rs if not other(r) for x in each(r.get("steps"))]
    return {"group": ps[-1].get("group"), "trial": any(p.get("trial") is True for p in ps), "promoted": ps[-1].get("promoted") is True,
            "by": ps[-1].get("by"), "challenger": chc, "landed": landed(c), "ended": c.get("result") != "" and not truth(g(c, "x", "retried")),
            "end": g(c, "x", "endAt"), "usd": usd(st)}


def side(xs):
    us = [x["usd"] for x in xs]
    u = None if any(v is None for v in us) else r4(sum(us) if us else 0)
    n = sum(1 for x in xs if x["landed"])
    return {"cards": len(xs), "landed": n, "ended": sum(1 for x in xs if x["ended"]), "usd": u,
            "perLanded": r4(u / n) if n > 0 and u is not None else None}


def same(a, b):
    return [g(a, "model"), g(a, "effort")] == [g(b, "model"), g(b, "effort")]


def pickgroup(s, grp):
    gn = grp[0]["group"]
    d = g(alt(g(alt(s.ctl, {}), "picks"), {}), alt(gn, ""))
    ch = alt(g(d, "challenger"), next((x["challenger"] for x in grp if isinstance(x["challenger"], dict)), None))
    grp = [x for x in grp if not x["trial"] or g(d, "challenger") is None or same(x["challenger"], ch)]
    since = sort_by([x for x in grp if x["trial"] and x["ended"] and (d is None or jcmp(x["end"], d.get("at")) > 0)], lambda x: x["end"])
    rest = [x for x in grp if not x["trial"]]
    pc = d["promoted"] if g(d, "promoted") is not None else ch if g(d, "decision") == "promote" else None
    r = {"group": gn, "model": g(ch, "model"), "effort": g(ch, "effort"), "decision": alt(g(d, "decision"), None), "decidedAt": alt(g(d, "at"), None),
         "trial": side([x for x in grp if x["trial"]]), "default": side([x for x in rest if not x["promoted"] and x["by"] == "auto"]),
         "promoted": side([x for x in rest if x["promoted"] and pc is not None and same(x["challenger"], pc)]),
         "due": None if alt(g(d, "decision"), "") in ("promote", "drop") or len(since) < 10 else since[9]["end"]}
    pl, dl = r["promoted"]["perLanded"], r["default"]["perLanded"]
    r["over"] = pc is not None and pl is not None and dl is not None and pl > dl
    if r["over"]:
        gs = tostring(r["group"])
        r["back"] = (f"Promoted cards of {gs} on {tostring(g(pc, 'model'))} at {tostring(g(pc, 'effort'))} effort cost {dollars(pl)} for each landed card, "
                     f"more than the {dollars(dl)} of its default cards. Conveyor set Pick settings to Shadow. Before you set it to On again, ")
        if g(d, "promoted") is not None:
            r["back"] += (f"choose promote or drop for the group. promote builds on {tostring(g(ch, 'model'))} at {tostring(g(ch, 'effort'))} effort in its "
                          f"place: conveyor.sh control pick {gs} promote. drop, two times, ends the trials and builds on the defaults: conveyor.sh control "
                          f"pick {gs} drop, then conveyor.sh control pick {gs} drop.")
        else:
            r["back"] += f"choose keep or drop for the group: conveyor.sh control pick {gs} keep or drop."
    return r


def pickgroups(s):
    """$pg: the groups of the rule Pick settings that had a trial or a promoted card."""
    xs = [p for p in (pickcard(s, c) for c in s.all0 if not truth(s.laterk.get(tostring(c.get("card"))))) if p is not None]
    return [pickgroup(s, grp) for grp in group_by(xs, lambda x: x["group"]) if any(x["trial"] or x["promoted"] for x in grp)]


def isyes(s, c):
    r = alt(c.get("reason"), "")
    return r.startswith((s.i["yes"], s.i["lintyes"]))


def common(s, c):
    x = alt(c.get("x"), {})
    rv = reviews(c)
    return {"parent": s.parent(c), "reviews": rv, "track": s.track(c, s.perr, rv), "metrics": c.get("metrics"), "doneWhen": x.get("doneWhen"),
            "split": x.get("split")}


def sentence(s, c):
    i, r = s.i, alt(c.get("reason"), "")
    if r.startswith(i["lintyes"]):
        return ltrimstr(r, i["lintyes"])
    v = g(c, "x", "visible")
    if not isinstance(v, str):
        raise JqError("startswith() requires string inputs")
    if v.startswith("yes: "):
        m = capture(r, "(?<p>; it also changes lint policy: [^;]*)$")
        out = v[5:] + alt(None if m is None else m.get("p"), "")
        if truth(out):
            return out
    return ltrimstr(c.get("reason"), i["yes"])


def waiting(s, c):
    i, x = s.i, alt(c.get("x"), {})
    p = alt(g(i["allp"], c.get("card")) if isinstance(c.get("card"), str) else None, x.get("paths"))
    r = {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "sentence": sentence(s, c), "since": x.get("endAt"), **common(s, c),
         "seats": seatsof(c), "stalls": x.get("stalls")}
    r = {k: r[k] for k in ("card", "issue", "title", "sentence", "since", "parent", "reviews", "track", "metrics", "doneWhen", "split", "seats", "stalls")}
    r["files"] = {"count": alt(g(x.get("diff"), "files"), None if p is None else len(p)), "paths": p}
    r.update(alt(i["shots"].get(c.get("card")) if isinstance(c.get("card"), str) else None, {"patch": None, "shots": None}))
    m = capture(alt(c.get("reason"), ""), r"\(it goes beyond the yes of #(?<from>[0-9]+): (?<what>.*)\)")
    if m is not None:
        r["beyond"] = {"from": tonumber(m["from"]), "what": m["what"]}
    return {**r, **s.byof(c), **s.times(c)}


def blocked(s, c):
    x = alt(c.get("x"), {})
    r = {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "reason": c.get("reason"), "tail": c.get("tail"), "since": x.get("endAt"),
         **common(s, c), "seats": seatsof(c), "stalls": x.get("stalls"), "waitsOn": x.get("waitsOn")}
    if c.get("card") in s.i["onm"]:
        r["onMain"] = True
    return {**r, **s.umbrella(c), **s.byof(c), **s.times(c), **s.partof(c, c.get("name"))}


def pushwhy(h, chk, fx, ctl):
    pe = h.get("pushError") or {}
    if not chk:
        return "the push of main keeps failing"
    who = pe.get("card") if pe.get("issue") == 0 else f"#{tostring(pe.get('issue'))}"
    t = f"push blocked: {tostring(pe.get('check'))} failed after {tostring(who)}"
    st = g(fx, "state")
    # A landed fix is on main: the push no longer waits for one (only for Push now or a loop to push it).
    if st != "landed":
        t += ". A retry will fail too, so the push waits until a fix lands on main"
    if fx is None:
        return t
    t += ". Its fix card is not picked yet" if fx.get("card") is None else f". Its fix card {fx['card']} landed" if st == "landed" \
        else f". Its fix card {tostring(fx['card'])} is {tostring(st)}"
    r = g(alt(ctl, {}), "rules")
    if st == "landed" and isinstance(r, dict) and r.get("push") is False:
        t += ", and the rule Push when a card lands is off: push main with Push now"
    elif h.get("loop") is not True:
        # A landed fix card has no pick left: only the push waits for a loop.
        t += ", and no loop is running to push main: start the loop" if st == "landed" else ", and no loop is running to pick it or push main: start the loop"
    # Before the paused branch: a resume keeps --only, so the loop would still pick no fix card.
    elif fx.get("only") is True:
        t += ", and the loop runs only the issues given to --only, so it picks no fix card: stop it and start the loop without --only"
    elif st == "queued" and h.get("state") != "running":
        # Resume ends only a pause or a stop of the owner's; any other state (state(), lib/control.sh: a guard, a daily
        # limit, the disk floor) names its own cause, which a resume leaves as it is.
        t += f", and the loop is {tostring(h.get('state'))}, so it picks no card" + (": resume the loop" if h.get("state") in ("paused", "stopped") else "")
    return t


def pushitem(s):
    h = s.h
    pe = h.get("pushError")
    chk = g(pe, "kind") == "check"
    fx = g(pe, "fix") if isinstance(g(pe, "fix"), dict) else None
    if not (jcmp(h.get("pushFails"), 2) >= 0 or chk) or (chk and fx is not None and fx.get("needsYou") is not True):
        return []
    u = each(h.get("unpushed"))
    last = g(u[-1], "card") if u else None
    out = []
    for c in s.c:
        if c.get("card") != last:
            continue
        names = ", ".join(tostring(y.get("card")) if y.get("issue") == 0 else f"#{tostring(y.get('issue'))}" for y in u)
        tl = ([f"Log: {pe['log']}"] if isinstance(g(pe, "log"), str) else []) + ([pe["reason"]] if isinstance(g(pe, "reason"), str) else [])
        out.append({"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "reason": pushwhy(h, chk, fx, s.ctl) + f". Not pushed: {names}",
                    "tail": ". ".join(tl) if tl else None, "since": h.get("pushFailingSince"), "push": True,
                    "check": g(pe, "check") if chk else None, "fix": fx if chk else None,
                    "unpushed": [{"card": y.get("card"), "issue": y.get("issue")} for y in u], **common(s, c), **s.times(c)})
    return out


def stopped(h):
    es = h.get("engineStopped")
    if not isinstance(es, dict) or not isinstance(es.get("since"), str):
        return None
    try:
        t = fromdate(es["since"])
    except ValueError:
        return None
    if not fromdate(h.get("time")) - t > 60:
        return None
    p = " ".join(tostring(x) for x in each(es.get("pids")))
    return {"title": "The engine is stopped",
            "reason": f"A stop signal holds the engine (state T), so it starts no card. Run kill -CONT {p} to resume it and each stopped process under it.",
            "since": es.get("since"), "pid": es.get("pid"), "pids": es.get("pids")}


def picks(s, pg):
    out = [{"group": x["group"], "title": f"Pick settings: decide on {tostring(x['model'])} at {tostring(x['effort'])} effort for {tostring(x['group'])} cards",
            "reason": f"Trial cards on {tostring(x['model'])}: {x['trial']['cards']}, {x['trial']['landed']} landed, {dollars(x['trial']['perLanded'])} for each "
                      f"landed card. Default cards: {x['default']['cards']}, {x['default']['landed']} landed, {dollars(x['default']['perLanded'])} for each "
                      f"landed card. Conveyor does not promote by itself. Choose promote, keep or drop: conveyor.sh control pick {tostring(x['group'])} "
                      "promote, keep or drop.", "since": x["due"], "time": x["due"], "trial": x["trial"], "default": x["default"]}
           for x in pg if x["due"] is not None]
    pb = g(alt(s.ctl, {}), "pickBack")
    if isinstance(pb, dict):
        out.append({"group": None, "title": "Pick settings went back to Shadow", "reason": pb.get("reason"), "since": pb.get("at"), "time": pb.get("at")})
    return out


def pipeline(s):
    op = s.i["iss"]
    if op is None:
        return None
    mine, out = alt(g(alt(s.ctl, {}), "held"), []), []
    for x in op:
        b = alt(x.get("body"), "")
        if x.get("number") not in mine or not test(b, r"^Follow-up to #[0-9]+ \(Conveyor card "):
            continue
        m = capture(b, "(^|\n)Cost to every card: (?<c>[^\n]*)")
        if m is None:
            continue
        out.append({"issue": x.get("number"), "title": alt(x.get("title"), "")[:200], "cost": m["c"],
                    "parent": tonumber(capture(b, "^Follow-up to #(?<n>[0-9]+)")["n"]), "since": x.get("createdAt")})
    return sort_by(out, lambda r: r["issue"])


def fardeps(s):
    op = s.i["iss"]
    if op is None:
        return None
    out = []
    for x in op:
        for r in needs(x.get("body"))[1]:
            if g(g(x.get("far"), r), "error") is None:
                continue
            ls = [y for y in re.split(r"\r?\n", alt(x.get("body"), "")) if r in needs(y)[1]]
            out.append({"issue": x.get("number"), "title": alt(x.get("title"), "")[:200], "ref": r, "reason": x["far"][r]["error"],
                        "line": sub(ls[0] if ls else "", r"^\s+", "")[:300]})
    return sort_by(out, lambda r: r["issue"])


# The states of a dependency (cards.depstate()) that end by themselves: a released part that waits only on such ones
# will be picked.
MOVES = ("building", cards.FILING, cards.FILEDREAD, cards.FILEDWAIT, "queued")


def moving(q):
    """The issues of q's waiting (waitson()) that will be picked with no step of the owner: each issue it waits on is
    in MOVES, or is a waiting issue ("waiting for #N": not held or blocked) that moves itself, through any chain of them. One that waits on a number waitsOn
    does not give, or on a chain that loops, does not move. Bug: a part that waited on #84, waiting for #85 that
    builds, was said not to move."""
    ws = [w for w in alt(q.get("waiting"), []) if w["waitsOn"] and len(w["waitsOn"]) == len(each(w.get("waitsFor")))]
    out, grew = set(), True
    while grew:
        grew = False
        for w in ws:
            if w.get("issue") not in out and all(o["state"] in MOVES or (o["state"].startswith("waiting for #") and o["issue"] in out)
                                                 for o in w["waitsOn"]):
                out.add(w.get("issue"))
                grew = True
    return out


def partsgo(s):
    """The open issues whose open parts (GitHub sub-issues in this repository) include one the pick would take now (in
    the queue's order: released, or never held), one on the belt, or one released that waits only on issues that build,
    file their follow-ups or are queued (MOVES), or that wait so themselves (moving()): the loop closes such a parent
    once each of its parts lands, so a shut card of its own does not stop it. A part that waits on any other (it may
    wait on a held sibling) or is held (a released entry kept with it included) does not count."""
    i = s.i
    q = alt(waitson(i["q"], s.c, i["ua"], s.ctl, i["iss"], i["builtl"], i["shuts"], i["yes"], i["lintyes"], i["fn"]), {})
    go = {tostring(n) for n in [*onbelt(s), *queued(s), *moving(q)]}
    return {x.get("number") for x in alt(s.i["iss"], []) if any(truth(p.get("open")) and isnum(p.get("number")) and tostring(p["number"]) in go
                                                                 for p in alt(x.get("parts"), []))}


def shutdeps(s):
    ws = alt(g(s.i["q"], "waiting"), None)
    if ws is None:
        return None
    out, shuts, pg = [], s.i["shuts"], partsgo(s)
    # A dependency the control record holds stays held after a retry (the pick skips it): the reason asks for its
    # release first. Bug: it said only `retry`, and the retried card waited in queue.holding.
    held = each(g(alt(s.ctl, {}), "held"), True)
    for w in ws:
        if truth(w.get("forced")):
            continue
        ow = next((needs(x.get("body"))[0] for x in alt(s.i["iss"], []) if x.get("number") == w.get("issue")), [])
        for n in each(w.get("waitsFor")):
            k = shutcard(s, n) if isnum(n) and n not in pg else None
            if k is None:
                continue
            ki = tostring(k.get("issue"))
            mine = k.get("issue") in ow
            who = "the owner" if k.get("reason") == shuts[1] else "the engine"
            run = f"conveyor.sh control release {ki}, then conveyor.sh retry {ki}," if k.get("issue") in held else f"conveyor.sh retry {ki}"
            out.append({"issue": w.get("issue"), "title": alt(w.get("title"), "")[:200], "dependency": k.get("issue"), "card": k.get("card"),
                        "since": g(k, "x", "endAt"),
                        "reason": f"#{tostring(w.get('issue'))} waits for #{ki}" + ("" if mine else ", an open follow-up of a dependency on its Depends on: line")
                                  + f", but {who} shut its card {tostring(k.get('card'))}, so no card builds #{ki}. Run {run} to build it, or "
                                  + (f"remove #{ki} from the Depends on: line of #{tostring(w.get('issue'))}" if mine else f"close #{ki}") + "."})
    return sort_by(out, lambda r: [r["issue"], r["dependency"]])


def needsyou(s, pg):
    """needsYou: the asks, the cards waiting for a yes, the blocked ones (the failing push among them) and the rest."""
    i, h = s.i, s.h
    return {"asks": [{"card": c.get("card"), "issue": c.get("issue"), "name": alt(c.get("name"), None), "title": c.get("title"),
                      "question": c["x"]["decision"].get("question"), "options": c["x"]["decision"].get("options"), "since": c.get("stepAt")}
                     for c in s.c if c.get("result") == "" and c.get("step") == "decision" and isinstance(g(c, "x", "decision"), dict)],
            "waiting": [waiting(s, c) for c in s.c if c.get("step") == "blocked" and isyes(s, c)],
            # Not a card blocked to be shut at once for a privacy hit (privshut()): the engine shuts it, and nothing
            # waits for the owner there.
            "blocked": [blocked(s, c) for c in s.c if c.get("step") == "blocked" and not isyes(s, c)
                        and not privshut(c, i.get("privshut", ""))] + pushitem(s),
            "before": h.get("before"), "engine": i["eng"], "testRules": i["tr"], "prices": i["np"], "stopped": stopped(h), "pick": picks(s, pg),
            "pipeline": pipeline(s), "farDeps": fardeps(s), "shutDeps": shutdeps(s), "nightly": nightly(s),
            # The parents whose whole-feature review did not run (wholefailed(), parts.py).
            "whole": alt(i.get("wh"), [])}


def nightly(s):
    """The nightly run's note a loop's start wrote (nightlyask(), lib/control.sh), while the rule is not on: title,
    reason, since and time (since again: the Foreman watcher keys it on time); else None. The owner's
    `control rules nightly=...` takes it out of the record."""
    c = alt(s.ctl, {})
    n = g(c, "nightlyNote")
    if not isinstance(n, dict) or g(c, "rules", "nightly") is True:
        return None
    return {"title": "The nightly run is off", "reason": n.get("reason"), "since": n.get("at"), "time": n.get("at")}
