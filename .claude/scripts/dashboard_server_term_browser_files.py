# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: binary-safe Virtual Browser download route
# (GET /api/terms/<id>/browser/download/<dlId>) for local and remote SSH sessions.
import base64
import binascii
import errno
import http.client
import json
import os
import re
import shlex
import stat
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_browser as _term_browser
import dashboard_server_term_browser_host as _term_browser_host
import dashboard_server_term_file as _term_file
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host

TERM_BROWSER_DL_ID_RE = re.compile(r'^[A-Za-z0-9._-]{1,128}$')
TERM_BROWSER_DL_PREFIX = '/api/terms/'
TERM_BROWSER_DL_SEG = '/browser/download/'
TERM_BROWSER_DL_REMOTE_MAX_BYTES = _base.TERM_MEDIA_MAX_BYTES  # 25 MiB cap for base64 SSH relay
TERM_BROWSER_DL_LOCAL_MAX_BYTES = 256 * 1024 * 1024            # 256 MiB local attachment safety cap
TERM_BROWSER_DL_SSH_TIMEOUT = 60
_DL_REMOTE_ERR_CODES = frozenset({400, 403, 404, 409, 413, 500, 502})


def parse_browser_download_path(path):
    """Match /api/terms/<id>/browser/download/<dlId> (single segment each); return (session_id, dl_id) or None."""
    if not isinstance(path, str) or not path.startswith(TERM_BROWSER_DL_PREFIX):
        return None
    rest = path[len(TERM_BROWSER_DL_PREFIX):]
    if TERM_BROWSER_DL_SEG not in rest:
        return None
    sid, dl_id = rest.split(TERM_BROWSER_DL_SEG, 1)
    if not sid or '/' in sid or not dl_id or '/' in dl_id:
        return None
    return sid, dl_id


def is_valid_dl_id(dl_id):
    """Allowlist check for browser download GUIDs/IDs."""
    return (
        isinstance(dl_id, str)
        and dl_id not in ('.', '..')
        and '%' not in dl_id
        and TERM_BROWSER_DL_ID_RE.fullmatch(dl_id) is not None
    )


def safe_attachment_header(filename):
    """Build a safe Content-Disposition: attachment header preserving UTF-8 names via RFC 5987."""
    raw = str(filename or 'download')
    base = raw.replace('\\', '/').rsplit('/', 1)[-1]
    base = _base.CONTROL_CHAR.sub('', base).strip()
    if base in ('', '.', '..'):
        base = 'download'
    ascii_name = ''.join(ch if 0x20 <= ord(ch) <= 0x7E and ch not in '"\\;' else '_' for ch in base)
    ascii_name = ascii_name.strip() or 'download'
    if ascii_name == base:
        return f'attachment; filename="{ascii_name}"'
    encoded = urllib.parse.quote(base.encode('utf-8'), safe='')
    return f'attachment; filename="{ascii_name}"; filename*=UTF-8\'\'{encoded}'


def _clean_entry_basename(entry):
    """Extract a single safe basename from a download ring-buffer entry."""
    raw = str(entry.get('filePath') or entry.get('suggestedFilename') or entry.get('filename') or '').strip()
    if not raw or _base.CONTROL_CHAR.search(raw):
        return None
    base = raw.replace('\\', '/').rsplit('/', 1)[-1]
    if base in ('', '.', '..') or '/' in base or '\\' in base:
        return None
    return base


def _local_default_download_dir(session_id):
    return os.path.join(
        _term_browser.browser_runtime_dir(),
        'downloads',
        _term_browser._cb_slots.repo_key(session_id),
    )


def resolve_download_entry(entries, dl_id, download_dir):
    """Locate a completed download by dl_id and return (download_dir, safe_basename)."""
    refuse = _term_grants._term_refuse
    entry = next((e for e in (entries or ()) if isinstance(e, dict) and e.get('guid') == dl_id), None)
    if entry is None:
        raise refuse('Download not found.', 404, 'download-not-found')
    if entry.get('state') != 'completed':
        raise refuse('Download is not complete yet.', 409, 'download-incomplete')
    if not download_dir or not os.path.isabs(download_dir):
        raise refuse('Download folder is unavailable.', 500, 'download-dir-error')
    dl_real = os.path.realpath(download_dir)
    if not os.path.isdir(dl_real):
        raise refuse('Download file not found.', 404, 'download-not-found')
    base = _clean_entry_basename(entry)
    if not base:
        raise refuse('Download filename is invalid.', 400, 'bad-download-name')
    return dl_real, base


def _read_regular_file_in_dir(dl_dir, base, max_bytes):
    """Open dl_dir with O_DIRECTORY | O_NOFOLLOW, then open base under dir_fd with O_NOFOLLOW | O_NONBLOCK."""
    refuse = _term_grants._term_refuse
    dir_flags = os.O_RDONLY | os.O_DIRECTORY | getattr(os, 'O_NOFOLLOW', 0)
    try:
        dir_fd = os.open(dl_dir, dir_flags)
    except OSError as exc:
        if exc.errno in (errno.ENOENT, errno.ENOTDIR):
            raise refuse('Download file not found.', 404, 'download-not-found') from None
        raise refuse('Download folder is not readable.', 403, 'download-forbidden') from None
    try:
        file_flags = os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_NOFOLLOW', 0)
        try:
            fd = os.open(base, file_flags, dir_fd=dir_fd)
        except OSError as exc:
            if exc.errno in (errno.ENOENT, errno.ENOTDIR):
                raise refuse('Download file not found.', 404, 'download-not-found') from None
            if exc.errno in (errno.EACCES, errno.EPERM, errno.ELOOP, errno.EISDIR):
                raise refuse('Download file is not readable.', 403, 'download-forbidden') from None
            raise refuse('Could not read download file.', 500, 'download-error') from None
    finally:
        os.close(dir_fd)
    with os.fdopen(fd, 'rb') as f:
        st = os.fstat(f.fileno())
        if not stat.S_ISREG(st.st_mode):
            raise refuse('Download path is not a regular file.', 403, 'download-forbidden')
        if st.st_size > max_bytes:
            raise refuse('Download file exceeds the transfer limit.', 413, 'file-too-large')
        data = f.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise refuse('Download file exceeds the transfer limit.', 413, 'file-too-large')
    return data


def _fetch_local_downloads(port, timeout=3.0):
    conn = http.client.HTTPConnection('127.0.0.1', int(port), timeout=timeout)
    try:
        conn.request('GET', '/cb/v1/downloads', headers={'X-Conveyor-Browser': '1'})
        resp = conn.getresponse()
        raw = resp.read()
        data = json.loads(raw.decode('utf-8')) if raw else {}
        if resp.status != 200 or not isinstance(data, dict):
            return None
        entries = data.get('entries')
        return entries if isinstance(entries, list) else []
    finally:
        conn.close()


def read_local_download(session_id, dl_id, *, resolver=None, fetcher=None, max_bytes=TERM_BROWSER_DL_LOCAL_MAX_BYTES):
    """Resolve and read a completed local browser download; returns (filename, bytes)."""
    refuse = _term_grants._term_refuse
    fetch_fn = fetcher or _fetch_local_downloads
    info = resolver(session_id) if resolver else _term_browser.resolve_local_browser(session_id, require_current=False)
    if not info or not info.get('port'):
        raise refuse('No virtual browser reservation for this session.', 404, 'browser-not-reserved')
    try:
        entries = fetch_fn(info['port'])
    except (OSError, ValueError, http.client.HTTPException) as exc:
        raise refuse(f'Could not read browser downloads: {exc}', 502, 'download-error') from None
    if entries is None:
        raise refuse('Could not read browser downloads.', 502, 'download-error')
    dl_dir = info.get('downloadDir') or _local_default_download_dir(session_id)
    dl_real, filename = resolve_download_entry(entries, dl_id, dl_dir)
    return filename, _read_regular_file_in_dir(dl_real, filename, max_bytes)


_REMOTE_DL_PY = """
import base64, errno, http.client, json, os, re, stat, sys
from pathlib import Path
from urllib.parse import quote
bd_script, sid, dl_id, max_bytes = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
def err(code, msg):
    print(f'ERR {code} {msg}')
    sys.exit(0)
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(bd_script))))
if root not in sys.path:
    sys.path.insert(0, root)
from conveyor.browser import browserd, cli, slots
sock = browserd.default_control_socket()
try:
    if not slots.check_private_socket(sock):
        err(404, 'No virtual browser reservation for this session.')
    conn = cli.UnixHTTPConnection(str(sock), timeout=5.0)
    try:
        conn.request('GET', f'/resolve?sessionId={quote(sid, safe="")}', headers={'X-Conveyor-Browser': '1'})
        r = conn.getresponse()
        raw = r.read()
        info = json.loads(raw.decode('utf-8')) if raw else {}
    finally:
        conn.close()
except Exception as exc:
    err(502, f'Could not query browser daemon: {exc}')
if r.status != 200 or not isinstance(info, dict) or not info.get('port'):
    err(404, 'No virtual browser reservation for this session.')
try:
    hc = http.client.HTTPConnection('127.0.0.1', int(info['port']), timeout=5.0)
    try:
        hc.request('GET', '/cb/v1/downloads', headers={'X-Conveyor-Browser': '1'})
        dr = hc.getresponse()
        draw = dr.read()
        ddata = json.loads(draw.decode('utf-8')) if draw else {}
    finally:
        hc.close()
except Exception as exc:
    err(502, f'Could not read browser downloads: {exc}')
entries = ddata.get('entries') if (dr.status == 200 and isinstance(ddata, dict)) else None
if not isinstance(entries, list):
    err(502, 'Could not read browser downloads.')
entry = next((e for e in entries if isinstance(e, dict) and e.get('guid') == dl_id), None)
if entry is None:
    err(404, 'Download not found.')
if entry.get('state') != 'completed':
    err(409, 'Download is not complete yet.')
dl_dir = str(info.get('downloadDir') or (browserd.default_runtime_dir() / 'downloads' / slots.repo_key(sid)))
if not os.path.isabs(dl_dir):
    err(500, 'Download folder is unavailable.')
dl_real = os.path.realpath(dl_dir)
if not os.path.isdir(dl_real):
    err(404, 'Download file not found.')
raw_name = str(entry.get('filePath') or entry.get('suggestedFilename') or entry.get('filename') or '').strip()
if not raw_name or re.search(r'[\\x00-\\x1f\\x7f]', raw_name):
    err(400, 'Download filename is invalid.')
base = raw_name.replace('\\\\', '/').rsplit('/', 1)[-1]
if base in ('', '.', '..') or '/' in base or '\\\\' in base:
    err(400, 'Download filename is invalid.')
try:
    dir_fd = os.open(dl_real, os.O_RDONLY | os.O_DIRECTORY | getattr(os, 'O_NOFOLLOW', 0))
except OSError as exc:
    if exc.errno in (errno.ENOENT, errno.ENOTDIR):
        err(404, 'Download file not found.')
    err(403, 'Download folder is not readable.')
try:
    flags = os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0) | getattr(os, 'O_NOFOLLOW', 0)
    try:
        fd = os.open(base, flags, dir_fd=dir_fd)
    except OSError as exc:
        if exc.errno in (errno.ENOENT, errno.ENOTDIR):
            err(404, 'Download file not found.')
        err(403, 'Download file is not readable.')
finally:
    os.close(dir_fd)
with os.fdopen(fd, 'rb') as f:
    st = os.fstat(f.fileno())
    if not stat.S_ISREG(st.st_mode):
        err(403, 'Download path is not a regular file.')
    if st.st_size > max_bytes:
        err(413, 'Download file exceeds the 25 MiB remote transfer limit.')
    data = f.read(max_bytes + 1)
if len(data) > max_bytes:
    err(413, 'Download file exceeds the 25 MiB remote transfer limit.')
print('OK ' + json.dumps({'filename': base, 'size': len(data)}))
sys.stdout.write(base64.b64encode(data).decode('ascii'))
""".strip()


def _parse_remote_download_output(text, max_bytes):
    refuse = _term_grants._term_refuse
    if '\n' not in text:
        raise refuse('Unexpected remote download reply.', 502, 'download-error')
    head, rest = text.split('\n', 1)
    head = head.removesuffix('\r')
    if head.startswith('ERR '):
        parts = head.split(' ', 2)
        if (len(parts) != 3 or not (parts[1].isascii() and parts[1].isdigit())
                or int(parts[1]) not in _DL_REMOTE_ERR_CODES or not parts[2] or rest):
            raise refuse('Unexpected remote download reply.', 502, 'download-error')
        code = int(parts[1])
        raise refuse(parts[2], code, 'download-error')
    if not head.startswith('OK '):
        raise refuse('Unexpected remote download reply.', 502, 'download-error')
    try:
        meta = json.loads(head[3:])
    except ValueError:
        raise refuse('Unexpected remote download reply.', 502, 'download-error') from None
    if not isinstance(meta, dict) or not isinstance(meta.get('filename'), str) or not meta['filename']:
        raise refuse('Unexpected remote download reply.', 502, 'download-error')
    try:
        data = base64.b64decode(''.join(rest.split()).encode('ascii'), validate=True)
    except (UnicodeEncodeError, binascii.Error, ValueError):
        raise refuse('Unexpected remote download reply.', 502, 'download-error') from None
    if len(data) > max_bytes:
        raise refuse('Download file exceeds the 25 MiB remote transfer limit.', 413, 'file-too-large')
    return meta['filename'], data


def read_remote_download(session_id, dl_id, *, repo_hint='', max_bytes=TERM_BROWSER_DL_REMOTE_MAX_BYTES):
    """Fetch a completed browser download from the remote build host over one isolated SSH call."""
    raw_sid, target, cwd, engine, _, _ = _term_browser_host.resolve_remote_relay_target(
        session_id, repo_hint=repo_hint,
    )
    resolve = _term_browser.remote_browser_resolve_sh(
        cwd, engine,
        missing_engine_msg='remote engine lacks conveyor/browser/browserd.py',
        missing_python_msg='Python 3.9 or later not found on remote host',
    )
    script = f'{resolve}exec "$py" -B -c {shlex.quote(_REMOTE_DL_PY)} "$bd" {shlex.quote(raw_sid)} {shlex.quote(dl_id)} {int(max_bytes)}'
    argv = _term_host.term_ssh_argv(target, script, tty=False)
    run = _term_host._term_run_isolated_ssh(argv, TERM_BROWSER_DL_SSH_TIMEOUT, 'remote browser download')
    if run.returncode != 0:
        err = (run.stderr or '').strip()
        raise _term_grants._term_refuse(err or 'Could not fetch remote browser download.', 502, 'download-error')
    return _parse_remote_download_output(run.stdout, max_bytes)


def term_browser_download_get(handler, path):
    """GET /api/terms/<id>/browser/download/<dlId>: serve arbitrary completed downloads as attachments."""
    parsed = parse_browser_download_path(path)
    if parsed is None:
        return _term_file._term_file_reply_err(
            handler, '-', 404, 'not-found', 'Not found.', action='term-browser-download',
        )
    session_id, dl_id = parsed
    user, grant = _term_file._term_file_check_auth(handler, 'term-browser-download', session_id)
    if user is None:
        return None
    if not is_valid_dl_id(dl_id):
        return _term_file._term_file_reply_err(
            handler, user, 400, 'bad-body', 'Invalid download ID.',
            grant_user=grant['user'], session_id=session_id, action='term-browser-download',
        )
    q = urllib.parse.parse_qs(urllib.parse.urlsplit(handler.path).query)
    repo_hint = (q.get('repo') or [''])[0]
    try:
        if _term_host.term_is_remote_session_id(session_id):
            filename, data = read_remote_download(session_id, dl_id, repo_hint=repo_hint)
        else:
            filename, data = read_local_download(session_id, dl_id)
    except _auth.Refused as exc:
        return _term_file._term_file_reply_err(
            handler, user, exc.code, _term._term_refusal_reason(exc), str(exc),
            grant_user=grant['user'], session_id=session_id, action='term-browser-download',
        )
    headers = {
        **dict(_term_file._TERM_FILE_ERR_HEADERS),
        'Content-Disposition': safe_attachment_header(filename),
    }
    handler._term_audit(
        'term-browser-download', user, grant['user'], result='ok',
        mode=grant['mode'], sessionId=session_id, bytes=len(data),
    )
    return _term_file._term_file_send_raw(handler, 200, 'application/octet-stream', data, headers)
