# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_plans.py and before
# dashboard_server_term_policy.py, not a module of its own: server-backed pp_term unlock grants (15 m inactivity TTL extended
# only by genuine user input, 8 h absolute TTL), shared grant enforcement, and 15 s single-use WebSocket handoff
# tickets.
import hmac
import secrets
import time

from cryptography.fernet import InvalidToken

TERM_IDLE_TTL = 15 * 60   # 900 s inactivity TTL, extended ONLY by genuine user input
TERM_MAX_TTL = 8 * 3600   # 28800 s absolute TTL from grant creation
TERM_TICKET_TTL = 15      # 15 s single-use opaque ticket TTL for WebSocket handoff

# Active pp_term unlock grants: sha256(pp_term cookie) -> grant dict; memory only (restart invalidates all grants).
# Single-use WS handoff tickets: sha256(ticket) -> ticket dict; memory only. Both are guarded by LOGIN so unlock,
# lockout throttling, session lookup, grant mutation, and ticket issue/consume serialize atomically.
TERM_GRANTS = {}
TERM_TICKETS = {}


def _term_refuse(text, code, reason):
    """Build a Refused error carrying a fixed audit reason code (never derived from message text or client input)."""
    err = globals()['Refused'](text, code)
    err.reason = reason
    return err


def _term_cookie_jar(cookies):
    if isinstance(cookies, dict):
        return cookies
    if isinstance(cookies, str):
        return globals()['own_cookies'](cookies)
    return {}


def _term_session_key_live(sess_key, owner, epoch, store, now):
    """Whether sess_key names a live, unexpired pp_session in SESSIONS for owner at epoch."""
    g = globals()
    sess = g['SESSIONS'].get(sess_key)
    return bool(sess and sess.get('user') == owner and sess.get('epoch') == epoch
                and g['session_ok'](sess, g['users_of'](store), now))


def term_live_session(jar, owner, epoch, store, now):
    """Return sha256(pp_session) when jar carries a live, unexpired named pp_session belonging to owner at epoch
    (with its trusted device still valid if bound), else None. Never accepts pp_device alone or LOCAL."""
    token = jar.get('pp_session')
    if not token:
        return None
    sess_key = globals()['sha'](token)
    return sess_key if _term_session_key_live(sess_key, owner, epoch, store, now) else None


def _term_verify_mfa_under_store(state, code, now):
    """Verify fresh MFA code via mfa_passes() inside change_store(), re-checking pinned owner/epoch/mfaDigest under the
    store lock. Returns 'ok', 'bad', or 'invalidated'."""
    g = globals()
    result = ['bad']

    def check(st):
        u = g['users_of'](st).get(state['owner'])
        if (u is None or u.get('role') != 'admin' or u.get('epoch') != state['epoch']
                or not hmac.compare_digest(g['term_mfa_digest'](u), state['mfaDigest'])
                or not g['term_user_has_mfa'](u)):
            result[0] = 'invalidated'
            return g['STORE_UNCHANGED']
        try:
            ok = g['mfa_passes'](u, code, now)
        except (InvalidToken, OSError, ValueError):
            ok = False
        if not ok:
            result[0] = 'bad'
            return g['STORE_UNCHANGED']
        result[0] = 'ok'
        return None

    g['change_store'](check)
    return result[0]


def _term_require_mfa_code(state, code, now):
    """Validate MFA code shape and check it via mfa_passes() under the auth store lock; records lockout failures."""
    g = globals()
    if code is None or code == '':
        raise _term_refuse('authenticator code required', 401, 'auth-failed')
    if not g['mfa_code_ok'](code):
        raise _term_refuse('invalid authenticator code', 400, 'auth-failed')
    verdict = _term_verify_mfa_under_store(state, code, now)
    if verdict == 'invalidated':
        raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
    if verdict != 'ok':
        g['record_login_failure'](now)
        raise _term_refuse('wrong code', 401, 'auth-failed')


def _term_unlock_local(state, store, peer_ip, host, server_port, origin, password, code, now):
    g = globals()
    if not g['term_is_loopback'](peer_ip, host, server_port):
        raise _term_refuse('local terminal unlock requires a loopback connection', 403, 'non-loopback')
    want_origin = g['term_origin_for_host'](host, server_port)
    if not (isinstance(origin, str) and origin == want_origin and (state['origin'] is None or origin == state['origin'])):
        raise _term_refuse('origin is not allowed for local terminal unlock', 403, 'origin-mismatch')
    if now < g['LOCKED'][0]:
        raise _term_refuse('too many failed logins: try again in 15 minutes', 429, 'rate-limited')
    if not isinstance(password, str):
        raise _term_refuse('password is required', 400, 'auth-failed')
    if not g['password_ok'](store, state['owner'], password):
        g['record_login_failure'](now)
        raise _term_refuse('wrong password', 401, 'auth-failed')
    if state['mfaRequired']:
        _term_require_mfa_code(state, code, now)


def _term_unlock_admin_mfa(state, store, host, origin, cookies, code, now):
    g = globals()
    if not (isinstance(origin, str) and origin == state['origin']):
        raise _term_refuse('origin does not match enrolled terminal origin', 403, 'origin-mismatch')
    if host is not None and g['term_origin_for_host'](host) != state['origin']:
        raise _term_refuse('host does not match enrolled terminal origin', 403, 'origin-mismatch')
    sess_key = term_live_session(_term_cookie_jar(cookies), state['owner'], state['epoch'], store, now)
    if sess_key is None:
        raise _term_refuse('live named session required for terminal unlock', 401, 'session-required')
    if now < g['LOCKED'][0]:
        raise _term_refuse('too many failed logins: try again in 15 minutes', 429, 'rate-limited')
    _term_require_mfa_code(state, code, now)
    return sess_key


def term_unlock(*, peer_ip=None, host=None, server_port=None, origin=None, cookies='', password=None, code=None, now=None):
    """Validate mode-specific credentials and issue a server-backed pp_term unlock grant (15 m idle, 8 h max).
    Reuses password_ok(), mfa_passes(), and shared LOGIN/LOCKED throttling. Returns {'token', 'cookie', 'grant'} or
    raises Refused(message, http_status)."""
    g = globals()
    with g['LOGIN']:
        t = time.time() if now is None else now
        store = g['read_store']()
        state = g['term_policy_state'](store, g['read_term_policy']())
        if not state['enabled']:
            if state['reason'] == 'off':
                raise _term_refuse('terminals are disabled', 403, 'disabled')
            raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
        if state['mode'] == 'local':
            sess_key = _term_unlock_local(state, store, peer_ip, host, server_port, origin, password, code, t)
        else:
            sess_key = _term_unlock_admin_mfa(state, store, host, origin, cookies, code, t)
        again = g['term_policy_state'](g['read_store'](), g['read_term_policy']())
        if (not again['enabled'] or again['mode'] != state['mode'] or again['owner'] != state['owner']
                or again['epoch'] != state['epoch'] or not hmac.compare_digest(again['mfaDigest'], state['mfaDigest'])
                or again['origin'] != state['origin']):
            raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
        g['FAILS'].clear()
        for k in [k for k, v in TERM_GRANTS.items() if t >= v['idleExp'] or t >= v['maxExp']]:
            del TERM_GRANTS[k]
        token = secrets.token_urlsafe(32)
        grant = {
            'user': state['owner'],
            'mode': state['mode'],
            'epoch': state['epoch'],
            'mfaDigest': state['mfaDigest'],
            'origin': state['origin'],
            'session': sess_key,
            'created': t,
            'lastInput': t,
            'idleExp': t + TERM_IDLE_TTL,
            'maxExp': t + TERM_MAX_TTL,
        }
        TERM_GRANTS[g['sha'](token)] = grant
        return {'token': token, 'cookie': g['cookie']('pp_term', token, TERM_MAX_TTL), 'grant': dict(grant)}


def _term_grant_matches_policy(grant, state):
    return (state['enabled'] and grant['mode'] == state['mode'] and grant['user'] == state['owner']
            and grant['epoch'] == state['epoch'] and hmac.compare_digest(grant['mfaDigest'], state['mfaDigest'])
            and grant['origin'] == state['origin'])


def _term_grant_matches_request(grant, jar, st, t, *, peer_ip, host, server_port, origin, require_origin):
    g = globals()
    if grant['mode'] == 'local':
        if not g['term_is_loopback'](peer_ip, host, server_port):
            return False
        want_origin = g['term_origin_for_host'](host, server_port)
        if require_origin and (not isinstance(origin, str) or origin != want_origin):
            return False
        if origin is not None and origin != want_origin:
            return False
        return grant['origin'] is None or want_origin == grant['origin']
    sess_key = term_live_session(jar, grant['user'], grant['epoch'], st, t)
    if sess_key is None or sess_key != grant['session']:
        return False
    if require_origin and origin != grant['origin']:
        return False
    if origin is not None and origin != grant['origin']:
        return False
    return host is None or g['term_origin_for_host'](host) == grant['origin']


def _term_live_caller_session(jar, store, now):
    """Return (username, user_dict) for a live named pp_session in jar (never pp_device or LOCAL), else (None, None)."""
    token = jar.get('pp_session')
    if not token:
        return None, None
    g = globals()
    sess = g['SESSIONS'].get(g['sha'](token))
    users = g['users_of'](store)
    if not g['session_ok'](sess, users, now):
        return None, None
    name = sess['user']
    return name, users.get(name)


def _term_revoke_all_locked():
    """Drop every active pp_term grant and WS handoff ticket (caller holds LOGIN)."""
    TERM_GRANTS.clear()
    TERM_TICKETS.clear()


def _term_drop_tickets_for_grant(grant_key):
    """Drop every outstanding ticket bound to grant_key (caller holds LOGIN)."""
    for k in [k for k, v in TERM_TICKETS.items() if v['grantKey'] == grant_key]:
        del TERM_TICKETS[k]


def _term_drop_tickets_for_session(session_id):
    """Drop every outstanding ticket bound to session_id."""
    with globals()['LOGIN']:
        for k in [k for k, v in TERM_TICKETS.items() if v['sessionId'] == session_id]:
            del TERM_TICKETS[k]


def _term_check_grant_locked(jar, *, extend=False, peer_ip=None, host=None, server_port=None, origin=None,
                             require_origin=False, now=None, store=None, policy=None):
    """Validate pp_term grant under LOGIN. Returns (grant_key, grant_dict) or (None, None)."""
    g = globals()
    token = jar.get('pp_term')
    if not token:
        return None, None
    key = g['sha'](token)
    t = time.time() if now is None else now
    grant = TERM_GRANTS.get(key)
    if grant is None:
        return None, None
    if t >= grant['idleExp'] or t >= grant['maxExp']:
        TERM_GRANTS.pop(key, None)
        _term_drop_tickets_for_grant(key)
        return None, None
    st = g['read_store']() if store is None else store
    state = g['term_policy_state'](st, g['read_term_policy']() if policy is None else policy)
    if not _term_grant_matches_policy(grant, state):
        TERM_GRANTS.pop(key, None)
        _term_drop_tickets_for_grant(key)
        return None, None
    if not _term_grant_matches_request(grant, jar, st, t, peer_ip=peer_ip, host=host,
                                       server_port=server_port, origin=origin, require_origin=require_origin):
        return None, None
    if extend is True:
        grant['lastInput'] = t
        grant['idleExp'] = min(t + TERM_IDLE_TTL, grant['maxExp'])
    return key, grant


def _term_require_grant_locked(jar, *, peer_ip, host, server_port, origin, t, st, pol):
    """Shared policy, enrolled-origin, and pp_term grant check under LOGIN (never extends idleExp).
    Returns (state, grant_key, grant_dict) or raises Refused."""
    g = globals()
    if not isinstance(origin, str) or not origin:
        raise _term_refuse('origin is required for terminal action', 403, 'origin-mismatch')
    state = g['term_policy_state'](st, pol)
    if not state['enabled']:
        if state['reason'] == 'off':
            raise _term_refuse('terminals are disabled', 403, 'disabled')
        raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
    if state['origin'] is not None and origin != state['origin']:
        raise _term_refuse('origin does not match enrolled terminal origin', 403, 'origin-mismatch')
    grant_key, grant = _term_check_grant_locked(jar, extend=False, peer_ip=peer_ip, host=host,
                                                server_port=server_port, origin=origin, require_origin=True,
                                                now=t, store=st, policy=pol)
    if grant is None:
        raise _term_refuse('terminal access is locked: unlock terminals first', 403, 'grant-required')
    return state, grant_key, grant


def term_require_grant(cookies, *, peer_ip, host, server_port, origin, now=None, store=None, policy=None):
    """Validate active policy, enrolled origin, and live pp_term grant for terminal write routes (create, kill).
    Never extends idleExp. Returns (state, grant_dict) or raises Refused."""
    g = globals()
    jar = _term_cookie_jar(cookies)
    with g['LOGIN']:
        t = time.time() if now is None else now
        st = g['read_store']() if store is None else store
        pol = g['read_term_policy']() if policy is None else policy
        state, _, grant = _term_require_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                                     origin=origin, t=t, st=st, pol=pol)
        return state, dict(grant)


def _term_validate_grant(cookies, *, extend=False, peer_ip=None, host=None, server_port=None, origin=None,
                         require_origin=False, now=None, store=None, policy=None):
    """Validate pp_term grant against expiry, live policy, pinned owner/epoch/mfaDigest, and mode transport/session
    binding. Extends idleExp ONLY when extend is True (genuine user input), capped at maxExp."""
    jar = _term_cookie_jar(cookies)
    if not jar.get('pp_term'):
        return None
    with globals()['LOGIN']:
        _, grant = _term_check_grant_locked(jar, extend=extend, peer_ip=peer_ip, host=host, server_port=server_port,
                                            origin=origin, require_origin=require_origin, now=now, store=store,
                                            policy=policy)
        return dict(grant) if grant is not None else None


def term_check_grant(cookies, *, peer_ip=None, host=None, server_port=None, origin=None, require_origin=False,
                     now=None, store=None, policy=None):
    """Read-only grant validation. Never extends the 15-minute inactivity TTL."""
    return _term_validate_grant(cookies, extend=False, peer_ip=peer_ip, host=host, server_port=server_port,
                                origin=origin, require_origin=require_origin, now=now, store=store, policy=policy)


def term_touch_grant(cookies, *, user_input=False, peer_ip=None, host=None, server_port=None, origin=None,
                     require_origin=False, now=None, store=None, policy=None):
    """Validate grant and extend inactivity TTL ONLY when user_input is True (capped at 8 h maxExp).
    Background output or non-input checks pass user_input=False and never extend idleExp."""
    return _term_validate_grant(cookies, extend=(user_input is True), peer_ip=peer_ip, host=host,
                                server_port=server_port, origin=origin, require_origin=require_origin,
                                now=now, store=store, policy=policy)


def _term_revoke_grant_info(cookies):
    """Revoke the pp_term grant in cookies and its tickets; return (clear_cookie, revoked_grant_or_None)."""
    g = globals()
    jar = _term_cookie_jar(cookies)
    token = jar.get('pp_term')
    revoked = None
    if token:
        key = g['sha'](token)
        with g['LOGIN']:
            revoked = TERM_GRANTS.pop(key, None)
            _term_drop_tickets_for_grant(key)
    return g['cookie']('pp_term', '', 0), (dict(revoked) if revoked is not None else None)


def term_revoke_grant(cookies):
    """Revoke the pp_term grant in cookies (if any) and return the Set-Cookie header that clears pp_term."""
    return _term_revoke_grant_info(cookies)[0]


def term_issue_ticket(cookies, session_id, *, peer_ip, host, server_port, origin, now=None, store=None, policy=None):
    """Issue a 15-second single-use opaque WebSocket ticket bound to the caller's live pp_term grant, session_id,
    origin, and normalized peer_ip. Never extends grant idleExp. Raises Refused(message, status) on failure."""
    g = globals()
    if not (isinstance(session_id, str) and g['TERM_SESSION_ID'].fullmatch(session_id)):
        raise _term_refuse('invalid terminal session id', 400, 'bad-body')
    norm_ip = g['_term_norm_ip'](peer_ip)
    if norm_ip is None:
        raise _term_refuse('invalid client address', 403, 'invalid-client')
    jar = _term_cookie_jar(cookies)
    with g['LOGIN']:
        t = time.time() if now is None else now
        st = g['read_store']() if store is None else store
        pol = g['read_term_policy']() if policy is None else policy
        _, grant_key, grant = _term_require_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                                         origin=origin, t=t, st=st, pol=pol)
        for k in [k for k, v in TERM_TICKETS.items() if t >= v['exp']]:
            del TERM_TICKETS[k]
        ticket = secrets.token_urlsafe(32)
        ticket_key = g['sha'](ticket)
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
                'expiresAt': g['stamp'](exp), 'user': grant['user'], 'mode': grant['mode']}


def _term_ticket_live_grant(rec, st, pol, t):
    """Return the live grant bound to ticket rec under LOGIN, or None (dropping dead grant and its tickets)."""
    g = globals()
    grant = TERM_GRANTS.get(rec['grantKey'])
    if grant is None or t >= grant['idleExp'] or t >= grant['maxExp']:
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
        return None
    if not _term_grant_matches_policy(grant, g['term_policy_state'](st, pol)):
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
        return None
    if grant['mode'] == 'admin-mfa' and not _term_session_key_live(grant['session'], grant['user'], grant['epoch'], st, t):
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
        return None
    return grant


def _term_ticket_matches_caller(rec, grant, cookies, st, t, *, session_id, origin, norm_ip, peer_ip, host, server_port):
    """Whether the caller's session_id, origin, peer IP, and optional cookies match ticket rec and its grant."""
    if rec['sessionId'] != session_id or rec['origin'] != origin or rec['peerIp'] != norm_ip:
        return False
    if cookies is None:
        return True
    jar = _term_cookie_jar(cookies)
    token = jar.get('pp_term')
    if not token or globals()['sha'](token) != rec['grantKey']:
        return False
    return _term_grant_matches_request(grant, jar, st, t, peer_ip=peer_ip, host=host,
                                       server_port=server_port, origin=origin, require_origin=True)


def term_consume_ticket(ticket, *, session_id, origin, peer_ip, host=None, server_port=None, cookies=None,
                        now=None, store=None, policy=None):
    """Atomically validate and consume a 15-second single-use ticket bound to grant, session_id, origin, and peer_ip.
    Returns the ticket metadata dict on its one valid consumption, else None."""
    if not (isinstance(ticket, str) and ticket and isinstance(session_id, str) and isinstance(origin, str)):
        return None
    g = globals()
    norm_ip = g['_term_norm_ip'](peer_ip)
    if norm_ip is None:
        return None
    key = g['sha'](ticket)
    with g['LOGIN']:
        t = time.time() if now is None else now
        rec = TERM_TICKETS.get(key)
        if rec is None:
            return None
        if t >= rec['exp']:
            TERM_TICKETS.pop(key, None)
            return None
        st = g['read_store']() if store is None else store
        pol = g['read_term_policy']() if policy is None else policy
        grant = _term_ticket_live_grant(rec, st, pol, t)
        if grant is None:
            TERM_TICKETS.pop(key, None)
            return None
        if not _term_ticket_matches_caller(rec, grant, cookies, st, t, session_id=session_id, origin=origin,
                                           norm_ip=norm_ip, peer_ip=peer_ip, host=host, server_port=server_port):
            return None
        return TERM_TICKETS.pop(key)
