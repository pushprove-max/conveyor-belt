# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: 0600 host state store (Fernet-encrypted credentials beside AUTH) and private
# SQLite dedupe, pairing-code, and single-use expiring action-token store for dashboard_connectors.py.
import fcntl
import json
import os
import secrets
import sqlite3
import sys
import threading
import time

import dashboard_connectors_ws as _cws
import dashboard_server_auth as _auth
import dashboard_server_base as _base
from cryptography.fernet import InvalidToken
from dashboard_term_state import term_stamp as _term_stamp

_CONVEYOR_DIR = os.path.join(os.path.dirname(os.path.dirname(_base.HERE)), 'conveyor')
if _CONVEYOR_DIR not in sys.path:
    sys.path.insert(0, _CONVEYOR_DIR)
from pylib.tables import dirflushed, flushed

PROVIDERS = ('telegram', 'slack', 'discord', 'imessage')
PROVIDER_LABELS = {'telegram': 'Telegram', 'slack': 'Slack', 'discord': 'Discord', 'imessage': 'iMessage'}
CRED_KEYS = {
    'telegram': ('botToken',),
    'slack': ('botToken', 'appToken'),
    'discord': ('botToken',),
    'imessage': ('dbPath',),
}
DEFAULT_TOGGLES = {
    'notifications': True,
    'richContent': False,
    'decisionReplies': False,
    'commands': False,
    'directApprovals': False,
}
TOKEN_TTL_SEC = 600
PAIR_TTL_SEC = 600

_STORE_LOCK = threading.Lock()
_DB_LOCK = threading.Lock()


def store_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-connectors.json')


def db_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-connectors.sqlite')


def _default_provider_entry():
    return {
        'enabled': False,
        'origin': '',
        'defaultRepo': '',
        'encryptedCreds': {},
        'toggles': dict(DEFAULT_TOGGLES),
        'paired': None,
        'lastStatus': None,
        'cursor': {},
    }


def _normalize_toggles(raw):
    src = raw if isinstance(raw, dict) else {}
    return {
        key: src[key] if isinstance(src.get(key), bool) else default
        for key, default in DEFAULT_TOGGLES.items()
    }


def _default_store(raw):
    src = raw if isinstance(raw, dict) else {}
    providers = src.get('providers') if isinstance(src.get('providers'), dict) else {}
    out = {}
    for name in PROVIDERS:
        cur = providers.get(name) if isinstance(providers.get(name), dict) else {}
        entry = _default_provider_entry()
        entry['enabled'] = bool(cur.get('enabled', False))
        entry['origin'] = cur.get('origin', '') if isinstance(cur.get('origin'), str) else ''
        entry['defaultRepo'] = cur.get('defaultRepo', '') if isinstance(cur.get('defaultRepo'), str) else ''
        enc = cur.get('encryptedCreds')
        entry['encryptedCreds'] = {
            k: v for k, v in enc.items() if k in CRED_KEYS[name] and isinstance(v, str)
        } if isinstance(enc, dict) else {}
        entry['toggles'] = _normalize_toggles(cur.get('toggles'))
        paired = cur.get('paired')
        if isinstance(paired, dict) and isinstance(paired.get('peerId'), str) and isinstance(paired.get('user'), str):
            entry['paired'] = {
                'peerId': paired['peerId'],
                'chatId': str(paired.get('chatId') or paired['peerId']),
                'user': paired['user'],
                'pairedAt': str(paired.get('pairedAt') or ''),
            }
        if isinstance(cur.get('lastStatus'), dict):
            entry['lastStatus'] = dict(cur['lastStatus'])
        if isinstance(cur.get('cursor'), dict):
            entry['cursor'] = dict(cur['cursor'])
        out[name] = entry
    return {'providers': out}


def read_store():
    path = store_path()
    with _STORE_LOCK:
        try:
            with open(path, encoding='utf-8') as f:
                return _default_store(json.load(f))
        except (FileNotFoundError, ValueError):
            return _default_store({})


def change_store(fn):
    path = store_path()
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    with _STORE_LOCK, os.fdopen(os.open(path + '.lock', os.O_CREAT | os.O_RDWR, 0o600)) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            with open(path, encoding='utf-8') as f:
                store = _default_store(json.load(f))
        except (FileNotFoundError, ValueError):
            store = _default_store({})
        result = fn(store)
        tmp = f'{path}.{os.getpid()}.{threading.get_ident()}.tmp'
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w', encoding='utf-8') as f:
            json.dump(store, f, separators=(',', ':'))
            f.flush()
            flushed(f.fileno())
        os.replace(tmp, path)
        os.chmod(path, 0o600)
        dirflushed(os.path.dirname(path))
        return result


def encrypt_secret(value):
    return _auth.mfa_key(create=True).encrypt(value.encode('utf-8')).decode('ascii')


def decrypt_secret(token):
    try:
        return _auth.mfa_key(create=False).decrypt(token.encode('ascii')).decode('utf-8')
    except (InvalidToken, OSError, ValueError) as exc:
        raise _cws.ConnectorError(f'cannot decrypt stored connector credential: {exc.__class__.__name__}') from None


def mask_value(val):
    if not val:
        return ''
    if len(val) <= 6:
        return '••••'
    return '••••' + val[-4:]


def decrypted_config(entry, provider):
    cfg = {}
    for key in CRED_KEYS[provider]:
        tok = entry['encryptedCreds'].get(key)
        if tok:
            cfg[key] = decrypt_secret(tok)
    return cfg


def public_provider_view(name, entry, adapter):
    creds = {}
    for key in CRED_KEYS[name]:
        enc = entry['encryptedCreds'].get(key)
        has = bool(enc)
        hint = ''
        if has:
            try:
                hint = mask_value(decrypt_secret(enc))
            except _cws.ConnectorError:
                hint = '••••(unreadable)'
        creds[key] = {'configured': has, 'hint': hint}
    ws_ok, ws_reason = (True, '')
    if name in ('slack', 'discord'):
        ws_ok, ws_reason = _cws.wsproto_available()
    return {
        'provider': name,
        'label': adapter.label,
        'enabled': entry['enabled'],
        'origin': entry['origin'],
        'defaultRepo': entry['defaultRepo'],
        'credentials': creds,
        'toggles': dict(entry['toggles']),
        'paired': dict(entry['paired']) if entry['paired'] else None,
        'lastStatus': entry['lastStatus'],
        'wsprotoAvailable': ws_ok,
        'wsprotoNote': ws_reason,
    }


def has_enabled_connectors():
    store = read_store()
    return any(p['enabled'] and p['paired'] is not None for p in store['providers'].values())


def _open_db():
    path = db_path()
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    if not os.path.exists(path):
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
        os.close(fd)
    else:
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
    conn = sqlite3.connect(path, timeout=10.0, isolation_level=None)
    conn.execute('PRAGMA journal_mode=WAL')
    conn.execute(
        'CREATE TABLE IF NOT EXISTS events_dedupe ('
        '  provider TEXT NOT NULL,'
        '  event_id TEXT NOT NULL,'
        '  created_at REAL NOT NULL,'
        '  PRIMARY KEY (provider, event_id)'
        ')'
    )
    conn.execute(
        'CREATE TABLE IF NOT EXISTS pair_codes ('
        '  code_hash TEXT PRIMARY KEY,'
        '  provider TEXT NOT NULL,'
        '  board_user TEXT NOT NULL,'
        '  expires_at REAL NOT NULL,'
        '  consumed_at REAL'
        ')'
    )
    conn.execute(
        'CREATE TABLE IF NOT EXISTS action_tokens ('
        '  token_hash TEXT PRIMARY KEY,'
        '  provider TEXT NOT NULL,'
        '  peer_id TEXT NOT NULL,'
        '  board_user TEXT NOT NULL,'
        '  repo TEXT NOT NULL,'
        '  target_id TEXT NOT NULL,'
        '  target_kind TEXT NOT NULL,'
        '  asked_at TEXT,'
        '  patch_sha TEXT,'
        '  action TEXT NOT NULL,'
        '  payload_json TEXT NOT NULL,'
        '  expires_at REAL NOT NULL,'
        '  consumed_at REAL'
        ')'
    )
    return conn


def db_record_event(provider, event_id, now):
    """Return True if event_id is newly recorded, False if it was already seen."""
    if not event_id:
        return True
    with _DB_LOCK:
        conn = _open_db()
        try:
            cur = conn.execute(
                'INSERT OR IGNORE INTO events_dedupe (provider, event_id, created_at) VALUES (?, ?, ?)',
                (provider, str(event_id), float(now)),
            )
            return cur.rowcount == 1
        finally:
            conn.close()


def issue_pair_code(provider, board_user, *, ttl_sec=PAIR_TTL_SEC, now=None):
    if provider not in PROVIDERS:
        raise ValueError(f'unknown connector provider: {provider}')
    t = time.time() if now is None else now
    code = secrets.token_urlsafe(9)  # 12 chars, 72 bits
    code_hash = _auth.sha(code)
    expires_at = t + ttl_sec
    with _DB_LOCK:
        conn = _open_db()
        try:
            conn.execute('DELETE FROM pair_codes WHERE expires_at <= ?', (t,))
            conn.execute(
                'INSERT INTO pair_codes (code_hash, provider, board_user, expires_at, consumed_at) '
                'VALUES (?, ?, ?, ?, NULL)',
                (code_hash, provider, board_user, expires_at),
            )
        finally:
            conn.close()
    return code, _term_stamp(expires_at)


def consume_pair_code(provider, code, *, now=None):
    """Atomically consume a valid pairing code for provider. Returns board_user or None."""
    if not isinstance(code, str) or not code:
        return None
    t = time.time() if now is None else now
    code_hash = _auth.sha(code.strip())
    with _DB_LOCK:
        conn = _open_db()
        try:
            conn.execute('BEGIN IMMEDIATE')
            cur = conn.execute(
                'UPDATE pair_codes SET consumed_at = ? '
                'WHERE code_hash = ? AND provider = ? AND consumed_at IS NULL AND expires_at > ?',
                (t, code_hash, provider, t),
            )
            if cur.rowcount != 1:
                conn.execute('ROLLBACK')
                return None
            row = conn.execute('SELECT board_user FROM pair_codes WHERE code_hash = ?', (code_hash,)).fetchone()
            conn.execute('COMMIT')
            return row[0] if row else None
        except sqlite3.Error:
            conn.execute('ROLLBACK')
            raise
        finally:
            conn.close()


def issue_action_token(*, provider, peer_id, board_user, repo, target_id, target_kind,
                       action, asked_at=None, patch_sha=None, payload=None, ttl_sec=TOKEN_TTL_SEC, now=None):
    """Create a 128-bit single-use expiring action token, storing only its SHA-256 hash."""
    t = time.time() if now is None else now
    raw_token = secrets.token_urlsafe(16)  # 128 bits entropy -> 22 chars
    token_hash = _auth.sha(raw_token)
    expires_at = t + ttl_sec
    pjson = json.dumps(payload or {}, separators=(',', ':'))
    with _DB_LOCK:
        conn = _open_db()
        try:
            conn.execute('DELETE FROM action_tokens WHERE expires_at <= ? AND consumed_at IS NOT NULL', (t,))
            conn.execute(
                'INSERT INTO action_tokens ('
                '  token_hash, provider, peer_id, board_user, repo, target_id, target_kind, '
                '  asked_at, patch_sha, action, payload_json, expires_at, consumed_at'
                ') VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)',
                (token_hash, provider, str(peer_id), board_user, repo, str(target_id),
                 target_kind, asked_at, patch_sha, action, pjson, expires_at),
            )
        finally:
            conn.close()
    return raw_token


def consume_action_token(raw_token, *, provider, peer_id, now=None):
    """Atomically consume an action token bound to (provider, peer_id). Returns (row_dict, None) or (None, reason)."""
    if not isinstance(raw_token, str) or not raw_token:
        return None, 'invalid action token'
    t = time.time() if now is None else now
    token_hash = _auth.sha(raw_token)
    with _DB_LOCK:
        conn = _open_db()
        try:
            conn.execute('BEGIN IMMEDIATE')
            row = conn.execute(
                'SELECT provider, peer_id, board_user, repo, target_id, target_kind, '
                '       asked_at, patch_sha, action, payload_json, expires_at, consumed_at '
                'FROM action_tokens WHERE token_hash = ?',
                (token_hash,),
            ).fetchone()
            if row is None:
                conn.execute('ROLLBACK')
                return None, 'action token not recognized'
            if row[0] != provider or row[1] != str(peer_id):
                conn.execute('ROLLBACK')
                return None, 'action token is bound to a different provider or peer'
            if row[11] is not None:
                conn.execute('ROLLBACK')
                return None, 'action token was already used'
            if row[10] <= t:
                conn.execute('ROLLBACK')
                return None, 'action token expired'
            cur = conn.execute(
                'UPDATE action_tokens SET consumed_at = ? '
                'WHERE token_hash = ? AND consumed_at IS NULL AND expires_at > ?',
                (t, token_hash, t),
            )
            if cur.rowcount != 1:
                conn.execute('ROLLBACK')
                return None, 'action token could not be consumed'
            conn.execute('COMMIT')
        except sqlite3.Error:
            conn.execute('ROLLBACK')
            raise
        finally:
            conn.close()
    return {
        'provider': row[0],
        'peer_id': row[1],
        'board_user': row[2],
        'repo': row[3],
        'target_id': row[4],
        'target_kind': row[5],
        'asked_at': row[6],
        'patch_sha': row[7],
        'action': row[8],
        'payload': json.loads(row[9]) if row[9] else {},
    }, None


def invalidate_provider_tokens(provider, *, peer_id=None, now=None):
    """Mark all pending tokens (and pairing codes) for a provider/peer consumed on revoke."""
    t = time.time() if now is None else now
    with _DB_LOCK:
        conn = _open_db()
        try:
            if peer_id is None:
                conn.execute('UPDATE action_tokens SET consumed_at = ? WHERE provider = ? AND consumed_at IS NULL', (t, provider))
                conn.execute('UPDATE pair_codes SET consumed_at = ? WHERE provider = ? AND consumed_at IS NULL', (t, provider))
            else:
                conn.execute(
                    'UPDATE action_tokens SET consumed_at = ? WHERE provider = ? AND peer_id = ? AND consumed_at IS NULL',
                    (t, provider, str(peer_id)),
                )
        finally:
            conn.close()
