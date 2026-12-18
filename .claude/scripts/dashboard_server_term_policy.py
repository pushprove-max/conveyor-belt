# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_term_grants.py and before
# dashboard_server_term.py, not a module of its own: terminal policy storage (private 0600 dashboard-term.json beside
# AUTH, defaulting to loopback-only local when absent and failing closed to off on symlink/non-regular/unreadable or
# malformed files), origin/loopback validation, MFA-aware owner pinning, and CLI/HTTP admin enrollment. Never reads
# terminal enablement from host config.
import errno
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

from cryptography.fernet import InvalidToken

TERM_POLICY = os.path.join(os.path.dirname(globals()['AUTH']), 'dashboard-term.json')
TERM_MODES = frozenset({'off', 'local', 'admin-mfa'})
TERM_HOSTNAME = re.compile(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$')
TERM_USAGE = 'usage: dashboard_server.py terminals off|local|admin-mfa --owner <admin> [--origin <https-url>]'

# Returned by read_term_policy() only when dashboard-term.json is absent (ENOENT), distinguishing the out-of-the-box
# loopback-only local default from an explicit malformed {"mode": "local"} file on disk.
TERM_DEFAULT_POLICY = {'mode': 'local'}

# Cached policy file: ((mtime_ns, size, ino), dict). Cleared on absent file, OSError, or symlink/non-regular file so a
# later creation or repair is never masked by a stale entry.
TERM_POLICY_CACHE = [None, None]
TERM_POLICY_LOCK = threading.Lock()


def _load_term_policy_strict():
    """Read dashboard-term.json with O_NOFOLLOW; raise OSError if unreadable or absent, return {'mode': 'off'} if
    non-regular or malformed JSON."""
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
    """The terminal policy, parsed again only when dashboard-term.json changed. Returns TERM_DEFAULT_POLICY (local,
    loopback-only) when absent (ENOENT), and fails closed to {'mode': 'off'} when symlinked, non-regular, unreadable
    (non-ENOENT), or malformed."""
    path = globals()['TERM_POLICY']
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode):
            with TERM_POLICY_LOCK:
                TERM_POLICY_CACHE[:] = [None, None]
            return {'mode': 'off'}
        key = (st.st_mtime_ns, st.st_size, st.st_ino)
    except OSError as e:
        with TERM_POLICY_LOCK:
            TERM_POLICY_CACHE[:] = [None, None]
        return TERM_DEFAULT_POLICY if e.errno == errno.ENOENT else {'mode': 'off'}
    with TERM_POLICY_LOCK:
        if TERM_POLICY_CACHE[0] != key:
            try:
                TERM_POLICY_CACHE[:] = [key, _load_term_policy_strict()]
            except OSError as e:
                TERM_POLICY_CACHE[:] = [None, None]
                return TERM_DEFAULT_POLICY if e.errno == errno.ENOENT else {'mode': 'off'}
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


def _term_eligible_local_admins(store):
    """Return (name, user_dict) admins with a usable password and valid integer epoch."""
    g = globals()
    st = g['read_store']() if store is None else store
    return [
        (name, u) for name, u in g['users_of'](st).items()
        if u.get('role') == 'admin' and g['user_has_password'](u)
        and isinstance(u.get('epoch'), int) and not isinstance(u.get('epoch'), bool)
    ]


def _term_default_local_state(store):
    """Effective state when dashboard-term.json is absent: loopback-only local mode pinned to the sole admin with a
    usable password and valid integer epoch. Fails closed when zero or multiple eligible admins exist."""
    eligible = _term_eligible_local_admins(store)
    if len(eligible) != 1:
        return _term_inactive('owner-missing' if not eligible else 'owner-ambiguous', configured='local')
    owner, u = eligible[0]
    return {
        'enabled': True,
        'mode': 'local',
        'configuredMode': 'local',
        'default': True,
        'owner': owner,
        'origin': None,
        'epoch': u['epoch'],
        'mfaDigest': term_mfa_digest(u),
        'mfaRequired': term_user_has_mfa(u),
        'enrolledAt': None,
        'reason': None,
    }


def term_policy_state(store=None, policy=None):
    """Evaluate effective terminal policy against the live auth store. Uses the loopback-only local default when
    dashboard-term.json is absent (TERM_DEFAULT_POLICY), and fails closed to mode='off' whenever the policy is off,
    malformed, or any pinned owner invariant (admin role, password, epoch, mfaDigest, MFA requirement, origin) no
    longer matches."""
    g = globals()
    pol = read_term_policy() if policy is None else policy
    if pol is TERM_DEFAULT_POLICY:
        return _term_default_local_state(store)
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


def _term_write_policy(mode, owner=None, u=None, epoch=None, norm_origin=None, now=None):
    """Build and atomically persist dashboard-term.json (0600, O_NOFOLLOW, flock) and clear TERM_POLICY_CACHE."""
    g = globals()
    if mode == 'off':
        pol = {'mode': 'off', 'updatedAt': g['stamp'](now)}
    else:
        pol = {
            'mode': mode,
            'owner': owner,
            'epoch': epoch,
            'mfaDigest': term_mfa_digest(u),
            'origin': norm_origin,
            'enrolledAt': g['stamp'](now),
        }
    write_term_policy(pol)
    return pol


def enroll_terminals(mode, owner=None, origin=None, now=None):
    """CLI terminal enrollment: validates admin owner, credentials, MFA state, and origin, then writes
    dashboard-term.json atomically with mode 0600 and audits the action."""
    g = globals()
    Refused = g['Refused']
    if mode not in TERM_MODES:
        raise Refused(TERM_USAGE)
    if mode == 'off':
        if owner is not None or origin is not None:
            raise Refused('terminals off takes no --owner or --origin')
        pol = _term_write_policy('off', now=now)
        g['audit']('cli', 'terminals', '-', mode='off')
        return pol
    u, epoch = _term_check_enroll_owner(mode, owner)
    ok_origin, norm_origin, err = _term_validate_mode_origin(mode, origin, require_exact=False)
    if not ok_origin:
        raise Refused(err)
    pol = _term_write_policy(mode, owner=owner, u=u, epoch=epoch, norm_origin=norm_origin, now=now)
    g['audit']('cli', 'terminals', owner, mode=mode, **({'origin': norm_origin} if norm_origin else {}))
    return pol


def _term_policy_local_owner(owner, sess_user, store, cur_pol):
    """Resolve the owner for HTTP local policy enrollment, preserving named or existing local owner pinning."""
    g = globals()
    if owner is not None:
        return owner
    if sess_user is not None:
        return sess_user
    eligible = _term_eligible_local_admins(store)
    prev_owner = (
        cur_pol.get('owner')
        if (cur_pol is not TERM_DEFAULT_POLICY and isinstance(cur_pol, dict) and cur_pol.get('mode') == 'local')
        else None
    )
    if isinstance(prev_owner, str) and any(name == prev_owner for name, _ in eligible):
        return prev_owner
    if len(eligible) == 1:
        return eligible[0][0]
    if not eligible:
        raise g['_term_refuse']('no eligible admin account found for local terminals', 409, 'owner-missing')
    raise g['_term_refuse']('multiple admins exist: specify owner for local terminals', 409, 'owner-ambiguous')


def _term_policy_changed(prev_pol, pol):
    if pol['mode'] == 'off' or not isinstance(prev_pol, dict):
        return True
    return any(prev_pol.get(k) != pol.get(k) for k in ('mode', 'owner', 'origin', 'epoch', 'mfaDigest'))


def _term_check_policy_caller(mode, jar, store, is_loopback, is_this_device, cur_pol, now):
    """Enforce live named admin session rules for HTTP policy changes; returns sess_user or None (for LOCAL)."""
    g = globals()
    refuse = g['_term_refuse']
    sess_user, sess_u = g['_term_live_caller_session'](jar, store, now)
    if sess_user is not None:
        if sess_u is None or sess_u.get('role') != 'admin':
            raise refuse('admin access is required to change terminal policy', 403, 'admin-required')
        return sess_user
    if mode == 'admin-mfa' or not is_loopback or not is_this_device:
        raise refuse('live named admin session required to change terminal policy', 401, 'session-required')
    if isinstance(cur_pol, dict) and cur_pol.get('mode') == 'admin-mfa':
        raise refuse('live named admin session required to change terminal policy', 401, 'session-required')
    return None


def term_set_policy(mode, *, cookies='', peer_ip=None, host=None, server_port=None, is_this_device=False,
                    owner=None, origin=None, code=None, store=None, now=None):
    """Update dashboard-term.json atomically over HTTP under LOGIN: enforces live admin session (never trusting
    pp_device alone for admin-mfa, remote updates, or downgrading admin-mfa), loopback rules for local, exact HTTPS
    origin + fresh MFA code verified under the store lock for admin-mfa, and revokes active grants/tickets on disable
    or policy change."""
    g = globals()
    refuse = g['_term_refuse']
    with g['LOGIN']:
        t = time.time() if now is None else now
        st = g['read_store']() if store is None else store
        jar = g['_term_cookie_jar'](cookies)
        is_loopback = term_is_loopback(peer_ip, host, server_port)
        cur_pol = read_term_policy()
        prev_mode = cur_pol.get('mode', 'off') if isinstance(cur_pol, dict) else 'off'
        sess_user = _term_check_policy_caller(mode, jar, st, is_loopback, is_this_device, cur_pol, t)
        if mode == 'off':
            pol = _term_write_policy('off', now=t)
            revoked = True
            g['_term_revoke_all_locked']()
            return {'policy': pol, 'prevMode': prev_mode, 'revoked': revoked, 'actor': sess_user}
        if mode == 'local' and not is_loopback:
            raise refuse('local terminal policy requires a loopback connection', 403, 'non-loopback')
        ok_origin, norm_origin, err = _term_validate_mode_origin(mode, origin, require_exact=True)
        if not ok_origin:
            raise refuse(err, 400, 'invalid-origin')
        if mode == 'admin-mfa':
            target_owner = sess_user if owner is None else owner
            if target_owner != sess_user:
                raise refuse('owner must match the signed-in admin for admin-mfa', 403, 'owner-mismatch')
            u, epoch = _term_check_enroll_owner('admin-mfa', target_owner)
            if t < g['LOCKED'][0]:
                raise refuse('too many failed logins: try again in 15 minutes', 429, 'rate-limited')
            pin_state = {'owner': target_owner, 'epoch': epoch, 'mfaDigest': term_mfa_digest(u)}
            g['_term_require_mfa_code'](pin_state, code, t)
            g['FAILS'].clear()
        else:
            target_owner = _term_policy_local_owner(owner, sess_user, st, cur_pol)
            u, epoch = _term_check_enroll_owner('local', target_owner)
        pol = _term_write_policy(mode, owner=target_owner, u=u, epoch=epoch, norm_origin=norm_origin, now=t)
        revoked = _term_policy_changed(cur_pol, pol)
        if revoked:
            g['_term_revoke_all_locked']()
        return {'policy': pol, 'prevMode': prev_mode, 'revoked': revoked, 'actor': sess_user}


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
