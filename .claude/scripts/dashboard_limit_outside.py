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
from urllib.parse import unquote

# Only dashboard_limit*.py siblings: a card's copy of the engine holds no other Board script (codecache(),
# conveyor/lib/install.sh).
import dashboard_limit_pricing as _pricing
import dashboard_limit_requests as _requests
import dashboard_limit_usage as _usage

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
    return (isinstance(cache, dict) and cache.get("version") == 1
            and all(isinstance(cache.get(k), dict) for k in ("files", "requests", "cwd", "session", "repo"))
            and isinstance(cache.get("unread", []), list))


def _valid_oc_cache(cache):
    return (isinstance(cache, dict) and cache.get("version") == 3
            and all(isinstance(cache.get(k), dict) for k in ("requests", "costs", "cwd", "session", "repo", "cursors"))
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


def _agy_session_workspaces(folder, lane_map, missed):
    """{conversation_id: (workspace_path, repo)} for Antigravity conversations in configured lane worktrees."""
    db_path = Path(folder) / "conversation_summaries.db"
    if not db_path.exists():
        return {}
    rows = {}
    try:
        with contextlib.closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=0)) as db:
            cols = {r[1] for r in db.execute("PRAGMA table_info(conversation_summaries)")}
            if "conversation_id" not in cols or "workspace_uris" not in cols:
                return {}
            parent_col = "parent_conversation_id" if "parent_conversation_id" in cols else "''"
            spawner_col = "spawner_conversation_id" if "spawner_conversation_id" in cols else "''"
            for cid, uris_raw, parent_id, spawner_id in db.execute(
                f"SELECT conversation_id, workspace_uris, {parent_col}, {spawner_col} FROM conversation_summaries"
            ):
                if isinstance(cid, str) and cid:
                    rows[cid] = (uris_raw, parent_id or spawner_id or "")
    except (sqlite3.Error, OSError) as exc:
        missed.append((str(db_path), None, str(exc)))
        return {}

    def _uris_of(cid):
        seen = set()
        cur = cid
        while cur and cur not in seen and cur in rows:
            seen.add(cur)
            raw, parent = rows[cur]
            try:
                parsed = json.loads(raw) if isinstance(raw, str) and raw else []
            except ValueError:
                parsed = []
            if isinstance(parsed, list):
                paths = [unquote(u[7:]) for u in parsed if isinstance(u, str) and u.startswith("file://")]
                if paths:
                    return paths
            cur = parent if isinstance(parent, str) else ""
        return []

    matched = {}
    for cid in rows:
        for ws in _uris_of(cid):
            ok, repo = _match_lane(ws, lane_map)
            if ok:
                matched[cid] = (ws, repo)
                break
    return matched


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


def antigravity_lane_requests(home, cache_dir, since, now, lane_map, *, missed=None):
    """Incremental Antigravity lane calls from `transcript_full.jsonl` in `[since, now]`.

    Returns [(row, None, cwd, session_id, repo), ...]. Only conversations whose workspace matches
    a configured non-card lane worktree are read. Unreadable sessions are appended to `missed`.
    """
    missed = [] if missed is None else missed
    if not lane_map:
        return []
    cache_path = os.path.join(cache_dir, "antigravity-lane-requests.json")
    _usage.private_mode(cache_path)
    cache = _requests._load_cache(cache_path, _valid_agy_cache)
    files = dict(cache.get("files", {}))
    seen = dict(cache.get("requests", {}))
    where = dict(cache.get("cwd", {}))
    sess = dict(cache.get("session", {}))
    repos = dict(cache.get("repo", {}))
    missing = set(cache.get("unread", []))
    live_files = {}
    changed = False

    folders = list(antigravity_folders(Path(home), now))
    for folder in folders:
        matched = _agy_session_workspaces(folder, lane_map, missed)
        for conv_id, (ws, repo) in matched.items():
            path = str(Path(folder) / "brain" / conv_id / ".system_generated" / "logs" / "transcript_full.jsonl")
            try:
                st = os.stat(path)
            except FileNotFoundError:
                missing.discard(path)
                continue
            except OSError as exc:
                missed.append((path, repo, str(exc)))
                missing.add(path)
                continue
            old = files.get(path)
            if old and len(old) == 4 and old[0] == st.st_mtime_ns and old[1] == st.st_size and path not in missing:
                live_files[path] = old
                continue
            if st.st_mtime < since and path not in missing:
                if old and len(old) == 4:
                    live_files[path] = old
                continue
            off = old[2] if old and len(old) == 4 else 0
            last_model = old[3] if old and len(old) == 4 else None
            if st.st_size < off:
                off, last_model = 0, None
            try:
                with open(path, "rb") as f:
                    f.seek(off)
                    for line in f:
                        if not line.endswith(b"\n"):
                            break
                        line_off = off
                        off += len(line)
                        if not any(tok in line for tok in AGY_TOKEN_BYTES):
                            continue
                        try:
                            parsed = json.loads(line)
                        except ValueError:
                            continue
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
            except OSError as exc:
                missed.append((path, repo, str(exc)))
                missing.add(path)
            live_files[path] = [st.st_mtime_ns, st.st_size, off, last_model]

    cutoff = now - 2 * _usage.WEEK
    seen = {k: v for k, v in seen.items() if v[0] >= cutoff}
    where = {k: where.get(k) for k in seen}
    sess = {k: sess.get(k) for k in seen}
    repos = {k: repos.get(k) for k in seen}
    missing = {p for p in missing if not _requests.gone(p)}
    data = {
        "version": 1, "files": live_files, "requests": seen,
        "cwd": where, "session": sess, "repo": repos,
        "unread": sorted(missing), "complete": not missing,
        "covered": _requests.covered(cache.get("covered"), since, now), "cycle": now,
    }
    if changed or any(cache.get(k) != data.get(k) for k in ("files", "unread", "covered")):
        os.makedirs(cache_dir, exist_ok=True)
        _requests._save_cache(cache_path, data)
    out = []
    for k, row in seen.items():
        if since <= row[0] <= now:
            ok, repo = _match_lane(where.get(k), lane_map)
            if ok:
                out.append((row, None, where.get(k), sess.get(k), repo))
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


def opencode_lane_requests(home, cache_dir, since, now, lane_map, *, missed=None):
    """Incremental OpenCode lane calls from `opencode.db` `session_message` in `[since, now]`.

    Uses `cost` when positive; falls back to the price table when `cost` is 0 or absent.
    Checks file inode/size/mtime plus `-wal` size/mtime to skip opening SQLite when unchanged.
    Returns [(row, direct_cost, cwd, session_id, repo), ...].
    """
    missed = [] if missed is None else missed
    if not lane_map:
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
    prev_sig = cache.get("dbSig")
    cursors = dict(cache.get("cursors", {})) if isinstance(prev_sig, list) and prev_sig and prev_sig[0] == sig[0] else {}
    missing = set(cache.get("unread", []))
    held = cache.get("covered")
    covers_since = isinstance(held, list) and len(held) == 2 and isinstance(held[0], (int, float)) and held[0] <= since

    def _collect():
        out = []
        for k, row in seen.items():
            if since <= row[0] <= now:
                ok, repo = _match_lane(where.get(k), lane_map)
                if ok:
                    out.append((row, costs.get(k), where.get(k), sess.get(k), repo))
        return out

    if cache.get("dbSig") == sig and covers_since and not missing:
        return _collect()

    try:
        with contextlib.closing(sqlite3.connect(db_path.absolute().as_uri() + "?mode=ro", uri=True, timeout=0)) as db:
            tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if "session_v2" not in tables or "session_message" not in tables:
                return _collect()
            all_sess = {}
            for sid, parent_id, directory in db.execute("SELECT id, parent_id, directory FROM session_v2"):
                if isinstance(sid, str) and sid:
                    all_sess[sid] = (parent_id or "", directory if isinstance(directory, str) else "")

            def _dir_of(sid):
                visited = set()
                cur = sid
                while cur and cur not in visited and cur in all_sess:
                    visited.add(cur)
                    parent, d = all_sess[cur]
                    if d:
                        return d
                    cur = parent if isinstance(parent, str) else ""
                return ""

            since_ms = int(since * 1000)
            live_sids = set()
            for sid in all_sess:
                directory = _dir_of(sid)
                ok, repo = _match_lane(directory, lane_map)
                if not ok:
                    continue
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
        missed.append((str(db_path), None, str(exc)))
        missing.add(str(db_path))

    cutoff = now - 2 * _usage.WEEK
    seen = {k: v for k, v in seen.items() if v[0] >= cutoff}
    costs = {k: costs.get(k) for k in seen}
    where = {k: where.get(k) for k in seen}
    sess = {k: sess.get(k) for k in seen}
    repos = {k: repos.get(k) for k in seen}
    data = {
        "version": 3, "dbSig": sig, "requests": seen, "costs": costs,
        "cwd": where, "session": sess, "repo": repos, "cursors": cursors,
        "unread": sorted(missing), "complete": not missing,
        "covered": _requests.covered(held, since, now), "cycle": now,
    }
    os.makedirs(cache_dir, exist_ok=True)
    _requests._save_cache(cache_path, data)
    return _collect()


def _resolve_model(m):
    if not isinstance(m, str) or not m:
        return m
    found = _pricing.known(m)
    if found:
        return found
    if m.startswith("opencode:"):
        bare = m.removeprefix("opencode:").rsplit("/", 1)[-1]
        if bare:
            found = _pricing.known(bare)
            if found:
                return found
    return m


def _call_cost(row, reported):
    """(dollars, whether an estimate) of a call: as `_pricing.priced()` gives it when OpenCode reported no cost (None).
    Else, as a card's step (model_usd()), at the owner's price of its model, or of the model it is an alias of, in force
    when it ran; with none, the cost reported."""
    if reported is None:
        return _pricing.priced(row, _resolve_model)

    def now():
        m, k = row[1], _pricing.known(row[1])
        # The built-in table has no opencode: ID, so a row for one is the owner's.
        if k and (m.startswith("opencode:") or k in _pricing.OVERRIDDEN):
            return _pricing.priced(row, _pricing.known)
        return reported, False

    return _pricing.then(row[0], now, lambda got: got[0] is not None)


def summarize_items(items, *, partial=False):
    """Sum priced calls, tokens, estimates, and unpriced call count without dropping known spend.

    Each item is `(row, reported)` where `reported` is None or OpenCode's reported cost, a positive float
    (`_call_cost()`); a third part is the tables of its project's own prices (`_pricing.tables_of()`), None for the
    machine's.
    """
    tokens, has_tokens, tok_unknown = 0, False, False
    usd, priced_n, left_out = 0.0, 0, 0
    estimate = False
    for row, reported, *tables in items:
        for x in _requests.model_calls([row]):
            for i in (2, 3, 4, 6):
                v = x[i]
                if isinstance(v, (int, float)) and not isinstance(v, bool):
                    tokens += v
                    has_tokens = True
                else:
                    tok_unknown = True
        with _pricing.using(tables[0] if tables else None):
            c, guessed = _call_cost(row, reported)
        if c is None:
            left_out += 1
        else:
            usd += c
            priced_n += 1
        estimate |= guessed
    return {
        "tokens": tokens if has_tokens or not tok_unknown else None,
        "usd": usd if priced_n or not left_out else None,
        "estimate": estimate,
        "leftOut": left_out,
        "partial": bool(partial),
    }


def ledger_cost(states, path, since, now, previous=None, tables=None):
    """Sum entries in `[since, now]` from `<state>/<path>`, keeping known totals if an entry is unpriced. tables:
    {state: the tables of its project's own prices (`_pricing.tables_of()`)}, the machine's for a state not in it."""
    tokens, costs = [], []
    estimate = False
    partial = False
    left_out = 0
    if previous:
        prev_tok = previous.get("tokens")
        prev_usd = previous.get("usd")
        prev_lo = int(previous.get("leftOut") or 0)
        # Skip zero-item placeholders from summarize_items([]) or empty ledgers so unpriced/unread entries stay None.
        if prev_tok is None or prev_tok != 0 or (prev_usd is not None and prev_usd != 0) or prev_lo > 0:
            tokens.append(prev_tok)
            if prev_usd is not None:
                costs.append(prev_usd)
        estimate = bool(previous.get("estimate"))
        left_out = prev_lo
        partial = bool(previous.get("partial"))
    for state in states:
        file = os.path.join(state, path)
        try:
            with open(file) as stream:
                for line, raw in enumerate(stream, 1):
                    entry = json.loads(raw)
                    at = _usage.epoch(entry["time"])
                    if at is None:
                        raise ValueError(f"{file}:{line}: invalid spend time")
                    if not since <= at <= now:
                        continue
                    step = entry["step"]
                    if step is None and entry["usd"] == 0:  # No event reached a model.
                        continue
                    usage = step.get("usage")
                    if step.get("unread"):
                        tokens.append(None)
                    elif step.get("tokens"):
                        tokens.extend(step["tokens"].values())
                        for part in (step.get("stats") or {}).get("approvals", {}).get("parts", []):
                            tokens.extend(part["usage"][key] for key in ("input", "write", "output"))
                    elif usage:  # Claude plan and check records keep the usage split alone.
                        tokens.extend(usage[key] for key in ("input", "write", "write1h", "output"))
                    else:
                        tokens.append(None)
                    if path == "foreman/antigravity-spend.jsonl" and usage:
                        row = [at, step["model"], *(usage[k] for k in ("input", "write", "write1h", "read", "output"))]
                        with _pricing.using((tables or {}).get(state)):
                            c, guessed = _pricing.priced(row, lambda m: _pricing.known(m) or m)
                        if c is None:
                            left_out += 1
                        else:
                            costs.append(c)
                        estimate |= guessed
                    else:
                        c = entry["usd"]
                        if c is None:
                            left_out += 1
                        else:
                            costs.append(c)
        except FileNotFoundError:
            continue
        except OSError:
            partial = True
    known_tok = [t for t in tokens if t is not None]
    out = {
        "tokens": sum(known_tok) if known_tok or not tokens else None,
        "usd": sum(costs) if costs or not left_out else None,
        "estimate": estimate,
    }
    if left_out or (previous and "leftOut" in previous):
        out["leftOut"] = left_out
    if partial or (previous and "partial" in previous):
        out["partial"] = partial
    return out


def _fm_match(sid, fm_repos):
    if not isinstance(sid, str):
        return False, None
    if sid in fm_repos:
        return True, fm_repos[sid]
    if sid.startswith("rollout-") and sid[-36:] in fm_repos:
        return True, fm_repos[sid[-36:]]
    return False, None


def _models_run(items):
    """The model IDs the items' calls ran, sorted: for the alert of a model with no price (noprice(), lib/control.sh). A
    call of no model, or one whose record names none, has none; a speed's ID is its model's when that has no price."""
    out = set()
    for x in _requests.model_calls([row for row, *_ in items]):
        m = x[1]
        if not isinstance(m, str) or m in ("", "<synthetic>") or m.startswith("unknown "):
            continue
        m = m.removesuffix(_pricing.UNKNOWN_TIER)
        base = m.removesuffix(":fast")
        out.add(m if _pricing.known(base) else base)
    return sorted(out)


def outside_totals(sources, host, checkout, midnight, week_since, now, holder_map, fm_by_state=None, *,
                   extra_lanes=(), lane_missed=(), fm_lost_states=(), main_lost=False,
                   limit_out=None, include_fm_ledgers=False, models_out=None, project_prices=None):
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

    for rows, places in sources:
        for row, (folder, sid) in zip(rows or [], places):
            if _requests.card_of(folder):
                continue
            is_fm, repo = _fm_match(sid, fm_repos)
            if is_fm:
                _add(fm_today, fm_week, by_repo_fm_t, by_repo_fm_w, (row, None), repo)
            else:
                ok, repo = _match_lane(folder, lmap)
                if ok:
                    _add(ln_today, ln_week, by_repo_ln_t, by_repo_ln_w, (row, None), repo)

    for row, direct_cost, folder, sid, repo in extra_lanes:
        if _requests.card_of(folder):
            continue
        _add(ln_today, ln_week, by_repo_ln_t, by_repo_ln_w, (row, direct_cost), repo)

    fm_partial = bool(main_lost) or bool(fm_lost_states)
    ln_partial = bool(main_lost) or bool(lane_missed)
    lane_bad_repos = {r for _, r, *_ in lane_missed if r}
    lane_bad_all = any(not r for _, r, *_ in lane_missed)
    fm_bad_repos = {holders_dict.get(st) for st in fm_lost_states if holders_dict.get(st)}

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
        r_fm_part = bool(main_lost) or repo in fm_bad_repos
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
