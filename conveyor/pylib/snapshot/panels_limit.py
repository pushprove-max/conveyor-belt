# SPDX-License-Identifier: Apache-2.0
"""Build the compact limit.json summary from assembled Board panels."""
from __future__ import annotations

import re

from ..control.seats import acctgroup, resolve_cli
from .jqv import each, g, isnum, iso_epoch
from .panels_hist import _codex_limit_summary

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
        c == "antigravity" and isinstance(m, str) and m and acctgroup(c, m) != "gemini"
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
    """Build line 1 of `panels limit`: {limit, projection[, claude, codex, antigravity, todayCost]}."""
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
    tot = g(doc, "panels", "cost", "data", "sessions", "totals", "today")
    if isinstance(tot, dict):
        out["todayCost"] = {
            "usd": tot.get("usd"),
            "leftOut": int(tot.get("leftOut") or 0),
            "estimate": int(tot.get("estimate") or 0),
            "partial": bool(tot.get("partial")),
            "parts": [
                {"name": p["name"], "usd": p.get("usd"), "leftOut": int(p.get("leftOut") or 0)}
                for p in (tot.get("parts") or [])
                if isinstance(p, dict) and (p.get("usd") or p.get("leftOut") or p.get("partial"))
            ],
        }
    return out
