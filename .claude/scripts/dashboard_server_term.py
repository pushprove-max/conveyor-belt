# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_term_grants.py and before
# dashboard_server_handler.py, not a module of its own: CLI-only terminal policy enrollment in private 0600 storage
# (dashboard-term.json beside AUTH), owner credential and MFA-aware pinning, lazy wsproto import, local tmux session
# lifecycle (via dashboard_term_service.sh term_tmux()), and the Terms HTTP mixin (/api/terms*, /ws/term*). Never reads
# terminal enablement from host config and accepts no HTTP policy changes.
import fcntl
import hashlib
import hmac
import importlib
import ipaddress
import json
import os
import re
import secrets
import stat
import subprocess
import sys
import threading
import time
import urllib.parse

from cryptography.fernet import InvalidToken

TERM_POLICY = os.path.join(os.path.dirname(globals()['AUTH']), 'dashboard-term.json')
TERM_LOCK_BODY = 256      # POST /api/terms/lock: empty or {}
TERM_TICKET_BODY = 1024   # POST /api/terms/ticket: {sessionId, takeover?}
TERM_CREATE_BODY = 1024   # POST /api/terms: {kind, repo, cli?}
TERM_KILL_BODY = 1024     # POST /api/terms/kill: {sessionId}
TERM_HISTORY_LINES = frozenset({'2000', '10000'})
MAX_TERM_SESSIONS = 8     # hard cap on concurrent tmux sessions on the conveyor-term socket
TERM_TMUX_TIMEOUT = 10    # seconds for a local conveyor-term tmux control command
TERM_MODES = frozenset({'off', 'local', 'admin-mfa'})
TERM_HOSTNAME = re.compile(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$')
TERM_SESSION_ID = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')
TERM_USAGE = 'usage: dashboard_server.py terminals off|local|admin-mfa --owner <admin> [--origin <https-url>]'
TERM_SERVICE_SCRIPT = os.path.join(globals()['HERE'], 'dashboard_term_service.sh')
TERM_TMUX_LIST_FMT = (
    '#{session_name}\t#{session_created}\t#{session_attached}\t'
    '#{@conveyor_kind}\t#{@conveyor_repo}\t#{@conveyor_owner}\t#{@conveyor_label}\t#{@conveyor_cli}'
)

# Cached policy file: ((mtime_ns, size, ino), dict). Cleared on OSError or symlink/non-regular file so a later repair
# is never masked by a stale entry.
TERM_POLICY_CACHE = [None, None]
TERM_POLICY_LOCK = threading.Lock()
# Serializes session cap checks with session creation/kill against the conveyor-term tmux server.
TERM_SESSIONS_LOCK = threading.Lock()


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


def term_wsproto():
    """Import wsproto lazily so an older Board venv missing wsproto still starts and serves ordinary Board pages.
    Returns the wsproto module, or None when wsproto (or h11) is not installed."""
    try:
        importlib.import_module('h11')
        return importlib.import_module('wsproto')
    except ImportError:
        return None


_TERM_TMUX_ABSENT = (
    'tmux socket absent',
    'socket directory is missing',
    'no server running',
    'error connecting to',
    'tmux not found',
    'xdg_runtime_dir is unset',
)
_TERM_TMUX_NOT_FOUND = (
    "can't find session",
    'no such session',
    'session not found',
    'no current target',
)


def _term_tmux_matches(stderr, needles):
    low = (stderr or '').lower()
    return any(n in low for n in needles)


def term_tmux_run(*args, timeout=TERM_TMUX_TIMEOUT):
    """Run a tmux command against the verified conveyor-term socket via dashboard_term_service.sh term_tmux()."""
    g = globals()
    refuse = g['_term_refuse']
    try:
        return g['run_script'](['bash', TERM_SERVICE_SCRIPT, 'tmux', *args], timeout)
    except subprocess.TimeoutExpired:
        raise refuse('conveyor-term tmux did not finish in time', 504, 'service-unavailable') from None
    except OSError as e:
        raise refuse(f'could not run conveyor-term tmux helper: {e}', 503, 'service-unavailable') from None


def _term_parse_session_line(line):
    parts = line.split('\t')
    if len(parts) < 8:
        parts += [''] * (8 - len(parts))
    sid, created_s, attached_s, kind, repo, owner, label, cli = parts[:8]
    if not sid:
        return None
    item = {
        'id': sid,
        'kind': kind or 'external',
        'repo': repo or None,
        'label': label or sid,
        'owner': owner or None,
        'createdAt': globals()['stamp'](int(created_s)) if created_s.isdigit() else None,
        'attached': int(attached_s) if attached_s.isdigit() else 0,
    }
    if cli:
        item['cli'] = cli
    return item


def term_list_sessions(*, require_service=False):
    """List active tmux sessions on the conveyor-term socket via term_tmux() (`tmux -N -S`).
    When require_service is False (GET /api/terms), returns [] only when the conveyor-term service is absent;
    when True (POST /api/terms), fails closed with 503 so MAX_TERM_SESSIONS can never be bypassed.
    Other failures (timeout, helper error, socket checks, tmux errors) raise Refused in both modes."""
    refuse = globals()['_term_refuse']
    run = term_tmux_run('list-sessions', '-F', TERM_TMUX_LIST_FMT)
    if run.returncode != 0:
        if run.returncode == 1 and 'no sessions' in (run.stderr or '').lower():
            return []
        if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
            if not require_service:
                return []
            raise refuse('conveyor-term service is not running: run /conveyor-belt:setup', 503, 'service-unavailable')
        print(f'dashboard: term_list_sessions failed: {(run.stderr or "").strip()}', file=sys.stderr, flush=True)
        raise refuse('could not list terminal sessions', 502, 'tmux-failed')
    sessions = []
    for line in run.stdout.splitlines():
        item = _term_parse_session_line(line)
        if item is not None:
            sessions.append(item)
    return sessions


def term_local_targets():
    """Validated local shell launch targets from the host file reader (only repos with a local checkout directory)."""
    try:
        _, _, _, records = globals()['conveyor_host']()
    except ValueError:
        return []
    out = []
    for repo, main in sorted(records.items()):
        if isinstance(main, str) and os.path.isabs(main) and not globals()['CONTROL_CHAR'].search(main) and os.path.isdir(main):
            out.append({'kind': 'shell-local', 'repo': repo, 'label': f'{repo} shell'})
    return out


def _term_create_session(*, kind, repo, label, owner, cwd, command=None, extra_options=(), before_create=None,
                         extra_fields=None):
    """Under TERM_SESSIONS_LOCK: enforce MAX_TERM_SESSIONS, allocate a unique ct-<hex> id, optionally inspect existing
    sessions via before_create(existing), spawn a detached tmux session with optional command and @conveyor_* options,
    map tmux errors, and return the session dict."""
    g = globals()
    refuse = g['_term_refuse']
    with TERM_SESSIONS_LOCK:
        existing = term_list_sessions(require_service=True)
        if len(existing) >= MAX_TERM_SESSIONS:
            raise refuse(f'maximum of {MAX_TERM_SESSIONS} terminal sessions reached: end a session first',
                         409, 'session-limit')
        extra = dict(extra_fields or {})
        if before_create is not None:
            extra.update(before_create(existing) or {})
        existing_ids = {s['id'] for s in existing}
        sid = f'ct-{secrets.token_hex(6)}'
        while sid in existing_ids:
            sid = f'ct-{secrets.token_hex(6)}'
        args = ['new-session', '-d', '-P', '-F', '#{session_created}', '-s', sid, '-c', cwd]
        if command is not None:
            args.append(command)
        args.extend([
            ';', 'set-option', '-t', f'={sid}:', '@conveyor_kind', kind,
            ';', 'set-option', '-t', f'={sid}:', '@conveyor_repo', repo,
            ';', 'set-option', '-t', f'={sid}:', '@conveyor_owner', owner,
            ';', 'set-option', '-t', f'={sid}:', '@conveyor_label', label,
        ])
        for opt_name, opt_val in extra_options:
            args.extend([';', 'set-option', '-t', f'={sid}:', opt_name, opt_val])
        run = term_tmux_run(*args)
    if run.returncode != 0:
        if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
            raise refuse('conveyor-term service is not running: run /conveyor-belt:setup', 503, 'service-unavailable')
        raise refuse('could not create terminal session', 502, 'tmux-failed')
    created_s = (run.stdout.strip().splitlines() or [''])[-1].strip()
    created_at = g['stamp'](int(created_s)) if created_s.isdigit() else g['stamp'](time.time())
    session = {
        'id': sid,
        'kind': kind,
        'repo': repo,
        'label': label,
        'owner': owner,
        'createdAt': created_at,
        'attached': 0,
    }
    session.update(extra)
    return session


def term_create_local_shell(repo, owner):
    """Validate repo from conveyor/host.json, enforce MAX_TERM_SESSIONS = 8 under TERM_SESSIONS_LOCK, and create a
    detached shell-local tmux session via term_tmux() (`tmux -N -S`)."""
    g = globals()
    refuse = g['_term_refuse']
    try:
        _, _, _, records = g['conveyor_host']()
    except ValueError as e:
        raise refuse(str(e), 503, 'invalid-repo') from None
    cwd = records.get(repo)
    if cwd is None:
        raise refuse(f'conveyor/host.json has no record {repo}; nothing changed', 409, 'invalid-repo')
    if not (isinstance(cwd, str) and os.path.isabs(cwd) and not g['CONTROL_CHAR'].search(cwd) and os.path.isdir(cwd)):
        raise refuse(f'local checkout for {repo} does not exist on this machine', 409, 'invalid-repo')
    return _term_create_session(kind='shell-local', repo=repo, label=f'{repo} shell', owner=owner, cwd=cwd)


def term_kill_session(session_id):
    """End a tmux session on the conveyor-term socket via term_tmux() (`tmux -N -S`) and drop its tickets."""
    g = globals()
    refuse = g['_term_refuse']
    if not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id)):
        raise refuse('invalid terminal session id', 400, 'bad-body')
    with TERM_SESSIONS_LOCK:
        run = term_tmux_run('kill-session', '-t', f'={session_id}')
    _term_check_tmux_rc(run, session_id, 'could not end terminal session')
    g['_term_drop_tickets_for_session'](session_id)
    g['_term_clear_pending_writer'](session_id)
    return {'killed': True, 'sessionId': session_id}


def _term_history_session_id(path):
    """Extract <id> from /api/terms/<id>/history (single segment), or return None for other paths."""
    prefix, suffix = '/api/terms/', '/history'
    if not (path.startswith(prefix) and path.endswith(suffix)):
        return None
    session_id = path[len(prefix):-len(suffix)]
    return session_id if (session_id and '/' not in session_id) else None


def _term_parse_history_lines(query):
    """Strict allowlist parser for GET /api/terms/<id>/history query string (?lines=2000|10000).
    Empty query defaults to 2000; any other key, duplicate, empty value, or size returns None."""
    if not query:
        return 2000
    q = urllib.parse.parse_qs(query, keep_blank_values=True)
    if set(q) != {'lines'} or len(q['lines']) != 1 or q['lines'][0] not in TERM_HISTORY_LINES:
        return None
    return int(q['lines'][0])


def _term_check_tmux_rc(run, session_id, fallback_msg):
    """Raise the mapped Refused error when a session-targeted term_tmux_run() command fails."""
    if run.returncode == 0:
        return
    refuse = globals()['_term_refuse']
    if _term_tmux_matches(run.stderr, _TERM_TMUX_ABSENT):
        raise refuse('conveyor-term service is not running: run /conveyor-belt:setup', 503, 'service-unavailable')
    if _term_tmux_matches(run.stderr, _TERM_TMUX_NOT_FOUND):
        raise refuse(f'terminal session not found: {session_id}', 404, 'not-found')
    raise refuse(fallback_msg, 502, 'tmux-failed')


def term_capture_history(session_id, line_count):
    """Query #{history_size} and #{alternate_on} and capture plain-text scrollback (omitting -e) via term_tmux().
    Caller validates session_id and line_count."""
    refuse = globals()['_term_refuse']
    target = f'={session_id}:'
    meta = term_tmux_run(
        'has-session', '-t', f'={session_id}', ';',
        'display-message', '-p', '-t', target, '#{history_size}\t#{alternate_on}',
    )
    _term_check_tmux_rc(meta, session_id, 'could not read terminal history metadata')
    parts = meta.stdout.strip().split('\t')
    if len(parts) != 2 or not parts[0].isdigit() or parts[1] not in ('0', '1'):
        raise refuse('unexpected terminal history metadata', 502, 'tmux-failed')
    history_size, alternate_on = int(parts[0]), parts[1] == '1'
    if history_size == 0:
        return {'lines': [], 'historySize': 0, 'alternateOn': alternate_on}
    cap = term_tmux_run('capture-pane', '-p', '-S', f'-{line_count}', '-E', '-1', '-t', target)
    _term_check_tmux_rc(cap, session_id, 'could not capture terminal history')
    lines = cap.stdout.removesuffix('\n').split('\n') if cap.stdout else []
    return {'lines': lines, 'historySize': history_size, 'alternateOn': alternate_on}


def _term_refusal_reason(err):
    """Return a Refused error's fixed audit reason code (never matching client input in message text)."""
    return getattr(err, 'reason', None) or 'refused'


class Terms:
    """Handler's methods for terminal routes (/api/terms*, /ws/term*). Handler puts Terms after Pages and before
    Plans so POST /api/terms* reaches Terms before Plans' unknown-POST 403 fallback."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/terms' or path.startswith('/api/terms/'):
            return self.terms_get(path)
        if path == '/ws/term' or path.startswith('/ws/term/'):
            return self.terms_ws(path)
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
        """Active terminal sessions on the conveyor-term tmux socket."""
        return term_list_sessions(require_service=False)

    def term_targets(self):
        """Available terminal launch targets (local shell repos from the host file reader)."""
        return term_local_targets()

    def terms_ws(self, path):
        """GET /ws/term/<id>: lazily imports wsproto so older venvs still start and serve ordinary Board routes,
        returning 503 only on terminal WebSocket upgrades when wsproto is missing."""
        g = globals()
        store = g['read_store']()
        user = self.authed(store)
        if not user:
            self._term_audit('term-ws', '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals')
        if not self.own_origin():
            self._term_audit('term-ws', user, result='refused', status=403, reason='own-origin')
            return self.send_error(403)
        wsproto_mod = term_wsproto()
        if wsproto_mod is None:
            self._term_audit('term-ws', user, result='refused', status=503, reason='wsproto-missing')
            return self.reply(503, 'terminal WebSockets require wsproto: run /conveyor-belt:setup',
                              {'Cache-Control': 'no-store'})
        return g['term_ws_serve'](self, path, user, store, wsproto_mod)

    def terms_get(self, path):
        """GET /api/terms and GET /api/terms/<id>/history: behind authed(); /api/terms returns capability-only before
        unlock, while /api/terms/<id>/history strictly requires pp_term."""
        g = globals()
        history_sid = _term_history_session_id(path)
        action = 'term-history' if history_sid is not None else 'term-status'
        store = g['read_store']()
        user = self.authed(store)
        if not user:
            self._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals', {'Cache-Control': 'no-store'})
        if history_sid is not None:
            return self.terms_history(user, store, history_sid)
        if path != '/api/terms':
            self._term_audit('term-status', user, result='refused', status=404, reason='not-found')
            return self.send_error(404)
        state = term_policy_state(store, read_term_policy())
        grant = g['term_check_grant'](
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
        try:
            sessions = self.term_sessions()
        except g['Refused'] as e:
            self._term_audit('term-status', user, result='refused', status=e.code,
                             reason=_term_refusal_reason(e))
            return self.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return self.json_reply(200, {
            'mode': state['mode'],
            'enrolled': True,
            'unlocked': True,
            'sessions': sessions,
            'targets': self.term_targets(),
            **g['term_foreman_status_fields'](sessions),
            'expiresAt': g['stamp'](grant['idleExp']),
            'maxExpiresAt': g['stamp'](grant['maxExp']),
        }, {'Cache-Control': 'no-store'})

    def terms_history(self, user, store, session_id):
        """GET /api/terms/<id>/history?lines=2000|10000: read-only plain-text tmux scrollback behind pp_term."""
        g = globals()
        grant = g['term_check_grant'](
            self.headers.get('Cookie', ''),
            peer_ip=self.client_address[0],
            host=self.headers.get('Host', ''),
            server_port=self.server.server_address[1],
            origin=self.headers.get('Origin'),
            require_origin=False,
            store=store,
        )
        if grant is None:
            self._term_audit('term-history', user, result='refused', status=403, reason='grant-required')
            return self.reply(403, 'terminal access is locked: unlock terminals first', {'Cache-Control': 'no-store'})
        if not TERM_SESSION_ID.fullmatch(session_id):
            self._term_audit('term-history', user, result='refused', status=400, reason='bad-body')
            return self.reply(400, 'invalid terminal session id', {'Cache-Control': 'no-store'})
        line_count = _term_parse_history_lines(urllib.parse.urlsplit(self.path).query)
        if line_count is None:
            self._term_audit('term-history', user, result='refused', status=400, reason='bad-body',
                             sessionId=session_id)
            return self.reply(400, 'lines must be 2000 or 10000', {'Cache-Control': 'no-store'})
        try:
            res = term_capture_history(session_id, line_count)
        except g['Refused'] as e:
            self._term_audit('term-history', user, grant['user'], result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        self._term_audit('term-history', user, grant['user'], result='ok', mode=grant['mode'],
                         sessionId=session_id, lines=len(res['lines']), historySize=res['historySize'],
                         alternateOn=res['alternateOn'])
        return self.json_reply(200, res, {'Cache-Control': 'no-store'})

    def terms_post(self, path):
        """POST /api/terms[/{kill,unlock,lock,ticket}]: requires own_page() and authed(); audits every action and
        refusal."""
        action = {
            '/api/terms': 'term-create',
            '/api/terms/kill': 'term-kill',
            '/api/terms/unlock': 'term-unlock',
            '/api/terms/lock': 'term-lock',
            '/api/terms/ticket': 'term-ticket',
        }.get(path, 'term-post')
        if not self.own_page():
            self._term_audit(action, '-', result='refused', status=403, reason='own-page')
            return self.send_error(403)
        store = globals()['read_store']()
        user = self.authed(store)
        if not user:
            self._term_audit(action, '-', result='refused', status=401, reason='unauthenticated')
            return self.reply(401, 'log in to use terminals')
        if path == '/api/terms':
            return self.terms_create(user, store)
        if path == '/api/terms/kill':
            return self.terms_kill(user, store)
        if path == '/api/terms/unlock':
            return self.terms_unlock(user)
        if path == '/api/terms/lock':
            return self.terms_lock(user)
        if path == '/api/terms/ticket':
            return self.terms_ticket(user)
        self._term_audit(action, user, result='refused', status=404, reason='not-found')
        return self.send_error(404)

    def terms_create(self, user, store):
        """POST /api/terms {kind: 'shell-local', repo}, {kind: 'foreman', repo, cli}, or {kind: 'lane-fast', repo, cli}."""
        g = globals()
        body = self._term_read_json(TERM_CREATE_BODY, 'term-create', user)
        if body is None:
            return None
        kind, repo, cli = body.get('kind'), body.get('repo'), body.get('cli')
        repo_ok = isinstance(repo, str) and bool(g['REPO'].fullmatch(repo))
        shell_ok = kind == 'shell-local' and set(body) == {'kind', 'repo'} and repo_ok
        foreman_ok = (kind == 'foreman' and set(body) == {'kind', 'repo', 'cli'} and repo_ok
                      and isinstance(cli, str) and cli in g['TERM_FOREMAN_CLIS'])
        lane_fast_ok = (kind == 'lane-fast' and set(body) == {'kind', 'repo', 'cli'} and repo_ok
                        and isinstance(cli, str) and cli in g['TERM_LANE_FAST_CLIS'])
        if not (shell_ok or foreman_ok or lane_fast_ok):
            self._term_audit('term-create', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        more = {'cli': cli} if kind in ('foreman', 'lane-fast') else {}
        try:
            _, grant = g['term_require_grant'](
                self.headers.get('Cookie', ''),
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                origin=self.headers.get('Origin'),
                store=store,
            )
            if kind == 'foreman':
                session = g['term_create_foreman'](repo, cli, grant['user'])
            elif kind == 'lane-fast':
                session = g['term_create_lane_fast'](repo, cli, grant['user'])
            else:
                session = term_create_local_shell(repo, grant['user'])
        except g['Refused'] as e:
            self._term_audit('term-create', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), kind=kind, repo=repo, **more)
            return self.reply(e.code, str(e))
        self._term_audit('term-create', user, grant['user'], result='ok', mode=grant['mode'],
                         kind=kind, repo=session['repo'], sessionId=session['id'], **more)
        return self.json_reply(201, session, {'Cache-Control': 'no-store'})

    def terms_kill(self, user, store):
        """POST /api/terms/kill {sessionId}: end a tmux session on conveyor-term via term_tmux()."""
        g = globals()
        body = self._term_read_json(TERM_KILL_BODY, 'term-kill', user)
        if body is None:
            return None
        session_id = body.get('sessionId')
        if set(body) != {'sessionId'} or not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id)):
            self._term_audit('term-kill', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        try:
            _, grant = g['term_require_grant'](
                self.headers.get('Cookie', ''),
                peer_ip=self.client_address[0],
                host=self.headers.get('Host', ''),
                server_port=self.server.server_address[1],
                origin=self.headers.get('Origin'),
                store=store,
            )
            res = term_kill_session(session_id)
        except g['Refused'] as e:
            self._term_audit('term-kill', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e))
        self._term_audit('term-kill', user, grant['user'], result='ok', mode=grant['mode'], sessionId=session_id)
        return self.json_reply(200, res, {'Cache-Control': 'no-store'})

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
            res = g['term_unlock'](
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
        clear_cookie, revoked = globals()['_term_revoke_grant_info'](self.headers.get('Cookie', ''))
        target = revoked['user'] if revoked else user
        self._term_audit('term-lock', user, target, result='ok', hadGrant=bool(revoked))
        return self.json_reply(200, {'unlocked': False},
                               {'Set-Cookie': clear_cookie, 'Cache-Control': 'no-store'})

    def terms_ticket(self, user):
        """POST /api/terms/ticket {sessionId, takeover?}: issue a 15-second single-use opaque ticket bound to grant,
        session, origin, and peer IP. Refuses a second writer with 409 already_attached unless takeover is true."""
        g = globals()
        body = self._term_read_json(TERM_TICKET_BODY, 'term-ticket', user)
        if body is None:
            return None
        session_id = body.get('sessionId')
        takeover = body.get('takeover', False)
        if (not ({'sessionId'} <= set(body) <= {'sessionId', 'takeover'})
                or not (isinstance(session_id, str) and TERM_SESSION_ID.fullmatch(session_id))
                or not isinstance(takeover, bool)):
            self._term_audit('term-ticket', user, result='refused', status=400, reason='bad-body')
            return self.send_error(400)
        req_kw = {
            'peer_ip': self.client_address[0],
            'host': self.headers.get('Host', ''),
            'server_port': self.server.server_address[1],
            'origin': self.headers.get('Origin'),
        }
        cookies = self.headers.get('Cookie', '')
        try:
            g['term_require_grant'](cookies, **req_kw)
        except g['Refused'] as e:
            self._term_audit('term-ticket', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e))
        if not takeover:
            owner = g['_term_active_writer'](session_id)
            if owner is not None:
                self._term_audit('term-ticket', user, owner, result='refused', status=409,
                                 reason='already_attached', sessionId=session_id)
                return self.json_reply(409, {'code': 'already_attached', 'owner': owner},
                                       {'Cache-Control': 'no-store'})
        try:
            issued = g['term_issue_ticket'](cookies, session_id, takeover=takeover, **req_kw)
        except g['Refused'] as e:
            self._term_audit('term-ticket', user, '-', result='refused', status=e.code,
                             reason=_term_refusal_reason(e), sessionId=session_id)
            return self.reply(e.code, str(e))
        if takeover:
            prior_owner = g['_term_request_takeover'](session_id, issued['user'], issued['ticketKey'])
            if prior_owner is not None:
                self._term_audit('term-takeover', user, issued['user'], result='ok',
                                 mode=issued['mode'], sessionId=session_id, priorOwner=prior_owner)
        more = {'takeover': True} if takeover else {}
        self._term_audit('term-ticket', user, issued['user'], result='ok',
                         mode=issued['mode'], sessionId=session_id, **more)
        return self.json_reply(200, {
            'ticket': issued['ticket'],
            'sessionId': issued['sessionId'],
            'expiresIn': issued['expiresIn'],
            'expiresAt': issued['expiresAt'],
        }, {'Cache-Control': 'no-store'})
