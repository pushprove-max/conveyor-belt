# SPDX-License-Identifier: Apache-2.0
"""Unit tests for the outbound Two-Way Connector Hub (dashboard_connectors.py,
dashboard_connectors_store.py, dashboard_connectors_ws.py), ruling provenance via log_ruling(),
and pylib.foreman.tell connector source."""
import importlib
import json
import os
import sqlite3
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh

ds = dh.ds
dc = ds._connectors
dcs = ds._connectors_store
dcw = ds._connectors_ws

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
CONVEYOR = os.path.join(ROOT, 'conveyor')
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
foreman_tell = importlib.import_module('pylib.foreman.tell')

PATCH_SHA_A = 'a' * 40
PATCH_SHA_B = 'b' * 40
CARD_ID = 'c20261231T010000-demo-42'


def _typedstream_body(text):
    """Build a minimal macOS typedstream attributedBody blob containing NSString UTF-8 bytes."""
    raw = text.encode('utf-8')
    if len(raw) < 0x80:
        length = bytes([len(raw)])
    elif len(raw) <= 0xFFFF:
        length = b'\x81' + struct.pack('<H', len(raw))
    else:
        length = b'\x82' + struct.pack('<I', len(raw))
    return b'\x04\x0bstreamtyped\x81\xe8\x03\x84\x01@\x84\x84\x08NSString\x01\x94\x84\x01+' + length + raw + b'\x86\x84'


class _StubWs:
    """In-memory stub WebSocket matching WsClient's send_text/recv_text/close interface."""

    def __init__(self, incoming):
        self.incoming = list(incoming)
        self.sent = []
        self.closed = False

    def send_text(self, text):
        self.sent.append(json.loads(text))

    def recv_text(self, timeout=25.0):
        if self.incoming:
            return json.dumps(self.incoming.pop(0))
        return None

    def close(self):
        self.closed = True


class _StubAdapter(dcw.ConnectorAdapter):
    def __init__(self, name='telegram', label='Telegram'):
        self.name = name
        self.label = label
        self.sent = []
        self.acked = []
        self.check_result = {'ok': True, 'status': 'ok', 'reason': 'ready'}

    def check(self, config):
        return dict(self.check_result)

    def receive(self, config, state, timeout=25.0):
        return []

    def ack(self, config, state, event):
        self.acked.append(event)

    def send(self, config, target, message):
        self.sent.append({'target': target, 'message': message})
        return {'ok': True}


class _FakeHttpHandler:
    def __init__(self, *, user='admin', is_own=True, body=None):
        self.user = user
        self._is_own = is_own
        self._body = body
        self.status = None
        self.body = None
        self.headers = None
        self.errors = []

    def own_page(self):
        return self._is_own

    def authed(self):
        return self.user

    def send_error(self, code):
        self.errors.append(code)
        self.status = code

    def reply(self, code, text, headers=None):
        self.status = code
        self.body = text
        self.headers = headers or {}

    def json_reply(self, code, data, headers=None):
        self.status = code
        self.body = data
        self.headers = headers or {}

    def json_body(self, _limit):
        if not isinstance(self._body, dict):
            self.reply(400, 'object required')
            return None
        return self._body


class ConnectorAdaptersTest(unittest.TestCase):
    def test_telegram_poll_inline_keyboard_ack_and_409_conflict(self):
        """Catches broken Telegram getUpdates parsing, missing inline keyboard/answerCallbackQuery, or hidden 409 conflicts."""
        calls = []

        def fake_http(method, url, *, headers=None, payload=None, timeout=15.0):
            calls.append((method, url, payload))
            if url.endswith('/getUpdates'):
                return 200, {
                    'ok': True,
                    'result': [
                        {
                            'update_id': 10,
                            'message': {'message_id': 1, 'from': {'id': 111}, 'chat': {'id': 222}, 'text': 'status'},
                        },
                        {
                            'update_id': 11,
                            'callback_query': {
                                'id': 'cb-99',
                                'from': {'id': 111},
                                'data': 'cv:token12345678901234',
                                'message': {'message_id': 2, 'chat': {'id': 222}},
                            },
                        },
                    ],
                }, ''
            return 200, {'ok': True, 'result': {'message_id': 3}}, ''

        multipart_calls = []

        def fake_multipart(url, fields, file_name, file_bytes, *, content_type='image/png', **kw):
            multipart_calls.append((url, fields, file_name, file_bytes, content_type))
            return 200, {'ok': True, 'result': {'message_id': 4}}, ''

        adapter = dcw.TelegramAdapter(http_fn=fake_http, multipart_fn=fake_multipart)
        state = {'offset': 5}
        events = adapter.receive({'botToken': 'tok-tg'}, state, timeout=10)
        self.assertEqual(len(events), 2)
        self.assertEqual((events[0]['kind'], events[0]['peer_id'], events[0]['text']), ('message', '111', 'status'))
        self.assertEqual((events[1]['kind'], events[1]['callback_id'], events[1]['callback_data']), ('callback', 'cb-99', 'cv:token12345678901234'))

        adapter.ack({'botToken': 'tok-tg'}, state, events[1])
        self.assertEqual(state['offset'], 12)
        self.assertTrue(any(u.endswith('/answerCallbackQuery') and p['callback_query_id'] == 'cb-99' for _, u, p in calls))

        adapter.send({'botToken': 'tok-tg'}, '222', {'text': 'Approve?', 'buttons': [[{'label': 'Yes', 'data': 'cv:abc'}]]})
        sent_payload = calls[-1][2]
        self.assertEqual(sent_payload['reply_markup']['inline_keyboard'][0][0], {'text': 'Yes', 'callback_data': 'cv:abc'})

        adapter.send({'botToken': 'tok-tg'}, '222', {'text': 'Shot', 'photo_bytes': b'PNGDATA', 'photo_name': 'a.png'})
        self.assertEqual(multipart_calls[0][2], 'a.png')
        self.assertEqual(multipart_calls[0][3], b'PNGDATA')

        conflict = dcw.TelegramAdapter(http_fn=lambda *a, **k: (409, {'ok': False, 'description': 'Conflict'}, ''))
        with self.assertRaises(dcw.ConnectorConflictError):
            conflict.receive({'botToken': 'tok-tg'}, {}, timeout=5)

    def test_slack_socket_mode_wss_envelope_ack_and_missing_wsproto(self):
        """Catches broken Slack Socket Mode envelope parsing/acking, bot-loop filtering, or ungraceful wsproto absence."""
        http_calls = []

        def fake_http(method, url, *, headers=None, payload=None, timeout=15.0):
            http_calls.append((method, url, headers, payload))
            if url.endswith('/apps.connections.open'):
                return 200, {'ok': True, 'url': 'wss://wss-primary.slack.com/link/?ticket=abc'}, ''
            if url.endswith('/auth.test'):
                return 200, {'ok': True, 'user': 'conveyorbot'}, ''
            if url.endswith('/chat.postMessage'):
                return 200, {'ok': True, 'ts': '1.0'}, ''
            return 404, {'ok': False, 'error': 'unknown'}, ''

        ws_stub = _StubWs([
            {
                'type': 'events_api',
                'envelope_id': 'env-1',
                'payload': {
                    'event_id': 'Ev1',
                    'event': {'type': 'message', 'user': 'U123', 'channel': 'D456', 'text': 'pause'},
                },
            },
            {
                'type': 'events_api',
                'envelope_id': 'env-bot',
                'payload': {
                    'event_id': 'EvBot',
                    'event': {'type': 'message', 'bot_id': 'B999', 'user': 'UBOT', 'channel': 'D456', 'text': 'echo'},
                },
            },
            {
                'type': 'interactive',
                'envelope_id': 'env-2',
                'payload': {
                    'user': {'id': 'U123'},
                    'channel': {'id': 'D456'},
                    'actions': [{'action_id': 'a1', 'value': 'cv:tokslack1234567890'}],
                },
            },
        ])
        adapter = dcw.SlackAdapter(http_fn=fake_http, ws_factory=lambda url: ws_stub)
        with mock.patch.object(dcw, 'wsproto_available', return_value=(True, '')), \
                mock.patch.object(dcw, 'require_wsproto', return_value=(object(), object())):
            chk = adapter.check({'botToken': 'xoxb-1', 'appToken': 'xapp-1'})
            self.assertTrue(chk['ok'])
            state = {}
            evs1 = adapter.receive({'botToken': 'xoxb-1', 'appToken': 'xapp-1'}, state)
            self.assertEqual((evs1[0]['kind'], evs1[0]['peer_id'], evs1[0]['text']), ('message', 'U123', 'pause'))
            adapter.ack({}, state, evs1[0])
            self.assertIn({'envelope_id': 'env-1'}, ws_stub.sent)
            # Bot message is ignored and acked without emitting an event.
            self.assertEqual(adapter.receive({'botToken': 'xoxb-1', 'appToken': 'xapp-1'}, state), [])
            self.assertIn({'envelope_id': 'env-bot'}, ws_stub.sent)
            evs2 = adapter.receive({'botToken': 'xoxb-1', 'appToken': 'xapp-1'}, state)
            self.assertEqual((evs2[0]['kind'], evs2[0]['callback_data']), ('callback', 'cv:tokslack1234567890'))
            adapter.send({'botToken': 'xoxb-1', 'appToken': 'xapp-1'}, 'D456', {
                'text': 'Decision', 'buttons': [[{'label': 'Go', 'data': 'cv:123'}]],
            })
            self.assertEqual(http_calls[-1][3]['blocks'][1]['type'], 'actions')

        with mock.patch.object(dcw, 'wsproto_available', return_value=(False, dcw.WS_MISSING_MSG)):
            chk_missing = adapter.check({'botToken': 'xoxb-1', 'appToken': 'xapp-1'})
            self.assertFalse(chk_missing['ok'])
            self.assertEqual(chk_missing['status'], 'wsproto-missing')
            self.assertIn('wsproto', chk_missing['reason'])

    def test_discord_gateway_v10_identify_resume_heartbeat_and_missing_wsproto(self):
        """Catches broken Discord Gateway v10 Hello/Identify/Resume/heartbeat or REST interaction ack."""
        http_calls = []

        def fake_http(method, url, *, headers=None, payload=None, timeout=15.0):
            http_calls.append((method, url, payload))
            if url.endswith('/users/@me'):
                return 200, {'id': '999', 'username': 'conv-bot'}, ''
            return 200, {'id': 'msg-1'}, ''

        clock = [100.0]
        ws_stub = _StubWs([
            {'op': 10, 'd': {'heartbeat_interval': 10000}},
            {'op': 0, 's': 4, 't': 'READY', 'd': {'session_id': 'sess-1', 'resume_gateway_url': 'wss://resume.discord.gg'}},
            {'op': 0, 's': 5, 't': 'MESSAGE_CREATE', 'd': {
                'id': 'm1', 'channel_id': 'C1', 'content': 'resume', 'author': {'id': 'U42', 'bot': False},
            }},
            {'op': 0, 's': 6, 't': 'INTERACTION_CREATE', 'd': {
                'id': 'i1', 'token': 'itok', 'channel_id': 'C1',
                'member': {'user': {'id': 'U42'}}, 'data': {'custom_id': 'cv:disc12345678901234'},
            }},
        ])
        adapter = dcw.DiscordAdapter(http_fn=fake_http, ws_factory=lambda url: ws_stub, clock_fn=lambda: clock[0])
        with mock.patch.object(dcw, 'wsproto_available', return_value=(True, '')), \
                mock.patch.object(dcw, 'require_wsproto', return_value=(object(), object())):
            self.assertTrue(adapter.check({'botToken': 'dtok'})['ok'])
            state = {}
            self.assertEqual(adapter.receive({'botToken': 'dtok'}, state), [])  # Hello -> Identify
            self.assertEqual(ws_stub.sent[-1]['op'], 2)
            self.assertEqual(adapter.receive({'botToken': 'dtok'}, state), [])  # READY
            self.assertEqual(state['session_id'], 'sess-1')
            clock[0] = 115.0  # Heartbeat due
            ev1 = adapter.receive({'botToken': 'dtok'}, state)
            self.assertEqual(ws_stub.sent[-1]['op'], 1)
            self.assertEqual((ev1[0]['kind'], ev1[0]['peer_id'], ev1[0]['text']), ('message', 'U42', 'resume'))
            ev2 = adapter.receive({'botToken': 'dtok'}, state)
            self.assertEqual((ev2[0]['kind'], ev2[0]['callback_data']), ('callback', 'cv:disc12345678901234'))
            adapter.ack({'botToken': 'dtok'}, state, ev2[0])
            self.assertTrue(http_calls[-1][1].endswith('/interactions/i1/itok/callback'))
            adapter.send({'botToken': 'dtok'}, 'C1', {'text': 'Approve', 'buttons': [[{'label': 'OK', 'data': 'cv:x'}]]})
            self.assertEqual(http_calls[-1][2]['components'][0]['type'], 1)

            # Reconnect with existing session_id/seq must emit Resume (op 6), not Identify.
            ws_resume = _StubWs([{'op': 10, 'd': {'heartbeat_interval': 10000}}])
            adapter_r = dcw.DiscordAdapter(http_fn=fake_http, ws_factory=lambda url: ws_resume, clock_fn=lambda: clock[0])
            state.pop('ws', None)
            adapter_r.receive({'botToken': 'dtok'}, state)
            self.assertEqual(ws_resume.sent[0]['op'], 6)
            self.assertEqual(ws_resume.sent[0]['d']['session_id'], 'sess-1')

        with mock.patch.object(dcw, 'wsproto_available', return_value=(False, dcw.WS_MISSING_MSG)):
            chk_missing = adapter.check({'botToken': 'dtok'})
            self.assertFalse(chk_missing['ok'])
            self.assertEqual(chk_missing['status'], 'wsproto-missing')

    def test_imessage_readonly_attributed_body_rejects_sms_and_uses_osascript_argv(self):
        """Catches SMS spoofing, broken attributedBody decoding, shell/AppleScript injection, or missing OS checks."""
        tmp = tempfile.mkdtemp(prefix='connectors-imsg.')
        self.addCleanup(lambda: subprocess.run(['rm', '-rf', tmp], check=False))
        db = os.path.join(tmp, 'chat.db')
        conn = sqlite3.connect(db)
        conn.execute('CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)')
        conn.execute(
            'CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, '
            'attributedBody BLOB, service TEXT, is_from_me INTEGER, handle_id INTEGER)'
        )
        conn.execute("INSERT INTO handle VALUES (1, '+15551234567')")
        conn.execute("INSERT INTO message VALUES (1, 'old', 'old msg', NULL, 'iMessage', 0, 1)")
        conn.commit()
        conn.close()

        osascript_calls = []

        def fake_osascript(argv, *, input_text=None, timeout=15.0):
            osascript_calls.append((argv, input_text))
            return subprocess.CompletedProcess(argv, 0, 'Messages\n', '')

        adapter = dcw.IMessageAdapter(platform='darwin', db_path=db, osascript_fn=fake_osascript)
        self.assertTrue(adapter.check({})['ok'])

        state = {}
        # First poll initializes high-water mark so historical rows are skipped.
        self.assertEqual(adapter.receive({}, state), [])
        self.assertEqual(state['last_rowid'], 1)

        conn = sqlite3.connect(db)
        conn.execute("INSERT INTO message VALUES (2, 'sms-1', 'pause', NULL, 'SMS', 0, 1)")
        conn.execute("INSERT INTO message VALUES (3, 'out-1', 'resume', NULL, 'iMessage', 1, 1)")
        conn.execute(
            "INSERT INTO message VALUES (4, 'im-attr', NULL, ?, 'iMessage', 0, 1)",
            (_typedstream_body('tell foreman check main'),),
        )
        conn.commit()
        conn.close()

        events = adapter.receive({}, state)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]['event_id'], 'imsg:im-attr')
        self.assertEqual(events[0]['text'], 'tell foreman check main')
        adapter.ack({}, state, events[0])
        self.assertEqual(state['last_rowid'], 4)

        evil_peer = '+1" & do shell script "id" & "'
        evil_text = 'hi" ; end tell ; do shell script "whoami"'
        adapter.send({}, evil_peer, {'text': evil_text})
        argv, stdin_script = osascript_calls[-1]
        self.assertEqual(argv, ['osascript', '-', evil_peer, evil_text])
        self.assertEqual(stdin_script, dcw.IMESSAGE_APPLESCRIPT)
        self.assertNotIn(evil_peer, stdin_script)
        self.assertNotIn(evil_text, stdin_script)

        # Non-macOS host check reports unsupported-os clearly.
        linux_adapter = dcw.IMessageAdapter(platform='linux', db_path=db, osascript_fn=fake_osascript)
        self.assertEqual(linux_adapter.check({})['status'], 'unsupported-os')
        # Missing chat.db reports FDA prerequisite clearly.
        fda_adapter = dcw.IMessageAdapter(platform='darwin', db_path=os.path.join(tmp, 'missing.db'), osascript_fn=fake_osascript)
        self.assertEqual(fda_adapter.check({})['status'], 'fda-missing')

    def test_nontext_messages_advance_cursors_and_slack_acks_skipped_message(self):
        """Catches E6: non-text rows/updates stalling IMessageAdapter, TelegramAdapter, or SlackAdapter forever."""
        tmp = tempfile.mkdtemp(prefix='connectors-skip.')
        self.addCleanup(lambda: subprocess.run(['rm', '-rf', tmp], check=False))
        db = os.path.join(tmp, 'chat.db')
        conn = sqlite3.connect(db)
        conn.execute('CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)')
        conn.execute(
            'CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, '
            'attributedBody BLOB, service TEXT, is_from_me INTEGER, handle_id INTEGER)'
        )
        conn.execute("INSERT INTO handle VALUES (1, '+15551234567')")
        conn.execute("INSERT INTO message VALUES (1, 'init', 'hi', NULL, 'iMessage', 0, 1)")
        conn.commit()
        conn.close()

        imsg = dcw.IMessageAdapter(platform='darwin', db_path=db, osascript_fn=lambda argv, **k: subprocess.CompletedProcess(argv, 0, '', ''))
        st = {}
        self.assertEqual(imsg.receive({}, st), [])
        self.assertEqual(st['last_rowid'], 1)

        conn = sqlite3.connect(db)
        # 55 empty/tapback iMessage rows fill LIMIT 50; row 57 is valid text; row 58 is another empty row.
        for i in range(2, 57):
            conn.execute("INSERT INTO message VALUES (?, ?, NULL, NULL, 'iMessage', 0, 1)", (i, f'empty-{i}'))
        conn.execute("INSERT INTO message VALUES (57, 'real-57', 'status', NULL, 'iMessage', 0, 1)")
        conn.execute("INSERT INTO message VALUES (58, 'empty-58', '', NULL, 'iMessage', 0, 1)")
        conn.commit()
        conn.close()

        self.assertEqual(imsg.receive({}, st), [])
        self.assertEqual(st['last_rowid'], 51)  # First page of 50 skipped rows advanced cursor past LIMIT 50.
        evs = imsg.receive({}, st)
        self.assertEqual([e['event_id'] for e in evs], ['imsg:real-57'])
        self.assertEqual(st['last_rowid'], 56)  # Did NOT advance past unacked row 57.
        imsg.ack({}, st, evs[0])
        self.assertEqual(st['last_rowid'], 57)
        self.assertEqual(imsg.receive({}, st), [])
        self.assertEqual(st['last_rowid'], 58)  # Trailing empty row advances on next poll.

        # Telegram: leading non-text photo update advances offset; trailing photo stays unskipped until ack.
        batches = [
            [
                {'update_id': 20, 'message': {'message_id': 1, 'from': {'id': 1}, 'chat': {'id': 2}, 'photo': []}},
                {'update_id': 21, 'edited_message': {'message_id': 1, 'text': 'edit'}},
                {'update_id': 22, 'message': {'message_id': 2, 'from': {'id': 1}, 'chat': {'id': 2}, 'text': 'pause'}},
                {'update_id': 23, 'message': {'message_id': 3, 'from': {'id': 1}, 'chat': {'id': 2}, 'sticker': {}}},
            ],
        ]
        tg = dcw.TelegramAdapter(http_fn=lambda *a, **k: (200, {'ok': True, 'result': batches.pop(0)}, ''))
        tg_state = {'offset': 10}
        tg_evs = tg.receive({'botToken': 'tok'}, tg_state)
        self.assertEqual([e['update_id'] for e in tg_evs], [22])
        self.assertEqual(tg_state['offset'], 22)
        tg.ack({'botToken': 'tok'}, tg_state, tg_evs[0])
        self.assertEqual(tg_state['offset'], 23)

        # Slack: message missing text must still ack envelope_id so Slack stops retrying it.
        ws_stub = _StubWs([
            {'type': 'events_api', 'envelope_id': 'env-notext', 'payload': {'event': {'type': 'message', 'user': 'U1', 'channel': 'D1'}}},
        ])
        slack = dcw.SlackAdapter(http_fn=lambda *a, **k: (200, {'ok': True, 'url': 'wss://wss.slack.com/link/'}, ''), ws_factory=lambda u: ws_stub)
        with mock.patch.object(dcw, 'require_wsproto', return_value=(object(), object())):
            self.assertEqual(slack.receive({'botToken': 'xoxb', 'appToken': 'xapp'}, {}), [])
        self.assertIn({'envelope_id': 'env-notext'}, ws_stub.sent)

    def test_imessage_send_renders_buttons_as_text_tokens_without_duplication(self):
        """Catches E8: IMessageAdapter.send() discarding buttons so iMessage users never receive cv:<token> replies."""
        sent = []
        imsg = dcw.IMessageAdapter(
            platform='darwin',
            osascript_fn=lambda argv, **k: (sent.append(argv) or subprocess.CompletedProcess(argv, 0, '', '')),
        )
        imsg.send({}, '+15551234567', {
            'text': 'Pick one',
            'buttons': [[{'label': 'Fast', 'data': 'cv:tokfast123456789012'}, {'label': 'Safe', 'data': 'cv:toksafe123456789012'}]],
        })
        self.assertIn('Reply cv:tokfast123456789012 for Fast', sent[-1][3])
        self.assertIn('Reply cv:toksafe123456789012 for Safe', sent[-1][3])

        # Do not duplicate a token that is already present in text (e.g. tap-1 confirm prompt).
        imsg.send({}, '+15551234567', {
            'text': 'Confirm Queue.\nReply cv:tokconfirm123456789 or tap Confirm below.',
            'buttons': [[{'label': 'Confirm Queue (abc1234)', 'data': 'cv:tokconfirm123456789'}]],
        })
        self.assertEqual(sent[-1][3].count('cv:tokconfirm123456789'), 1)


class ConnectorHubSecurityAndApiTest(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.clock = [1_700_000_000.0]
        self.stub = _StubAdapter('telegram', 'Telegram')
        self.answers = []
        self.controls = []
        self.tells = []
        self.rulings = []
        self.live_patch = [PATCH_SHA_A]
        self.live_asked = ['2026-12-31T00:00:00Z']
        self.hub = dc.ConnectorHub(
            adapters={'telegram': self.stub, 'slack': _StubAdapter('slack', 'Slack'),
                      'discord': _StubAdapter('discord', 'Discord'), 'imessage': _StubAdapter('imessage', 'iMessage')},
            answer_fn=lambda user, body, *, via=None: (self.answers.append((user, body, via)) or (200, f'recorded via {via}')),
            control_fn=lambda directory, body, user, *, via=None: (self.controls.append((body, user, via)) or (200, 'ok')),
            tell_fn=lambda repo, msg: (self.tells.append((repo, msg)) or (True, 'Sent to Foreman')),
            patch_sha_fn=lambda repo, card: self.live_patch[0],
            shot_fn=lambda repo, card, fname: b'FAKEPNG',
            decision_asked_at_fn=lambda repo, dec_id: self.live_asked[0],
            log_ruling_fn=lambda q, a, u, *, repo=None, via=None: self.rulings.append((q, a, u, repo, via)),
            clock_fn=lambda: self.clock[0],
            directory=dh.F,
        )
        # Ensure test admin user exists in auth store.
        self._orig_store = ds.read_store()
        with mock.patch.object(ds._auth, 'read_store', return_value={'users': {'admin': {'role': 'admin'}, 'member': {'role': 'member'}}}):
            pass

    def _pair_and_enable(self, toggles=None, user='admin', peer='peer-1', chat='chat-1'):
        def update(store):
            e = store['providers']['telegram']
            e['enabled'] = True
            e['defaultRepo'] = 'sample'
            e['origin'] = 'https://board.example.com'
            e['encryptedCreds'] = {'botToken': dcs.encrypt_secret('123456:SECRETTOKEN9999')}
            e['paired'] = {'peerId': peer, 'chatId': chat, 'user': user, 'pairedAt': '2026-12-31T00:00:00Z'}
            if toggles:
                e['toggles'].update(toggles)

        dcs.change_store(update)

    def test_api_auth_masking_store_mode_and_revoke(self):
        """Catches unmasked credentials, missing admin/own_page checks, loose file modes, or live tokens after revoke."""
        with mock.patch.object(dc, 'CONNECTOR_HUB', self.hub), \
                mock.patch.object(ds._auth, 'is_admin', side_effect=lambda u: u == 'admin'):
            # Unauthenticated GET refused (401).
            h_anon = _FakeHttpHandler(user=None)
            dc.handle_get(h_anon, '/api/connectors')
            self.assertEqual(h_anon.status, 401)
            # Non-admin GET refused (403).
            h_mem = _FakeHttpHandler(user='member')
            dc.handle_get(h_mem, '/api/connectors')
            self.assertEqual(h_mem.status, 403)
            # Missing own_page on POST refused (403).
            h_csrf = _FakeHttpHandler(user='admin', is_own=False, body={'provider': 'telegram'})
            dc.handle_post(h_csrf, '/api/connectors/pair')
            self.assertEqual(h_csrf.status, 403)

            # Configure stores encrypted token in 0600 JSON and GET masks it.
            h_cfg = _FakeHttpHandler(user='admin', body={
                'provider': 'telegram',
                'enabled': True,
                'defaultRepo': 'sample',
                'credentials': {'botToken': '123456:MYSECRETTOKEN1234'},
            })
            dc.handle_post(h_cfg, '/api/connectors/configure')
            self.assertEqual(h_cfg.status, 200)
            self.assertEqual(stat.S_IMODE(os.stat(dcs.store_path()).st_mode), 0o600)
            with open(dcs.store_path(), encoding='utf-8') as f:
                raw_json = f.read()
            self.assertNotIn('MYSECRETTOKEN1234', raw_json)

            h_list = _FakeHttpHandler(user='admin')
            dc.handle_get(h_list, '/api/connectors')
            self.assertEqual(h_list.status, 200)
            tg = next(x for x in h_list.body['connectors'] if x['provider'] == 'telegram')
            self.assertTrue(tg['credentials']['botToken']['configured'])
            self.assertEqual(tg['credentials']['botToken']['hint'], '••••1234')
            self.assertFalse(tg['toggles']['directApprovals'])
            self.assertFalse(tg['toggles']['richContent'])
            self.assertNotIn('MYSECRETTOKEN1234', json.dumps(h_list.body))

            # Pair code issued & SQLite mode is 0600; raw code not stored.
            h_pair = _FakeHttpHandler(user='admin', body={'provider': 'telegram'})
            dc.handle_post(h_pair, '/api/connectors/pair')
            self.assertEqual(h_pair.status, 200)
            code = h_pair.body['code']
            self.assertEqual(stat.S_IMODE(os.stat(dcs.db_path()).st_mode), 0o600)
            raw_db = sqlite3.connect(dcs.db_path())
            hashes = [r[0] for r in raw_db.execute('SELECT code_hash FROM pair_codes').fetchall()]
            raw_db.close()
            self.assertNotIn(code, hashes)

            with mock.patch.object(ds._auth, 'read_store', return_value={'users': {'admin': {'role': 'admin'}}}):
                pair_res = self.hub.handle_event('telegram', {
                    'kind': 'message', 'event_id': 'pair-1', 'peer_id': 'p1', 'chat_id': 'c1', 'text': f'pair {code}',
                })
                self.assertTrue(pair_res['ok'])
                # Wrong peer cannot execute commands.
                wrong = self.hub.handle_event('telegram', {
                    'kind': 'message', 'event_id': 'cmd-wrong', 'peer_id': 'evil', 'chat_id': 'c1', 'text': 'pause',
                })
                self.assertEqual(wrong['reason'], 'unpaired-peer')
                # Pending token is invalidated on revoke.
                tok = dcs.issue_action_token(
                    provider='telegram', peer_id='p1', board_user='admin', repo='sample',
                    target_id='dec-1', target_kind='ask', asked_at='2026-12-31T00:00:00Z',
                    action='decision_answer', payload={'answer': 'yes'}, now=self.clock[0],
                )
                h_rev = _FakeHttpHandler(user='admin', body={'provider': 'telegram'})
                dc.handle_post(h_rev, '/api/connectors/revoke')
                self.assertEqual(h_rev.status, 200)
                consumed, err = dcs.consume_action_token(tok, provider='telegram', peer_id='p1', now=self.clock[0])
                self.assertIsNone(consumed)
                self.assertIn('already used', err)

    def test_token_single_use_replay_expiry_reasked_and_role_recheck(self):
        """Catches token replay, expired token acceptance, re-asked decision acceptance, or stale role bypass."""
        self._pair_and_enable({'decisionReplies': True})
        tok = dcs.issue_action_token(
            provider='telegram', peer_id='peer-1', board_user='admin', repo='sample',
            target_id='dec-1', target_kind='ask', asked_at='2026-12-31T00:00:00Z',
            action='decision_answer', payload={'answer': 'ship'}, now=self.clock[0],
        )
        # Raw token is never stored in SQLite.
        conn = sqlite3.connect(dcs.db_path())
        stored_hashes = [r[0] for r in conn.execute('SELECT token_hash FROM action_tokens').fetchall()]
        conn.close()
        self.assertNotIn(tok, stored_hashes)

        with mock.patch.object(ds._auth, 'read_store', return_value={'users': {'admin': {'role': 'admin'}}}):
            ok = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'cb-1', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{tok}',
            })
            self.assertTrue(ok['ok'])
            self.assertEqual(self.answers[0][2], 'Telegram')
            # Replay refused.
            replay = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'cb-2', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{tok}',
            })
            self.assertFalse(replay['ok'])
            self.assertIn('already used', replay['reason'])

            # Expired token refused.
            tok_exp = dcs.issue_action_token(
                provider='telegram', peer_id='peer-1', board_user='admin', repo='sample',
                target_id='dec-2', target_kind='ask', asked_at='2026-12-31T00:00:00Z',
                action='decision_answer', payload={'answer': 'yes'}, now=self.clock[0], ttl_sec=60,
            )
            self.clock[0] += 61
            exp_res = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'cb-3', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{tok_exp}',
            })
            self.assertFalse(exp_res['ok'])
            self.assertIn('expired', exp_res['reason'])

            # Re-asked decision (askedAt mismatch) refused.
            tok_reask = dcs.issue_action_token(
                provider='telegram', peer_id='peer-1', board_user='admin', repo='sample',
                target_id='dec-3', target_kind='ask', asked_at='2026-12-31T00:00:00Z',
                action='decision_answer', payload={'answer': 'yes'}, now=self.clock[0],
            )
            self.live_asked[0] = '2026-12-31T00:05:00Z'
            reask_res = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'cb-4', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{tok_reask}',
            })
            self.assertFalse(reask_res['ok'])
            self.assertEqual(reask_res['reason'], 'stale-asked-at')

        # Demoted/removed user refused on live recheck.
        self._pair_and_enable({'commands': True})
        with mock.patch.object(ds._auth, 'read_store', return_value={'users': {'admin': {'role': 'member'}}}):
            demoted = self.hub.handle_event('telegram', {
                'kind': 'message', 'event_id': 'cmd-demoted', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'text': 'pause',
            })
            self.assertEqual(demoted['reason'], 'not-admin')

    def test_four_toggles_two_tap_approvals_stale_patch_and_tell_foreman(self):
        """Catches broken toggle gating, missing 2-tap confirm, stale patchSha acceptance, E1 decisions vs asks, E2 pipeline release, E7 async enqueue, E8 text tokens, or tell foreman routing."""
        # 1. Minimized notification omits question text & screenshot when richContent is off; decisions (not card asks) drive decisionReplies.
        self._pair_and_enable({'notifications': True, 'richContent': False, 'directApprovals': False})
        base_panels = {'belt': {'data': {'cards': []}}, 'needs': {'data': {'decisions': [], 'cards': {'asks': [], 'waiting': [], 'pipeline': []}}}}
        next_panels = {
            'belt': {'data': {'cards': []}},
            'needs': {'data': {
                'decisions': [{
                    'repo': 'sample', 'id': 'dec-9', 'askedAt': '2026-12-31T00:00:00Z',
                    'question': 'SECRET DECISION TEXT', 'options': ['Fast', 'Safe'],
                    'proposedDefault': 'Safe', 'source': 'main',
                }],
                'cards': {
                    'asks': [{
                        'repo': 'sample', 'card': 'card-ask-1', 'issue': 9, 'title': 'Card ask',
                        'question': 'SECRET CARD ASK TEXT', 'options': ['One', 'Two'],
                        'since': '2026-12-31T00:00:00Z',
                    }],
                    'waiting': [{
                        'repo': 'sample', 'card': CARD_ID, 'issue': 42, 'title': 'UI change',
                        'sentence': 'Header changed', 'shots': [{'file': f'{PATCH_SHA_A}.png'}],
                        'since': '2026-12-31T00:00:00Z',
                    }],
                    'pipeline': [{
                        'repo': 'sample', 'issue': 88, 'title': 'Engine rule',
                        'cost': '1s/card', 'since': '2026-12-31T00:00:00Z',
                    }],
                },
            }},
        }
        self.hub.on_snapshot(base_panels)
        self.hub.on_snapshot(next_panels)
        # E7: on_snapshot only enqueues; nothing sent until drain_deliveries()/sender thread runs.
        self.assertEqual(self.stub.sent, [])
        self.hub.drain_deliveries()
        self.assertEqual(len(self.stub.sent), 4)
        all_min_text = '\n'.join(s['message']['text'] for s in self.stub.sent)
        self.assertNotIn('SECRET DECISION TEXT', all_min_text)
        self.assertNotIn('SECRET CARD ASK TEXT', all_min_text)
        self.assertFalse(any(s['message'].get('photo_bytes') for s in self.stub.sent))
        self.assertFalse(any(s['message'].get('buttons') for s in self.stub.sent))

        # 2. Rich content + decisionReplies + directApprovals emit decision (not card ask) tokens, shot, and approval tokens.
        self.hub.reset_state()
        self.stub.sent.clear()
        self._pair_and_enable({'notifications': True, 'richContent': True, 'decisionReplies': True, 'directApprovals': True, 'commands': True})
        self.hub.on_snapshot(base_panels)
        self.hub.on_snapshot(next_panels)
        self.assertEqual(self.stub.sent, [])
        self.hub.drain_deliveries()
        dec_msg = next(s['message'] for s in self.stub.sent if 'SECRET DECISION TEXT' in s['message']['text'])
        self.assertEqual(len(dec_msg['buttons'][0]), 2)
        ask_msg = next(s['message'] for s in self.stub.sent if 'SECRET CARD ASK TEXT' in s['message']['text'])
        self.assertFalse(ask_msg.get('buttons'))
        wait_msg = next(s['message'] for s in self.stub.sent if s['message'].get('photo_bytes') == b'FAKEPNG')
        self.assertIn('Approve token: cv:', wait_msg['text'])  # E8: included even when richContent is True.
        stage_data = wait_msg['buttons'][0][0]['data']
        pipe_msg = next(s['message'] for s in self.stub.sent if 'Cost to every card: 1s/card' in s['message']['text'])
        self.assertIn('Queue token: cv:', pipe_msg['text'])
        pipe_stage_data = pipe_msg['buttons'][0][0]['data']

        # 3. 2-tap Direct Approval: tap 1 stages confirm token; tap 2 succeeds only if patchSha unchanged.
        with mock.patch.object(ds._auth, 'read_store', return_value={'users': {'admin': {'role': 'admin'}}}):
            tap1 = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'tap-1', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': stage_data,
            })
            self.assertEqual(tap1['action'], 'approve_stage')
            confirm_tok = tap1['confirmToken']
            # Mutate live patchSha before tap 2 -> MUST refuse!
            self.live_patch[0] = PATCH_SHA_B
            stale = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'tap-2-stale', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{confirm_tok}',
            })
            self.assertEqual(stale['reason'], 'stale-patch')
            self.assertEqual(self.controls, [])

            # Fresh 2-tap with matching patchSha approves via control_fn with via='Telegram'.
            stage_tok_2 = dcs.issue_action_token(
                provider='telegram', peer_id='peer-1', board_user='admin', repo='sample',
                target_id=CARD_ID, target_kind='waiting', patch_sha=PATCH_SHA_B,
                action='approve_stage', payload={'approveArg': '42'}, now=self.clock[0],
            )
            t1 = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'tap-1b', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{stage_tok_2}',
            })
            t2 = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'tap-2b', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{t1["confirmToken"]}',
            })
            self.assertTrue(t2['ok'])
            self.assertEqual(self.controls[-1], ({'action': 'approve', 'repo': 'sample', 'args': ['42']}, 'admin', 'Telegram'))

            # E2: 2-tap Direct Approval on a held pipeline item dispatches action='release', not 'approve'.
            pt1 = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'pipe-tap-1', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': pipe_stage_data,
            })
            self.assertEqual(pt1['action'], 'approve_stage')
            self.assertIn('Confirm Queue', self.stub.sent[-1]['message']['text'])
            pt2 = self.hub.handle_event('telegram', {
                'kind': 'callback', 'event_id': 'pipe-tap-2', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'callback_data': f'cv:{pt1["confirmToken"]}',
            })
            self.assertTrue(pt2['ok'])
            self.assertEqual(self.controls[-1], ({'action': 'release', 'repo': 'sample', 'args': ['88']}, 'admin', 'Telegram'))

            # 4. Fixed command grammar: status, pause, resume, push, file <issue>, tell foreman <msg>.
            for i, (text, exp_act) in enumerate([
                ('status', None),
                ('pause', ('pause', [])),
                ('resume', ('resume', [])),
                ('push', ('push-now', [])),
                ('file 77', ('release', ['77'])),
                ('tell foreman watch issue 42', 'tell'),
            ]):
                res = self.hub.handle_event('telegram', {
                    'kind': 'message', 'event_id': f'cmd-{i}', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'text': text,
                })
                self.assertTrue(res['ok'], res)
                if exp_act == 'tell':
                    self.assertEqual(self.tells[-1], ('sample', '[Telegram, admin] watch issue 42'))
                    self.assertEqual(self.rulings[-1][4], 'Telegram')
                elif exp_act is not None:
                    self.assertEqual(self.controls[-1][0]['action'], exp_act[0])
                    self.assertEqual(self.controls[-1][0]['args'], exp_act[1])
                    self.assertEqual(self.controls[-1][2], 'Telegram')

            bad = self.hub.handle_event('telegram', {
                'kind': 'message', 'event_id': 'cmd-bad', 'peer_id': 'peer-1', 'chat_id': 'chat-1', 'text': 'rm -rf /',
            })
            self.assertFalse(bad['ok'])

    def test_log_ruling_via_and_tell_connector_source(self):
        """Catches missing `via` provenance on log_ruling(), record_answer(), run_control(), or rejected `connector` source in tell.py."""
        rid = ds.log_ruling('Board control: approve 42', 'approved', 'admin', repo='sample', via='Discord')
        with open(dh.RULINGS, encoding='utf-8') as f:
            rows = [json.loads(line) for line in f if line.strip()]
        row = next(r for r in rows if r['id'] == rid)
        self.assertEqual(row['source'], 'dashboard')
        self.assertEqual(row['user'], 'admin')
        self.assertEqual(row['via'], 'Discord')

        # Exercise real record_answer(..., via='Telegram') -> log_ruling() handoff.
        ok_run = subprocess.CompletedProcess([], 0, json.dumps({'question': 'Ship release?'}) + '\n', '')
        with mock.patch.object(ds._control, 'record_ledger', return_value='/tmp/ledger.jsonl'), \
                mock.patch.object(ds._control, 'run_script', return_value=ok_run):
            code, msg = ds._handler._answer.record_answer(
                'admin',
                {'id': 'dec-7', 'answer': 'yes', 'askedAt': '2026-12-31T00:00:00Z', 'repo': 'sample'},
                via='Telegram',
            )
        self.assertEqual(code, 200, msg)
        self.assertIn('Answered by admin via Telegram', msg)
        with open(dh.RULINGS, encoding='utf-8') as f:
            ans_row = json.loads([line for line in f if line.strip()][-1])
        self.assertEqual((ans_row['via'], ans_row['user']), ('Telegram', 'admin'))

        # Exercise real run_control(..., via='Slack') -> Handler._dispatch_control() -> log_ruling() handoff.
        with mock.patch.object(ds._auth, 'is_admin', return_value=True):
            code_c, msg_c = ds.run_control(
                dh.F, {'action': 'pause', 'repo': 'sample', 'args': []}, 'admin', via='Slack',
            )
        self.assertEqual(code_c, 200, msg_c)
        with open(dh.RULINGS, encoding='utf-8') as f:
            ctl_row = json.loads([line for line in f if line.strip()][-1])
        self.assertEqual((ctl_row['via'], ctl_row['user']), ('Slack', 'admin'))

        # Plain ws:// and embedded credentials must be refused for outbound WSS.
        for bad_url in ('ws://example.com/socket', 'wss://user:pass@example.com/socket', 'wss://example.com/s#frag'):
            with self.assertRaises(dcw.ConnectorError):
                dcw.validate_wss_url(bad_url)

        # Direct test of pylib.foreman.tell with "connector" source.
        written = []
        with mock.patch.object(foreman_tell.common, 'init'), \
                mock.patch.object(foreman_tell.common, 'FD', '/tmp/fd'), \
                mock.patch.object(foreman_tell.common, 'NAME', 'Foreman'), \
                mock.patch.object(foreman_tell.common, 'pending_put', side_effect=lambda t: (written.append(t) or True)), \
                mock.patch.dict(os.environ, {'CONVEYOR_MAIN': dh.HM}):
            rc = foreman_tell.main(['connector', '[Slack, admin] hello\nworld'])
        self.assertEqual(rc, 0)
        self.assertEqual(written, ['Message from a connector: [Slack, admin] hello world\n'])

    def test_default_tell_uses_resolved_foreman_checkout_without_env_mutation(self):
        """Catches E3: _default_tell_fn mutating os.environ or failing on multi-project/remote-SSH hosts."""
        import dashboard_server_term_foreman as term_foreman
        from pylib.foreman import common as foreman_common
        put_calls = []
        sentinel = '/keep/this/main'
        with mock.patch.dict(os.environ, {'CONVEYOR_MAIN': sentinel}), \
                mock.patch.object(term_foreman, '_term_resolve_foreman_checkout', return_value={'foremanDir': '/tmp/fm'}) as res_mock, \
                mock.patch.object(foreman_common, 'pending_put', side_effect=lambda msg, directory=None: (put_calls.append((msg, directory)) or True)):
            ok, msg = dc._default_tell_fn('sample', '[Slack, admin] check\nmain')
            self.assertTrue(ok, msg)
            self.assertEqual(os.environ['CONVEYOR_MAIN'], sentinel)
        res_mock.assert_called_once_with('sample')
        self.assertEqual(put_calls, [('Message from a connector: [Slack, admin] check main\n', '/tmp/fm/pending')])

        with mock.patch.object(term_foreman, '_term_resolve_foreman_checkout', side_effect=ds._auth.Refused('no verified local checkout', 409)):
            ok_fail, err_msg = dc._default_tell_fn('sample', 'hello')
        self.assertFalse(ok_fail)
        self.assertIn('no verified local checkout', err_msg)

    def test_poll_loop_waits_and_skips_redundant_cursor_fsync_on_idle_imessage(self):
        """Catches E5: _poll_loop busy-looping and rewriting/fsyncing dashboard-connectors.json on idle imessage polls."""
        dcs.change_store(lambda st: st['providers']['imessage'].update({
            'enabled': True, 'cursor': {'last_rowid': 10},
        }))
        stub_imsg = _StubAdapter('imessage', 'iMessage')
        stub_imsg.poll_interval_sec = 2.0
        hub = dc.ConnectorHub(adapters={
            'telegram': _StubAdapter('telegram', 'Telegram'),
            'slack': _StubAdapter('slack', 'Slack'),
            'discord': _StubAdapter('discord', 'Discord'),
            'imessage': stub_imsg,
        })
        waits = []
        original_wait = hub.stopped.wait

        def fake_wait(timeout=None):
            waits.append(timeout)
            if len(waits) >= 2:
                hub.stopped.set()
            return hub.stopped.is_set()

        hub.stopped.wait = fake_wait
        with mock.patch.object(dc, 'change_store', wraps=dcs.change_store) as cs_spy:
            hub._poll_loop('imessage')
        self.assertEqual(cs_spy.call_count, 0)
        self.assertEqual(waits, [2.0, 2.0])
        # Restore real method for cleanliness.
        hub.stopped.wait = original_wait

    def test_store_uses_term_stamp_and_imessage_decision_text_tokens(self):
        """Catches E4 (datetime.UTC / duplicated utc_iso) and E8 (missing text decision tokens for iMessage)."""
        self.assertFalse(hasattr(dcs, 'utc_iso'))
        with mock.patch.object(dcs, '_term_stamp', return_value='2099-01-01T00:00:00Z') as stamp_mock:
            _code, exp = dcs.issue_pair_code('telegram', 'admin', now=1_700_000_000.0)
        stamp_mock.assert_called_once()
        self.assertEqual(exp, '2099-01-01T00:00:00Z')

        imsg_stub = _StubAdapter('imessage', 'iMessage')
        imsg_stub.supports_buttons = False
        hub = dc.ConnectorHub(adapters={
            'telegram': _StubAdapter('telegram', 'Telegram'),
            'slack': _StubAdapter('slack', 'Slack'),
            'discord': _StubAdapter('discord', 'Discord'),
            'imessage': imsg_stub,
        })
        dcs.change_store(lambda st: st['providers']['imessage'].update({
            'enabled': True, 'defaultRepo': 'sample', 'origin': 'https://board.example.com',
            'paired': {'peerId': '+15551234567', 'chatId': '+15551234567', 'user': 'admin', 'pairedAt': '2026-12-31T00:00:00Z'},
            'toggles': {'notifications': True, 'richContent': True, 'decisionReplies': True, 'commands': False, 'directApprovals': True},
        }))
        base = {'belt': {'data': {'cards': []}}, 'needs': {'data': {'decisions': [], 'cards': {'asks': [], 'waiting': [], 'pipeline': []}}}}
        nxt = {'belt': {'data': {'cards': []}}, 'needs': {'data': {
            'decisions': [{'repo': 'sample', 'id': 'dec-im', 'askedAt': '2026-12-31T00:00:00Z', 'question': 'Ship?', 'options': ['Yes', 'No']}],
            'cards': {'asks': [], 'waiting': [], 'pipeline': []},
        }}}
        hub.on_snapshot(base)
        hub.on_snapshot(nxt)
        hub.drain_deliveries()
        self.assertEqual(len(imsg_stub.sent), 1)
        txt = imsg_stub.sent[0]['message']['text']
        self.assertIn('Reply cv:', txt)
        self.assertIn('for Yes', txt)
        self.assertIn('for No', txt)

        # Queued delivery is skipped if connector is revoked before sender drains it (E7).
        hub.on_snapshot(base)
        hub.on_snapshot({'belt': {'data': {'cards': []}}, 'needs': {'data': {
            'decisions': [{'repo': 'sample', 'id': 'dec-rev', 'askedAt': '2026-12-31T00:00:01Z', 'question': 'Go?', 'options': ['Yes']}],
            'cards': {'asks': [], 'waiting': [], 'pipeline': []},
        }}})
        dcs.change_store(lambda st: st['providers']['imessage'].update({'paired': None}))
        hub.drain_deliveries()
        self.assertEqual(len(imsg_stub.sent), 1)

    def test_decision_notification_keeps_question_and_tokens_when_cards_none(self):
        """Catches on_snapshot() dropping decision question/tokens via stale needs_baseline() when cards is None, and E1 replacing a None card baseline with {'decisions': ...} so host recovery alerts on pre-existing items."""
        snap_panels = importlib.import_module('pylib.snapshot.panels')
        self._pair_and_enable({'notifications': True, 'richContent': True, 'decisionReplies': True})
        new_dec = {
            'repo': 'sample', 'id': 'dec-offline-1', 'askedAt': '2026-12-31T01:00:00Z',
            'question': 'Deploy despite offline host?', 'options': ['Wait', 'Proceed'],
        }
        existing_ask = {
            'repo': 'sample', 'card': 'card-ask-keep', 'issue': 11, 'title': 'Existing ask',
            'question': 'Keep me', 'since': '2026-12-31T00:00:00Z',
        }
        base = {
            'belt': {'data': {'cards': []}},
            'needs': {'error': None, 'data': {
                'decisions': [],
                'cards': {'asks': [existing_ask], 'waiting': [], 'pipeline': [], 'before': []},
            }},
        }
        offline_needs = snap_panels._panel_needs(
            None, 'host unreachable', {'decisions': [new_dec], 'error': None}, [], [], [], [], [],
        )
        self.assertIsNone(offline_needs['data']['cards'])
        offline = {'belt': {'error': 'host unreachable', 'data': None}, 'needs': offline_needs}
        self.hub.on_snapshot(base)
        prev_needs = self.hub.prev_panels['needs']
        self.hub.on_snapshot(offline)
        self.assertEqual(prev_needs['decisions'], [])
        self.hub.drain_deliveries()
        self.assertEqual(len(self.stub.sent), 1)
        msg = self.stub.sent[0]['message']
        self.assertIn('Deploy despite offline host?', msg['text'])
        self.assertEqual([b['label'] for b in msg['buttons'][0]], ['Wait', 'Proceed'])
        # Recovery with the same decision and existing ask must not re-alert either item.
        recovered = {
            'belt': {'data': {'cards': []}},
            'needs': {'error': None, 'data': {
                'decisions': [new_dec],
                'cards': {'asks': [existing_ask], 'waiting': [], 'pipeline': [], 'before': []},
            }},
        }
        self.hub.on_snapshot(recovered)
        self.hub.drain_deliveries()
        self.assertEqual(len(self.stub.sent), 1)

        # E1: offline startup with cards: None keeps card baseline None until first healthy snapshot.
        self.hub.reset_state()
        self.stub.sent.clear()
        self.hub.on_snapshot({'belt': {'error': 'down', 'data': None}, 'needs': snap_panels._panel_needs(
            None, 'down', {'decisions': [], 'error': None}, [], [], [], [], [],
        )})
        self.assertIsNone(self.hub.prev_panels['needs'])
        self.hub.on_snapshot(offline)
        self.assertIsNone(self.hub.prev_panels['needs'])
        self.hub.drain_deliveries()
        self.assertEqual(len(self.stub.sent), 1)
        self.assertIn('Deploy despite offline host?', self.stub.sent[0]['message']['text'])
        self.assertEqual([b['label'] for b in self.stub.sent[0]['message']['buttons'][0]], ['Wait', 'Proceed'])
        self.hub.on_snapshot(recovered)
        self.hub.drain_deliveries()
        self.assertEqual(len(self.stub.sent), 1)


if __name__ == '__main__':
    unittest.main()
