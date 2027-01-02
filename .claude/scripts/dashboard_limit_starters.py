# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: starter shell-command window collection,
# incremental Conveyor spend-file session exclusions, and unified Foreman/lane matcher.
import contextlib
import glob
import hashlib
import json
import os
import re
import sqlite3
from pathlib import Path

import dashboard_limit_requests as _requests
import dashboard_limit_starters_readers as _readers
import dashboard_limit_usage as _usage

END_GRACE_SEC = 60
STARTER_CACHE_VERSION = 2
CLI_NAMES = ("codex", "claude", "agy", "opencode")
_CLI_RES = {
    cli: re.compile(rf"(?<![A-Za-z0-9_.-]){re.escape(cli)}(?![A-Za-z0-9_-]|\.[A-Za-z])")
    for cli in CLI_NAMES
}
_NON_FOREMAN_SPEND_FILES = (
    "plans/spend.jsonl",
    "heals-spend.jsonl",
    "research-spend.jsonl",
    "bench-spend.jsonl",
    "testactions-spend.jsonl",
)
_FOREMAN_SPEND_FILES = (
    "foreman/antigravity-spend.jsonl",
    "foreman/opencode-spend.jsonl",
)
_SPEND_FILES = _NON_FOREMAN_SPEND_FILES + _FOREMAN_SPEND_FILES
# conveyor/lib/planrun.sh and planreview.sh run detached read-only worktrees under $CARDS/plans/<12-hex>.<n|reviewn>.
PLAN_WT = re.compile(r"(?:^|/)plans/[0-9a-f]{12}\.(?:review)?[1-9][0-9]*(?:/|$)")

# Re-export reader/resolver helpers so callers use one namespace.
_ts_sec = _readers._ts_sec
agy_all_conversations = _readers.agy_all_conversations
agy_resolve_conv = _readers.agy_resolve_conv
agy_transcript_path = _readers.agy_transcript_path
extract_opencode_commands = _readers.extract_opencode_commands
oc_all_sessions = _readers.oc_all_sessions
oc_resolve_session = _readers.oc_resolve_session
open_validated_file = _readers.open_validated_file
safe_agy_id = _readers.safe_agy_id
scan_jsonl_commands = _readers.scan_jsonl_commands


def command_names_cli(cmd_text, cli):
    """True when `cmd_text` names the given CLI binary (`codex`, `claude`, `agy`, `opencode`)."""
    pat = _CLI_RES.get(cli)
    if not pat or not isinstance(cmd_text, str) or not cmd_text:
        return False
    return bool(pat.search(cmd_text))


def plan_of(folder):
    """True when `folder` is (or sits inside) a Conveyor plan or plan-review worktree."""
    return bool(isinstance(folder, str) and folder and PLAN_WT.search(folder.replace("\\", "/")))


def excluded_worktree(folder):
    """True when `folder` is a card, plan, or plan-review worktree (never Foreman or Lanes)."""
    return bool(_requests.card_of(folder) or plan_of(folder))


def _valid_starter_cache(cache):
    return (
        isinstance(cache, dict)
        and cache.get("version") == STARTER_CACHE_VERSION
        and isinstance(cache.get("files"), dict)
        and isinstance(cache.get("opencode"), dict)
        and isinstance(cache.get("exclusions"), dict)
    )


def _load_starter_cache(cache_dir):
    if not cache_dir:
        return None, {"version": STARTER_CACHE_VERSION, "files": {}, "opencode": {}, "exclusions": {}}
    cache_path = os.path.join(cache_dir, "starter-commands.json")
    _usage.private_mode(cache_path)
    cache = _requests._load_cache(cache_path, _valid_starter_cache)
    if not cache:
        cache = {"version": STARTER_CACHE_VERSION, "files": {}, "opencode": {}, "exclusions": {}}
    return cache_path, cache


def _save_starter_cache(cache_path, cache_dir, cache):
    if not cache_path or not cache_dir:
        return
    os.makedirs(cache_dir, exist_ok=True)
    _requests._save_cache(cache_path, {
        "version": STARTER_CACHE_VERSION,
        "files": cache.get("files", {}),
        "opencode": cache.get("opencode", {}),
        "exclusions": cache.get("exclusions", {}),
    })


def _record_ids_from_obj(obj, out):
    if not isinstance(obj, dict):
        return
    base = obj.get("base")
    if isinstance(base, dict) and isinstance(base.get("id"), str) and base["id"]:
        out.add(base["id"])
    for container in (obj, obj.get("step")):
        if not isinstance(container, dict):
            continue
        cx = container.get("cxThread")
        if isinstance(cx, dict) and isinstance(cx.get("id"), str) and cx["id"]:
            out.add(cx["id"])
        for key in ("agyId", "sessionId", "nativeId"):
            val = container.get(key)
            if isinstance(val, str) and val:
                out.add(val)


def _scan_exclusion_jsonl(path, old_entry):
    """Incrementally read session IDs from a JSONL spend file.

    Returns (new_entry_or_None, did_change). Preserves `bad=True` across cache hits.
    """
    try:
        with open(path, "rb") as fh:
            st = os.fstat(fh.fileno())
            if (
                isinstance(old_entry, dict)
                and old_entry.get("mtimeNs") == st.st_mtime_ns
                and old_entry.get("size") == st.st_size
                and isinstance(old_entry.get("ids"), list)
            ):
                return old_entry, False
            off = old_entry.get("off", 0) if isinstance(old_entry, dict) and isinstance(old_entry.get("off"), int) else 0
            ids = set(old_entry.get("ids", [])) if isinstance(old_entry, dict) and isinstance(old_entry.get("ids"), list) else set()
            bad = bool(old_entry.get("bad")) if isinstance(old_entry, dict) else False
            if st.st_size < off:
                off, ids, bad = 0, set(), False
            fh.seek(off)
            for raw in fh:
                if not raw.endswith(b"\n"):
                    break
                off += len(raw)
                line = raw.strip()
                if not line:
                    continue
                try:
                    _record_ids_from_obj(json.loads(line), ids)
                except ValueError:
                    bad = True
            return {"mtimeNs": st.st_mtime_ns, "size": st.st_size, "off": off, "ids": sorted(ids), "bad": bad}, True
    except FileNotFoundError:
        return None, old_entry is not None
    except OSError:
        return {"mtimeNs": -1, "size": -1, "off": 0, "ids": [], "bad": True}, True


def _scan_exclusion_json(path, old_entry, extractor):
    """Stat-cached reader for small JSON files (`client.json`, `*.cxthread`)."""
    try:
        st = os.stat(path)
    except FileNotFoundError:
        return None, old_entry is not None
    except OSError:
        return {"mtimeNs": -1, "size": -1, "ids": [], "bad": True}, True
    if (
        isinstance(old_entry, dict)
        and old_entry.get("mtimeNs") == st.st_mtime_ns
        and old_entry.get("size") == st.st_size
        and isinstance(old_entry.get("ids"), list)
    ):
        return old_entry, False
    ids = set()
    bad = False
    try:
        with open(path) as f:
            extractor(json.load(f), ids)
    except FileNotFoundError:
        return None, old_entry is not None
    except (OSError, ValueError):
        bad = True
    return {"mtimeNs": st.st_mtime_ns, "size": st.st_size, "ids": sorted(ids), "bad": bad}, True


def _client_ids(obj, out):
    if isinstance(obj, dict) and obj.get("cli") in ("antigravity", "opencode"):
        nid = obj.get("nativeId")
        if isinstance(nid, str) and nid:
            out.add(nid)


def _cxthread_ids(obj, out):
    if isinstance(obj, dict) and isinstance(obj.get("id"), str) and obj["id"]:
        out.add(obj["id"])


def spend_exclusions(holder_map, *, lost_states=None, cache_dir=None):
    """Return (cost_excluded_sids, starter_excluded_sids) incrementally from spend ledgers and client.json.

    `cost_excluded_sids` prevents double-counting Conveyor spend files and managed Foreman native sessions.
    `starter_excluded_sids` excludes only non-Foreman spend files (plans, heals, research, bench, test actions)
    so managed Foreman sessions are not skipped if they appear during starter scanning.
    """
    cost_out = set()
    starter_out = set()
    lost = lost_states if lost_states is not None else []
    cache_path, cache = _load_starter_cache(cache_dir)
    excl_cache = dict(cache.get("exclusions", {}))
    live_paths = set()
    changed = False

    def _update(path, entry, did_change):
        nonlocal changed
        if did_change:
            changed = True
        if entry is None:
            excl_cache.pop(path, None)
            return set(), False
        live_paths.add(path)
        excl_cache[path] = entry
        return set(entry.get("ids") or ()), bool(entry.get("bad"))

    for state in sorted(holder_map or {}):
        failed = False
        client_path = os.path.join(state, "foreman/client.json")
        entry, dc = _scan_exclusion_json(client_path, excl_cache.get(client_path), _client_ids)
        ids, bad = _update(client_path, entry, dc)
        cost_out.update(ids)
        failed = failed or bad
        for rel in _SPEND_FILES:
            path = os.path.join(state, rel)
            entry, dc = _scan_exclusion_jsonl(path, excl_cache.get(path))
            ids, bad = _update(path, entry, dc)
            cost_out.update(ids)
            if rel in _NON_FOREMAN_SPEND_FILES:
                starter_out.update(ids)
            failed = failed or bad
        for cx_path in sorted(glob.glob(os.path.join(glob.escape(state), "plans", "*", "runs", "*.cxthread"))):
            entry, dc = _scan_exclusion_json(cx_path, excl_cache.get(cx_path), _cxthread_ids)
            ids, bad = _update(cx_path, entry, dc)
            cost_out.update(ids)
            starter_out.update(ids)
            failed = failed or bad
        if failed and state not in lost:
            lost.append(state)

    stale = [p for p in excl_cache if p not in live_paths and _requests.gone(p)]
    if stale:
        for p in stale:
            excl_cache.pop(p, None)
        changed = True
    if changed and cache_path:
        cache["exclusions"] = excl_cache
        _save_starter_cache(cache_path, cache_dir, cache)
    return cost_out, starter_out


def excluded_session_ids(holder_map, *, lost_states=None, cache_dir=None):
    """Session/thread IDs excluded from outside cost counting (spend files and managed Foreman client.json)."""
    return spend_exclusions(holder_map, lost_states=lost_states, cache_dir=cache_dir)[0]


def foreman_roots(host, checkout, holder_map):
    """Map each Foreman state dir in `holder_map` to its owning main checkout path (SSH-safe)."""
    _, all_roots = _usage.foreman_holders_and_roots(host, checkout)
    return {state: path for state, path in all_roots.items() if state in holder_map}


def foreman_live_sessions(holder_map):
    """Set of currently live Foreman session IDs (from `foreman/session` and matching `client.json`)."""
    live = set()
    for state in holder_map or {}:
        folder = os.path.join(state, "foreman")
        marks = set()
        try:
            with open(os.path.join(folder, "session")) as f:
                for line in f:
                    sid = (line.split() or [""])[0]
                    if re.fullmatch(r"[A-Za-z0-9-]+", sid):
                        marks.add(sid)
        except OSError:
            continue
        live.update(marks)
        try:
            with open(os.path.join(folder, "client.json")) as f:
                client = json.load(f)
            if isinstance(client, dict) and client.get("mark") in marks and isinstance(client.get("nativeId"), str) and client["nativeId"]:
                live.add(client["nativeId"])
        except (OSError, ValueError):
            pass
    return live


def resolve_codex_root(sid, codex_meta, by_thread):
    """Follow parent thread links in Codex session metadata -> (root_sid, start_ts, source, cwd)."""
    seen = set()
    cur = sid
    root_start = root_source = root_cwd = None
    while cur and cur not in seen:
        seen.add(cur)
        entry = codex_meta.get(cur)
        if not entry:
            mapped = by_thread.get(cur)
            if mapped and mapped not in seen:
                cur = mapped
                continue
            break
        start, source, parent_id, cwd, _last, _tid = entry
        if root_start is None and start is not None:
            root_start = start
        if root_cwd is None and cwd:
            root_cwd = cwd
        if source != "subagent":
            root_source = source
        if not parent_id:
            return cur, start if start is not None else root_start, source, cwd or root_cwd
        nxt = parent_id if parent_id in codex_meta else by_thread.get(parent_id, parent_id)
        if nxt in seen or (nxt not in codex_meta and nxt not in by_thread):
            return cur, start if start is not None else root_start, root_source, cwd or root_cwd
        cur = nxt
    return cur, root_start, root_source, root_cwd


def codex_thread_map(codex_meta):
    """Map Codex `payload.id` thread UUIDs to their session key (`name[:-6]`)."""
    out = {}
    for sid, entry in (codex_meta or {}).items():
        if isinstance(entry, (list, tuple)) and len(entry) >= 6 and isinstance(entry[5], str) and entry[5]:
            out[entry[5]] = sid
    return out


def fm_match(sid, fm_repos):
    """Return (True, repo) when `sid` (or a Codex `rollout-...-<uuid>`) belongs to a Foreman session."""
    if not isinstance(sid, str):
        return False, None
    if sid in fm_repos:
        return True, fm_repos[sid]
    if sid.startswith("rollout-") and sid[-36:] in fm_repos:
        return True, fm_repos[sid[-36:]]
    return False, None


def match_starter(cli, run_start, run_folder, is_non_interactive, starter_windows, now):
    """Match a non-card, non-plan, non-owned CLI run to a Foreman or lane shell command.

    Returns (kind, repo) or (None, None).
    """
    if not starter_windows or not isinstance(run_start, (int, float)) or isinstance(run_start, bool):
        return None, None
    require_name = cli in ("agy", "opencode")
    if not require_name and is_non_interactive is not True:
        return None, None
    best = None
    for kind, repo, root, cmd_start, cmd_end, cmd_text, live, sess_last in starter_windows:
        if cmd_start is None or run_start < cmd_start:
            continue
        if cmd_end is not None:
            if run_start > cmd_end + END_GRACE_SEC:
                continue
        elif live:
            if run_start > now:
                continue
        else:
            cap = sess_last + END_GRACE_SEC if sess_last is not None else cmd_start + END_GRACE_SEC
            if run_start > cap:
                continue
        name_hit = command_names_cli(cmd_text, cli)
        if require_name:
            if not name_hit:
                continue
            folder_hit = bool(run_folder and root and _requests.under(run_folder, [root]))
        else:
            folder_hit = bool(run_folder and root and _requests.under(run_folder, [root]))
            if not (name_hit or folder_hit):
                continue
        rank = (1 if folder_hit else 0, cmd_start, len(root or ""))
        if best is None or rank > best[0]:
            best = (rank, kind, repo)
    return (best[1], best[2]) if best is not None else (None, None)


def starter_sig(starter_windows, cli):
    """Stable digest of starter command windows matching `cli`, for incremental DB cache reuse."""
    rows = [
        [w[0], w[1], w[2], w[3], w[4], w[6], w[7], hashlib.sha256((w[5] or "").encode()).hexdigest()[:12]]
        for w in (starter_windows or ())
        if command_names_cli(w[5], cli)
    ]
    rows.sort(key=lambda r: (
        (r[0] is not None, r[0] or ""),
        (r[1] is not None, r[1] or ""),
        (r[2] is not None, r[2] or ""),
        (r[3] is not None, r[3] or 0.0),
        (r[4] is not None, r[4] or 0.0),
        bool(r[5]),
        (r[6] is not None, r[6] or 0.0),
        r[7],
    ))
    return hashlib.sha256(json.dumps(rows, separators=(",", ":")).encode()).hexdigest()[:16] if rows else ""


def _opencode_db_ino(db_path):
    try:
        return os.stat(db_path).st_ino
    except OSError:
        return None


def collect_starter_windows(
    home,
    cache_dir,
    now,
    holder_map,
    fm_repos,
    fm_roots,
    fm_live,
    lane_map,
    claude_meta,
    claude_files,
    codex_meta,
    codex_files,
    *,
    fm_codex_files=None,
    excluded_sids=None,
    fm_lost_states=None,
    fm_missed=None,
    lane_missed=None,
    agy_folders_fn=None,
    db_sig_fn=None,
):
    """Incrementally extract shell-command windows for all Foreman and lane sessions across all four CLIs."""
    excluded = excluded_sids or set()
    fm_lost = fm_lost_states if fm_lost_states is not None else []
    fm_miss = fm_missed if fm_missed is not None else []
    ln_miss = lane_missed if lane_missed is not None else []
    cutoff = now - 2 * _usage.WEEK

    state_by_repo = {}
    for st, r in (holder_map or {}).items():
        if r and r not in state_by_repo:
            state_by_repo[r] = st
    root_by_repo = {r: fm_roots.get(st) for st, r in (holder_map or {}).items() if r and fm_roots.get(st)}
    if None in (holder_map or {}).values():
        for st, r in holder_map.items():
            if r is None and fm_roots.get(st):
                root_by_repo[None] = fm_roots[st]

    cache_path, cache = _load_starter_cache(cache_dir)
    file_cache = dict(cache.get("files", {}))
    oc_cache = dict(cache.get("opencode", {}))
    changed = False
    windows = []

    def _lane_of(folder):
        if not folder or excluded_worktree(folder):
            return False, None, None
        for wt, repo in lane_map or ():
            if _requests.under(folder, [wt]):
                return True, repo, wt
        return False, None, None

    def _record_missed(kind, repo, path, err):
        if kind == "Foreman":
            st = state_by_repo.get(repo) if repo else None
            if st and st not in fm_lost:
                fm_lost.append(st)
            elif not st:
                fm_miss.append((path, repo, err))
        else:
            ln_miss.append((path, repo, err))

    def _add_cmds(entry, kind, repo, root, live):
        if not isinstance(entry, dict):
            return
        sess_last = entry.get("lastTs")
        raw_cmds = entry.get("cmds") or {}
        entries = raw_cmds.values() if isinstance(raw_cmds, dict) else raw_cmds
        for c_entry in entries:
            if isinstance(c_entry, list) and len(c_entry) == 3:
                windows.append((kind, repo, root, c_entry[0], c_entry[1], c_entry[2], live, sess_last))

    def _scan_and_add(path, cli, kind, repo, root, live, *, allowed_roots=None):
        nonlocal changed
        old = file_cache.get(path)
        new_entry, did_change = _readers.scan_jsonl_commands(
            path, cli, old, cutoff,
            missed_cb=lambda p, err: _record_missed(kind, repo, p, err),
            allowed_roots=allowed_roots,
        )
        if did_change:
            changed = True
        if new_entry is not None:
            file_cache[path] = new_entry
            _add_cmds(new_entry, kind, repo, root, live)
        elif path in file_cache:
            file_cache.pop(path, None)
            changed = True

    def _scan_agy_folder(folder, *, forced_fm=None):
        rec_lane = forced_fm is None and bool(lane_map)
        rec_fm = forced_fm is not None or bool(fm_repos)
        rows = _readers.agy_all_conversations(
            folder, ln_miss, fm_missed=fm_miss, record_lane_err=rec_lane, record_fm_err=rec_fm,
        )
        for cid in rows:
            if cid in excluded:
                continue
            if forced_fm is not None:
                fm_repo, root = forced_fm
                kind, repo, live = "Foreman", fm_repo, cid in fm_live
            else:
                is_fm, fm_repo = fm_match(cid, fm_repos)
                if is_fm:
                    kind, repo, root, live = "Foreman", fm_repo, root_by_repo.get(fm_repo), cid in fm_live
                else:
                    _, ws_paths, _ = _readers.agy_resolve_conv(cid, rows)
                    kind = repo = root = None
                    live = False
                    for ws in ws_paths:
                        ok, ln_repo, ln_wt = _lane_of(ws)
                        if ok:
                            kind, repo, root = "Lanes", ln_repo, ln_wt
                            break
                    if not kind:
                        continue
            try:
                tf = _readers.agy_transcript_path(folder, cid, full_only=False)
            except ValueError as exc:
                _record_missed(kind, repo, str(folder), str(exc))
                continue
            if tf is None:
                continue
            _scan_and_add(tf, "antigravity", kind, repo, root, live, allowed_roots=[str(folder)])

    def _scan_opencode_db(db_path, *, forced_fm=None):
        nonlocal changed
        sig = db_sig_fn(db_path)
        if sig is None:
            return
        db_key = str(db_path)
        db_ino = _opencode_db_ino(db_path)
        oc_target_sig = hashlib.sha256(
            json.dumps([
                forced_fm[0] if forced_fm else None,
                sorted(lane_map or ()),
                sorted((fm_repos or {}).items()),
            ], separators=(",", ":")).encode()
        ).hexdigest()[:16]
        bucket = oc_cache.get(db_key) if isinstance(oc_cache.get(db_key), dict) else {}
        cached_sessions = bucket.get("sessions") if isinstance(bucket.get("sessions"), dict) else {}
        cached_cutoff = bucket.get("cutoff")
        covers_cutoff = isinstance(cached_cutoff, (int, float)) and cached_cutoff <= cutoff
        if (
            bucket.get("dbSig") == sig
            and bucket.get("targetSig") == oc_target_sig
            and covers_cutoff
        ):
            for sid, info in cached_sessions.items():
                if sid in excluded or not isinstance(info, dict):
                    continue
                if forced_fm is not None:
                    kind, repo, root, live = "Foreman", forced_fm[0], forced_fm[1], sid in fm_live
                else:
                    is_fm, fm_repo = fm_match(sid, fm_repos)
                    if is_fm:
                        kind, repo, root, live = "Foreman", fm_repo, root_by_repo.get(fm_repo), sid in fm_live
                    else:
                        ok, ln_repo, ln_wt = _lane_of(info.get("dir"))
                        if not ok:
                            continue
                        kind, repo, root, live = "Lanes", ln_repo, ln_wt, False
                if info.get("bad"):
                    _record_missed(kind, repo, db_key, info.get("badWhy") or "malformed OpenCode command record")
                _add_cmds(info, kind, repo, root, live)
            return

        new_sessions = {}
        try:
            with contextlib.closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=0)) as db:
                tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                if "session_v2" in tables:
                    all_sess = _readers.oc_all_sessions(db)
                    for sid in all_sess:
                        if sid in excluded:
                            continue
                        _, directory, _ = _readers.oc_resolve_session(sid, all_sess)
                        if forced_fm is not None:
                            kind, repo, root, live = "Foreman", forced_fm[0], forced_fm[1], sid in fm_live
                        else:
                            is_fm, fm_repo = fm_match(sid, fm_repos)
                            if is_fm:
                                kind, repo, root, live = "Foreman", fm_repo, root_by_repo.get(fm_repo), sid in fm_live
                            else:
                                ok, ln_repo, ln_wt = _lane_of(directory)
                                if not ok:
                                    continue
                                kind, repo, root, live = "Lanes", ln_repo, ln_wt, False
                        info = _readers.extract_opencode_commands(
                            db, sid, cutoff,
                            old_entry=cached_sessions.get(sid), db_ino=db_ino, covers_cutoff=covers_cutoff,
                            missed_cb=lambda _s, err, k=kind, r=repo: _record_missed(k, r, db_key, err),
                        )
                        info["dir"] = directory
                        new_sessions[sid] = info
                        _add_cmds(info, kind, repo, root, live)
            oc_cache[db_key] = {"dbSig": sig, "targetSig": oc_target_sig, "cutoff": cutoff, "sessions": new_sessions}
            changed = True
        except (sqlite3.Error, OSError) as exc:
            if forced_fm is not None:
                _record_missed("Foreman", forced_fm[0], db_key, str(exc))
            else:
                if lane_map:
                    ln_miss.append((db_key, None, str(exc)))
                if fm_repos:
                    fm_miss.append((db_key, None, str(exc)))

    # 1. Claude Foreman and lane sessions
    for sid, paths in (claude_files or {}).items():
        if sid in excluded:
            continue
        is_fm, fm_repo = fm_match(sid, fm_repos)
        meta = (claude_meta or {}).get(sid)
        cwd = meta[3] if isinstance(meta, (list, tuple)) and len(meta) >= 4 else None
        if is_fm:
            kind, repo, root, live = "Foreman", fm_repo, root_by_repo.get(fm_repo), sid in fm_live
        else:
            ok, ln_repo, ln_wt = _lane_of(cwd)
            if not ok:
                continue
            # Lanes have no live-session record; keep open commands bounded by session lastTs + grace.
            kind, repo, root, live = "Lanes", ln_repo, ln_wt, False
        for path in paths:
            _scan_and_add(path, "claude", kind, repo, root, live)

    # 2. Codex Foreman (including private Foreman Codex dirs) and lane sessions
    by_thread = codex_thread_map(codex_meta)
    for sid, path in (codex_files or {}).items():
        if sid in excluded:
            continue
        entry = (codex_meta or {}).get(sid)
        tid = entry[5] if isinstance(entry, (list, tuple)) and len(entry) >= 6 else None
        if tid and tid in excluded:
            continue
        is_fm, fm_repo = fm_match(sid, fm_repos)
        if not is_fm and tid:
            is_fm, fm_repo = fm_match(tid, fm_repos)
        if is_fm:
            is_live = sid in fm_live or (bool(tid) and tid in fm_live) or (sid.startswith("rollout-") and sid[-36:] in fm_live)
            _scan_and_add(path, "codex", "Foreman", fm_repo, root_by_repo.get(fm_repo), is_live)
        else:
            _, _, _, cwd = resolve_codex_root(sid, codex_meta or {}, by_thread)
            ok, ln_repo, ln_wt = _lane_of(cwd)
            if ok:
                _scan_and_add(path, "codex", "Lanes", ln_repo, ln_wt, False)

    for st, items in (fm_codex_files or {}).items():
        fm_repo = (holder_map or {}).get(st)
        root = (fm_roots or {}).get(st)
        for item in items:
            if isinstance(item, tuple) and len(item) == 3:
                sid, path, tid = item
            else:
                sid, path, tid = "", item, None
            is_live = sid in fm_live or (bool(tid) and tid in fm_live) or (
                isinstance(sid, str) and sid.startswith("rollout-") and sid[-36:] in fm_live
            )
            _scan_and_add(path, "codex", "Foreman", fm_repo, root, is_live)

    # 3. Antigravity Foreman (user + private profiles) and lane sessions
    if agy_folders_fn is not None:
        for folder in agy_folders_fn(Path(home), now):
            _scan_agy_folder(folder)
        for st in sorted(holder_map or {}):
            p_agy = Path(st) / "foreman/clients/antigravity/.gemini/antigravity-cli"
            if p_agy.is_dir():
                _scan_agy_folder(p_agy, forced_fm=(holder_map.get(st), (fm_roots or {}).get(st)))

    # 4. OpenCode Foreman (user + private profiles) and lane sessions
    if db_sig_fn is not None:
        if lane_map or fm_repos:
            data_home = Path(os.environ.get("XDG_DATA_HOME") or os.path.join(home, ".local", "share"))
            _scan_opencode_db(data_home / "opencode" / "opencode.db")
        for st in sorted(holder_map or {}):
            p_oc = Path(st) / "foreman/clients/opencode/data/opencode/opencode.db"
            if p_oc.exists():
                _scan_opencode_db(p_oc, forced_fm=(holder_map.get(st), (fm_roots or {}).get(st)))

    if changed and cache_path:
        live_files = {p: v for p, v in file_cache.items() if not _requests.gone(p)}
        cache["files"] = live_files
        cache["opencode"] = oc_cache
        _save_starter_cache(cache_path, cache_dir, cache)
    return windows
