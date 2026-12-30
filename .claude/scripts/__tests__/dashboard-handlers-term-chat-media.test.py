# SPDX-License-Identifier: Apache-2.0
"""Tests for transcript media extraction, oversized image-record stripping, and GET /api/terms/<id>/chat/media (#4549)."""
import base64
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import urllib.parse
from contextlib import closing
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, ds

PW2 = 'ana horse battery'
PNG_BYTES = (
    b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01'
    b'\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0'
    b'\x00\x00\x03\x01\x01\x00\xc9\xfe\x92\xef\x00\x00\x00\x00IEND\xaeB`\x82'
)
PNG_B64 = base64.b64encode(PNG_BYTES).decode('ascii')


def _audit_rows():
    return [json.loads(line) for line in dh.lines(AU) if line.strip()]


def _ok_tmux(stdout):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


def _pane_line(pane='%1', kind='lane-fast', repo='demo', cli='claude', agent_sid='', tpath='', cwd='/tmp'):
    return f'{pane}\t{kind}\t{repo}\t{cli}\t{agent_sid}\t{tpath}\t\t\t\t{cwd}\t0\n'


def _write_jsonl(path, records):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, 'wb') as f:
        f.writelines((json.dumps(rec, separators=(',', ':')) + '\n').encode('utf-8') for rec in records)


def _fake_wi(root):
    return mock.Mock(
        config_dir=lambda: str(root),
        transcripts=lambda sid, project_dir=None: [str(root / 'projects' / 'p' / f'{sid}.jsonl')],
    )


class TerminalChatMediaTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))

    def _get_media(self, sid, ref, jar=None):
        qs = f'?ref={urllib.parse.quote(ref, safe="")}' if ref is not None else ''
        return dh.get(f'/api/terms/{sid}/chat/media{qs}', jar)

    def test_claude_user_and_tool_images_emit_refs_and_serve_exact_bytes(self):
        # Bug (#4549 D1/D2/D3/D5): Claude image blocks in user messages and tool results were dropped,
        # no /chat/media route served them, and non-image/wrong-session refs lacked 404/403 enforcement.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        tpath_a = self.tmp / 'projects' / 'p' / 'sess-a.jsonl'
        tpath_b = self.tmp / 'projects' / 'p' / 'sess-b.jsonl'
        recs_a = [
            {
                'type': 'user', 'uuid': 'u1', 'timestamp': '2026-12-30T05:00:00Z',
                'message': {'content': [
                    {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                    {'type': 'text', 'text': 'Check this [Image: source: /nonexistent/gone.png]'},
                ]},
            },
            {
                'type': 'assistant', 'uuid': 'a1', 'timestamp': '2026-12-30T05:00:01Z',
                'message': {'content': [
                    {'type': 'tool_use', 'id': 'tu1', 'name': 'Read', 'input': {'file_path': '/nonexistent/gone.png'}},
                ]},
            },
            {
                'type': 'user', 'uuid': 'u2', 'timestamp': '2026-12-30T05:00:02Z',
                'message': {'content': [
                    {'type': 'tool_result', 'tool_use_id': 'tu1', 'content': [
                        {'type': 'text', 'text': 'Screenshot loaded'},
                        {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                    ]},
                ]},
            },
        ]
        recs_b = [recs_a[0]]
        _write_jsonl(tpath_a, recs_a)
        _write_jsonl(tpath_b, recs_b)

        meta_a = _pane_line(agent_sid='sess-a', tpath=str(tpath_a))
        meta_b = _pane_line(agent_sid='sess-b', tpath=str(tpath_b))
        wi = _fake_wi(self.tmp)
        lr = mock.Mock(antigravity_folders=lambda *a: [], rollouts=lambda *a: [])

        with mock.patch.object(ds._term_chat, '_watch_idle_mod', return_value=wi), \
                mock.patch.object(ds._term_chat, '_lane_run_mod', return_value=lr), \
                mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(meta_a + '\n' + 'idle\t\t100\t100\tclaude\t0\t\n')):
            r_chat = dh.get('/api/terms/ct-a/chat?tail=1', jar)
            self.assertEqual(r_chat.status, 200)
            self.assertNotIn(PNG_B64, r_chat.text)
            evs = r_chat.json()['events']
            user_ev = next(e for e in evs if e['kind'] == 'user')
            self.assertEqual(len(user_ev['images']), 1)
            user_img = next(im for im in user_ev['images'] if 'ref' in im)
            self.assertEqual((user_img['mime'], user_img['size']), ('image/png', len(PNG_BYTES)))
            tool_ev = next(e for e in evs if e['kind'] == 'tool')
            self.assertEqual(len(tool_ev['images']), 1)
            tool_ref = tool_ev['images'][0]['ref']

            # D1 / D5: serves exact bytes even though /nonexistent/gone.png is missing.
            r_img = self._get_media('ct-a', user_img['ref'], jar)
            self.assertEqual(r_img.status, 200)
            self.assertEqual(r_img.headers.get('Content-Type'), 'image/png')
            self.assertEqual(r_img.headers.get('X-Content-Type-Options'), 'nosniff')
            self.assertEqual(r_img.headers.get('Cache-Control'), 'no-store')
            self.assertEqual(r_img.body, PNG_BYTES)

            # D2: tool result picture served by ref.
            r_tool_img = self._get_media('ct-a', tool_ref, jar)
            self.assertEqual((r_tool_img.status, r_tool_img.body), (200, PNG_BYTES))

            # D3: text block ref, malformed ref, mid-line offset -> 404; no grant -> 403; unauth -> 401.
            tag_a = user_img['ref'].split(':')[1]
            self.assertEqual(self._get_media('ct-a', f'j:{tag_a}:0:c.1', jar).status, 404)
            self.assertEqual(self._get_media('ct-a', f'j:{tag_a}:5:c.0', jar).status, 404)
            self.assertEqual(self._get_media('ct-a', 'not-a-ref', jar).status, 404)
            self.assertEqual(self._get_media('ct-a', user_img['ref'], None).status, 401)
            self.assertEqual(self._get_media('ct-a', user_img['ref'], ana).status, 403)
            with mock.patch.object(ds, 'term_check_grant', return_value=None):
                self.assertEqual(self._get_media('ct-a', user_img['ref'], jar).status, 403)
            self.assertEqual(self._get_media('ct-a', None, jar).status, 400)

        # D3: session A's ref sent to session B (even with identical byte offset 0 image!) returns 404.
        with mock.patch.object(ds._term_chat, '_watch_idle_mod', return_value=wi), \
                mock.patch.object(ds._term_chat, '_lane_run_mod', return_value=lr), \
                mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(meta_b)):
            self.assertEqual(self._get_media('ct-b', user_img['ref'], jar).status, 404)

        audits = {(r['action'], r.get('result'), r.get('status')) for r in _audit_rows()}
        self.assertIn(('term-chat-media', 'ok', None), audits)
        self.assertIn(('term-chat-media', 'refused', 404), audits)
        self.assertIn(('term-chat-media', 'refused', 403), audits)

    def test_oversized_record_with_picture_is_kept_and_without_picture_is_skipped(self):
        # Bug (#4549 D4): 1.2 MB records with a picture were dropped as "Skipped oversized record".
        big_b64 = base64.b64encode(b'\x89PNG' + b'A' * 950_000).decode('ascii')  # ~1.27 MB base64
        tpath = self.tmp / 'projects' / 'p' / 'big.jsonl'
        _write_jsonl(tpath, [
            {
                'type': 'user', 'uuid': 'u-big', 'timestamp': '2026-12-30T05:00:00Z',
                'message': {'content': [
                    {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': big_b64}},
                    {'type': 'text', 'text': 'Big screenshot attached'},
                ]},
            },
            {
                'type': 'assistant', 'uuid': 'a-big-text',
                'message': {'content': [{'type': 'text', 'text': 'x' * 1_200_000}]},
            },
            {
                'type': 'user', 'uuid': 'u-fake-data',
                'message': {'content': [{'type': 'text', 'text': 'hi', 'data': big_b64}]},
            },
        ])
        records, oversized, _, _ = ds._term_chat_norm._read_jsonl_incremental(
            str(tpath), [str(self.tmp)], 'claude', 'big-s', None, False,
        )
        evs = ds._term_chat_norm._normalize_claude(records, oversized, file_id='big-s')
        users = [e for e in evs if e['kind'] == 'user']
        self.assertEqual(len(users), 1)
        self.assertEqual(users[0]['text'], 'Big screenshot attached')
        self.assertEqual(len(users[0]['images']), 1)
        self.assertEqual(users[0]['images'][0]['mime'], 'image/png')
        self.assertGreater(users[0]['images'][0]['size'], 900_000)
        self.assertNotIn(big_b64[:100], json.dumps(users[0]))
        meta_oversized = [e for e in evs if e.get('metaType') == 'oversized']
        self.assertEqual(len(meta_oversized), 2, 'non-image oversized records (including non-image data key) stay skipped')

        # Decoded image over max_media_bytes marks tooLarge and returns 413 mentioning 25 MiB.
        evs_lim = ds._term_chat_norm._normalize_claude(records, [], file_id='big-s', max_media_bytes=1024)
        self.assertTrue(evs_lim[0]['images'][0]['tooLarge'])
        with self.assertRaises(ValueError) as ctx:
            ds._term_chat_norm.read_chat_media_from_meta(
                {'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'big-s', 'transcriptPath': str(tpath)},
                evs_lim[0]['images'][0]['ref'],
                claude_roots=[str(self.tmp)],
                max_media_bytes=1024,
            )
        self.assertIn('25 MiB', str(ctx.exception))

    def test_codex_opencode_antigravity_and_remote_media_script(self):
        # Bug (#4549): Codex, OpenCode, Antigravity, and remote host-* transcripts dropped or could not serve images.
        # Codex
        cdx_dir = self.tmp / 'codex' / 'sessions' / '2026' / '12' / '30'
        cdx_path = cdx_dir / 'rollout-1.jsonl'
        _write_jsonl(cdx_path, [
            {'type': 'session_meta', 'payload': {'id': 'cdx-1'}},
            {'type': 'response_item', 'payload': {
                'type': 'message', 'role': 'user',
                'content': [
                    {'type': 'input_text', 'text': 'See codex shot'},
                    {'type': 'input_image', 'image_url': f'data:image/png;base64,{PNG_B64}'},
                ],
            }},
        ])
        cdx_meta = {'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cdx-1', 'transcriptPath': str(cdx_path)}
        cdx_res = ds._term_chat_norm.read_chat_from_meta('ct-c', cdx_meta, codex_root=self.tmp / 'codex')
        cdx_ref = next(e for e in cdx_res['events'] if e['kind'] == 'user')['images'][0]['ref']
        self.assertEqual(
            ds._term_chat_norm.read_chat_media_from_meta(cdx_meta, cdx_ref, codex_root=self.tmp / 'codex'),
            ('image/png', PNG_BYTES),
        )

        # OpenCode
        oc_root = self.tmp / 'opencode'
        oc_root.mkdir(parents=True)
        oc_db = oc_root / 'opencode.db'
        with closing(sqlite3.connect(str(oc_db))) as db:
            db.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, time_updated INT)')
            db.execute('CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)')
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m1', 'oc-1', 'user', 1, 100))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-1', 'm1', 0, 'file', None, 100,
                json.dumps({'mime': 'image/png', 'filename': 'shot.png', 'url': f'data:image/png;base64,{PNG_B64}'}),
            ))
            db.commit()
        oc_meta = {'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'oc-1'}
        oc_res = ds._term_chat_norm.read_chat_from_meta('ct-o', oc_meta, opencode_root=oc_root)
        oc_ref = oc_res['events'][0]['images'][0]['ref']
        self.assertEqual(
            ds._term_chat_norm.read_chat_media_from_meta(oc_meta, oc_ref, opencode_root=oc_root),
            ('image/png', PNG_BYTES),
        )

        # Antigravity + remote_script() standalone SSH execution
        agy_root = self.tmp / 'agy'
        agy_path = agy_root / 'brain' / 'agy-1' / '.system_generated' / 'logs' / 'transcript.jsonl'
        _write_jsonl(agy_path, [
            {'step_index': 1, 'step_type': 'user_input', 'content': [
                {'type': 'text', 'text': 'Check agy shot'},
                {'inline_data': {'mime_type': 'image/png', 'data': PNG_B64}},
            ]},
        ])
        agy_meta = {'kind': 'lane-fast', 'cli': 'antigravity', 'agentSessionId': 'agy-1', 'transcriptPath': str(agy_path)}
        agy_res = ds._term_chat_norm.read_chat_from_meta('ct-g', agy_meta, agy_roots=[str(agy_root)])
        agy_ref = agy_res['events'][0]['images'][0]['ref']
        self.assertEqual(
            ds._term_chat_norm.read_chat_media_from_meta(agy_meta, agy_ref, agy_roots=[str(agy_root)]),
            ('image/png', PNG_BYTES),
        )

        # Run remote_script() with action='media' over python3 -IS - (SSH stdin contract).
        claude_root = self.tmp / 'rem-claude'
        rem_tpath = claude_root / 'projects' / 'p' / 'rem-1.jsonl'
        _write_jsonl(rem_tpath, [
            {'type': 'user', 'uuid': 'u1', 'message': {'content': [
                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
            ]}},
        ])
        rem_meta_line = _pane_line(agent_sid='rem-1', tpath=str(rem_tpath))
        rem_env = dict(os.environ, CLAUDE_CONFIG_DIR=str(claude_root))
        rem_res = ds._term_chat_norm.read_chat_from_meta(
            'host-ct-r', {'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'rem-1', 'transcriptPath': str(rem_tpath)},
            claude_roots=[str(claude_root / 'projects')],
        )
        rem_ref = rem_res['events'][0]['images'][0]['ref']
        proc = subprocess.run(
            [sys.executable, '-IS', '-', rem_meta_line, json.dumps({'action': 'media', 'sessionId': 'host-ct-r', 'ref': rem_ref})],
            input=ds._term_chat_norm.remote_script(), capture_output=True, text=True, check=True, env=rem_env,
        )
        head, b64 = proc.stdout.split('\n', 1)
        self.assertEqual(json.loads(head[3:])['mime'], 'image/png')
        self.assertEqual(base64.b64decode(b64), PNG_BYTES)

    def test_remote_route_tail_oversized_picture_only_user_and_agy_tool_result(self):
        # Bug (#4549 E1): GET /api/terms/host-*/chat/media crashed with AttributeError because
        # dashboard_server_term_host.py lacked term_host_capture_chat_media.
        _, jar = dh.login()
        ssh_reply = 'OK ' + json.dumps({'mime': 'image/png', 'size': len(PNG_BYTES)}) + '\n' + PNG_B64
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess(['ssh'], 0, ssh_reply, '')) as run_ssh:
            r_rem = self._get_media('host-ct-1', 'j:a1b2c3d4:0:c.0', jar)
            self.assertEqual((r_rem.status, r_rem.headers.get('Content-Type'), r_rem.body), (200, 'image/png', PNG_BYTES))
            self.assertIn('ops@box.example.com', run_ssh.call_args.args[0])

        # Bug (#4549 E2): ?tail=1 seeked into the middle of a trailing 1.2 MB picture record and dropped it.
        big_b64 = base64.b64encode(b'\x89PNG' + b'B' * 950_000).decode('ascii')
        tail_path = self.tmp / 'projects' / 'p' / 'tail-big.jsonl'
        _write_jsonl(tail_path, [
            {'type': 'user', 'uuid': 'u0', 'message': {'content': 'earlier line'}},
            {
                'type': 'user', 'uuid': 'u-tail', 'timestamp': '2026-12-30T05:00:01Z',
                'message': {'content': [
                    {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': big_b64}},
                    {'type': 'text', 'text': 'Trailing big shot'},
                ]},
            },
        ])
        tail_meta = _pane_line(agent_sid='tail-big', tpath=str(tail_path))
        wi = _fake_wi(self.tmp)
        lr = mock.Mock(antigravity_folders=lambda *a: [], rollouts=lambda *a: [])
        with mock.patch.object(ds._term_chat, '_watch_idle_mod', return_value=wi), \
                mock.patch.object(ds._term_chat, '_lane_run_mod', return_value=lr), \
                mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(tail_meta + '\n' + 'idle\t\t100\t100\tclaude\t0\t\n')):
            r_tail = dh.get('/api/terms/ct-tail/chat?tail=1', jar)
            self.assertEqual(r_tail.status, 200)
            evs = r_tail.json()['events']
            tail_user = next(e for e in evs if e['id'] == 'u-tail:1')
            self.assertEqual(tail_user['text'], 'Trailing big shot')
            self.assertEqual(len(tail_user['images']), 1)
            self.assertEqual(tail_user['images'][0]['mime'], 'image/png')
            self.assertEqual([e for e in evs if e.get('metaType') == 'oversized'], [])

        # Bug (#4549 E3): picture-only user message ([image, [Image: source: ...]]) or image+hook meta
        # attached the transcript ref to a hidden meta event instead of a visible user event.
        pic_only_recs = [
            (0, json.dumps({
                'type': 'user', 'uuid': 'up1', 'timestamp': '2026-12-30T05:00:00Z',
                'message': {'content': [
                    {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                    {'type': 'text', 'text': '[Image: source: /nonexistent/gone.png]'},
                ]},
            }).encode('utf-8')),
            (200, json.dumps({
                'type': 'user', 'uuid': 'up2', 'isMeta': True, 'timestamp': '2026-12-30T05:00:01Z',
                'message': {'content': [
                    {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                    {'type': 'text', 'text': 'PreToolUse hook feedback: note'},
                ]},
            }).encode('utf-8')),
        ]
        po_evs = ds._term_chat_norm._normalize_claude(pic_only_recs, [], file_id='po-1')
        po_users = [e for e in po_evs if e['kind'] == 'user']
        self.assertEqual(len(po_users), 2)
        self.assertEqual(po_users[0]['images'][0]['name'], 'gone.png')
        self.assertTrue(po_users[0]['images'][0]['ref'])
        self.assertTrue(po_users[1]['images'][0]['ref'])
        self.assertEqual([e for e in po_evs if e.get('metaType') == 'image-ref'], [])

        # Bug (#4549 E7): Antigravity tool_result refs from content list/dict or dict output returned 404.
        agy_root = self.tmp / 'agy-e7'
        agy_path = agy_root / 'brain' / 'agy-e7' / '.system_generated' / 'logs' / 'transcript.jsonl'
        _write_jsonl(agy_path, [
            {'step_index': 1, 'step_type': 'tool_result', 'id': 'tr1',
             'content': [{'inline_data': {'mime_type': 'image/png', 'data': PNG_B64}}]},
            {'step_index': 2, 'step_type': 'tool_result', 'id': 'tr2',
             'content': {'inline_data': {'mime_type': 'image/png', 'data': PNG_B64}}},
            {'step_index': 3, 'step_type': 'tool_result', 'id': 'tr3',
             'output': {'inline_data': {'mime_type': 'image/png', 'data': PNG_B64}}},
        ])
        agy_meta = {'kind': 'lane-fast', 'cli': 'antigravity', 'agentSessionId': 'agy-e7', 'transcriptPath': str(agy_path)}
        agy_res = ds._term_chat_norm.read_chat_from_meta('ct-e7', agy_meta, agy_roots=[str(agy_root)])
        tools = [e for e in agy_res['events'] if e['kind'] == 'tool']
        self.assertEqual(len(tools), 3)
        for tl in tools:
            ref = tl['images'][0]['ref']
            self.assertEqual(
                ds._term_chat_norm.read_chat_media_from_meta(agy_meta, ref, agy_roots=[str(agy_root)]),
                ('image/png', PNG_BYTES),
            )
        # Also verify oversized Antigravity dict toolResponse/output/content is recognized as real stripped image.
        for rec in (
            {'step_type': 'tool_result', 'toolResponse': {'inline_data': {'mime_type': 'image/png', 'data': '__cv_b64__:1000:0'}}},
            {'step_type': 'tool_result', 'output': {'inline_data': {'mime_type': 'image/png', 'data': '__cv_b64__:1000:0'}}},
            {'step_type': 'tool_result', 'content': {'inline_data': {'mime_type': 'image/png', 'data': '__cv_b64__:1000:0'}}},
        ):
            self.assertTrue(ds._term_chat_media._record_has_real_stripped_images(json.dumps(rec).encode('utf-8')))

    def test_claude_queued_command_image_ref_and_oversized_stripping(self):
        # Bug (#4571 D2): media reader only checked message.content, so queued_command image refs
        # returned 404 and oversized queued_command image records were dropped.
        big_b64 = base64.b64encode(b'\x89PNG' + b'Q' * 950_000).decode('ascii')
        tpath = self.tmp / 'projects' / 'p' / 'queued-media.jsonl'
        _write_jsonl(tpath, [
            {
                'type': 'attachment', 'uuid': 'q-small', 'timestamp': '2026-12-30T05:00:00Z',
                'attachment': {
                    'type': 'queued_command', 'origin': {'kind': 'human'},
                    'prompt': [
                        {'type': 'text', 'text': 'Small queued pic'},
                        {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                    ],
                },
            },
            {
                'type': 'attachment', 'uuid': 'q-big', 'timestamp': '2026-12-30T05:00:01Z',
                'attachment': {
                    'type': 'queued_command', 'origin': {'kind': 'human'},
                    'prompt': [
                        {'type': 'text', 'text': 'Big queued pic'},
                        {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': big_b64}},
                    ],
                },
            },
        ])
        meta = {'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'qm-1', 'transcriptPath': str(tpath)}
        res = ds._term_chat_norm.read_chat_from_meta('ct-qm', meta, claude_roots=[str(self.tmp)])
        users = [e for e in res['events'] if e['kind'] == 'user']
        self.assertEqual([e['text'] for e in users], ['Small queued pic', 'Big queued pic'])
        self.assertEqual([e for e in res['events'] if e.get('metaType') == 'oversized'], [])
        small_ref = users[0]['images'][0]['ref']
        self.assertEqual(
            ds._term_chat_norm.read_chat_media_from_meta(meta, small_ref, claude_roots=[str(self.tmp)]),
            ('image/png', PNG_BYTES),
        )
        self.assertGreater(users[1]['images'][0]['size'], 900_000)

    def test_queued_command_block_prompts_and_image_dedupe(self):
        # E1/E2: multi-text and text+[Image: source: ...] block prompts must stay one user event,
        # and image blocks plus inlinedImagePaths or duplicate paths/refs must collapse to one picture.
        tpath = self.tmp / 'projects' / 'p' / 'qd-1.jsonl'
        _write_jsonl(tpath, [
            {'type': 'attachment', 'uuid': 'q-blk-img', 'timestamp': '2026-12-30T05:00:01Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [{'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}}],
                            'inlinedImagePaths': ['/tmp/blk-img.png', '/tmp/blk-img.png']}},
            {'type': 'attachment', 'uuid': 'q-two-txt', 'timestamp': '2026-12-30T05:00:02Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [{'type': 'text', 'text': 'Line 1'}, {'type': 'text', 'text': 'Line 2'}]}},
            {'type': 'attachment', 'uuid': 'q-txt-ref', 'timestamp': '2026-12-30T05:00:03Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [
                                {'type': 'text', 'text': 'Check this'},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                                {'type': 'text', 'text': '[Image: source: /tmp/shot-a.png]'},
                            ]}},
            {'type': 'attachment', 'uuid': 'q-ref-txt', 'timestamp': '2026-12-30T05:00:04Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                                {'type': 'text', 'text': '[Image: source: /tmp/shot-b.png]'},
                                {'type': 'text', 'text': 'Check reversed'},
                            ]}},
            {'type': 'attachment', 'uuid': 'q-dup-inlined', 'timestamp': '2026-12-30T05:00:05Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': '', 'inlinedImagePaths': ['/tmp/dup.png', '/tmp/dup.png']}},
            {'type': 'attachment', 'uuid': 'q-dup-ref', 'timestamp': '2026-12-30T05:00:06Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': '[Image: source: /tmp/dup-ref.png]\n[Image: source: /tmp/dup-ref.png]'}},
            {'type': 'attachment', 'uuid': 'q-txt-dup-ref', 'timestamp': '2026-12-30T05:00:07Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': 'With text\n[Image: source: /tmp/dup-tref.png]\n[Image: source: /tmp/dup-tref.png]'}},
        ])
        meta = {'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'qd-1', 'transcriptPath': str(tpath)}
        res = ds._term_chat_norm.read_chat_from_meta('ct-qd', meta, claude_roots=[str(self.tmp)])
        evs = res['events']
        self.assertEqual(
            [(e['id'], e['kind'], e['ts'], e['text']) for e in evs],
            [
                ('q-blk-img:img', 'user', '2026-12-30T05:00:01Z', ''),
                ('q-two-txt:0', 'user', '2026-12-30T05:00:02Z', 'Line 1\nLine 2'),
                ('q-txt-ref:0', 'user', '2026-12-30T05:00:03Z', 'Check this'),
                ('q-ref-txt:1', 'user', '2026-12-30T05:00:04Z', 'Check reversed'),
                ('q-dup-inlined:img', 'user', '2026-12-30T05:00:05Z', ''),
                ('q-dup-ref:0', 'user', '2026-12-30T05:00:06Z', ''),
                ('q-txt-dup-ref:0', 'user', '2026-12-30T05:00:07Z', 'With text'),
            ],
        )
        by_id = {e['id']: e for e in evs}
        for eid, expected_name in (
            ('q-blk-img:img', 'blk-img.png'),
            ('q-txt-ref:0', 'shot-a.png'),
            ('q-ref-txt:1', 'shot-b.png'),
        ):
            self.assertEqual(len(by_id[eid]['images']), 1)
            self.assertEqual(by_id[eid]['images'][0]['name'], expected_name)
            self.assertEqual(
                ds._term_chat_norm.read_chat_media_from_meta(meta, by_id[eid]['images'][0]['ref'], claude_roots=[str(self.tmp)]),
                ('image/png', PNG_BYTES),
            )
        self.assertEqual([im['path'] for im in by_id['q-dup-inlined:img']['images']], ['/tmp/dup.png'])
        self.assertEqual([im['path'] for im in by_id['q-dup-ref:0']['images']], ['/tmp/dup-ref.png'])
        self.assertEqual([im['path'] for im in by_id['q-txt-dup-ref:0']['images']], ['/tmp/dup-tref.png'])

    def test_image_pairing_ignores_format_conversion_and_preserves_order(self):
        # Bug (#4628 D1-D3): _merge_images matched refs and paths by file extension, so a PNG
        # re-encoded by the CLI to JPEG showed twice in Chat.
        jpeg_bytes = b'\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9'
        jpeg_b64 = base64.b64encode(jpeg_bytes).decode('ascii')
        tpath = self.tmp / 'projects' / 'p' / 'conv-1.jsonl'
        _write_jsonl(tpath, [
            # D1: queued_command with 1 JPEG block and 1 .png path (+ imagePasteIds).
            {'type': 'attachment', 'uuid': 'q-jpg-png', 'timestamp': '2026-12-30T06:00:00Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'imagePasteIds': [114],
                            'prompt': [
                                {'type': 'text', 'text': 'Check converted pic'},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
                            ],
                            'inlinedImagePaths': ['/tmp/shot-114.png']}},
            # D2: normal user message with JPEG followed by [Image: source: ...] of a .png file.
            {'type': 'user', 'uuid': 'u-norm-jpg', 'timestamp': '2026-12-30T06:00:01Z',
             'message': {'content': [
                 {'type': 'text', 'text': 'Normal msg'},
                 {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
             ]}},
            {'type': 'user', 'uuid': 'u-norm-src', 'isMeta': True, 'timestamp': '2026-12-30T06:00:02Z',
             'message': {'content': '[Image: source: /tmp/norm.png]'}},
            # D3a: queued_command with 2 pictures, first converted to JPEG and second kept PNG.
            {'type': 'attachment', 'uuid': 'q-two-mix', 'timestamp': '2026-12-30T06:00:03Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'imagePasteIds': [115, 116],
                            'prompt': [
                                {'type': 'text', 'text': 'Two queued'},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                            ],
                            'inlinedImagePaths': ['/tmp/first.png', '/tmp/second.png']}},
            # D3b: normal user message with 2 pictures (JPEG then PNG), paths in separate source records.
            {'type': 'user', 'uuid': 'u-two-mix', 'timestamp': '2026-12-30T06:00:04Z',
             'message': {'content': [
                 {'type': 'text', 'text': 'Two normal'},
                 {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
                 {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
             ]}},
            {'type': 'user', 'uuid': 'u-two-s1', 'isMeta': True, 'timestamp': '2026-12-30T06:00:05Z',
             'message': {'content': '[Image: source: /tmp/alpha.png]'}},
            {'type': 'user', 'uuid': 'u-two-s2', 'isMeta': True, 'timestamp': '2026-12-30T06:00:06Z',
             'message': {'content': '[Image: source: /tmp/beta.png]'}},
            # D3c: paths arrive before refs in the same record (text source lines + image blocks).
            {'type': 'user', 'uuid': 'u-path-first', 'timestamp': '2026-12-30T06:00:07Z',
             'message': {'content': [
                 {'type': 'text', 'text': 'Path first\n[Image: source: /tmp/p1.png]\n[Image: source: /tmp/p2.png]'},
                 {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
                 {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
             ]}},
            # Mismatched counts: 1 JPEG ref + 2 .png paths pairs index 0 and leaves path 1 once.
            {'type': 'attachment', 'uuid': 'q-more-paths', 'timestamp': '2026-12-30T06:00:08Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [
                                {'type': 'text', 'text': 'Extra path'},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
                            ],
                            'inlinedImagePaths': ['/tmp/pair0.png', '/tmp/extra1.png']}},
            # Mismatched counts: 2 refs + 1 .png path pairs index 0 and leaves ref 1 once.
            {'type': 'attachment', 'uuid': 'q-more-refs', 'timestamp': '2026-12-30T06:00:09Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [
                                {'type': 'text', 'text': 'Extra ref'},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                            ],
                            'inlinedImagePaths': ['/tmp/only0.png']}},
            # Two distinct PNGs both remain.
            {'type': 'attachment', 'uuid': 'q-two-png', 'timestamp': '2026-12-30T06:00:10Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [
                                {'type': 'text', 'text': 'Two pngs'},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': PNG_B64}},
                            ],
                            'inlinedImagePaths': ['/tmp/same-a.png', '/tmp/same-b.png']}},
        ])
        meta = {'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'conv-1', 'transcriptPath': str(tpath)}
        res = ds._term_chat_norm.read_chat_from_meta('ct-conv', meta, claude_roots=[str(self.tmp)])
        evs = res['events']
        self.assertEqual([e for e in evs if e.get('metaType') == 'image-ref'], [])
        by_id = {e['id']: e for e in evs}

        for eid, expected in (
            ('q-jpg-png:0', [('image/jpeg', 'shot-114.png')]),
            ('u-norm-jpg:0', [('image/jpeg', 'norm.png')]),
            ('q-two-mix:0', [('image/jpeg', 'first.png'), ('image/png', 'second.png')]),
            ('u-two-mix:0', [('image/jpeg', 'alpha.png'), ('image/png', 'beta.png')]),
            ('u-path-first:0', [('image/jpeg', 'p1.png'), ('image/png', 'p2.png')]),
            ('q-more-refs:0', [('image/jpeg', 'only0.png'), ('image/png', None)]),
            ('q-two-png:0', [('image/png', 'same-a.png'), ('image/png', 'same-b.png')]),
        ):
            imgs = by_id[eid]['images']
            self.assertEqual([(im.get('mime'), im.get('name')) for im in imgs], expected, eid)
            for im in imgs:
                self.assertIn('ref', im, eid)
                self.assertNotIn('path', im, eid)

        self.assertEqual(
            ds._term_chat_norm.read_chat_media_from_meta(meta, by_id['q-jpg-png:0']['images'][0]['ref'],
                                                         claude_roots=[str(self.tmp)]),
            ('image/jpeg', jpeg_bytes),
        )
        mp_imgs = by_id['q-more-paths:0']['images']
        self.assertEqual(len(mp_imgs), 2)
        self.assertEqual((mp_imgs[0].get('mime'), mp_imgs[0].get('name')), ('image/jpeg', 'pair0.png'))
        self.assertEqual(mp_imgs[1].get('path'), '/tmp/extra1.png')

        # OpenCode and Antigravity go through the same shared _merge_images() helper.
        import dashboard_server_term_chat_opencode as oc_mod
        oc_ev = oc_mod._normalize_opencode_message(
            'm-conv', 'user', 1000,
            json.dumps({
                'text': 'Look [Image: source: /tmp/oc.png]',
                'files': [{'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': jpeg_b64}}],
            }),
            file_id='oc-s',
        )
        self.assertEqual([(im.get('mime'), im.get('name')) for im in oc_ev['images']], [('image/jpeg', 'oc.png')])
        self.assertNotIn('path', oc_ev['images'][0])

        agy_evs = ds._term_chat_norm._normalize_antigravity([
            (0, json.dumps({
                'step_index': 1, 'step_type': 'user_input',
                'content': [
                    {'type': 'text', 'text': 'Check [Image: source: /tmp/agy.png]'},
                    {'inline_data': {'mime_type': 'image/jpeg', 'data': jpeg_b64}},
                ],
            }).encode('utf-8')),
        ], [], file_id='agy-s')
        self.assertEqual([(im.get('mime'), im.get('name')) for im in agy_evs[0]['images']], [('image/jpeg', 'agy.png')])
        self.assertNotIn('path', agy_evs[0]['images'][0])


if __name__ == '__main__':
    unittest.main()
