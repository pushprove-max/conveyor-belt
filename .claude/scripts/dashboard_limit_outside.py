# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: incremental Antigravity and OpenCode lane cost readers,
# build-host spend ledgers, and today/7-day/per-project outside-cost rollups.
import contextlib
import json
import os
import sqlite3
import sys
from datetime import datetime, timedelta
from pathlib import Path

# Only dashboard_limit*.py siblings: a card's copy of the engine holds no other Board script (codecache(),
# conveyor/lib/install.sh).
import dashboard_limit_requests as _requests
import dashboard_limit_starters as _starters
import dashboard_limit_usage as _usage
from dashboard_limit_rollups import (  # noqa: F401
    _call_cost,
    _models_run,
    _resolve_model,
    ledger_cost,
    summarize_items,
)

AGY_TOKEN_KEYS = ("input_tokens", "cache_read_tokens", "output_tokens", "cache_write_tokens")
AGY_TOKEN_BYTES = tuple(f'"{k}"'.encode() for k in AGY_TOKEN_KEYS)


def week_start(now):
    """Host-local midnight 6 days before `now`'s day (7 calendar days, matching snapshot parts.days())."""
    d = datetime.fromtimestamp(now).date() - timedelta(days=6)
    return datetime(d.year, d.month, d.day).timestamp()


def _num_or_none(d, key, *, default=0):
    if not isinstance(d, dict):
        return None
    if key not in d or d[key] is None:
        return default
    v = d[key]
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def _lane_map(host):
    """[(expanded_worktree, repo), ...] for every lane configured in host.json, longest path first."""
    out = []
    for record in (host or {}).get("records") or []:
        if not isinstance(record, dict):
            continue
        repo = record.get("repo") if isinstance(record.get("repo"), str) and record.get("repo") else None
        for lane in (record.get("lanes") or {}).values():
            if isinstance(lane, dict) and isinstance(lane.get("worktree"), str) and lane["worktree"]:
                wt = os.path.expanduser(lane["worktree"])
                if not _requests.card_of(wt):
                    out.append((wt, repo))
    out.sort(key=lambda pair: len(pair[0]), reverse=True)
    return out


def _match_lane(folder, lane_map):
    """Return (True, repo) when `folder` is inside a configured lane worktree (not a card), else (False, None)."""
    if not folder or _requests.card_of(folder):
        return False, None
    for wt, repo in lane_map:
        if _requests.under(folder, [wt]):
            return True, repo
    return False, None


def _valid_agy_cache(cache):
    return (isinstance(cache, dict) and cache.get("version") == 2
            and all(isinstance(cache.get(k), dict) for k in ("files", "requests", "cwd", "session", "repo", "starts"))
            and isinstance(cache.get("unread", []), list))


def _valid_oc_cache(cache):
    return (isinstance(cache, dict) and cache.get("version") == 4
            and all(isinstance(cache.get(k), dict) for k in ("requests", "costs", "cwd", "session", "repo", "cursors", "starts", "roots"))
            and isinstance(cache.get("unread", []), list))


def antigravity_folders(home, now):
    state = Path(os.getenv("XDG_STATE_HOME") or home / ".local/state")
    registry = state / "conveyor/agy-data-dirs.json"
    folders = [home / ".gemini/antigravity-cli", Path(os.getenv("ANTIGRAVITY_APP_DATA_DIR", ""))]
    try:
        entries = json.loads(registry.read_text())
        if not isinstance(entries, dict):
            raise TypeError("expected a directory to timestamp mapping")
        folders.extend(Path(path) for path, seen in entries.items()
                       if type(seen) is int and now - 30 * 86400 <= seen <= now)
    except FileNotFoundError:
        pass
    except (OSError, TypeError, ValueError) as error:
        print(f"{registry}: {error}", file=sys.stderr)
    for folder in dict.fromkeys(folders):
        try:
            if folder.is_absolute() and folder.is_dir():
                yield folder
        except (OSError, ValueError) as error:
            print(f"{folder}: {error}", file=sys.stderr)


def _agy_first_ts(folder, cid, allowed_roots):
    """Read the earliest parseable created_at/timestamp from an Antigravity transcript."""
    path = _starters.agy_transcript_path(folder, cid, full_only=False)
    if path is None:
        return None
    fd, _ = _starters.open_validated_file(path, allowed_roots)
    with os.fdopen(fd, "rb") as f:
        for line in f:
            if not line.endswith(b"\n"):
                break
            if b'"created_at"' not in line and b'"timestamp"' not in line:
                continue
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if not isinstance(r, dict):
                continue
            at = _usage.epoch(r.get("created_at") or r.get("timestamp"))
            if at is not None:
                return at
    return None


def _classify_agy_conv(cid, root_cid, ws_paths, lane_map, fm_repos, excluded, starters, root_start, now):
    """Classify an Antigravity conversation -> (kind, repo, ws) or (None, None, None)."""
    if cid in excluded or root_cid in excluded:
        return None, None, None
    ws = ws_paths[0] if ws_paths else ""
    for candidate in ws_paths:
        ok, repo = _match_lane(candidate, lane_map)
        if ok:
            return "Lanes", repo, candidate
    is_fm, repo = _fm_match(root_cid, fm_repos)
    if not is_fm:
        is_fm, repo = _fm_match(cid, fm_repos)
    if is_fm:
        return "Foreman", repo, ws
    if ws and _starters.excluded_worktree(ws):
        return None, None, None
    if starters and root_start is not None:
        kind, s_repo = _starters.match_starter("agy", root_start, ws, True, starters, now)
        if kind:
            return kind, s_repo, ws
    return None, None, None


def _agy_row(r, conv_id, path, line_off, last_model, st_mtime, now):
    """Parse one Antigravity transcript_full.jsonl line with token counts.

    Returns (call_key, row, new_last_model) or None when the line has no token counts.
    """
    if not isinstance(r, dict) or not any(k in r and r[k] is not None for k in AGY_TOKEN_KEYS):
        return None
    inp_raw = _num_or_none(r, "input_tokens")
    read = _num_or_none(r, "cache_read_tokens")
    write = _num_or_none(r, "cache_write_tokens")
    out = _num_or_none(r, "output_tokens")
    # Match conveyor/lib/agy.sh AGYUSE: input_tokens may include cache_read_tokens or exclude them.
    if inp_raw is not None and read is not None:
        inp = inp_raw - read if inp_raw >= read else inp_raw
    else:
        inp = inp_raw
    raw_model = r.get("model")
    if isinstance(raw_model, str) and raw_model:
        last_model = raw_model
    model = last_model
    # Store raw model IDs so later pack price/alias overrides apply at summarize_items() time.
    model_key = model if isinstance(model, str) and model else "unknown Antigravity model"
    at = _usage.epoch(r.get("created_at") or r.get("timestamp"))
    if at is None:
        at = min(int(st_mtime), int(now))
    rid = r.get("response_id")
    si = r.get("step_index")
    if isinstance(rid, str) and rid:
        key = f"agy:{rid}"
    elif si is not None and not isinstance(si, bool):
        key = f"agy:{conv_id}:{si}"
    else:
        key = f"agy:{path}:{line_off}"
    return key, [at, model_key, inp, write, 0, read, out], last_model


def antigravity_lane_requests(home, cache_dir, since, now, lane_map, *,
                              missed=None, starters=None, fm_repos=None, excluded_sids=None,
                              fm_out=None, fm_missed=None):
    """Incremental Antigravity calls from `transcript_full.jsonl` in `[since, now]`.

    Returns [(row, None, cwd, session_id, repo), ...] for lane-attributed calls.
    When `fm_out` is provided, Foreman-attributed calls (Foreman's own session or Foreman-started
    `agy` runs) are appended to `fm_out`. Unreadable sessions are appended to `missed` (lanes)
    or `fm_missed` (Foremen).
    """
    missed = [] if missed is None else missed
    fm_missed = [] if fm_missed is None else fm_missed
    fm_map = fm_repos or {}
    excluded = excluded_sids or set()
    agy_starts = [w[3] for w in (starters or ()) if w[3] is not None and _starters.command_names_cli(w[5], "agy")]
    min_agy_start = min(agy_starts) if agy_starts else None
    if not lane_map and not fm_map and min_agy_start is None:
        return []
    cache_path = os.path.join(cache_dir, "antigravity-lane-requests.json")
    _usage.private_mode(cache_path)
    cache = _requests._load_cache(cache_path, _valid_agy_cache)
    files = dict(cache.get("files", {}))
    seen = dict(cache.get("requests", {}))
    where = dict(cache.get("cwd", {}))
    sess = dict(cache.get("session", {}))
    repos = dict(cache.get("repo", {}))
    starts = dict(cache.get("starts", {}))
    missing = set(cache.get("unread", []))
    live_files = {}
    live_kinds = {}
    changed = False

    def _record_miss(kind, path, repo, err):
        if kind == "Foreman":
            fm_missed.append((path, repo, err))
        else:
            missed.append((path, repo, err))

    folders = list(antigravity_folders(Path(home), now))
    for folder in folders:
        allowed_roots = [str(folder)]
        rows = _starters.agy_all_conversations(
            folder, missed, fm_missed=fm_missed,
            record_lane_err=bool(lane_map), record_fm_err=bool(fm_map or min_agy_start is not None),
        )
        resolved = {cid: _starters.agy_resolve_conv(cid, rows) for cid in rows}
        for conv_id, (root_cid, ws_paths, db_ts) in resolved.items():
            root_start = db_ts if db_ts is not None else starts.get(root_cid)
            kind, repo, ws = _classify_agy_conv(
                conv_id, root_cid, ws_paths, lane_map, fm_map, excluded, None, root_start, now,
            )
            if kind is None and min_agy_start is not None and conv_id not in excluded and root_cid not in excluded:
                ws0 = ws_paths[0] if ws_paths else ""
                if not (ws0 and _starters.excluded_worktree(ws0)):
                    if root_start is None:
                        try:
                            root_path = _starters.agy_transcript_path(folder, root_cid, full_only=False)
                            if root_path is not None:
                                rfd, rst = _starters.open_validated_file(root_path, allowed_roots)
                                os.close(rfd)
                                if rst.st_mtime >= min_agy_start and rst.st_mtime >= since:
                                    root_start = _agy_first_ts(folder, root_cid, allowed_roots)
                                    if root_start is not None:
                                        starts[root_cid] = root_start
                                        changed = True
                        except FileNotFoundError:
                            pass
                        except (OSError, ValueError) as exc:
                            missed.append((f"{folder}:{root_cid}", None, str(exc)))
                            fm_missed.append((f"{folder}:{root_cid}", None, str(exc)))
                    kind, repo, ws = _classify_agy_conv(
                        conv_id, root_cid, ws_paths, lane_map, fm_map, excluded, starters, root_start, now,
                    )
            if kind is None:
                continue
            live_kinds[conv_id] = (kind, repo, ws)
            try:
                path = _starters.agy_transcript_path(folder, conv_id, full_only=True)
            except ValueError as exc:
                _record_miss(kind, f"{folder}:{conv_id}", repo, str(exc))
                continue
            if path is None:
                continue
            try:
                fd, st = _starters.open_validated_file(path, allowed_roots)
            except FileNotFoundError:
                missing.discard(path)
                continue
            except (OSError, ValueError) as exc:
                _record_miss(kind, path, repo, str(exc))
                missing.add(path)
                continue
            old = files.get(path)
            if old and len(old) == 4 and old[0] == st.st_mtime_ns and old[1] == st.st_size and path not in missing:
                os.close(fd)
                live_files[path] = old
                continue
            if st.st_mtime < since and path not in missing:
                os.close(fd)
                if old and len(old) == 4:
                    live_files[path] = old
                continue
            off = old[2] if old and len(old) == 4 else 0
            last_model = old[3] if old and len(old) == 4 else None
            if st.st_size < off:
                off, last_model = 0, None
            try:
                with os.fdopen(fd, "rb") as f:
                    f.seek(off)
                    for line in f:
                        if not line.endswith(b"\n"):
                            break
                        line_off = off
                        off += len(line)
                        if not any(tok in line for tok in AGY_TOKEN_BYTES):
                            if conv_id not in starts and (b'"created_at"' in line or b'"timestamp"' in line):
                                try:
                                    p0 = json.loads(line)
                                    t0 = _usage.epoch(p0.get("created_at") or p0.get("timestamp")) if isinstance(p0, dict) else None
                                    if t0 is not None:
                                        starts[conv_id] = t0
                                except ValueError:
                                    pass
                            continue
                        try:
                            parsed = json.loads(line)
                        except ValueError:
                            continue
                        if conv_id not in starts and isinstance(parsed, dict):
                            t0 = _usage.epoch(parsed.get("created_at") or parsed.get("timestamp"))
                            if t0 is not None:
                                starts[conv_id] = t0
                        res = _agy_row(parsed, conv_id, path, line_off, last_model, st.st_mtime, now)
                        if res is None:
                            continue
                        key, row, last_model = res
                        seen[key] = row
                        where[key], sess[key], repos[key] = ws, conv_id, repo
                missing.discard(path)
                changed = True
            except FileNotFoundError:
                missing.discard(path)
                continue
            except (OSError, ValueError) as exc:
                _record_miss(kind, path, repo, str(exc))
                missing.add(path)
            live_files[path] = [st.st_mtime_ns, st.st_size, off, last_model]

    cutoff = now - 2 * _usage.WEEK
    seen = {k: v for k, v in seen.items() if v[0] >= cutoff}
    where = {k: where.get(k) for k in seen}
    sess = {k: sess.get(k) for k in seen}
    repos = {k: repos.get(k) for k in seen}
    starts = {cid: t for cid, t in starts.items() if isinstance(t, (int, float)) and t >= cutoff}
    missing = {p for p in missing if not _requests.gone(p)}
    data = {
        "version": 2, "files": live_files, "requests": seen,
        "cwd": where, "session": sess, "repo": repos, "starts": starts,
        "unread": sorted(missing), "complete": not missing,
        "covered": _requests.covered(cache.get("covered"), since, now), "cycle": now,
    }
    if changed or any(cache.get(k) != data.get(k) for k in ("files", "unread", "covered", "starts")):
        os.makedirs(cache_dir, exist_ok=True)
        _requests._save_cache(cache_path, data)
    out = []
    for k, row in seen.items():
        if not (since <= row[0] <= now):
            continue
        cid = sess.get(k)
        if cid in live_kinds:
            kind, repo, ws = live_kinds[cid]
            item = (row, None, ws or where.get(k), cid, repo)
            if kind == "Foreman":
                if fm_out is not None:
                    fm_out.append(item)
            else:
                out.append(item)
        else:
            ok, repo = _match_lane(where.get(k), lane_map)
            if ok:
                out.append((row, None, where.get(k), cid, repo))
    return out


def _oc_row(msg_id, time_created, raw_data):
    """Parse one OpenCode session_message row with `tokens`.

    Returns (call_key, row, direct_cost) or None when the message has no `tokens` dict.
    """
    if not isinstance(raw_data, str) or '"tokens"' not in raw_data:
        return None
    try:
        d = json.loads(raw_data)
    except ValueError:
        return None
    if not isinstance(d, dict) or not isinstance(d.get("tokens"), dict):
        return None
    tok = d["tokens"]
    inp = _num_or_none(tok, "input")
    cache = tok.get("cache")
    if cache is not None and not isinstance(cache, dict):
        write = read = None
    else:
        cache = cache or {}
        write = _num_or_none(cache, "write")
        read = _num_or_none(cache, "read")
    out_b = _num_or_none(tok, "output")
    reas = _num_or_none(tok, "reasoning")
    # Match conveyor/lib/session.sh ocuse: reasoning tokens are billed as output.
    out = None if out_b is None or reas is None else out_b + reas
    m = d.get("model")
    if isinstance(m, dict):
        pid = m.get("providerID") if isinstance(m.get("providerID"), str) else ""
        mid = m.get("id") if isinstance(m.get("id"), str) else ""
        model = f"opencode:{pid}/{mid}" if pid and mid else (f"opencode:{mid}" if mid else "")
    elif isinstance(m, str):
        model = m
    else:
        model = ""
    # Store raw model IDs so later pack price/alias overrides apply at summarize_items() time.
    price_model = model or "unknown OpenCode model"
    c = d.get("cost")
    direct_cost = float(c) if not isinstance(c, bool) and isinstance(c, (int, float)) and c > 0 else None
    at = time_created / 1000.0 if isinstance(time_created, (int, float)) and not isinstance(time_created, bool) else None
    if at is None:
        return None
    return f"oc:{msg_id}", [at, price_model, inp, write, 0, read, out], direct_cost


def _db_sig(db_path):
    """Return [ino, size, mtime_ns, wal_size, wal_mtime_ns] or None if db_path does not exist."""
    try:
        st = os.stat(db_path)
    except FileNotFoundError:
        return None
    wal_size = wal_mtime = 0
    try:
        wst = os.stat(str(db_path) + "-wal")
        wal_size, wal_mtime = wst.st_size, wst.st_mtime_ns
    except OSError:
        pass
    return [st.st_ino, st.st_size, st.st_mtime_ns, wal_size, wal_mtime]


def opencode_lane_requests(home, cache_dir, since, now, lane_map, *,
                           missed=None, starters=None, fm_repos=None, excluded_sids=None,
                           fm_out=None, fm_missed=None):
    """Incremental OpenCode calls from `opencode.db` `session_message` in `[since, now]`.

    Uses `cost` when positive; falls back to the price table when `cost` is 0 or absent.
    Checks file inode/size/mtime plus `-wal` size/mtime to skip opening SQLite when unchanged.
    Returns [(row, direct_cost, cwd, session_id, repo), ...] for lane-attributed calls; when
    `fm_out` is provided, Foreman-attributed calls are appended to `fm_out`.
    """
    missed = [] if missed is None else missed
    fm_missed = [] if fm_missed is None else fm_missed
    fm_map = fm_repos or {}
    excluded = excluded_sids or set()
    s_sig = _starters.starter_sig(starters, "opencode")
    if not lane_map and not fm_map and not s_sig:
        return []
    data_home = Path(os.environ.get("XDG_DATA_HOME") or os.path.join(home, ".local", "share"))
    db_path = data_home / "opencode" / "opencode.db"
    sig = _db_sig(db_path)
    if sig is None:
        return []
    cache_path = os.path.join(cache_dir, "opencode-lane-requests.json")
    _usage.private_mode(cache_path)
    cache = _requests._load_cache(cache_path, _valid_oc_cache)
    seen = dict(cache.get("requests", {}))
    costs = dict(cache.get("costs", {}))
    where = dict(cache.get("cwd", {}))
    sess = dict(cache.get("session", {}))
    repos = dict(cache.get("repo", {}))
    starts = dict(cache.get("starts", {}))
    roots = dict(cache.get("roots", {}))
    prev_sig = cache.get("dbSig")
    cursors = dict(cache.get("cursors", {})) if isinstance(prev_sig, list) and prev_sig and prev_sig[0] == sig[0] else {}
    missing = set(cache.get("unread", []))
    held = cache.get("covered")
    covers_since = isinstance(held, list) and len(held) == 2 and isinstance(held[0], (int, float)) and held[0] <= since
    t_sig = json.dumps([sorted(lane_map or ()), sorted(fm_map.items()), sorted(excluded)], separators=(",", ":"))

    def _classify_oc(sid, root_sid, directory, root_start):
        if sid in excluded or root_sid in excluded:
            return None, None
        ok, repo = _match_lane(directory, lane_map)
        if ok:
            return "Lanes", repo
        is_fm, repo = _fm_match(root_sid, fm_map)
        if not is_fm:
            is_fm, repo = _fm_match(sid, fm_map)
        if is_fm:
            return "Foreman", repo
        if directory and _starters.excluded_worktree(directory):
            return None, None
        if s_sig and root_start is not None:
            kind, s_repo = _starters.match_starter("opencode", root_start, directory, True, starters, now)
            if kind:
                return kind, s_repo
        return None, None

    def _collect(kinds_map=None):
        out = []
        for k, row in seen.items():
            if not (since <= row[0] <= now):
                continue
            sid = sess.get(k)
            if kinds_map is not None and sid in kinds_map:
                kind, repo = kinds_map[sid]
            else:
                root_sid = roots.get(sid, sid)
                kind, repo = _classify_oc(sid, root_sid, where.get(k), starts.get(root_sid, starts.get(sid)))
            if kind is None:
                continue
            item = (row, costs.get(k), where.get(k), sid, repo)
            if kind == "Foreman":
                if fm_out is not None:
                    fm_out.append(item)
            else:
                out.append(item)
        return out

    if (
        cache.get("dbSig") == sig
        and cache.get("starterSig", "") == s_sig
        and cache.get("targetSig", "") == t_sig
        and covers_since
        and not missing
    ):
        return _collect()

    live_kinds = {}
    try:
        with contextlib.closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=0)) as db:
            tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if "session_v2" not in tables or "session_message" not in tables:
                return _collect()
            all_sess = _starters.oc_all_sessions(db)

            since_ms = int(since * 1000)
            live_sids = set()
            for sid in all_sess:
                root_sid, directory, root_tc = _starters.oc_resolve_session(sid, all_sess)
                if root_tc is None and s_sig and sid not in excluded and root_sid not in excluded:
                    if root_sid in starts:
                        root_tc = starts[root_sid]
                    else:
                        row_tc = db.execute(
                            "SELECT MIN(time_created) FROM session_message WHERE session_id = ?", (root_sid,)
                        ).fetchone()
                        if row_tc and row_tc[0] is not None:
                            root_tc = _starters._ts_sec(row_tc[0])
                if root_tc is not None:
                    starts[root_sid] = root_tc
                    starts[sid] = root_tc
                roots[sid] = root_sid
                kind, repo = _classify_oc(sid, root_sid, directory, root_tc)
                if kind is None:
                    continue
                live_kinds[sid] = (kind, repo)
                live_sids.add(sid)
                cur = cursors.get(sid)
                valid_cur = isinstance(cur, (int, float)) and not isinstance(cur, bool)
                has_cur = covers_since and valid_cur and cur >= since_ms
                if has_cur:
                    query = (
                        "SELECT id, time_created, time_updated, data FROM session_message "
                        "WHERE session_id = ? AND time_created >= ? AND time_updated >= ? "
                        "ORDER BY time_updated, id"
                    )
                    params = (sid, since_ms, cur)
                else:
                    query = (
                        "SELECT id, time_created, time_updated, data FROM session_message "
                        "WHERE session_id = ? AND time_created >= ? "
                        "ORDER BY time_updated, id"
                    )
                    params = (sid, since_ms)
                sess_cur = cur if valid_cur else None
                for msg_id, time_created, time_updated, raw_data in db.execute(query, params):
                    res = _oc_row(msg_id, time_created, raw_data)
                    if res is None:
                        continue
                    key, row, direct_cost = res
                    seen[key] = row
                    costs[key] = direct_cost
                    where[key], sess[key], repos[key] = directory, sid, repo
                    # Advance only after a parsed row so in-place updates via time_updated are not skipped.
                    if (
                        isinstance(time_updated, (int, float)) and not isinstance(time_updated, bool)
                        and (sess_cur is None or time_updated > sess_cur)
                    ):
                        sess_cur = time_updated
                if sess_cur is not None:
                    cursors[sid] = sess_cur
            cursors = {sid: c for sid, c in cursors.items() if sid in live_sids}
        missing.discard(str(db_path))
    except (sqlite3.Error, OSError) as exc:
        if lane_map:
            missed.append((str(db_path), None, str(exc)))
        if fm_map or s_sig:
            fm_missed.append((str(db_path), None, str(exc)))
        missing.add(str(db_path))

    cutoff = now - 2 * _usage.WEEK
    seen = {k: v for k, v in seen.items() if v[0] >= cutoff}
    costs = {k: costs.get(k) for k in seen}
    where = {k: where.get(k) for k in seen}
    sess = {k: sess.get(k) for k in seen}
    repos = {k: repos.get(k) for k in seen}
    starts = {sid: t for sid, t in starts.items() if isinstance(t, (int, float)) and t >= cutoff}
    live_sids_kept = set(sess.values()) | set(starts)
    roots = {sid: r for sid, r in roots.items() if sid in live_sids_kept}
    data = {
        "version": 4, "dbSig": sig, "starterSig": s_sig, "targetSig": t_sig,
        "requests": seen, "costs": costs, "cwd": where, "session": sess, "repo": repos,
        "starts": starts, "roots": roots, "cursors": cursors,
        "unread": sorted(missing), "complete": not missing,
        "covered": _requests.covered(held, since, now), "cycle": now,
    }
    os.makedirs(cache_dir, exist_ok=True)
    _requests._save_cache(cache_path, data)
    return _collect(live_kinds if live_kinds else None)


_fm_match = _starters.fm_match


def outside_totals(sources, host, checkout, midnight, week_since, now, holder_map, fm_by_state=None, *,
                   extra_lanes=(), extra_fm=(), lane_missed=(), fm_lost_states=(), fm_missed=(), main_lost=False,
                   limit_out=None, include_fm_ledgers=False, models_out=None, project_prices=None,
                   session_meta=None, starter_windows=None, excluded_sids=None):
    """Compute today, 7-day, and per-project Foreman and Lanes spend across all CLIs.

    Returns (today, week, by_repo) where each window is `{"Foreman": summary, "Lanes": summary}`.
    A grouped Foreman counts once under the first project of its group. Card worktrees are excluded.
    models_out, a dict, is given each project's models of the week ({repo: [model ID]}; "project" with no records, as
    limit_out). project_prices ({repo: `_pricing.tables_of()`}) prices each project's calls at its own prices in
    force; a project it does not name has the machine's.
    """
    own = project_prices or {}
    holders_dict = holder_map if isinstance(holder_map, dict) else {st: None for st in holder_map}
    fm_repos = _usage.foreman_session_repos(host, checkout, history=True)
    lmap = _lane_map(host)
    excluded = excluded_sids or set()
    smeta = session_meta or {}
    cl_meta = smeta.get("claude") or {}
    cx_meta = smeta.get("codex") or {}
    cx_by_thread = _starters.codex_thread_map(cx_meta)

    fm_today, fm_week = [], []
    ln_today, ln_week = [], []
    by_repo_fm_t, by_repo_fm_w = {}, {}
    by_repo_ln_t, by_repo_ln_w = {}, {}

    def _add(target_t, target_w, repo_t, repo_w, item, repo):
        at, item = item[0][0], (*item, own.get(repo))
        if week_since <= at <= now:
            target_w.append(item)
            if repo:
                repo_w.setdefault(repo, []).append(item)
        if midnight <= at <= now:
            target_t.append(item)
            if repo:
                repo_t.setdefault(repo, []).append(item)

    for state, rows in (fm_by_state or {}).items():
        repo = holders_dict.get(state)
        for row in rows or []:
            _add(fm_today, fm_week, by_repo_fm_t, by_repo_fm_w, (row, None), repo)

    for src in sources:
        if len(src) == 3:
            rows, places, cli = src
        else:
            rows, places = src
            cli = None
        for row, (folder, sid) in zip(rows or [], places):
            if _starters.excluded_worktree(folder):
                continue
            root_sid = sid
            root_start = root_source = root_cwd = tid = None
            if cli == "codex" and isinstance(sid, str):
                root_sid, root_start, root_source, root_cwd = _starters.resolve_codex_root(sid, cx_meta, cx_by_thread)
                entry = cx_meta.get(sid)
                tid = entry[5] if isinstance(entry, (list, tuple)) and len(entry) >= 6 else None
                if root_cwd and _starters.excluded_worktree(root_cwd):
                    continue
            if sid in excluded or root_sid in excluded or (tid and tid in excluded):
                continue
            is_fm, repo = _fm_match(sid, fm_repos)
            if not is_fm and root_sid != sid:
                is_fm, repo = _fm_match(root_sid, fm_repos)
            if not is_fm and tid:
                is_fm, repo = _fm_match(tid, fm_repos)
            if is_fm:
                _add(fm_today, fm_week, by_repo_fm_t, by_repo_fm_w, (row, None), repo)
                continue
            ok, repo = _match_lane(folder, lmap)
            if ok:
                _add(ln_today, ln_week, by_repo_ln_t, by_repo_ln_w, (row, None), repo)
                continue
            if starter_windows and cli in ("claude", "codex"):
                if cli == "claude":
                    cm = cl_meta.get(sid)
                    run_start = cm[0] if isinstance(cm, (list, tuple)) and len(cm) >= 2 else None
                    is_ni = isinstance(cm, (list, tuple)) and len(cm) >= 2 and cm[1] == "sdk-cli"
                    match_folder = folder
                else:
                    run_start = root_start
                    is_ni = root_source == "exec"
                    match_folder = root_cwd or folder
                kind, s_repo = _starters.match_starter(cli, run_start, match_folder, is_ni, starter_windows, now)
                if kind == "Foreman":
                    _add(fm_today, fm_week, by_repo_fm_t, by_repo_fm_w, (row, None), s_repo)
                elif kind == "Lanes":
                    _add(ln_today, ln_week, by_repo_ln_t, by_repo_ln_w, (row, None), s_repo)

    for row, direct_cost, folder, sid, repo in extra_lanes:
        if _starters.excluded_worktree(folder) or sid in excluded:
            continue
        _add(ln_today, ln_week, by_repo_ln_t, by_repo_ln_w, (row, direct_cost), repo)

    for row, direct_cost, folder, sid, repo in extra_fm:
        if _starters.excluded_worktree(folder) or sid in excluded:
            continue
        _add(fm_today, fm_week, by_repo_fm_t, by_repo_fm_w, (row, direct_cost), repo)

    fm_partial = bool(main_lost) or bool(fm_lost_states) or bool(fm_missed)
    ln_partial = bool(main_lost) or bool(lane_missed)
    lane_bad_repos = {r for _, r, *_ in lane_missed if r}
    lane_bad_all = any(not r for _, r, *_ in lane_missed)
    fm_bad_repos = {holders_dict.get(st) for st in fm_lost_states if holders_dict.get(st)}
    fm_bad_repos.update(r for _, r, *_ in fm_missed if r)
    fm_bad_all = any(not r for _, r, *_ in fm_missed)

    def _finish_fm_ledgers(s, states, since):
        for cli in ("opencode", "antigravity"):
            s = ledger_cost(states, f"foreman/{cli}-spend.jsonl", since, now, s, {st: own.get(r) for st, r in holders_dict.items()})
        s.setdefault("leftOut", 0)
        s.setdefault("partial", False)
        return s

    def _finish_fm(items, states, since, is_partial):
        s = summarize_items(items, partial=is_partial)
        return _finish_fm_ledgers(s, states, since)

    holders_list = list(holders_dict.keys())
    fm_today_base = summarize_items(fm_today, partial=fm_partial)
    fm_today_base.setdefault("leftOut", 0)
    fm_today_base.setdefault("partial", False)
    today = {
        "Foreman": _finish_fm_ledgers(fm_today_base, holders_list, midnight),
        "Lanes": summarize_items(ln_today, partial=ln_partial),
    }
    week = {
        "Foreman": _finish_fm(fm_week, holders_list, week_since, fm_partial),
        "Lanes": summarize_items(ln_week, partial=ln_partial),
    }

    all_repos = sorted({
        *(rec["repo"] for rec in ((host or {}).get("records") or [])
          if isinstance(rec, dict) and isinstance(rec.get("repo"), str) and rec["repo"]),
        *(r for r in holders_dict.values() if r),
        *(r for _, r in lmap if r),
        *by_repo_fm_w.keys(),
        *by_repo_ln_w.keys(),
    })
    by_repo = {}
    day_label = datetime.fromtimestamp(now).strftime("%Y-%m-%d")
    read_at = _usage.iso(now)

    def _limit_row(fm_row, ln_row, fm_part, ln_part):
        if main_lost or fm_part or ln_part:
            return None
        return {
            "day": day_label,
            "readAt": read_at,
            "usd": {
                "Foreman": round(float(fm_row["usd"]), 6) if fm_row.get("usd") is not None else 0.0,
                "Lanes": round(float(ln_row["usd"]), 6) if ln_row.get("usd") is not None else 0.0,
            },
            "unpriced": {
                "Foreman": int(fm_row.get("leftOut") or 0),
                "Lanes": int(ln_row.get("leftOut") or 0),
            },
        }

    for repo in all_repos:
        if models_out is not None and (ran := _models_run(by_repo_fm_w.get(repo, []) + by_repo_ln_w.get(repo, []))):
            models_out[repo] = ran
        r_states = [st for st, r in holders_dict.items() if r == repo]
        r_fm_part = bool(main_lost) or fm_bad_all or repo in fm_bad_repos
        r_ln_part = bool(main_lost) or lane_bad_all or repo in lane_bad_repos
        r_fm_base = summarize_items(by_repo_fm_t.get(repo, ()), partial=r_fm_part)
        r_fm_base.setdefault("leftOut", 0)
        r_fm_base.setdefault("partial", False)
        r_fm_full = _finish_fm_ledgers(r_fm_base, r_states, midnight)
        r_ln_t = summarize_items(by_repo_ln_t.get(repo, ()), partial=r_ln_part)
        by_repo[repo] = {
            "today": {
                "Foreman": r_fm_full,
                "Lanes": r_ln_t,
            },
            "week": {
                "Foreman": _finish_fm(by_repo_fm_w.get(repo, ()), r_states, week_since, r_fm_part),
                "Lanes": summarize_items(by_repo_ln_w.get(repo, ()), partial=r_ln_part),
            },
        }
        if limit_out is not None:
            row = _limit_row(r_fm_full if include_fm_ledgers else r_fm_base, r_ln_t, r_fm_part, r_ln_part)
            if row is not None:
                limit_out[repo] = row
    if models_out is not None and not ((host or {}).get("records")) and (ran := _models_run(fm_week + ln_week)):
        models_out["project"] = ran
    if limit_out is not None and not ((host or {}).get("records")):
        row = _limit_row(today["Foreman"] if include_fm_ledgers else fm_today_base, today["Lanes"], fm_partial, ln_partial)
        if row is not None:
            limit_out["project"] = row
    return today, week, by_repo


def outside_cost(sources, host, checkout, midnight, now, holders, fm, *,
                 extra_lanes=(), lane_missed=(), fm_lost=False, main_lost=False):
    """Today's Conveyor sessions outside cards, across the machine. Keep unrelated CLI use out."""
    fm_by_state = None
    if fm:
        first_state = next(iter(holders), None) if holders else None
        fm_by_state = {first_state: fm} if first_state else {"": fm}
    holders_map = holders if isinstance(holders, dict) else {st: None for st in holders}
    today, _, _ = outside_totals(
        sources, host, checkout, midnight, midnight, now, holders_map, fm_by_state,
        extra_lanes=extra_lanes, lane_missed=lane_missed,
        fm_lost_states=("",) if fm_lost else (), main_lost=main_lost,
    )
    return today
