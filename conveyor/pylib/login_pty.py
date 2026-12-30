# SPDX-License-Identifier: Apache-2.0
"""Ephemeral non-tmux private PTY helper for OpenCode sign-in (`conveyor.sh login pty --job <id>`).

Runs the fixed command `opencode --standalone auth login` in its own session with no scrollback retention,
strips OSC52 clipboard escape sequences from output, and kills the child process group on cancel, timeout,
poll-silence expiry, signal, or stdin EOF.
"""
from __future__ import annotations

import errno
import fcntl
import os
import pty
import selectors
import signal
import struct
import sys
import termios
import time

from .login_accounts import clear_login_mark
from .login_common import (
    OPENCODE_POLL_SILENCE,
    HostPaths,
    LoginError,
    host_paths,
    kill_pgid,
    proc_started,
    read_private_json,
    safe_unlink,
    save_login_state,
    strip_osc52_bytes,
    validate_job_id,
)
from .login_providers import find_cli_bin

_STOP_SIGNAL = False


def _on_signal(_signum: int, _frame) -> None:
    global _STOP_SIGNAL
    _STOP_SIGNAL = True


def _set_winsize(fd: int, cols: int, rows: int) -> None:
    cols = max(20, min(500, cols))
    rows = max(5, min(200, rows))
    try:
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    except OSError:
        pass


def _parse_args(argv: list[str]) -> tuple[str, int, int]:
    job_id = ""
    cols = 100
    rows = 30
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--job" and i + 1 < len(argv):
            job_id = argv[i + 1]
            i += 2
        elif arg == "--cols" and i + 1 < len(argv):
            try:
                cols = int(argv[i + 1])
            except ValueError as exc:
                raise LoginError("invalid_input", "invalid --cols value", exit_code=2) from exc
            i += 2
        elif arg == "--rows" and i + 1 < len(argv):
            try:
                rows = int(argv[i + 1])
            except ValueError as exc:
                raise LoginError("invalid_input", "invalid --rows value", exit_code=2) from exc
            i += 2
        else:
            raise LoginError("invalid_input", "usage: conveyor.sh login pty --job <id> [--cols <n>] [--rows <n>]", exit_code=2)
    validate_job_id(job_id)
    return job_id, cols, rows


def _poll_child(pid: int) -> int | None:
    try:
        wpid, status = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        return 1
    if wpid == 0:
        return None
    return os.waitstatus_to_exitcode(status)


def run_pty(paths: HostPaths, job_id: str, cols: int, rows: int) -> int:
    global _STOP_SIGNAL
    _STOP_SIGNAL = False
    state = read_private_json(paths.login_state, label="login state")
    if not state or state.get("jobId") != job_id:
        raise LoginError("no_active_job", "no matching OpenCode login job", exit_code=1)
    if state.get("cli") != "opencode":
        raise LoginError("invalid_input", "PTY helper only supports OpenCode jobs", exit_code=2)
    if state.get("phase") not in ("starting", "waiting"):
        raise LoginError("invalid_input", "OpenCode login job is not active", exit_code=4)

    opencode_bin = find_cli_bin("opencode")
    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)
    signal.signal(signal.SIGHUP, _on_signal)

    child_pid = -1
    master_fd = -1
    reaped = False
    final_phase = "failed"
    final_err: str | None = "login_failed"
    final_detail: str | None = None
    cancel_path = paths.cancel_flag(job_id)
    started_mono = time.monotonic()
    deadline_mono = started_mono + max(1.0, float(state.get("expiresAtEpoch", time.time() + 900) - time.time()))
    silence_limit = float(state.get("pollSilenceSeconds", OPENCODE_POLL_SILENCE))
    last_poll_mono = started_mono

    try:
        child_pid, master_fd = pty.fork()
        if child_pid == 0:
            try:
                max_fd = max(1024, os.sysconf("SC_OPEN_MAX"))
            except (ValueError, OSError):
                max_fd = 1024
            try:
                os.closerange(3, max_fd)
            except OSError:
                pass
            try:
                os.execv(opencode_bin, [opencode_bin, "--standalone", "auth", "login"])
            except OSError:
                os._exit(127)
        _set_winsize(master_fd, cols, rows)

        child_started = proc_started(child_pid)
        cur = read_private_json(paths.login_state, label="login state") or state
        if cur.get("jobId") == job_id and cur.get("phase") in ("starting", "waiting"):
            cur["pgid"] = child_pid
            cur["childStarted"] = child_started
            cur["phase"] = "waiting"
            cur["prompt"] = {"mode": "pty"}
            cur["ptyAttached"] = True
            save_login_state(paths, cur)

        os.set_blocking(master_fd, False)
        stdin_fd = sys.stdin.fileno()
        stdout_fd = sys.stdout.fileno()
        stdin_open = True
        try:
            os.set_blocking(stdin_fd, False)
        except OSError:
            stdin_open = False

        sel = selectors.DefaultSelector()
        try:
            sel.register(master_fd, selectors.EVENT_READ, "pty")
            if stdin_open:
                sel.register(stdin_fd, selectors.EVENT_READ, "stdin")

            last_state_check = time.monotonic()
            while True:
                now_mono = time.monotonic()
                if _STOP_SIGNAL or os.path.lexists(cancel_path):
                    final_phase = "cancelled"
                    final_err = "cancelled"
                    break
                if now_mono >= deadline_mono:
                    final_phase = "expired"
                    final_err = "login_expired"
                    final_detail = "deadline exceeded"
                    break
                if now_mono - last_state_check >= 0.5:
                    last_state_check = now_mono
                    latest = read_private_json(paths.login_state, label="login state")
                    if latest and latest.get("jobId") == job_id:
                        lp = latest.get("lastPollEpoch")
                        if isinstance(lp, (int, float)):
                            age = time.time() - lp
                            if age > silence_limit:
                                final_phase = "expired"
                                final_err = "login_expired"
                                final_detail = "browser poll silence expired"
                                break
                        elif now_mono - last_poll_mono > silence_limit:
                            final_phase = "expired"
                            final_err = "login_expired"
                            final_detail = "browser poll silence expired"
                            break
                        if latest.get("phase") in ("cancelled", "expired", "failed"):
                            final_phase = latest["phase"]
                            final_err = latest.get("error") or final_phase
                            break

                rc = _poll_child(child_pid)
                if rc is not None:
                    reaped = True
                    # Drain any remaining PTY output before finishing.
                    while True:
                        try:
                            chunk = os.read(master_fd, 16384)
                        except OSError:
                            break
                        if not chunk:
                            break
                        clean = strip_osc52_bytes(chunk)
                        if clean:
                            try:
                                os.write(stdout_fd, clean)
                            except OSError:
                                break
                    if rc == 0:
                        final_phase = "succeeded"
                        final_err = None
                    else:
                        final_phase = "failed"
                        final_err = "login_failed"
                        final_detail = f"cli exited {rc}"
                    break

                events = sel.select(timeout=0.1)
                for key, _ in events:
                    if key.data == "pty":
                        try:
                            chunk = os.read(master_fd, 16384)
                        except BlockingIOError:
                            continue
                        except OSError as exc:
                            if exc.errno == errno.EIO:
                                continue
                            raise
                        if chunk:
                            clean = strip_osc52_bytes(chunk)
                            if clean:
                                try:
                                    os.write(stdout_fd, clean)
                                except OSError:
                                    final_phase = "cancelled"
                                    final_err = "cancelled"
                                    break
                    elif key.data == "stdin":
                        try:
                            data = os.read(stdin_fd, 8192)
                        except BlockingIOError:
                            continue
                        except OSError:
                            data = b""
                        if not data:
                            sel.unregister(stdin_fd)
                            stdin_open = False
                            final_phase = "cancelled"
                            final_err = "cancelled"
                            final_detail = "client disconnected"
                            break
                        try:
                            os.write(master_fd, data)
                        except OSError:
                            pass
                if final_phase == "cancelled":
                    break
        finally:
            sel.close()
    finally:
        if child_pid > 0:
            kill_pgid(child_pid, grace=0.2 if reaped else 3.0)
            if not reaped:
                end = time.monotonic() + 2.0
                while time.monotonic() < end and _poll_child(child_pid) is None:
                    time.sleep(0.05)
        if master_fd >= 0:
            try:
                os.close(master_fd)
            except OSError:
                pass
        safe_unlink(cancel_path)

    latest = read_private_json(paths.login_state, label="login state")
    if latest and latest.get("jobId") == job_id and latest.get("phase") not in ("succeeded", "failed", "cancelled", "expired"):
        if final_phase == "succeeded":
            clear_login_mark(paths, "opencode", "default", "")
        latest["phase"] = final_phase
        latest["prompt"] = None
        latest["ptyAttached"] = False
        latest["error"] = final_err
        latest["errorDetail"] = final_detail
        save_login_state(paths, latest)

    return 0 if final_phase == "succeeded" else 1


def main(argv: list[str] | None = None) -> int:
    try:
        job_id, cols, rows = _parse_args(list(sys.argv[1:] if argv is None else argv))
        paths = host_paths()
        return run_pty(paths, job_id, cols, rows)
    except LoginError as exc:
        print(f"conveyor: {exc.message}", file=sys.stderr)
        return exc.exit_code


if __name__ == "__main__":
    sys.exit(main())
