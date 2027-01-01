# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_term_browser_ws.py: isolated non-TTY `ssh -T` upstream relay
# bridging remote `browserd.py relay <raw-sid>` binary JPEG + JSON control frames for host-* sessions.
import json
import os
import shlex
import subprocess
import sys
import threading
import time

import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_browser as _term_browser
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host

_ROOT = os.path.dirname(os.path.dirname(_base.HERE))
if _ROOT not in sys.path:
    sys.path.insert(0, _ROOT)
from conveyor.browser import relay as _relay

MISSING_ENGINE_MARKER = 'conveyor-browser-missing-engine:'
MISSING_PYTHON_MARKER = 'conveyor-browser-missing-python:'
RELAY_STDERR_CAP = 8192
RELAY_READ_CHUNK = 32 * 1024
RELAY_MAX_RECONNECTS = 5
RELAY_BACKOFF_BASE = 0.5
RELAY_BACKOFF_MAX = 5.0
_SSH_FATAL_PATTERNS = (
    'permission denied',
    'host key verification failed',
    'could not resolve hostname',
    'invalid ssh target',
)


def term_browser_ssh_relay_argv(target, raw_sid, *, cwd='', engine=None, repo='default', remote_sock=''):
    """Build an isolated non-TTY `ssh -T` argv invoking `browserd.py relay <raw-sid>` on target."""
    if not (isinstance(raw_sid, str) and _term.TERM_SESSION_ID.fullmatch(raw_sid)):
        raise ValueError(f'invalid remote session id: {raw_sid!r}')
    if repo and (not isinstance(repo, str) or not _base.REPO.fullmatch(repo) or repo.startswith('-')):
        raise ValueError(f'invalid repo name: {repo!r}')
    resolve = _term_browser.remote_browser_resolve_sh(
        cwd,
        engine,
        missing_engine_msg=f'{MISSING_ENGINE_MARKER} remote engine lacks conveyor/browser/browserd.py',
        missing_python_msg=f'{MISSING_PYTHON_MARKER} Python 3.9 or later not found on remote host',
    )
    relay_cmd = ['relay', raw_sid]
    if repo:
        relay_cmd.extend(['--repo', repo])
    if remote_sock and _term_host._term_valid_remote_sock(remote_sock):
        relay_cmd.extend(['--tmux-socket', remote_sock])
    remote_cmd = f'{resolve}exec "$py" -B "$bd" {shlex.join(relay_cmd)}'
    # Explicit -T disables PTY allocation; TERM_SSH_ISOLATED_OPTS keeps the relay off the poll mux.
    return _term_host._term_ssh_build_argv(
        target, remote_cmd, tty=False, opts=('-T', *_term_host.TERM_SSH_ISOLATED_OPTS),
    )


def resolve_remote_relay_target(session_id, *, repo_hint=''):
    """Validate host-* session id and resolve (raw_sid, target, cwd, engine, repo, cached_sock)."""
    refuse = _term_grants._term_refuse
    raw_sid = _term_host.term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise refuse('invalid terminal session id', 400, 'bad-body')
    repo = repo_hint.strip() if isinstance(repo_hint, str) else ''
    if repo and (not _base.REPO.fullmatch(repo) or repo.startswith('-')):
        raise refuse('invalid repo name', 400, 'bad-body')
    _, target, engine, records = _term_host._term_require_remote_host()
    cwd = ''
    if repo and repo in records:
        cand = records.get(repo)
        if isinstance(cand, str) and cand.startswith('/') and not _base.CONTROL_CHAR.search(cand):
            cwd = cand
    if not cwd and not engine:
        raise refuse(
            f'remote engine path is missing for {target}: check conveyor/host.json',
            409, 'missing-engine',
        )
    with _term_host._TERM_HOST_PROBE_LOCK:
        cached_sock = _term_host._TERM_HOST_SOCK_CACHE.get(target) or ''
    return raw_sid, target, cwd, engine, repo or 'default', cached_sock


def classify_relay_stderr(returncode, stderr_text):
    """Classify an exited SSH relay into (reason, error_message, hint)."""
    text = (stderr_text or '').strip()
    low = text.lower()
    if _relay.SERVICE_ERROR in text:
        return ('service-start', text[text.index(_relay.SERVICE_ERROR):], '')
    if returncode == 65 or MISSING_ENGINE_MARKER in low or 'unrecognized arguments: relay' in low:
        return (
            'missing-engine',
            'Remote Conveyor engine does not support the Virtual Browser relay.',
            'Update the Conveyor engine on the remote build host so it includes conveyor/browser/browserd.py with relay support.',
        )
    if returncode == 66 or MISSING_PYTHON_MARKER in low:
        return (
            'missing-python',
            'Python 3.9 or later is required on the remote build host.',
            'Install Python 3.9 or later on the remote build host and reopen the Virtual Browser.',
        )
    if returncode == 255 and any(pat in low for pat in _SSH_FATAL_PATTERNS):
        detail = text.splitlines()[-1].strip() if text else 'SSH authentication or host check failed.'
        return (
            'ssh-fatal',
            f'Could not start remote browser relay: {detail}',
            'Check SSH access to the build host in conveyor/host.json.',
        )
    detail = text.splitlines()[-1].strip() if text else f'SSH relay exited with status {returncode}'
    return ('transient', detail, '')


def _default_backoff(attempt):
    return min(RELAY_BACKOFF_MAX, RELAY_BACKOFF_BASE * (2 ** max(0, attempt)))


def _set_nonblocking(fd):
    if hasattr(os, 'set_blocking'):
        os.set_blocking(fd, False)


class SshRelayUpstream:
    """Nonblocking framed stdin/stdout upstream wrapping an isolated `ssh -T` relay subprocess."""

    def __init__(
        self,
        argv,
        *,
        popen=subprocess.Popen,
        max_reconnects=RELAY_MAX_RECONNECTS,
        backoff_fn=_default_backoff,
        now_fn=time.monotonic,
    ):
        self.argv = list(argv)
        self._popen = popen
        self._max_reconnects = max_reconnects
        self._backoff_fn = backoff_fn
        self._now_fn = now_fn
        self._proc = None
        self._in_fd = -1
        self._out_fd = -1
        self._stderr_buf = bytearray()
        self._stderr_lock = threading.Lock()
        self._stderr_thread = None
        self._decoder = _relay.RelayFrameDecoder()
        self._out_buf = bytearray()
        self._inflight = b''
        self._last_stream_active = False
        self._reconnect_attempts = 0
        self.reconnect_at = None
        self.fatal_error = None
        self.closed = False
        self.open = False

    def start(self):
        self._spawn()
        return self

    def _drain_stderr(self, pipe):
        try:
            while True:
                chunk = pipe.read(4096)
                if not chunk:
                    break
                with self._stderr_lock:
                    room = RELAY_STDERR_CAP - len(self._stderr_buf)
                    if room > 0:
                        self._stderr_buf.extend(chunk[:room])
        except (OSError, ValueError):
            pass
        finally:
            try:
                pipe.close()
            except OSError:
                pass

    def _stderr_text(self):
        with self._stderr_lock:
            return self._stderr_buf.decode('utf-8', errors='replace').strip()

    def _spawn(self):
        with self._stderr_lock:
            self._stderr_buf.clear()
        self._decoder = _relay.RelayFrameDecoder()
        self._out_buf.clear()
        self._inflight = b''
        proc = self._popen(
            self.argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
            close_fds=True,
        )
        try:
            in_fd = proc.stdin.fileno()
            out_fd = proc.stdout.fileno()
            _set_nonblocking(in_fd)
            _set_nonblocking(out_fd)
        except (AttributeError, OSError, ValueError):
            self._kill_and_close(proc)
            raise
        self._proc = proc
        self._in_fd = in_fd
        self._out_fd = out_fd
        self.open = True
        self._stderr_thread = threading.Thread(
            target=self._drain_stderr, args=(proc.stderr,), name='cb-ssh-relay-stderr', daemon=True,
        )
        self._stderr_thread.start()

    def _kill_and_close(self, proc):
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass
        if proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=0.5)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=0.5)
                except (OSError, subprocess.SubprocessError):
                    pass
            except (OSError, subprocess.SubprocessError):
                pass

    def _reap_proc(self):
        proc = self._proc
        self._proc = None
        self._in_fd = -1
        self._out_fd = -1
        self.open = False
        rc = None
        if proc is not None:
            if proc.stdin is not None:
                try:
                    proc.stdin.close()
                except OSError:
                    pass
            if proc.stdout is not None:
                try:
                    proc.stdout.close()
                except OSError:
                    pass
            try:
                rc = proc.wait(timeout=0.5)
            except subprocess.TimeoutExpired:
                try:
                    proc.terminate()
                    rc = proc.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    try:
                        proc.kill()
                        rc = proc.wait(timeout=0.5)
                    except (OSError, subprocess.SubprocessError):
                        rc = -9
                except (OSError, subprocess.SubprocessError):
                    rc = -1
            except (OSError, subprocess.SubprocessError):
                rc = -1
        th = self._stderr_thread
        self._stderr_thread = None
        if th is not None:
            th.join(timeout=0.5)
        return rc if rc is not None else -1

    @property
    def read_fd(self):
        return self._out_fd if (self.open and not self.closed) else -1

    @property
    def write_fd(self):
        return self._in_fd if (self.open and not self.closed and self.has_pending_write()) else -1

    def has_pending_write(self):
        return bool(self._inflight or self._out_buf)

    def send_text(self, text):
        if self.closed:
            return False
        ctrl_kind, ctrl_val = _relay.parse_ctrl_ack_stream(text)
        if ctrl_kind == 'stream':
            self._last_stream_active = bool(ctrl_val)
        if not self.open:
            return False
        payload = text.encode('utf-8')
        try:
            self._out_buf.extend(_relay.pack_relay_frame(_relay.RELAY_FRAME_TEXT, payload))
        except ValueError:
            return False
        return True

    def send_binary(self, data):
        if self.closed or not self.open:
            return False
        try:
            self._out_buf.extend(_relay.pack_relay_frame(_relay.RELAY_FRAME_BIN, data))
        except ValueError:
            return False
        return True

    def flush_write(self):
        if not self.open or self._in_fd < 0:
            return []
        while self._inflight or self._out_buf:
            if not self._inflight:
                n = min(len(self._out_buf), RELAY_READ_CHUNK)
                self._inflight = bytes(self._out_buf[:n])
                del self._out_buf[:n]
            try:
                sent = os.write(self._in_fd, self._inflight)
            except BlockingIOError:
                return []
            except OSError:
                return self._handle_disconnect()
            if sent <= 0:
                return self._handle_disconnect()
            self._inflight = self._inflight[sent:]
        return []

    def _handle_disconnect(self):
        rc = self._reap_proc()
        err_text = self._stderr_text()
        if err_text:
            print(f'dashboard: remote browser relay stderr: {err_text}', file=sys.stderr, flush=True)
        if self.closed:
            return [('eof', None)]
        reason, msg, hint = classify_relay_stderr(rc, err_text)
        if reason in ('missing-engine', 'missing-python'):
            self.fatal_error = (reason, msg, hint)
            return [('text', json.dumps({'type': 'browserMissing', 'reason': reason, 'error': msg, 'hint': hint})), ('eof', None)]
        if reason in ('ssh-fatal', 'service-start'):
            self.fatal_error = (reason, msg, hint)
            return [('text', json.dumps({'type': 'error', 'message': msg})), ('eof', None)]
        if self._reconnect_attempts < self._max_reconnects:
            delay = self._backoff_fn(self._reconnect_attempts)
            self._reconnect_attempts += 1
            self.reconnect_at = self._now_fn() + max(0.0, delay)
            return [('text', json.dumps({
                'type': 'status',
                'running': False,
                'reconnecting': True,
                'message': 'Reconnecting to remote browser...',
            }))]
        return [('text', json.dumps({'type': 'error', 'message': msg})), ('eof', None)]

    def read_events(self):
        if not self.open or self._out_fd < 0:
            return []
        try:
            chunk = os.read(self._out_fd, RELAY_READ_CHUNK)
        except BlockingIOError:
            return []
        except OSError:
            return self._handle_disconnect()
        if not chunk:
            return self._handle_disconnect()
        try:
            frames = self._decoder.feed(chunk)
        except ValueError as exc:
            self._reap_proc()
            msg = f'Remote browser relay protocol error: {exc}'
            self.fatal_error = ('protocol-error', msg, '')
            return [('text', json.dumps({'type': 'error', 'message': msg})), ('eof', None)]
        if frames:
            self._reconnect_attempts = 0
        out = []
        for kind, payload in frames:
            if kind == _relay.RELAY_FRAME_TEXT:
                out.append(('text', payload.decode('utf-8', errors='replace')))
            else:
                out.append(('binary', payload))
        return out

    def poll_reconnect(self, now=None):
        if self.closed or self.reconnect_at is None:
            return []
        cur = self._now_fn() if now is None else now
        if cur < self.reconnect_at:
            return []
        self.reconnect_at = None
        try:
            self._spawn()
        except (OSError, subprocess.SubprocessError) as exc:
            if self._reconnect_attempts < self._max_reconnects:
                delay = self._backoff_fn(self._reconnect_attempts)
                self._reconnect_attempts += 1
                self.reconnect_at = cur + max(0.0, delay)
                return []
            msg = f'Could not reconnect remote browser relay: {exc}'
            self.fatal_error = ('reconnect-failed', msg, '')
            return [('text', json.dumps({'type': 'error', 'message': msg})), ('eof', None)]
        if self._last_stream_active:
            # Resume live streaming after reconnect without ever closing remote Chromium.
            self.send_text(json.dumps({'type': 'stream', 'active': True}))
        return [('text', json.dumps({'type': 'status', 'running': True, 'reconnecting': False}))]

    def close(self):
        if self.closed:
            return
        self.closed = True
        self.reconnect_at = None
        self._out_buf.clear()
        self._inflight = b''
        self._reap_proc()
