# SPDX-License-Identifier: Apache-2.0
"""Historical panel builders for the Board (landed, declined, cost, metrics) and shared helpers.
"""
from __future__ import annotations

import calendar
import math
import socket
import time

from .heals import healof
from .jqv import (
    JqError,
    add,
    capture,
    each,
    fromdate,
    fromdate_or,
    g,
    group_by,
    isnum,
    iso_epoch,
    jcmp,
    jround,
    jtype,
    r4,
    sort_by,
)
from .snapcost import limitpoints
from .timerates import hstart


def _landed_sum(obj):
    """jq's `.landedAfter | add` on an object: sum of values, None for empty object."""
    if not isinstance(obj, dict):
        raise JqError(f"cannot iterate over {jtype(obj)}")
    if not obj:
        return None
    return add(list(obj.values()))


def _sum_nums(xs):
    """jq's `[... | numbers] | add // 0`."""
    nums = [x for x in xs if isnum(x)]
    return 0 if not nums else add(nums)


def _sum_or_null(xs):
    """jq's `def sum: if length == 0 or any(type != "number") then null else add end;`."""
    if not xs or any(not isnum(x) for x in xs):
        return None
    return add(xs)


def _per(u, n, p):
    """jq's `def per($u; $n; $p): if ($u | type) == "number" and ($n | type) == "number" and $n > 0 then $u / $n * $p | round / $p else null end;`."""
    if isnum(u) and isnum(n) and n > 0:
        return jround(u / n * p) / p
    return None


def _total(xs):
    """jq's `def total: if length == 0 then 0 elif any(. == null) then null else add * 10000 | round / 10000 end;`."""
    if not xs:
        return 0
    if any(x is None for x in xs):
        return None
    return r4(add(xs))


def _gocount(cost):
    """jq's gocount on a project's snap.cost."""
    of = g(cost, "firstGoOf")
    fg = g(cost, "firstGo")
    if isnum(of) and of > 0 and isnum(fg):
        fc = g(cost, "firstGoCount")
        return fc if isnum(fc) else jround(fg * of)
    return None


def _perlanded(records):
    rows = []
    for r in records:
        cost = g(r, "snap", "cost")
        n = _landed_sum(g(cost, "landedAfter"))
        if isnum(n) and n > 0:
            rows.append((n, g(cost, "perLanded")))
    if not rows or any(u is None for _, u in rows):
        return None
    return r4(add([u * n for n, u in rows]) / add([n for n, _ in rows]))


def _perlandedest(records):
    vals = []
    for r in records:
        cost = g(r, "snap", "cost")
        n = _landed_sum(g(cost, "landedAfter"))
        if isnum(n) and n > 0:
            est = g(cost, "perLandedEstimate")
            if isnum(est):
                vals.append(est)
    return 0 if not vals else add(vals)


def _link(item, rec):
    if isinstance(item, dict) and "issueUrl" in item:
        iu = item.get("issueUrl")
        return iu if isinstance(iu, str) and iu else None
    ru = g(rec, "repoUrl")
    iss = g(item, "issue")
    if ru is not None and isnum(iss) and iss > 0:
        return f"{ru}/issues/{iss}"
    return None


def _issue_key(item):
    if not isinstance(item, dict):
        return None
    k = item.get("issueKey")
    if isinstance(k, str) and k:
        return k
    iss = item.get("issue")
    return f"#{iss}" if isnum(iss) and iss > 0 else None


def _tag(item, rec):
    if not isinstance(item, dict):
        raise JqError(f"cannot add {jtype(item)} and object")
    k = _issue_key(item)
    return {**item, "repo": g(rec, "repo"), "repoUrl": g(rec, "repoUrl"), "url": _link(item, rec),
            **({"issueKey": k} if k is not None else {})}


def _skips(item, rec):
    ts = g(rec, "snap", "testSkip")
    return {**item, "testSkip": ts if isinstance(ts, bool) else None}


def _took(item):
    ts = g(item, "totalSec")
    if isnum(ts):
        return ts
    try:
        card = g(item, "card")
        tm = g(item, "time")
        if not isinstance(card, str) or not isinstance(tm, str):
            return None
        m = capture(card, r"^c(?<d>[0-9]{8}T[0-9]{6})-")
        if m is None or m["d"] is None:
            return None
        start = calendar.timegm(time.strptime(m["d"], "%Y%m%dT%H%M%S"))
        delta = fromdate(tm) - start
        return delta if delta >= 0 else None
    except (JqError, ValueError, TypeError):
        return None


def _sliced(item):
    sp = g(item, "split")
    if not isinstance(sp, dict):
        return False
    return any(isinstance(sp.get(k), list) and len(sp[k]) > 0 for k in ("filed", "cards"))


def _limproj(records, lim_obj, nowt):
    starts = set()
    for r in records or []:
        rates = g(r, "snap", "metrics", "rates")
        buckets = g(rates, "h24", "buckets") if isinstance(rates, dict) else None
        if not isinstance(buckets, list):
            continue
        for b in buckets:
            if not isinstance(b, dict):
                continue
            rh_val = b.get("runningHours")
            st = b.get("start")
            if isnum(rh_val) and rh_val > 0 and isinstance(st, str):
                ts = fromdate_or(st)
                if ts is not None and nowt - 86400 < ts <= nowt:
                    starts.add(ts)
    rh = len(starts)
    u = lim_obj.get("usedPct") if isinstance(lim_obj, dict) and isnum(lim_obj.get("usedPct")) else None
    rat = lim_obj.get("resetsAt") if isinstance(lim_obj, dict) and isinstance(lim_obj.get("resetsAt"), str) else None
    at_ts = fromdate_or(rat) if rat is not None else None
    samples = [g(r, "snap", "metrics", "limitReadings24h") for r in records or []]
    if u is None or rh == 0 or any(not isinstance(rows, list) for rows in samples):
        return {"ptsPerHour": None, "projectedPct": None, "hoursToReset": None}
    start = hstart(nowt) - 23 * 3600
    readings = (row for rows in samples for row in rows if start <= row[0] <= nowt)
    p = limitpoints(readings) / rh
    h = None if at_ts is None else max((at_ts - nowt) / 3600, 0)
    return {
        "ptsPerHour": r4(p),
        "projectedPct": None if h is None else jround(min(u + p * h, 100) * 10) / 10,
        "hoursToReset": None if h is None else jround(h * 1000) / 1000,
    }


def _issue_index(rec):
    snap = g(rec, "snap")
    idx = {}
    q = g(snap, "queue")
    sources = (
        g(snap, "belt"),
        g(snap, "landed"),
        *((g(q, "order"), g(q, "holding"), g(q, "waiting")) if isinstance(q, dict) else ()),
    )
    for src in sources:
        if not isinstance(src, list):
            continue
        for x in src:
            if not isinstance(x, dict):
                continue
            n = x.get("issue")
            if isnum(n) and n > 0 and n not in idx:
                idx[n] = x
    return idx


def _with_followup_meta(item, idx):
    ups = item.get("followups")
    if not (isinstance(ups, list) and len(ups) == 1 and isnum(ups[0]) and ups[0] > 0):
        return item
    ref = idx.get(ups[0])
    if ref is None:
        return item
    out = dict(item)
    if "followupKey" not in out:
        k = _issue_key(ref)
        if k is not None:
            out["followupKey"] = k
    if "followupUrl" not in out and "issueUrl" in ref:
        u = ref.get("issueUrl")
        out["followupUrl"] = u if isinstance(u, str) and u else None
    return out


def _landed_cards(records, key="landed"):
    """The records' landed rows, or with key landedBrief their brief ones, which an older engine does not give."""
    rows = []
    for r in records or []:
        landed = g(r, "snap", key)
        if landed is None and key == "landedBrief":
            continue
        if not isinstance(landed, list):
            raise JqError(f"cannot iterate over {jtype(landed)}")
        idx = _issue_index(r)
        for item in landed:
            t = _skips(_tag(item, r), r)
            t = _with_followup_meta(t, idx)
            t["tookSec"] = _took(t)
            t["sliced"] = _sliced(t)
            rows.append(t)
    return sort_by(rows, lambda x: g(x, "time"))[::-1]


def _panel_landed(records, cerr, landed):
    if records is None:
        return {"error": cerr, "data": None}
    counts = [g(r, "snap", "landedCount") for r in records]
    count = (0 if not counts else add(counts)) if all(isnum(c) for c in counts) else None
    by_repo = {}
    for r in records:
        lc = g(r, "snap", "landedCount")
        by_repo[g(r, "repo")] = {"count": lc if isnum(lc) else None}
    day = g(records[0], "snap", "day") if records else None
    return {"error": None, "data": {"day": day, "cards": landed, "brief": _landed_cards(records, "landedBrief"), "count": count, "byRepo": by_repo}}


def _declined_rows(records, key):
    out = []
    for r in records:
        xs = g(r, "snap", key)
        if not isinstance(xs, list):
            continue
        for item in xs:
            if not isinstance(item, dict):
                continue
            t = _tag(item, r)
            rv = t.get("review")
            out.append({
                "repo": t.get("repo"),
                "repoUrl": t.get("repoUrl"),
                "id": t.get("id"),
                "time": t.get("time"),
                "card": t.get("card"),
                "issue": t.get("issue"),
                "name": t.get("name"),
                "url": t.get("url"),
                "finding": t.get("finding"),
                "by": t.get("by"),
                "why": t.get("why"),
                "built": t.get("built"),
                "dismissed": t.get("dismissed"),
                "round": t.get("round"),
                "findings": t.get("findings"),
                "review": rv if isinstance(rv, str) else None,
            })
    return sort_by(out, lambda x: x.get("time"))[::-1]


def _heal_entry(item, rec, with_meta):
    t = _tag(item, rec)
    row = {
        "repo": t.get("repo"),
        "repoUrl": t.get("repoUrl"),
        "id": t.get("id"),
        "time": t.get("time"),
        "card": t.get("card"),
        "issue": t.get("issue"),
        "url": t.get("url"),
        "area": t.get("area"),
        "finding": t.get("finding"),
        "why": t.get("why"),
        "effect": t.get("effect"),
        "heal": healof(t),
    }
    if with_meta:
        row.update({
            "from": t.get("from"),
            "seen": t.get("seen"),
            "sightings": t.get("sightings"),
            "expired": t.get("expired"),
            "file": t.get("file"),
            "check": t.get("check"),
            "fix": t.get("fix"),
        })
    return row


def _heal_dropped(item, rec):
    t = _tag(item, rec)
    dr = t.get("dropped")
    return {
        "repo": t.get("repo"),
        "repoUrl": t.get("repoUrl"),
        "id": t.get("id"),
        "time": t.get("time"),
        "card": t.get("card"),
        "issue": t.get("issue"),
        "url": t.get("url"),
        "area": t.get("area"),
        "finding": t.get("finding"),
        "why": t.get("why"),
        "effect": t.get("effect"),
        "dropped": dr,
        "expired": t.get("expired"),
        "left": dr.get("time") if isinstance(dr, dict) else None,
        "seen": t.get("seen"),
        "check": t.get("check"),
        "fix": t.get("fix"),
    }


def _dropped_total(v):
    return v if isnum(v) and math.isfinite(v) and v >= 0 and v == math.floor(v) else None


def _panel_declined(records, cerr):
    if records is None:
        return {"error": cerr, "data": None}
    heals, sources = [], []
    for r in records:
        sh = g(r, "snap", "selfheals")
        if not isinstance(sh, dict):
            continue
        if "entries" not in sh and g(r, "snap", "partRevs", "heals"):
            sources.append({"repo": r["repo"], "repoUrl": r.get("repoUrl"), "readAt": r.get("readAt"),
                            "rev": r["snap"]["partRevs"]["heals"], "active": sum(x["count"] for x in sh["areas"])})
            continue
        ms = g(r, "snap", "modelSettings")
        seats = {"reviewer": ms.get("reviewer"), "builder": ms.get("builder")} if isinstance(ms, dict) else None
        clis = (g(ms, "judge", "clis") or g(ms, "reviewer", "clis")) if isinstance(ms, dict) else None
        # Read builder models from modelSettings (same source as tests.py:539) because split heals snapshots omit testActions.
        ms_models = g(ms, "builder", "models") if isinstance(ms, dict) else None
        models = ms_models if isinstance(ms_models, dict) else None
        docs_raw = sh.get("docs")
        if isinstance(docs_raw, dict):
            docs_b = docs_raw.get("batched")
            docs_entries = [_heal_entry(x, r, False) for x in each(docs_raw.get("entries"), True) if isinstance(x, dict)]
            docs = {
                "areas": docs_raw.get("areas") if docs_raw.get("areas") is not None else [],
                "batched": docs_b if isinstance(docs_b, dict) else {},
                "entries": docs_entries,
            }
        else:
            docs = {"areas": [], "batched": {}, "entries": []}
        batched = sh.get("batched")
        ctl = g(r, "snap", "control")
        heals.append({
            "repo": g(r, "repo"),
            "repoUrl": g(r, "repoUrl"),
            "readAt": g(r, "readAt"),
            "sorted": sh.get("sorted"),
            "areas": sh.get("areas") if sh.get("areas") is not None else [],
            "days": g(ctl, "rules", "healsdays"),
            "check": sh.get("check"),
            "fix": sh.get("fix"),
            "fixable": sh.get("fixable"),
            "stepModels": sh.get("stepModels"),
            "settings": g(ctl, "heals"),
            "seats": seats,
            "clis": clis if isinstance(clis, dict) else None,
            "models": models,
            "testsSeat": g(ctl, "tests") if isinstance(g(ctl, "tests"), dict) else None,
            "audits": g(ctl, "audits") if isinstance(g(ctl, "audits"), dict) else {},
            "ssot": sh.get("ssot"),
            "fallbacks": sh.get("fallbacks"),
            "guards": sh.get("guards"),
            "deadcode": sh.get("deadcode"),
            "contracts": sh.get("contracts"),
            "security": sh.get("security"),
            "leaks": sh.get("leaks"),
            "concurrency": sh.get("concurrency"),
            "perf": sh.get("perf"),
            "patternScan": sh["patternScan"] if "patternScan" in sh else g(r, "snap", "tests", "patternScan"),
            "entries": [_heal_entry(x, r, True) for x in each(sh.get("entries"), True) if isinstance(x, dict)],
            "batched": batched if isinstance(batched, dict) else {},
            "docs": docs,
            "dropped": [_heal_dropped(x, r) for x in each(sh.get("dropped"), True) if isinstance(x, dict)],
            "droppedTotal": _dropped_total(sh.get("droppedTotal")),
            "droppedByReason": sh.get("droppedByReason"),
        })
    return {
        "error": None,
        "data": {
            "lines": _declined_rows(records, "declined"),
            "rest": _declined_rows(records, "declinedRest"),
            **({"healParts": sources, "healsSummary": {"active": sum(x["active"] for x in sources),
                "byRepo": {x["repo"]: x["active"] for x in sources}}} if sources else {"heals": heals}),
        },
    }


def _replay_with_links(replay, rec):
    if isinstance(replay, dict) and isinstance(replay.get("differ"), list):
        differ = [{**d, "url": _link(d, rec)} if isinstance(d, dict) else d for d in replay["differ"]]
        return {**replay, "differ": differ}
    return replay


def _unpriced_rows(records):
    if any(not isinstance(g(r, "snap", "cost", "unpriced"), list) for r in records):
        return None
    out = []
    for r in records:
        for item in g(r, "snap", "cost", "unpriced"):
            t = _tag(item, r)
            row = {"repo": t.get("repo"), "card": t.get("card"), "issue": t.get("issue"),
                   "url": t.get("url"), "step": t.get("step"), "time": t.get("time"), "why": t.get("why")}
            if t.get("name"):
                row["name"] = t["name"]
            out.append(row)
    return out


def _per_card_rows(records):
    if any(not isinstance(g(r, "snap", "cost", "cards"), list) for r in records):
        return None
    out = []
    for r in records:
        for item in g(r, "snap", "cost", "cards"):
            t = _tag(item, r)
            row = {"repo": t.get("repo"), "card": t.get("card"), "issue": t.get("issue"), "title": t.get("title"),
                   "url": t.get("url"), "state": t.get("state"), "runs": t.get("runs"),
                   "todayUsd": t.get("today"), "weekUsd": t.get("week"),
                   "todayEstimate": t.get("todayEstimate") if isnum(t.get("todayEstimate")) else 0,
                   "weekEstimate": t.get("weekEstimate") if isnum(t.get("weekEstimate")) else 0}
            if t.get("name"):
                row["name"] = t["name"]
            out.append(row)
    return out


def _cost_by_repo(records):
    by_repo = {}
    for r in records:
        c = g(r, "snap", "cost")
        fg = g(c, "firstGo")
        by_repo[g(r, "repo")] = {
            "todayUsd": g(c, "today"), "todayTokens": g(c, "todayTokens"),
            "weekUsd": g(c, "week"), "weekTokens": g(c, "weekTokens"),
            "perLandedUsd": g(c, "perLanded"),
            "landedAfter": g(c, "landedAfter"),
            "firstGo": fg if isnum(fg) else None,
            "firstGoCount": _gocount(c),
            "firstGoOf": g(c, "firstGoOf") if isnum(g(c, "firstGoOf")) else 0,
            "unpricedSteps": g(c, "unpricedSteps"),
            "todayLeftOut": g(c, "todayLeftOut") if isnum(g(c, "todayLeftOut")) else 0,
            "weekLeftOut": g(c, "weekLeftOut") if isnum(g(c, "weekLeftOut")) else 0,
            "perLandedLeftOut": g(c, "perLandedLeftOut") if isnum(g(c, "perLandedLeftOut")) else 0,
            "todayEstimate": g(c, "todayEstimate") if isnum(g(c, "todayEstimate")) else 0,
            "weekEstimate": g(c, "weekEstimate") if isnum(g(c, "weekEstimate")) else 0,
            "perLandedEstimate": g(c, "perLandedEstimate") if isnum(g(c, "perLandedEstimate")) else 0,
        }
    return by_repo


def _cost_cards(records):
    entries = []
    for r in records:
        la = g(r, "snap", "cost", "landedAfter")
        if not isinstance(la, dict):
            raise JqError(f"cannot iterate over {jtype(la)}")
        entries.extend(la.items())
    landed_after = {grp[0][0]: add([kv[1] for kv in grp]) for grp in group_by(entries, lambda kv: kv[0])}

    gocs = [x for x in (_gocount(g(r, "snap", "cost")) for r in records) if x is not None]
    fg_rows = [(c, gc) for c in (g(r, "snap", "cost") for r in records) for gc in [_gocount(c)] if gc is not None]
    first_go = (
        None if not fg_rows
        else jround(add([gc for _, gc in fg_rows]) / add([g(c, "firstGoOf") for c, _ in fg_rows]) * 1000) / 1000
    )
    picks = (
        None if any(not isinstance(g(r, "snap", "cost", "picks"), list) for r in records)
        else [{"repo": g(r, "repo"), **p} for r in records for p in g(r, "snap", "cost", "picks")]
    )
    replays = [
        {"repo": g(r, "repo"), "repoUrl": g(r, "repoUrl"),
         "last": _replay_with_links(cost["replay"], r), "judge": g(r, "snap", "modelSettings", "judge")}
        for r in records for cost in [g(r, "snap", "cost")] if isinstance(cost, dict) and "replay" in cost
    ]
    up_steps = [g(r, "snap", "cost", "unpricedSteps") for r in records]
    return {
        "day": g(records[0], "snap", "day") if records else None,
        "todayTokens": _total([g(r, "snap", "cost", "todayTokens") for r in records]),
        "weekTokens": _total([g(r, "snap", "cost", "weekTokens") for r in records]),
        "todayUsd": _total([g(r, "snap", "cost", "today") for r in records]),
        "weekUsd": _total([g(r, "snap", "cost", "week") for r in records]),
        "landedAfter": landed_after,
        "perLandedUsd": _perlanded(records),
        "firstGoCount": None if not gocs else add(gocs),
        "firstGo": first_go,
        "firstGoOf": _sum_nums([g(r, "snap", "cost", "firstGoOf") for r in records]),
        "unpricedSteps": None if not up_steps else add(up_steps),
        "todayLeftOut": _sum_nums([g(r, "snap", "cost", "todayLeftOut") for r in records]),
        "weekLeftOut": _sum_nums([g(r, "snap", "cost", "weekLeftOut") for r in records]),
        "perLandedLeftOut": _sum_nums([g(r, "snap", "cost", "perLandedLeftOut") for r in records]),
        "todayEstimate": _sum_nums([g(r, "snap", "cost", "todayEstimate") for r in records]),
        "weekEstimate": _sum_nums([g(r, "snap", "cost", "weekEstimate") for r in records]),
        "perLandedEstimate": _perlandedest(records),
        "byRepo": _cost_by_repo(records),
        "unpriced": _unpriced_rows(records),
        "perCard": _per_card_rows(records),
        "picks": picks,
        "replays": replays,
    }


OUTSIDE_KINDS = ("Plans", "Self-heals", "Research reviews", "Compare readings", "Test actions")


def _norm_outside_part(name, raw):
    if not isinstance(raw, dict):
        return {"name": name, "tokens": None, "usd": None, "leftOut": 0, "estimate": False, "partial": True, "missing": True}
    lo = raw.get("leftOut")
    return {
        "name": name,
        "tokens": raw.get("tokens") if isnum(raw.get("tokens")) else None,
        "usd": raw.get("usd") if isnum(raw.get("usd")) else None,
        "leftOut": int(lo) if isnum(lo) and lo > 0 else 0,
        "estimate": bool(raw.get("estimate")),
        "partial": bool(raw.get("partial")),
        "missing": False,
    }


def _host_kind_part(name, dicts):
    present = [d[name] for d in dicts if isinstance(d, dict) and isinstance(d.get(name), dict)]
    missing = not dicts or any(not isinstance(d, dict) or not isinstance(d.get(name), dict) for d in dicts)
    usd_sum, usd_n = 0.0, 0
    tok_sum, tok_n = 0, 0
    tok_missing = False
    left_out = 0
    estimate = False
    partial = missing
    for row in present:
        lo = row.get("leftOut")
        lo_n = int(lo) if isnum(lo) and lo > 0 else 0
        if isnum(row.get("usd")):
            usd_sum += row["usd"]
            usd_n += 1
        elif not lo_n:
            left_out += 1
        left_out += lo_n
        if isnum(row.get("tokens")):
            tok_sum += int(row["tokens"])
            tok_n += 1
        else:
            tok_missing = True
        estimate |= bool(row.get("estimate"))
        partial |= bool(row.get("partial"))
    return {
        "name": name,
        "tokens": tok_sum if tok_n or not (missing or tok_missing) else None,
        "usd": r4(usd_sum) if usd_n or not (left_out or missing) else None,
        "leftOut": left_out,
        "estimate": estimate,
        "partial": partial,
        "missing": missing,
    }


def _card_part(usd_val, tokens_val, left_out_val, est_val):
    lo = int(left_out_val) if isnum(left_out_val) and left_out_val > 0 else 0
    est = int(est_val) if isnum(est_val) and est_val > 0 else 0
    missing = not isnum(usd_val) and lo == 0
    return {
        "name": "Cards",
        "tokens": tokens_val if isnum(tokens_val) else None,
        "usd": usd_val if isnum(usd_val) else None,
        "leftOut": lo,
        "estimate": est,
        "partial": missing,
        "missing": missing,
    }


def _sum_cost_parts(parts):
    usd_sum, usd_n = 0.0, 0
    tok_sum, tok_n = 0, 0
    tok_missing = False
    left_out = 0
    estimate = 0
    partial = False
    for p in parts:
        if isnum(p.get("usd")):
            usd_sum += p["usd"]
            usd_n += 1
        lo = p.get("leftOut")
        if isnum(lo) and lo > 0:
            left_out += int(lo)
        if isnum(p.get("tokens")):
            tok_sum += int(p["tokens"])
            tok_n += 1
        else:
            tok_missing = True
        est = p.get("estimate")
        if isinstance(est, bool):
            if est:
                estimate += 1
        elif isnum(est) and est > 0:
            estimate += int(est)
        if p.get("partial") or p.get("missing"):
            partial = True
    return {
        "usd": r4(usd_sum) if usd_n or not (left_out or partial) else None,
        "tokens": tok_sum if tok_n or not (partial or tok_missing) else None,
        "leftOut": left_out,
        "estimate": estimate,
        "partial": partial,
        "parts": parts,
    }


def _cost_totals(records, lim_obj):
    if not isinstance(lim_obj, dict) or not isinstance(lim_obj.get("outside"), dict):
        return None
    recs = records or []
    outside_t = lim_obj.get("outside")
    outside_w = lim_obj.get("outsideWeek") if isinstance(lim_obj.get("outsideWeek"), dict) else None
    outside_repo = lim_obj.get("outsideByRepo") if isinstance(lim_obj.get("outsideByRepo"), dict) else {}
    build_t = [g(r, "snap", "cost", "outside") for r in recs]
    build_w = [g(r, "snap", "cost", "outsideWeek") for r in recs]
    cards = _cost_cards(recs) if records is not None else {}

    def _make_window(card_usd, card_tok, card_lo, card_est, out_dict, build_dicts):
        parts = [_card_part(card_usd, card_tok, card_lo, card_est)]
        if isinstance(out_dict, dict):
            parts.append(_norm_outside_part("Foreman", out_dict.get("Foreman")))
            parts.append(_norm_outside_part("Lanes", out_dict.get("Lanes")))
        else:
            parts.append(_norm_outside_part("Foreman", None))
            parts.append(_norm_outside_part("Lanes", None))
        for name in OUTSIDE_KINDS:
            parts.append(_host_kind_part(name, build_dicts))
        return _sum_cost_parts(parts)

    today = _make_window(cards.get("todayUsd"), cards.get("todayTokens"), cards.get("todayLeftOut"), cards.get("todayEstimate"),
                         outside_t, build_t)
    week = _make_window(cards.get("weekUsd"), cards.get("weekTokens"), cards.get("weekLeftOut"), cards.get("weekEstimate"),
                        outside_w, build_w) if outside_w is not None else None
    by_repo = {}
    for r in recs:
        repo = g(r, "repo")
        c = g(r, "snap", "cost")
        raw_ro = outside_repo.get(repo) if isinstance(outside_repo, dict) else None
        if raw_ro is None and len(recs) == 1 and not outside_repo:
            rt_out, rw_out = outside_t, outside_w
        else:
            rt_out = raw_ro.get("today") if isinstance(raw_ro, dict) and isinstance(raw_ro.get("today"), dict) else None
            rw_out = raw_ro.get("week") if isinstance(raw_ro, dict) and isinstance(raw_ro.get("week"), dict) else None
        r_bt = [g(c, "outside")]
        r_bw = [g(c, "outsideWeek")]
        by_repo[repo] = {
            "today": _make_window(g(c, "today"), g(c, "todayTokens"), g(c, "todayLeftOut"), g(c, "todayEstimate"), rt_out, r_bt),
            "week": _make_window(g(c, "week"), g(c, "weekTokens"), g(c, "weekLeftOut"), g(c, "weekEstimate"), rw_out, r_bw)
            if rw_out is not None else None,
        }
    return {"today": today, "week": week, "byRepo": by_repo}


def _panel_cost(records, cerr, lim):
    lim_obj = g(lim, "limit")
    if records is None and lim_obj is None:
        return {"error": f"Nothing could be read. Cards: {cerr}. Usage: {g(lim, 'error')}.", "data": None}
    sessions = None
    if lim_obj is not None:
        today = g(lim_obj, "machineToday")
        recs = records or []
        sessions = {
            "machine": socket.gethostname(),
            "todayRequests": g(today, "requests"),
            "todayUsd": g(today, "spentUsd"),
            "todayComplete": bool(g(today, "complete")),
            "outside": g(lim_obj, "outside"),
            "outsideWeek": g(lim_obj, "outsideWeek"),
            "outsideByRepo": g(lim_obj, "outsideByRepo"),
            "buildCosts": [g(r, "snap", "cost", "outside") for r in recs],
            "buildCostsWeek": [g(r, "snap", "cost", "outsideWeek") for r in recs],
            "buildCostsByRepo": {g(r, "repo"): {"today": g(r, "snap", "cost", "outside"),
                                                "week": g(r, "snap", "cost", "outsideWeek")} for r in recs},
            "totals": _cost_totals(records, lim_obj),
            "weekUsd": g(lim_obj, "cost", "week"),
            "unpricedRequests": g(lim_obj, "cost", "unpricedRequests"),
        }
    return {
        "error": None,
        "data": {
            "cards": None if records is None else _cost_cards(records),
            "cardsError": cerr,
            "sessions": sessions,
            "sessionsError": g(lim, "error"),
        },
    }


def _d7_of(r):
    rates = g(r, "snap", "metrics", "rates")
    d7 = g(rates, "d7") if isinstance(rates, dict) else None
    return d7 if isinstance(d7, dict) else {}


def live_ag_groups(groups, nowt):
    """Drop Antigravity weekly or five-hour buckets whose reset time has passed (or cannot be parsed)."""
    if not isinstance(groups, list):
        return groups
    out = []
    for grp in groups:
        if not isinstance(grp, dict):
            continue
        item = dict(grp)
        reset = item.get("resetsAt")
        if isinstance(reset, str) and reset:
            ep = iso_epoch(reset)
            if ep is None or ep <= nowt:
                item["usedPct"] = None
                item["resetsAt"] = None
        five = item.get("fiveHour")
        if isinstance(five, dict):
            end = five.get("end")
            if isinstance(end, str) and end:
                ep = iso_epoch(end)
                if ep is None or ep <= nowt:
                    item["fiveHour"] = None
        out.append(item)
    return out


def _health_limit(lim_obj, nowt):
    if not isinstance(lim_obj, dict):
        return lim_obj
    out = {k: v for k, v in lim_obj.items() if k != "history"}
    ag = out.get("antigravity")
    if nowt is not None and isinstance(ag, dict) and "groups" in ag:
        out["antigravity"] = {**ag, "groups": live_ag_groups(ag.get("groups"), nowt)}
    return out


def _codex_row_present(cx):
    return isinstance(cx, dict) and (isnum(cx.get("usedPct")) or isinstance(cx.get("fiveHour"), dict) or cx.get("readAt") or (isinstance(cx.get("error"), str) and cx["error"]))


def _codex_summary_row(cx):
    row = {k: cx.get(k) for k in ("usedPct", "resetsAt", "readAt", "fiveHour")}
    if isinstance(cx.get("account"), str) and cx["account"]:
        row["account"] = cx["account"]
    if isinstance(cx.get("sig"), str) and cx["sig"]:
        row["sig"] = cx["sig"]
    if isinstance(cx.get("error"), str) and cx["error"]:
        row["error"] = cx["error"]
    return row


def _codex_limit_summary(out, hl, has_seat):
    cx = hl.get("codex") if isinstance(hl, dict) else None
    cx_accts = hl.get("codexAccounts") if isinstance(hl, dict) else None
    rows = [_codex_summary_row(r) for r in cx_accts if _codex_row_present(r)] if isinstance(cx_accts, list) else []
    if rows:
        out["codexAccounts"] = rows
    if _codex_row_present(cx):
        out["codex"] = _codex_summary_row(cx)
    elif rows:
        out["codex"] = dict(rows[0])
    elif has_seat:
        out["codex"] = {"usedPct": None, "resetsAt": None, "readAt": None, "fiveHour": None}


def _limit_history(lim_obj, nowt):
    if not isinstance(lim_obj, dict):
        return None
    rat = lim_obj.get("resetsAt")
    rt = fromdate_or(rat) if isinstance(rat, str) else None
    if rt is not None and rt <= nowt:
        return []
    lh = lim_obj.get("history")
    return lh if isinstance(lh, list) else None


def _metrics_record(r, hr):
    m = g(r, "snap", "metrics")
    rates = g(m, "rates")
    proj = g(m, "projection")
    gw = g(m, "guardWindows")
    rr = g(r, "snap", "reviewerRates")
    h24 = g(rates, "h24") if isinstance(rates, dict) else None
    c = g(h24, "cardsPerHour") if isinstance(h24, dict) else None
    d = g(h24, "usdPerHour") if isinstance(h24, dict) else None
    c = c if isnum(c) else None
    d = d if isnum(d) else None
    return {
        "repo": g(r, "repo"),
        "today": g(m, "today"),
        "week": g(m, "week"),
        "prev": g(m, "prev"),
        "days": g(m, "days"),
        "slots": g(m, "slots"),
        "reviewerRates": rr if isinstance(rr, list) else None,
        "guardWindows": gw if isinstance(gw, list) else [],
        "rates": rates if isinstance(rates, dict) else None,
        "projection": proj if isinstance(proj, dict) else None,
        "toReset": {
            "cards": None if hr is None or c is None else jround(c * hr * 100) / 100,
            "usd": None if hr is None or d is None else jround(d * hr * 100) / 100,
        },
    }


def _metrics_cards(records):
    if any(not isinstance(g(r, "snap", "metrics", "cards"), list) for r in records):
        return None
    out = []
    for r in records:
        for item in g(r, "snap", "metrics", "cards"):
            t = _tag(item, r)
            row = {"repo": t.get("repo"), "card": t.get("card"), "issue": t.get("issue"),
                   "title": t.get("title"), "url": t.get("url"), "state": t.get("state"),
                   "at": t.get("at"), "metrics": t.get("metrics")}
            if t.get("name"):
                row["name"] = t["name"]
            out.append(row)
    return out


def _metrics_steps(records):
    out = []
    for r in records:
        st_raw = g(r, "snap", "metrics", "steps")
        for item in (st_raw if isinstance(st_raw, list) else []):
            if not isinstance(item, dict):
                continue
            t = _tag(item, r)
            row = {"repo": t.get("repo"), "card": t.get("card"), "issue": t.get("issue"), "steps": t.get("steps")}
            if t.get("name"):
                row["name"] = t["name"]
            out.append(row)
    return out


def _metrics_project(r):
    w = g(r, "snap", "metrics", "week")
    h = _d7_of(r)
    bl, fg = g(w, "blocked"), g(w, "firstReviewPass")
    rh, cph, uph = g(h, "runningHours"), g(h, "cardsPerHour"), g(h, "usdPerHour")
    pl = g(r, "snap", "cost", "perLanded")
    wlo = g(r, "snap", "cost", "weekLeftOut")
    we = g(r, "snap", "cost", "weekEstimate")
    ple = g(r, "snap", "cost", "perLandedEstimate")
    return {
        "repo": g(r, "repo"),
        "landed": g(w, "landed"),
        "blocked": bl if isnum(bl) else None,
        "firstGo": fg if isnum(fg) else None,
        "leadSec": g(w, "leadSec", "p50"),
        "usd": g(r, "snap", "cost", "week"),
        "usdLeftOut": wlo if isnum(wlo) else 0,
        "usdEstimate": we if isnum(we) else 0,
        "runHours": rh if isnum(rh) else None,
        "cardsPerRunH": cph if isnum(cph) else None,
        "usdPerRunH": uph if isnum(uph) else None,
        "perLandedUsd": pl if isnum(pl) else None,
        "perLandedEstimate": ple if isnum(ple) else 0,
    }


def _metrics_lead_median(records):
    if any(not isinstance(g(r, "snap", "metrics", "cards"), list) for r in records):
        return None
    leads = [
        lv for r in records for item in g(r, "snap", "metrics", "cards")
        if g(item, "state") in ("landed", "closed")
        for lv in [g(item, "metrics", "leadSec")] if isnum(lv)
    ]
    if not leads:
        return None
    leads = sort_by(leads, lambda x: x)
    n = len(leads)
    return jround((leads[(n - 1) // 2] + leads[n // 2]) / 2)


def _metrics_machine(records):
    m_landed_vals = [g(r, "snap", "metrics", "week", "landed") for r in records]
    m_landed = None if not m_landed_vals or any(x is None for x in m_landed_vals) else add(m_landed_vals)
    m_run_hours = _sum_or_null([g(_d7_of(r), "runningHours") for r in records])
    m_fg = _per(
        _sum_or_null([g(r, "snap", "metrics", "week", "firstReviewGo") for r in records]),
        _sum_or_null([g(r, "snap", "metrics", "week", "firstReviewOf") for r in records]),
        1000,
    )
    if m_fg is None and len(records) == 1:
        fp = g(records[0], "snap", "metrics", "week", "firstReviewPass")
        if isnum(fp):
            m_fg = fp
    return {
        "landed": m_landed,
        "blocked": _sum_or_null([g(r, "snap", "metrics", "week", "blocked") for r in records]),
        "runHours": m_run_hours,
        "firstGo": m_fg,
        "leadSec": _metrics_lead_median(records),
        "usd": _total([g(r, "snap", "cost", "week") for r in records]),
        "usdLeftOut": _sum_nums([g(r, "snap", "cost", "weekLeftOut") for r in records]),
        "usdEstimate": _sum_nums([g(r, "snap", "cost", "weekEstimate") for r in records]),
        "perLandedUsd": _perlanded(records),
        "perLandedEstimate": _perlandedest(records),
        "cardsPerRunH": _per(_sum_or_null([g(_d7_of(r), "landed") for r in records]), m_run_hours, 1000),
        "usdPerRunH": _per(_sum_or_null([g(_d7_of(r), "usd") for r in records]), m_run_hours, 10000),
    }


def _panel_metrics(records, cerr, lim, at_iso):
    if records is None:
        return {"error": cerr, "data": None}
    nowt = fromdate(at_iso)
    lim_obj = g(lim, "limit")
    lp = _limproj(records, lim_obj, nowt)
    return {
        "error": None,
        "data": {
            "records": [_metrics_record(r, lp["hoursToReset"]) for r in records],
            "limitProjection": lp,
            "limitHistory": _limit_history(lim_obj, nowt),
            "cards": _metrics_cards(records),
            "steps": _metrics_steps(records),
            "compare": {"projects": [_metrics_project(r) for r in records], "machine": _metrics_machine(records)},
        },
    }


def _truth_cmp(a, b):
    """Compare two values in jq order (helper re-exported for tests/siblings)."""
    return jcmp(a, b)


def build_history_panels(conv, lim, at_iso):
    """Build only the three historical panels (metrics, cost, declined)."""
    records = g(conv, "records")
    cerr = g(conv, "error")
    return {
        "metrics": _panel_metrics(records, cerr, lim, at_iso),
        "cost": _panel_cost(records, cerr, lim),
        "declined": _panel_declined(records, cerr),
    }
