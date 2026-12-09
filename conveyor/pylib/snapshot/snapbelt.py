# SPDX-License-Identifier: Apache-2.0
"""The belt and the queue as the snapshot's last jq gives them (lib/snapshot.sh snapshot(), the comments there; unserved,
LANEUNSERVED in lib/cardlanes.sh)."""
from . import cards
from .jqv import (
    alt,
    capture,
    each,
    g,
    isnum,
    jadd,
    jin,
    sort_by,
    tonumber,
    truth,
    unique,
)
from .snapdefs import gap, seatsof, sofar
from .track import reviews

STEPOF = {"build": "build", "review": "review", "fix": "fix", "test": "tests", "rebase": "landing", "land": "landing"}


def waitson(s, w):
    rs = [c for c in s.all0 if c.get("card") == w]
    r = rs[-1] if rs else None
    n = g(r, "issue")
    if n is None or n is False:
        m = capture(w, "-(?<n>[0-9]+)$") if isinstance(w, str) else None
        n = None if m is None else tonumber(m["n"])
    st = "gone" if r is None else "queued" if truth(g(r, "x", "retried")) else g(r, "x", "at") if r.get("result") == "" else r.get("step")
    return {"card": w, "issue": n, "state": st}


def stepof(c, ld):
    if ld:
        return "issue" if g(c, "x", "after") in ("issue", "issuefail") else "push"
    if truth(g(c, "live", "waits", "on")):
        return "waiting"
    if truth(c.get("proof")):
        return "proof"
    return alt(STEPOF.get(alt(g(c, "live", "step"), "")), g(c, "x", "at"))


def liveof(c):
    lv, pf = c.get("live"), c.get("proof")
    if truth(lv):
        return {"turns": lv.get("turns"), "lastOutputAt": lv.get("last"), "action": alt(lv.get("action"), None), "at": alt(lv.get("at"), None)}
    if truth(pf):
        return {"turns": 0, "lastOutputAt": None, "action": alt(pf.get("action"), None), "at": alt(pf.get("at"), None)}
    return None


def begun(c, la):
    """The step the card's last line began (a start line's of), which Stop now lets it finish (halt(), lib/run.sh,
    which the Board's and /units's stays read through done.step); None when that line opens a wait halt() ends the card
    in (waitFor release, turn or cap) or the card waits for its seat's CLI (its live record names one): halt() stops
    such a card and puts its issue back in the queue."""
    if g(la, "step") != "start" or g(la, "waitFor") in ("release", "turn", "cap") or isinstance(g(c, "live", "cli"), str):
        return None
    return g(la, "of")


def followup(s, c):
    n = c.get("issue")
    if g(c, "x", "cardKind") == "followup":
        return True
    return isnum(n) and n > 0 and any(x.get("number") == n and s.i["fu"] in [y.get("name") for y in alt(x.get("labels"), [])] for x in alt(s.i["iss"], []))


def beltrow(s, c):
    i, x, sf = s.i, alt(c.get("x"), {}), sofar(c)
    ld = x.get("after") is not None
    st = stepof(c, ld)
    w = alt(g(c, "live", "waits", "on"), None)
    lm = g(c, "live", "model")
    log = each(x.get("log"), True)
    tl = [y for y in log if y.get("step") == "test"]
    gp = gap(c)
    la = log[-1] if log else None
    return {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "step": st, "waitsOn": None if w is None else waitson(s, w),
            "gaveWay": None if ld else c.get("gaveWay"), "gaveWayFixing": truth(c.get("gaveWayFixing")) and not ld,
            "review": alt(x.get("review"), jadd(c.get("reviews"), 1)) if st == "review" else None, "of": i["max"],
            "stepAt": alt(g(c, "live", "at") if isinstance(g(c, "live", "at"), str) else None, c.get("stepAt")), "landed": ld,
            "offCap": c.get("offCap") is True and not ld,
            "model": alt(alt(lm, {"build": g(i["m"], "claude"), "fix": g(i["m"], "claude"), "review": g(i["m"], "codex")}.get(st)), None),
            "effort": alt(g(c, "live", "effort"), None) if truth(lm) else None, "tokens": sf["tokens"], "usd": sf["usd"], "usdKnown": sf["usdKnown"],
            "notPriced": sf["notPriced"], "estimate": sf["estimate"], "reading": sf["reading"], "atEnd": sf["atEnd"], "live": liveof(c),
            "done": {"tokens": x.get("tokens"), "usd": c.get("usd"), **gp, "reading": any(y.get("step") != "test" for y in each(c.get("steps"))),
                     "step": begun(c, la)},
            "parent": s.parent(c), "reviews": reviews(c), "track": s.track(c, s.perr), "metrics": c.get("metrics"), "doneWhen": x.get("doneWhen"),
            "split": x.get("split"), "seats": seatsof(c), "stalls": jadd(x.get("stalls"), 1 if truth(g(c, "live", "stalled")) else 0),
            "beyond": None if ld else x.get("beyond"), "lane": None if ld else x.get("lane"), "cardKind": x.get("cardKind"), "followup": followup(s, c),
            "testSkipped": bool(tl) and tl[-1].get("result") == "skipped",
            "acts": [] if ld else alt(i["acts"].get(c.get("card")) if isinstance(c.get("card"), str) else None, []),
            **s.umbrella(c), **s.byof(c), **s.times(c), **s.partof(c, c.get("name"))}


def belt(s):
    return [beltrow(s, c) for c in [*[c for c in s.c if c.get("result") == ""],
                                    *[c for c in s.c if g(c, "x", "after") is not None and c["x"]["after"] != "wait"]]]


def lanekinds(c, cap0, mx):
    """The kinds each lane up to the cap takes ([] for an open lane: one the record does not name, or past the lanes
    limit $max), Card 1 first; [] with lending on, no record or a cap under 2, as then no lane keeps a kind back."""
    if not isinstance(c, dict) or c.get("laneLend") is True:
        return []
    cap = alt(c.get("cap"), cap0)
    ls = alt(c.get("lanes"), [])
    if not isinstance(cap, (int, float)) or cap < 2 or not isinstance(ls, list):
        return []
    return [alt(ls[n - 1] if n - 1 < len(ls) else None, []) if n <= mx else [] for n in range(1, int(cap) + 1)]


def unserved(c, cap0, mx, queued):
    """unserved($c; $cap0; $max; $queued): each kind of the cards queued that no free lane takes."""
    k = lanekinds(c, cap0, mx)
    if k == [] or any(y == [] for y in k):
        return []
    take = unique([y for z in k for y in z])
    out = {}
    for q in queued:
        if not jin(q.get("kind"), take):
            out.setdefault(q.get("kind"), []).append(q["id"])
    return [{"kind": kd, "count": len(v), "cards": v} for kd, v in sort_by(list(out.items()), lambda e: e[0])]


def lanebusy(c, cap0, mx, queued, cs, gone):
    """Each kind of the cards queued (not held, not waiting on an issue or a card: queue() leaves those out) that waits
    only because every lane that takes it holds a card on the belt (the belt card's lane, beltrow()), with lending off,
    a cap of 2 or more and a lane up to the cap that names kinds, as {kind, count, cards, lanes}, lanes the numbers
    (Card 1 is 1) that take it. A kind in unserved (gone) is not in it."""
    k = lanekinds(c, cap0, mx)
    if not any(y != [] for y in k):
        return []
    held = {g(x, "x", "lane") for x in cs if x.get("result") == "" and g(x, "x", "after") is None}
    out = {}
    for q in queued:
        if not jin(q.get("kind"), [e.get("kind") for e in gone]):
            out.setdefault(q.get("kind"), []).append(q["id"])
    busy = []
    for kd, v in sort_by(list(out.items()), lambda e: e[0]):
        ln = [n for n, y in enumerate(k, 1) if y == [] or jin(kd, y)]
        if ln and all(n in held for n in ln):
            busy.append({"kind": kd, "count": len(v), "cards": v, "lanes": ln})
    return busy


def room(s, e):
    r = s.h.get("room")
    return {"room": g(r, "reason")} if g(r, "issue") == e.get("issue") else {}


def queue(s):
    """queue: next, order, holding, skipped and waiting (cards.queue(), cards.waitson()) with each issue's umbrella and
    who opened it, the cards with no GitHub issue (cards.queuecards()), the main-red fixes, the kinds no lane takes,
    the kinds whose lanes are all busy, and the release limit ({issues, cards, version} while it is on, as the pick
    reads it, not held by the pause; null while it is off), which idle.pausewaits() (foreman) reads."""
    i = s.i
    q = alt(cards.waitson(i["q"], s.c, i["ua"], s.ctl, i["iss"], i["builtl"], i["shuts"], i["yes"], i["lintyes"]), {})
    nx, ordr = i["next"], q.get("order")
    rules = alt(g(s.ctl, "rules"), {})
    cs = cards.queuecards(cards.tcqueue(i["tt"]["queued"], s.c, i["iss"], i["cf"], i["cp"], i["shuts"], i["fu"], rules, i["prio"], i["fn"],
                                        alt(i.get("soff"), [])), i["rw"],
                          s.places, alt(i.get("fuch"), {}))
    hd, sk, wt = alt(q.get("holding"), None), alt(q.get("skipped"), None), alt(q.get("waiting"), None)
    out = {"next": None if nx is None else [{**e, "parent": s.parent(e), **s.umbrella(e), **s.byof(e), **room(s, e)} for e in nx],
           "order": [{**e, **s.umbrella(e), **s.byof(e), **room(s, e)} for e in ordr] if isinstance(ordr, list) else None,
           "holding": None if hd is None else [{**e, **s.umbrella(e), **s.byof(e)} for e in hd],
           "skipped": None if sk is None else [{**e, **s.umbrella(e), **s.byof(e)} for e in sk],
           "waiting": None if wt is None else [{**e, **s.umbrella(e), **s.byof(e)} for e in wt],
           "cards": cs, "red": i["rq"]}
    od = [{"id": e.get("issue"), "kind": e.get("cardKind")} for e in alt(out["order"], [])]
    rd = [{"id": e.get("sha"), "kind": "red"} for e in alt(i["rq"], [])]
    qc = [e for e in alt(cs, []) if not truth(e.get("held")) and e.get("rule") is None]
    qd = od + [{"id": e.get("card"), "kind": e.get("cardKind")} for e in qc] + rd
    out["unserved"] = unserved(i["control"], i["cap0"], i["lmax"], qd)
    # A card that waits for an issue or a card (waitsFor) does not start when a lane is free, so laneBusy leaves it out.
    ready = od + [{"id": e.get("card"), "kind": e.get("cardKind")} for e in qc if alt(e.get("waitsFor"), []) == []] + rd
    out["laneBusy"] = lanebusy(i["control"], i["cap0"], i["lmax"], ready, s.c, out["unserved"])
    out["releaseLimit"] = i["rw"]
    return out
