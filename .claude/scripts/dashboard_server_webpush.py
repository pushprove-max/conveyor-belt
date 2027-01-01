# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: Declarative Web Push (RFC 8291 aes128gcm, RFC 8292 VAPID) for locked iPhone
# home-screen alerts and browsers with window.pushManager. Notification rules live in dashboard_server_webpush_rules.py.
import base64
import fcntl
import hashlib
import hmac
import json
import os
import queue
import re
import struct
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

import dashboard_server_base as _base
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from dashboard_server_webpush_rules import (  # noqa: F401
    DEFAULTS,
    MAX_BATCH,
    PARTS,
    TERMINAL_PREFIX,
    TERMINAL_SUITES,
    _is_obj,
    active_count,
    clean_text,
    diff,
    keep_remote_sessions,
    needs_baseline,
    normalize_prefs,
    part_data,
    queue_ready_count,
    rearm_seen,
    rearm_terminal_seen,
    terminal_diff,
)
from dashboard_term_state import term_stamp as _term_stamp

PUSH_BODY_LIMIT = 4096
RETRY_DELAY = 30.0
SESSION_POLL_SEC = 5.0
VIEWING_TTL_SEC = 15.0
SEND_TIMEOUT_SEC = 10.0
TITLE_MAX = 140
BODY_MAX = 140
_APPLE_HOST = re.compile(r'^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.push\.apple\.com$')
_STORE_LOCK = threading.Lock()
_STORE_CACHE = [None, None, None]  # (path, (mtime_ns, size, ino), store)
_STORE_UNCHANGED = object()


def _b64u_encode(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def _b64u_decode(text):
    if not isinstance(text, str) or not text or not re.fullmatch(r'[A-Za-z0-9_-]+', text):
        raise ValueError('invalid base64url value')
    pad = '=' * (-len(text) % 4)
    return base64.urlsafe_b64decode(text + pad)


def _hkdf_extract(salt, ikm):
    return hmac.new(salt, ikm, hashlib.sha256).digest()


def _hkdf_expand(prk, info, length):
    out = b''
    block = b''
    counter = 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([counter]), hashlib.sha256).digest()
        out += block
        counter += 1
    return out[:length]


# --- Validation and store ---

def store_path():
    return os.path.join(os.path.dirname(_base.AUTH), 'dashboard-webpush.json')


def sub_id(endpoint):
    return hashlib.sha256(endpoint.encode('utf-8')).hexdigest()[:16]


def endpoint_ok(endpoint):
    if not isinstance(endpoint, str) or not endpoint or len(endpoint) > 2048:
        return False
    if any(ord(c) <= 32 or ord(c) == 127 for c in endpoint):
        return False
    try:
        parsed = urllib.parse.urlsplit(endpoint)
        port = parsed.port
    except ValueError:
        return False
    host = parsed.hostname
    if parsed.scheme != 'https' or parsed.username is not None or parsed.password is not None:
        return False
    if port not in (None, 443) or parsed.fragment:
        return False
    if not parsed.path or not parsed.path.startswith('/'):
        return False
    return bool(host and _APPLE_HOST.fullmatch(host))


def keys_ok(keys):
    if not isinstance(keys, dict) or set(keys) != {'p256dh', 'auth'}:
        return False
    try:
        p256dh = _b64u_decode(keys['p256dh'])
        auth = _b64u_decode(keys['auth'])
        if len(p256dh) != 65 or p256dh[0] != 0x04 or len(auth) != 16:
            return False
        ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), p256dh)
    except ValueError:
        return False
    return True


def _load_raw(path):
    with open(path, encoding='utf-8') as f:
        data = json.load(f)
    return data if isinstance(data, dict) else {}


def _default_store(data):
    out = dict(data) if isinstance(data, dict) else {}
    if not isinstance(out.get('subscriptions'), list):
        out['subscriptions'] = []
    if not isinstance(out.get('vapid'), dict):
        out['vapid'] = {}
    return out


def read_store():
    path = store_path()
    try:
        st = os.stat(path)
        key = (st.st_mtime_ns, st.st_size, st.st_ino)
    except OSError:
        return _default_store({})
    with _STORE_LOCK:
        if _STORE_CACHE[0] != path or _STORE_CACHE[1] != key:
            try:
                _STORE_CACHE[:] = [path, key, _default_store(_load_raw(path))]
            except (OSError, ValueError):
                _STORE_CACHE[:] = [None, None, None]
                return _default_store({})
        return _STORE_CACHE[2]


def change_store(fn):
    path = store_path()
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    with os.fdopen(os.open(path + '.lock', os.O_CREAT | os.O_RDWR, 0o600)) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            store = _default_store(_load_raw(path))
        except (FileNotFoundError, ValueError):
            store = _default_store({})
        out = fn(store)
        if out is _STORE_UNCHANGED:
            return out
        tmp = f'{path}.{os.getpid()}.{threading.get_ident()}.tmp'
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w', encoding='utf-8') as f:
            json.dump(store, f)
        os.replace(tmp, path)
        with _STORE_LOCK:
            _STORE_CACHE[:] = [None, None, None]
    return out


def _generate_vapid():
    priv = ec.generate_private_key(ec.SECP256R1())
    priv_bytes = priv.private_numbers().private_value.to_bytes(32, 'big')
    pub_bytes = priv.public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint
    )
    return {'privateKey': _b64u_encode(priv_bytes), 'publicKey': _b64u_encode(pub_bytes)}


def ensure_vapid():
    vapid = read_store().get('vapid') or {}
    if isinstance(vapid.get('privateKey'), str) and isinstance(vapid.get('publicKey'), str):
        return vapid

    def create(store):
        cur = store.get('vapid') or {}
        if isinstance(cur.get('privateKey'), str) and isinstance(cur.get('publicKey'), str):
            return cur
        made = _generate_vapid()
        store['vapid'] = made
        return made

    return change_store(create)


def vapid_subject():
    import dashboard_server_notes as _notes
    return f'https://github.com/{_notes.plugin_repo()}'


# --- RFC 8291 (aes128gcm) encryption and RFC 8292 (VAPID) signing ---

def encrypt_payload(payload_bytes, p256dh_b64, auth_b64):
    ua_pub_bytes = _b64u_decode(p256dh_b64)
    auth_secret = _b64u_decode(auth_b64)
    ua_pub = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), ua_pub_bytes)
    as_priv = ec.generate_private_key(ec.SECP256R1())
    as_pub_bytes = as_priv.public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint
    )
    ecdh_secret = as_priv.exchange(ec.ECDH(), ua_pub)
    salt = os.urandom(16)
    prk_key = _hkdf_extract(auth_secret, ecdh_secret)
    ikm = _hkdf_expand(prk_key, b'WebPush: info\x00' + ua_pub_bytes + as_pub_bytes, 32)
    prk = _hkdf_extract(salt, ikm)
    cek = _hkdf_expand(prk, b'Content-Encoding: aes128gcm\x00', 16)
    nonce = _hkdf_expand(prk, b'Content-Encoding: nonce\x00', 12)
    padded = payload_bytes + b'\x02'
    ciphertext = AESGCM(cek).encrypt(nonce, padded, None)
    rs = struct.pack('!I', 4096)
    return salt + rs + bytes([len(as_pub_bytes)]) + as_pub_bytes + ciphertext


def vapid_headers(endpoint, priv_b64, pub_b64, subject=None, now=None):
    parsed = urllib.parse.urlsplit(endpoint)
    aud = f'{parsed.scheme}://{parsed.netloc}'
    exp = int(time.time() if now is None else now) + 12 * 3600
    sub = vapid_subject() if subject is None else subject
    header = _b64u_encode(json.dumps({'typ': 'JWT', 'alg': 'ES256'}, separators=(',', ':')).encode('utf-8'))
    claims = _b64u_encode(json.dumps({'aud': aud, 'exp': exp, 'sub': sub}, separators=(',', ':')).encode('utf-8'))
    signing_input = f'{header}.{claims}'.encode('ascii')
    priv_int = int.from_bytes(_b64u_decode(priv_b64), 'big')
    priv = ec.derive_private_key(priv_int, ec.SECP256R1())
    r, s = utils.decode_dss_signature(priv.sign(signing_input, ec.ECDSA(hashes.SHA256())))
    sig = _b64u_encode(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))
    return {'Authorization': f'vapid t={header}.{claims}.{sig}, k={pub_b64}'}


def build_declarative_payload(title, body, navigate, tag):
    return {
        'web_push': 8030,
        'notification': {
            'title': clean_text(title, TITLE_MAX),
            'body': clean_text(body, BODY_MAX),
            'navigate': navigate,
            'tag': tag,
        },
    }


_DEST_TABS = {'live': 'overview', 'queue': 'overview', 'telemetry': 'overview', 'benchmarks': 'bench'}
_DOCK_FILTERS = ('blocked', 'asks', 'held', 'alerts')


def url_for_target(origin, target, repo=None):
    base = origin.rstrip('/') if isinstance(origin, str) and origin.startswith('https://') else ''
    if not isinstance(target, dict):
        return f'{base}/'
    if target.get('kind') == 'dock':
        filt = target.get('filter')
        url = f'{base}/?tab=overview&view=active&dock=open'
        if isinstance(filt, str) and filt in _DOCK_FILTERS:
            return f'{url}&dockFilter={urllib.parse.quote(filt, safe="")}'
        return url
    if target.get('kind') == 'view':
        dest = target.get('dest')
        if dest == 'terminal':
            params = target.get('openParams')
            sid = params.get('session') if isinstance(params, dict) else None
            if isinstance(sid, str) and sid:
                return f'{base}/?tab=terminal&session={urllib.parse.quote(sid, safe="")}'
            return f'{base}/?tab=terminal'
        if isinstance(dest, str) and dest:
            tab = _DEST_TABS.get(dest, dest)
            url = f'{base}/?tab={urllib.parse.quote(tab, safe="")}'
            sub = target.get('sub')
            if isinstance(sub, str) and sub:
                url += f'&view={urllib.parse.quote(sub, safe="")}'
            if isinstance(repo, str) and repo not in ('', 'all', 'default'):
                url += f'&repo={urllib.parse.quote(repo, safe="")}'
            return url
    return f'{base}/'


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_OPENER = urllib.request.build_opener(_NoRedirect)


def _http_post(url, body, headers, timeout=SEND_TIMEOUT_SEC):
    req = urllib.request.Request(url, data=body, headers=headers, method='POST')
    try:
        with _OPENER.open(req, timeout=timeout) as resp:
            text = resp.read(512).decode('utf-8', 'replace').strip()
            return resp.status, text or resp.reason or 'OK'
    except urllib.error.HTTPError as err:
        try:
            text = err.read(512).decode('utf-8', 'replace').strip()
            return err.code, text or err.reason or f'HTTP {err.code}'
        finally:
            err.close()
    except (OSError, ValueError) as exc:
        return 0, str(exc)


# --- Subscription management and background delivery ---

def subscriptions():
    return [s for s in read_store().get('subscriptions', []) if isinstance(s, dict) and endpoint_ok(s.get('endpoint'))]


def has_subscriptions():
    return any(normalize_prefs(s.get('prefs'))['enabled'] for s in subscriptions())


def _terminal_auth_context():
    import dashboard_server_auth as _auth
    import dashboard_server_term_policy as _term_policy
    store = _auth.read_store()
    state = _term_policy.term_policy_state(store, _term_policy.read_term_policy())
    return _auth, store, state


def _terminal_allowed(user, _auth, store, state):
    if not state['enabled']:
        return False
    if state['mode'] == 'local':
        if user == _base.LOCAL:
            return _auth.no_login_here(store)
        return _auth.role_of(store, user) == 'admin'
    if state['mode'] == 'admin-mfa':
        return user == state['owner']
    return False


def _terminal_pref_subscribers():
    return [
        s for s in subscriptions()
        if (p := normalize_prefs(s.get('prefs')))['enabled'] and p['events']['terminal']
    ]


def has_terminal_subscribers():
    subs = _terminal_pref_subscribers()
    if not subs:
        return False
    _auth, store, state = _terminal_auth_context()
    return any(_terminal_allowed(s.get('user'), _auth, store, state) for s in subs)


def wake_sessions():
    PUSH_SERVICE.wake_sessions.set()


def _wake_feed():
    import dashboard_server_feed as _feed
    feed = _feed.FEED[0]
    if feed is not None:
        feed.wake()


def remove_subscription_by_id(sid):
    def drop(store):
        before = len(store['subscriptions'])
        store['subscriptions'] = [s for s in store['subscriptions'] if isinstance(s, dict) and s.get('id') != sid]
        return before - len(store['subscriptions'])

    removed = change_store(drop)
    if removed:
        PUSH_SERVICE.drop_runtime(sid)
        PUSH_SERVICE.wake_sessions.set()
        _wake_feed()
    return bool(removed)


def prune_removed(*, user=None, device=None, all_devices=False, pairs=None):
    """Remove push subscriptions matching a removed user, revoked device(s), or logout (user, device) pairs."""
    removed_ids = []

    def drop(store):
        kept = []
        for s in store['subscriptions']:
            if not isinstance(s, dict):
                continue
            hit = False
            if all_devices:
                hit = True
            elif pairs is not None:
                hit = (s.get('user'), s.get('device')) in pairs
            elif user is not None and s.get('user') == user:
                hit = (device is None) or (device == 'all' and s.get('device') is not None) or (s.get('device') == device)
            elif device is not None and device != 'all':
                hit = s.get('device') == device
            if hit:
                removed_ids.append(s.get('id'))
            else:
                kept.append(s)
        if not removed_ids:
            return _STORE_UNCHANGED
        store['subscriptions'] = kept
        return len(removed_ids)

    change_store(drop)
    for sid in removed_ids:
        PUSH_SERVICE.drop_runtime(sid)
    if removed_ids:
        PUSH_SERVICE.wake_sessions.set()
        _wake_feed()
    return len(removed_ids)


def _extract_panels(panels):
    if not isinstance(panels, dict):
        return None
    return {k: panels[k] for k in PARTS if k in panels}


def _read_sessions():
    import dashboard_server_auth as _auth
    import dashboard_server_term_state as _term_state
    try:
        return _term_state.term_status_read()
    except (_auth.Refused, OSError):
        return None


class PushService:
    def __init__(self):
        self.lock = threading.Lock()
        self.prev_panels = None
        self.prev_sessions = None
        self.seen = {}
        self.viewing = {}  # sub_id -> (session_id, monotonic_at)
        self.queue = queue.Queue()
        self.stopped = threading.Event()
        self.wake_sessions = threading.Event()
        self.timers = set()
        self._sender = None
        self._poller = None

    def start(self):
        with self.lock:
            self.stopped.clear()
            if self._sender is None or not self._sender.is_alive():
                self._sender = threading.Thread(target=self._run_sender, name='webpush-send', daemon=True)
                self._sender.start()
            if self._poller is None or not self._poller.is_alive():
                self._poller = threading.Thread(target=self._run_sessions, name='webpush-sessions', daemon=True)
                self._poller.start()

    def stop(self):
        self.stopped.set()
        self.wake_sessions.set()
        self.queue.put(None)
        with self.lock:
            timers = list(self.timers)
            self.timers.clear()
        for t in timers:
            t.cancel()

    def reset_state(self):
        with self.lock:
            self.prev_panels = None
            self.prev_sessions = None
            self.seen.clear()
            self.viewing.clear()

    def drop_runtime(self, sid):
        with self.lock:
            self.seen.pop(sid, None)
            self.viewing.pop(sid, None)

    def set_viewing(self, sid, session_id):
        with self.lock:
            if session_id:
                self.viewing[sid] = (session_id, time.monotonic())
            else:
                self.viewing.pop(sid, None)

    def _active_session(self, sid):
        rec = self.viewing.get(sid)
        if not rec:
            return None
        session_id, at = rec
        if time.monotonic() - at > VIEWING_TTL_SEC:
            self.viewing.pop(sid, None)
            return None
        return session_id

    def _seen_for(self, sid):
        return self.seen.setdefault(sid, set())

    def _enqueue(self, sub, payload, urgency='normal', attempt=0, category=None):
        self.queue.put({'sub': sub, 'payload': payload, 'urgency': urgency, 'attempt': attempt, 'category': category})

    def on_snapshot(self, panels):
        next_snap = _extract_panels(panels)
        if next_snap is None:
            return
        subs = subscriptions()
        with self.lock:
            prev = self.prev_panels
            next_snap['needs'] = needs_baseline(prev.get('needs') if prev else None, next_snap.get('needs'))
            self.prev_panels = next_snap
            live_ids = {s['id'] for s in subs if s.get('id')}
            for sid in list(self.seen):
                if sid not in live_ids:
                    del self.seen[sid]
            for s in subs:
                rearm_seen(next_snap, self._seen_for(s['id']), prev)
            if prev is None:
                return
            for s in subs:
                prefs = normalize_prefs(s.get('prefs'))
                if not prefs['enabled']:
                    continue
                if not (prefs['events']['needs'] or prefs['events']['suite'] or prefs['events']['idle']):
                    continue
                seen = self._seen_for(s['id'])
                events = diff(prev, next_snap, prefs, seen)
                for ev in events:
                    seen.add(ev['key'])
                    nav = url_for_target(s.get('origin', ''), ev.get('target'), repo=ev.get('repo'))
                    payload = build_declarative_payload(ev['title'], ev['body'], nav, ev['key'])
                    urgency = 'high' if ev['category'] == 'needs' else 'normal'
                    self._enqueue(s, payload, urgency=urgency, category=ev['category'])

    def on_sessions(self, sessions, host_error=None):
        if not isinstance(sessions, list):
            return
        rows = {s['id']: s for s in sessions if _is_obj(s) and isinstance(s.get('id'), str)}
        subs = subscriptions()
        _auth, store, state = _terminal_auth_context()
        with self.lock:
            prev = self.prev_sessions
            if host_error and prev is not None:
                keep_remote_sessions(rows, prev)
            merged = list(rows.values())
            self.prev_sessions = merged
            for s in subs:
                rearm_terminal_seen(merged, self._seen_for(s['id']), prev)
            if prev is None:
                return
            for s in subs:
                prefs = normalize_prefs(s.get('prefs'))
                if not prefs['enabled'] or not prefs['events']['terminal']:
                    continue
                if not _terminal_allowed(s.get('user'), _auth, store, state):
                    continue
                seen = self._seen_for(s['id'])
                active_sid = self._active_session(s['id'])
                events = terminal_diff(prev, merged, prefs, seen, active_sid)
                for ev in events:
                    seen.add(ev['key'])
                    row = rows.get(ev['sessionId'], {})
                    # The detail is of a wait, which can be in another pane than the finished turn.
                    detail = '' if ev.get('done') else clean_text(row.get('agentDetail'))
                    body = ' · '.join(part for part in (ev['body'], detail) if part)
                    nav = url_for_target(s.get('origin', ''), {'kind': 'view', 'dest': 'terminal', 'openParams': {'session': ev['sessionId']}})
                    title, urgency = (('Agent finished its turn', 'normal') if ev.get('done')
                                      else ('Agent waiting for input', 'high'))
                    payload = build_declarative_payload(title, body, nav, ev['key'])
                    self._enqueue(s, payload, urgency=urgency, category='terminal')

    def _deliver_http(self, sub, payload, urgency='normal'):
        vapid = ensure_vapid()
        raw = json.dumps(payload, separators=(',', ':')).encode('utf-8')
        encrypted = encrypt_payload(raw, sub['keys']['p256dh'], sub['keys']['auth'])
        headers = {
            'Content-Type': 'application/notification+json',
            'Content-Encoding': 'aes128gcm',
            'TTL': '86400',
            'Urgency': urgency,
            **vapid_headers(sub['endpoint'], vapid['privateKey'], vapid['publicKey']),
        }
        return _http_post(sub['endpoint'], encrypted, headers, timeout=SEND_TIMEOUT_SEC)

    def send_test(self, sub):
        nav = url_for_target(sub.get('origin', ''), {'kind': 'dock', 'filter': 'all'})
        payload = build_declarative_payload('Conveyor test alert', 'Notifications are working.', nav, f'test:alert:{int(time.time() * 1000)}:info')
        status, message = self._deliver_http(sub, payload, urgency='normal')
        if status in (404, 410):
            remove_subscription_by_id(sub['id'])
        return (200 <= status < 300), status, message

    def _schedule_retry(self, job):
        if self.stopped.is_set():
            return
        retry_job = dict(job, attempt=job['attempt'] + 1)
        timer = None

        def fire():
            with self.lock:
                self.timers.discard(timer)
            if not self.stopped.is_set():
                self.queue.put(retry_job)

        timer = threading.Timer(RETRY_DELAY, fire)
        timer.daemon = True
        with self.lock:
            if self.stopped.is_set():
                return
            self.timers.add(timer)
        timer.start()

    def _live_sub_for_job(self, job):
        queued = job['sub']
        sid = queued.get('id')
        user = queued.get('user')
        device = queued.get('device')
        if not sid:
            return None
        for s in subscriptions():
            if s.get('id') == sid and s.get('user') == user and s.get('device') == device:
                prefs = normalize_prefs(s.get('prefs'))
                if not prefs['enabled']:
                    return None
                category = job.get('category')
                if category in prefs['events'] and not prefs['events'][category]:
                    return None
                if category == 'terminal':
                    _auth, store, state = _terminal_auth_context()
                    if not _terminal_allowed(user, _auth, store, state):
                        return None
                return s
        return None

    def send_one(self, job):
        sub = self._live_sub_for_job(job)
        if sub is None:
            return 0, 'subscription removed'
        sid = sub.get('id')
        status, message = self._deliver_http(sub, job['payload'], urgency=job.get('urgency', 'normal'))
        if 200 <= status < 300:
            return status, message
        if status in (404, 410):
            remove_subscription_by_id(sid)
            return status, message
        if job.get('attempt', 0) == 0:
            self._schedule_retry(job)
            return status, message
        print(f'dashboard: web push failed for {sub.get("user")} ({sid}) after retry: {status or "error"} {clean_text(message, 120)}',
              file=sys.stderr, flush=True)
        return status, message

    def _run_sender(self):
        while not self.stopped.is_set():
            job = self.queue.get()
            if job is None:
                return
            try:
                self.send_one(job)
            except (OSError, ValueError, KeyError, TypeError) as exc:
                print(f'dashboard: web push sender error: {exc}', file=sys.stderr, flush=True)

    def _run_sessions(self):
        while not self.stopped.is_set():
            self.wake_sessions.clear()
            if self.stopped.is_set():
                return
            if not has_terminal_subscribers():
                with self.lock:
                    self.prev_sessions = None
                wait_sec = SESSION_POLL_SEC if _terminal_pref_subscribers() else None
                self.wake_sessions.wait(timeout=wait_sec)
                continue
            data = _read_sessions()
            if isinstance(data, dict) and isinstance(data.get('sessions'), list):
                self.on_sessions(data['sessions'], host_error=data.get('hostError'))
            self.wake_sessions.wait(timeout=SESSION_POLL_SEC)


PUSH_SERVICE = PushService()


# --- HTTP route handlers ---

def _find_owned_sub(store, endpoint, user, device):
    sid = sub_id(endpoint)
    for s in store['subscriptions']:
        if isinstance(s, dict) and s.get('id') == sid and s.get('user') == user and s.get('device') == device:
            return s
    return None


def handle_get(handler, path):
    if path != '/api/push/key':
        return handler.send_error(404)
    if not handler.authed():
        return handler.reply(401, 'log in to use push notifications')
    try:
        vapid = ensure_vapid()
    except OSError as exc:
        return handler.reply(500, f'could not read push key: {exc.strerror or exc}')
    return handler.json_reply(200, {'publicKey': vapid['publicKey']}, {'Cache-Control': 'no-store'})


def handle_post(handler, path):
    if not handler.own_page():
        return handler.send_error(403)
    user = handler.authed()
    if not user:
        return handler.reply(401, 'log in to manage push notifications')
    device = handler.login_device
    body = handler.json_body(PUSH_BODY_LIMIT)
    if body is None:
        return None
    if path == '/api/push/subscribe':
        return _handle_subscribe(handler, body, user, device)
    if path == '/api/push/prefs':
        return _handle_prefs(handler, body, user, device)
    if path == '/api/push/unsubscribe':
        return _handle_unsubscribe(handler, body, user, device)
    if path == '/api/push/test':
        return _handle_test(handler, body, user, device)
    if path == '/api/push/viewing':
        return _handle_viewing(handler, body, user, device)
    return handler.send_error(404)


def _handle_subscribe(handler, body, user, device):
    if set(body) - {'prefs'} != {'endpoint', 'keys'} or not endpoint_ok(body.get('endpoint')) or not keys_ok(body.get('keys')):
        return handler.reply(400, 'invalid push subscription: endpoint must be https on *.push.apple.com with valid P-256 keys')
    endpoint = body['endpoint']
    prefs = normalize_prefs(body.get('prefs'))
    sid = sub_id(endpoint)
    now = _term_stamp()
    origin = handler.headers.get('Origin') or f'https://{handler.headers.get("Host", "")}'

    def upsert(store):
        kept = [s for s in store['subscriptions'] if isinstance(s, dict) and s.get('id') != sid]
        old = next((s for s in store['subscriptions'] if isinstance(s, dict) and s.get('id') == sid), None)
        kept.append({
            'id': sid,
            'endpoint': endpoint,
            'keys': {'p256dh': body['keys']['p256dh'], 'auth': body['keys']['auth']},
            'user': user,
            'device': device,
            'prefs': prefs,
            'origin': origin,
            'created': old.get('created', now) if old else now,
            'updated': now,
        })
        store['subscriptions'] = kept
        return sid

    try:
        ensure_vapid()
        change_store(upsert)
    except OSError as exc:
        return handler.reply(500, f'could not save push subscription: {exc.strerror or exc}')
    PUSH_SERVICE.wake_sessions.set()
    _wake_feed()
    return handler.json_reply(200, {'ok': True, 'id': sid}, {'Cache-Control': 'no-store'})


def _handle_prefs(handler, body, user, device):
    if set(body) != {'endpoint', 'prefs'} or not endpoint_ok(body.get('endpoint')) or not isinstance(body.get('prefs'), dict):
        return handler.reply(400, 'endpoint and prefs object are required')
    endpoint = body['endpoint']
    prefs = normalize_prefs(body['prefs'])

    def update(store):
        sub = _find_owned_sub(store, endpoint, user, device)
        if sub is None:
            return False
        sub['prefs'] = prefs
        sub['updated'] = _term_stamp()
        return True

    try:
        found = change_store(update)
    except OSError as exc:
        return handler.reply(500, f'could not update push settings: {exc.strerror or exc}')
    if not found:
        return handler.reply(404, 'no push subscription for this device')
    PUSH_SERVICE.wake_sessions.set()
    _wake_feed()
    return handler.json_reply(200, {'ok': True}, {'Cache-Control': 'no-store'})


def _handle_unsubscribe(handler, body, user, device):
    if set(body) != {'endpoint'} or not endpoint_ok(body.get('endpoint')):
        return handler.reply(400, 'valid endpoint is required')
    endpoint = body['endpoint']
    sid = sub_id(endpoint)

    def drop(store):
        sub = _find_owned_sub(store, endpoint, user, device)
        if sub is None:
            return _STORE_UNCHANGED
        store['subscriptions'] = [s for s in store['subscriptions'] if isinstance(s, dict) and s.get('id') != sid]
        return True

    try:
        removed = change_store(drop) is True
    except OSError as exc:
        return handler.reply(500, f'could not remove push subscription: {exc.strerror or exc}')
    if removed:
        PUSH_SERVICE.drop_runtime(sid)
        PUSH_SERVICE.wake_sessions.set()
        _wake_feed()
    return handler.json_reply(200, {'ok': True, 'removed': removed}, {'Cache-Control': 'no-store'})


def _handle_test(handler, body, user, device):
    if set(body) != {'endpoint'} or not endpoint_ok(body.get('endpoint')):
        return handler.reply(400, 'valid endpoint is required')
    sub = _find_owned_sub(read_store(), body['endpoint'], user, device)
    if sub is None:
        return handler.reply(404, 'no push subscription for this device')
    try:
        ok, status, message = PUSH_SERVICE.send_test(sub)
    except (OSError, ValueError) as exc:
        return handler.json_reply(502, {'ok': False, 'status': 0, 'message': str(exc)}, {'Cache-Control': 'no-store'})
    return handler.json_reply(200 if status else 502, {'ok': ok, 'status': status, 'message': message}, {'Cache-Control': 'no-store'})


def _handle_viewing(handler, body, user, device):
    if set(body) != {'endpoint', 'sessionId'} or not endpoint_ok(body.get('endpoint')):
        return handler.reply(400, 'endpoint and sessionId are required')
    session_id = body['sessionId']
    if session_id is not None and not (isinstance(session_id, str) and len(session_id) <= 128):
        return handler.reply(400, 'sessionId must be a string or null')
    sub = _find_owned_sub(read_store(), body['endpoint'], user, device)
    if sub is None:
        return handler.reply(404, 'no push subscription for this device')
    PUSH_SERVICE.set_viewing(sub['id'], session_id)
    return handler.json_reply(200, {'ok': True}, {'Cache-Control': 'no-store'})
