# SPDX-License-Identifier: Apache-2.0
"""Parity tests for unified Chat event normalization across Claude Code, Codex, OpenCode, and Antigravity (#4572)."""
import json
import sqlite3
import subprocess
import sys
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


def _project(ev):
    kind = ev['kind']
    if kind == 'tool':
        return (
            kind,
            ev.get('stepKind'),
            ev.get('label'),
            ev.get('status'),
            bool(ev.get('isError')),
            ev.get('output'),
            None,
            None,
        )
    if kind == 'meta':
        return (
            kind,
            None,
            None,
            None,
            False,
            None,
            ev.get('text'),
            ev.get('detail'),
        )
    return (
        kind,
        None,
        None,
        None,
        False,
        None,
        ev.get('text'),
        None,
    )


class TerminalChatParityTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def _build_all_four_conversations(self):
        # 1. Claude Code
        claude_recs = [
            {'type': 'system', 'subtype': 'turn_duration', 'uuid': 'cl-s0'},
            {'type': 'user', 'uuid': 'cl-u1', 'timestamp': '2026-12-30T10:00:00Z',
             'message': {'content': 'Fix the build'}},
            {'type': 'assistant', 'uuid': 'cl-a1', 'timestamp': '2026-12-30T10:00:01Z',
             'message': {'content': [
                 {'type': 'thinking', 'thinking': 'Inspecting files first'},
                 {'type': 'tool_use', 'id': 'cl-t1', 'name': 'Bash', 'input': {'command': 'echo ok'}},
                 {'type': 'tool_use', 'id': 'cl-t2', 'name': 'Bash', 'input': {'command': 'check-lint'}},
                 {'type': 'tool_use', 'id': 'cl-t3', 'name': 'Read', 'input': {'file_path': '/repo/app.py'}},
                 {'type': 'tool_use', 'id': 'cl-t4', 'name': 'Edit',
                  'input': {'file_path': '/repo/app.py', 'old_string': 'print(1)', 'new_string': 'print(2)'}},
             ]}},
            {'type': 'user', 'uuid': 'cl-u2', 'timestamp': '2026-12-30T10:00:02Z',
             'message': {'content': [
                 {'type': 'tool_result', 'tool_use_id': 'cl-t1', 'content': 'ok\n'},
                 {'type': 'tool_result', 'tool_use_id': 'cl-t2', 'is_error': True, 'content': 'lint failed\n'},
                 {'type': 'tool_result', 'tool_use_id': 'cl-t3', 'content': 'print(1)\n'},
                 {'type': 'tool_result', 'tool_use_id': 'cl-t4', 'content': 'updated'},
             ]}},
            {'type': 'user', 'uuid': 'cl-u3', 'origin': {'kind': 'task-notification'}, 'timestamp': '2026-12-30T10:00:03Z',
             'message': {'content': (
                 '<task-notification><task-id>t1</task-id>'
                 '<summary>Background command "Build app" completed (exit code 0)</summary>'
                 '</task-notification>'
             )}},
            {'type': 'system', 'subtype': 'compact_boundary', 'uuid': 'cl-cp', 'timestamp': '2026-12-30T10:00:04Z',
             'summary': 'Earlier checks passed.'},
            {'type': 'assistant', 'uuid': 'cl-a2', 'timestamp': '2026-12-30T10:00:05Z',
             'message': {'content': 'Done.'}},
        ]
        claude_evs = ds._term_chat_norm._normalize_claude(_raw(claude_recs), [])

        # 2. Codex (includes session_meta, <permissions instructions>, <multi_agent_role>, exec, wait, compacted)
        codex_recs = [
            {'type': 'session_meta', 'timestamp': '2026-12-30T10:00:00Z',
             'payload': {'id': 'cx-par-1', 'cwd': '/repo'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:00Z',
             'payload': {'type': 'message', 'role': 'developer',
                         'content': '<permissions instructions>Full access.</permissions instructions>\n'
                                    '<multi_agent_role>worker</multi_agent_role>'}},
            {'type': 'event_msg', 'timestamp': '2026-12-30T10:00:00Z',
             'payload': {'type': 'user_message', 'message': 'Fix the build'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:00Z',
             'payload': {'type': 'message', 'role': 'user', 'content': [{'type': 'input_text', 'text': 'Fix the build'}]}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:01Z',
             'payload': {'type': 'reasoning', 'summary': [{'type': 'summary_text', 'text': 'Inspecting files first'}]}},
            {'type': 'custom_tool_call_noop'},  # ignored invalid shape check guard skipped cleanly
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:01Z',
             'payload': {'type': 'custom_tool_call', 'call_id': 'cx-t1', 'name': 'exec',
                         'input': 'await tools.exec_command({ cmd: "echo ok" });'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:02Z',
             'payload': {'type': 'custom_tool_call_output', 'call_id': 'cx-t1',
                         'output': 'Script completed\nWall time: 0.4s\nOutput:\nok\n'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:02Z',
             'payload': {'type': 'custom_tool_call', 'call_id': 'cx-t2', 'name': 'exec',
                         'input': 'await tools.exec_command({ cmd: "check-lint" });'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:02Z',
             'payload': {'type': 'function_call', 'call_id': 'cx-w2', 'name': 'wait',
                         'arguments': json.dumps({'call_id': 'cx-t2'})}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:03Z',
             'payload': {'type': 'function_call_output', 'call_id': 'cx-w2',
                         'output': {'error': True, 'output': 'Script completed\nWall time: 0.6s\nOutput:\nlint failed\n'}}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:03Z',
             'payload': {'type': 'function_call', 'call_id': 'cx-t3', 'name': 'read_file',
                         'arguments': json.dumps({'path': '/repo/app.py'})}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:04Z',
             'payload': {'type': 'function_call_output', 'call_id': 'cx-t3', 'output': 'print(1)\n'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:04Z',
             'payload': {'type': 'custom_tool_call', 'call_id': 'cx-t4', 'name': 'apply_patch',
                         'input': '*** Begin Patch\n*** Update File: /repo/app.py\n@@\n-print(1)\n+print(2)\n*** End Patch'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:05Z',
             'payload': {'type': 'custom_tool_call_output', 'call_id': 'cx-t4', 'output': 'updated'}},
            {'type': 'response_item', 'timestamp': '2026-12-30T10:00:06Z',
             'payload': {'type': 'message', 'role': 'user',
                         'content': '<task-notification><summary>Background command "Build app" completed (exit code 0)</summary></task-notification>'}},
            {'type': 'compacted', 'timestamp': '2026-12-30T10:00:07Z',
             'payload': {'message': 'Earlier checks passed.'}},
            {'type': 'event_msg', 'timestamp': '2026-12-30T10:00:08Z',
             'payload': {'type': 'agent_message', 'message': 'Done.'}},
        ]
        codex_evs = ds._term_chat_norm._normalize_codex(_raw(codex_recs), [], expected_sid='cx-par-1')

        # 3. OpenCode SQLite
        oc_root = self.tmp / 'opencode-par'
        oc_root.mkdir()
        oc_db = oc_root / 'opencode.db'
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, time_updated INT)')
            db.execute('CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)')
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m1', 'ses-par', 'user', 1, 1000))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m1', 'ses-par', 0, 'text', None, 1000, json.dumps({'text': 'Fix the build'})))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m2', 'ses-par', 'assistant', 2, 2000))
            parts = [
                (0, 'reasoning', None, 2000, {'text': 'Inspecting files first'}),
                (1, 'tool', 'oc-1', 2100, {'tool': 'shell', 'state': {'status': 'completed', 'input': {'command': 'echo ok'}, 'output': 'ok\n', 'time': {'start': 2000, 'end': 2500}}}),
                (2, 'tool', 'oc-2', 2200, {'tool': 'shell', 'state': {'status': 'error', 'input': {'command': 'check-lint'}, 'output': 'lint failed\n', 'time': {'start': 2200, 'end': 2800}}}),
                (3, 'tool', 'oc-3', 2300, {'tool': 'read', 'state': {'status': 'completed', 'input': {'file_path': '/repo/app.py'}, 'output': 'print(1)\n', 'time': {'start': 2300, 'end': 2400}}}),
                (4, 'tool', 'oc-4', 2400, {'tool': 'edit', 'state': {'status': 'completed', 'input': {'file_path': '/repo/app.py', 'old_string': 'print(1)', 'new_string': 'print(2)'}, 'output': 'updated', 'time': {'start': 2400, 'end': 2600}}}),
                (5, 'step-finish', None, 2700, {'reason': 'stop'}),
            ]
            for ord_, ptype, cid, upd, data in parts:
                db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m2', 'ses-par', ord_, ptype, cid, upd, json.dumps(data)))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m3', 'ses-par', 'user', 3, 3000))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'm3', 'ses-par', 0, 'text', None, 3000,
                json.dumps({'text': '<task-notification><summary>Background command "Build app" completed (exit code 0)</summary></task-notification>'}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?)', ('m4', 'ses-par', 'assistant', 4, 4000))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m4', 'ses-par', 0, 'compaction', None, 4000, json.dumps({'summary': 'Earlier checks passed.'})))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', ('m4', 'ses-par', 1, 'text', None, 4100, json.dumps({'text': 'Done.'})))
            db.commit()
        oc_meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-par'}
        opencode_evs = ds._term_chat_norm.read_chat_from_meta('ct-oc', oc_meta, opencode_root=oc_root)['events']

        # 4. Antigravity (uses real PLANNER_RESPONSE, GENERIC, SYSTEM_MESSAGE, CHECKPOINT, created_at, JSON-encoded args)
        agy_recs = [
            {'step_index': 0, 'type': 'USER_INPUT', 'status': 'DONE', 'created_at': '2026-12-30T10:00:00Z',
             'content': '<USER_REQUEST>\nFix the build\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime</ADDITIONAL_METADATA>'},
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'created_at': '2026-12-30T10:00:01Z',
             'thinking': 'Inspecting files first',
             'tool_calls': [
                 {'name': 'run_command', 'args': {'CommandLine': json.dumps('echo ok')}},
                 {'name': 'run_command', 'args': {'CommandLine': json.dumps('check-lint')}},
                 {'name': 'read_file', 'args': {'Path': json.dumps('/repo/app.py')}},
                 {'name': 'edit_file', 'args': {'Path': json.dumps('/repo/app.py'),
                                                'Target': json.dumps('print(1)'),
                                                'Replacement': json.dumps('print(2)')}},
             ]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:00:02Z',
             'content': 'Created At: 2026-12-30T10:00:01Z\nCompleted At: 2026-12-30T10:00:02Z\nok\n'},
            {'step_index': 3, 'type': 'GENERIC', 'status': 'ERROR', 'exit_code': 1, 'created_at': '2026-12-30T10:00:03Z',
             'content': 'Created At: 2026-12-30T10:00:02Z\nCompleted At: 2026-12-30T10:00:03Z\nlint failed\n'},
            {'step_index': 4, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2026-12-30T10:00:04Z',
             'content': 'Created At: 2026-12-30T10:00:03Z\nCompleted At: 2026-12-30T10:00:04Z\nprint(1)\n'},
            {'step_index': 5, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2026-12-30T10:00:05Z',
             'content': 'Created At: 2026-12-30T10:00:04Z\nCompleted At: 2026-12-30T10:00:05Z\nupdated'},
            {'step_index': 6, 'type': 'SYSTEM_MESSAGE', 'status': 'DONE', 'created_at': '2026-12-30T10:00:06Z',
             'content': 'The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n'
                        'Background command "Build app" completed (exit code 0)\n</SYSTEM_MESSAGE>'},
            {'step_index': 7, 'type': 'CHECKPOINT', 'status': 'DONE', 'created_at': '2026-12-30T10:00:07Z',
             'content': 'Earlier checks passed.'},
            {'step_index': 8, 'type': 'PLANNER_RESPONSE', 'status': 'DONE', 'created_at': '2026-12-30T10:00:08Z',
             'content': 'Done.'},
        ]
        agy_evs = ds._term_chat_norm._normalize_antigravity(_raw(agy_recs), [])
        return {
            'claude': claude_evs,
            'codex': codex_evs,
            'opencode': opencode_evs,
            'antigravity': agy_evs,
        }

    def test_four_cli_parity_same_conversation(self):
        # Bug (#4572 D1/D2/D3): the four CLI readers produced mismatched kinds, labels, states, outputs,
        # never ended Antigravity GENERIC steps, or leaked raw wrapper tags/headers.
        by_cli = self._build_all_four_conversations()
        expected = [
            ('user', None, None, None, False, None, 'Fix the build', None),
            ('thinking', None, None, None, False, None, 'Inspecting files first', None),
            ('tool', 'run', 'echo ok', 'ok', False, 'ok\n', None, None),
            ('tool', 'run', 'check-lint', 'error', True, 'lint failed\n', None, None),
            ('tool', 'read', 'Read app.py', 'ok', False, 'print(1)\n', None, None),
            ('tool', 'edit', 'Edited app.py', 'ok', False, 'updated', None, None),
            ('meta', None, None, None, False, None, 'Conversation shortened', 'Earlier checks passed.'),
            ('assistant', None, None, None, False, None, 'Done.', None),
        ]
        forbidden = ('<SYSTEM_MESSAGE>', '<permissions instructions>', 'Created At:', 'Script completed')
        for cli, evs in by_cli.items():
            self.assertEqual([_project(e) for e in evs], expected, f'parity mismatch for {cli}')
            blob = json.dumps(evs)
            for bad in forbidden:
                self.assertNotIn(bad, blob, f'{cli} leaked {bad!r}')

        # Antigravity steps must all be ended with output, timestamp, and durationSec.
        agy_tools = [e for e in by_cli['antigravity'] if e['kind'] == 'tool']
        self.assertEqual(len(agy_tools), 4)
        for t in agy_tools:
            self.assertIn(t['status'], ('ok', 'error'))
            self.assertTrue(t['output'])
            self.assertTrue(t['ts'])
            self.assertEqual(t['durationSec'], 1.0)

    def test_antigravity_generic_running_ok_summary_system_messages_and_incremental_queue(self):
        # Bug (#4572): Antigravity RUNNING stayed spinning, OK showed noisy output, toolSummary was ignored,
        # SYSTEM_MESSAGE lost agent/hook headlines, and split-poll GENERIC failed to pair with PLANNER_RESPONSE.
        aroot = self.tmp / 'agy'
        tpath = aroot / 'brain' / 'ag-inc' / '.system_generated' / 'logs' / 'transcript.jsonl'
        tpath.parent.mkdir(parents=True)
        part1 = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:01:00Z',
             'tool_calls': [
                 {'name': 'run_command', 'args': {'CommandLine': json.dumps('pytest'), 'toolSummary': json.dumps('Run tests')}},
                 {'name': 'write_file', 'args': {'Path': json.dumps('/repo/new.py')}},
                 {'name': 'run_command', 'args': {'CommandLine': json.dumps('dev-server'), 'toolSummary': json.dumps('Start server')}},
             ]},
        ]
        tpath.write_text(_jsonl(part1), encoding='utf-8')
        meta = {'paneId': '%4', 'kind': 'lane-research', 'cli': 'antigravity', 'agentSessionId': 'ag-inc'}
        p1 = ds._term_chat_norm.read_chat_from_meta('ct-a', meta, agy_roots=[str(aroot)])
        self.assertEqual([(e['label'], e['status']) for e in p1['events']], [
            ('Run tests', 'pending'),
            ('Wrote new.py', 'pending'),
            ('Start server', 'pending'),
        ])

        part2 = [
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:01:02Z',
             'content': 'Created At: 2026-12-30T10:01:00Z\nCompleted At: 2026-12-30T10:01:02Z\npassed\n'},
            {'step_index': 3, 'type': 'GENERIC', 'status': 'DONE', 'created_at': '2026-12-30T10:01:03Z',
             'content': 'Created At: 2026-12-30T10:01:02Z\nCompleted At: 2026-12-30T10:01:03Z\nOK\n'},
            {'step_index': 4, 'type': 'GENERIC', 'status': 'RUNNING', 'created_at': '2026-12-30T10:01:04Z',
             'content': 'Created At: 2026-12-30T10:01:03Z\nCompleted At: 2026-12-30T10:01:04Z\nstarted in background\n'},
            {'step_index': 5, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:01:05Z',
             'content': 'The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n'
                        'Message from Reviewer: check edge case\n</SYSTEM_MESSAGE>'},
            {'step_index': 6, 'type': 'SYSTEM_MESSAGE', 'created_at': '2026-12-30T10:01:06Z',
             'content': 'The following is a <SYSTEM_MESSAGE> not actually sent by the user.\n'
                        'Stop hook feedback: fix lint\n</SYSTEM_MESSAGE>'},
            {'step_index': 7, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:01:07Z',
             'tool_calls': [{'name': 'run_command', 'args': {'CommandLine': json.dumps('orphan-cmd')}}]},
            {'step_index': 8, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:01:08Z',
             'content': 'Finished turn.'},
        ]
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(_jsonl(part2))
        p2 = ds._term_chat_norm.read_chat_from_meta('ct-a', meta, cursor=p1['cursor'], agy_roots=[str(aroot)])
        tools = [e for e in p2['events'] if e['kind'] == 'tool']
        self.assertEqual([(t['id'], t['status'], t['output'], t['durationSec']) for t in tools[:3]], [
            ('tool:agy-call-1-0', 'ok', 'passed\n', 2.0),
            ('tool:agy-call-1-1', 'ok', '', 1.0),
            ('tool:agy-call-1-2', 'ok', 'started in background\n', 1.0),
        ])
        self.assertEqual((tools[3]['label'], tools[3]['status'], tools[3]['output']), ('orphan-cmd', 'ok', None))
        metas = [e for e in p2['events'] if e['kind'] == 'meta']
        self.assertEqual([(m['text'], m.get('detail')) for m in metas], [
            ('Message from Reviewer', 'check edge case'),
            ('Stop hook asked for a change: fix lint', 'fix lint'),
        ])

    def test_codex_exec_script_wait_and_startup_hiding(self):
        # Bug (#4572): Codex exec scripts showed raw JS and Script completed headers, wait made its own row,
        # and startup developer instructions leaked into Chat.
        recs = [
            {'type': 'session_meta', 'payload': {'id': 'cx-s1'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'developer',
                                                  'content': '<permissions instructions>x</permissions instructions>'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'developer',
                                                  'content': '<collaboration_mode>auto</collaboration_mode>'}},
            {'type': 'response_item', 'payload': {'type': 'custom_tool_call', 'call_id': 'e1', 'name': 'exec',
                                                  'input': 'const a = await tools.read_file({path:"a"});\nawait tools.exec_command({cmd:"ls"});'}},
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'w1', 'name': 'wait',
                                                  'arguments': '{}'}},
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'w1',
                                                  'output': 'Script completed\nWall time: 2.1s\nOutput:\ndone-ok'}},
            {'type': 'response_item', 'payload': {'type': 'custom_tool_call', 'call_id': 'e2', 'name': 'exec',
                                                  'input': 'await tools.exec_command({cmd: dynamicCmd});'}},
            {'type': 'response_item', 'payload': {'type': 'custom_tool_call_output', 'call_id': 'e2',
                                                  'output': 'Script completed\nOutput:\nres'}},
        ]
        evs = ds._term_chat_norm._normalize_codex(_raw(recs), [])
        self.assertEqual([(e['kind'], e['stepKind'], e['label'], e['output'], e['status']) for e in evs], [
            ('tool', 'run', 'Script: read_file, exec_command', 'done-ok', 'ok'),
            ('tool', 'run', 'Script: exec_command', 'res', 'ok'),
        ])
        for bad in ('Script completed', 'Wall time', 'Output:', '<permissions instructions>', 'cx-s1'):
            self.assertNotIn(bad, json.dumps(evs))

    def test_a_run_step_has_its_whole_command_beside_a_label_that_is_not_the_command(self):
        # Bug it catches: Chat has only the tool's description, or the first 120 characters, for the command above a Plan
        # card. The quoted name is a form that a search for the command's name missed.
        spec = 'reports/research/2026-12-31/auth-redesign'
        cmd = f'"research-file" --plan {spec}-spec.md \\\n  --mockup {spec}-mockup.html'
        desc = 'Send the spec to Plan'

        def claude(tool_input):
            return ds._term_chat_norm._normalize_claude(_raw([{'type': 'assistant', 'uuid': 'u1', 'message': {
                'role': 'assistant', 'content': [{'type': 'tool_use', 'id': 'c1', 'name': 'Bash', 'input': tool_input}]}}]), [])[0]

        def codex(script):
            return ds._term_chat_norm._normalize_codex(_raw([{'type': 'response_item', 'payload': {
                'type': 'custom_tool_call', 'call_id': 'e1', 'name': 'exec', 'input': script}}]), [])[0]
        run = f'await tools.exec_command({{cmd:{json.dumps(cmd)}}});'
        script = 'const spec = await tools.read_file({path:"spec.md"}); ' + run
        opencode = ds._term_chat_norm._normalize_opencode_row('m1', 'assistant', 1, 0, 'tool', 'c1', 1, json.dumps(
            {'tool': 'bash', 'state': {'status': 'completed', 'input': {'command': cmd, 'description': desc}, 'output': ''}}))
        first = cmd.split('\n')[0]
        for ev, label in ((claude({'command': cmd, 'description': desc}), desc), (codex(run), first),
                          (codex(script), 'Script: read_file, exec_command'), (opencode, desc)):
            self.assertEqual((ev['stepKind'], ev['label'], ev['command']), ('run', label, cmd))
        # A command that is not a literal is not known: Chat must not show the others as all that ran.
        self.assertNotIn('command', codex(script + ' await tools.exec_command({cmd:next});'))
        self.assertNotIn('command', claude({'command': 'npm test'}))

    def test_a_codex_command_joined_from_parts_is_not_shown_as_its_first_part(self):
        # Bug it catches: Chat shows `research-file --plan` above the Plan card and drops the spec path, because the
        # first literal of a joined command reads as the whole command. An end check that refuses a comment or the next
        # property after a whole literal is the opposite bug: it drops a command that is known.
        def codex(script):
            ev = ds._term_chat_norm._normalize_codex(_raw([{'type': 'response_item', 'payload': {
                'type': 'custom_tool_call', 'call_id': 'e1', 'name': 'exec', 'input': script}}]), [])[0]
            return ev['label'], ev.get('command')
        # Bug it catches: this reported script shows `research-file --plan`, its command without the file.
        self.assertEqual(codex('const file = "reports/spec.md"; await tools.exec_command({cmd: "research-file --plan " + file});'),
                         ('Script: exec_command', None))
        for value in ('"research-file --plan " + spec', "'research-file --plan ' /* the spec */ + spec",
                      '`research-file --plan `.concat(spec)'):
            with self.subTest(value=value):
                self.assertEqual(codex(f'await tools.exec_command({{cmd: {value}}});'), ('Script: exec_command', None))
        for end in ('', ', workdir: "/tmp"', ' // the spec\n', ' /* the spec */, workdir: "/tmp"'):
            with self.subTest(end=end):
                self.assertEqual(codex(f'await tools.exec_command({{cmd: "research-file --plan a.md"{end}}});'),
                                 ('research-file --plan a.md', None))

    def test_step_labels_search_agent_steps_unknown_and_remote_script(self):
        # Bug (#4572): search/agent/steps/unknown tools lacked canonical kinds/labels,
        # and remote_script() must bundle all split CLI modules for standalone SSH stdin execution.
        step = ds._term_chat_norm
        from dashboard_server_term_chat_step import step_kind_and_label
        self.assertEqual(step_kind_and_label('grep_search', {'Query': 'needle'}), ('search', 'Searched needle'))
        self.assertEqual(step_kind_and_label('invoke_subagent', {'Role': 'Code Reviewer'}), ('agent', 'Started agent Code Reviewer'))
        self.assertEqual(step_kind_and_label('update_steps', {'steps': []}), ('other', 'Updated the steps'))
        self.assertEqual(step_kind_and_label('custom_probe_tool', {}), ('other', 'Custom probe tool'))

        aroot = self.tmp / 'agy-rem'
        tpath = aroot / 'brain' / 'ar1' / '.system_generated' / 'logs' / 'transcript.jsonl'
        tpath.parent.mkdir(parents=True)
        tpath.write_text(_jsonl([
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z',
             'tool_calls': [{'name': 'run_command', 'args': {'CommandLine': json.dumps('echo hi')}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:00:01Z',
             'content': 'Created At: 2026-12-30T10:00:00Z\nCompleted At: 2026-12-30T10:00:01Z\nhi\n'},
        ]), encoding='utf-8')
        pane = f'%7\tlane-research\trepo\tantigravity\tar1\t{tpath}\t\t\t\t/tmp\t0'
        # Override default allowed root cleanly via remote_script run on fake HOME containing .gemini/antigravity-cli.
        fake_home = self.tmp / 'fake-home'
        agy_home = fake_home / '.gemini' / 'antigravity-cli' / 'brain' / 'ar1' / '.system_generated' / 'logs'
        agy_home.mkdir(parents=True)
        home_t = agy_home / 'transcript.jsonl'
        home_t.write_text(tpath.read_text(encoding='utf-8'), encoding='utf-8')
        pane = f'%7\tlane-research\trepo\tantigravity\tar1\t{home_t}\t\t\t\t/tmp\t0'
        rem = subprocess.run(
            [sys.executable, '-IS', '-', pane, json.dumps({'sessionId': 'host-ct-7'})],
            input=step.remote_script(), capture_output=True, text=True, check=True,
            env={'PATH': '/usr/bin:/bin', 'HOME': str(fake_home)},
        )
        data = json.loads(rem.stdout)
        self.assertEqual(data['source'], 'antigravity')
        self.assertEqual([(e['stepKind'], e['label'], e['status'], e['output']) for e in data['events']], [
            ('run', 'echo hi', 'ok', 'hi\n'),
        ])

    def test_codex_incremental_exec_wait_and_developer_startup_hiding(self):
        # Bug (#4572 E2/E9): incremental Codex cursor polls leaked Script completed headers and turned wait
        # into an orphan step; role=developer records with unknown leading tags leaked permissions instructions.
        sessions = self.tmp / 'codex-inc' / 'sessions' / '2026' / '12' / '30'
        sessions.mkdir(parents=True)
        tpath = sessions / 'rollout-cx-inc.jsonl'
        meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'codex', 'agentSessionId': 'cx-inc',
                'transcriptPath': str(tpath), 'cwd': '/tmp/repo'}
        poll1 = [
            {'type': 'session_meta', 'payload': {'id': 'cx-inc'}},
            {'type': 'response_item', 'payload': {
                'type': 'message', 'role': 'developer',
                'content': '<apps_instructions>x</apps_instructions>\n<permissions instructions>Full access.</permissions instructions>',
            }},
            {'type': 'response_item', 'payload': {
                'type': 'message', 'role': 'developer',
                'content': '<apps_instructions>y</apps_instructions>\n<task-notification><summary>Background command "Watch" completed (exit code 0)</summary></task-notification>',
            }},
            {'type': 'response_item', 'payload': {'type': 'custom_tool_call', 'call_id': 'cx-1', 'name': 'exec',
                                                  'input': 'await tools.exec_command({cmd: "echo ok"});'}},
        ]
        tpath.write_text(_jsonl(poll1), encoding='utf-8')
        r1 = ds._term_chat.read_chat_from_meta('ct-cx', meta, codex_root=self.tmp / 'codex-inc')
        self.assertNotIn('<permissions instructions>', json.dumps(r1['events']))
        self.assertNotIn('<apps_instructions>', json.dumps(r1['events']))
        notifs = [e for e in r1['events'] if e['kind'] == 'meta' and e['metaType'] == 'task-notification']
        self.assertEqual(notifs, [])

        poll2 = [
            {'type': 'response_item', 'payload': {'type': 'custom_tool_call_output', 'call_id': 'cx-1',
                                                  'output': 'Script completed\nWall time: 2.0s\nOutput:\nProcess exited with code 2\nbad\n'}},
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'cx-w1', 'name': 'wait',
                                                  'arguments': json.dumps({'call_id': 'cx-1'})}},
        ]
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(_jsonl(poll2))
        r2 = ds._term_chat.read_chat_from_meta('ct-cx', meta, cursor=r1['cursor'], codex_root=self.tmp / 'codex-inc')
        self.assertEqual([(e['id'], e['status'], e['isError']) for e in r2['events']], [('tool:cx-1', 'error', True)])
        self.assertNotIn('Script completed', r2['events'][0]['output'])
        self.assertNotIn('Wall time', r2['events'][0]['output'])
        self.assertNotIn('Output:', r2['events'][0]['output'])

        poll3 = [
            {'type': 'response_item', 'payload': {'type': 'function_call_output', 'call_id': 'cx-w1',
                                                  'output': 'Script completed\nWall time: 1.0s\nOutput:\nwaited-ok\n'}},
        ]
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(_jsonl(poll3))
        r3 = ds._term_chat.read_chat_from_meta('ct-cx', meta, cursor=r2['cursor'], codex_root=self.tmp / 'codex-inc')
        self.assertEqual([(e['id'], e['output'], e['status']) for e in r3['events']], [('tool:cx-1', 'waited-ok\n', 'ok')])

    def test_antigravity_content_tool_use_and_large_pending_batch_pairing(self):
        # Bug (#4572 E3/E4): list content tool_use crashed with TypeError when tool_calls was absent,
        # and pending_calls truncated at 10 items, dropped aq over 512 bytes, or shifted across mismatched turns.
        content_recs = [
            {'step_index': 1, 'type': 'assistant', 'created_at': '2026-12-30T10:00:00Z',
             'content': [{'type': 'tool_use', 'id': 'c1', 'name': 'read_file', 'input': {'Path': '/repo/app.py'}},
                         {'type': 'tool_use', 'id': 'q1', 'name': 'ask_question',
                          'input': {'questions': [{'question': 'Ship now?'}]}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:00:01Z',
             'content': 'Created At: 2026-12-30T10:00:00Z\nCompleted At: 2026-12-30T10:00:01Z\nfile body\n'},
        ]
        evs = ds._term_chat_norm._normalize_antigravity(_raw(content_recs), [])
        self.assertEqual([(e['kind'], e.get('stepKind'), e.get('label'), e.get('output')) for e in evs if e['kind'] == 'tool'], [
            ('tool', 'read', 'Read app.py', 'file body\n'),
        ])
        self.assertEqual([e['text'] for e in evs if e['kind'] == 'prompt'], ['Ship now?'])

        # Mismatched turn: first turn leaves call a2 without GENERIC, second turn must not shift onto a2.
        mismatch = [
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z',
             'tool_calls': [{'id': 'a1', 'name': 'read_file', 'args': {'Path': '/repo/one.py'}},
                            {'id': 'a2', 'name': 'read_file', 'args': {'Path': '/repo/two.py'}}]},
            {'step_index': 2, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:00:01Z',
             'content': 'one'},
            {'step_index': 3, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:02Z',
             'tool_calls': [{'id': 'b1', 'name': 'read_file', 'args': {'Path': '/repo/three.py'}},
                            {'id': 'b2', 'name': 'read_file', 'args': {'Path': '/repo/four.py'}}]},
            {'step_index': 4, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:00:03Z',
             'content': 'three'},
            {'step_index': 5, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0, 'created_at': '2026-12-30T10:00:04Z',
             'content': 'four'},
        ]
        mevs = ds._term_chat_norm._normalize_antigravity(_raw(mismatch), [])
        self.assertEqual([(e['id'], e['status'], e['output']) for e in mevs], [
            ('tool:a1', 'ok', 'one'),
            ('tool:a2', 'ok', None),
            ('tool:b1', 'ok', 'three'),
            ('tool:b2', 'ok', 'four'),
        ])

        # 11-call batch split across cursor polls with a long session id (cursor well clear of aq overflow).
        long_sid = 'agy-' + ('x' * 80)
        aroot = self.tmp / 'agy-big'
        tpath = aroot / 'brain' / long_sid / '.system_generated' / 'logs' / 'transcript.jsonl'
        tpath.parent.mkdir(parents=True)
        calls = [{'id': f'call-{i}', 'name': 'read_file', 'args': {'Path': f'/repo/f{i}.py'}} for i in range(11)]
        p1 = [{'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z', 'tool_calls': calls}]
        p1 += [{'step_index': 2 + i, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0,
                'created_at': '2026-12-30T10:00:01Z', 'content': f'out-{i}'} for i in range(5)]
        tpath.write_text(_jsonl(p1), encoding='utf-8')
        meta = {'paneId': '%8', 'kind': 'lane-fast', 'cli': 'antigravity', 'agentSessionId': long_sid,
                'transcriptPath': str(tpath), 'cwd': '/tmp/repo'}
        r1 = ds._term_chat.read_chat_from_meta('ct-abig', meta, agy_roots=[str(aroot)])
        p2 = [{'step_index': 7 + j, 'type': 'GENERIC', 'status': 'DONE', 'exit_code': 0,
               'created_at': '2026-12-30T10:00:02Z', 'content': f'out-{5 + j}'} for j in range(6)]
        with open(tpath, 'a', encoding='utf-8') as f:
            f.write(_jsonl(p2))
        r2 = ds._term_chat.read_chat_from_meta('ct-abig', meta, cursor=r1['cursor'], agy_roots=[str(aroot)])
        self.assertEqual([(e['id'], e['output']) for e in r2['events']],
                         [(f'tool:call-{5 + j}', f'out-{5 + j}') for j in range(6)])

    def test_prompts_foreman_read_tool_names_and_agy_system_message_precedence(self):
        # Bug (#4572 E5/E6/E7/E8): prompts leaked raw JSON, Foreman read omitted stepKind/label,
        # real Antigravity/OpenCode names lost file labels, and agent/hook messages mentioning task finished
        # were misclassified as background commands with XML tags left in text.
        from dashboard_server_term_chat_step import (
            parse_agy_system_message,
            step_kind_and_label,
        )

        # E5: Codex, OpenCode, Antigravity prompt text extraction (no raw JSON).
        cx_p = ds._term_chat_norm._normalize_codex(_raw([
            {'type': 'response_item', 'payload': {'type': 'function_call', 'call_id': 'pq1', 'name': 'request_user_input',
                                                  'arguments': json.dumps({'questions': [{'question': 'Proceed?'}]})}},
        ]), [])
        self.assertEqual(cx_p[0]['text'], 'Proceed?')
        oc_p = ds._term_chat_norm._normalize_opencode_row(
            'm1', 'assistant', 1, 0, 'tool', 'pq2', 2,
            json.dumps({'tool': 'question', 'state': {'status': 'pending', 'input': {'questions': [{'question': 'Proceed?'}]}}}),
        )
        self.assertEqual(oc_p['text'], 'Proceed?')
        ag_p = ds._term_chat_norm._normalize_antigravity(_raw([
            {'step_index': 1, 'type': 'PLANNER_RESPONSE', 'created_at': '2026-12-30T10:00:00Z',
             'tool_calls': [{'id': 'pq3', 'name': 'ask_question', 'args': {'questions': [{'question': 'Proceed?'}]}}]},
        ]), [])
        self.assertEqual(ag_p[0]['text'], 'Proceed?')

        # E6: Foreman read step carries stepKind and label.
        fdir = self.tmp / 'foreman'
        fdir.mkdir()
        (fdir / 'turns.jsonl').write_text(_jsonl([
            {'seq': 1, 'kind': 'read', 'utc': '2026-12-30T10:00:00Z', 'data': {'root': 'repo', 'path': 'app.py'}},
        ]), encoding='utf-8')
        fm = ds._term_chat_norm._read_foreman_page(str(fdir), [str(self.tmp)], {'source': 'foreman'}, None, False, None)
        self.assertEqual((fm['events'][0]['stepKind'], fm['events'][0]['label']), ('read', 'Read app.py'))

        # E7: Antigravity and OpenCode tool/field names.
        self.assertEqual(step_kind_and_label('view_file', {'AbsolutePath': '/repo/app.py'}), ('read', 'Read app.py'))
        self.assertEqual(step_kind_and_label('replace_file_content', {'TargetFile': '/repo/app.py'}), ('edit', 'Edited app.py'))
        self.assertEqual(step_kind_and_label('read', {'filePath': '/repo/app.py'}), ('read', 'Read app.py'))
        self.assertEqual(step_kind_and_label('edit', {'filePath': '/repo/app.py', 'oldString': 'a', 'newString': 'b'}),
                         ('edit', 'Edited app.py'))
        self.assertEqual(step_kind_and_label('find_by_name', {'SearchDirectory': '/repo/src'}), ('search', 'Searched src'))
        self.assertEqual(step_kind_and_label('patch', {'patchText': '*** Update File: lib/a.js\n@@\n-a\n+b'}),
                         ('edit', 'Edited a.js'))

        # E8: agent and hook messages beat background-command regex and strip XML tags.
        self.assertEqual(parse_agy_system_message('Message from <b>Reviewer</b>: <p>The task review finished</p>'),
                         ('agent-message', 'Message from Reviewer', 'The task review finished'))
        self.assertEqual(parse_agy_system_message('Hook <i>PreCheck</i>: The task check completed'),
                         ('hook', 'PreCheck hook: The task check completed', 'The task check completed'))
        self.assertEqual(parse_agy_system_message('body <b>ok</b>', sender='<span>Worker</span>'),
                         ('agent-message', 'Message from Worker', 'body ok'))

    def test_user_messages_opencode_codex_and_claude_pasted_content(self):
        # Bug (#4575 D1-D3): OpenCode 2.5.1 part-less user messages dropped, Codex 0.179.0
        # "# AGENTS.md instructions" heading without "for" rendered as a user bubble, and
        # Claude Code 2.1.358 <pasted_content id="..."> wrappers leaked into user bubbles.
        png_b64 = (
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
            '+A8AAQUBAScY42YAAAAASUVORK5CYII='
        )
        # 1. OpenCode 2.5.1 SQLite fixture: part-less user records, inline image, files-only, and part duplicate guard.
        oc_root = self.tmp / 'opencode-251'
        oc_root.mkdir()
        oc_db = oc_root / 'opencode.db'
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute(
                'CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, '
                'time_created INT, time_updated INT, data TEXT)'
            )
            db.execute(
                'CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, '
                'call_id TEXT, time_updated INT, data TEXT)'
            )
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm1', 'ses-251', 'user', 1, 1000, 1000,
                json.dumps({'text': 'first typed', 'files': [{'path': '/tmp/notes.txt', 'name': 'notes.txt'}]}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm2', 'ses-251', 'assistant', 2, 2000, 2000, '{}',
            ))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'm2', 'ses-251', 0, 'text', None, 2000, json.dumps({'text': 'reply one'}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm3', 'ses-251', 'user', 3, 3000, 3000,
                json.dumps({'text': 'with image', 'files': [
                    {'mime': 'image/png', 'filename': 'shot.png', 'url': f'data:image/png;base64,{png_b64}'},
                ]}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm4', 'ses-251', 'user', 4, 4000, 4000,
                json.dumps({'text': 'data duplicate ignored'}),
            ))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'm4', 'ses-251', 0, 'text', None, 4000, json.dumps({'text': 'from part'}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm5', 'ses-251', 'user', 5, 5000, 5000,
                json.dumps({'text': '', 'files': [{'path': '/tmp/only.txt', 'name': 'only.txt'}]}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm6', 'ses-251', 'user', 6, 6000, 6000,
                json.dumps({'text': 'local pic', 'files': [{'path': '/tmp/pic.png', 'name': 'pic.png'}]}),
            ))
            db.commit()
        oc_meta = {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-251'}
        oc_full = ds._term_chat_norm.read_chat_from_meta('ct-oc251', oc_meta, opencode_root=oc_root)
        self.assertEqual(
            [(e['id'], e['kind'], e['text']) for e in oc_full['events']],
            [
                ('m1:0', 'user', 'first typed'),
                ('m2:0', 'assistant', 'reply one'),
                ('m3:0', 'user', 'with image'),
                ('m4:0', 'user', 'from part'),
                ('m5:0', 'user', ''),
                ('m6:0', 'user', 'local pic'),
            ],
        )
        self.assertEqual(oc_full['events'][0]['files'], [{'path': '/tmp/notes.txt', 'name': 'notes.txt'}])
        self.assertNotIn('images', oc_full['events'][0])
        self.assertNotIn('files', oc_full['events'][2])
        oc_img_ref = oc_full['events'][2]['images'][0]['ref']
        mime, raw_img = ds._term_chat_norm.read_chat_media_from_meta(oc_meta, oc_img_ref, opencode_root=oc_root)
        self.assertEqual((mime, raw_img[:4]), ('image/png', b'\x89PNG'))
        self.assertEqual(oc_full['events'][4]['files'], [{'path': '/tmp/only.txt', 'name': 'only.txt'}])
        self.assertNotIn('images', oc_full['events'][4])
        self.assertEqual(oc_full['events'][5]['images'], [{'path': '/tmp/pic.png', 'name': 'pic.png'}])
        self.assertNotIn('files', oc_full['events'][5])

        # Incremental poll picks up a newly inserted part-less user message (within overlap window).
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'm7', 'ses-251', 'user', 7, 8000, 8000, json.dumps({'text': 'inc user'}),
            ))
            db.commit()
        oc_inc = ds._term_chat_norm.read_chat_from_meta('ct-oc251', oc_meta, cursor=oc_full['cursor'], opencode_root=oc_root)
        self.assertEqual([e['id'] for e in oc_inc['events']], ['m5:0', 'm6:0', 'm7:0'])
        self.assertEqual(oc_inc['events'][-1]['text'], 'inc user')

        # 2. Codex 0.179.0: suppress opening AGENTS.md instructions heading with or without extra words.
        cdx_bare = '# AGENTS.md instructions\n\n<INSTRUCTIONS>\nUse bash.\n</INSTRUCTIONS>\n'
        cdx_for = '# AGENTS.md instructions for /repo\n\n<INSTRUCTIONS>\nUse bash.\n</INSTRUCTIONS>\n'
        cdx_evs = ds._term_chat_norm._normalize_codex(_raw([
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': cdx_bare}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': cdx_bare}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': cdx_for}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': f'{cdx_bare}\nAfter block'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': f'Quoted:\n{cdx_bare}'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': '# AGENTS.md instructions\n<INSTRUCTIONS>\nunclosed'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user',
                                                  'content': '# AGENTS.md instructionsfoo\n<INSTRUCTIONS>\nkeep\n</INSTRUCTIONS>'}},
        ]), [])
        self.assertEqual(
            [(e['kind'], e['text']) for e in cdx_evs],
            [
                ('user', 'After block'),
                ('user', f'Quoted:\n{cdx_bare}'.strip()),
                ('user', '# AGENTS.md instructions\n<INSTRUCTIONS>\nunclosed'),
                ('user', '# AGENTS.md instructionsfoo\n<INSTRUCTIONS>\nkeep\n</INSTRUCTIONS>'),
            ],
        )

        # 3. Claude Code 2.1.358: unwrap leading closed <pasted_content> block; preserve unclosed or inner tags.
        cl_recs = [
            {'type': 'user', 'uuid': 'p1', 'message': {
                'content': '<pasted_content id="6b5e">line 1\nline 2\nline 3</pasted_content id="6b5e">',
            }},
            {'type': 'user', 'uuid': 'p2', 'message': {
                'content': '<pasted_content id="6b5e">\n  indented\n    line 2\n</pasted_content id="6b5e">',
            }},
            {'type': 'user', 'uuid': 'p3', 'message': {
                'content': '<pasted_content id="6b5e">part one</pasted_content id="6b5e">\nfollow up',
            }},
            {'type': 'user', 'uuid': 'p4', 'message': {
                'content': '<pasted_content id="6b5e">unclosed\nline 2',
            }},
            {'type': 'user', 'uuid': 'p5', 'message': {
                'content': '<pasted_content id="6b5e">mismatch</pasted_content id="9999">',
            }},
            {'type': 'user', 'uuid': 'p6', 'message': {
                'content': 'See <pasted_content id="6b5e">quoted</pasted_content id="6b5e"> here',
            }},
            {'type': 'user', 'uuid': 'p7', 'message': {
                'content': '<pasted_content id="6b5e">outer <pasted_content id="other">mid</pasted_content id="6b5e">',
            }},
            {'type': 'user', 'uuid': 'p8', 'message': {
                'content': '<pasted_content id="6b5e">   \n  </pasted_content id="6b5e">',
            }},
            {'type': 'user', 'uuid': 'p9', 'message': {
                'content': '<pasted_content id="6b5e">line 1\n<pasted_content>mid</pasted_content>\nline 3</pasted_content id="6b5e">',
            }},
            {'type': 'user', 'uuid': 'p10', 'message': {
                'content': '<pasted_content id="6b5e">note </pasted_content> tail',
            }},
        ]
        cl_root = self.tmp / 'claude-pasted' / 'projects' / '-tmp-repo'
        cl_root.mkdir(parents=True)
        cl_file = cl_root / 'pasted.jsonl'
        cl_file.write_text(_jsonl(cl_recs), encoding='utf-8')
        cl_res = ds._term_chat_norm.read_chat_from_meta(
            'ct-cl-paste',
            {'paneId': '%4', 'kind': 'lane-fast', 'cli': 'claude', 'agentSessionId': 'pasted', 'transcriptPath': str(cl_file)},
            claude_roots=[str(cl_root.parent)],
        )
        self.assertEqual(
            [(e['id'], e['kind'], e['text']) for e in cl_res['events']],
            [
                ('p1:0', 'user', 'line 1\nline 2\nline 3'),
                ('p2:0', 'user', '  indented\n    line 2'),
                ('p3:0', 'user', 'part one\nfollow up'),
                ('p4:0', 'user', '<pasted_content id="6b5e">unclosed\nline 2'),
                ('p5:0', 'user', '<pasted_content id="6b5e">mismatch</pasted_content id="9999">'),
                ('p6:0', 'user', 'See <pasted_content id="6b5e">quoted</pasted_content id="6b5e"> here'),
                ('p7:0', 'user', 'outer <pasted_content id="other">mid'),
                ('p9:0', 'user', 'line 1\n<pasted_content>mid</pasted_content>\nline 3'),
                ('p10:0', 'user', '<pasted_content id="6b5e">note </pasted_content> tail'),
            ],
        )

    def test_codex_image_tags_opencode_image_markers_and_opencode_idle_error(self):
        # Bug (#4600 D1-D3): Codex 0.179.0 <image name=... path="..."> wrapper parts leaked into user text
        # and drew a second picture, OpenCode 2.5.1 [Image 1] stayed in user text, and failed OpenCode idle
        # rows dropped error.message so refused turns showed nothing.
        png_b64 = (
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
            '+A8AAQUBAScY42YAAAAASUVORK5CYII='
        )
        # 1. Codex 4-part user message with embedded picture, orphan path fallback, dup path, unsafe path,
        # lone </image>, picture-only user message, marker count check, and event_msg + response_item dedup.
        cdx_evs = ds._term_chat_norm._normalize_codex(_raw([
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/codex-clipboard-x.png">'},
                {'type': 'input_image', 'image_url': f'data:image/png;base64,{png_b64}'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1] describe this'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': '[Image #1] describe this'}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/orphan.png">'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/orphan.png">'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1] missing inline'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/../evil.png">'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1] keep marker'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': 'literal </image> and [Image #1]'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': '[Image #1] second order'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/second.png">'},
                {'type': 'input_image', 'image_url': f'data:image/png;base64,{png_b64}'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1] second order'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/pic-only.png">'},
                {'type': 'input_image', 'image_url': f'data:image/png;base64,{png_b64}'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1]'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': '[Image #1]'}},
        ]), [])
        self.assertEqual([e['kind'] for e in cdx_evs], ['user'] * 6)
        self.assertEqual(cdx_evs[0]['text'], 'describe this')
        self.assertEqual(len(cdx_evs[0]['images']), 1)
        self.assertIn('ref', cdx_evs[0]['images'][0])
        self.assertNotIn('path', cdx_evs[0]['images'][0])
        self.assertEqual(cdx_evs[1]['text'], 'missing inline')
        self.assertEqual(cdx_evs[1]['images'], [{'path': '/tmp/orphan.png', 'name': 'orphan.png'}])
        self.assertEqual(cdx_evs[2]['text'], '[Image #1] keep marker')
        self.assertNotIn('images', cdx_evs[2])
        self.assertEqual(cdx_evs[3]['text'], 'literal </image> and [Image #1]')
        self.assertEqual(cdx_evs[4]['text'], 'second order')
        self.assertEqual(len(cdx_evs[4]['images']), 1)
        self.assertIn('ref', cdx_evs[4]['images'][0])
        self.assertEqual(cdx_evs[5]['text'], '')
        self.assertEqual(len(cdx_evs[5]['images']), 1)
        self.assertIn('ref', cdx_evs[5]['images'][0])

        # Bug (#4600 E1): event_msg marker-only user_message with images skipped seen_ev/ev_aliases and merged onto
        # the preceding user message; deduped event_msg with images skipped stripping markers from response_item text.
        e1_evs = ds._term_chat_norm._normalize_codex(_raw([
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': 'earlier'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': '[Image #1]',
                                              'images': [f'data:image/png;base64,{png_b64}']}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/e1a.png">'},
                {'type': 'input_image', 'image_url': f'data:image/png;base64,{png_b64}'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1]'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': 'before tag'}},
            {'type': 'event_msg', 'payload': {'type': 'user_message',
                                              'message': '<image name=[Image #1] path="/tmp/e1b.png"></image> [Image #1]'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '<image name=[Image #1] path="/tmp/e1b.png">'},
                {'type': 'input_image', 'image_url': f'data:image/png;base64,{png_b64}'},
                {'type': 'input_text', 'text': '</image>'},
                {'type': 'input_text', 'text': '[Image #1]'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'task_started'}},
            {'type': 'response_item', 'payload': {'type': 'message', 'role': 'user', 'content': [
                {'type': 'input_text', 'text': '[Image #1] hi'},
            ]}},
            {'type': 'event_msg', 'payload': {'type': 'user_message', 'message': '[Image #1] hi',
                                              'images': [f'data:image/png;base64,{png_b64}']}},
        ]), [])
        self.assertEqual([(e['kind'], e['text']) for e in e1_evs], [
            ('user', 'earlier'),
            ('user', ''),
            ('user', 'before tag'),
            ('user', ''),
            ('user', 'hi'),
        ])
        self.assertNotIn('images', e1_evs[0])
        self.assertTrue(e1_evs[1].get('images'))
        self.assertNotIn('images', e1_evs[2])
        self.assertEqual(len(e1_evs[3]['images']), 1)
        self.assertIn('ref', e1_evs[3]['images'][0])
        self.assertNotIn('path', e1_evs[3]['images'][0])
        self.assertEqual(len(e1_evs[4]['images']), 1)
        self.assertIn('ref', e1_evs[4]['images'][0])

        # 2. OpenCode 2.5.1 [Image n] marker stripping and failed idle row error event.
        oc_root = self.tmp / 'opencode-4600'
        oc_root.mkdir()
        oc_db = oc_root / 'opencode.db'
        with closing(sqlite3.connect(oc_db)) as db:
            db.execute(
                'CREATE TABLE session_message (id TEXT, session_id TEXT, type TEXT, seq INT, '
                'time_created INT, time_updated INT, data TEXT)'
            )
            db.execute(
                'CREATE TABLE session_part (message_id TEXT, session_id TEXT, ordinal INT, type TEXT, '
                'call_id TEXT, time_updated INT, data TEXT)'
            )
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'u1', 'ses-4600', 'user', 1, 1000, 1000,
                json.dumps({'text': '[Image 1] check this', 'files': [
                    {'mime': 'image/png', 'filename': 'a.png', 'url': f'data:image/png;base64,{png_b64}'},
                ]}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'u2', 'ses-4600', 'user', 2, 2000, 2000,
                json.dumps({'text': '[Image 1] literal tag'}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'u3', 'ses-4600', 'user', 3, 3000, 3000,
                json.dumps({'text': '[Image 1] txt only', 'files': [{'path': '/tmp/notes.txt', 'name': 'notes.txt'}]}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'u4', 'ses-4600', 'user', 4, 4000, 4000,
                json.dumps({'text': '[Image 1] [Image 2] one pic', 'files': [
                    {'mime': 'image/png', 'filename': 'b.png', 'url': f'data:image/png;base64,{png_b64}'},
                ]}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'a1', 'ses-4600', 'assistant', 5, 5000, 5000, '{}',
            ))
            db.execute('INSERT INTO session_part VALUES (?,?,?,?,?,?,?)', (
                'a1', 'ses-4600', 0, 'tool', 'call-1', 5000,
                json.dumps({'tool': 'bash', 'state': {'status': 'running', 'input': {'command': 'echo hi'}}}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'i1', 'ses-4600', 'idle', 6, 6000, 6000,
                json.dumps({'outcome': 'failed', 'error': {'message': 'This model is not available in your country'}}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'i2', 'ses-4600', 'idle', 7, 7000, 7000,
                json.dumps({'outcome': 'completed'}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'i3', 'ses-4600', 'idle', 8, 8000, 8000,
                json.dumps({'outcome': 'failed', 'error': {'message': '   '}}),
            ))
            db.execute('INSERT INTO session_message VALUES (?,?,?,?,?,?,?)', (
                'i4', 'ses-4600', 'idle', 9, 9000, 9000,
                json.dumps({'outcome': 'failed', 'error': 'not a dict'}),
            ))
            db.commit()
        oc_res = ds._term_chat_norm.read_chat_from_meta(
            'ct-oc4600',
            {'paneId': '%3', 'kind': 'lane-fast', 'cli': 'opencode', 'agentSessionId': 'ses-4600'},
            opencode_root=oc_root,
        )
        self.assertEqual(
            [(e['id'], e['kind'], e.get('metaType'), e['text']) for e in oc_res['events']],
            [
                ('u1:0', 'user', None, 'check this'),
                ('u2:0', 'user', None, '[Image 1] literal tag'),
                ('u3:0', 'user', None, '[Image 1] txt only'),
                ('u4:0', 'user', None, '[Image 2] one pic'),
                ('a1:0', 'tool', None, 'bash'),
                ('i1:0', 'meta', 'error', 'This model is not available in your country'),
            ],
        )
        self.assertEqual(len(oc_res['events'][0]['images']), 1)
        self.assertNotIn('images', oc_res['events'][1])
        self.assertNotIn('images', oc_res['events'][2])
        self.assertEqual(oc_res['events'][4]['status'], 'ok')


if __name__ == '__main__':
    unittest.main()
