# SPDX-License-Identifier: Apache-2.0
"""Tests for background command completion matching and plain hook feedback in Chat (#4601)."""
import json
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds


def _jsonl(records):
    return ''.join(json.dumps(r) + '\n' for r in records)


def _raw(records):
    return [(i, (json.dumps(r) + '\n').encode('utf-8')) for i, r in enumerate(records)]


class TerminalChatBgTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def test_bg_commands_and_plain_hook_feedback(self):
        # Bug (#4601): Antigravity [Message] ... sender=<id>/task-9 matched header as label and defaulted
        # missing/inline exit codes to 0; finished bg commands cut runs; Stop hook kept blocking error frame.
        from dashboard_server_term_chat_step import (
            parse_agy_system_message,
            parse_hook_feedback,
        )

        tid_ok = '1423f9ad-1111-2222-3333-444455556666/task-9'
        tid_fail = '1423f9ad-1111-2222-3333-444455556666/task-10'
        tid_stop = '1423f9ad-1111-2222-3333-444455556666/task-11'
        tid_nocode = '1423f9ad-1111-2222-3333-444455556666/task-12'

        recs = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z',
             'tool_calls': [{'id': 'c-ok', 'name': 'run_command', 'args': {'CommandLine': json.dumps('make ok')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:00:01Z',
             'content': f'Created At: 2026-12-30T10:00:00Z\nCompleted At: 2026-12-30T10:00:01Z\nCommand is still running in the background. Task id: "{tid_ok}"\n'},
            {'step_index': 3, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:10Z', 'sender': tid_ok,
             'content': f'[Message] timestamp=2026-12-30T10:00:10Z sender={tid_ok} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_ok}" finished with result: all green Command exited with code 0.'},
            {'step_index': 4, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:11Z',
             'tool_calls': [{'id': 'c-fail', 'name': 'run_command', 'args': {'CommandLine': json.dumps('make fail')}}]},
            {'step_index': 5, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:00:12Z',
             'content': f'Command running in background with ID: {tid_fail}'},
            {'step_index': 6, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:25Z', 'sender': tid_fail,
             'content': f'[Message] timestamp=2026-12-30T10:00:25Z sender={tid_fail} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_fail}" finished with result: boom detail\nCommand exited with code 1.'},
            {'step_index': 7, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:26Z',
             'tool_calls': [
                 {'id': 'c-stop', 'name': 'run_command', 'args': {'CommandLine': json.dumps('sleep 99')}},
                 {'id': 'c-kill', 'name': 'manage_task', 'args': {'Action': json.dumps('kill'), 'TaskId': json.dumps(tid_stop)}},
             ]},
            {'step_index': 8, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:00:27Z',
             'content': f'Task id: {tid_stop}'},
            {'step_index': 9, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2026-12-30T10:00:28Z',
             'content': 'killed'},
            {'step_index': 10, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:30Z', 'sender': tid_stop,
             'content': f'[Message] timestamp=2026-12-30T10:00:30Z sender={tid_stop} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_stop}" finished with result: Command exited with code 143.'},
            {'step_index': 11, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:31Z',
             'tool_calls': [{'id': 'c-nc', 'name': 'run_command', 'args': {'CommandLine': json.dumps('mystery')}}]},
            {'step_index': 12, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:00:32Z',
             'content': f'Task id: {tid_nocode}'},
            {'step_index': 13, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:35Z', 'sender': tid_nocode,
             'content': f'[Message] timestamp=2026-12-30T10:00:35Z sender={tid_nocode} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_nocode}" failed with result: disk full'},
            {'step_index': 14, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:36Z',
             'content': '[Message] timestamp=2026-12-30T10:00:36Z sender=orphan/task-99 priority=MESSAGE_PRIORITY_HIGH content=Task id "orphan/task-99" finished with result: bad output Command exited with code 2.'},
            {'step_index': 15, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:37Z',
             'content': '[Message] timestamp=2026-12-30T10:00:37Z sender=orphan/task-98 priority=MESSAGE_PRIORITY_HIGH content=Task id "orphan/task-98" finished with result: fine Command exited with code 0.'},
        ]
        evs = ds._term_chat_norm._normalize_antigravity(_raw(recs), [], session_repo='conveyor-belt')
        tools = {e['callId']: e for e in evs if e['kind'] == 'tool'}
        self.assertEqual((tools['c-ok']['status'], tools['c-ok']['exitCode'], tools['c-ok']['output'], tools['c-ok']['durationSec']),
                         ('ok', 0, 'all green', 10.0))
        self.assertEqual((tools['c-fail']['status'], tools['c-fail']['isError'], tools['c-fail']['exitCode'], tools['c-fail']['output'], tools['c-fail']['durationSec']),
                         ('error', True, 1, 'boom detail', 14.0))
        self.assertEqual((tools['c-stop']['status'], tools['c-stop']['isError'], tools['c-stop']['exitCode'], tools['c-stop']['output']),
                         ('stopped', False, 143, ''))
        self.assertEqual(tools['c-nc']['status'], 'error')
        self.assertNotIn('exitCode', tools['c-nc'])

        metas = [e for e in evs if e['kind'] == 'meta']
        self.assertEqual([(m['metaType'], m['text'], m.get('detail'), m.get('exitCode')) for m in metas], [
            ('task-notification', 'Background command failed (exit code 2)', 'bad output', 2),
        ])
        blob = json.dumps(metas)
        for bad in ('orphan/task-99', 'MESSAGE_PRIORITY_HIGH', 'timestamp=', 'sender='):
            self.assertNotIn(bad, blob)

        # Missing exit code in orphan failure must never print (exit code 0).
        self.assertEqual(
            parse_agy_system_message(f'Task id "{tid_nocode}" failed with result: disk full'),
            ('task-notification', 'Background command failed', 'disk full'),
        )
        self.assertIsNone(
            parse_agy_system_message(f'[Message] timestamp=2026-12-30T10:00:10Z sender={tid_ok} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_ok}" finished with result: ok Command exited with code 0.')
        )

        # Incremental cursor poll matches bg completion to a step sent in the previous poll.
        aroot = self.tmp / 'agy-bg-inc'
        tpath = aroot / 'brain' / 'bg-inc' / '.system_generated' / 'logs' / 'transcript.jsonl'
        tpath.parent.mkdir(parents=True)
        tpath.write_text(_jsonl(recs[:2]), encoding='utf-8')
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'antigravity', 'agentSessionId': 'bg-inc'}
        p1 = ds._term_chat_norm.read_chat_from_meta('ct-bg', meta, agy_roots=[str(aroot)])
        # A launch used to look complete before the exit notification arrived.
        self.assertEqual([(e['callId'], e['status']) for e in p1['events'] if e['kind'] == 'tool'],
                         [('c-ok', 'running')])
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(_jsonl(recs[2:3]))
        p2 = ds._term_chat_norm.read_chat_from_meta('ct-bg', meta, cursor=p1['cursor'], agy_roots=[str(aroot)])
        self.assertEqual(len(p2['events']), 1)
        upd = p2['events'][0]
        self.assertEqual((upd['id'], upd['bgUpdate'], upd['status'], upd['exitCode'], upd['output']),
                         ('tool:c-ok', True, 'ok', 0, 'all green'))

        # E1: Antigravity incremental poll starting with user_input still scans later SYSTEM_MESSAGE for bg context.
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(_jsonl([
                {'step_index': 20, 'type': 'USER_INPUT', 'created_at': '2026-12-30T10:00:11Z', 'content': 'next prompt'},
                {'step_index': 21, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:12Z', 'sender': tid_ok,
                 'content': f'[Message] timestamp=2026-12-30T10:00:12Z sender={tid_ok} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_ok}" finished with result: retry boom Command exited with code 1.'},
            ]))
        p3 = ds._term_chat_norm.read_chat_from_meta('ct-bg', meta, cursor=p2['cursor'], agy_roots=[str(aroot)])
        self.assertEqual([(e.get('id'), e.get('bgUpdate'), e.get('status'), e.get('exitCode')) for e in p3['events'] if e['kind'] != 'user'],
                         [('tool:c-ok', True, 'error', 1)])

        # E1: Codex incremental poll starting with task_complete still scans later <task-notification> for bg context.
        cx_root = self.tmp / 'codex-bg-inc'
        cx_file = cx_root / 'sessions' / '2026' / '12' / '30' / 'rollout-bg.jsonl'
        cx_file.parent.mkdir(parents=True)
        cx_file.write_text(_jsonl([
            {'timestamp': '2026-12-30T10:00:00Z', 'type': 'session_meta', 'payload': {'id': 'cx-bg-1'}},
            {'timestamp': '2026-12-30T10:00:01Z', 'type': 'response_item', 'payload': {
                'type': 'function_call', 'call_id': 'cx-c1', 'name': 'exec_command', 'arguments': json.dumps({'cmd': 'make'})}},
            {'timestamp': '2026-12-30T10:00:02Z', 'type': 'response_item', 'payload': {
                'type': 'function_call_output', 'call_id': 'cx-c1', 'output': 'Command running in background with ID: cx-tid-1'}},
        ]), encoding='utf-8')
        cx_meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'codex', 'agentSessionId': 'cx-bg-1'}
        cp1 = ds._term_chat_norm.read_chat_from_meta('ct-cx-bg', cx_meta, codex_root=str(cx_root))
        self.assertEqual([(e['callId'], e['status']) for e in cp1['events'] if e['kind'] == 'tool'],
                         [('cx-c1', 'running')])
        with open(cx_file, 'a', encoding='utf-8') as f:
            f.write(_jsonl([
                {'timestamp': '2026-12-30T10:00:03Z', 'type': 'event_msg', 'payload': {'type': 'task_complete'}},
                {'timestamp': '2026-12-30T10:00:10Z', 'type': 'response_item', 'payload': {
                    'type': 'message', 'role': 'developer', 'id': 'cx-notif-1',
                    'content': '<task-notification>\n<task-id>cx-tid-1</task-id>\n<status>failed</status>\n<summary>Background command failed (exit code 2)</summary>\n<result>cx boom</result>\n</task-notification>'}},
            ]))
        cp2 = ds._term_chat_norm.read_chat_from_meta('ct-cx-bg', cx_meta, cursor=cp1['cursor'], codex_root=str(cx_root))
        self.assertEqual([(e.get('id'), e.get('callId'), e.get('bgUpdate'), e.get('status'), e.get('exitCode')) for e in cp2['events']],
                         [('tool:cx-c1', 'cx-c1', True, 'error', 2)])

        # E2 + E4: OpenCode matched notification updates in place, incremental loads prior bg_tasks,
        # and tail pagination surfaces a failure whose starting step was cut before base_cut.
        oc_root = self.tmp / 'opencode-bg'
        oc_root.mkdir(parents=True)
        oc_db = oc_root / 'opencode.db'
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INTEGER, time_updated INTEGER, data TEXT)')
            db.execute('CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INTEGER, type TEXT, call_id TEXT, time_updated INTEGER, data TEXT)')
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('m1', 'oc-bg-1', 'assistant', 1, 1735552800000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-bg-1', 'm1', 0, 'tool', 'oc-call-1', 1735552800000,
                json.dumps({'tool': 'bash', 'state': {'status': 'completed', 'input': {'command': 'make'}, 'output': 'Task id: oc-tid-1'}}),
            ))
            db.commit()
        oc_meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'opencode', 'agentSessionId': 'oc-bg-1'}
        # A completed OpenCode launch can still have a running background command.
        launch = ds._term_chat_norm.read_chat_from_meta('ct-oc-bg', oc_meta, opencode_root=str(oc_root))
        self.assertEqual([(e['id'], e['status']) for e in launch['events']], [('m1:0', 'running')])
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('m2', 'oc-bg-1', 'user', 2, 1735552805000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-bg-1', 'm2', 0, 'text', None, 1735552805000,
                json.dumps({'text': '<task-notification>\n<task-id>oc-tid-1</task-id>\n<status>completed</status>\n<result>oc ok</result>\n</task-notification>'}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('m3', 'oc-tail-1', 'assistant', 1, 1735552800000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-tail-1', 'm3', 0, 'tool', 'oct-1', 1735552800000,
                json.dumps({'tool': 'bash', 'state': {'status': 'completed', 'input': {'command': 'make'}, 'output': 'Task id: oct-tid-1'}}),
            ))
            for i in range(2, 207):
                db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', (f'mt-{i}', 'oc-tail-1', 'assistant', i, 1735552800000 + i, None))
                db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                    'oc-tail-1', f'mt-{i}', 0, 'text', None, 1735552800000 + i, json.dumps({'text': f'step {i}'}),
                ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('mt-end', 'oc-tail-1', 'user', 210, 1735552810000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-tail-1', 'mt-end', 0, 'text', None, 1735552810000,
                json.dumps({'text': '<task-notification>\n<task-id>oct-tid-1</task-id>\n<status>failed</status>\n<summary>Background command failed (exit code 3)</summary>\n<result>oc tail boom</result>\n</task-notification>'}),
            ))
            db.commit()
        op1 = ds._term_chat_norm.read_chat_from_meta('ct-oc-bg', oc_meta, opencode_root=str(oc_root))
        self.assertEqual([(e['id'], e['status'], e['output']) for e in op1['events']], [('m1:0', 'ok', 'oc ok')])
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('m4', 'oc-bg-1', 'user', 3, 1735552820000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-bg-1', 'm4', 0, 'text', None, 1735552820000,
                json.dumps({'text': '<task-notification>\n<task-id>oc-tid-1</task-id>\n<status>failed</status>\n<summary>Background command failed (exit code 1)</summary>\n<result>oc fail</result>\n</task-notification>'}),
            ))
            db.commit()
        op2 = ds._term_chat_norm.read_chat_from_meta('ct-oc-bg', oc_meta, cursor=op1['cursor'], opencode_root=str(oc_root))
        self.assertEqual([(e.get('callId'), e.get('bgUpdate'), e.get('status'), e.get('exitCode')) for e in op2['events']],
                         [('oc-call-1', True, 'error', 1)])
        oc_tail = ds._term_chat_norm.read_chat_from_meta(
            'ct-oc-tail', dict(oc_meta, agentSessionId='oc-tail-1'), tail=True, opencode_root=str(oc_root),
        )
        self.assertEqual([(e.get('metaType'), e.get('text')) for e in oc_tail['events'] if e['kind'] == 'meta'],
                         [('task-notification', 'Background command failed (exit code 3)')])

        # E4: JSONL tail pagination surfaces a failure whose starting step sits before base_cut.
        jt_path = self.tmp / 'agy-tail-bg' / 'brain' / 't1' / '.system_generated' / 'logs' / 'transcript.jsonl'
        jt_path.parent.mkdir(parents=True)
        jt_recs = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z',
             'tool_calls': [{'id': 'jt-1', 'name': 'run_command', 'args': {'CommandLine': json.dumps('make')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:00:01Z',
             'content': 'Task id: jt/task-1'},
        ] + [
            {'step_index': i, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:02Z', 'content': f'msg {i}'}
            for i in range(3, 208)
        ] + [
            {'step_index': 209, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:20Z', 'sender': 'jt/task-1',
             'content': '[Message] timestamp=2026-12-30T10:00:20Z sender=jt/task-1 priority=MESSAGE_PRIORITY_HIGH content=Task id "jt/task-1" finished with result: tail boom Command exited with code 4.'},
        ]
        jt_path.write_text(_jsonl(jt_recs), encoding='utf-8')
        jt_page = ds._term_chat_norm.read_chat_from_meta(
            'ct-jt', dict(meta, agentSessionId='t1'), tail=True, agy_roots=[str(self.tmp / 'agy-tail-bg')],
        )
        self.assertEqual([(e.get('metaType'), e.get('text')) for e in jt_page['events'] if e['kind'] == 'meta'],
                         [('task-notification', 'Background command failed (exit code 4)')])

        # D4 + hook feedback formatting.
        raw_cw = 'Stop hook feedback:\nStop hook blocking error from command "Stop": Conveyor: conveyor-belt: idle'
        self.assertEqual(parse_hook_feedback(raw_cw, session_repo='conveyor-belt'),
                         ('Conveyor: idle', 'Conveyor: conveyor-belt: idle', 'Stop', 'conveyor'))
        self.assertEqual(parse_hook_feedback(raw_cw, session_repo='other-repo'),
                         ('Conveyor: conveyor-belt: idle', 'Conveyor: conveyor-belt: idle', 'Stop', 'conveyor'))
        self.assertEqual(
            parse_hook_feedback('Stop hook feedback:\nStop hook blocking error from command "Stop": Fix the lint check. Keep tests green.', session_repo='conveyor-belt'),
            ('Stop hook asked for a change: Fix the lint check.', 'Fix the lint check. Keep tests green.', 'Stop', 'hook'),
        )
        self.assertEqual(
            parse_hook_feedback('PreToolUse hook feedback:\nCheck the path. More detail.', session_repo='conveyor-belt'),
            ('PreToolUse hook: Check the path.', 'Check the path. More detail.', 'PreToolUse', 'hook'),
        )
        for bad in ('blocking error from command', '"Stop":'):
            self.assertNotIn(bad, ' '.join(parse_hook_feedback(raw_cw, session_repo='conveyor-belt')[:2]))

        # A finished turn and a cut launch step used to hide agents still working.
        path = self.tmp / 'background.jsonl'
        meta = {'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'background', 'transcriptPath': str(path)}
        records = [
            {'type': 'user', 'timestamp': f'2026-12-30T05:00:0{i}Z',
             'toolUseResult': {'status': 'async_launched', 'agentId': f'a{i}', 'description': f'Read {i}'},
             'message': {'content': [{'type': 'tool_result', 'tool_use_id': f'call{i}', 'content': 'OK'}]}}
            for i in range(3)
        ]
        # A sibling result must not take the launch away from the call named by the result.
        records[0]['toolUseResult']['toolUseId'] = 'call0'
        records[0]['message']['content'].append({'type': 'tool_result', 'tool_use_id': 'other', 'content': 'OK'})
        records.extend({'type': 'assistant', 'uuid': f'reply{i}', 'message': {'content': 'done'}}
                       for i in range(ds._term_chat_norm.TERM_CHAT_TAIL_EVENTS + 1))
        path.write_text(_jsonl(records), encoding='utf-8')
        page = ds._term_chat_norm.read_chat_from_meta('ct-bg', meta, tail=True, claude_roots=[str(self.tmp)])
        self.assertEqual(page['background'][0]['callId'], 'call0')
        self.assertEqual([(ev['label'], ev['status']) for ev in page['background']],
                         [(f'Read {i}', 'running') for i in range(3)])

        # D3 (#4601): Claude Code matched task-notification updates its step in place; failure orphan shows quiet line.
        notif_fail = (
            '<task-notification>\n<task-id>tid-10</task-id>\n<tool-use-id>b-missing</tool-use-id>\n'
            '<status>failed</status>\n<summary>Background command "Run tests" failed (exit code 1)</summary>\n'
            '<result>1 test failed</result>\n</task-notification>'
        )
        notif_match = (
            '<task-notification>\n<task-id>tid-11</task-id>\n<tool-use-id>b-bg</tool-use-id>\n'
            '<status>completed</status>\n<summary>Background command "Build" completed (exit code 0)</summary>\n'
            '<result>built ok</result>\n</task-notification>'
        )
        cl_bg = ds._term_chat._normalize_claude(_raw([
            {'type': 'assistant', 'uuid': 'ab1', 'timestamp': '2026-12-30T05:00:00Z',
             'message': {'content': [{'type': 'tool_use', 'id': 'b-bg', 'name': 'Bash', 'input': {'command': 'make'}}]}},
            {'type': 'user', 'uuid': 'ub1', 'timestamp': '2026-12-30T05:00:01Z',
             'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'b-bg', 'content': 'Command running in background with ID: tid-11'}]}},
            {'type': 'user', 'uuid': 'ub2', 'origin': {'kind': 'task-notification'}, 'timestamp': '2026-12-30T05:00:10Z',
             'message': {'content': notif_match}},
            {'type': 'user', 'uuid': 'ub3', 'origin': {'kind': 'task-notification'}, 'timestamp': '2026-12-30T05:00:11Z',
             'message': {'content': notif_fail}},
            {'type': 'user', 'uuid': 'ub4', 'isMeta': True, 'timestamp': '2026-12-30T05:00:12Z',
             'message': {'content': raw_cw}},
        ]), [], session_repo='conveyor-belt')
        bg_tool = next(e for e in cl_bg if e['kind'] == 'tool')
        self.assertEqual((bg_tool['status'], bg_tool['exitCode'], bg_tool['output'], bg_tool['durationSec']),
                         ('ok', 0, 'built ok', 10.0))
        self.assertEqual([(e['metaType'], e['text']) for e in cl_bg if e['kind'] == 'meta'], [
            ('task-notification', 'Background command failed (exit code 1)'),
            ('hook', 'Conveyor: idle'),
        ])
        self.assertEqual([e for e in cl_bg if e.get('bgUpdate')], [])

    def test_f1_opencode_trailing_bg_fallback_preserves_dropped_last_event(self):
        # Bug (F1): insert_cut_bg_fallbacks used out_keys[-1][1] for a trailing failed completion
        # after mt-206, so 4 MiB capping emitted beforeCursor=(206, 0) and skipped mt-206 permanently.
        oc_root = self.tmp / 'opencode-f1'
        oc_root.mkdir(parents=True)
        oc_db = oc_root / 'opencode.db'
        big_text = 'x' * (4 * 1024 * 1024 + 1024)
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INTEGER, time_updated INTEGER, data TEXT)')
            db.execute('CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INTEGER, type TEXT, call_id TEXT, time_updated INTEGER, data TEXT)')
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('m3', 'oc-f1', 'assistant', 1, 1735552800000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-f1', 'm3', 0, 'tool', 'oct-f1', 1735552800000,
                json.dumps({'tool': 'bash', 'state': {'status': 'completed', 'input': {'command': 'make'}, 'output': 'Task id: oct-f1-tid'}}),
            ))
            for i in range(2, 207):
                text = big_text if i == 206 else f'step {i}'
                db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', (f'mt-{i}', 'oc-f1', 'assistant', i, 1735552800000 + i, None))
                db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                    'oc-f1', f'mt-{i}', 0, 'text', None, 1735552800000 + i, json.dumps({'text': text}),
                ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?)', ('mt-end', 'oc-f1', 'user', 210, 1735552810000, None))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'oc-f1', 'mt-end', 0, 'text', None, 1735552810000,
                json.dumps({'text': '<task-notification>\n<task-id>oct-f1-tid</task-id>\n<status>failed</status>\n<summary>Background command failed (exit code 3)</summary>\n<result>oc f1 boom</result>\n</task-notification>'}),
            ))
            db.commit()
        oc_meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'opencode', 'agentSessionId': 'oc-f1'}
        p1 = ds._term_chat_norm.read_chat_from_meta('ct-oc-f1', oc_meta, tail=True, opencode_root=str(oc_root))
        self.assertTrue(p1['hasMore'])
        self.assertTrue(p1['truncated'])
        self.assertEqual([(e['kind'], e.get('metaType')) for e in p1['events']], [('meta', 'task-notification')])
        p2 = ds._term_chat_norm.read_chat_from_meta('ct-oc-f1', oc_meta, before=p1['beforeCursor'], opencode_root=str(oc_root))
        self.assertIn('mt-206:0', [e['id'] for e in p2['events']])
        self.assertEqual([e for e in p2['events'] if e['kind'] == 'meta'], [])

    def test_f1_jsonl_trailing_bg_fallbacks_preserve_dropped_event_and_first_fallback(self):
        # Bug (F1): five trailing 900 KiB failed completions after events[205] inherited event index 205,
        # so 4 MiB capping emitted a beforeCursor that skipped both events[205] and the dropped first fallback.
        cl_path = self.tmp / 'claude-f1.jsonl'
        recs = []
        for i in range(5):
            recs.append({
                'type': 'assistant', 'uuid': f'a-{i}', 'timestamp': f'2026-12-30T10:00:0{i}Z',
                'message': {'content': [{'type': 'tool_use', 'id': f'tu-{i}', 'name': 'Bash', 'input': {'command': f'cmd {i}'}}]},
            })
            recs.append({
                'type': 'user', 'uuid': f'u-{i}', 'timestamp': f'2026-12-30T10:00:1{i}Z',
                'message': {'content': [{'type': 'tool_result', 'tool_use_id': f'tu-{i}', 'content': f'Task id: tid-{i}'}]},
            })
        # 5 tool steps + 201 assistant text events = 206 events (events[205] is 'msg-205').
        for i in range(5, 206):
            recs.append({
                'type': 'assistant', 'uuid': f'm-{i}', 'timestamp': '2026-12-30T10:01:00Z',
                'message': {'content': [{'type': 'text', 'text': f'msg-{i}'}]},
            })
        pad = 'z' * (900 * 1024)
        for i in range(5):
            recs.append({
                'type': 'user', 'uuid': f'n-{i}', 'origin': {'kind': 'task-notification'},
                'timestamp': f'2026-12-30T10:02:0{i}Z',
                'message': {'content': (
                    f'<task-notification><task-id>tid-{i}</task-id><status>failed</status>'
                    f'<summary>Background command "cmd {i}" failed (exit code {i + 1})</summary>'
                    f'<result>fail-{i} {pad}</result></task-notification>'
                )},
            })
        cl_path.write_text(_jsonl(recs), encoding='utf-8')
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'claude',
                'agentSessionId': 'cl-f1', 'transcriptPath': str(cl_path)}
        p1 = ds._term_chat_norm.read_chat_from_meta('ct-cl-f1', meta, tail=True, claude_roots=[str(self.tmp)])
        self.assertTrue(p1['hasMore'])
        self.assertTrue(p1['truncated'])
        p1_codes = [e.get('exitCode') for e in p1['events'] if e['kind'] == 'meta']
        self.assertEqual(p1_codes, [2, 3, 4, 5])
        p2 = ds._term_chat_norm.read_chat_from_meta('ct-cl-f1', meta, before=p1['beforeCursor'], claude_roots=[str(self.tmp)])
        p2_texts = [e.get('text') for e in p2['events'] if e['kind'] == 'assistant']
        p2_codes = [e.get('exitCode') for e in p2['events'] if e['kind'] == 'meta']
        self.assertIn('msg-205', p2_texts)
        self.assertEqual(p2_codes, [1])

    def test_f2_task_notification_summary_exit_code_and_failed_status_win(self):
        # Bug (F2): parse_task_notification_info extracted the last exit-code match from summary+result,
        # letting 'subcheck: exit code 0' in <result> override summary's exit code 1 and <status>failed</status>.
        from dashboard_server_term_chat_step import (
            bg_status,
            parse_task_notification_info,
        )

        proof = (
            '<task-notification><task-id>t1</task-id><status>failed</status>'
            '<summary>Background command "Run tests" failed (exit code 1)</summary>'
            '<result>subcheck exited with code 0\nFAIL</result></task-notification>'
        )
        info_proof = parse_task_notification_info(proof)
        self.assertEqual(info_proof['exit_code'], 1)
        self.assertEqual(bg_status(info_proof['exit_code'], info_proof['raw_status'], info_proof['raw_text']), 'error')

        colon_variant = (
            '<task-notification><task-id>t1</task-id><status>failed</status>'
            '<summary>Background command "Run tests" failed (exit code 1)</summary>'
            '<result>subcheck: exit code 0\nFAIL</result></task-notification>'
        )
        info_colon = parse_task_notification_info(colon_variant)
        self.assertEqual(info_colon['exit_code'], 1)
        self.assertEqual(bg_status(info_colon['exit_code'], info_colon['raw_status'], info_colon['raw_text']), 'error')

        no_summary_code = (
            '<task-notification><task-id>t1</task-id><status>failed</status>'
            '<summary>Background command "Run tests" failed</summary>'
            '<result>subcheck: exit code 0\nFAIL</result></task-notification>'
        )
        info_no_sum = parse_task_notification_info(no_summary_code)
        self.assertIsNone(info_no_sum['exit_code'])
        self.assertEqual(bg_status(info_no_sum['exit_code'], info_no_sum['raw_status'], info_no_sum['raw_text']), 'error')
        self.assertEqual(bg_status(0, 'failed', 'subcheck: exit code 0'), 'error')

    def test_f3_colon_tool_matcher_hook_feedback_and_blocking_frame(self):
        # Bug (F3): _HOOK_HEAD_RE, _HOOK_BLOCK_FRAME_RE, and _AGY_HOOK_RE rejected ':' in hook names,
        # leaving 'PreToolUse:Bash hook feedback:' and 'blocking error from command "..."' raw.
        from dashboard_server_term_chat_step import (
            parse_agy_system_message,
            parse_hook_feedback,
        )

        raw = 'PreToolUse:Bash hook feedback:\nPreToolUse:Bash hook blocking error from command "PreToolUse": Do not run rm.'
        self.assertEqual(
            parse_hook_feedback(raw),
            ('PreToolUse:Bash hook: Do not run rm.', 'Do not run rm.', 'PreToolUse:Bash', 'hook'),
        )
        self.assertEqual(
            parse_hook_feedback('PreToolUse:Bash hook blocking error from command "PreToolUse": Do not run rm.'),
            ('PreToolUse:Bash hook: Do not run rm.', 'Do not run rm.', 'PreToolUse:Bash', 'hook'),
        )
        self.assertEqual(
            parse_agy_system_message(raw),
            ('hook', 'PreToolUse:Bash hook: Do not run rm.', 'Do not run rm.'),
        )
        # A colon followed by prose space must not be parsed as a hook name.
        self.assertEqual(
            parse_hook_feedback('Note: see the hook:\nbody'),
            ('Note: see the hook:', 'Note: see the hook:\nbody', '', 'hook'),
        )

    def test_e1_jsonl_trailing_fallback_preserves_later_update_for_kept_event(self):
        # Bug (E1): _jsonl_before_payload returned off=cut_idx[0], skip=0 for a trailing fallback tuple,
        # stopping before n-205 (written after k1) and returning tu-205 as ok with no exitCode;
        # fbmax also prevents re-emitting fb1..fb4 when off extends past k1.
        cl_path = self.tmp / 'claude-e1.jsonl'
        recs = []
        for i in range(5):
            recs.append({
                'type': 'assistant', 'uuid': f'a-{i}', 'timestamp': f'2026-12-30T10:00:0{i}Z',
                'message': {'content': [{'type': 'tool_use', 'id': f'tu-{i}', 'name': 'Bash', 'input': {'command': f'cmd {i}'}}]},
            })
            recs.append({
                'type': 'user', 'uuid': f'u-{i}', 'timestamp': f'2026-12-30T10:00:1{i}Z',
                'message': {'content': [{'type': 'tool_result', 'tool_use_id': f'tu-{i}', 'content': f'Task id: tid-{i}'}]},
            })
        for i in range(5, 205):
            recs.append({
                'type': 'assistant', 'uuid': f'm-{i}', 'timestamp': '2026-12-30T10:01:00Z',
                'message': {'content': [{'type': 'text', 'text': f'msg-{i}'}]},
            })
        recs.append({
            'type': 'assistant', 'uuid': 'a-205', 'timestamp': '2026-12-30T10:01:30Z',
            'message': {'content': [{'type': 'tool_use', 'id': 'tu-205', 'name': 'Bash', 'input': {'command': 'deploy'}}]},
        })
        recs.append({
            'type': 'user', 'uuid': 'u-205', 'timestamp': '2026-12-30T10:01:31Z',
            'message': {'content': [{'type': 'tool_result', 'tool_use_id': 'tu-205', 'content': 'Task id: tid-205'}]},
        })
        pad = 'z' * (900 * 1024)
        for i in range(5):
            recs.append({
                'type': 'user', 'uuid': f'n-{i}', 'origin': {'kind': 'task-notification'},
                'timestamp': f'2026-12-30T10:02:0{i}Z',
                'message': {'content': (
                    f'<task-notification><task-id>tid-{i}</task-id><status>failed</status>'
                    f'<summary>Background command "cmd {i}" failed (exit code {i + 1})</summary>'
                    f'<result>fail-{i} {pad}</result></task-notification>'
                )},
            })
        recs.append({
            'type': 'user', 'uuid': 'n-205', 'origin': {'kind': 'task-notification'},
            'timestamp': '2026-12-30T10:02:59Z',
            'message': {'content': (
                '<task-notification><task-id>tid-205</task-id><status>failed</status>'
                '<summary>Background command "deploy" failed (exit code 7)</summary>'
                '<result>deploy failed</result></task-notification>'
            )},
        })
        cl_path.write_text(_jsonl(recs), encoding='utf-8')
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'claude',
                'agentSessionId': 'cl-e1', 'transcriptPath': str(cl_path)}
        p1 = ds._term_chat_norm.read_chat_from_meta('ct-cl-e1', meta, tail=True, claude_roots=[str(self.tmp)])
        self.assertTrue(p1['hasMore'])
        self.assertTrue(p1['truncated'])
        self.assertEqual([e.get('exitCode') for e in p1['events'] if e['kind'] == 'meta'], [2, 3, 4, 5])
        p2 = ds._term_chat_norm.read_chat_from_meta('ct-cl-e1', meta, before=p1['beforeCursor'], claude_roots=[str(self.tmp)])
        tu205 = [e for e in p2['events'] if e.get('callId') == 'tu-205']
        self.assertEqual(len(tu205), 1)
        self.assertEqual(
            (tu205[0].get('status'), tu205[0].get('exitCode'), tu205[0].get('output')),
            ('error', 7, 'deploy failed'),
        )
        self.assertEqual([e.get('exitCode') for e in p2['events'] if e['kind'] == 'meta'], [1])

    def test_e2_agy_failed_bg_discards_body_exit_code_zero(self):
        # Bug (E2): parse_agy_bg_message accepted exit code 0 from the result body when raw_status was failed,
        # causing parse_agy_system_message to display 'Background command failed (exit code 0)'.
        from dashboard_server_term_chat_step import (
            parse_agy_bg_message,
            parse_agy_system_message,
        )

        msg_task = 'Task id "t1" failed with result: subcheck: exit code 0\nFAIL'
        parsed_task = parse_agy_bg_message(msg_task)
        self.assertIsNone(parsed_task['exit_code'])
        self.assertEqual(
            parse_agy_system_message(msg_task),
            ('task-notification', 'Background command failed', 'subcheck: exit code 0\nFAIL'),
        )

        msg_sum = 'Background command "Run tests" failed. subcheck: exit code 0\nFAIL'
        parsed_sum = parse_agy_bg_message(msg_sum)
        self.assertIsNone(parsed_sum['exit_code'])
        self.assertEqual(
            parse_agy_system_message(msg_sum),
            ('task-notification', 'Background command failed', 'subcheck: exit code 0\nFAIL'),
        )

        msg_nonzero = 'Task id "t2" failed with result: subcheck: exit code 2\nFAIL'
        self.assertEqual(parse_agy_bg_message(msg_nonzero)['exit_code'], 2)
        self.assertEqual(
            parse_agy_system_message(msg_nonzero),
            ('task-notification', 'Background command failed (exit code 2)', 'subcheck: exit code 2\nFAIL'),
        )

    def test_4663_agy_hooks_bg_notices_and_helper_labels(self):
        # Bug (#4663 D5-D7): Antigravity injected SessionStart/Stop hooks exposed wrapper lines,
        # long-running background notices and empty/unknown <session id>/task-<N> notes rendered
        # as agent messages, and helper reports showed raw session UUIDs instead of 'Message from a helper'.
        from dashboard_server_term_chat_step import (
            parse_agy_bg_message,
            parse_agy_system_message,
        )

        sid = '1423f9ad-1111-2222-3333-444455556666'
        tid_run = f'{sid}/task-55'
        tid_empty = f'{sid}/task-54'
        tid_fail = f'{sid}/task-56'

        # D5: injected SessionStart hooks are hidden; Stop hooks use existing hook presentation without wrapper.
        ss_raw = (
            'The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n'
            '<SYSTEM_MESSAGE>\n'
            'The following system message was injected by a SessionStart hook:\n'
            'Lane startup instructions.\n'
            '</SYSTEM_MESSAGE>'
        )
        self.assertIsNone(parse_agy_system_message(ss_raw))
        self.assertIsNone(parse_agy_system_message('The following system message was injected by a SessionStart:startup hook:\nInit'))
        self.assertIsNone(parse_agy_system_message('The following system message was injected by a SessionStart hook:'))
        self.assertIsNone(parse_agy_system_message('SessionStart hook: Init'))
        self.assertIsNone(parse_agy_system_message('The following system message was injected by a Stop hook:\n'))

        stop_raw = (
            'The following system message was injected by a Stop hook:\n'
            'Fix the failing test. Keep the diff small.'
        )
        self.assertEqual(
            parse_agy_system_message(stop_raw, session_repo='conveyor-belt'),
            ('hook', 'Stop hook asked for a change: Fix the failing test.', 'Fix the failing test. Keep the diff small.'),
        )
        self.assertEqual(
            parse_agy_system_message(
                'The following system message was injected by a Stop hook: Conveyor: conveyor-belt: idle',
                session_repo='conveyor-belt',
            ),
            ('hook', 'Conveyor: idle', 'Conveyor: conveyor-belt: idle'),
        )

        # D6: still-running notices (with or without command text, or with failure/stop words inside command)
        # return None from both parsers so they neither show a box nor alter the running step.
        run_notes = [
            (f'[Message] timestamp=2026-12-30T10:05:00Z sender={tid_run} priority=MESSAGE_PRIORITY_HIGH '
             f'content=Background command is still running after 300s: export FOO=1; grep "exit code 1 killed failed" log'),
            (f'[Message] timestamp=2026-12-30T10:05:00Z sender={tid_run} priority=MESSAGE_PRIORITY_HIGH '
             f'content=Background command is still running after 300s:'),
            'Background command is still running after 300s',
            (f'[Message] timestamp=2026-12-30T10:05:00Z sender={tid_run} priority=MESSAGE_PRIORITY_HIGH '
             f'content=Background command is still running after 60s\nmake build'),
        ]
        for note in run_notes:
            self.assertIsNone(parse_agy_bg_message(note), note)
            self.assertIsNone(parse_agy_system_message(note), note)

        # D6: empty and unrecognized notes from <session id>/task-<N> show no box.
        quiet_task_notes = [
            (f'[Message] timestamp=2026-12-30T10:06:00Z sender={tid_empty} priority=MESSAGE_PRIORITY_HIGH content=', None),
            (f'[Message] timestamp=2026-12-30T10:06:00Z sender={tid_empty} priority=MESSAGE_PRIORITY_HIGH', None),
            (f'[Message] timestamp=2026-12-30T10:06:00Z sender={tid_empty} priority=MESSAGE_PRIORITY_HIGH content=heartbeat ok', None),
            ('heartbeat ok', tid_empty),
            ('', tid_empty),
            (f'Message from {tid_empty}: heartbeat ok', None),
        ]
        for note, snd in quiet_task_notes:
            self.assertIsNone(parse_agy_bg_message(note, sender=snd), note)
            self.assertIsNone(parse_agy_system_message(note, sender=snd), note)

        # D6: failed notes from <session id>/task-<N> still show as failed background commands (even without exit code).
        fail_no_code = (
            f'[Message] timestamp=2026-12-30T10:07:00Z sender={tid_fail} priority=MESSAGE_PRIORITY_HIGH '
            f'content=Background command failed: disk full (subcheck: exit code 0)'
        )
        self.assertIsNotNone(parse_agy_bg_message(fail_no_code))
        self.assertIsNone(parse_agy_bg_message(fail_no_code)['exit_code'])
        self.assertEqual(
            parse_agy_system_message(fail_no_code),
            ('task-notification', 'Background command failed', 'Background command failed: disk full (subcheck: exit code 0)'),
        )

        # D7: real helper reports with a session UUID are titled 'Message from a helper'; named senders keep their name.
        self.assertEqual(
            parse_agy_system_message(
                f'[Message] timestamp=2026-12-30T10:08:00Z sender={sid} priority=MESSAGE_PRIORITY_HIGH content=Found 2 matches'
            ),
            ('agent-message', 'Message from a helper', 'Found 2 matches'),
        )
        self.assertEqual(
            parse_agy_system_message('Found 2 matches', sender=sid.upper()),
            ('agent-message', 'Message from a helper', 'Found 2 matches'),
        )
        self.assertEqual(
            parse_agy_system_message(f'Message from {sid}: Found 2 matches'),
            ('agent-message', 'Message from a helper', 'Found 2 matches'),
        )
        self.assertEqual(
            parse_agy_system_message(
                '[Message] timestamp=2026-12-30T10:08:00Z sender=Reviewer priority=MESSAGE_PRIORITY_HIGH content=LGTM'
            ),
            ('agent-message', 'Message from Reviewer', 'LGTM'),
        )

        # End-to-end _normalize_antigravity check: running step keeps its status, rev, ts, and timing;
        # SessionStart/still-running/empty task notes emit no meta box; Stop hook, failed task, and helper emit expected events.
        recs = [
            {'step_index': 1, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:00:00Z', 'content': ss_raw},
            {'step_index': 2, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:01Z',
             'tool_calls': [{'id': 'c-long', 'name': 'run_command', 'args': {'CommandLine': json.dumps('sleep 600')}}]},
            {'step_index': 3, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:00:02Z',
             'content': f'Created At: 2026-12-30T10:00:01Z\nCompleted At: 2026-12-30T10:00:02Z\nCommand is still running in the background. Task id: "{tid_run}"\n'},
            {'step_index': 4, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:05:02Z', 'sender': tid_run,
             'content': run_notes[0]},
            {'step_index': 5, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:05:10Z', 'sender': tid_empty,
             'content': quiet_task_notes[0][0]},
            {'step_index': 6, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:05:20Z', 'sender': tid_fail,
             'content': f'[Message] timestamp=2026-12-30T10:05:20Z sender={tid_fail} priority=MESSAGE_PRIORITY_HIGH content=Task id "{tid_fail}" finished with result: boom Command exited with code 2.'},
            {'step_index': 7, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:05:30Z', 'sender': sid,
             'content': f'[Message] timestamp=2026-12-30T10:05:30Z sender={sid} priority=MESSAGE_PRIORITY_HIGH content=Helper report'},
            {'step_index': 8, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:05:40Z', 'content': stop_raw},
        ]
        evs = ds._term_chat_norm._normalize_antigravity(_raw(recs), [], session_repo='conveyor-belt')
        long_step = next(e for e in evs if e.get('callId') == 'c-long')
        self.assertEqual(
            (long_step['status'], long_step['rev'], long_step['ts'], long_step['durationSec']),
            ('running', 2, '2026-12-30T10:00:01Z', 1.0),
        )
        metas = [e for e in evs if e['kind'] == 'meta']
        self.assertEqual(
            [(m['metaType'], m['text'], m.get('detail')) for m in metas],
            [
                ('task-notification', 'Background command failed (exit code 2)', 'boom'),
                ('agent-message', 'Message from a helper', 'Helper report'),
                ('hook', 'Stop hook asked for a change: Fix the failing test.', 'Fix the failing test. Keep the diff small.'),
            ],
        )
        blob = json.dumps(metas)
        for bad in (sid, tid_run, tid_empty, tid_fail, 'injected by a'):
            self.assertNotIn(bad, blob)

    def test_4954_claude_queued_command_ends_and_ignores_non_message_records(self):
        # Bug (#4954): Tasks.claude() ignored <task-notification> inside attachment/queued_command prompts
        # and read tool_result blocks from api-request-blob records, restarting ended commands.
        cl_path = self.tmp / 'claude-4954.jsonl'
        cmd_notif = (
            '<task-notification><task-id>tid-1</task-id><status>failed</status>'
            '<summary>Background command "make test" failed (exit code 2)</summary>'
            '<result>boom</result></task-notification>'
        )
        ag_notif = (
            '<task-notification><task-id>ag-1</task-id><status>completed</status>'
            '<summary>Agent finished</summary><result>done</result></task-notification>'
        )
        stop_notif = (
            '<task-notification><task-id>tid-2</task-id><status>stopped</status>'
            '<summary>Background command "sleep" stopped</summary></task-notification>'
        )
        recs = [
            {'type': 'assistant', 'uuid': 'a1', 'timestamp': '2027-01-01T10:00:00Z',
             'message': {'content': [
                 {'type': 'tool_use', 'id': 'c-cmd', 'name': 'Bash', 'input': {'command': 'make test'}},
                 {'type': 'tool_use', 'id': 'c-ag', 'name': 'Agent', 'input': {'description': 'Helper'}},
                 {'type': 'tool_use', 'id': 'c-stop', 'name': 'Bash', 'input': {'command': 'sleep 99'}},
                 {'type': 'tool_use', 'id': 'c-live', 'name': 'Bash', 'input': {'command': 'tail -f log'}},
                 {'type': 'tool_use', 'id': 'c-ok', 'name': 'Bash', 'input': {'command': 'make ok'}},
             ]}},
            {'type': 'user', 'uuid': 'u1', 'timestamp': '2027-01-01T10:00:01Z',
             'message': {'content': [
                 {'type': 'tool_result', 'tool_use_id': 'c-cmd', 'content': 'Task id: tid-1'},
                 {'type': 'tool_result', 'tool_use_id': 'c-ag', 'content': 'Async agent launched successfully. agentId: ag-1'},
                 {'type': 'tool_result', 'tool_use_id': 'c-stop', 'content': 'Task id: tid-2'},
                 {'type': 'tool_result', 'tool_use_id': 'c-live', 'content': 'Task id: tid-3'},
                 {'type': 'tool_result', 'tool_use_id': 'c-ok', 'content': 'Task id: tid-4'},
             ]}},
            # End command via queued_command prompt string; end agent via queued_command prompt blocks.
            {'type': 'attachment', 'uuid': 'q1', 'timestamp': '2027-01-01T10:00:10Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'task-notification'}, 'prompt': cmd_notif}},
            {'type': 'attachment', 'uuid': 'q2', 'timestamp': '2027-01-01T10:00:11Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'task-notification'},
                            'prompt': [{'type': 'text', 'text': ag_notif}]}},
            {'type': 'attachment', 'uuid': 'q3', 'timestamp': '2027-01-01T10:00:12Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'task-notification'}, 'prompt': stop_notif}},
            # End c-ok via a normal user notification, then replay its start tool_result inside api-request-blob.
            {'type': 'user', 'uuid': 'u2', 'timestamp': '2027-01-01T10:00:13Z',
             'origin': {'kind': 'task-notification'},
             'message': {'content': '<task-notification><task-id>tid-4</task-id><status>completed</status><summary>Background command "make ok" completed</summary></task-notification>'}},
            # Non-user/assistant records repeating start tool_result or TaskStop must be ignored.
            {'type': 'api-request-blob', 'uuid': 'blob1',
             'message': {'content': [
                 {'type': 'tool_result', 'tool_use_id': 'c-ok', 'content': 'Task id: tid-4'},
                 {'type': 'tool_use', 'id': 'c-fake-stop', 'name': 'TaskStop', 'input': {'task_id': 'tid-3'}},
             ]}},
            # Queued human messages carrying <task-notification> XML must not end live tid-3.
            {'type': 'attachment', 'uuid': 'q-human-str', 'timestamp': '2027-01-01T10:00:14Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': 'Explain this: <task-notification><task-id>tid-3</task-id><status>completed</status></task-notification>'}},
            {'type': 'attachment', 'uuid': 'q-human-blk', 'timestamp': '2027-01-01T10:00:14Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': [{'type': 'text', 'text': 'Explain this: <task-notification><task-id>tid-3</task-id><status>completed</status></task-notification>'}]}},
            {'type': 'attachment', 'uuid': 'q-human-xml', 'timestamp': '2027-01-01T10:00:14Z',
             'attachment': {'type': 'queued_command', 'origin': {'kind': 'human'},
                            'prompt': '<task-notification><task-id>tid-3</task-id><status>completed</status></task-notification>'}},
            {'type': 'attachment', 'uuid': 'q-prose-no-origin', 'timestamp': '2027-01-01T10:00:14Z',
             'attachment': {'type': 'queued_command',
                            'prompt': 'Explain this: <task-notification><task-id>tid-3</task-id><status>completed</status></task-notification>'}},
            {'type': 'attachment', 'uuid': 'q-split-no-origin', 'timestamp': '2027-01-01T10:00:14Z',
             'attachment': {'type': 'queued_command', 'prompt': [
                 {'type': 'text', 'text': 'Explain this:'},
                 {'type': 'text', 'text': '<task-notification><task-id>tid-3</task-id><status>completed</status></task-notification>'},
             ]}},
            # Queued prompt carrying a tool_result block must not start a task.
            {'type': 'attachment', 'uuid': 'q4', 'timestamp': '2027-01-01T10:00:14Z',
             'attachment': {'type': 'queued_command', 'prompt': [
                 {'type': 'tool_result', 'tool_use_id': 'c-live', 'content': 'Task id: tid-99'},
             ]}},
            # Unknown attachment type must be ignored.
            {'type': 'attachment', 'uuid': 'att-other', 'timestamp': '2027-01-01T10:00:15Z',
             'attachment': {'type': 'other', 'prompt': '<task-notification><task-id>tid-3</task-id><status>completed</status></task-notification>'}},
        ]
        cl_path.write_text(_jsonl(recs), encoding='utf-8')
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'claude',
                'agentSessionId': 'cl-4954', 'transcriptPath': str(cl_path)}
        page = ds._term_chat_norm.read_chat_from_meta('ct-cl-4954', meta, tail=True, claude_roots=[str(self.tmp)])
        self.assertEqual([t['id'] for t in page['background']], ['tool:c-live'])
        self.assertEqual(page['backgroundEnds'], {
            'tool:c-cmd': 'error',
            'tool:c-ag': 'ok',
            'tool:c-stop': 'stopped',
            'tool:c-ok': 'ok',
        })
        ev_by_id = {e['id']: e for e in page['events']}
        self.assertEqual(ev_by_id['tool:c-ag']['status'], 'ok')

    def test_4954_agy_wrapped_agent_end_clears_background_and_allows_resume(self):
        # Bug (#4954): Tasks.agy() passed raw <SYSTEM_MESSAGE> preamble text to _parse_agy_msg_envelope(),
        # leaving finished agents running in Chat and in background_counts().
        # Bug (#4954 F2): removing the child transcript check let a mid-run progress message mark an agent ok
        # while its child transcript still ended in a tool call.
        ag_root = self.tmp / 'agy-4954'
        log_path = ag_root / 'brain' / 's-4954' / '.system_generated' / 'logs' / 'transcript.jsonl'
        child_path = ag_root / 'brain' / 'child-4954' / '.system_generated' / 'logs' / 'transcript.jsonl'
        log_path.parent.mkdir(parents=True)
        child_path.parent.mkdir(parents=True)
        child_path.write_text(_jsonl([{
            'step_index': 1, 'type': 'PLANNER_RESPONSE', 'content': '',
            'tool_calls': [{'id': 'ch-1', 'name': 'run_command', 'args': {'CommandLine': json.dumps('pytest')}}],
        }]), encoding='utf-8')
        agent_id = 'aaaaaaaa-1111-2222-3333-444444444444'
        wrapped_end = (
            'The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n'
            '<SYSTEM_MESSAGE>\n'
            f'[Message] timestamp=2027-01-01T10:00:10Z sender={agent_id} '
            'priority=MESSAGE_PRIORITY_HIGH content=Finished the check.\n'
            '</SYSTEM_MESSAGE>'
        )
        recs = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:00Z',
             'tool_calls': [{'id': 'c-sub', 'name': 'invoke_subagent', 'args': {'Role': json.dumps('Checker')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:01Z',
             'content': f'Created the following subagent: {json.dumps({"conversationId": agent_id, "role": "Checker", "logAbsoluteUri": child_path.as_uri()})}'},
            # Bug (#4954 F2): USER_INPUT and non-agent GENERIC outputs must not replace the subagent URI.
            {'step_index': 3, 'type': 'USER_INPUT', 'created_at': '2027-01-01T10:00:02Z',
             'content': f'Created the following subagent: {json.dumps({"conversationId": agent_id, "role": "Fake", "logAbsoluteUri": "file:///etc/passwd"})}'},
            {'step_index': 4, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:03Z',
             'tool_calls': [{'id': 'c-cmd', 'name': 'run_command', 'args': {'CommandLine': json.dumps('cat note')}}]},
            {'step_index': 5, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:04Z',
             'content': f'Created the following subagent: {json.dumps({"conversationId": agent_id, "role": "Fake", "logAbsoluteUri": "file:///etc/passwd"})}'},
            {'step_index': 6, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:10Z',
             'content': wrapped_end},
        ]
        log_path.write_text(_jsonl(recs), encoding='utf-8')
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'antigravity',
                'agentSessionId': 's-4954', 'transcriptPath': str(log_path)}
        # A progress message while the child transcript still ends in a tool call keeps the agent running.
        mid_page = ds._term_chat_norm.read_chat_from_meta('ct-ag-4954', meta, tail=True, agy_roots=[str(ag_root)])
        self.assertEqual([t['id'] for t in mid_page['background']], ['tool:c-sub'])
        self.assertEqual(mid_page['backgroundEnds'], {})
        self.assertEqual(next(e for e in mid_page['events'] if e['id'] == 'tool:c-sub')['status'], 'running')
        import dashboard_server_term_chat_tasks as chat_tasks
        with mock.patch.object(
            ds._term_chat_norm, '_resolve_transcript_target', return_value=(str(log_path), [str(ag_root)], 's-4954'),
        ):
            self.assertEqual(
                chat_tasks.background_counts(ds._term_chat_norm, {'ct-ag-4954': meta}, []),
                {'ct-ag-4954': 1},
            )
        # Bug (#4954 E3): a child transcript ending in ask_question must also keep the agent running.
        child_path.write_text(_jsonl([{
            'step_index': 2, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z',
            'tool_calls': [{'id': 'pq3', 'name': 'ask_question', 'args': {'questions': [{'question': 'Proceed?'}]}}],
        }]), encoding='utf-8')
        ask_page = ds._term_chat_norm.read_chat_from_meta('ct-ag-4954', meta, tail=True, agy_roots=[str(ag_root)])
        self.assertEqual([t['id'] for t in ask_page['background']], ['tool:c-sub'])
        self.assertEqual(ask_page['backgroundEnds'], {})
        # Once the child transcript ends in a final text response, the wrapped message clears background.
        child_path.write_text(_jsonl([{'step_index': 3, 'type': 'PLANNER_RESPONSE', 'content': 'done'}]), encoding='utf-8')
        page = ds._term_chat_norm.read_chat_from_meta('ct-ag-4954', meta, tail=True, agy_roots=[str(ag_root)])
        self.assertEqual(page['background'], [])
        self.assertEqual(page['backgroundEnds'], {'tool:c-sub': 'ok'})
        self.assertEqual(next(e for e in page['events'] if e['id'] == 'tool:c-sub')['status'], 'ok')
        # Bug (#4954 E2): later refreshes must not reopen a completed child transcript.
        opened = []
        real_open = chat_tasks.open_validated_regular

        def spy_open(path, roots):
            opened.append(path)
            return real_open(path, roots)

        with mock.patch.object(chat_tasks, 'open_validated_regular', side_effect=spy_open):
            again = ds._term_chat_norm.read_chat_from_meta('ct-ag-4954', meta, tail=True, agy_roots=[str(ag_root)])
            self.assertEqual(again['background'], [])
            with mock.patch.object(
                ds._term_chat_norm, '_resolve_transcript_target', return_value=(str(log_path), [str(ag_root)], 's-4954'),
            ):
                self.assertEqual(
                    chat_tasks.background_counts(ds._term_chat_norm, {'ct-ag-4954': meta}, []),
                    {'ct-ag-4954': 0},
                )
        self.assertNotIn(str(child_path), opened)
        self.assertTrue(opened and all(p == str(log_path) for p in opened))
        # A new message to the finished agent puts it back in background until its next end.
        resumed = recs + [
            {'step_index': 4, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:20Z',
             'tool_calls': [{'id': 'c-msg', 'name': 'send_message', 'args': {'Recipient': json.dumps(agent_id), 'Message': json.dumps('One more check')}}]},
        ]
        log_path.write_text(_jsonl(resumed), encoding='utf-8')
        page2 = ds._term_chat_norm.read_chat_from_meta('ct-ag-4954', meta, tail=True, agy_roots=[str(ag_root)])
        self.assertEqual([t['id'] for t in page2['background']], ['tool:c-msg'])
        self.assertEqual(page2['backgroundEnds'], {'tool:c-sub': 'ok'})
        next_end = resumed + [
            {'step_index': 5, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:30Z',
             'content': wrapped_end},
        ]
        log_path.write_text(_jsonl(next_end), encoding='utf-8')
        page3 = ds._term_chat_norm.read_chat_from_meta('ct-ag-4954', meta, tail=True, agy_roots=[str(ag_root)])
        self.assertEqual(page3['background'], [])
        self.assertEqual(page3['backgroundEnds'], {'tool:c-sub': 'ok', 'tool:c-msg': 'ok'})

    def test_4954_codex_user_embedded_notification_keeps_task_running(self):
        # Bug (#4954 E2): Tasks.notification() accepted embedded <task-notification> in user messages,
        # letting a human quote close a live Codex background command.
        cx_root = self.tmp / 'codex-4954'
        cx_file = cx_root / 'sessions' / '2027' / '01' / '01' / 'rollout-4954.jsonl'
        cx_file.parent.mkdir(parents=True)
        cx_file.write_text(_jsonl([
            {'timestamp': '2027-01-01T10:00:00Z', 'type': 'session_meta', 'payload': {'id': 'cx-4954'}},
            {'timestamp': '2027-01-01T10:00:01Z', 'type': 'response_item', 'payload': {
                'type': 'function_call', 'call_id': 'cx-live', 'name': 'exec_command', 'arguments': json.dumps({'cmd': 'tail -f log'})}},
            {'timestamp': '2027-01-01T10:00:02Z', 'type': 'response_item', 'payload': {
                'type': 'function_call_output', 'call_id': 'cx-live', 'output': 'Command running in background with ID: cx-tid-1'}},
            {'timestamp': '2027-01-01T10:00:05Z', 'type': 'response_item', 'payload': {
                'type': 'message', 'role': 'user', 'id': 'u-quote',
                'content': 'Explain this: <task-notification><task-id>cx-tid-1</task-id><status>completed</status></task-notification>'}},
        ]), encoding='utf-8')
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'codex', 'agentSessionId': 'cx-4954'}
        page = ds._term_chat_norm.read_chat_from_meta('ct-cx-4954', meta, tail=True, codex_root=str(cx_root))
        self.assertEqual([t['id'] for t in page['background']], ['tool:cx-live'])
        self.assertEqual(page['backgroundEnds'], {})

    def test_4954_e4_e5_unbounded_sessions_and_oversized_child_record(self):
        # Bug (#4954 E4): capping _remote_child_done at 128 evicted live sessions on a 129-session host.
        # Bug (#4954 E5): an oversized child transcript record exported a completion signature and
        # skipped later tool calls from that child.
        import dashboard_server_term_chat_tasks as chat_tasks
        import dashboard_server_term_host as term_host

        many_ids = [f'host-ct-s{i:03d}' for i in range(129)]
        tmux_lines = ''.join(
            f'{sid[5:]}\t0\t1000\t1\tlane-fast\trepo\tantigravity\tag-{i}\t\t\t\t\t/tmp\t\t0\t0\t0\n'
            for i, sid in enumerate(many_ids)
        )
        ok_list = mock.Mock(returncode=0, stdout=tmux_lines, stderr='')
        with_dead = [{'id': many_ids[0], 'dead': True}, *({'id': sid, 'dead': False} for sid in many_ids[1:])]
        with mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                mock.patch.object(term_host, '_term_host_list_run', return_value=ok_list), \
                mock.patch.object(term_host, '_term_host_rows', return_value=(with_dead, '/tmp/ct.sock')), \
                mock.patch.object(ds._term, '_term_reconcile_sessions', side_effect=lambda s, *a, **k: s), \
                mock.patch.object(ds._term_state, '_term_batch_state', return_value=(with_dead, {})), \
                mock.patch.object(ds._term_state, 'term_reuse_panes'), \
                mock.patch.object(ds._term_state, 'update_background'):
            for sid in many_ids:
                chat_tasks.remember_child_done(sid, [f'{int(sid[-3:]):016x}'])
            # Bug (#4954 E6): retained exited sessions (dead=True) stay readable in Chat across both list paths.
            term_host.term_host_list_sessions('ops@box.example.com', 'box', '/tmp/ct.sock')
            self.assertEqual(len(chat_tasks._remote_child_done), 129)
            self.assertEqual(chat_tasks.child_done_entry(many_ids[0]), [f'{0:016x}'])
            term_host.term_host_list_sessions('ops@box.example.com', 'box', '/tmp/ct.sock', deadline=1.0, observations={})
            self.assertEqual(len(chat_tasks._remote_child_done), 129)
            self.assertEqual(chat_tasks.child_done_entry(many_ids[0]), [f'{0:016x}'])
            # Dropping the closed session from tmux prunes only that entry and keeps all 128 remaining entries.
            with mock.patch.object(term_host, '_term_host_rows', return_value=(with_dead[1:], '/tmp/ct.sock')), \
                    mock.patch.object(ds._term_state, '_term_batch_state', return_value=(with_dead[1:], {})):
                term_host.term_host_list_sessions('ops@box.example.com', 'box', '/tmp/ct.sock')
            self.assertIsNone(chat_tasks.child_done_entry(many_ids[0]))
            self.assertEqual(len(chat_tasks._remote_child_done), 128)

        # E5: oversized last child record must not record child_done or child_done_sigs.
        ag_root = self.tmp / 'agy-e5'
        log_path = ag_root / 'brain' / 's-e5' / '.system_generated' / 'logs' / 'transcript.jsonl'
        child_path = ag_root / 'brain' / 'c-e5' / '.system_generated' / 'logs' / 'transcript.jsonl'
        log_path.parent.mkdir(parents=True)
        child_path.parent.mkdir(parents=True)
        aid = 'cccccccc-1111-2222-3333-444444444444'
        log_path.write_text(_jsonl([
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2027-01-01T10:00:00Z',
             'tool_calls': [{'id': 'c-sub', 'name': 'invoke_subagent', 'args': {'Role': json.dumps('Worker')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2027-01-01T10:00:01Z',
             'content': f'Created the following subagent: {json.dumps({"conversationId": aid, "role": "Worker", "logAbsoluteUri": child_path.as_uri()})}'},
            {'step_index': 3, 'type': 'SYSTEM_MESSAGE', 'created_at': '2027-01-01T10:00:10Z',
             'content': f'<SYSTEM_MESSAGE>\n[Message] timestamp=2027-01-01T10:00:10Z sender={aid} priority=MESSAGE_PRIORITY_HIGH content=Working.\n</SYSTEM_MESSAGE>'},
        ]), encoding='utf-8')
        big = {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'content': 'x' * (ds._term_chat_norm.TERM_CHAT_MAX_LINE_BYTES + 1024)}
        child_path.write_text(_jsonl([big]), encoding='utf-8')
        done_out = []
        meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'antigravity',
                'agentSessionId': 's-e5', 'transcriptPath': str(log_path)}
        ds._term_chat_norm.read_chat_from_meta('ct-e5', meta, tail=True, agy_roots=[str(ag_root)], child_done_out=done_out)
        self.assertEqual(done_out, [])
        # Once the child appends a tool call without messaging the parent, the next refresh sees it running.
        tool_rec = {'step_index': 2, 'type': 'PLANNER_RESPONSE', 'content': '',
                    'tool_calls': [{'id': 'ch-2', 'name': 'run_command', 'args': {'CommandLine': json.dumps('ls')}}]}
        child_path.write_text(_jsonl([big, tool_rec]), encoding='utf-8')
        next_page = ds._term_chat_norm.read_chat_from_meta(
            'ct-e5', meta, tail=True, agy_roots=[str(ag_root)], child_done_in=done_out)
        self.assertEqual([t['id'] for t in next_page['background']], ['tool:c-sub'])


if __name__ == '__main__':
    unittest.main()
