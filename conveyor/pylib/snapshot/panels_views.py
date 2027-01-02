# SPDX-License-Identifier: Apache-2.0
"""Per-record Board view builders shared by pylib.snapshot.panels.
"""
from __future__ import annotations

import re

from . import healthin
from .heals import _id_ok
from .jqv import (
    add,
    capture,
    each,
    g,
    isnum,
    truth,
    unique,
)
from .panels_hist import (
    _link,
    _sliced,
    _tag,
    _took,
)

ISSUE_TAIL_RX = r"-(?<n>[1-9][0-9]{0,8})$"


def _few(items, rec):
    return [{"repo": g(rec, "repo"), "card": g(x, "card"), "issue": g(x, "issue"),
             "title": g(x, "title"), "url": _link(x, rec), **_tag(x, rec)} for x in items]


def _given(item, rec):
    card = g(item, "card")
    return any(isinstance(x, dict) and x.get("card") == card for x in each(g(rec, "retried"), True))


def _mstate(records):
    m = next((g(r, "snap", "health", "machine") for r in records if isinstance(g(r, "snap", "health", "machine"), dict)), None)
    if g(m, "unread") is True:
        return "not read"
    if g(m, "paused") is True:
        return "paused"
    if any(g(r, "snap", "health", "loop") is True for r in records):
        return "running"
    return "stopped"


def _pause_until(records):
    m = next((g(r, "snap", "health", "machine") for r in records if isinstance(g(r, "snap", "health", "machine"), dict)), None)
    pu = g(m, "pauseUntil") if g(m, "paused") is True else None
    return pu if isinstance(pu, str) and pu else None


def _cardcap(records):
    caps = [c for r in records for c in [g(r, "snap", "health", "builderCap")] if isnum(c)]
    return None if not caps else add(caps)


def _slots(records):
    s = _cardcap(records)
    ms = [g(r, "snap", "health", "machine") for r in records if isinstance(g(r, "snap", "health", "machine"), dict)]
    mcap = g(ms[0], "cap") if ms else None
    mcap = mcap if isnum(mcap) else None
    if mcap is None:
        return s
    return mcap if s is None else min(mcap, s)


def _counted(card):
    return g(card, "landed") is not True and g(card, "offCap") is not True


def _idle(records):
    xs = [w for r in records for w in [g(r, "snap", "health", "waitingCount")] if isnum(w)]
    return 0 if not xs else add(xs)


def _kept_waits(snap):
    ws = {g(x, "issue") for x in each(g(snap, "queue", "waiting"), True)}
    op = g(snap, "open")
    if not isinstance(op, dict):
        return []
    out = []
    for h in each(op.get("held"), True):
        if g(h, "issue") in ws:
            continue
        reason = next((x for x in each(g(h, "reasons"), True) if isinstance(x, dict) and x.get("kind") == "waits"), None)
        if reason is not None:
            wf = reason.get("waitsFor")
            out.append({"issue": g(h, "issue"), "title": g(h, "title"), "waitsFor": wf if wf is not None else []})
    return out


def _or_none(xs):
    return xs if xs else ["not used by the Conveyor"]


def _account_uses(records, mine):
    if records is None:
        return None
    u = []
    for r in records:
        ctl = g(r, "snap", "control") or {}
        p = g(r, "repo")
        inflight = each(g(r, "snap", "inFlight"), True)
        b_cl = g(r, "snap", "modelSettings", "builder", "agent") == "claude"
        cl = g(r, "snap", "modelSettings", "reviewer", "agent") == "claude"
        roles = g(r, "snap", "health", "routes", "subscription", "roles")
        on = roles if roles is not None else ["builder", "reviewer"]
        bs, rs = "builder" in on, "reviewer" in on
        b = bs and b_cl and mine(g(ctl, "account"))
        ra = g(ctl, "reviewAccount")
        rv_acct = None if ra == "default" else (ra if ra is not None else g(ctl, "account"))
        rv = rs and cl and mine(rv_acct)
        if b:
            u.append(f"cards of {p}: build and fix")
        if rv:
            u.append(f"cards of {p}: reviews")
        if bs and b_cl and not b and any(mine(g(f, "account")) for f in inflight):
            u.append(f"cards in flight of {p}: build and fix")
        if rs and not rv and any(
            mine(None if g(f, "reviewAccount") == "default" else g(f, "reviewAccount"))
            if g(f, "reviewAccount") is not None else (cl and mine(g(f, "account")))
            for f in inflight
        ):
            u.append(f"cards in flight of {p}: reviews")
    return u


def _accounts_of(records, lim):
    a = g(lim, "accounts")
    if a is None:
        return None
    names = unique([s for r in (records or []) for s in each(g(r, "snap", "accounts"), True) if isinstance(s, str)])

    def row(x, machine):
        return {
            "machine": machine,
            "name": g(x, "name"),
            "listedAs": [n for n in each(x.get("listedAs"), True) if isinstance(n, str) and n],
            "default": g(x, "default") is True,
            "email": g(x, "email"),
            "usedPct": g(x, "usedPct"),
            "fiveHourPct": g(x, "fiveHourPct"),
            "resetsAt": g(x, "resetsAt"),
            "readAt": g(x, "readAt"),
            "error": g(x, "error"),
        }

    out = [
        {**row(x, None), "usedFor": _or_none(["this machine's Foreman"] if g(x, "foreman") is True else []),
         "cards": False, "others": False}
        for x in each(g(a, "here"), True)
    ]
    hname = g(a, "host", "name")
    fm_here = hname is None
    for x in each(g(a, "host", "accounts"), True):
        listed = list(each(x.get("listedAs"), True))

        def mine(n, acct=x, la=listed):
            return acct.get("default") is True if n is None else n in la

        u = _account_uses(records, mine)
        fm = ["this machine's Foreman"] if fm_here and g(x, "foreman") is True else []
        others = g(x, "default") is not True or any(n not in listed for n in names)
        out.append({
            **row(x, hname),
            "usedFor": None if u is None else _or_none(fm + u),
            "cards": None if u is None else bool(u),
            "others": others,
        })
    return {"error": g(a, "host", "error"), "list": out}


def _limits_of(records):
    if records is None:
        return None
    out = []
    for r in records:
        p = g(r, "repo")
        for x in each(g(r, "snap", "limits"), True):
            if isinstance(x, dict):
                out.append({"repo": p, "account": x.get("account"), "uses": x.get("uses"),
                            "pct": x.get("pct"), "readAt": x.get("readAt"), "email": x.get("email")})
    return out


def _limit_of(snap):
    source = g(snap, "health", "guard")
    pct = g(source, "reading")
    if pct is None:
        accounts = (x for x in each(g(snap, "limits"), True) if isinstance(x, dict) and isnum(x.get("pct")))
        source = max(accounts, key=lambda x: x["pct"], default=None)
        if source is None:
            return None
        pct = source["pct"]
    return {"pct": pct, "from": "loop", "readAt": source.get("readAt"), "state": source.get("state")}


def _open_of(rec):
    op = g(rec, "snap", "open")
    if not isinstance(op, dict):
        return None
    issues = op.get("issues")
    umb = op.get("umbrellas")
    return {
        "count": op.get("count"),
        "split": op.get("split"),
        "held": _few(op.get("held"), rec),
        "issues": None if issues is None else _few(issues, rec),
        "umbrellas": _few(umb, rec) if isinstance(umb, list) else None,
    }


def _stays(c):
    if g(c, "landed") is True:
        return True
    if g(c, "done", "step") in ("file", "land"):
        return True
    if any(isinstance(d, dict) and d.get("name") == "follow-ups filed" and d.get("state") == "done"
           for d in each(g(c, "track", "detail"), True)):
        return True
    if _sliced(c):
        return True
    return g(c, "track", "grown") is not None


def _remote_ci_of(rec):
    s = g(rec, "snap")
    raw = s.get("remoteCi") if isinstance(s, dict) and "remoteCi" in s else g(s, "health", "remoteCi")
    return healthin.normalize_remote_ci(raw)


def _github_jobs_of(s):
    gj = g(s, "health", "githubJobs")
    return gj if isinstance(gj, dict) and any(gj.get(k) for k in ("jobs", "probe", "cardChecks")) else None


def _opt_field(obj, key, default=None):
    v = g(obj, key)
    return default if v is None else v


def _board_of(rec, host_name):
    s = g(rec, "snap")
    today_cards = {g(x, "card") for x in g(s, "landed")}
    q = g(s, "queue")
    q_order = g(q, "order")
    building = []
    review = []
    for c in g(s, "belt"):
        ld = g(c, "landed") is True
        st = g(c, "step")
        if (not ld and st != "review") or (ld and g(c, "card") not in today_cards):
            building.append({
                "card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"), "title": g(c, "title"),
                "step": st, "followup": g(c, "followup") is True, "landed": ld,
                "waitsOn": g(c, "waitsOn"), "gaveWay": g(c, "gaveWay"),
                "gaveWayFixing": g(c, "gaveWayFixing") is True, "stepAt": g(c, "stepAt"),
                "pickedAt": g(c, "pickedAt"), "files": g(c, "track", "files"), "tests": g(c, "track", "tests"),
                "usd": g(c, "usd"), "estimate": g(c, "estimate") is True, "reading": g(c, "reading"),
                "atEnd": g(c, "atEnd") is True, "reason": g(c, "track", "reason"), "stays": _stays(c),
                "doneWhen": g(c, "doneWhen"), "split": g(c, "split"), "seats": g(c, "seats"),
                "stalls": _opt_field(c, "stalls", 0), "beyond": g(c, "beyond"),
            })
        elif not ld and st == "review":
            review.append({
                "card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"), "title": g(c, "title"),
                "review": g(c, "review"), "of": g(c, "of"), "followup": g(c, "followup") is True,
                "gaveWay": g(c, "gaveWay"), "gaveWayFixing": g(c, "gaveWayFixing") is True,
                "stepAt": g(c, "stepAt"), "pickedAt": g(c, "pickedAt"), "usd": g(c, "usd"),
                "estimate": g(c, "estimate") is True, "reading": g(c, "reading"),
                "atEnd": g(c, "atEnd") is True, "stays": _stays(c), "doneWhen": g(c, "doneWhen"),
                "split": g(c, "split"), "seats": g(c, "seats"), "stalls": _opt_field(c, "stalls", 0),
                "beyond": g(c, "beyond"),
            })
    waiting = [
        {"card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"), "title": g(c, "title"),
         "sentence": g(c, "sentence"), "since": g(c, "since"), "doneWhen": g(c, "doneWhen"),
         "split": g(c, "split"), "seats": g(c, "seats"), "stalls": _opt_field(c, "stalls", 0)}
        for c in g(s, "needsYou", "waiting")
    ]
    given_set = {g(x, "card") for x in each(g(rec, "retried"), True) if isinstance(x, dict)}
    blocked = [
        {"card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"), "title": g(c, "title"),
         "reason": g(c, "reason"), "tail": g(c, "tail"), "since": g(c, "since"),
         "foreman": None if g(c, "card") in given_set else g(c, "foreman"),
         "track": g(c, "track"), "reviews": g(c, "reviews"), "doneWhen": g(c, "doneWhen"),
         "split": g(c, "split"), "seats": g(c, "seats"), "stalls": _opt_field(c, "stalls", 0)}
        for c in g(s, "needsYou", "blocked")
    ]
    landed = [
        {"card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"), "title": g(c, "title"),
         "step": g(c, "step"), "time": g(c, "time"), "start": g(c, "start"), "tookSec": _took(c),
         "pushed": g(c, "pushed"), "track": {"steps": g(c, "track", "steps")},
         "usd": g(c, "usd"), "estimate": g(c, "estimate") is True, "reviews": g(c, "reviews"),
         "batch": g(c, "batch"), "doneWhen": g(c, "doneWhen"), "split": g(c, "split"),
         "sliced": _sliced(c), "seats": g(c, "seats"), "stalls": _opt_field(c, "stalls", 0)}
        for c in g(s, "landed")
    ]
    unp = g(s, "health", "unpushed")
    unpushed = None if unp is None else _few(
        [{"card": g(x, "card"), "issue": g(x, "issue"), "name": g(x, "name"), "title": g(x, "title"),
          "sha": g(x, "sha"), "since": g(x, "since")} for x in unp],
        rec,
    )
    rel_run = next((x for x in each(g(s, "suites"), True) if isinstance(x, dict) and x.get("kind") == "release"), None)
    ad = g(s, "awaitingDeploy")
    lb = g(q, "laneBusy")
    rs = g(s, "health", "runState")
    nm = g(s, "health", "nowMax")
    tu = g(s, "cost", "today")
    te = g(s, "cost", "todayEstimate")
    le = g(s, "landedEstimate")
    return {
        "repo": g(rec, "repo"),
        "repoUrl": g(rec, "repoUrl"),
        "state": g(s, "health", "state"),
        "reason": g(s, "health", "reason"),
        "runState": rs if isinstance(rs, str) else None,
        "nowMax": nm if isnum(nm) else None,
        "todayUsd": tu if isnum(tu) else None,
        "todayEstimate": te if isnum(te) else None,
        "loop": g(s, "health", "loop"),
        "commit": g(s, "health", "commit"),
        "control": g(s, "control"),
        "cap": g(s, "health", "builderCap"),
        "guard": g(s, "health", "guard"),
        "modelSettings": g(s, "modelSettings"),
        "areaPrefix": g(s, "areaPrefix"),
        "limit": _limit_of(s),
        "held": None if g(q, "holding") is None else _few(g(q, "holding"), rec),
        "queue": None if q_order is None else _few(q_order, rec),
        "skipped": None if g(q, "skipped") is None else _few(g(q, "skipped"), rec),
        "waits": None if q_order is None else _few(g(q, "waiting") or [], rec),
        "issuesError": f"GitHub did not list the open issues on {host_name}." if q_order is None else None,
        "building": _few(building, rec),
        "review": _few(review, rec),
        "waiting": _few(waiting, rec),
        "blocked": _few(blocked, rec),
        "landed": _few(landed, rec),
        "today": {"landed": g(s, "landedCount"), "usd": g(s, "landedUsd"), "estimate": (isnum(le) and le > 0)},
        "cards": g(q, "cards"),
        "laneBusy": lb if isinstance(lb, list) else [],
        "awaitingDeploy": None if ad is None else _few(ad, rec),
        "unpushed": unpushed,
        "fullTest": g(s, "fullTest"),
        "landingMerged": g(s, "health", "landingMerged"),
        "packLandAs": g(s, "packLandAs"),
        "packPrMerge": g(s, "packPrMerge"),
        "releaseRun": rel_run,
        "landingPr": g(s, "health", "landingPr"),
        "remoteCi": _remote_ci_of(rec),
        "ahead": g(s, "health", "ahead"),
        "pushing": g(s, "health", "pushing"),
        "pushLast": g(s, "health", "pushLast"),
        "pushError": g(s, "health", "pushError"),
        "githubJobs": g(s, "health", "githubJobs"),
        "open": _open_of(rec),
        "readAt": g(rec, "readAt"),
        "streamLive": g(rec, "live") is True,
        "unreachable": g(rec, "unreachable") is True,
        "issuesNow": (
            g(rec, "issuesNow")
            if g(rec, "live") is True
            and isinstance(g(rec, "issuesNow"), dict)
            and isinstance(g(rec, "issuesNow", "at"), str)
            and isinstance(g(rec, "issuesNow", "issues"), list)
            else None
        ),
    }


def _unpriced(records):
    """The models with no price that a step of any project ran, sorted: one list for the machine, as the prices are."""
    return sorted({x for r in records or [] for x in each(g(r, "snap", "needsYou", "prices", "models"), True) if isinstance(x, str)})


def _rules_of(rec, host_name, sd0, unpriced=()):
    s = g(rec, "snap")
    q = g(s, "queue")
    q_order = g(q, "order")
    sd_snap = g(s, "suiteDefaults")
    sd = dict(sd0) if isinstance(sd0, dict) else {}
    if isinstance(sd_snap, dict):
        for k, v in sd_snap.items():
            if isinstance(v, str) and v != "":
                sd[k] = v
    prices = g(s, "prices")
    if isinstance(prices, dict):
        prices_out = {**prices, "missing": list(unpriced)}
    else:
        prices_out = None
    pc = g(s, "pushCheck")
    lc = g(s, "lintCommands")
    belt = g(s, "belt")
    res = {
        "repo": g(rec, "repo"),
        "repoUrl": g(rec, "repoUrl"),
        "host": host_name,
        "state": g(s, "health", "state"),
        "control": g(s, "control"),
        "cap": g(s, "health", "builderCap"),
        "guard": g(s, "health", "guard"),
        "modelSettings": g(s, "modelSettings"),
        "researchReports": g(s, "researchReports"),
        "accounts": g(s, "accounts"),
        "areaPrefix": g(s, "areaPrefix"),
        "packLandAs": g(s, "packLandAs"),
        "packPrMerge": g(s, "packPrMerge"),
        "packPick": g(s, "packPick"),
        "packSplit": g(s, "packSplit"),
        "healsModels": g(s, "selfheals", "stepModels"),
        "presets": g(s, "presets"),
        "suiteDefaults": sd if sd else None,
        "limit": _limit_of(s),
        "held": None if g(q, "holding") is None else _few(g(q, "holding"), rec),
        "queue": None if q_order is None else _few(q_order, rec),
        "skipped": None if g(q, "skipped") is None else _few(g(q, "skipped"), rec),
        "waits": None if q_order is None else _few((g(q, "waiting") or []) + _kept_waits(s), rec),
        "cards": g(q, "cards"),
        "red": _opt_field(q, "red", []),
        "lanesHeld": unique([g(c, "lane") for c in belt if g(c, "landed") is not True and isnum(g(c, "lane"))]),
        "issuesError": f"GitHub did not list the open issues on {host_name}." if q_order is None else None,
        "building": sum(1 for c in belt if _counted(c)),
        "onBelt": [g(c, "issue") for c in belt if g(c, "landed") is not True],
        "beltSteps": [{"issue": g(c, "issue"), "step": g(c, "step"), "landed": g(c, "landed") is True} for c in belt],
        "splitting": [g(c, "issue") for c in belt if g(c, "landed") is not True and _sliced(c)],
        "blocked": _few([{"card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"),
                          "title": g(c, "title"), "since": g(c, "since")} for c in g(s, "needsYou", "blocked")], rec),
        "forecast": g(s, "forecast"),
        "prices": prices_out,
        "standing": g(s, "standing"),
        "pushCheck": pc if isinstance(pc, bool) else None,
        "remoteCi": _remote_ci_of(rec),
        "packPushCi": ppc if isinstance(ppc := g(s, "packPushCi"), list) and all(isinstance(x, str) for x in ppc) else None,
        "ciWorkflowProtected": g(s, "ciWorkflowProtected") is True,
        "lintCommands": lc if isinstance(lc, list) else None,
        "open": _open_of(rec),
        "readAt": g(rec, "readAt"),
    }
    if isinstance(s, dict):
        for k in ("packReviews", "reviewStops"):
            if k in s:
                res[k] = s[k]
    return res


def _now_of(rec):
    snap = g(rec, "snap")
    if g(snap, "recordsNewer") is not True:
        return None
    rn = g(snap, "recordsNow")
    if not isinstance(rn, dict):
        return None
    bl, wt = rn.get("blocked"), rn.get("waiting")
    if not isinstance(bl, list) or not isinstance(wt, list):
        return None
    return {
        "blocked": [x for x in bl if isinstance(x, dict) and isinstance(x.get("card"), str)],
        "waiting": [x for x in wt if isinstance(x, dict) and isinstance(x.get("card"), str)],
    }


def _part_of(item, rec):
    p = item.get("part")
    if isinstance(p, dict):
        return {"part": p}
    k = item.get("card")
    for src in (each(g(rec, "snap", "belt"), True), each(g(rec, "snap", "queue", "cards"), True)):
        for c in src:
            if not isinstance(c, dict):
                continue
            pins = c.get("pins")
            if c.get("card") == k or (isinstance(pins, list) and k in pins):
                cp = c.get("part")
                if isinstance(cp, dict):
                    return {"part": cp}
    return {}


def _stopped(item, rec):
    title = item.get("title")
    if not isinstance(title, str):
        k = item.get("card")
        title = next((g(c, "title") for c in g(rec, "snap", "belt") if g(c, "card") == k), None)
    base = {
        "card": item.get("card"),
        "issue": item.get("issue"),
        "name": item.get("name"),
        "title": title,
        "since": item.get("since"),
        "fromRecords": True,
        **_part_of(item, rec),
    }
    return _tag(base, rec)


def _push_failed(card):
    if g(card, "landed") is not True:
        return False
    steps = g(card, "track", "steps")
    st5 = g(steps[5], "state") if isinstance(steps, list) and len(steps) > 5 and isinstance(steps[5], dict) else None
    if st5 != "failed":
        return False
    reason = g(card, "track", "reason")
    return not (isinstance(reason, str) and reason.startswith("GitHub did not close the issue"))


def _getpath(obj, path):
    cur = obj
    if not isinstance(path, list):
        return None
    for k in path:
        if cur is None:
            return None
        if isinstance(cur, dict):
            cur = cur.get(k)
        elif isinstance(cur, list) and isnum(k) and int(k) == k:
            idx = int(k)
            cur = cur[idx] if 0 <= idx < len(cur) else None
        else:
            return None
    return cur


def _rounds3(xs):
    return [{"round": x.get("round"), "verdict": x.get("verdict"), "counts": x.get("counts")}
            for x in each(xs, True) if isinstance(x, dict)]


def _track3(t):
    if not isinstance(t, dict):
        return None
    return {"steps": t.get("steps"), "at": t.get("at"), "since": t.get("since"),
            "tests": t.get("tests"), "files": t.get("files")}


def _queue3(snap, rec):
    holding = list(each(g(snap, "queue", "holding"), True))
    h_issues = {g(x, "issue") for x in holding}
    kept = [x for x in _kept_waits(snap) if g(x, "issue") not in h_issues]

    def item(x):
        t = _tag(x, rec)
        return {"repo": t.get("repo"), "issue": t.get("issue"), "title": t.get("title"), "url": t.get("url")}

    return {
        "next": [item(x) for x in g(snap, "queue", "next")],
        "held": [{**item(x), "waitsFor": _opt_field(x, "waitsFor", [])} for x in holding + kept],
        "waiting": [{**item(x), "waitsFor": _opt_field(x, "waitsFor", [])} for x in each(g(snap, "queue", "waiting"), True)],
    }


def _landing_historical(records, repo, n, first):
    own = [r for r in records if g(r, "repo") == repo]
    for r in own:
        for x in each(g(r, "snap", "branches"), True):
            if g(x, "issue") == n and (n != 0 or g(x, "title") == first):
                return {"state": "landed", "card": g(x, "card"), "since": None, "reviews": None}
    for r in own:
        for x in each(g(r, "snap", "cost", "cards"), True):
            if g(x, "issue") == n and (n != 0 or g(x, "title") == first) and g(x, "state") in ("landed", "closed"):
                return {"state": "landed", "card": g(x, "card"), "since": None, "reviews": None}
    return {"state": "none"}


def _landing(lane, repo, records, belt, waiting, blocked, landed):
    if records is None:
        return None
    ah = g(lane, "ahead")
    if not truth(g(lane, "present")) or (0 if ah is None else ah) == 0:
        return {"state": "none"}
    br = g(lane, "branch")
    pat = r"^c[0-9]{8}T[0-9]{6}-" + re.escape(re.sub(r"[^A-Za-z0-9]", "-", repo)) + r"-(?<n>[1-9][0-9]{0,8})$"
    m = capture(br if isinstance(br, str) else "", pat)
    n = int(m["n"]) if m and m["n"] is not None else 0
    first = g(lane, "first")

    def match(x):
        return g(x, "repo") == repo and g(x, "issue") == n and (n != 0 or g(x, "title") == first)

    hit = next((x for x in belt if match(x) and g(x, "landed") is not True), None)
    if hit is not None:
        return {"state": "belt", "card": g(hit, "card"), "step": g(hit, "step"),
                "review": g(hit, "review"), "of": g(hit, "of"), "since": g(hit, "stepAt")}
    hit = next((x for x in waiting if match(x)), None)
    if hit is not None:
        return {"state": "waiting", "card": g(hit, "card"), "reason": g(hit, "sentence"), "since": g(hit, "since")}
    hit = next((x for x in blocked if match(x)), None)
    if hit is not None:
        return {"state": "blocked", "card": g(hit, "card"), "reason": g(hit, "reason"),
                "tail": g(hit, "tail"), "since": g(hit, "since"), "repoUrl": g(hit, "repoUrl")}
    hit = next((x for x in landed if match(x)), None)
    if hit is not None:
        return {"state": "landed", "card": g(hit, "card"), "since": g(hit, "time"), "reviews": g(hit, "reviews")}
    return _landing_historical(records, repo, n, first)


def _runs_of(runs, rec):
    if not isinstance(runs, list):
        return runs
    out = []
    for x in runs:
        cs = g(x, "card")
        m = capture(cs, ISSUE_TAIL_RX) if isinstance(cs, str) else None
        iss = int(m["n"]) if m and m["n"] is not None else None
        out.append(_tag({**x, "issue": iss}, rec))
    return out


def _test_file_row(f, rec, oi):
    if not isinstance(f, dict):
        return f
    nf = dict(f)
    nf["runs"] = _runs_of(nf.get("runs"), rec)
    if isinstance(nf.get("failures"), list):
        nf["failures"] = [_tag(x, rec) if isinstance(x, dict) else x for x in nf["failures"]]
    if isinstance(nf.get("optimize"), list):
        opt_out = []
        for x in nf["optimize"]:
            if isinstance(x, dict):
                tx = _tag(x, rec)
                if oi is not None and tx.get("state") == "open" and tx.get("issue") not in oi:
                    tx = {**tx, "state": "closed"}
                opt_out.append(tx)
            else:
                opt_out.append(x)
        nf["optimize"] = opt_out
    return nf


def _heals_batched(sh):
    if not isinstance(sh, dict):
        return None
    hb = {}
    if isinstance(sh.get("batched"), dict):
        hb.update(sh["batched"])
    db = g(sh, "docs", "batched") if isinstance(sh.get("docs"), dict) else None
    if isinstance(db, dict):
        hb.update(db)
    for x in each(sh.get("dropped"), True):
        dr = x.get("dropped") if isinstance(x, dict) else None
        if (isinstance(x, dict) and isinstance(x.get("id"), str) and isinstance(dr, dict)
                and dr.get("why") == "fixed" and _id_ok(dr.get("batch")) and _id_ok(dr.get("filed"))):
            hb[x["id"]] = dr["filed"]
    return hb


def _tests_of(rec):
    sh = g(rec, "snap", "selfheals")
    entries = g(sh, "entries")
    oi_raw = g(rec, "snap", "open", "issues")
    oi = {g(x, "issue") for x in oi_raw} if isinstance(oi_raw, list) else None
    tests = g(rec, "snap", "tests")
    if not isinstance(tests, dict):
        tests_out = None
    elif isinstance(tests.get("files"), list):
        tests_out = {**tests, "files": [_test_file_row(f, rec, oi) for f in tests["files"]]}
    else:
        tests_out = tests
    ta = g(rec, "snap", "testActions")
    ta_out = ({"limit": ta.get("limit"), "actions": ta.get("actions"),
               "models": ta.get("models"), "debug": ta.get("debug")} if isinstance(ta, dict) else None)
    ctl = g(rec, "snap", "control")
    ms = g(rec, "snap", "modelSettings")
    clis = (g(ms, "judge", "clis") or g(ms, "reviewer", "clis")) if isinstance(ms, dict) else None
    fl = g(rec, "snap", "flaky")
    tm = g(rec, "snap", "testMap")
    return {
        "repo": g(rec, "repo"),
        "repoUrl": g(rec, "repoUrl"),
        **({"testSummary": g(rec, "snap", "testSummary"), "testsRev": g(rec, "snap", "partRevs", "tests")}
           if g(rec, "snap", "partRevs", "tests") and "tests" not in rec["snap"] else {}),
        "tests": tests_out,
        "testActions": ta_out,
        "control": ctl if isinstance(ctl, dict) else None,
        "clis": clis if isinstance(clis, dict) else None,
        "flaky": fl if isinstance(fl, list) else None,
        "testMap": tm if isinstance(tm, dict) else None,
        "healsOpen": [g(x, "id") for x in entries if isinstance(g(x, "id"), str)] if isinstance(entries, list) else g(sh, "openIds"),
        "healsBatched": _heals_batched(sh),
    }


def _inforce(obj):
    if not isinstance(obj, dict):
        return None
    return {"model": obj.get("model"), "effort": obj.get("effort"), "cli": obj.get("agent")}


def _dayusd(rec):
    v = g(rec, "snap", "health", "machine", "dayUsd")
    return v if isnum(v) else 0
