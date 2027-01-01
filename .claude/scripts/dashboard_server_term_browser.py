# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: per-terminal browser endpoint reservation and release for local and
# remote conveyor-term sessions (never discovers or launches Chromium).
import base64
import http.client
import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term_create as _term_create
import dashboard_server_term_host as _term_host
import dashboard_term_state as _state

_ROOT = os.path.dirname(os.path.dirname(_base.HERE))
if _ROOT not in sys.path:
    sys.path.insert(0, _ROOT)
from conveyor.browser import browserd as _cb_browserd
from conveyor.browser import relay as _cb_relay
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


def _ensure_local_daemon_detail(sock_path=None, *, daemon_script=None, popen=subprocess.Popen, scope_check=None):
    sock = sock_path or browser_control_socket()
    try:
        _cb_relay.ensure_daemon(Path(sock), script=Path(daemon_script or _BROWSE_DAEMON),
                                python=_find_python39, popen=popen, scope_check=scope_check)
    except (OSError, RuntimeError, ValueError, http.client.HTTPException, subprocess.SubprocessError) as exc:
        err = _cb_relay.SERVICE_ERROR + str(exc)
        print(f'dashboard: {err}', file=sys.stderr, flush=True)
        return None, err
    return sock, ''


def _ensure_local_daemon(sock_path=None, *, daemon_script=None, popen=subprocess.Popen, scope_check=None):
    sock, _ = _ensure_local_daemon_detail(
        sock_path, daemon_script=daemon_script, popen=popen, scope_check=scope_check,
    )
    return sock


def reserve_local_browser_detail(session_id, repo, tmux_socket='', *, sock_path=None):
    """Reserve a fixed loopback browser endpoint on this host; returns (status_dict, '') or (None, reason)."""
    sock, err = _ensure_local_daemon_detail(sock_path)
    if not sock:
        return None, err
    try:
        status, data = _cb_relay._unix_req(
            Path(sock), 'POST', '/reserve',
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


def resolve_local_browser(session_id, *, sock_path=None, require_current=True):
    """Resolve a reservation, requiring current service code for a new view."""
    sock = sock_path or browser_control_socket()
    try:
        if not _cb_slots.check_private_socket(Path(sock)):
            return None
        if require_current and _cb_relay._health(Path(sock)) != _cb_slots.service_digest(Path(_BROWSE_DAEMON).resolve().parent):
            return None
        from urllib.parse import quote
        status, data = _cb_relay._unix_req(Path(sock), 'GET', f'/resolve?sessionId={quote(session_id, safe="")}')
        if status == 200 and isinstance(data, dict) and data.get('port'):
            return data
        return None
    except (OSError, RuntimeError, ValueError, http.client.HTTPException) as exc:
        print(f'dashboard: browser resolve failed for {session_id}: {exc}', file=sys.stderr, flush=True)
        return None


def release_local_browser(session_id, *, sock_path=None):
    """Release a local terminal browser reservation (best-effort; ignores absent daemon)."""
    sock = sock_path or browser_control_socket()
    try:
        if not _cb_slots.check_private_socket(Path(sock)):
            return False
        status, _ = _cb_relay._unix_req(Path(sock), 'POST', '/release', {'sessionId': session_id})
        return status == 200
    except (OSError, ValueError, http.client.HTTPException) as exc:
        print(f'dashboard: browser release warning for {session_id}: {exc}', file=sys.stderr, flush=True)
        return False


_REMOTE_BROWSER_PY = """
import base64
import http.client, json, os, socket, stat, sys
from pathlib import Path
op, script, sid, repo, tmux_sock = sys.argv[1:6]
if script:
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(script))))
    if root not in sys.path:
        sys.path.insert(0, root)
    from conveyor.browser import browserd, cli, relay, slots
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
try:
    relay.ensure_daemon(sock_path, script=Path(script))
except (OSError, RuntimeError, ValueError, http.client.HTTPException) as exc:
    sys.exit(relay.SERVICE_ERROR + str(exc))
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
