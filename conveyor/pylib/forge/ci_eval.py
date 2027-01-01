# SPDX-License-Identifier: Apache-2.0
"""Pure HTTP response parsing and fail-closed CI check evaluation helpers for GitHubForge.ci_state()."""
from __future__ import annotations

import re
from datetime import datetime
from typing import Any

CI_PENDING_STATUSES = frozenset({"queued", "in_progress", "waiting", "requested", "pending"})
CI_RED_CONCLUSIONS = frozenset({
    "failure", "cancelled", "timed_out", "action_required",
    "stale", "skipped", "neutral", "startup_failure",
})
CI_RATE_LIMIT_MARKERS = ("api rate limit", "secondary rate limit", "http 429", "too many requests")
CI_PERM_MARKERS = ("http 403", "http 404", "resource not accessible", "not found")
CI_PAT_NOTE = (
    "private-repo check runs require a classic PAT or OAuth repo scope or GitHub App Checks: Read "
    "(GitHub and GHES 3.19 do not support fine-grained PATs for check runs)"
)


def parse_http_response(stdout: str) -> tuple[int | None, dict[str, str], str]:
    """Parse optional HTTP response headers from `gh api -i` stdout into (status, headers, body)."""
    text = stdout or ""
    status: int | None = None
    headers: dict[str, str] = {}
    while text.startswith("HTTP/"):
        sep = "\r\n\r\n" if "\r\n\r\n" in text else ("\n\n" if "\n\n" in text else "")
        if not sep:
            break
        raw_head, body = text.split(sep, 1)
        lines = [ln.rstrip("\r") for ln in raw_head.split("\n")]
        m = re.match(r"HTTP/\S+\s+(\d{3})", lines[0])
        if not m:
            break
        status = int(m.group(1))
        headers = {}
        for ln in lines[1:]:
            if ":" not in ln:
                continue
            k, v = ln.split(":", 1)
            kl, vs = k.strip().lower(), v.strip()
            headers[kl] = f"{headers[kl]}, {vs}" if kl in headers and kl == "link" else vs
        text = body
        if not (100 <= status < 200) and not text.startswith("HTTP/"):
            break
    return status, headers, text


def has_next_page(link_header: str) -> bool:
    """Return True when a GitHub Link header advertises rel=next."""
    return bool(re.search(r';\s*rel="?next"?(?:\s*,|\s*;|\s*$)', link_header, re.IGNORECASE))


def is_ci_rate_limit(status: int | None, text: str) -> bool:
    """Return True when an API response represents an HTTP 429 or GitHub rate-limit refusal."""
    low = text.lower()
    return status == 429 or any(m in low for m in CI_RATE_LIMIT_MARKERS)


def is_ci_perm_error(status: int | None, text: str) -> bool:
    """Return True when an API response represents an HTTP 403 or 404 permission error."""
    low = text.lower()
    return status in (403, 404) or any(m in low for m in CI_PERM_MARKERS)


def parse_ci_time(raw: object) -> float:
    """Parse an ISO-8601 timestamp string to UTC epoch seconds, or 0.0 when missing/invalid."""
    if not isinstance(raw, str) or not raw:
        return 0.0
    try:
        return datetime.fromisoformat(raw).timestamp()
    except ValueError:
        return 0.0


def ci_unavailable(ref: str, reason: str, checks: list[dict[str, Any]] | None = None, url: str = "") -> dict[str, Any]:
    """Build a normalized fail-closed unavailable CI state payload."""
    return {"sha": ref, "state": "unavailable", "checks": list(checks or []), "reason": reason, "url": url}


def eval_check_run(run: dict[str, Any]) -> tuple[str, str | None, str]:
    """Map a GitHub check run dict to (normalized_state, conclusion, status_label)."""
    status = run.get("status")
    conclusion = run.get("conclusion")
    if status == "completed" and conclusion == "success":
        return "green", "success", "completed"
    if status in CI_PENDING_STATUSES:
        return "pending", conclusion if isinstance(conclusion, str) else None, str(status)
    if status == "completed" and conclusion in CI_RED_CONCLUSIONS:
        return "red", str(conclusion), "completed"
    return "unavailable", conclusion if isinstance(conclusion, str) else None, str(status or "unknown")


def eval_status_state(raw: object) -> str:
    """Map a GitHub commit status state string to normalized CI state."""
    if raw == "success":
        return "green"
    if raw == "pending":
        return "pending"
    if raw in ("failure", "error"):
        return "red"
    return "unavailable"


def evaluate_ci_results(
    ref: str,
    clean_names: list[str],
    runs_by_name: dict[str, list[dict[str, Any]]],
    statuses: list[dict[str, Any]],
) -> dict[str, Any]:
    """Evaluate collected check runs and commit statuses against configured names (fail-closed)."""
    checks: list[dict[str, Any]] = []
    for name in clean_names:
        found = False
        latest_runs: dict[tuple[str, Any, str], tuple[tuple[int, float], dict[str, Any]]] = {}
        ambig: list[dict[str, Any]] = []
        for run in runs_by_name[name]:
            if run.get("name") != name:
                continue
            found = True
            app = run.get("app")
            slug = (
                app.get("slug").strip()
                if isinstance(app, dict) and isinstance(app.get("slug"), str) and app["slug"].strip()
                else None
            )
            app_id = (
                app.get("id")
                if isinstance(app, dict) and isinstance(app.get("id"), int) and not isinstance(app.get("id"), bool) and app["id"] > 0
                else None
            )
            run_id = run.get("id")
            valid_id = isinstance(run_id, int) and not isinstance(run_id, bool) and run_id > 0
            url = run.get("html_url") if isinstance(run.get("html_url"), str) else ""
            if (slug is None and app_id is None) or not valid_id:
                ambig.append({
                    "name": name, "kind": "check_run", "state": "unavailable",
                    "status": "ambiguous producer identity" if (slug is None and app_id is None) else "invalid run id",
                    "conclusion": None, "producer": slug or (str(app_id) if app_id is not None else ""),
                    "id": run_id if valid_id else None, "url": url,
                })
                continue
            state, conclusion, st_label = eval_check_run(run)
            ts = parse_ci_time(run.get("completed_at")) or parse_ci_time(run.get("started_at")) or parse_ci_time(run.get("created_at"))
            key = ("slug", slug, name) if slug is not None else ("id", app_id, name)
            entry = {
                "name": name, "kind": "check_run", "state": state, "status": st_label,
                "conclusion": conclusion, "producer": slug or str(app_id), "id": run_id, "url": url,
            }
            order = (run_id, ts)
            if key not in latest_runs or order >= latest_runs[key][0]:
                latest_runs[key] = (order, entry)
        for _order, entry in latest_runs.values():
            checks.append(entry)
        checks.extend(ambig)
        name_low = name.lower()
        latest_st: tuple[tuple[float, int, int], dict[str, Any]] | None = None
        for idx, st in enumerate(statuses):
            ctx = st.get("context")
            if not isinstance(ctx, str) or ctx.lower() != name_low:
                continue
            found = True
            raw_state = st.get("state")
            sid = st.get("id")
            sid_int = sid if isinstance(sid, int) and not isinstance(sid, bool) else 0
            ts = parse_ci_time(st.get("updated_at")) or parse_ci_time(st.get("created_at"))
            url = st.get("target_url") if isinstance(st.get("target_url"), str) else ""
            order = (ts, sid_int, -idx)
            entry = {
                "name": name, "kind": "status", "state": eval_status_state(raw_state),
                "status": str(raw_state or "unknown"), "conclusion": None,
                "producer": ctx, "id": sid_int or None, "url": url,
            }
            if latest_st is None or order >= latest_st[0]:
                latest_st = (order, entry)
        if latest_st is not None:
            checks.append(latest_st[1])
        if not found:
            checks.append({
                "name": name, "kind": "check", "state": "missing", "status": "missing",
                "conclusion": None, "producer": "", "id": None, "url": "",
            })
    return summarize_ci(ref, checks)


def summarize_ci(ref: str, checks: list[dict[str, Any]]) -> dict[str, Any]:
    """Compute overall CI state (red > unavailable > pending > missing > green), reason, and URL."""
    states = {c["state"] for c in checks}
    for cand in ("red", "unavailable", "pending", "missing"):
        if cand in states:
            overall = cand
            break
    else:
        overall = "green" if checks else "missing"
    bad = [c for c in checks if c["state"] != "green"]
    if overall == "green":
        reason = f"all {len(checks)} check(s) passed"
    else:
        parts = []
        for c in bad:
            detail = c.get("conclusion") or c.get("status") or c["state"]
            if c.get("producer"):
                parts.append(f"{c['name']} ({c['producer']}: {detail})")
            else:
                parts.append(f"{c['name']} ({detail})")
        reason = ", ".join(parts) if parts else f"CI state is {overall}"
    link = [c for c in bad if c["state"] == "red"] or bad or checks  # the URL of a red result is never a pending run's
    url = next((c["url"] for c in link if c.get("url")), "")
    return {"sha": ref, "state": overall, "checks": checks, "reason": reason, "url": url}
