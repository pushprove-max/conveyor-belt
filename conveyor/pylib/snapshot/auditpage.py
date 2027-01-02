# SPDX-License-Identifier: Apache-2.0
"""Read one page or one finding on the project host."""
import importlib
import json
import os
import sys
import time
from collections import Counter

from .. import local_checkout, nofollow
from ..tracker.local import _read_host_config
from . import auditcost, auditprio, auditskips, heals, suite, testmap
from .tabs import digest

SIZE = 50


def matches(item, query):
    for field in ("condition", "resource"):
        if field in query and item.get(field) != query[field]:
            return False
    disputed = item.get("corroboration", {}).get("verdict") == "disputed"
    if query.get("disputed") == "only" and not disputed or query.get("disputed") == "hide" and disputed:
        return False
    if "hot" in query and item.get("measured", {}).get("state") != "hot":
        return False
    if "q" not in query:
        return True
    needle = query["q"].casefold()
    return any(isinstance(value, str) and needle in value.casefold()
               for obj in [item, *(v for v in item.values() if isinstance(v, dict))]
               for value in obj.values())


def _read_store(state, folder):
    with nofollow.directory(state, "testactions/" + folder) as directory, \
            os.fdopen(nofollow.open_regular(directory, "findings.json"), encoding="utf-8") as stream:
        store = json.load(stream)
    if not auditskips.valid_findings_store(store):
        raise TypeError("Invalid findings store")
    return store


def _read_action_rec(state, ident, action):
    with nofollow.directory(state, "testactions") as directory, \
            os.fdopen(nofollow.open_regular(directory, ident + ".json"), encoding="utf-8") as stream:
        record = json.load(stream)
    if not isinstance(record, dict) or record.get("id") != ident or record.get("action") != action:
        return None
    return record


def progress(state, acts, query, prices=None):
    ident = query["id"]
    action = "pattern-scan" if query["audit"] == "patterns" else query["audit"] + "-audit"
    record = _read_action_rec(state, ident, action)
    if record is None:
        return {"error": "The action record does not match this audit."}
    run, = heals.markdead([record])
    if action == "pattern-scan":
        keys = (*suite.PSKEYS, "action", "state", "asked", "reason", "partialReason", "scannedCommits",
                "reviewed", "remaining", "total", "activeWindow", "continueId")
        out = {**{k: run[k] for k in keys if k in run}, "hasText": testmap.hastext(acts, ident)}
    else:
        subdir = heals.AUDITS[action]
        folder = os.path.join(acts, subdir)
        out = heals._audit_run(run, folder, time.time(), filed_cap=None, prices=prices)
        store_err = None
        try:
            store = _read_store(state, subdir)
        except FileNotFoundError:
            store = {}
        except (OSError, ValueError, TypeError):
            store = {}
            store_err = auditskips.UNREADABLE_STORE
        last_id = store.get("lastScanId") if isinstance(store, dict) else None
        last_rec, last_rec_err = None, False
        if (store_err is None and isinstance(last_id, str) and last_id != ident
                and auditskips._AUDIT_ID_RE.fullmatch(last_id)):
            try:
                raw_last = _read_action_rec(state, last_id, action)
                if raw_last is None:
                    last_rec_err = True
                else:
                    last_rec, = heals.markdead([raw_last])
            except FileNotFoundError:
                pass
            except (OSError, ValueError, TypeError):
                last_rec_err = True
        auditskips.attach_run_meta(
            out, store, raw_run=record, error=store_err, last_rec=last_rec, last_rec_err=last_rec_err)
    cost = auditcost.read_cost(acts, ident, out, prices=prices, live=True)
    if cost is not None:
        out["cost"] = cost
    return {"run": out}


def skips(state, query):
    ident, sha, audit = query["id"], query["sha"], query["audit"]
    action = audit + "-audit"
    subdir = heals.AUDITS[action]
    try:
        with nofollow.directory(state, "testactions") as directory, \
                os.fdopen(nofollow.open_regular(directory, ident + ".json"), encoding="utf-8") as stream:
            record = json.load(stream)
    except FileNotFoundError:
        record = None
    if record is not None and (not isinstance(record, dict) or record.get("id") != ident
                               or record.get("action") != action or record.get("commit") != sha):
        return {"error": "The action record does not match this audit or revision."}
    base = {"repo": query["repo"], "audit": audit, "runId": ident, "sha": sha, "pageSize": SIZE}
    try:
        store = _read_store(state, subdir)
    except FileNotFoundError:
        store = {}
    except (OSError, ValueError, TypeError):
        return {**base, "available": False, "reason": auditskips.UNREADABLE_STORE,
                "total": 0, "page": 1, "revision": None, "rows": []}
    available, items, why = auditskips.accepted_skip_entries(store, ident, sha)
    if not available:
        return {**base, "available": False, "reason": why, "total": 0, "page": 1, "revision": None, "rows": []}
    page = min(int(query["page"]), max(1, (len(items) + SIZE - 1) // SIZE))
    rows = items[(page - 1) * SIZE:page * SIZE]
    return {**base, "available": True, "total": len(items), "page": page, "revision": digest(items), "rows": rows}


def read(main, query):
    state = local_checkout.state_dir_for_main(main, _read_host_config(os.environ))
    acts = os.path.join(state, "testactions")
    if query["status"] == "progress":
        prices = auditcost.prices_for_main(main, os.environ)
        return progress(state, acts, query, prices=prices)
    if query["status"] == "skips":
        return skips(state, query)
    action = query["audit"] + "-audit"
    folder = heals.AUDITS[action]
    if "resource" in query and query["resource"] not in heals.AUDIT_RESOURCES:
        return {"invalid": "Unknown performance resource."}
    if "condition" in query:
        # Only scanner names from AUDITS can reach the gate module lookup.
        module = "ssotaudit_gate" if folder == "ssot" else query["audit"] + "audit"
        sys.path.insert(0, os.path.abspath("tools"))
        spec = importlib.import_module(module).SPEC
        direct = folder == "security" and query["condition"] == "Exposed secret"
        if not direct and query["condition"] not in spec.conditions:
            return {"invalid": "Unknown condition for this audit."}
    store = _read_store(state, folder)
    records = [r for r in heals.actrecords(acts).valid if r.get("action") == action]
    groups = heals.audit_groups(store, records, folder, time.time(), project=query["repo"])
    items = groups[query["status"]]
    if "id" in query:
        hits = [x for x in items if x["pairId"] == query["id"] and digest(query["repo"], folder, x) == query["version"]]
        if len(hits) != 1:
            return {"error": "Finding changed or unavailable. Reload the results."}
        return {"finding": hits[0]}
    revision = digest(groups)
    if "revision" in query and revision != query["revision"]:
        return {"error": "Audit results changed. Reload the findings and try again."}
    rows = [x for x in items if matches(x, query)]
    if query["status"] == "open":
        auditprio.sort_open(rows, folder, required=heals.AUDITS.values())
    else:
        rows.sort(key=lambda x: x["pairId"])
        rows.sort(key=auditprio.recent, reverse=True)
    page = min(int(query["page"]), max(1, (len(rows) + SIZE - 1) // SIZE))
    previews = [{**heals._audit_preview(x), "version": digest(query["repo"], folder, x)}
                for x in rows[(page - 1) * SIZE:page * SIZE]]
    opened = groups["open"]
    counts = (heals._audit_perf_counts(opened) if folder == "perf" else
              {"signalCounts": {"disputed": sum(x.get("corroboration", {}).get("verdict") == "disputed" for x in opened)}})
    return {"rows": previews, "total": len(rows), "page": page, "revision": revision,
            "lastScanId": store.get("lastScanId"),
            "lastScanToken": auditskips.store_scan_token(store),
            "totals": {k: len(v) for k, v in groups.items()},
            "filedCounts": heals._audit_filed_counts(groups["filed"]),
            "conditions": Counter(x["condition"] for x in opened if isinstance(x.get("condition"), str)),
            **counts}


if __name__ == "__main__":
    try:
        print(json.dumps(read(sys.argv[1], json.load(sys.stdin))))
    except (TypeError, ValueError, OSError, KeyError) as exc:
        print(f"Cannot read audit findings: {exc}", file=sys.stderr)
        sys.exit(1)
