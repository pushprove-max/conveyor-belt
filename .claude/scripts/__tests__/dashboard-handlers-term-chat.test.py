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

        # Verify remote helper builds isolated SSH call, passes script via stdin, and includes foremanRoots.
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots',
                                  return_value=['/srv/app/conveyor/state/foreman']) as f_roots, \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess(['ssh'], 0, json.dumps(fake_res), '')) as run_ssh:
            got = ds._term_host.term_host_capture_chat('host-ct-1', cursor='abc', tail=True)
            self.assertEqual(got, fake_res)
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
        self.assertEqual([(e['kind'], e.get('metaType')) for e in evs], [('assistant', None), ('meta', 'oversized')])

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


if __name__ == '__main__':
    unittest.main()
