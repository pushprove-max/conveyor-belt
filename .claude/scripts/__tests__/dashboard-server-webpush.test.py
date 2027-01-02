# SPDX-License-Identifier: Apache-2.0
"""Tests for Declarative Web Push (dashboard_server_webpush.py) and shared notification rules parity."""
import base64
import http.server
import io
import json
import os
import stat
import struct
import tempfile
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

ds = dh.ds
wp = ds._webpush
CASES_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'notify-rules-cases.json')
APPLE_EP = 'https://web.push.apple.com/QAbCdEfGhIjKlMnOpQrStUvWxYz'
APPLE_EP_2 = 'https://web.push.apple.com/Z9Y8X7W6V5U4T3S2R1Q0'
ORIGIN = 'https://conveyor.local:8443'


def _b64u(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')


def _b64u_dec(text):
    return base64.urlsafe_b64decode(text + '=' * (-len(text) % 4))


def _make_device_keys():
    priv = ec.generate_private_key(ec.SECP256R1())
    pub = priv.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    auth = os.urandom(16)
    return priv, auth, {'p256dh': _b64u(pub), 'auth': _b64u(auth)}


def _decrypt_aes128gcm(body, ua_priv, auth_secret):
    salt = body[:16]
    _rs = struct.unpack('!I', body[16:20])[0]
    idlen = body[20]
    as_pub_bytes = body[21:21 + idlen]
    ciphertext = body[21 + idlen:]
    ua_pub_bytes = ua_priv.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    as_pub = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), as_pub_bytes)
    ecdh = ua_priv.exchange(ec.ECDH(), as_pub)
    prk_key = wp._hkdf_extract(auth_secret, ecdh)
    ikm = wp._hkdf_expand(prk_key, b'WebPush: info\x00' + ua_pub_bytes + as_pub_bytes, 32)
    prk = wp._hkdf_extract(salt, ikm)
    cek = wp._hkdf_expand(prk, b'Content-Encoding: aes128gcm\x00', 16)
    nonce = wp._hkdf_expand(prk, b'Content-Encoding: nonce\x00', 12)
    padded = AESGCM(cek).decrypt(nonce, ciphertext, None)
    assert padded[-1:] == b'\x02', f'unexpected RFC 8188 padding delimiter: {padded[-1:]!r}'
    return json.loads(padded[:-1].decode('utf-8'))


def _verify_vapid(auth_header):
    assert auth_header.startswith('vapid t='), f'bad VAPID header: {auth_header}'
    rest = auth_header[len('vapid t='):]
    jwt_str, k_part = rest.split(', k=', 1)
    h_b64, c_b64, s_b64 = jwt_str.split('.')
    header = json.loads(_b64u_dec(h_b64))
    claims = json.loads(_b64u_dec(c_b64))
    sig_raw = _b64u_dec(s_b64)
    r = int.from_bytes(sig_raw[:32], 'big')
    s = int.from_bytes(sig_raw[32:], 'big')
    der_sig = utils.encode_dss_signature(r, s)
    pub = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), _b64u_dec(k_part))
    pub.verify(der_sig, f'{h_b64}.{c_b64}'.encode('ascii'), ec.ECDSA(hashes.SHA256()))
    return header, claims


class _AppleStandIn:
    """Local HTTP server acting as Apple's push service (records headers and raw encrypted body)."""

    def __init__(self, status_fn=None):
        self.requests = []
        self.status_fn = status_fn or (lambda _req: (201, 'Created'))
        outer = self

        class _H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get('Content-Length', '0'))
                body = self.rfile.read(length)
                rec = {'path': self.path, 'headers': dict(self.headers), 'body': body}
                outer.requests.append(rec)
                code, msg = outer.status_fn(rec)
                data = msg.encode('utf-8')
                self.send_response(code)
                self.send_header('Content-Type', 'text/plain')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *args):
                pass

        self.server = http.server.HTTPServer(('127.0.0.1', 0), _H)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def http_post(self, _url, body, headers, timeout=10):
        target = f'http://127.0.0.1:{self.port}/push'
        req = wp.urllib.request.Request(target, data=body, headers=headers, method='POST')
        try:
            with wp._OPENER.open(req, timeout=timeout) as resp:
                return resp.status, resp.read(512).decode('utf-8', 'replace').strip()
        except wp.urllib.error.HTTPError as err:
            try:
                return err.code, err.read(512).decode('utf-8', 'replace').strip()
            finally:
                err.close()
        except (OSError, ValueError) as exc:
            return 0, str(exc)

    def close(self):
        self.server.shutdown()
        self.server.server_close()


class _FakeHandler:
    def __init__(self, *, user='alice', device='dev1', origin=ORIGIN, host='conveyor.local:8443', body=None, content_type='application/json'):
        self.user = user
        self.login_device = device
        self.headers = {'Origin': origin, 'Host': host, 'Content-Type': content_type}
        self._body = body
        self.client_address = ('127.0.0.1', 50000)
        self.status = None
        self.reply_body = None
        self.reply_headers = None

    def own_page(self):
        return self.headers.get('Content-Type') == 'application/json' and self.headers.get('Origin') == 'https://' + self.headers.get('Host', '')

    def authed(self):
        return self.user

    def json_body(self, _limit):
        if not isinstance(self._body, dict):
            self.reply(400, 'The request must contain a JSON object.')
            return None
        return self._body

    def json_reply(self, code, data, headers=None):
        self.status = code
        self.reply_body = data
        self.reply_headers = headers or {}

    def reply(self, code, text, headers=None):
        self.status = code
        self.reply_body = text
        self.reply_headers = headers or {}

    def send_error(self, code, message=None, explain=None):
        self.status = code
        self.reply_body = message or f'HTTP {code}'


def _empty_snap():
    return {
        'needs': {'data': {'cards': {'blocked': [], 'asks': [], 'waiting': [], 'before': [], 'pipeline': []}, 'tests': []}},
        'belt': {'data': {'cards': [], 'pushes': []}},
        'release': {'data': {'records': []}},
        'landed': {'data': {'day': '2026-12-30', 'count': 0, 'cards': []}},
        'board': {'data': {'queue': []}},
    }


def _drain_service(svc):
    while not svc.queue.empty():
        job = svc.queue.get_nowait()
        if job is not None:
            svc.send_one(job)


class WebPushRulesParityTest(unittest.TestCase):
    # Bug it catches (#4620): url_for_target emitted /terminal?session= (leaving the Board shell in PWAs), omitted
    # tab=overview/view=active/dockFilter/repo, or mapped non-overview destinations to tab=overview.
    def test_url_for_target_routes_inside_board_shell(self):
        for filt in ('blocked', 'asks', 'held', 'alerts'):
            self.assertEqual(
                wp.url_for_target(ORIGIN, {'kind': 'dock', 'filter': filt}, repo='alpha'),
                f'{ORIGIN}/?tab=overview&view=active&dock=open&dockFilter={filt}',
            )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'dock', 'filter': 'all'}),
            f'{ORIGIN}/?tab=overview&view=active&dock=open',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'dock', 'filter': 'unknown'}),
            f'{ORIGIN}/?tab=overview&view=active&dock=open',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'live', 'sub': 'push'}, repo='alpha'),
            f'{ORIGIN}/?tab=overview&view=push&repo=alpha',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'live', 'sub': 'release'}, repo='my/repo'),
            f'{ORIGIN}/?tab=overview&view=release&repo=my%2Frepo',
        )
        for omit_repo in ('', 'all', 'default', None):
            self.assertEqual(
                wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'live', 'sub': 'active'}, repo=omit_repo),
                f'{ORIGIN}/?tab=overview&view=active',
            )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'terminal', 'openParams': {'session': 'ct/1'}}),
            f'{ORIGIN}/?tab=terminal&session=ct%2F1',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'terminal'}),
            f'{ORIGIN}/?tab=terminal',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'benchmarks', 'sub': 'compare'}, repo='alpha'),
            f'{ORIGIN}/?tab=bench&view=compare&repo=alpha',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'queue', 'sub': 'board'}, repo='beta'),
            f'{ORIGIN}/?tab=overview&view=board&repo=beta',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'telemetry', 'sub': 'health'}),
            f'{ORIGIN}/?tab=overview&view=health',
        )
        self.assertEqual(
            wp.url_for_target(ORIGIN, {'kind': 'view', 'dest': 'plan', 'sub': 'decisions'}, repo='alpha'),
            f'{ORIGIN}/?tab=plan&view=decisions&repo=alpha',
        )
        self.assertEqual(wp.url_for_target(ORIGIN, None), f'{ORIGIN}/')

    # Bug it catches: Python notification rules diverging from ct-notify-rules.js on shared fixture cases.
    def test_shared_rules_cases_match_js(self):
        with open(CASES_PATH, encoding='utf-8') as f:
            cases = json.load(f)
        for c in cases['cleanText']:
            self.assertEqual(wp.clean_text(c['input'], c['max']), c['expected'], c['name'])
        for c in cases['normalizePrefs']:
            self.assertEqual(wp.normalize_prefs(c['input']), c['expected'], c['name'])
        for c in cases['diff']:
            got = wp.diff(c['prev'], c['next'], c['prefs'], set(c['seen']))
            self.assertEqual([e['key'] for e in got], c['expectedKeys'], c['name'])
            self.assertEqual([e['target'] for e in got], c['expectedTargets'], c['name'])
            if 'expectedBodies' in c:
                self.assertEqual([e['body'] for e in got], c['expectedBodies'], c['name'])
            if 'expectedLastBodySuffix' in c:
                self.assertTrue(got[-1]['body'].endswith(c['expectedLastBodySuffix']), c['name'])
        for c in cases['terminalDiff']:
            got = wp.terminal_diff(c['prev'], c['next'], c['prefs'], set(c['seen']), c['active'])
            self.assertEqual([e['key'] for e in got], c['expectedKeys'], c['name'])
            self.assertEqual([e['body'] for e in got], c['expectedBodies'], c['name'])


class WebPushServerTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.auth_path = os.path.join(self.tmp.name, 'dashboard-auth.json')
        self.audit_path = os.path.join(self.tmp.name, 'dashboard-audit.jsonl')
        self.term_policy_path = os.path.join(self.tmp.name, 'dashboard-term.json')
        self.patch_auth = mock.patch.object(ds, 'AUTH', self.auth_path)
        self.patch_audit = mock.patch.object(ds, 'AUDIT', self.audit_path)
        self.patch_term_policy = mock.patch.object(ds, 'TERM_POLICY', self.term_policy_path)
        self.patch_auth.start()
        self.patch_audit.start()
        self.patch_term_policy.start()
        with wp._STORE_LOCK:
            wp._STORE_CACHE[:] = [None, None, None]
        with ds.STORE_LOCK:
            ds.STORE[:] = [None, None]
        with ds.TERM_POLICY_LOCK:
            ds.TERM_POLICY_CACHE[:] = [None, None]
        ds.change_store(lambda store: store['users'].update({
            'alice': {'role': 'admin', 'created': ds.stamp(), 'epoch': 1, 'mfa': False, 'devices': {}},
            'bob': {'role': 'admin', 'created': ds.stamp(), 'epoch': 1, 'mfa': False, 'devices': {}},
            'member': {'role': 'member', 'created': ds.stamp(), 'epoch': 1, 'mfa': False, 'devices': {}},
        }))
        self.svc = wp.PushService()
        self.patch_svc = mock.patch.object(wp, 'PUSH_SERVICE', self.svc)
        self.patch_svc.start()
        self.standin = _AppleStandIn()
        self.patch_http = mock.patch.object(wp, '_http_post', self.standin.http_post)
        self.patch_http.start()

    def tearDown(self):
        self.svc.stop()
        self.standin.close()
        self.patch_http.stop()
        self.patch_svc.stop()
        self.patch_term_policy.stop()
        self.patch_audit.stop()
        self.patch_auth.stop()
        with ds.STORE_LOCK:
            ds.STORE[:] = [None, None]
        with ds.TERM_POLICY_LOCK:
            ds.TERM_POLICY_CACHE[:] = [None, None]
        self.tmp.cleanup()

    def _subscribe(self, endpoint=APPLE_EP, prefs=None, user='alice', device='dev1'):
        priv, auth, keys = _make_device_keys()
        if prefs is None:
            prefs = {'enabled': True, 'events': {'needs': True, 'suite': True, 'idle': True, 'terminal': True}, 'sound': False}
        h = _FakeHandler(user=user, device=device, body={'endpoint': endpoint, 'keys': keys, 'prefs': prefs})
        wp.handle_post(h, '/api/push/subscribe')
        self.assertEqual(h.status, 200, h.reply_body)
        return priv, auth, keys, h.reply_body['id']

    # Bug it catches: waiting terminal session fails to send encrypted Declarative Web Push with valid VAPID signature, or sends before baseline.
    def test_waiting_session_delivers_encrypted_declarative_push_with_valid_vapid(self):
        priv, auth, _keys, _sid = self._subscribe()
        self.assertEqual(stat.S_IMODE(os.stat(wp.store_path()).st_mode), 0o600)
        # First read is baseline and sends nothing.
        self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)
        # Transition from working -> waiting emits exactly one push.
        self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': 'working'}])
        self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': 'waiting', 'agentDetail': 'Allow once'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)
        req = self.standin.requests[0]
        self.assertEqual(req['headers']['Content-Encoding'], 'aes128gcm')
        self.assertEqual(req['headers']['Content-Type'], 'application/notification+json')
        vapid_h, claims = _verify_vapid(req['headers']['Authorization'])
        self.assertEqual(vapid_h, {'typ': 'JWT', 'alg': 'ES256'})
        self.assertEqual(claims['aud'], 'https://web.push.apple.com')
        self.assertTrue(claims['sub'].startswith('https://github.com/'))
        self.assertNotIn('@', claims['sub'])
        self.assertNotIn('mailto:', claims['sub'])
        self.assertGreater(claims['exp'], int(time.time()))
        payload = _decrypt_aes128gcm(req['body'], priv, auth)
        self.assertEqual(payload['web_push'], 8030)
        note = payload['notification']
        self.assertEqual(note['title'], 'Agent waiting for input')
        self.assertEqual(note['body'], 'Build · Allow once')
        self.assertEqual(note['navigate'], f'{ORIGIN}/?tab=terminal&session=ct-1')
        self.assertLessEqual(len(note['title']), 140)
        self.assertLessEqual(len(note['body']), 140)

    # Bug it catches (#4762): a finished turn gives no push, or a second one when it becomes idle or shows again after
    # another pane hid it, or a push for a turn from before the first read or one that is first read as idle.
    def test_finished_turn_pushes_one_time_at_its_end(self):
        priv, auth, _keys, _sid = self._subscribe()

        def read(state, done_at=None, **more):
            self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': state, **more,
                                   **({'agentDoneAt': done_at} if done_at else {}),
                                   **({'agentJustDone': True} if state == 'done' else {})}])

        old, new, late = '2026-12-31T12:00:00Z', '2026-12-31T12:30:00Z', '2026-12-31T12:40:00Z'
        for state, done_at in (('done', old), ('idle', old), ('working', None), ('idle', old), ('working', None)):
            read(state, done_at)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)
        read('done', new)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)
        note = _decrypt_aes128gcm(self.standin.requests[0]['body'], priv, auth)['notification']
        self.assertEqual((note['title'], note['body']), ('Agent finished its turn', 'Build'))
        for state, done_at in (('idle', new), ('working', None), ('idle', new), ('working', None), ('idle', late)):
            read(state, done_at)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)
        # A turn that ended while another pane waits: the wait's reason is not part of the finished turn's text.
        read('waiting', '2026-12-31T12:50:00Z', agentJustDone=True, agentDetail='question')
        _drain_service(self.svc)
        notes = [_decrypt_aes128gcm(r['body'], priv, auth)['notification'] for r in self.standin.requests[1:]]
        self.assertEqual(sorted((n['title'], n['body']) for n in notes),
                         [('Agent finished its turn', 'Build'), ('Agent waiting for input', 'Build · question')])

    # Bug it catches: a turn that ended during a build-host outage gave a push at the first good read, minutes later.
    def test_a_turn_that_ended_during_a_host_outage_gives_no_push(self):
        self._subscribe()

        def read(state, at, now):
            row = ds.term_agent_state('lane-fast', state, '', str(at), 'codex', str(at), now=now,
                                      done_at=str(at) if state == 'done' else '')
            self.svc.on_sessions([{'id': 'host-a', 'label': 'Build', **row}])
            _drain_service(self.svc)
            return row['agentState']

        read('working', 1000, 1000)
        self.svc.on_sessions([], host_error='Host timed out')
        self.assertEqual(read('done', 1100, 1161), 'idle')
        self.assertEqual(len(self.standin.requests), 0)
        # The next turn ends while the host answers, so its push comes.
        self.assertEqual(read('done', 1200, 1210), 'done')
        self.assertEqual(len(self.standin.requests), 1)

    # Bug it catches: Needs you, Suite finished, or Belt idle events fail to push, or a disabled category still pushes.
    def test_needs_suite_idle_events_and_disabled_choice_suppression(self):
        priv, auth, _keys, _sid = self._subscribe()
        base = _empty_snap()
        base['belt']['data']['cards'] = [{'repo': 'alpha', 'card': 'c1', 'landed': False}]
        base['release']['data']['records'] = [{'repo': 'alpha', 'suites': [{'kind': 'release', 'version': '2.0.0', 'state': 'running', 'ended': None}]}]
        self.svc.on_snapshot(base)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

        nxt = _empty_snap()
        nxt['needs']['data']['cards']['blocked'] = [{'repo': 'alpha', 'card': 'c9', 'issue': 9, 'title': 'Blocked card'}]
        nxt['release']['data']['records'] = [{'repo': 'alpha', 'suites': [{'kind': 'release', 'version': '2.0.0', 'state': 'passed', 'ended': '2026-12-30T10:00:00Z'}]}]
        nxt['belt']['data']['cards'] = []
        nxt['landed']['data']['count'] = 2
        self.svc.on_snapshot(nxt)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 3)
        decoded = [_decrypt_aes128gcm(r['body'], priv, auth)['notification'] for r in self.standin.requests]
        titles = [n['title'] for n in decoded]
        self.assertIn('Card blocked in alpha', titles)
        self.assertIn('Release suite passed', titles)
        self.assertIn('Belt is idle', titles)
        self.assertEqual(decoded[0]['navigate'], f'{ORIGIN}/?tab=overview&view=active&dock=open&dockFilter=blocked')
        self.assertEqual(decoded[1]['navigate'], f'{ORIGIN}/?tab=overview&view=release&repo=alpha')
        self.assertEqual(decoded[2]['navigate'], f'{ORIGIN}/?tab=overview&view=active')

        # Turn all choices off: further events emit zero pushes.
        self.standin.requests.clear()
        off_prefs = {'enabled': True, 'events': {'needs': False, 'suite': False, 'idle': False, 'terminal': False}, 'sound': False}
        h = _FakeHandler(body={'endpoint': APPLE_EP, 'prefs': off_prefs})
        wp.handle_post(h, '/api/push/prefs')
        self.assertEqual(h.status, 200)
        nxt2 = _empty_snap()
        nxt2['needs']['data']['cards']['blocked'] = [{'repo': 'alpha', 'card': 'c10', 'issue': 10, 'title': 'Second'}]
        self.svc.on_snapshot(nxt2)
        self.svc.on_sessions([{'id': 'ct-2', 'label': 'Two', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

    # Bug it catches: Board restart sending duplicate pushes for state that existed before the restart.
    def test_restart_sends_nothing_for_preexisting_state(self):
        self._subscribe()
        snap = _empty_snap()
        snap['needs']['data']['cards']['blocked'] = [{'repo': 'alpha', 'card': 'c1', 'issue': 1, 'title': 'Old block'}]
        self.svc.on_snapshot(snap)
        self.svc.on_sessions([{'id': 'ct-1', 'label': 'One', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

        restarted = wp.PushService()
        restarted.on_snapshot(snap)
        restarted.on_sessions([{'id': 'ct-1', 'label': 'One', 'agentState': 'waiting'}])
        _drain_service(restarted)
        self.assertEqual(len(self.standin.requests), 0)

    # Bug it catches: unauthenticated, cross-origin, or non-*.push.apple.com subscriptions being accepted (SSRF/auth bypass).
    def test_refuses_unauthenticated_cross_origin_and_non_apple_endpoints(self):
        _priv, _auth, keys = _make_device_keys()
        no_auth = _FakeHandler(user=None, body={'endpoint': APPLE_EP, 'keys': keys})
        wp.handle_post(no_auth, '/api/push/subscribe')
        self.assertEqual(no_auth.status, 401)

        bad_origin = _FakeHandler(origin='https://evil.example.com', host='conveyor.local:8443', body={'endpoint': APPLE_EP, 'keys': keys})
        wp.handle_post(bad_origin, '/api/push/subscribe')
        self.assertEqual(bad_origin.status, 403)

        for bad_ep in (
            'http://web.push.apple.com/abc',
            'https://push.apple.com/abc',
            'https://example.com/push',
            'https://web.push.apple.com.evil.com/abc',
            'https://127.0.0.1/abc',
            'https://user:pass@web.push.apple.com/abc',
            'https://web.push.apple.com:8443/abc',
            'https://web.push.apple.com/abc#frag',
        ):
            h = _FakeHandler(body={'endpoint': bad_ep, 'keys': keys})
            wp.handle_post(h, '/api/push/subscribe')
            self.assertEqual(h.status, 400, f'should refuse endpoint: {bad_ep}')

    # Bug it catches: 410/404 failing to remove stale subscriptions, or unsubscribe/device-revoke/user-remove leaving subscriptions behind.
    def test_410_404_unsubscribe_and_device_user_removal_delete_subscriptions(self):
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self.standin.status_fn = lambda _req: (410, 'Gone')
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(wp.subscriptions(), [])

        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self.standin.status_fn = lambda _req: (404, 'Not Found')
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-2', 'label': 'Build', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(wp.subscriptions(), [])

        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        unsub = _FakeHandler(user='alice', device='dev1', body={'endpoint': APPLE_EP})
        wp.handle_post(unsub, '/api/push/unsubscribe')
        self.assertEqual(unsub.status, 200)
        self.assertTrue(unsub.reply_body['removed'])
        self.assertEqual(wp.subscriptions(), [])

        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self._subscribe(endpoint=APPLE_EP_2, user='bob', device='dev2')
        wp.prune_removed(user='alice', device='dev1')
        self.assertEqual([s['user'] for s in wp.subscriptions()], ['bob'])
        wp.prune_removed(user='bob')
        self.assertEqual(wp.subscriptions(), [])

        # Verify auth.end_session() removes push subscriptions for the logged-out trusted device.
        dev_token = 'tok-alice-dev1'
        ds.change_store(lambda store: store['users'].update({
            'alice': {
                'role': 'admin', 'created': ds.stamp(), 'epoch': 1, 'mfa': False,
                'devices': {'dev1': {'sha': ds.sha(dev_token), 'label': 'iPhone', 'created': ds.stamp()}},
            },
        }))
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self._subscribe(endpoint=APPLE_EP_2, user='alice', device='dev2')
        with ds.LOGIN:
            gone = ds.end_session({'pp_device': dev_token})
        self.assertEqual(gone, [('alice', 'dev1')])
        self.assertEqual([s['device'] for s in wp.subscriptions()], ['dev2'])

    # Bug it catches: transient push errors failing to retry once after 30s or failing to log once after the retry fails.
    def test_transient_error_retries_once_after_30s_then_logs_one_line(self):
        self._subscribe()
        self.standin.status_fn = lambda _req: (500, 'Internal error')
        captured_timers = []

        class _FakeTimer:
            def __init__(self, delay, fn):
                self.delay = delay
                self.fn = fn
                self.daemon = False
                captured_timers.append(self)

            def start(self):
                pass

            def cancel(self):
                pass

        stderr = io.StringIO()
        with mock.patch.object(wp.threading, 'Timer', _FakeTimer), mock.patch.object(wp.sys, 'stderr', stderr):
            self.svc.on_sessions([])
            self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': 'waiting'}])
            _drain_service(self.svc)
            self.assertEqual(len(self.standin.requests), 1)
            self.assertEqual(len(captured_timers), 1)
            self.assertEqual(captured_timers[0].delay, 30.0)
            self.assertEqual(stderr.getvalue(), '')
            # Fire the single scheduled retry directly without sleeping 30 s.
            captured_timers[0].fn()
            _drain_service(self.svc)
            self.assertEqual(len(self.standin.requests), 2)
            self.assertEqual(len(captured_timers), 1)
            self.assertEqual(len(stderr.getvalue().splitlines()), 1)
            self.assertIn('500', stderr.getvalue())
        self.assertEqual(len(wp.subscriptions()), 1)

    # Bug it catches: pushing a session that is currently open and visible on that same device.
    def test_visible_session_suppresses_push_for_that_device_only(self):
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self._subscribe(endpoint=APPLE_EP_2, user='bob', device='dev2')
        h = _FakeHandler(user='alice', device='dev1', body={'endpoint': APPLE_EP, 'sessionId': 'ct-1'})
        wp.handle_post(h, '/api/push/viewing')
        self.assertEqual(h.status, 200)
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-1', 'label': 'Build', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)

    # Bug it catches: Test alert failing to return the push service's real answer or failing to remove subscription on 410.
    def test_test_alert_returns_push_service_answer_and_removes_on_410(self):
        priv, auth, _keys, _sid = self._subscribe()
        h = _FakeHandler(body={'endpoint': APPLE_EP})
        wp.handle_post(h, '/api/push/test')
        self.assertEqual(h.status, 200)
        self.assertEqual(h.reply_body, {'ok': True, 'status': 201, 'message': 'Created'})
        payload = _decrypt_aes128gcm(self.standin.requests[0]['body'], priv, auth)
        self.assertEqual(payload['notification']['title'], 'Conveyor test alert')

        self.standin.status_fn = lambda _req: (410, 'Gone')
        h2 = _FakeHandler(body={'endpoint': APPLE_EP})
        wp.handle_post(h2, '/api/push/test')
        self.assertEqual(h2.status, 200)
        self.assertEqual(h2.reply_body, {'ok': False, 'status': 410, 'message': 'Gone'})
        self.assertEqual(wp.subscriptions(), [])

    # Bug it catches (E1): terminal push polling or delivery leaking waiting session details to members, non-owner admins, or when terminals are off.
    def test_terminal_push_enforces_terminal_policy_and_admin_authorization(self):
        # Local mode: member subscriber neither wakes terminal polling nor receives pushes.
        self._subscribe(endpoint=APPLE_EP, user='member', device='dev-m')
        self.assertFalse(wp.has_terminal_subscribers())
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-secret', 'label': 'Prod', 'agentState': 'waiting', 'agentDetail': 'secret prompt'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

        # Admin subscriber in local mode receives the waiting alert; member still does not.
        self._subscribe(endpoint=APPLE_EP_2, user='alice', device='dev-a')
        self.assertTrue(wp.has_terminal_subscribers())
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-secret', 'label': 'Prod', 'agentState': 'waiting', 'agentDetail': 'secret prompt'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)

        # Explicit terminals off blocks polling and delivery even for admins.
        self.standin.requests.clear()
        ds.write_term_policy({'mode': 'off', 'updatedAt': ds.stamp()})
        self.assertFalse(wp.has_terminal_subscribers())
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-off', 'label': 'Off', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

        # admin-mfa mode allows only the enrolled owner (not other admins or members).
        priv_a, auth_a, _keys_a, _sid_a = self._subscribe(endpoint=APPLE_EP_2, user='alice', device='dev-a')
        bob_ep = 'https://web.push.apple.com/bob-admin-endpoint'
        self._subscribe(endpoint=bob_ep, user='bob', device='dev-b')
        def _enable_alice_mfa(store):
            ds.set_hash(store, store['users']['alice'], 'correct horse battery')
            store['users']['alice'].update({'mfa': True, 'totp': 'encrypted-totp-token'})

        ds.change_store(_enable_alice_mfa)
        alice_u = ds.read_store()['users']['alice']
        ds.write_term_policy({
            'mode': 'admin-mfa',
            'owner': 'alice',
            'epoch': alice_u['epoch'],
            'mfaDigest': ds.term_mfa_digest(alice_u),
            'origin': ORIGIN,
            'enrolledAt': ds.stamp(),
        })
        self.assertTrue(wp.has_terminal_subscribers())
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-owner', 'label': 'Owner', 'agentState': 'waiting', 'agentDetail': 'approve'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)
        payload = _decrypt_aes128gcm(self.standin.requests[0]['body'], priv_a, auth_a)
        self.assertEqual(payload['notification']['navigate'], f'{ORIGIN}/?tab=terminal&session=ct-owner')

        # If only non-owner admin is subscribed in admin-mfa mode, polling stays off.
        wp.prune_removed(user='alice')
        self.assertFalse(wp.has_terminal_subscribers())

    # Bug it catches (E4): send_one() delivering queued or 30s-retried jobs after the subscription was removed (410, unsubscribe, revoke) or unauthorized.
    def test_send_one_skips_removed_and_unauthorized_queued_and_retried_jobs(self):
        # Two alerts queued for the same subscription; first gets 410 and removes it, so second must not be sent.
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self.standin.status_fn = lambda _req: (410, 'Gone')
        base = _empty_snap()
        base['belt']['data']['cards'] = [{'repo': 'alpha', 'card': 'c1', 'landed': False}]
        self.svc.on_snapshot(base)
        nxt = _empty_snap()
        nxt['needs']['data']['cards']['blocked'] = [{'repo': 'alpha', 'card': 'c9', 'issue': 9, 'title': 'Blocked'}]
        nxt['belt']['data']['cards'] = []
        self.svc.on_snapshot(nxt)
        self.assertEqual(self.svc.queue.qsize(), 2)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)
        self.assertEqual(wp.subscriptions(), [])

        # Transient 500 schedules a retry; unsubscribing before it fires suppresses the retry and logs nothing.
        self.standin.requests.clear()
        self.standin.status_fn = lambda _req: (500, 'Internal error')
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        captured_timers = []

        class _FakeTimer:
            def __init__(self, delay, fn):
                self.delay = delay
                self.fn = fn
                self.daemon = False
                captured_timers.append(self)

            def start(self):
                pass

            def cancel(self):
                pass

        stderr = io.StringIO()
        with mock.patch.object(wp.threading, 'Timer', _FakeTimer), mock.patch.object(wp.sys, 'stderr', stderr):
            self.svc.on_sessions([])
            self.svc.on_sessions([{'id': 'ct-r', 'label': 'Retry', 'agentState': 'waiting'}])
            _drain_service(self.svc)
            self.assertEqual(len(self.standin.requests), 1)
            self.assertEqual(len(captured_timers), 1)
            wp.prune_removed(user='alice', device='dev1')
            captured_timers[0].fn()
            _drain_service(self.svc)
            self.assertEqual(len(self.standin.requests), 1)
            self.assertEqual(stderr.getvalue(), '')

        # Queued terminal job whose user is demoted to member before delivery must not be sent.
        self.standin.requests.clear()
        self.standin.status_fn = lambda _req: (201, 'Created')
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev1')
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-demote', 'label': 'Demote', 'agentState': 'waiting'}])
        self.assertEqual(self.svc.queue.qsize(), 1)
        ds.change_store(lambda store: store['users']['alice'].update({'role': 'member'}))
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

    # Bug it catches (F1): _run_sessions() staying parked forever in wake_sessions.wait() after terminals are disabled or while a subscriber is a member, so policy re-enables (POST /api/terms/policy or CLI terminals) or role promotions (POST /users) never resume polling.
    def test_session_poller_wakes_on_policy_and_role_changes(self):
        class _RouteHandler(_FakeHandler):
            def __init__(self, **kw):
                super().__init__(**kw)
                self.server = type('_Srv', (), {'server_address': ('127.0.0.1', 8443)})()

            def authed(self, store=None):
                return self.user

            def this_device(self, store):
                return True

            def _term_read_json(self, _limit, _action, _user):
                return self._body

            def _term_audit(self, *args, **kwargs):
                pass

        # Give alice a usable password and live session for local terminal policy enrollment.
        ds.change_store(lambda store: ds.set_hash(store, store['users']['alice'], 'correct horse battery'))
        alice_rec = ds.read_store()['users']['alice']
        sess_tok = 'tok-alice-policy'
        self.enterContext(mock.patch.dict(ds.SESSIONS, {
            ds.sha(sess_tok): {'user': 'alice', 'epoch': alice_rec['epoch'], 'device': None, 'exp': time.time() + 3600},
        }))

        def _make_wake_spy(svc):
            timeouts = []
            parked = threading.Event()
            real_wait = svc.wake_sessions.wait

            def spy_wait(timeout=None):
                timeouts.append(timeout)
                parked.set()
                return real_wait(timeout=timeout)

            return timeouts, parked, spy_wait

        # Zero terminal subscribers still parks indefinitely (timeout=None).
        svc_empty = wp.PushService()
        timeouts_empty, parked_empty, spy_empty = _make_wake_spy(svc_empty)
        with mock.patch.object(wp, 'PUSH_SERVICE', svc_empty), mock.patch.object(svc_empty.wake_sessions, 'wait', spy_empty):
            t_empty = threading.Thread(target=svc_empty._run_sessions, daemon=True)
            t_empty.start()
            try:
                self.assertTrue(parked_empty.wait(timeout=2.0))
                self.assertEqual(timeouts_empty[0], None)
            finally:
                svc_empty.stop()
                t_empty.join(timeout=2.0)

        # Admin subscribes while terminals are off: poller must not call _read_sessions, must wait with finite
        # timeout (for cross-process CLI updates), and must wake immediately on POST /api/terms/policy re-enable.
        ds.write_term_policy({'mode': 'off', 'updatedAt': ds.stamp()})
        self._subscribe(endpoint=APPLE_EP, user='alice', device='dev-a')
        polled = threading.Event()
        timeouts, parked, spy_wait = _make_wake_spy(self.svc)

        def fake_read():
            polled.set()
            return {'sessions': [{'id': 'ct-re', 'label': 'Reenabled', 'agentState': 'working'}]}

        with mock.patch.object(wp, '_read_sessions', fake_read), mock.patch.object(self.svc.wake_sessions, 'wait', spy_wait):
            t = threading.Thread(target=self.svc._run_sessions, daemon=True)
            t.start()
            try:
                self.assertTrue(parked.wait(timeout=2.0))
                self.assertFalse(polled.is_set())
                self.assertEqual(timeouts[-1], wp.SESSION_POLL_SEC)

                # Re-enable via POST /api/terms/policy (Handler.terms_policy).
                parked.clear()
                h = _RouteHandler(
                    user='alice',
                    host='127.0.0.1:8443',
                    origin='https://127.0.0.1:8443',
                    body={'mode': 'local', 'owner': 'alice', 'origin': 'https://127.0.0.1:8443'},
                )
                h.headers['Cookie'] = f'pp_session={sess_tok}'
                ds.Handler.terms_policy(h, 'alice', ds.read_store())
                self.assertEqual(h.status, 200, h.reply_body)
                self.assertTrue(polled.wait(timeout=2.0), 'poller did not wake after POST /api/terms/policy re-enable')
                self.assertTrue(parked.wait(timeout=2.0))

                # Disable again via POST /api/terms/policy, verify prev_sessions resets, then re-enable via enroll_terminals().
                polled.clear()
                parked.clear()
                h_off = _RouteHandler(user='alice', host='127.0.0.1:8443', origin='https://127.0.0.1:8443', body={'mode': 'off'})
                h_off.headers['Cookie'] = f'pp_session={sess_tok}'
                ds.Handler.terms_policy(h_off, 'alice', ds.read_store())
                self.assertEqual(h_off.status, 200, h_off.reply_body)
                self.assertTrue(parked.wait(timeout=2.0))
                self.assertIsNone(self.svc.prev_sessions)

                ds.enroll_terminals('local', owner='alice')
                self.assertTrue(polled.wait(timeout=2.0), 'poller did not wake after enroll_terminals() re-enable')
            finally:
                self.svc.stop()
                t.join(timeout=2.0)

        # Member subscribes in local mode: poller waits with finite timeout, then wakes immediately on POST /users role promotion.
        wp.prune_removed(all_devices=True)
        self._subscribe(endpoint=APPLE_EP_2, user='member', device='dev-m')
        svc_role = wp.PushService()
        polled_role = threading.Event()
        timeouts_role, parked_role, spy_role = _make_wake_spy(svc_role)

        def fake_read_role():
            polled_role.set()
            return {'sessions': [{'id': 'ct-role', 'label': 'Promoted', 'agentState': 'working'}]}

        with (
            mock.patch.object(wp, 'PUSH_SERVICE', svc_role),
            mock.patch.object(wp, '_read_sessions', fake_read_role),
            mock.patch.object(svc_role.wake_sessions, 'wait', spy_role),
        ):
            t_role = threading.Thread(target=svc_role._run_sessions, daemon=True)
            t_role.start()
            try:
                self.assertTrue(parked_role.wait(timeout=2.0))
                self.assertFalse(polled_role.is_set())
                self.assertEqual(timeouts_role[-1], wp.SESSION_POLL_SEC)

                h_role = _RouteHandler(user='alice', host='127.0.0.1:8443', origin='https://127.0.0.1:8443')
                body = {'action': 'role', 'user': 'member', 'role': 'admin', 'as': {'user': 'alice', 'created': alice_rec['created']}}
                ds.Handler._change_user(h_role, '/users', 'alice', 'role', body, 'member', 'admin', None)
                self.assertEqual(h_role.status, 200, h_role.reply_body)
                self.assertTrue(polled_role.wait(timeout=2.0), 'poller did not wake after POST /users role promotion')
            finally:
                svc_role.stop()
                t_role.join(timeout=2.0)

    # Bug it catches (F2): _terminal_allowed() treating LOCAL ('this device') as an admin in local mode after noLoginHere is turned off via POST /users, leaking waiting session details to the unauthenticated local subscription.
    def test_local_subscription_blocked_after_no_login_here_disabled(self):
        class _RouteHandler(_FakeHandler):
            def authed(self, store=None):
                return self.user

        # Subscribe as LOCAL ('this device') while noLoginHere is on (default).
        self._subscribe(endpoint=APPLE_EP, user=ds.LOCAL, device=None)
        self.assertTrue(wp.has_terminal_subscribers())
        self.svc.on_sessions([])
        self.svc.on_sessions([{'id': 'ct-local-ok', 'label': 'Local', 'agentState': 'waiting'}])
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 1)

        # Queue a second waiting session alert before noLoginHere is turned off.
        self.standin.requests.clear()
        self.svc.on_sessions([{'id': 'ct-local-ok', 'label': 'Local', 'agentState': 'working'}])
        self.svc.on_sessions([{'id': 'ct-local-queued', 'label': 'Queued', 'agentState': 'waiting', 'agentDetail': 'secret'}])
        self.assertEqual(self.svc.queue.qsize(), 1)

        # Admin turns off "No login on this device" via POST /users (Handler._change_user).
        alice_created = ds.read_store()['users']['alice']['created']
        h_off = _RouteHandler(user='alice')
        body_off = {'action': 'no-login-here', 'on': False, 'as': {'user': 'alice', 'created': alice_created}}
        ds.Handler._change_user(h_off, '/users', 'alice', 'no-login-here', body_off, ds.LOCAL, None, None)
        self.assertEqual(h_off.status, 200, h_off.reply_body)

        # Polling check, queued delivery, and new waiting transitions must all deny LOCAL now.
        self.assertFalse(wp.has_terminal_subscribers())
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)
        self.svc.on_sessions([{'id': 'ct-local-secret', 'label': 'Secret', 'agentState': 'waiting', 'agentDetail': 'secret prompt'}])
        self.assertEqual(self.svc.queue.qsize(), 0)
        _drain_service(self.svc)
        self.assertEqual(len(self.standin.requests), 0)

        # Re-enabling noLoginHere restores LOCAL eligibility and wakes the session poller.
        self.svc.wake_sessions.clear()
        h_on = _RouteHandler(user='alice')
        body_on = {'action': 'no-login-here', 'on': True, 'as': {'user': 'alice', 'created': alice_created}}
        ds.Handler._change_user(h_on, '/users', 'alice', 'no-login-here', body_on, ds.LOCAL, None, None)
        self.assertEqual(h_on.status, 200, h_on.reply_body)
        self.assertTrue(wp.has_terminal_subscribers())
        self.assertTrue(self.svc.wake_sessions.is_set())

    # Bug it catches: Feed.run() staying asleep with zero open pages even when a device holds a push subscription.
    def test_feed_wakes_and_processes_snapshot_for_push_subscriber_without_pages(self):
        data_path = os.path.join(self.tmp.name, 'data.js')
        with open(data_path, 'w', encoding='utf-8') as f:
            f.write('window.DASH = ' + json.dumps({'panels': _empty_snap()}) + ';')
        feed = ds.Feed(self.tmp.name)
        t = threading.Thread(target=feed.run, daemon=True)
        t.start()
        try:
            self._subscribe()
            with mock.patch.object(ds._feed, 'FEED', [feed]):
                feed.wake()
                _ver, data, *_rest = feed.wait(0, 2.0)
                self.assertIsNotNone(data)
                nxt = _empty_snap()
                nxt['needs']['data']['cards']['blocked'] = [{'repo': 'alpha', 'card': 'c77', 'issue': 77, 'title': 'Wake test'}]
                with open(data_path, 'w', encoding='utf-8') as f:
                    f.write('window.DASH = ' + json.dumps({'panels': nxt}) + ';')
                os.utime(data_path, (time.time() + 2, time.time() + 2))
                job = self.svc.queue.get(timeout=2.0)
                self.svc.send_one(job)
                self.assertTrue(self.svc.queue.empty())
                self.assertEqual(len(self.standin.requests), 1)
        finally:
            feed.stop()
            t.join(timeout=2)


if __name__ == '__main__':
    unittest.main()
