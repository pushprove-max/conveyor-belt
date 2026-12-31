# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_remote_install.py: auth-URL validation, error-text scrubbing,
# and Step 3 (`tailscale up --json` running in the background while polling `status --json`).
import codecs
import json
import os
import re
import subprocess
import threading
import time
import urllib.parse

AUTH_URL_PREFIX = 'https://login.tailscale.com/'
_AUTH_URL_SCRUB_RE = re.compile(r'https://login\.tailscale\.com/[^\s\'"<>]*', re.IGNORECASE)
_AUTH_URL_STREAM_RE = re.compile(r'https://login\.tailscale\.com/[^\s\'"<>\\]+(?=[\s\'"<>\\}])')
_AUTH_URL_FINAL_RE = re.compile(r'https://login\.tailscale\.com/[^\s\'"<>\\]+')
_CMD_SCRUB_RE = re.compile(r"Command\s+(?:'\[[^\]]*\]'|\"\[[^\]]*\]\"|\[[^\]]*\]|'[^']*'|\"[^\"]*\")")
_SOCKET_FLAG_RE = re.compile(r'--socket=\S+\s*')
_STREAM_TAIL_BYTES = 65536
_POLL_SLICE_SECONDS = 0.25
AUTH_URL_MAX_AGE_SECONDS = 30 * 60

STEP_LABELS = {
    1: 'Get Tailscale',
    2: 'Start it on this computer',
    3: 'Sign in',
    4: 'Turn on remote access',
}
STEP_TIMEOUT_MESSAGES = {
    1: 'Getting Tailscale took too long.',
    2: 'Starting Tailscale took too long.',
    3: 'Signing in took too long.',
    4: 'Turning on remote access took too long.',
}


def validate_auth_url(raw):
    """Accept only HTTPS URLs on login.tailscale.com with no credentials, backslashes, or control chars."""
    if not isinstance(raw, str) or not raw.startswith(AUTH_URL_PREFIX):
        return None
    if any(ord(c) <= 32 or ord(c) >= 127 for c in raw) or '\\' in raw:
        return None
    try:
        parts = urllib.parse.urlsplit(raw)
    except ValueError:
        return None
    if (parts.scheme != 'https' or parts.hostname != 'login.tailscale.com'
            or parts.port not in (None, 443) or parts.username is not None or parts.password is not None):
        return None
    return raw


def scrub_auth_urls(text):
    if not isinstance(text, str):
        return ''
    return _AUTH_URL_SCRUB_RE.sub('[sign-in link redacted]', text)


def _home_prefixes():
    out = []
    for raw in (os.environ.get('HOME'), os.path.expanduser('~')):
        if not isinstance(raw, str) or not raw:
            continue
        for cand in (raw.rstrip('/'), os.path.realpath(raw).rstrip('/')):
            if len(cand) > 1 and cand not in out:
                out.append(cand)
    out.sort(key=len, reverse=True)
    return out


def scrub_error_text(text):
    """Remove sign-in URLs, --socket flags, Python Command reprs, and home-folder paths."""
    if not isinstance(text, str):
        return ''
    cleaned = scrub_auth_urls(text)
    cleaned = _SOCKET_FLAG_RE.sub('', cleaned)
    cleaned = _CMD_SCRUB_RE.sub('Command', cleaned)
    for home in _home_prefixes():
        cleaned = re.sub(re.escape(home) + r'[^\s\'"<>:,;)]*', '[path]', cleaned)
    lines = [re.sub(r'[ \t]{2,}', ' ', ln).strip() for ln in cleaned.splitlines()]
    return '\n'.join(lines)


def last_error_line(text, fallback='command failed'):
    cleaned = scrub_error_text(text or '').strip()
    lines = [ln.strip() for ln in cleaned.splitlines() if ln.strip()]
    return lines[-1] if lines else fallback


def extract_auth_url(text):
    try:
        data = json.loads(text)
    except ValueError:
        return None
    if not isinstance(data, dict):
        return None
    return validate_auth_url(data.get('AuthURL'))


def _extract_stream_auth_urls(buf, final=False):
    """Extract valid login.tailscale.com URLs from a streaming buffer in order of appearance.
    Returns (urls, leftover_buffer) keeping any trailing incomplete JSON object or URL."""
    found_at = []
    dec = json.JSONDecoder()
    idx = 0
    keep_from = len(buf)
    while idx < len(buf):
        pos = buf.find('{', idx)
        if pos == -1:
            break
        try:
            obj, end = dec.raw_decode(buf, pos)
        except ValueError:
            if not final and buf.count('{', pos) > buf.count('}', pos):
                keep_from = pos
                break
            idx = pos + 1
            continue
        if isinstance(obj, dict):
            u = validate_auth_url(obj.get('AuthURL'))
            if u:
                found_at.append((pos, u))
        idx = end
    pat = _AUTH_URL_FINAL_RE if final else _AUTH_URL_STREAM_RE
    for m in pat.finditer(buf):
        u = validate_auth_url(m.group(0))
        if u:
            found_at.append((m.start(), u))
    found_at.sort(key=lambda item: item[0])
    urls = [u for _, u in found_at]
    leftover = '' if final else buf[keep_from:]
    if not final and len(leftover) > _STREAM_TAIL_BYTES:
        leftover = leftover[-_STREAM_TAIL_BYTES:]
    # Preserve a trailing partial URL if no '{' already kept it.
    if not final and not leftover and 'https://' in buf:
        tail_pos = buf.rfind('https://')
        tail = buf[tail_pos:]
        if not any(ch in tail for ch in (' ', '\t', '\r', '\n', '"', "'", '<', '>', '\\', '}')):
            leftover = tail[-_STREAM_TAIL_BYTES:]
    return urls, leftover


def _read_pipe_chunk(stream, fd):
    if fd is not None:
        return os.read(fd, 4096)
    data = stream.read(4096)
    if isinstance(data, str):
        return data.encode('utf-8', errors='replace')
    return data


def _is_timestamp(val):
    return isinstance(val, (int, float)) and not isinstance(val, bool)


def _check_want_running(remote, ts_path, base_args, st_data):
    """Return True only when status --json or debug prefs confirms WantRunning is true."""
    if isinstance(st_data.get('WantRunning'), bool):
        return st_data['WantRunning']
    prefs_data, prefs_err = remote._run_ts_json(ts_path, [*base_args, 'debug', 'prefs'])
    # If debug prefs fails or omits WantRunning, treat it as not confirmed so `up` can recover.
    return prefs_err is None and isinstance(prefs_data, dict) and prefs_data.get('WantRunning') is True


def _clear_signin_url(inst):
    inst._update_job(authUrl=None, authUrlSeen=None, authUrlSeenAt=None, authUrlReplaced=False)


def _publish_signin_url(inst, url, *, up_lock=None, up_state=None):
    """Publish a validated sign-in URL, recording first-seen time and skipping any rejected URL."""
    url = validate_auth_url(url)
    if not url:
        return False

    def _apply():
        if up_state is not None and (
            up_state['done'] or url == up_state.get('ignore_url') or url == up_state.get('last_url')
        ):
            return False
        if inst._CANCEL_EVENT.is_set() or inst._STOP_EVENT.is_set():
            return False
        cur = inst.read_job()
        fields = {'authUrl': url}
        if cur.get('authUrlSeen') != url or not _is_timestamp(cur.get('authUrlSeenAt')):
            fields['authUrlSeen'] = url
            fields['authUrlSeenAt'] = time.time()
        if up_state is not None and up_state.get('replaced_expired'):
            fields['authUrlReplaced'] = True
        if up_state is not None:
            up_state['last_url'] = url
        inst._update_job(**fields)
        return True

    if up_lock is not None:
        with up_lock:
            return _apply()
    return _apply()


def _drain_stream(stream, tail_key, up_lock, up_state, inst, wake):
    """Read a subprocess pipe incrementally, recording its tail and publishing new AuthURLs immediately."""
    if stream is None:
        wake.set()
        return
    try:
        fd = stream.fileno()
    except (OSError, ValueError, AttributeError):
        fd = None
    decoder = codecs.getincrementaldecoder('utf-8')(errors='replace')
    tail = ''
    url_buf = ''

    def _publish(found):
        if found:
            _publish_signin_url(inst, found[-1], up_lock=up_lock, up_state=up_state)

    try:
        while True:
            try:
                raw = _read_pipe_chunk(stream, fd)
            except OSError:
                break
            if not raw:
                break
            text = decoder.decode(raw, final=False)
            if not text:
                continue
            tail = (tail + text)[-_STREAM_TAIL_BYTES:]
            with up_lock:
                up_state[tail_key] = tail
            found, url_buf = _extract_stream_auth_urls(url_buf + text, final=False)
            _publish(found)
        rem = decoder.decode(b'', final=True)
        if rem:
            tail = (tail + rem)[-_STREAM_TAIL_BYTES:]
            with up_lock:
                up_state[tail_key] = tail
            url_buf += rem
        found, _ = _extract_stream_auth_urls(url_buf, final=True)
        _publish(found)
    finally:
        wake.set()


def _close_stream_if_joined(stream, thread):
    if stream is None or (thread is not None and thread.is_alive()):
        return
    try:
        stream.close()
    except OSError:
        pass


def _wait_with_existing_link(inst, remote, ts_path, base_args, status_url):
    """Show a still-valid sign-in link and poll status --json without spawning `tailscale up`."""
    _publish_signin_url(inst, status_url)
    last_url = status_url
    next_poll = time.monotonic() + inst.SIGNIN_POLL_SECONDS
    while True:
        if inst._CANCEL_EVENT.is_set():
            raise RuntimeError('cancelled')
        if inst._STOP_EVENT.is_set():
            return
        now = time.monotonic()
        if now >= next_poll:
            st_data, st_err = remote._run_ts_json(ts_path, [*base_args, 'status', '--json'])
            if inst._CANCEL_EVENT.is_set():
                raise RuntimeError('cancelled')
            if inst._STOP_EVENT.is_set():
                return
            if st_err is None:
                if remote._parse_ts_status(st_data)['running']:
                    _clear_signin_url(inst)
                    return
                next_url = validate_auth_url(st_data.get('AuthURL'))
                if next_url and next_url != last_url:
                    last_url = next_url
                    _publish_signin_url(inst, next_url)
            next_poll = time.monotonic() + inst.SIGNIN_POLL_SECONDS
        wait_s = max(0.0, min(_POLL_SLICE_SECONDS, next_poll - time.monotonic()))
        inst._CANCEL_EVENT.wait(timeout=wait_s)


def run_signin_step(inst, ts_path):
    """Step 3: keep a fresh NeedsLogin link when WantRunning is true; else run `tailscale up --json`."""
    import dashboard_server_remote as _remote
    sock = inst.ts_socket_path()
    base_args = [f'--socket={sock}']
    inst._update_job(
        step=3, status='waiting-signin', detail='Waiting for sign-in',
        error=None, failedStep=None, authUrl=None, authUrlReplaced=False,
    )
    if inst._CANCEL_EVENT.is_set():
        raise RuntimeError('cancelled')
    if inst._STOP_EVENT.is_set():
        return
    st_data, st_err = _remote._run_ts_json(ts_path, [*base_args, 'status', '--json'])
    if inst._CANCEL_EVENT.is_set():
        raise RuntimeError('cancelled')
    if inst._STOP_EVENT.is_set():
        return
    if st_err is None and _remote._parse_ts_status(st_data)['running']:
        _clear_signin_url(inst)
        return
    backend_state = st_data.get('BackendState') if st_err is None and isinstance(st_data, dict) else None
    status_url = validate_auth_url(st_data.get('AuthURL')) if st_err is None and isinstance(st_data, dict) else None
    replaced_expired = False
    if backend_state == 'NeedsLogin' and status_url:
        cur_job = inst.read_job()
        seen_at = cur_job.get('authUrlSeenAt')
        expired = (
            cur_job.get('authUrlSeen') == status_url
            and _is_timestamp(seen_at)
            and (time.time() - float(seen_at)) > AUTH_URL_MAX_AGE_SECONDS
        )
        if expired:
            replaced_expired = True
        elif _check_want_running(_remote, ts_path, base_args, st_data):
            if inst._CANCEL_EVENT.is_set():
                raise RuntimeError('cancelled')
            if inst._STOP_EVENT.is_set():
                return
            _wait_with_existing_link(inst, _remote, ts_path, base_args, status_url)
            return
    if inst._CANCEL_EVENT.is_set():
        raise RuntimeError('cancelled')
    if inst._STOP_EVENT.is_set():
        return
    # Run `up --json` in the background without SSH, routes, or exit nodes.
    # Time alone never fails this step: keep waiting until Running, Cancel, Board stop, or an `up` error.
    proc = subprocess.Popen(
        [ts_path, *base_args, 'up', '--json'],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True,
    )
    up_lock = threading.Lock()
    up_state = {
        'done': False, 'last_url': None, 'ignore_url': status_url,
        'replaced_expired': replaced_expired, 'stdout_tail': '', 'stderr_tail': '',
    }
    wake = threading.Event()
    t_out = threading.Thread(
        target=_drain_stream, args=(proc.stdout, 'stdout_tail', up_lock, up_state, inst, wake), daemon=True,
    )
    t_err = threading.Thread(
        target=_drain_stream, args=(proc.stderr, 'stderr_tail', up_lock, up_state, inst, wake), daemon=True,
    )
    with inst._JOB_LOCK:
        inst._ACTIVE_PROC = proc
        if inst._CANCEL_EVENT.is_set():
            inst._ACTIVE_PROC = None
            inst._terminate_proc(proc)
            raise RuntimeError('cancelled')
        if inst._STOP_EVENT.is_set():
            inst._ACTIVE_PROC = None
            inst._terminate_proc(proc)
            return
    t_out.start()
    t_err.start()
    up_reaped = False
    next_poll = time.monotonic() + inst.SIGNIN_POLL_SECONDS
    try:
        while True:
            if inst._CANCEL_EVENT.is_set():
                raise RuntimeError('cancelled')
            if inst._STOP_EVENT.is_set():
                return
            rc = proc.poll()
            if rc is not None and not up_reaped:
                up_reaped = True
                t_out.join(timeout=1)
                t_err.join(timeout=1)
                if inst._CANCEL_EVENT.is_set():
                    raise RuntimeError('cancelled')
                if inst._STOP_EVENT.is_set():
                    return
                if rc != 0:
                    # Re-check status once in case sign-in completed right as `up` exited.
                    st_data, st_err = _remote._run_ts_json(ts_path, [*base_args, 'status', '--json'])
                    if st_err is None and _remote._parse_ts_status(st_data)['running']:
                        with up_lock:
                            up_state['done'] = True
                            _clear_signin_url(inst)
                        return
                    with up_lock:
                        err_text = up_state['stderr_tail'] or up_state['stdout_tail']
                    raise RuntimeError(last_error_line(err_text, f'Tailscale sign-in failed (exit code {rc}).'))
            now = time.monotonic()
            if now >= next_poll:
                st_data, st_err = _remote._run_ts_json(ts_path, [*base_args, 'status', '--json'])
                if inst._CANCEL_EVENT.is_set():
                    raise RuntimeError('cancelled')
                if inst._STOP_EVENT.is_set():
                    return
                if st_err is None:
                    parsed = _remote._parse_ts_status(st_data)
                    if parsed['running']:
                        with up_lock:
                            up_state['done'] = True
                            _clear_signin_url(inst)
                        return
                    next_url = validate_auth_url(st_data.get('AuthURL'))
                    if next_url:
                        _publish_signin_url(inst, next_url, up_lock=up_lock, up_state=up_state)
                next_poll = time.monotonic() + inst.SIGNIN_POLL_SECONDS
            wait_s = max(0.0, min(_POLL_SLICE_SECONDS, next_poll - time.monotonic()))
            if wake.wait(timeout=wait_s):
                wake.clear()
    finally:
        with up_lock:
            up_state['done'] = True
        inst._terminate_proc(proc)
        t_out.join(timeout=1)
        t_err.join(timeout=1)
        _close_stream_if_joined(proc.stdout, t_out)
        _close_stream_if_joined(proc.stderr, t_err)
        with inst._JOB_LOCK:
            if inst._ACTIVE_PROC is proc:
                inst._ACTIVE_PROC = None
