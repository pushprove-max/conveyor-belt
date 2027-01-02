# SPDX-License-Identifier: Apache-2.0
"""The functions the claim of the Foreman's role uses, ported from conveyor/foreman/lib.sh (and marks.sh) by the same
names: the launcher file (launcher), the wait for the session's start (await_start), the list of former Foremen
(forget, told), the claim itself (claim, claim_, claude_rec) and the session marks the shim reads (markfile, markindex,
markdrop). Bash still has launcher and await_start in lib.sh for commands/auto.sh and markfile and markindex in
marks.sh for waiter.sh. Only Python has markdrop. The globals are common.py's (common.init).
former: one line per session that lost the role: "<id>" after a takeover or "<id> off" after off, then
"<id> warned" when eligible to reclaim on a prompt, otherwise "<id> told". Only a claim removes the line."""
import fcntl
import os
import re
import secrets
import signal
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

from ..snapshot.jqv import enc
from ..snapshot.timesplan import bashq
from . import common

T0 = time.time()  # when this run began: await_start reads a start written in the 5 s before it, or since


def launcher_path():
    """LAUNCHER: the one command the start text gives for foreman.sh, the same path in every version of the engine."""
    return os.path.join(common._env("XDG_DATA_HOME", common._home() + "/.local/share"), "conveyor", "foreman.sh")


def fq():
    """The launcher's path as the start text gives it, quoted as printf %q quotes it."""
    return bashq(launcher_path())


# The launcher's text (lib.sh launcher): it runs foreman.sh of the engine the project runs, found as shim.sh finds it.
PIN = r'''  if jq -e .plugin.follow "$pack" > /dev/null 2>&1; then c=$(jq -er '.commit | select(type == "string" and test("^[0-9a-f]{40}$"))' "$main/.git/conveyor-engine.json" 2>/dev/null)
  else c=$(jq -er '.plugin.commit | select(type == "string" and test("^[0-9a-f]{40}$"))' "$pack" 2>/dev/null); fi'''

LAUNCHER_TEXT = r'''#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Conveyor's Foreman command (written by the Foreman's start): runs foreman.sh of the engine this project runs.
set -uo pipefail
main=${CONVEYOR_MAIN:-}
[ -n "$main" ] || { main=$(git -C "${CLAUDE_PROJECT_DIR:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && main=${main%/.git}; } || main=
pack=$main/.conveyor/project.json
[ -n "$main" ] && [ -f "$pack" ] || { echo "foreman.sh: run it in a Conveyor project's checkout, or set CONVEYOR_MAIN" >&2; exit 1; }
if jq -e '.plugin == null' "$pack" > /dev/null 2>&1; then e=$main/conveyor/foreman/foreman.sh
else
''' + PIN + r'''
  [ -n "${c:-}" ] || { echo "foreman.sh: $main has no Conveyor engine commit; run /conveyor-belt:setup" >&2; exit 1; }
  e=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$c/conveyor/foreman/foreman.sh
fi
[ -f "$e" ] || { echo "foreman.sh: the project's engine $e is not installed; run /conveyor-belt:setup" >&2; exit 1; }
CONVEYOR_MAIN=$main exec bash "$e" "$@"
'''


def launcher():
    """Makes LAUNCHER when it is missing or differs from this engine's text: made beside its place and moved in, so a
    run of it never reads half of it. "" when it is in place; else the failure's text, as the start says it."""
    path = launcher_path()
    bad = (f"foreman: {path} cannot be made new: the start's foreman.sh command may not run, or runs the launcher "
           "already there")
    return _install(path, LAUNCHER_TEXT, bad)


def agy_hook_launcher():
    return _hook_launcher("agy-hook.sh", r'''case $1 in
  Stop) echo '{"decision":""}' ;;
  PreToolUse) echo '{"decision":"allow"}' ;;
  *) echo '{}' ;;
esac
''')


def codex_hook_launcher():
    return _hook_launcher("codex-hook.sh", "echo '{}'\n")


def opencode_hook_launcher():
    return _hook_launcher("opencode-hook.sh", "")


def _hook_launcher(name, fallback):
    path = os.path.join(os.path.dirname(launcher_path()), name)
    text = r'''#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
input=$(cat)
cwd=$(jq -er '.cwd | strings | select(length > 0)' <<<"$input" 2>/dev/null) &&
  main=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && main=${main%/.git} || main=
pack=$main/.conveyor/project.json
root=
if [ -n "$main" ] && [ -f "$pack" ]; then
  # This global hook must never run a checkout's own script.
''' + PIN + r'''
  [[ $c =~ ^[0-9a-f]{40}$ ]] && root=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$c
fi
hook="$root/hooks/''' + name + r'''"
[ -z "$root" ] || [ ! -f "$hook" ] || exec bash "$hook" "$@" <<<"$input"
''' + fallback
    return path, _install(path, text, f"foreman: could not install {path}")


def _install(path, text, bad):
    d, base = os.path.split(path)
    try:
        os.makedirs(d, exist_ok=True)
        fd, t = tempfile.mkstemp(prefix=base + ".", dir=d)
    except OSError as e:
        return f"{bad}: {e.strerror or e}"
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode())
        try:
            with open(path, "rb") as f:
                same = f.read() == text.encode() and os.access(path, os.X_OK)
        except OSError:
            same = False
        if same:
            os.unlink(t)
        else:
            os.chmod(t, 0o755)
            os.replace(t, path)
    except OSError as e:
        try:
            os.unlink(t)
        except OSError:
            pass
        return f"{bad}: {e.strerror or e}"
    return ""


def await_start(sid, stop_if=None, timeout=10.0):
    """Waits, at most timeout s (default 10 s), until the session's start hook (foreman.sh start), which runs beside
    the caller, has written the session to $FD/started, read only when written in the 5 s before this run began or
    since, or until stop_if() returns True."""
    f = common.FD + "/started"
    steps = max(1, round(timeout / 0.2))
    for _ in range(steps):
        if stop_if and stop_if():
            return
        try:
            fresh = os.stat(f).st_mtime > int(time.time()) - (int(time.time() - T0) + 5)
        except OSError:
            fresh = False
        if fresh and common._read(f) == sid:
            return
        time.sleep(0.2)  # sleep: the poll of the file the session's start hook writes


def _rewrite(path, lines):
    """Writes lines (each with its newline) to path.new and moves it in; False when it could not."""
    try:
        with open(path + ".new", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.writelines(x + "\n" for x in lines)
        os.replace(path + ".new", path)
    except OSError:
        return False
    return True


def _lines(path):
    """The lines of the file, as awk reads them; [] when it does not read."""
    t = common._read(path, whole=True)
    return t.removesuffix("\n").split("\n") if t else []


def forget(sid):
    """Takes the session off former, the sessions that held the role and lost it."""
    f = common.FD + "/former"
    try:
        open(f, "a").close()
    except OSError:
        return False
    return _rewrite(f, [x for x in _lines(f) if (x.split() or [""])[0] != sid])


def told(sid):
    """Marks the session told, on former, that it lost the role; 0 once written."""
    f = common.FD + "/former"
    notices = {sid: sid + (" told" if common.terminal(sid) else " warned"), sid + " off": sid + " told"}
    return 0 if _rewrite(f, [notices.get(x, x) for x in _lines(f)]) else 1


def markfile(sid):
    """The session's file in MARKS (XDG_STATE_HOME's conveyor/foreman-marks), which the shim reads; None for an id
    that cannot name one."""
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", sid or ""):
        return None
    return os.path.join(common._env("XDG_STATE_HOME", common._home() + "/.local/state"), "conveyor", "foreman-marks", sid)


def markindex(sid):
    """Writes the session's file in MARKS, with FD; False when it cannot."""
    f = markfile(sid)
    if f is None:
        return True
    t = f"{f}.{os.getpid()}"
    try:
        os.makedirs(os.path.dirname(f), exist_ok=True)
        with open(t, "w", encoding="utf-8", errors="surrogateescape") as o:
            o.write(common.FD + "\n")
        os.replace(t, f)
    except OSError:
        try:
            os.unlink(t)
        except OSError:
            pass
        return False
    return True


def markdrop(old, new):
    """Takes away the old session's file once the mark has moved from it to new (empty: turned off), unless that file
    names another folder, where the old session was marked since."""
    f = markfile(old) if old and old != new else None
    if f is not None and common._read(f) == common.FD:
        try:
            os.unlink(f)
        except OSError:
            pass


def claude_rec(terminal=False):
    """Records the Claude process of the marked session in $FD/claude.pid (empty when none is found)."""
    try:
        with open(common.FD + "/claude.pid.new", "w", encoding="utf-8") as f:
            f.write("" if terminal else common.cc_pid() or "")
        os.replace(common.FD + "/claude.pid.new", common.FD + "/claude.pid")
    except OSError:
        return False
    return True


def claim(sid, observed=None):
    """Marks that session the Foreman under claim.lock; an empty id turns the role off. 0 once done."""
    return common.locked(claim_, sid or "", observed)


_terminal_fd = None
terminal_sid = ""


def _close_terminal():
    global _terminal_fd, terminal_sid
    if _terminal_fd is not None:
        os.close(_terminal_fd)
        _terminal_fd = None
        terminal_sid = ""


os.register_at_fork(after_in_child=_close_terminal)


@contextmanager
def terminal_claim(cli, observed):
    """Hold one fresh lock for the terminal's lifetime. Pass "" for an unoccupied role."""
    global _terminal_fd, terminal_sid
    if cli not in common.CLIENTS or _terminal_fd is not None or not isinstance(observed, str):
        raise ValueError("invalid Foreman terminal claim")
    inherited = os.environ.pop("CONVEYOR_FOREMAN_RELOAD_FD", "")
    sid = observed if inherited else f"fm-{cli}-{secrets.token_hex(16)}"
    os.makedirs(common.FD, exist_ok=True)
    path = f"{common.FD}/{sid}.lock"
    if inherited:
        fd = int(inherited)
        if not common.terminal(sid) or not os.path.samefile(fd, path) or not common.holds(sid):
            raise RuntimeError("The Foreman holder changed during reload.")
        os.set_inheritable(fd, False)
        _terminal_fd = fd
    else:
        _terminal_fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o600)
    try:
        fcntl.flock(_terminal_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if not inherited and common.locked(claim_, sid, observed, True) != 0:
            raise RuntimeError("Foreman claim failed. Check the current holder and try again.")
        terminal_sid = sid
        yield sid
    finally:
        if _terminal_fd is not None:
            _close_terminal()
            common.locked(lambda: common.terminal_live(sid, retire=True))


def _lockfile(path, wait):
    """flock on path (made when missing): held within wait seconds (0: at once). The fd once held, else None."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CREAT | os.O_CLOEXEC, 0o666)
    except OSError:
        return None
    try:
        if wait == 0:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        elif not common._flock_wait(fd, wait):
            os.close(fd)
            return None
    except OSError:
        os.close(fd)
        return None
    return fd


def _free(path, wait):
    """`flock [-n | -w <wait>] <path> true`: whether the lock was had (and let go at once)."""
    fd = _lockfile(path, wait)
    if fd is None:
        return False
    os.close(fd)
    return True


def _remark(sid):
    """The mark moves to sid (none for ""), and the session that held it goes on former: whether it did."""
    old = common.marked()
    if old and old != sid:
        if not forget(old):
            return False
        try:
            with open(common.FD + "/former", "a", encoding="utf-8", errors="surrogateescape") as f:
                f.write(old + ("\n" if sid else " off\n"))
        except OSError:
            return False
    if not forget(sid) or (sid and not markindex(sid)):
        return False
    try:
        with open(common.MARK + ".new", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(f"{sid} {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}\n" if sid else "")
        os.replace(common.MARK + ".new", common.MARK)
        if sid and os.environ.get("CONVEYOR_INTERACTIVE_CLI") == "agy":
            from . import native
            native.begin(sid)
        else:
            Path(common.FD, "delivery.json").unlink(missing_ok=True)
    except OSError:
        return False
    markdrop(old, sid)
    if old != sid:
        common.terminal_live(old, retire=True)
    return True


_ENGINE_COMMIT_SH = (
    'v=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions; '
    'case $e in "$v"/*/conveyor/conveyor.sh) c=${e%/conveyor/conveyor.sh}; c=${c##*/} ;; '
    '*) c=$(git -C "${e%/conveyor.sh}" rev-parse -q --verify HEAD 2>/dev/null) ;; esac; '
    '[ -f "$e" ] && [[ $c =~ ^[0-9a-f]{40}$ ]] && printf "%s\\n" "$c"'
)


def _engine_commit(engine_path):
    """40-hex commit SHA for engine_path (from versions/<sha>/... or its git HEAD), or None."""
    code_dir = os.path.dirname(os.path.realpath(engine_path))
    root = os.path.dirname(code_dir)
    versions = os.path.realpath(os.path.join(
        common._env("XDG_DATA_HOME", common._home() + "/.local/share"), "conveyor", "versions"))
    if os.path.dirname(root) == versions and re.fullmatch(r"[0-9a-f]{40}", os.path.basename(root)):
        return os.path.basename(root)
    head = common._out(["git", "-C", code_dir, "rev-parse", "-q", "--verify", "HEAD"])
    return head if head and re.fullmatch(r"[0-9a-f]{40}", head) else None


def _group_engines_error(records):
    """None when every group record matches common.ENGINE (by commit SHA over SSH, or by inode or commit SHA locally);
    else the user-facing refusal message."""
    mismatch = "foreman: set every project in the group to the same Conveyor engine before you try again."
    target = common.host_ssh()
    own = _engine_commit(common.ENGINE)
    if target:
        if not own:
            return "foreman: could not determine the local Conveyor engine commit before checking the group."
        script = " && ".join(f"({common.engine_at(main)} && {_ENGINE_COMMIT_SH})" for _, main in records)
        rc, out = common.askrun(script, limit=10, host=target)
        if rc in (124, 137, 255):
            return f"foreman: could not check group Conveyor engines on {target} (exit {rc})."
        commits = out.splitlines()
        if rc == 0 and len(commits) == len(records) and all(c == own for c in commits):
            return None
        return mismatch
    probe = (
        ' && [ -f "$e" ] && { if [ "$e" -ef "$1" ]; then true; '
        f'else c=$({_ENGINE_COMMIT_SH}); [ -n "$2" ] && [ "$c" = "$2" ]; fi; }}'
    )
    for _, main in records:
        if common._out(["bash", "-c", common.engine_at(main) + probe, "_", common.ENGINE, own or ""]) is None:
            return mismatch
    return None


def claim_(sid, observed=None, terminal=False, *, waiter_locked=False):
    """The claim (under claim.lock): the mark moves to sid (empty: the role off); the session that held it goes on
    former, and its waiter is stopped now, so its watchers exit before the new Foreman's waiter starts: two Foremen
    never run the same watchers. A claim by the session that holds the role replaces its Stop hook's waiter
    (_waiter_end). Refused while mine is not understood (groups): which folder is the Foreman's cannot be told then,
    and a mark in the wrong one would make a second Foreman. 0 once done."""
    if observed is not None and common.marked() != observed:
        print("foreman: the holder changed. Check who holds the role before you try again.", file=sys.stderr)
        return 1
    records = common.mine()
    if records is None or common.terminal(sid) != terminal:
        return 1
    if terminal and len(records) > 1:
        err = _group_engines_error(records)
        if err is not None:
            print(err, file=sys.stderr)
            return 1
    if not sid:
        try:
            Path(common.FD, "client.json").unlink(missing_ok=True)
        except OSError:
            return 1
    return _handoff(sid, terminal, waiter_locked)


def _handoff(sid, terminal, waiter_locked):
    transfer = terminal or common.terminal(common.marked())
    if not _remark(sid):
        return 1
    # The Claude process of the session just marked, so a /clear in it keeps the role (start.py cleared_).
    if not claude_rec(terminal):
        return 1
    if not waiter_locked and _waiter_stop(sid):
        return 1
    if transfer:
        from . import delivery, step
        try:
            delivery.transfer()
        except (OSError, step.Pause) as exc:
            print(f"foreman: could not recover pending wakes. {exc}", file=sys.stderr)
            return 1
    return 0


def _waiter_stop(sid):
    """claim_'s stop of the waiter that runs, unless it is the session's own (for its Stop hook): 0, or 1 when it
    did not stop."""
    # A waiter writes waiter.pid, then checks the mark (waiter.sh): one that wrote it after this read sees the new mark.
    # The session is the fourth field, or the third in a waiter.pid of an older engine's waiter (no session's process).
    try:
        with open(common.FD + "/waiter.pid", encoding="utf-8", errors="surrogateescape") as f:
            w = f.readline().split(None, 3) + ["", "", "", ""]
    except OSError:
        return 0
    pid, w3, wsid = w[0], w[2], w[3].strip()
    return _waiter_end(sid, pid, wsid or ("" if re.fullmatch(r"[0-9]+", w3) else w3))


def _waiter_birth_matches(pid, lines, written):
    # macOS ps puts spaces after lstart; the waiter writes it trimmed (waiter.sh started()): compare it trimmed.
    birth = (common._out(["ps", "-o", "lstart=", "-p", pid]) or "").strip()
    if not birth:
        return None
    if len(lines) != 1:
        return birth == lines[1] if len(lines) == 2 and lines[1] else None
    # A legacy waiter must already have been running when it wrote its one-line record.
    try:
        return time.mktime(time.strptime(birth)) <= written
    except (ValueError, OverflowError):
        return False


def waiter_matches(pid, *, signaling=False):
    """True for the waiter, False for a different process, None when identity is uncertain."""
    try:
        with open(common.FD + "/waiter.pid", encoding="utf-8", errors="surrogateescape") as f:
            lines = f.read().splitlines()
            written = os.fstat(f.fileno()).st_mtime
    except OSError:
        return None
    if not re.fullmatch("[1-9][0-9]*", pid) or not lines or lines[0].split()[:1] != [pid]:
        return None
    args = common._out(["ps", "-ww", "-o", "args=", "-p", pid])
    if not args:
        return None
    if "/conveyor/foreman/waiter.sh" not in args:
        return False
    if len(lines) == 1 and not signaling:
        return True
    matches = _waiter_birth_matches(pid, lines, written)
    if not matches:
        return matches
    try:
        with open(common.FD + "/waiter.lock", "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        return None
    return None


def _waiter_end(sid, pid, wsid):
    """_waiter_stop's end of the waiter of pid, which waits for session wsid."""
    # The session's own waiter is left running, but for its Stop hook's (no --held), replaced by one that listens
    # until the next stop: that hook may be one the session no longer reads, in the same process (Claude Code's
    # /restart, issue 594), which nothing outside it can tell. Its wakes stay pending for that stop.
    if wsid == sid:
        args = common._out(["ps", "-o", "args=", "-p", pid]) if re.fullmatch(r"[0-9]+", pid) else None
        if args is None or not re.search(r"/conveyor/foreman/waiter\.sh *$", args, re.MULTILINE):
            return 0
    lock = common.FD + "/waiter.lock"
    if _free(lock, 0):
        return 0  # no waiter alive
    if waiter_matches(pid, signaling=True):
        try:
            os.kill(int(pid), signal.SIGTERM)
        except OSError:
            pass
    if not _free(lock, 10):
        print(f"foreman: the previous Foreman's waiter (pid {pid}) did not stop", file=sys.stderr)
        return 1
    if wsid == sid:
        waiter_check(sid)
    return 0


def waiter_check(sid):
    try:
        subprocess.run(["bash", os.path.join(common.FHERE, "waiter.sh"), "--check"],
                       env=dict(os.environ, CONVEYOR_CLAIM_PARENT=str(os.getppid())),
                       input=enc({"session_id": sid}).encode() + b"\n",
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass
