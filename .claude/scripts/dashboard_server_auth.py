# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the login store, trusted devices, passwords and MFA, user actions, cookies,
# certificate, command line actions and sessions.
import collections
import datetime
import fcntl
import getpass
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import socket
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse

import dashboard_server_base as _base
import pyotp
from cryptography.fernet import Fernet
from dashboard_server_base import (
    AUDIT,
    AUTH,
    CERT,
    DEVICE_TTL,
    DEVICE_USED_EVERY,
    KEY,
    LOCAL,
    MAX_LOGIN_BODY,
    MFA_ISSUER,
    MFA_KEY,
    NO_LOGIN_HERE,
    RECOVERY_CODES,
    ROLES,
    SESSION_TTL,
    SESSIONS,
    SETUP_TTL,
    TLS,
    USER,
)
from dashboard_term_state import term_stamp as _term_stamp
from dashboard_term_state import term_stamp_time as _term_stamp_time


def sha(token):
    return hashlib.sha256(token.encode()).hexdigest()


def load_store():
    """The store as the file holds it now, a new dict each call; OSError when the file cannot be read or is not a
    JSON object."""
    return _base.load_auth_store(AUTH)


def parse_store():
    """load_store, with {} for a store with no file yet. A file that is there but cannot be read or is not a JSON
    object raises OSError: the caller, change_store, writes what this returns, and an empty store would erase every
    user and setting."""
    try:
        return load_store()
    except FileNotFoundError:
        return {}


# The store as last parsed, kept in memory: ((mtime_ns, size, ino) of the file, the store). change_store writes a new
# file and renames it over the old one, so each change has a new inode and is parsed again on the next read. A read
# that fails is never kept: a mode change leaves the key as it was, and the next request must try the file again.
STORE = [None, None]
STORE_LOCK = threading.Lock()


def read_store():
    """The store, parsed again only when its file changed. The one dict is shared by every request: read it, never
    change it (change_store parses its own copy). A missing file reads as {}; a file that cannot be read or parsed
    reads with no users and noLoginHere off."""
    try:
        st = os.stat(AUTH)
        key = (st.st_mtime_ns, st.st_size, st.st_ino)
    except FileNotFoundError:
        with STORE_LOCK:
            STORE[:] = [None, None]
        return {}
    except OSError:
        with STORE_LOCK:
            STORE[:] = [None, None]
        return {NO_LOGIN_HERE: False}
    with STORE_LOCK:
        if STORE[0] != key:
            try:
                STORE[:] = [key, load_store()]
            except FileNotFoundError:
                STORE[:] = [None, None]
                return {}
            except OSError:
                STORE[:] = [None, None]
                return {NO_LOGIN_HERE: False}
        return STORE[1]


# Returned by a change_store() callback to leave the store file untouched on disk (None still persists mutations).
STORE_UNCHANGED = object()


def change_store(fn):
    """Every read-modify-write of the store, here and in the CLI, runs under one flock and is written temp-then-rename,
    mode 0600; returns what fn(store) returns, and skips the rewrite when fn(store) returns STORE_UNCHANGED. OSError,
    with the file unchanged, when the store cannot be read or written."""
    os.makedirs(os.path.dirname(AUTH), mode=0o700, exist_ok=True)
    with os.fdopen(os.open(AUTH + '.lock', os.O_CREAT | os.O_RDWR, 0o600)) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        store = parse_store()
        if not isinstance(store.get('users'), dict):
            store['users'] = {}
        if not isinstance(store.get('setups'), dict):
            store['setups'] = {}
        out = fn(store)
        if out is STORE_UNCHANGED:
            return out
        tmp = '%s.%d.tmp' % (AUTH, os.getpid())
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w') as f:
            json.dump(store, f)
        os.replace(tmp, AUTH)
    import dashboard_server_remote_pair as _remote_pair
    _remote_pair.prune_invalid_pairings(store)
    return out


def stamp_time(text):
    """The seconds of a stamp(), or None for anything else."""
    return _term_stamp_time(text)


def device_ok(device, now):
    """A trusted device is good for DEVICE_TTL from its creation, however long its cookie is kept (R04)."""
    made = stamp_time(device.get('created'))
    return made is not None and now < made + DEVICE_TTL


def device_used(name, device, now):
    """Records now as the last use of name's trusted device, unless one was recorded under DEVICE_USED_EVERY ago."""
    def touch(store):
        d = devices_of(users_of(store).get(name, {})).get(device)
        if isinstance(d, dict) and now - (stamp_time(d.get('used')) or 0) >= DEVICE_USED_EVERY:
            d['used'] = stamp(now)
            return None
        return STORE_UNCHANGED
    change_store(touch)


def users_of(store):
    """{name: user} of the store, users of another shape left out."""
    users = store.get('users')
    return {k: v for k, v in users.items() if isinstance(v, dict)} if isinstance(users, dict) else {}


def devices_of(user):
    d = user.get('devices')
    return d if isinstance(d, dict) else {}


def stamp(t=None):
    return _term_stamp(t)


def password_ok(store, user, password):
    """Always one scrypt, so a wrong user (or one with no password yet) costs what a wrong password does."""
    u = users_of(store).get(user) or {}
    try:
        salt, want = bytes.fromhex(u['salt']), bytes.fromhex(u['hash'])
        params = {k: u[k] for k in _base.SCRYPT}
        known = True
    except (KeyError, ValueError, TypeError):
        salt, want, params, known = b'\0' * 16, b'\0' * 32, _base.SCRYPT, False
    try:
        got = hashlib.scrypt(password.encode(), salt=salt, dklen=len(want), **params)
    except (ValueError, TypeError):
        return False
    return hmac.compare_digest(got, want) and known


# Validated (hash, salt, typed scrypt params) tuples, bounded with LRU eviction so repeated user_has_password() calls
# under LOGIN (term_check_grant / term_policy_state) skip hashlib.scrypt() on unchanged records. Only True results are
# stored; invalid records fail fast in OpenSSL and are never cached.
_PASSWORD_VALID_CACHE = collections.OrderedDict()
_PASSWORD_VALID_LOCK = threading.Lock()
_PASSWORD_VALID_MAX = 128


def user_has_password(user):
    """Whether user has a usable scrypt password hash: the parse and scrypt password_ok runs, so a user it rejects
    whatever the password is has no password at all. Validated (hash, salt, params) tuples are cached so repeated
    checks avoid re-running scrypt."""
    if not isinstance(user, dict):
        return False
    try:
        want = bytes.fromhex(user['hash'])
        salt = bytes.fromhex(user['salt'])
        params = {k: user[k] for k in _base.SCRYPT}
        key = (want, salt, tuple((k, type(v), v) for k, v in params.items()))
    except (KeyError, ValueError, TypeError):
        return False
    try:
        with _PASSWORD_VALID_LOCK:
            if key in _PASSWORD_VALID_CACHE:
                _PASSWORD_VALID_CACHE.move_to_end(key)
                return True
    except TypeError:
        return False
    try:
        hashlib.scrypt(b'', salt=salt, dklen=len(want), **params)
    except (ValueError, TypeError):
        return False
    with _PASSWORD_VALID_LOCK:
        _PASSWORD_VALID_CACHE[key] = True
        _PASSWORD_VALID_CACHE.move_to_end(key)
        while len(_PASSWORD_VALID_CACHE) > _PASSWORD_VALID_MAX:
            _PASSWORD_VALID_CACHE.popitem(last=False)
    return True


def bump(store, user):
    """A new epoch for the user, so their sessions end. Every epoch comes from one count for the whole store, never
    given twice: a later user of a removed user's name never matches the removed user's sessions."""
    store['epoch'] = store.get('epoch', 0) + 1
    user['epoch'] = store['epoch']


def password_problem(pw, user):
    """Why user's new password is refused, or None. It must fit the /login body the login page sends for that user,
    untrusted with no label, as JSON.stringify encodes it (compact, UTF-8)."""
    if len(pw) < 8:
        return 'the password must be at least 8 characters'
    body = {'user': user, 'password': pw, 'trust': False, 'label': ''}
    if len(json.dumps(body, ensure_ascii=False, separators=(',', ':')).encode()) > MAX_LOGIN_BODY:
        return 'the password is too long to log in with'
    return None


def set_hash(store, user, password):
    """The password's scrypt hash (today's parameters); the user's epoch moves, so their sessions end."""
    salt = os.urandom(16)
    user.update(salt=salt.hex(), hash=hashlib.scrypt(password.encode(), salt=salt, dklen=32, **_base.SCRYPT).hex(), **_base.SCRYPT)
    bump(store, user)


def mfa_key(create=False):
    """The Fernet that keeps the TOTP secrets, from its key file beside the store (mode 0600). create (inside
    change_store, so two setups cannot both make one) makes the file the first time."""
    try:
        with open(MFA_KEY, 'rb') as f:
            return Fernet(f.read().strip())
    except FileNotFoundError:
        if not create:
            raise
    key = Fernet.generate_key()
    with os.fdopen(os.open(MFA_KEY, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as f:
        f.write(key)
    return Fernet(key)


def totp(secret):
    """RFC 6238 as authenticator apps read it: SHA-1, 6 digits, 30 s steps."""
    return pyotp.TOTP(secret, digits=6, digest=hashlib.sha1, interval=30)


def totp_step(secret, code, now, after):
    """The step code is the TOTP code of (now's, or one either side), if that step is later than after, else None.
    Compared as bytes: compare_digest refuses a str that is not ASCII, and any typed code must be refused, not raise; a
    code that is not ASCII (a lone surrogate, which encode() cannot take) is never right."""
    if not code.isascii():
        return None
    t = totp(secret)
    step = t.timecode(datetime.datetime.fromtimestamp(now, datetime.timezone(datetime.timedelta(0))))  # Python 3.9+; ruff 0.17 enables UP017 by default
    for s in (step - 1, step, step + 1):
        if s > after and hmac.compare_digest(t.generate_otp(s).encode(), code.encode()):
            return s
    return None


def recovery_form(code):
    """A recovery code as it is hashed: as shown, or typed without its dashes or with spaces."""
    return code.replace('-', '').replace(' ', '')


def mfa_code_ok(code):
    """Whether code has the allowed shape for a TOTP or recovery code (1 to 40 printable characters)."""
    return isinstance(code, str) and 1 <= len(code) <= 40 and code.isprintable()


def mfa_passes(u, code, now):
    """Whether code is u's second step: a TOTP code no step of which was taken before (it is then the last taken), or
    one of u's recovery codes (it is then used up). Changes u: call it inside change_store."""
    secret = u.get('totp')
    step = totp_step(mfa_key().decrypt(secret.encode()).decode(), code, now, u.get('totpStep', -1)) if secret else None
    if step is not None:
        u['totpStep'] = step
        return True
    h = sha(recovery_form(code))
    if h in u.get('recovery', []):
        u['recovery'].remove(h)
        return True
    return False


def mfa_setup(u, name):
    """A new secret for u, kept (encrypted) as pending until mfa_on; it replaces any earlier pending one. Returns it, the
    one time it is shown. With the codes on (a re-enroll), the secret and recovery codes in use stay until mfa_on, so a
    setup that is given up leaves them as they were."""
    secret = pyotp.random_base32()
    u['totpPending'] = mfa_key(create=True).encrypt(secret.encode()).decode()
    return {'secret': secret, 'uri': totp(secret).provisioning_uri(name=name, issuer_name=MFA_ISSUER)}


def mfa_on(u, code, now):
    """MFA on for u once code is a valid code of the pending secret; returns the recovery codes, the one time they are
    shown. Only their sha256 is kept. A re-enroll's pending secret replaces the secret and recovery codes in use."""
    if not u.get('totpPending'):
        raise Refused('no authenticator setup is under way: start it again')
    step = totp_step(mfa_key().decrypt(u['totpPending'].encode()).decode(), code, now, -1)
    if step is None:
        raise Refused('that code is not right: check the clock on your phone, then enter the code it shows now', 403)
    # 16 digits each (53 bits), so the code field's number pad types them too.
    codes = ['-'.join(''.join(secrets.choice('0123456789') for _ in range(4)) for _ in range(4)) for _ in range(RECOVERY_CODES)]
    u.update(mfa=True, totp=u.pop('totpPending'), totpStep=step, recovery=[sha(recovery_form(c)) for c in codes])
    return codes


class Refused(Exception):
    """A user-management action the rules refuse; its message is the reply, with its HTTP status (409 unless given)."""
    def __init__(self, text, code=409):
        super().__init__(text)
        self.code = code


def admins(store):
    return [n for n, u in users_of(store).items() if u.get('role') == 'admin']


def no_login_here(store):
    """The "No login on this device" setting: on unless the store says false."""
    return store.get(NO_LOGIN_HERE) is not False


PROXY_HEADERS = frozenset({'x-forwarded-for', 'x-forwarded-host', 'x-forwarded-proto', 'forwarded'})


def _header_values(headers, name):
    """All values of header `name` (case-insensitive) from an HTTPMessage or mapping."""
    if headers is None:
        return []
    if hasattr(headers, 'get_all'):
        return headers.get_all(name) or []
    target = name.lower()
    return [v for k, v in headers.items() if isinstance(k, str) and k.lower() == target and isinstance(v, str)]


def _valid_port(port):
    """True when port is 1-5 ASCII digits in 1..65535 (rejects non-ASCII digits and overlong int() inputs)."""
    return port.isascii() and port.isdigit() and len(port) <= 5 and 1 <= int(port) <= 65535


def _parse_client_ip(raw):
    """Parse one IP token from X-Forwarded-For or Forwarded for=, returning a canonical IP (IPv4-mapped unwrapped)
    or None."""
    if not isinstance(raw, str):
        return None
    text = raw.strip()
    if len(text) >= 2 and text[0] == '"' and text[-1] == '"':
        text = text[1:-1].strip()
    if not text or '%' in text:
        return None
    if text.startswith('['):
        end = text.find(']')
        if end < 0:
            return None
        rest = text[end + 1:]
        if rest and (not rest.startswith(':') or not _valid_port(rest[1:])):
            return None
        text = text[1:end]
    elif text.count(':') == 1:
        host, port = text.split(':', 1)
        if not _valid_port(port):
            return None
        text = host
    try:
        ip = ipaddress.ip_address(text)
    except ValueError:
        return None
    return getattr(ip, 'ipv4_mapped', None) or ip


def _forwarded_candidates(headers):
    """Yield raw client IP tokens from X-Forwarded-For then RFC 7239 Forwarded for= parameters."""
    for val in _header_values(headers, 'X-Forwarded-For'):
        yield from val.split(',')
    for val in _header_values(headers, 'Forwarded'):
        for elem in val.split(','):
            for param in elem.split(';'):
                key, eq, value = param.partition('=')
                if eq and key.strip().lower() == 'for':
                    yield value


def is_funnel_request(headers):
    """True when Tailscale-Funnel-Request is present with any non-empty value."""
    return any(isinstance(v, str) and v.strip() for v in _header_values(headers, 'Tailscale-Funnel-Request'))


def proxied_peer_ip(socket_peer, headers):
    """Strip loopback trust when a loopback socket carries any proxy/forwarding or Tailscale-* header.
    Returns the first valid non-loopback IP from X-Forwarded-For or Forwarded, or '0.0.0.0' if missing,
    invalid, or loopback. Non-loopback socket peers are returned unchanged so headers can never grant trust."""
    if not isinstance(socket_peer, str) or not headers:
        return socket_peer
    try:
        peer = ipaddress.ip_address(socket_peer)
    except ValueError:
        return socket_peer
    peer = getattr(peer, 'ipv4_mapped', None) or peer
    if not peer.is_loopback:
        return socket_peer
    if not any(isinstance(k, str) and (k.lower() in PROXY_HEADERS or k.lower().startswith('tailscale-'))
               for k in headers):
        return socket_peer
    for raw in _forwarded_candidates(headers):
        ip = _parse_client_ip(raw)
        if ip is not None and not ip.is_loopback:
            return ip.compressed
    return '0.0.0.0'


def loopback_connection_trusted(handler):
    """Whether a loopback connection did NOT originate from Conveyor's managed tailscaled.
    While managed tailscaled runs, unknown or tailscaled peers fail closed (False). Cached per connection only."""
    raw_peer = getattr(handler, '_raw_peer', None) or getattr(handler, 'client_address', None)
    if not raw_peer or not isinstance(raw_peer[0], str):
        return False
    try:
        peer = ipaddress.ip_address(raw_peer[0])
    except ValueError:
        return False
    peer = getattr(peer, 'ipv4_mapped', None) or peer
    if not peer.is_loopback:
        return True
    import dashboard_server_remote_install as _remote_install
    if not _remote_install.is_managed_running():
        return True
    if hasattr(handler, '_loopback_peer_trusted'):
        return handler._loopback_peer_trusted
    conn = getattr(handler, 'connection', None)
    srv = conn.getsockname() if conn is not None else getattr(handler.server, 'server_address', (None, None))
    info = _remote_install.identify_loopback_peer(raw_peer[0], raw_peer[1], srv[0], srv[1])
    trusted = info is not None and not info.get('isTailscaled', True)
    handler._loopback_peer_trusted = trusted
    return trusted


def request_peer_ip(handler):
    """Return effective peer IP after stripping proxy/Tailscale-* headers and untrusted managed-tailscaled peers."""
    ip = proxied_peer_ip(handler.client_address[0], handler.headers)
    if ip == handler.client_address[0] and not loopback_connection_trusted(handler):
        return '0.0.0.0'
    return ip


# The old Board's pages, which no request opens since Control Tower v2 took index.html's place: a signed-in request
# gets a 404 too, while an installed folder still holds the file (Pages.send_head).
RETIRED_PAGES = ('account.html',)


def retired_page(handler):
    """Whether the file the handler's request would serve (translate_path) is one of RETIRED_PAGES in its served
    folder. Checks the translated relative path case-insensitively first to skip filesystem probes for other paths
    (so symlinks or hard links under another name are intentionally not refused), then confirms with isfile/samefile
    so alternate URL spellings (`//account.html`, `/./account.html`, `/%61ccount.html`) and case variants of the same
    file match."""
    p_, target = os.path, handler.translate_path(handler.path)
    if p_.relpath(target, handler.directory).lower() not in {name.lower() for name in RETIRED_PAGES}:
        return False
    pages = (p_.join(handler.directory, name) for name in RETIRED_PAGES)
    return p_.isfile(target) and any(p_.isfile(p) and p_.samefile(target, p) for p in pages)


def role_of(store, name):
    """The role a logged-in name acts with: LOCAL is an admin; a user, their stored role."""
    return 'admin' if name == LOCAL else users_of(store).get(name, {}).get('role')


def is_admin(name):
    """Whether a logged-in name is an admin, by the store as it is now."""
    return role_of(read_store(), name) == 'admin'


def need(store, name):
    u = users_of(store).get(name)
    if u is None:
        raise Refused('no such user: %s' % name)
    return u


def sent_for(store, name, body):
    """A write's as: {user, created}, the user the page showed when it sent it (GET /me's user and created), refused
    when it is not the logged-in user (name): a tab that still shows one user sends another login's cookie after a log
    out and a new login in another tab, and the answer (a setup's secret, recovery codes, a setup link) is not the
    shown user's. A write with no as is refused (400): a page loaded before writes named their user sends none, and
    acting on it for the cookie's user is the same leak. The command line changes users with user_action, not here."""
    if 'as' not in body:
        raise Refused('this page is out of date: reload it', 400)
    sent = body['as']
    if not isinstance(sent, dict) or set(sent) != {'user', 'created'} or not isinstance(sent['user'], str) \
            or not (sent['created'] is None or isinstance(sent['created'], str)):
        raise Refused('as is {user, created}: the user the page shows', 400)
    if sent != {'user': name, 'created': users_of(store).get(name, {}).get('created')}:
        raise Refused('another user is logged in now: open Account again')


def qr_pending(name, query):
    """GET /me/qr: the encrypted secret of the MFA setup under way of the logged-in user (name, None with no login),
    when the query names that user: user=&created=, no created when it is null (t, the page's cache buster, is not
    read), checked as a write's as (sent_for), as a tab still showing one user asks the QR with another login's cookie
    and would draw that login's pending secret. Any other key, or a key given twice, is refused (400)."""
    if not name:
        raise Refused('log in to set up MFA', 401)
    q = urllib.parse.parse_qs(query, keep_blank_values=True)
    if set(q) - {'user', 'created', 't'} or any(len(v) != 1 for v in q.values()):
        raise Refused('the QR is asked with user and created once each: the user the page shows', 400)
    store = read_store()
    sent_for(store, name, {'as': {'user': q['user'][0], 'created': q.get('created', [None])[0]}} if 'user' in q else {})
    pending = users_of(store).get(name, {}).get('totpPending')
    if not pending:
        raise Refused('no MFA setup is under way', 404)
    return pending


def live_setups(store, name=None):
    """The setup links left in store, as a new dict: none of the user's (name), none expired. store is not changed, so
    read_store's shared one can be read."""
    now = time.time()
    return {k: v for k, v in store.get('setups', {}).items() if isinstance(v, dict) and v.get('user') != name
            and isinstance(v.get('exp'), (int, float)) and v['exp'] > now}


def drop_setups(store, name=None):
    """The setup links left: none of the user's (name), none expired."""
    store['setups'] = live_setups(store, name)


def setup_expires(store):
    """Each user's live setup link, {user: when it ends}: an add or a reset replies it (expires), and GET /users lists
    it (setupExpires) until the link is used, replaced by a new one or expired, so the Board offers no used link."""
    return {v['user']: v['exp'] for v in live_setups(store).values()}


def setup_link(store, name):
    """A new one-time setup token for the user, good for SETUP_TTL; it replaces any earlier one. Only its sha256 is kept."""
    token = secrets.token_urlsafe(32)
    drop_setups(store, name)
    store['setups'][sha(token)] = {'user': name, 'exp': time.time() + SETUP_TTL}
    return token


def user_action(store, action, name, role=None, device=None):
    """One user-management action on the store (inside change_store), shared by the Board and the command line.
    add and reset return the new setup token. Refused when the rules forbid it: the first user is admin, the last user
    and the last admin stay, the last admin stays admin. A role change ends the user's sessions (their epoch moves)."""
    users = store['users']
    if action == 'add':
        if not USER.fullmatch(name):
            raise Refused('a user name is letters, digits, . _ -; up to 40')
        if name in users:
            raise Refused('%s is already a user' % name)
        if role not in ROLES:
            raise Refused('a role is admin or member')
        users[name] = {'role': 'admin' if not users_of(store) else role, 'created': stamp(), 'lastLogin': None, 'mfa': False,
                       'devices': {}}
        bump(store, users[name])
        return setup_link(store, name)
    u = need(store, name)
    if action == 'role':
        if role not in ROLES:
            raise Refused('a role is admin or member')
        if role == 'member' and admins(store) == [name]:
            raise Refused('%s is the last admin: make another user admin first' % name)
        if u.get('role') != role:
            u['role'] = role
            bump(store, u)
    elif action == 'reset':
        for k in ('salt', 'hash'):
            u.pop(k, None)
        bump(store, u)
        return setup_link(store, name)
    elif action == 'mfa-off':  # its secret and recovery codes go with it
        u['mfa'] = False
        for k in ('totp', 'totpPending', 'totpStep', 'recovery'):
            u.pop(k, None)
    elif action == 'revoke':
        if device == 'all':
            u['devices'] = {}
        elif device in devices_of(u):
            del u['devices'][device]
        else:
            raise Refused('%s has no device %s' % (name, device))
    elif action == 'remove':
        if len(users_of(store)) == 1:
            raise Refused('%s is the last user and cannot be removed' % name)
        if admins(store) == [name]:
            raise Refused('%s is the last admin and cannot be removed: make another user admin first' % name)
        del users[name]
        drop_setups(store, name)
    else:
        raise Refused('no such action: %s' % action)
    return None


def audit(by, action, user, **more):
    """One line per user-management action, beside the store: who, what, whom, when. Never a password, hash or token."""
    row = dict({'time': stamp(), 'by': by, 'action': action, 'user': user}, **more)
    with os.fdopen(os.open(AUDIT, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600), 'a') as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        f.write(json.dumps(row) + '\n')


def cookie(name, value, ttl):
    # The device cookie is Lax, so a top-level GET from another site or app (a link in a message, a home-screen open)
    # carries it and a trusted device gets in. Every write is a POST that own_page checks, so Lax opens no cross-site write.
    return '%s=%s; HttpOnly; Secure; SameSite=%s; Path=/; max-age=%d' % (name, value, 'Lax' if name == 'pp_device' else 'Strict', ttl)


def own_cookies(header):
    """The Board's own cookies (pp_session, pp_device, pp_mfa, pp_term) in a Cookie header: name -> value, the first of
    each name. Split on ';' and '=' rather than read with http.cookies, which drops every cookie in the header when any
    one value is one it rejects (JSON with quotes, a space), and a browser sends the Board every cookie another app on
    the same host set."""
    jar = {}
    for part in header.split(';'):
        name, eq, value = part.partition('=')
        name = name.strip()
        if eq and name in ('pp_session', 'pp_device', 'pp_mfa', 'pp_term') and name not in jar:
            jar[name] = value.strip()
    return jar


def ask(prompt):
    return getpass.getpass(prompt) if sys.stdin.isatty() else sys.stdin.readline().rstrip('\n')


# The DER of the OID 1.2.840.10045.3.1.7, the curve prime256v1 (P-256): a certificate whose key names its curve holds it.
P256_OID = bytes.fromhex('06082a8648ce3d030107')
# OID value bytes for id-ce-extKeyUsage (2.5.29.37) and id-kp-serverAuth (1.3.6.1.5.5.7.3.1).
EXT_KEY_USAGE_OID = bytes.fromhex('551d25')
SERVER_AUTH_OID = bytes.fromhex('2b06010505070301')


def _der_read(data, pos):
    """Read one DER TLV element starting at pos; return (tag, value_bytes, next_pos)."""
    if pos + 2 > len(data):
        raise ValueError('truncated DER element')
    tag = data[pos]
    length = data[pos + 1]
    pos += 2
    if length & 0x80:
        n = length & 0x7f
        if n == 0 or pos + n > len(data):
            raise ValueError('invalid DER length')
        length = int.from_bytes(data[pos:pos + n], 'big')
        pos += n
    end = pos + length
    if end > len(data):
        raise ValueError('truncated DER value')
    return tag, data[pos:end], end


def cert_has_server_auth(path):
    """True when the X.509v3 certificate at path has an extendedKeyUsage extension containing serverAuth."""
    try:
        with open(path) as f:
            der = ssl.PEM_cert_to_DER_cert(f.read())
        tag, cert, _ = _der_read(der, 0)
        if tag != 0x30:
            return False
        tag, tbs, _ = _der_read(cert, 0)
        if tag != 0x30:
            return False
        pos = 0
        # Skip optional [0] version and the 6 required fields (serial..subjectPublicKeyInfo).
        tag, _, nxt = _der_read(tbs, pos)
        if tag == 0xa0:
            pos = nxt
        for _ in range(6):
            _, _, pos = _der_read(tbs, pos)
        while pos < len(tbs):
            tag, val, pos = _der_read(tbs, pos)
            if tag != 0xa3:
                continue
            ext_tag, exts, _ = _der_read(val, 0)
            if ext_tag != 0x30:
                return False
            epos = 0
            while epos < len(exts):
                etag, ext, epos = _der_read(exts, epos)
                if etag != 0x30:
                    return False
                otag, oid, ipos = _der_read(ext, 0)
                if otag != 0x06 or oid != EXT_KEY_USAGE_OID:
                    continue
                vtag, eval_bytes, vnext = _der_read(ext, ipos)
                if vtag == 0x01:  # optional critical BOOLEAN
                    vtag, eval_bytes, _ = _der_read(ext, vnext)
                if vtag != 0x04:
                    return False
                utag, usages, _ = _der_read(eval_bytes, 0)
                if utag != 0x30:
                    return False
                upos = 0
                while upos < len(usages):
                    ktag, koid, upos = _der_read(usages, upos)
                    if ktag == 0x06 and koid == SERVER_AUTH_OID:
                        return True
                return False
        return False
    except (OSError, ValueError):
        return False


def cert_names_p256(path):
    """True when the certificate at path holds a key that names the curve prime256v1. LibreSSL (macOS's
    /usr/bin/openssl) writes the curve's explicit parameters unless told not to, and curl refuses that certificate."""
    try:
        with open(path) as f:
            return P256_OID in ssl.PEM_cert_to_DER_cert(f.read())
    except (OSError, ValueError):
        return False


def cert_problem():
    """Why the certificate cannot serve the Board, or None when it can: missing, empty, not loadable with its key (the
    server would exit at once on every start), a key that does not name its curve, or no extended key usage serverAuth."""
    if not os.path.exists(CERT):
        return 'is missing'
    if os.path.getsize(CERT) == 0:
        return 'is empty'
    try:
        ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(CERT, KEY)
    except (OSError, ValueError) as e:  # ssl.SSLError is an OSError
        return 'cannot be loaded with its key %s (%s)' % (KEY, e)
    if not cert_names_p256(CERT):
        return 'does not name its curve (prime256v1), so curl cannot check it'
    if not cert_has_server_auth(CERT):
        return 'lacks extended key usage serverAuth, which iOS requires'
    return None


def cli_make_cert(force):
    # Not an error: dashboard.sh --install runs this every time, and restarts the Board on a certificate made again;
    # dashboard.sh --loop runs it before each start of the server and logs the first line when it makes one.
    if not force:
        why = cert_problem()
        if why is None:
            print('certificate kept: %s (--force makes a new one)' % CERT)
            return
        print('certificate %s %s: making a new one' % (CERT, why))
    host = re.sub(r'[^A-Za-z0-9-]', '', socket.gethostname().split('.')[0]) or 'localhost'
    os.makedirs(TLS, mode=0o700, exist_ok=True)
    old = os.umask(0o077)
    try:
        subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256',
                        '-pkeyopt', 'ec_param_enc:named_curve', '-nodes', '-days', '825',
                        '-keyout', KEY, '-out', CERT, '-subj', '/CN=%s.local' % host,
                        '-addext', f'subjectAltName=DNS:{host}.local,DNS:localhost,IP:127.0.0.1',
                        '-addext', 'extendedKeyUsage=serverAuth'],
                       check=True, capture_output=True, text=True)
    except (OSError, subprocess.CalledProcessError) as e:
        sys.exit('openssl could not make the certificate: %s' % (getattr(e, 'stderr', None) or e))
    finally:
        os.umask(old)
    print('certificate for %s.local, localhost and 127.0.0.1 in %s (825 days)' % (host, TLS))


def ask_password(name):
    pw = ask('password: ')
    if password_problem(pw, name):
        sys.exit(password_problem(pw, name))
    if ask('again: ') != pw:
        sys.exit('the two passwords differ')
    return pw


def cli_action(action, name, role=None, device=None, password=None):
    """One user action from the command line (the owner: `by` is cli), with its password when it sets one."""
    def act(store):
        user_action(store, action, name, role, device)
        if password is not None:  # the owner sets it here: no setup link
            set_hash(store, need(store, name), password)
            drop_setups(store, name)
        return users_of(store).get(name, {}).get('role')
    try:
        got = change_store(act)
    except (Refused, OSError) as e:
        sys.exit(str(e))
    if action in ('revoke', 'remove'):
        import dashboard_server_webpush as _webpush
        _webpush.prune_removed(user=name, device=device if action == 'revoke' else None)
    audit('cli', action, name, **({'role': got} if action in ('add', 'role') else {}), **({'device': device} if device else {}))
    return got


def cli_add_user(name, admin):
    if not USER.fullmatch(name):
        sys.exit('usage: dashboard_server.py add-user <user> [--admin]   (letters, digits, . _ -; up to 40)')
    role = cli_action('add', name, 'admin' if admin else 'member', password=ask_password(name))
    print('%s added (%s)' % (name, role))


def cli_set_password(name):
    pw = ask_password(name)
    # The user's epoch moves, so their sessions end, including ones made from a device; the devices stay (`revoke`).
    # A store with no user yet gets this one as its first, an admin.
    def setpw(store):
        if not users_of(store):
            user_action(store, 'add', name, 'admin')
        set_hash(store, need(store, name), pw)
        drop_setups(store, name)
    try:
        change_store(setpw)
    except Refused as e:
        sys.exit('%s (add-user adds one)' % e)
    except OSError as e:
        sys.exit(str(e))
    audit('cli', 'set-password', name)
    print('password set for %s' % name)


def cli_can_open():
    """Exit 0 when the Board the store the login reads serves can be opened: "No login on this device" is on (this
    machine needs no password), or an admin has a password; `dashboard.sh --install` asks before it restarts the
    server."""
    try:
        store = parse_store()
    except OSError as e:
        sys.exit(str(e))
    ok = no_login_here(store)
    user_re = _base.USER
    for name in admins(store):
        if user_has_password(users_of(store)[name]) and user_re.fullmatch(name):
            ok = True
    if not ok:
        sys.exit('"No login on this device" is off and no dashboard admin has a usable password in %s: add one first with dashboard_server.py add-user <user> --admin; the running server is untouched' % AUTH)


def cli_devices(name=None):
    rows = [(i, d, n) for n, u in users_of(read_store()).items() if name in (None, n) for i, d in devices_of(u).items() if isinstance(d, dict)]
    for i, d, n in sorted(rows, key=lambda x: str(x[1].get('created'))):
        print('%s\t%s\t%s\t%s' % (i, d.get('label'), d.get('created'), n))


def cli_revoke(which):
    def revoke(store):
        if which == 'all':  # every device, and every session: each user's epoch moves
            for u in users_of(store).values():
                u['devices'] = {}
                bump(store, u)
            return 'all'
        for n, u in users_of(store).items():
            if which in devices_of(u):
                del u['devices'][which]
                return n
        return None
    try:
        who = change_store(revoke)
    except OSError as e:
        sys.exit(str(e))
    if who is None:
        sys.exit('no such device: %s' % which)
    import dashboard_server_webpush as _webpush
    _webpush.prune_removed(all_devices=True) if which == 'all' else _webpush.prune_removed(user=who, device=which)
    audit('cli', 'revoke', who, device=which)


def record_login_failure(now):
    """Record a failed password or MFA code toward the shared login lockout (caller holds LOGIN)."""
    fails, locked = _base.FAILS, _base.LOCKED
    fails[:] = [t for t in fails if now - t < _base.LOCK_WINDOW] + [now]
    if len(fails) >= _base.LOCK_AFTER:
        locked[0], fails[:] = now + _base.LOCK_WINDOW, []


def session_ok(sess, users, now):
    """Whether an in-memory session is unexpired, belongs to a live user at their current epoch, and its bound
    trusted device (if any) is still valid."""
    if not sess or now >= sess['exp']:
        return False
    u = users.get(sess.get('user'))
    if u is None or sess.get('epoch') != u.get('epoch'):
        return False
    dev_id = sess.get('device')
    if dev_id is None:
        return True
    dev = devices_of(u).get(dev_id)
    return isinstance(dev, dict) and device_ok(dev, now)


def start_session(name, epoch, trust, label, now, coded, kept=None):
    """A session for name (under LOGIN), and a trusted device when trust: the Set-Cookie values, or None when the
    user's epoch moved since their login was checked, or MFA is on for them and this login gave no code (coded).
    kept is the browser's pp_device cookie: when it is still a good device of name's, this login keeps that device
    rather than clearing it (even when trust is False) or adding another one."""
    token, device = None, None

    def done(s):
        nonlocal token, device
        # A new password, a role change, a revoke-all or the user's removal since the check above means the
        # password checked may be the old one. MFA turned on since then (mfa_on does not move the epoch) means a
        # password-only login that read it off must not finish without a code.
        u = users_of(s).get(name)
        if u is None or u.get('epoch') != epoch or (u.get('mfa') and not coded):
            return None
        u['lastLogin'] = stamp(now)
        have = [i for i, d in devices_of(u).items()
                if kept and isinstance(d, dict) and d.get('sha') == sha(kept) and device_ok(d, now)]
        if have:
            token, device = kept, have[0]
            u['devices'][device]['used'] = stamp(now)
        elif trust:
            sec = secrets
            token, device = sec.token_urlsafe(32), sec.token_hex(6)
            u.setdefault('devices', {})[device] = {'sha': sha(token), 'label': label or 'device', 'created': stamp(now), 'used': stamp(now)}
        return epoch
    if change_store(done) is None:
        return None
    # A login without trust clears any device cookie that is not a valid device of name's: one kept from another
    # user's trusted login would let that user back in once this session ends.
    cookies = [cookie('pp_device', token, DEVICE_TTL) if device else cookie('pp_device', '', 0)]
    session = secrets.token_urlsafe(32)
    for k in [k for k, v in SESSIONS.items() if v['exp'] <= now]:
        del SESSIONS[k]
    SESSIONS[sha(session)] = {'exp': now + SESSION_TTL, 'epoch': epoch, 'device': device, 'user': name}
    return cookies + [cookie('pp_session', session, SESSION_TTL)]


def end_session(jar):
    """POST /logout (under LOGIN): ends the session of jar's pp_session cookie, drops any pp_term unlock grant in jar,
    and drops the trusted device that its pp_device cookie, or that session, logged in by, so no copy of those cookies
    logs in again. The device is found by its cookie's hash, as authed() finds it, so a logout after a server restart,
    with no session in memory, drops it too. Other sessions and devices of the user stay. A session drops its device
    only while it could still log in (unexpired, under its user's current epoch, its device not expired, as authed()
    checks it), so a session cookie that a password change, a reset or the device's own end ended cannot remove a
    device. Returns the (user, device id) pairs dropped; OSError, with the store unchanged, when the store cannot be
    read or written."""
    s = _base.SESSIONS.pop(sha(jar['pp_session']), None) if 'pp_session' in jar else None
    drop_tickets = _term_grants._term_drop_tickets_for_grant
    _term_grants._term_drop_grants_for_logout_locked(jar)
    if 'pp_session' in jar:
        drop_tickets('sess:' + sha(jar['pp_session']))
    if 'pp_device' in jar:
        drop_tickets('dev:' + sha(jar['pp_device']))
    h = sha(jar['pp_device']) if 'pp_device' in jar else None
    now = time.time()

    def drop(store):
        ended = (s['user'], s['device']) if (s and s['device'] and session_ok(s, users_of(store), now)) else None
        gone = [(name, i) for name, v in users_of(store).items() for i, d in devices_of(v).items()
                if (h is not None and isinstance(d, dict) and d.get('sha') == h) or (name, i) == ended]
        for name, i in gone:
            del store['users'][name]['devices'][i]
        return gone
    gone = change_store(drop) if h is not None or (s and s['device']) else []
    if gone:
        import dashboard_server_webpush as _webpush
        _webpush.prune_removed(pairs=set(gone))
    import dashboard_server_remote_pair as _remote_pair
    for name in ({s['user']} if s and s.get('user') else set()) | {n for n, _ in gone}:
        _remote_pair.clear_pairing(user=name)
    return gone


# Imported at end so circular callers (term_grants, pages) see all _auth definitions initialized.
import dashboard_server_term_grants as _term_grants
