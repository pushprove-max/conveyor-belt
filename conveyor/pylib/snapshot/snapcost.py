# SPDX-License-Identifier: Apache-2.0
"""The cost and metrics parts of the snapshot (the comments in lib/snapshot.sh): the dollars of
today, the 7 days and a landed card, the steps with no price, each card's dollars, the rule Pick settings' picks;
the totals of today, the 7 days and the 7 before, each day's, the slots by hour, the cards, blockedSpend,
splitOutcome, resume and warm, the rates and the projection."""
import bisect
import math
import time

from ..rowsview import jkey
from ..views import daysteps
from .cards import cardsof, splitgrown
from .jqv import (
    add,
    alt,
    each,
    fromdate,
    g,
    group_by,
    isnum,
    iso_epoch,
    jmax,
    jround,
    r4,
    sort_by,
    todate,
    tostring,
    truth,
    unique,
)
from .metrics import blockedspend, landed, r3, share, splitoutcome, tok, totals
from .snapdefs import day, estimated, leftout, priced, usd
from .timerates import rates


def state(c):
    return "retried" if truth(g(c, "x", "retried")) else "on the belt" if c.get("result") == "" else c.get("step")


def metricrow(c):
    return {"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "state": state(c),
            "at": alt(g(c, "x", "endAt"), c.get("stepAt")), "sha": c.get("sha"), "metrics": c.get("metrics")}


def after(cs):
    return {"1": sum(1 for c in cs if c.get("reviews") == 1), "2": sum(1 for c in cs if c.get("reviews") == 2),
            "3": sum(1 for c in cs if c.get("reviews") == 3), "more": sum(1 for c in cs if isnum(c.get("reviews")) and c["reviews"] > 3)}


# The stop of a review line (loopstop(), lib/card.sh) to its reviewStops count; a stop not named here is not counted.
STOPS = {"go": "go", "new-p2": "newP2", "max-reviews": "maxReviews", "repeat": "repeat",
         "rebased": "other", "test-fix": "other", "lint-fix": "other", "land": "other"}


STOP_COUNT = 50


def laststops(lines, n=STOP_COUNT):
    """reviewStops: why the last <n> cards that ended their reviews ended them, from the stop of each card's last
    review line. lines: the review lines in record order (rowsio.judgedline(): the archive's, the set-aside ones,
    then the live ones, as the Declined part reads them). A card's last line is the one of the latest time, of one
    second the later in lines (the later written). The cards are ordered by the time of that line, and cards of one
    second by card id: no finer clock is kept, and the place of two cards' lines in lines changes when the archive or
    `retry` moves one card's lines to another file, which would move the cutoff to the other card. A loopend line counts as a review line: it is the stop of the
    review line before it, written with no stop when a fix round that only a warm session may run followed, and that
    session went cold (cardfix(), lib/card.sh). A card whose last such line has no stop named in STOPS (a fix round
    follows) is left out."""
    last = {}
    for i, x in enumerate(lines):
        if isinstance(x, dict) and x.get("step") in ("review", "loopend") and isinstance(x.get("time"), str) and x.get("card") is not None:
            k, at = tostring(x.get("card")), (x["time"], i)
            if k not in last or at >= last[k][0]:
                last[k] = (at, x.get("stop"))
    ended = sorted(((at[0], k), STOPS[s]) for k, (at, s) in last.items() if isinstance(s, str) and s in STOPS)
    return ended[-n:]


def reviewstops(lines, n=STOP_COUNT):
    out = dict.fromkeys(("go", "newP2", "maxReviews", "repeat", "other"), 0)
    for _, k in laststops(lines, n):
        out[k] += 1
    return out


def spendrows(s):
    yield from s.all0
    yield from s.i.get("asks", ())


def steps(s):
    return [x for c in spendrows(s) for x in each(c.get("steps")) if day(x.get("time")) >= s.i["since"]]


def week(s):
    return [c for c in s.c if landed(c) and day(g(c, "x", "endAt")) >= s.i["since"]]


def dailycost(c):
    days = {}
    for step in each(c.get("runSteps")):
        days.setdefault(day(step.get("time")), []).append(step)
    return {d: {"usd": usd(xs), "estimates": estimated(xs), "last": jmax([x.get("time") for x in xs])}
            for d, xs in days.items()}


def costcards(s):
    i, out = s.i, []
    for c in s.all0:
        if truth(s.laterk.get(tostring(c.get("card")))):
            continue
        days = dailycost(c)
        recent = [v for d, v in days.items() if d >= i["since"]]
        if not recent:
            continue
        today = days.get(i["day"], {"usd": 0, "estimates": 0})
        out.append({"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"), "state": state(c), "runs": g(c, "metrics", "runs"),
                    "today": today["usd"], "week": usd(recent), "last": jmax([x["last"] for x in recent]),
                    "todayEstimate": today["estimates"], "weekEstimate": sum(x["estimates"] for x in recent)})
    out = sort_by(out, lambda r: r["last"])[::-1]
    return [{k: v for k, v in r.items() if k != "last"} for r in out]


def choices(cards, runs, later):
    for c in cards:
        if truth(later.get(tostring(c.get("card")))):
            continue
        run = alt(runs.get(c.get("card")), [c])
        ps = [g(r, "x", "pick") for r in run if isinstance(g(r, "x", "pick"), dict)]
        if ps:
            yield ps[-1], c, run


def countpicks(groups, cards, runs, later):
    for p, c, run in choices(cards, runs, later):
        key = [p.get("group"), g(p, "choice", "model"), g(p, "choice", "effort")]
        row = groups.setdefault(jkey(key), {"group": key[0], "model": key[1], "effort": key[2], "cards": 0, "landed": 0,
                                            "usd": 0, "estimate": 0, "firstTry": 0, "reviews": 0, "open": 0})
        row["cards"] += 1
        if landed(c):
            row["landed"] += 1
            row["firstTry"] += len(run) == 1
            row["reviews"] += sum(r.get("reviews") or 0 for r in run)
        if not truth(g(c, "x", "retried")) and (c.get("result") == "" or c.get("step") == "blocked"):
            row["open"] += 1
        for r in run:
            for step in r["steps"]:
                row["estimate"] += step.get("estimate") is not None
                row["usd"] = None if row["usd"] is None or step.get("usd") is None else row["usd"] + step["usd"]


def picks(s):
    groups = {key: dict(row) for key, row in s.i.get("oldChoices", {}).items()}
    countpicks(groups, s.all0, s.runsOf, s.laterk)
    return [{**row, "usd": r4(row["usd"]) if row["usd"] is not None else None} for _, row in sorted(groups.items())]


def cost(s):
    """The dollars of today, the 7 days, a landed card and each card, the steps with no price and picks."""
    i, st, wk = s.i, steps(s), week(s)
    ok = i["priced"]
    td = [x for x in st if day(x.get("time")) == i["day"]]
    ks = {c.get("card") for c in wk}
    ws = [x for c in s.all0 if c.get("card") in ks for x in each(c.get("runSteps"))]
    fr = [v for v in (g(c, "metrics", "firstReview") for c in wk) if isinstance(v, str)]
    ds = daysteps()
    # todayExact: today's dollars of the steps priced exactly that the daily limits count (dayspent(), views.steps()).
    tokens = None if any(x.get("unread") is not None for x in td) else sum(map(tok, td))
    week_tokens = None if any(x.get("unread") is not None for x in st) else sum(map(tok, st))
    return {"todayTokens": tokens, "weekTokens": week_tokens, "today": priced(td) if ok else None, "todayLeftOut": leftout(td), "todayEstimate": estimated(td),
            "todayExact": priced([x for x in td if x.get("estimate") is None and x.get("step") in ds]) if ok else None, "week": priced(st) if ok else None,
            "weekLeftOut": leftout(st), "weekEstimate": estimated(st),
            "perLanded": None if not wk or not ok else r4(priced(ws) / len(wk)), "perLandedLeftOut": leftout(ws), "perLandedEstimate": estimated(ws),
            "landedAfter": after(wk), "firstGo": share(fr, lambda v: v == "GO"),
            "firstGoCount": sum(1 for v in fr if v == "GO"), "firstGoOf": len(fr), "unpricedSteps": leftout(st),
            "unpriced": [{"card": c.get("card"), "issue": c.get("issue"), "step": x.get("step"), "time": x.get("time"),
                          "why": alt(x.get("unpriced"), "the price table could not be run")}
                         for c in spendrows(s) for x in each(c.get("steps")) if day(x.get("time")) >= i["since"] and x.get("usd") is None],
            "cards": costcards(s), "picks": picks(s)}


def ended(s, f):
    return [c for c in s.all0 if g(c, "x", "endAt") is not None and f(day(c["x"]["endAt"]))]


def lday(t):
    return time.strftime("%Y-%m-%d", time.localtime(t))


def days(s):
    i, out = s.i, []
    for k in range(6, -1, -1):
        dd = lday(i["t0d"] + 43200 - k * 86400)
        t = totals(ended(s, lambda d, dd=dd: d == dd), [], [], i["every"], [], 0, 0)
        pl = t["perLanded"]
        out.append({"day": dd, "landed": t["landed"], "blocked": t["blocked"], "cycleSec": t["cycleSec"]["p50"], "firstReviewPass": t["firstReviewPass"],
                    "perLandedUsd": None if pl is None or pl["leftOut"] > 0 or pl["estimate"] > 0 else pl["usd"]})
    return out


def slots(s):
    i = s.i
    xs = [{**x, "hour": int(time.strftime("%H", time.localtime(fromdate(x.get("time")))))} for x in i["smp"] if day(x.get("time")) == i["day"]]
    return [{"hour": grp[0]["hour"], "slots": r3(add([x.get("slots") for x in grp]) / len(grp)),
             "cap": jmax([x.get("cap") for x in grp if isnum(x.get("cap"))])} for grp in group_by(xs, lambda x: x["hour"])]


def forecast_times(qh, du, uph, nowt):
    lt = time.localtime(math.floor(nowt))
    return {"queueEmptyAt": None if qh is None else todate(math.floor(nowt + qh * 3600)),
            "dayUsdAtMidnight": None if du is None or uph is None else r4(du + uph * (86400 - (lt.tm_hour * 3600 + lt.tm_min * 60 + lt.tm_sec)) / 3600)}


def limitpoints(readings):
    """Parallel cards share the account's meter. A reset starts a new baseline."""
    previous = {}
    points = 0
    for _, account, pct in sorted(readings, key=lambda r: r[0]):
        if account in previous:
            points += max(0, pct - previous[account])
        previous[account] = pct
    return jround(points * 100) / 100


def projection(s, r, nowt, readings):
    i = s.i
    o = g(i["q"], "order")
    qn = len(o) if isinstance(o, list) else None
    cph = r.get("cardsPerHour")
    qh = None if cph is None or qn is None else 0 if qn == 0 else None if cph == 0 else r3(qn / cph)
    st = steps(s)
    du = priced([x for x in st if day(x.get("time")) == i["day"]]) if i["priced"] else None
    uph = r.get("usdPerHour")
    yd = lday(i["t0d"] - 43200)
    return {"queued": qn, "queueEmptyHours": qh, "dayUsd": du, **forecast_times(qh, du, uph, nowt),
            "yesterdayUsd": priced([x for x in st if day(x.get("time")) == yd]) if i["priced"] else None,
            "limitPts24h": limitpoints(readings)}


def splitlines(s, run):
    """splitOutcome's $sl: each card's last split line (of a card with x.split), {card, run, at, result, ids: the
    entry ids it made with their grown ones and every card of each, filed: the issues it filed}, oldest first."""
    sl = []
    for c in s.all0:
        st = ([y.get("time") for y in each(g(c, "x", "log"), True) if y.get("step") == "split" and isinstance(y.get("time"), str)] or [None])[-1]
        sp = g(c, "x", "split")
        if st is None or not isinstance(sp, dict):
            continue
        ids = []
        if isinstance(sp.get("cards"), list) and sp["cards"] != []:
            ids = unique([x for d in splitgrown(sp["cards"], s.grown, s.tid) for x in [d, *cardsof(s.tid, d, [])]])
        filed = [n for n in sp["filed"] if isnum(n) and n > 0] if isinstance(sp.get("filed"), list) else []
        sl.append({"card": c.get("card"), "run": run(c), "at": st, "result": sp.get("result"), "ids": ids, "filed": filed})
    return sort_by(sl, lambda x: x["at"])


def splitindexes(sl):
    bycard, byrun, byid, filed = {}, {}, {}, {}
    # Positions break ties between lines at the same time, including matches through different child keys.
    for i, line in enumerate(sl):
        bycard[line["card"]] = line
        byrun.setdefault(line["run"], []).append((jkey(line["at"]), i))
        for d in line["ids"]:
            byid[jkey(d)] = i
        for n in line["filed"]:
            filed[jkey(n)] = i
    return bycard, byrun, byid, filed


def splitgroups(s):
    """splitOutcome's $gs: each card under the one split verdict in force for it, if that split line is of the 7 days
    (the comment above splitOutcome, lib/snapshot.sh): as a parent, its own split line, else the last of its run (its
    issue, or its entry for a card of no issue) at or before it started; as a child, the last split line that made it (its
    card or entry among the line's ids, or its issue among those the line filed)."""
    sn, ent = s.i["since"], {}
    for e, v in s.tid.items():
        for x in each(g(v, "all")):
            ent[x] = e

    def entof(c):
        return alt(alt(g(c, "x", "entry"), ent.get(c.get("card"))), c.get("card"))

    def run(c):
        return f"#{tostring(c.get('issue'))}" if c.get("issue") != 0 else entof(c)

    sl = splitlines(s, run)
    bycard, byrun, byid, filed = splitindexes(sl)
    gs = []
    for c in s.all0:
        card = c.get("card")
        if isinstance(g(c, "x", "split"), dict):
            mine = bycard.get(card)
        else:
            history = byrun.get(run(c), [])
            end = bisect.bisect_right(history, (jkey(c.get("startedAt")), len(sl)))
            mine = sl[history[end - 1][1]] if end else None
        if mine and day(mine["at"]) >= sn:
            gs.append({"result": mine["result"], "parents": [c], "kids": []})
        made = max(byid.get(jkey(card), -1), byid.get(jkey(entof(c)), -1), filed.get(jkey(c.get("issue")), -1))
        if made >= 0 and day(sl[made]["at"]) >= sn:
            gs.append({"result": sl[made]["result"], "parents": [], "kids": [c]})
    return gs


def resumeroll(cs):
    """resumeroll (jq/metrics.jq): the fix sessions and keep-warm pings of the cards cs, {resume, warm} (the comment there)."""
    fx, ps = [], []
    for c in cs:
        st = [x for x in each(c.get("steps"), True) if isinstance(x, dict) and x.get("step") in ("fix", "warm")]
        for i, x in enumerate(st):
            if x["step"] == "fix":
                fx.append(x)
            else:
                nx = next((y for y in st[i + 1:] if y["step"] == "fix"), {})
                ps.append((x, nx.get("resumedFix") is True))
    w, cold = [x for x in fx if x.get("resumedFix") is True], [x for x in fx if x.get("resumedFix") is not True]
    u, n, pp = [x for x, k in ps if k], [x for x, k in ps if not k], [x for x, _ in ps]
    return {"resume": {"fixes": len(fx), "resumedFix": len(w), "cold": len(cold), "resumeLost": sum(x.get("resumeLost") is True for x in fx),
                       "resumedFixRate": share(fx, lambda x: x.get("resumedFix") is True), "warmUsd": priced(w), "coldUsd": priced(cold),
                       "leftOut": leftout(fx)},
            "warm": {"pings": len(ps), "used": len(u), "unused": len(n), "usedUsd": priced(u), "unusedUsd": priced(n), "leftOut": leftout(pp)}}


def metrics(s):
    """metrics: the totals of today, the 7 days and the 7 before, each day's, the slots by hour, the cards, blockedSpend,
    splitOutcome, resume and warm, the rates and the projection."""
    i, h = s.i, s.h
    nowt = fromdate(h.get("time"))
    dy, sn, pv = i["day"], i["since"], i["prev"]

    def inday(xs, f):
        return [x for x in xs if f(day(x.get("time")))]

    m = {"today": totals(ended(s, lambda d: d == dy), inday(i["smp"], lambda d: d == dy), inday(i["pu"], lambda d: d == dy), i["every"], s.waits,
                         i["t0d"], nowt),
         "week": totals(ended(s, lambda d: d >= sn), inday(i["smp"], lambda d: d >= sn), inday(i["pu"], lambda d: d >= sn), i["every"], s.waits,
                        i["t0w"], nowt),
         "prev": totals(ended(s, lambda d: pv <= d < sn), inday(i["smp"], lambda d: pv <= d < sn), inday(i["pu"], lambda d: pv <= d < sn), i["every"],
                        s.waits, i["t0p"], i["t0w"]),
         "days": days(s), "slots": slots(s),
         "cards": sort_by([metricrow(c)
                           for c in s.all0 if day(alt(g(c, "x", "endAt"), c.get("stepAt"))) >= sn], lambda r: r["at"])[::-1],
         "guardWindows": i.get("guardWindows", []),
         "blockedSpend": blockedspend(ended(s, lambda d: d >= sn), i["bwhy"], i["yes"], i["shuts"]),
         "splitOutcome": splitoutcome(splitgroups(s))}
    # resume and warm: the fixes and keep-warm pings of the cards that ended in the 7 days (resumeroll(), jq/metrics.jq).
    m.update(resumeroll(ended(s, lambda d: d >= sn)))
    cu = alt(g(alt(g(alt(s.ctl, {}), "rules"), {}), "cardusd"), 0)
    m["rates"] = rates(s.all0, s.laterk, i["smp"], i["pu"], i["every"], s.waits, nowt, i["t0w"], i["t0p"], m["week"], m["prev"],
                       cu if cu > 0 else None, asks=i.get("asks", ()))
    h24 = m["rates"]["h24"]
    start = fromdate(h24["buckets"][0]["start"]) if h24.get("buckets") else None
    # The Board needs the individual readings to merge projects that share an account.
    m["limitReadings24h"] = [] if start is None else [
        [at, r.get("account") or "", r["pct"]] for r in i["readings"]
        if not str(r.get("account") or "").startswith("codex:")
        and isnum(r.get("pct")) and (at := iso_epoch(r.get("time"))) is not None and start <= at <= nowt]
    m["projection"] = projection(s, h24, nowt, m["limitReadings24h"])
    return m
