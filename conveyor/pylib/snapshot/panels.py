# SPDX-License-Identifier: Apache-2.0
"""Assemble all 15 Board panel payloads in one stdlib-only Python call.

Usage:
  python3 -S -m pylib.snapshot.panels --mode full --conv <p> --lim <p> --dec <p> --lanes <p> --fm <p>
      --kinds <p> --ctl0 <p> --at <iso> [--upd-file <p>] [--conveyor-upd-file <p>] [--dismissed-file <p>]
      [--cli-versions-file <p>] [--board-root <p>] [--fnt <json>] [--inst <s>] [--idle <n|null>]
      [--local-day <YYYY-MM-DD>] [--limit]
  python3 -S -m pylib.snapshot.panels --mode history --conv <p> --lim <p> --at <iso>

In --limit mode, prints two lines matching `dashboard_panels.sh panels limit`:
  line 1: {limit, projection}
  line 2: {updatedAt, idleCycleSec, panels}
Output uses views.enc() (via jqv.enc) so compact JSON matches jq -c byte for byte.
"""
from __future__ import annotations

import argparse
import os
import re
import stat
import sys

from ..control.seats import resolve_cli
from .healthin import HEX_COMMIT, plugin_version
from .jqv import (
    JqError,
    add,
    each,
    enc,
    fromdate,
    fromdate_or,
    g,
    isnum,
    loads,
    max_by,
    truth,
)
from .panels_hist import (
    _codex_limit_summary,
    _health_limit,
    _issue_key,
    _landed_cards,
    _link,
    _panel_cost,
    _panel_declined,
    _panel_landed,
    _panel_metrics,
    _skips,
    _tag,
    _total,
    build_history_panels,
    iso_epoch,
)
from .panels_views import (
    _accounts_of,
    _board_of,
    _cardcap,
    _counted,
    _dayusd,
    _few,
    _getpath,
    _given,
    _idle,
    _inforce,
    _landing,
    _limits_of,
    _mstate,
    _now_of,
    _opt_field,
    _pause_until,
    _push_failed,
    _queue3,
    _remote_ci_of,
    _rounds3,
    _rules_of,
    _slots,
    _stopped,
    _tests_of,
    _track3,
)

INST_HEX_RX = re.compile(r"[0-9a-f]{12}")
FULL_HEX_RX = re.compile(r"[0-9a-f]{40}")


def _collect_live_needs(records):
    waiting, blocked, behind = [], [], []
    for r in (records or []):
        now = _now_of(r)
        nw_w = {x["card"] for x in now["waiting"]} if now is not None else None
        nw_b = {x["card"] for x in now["blocked"]} if now is not None else None
        snap_w = g(r, "snap", "needsYou", "waiting")
        snap_b = g(r, "snap", "needsYou", "blocked")
        waiting.extend(_skips(_tag(x, r), r) for x in snap_w if nw_w is None or g(x, "card") in nw_w)
        for x in snap_b:
            if nw_b is None or g(x, "push") is True or g(x, "card") in nw_b:
                lp_num = g(r, "snap", "health", "landingPr", "number")
                item = {**x, "landingPr": g(r, "snap", "health", "landingPr"), "remoteCi": _remote_ci_of(r)} if g(x, "push") is True and lp_num else x
                blocked.append(_skips(_tag(item, r), r))
        if now is not None:
            sw_ids = {g(x, "card") for x in snap_w}
            sb_ids = {g(x, "card") for x in snap_b}
            waiting.extend({**_stopped(x, r), "sentence": x.get("sentence")} for x in now["waiting"] if x["card"] not in sw_ids)
            for x in now["blocked"]:
                if x["card"] not in sb_ids:
                    row = {**_stopped(x, r), "reason": x.get("reason"), "tail": None}
                    if "waitsOn" in x and (isinstance(x["waitsOn"], str) or x["waitsOn"] is None):
                        row["waitsOn"] = x["waitsOn"]
                    blocked.append(row)
            bld = g(r, "snap", "recordsNow", "building")
            behind.append({"repo": g(r, "repo"), "at": g(r, "snap", "snapshotAt"), "building": bld if isnum(bld) else 0})
    return waiting, blocked, behind


def _opened_rows(records):
    out = []
    for r in (records or []):
        covered = {x.get("issue") for x in each(g(r, "snap", "needsYou", "covered"), True)}
        for h in each(g(r, "snap", "open", "held"), True):
            if not isinstance(h, dict) or h.get("issue") in covered or g(h, "by", "role") not in ("collaborator", "outside"):
                continue
            reasons = each(h.get("reasons"), True)
            if not any(isinstance(x, dict) and x.get("kind") == "you" and x.get("split") is not True for x in reasons):
                continue
            t = _tag(h, r)
            out.append({
                "repo": t.get("repo"), "url": t.get("url"), "issue": t.get("issue"),
                "title": t.get("title"), "priority": t.get("priority"), "by": t.get("by"),
                "from": t.get("from"),
                "holds": [x["label"] for x in reasons if isinstance(x, dict) and x.get("kind") == "label" and isinstance(x.get("label"), str)],
            })
    return out


def _needs_extras(records):
    tests_mt, engines, test_rules, prices_ny, unserved = [], [], [], [], []
    for r in (records or []):
        mt = g(r, "snap", "mainTest")
        if isinstance(mt, dict):
            t = _tag(mt, r)
            tests_mt.append({"repo": t.get("repo"), "issue": t.get("issue"), "url": t.get("url"),
                             "cases": t.get("cases"), "from": t.get("from"), "to": t.get("to"), "since": t.get("since")})
        eng = g(r, "snap", "needsYou", "engine")
        if isinstance(eng, dict):
            t = _tag(eng, r)
            engines.append({"repo": t.get("repo"), "triage": t.get("triage"), "commit": t.get("commit"),
                            "reason": t.get("reason"), "since": t.get("since"),
                            **({"packNotice": True} if t.get("packNotice") else {})})
        tr = g(r, "snap", "needsYou", "testRules")
        if isinstance(tr, dict):
            t = _tag(tr, r)
            test_rules.append({"repo": t.get("repo"), "triage": t.get("triage"), "time": t.get("time"),
                               "matched": t.get("matched"), "cap": t.get("cap")})
        pr = g(r, "snap", "needsYou", "prices")
        if isinstance(pr, dict) and isinstance(pr.get("models"), list) and pr["models"]:
            t = _tag(pr, r)
            prices_ny.append({"repo": t.get("repo"), "triage": t.get("triage"), "models": t.get("models")})
        for x in each(g(r, "snap", "queue", "unserved"), True):
            if isinstance(x, dict) and isinstance(x.get("kind"), str) and isnum(x.get("count")) and x["count"] > 0:
                t = _tag(x, r)
                unserved.append({"repo": t.get("repo"), "kind": t.get("kind"), "count": t.get("count")})
    return tests_mt, engines, test_rules, prices_ny, unserved


def _kind_entries(records, kinds):
    entries = {}
    for k in kinds:
        path = k.get("from")
        rows = []
        for r in (records or []):
            val = _getpath(g(r, "snap"), path)
            for item in (val if isinstance(val, list) else [val]):
                if not isinstance(item, dict):
                    continue
                t = _tag(item, r)
                row = {"repo": t.get("repo"), "triage": t.get("triage"), "url": t.get("url"),
                       "card": t.get("card"), "issue": t.get("issue"), "name": t.get("name"),
                       "title": t.get("title"), "reason": t.get("reason"), "since": t.get("since")}
                if "label" in item:
                    row["label"] = item["label"]
                if k["kind"] == "covered":
                    row.update(sha=t["sha"], repoUrl=t["repoUrl"], priority=t["priority"])
                if "dependency" in item:
                    row["dependency"] = item["dependency"]
                    row["direct"] = item.get("direct")
                rows.append(row)
        entries[k["kind"]] = rows
    return entries


def _panel_needs(records, cerr, dec, kinds, belt, waiting, blocked, behind):
    if records is None and g(dec, "decisions") is None:
        return {"error": f"Nothing could be read. Cards: {cerr}. Decisions: {g(dec, 'error')}.", "data": None}
    before = (
        None if records is None or any(not isinstance(g(r, "snap", "needsYou", "before"), list) for r in records)
        else [_tag(x, r) for r in records for x in g(r, "snap", "needsYou", "before")]
    )
    retrying = []
    for c in belt:
        if not _push_failed(c):
            continue
        fx = next((x for x in belt
                   if g(x, "repo") == g(c, "repo") and g(x, "landed") is not True
                   and g(x, "parent") == g(c, "issue") and isnum(g(c, "issue")) and g(c, "issue") > 0), None)
        row = {"repo": g(c, "repo"), "card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"),
               "title": g(c, "title"), "url": g(c, "url"), "fix": g(fx, "issue") if fx is not None else None}
        if fx is not None:
            fk = _issue_key(fx)
            if fk is not None:
                row["fixKey"] = fk
            if "issueUrl" in fx:
                fu = fx.get("issueUrl")
                row["fixUrl"] = fu if isinstance(fu, str) and fu else None
        retrying.append(row)
    tests_mt, engines, test_rules, prices_ny, unserved = _needs_extras(records)
    steered_rec = next((r for r in (records or []) if g(r, "steered")), None)
    return {
        "error": None,
        "data": {
            "cards": None if records is None else {
                "waiting": waiting, "blocked": blocked, "before": before,
                "pipeline": [_tag(x, r) for r in records for x in each(g(r, "snap", "needsYou", "pipeline"), True)],
                "farDeps": [_tag(x, r) for r in records for x in each(g(r, "snap", "needsYou", "farDeps"), True)],
                "asks": [_tag(x, r) for r in records for x in each(g(r, "snap", "needsYou", "asks"), True)],
                "opened": _opened_rows(records),
            },
            "cardsError": cerr,
            "behind": [{"repo": b["repo"], "at": b["at"]} for b in behind],
            "tests": tests_mt,
            "engines": engines,
            "testRules": test_rules,
            "prices": prices_ny,
            "unserved": unserved,
            "autopilot": g(steered_rec, "snap", "autopilot") if steered_rec is not None else None,
            "byRepo": {g(r, "repo"): {"autopilot": g(r, "snap", "autopilot")} for r in (records or [])},
            "kinds": kinds,
            "entries": _kind_entries(records, kinds),
            "decisions": g(dec, "decisions"),
            "decisionsError": g(dec, "error"),
            "retrying": retrying,
            "retried": [
                {"repo": g(r, "repo"), "card": g(x, "card"), "issue": g(x, "issue"), "held": g(x, "held") is True}
                for r in (records or []) for x in each(g(r, "retried"), True)
                if isinstance(x, dict) and isinstance(x.get("card"), str)
            ],
        },
    }


def _panel_belt(records, cerr, belt, landed, behind):
    if records is None:
        return {"error": cerr, "data": None}
    landed_keys = {(g(x, "repo"), g(x, "card")): x for x in landed}
    belt_cards = [c for c in belt if not (_push_failed(c) and (g(c, "repo"), g(c, "card")) in landed_keys)]
    behind_map = {b["repo"]: b["building"] for b in behind}
    bld_count = (
        add([behind_map[g(r, "repo")] if g(r, "repo") in behind_map
             else sum(1 for c in belt if g(c, "repo") == g(r, "repo") and _counted(c))
             for r in records])
        if behind else None
    )
    pushes, followups, by_repo, snapshots = [], [], {}, []
    for r in records:
        s, p = g(r, "snap"), g(r, "repo")
        if g(s, "snapshotAt") and g(r, "readAt"):
            snapshots.append({"repo": p, "at": r["readAt"], "every": g(s, "snapshotEvery"),
                              "building": g(s, "summaryBuilding") is True,
                              "failed": g(s, "snapshotFailed") is not None, "down": g(r, "live") is False})
        unp, ft, lp, cr = g(s, "health", "unpushed"), g(s, "fullTest"), g(s, "health", "landingPr"), g(s, "checkRun")
        details = []
        for x in unp or []:
            c = landed_keys.get((p, g(x, "card")))
            if c:
                details.append({**{k: g(c, k) for k in ("card", "name", "title", "time", "usd", "estimate")},
                                "track": {"steps": g(c, "track", "steps")}})
        pushes.append({
            "unreachable": g(r, "unreachable") is True,
            "landed": details, "pushing": g(s, "health", "pushing"), "pushError": g(s, "health", "pushError"),
            "fullTest": g(s, "fullTest"),
            "control": {key: g(s, "control", key) for key in ("rules", "landAs", "prMerge", "pushCi")},
            "packLandAs": g(s, "packLandAs"), "packPrMerge": g(s, "packPrMerge"), "remoteCi": _remote_ci_of(r),
            "landingMerged": g(s, "health", "landingMerged"),
            "repo": p, "lastPushAt": g(r, "lastPushAt"),
            "unpushed": None if unp is None else _few(
                [{"card": g(x, "card"), "issue": g(x, "issue"), "name": g(x, "name"),
                  "sha": g(x, "sha"), "since": g(x, "since"), **(g(s, "pushLandings", g(x, "card")) or {}),
                  "title": g(s, "pushLandings", g(x, "card"), "title") or g(x, "title")}
                 for x in unp], r),
            "suite": None if ft is None else ("running" if g(ft, "running") is not None else g(ft, "last", "state")),
            "landingPr": {key: g(lp, key) for key in ("number", "cards", "url")} if isnum(g(lp, "number")) else None,
            "checkRun": {"name": g(cr, "name"), "done": g(cr, "done"), "all": g(cr, "all"),
                         "failed": _opt_field(g(cr, "counts"), "failed", 0)}
            if isnum(g(cr, "done")) and isnum(g(cr, "all")) else None,
        })
        followups.append({
            "repo": p,
            "cards": [
                {"card": x.get("card"), "cardKind": x.get("cardKind"), "held": x.get("held") is True,
                 "rule": x.get("rule"), "waitsFor": x.get("waitsFor") if x.get("waitsFor") is not None else [],
                 "release": x.get("release")}
                for x in each(g(s, "queue", "cards"), True)
                if isinstance(x, dict) and x.get("cardKind") == "followup"
            ],
            "queue": [
                {"issue": x.get("issue"), "followup": x.get("followup")}
                for x in each(g(s, "queue", "order"), True) + each(g(s, "queue", "holding"), True)
                if isinstance(x, dict) and x.get("followup") is True
            ],
        })
        bc = g(s, "health", "builderCap")
        by_repo[p] = {"cap": bc if isnum(bc) else None, "building": behind_map.get(p)}
    return {
        "error": None,
        "data": {"cards": belt_cards, "cap": _cardcap(records), "building": bld_count,
                 "snapshots": snapshots,
                 "behind": [{"repo": b["repo"], "at": b["at"]} for b in behind],
                 "pushes": pushes, "followups": followups, "byRepo": by_repo},
    }


def _belt3d_card(c):
    tr = g(c, "track")
    if isinstance(tr, dict):
        recs3 = []
        for x in each(tr.get("records"), True):
            if not isinstance(x, dict):
                continue
            row = {"name": x.get("name"), "at": x.get("at")}
            if isinstance(x.get("reason"), str) and x["reason"].startswith("the Done-when check failed"):
                row["replyCheck"] = True
            recs3.append(row)
        tr_out = {**_track3(tr), "records": recs3}
    else:
        tr_out = None
    lv = g(c, "live")
    return {
        "repo": g(c, "repo"), "card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"),
        "title": g(c, "title"), "url": g(c, "url"), "step": g(c, "step"), "stepAt": g(c, "stepAt"),
        "landed": g(c, "landed") is True, "waitsOn": g(c, "waitsOn"), "usd": g(c, "usd"),
        "estimate": g(c, "estimate") is True, "turns": lv.get("turns") if isinstance(lv, dict) else None,
        "reviews": _rounds3(g(c, "reviews")), "testSkip": g(c, "testSkip"), "track": tr_out,
    }


def _panel_belt3d(records, cerr, host_name, belt, waiting, blocked, landed):
    if records is None:
        return {"error": cerr, "data": None}
    any_q_none = any(g(r, "snap", "queue", "next") is None for r in records)
    b3_by_repo = (
        {g(r, "repo"): {"queue": None if g(r, "snap", "queue", "next") is None else _queue3(g(r, "snap"), r)}
         for r in records}
        if any_q_none else {}
    )
    if any_q_none:
        b3_queue = None
    else:
        qs = [_queue3(g(r, "snap"), r) for r in records]
        b3_queue = {"next": [x for q in qs for x in q["next"]], "held": [x for q in qs for x in q["held"]],
                    "waiting": [x for q in qs for x in q["waiting"]]}
    raw_needs = [
        {**x, "kind": "waiting", "reason": f"Visible change: {g(x, 'sentence') if g(x, 'sentence') is not None else 'no sentence'}"}
        for x in waiting
    ] + [{**x, "kind": "blocked"} for x in blocked]
    return {
        "error": None,
        "data": {
            "repos": [g(r, "repo") for r in records],
            "byRepo": b3_by_repo,
            "belt": [_belt3d_card(c) for c in belt],
            "queue": b3_queue,
            "needs": [
                {"repo": g(x, "repo"), "card": g(x, "card"), "issue": g(x, "issue"), "name": g(x, "name"),
                 "title": g(x, "title"), "url": g(x, "url"), "kind": g(x, "kind"), "reason": g(x, "reason"),
                 "since": g(x, "since"), "reviews": _rounds3(g(x, "reviews")), "usd": g(x, "metrics", "usd"),
                 "estimate": g(x, "metrics", "estimate") is True, "track": _track3(g(x, "track")),
                 "testSkip": g(x, "testSkip")}
                for x in raw_needs
            ],
            "landed": [
                {"repo": g(x, "repo"), "card": g(x, "card"), "issue": g(x, "issue"), "name": g(x, "name"),
                 "title": g(x, "title"), "url": g(x, "url"), "step": g(x, "step"),
                 "split": {"result": g(x, "split", "result")} if isinstance(g(x, "split"), dict) else None,
                 "time": g(x, "time"), "usd": g(x, "usd"), "estimate": g(x, "estimate") is True,
                 "reviews": _rounds3(g(x, "rounds")), "track": _track3(g(x, "track")), "testSkip": g(x, "testSkip")}
                for x in landed
            ],
            "deck": {
                "host": host_name,
                "state": _mstate(records),
                "used": max(sum(1 for c in belt if g(c, "landed") is not True) - _idle(records), 0),
                "cap": _slots(records),
            },
        },
    }


def _health_record(r):
    h = g(r, "snap", "health")
    pg = g(h, "pushing")
    if isinstance(pg, dict):
        pg = {"unknown": pg["unknown"]} if pg.get("unknown") else {"stale": pg.get("stale") is True}
    fl = g(r, "snap", "flaky")
    return {
        "repo": g(r, "repo"), "repoUrl": g(r, "repoUrl"), "lastPushAt": g(r, "lastPushAt"),
        "steered": g(r, "steered"),
        "snapshotAt": g(r, "readAt") if isinstance(g(r, "snap", "snapshotAt"), str) else None,
        "snapshotEvery": g(r, "snap", "snapshotEvery"), "snapshotFailed": g(r, "snap", "snapshotFailed"),
        "fullTest": g(r, "snap", "fullTest"),
        **({"dispatch": h["dispatch"]} if g(h, "dispatch") else {}),
        **({"recordError": h["recordError"]} if g(h, "recordError") else {}),
        "loop": g(h, "loop"), "guard": g(h, "guard"), "state": g(h, "state"),
        "newest": g(h, "newest"), "stuck": g(h, "stuck"), "unpushed": g(h, "unpushed"),
        "pushing": pg if isinstance(pg, dict) else None,
        "pushError": g(h, "pushError"), "pushFailingSince": g(h, "pushFailingSince"),
        "gh": g(h, "gh"), "ghReached": g(h, "ghReached"), "diskFreeKb": g(h, "diskFreeKb"),
        "builderCap": g(h, "builderCap"), "models": g(h, "models"), "cycles": g(h, "cycles"),
        "untimed": g(h, "untimed"), "unchecked": g(h, "unchecked"), "split": g(h, "split"),
        "report": g(h, "report"), "timesPlan": g(h, "timesPlan"), "routes": g(h, "routes"),
        "quarantined": g(h, "quarantined"), "unknownRecords": g(h, "unknownRecords"),
        "serviceOld": g(h, "serviceOld"), "engineStopped": g(h, "engineStopped"),
        "postCheckError": g(h, "postCheckError"),
        "snapshotBuildP95": g(h, "snapshotBuildP95"),
        **({"limitsUnread": True} if not isinstance(g(r, "snap", "limits"), list) else {}),
        **({"queueError": h["queueError"]} if g(h, "queueError") else {}),
        **({"restartWait": h["restartWait"]} if g(h, "restartWait") else {}),
        **({"trackerType": h["trackerType"]} if isinstance(h, dict) and "trackerType" in h else {}),
        **({"trackerHealth": h["trackerHealth"]} if isinstance(h, dict) and "trackerHealth" in h else {}),
        "flaky": [{**x, "url": _link(x, r)} for x in fl] if isinstance(fl, list) else None,
    }


def _panel_health(conv, records, cerr, lim, fm, upd, conv_upd, cli_versions, at_ts=None):
    lim_no_hist = _health_limit(g(lim, "limit"), at_ts)
    plugin_bugs = [
        {"repo": p, "projects": g(f, "projects"), "count": pb,
         "file": g(f, "pluginBugsFile"), "url": g(f, "pluginBugsUrl"),
         "notes": _opt_field(f, "pluginNotes", [])}
        for f in each(g(fm, "foremen"), True)
        for pb in [g(f, "pluginBugs")] if isnum(pb) and pb > 0
        for p in g(f, "projects")
    ]
    return {
        "error": None,
        "data": {
            "host": {"name": g(conv, "host"), "local": g(conv, "local") is True,
                     "reachable": g(conv, "reachable"), "error": cerr},
            "stream": g(conv, "stream"),
            "records": None if records is None else [_health_record(r) for r in records],
            "limit": lim_no_hist,
            "limitError": g(lim, "error"),
            "limits": _limits_of(records),
            "accounts": _accounts_of(records, lim),
            "update": upd,
            "conveyorUpdate": conv_upd,
            "cliVersions": cli_versions,
            "pluginBugs": plugin_bugs,
        },
    }


def _panel_lanes(lanes, cerr, records, belt, waiting, blocked, landed):
    if g(lanes, "error") is not None:
        return {"error": g(lanes, "error"), "data": None}
    lrecs = []
    for lr in g(lanes, "records"):
        fast = g(lr, "fast")
        if isinstance(fast, dict) and truth(fast.get("present")):
            fast = {**fast, "landing": _landing(fast, g(lr, "repo"), records, belt, waiting, blocked, landed)}
        lrecs.append({**lr, "fast": fast})
    return {"error": None, "data": {"records": lrecs, "cardsError": cerr}}


def _machine_project(r, behind_map, dec_list):
    s, p = g(r, "snap"), g(r, "repo")
    q, ny = g(s, "queue"), g(s, "needsYou")
    raw_needs = (
        list(g(ny, "waiting")) + list(g(ny, "blocked"))
        + each(g(ny, "before"), True) + each(g(ny, "pipeline"), True)
        + each(g(ny, "farDeps"), True) + each(g(ny, "shutDeps"), True)
        + each(g(ny, "asks"), True)
    )
    p_needs = _few([{"card": g(x, "card"), "issue": g(x, "issue"), "name": g(x, "name"), "title": g(x, "title")}
                    for x in raw_needs], r)
    p_needs += [{"repo": p, "decision": g(d, "id"), "title": g(d, "question")}
                for d in dec_list if g(d, "repo") == p]
    ms = g(s, "modelSettings")
    if isinstance(ms, dict):
        jo = g(s, "control", "judgeOn")
        judge_m = ({"on": True, **(_inforce(ms.get("judge")) or {"model": None, "effort": None})} if jo is True
                   else {"on": False} if jo is False else None)
        models_out = {"builder": _inforce(ms.get("builder")), "reviewer": _inforce(ms.get("reviewer")), "judge": judge_m}
    else:
        models_out = None
    tlo, te = g(s, "cost", "todayLeftOut"), g(s, "cost", "todayEstimate")
    return {
        "repo": p, "state": g(s, "health", "state"), "reason": g(s, "health", "reason"),
        "loop": g(s, "health", "loop"), "mode": g(s, "control", "mode"), "pauseUntil": g(s, "control", "pauseUntil"),
        "cap": g(s, "health", "builderCap"), "guard": g(s, "control", "guard"),
        "used": behind_map[p] if p in behind_map else sum(1 for c in g(s, "belt") if _counted(c)),
        "needs": p_needs,
        "belt": _few([{"card": g(c, "card"), "issue": g(c, "issue"), "name": g(c, "name"),
                       "title": g(c, "title"), "step": g(c, "step")}
                      for c in g(s, "belt") if g(c, "landed") is not True], r),
        "queue": None if g(q, "order") is None else _few([{"issue": g(x, "issue"), "title": g(x, "title")} for x in g(q, "order")], r),
        "held": None if g(q, "holding") is None else _few([{"issue": g(x, "issue"), "title": g(x, "title")} for x in g(q, "holding")], r),
        "waiting": None if g(q, "waiting") is None else _few([{"issue": g(x, "issue"), "title": g(x, "title")} for x in g(q, "waiting")], r),
        "order": g(s, "control", "order"), "rules": g(s, "control", "rules"), "models": models_out,
        "landedToday": g(s, "landedCount"), "todayUsd": g(s, "cost", "today"),
        "todayLeftOut": tlo if isnum(tlo) else 0, "todayEstimate": te if isnum(te) else 0,
    }


def _fmlive(f, records, fnt):
    projs = list(each(f.get("projects"), True))
    notes = []
    for r in records:
        if g(r, "repo") not in projs:
            continue
        for x in each(g(r, "snap", "needsYou", "blocked"), True):
            fm_note = g(x, "foreman") if isinstance(x, dict) and not _given(x, r) else None
            if not (isinstance(fm_note, dict) and isinstance(fm_note.get("note"), str)):
                continue
            iss, nm, cd = x.get("issue"), x.get("name"), x.get("card")
            lbl = (nm if isinstance(nm, str) and nm != "" else (cd if isinstance(cd, str) else "#0")) if iss == 0 else f"#{iss}"
            notes.append({"repo": g(r, "repo"), "label": lbl, "title": x.get("title"), "ask": fm_note.get("ask") is True})
    note_times = [fnt[p] for p in projs if isinstance(p, str) and isinstance(fnt.get(p), str)]
    w_list = list(each(f.get("waiting"), True)) + [
        f"Foreman has it: {n['repo']}: {n['label']} {n['title']}" for n in notes if not n["ask"]
    ]
    return {**f, "held": f.get("held") is True or bool(notes),
            "lastNoteAt": max(note_times) if note_times else None, "waiting": w_list}


def _panel_machine(conv, records, cerr, dec, fm, fnt, behind, at_ts, local_day, conv_upd):
    if records is None:
        return {"error": cerr, "data": None}
    newest = max_by(records, lambda r: _opt_field(g(r, "snap", "health"), "time", "")) if records else None
    newest_day = g(newest, "snap", "day") if newest is not None else None
    is_local = g(conv, "local") is True

    def is_today(r):
        if g(r, "snap", "day") != newest_day:
            return False
        de = g(r, "snap", "health", "dayEnds")
        e = fromdate_or(de) if isinstance(de, str) else None
        return at_ts < e if e is not None else (g(r, "snap", "day") == local_day if is_local else True)

    dl = _dayusd(newest) if newest is not None else 0
    m_state = _mstate(records)
    if m_state == "running" and dl > 0 and any(
        _dayusd(r) == dl and is_today(r) and g(r, "snap", "health", "state") == "paused by all-projects daily limit"
        for r in records
    ):
        m_state = "paused by all-projects daily limit"
    behind_map = {b["repo"]: b["building"] for b in behind}
    dec_list = list(each(g(dec, "decisions"), True))
    fm_raw = g(fm, "foremen")
    fm_out = [_fmlive(f, records, fnt) for f in fm_raw if isinstance(f, dict)] if isinstance(fm_raw, list) else fm_raw
    used_sum = add([max(sum(1 for c in g(r, "snap", "belt") if g(c, "landed") is not True) - _idle([r]), 0) for r in records]) if records else None
    tlo_sum = [g(r, "snap", "cost", "todayLeftOut") for r in records if isnum(g(r, "snap", "cost", "todayLeftOut"))]
    te_sum = [g(r, "snap", "cost", "todayEstimate") for r in records if isnum(g(r, "snap", "cost", "todayEstimate"))]
    return {
        "error": None,
        "data": {
            "host": g(conv, "host"), "dayUsd": dl, "state": m_state, "pauseUntil": _pause_until(records), "cap": _slots(records), "used": used_sum,
            "todayUsd": _total([g(r, "snap", "cost", "today") for r in records]),
            "todayExact": _total([g(r, "snap", "cost", "todayExact") for r in records if is_today(r)]),
            "todayLeftOut": 0 if not tlo_sum else add(tlo_sum),
            "todayEstimate": 0 if not te_sum else add(te_sum),
            "repos": [g(r, "repo") for r in records],
            "projects": [_machine_project(r, behind_map, dec_list) for r in records],
            "foremen": fm_out, "foremenError": g(fm, "error"),
            "conveyorUpdate": conv_upd,
        },
    }


def _repo_panel(records, cerr, fn, extra=None, after=None, others_extra=None):
    if records is None:
        return {"error": cerr, "data": None}
    steered = next((r for r in records if g(r, "steered")), None)
    return {
        "error": None,
        "data": {
            **({"repo": None} if steered is None else fn(steered)),
            **(extra or {}),
            "repos": [g(r, "repo") for r in records],
            **(after or {}),
            "others": {g(r, "repo"): {**fn(r), **(others_extra or {})} for r in records if not truth(g(r, "steered"))},
        },
    }


def _bench_of(r):
    b, d, ctl = g(r, "snap", "bench"), g(r, "snap", "drift"), g(r, "snap", "control")
    return {"repo": g(r, "repo"), "bench": b if isinstance(b, dict) else None,
            "drift": d if isinstance(d, dict) else None, "guard": ctl.get("guard") if isinstance(ctl, dict) else None}


def _build_full_panels(conv, lim, dec, lanes, fm, kinds, sd0, upd, conv_upd, cli_versions, fnt, at_iso, local_day):
    records, cerr, host_name = g(conv, "records"), g(conv, "error"), g(conv, "host")
    at_ts = fromdate(at_iso)
    belt = [_skips(_tag(c, r), r) for r in (records or []) for c in g(r, "snap", "belt")]
    landed = _landed_cards(records)
    waiting, blocked, behind = _collect_live_needs(records)
    requests = {(x["repo"], x["card"]): x["since"] for f in each(g(fm, "foremen"), True)
                for x in each(g(f, "delivery", "pushRequests"), True)}
    for row in blocked:
        sent = requests.get((row["repo"], row.get("card")))
        if row.get("push") and sent:
            answered = fnt.get("push/" + row["repo"], "")
            row["pushAskedAt"] = sent if sent > answered else None
            if answered >= sent:
                row["pushAnsweredAt"] = answered
    has_cr = records is not None and any(isinstance(g(r, "snap"), dict) and "checkRun" in r["snap"] for r in records)
    runs = (
        {"checkRuns": [{**g(r, "snap", "checkRun"), "repo": g(r, "repo")}
                       for r in records if g(r, "snap", "checkRun") is not None]}
        if has_cr else {}
    )
    cores = next((g(r, "snap", "health", "cores") for r in (records or []) if isinstance(g(r, "snap", "health", "cores"), dict)), None)
    return {
        "needs": _panel_needs(records, cerr, dec, kinds, belt, waiting, blocked, behind),
        "belt": _panel_belt(records, cerr, belt, landed, behind),
        "landed": _panel_landed(records, cerr, landed),
        "release": {"error": cerr, "data": None} if records is None else {
            "error": None,
            "data": {"records": [
                {"repo": g(r, "repo"), "url": g(r, "repoUrl"), "release": g(r, "snap", "release"),
                 "suites": g(r, "snap", "suites"), "suiteMachine": g(r, "snap", "control", "suiteMachine"),
                 "suiteMode": g(r, "snap", "control", "suiteMode"), "remoteCi": _remote_ci_of(r)}
                for r in records
            ]},
        },
        "declined": _panel_declined(records, cerr),
        "belt3d": _panel_belt3d(records, cerr, host_name, belt, waiting, blocked, landed),
        "health": _panel_health(conv, records, cerr, lim, fm, upd, conv_upd, cli_versions, at_ts),
        "lanes": _panel_lanes(lanes, cerr, records, belt, waiting, blocked, landed),
        "cost": _panel_cost(records, cerr, lim),
        "board": _repo_panel(records, cerr, lambda r: _board_of(r, host_name), extra=runs, others_extra=runs),
        "rules": _repo_panel(records, cerr, lambda r: _rules_of(r, host_name, sd0), after={"cores": cores}),
        "tests": _repo_panel(records, cerr, _tests_of),
        "bench": _repo_panel(records, cerr, _bench_of),
        "metrics": _panel_metrics(records, cerr, lim, at_iso),
        "machine": _panel_machine(conv, records, cerr, dec, fm, fnt, behind, at_ts, local_day, conv_upd),
    }


def _read_slurp(path):
    """Read the first JSON value from path (matching jq --slurpfile's [0])."""
    with open(path, encoding="utf-8") as f:
        data = f.read()
    return None if not data.strip() else loads(data)


def _read_regular_json(path, reject_symlink=True):
    if not path:
        return None
    try:
        if reject_symlink:
            fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
            try:
                if not stat.S_ISREG(os.fstat(fd).st_mode):
                    os.close(fd)
                    return None
            except OSError:
                os.close(fd)
                raise
            with os.fdopen(fd, encoding="utf-8") as f:
                raw = f.read()
        else:
            if not os.path.isfile(path):
                return None
            with open(path, encoding="utf-8") as f:
                raw = f.read()
        return loads(raw) if raw.strip() else None
    except (OSError, ValueError):
        return None


def _read_update(path, inst, reject_symlink=False):
    obj = _read_regular_json(path, reject_symlink=reject_symlink)
    if isinstance(obj, dict):
        oi = obj.get("install")
        if ("" if oi is None or oi is False else oi) == inst:
            return obj
    return None


def _read_dismissed(path):
    """Match read_update_dismissed() allowlist in dashboard_service.sh: only {"skipped": str|null}."""
    obj = _read_regular_json(path, reject_symlink=True)
    if not isinstance(obj, dict) or list(obj.keys()) != ["skipped"]:
        return None
    sk = obj["skipped"]
    return sk if isinstance(sk, str) and sk else None


def _hex_commit(val):
    return val if isinstance(val, str) and HEX_COMMIT.fullmatch(val) else None


def _conveyor_update(conv, records, inst, cupd, skipped, board_ver, board_root):
    host_name = g(conv, "host")
    host_commit = next((c for r in (records or []) for c in [g(r, "snap", "health", "machineCommit")] if isinstance(c, str) and c), None)
    host_ver = next((v for r in (records or []) for v in [g(r, "snap", "health", "machineVersion")] if isinstance(v, str) and v), None)
    cur_commit = _hex_commit(g(cupd, "current", "commit")) if isinstance(cupd, dict) else None
    board_commit = None
    if inst:
        base = os.path.basename(board_root.rstrip("/")) if board_root else ""
        if INST_HEX_RX.fullmatch(inst):
            if FULL_HEX_RX.fullmatch(base) and base.startswith(inst):
                board_commit = base
            elif cur_commit is not None and cur_commit.startswith(inst):
                board_commit = cur_commit
            else:
                board_commit = inst
        elif cur_commit is not None:
            board_commit = cur_commit
    ver_drift = isinstance(host_ver, str) and isinstance(board_ver, str) and host_ver != board_ver
    hc = _hex_commit(host_commit)
    bc = _hex_commit(board_commit)
    commit_drift = hc is not None and bc is not None and not (hc.startswith(bc) or bc.startswith(hc))
    if cupd is None:
        for record in records or []:
            update = g(record, "snap", "health", "machineUpdate")
            if isinstance(update, dict):
                cupd = {key: update.get(key) for key in ("policy", "channel", "checkedAt", "latest", "defaultVersion", "error")}
                if isinstance(update.get("launcher"), dict):
                    cupd["launcher"] = update["launcher"]
                    cupd["launcherFromHost"] = True
                break
    return {
        **(cupd if isinstance(cupd, dict) else {}),
        "skipped": skipped,
        "drift": bool(ver_drift or commit_drift),
        "host": {"name": host_name, "version": host_ver, "commit": host_commit},
        "board": {"version": board_ver, "commit": board_commit},
    }


_SEAT_KEYS = ("builder", "reviewer", "judge")
_AG_CLAUDE_GPT_RX = re.compile(r"claude\s+and\s+gpt", re.IGNORECASE)


def _seat_entry(seat):
    if not isinstance(seat, dict):
        return None
    cat = seat.get("models") if isinstance(seat.get("models"), dict) else None
    model = seat.get("model") if isinstance(seat.get("model"), str) else None
    raw_cli = seat.get("agent") or seat.get("cli")
    cli = resolve_cli(cat, model, raw_cli if isinstance(raw_cli, str) else None)
    return (cli, model) if cli or model else None


def _configured_seats(doc):
    """Yield (cli, model) for active seats and belt cards, mirroring usageRows() in belt-rules.js."""
    b = g(doc, "panels", "board", "data")
    parts = [b, *((g(b, "others") or {}).values())] if isinstance(b, dict) else []
    by_repo = {p.get("repo"): p for p in parts if isinstance(p, dict) and isinstance(p.get("repo"), str)}
    seen_repos = set()

    def iter_project(repo, pm, part):
        ms = g(part, "modelSettings") if isinstance(g(part, "modelSettings"), dict) else {}
        pm = pm if isinstance(pm, dict) else {}
        judge_off = g(part, "control", "judgeOn") is False or g(pm, "judge", "on") is False
        for k in _SEAT_KEYS:
            if k == "judge" and judge_off:
                continue
            entry = _seat_entry(ms.get(k) or pm.get(k))
            if entry:
                yield entry
        for k, seat in ms.items():
            if k not in _SEAT_KEYS and isinstance(seat, dict) and (seat.get("agent") or seat.get("cli")):
                entry = _seat_entry(seat)
                if entry:
                    yield entry

    for p in each(g(doc, "panels", "machine", "data", "projects"), True):
        repo = g(p, "repo")
        if not isinstance(repo, str) or not repo:
            continue
        seen_repos.add(repo)
        yield from iter_project(repo, g(p, "models"), by_repo.get(repo))
    for part in parts:
        if not isinstance(part, dict):
            continue
        repo = part.get("repo")
        if isinstance(repo, str) and repo in seen_repos:
            continue
        yield from iter_project(repo, None, part)
    for c in each(g(doc, "panels", "belt", "data", "cards"), True):
        if not isinstance(c, dict):
            continue
        repo = c.get("repo")
        if seen_repos and repo not in seen_repos:
            continue
        for s in (c, *each(g(c, "track", "records"), True)):
            if not isinstance(s, dict):
                continue
            raw_cli = s.get("cli") if isinstance(s.get("cli"), str) else None
            model = s.get("model") if isinstance(s.get("model"), str) else None
            if raw_cli or model:
                yield (resolve_cli(None, model, raw_cli), model)


def _seat_uses_cli(doc, cli):
    return any(c == cli for c, _ in _configured_seats(doc))


def _ag_uses_non_gemini(doc):
    return any(
        c == "antigravity" and isinstance(m, str) and m and not m.lower().startswith("gemini")
        for c, m in _configured_seats(doc)
    )


def _claude_limit_rows(doc):
    """Merge health.accounts.list, health.limits and any uncovered health.limit, matching health-snap.js."""
    hd = g(doc, "panels", "health", "data")
    logins = [x for x in each(g(hd, "accounts", "list"), True) if isinstance(x, dict)]
    limits = [x for x in each(g(hd, "limits"), True) if isinstance(x, dict)]
    hl = g(hd, "limit")
    host_name = None if g(hd, "host", "local") is True else g(hd, "host", "name")
    rows = []

    def add(item, is_limit=False):
        email = item.get("email") if isinstance(item.get("email"), str) and item.get("email") else None
        machine = None if item.get("machine") is None else str(item.get("machine"))
        raw_name = item.get("name") if isinstance(item.get("name"), str) and item.get("name") else None
        name = raw_name or "default"
        listed = [a for a in each(item.get("listedAs"), True) if isinstance(a, str) and a]
        if item.get("default") is True:
            aliases = [None, *listed, *([raw_name] if raw_name and raw_name != "default" else [])]
        else:
            aliases = [raw_name, *listed]
        login_set = {(machine, a) for a in aliases}
        by_email = next((r for r in rows if email and r["email"] == email), None)
        by_login = next((r for r in rows if (login_set & r["logins"]) and (not email or not r["email"] or r["email"] == email)), None)
        if by_email is not None and by_login is not None and by_email is not by_login:
            by_email["logins"].update(by_login["logins"])
            if by_login["error"] and not by_email["error"]:
                by_email["error"] = by_login["error"]
            if isnum(by_login["usedPct"]) and (
                by_email["usedPct"] is None or (iso_epoch(by_login["readAt"]) or 0) > (iso_epoch(by_email["readAt"]) or 0)
            ):
                by_email.update(usedPct=by_login["usedPct"], readAt=by_login["readAt"], reading=by_login["reading"] or "fresh")
                if by_login["resetsAt"]:
                    by_email["resetsAt"] = by_login["resetsAt"]
            elif not by_email["resetsAt"] and by_login["resetsAt"]:
                by_email["resetsAt"] = by_login["resetsAt"]
            rows.remove(by_login)
            cur = by_email
        else:
            cur = by_email or by_login
        if cur is None:
            cur = {"email": email, "account": name, "machine": machine, "logins": set(login_set),
                   "usedPct": None, "resetsAt": None, "readAt": None, "error": None, "reading": None}
            rows.append(cur)
        else:
            cur["logins"].update(login_set)
        if email and not cur["email"]:
            cur["email"] = email
        err = item.get("error")
        if isinstance(err, str) and err and not cur["error"]:
            cur["error"] = err
        at = item.get("readAt") if isinstance(item.get("readAt"), str) else None
        pct = item.get("pct") if is_limit else item.get("usedPct")
        if isnum(pct) and (cur["usedPct"] is None or (iso_epoch(at) or 0) > (iso_epoch(cur["readAt"]) or 0)):
            cur.update(usedPct=pct, readAt=at, reading="fresh")
            if not is_limit and isinstance(item.get("resetsAt"), str):
                cur["resetsAt"] = item["resetsAt"]
        if not cur["resetsAt"] and isinstance(item.get("resetsAt"), str):
            cur["resetsAt"] = item["resetsAt"]

    has_local_login = any(x.get("machine") is None for x in logins)
    for x in logins:
        add(x, is_limit=False)
    for x in limits:
        acct = x.get("account") if isinstance(x.get("account"), str) and x.get("account") else None
        add({"machine": host_name, "name": acct, "default": acct is None, "email": x.get("email"),
             "pct": x.get("pct"), "readAt": x.get("readAt")}, is_limit=True)
    if isinstance(hl, dict) and isnum(hl.get("usedPct")):
        hl_email = g(hl, "account", "email")
        hl_email = hl_email if isinstance(hl_email, str) and hl_email else None
        covered = any(r["email"] == hl_email for r in rows) if hl_email else has_local_login
        if not covered and (hl_email or limits or rows):
            add({"machine": None, "name": None, "default": True, "email": hl_email, "usedPct": hl["usedPct"],
                 "resetsAt": hl.get("resetsAt"), "readAt": hl.get("readAt")}, is_limit=False)
    name_counts = {}
    for r in rows:
        name_counts[r["account"]] = name_counts.get(r["account"], 0) + 1
    for r in rows:
        if name_counts[r["account"]] > 1:
            r["account"] = f"{r['account']} on {r['machine'] or 'this machine'}"
    return rows


def limit_summary(doc):
    """Build line 1 of `panels limit`: {limit, projection[, claude, codex, antigravity]}."""
    hl = g(doc, "panels", "health", "data", "limit")
    lim_out = {k: hl.get(k) for k in ("usedPct", "resetsAt", "readAt", "reading")} if isinstance(hl, dict) else None
    proj = g(doc, "panels", "metrics", "data", "limitProjection")
    out = {"limit": lim_out, "projection": proj if proj is not None else {"ptsPerHour": None, "projectedPct": None, "hoursToReset": None}}
    claude_rows = _claude_limit_rows(doc)
    if claude_rows:
        out["claude"] = [
            {
                "usedPct": r["usedPct"],
                "resetsAt": r["resetsAt"],
                "readAt": r["readAt"],
                "reading": "stale" if r["usedPct"] is None or r["error"] else r["reading"],
                "account": r["account"],
                "error": r["error"],
            }
            for r in claude_rows
        ]
    _codex_limit_summary(out, hl, _seat_uses_cli(doc, "codex"))
    ag = hl.get("antigravity") if isinstance(hl, dict) else None
    if isinstance(ag, dict):
        ag_non_gemini = _ag_uses_non_gemini(doc)
        groups = ag.get("groups") if isinstance(ag.get("groups"), list) else []
        shown = [
            grp for grp in groups
            if isinstance(grp, dict) and isinstance(grp.get("name"), str) and (
                not _AG_CLAUDE_GPT_RX.search(grp["name"])
                or ag_non_gemini
                or (isnum(grp.get("usedPct")) and grp["usedPct"] > 0)
                or (isnum(g(grp, "fiveHour", "usedPct")) and grp["fiveHour"]["usedPct"] > 0)
            )
        ]
        out["antigravity"] = {**ag, "groups": shown}
    elif _seat_uses_cli(doc, "antigravity"):
        out["antigravity"] = {"readAt": None, "installed": False, "error": None, "groups": []}
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description="Assemble Board panel payloads.")
    ap.add_argument("--mode", choices=("full", "history"), required=True)
    ap.add_argument("--conv", required=True)
    ap.add_argument("--lim", required=True)
    ap.add_argument("--at", required=True)
    ap.add_argument("--dec")
    ap.add_argument("--lanes")
    ap.add_argument("--fm")
    ap.add_argument("--kinds")
    ap.add_argument("--ctl0")
    ap.add_argument("--upd-file", default="")
    ap.add_argument("--conveyor-upd-file", default="")
    ap.add_argument("--dismissed-file", default="")
    ap.add_argument("--cli-versions-file", default="")
    ap.add_argument("--board-root", default="")
    ap.add_argument("--fnt", default="{}")
    ap.add_argument("--inst", default="")
    ap.add_argument("--idle", default="null")
    ap.add_argument("--local-day", default="")
    ap.add_argument("--limit", action="store_true")
    args = ap.parse_args(argv)

    try:
        conv = _read_slurp(args.conv)
        lim = _read_slurp(args.lim)
        if args.mode == "history":
            sys.stdout.write(enc({"updatedAt": args.at, "panels": build_history_panels(conv, lim, args.at)}) + "\n")
            return 0
        for name in ("dec", "lanes", "fm", "kinds", "ctl0"):
            if not getattr(args, name):
                sys.stderr.write(f"pylib.snapshot.panels: missing --{name} for full mode\n")
                return 2
        ctl0 = _read_slurp(args.ctl0)
        sd0 = g(ctl0, "defaults", "suiteMachine")
        fnt = loads(args.fnt)
        if not isinstance(fnt, dict):
            raise JqError("fnt must be a JSON object")
        cupd = _read_update(args.conveyor_upd_file, args.inst, reject_symlink=True)
        skipped = _read_dismissed(args.dismissed_file)
        cli_ver_raw = _read_regular_json(args.cli_versions_file, reject_symlink=True)
        cli_versions = cli_ver_raw if isinstance(cli_ver_raw, dict) else None
        board_ver = plugin_version(args.board_root, reject_symlink=True)
        conv_upd = _conveyor_update(conv, g(conv, "records"), args.inst, cupd, skipped, board_ver, args.board_root)
        panels = _build_full_panels(
            conv, lim, _read_slurp(args.dec), _read_slurp(args.lanes), _read_slurp(args.fm),
            _read_slurp(args.kinds), sd0 if isinstance(sd0, dict) else None,
            _read_update(args.upd_file, args.inst), conv_upd, cli_versions, fnt, args.at, args.local_day,
        )
        doc = {"updatedAt": args.at, "idleCycleSec": loads(args.idle), "panels": panels}
        if args.limit:
            sys.stdout.write(enc(limit_summary(doc)) + "\n")
        sys.stdout.write(enc(doc) + "\n")
        return 0
    except (OSError, ValueError, JqError, KeyError, TypeError) as exc:
        sys.stderr.write(f"dashboard: panel assembly failed: {exc}\n")
        return 1


if __name__ == "__main__":
    sys.exit(main())
