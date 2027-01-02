# SPDX-License-Identifier: Apache-2.0
"""Run-scoped accepted review skip helpers shared by Code Audit snapshots, live reads, and action lists."""
import json
import re

_SKIP_FP_RE = re.compile(r"[0-9a-f]{64}")
_SKIP_SHA_RE = re.compile(r"[0-9a-f]{40,64}")
_AUDIT_ID_RE = re.compile(r"[0-9a-f]{12}")
UNREADABLE_STORE = "Cannot read the findings store for this audit."


def valid_findings_store(data):
    """Return True when data is a findings store object with valid findings arrays."""
    return (isinstance(data, dict)
            and isinstance(data.get("findings"), list)
            and ("legacyFindings" not in data or isinstance(data["legacyFindings"], list)))


def read_findings_store(path):
    """Read findings.json as (store_dict, error_reason). A missing file returns ({}, None)."""
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return {}, None
    except (OSError, ValueError):
        return {}, UNREADABLE_STORE
    if not valid_findings_store(data):
        return {}, UNREADABLE_STORE
    return data, None


def non_accepted_skips(skipped):
    """Drop accepted review skip decisions (pairId + fingerprint), keeping diagnostic rows."""
    return [c for c in skipped if isinstance(c, dict)
            and not (isinstance(c.get("pairId"), str) and isinstance(c.get("fingerprint"), str))]


def accepted_skip_entries(store, run_id, sha):
    """Return (available, rows, reason) for one run's recorded accepted review skips. Never reads skippedLedger."""
    if not (isinstance(run_id, str) and _AUDIT_ID_RE.fullmatch(run_id)
            and isinstance(sha, str) and _SKIP_SHA_RE.fullmatch(sha)):
        return False, [], "Accepted skip reasons are not recorded for this run."
    by_run = store.get("skippedByRun") if isinstance(store, dict) else None
    if not isinstance(by_run, dict) or run_id not in by_run:
        return False, [], "Accepted skip reasons are not recorded for this run."
    entry = by_run[run_id]
    if not isinstance(entry, dict) or not isinstance(entry.get("items"), dict):
        return False, [], "Accepted skip reasons are not readable for this run."
    if entry.get("sha") != sha:
        return False, [], "Recorded skip reasons do not match this run's revision."
    items = []
    for pid, val in entry["items"].items():
        if not (isinstance(pid, str) and pid and isinstance(val, dict)):
            continue
        fp, reason = val.get("fingerprint"), val.get("reason")
        if not (isinstance(fp, str) and _SKIP_FP_RE.fullmatch(fp)
                and isinstance(reason, str) and reason.strip()
                and val.get("scanSha", sha) == sha):
            continue
        row = {"pairId": pid, "reason": reason, "fingerprint": fp, "scanSha": sha}
        for key in ("location", "detector", "skipCode"):
            s = val.get(key)
            if isinstance(s, str) and s.strip():
                row[key] = s.strip()
        if type(val.get("line")) is int and val["line"] > 0:
            row["line"] = val["line"]
        if isinstance(val.get("skippedAt"), str) and val["skippedAt"]:
            row["skippedAt"] = val["skippedAt"]
        items.append(row)
    items.sort(key=lambda x: (x.get("skippedAt") or "", x.get("line") or 0, x["pairId"]))
    return True, items, None


def audit_skips_meta(store, run, error=None):
    """Compact summary metadata for one run's accepted review skips. Never embeds skip reasons in snapshots."""
    if not isinstance(run, dict):
        return None
    rid, sha = run.get("id"), run.get("commit")
    if not (isinstance(rid, str) and _AUDIT_ID_RE.fullmatch(rid)
            and isinstance(sha, str) and _SKIP_SHA_RE.fullmatch(sha)):
        return None
    if error:
        return {"available": False, "count": None, "runId": rid, "sha": sha, "reason": error}
    available, items, why = accepted_skip_entries(store, rid, sha)
    if not available:
        return {"available": False, "count": None, "runId": rid, "sha": sha, "reason": why}
    from .tabs import digest
    return {"available": True, "count": len(items), "runId": rid, "sha": sha, "revision": digest(items)}
