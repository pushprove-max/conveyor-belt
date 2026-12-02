# SPDX-License-Identifier: Apache-2.0
"""The figures by running hour (rates in jq/metrics.jq, the comment above it): h24 and d7, each with prev, and heat.
An hour is a clock hour of local time (TZ, set by the caller)."""
import math
import time

from .jqv import (
    add,
    alt,
    each,
    fromdate,
    fromdate_or,
    g,
    group_by,
    isnum,
    jcmp,
    todate,
    tostring,
    truth,
    unique,
)
from .metrics import inn, landed, origin, r3, r4, share, spread, totals

KIND = {"build": "build", "rebase": "build", "review": "review", "judge": "judge", "seats": "judge", "split": "judge", "fix": "fix", "warm": "fix"}
# The card origins byOrigin lists, in the order of rates() in jq/metrics.jq (cardorigin()'s, lib/cardlanes.sh).
ORIGINS = ("github-issue", "split-slice", "review-followup", "main-red", "release-fix", "other")
STEPSEC = {"slotWait": "slotSec", "build": "buildSec", "review": "reviewSec", "fix": "fixSec", "tests": "testSec", "landing": "landSec",
           "toPush": "pushSec", "queue": "queueSec"}


def hstart(t):
    """hstart: the start of t's local clock hour."""
    t = math.floor(t)
    return t - ((t + time.localtime(t).tm_gmtoff) % 3600)


def lday(t):
    return time.strftime("%Y-%m-%d", time.localtime(t))


def spans(b, e, hp):
    """Each hour a step from b to e ran in, with the share of its seconds in it."""
    if e <= b:
        return [{"h": hstart(e), "f": 1}]
    out, h = [], max(hstart(b), hp)
    while h < e:
        o = min(h + 3600, e) - max(h, b)
        if o > 0:
            out.append({"h": h, "f": o / (e - b)})
        h += 3600
    return out


def ran(s):
    return isinstance(s, dict) and (KIND.get(s.get("step")) is not None or s.get("step") == "test")


def livestep(c, now):
    lv = c.get("live")
    if not (c.get("result") == "" and isinstance(lv, dict) and ran(lv) and lv.get("cli") is None and lv.get("waitFor") is None):
        return None
    ls = alt(g(c, "x", "log"), [])
    la = ls[-1] if ls else None
    if not (isinstance(la, dict) and la.get("step") == "start" and la.get("of") == lv.get("step") and la.get("waitFor") is None):
        return None
    try:
        b = fromdate(lv.get("at"))
    except ValueError:
        return None
    u = None if lv.get("usd") is None and lv.get("usage") is not None else alt(lv.get("usd"), 0)
    return {"e": now, "b": b, "usd": u, "est": False, "k": lv.get("step")}


def steps(cs, now, t0p):
    out = []
    for c in cs:
        for s in each(c.get("steps")):
            if not ran(s):
                continue
            r = alt(s.get("ran"), s.get("sec"))
            sec = (r if isnum(r) else 0) - (s["wait"] if isnum(s.get("wait")) else 0)
            sec = max(0, sec)
            if s.get("step") == "test" and not (sec > 0 and s.get("result") != "skipped"):
                continue
            e = fromdate(s.get("time"))
            out.append({"e": e, "b": e - sec, "usd": s.get("usd"), "est": s.get("usd") is not None and s.get("estimate") is not None, "k": s.get("step"),
                        "o": origin(c), "c": c.get("card")})
        lv = livestep(c, now)
        if lv is not None:
            out.append({**lv, "o": origin(c), "c": c.get("card")})
    return [s for s in out if s["e"] >= t0p]


def bump(tab, h, k, v):
    t = tab.setdefault(h, {"usd": 0, "run": 0, "landed": 0, "leftOut": 0, "estimate": 0})
    t[k] += v
    return t


def table(st, ended, hp):
    """$tab: by hour, the dollars, running steps, landed cards, unpriced and estimated steps and the dollars by kind."""
    tab = {}
    for s in st:
        sp = spans(s["b"], s["e"], hp)
        for i, x in enumerate(sp):
            u = 0 if s["usd"] is None else r4(r4(add([y["f"] for y in sp[:i + 1]]) * s["usd"]) - r4(alt(add([y["f"] for y in sp[:i]]), 0) * s["usd"]))
            t = bump(tab, x["h"], "usd", u)
            t["run"] += 1
            k = KIND.get(s["k"])
            if k is not None and u != 0:
                by = t.setdefault("by", {})
                by[k] = by.get(k, 0) + u
            if s["o"] is not None and u != 0:
                org = t.setdefault("org", {})
                org[s["o"]] = org.get(s["o"], 0) + u
        t = bump(tab, hstart(s["e"]), "leftOut", 1 if s["usd"] is None else 0)
        t["estimate"] += 1 if s["est"] else 0
    for c in ended:
        if landed(c):
            bump(tab, c["_h"], "landed", 1)
    return tab


def fig(hs):
    rh = sum(1 for h in hs if h["running"])
    n, u = alt(add([h["landed"] for h in hs]), 0), alt(add([h["usd"] for h in hs]), 0)
    return {"runningHours": rh, "landed": n, "usd": r4(u), "leftOut": alt(add([h["leftOut"] for h in hs]), 0),
            "estimate": alt(add([h["estimate"] for h in hs]), 0), "cardsPerHour": None if rh == 0 else r3(n / rh),
            "usdPerHour": None if rh == 0 else r4(u / rh), "perLandedUsd": None if n == 0 else r4(u / n)}


def bucket(b, full):
    f = fig(b["hs"])
    if full and f["runningHours"] == 0:
        x = {**f, "cycleSec": None, "firstReviewPass": None, "blockRate": None}
    elif full:
        c = b["cs"]
        x = {**f, "cycleSec": spread([g(y, "metrics", "cycleSec") for y in c if landed(y) and isnum(g(y, "metrics", "cycleSec"))])["p50"],
             "firstReviewPass": share([v for v in (g(y, "metrics", "firstReview") for y in c) if isinstance(v, str)], lambda v: v == "GO"),
             "blockRate": share(c, lambda y: y.get("step") == "blocked")}
    else:
        x = {"runningHours": f["runningHours"], "cardsPerHour": f["cardsPerHour"], "usdPerHour": f["usdPerHour"]}
    return {"start": todate(b["hs"][0]["h"]), **x}


def byorigin(hs, ld, cards, src):
    """byOrigin: each origin with its cards (a line of its record in the window, or dollars in it), landed and blocked
    (of the cards that ended in it, ld those landed) and usd (its part of the window's hours); src (steps, every card,
    now)."""
    st, cs, now = src
    ws = hs[0]["h"] if hs else now
    spent = {tostring(x["c"]) for x in st if x["e"] >= ws and x["usd"] != 0}
    into = [origin(c) for c in cs if tostring(c.get("card")) in spent
            or any(alt(fromdate_or(y.get("time")), 0) >= ws for y in each(g(c, "x", "log"), True))]
    return {o: {"cards": into.count(o), "landed": sum(origin(c) == o for c in ld),
                "blocked": sum(c.get("step") == "blocked" and origin(c) == o for c in cards),
                "usd": r4(alt(add([alt(h["org"].get(o), 0) for h in hs]), 0))} for o in ORIGINS}


def window(n, hs, bk, cards, tot, full, src=None):
    ld, f = [c for c in cards if landed(c)], fig(hs)
    by = {}
    for k in ("build", "review", "judge", "fix"):
        u = alt(add([alt(h["by"].get(k), 0) for h in hs]), 0)
        by[k] = {"usd": r4(u), "perLandedUsd": None if f["landed"] == 0 else r4(u / f["landed"])}
    out = {"hours": n, **f, "totals": tot, "byStep": by,
           "landedAfter": {"1": sum(c.get("reviews") == 1 for c in ld), "2": sum(c.get("reviews") == 2 for c in ld),
                           "3": sum(c.get("reviews") == 3 for c in ld), "more": sum(jcmp(c.get("reviews"), 3) > 0 for c in ld)},
           "buckets": [bucket(b, full) for b in bk]}
    if full:
        out["stepSec"] = {k: spread([g(c, "metrics", v) for c in ld if isnum(g(c, "metrics", v))]) for k, v in STEPSEC.items()}
        out["byOrigin"] = byorigin(hs, ld, cards, src)
    return out


def costly(cs, laterk, c0, c1):
    """The 5 cards with the most dollars among those with a step that ended from c0 to c1."""
    xs = [c for c in cs if not truth(laterk.get(str(c.get("card"))))
          and any(c0 <= fromdate(s.get("time")) < c1 for s in each(alt(c.get("runSteps"), c.get("steps"))))]
    xs = sorted(xs, key=lambda c: -alt(g(c, "metrics", "usdKnown"), 0))[:5]
    out = []
    for c in xs:
        rv = [s for s in each(alt(c.get("runSteps"), c.get("steps"))) if s.get("step") == "review"]
        m = c.get("metrics") or {}
        out.append({"card": c.get("card"), "issue": c.get("issue"), "title": c.get("title"),
                    "state": "retried" if truth(g(c, "x", "retried")) else "on the belt" if c.get("result") == "" else c.get("step"),
                    "verdict": alt(rv[-1].get("result"), None) if rv else None, "round": c.get("reviews"),
                    "reviews": alt(c.get("runReviews"), c.get("reviews")), "fixes": alt(c.get("runFixes"), m.get("fixes")),
                    "rebuilds": m.get("rebuilds"), "runs": m.get("runs"), "usdKnown": m.get("usdKnown"), "notPriced": m.get("unpriced"),
                    "estimate": m.get("estimate")})
    return out


def hours(tab, hp, h0):
    out = []
    for h in range(hp, h0 + 1, 3600):
        t = tab.get(h) or {}
        out.append({"h": h, "day": lday(h), "hour": int(time.strftime("%H", time.localtime(h))), "usd": alt(t.get("usd"), 0),
                    "running": alt(t.get("run"), 0) + alt(t.get("landed"), 0) > 0, "landed": alt(t.get("landed"), 0),
                    "leftOut": alt(t.get("leftOut"), 0), "estimate": alt(t.get("estimate"), 0), "by": alt(t.get("by"), {}),
                    "org": alt(t.get("org"), {})})
    return out


def hourly(hs, cards):
    return [{"hs": [x], "cs": [c for c in cards if c["_h"] == x["h"]]} for x in hs]


def daily(hs, cards):
    return [{"hs": d, "cs": [c for c in cards if c["_d"] == d[0]["day"]]} for d in group_by(hs, lambda h: h["day"])]


def rates(cs, laterk, smp, pu, every, waits, now, t0w, t0p, week, prevw, cardusd):
    """rates($cs; $laterk; $smp; $pu; $every; $waits; $now; $t0w; $t0p; $week; $prevw; $cardusd)."""
    h0, hp = hstart(now), hstart(t0p)
    ended = []
    for c in cs:
        if g(c, "x", "endAt") is not None:
            e = fromdate(c["x"]["endAt"])
            if e >= t0p:
                ended.append({**c, "_h": hstart(e), "_d": lday(e)})
    st = steps(cs, now, t0p)
    hrs = hours(table(st, ended, hp), hp, h0)
    c24 = h0 - 82800
    hs24, hp24 = [h for h in hrs if h["h"] >= c24], [h for h in hrs if c24 - 86400 <= h["h"] < c24]
    e24, ep24 = [c for c in ended if c["_h"] >= c24], [c for c in ended if c24 - 86400 <= c["_h"] < c24]
    hs7, hp7 = [h for h in hrs if h["h"] >= t0w], [h for h in hrs if h["h"] < t0w]
    e7, ep7 = [c for c in ended if c["_h"] >= t0w], [c for c in ended if c["_h"] < t0w]
    hm = {f"{x[0]['day']} {x[0]['hour']}": {"landed": add([h["landed"] for h in x]), "running": any(h["running"] for h in x)}
          for x in group_by(hs7, lambda h: f"{h['day']} {h['hour']}")}
    t24 = totals(e24, inn(smp, c24, now + 1), inn(pu, c24, now + 1), every, waits, c24, now)
    tp24 = totals(ep24, inn(smp, c24 - 86400, c24), inn(pu, c24 - 86400, c24), every, waits, c24 - 86400, c24)
    return {"h24": {**window(24, hs24, hourly(hs24, e24), e24, t24, True, (st, cs, now)), "costly": costly(cs, laterk, c24, now + 1), "cardUsdLimit": cardusd,
                    "prev": window(24, hp24, hourly(hp24, ep24), ep24, tp24, False)},
            "d7": {**window(168, hs7, daily(hs7, e7), e7, week, True, (st, cs, now)), "costly": costly(cs, laterk, t0w, now + 1), "cardUsdLimit": cardusd,
                   "prev": window(168, hp7, daily(hp7, ep7), ep7, prevw, False)},
            "heat": [{"day": d, "hour": hr, "landed": None if hm.get(f"{d} {hr}") is None else hm[f"{d} {hr}"]["landed"],
                      "running": None if hm.get(f"{d} {hr}") is None else hm[f"{d} {hr}"]["running"]}
                     for d in unique([h["day"] for h in hs7]) for hr in range(24)]}
