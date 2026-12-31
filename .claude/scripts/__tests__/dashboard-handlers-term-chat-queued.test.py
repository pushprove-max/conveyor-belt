# SPDX-License-Identifier: Apache-2.0
"""Tests for CLI wrappers, queued commands, mid-turn user messages, and image dimension notices in Chat."""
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


class TerminalChatQueuedTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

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
            # Bug (#4763): the same tags in a system local_command record showed raw in a meta line.
            {'type': 'system', 'subtype': 'local_command', 'uuid': 's0', 'isMeta': False, 'level': 'info',
             'content': '<command-name>/clear</command-name>\n<command-message>clear</command-message>\n<command-args></command-args>'},
            {'type': 'system', 'subtype': 'local_command', 'uuid': 's1', 'isMeta': False, 'level': 'info',
             'content': '<local-command-stdout></local-command-stdout>'},
            {'type': 'system', 'subtype': 'local_command', 'uuid': 's2', 'content': '<local-command-stdout> \n</local-command-stdout>'},
            {'type': 'system', 'subtype': 'local_command', 'uuid': 's3', 'content': '<local-command-stdout>Some text</local-command-stdout>'},
            {'type': 'system', 'subtype': 'local_command', 'uuid': 's4', 'content': '<local-command-stdout>unclosed'},
            {'type': 'system', 'subtype': 'informational', 'uuid': 's5', 'content': '<local-command-stdout>Other</local-command-stdout>'},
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
            ('user', None, '/clear', None),
            ('meta', 'command-output', 'Command output', 'Some text'),
            ('meta', 'system', '<local-command-stdout>unclosed', None),
            ('meta', 'system', '<local-command-stdout>Other</local-command-stdout>', None),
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
