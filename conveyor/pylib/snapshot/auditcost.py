# SPDX-License-Identifier: Apache-2.0
"""Compact per-run audit usage snapshot writer, reader and pricing helper.

Each run keeps its own file <acts>/<runId>.usage under an exclusive flock on
<acts>/<runId>.usage.lock. Attempts are keyed by stable attemptId so repeated
samples replace rather than accumulate, and a final attempt never downgrades back
to inflight. Raw CLI events are never stored or returned.
"""
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from types import SimpleNamespace

from .. import hostprices, login_common, nofollow, summaries, tables
from . import healthin

VALID_RUN_ID = re.compile(r"^[0-9a-f]{12}$")
VALID_STATES = frozenset({"inflight", "final"})
VALID_TOKEN_KEYS = ("input", "write", "write1h", "read", "output")
VALID_LIVE_CLIS = frozenset({"claude", "codex", "opencode", "antigravity"})
VALID_CX_ACCT = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
ROLLOUT_NAME = re.compile(r"^rollout-.*\.jsonl$")
VALID_CAUSE_KINDS = frozenset({"max_tokens"})
MAX_STR = 300
MAX_ID = 128
_CODE = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
_LIVE_READ_SH = (
    'set -u; CODE=$1; '
    '. "$CODE/lib/claudelast.sh" && . "$CODE/lib/codexcount.sh" && . "$CODE/lib/agy.sh" || exit 1; '
    'SESSIONREAD=$CPDEFS$(<"$CODE/jq/sessionread.jq"); '
    'OPENCODEREAD=$(<"$CODE/jq/opencoderead.jq"); '
    '. "$CODE/lib/tasess.sh" || exit 1; '
    'r=$7; CXACCT=${8:-}; export CXACCT; '
    '[ "$2" != codex ] || [ -n "$r" ] || r=$(rollout "$3"); '
    'if [ "$2" = codex ] && [ -n "$r" ] && { [ -L "$r" ] || [ ! -f "$r" ]; }; then exit 1; fi; '
    'u=$(tausage_read "$2" "$3" "$4" "$5" "$6" "$r" live) || exit 1; '
    'if [ "$2" = codex ] && [ -n "$r" ]; then jq -c --arg rp "$r" \'. + {rollPath: $rp}\' <<<"$u"; else printf \'%s\\n\' "$u"; fi'
)


def _is_num(v):
    return not isinstance(v, bool) and isinstance(v, (int, float))


def _clean_str(v, limit=MAX_STR):
    if not isinstance(v, str) or not v:
        return None
    return v[:limit]


def _clean_usage(u):
    if not isinstance(u, dict):
        return None
    out = {}
    for k in VALID_TOKEN_KEYS:
        v = u.get(k, 0)
        if not _is_num(v) or v < 0:
            return None
        out[k] = v
    if "cost" in u and u["cost"] is not None:
        c = u["cost"]
        if not _is_num(c) or c < 0:
            return None
        out["cost"] = c
    return out


def _usage_has_activity(u):
    if not isinstance(u, dict):
        return False
    if any(_is_num(u.get(k)) and u[k] > 0 for k in VALID_TOKEN_KEYS):
        return True
    c = u.get("cost")
    return _is_num(c) and c > 0


def _clean_model_usage(v):
    if not isinstance(v, dict):
        return None
    out = {}
    for k, mu in v.items():
        if not isinstance(k, str) or not k or len(k) > MAX_ID or not isinstance(mu, dict):
            continue
        item = {}
        ok = True
        for tk in ("input", "write", "read", "output"):
            tv = mu.get(tk, 0)
            if not _is_num(tv) or tv < 0:
                ok = False
                break
            item[tk] = tv
        if not ok:
            continue
        wh = mu.get("write1h")
        if _is_num(wh) and 0 <= wh <= item["write"]:
            item["write1h"] = wh
        out[k] = item
    return out or None


def _clean_stats(st):
    if not isinstance(st, dict):
        return None
    out = {}
    bm = _clean_model_usage(st.get("byModel"))
    if bm:
        out["byModel"] = bm
    ms = st.get("models")
    if isinstance(ms, list):
        kept = [m for m in ms if isinstance(m, str) and m and len(m) <= MAX_ID]
        if kept:
            out["models"] = kept
    return out or None


def _clean_also_used(items):
    if not isinstance(items, list):
        return None
    out = []
    for a in items:
        if not isinstance(a, dict):
            continue
        au = _clean_usage(a.get("usage"))
        if au is None:
            continue
        entry = {"usage": au}
        m = _clean_str(a.get("model"), MAX_ID)
        if m:
            entry["model"] = m
        st = _clean_stats(a.get("stats"))
        if st:
            entry["stats"] = st
        out.append(entry)
    return out or None


def _clean_tokens(tk):
    if not isinstance(tk, dict):
        return None
    out = {}
    for k, v in tk.items():
        if isinstance(k, str) and k in ("claude", "codex") and _is_num(v) and v >= 0:
            out[k] = v
    return out or None


def _utc_now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _actual_model(model, stats):
    """Prefer the answering model(s) from stats.byModel or stats.models via the Board's _CardPricing.ran()."""
    clean = _clean_stats(stats)
    if not clean:
        return model
    pricing = healthin.dashboard(SimpleNamespace(code=_CODE))._pricing
    real = pricing._CardPricing(False, None).ran({"stats": clean})
    if not real:
        return model
    if len(real) == 1:
        return next(iter(real))

    def _tok(item):
        _, mu = item
        return sum(mu.get(tk, 0) for tk in ("input", "write", "read", "output") if isinstance(mu, dict) and _is_num(mu.get(tk)))

    best_k, best_v = max(real.items(), key=lambda kv: (_tok(kv), kv[0]))
    if _tok((best_k, best_v)) > 0:
        return best_k
    if model in real:
        return model
    return min(real)


def _compact_attempt(payload, prev=None):
    attempt_id = _clean_str(payload.get("attemptId"), MAX_ID)
    state = payload.get("state")
    if not attempt_id or state not in VALID_STATES:
        raise ValueError(f"Invalid attemptId or state: {attempt_id!r}, {state!r}")
    if prev and prev.get("state") == "final" and state == "inflight":
        return prev

    now = _clean_str(payload.get("time"), 64) or _utc_now()
    usage = _clean_usage(payload.get("usage"))
    unread = _clean_str(payload.get("unread"))
    stats = _clean_stats(payload.get("stats"))
    also_used = _clean_also_used(payload.get("alsoUsed"))
    tokens = _clean_tokens(payload.get("tokens"))
    live_cost_partial = payload.get("liveCostPartial") is True
    ok = payload.get("ok") if isinstance(payload.get("ok"), bool) else None
    raw_cause_kind = _clean_str(payload.get("causeKind"), 64)
    cause_kind = raw_cause_kind if raw_cause_kind in VALID_CAUSE_KINDS else None

    # Preserve the last available usage or OpenCode cost on stop/timeout if the final read lost it.
    preserved = False
    if state == "final" and usage is None and prev and isinstance(prev.get("usage"), dict) and _usage_has_activity(prev["usage"]):
        usage = prev["usage"]
        stats = stats or prev.get("stats")
        tokens = tokens or prev.get("tokens")
        also_used = also_used or prev.get("alsoUsed")
        preserved = True
        if not unread:
            unread = "preserved from the last live sample before exit"
    elif (
        state == "final"
        and usage is not None
        and usage.get("cost") is None
        and prev
        and isinstance(prev.get("usage"), dict)
        and _is_num(prev["usage"].get("cost"))
        and prev["usage"]["cost"] >= 0
    ):
        usage = {**usage, "cost": prev["usage"]["cost"]}
        live_cost_partial = True
        preserved = True
        if not unread:
            unread = "preserved from the last live cost before exit"

    raw_model = _clean_str(payload.get("model"), MAX_ID) or (prev.get("model") if prev else None)
    model = _actual_model(raw_model, stats)
    has_usage = usage is not None and (_usage_has_activity(usage) or (state == "final" and not unread and ok is not False))
    sec = payload.get("sec")
    entry = {
        "attemptId": attempt_id,
        "state": state,
        "cli": _clean_str(payload.get("cli"), 64) or (prev.get("cli") if prev else None),
        "model": model,
        "effort": _clean_str(payload.get("effort"), 64) or (prev.get("effort") if prev else None),
        "of": _clean_str(payload.get("of"), 128) or (prev.get("of") if prev else None),
        "sec": sec if _is_num(sec) and sec >= 0 else 0,
        "time": now,
        "startedAt": (prev.get("startedAt") if prev else None) or _clean_str(payload.get("startedAt"), 64) or now,
        "updatedAt": now,
        "usage": usage,
        "hasUsage": has_usage,
        "unread": unread,
        "freshness": "final" if state == "final" else ("live" if has_usage else "pending"),
    }
    if tokens is not None:
        entry["tokens"] = tokens
    if stats is not None:
        entry["stats"] = stats
    if also_used is not None:
        entry["alsoUsed"] = also_used
    if live_cost_partial:
        entry["liveCostPartial"] = True
    if preserved:
        entry["preserved"] = True
    if ok is not None:
        entry["ok"] = ok
    if cause_kind is not None:
        entry["causeKind"] = cause_kind
    return entry


def _clean_live_size(v):
    return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else None


def _rel_under_acts(path, acts):
    if not isinstance(path, str) or not path or "\x00" in path:
        return None
    norm_acts = os.path.normpath(os.path.abspath(acts))
    norm_path = os.path.normpath(path if os.path.isabs(path) else os.path.join(norm_acts, path))
    prefix = norm_acts.rstrip(os.sep) + os.sep
    if not norm_path.startswith(prefix):
        return None
    rel = norm_path[len(prefix):]
    parts = rel.split(os.sep)
    if not rel or any(p in ("", ".", "..") for p in parts):
        return None
    return rel


def _clean_live_source(raw, acts, cli):
    if not isinstance(raw, dict) or cli not in VALID_LIVE_CLIS:
        return None
    rel = _rel_under_acts(raw.get("evPath"), acts)
    if rel is None:
        return None
    ev_path = os.path.join(os.path.normpath(os.path.abspath(acts)), rel)
    out = {"evPath": ev_path, "evSize": _clean_live_size(raw.get("evSize"))}
    if cli == "codex":
        roll_path = raw.get("rollPath")
        if isinstance(roll_path, str) and os.path.isabs(roll_path) and ROLLOUT_NAME.fullmatch(os.path.basename(roll_path)):
            out["rollPath"] = roll_path
            out["rollSize"] = _clean_live_size(raw.get("rollSize"))
        cx_acct = raw.get("cxAcct")
        if isinstance(cx_acct, str) and VALID_CX_ACCT.fullmatch(cx_acct):
            out["cxAcct"] = cx_acct
    return out


def _stat_live_file_checked(path, *, inside_dir=None, rollout=False):
    label = "live rollout file" if rollout else "live event file"
    if not isinstance(path, str) or not os.path.isabs(path):
        return None, f"Invalid {label} path: {path!r}"
    if inside_dir is not None:
        rel = _rel_under_acts(path, inside_dir)
        if rel is None:
            return None, f"Cannot read {label} {path!r}: outside actions directory"
        parts = rel.split(os.sep)
        parent = os.path.normpath(os.path.abspath(inside_dir))
        sub = os.sep.join(parts[:-1])
        name = parts[-1]
        try:
            with nofollow.directory(parent, sub) as dir_fd:
                fd = nofollow.open_regular(dir_fd, name, label="live event file")
                try:
                    return os.fstat(fd).st_size, None
                finally:
                    os.close(fd)
        except ValueError as exc:
            return None, f"Cannot read {exc}"
        except OSError as exc:
            return None, f"Cannot read live event file {name}: {exc.strerror or exc}"
    name = os.path.basename(path)
    if rollout and not ROLLOUT_NAME.fullmatch(name):
        return None, f"Invalid live rollout file name: {name!r}"
    parent = os.path.dirname(path)
    try:
        with nofollow.directory(parent) as dir_fd:
            fd = nofollow.open_regular(dir_fd, name, single_link=False, label="live rollout file")
            try:
                return os.fstat(fd).st_size, None
            finally:
                os.close(fd)
    except ValueError as exc:
        return None, f"Cannot read {exc}"
    except OSError as exc:
        return None, f"Cannot read live rollout file {name}: {exc.strerror or exc}"


def _stat_live_file(path, *, inside_dir=None, rollout=False):
    size, _err = _stat_live_file_checked(path, inside_dir=inside_dir, rollout=rollout)
    return size


def _run_live_reader(cli, ev_path, model, effort, sec, roll_path="", cx_acct=""):
    try:
        proc = subprocess.run(
            ["bash", "-c", _LIVE_READ_SH, "auditcost-live", _CODE, cli, ev_path, model or "", effort or "", str(sec), roll_path or "", cx_acct or ""],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0 or not proc.stdout.strip():
        return None
    try:
        data = json.loads(proc.stdout.strip().splitlines()[-1])
    except ValueError:
        return None
    return data if isinstance(data, dict) else None


def _refresh_inflight(doc, acts):
    """Overlay newer in-flight usage straight from the active event file without writing to disk or ledger."""
    if not isinstance(doc, dict):
        return doc, None
    active = doc.get("active")
    if not isinstance(active, dict):
        return doc, None
    cli = _clean_str(active.get("cli"), 64)
    aid = _clean_str(active.get("attemptId"), MAX_ID)
    ls = _clean_live_source(active.get("liveSource"), acts, cli)
    if not aid or ls is None:
        return doc, None
    cur_ev_sz, ev_err = _stat_live_file_checked(ls["evPath"], inside_dir=acts)
    if ev_err is not None:
        return doc, ev_err
    roll_path = ls.get("rollPath") or ""
    cx_acct = ls.get("cxAcct") or ""
    if cli == "codex" and roll_path:
        cur_roll_sz, roll_err = _stat_live_file_checked(roll_path, rollout=True)
        if roll_err is not None:
            return doc, roll_err
    else:
        cur_roll_sz = None
    need_roll = cli == "codex" and not roll_path and cur_ev_sz > 0
    if not need_roll and cur_ev_sz == ls.get("evSize") and cur_roll_sz == ls.get("rollSize"):
        return doc, None

    raw_attempts = doc.get("attempts")
    prev = raw_attempts.get(aid) if isinstance(raw_attempts, dict) and isinstance(raw_attempts.get(aid), dict) else None
    if prev and prev.get("state") == "final":
        return doc, None
    sec = prev.get("sec", 0) if prev and _is_num(prev.get("sec")) else 0
    model = active.get("model") or (prev.get("model") if prev else "") or ""
    effort = active.get("effort") or (prev.get("effort") if prev else "") or ""
    live_u = _run_live_reader(cli, ls["evPath"], model, effort, sec, roll_path, cx_acct)
    if live_u is None:
        return doc, None

    found_roll = _clean_str(live_u.pop("rollPath", None)) if cli == "codex" else None
    if cli == "codex" and not roll_path and found_roll and os.path.isabs(found_roll) and ROLLOUT_NAME.fullmatch(os.path.basename(found_roll)):
        roll_path = found_roll
        cur_roll_sz, roll_err = _stat_live_file_checked(roll_path, rollout=True)
        if roll_err is not None:
            return doc, roll_err
    if need_roll and not roll_path and cur_ev_sz == ls.get("evSize") and live_u.get("usage") is None:
        return doc, None

    payload = {
        "attemptId": aid,
        "state": "inflight",
        "cli": live_u.get("cli") or cli,
        "model": _clean_str(live_u.get("model"), MAX_ID) or model,
        "effort": _clean_str(live_u.get("effort"), 64) or effort,
        "of": active.get("of") or (prev.get("of") if prev else None),
        "sec": live_u.get("sec", sec),
        "time": live_u.get("time"),
        "usage": live_u.get("usage"),
        "tokens": live_u.get("tokens"),
        "stats": live_u.get("stats"),
        "unread": live_u.get("unread"),
        "alsoUsed": live_u.get("alsoUsed"),
        "liveCostPartial": live_u.get("liveCostPartial") is True,
        "ok": live_u.get("ok"),
    }
    entry = _compact_attempt(payload, prev=prev)
    new_ls = {**ls, "evSize": cur_ev_sz}
    if roll_path and cur_roll_sz is not None:
        new_ls["rollPath"] = roll_path
        new_ls["rollSize"] = cur_roll_sz
    new_active = {
        **active,
        "cli": entry.get("cli"),
        "model": entry.get("model"),
        "effort": entry.get("effort"),
        "updatedAt": entry.get("updatedAt"),
        "liveSource": new_ls,
    }
    new_attempts = {**(raw_attempts if isinstance(raw_attempts, dict) else {}), aid: entry}
    return {**doc, "active": new_active, "attempts": new_attempts, "updatedAt": entry.get("updatedAt")}, None


def _live_bytes(doc):
    active = doc.get("active") if isinstance(doc, dict) else None
    ls = active.get("liveSource") if isinstance(active, dict) else None
    if not isinstance(ls, dict):
        return None
    ev_sz = _clean_live_size(ls.get("evSize"))
    roll_sz = _clean_live_size(ls.get("rollSize"))
    if ev_sz is None and roll_sz is None:
        return None
    return (ev_sz or 0) + (roll_sz or 0)


def update_usage(acts, run_id, payload):
    """Update <acts>/<run_id>.usage atomically under an exclusive flock."""
    if not isinstance(run_id, str) or not VALID_RUN_ID.fullmatch(run_id):
        raise ValueError(f"Invalid audit run ID: {run_id!r}")
    if not isinstance(payload, dict):
        raise TypeError("Usage payload must be a JSON object")
    acts = os.path.abspath(acts)
    os.makedirs(acts, exist_ok=True)
    parent = os.path.dirname(acts)
    base = os.path.basename(acts)
    if not base:
        raise ValueError(f"Invalid acts directory: {acts!r}")
    data_name = f"{run_id}.usage"
    lock_name = f"{run_id}.usage.lock"
    with nofollow.directory(parent, base) as dir_fd:
        lock_fd = os.open(lock_name, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600, dir_fd=dir_fd)
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX)
            doc = None
            try:
                with os.fdopen(nofollow.open_regular(dir_fd, data_name), encoding="utf-8") as fh:
                    loaded = json.load(fh)
                    if isinstance(loaded, dict) and isinstance(loaded.get("attempts"), dict):
                        doc = loaded
            except FileNotFoundError:
                doc = None
            if doc is None:
                doc = {
                    "version": 1,
                    "seq": 0,
                    "runId": run_id,
                    "project": _clean_str(payload.get("project"), 200),
                    "action": _clean_str(payload.get("action"), 64),
                    "active": None,
                    "attempts": {},
                    "updatedAt": None,
                }
            else:
                if not doc.get("project") and payload.get("project"):
                    doc["project"] = _clean_str(payload.get("project"), 200)
                if not doc.get("action") and payload.get("action"):
                    doc["action"] = _clean_str(payload.get("action"), 64)

            raw_attempts = doc["attempts"]
            attempts = raw_attempts if isinstance(raw_attempts, dict) else {}
            doc["attempts"] = attempts
            attempt_id = _clean_str(payload.get("attemptId"), MAX_ID)
            raw_prev = attempts.get(attempt_id) if isinstance(attempt_id, str) else None
            prev = raw_prev if isinstance(raw_prev, dict) else None
            entry = _compact_attempt(payload, prev=prev)
            attempts[entry["attemptId"]] = entry

            if entry["state"] == "inflight":
                raw_prev_active = doc.get("active")
                prev_active = raw_prev_active if isinstance(raw_prev_active, dict) else None
                live_src = _clean_live_source(payload.get("liveSource"), acts, entry.get("cli"))
                if live_src is None and prev_active is not None and prev_active.get("attemptId") == entry["attemptId"]:
                    live_src = _clean_live_source(prev_active.get("liveSource"), acts, entry.get("cli"))
                new_active = {
                    "attemptId": entry["attemptId"],
                    "cli": entry.get("cli"),
                    "model": entry.get("model"),
                    "effort": entry.get("effort"),
                    "of": entry.get("of"),
                    "startedAt": entry.get("startedAt"),
                    "updatedAt": entry.get("updatedAt"),
                }
                if live_src is not None:
                    new_active["liveSource"] = live_src
                doc["active"] = new_active
            else:
                active = doc.get("active")
                if isinstance(active, dict) and active.get("attemptId") == entry["attemptId"]:
                    doc["active"] = None

            raw_seq = doc.get("seq")
            cur_seq = raw_seq if isinstance(raw_seq, int) and not isinstance(raw_seq, bool) and raw_seq >= 0 else 0
            doc["seq"] = cur_seq + 1
            doc["updatedAt"] = entry["updatedAt"]
            raw = (json.dumps(doc, separators=(",", ":"), sort_keys=False) + "\n").encode("utf-8")
            nofollow.replace_atomic(
                dir_fd,
                data_name,
                raw,
                sync=tables.flushed,
                prefix=".usage.",
                mode=0o600,
                check_existing=True,
                label="usage snapshot",
            )
            return doc
        finally:
            os.close(lock_fd)


def _read_doc(acts, run_id):
    if not isinstance(run_id, str) or not VALID_RUN_ID.fullmatch(run_id):
        return None, None
    acts = os.path.abspath(acts)
    parent = os.path.dirname(acts)
    base = os.path.basename(acts)
    if not base:
        return None, None
    try:
        with nofollow.directory(parent, base) as directory, \
                os.fdopen(nofollow.open_regular(directory, f"{run_id}.usage", label="usage snapshot"), encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        return None, None
    except (OSError, ValueError) as exc:
        detail = exc.strerror if isinstance(exc, OSError) and exc.strerror else str(exc)
        return None, f"Cannot read usage snapshot {run_id}.usage: {detail}"
    if not isinstance(doc, dict) or doc.get("runId") != run_id or not isinstance(doc.get("attempts"), dict):
        return None, f"Cannot read usage snapshot {run_id}.usage: invalid format or run ID mismatch"
    return doc, None


def _error_summary(run, err):
    run = run if isinstance(run, dict) else {}
    return {
        "usd": None,
        "state": "error",
        "freshness": "error",
        "complete": False,
        "estimated": False,
        "pendingCall": False,
        "unpriced": 0,
        "error": err[:MAX_STR],
        "model": run.get("model"),
        "cli": run.get("cli"),
        "effort": run.get("effort"),
        "attempts": 0,
        "completed": 0,
        "updatedAt": None,
        "seq": 0,
    }


def _round_usd(val):
    if val == 0:
        return 0
    if val < 0.000001:
        return val
    rounded = round(val, 6)
    if val < 0.01 and rounded >= 0.01:
        return val
    return rounded


def _pick_model(doc, run, active_run):
    attempts = [a for a in doc["attempts"].values() if isinstance(a, dict)] if doc else []
    by_id = {a.get("attemptId"): a for a in attempts if a.get("attemptId")}
    if active_run:
        act = doc.get("active") if doc and isinstance(doc.get("active"), dict) else None
        if act and act.get("model"):
            att = by_id.get(act.get("attemptId"))
            return _actual_model(act.get("model"), att.get("stats") if att else None), act.get("cli"), act.get("effort")
        inflight = [a for a in attempts if a.get("state") == "inflight" and a.get("model")]
        if inflight:
            newest = max(inflight, key=lambda a: (a.get("startedAt") or "", a.get("updatedAt") or "", a.get("attemptId") or ""))
            return _actual_model(newest.get("model"), newest.get("stats")), newest.get("cli"), newest.get("effort")
    if attempts:
        newest = max(attempts, key=lambda a: (a.get("updatedAt") or "", a.get("startedAt") or "", a.get("attemptId") or ""))
        if newest.get("model"):
            return _actual_model(newest.get("model"), newest.get("stats")), newest.get("cli"), newest.get("effort")
    return run.get("model"), run.get("cli"), run.get("effort")


def summarize_usage(doc, run, prices=None):
    """Price a run's compact usage snapshot and return the UI cost summary."""
    run = run if isinstance(run, dict) else {}
    state = run.get("state")
    active_run = state in ("queued", "running")
    if doc is None:
        if not active_run:
            if run.get("modelSkipped") is True:
                return {
                    "usd": 0,
                    "state": "exact",
                    "freshness": "final",
                    "complete": True,
                    "estimated": False,
                    "pendingCall": False,
                    "unpriced": 0,
                    "model": run.get("model"),
                    "cli": run.get("cli"),
                    "effort": run.get("effort"),
                    "attempts": 0,
                    "completed": 0,
                    "updatedAt": run.get("end") or run.get("start"),
                    "seq": 0,
                }
            return None
        return {
            "usd": None,
            "state": "waiting",
            "freshness": "waiting",
            "complete": False,
            "estimated": False,
            "pendingCall": False,
            "unpriced": 0,
            "model": run.get("model"),
            "cli": run.get("cli"),
            "effort": run.get("effort"),
            "attempts": 0,
            "completed": 0,
            "updatedAt": None,
            "seq": 0,
        }

    seq = doc["seq"] if isinstance(doc.get("seq"), int) and not isinstance(doc.get("seq"), bool) and doc["seq"] >= 0 else 0
    raw_attempts = [a for a in doc["attempts"].values() if isinstance(a, dict)]
    model, cli, effort = _pick_model(doc, run, active_run)
    updated_at = doc.get("updatedAt")
    if not raw_attempts:
        return {
            "usd": None,
            "state": "waiting",
            "freshness": "waiting",
            "complete": False,
            "estimated": False,
            "pendingCall": False,
            "unpriced": 0,
            "model": model,
            "cli": cli,
            "effort": effort,
            "attempts": 0,
            "completed": 0,
            "updatedAt": updated_at,
            "seq": seq,
        }

    steps = []
    step_meta = []
    inflight_count = 0
    completed_count = 0
    pending_call = False
    missing_usage = 0
    has_live = False

    for a in raw_attempts:
        a_state = a.get("state")
        if a_state == "inflight":
            inflight_count += 1
        elif a_state == "final":
            completed_count += 1
        usage = a.get("usage") if isinstance(a.get("usage"), dict) else None
        unread = _clean_str(a.get("unread"))
        has_act = _usage_has_activity(usage)
        if a_state == "inflight":
            if not has_act:
                missing_usage += 1
                if active_run:
                    pending_call = True
                continue
            has_live = True
        else:
            if usage is None or (not has_act and (unread or a.get("ok") is False)):
                missing_usage += 1
                continue

        step = {
            "step": "judge",
            "time": a.get("time"),
            "model": a.get("model"),
            "cli": a.get("cli"),
            "usage": usage,
        }
        if a.get("tokens") is not None:
            step["tokens"] = a.get("tokens")
        if a.get("stats") is not None:
            step["stats"] = a.get("stats")
        if unread:
            step["unread"] = unread
        if a.get("alsoUsed") is not None:
            step["alsoUsed"] = a.get("alsoUsed")
        complete_on_max_tokens = (
            a.get("cli") == "claude"
            and not unread
            and has_act
            and a.get("causeKind") == "max_tokens"
        )
        steps.append(step)
        step_meta.append((
            a_state,
            a.get("liveCostPartial") is True,
            a.get("preserved") is True,
            bool(unread),
            a.get("ok") is False and not complete_on_max_tokens,
        ))

    priced_count = 0
    unpriced_count = 0
    any_est = False
    total_usd = 0.0

    if steps:
        pricing = healthin.dashboard(SimpleNamespace(code=_CODE))
        with summaries.PRICE_LOCK:
            pricing.card_costs({"cards": [{"steps": steps}], "prices": prices or {}, "exact": True})
        for step, (a_state, live_partial, preserved, has_unread, not_ok) in zip(steps, step_meta):
            d = step.get("usd")
            if not isinstance(d, (int, float)) or isinstance(d, bool):
                unpriced_count += 1
                continue
            priced_count += 1
            total_usd += float(d)
            if a_state == "inflight" or live_partial or preserved or has_unread or not_ok or step.get("estimate"):
                any_est = True

    if priced_count == 0:
        usd_val = None
        if unpriced_count > 0:
            cost_state = "unavailable"
        elif pending_call:
            cost_state = "pending"
        else:
            cost_state = "waiting"
    else:
        usd_val = _round_usd(total_usd)
        if unpriced_count > 0 or missing_usage > 0 or pending_call:
            cost_state = "partial"
        elif any_est:
            cost_state = "estimated"
        else:
            cost_state = "exact"

    if active_run:
        if has_live or completed_count > 0:
            freshness = "live"
        elif pending_call:
            freshness = "pending"
        else:
            freshness = "waiting"
    else:
        if inflight_count > 0:
            freshness = "stale"
        elif priced_count > 0:
            freshness = "final"
        elif unpriced_count > 0:
            freshness = "unavailable"
        else:
            freshness = "waiting"

    complete = (
        len(raw_attempts) > 0
        and inflight_count == 0
        and missing_usage == 0
        and unpriced_count == 0
        and not any_est
    )
    out = {
        "usd": usd_val,
        "state": cost_state,
        "freshness": freshness,
        "complete": complete,
        "estimated": any_est,
        "pendingCall": pending_call,
        "unpriced": unpriced_count,
        "model": model,
        "cli": cli,
        "effort": effort,
        "attempts": len(raw_attempts),
        "completed": completed_count,
        "updatedAt": updated_at,
        "seq": seq,
    }
    if active_run:
        lb = _live_bytes(doc)
        if lb is not None:
            out["liveBytes"] = lb
    return out


def read_cost(acts, run_id, run, prices=None, live=False):
    """Read <acts>/<run_id>.usage safely and return its priced summary."""
    doc, err = _read_doc(acts, run_id)
    if err is not None:
        return _error_summary(run, err)
    if live and doc is not None and isinstance(run, dict) and run.get("state") in ("queued", "running"):
        doc, live_err = _refresh_inflight(doc, acts)
        if live_err is not None:
            return _error_summary(run, live_err)
    return summarize_usage(doc, run, prices=prices)


def prices_for_main(main, env=None):
    """Resolve prices in force for main checkout (host file + project pack)."""
    host = login_common.host_paths(env).host
    pack_path = os.path.join(main, ".conveyor", "project.json")
    pack_prices = {}
    if os.path.exists(pack_path):
        pack_prices = hostprices._prices(hostprices._object(pack_path), pack_path)
    return hostprices.inforce(host, pack_prices, main)


def main(argv):
    if len(argv) == 3 and argv[0] == "update":
        acts, run_id = argv[1], argv[2]
        payload = json.load(sys.stdin)
        update_usage(acts, run_id, payload)
        return 0
    print("usage: python3 -S -m pylib.snapshot.auditcost update <acts dir> <run id>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, TypeError, KeyError) as exc:
        print(f"auditcost: {exc}", file=sys.stderr)
        sys.exit(1)
