# SPDX-License-Identifier: Apache-2.0
"""The belt and the queue as the snapshot gives them (see lib/snapshot.sh)."""
import re

from ..rowsview import START_STEP, latest_start
from . import cards, upnext
from .jqv import (
    alt,
    capture,
    each,
    fromdate_or,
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
from .snapopen import pending
from .track import reviews

STEPOF = {**START_STEP, "rebase": "landing"}


def waitson(s, w):
    rs = [c for c in s.all0 if c.get("card") == w]
    r = rs[-1] if rs else None
    n = g(r, "issue")
    if n is None or n is False:
        m = capture(w, "-(?<n>[0-9]+)$") if isinstance(w, str) else None
        n = None if m is None else tonumber(m["n"])
    st = "gone" if r is None else "queued" if truth(g(r, "x", "retried")) else g(r, "x", "at") if r.get("result") == "" else r.get("step")
    return {"card": w, "issue": n, "state": st}


def waitof(s, c):
    """The card c's live record waits on, or None. Each card writes only its own live record, each turn of its wait
    (settle(), lib/claim.sh), so a read between two turns can find c waiting on h after h began to wait on c (h's
    live us, the microsecond its claim chose the wait under the lock, later than c's): c's wait was chosen before h's
    and ends at its next turn, so it shows as none. Bug: `foreman status` showed the two cards waiting on each other,
    also when both waits were written in one second (their live records' times are whole seconds). A wait with no us
    (an older engine's, or one for the landing turn) is ordered by h's live at, later than c's live last; in one
    second that cannot order them, and both show."""
    w = g(c, "live", "waits", "on")
    if not truth(w):
        return w
    hl = next((g(h, "live") for h in s.c if h.get("result") == "" and h.get("card") == w), None)
    return None if stalewait(c.get("card"), g(c, "live"), hl) else w


def stalewait(card, lv, hl):
    """True when the wait of card's live record lv, on the card whose live record is hl, is stale: hl waits on card,
    and chose that wait later (waitof()). Also read by the live feed (pylib/watch.py live_cards())."""
    if g(hl, "waits", "on") != card:
        return False
    mu, hu = g(lv, "waits", "us"), g(hl, "waits", "us")
    if isnum(mu) and isnum(hu):
        return hu > mu
    at, last = fromdate_or(g(hl, "at")), fromdate_or(g(lv, "last"))
    return at is not None and last is not None and at > last


def stepof(c, ld, w):
    if ld:
        return "issue" if g(c, "x", "after") in ("issue", "issuefail") else "push"
    if truth(w):
        return "waiting"
    if truth(c.get("proof")):
        return "proof"
    begun, _ = latest_start(each(g(c, "x", "log"), True))
    if begun:
        return STEPOF[begun["of"]]
    return alt(STEPOF.get(alt(g(c, "live", "step"), "")), g(c, "x", "at"))


def activity(lv):
    """The same action, step and clocks on a snapshot and its live updates; github: the run on GitHub that the card waits
    on (cc_live(), lib/cardchecks.sh)."""
    return {"turns": lv.get("turns"), "lastOutputAt": lv.get("last"), "action": lv.get("action"),
            "step": STEPOF.get(lv.get("step")), "actionAt": lv.get("actionAt") or lv.get("at"),
            **({"github": lv["github"]} if isinstance(lv.get("github"), dict) else {})}


def githubfix(st, log):
    """What failed on GitHub, {workflow, job, jobStep, fixRound, fixRounds, url}, while the card's step is the fix of that
    run: the last line of its log that is no start is the failed run's."""
    last = next((y for y in reversed(log) if y.get("step") != "start"), {})
    return {"githubFix": last["githubFix"]} if st == "fix" and last.get("githubFix") else {}


def liveof(c, w):
    """The live part of card c's row; w is its wait as waitof() reads it. A live record whose wait waitof() found stale
    gives no action: its action names that wait. Bug: the Board showed "now: waiting on card ..." on a card whose
    row waits on none."""
    lv, pf = c.get("live"), c.get("proof")
    if truth(lv):
        a = None if truth(g(lv, "waits", "on")) and not truth(w) else alt(lv.get("action"), None)
        return {**activity(lv), "action": a, "at": alt(lv.get("at"), None)}
    if truth(pf):
        return {"turns": 0, "lastOutputAt": None, "action": alt(pf.get("action"), None), "at": alt(pf.get("at"), None)}
    return None


def begun(c, ls):
    """The step the card's last line of ls (its lines, oldest first) began (a start line's of), which Stop now lets it
    finish (halt(), lib/runjobs.sh, which the Board's and Pulse's stays read through done.step); None when that line opens
    a wait halt() ends the card in (waitFor release, turn, part or cap) or the card waits for its seat's CLI (its live record
    names one): halt() stops such a card and puts its issue back in the queue. "file" whatever its last line once a
    split or grown line of the card filed its slices (filed or cards not empty), which halt() keeps running too. Bug: a
    split card between that line and its closing line counted as put back. A row's log (rowsview.logline()) keeps no
    split line's split, so the row's own x.split (its last split line's filed and cards) counts as one. Bug: a fresh
    build gave such a card no done.step."""
    if any(isinstance(o, dict) and any(isinstance(o.get(n), list) and o.get(n) for n in ("filed", "cards"))
           for o in [g(c, "x", "split")] + [o for x in ls if isinstance(x, dict) for o in (x.get("split"), x.get("grown"))]):
        return "file"
    la = ls[-1] if ls else None
    if g(la, "step") != "start" or g(la, "waitFor") in ("release", "turn", "part", "cap") or isinstance(g(c, "live", "cli"), str):
        return None
    return g(la, "of")


def followup(s, c):
    n = c.get("issue")
    if g(c, "x", "cardKind") == "followup":
        return True
    return isnum(n) and n > 0 and any(x.get("number") == n and s.i["fu"] in [y.get("name") for y in alt(x.get("labels"), [])] for x in alt(s.i["iss"], []))


def holding(review):
    """The review tail contains the findings left after judgment. A cleanup can also be marked by the judge alone."""
    if review.get("step") != "review" or review.get("result") != "NO-GO":
        return []
    cleanup = {k["finding"].split("\n", 1)[0].strip() for k in each(g(review, "judge", "kinds"), True)
               if k.get("effect") == "cleanup" and isinstance(k.get("finding"), str)}
    lines = (review.get("tail") or "").splitlines()
    return [line for line in map(str.strip, lines) if re.match(r"^\[P[0-2]\]", line) and line not in cleanup
            and not re.match(r"^(\[[^]]*\]\s*)*\[cleanup\]", line, re.IGNORECASE)]


def reviewrounds(s, c):
    """Only a threshold crossed on this card can wake it. A retry alone is no new review."""
    entry = g(c, "x", "entry")
    if c.get("issue"):
        prior = s.runsOf[c["card"]][:-1]
    elif entry:
        prior = [r for r in s.all0 if g(r, "x", "retried") and g(r, "x", "entry") == entry]
    else:
        prior = []
    before = sum(bool(holding(v)) for r in prior for v in each(g(r, "x", "log")))
    current = [lines for v in each(g(c, "x", "log")) if (lines := holding(v))]
    count = before + len(current)
    if before < 2 <= count or before < 4 <= count:
        return {"reviewRounds": {"count": count, "since": min(r["startedAt"] for r in [*prior, c]), "last": current[-1]}}
    return {}


def beltrow(s, c):
    i, x, sf = s.i, alt(c.get("x"), {}), sofar(c)
    ld = x.get("after") is not None
    w = waitof(s, c)
    st = stepof(c, ld, w)
    w = alt(w, None)
    lm = g(c, "live", "model")
    log = each(x.get("log"), True)
    tl = [y for y in log if y.get("step") == "test"]
    gp = gap(c)
    rv = reviews(c)
    track = s.track(c, s.perr, rv, w)
    start = g(track, "since") if st not in ("waiting", "push", "issue") else g(c, "live", "at")
    return {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "step": st, "waitsOn": None if w is None else waitson(s, w),
            "gaveWay": None if ld else c.get("gaveWay"), "gaveWayFixing": truth(c.get("gaveWayFixing")) and not ld,
            "review": x.get("review") if st == "review" else None, "of": i["max"],
            "stepAt": start if isinstance(start, str) else c.get("stepAt"), "landed": ld,
            "offCap": c.get("offCap") is True and not ld,
            "model": alt(alt(lm, {"build": g(i["m"], "claude"), "fix": g(i["m"], "claude"), "review": g(i["m"], "codex")}.get(st)), None),
            "effort": alt(g(c, "live", "effort"), None) if truth(lm) else None, "tokens": sf["tokens"], "usd": sf["usd"], "usdKnown": sf["usdKnown"],
            "notPriced": sf["notPriced"], "estimate": sf["estimate"], "reading": sf["reading"], "atEnd": sf["atEnd"], "live": liveof(c, w),
            "done": {"tokens": sf["doneTokens"], "usd": c.get("usd"), **gp, "reading": any(y.get("step") != "test" for y in each(alt(c.get("runSteps"), c.get("steps")))),
                     "step": begun(c, log)},
            "parent": s.parent(c), "reviews": rv, "track": track, "metrics": c.get("metrics"), "doneWhen": x.get("doneWhen"),
            "split": x.get("split"), "seats": seatsof(c), "stalls": jadd(x.get("stalls"), 1 if truth(g(c, "live", "stalled")) else 0),
            "beyond": None if ld else x.get("beyond"), "lane": None if ld else x.get("lane"), "cardKind": x.get("cardKind"), "followup": followup(s, c),
            "testSkipped": bool(tl) and tl[-1].get("result") == "skipped",
            "acts": [] if ld else alt(i["acts"].get(c.get("card")) if isinstance(c.get("card"), str) else None, []),
            # The id of a card with no GitHub issue in the queue, which a check's repair names it by (lib/cirepair.sh).
            **({"entry": x["entry"]} if isinstance(x.get("entry"), str) else {}), **githubfix(st, log),
            **({} if ld else reviewrounds(s, c)),
            **s.umbrella(c), **s.byof(c), **s.times(c), **s.partof(c, c.get("name")), **s.issmeta(c)}


def belt(s):
    return [beltrow(s, c) for c in [*[c for c in s.c if c.get("result") == ""],
                                    *[c for c in s.c if pending(c)]]]


def lanekinds(c, cap0, mx):
    """The kinds each lane up to the cap takes ([] for an open lane: one the record does not name, or past the lanes
    limit $max), Card 1 first; [] with lending on, no record or a cap under 2, as then no lane keeps a kind back."""
    if not isinstance(c, dict) or c.get("laneLend") is True:
        return []
    cap = alt(c.get("cap"), cap0)
    ls = alt(c.get("lanes"), [])
    if not isinstance(cap, (int, float)) or cap < 2 or not isinstance(ls, list):
        return []
    return upnext.lanes(c, cap0, mx)


def unserved(c, cap0, mx, queued):
    """Group queued card ids and counts by kind when no lane up to the cap takes that kind.
    An open lane, including one past the record's list, takes every kind."""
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


def boardpicks(s, cs, preview):
    i = s.i
    active = {x["card"]: x for x in s.c if x.get("result") == "" and g(x, "x", "after") is None}
    others = set(i["others"])
    own = active.keys() - others
    offcap = {c for c, x in active.items() if x.get("offCap")}
    pause = s.h.get("state")
    if pause == "paused":
        run = next((r for r in i["su"] if r.get("kind") == "release"), None)
        pause = upnext.pickpause(s.ctl, i["rw"], run, lambda: s.h["time"][11:16])
    repairs = i["repairs"]
    priority = upnext.priorities(i["pickRecords"], i["ended"], i["history"], i["old"], i["iss"],
                                       s.h.get("only"), i["live"], own, i["reds"], repairs, i["tt"]["queued"] or [], s.h["nowMax"],
                                       offcap, others)
    return upnext.pickorder(i["ua"], cs or [], repairs, s.ctl, i["fu"], i["rw"], i["cap0"], i["lmax"],
                            pause=pause if pause and pause.startswith(("paused", "stopped")) else None,
                            nobenefit=i["nobenefit"], preview=preview, **priority)


def queue(s):
    """queue: next, order, holding, skipped and waiting (cards.queue(), cards.waitson()) with each issue's umbrella and
    who opened it, the cards with no GitHub issue (cards.queuecards()), the main-red fixes, the kinds no lane takes,
    the kinds whose lanes are all busy, and the release limit ({issues, cards, version} while it is on, as the pick
    reads it, not held by the pause; null while it is off), which idle.pausewaits() (foreman) reads."""
    i = s.i
    q = alt(cards.waitson(i["q"], s.c, i["ua"], s.ctl, i["iss"], i["builtl"], i["shuts"], i["yes"], i["lintyes"], i["fn"]), {})
    nx, ordr = i["next"], q.get("order")
    # Assigning pick positions must leave the cached projection inputs unchanged.
    if ordr:
        ordr = [dict(row) for row in ordr]
    red = [dict(row) for row in i["rq"]] if i["rq"] else i["rq"]
    rules = alt(g(s.ctl, "rules"), {})
    # Live totals omit older runs. Restore their queue facts without bringing back retried cards.
    missing = set(i["ended"]).union(i["pickRecords"])
    missing.difference_update(r["card"] for r in s.all0)
    missing.difference_update(r["card"] for r in i["old"])
    rows = upnext.card_rows(r for r in i["history"] if r.get("card") in missing) + s.c if missing else s.c
    cs = cards.queuecards(cards.tcqueue(i["tt"]["queued"], rows, i["iss"], i["cf"], i["cp"], i["shuts"], i["fu"], rules, i["prio"], i["fn"],
                                        alt(i.get("soff"), []), alt(i.get("rp"), []), alt(i.get("unrec"), ()), i["allowed"]), i["rw"],
                          s.places, alt(i.get("fuch"), {}))
    picks = None
    if i["ua"] is not None and isinstance(s.ctl, dict):
        preview = {}
        picks = boardpicks(s, cs, preview)
        # A Foreman repair past the cap can start even when the release excludes its file.
        ready = {x["id"] for x in picks["ready"]}
        for card in cs or []:
            if card["card"] in ready:
                card.pop("release", None)
        positions = {x["id"]: n for n, x in enumerate(picks["ready"] + picks["waiting"])}
        for row in (ordr or []) + (cs or []) + (red or []):
            key = row.get("issue", row.get("card", row.get("sha")))
            if key in positions:
                row["pick"] = positions[key]
                if preview[key] != positions[key]:
                    row["previewPick"] = preview[key]
        if ordr:
            ordr.sort(key=lambda x: x.get("pick", len(positions)))
        if i["ua"]:
            nx = cards.nextup(sorted(i["ua"], key=lambda x: positions[x["number"]]), i["rw"])
    hd, sk, wt = alt(q.get("holding"), None), alt(q.get("skipped"), None), alt(q.get("waiting"), None)
    out = {"next": None if nx is None else [{**e, "parent": s.parent(e), **s.umbrella(e), **s.byof(e), **room(s, e), **s.issmeta(e)} for e in nx],
           "order": [{**e, **s.umbrella(e), **s.byof(e), **room(s, e), **s.issmeta(e)} for e in ordr] if isinstance(ordr, list) else None,
           "holding": None if hd is None else [{**e, **s.umbrella(e), **s.byof(e), **s.issmeta(e)} for e in hd],
           "skipped": None if sk is None else [{**e, **s.umbrella(e), **s.byof(e), **s.issmeta(e)} for e in sk],
           "waiting": None if wt is None else [{**e, **s.umbrella(e), **s.byof(e), **s.issmeta(e)} for e in wt],
           "cards": cs, "red": red, "picks": picks}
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
