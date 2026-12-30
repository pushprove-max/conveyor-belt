# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: Board-session terminal authorization for local mode,
# server-backed pp_term unlock grants for opt-in admin-mfa mode (no 15 m / 8 h expiry), and 15 s single-use WebSocket
# handoff tickets.
import fcntl
import hmac
import json
import math
import os
import re
import secrets
import stat
import time

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_pages as _pages
import dashboard_server_remote as _remote
import dashboard_server_term as _term
import dashboard_server_term_policy as _term_policy
from cryptography.fernet import InvalidToken

TERM_TICKET_TTL = 15      # 15 s single-use opaque ticket TTL for WebSocket handoff
TERM_MFA_COOLDOWN_MAX = 60  # max per-user terminal MFA retry cooldown in seconds (never touches global LOCKED)
TERM_GRANTS_FILE = os.path.join(os.path.dirname(_base.AUTH), 'dashboard-term-grants.json')
_TERM_HEX64 = re.compile(r'^[0-9a-f]{64}$')
_TERM_GRANT_KEYS = frozenset({
    'user', 'mode', 'epoch', 'mfaDigest', 'origin', 'session', 'sessionExp', 'device', 'created',
})

# Active admin-mfa pp_term unlock grants: sha256(pp_term cookie) -> grant dict; persisted atomically (0600) beside
# AUTH so trusted-device sessions keep their grant across Board restarts (no 15 m idle or 8 h absolute expiry).
# Single-use WS handoff tickets: sha256(ticket) -> ticket dict; memory only. Per-user terminal MFA retry cooldown:
# username -> {'fails': [timestamps], 'until': float}; memory only. All are guarded by LOGIN so unlock, cooldown
# throttling, session lookup, grant persistence/mutation, and ticket issue/consume serialize atomically.
TERM_GRANTS = {}
TERM_GRANTS_CACHE = [None]
TERM_TICKETS = {}
TERM_MFA_FAILS = {}


def _term_read_json_strict(path, fallback):
    """Read a regular JSON object file with O_NOFOLLOW; raise OSError if absent or unreadable, return fallback if
    non-regular, malformed JSON, or not a dict."""
    fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return fallback
        with os.fdopen(fd, 'r', encoding='utf-8') as f:
            fd = -1
            data = json.load(f)
    except ValueError:
        return fallback
    finally:
        if fd >= 0:
            os.close(fd)
    return data if isinstance(data, dict) else fallback


def _term_write_json_atomic(path, data):
    """Write a JSON object atomically (temp + os.replace) with mode 0600 and O_NOFOLLOW under an exclusive flock.
    Returns the written file's (st_mtime_ns, st_size, st_ino) cache key."""
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    nofollow = getattr(os, 'O_NOFOLLOW', 0)
    lock_fd = os.open(path + '.lock', os.O_CREAT | os.O_RDWR | nofollow, 0o600)
    with os.fdopen(lock_fd, 'r+') as lock:
        os.fchmod(lock.fileno(), 0o600)
        fcntl.flock(lock, fcntl.LOCK_EX)
        tmp = f'{path}.{os.getpid()}.{secrets.token_hex(6)}.tmp'
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | nofollow, 0o600)
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, 'w', encoding='utf-8') as f:
                fd = -1
                json.dump(data, f, separators=(',', ':'), sort_keys=True)
                f.flush()
                st = os.fstat(f.fileno())
            os.replace(tmp, path)
            return (st.st_mtime_ns, st.st_size, st.st_ino)
        except BaseException:
            if fd >= 0:
                os.close(fd)
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise


def _term_valid_grant_dict(key, val):
    """Allowlist check for a persisted admin-mfa grant entry loaded from dashboard-term-grants.json."""
    if not (isinstance(key, str) and _TERM_HEX64.fullmatch(key) and isinstance(val, dict)
            and set(val) == _TERM_GRANT_KEYS):
        return False
    return (isinstance(val['user'], str) and bool(_base.USER.fullmatch(val['user']))
            and val['mode'] == 'admin-mfa'
            and isinstance(val['epoch'], int) and not isinstance(val['epoch'], bool)
            and isinstance(val['mfaDigest'], str) and bool(_TERM_HEX64.fullmatch(val['mfaDigest']))
            and isinstance(val['origin'], str) and bool(val['origin'])
            and isinstance(val['session'], str) and bool(_TERM_HEX64.fullmatch(val['session']))
            and isinstance(val['sessionExp'], (int, float)) and not isinstance(val['sessionExp'], bool)
            and math.isfinite(val['sessionExp'])
            and (val['device'] is None or (isinstance(val['device'], str) and bool(val['device'])))
            and isinstance(val['created'], (int, float)) and not isinstance(val['created'], bool)
            and math.isfinite(val['created']))


def _term_load_grants_locked():
    """Reload TERM_GRANTS from dashboard-term-grants.json when the file changed (caller holds LOGIN).
    Fails closed to empty dict when absent, symlinked, non-regular, unreadable, malformed, or invalid."""
    path = TERM_GRANTS_FILE
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            TERM_GRANTS.clear()
            TERM_GRANTS_CACHE[0] = None
            return
        key = (st.st_mtime_ns, st.st_size, st.st_ino)
    except OSError:
        TERM_GRANTS.clear()
        TERM_GRANTS_CACHE[0] = None
        return
    if TERM_GRANTS_CACHE[0] == key:
        return
    try:
        data = _term_read_json_strict(path, None)
    except OSError:
        TERM_GRANTS.clear()
        TERM_GRANTS_CACHE[0] = None
        return
    grants = data.get('grants') if isinstance(data, dict) and set(data) == {'grants'} else None
    if not isinstance(grants, dict) or not all(_term_valid_grant_dict(k, v) for k, v in grants.items()):
        TERM_GRANTS.clear()
        TERM_GRANTS_CACHE[0] = None
        return
    TERM_GRANTS.clear()
    TERM_GRANTS.update({k: dict(v) for k, v in grants.items()})
    TERM_GRANTS_CACHE[0] = key


def _term_save_grants_locked():
    """Persist TERM_GRANTS atomically to dashboard-term-grants.json with mode 0600 (caller holds LOGIN)."""
    key = _term_write_json_atomic(TERM_GRANTS_FILE, {'grants': TERM_GRANTS})
    TERM_GRANTS_CACHE[0] = key


def _term_check_mfa_cooldown(user, now):
    """Refuse with 429 while user is inside their in-memory terminal MFA cooldown (never touches global LOCKED)."""
    rec = TERM_MFA_FAILS.get(user)
    if not rec:
        return
    until = rec.get('until', 0.0)
    if now < until:
        wait = min(TERM_MFA_COOLDOWN_MAX, max(1, math.ceil(until - now)))
        raise _term_refuse(f'too many failed terminal codes: try again in {wait} seconds', 429, 'rate-limited')
    if until:
        TERM_MFA_FAILS.pop(user, None)


def _term_record_mfa_failure(user, now):
    """Record a wrong terminal MFA code toward user's in-memory 60-second cooldown (never mutates global FAILS/LOCKED)."""
    rec = TERM_MFA_FAILS.get(user)
    prev = rec['fails'] if rec else []
    fails = [t for t in prev if now - t < TERM_MFA_COOLDOWN_MAX] + [now]
    if len(fails) >= _base.LOCK_AFTER:
        TERM_MFA_FAILS[user] = {'fails': [], 'until': now + TERM_MFA_COOLDOWN_MAX}
    else:
        TERM_MFA_FAILS[user] = {'fails': fails, 'until': 0.0}


def _term_clear_mfa_failures(user):
    """Clear user's in-memory terminal MFA failures after a valid code."""
    TERM_MFA_FAILS.pop(user, None)


def _term_refuse(text, code, reason):
    """Build a Refused error carrying a fixed audit reason code (never derived from message text or client input)."""
    err = _auth.Refused(text, code)
    err.reason = reason
    return err


def _term_cookie_jar(cookies):
    if isinstance(cookies, dict):
        return cookies
    if isinstance(cookies, str):
        return _auth.own_cookies(cookies)
    return {}


def _term_session_key_live(sess_key, owner, epoch, store, now):
    """Whether sess_key names a live, unexpired pp_session in SESSIONS for owner at epoch."""
    sess = _base.SESSIONS.get(sess_key)
    return bool(sess and sess.get('user') == owner and sess.get('epoch') == epoch
                and _auth.session_ok(sess, _auth.users_of(store), now))


def term_live_session(jar, owner, epoch, store, now):
    """Return sha256(pp_session) when jar carries a live, unexpired named pp_session belonging to owner at epoch
    (with its trusted device still valid if bound), else None. Never accepts pp_device alone or LOCAL."""
    token = jar.get('pp_session')
    if not token:
        return None
    sess_key = _auth.sha(token)
    return sess_key if _term_session_key_live(sess_key, owner, epoch, store, now) else None


def _term_verify_mfa_under_store(state, code, now):
    """Verify fresh MFA code via mfa_passes() inside change_store(), re-checking pinned owner/epoch/mfaDigest under the
    store lock. Returns 'ok', 'bad', or 'invalidated'."""
    result = ['bad']

    def check(st):
        u = _auth.users_of(st).get(state['owner'])
        if (u is None or u.get('role') != 'admin' or u.get('epoch') != state['epoch']
                or not hmac.compare_digest(_term_policy.term_mfa_digest(u), state['mfaDigest'])
                or not _term_policy.term_user_has_mfa(u)):
            result[0] = 'invalidated'
            return _auth.STORE_UNCHANGED
        try:
            ok = _auth.mfa_passes(u, code, now)
        except (InvalidToken, OSError, ValueError):
            ok = False
        if not ok:
            result[0] = 'bad'
            return _auth.STORE_UNCHANGED
        result[0] = 'ok'
        return None

    _auth.change_store(check)
    return result[0]


def _term_require_mfa_code(state, code, now):
    """Validate MFA code shape and check it via mfa_passes() under the auth store lock; records only the per-user
    in-memory terminal MFA cooldown (never mutating global Board FAILS/LOCKED)."""
    if code is None or code == '':
        raise _term_refuse('authenticator code required', 401, 'auth-failed')
    if not _auth.mfa_code_ok(code):
        raise _term_refuse('invalid authenticator code', 400, 'auth-failed')
    verdict = _term_verify_mfa_under_store(state, code, now)
    if verdict == 'invalidated':
        raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
    if verdict != 'ok':
        _term_record_mfa_failure(state['owner'], now)
        raise _term_refuse('wrong code', 401, 'auth-failed')


def _term_local_host_ok(state, *, host, server_port, origin, require_origin):
    """Validate Host, server_port, and Origin for local mode: enforces own_origin_ok() when origin is unpinned,
    and exact enrolled origin when explicitly pinned in dashboard-term.json."""
    if not isinstance(host, str) or not host:
        return False
    want_origin = _term_policy.term_origin_for_host(host, server_port)
    if want_origin is None:
        saved = _remote.saved_remote_origin()
        want_origin = _term_policy.term_origin_for_host(host)
        if not (saved and want_origin == saved and 'https://' + host == saved):
            return False
    if state['origin'] is None:
        if server_port is not None and not _pages.own_origin_ok('https://' + host, host, server_port):
            return False
    elif want_origin != state['origin']:
        return False
    if require_origin and (not isinstance(origin, str) or origin != want_origin):
        return False
    return origin is None or origin == want_origin


def _term_local_auth(jar, store, now, *, peer_ip, host, server_port):
    """Authorize a local-mode terminal request from normal Board auth (pp_session -> pp_device -> loopback
    noLoginHere), matching Pages.authed() order and requiring admin role. Never falls through from a live non-admin
    session or device. Returns (user, auth_key) or (None, None)."""
    users = _auth.users_of(store)
    sess_tok = jar.get('pp_session')
    if sess_tok:
        h = _auth.sha(sess_tok)
        sess = _base.SESSIONS.get(h)
        if _auth.session_ok(sess, users, now):
            name = sess['user']
            return (name, f'sess:{h}') if _auth.role_of(store, name) == 'admin' else (None, None)
    dev_tok = jar.get('pp_device')
    if dev_tok:
        h = _auth.sha(dev_tok)
        for name, u in users.items():
            for d in _auth.devices_of(u).values():
                if isinstance(d, dict) and d.get('sha') == h and _auth.device_ok(d, now):
                    return (name, f'dev:{h}') if _auth.role_of(store, name) == 'admin' else (None, None)
    if _auth.no_login_here(store) and _term_policy.term_is_loopback(peer_ip, host, server_port):
        norm_ip = _term_policy._term_norm_ip(peer_ip) or ''
        return _base.LOCAL, f'local:{norm_ip}'
    return None, None


def _term_local_grant(jar, state, store, now, *, peer_ip, host, server_port, origin, require_origin):
    """Return (auth_key, grant_dict) for an authorized local-mode request, or (None, None)."""
    if not _term_local_host_ok(state, host=host, server_port=server_port, origin=origin,
                               require_origin=require_origin):
        return None, None
    user, auth_key = _term_local_auth(jar, store, now, peer_ip=peer_ip, host=host, server_port=server_port)
    if user is None:
        return None, None
    return auth_key, {'user': user, 'mode': 'local', 'origin': state['origin']}


def _term_unlock_local(state, store, peer_ip, host, server_port, origin, cookies, now):
    if not _term_local_host_ok(state, host=host, server_port=server_port, origin=origin, require_origin=True):
        raise _term_refuse('origin is not allowed for local terminal access', 403, 'origin-mismatch')
    jar = _term_cookie_jar(cookies)
    user, _ = _term_local_auth(jar, store, now, peer_ip=peer_ip, host=host, server_port=server_port)
    if user is None:
        sess_user, _ = _term_live_caller_session(jar, store, now)
        if sess_user is not None:
            raise _term_refuse('admin access is required to use terminals', 403, 'admin-required')
        raise _term_refuse('log in to use terminals', 401, 'session-required')
    return user


def _term_unlock_admin_mfa(state, store, host, origin, cookies, code, now):
    if not (isinstance(origin, str) and origin == state['origin']):
        raise _term_refuse('origin does not match enrolled terminal origin', 403, 'origin-mismatch')
    if host is not None and _term_policy.term_origin_for_host(host) != state['origin']:
        raise _term_refuse('host does not match enrolled terminal origin', 403, 'origin-mismatch')
    sess_key = term_live_session(_term_cookie_jar(cookies), state['owner'], state['epoch'], store, now)
    if sess_key is None:
        raise _term_refuse('live named session required for terminal unlock', 401, 'session-required')
    _term_check_mfa_cooldown(state['owner'], now)
    _term_require_mfa_code(state, code, now)
    return sess_key


def _term_grant_persisted_live(grant, store, now):
    """Whether grant's bound session is live in SESSIONS or still valid across a restart via unexpired sessionExp
    and an active bound trusted device in store."""
    sess_key = grant['session']
    if _term_session_key_live(sess_key, grant['user'], grant['epoch'], store, now):
        return True
    if sess_key in _base.SESSIONS:
        return False
    session_exp = grant.get('sessionExp')
    dev_id = grant.get('device')
    if not (isinstance(session_exp, (int, float)) and not isinstance(session_exp, bool)
            and now < session_exp and isinstance(dev_id, str) and dev_id):
        return False
    u = _auth.users_of(store).get(grant['user'])
    if u is None or u.get('epoch') != grant['epoch']:
        return False
    dev = _auth.devices_of(u).get(dev_id)
    return isinstance(dev, dict) and _auth.device_ok(dev, now)


def _term_grant_session_matches_jar(grant, jar, store, now):
    """Whether jar proves ownership of grant's bound session (never pp_device alone), requiring the matching valid
    pp_device cookie when SESSIONS was cleared by a Board restart."""
    token = jar.get('pp_session')
    if not token:
        return False
    sess_key = _auth.sha(token)
    if sess_key != grant['session']:
        return False
    if _term_session_key_live(sess_key, grant['user'], grant['epoch'], store, now):
        return True
    if not _term_grant_persisted_live(grant, store, now):
        return False
    dev_tok = jar.get('pp_device')
    if not dev_tok:
        return False
    u = _auth.users_of(store).get(grant['user'])
    dev = _auth.devices_of(u).get(grant['device'])
    want_sha = dev.get('sha') if isinstance(dev, dict) else None
    return isinstance(want_sha, str) and hmac.compare_digest(_auth.sha(dev_tok), want_sha)


def term_unlock(*, peer_ip=None, host=None, server_port=None, origin=None, cookies='', code=None, now=None):
    """Validate mode-specific access: in local mode reuses normal Board auth with no password/MFA or pp_term cookie;
    in opt-in admin-mfa mode validates live owner session, exact origin, and fresh MFA code and issues a persisted
    pp_term grant bound to that Board session (no 15 m / 8 h expiry). Returns {'token', 'cookie', 'grant'} or raises
    Refused(message, http_status)."""
    with _base.LOGIN:
        t = time.time() if now is None else now
        store = _auth.read_store()
        state = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
        if not state['enabled']:
            if state['reason'] == 'off':
                raise _term_refuse('terminals are disabled', 403, 'disabled')
            raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
        if state['mode'] == 'local':
            user = _term_unlock_local(state, store, peer_ip, host, server_port, origin, cookies, t)
            return {'token': None, 'cookie': None, 'grant': {'user': user, 'mode': 'local', 'origin': state['origin']}}
        sess_key = _term_unlock_admin_mfa(state, store, host, origin, cookies, code, t)
        again_store = _auth.read_store()
        again = _term_policy.term_policy_state(again_store, _term_policy.read_term_policy())
        if (not again['enabled'] or again['mode'] != state['mode'] or again['owner'] != state['owner']
                or again['epoch'] != state['epoch'] or not hmac.compare_digest(again['mfaDigest'], state['mfaDigest'])
                or again['origin'] != state['origin']):
            raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
        _term_clear_mfa_failures(state['owner'])
        _term_load_grants_locked()
        for k in [k for k, v in TERM_GRANTS.items() if not _term_grant_persisted_live(v, again_store, t)]:
            del TERM_GRANTS[k]
            _term_drop_tickets_for_grant(k)
        sess = _base.SESSIONS.get(sess_key)
        if not _term_session_key_live(sess_key, state['owner'], state['epoch'], again_store, t):
            raise _term_refuse('live named session required for terminal unlock', 401, 'session-required')
        token = secrets.token_urlsafe(32)
        grant = {
            'user': state['owner'],
            'mode': state['mode'],
            'epoch': state['epoch'],
            'mfaDigest': state['mfaDigest'],
            'origin': state['origin'],
            'session': sess_key,
            'sessionExp': sess['exp'],
            'device': sess.get('device'),
            'created': t,
        }
        TERM_GRANTS[_auth.sha(token)] = grant
        _term_save_grants_locked()
        return {'token': token, 'cookie': _auth.cookie('pp_term', token, _base.SESSION_TTL), 'grant': dict(grant)}


def _term_grant_matches_policy(grant, state):
    return (state['enabled'] and grant['mode'] == state['mode'] and grant['user'] == state['owner']
            and grant['epoch'] == state['epoch'] and hmac.compare_digest(grant['mfaDigest'], state['mfaDigest'])
            and grant['origin'] == state['origin'])


def _term_grant_matches_request(grant, jar, st, t, *, peer_ip, host, server_port, origin, require_origin):
    if not _term_grant_session_matches_jar(grant, jar, st, t):
        return False
    if require_origin and origin != grant['origin']:
        return False
    if origin is not None and origin != grant['origin']:
        return False
    return host is None or _term_policy.term_origin_for_host(host) == grant['origin']


def _term_live_caller_session(jar, store, now):
    """Return (username, user_dict) for a live named pp_session in jar (never pp_device or LOCAL), else (None, None)."""
    token = jar.get('pp_session')
    if not token:
        return None, None
    sess = _base.SESSIONS.get(_auth.sha(token))
    users = _auth.users_of(store)
    if not _auth.session_ok(sess, users, now):
        return None, None
    name = sess['user']
    return name, users.get(name)


def _term_revoke_all_locked():
    """Drop every active and persisted pp_term grant and WS handoff ticket (caller holds LOGIN)."""
    had = bool(TERM_GRANTS)
    TERM_GRANTS.clear()
    TERM_TICKETS.clear()
    if had or os.path.lexists(TERM_GRANTS_FILE):
        _term_save_grants_locked()


def _term_drop_grants_for_logout_locked(jar):
    """Drop any pp_term grant matching jar's pp_term or pp_session (including persisted grants) and its tickets
    (caller holds LOGIN)."""
    _term_load_grants_locked()
    drop_keys = set()
    if 'pp_term' in jar:
        drop_keys.add(_auth.sha(jar['pp_term']))
    if 'pp_session' in jar:
        sess_key = _auth.sha(jar['pp_session'])
        drop_keys.update(k for k, v in TERM_GRANTS.items() if v.get('session') == sess_key)
    removed = False
    for k in drop_keys:
        if TERM_GRANTS.pop(k, None) is not None:
            removed = True
        _term_drop_tickets_for_grant(k)
    if removed:
        _term_save_grants_locked()


def _term_drop_tickets_for_grant(grant_key):
    """Drop every outstanding ticket bound to grant_key (caller holds LOGIN)."""
    for k in [k for k, v in TERM_TICKETS.items() if v['grantKey'] == grant_key]:
        del TERM_TICKETS[k]


def _term_drop_tickets_for_session(session_id):
    """Drop every outstanding ticket bound to session_id."""
    with _base.LOGIN:
        for k in [k for k, v in TERM_TICKETS.items() if v['sessionId'] == session_id]:
            del TERM_TICKETS[k]


def _term_check_grant_locked(jar, *, peer_ip=None, host=None, server_port=None, origin=None,
                             require_origin=False, now=None, store=None, policy=None):
    """Validate terminal access under LOGIN. In local mode checks live Board auth and host/origin rules directly;
    in admin-mfa mode validates the pp_term grant and bound pp_session. Returns (key, grant_dict) or (None, None)."""
    t = time.time() if now is None else now
    st = _auth.read_store() if store is None else store
    state = _term_policy.term_policy_state(st, _term_policy.read_term_policy() if policy is None else policy)
    if not state['enabled']:
        return None, None
    if state['mode'] == 'local':
        return _term_local_grant(jar, state, st, t, peer_ip=peer_ip, host=host, server_port=server_port,
                                 origin=origin, require_origin=require_origin)
    token = jar.get('pp_term')
    if not token:
        return None, None
    _term_load_grants_locked()
    key = _auth.sha(token)
    grant = TERM_GRANTS.get(key)
    if grant is None:
        return None, None
    if not _term_grant_matches_policy(grant, state) or not _term_grant_persisted_live(grant, st, t):
        TERM_GRANTS.pop(key, None)
        _term_drop_tickets_for_grant(key)
        _term_save_grants_locked()
        return None, None
    if not _term_grant_matches_request(grant, jar, st, t, peer_ip=peer_ip, host=host,
                                       server_port=server_port, origin=origin, require_origin=require_origin):
        return None, None
    return key, grant


def _term_require_grant_locked(jar, *, peer_ip, host, server_port, origin, t, st, pol):
    """Shared policy, origin, and session/grant check under LOGIN.
    Returns (state, grant_key, grant_dict) or raises Refused."""
    if not isinstance(origin, str) or not origin:
        raise _term_refuse('origin is required for terminal action', 403, 'origin-mismatch')
    state = _term_policy.term_policy_state(st, pol)
    if not state['enabled']:
        if state['reason'] == 'off':
            raise _term_refuse('terminals are disabled', 403, 'disabled')
        raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
    if state['origin'] is not None and origin != state['origin']:
        raise _term_refuse('origin does not match enrolled terminal origin', 403, 'origin-mismatch')
    if state['mode'] == 'local':
        if not _term_local_host_ok(state, host=host, server_port=server_port, origin=origin, require_origin=True):
            raise _term_refuse('origin is not allowed for local terminal action', 403, 'origin-mismatch')
        user, auth_key = _term_local_auth(jar, st, t, peer_ip=peer_ip, host=host, server_port=server_port)
        if user is None:
            sess_user, _ = _term_live_caller_session(jar, st, t)
            if sess_user is not None:
                raise _term_refuse('admin access is required to use terminals', 403, 'admin-required')
            raise _term_refuse('log in to use terminals', 401, 'session-required')
        return state, auth_key, {'user': user, 'mode': 'local', 'origin': state['origin']}
    grant_key, grant = _term_check_grant_locked(jar, peer_ip=peer_ip, host=host,
                                                server_port=server_port, origin=origin, require_origin=True,
                                                now=t, store=st, policy=pol)
    if grant is None:
        raise _term_refuse('terminal access is locked: unlock terminals first', 403, 'grant-required')
    return state, grant_key, grant


def term_require_grant(cookies, *, peer_ip, host, server_port, origin, now=None, store=None, policy=None):
    """Validate active policy, origin, and Board auth (local) or live pp_term grant (admin-mfa).
    Returns (state, grant_dict) or raises Refused."""
    jar = _term_cookie_jar(cookies)
    with _base.LOGIN:
        t = time.time() if now is None else now
        st = _auth.read_store() if store is None else store
        pol = _term_policy.read_term_policy() if policy is None else policy
        state, _, grant = _term_require_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                                     origin=origin, t=t, st=st, pol=pol)
        return state, dict(grant)


def term_check_grant(cookies, *, peer_ip=None, host=None, server_port=None, origin=None, require_origin=False,
                     now=None, store=None, policy=None):
    """Validate terminal access against live policy, owner/epoch/mfaDigest, origin/Host, and Board session (local)
    or bound pp_term grant (admin-mfa). Returns a grant dict copy or None."""
    jar = _term_cookie_jar(cookies)
    with _base.LOGIN:
        _, grant = _term_check_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                            origin=origin, require_origin=require_origin, now=now, store=store,
                                            policy=policy)
        return dict(grant) if grant is not None else None


def _term_revoke_grant_info(cookies):
    """Revoke the pp_term grant in cookies and its tickets; return (clear_cookie, revoked_grant_or_None)."""
    jar = _term_cookie_jar(cookies)
    token = jar.get('pp_term')
    revoked = None
    if token:
        key = _auth.sha(token)
        with _base.LOGIN:
            _term_load_grants_locked()
            revoked = TERM_GRANTS.pop(key, None)
            _term_drop_tickets_for_grant(key)
            if revoked is not None:
                _term_save_grants_locked()
    return _auth.cookie('pp_term', '', 0), (dict(revoked) if revoked is not None else None)


def term_revoke_grant(cookies):
    """Revoke the pp_term grant in cookies (if any) and return the Set-Cookie header that clears pp_term."""
    return _term_revoke_grant_info(cookies)[0]


def term_issue_ticket(cookies, session_id, *, peer_ip, host, server_port, origin, now=None, store=None, policy=None):
    """Issue a 15-second single-use opaque WebSocket ticket bound to the caller's live Board auth (local) or pp_term
    grant (admin-mfa), session_id, origin, and normalized peer_ip. Raises Refused(message, status) on failure."""
    if not (isinstance(session_id, str) and _term.TERM_SESSION_ID.fullmatch(session_id)):
        raise _term_refuse('invalid terminal session id', 400, 'bad-body')
    norm_ip = _term_policy._term_norm_ip(peer_ip)
    if norm_ip is None:
        raise _term_refuse('invalid client address', 403, 'invalid-client')
    jar = _term_cookie_jar(cookies)
    with _base.LOGIN:
        t = time.time() if now is None else now
        st = _auth.read_store() if store is None else store
        pol = _term_policy.read_term_policy() if policy is None else policy
        _, grant_key, grant = _term_require_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                                         origin=origin, t=t, st=st, pol=pol)
        for k in [k for k, v in TERM_TICKETS.items() if t >= v['exp'] and 'hold' not in v]:
            del TERM_TICKETS[k]
        ticket = secrets.token_urlsafe(32)
        ticket_key = _auth.sha(ticket)
        exp = t + TERM_TICKET_TTL
        TERM_TICKETS[ticket_key] = {
            'grantKey': grant_key,
            'user': grant['user'],
            'mode': grant['mode'],
            'sessionId': session_id,
            'origin': origin,
            'peerIp': norm_ip,
            'created': t,
            'exp': exp,
        }
        return {'ticket': ticket, 'sessionId': session_id, 'expiresIn': TERM_TICKET_TTL,
                'expiresAt': _auth.stamp(exp), 'user': grant['user'], 'mode': grant['mode']}


def _term_ticket_live_grant(rec, state):
    """Return the live grant (admin-mfa) or local state marker bound to ticket rec under LOGIN, else None."""
    if not state['enabled'] or state['mode'] != rec['mode']:
        return None
    if rec['mode'] == 'local':
        return {'mode': 'local', 'origin': state['origin']}
    _term_load_grants_locked()
    grant = TERM_GRANTS.get(rec['grantKey'])
    if grant is None:
        return None
    if not _term_grant_matches_policy(grant, state):
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
        _term_save_grants_locked()
        return None
    return grant


def _term_ticket_matches_caller(rec, grant, state, cookies, st, t, *, session_id, origin, norm_ip, peer_ip, host,
                                server_port):
    """Whether the caller's session_id, origin, peer IP, and optional cookies match ticket rec and its auth/grant."""
    if rec['sessionId'] != session_id or rec['origin'] != origin or rec['peerIp'] != norm_ip:
        return False
    if rec['mode'] == 'local':
        if cookies is None:
            return True
        if not _term_local_host_ok(state, host=host, server_port=server_port, origin=origin, require_origin=True):
            return False
        user, auth_key = _term_local_auth(_term_cookie_jar(cookies), st, t, peer_ip=peer_ip, host=host,
                                          server_port=server_port)
        return user is not None and auth_key == rec['grantKey']
    if not _term_grant_persisted_live(grant, st, t):
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
        _term_save_grants_locked()
        return False
    if cookies is None:
        return True
    jar = _term_cookie_jar(cookies)
    token = jar.get('pp_term')
    if not token or _auth.sha(token) != rec['grantKey']:
        return False
    return _term_grant_matches_request(grant, jar, st, t, peer_ip=peer_ip, host=host,
                                       server_port=server_port, origin=origin, require_origin=True)


def _term_ticket_check_locked(ticket, *, session_id, origin, peer_ip, norm_ip, host, server_port, cookies, now, store,
                              policy, hold=None):
    """Under LOGIN: validate a ticket (unclaimed when hold is None, or held by hold) against expiry, live grant,
    and caller bindings. Returns (key, rec, t) on match, else None; never touches another holder's ticket."""
    key = _auth.sha(ticket)
    rec = TERM_TICKETS.get(key)
    if rec is None or rec.get('hold') is not hold:
        return None
    if hold is None:
        t = time.time() if now is None else now
        if t >= rec['exp']:
            TERM_TICKETS.pop(key, None)
            return None
    else:
        t = rec['claimedAt']
    st = _auth.read_store() if store is None else store
    state = _term_policy.term_policy_state(st, _term_policy.read_term_policy() if policy is None else policy)
    grant = _term_ticket_live_grant(rec, state)
    if grant is None:
        TERM_TICKETS.pop(key, None)
        return None
    if not _term_ticket_matches_caller(rec, grant, state, cookies, st, t, session_id=session_id, origin=origin,
                                       norm_ip=norm_ip, peer_ip=peer_ip, host=host, server_port=server_port):
        return None
    return key, rec, t


def term_reserve_ticket(ticket, *, session_id, origin, peer_ip, host=None, server_port=None, cookies=None,
                        now=None, store=None, policy=None):
    """Atomically validate and exclusively reserve a 15-second ticket while an upgrade runs session/slot checks.
    Returns (ticket_metadata_dict, hold) on match, else None. The caller must consume or release the hold."""
    if not (isinstance(ticket, str) and ticket and isinstance(session_id, str) and isinstance(origin, str)):
        return None
    norm_ip = _term_policy._term_norm_ip(peer_ip)
    if norm_ip is None:
        return None
    with _base.LOGIN:
        found = _term_ticket_check_locked(
            ticket, session_id=session_id, origin=origin, peer_ip=peer_ip, norm_ip=norm_ip,
            host=host, server_port=server_port, cookies=cookies, now=now, store=store, policy=policy,
        )
        if found is None:
            return None
        _, rec, t = found
        meta = dict(rec)
        hold = object()
        rec['hold'] = hold
        rec['claimedAt'] = t
        return meta, hold


def term_release_ticket(ticket, hold, *, now=None):
    """Release an unconsumed in-flight ticket reservation, or drop it if it has expired."""
    if not (isinstance(ticket, str) and ticket and hold is not None):
        return
    key = _auth.sha(ticket)
    with _base.LOGIN:
        rec = TERM_TICKETS.get(key)
        if rec is None or rec.get('hold') is not hold:
            return
        t = time.time() if now is None else now
        if t >= rec['exp']:
            TERM_TICKETS.pop(key, None)
        else:
            rec.pop('hold', None)
            rec.pop('claimedAt', None)


def term_consume_ticket(ticket, *, session_id, origin, peer_ip, host=None, server_port=None, cookies=None,
                        now=None, store=None, policy=None, hold=None):
    """Atomically validate and consume a 15-second single-use ticket bound to auth/grant, session_id, origin, and
    peer_ip. When hold is given, only that reservation may consume it (at its claim timestamp, with fresh store/policy).
    Returns the ticket metadata dict on its one valid consumption, else None."""
    if not (isinstance(ticket, str) and ticket and isinstance(session_id, str) and isinstance(origin, str)):
        return None
    norm_ip = _term_policy._term_norm_ip(peer_ip)
    if norm_ip is None:
        return None
    with _base.LOGIN:
        found = _term_ticket_check_locked(
            ticket, session_id=session_id, origin=origin, peer_ip=peer_ip, norm_ip=norm_ip,
            host=host, server_port=server_port, cookies=cookies, now=now, store=store, policy=policy, hold=hold,
        )
        if found is None:
            return None
        key, _, _ = found
        rec = TERM_TICKETS.pop(key)
        rec.pop('hold', None)
        rec.pop('claimedAt', None)
        return rec
