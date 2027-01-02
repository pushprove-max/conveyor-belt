# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: the requests of Claude Code's and Codex's transcripts, Codex's own reading and history,
# the billing, the API week and the cache writes.
import contextlib
import fcntl
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys

import dashboard_limit_pricing as _pricing
import dashboard_limit_probes as _probes
import dashboard_limit_usage as _usage
from dashboard_limit_rollups import (  # noqa: F401
    api_week,
    billing,
    cache_day,
    cache_write_pct,
    model_calls,
)


def under(folder, roots):
    """Whether a session's working folder is one of `roots` or inside one; no roots is every session."""
    return not roots or (isinstance(folder, str) and any(folder == r or folder.startswith(r.rstrip("/") + "/") for r in roots))


def _overlap_start(held, since):
    """Start of the previous window if it reaches this call's window."""
    if isinstance(held, list) and len(held) == 2 and all(isinstance(x, (int, float)) for x in held) and since <= held[1]:
        return held[0]
    return None


def covered(held, since, now):
    """When a request cache's rows start being whole after a call from `since` at `now`.

    A call reads every file written since `since`, so it holds every request from then on. It extends the
    cache's earlier coverage `held` ([from, to], the last call's) only when it starts no later than that call
    ended: one starting later skips, unread, any file last written in between. Rows older than two weeks are
    dropped. stages() trusts a build's cost only from here on.
    """
    start = _overlap_start(held, since)
    return [max(min(start, since) if start is not None else since, now - 2 * _usage.WEEK), now]


def gone(p):
    """True only when `p` is not there; lexists() also says False when a parent cannot be searched, which hid an unread path."""
    try:
        os.lstat(p)
    except FileNotFoundError:
        return True
    except OSError:
        return False
    return False


def reuses(cache, since, now):
    """Whether a request cache written by an earlier call of this same cycle (`now` is the cycle's stamp) already
    holds every request from `since` on: whole, and covering back that far. The limit card and the day's cost call
    with one `now`, so only the first of a cycle reads the files."""
    held = cache.get("covered")
    return cache.get("cycle") == now and cache.get("complete") is True and isinstance(held, list) and len(held) == 2 \
        and isinstance(held[0], (int, float)) and held[0] <= since


_BUILD_CACHES = None  # active per-build request-cache dict while build() runs; None outside build()


@contextlib.contextmanager
def request_cache_scope():
    """Share loaded request-cache dicts across helpers inside one build() call, restoring state on exit."""
    global _BUILD_CACHES
    prev = _BUILD_CACHES
    _BUILD_CACHES = {}
    try:
        yield _BUILD_CACHES
    finally:
        _BUILD_CACHES = prev


def _valid_claude_cache(cache):
    # Version 10 adds per-session start/entrypoint/last/cwd metadata and session file paths for starter matching.
    return (isinstance(cache, dict) and cache.get("version") == 10
            and all(isinstance(cache[k], dict) for k in ("offsets", "requests", "cwd", "session", "sessions", "sessionFiles"))
            and all(isinstance(v, list) for v in cache["requests"].values())
            and isinstance(cache.get("unread", []), list))


def _valid_codex_cache(cache):
    # Version 7 adds per-session start/source/parent/cwd/last/thread metadata and session file paths.
    return (isinstance(cache, dict) and cache.get("version") == 7
            and all(isinstance(cache[k], dict) for k in ("files", "requests", "cwd", "session", "sessions", "sessionFiles"))
            and isinstance(cache.get("unread", []), list))


def _load_cache(cache_path, valid):
    """Return this build's request cache, or an empty dict if missing or invalid."""
    caches = _BUILD_CACHES
    key = os.path.abspath(cache_path) if caches is not None else None
    if key is not None and key in caches:
        return caches[key]
    try:
        with open(cache_path) as f:
            cache = json.load(f)
        if not valid(cache):
            return {}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {}
    if key is not None:
        caches[key] = cache
    return cache


def _save_cache(cache_path, data):
    """Atomically write `data` to `cache_path` (0600)."""
    tmp = f"{cache_path}.{os.getpid()}"
    # The cache names transcripts, working folders and session ids: only its owner reads it.
    with _usage.private_open(tmp) as f:
        # json.dumps, not json.dump: same text through the C encoder. This file reaches 50 MB.
        f.write(json.dumps(data))
    os.replace(tmp, cache_path)


def _load_state(cache_path, valid, since, now):
    cache = _load_cache(cache_path, valid)
    rows = cache.get("requests", {}), cache.get("cwd", {}), cache.get("session", {})
    if reuses(cache, since, now):
        return True, rows
    # Keep the previous maps intact for comparison, including updates to existing request ids.
    seen, where, sess = rows
    return False, (cache, dict(seen), dict(where), dict(sess), set(cache.get("unread", [])))


def _store_state(cache_path, cache, data, seen, where, sess, missing, since, now):
    seen = {k: v for k, v in seen.items() if v[0] >= now - 2 * _usage.WEEK}
    missing = {p for p in missing if not gone(p)}  # gone since: it spent nothing unseen
    data.update(requests=seen, cwd={k: where.get(k) for k in seen}, session={k: sess.get(k) for k in seen},
                unread=sorted(missing), complete=not missing)
    held = cache.get("covered")
    # A later cycle and end stamp alone need only reach the other readers in this build.
    start = _overlap_start(held, since)
    changed = start is None or start > since or any(cache.get(k) != v for k, v in data.items())
    data.update(covered=covered(held, since, now), cycle=now)
    if changed:
        _save_cache(cache_path, data)
    if _BUILD_CACHES is not None:
        _BUILD_CACHES[os.path.abspath(cache_path)] = data
    return seen


def picked(seen, where, sess, since, now, roots, places):
    keys = [k for k, v in seen.items() if since <= v[0] <= now and under(where.get(k), roots)]
    if places is not None:
        places[:] = [(where.get(k), sess.get(k)) for k in keys]
    return [seen[k] for k in keys]


def requests(projects, cache_path, since, now, roots=None, places=None, *, meta_out=None):
    """Each distinct API request's row from Claude Code's transcripts (subagents included) since `since`.

    A week of transcripts runs to gigabytes, so each file is read once from the
    byte offset the last call stopped at; the cache keeps every request's row,
    and the working folder its session ran in. With `roots`, only the requests
    of sessions run in those folders are returned: one project's own. A list
    given as `places` is filled with each returned row's (working folder,
    session id), in the same order. A dict given as `meta_out` receives
    `sessions` ({sid: [start, entrypoint, last, cwd]}) and `files` ({sid: [path, ...]}).
    """
    # A call that returns the cache unchanged writes no file: an older one left readable by others is narrowed here.
    _usage.private_mode(cache_path)
    if not os.path.isdir(projects):
        return None
    reused, state = _load_state(cache_path, _valid_claude_cache, since, now)
    if reused:
        if meta_out is not None:
            cached = _load_cache(cache_path, _valid_claude_cache)
            meta_out["sessions"] = cached.get("sessions", {})
            meta_out["files"] = cached.get("sessionFiles", {})
        return picked(*state, since, now, roots, places)
    cache, seen, where, sess, missing = state
    offsets = cache.get("offsets", {})
    sessions_meta = {k: list(v) for k, v in (cache.get("sessions") or {}).items() if isinstance(v, list) and len(v) == 4}
    session_files = {}
    for k, paths in (cache.get("sessionFiles") or {}).items():
        if isinstance(paths, list):
            kept = [p for p in paths if isinstance(p, str)]
            if kept:
                session_files[k] = kept

    def _note_claude_meta(r):
        sid = r.get("sessionId")
        if not isinstance(sid, str) or not sid:
            return
        at = _usage.epoch(r.get("timestamp"))
        ep = r.get("entrypoint") if isinstance(r.get("entrypoint"), str) else None
        cwd = r.get("cwd") if isinstance(r.get("cwd"), str) else None
        cur = sessions_meta.get(sid)
        if cur is None:
            sessions_meta[sid] = [at, ep, at, cwd]
        else:
            if at is not None and (cur[0] is None or at < cur[0]):
                cur[0] = at
            if ep is not None and cur[1] is None:
                cur[1] = ep
            if at is not None and (cur[2] is None or at > cur[2]):
                cur[2] = at
            if cwd is not None and cur[3] is None:
                cur[3] = cwd

    def _add_session_file(sid, path):
        if isinstance(sid, str) and sid:
            lst = session_files.setdefault(sid, [])
            if path not in lst:
                lst.append(path)

    # A file or folder deleted since it was listed is gone, and its cached rows stay. One that is there
    # and cannot be read leaves the totals unknown: a smaller number would read as measured.
    # `missing` carries such paths across calls until one reads them: a later call from a later `since`
    # skips an older file unread, and must not call the cache complete while its rows are still lost.
    live, unread = {}, []

    def lost(e):
        if not isinstance(e, FileNotFoundError):
            unread.append(e)
            missing.add(e.filename)
    recovered = set()  # folders unread before and listed now: their files older than `since` are still unread
    for root, _, files in os.walk(projects, onerror=lost):
        if root in missing or os.path.dirname(root) in recovered:
            recovered.add(root)
        missing.discard(root)
        for name in files:
            if not name.endswith(".jsonl"):
                continue
            path = os.path.join(root, name)
            off = offsets.get(path, 0)
            try:
                st = os.stat(path)
                if st.st_mtime < since:
                    if root in recovered:
                        missing.add(path)
                    if path in offsets:
                        live[path] = off  # skipped, not forgotten: a later call from an earlier `since` must not read it from zero
                    continue
                if st.st_size < off:
                    off = 0  # rewritten in place: request ids are keys, so a re-read never double counts
                need_first_ts = off == 0
                # Line by line: the Linux service caps the collector at 8 GB.
                with open(path, "rb") as f:
                    f.seek(off)
                    for line in f:
                        if not line.endswith(b"\n"):
                            break  # a half-written last line waits for the next call
                        off += len(line)
                        has_usage = b'"usage"' in line
                        has_ep = b'"entrypoint"' in line
                        if not (has_usage or has_ep or need_first_ts):
                            continue
                        try:
                            r = json.loads(line)
                        except ValueError:
                            continue
                        if not isinstance(r, dict):
                            continue
                        if need_first_ts and r.get("timestamp") and isinstance(r.get("sessionId"), str):
                            need_first_ts = False
                        _note_claude_meta(r)
                        if r.get("sessionId"):
                            _add_session_file(r.get("sessionId"), path)
                        row = _usage.request_row(r) if has_usage else None
                        if row:
                            seen[_usage.request_key(r)] = row  # a streamed request's last line carries its final usage
                            where[_usage.request_key(r)], sess[_usage.request_key(r)] = r.get("cwd"), r.get("sessionId")
                missing.discard(path)
            except FileNotFoundError:
                missing.discard(path)
                continue
            except OSError as e:
                lost(e)
            live[path] = off
    cutoff = now - 2 * _usage.WEEK
    kept_sids = set(sess.values())
    sessions_meta = {
        sid: v for sid, v in sessions_meta.items()
        if sid in kept_sids or (v[2] is not None and v[2] >= cutoff) or (v[0] is not None and v[0] >= cutoff)
    }
    session_files = {
        sid: [p for p in paths if not gone(p)]
        for sid, paths in session_files.items()
        if sid in sessions_meta
    }
    session_files = {sid: paths for sid, paths in session_files.items() if paths}
    seen = _store_state(
        cache_path, cache,
        {"version": 10, "offsets": live, "sessions": sessions_meta, "sessionFiles": session_files},
        seen, where, sess, missing, since, now,
    )
    if meta_out is not None:
        meta_out["sessions"] = sessions_meta
        meta_out["files"] = session_files
    if unread:
        print(f"dashboard_limit: {len(unread)} transcript path(s) could not be read, so requests and cost are unknown: {unread[0]}", file=sys.stderr)
        return None
    return picked(seen, where, sess, since, now, roots, places)


CODEX_TAIL = 262144  # a session file is read 256 KB at a time from its end: token_count events are frequent
CODEX_TIMEOUT = _probes.CODEX_TIMEOUT
ANTIGRAVITY_TIMEOUT = _probes.ANTIGRAVITY_TIMEOUT
parse_codex_rate_limits = _probes.parse_codex_rate_limits
parse_antigravity_usage = _probes.parse_antigravity_usage
_ag_fresh = _probes.ag_fresh
_live_ag_groups = _usage.live_ag_groups
_ag_response = _probes.ag_response


def _codex_last(f, now):
    """The last 7-day reading in f not past its reset, or None. Read backward CODEX_TAIL bytes at a time."""
    for line in _usage.tail_lines(f, CODEX_TAIL):
        if b'"rate_limits"' not in line:
            continue
        try:
            r = json.loads(line)
        except ValueError:
            continue
        p = r.get("payload") if isinstance(r, dict) else None
        limits = p.get("rate_limits") if isinstance(p, dict) else None
        if not isinstance(limits, dict):
            continue
        week, five = _probes.pick_codex_windows(limits.get("primary"), limits.get("secondary"),
                                                "window_minutes", "used_percent", "resets_at", now)
        if week is not None:
            return (week[0], week[1], _usage.epoch(r.get("timestamp")), five)
    return None


_UNSET = object()


def _codex_cred_store(codex_home):
    """Return cli_auth_credentials_store from config.toml, 'absent' if missing, or None when unreadable."""
    try:
        import tomllib  # 3.11+; on the Mac's system python3 (3.9) the login store stays unknown
        with open(os.path.join(codex_home, "config.toml"), "rb") as f:
            cfg = tomllib.load(f)
    except FileNotFoundError:
        return "absent"
    except (ImportError, OSError, ValueError):
        return None
    if "cli_auth_credentials_store" not in cfg:
        return "absent"
    store = cfg["cli_auth_credentials_store"]
    return store if isinstance(store, str) else None


def _codex_auth_sig(codex_home):
    """Hash of non-secret Codex login identity fields in auth.json, or None when absent or non-identifying."""
    try:
        with open(os.path.join(codex_home, "auth.json")) as f:
            a = json.load(f)
    except (OSError, ValueError):
        return None
    if not isinstance(a, dict):
        return None
    mode = a.get("auth_mode") if isinstance(a.get("auth_mode"), str) else ""
    tok = a.get("tokens") if isinstance(a.get("tokens"), dict) else {}
    aid = tok.get("account_id") if isinstance(tok.get("account_id"), str) else ""
    has_key = bool(a.get("OPENAI_API_KEY"))
    if not aid and mode != "apikey" and not (has_key and not tok):
        return None
    return hashlib.sha256(f"{mode}\0{aid}\0{int(has_key)}".encode()).hexdigest()[:16]


def _codex_needs_account_check(codex_home, auth_sig):
    if auth_sig is not None:
        return False
    store = _codex_cred_store(codex_home)
    return store in ("keyring", "auto", None) or os.path.exists(os.path.join(codex_home, "auth.json"))


def _codex_cached_read(cache_dir, codex_home, now, *, binary=_UNSET, file_store=False):
    """Query `codex app-server` at most once per ACCOUNT_TTL per codex_home login under a file lock.

    When `binary` is explicitly None (e.g. a snapshot whose caller PATH lacks codex), skip probing.
    When `file_store=True` (managed homes), pass `-c cli_auth_credentials_store=file` and skip keyring checks.
    Persists only opaque `sig` (16-hex SHA-256) and structured error codes — never emails or raw provider errors.
    """
    if binary is None:
        return None
    codex_bin = shutil.which("codex") if binary is _UNSET else shutil.which(binary)
    if not codex_bin:
        return None
    key = hashlib.sha256(os.path.realpath(codex_home).encode()).hexdigest()[:8]
    path = os.path.join(cache_dir, f"codex-limit-{key}.json")
    auth_sig = _codex_auth_sig(codex_home)
    check_keyring = False if file_store else _codex_needs_account_check(codex_home, auth_sig)

    def _hit(kept):
        if not _probes.ag_fresh(kept, now):
            return None
        if auth_sig is not None:
            if kept.get("authSig") == auth_sig:
                return {**_probes.live_codex_entry(kept, now), "_sameAuth": True}
            return None
        if not check_keyring or kept.get("error") or not isinstance(kept.get("sig"), str):
            return {**_probes.live_codex_entry(kept, now), "_sameAuth": False}
        return None

    kept = _read_ag_cache(path)
    hit = _hit(kept)
    if hit is not None:
        return hit
    os.makedirs(cache_dir, exist_ok=True)
    with open(path + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = _read_ag_cache(path)
        hit = _hit(kept)
        if hit is not None:
            return hit
        cached_sig = None
        if check_keyring and _probes.ag_fresh(kept, now) and not kept.get("error") and isinstance(kept.get("sig"), str):
            cached_sig = kept["sig"]
        same_auth = auth_sig is not None and kept.get("authSig") == auth_sig
        started_at = _probes.time.time()
        payload, reason = _probes.codex_app_server(codex_bin, codex_home, CODEX_TIMEOUT,
                                                   cached_account=cached_sig, file_store=file_store)
        if payload is not None and payload.get("matched"):
            live = {**_probes.live_codex_entry(kept, now), "_sameAuth": True}
            if payload.get("account"):
                live["account"] = payload["account"]
            if payload.get("accountId"):
                live["accountId"] = payload["accountId"]
            return live
        answered_at = int(_probes.time.time())
        if payload is not None:
            try:
                week, five = _probes.parse_codex_rate_limits(payload["result"], answered_at)
            except (ValueError, TypeError):
                payload, reason = None, "invalid_output"
        live_identity = {}
        if payload is not None:
            sig = payload.get("sig") if isinstance(payload.get("sig"), str) else None
            if payload.get("account"):
                live_identity["account"] = payload["account"]
            if payload.get("accountId"):
                live_identity["accountId"] = payload["accountId"]
            entry = {
                "at": started_at, "authSig": auth_sig, "sig": sig, "readAt": _usage.iso(answered_at),
                "week": {"usedPct": week[0], "resetsAt": _usage.iso(week[1])} if week else None,
                "fiveHour": {"usedPct": five[0], "end": _usage.iso(five[1])} if five else None,
                "error": None,
            }
            same_auth = True
        else:
            prev = kept if same_auth else {}
            entry = {
                "at": started_at, "authSig": auth_sig,
                "sig": prev.get("sig") if isinstance(prev.get("sig"), str) else None,
                "readAt": prev.get("readAt") if isinstance(prev.get("readAt"), str) else None,
                "week": prev.get("week") if isinstance(prev.get("week"), dict) else None,
                "fiveHour": prev.get("fiveHour") if isinstance(prev.get("fiveHour"), dict) else None,
                "error": reason,
            }
        tmp = f"{path}.{os.getpid()}"
        with _usage.private_open(tmp) as f:
            json.dump(entry, f)
        os.replace(tmp, path)
    return {**_probes.live_codex_entry(entry, now), **live_identity, "_sameAuth": same_auth}


def codex(sessions_dir, now, *, home=None, cache_dir=None, binary=_UNSET):
    """Codex's 7-day reading (and optional 5-hour window) from `codex app-server` or session files.

    The newest live reading by source time wins. When the app server fails, the session reading is kept with
    its own time beside `error`. When login identity is verified unchanged, a known account stays attached so
    a newer session reading or failed refresh never hides that account.
    """
    out = dict(_usage.pace(None, None, now), windowStart=None, resetsAt=None, readAt=None)
    if not sessions_dir:
        return out
    files, unread = [], []
    for folder in codex_sources(sessions_dir, home, include_named=False):
        for root, _, names in os.walk(folder, onerror=lambda e: isinstance(e, FileNotFoundError) or unread.append(e)):
            for n in names:
                if n.endswith(".jsonl"):
                    p = os.path.join(root, n)
                    try:
                        files.append((os.stat(p).st_mtime, p))
                    except FileNotFoundError:
                        pass
                    except OSError as e:
                        unread.append(e)
    best = None
    for i, (mtime, path) in enumerate(sorted(files, reverse=True)):
        if i >= 10 and mtime < now - _usage.WEEK:
            break
        if best and (best[2] is None or mtime < best[2]):
            break
        try:
            with open(path, "rb") as f:
                got = _codex_last(f, now)
        except FileNotFoundError:
            continue
        except OSError as e:
            unread.append(e)
            continue
        if got and (best is None or (got[2] is not None and got[2] > best[2])):
            best = got
    if unread:
        print(f"dashboard_limit: {len(unread)} Codex session path(s) could not be read, so the Codex reading is unknown: {unread[0]}", file=sys.stderr)
    elif best:
        used, reset, at, five = best
        out = _usage.pace(used, reset, now)
        live = out["usedPct"] is not None
        out.update(windowStart=_usage.iso(reset - _usage.WEEK) if live else None, resetsAt=_usage.iso(reset) if live else None,
                   readAt=_usage.iso(at) if live and at is not None else None)
        if five is not None:
            out["fiveHour"] = {"usedPct": five[0], "end": _usage.iso(five[1])}
    cdir = cache_dir if cache_dir is not None else _usage.accounts_cache(home)
    codex_home = os.path.dirname(os.path.abspath(sessions_dir))
    app = _codex_cached_read(cdir, codex_home, now, binary=binary)
    if app is None:
        return out
    same_auth = bool(app.pop("_sameAuth", False))
    app_live = bool(app.get("readAt") and (app.get("usedPct") is not None or "fiveHour" in app))
    sess_live = bool(out.get("readAt") and (out.get("usedPct") is not None or "fiveHour" in out))

    def _keep_account(row):
        if same_auth:
            if app.get("sig") and not row.get("sig"):
                row["sig"] = app["sig"]
            if app.get("account") and not row.get("account"):
                row["account"] = app["account"]
            if app.get("accountId") and not row.get("accountId"):
                row["accountId"] = app["accountId"]
        return row

    if app.get("error"):
        if sess_live:
            out["error"] = app["error"]
            return _keep_account(out)
        if app_live:
            return app
        out["error"] = app["error"]
        return _keep_account(out)
    if app_live and sess_live:
        if (_usage.epoch(out["readAt"]) or 0) > (_usage.epoch(app["readAt"]) or 0):
            return _keep_account(out)
        return app
    if app_live:
        return app
    return _keep_account(out)


def codex_subscription(sessions_dir):
    """False only on positive proof of no subscription window here: no sessions, no login file, or an API-key login. True for any other readable login, None when unreadable.

    Only False hides the 7-day tiles: a login that cannot be classified still shows "not measured".
    A keyring login leaves no auth.json, so config.toml naming keyring or auto storage makes it unknown, not absent.
    """
    if not sessions_dir:
        return False
    for folder in codex_sources(sessions_dir, include_named=False):
        try:
            if stat.S_ISDIR(os.stat(folder).st_mode):
                break
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError:
            return None
    else:
        return False
    home = os.path.dirname(os.path.abspath(sessions_dir))
    try:
        with open(os.path.join(home, "auth.json")) as f:
            a = json.load(f)
    except FileNotFoundError:
        store = _codex_cred_store(home)
        if store == "absent":
            return False
        return None if store in ("keyring", "auto", None) else False
    except (OSError, ValueError):
        return None
    if not isinstance(a, dict):
        return None
    # Only a file that positively says API key hides the tiles; an omitted or unknown auth_mode is a subscription.
    return not (a.get("auth_mode") == "apikey" or (a.get("OPENAI_API_KEY") and not a.get("tokens")))


def codex_history(cache_dir, cx, now):
    """Codex's readings over the week, stored like Claude's (one row per reading, by the reading's own time).

    None with no live reading: a past week's samples are not this week's line.
    """
    path = os.path.join(cache_dir, "codex-limit-history.jsonl")
    start, at = _usage.epoch(cx.get("windowStart")), _usage.epoch(cx.get("readAt"))
    if cx.get("usedPct") is None or start is None:
        return None
    rows = _usage.record(path, int(at), cx["usedPct"], now) if at is not None else _usage.read_history(path)
    return [{"at": _usage.iso(a), "pct": p} for a, p in rows if start <= a <= now]


def _read_ag_cache(path):
    try:
        with open(path) as f:
            kept = json.load(f)
        return kept if isinstance(kept, dict) else {}
    except (OSError, ValueError):
        return {}


def antigravity(cache_dir, now, *, binary=None):
    """Read Antigravity quota via version-gated `agy`, cached for ACCOUNT_TTL (5 min).

    Uses `agy usage --output-format json` from 1.5.22, `agy -p /usage --output-format json` from 1.1.11 to 1.5.21,
    and refuses older versions. Never passes `--disable-slash-commands`. Always sets AGY_CLI_DISABLE_AUTO_UPDATE=true.
    """
    agy_bin = shutil.which(binary) if binary else shutil.which("agy")
    if not agy_bin:
        return None
    path = os.path.join(cache_dir, "antigravity-limit.json")
    kept = _read_ag_cache(path)
    if _probes.ag_fresh(kept, now):
        return _probes.ag_response(kept, now)
    os.makedirs(cache_dir, exist_ok=True)
    with open(path + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kept = _read_ag_cache(path)
        if _probes.ag_fresh(kept, now):
            return _probes.ag_response(kept, now)
        groups = reason = None
        env = {**os.environ, "AGY_CLI_DISABLE_AUTO_UPDATE": "true"}
        try:
            cmd, reason = _probes.agy_command(agy_bin, env, ANTIGRAVITY_TIMEOUT)
            if cmd is not None:
                r = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                   timeout=ANTIGRAVITY_TIMEOUT, check=False, env=env)
                if r.returncode != 0:
                    reason = f"exit {r.returncode}"
                else:
                    groups = _probes.parse_antigravity_usage(r.stdout, now)
        except subprocess.TimeoutExpired:
            reason = "timeout"
        except OSError as e:
            reason = f"exec failed: {e}"
        except (ValueError, TypeError) as e:
            reason = f"invalid output: {e}"
        if groups is not None:
            entry = {"at": now, "readAt": _usage.iso(now), "groups": groups, "error": None}
        else:
            prev_groups = kept.get("groups") if isinstance(kept.get("groups"), list) else None
            prev_at = kept.get("readAt") if isinstance(kept.get("readAt"), str) else None
            entry = {"at": now, "readAt": prev_at, "groups": prev_groups, "error": reason}
        tmp = f"{path}.{os.getpid()}"
        with _usage.private_open(tmp) as f:
            json.dump(entry, f)
        os.replace(tmp, path)
    return _probes.ag_response(entry, now)


def codex_row(r, model, tier):
    """One Codex `token_usage_record` as a request_row-shaped row, or None when it cannot be used.

    The one reading of a Codex response for a price: codex_requests() below and the build review
    (collect.py) both use it, so the two cannot price the same response differently.
    """
    p = r.get("payload") if isinstance(r.get("payload"), dict) else {}
    at = _usage.epoch(r.get("timestamp"))
    if not isinstance(p.get("usage"), dict) or not isinstance(p.get("response_id"), str) or at is None:
        return None
    n = lambda d, k: d.get(k) if isinstance(d.get(k), int) else None
    u = p["usage"]
    inp, read, write = n(u, "input_tokens"), n(u, "cached_input_tokens"), n(u, "cache_write_input_tokens")
    # The one tier mapping: nothing recorded is unknown (priced at standard, and estimated); the Codex log says
    # "default" and "priority", and "standard" and "fast" mean the same two; any other name stays in the model name, priced
    # only if listed.
    mode = _pricing.UNKNOWN_TIER if tier is None else "" if tier in ("default", "standard") else ":fast" if tier in ("priority", "fast") else f":{tier}"
    return [at, f"{model or 'unknown Codex model'}{mode}",
            None if inp is None else max(0, inp - (read or 0) - (write or 0)), write, 0, read, n(u, "output_tokens")]


def codex_requests(sessions_dirs, cache_path, since, now, missed=None, roots=None, places=None, *, meta_out=None):
    """Each Codex response's row, in request_row's shape, from the session files since `since`.

    A `token_usage_record` holds one response's counts. Its input count includes the cached and
    cache-written tokens, so the row's input is what is left. The model is the file's last `turn_context`
    or `thread_settings_applied`; the speed tier is logged only by the latter ("priority" is the vendor's
    fast mode), and a file that never logs one has no tier. Both are kept per file beside the byte offset, so a later call that starts past them still
    knows them, as is the working folder the file's `session_meta` names, which `roots` filters on as in
    requests(). The walk and the cache are requests()'s, with that state added. Every folder in
    `sessions_dirs` is walked: a review session may run with its own CODEX_HOME. A dict given as `meta_out`
    receives `sessions` ({sid: [start, source, parent_id, cwd, last, thread_id]}) and `files` ({sid: path}).

    A file or folder that cannot be opened is appended to `missed`: what it spent is unknown, so the caller
    must not call the week complete. One that has gone since it was listed spent nothing unseen.
    """
    missed = [] if missed is None else missed
    _usage.private_mode(cache_path)  # as requests(): an early return writes no file
    def absent(d):  # only a folder that is not there is skipped: one that cannot be searched is walked, so onerror reports it
        try:
            os.stat(d)
        except FileNotFoundError:
            return True
        except OSError:
            return False
        return False
    sessions_dirs = [d for d in sessions_dirs if d and not absent(d)]
    if not sessions_dirs:
        return None
    # Version 7 stores per-session metadata (start, source, parent_id, cwd, last, thread_id) and sessionFiles.
    reused, state = _load_state(cache_path, _valid_codex_cache, since, now)
    if reused:
        if meta_out is not None:
            cached = _load_cache(cache_path, _valid_codex_cache)
            meta_out["sessions"] = cached.get("sessions", {})
            meta_out["files"] = cached.get("sessionFiles", {})
        return picked(*state, since, now, roots, places)
    cache, seen, where, sess, missing = state
    files = cache.get("files", {})
    sessions_meta = {k: list(v) for k, v in (cache.get("sessions") or {}).items() if isinstance(v, list) and len(v) == 6}
    session_files = {k: v for k, v in (cache.get("sessionFiles") or {}).items() if isinstance(v, str)}
    live = {}

    def _note_cx_meta(sid, path, start=None, source=None, parent_id=None, cwd=None, last=None, tid=None):
        session_files[sid] = path
        cur = sessions_meta.get(sid)
        if cur is None:
            sessions_meta[sid] = [start if start is not None else last, source, parent_id, cwd, last, tid]
        else:
            if start is not None and (cur[0] is None or start < cur[0]):
                cur[0] = start
            if source is not None and cur[1] is None:
                cur[1] = source
            if parent_id is not None and cur[2] is None:
                cur[2] = parent_id
            if cwd is not None and cur[3] is None:
                cur[3] = cwd
            if last is not None and (cur[4] is None or last > cur[4]):
                cur[4] = last
            if tid is not None and cur[5] is None:
                cur[5] = tid

    def lost(e):  # requests()'s `missing`: kept across calls until a read clears it
        if not isinstance(e, FileNotFoundError):
            missed.append(e.filename)
            missing.add(e.filename)
    recovered = set()  # as in requests()
    for root, _, names in (w for d in sessions_dirs for w in os.walk(d, onerror=lost)):
        if root in missing or os.path.dirname(root) in recovered:
            recovered.add(root)
        missing.discard(root)
        for name in names:
            if not name.endswith(".jsonl"):
                continue
            path = os.path.join(root, name)
            sid = name[:-6]
            try:
                st = os.stat(path)
                if st.st_mtime < since:
                    if root in recovered:
                        missing.add(path)
                    if path in files:
                        live[path] = files[path]  # as in requests(): skipped, not forgotten
                    continue
                f = open(path, "rb")
            except OSError as e:
                lost(e)
                if isinstance(e, FileNotFoundError):
                    missing.discard(path)
                continue
            off, model, tier, cwd = files.get(path) or (0, None, None, None)
            if st.st_size < off:
                off, model, tier, cwd = 0, None, None, None  # rewritten in place: response ids are keys, so a re-read never double counts
            session_files[sid] = path
            with f:
                f.seek(off)
                for line in f:
                    if not line.endswith(b"\n"):
                        break  # a half-written last line waits for the next call
                    off += len(line)
                    if not any(t in line for t in (b'"token_usage_record"', b'"turn_context"', b'"thread_settings_applied"', b'"session_meta"')):
                        continue
                    try:
                        r = json.loads(line)
                    except ValueError:
                        r = None
                    if not isinstance(r, dict):
                        r = {"type": "token_usage_record"} if b'"token_usage_record"' in line else {}
                    p = r.get("payload") if isinstance(r.get("payload"), dict) else {}
                    line_at = _usage.epoch(r.get("timestamp"))
                    s = p.get("thread_settings") if p.get("type") == "thread_settings_applied" else None
                    if r.get("type") == "session_meta":
                        cwd = p.get("cwd") if isinstance(p.get("cwd"), str) else cwd
                        raw_src = p.get("source")
                        parent_id = p.get("parent_thread_id") if isinstance(p.get("parent_thread_id"), str) and p.get("parent_thread_id") else None
                        if isinstance(raw_src, str):
                            src = raw_src
                        elif isinstance(raw_src, dict) and "subagent" in raw_src:
                            src = "subagent"
                            sub = raw_src.get("subagent")
                            ts_obj = sub.get("thread_spawn") if isinstance(sub, dict) else None
                            if not parent_id and isinstance(ts_obj, dict) and isinstance(ts_obj.get("parent_thread_id"), str) and ts_obj["parent_thread_id"]:
                                parent_id = ts_obj["parent_thread_id"]
                        else:
                            src = None
                        meta_at = _usage.epoch(p.get("timestamp"))
                        start_at = meta_at if meta_at is not None else line_at
                        tid = p.get("id") if isinstance(p.get("id"), str) and p.get("id") else None
                        _note_cx_meta(sid, path, start=start_at, source=src, parent_id=parent_id, cwd=cwd, last=line_at or start_at, tid=tid)
                    elif isinstance(s, dict):
                        # A change in the log wins from this line on; a line that names no tier leaves it as it was.
                        model = s.get("model") if isinstance(s.get("model"), str) else model
                        tier = s["service_tier"] if isinstance(s.get("service_tier"), str) else tier
                        _note_cx_meta(sid, path, cwd=cwd, last=line_at)
                    elif r.get("type") == "turn_context" and isinstance(p.get("model"), str):
                        model = p["model"]
                        _note_cx_meta(sid, path, cwd=cwd, last=line_at)
                    elif r.get("type") == "token_usage_record":
                        _note_cx_meta(sid, path, cwd=cwd, last=line_at)
                        row = codex_row(r, model, tier)
                        if row:
                            rid = p["response_id"]
                            seen[rid] = row
                            where[rid], sess[rid] = cwd, sid
                        else:
                            # Never dropped: a usage line this reader cannot use is spend of unknown size, kept as a
                            # request with no counts so the week reads it as unpriced. Keyed by where it sits in the file.
                            bad = f"unreadable:{path}:{off}"
                            seen[bad] = [min(int(st.st_mtime), now) if line_at is None else line_at,
                                         "unreadable Codex record", None, None, 0, None, None]
                            where[bad], sess[bad] = cwd, sid
            missing.discard(path)
            live[path] = [off, model, tier, cwd]
    cutoff = now - 2 * _usage.WEEK
    kept_sids = set(sess.values())
    sessions_meta = {
        sid: v for sid, v in sessions_meta.items()
        if sid in kept_sids or (v[4] is not None and v[4] >= cutoff) or (v[0] is not None and v[0] >= cutoff)
    }
    session_files = {sid: p for sid, p in session_files.items() if sid in sessions_meta and not gone(p)}
    seen = _store_state(
        cache_path, cache,
        {"version": 7, "files": live, "sessions": sessions_meta, "sessionFiles": session_files},
        seen, where, sess, missing, since, now,
    )
    if meta_out is not None:
        meta_out["sessions"] = sessions_meta
        meta_out["files"] = session_files
    return picked(seen, where, sess, since, now, roots, places)


# An issue's card ends in its issue number, a main-red fix card (which has no issue) in -0.
CARD_DIR = re.compile(r"c[0-9]{8}T[0-9]{6}-.+-(0|[1-9][0-9]{0,8})")


def card_of(folder):
    """The card id of a session's working folder: its last part named as a card's worktree is (<cards>/<card id>)."""
    return next((p for p in reversed(folder.split("/")) if CARD_DIR.fullmatch(p)), None) if isinstance(folder, str) else None


def cache_writes(rows, now, places=None):
    """The cache write tokens of the requests cache_write_pct counts, {write: 5-minute, write1h: 1-hour, cards}; None
    with no rows. cards: those of them made in a card's worktree (places, requests()'s, gives each row's folder and
    session), a row each card, session and model that wrote cache: {card, model, first, last (its requests' times),
    write, write1h}, the most written first. Each is counted by when its request was made, as the share is, so the
    cache-write alert names a card step by what it wrote in the 24 h, and shows the rest as written by no card step."""
    if rows is None:
        return None
    day, cards = [], {}
    for i, r in enumerate(rows):
        in_day = cache_day([r], now)
        if not in_day:
            continue
        day.extend(in_day)
        writers = [x for x in in_day if x[3] + x[4] > 0]
        if not writers or not places:
            continue
        folder, session = places[i]
        card = card_of(folder)
        if not card:
            continue
        for x in writers:
            c = cards.setdefault((card, session, x[1]), {"card": card, "model": x[1], "first": x[0], "last": x[0], "write": 0, "write1h": 0})
            c.update(first=min(c["first"], x[0]), last=max(c["last"], x[0]), write=c["write"] + x[3], write1h=c["write1h"] + x[4])
    return {"write": sum(r[3] for r in day), "write1h": sum(r[4] for r in day),
            "cards": sorted(cards.values(), key=lambda c: (-(c["write"] + c["write1h"]), c["card"], c["first"]))}


def codex_sources(sessions, home=None, *, include_named=True):
    """The Codex session folders that build reads.

    Review panes run with CODEX_HOME=~/.codex-review; a test points CONVEYOR_CODEX_REVIEW_HOME at a temp folder so it
    never reads real spend. With no Codex folder at all, Codex spend stays not measured.
    When `include_named=True` (token-spend accounting), also includes `$XDG_DATA_HOME/conveyor/codex-accounts/*/sessions`.
    """
    # A snapshot for another home must not mix in this process's session folders.
    here = os.path.expanduser("~")
    home = home or here
    env = os.environ if home == here else {}
    review = env.get("CONVEYOR_CODEX_REVIEW_HOME") or os.path.join(home, ".codex-review")
    data = env.get("XDG_DATA_HOME") or os.path.join(home, ".local/share")
    if not sessions:
        return []
    out = [sessions, os.path.join(review, "sessions"), os.path.join(data, "conveyor", "codex", "sessions")]
    if include_named:
        accts_dir = os.path.join(data, "conveyor", "codex-accounts")
        try:
            for name in sorted(os.listdir(accts_dir)):
                cand = os.path.join(accts_dir, name, "sessions")
                try:
                    if stat.S_ISDIR(os.stat(cand).st_mode):
                        out.append(cand)
                except FileNotFoundError:
                    continue
                except OSError:
                    out.append(cand)
        except (FileNotFoundError, NotADirectoryError):
            pass
        except OSError as e:
            print(f"dashboard_limit: could not list {accts_dir}: {e}", file=sys.stderr)
    return out
