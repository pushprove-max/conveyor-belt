# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: active WebSocket PTY attachment tracking, wake pipe, and PTY attach spawn/reap helpers.
import os
import signal
import subprocess
import sys
import threading
import time

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_host as _term_host
import dashboard_server_term_ws_proto as _term_ws_proto
from dashboard_term_state import term_kill_pg as _term_kill_pg

TERM_PTY_EXEC = os.path.join(_base.HERE, 'conveyor_pty_exec.py')

TERM_ATTACH_LOCK = threading.Lock()
TERM_ATTACHMENTS = set()
TERM_WS_SHUTTING_DOWN = False
TERM_WS_SHUTDOWN_DRAIN = 1.4  # close-frame flush budget on SIGTERM (headroom under 2 s exit limit)
TERM_WS_SHUTDOWN_EXIT = 1.6   # total wait budget on SIGTERM before closing the server and exiting


class _TermAttachment:
    """Tracked active WebSocket PTY attachment with the wake pipe that a server shutdown uses."""

    def __init__(self, session_id, user):
        self.session_id = session_id
        self.user = user
        self.shutdown = threading.Event()
        self.shutdown_deadline = None
        self.close_details = {}
        self.released = threading.Event()
        self._wake_lock = threading.Lock()
        self.wake_r = -1
        self.wake_w = -1

    def attach_wake_pipe(self):
        """Create and return the nonblocking read fd used to wake selector.select()."""
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        with self._wake_lock:
            if self.shutdown.is_set():
                close_now = True
            else:
                self.wake_r = r_fd
                self.wake_w = w_fd
                close_now = False
        if close_now:
            os.close(r_fd)
            os.close(w_fd)
            return -1
        return r_fd

    def wake(self):
        """Wake the pump's selector.select() loop immediately."""
        with self._wake_lock:
            if self.wake_w >= 0:
                try:
                    os.write(self.wake_w, b'1')
                except (BlockingIOError, OSError):
                    pass

    def trigger_shutdown(self, deadline):
        """Mark this attachment for server-restart close (1012) and wake its selector loop immediately."""
        self.shutdown_deadline = deadline
        self.shutdown.set()
        self.wake()

    def close_wake_pipe(self):
        """Close the wake pipe fds once (idempotent)."""
        with self._wake_lock:
            r_fd, w_fd = self.wake_r, self.wake_w
            self.wake_r = -1
            self.wake_w = -1
        for fd in (r_fd, w_fd):
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass


def term_ws_begin_shutdown(deadline):
    """Refuse new WS slots, trigger close 1012 on every active slot, and return the active slot snapshot."""
    global TERM_WS_SHUTTING_DOWN
    with TERM_ATTACH_LOCK:
        TERM_WS_SHUTTING_DOWN = True
        active = list(TERM_ATTACHMENTS)
    for att in active:
        att.trigger_shutdown(deadline)
    return active


def term_ws_wait_drained(slots, deadline):
    """Wait until every slot in slots releases, bounded by monotonic deadline."""
    for att in slots:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not att.released.wait(timeout=remaining):
            return False
    return True


def _term_spawn_attach(session_id, attach_argv=None, cols=None, rows=None, *, passive=False):
    """Open a nonblocking PTY pair, apply initial TIOCSWINSZ, and launch tmux attach-session (with
    -f ignore-size when passive) or an isolated ssh -tt attach argv via conveyor_pty_exec.py."""
    if passive and (cols is None or rows is None):
        raise ValueError('passive attach requires tmux window size')
    master_fd, slave_fd = os.openpty()
    proc = None
    env = dict(os.environ)
    env.pop('TMUX', None)
    if not env.get('TERM') or env.get('TERM') == 'dumb':
        env['TERM'] = 'xterm-256color'
    if attach_argv is not None:
        cmd = attach_argv
    elif passive:
        cmd = ['bash', _term.TERM_SERVICE_SCRIPT, 'tmux', 'attach-session', '-f', 'ignore-size', '-t', f'={session_id}']
    else:
        cmd = ['bash', _term.TERM_SERVICE_SCRIPT, 'tmux', 'attach-session', '-t', f'={session_id}']
    try:
        if cols is not None and rows is not None:
            _term_ws_proto._term_set_winsize(master_fd, cols, rows)
        proc = subprocess.Popen(
            [sys.executable, TERM_PTY_EXEC, '--slave-fd', str(slave_fd), '--', *cmd],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            pass_fds=(slave_fd,), close_fds=True, env=env,
        )
        os.close(slave_fd)
        slave_fd = -1
        os.set_blocking(master_fd, False)
        return master_fd, proc
    except BaseException:
        if slave_fd >= 0:
            try:
                os.close(slave_fd)
            except OSError:
                pass
        try:
            os.close(master_fd)
        except OSError:
            pass
        if proc is not None:
            _term_reap_attach(proc)
        raise


def _term_kill_attach_pg(proc, sig):
    _term_kill_pg(proc, sig)


def _term_reap_attach(proc):
    """Terminate and reap ONLY the attach child's process group (leaving the conveyor-term tmux server alive)."""
    if proc is None:
        return
    if proc.poll() is None:
        _term_kill_attach_pg(proc, signal.SIGTERM)
        try:
            proc.wait(timeout=1.0)
        except subprocess.TimeoutExpired:
            _term_kill_attach_pg(proc, signal.SIGKILL)
            try:
                proc.wait(timeout=1.0)
            except subprocess.TimeoutExpired:
                pass


def _term_ws_reply_err(handler, user, target, session_id, status, reason, msg):
    handler._term_audit('term-ws', user, target, result='refused', status=status, reason=reason, sessionId=session_id)
    handler.reply(status, msg, {'Cache-Control': 'no-store'})


def _term_ws_check_host_session(handler, user, target, session_id, *, passive=False):
    """Verify a remote build-host session exists over isolated SSH and return its ssh -tt attach argv, or None."""
    try:
        return (_term_host.term_host_check_session(session_id, passive=True)
                if passive else _term_host.term_host_check_session(session_id))
    except _auth.Refused as e:
        _term_ws_reply_err(handler, user, target, session_id, e.code, _term._term_refusal_reason(e), str(e))
        return None


def _term_ws_check_passive_session(handler, user, target, session_id):
    """Verify a passive target session exists and read its active window (cols, pty_rows).
    Returns (ok, attach_argv, size_or_None, size_err_or_None)."""
    if _term_host.term_is_remote_session_id(session_id):
        try:
            argv, size, err = _term_host.term_host_check_passive_session(session_id)
            return True, argv, size, err
        except _auth.Refused as e:
            _term_ws_reply_err(handler, user, target, session_id, e.code, _term._term_refusal_reason(e), str(e))
            return False, None, None, None
    try:
        chk = _term.term_tmux_run('has-session', '-t', f'={session_id}', ';',
                                  'list-panes', '-s', '-t', f'={session_id}', '-F', _term.TERM_TMUX_PASSIVE_FMT)
    except _auth.Refused as e:
        _term_ws_reply_err(handler, user, target, session_id, e.code, _term._term_refusal_reason(e), str(e))
        return False, None, None, None
    if chk.returncode != 0:
        if _term._term_tmux_matches(chk.stderr, _term._TERM_TMUX_ABSENT):
            status, reason, msg = 503, 'service-unavailable', _term._TERM_SERVICE_ABSENT_MSG
        elif _term._term_tmux_matches(chk.stderr, _term._TERM_TMUX_NOT_FOUND):
            status, reason, msg = 404, 'not-found', f'terminal session not found: {session_id}'
        else:
            return True, None, None, 'Could not read terminal window size.'
        _term_ws_reply_err(handler, user, target, session_id, status, reason, msg)
        return False, None, None, None
    _, size = _term._term_parse_passive_status(chk.stdout)
    return (True, None, size, None) if size is not None else (True, None, None, 'Could not read terminal window size.')


def _term_ws_check_session(handler, user, target, session_id, *, passive=False):
    """Verify the target tmux session exists (locally or on the remote build host) before sending HTTP 101.
    Returns (True, attach_argv_or_None) when ready, or (False, None) after sending an error reply."""
    if _term_host.term_is_remote_session_id(session_id):
        attach_argv = _term_ws_check_host_session(handler, user, target, session_id, passive=passive)
        return (attach_argv is not None, attach_argv)
    try:
        chk = _term.term_tmux_run('has-session', '-t', f'={session_id}')
    except _auth.Refused as e:
        _term_ws_reply_err(handler, user, target, session_id, e.code, _term._term_refusal_reason(e), str(e))
        return False, None
    if chk.returncode == 0:
        return True, None
    if _term._term_tmux_matches(chk.stderr, _term._TERM_TMUX_ABSENT):
        status, reason, msg = 503, 'service-unavailable', _term._TERM_SERVICE_ABSENT_MSG
    elif _term._term_tmux_matches(chk.stderr, _term._TERM_TMUX_NOT_FOUND):
        status, reason, msg = 404, 'not-found', f'terminal session not found: {session_id}'
    else:
        status, reason, msg = 502, 'tmux-failed', 'could not attach to terminal session'
    _term_ws_reply_err(handler, user, target, session_id, status, reason, msg)
    return False, None
