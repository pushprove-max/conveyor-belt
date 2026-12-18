# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_plans.py and before
# dashboard_server_term_policy.py, not a module of its own: Board-session terminal authorization for local mode,
# server-backed pp_term unlock grants for opt-in admin-mfa mode (no 15 m / 8 h expiry), and 15 s single-use WebSocket
# handoff tickets.
import hmac
import secrets
import time

from cryptography.fernet import InvalidToken

TERM_TICKET_TTL = 15      # 15 s single-use opaque ticket TTL for WebSocket handoff

# Active admin-mfa pp_term unlock grants: sha256(pp_term cookie) -> grant dict; memory only, valid for the bound
# Board pp_session (no 15 m idle or 8 h absolute expiry). Single-use WS handoff tickets: sha256(ticket) -> ticket
# dict; memory only. Both are guarded by LOGIN so unlock, lockout throttling, session lookup, grant mutation, and
# ticket issue/consume serialize atomically.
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


def _term_local_host_ok(state, *, host, server_port, origin, require_origin):
    """Validate Host, server_port, and Origin for local mode: enforces own_origin_ok() when origin is unpinned,
    and exact enrolled origin when explicitly pinned in dashboard-term.json."""
    g = globals()
    if not isinstance(host, str) or not host:
        return False
    want_origin = g['term_origin_for_host'](host, server_port)
    if want_origin is None:
        return False
    if state['origin'] is None:
        if server_port is not None and not g['own_origin_ok']('https://' + host, host, server_port):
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
    g = globals()
    users = g['users_of'](store)
    sess_tok = jar.get('pp_session')
    if sess_tok:
        h = g['sha'](sess_tok)
        sess = g['SESSIONS'].get(h)
        if g['session_ok'](sess, users, now):
            name = sess['user']
            return (name, f'sess:{h}') if g['role_of'](store, name) == 'admin' else (None, None)
    dev_tok = jar.get('pp_device')
    if dev_tok:
        h = g['sha'](dev_tok)
        for name, u in users.items():
            for d in g['devices_of'](u).values():
                if isinstance(d, dict) and d.get('sha') == h and g['device_ok'](d, now):
                    return (name, f'dev:{h}') if g['role_of'](store, name) == 'admin' else (None, None)
    if g['no_login_here'](store) and g['term_is_loopback'](peer_ip, host, server_port):
        norm_ip = g['_term_norm_ip'](peer_ip) or ''
        return g['LOCAL'], f'local:{norm_ip}'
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
    """Validate mode-specific access: in local mode reuses normal Board auth with no password/MFA or pp_term cookie;
    in opt-in admin-mfa mode validates live owner session, exact origin, and fresh MFA code and issues a pp_term
    grant bound to that Board session (no 15 m / 8 h expiry). Returns {'token', 'cookie', 'grant'} or raises
    Refused(message, http_status)."""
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
            user = _term_unlock_local(state, store, peer_ip, host, server_port, origin, cookies, t)
            return {'token': None, 'cookie': None, 'grant': {'user': user, 'mode': 'local', 'origin': state['origin']}}
        sess_key = _term_unlock_admin_mfa(state, store, host, origin, cookies, code, t)
        again_store = g['read_store']()
        again = g['term_policy_state'](again_store, g['read_term_policy']())
        if (not again['enabled'] or again['mode'] != state['mode'] or again['owner'] != state['owner']
                or again['epoch'] != state['epoch'] or not hmac.compare_digest(again['mfaDigest'], state['mfaDigest'])
                or again['origin'] != state['origin']):
            raise _term_refuse('terminal enrollment is no longer valid: re-enroll from the CLI', 403, 'enrollment-invalid')
        g['FAILS'].clear()
        for k in [k for k, v in TERM_GRANTS.items()
                  if not _term_session_key_live(v['session'], v['user'], v['epoch'], again_store, t)]:
            del TERM_GRANTS[k]
            _term_drop_tickets_for_grant(k)
        token = secrets.token_urlsafe(32)
        grant = {
            'user': state['owner'],
            'mode': state['mode'],
            'epoch': state['epoch'],
            'mfaDigest': state['mfaDigest'],
            'origin': state['origin'],
            'session': sess_key,
            'created': t,
        }
        TERM_GRANTS[g['sha'](token)] = grant
        return {'token': token, 'cookie': g['cookie']('pp_term', token, g['SESSION_TTL']), 'grant': dict(grant)}


def _term_grant_matches_policy(grant, state):
    return (state['enabled'] and grant['mode'] == state['mode'] and grant['user'] == state['owner']
            and grant['epoch'] == state['epoch'] and hmac.compare_digest(grant['mfaDigest'], state['mfaDigest'])
            and grant['origin'] == state['origin'])


def _term_grant_matches_request(grant, jar, st, t, *, peer_ip, host, server_port, origin, require_origin):
    g = globals()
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


def _term_check_grant_locked(jar, *, peer_ip=None, host=None, server_port=None, origin=None,
                             require_origin=False, now=None, store=None, policy=None):
    """Validate terminal access under LOGIN. In local mode checks live Board auth and host/origin rules directly;
    in admin-mfa mode validates the pp_term grant and bound pp_session. Returns (key, grant_dict) or (None, None)."""
    g = globals()
    t = time.time() if now is None else now
    st = g['read_store']() if store is None else store
    state = g['term_policy_state'](st, g['read_term_policy']() if policy is None else policy)
    if not state['enabled']:
        return None, None
    if state['mode'] == 'local':
        return _term_local_grant(jar, state, st, t, peer_ip=peer_ip, host=host, server_port=server_port,
                                 origin=origin, require_origin=require_origin)
    token = jar.get('pp_term')
    if not token:
        return None, None
    key = g['sha'](token)
    grant = TERM_GRANTS.get(key)
    if grant is None:
        return None, None
    if not _term_grant_matches_policy(grant, state):
        TERM_GRANTS.pop(key, None)
        _term_drop_tickets_for_grant(key)
        return None, None
    if not _term_grant_matches_request(grant, jar, st, t, peer_ip=peer_ip, host=host,
                                       server_port=server_port, origin=origin, require_origin=require_origin):
        return None, None
    return key, grant


def _term_require_grant_locked(jar, *, peer_ip, host, server_port, origin, t, st, pol):
    """Shared policy, origin, and session/grant check under LOGIN.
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
    g = globals()
    jar = _term_cookie_jar(cookies)
    with g['LOGIN']:
        t = time.time() if now is None else now
        st = g['read_store']() if store is None else store
        pol = g['read_term_policy']() if policy is None else policy
        state, _, grant = _term_require_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                                     origin=origin, t=t, st=st, pol=pol)
        return state, dict(grant)


def term_check_grant(cookies, *, peer_ip=None, host=None, server_port=None, origin=None, require_origin=False,
                     now=None, store=None, policy=None):
    """Validate terminal access against live policy, owner/epoch/mfaDigest, origin/Host, and Board session (local)
    or bound pp_term grant (admin-mfa). Returns a grant dict copy or None."""
    jar = _term_cookie_jar(cookies)
    with globals()['LOGIN']:
        _, grant = _term_check_grant_locked(jar, peer_ip=peer_ip, host=host, server_port=server_port,
                                            origin=origin, require_origin=require_origin, now=now, store=store,
                                            policy=policy)
        return dict(grant) if grant is not None else None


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
    """Issue a 15-second single-use opaque WebSocket ticket bound to the caller's live Board auth (local) or pp_term
    grant (admin-mfa), session_id, origin, and normalized peer_ip. Raises Refused(message, status) on failure."""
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


def _term_ticket_live_grant(rec, state):
    """Return the live grant (admin-mfa) or local state marker bound to ticket rec under LOGIN, else None."""
    if not state['enabled'] or state['mode'] != rec['mode']:
        return None
    if rec['mode'] == 'local':
        return {'mode': 'local', 'origin': state['origin']}
    grant = TERM_GRANTS.get(rec['grantKey'])
    if grant is None:
        return None
    if not _term_grant_matches_policy(grant, state):
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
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
    if not _term_session_key_live(grant['session'], grant['user'], grant['epoch'], st, t):
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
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
    """Atomically validate and consume a 15-second single-use ticket bound to auth/grant, session_id, origin, and
    peer_ip. Returns the ticket metadata dict on its one valid consumption, else None."""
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
        state = g['term_policy_state'](st, g['read_term_policy']() if policy is None else policy)
        grant = _term_ticket_live_grant(rec, state)
        if grant is None:
            TERM_TICKETS.pop(key, None)
            return None
        if not _term_ticket_matches_caller(rec, grant, state, cookies, st, t, session_id=session_id, origin=origin,
                                           norm_ip=norm_ip, peer_ip=peer_ip, host=host, server_port=server_port):
            return None
        return TERM_TICKETS.pop(key)
