# SPDX-License-Identifier: Apache-2.0
"""Tests for GET /api/terms pane/chat identity fields and GET /api/terms/:id/chat incremental normalization."""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import threading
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
                'idle', '', '1700000001', 'bash', '1700000001', '', '', '', '',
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
            db.commit()

        # Verify read-only SQLite URI blocks writes and keep WAL open while reading.
        writer = sqlite3.connect(db_path)
        self.addCleanup(writer.close)
        meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses_1'}
        res1 = ds._term_chat.read_chat_from_meta('ct-3', meta, opencode_root=oroot)
        self.assertEqual({e['kind'] for e in res1['events']}, {'user', 'assistant', 'thinking', 'tool', 'prompt', 'meta'})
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


class TerminalChatTransportTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        ds._term_chat_io._CHAT_IO_STATES.clear()

    def _pane_line(self, *, pane='%1', kind='lane-fast', repo='repo', cli='codex',
                   agent_sid='s1', transcript='', fm_dir='', fm_cli='', fm_sid='',
                   cwd='/tmp/repo', dead='0', owner='max', command='codex'):
        return (
            f'{pane}\t{kind}\t{repo}\t{cli}\t{agent_sid}\t{transcript}\t'
            f'{fm_dir}\t{fm_cli}\t{fm_sid}\t{cwd}\t{dead}\t{owner}\t{command}\n'
        )

    def test_chat_send_serializes_stdin_buffers_and_delays(self):
        # Bug (#4513 D3): concurrent sends could collide on one buffer or interleave paste/Enter, or pass text in argv.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)

        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}).status, 401)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}, jar, origin=None).status, 403)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}, ana).status, 403)
        self.assertEqual(dh.post('/api/terms/bad!id/chat/send', {'text': 'hi'}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': '   '}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi', 'extra': 1}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'hi', 'attachments': ['rel/a.png']}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms/ct-1/chat/send', {'text': 'a\x00b'}, jar).status, 400)

        meta_out = self._pane_line()
        events = []
        guard = threading.Lock()
        active_sends = 0
        max_active = 0

        def fake_tmux(*args, timeout=10, action='tmux', stdin=None):
            nonlocal active_sends, max_active
            cmd = args[0] if args else ''
            with guard:
                events.append((cmd, args, stdin))
                if cmd == 'load-buffer':
                    active_sends += 1
                    max_active = max(max_active, active_sends)
                elif cmd == 'send-keys':
                    active_sends -= 1
            if cmd == 'display-message':
                return _ok_tmux(meta_out)
            return _ok_tmux('')

        results = []

        def worker(body):
            results.append(dh.post('/api/terms/ct-1/chat/send', body, jar))

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
            t1 = threading.Thread(target=worker, args=({'text': 'line1\nline2', 'attachments': ['/tmp/a.txt']},))
            t2 = threading.Thread(target=worker, args=({'text': 'second', 'attachments': ['/tmp/shot.png']},))
            t1.start()
            t2.start()
            t1.join(timeout=5)
            t2.join(timeout=5)

        self.assertEqual(len(results), 2)
        self.assertEqual([r.status for r in results], [200, 200])
        self.assertEqual(max_active, 1)
        loads = [(a, s) for c, a, s in events if c == 'load-buffer']
        pastes = [a for c, a, _ in events if c == 'paste-buffer']
        enters = [a for c, a, _ in events if c == 'send-keys']
        self.assertEqual(len(loads), 2)
        self.assertEqual(len(pastes), 2)
        self.assertEqual(len(enters), 2)
        bufs = [a[2] for a, _ in loads]
        self.assertEqual(len(set(bufs)), 2)
        for buf in bufs:
            self.assertRegex(buf, ds._term_chat_io.TERM_CHAT_BUF_RE)
        for (largs, payload), pargs in zip(loads, pastes):
            self.assertEqual(largs, ('load-buffer', '-b', largs[2], '-'))
            self.assertEqual(pargs, ('paste-buffer', '-d', '-b', largs[2], '-p', '-t', '%1'))
            self.assertNotIn(payload, ' '.join(largs))
        self.assertEqual({s for _, s in loads}, {'line1\nline2\n/tmp/a.txt', 'second\n/tmp/shot.png'})
        self.assertTrue(all(e == ('send-keys', '-t', '%1', 'Enter') for e in enters))
        self.assertEqual({r.json()['enterDelayMs'] for r in results}, {80, 300})
        self.assertTrue(all(r.json()['submitted'] is True and r.json()['cancelled'] is False for r in results))

    def test_chat_send_refuses_dead_raw_shell_owner_and_changed_pane(self):
        # Bug (#4513 D3): send must refuse dead, raw-shell, foreign-owner, or replaced panes and delete orphaned buffers.
        _, jar = dh.login()
        cases = (
            (self._pane_line(dead='1'), {'text': 'hi'}, 409),
            (self._pane_line(kind='shell-local', cli=''), {'text': 'hi'}, 409),
            (self._pane_line(kind='lane-fast', cli='shell-local'), {'text': 'hi'}, 409),
            (self._pane_line(command='bash'), {'text': 'hi'}, 409),
            (self._pane_line(command='-zsh'), {'text': 'hi'}, 409),
            (self._pane_line(owner='other'), {'text': 'hi'}, 403),
            (self._pane_line(pane='%2'), {'text': 'hi', 'paneId': '%1'}, 409),
            ('malformed\toutput\n', {'text': 'hi'}, 502),
        )
        for out, body, want in cases:
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(out)) as tm:
                r = dh.post('/api/terms/ct-1/chat/send', body, jar)
                self.assertEqual(r.status, want, (out, body))
                self.assertEqual(tm.call_count, 1)

        # Bug (E1): chat/reply and chat/stop must also refuse raw shell panes inside managed sessions.
        for shell_cmd in ('bash', 'sh', '-zsh'):
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(self._pane_line(command=shell_cmd))) as tm:
                r_rep = dh.post('/api/terms/ct-1/chat/reply',
                                {'paneId': '%1', 'promptId': 'p1', 'rev': 1, 'action': 'allow_once'}, jar)
                self.assertEqual(r_rep.status, 409, shell_cmd)
                r_stp = dh.post('/api/terms/ct-1/chat/stop', {}, jar)
                self.assertEqual(r_stp.status, 409, shell_cmd)
                self.assertEqual(tm.call_count, 2)

        # Bug (E1): dropping back to a raw shell during the settle delay must suppress Enter.
        shell_inspects = iter([self._pane_line(command='codex'), self._pane_line(command='bash')])
        shell_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(next(shell_inspects)) if a[0] == 'display-message' else (shell_keys.append(a), _ok_tmux(''))[1]
        )):
            r_sh = dh.post('/api/terms/ct-sh/chat/send', {'text': 'hi'}, jar)
        self.assertEqual((r_sh.status, r_sh.json()['submitted'], r_sh.json()['reason']), (200, False, 'chat-unsupported'))
        self.assertEqual([k for k in shell_keys if k[0] == 'send-keys'], [])

        # Failed paste cleans up its named tmux buffer.
        calls = []

        def fail_paste(*args, stdin=None):
            calls.append(args)
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line())
            if args[0] == 'paste-buffer':
                return subprocess.CompletedProcess(['tmux'], 1, '', 'paste failed')
            return _ok_tmux('')

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fail_paste):
            r = dh.post('/api/terms/ct-1/chat/send', {'text': 'hi'}, jar)
        self.assertEqual(r.status, 502)
        buf = next(a[2] for a in calls if a[0] == 'load-buffer')
        self.assertIn(('delete-buffer', '-b', buf), calls)

    def test_chat_stop_cancels_pending_enter_and_distinguishes_cli_vs_foreman(self):
        # Bug (#4513 D3): Stop must cancel pending Enter, send one Escape to CLIs, and C-c to Foreman REPL.
        _, jar = dh.login()
        pasted = threading.Event()
        sent_keys = []

        def fake_tmux(*args, stdin=None):
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line())
            if args[0] == 'paste-buffer':
                pasted.set()
            if args[0] == 'send-keys':
                sent_keys.append(args)
            return _ok_tmux('')

        send_res = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
            t = threading.Thread(
                target=lambda: send_res.append(
                    dh.post('/api/terms/ct-1/chat/send', {'text': 'wait', 'attachments': ['/tmp/i.png']}, jar)
                )
            )
            t.start()
            self.assertTrue(pasted.wait(timeout=2))
            stop_r = dh.post('/api/terms/ct-1/chat/stop', {}, jar)
            t.join(timeout=5)

        self.assertEqual(stop_r.status, 200)
        self.assertEqual(stop_r.json()['cancelledPendingEnter'], True)
        self.assertEqual(stop_r.json()['key'], 'Escape')
        self.assertEqual(sent_keys, [('send-keys', '-t', '%1', 'Escape')])
        self.assertEqual(send_res[0].status, 200)
        self.assertEqual((send_res[0].json()['submitted'], send_res[0].json()['cancelled'],
                          send_res[0].json()['reason']), (False, True, 'stopped'))

        # Non-Claude Foreman REPL gets C-c, not Escape.
        fm_out = self._pane_line(kind='foreman', cli='codex', fm_dir='/tmp/fd', fm_cli='codex', fm_sid='fm-codex-1')
        fm_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(fm_out) if a[0] == 'display-message' else (fm_keys.append(a), _ok_tmux(''))[1]
        )):
            r_fm = dh.post('/api/terms/ct-fm/chat/stop', {}, jar)
        self.assertEqual((r_fm.status, r_fm.json()['source'], r_fm.json()['key']), (200, 'foreman', 'C-c'))
        self.assertEqual(fm_keys, [('send-keys', '-t', '%1', 'C-c')])

        # Bug (E2): unauthorized admin or mismatched paneId must NOT cancel another user's pending Enter.
        self.assertIsNone(dh.cli_add('adm2', PW2, admin=True))
        _, adm2 = dh.login(user='adm2', password=PW2)
        pasted = threading.Event()
        unauth_keys = []

        def fake_owned_tmux(*args, stdin=None):
            if args[0] == 'display-message':
                return _ok_tmux(self._pane_line(pane='%1', owner='max'))
            if args[0] == 'paste-buffer':
                pasted.set()
            if args[0] == 'send-keys':
                unauth_keys.append(args)
            return _ok_tmux('')

        owned_res = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_owned_tmux):
            t = threading.Thread(
                target=lambda: owned_res.append(
                    dh.post('/api/terms/ct-1/chat/send', {'text': 'keep', 'attachments': ['/tmp/i.png']}, jar)
                )
            )
            t.start()
            self.assertTrue(pasted.wait(timeout=2))
            bad_owner_stop = dh.post('/api/terms/ct-1/chat/stop', {}, adm2)
            bad_pane_stop = dh.post('/api/terms/ct-1/chat/stop', {'paneId': '%9'}, jar)
            t.join(timeout=5)
        self.assertEqual(bad_owner_stop.status, 403)
        self.assertEqual(bad_pane_stop.status, 409)
        self.assertEqual(owned_res[0].status, 200)
        self.assertEqual((owned_res[0].json()['submitted'], owned_res[0].json()['cancelled']), (True, False))
        self.assertEqual(unauth_keys, [('send-keys', '-t', '%1', 'Enter')])

        # Pane replacement during settle delay suppresses Enter.
        inspects = iter([self._pane_line(pane='%1', agent_sid='s1'), self._pane_line(pane='%2', agent_sid='s2')])
        repl_keys = []
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(next(inspects)) if a[0] == 'display-message' else (repl_keys.append(a), _ok_tmux(''))[1]
        )):
            r_repl = dh.post('/api/terms/ct-repl/chat/send', {'text': 'hi'}, jar)
        self.assertEqual(r_repl.status, 200)
        self.assertEqual((r_repl.json()['submitted'], r_repl.json()['cancelled'], r_repl.json()['reason']),
                         (False, True, 'pane-replaced'))
        self.assertEqual([k for k in repl_keys if k[0] == 'send-keys'], [])

    def test_chat_mutations_route_remote_host_sessions_through_host_module(self):
        # Bug (#4513 D4, #4515 slice 2): host-* chat send/stop/reply dispatch through dashboard_server_term_host
        # over isolated SSH, and remote reply verifies promptId+rev and runs guarded consume.
        import dashboard_server_term_chat_io as io_mod
        import dashboard_server_term_prompt as tp_mod
        _, jar = dh.login()
        io_mod._CHAT_IO_STATES.clear()
        self.addCleanup(io_mod._CHAT_IO_STATES.clear)
        with mock.patch.object(ds._term_host, 'term_host_chat_send', return_value={
            'ok': True, 'sessionId': 'host-ct-1', 'paneId': '%1', 'submitted': True, 'cancelled': False,
        }) as rem_send, mock.patch.object(ds._term_host, 'term_host_chat_stop', return_value={
            'ok': True, 'sessionId': 'host-ct-1', 'paneId': '%1', 'key': 'Escape', 'cancelledPendingEnter': False,
        }) as rem_stop, mock.patch.object(ds._term_host, 'term_host_chat_reply', return_value={
            'ok': True, 'sessionId': 'host-ct-1', 'paneId': '%1', 'promptId': 'p1', 'rev': 1,
            'action': 'allow_once', 'consumed': True, 'keys': ['1'],
        }) as rem_reply:
            self.assertEqual(dh.post('/api/terms/host-ct-1/chat/send', {'text': 'hi'}, jar).status, 200)
            self.assertEqual(dh.post('/api/terms/host-ct-1/chat/stop', {}, jar).status, 200)
            self.assertEqual(dh.post('/api/terms/host-ct-1/chat/reply',
                                     {'paneId': '%1', 'promptId': 'p1', 'rev': 1, 'action': 'allow_once'}, jar).status, 200)
            rem_send.assert_called_once()
            rem_stop.assert_called_once()
            rem_reply.assert_called_once()

        ssh_calls = []

        def fake_ssh(argv, timeout, label, *, stdin=None):
            ssh_calls.append((argv[-1], stdin))
            if 'display-message' in argv[-1]:
                return _ok_tmux(self._pane_line(pane='%3'))
            return _ok_tmux('')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_ssh):
            res = ds._term_host.term_host_chat_send('host-ct-1', 'max', text='alpha\nbeta', attachments=['/tmp/p.txt'])
        self.assertEqual((res['submitted'], res['paneId']), (True, '%3'))
        paste_cmd, paste_stdin = next(c for c in ssh_calls if 'load-buffer' in c[0])
        self.assertEqual(paste_stdin, 'alpha\nbeta\n/tmp/p.txt')
        self.assertNotIn('alpha', paste_cmd)
        self.assertIn('paste-buffer -d -b', paste_cmd)
        self.assertIn('delete-buffer -b', paste_cmd)
        self.assertTrue(any("send-keys -t %3 Enter" in cmd for cmd, _ in ssh_calls))

        # Bug (E3, #4515 slice 2): remote SSH reply must escape ';', validate prompt+rev, and guard-unset option.
        ssh_calls.clear()
        rem_prompt = {
            'id': 'pick:r1', 'rev': 4, 'kind': 'pick', 'cli': 'foreman', 'title': 'Pick',
            'command': '', 'body': 'Why?', 'multiSelect': False, 'allowOther': True,
            'choices': [{'id': '1', 'label': 'Yes', 'description': ''},
                        {'id': '2', 'label': 'No', 'description': ''}],
        }
        rem_pinfo = json.dumps({
            'pmeta': f'waiting\tquestion\t100\t100\tpython3\t4\t{json.dumps(rem_prompt, separators=(",", ":"))}',
            'screen': None, 'now': 105.0, 'kind': 'foreman',
        })

        def fake_reply_ssh(argv, timeout, label, *, stdin=None):
            ssh_calls.append((argv[-1], stdin))
            if 'display-message' in argv[-1]:
                return _ok_tmux(self._pane_line(pane='%3', kind='foreman', cli='codex',
                                                fm_dir='/tmp/fd', fm_cli='codex', fm_sid='fm-1')
                                + tp_mod.TERM_CHAT_PROMPT_SEP + rem_pinfo)
            return _ok_tmux('')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_reply_ssh):
            r_rem = ds._term_host.term_host_chat_reply(
                'host-ct-r', 'max', prompt_id='pick:r1', rev=4, action='submit', text=';', pane_id='%3',
            )
        self.assertEqual(r_rem['keys'], ['Tab', ';', 'Enter'])
        self.assertEqual(r_rem['consumed'], True)
        send_cmd = next(cmd for cmd, _ in ssh_calls if 'send-keys' in cmd)
        self.assertIn(r"send-keys -t %3 -l -- '\;'", send_cmd)
        self.assertIn('set-option -p -u -t %3 @conveyor_agent_prompt', send_cmd)
        self.assertIn('pick:r1', send_cmd)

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
            'Background command "Run prep" completed (exit code 0)',
            'Background command "Run prep" completed (exit code 0)',
            'Stop hook feedback',
        ])
        for m in metas:
            for bad in ('<', 'tid-9', 'tu-9', '/tmp/out-9.txt', 'stop_hook_summary', 'turn_duration'):
                self.assertNotIn(bad, m['text'])
        self.assertEqual(metas[1].get('detail'), None)
        self.assertEqual(metas[2].get('detail'), 'All checks green')
        self.assertEqual(metas[3].get('detail'), 'Fix the lint finding')
        tool = next(e for e in evs if e['kind'] == 'tool')
        self.assertEqual((tool['output'], tool['status'], tool['durationSec']), ('file.txt', 'ok', 4.0))

        # Codex, OpenCode, and Antigravity share the same machine-message and empty-meta rules.
        cdx = ds._term_chat._normalize_codex([
            (0, json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': 'developer', 'content': ''}}).encode()),
            (1, json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': notif}}).encode()),
            (2, json.dumps({'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': 'Hi <system-reminder>x</system-reminder>'}}).encode()),
        ], [])
        self.assertEqual([(e['kind'], e['text']) for e in cdx], [
            ('meta', 'Background command "Run prep" completed (exit code 0)'), ('user', 'Hi'),
        ])
        self.assertIsNone(ds._term_chat_norm._normalize_opencode_row('m1', 'assistant', 1, 0, 'step-finish', None, 1, '{}'))
        oc = ds._term_chat_norm._normalize_opencode_row('m1', 'user', 1, 1, 'text', None, 1, json.dumps({'text': notif}))
        self.assertEqual((oc['kind'], oc['metaType']), ('meta', 'task-notification'))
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


if __name__ == '__main__':
    unittest.main()
