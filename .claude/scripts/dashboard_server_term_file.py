# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: read-only file route (GET /api/terms/<id>/file?path=<path>) serving files
# from a terminal session's machine (local or over isolated SSH) in a new browser tab (#3865).
import base64
import binascii
import errno
import html
import inspect
import json
import os
import re
import shlex
import socket
import stat
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_policy as _term_policy
import dashboard_server_tracker as _tracker

TERM_FILE_MAX_BYTES = _base.TERM_MEDIA_MAX_BYTES  # 25 MiB file read limit
TERM_FILE_MAX_LINE = 10_000_000
TERM_FILE_SSH_TIMEOUT = 30
TERM_FILE_SANDBOX_CSP = (
    "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
    "img-src data: blob:; font-src data:; connect-src 'none'; form-action 'none'; "
    "frame-ancestors 'self'; sandbox allow-scripts"
)
_TERM_FILE_LINE_TYPES = frozenset({'text/plain; charset=utf-8', 'text/html; charset=utf-8', 'image/svg+xml'})
_TERM_FILE_TEXT_EXTS = frozenset({'.md', '.txt', '.json', '.log', '.sh', '.py', '.js', '.css'})
_TERM_FILE_TYPES = {
    '.html': ('text/html; charset=utf-8', True),
    '.htm': ('text/html; charset=utf-8', True),
    '.svg': ('image/svg+xml', True),
    '.png': (_base.SHOT_TYPES['png'], False),
    '.jpg': (_base.SHOT_TYPES['jpg'], False),
    '.jpeg': (_base.SHOT_TYPES['jpg'], False),
    '.gif': (_base.SHOT_TYPES['gif'], False),
    '.webp': (_base.SHOT_TYPES['webp'], False),
    '.pdf': ('application/pdf', False),
    '.mp4': ('video/mp4', False),
    '.webm': ('video/webm', False),
    '.mov': ('video/quicktime', False),
    '.mp3': ('audio/mpeg', False),
    '.m4a': ('audio/mp4', False),
    '.wav': ('audio/wav', False),
    '.ogg': ('audio/ogg', False),
    **{ext: ('text/plain; charset=utf-8', False) for ext in _TERM_FILE_TEXT_EXTS},
}
_TERM_FILE_RANGE_RE = re.compile(r'^bytes=(\d*)-(\d*)$')
_TERM_FILE_REMOTE_ERR_CODES = frozenset({403, 404, 413, 500})
_TERM_FILE_ERR_HEADERS = {'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store'}

# Remote counterpart to _term_file_read_bytes(): resolves realpath, rejects non-regular/unreadable/oversize files,
# opens with O_NONBLOCK | O_NOFOLLOW, re-checks fstat, and prints "OK <json real>\n<base64>" or "ERR <code> <msg>".
# With a fourth argument, the text of _term_file_nofollow_source(), a link anywhere in the path is refused, as follow=False does there.
_TERM_FILE_REMOTE_PY = """import base64, errno, json, os, stat, sys
p, lim = sys.argv[1], int(sys.argv[2])
def err(c, m):
    print(f'ERR {c} {m}')
    sys.exit(0)
def os_err(e):
    if e.errno in (errno.ENOENT, errno.ENOTDIR):
        err(404, 'File not found.')
    if e.errno in (errno.EACCES, errno.EPERM, errno.EISDIR, errno.ELOOP):
        err(403, 'File is not readable.')
    err(500, 'Could not access file.')
if p.startswith('~/'):
    p = os.path.expanduser(p)
elif not os.path.isabs(p):
    p = os.path.join(sys.argv[3], p)
if not os.path.isabs(p):
    err(500, 'Could not find the terminal folder.')
if sys.argv[4:]:
    exec(sys.argv[4])
    try:
        real, fd = _term_file_open_nofollow(nofollow, p)
    except OSError as e:
        os_err(e)
    except ValueError as e:
        err(403, str(e).encode('ascii', 'backslashreplace').decode())
else:
    real = os.path.realpath(p)
    try:
        st = os.stat(real)
    except OSError as e:
        os_err(e)
    if stat.S_ISDIR(st.st_mode):
        err(403, 'Path is a folder, not a file.')
    if not stat.S_ISREG(st.st_mode):
        err(403, 'Path is not a regular file.')
    if st.st_size > lim:
        err(413, f'File is too large (max 25 MiB).|{st.st_size}')
    flags = os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_NOFOLLOW', 0)
    try:
        fd = os.open(real, flags)
    except OSError as e:
        os_err(e)
with os.fdopen(fd, 'rb') as f:
    fst = os.fstat(f.fileno())
    if stat.S_ISDIR(fst.st_mode):
        err(403, 'Path is a folder, not a file.')
    if not stat.S_ISREG(fst.st_mode):
        err(403, 'Path is not a regular file.')
    if fst.st_size > lim:
        err(413, f'File is too large (max 25 MiB).|{fst.st_size}')
    data = f.read(lim + 1)
if len(data) > lim:
    err(413, f'File is too large (max 25 MiB).|{len(data)}')
print('OK ' + json.dumps(real))
sys.stdout.write(base64.b64encode(data).decode('ascii'))
"""


def term_local_host():
    """Local machine hostname for matching file://<host>/... links in local terminal sessions."""
    return socket.gethostname().strip()


def term_local_sessions(stdout, parse_line):
    """Parse local tmux list-sessions output, tagging each session with the local machine hostname."""
    host = term_local_host()
    sessions = []
    for line in stdout.splitlines():
        item = parse_line(line)
        if item is not None:
            item['host'] = host
            sessions.append(item)
    return sessions


def term_is_file_path(path):
    """Whether path matches /api/terms/<id>/file (single segment)."""
    return _term._term_subpath_session_id(path, '/file') is not None


def _term_file_parse_query(query):
    """Strict allowlist parser for GET /api/terms/<id>/file?path=<path>[&line=<n>]."""
    if not query:
        return None, None
    try:
        q = urllib.parse.parse_qs(query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        return None, None
    keys = set(q)
    if keys not in ({'path'}, {'path', 'line'}) or len(q['path']) != 1:
        return None, None
    raw = q['path'][0]
    if not raw or _base.CONTROL_CHAR.search(raw):
        return None, None
    if 'line' not in q:
        return raw, None
    if len(q['line']) != 1:
        return None, None
    raw_line = q['line'][0]
    if not raw_line or len(raw_line) > len(str(TERM_FILE_MAX_LINE)) or not (raw_line.isascii() and raw_line.isdigit()):
        return None, None
    line = int(raw_line)
    if line < 1 or line > TERM_FILE_MAX_LINE:
        return None, None
    return raw, line


def _term_file_render_line_html(real_path, text, target_line):
    """Render a lightweight HTML-escaped line-numbered view highlighting target_line."""
    title = html.escape(os.path.basename(real_path), quote=True)
    lines = text.splitlines()
    rows = []
    for idx, line_text in enumerate(lines, 1):
        cls = 'ln hit' if idx == target_line else 'ln'
        esc = html.escape(line_text, quote=True)
        rows.append(
            f'<span id="L{idx}" class="{cls}">'
            f'<a class="num" href="#L{idx}">{idx}</a>'
            f'<span class="src">{esc}</span></span>'
        )
    doc = (
        '<!doctype html><html lang="en"><head><meta charset="utf-8">'
        f'<title>{title}:{target_line}</title>'
        '<style>'
        ':root{color-scheme:dark light;--bg:#0b0e14;--fg:#e6ebf4;--muted:#7c879d;--bar:#11151d;--border:#262f40;--hit:rgba(243,196,108,.22);--hit-num:#f3c46c}'
        '@media (prefers-color-scheme:light){:root{--bg:#fbfcfe;--fg:#171c26;--muted:#525f75;--bar:#f2f5fa;--border:#d4dbe7;--hit:rgba(243,196,108,.35);--hit-num:#8a5a00}}'
        '*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.5 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}'
        'header{position:sticky;top:0;padding:6px 12px;background:var(--bar);border-bottom:1px solid var(--border);font-size:12px;color:var(--muted)}'
        'main{padding:8px 0}.ln{display:flex;padding:0 12px;white-space:pre}'
        '.ln.hit{background:var(--hit)}.num{flex:0 0 4.5em;padding-right:1em;text-align:right;color:var(--muted);text-decoration:none;user-select:none}'
        '.ln.hit .num{color:var(--hit-num);font-weight:700}.src{flex:1 1 auto}'
        '</style></head><body>'
        f'<header>{title} · line {target_line}</header>'
        f'<main>{"".join(rows)}</main>'
        f'<script>const el=document.getElementById("L{target_line}");if(el)el.scrollIntoView({{block:"center"}});</script>'
        '</body></html>'
    )
    return doc.encode('utf-8')


def _term_file_map_os_error(err):
    refuse = _term_grants._term_refuse
    if err.errno in (errno.ENOENT, errno.ENOTDIR):
        return refuse('File not found.', 404, 'file-not-found')
    if err.errno in (errno.EACCES, errno.EPERM, errno.EISDIR, errno.ELOOP):
        return refuse('File is not readable.', 403, 'file-forbidden')
    return refuse('Could not access file.', 500, 'file-error')


def _term_file_too_large(size_bytes=None):
    exc = _term_grants._term_refuse('File is too large (max 25 MiB).', 413, 'file-too-large')
    if size_bytes is not None:
        exc.file_size = int(size_bytes)
    return exc


def _term_file_is_range_type(ctype):
    return isinstance(ctype, str) and ctype.startswith(('video/', 'audio/'))


def _term_file_parse_range(header_val, total_len):
    """Parse a single HTTP Range header into ('full', None, None), ('slice', start, end),
    ('ignore', None, None), or ('invalid', None, None)."""
    if not header_val:
        return ('full', None, None)
    m = _TERM_FILE_RANGE_RE.fullmatch(header_val.strip())
    if not m:
        return ('ignore', None, None)
    raw_start, raw_end = m.group(1), m.group(2)
    if not raw_start and not raw_end:
        return ('invalid', None, None)
    if total_len <= 0:
        return ('invalid', None, None)
    if not raw_start:
        suffix = int(raw_end)
        if suffix <= 0:
            return ('invalid', None, None)
        return ('slice', max(0, total_len - suffix), total_len - 1)
    start = int(raw_start)
    if start >= total_len:
        return ('invalid', None, None)
    end = total_len - 1 if not raw_end else min(int(raw_end), total_len - 1)
    if start > end:
        return ('invalid', None, None)
    return ('slice', start, end)


def _term_file_open_nofollow(nofollow, path):
    """(the real path, a descriptor) of the regular file at an absolute path, with nofollow (conveyor/pylib/nofollow.py).
    ValueError when the file or a folder of the path is a link. Only the home folder and a folder directly in / can be
    reached through one (/home, or /tmp of macOS): the system makes those. A .. goes up only from a real folder, never
    from a link, those two included. Each part, .. too, is opened from the folder before it, never worked out as text, so
    the path means what it means to the system. It also runs on the build host, by its source text."""
    # A handle that needs search permission only, as a step through a folder does: a folder can be entered but not listed.
    step = getattr(os, 'O_PATH', getattr(os, 'O_SEARCH', os.O_RDONLY)) | os.O_DIRECTORY
    home = [p for p in os.path.normpath(os.path.expanduser('~')).split('/') if p]
    *folders, name = [p for p in path.split('/') if p not in ('', '.')] or ['']
    at, linked, real = [], 0, '/'  # the names of the open folder, how many of them lead to the last link, its real path
    fd = os.open('/', step)
    try:
        for i, part in enumerate(folders):
            flags = step | os.O_NOFOLLOW
            if part == '..':
                if at and len(at) == linked:
                    raise ValueError(f"directory {'/' + '/'.join(at)!r}: symlink")
                at, real = at[:-1], os.path.dirname(real)
            else:
                system = not at or len(at) < len(home) and (at + folders[i:])[:len(home)] == home
                at, real = [*at, part], os.path.join(real, part)
                if system and stat.S_ISLNK(os.lstat(part, dir_fd=fd).st_mode):
                    flags, linked, real = step, len(at), os.path.realpath(real)
            try:
                child = os.open(part, flags, dir_fd=fd)
            except FileNotFoundError:
                raise
            except OSError as e:
                raise nofollow._open_err(e, fd, part, '/' + '/'.join(at), True, label='directory') from None
            os.close(fd)
            fd = child
        return os.path.join(real, name), nofollow.open_regular(fd, name, single_link=False, label='file')
    finally:
        os.close(fd)


def _term_file_nofollow():
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib import nofollow
    return nofollow


def _term_file_nofollow_source():
    """Python that defines nofollow and _term_file_open_nofollow() on a build host, which can have no Conveyor checkout."""
    return ('import types\nnofollow = types.ModuleType("nofollow")\n'
            f'exec({inspect.getsource(_term_file_nofollow())!r}, nofollow.__dict__)\n'
            + inspect.getsource(_term_file_open_nofollow))


def _term_file_open(raw_path, lim):
    """(real path, descriptor) of the regular file that raw_path resolves to, at most lim bytes."""
    refuse = _term_grants._term_refuse
    real = os.path.realpath(raw_path)
    try:
        st = os.stat(real)
    except OSError as e:
        raise _term_file_map_os_error(e) from None
    if stat.S_ISDIR(st.st_mode):
        raise refuse('Path is a folder, not a file.', 403, 'file-forbidden')
    if not stat.S_ISREG(st.st_mode):
        raise refuse('Path is not a regular file.', 403, 'file-forbidden')
    if st.st_size > lim:
        raise _term_file_too_large(st.st_size)
    flags = os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_NOFOLLOW', 0)
    try:
        return real, os.open(real, flags)
    except OSError as e:
        raise _term_file_map_os_error(e) from None


def _term_file_read_bytes(raw_path, max_bytes=None, range_header=None, *, follow=True):
    """Resolve raw_path with realpath and read up to max_bytes (or a validated Range slice) locally. With follow=False,
    a link anywhere in raw_path is refused (_term_file_open_nofollow())."""
    lim = TERM_FILE_MAX_BYTES if max_bytes is None else max_bytes
    refuse = _term_grants._term_refuse
    if follow:
        real, fd = _term_file_open(raw_path, lim)
    else:
        try:
            real, fd = _term_file_open_nofollow(_term_file_nofollow(), raw_path)
        except OSError as e:
            raise _term_file_map_os_error(e) from None
        except ValueError as e:
            raise refuse(str(e), 403, 'file-forbidden') from None
    with os.fdopen(fd, 'rb') as f:
        fst = os.fstat(f.fileno())
        if stat.S_ISDIR(fst.st_mode):
            raise refuse('Path is a folder, not a file.', 403, 'file-forbidden')
        if not stat.S_ISREG(fst.st_mode):
            raise refuse('Path is not a regular file.', 403, 'file-forbidden')
        if fst.st_size > lim:
            raise _term_file_too_large(fst.st_size)
        if range_header is not None and _term_file_is_range_type(_TERM_FILE_TYPES.get(os.path.splitext(real)[1].lower(), ('', False))[0]):
            mode, start, end = _term_file_parse_range(range_header, fst.st_size)
            if mode == 'invalid':
                return real, b'', (mode, fst.st_size, None, None)
            if mode == 'slice':
                f.seek(start)
                data = f.read(end - start + 1)
                return real, data, (mode, fst.st_size, start, start + len(data) - 1 if data else end)
        data = f.read(lim + 1)
    if len(data) > lim:
        raise _term_file_too_large(len(data))
    return real, data, ('full', len(data), None, None)


def _term_file_tmux_args(sid, path):
    args = ['has-session', '-t', f'={sid}']
    if not path.startswith(('/', '~/')):
        args.extend([';', 'display-message', '-p', '-t', f'={sid}:', '#{pane_current_path}'])
    return args


def _term_file_remote_script(raw_sid, raw_path, max_bytes, cached_sock, follow):
    py_cmd = f'exec python3 -c {shlex.quote(_TERM_FILE_REMOTE_PY)} {shlex.quote(raw_path)} {int(max_bytes)}'
    if cached_sock is not None:
        sock_part = f's={shlex.quote(cached_sock)}'
    else:
        sock_part = _term_host._TERM_REMOTE_SOCK_PROBE_SCRIPT
    return (
        f'{sock_part} && {_term_host._TERM_REMOTE_TMUX_RESOLVE} '
        f'&& cwd=$("$t" -N -S "$s" {shlex.join(_term_file_tmux_args(raw_sid, raw_path))}) '
        f'&& {py_cmd} "$cwd"{"" if follow else " " + shlex.quote(_term_file_nofollow_source())}'
    )


def _term_file_parse_remote_output(text, max_bytes):
    """Strictly parse remote reader output: 'OK <json real>\\n<base64>' or 'ERR <code> <msg>'."""
    refuse = _term_grants._term_refuse
    if '\n' not in text:
        raise refuse('unexpected remote file reply', 502, 'tmux-failed')
    head, rest = text.split('\n', 1)
    head = head.removesuffix('\r')
    if head.startswith('ERR '):
        parts = head.split(' ', 2)
        if (len(parts) != 3 or not (parts[1].isascii() and parts[1].isdigit())
                or int(parts[1]) not in _TERM_FILE_REMOTE_ERR_CODES or not parts[2] or rest):
            raise refuse('unexpected remote file reply', 502, 'tmux-failed')
        code = int(parts[1])
        msg = parts[2]
        file_size = None
        if code == 413 and '|' in msg:
            m_msg, m_sz = msg.rsplit('|', 1)
            if m_sz.isascii() and m_sz.isdigit():
                msg, file_size = m_msg, int(m_sz)
        reason = {403: 'file-forbidden', 404: 'file-not-found', 413: 'file-too-large'}.get(code, 'file-error')
        exc = refuse(msg, code, reason)
        if file_size is not None:
            exc.file_size = file_size
        raise exc
    if not head.startswith('OK '):
        raise refuse('unexpected remote file reply', 502, 'tmux-failed')
    try:
        real = json.loads(head[3:])
    except ValueError:
        raise refuse('unexpected remote file reply', 502, 'tmux-failed') from None
    if not isinstance(real, str) or not real.startswith('/'):
        raise refuse('unexpected remote file reply', 502, 'tmux-failed')
    try:
        data = base64.b64decode(''.join(rest.split()).encode('ascii'), validate=True)
    except (UnicodeEncodeError, binascii.Error, ValueError):
        raise refuse('unexpected remote file reply', 502, 'tmux-failed') from None
    if len(data) > max_bytes:
        raise _term_file_too_large(len(data))
    return real, data


def _term_file_read_remote(session_id, raw_path, max_bytes=None, *, follow=True):
    """Verify remote session existence and read raw_path over one isolated SSH call. follow: as _term_file_read_bytes()."""
    lim = TERM_FILE_MAX_BYTES if max_bytes is None else max_bytes
    refuse = _term_grants._term_refuse
    raw_sid = _term_host.term_strip_remote_session_id(session_id)
    if raw_sid is None:
        raise refuse('invalid terminal session id', 400, 'bad-body')
    _, target, _, _ = _term_host._term_require_remote_host()
    with _term_host._TERM_HOST_PROBE_LOCK:
        cached_sock = _term_host._TERM_HOST_SOCK_CACHE.get(target)
    script = _term_file_remote_script(raw_sid, raw_path, lim, cached_sock, follow)
    argv = _term_host.term_ssh_argv(target, script, tty=False)
    run = _term_host._term_run_isolated_ssh(argv, TERM_FILE_SSH_TIMEOUT, 'remote terminal file read')
    if run.returncode != 0:
        if cached_sock is not None and _term_host._term_host_sock_absent(run.stderr):
            with _term_host._TERM_HOST_PROBE_LOCK:
                if _term_host._TERM_HOST_SOCK_CACHE.get(target) == cached_sock:
                    _term_host._TERM_HOST_SOCK_CACHE.pop(target, None)
        _term_host._term_host_check_rc(run, session_id, target, 'could not read remote terminal file')
    out = run.stdout
    if cached_sock is None:
        new_sock, out = _term_host._term_host_split_probe_stdout(out)
        if new_sock is None:
            raise refuse(f'remote conveyor-term socket path on {target} is invalid', 502, 'tmux-failed')
        with _term_host._TERM_HOST_PROBE_LOCK:
            _term_host._TERM_HOST_SOCK_CACHE[target] = new_sock
    return _term_file_parse_remote_output(out, lim)


def _term_file_content_type(real_path, data):
    """Map resolved path extension to (Content-Type, needs_sandbox_csp); unknown binary returns 415."""
    ext = os.path.splitext(real_path)[1].lower()
    known = _TERM_FILE_TYPES.get(ext)
    if known is not None:
        return known
    try:
        data.decode('utf-8')
    except UnicodeDecodeError:
        raise _term_grants._term_refuse('Unsupported binary file type.', 415, 'unsupported-media-type') from None
    return ('text/plain; charset=utf-8', False)


def _term_file_local_path(session_id, path):
    chk = _term.term_tmux_run(*_term_file_tmux_args(session_id, path))
    _term._term_check_tmux_rc(chk, session_id, 'could not access terminal session')
    if path.startswith('~/'):
        path = os.path.expanduser(path)
    elif not os.path.isabs(path):
        path = os.path.join(chk.stdout.removesuffix('\n'), path)
    if not os.path.isabs(path):
        raise _term_grants._term_refuse('Could not find the terminal folder.', 500, 'file-error')
    return path


def _term_file_reply_err(handler, user, status, reason, msg, grant_user=None, session_id=None,
                         *, action='term-file', extra_headers=None):
    extra = {'sessionId': session_id} if session_id is not None else {}
    handler._term_audit(action, user, grant_user or '-', result='refused', status=status, reason=reason, **extra)
    headers = dict(_TERM_FILE_ERR_HEADERS)
    if action == 'term-file':
        headers['Content-Security-Policy'] = "frame-ancestors 'self'"
    if extra_headers:
        headers.update(extra_headers)
    return handler.reply(status, msg, headers)


def _term_file_check_auth(handler, action, session_id):
    """Shared auth, grant, admin, and session-id gate for /file and /chat/media."""
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        _term_file_reply_err(handler, '-', 401, 'unauthenticated', 'log in to use terminals',
                             session_id=session_id, action=action)
        return None, None
    grant = _term_grants.term_check_grant(
        handler.headers.get('Cookie', ''),
        peer_ip=handler.client_address[0],
        host=handler.headers.get('Host', ''),
        server_port=handler.server.server_address[1],
        origin=handler.headers.get('Origin'),
        require_origin=False,
        store=store,
    )
    if grant is None:
        state = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
        if state['enabled'] and state['mode'] == 'local' and _auth.role_of(store, user) != 'admin':
            _term_file_reply_err(handler, user, 403, 'admin-required',
                                 'admin access is required to use terminals',
                                 session_id=session_id, action=action)
            return None, None
        _term_file_reply_err(handler, user, 403, 'grant-required',
                             'terminal access is locked: unlock terminals first',
                             session_id=session_id, action=action)
        return None, None
    if not _term.TERM_SESSION_ID.fullmatch(session_id):
        _term_file_reply_err(handler, user, 400, 'bad-body', 'invalid terminal session id',
                             grant_user=grant['user'], action=action)
        return None, None
    return user, grant


def _term_file_send_raw(handler, code, ctype, data, headers):
    """Send raw bytes without gzip compression (preserves HTTP byte-range and binary media integrity)."""
    handler.send_response(code)
    handler.send_header('Content-Type', ctype)
    handler.send_header('Content-Length', str(len(data)))
    for k, v in headers.items():
        handler.send_header(k, v)
    handler.end_headers()
    handler.wfile.write(data)


def term_file_get(handler, path):
    """GET /api/terms/<id>/file?path=<path>: serve a regular readable file from the session's machine."""
    session_id = _term._term_subpath_session_id(path, '/file')
    user, grant = _term_file_check_auth(handler, 'term-file', session_id)
    if user is None:
        return None
    raw_path, target_line = _term_file_parse_query(urllib.parse.urlsplit(handler.path).query)
    if raw_path is None:
        return _term_file_reply_err(handler, user, 400, 'bad-body', 'invalid terminal file path',
                                    grant_user=grant['user'], session_id=session_id)
    range_hdr = handler.headers.get('Range')
    range_info = ('full', 0, None, None)
    try:
        if _term_host.term_is_remote_session_id(session_id):
            real_path, data = _term_file_read_remote(session_id, raw_path)
            range_info = ('full', len(data), None, None)
        else:
            real_path, data, range_info = _term_file_read_bytes(
                _term_file_local_path(session_id, raw_path), range_header=range_hdr,
            )
        ctype, sandbox_csp = _term_file_content_type(real_path, data)
    except _auth.Refused as e:
        eh = {'X-File-Size': str(e.file_size)} if getattr(e, 'file_size', None) is not None else None
        return _term_file_reply_err(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                                    grant_user=grant['user'], session_id=session_id, extra_headers=eh)
    if target_line is not None and ctype in _TERM_FILE_LINE_TYPES:
        try:
            text = data.decode('utf-8')
        except UnicodeDecodeError:
            text = None
        if text is not None:
            data = _term_file_render_line_html(real_path, text, target_line)
            ctype = 'text/html; charset=utf-8'
            sandbox_csp = True
    headers = dict(_TERM_FILE_ERR_HEADERS)
    # Chat compares this to know if two paths open the same file. Encoded from bytes: a file name can be other than UTF-8.
    headers['X-File-Path'] = urllib.parse.quote(os.fsencode(real_path))
    if sandbox_csp:
        headers['Content-Security-Policy'] = TERM_FILE_SANDBOX_CSP
        headers['Referrer-Policy'] = 'no-referrer'
    else:
        headers['Content-Security-Policy'] = "frame-ancestors 'self'"
    if _term_file_is_range_type(ctype):
        headers['Accept-Ranges'] = 'bytes'
        mode, total_len, start, end = range_info
        if range_hdr and mode == 'full':
            mode, start, end = _term_file_parse_range(range_hdr, total_len)
            if mode == 'slice':
                data = data[start:end + 1]
        if mode == 'invalid':
            headers['Content-Range'] = f'bytes */{total_len}'
            handler._term_audit('term-file', user, grant['user'], result='refused', status=416,
                                reason='range-not-satisfiable', sessionId=session_id)
            return _term_file_send_raw(handler, 416, 'text/plain; charset=utf-8', b'', headers)
        if mode == 'slice':
            headers['Content-Range'] = f'bytes {start}-{end}/{total_len}'
            handler._term_audit('term-file', user, grant['user'], result='ok', mode=grant['mode'],
                                sessionId=session_id, contentType=ctype, bytes=len(data), status=206)
            return _term_file_send_raw(handler, 206, ctype, data, headers)
        handler._term_audit('term-file', user, grant['user'], result='ok', mode=grant['mode'],
                            sessionId=session_id, contentType=ctype, bytes=len(data))
        return _term_file_send_raw(handler, 200, ctype, data, headers)
    if ctype.startswith('image/') or ctype == 'application/pdf':
        handler._term_audit('term-file', user, grant['user'], result='ok', mode=grant['mode'],
                            sessionId=session_id, contentType=ctype, bytes=len(data))
        return _term_file_send_raw(handler, 200, ctype, data, headers)
    handler._term_audit('term-file', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, contentType=ctype, bytes=len(data))
    body = handler.reply_head(200, ctype, data, headers)
    handler.wfile.write(body)
