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


def run_store_written(store, run, error=None):
    """Return True if run wrote to findings.json, False if not, or None when unknown."""
    if error or not isinstance(run, dict):
        return None
    rid = run.get("id")
    if not isinstance(rid, str) or not _AUDIT_ID_RE.fullmatch(rid):
        return None
    if not isinstance(store, dict):
        return False
    if store.get("lastScanId") == rid:
        return True
    by_run = store.get("skippedByRun")
    entry = by_run.get(rid) if isinstance(by_run, dict) else None
    if isinstance(entry, dict):
        sha = run.get("commit")
        if isinstance(sha, str) and sha and entry.get("sha") != sha:
            return None
        return True
    return False


def _valid_seq(val):
    return type(val) is int and val >= 0


def store_scan_token(store):
    """Return a digest identifying the store's latest scan write (lastScanId, lastScanSeq, lastScanAt),
    or None when absent or invalid."""
    if not isinstance(store, dict):
        return None
    last_id = store.get("lastScanId")
    if not (isinstance(last_id, str) and _AUDIT_ID_RE.fullmatch(last_id)):
        return None
    raw_seq = store.get("lastScanSeq")
    if raw_seq is not None and not _valid_seq(raw_seq):
        return None
    raw_at = store.get("lastScanAt")
    if raw_at is not None and not isinstance(raw_at, str):
        return None
    from .tabs import digest
    return digest({"lastScanId": last_id, "lastScanSeq": 0 if raw_seq is None else raw_seq, "lastScanAt": raw_at})


def last_scan_precedes_run(store, run, raw_run=None, last_rec=None, last_rec_err=False):
    """Return True only when store's last scan write provably predates run starting."""
    if last_rec_err or not isinstance(store, dict) or not isinstance(run, dict):
        return False
    last_id = store.get("lastScanId")
    rid = run.get("id")
    if not (isinstance(last_id, str) and _AUDIT_ID_RE.fullmatch(last_id)
            and isinstance(rid, str) and _AUDIT_ID_RE.fullmatch(rid)
            and last_id != rid):
        return False
    rec = raw_run if isinstance(raw_run, dict) else run
    if "startScanId" in rec or "startScanSeq" in rec:
        start_id, start_seq = rec.get("startScanId"), rec.get("startScanSeq")
        if not (isinstance(start_id, str) and _AUDIT_ID_RE.fullmatch(start_id) and _valid_seq(start_seq)):
            return False
        raw_seq = store.get("lastScanSeq")
        if raw_seq is not None and not _valid_seq(raw_seq):
            return False
        return last_id == start_id and (0 if raw_seq is None else raw_seq) == start_seq
    from .jqv import iso_epoch
    run_start = iso_epoch(run.get("start"))
    if run_start is None:
        return False
    if store.get("lastScanAt") is not None:
        scan_at = iso_epoch(store["lastScanAt"])
        return scan_at is not None and scan_at < run_start
    if isinstance(last_rec, dict):
        if last_rec.get("state") in ("running", "queued"):
            return False
        saw_before = False
        for key in ("end", "start"):
            val = last_rec.get(key)
            if val is not None:
                ts = iso_epoch(val)
                if ts is None or ts >= run_start:
                    return False
                saw_before = True
        return saw_before
    return False


def attach_run_meta(run, store, *, raw_run=None, error=None, active=None, has_store=None, last_rec=None, last_rec_err=False):
    """Attach acceptedSkips, storeWritten, previousScanToken, and (for non-active snapshots) previousResults or storeMismatch.
    Returns True when a non-active snapshot run's store write neither matches run nor provably precedes it."""
    if not isinstance(run, dict):
        return False
    skips_meta = audit_skips_meta(store, run, error=error)
    if skips_meta is not None:
        run["acceptedSkips"] = skips_meta
    wrote = run_store_written(store, run, error=error)
    if wrote is not None:
        run["storeWritten"] = wrote
    if error is not None or not isinstance(store, dict):
        return False
    rid = run.get("id")
    last_id = store.get("lastScanId")
    same = isinstance(rid, str) and last_id == rid
    has_last = isinstance(last_id, str) and bool(last_id)
    precedes = (run.get("state") != "done" and not same and wrote is False
                and has_last and last_scan_precedes_run(
                    store, run, raw_run=raw_run, last_rec=last_rec, last_rec_err=last_rec_err))
    if precedes:
        token = store_scan_token(store)
        if token is not None:
            run["previousScanToken"] = token
        else:
            precedes = False
    if active is False:
        if same:
            run["previousResults"] = False
            return False
        if not has_last:
            if has_store:
                run["previousResults"] = True
            return False
        if precedes:
            run["previousResults"] = True
            return False
        run["storeMismatch"] = True
        return True
    return False
