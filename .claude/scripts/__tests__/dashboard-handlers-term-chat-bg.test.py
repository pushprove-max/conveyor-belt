# SPDX-License-Identifier: Apache-2.0
"""Tests for background command completion matching and plain hook feedback in Chat (#4601)."""
import json
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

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
        oc_meta = {'paneId': '%9', 'kind': 'lane-fast', 'repo': 'conveyor-belt', 'cli': 'opencode', 'agentSessionId': 'oc-bg-1'}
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


if __name__ == '__main__':
    unittest.main()
