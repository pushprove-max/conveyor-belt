# SPDX-License-Identifier: Apache-2.0
"""The open issues as the snapshot gives them (the comments in lib/snapshot.sh): the column of each ($cols, for moved.json), open (held, umbrellas, issues, split), and the newest
card of an issue when the owner or the engine shut it (shutcard; depstate is cards.depstate())."""
from ..ruletext import paragraphs
from .cards import followup, needs, tadone
from .jqv import alt, capture, each, g, jin, tonumber, tostring, truth, unique
from .upnext import level, openedby


def labels(i):
    return [y.get("name") for y in each(i.get("labels"))]


def isfu(ls, fu):
    return fu in ls


def unmet(c):
    """How many Done-when items card c's landed line names unmet (rows.jq x.open), which keep its issue open; None
    when it names none or the count is of another shape."""
    o = g(c, "x", "open") if c.get("step") == "landed" else None
    return o if isinstance(o, int) and not isinstance(o, bool) and o > 0 else None


def pending(c):
    return g(c, "x", "after") is not None and c["x"]["after"] != "wait"


def onbelt(s):
    return [c.get("issue") for c in s.c if c.get("result") == "" or pending(c)]


def queued(s):
    return [o.get("issue") for o in alt(g(s.i["q"], "order"), [])]


def cols(s):
    i, ob, qd = s.i, onbelt(s), queued(s)
    if i["iss"] is None or i["ua"] is None or i["q"] is None:
        return None
    out = {}
    for x in i["iss"]:
        ls, n = labels(x), x.get("number")
        out[tostring(n)] = {"col": "belt" if jin(n, ob) else "queue" if jin(n, qd) else "held",
                            "by": {"labels": ls, "fu": isfu(ls, i["fu"]), "p": level(ls, i["prio"])}}
    return out


def lastcard(s, n, f=lambda c: True):
    ks = [c for c in s.c if c.get("issue") == n and f(c)]
    return ks[-1] if ks else None


def yourhold(s, x, rel):
    """The you reason of held issue x (rel: its entry of the control record's released, None for none)."""
    y = {"kind": "you"}
    if isinstance(x.get("authorAssociation"), str) and openedby(x, s.i["ow"])["role"] == "outside":
        y["outside"] = True
    if isinstance(rel, dict) and rel.get("changed") is not None:
        y["changed"] = rel["changed"]
    # new: the start rule held it at its first sight (adopted(), lib/control.sh, puts it in held and startSeen at
    # the pick) and it was never released, so the Board says "New, not released", not a hold you made. A release
    # also puts an issue in startSeen, and `control hold` takes its released entry out again, so never released is
    # no drop of its hold in the hold log (i's hd: parts.dropped()). A release of an issue not held yet drops no hold, so
    # handHeld marks a later owner hold and planHeld marks a plan parent. Neither is new.
    elif (rel is None and "outside" not in y and jin(x.get("number"), alt(g(alt(s.ctl, {}), "startSeen"), []))
          and not jin(x.get("number"), alt(s.i.get("hd"), []))
          and not any(jin(x.get("number"), alt(g(alt(s.ctl, {}), key), [])) for key in ("handHeld", "planHeld"))):
        y["new"] = True
    return y


def reasons(s, x, e, rel, mine):
    i, n, ls = s.i, x.get("number"), labels(x)
    why = [yourhold(s, x, rel)] if jin(n, mine) else []
    why +=[{"kind": "label", "label": y} for y in ls if y == i["builtl"]]
    r = g(e, "rule")
    if r == i["nobenefit"]:
        why.append({"kind": "standing", "rule": r})
    elif r is not None:
        why.append({"kind": "rule", "rule": r})
    if alt(g(e, "waits"), []) != []:
        why.append({"kind": "waits", "waitsFor": e["waits"]})
    if truth(g(e, "before")):
        why.append({"kind": "approve"})
    k = lastcard(s, n, lambda c: c.get("result") != "")
    if k is not None:
        # open: how many Done-when items its landed line names unmet (unmet()), which keep the issue open.
        o = unmet(k)
        why.append({"kind": "card", "step": k.get("step"), "card": k.get("card"), **({"notPushed": True} if g(k, "x", "after") == "wait" else {}),
                    **({"open": o} if o is not None else {})})
    if why == [] and e is None:
        return [{"kind": "parent"}] if isfu(ls, i["fu"]) else [{"kind": "other"}]
    return why


def plainshut(c, shut, own):
    return c.get("step") == "closed" and alt(c.get("reason"), "") in (shut, own)


def slicecards(s, n):
    sp = s.splits.get(tostring(n))
    if sp is None:
        return None
    shuts, soff, tid = s.i["shuts"], s.i["soff"], s.tid
    lst = g(lastcard(s, n, lambda c: isinstance(g(c, "x", "split", "cards"), list) and c["x"]["split"]["cards"] != []), "x", "split", "cards")
    out = []
    for d in sp:
        e = alt(tid.get(d) if isinstance(d, str) else None, {"card": d, "all": [d]})
        now = alt(e.get("card"), d)
        # A slice the owner dropped as moved out (movedOut, rowsio.withlive(): `shut <card id> --moved`): ended, not
        # landed, and not waited for (umbrellas(), lib/slices.sh). Bug: it was read as landed.
        if any(c.get("card") == now and c.get("movedOut") is True for c in s.c):
            st = "ended"
        elif any(jin(c.get("card"), each(e.get("all"))) and ((c.get("step") == "landed" and not jin(c.get("sha"), soff))
                                                           or (c.get("step") == "closed" and not jin(c.get("reason"), shuts))) for c in s.c):
            st = "landed"
        elif jin(d, each(lst)) and any(c.get("card") == now and plainshut(c, shuts[0], shuts[1]) for c in s.c):
            st = "ended"
        elif any(c.get("card") == now and c.get("step") == "closed" and jin(c.get("reason"), shuts) for c in s.c):
            st = "shut"
        else:
            st = "waiting"
        item = {"card": d, "state": st}
        if now != d:
            item["now"] = now
        row = next((c for c in reversed(s.c) if c.get("card") == now and isinstance(c.get("title"), str) and c["title"]), None)
        if row is None:
            row = next((c for c in reversed(s.c) if jin(c.get("card"), each(e.get("all"))) and isinstance(c.get("title"), str) and c["title"]), None)
        title = row["title"][:200] if row else None
        if not title:
            q = next((x for x in each(alt(g(s.i, "tt", "queued"), []))
                      if isinstance(x, dict) and any(y in (x.get("id"), x.get("card"), *each(alt(x.get("was"), []))) for y in (d, now))
                      and isinstance(x.get("title"), str) and x["title"]), None)
            title = q["title"][:200] if q else None
        if title:
            item["title"] = title
        out.append(item)
    return out


def landedopen(why):
    """How many unmet Done-when items keep an issue open whose card landed and pushed (its card reason's open), when
    that card is all that holds it; else None: a hold of the owner's, a label, a rule or a wait keeps it with the
    issues that wait for the owner, and a card not pushed yet shows as such."""
    if len(why) != 1 or why[0].get("kind") != "card" or why[0].get("notPushed") is True:
        return None
    return why[0].get("open")


def heldrow(s, x, u, mine):
    i, n, ls = s.i, x.get("number"), labels(x)
    e = u.get(tostring(n))
    rel = alt(g(alt(g(alt(s.ctl, {}), "released"), {}), tostring(n)), None)
    why = reasons(s, x, e, rel, mine)
    sc = slicecards(s, n)
    split = g(lastcard(s, n, lambda c: isinstance(g(c, "x", "split", "filed"), list)), "x", "split")
    if sc and any(w.get("kind") == "card" and w.get("step") == "closed" for w in why):
        # The split records whether the parent was held before Conveyor held it for the slices.
        before = g(split, "held")
        why = [w for w in why if w["kind"] != "card" and (w["kind"] != "you" or before is True)]
        why.insert(0, {"kind": "split", "cards": [c["card"] for c in sc],
                       "waiting": sum(c["state"] not in ("landed", "ended") for c in sc)})
    pm = capture(alt(x.get("body"), ""), "^Follow-up to #(?<n>[0-9]+)")
    fl = g(split, "filed")
    pn = [p.get("number") for p in alt(x.get("parts"), []) if isinstance(p.get("number"), (int, float))]
    r = {"issue": n, "title": alt(x.get("title"), "")[:200], "priority": level(ls, i["prio"]), "followup": isfu(ls, i["fu"]), "labels": ls,
         "created": x.get("createdAt"), "parent": None if pm is None else tonumber(pm["n"]), "reasons": why,
         "released": rel.get("at") if isinstance(rel, dict) else rel, "umbrella": alt(fl, pn or None), "sliceCards": sc,
         "landedOpen": landedopen(why), **s.byis(x), **s.issmeta(x, n)}
    for line in (x.get("body") or "").splitlines():
        if line.startswith("Mockup: none (") and line.endswith(")"):
            r["mockupNote"] = line
            break
    if isinstance(rel, dict) and rel.get("changed") is not None and jin(n, mine):
        r["changed"] = {"by": rel["changed"], "before": alt(i["rb"].get(tostring(n)), None), "now": alt(x.get("body"), "")}
    return r


def heldcount(h):
    """The count of the split a held row (heldrow()) is in: on the belt for a waiting split alone, held by you when your hold is its one kind of reason, landed
    (not pushed) when a reason is a landing not pushed, landedOpen when its pushed landing is all that keeps it open
    (landedopen()), else held by a label or skipped by a rule."""
    kinds = unique([w.get("kind") for w in h["reasons"]])
    if kinds == ["split"] and any(c["state"] == "waiting" for c in h["sliceCards"]):
        return "belt"
    if kinds == ["you"]:
        return "you"
    if any(w.get("notPushed") is True for w in h["reasons"]):
        return "landed"
    return "landedOpen" if h.get("landedOpen") is not None else "labelOrRule"


def partbuilt(s, n, hl, op, seen=frozenset()):
    """Whether open part n of a parent is built: its held row (hl) has the card reason foreman status prints as "card
    landed" (its issue's last ended card landed, pushed or not, unmet Done-when items or not), and no card of it is
    still open: a review follow-up card of it (testactions, its parent n) with no landed or not-shut closed line
    (tadone()), a follow-up issue its cards filed (s.parents) still open among op and not built itself, or a slice
    card of its split still waiting (slicecards()). Bug: a part landed by a pull request not merged yet stays open, and
    the parent showed it not done."""
    h = next((h for h in hl if h["issue"] == n), None)
    if n in seen or h is None or not any(w.get("kind") == "card" and w.get("step") == "landed" for w in h["reasons"]):
        return False
    sh = s.i["shuts"]
    ended = {c.get("card") for c in s.c if tadone(c, sh)}
    for x in each(alt(g(s.i, "tt", "queued"), [])):
        if followup(x) and g(x, "parent") == n and not any(y in ended for y in (x.get("id"), x.get("card"), *each(alt(x.get("was"), [])))):
            return False
    if any(s.parents.get(tostring(f.get("number"))) == n and not partbuilt(s, f.get("number"), hl, op, seen | {n}) for f in op):
        return False
    return not any(c["state"] == "waiting" for c in alt(slicecards(s, n), []))


ISSUE_LEAD = 600  # the most characters of an issue's lead


def lead(body):
    """An issue's lead: the first paragraph of its body, at most ISSUE_LEAD characters; "" with none. The Board's Start
    plan puts it in the brief, as a plan's planner cannot read the issue (lib/planrun.sh runs it with no GitHub token)."""
    return next(iter(paragraphs(body if isinstance(body, str) else "")), "")[:ISSUE_LEAD]


def openpart(s):
    """$openpart: every open issue, held or queued or on the belt; null when the issues were not listed. Each issue's
    countIn is the count of the split it is in (belt, queued, or its held row's heldcount()), and split is the tally of
    them: the Board's count filters show the issues behind a count by it. Each issue's lead is lead() of its body."""
    i = s.i
    op, up, q = i["iss"], i["ua"], i["q"]
    if op is None or up is None or q is None:
        return None
    ob, qd = onbelt(s), queued(s)
    mine = alt(g(alt(s.ctl, {}), "held"), [])
    u = {tostring(e.get("number")): e for e in up}
    hl = [heldrow(s, x, u, mine) for x in op if not jin(x.get("number"), ob) and not jin(x.get("number"), qd)]
    # Landed and open for unmet items, which no label or rule holds (landedopen()): apart from labelOrRule, in landedOpen (heldcount()).
    hc = {tostring(h["issue"]): heldcount(h) for h in hl}
    # Each part's built state: done when its issue is closed or it is built (partbuilt()); notClosed counts the done
    # parts whose issue is still open, and built names them. Pulse and the Board draw these and do not count again.
    bt = {tostring(x.get("number")): [not truth(p.get("open")) or partbuilt(s, p.get("number"), hl, op) for p in x["parts"]]
          for x in op if alt(x.get("parts"), []) != []}
    bl = {k: [p.get("ref") for p, d in zip(x["parts"], bt[k]) if d and truth(p.get("open"))]
          for x in op if alt(x.get("parts"), []) != [] for k in [tostring(x.get("number"))]}
    ums = [{"issue": x.get("number"), "title": alt(x.get("title"), "")[:200], "parts": [p.get("ref") for p in x["parts"]],
            "done": sum(bt[tostring(x.get("number"))]), "all": len(x["parts"]),
            "notClosed": len(bl[tostring(x.get("number"))]), "built": bl[tostring(x.get("number"))],
            "inFlight": [p["number"] for p in x["parts"] if isinstance(p.get("number"), (int, float)) and jin(p["number"], ob)],
            "closed": [p.get("ref") for p in x["parts"] if not truth(p.get("open"))], **s.issmeta(x, x.get("number"))} for x in op if alt(x.get("parts"), []) != []]
    iss = sorted([{"issue": x.get("number"), "title": alt(x.get("title"), "")[:200], "lead": lead(x.get("body")), "priority": level(labels(x), i["prio"]), "labels": labels(x),
                   "created": x.get("createdAt"), "dependsOn": [*needs(x.get("body"))[0], *needs(x.get("body"))[1]], "countIn": ("belt" if jin(x.get("number"), ob) else "queued" if jin(x.get("number"), qd) else hc[tostring(x.get("number"))]),
                   **s.byis(x), **s.issmeta(x, x.get("number"))} for x in op],
                 key=lambda r: r["issue"])
    return {"count": len(op), "held": hl, "umbrellas": ums, "issues": iss,
            "split": {k: sum(1 for x in iss if x["countIn"] == k) for k in ("queued", "you", "labelOrRule", "landed", "landedOpen", "belt")}}


def shutcard(s, n):
    k = lastcard(s, n)
    return k if k is not None and k.get("step") == "closed" and jin(k.get("reason"), s.i["shuts"][1:]) else None
