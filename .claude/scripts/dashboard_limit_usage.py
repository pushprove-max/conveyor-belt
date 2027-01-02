# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: the constants, file helpers, times, Claude accounts and their usage readings,
# the usage history and the transcripts' request rows.
import email.utils
import fcntl
import glob
import hashlib
import json
import math
import os
import platform
import re
import subprocess
import sys
import time
import unicodedata
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

DAY = 86400
WEEK = 7 * DAY
FIVE_HOURS = 5 * 3600
USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
HISTORY_KEEP = 30 * DAY
ACCOUNT_TTL = 300  # accounts(): each account's usage is read again once its last answer is this old (dashboard.sh's TTL),
# and after a failed read not before the `retry after <n> s` it named when that is longer
RATE_LIMITED = "rate limited (429)"  # how usage() begins the reason of a 429: the one failure fetch() and note() wait out


def _num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def tail_lines(f, tail_size=262144):
    """Yield lines from binary file `f` backward from EOF, `tail_size` bytes at a time."""
    stop = f.seek(0, os.SEEK_END)
    carry = b""
    while stop > 0:
        start = max(0, stop - tail_size)
        f.seek(start)
        lines = (f.read(stop - start) + carry).split(b"\n")
        carry = lines.pop(0) if start > 0 else b""
        yield from reversed(lines)
        stop = start


def _load_host_accounts():
    """Return (host_dict, [(name, expanded_config_dir), ...]) from PP_HOST (when set) or XDG host.json."""
    home = os.path.expanduser("~")
    if "PP_HOST" in os.environ:
        path = os.environ["PP_HOST"]
        if not path:
            return {}, []
    else:
        path = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(home, ".config"), "conveyor", "host.json")
    named, host = [], {}
    try:
        with open(path) as f:
            host = json.load(f)
        if not isinstance(host, dict):
            return {}, []
        listed = host.get("accounts") or []
        items = listed.values() if isinstance(listed, dict) else listed if isinstance(listed, list) else ()
        for a in items:
            if isinstance(a, dict) and isinstance(a.get("name"), str) and isinstance(a.get("configDir"), str) and a["configDir"]:
                d = a["configDir"]
                named.append((a["name"], os.path.join(home, d.removeprefix("~/"))))
    except (OSError, ValueError, AttributeError):
        return {}, []
    return host, named


def _email_sig(email):
    """16-hex sha256 digest of a lowercased Claude account email, or None when absent."""
    if not isinstance(email, str):
        return None
    norm = email.strip().lower()
    return hashlib.sha256(norm.encode()).hexdigest()[:16] if norm else None


_HERE = os.path.dirname(os.path.abspath(__file__))
_MAIN_FILE = os.path.join(_HERE, "dashboard_limit.py")
PARTS = (os.path.join(_HERE, "dashboard_limit_usage.py"), os.path.join(_HERE, "dashboard_limit_pricing.py"),
         os.path.join(_HERE, "dashboard_limit_probes.py"), os.path.join(_HERE, "dashboard_limit_requests.py"),
         os.path.join(_HERE, "dashboard_limit_outside.py"))


def closing_root():
    """The folder the closing review copies run in: PP_SCRATCH (dashboard.sh sets it), else CONVEYOR_SCRATCH; raises
    when neither is set. The Board sources no paths.sh."""
    s = os.environ.get("PP_SCRATCH") or os.environ.get("CONVEYOR_SCRATCH")
    if not s:
        raise RuntimeError("dashboard_limit: no scratch folder (PP_SCRATCH and CONVEYOR_SCRATCH unset)")
    return os.path.join(s, "closing-copy")


def private_open(path):
    """`path` opened to write text that only its owner can read (0600), whatever the umask: the caches that name
    transcript paths, working folders and session ids sit where other local users can reach them. fchmod also
    narrows a file of that name an earlier run left with a wider mode."""
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.fchmod(fd, 0o600)
        return os.fdopen(fd, "w", encoding="utf-8")
    except BaseException:
        os.close(fd)
        raise


def private_mode(path):
    """A cache at `path` an earlier version left readable by others narrowed to 0600, for a call that returns before
    it writes the cache again (private_open). A missing file, or one this user cannot change, is left as it is."""
    try:
        os.chmod(path, 0o600)
    except (OSError, TypeError):
        pass


_PANELS_HIST = None


def iso(t):
    return datetime.fromtimestamp(t, timezone(timedelta(0))).strftime("%Y-%m-%dT%H:%M:%SZ")  # Python 3.9+; ruff 0.17 enables UP017 by default


_ENGINE = os.path.join(os.path.dirname(os.path.dirname(_HERE)), "conveyor")
_JQV = None


def _jqv():
    global _JQV
    if _JQV is None:
        if _ENGINE not in sys.path:
            sys.path.insert(0, _ENGINE)
        from pylib.snapshot import jqv
        _JQV = jqv
    return _JQV


def _panels_hist():
    global _PANELS_HIST
    if _PANELS_HIST is None:
        if _ENGINE not in sys.path:
            sys.path.insert(0, _ENGINE)
        from pylib.snapshot import panels_hist
        _PANELS_HIST = panels_hist
    return _PANELS_HIST


def iso_precise(t):
    return _jqv().iso_time(t)


def epoch(s):
    return _panels_hist().iso_epoch(s, dt=datetime)


def active_folder(found=None):
    """{folder, email} of the Claude account in use: the config folder whose metadata file was written last.

    The candidates are `found` ([(folder, metadata file)]), else config_folders(): CLAUDE_CONFIG_DIR when set, the
    default folder ~/.claude, then any extra profile folders found. Claude Code rewrites the metadata file through every session. With no metadata file
    anywhere it is the first candidate, email None. A profile manager's own account store is a credential store
    and is not read.
    """
    found = found or config_folders()
    seen = []
    for folder, meta in found:
        try:
            seen.append((os.stat(meta).st_mtime, -len(seen), folder, meta))
        except OSError:
            pass
    folder, meta = max(seen)[2:] if seen else found[0]
    return {"folder": folder, "email": account_email(meta)}


def config_folders():
    """[(config folder, its metadata file)], each folder once: CLAUDE_CONFIG_DIR when set (metadata
    <dir>/.claude.json), the default folder ~/.claude (metadata $HOME/.claude.json; ~/.claude/.claude.json does not
    exist), then the optional extra profile folders: <root>/*/home of each root in extra_profile_roots() that exists.
    A machine with none of those roots reads the first two alone, with no warning."""
    home = os.path.expanduser("~")
    default = os.path.join(home, ".claude")
    found = []
    env = os.environ.get("CLAUDE_CONFIG_DIR")
    if env:
        env = os.path.abspath(os.path.expanduser(env))
        found.append((env, os.path.join(home, ".claude.json") if env == default else os.path.join(env, ".claude.json")))
    found.append((default, os.path.join(home, ".claude.json")))
    found += [(h, os.path.join(h, ".claude.json"))
              for root in extra_profile_roots() for h in sorted(glob.glob(os.path.join(glob.escape(root), "*", "home")))]
    out, seen = [], set()
    for folder, meta in found:
        if folder not in seen:
            seen.add(folder)
            out.append((folder, meta))
    return out


def extra_profile_roots():
    """Folders that may hold extra Claude profiles as <root>/<name>/home: CONVEYOR_CLAUDE_PROFILES when set, else
    none: no terminal app's folder is read by default. Optional: a root that does not exist adds nothing."""
    root = os.environ.get("CONVEYOR_CLAUDE_PROFILES")
    return [root] if root else []


def account_email(meta):
    try:
        with open(meta) as f:
            email = json.load(f)["oauthAccount"]["emailAddress"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return email if isinstance(email, str) else None


def _norm_claude_folder(folder):
    """Return (NFC-normalized folder path, is_default) for macOS Keychain naming."""
    norm = unicodedata.normalize("NFC", folder)
    default = os.path.realpath(os.path.join(os.path.expanduser("~"), ".claude"))
    return norm, os.path.realpath(os.path.expanduser(norm)) == default


def token(folder):
    # The same stores the statusline reads: the Mac keychain, else the credentials file, of the config folder given.
    # A profile's keychain item is suffixed with the first 8 hex of sha256 of its NFC folder path; ~/.claude's is not.
    norm_folder, default = _norm_claude_folder(folder)
    if (os.environ.get("CONVEYOR_HOST_OS") or platform.system()) == "Darwin":
        item = "Claude Code-credentials" + ("" if default else "-" + hashlib.sha256(norm_folder.encode("utf-8")).hexdigest()[:8])
        r = subprocess.run(["security", "find-generic-password", "-s", item, "-w"], capture_output=True, text=True, check=False)
        raw = r.stdout if r.returncode == 0 else ""
    else:
        try:
            with open(os.path.join(folder, ".credentials.json")) as f:
                raw = f.read()
        except OSError:
            raw = ""
    try:
        return json.loads(raw)["claudeAiOauth"]["accessToken"]
    except (ValueError, KeyError, TypeError):
        return None


def in_backoff(kept, now):
    err, nxt = kept.get("error"), kept.get("next")
    return isinstance(err, str) and err.startswith(RATE_LIMITED) and isinstance(nxt, (int, float)) and now < nxt


def _kept_body_same_login(kept, email_sig):
    return kept.get("emailSig") == email_sig


def _backoff_applies(kept, email_sig):
    kept_sig = kept.get("emailSig")
    return kept_sig is None or kept_sig == email_sig


def _valid_reading(reading, email_sig, *, require_sig=False):
    """Return (body, body_at) when `reading` has a dict body, numeric timestamp, and matches `email_sig`."""
    if isinstance(reading, tuple) and len(reading) == 2:
        body, at = reading
        return (body, at) if isinstance(body, dict) and _num(at) else (None, None)
    if not isinstance(reading, dict):
        return None, None
    if require_sig:
        if not _kept_body_same_login(reading, email_sig):
            return None, None
    elif "emailSig" in reading and reading["emailSig"] != email_sig:
        return None, None
    body, at = reading.get("body"), reading.get("bodyAt")
    return (body, at) if isinstance(body, dict) and _num(at) else (None, None)


def _is_fresh(body_at, now):
    return body_at is not None and -60 <= now - body_at < ACCOUNT_TTL


def choose_reading(now, *, email_sig=None, kept=None, event=None, shared=None, host=None, deadline=None):
    """Choose the newest valid reading of one login without reading files or sending requests.

    Returns {body, bodyAt, source, error, fresh, inBackoff, next, mayFetch}.
    """
    kept_rec = kept if isinstance(kept, dict) else {}
    shared_rec = shared if isinstance(shared, dict) else {}
    deadline_rec = deadline if isinstance(deadline, dict) else {}
    # Tie-break order matches existing callers: shared > event > kept > host.
    best_source = best_body = best_at = None
    for name, raw, require_sig in (
        ("host", host, False),
        ("kept", kept_rec, True),
        ("event", event, False),
        ("shared", shared_rec, False),
    ):
        body, at = _valid_reading(raw, email_sig, require_sig=require_sig)
        if body is not None and (best_at is None or at >= best_at):
            best_source, best_body, best_at = name, body, at
    in_429 = _backoff_applies(deadline_rec, email_sig) and in_backoff(deadline_rec, now)
    fresh = _is_fresh(best_at, now)
    shared_ok = "emailSig" not in shared_rec or shared_rec["emailSig"] == email_sig
    # Drop old kept errors on a fresh local card event (outside 429 backoff); keep real local errors over other newer
    # readings and drop "not read yet" when any source supplied a reading.
    keep_kept_err = not (best_source == "event" and fresh and not in_429)
    local_err = None
    if shared_ok and isinstance(shared_rec.get("error"), str) and shared_rec["error"]:
        local_err = shared_rec["error"]
    elif keep_kept_err and _backoff_applies(kept_rec, email_sig) and isinstance(kept_rec.get("error"), str) and kept_rec["error"]:
        local_err = kept_rec["error"]
    elif in_429:
        local_err = deadline_rec["error"]
    error = None if best_body is not None and local_err == "not read yet" else local_err
    return {
        "body": best_body,
        "bodyAt": best_at,
        "source": best_source,
        "error": error,
        "fresh": fresh,
        "inBackoff": in_429,
        "next": deadline_rec.get("next") if in_429 else None,
        "mayFetch": not fresh and not in_429,
    }


def fetch(folder=None, cache_dir=None):
    import dashboard_limit_probes as _probes

    # One read of the account for the token and the label: a switch while the request is out must not relabel it.
    # With a folder (the engine's: the account a project's cards use), that account's, never the one written last.
    account = active_folder() if folder is None else {"folder": folder, "email": account_email(metadata(folder))}
    email_sig = _email_sig(account.get("email"))
    now = time.time()
    cache, kept = account_cache(cache_dir, account["folder"]) if cache_dir else (None, {})
    ev = _probes.card_rate_limit(account["folder"], now, email=account.get("email"))
    picked = choose_reading(now, email_sig=email_sig, kept=kept, event=ev, deadline=kept if cache_dir else None)
    if picked["fresh"]:
        json.dump({**picked["body"], "account": account, "readAt": iso_precise(picked["bodyAt"])}, sys.stdout)
        return 0
    # With a cache folder (dashboard.sh's), the account's 429 deadline is the one accounts() keeps for it
    # (account_reading()), whichever of the two was refused: dashboard.sh drops its own deadline on a switch, so an
    # account switched to or from was asked again at once. Each read here is kept there too. A 429 is honoured until
    # its kept `next`, one with no (or a malformed) Retry-After too (note() keeps ACCOUNT_TTL for it). Any other failed
    # read (a network error, no login token) is not: it says nothing of the endpoint's wait, and honoured it kept the
    # guard's fresh read after a card lands, and the Foreman's watcher's polls, from asking once the cause was gone.
    if cache_dir and picked["inBackoff"]:
        err = re.sub(r"; retry after [0-9]+ s$", "", picked["error"])
        # Rounded down, never to 0 (dashboard.sh reads 0 as no wait named): cached() adds it to NOW, the whole
        # second the collect began in, so the kept retry-at is never past the deadline's own second.
        print(f"{err}; retry after {max(1, math.floor(picked['next'] - now))} s", file=sys.stderr)
        return 1
    body, why = usage(account["folder"])
    if cache_dir:
        note(cache, kept, now, body, why, email_sig=email_sig)
    if body is None:
        print(why, file=sys.stderr)
        return 1
    # The reading says whose it is, so dashboard.sh can drop it when the account in use changes.
    json.dump({**body, "account": account}, sys.stdout)
    return 0


def metadata(folder):
    """The metadata file of a config folder (config_folders()' rule)."""
    home = os.path.expanduser("~")
    _, is_default = _norm_claude_folder(folder)
    return os.path.join(home, ".claude.json") if is_default else os.path.join(folder, ".claude.json")


def usage(folder):
    """(the usage reading of the account signed in at `folder`, None) or (None, why it was not read: one line)."""
    t = token(folder)
    if not t:
        return None, "no login token"
    req = urllib.request.Request(USAGE_URL, headers={"Authorization": f"Bearer {t}", "anthropic-beta": "oauth-2025-04-20"})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            body = json.load(r)
    except urllib.error.HTTPError as e:
        why = f"HTTP {e.code}"
        if e.code == 429:
            why = RATE_LIMITED
            wait = (e.headers.get("Retry-After") or "") if e.headers else ""
            if not wait.isdigit():
                # The header may also be an HTTP-date (RFC 9110): seconds from now, rounded up.
                try:
                    wait = str(max(0, math.ceil((email.utils.parsedate_to_datetime(wait) - datetime.now(timezone(timedelta(0)))).total_seconds())))  # Python 3.9+; ruff 0.17 enables UP017 by default
                except (TypeError, ValueError):
                    wait = ""
            if wait:
                why += f"; retry after {wait} s"
        return None, why
    except OSError as e:
        # A connect timeout arrives wrapped in URLError.reason.
        return None, "timeout" if isinstance(getattr(e, "reason", e), TimeoutError) else "network error"
    except ValueError:
        return None, "malformed response"
    if not isinstance(body, dict) or not isinstance(body.get("seven_day"), dict):
        return None, "malformed response"
    return body, None


def foreman_holders_and_roots(host, checkout, *, grouped=True):
    """Return ({state: repo}, {state: local_main}) for each Foreman state dir on this machine."""
    engine = os.path.join(os.path.dirname(os.path.dirname(_HERE)), "conveyor")
    if engine not in sys.path:
        sys.path.insert(0, engine)
    from pylib import local_checkout as lc

    # This machine's Foreman sessions (conveyor/pylib/foreman/common_filing.py's mark, one a project or group): each is `foreman/session`
    # in its project's state folder, which is the host file's stateDir for the host file's own checkout and the
    # checkout's conveyor/state for any other (conveyor.sh's ST). The projects are the host file's records and the
    # main checkout of the one this script is in (a linked worktree's Foreman is its main checkout's). A group's mark
    # is in its first-named project's folder only (lib.sh's FD): one a grouped project kept from before is no
    # Foreman's. The folder holding a marked session's transcript ran it.
    host = host if isinstance(host, dict) else {}
    recs = host.get("records")
    recs = [r for r in recs if isinstance(r, dict) and isinstance(r.get("main"), str) and r["main"]] if isinstance(recs, list) else []
    hmain = host.get("main") or (recs[0]["main"] if recs else None)
    groups = host["foreman"].get("groups") if grouped and isinstance(host.get("foreman"), dict) else None
    groups = groups if isinstance(groups, list) and all(isinstance(g, list) and all(isinstance(n, str) for n in g) for g in groups) else []
    # A name in two groups, or twice in one, is not understood: no claim is made then, and each project's own folder is read.
    groups = groups if len({n for g in groups for n in g}) == sum(len(g) for g in groups) else []
    holders = {}
    roots = {}
    remote = lc.is_remote_host(host)
    for m in [checkout, hmain] + [r["main"] for r in recs]:
        if not isinstance(m, str) or not m:
            continue
        rec = lc.find_record(host, main=m)
        repo = None
        if rec is not None:
            group = next((g for g in groups if rec.get("repo") in g), [rec.get("repo")])
            first = next((r for n in group for r in recs if r.get("repo") == n), rec)
            repo = first.get("repo") if isinstance(first.get("repo"), str) and first.get("repo") else None
            m = lc.local_checkout(first.get("repo"), recs, host, fallback_main=checkout) if remote else first["main"]
        elif remote and m != checkout:
            continue
        if m:
            state = lc.state_dir_for_main(m, host)
            if state not in holders or (holders[state] is None and repo is not None):
                holders[state] = repo
            if state not in roots:
                roots[state] = m
    return holders, roots


def foreman_holder_map(host, checkout, *, grouped=True):
    """Map each project/group Foreman state dir on this machine to its owning (first-named) repo."""
    return foreman_holders_and_roots(host, checkout, grouped=grouped)[0]


def foreman_session_repos(host, checkout, *, history=False):
    """Map each Foreman session ID on this machine to its owning (first-named) repo."""
    sids = {}
    for state, repo in sorted(foreman_holder_map(host, checkout).items()):
        folder = os.path.join(state, "foreman")
        marks = set()
        for name in ("session", "former", "threads") if history else ("session",):
            try:
                with open(os.path.join(folder, name)) as f:
                    for line in f:
                        sid = (line.split() or [""])[0]
                        if re.fullmatch(r"[A-Za-z0-9_-]+", sid):
                            marks.add(sid)
            except FileNotFoundError:
                continue
        for sid in marks:
            sids.setdefault(sid, repo)
        if not history:
            continue
        try:
            with open(os.path.join(folder, "client.json")) as f:
                client = json.load(f)
        except FileNotFoundError:
            continue
        if client.get("mark") in marks and client.get("cli") == "codex" and client.get("nativeId"):
            sids.setdefault(client["nativeId"], repo)
    return sids


def foreman_sessions(host, checkout, *, history=False):
    return set(foreman_session_repos(host, checkout, history=history))


def live_ag_groups(groups, now):
    """Drop Antigravity weekly or five-hour buckets whose reset time has passed (or cannot be parsed)."""
    return _panels_hist().live_ag_groups(groups, now)


def _codex_clean(row, now):
    """Return a copy of Codex reading `row` with expired windows nulled and pace recomputed at `now`."""
    out = dict(row)
    reset = epoch(out.get("resetsAt"))
    used = out.get("usedPct") if _num(out.get("usedPct")) else None
    p = pace(used, reset, now)
    live = p["usedPct"] is not None
    out.update(p, windowStart=iso(reset - WEEK) if live else None, resetsAt=iso(reset) if live else None)
    five = out.get("fiveHour")
    if isinstance(five, dict):
        f_end = epoch(five.get("end"))
        if not (_num(five.get("usedPct")) and f_end is not None and f_end > now):
            out.pop("fiveHour", None)
    else:
        out.pop("fiveHour", None)
    if not live and "fiveHour" not in out:
        out["readAt"] = None if not out.get("error") else out.get("readAt")
    acct = out.get("account")
    out["account"] = acct.strip() if isinstance(acct, str) and acct.strip() else None
    aid = out.get("accountId")
    if isinstance(aid, str) and aid.strip():
        out["accountId"] = aid.strip()
    else:
        out.pop("accountId", None)
    sig = out.get("sig")
    if isinstance(sig, str) and sig.strip():
        out["sig"] = sig.strip()
    else:
        out.pop("sig", None)
    return out


def _codex_better(a, b):
    """Return True if Codex reading `a` should replace `b` (newer readAt wins; on tie prefer live usedPct)."""
    if b is None:
        return True
    at_a, at_b = epoch(a.get("readAt")) or 0, epoch(b.get("readAt")) or 0
    if at_a != at_b:
        return at_a > at_b
    return _num(a.get("usedPct")) and not _num(b.get("usedPct"))


def _codex_same_account(a, b):
    """True when two known-account Codex readings belong to the same account."""
    sig_a, sig_b = a.get("sig"), b.get("sig")
    if sig_a and sig_b:
        return sig_a == sig_b
    aid_a, aid_b = a.get("accountId"), b.get("accountId")
    if aid_a and aid_b:
        return aid_a == aid_b
    if a.get("account") and b.get("account"):
        return a["account"].lower() == b["account"].lower()
    return False


def merge_codex_accounts(local_readings, host_readings, now):
    """Merge local and build-host Codex readings by account.

    Same known account collapses to one row with the newest reading (preserving local error).
    Different known accounts stay separate rows. Readings without a known account never create
    an extra guessed row.
    """
    tagged = [(r, True) for r in (local_readings or []) if isinstance(r, dict)]
    tagged.extend((r, False) for r in (host_readings or []) if isinstance(r, dict))
    known, anon = [], None
    for raw, is_local in tagged:
        row = _codex_clean(raw, now)
        if not row.get("readAt") and not row.get("error"):
            continue
        if not (row.get("account") or row.get("sig")):
            if anon is None:
                anon = {**row, "_localErr": row.get("error") if is_local else None}
            else:
                local_err = anon.get("_localErr") or (row.get("error") if is_local else None)
                if _codex_better(row, anon):
                    anon = {**row, "_localErr": local_err}
                else:
                    anon["_localErr"] = local_err
            continue
        match = next((i for i, k in enumerate(known) if _codex_same_account(k, row)), None)
        if match is None:
            known.append({**row, "_localErr": row.get("error") if is_local else None})
        else:
            prev = known[match]
            local_err = prev.get("_localErr") or (row.get("error") if is_local else None)
            if _codex_better(row, prev):
                merged = {**row}
                for key in ("accountId", "account", "sig"):
                    if not merged.get(key) and prev.get(key):
                        merged[key] = prev[key]
                merged["_localErr"] = local_err
                known[match] = merged
            else:
                for key in ("accountId", "account", "sig"):
                    if not prev.get(key) and row.get(key):
                        prev[key] = row[key]
                prev["_localErr"] = local_err

    def finish(entry):
        err = entry.pop("_localErr", None)
        if err:
            entry["error"] = err
        return entry

    if not known:
        return [finish(anon)] if anon is not None else []
    if len(known) == 1 and anon is not None:
        only = known[0]
        local_err = only.get("_localErr") or anon.get("_localErr")
        if _codex_better(anon, only):
            winner = {**anon, "_localErr": local_err}
        else:
            winner = {**only, "_localErr": local_err}
        return [finish(winner)]
    rows = [finish(k) for k in known]
    rows.sort(key=lambda r: (-(epoch(r.get("readAt")) or 0), (r.get("account") or r.get("sig") or "").lower()))
    return rows


def snapshot_usage(snapshot, now):
    """Keep the newest live window per login across the projects in one Board collect."""
    account = active_folder()
    claude, codex_rows, antigravity = {}, [], None
    for record in snapshot.get("records") or []:
        snap = record.get("snap") or {}
        cx = snap.get("codexLimit") or {}
        if isinstance(cx, dict) and cx:
            codex_rows.append(cx)
        ag = snap.get("antigravityLimit")
        if isinstance(ag, dict):
            ag_at = epoch(ag.get("readAt")) or 0
            cur_at = epoch(antigravity.get("readAt")) or 0 if antigravity else 0
            if antigravity is None or ag_at > cur_at or (ag_at == cur_at and ag.get("error") and not antigravity.get("error")):
                antigravity = ag
        for row in snap.get("limits") or []:
            email, pct = row.get("email"), row.get("pct")
            at = epoch(row.get("readAt"))
            if not email or type(pct) not in (int, float) or not at or at <= claude.get(email, {}).get("bodyAt", 0):
                continue
            if row.get("resetsAt") and (epoch(row["resetsAt"]) or 0) <= now:
                continue
            body = {"seven_day": {"utilization": pct, "resets_at": row.get("resetsAt")},
                    "five_hour": {"utilization": row.get("fiveHourPct"), "resets_at": row.get("fiveHourResetsAt")}}
            claude[email] = {"body": body, "bodyAt": at}
    if isinstance(antigravity, dict) and "groups" in antigravity:
        antigravity = {**antigravity, "groups": live_ag_groups(antigravity.get("groups"), now)}
    codex_accounts = merge_codex_accounts([], codex_rows, now)
    codex = codex_accounts[0] if codex_accounts else {}
    active = claude.get(account["email"])
    return {"account": account, "claude": claude, "codex": codex, "codexAccounts": codex_accounts,
            "antigravity": antigravity, "skip": bool(active and now - active["bodyAt"] < ACCOUNT_TTL)}


def accounts_cache(home=None, cache=None):
    base = cache if cache is not None else os.environ.get("XDG_CACHE_HOME")
    return os.path.join(base or os.path.join(home or os.path.expanduser("~"), ".cache"), "conveyor", "accounts")


def collected_usage():
    path = os.environ.get("PP_LIMIT_READINGS")
    if not path:
        return {}
    with open(path) as f:
        return json.load(f)


def accounts(cache_dir, now, usage_file=None):
    """Every Claude account this machine can read, each with its own usage: config_folders() (the folder in use,
    ~/.claude, the extra profile folders) and the accounts of this machine's Conveyor host file, each folder once.
    [{name, listedAs, folder, email, inUse, default, foreman, usedPct, resetsAt, fiveHourPct, readAt, error}]: name is the host file's, else
    "default" for ~/.claude, else the folder's own name; listedAs is every host file name the engine runs on this
    folder (its acctdir: the first account of a name), so a display name another row shares claims nothing; inUse marks the folder written last (active_folder()),
    default the default login (~/.claude: what a project that names no account runs on), foreman a folder holding
    the transcript of one of this machine's marked Foreman sessions (metadata recency proves nothing of it);
    readAt is when the figures were read (null with none); error says why the last read failed (any figures are then
    the last ones read). Each folder is read by account_reading(). With `usage_file` (dashboard.sh's copy of fetch()'s
    reading), the account fetch() reads is shown from that file (shared_reading()) and never read here: the usage
    endpoint refuses (429) for an hour and more an account asked for too often, and this second read of the same
    account each cycle, retried every ACCOUNT_TTL whatever wait the 429 named, kept it refused."""
    home = os.path.expanduser("~")
    host, named = _load_host_accounts()
    default = os.path.join(home, ".claude")
    names = {d: n for n, d in named}
    first = {}
    for n, d in named:
        first.setdefault(n, d)
    found = config_folders()
    for _, d in named:
        if d not in [f for f, _ in found]:
            found.append((d, metadata(d)))
    # The folder in use is the one written last among all of them, the host file's too.
    in_use = active_folder(found)["folder"]
    here = os.path.dirname(os.path.abspath(__file__))
    try:
        common = subprocess.run(["git", "-C", here, "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True, check=False).stdout.strip()
    except OSError:
        common = ""
    sids = foreman_sessions(host, os.path.dirname(common) if common else os.path.dirname(os.path.dirname(here)))
    import dashboard_limit_probes as _probes

    # The folder fetch() reads (active_folder() over config_folders(), as `dashboard_limit.py account` names it).
    shared = active_folder()["folder"] if usage_file else None
    readings = collected_usage().get("claude", {})
    out = []
    for folder, _ in found:
        email = account_email(metadata(folder))
        email_sig = _email_sig(email)
        host = readings.get(email)
        ev = _probes.card_rate_limit(folder, now, email=email)
        if folder == shared:
            picked = choose_reading(now, email_sig=email_sig, shared=shared_reading(usage_file, folder), event=ev, host=host)
        else:
            _, kept = account_cache(cache_dir, folder)
            picked = choose_reading(now, email_sig=email_sig, kept=kept, event=ev, host=host, deadline=kept)
            if picked["mayFetch"]:
                kept = account_reading(cache_dir, folder, now)
                picked = choose_reading(now, email_sig=email_sig, kept=kept, event=ev, host=host, deadline=kept)
        body = picked["body"] or {}
        seven, five = body.get("seven_day") or {}, body.get("five_hour") or {}
        num = lambda v: v if isinstance(v, (int, float)) else None
        # A profile folder is <root>/<name>/home: its name is the profile's.
        own = os.path.basename(folder.rstrip("/"))
        own = os.path.basename(os.path.dirname(folder.rstrip("/"))) if own == "home" else own
        out.append({"name": names.get(folder) or ("default" if folder == default else own or folder),
                    "listedAs": [n for n, d in first.items() if d == folder],
                    "folder": folder, "email": email, "inUse": folder == in_use, "default": folder == default,
                    "foreman": any(glob.glob(os.path.join(glob.escape(folder), "projects", "*", sid + ".jsonl")) for sid in sids),
                    "usedPct": num(seven.get("utilization")), "resetsAt": seven.get("resets_at") if isinstance(seven.get("resets_at"), str) else None,
                    "fiveHourPct": num(five.get("utilization")),
                    "readAt": iso_precise(picked["bodyAt"]) if body and _num(picked["bodyAt"]) else None,
                    "error": picked["error"]})
    return out


def shared_reading(usage_file, folder):
    """{body, bodyAt, error} from dashboard.sh's usage file when it is `folder`'s reading: its time is the body's
    `readAt` when valid, else the file's mtime, and the reason its last read failed is the one in <usage_file>.retry
    ("<retry-at epoch> <reason>", cached())."""
    kept = {"body": None, "bodyAt": None, "error": None}
    try:
        with open(usage_file) as f:
            body = json.load(f)
        if isinstance(body, dict) and isinstance(body.get("account"), dict) and body["account"].get("folder") == folder:
            read_at = epoch(body.get("readAt")) if isinstance(body.get("readAt"), str) else None
            kept.update(body=body, bodyAt=read_at if read_at is not None else os.stat(usage_file).st_mtime)
    except (OSError, ValueError):
        pass
    try:
        with open(usage_file + ".retry") as f:
            kept["error"] = (f.read().strip().split(" ", 1) + [""])[1] or "read failed"
    except OSError:
        if kept["body"] is None:
            kept["error"] = "not read yet"
    return kept


def account_reading(cache_dir, folder, now):
    """{at, next, body, bodyAt, error} of `folder`'s account, kept in <cache_dir>/account-<sha8 of the folder>.json and
    read again only once `next` has passed: ACCOUNT_TTL after a read, and after a failed one the `retry after <n> s`
    it named if positive, else ACCOUNT_TTL. A failed read keeps the last figures and their time (bodyAt). fetch() keeps
    its reads of the account in use here too, so a 429 deadline outlives a switch whichever path was refused."""
    import dashboard_limit_probes as _probes

    email = account_email(metadata(folder))
    email_sig = _email_sig(email)
    cache, kept = account_cache(cache_dir, folder)
    ev = _probes.card_rate_limit(folder, now, email=email)
    picked = choose_reading(now, email_sig=email_sig, kept=kept, event=ev, deadline=kept)
    if not picked["mayFetch"]:
        if picked["body"] is not None:
            if picked["source"] == "kept":
                return kept
            if picked["inBackoff"]:
                return {**kept, "body": picked["body"], "bodyAt": picked["bodyAt"], "error": picked["error"]}
            return {"at": now, "next": picked["bodyAt"] + ACCOUNT_TTL,
                    "body": picked["body"], "bodyAt": picked["bodyAt"], "error": picked["error"]}
        return {**kept, "body": None, "bodyAt": None, "error": picked["error"]}
    new = note(cache, kept, now, *usage(folder), email_sig=email_sig)
    after = choose_reading(now, email_sig=email_sig, kept=new, event=ev, deadline=new)
    if after["source"] == "event":
        return {**new, "body": after["body"], "bodyAt": after["bodyAt"], "error": after["error"]}
    return new


def account_cache(cache_dir, folder):
    """(<cache_dir>/account-<sha8 of the folder>.json, what it holds: {} when nothing readable)."""
    cache = os.path.join(cache_dir, "account-%s.json" % hashlib.sha256(folder.encode()).hexdigest()[:8])
    try:
        with open(cache) as f:
            kept = json.load(f)
        kept = kept if isinstance(kept, dict) else {}
    except (OSError, ValueError):
        kept = {}
    return cache, kept


def note(cache, kept, now, body, why, *, email_sig=None):
    """Writes one read of the account (usage()'s answer) over `kept` into `cache`, as account_reading() keeps it.
    The file is read again under its lock first: readers of one account (the Board, the guard, the watcher) can ask
    at once, and a 429 another one saved while this read was out keeps its deadline and reason while it is in force,
    whatever this read got. Written over, that 429's wait was lost and the account asked again inside it."""
    os.makedirs(os.path.dirname(cache), exist_ok=True)
    with open(cache + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            with open(cache) as f:
                held = json.load(f)
            kept = held if isinstance(held, dict) else kept
        except (OSError, ValueError):
            pass
        same_login = _kept_body_same_login(kept, email_sig)
        if body is not None:
            new = {"at": now, "next": now + ACCOUNT_TTL, "body": body, "bodyAt": now, "error": None}
        else:
            wait = re.search(r"retry after ([0-9]+) s", why)
            # A positive Retry-After can be shorter than ACCOUNT_TTL. Zero names no wait, as in dashboard.sh.
            delay = int(wait.group(1)) if wait else 0
            new = {"at": now, "next": now + (delay or ACCOUNT_TTL),
                   "body": kept.get("body") if same_login and isinstance(kept.get("body"), dict) else None,
                   "bodyAt": kept.get("bodyAt") if same_login and isinstance(kept.get("bodyAt"), (int, float)) else None, "error": why}
        if email_sig is not None:
            new["emailSig"] = email_sig
        # A kept 429 still in force stays, its reason and its deadline with it: a read that started later can end with
        # a later `next` (a success at T+1 has T+1+ACCOUNT_TTL, past a 429's T+ACCOUNT_TTL), and fetch() waits only on
        # a 429's reason; that later `next` is not the 429's wait, so it does not lengthen it. Only a 429 of this read
        # whose deadline is later takes its place.
        err, nxt = kept.get("error"), kept.get("next")
        mine = isinstance(new["error"], str) and new["error"].startswith(RATE_LIMITED)
        if _backoff_applies(kept, email_sig) and in_backoff(kept, now) and (nxt > new["next"] or not mine):
            new.update(next=nxt, error=err)
        tmp = "%s.%d" % (cache, os.getpid())
        with open(tmp, "w") as f:
            json.dump(new, f)
        os.replace(tmp, cache)
    return new


def pace(used, reset, now):
    """Goal, pace and time left for one reading; every key None without one.

    The goal is the linear share of the elapsed week. underPts > 0 is under pace;
    paceSec is the week time those points equal, from the unrounded gap.
    """
    if used is None or reset is None or reset <= now:
        return {"usedPct": None, "goalPct": None, "underPts": None, "paceSec": None, "timeLeftSec": None}
    start = reset - WEEK
    goal = max(0.0, min(100.0, (now - start) / WEEK * 100))
    under = goal - used
    return {"usedPct": used, "goalPct": goal, "underPts": under, "paceSec": round(under / 100 * WEEK),
            "timeLeftSec": round(reset - now)}


def record(history_path, at, pct, now, folder=None):
    """Append one sample unless the newest row of this account already holds it; drop rows past HISTORY_KEEP.

    A row carries the config folder of the account it was read for; Codex's rows carry none. Other accounts'
    rows are kept as they are. Returns this account's rows.
    """
    rows = _record(history_path, at, pct, now, folder, None)
    return [r[:2] for r in rows if r[2] == folder]


def record_five_hour(history_path, at, pct, resets_at, now, folder=None):
    """Record a five-hour sample with its reset time in epoch seconds."""
    if resets_at is not None:
        _record(history_path, at, pct, now, folder, resets_at)


def _record(history_path, at, pct, now, folder, resets_at):
    rows = _history_rows(history_path, five_hour=resets_at is not None)
    cutoff = now - HISTORY_KEEP
    kept = [r for r in rows if r[0] >= cutoff]
    if at >= cutoff and not any(r[2] == folder and r[0] >= at for r in reversed(kept)):
        kept.append((at, pct, folder, resets_at))
        kept.sort(key=lambda r: r[0])
    elif len(kept) == len(rows):
        return rows
    tmp = f"{history_path}.{os.getpid()}"
    with private_open(tmp) as f:
        for a, p, fo, reset in kept:
            row = {"at": iso(a), "pct": p}
            if reset is not None:
                row["resetsAt"] = iso(reset)
            if fo is not None:
                row["folder"] = fo
            f.write(json.dumps(row) + "\n")
    os.replace(tmp, history_path)
    return kept


def _history_rows(path, five_hour=False):
    rows = []
    try:
        with open(path) as f:
            for line in f:
                try:
                    r = json.loads(line)
                    a, p = epoch(r["at"]), r["pct"]
                except (ValueError, KeyError, TypeError):
                    continue
                reset = epoch(r.get("resetsAt")) if five_hour else None
                if five_hour and reset is None:
                    continue
                if a is not None and isinstance(p, (int, float)):
                    rows.append((a, p, r.get("folder") if isinstance(r.get("folder"), str) else None, reset))
    except OSError:
        pass
    return sorted(rows, key=lambda r: (r[0], r[1], r[2] or ""))


def read_five_hour_history(path, folder=None):
    """(time, pct, reset) rows for one folder, or untagged rows when folder is None."""
    return [(a, p, reset) for a, p, fo, reset in _history_rows(path, five_hour=True) if fo == folder]


def read_history(path, folder=None):
    """(time, pct) rows of one account: those written for `folder`, or for none (Codex's file, and Claude rows written
    before the folder was recorded, which no account owns)."""
    return [r[:2] for r in _history_rows(path) if r[2] == folder]


def request_key(r):
    """A request's dedupe key: its requestId, or its message id behind an API proxy, which logs none, else the line's own id.

    Every streamed line of one request shares its message id, so the key never counts a request twice. A line with
    neither is counted under its own uuid, so a proxy run never reads as zero.
    """
    msg = r.get("message")
    key = r.get("requestId") or (msg.get("id") if isinstance(msg, dict) else None) or r.get("uuid")
    return key if isinstance(key, str) else None


def request_row(r):
    """[time, model, input, 5-min cache write, 1-hour cache write, cache read, output] or None.

    A fast-mode request keeps the model name with a ":fast" suffix, so the price
    table never prices it at the standard rate. A count the usage lacks stays
    None, so a price that depends on the prompt size can tell unknown from zero.

    An advisor call is logged only as an "advisor_message" entry in
    usage.iterations: the top-level counts leave it out. Each one follows
    the seven fields as its own row of the same shape, under its own model.
    """
    rid, at, msg = request_key(r), epoch(r.get("timestamp")), r.get("message")
    if r.get("type") != "assistant" or rid is None or at is None or not isinstance(msg, dict):
        return None
    u = msg.get("usage") if isinstance(msg.get("usage"), dict) else {}
    n = lambda d, k: d.get(k) if isinstance(d.get(k), int) else None

    def counts(u, model):
        cc = u.get("cache_creation") if isinstance(u.get("cache_creation"), dict) else None
        w5, w1 = (n(cc, "ephemeral_5m_input_tokens"), n(cc, "ephemeral_1h_input_tokens")) if cc else (n(u, "cache_creation_input_tokens"), 0)
        return [at, model, n(u, "input_tokens"), w5, w1, n(u, "cache_read_input_tokens"), n(u, "output_tokens")]

    its = u.get("iterations") if isinstance(u.get("iterations"), list) else []
    return counts(u, str(msg.get("model")) + (":fast" if u.get("speed") == "fast" else "")) + [
        counts(i, str(i.get("model"))) for i in its if isinstance(i, dict) and i.get("type") == "advisor_message"]
