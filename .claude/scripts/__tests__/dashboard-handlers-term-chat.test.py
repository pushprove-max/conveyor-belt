# SPDX-License-Identifier: Apache-2.0
"""Tests for GET /api/terms pane/chat identity fields and GET /api/terms/:id/chat incremental normalization."""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, ds

PW2 = 'ana horse battery'
CONVEYOR_DIR = os.path.join(dh.ROOT, 'conveyor')


def audit_rows():
    return [json.loads(line) for line in dh.lines(AU) if line.strip()]


def _jsonl(records):
    return ''.join(json.dumps(r) + '\n' for r in records)


def _ok_tmux(stdout):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


class TerminalChatTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def test_terms_list_reports_pane_id_agent_session_id_and_chat_supported(self):
        # Bug (#4513 D1): GET /api/terms omitted paneId/agentSessionId/chatSupported or misclassified shells vs agents.
        def row(sid, kind, cli='', pane='%1', agent_sid='', fm_sid='', fm_cli='', fm_dir=''):
            cols = [
                sid, '1700000000', '0', kind, 'repo', 'max', sid, cli, '/tmp/ct-1/tmux.sock', '0', '', 'auto',
                'idle', '', '1700000001', 'bash', '1700000001', '', '', '', '', '', '',
                pane, agent_sid, fm_sid, fm_cli, fm_dir,
            ]
            return '\t'.join(cols)

        out = '\n'.join([
            row('fm-codex', 'foreman', 'codex', '%1', '', 'fm-codex-1', 'codex', '/tmp/fd'),
            row('fm-claude', 'foreman', 'claude', '%2', 'claude-s1'),
            row('lf-oc', 'lane-fast', 'opencode', '%3', 'ses_abc'),
            row('lr-agy', 'lane-research', 'antigravity', '%4', 'agy-9'),
            row('lf-sh', 'lane-fast', 'shell-local', '%5'),
            row('sh-loc', 'shell-local', '', '%6'),
            row('sh-ext', 'external', '', '%7'),
            row('sh-fm', 'shell-local', '', '%8', 'fm-opencode-2', 'fm-opencode-2', 'opencode', '/tmp/fd2'),
        ]) + '\n'
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(out)), \
                mock.patch.object(ds._term_host, 'term_host_status_sessions', return_value=([], None)):
            sessions = {s['id']: s for s in dh.get('/api/terms', jar).json()['sessions']}

        for sid, pane, aid in (
            ('fm-codex', '%1', 'fm-codex-1'),
            ('fm-claude', '%2', 'claude-s1'),
            ('lf-oc', '%3', 'ses_abc'),
            ('lr-agy', '%4', 'agy-9'),
            ('sh-fm', '%8', 'fm-opencode-2'),
        ):
            self.assertEqual(sessions[sid]['chatSupported'], True, sid)
            self.assertEqual(sessions[sid]['paneId'], pane, sid)
            self.assertEqual(sessions[sid]['agentSessionId'], aid, sid)
        for sid in ('lf-sh', 'sh-loc', 'sh-ext'):
            self.assertEqual(sessions[sid]['chatSupported'], False, sid)

    def test_chat_endpoint_auth_parity_query_validation_and_remote_dispatch(self):
        # Bug (#4513): /chat diverging from /history auth/policy/grant/audit checks, accepting bad query params,
        # or failing to route host-* sessions through dashboard_server_term_host.
        self.assertEqual(dh.get('/api/terms/ct-1/chat').status, 401)
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        r_chat = dh.get('/api/terms/ct-1/chat', ana)
        r_hist = dh.get('/api/terms/ct-1/history', ana)
        self.assertEqual((r_chat.status, r_chat.headers.get('Cache-Control'), r_chat.text),
                         (r_hist.status, r_hist.headers.get('Cache-Control'), r_hist.text))
        self.assertEqual(dh.get('/api/terms/bad!id/chat', jar).status, 400)
        self.assertEqual(dh.get('/api/terms/ct-1/chat?foo=1', jar).status, 400)
        self.assertEqual(dh.get('/api/terms/ct-1/chat?tail=2', jar).status, 400)
        self.assertEqual(dh.get('/api/terms/ct-1/chat?cursor=bad!tok', jar).status, 400)

        # Remote host-* dispatches through term_host_capture_chat.
        fake_res = {'source': 'claude', 'sessionId': 'host-ct-1', 'paneId': '%2', 'agentSessionId': 's1',
                    'cursor': 'tok', 'reset': False, 'truncated': False, 'events': []}
        with mock.patch.object(ds._term_host, 'term_host_capture_chat', return_value=fake_res) as rem:
            r = dh.get('/api/terms/host-ct-1/chat?tail=1', jar)
            self.assertEqual((r.status, r.json()), (200, fake_res))
            rem.assert_called_once_with('host-ct-1', cursor=None, tail=True)
        audits = {(r['action'], r.get('result'), r.get('status'), r.get('reason')) for r in audit_rows()}
        self.assertIn(('term-chat', 'refused', 401, 'unauthenticated'), audits)
        self.assertIn(('term-chat', 'refused', 403, 'admin-required'), audits)
        self.assertIn(('term-chat', 'refused', 400, 'bad-body'), audits)
        self.assertIn(('term-chat', 'ok', None, None), audits)

        # Verify remote helper builds isolated SSH call, passes script via stdin, includes foremanRoots,
        # and returns the resolved active prompt from the single SSH response.
        p_sep = ds._term_host._prompt_sep() if hasattr(ds._term_host, '_prompt_sep') else '\n\x1e\n'
        p_trailer = json.dumps({'pmeta': 'idle\t\t100\t100\tclaude\t0\t', 'screen': None, 'now': 105, 'kind': 'lane-fast'})
        expected_res = dict(fake_res, prompt=None)
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots',
                                  return_value=['/srv/app/conveyor/state/foreman']) as f_roots, \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess(
                                      ['ssh'], 0, json.dumps(fake_res) + p_sep + p_trailer, '')) as run_ssh:
            got = ds._term_host.term_host_capture_chat('host-ct-1', cursor='abc', tail=True)
            self.assertEqual(got, expected_res)
            f_roots.assert_called_once_with(remote=True)
            self.assertIn('read_chat_from_meta', run_ssh.call_args.kwargs['stdin'])
            self.assertIn('ops@box.example.com', run_ssh.call_args.args[0])
            self.assertIn('"/srv/app/conveyor/state/foreman"', run_ssh.call_args.args[0][-1])

        # Bug (#4513 E1): untrusted @conveyor_foreman_dir must not act as its own allowlist root when
        # foreman_roots is None/empty (including via _remote_main with omitted foremanRoots).
        evil_fd = self.tmp / 'evil-foreman'
        evil_fd.mkdir()
        (evil_fd / 'turns.jsonl').write_text(_jsonl([
            {'seq': 1, 'kind': 'owner', 'turn': 1, 'mark': 'm1', 'data': {'text': 'secret'}},
        ]), encoding='utf-8')
        evil_meta = {'paneId': '%9', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': 'm1',
                     'foremanDir': str(evil_fd), 'foremanCli': 'codex'}
        with self.assertRaisesRegex(ValueError, 'outside allowed roots'):
            ds._term_chat.read_chat_from_meta('ct-9', evil_meta)
        pane_line = f'%9\tforeman\trepo\tcodex\tm1\t\t{evil_fd}\tcodex\tm1\t/tmp\t0'
        norm_path = os.path.join(dh.ROOT, '.claude', 'scripts', 'dashboard_server_term_chat_norm.py')
        rem = subprocess.run(
            [sys.executable, '-IS', norm_path, pane_line, json.dumps({'sessionId': 'host-ct-9'})],
            capture_output=True, text=True, check=True,
        )
        rem_body = json.loads(rem.stdout)
        self.assertEqual(rem_body.get('error'), 'invalid')
        self.assertIn('outside allowed roots', rem_body.get('message', ''))

    def test_claude_fixture_kinds_pairing_and_incremental_cursor(self):
        # Bug (#4513 D2): Claude JSONL must normalize all 6 kinds, pair tool_use/tool_result under stable IDs,
        # emit AskUserQuestion as prompt, and leave incomplete trailing lines unconsumed.
        roots = [str(self.tmp / 'claude' / 'projects')]
        pdir = Path(roots[0]) / '-tmp-repo'
        pdir.mkdir(parents=True)
        tpath = pdir / 'c1.jsonl'
        meta = {'paneId': '%1', 'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'c1',
                'transcriptPath': str(tpath), 'cwd': '/tmp/repo'}
        lines = [
            {'type': 'system', 'uuid': 'm0', 'timestamp': '2026-12-30T05:00:00Z', 'message': 'started'},
            {'type': 'user', 'uuid': 'u1', 'timestamp': '2026-12-30T05:00:01Z', 'message': {'content': 'hi'}},
            {'type': 'assistant', 'uuid': 'a1', 'timestamp': '2026-12-30T05:00:02Z', 'message': {'content': [
                {'type': 'thinking', 'thinking': 'pondering'},
                {'type': 'text', 'text': 'checking'},
                {'type': 'tool_use', 'id': 'tu1', 'name': 'Bash', 'input': {'command': 'ls'}},
                {'type': 'tool_use', 'id': 'ask1', 'name': 'AskUserQuestion',
                 'input': {'questions': [{'question': 'Proceed?'}]}},
            ]}},
            {'type': 'user', 'uuid': 'u2', 'timestamp': '2026-12-30T05:00:03Z', 'message': {'content': [
                {'type': 'tool_result', 'tool_use_id': 'tu1', 'content': 'ok\n'},
            ]}},
        ]
        # Append an incomplete trailing line with no newline.
        tpath.write_text(_jsonl(lines) + '{"type":"assistant","uuid":"partial"', encoding='utf-8')
        res = ds._term_chat.read_chat_from_meta('ct-1', meta, claude_roots=roots)
        self.assertEqual(res['source'], 'claude')
        self.assertEqual({e['kind'] for e in res['events']}, {'user', 'assistant', 'thinking', 'tool', 'prompt', 'meta'})
        tool = next(e for e in res['events'] if e['kind'] == 'tool')
        self.assertEqual((tool['id'], tool['rev'], tool['status'], tool['output']), ('tool:tu1', 2, 'ok', 'ok\n'))
        prompt = next(e for e in res['events'] if e['kind'] == 'prompt')
        self.assertEqual((prompt['id'], prompt['text']), ('prompt:ask1', 'Proceed?'))

        # Finish the trailing line; incremental poll returns only the newly completed event.
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(',"message":{"content":"done"}}\n')
        inc = ds._term_chat.read_chat_from_meta('ct-1', meta, cursor=res['cursor'], claude_roots=roots)
        self.assertEqual(inc['reset'], False)
        self.assertEqual([(e['id'], e['kind'], e['text']) for e in inc['events']], [('partial:0', 'assistant', 'done')])

    def test_codex_fixture_dedup_and_tool_pairing(self):
        # Bug (#4513 D2): Codex rollouts emit duplicate event_msg + response_item text and split call/output items.
        croot = self.tmp / 'codex'
        sdir = croot / 'sessions' / '2026' / '12' / '30'
        sdir.mkdir(parents=True)
        rollout = sdir / 'rollout-1-cx1.jsonl'
        rollout.write_text(_jsonl([
            {'type': 'session_meta', 'timestamp': '2026-12-30T05:00:00Z', 'payload': {'id': 'cx1', 'cwd': '/tmp/repo'}},
            {'type': 'event_msg', 'timestamp': '2026-12-30T05:00:01Z', 'payload': {'type': 'user_message', 'message': 'go'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T05:00:01Z', 'payload': {
                'type': 'message', 'role': 'user', 'content': [{'type': 'input_text', 'text': 'go'}]}},
            {'type': 'event_msg', 'timestamp': '2026-12-30T05:00:02Z', 'payload': {'type': 'agent_reasoning', 'text': 'plan'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T05:00:02Z', 'payload': {
                'type': 'reasoning', 'summary': [{'type': 'summary_text', 'text': 'plan'}]}},
            {'type': 'response_item', 'timestamp': '2026-12-30T05:00:03Z', 'payload': {
                'type': 'function_call', 'call_id': 'c1', 'name': 'shell', 'arguments': '{"cmd":"pwd"}'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T05:00:04Z', 'payload': {
                'type': 'function_call_output', 'call_id': 'c1', 'output': '/tmp/repo'}},
            {'type': 'event_msg', 'timestamp': '2026-12-30T05:00:05Z', 'payload': {'type': 'agent_message', 'message': 'done'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T05:00:05Z', 'payload': {
                'type': 'message', 'role': 'assistant', 'content': [{'type': 'output_text', 'text': 'done'}]}},
            {'type': 'response_item', 'timestamp': '2026-12-30T05:00:06Z', 'payload': {
                'type': 'function_call', 'call_id': 'q1', 'name': 'request_user_input', 'arguments': 'Confirm?'}},
        ]), encoding='utf-8')
        meta = {'paneId': '%2', 'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cx1'}
        res = ds._term_chat.read_chat_from_meta('ct-2', meta, codex_root=croot)
        self.assertEqual(res['source'], 'codex')
        self.assertEqual([e['text'] for e in res['events'] if e['kind'] == 'user'], ['go'])
        self.assertEqual([e['text'] for e in res['events'] if e['kind'] == 'thinking'], ['plan'])
        self.assertEqual([e['text'] for e in res['events'] if e['kind'] == 'assistant'], ['done'])
        tool = next(e for e in res['events'] if e['kind'] == 'tool')
        self.assertEqual((tool['id'], tool['rev'], tool['output']), ('tool:c1', 2, '/tmp/repo'))
        self.assertEqual(len([e for e in res['events'] if e['kind'] == 'prompt']), 1)

        # Mismatched session_meta.payload.id must be rejected.
        bad_meta = dict(meta, agentSessionId='other', transcriptPath=str(rollout))
        with self.assertRaisesRegex(ValueError, 'mismatch'):
            ds._term_chat.read_chat_from_meta('ct-2', bad_meta, codex_root=croot)

        # Bug (#4513 E5): tail=1 on a rollout larger than TERM_CHAT_TAIL_SEEK_BYTES must still check line 1 session_meta.
        big_rollout = sdir / 'rollout-big-other.jsonl'
        pad = 'x' * 1024
        big_lines = [{'type': 'session_meta', 'timestamp': '2026-12-30T05:00:00Z', 'payload': {'id': 'other'}}]
        big_lines.extend(
            {'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'{i}:{pad}'}}
            for i in range(600)
        )
        big_rollout.write_text(_jsonl(big_lines), encoding='utf-8')
        self.assertGreater(big_rollout.stat().st_size, ds._term_chat.TERM_CHAT_TAIL_SEEK_BYTES)
        big_meta = dict(meta, agentSessionId='cx1', transcriptPath=str(big_rollout))
        with self.assertRaisesRegex(ValueError, 'mismatch'):
            ds._term_chat.read_chat_from_meta('ct-2', big_meta, tail=True, codex_root=croot)

    def test_opencode_sqlite_wal_readonly_overlap_and_upserts(self):
        # Bug (#4513 D2): OpenCode reader must open mode=ro WAL-safe SQLite, emit stable message_id:ordinal IDs,
        # and deduplicate streaming part edits across the overlap window by highest revision.
        oroot = self.tmp / 'opencode'
        oroot.mkdir()
        db_path = oroot / 'opencode.db'
        with closing(sqlite3.connect(db_path)) as db:
            db.execute('PRAGMA journal_mode=WAL')
            db.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, time_created INT, time_updated INT, data TEXT)')
            db.execute('CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)')
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', ('m1', 'ses_1', 'user', 1, 1000, 1000, '{}'))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m1', 'ses_1', 0, 'text', None, 1000, json.dumps({'text': 'hello'})))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 'assistant', 2, 2000, 2000, '{}'))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 0, 'reasoning', None, 2000, json.dumps({'text': 'think'})))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 1, 'text', None, 2000, json.dumps({'text': 'hel'})))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 2, 'tool', 'tc1', 2100, json.dumps({'tool': 'shell', 'state': {'status': 'completed', 'output': 'ok'}})))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 3, 'tool', 'tq1', 2200, json.dumps({'tool': 'question', 'state': {'title': 'Pick?'}})))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 4, 'step-finish', None, 2200, json.dumps({'reason': 'stop'})))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses_1', 5, 'compaction', None, 2250, json.dumps({'summary': 'Earlier notes'})))
            db.commit()

        # Verify read-only SQLite URI blocks writes and keep WAL open while reading.
        writer = sqlite3.connect(db_path)
        self.addCleanup(writer.close)
        meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses_1'}
        res1 = ds._term_chat.read_chat_from_meta('ct-3', meta, opencode_root=oroot)
        self.assertEqual({e['kind'] for e in res1['events']}, {'user', 'assistant', 'thinking', 'tool', 'prompt', 'meta'})
        metas = [e for e in res1['events'] if e['kind'] == 'meta']
        self.assertEqual([(m['metaType'], m['text'], m.get('detail')) for m in metas], [
            ('compacted', 'Conversation shortened', 'Earlier notes'),
        ])
        by_id = {e['id']: e for e in res1['events']}
        self.assertEqual((by_id['m2:1']['text'], by_id['m2:1']['rev']), ('hel', 2000))

        # Streaming update committed to WAL at same/later time updates rev cleanly with stable ID.
        writer.execute('UPDATE session_part SET time_updated = 2500, data = ? WHERE message_id = ? AND ordinal = 1',
                       (json.dumps({'text': 'hello world'}), 'm2'))
        writer.commit()
        res2 = ds._term_chat.read_chat_from_meta('ct-3', meta, cursor=res1['cursor'], opencode_root=oroot)
        updated = {e['id']: e for e in res2['events']}['m2:1']
        self.assertEqual((updated['text'], updated['rev']), ('hello world', 2500))

        # Verify read-only enforcement on the URI helper directly.
        with closing(sqlite3.connect(Path(os.path.realpath(db_path)).as_uri() + '?mode=ro', uri=True)) as ro, \
                self.assertRaises(sqlite3.OperationalError):
            ro.execute('DELETE FROM session_part')

        # Bug (#4513 E3): message.time_updated > max(part.time_updated) and 0 timestamps must not loop reset=True,
        # and replacing opencode.db with a new inode whose max(time_updated) >= since_ts must set reset=True.
        writer.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', ('m3', 'ses_skew', 'assistant', 1, 2000, 3000, '{}'))
        writer.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m3', 'ses_skew', 0, 'text', None, 2000, json.dumps({'text': 'skew'})))
        writer.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', ('m4', 'ses_zero', 'user', 1, 0, 0, '{}'))
        writer.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m4', 'ses_zero', 0, 'text', None, 0, json.dumps({'text': 'zero'})))
        writer.commit()
        skew_meta = dict(meta, agentSessionId='ses_skew')
        s1 = ds._term_chat.read_chat_from_meta('ct-3', skew_meta, opencode_root=oroot)
        s2 = ds._term_chat.read_chat_from_meta('ct-3', skew_meta, cursor=s1['cursor'], opencode_root=oroot)
        self.assertEqual((s1['reset'], s2['reset'], s2['events'][0]['text']), (False, False, 'skew'))
        zero_meta = dict(meta, agentSessionId='ses_zero')
        z1 = ds._term_chat.read_chat_from_meta('ct-3', zero_meta, opencode_root=oroot)
        z2 = ds._term_chat.read_chat_from_meta('ct-3', zero_meta, cursor=z1['cursor'], opencode_root=oroot)
        self.assertEqual((z1['reset'], z2['reset'], z2['events'][0]['text']), (False, False, 'zero'))

        oroot_rep = self.tmp / 'opencode-rep'
        oroot_rep.mkdir()
        db_rep = oroot_rep / 'opencode.db'
        with closing(sqlite3.connect(db_rep)) as ndb:
            ndb.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, time_created INT, time_updated INT, data TEXT)')
            ndb.execute('CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)')
            ndb.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', ('n1', 'ses_skew', 'assistant', 1, 2000, 2000, '{}'))
            ndb.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('n1', 'ses_skew', 0, 'text', None, 2000, json.dumps({'text': 'orig'})))
            ndb.commit()
        r1 = ds._term_chat.read_chat_from_meta('ct-3', skew_meta, opencode_root=oroot_rep)
        db_new = oroot_rep / 'opencode.new.db'
        with closing(sqlite3.connect(db_new)) as ndb:
            ndb.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, time_created INT, time_updated INT, data TEXT)')
            ndb.execute('CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)')
            ndb.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', ('n2', 'ses_skew', 'assistant', 1, 4000, 4000, '{}'))
            ndb.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('n2', 'ses_skew', 0, 'text', None, 4000, json.dumps({'text': 'replaced'})))
            ndb.commit()
        os.replace(db_new, db_rep)
        r2 = ds._term_chat.read_chat_from_meta('ct-3', skew_meta, cursor=r1['cursor'], opencode_root=oroot_rep)
        self.assertEqual((r2['reset'], r2['events'][0]['text']), (True, 'replaced'))

    def test_antigravity_fixture_and_foreman_across_compaction(self):
        # Bug (#4513 D2): Antigravity JSONL must normalize all 6 kinds, and Foreman chat history must survive
        # History._compact() with stable seq, turn, and mark IDs.
        aroot = self.tmp / 'agy'
        tfile = aroot / 'brain' / 'ag1' / '.system_generated' / 'logs' / 'transcript.jsonl'
        tfile.parent.mkdir(parents=True)
        tfile.write_text(_jsonl([
            {'event': 'init', 'step_index': 0, 'message': 'init'},
            {'step_type': 'user_input', 'step_index': 1, 'content': 'start'},
            {'step_type': 'thinking', 'step_index': 2, 'thinking': 'analyzing'},
            {'step_type': 'tool_call', 'step_index': 3, 'toolCall': {'id': 'tc1', 'name': 'run_command', 'args': {'CommandLine': 'ls'}}},
            {'step_type': 'tool_result', 'step_index': 4, 'tool_use_id': 'tc1', 'toolResponse': 'a.txt'},
            {'step_type': 'tool_call', 'step_index': 5, 'toolCall': {'id': 'aq1', 'name': 'ask_question', 'args': {'question': 'Which?'}}},
            {'step_type': 'agent_response', 'step_index': 6, 'content': 'done'},
        ]), encoding='utf-8')
        agy_meta = {'paneId': '%4', 'kind': 'lane-research', 'cli': 'antigravity', 'agentSessionId': 'ag1'}
        agy_res = ds._term_chat.read_chat_from_meta('ct-4', agy_meta, agy_roots=[str(aroot)])
        self.assertEqual({e['kind'] for e in agy_res['events']}, {'user', 'assistant', 'thinking', 'tool', 'prompt', 'meta'})
        self.assertEqual(next(e for e in agy_res['events'] if e['kind'] == 'tool')['rev'], 2)

        # Bug (#4513 E2): real Antigravity transcript.jsonl uses uppercase PLANNER_RESPONSE records.
        planner_evs = ds._term_chat._normalize_antigravity([
            (0, json.dumps({'type': 'PLANNER_RESPONSE', 'content': 'done', 'tool_calls': []}).encode('utf-8')),
            (1, json.dumps({
                'type': 'PLANNER_RESPONSE',
                'content': '',
                'thinking': 'checking',
                'tool_calls': [{'id': 'p1', 'name': 'read_file', 'args': {'Path': '/a'}}],
            }).encode('utf-8')),
            (2, json.dumps({'type': 'TOOL_RESULT', 'tool_use_id': 'p1', 'toolResponse': 'ok'}).encode('utf-8')),
        ], [])
        self.assertEqual(
            [(e['kind'], e.get('text'), e.get('tool'), e.get('output'), e.get('rev')) for e in planner_evs],
            [
                ('assistant', 'done', None, None, 1),
                ('thinking', 'checking', None, None, 1),
                ('tool', 'read_file', 'read_file', 'ok', 2),
            ],
        )

        # Foreman turns preserved across compaction.
        if CONVEYOR_DIR not in sys.path:
            sys.path.insert(0, CONVEYOR_DIR)
        from pylib.foreman import common, common_claim, history
        fdir = self.tmp / 'foreman'
        fdir.mkdir()
        with mock.patch.multiple(common, FD=str(fdir), MARK=str(fdir / 'session'),
                                 HOSTF=str(fdir / 'host.json'), CONVEYOR_MAIN=str(self.tmp / 'proj')), \
                mock.patch.dict(os.environ, XDG_STATE_HOME=str(self.tmp)), \
                common_claim.terminal_claim('codex', '') as mark:
            h = history.History(mark)
            h.turn = 1
            h._put('owner', {'text': 'status?'})
            h._put('reply', {'text': 'all green'})
            h._put('accepted', {})
            h._compact()
            h.turn = 4
            h._put('wake', {'text': 'card ready'})
            h._put('ask', {'ask': {'header': 'Ship', 'question': 'Ship?',
                                   'options': [{'label': 'Yes (Recommended)', 'description': 'y'},
                                               {'label': 'No', 'description': 'n'}],
                                   'multiple': False},
                           'decisionId': 'd1', 'askedAt': '2026-12-30T05:00:00Z', 'root': 'repo'})
            h._put('pick', {'call': 5, 'answer': 'Yes', 'annotations': None, 'rulingId': 'r1', 'decisionId': 'd1'})
            h._put('reply', {'text': 'shipped'})
            h._put('accepted', {})
        fm_meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': mark,
                   'foremanDir': str(fdir), 'foremanCli': 'codex'}
        fm_res = ds._term_chat.read_chat_from_meta('ct-5', fm_meta, foreman_roots=[str(fdir)])
        self.assertEqual(fm_res['source'], 'foreman')
        self.assertEqual([e['seq'] for e in fm_res['events']], [1, 2, 3, 4, 5, 6, 7, 8])
        self.assertEqual(fm_res['events'][0]['text'], 'status?')
        self.assertEqual(fm_res['events'][4]['kind'], 'prompt')
        self.assertTrue(all(e['mark'] == mark for e in fm_res['events']))

    def test_truncation_replacement_oversized_cap_and_path_guards(self):
        # Bug (#4513): oversized records, file truncation/replacement, 4 MiB response cap, tail window,
        # and untrusted paths (outside root, symlink, FIFO, directory) must be handled cleanly.
        roots = [str(self.tmp / 'claude' / 'projects')]
        pdir = Path(roots[0]) / 'p'
        pdir.mkdir(parents=True)
        tpath = pdir / 's1.jsonl'
        meta = {'paneId': '%1', 'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 's1',
                'transcriptPath': str(tpath)}
        tpath.write_text(_jsonl([
            {'type': 'user', 'uuid': 'u1', 'message': {'content': 'one'}},
            {'type': 'assistant', 'uuid': 'a1', 'message': {'content': 'two'}},
        ]), encoding='utf-8')
        r1 = ds._term_chat.read_chat_from_meta('ct-1', meta, claude_roots=roots)
        self.assertEqual((r1['reset'], len(r1['events'])), (False, 2))

        # Truncation sets reset: true.
        tpath.write_text(_jsonl([{'type': 'user', 'uuid': 'u2', 'message': {'content': 'new'}}]), encoding='utf-8')
        r2 = ds._term_chat.read_chat_from_meta('ct-1', meta, cursor=r1['cursor'], claude_roots=roots)
        self.assertEqual((r2['reset'], r2['events'][0]['text']), (True, 'new'))

        # Replacement (new inode) sets reset: true.
        tpath2 = pdir / 's1.tmp'
        tpath2.write_text(_jsonl([
            {'type': 'user', 'uuid': 'u3', 'message': {'content': 'replaced-1'}},
            {'type': 'assistant', 'uuid': 'a3', 'message': {'content': 'replaced-2'}},
        ]), encoding='utf-8')
        os.replace(tpath2, tpath)
        r3 = ds._term_chat.read_chat_from_meta('ct-1', meta, cursor=r2['cursor'], claude_roots=roots)
        self.assertEqual((r3['reset'], len(r3['events'])), (True, 2))

        # Tail returns only newest events.
        tpath.write_text(_jsonl([{'type': 'user', 'uuid': f'u{i}', 'message': {'content': f'm{i}'}} for i in range(250)]),
                         encoding='utf-8')
        rt = ds._term_chat.read_chat_from_meta('ct-1', meta, tail=True, claude_roots=roots)
        self.assertEqual(len(rt['events']), ds._term_chat.TERM_CHAT_TAIL_EVENTS)
        self.assertEqual(rt['events'][-1]['text'], 'm249')

        # Oversized JSONL record is skipped with a meta notice.
        huge = json.dumps({'type': 'user', 'uuid': 'big', 'message': {'content': 'x' * 500}}) + '\n'
        tpath.write_text(huge + _jsonl([{'type': 'assistant', 'uuid': 'ok', 'message': {'content': 'after'}}]),
                         encoding='utf-8')
        records, oversized, _, _ = ds._term_chat._read_jsonl_incremental(
            str(tpath), roots, 'claude', 's1', None, False, max_line_bytes=100,
        )
        evs = ds._term_chat._normalize_claude(records, oversized)
        self.assertEqual([(e['kind'], e.get('metaType')) for e in evs], [('meta', 'oversized'), ('assistant', None)])

        # 4 MiB response cap (exercised via max_bytes bound and confirmed default is 4 MiB).
        self.assertEqual(ds._term_chat.TERM_CHAT_MAX_BYTES, 4 * 1024 * 1024)
        big_events = [{'id': f'e{i}', 'kind': 'assistant', 'rev': 1, 'role': 'assistant', 'ts': None, 'text': 'z' * 500}
                      for i in range(10)]
        capped = ds._term_chat._cap_chat_response({'source': 'claude', 'sessionId': 's', 'cursor': 'c', 'reset': False},
                                                  big_events, max_bytes=1024)
        self.assertEqual(capped['truncated'], True)
        self.assertLessEqual(len(json.dumps(capped, separators=(',', ':')).encode('utf-8')), 1024)

        # Reject outside root (existing or missing, no existence oracle), traversal, symlink, FIFO, and directory.
        outside = self.tmp / 'outside.jsonl'
        outside.write_text('{}\n', encoding='utf-8')
        outside_missing = self.tmp / 'missing-outside.jsonl'
        link = pdir / 'link.jsonl'
        os.symlink(outside, link)
        fifo = pdir / 'pipe.jsonl'
        os.mkfifo(fifo)
        subdir = pdir / 'dir'
        subdir.mkdir()
        for bad in (str(outside), str(outside_missing), str(pdir / '..' / 'outside.jsonl'), str(link), str(fifo), str(subdir)):
            with self.assertRaises(ValueError, msg=bad):
                ds._term_chat.open_validated_regular(bad, roots)

    def test_remote_chat_exact_4mib_response_succeeds_without_trailing_newline(self):
        # Bug (F1): _remote_main printed a trailing newline after exact 4 MiB JSON, causing
        # term_host_capture_chat to fail len(stdout) > TERM_HISTORY_MAX_BYTES with HTTP 502.
        fdir = self.tmp / 'foreman-big'
        fdir.mkdir()
        (fdir / 'turns.jsonl').write_text(_jsonl([
            {'seq': 1, 'kind': 'owner', 'turn': 1, 'mark': 'm1', 'data': {'text': 'a' * (5 * 1024 * 1024)}},
        ]), encoding='utf-8')
        pane_line = f'%9\tforeman\trepo\tcodex\tm1\t\t{fdir}\tcodex\tm1\t/tmp\t0'
        opts = {'sessionId': 'host-ct-9', 'foremanRoots': [str(fdir)]}
        norm_path = os.path.join(dh.ROOT, '.claude', 'scripts', 'dashboard_server_term_chat_norm.py')
        rem = subprocess.run(
            [sys.executable, '-IS', norm_path, pane_line, json.dumps(opts)],
            capture_output=True, text=True, check=True,
        )
        raw_bytes = rem.stdout.encode('utf-8')
        self.assertEqual(len(raw_bytes), ds._term_chat.TERM_CHAT_MAX_BYTES)
        self.assertFalse(raw_bytes.endswith(b'\n'))
        trailer = '\n\x1e\n' + json.dumps({'pmeta': 'idle\t\t100\t100\tcodex\t0\t', 'screen': None, 'now': 105, 'kind': 'foreman'})
        ok_rem = subprocess.CompletedProcess(['ssh'], 0, rem.stdout + trailer, '')
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[str(fdir)]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', return_value=ok_rem):
            got = ds._term_host.term_host_capture_chat('host-ct-9')
        self.assertEqual((got['source'], got['truncated'], len(got['events']), got['prompt']), ('foreman', True, 1, None))
        # One byte past the 4 MiB cap (or a missing prompt separator) must still be rejected with HTTP 502.
        over = subprocess.CompletedProcess(['ssh'], 0, rem.stdout + ' ' + trailer, '')
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[str(fdir)]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', return_value=over), \
                self.assertRaises(ds.Refused) as ctx:
            ds._term_host.term_host_capture_chat('host-ct-9')
        self.assertEqual(ctx.exception.code, 502)

    def test_untrusted_agent_session_id_does_not_probe_outside_roots(self):
        # Bug (F2): _find_agy_transcript and Claude discovery probed untrusted @conveyor_agent_session
        # paths outside allowed roots with os.path.lexists before open_validated_regular (existence oracle).
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        aroot = self.tmp / 'agy'
        aroot.mkdir()
        croot = self.tmp / 'claude' / 'projects'
        cdir = croot / '-tmp-repo'
        cdir.mkdir(parents=True)
        existing_probe = self.tmp / 'probe-exists.jsonl'
        existing_probe.write_text('{}\n', encoding='utf-8')
        missing_probe = self.tmp / 'probe-missing.jsonl'
        agy_exists_sid = str(existing_probe)[:-len('.jsonl')]
        agy_missing_sid = str(missing_probe)[:-len('.jsonl')]
        cl_exists_sid = os.path.relpath(str(existing_probe)[:-len('.jsonl')], start=str(cdir))
        cl_missing_sid = os.path.relpath(str(missing_probe)[:-len('.jsonl')], start=str(cdir))
        self.assertTrue(os.path.isabs(agy_exists_sid))
        self.assertTrue(cl_exists_sid.startswith('..'))

        # Direct _find_agy_transcript call must reject untrusted session ids without calling lexists.
        with mock.patch('os.path.lexists', side_effect=AssertionError('lexists must not be called')):
            self.assertIsNone(ds._term_chat_norm._find_agy_transcript([str(aroot)], agy_exists_sid))
            self.assertIsNone(ds._term_chat_norm._find_agy_transcript([str(aroot)], agy_missing_sid))

        # HTTP endpoint must return identical status/body whether the outside probe file exists or not.
        lane_run = mock.Mock(antigravity_folders=lambda home, now: [aroot], rollouts=lambda root: [])
        wi = mock.Mock(
            config_dir=lambda: str(self.tmp / 'claude'),
            transcripts=lambda sid, project_dir=None: [os.path.join(str(cdir), f'{sid}.jsonl')],
        )
        responses = []
        with mock.patch('os.path.lexists', side_effect=AssertionError('lexists must not be called')), \
                mock.patch.object(ds._term_chat, '_lane_run_mod', return_value=lane_run), \
                mock.patch.object(ds._term_chat, '_watch_idle_mod', return_value=wi):
            for kind, cli, sid in (
                ('lane-research', 'antigravity', agy_exists_sid),
                ('lane-research', 'antigravity', agy_missing_sid),
                ('lane-fast', 'claude', cl_exists_sid),
                ('lane-fast', 'claude', cl_missing_sid),
            ):
                pane = f'%4\t{kind}\trepo\t{cli}\t{sid}\t\t\t\t\t/tmp/repo\t0\n'
                with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(pane)):
                    r = dh.get('/api/terms/ct-1/chat', jar)
                responses.append((cli, r.status, r.text))
        self.assertEqual(responses[0][1:], responses[1][1:])
        self.assertEqual(responses[2][1:], responses[3][1:])
        self.assertEqual((responses[0][1], responses[2][1]), (400, 400))

        # Bad Claude session id must never invoke claude_candidates_fn (which can glob outside roots).
        cand_fn = mock.Mock(side_effect=AssertionError('claude_candidates_fn must not be called'))
        cl_meta = {'paneId': '%4', 'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': cl_exists_sid,
                   'cwd': '/tmp/repo'}
        with self.assertRaisesRegex(ValueError, 'invalid transcript path'):
            ds._term_chat.read_chat_from_meta('ct-1', cl_meta, claude_roots=[str(croot)],
                                              claude_candidates_fn=cand_fn)
        cand_fn.assert_not_called()

        # Candidate returned outside roots with a valid session id must still be rejected without lexists.
        valid_meta = dict(cl_meta, agentSessionId='valid-id')
        with mock.patch('os.path.lexists', side_effect=AssertionError('lexists must not be called')):
            for probe in (existing_probe, missing_probe):
                with self.assertRaisesRegex(ValueError, 'outside allowed roots'):
                    ds._term_chat.read_chat_from_meta(
                        'ct-1', valid_meta, claude_roots=[str(croot)],
                        claude_candidates_fn=lambda sid, cwd, p=str(probe): [p],
                    )

        # Intermediate directory symlink inside allowed root must not be followed (no existence oracle).
        # On Linux, O_NOFOLLOW | O_DIRECTORY raises ENOTDIR for a symlinked directory; assert identical errors.
        sym_dir = croot / '-tmp-sym'
        os.symlink(self.tmp, sym_dir)
        sym_meta = {'paneId': '%4', 'kind': 'lane-fast', 'cli': 'claude', 'cwd': '/tmp/sym'}
        sym_msgs = []
        with mock.patch('os.path.lexists', side_effect=AssertionError('lexists must not be called')):
            for sid in ('probe-exists', 'probe-missing'):
                with self.assertRaises(ValueError) as ctx:
                    ds._term_chat.read_chat_from_meta(
                        'ct-1', dict(sym_meta, agentSessionId=sid), claude_roots=[str(croot)],
                    )
                sym_msgs.append(str(ctx.exception))
        self.assertEqual(sym_msgs[0], sym_msgs[1])
        self.assertRegex(sym_msgs[0], r'symlink|Not a directory')

    def test_machine_messages_empty_system_images_and_duration(self):
        # Bug (#4545): task-notification/hook/image-ref records became user bubbles, empty system rows
        # emitted "system", and tool durations were dropped.
        notif = (
            '<task-notification>\n<task-id>tid-9</task-id>\n<tool-use-id>tu-9</tool-use-id>\n'
            '<output-file>/tmp/out-9.txt</output-file>\n<status>completed</status>\n'
            '<summary>Background command "Run prep" completed (exit code 0)</summary>\n</task-notification>'
        )
        notif_extra = notif.replace('</task-notification>', '<result>All checks green</result>\n</task-notification>')
        recs = [
            {'type': 'system', 'subtype': 'stop_hook_summary', 'uuid': 's1'},
            {'type': 'system', 'subtype': 'turn_duration', 'uuid': 's2'},
            {'type': 'system', 'uuid': 's3', 'message': 'Real notice'},
            {'type': 'user', 'uuid': 'u1', 'origin': {'kind': 'human'}, 'promptSource': 'typed',
             'message': {'content': 'Why did <task-notification> appear?\n<system-reminder>hidden</system-reminder>'}},
            {'type': 'user', 'uuid': 'u2', 'isMeta': True,
             'message': {'content': '[Image: source: /var/folders/a/shot1.png]'}},
            {'type': 'user', 'uuid': 'u3', 'isMeta': True,
             'message': {'content': '[Image: source: /var/folders/a/shot2.png]'}},
            {'type': 'user', 'uuid': 'u4', 'origin': {'kind': 'task-notification'}, 'promptSource': 'system',
             'message': {'content': notif}},
            {'type': 'user', 'uuid': 'u5', 'message': {'content': notif_extra}},
            {'type': 'user', 'uuid': 'u6', 'isMeta': True,
             'message': {'content': 'Stop hook feedback:\nFix the lint finding'}},
            {'type': 'assistant', 'uuid': 'a1', 'timestamp': '2026-12-30T05:00:10Z',
             'message': {'content': [{'type': 'tool_use', 'id': 'b1', 'name': 'Bash', 'input': {'command': 'ls'}}]}},
            {'type': 'user', 'uuid': 'u7', 'isMeta': True, 'timestamp': '2026-12-30T05:00:14Z',
             'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'b1', 'content': 'file.txt'}]}},
        ]
        raw = [(i, (json.dumps(r) + '\n').encode('utf-8')) for i, r in enumerate(recs)]
        evs = ds._term_chat._normalize_claude(raw, [])
        users = [e for e in evs if e['kind'] == 'user']
        metas = [e for e in evs if e['kind'] == 'meta']
        self.assertEqual(len(users), 1)
        self.assertEqual(users[0]['text'], 'Why did <task-notification> appear?')
        self.assertEqual([img['path'] for img in users[0]['images']],
                         ['/var/folders/a/shot1.png', '/var/folders/a/shot2.png'])
        self.assertEqual([m['text'] for m in metas], [
            'Real notice',
            'Stop hook asked for a change: Fix the lint finding',
        ])
        for m in metas:
            for bad in ('<', 'tid-9', 'tu-9', '/tmp/out-9.txt', 'stop_hook_summary', 'turn_duration'):
                self.assertNotIn(bad, m['text'])
        self.assertEqual(metas[1].get('detail'), 'Fix the lint finding')
        tool = next(e for e in evs if e['kind'] == 'tool')
        self.assertEqual((tool['output'], tool['status'], tool['durationSec']), ('file.txt', 'ok', 4.0))

        # Codex, OpenCode, and Antigravity share the same machine-message and empty-meta rules.
        cdx = ds._term_chat._normalize_codex([
            (0, json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': 'developer', 'content': ''}}).encode()),
            (1, json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': notif}}).encode()),
            (2, json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': 'Hi <system-reminder>x</system-reminder>'}}).encode()),
        ], [])
        self.assertEqual([(e['kind'], e['text']) for e in cdx], [('user', 'Hi')])
        self.assertIsNone(ds._term_chat_norm._normalize_opencode_row('m1', 'assistant', 1, 0, 'step-finish', None, 1, '{}'))
        self.assertIsNone(ds._term_chat_norm._normalize_opencode_row('m1', 'user', 1, 1, 'text', None, 1, json.dumps({'text': notif})))
        oc_fail = ds._term_chat_norm._normalize_opencode_row(
            'm1', 'user', 1, 2, 'text', None, 1,
            json.dumps({'text': '<task-notification><task-id>t2</task-id><status>failed</status><summary>Background command "X" failed (exit code 1)</summary></task-notification>'}),
        )
        self.assertEqual((oc_fail['kind'], oc_fail['metaType'], oc_fail['text']),
                         ('meta', 'task-notification', 'Background command failed (exit code 1)'))
        agy = ds._term_chat._normalize_antigravity([
            (0, json.dumps({'step_type': 'system', 'message': ''}).encode()),
            (1, json.dumps({'step_type': 'user_input', 'content': 'Check', 'isMeta': True}).encode()),
            (2, json.dumps({'step_type': 'user_input', 'content': '[Image: source: /var/x.png]'}).encode()),
        ], [])
        self.assertEqual([(e['kind'], e['metaType']) for e in agy], [('meta', 'hook'), ('meta', 'image-ref')])

        # remote_script() runs standalone via python3 -IS - (SSH stdin contract).
        rem = subprocess.run(
            [sys.executable, '-IS', '-', '', json.dumps({'sessionId': 'host-ct-1'})],
            input=ds._term_chat_norm.remote_script(), capture_output=True, text=True, check=True,
        )
        self.assertEqual(json.loads(rem.stdout)['error'], 'not-found')

    def test_cli_wrappers_antigravity_codex_and_claude(self):
        # Bug (#4561): Antigravity, Codex, and Claude CLI wrappers rendered raw tags in user bubbles
        # (and isMeta caveats/context became hook meta lines).
        def raw(items):
            return [(i, (json.dumps(r) + '\n').encode('utf-8')) for i, r in enumerate(items)]

        # Antigravity: unwrap <USER_REQUEST>, hide trailing ALL-CAPS blocks, extract uploaded files only.
        agy_wrapped = (
            '<USER_REQUEST>\nFix the phone layout\n</USER_REQUEST>\n'
            '<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-30T07:14:42-05:00.\n'
            'Active Document: /repo/docs/spec.md\n'
            'The user has uploaded 2 files:\n- /tmp/shot.png\n- /tmp/spec.pdf\n'
            '- /tmp/bad.exe\n- /tmp/../secret.png\n- https://example.com/fake.png\n'
            'Other note: /repo/other.py\n</ADDITIONAL_METADATA>\n'
            '<USER_SETTINGS_CHANGE>\nModel Selection: Helium\n</USER_SETTINGS_CHANGE>\n'
            '<EXTRA_META>\nhidden\n</EXTRA_META>'
        )
        agy_evs = ds._term_chat._normalize_antigravity(raw([
            {'step_type': 'user_input', 'step_index': 1, 'content': agy_wrapped},
            {'step_type': 'user_input', 'step_index': 2,
             'content': 'I saw <USER_REQUEST> in the middle of a sentence.'},
            {'step_type': 'user_input', 'step_index': 3,
             'content': '<USER_REQUEST>\nUnclosed request'},
            {'step_type': 'user_input', 'step_index': 4,
             'content': '<USER_REQUEST>\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nUploaded: /tmp/only.png\n</ADDITIONAL_METADATA>'},
            {'step_type': 'user_input', 'step_index': 5,
             'content': '<USER_REQUEST>\nKeep all\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nunclosed'},
            {'step_type': 'user_input', 'step_index': 6,
             'content': '<USER_REQUEST>\nFix <USER_REQUEST>hi</USER_REQUEST> display\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-12-30T07:14:42-05:00.\n</ADDITIONAL_METADATA>'},
            {'step_type': 'user_input', 'step_index': 7,
             'content': '<USER_REQUEST>\nQuote </USER_REQUEST> once\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nnote: </USER_REQUEST>\nUploaded: /tmp/meta.png\n</ADDITIONAL_METADATA>'},
        ]), [])
        self.assertEqual([e['text'] for e in agy_evs], [
            'Fix the phone layout',
            'I saw <USER_REQUEST> in the middle of a sentence.',
            '<USER_REQUEST>\nUnclosed request',
            '',
            '<USER_REQUEST>\nKeep all\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nunclosed',
            'Fix <USER_REQUEST>hi</USER_REQUEST> display',
            'Quote </USER_REQUEST> once',
        ])
        self.assertEqual([im['path'] for im in agy_evs[0]['images']], ['/tmp/shot.png'])
        self.assertEqual([f['path'] for f in agy_evs[0]['attachments']], ['/tmp/spec.pdf'])
        self.assertEqual([im['path'] for im in agy_evs[3]['images']], ['/tmp/only.png'])
        self.assertEqual([im['path'] for im in agy_evs[6]['images']], ['/tmp/meta.png'])

        # Codex: drop whole instruction/context records (even isMeta), keep trailing typed text and quoted/unclosed tags.
        cdx_agents = '# AGENTS.md instructions for /repo\n\n<INSTRUCTIONS>\nUse bash.\n</INSTRUCTIONS>\n'
        cdx_nested_agents = '# AGENTS.md instructions for /repo\n\n<INSTRUCTIONS>\nStrip <INSTRUCTIONS>x</INSTRUCTIONS>\n</INSTRUCTIONS>\n'
        cdx_ctx = '<environment_context>\n  <cwd>/repo</cwd>\n</environment_context>'
        cdx_user_inst = '<user_instructions>Be concise.</user_instructions>'
        cdx_evs = ds._term_chat._normalize_codex(raw([
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': cdx_agents}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'isMeta': True, 'content': cdx_ctx}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': cdx_user_inst}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': f'{cdx_agents}\n{cdx_ctx}\n\nFirst typed message'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': 'Check <environment_context> handling'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': '<environment_context>\n  <cwd>/unclosed'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': f'{cdx_ctx}\n<user_instructions>unclosed'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': f'{cdx_nested_agents}\nWhy did </INSTRUCTIONS> show?'}},
        ]), [])
        self.assertEqual([(e['kind'], e['text']) for e in cdx_evs], [
            ('user', 'First typed message'),
            ('user', 'Check <environment_context> handling'),
            ('user', '<environment_context>\n  <cwd>/unclosed'),
            ('user', '<user_instructions>unclosed'),
            ('user', 'Why did </INSTRUCTIONS> show?'),
        ])

        # Claude Code: /name args, ! command, one closed Command output fold, empty output and caveat hidden.
        claude_evs = ds._term_chat._normalize_claude(raw([
            {'type': 'user', 'uuid': 'c0', 'isMeta': True,
             'message': {'content': '<local-command-caveat>DO NOT respond</local-command-caveat>'}},
            {'type': 'user', 'uuid': 'c1',
             'message': {'content': '<command-message>clear</command-message>\n<command-name>/clear</command-name>\n<command-args></command-args>'}},
            {'type': 'user', 'uuid': 'c2', 'isMeta': True,
             'message': {'content': '<local-command-stdout>   \n</local-command-stdout>'}},
            {'type': 'user', 'uuid': 'c3',
             'message': {'content': '<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>'}},
            {'type': 'user', 'uuid': 'c4',
             'message': {'content': '<bash-input>ls</bash-input>'}},
            {'type': 'user', 'uuid': 'c5',
             'message': {'content': '<bash-stdout>a.txt\nb.txt\n</bash-stdout>\n<bash-stderr>warn\n</bash-stderr>'}},
            {'type': 'user', 'uuid': 'c6',
             'message': {'content': '<bash-input>pwd</bash-input>\n<bash-stdout>/repo\n</bash-stdout>'}},
            {'type': 'user', 'uuid': 'c7',
             'message': {'content': '<bash-input>unclosed'}},
            {'type': 'user', 'uuid': 'c8',
             'message': {'content': 'Why did <command-name>/clear</command-name> show up?'}},
            {'type': 'user', 'uuid': 'c9',
             'message': {'content': '<command-message>orphan</command-message>'}},
            {'type': 'user', 'uuid': 'c10',
             'message': {'content': '<local-command-stdout>Command output</local-command-stdout>'}},
            {'type': 'user', 'uuid': 'c11',
             'message': {'content': '<bash-stdout>hit: </bash-stdout>\nmore\n</bash-stdout>'}},
            {'type': 'user', 'uuid': 'c12',
             'message': {'content': '<bash-input>echo "</bash-input>"</bash-input>\n<bash-stdout>echoed: </bash-input>\n</bash-stdout>'}},
        ]), [])
        self.assertEqual([(e['kind'], e.get('metaType'), e['text'], e.get('detail')) for e in claude_evs], [
            ('user', None, '/clear', None),
            ('user', None, '/model opus', None),
            ('user', None, '! ls', None),
            ('meta', 'command-output', 'Command output', 'a.txt\nb.txt\nwarn'),
            ('user', None, '! pwd', None),
            ('meta', 'command-output', 'Command output', '/repo'),
            ('user', None, '<bash-input>unclosed', None),
            ('user', None, 'Why did <command-name>/clear</command-name> show up?', None),
            ('user', None, '<command-message>orphan</command-message>', None),
            ('meta', 'command-output', 'Command output', 'Command output'),
            ('meta', 'command-output', 'Command output', 'hit: </bash-stdout>\nmore'),
            ('user', None, '! echo "</bash-input>"', None),
            ('meta', 'command-output', 'Command output', 'echoed: </bash-input>'),
        ])
        self.assertEqual(claude_evs[5]['id'], 'c6:0:out')

        # Older-page reload through read_chat_from_meta produces identical unwrapped events.
        aroot = self.tmp / 'agy-wrap'
        tfile = aroot / 'brain' / 'agw' / '.system_generated' / 'logs' / 'transcript.jsonl'
        tfile.parent.mkdir(parents=True)
        recs = [{'step_type': 'user_input', 'step_index': 0, 'content': agy_wrapped}]
        recs.extend({'step_type': 'agent_response', 'step_index': i + 1, 'content': f'r{i}'}
                    for i in range(ds._term_chat.TERM_CHAT_TAIL_EVENTS))
        tfile.write_text(_jsonl(recs), encoding='utf-8')
        meta = {'paneId': '%5', 'kind': 'lane-research', 'cli': 'antigravity', 'agentSessionId': 'agw'}
        page1 = ds._term_chat.read_chat_from_meta('ct-w', meta, tail=True, agy_roots=[str(aroot)])
        self.assertTrue(page1['hasMore'])
        page0 = ds._term_chat.read_chat_from_meta('ct-w', meta, before=page1['beforeCursor'], agy_roots=[str(aroot)])
        self.assertEqual([(e['kind'], e['text']) for e in page0['events']], [('user', 'Fix the phone layout')])

    def test_queued_commands_mid_turn_users_and_image_dims_notice(self):
        # Bug (#4571 D2/D5): human Claude queued_command records dropped on live/reload reads,
        # Codex repeated mid-turn user messages dropped by flat turn-wide seen_text, and
        # standalone CLI "Multiply coordinates by" lines leaked into Chat.
        dims = '[Image: original 2007x2853, displayed at 1615x2296. Multiply coordinates by 1.24 to map to original image.]'
        b64_png = (
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
            '+A8AAQUBAScY42YAAAAASUVORK5CYII='
        )
        notif = (
            '<task-notification>\n<task-id>t1</task-id>\n<status>completed</status>\n'
            '<summary>Done task</summary>\n</task-notification>'
        )
        claude_recs = [
            {'type': 'user', 'uuid': 'u0', 'timestamp': '2026-12-30T05:00:00Z', 'message': {'content': 'Start'}},
            {'type': 'assistant', 'uuid': 'a0', 'timestamp': '2026-12-30T05:00:01Z',
             'message': {'content': [{'type': 'tool_use', 'id': 'rd1', 'name': 'Read', 'input': {'file_path': '/tmp/p.png'}}]}},
            {'type': 'user', 'uuid': 'u1', 'timestamp': '2026-12-30T05:00:02Z', 'message': {'content': [
                {'type': 'tool_result', 'tool_use_id': 'rd1', 'content': [
                    {'type': 'text', 'text': 'Loaded'},
                    {'type': 'text', 'text': dims},
                ]},
            ]}},
            {'type': 'user', 'uuid': 'u-dims-only', 'timestamp': '2026-12-30T05:00:02Z', 'message': {'content': dims}},
            {'type': 'user', 'uuid': 'u-dims-adj', 'timestamp': '2026-12-30T05:00:03Z',
             'message': {'content': f'Before\n\n{dims}\n\nAfter'}},
            {'type': 'user', 'uuid': 'u-dims-prose', 'timestamp': '2026-12-30T05:00:03Z',
             'message': {'content': f'Why does {dims} appear?'}},
            {'type': 'assistant', 'uuid': 'a-dims-quote', 'timestamp': '2026-12-30T05:00:04Z',
             'message': {'content': dims}},
            {'type': 'queue-operation', 'operation': 'enqueue', 'timestamp': '2026-12-30T05:00:04Z', 'content': 'no bubble'},
            {'type': 'queue-operation', 'operation': 'dequeue', 'timestamp': '2026-12-30T05:00:05Z'},
            {'type': 'attachment', 'uuid': 'att-other', 'timestamp': '2026-12-30T05:00:05Z',
             'attachment': {'type': 'hook_success', 'content': 'ignore'}},
            {'type': 'attachment', 'uuid': 'q-notif', 'timestamp': '2026-12-30T05:00:05Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'task-notification'}, 'prompt': notif}},
            {'type': 'attachment', 'uuid': 'q-sys', 'timestamp': '2026-12-30T05:00:05Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'system'}, 'prompt': 'Sys note: details'}},
            {'type': 'attachment', 'uuid': 'q-no-orig', 'timestamp': '2026-12-30T05:00:05Z',
             'attachment': {'type': 'queued_command', 'prompt': 'No origin note'}},
            {'type': 'attachment', 'uuid': 'q-str', 'timestamp': '2026-12-30T05:00:06Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': f'Check shot\n{dims}',
                            'inlinedImagePaths': ['/tmp/shot.png', '/tmp/../bad.png', '/tmp/shot.png']}},
            {'type': 'attachment', 'uuid': 'q-img-only', 'timestamp': '2026-12-30T05:00:07Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': '', 'inlinedImagePaths': ['/tmp/only.png']}},
            {'type': 'attachment', 'uuid': 'q-ref-only', 'timestamp': '2026-12-30T05:00:08Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': '[Image: source: /tmp/ref-only.png]'}},
            {'type': 'attachment', 'uuid': 'q-blocks', 'timestamp': '2026-12-30T05:00:09Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [
                                {'type': 'text', 'text': 'Block text'},
                                {'type': 'text', 'text': dims},
                                {'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': b64_png}},
                                {'type': 'tool_result', 'tool_use_id': 'rd1', 'content': 'must-not-overwrite'},
                            ],
                            'inlinedImagePaths': ['/tmp/block.png', '/tmp/block.png']}},
            {'type': 'attachment', 'uuid': 'q-blk-img', 'timestamp': '2026-12-30T05:00:10Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [{'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/png', 'data': b64_png}}]}},
            {'type': 'assistant', 'uuid': 'a-end', 'timestamp': '2026-12-30T05:00:11Z', 'message': {'content': 'Done'}},
        ]
        roots = [str(self.tmp / 'q-claude' / 'projects')]
        pdir = Path(roots[0]) / '-tmp-repo'
        pdir.mkdir(parents=True)
        tpath = pdir / 'qc.jsonl'
        meta = {'paneId': '%1', 'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'qc', 'transcriptPath': str(tpath)}
        tpath.write_text(_jsonl(claude_recs[:-1]), encoding='utf-8')
        full = ds._term_chat.read_chat_from_meta('ct-q', meta, claude_roots=roots)
        evs = full['events']
        tool = next(e for e in evs if e['kind'] == 'tool')
        self.assertEqual(tool['output'], 'Loaded')
        self.assertEqual([e['text'] for e in evs if e['kind'] == 'assistant'], [dims])
        self.assertEqual([(e['metaType'], e['text']) for e in evs if e['kind'] == 'meta'], [
            ('hook', 'Sys note: details'),
            ('hook', 'No origin note'),
        ])
        self.assertEqual(
            [(e['id'], e['ts'], e['text']) for e in evs if e['kind'] == 'user'],
            [
                ('u0:0', '2026-12-30T05:00:00Z', 'Start'),
                ('u-dims-adj:0', '2026-12-30T05:00:03Z', 'Before\n\nAfter'),
                ('u-dims-prose:0', '2026-12-30T05:00:03Z', f'Why does {dims} appear?'),
                ('q-str:0', '2026-12-30T05:00:06Z', 'Check shot'),
                ('q-img-only:img', '2026-12-30T05:00:07Z', ''),
                ('q-ref-only:0', '2026-12-30T05:00:08Z', ''),
                ('q-blocks:0', '2026-12-30T05:00:09Z', 'Block text'),
                ('q-blk-img:img', '2026-12-30T05:00:10Z', ''),
            ],
        )
        by_id = {e['id']: e for e in evs}
        self.assertEqual([im['path'] for im in by_id['q-str:0']['images']], ['/tmp/shot.png'])
        self.assertEqual([im['path'] for im in by_id['q-img-only:img']['images']], ['/tmp/only.png'])
        self.assertEqual([im['path'] for im in by_id['q-ref-only:0']['images']], ['/tmp/ref-only.png'])
        self.assertEqual(len(by_id['q-blocks:0']['images']), 1)
        self.assertEqual(by_id['q-blocks:0']['images'][0]['name'], 'block.png')
        self.assertTrue(by_id['q-blocks:0']['images'][0]['ref'])
        self.assertTrue(by_id['q-blk-img:img']['images'][0]['ref'])

        # Incremental read picks up a newly appended queued_command, and tail reload preserves it at its position.
        inc_rec = {'type': 'attachment', 'uuid': 'q-inc', 'timestamp': '2026-12-30T05:00:12Z',
                   'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'}, 'prompt': 'Incremental queued'}}
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(json.dumps(inc_rec) + '\n' + json.dumps(claude_recs[-1]) + '\n')
        inc = ds._term_chat.read_chat_from_meta('ct-q', meta, cursor=full['cursor'], claude_roots=roots)
        self.assertEqual([(e['id'], e['kind'], e['text']) for e in inc['events']], [
            ('q-inc:0', 'user', 'Incremental queued'),
            ('a-end:0', 'assistant', 'Done'),
        ])
        reloaded = ds._term_chat.read_chat_from_meta('ct-q', meta, tail=True, claude_roots=roots)
        self.assertEqual([e['id'] for e in reloaded['events'][-3:]], ['q-blk-img:img', 'q-inc:0', 'a-end:0'])

        # Codex: repeated mid-turn user message without task_started stays at its logged position while pairs dedup.
        cdx_recs = [
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': 'keep going'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': 'keep going'}},
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'c1', 'name': 'sh', 'arguments': '{}'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': 'keep going'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': 'keep going'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': 'steer note'}},
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'c1', 'output': 'ok'}},
        ]
        cdx_evs = ds._term_chat._normalize_codex(
            [(i, (json.dumps(r) + '\n').encode('utf-8')) for i, r in enumerate(cdx_recs)], [],
        )
        self.assertEqual([(e['kind'], e.get('text'), e.get('output')) for e in cdx_evs], [
            ('user', 'keep going', None),
            ('tool', 'sh', 'ok'),
            ('user', 'keep going', None),
            ('user', 'steer note', None),
        ])

        # OpenCode: mid-turn user row appears at its logged position on full and incremental reads.
        oc_root = self.tmp / 'oc-mid'
        oc_root.mkdir()
        oc_db = oc_root / 'opencode.db'
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, time_updated INT)')
            db.execute('CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)')
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m1', 'ses-m', 'user', 1, 1000))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m1', 'ses-m', 0, 'text', None, 1000, json.dumps({'text': 'first'})))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m2', 'ses-m', 'assistant', 2, 2000))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses-m', 0, 'text', None, 2000, json.dumps({'text': 'working'})))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m3', 'ses-m', 'user', 3, 2500))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m3', 'ses-m', 0, 'text', None, 2500, json.dumps({'text': 'mid-turn'})))
            db.commit()
        oc_meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-m'}
        oc_full = ds._term_chat.read_chat_from_meta('ct-om', oc_meta, opencode_root=oc_root)
        self.assertEqual([(e['kind'], e['text']) for e in oc_full['events']], [
            ('user', 'first'), ('assistant', 'working'), ('user', 'mid-turn'),
        ])
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m4', 'ses-m', 'user', 4, 4000))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m4', 'ses-m', 0, 'text', None, 4000, json.dumps({'text': 'second-mid'})))
            db.commit()
        oc_inc = ds._term_chat.read_chat_from_meta('ct-om', oc_meta, cursor=oc_full['cursor'], opencode_root=oc_root)
        self.assertEqual([(e['kind'], e['text']) for e in oc_inc['events']], [
            ('assistant', 'working'), ('user', 'mid-turn'), ('user', 'second-mid'),
        ])

        # Antigravity: mid-turn user_input stays at its logged position between tool call/result and reply.
        agy_evs = ds._term_chat._normalize_antigravity([
            (0, json.dumps({'step_type': 'tool_call', 'step_index': 1, 'toolCall': {'id': 'tc1', 'name': 'run', 'args': {}}}).encode()),
            (1, json.dumps({'step_type': 'user_input', 'step_index': 2, 'content': '<USER_REQUEST>\nMid-turn agy\n</USER_REQUEST>'}).encode()),
            (2, json.dumps({'step_type': 'agent_response', 'step_index': 3, 'content': 'Got it'}).encode()),
        ], [])
        self.assertEqual([(e['kind'], e['text']) for e in agy_evs], [
            ('tool', 'run'), ('user', 'Mid-turn agy'), ('assistant', 'Got it'),
        ])


if __name__ == '__main__':
    unittest.main()
