# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: direct CLI probes for Codex (`codex app-server`), Antigravity (`agy`),
# and Claude card `rate_limit_event` lines.
import contextlib
import hashlib
import json
import os
import re
import select
import subprocess
import tempfile
import time

import dashboard_limit_usage as _usage

CODEX_TIMEOUT = 20
ANTIGRAVITY_TIMEOUT = 20
_CARD_ID_RE = re.compile(r"c[0-9]{8}T[0-9]{6}-.+-(0|[1-9][0-9]{0,8})")


def pick_codex_windows(primary, secondary, min_key, used_key, reset_key, now):
    """Identify live 7-day (10080 min) and 5-hour (300 min) Codex windows by duration, never slot name."""
    week = five = None
    for w in (primary, secondary):
        if not isinstance(w, dict):
            continue
        mins, used, reset = w.get(min_key), w.get(used_key), w.get(reset_key)
        if not (_usage._num(used) and _usage._num(reset) and reset > now):
            continue
        if mins == _usage.WEEK // 60:
            week = (used, reset)
        elif mins == _usage.FIVE_HOURS // 60:
            five = (used, reset)
    return week, five


def parse_codex_rate_limits(result, now):
    """Parse `account/rateLimits/read` result into (week, five), identifying windows by windowDurationMins."""
    rl = result.get("rateLimits") if isinstance(result, dict) else None
    if not isinstance(rl, dict):
        raise TypeError("missing rateLimits")
    return pick_codex_windows(rl.get("primary"), rl.get("secondary"),
                              "windowDurationMins", "usedPercent", "resetsAt", now)


def _rpc_wait(fd, buf, want, deadline):
    """Read JSON-RPC messages from raw `fd` until every id in `want` arrives or `deadline` passes."""
    got = {}
    while len(got) < len(want):
        left = deadline - time.monotonic()
        if left <= 0:
            raise subprocess.TimeoutExpired("codex app-server", CODEX_TIMEOUT)
        ready, _, _ = select.select([fd], [], [], left)
        if not ready:
            raise subprocess.TimeoutExpired("codex app-server", CODEX_TIMEOUT)
        chunk = os.read(fd, 65536)
        if not chunk:
            raise EOFError("app-server closed stdout")
        buf.extend(chunk)
        while b"\n" in buf:
            raw, _, rest = buf.partition(b"\n")
            buf[:] = rest
            if not raw.strip():
                continue
            try:
                msg = json.loads(raw)
            except ValueError:
                continue
            mid = msg.get("id") if isinstance(msg, dict) else None
            if mid in want:
                got[mid] = msg
    return got


def identity_sig(email, aid):
    """16-hex sha256 digest of normalized Codex login identity (account_id preferred, else lowercased email)."""
    norm = (aid.strip().lower() if isinstance(aid, str) and aid.strip() else "") or (
        email.strip().lower() if isinstance(email, str) and email.strip() else ""
    )
    return hashlib.sha256(norm.encode()).hexdigest()[:16] if norm else None


def _account_matches(cached, email, aid):
    if isinstance(cached, str):
        cur = identity_sig(email, aid)
        return bool(cur and cur == cached)
    c_acct, c_aid = cached
    if c_aid and aid:
        return c_aid == aid
    return bool(c_acct and email and c_acct.lower() == email.lower())


def codex_app_server(codex_bin, codex_home, timeout=CODEX_TIMEOUT, cached_account=None, *, file_store=False):
    """Ask `codex app-server` for account/read and account/rateLimits/read; return (payload, error_code).

    When `cached_account` (a 16-hex `sig` string or `(account, accountId)` tuple) is given, ask account/read first
    and return ({"matched": True, ...}, None) without calling account/rateLimits/read if the login still matches.
    When `file_store=True` (managed homes), pass `-c cli_auth_credentials_store=file` so credentials never hit keyring.
    Error values are structured snake_case codes only, never raw provider error text.
    """
    env = {**os.environ, "CODEX_HOME": codex_home} if codex_home else None
    cmd = [codex_bin]
    if file_store:
        cmd.extend(["-c", "cli_auth_credentials_store=file"])
    cmd.append("app-server")
    proc = None
    try:
        proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, env=env)
        fd, buf = proc.stdout.fileno(), bytearray()
        deadline = time.monotonic() + timeout
        proc.stdin.write(json.dumps({"id": 1, "method": "initialize",
                                     "params": {"clientInfo": {"name": "conveyor", "version": "1"}}}).encode() + b"\n")
        proc.stdin.flush()
        init = _rpc_wait(fd, buf, {1}, deadline)[1]
        if "error" in init:
            return None, "init_error"
        if cached_account is not None:
            for msg in ({"method": "initialized", "params": {}},
                        {"id": 2, "method": "account/read", "params": {}}):
                proc.stdin.write(json.dumps(msg).encode() + b"\n")
            proc.stdin.flush()
            acc_msg = _rpc_wait(fd, buf, {2}, deadline)[2]
            if "error" in acc_msg:
                return None, "account_error"
            acc_res = acc_msg.get("result") if isinstance(acc_msg.get("result"), dict) else {}
            acct_obj = acc_res.get("account") if isinstance(acc_res.get("account"), dict) else {}
            routing = acc_res.get("workspaceRouting") if isinstance(acc_res.get("workspaceRouting"), dict) else {}
            email = acct_obj.get("email").strip() if isinstance(acct_obj.get("email"), str) and acct_obj["email"].strip() else None
            aid = routing.get("chatgptAccountId").strip() if isinstance(routing.get("chatgptAccountId"), str) and routing["chatgptAccountId"].strip() else None
            if _account_matches(cached_account, email, aid):
                return {"matched": True, "sig": identity_sig(email, aid), "account": email or aid, "accountId": aid}, None
            proc.stdin.write(json.dumps({"id": 3, "method": "account/rateLimits/read", "params": {}}).encode() + b"\n")
            proc.stdin.flush()
            rl_msg = _rpc_wait(fd, buf, {3}, deadline)[3]
        else:
            for msg in ({"method": "initialized", "params": {}},
                        {"id": 2, "method": "account/read", "params": {}},
                        {"id": 3, "method": "account/rateLimits/read", "params": {}}):
                proc.stdin.write(json.dumps(msg).encode() + b"\n")
            proc.stdin.flush()
            got = _rpc_wait(fd, buf, {2, 3}, deadline)
            rl_msg, acc_msg = got[3], got[2]
        if "error" in rl_msg:
            return None, "rate_limits_error"
        rl_res = rl_msg.get("result")
        if not isinstance(rl_res, dict):
            return None, "invalid_output"
        acc_res = acc_msg.get("result") if "error" not in acc_msg and isinstance(acc_msg.get("result"), dict) else {}
        acct_obj = acc_res.get("account") if isinstance(acc_res.get("account"), dict) else {}
        routing = acc_res.get("workspaceRouting") if isinstance(acc_res.get("workspaceRouting"), dict) else {}
        aid = rl_res.get("accountId") if isinstance(rl_res.get("accountId"), str) and rl_res["accountId"].strip() else None
        if not aid and isinstance(routing.get("chatgptAccountId"), str) and routing["chatgptAccountId"].strip():
            aid = routing["chatgptAccountId"].strip()
        email = acct_obj.get("email").strip() if isinstance(acct_obj.get("email"), str) and acct_obj["email"].strip() else None
        return {"account": email or aid, "accountId": aid, "sig": identity_sig(email, aid), "result": rl_res}, None
    except subprocess.TimeoutExpired:
        return None, "timeout"
    except OSError:
        return None, "exec_failed"
    except (EOFError, ValueError, TypeError):
        return None, "invalid_output"
    finally:
        if proc is not None:
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None:
                    with contextlib.suppress(OSError):
                        stream.close()
            proc.terminate()
            try:
                proc.wait(timeout=1)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


def live_codex_entry(entry, now):
    """Build a Codex limit dict from cached app-server entry `entry`, recomputing pace and dropping expired windows."""
    out = dict(_usage.pace(None, None, now), windowStart=None, resetsAt=None,
               readAt=None, account=None, sig=entry.get("sig") if isinstance(entry.get("sig"), str) else None,
               error=entry.get("error"))
    week = entry.get("week")
    live_week = isinstance(week, dict) and _usage._num(week.get("usedPct")) and _usage.epoch(week.get("resetsAt")) is not None
    if live_week:
        reset = _usage.epoch(week["resetsAt"])
        p = _usage.pace(week["usedPct"], reset, now)
        if p["usedPct"] is not None:
            out.update(p, windowStart=_usage.iso(reset - _usage.WEEK), resetsAt=_usage.iso(reset),
                       readAt=entry.get("readAt"), subscription=True)
    five = entry.get("fiveHour")
    if isinstance(five, dict) and _usage._num(five.get("usedPct")):
        f_end = _usage.epoch(five.get("end"))
        if f_end is not None and f_end > now:
            out["fiveHour"] = {"usedPct": five["usedPct"], "end": five["end"]}
            if not out.get("readAt"):
                out.update(readAt=entry.get("readAt"), subscription=True)
    return out


def parse_antigravity_usage(raw, now=None):
    """Parse `agy` usage JSON output into a list of group dicts, or raise ValueError/TypeError."""
    data = json.loads(raw) if isinstance(raw, str) else raw
    cmd = data.get("command") if isinstance(data, dict) else None
    cdata = cmd.get("data") if isinstance(cmd, dict) else None
    groups_raw = cdata.get("groups") if isinstance(cdata, dict) else None
    if not isinstance(groups_raw, list):
        raise TypeError("missing command.data.groups")
    groups = []
    for grp in groups_raw:
        if not isinstance(grp, dict) or not isinstance(grp.get("name"), str) or not grp["name"].strip():
            raise ValueError("invalid usage group")
        buckets = grp.get("buckets")
        if not isinstance(buckets, list):
            raise TypeError("missing group buckets")
        week_pct = week_reset = five_pct = five_reset = None
        for b in buckets:
            if not isinstance(b, dict):
                raise TypeError("invalid usage bucket")
            win = b.get("window")
            if win not in ("weekly", "5h"):
                continue
            frac = b.get("remaining_fraction")
            if not _usage._num(frac) or not (0.0 <= frac <= 1.0):
                raise ValueError(f"invalid remaining_fraction for {win}")
            reset = b.get("reset_time")
            reset_s = reset if isinstance(reset, str) and reset else None
            if reset_s is not None and now is not None:
                ep = _usage.epoch(reset_s)
                if ep is None:
                    raise ValueError(f"invalid reset_time for {win}")
                if ep <= now:
                    continue
            used = round((1.0 - float(frac)) * 100.0, 2)
            if win == "weekly":
                week_pct, week_reset = used, reset_s
            else:
                five_pct, five_reset = used, reset_s
        groups.append({
            "name": grp["name"].strip(),
            "usedPct": week_pct,
            "resetsAt": week_reset,
            "fiveHour": {"usedPct": five_pct, "end": five_reset} if five_pct is not None else None,
        })
    return groups


def agy_command(agy_bin, env, timeout=ANTIGRAVITY_TIMEOUT):
    """Select the safe non-turn agy usage command for the installed version, or (None, reason)."""
    r = subprocess.run([agy_bin, "--version"], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                       timeout=timeout, check=False, env=env)
    if r.returncode != 0:
        return None, f"version exit {r.returncode}"
    m = re.search(r"\b(\d+)\.(\d+)\.(\d+)\b", r.stdout or "")
    if not m:
        return None, f"unknown agy version: {(r.stdout or '').strip()[:80] or 'empty'}"
    ver = (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    if ver >= (1, 5, 22):
        return [agy_bin, "usage", "--output-format", "json"], None
    if ver >= (1, 1, 11):
        return [agy_bin, "-p", "/usage", "--output-format", "json"], None
    return None, f"agy {ver[0]}.{ver[1]}.{ver[2]} is older than 1.1.11"


def ag_fresh(kept, now):
    at = kept.get("at")
    # Allow a small negative delta when another caller started slightly later and wrote the cache under the lock.
    return isinstance(at, (int, float)) and -ANTIGRAVITY_TIMEOUT <= now - at < _usage.ACCOUNT_TTL


def ag_response(kept, now):
    return {"readAt": kept.get("readAt"), "groups": _usage.live_ag_groups(kept.get("groups"), now),
            "installed": True, "error": kept.get("error")}


def _norm_dir(folder):
    return os.path.realpath(os.path.expanduser(folder))


def _resolve_cards_and_state(engine, main, host_env=None):
    """Ask the engine's paths.sh (via read-only `state-dir`) for (cards_dir, state_dir) of `main`."""
    # Re-exec into bash 5.1+ before sourcing conveyor.sh: otherwise conveyor.sh's p_bash exec runs with stdout
    # redirected to /dev/null and drops the trailing printf on macOS when /bin/bash 3.2 precedes Homebrew bash.
    script = (
        '. "$1/lib/portable.sh" && p_path && p_bash 5.1 -c "$2" _ "$1" "$2" '
        '&& . "$1/conveyor.sh" state-dir >/dev/null && printf "%s\\0%s" "$CARDS" "$ST"'
    )
    env = {**os.environ, "CONVEYOR_MAIN": main}
    if host_env is not None:
        env["XDG_CONFIG_HOME"] = host_env
    try:
        r = subprocess.run(["bash", "-c", script, "_", engine, script], stdin=subprocess.DEVNULL,
                           capture_output=True, text=True, timeout=10, check=False, env=env)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode != 0 or "\0" not in r.stdout:
        return None
    cards_dir, state_dir = r.stdout.split("\0", 1)
    return (cards_dir, state_dir) if cards_dir and state_dir else None


def _project_card_sources(host):
    """Return [(cards_dir, state_dir), ...] for this machine's projects."""
    import sys

    engine = os.path.join(os.path.dirname(os.path.dirname(_usage._HERE)), "conveyor")
    if engine not in sys.path:
        sys.path.insert(0, engine)
    from pylib import local_checkout as lc

    env_cards = os.environ.get("CONVEYOR_CARDS") or ""
    env_main = os.environ.get("CONVEYOR_MAIN") or ""
    recs = host.get("records")
    recs = [r for r in recs if isinstance(r, dict) and isinstance(r.get("main"), str) and r["main"]] if isinstance(recs, list) else []
    remote = lc.is_remote_host(host)
    mains = []
    if env_main:
        mains.append(env_main)
    if not remote:
        if isinstance(host.get("main"), str) and host["main"]:
            mains.append(host["main"])
        mains.extend(r["main"] for r in recs)
    if not mains and not env_cards and "PP_HOST" not in os.environ:
        try:
            common = subprocess.run(["git", "-C", _usage._HERE, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                    capture_output=True, text=True, check=False).stdout.strip()
        except OSError:
            common = ""
        if common:
            mains.append(os.path.dirname(common))

    def _collect(host_env=None):
        sources, seen = [], set()
        for m in mains:
            if env_cards:
                cards_dir, state_dir = env_cards, lc.state_dir_for_main(m, host)
            else:
                got = _resolve_cards_and_state(engine, m, host_env)
                if got is None:
                    continue
                cards_dir, state_dir = got
            key = _norm_dir(cards_dir)
            if key not in seen and os.path.isdir(cards_dir):
                seen.add(key)
                sources.append((cards_dir, state_dir))
        return sources

    if not env_cards and "PP_HOST" in os.environ:
        pp_host = os.environ["PP_HOST"]
        with tempfile.TemporaryDirectory() as tmp:
            if pp_host:
                cfg = os.path.join(tmp, "conveyor")
                os.makedirs(cfg, exist_ok=True)
                os.symlink(os.path.abspath(pp_host), os.path.join(cfg, "host.json"))
            return _collect(tmp)
    return _collect()


def _read_acct_sidecar(cards_dir, card_id, slot, name_to_folder, default_folder):
    """Read (folder, sig) for `slot` ('out' or 'events') from `<cards_dir>/<card_id>.acct`, or None if absent/unusable."""
    path = os.path.join(cards_dir, f"{card_id}.acct")
    try:
        with open(path) as f:
            doc = json.load(f)
    except (OSError, ValueError):
        return None
    entry = doc.get(slot) if isinstance(doc, dict) else None
    if not isinstance(entry, dict):
        return None
    if entry.get("cli") != "claude":
        return (None, None)
    acct = entry.get("account")
    if not acct:
        folder = default_folder
    elif isinstance(acct, str) and acct in name_to_folder:
        folder = name_to_folder[acct]
    else:
        folder = None
    sig = entry.get("sig") if isinstance(entry.get("sig"), str) and entry["sig"] else None
    return (folder, sig)


def _card_account_map(state_dir, name_to_folder, default_folder):
    """Map card_id -> ((build_folder, build_sig), (review_folder, review_sig)) from cards.jsonl worktree lines."""
    out = {}
    try:
        with open(os.path.join(state_dir, "cards.jsonl"), "rb") as f:
            for line in f:
                if b'"worktree"' not in line:
                    continue
                try:
                    rec = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(rec, dict) or rec.get("step") != "worktree" or not isinstance(rec.get("card"), str):
                    continue
                acct = rec.get("account")
                if not acct:
                    build_folder = default_folder
                elif isinstance(acct, str) and acct in name_to_folder:
                    build_folder = name_to_folder[acct]
                else:
                    build_folder = None
                build_sig = rec.get("accountSig") if isinstance(rec.get("accountSig"), str) and rec["accountSig"] else None
                racct = rec.get("reviewAccount")
                if not racct:
                    review_folder, review_sig = build_folder, build_sig
                elif isinstance(racct, str) and racct in name_to_folder:
                    review_folder = name_to_folder[racct]
                    review_sig = rec.get("reviewAccountSig") if isinstance(rec.get("reviewAccountSig"), str) and rec["reviewAccountSig"] else None
                else:
                    review_folder, review_sig = None, None
                out[rec["card"]] = ((build_folder, build_sig), (review_folder, review_sig))
    except OSError:
        return {}
    return out


def parse_rate_limit_event(line, now):
    """Parse one Claude `rate_limit_event` JSON line into (usage_body, event_ts_or_None), or (None, None)."""
    try:
        obj = json.loads(line) if isinstance(line, (bytes, str)) else line
    except ValueError:
        return None, None
    if not isinstance(obj, dict) or obj.get("type") != "rate_limit_event":
        return None, None
    info = obj.get("rate_limit_info")
    windows = info.get("unifiedWindows") if isinstance(info, dict) else None
    seven = windows.get("seven_day") if isinstance(windows, dict) else None
    if not isinstance(seven, dict):
        return None, None
    util = seven.get("utilization")
    if not _usage._num(util) or not (0.0 <= util <= 1.0):
        return None, None
    reset = seven.get("resetsAt")
    if reset is not None and (not _usage._num(reset) or reset <= now):
        return None, None
    body = {"seven_day": {"utilization": round(float(util) * 100.0, 2),
                          "resets_at": _usage.iso(reset) if reset is not None else None}}
    five = windows.get("five_hour")
    if isinstance(five, dict):
        f_util, f_reset = five.get("utilization"), five.get("resetsAt")
        if _usage._num(f_util) and 0.0 <= f_util <= 1.0 and _usage._num(f_reset) and f_reset > now:
            body["five_hour"] = {"utilization": round(float(f_util) * 100.0, 2), "resets_at": _usage.iso(f_reset)}
    ts = obj.get("timestamp")
    if ts is None or ts is False or ts == "":
        ts = obj.get("written_at")
    ev_ts = _usage.epoch(ts) if isinstance(ts, str) else None
    return body, ev_ts


_UNSET = object()


def card_rate_limit(folder, now, *, card_sources=None, email=_UNSET):
    """Return (usage_body, event_epoch) for the newest live Claude `rate_limit_event` belonging to `folder`'s login."""
    if not folder:
        return None, None
    host, named = _usage._load_host_accounts()
    sources = _project_card_sources(host) if card_sources is None else card_sources
    if not sources:
        return None, None
    current_email = _usage.account_email(_usage.metadata(folder)) if email is _UNSET else email
    current_sig = _usage._email_sig(current_email)
    default_folder = _norm_dir(os.path.join(os.path.expanduser("~"), ".claude"))
    name_to_folder = {}
    for name, cfg in named:
        name_to_folder.setdefault(name, _norm_dir(cfg))
    target = _norm_dir(folder)
    candidates = []
    for cards_dir, state_dir in sources:
        acct_map = _card_account_map(state_dir, name_to_folder, default_folder)
        try:
            entries = os.scandir(cards_dir)
        except OSError:
            continue
        with entries:
            for ent in entries:
                name = ent.name
                if name.endswith(".out"):
                    card_id, is_review = name[:-4], False
                elif name.endswith(".events"):
                    card_id, is_review = name[:-7], True
                else:
                    continue
                if not _CARD_ID_RE.fullmatch(card_id):
                    continue
                slot = "events" if is_review else "out"
                sidecar = _read_acct_sidecar(cards_dir, card_id, slot, name_to_folder, default_folder)
                if sidecar is not None:
                    owner, owner_sig = sidecar
                elif card_id in acct_map:
                    owner, owner_sig = acct_map[card_id][1 if is_review else 0]
                else:
                    continue
                if owner != target or owner_sig != current_sig:
                    continue
                try:
                    st = ent.stat()
                except OSError:
                    continue
                if st.st_mtime >= now - _usage.WEEK:
                    candidates.append((st.st_mtime, ent.path))
    best_body = best_at = None
    for mtime, path in sorted(candidates, reverse=True):
        if best_at is not None and mtime < best_at:
            break
        try:
            with open(path, "rb") as f:
                for line in _usage.tail_lines(f):
                    if b'"rate_limit_event"' not in line:
                        continue
                    body, ev_ts = parse_rate_limit_event(line, now)
                    if body is None or ev_ts is None:
                        continue
                    if best_at is None or ev_ts > best_at:
                        best_body, best_at = body, ev_ts
                    break
        except OSError:
            continue
    return best_body, best_at
