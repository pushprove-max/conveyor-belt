# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: per-terminal browser endpoint reservation and release for local and
# remote conveyor-term sessions (never discovers or launches Chromium).
import base64
import http.client
import json
import os
import shlex
import shutil
import subprocess
import sys
import time
from pathlib import Path

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term_create as _term_create
import dashboard_server_term_host as _term_host
import dashboard_term_state as _state

_API_HEADER = 'X-Conveyor-Browser'
_API_VALUE = '1'
_CONNECT_TIMEOUT = 3.0
_START_TIMEOUT = 5.0
_ROOT = os.path.dirname(os.path.dirname(_base.HERE))
if _ROOT not in sys.path:
    sys.path.insert(0, _ROOT)
from conveyor.browser import browserd as _cb_browserd
from conveyor.browser import cli as _cb_cli
from conveyor.browser import launch as _cb_launch
from conveyor.browser import slots as _cb_slots

_BROWSE_DAEMON = os.path.join(_ROOT, 'conveyor', 'browser', 'browserd.py')
valid_browser_url = _state.valid_browser_url


def browser_runtime_dir(env=None):
    return str(_cb_browserd.default_runtime_dir(os.environ if env is None else env))


def browser_control_socket(env=None):
    return str(_cb_browserd.default_control_socket(os.environ if env is None else env))


_PYTHON_CANDIDATES = ('python3', 'python', '/opt/homebrew/bin/python3', '/usr/local/bin/python3')


def _find_python39():
    seen = set()
    for name in (sys.executable, *_PYTHON_CANDIDATES):
        found = shutil.which(name) if name else None
        if not found or found in seen:
            continue
        seen.add(found)
        try:
            res = subprocess.run(
                [found, '-c', 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)'],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=3,
                check=False,
            )
            if res.returncode == 0:
                return found
        except (OSError, subprocess.SubprocessError):
            continue
    return None


def _unix_request(sock_path, method, path, payload=None, timeout=_CONNECT_TIMEOUT):
    if not _cb_slots.check_private_socket(Path(sock_path)):
        raise FileNotFoundError(sock_path)
    conn = _cb_cli.UnixHTTPConnection(str(sock_path), timeout=timeout)
    try:
        headers = {_API_HEADER: _API_VALUE}
        body = None
        if payload is not None:
            body = json.dumps(payload).encode('utf-8')
            headers['Content-Type'] = 'application/json'
        conn.request(method, path, body=body, headers=headers)
        resp = conn.getresponse()
        raw = resp.read()
        data = json.loads(raw.decode('utf-8')) if raw else {}
        return resp.status, data if isinstance(data, dict) else {}
    finally:
        conn.close()


def _daemon_healthy(sock_path):
    try:
        if not _cb_slots.check_private_socket(Path(sock_path)):
            return False
        status, data = _unix_request(sock_path, 'GET', '/health', timeout=1.5)
        return status == 200 and bool(data.get('ok'))
    except (OSError, ValueError, http.client.HTTPException):
        return False


def _ensure_local_daemon_detail(sock_path=None, *, daemon_script=None, popen=subprocess.Popen, scope_check=None):
    env = dict(os.environ)
    sock = sock_path or browser_control_socket(env)
    rt_dir = os.path.dirname(sock) if sock_path else browser_runtime_dir(env)
    if _daemon_healthy(sock):
        return sock, ''
    script = daemon_script or _BROWSE_DAEMON
    if not os.path.isfile(script):
        err = f'browser daemon script not found: {script}'
        print(f'dashboard: {err}', file=sys.stderr, flush=True)
        return None, err
    py = _find_python39()
    if not py:
        err = 'browser daemon needs Python 3.9 or later on PATH'
        print(f'dashboard: {err}', file=sys.stderr, flush=True)
        return None, err
    if len(os.fsencode(sock)) > _cb_slots.MAX_SOCKET_BYTES:
        err = f'browser daemon socket path exceeds {_cb_slots.MAX_SOCKET_BYTES} bytes: {sock}'
        print(f'dashboard: {err}', file=sys.stderr, flush=True)
        return None, err
    try:
        _cb_slots.ensure_private_dir(Path(rt_dir))
        _cb_slots.check_private_socket(Path(sock))
    except OSError as exc:
        err = f'unsafe browser runtime path {rt_dir}: {exc}'
        print(f'dashboard: {err}', file=sys.stderr, flush=True)
        return None, err
    cmd = [py, '-B', script, '--runtime-dir', rt_dir]
    profiles = (env.get('CB_BROWSER_PROFILES_DIR') or '').strip()
    if profiles:
        cmd.extend(['--profiles-dir', profiles])
    if not (env.get('CB_BROWSER_STATE_DIR') or '').strip():
        cmd, _ = _cb_launch.wrap_linux_scope(
            cmd,
            system='Linux' if sys.platform == 'linux' else 'Other',
            scope_check=scope_check,
        )
    log_path = os.path.join(rt_dir, 'browserd.log')
    try:
        fd = _cb_slots.open_private_log(Path(log_path))
        try:
            popen(
                cmd,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=fd,
                env=env,
                start_new_session=True,
                close_fds=True,
            )
        finally:
            os.close(fd)
    except (OSError, subprocess.SubprocessError) as exc:
        err = f'could not start browser daemon: {exc}'
        print(f'dashboard: {err}', file=sys.stderr, flush=True)
        return None, err
    deadline = time.monotonic() + _START_TIMEOUT
    while time.monotonic() < deadline:
        if _daemon_healthy(sock):
            return sock, ''
        time.sleep(0.05)
    err = f'browser daemon did not become ready at {sock} (see {log_path})'
    print(f'dashboard: {err}', file=sys.stderr, flush=True)
    return None, err


def _ensure_local_daemon(sock_path=None, *, daemon_script=None, popen=subprocess.Popen, scope_check=None):
    sock, _ = _ensure_local_daemon_detail(
        sock_path, daemon_script=daemon_script, popen=popen, scope_check=scope_check,
    )
    return sock


def reserve_local_browser_detail(session_id, repo, tmux_socket='', *, sock_path=None):
    """Reserve a fixed loopback browser endpoint on this host; returns (status_dict, '') or (None, reason)."""
    sock = sock_path or browser_control_socket()
    if not _daemon_healthy(sock):
        sock, err = _ensure_local_daemon_detail(sock)
        if not sock:
            return None, err
    try:
        status, data = _unix_request(
            sock, 'POST', '/reserve',
            {'sessionId': session_id, 'repo': repo or 'default', 'tmuxSocket': tmux_socket or ''},
        )
    except (OSError, ValueError, http.client.HTTPException) as exc:
        err = f'browser reserve failed: {exc}'
        print(f'dashboard: browser reserve failed for {session_id}: {exc}', file=sys.stderr, flush=True)
        return None, err
    url = valid_browser_url(data.get('cdpUrl')) if status == 200 else None
    port = data.get('port') if isinstance(data, dict) else None
    if not url or not isinstance(port, int) or isinstance(port, bool) or port <= 0:
        detail = data.get('error') or f'HTTP {status}'
        err = f'browser reserve failed: {detail}'
        print(f'dashboard: browser reserve failed for {session_id}: {detail}', file=sys.stderr, flush=True)
        return None, err
    return data, ''


def reserve_local_browser(session_id, repo, tmux_socket='', *, sock_path=None):
    """Reserve a fixed loopback browser endpoint on this host without launching Chromium."""
    data, _ = reserve_local_browser_detail(session_id, repo, tmux_socket=tmux_socket, sock_path=sock_path)
    return valid_browser_url(data.get('cdpUrl')) if data else None


def resolve_local_browser(session_id, *, sock_path=None):
    """Resolve the local browser reservation status dict for session_id, or None when absent."""
    sock = sock_path or browser_control_socket()
    try:
        if not _cb_slots.check_private_socket(Path(sock)):
            return None
        from urllib.parse import quote
        status, data = _unix_request(sock, 'GET', f'/resolve?sessionId={quote(session_id, safe="")}')
        if status == 200 and isinstance(data, dict) and data.get('port'):
            return data
        return None
    except (OSError, ValueError, http.client.HTTPException) as exc:
        print(f'dashboard: browser resolve failed for {session_id}: {exc}', file=sys.stderr, flush=True)
        return None


def release_local_browser(session_id, *, sock_path=None):
    """Release a local terminal browser reservation (best-effort; ignores absent daemon)."""
    sock = sock_path or browser_control_socket()
    try:
        if not _cb_slots.check_private_socket(Path(sock)):
            return False
        status, _ = _unix_request(sock, 'POST', '/release', {'sessionId': session_id})
        return status == 200
    except (OSError, ValueError, http.client.HTTPException) as exc:
        print(f'dashboard: browser release warning for {session_id}: {exc}', file=sys.stderr, flush=True)
        return False


_REMOTE_BROWSER_PY = """
import base64
import http.client, json, os, socket, stat, subprocess, sys, time
from pathlib import Path
op, script, sid, repo, tmux_sock = sys.argv[1:6]
if script:
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(script))))
    if root not in sys.path:
        sys.path.insert(0, root)
    from conveyor.browser import browserd, cli, launch, slots
    state_dir = browserd.default_runtime_dir()
    sock_path = browserd.default_control_socket()
    max_bytes = slots.MAX_SOCKET_BYTES
    def check_sock():
        return slots.check_private_socket(sock_path)
    def make_conn(timeout):
        return cli.UnixHTTPConnection(str(sock_path), timeout=timeout)
elif op == 'release':
    # Old pinned checkouts may lack conveyor/browser/ while the host daemon is already running.
    override = (os.environ.get('CB_BROWSER_STATE_DIR') or '').strip()
    xdg = (os.environ.get('XDG_RUNTIME_DIR') or '').strip()
    state_dir = Path(override) if override else (Path(xdg) / 'conveyor-browser' if xdg else Path(f'/tmp/cb-{os.getuid()}'))
    sock_path = state_dir / 'browserd.sock'
    max_bytes = 103
    def check_sock():
        if not os.path.lexists(state_dir):
            return False
        pfd = os.open(state_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            pst = os.fstat(pfd)
            if not stat.S_ISDIR(pst.st_mode) or pst.st_uid != os.getuid() or (stat.S_IMODE(pst.st_mode) & 0o077):
                raise PermissionError(f'unsafe runtime directory {state_dir}')
        finally:
            os.close(pfd)
        try:
            st = os.lstat(sock_path)
        except FileNotFoundError:
            return False
        if not stat.S_ISSOCK(st.st_mode) or st.st_uid != os.getuid():
            raise PermissionError(f'unsafe browser socket {sock_path}')
        return True
    class _RelConn(http.client.HTTPConnection):
        def connect(self):
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(self.timeout)
            s.connect(str(sock_path))
            self.sock = s
    def make_conn(timeout):
        return _RelConn('localhost', timeout=timeout)
else:
    sys.exit(0)
def req(method, path, payload=None, timeout=3.0):
    if not check_sock():
        raise FileNotFoundError(str(sock_path))
    c = make_conn(timeout)
    try:
        hdrs = {'X-Conveyor-Browser': '1'}
        body = None
        if payload is not None:
            body = json.dumps(payload).encode('utf-8')
            hdrs['Content-Type'] = 'application/json'
        c.request(method, path, body=body, headers=hdrs)
        r = c.getresponse()
        raw = r.read()
        return r.status, (json.loads(raw.decode('utf-8')) if raw else {})
    finally:
        c.close()
def healthy():
    try:
        if not check_sock():
            return False
        st, data = req('GET', '/health', timeout=1.5)
        return st == 200 and bool(data.get('ok'))
    except Exception:
        return False
if op == 'release':
    try:
        if check_sock():
            req('POST', '/release', {'sessionId': sid})
    except Exception as exc:
        print(f'browserd release warning: {exc}', file=sys.stderr)
    sys.exit(0)
if len(os.fsencode(str(sock_path))) > max_bytes:
    print(f'browserd socket path exceeds {max_bytes} bytes: {sock_path}', file=sys.stderr)
    sys.exit(1)
if not healthy():
    if not os.path.isfile(script):
        sys.exit(0)
    try:
        slots.ensure_private_dir(state_dir)
        check_sock()
    except OSError as exc:
        print(f'browserd unsafe runtime path {state_dir}: {exc}', file=sys.stderr)
        sys.exit(1)
    cmd = [sys.executable, '-B', script, '--runtime-dir', str(state_dir)]
    prof = (os.environ.get('CB_BROWSER_PROFILES_DIR') or '').strip()
    if prof:
        cmd.extend(['--profiles-dir', prof])
    if not (os.environ.get('CB_BROWSER_STATE_DIR') or '').strip():
        cmd, _ = launch.wrap_linux_scope(cmd)
    log_path = state_dir / 'browserd.log'
    fd = slots.open_private_log(log_path)
    try:
        subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=fd,
                         start_new_session=True, close_fds=True)
    finally:
        os.close(fd)
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        if healthy():
            break
        time.sleep(0.05)
    else:
        print(f'browserd did not become ready at {sock_path}', file=sys.stderr)
        sys.exit(1)
st, data = req('POST', '/reserve', {'sessionId': sid, 'repo': repo, 'tmuxSocket': tmux_sock})
url = str(data.get('cdpUrl') or '').strip()
if st != 200 or not url:
    print(f'browserd reserve failed: {data.get("error") or st}', file=sys.stderr)
    sys.exit(1)
print(url)
""".strip()


def remote_browser_resolve_sh(cwd, engine, *, release_fallback=False, missing_engine_msg='', missing_python_msg=''):
    """POSIX snippet resolving pinned engine root -> `$bd` (browserd.py) and Python 3.9+ -> `$py`."""
    q_cwd = shlex.quote(cwd) if isinstance(cwd, str) else "''"
    q_eng = shlex.quote(engine) if (
        isinstance(engine, str) and engine.startswith('/') and not _base.CONTROL_CHAR.search(engine)
    ) else "''"
    if release_fallback:
        miss_bd = (
            '[ -z "$bd" ] && [ -n "$eng" ] && [ -f "$eng/conveyor/browser/browserd.py" ] '
            '&& bd="$eng/conveyor/browser/browserd.py"; '
        )
    elif missing_engine_msg:
        miss_bd = f'[ -n "$bd" ] || {{ echo {shlex.quote(missing_engine_msg)} >&2; exit 65; }}; '
    else:
        miss_bd = '[ -n "$bd" ] || exit 0; '
    if missing_python_msg:
        miss_py = f'[ -n "$py" ] || {{ echo {shlex.quote(missing_python_msg)} >&2; exit 66; }}; '
    else:
        miss_py = '[ -n "$py" ] || { echo "browserd: Python 3.9+ not found on remote host" >&2; exit 0; }; '
    return (
        f'cwd={q_cwd}; eng={q_eng}; '
        'PATH="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin"; '
        'pin_res=""; root=""; '
        'if [ -n "$cwd" ]; then '
        'p="$cwd/.conveyor/project.json"; e="$cwd/.git/conveyor-engine.json"; '
        'if [ ! -e "$p" ] && [ ! -L "$p" ]; then '
        '[ -n "$eng" ] && [ -f "$eng/conveyor/browser/browserd.py" ] && root="$eng"; '
        'elif [ ! -L "$p" ] && [ -f "$p" ] && [ -n "$eng" ] && [ -f "$eng/conveyor/lib/pluginpin.sh" ]; then '
        f'pin_res=$(bash -c {shlex.quote(_term_create.TERM_PLUGINPIN_SH)} _ '
        '"$eng/conveyor/lib/pluginpin.sh" "$p" "$e" 2>/dev/null) || pin_res=""; '
        'case "$pin_res" in '
        'none) [ -f "$eng/conveyor/browser/browserd.py" ] && root="$eng" ;; '
        'commit:*) c=${pin_res#commit:}; '
        '[ -n "$c" ] && root="${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$c" ;; '
        'esac; '
        'fi; '
        'else '
        '[ -n "$eng" ] && [ -f "$eng/conveyor/browser/browserd.py" ] && root="$eng"; '
        'fi; '
        'bd=""; [ -n "$root" ] && [ -f "$root/conveyor/browser/browserd.py" ] && bd="$root/conveyor/browser/browserd.py"; '
        f'{miss_bd}'
        'py=""; for c in python3 python /opt/homebrew/bin/python3 /usr/local/bin/python3; do '
        'command -v "$c" >/dev/null 2>&1 || continue; '
        '"$c" -c "import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)" </dev/null >/dev/null 2>&1 || continue; '
        'py=$c; break; done; '
        f'{miss_py}'
    )


_REMOTE_BROWSER_PY_B64 = base64.b64encode(_REMOTE_BROWSER_PY.encode('utf-8')).decode('ascii')


def remote_browser_shell_reserve_sh(session_id, repo, remote_sock):
    """Best-effort single-line POSIX snippet reserving a remote browser port inside _term_host_shell_cmd."""
    q_sid = shlex.quote(session_id or '')
    q_repo = shlex.quote(repo or 'default')
    q_sock = shlex.quote(remote_sock or '')
    # Base64 avoids embedded newlines and nested single-quote expansion inside tmux new-session commands.
    py_boot = f'import base64;exec(base64.b64decode("{_REMOTE_BROWSER_PY_B64}").decode())'
    return (
        'if [ -z "${CB_BROWSER_URL:-}" ] && [ -n "$b" ]; then '
        'cb_root=${b%/bin}; cb_bd="$cb_root/conveyor/browser/browserd.py"; '
        'if [ -f "$cb_bd" ]; then '
        'cb_url=$(PATH="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin"; '
        'cb_py=""; for c in python3 python /opt/homebrew/bin/python3 /usr/local/bin/python3; do '
        'command -v "$c" >/dev/null 2>&1 || continue; '
        '"$c" -c "import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)" </dev/null >/dev/null 2>&1 || continue; '
        'cb_py=$c; break; done; '
        f'[ -n "$cb_py" ] && exec "$cb_py" -B -c {shlex.quote(py_boot)} '
        f'reserve "$cb_bd" {q_sid} {q_repo} {q_sock} 2>/dev/null || true); '
        'case "$cb_url" in http://127.0.0.1:[1-9]*) '
        'cb_port=${cb_url#http://127.0.0.1:}; '
        'case "$cb_port" in *[!0-9]*) ;; *) '
        'if [ "$cb_port" -le 65535 ] 2>/dev/null; then '
        'export CB_BROWSER_URL="$cb_url" PLAYWRIGHT_MCP_CDP_ENDPOINT="$cb_url"; '
        f'if [ -n {q_sock} ]; then '
        'cb_t=${CONVEYOR_TERM_TMUX_BIN:-$(PATH="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin" command -v tmux 2>/dev/null || true)}; '
        f'[ -n "$cb_t" ] && [ -x "$cb_t" ] && "$cb_t" -N -S {q_sock} set-option -t ={q_sid}: @conveyor_browser "$cb_url" >/dev/null 2>&1 || true; '
        'fi; fi ;; esac ;; esac; '
        'fi; fi'
    )


def _remote_browser_script(op, cwd, engine, sid, repo, remote_sock):
    resolve = remote_browser_resolve_sh(cwd, engine, release_fallback=(op == 'release'))
    return (
        f'{resolve}'
        f'exec "$py" -B -c {shlex.quote(_REMOTE_BROWSER_PY)} '
        f'{shlex.quote(op)} "$bd" {shlex.quote(sid)} {shlex.quote(repo or "default")} {shlex.quote(remote_sock or "")}'
    )


def reserve_remote_browser(target, remote_sock, session_id, repo, cwd, engine=None):
    """Reserve a browser endpoint on the remote build host over isolated SSH (never launches Chromium)."""
    if not engine and not cwd:
        return None
    script = _remote_browser_script('reserve', cwd, engine, session_id, repo, remote_sock)
    argv = _term_host.term_ssh_argv(target, script, tty=False)
    try:
        run = _term_host._term_run_isolated_ssh(argv, _term_host.TERM_SSH_TIMEOUT, 'remote browser reserve')
    except (_auth.Refused, OSError, subprocess.SubprocessError) as exc:
        print(f'dashboard: remote browser reserve failed on {target}: {exc}', file=sys.stderr, flush=True)
        return None
    if run.returncode != 0:
        err = (run.stderr or '').strip()
        print(f'dashboard: remote browser reserve failed on {target}: {err or f"exit {run.returncode}"}',
              file=sys.stderr, flush=True)
        return None
    out = (run.stdout.strip().splitlines() or [''])[-1].strip()
    if not out:
        return None
    url = valid_browser_url(out)
    if not url:
        print(f'dashboard: remote browser reserve returned invalid url on {target}: {out!r}',
              file=sys.stderr, flush=True)
        return None
    return url


def release_remote_browser(target, remote_sock, session_id, cwd='', engine=None):
    """Release a browser reservation on the remote build host over isolated SSH (best-effort)."""
    script = _remote_browser_script('release', cwd, engine, session_id, '', remote_sock)
    argv = _term_host.term_ssh_argv(target, script, tty=False)
    try:
        run = _term_host._term_run_isolated_ssh(argv, _term_host.TERM_SSH_TIMEOUT, 'remote browser release')
        if run.returncode != 0:
            err = (run.stderr or '').strip()
            print(f'dashboard: remote browser release warning on {target}: {err or f"exit {run.returncode}"}',
                  file=sys.stderr, flush=True)
            return False
        return True
    except (_auth.Refused, OSError, subprocess.SubprocessError) as exc:
        print(f'dashboard: remote browser release warning on {target}: {exc}', file=sys.stderr, flush=True)
        return False
