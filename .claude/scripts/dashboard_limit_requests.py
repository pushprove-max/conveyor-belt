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
from datetime import datetime, timedelta

import dashboard_limit_pricing as _pricing
import dashboard_limit_probes as _probes
import dashboard_limit_usage as _usage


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
    # Version 9 drops only the unused side map. Version 8 has the same rows and offsets.
    return (isinstance(cache, dict) and cache.get("version") in (8, 9)
            and all(isinstance(cache[k], dict) for k in ("offsets", "requests", "cwd", "session"))
            and all(isinstance(v, list) for v in cache["requests"].values())
            and isinstance(cache.get("unread", []), list))


def _valid_codex_cache(cache):
    return (isinstance(cache, dict) and cache.get("version") == 6
            and all(isinstance(cache[k], dict) for k in ("files", "requests", "cwd", "session"))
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


def requests(projects, cache_path, since, now, roots=None, places=None):
    """Each distinct API request's row from Claude Code's transcripts (subagents included) since `since`.

    A week of transcripts runs to gigabytes, so each file is read once from the
    byte offset the last call stopped at; the cache keeps every request's row,
    and the working folder its session ran in. With `roots`, only the requests
    of sessions run in those folders are returned: one project's own. A list
    given as `places` is filled with each returned row's (working folder,
    session id), in the same order.
    """
    # A call that returns the cache unchanged writes no file: an older one left readable by others is narrowed here.
    _usage.private_mode(cache_path)
    if not os.path.isdir(projects):
        return None
    # Version 5 also keeps requests logged without a requestId, version 6 each request's session,
    # version 7 whether it was a sidechain's, version 8 a line with neither requestId nor message id (counted
    # under its own uuid, which version 7 skipped at an offset it never reads again); an older cache is read again.
    reused, state = _load_state(cache_path, _valid_claude_cache, since, now)
    if reused:
        return picked(*state, since, now, roots, places)
    cache, seen, where, sess, missing = state
    offsets = cache.get("offsets", {})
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
                # Line by line: the Linux service caps the collector at 8 GB.
                with open(path, "rb") as f:
                    f.seek(off)
                    for line in f:
                        if not line.endswith(b"\n"):
                            break  # a half-written last line waits for the next call
                        off += len(line)
                        if b'"usage"' not in line:
                            continue
                        try:
                            r = json.loads(line)
                        except ValueError:
                            continue
                        row = _usage.request_row(r) if isinstance(r, dict) else None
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
    seen = _store_state(cache_path, cache, {"version": 9, "offsets": live}, seen, where, sess, missing, since, now)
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


def _codex_cached_read(cache_dir, codex_home, now, *, binary=_UNSET):
    """Query `codex app-server` at most once per ACCOUNT_TTL per codex_home login under a file lock.

    When `binary` is explicitly None (e.g. a snapshot whose caller PATH lacks codex), skip probing.
    """
    if binary is None:
        return None
    codex_bin = shutil.which("codex") if binary is _UNSET else shutil.which(binary)
    if not codex_bin:
        return None
    key = hashlib.sha256(os.path.realpath(codex_home).encode()).hexdigest()[:8]
    path = os.path.join(cache_dir, f"codex-limit-{key}.json")
    auth_sig = _codex_auth_sig(codex_home)
    check_keyring = _codex_needs_account_check(codex_home, auth_sig)

    def _hit(kept):
        if not _probes.ag_fresh(kept, now):
            return None
        if auth_sig is not None:
            if kept.get("authSig") == auth_sig:
                return {**_probes.live_codex_entry(kept, now), "_sameAuth": True}
            return None
        if not check_keyring or kept.get("error") or not isinstance(kept.get("account"), str):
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
        cached_acct = None
        if check_keyring and _probes.ag_fresh(kept, now) and not kept.get("error") and isinstance(kept.get("account"), str):
            cached_acct = (kept["account"], kept.get("accountId"))
        same_auth = auth_sig is not None and kept.get("authSig") == auth_sig
        started_at = _probes.time.time()
        payload, reason = _probes.codex_app_server(codex_bin, codex_home, CODEX_TIMEOUT, cached_account=cached_acct)
        if payload is not None and payload.get("matched"):
            return {**_probes.live_codex_entry(kept, now), "_sameAuth": True}
        answered_at = int(_probes.time.time())
        if payload is not None:
            try:
                week, five = _probes.parse_codex_rate_limits(payload["result"], answered_at)
            except (ValueError, TypeError) as e:
                payload, reason = None, f"invalid output: {e}"
        if payload is not None:
            entry = {
                "at": started_at, "authSig": auth_sig, "readAt": _usage.iso(answered_at),
                "account": payload["account"], "accountId": payload["accountId"],
                "week": {"usedPct": week[0], "resetsAt": _usage.iso(week[1])} if week else None,
                "fiveHour": {"usedPct": five[0], "end": _usage.iso(five[1])} if five else None,
                "error": None,
            }
            same_auth = True
        else:
            prev = kept if same_auth else {}
            entry = {
                "at": started_at, "authSig": auth_sig,
                "readAt": prev.get("readAt") if isinstance(prev.get("readAt"), str) else None,
                "account": prev.get("account") if isinstance(prev.get("account"), str) else None,
                "accountId": prev.get("accountId") if isinstance(prev.get("accountId"), str) else None,
                "week": prev.get("week") if isinstance(prev.get("week"), dict) else None,
                "fiveHour": prev.get("fiveHour") if isinstance(prev.get("fiveHour"), dict) else None,
                "error": reason,
            }
        tmp = f"{path}.{os.getpid()}"
        with _usage.private_open(tmp) as f:
            json.dump(entry, f)
        os.replace(tmp, path)
    return {**_probes.live_codex_entry(entry, now), "_sameAuth": same_auth}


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
    for folder in codex_sources(sessions_dir, home):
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
        if same_auth and app.get("account") and not row.get("account"):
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
    for folder in codex_sources(sessions_dir):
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


def billing(cache_dir):
    """("subscription" | "api", weekly limit in dollars or None), from billing.json beside the cache folder.

    The file is {"billing": "api", "weeklyLimitUsd": 1000}. Anything else, or no file, is the subscription panel.
    """
    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(cache_dir)), "billing.json")) as f:
            b = json.load(f)
    except (OSError, ValueError):
        return "subscription", None
    if not isinstance(b, dict) or b.get("billing") != "api":
        return "subscription", None
    lim = b.get("weeklyLimitUsd")
    return "api", lim if _usage._num(lim) and lim > 0 else None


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


def codex_requests(sessions_dirs, cache_path, since, now, missed=None, roots=None, places=None):
    """Each Codex response's row, in request_row's shape, from the session files since `since`.

    A `token_usage_record` holds one response's counts. Its input count includes the cached and
    cache-written tokens, so the row's input is what is left. The model is the file's last `turn_context`
    or `thread_settings_applied`; the speed tier is logged only by the latter ("priority" is the vendor's
    fast mode), and a file that never logs one has no tier. Both are kept per file beside the byte offset, so a later call that starts past them still
    knows them, as is the working folder the file's `session_meta` names, which `roots` filters on as in
    requests(). The walk and the cache are requests()'s, with that state added. Every folder in
    `sessions_dirs` is walked: a review session may run with its own CODEX_HOME.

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
    # Version 6 prices an untiered response as unknown; a version-5 cache priced it as
    # standard and would never re-read it, so it is read again.
    reused, state = _load_state(cache_path, _valid_codex_cache, since, now)
    if reused:
        return picked(*state, since, now, roots, places)
    cache, seen, where, sess, missing = state
    files = cache.get("files", {})
    live = {}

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
                    s = p.get("thread_settings") if p.get("type") == "thread_settings_applied" else None
                    if r.get("type") == "session_meta":
                        cwd = p.get("cwd") if isinstance(p.get("cwd"), str) else cwd
                    elif isinstance(s, dict):
                        # A change in the log wins from this line on; a line that names no tier leaves it as it was.
                        model = s.get("model") if isinstance(s.get("model"), str) else model
                        tier = s["service_tier"] if isinstance(s.get("service_tier"), str) else tier
                    elif r.get("type") == "turn_context" and isinstance(p.get("model"), str):
                        model = p["model"]
                    elif r.get("type") == "token_usage_record":
                        row = codex_row(r, model, tier)
                        if row:
                            rid = p["response_id"]
                            seen[rid] = row
                            where[rid], sess[rid] = cwd, name[:-6]
                        else:
                            # Never dropped: a usage line this reader cannot use is spend of unknown size, kept as a
                            # request with no counts so the week reads it as unpriced. Keyed by where it sits in the file.
                            at = _usage.epoch(r.get("timestamp"))
                            bad = f"unreadable:{path}:{off}"
                            seen[bad] = [min(int(st.st_mtime), now) if at is None else at,
                                         "unreadable Codex record", None, None, 0, None, None]
                            where[bad], sess[bad] = cwd, name[:-6]
            missing.discard(path)
            live[path] = [off, model, tier, cwd]
    seen = _store_state(cache_path, cache, {"version": 6, "files": live}, seen, where, sess, missing, since, now)
    return picked(seen, where, sess, since, now, roots, places)


def api_week(limit, rows, now, codex_rows=None, codex_partial=False, since=None):
    """Dollars against the weekly limit for a machine that pays by API.

    The week starts Monday 00:00 host-local. Spend is the PRICES table over this host's Claude and Codex
    requests together; with no Codex session folder (codex_rows None) its share is not measured and the
    total is Claude's alone. With no limit there is no goal or pace. `since` starts the window later than
    Monday: build() passes midnight for the day's spend, so the day and the week are priced by one sum.
    """
    d = datetime.fromtimestamp(now)
    mon = (d - timedelta(days=d.weekday())).replace(hour=0, minute=0, second=0, microsecond=0)
    start, end = mon.timestamp() if since is None else since, (mon + timedelta(days=7)).timestamp()
    out = {"limitUsd": limit, "spentUsd": None, "goalUsd": None, "underUsd": None, "paceSec": None,
           "timeLeftSec": round(end - now), "windowStart": _usage.iso(start), "resetsAt": _usage.iso(end),
           "requests": None, "unpricedRequests": None, "history": None,
           "claudeUsd": None, "codexUsd": None, "estimatedUsd": None, "unpricedModels": None, "complete": False}
    if rows is None and codex_rows is None:
        return out
    week = sorted(((r, cx) for rs, cx in ((rows or [], False), (codex_rows or [], True)) for r in rs if start <= r[0] <= now),
                  key=lambda t: t[0][0])
    costs = [(r, cx, _pricing.price(r)) for r, cx in week]
    priced = [(r[0], c) for r, _, c in costs if c is not None]
    # Complete means the total can be trusted as the whole spend: both providers read, every Codex session
    # opened (codex_partial is codex_requests' missed list, non-empty), and nothing unpriced.
    out.update(requests=len(week), unpricedRequests=len(week) - len(priced),
               complete=rows is not None and codex_rows is not None and not codex_partial and len(week) == len(priced),
               unpricedModels=sorted({x[1] for r, _, c in costs if c is None for x in [r] + r[7:]
                                      if _pricing.canon(x[1]) not in _pricing.PRICES and _pricing.estimate(_pricing.canon(x[1])) is None}))
    if week and not priced:
        return out
    spent, hist = 0.0, []
    for at, c in priced:
        spent += c
        # One point per hour: the running total at that hour's last request.
        if hist and int(hist[-1][0] // 3600) == int(at // 3600):
            hist.pop()
        hist.append((at, spent))

    def share(read, cx):
        # A provider not read, or with requests none of which price, has no dollar figure: $0 would claim one.
        mine = [c for _, x, c in costs if x == cx]
        return None if read is None or (mine and all(c is None for c in mine)) else sum(c for c in mine if c is not None)

    out.update(spentUsd=spent, history=[{"at": _usage.iso(a), "usd": u} for a, u in hist + [(now, spent)]],
               claudeUsd=share(rows, False), codexUsd=share(codex_rows, True),
               estimatedUsd=sum(c for r, _, c in costs if c is not None and _pricing.estimated(r)))
    if limit is not None:
        goal = limit * (now - start) / (end - start)
        out.update(goalUsd=round(goal, 2), underUsd=round(goal - spent, 2), paceSec=round((goal - spent) / limit * (end - start)))
    return out


def model_calls(rows):
    """Each request row and the advisor calls inside it (request_row), as rows of their own."""
    return [x for r in rows for x in [r] + r[7:]]


def ledger_cost(states, path, midnight, now, previous=None):
    tokens, costs, estimate = [], [], False
    if previous:
        tokens.append(previous["tokens"])
        costs.append(previous["usd"])
        estimate = previous["estimate"]
    for state in states:
        file = os.path.join(state, path)
        # The ledger starts with the project's first call.
        with contextlib.suppress(FileNotFoundError), open(file) as stream:
            for line, raw in enumerate(stream, 1):
                entry = json.loads(raw)
                at = _usage.epoch(entry["time"])
                if at is None:
                    raise ValueError(f"{file}:{line}: invalid spend time")
                if not midnight <= at <= now:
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
                    costs.append(_pricing.price(row))
                    estimate |= _pricing.estimated(row)
                else:
                    costs.append(entry["usd"])
    return {"tokens": None if None in tokens else sum(tokens), "usd": None if None in costs else sum(costs),
            "estimate": estimate}


def outside_cost(sources, host, checkout, midnight, now, holders, fm):
    """Today's Conveyor sessions outside cards, across the machine. Keep unrelated CLI use out."""
    foremen = _usage.foreman_sessions(host, checkout, history=True)
    lanes = [os.path.expanduser(lane["worktree"]) for record in host.get("records") or []
             for lane in (record.get("lanes") or {}).values() if isinstance(lane, dict) and lane.get("worktree")]
    groups = {"Foreman": fm or [], "Lanes": []}
    for rows, places in sources:
        for row, (folder, sid) in zip(rows or [], places):
            if card_of(folder):
                continue
            if isinstance(sid, str) and (sid in foremen or (sid.startswith("rollout-") and sid[-36:] in foremen)):
                groups["Foreman"].append(row)
            elif lanes and under(folder, lanes):
                groups["Lanes"].append(row)

    def summary(rows):
        counts = [r[i] for r in model_calls(rows) for i in (2, 3, 4, 6)]
        costs = [_pricing.price(r) for r in rows]
        return {"tokens": None if None in counts else sum(counts), "usd": None if None in costs else sum(costs),
                "estimate": any(_pricing.estimated(r) for r in rows)}

    foreman = summary(groups["Foreman"])
    for cli in ("opencode", "antigravity"):
        foreman = ledger_cost(holders, f"foreman/{cli}-spend.jsonl", midnight, now, foreman)
    # A grouped Foreman shares one state folder, but each project launches its own lanes.
    for state in _usage.project_states(host, checkout, grouped=False):
        for cli in ("opencode", "antigravity"):
            try:
                with open(os.path.join(state, "lanes", "research", cli + "-unmetered"), "rb") as mark:
                    try:
                        fcntl.flock(mark, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        active = True
                    else:
                        active = midnight <= int(os.fstat(mark.fileno()).st_mtime) <= now
            except FileNotFoundError:
                continue
            if active:
                return {"Foreman": foreman, "Lanes": {"tokens": None, "usd": None, "estimate": False, "unmetered": True}}
    return {"Foreman": foreman, "Lanes": summary(groups["Lanes"])}


def cache_day(rows, now):
    """The last 24 h's requests (advisor calls too) whose input, cache write and cache read counts are all known."""
    return [r for r in model_calls(rows) if r[0] >= now - 86400 and None not in (r[2], r[3], r[4], r[5])]


def cache_write_pct(rows, now):
    """Share of the last 24 h's input tokens (new + cache write + cache read) written to cache, in percent.

    A request with any of those four counts unknown is left out of both sides,
    never read as 0; with no fully known request in the day the share is None.
    """
    if rows is None:
        return None
    day = cache_day(rows, now)
    writes = sum(r[3] + r[4] for r in day)
    total = writes + sum(r[2] + r[5] for r in day)
    return writes * 100 / total if total > 0 else None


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


def codex_sources(sessions, home=None):
    """The Codex session folders that build reads.

    Review panes run with CODEX_HOME=~/.codex-review; a test points CONVEYOR_CODEX_REVIEW_HOME at a temp folder so it
    never reads real spend. With no Codex folder at all, Codex spend stays not measured."""
    # A snapshot for another home must not mix in this process's session folders.
    here = os.path.expanduser("~")
    home = home or here
    env = os.environ if home == here else {}
    review = env.get("CONVEYOR_CODEX_REVIEW_HOME") or os.path.join(home, ".codex-review")
    data = env.get("XDG_DATA_HOME") or os.path.join(home, ".local/share")
    return [sessions, os.path.join(review, "sessions"), os.path.join(data, "conveyor", "codex", "sessions")] if sessions else []
