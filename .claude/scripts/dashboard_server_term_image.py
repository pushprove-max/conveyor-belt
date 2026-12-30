# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: raw image upload route (POST /api/terms/<id>/image) storing pasted images
# privately under <tempdir>/conveyor-term-images/<session id>/ for local terminal CLIs to attach by path.
import contextlib
import os
import stat
import tempfile
import threading
import time

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host

TERM_IMAGE_BODY = _base.TERM_MEDIA_MAX_BYTES  # 25 MiB raw image upload limit
TERM_IMAGE_MAX_AGE = 24 * 60 * 60   # delete images older than 24 hours on each upload
TERM_IMAGE_DIRNAME = 'conveyor-term-images'
TERM_IMAGE_EXTS = {mime: ext for ext, mime in _base.SHOT_TYPES.items()}
TERM_IMAGE_REMOTE_MSG = 'Image paste works in sessions on this machine only.'

_TERM_IMAGE_LOCK = threading.Lock()
_TERM_IMAGE_SEQ = 0


def _term_image_root():
    return os.path.join(tempfile.gettempdir(), TERM_IMAGE_DIRNAME)


def _term_ensure_private_dir(path):
    """Create path with mode 0700 (rejecting symlinks, non-directories, or foreign ownership)."""
    refuse = _term_grants._term_refuse
    if not os.path.lexists(path):
        try:
            os.mkdir(path, 0o700)
        except FileExistsError:
            pass
    try:
        st = os.lstat(path)
    except OSError:
        raise refuse('Could not access terminal image folder.', 500, 'image-dir-error') from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        raise refuse('Unsafe terminal image folder.', 500, 'image-dir-unsafe')
    os.chmod(path, 0o700)


def _term_prune_old_images(root, now):
    """Remove regular files inside conveyor-term-images older than TERM_IMAGE_MAX_AGE without following symlinks."""
    cutoff = now - TERM_IMAGE_MAX_AGE
    for dirpath, _dirnames, filenames in os.walk(root, followlinks=False):
        for name in filenames:
            fpath = os.path.join(dirpath, name)
            try:
                st = os.lstat(fpath)
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode) and st.st_mtime < cutoff:
                with contextlib.suppress(OSError):
                    os.unlink(fpath)


def _term_write_image_file(session_id, ext, data, now=None):
    """Prune stale files, ensure private 0700 folders, and write data exclusively with mode 0600."""
    global _TERM_IMAGE_SEQ
    t = time.time() if now is None else now
    stamp = time.strftime('%Y%m%dT%H%M%SZ', time.gmtime(t))
    root = _term_image_root()
    _term_ensure_private_dir(root)
    _term_prune_old_images(root, t)
    sess_dir = os.path.join(root, session_id)
    _term_ensure_private_dir(sess_dir)
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, 'O_NOFOLLOW', 0)
    while True:
        with _TERM_IMAGE_LOCK:
            _TERM_IMAGE_SEQ += 1
            seq = _TERM_IMAGE_SEQ
        fpath = os.path.join(sess_dir, f'{stamp}-{seq}.{ext}')
        try:
            fd = os.open(fpath, flags, 0o600)
        except FileExistsError:
            continue
        break
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'wb') as f:
            fd = -1
            f.write(data)
    finally:
        if fd >= 0:
            os.close(fd)
    return fpath


def _close_if_unread(handler):
    if handler.headers.get('Content-Length', '') not in ('', '0') or handler.headers.get('Transfer-Encoding'):
        handler.close_connection = True


def _term_image_refuse(handler, user, status, reason, msg, session_id=None, close_unread=False):
    if close_unread:
        _close_if_unread(handler)
    extra = {'sessionId': session_id} if session_id is not None else {}
    handler._term_audit('term-image', user, result='refused', status=status, reason=reason, **extra)
    return handler.reply(status, msg, {'Cache-Control': 'no-store'})


def _term_image_read_meta(handler, user, session_id):
    """Validate Content-Type, Transfer-Encoding, and Content-Length; return (ctype, ext, length) or None."""
    ctype = (handler.headers.get('Content-Type') or '').split(';', 1)[0].strip().lower()
    ext = TERM_IMAGE_EXTS.get(ctype)
    if ext is None:
        _term_image_refuse(
            handler, user, 415, 'unsupported-media-type',
            'Unsupported image type. Paste a PNG, JPEG, GIF, or WebP image.',
            session_id=session_id, close_unread=True,
        )
        return None
    if handler.headers.get('Transfer-Encoding'):
        _term_image_refuse(handler, user, 400, 'bad-body',
                           'Transfer-Encoding is not supported for image uploads.',
                           session_id=session_id, close_unread=True)
        return None
    raw_len = handler.headers.get('Content-Length', '')
    if not (raw_len.isascii() and raw_len.isdigit()):
        _term_image_refuse(handler, user, 400, 'bad-body', 'Missing or invalid Content-Length.',
                           session_id=session_id, close_unread=True)
        return None
    length = int(raw_len)
    if length > TERM_IMAGE_BODY:
        _term_image_refuse(handler, user, 413, 'payload-too-large', 'Image is too large (max 25 MiB).',
                           session_id=session_id, close_unread=True)
        return None
    if length == 0:
        _term_image_refuse(handler, user, 400, 'bad-body', 'Image body is empty.', session_id=session_id)
        return None
    return ctype, ext, length


def _term_image_check_session(handler, user, grant, session_id):
    """Confirm session_id is a live local session the caller may use; refuse and return False otherwise."""
    try:
        sessions = _term.term_list_sessions(require_service=True)
    except _auth.Refused as e:
        _term_image_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                           session_id=session_id, close_unread=True)
        return False
    session = next((s for s in sessions if s['id'] == session_id), None)
    if session is None:
        _term_image_refuse(handler, user, 404, 'not-found', f'terminal session not found: {session_id}',
                           session_id=session_id, close_unread=True)
        return False
    if session.get('kind') == 'shell-host':
        _term_image_refuse(handler, user, 409, 'remote-session', TERM_IMAGE_REMOTE_MSG,
                           session_id=session_id, close_unread=True)
        return False
    if session.get('dead'):
        _term_image_refuse(handler, user, 409, 'session-exited', 'terminal session has exited',
                           session_id=session_id, close_unread=True)
        return False
    owner = session.get('owner')
    if owner is not None and owner != grant['user'] and _base.LOCAL not in (owner, grant['user']):
        _term_image_refuse(handler, user, 403, 'not-owner', 'terminal session belongs to another user',
                           session_id=session_id, close_unread=True)
        return False
    return True


def term_image_handle(handler, user, store, session_id):
    """POST /api/terms/<id>/image: save raw image bytes for a live local session and reply with its path."""
    try:
        _, grant = _term_grants.term_require_grant(
            handler.headers.get('Cookie', ''),
            peer_ip=handler.client_address[0],
            host=handler.headers.get('Host', ''),
            server_port=handler.server.server_address[1],
            origin=handler.headers.get('Origin'),
            store=store,
        )
    except _auth.Refused as e:
        return _term_image_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                                  session_id=session_id, close_unread=True)
    if not _term.TERM_SESSION_ID.fullmatch(session_id):
        return _term_image_refuse(handler, user, 400, 'bad-body', 'invalid terminal session id',
                                  close_unread=True)
    if _term_host.term_is_remote_session_id(session_id):
        return _term_image_refuse(handler, user, 409, 'remote-session', TERM_IMAGE_REMOTE_MSG,
                                  session_id=session_id, close_unread=True)
    meta = _term_image_read_meta(handler, user, session_id)
    if meta is None or not _term_image_check_session(handler, user, grant, session_id):
        return None
    ctype, ext, length = meta
    data = handler.rfile.read(length)
    if len(data) != length:
        return _term_image_refuse(handler, user, 400, 'bad-body', 'Incomplete image body.',
                                  session_id=session_id)
    try:
        saved_path = _term_write_image_file(session_id, ext, data)
    except _auth.Refused as e:
        return _term_image_refuse(handler, user, e.code, _term._term_refusal_reason(e), str(e),
                                  session_id=session_id)
    except OSError:
        return _term_image_refuse(handler, user, 500, 'write-failed', 'Could not save pasted image.',
                                  session_id=session_id)
    handler._term_audit('term-image', user, grant['user'], result='ok', mode=grant['mode'],
                        sessionId=session_id, contentType=ctype, bytes=length)
    return handler.json_reply(200, {'path': saved_path}, {'Cache-Control': 'no-store'})
