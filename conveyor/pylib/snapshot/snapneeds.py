# SPDX-License-Identifier: Apache-2.0
"""What needs the owner (needsYou). See lib/snapshot.sh for each item."""
import re

from . import cards
from .cards import needs, waitson
from .health import tobeshut
from .jqv import (
    JqError,
    alt,
    capture,
    each,
    fromdate,
    g,
    isnum,
    jcmp,
    ltrimstr,
    sort_by,
    sub,
    test,
    tonumber,
    tostring,
    truth,
)
from .snapdefs import seatsof
from .snapopen import onbelt, queued, shutcard
from .track import reviews


def isyes(prefixes, c):
    r = alt(c.get("reason"), "")
    return r.startswith(prefixes)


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
    return {**r, **s.byof(c), **s.times(c), **s.issmeta(c)}


def blocked(s, c):
    x = alt(c.get("x"), {})
    r = {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "reason": c.get("reason"), "tail": c.get("tail"), "since": x.get("endAt"),
         **common(s, c), "seats": seatsof(c), "stalls": x.get("stalls"), "waitsOn": x.get("waitsOn")}
    if c.get("card") in s.i["onm"]:
        r["onMain"] = True
    if c.get("card") in s.i.get("landable", []):
        r["canLand"] = True
    return {**r, **s.umbrella(c), **s.byof(c), **s.times(c), **s.partof(c, c.get("name")), **s.issmeta(c)}


def pushwhy(h, chk, fx, ctl):
    pe = h.get("pushError") or {}
    if not chk:
        return "the push of main keeps failing"
    t = f"push blocked: {tostring(pe.get('check'))} failed"
    st = g(fx, "state")
    # A landed fix is on main: the push no longer waits for one (only for Push now or a loop to push it).
    if st != "landed":
        t += ". A retry will fail too, so the push waits until a fix lands on main"
    if fx is None:
        return t
    t += ". Its fix card is not picked yet" if fx.get("card") is None else ". Its fix card landed" if st == "landed" \
        else f". Its fix card is {tostring(st)}"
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


def pushitem(h, ctl, prefixes):
    pe = h.get("pushError")
    chk = g(pe, "kind") == "check"
    fx = g(pe, "fix") if isinstance(g(pe, "fix"), dict) else None
    if not pe or (h.get("pushing") and not g(h, "pushing", "stale")) or not (jcmp(h.get("pushFails"), 2) >= 0 or chk):
        return []
    blocked = g(fx, "state") == "blocked"
    if blocked and isyes(prefixes, fx):
        return []
    if fx and not blocked and (not fx.get("needsYou") or (fx.get("card") and fx["state"] not in ("closed", "gone", "landed"))):
        return []
    carried, waits = {y.get("card") for y in each(pe.get("cards"), True)}, list(each(h.get("unpushed")))
    u = [{"card": y.get("card"), "issue": y.get("issue")} for y in waits if y.get("card") in carried]
    files = pe.get("failedChecks") or ([pe["check"]] if pe.get("check") else [])
    title = "Push failed"
    if files:
        unit = "check" if not pe.get("failedChecks") or files[0].startswith("batch ") else "test file"
        title = f"{len(files)} {unit}{'s' if len(files) != 1 else ''} failed"
    if blocked:
        title += ", and the fix is blocked"
    tail = ([f"Log: {pe['log']}"] if pe.get("log") else []) + ([pe["reason"]] if pe.get("reason") else [])
    if pe.get("excerpt"):
        tail.append("\n" + pe["excerpt"])
    return [{"card": g(fx, "card") if blocked else "push", "issue": 0, "name": "Push", "title": title,
             "reason": (g(fx, "reason") or "Retry the fix or start it over.").splitlines()[0] if blocked else pushwhy(h, chk, fx, ctl),
             "tail": ". ".join(tail) or None, "since": h.get("pushFailingSince"), "push": True,
             "check": pe.get("check"), "fix": fx, "failedChecks": files, "excerpt": pe.get("excerpt"), "unpushed": u,
             # What Push anyway names (parts/push-anyway.js): every landing that waits, whether the tests ended, and the
             # commit its press pushes, the newest landing.
             "landed": len(waits), "landedAt": g(waits[-1], "sha") if waits else None, "timedOut": pe.get("kind") == "timeout"}]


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


def _strs(v):
    return [x for x in v if isinstance(x, str)] if isinstance(v, list) else []


def cardmoves(s):
    """Card ids (Depends on: <card>) that finish on their own: cards currently building, cards landed and filing
    follow-ups, earlier ids of their no-issue entry (tid), earlier retried cards of an issue with a newer active card,
    and unheld queued no-issue cards."""
    fn = s.i.get("fn") or {}
    act = {c["card"] for c in s.c if isinstance(c.get("card"), str)
           and (c.get("result") == "" or (c.get("step") == "landed" and fn.get(c.get("issue")) in MOVES))}
    newest_active = {}
    for c in s.c:
        cid, n = c.get("card"), c.get("issue")
        if isinstance(cid, str) and cid in act and isnum(n) and n > 0:
            newest_active[n] = max(newest_active.get(n, ""), cid[1:16])
    act.update(c["card"] for c in getattr(s, "all0", ())
               if isinstance(c.get("card"), str) and isnum(c.get("issue")) and newest_active.get(c["issue"], "") > c["card"][1:16])
    tt = s.i.get("tt") if isinstance(s.i.get("tt"), dict) else {}
    for t in (tt.get("tid") or {}).values():
        if isinstance(t, dict) and isinstance(t.get("card"), str) and t["card"] in act:
            act.update(_strs(t.get("all")))
    for x in tt.get("queued") or []:
        if isinstance(x, dict) and not truth(x.get("held")) and x.get("card") is None:
            act.update(_strs([x.get("id")]) + _strs(x.get("was")))
    return act


def moving(q, active=()):
    """The issues of q's waiting (waitson()) that will be picked with no step of the owner: each issue it waits on is
    in MOVES, or is a waiting issue ("waiting for ...": not held, blocked or waiting for a yes) that moves itself,
    through any chain of them; and each card id it waits on (Depends on: <card>) is in active (cardmoves()). One that
    waits on a number waitsOn does not give, an inactive card id, or a chain that loops, does not move."""
    act = set(active)
    ws = []
    for w in alt(q.get("waiting"), []):
        wf = each(w.get("waitsFor"))
        if not wf:
            continue
        nums = [n for n in wf if isnum(n)]
        cards_ = [d for d in wf if isinstance(d, str)]
        if len(nums) + len(cards_) != len(wf) or len(alt(w.get("waitsOn"), [])) != len(nums):
            continue
        if any(d not in act for d in cards_):
            continue
        ws.append(w)
    out, grew = set(), True
    while grew:
        grew = False
        for w in ws:
            if w.get("issue") not in out and all(
                    o["state"] in MOVES or (o["state"].startswith("waiting for ") and o["state"] != "waiting for a yes" and o["issue"] in out)
                    for o in w["waitsOn"]):
                out.add(w.get("issue"))
                grew = True
    return out


def partsgo(s):
    """The open issues whose open parts (GitHub sub-issues in this repository) include one the pick would take now (in
    the queue's order: released, or never held), one on the belt, or one released that waits only on issues or cards
    that move (MOVES, cardmoves()), or that wait so themselves (moving()): the loop closes such a parent once each of
    its parts lands, so a shut card of its own does not stop it. A part that waits on any other (it may wait on a held
    sibling) or is held (a released entry kept with it included) does not count."""
    i = s.i
    q = alt(waitson(i["q"], s.c, i["ua"], s.ctl, i["iss"], i["builtl"], i["shuts"], i["yes"], i["lintyes"], i["fn"]), {})
    go = {tostring(n) for n in [*onbelt(s), *queued(s), *moving(q, cardmoves(s))]}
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
                        "since": g(k, "x", "endAt"), "direct": mine,
                        "reason": f"#{tostring(w.get('issue'))} waits for #{ki}" + ("" if mine else ", an open follow-up of a dependency on its Depends on: line")
                                  + f", but {who} shut its card {tostring(k.get('card'))}, so no card builds #{ki}. Run {run} to build it, or "
                                  + (f"remove #{ki} from the Depends on: line of #{tostring(w.get('issue'))}" if mine else f"close #{ki}") + "."})
    return sort_by(out, lambda r: [r["issue"], r["dependency"]])


def needsyou(s, queued_cards):
    """needsYou: the asks, the cards waiting for a yes, the blocked ones (the failing push among them) and the rest."""
    i, h = s.i, s.h
    prefixes = (i["yes"], i["lintyes"])
    pushes = pushitem(h, s.ctl, prefixes)
    pushcard = pushes[0]["card"] if pushes else None
    return {"asks": [{"card": c.get("card"), "issue": c.get("issue"), "name": alt(c.get("name"), None), "title": c.get("title"),
                      "question": c["x"]["decision"].get("question"), "options": c["x"]["decision"].get("options"), "since": c.get("stepAt")}
                     for c in s.c if c.get("result") == "" and c.get("step") == "decision" and isinstance(g(c, "x", "decision"), dict)],
            "waiting": [waiting(s, c) for c in s.c if c.get("step") == "blocked" and isyes(prefixes, c)],
            # Not a card blocked to be shut at once for a privacy hit, nor one a shut ended whose closed line is not
            # written yet (tobeshut()): nothing waits for the owner there.
            "blocked": [blocked(s, c) for c in s.c if c.get("step") == "blocked" and not isyes(prefixes, c)
                        and not tobeshut(c, (i.get("privshut", ""), *i["shuts"][1:])) and c.get("card") != pushcard] + pushes,
            "before": h.get("before"), "engine": i["eng"], "testRules": i["tr"], "prices": i["np"], "stopped": stopped(h),
            "heldCards": [{"card": c["card"], "title": c["title"], "kind": c["cardKind"], "label": c["kind"], "created": c["created"],
                           "reason": "This card has no GitHub issue. It is held for your approval. Release it to build it or shut it to drop it."}
                          for c in alt(queued_cards, []) if c["held"]],
            "pipeline": pipeline(s), "farDeps": fardeps(s), "shutDeps": shutdeps(s), "nightly": nightly(s),
            "remoteCi": alt(h.get("remoteCiNeeds"), []),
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
