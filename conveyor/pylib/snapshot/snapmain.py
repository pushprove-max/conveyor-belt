# SPDX-License-Identifier: Apache-2.0
"""The record the snapshot prints (assemble.py, "> $d/out"), from its inputs: Snap's (i, the inputs assemble.py
reads). The comments in lib/snapshot.sh say what each part means."""
from . import cards, release
from .health import withnames
from .jqv import alt, each, g, group_by, isnum, loads, max_by, sort_by, truth
from .metrics import landed, splitroot
from .snapbelt import belt, queue
from .snapcost import cost, metrics, week
from .snapdefs import Snap, day, gap
from .snapneeds import needsyou
from .snapopen import cols, openpart


def landedpart(s):
    xs = [c for c in s.c if (landed(c) or (splitroot(c) and g(c, "x", "blockedAt") is None)) and day(g(c, "x", "endAt")) == s.i["day"]]
    return [s.landedrow(c) for c in sort_by(xs, lambda c: c["x"]["endAt"])[::-1]]


def branches(s):
    xs = [c for c in s.c if g(c, "x", "branch") is not None and landed(c)]
    out = []
    for grp in group_by(xs, lambda c: [c.get("issue"), c.get("title")]):
        c = max_by(grp, lambda c: c["x"].get("endAt"))
        out.append({"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "step": c.get("step"), "time": c["x"].get("endAt")})
    return out


def pushedcards(s):
    op = s.h.get("landingPr") if isinstance(s.h.get("landingPr"), dict) else None
    out = []
    for c in s.c:
        ps = [y for y in each(g(c, "x", "log")) if y.get("step") == "pushed"]
        if not ps:
            continue
        p = ps[-1]
        inpr = op is not None and (p.get("pr") == op.get("number") or c.get("card") in each(op.get("carried"), True))
        if not (inpr or day(p.get("time")) >= s.i["since"]):
            continue
        r = {"card": c.get("card"), "issue": c.get("issue"), "sha": c.get("sha"), "time": p.get("time"), "day": day(p.get("time"))}
        if isnum(p.get("pr")):
            r["pr"] = p["pr"]
        if inpr:
            # Open landing pull request marker alone: snaptail.py cuts() uses it to keep rows past PUSHKEEP;
            # /units reads only card and pr (hooks/sources.ts prCardsOf), and no consumer reads a landed row here.
            r["inPr"] = True
        out.append(r)
    return out


def packpick(pef, efforts):
    try:
        return {"lists": loads(pef), "efforts": efforts}
    except (TypeError, ValueError):
        return None


def out(i):
    """The record ($d/out): what the snapshot shows, with cols (each open issue's column, for moved.json) and checkRun."""
    s = Snap(i)
    h, ctl = s.h, s.ctl
    tsk = s.testskip
    built = i["built"]
    q = queue(s)
    r = {"time": h.get("time"), "day": i["day"], "repo": h.get("repo"), "needsYou": needsyou(s, q["cards"]), "mainTest": i["mt"],
         "priceNotes": i["pn"].get("notes"), "priceFiled": i["pn"].get("filed"), "repeatNotes": i["pn"].get("repeats", []), "fullTest": i["ft"], "suites": i["su"], "release": release.withwarnings(i["rl"], i["su"]),
         "drift": i["dr"], "flaky": i["fl"], "belt": belt(s), "queue": q, "open": openpart(s), "control": ctl, "modelSettings": i["settings"], "researchReports": i["rr"],
         "accounts": i["accts"], "limits": i["ga"],
         "inFlight": cards.inflight(s.c),
         "areaPrefix": i["area"], "packLandAs": None if i["pla"] == "" else i["pla"], "presets": i["pst"], "suiteDefaults": i["sd"],
         "packPrMerge": None if i["ppm"] == "" else i["ppm"], "packPick": packpick(i["pef"], i["efforts"]), "packSplit": i["psp"], "packReviews": i["prv"],
         "waitWake": i["ww"], "forecast": s.forecast(), "awaitingDeploy": None if built is None else [{**e, **s.byof(e)} for e in built],
         "landed": landedpart(s), "landedCount": sum(1 for c in week(s) if day(c["x"]["endAt"]) == i["day"]), "branches": branches(s),
         "pushedCards": pushedcards(s), "health": h, "testSlots": i["ts"], "testSkip": tsk if isinstance(tsk, bool) else None,
         "cost": cost(s), "metrics": metrics(s), "cols": cols(s)}
    # The day's landed list can be cut or roll over while these commits still wait.
    pending = {g(u, "card") for u in each(h.get("unpushed"))}
    if pending:
        r["pushLandings"] = {c["card"]: {"title": c.get("title"), "usd": c.get("usd"), "estimate": gap(c)["estimate"]}
                             for c in s.c if c.get("card") in pending}
    r.update(alt(i["cr"], {}))
    covers = g(ctl, "covered") or {}
    entries = {e["id"]: e["covered"] for e in (g(i, "tt", "queued") or []) if e.get("covered")}
    done = [{**x, **covers[str(x["issue"])]} for x in (g(r, "open", "held") or [])
            if x["issue"] in (g(ctl, "held") or []) and str(x["issue"]) in covers]
    done.extend({**x, **entries[x["card"]]} for x in q["cards"] or [] if x["held"] and x["card"] in entries)
    if done:
        r["needsYou"]["covered"] = done
        r["needsYou"]["heldCards"] = [x for x in r["needsYou"]["heldCards"] if x["card"] not in entries]
    # land-branch leaves earlier cards blocked in history, even while their replacement runs.
    replaced = {old for entry in (g(i, "tt", "queued") or []) + i.get("reds", []) if isinstance(entry.get("card"), str) and entry["card"]
                for old in entry.get("was") or [] if isinstance(old, str) and old != entry["card"]}
    if replaced:
        for panel in (r["needsYou"], r["health"]):
            for key in ("blocked", "waiting"):
                panel[key] = [row for row in panel[key] if row.get("push") or row.get("card") not in replaced]
    nm = {c.get("card"): c["name"] for c in s.all0 if truth(c.get("name"))}
    return withnames(r, nm)
