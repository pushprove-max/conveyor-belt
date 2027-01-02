# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: one-time 8-character Crockford Base32 QR device pairing API
# (POST/DELETE /api/remote/pair and POST /login {pair, label}), extracted from dashboard_server_remote.py
# so both modules stay well under the 1000-line limit.
import re
import secrets
import threading
import time
import urllib.parse

PAIR_TTL = 600
PAIR_LEN = 8
PAIR_MAX_TRIES = 5
CROCKFORD = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
_PAIR_CODE_RE = re.compile(rf'^[{CROCKFORD}]{{{PAIR_LEN}}}$')
_PAIR_TRANS = str.maketrans({'O': '0', 'I': '1', 'L': '1'})

# Pending pairing codes live in memory only: sha256(normalized code) -> metadata dict (never plaintext code).
# PAIR_LOCK is a leaf lock (never acquire LOGIN or call change_store while holding it).
PAIR_LOCK = threading.Lock()
PAIR_PENDING = {}
PAIR_FAILS = [0]


def is_pair_query(query):
    """Whether /login's query string requests the QR pairing flow (?pair=1)."""
    return '1' in urllib.parse.parse_qs(query or '').get('pair', [])


def clear_pairing(user=None):
    """Clear all pending pairing codes (or only user's when given). Returns count removed."""
    with PAIR_LOCK:
        if user is None:
            count = len(PAIR_PENDING)
            PAIR_PENDING.clear()
            PAIR_FAILS[0] = 0
            return count
        keys = [k for k, v in PAIR_PENDING.items() if v.get('user') == user]
        for k in keys:
            del PAIR_PENDING[k]
        if not PAIR_PENDING:
            PAIR_FAILS[0] = 0
        return len(keys)


def prune_invalid_pairings(store=None, now=None):
    """Drop expired pairing codes or ones invalidated by remote disable/origin change, user epoch, or MFA state."""
    with PAIR_LOCK:
        if not PAIR_PENDING:
            return 0
    import dashboard_server_auth as _auth
    import dashboard_server_remote as _remote
    import dashboard_server_term_policy as _term_policy
    t = time.time() if now is None else now
    st = _auth.read_store() if store is None else store
    users = _auth.users_of(st)
    cur_origin = _remote.saved_remote_origin(st)
    dropped = 0
    with PAIR_LOCK:
        for k in list(PAIR_PENDING):
            entry = PAIR_PENDING[k]
            u = users.get(entry.get('user'))
            valid = (
                t < entry.get('exp', 0)
                and cur_origin is not None
                and entry.get('origin') == cur_origin
                and u is not None
                and u.get('epoch') == entry.get('epoch')
                and _term_policy.term_mfa_digest(u) == entry.get('mfaDigest')
                and (not u.get('mfa') or bool(entry.get('coded')))
            )
            if not valid:
                del PAIR_PENDING[k]
                dropped += 1
        if not PAIR_PENDING:
            PAIR_FAILS[0] = 0
    return dropped


def active_pairing_summary(store=None, now=None):
    """Return non-secret metadata for the latest valid pending pairing code, or None."""
    prune_invalid_pairings(store, now)
    with PAIR_LOCK:
        if not PAIR_PENDING:
            return None
        entry = dict(max(PAIR_PENDING.values(), key=lambda e: e['exp']))
    import dashboard_server_auth as _auth
    return {
        'user': entry['user'],
        'role': entry['role'],
        'terminalsAllowed': entry['terminalsAllowed'],
        'expiresAt': _auth.stamp(entry['exp']),
    }


def _normalize_pair_code(raw):
    if not isinstance(raw, str):
        return None
    cleaned = re.sub(r'[\s-]+', '', raw).upper().translate(_PAIR_TRANS)
    return cleaned if _PAIR_CODE_RE.fullmatch(cleaned) else None


def _new_pair_code():
    return ''.join(secrets.choice(CROCKFORD) for _ in range(PAIR_LEN))


def _check_pair_serve_safe(board_port, saved):
    """Fail closed if Tailscale CLI is unavailable, serve status fails, Funnel is active, or raw --tcp alert fires."""
    import dashboard_server_remote as _remote
    ts_path = _remote.find_tailscale()
    if not ts_path:
        return (409, {'ok': False, 'error': 'Tailscale CLI was not found on this machine.'})
    serve_data, serve_err = _remote._run_ts_json(ts_path, ['serve', 'status', '--json'], allow_empty=True)
    if serve_err:
        return (502, {'ok': False, 'error': serve_err})
    info = _remote._parse_serve_status(serve_data, board_port, expected_host=_remote._origin_host(saved['origin']))
    if info['funnelActive'] or info['tcpForwardAlert']:
        return (409, {
            'ok': False,
            'error': '; '.join(info['alerts']),
            'funnelActive': info['funnelActive'],
            'tcpForwardAlert': info['tcpForwardAlert'],
            'alerts': info['alerts'],
        })
    return None


def _create_first_admin(caller, spec):
    """Inline first-admin creation for pairing when LOCAL calls with 0 existing users (no setup token left)."""
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    if caller != _base.LOCAL:
        raise _auth.Refused('only this device may create the first admin while pairing', 403)
    if not isinstance(spec, dict) or set(spec) != {'user', 'password'} \
            or not isinstance(spec.get('user'), str) or not isinstance(spec.get('password'), str):
        raise _auth.Refused('createAdmin must contain user and password strings', 400)
    new_user, new_pw = spec['user'], spec['password']
    if not _base.USER.fullmatch(new_user):
        raise _auth.Refused('a user name is letters, digits, . _ -; up to 40', 400)
    problem = _auth.password_problem(new_pw, new_user)
    if problem:
        raise _auth.Refused(problem, 400)

    def _add(st):
        if _auth.users_of(st):
            raise _auth.Refused('users already exist: cannot create the first admin', 409)
        _auth.user_action(st, 'add', new_user, 'admin')
        _auth.set_hash(st, st['users'][new_user], new_pw)
        _auth.drop_setups(st, new_user)
        return st['users'][new_user]

    user_obj = _auth.change_store(_add)
    _auth.audit(caller, 'add', new_user, role='admin')
    return new_user, user_obj


def _resolve_pair_target(store, caller, body):
    """Resolve pairing target (name, user_dict) from caller, optional asUser (LOCAL only), and store users."""
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    users = _auth.users_of(store)
    if 'asUser' in body:
        if caller != _base.LOCAL:
            raise _auth.Refused('only this device may choose another user with asUser', 403)
        target = body['asUser']
        if not isinstance(target, str) or not target:
            raise _auth.Refused('asUser must be a non-empty string', 400)
        if target not in users:
            raise _auth.Refused(f'no such user: {target}', 404)
        user_obj = users[target]
    elif caller == _base.LOCAL:
        if not users:
            raise _auth.Refused('no dashboard user exists yet: supply createAdmin to pair the first admin', 409)
        if len(users) > 1:
            raise _auth.Refused('multiple users exist: specify asUser', 409)
        target = next(iter(users))
        user_obj = users[target]
    elif caller in users:
        target = caller
        user_obj = users[caller]
    else:
        raise _auth.Refused('log in to create a pairing code', 401)
    if not _auth.user_has_password(user_obj):
        raise _auth.Refused(f'user {target} has no password set yet', 409)
    return target, user_obj


def _verify_pair_mfa(target_name, target_epoch, target_digest, code, now):
    """Verify a fresh TOTP or recovery code for target_name inside change_store() under LOGIN,
    sharing the per-user in-memory MFA cooldown (never mutating global FAILS/LOCKED)."""
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    import dashboard_server_term_grants as _term_grants
    import dashboard_server_term_policy as _term_policy
    with _base.LOGIN:
        _term_grants._term_check_mfa_cooldown(target_name, now)
        if not isinstance(code, str) or not code:
            return 'missing'
        if not _auth.mfa_code_ok(code):
            return 'bad-shape'
        result = ['wrong']

        def _check(st):
            u = _auth.users_of(st).get(target_name)
            if u is None or u.get('epoch') != target_epoch or _term_policy.term_mfa_digest(u) != target_digest:
                result[0] = 'changed'
                return _auth.STORE_UNCHANGED
            if _auth.mfa_passes(u, code, now):
                result[0] = 'ok'
                return None
            result[0] = 'wrong'
            return _auth.STORE_UNCHANGED

        _auth.change_store(_check)
        if result[0] == 'ok':
            _term_grants._term_clear_mfa_failures(target_name)
        elif result[0] == 'wrong':
            _term_grants._term_record_mfa_failure(target_name, now)
        return result[0]


def handle_pair_create(handler):
    """Handle POST /api/remote/pair (admin + own_page())."""
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    import dashboard_server_remote as _remote
    import dashboard_server_term_policy as _term_policy
    import segno
    got = _remote._require_remote_admin(handler, write=True)
    if got is None:
        return None
    store, caller = got
    body = handler.json_body(_remote.MAX_REMOTE_BODY)
    if body is None:
        return None
    if not set(body) <= {'createAdmin', 'asUser', 'code'}:
        return handler.send_error(400)
    if 'createAdmin' in body and set(body) != {'createAdmin'}:
        return handler.json_reply(400, {'error': 'createAdmin cannot be combined with other fields'},
                                  {'Cache-Control': 'no-store'})
    saved = _remote.saved_remote(store)
    if saved is None:
        return handler.json_reply(409, {'error': 'enable remote HTTPS before creating a pairing code'},
                                  {'Cache-Control': 'no-store'})
    alert_err = _check_pair_serve_safe(handler.server.server_address[1], saved)
    if alert_err is not None:
        return handler.json_reply(alert_err[0], alert_err[1], {'Cache-Control': 'no-store'})

    now = time.time()
    try:
        if 'createAdmin' in body:
            target_name, target_u = _create_first_admin(caller, body['createAdmin'])
            coded = False
            store = _auth.read_store()
        else:
            target_name, target_u = _resolve_pair_target(store, caller, body)
            coded = False
            if target_u.get('mfa'):
                verdict = _verify_pair_mfa(
                    target_name,
                    target_u.get('epoch'),
                    _term_policy.term_mfa_digest(target_u),
                    body.get('code'),
                    now,
                )
                if verdict == 'missing':
                    return handler.json_reply(401, {'error': 'authenticator code required', 'mfaRequired': True},
                                              {'Cache-Control': 'no-store'})
                if verdict == 'bad-shape':
                    return handler.json_reply(400, {'error': 'invalid authenticator code'}, {'Cache-Control': 'no-store'})
                if verdict == 'changed':
                    return handler.json_reply(409, {'error': 'account changed: try again'}, {'Cache-Control': 'no-store'})
                if verdict != 'ok':
                    return handler.json_reply(401, {'error': 'wrong code'}, {'Cache-Control': 'no-store'})
                coded = True
                store = _auth.read_store()
                target_u = _auth.users_of(store).get(target_name)
                if target_u is None:
                    return handler.json_reply(409, {'error': 'account changed: try again'}, {'Cache-Control': 'no-store'})
    except _auth.Refused as e:
        return handler.json_reply(e.code, {'error': str(e)}, {'Cache-Control': 'no-store'})
    except OSError as e:
        return handler.json_reply(500, {'error': f'could not update login store: {e.strerror or e}'},
                                  {'Cache-Control': 'no-store'})

    role = target_u.get('role')
    origin = saved['origin']
    term_state = _term_policy.term_policy_state(store)
    term_origin = term_state.get('origin')
    terminals_allowed = bool(
        role == 'admin'
        and term_state['enabled']
        and (term_origin is None or term_origin == origin)
        and (term_state['mode'] == 'local' or target_name == term_state['owner'])
    )
    exp = now + PAIR_TTL
    with _base.LOGIN:
        prune_invalid_pairings(store, now)
        with PAIR_LOCK:
            for k in [k for k, v in PAIR_PENDING.items() if v.get('user') == target_name]:
                del PAIR_PENDING[k]
            code = _new_pair_code()
            code_hash = _auth.sha(code)
            while code_hash in PAIR_PENDING:
                code = _new_pair_code()
                code_hash = _auth.sha(code)
            PAIR_PENDING[code_hash] = {
                'user': target_name,
                'epoch': target_u.get('epoch'),
                'mfaDigest': _term_policy.term_mfa_digest(target_u),
                'coded': coded,
                'origin': origin,
                'role': role,
                'terminalsAllowed': terminals_allowed,
                'created': now,
                'exp': exp,
            }
    url = f'{origin}/login?pair=1#pair={code}'
    qr = segno.make(url, error='m')
    matrix = [[1 if cell else 0 for cell in row] for row in qr.matrix]
    _auth.audit(caller, 'pair-issue', target_name)
    return handler.json_reply(200, {
        'code': code,
        'expiresAt': _auth.stamp(exp),
        'url': url,
        'user': target_name,
        'role': role,
        'terminalsAllowed': terminals_allowed,
        'qr': {'matrix': matrix, 'size': len(matrix)},
    }, {'Cache-Control': 'no-store'})


def handle_delete(handler, path):
    """Handle DELETE /api/remote/pair (admin + own_page())."""
    if path != '/api/remote/pair':
        return handler.send_error(404)
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    import dashboard_server_remote as _remote
    got = _remote._require_remote_admin(handler, write=True)
    if got is None:
        return None
    _, user = got
    with _base.LOGIN:
        cancelled = clear_pairing()
    _auth.audit(user, 'pair-cancel', '-')
    return handler.json_reply(200, {'ok': True, 'cancelled': cancelled}, {'Cache-Control': 'no-store'})


def redeem_pair(handler, body):
    """POST /login {pair, label}: redeem one-time 8-char pairing code via start_session(trust=True).
    Uses its own 5-wrong-try wipe independent of LOCKED/FAILS."""
    import dashboard_server_auth as _auth
    import dashboard_server_base as _base
    pair_raw = body.get('pair')
    label = body.get('label', '')
    if not isinstance(pair_raw, str):
        return handler.send_error(400)
    if not isinstance(label, str) or len(label) > 40 or not label.isprintable():
        return handler.reply(400, 'Use at most 40 printable characters for the device name. Use ordinary spaces.')
    norm = _normalize_pair_code(pair_raw)
    wiped = False
    entry = None
    cookies = None
    with _base.LOGIN:
        now = time.time()
        store = _auth.read_store()
        prune_invalid_pairings(store, now)
        key = _auth.sha(norm) if norm is not None else None
        with PAIR_LOCK:
            entry = PAIR_PENDING.pop(key, None) if key is not None else None
            if entry is None:
                if PAIR_PENDING:
                    PAIR_FAILS[0] += 1
                    if PAIR_FAILS[0] >= PAIR_MAX_TRIES:
                        PAIR_PENDING.clear()
                        PAIR_FAILS[0] = 0
                        wiped = True
            else:
                PAIR_FAILS[0] = 0
        if entry is not None:
            kept_dev = _auth.own_cookies(handler.headers.get('Cookie', '')).get('pp_device')
            try:
                cookies = _auth.start_session(entry['user'], entry['epoch'], True, label, now, entry['coded'], kept_dev)
            except OSError:
                return handler.reply(503, 'the login store cannot be read or written: no login was completed')
    if wiped:
        _auth.audit('login', 'pair-wipe', '-')
        return handler.reply(401, 'too many wrong pairing codes: all active codes were cleared')
    if entry is None:
        return handler.reply(401, 'invalid or expired pairing code')
    if cookies is None:
        return handler.reply(401, 'your login changed: request a new pairing code')
    _auth.audit(entry['user'], 'pair-redeem', entry['user'])
    handler.logged_in(cookies)
