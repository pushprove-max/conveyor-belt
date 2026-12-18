# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_plans.py and before
# dashboard_server_handler.py, not a module of its own: CLI-only terminal policy enrollment in private 0600 storage
# (dashboard-term.json beside AUTH), owner credential and MFA-aware pinning, server-backed pp_term unlock grants
# (15 m inactivity TTL extended only by genuine user input, 8 h absolute TTL), 15 s single-use WebSocket handoff
# tickets, and the Terms HTTP mixin (/api/terms, /api/terms/unlock, /api/terms/lock, /api/terms/ticket). Never reads
# terminal enablement from host config and accepts no HTTP policy changes.
import fcntl
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import stat
import sys
import threading
import time
import urllib.parse

from cryptography.fernet import InvalidToken

TERM_POLICY = os.path.join(os.path.dirname(globals()['AUTH']), 'dashboard-term.json')
TERM_IDLE_TTL = 15 * 60   # 900 s inactivity TTL, extended ONLY by genuine user input
TERM_MAX_TTL = 8 * 3600   # 28800 s absolute TTL from grant creation
TERM_TICKET_TTL = 15      # 15 s single-use opaque ticket TTL for WebSocket handoff
TERM_LOCK_BODY = 256      # POST /api/terms/lock: empty or {}
TERM_TICKET_BODY = 1024   # POST /api/terms/ticket: {sessionId}
TERM_MODES = frozenset({'off', 'local', 'admin-mfa'})
TERM_HOSTNAME = re.compile(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$')
TERM_SESSION_ID = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')
TERM_USAGE = 'usage: dashboard_server.py terminals off|local|admin-mfa --owner <admin> [--origin <https-url>]'

# Cached policy file: ((mtime_ns, size, ino), dict). Cleared on OSError or symlink/non-regular file so a later repair
# is never masked by a stale entry.
TERM_POLICY_CACHE = [None, None]
TERM_POLICY_LOCK = threading.Lock()
# Active pp_term unlock grants: sha256(pp_term cookie) -> grant dict; memory only (restart invalidates all grants).
# Single-use WS handoff tickets: sha256(ticket) -> ticket dict; memory only. Both are guarded by LOGIN so unlock,
# lockout throttling, session lookup, grant mutation, and ticket issue/consume serialize atomically.
TERM_GRANTS = {}
TERM_TICKETS = {}


def _load_term_policy_strict():
    """Read dashboard-term.json with O_NOFOLLOW; raise OSError if unreadable, return {'mode': 'off'} if non-regular or
    malformed JSON."""
    path = globals()['TERM_POLICY']
    fd = os.open(path, os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return {'mode': 'off'}
        with os.fdopen(fd, 'r', encoding='utf-8') as f:
            fd = -1
            data = json.load(f)
    except ValueError:
        return {'mode': 'off'}
    finally:
        if fd >= 0:
            os.close(fd)
    return data if isinstance(data, dict) else {'mode': 'off'}


def read_term_policy():
    """The terminal policy, parsed again only when dashboard-term.json changed. Fails closed to {'mode': 'off'} when
    missing, symlinked, non-regular, unreadable, or malformed."""
    path = globals()['TERM_POLICY']
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            with TERM_POLICY_LOCK:
                TERM_POLICY_CACHE[:] = [None, None]
            return {'mode': 'off'}
        key = (st.st_mtime_ns, st.st_size, st.st_ino)
    except OSError:
        with TERM_POLICY_LOCK:
            TERM_POLICY_CACHE[:] = [None, None]
        return {'mode': 'off'}
    with TERM_POLICY_LOCK:
        if TERM_POLICY_CACHE[0] != key:
            try:
                TERM_POLICY_CACHE[:] = [key, _load_term_policy_strict()]
            except OSError:
                TERM_POLICY_CACHE[:] = [None, None]
                return {'mode': 'off'}
        return TERM_POLICY_CACHE[1]


def write_term_policy(policy):
    """Write dashboard-term.json atomically (temp + os.replace) with mode 0600 under an exclusive flock."""
    path = globals()['TERM_POLICY']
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
                json.dump(policy, f, separators=(',', ':'), sort_keys=True)
            os.replace(tmp, path)
        except BaseException:
            if fd >= 0:
                os.close(fd)
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
    with TERM_POLICY_LOCK:
        TERM_POLICY_CACHE[:] = [None, None]


def _term_parse_port(port_s):
    if not port_s.isdigit():
        return None
    port = int(port_s)
    return port if 1 <= port <= 65535 and str(port) == port_s else None


def _term_parse_ipv6_host(host):
    end = host.find(']')
    if end < 2:
        return None, None
    try:
        ip = ipaddress.ip_address(host[1:end])
    except ValueError:
        return None, None
    if ip.version != 6:
        return None, None
    rest = host[end + 1:]
    if rest == '':
        return ip.compressed, None
    port = _term_parse_port(rest[1:]) if rest.startswith(':') else None
    return (ip.compressed, port) if port is not None else (None, None)


def term_parse_host(host):
    """Parse an HTTP Host or origin netloc into (normalized_hostname, port_or_None), or (None, None) if invalid."""
    if not isinstance(host, str) or not host or any(ord(c) <= 32 or ord(c) >= 127 for c in host):
        return None, None
    if host.startswith('['):
        return _term_parse_ipv6_host(host)
    name, sep, port_s = host.partition(':')
    port = _term_parse_port(port_s) if sep else None
    if sep and port is None:
        return None, None
    name = name.lower()
    if not name or len(name) > 253:
        return None, None
    try:
        ip = ipaddress.ip_address(name)
        return (ip.compressed, port) if ip.version == 4 else (None, None)
    except ValueError:
        if all(part.isdigit() for part in name.split('.')):
            return None, None
        return (name, port) if TERM_HOSTNAME.fullmatch(name) else (None, None)


def term_normalize_origin(raw):
    """Strict allowlist parser for an HTTPS origin (no path, query, fragment, userinfo, or trailing slash).
    Returns canonical 'https://<host>[:<port>]' (default port 443 omitted) or None."""
    if not isinstance(raw, str) or not raw.startswith('https://') or any(ord(c) <= 32 or ord(c) >= 127 for c in raw):
        return None
    netloc = raw[len('https://'):]
    if any(ch in netloc for ch in ('/', '?', '#', '@', '\\')):
        return None
    name, port = term_parse_host(netloc)
    if name is None:
        return None
    host_part = f'[{name}]' if ':' in name else name
    port_part = '' if port in (None, 443) else f':{port}'
    return f'https://{host_part}{port_part}'


def term_origin_for_host(host, server_port=None):
    """Canonical HTTPS origin matching Host (and server_port when given), or None if invalid or port differs."""
    name, port = term_parse_host(host)
    if name is None:
        return None
    eff = 443 if port is None else port
    if server_port is not None and eff != int(server_port):
        return None
    host_part = f'[{name}]' if ':' in name else name
    port_part = '' if eff == 443 else f':{eff}'
    return f'https://{host_part}{port_part}'


def term_is_loopback_name(name):
    """Whether a normalized hostname or IP string is localhost or a loopback address."""
    if name == 'localhost':
        return True
    try:
        ip = ipaddress.ip_address(name)
    except ValueError:
        return False
    ip = getattr(ip, 'ipv4_mapped', None) or ip
    return ip.is_loopback


def _term_norm_ip(peer_ip):
    """Return canonical compressed IP string (unwrapping IPv4-mapped IPv6), or None if invalid."""
    if not isinstance(peer_ip, str):
        return None
    try:
        ip = ipaddress.ip_address(peer_ip)
    except ValueError:
        return None
    ip = getattr(ip, 'ipv4_mapped', None) or ip
    return ip.compressed


def term_is_loopback(peer_ip, host, server_port):
    """Whether the socket peer IP and Host header are both loopback on this server's port (never reads proxy headers)."""
    norm_peer = _term_norm_ip(peer_ip)
    if norm_peer is None or server_port is None or not ipaddress.ip_address(norm_peer).is_loopback:
        return False
    name, port = term_parse_host(host)
    if name is None:
        return False
    eff = 443 if port is None else port
    return term_is_loopback_name(name) and eff == int(server_port)


def term_user_has_mfa(user):
    """Whether user has active TOTP MFA configured."""
    return isinstance(user, dict) and user.get('mfa') is True and isinstance(user.get('totp'), str) and bool(user['totp'])


def term_mfa_digest(user):
    """SHA-256 hex digest pinning a user's MFA state and encrypted TOTP secret (excluding volatile totpStep/recovery),
    so any MFA addition, removal, or replacement invalidates enrollment even without an epoch bump."""
    mfa_on = bool(user.get('mfa')) if isinstance(user, dict) else False
    totp_val = user.get('totp') if isinstance(user, dict) and isinstance(user.get('totp'), str) else ''
    payload = json.dumps({'mfa': mfa_on, 'totp': totp_val}, sort_keys=True, separators=(',', ':'))
    return hashlib.sha256(payload.encode()).hexdigest()


def _term_inactive(reason, configured='off', owner=None, origin=None):
    return {'enabled': False, 'mode': 'off', 'configuredMode': configured, 'owner': owner, 'origin': origin, 'reason': reason}


def _term_validate_mode_origin(mode, raw_origin, require_exact=False):
    """Validate origin for mode: required HTTPS origin for admin-mfa, optional loopback HTTPS origin for local.
    Returns (ok, normalized_origin_or_None, error_message_or_None)."""
    if mode == 'admin-mfa':
        if not raw_origin:
            return False, None, 'terminals admin-mfa requires --origin <https-url>'
        norm = term_normalize_origin(raw_origin)
        if norm is None or (require_exact and norm != raw_origin):
            return False, None, f'invalid https origin: {raw_origin}'
        return True, norm, None
    if raw_origin is None:
        return True, None, None
    norm = term_normalize_origin(raw_origin)
    if norm is None or (require_exact and norm != raw_origin):
        return False, None, f'invalid https origin: {raw_origin}'
    host_name, _ = term_parse_host(norm[len('https://'):])
    if not term_is_loopback_name(host_name):
        return False, None, f'local terminals only accept a loopback https origin: {raw_origin}'
    return True, norm, None


def _term_owner_mismatch(u, mode, epoch, digest):
    """Return the invalidation reason string if user u fails any pinned invariant, else None."""
    if u is None:
        return 'owner-missing'
    if u.get('role') != 'admin':
        return 'owner-not-admin'
    if not globals()['user_has_password'](u):
        return 'owner-no-password'
    if u.get('epoch') != epoch:
        return 'epoch-changed'
    if not hmac.compare_digest(term_mfa_digest(u), digest):
        return 'mfa-changed'
    if mode == 'admin-mfa' and not term_user_has_mfa(u):
        return 'mfa-required'
    return None


def term_policy_state(store=None, policy=None):
    """Evaluate effective terminal policy against the live auth store. Fails closed to mode='off' whenever the policy
    is off, malformed, or any pinned owner invariant (admin role, password, epoch, mfaDigest, MFA requirement, origin)
    no longer matches."""
    g = globals()
    pol = read_term_policy() if policy is None else policy
    if not isinstance(pol, dict):
        return _term_inactive('invalid-policy')
    raw_mode = pol.get('mode', 'off')
    if raw_mode == 'off':
        return _term_inactive('off')
    if raw_mode not in ('local', 'admin-mfa'):
        return _term_inactive('invalid-policy', configured=str(raw_mode))
    owner, epoch, digest = pol.get('owner'), pol.get('epoch'), pol.get('mfaDigest')
    if not (isinstance(owner, str) and g['USER'].fullmatch(owner) and isinstance(epoch, int)
            and not isinstance(epoch, bool) and isinstance(digest, str) and len(digest) == 64):
        return _term_inactive('invalid-policy', configured=raw_mode)
    ok_origin, norm_origin, _ = _term_validate_mode_origin(raw_mode, pol.get('origin'), require_exact=True)
    if not ok_origin:
        return _term_inactive('invalid-origin', configured=raw_mode, owner=owner)
    st = g['read_store']() if store is None else store
    u = g['users_of'](st).get(owner)
    why = _term_owner_mismatch(u, raw_mode, epoch, digest)
    if why is not None:
        return _term_inactive(why, configured=raw_mode, owner=owner, origin=norm_origin)
    return {
        'enabled': True,
        'mode': raw_mode,
        'configuredMode': raw_mode,
        'owner': owner,
        'origin': norm_origin,
        'epoch': epoch,
        'mfaDigest': digest,
        'mfaRequired': raw_mode == 'admin-mfa' or term_user_has_mfa(u),
        'enrolledAt': pol.get('enrolledAt'),
        'reason': None,
    }


def _term_check_enroll_owner(mode, owner):
    """Validate the owner account in the auth store for CLI enrollment and return (user_dict, epoch)."""
    g = globals()
    Refused = g['Refused']
    if not (isinstance(owner, str) and g['USER'].fullmatch(owner)):
        raise Refused(f'terminals {mode} requires --owner <admin>')
    u = g['users_of'](g['parse_store']()).get(owner)
    if u is None:
        raise Refused(f'no such user: {owner}')
    if u.get('role') != 'admin':
        raise Refused(f'{owner} is not an admin')
    if not g['user_has_password'](u):
        raise Refused(f'{owner} has no usable password')
    epoch = u.get('epoch')
    if not isinstance(epoch, int) or isinstance(epoch, bool):
        raise Refused(f'{owner} has no valid epoch')
    if mode == 'admin-mfa' and not term_user_has_mfa(u):
        raise Refused(f'{owner} must have MFA enabled for admin-mfa terminals')
    if term_user_has_mfa(u):
        try:
            g['mfa_key']().decrypt(u['totp'].encode()).decode()
        except (InvalidToken, OSError, ValueError):
            raise Refused(f'cannot decrypt MFA secret for {owner}') from None
    return u, epoch


def enroll_terminals(mode, owner=None, origin=None, now=None):
    """CLI-only terminal enrollment: validates admin owner, credentials, MFA state, and origin, then writes
    dashboard-term.json atomically with mode 0600 and audits the action."""
    g = globals()
    Refused = g['Refused']
    if mode not in TERM_MODES:
        raise Refused(TERM_USAGE)
    if mode == 'off':
        if owner is not None or origin is not None:
            raise Refused('terminals off takes no --owner or --origin')
        pol = {'mode': 'off', 'updatedAt': g['stamp'](now)}
        write_term_policy(pol)
        g['audit']('cli', 'terminals', '-', mode='off')
        return pol
    u, epoch = _term_check_enroll_owner(mode, owner)
    ok_origin, norm_origin, err = _term_validate_mode_origin(mode, origin, require_exact=False)
    if not ok_origin:
        raise Refused(err)
    pol = {
        'mode': mode,
        'owner': owner,
        'epoch': epoch,
        'mfaDigest': term_mfa_digest(u),
        'origin': norm_origin,
        'enrolledAt': g['stamp'](now),
    }
    write_term_policy(pol)
    g['audit']('cli', 'terminals', owner, mode=mode, **({'origin': norm_origin} if norm_origin else {}))
    return pol


def cli_terminals(args):
    """Parse and run `dashboard_server.py terminals off|local|admin-mfa --owner <admin> [--origin <https-url>]`."""
    if not args or args[0] not in TERM_MODES:
        sys.exit(TERM_USAGE)
    mode = args[0]
    owner, origin = None, None
    i = 1
    while i < len(args):
        flag = args[i]
        if flag == '--owner' and owner is None and i + 1 < len(args):
            owner = args[i + 1]
            i += 2
        elif flag == '--origin' and origin is None and i + 1 < len(args):
            origin = args[i + 1]
            i += 2
        else:
            sys.exit(TERM_USAGE)
    try:
        pol = enroll_terminals(mode, owner=owner, origin=origin)
    except (globals()['Refused'], OSError) as e:
        sys.exit(str(e))
    if pol['mode'] == 'off':
        print('terminals disabled')
    elif pol.get('origin'):
        print(f"terminals enrolled: {pol['mode']} (owner {pol['owner']}, origin {pol['origin']})")
    else:
        print(f"terminals enrolled: {pol['mode']} (owner {pol['owner']})")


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
                or not hmac.compare_digest(term_mfa_digest(u), state['mfaDigest'])
                or not term_user_has_mfa(u)):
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
    Refused = g['Refused']
    if code is None or code == '':
        raise Refused('authenticator code required', 401)
    if not g['mfa_code_ok'](code):
        raise Refused('invalid authenticator code', 400)
    verdict = _term_verify_mfa_under_store(state, code, now)
    if verdict == 'invalidated':
        raise Refused('terminal enrollment is no longer valid: re-enroll from the CLI', 403)
    if verdict != 'ok':
        g['record_login_failure'](now)
        raise Refused('wrong code', 401)


def _term_unlock_local(state, store, peer_ip, host, server_port, origin, password, code, now):
    g = globals()
    Refused = g['Refused']
    if not term_is_loopback(peer_ip, host, server_port):
        raise Refused('local terminal unlock requires a loopback connection', 403)
    want_origin = term_origin_for_host(host, server_port)
    if not (isinstance(origin, str) and origin == want_origin and (state['origin'] is None or origin == state['origin'])):
        raise Refused('origin is not allowed for local terminal unlock', 403)
    if now < g['LOCKED'][0]:
        raise Refused('too many failed logins: try again in 15 minutes', 429)
    if not isinstance(password, str):
        raise Refused('password is required', 400)
    if not g['password_ok'](store, state['owner'], password):
        g['record_login_failure'](now)
        raise Refused('wrong password', 401)
    if state['mfaRequired']:
        _term_require_mfa_code(state, code, now)


def _term_unlock_admin_mfa(state, store, host, origin, cookies, code, now):
    g = globals()
    Refused = g['Refused']
    if not (isinstance(origin, str) and origin == state['origin']):
        raise Refused('origin does not match enrolled terminal origin', 403)
    if host is not None and term_origin_for_host(host) != state['origin']:
        raise Refused('host does not match enrolled terminal origin', 403)
    sess_key = term_live_session(_term_cookie_jar(cookies), state['owner'], state['epoch'], store, now)
    if sess_key is None:
        raise Refused('live named session required for terminal unlock', 401)
    if now < g['LOCKED'][0]:
        raise Refused('too many failed logins: try again in 15 minutes', 429)
    _term_require_mfa_code(state, code, now)
    return sess_key


def term_unlock(*, peer_ip=None, host=None, server_port=None, origin=None, cookies='', password=None, code=None, now=None):
    """Validate mode-specific credentials and issue a server-backed pp_term unlock grant (15 m idle, 8 h max).
    Reuses password_ok(), mfa_passes(), and shared LOGIN/LOCKED throttling. Returns {'token', 'cookie', 'grant'} or
    raises Refused(message, http_status)."""
    g = globals()
    Refused = g['Refused']
    with g['LOGIN']:
        t = time.time() if now is None else now
        store = g['read_store']()
        state = term_policy_state(store, read_term_policy())
        if not state['enabled']:
            msg = 'terminals are disabled' if state['reason'] == 'off' else 'terminal enrollment is no longer valid: re-enroll from the CLI'
            raise Refused(msg, 403)
        if state['mode'] == 'local':
            sess_key = _term_unlock_local(state, store, peer_ip, host, server_port, origin, password, code, t)
        else:
            sess_key = _term_unlock_admin_mfa(state, store, host, origin, cookies, code, t)
        again = term_policy_state(g['read_store'](), read_term_policy())
        if (not again['enabled'] or again['mode'] != state['mode'] or again['owner'] != state['owner']
                or again['epoch'] != state['epoch'] or not hmac.compare_digest(again['mfaDigest'], state['mfaDigest'])
                or again['origin'] != state['origin']):
            raise Refused('terminal enrollment is no longer valid: re-enroll from the CLI', 403)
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
    if grant['mode'] == 'local':
        if not term_is_loopback(peer_ip, host, server_port):
            return False
        want_origin = term_origin_for_host(host, server_port)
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
    return host is None or term_origin_for_host(host) == grant['origin']


def _term_drop_tickets_for_grant(grant_key):
    """Drop every outstanding ticket bound to grant_key (caller holds LOGIN)."""
    for k in [k for k, v in TERM_TICKETS.items() if v['grantKey'] == grant_key]:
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
    state = term_policy_state(st, read_term_policy() if policy is None else policy)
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
    Refused = g['Refused']
    if not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id)):
        raise Refused('invalid terminal session id', 400)
    norm_ip = _term_norm_ip(peer_ip)
    if norm_ip is None:
        raise Refused('invalid client address', 403)
    if not isinstance(origin, str) or not origin:
        raise Refused('origin is required for terminal ticket', 403)
    jar = _term_cookie_jar(cookies)
    with g['LOGIN']:
        t = time.time() if now is None else now
        st = g['read_store']() if store is None else store
        pol = read_term_policy() if policy is None else policy
        state = term_policy_state(st, pol)
        if not state['enabled']:
            msg = 'terminals are disabled' if state['reason'] == 'off' else 'terminal enrollment is no longer valid: re-enroll from the CLI'
            raise Refused(msg, 403)
        if state['origin'] is not None and origin != state['origin']:
            raise Refused('origin does not match enrolled terminal origin', 403)
        grant_key, grant = _term_check_grant_locked(jar, extend=False, peer_ip=peer_ip, host=host,
                                                    server_port=server_port, origin=origin, require_origin=True,
                                                    now=t, store=st, policy=pol)
        if grant is None:
            raise Refused('terminal access is locked: unlock terminals first', 403)
        for k in [k for k, v in TERM_TICKETS.items() if t >= v['exp']]:
            del TERM_TICKETS[k]
        ticket = secrets.token_urlsafe(32)
        exp = t + TERM_TICKET_TTL
        TERM_TICKETS[g['sha'](ticket)] = {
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
    grant = TERM_GRANTS.get(rec['grantKey'])
    if grant is None or t >= grant['idleExp'] or t >= grant['maxExp']:
        TERM_GRANTS.pop(rec['grantKey'], None)
        _term_drop_tickets_for_grant(rec['grantKey'])
        return None
    if not _term_grant_matches_policy(grant, term_policy_state(st, pol)):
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
    norm_ip = _term_norm_ip(peer_ip)
    if norm_ip is None:
        return None
    g = globals()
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
        pol = read_term_policy() if policy is None else policy
        grant = _term_ticket_live_grant(rec, st, pol, t)
        if grant is None:
            TERM_TICKETS.pop(key, None)
            return None
        if not _term_ticket_matches_caller(rec, grant, cookies, st, t, session_id=session_id, origin=origin,
                                           norm_ip=norm_ip, peer_ip=peer_ip, host=host, server_port=server_port):
            return None
        return dict(TERM_TICKETS.pop(key))


def _term_refusal_reason(err):
    """Map a Refused error to a short, fixed audit reason code (never echoing client input or secrets)."""
    msg = str(err)
    if err.code == 429:
        return 'rate-limited'
    if 'disabled' in msg:
        return 'disabled'
    if 'enrollment is no longer valid' in msg:
        return 'enrollment-invalid'
    if 'origin' in msg or 'host' in msg:
        return 'origin-mismatch'
    if 'loopback' in msg:
        return 'non-loopback'
    if 'session' in msg:
        return 'session-required'
    if 'locked' in msg:
        return 'grant-required'
    if 'code' in msg or 'password' in msg:
        return 'auth-failed'
    return 'refused'


class Terms:
    """Handler's methods for terminal routes (/api/terms*). Handler puts Terms after Pages and before Plans so
    POST /api/terms/* reaches Terms before Plans' unknown-POST 403 fallback."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/terms' or path.startswith('/api/terms/'):
            return self.terms_get(path)
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/terms' or path.startswith('/api/terms/'):
            return self.terms_post(path)
        return super().do_POST()

    def _term_audit(self, action, by, target='-', **more):
        globals()['audit'](by or '-', action, target or '-', peer=self.client_address[0], **more)

    def _term_read_json(self, limit, action, user, *, allow_empty=False):
        """Read a JSON object body up to limit bytes via Handler.json_body(), auditing any refusal."""
        if allow_empty and self.headers.get('Content-Length', '') in ('', '0'):
            return {}
        body = self.json_body(limit)
        if body is None:
            self._term_audit(action, user, result='refused', reason='bad-body')
        return body

    def term_sessions(self):
        """Active terminal sessions (populated by the PTY/tmux session manager in a later issue)."""
        return []

    def term_targets(self):
        """Available terminal launch targets (populated by typed launchers in later issues)."""
        return []

    def terms_get(self, path):
        """GET /api/terms: behind authed(); returns capability-only {mode, enrolled, unlocked} before unlock, and
        session metadata/targets ONLY when pp_term is valid."""
        g = globals()
        store = g['read_store']()
        user = self.authed(store)
        if not user:
            self._term_audit('term-status', '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals')
        if path != '/api/terms':
            self._term_audit('term-status', user, result='refused', status=404, reason='not-found')
            return self.send_error(404)
        state = term_policy_state(store, read_term_policy())
        grant = term_check_grant(
            self.headers.get('Cookie', ''),
            peer_ip=self.client_address[0],
            host=self.headers.get('Host', ''),
            server_port=self.server.server_address[1],
            origin=self.headers.get('Origin'),
            require_origin=False,
            store=store,
        )
        if grant is None:
            return self.json_reply(200, {'mode': state['mode'], 'enrolled': bool(state['enabled']), 'unlocked': False},
                                   {'Cache-Control': 'no-store'})
        return self.json_reply(200, {
            'mode': state['mode'],
            'enrolled': True,
            'unlocked': True,
            'sessions': self.term_sessions(),
            'targets': self.term_targets(),
            'expiresAt': g['stamp'](grant['idleExp']),
            'maxExpiresAt': g['stamp'](grant['maxExp']),
        }, {'Cache-Control': 'no-store'})

    def terms_post(self, path):
        """POST /api/terms/{unlock,lock,ticket}: requires own_page() and authed(); audits every action and refusal."""
        action = {'/api/terms/unlock': 'term-unlock', '/api/terms/lock': 'term-lock',
                  '/api/terms/ticket': 'term-ticket'}.get(path, 'term-post')
        if not self.own_page():
            self._term_audit(action, '-', result='refused', status=403, reason='own-page')
            return self.send_error(403)
        store = globals()['read_store']()
        user = self.authed(store)
        if not user:
            self._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals')
        if path == '/api/terms/unlock':
            return self.terms_unlock(user)
        if path == '/api/terms/lock':
            return self.terms_lock(user)
        if path == '/api/terms/ticket':
            return self.terms_ticket(user)
        self._term_audit(action, user, result='refused', status=404, reason='not-found')
        return self.send_error(404)

    def terms_unlock(self, user):
        """POST /api/terms/unlock {password?, code?}: validate credentials and issue HttpOnly pp_term cookie."""
        g = globals()
        body = self._term_read_json(g['MAX_LOGIN_BODY'], 'term-unlock', user)
        if body is None:
            return None
        if not (set(body) <= {'password', 'code'} and all(isinstance(body[k], str) for k in body)):
            self._term_audit('term-unlock', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        state = term_policy_state()
        if state['enabled'] and state['mode'] == 'local' and user not in (g['LOCAL'], state['owner']):
            self._term_audit('term-unlock', user, state['owner'], result='refused', status=403, reason='owner-mismatch')
            return self.reply(403, 'only the enrolled terminal owner can unlock terminals')
        try:
            res = term_unlock(
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                origin=self.headers.get('Origin'),
                cookies=self.headers.get('Cookie', ''),
                password=body.get('password'),
                code=body.get('code'),
            )
        except g['Refused'] as e:
            self._term_audit('term-unlock', user, state.get('owner') or '-', result='refused',
                             status=e.code, reason=_term_refusal_reason(e))
            return self.reply(e.code, str(e))
        grant = res['grant']
        self._term_audit('term-unlock', user, grant['user'], result='ok', mode=grant['mode'])
        return self.json_reply(200, {
            'mode': grant['mode'],
            'enrolled': True,
            'unlocked': True,
            'expiresAt': g['stamp'](grant['idleExp']),
            'maxExpiresAt': g['stamp'](grant['maxExp']),
        }, {'Set-Cookie': res['cookie'], 'Cache-Control': 'no-store'})

    def terms_lock(self, user):
        """POST /api/terms/lock: revoke the caller's pp_term grant and tickets, and clear the pp_term cookie."""
        body = self._term_read_json(TERM_LOCK_BODY, 'term-lock', user, allow_empty=True)
        if body is None:
            return None
        if body != {}:
            self._term_audit('term-lock', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        clear_cookie, revoked = _term_revoke_grant_info(self.headers.get('Cookie', ''))
        target = revoked['user'] if revoked else user
        self._term_audit('term-lock', user, target, result='ok', hadGrant=bool(revoked))
        return self.json_reply(200, {'unlocked': False},
                               {'Set-Cookie': clear_cookie, 'Cache-Control': 'no-store'})

    def terms_ticket(self, user):
        """POST /api/terms/ticket {sessionId}: issue a 15-second single-use opaque ticket bound to grant, session,
        origin, and peer IP."""
        g = globals()
        body = self._term_read_json(TERM_TICKET_BODY, 'term-ticket', user)
        if body is None:
            return None
        session_id = body.get('sessionId')
        if set(body) != {'sessionId'} or not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id)):
            self._term_audit('term-ticket', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        try:
            issued = term_issue_ticket(
                self.headers.get('Cookie', ''),
                session_id,
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                origin=self.headers.get('Origin'),
            )
        except g['Refused'] as e:
            self._term_audit('term-ticket', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e))
        self._term_audit('term-ticket', user, issued['user'], result='ok',
                         mode=issued['mode'], sessionId=session_id)
        return self.json_reply(200, {
            'ticket': issued['ticket'],
            'sessionId': issued['sessionId'],
            'expiresIn': issued['expiresIn'],
            'expiresAt': issued['expiresAt'],
        }, {'Cache-Control': 'no-store'})
