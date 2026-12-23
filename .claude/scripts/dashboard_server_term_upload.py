# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: raw file upload route (POST /api/terms/<id>/upload) storing uploaded files
# privately under <tempdir>/conveyor-term-uploads/<session id>/ for live local terminal sessions.
import contextlib
import errno
import os
import re
import stat
import tempfile
import threading
import time
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_image as _term_image
import dashboard_server_tracker as _tracker

TERM_UPLOAD_BODY = 25 * 1024 * 1024              # 25 MiB raw file upload limit
TERM_UPLOAD_MAX_AGE = 24 * 60 * 60               # delete uploads older than 24 hours
TERM_UPLOAD_DIRNAME = 'conveyor-term-uploads'
TERM_UPLOAD_SESSION_QUOTA = 500 * 1024 * 1024    # 500 MiB per-session quota
TERM_UPLOAD_TOTAL_QUOTA = 1024 * 1024 * 1024     # 1 GiB total quota across sessions
TERM_UPLOAD_MAX_CONCURRENT = 6                   # bounded global concurrent uploads
TERM_UPLOAD_READ_DEADLINE = 60.0                 # seconds allowed to read the request body
TERM_UPLOAD_HEADER_MAX = 1024                    # maximum raw X-File-Name header length
TERM_UPLOAD_STEM_MAX = 64
TERM_UPLOAD_READ_CHUNK = 64 * 1024
TERM_UPLOAD_EXT_RE = re.compile(r'^\.[a-z0-9]{1,16}$')
TERM_UPLOAD_BASENAME_RE = re.compile(r'^[0-9]{8}T[0-9]{6}Z-[0-9]+-[A-Za-z0-9._-]+$')
_TERM_UPLOAD_BAD_PCT_RE = re.compile(r'%(?![0-9A-Fa-f]{2})')
_TERM_UPLOAD_UNSAFE_RE = re.compile(r'[^A-Za-z0-9._]+')
_TERM_UPLOAD_DIR_FLAGS = os.O_RDONLY | getattr(os, 'O_DIRECTORY', 0) | getattr(os, 'O_NOFOLLOW', 0)
TERM_UPLOAD_REMOTE_MSG = 'File upload works in sessions on this machine only.'
TERM_UPLOAD_FOREMAN_MSG = 'File upload is supported for Claude Foreman sessions only.'

_TERM_UPLOAD_SEM = threading.BoundedSemaphore(TERM_UPLOAD_MAX_CONCURRENT)
_TERM_UPLOAD_LOCK = threading.Lock()
_TERM_UPLOAD_SEQ = 0


def _term_upload_root():
    return os.path.join(tempfile.gettempdir(), TERM_UPLOAD_DIRNAME)


def _term_upload_close_if_unread(handler):
    cl_vals = handler.headers.get_all('Content-Length') or []
    if len(cl_vals) > 1:
        handler.close_connection = True
        return
    _term_image._close_if_unread(handler)


def term_upload_refuse(handler, user, status, reason, msg, session_id=None, close_unread=False):
    if close_unread:
        _term_upload_close_if_unread(handler)
    extra = {}
    if session_id is not None and _term.TERM_SESSION_ID.fullmatch(session_id):
        extra['sessionId'] = session_id
    handler._term_audit('term-upload', user, result='refused', status=status, reason=reason, **extra)
    return handler.reply(status, msg, {'Cache-Control': 'no-store'})


def _term_upload_sanitize_name(raw_basename):
    stem, ext = os.path.splitext(raw_basename)
    low_ext = ext.lower()
    if TERM_UPLOAD_EXT_RE.fullmatch(low_ext):
        kept_ext = low_ext
        raw_stem = stem
    else:
        kept_ext = ''
        raw_stem = raw_basename
    safe_stem = _TERM_UPLOAD_UNSAFE_RE.sub('-', raw_stem)
    safe_stem = safe_stem.strip('.-')[:TERM_UPLOAD_STEM_MAX].rstrip('.-')
    if not safe_stem:
        safe_stem = 'file'
    return f'{safe_stem}{kept_ext}'


def _term_upload_parse_filename(raw_name):
    """Validate raw X-File-Name header and return sanitized basename stem+ext; raise ValueError on invalid input."""
    if not raw_name or len(raw_name) > TERM_UPLOAD_HEADER_MAX:
        raise ValueError('Invalid or oversized X-File-Name header.')
    if not raw_name.isascii():
        raise ValueError('X-File-Name must be ASCII or percent-encoded UTF-8.')
    if _tracker._has_ctrl(raw_name):
        raise ValueError('X-File-Name contains control characters.')
    if _TERM_UPLOAD_BAD_PCT_RE.search(raw_name):
        raise ValueError('Malformed percent-encoding in X-File-Name.')
    try:
        decoded = urllib.parse.unquote_to_bytes(raw_name).decode('utf-8')
    except UnicodeDecodeError:
        raise ValueError('X-File-Name is not valid UTF-8.') from None
    if _tracker._has_ctrl(decoded):
        raise ValueError('X-File-Name contains control characters.')
    base = decoded.replace('\\', '/').rsplit('/', 1)[-1]
    if base in ('', '.', '..') or not base.strip():
        raise ValueError('Invalid X-File-Name basename.')
    return _term_upload_sanitize_name(base)


def _term_upload_check_type_and_encoding(handler, user, session_id):
    """Validate Content-Type, Transfer-Encoding, and Content-Encoding; return True when valid."""
    ctypes = handler.headers.get_all('Content-Type') or []
    if len(ctypes) > 1:
        term_upload_refuse(handler, user, 400, 'bad-body', 'Duplicate Content-Type header.',
                           session_id=session_id, close_unread=True)
        return False
    ctype = (ctypes[0] if ctypes else '').split(';', 1)[0].strip().lower()
    if ctype != 'application/octet-stream':
        term_upload_refuse(handler, user, 415, 'unsupported-media-type',
                           'Content-Type must be application/octet-stream.',
                           session_id=session_id, close_unread=True)
        return False
    if handler.headers.get_all('Transfer-Encoding'):
        term_upload_refuse(handler, user, 400, 'bad-body',
                           'Transfer-Encoding is not supported for file uploads.',
                           session_id=session_id, close_unread=True)
        return False
    encs = handler.headers.get_all('Content-Encoding') or []
    if len(encs) > 1 or (encs and encs[0].strip().lower() != 'identity'):
        term_upload_refuse(handler, user, 400, 'bad-body',
                           'Content-Encoding is not supported for file uploads.',
                           session_id=session_id, close_unread=True)
        return False
    return True


def _term_upload_read_length(handler, user, session_id):
    """Validate a single ASCII Content-Length header in 1..TERM_UPLOAD_BODY; return int length or None."""
    cl_vals = handler.headers.get_all('Content-Length') or []
    if len(cl_vals) != 1:
        term_upload_refuse(handler, user, 400, 'bad-body', 'Missing or duplicate Content-Length.',
                           session_id=session_id, close_unread=True)
        return None
    raw_len = cl_vals[0]
    if not (raw_len and raw_len.isascii() and raw_len.isdigit()):
        term_upload_refuse(handler, user, 400, 'bad-body', 'Missing or invalid Content-Length.',
                           session_id=session_id, close_unread=True)
        return None
    if len(raw_len) > 20:
        term_upload_refuse(handler, user, 413, 'payload-too-large', 'File is too large (max 25 MiB).',
                           session_id=session_id, close_unread=True)
        return None
    length = int(raw_len)
    if length > TERM_UPLOAD_BODY:
        term_upload_refuse(handler, user, 413, 'payload-too-large', 'File is too large (max 25 MiB).',
                           session_id=session_id, close_unread=True)
        return None
    if length == 0:
        term_upload_refuse(handler, user, 400, 'bad-body', 'File body is empty.', session_id=session_id)
        return None
    return length


def _term_upload_read_meta(handler, user, session_id):
    """Validate upload headers; return (safe_name, length) or None after refusing."""
    if not _term_upload_check_type_and_encoding(handler, user, session_id):
        return None
    length = _term_upload_read_length(handler, user, session_id)
    if length is None:
        return None
    fn_vals = handler.headers.get_all('X-File-Name') or []
    if len(fn_vals) != 1:
        term_upload_refuse(handler, user, 400, 'bad-body', 'Missing or duplicate X-File-Name header.',
                           session_id=session_id, close_unread=True)
        return None
    try:
        safe_name = _term_upload_parse_filename(fn_vals[0])
    except ValueError as e:
        term_upload_refuse(handler, user, 400, 'bad-body', str(e),
                           session_id=session_id, close_unread=True)
        return None
    return safe_name, length


def _term_upload_check_session(handler, user, grant, session_id):
    """Verify session_id is a supported live local session owned by the caller; return active_ids or None."""
    try:
        sessions = _term.term_list_sessions(require_service=True)
    except _auth.Refused as e:
        term_upload_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                           session_id=session_id, close_unread=True)
        return None
    session = next((s for s in sessions if s['id'] == session_id), None)
    if session is None:
        term_upload_refuse(handler, user, 404, 'not-found', f'terminal session not found: {session_id}',
                           session_id=session_id, close_unread=True)
        return None
    if session.get('kind') == 'shell-host':
        term_upload_refuse(handler, user, 409, 'remote-session', TERM_UPLOAD_REMOTE_MSG,
                           session_id=session_id, close_unread=True)
        return None
    if session.get('kind') == 'foreman' and session.get('cli') != 'claude':
        term_upload_refuse(handler, user, 409, 'unsupported-session', TERM_UPLOAD_FOREMAN_MSG,
                           session_id=session_id, close_unread=True)
        return None
    if session.get('dead'):
        term_upload_refuse(handler, user, 409, 'session-exited', 'terminal session has exited',
                           session_id=session_id, close_unread=True)
        return None
    owner = session.get('owner')
    if owner is not None and owner != grant['user'] and _base.LOCAL not in (owner, grant['user']):
        term_upload_refuse(handler, user, 403, 'not-owner', 'terminal session belongs to another user',
                           session_id=session_id, close_unread=True)
        return None
    return {s['id'] for s in sessions if not s.get('dead')}


def _term_upload_read_body(handler, user, session_id, length, deadline_sec=None):
    """Read exactly length bytes within the monotonic deadline, restoring any original socket timeout."""
    budget = TERM_UPLOAD_READ_DEADLINE if deadline_sec is None else deadline_sec
    deadline = time.monotonic() + budget
    conn = getattr(handler, 'connection', None)
    has_timeout = callable(getattr(conn, 'gettimeout', None)) and callable(getattr(conn, 'settimeout', None))
    orig_timeout = conn.gettimeout() if has_timeout else None
    chunks = []
    remaining = length
    try:
        while remaining > 0:
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError('upload body read deadline exceeded')
            if has_timeout:
                conn.settimeout(left)
            chunk = handler.rfile.read1(min(remaining, TERM_UPLOAD_READ_CHUNK))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
    except TimeoutError:
        term_upload_refuse(handler, user, 408, 'read-timeout', 'Upload timed out while reading file body.',
                           session_id=session_id, close_unread=True)
        return None
    except OSError:
        term_upload_refuse(handler, user, 400, 'bad-body', 'Could not read file body.',
                           session_id=session_id, close_unread=True)
        return None
    finally:
        if has_timeout:
            with contextlib.suppress(OSError):
                conn.settimeout(orig_timeout)
    data = b''.join(chunks)
    if len(data) != length:
        term_upload_refuse(handler, user, 400, 'bad-body', 'Incomplete file body.',
                           session_id=session_id, close_unread=True)
        return None
    return data


def _term_upload_mkdir_if_missing(target, kw):
    try:
        os.mkdir(target, 0o700, **kw)
    except FileExistsError:
        pass
    except OSError:
        raise _term_grants._term_refuse('Could not access terminal upload folder.', 500, 'upload-dir-error') from None


def _term_upload_open_private_dir(target, parent_fd=None):
    """Create if missing and open target with O_DIRECTORY | O_NOFOLLOW, checking uid and enforcing mode 0700."""
    refuse = _term_grants._term_refuse
    kw = {} if parent_fd is None else {'dir_fd': parent_fd}
    _term_upload_mkdir_if_missing(target, kw)
    try:
        fd = os.open(target, _TERM_UPLOAD_DIR_FLAGS, **kw)
    except OSError as e:
        if e.errno in (errno.ELOOP, errno.ENOTDIR):
            raise refuse('Unsafe terminal upload folder.', 500, 'upload-dir-unsafe') from None
        raise refuse('Could not access terminal upload folder.', 500, 'upload-dir-error') from None
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
            raise refuse('Unsafe terminal upload folder.', 500, 'upload-dir-unsafe')
        os.fchmod(fd, 0o700)
        return fd
    except _auth.Refused:
        os.close(fd)
        raise
    except OSError:
        os.close(fd)
        raise refuse('Could not access terminal upload folder.', 500, 'upload-dir-error') from None


def _term_upload_open_owned_subdir(root_fd, sid):
    """Open an existing session dir under root_fd without following links; return fd or None."""
    try:
        dfd = os.open(sid, _TERM_UPLOAD_DIR_FLAGS, dir_fd=root_fd)
    except OSError:
        return None
    try:
        st = os.fstat(dfd)
    except OSError:
        os.close(dfd)
        return None
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        os.close(dfd)
        return None
    return dfd


def _term_upload_scan_and_prune(root_fd, active_ids, target_sid, cutoff):
    """Prune inactive-session files older than cutoff (and empty inactive dirs) via dir_fd; return remaining tuples."""
    remaining = []
    for sid in os.listdir(root_fd):
        dfd = _term_upload_open_owned_subdir(root_fd, sid)
        if dfd is None:
            continue
        is_active = sid in active_ids or sid == target_sid
        kept_here = 0
        try:
            for name in os.listdir(dfd):
                try:
                    st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
                except OSError:
                    continue
                if not stat.S_ISREG(st.st_mode):
                    continue
                if not is_active and st.st_mtime < cutoff:
                    with contextlib.suppress(OSError):
                        os.unlink(name, dir_fd=dfd)
                    continue
                remaining.append((st.st_mtime, sid, name, st.st_size))
                kept_here += 1
        except OSError:
            continue
        finally:
            os.close(dfd)
        if kept_here == 0 and not is_active:
            with contextlib.suppress(OSError):
                os.rmdir(sid, dir_fd=root_fd)
    return remaining


def _term_upload_unlink_entry(root_fd, sid, name):
    dfd = _term_upload_open_owned_subdir(root_fd, sid)
    if dfd is None:
        return False
    try:
        os.unlink(name, dir_fd=dfd)
        return True
    except OSError:
        return False
    finally:
        os.close(dfd)


def _term_upload_evict_candidates(root_fd, candidates, evicted, need_fn, on_unlink):
    for item in candidates:
        if not need_fn():
            break
        key = (item[1], item[2])
        if key in evicted:
            continue
        if _term_upload_unlink_entry(root_fd, item[1], item[2]):
            evicted.add(key)
            on_unlink(item)


def _term_upload_enforce_quotas(root_fd, files, active_ids, target_sid, needed_bytes):
    """Enforce per-session and total quotas, evicting dead/gone sessions before active ones."""
    refuse = _term_grants._term_refuse
    if needed_bytes > TERM_UPLOAD_SESSION_QUOTA or needed_bytes > TERM_UPLOAD_TOTAL_QUOTA:
        raise refuse('Upload storage quota exceeded.', 507, 'quota-exceeded')
    sess_bytes = sum(sz for _, sid, _, sz in files if sid == target_sid)
    total_bytes = sum(sz for _, _, _, sz in files)
    ordered = sorted(files, key=lambda item: (item[0], item[1], item[2]))
    evicted = set()

    def _drop(item):
        nonlocal sess_bytes, total_bytes
        total_bytes -= item[3]
        if item[1] == target_sid:
            sess_bytes -= item[3]

    dead_gone = [f for f in ordered if f[1] not in active_ids and f[1] != target_sid]
    _term_upload_evict_candidates(
        root_fd, dead_gone, evicted,
        lambda: total_bytes + needed_bytes > TERM_UPLOAD_TOTAL_QUOTA, _drop,
    )
    in_session = [f for f in ordered if f[1] == target_sid]
    _term_upload_evict_candidates(
        root_fd, in_session, evicted,
        lambda: sess_bytes + needed_bytes > TERM_UPLOAD_SESSION_QUOTA, _drop,
    )
    _term_upload_evict_candidates(
        root_fd, ordered, evicted,
        lambda: total_bytes + needed_bytes > TERM_UPLOAD_TOTAL_QUOTA, _drop,
    )
    for sid in {s for s, _ in evicted}:
        if sid not in active_ids and sid != target_sid:
            with contextlib.suppress(OSError):
                os.rmdir(sid, dir_fd=root_fd)
    if sess_bytes + needed_bytes > TERM_UPLOAD_SESSION_QUOTA or total_bytes + needed_bytes > TERM_UPLOAD_TOTAL_QUOTA:
        raise refuse('Upload storage quota exceeded.', 507, 'quota-exceeded')


def _term_upload_next_basename(sess_fd, stamp, safe_name):
    """Pick a unique final basename absent from sess_fd (called under _TERM_UPLOAD_LOCK)."""
    global _TERM_UPLOAD_SEQ
    refuse = _term_grants._term_refuse
    while True:
        _TERM_UPLOAD_SEQ += 1
        basename = f'{stamp}-{_TERM_UPLOAD_SEQ}-{safe_name}'
        if not TERM_UPLOAD_BASENAME_RE.fullmatch(basename):
            raise refuse('Could not construct safe upload filename.', 500, 'write-failed')
        try:
            os.lstat(basename, dir_fd=sess_fd)
        except FileNotFoundError:
            return basename


def _term_upload_write_file(session_id, safe_name, data, active_ids, now=None):
    """Under lock, prune inactive stale uploads, enforce quotas, and atomically publish data via dir_fd."""
    _tracker._tracker_auth_mod()  # ensures PLUGIN_ROOT/conveyor is on sys.path
    from pylib import nofollow
    from pylib.tables import flushed
    t = time.time() if now is None else now
    stamp = time.strftime('%Y%m%dT%H%M%SZ', time.gmtime(t))
    root = _term_upload_root()
    with _TERM_UPLOAD_LOCK:
        root_fd = _term_upload_open_private_dir(root)
        try:
            remaining = _term_upload_scan_and_prune(root_fd, active_ids, session_id, t - TERM_UPLOAD_MAX_AGE)
            _term_upload_enforce_quotas(root_fd, remaining, active_ids, session_id, len(data))
            sess_fd = _term_upload_open_private_dir(session_id, parent_fd=root_fd)
            try:
                basename = _term_upload_next_basename(sess_fd, stamp, safe_name)
                nofollow.replace_atomic(sess_fd, basename, data, sync=flushed)
                return os.path.join(root, session_id, basename)
            finally:
                os.close(sess_fd)
        finally:
            os.close(root_fd)


def _term_upload_require_grant(handler, store):
    return _term_grants.term_require_grant(
        handler.headers.get('Cookie', ''),
        peer_ip=handler.client_address[0],
        host=handler.headers.get('Host', ''),
        server_port=handler.server.server_address[1],
        origin=handler.headers.get('Origin'),
        store=store,
    )


def term_upload_post(handler, session_id):
    """POST /api/terms/<id>/upload: enforce own_origin and authed with no-store refusals, then handle upload."""
    if not handler.own_origin():
        return term_upload_refuse(handler, '-', 403, 'own-origin', 'Forbidden',
                                  session_id=session_id, close_unread=True)
    store = _auth.read_store()
    user = handler.authed(store)
    if not user:
        return term_upload_refuse(handler, '-', 401, 'unauthenticated', 'log in to use terminals',
                                  session_id=session_id, close_unread=True)
    return term_upload_handle(handler, user, store, session_id)


def term_upload_handle(handler, user, store, session_id):
    """Validate grant, headers, session, read body with deadline, recheck grant, and save file privately."""
    try:
        _, grant = _term_upload_require_grant(handler, store)
    except _auth.Refused as e:
        return term_upload_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                                  session_id=session_id, close_unread=True)
    if not _term.TERM_SESSION_ID.fullmatch(session_id):
        return term_upload_refuse(handler, user, 400, 'bad-body', 'invalid terminal session id',
                                  close_unread=True)
    if _term_host.term_is_remote_session_id(session_id):
        return term_upload_refuse(handler, user, 409, 'remote-session', TERM_UPLOAD_REMOTE_MSG,
                                  session_id=session_id, close_unread=True)
    meta = _term_upload_read_meta(handler, user, session_id)
    if meta is None:
        return None
    if not _TERM_UPLOAD_SEM.acquire(blocking=False):
        return term_upload_refuse(handler, user, 503, 'upload-busy',
                                  'Too many concurrent file uploads. Try again shortly.',
                                  session_id=session_id, close_unread=True)
    try:
        return _term_upload_execute(handler, user, grant, session_id, meta)
    finally:
        _TERM_UPLOAD_SEM.release()


def _term_upload_execute(handler, user, grant, session_id, meta):
    safe_name, length = meta
    active_ids = _term_upload_check_session(handler, user, grant, session_id)
    if active_ids is None:
        return None
    data = _term_upload_read_body(handler, user, session_id, length)
    if data is None:
        return None
    try:
        _, grant = _term_upload_require_grant(handler, _auth.read_store())
    except _auth.Refused as e:
        return term_upload_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                                  session_id=session_id)
    try:
        saved_path = _term_upload_write_file(session_id, safe_name, data, active_ids)
    except _auth.Refused as e:
        return term_upload_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                                  session_id=session_id)
    except OSError:
        return term_upload_refuse(handler, user, 500, 'write-failed', 'Could not save uploaded file.',
                                  session_id=session_id)
    handler._term_audit('term-upload', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, bytes=length)
    return handler.json_reply(200, {'path': saved_path, 'name': safe_name, 'bytes': length},
                              {'Cache-Control': 'no-store'})
