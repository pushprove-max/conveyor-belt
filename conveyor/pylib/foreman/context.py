# SPDX-License-Identifier: Apache-2.0
"""The start's text (context), under CTX_LIMIT bytes (Claude Code keeps a hook's output over 10,000 characters out of
the context and gives a short preview), and the hooks that send the saved state and the rules apart (state, rules).

context's parts: the fixed text with its warnings (context_head), the rest (auto's rules, the standing kinds, the
live summary: context_mid and live.py) and the saved state. The live summary and the unfiled plugin problems
(context_notes) share the room the others leave; when auto's rules and the standing kinds leave them none, or
(without --rules-apart) when that lets more state and rules fit, those go to $FD/start-rest.md, and a line to Read it
stands for them. This project's rules.md is not part of it when the start is called with --rules-apart (the plugin's
hooks.json does): the SessionStart hook `rules` sends it in an output of its own. So does the hook `state` with
state.md when the start is called with --state-apart (as the plugin's hooks.json does): then neither the state nor its
Read line is here. A call without it (a claim in a running session, which no SessionStart follows, or a plugin from
before the rules hook) gets rules.md after the rest, cut to what the limit leaves, and its state and rules come before
the rest. When the whole is over the limit, state.md is swapped for a line that tells the Foreman to Read the file;
when the fixed text and the rest alone leave no room for the owner rules, a line that tells the Foreman to Read
owner-rules.md stands for them, and names rules.md in the same line when the project has one. That line comes first:
the fixed text has no cap, and an output over the limit is shown as a short preview of its start, which keeps it."""
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import zoneinfo

from ..snapshot.facts import writeatomic
from ..snapshot.timesplan import bashq
from . import common, common_claim, run, step
from .common_claim import await_start, fq, launcher
from .common_filing import ask
from .live import live

FIT = "did not fit in this start (Claude Code cuts a start over 10,000 characters)"
OWNER_RULES_REPLACED = "# Owner rules updated (these rules replace the earlier owner rules):"
OWNER_RULES_PENDING = "pending"
OWNER_RULES_PENDING_RE = re.compile(r"owner-rules\.pending\.[A-Za-z0-9_-]+")
OWNER_RULES_SENT_RE = re.compile(r"owner-rules\.(?:sent|confirmed)-[A-Za-z0-9_-]{1,128}\.[0-9]+")
BROWSER_LINE = ("# To open, read or test a web page, including when the owner asks to open a site, use this session's "
                "Virtual Browser by default: cb-browser open <url>, then cb-browser snapshot. The owner sees it live "
                "in the Browser dock. Use another browser only if the owner names it. If cb-browser fails, tell the "
                "owner its error before switching.\n")
MOCKUP_DOCK_SENTENCE = " The Browser dock opens it by itself."


def mockup_steps_line(has_browser):
    """The canonical mockup steps rule from owner-rules.md, omitting the Browser dock sentence without a browser."""
    path = os.path.join(common.FHERE, "owner-rules.md")
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                text = line.strip()
                if text.startswith("Build a mockup where the owner can watch it."):
                    return text if has_browser else text.replace(MOCKUP_DOCK_SENTENCE, "")
    except OSError:
        pass
    return ""


def browser_line():
    if os.environ.get("CONVEYOR_CARD"):
        return ""
    if os.environ.get("CB_BROWSER_URL", "").strip() or (
            os.environ.get("TMUX_PANE", "").strip() and shutil.which("cb-browser")):
        return BROWSER_LINE
    return ""


def _fit(terminal):
    return "did not fit in this start" if terminal else FIT


def filed_note():
    """The test of a plugin-problem note that names its issue, as hooks/units-fetch.sh's pluginbugs count reads it
    (foreman/filed-note.ere, a POSIX ERE): its one class [[:space:]] is Python's \\s."""
    with open(os.path.join(common.CODE, "foreman", "filed-note.ere"), encoding="utf-8") as f:
        return re.compile(f.read().rstrip("\n").replace("[[:space:]]", r"\s"), re.IGNORECASE)


def _sh(argv, merge=False):
    """(exit, stdout) of argv, run with no stdin; its stderr dropped, or with stdout with merge."""
    try:
        r = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT if merge else subprocess.DEVNULL, check=False)
    except OSError:
        return 127, ""
    return r.returncode, r.stdout.decode("utf-8", "surrogateescape")


def names():
    """The Foreman's projects (common.mine), as the start names them: "alpha, beta", or "" when it cannot read them."""
    return ", ".join(r for r, _ in common.mine(quiet=True) or [])


# --- the saved state (state.md) ---------------------------------------------------------------------------------

def state_file():
    return common.FD + "/state.md"


def context_state_warn():
    """The warning for a saved state over its cap; "" for one that fits. A start that swaps the state for a Read line
    keeps it."""
    n = run.size(state_file())
    return f"# WARNING: {state_file()} is {n} bytes, over its {run.CAP}-byte cap: trim it.\n" if n > run.CAP else ""


def context_state():
    """The saved state as the start gives it: its head line, then the file whole, or with the over-cap warning, its
    whole lines up to the cap and a line naming the file."""
    s = state_file()
    if not run.size(s):
        return ""
    out = f"\n# {s} (your saved state)\n"
    w = run.sub(context_state_warn())
    if not w:
        return out + run.cat(s)
    return out + w + "\n" + run.head(s, run.CAP - 200) + f"[cut to fit {run.CAP} of {run.size(s)} bytes; Read the rest from {s}]\n"


def state_old(path):
    """One line naming the open items of the state file older than 7 days, by the date at the start of the item's line
    ("- YYYY-MM-DD ..."), each date once, in the file's order; "" when none is. A line with no such date at its start
    (an indented line, a heading, "- DONE ...") is never counted, nor is an item ending " - DONE", which the archive
    takes. The dates are ET, as the items' times are, and an item 7 days old is not older than 7 days."""
    try:
        cut = datetime.datetime.fromtimestamp(int(time.time()) - 7 * 86400, zoneinfo.ZoneInfo("America/New_York"))
    except (zoneinfo.ZoneInfoNotFoundError, ValueError, OSError):
        return ""
    cut = cut.strftime("%Y-%m-%d").encode()
    try:
        with open(path, "rb") as f:
            rows = run.records_of(f.read())
    except OSError:
        rows = []
    k, ds = 0, []
    for x in rows:
        if re.fullmatch(rb"- .* - DONE[ \t]*", x, re.DOTALL):
            continue
        if re.match(rb"- [0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])([ \t:,]|\Z)", x) and x[2:12] < cut:
            k += 1
            if x[2:12] not in ds:
                ds.append(x[2:12])
    return f"# Note: {k} open item(s) are older than 7 days: {b', '.join(ds).decode()}\n" if k else ""


def pitfalls_due(path):
    """Whether the saved state at path lacks an open pitfalls item from the last 7 days (procedures.md, Findings that
    repeat): True when none is there or every open pitfalls item's date is older than 7 days (ET, as state_old() reads
    item dates; an item 7 days old is not older than 7 days)."""
    try:
        cut = datetime.datetime.fromtimestamp(int(time.time()), zoneinfo.ZoneInfo("America/New_York")).date() - datetime.timedelta(days=7)
    except (zoneinfo.ZoneInfoNotFoundError, ValueError, OSError):
        cut = datetime.datetime.fromtimestamp(int(time.time()), datetime.UTC).date() - datetime.timedelta(days=7)
    cut_b = cut.strftime("%Y-%m-%d").encode()
    try:
        with open(path, "rb") as f:
            rows = run.records_of(f.read())
    except OSError:
        rows = []
    for x in rows:
        if re.fullmatch(rb"- .* - DONE[ \t]*", x, re.DOTALL):
            continue
        if re.match(rb"- [0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])[ \t]+pitfalls:", x) and x[2:12] >= cut_b:
            return False
    return True


def state():
    """The state hook (SessionStart, beside start): the Foreman session's saved state as an output of its own, in at
    most STATE_LIMIT bytes: its head line, the over-cap warning, the old-item note, then the file whole, or cut at a
    whole line with a line that names the file and says to Read the rest. It waits until start has ended
    (await_start), so it reads the file after the start's archive. Nothing for a missing or empty file, and nothing
    for a session that is not the Foreman."""
    s = state_file()
    if run.SID:
        await_start(run.SID)
    if common.foreman(run.SID):
        run.out(state_text(s))
    return 0


def state_text(s, terminal=False):
    if not run.size(s):
        return ""
    name = os.path.basename(s) if terminal else s
    h = f"# {name} (your saved state)"
    for w in (run.sub(context_state_warn()), run.sub(state_old(s))):
        if w:
            h += "\n" + w.replace(s, name)
    n = run.size(s)
    h += "\n"
    if run.nb(h) + n <= run.STATE_LIMIT:
        return h + run.cat(s)
    tail = f"[cut to fit {run.STATE_LIMIT} bytes, {n} in the file; Read the rest from {name}]\n"
    return h + run.head(s, run.STATE_LIMIT - run.nb(h + tail)) + tail


# --- the rules ----------------------------------------------------------------------------------------------------

def owner_rules_digest_path():
    return os.path.join(common.FD, "owner-rules-digest")


def owner_rules_read(terminal=False, path=None):
    """Read and adapt owner-rules.md beside foreman.sh (or at path); returns (text, error)."""
    o = path or common.FHERE + "/owner-rules.md"
    try:
        with open(o, "rb") as f:
            raw = f.read()
    except OSError as exc:
        return "", f"could not read owner rules ({o}): {exc.strerror or exc}"
    if not raw:
        return "", f"owner rules file is empty ({o})"
    out = "\n" + raw.decode("utf-8", "surrogateescape")
    if terminal:
        out = out.replace("with Edit", "with edit")
    if terminal or not browser_line():
        out = out.replace(MOCKUP_DOCK_SENTENCE, "")
    return out, ""


def owner_rules_text(terminal=False):
    """The plugin's own rules on working with the owner (owner-rules.md, beside foreman.sh), adapted for the CLI."""
    out, err = owner_rules_read(terminal)
    if err:
        print(f"foreman: {err}", file=sys.stderr)
    return out


def owner_rules_digest(text):
    """SHA-256 hex digest of the rendered owner rules text."""
    return hashlib.sha256(text.encode("utf-8", "surrogateescape")).hexdigest()


def _write_owner_rules_digest(sid, value):
    path = owner_rules_digest_path()
    try:
        os.makedirs(common.FD, exist_ok=True)
    except OSError as exc:
        print(f"foreman: could not save owner rules digest ({path}): {exc}", file=sys.stderr)
        return False
    ok = writeatomic(path, f"{sid} {value}\n")
    if not ok:
        print(f"foreman: could not save owner rules digest ({path})", file=sys.stderr)
    return ok


def _read_owner_rules_digest():
    path = owner_rules_digest_path()
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            return f.read().strip(), ""
    except FileNotFoundError:
        return "", ""
    except OSError as exc:
        return "", f"could not read owner rules digest ({path}): {exc.strerror or exc}"


def _try_locked(fn, *args):
    # A caller holding waiter.lock (waiter.sh) must never block on claim.lock (foreman off/claim holds claim.lock
    # while signaling the waiter and waiting for waiter.lock), matching native.py's tick path.
    fd = common_claim._lockfile(os.path.join(common.FD, "claim.lock"), 0)
    if fd is None:
        return None
    try:
        return fn(*args)
    finally:
        os.close(fd)


def _record_owner_rules_locked(sid, value, keep_digest=None, keep_any=False):
    if not common.foreman(sid):
        return False
    if keep_digest is not None or keep_any:
        saved, err = _read_owner_rules_digest()
        if not err and ((keep_digest is not None and saved == f"{sid} {keep_digest}")
                        or (keep_any and saved.startswith(sid + " "))):
            return True
    return _write_owner_rules_digest(sid, value)


def record_owner_rules(sid, text, *, locked=False):
    """Record the digest of the owner rules last given to sid beside the Foreman's mark."""
    if not sid or not text:
        return False
    value = owner_rules_digest(text)
    if locked:
        return _record_owner_rules_locked(sid, value)
    res = common.locked(_record_owner_rules_locked, sid, value)
    if res == 1 and not isinstance(res, bool):
        print(f"foreman: could not lock claim.lock to save owner rules digest ({common.FD}/claim.lock)", file=sys.stderr)
        return False
    return res


def record_owner_rules_pending(sid, *, locked=False, keep_digest=None, keep_any=False):
    """Mark sid as needing owner rules at the next prompt/wake (used when an embedded start overflows)."""
    if not sid:
        return False
    if locked:
        return _record_owner_rules_locked(sid, OWNER_RULES_PENDING, keep_digest, keep_any)
    res = common.locked(_record_owner_rules_locked, sid, OWNER_RULES_PENDING, keep_digest, keep_any)
    if res == 1 and not isinstance(res, bool):
        print(f"foreman: could not lock claim.lock to save owner rules digest ({common.FD}/claim.lock)", file=sys.stderr)
        return False
    return res


def _owner_rules_meta_path(name, pattern, label):
    """Resolve an owner-rules metadata basename strictly inside common.FD, rejecting paths and symlinks."""
    if not isinstance(name, str) or not name or "/" in name or "\\" in name or "\0" in name:
        return "", f"invalid {label} ({name!r}): expected a basename inside {common.FD}"
    if not pattern.fullmatch(name):
        return "", f"invalid {label} ({name!r}): unexpected filename"
    fd_real = os.path.realpath(common.FD)
    path = os.path.join(fd_real, name)
    if os.path.dirname(path) != fd_real or os.path.islink(path):
        return "", f"invalid {label} ({name!r}): path escapes {common.FD}"
    return path, ""


def _read_json_nofollow(path):
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    with os.fdopen(fd, encoding="utf-8") as f:
        return json.load(f)


def _read_refused_stops():
    path = os.path.join(common.FD, "refused-stops")
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            return {line for line in f.read().split("\n") if line}, ""
    except FileNotFoundError:
        return set(), ""
    except OSError as exc:
        return set(), f"could not read refused stops ({path}): {exc.strerror or exc}"


def _valid_rules_meta(data, sid=None):
    if not (isinstance(data, dict)
            and all(isinstance(data.get(k), str) for k in ("sid", "want", "base"))
            and bool(data["sid"]) and bool(data["want"])
            and isinstance(data.get("stop", ""), str)
            and (sid is None or data["sid"] == sid)):
        return False
    if "legacy" in data:
        if not isinstance(data["legacy"], bool):
            return False
        if data["legacy"]:
            wakes = data.get("wakes")
            if not (isinstance(wakes, list)
                    and all(isinstance(w, str) and "/" not in w and "\\" not in w and "\0" not in w
                            and w.endswith(".wake") for w in wakes)):
                return False
    return True


def _unlink_quiet(path, label):
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    except OSError as exc:
        print(f"foreman: could not remove {label} ({path}): {exc}", file=sys.stderr)


def _legacy_session_pid(sid):
    env_pid = os.environ.get("CONVEYOR_FOREMAN_SESSION_PID", "")
    if re.fullmatch(r"[1-9][0-9]*", env_pid):
        return env_pid
    fields = common._read(os.path.join(common.FD, "waiter.pid")).partition("\n")[0].split()
    if len(fields) >= 4 and fields[3] == sid and re.fullmatch(r"[1-9][0-9]*", fields[2]):
        return fields[2]
    return "0"


def _pending_wakes():
    try:
        return sorted(n for n in os.listdir(os.path.join(common.FD, "pending")) if n.endswith(".wake"))
    except OSError:
        return []


def _resolve_owner_rules_sent(sid, saved, *, include_sent=True):
    """Apply accepted owner-rules delivery records (confirmed, and outside deferred Stop delivery, sent) onto
    owner-rules-digest so reverts and interrupted wakes reflect the rules the session actually received."""
    try:
        names = os.listdir(common.FD)
    except FileNotFoundError:
        return saved, ""
    except OSError as exc:
        return saved, f"could not list owner rules state ({common.FD}): {exc.strerror or exc}"
    prefixes = (f"owner-rules.confirmed-{sid}.", f"owner-rules.sent-{sid}.") if include_sent else (f"owner-rules.confirmed-{sid}.",)
    entries = sorted(n for n in names if n.startswith(prefixes) and OWNER_RULES_SENT_RE.fullmatch(n))
    if not entries:
        return saved, ""
    refused = set()
    if any(n.startswith("owner-rules.sent-") for n in entries):
        refused, err = _read_refused_stops()
        if err:
            return saved, err
    fd_real = os.path.realpath(common.FD)
    pdir = os.path.join(fd_real, "pending")
    sent_stop = None
    for name in entries:
        path = os.path.join(fd_real, name)
        if os.path.dirname(path) != fd_real or os.path.islink(path):
            continue
        try:
            data = _read_json_nofollow(path)
        except FileNotFoundError:
            continue
        except (OSError, ValueError) as exc:
            print(f"foreman: could not read pending owner rules digest ({path}): {exc}", file=sys.stderr)
            continue
        if not _valid_rules_meta(data, sid=sid) or data["base"] != saved:
            continue
        if name.startswith("owner-rules.sent-"):
            if data.get("legacy") is True:
                suffix = name.split(".sent-", 1)[1]
                if not any(os.path.exists(os.path.join(pdir, f"{w}.sent-{suffix}")) for w in data["wakes"]):
                    _unlink_quiet(path, "undelivered legacy owner rules digest")
                    continue
                if sent_stop is None:
                    sent_stop = common._read(os.path.join(common.FD, "sent-stop")).strip()
                stop = sent_stop
            else:
                stop = data.get("stop", "")
            if stop and stop in refused:
                _unlink_quiet(path, "refused owner rules digest")
                continue
        if not _write_owner_rules_digest(sid, data["want"]):
            return saved, f"could not save owner rules digest ({owner_rules_digest_path()})"
        _unlink_quiet(path, "committed owner rules digest")
        saved = f"{sid} {data['want']}"
    return saved, ""


def _owner_rules_update_locked(sid, defer_path=None, stop_key="", write_digest=True,
                               rules_path=None, only_if_tracked=False):
    if not common.foreman(sid):
        return ""
    if not only_if_tracked:
        text, err = owner_rules_read(path=rules_path)
        if err:
            print(f"foreman: {err}", file=sys.stderr)
            return f"# WARNING: {err}"
        want_digest = owner_rules_digest(text)
        want = f"{sid} {want_digest}"
    saved, err = _read_owner_rules_digest()
    if err:
        print(f"foreman: {err}", file=sys.stderr)
        return f"# WARNING: {err}"
    # Resolve confirmed records (and unrefused sent records outside deferred Stop delivery) before comparing to
    # want, so reverting to an earlier pin after an interrupted wake still delivers the reverted rules.
    saved, err = _resolve_owner_rules_sent(sid, saved, include_sent=defer_path is None)
    if err:
        print(f"foreman: {err}", file=sys.stderr)
        return f"# WARNING: {err}"
    if only_if_tracked:
        if not saved.startswith(sid + " "):
            return ""
        text, err = owner_rules_read(path=rules_path)
        if err:
            print(f"foreman: {err}", file=sys.stderr)
            return f"# WARNING: {err}"
        want_digest = owner_rules_digest(text)
        want = f"{sid} {want_digest}"
    if saved == want:
        return ""
    # Unknown prior digest (absent, another sid, or pending) cannot prove the session holds the current rules, so
    # deliver them once instead of silently seeding and keeping outdated rules after an upgrade.
    if defer_path:
        meta = json.dumps({"sid": sid, "want": want_digest, "base": saved, "stop": stop_key}) + "\n"
        if not writeatomic(defer_path, meta, mode=0o600):
            err = f"could not save pending owner rules digest ({defer_path})"
            print(f"foreman: {err}", file=sys.stderr)
            return f"# WARNING: {err}"
    elif write_digest:
        _write_owner_rules_digest(sid, want_digest)
    else:
        sent_path = os.path.join(common.FD, f"owner-rules.sent-{sid}.{_legacy_session_pid(sid)}")
        meta = json.dumps({"sid": sid, "want": want_digest, "base": saved, "stop": "",
                           "legacy": True, "wakes": _pending_wakes()}) + "\n"
        if not writeatomic(sent_path, meta, mode=0o600):
            err = f"could not save pending owner rules digest ({sent_path})"
            print(f"foreman: {err}", file=sys.stderr)
            return f"# WARNING: {err}"
    return OWNER_RULES_REPLACED + text


def _commit_owner_rules_locked(sid, want, base):
    if not common.foreman(sid):
        return "drop"
    saved, err = _read_owner_rules_digest()
    if err:
        print(f"foreman: {err}", file=sys.stderr)
        return "retry"
    if saved != base:
        return "drop"
    return "drop" if _write_owner_rules_digest(sid, want) else "retry"


def owner_rules_update(sid, *, locked=False):
    """The replacement owner rules text when it differs from the digest last given to sid, else ""."""
    if not sid:
        return ""
    if locked:
        return _owner_rules_update_locked(sid)
    res = common.locked(_owner_rules_update_locked, sid)
    if res == 1:
        err = f"could not lock claim.lock to check owner rules ({common.FD}/claim.lock)"
        print(f"foreman: {err}", file=sys.stderr)
        return f"# WARNING: {err}"
    return res


def _lock_owner_rules(wait, fn, *args):
    if wait:
        res = common.locked(fn, *args)
        if res == 1 and not isinstance(res, bool):
            return None
        return res
    return _try_locked(fn, *args)


def _rules_file_path(rules_file):
    if not rules_file or not os.path.isabs(rules_file) or os.path.basename(rules_file) != "owner-rules.md":
        return None, f"invalid owner rules file path ({rules_file})"
    if os.path.islink(rules_file):
        return None, f"owner rules file path cannot be a symlink ({rules_file})"
    return rules_file, ""


def rules_update_cmd(sid, defer_name=None, stop_key="", wait=False, rules_file=None, if_tracked=False):
    """foreman.sh rules-update <sid> [--defer <name>] [--stop <key>] [--rules-file <path>] [--if-tracked] [--wait]:
    emit updated owner rules once for waiter.sh wakes or shim.sh fallback on older pinned engines. Without --defer or
    --if-tracked (older #4979 waiters), leave owner-rules-digest unchanged so a Stop refusal cannot lose the update,
    and save owner-rules.sent-<sid>.<spid> with the pending wakes so an accepted wake interrupted before the next
    Stop does not repeat them. Without --wait, acquire claim.lock non-blockingly; return non-zero with a warning if
    the lock is busy."""
    if not sid:
        return 0
    defer_path = None
    if defer_name is not None:
        defer_path, err = _owner_rules_meta_path(defer_name, OWNER_RULES_PENDING_RE, "pending owner rules digest")
        if err:
            print(f"foreman: {err}", file=sys.stderr)
            return 2
    rules_path = None
    if rules_file is not None:
        rules_path, err = _rules_file_path(rules_file)
        if err:
            print(f"foreman: {err}", file=sys.stderr)
            return 2
    write_digest = defer_path is not None or if_tracked
    out = _lock_owner_rules(wait, _owner_rules_update_locked, sid, defer_path, stop_key, write_digest,
                            rules_path, if_tracked)
    if out is None:
        err = f"could not lock claim.lock to check owner rules ({common.FD}/claim.lock)"
        print(f"foreman: {err}", file=sys.stderr)
        run.out(f"# WARNING: {err}\n")
        return 1
    if out:
        run.out(out if out.endswith("\n") else out + "\n")
    return 0


def rules_commit_cmd(meta_name, wait=False):
    """foreman.sh rules-update --commit <name> [--wait]: CAS-commit a delivered owner rules digest inside common.FD."""
    meta_path, err = _owner_rules_meta_path(meta_name, OWNER_RULES_SENT_RE, "pending owner rules digest")
    if err:
        print(f"foreman: {err}", file=sys.stderr)
        return 2
    try:
        data = _read_json_nofollow(meta_path)
    except (OSError, ValueError) as exc:
        print(f"foreman: could not read pending owner rules digest ({meta_path}): {exc}", file=sys.stderr)
        return 1
    if not _valid_rules_meta(data):
        print(f"foreman: invalid pending owner rules digest ({meta_path})", file=sys.stderr)
        return 1
    res = _lock_owner_rules(wait, _commit_owner_rules_locked, data["sid"], data["want"], data["base"])
    if res is None:
        print(f"foreman: could not lock claim.lock to commit owner rules digest ({common.FD}/claim.lock)", file=sys.stderr)
        return 1
    return 0 if res == "drop" else 1


def rules_update_args(args):
    """Parse rules-update flags strictly; returns (mode, spec) or None."""
    if not args:
        return None
    if args[0] == "--commit":
        if len(args) == 2 and args[1]:
            return ("commit", (args[1], False))
        if len(args) == 3 and args[1] and args[2] == "--wait":
            return ("commit", (args[1], True))
        return None
    sid = args[0]
    if not step.valid_id(sid):
        return None
    defer_name, stop_key, wait, rules_file, if_tracked, i = None, None, False, None, False, 1
    while i < len(args):
        flag = args[i]
        if flag == "--wait" and not wait:
            wait = True
            i += 1
        elif flag == "--defer" and defer_name is None and i + 1 < len(args) and args[i + 1]:
            defer_name = args[i + 1]
            i += 2
        elif flag == "--stop" and stop_key is None and i + 1 < len(args):
            stop_key = args[i + 1]
            i += 2
        elif flag == "--rules-file" and rules_file is None and i + 1 < len(args) and args[i + 1]:
            rules_file = args[i + 1]
            i += 2
        elif flag == "--if-tracked" and not if_tracked:
            if_tracked = True
            i += 1
        else:
            return None
    if stop_key is not None and defer_name is None:
        return None
    if (rules_file is not None or if_tracked) and defer_name is not None:
        return None
    return ("update", (sid, defer_name, stop_key or "", wait, rules_file, if_tracked))


def rules_update_main(args):
    mode, spec = rules_update_args(args)
    if mode == "commit":
        return rules_commit_cmd(*spec)
    return rules_update_cmd(*spec)


def _rules_wait_timeout():
    try:
        lock_wait = float(common._env("CONVEYOR_FOREMAN_LOCK_WAIT", "30"))
    except ValueError:
        lock_wait = 30.0
    return max(10.0, lock_wait + 15.0)


def rules():
    """The rules hook (SessionStart, beside start): the Foreman session's rules.md, as an output of its own, so it
    never shares the start's limit. A marked Foreman gets its rules at once without waiting for start; otherwise it
    waits until the session is marked or start has ended (await_start, covering start's claim.lock wait). A session
    that is not the Foreman gets nothing."""
    if run.SID and not common.foreman(run.SID):
        await_start(run.SID, stop_if=lambda: common.foreman(run.SID), timeout=_rules_wait_timeout())
    if common.foreman(run.SID):
        owner, err = owner_rules_read()
        if err:
            print(f"foreman: {err}", file=sys.stderr)
            run.out(f"# WARNING: {err}\n" + rules_text(run.RULES_LIMIT, _owner=""))
            record_owner_rules_pending(run.SID)
        else:
            run.out(rules_text(run.RULES_LIMIT, _owner=owner))
            record_owner_rules(run.SID, owner)
    return 0


def rules_text(limit, terminal=False, _owner=None):
    """rules.md in at most limit bytes: whole, or cut at a whole line with a line that names the file and says to Read
    the rest. Nothing for a missing or empty file. The plugin's own rules on working with the owner (owner-rules.md,
    beside foreman.sh) come first, whole, and the limit left for rules.md is what they leave."""
    r, out = common.FD + "/rules.md", ""
    owner = owner_rules_text(terminal) if _owner is None else _owner
    if owner:
        out = owner
        limit -= run.nb(out)
    if not run.size(r):
        return out
    name = os.path.basename(r) if terminal else r
    head, n = f"# {name} (this project's Foreman rules)", run.size(r)
    out += f"\n{head}\n"
    if run.nb(head) + 2 + n <= limit:
        return out + run.cat(r)
    tail = f"[cut to fit {limit} bytes, {n} in the file; Read the rest from {name}]\n"
    return out + run.head(r, limit - run.nb(head + tail) - 2) + tail


# --- the start's text -----------------------------------------------------------------------------------------------

def context_read(path):
    """The line that stands for a file part that did not fit; "" for a file with no text."""
    return f"\n# {path} {FIT}: Read {path} now, before you act." if run.size(path) else ""


def context_head(terminal=False):
    """The fixed text of the start, and a warning when the DONE items of state.md were not archived."""
    s, q = state_file(), fq()
    # The manual's root: the folder above the conveyor/ of the engine that runs this Foreman (the checkout here, the
    # install folder of that version elsewhere), so the line names the pages of the version the project runs.
    root = os.path.dirname(common.CODE)
    # A plugin problem: in the plugin's own repository (plugin_home) the Foreman files it there itself, as any issue it
    # files, and its line names the issue (stop.py refuses one that does not); elsewhere the owner files it.
    if common.plugin_home():
        plug = ("# A suspected defect in Conveyor itself: this project is the plugin's own repository, so file it here at "
                "once, held, and say it on its own line, \"Plugin problem (for the conveyor-belt repo): <the command or "
                "step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card "
                "<card>, evidence <path>, filed as #<n>\"; a cause you checked goes in <what it did> with where you "
                "checked it.")
    else:
        plug = ("# A suspected defect in Conveyor itself needs the owner (only they can fix or file it in the plugin's "
                "repository): say it on its own line, \"Plugin problem (for the conveyor-belt repo): <the command or "
                "step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card "
                "<card>, evidence <path>\"; a cause you checked goes in <what it did> with where you checked it.")
    picker = "ask" if terminal else "AskUserQuestion"
    folder = "" if terminal else common.FD + "/"
    state = os.path.basename(s) if terminal else s
    procedure = "use read for procedures" if terminal else f"run {q} procedures"
    post = "note (ask true, options)" if terminal else f"{q} note <card> --ask <question> --options <file>"
    out = (
        f"# Foreman mode: you are {common.NAME}, the Foreman of this project. File cards, watch Conveyor, clear blocked "
        "cards the same turn; ask only what \"Still ask the owner\" or rules name; never build or answer for them.\n"
        f"# You are the Foreman of {names() or 'this project'} only; never read or change another project's Foreman "
        "folder or memory.\n"
        "# Filing: file issues only in your own projects, held; release it (conveyor.sh control release <issue>, in "
        "that issue's project record) only once the owner has said yes. File an issue about a test file with "
        f"{q} ask <project> testissue <test file> <title> <body> (each ask <project> below starts with that path too), "
        "so the issue starts held where the record is (rules.testissues false: a held card, released by its card ID). "
        "For a test failure blocking cards on main, start the title with 'Fix tests on main' and describe the failure "
        "after it. Reserve 'Fix ... on main' for these repairs so they can start when all slots are full. "
        "An order from the owner, or a release's fix card (card --release <version>): ask <project> card <title> "
        "<body>, held.\n"
        f"# Ask the owner only by the picker ({picker}), never by a question in your reply.\n"
        "# You get each blocked card first: look at it at once and fix what the standing yes allows. Else post the "
        f"question with {post}, two to four answers, one recommended, each with one step that does the whole job. A good "
        "answer names the instruction or the limit that removes the block; a plain retry is not one. After 10 minutes "
        "with no note or question the card goes to the owner.\n"
        f"# Procedures: {procedure} \"<section>\" (the section for that step) and follow what it prints before "
        "you run conveyor.sh release-run or take a blocked card, when conveyor.sh setup pack-commit (in a project's main "
        "checkout) does not print ok:, on a wake that a card waits for main to change or on another card, on a wake that a push is blocked or went through (a "
        "push wake), on a wake that a push is slow or landed work waits, before you file an issue, and on a \"no live benefit\" hold.\n"
        f"# Manual, in {root}: docs/foreman.md, docs/commands.md, docs/releases.md, conveyor/README.md; release notes: "
        "docs/releases/<version>.md. Read it before you search the code or its history.\n"
        "# A wake (a watcher's message) gets a reply of what needs the owner, the \"Done without asking\" line for each "
        "act since your last reply, and on a push wake the one push line the procedures give; when none of these is "
        "owed, reply Idle.\n"
        f"{plug}\n"
        "# Check status with conveyor.sh foreman status, not your own snapshot reads. Run a command that ends in under 2 "
        "minutes in the foreground, several checks in one command; start a background command only for a long run. "
        "Read an image (a screenshot, a GIF frame) only when the owner asks or a check needs it.\n"
        f"# To be woken when a card's issue lands, append its number to {folder}await-<project>.txt (append only; "
        "-<n> ends a wait); not for a batch, which the idle wake (\"Conveyor is idle\") awaits.\n"
        f"# Your saved state is {state}: keep it current, its open lines under {run.CAP} bytes; begin the line of a finished "
        "item with \"- DONE\" to archive it at the next stop.\n")
    if not terminal and pitfalls_due(s):
        out += (f"# Pitfalls: your saved state has no pitfalls item or one older than 7 days: {procedure} "
                "\"Findings that repeat\" and follow it.\n")
    if terminal:
        out += "# Use read for evidence. Use root D for notes and only the file name for edit.\n"
    else:
        bline = browser_line()
        out += bline
        steps = mockup_steps_line(bool(bline))
        if steps:
            out += f"# {steps}\n"
    # An empty state.md still runs archive: only archive reports a late write kept beside it.
    if os.path.exists(s):
        rc, err = _sh(["python3", "-I", common.FHERE + "/archive.py", s], merge=True)
        if rc != 0:
            out += f"# WARNING: the DONE items of {state} were not archived: {run.sub(err).rsplit(chr(10), 1)[-1]}\n"
    return out


def context_notes(room, terminal=False):
    """In the plugin's own repository (plugin_home), each noted plugin problem that names no issue (no "filed as
    #<n>"), so an older one is not lost, with the line that marks it filed: in the form, its own text (between its card
    and its evidence) with the note's card and evidence fields after it, unless the text already ends with them; said,
    it removes that note (plugin_notes.py). When one note fits, all of it, notices too, is kept in room bytes: whole
    notes that fit, then a line to Read the file for the rest (bug: 30 notes made the words hook's output 22,000
    characters). With no room for one note, only one short line to Read the file, which is not kept in room and is
    printed even when room is 0 (bug: the notices alone went over)."""
    if not common.plugin_home():
        return ""
    f = common.FD + "/plugin-bugs.md"
    filed = filed_note()
    notes = [x for x in run.sub(run.cat(f)).split("\n") if x.startswith("- ") and not filed.search(x)]
    if not notes:
        return ""
    n = len(notes)
    warn = (f"# WARNING: plugin problems noted in {f} with no issue number yet: for each one, first search this "
            "repository's issues, open and closed, for one that already reports it (the owner may have filed it); file "
            "it now only when none does. Then say the line under it with that issue's number, word for word, so the "
            "entry is marked filed.")

    def more(k):
        return (f"# {k} more such notes {_fit(terminal)}: Read {f} now. For each note in it with no \"filed as #<n>\", the line to "
                "say is \"Plugin problem (for the conveyor-belt repo): <its text>, card <its card>, evidence <its "
                "evidence>, filed as #<n>\", with the note's text, card and evidence word for word (no card and evidence "
                "a second time when its text already ends with them).\n")

    every = run.sub(more(n))  # with all notes' count: the real line is never longer
    out, shown = "", 0
    for x in notes:
        t = x
        m = re.fullmatch(r"- [^ ]* · card ([^ ]*) · (.*) · evidence: (.*)", x)
        if m:
            t, tail = m.group(2), f", card {m.group(1)}, evidence {m.group(3)}"
            if not t.endswith(tail):
                t += tail
        row = f"{x}\n  Plugin problem (for the conveyor-belt repo): {t}, filed as #<n>"
        # The last note needs no "more" line after it; any other leaves room for one.
        if run.nb(f"{warn}\n{out}{row}\n{'' if shown + 1 == n else every}") > room:
            break
        out += row + "\n"
        shown += 1
    if not shown:
        return (f"# WARNING: {n} plugin problems noted in {f} have no issue number yet, and did not fit in this start: "
                "Read it now, and for each one search this repository's issues for one that reports it, file it only "
                "when none does, then say its line in the form above with that issue's number.\n")
    return f"{warn}\n{out}" + ("" if shown == n else more(n - shown))


def context_mid(checks=None):
    """The rest of the start: auto's rules, the standing kinds of each record, the old-engine warning, and the blank
    line the live summary comes after."""
    out = ""
    # Auto's rules while it is on (`conveyor.sh auto rules`): the mode is this machine's, set by /conveyor-belt:auto here.
    rc, t = _sh(["bash", common.ENGINE, "auto", "rules"])
    if rc == 0:
        out += "\n" + run.sub(t) + "\n" if run.sub(t) else ""
    else:
        out += "# WARNING: auto's rules could not be read (conveyor.sh auto rules failed).\n"
    # The standing kinds of routine yes each record's pack turns on, with their limits (`conveyor.sh auto standing`,
    # lib/standing.sh), asked of the record as the live summary asks it (over ssh when the host file names a host), so
    # a kind the Board turns on or off in the host's pack counts here; one warning line for a record whose kinds cannot
    # be read, so none of its kinds is taken. The rules' commands run by `foreman.sh ask <repo>` (main.ask_cmd), from
    # this machine, so they reach the record on its host, not the host's engine path here.
    for repo, main in common.mine(quiet=True) or []:
        how = f"CONVEYOR_MAIN={bashq(common.CONVEYOR_MAIN)} {fq()} ask {repo}"
        rc, t = ask(repo, main, "auto", "standing", how, limit=10, capture=True, err=None, envs={"ASK_LIMIT": "10"})
        if rc == 0:
            out += f"\n# {repo}\n{run.sub(t)}\n" if run.sub(t) else ""
        else:
            out += (f"# WARNING: the standing kinds of routine yes of {repo} could not be read (conveyor.sh auto "
                    "standing failed), so take none without asking.\n")
    out += stale() if checks is None else checks
    return out + "\n"


def stale():
    rc, t = _sh(["bash", common.ENGINE, "take", "stale"])
    if rc == 0 and run.sub(t):
        return f"# WARNING: {run.sub(t)}\n"
    return ""


def _tiers(st, stl, rdl, own):
    """context's tiers: what the state and rules need beyond the lines that may stand for them, best first; none with
    --rules-apart."""
    i = (run.nb(st + "\n") if st else 0) - run.nb(f"{stl}\n{rdl}\n\n")
    tiers = [i + run.nb(rules_text(run.CTX_LIMIT)), i + own]
    if own:
        tiers.append(own - len(rdl) - 2)
    return tiers


def _rest(mid):
    """Writes mid, auto's rules and the standing kinds, to start-rest.md: whether it did."""
    t = f"{common.FD}/start-rest.md.{os.getpid()}"
    try:
        with open(t, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(mid)
        os.replace(t, common.FD + "/start-rest.md")
    except OSError:
        return False
    return True


def terminal_text(checks):
    """Build start first so state reflects its archive."""
    return {"start": context(checks), "rules": rules_text(run.RULES_LIMIT, terminal=True),
            "state": state_text(state_file(), terminal=True)}


def _subagent_warning():
    model = common.subagent_model()
    if not isinstance(model, str) or model == "inherit" or not common.MODEL_NAME.fullmatch(model):
        return ""
    try:
        env = json.loads(run.cat(common.FD + "/settings.json"))["env"]
    except (ValueError, KeyError, TypeError):
        return ""
    if isinstance(env, dict) and "CLAUDE_CODE_SUBAGENT_MODEL" not in env and common.subagent_model_missing(model):
        return (f"# WARNING: The project's Claude models do not include {model}. "
                "Subagents use the Foreman's model.\n")
    return ""


def _start_parts(checks):
    terminal = checks is not None
    lw = launcher()  # a launcher not made: the start says so first
    head = (f"# WARNING: {lw}\n" if lw else "") + _subagent_warning() + run.sub(context_head(terminal))
    mid = context_mid(checks)
    if terminal:
        for line in (head + "\n" + mid).splitlines():
            if line.startswith("# WARNING:"):
                print(line)
    return head, mid


def context(checks=None, record_sid=None):
    """The start's text, as foreman.sh start gives it (the module's text says how its parts share CTX_LIMIT)."""
    terminal = checks is not None
    rules_apart = terminal or run.RULES_APART
    state_apart = terminal or run.STATE_APART
    nb, fd = run.nb, common.FD
    own_rules = common.FHERE + "/owner-rules.md"
    # Without --rules-apart the owner rules come in this output too, so the saved state yields room for them.
    own = run.size(own_rules) + 1 if not rules_apart and run.size(own_rules) else 0
    # mid keeps the blank line context_mid ends with, which comes before the live summary.
    head, mid = _start_parts(checks)
    # The lines that may stand for the state and owner rules below, which the room keeps space for; after head's
    # archive. With --state-apart the state hook (state) sends state.md and its warning, so neither is here.
    stl = "" if state_apart else run.sub(context_state_warn() + context_read(state_file()))
    rdl = ""
    if own:
        both = run.size(fd + "/rules.md") > 0
        rdl = (f"# {own_rules}{' and ' + fd + '/rules.md' if both else ''} {FIT}: Read {'both' if both else 'it'} now, "
               "before you act.")
    # Without --rules-apart, what the state and rules need beyond those lines, best first (tiers): state, owner rules
    # and rules.md; state and owner rules; owner rules. The live summary gets what the rest, those lines and the best
    # tier that fits (res; tier(<bytes>) gives its place) leave, up to LIVE_CAP, less the shortest notes list
    # (context_notes(0)) and live()'s cut line (lcut), printed at any cap. If under 0, or if a better tier then fits,
    # auto's rules and the standing kinds go to start-rest.md, named by a Read line. Bug: a start over the limit, or the
    # state or rules.md swapped or cut.
    st = "" if state_apart else run.sub(context_state())
    tiers = [] if rules_apart else _tiers(st, stl, rdl, own)

    def tier(x):
        return next((k for k, t in enumerate(tiers) if t <= x), len(tiers))

    lcut = len(f"[live summary cut at {run.LIVE_CAP} bytes]") + 1

    def room_of(m):
        room = run.CTX_LIMIT - nb(f"{head}\n{m}{stl}\n{rdl}\n\n")
        return room, room - nb(context_notes(0, terminal)) - 1 - lcut

    mrd = (f"\n# {fd}/start-rest.md (auto's rules and the standing kinds of routine yes) {_fit(terminal)}: Read it now, before "
           "you act.\n\n")
    room, cap = room_of(mid)
    if (cap < 0 or tier(cap + nb(mid) - nb(mrd)) < tier(cap)) and _rest(mid):
        mid = mrd
        room, cap = room_of(mid)
    res = (tiers + [0])[tier(cap)]
    cap = max(min(cap - res + lcut, run.LIVE_CAP), 0)
    lv = run.sub("".join(x + "\n" for x in live(cap)))
    if terminal:
        print(lv, flush=True)
    mid += lv
    notes = run.sub(context_notes(room - res - nb(lv + "\n") - 1, terminal))
    if notes:
        head += "\n" + notes
    if nb(f"{head}\n{mid}\n{st}\n") > run.CTX_LIMIT - own:
        st = stl
    left = run.CTX_LIMIT - nb(f"{head}\n{mid}\n{st}\n")
    out, rd = "", ""
    # The fixed text and the rest alone may leave no room for the owner rules: a Read line stands for them, and for
    # this project's rules.md too when it has text (rules_text, which would name it, is not reached), never a start
    # over the limit.
    if own > 0 and left < own:
        rd = rdl
        out += rd + "\n\n"
    out += f"{head}\n{mid}\n" + (st + "\n" if st else "")
    target = run.SID if record_sid is None else record_sid
    if rules_apart or rd:
        if not rules_apart and rd and own > 0:
            owner, err = owner_rules_read()
            if err:
                record_owner_rules_pending(target, keep_any=True)
            else:
                record_owner_rules_pending(target, keep_digest=owner_rules_digest(owner))
        return out
    owner, err = owner_rules_read()
    if err:
        print(f"foreman: {err}", file=sys.stderr)
        out += f"# WARNING: {err}\n" + rules_text(left, _owner="")
        record_owner_rules_pending(target, keep_any=True)
        return out
    out += rules_text(left, _owner=owner)
    record_owner_rules(target, owner)
    return out
