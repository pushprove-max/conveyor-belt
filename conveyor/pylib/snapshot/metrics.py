# SPDX-License-Identifier: Apache-2.0
"""A card's measurements and a window's totals (jq/metrics.jq: cardm, totals, blockedspend, splitoutcome and their
helpers), and each card with its metrics and the sums of its issue's runs, with the stretches waiting on the owner.
Each function has the name of the jq it stands for."""
import bisect
import math
from datetime import datetime

from .jqv import (
    JqError,
    add,
    alt,
    each,
    fromdate,
    fromdate_or,
    g,
    group_by,
    isnum,
    jadd,
    jcmp,
    jmax,
    jmin,
    jround,
    max_by,
    sort_by,
    startswith,
    test,
    todate,
    tostring,
    truth,
    unique,
)


def r3(x):
    return None if x is None else jround(x * 1000) / 1000


def r4(x):
    return jround(x * 10000) / 10000


def med(xs):
    s = sort_by(xs, lambda v: v)
    if not s:
        return None
    return (s[(len(s) - 1) // 2] + s[len(s) // 2]) / 2


def spread(xs):
    s = sort_by(xs, lambda v: v)
    if not s:
        return {"p50": None, "p90": None}
    return {"p50": jround(med(s)), "p90": jround(s[max(math.ceil(len(s) * 0.9) - 1, 0)])}


def share(xs, f):
    return None if not xs else r3(sum(1 for x in xs if f(x)) / len(xs))


def pos(a, x):
    return bisect.bisect_left(a, x)


def ownverdict(v, accepted):
    if v == "NO-GO" and isnum(accepted):
        return "GO" if accepted == 0 else "NO-GO"
    return v


def splitroot(c):
    if c.get("step") != "closed":
        return False
    ls = [y for y in (g(c, "x", "log") or []) if g(y, "step") != "closed"]
    return bool(ls) and ls[-1].get("step") == "split" and ls[-1].get("result") == "split"


def landed(c):
    """A card that landed or ended closed as done: not one blocked or shut (blockedAt), a split's root, nor a split
    part the owner dropped as moved out (movedOut, rowsio.withlive()): it did not land."""
    return c.get("step") in ("landed", "closed") and g(c, "x", "blockedAt") is None and not splitroot(c) and c.get("movedOut") is not True


def origin(c):
    """origin: where a card row came from, the origin its picked line names, else (a line from before origin) main-red
    or split-slice by its name, else other."""
    n = g(c, "name")
    n = n if isinstance(n, str) else ""
    return alt(g(c, "x", "origin"), "main-red" if n.startswith("Main is red (") else "split-slice" if n.startswith("Split part of #") else "other")


def blockclass(r, yes, tail, cls):
    if isinstance(cls, str):
        return cls
    if not isinstance(r, str):
        raise JqError("startswith() requires string inputs")
    tests = [(lambda: r.startswith(yes), "visible change"),
             (lambda: test(r, "prompt is too long", "i") or test(tail, "prompt is too long", "i"), "prompt too long"),
             (lambda: test(r, "exit 124[^0-9]"), "timeout"), (lambda: "changed tests" in r, "tests failed"),
             (lambda: "conflict" in r, "conflict"), (lambda: test(r, "no change|changed nothing"), "no change"),
             (lambda: r.startswith("lint:"), "lint"), (lambda: test(r, "^(worktree|brief):"), "setup"),
             (lambda: r.startswith("a product check failed"), "product check"),
             (lambda: test(r, "the engine could not", "i"), "engine error"),
             (lambda: test(r, "^(build|fix|rebase|review [0-9]+|review of)[: ]|session failed|review failed|without one clear verdict"),
              "session failed")]
    return next((k for t, k in tests if t()), "other")


BLOCKCATS = ("owner-shut", "askfile", "cli-crash", "timeout", "no-change", "process-gone", "other")
SPLITS = ("split", "kept")


def blockcat(b, why, yes):
    """blockcat($why; $yes): the category of blockedSpend a block b ({reason, class, tail, failed}) counts under."""
    r, t = alt(b.get("reason"), ""), alt(b.get("tail"), "")
    if startswith(r, why["ownshut"]):
        return "owner-shut"
    if any(x in r for x in why["gone"]):
        return "process-gone"
    if any(x in r for x in why["asks"]):
        return "askfile"
    if why["stall"] in r:
        return "timeout"
    k = blockclass(r, yes, t, b.get("class"))
    if k in ("session failed", "api error"):
        return "cli-crash" if b.get("failed") is not None else "other"
    return {"timeout": "timeout", "stall": "timeout", "no change": "no-change"}.get(k, "other")


def spendof(cs):
    """spendof: how many card rows, their priced dollars and their steps with no price (a later run's own: thisRun)."""
    ms = [alt(g(c, "metrics", "thisRun"), c.get("metrics")) for c in cs]
    return {"cards": len(ms), "usd": r4(alt(add([alt(g(m, "usdKnown"), 0) for m in ms]), 0)),
            "leftOut": alt(add([alt(g(m, "unpriced"), 0) for m in ms]), 0)}


def blockedspend(cs, why, yes, shuts):
    """blockedspend($cs; $why; $yes; $shuts): the cards of cs that ended blocked or shut, by blockcat(), each category
    split into blocked and retried."""
    b = []
    for c in cs:
        r = alt(c.get("reason"), "")
        if not (c.get("step") == "blocked" or (c.get("step") == "closed" and any(startswith(r, s) for s in shuts))):
            continue
        bl = ([y for y in each(g(c, "x", "log"), True) if y.get("step") == "blocked"] or [None])[-1]
        src = {"reason": r} if c.get("step") == "closed" and startswith(r, why["ownshut"]) else alt(bl, {})
        b.append((blockcat(src, why, yes), c))
    return {k: {"blocked": spendof([c for x, c in b if x == k and not truth(g(c, "x", "retried"))]),
                "retried": spendof([c for x, c in b if x == k and truth(g(c, "x", "retried"))])} for k in BLOCKCATS}


def splitoutcome(gs):
    """splitoutcome($gs): the cards of gs ({result, parents, kids}) by result: the parents, their slice cards and the
    spend of each and both."""
    out = {}
    for v in SPLITS:
        gr = [x for x in gs if x.get("result") == v]
        pp, ks = spendof([c for x in gr for c in x["parents"]]), spendof([c for x in gr for c in x["kids"]])
        out[v] = {"cards": pp["cards"], "children": ks["cards"], "parentUsd": pp["usd"], "childUsd": ks["usd"],
                  "usd": r4(pp["usd"] + ks["usd"]), "leftOut": pp["leftOut"] + ks["leftOut"]}
    return out


def nsum(xs):
    xs = [x for x in xs if isnum(x)]
    return None if not xs else sum(xs[1:], xs[0])


def secs(log, k):
    return nsum([y.get("took") for y in log if y.get("step") == k or y.get("failed") == k])


def waitmax(c, before, now):
    out = []
    b = max_by(before, lambda x: x.get("end"))
    if b is not None:
        to = b.get("to") if b.get("to") is not None and b.get("to") is not False else c.get("startedAt")
        out.append(fromdate(jmin([to, c.get("startedAt")])) - fromdate(b.get("end")))
    if c.get("step") == "blocked" and not truth(g(c, "x", "retried")):
        out.append(now - fromdate(g(c, "x", "endAt")))
    if g(c, "x", "blockedAt") is not None:
        out.append(fromdate(g(c, "x", "endAt")) - fromdate(g(c, "x", "blockedAt")))
    return None if not out else sum(out[1:], out[0])


def timeline(s):
    t = {"step": s.get("step"), "result": s.get("result"), "time": s.get("time"),
         "sec": s["ran"] if s.get("ran") not in (None, False) else s.get("sec"),
         "tokens": None if s.get("unread") is not None else own_tokens(s),
         "usd": s.get("usd"), "model": s["pricedAs"] if s.get("pricedAs") not in (None, False) else s.get("model"),
         "effort": s.get("effort"), "counts": s.get("counts"), "tests": s.get("tests"), "stats": s.get("stats"),
         "unpriced": s.get("unpriced") if s.get("unpriced") not in (None, False) else None}
    if s.get("override") is True:
        t["override"] = True
    if s.get("usd") is not None and s.get("estimate") is not None:
        t["estimate"] = s["estimate"]
    u = s.get("usage")
    if s.get("step") == "review" and isinstance(u, dict):
        w, w1 = (u.get("write") if isnum(u.get("write")) else 0), (u.get("write1h") if isnum(u.get("write1h")) else 0)
        if w + w1 > 0:
            t["writes"] = {"model": s.get("model"), "write": w, "write1h": w1}
    if s.get("judgeWrites"):
        t["judgeWrites"] = s["judgeWrites"]
    if s.get("route"):
        t["route"] = s["route"]
    if isinstance(s.get("account"), str) and s["account"]:
        t["account"] = s["account"]
    if isinstance(s.get("attemptAccounts"), list) and len(s["attemptAccounts"]) > 1:
        t["attemptAccounts"] = s["attemptAccounts"]
        if isinstance(s.get("attemptReasons"), list) and s["attemptReasons"]:
            t["attemptReasons"] = s["attemptReasons"]
    return t


class Samples:
    """The samples as cardm reads them: their times ($st), those of the full ones ($sf) and their wait causes ($sw)."""

    def __init__(self, smp, every):
        self.st = [fromdate(s.get("time")) for s in smp]
        self.sf = [fromdate(s.get("time")) for s in smp if isnum(s.get("cap")) and jcmp(s.get("slots"), s["cap"]) >= 0]
        self.sw = {}
        for s in smp:
            if isinstance(s.get("wait"), dict):
                t = fromdate(s.get("time"))
                for k, v in s["wait"].items():
                    if isinstance(v, str):
                        self.sw.setdefault(k, []).append({"t": t, "why": v})
        self.every = every


def cardm(c, now, blocks, sm, yes):
    """cardm: the card's measurements."""
    log = g(c, "x", "log") or []
    p = log[0] if log else {}
    rv = [s for s in c.get("steps") or [] if s.get("step") == "review" and s.get("result") not in ("fail", "stopped")]
    before = [b for b in blocks if b.get("issue") == c.get("issue") and jcmp(b.get("end"), c.get("startedAt")) <= 0]
    cr = fromdate_or(p.get("created")) if isinstance(p, dict) else None
    pk = fromdate(c.get("startedAt"))
    lim = g(c, "x", "limit") or {"before": None, "after": None}
    ev = sm.every
    slot = None
    if cr is not None and cr <= pk and pos(sm.st, pk + 0.5) - pos(sm.st, cr - 0.5) != 0:
        slot = (pos(sm.sf, pk + 0.5) - pos(sm.sf, cr - 0.5)) * ev
    why = None
    if cr is not None and cr <= pk:
        ws = [w for w in sm.sw.get(tostring(c.get("issue")), []) if cr <= w["t"] <= pk]
        why = {v[0]["why"]: len(v) * ev for v in group_by(ws, lambda w: w["why"])}
    bl, sr = g(c, "x", "blockedAt") is None, splitroot(c)
    ld = [y.get("took") for y in log if bl and not sr and y.get("step") in ("landed", "closed") and isnum(y.get("took"))]
    land = None if not ld else ld[0] + (nsum([y.get("took") for y in log if y.get("step") == "start" and y.get("of") == "rebase"]) or 0)
    pu = next((y for y in log if y.get("step") == "pushed"), None)
    la = next((y for y in log if y.get("step") == "landed"), None)
    jl = [y for y in log if y.get("step") == "review" and y.get("result") not in ("fail", "stopped")]
    jd = jl[0].get("judge") if jl else None
    end = g(c, "x", "endAt")
    m = {"queueSec": None if cr is None else pk - cr, "slotSec": slot, "waitWhy": why,
         "buildSec": secs(log, "build"), "reviewSec": secs(log, "review"), "fixSec": secs(log, "fix"), "testSec": secs(log, "test"),
         "rebuildSec": secs(log, "rebase"), "landSec": land,
         "pushSec": fromdate(pu["time"]) - fromdate(la["time"]) if pu is not None and la is not None else None,
         "waitMaxSec": waitmax(c, before, now),
         "leadSec": fromdate(end) - cr if landed(c) and cr is not None else None,
         "cycleSec": fromdate(end) - pk if landed(c) else None,
         "runSec": max((now if end is None else fromdate(end)) - pk, 0),
         "fixes": sum(y.get("step") == "fix" for y in log), "testRuns": sum(y.get("step") == "test" and y.get("result") != "skipped" for y in log),
         "reviews": len(rv), "firstReview": rv[0].get("result") if rv and rv[0].get("result") is not None else None}
    m["firstReviewOwn"] = ownverdict(m["firstReview"], jd.get("accepted") if isinstance(jd, dict) and jd.get("ran") is True else None)
    m.update(rest(c, log, rv, before, lim, yes))
    return m


def rest(c, log, rv, before, lim, yes):
    fd = None
    if rv and all(s.get("counts") is not None for s in rv):
        fd = {"P0": 0, "P1": 0, "P2": 0, "P3": 0}
        for s in rv:
            fd = {k: jadd(v, (s["counts"] or {}).get(k)) for k, v in fd.items()}
    bc = None
    if c.get("step") == "blocked":
        bs = [y for y in log if y.get("step") == "blocked"]
        bc = blockclass(c.get("reason"), yes, c.get("tail") or "", bs[-1].get("class") if bs else None)
    bm = [y.get("brokeMain") for y in log if y.get("step") == "test" and isinstance(y.get("brokeMain"), str)]
    fu = g(c, "x", "followups")
    used = None
    if lim.get("before") is not None and lim.get("after") is not None and jcmp(lim["after"], lim["before"]) >= 0:
        used = jround((lim["after"] - lim["before"]) * 100) / 100
    st = c.get("steps") or []
    count = None if any(s.get("unread") is not None for s in st) else sum(map(tok, st))
    return {"findings": fd, "rebuilds": sum(y.get("step") == "rebase" for y in log), "retries": len(before), "blockClass": bc,
            "brokeMain": bm[-1] if bm else None, "depth": g(c, "x", "depth"),
            "followups": len(fu) if isinstance(fu, (list, str, dict)) else 0 if fu is None else abs(fu), "diff": g(c, "x", "diff"),
            "limit": {**lim, "used": used}, "usd": c.get("usd"), "tokens": count, "unpriced": sum(s.get("usd") is None for s in st),
            "usdKnown": r4(sum(s["usd"] for s in st if isnum(s.get("usd"))) or 0), "estimate": any(s.get("estimate") is not None for s in st),
            "timeline": [timeline(s) for s in st]}


def runsum(xs):
    """runsum: null when one is null, else their add."""
    return None if any(x is None for x in xs) else add(xs)


OWN = ("usd", "tokens", "unpriced", "usdKnown", "estimate", "buildSec", "reviewSec", "fixSec", "testSec", "rebuildSec", "landSec", "runSec",
       "reviews", "fixes", "testRuns")
SECS = ("buildSec", "reviewSec", "fixSec", "testSec", "rebuildSec", "landSec", "runSec")


def runsof(al):
    """$runsOf: each card of an issue (not 0) with the runs of its issue up to it, a landing starting a new run."""
    out = {}
    for grp in group_by([c for c in al if c.get("issue") != 0], lambda c: c.get("issue")):
        run = []
        for k in sort_by(grp, lambda c: [c.get("startedAt"), c.get("card")]):
            run = [*run, k]
            out[k.get("card")] = run
            if landed(k):
                run = []
    return out


def sums(c, r):
    c = {**c, "runSteps": [s for x in r for s in each(x.get("steps"))], "runReviews": add([x.get("reviews") for x in r]),
         "runFixes": add([g(x, "metrics", "fixes") for x in r])}
    m = dict(c["metrics"])
    if len(r) < 2:
        m["runs"] = 1
        c["metrics"] = m
        return c
    u = runsum([x.get("usd") for x in r])
    c["usd"] = None if u is None else r4(u)
    c["x"] = {**(c.get("x") or {}), "tokens": {"claude": add([alt(g(x, "x", "tokens", "claude"), 0) for x in r]),
                                               "codex": add([alt(g(x, "x", "tokens", "codex"), 0) for x in r])}}
    m.update(runs=len(r), thisRun={k: m.get(k) for k in OWN}, usd=c["usd"], tokens=runsum([g(x, "metrics", "tokens") for x in r]),
             unpriced=add([g(x, "metrics", "unpriced") for x in r]), usdKnown=r4(add([alt(g(x, "metrics", "usdKnown"), 0) for x in r])),
             estimate=any(g(x, "metrics", "estimate") is True for x in r))
    for k in SECS:
        m[k] = nsum([g(x, "metrics", k) for x in r])
    m.update(reviews=add([g(x, "metrics", "reviews") for x in r]), fixes=c["runFixes"], testRuns=add([g(x, "metrics", "testRuns") for x in r]))
    c["metrics"] = m
    return c


def cardruns(cs, now, smp, every, yes, *, live=False):
    """CARDRUNS: (each card with its metrics and its runs' sums, the stretches waiting on the owner: those of a blocked
    card to its issue's next pick, then those of a card blocked before its issue closed)."""
    each = cardruns_each(cs, now, smp, every, yes, live=live)
    return [c for c, _, _ in each], [w for _, w1, _ in each for w in w1] + [w for _, _, w2 in each for w in w2]


def run_inputs(cs):
    blocks = []
    for c in cs:
        if g(c, "x", "blockedAt") is not None:
            blocks.append({"issue": c.get("issue"), "end": c["x"]["blockedAt"], "to": c["x"].get("endAt")})
        elif c.get("step") == "blocked":
            blocks.append({"issue": c.get("issue"), "end": g(c, "x", "endAt"), "to": g(c, "x", "retriedAt")})
    picks = sorted((fromdate(c.get("startedAt")), i, c) for i, c in enumerate(cs))
    return picks, blocks


def next_pick(c, picks, e):
    for i in range(bisect.bisect_left(picks, (e,)), len(picks)):
        at, _, other = picks[i]
        if other.get("issue") == c.get("issue") and other.get("card") != c.get("card"):
            return at
    return None


def cardruns_each(cs, now, smp, every, yes, *, live=False):
    """cardruns() card by card: (the card, its waits to its issue's next pick, its waits to its issue's close)."""
    picks, blocks = run_inputs(cs)
    sm = Samples(smp, every)
    al = [{**c, "metrics": cardm(c, now, blocks, sm, yes)} for c in cs]
    ro = runsof(al)
    out = []
    for c in al:
        c = sums(c, ro.get(c.get("card")) or [c])
        w1, w2 = [], []
        out.append((c, w1, w2))
        if c.get("step") == "blocked":
            e = fromdate(g(c, "x", "endAt"))
            nx = next_pick(c, picks, e)
            if g(c, "x", "retriedAt") is not None:
                w1.append({"from": e, "to": fromdate(c["x"]["retriedAt"])})
            elif nx is not None:
                w1.append({"from": e, "to": nx})
            elif not truth(g(c, "x", "retried")):
                # A reused live window clips ongoing waits at the read time.
                w1.append({"from": e, "to": float("inf") if live else now})
        if g(c, "x", "blockedAt") is not None:
            w2.append({"from": fromdate(c["x"]["blockedAt"]), "to": fromdate(c["x"]["endAt"])})
    return out


def own_tokens(s):
    return (g(s, "tokens", "claude") or 0) + (g(s, "tokens", "codex") or 0)


def safety_tokens(part):
    u = part["usage"]
    return u["input"] + u["write"] + u["output"]


def check_tokens(s):
    return sum(map(safety_tokens, g(s, "stats", "approvals", "parts") or []))


def tok(s):
    return own_tokens(s) + check_tokens(s)


def inn(xs, a, b):
    return [x for x in xs if a <= fromdate(x.get("time")) < b]


def perlanded(ld):
    if not ld:
        return None
    n, ls = len(ld), [s for c in ld for s in each(alt(c.get("runSteps"), c.get("steps")))]
    by = []
    for s in ls:
        if s.get("step") == "test":
            continue
        e, u = s.get("usd") is not None and s.get("estimate") is not None, s.get("unread") is not None
        if isinstance(s.get("pricedBy"), dict):
            by += [{"m": k, "k": s.get("step"), "usd": g(v, "usd"), "tokens": None if u else g(v, "tokens"), "e": e} for k, v in s["pricedBy"].items()]
        else:
            m = alt(alt(s.get("pricedAs"), s.get("model")), "no model")
            by.append({"m": m, "k": s.get("step"), "usd": None, "tokens": None if u else own_tokens(s), "e": False})
        for p in g(s, "stats", "approvals", "parts") or []:
            by.append({"m": p["model"], "k": "Safety checks", "usd": p.get("usd"), "tokens": safety_tokens(p),
                       "checks": p["checks"], "e": False})
    return {"usd": r4((sum(s["usd"] for s in ls if isnum(s.get("usd"))) or 0) / n), "leftOut": sum(s.get("usd") is None for s in ls),
            "estimate": sum(s.get("usd") is not None and s.get("estimate") is not None for s in ls),
            "tokens": jround((sum(tok(s) for s in ls if s.get("unread") is None) or 0) / n),
            "tokensLeftOut": sum(s.get("unread") is not None for s in ls),
            "byModel": {k: {"usd": None if all("checks" in x and x["usd"] is None for x in v) else r4((sum(x["usd"] for x in v if isnum(x["usd"])) or 0) / n),
                            **({"checks": r4(sum(x.get("checks", 0) for x in v) / n)} if any("checks" in x for x in v) else {}),
                            "leftOut": sum(x["usd"] is None for x in v),
                            "estimate": sum(1 for x in v if x["e"]), "tokens": jround((sum(x["tokens"] for x in v if isnum(x["tokens"])) or 0) / n),
                            "tokensLeftOut": sum(x["tokens"] is None for x in v), "steps": unique([x["k"] for x in v])}
                        for k, v in ((v[0]["m"], v) for v in group_by(by, lambda x: x["m"]))}}


def guardresets(readings, transitions):
    resets = []
    for r in readings + transitions:
        raw = r.get("resetsAt" if r.get("window") == "five_hour" else "fiveHourResetsAt")
        if not isinstance(raw, str):
            continue
        try:
            dt = datetime.fromisoformat(raw)
        except ValueError:
            continue
        if dt.tzinfo is not None:
            resets.append((int(dt.timestamp()), r))

    return sorted(resets, key=lambda pair: pair[0], reverse=True)


def guardpeaks(resets):
    windows, latest = [], {}
    for end, r in resets:
        account = r.get("account") or ""
        if not isinstance(account, str):
            continue
        if account not in latest or latest[account]["end"] - end > 120:
            if len(windows) == 20:
                continue
            row = {"account": account, "resetsAt": todate(end), "peakFiveHourPct": None, "peakWeeklyPct": None,
                   "guardSec": 0, "holds": 0, "warmPings": 0, "warmCold": 0}
            row["end"] = end
            latest[account] = row
            windows.append(row)
        row = latest[account]
        # A ping at the first reading can precede the start implied by a later, jittered reset.
        row["start"] = end - 5 * 3600
        if r.get("window") == "five_hour":
            continue
        for key, field in (("fiveHourPct", "peakFiveHourPct"), ("pct", "peakWeeklyPct")):
            value = r.get(key)
            if isnum(value) and (row[field] is None or value > row[field]):
                row[field] = value
    return windows


def guardwaits(find, transitions, samples, every):
    """Attribute sampled waits to the binding account, never the elapsed gap between samples."""
    changes = [r for r in transitions if r.get("event") in ("hold", "change", "clear") and fromdate_or(r.get("time")) is not None]
    changes.sort(key=lambda r: r["time"])
    times = [fromdate(r["time"]) for r in changes]
    for t, r in zip(times, changes):
        if r["event"] == "hold" and (w := find(r.get("account", ""), t)):
            w["holds"] += 1
    for s in samples:
        wait = s.get("wait")
        if s.get("state") != "paused by guard" and not (isinstance(wait, dict) and "guard" in wait.values()):
            continue
        t = fromdate(s["time"])
        idx = bisect.bisect_right(times, t) - 1
        binding = changes[idx] if idx >= 0 and changes[idx]["event"] != "clear" else {}
        if w := find(binding.get("account", ""), t):
            w["guardSec"] += every


def guardwindows(readings, samples, transitions, lines, every):
    windows = guardpeaks(guardresets(readings, transitions))
    if not windows:
        return []

    def find(account, t):
        return next((w for w in windows if w["start"] <= t < w["end"] and w["account"] == account), None)

    guardwaits(find, transitions, samples, every)
    accounts = {r["card"]: r.get("account") for r in lines if r.get("step") == "worktree" and isinstance(r.get("card"), str)}
    for r in lines:
        if r.get("step") != "warm":
            continue
        t = fromdate_or(r.get("pingedAt") or r.get("time"))
        account = r.get("account") or accounts.get(r.get("card")) or ""
        if t is not None and (w := find(account, t)):
            w["warmPings"] += 1
            if "cache had gone cold" in str(r.get("reason")):
                w["warmCold"] += 1
    for w in windows:
        del w["start"], w["end"]
    return windows


def loop(smp, every):
    if not smp:
        return None
    ut = [s["slots"] / s["cap"] for s in smp if isnum(s.get("cap")) and s["cap"] > 0]
    idle = [s for s in smp if s.get("slots") == 0 and isnum(s.get("queued"))]
    return {"samples": len(smp), "utilisation": None if not ut else r3(sum(ut) / len(ut)), "slotsMax": jmax([s.get("slots") for s in smp]),
            "idleSec": None if not idle else sum(1 for s in idle if s["queued"] > 0) * every,
            "idleUnreadSec": sum(1 for s in smp if s.get("slots") == 0 and not isnum(s.get("queued"))) * every,
            "heldSec": sum(1 for s in smp if s.get("state") != "running" and isnum(s.get("cap")) and jcmp(s.get("slots"), s["cap"]) < 0) * every}


def waitseconds(waits, t0, t1):
    return alt(add([min(w["to"], t1) - max(w["from"], t0) for w in waits if min(w["to"], t1) > max(w["from"], t0)]), 0)


def totals(cs, smp, pu, every, waits, t0, t1):
    """totals: the figures of the cards that ended in a window, with its samples and pushes."""
    ld, bk = [c for c in cs if landed(c)], [c for c in cs if c.get("step") == "blocked"]
    tl = [y for c in cs for y in each(g(c, "x", "log")) if y.get("step") == "test"]
    v = [g(x, "verdict") for y in tl for x in each(y.get("verdicts"), True)]
    fs = [add(list(c["metrics"]["findings"].values())) for c in cs if isinstance(g(c, "metrics", "findings"), dict)]
    ok = [y for y in pu if y.get("step") == "pushed"]
    fr = [x for x in (g(c, "metrics", "firstReviewOwn") for c in cs) if isinstance(x, str)]
    return {"cards": len(cs), "landed": len(ld), "blocked": len(bk),
            "leadSec": spread([g(c, "metrics", "leadSec") for c in ld if isnum(g(c, "metrics", "leadSec"))]),
            "cycleSec": spread([g(c, "metrics", "cycleSec") for c in ld if isnum(g(c, "metrics", "cycleSec"))]),
            # The share of first reviews passed, and its counts whole: a reader over many projects adds the counts.
            "firstReviewPass": share(fr, lambda x: x == "GO"), "firstReviewGo": fr.count("GO"), "firstReviewOf": len(fr),
            "findingsPerCard": None if not fs else r3(add(fs) / len(fs)),
            "followupRate": share(ld, lambda c: jcmp(g(c, "metrics", "followups"), 0) > 0), "blockRate": share(cs, lambda c: c.get("step") == "blocked"),
            "blocks": {x[0]["metrics"]["blockClass"]: len(x) for x in group_by(bk, lambda c: g(c, "metrics", "blockClass"))},
            "rebuildRate": share(cs, lambda c: jcmp(g(c, "metrics", "rebuilds"), 0) > 0),
            "testFailures": {"card": v.count("card"), "main": v.count("main"), "slow": v.count("slow"), "flaky": v.count("flaky"),
                             "mainSec": alt(add([y.get("mainSec") for c in cs for y in each(g(c, "x", "log")) if isnum(y.get("mainSec"))]), 0)},
            "perLanded": perlanded(ld),
            "waitMaxSec": waitseconds(waits, t0, t1),
            "limitPerCard": med([u for u in (g(c, "metrics", "limit", "used") for c in cs) if isnum(u)]),
            "loop": loop(smp, every),
            "pushes": {"ok": len(unique([alt(y.get("head"), y.get("time")) for y in ok])), "failed": sum(y.get("step") == "push" and y.get("result") != "stopped" for y in pu),
                       "sec": spread([x[0]["sec"] for x in group_by(ok, lambda y: alt(y.get("head"), y.get("time"))) if isnum(x[0].get("sec"))]),
                       "failSec": spread([y.get("sec") for y in pu if y.get("step") == "push" and y.get("result") != "stopped" and isnum(y.get("sec"))])},
            "host": None if not smp else {"loadMax": jmax([s.get("load") for s in smp if isnum(s.get("load"))]),
                                          "memUsedMaxKb": jmax([s.get("memUsedKb") for s in smp if isnum(s.get("memUsedKb"))]),
                                          "diskFreeMinKb": jmin([s.get("diskFreeKb") for s in smp if isnum(s.get("diskFreeKb"))])}}
