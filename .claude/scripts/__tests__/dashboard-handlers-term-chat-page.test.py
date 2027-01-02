# SPDX-License-Identifier: Apache-2.0
"""Tests for older-message paging, 4 MiB cap accuracy, and empty/unsupported headers on GET /api/terms/:id/chat."""
import json
import os
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_chat_page_helpers import _jsonl, _make_opencode_db, _opencode_answer, _running


def _ok_tmux(stdout):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


class TerminalChatPagingTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def _claude_env(self, name, records):
        roots = [str(self.tmp / name / 'projects')]
        pdir = Path(roots[0]) / '-tmp-repo'
        pdir.mkdir(parents=True)
        tpath = pdir / 'c1.jsonl'
        tpath.write_text(_jsonl(records), encoding='utf-8')
        meta = {'paneId': '%1', 'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'c1',
                'transcriptPath': str(tpath), 'cwd': '/tmp/repo'}
        return roots, tpath, meta

    def test_query_parser_validates_before_and_mutual_exclusivity(self):
        # Bug (#4552 D1/D2): _parse_chat_query rejected before or allowed conflicting cursor+before / tail=1+before.
        p = ds._term_chat._parse_chat_query
        self.assertEqual(p(''), (None, False, None, True))
        self.assertEqual(p('tail=1'), (None, True, None, True))
        self.assertEqual(p('cursor=abc_1'), ('abc_1', False, None, True))
        self.assertEqual(p('before=tok_2'), (None, False, 'tok_2', True))
        self.assertEqual(p('before=tok_2&tail=0'), (None, False, 'tok_2', True))
        self.assertEqual(p('cursor=abc_1&before=tok_2')[3], False)
        self.assertEqual(p('tail=1&before=tok_2')[3], False)
        self.assertEqual(p('before=bad!tok')[3], False)
        self.assertEqual(p('before=')[3], False)
        self.assertEqual(p('before=a&before=b')[3], False)

    def test_700_event_claude_with_600kb_record_pages_in_order_and_preserves_live_cursor(self):
        # Bug (#4552 D1/D2): 512 KB tail seek truncated a transcript with a 600 KB record near its end to ~4 rows.
        records = []
        big = 'x' * (600 * 1024)
        for i in range(700):
            role = 'user' if i % 2 == 0 else 'assistant'
            text = f'ev-{i}:{big}' if i == 696 else f'ev-{i}'
            records.append({'type': role, 'uuid': f'u{i:04d}', 'message': {'content': text}})
        roots, tpath, meta = self._claude_env('c700', records)
        # Verify the file is much larger than the old 512 KB seek and record 696 alone exceeds 512 KB.
        self.assertGreater(len(json.dumps(records[696])), ds._term_chat.TERM_CHAT_TAIL_SEEK_BYTES)

        p1 = ds._term_chat.read_chat_from_meta('ct-1', meta, tail=True, claude_roots=roots)
        self.assertEqual(len(p1['events']), 200)
        self.assertEqual(p1['hasMore'], True)
        self.assertTrue(p1['beforeCursor'])
        self.assertEqual(p1['reset'], False)
        live_cur = p1['cursor']
        self.assertTrue(live_cur)
        pages = [p1['events']]

        # Append a live message while older pages are being requested; live cursor sees only ev-700.
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(json.dumps({'type': 'user', 'uuid': 'u0700', 'message': {'content': 'ev-700'}}) + '\n')

        bc = p1['beforeCursor']
        for expected_len, expected_more in ((200, True), (200, True), (100, False)):
            pg = ds._term_chat.read_chat_from_meta('ct-1', meta, before=bc, claude_roots=roots)
            self.assertEqual(len(pg['events']), expected_len)
            self.assertEqual(pg['hasMore'], expected_more)
            self.assertEqual(pg['reset'], False)
            self.assertEqual(pg['cursor'], '')
            pages.insert(0, pg['events'])
            bc = pg['beforeCursor']
            if expected_more:
                self.assertTrue(bc)
            else:
                self.assertIsNone(bc)

        combined = [ev for grp in pages for ev in grp]
        self.assertEqual(len(combined), 700)
        self.assertEqual([ev['id'] for ev in combined], [f'u{i:04d}:0' for i in range(700)])

        # Live cursor stays intact and returns only the newly appended event.
        live = ds._term_chat.read_chat_from_meta('ct-1', meta, cursor=live_cur, claude_roots=roots)
        self.assertEqual(live['reset'], False)
        self.assertEqual([ev['id'] for ev in live['events']], ['u0700:0'])

        # Passing a live cursor as before (or vice versa) resets instead of corrupting paging.
        bad_dir = ds._term_chat.read_chat_from_meta('ct-1', meta, before=live_cur, claude_roots=roots)
        self.assertEqual(bad_dir['reset'], True)
        self.assertEqual(len(bad_dir['events']), 200)
        self.assertEqual(bad_dir['hasMore'], True)

        # Replacing the transcript file restarts the view on the next before request.
        new_recs = [{'type': 'user', 'uuid': f'n{i:04d}', 'message': {'content': f'new-{i}'}} for i in range(5)]
        tmp_path = tpath.with_suffix('.new')
        tmp_path.write_text(_jsonl(new_recs), encoding='utf-8')
        os.replace(tmp_path, tpath)
        rep = ds._term_chat.read_chat_from_meta('ct-1', meta, before=p1['beforeCursor'], claude_roots=roots)
        self.assertEqual(rep['reset'], True)
        self.assertEqual([ev['id'] for ev in rep['events']], [f'n{i:04d}:0' for i in range(5)])
        self.assertEqual(rep['hasMore'], False)
        self.assertIsNone(rep['beforeCursor'])

    def test_claude_running_model_and_effort_come_from_the_newest_answer(self):
        # Bug (#4761 D1): Chat gave no running model, so a session started with no picked model showed none.
        def answer(uid, model, **extra):
            return {'type': 'assistant', 'uuid': uid, 'message': {'model': model, 'content': uid}, **extra}

        def running(page):
            return page.get('model'), page.get('effort')

        recs = [answer(f'a{i:03d}', 'claude-haiku-5-5', effort='low') for i in range(250)]
        recs += [
            answer('new', 'claude-opus-5-6', effort='medium', perTurnEffort='medium'),
            answer('side', 'claude-sonnet-5-6', effort='high', isSidechain=True),
            answer('syn', '<synthetic>'),
            {'type': 'user', 'uuid': 'u1', 'message': {'content': 'next'}},
        ]
        roots, tpath, meta = self._claude_env('running', recs)

        def read(**kw):
            return ds._term_chat.read_chat_from_meta('ct-1', meta, claude_roots=roots, **kw)

        def append(rec):
            with open(tpath, 'a', encoding='utf-8') as f:
                f.write(json.dumps(rec) + '\n')

        tail = read(tail=True)
        self.assertEqual(running(tail), ('claude-opus-5-6', 'medium'))
        # An older page must not give an old model as the running one; a stale token gets the newest page and its model.
        older = read(before=tail['beforeCursor'])
        self.assertEqual(running(older), (None, None))
        # Bug: the response cap counted the model and effort that an older page never sends, so a page that fits lost messages.
        size = len(json.dumps(older, separators=(',', ':')).encode('utf-8'))
        self.assertEqual(read(before=tail['beforeCursor'], max_bytes=size), older)
        stale = read(before=tail['cursor'])
        self.assertEqual((stale['reset'], running(stale)), (True, ('claude-opus-5-6', 'medium')))
        # A poll with no new answer gives neither, so the page keeps the last pair.
        append({'type': 'user', 'uuid': 'u2', 'message': {'content': 'more'}})
        poll = read(cursor=tail['cursor'])
        self.assertEqual(running(poll), (None, None))
        # An effort only in perTurnEffort counts; a model with no effort must not take the effort of the answer before it.
        append(answer('turn', 'claude-opus-5-6', effort=None, perTurnEffort='high'))
        poll = read(cursor=poll['cursor'])
        self.assertEqual(running(poll), ('claude-opus-5-6', 'high'))
        append(answer('plain', 'claude-haiku-5-5'))
        self.assertEqual(running(read(cursor=poll['cursor'])), ('claude-haiku-5-5', None))

    def test_claude_running_model_on_a_build_host_comes_only_from_the_records_the_page_reads(self):
        # Bug: opening Chat searched back through the whole transcript for the model, again on each open of a build-host
        # session. The real reader runs in its own process, as over SSH, so the pair also crosses that boundary.
        answer = {'type': 'assistant', 'uuid': 'old', 'effort': 'medium', 'message': {'model': 'claude-opus-5-6', 'content': 'hi'}}
        users = [{'type': 'user', 'uuid': f'u{i:04d}', 'message': {'content': f'm{i}'}} for i in range(700)]
        roots, tpath, _ = self._claude_env('far-host', [answer] + users)
        pane_line = f'%1\tlane-fast\trepo\tclaude\tc1\t{tpath}\t\t\t\t/tmp/repo\t0'
        trailer = '\n\x1e\n' + json.dumps({'pmeta': 'idle\t\t100\t100\tclaude\t0\t', 'screen': None, 'now': 105, 'kind': 'lane-fast'})

        def ssh(argv, _timeout, _what, stdin=None):
            opts = next(a for a in shlex.split(argv[-1]) if a.startswith('{"sessionId"'))
            run = subprocess.run([sys.executable, '-IS', '-', pane_line, opts], input=stdin, capture_output=True, text=True, check=True)
            return subprocess.CompletedProcess(argv, 0, run.stdout + trailer, '')

        def running(**kw):
            page = ds._term_chat.term_capture_chat('host-ct-far', **kw)
            return page.get('model'), page.get('effort')

        with mock.patch.dict(os.environ, {'CLAUDE_CONFIG_DIR': str(Path(roots[0]).parent)}), \
                mock.patch.object(ds._term_host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=ssh):
            # The only answer is 700 records back, outside the 200 events of the page.
            self.assertEqual(running(tail=True), (None, None))
            with open(tpath, 'a', encoding='utf-8') as f:
                f.write(json.dumps(dict(answer, uuid='new')) + '\n')
            self.assertEqual(running(tail=True), ('claude-opus-5-6', 'medium'))

    def _check_running(self, cli, rel, recs, first, changes):
        root = self.tmp / f'run-{cli}'
        path = root / rel
        path.parent.mkdir(parents=True)
        path.write_text(_jsonl(recs), encoding='utf-8')
        meta = {'paneId': '%2', 'kind': 'lane-fast', 'cli': cli, 'agentSessionId': 's1'}

        def read(**kw):
            return ds._term_chat.read_chat_from_meta('ct-1', meta, codex_root=root, agy_roots=[str(root)], **kw)

        page = read(tail=True)
        self.assertEqual(_running(page), first)
        # An older page must not give its old model as the running one.
        self.assertEqual(_running(read(before=page['beforeCursor'])), (None, None))
        for rec, want in changes:
            with open(path, 'a', encoding='utf-8') as f:
                f.write(json.dumps(rec) + '\n')
            page = read(cursor=page['cursor'])
            self.assertEqual(_running(page), want)
        self.assertEqual(_running(read(cursor=page['cursor'])), (None, None))

    def test_codex_running_model_and_effort_follow_the_newest_turn(self):
        # Bug (#4761 D2/D3): Chat gave no model for Codex, so a change in the session never showed.
        def turn(model, **fields):
            return {'type': 'turn_context', 'payload': {'turn_id': 't', 'model': model, **fields}}

        talk = [{'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'x{i}'}} for i in range(250)]
        self._check_running(
            'codex', 'sessions/2026/12/31/rollout-1-s1.jsonl',
            [{'type': 'session_meta', 'payload': {'id': 's1'}}, turn('gpt-6.1-sol', effort='low'), *talk,
             turn('gpt-6.2-sol', effort='medium', reasoning_effort=None), talk[0]],
            ('gpt-6.2-sol', 'medium'),
            [(turn('gpt-6.3-astra', reasoning_effort='high'), ('gpt-6.3-astra', 'high')),
             # A model with no effort must not keep the effort of the turn before it.
             (turn('gpt-6.1-sol', effort=None), ('gpt-6.1-sol', None))])

    def test_antigravity_running_effort_comes_from_the_end_of_the_newest_model_name(self):
        # Bug (#4761 D2/D3): Chat gave no model for Antigravity, and its effort is only in the name of the model.
        def planner(i, model):
            return {'step_index': i, 'source': 'MODEL', 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'model': model, 'content': f'a{i}'}

        self._check_running(
            'antigravity', 'brain/s1/.system_generated/logs/transcript.jsonl',
            [planner(i, 'gemini-helium-low') for i in range(250)] + [
                planner(250, 'gemini-4-neon-xhigh'), {'step_index': 251, 'source': 'MODEL', 'type': 'GENERIC', 'content': 'ok'}],
            ('gemini-4-neon', 'xhigh'),
            [(planner(252, 'claude-opus-5-5-medium'), ('claude-opus-5-5', 'medium')),
             (planner(253, 'gemini-helium'), ('gemini-helium', None))])

    def test_opencode_running_model_is_the_newest_answers_own(self):
        # Bug (#4761 D2/D3): OpenCode gave no model; and a late update of an old row must not bring its old model back.
        root = self.tmp / 'oc-run'
        root.mkdir()
        db_path = root / 'opencode.db'
        _make_opencode_db(db_path, 'ses-a', 0)
        _opencode_answer(db_path, 'ses-a', 1, 'old/model-1', 'low')
        _opencode_answer(db_path, 'ses-a', 2, 'deepseek/deepseek-v4.1', 'high')
        _opencode_answer(db_path, 'ses-b', 3, 'other/model-9', 'max')
        meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-a'}

        def read(**kw):
            return ds._term_chat.read_chat_from_meta('ct-o', meta, opencode_root=root, **kw)

        page = read(tail=True)
        self.assertEqual(_running(page), ('deepseek/deepseek-v4.1', 'high'))
        with closing(sqlite3.connect(db_path)) as db:
            db.execute("UPDATE session_message SET time_updated = 9000 WHERE session_id = 'ses-a' AND seq = 1")
            db.commit()
        page = read(cursor=page['cursor'])
        self.assertEqual(_running(page), ('deepseek/deepseek-v4.1', 'high'))
        # This poll's rows hold the old answer alone. Its model is no news, and no query looks for the newest one.
        page = read(cursor=page['cursor'])
        self.assertEqual(_running(page), (None, None))
        # The variant shows as OpenCode recorded it, "default" too.
        _opencode_answer(db_path, 'ses-a', 10000, 'big-pickle', 'default')
        self.assertEqual(_running(read(cursor=page['cursor'])), ('big-pickle', 'default'))

    def test_single_line_multi_event_before_skip_accumulates_without_gaps_or_dups(self):
        # Bug (#4552 D1): cutting mid-line across a 500-event assistant record must track skip offset cleanly.
        blocks = [{'type': 'text', 'text': f'b-{i}'} for i in range(500)]
        roots, _, meta = self._claude_env('multi', [{'type': 'assistant', 'uuid': 'm1', 'message': {'content': blocks}}])
        p1 = ds._term_chat.read_chat_from_meta('ct-1', meta, tail=True, claude_roots=roots)
        p2 = ds._term_chat.read_chat_from_meta('ct-1', meta, before=p1['beforeCursor'], claude_roots=roots)
        p3 = ds._term_chat.read_chat_from_meta('ct-1', meta, before=p2['beforeCursor'], claude_roots=roots)
        self.assertEqual((len(p1['events']), len(p2['events']), len(p3['events'])), (200, 200, 100))
        self.assertEqual((p1['hasMore'], p2['hasMore'], p3['hasMore']), (True, True, False))
        self.assertIsNone(p3['beforeCursor'])
        ids = [e['id'] for e in (p3['events'] + p2['events'] + p1['events'])]
        self.assertEqual(ids, [f'm1:{i}' for i in range(500)])

    def test_4mib_cap_and_before_markers_across_all_sources_and_remote(self):
        # Bug (#4552 D4): dropping leading events at the 4 MiB cap without advancing beforeCursor caused permanent gaps.
        cap = ds._term_chat.TERM_CHAT_MAX_BYTES
        self.assertEqual(cap, 4 * 1024 * 1024)
        big_pad = 'z' * (350 * 1024)

        def collect_all(read_fn, expected_count):
            cur_pg = read_fn(tail=True, before=None)
            self.assertLessEqual(len(json.dumps(cur_pg, separators=(',', ':')).encode('utf-8')), cap)
            all_pages = [cur_pg['events']]
            saw_truncated = cur_pg['truncated']
            bc = cur_pg['beforeCursor']
            guard = 0
            while cur_pg['hasMore']:
                guard += 1
                self.assertLess(guard, 40, 'paging loop did not terminate')
                self.assertTrue(bc)
                cur_pg = read_fn(tail=False, before=bc)
                self.assertLessEqual(len(json.dumps(cur_pg, separators=(',', ':')).encode('utf-8')), cap)
                self.assertEqual(cur_pg['cursor'], '')
                self.assertEqual(cur_pg['reset'], False)
                saw_truncated = saw_truncated or cur_pg['truncated']
                all_pages.insert(0, cur_pg['events'])
                bc = cur_pg['beforeCursor']
            self.assertIsNone(bc)
            self.assertTrue(saw_truncated, 'fixture must exercise the 4 MiB cap')
            flat = [ev for grp in all_pages for ev in grp]
            self.assertEqual(len(flat), expected_count)
            self.assertEqual(len({ev['id'] for ev in flat}), expected_count)
            return flat

        # 1. Claude (20 events x 350 KB = ~7 MB > 4 MiB cap).
        c_recs = [{'type': 'user', 'uuid': f'cl{i:02d}', 'message': {'content': f'c-{i}:{big_pad}'}} for i in range(20)]
        c_roots, _, c_meta = self._claude_env('cap-claude', c_recs)
        flat_c = collect_all(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-c', c_meta, tail=tail, before=before, claude_roots=c_roots), 20)
        self.assertEqual([e['id'] for e in flat_c], [f'cl{i:02d}:0' for i in range(20)])

        # 2. Codex (20 events x 350 KB + session_meta header check on before).
        cx_root = self.tmp / 'codex'
        cx_dir = cx_root / 'sessions' / '2026' / '12' / '30'
        cx_dir.mkdir(parents=True)
        cx_file = cx_dir / 'rollout-1-cx9.jsonl'
        cx_recs = [{'type': 'session_meta', 'payload': {'id': 'cx9'}}] + [
            {'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'x-{i}:{big_pad}'}}
            for i in range(20)
        ]
        cx_file.write_text(_jsonl(cx_recs), encoding='utf-8')
        cx_meta = {'paneId': '%2', 'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cx9', 'transcriptPath': str(cx_file)}
        collect_all(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-x', cx_meta, tail=tail, before=before, codex_root=cx_root), 20)
        # Verify mismatched session_meta is still rejected on before load.
        first_cx = ds._term_chat.read_chat_from_meta('ct-x', cx_meta, tail=True, codex_root=cx_root)
        bad_cx = dict(cx_meta, agentSessionId='wrong')
        with self.assertRaisesRegex(ValueError, 'mismatch'):
            ds._term_chat.read_chat_from_meta('ct-x', bad_cx, before=first_cx['beforeCursor'], codex_root=cx_root)

        # 3. OpenCode (SQLite WAL readonly, 20 events x 350 KB).
        oc_root = self.tmp / 'opencode'
        oc_root.mkdir()
        _make_opencode_db(oc_root / 'opencode.db', 'ses-cap', 20, pad=':' + big_pad)
        oc_meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-cap'}
        flat_oc = collect_all(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-o', oc_meta, tail=tail, before=before, opencode_root=oc_root), 20)
        self.assertEqual([e['id'] for e in flat_oc], [f'm{i:04d}:0' for i in range(20)])

        # 4. Antigravity (20 events x 350 KB).
        ag_root = self.tmp / 'agy'
        ag_dir = ag_root / 'brain' / 'ag9' / '.system_generated' / 'logs'
        ag_dir.mkdir(parents=True)
        ag_file = ag_dir / 'transcript.jsonl'
        ag_recs = [{'step_type': 'agent_response', 'step_index': i, 'content': f'a-{i}:{big_pad}'} for i in range(20)]
        ag_file.write_text(_jsonl(ag_recs), encoding='utf-8')
        ag_meta = {'paneId': '%4', 'kind': 'lane-research', 'cli': 'antigravity', 'agentSessionId': 'ag9'}
        flat_ag = collect_all(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-a', ag_meta, tail=tail, before=before, agy_roots=[str(ag_root)]), 20)
        self.assertEqual([e['id'] for e in flat_ag], [f'agy:{i}:0' for i in range(20)])

        # 5. Foreman (20 events x 350 KB, including paired request/result).
        fm_dir = self.tmp / 'foreman'
        fm_dir.mkdir()
        fm_rows = [
            {'seq': i + 1, 'kind': 'owner' if i % 2 == 0 else 'reply', 'turn': i + 1, 'mark': 'm1',
             'data': {'text': f'f-{i}:{big_pad}'}}
            for i in range(20)
        ]
        (fm_dir / 'turns.jsonl').write_text(_jsonl(fm_rows), encoding='utf-8')
        fm_meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': 'm1',
                   'foremanDir': str(fm_dir), 'foremanCli': 'codex'}
        flat_fm = collect_all(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-f', fm_meta, tail=tail, before=before, foreman_roots=[str(fm_dir)]), 20)
        self.assertEqual([e['id'] for e in flat_fm], [f'fm:{i + 1}' for i in range(20)])

        # 6. Remote host (_remote_main + term_host_capture_chat forwarding before & enforcing 4 MiB cap).
        norm_path = os.path.join(dh.ROOT, '.claude', 'scripts', 'dashboard_server_term_chat_norm.py')
        pane_line = f'%5\tforeman\trepo\tcodex\tm1\t\t{fm_dir}\tcodex\tm1\t/tmp\t0'
        r1 = subprocess.run(
            [sys.executable, '-IS', norm_path, pane_line,
             json.dumps({'sessionId': 'host-ct-f', 'tail': True, 'foremanRoots': [str(fm_dir)]})],
            capture_output=True, text=True, check=True,
        )
        self.assertLessEqual(len(r1.stdout.encode('utf-8')), cap)
        r1_json = json.loads(r1.stdout)
        self.assertEqual((r1_json['truncated'], r1_json['hasMore']), (True, True))
        self.assertTrue(r1_json['beforeCursor'])

        p_trailer = '\n\x1e\n' + json.dumps({'pmeta': 'idle\t\t100\t100\tcodex\t0\t', 'screen': None, 'now': 105, 'kind': 'foreman'})
        r2 = subprocess.run(
            [sys.executable, '-IS', norm_path, pane_line,
             json.dumps({'sessionId': 'host-ct-f', 'before': r1_json['beforeCursor'], 'foremanRoots': [str(fm_dir)]})],
            capture_output=True, text=True, check=True,
        )
        self.assertLessEqual(len(r2.stdout.encode('utf-8')), cap)
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[str(fm_dir)]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess(['ssh'], 0, r2.stdout + p_trailer, '')) as run_ssh:
            got = ds._term_host.term_host_capture_chat('host-ct-f', before=r1_json['beforeCursor'])
        self.assertIn(r1_json['beforeCursor'], run_ssh.call_args.args[0][-1])
        self.assertEqual((got['reset'], got['cursor']), (False, ''))
        self.assertTrue(got['events'])

    def test_opencode_and_foreman_event_paging_without_cap(self):
        # Bug (#4552 D1/D4): OpenCode and Foreman must page 250 events into 200 + 50 with no gaps/duplicates.
        oc_root = self.tmp / 'oc-250'
        oc_root.mkdir()
        _make_opencode_db(oc_root / 'opencode.db', 'ses-250', 250)
        oc_meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-250'}
        o1 = ds._term_chat.read_chat_from_meta('ct-o', oc_meta, tail=True, opencode_root=oc_root)
        o2 = ds._term_chat.read_chat_from_meta('ct-o', oc_meta, before=o1['beforeCursor'], opencode_root=oc_root)
        self.assertEqual((len(o1['events']), o1['hasMore'], len(o2['events']), o2['hasMore']), (200, True, 50, False))
        self.assertEqual([e['id'] for e in (o2['events'] + o1['events'])], [f'm{i:04d}:0' for i in range(250)])

        # Foreman paired request/result split across page boundary must still stay complete when merged.
        fm_dir = self.tmp / 'fm-250'
        fm_dir.mkdir()
        rows = [{'seq': i, 'kind': 'owner', 'turn': i, 'mark': 'm1', 'data': {'text': f'o-{i}'}} for i in range(1, 50)]
        rows.append({'seq': 50, 'kind': 'request', 'turn': 50, 'mark': 'm1', 'data': {'act': 'status'}})
        rows.append({'seq': 51, 'kind': 'result', 'turn': 50, 'mark': 'm1', 'data': {'call': 50, 'ok': True}})
        rows.extend({'seq': i, 'kind': 'reply', 'turn': i, 'mark': 'm1', 'data': {'text': f'r-{i}'}} for i in range(52, 252))
        (fm_dir / 'turns.jsonl').write_text(_jsonl(rows), encoding='utf-8')
        fm_meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': 'm1',
                   'foremanDir': str(fm_dir), 'foremanCli': 'codex'}
        f1 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, tail=True, foreman_roots=[str(fm_dir)])
        f2 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, before=f1['beforeCursor'], foreman_roots=[str(fm_dir)])
        self.assertEqual((len(f1['events']), f1['hasMore'], f2['hasMore']), (200, True, False))
        self.assertIsNone(f2['beforeCursor'])
        # f2 holds request(50) + result(51) as one paired tool event or f1 holds it; never lost.
        all_ids = [e['id'] for e in (f2['events'] + f1['events'])]
        self.assertIn('fm:call:50', all_ids)
        self.assertEqual(len(all_ids), len(set(all_ids)))

    def test_chat_error_reason_headers_distinguish_missing_transcript_and_shell(self):
        # Bug (#4552 D5): raw FileNotFoundError and shell refusals lacked structured headers to separate them
        # from terminal session not found errors.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()

        agy_line = '%4\tlane-research\trepo\tantigravity\tag-missing\t\t\t\t\t/tmp\t0'
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(agy_line + '\n')), \
                mock.patch.object(ds._term_chat_norm, '_find_agy_transcript', return_value=None):
            r_miss = dh.get('/api/terms/ct-agy/chat?tail=1', jar)
        self.assertEqual(r_miss.status, 404)
        self.assertEqual(r_miss.headers.get('X-Chat-Error-Reason'), 'no-transcript')

        sh_line = '%6\tshell-local\trepo\tshell-local\t\t\t\t\t\t/tmp\t0'
        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(sh_line + '\n')):
            r_sh = dh.get('/api/terms/ct-sh/chat?tail=1', jar)
        self.assertEqual(r_sh.status, 400)
        self.assertEqual(r_sh.headers.get('X-Chat-Error-Reason'), 'chat-unsupported')

        # Bug (#4552 E5): remote shell's unsupported chat error mapped to bad-transcript instead of chat-unsupported.
        rem_err = json.dumps({'error': 'invalid', 'message': 'chat transcript is not supported for this session'})
        p_trailer = '\n\x1e\n' + json.dumps({'pmeta': 'idle\t\t100\t100\t\t0\t', 'screen': None, 'now': 105, 'kind': 'shell-local'})
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess(['ssh'], 0, rem_err + p_trailer, '')):
            r_rem_sh = dh.get('/api/terms/host-ct-sh/chat?tail=1', jar)
        self.assertEqual(r_rem_sh.status, 400)
        self.assertEqual(r_rem_sh.headers.get('X-Chat-Error-Reason'), 'chat-unsupported')

        with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux('')):
            r_nosess = dh.get('/api/terms/ct-gone/chat?tail=1', jar)
        self.assertEqual(r_nosess.status, 404)
        self.assertIsNone(r_nosess.headers.get('X-Chat-Error-Reason'))

    def test_foreign_stored_transcript_falls_back_to_pane_cli_folders(self):
        # Bug (#4632): an Antigravity pane whose stored @conveyor_agent_transcript pointed at a Claude
        # transcript failed with 403 "transcript path is outside allowed roots" instead of looking up the
        # session in its own CLI folders or returning 404 no-transcript ("No conversation yet").
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        claude_root = self.tmp / 'claude' / 'projects'
        claude_proj = claude_root / '-tmp-repo'
        claude_proj.mkdir(parents=True)
        claude_file = claude_proj / 'cl-1.jsonl'
        claude_file.write_text(_jsonl([
            {'type': 'user', 'uuid': 'u1', 'message': {'content': 'claude hello'}},
        ]), encoding='utf-8')
        agy_root = self.tmp / 'agy-home'
        agy_tx = agy_root / 'brain' / 'agy-1' / '.system_generated' / 'logs' / 'transcript.jsonl'
        agy_tx.parent.mkdir(parents=True)
        agy_tx.write_text(_jsonl([
            {'step_type': 'user_input', 'step_index': 1, 'content': '<USER_REQUEST>\nagy hello\n</USER_REQUEST>'},
        ]), encoding='utf-8')

        # open_validated_regular itself must still reject the foreign path.
        with self.assertRaisesRegex(ValueError, 'outside allowed roots'):
            ds._term_chat.open_validated_regular(str(claude_file), [str(agy_root)])

        lane_run = mock.Mock(antigravity_folders=lambda home, now: [agy_root], rollouts=lambda root: [])
        wi = mock.Mock(
            config_dir=lambda: str(self.tmp / 'claude'),
            transcripts=lambda sid, project_dir=None: [str(claude_proj / f'{sid}.jsonl')],
        )
        with mock.patch.object(ds._term_chat, '_lane_run_mod', return_value=lane_run), \
                mock.patch.object(ds._term_chat, '_watch_idle_mod', return_value=wi):
            # Antigravity pane with stored Claude path and its own valid Antigravity session id -> 200 Antigravity chat.
            pane_found = f'%4\tlane-research\trepo\tantigravity\tagy-1\t{claude_file}\t\t\t\t/tmp/repo\t0\n'
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(pane_found)):
                r_ok = dh.get('/api/terms/ct-agy-mix/chat?tail=1', jar)
            self.assertEqual(r_ok.status, 200, r_ok.text)
            body = json.loads(r_ok.text)
            self.assertEqual(body['source'], 'antigravity')
            self.assertEqual([e['text'] for e in body['events']], ['agy hello'])

            # Antigravity pane whose session id and stored path are both from Claude -> 404 no-transcript, never 403.
            pane_miss = f'%4\tlane-research\trepo\tantigravity\tcl-1\t{claude_file}\t\t\t\t/tmp/repo\t0\n'
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(pane_miss)):
                r_miss = dh.get('/api/terms/ct-agy-mix/chat?tail=1', jar)
            self.assertEqual(r_miss.status, 404, r_miss.text)
            self.assertEqual(r_miss.headers.get('X-Chat-Error-Reason'), 'no-transcript')
            self.assertNotIn('outside allowed roots', r_miss.text)

            # Claude pane with stored Antigravity path falls back to Claude folders.
            pane_cl = f'%5\tlane-fast\trepo\tclaude\tcl-1\t{agy_tx}\t\t\t\t/tmp/repo\t0\n'
            with mock.patch.object(ds, 'term_tmux_run', return_value=_ok_tmux(pane_cl)):
                r_cl = dh.get('/api/terms/ct-cl-mix/chat?tail=1', jar)
            self.assertEqual(r_cl.status, 200, r_cl.text)
            cl_body = json.loads(r_cl.text)
            self.assertEqual(cl_body['source'], 'claude')
            self.assertEqual([e['text'] for e in cl_body['events']], ['claude hello'])

    def test_parallel_tool_results_survive_page_boundary_across_sources(self):
        # Bug (#4552 E2): cutting at events[cut_idx]'s creating line or seq dropped tool results written on later lines.
        # 1. Claude same-line parallel tool_use blocks (c1, c2) with both tool_results on line 2.
        same_line_recs = [
            {'type': 'assistant', 'uuid': 'a1', 'message': {'content': [
                {'type': 'tool_use', 'id': 'c1', 'name': 'bash', 'input': {'cmd': 'one'}},
                {'type': 'tool_use', 'id': 'c2', 'name': 'bash', 'input': {'cmd': 'two'}},
            ]}},
            {'type': 'user', 'uuid': 'u1', 'message': {'content': [
                {'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'out-1'},
                {'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'out-2'},
            ]}},
        ] + [{'type': 'user', 'uuid': f'n{i:03d}', 'message': {'content': f'm-{i}'}} for i in range(199)]
        c_roots1, _, c_meta1 = self._claude_env('par-same', same_line_recs)
        p1 = ds._term_chat.read_chat_from_meta('ct-1', c_meta1, tail=True, claude_roots=c_roots1)
        p2 = ds._term_chat.read_chat_from_meta('ct-1', c_meta1, before=p1['beforeCursor'], claude_roots=c_roots1)
        self.assertEqual(([e['id'] for e in p2['events']], p2['hasMore']), (['tool:c1'], False))
        self.assertEqual((p2['events'][0]['status'], p2['events'][0]['output']), ('ok', 'out-1'))
        self.assertEqual((p1['events'][0]['id'], p1['events'][0]['status'], p1['events'][0]['output']), ('tool:c2', 'ok', 'out-2'))

        # 2. Claude separate-line tool_use (c1, c2) followed by separate-line tool_results.
        sep_recs = [
            {'type': 'assistant', 'uuid': 'a1', 'message': {'content': [{'type': 'tool_use', 'id': 'c1', 'name': 'bash', 'input': {}}]}},
            {'type': 'assistant', 'uuid': 'a2', 'message': {'content': [{'type': 'tool_use', 'id': 'c2', 'name': 'bash', 'input': {}}]}},
            {'type': 'user', 'uuid': 'u1', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'sep-1'}]}},
            {'type': 'user', 'uuid': 'u2', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'sep-2'}]}},
        ] + [{'type': 'user', 'uuid': f'n{i:03d}', 'message': {'content': f'm-{i}'}} for i in range(199)]
        c_roots2, _, c_meta2 = self._claude_env('par-sep', sep_recs)
        p1 = ds._term_chat.read_chat_from_meta('ct-1', c_meta2, tail=True, claude_roots=c_roots2)
        p2 = ds._term_chat.read_chat_from_meta('ct-1', c_meta2, before=p1['beforeCursor'], claude_roots=c_roots2)
        self.assertEqual(([e['id'] for e in p2['events']], p2['hasMore']), (['tool:c1'], False))
        self.assertEqual((p2['events'][0]['status'], p2['events'][0]['output']), ('ok', 'sep-1'))

        # 3. Codex separate-line function_call (c1, c2) + function_call_output (c1, c2).
        cx_root = self.tmp / 'par-codex'
        cx_dir = cx_root / 'sessions' / '2026' / '12' / '30'
        cx_dir.mkdir(parents=True)
        cx_file = cx_dir / 'rollout-1-cxp.jsonl'
        cx_recs = [
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'xc1', 'name': 'sh', 'arguments': '{}'}},
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'xc2', 'name': 'sh', 'arguments': '{}'}},
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'xc1', 'output': 'cx-out-1'}},
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'xc2', 'output': 'cx-out-2'}},
        ] + [{'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'x-{i}'}} for i in range(199)]
        cx_file.write_text(_jsonl(cx_recs), encoding='utf-8')
        cx_meta = {'paneId': '%2', 'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cxp', 'transcriptPath': str(cx_file)}
        p1 = ds._term_chat.read_chat_from_meta('ct-x', cx_meta, tail=True, codex_root=cx_root)
        p2 = ds._term_chat.read_chat_from_meta('ct-x', cx_meta, before=p1['beforeCursor'], codex_root=cx_root)
        self.assertEqual(([e['id'] for e in p2['events']], p2['hasMore']), (['tool:xc1'], False))
        self.assertEqual((p2['events'][0]['status'], p2['events'][0]['output']), ('ok', 'cx-out-1'))

        # 4. Antigravity separate-line tool_call (c1, c2) + tool_result (c1, c2).
        ag_root = self.tmp / 'par-agy'
        ag_dir = ag_root / 'brain' / 'agp' / '.system_generated' / 'logs'
        ag_dir.mkdir(parents=True)
        ag_file = ag_dir / 'transcript.jsonl'
        ag_recs = [
            {'step_type': 'tool_call', 'step_index': 1, 'id': 'ac1', 'name': 'run', 'args': {}},
            {'step_type': 'tool_call', 'step_index': 2, 'id': 'ac2', 'name': 'run', 'args': {}},
            {'step_type': 'tool_result', 'step_index': 3, 'call_id': 'ac1', 'output': 'ag-out-1'},
            {'step_type': 'tool_result', 'step_index': 4, 'call_id': 'ac2', 'output': 'ag-out-2'},
        ] + [{'step_type': 'agent_response', 'step_index': 5 + i, 'content': f'a-{i}'} for i in range(199)]
        ag_file.write_text(_jsonl(ag_recs), encoding='utf-8')
        ag_meta = {'paneId': '%4', 'kind': 'lane-research', 'cli': 'antigravity', 'agentSessionId': 'agp'}
        p1 = ds._term_chat.read_chat_from_meta('ct-a', ag_meta, tail=True, agy_roots=[str(ag_root)])
        p2 = ds._term_chat.read_chat_from_meta('ct-a', ag_meta, before=p1['beforeCursor'], agy_roots=[str(ag_root)])
        self.assertEqual(([e['id'] for e in p2['events']], p2['hasMore']), (['tool:ac1'], False))
        self.assertEqual((p2['events'][0]['status'], p2['events'][0]['output']), ('ok', 'ag-out-1'))

        # 5. Foreman separate-seq request (1, 2) + result (3, 4).
        fm_dir = self.tmp / 'par-fm'
        fm_dir.mkdir()
        fm_rows = [
            {'seq': 1, 'kind': 'request', 'turn': 1, 'mark': 'm1', 'data': {'act': 'one'}},
            {'seq': 2, 'kind': 'request', 'turn': 1, 'mark': 'm1', 'data': {'act': 'two'}},
            {'seq': 3, 'kind': 'result', 'turn': 1, 'mark': 'm1', 'data': {'call': 1, 'val': 'fm-1'}},
            {'seq': 4, 'kind': 'result', 'turn': 1, 'mark': 'm1', 'data': {'call': 2, 'val': 'fm-2'}},
        ] + [{'seq': 5 + i, 'kind': 'reply', 'turn': 5 + i, 'mark': 'm1', 'data': {'text': f'r-{i}'}} for i in range(199)]
        (fm_dir / 'turns.jsonl').write_text(_jsonl(fm_rows), encoding='utf-8')
        fm_meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': 'm1',
                   'foremanDir': str(fm_dir), 'foremanCli': 'codex'}
        p1 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, tail=True, foreman_roots=[str(fm_dir)])
        p2 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, before=p1['beforeCursor'], foreman_roots=[str(fm_dir)])
        self.assertEqual(([e['id'] for e in p2['events']], p2['hasMore']), (['fm:call:1'], False))
        self.assertEqual(p2['events'][0]['status'], 'ok')
        self.assertIn('fm-1', p2['events'][0]['output'])

    def test_oversized_non_image_record_stays_in_offset_order_without_duplicates(self):
        # Bug (#4552 E3): appending over_evs at the end of events duplicated oversized notices across page boundaries.
        big = 'y' * (ds._term_chat.TERM_CHAT_MAX_LINE_BYTES + 1024)

        def check_source(read_fn):
            p1 = read_fn(tail=True, before=None)
            p2 = read_fn(tail=False, before=p1['beforeCursor'])
            self.assertEqual((len(p1['events']), len(p2['events'])), (200, 50))
            self.assertEqual((p1['hasMore'], p2['hasMore']), (True, False))
            self.assertEqual(p1['events'][0]['metaType'], 'oversized')
            over_id = p1['events'][0]['id']
            combined = p2['events'] + p1['events']
            ids = [e['id'] for e in combined]
            self.assertEqual(ids.count(over_id), 1)
            self.assertEqual(len(ids), len(set(ids)))

        c_recs = [{'type': 'user', 'uuid': f'u{i:03d}', 'message': {'content': f'm-{i}'}} for i in range(50)]
        c_recs.append({'type': 'user', 'uuid': 'big', 'message': {'content': big}})
        c_recs.extend({'type': 'user', 'uuid': f'u{i:03d}', 'message': {'content': f'm-{i}'}} for i in range(51, 250))
        c_roots, _, c_meta = self._claude_env('over-claude', c_recs)
        check_source(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-c', c_meta, tail=tail, before=before, claude_roots=c_roots))

        cx_root = self.tmp / 'over-codex'
        cx_dir = cx_root / 'sessions' / '2026' / '12' / '30'
        cx_dir.mkdir(parents=True)
        cx_file = cx_dir / 'rollout-1-cxo.jsonl'
        cx_recs = [{'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'x-{i}'}} for i in range(50)]
        cx_recs.append({'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': big}})
        cx_recs.extend({'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'x-{i}'}} for i in range(51, 250))
        cx_file.write_text(_jsonl(cx_recs), encoding='utf-8')
        cx_meta = {'paneId': '%2', 'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cxo', 'transcriptPath': str(cx_file)}
        check_source(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-x', cx_meta, tail=tail, before=before, codex_root=cx_root))

        ag_root = self.tmp / 'over-agy'
        ag_dir = ag_root / 'brain' / 'ago' / '.system_generated' / 'logs'
        ag_dir.mkdir(parents=True)
        ag_file = ag_dir / 'transcript.jsonl'
        ag_recs = [{'step_type': 'agent_response', 'step_index': i, 'content': f'a-{i}'} for i in range(50)]
        ag_recs.append({'step_type': 'agent_response', 'step_index': 50, 'content': big})
        ag_recs.extend({'step_type': 'agent_response', 'step_index': i, 'content': f'a-{i}'} for i in range(51, 250))
        ag_file.write_text(_jsonl(ag_recs), encoding='utf-8')
        ag_meta = {'paneId': '%4', 'kind': 'lane-research', 'cli': 'antigravity', 'agentSessionId': 'ago'}
        check_source(lambda tail, before: ds._term_chat.read_chat_from_meta(
            'ct-a', ag_meta, tail=tail, before=before, agy_roots=[str(ag_root)]))

    def test_before_cutoff_preserves_skip_when_last_end_shortens(self):
        # Bug (F1 follow-up of #4552): _before_cutoff() dropped prev_skip when first_start < last_end < prev_end,
        # duplicating previously paged events and reverting completed tools to pending (and naive k_kept + prev_skip
        # would over-skip when only part of the previously trimmed events precede last_end).
        # 1. Foreman proof input: all 200 trimmed events (fm:202..fm:401) have seq < last_end (403).
        fm_dir = self.tmp / 'f1-fm'
        fm_dir.mkdir()
        fm_rows = [
            {'seq': 1, 'kind': 'request', 'turn': 1, 'mark': 'm1', 'data': {'act': 'one'}},
            {'seq': 2, 'kind': 'request', 'turn': 1, 'mark': 'm1', 'data': {'act': 'two'}},
        ] + [
            {'seq': s, 'kind': 'reply', 'turn': s, 'mark': 'm1', 'data': {'text': f'r-{s}'}}
            for s in range(3, 402)
        ] + [
            {'seq': 402, 'kind': 'result', 'turn': 402, 'mark': 'm1', 'data': {'call': 1, 'val': 'fm-1'}},
            {'seq': 403, 'kind': 'result', 'turn': 403, 'mark': 'm1', 'data': {'call': 2, 'val': 'fm-2'}},
        ]
        (fm_dir / 'turns.jsonl').write_text(_jsonl(fm_rows), encoding='utf-8')
        fm_meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': 'm1',
                   'foremanDir': str(fm_dir), 'foremanCli': 'codex'}
        p1 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, tail=True, foreman_roots=[str(fm_dir)])
        p2 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, before=p1['beforeCursor'], foreman_roots=[str(fm_dir)])
        p3 = ds._term_chat.read_chat_from_meta('ct-f', fm_meta, before=p2['beforeCursor'], foreman_roots=[str(fm_dir)])
        self.assertEqual((len(p1['events']), len(p2['events']), len(p3['events'])), (200, 200, 1))
        self.assertEqual((p1['hasMore'], p2['hasMore'], p3['hasMore']), (True, True, False))
        self.assertIsNone(p3['beforeCursor'])
        combined = p3['events'] + p2['events'] + p1['events']
        self.assertEqual(
            [e['id'] for e in combined],
            ['fm:call:1', 'fm:call:2'] + [f'fm:{s}' for s in range(3, 402)],
        )
        self.assertEqual((p3['events'][0]['status'], p2['events'][0]['status']), ('ok', 'ok'))

        # 2. Claude 6-line proof input: line 1 c1, line 2 c2, line 3 200 text blocks, line 4 199 text blocks,
        # line 5 result c1, line 6 result c2.
        c_recs = [
            {'type': 'assistant', 'uuid': 'a1', 'message': {'content': [{'type': 'tool_use', 'id': 'c1', 'name': 'bash', 'input': {}}]}},
            {'type': 'assistant', 'uuid': 'a2', 'message': {'content': [{'type': 'tool_use', 'id': 'c2', 'name': 'bash', 'input': {}}]}},
            {'type': 'assistant', 'uuid': 't3', 'message': {'content': [{'type': 'text', 'text': f'b3-{i}'} for i in range(200)]}},
            {'type': 'assistant', 'uuid': 't4', 'message': {'content': [{'type': 'text', 'text': f'b4-{i}'} for i in range(199)]}},
            {'type': 'user', 'uuid': 'r1', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'out-1'}]}},
            {'type': 'user', 'uuid': 'r2', 'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'out-2'}]}},
        ]
        c_roots, _, c_meta = self._claude_env('f1-claude', c_recs)
        cp1 = ds._term_chat.read_chat_from_meta('ct-c', c_meta, tail=True, claude_roots=c_roots)
        cp2 = ds._term_chat.read_chat_from_meta('ct-c', c_meta, before=cp1['beforeCursor'], claude_roots=c_roots)
        cp3 = ds._term_chat.read_chat_from_meta('ct-c', c_meta, before=cp2['beforeCursor'], claude_roots=c_roots)
        self.assertEqual((len(cp1['events']), len(cp2['events']), len(cp3['events'])), (200, 200, 1))
        self.assertEqual((cp1['hasMore'], cp2['hasMore'], cp3['hasMore']), (True, True, False))
        self.assertIsNone(cp3['beforeCursor'])
        c_combined = cp3['events'] + cp2['events'] + cp1['events']
        expected_c = ['tool:c1', 'tool:c2'] + [f't3:{i}' for i in range(200)] + [f't4:{i}' for i in range(199)]
        self.assertEqual([e['id'] for e in c_combined], expected_c)
        self.assertEqual((cp3['events'][0]['status'], cp2['events'][0]['status']), ('ok', 'ok'))

        # 3. Partial-overlap Foreman input: only 50 of 200 trimmed events have seq < last_end (253).
        fm_part_dir = self.tmp / 'f1-fm-part'
        fm_part_dir.mkdir()
        fm_part_rows = [
            {'seq': 1, 'kind': 'request', 'turn': 1, 'mark': 'm1', 'data': {'act': 'one'}},
            {'seq': 2, 'kind': 'request', 'turn': 1, 'mark': 'm1', 'data': {'act': 'two'}},
        ] + [
            {'seq': s, 'kind': 'reply', 'turn': s, 'mark': 'm1', 'data': {'text': f'r-{s}'}}
            for s in range(3, 252)
        ] + [
            {'seq': 252, 'kind': 'result', 'turn': 252, 'mark': 'm1', 'data': {'call': 1, 'val': 'fm-1'}},
        ] + [
            {'seq': s, 'kind': 'reply', 'turn': s, 'mark': 'm1', 'data': {'text': f'r-{s}'}}
            for s in range(253, 403)
        ] + [
            {'seq': 403, 'kind': 'result', 'turn': 403, 'mark': 'm1', 'data': {'call': 2, 'val': 'fm-2'}},
        ]
        (fm_part_dir / 'turns.jsonl').write_text(_jsonl(fm_part_rows), encoding='utf-8')
        fm_part_meta = {'paneId': '%5', 'kind': 'foreman', 'cli': 'codex', 'agentSessionId': 'm1',
                        'foremanDir': str(fm_part_dir), 'foremanCli': 'codex'}
        pp1 = ds._term_chat.read_chat_from_meta('ct-fp', fm_part_meta, tail=True, foreman_roots=[str(fm_part_dir)])
        pp2 = ds._term_chat.read_chat_from_meta('ct-fp', fm_part_meta, before=pp1['beforeCursor'], foreman_roots=[str(fm_part_dir)])
        pp3 = ds._term_chat.read_chat_from_meta('ct-fp', fm_part_meta, before=pp2['beforeCursor'], foreman_roots=[str(fm_part_dir)])
        self.assertEqual((len(pp1['events']), len(pp2['events']), len(pp3['events'])), (200, 200, 1))
        self.assertEqual((pp1['hasMore'], pp2['hasMore'], pp3['hasMore']), (True, True, False))
        self.assertIsNone(pp3['beforeCursor'])
        pp_combined = pp3['events'] + pp2['events'] + pp1['events']
        expected_pp = (
            ['fm:call:1', 'fm:call:2']
            + [f'fm:{s}' for s in range(3, 252)]
            + [f'fm:{s}' for s in range(253, 403)]
        )
        self.assertEqual([e['id'] for e in pp_combined], expected_pp)
        self.assertEqual((pp3['events'][0]['status'], pp2['events'][0]['status']), ('ok', 'ok'))

    def test_codex_duplicate_text_image_tracks_origin_across_cutoff(self):
        # Bug (F2 follow-up of #4552): _normalize_codex() continued before _mark_new_origins() after appending an
        # image event in the duplicate-text branch, causing KeyError in _before_cutoff().
        cx_root = self.tmp / 'f2-codex'
        cx_dir = cx_root / 'sessions' / '2026' / '12' / '30'
        cx_dir.mkdir(parents=True)
        cx_file = cx_dir / 'rollout-1-cxf2.jsonl'
        cx_recs = [
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'xc1', 'name': 'sh', 'arguments': '{}'}},
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'xc2', 'name': 'sh', 'arguments': '{}'}},
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'xc1', 'output': 'cx-out-1'}},
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'xc2', 'output': 'cx-out-2'}},
        ] + [
            {'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': f'msg-{i}'}}
            for i in range(197)
        ] + [
            {'type': 'event_msg', 'payload': {'type': 'agent_message', 'message': 'final'}},
            {'type': 'response_item', 'payload': {
                'type': 'message', 'role': 'assistant',
                'content': [
                    {'type': 'text', 'text': 'final'},
                    {'type': 'input_image', 'image_url': 'data:image/png;base64,iVBORw0KGgo='},
                ],
            }},
        ]
        cx_file.write_text(_jsonl(cx_recs), encoding='utf-8')
        cx_meta = {'paneId': '%2', 'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cxf2', 'transcriptPath': str(cx_file)}
        p1 = ds._term_chat.read_chat_from_meta('ct-x', cx_meta, tail=True, codex_root=cx_root)
        p2 = ds._term_chat.read_chat_from_meta('ct-x', cx_meta, before=p1['beforeCursor'], codex_root=cx_root)
        self.assertEqual((len(p1['events']), len(p2['events'])), (200, 1))
        self.assertEqual((p1['hasMore'], p2['hasMore']), (True, False))
        self.assertIsNone(p2['beforeCursor'])
        self.assertTrue(p1['events'][-1]['id'].startswith('codex:mi:'))
        self.assertEqual(len(p1['events'][-1]['images']), 1)
        self.assertEqual((p2['events'][0]['id'], p2['events'][0]['status']), ('tool:xc1', 'ok'))
        self.assertEqual((p1['events'][0]['id'], p1['events'][0]['status']), ('tool:xc2', 'ok'))

    def test_remote_child_done_unbounded_trailer_and_stdin(self):
        # Bugs (#4954 E1/E2/E3): capping childDone at 256 reopens older child logs in long sessions;
        # embedding childDone inside chat_raw pushes a capped 4 MiB page over the SSH reader limit;
        # passing update_background opts on argv exceeds Linux's 131,072-byte argument limit.
        import dashboard_server_term_chat_tasks as chat_tasks
        import dashboard_server_term_state as term_state

        home = Path(self.tmp) / 'rem-e123'
        ag_root = home / '.gemini' / 'antigravity-cli'
        log_path = ag_root / 'brain' / 's-many' / '.system_generated' / 'logs' / 'transcript.jsonl'
        child_dir = ag_root / 'brain' / 'c-shared' / '.system_generated' / 'logs'
        log_path.parent.mkdir(parents=True)
        child_dir.mkdir(parents=True)
        child_path = child_dir / 'transcript.jsonl'
        child_path.write_text(_jsonl([{'step_index': 1, 'type': 'PLANNER_RESPONSE', 'content': 'done'}]), encoding='utf-8')
        recs = []
        for i in range(257):
            aid = f'{i:08x}-1111-2222-3333-444444444444'
            cid = f'c-{i}'
            recs.append({'step_index': i * 3 + 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:00Z',
                         'tool_calls': [{'id': cid, 'name': 'invoke_subagent', 'args': {'Role': json.dumps('Worker')}}]})
            recs.append({'step_index': i * 3 + 2, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:01Z',
                         'content': f'Created the following subagent: {json.dumps({"conversationId": aid, "role": "Worker", "logAbsoluteUri": child_path.as_uri()})}'})
            recs.append({'step_index': i * 3 + 3, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:10Z',
                         'content': f'<SYSTEM_MESSAGE>\n[Message] timestamp=2027-01-01T10:00:10Z sender={aid} priority=MESSAGE_PRIORITY_HIGH content=Done.\n</SYSTEM_MESSAGE>'})
        log_path.write_text(_jsonl(recs), encoding='utf-8')
        hook = "import os,sys\nsys.addaudithook(lambda e,a: e=='open' and os.write(2,f'{a[0]}\\n'.encode()))\n"
        pane = f'%9\tlane-fast\trepo\tantigravity\ts-many\t{log_path}\t\t\t\t/tmp\t0'
        trailer = json.dumps({'pmeta': 'idle\t\t100\t100\tantigravity\t0\t', 'screen': None, 'now': 105, 'kind': 'lane-fast'})
        env, opened, seen_cmds = dict(os.environ, HOME=str(home)), [], []

        def run_remote(argv, *_args, **_kw):
            seen_cmds.append(argv[-1])
            parts = shlex.split(argv[-1])
            opts_raw = [a for a in parts if a.startswith('{"')]
            is_bg = not opts_raw
            run = subprocess.run([sys.executable, '-IS', '-', '' if is_bg else pane, *opts_raw],
                                 input=hook + _kw['stdin'], capture_output=True, text=True, check=True, env=env)
            opened.append(run.stderr.splitlines())
            return subprocess.CompletedProcess(argv, 0, run.stdout if is_bg else run.stdout + '\n\x1e\n' + trailer, '')

        host = ds._term_host
        bg_meta = {'kind': 'lane-fast', 'repo': 'repo', 'cli': 'antigravity', 'agentSessionId': 's-many', 'transcriptPath': str(log_path)}
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(host, '_term_run_isolated_ssh', side_effect=run_remote):
            rows = [{'id': 'host-ct-many'}]
            term_state.update_background(rows, {'host-ct-many': bg_meta}, 'ops@box.example.com')
            self.assertEqual(len(chat_tasks.child_done_entry('host-ct-many')), 257)
            self.assertIn('c-shared', opened[-1])
            term_state.update_background(rows, {'host-ct-many': bg_meta}, 'ops@box.example.com')
            self.assertNotIn('c-shared', opened[-1])
            host.term_host_capture_chat('host-ct-many', tail=True)
            self.assertNotIn('childDone', seen_cmds[-1])
            self.assertNotIn('c-shared', opened[-1])

        # E2: Exact 4 MiB page succeeds with a childDone trailer; +1 byte or bad/oversized trailer fails 502.
        lim = ds._term_host.TERM_HISTORY_MAX_BYTES
        prefix = '{"events":[],"pad":"'
        suffix = '"}'
        exact = prefix + ('a' * (lim - len(prefix) - len(suffix))) + suffix
        self.assertEqual(len(exact.encode('utf-8')), lim)
        ok_reply = subprocess.CompletedProcess(
            ['ssh'], 0, exact + chat_tasks.CHILD_DONE_SEP + '["0123456789abcdef"]\n\x1e\n' + trailer, '')
        over_reply = subprocess.CompletedProcess(
            ['ssh'], 0, exact + ' ' + chat_tasks.CHILD_DONE_SEP + '["0123456789abcdef"]\n\x1e\n' + trailer, '')
        bad_done_reply = subprocess.CompletedProcess(
            ['ssh'], 0, '{"events":[]}' + chat_tasks.CHILD_DONE_SEP + 'not-json\n\x1e\n' + trailer, '')
        over_done_reply = subprocess.CompletedProcess(
            ['ssh'], 0, '{"events":[]}' + chat_tasks.CHILD_DONE_SEP + '[' + ('"' + '0' * 16 + '",') * (lim // 19 + 2) + ']\n\x1e\n' + trailer, '')
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]):
            with mock.patch.object(host, '_term_run_isolated_ssh', return_value=ok_reply):
                page = host.term_host_capture_chat('host-ct-cap', tail=True)
                self.assertEqual(len(page['pad']), lim - len(prefix) - len(suffix))
                self.assertEqual(chat_tasks.child_done_entry('host-ct-cap'), ['0123456789abcdef'])
            for bad in (over_reply, bad_done_reply, over_done_reply):
                with mock.patch.object(host, '_term_run_isolated_ssh', return_value=bad), \
                        self.assertRaises(ds._auth.Refused) as ctx:
                    host.term_host_capture_chat('host-ct-cap', tail=True)
                self.assertEqual(ctx.exception.code, 502)

        # E3: 27 sessions x 256 signatures (>131,072 bytes) stay off argv and execute over stdin.
        many_bg = {f'host-ct-b{i}': {'kind': 'lane-fast', 'repo': 'repo', 'cli': 'antigravity',
                                     'agentSessionId': f'sb-{i}', 'transcriptPath': str(log_path)}
                   for i in range(27)}
        many_sigs = {sid: [f'{i:016x}' for i in range(256)] for sid in many_bg}
        many_rows = [{'id': sid} for sid in many_bg]
        seen_bg_cmds = []

        def run_bg_only(argv, *_args, **_kw):
            seen_bg_cmds.append(argv[-1])
            run = subprocess.run([sys.executable, '-IS', '-', ''],
                                 input=_kw['stdin'], capture_output=True, text=True, check=True, env=env)
            return subprocess.CompletedProcess(argv, 0, run.stdout, '')

        with mock.patch.dict(chat_tasks._remote_child_done, many_sigs, clear=True), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(host, '_term_run_isolated_ssh', side_effect=run_bg_only):
            term_state.update_background(many_rows, many_bg, 'ops@box.example.com')
        self.assertEqual(seen_bg_cmds, ["python3 -IS - ''"])
        self.assertTrue(all('agentBackgroundError' not in r for r in many_rows))

    def test_4954_f1_remote_chat_and_session_list_skip_done_agy_child(self):
        # Bug (#4954 F1): remote Chat and update_background() spawn fresh Python processes,
        # losing child_done and reopening completed Antigravity child logs on every refresh.
        import dashboard_server_term_chat_tasks as chat_tasks
        import dashboard_server_term_state as term_state

        home = self.tmp / 'rem-home'
        ag_root = home / '.gemini' / 'antigravity-cli'
        log_path = ag_root / 'brain' / 's-rem' / '.system_generated' / 'logs' / 'transcript.jsonl'
        child_path = ag_root / 'brain' / 'c-rem' / '.system_generated' / 'logs' / 'transcript.jsonl'
        log_path.parent.mkdir(parents=True)
        child_path.parent.mkdir(parents=True)
        child_path.write_text(_jsonl([{'step_index': 1, 'type': 'PLANNER_RESPONSE', 'content': 'done'}]), encoding='utf-8')
        aid = 'bbbbbbbb-1111-2222-3333-444444444444'
        end_msg = {'step_index': 3, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:10Z',
                   'content': f'<SYSTEM_MESSAGE>\n[Message] timestamp=2027-01-01T10:00:10Z sender={aid} priority=MESSAGE_PRIORITY_HIGH content=Done.\n</SYSTEM_MESSAGE>'}
        recs = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:00Z',
             'tool_calls': [{'id': 'c-sub', 'name': 'invoke_subagent', 'args': {'Role': json.dumps('Checker')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:01Z',
             'content': f'Created the following subagent: {json.dumps({"conversationId": aid, "role": "Checker", "logAbsoluteUri": child_path.as_uri()})}'},
            end_msg,
        ]
        log_path.write_text(_jsonl(recs), encoding='utf-8')
        hook = "import os,sys\nsys.addaudithook(lambda e,a: e=='open' and os.write(2,f'{a[0]}\\n'.encode()))\n"
        pane = f'%9\tlane-fast\trepo\tantigravity\ts-rem\t{log_path}\t\t\t\t/tmp\t0'
        trailer = json.dumps({'pmeta': 'idle\t\t100\t100\tantigravity\t0\t', 'screen': None, 'now': 105, 'kind': 'lane-fast'})
        env, opened = dict(os.environ, HOME=str(home)), []

        def run_remote(argv, *_args, **_kw):
            parts = shlex.split(argv[-1])
            opts_raw = [a for a in parts if a.startswith('{"')]
            is_bg = not opts_raw
            run = subprocess.run([sys.executable, '-IS', '-', '' if is_bg else pane, *opts_raw],
                                 input=hook + _kw['stdin'], capture_output=True, text=True, check=True, env=env)
            opened.append(run.stderr.splitlines())
            return subprocess.CompletedProcess(argv, 0, run.stdout if is_bg else run.stdout + '\n\x1e\n' + trailer, '')

        host = ds._term_host
        bg_meta = {'kind': 'lane-fast', 'repo': 'repo', 'cli': 'antigravity', 'agentSessionId': 's-rem', 'transcriptPath': str(log_path)}
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(host, '_term_run_isolated_ssh', side_effect=run_remote):
            rows = [{'id': 'host-ct-rem'}]
            term_state.update_background(rows, {'host-ct-rem': bg_meta}, 'ops@box.example.com')
            self.assertNotIn('agentBackground', rows[0])
            self.assertIn('c-rem', opened[-1])
            term_state.update_background(rows, {'host-ct-rem': bg_meta}, 'ops@box.example.com')
            self.assertNotIn('c-rem', opened[-1])
            page = host.term_host_capture_chat('host-ct-rem', tail=True)
            self.assertEqual(page['background'], [])
            self.assertNotIn('childDone', page)
            self.assertNotIn('c-rem', opened[-1])
            host.term_host_capture_chat('host-ct-rem', tail=True)
            self.assertNotIn('c-rem', opened[-1])
            recs.append({'step_index': 4, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:20Z',
                         'tool_calls': [{'id': 'c-msg', 'name': 'send_message', 'args': {'Recipient': json.dumps(aid), 'Message': json.dumps('more')}}]})
            recs.append({'step_index': 5, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:30Z',
                         'content': end_msg['content'].replace('10:00:10Z', '10:00:30Z')})
            log_path.write_text(_jsonl(recs), encoding='utf-8')
            child_path.write_text(_jsonl([{'step_index': 2, 'type': 'PLANNER_RESPONSE', 'content': '',
                                           'tool_calls': [{'id': 'ch-2', 'name': 'run_command', 'args': {'CommandLine': json.dumps('ls')}}]}]), encoding='utf-8')
            resumed = host.term_host_capture_chat('host-ct-rem', tail=True)
            self.assertIn('c-rem', opened[-1])
            self.assertEqual([t['id'] for t in resumed['background']], ['tool:c-msg'])
            self.assertIsNone(chat_tasks.child_done_entry('host-ct-rem'))
        # Invalid childDone payloads from a remote host fail closed instead of being ignored.
        bad_bg = subprocess.CompletedProcess(['ssh'], 0, json.dumps({'counts': {'host-ct-rem': 0}, 'childDone': {'host-ct-rem': ['bad']}}), '')
        bad_chat = subprocess.CompletedProcess(
            ['ssh'], 0, json.dumps({'events': []}) + chat_tasks.CHILD_DONE_SEP + '["bad"]\n\x1e\n' + trailer, '')
        with mock.patch.object(host, '_term_require_remote_host', return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]):
            with mock.patch.object(host, '_term_run_isolated_ssh', return_value=bad_bg):
                bad_rows = [{'id': 'host-ct-rem'}]
                term_state.update_background(bad_rows, {'host-ct-rem': bg_meta}, 'ops@box.example.com')
                self.assertIn('invalid remote background task counts', bad_rows[0]['agentBackgroundError'])
            with mock.patch.object(host, '_term_run_isolated_ssh', return_value=bad_chat), \
                    self.assertRaises(ds._auth.Refused):
                host.term_host_capture_chat('host-ct-rem', tail=True)


if __name__ == '__main__':
    unittest.main()
