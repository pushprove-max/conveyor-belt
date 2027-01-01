# SPDX-License-Identifier: Apache-2.0
"""Lifecycle tests for canonical pane-scoped prompts in GET /api/terms/<id>/chat."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
import dashboard_server_term_prompt as tp
from dashboard_handlers import ds


def _ok_tmux(stdout):
    return subprocess.CompletedProcess(['tmux'], 0, stdout, '')


def _chat_envelope(session_id='ct-1', pane_id='%1', source='claude'):
    return {
        'source': source, 'sessionId': session_id, 'paneId': pane_id, 'agentSessionId': 's1',
        'cursor': 'tok', 'reset': False, 'truncated': False, 'events': [],
    }


def _prompt(pid='claude:tu-1', rev=1, kind='permission', cli='claude', title='Bash',
            command='git status', body='', choices=None, multi=False, allow_other=False):
    return {
        'id': pid, 'rev': rev, 'kind': kind, 'cli': cli, 'title': title,
        'command': command, 'body': body,
        'choices': choices if choices is not None else [
            {'id': 'allow_once', 'label': 'Allow once', 'description': ''},
            {'id': 'deny', 'label': 'Deny', 'description': ''},
        ],
        'multiSelect': multi, 'allowOther': allow_other,
    }


def _meta_out(pane='%1', kind='lane-fast', cli='claude', state='waiting', detail='permission',
              at='100', active='100', cmd='claude', rev=1, prompt=None, fm_cli='', fm_dir=''):
    p_json = json.dumps(prompt, separators=(',', ':')) if isinstance(prompt, dict) else (prompt or '')
    line1 = f'{pane}\t{kind}\trepo\t{cli}\ts1\t/tmp/t.jsonl\t{fm_dir}\t{fm_cli}\t\t/tmp/repo\t0'
    line2 = f'{state}\t{detail}\t{at}\t{active}\t{cmd}\t{rev}\t{p_json}'
    return f'{line1}\n{line2}\n'


class TerminalPromptLifecycleTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def test_all_five_sources_and_pane_isolation(self):
        # Bug (#4515 slice 1): GET /api/terms/:id/chat must return each active pane's canonical prompt
        # across Claude, OpenCode, Antigravity, Codex quiet approvals, and Foreman picks without cross-pane leakage.
        _, jar = dh.login()
        cases = [
            ('ct-cl-perm', '%1', 'lane-fast', 'claude', 'claude', '', _prompt('claude:tu-1', 1, 'permission', 'claude')),
            ('ct-cl-ask', '%2', 'lane-fast', 'claude', 'claude', '', _prompt('claude:tu-2', 2, 'question', 'claude', 'Mode', '', 'Pick?', [{'id': '1', 'label': 'A', 'description': ''}], False, True)),
            ('ct-oc', '%3', 'lane-fast', 'opencode', 'opencode', '', _prompt('opencode:per-1', 3, 'permission', 'opencode', 'bash', 'ls')),
            ('ct-agy', '%4', 'lane-research', 'antigravity', 'agy', '', _prompt('agy:q-1', 4, 'question', 'antigravity', 'Question', '', 'Deploy?', [{'id': '1', 'label': 'Yes', 'description': ''}], True, True)),
            ('ct-fm', '%5', 'foreman', 'codex', 'python3', 'codex', _prompt('pick:dec-1', 5, 'pick', 'foreman', 'Target', '', 'Which?', [{'id': '1', 'label': 'main', 'description': ''}], False, True)),
        ]
        by_sid = {sid: _meta_out(pane=p, kind=k, cli=cli, state='waiting', detail=('permission' if pr['kind'] == 'permission' else 'question'),
                                 cmd=cmd, rev=pr['rev'], prompt=pr, fm_cli=fcli, fm_dir='/tmp/fd' if fcli else '')
                  for sid, p, k, cli, cmd, fcli, pr in cases}
        by_sid['ct-empty'] = _meta_out(pane='%9', kind='lane-fast', cli='claude', state='working', detail='', cmd='claude', rev=5, prompt=None)

        def fake_tmux(*args, **kw):
            target = args[args.index('-t') + 1].strip('=').rstrip(':')
            return _ok_tmux(by_sid[target])

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux), \
                mock.patch.object(ds._term_chat, 'read_chat_from_meta',
                                  side_effect=lambda sid, meta, **kw: _chat_envelope(sid, meta['paneId'], meta['cli'])):
            for sid, pane, _, _, _, _, expected in cases:
                r = dh.get(f'/api/terms/{sid}/chat', jar)
                self.assertEqual(r.status, 200, sid)
                self.assertEqual(r.json()['prompt'], expected, sid)
                self.assertEqual(r.json()['paneId'], pane, sid)
            # An adjacent pane with no prompt must never inherit another pane's prompt.
            r_empty = dh.get('/api/terms/ct-empty/chat', jar)
            self.assertEqual((r_empty.status, r_empty.json()['prompt']), (200, None))

    def test_permission_activity_clears_only_when_screen_prompt_disappears(self):
        # Bug (#4515 slice 1): answered/dismissed permission prompts must clear once pane output resumes,
        # while a redraw that still displays the permission prompt keeps it active.
        _, jar = dh.login()
        pr = _prompt('claude:tu-7', 7, 'permission', 'claude')
        screen = 'Running tests...'
        captures = []

        def fake_tmux(*args, **kw):
            if args[0] == 'capture-pane':
                captures.append(args)
                return _ok_tmux(screen)
            return _ok_tmux(_meta_out(pane='%7', state='waiting', detail='permission', at='100', active='105', rev=7, prompt=pr))

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux), \
                mock.patch.object(ds._term_chat, 'read_chat_from_meta', return_value=_chat_envelope('ct-1', '%7', 'claude')):
            self.assertIsNone(dh.get('/api/terms/ct-1/chat', jar).json()['prompt'])
            screen = 'Do you want to proceed?\n1. Allow once'
            self.assertEqual(dh.get('/api/terms/ct-1/chat', jar).json()['prompt'], pr)
        self.assertEqual(len(captures), 2)
        self.assertEqual(captures[0][-1], '%7')

    def test_codex_quiet_approval_appears_changes_rev_and_clears_on_resumed_activity(self):
        # Bug (#4515 slice 1): recognized quiet Codex approvals must surface with stable id/rev,
        # change id/rev when replaced, and clear immediately when activity resumes or the prompt leaves the screen.
        _, jar = dh.login()
        state = {'active': '100', 'now': 105.0, 'screen': 'Run command: git status\n1. Yes, proceed\n2. No\nPress enter to confirm or esc to cancel'}

        def fake_tmux(*args, **kw):
            if args[0] == 'capture-pane':
                return _ok_tmux(state['screen'])
            return _ok_tmux(_meta_out(pane='%4', cli='codex', state='working', detail='', at='99', active=state['active'], cmd='codex', rev=2))

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux), \
                mock.patch.object(ds._term_chat.time, 'time', side_effect=lambda: state['now']), \
                mock.patch.object(ds._term_chat, 'read_chat_from_meta', return_value=_chat_envelope('ct-c', '%4', 'codex')):
            first = dh.get('/api/terms/ct-c/chat', jar).json()['prompt']
            self.assertIsNotNone(first)
            self.assertEqual((first['kind'], first['cli'], first['command']), ('permission', 'codex', 'git status'))
            self.assertEqual([c['label'] for c in first['choices']], ['Yes, proceed', 'No'])
            # Unchanged screen keeps stable id and rev.
            self.assertEqual(dh.get('/api/terms/ct-c/chat', jar).json()['prompt'], first)
            # Replacement approval changes id and rev.
            state['screen'] = 'Run command: rm -rf tmp\n1. Yes, proceed\nPress enter to confirm or esc to cancel'
            second = dh.get('/api/terms/ct-c/chat', jar).json()['prompt']
            self.assertNotEqual(second['id'], first['id'])
            self.assertNotEqual(second['rev'], first['rev'])
            # Resumed pane activity (< 3s quiet) clears prompt immediately.
            state['active'] = '104'
            self.assertIsNone(dh.get('/api/terms/ct-c/chat', jar).json()['prompt'])
            # Quiet again with normal output (no approval) stays None.
            state['active'] = '100'
            state['screen'] = 'Thinking...'
            self.assertIsNone(dh.get('/api/terms/ct-c/chat', jar).json()['prompt'])

    def test_remote_host_prompt_resolution_and_strict_separator_validation(self):
        # Bug (#4515 slice 1): remote host-* Chat API must return the resolved prompt from the single SSH call
        # and reject missing separators or oversized prompt payloads with HTTP 502.
        pr = _prompt('opencode:q-9', 9, 'question', 'opencode', 'Confirm', '', 'Ship?', [{'id': '1', 'label': 'Yes', 'description': ''}], False, True)
        chat_json = json.dumps(_chat_envelope('host-ct-1', '%3', 'opencode'))
        p_raw = json.dumps({'pmeta': f'waiting\tquestion\t100\t100\topencode\t9\t{json.dumps(pr)}', 'screen': None, 'now': 105, 'kind': 'lane-fast'})
        ok_rem = subprocess.CompletedProcess(['ssh'], 0, chat_json + tp.TERM_CHAT_PROMPT_SEP + p_raw, '')
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', return_value=ok_rem) as run_ssh:
            got = ds._term_host.term_host_capture_chat('host-ct-1')
        self.assertEqual(got['prompt'], pr)
        self.assertEqual(run_ssh.call_count, 1)

        # Missing separator and invalid stored prompt JSON are handled strictly.
        bad_sep = subprocess.CompletedProcess(['ssh'], 0, chat_json, '')
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', return_value=bad_sep), \
                self.assertRaises(ds.Refused) as ctx:
            ds._term_host.term_host_capture_chat('host-ct-1')
        self.assertEqual(ctx.exception.code, 502)

        bad_obj = tp.normalize_prompt({'id': 'bad id!', 'rev': 1, 'kind': 'permission', 'cli': 'claude'})
        self.assertIsNone(bad_obj)
        self.assertIsNone(tp.normalize_prompt({'id': 'ok', 'rev': True, 'kind': 'permission', 'cli': 'claude'}))
        self.assertIsNone(tp.normalize_prompt({'id': 'ok', 'rev': 1, 'kind': 'unknown', 'cli': 'claude'}))

    def test_codex_prompt_picks_bottom_menu_when_numbered_prose_precedes_it(self):
        # Bug (E3): _extract_codex_choices picked the first numbered list instead of the approval menu at the bottom.
        screen = (
            '1. Update config\n'
            '2. Push branch\n'
            'Would you like to run the following command?\n'
            '$ git push\n'
            '› 1. Yes, proceed\n'
            '2. No\n'
            'Press enter to confirm or esc to cancel'
        )
        got = tp.extract_codex_prompt(screen, prompt_rev=1)
        self.assertIsNotNone(got)
        self.assertEqual(got['command'], 'git push')
        self.assertEqual([c['label'] for c in got['choices']], ['Yes, proceed', 'No'])

    def test_codex_quiet_approval_with_empty_hook_state_local_and_remote(self):
        # Bug (E4): quiet Codex approval required @conveyor_agent_state=='working' and remote omitted kind,
        # missing approvals on agent panes where no hook has written state yet.
        pmeta = tp.parse_prompt_meta('\t\t\t100\tcodex\t0\t')
        screen = 'Run command: ls\n1. Yes, proceed\nPress enter to confirm or esc to cancel'
        agent_meta = {'kind': 'lane-fast', 'cli': 'codex'}
        self.assertTrue(tp.needs_prompt_screen(pmeta, agent_meta, now=105.0))
        got = tp.resolve_active_prompt(pmeta, agent_meta, screen=screen, now=105.0)
        self.assertIsNotNone(got)
        self.assertEqual((got['kind'], got['cli'], got['command']), ('permission', 'codex', 'ls'))
        # Non-agent pane or explicit idle state must NOT trigger quiet Codex detection.
        self.assertFalse(tp.needs_prompt_screen(pmeta, {'kind': 'shell-local', 'cli': 'codex'}, now=105.0))
        idle_meta = tp.parse_prompt_meta('idle\t\t100\t100\tcodex\t0\t')
        self.assertIsNone(tp.resolve_active_prompt(idle_meta, agent_meta, screen=screen, now=105.0))

        # Remote term_host_capture_chat forwards kind and captures/packs bounded screen lines.
        import shlex
        import sys
        chat_json = json.dumps(_chat_envelope('host-ct-c', '%4', 'codex'))
        captured_cmd = []

        def fake_ssh(argv, timeout, desc, stdin=None):
            captured_cmd.append(argv[-1])
            p_raw = json.dumps({'pmeta': '\t\t\t100\tcodex\t0\t', 'screen': screen, 'now': 105.0, 'kind': 'lane-fast'})
            return subprocess.CompletedProcess(argv, 0, chat_json + tp.TERM_CHAT_PROMPT_SEP + p_raw, '')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_chat, '_allowed_foreman_roots', return_value=[]), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_ssh):
            rem = ds._term_host.term_host_capture_chat('host-ct-c')
        self.assertEqual(rem['prompt'], got)

        # Bug (E5): remote pack_py must cap huge joined/40-line captures so healthy Codex panes never hit HTTP 502.
        parts = shlex.split(captured_cmd[0])
        c_idxs = [i for i, tok in enumerate(parts) if tok == '-c']
        need_scr_code = parts[c_idxs[0] + 1]
        pack_code = parts[c_idxs[1] + 1]
        pane_meta = '%4\tlane-fast\trepo\tcodex\ts1\t\t\t\t\t/tmp/repo\t0'
        need_out = subprocess.run([sys.executable, '-IS', '-c', need_scr_code, '\t\t\t100\tcodex\t0\t', pane_meta],
                                  capture_output=True, text=True, check=True)
        self.assertEqual(need_out.stdout.strip(), '1')
        huge_screen = ('x' * 70000) + '\n' + '\n'.join(f'line {i} ' + ('y' * 2000) for i in range(35)) + '\n' + screen
        pack_out = subprocess.run([sys.executable, '-IS', '-c', pack_code, '\t\t\t100\tcodex\t0\t', pane_meta],
                                  input=huge_screen, capture_output=True, text=True, check=True)
        self.assertLess(len(pack_out.stdout.encode('utf-8')), tp.TERM_CHAT_PROMPT_WIRE_MAX_BYTES)
        packed = json.loads(pack_out.stdout)
        self.assertEqual(packed['kind'], 'lane-fast')
        self.assertEqual(len(packed['screen'].splitlines()), 12)
        self.assertIsNotNone(tp.extract_codex_prompt(packed['screen']))

    def test_startup_menu_before_transcript_never_confirms_the_wrong_row(self):
        _, jar = dh.login()
        path = '/api/terms/ct-start/chat'
        keys = []
        screen = ''
        moved = False
        cli = 'claude'
        io = ds._term_chat_io
        self.addCleanup(io._CHAT_IO_STATES.clear)

        def tmux(*args, **kwargs):
            nonlocal screen
            if args[0] == 'display-message':
                pane = f'%1\tlane-fast\trepo\t{cli}\t\t\t\t\t\t/tmp/repo\t0'
                if io.TERM_CHAT_MUTATE_PANE_FMT in args:
                    pane += f'\t\t{cli}\t100'
                if tp.TERM_CHAT_PROMPT_META_FMT not in args:
                    return _ok_tmux(pane)
                return _ok_tmux(f'{pane}\n\t\t\t100\t{cli}\t0\t\n')
            if args[0] == 'capture-pane':
                # A narrow pane wraps the footer unless tmux joins its soft wraps.
                return _ok_tmux(screen if '-J' in args else screen.replace('enter to confirm', 'enter to\nconfirm'))
            if args[0] == 'send-keys':
                keys.append(args[-1])
                if moved and args[-1] == 'Down':
                    screen = screen.replace('❯ No', '  No').replace('  Yes', '❯ Yes')
            self.assertNotIn(args[0], ('load-buffer', 'paste-buffer'))
            return _ok_tmux('')

        with mock.patch.object(ds, 'term_tmux_run', side_effect=tmux), \
                mock.patch.object(io, 'time', wraps=io.time) as clock:
            clock.monotonic.side_effect = (0, 0.5, 1, 2, 2.5)
            for cli, line in [('codex', '› Ask anything'), ('opencode', 'Ask anything'),
                              ('antigravity', '> Type here'), ('claude', '❯ ')]:
                meta = tp.parse_prompt_meta(f'\t\t\t100\t{cli}\t0\t')
                agent = {'kind': 'lane-fast', 'cli': cli}
                self.assertIsNone(tp.resolve_active_prompt(meta, agent, screen=line, now=103))
            for cli, rows, footer, expected in [
                ('codex', '› 1. Trust and continue\n  2. Back', 'enter continue · esc back', 'Back'),
                ('antigravity', '> Yes, I trust this folder\n  No, exit', '↑/↓ navigate · enter confirm', 'No, exit'),
                ('claude', '❯ No, exit\n  Yes, I trust this folder', 'enter to confirm · esc to cancel',
                 'Yes, I trust this folder'),
            ]:
                screen = f'Open this folder?\n/tmp/repo\n{rows}\n{footer}'
                state = ds.term_agent_state('lane-fast', '', '', '', cli, '100', screen=screen, now=103)
                self.assertEqual(state['agentState'], 'waiting')
                question = dh.get(path, jar).json()['prompt']
                self.assertIn('/tmp/repo', question['body'])
                self.assertEqual(question['choices'][1]['label'], expected)
                running = tp.parse_prompt_meta(f'working\t\t99\t100\t{cli}\t0\t')
                self.assertIsNone(tp.resolve_active_prompt(running, {'cli': cli}, screen=screen, now=103))

            self.assertEqual(dh.post(path + '/send', {'text': 'later'}, jar).status, 409)
            body = {'promptId': question['id'], 'rev': question['rev'], 'action': 'submit', 'choices': ['2']}
            self.assertEqual(dh.post(path + '/reply', body, jar).status, 409)
            self.assertEqual(keys, ['Down'])
            moved = True
            self.assertEqual(dh.post(path + '/reply', body, jar).status, 200)
            self.assertEqual(keys, ['Down', 'Down', 'Enter'])

    def test_plan_prompt_reply_verified_sequences_and_refusals(self):
        # Bug (#4515 slice 2): semantic replies must emit verified per-CLI sequences (number+Enter and
        # Tab+text+Enter for Foreman picker.py) and refuse ambiguous prompts or unsupported actions.
        fm_single = _prompt('pick:d1', 2, 'pick', 'foreman', title='Release', body='Publish?',
                            choices=[{'id': '1', 'label': 'Yes', 'description': ''},
                                     {'id': '2', 'label': 'No', 'description': ''}],
                            multi=False, allow_other=True)
        self.assertEqual(tp.plan_prompt_reply(fm_single, action='submit', choices=['2'])[0],
                         [('lit', '2'), ('named', 'Enter')])
        self.assertEqual(tp.plan_prompt_reply(fm_single, action='submit', text='Wait for tests')[0],
                         [('named', 'Tab'), ('lit', 'Wait for tests'), ('named', 'Enter')])
        self.assertEqual(tp.plan_prompt_reply(fm_single, action='cancel')[0], [('named', 'Escape')])
        with self.assertRaises(tp.PromptReplyError) as ctx:
            tp.plan_prompt_reply(fm_single, action='submit', choices=['1'], text='note')
        self.assertEqual(ctx.exception.status, 400)

        fm_multi = dict(fm_single, multiSelect=True)
        self.assertEqual(tp.plan_prompt_reply(fm_multi, action='submit', choices=['1', '2'], text='both')[0],
                         [('lit', '1'), ('lit', '2'), ('named', 'Tab'), ('lit', 'both'), ('named', 'Enter')])

        perm_choices = [
            {'id': 'allow_once', 'label': 'Allow once', 'description': ''},
            {'id': 'allow_session', 'label': 'Allow session', 'description': ''},
            {'id': 'deny', 'label': 'Deny', 'description': ''},
        ]
        claude_perm = _prompt('claude:u1', 1, 'permission', 'claude', title='Bash', command='git status',
                              choices=perm_choices)
        self.assertEqual(tp.plan_prompt_reply(claude_perm, action='allow_once')[0], [('lit', '1')])
        self.assertEqual(tp.plan_prompt_reply(claude_perm, action='allow_session')[0], [('lit', '2')])
        self.assertEqual(tp.plan_prompt_reply(claude_perm, action='deny')[0], [('named', 'Escape')])

        oc_perm = _prompt('opencode:p1', 1, 'permission', 'opencode', title='shell', command='ls',
                          choices=perm_choices)
        self.assertEqual(tp.plan_prompt_reply(oc_perm, action='allow_once')[0], [('named', 'Enter')])
        self.assertEqual(tp.plan_prompt_reply(oc_perm, action='allow_session')[0], [('lit', 'a')])
        self.assertEqual(tp.plan_prompt_reply(oc_perm, action='deny')[0], [('named', 'Escape')])

        codex_perm = _prompt('codex:abc', 3, 'permission', 'codex', title='Run?',
                             choices=[{'id': '1', 'label': 'Yes, proceed', 'description': ''},
                                      {'id': '2', 'label': 'No, cancel', 'description': ''}])
        self.assertEqual(tp.plan_prompt_reply(codex_perm, action='allow_once')[0], [('lit', '1')])
        self.assertEqual(tp.plan_prompt_reply(codex_perm, action='deny')[0], [('named', 'Escape')])
        with self.assertRaises(tp.PromptReplyError) as ctx:
            tp.plan_prompt_reply(codex_perm, action='allow_session')
        self.assertEqual((ctx.exception.status, ctx.exception.reason), (409, 'ambiguous-prompt'))

        codex_sess = dict(codex_perm, choices=[
            {'id': '1', 'label': 'Yes, proceed', 'description': ''},
            {'id': '2', 'label': "Yes, and don't ask again for this session", 'description': ''},
            {'id': '3', 'label': 'No', 'description': ''},
        ])
        self.assertEqual(tp.plan_prompt_reply(codex_sess, action='allow_session')[0], [('lit', '2')])

        # Bug (#4698): Claude Code 2.1.358 single-question multi-select toggles with digit keys and requires
        # Down through options/text row to Submit before Enter; other CLIs keep Down/Space/Enter.
        q_multi = _prompt('claude:q1', 1, 'question', 'claude', title='Pick',
                          choices=[{'id': '1', 'label': 'A', 'description': ''},
                                   {'id': '2', 'label': 'B', 'description': ''}],
                          multi=True, allow_other=True)
        self.assertEqual(tp.plan_prompt_reply(q_multi, action='submit', choices=['2'], text='C')[0],
                         [('lit', '2'), ('named', 'Down'), ('named', 'Down'),
                          ('lit', 'C'), ('named', 'Down'), ('named', 'Enter')])
        self.assertEqual(tp.plan_prompt_reply(q_multi, action='submit', choices=['1', '2'])[0],
                         [('lit', '1'), ('lit', '2'), ('named', 'Down'), ('named', 'Down'),
                          ('named', 'Down'), ('named', 'Enter')])
        agy_multi = dict(q_multi, cli='antigravity')
        self.assertEqual(tp.plan_prompt_reply(agy_multi, action='submit', choices=['2'], text='C')[0],
                         [('named', 'Down'), ('named', 'Space'), ('named', 'Down'),
                          ('named', 'Enter'), ('lit', 'C'), ('named', 'Enter')])

        q_single = dict(q_multi, cli='antigravity', multiSelect=False)
        self.assertEqual(tp.plan_prompt_reply(q_single, action='submit', choices=['2'])[0],
                         [('named', 'Down'), ('named', 'Enter')])
        self.assertEqual(tp.plan_prompt_reply(q_single, action='submit', text='Custom')[0],
                         [('named', 'Down'), ('named', 'Down'), ('named', 'Enter'),
                          ('lit', 'Custom'), ('named', 'Enter')])

        ambiguous = _prompt('claude-perm-1', 1, 'permission', 'claude', title='Permission', choices=[])
        with self.assertRaises(tp.PromptReplyError) as ctx:
            tp.plan_prompt_reply(ambiguous, action='allow_once')
        self.assertEqual((ctx.exception.status, ctx.exception.reason), (409, 'ambiguous-prompt'))

    def test_chat_reply_semantic_validation_stale_rejection_consume_and_foreman_sequences(self):
        # Bug (#4515 slice 2): chat/reply must reject raw keys with 400, verify promptId+rev under lock
        # returning 409 without sending keys on stale/duplicate/ambiguous prompts, map Foreman picker replies
        # to number+Enter / Tab+text+Enter, and consume delivered prompts without clearing a replacement.
        import dashboard_server_term_chat_io as io_mod
        _, jar = dh.login()
        io_mod._CHAT_IO_STATES.clear()
        self.addCleanup(io_mod._CHAT_IO_STATES.clear)
        for bad in (
            {'paneId': '%1', 'promptId': 'p1', 'keys': ['Enter']},
            {'promptId': 'p1', 'action': 'allow_once'},
            {'promptId': 'p1', 'rev': 0, 'action': 'allow_once'},
            {'promptId': 'p1', 'rev': True, 'action': 'allow_once'},
            {'promptId': 'bad id!', 'rev': 1, 'action': 'allow_once'},
            {'promptId': 'p1', 'rev': 1, 'action': 'raw'},
            {'promptId': 'p1', 'rev': 1, 'action': 'submit', 'text': 'bad\nline'},
            {'promptId': 'p1', 'rev': 1, 'action': 'submit', 'text': 'bad\u202ebidi'},
            {'promptId': 'p1', 'rev': 1, 'action': 'submit', 'choices': ['1', '1']},
            {'paneId': 'bad', 'promptId': 'p1', 'rev': 1, 'action': 'allow_once'},
        ):
            self.assertEqual(dh.post('/api/terms/ct-1/chat/reply', bad, jar).status, 400, bad)

        def pane_pair(prompt_obj, *, pane='%7', kind='foreman', cli='codex', cmd='python3',
                      fm_cli='codex', fm_dir='/tmp/fd', state='waiting', detail='question'):
            line1 = f'{pane}\t{kind}\trepo\t{cli}\ts1\t/tmp/t.jsonl\t{fm_dir}\t{fm_cli}\tfm-1\t/tmp/repo\t0\tmax\t{cmd}\t100'
            if prompt_obj is None:
                return f'{line1}\n\t\t\t100\t{cmd}\t0\t\n'
            p_json = json.dumps(prompt_obj, separators=(',', ':'))
            return f'{line1}\n{state}\t{detail}\t100\t100\t{cmd}\t{prompt_obj["rev"]}\t{p_json}\n'

        fm_prompt = _prompt('pick:d1', 2, 'pick', 'foreman', title='Release', command='', body='Publish?',
                            choices=[{'id': '1', 'label': 'Yes', 'description': ''},
                                     {'id': '2', 'label': 'No', 'description': ''}],
                            multi=False, allow_other=True)
        cur_prompt = [fm_prompt]
        keys_sent = []
        cleared = []

        def fake_tmux(*args, stdin=None):
            if args[0] == 'display-message':
                return _ok_tmux(pane_pair(cur_prompt[0]))
            if args[0] == 'show-option':
                return _ok_tmux(json.dumps(cur_prompt[0]) if cur_prompt[0] else '')
            if args[0] == 'set-option':
                cleared.append(args)
                return _ok_tmux('')
            if args[0] == 'send-keys':
                keys_sent.append(args)
                return _ok_tmux('')
            return _ok_tmux('')

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux):
            # Stale rev/promptId -> 409, zero keys sent.
            r_stale = dh.post('/api/terms/ct-fm-r/chat/reply',
                              {'paneId': '%7', 'promptId': 'pick:d1', 'rev': 1, 'action': 'submit', 'choices': ['1']}, jar)
            self.assertEqual(r_stale.status, 409)
            self.assertEqual(keys_sent, [])

            # Foreman single choice -> number + Enter, then consumed.
            r_ok = dh.post('/api/terms/ct-fm-r/chat/reply',
                           {'paneId': '%7', 'promptId': 'pick:d1', 'rev': 2, 'action': 'submit', 'choices': ['2']}, jar)
            self.assertEqual(r_ok.status, 200)
            self.assertEqual(r_ok.json()['keys'], ['2', 'Enter'])
            self.assertEqual(r_ok.json()['consumed'], True)
            self.assertEqual(keys_sent, [
                ('send-keys', '-t', '%7', '-l', '--', '2'),
                ('send-keys', '-t', '%7', 'Enter'),
            ])
            self.assertEqual(len(cleared), 1)

            # Duplicate replay -> 409 without sending additional keys.
            r_dup = dh.post('/api/terms/ct-fm-r/chat/reply',
                            {'paneId': '%7', 'promptId': 'pick:d1', 'rev': 2, 'action': 'submit', 'choices': ['2']}, jar)
            self.assertEqual(r_dup.status, 409)
            self.assertEqual(len(keys_sent), 2)

            # Foreman free-text reply -> Tab + text + Enter (with trailing ';' escaped).
            cur_prompt[0] = dict(fm_prompt, id='pick:d2', rev=3)
            keys_sent.clear()
            r_txt = dh.post('/api/terms/ct-fm-r/chat/reply',
                            {'paneId': '%7', 'promptId': 'pick:d2', 'rev': 3, 'action': 'submit', 'text': 'hold;'}, jar)
            self.assertEqual(r_txt.status, 200)
            self.assertEqual(keys_sent, [
                ('send-keys', '-t', '%7', 'Tab'),
                ('send-keys', '-t', '%7', '-l', '--', r'hold\;'),
                ('send-keys', '-t', '%7', 'Enter'),
            ])

            # Ambiguous prompt (no choices) -> 409 without sending keys.
            cur_prompt[0] = _prompt('claude-perm-4', 4, 'permission', 'claude', title='Permission requested',
                                    command='', body='Approve?', choices=[])
            keys_sent.clear()
            r_amb = dh.post('/api/terms/ct-fm-r/chat/reply',
                            {'paneId': '%7', 'promptId': 'claude-perm-4', 'rev': 4, 'action': 'allow_once'}, jar)
            self.assertEqual(r_amb.status, 409)
            self.assertEqual(keys_sent, [])

            # Failed send-keys must NOT consume the prompt.
            cur_prompt[0] = dict(fm_prompt, id='pick:d5', rev=5)
            cleared.clear()

            def fail_send(*args, stdin=None):
                if args[0] == 'send-keys':
                    return subprocess.CompletedProcess(['tmux'], 1, '', 'send failed')
                return fake_tmux(*args, stdin=stdin)

            with mock.patch.object(ds, 'term_tmux_run', side_effect=fail_send):
                self.assertEqual(
                    dh.post('/api/terms/ct-fm-r/chat/reply',
                            {'paneId': '%7', 'promptId': 'pick:d5', 'rev': 5, 'action': 'submit', 'choices': ['1']},
                            jar).status,
                    502,
                )
            self.assertFalse(io_mod.is_prompt_consumed('ct-fm-r', '%7', 'pick:d5', 5))
            self.assertEqual(cleared, [])

        # Concurrent replacement between send-keys and consume must NOT unset the newer prompt.
        cur_prompt[0] = dict(fm_prompt, id='pick:d6', rev=6)
        cleared.clear()

        def replace_on_send(*args, stdin=None):
            res = fake_tmux(*args, stdin=stdin)
            if args[0] == 'send-keys' and args[-1] == 'Enter':
                cur_prompt[0] = dict(fm_prompt, id='pick:d7', rev=7)
            return res

        with mock.patch.object(ds, 'term_tmux_run', side_effect=replace_on_send):
            r_rep = dh.post('/api/terms/ct-fm-r/chat/reply',
                            {'paneId': '%7', 'promptId': 'pick:d6', 'rev': 6, 'action': 'submit', 'choices': ['1']}, jar)
        self.assertEqual(r_rep.status, 200)
        self.assertEqual(cleared, [])

        # Screen-extracted Codex prompt disappears immediately from GET /api/terms/:id/chat once consumed.
        screen = 'Run command: git status\n1. Yes, proceed\n2. No\nPress enter to confirm or esc to cancel'
        codex_p = tp.extract_codex_prompt(screen, prompt_rev=0)
        io_mod._mark_prompt_consumed(io_mod._session_chat_state('ct-cdx'), '%9', codex_p['id'], codex_p['rev'])
        self.assertTrue(io_mod.is_prompt_consumed('ct-cdx', '%9', codex_p['id'], codex_p['rev']))
        with mock.patch.object(ds, 'term_tmux_run', side_effect=lambda *a, **kw: (
            _ok_tmux(pane_pair(None, pane='%9', kind='lane-fast', cli='codex', cmd='codex', fm_cli='', fm_dir=''))
            if a[0] == 'display-message' else _ok_tmux(screen)
        )), mock.patch.object(ds._term_chat, 'read_chat_from_meta', return_value=_chat_envelope('ct-cdx', '%9', 'codex')), \
                mock.patch.object(tp.time, 'time', return_value=105.0):
            got = dh.get('/api/terms/ct-cdx/chat?tail=1', jar)
        self.assertEqual(got.status, 200)
        self.assertIsNone(got.json()['prompt'])

    def test_question_prompt_preserves_newlines_while_permission_strips_them(self):
        # Bug (#4547): question body and choice descriptions must keep line breaks (for standalone URLs/Markdown)
        # while ANSI/control/bidi chars are stripped and permission bodies/titles stay single-line.
        q = tp.normalize_prompt(_prompt(
            pid='claude:q-nl', rev=1, kind='question', cli='claude',
            title='Line1\nLine2', command='',
            body='Read:\r\n\x1b[31mhttps://example.com/a\x1b[0m\u202e\n\n\nPick one.',
            choices=[
                {'id': '1', 'label': 'Opt\nOne', 'description': 'See\nhttps://example.com/opt'},
                {'id': '2', 'label': 'Opt Two', 'description': 'Plain'},
            ],
            allow_other=True,
        ))
        self.assertEqual(q['title'], 'Line1 Line2')
        self.assertEqual(q['body'], 'Read:\nhttps://example.com/a\n\nPick one.')
        self.assertEqual(q['choices'][0]['label'], 'Opt One')
        self.assertEqual(q['choices'][0]['description'], 'See\nhttps://example.com/opt')

        perm = tp.normalize_prompt(_prompt(
            pid='claude:p-nl', rev=2, kind='permission', cli='claude',
            title='Edit', command='', body='a\nb',
        ))
        self.assertEqual(perm['body'], 'a b')

    def test_codex_async_acceptance_is_pending_and_stalled_answers_never_replay(self):
        import os

        import dashboard_server_term_chat_io as io
        _, jar = dh.login()
        self.addCleanup(io._CHAT_IO_STATES.clear)
        path = self.tmp / 'sessions' / 'rollout.jsonl'
        path.parent.mkdir()
        qs = [{'title': title, 'options': ['A', 'B']} for title in ('Scope?', 'Colors?', 'Tags?')]
        records = [
            {'type': 'function_call', 'name': 'request_user_input_async', 'call_id': 'q1',
             'arguments': json.dumps({'questions': qs})},
            {'type': 'function_call_output', 'call_id': 'q1', 'output': '{"accepted":true}'},
        ]
        path.write_text(''.join(json.dumps({'type': 'response_item', 'payload': p}) + '\n' for p in records))
        screen = 'Queued follow-up inputs\n? 3 questions\nshift+← to answer'
        keys = []

        def tmux(*args, stdin=None):
            nonlocal screen
            if args[0] == 'display-message':
                line = _meta_out(cli='codex', cmd='codex', state='working', detail='', active='0')
                if 'pane_pid' in args[4]:
                    line = line.replace('0\nworking', '0\t\tcodex\t100\nworking')
                return _ok_tmux(line.replace('/tmp/t.jsonl', str(path)))
            if args[0] == 'capture-pane':
                if keys == ['S-Left']:
                    screen = '1 of 3\nScope?\n› 1. A\n2. B\n3. Other\nenter submit   ^] skip   shift+→ main prompt'
                if keys and keys[-1] == 'Enter':
                    return subprocess.CompletedProcess(args, 1, '', 'capture failed')
                return _ok_tmux(screen)
            if args[0] == 'send-keys':
                keys.append(args[-1])
            return _ok_tmux('')

        url = '/api/terms/ct-cx/chat'
        with mock.patch.dict(os.environ, CODEX_HOME=str(self.tmp)), mock.patch.object(ds, 'term_tmux_run', tmux):
            page = dh.get(url, jar).json()
            prompt = page['prompt']
            self.assertEqual([q['body'] for q in prompt['questions']], [q['title'] for q in qs])
            self.assertEqual(prompt['questions'][0]['choices'][1]['label'], 'B')
            reply = {'promptId': prompt['id'], 'paneId': '%1', 'rev': prompt['rev'], 'action': 'submit',
                     'answers': [{'choices': ['2']}, {'text': 'custom'}, {'choices': ['1']}]}
            for _ in range(2):
                result = dh.post(url + '/reply', reply, jar)
                self.assertEqual(result.status, 409)
                self.assertIn('already received answer 1', result.text)
            self.assertEqual(keys, ['S-Left', 'Down', 'Enter'])
            keys.clear()
            screen = 'Ask Codex to do anything'
            self.assertIsNone(dh.get(url, jar).json()['prompt'])

    def test_claude_multi_question_reply_steps_validation_screen_wait_and_remote(self):
        # Bug (#4698): multi-question AskUserQuestion calls must validate all questions before sending
        # any key, send Claude Code 2.1.358 keys per question while verifying each next screen and
        # Submit answers, stop without consuming on screen mismatch, and consume only on final remote SSH step.
        import dashboard_server_term_chat_io as io_mod
        _, jar = dh.login()
        io_mod._CHAT_IO_STATES.clear()
        self.addCleanup(io_mod._CHAT_IO_STATES.clear)

        mq_raw = _prompt(
            pid='claude:tu-m1:abcdef12', rev=3, kind='question', cli='claude',
            title='Scope', command='', body='Which scope?',
            choices=[{'id': '1', 'label': 'UI', 'description': ''},
                     {'id': '2', 'label': 'API', 'description': ''}],
            multi=False, allow_other=True,
        )
        mq_raw['questions'] = [
            {'header': 'Scope', 'body': 'Which scope?', 'multiSelect': False, 'allowOther': True,
             'choices': [{'id': '1', 'label': 'UI', 'description': ''},
                         {'id': '2', 'label': 'API', 'description': ''}]},
            {'header': 'Colors', 'body': 'Pick colors?', 'multiSelect': True, 'allowOther': True,
             'choices': [{'id': '1', 'label': 'Red', 'description': ''},
                         {'id': '2', 'label': 'Blue', 'description': ''}]},
            {'header': 'Extra', 'body': 'Any extra note?', 'multiSelect': False, 'allowOther': True,
             'choices': [{'id': '1', 'label': 'No', 'description': ''},
                         {'id': '2', 'label': 'Yes', 'description': ''}]},
            {'header': 'Tags', 'body': 'Select tags?', 'multiSelect': True, 'allowOther': True,
             'choices': [{'id': '1', 'label': 'Fast', 'description': ''},
                         {'id': '2', 'label': 'Safe', 'description': ''}]},
        ]
        mq = tp.normalize_prompt(mq_raw)
        self.assertIsNotNone(mq)
        self.assertEqual(len(mq['questions']), 4)

        steps = tp.plan_prompt_steps(mq, action='submit', answers=[
            {'choices': ['2']},
            {'choices': ['1', '2']},
            {'text': 'urgent'},
            {'choices': ['1'], 'text': 'v2'},
        ])
        self.assertEqual([s[0] for s in steps], [
            [('lit', '2')],
            [('lit', '1'), ('lit', '2'), ('named', 'Right')],
            [('lit', '3')], [('lit', 'urgent')], [('named', 'Enter')],
            [('lit', '1'), ('lit', '3')], [('lit', 'v2')], [('named', 'Enter')], [('named', 'Enter')],
            [('lit', '1')],
        ])
        self.assertFalse(steps[0][1][1]('Pick colors?'))
        self.assertEqual(steps[-1][1][0], 'Submit answers')

        # 3-question HTTP round trip: refusal before any key, screen mismatch stops cleanly, success consumes.
        mq3 = dict(mq, id='claude:tu-m3:12345678', rev=1, questions=[
            dict(q, body=q['body'] + '\n' + 'More detail. ' * 20) for q in mq['questions'][:3]])

        # Other CLIs must keep every choice and open the write-in field before sending text.
        answers = [{'choices': ['2']}, {'choices': ['1', '2']}, {'text': 'hi'}]
        agy = tp.plan_prompt_steps(dict(mq3, cli='antigravity'), action='submit', answers=answers)
        self.assertEqual([[v for _, v in keys] for keys, _ in agy], [
            ['Down', 'Enter'], ['Space', 'Down', 'Space', 'Enter'], ['Down', 'Down', 'Enter'], ['hi', 'Enter']])
        self.assertTrue(agy[1][1][1]('Question 2/3: Pick colors?'))
        self.assertFalse(agy[1][1][1]('Question 1/3: Pick colors?'))
        oc = tp.plan_prompt_steps(dict(mq3, cli='opencode'), action='submit', answers=answers)
        self.assertEqual([[v for _, v in keys] for keys, _ in oc], [
            ['Down', 'Enter'], ['Enter', 'Down', 'Enter', 'Tab'], ['Down', 'Down', 'Enter'],
            ['hi', 'Enter'], ['Enter']])
        self.assertFalse(oc[-1][1][1]('Scope Colors Extra Submit\n↑↓ select enter submit'))
        self.assertTrue(oc[-1][1][1]('Scope Colors Extra Submit\nExtra: hi\nenter submit esc dismiss'))

        def pane_pair(prompt_obj, pane='%7'):
            line1 = f'{pane}\tlane-fast\trepo\tclaude\ts1\t/tmp/t.jsonl\t\t\t\t/tmp/repo\t0\tmax\tclaude\t100'
            p_json = json.dumps(prompt_obj, separators=(',', ':'))
            return f'{line1}\nwaiting\tquestion\t100\t100\tclaude\t{prompt_obj["rev"]}\t{p_json}\n'

        keys_sent = []
        reads_at_send = []
        reads = 0
        cleared = []
        screens = iter([])

        def fake_tmux(*args, stdin=None):
            nonlocal reads
            if args[0] == 'display-message':
                return _ok_tmux(pane_pair(mq3))
            if args[0] == 'capture-pane':
                reads += 1
                return _ok_tmux(next(screens))
            if args[0] == 'send-keys':
                reads_at_send.append(reads)
                keys_sent.append(args)
                return _ok_tmux('')
            if args[0] == 'show-option':
                return _ok_tmux(json.dumps(mq3))
            if args[0] == 'set-option':
                cleared.append(args)
                return _ok_tmux('')
            return _ok_tmux('')

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_tmux), \
                mock.patch.object(io_mod, 'time', wraps=io_mod.time) as clock:
            # One virtual second per poll, including a delayed page and a lost Enter.
            clock.monotonic.side_effect = iter(range(200))
            # Missing question / bad option / mixed top-level choices -> 400 and zero keys sent.
            for bad in (
                {'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                 'answers': [{'choices': ['1']}, {'choices': ['2']}]},
                {'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                 'answers': [{'choices': ['1']}, {'choices': ['1']}, {'choices': ['9']}]},
                {'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                 'choices': ['1'], 'answers': [{'choices': ['1']}, {'choices': ['1']}, {'choices': ['1']}]},
            ):
                r_bad = dh.post('/api/terms/ct-mq/chat/reply', bad, jar)
                self.assertEqual(r_bad.status, 400, bad)
            self.assertEqual(keys_sent, [])

            # Initial capture None -> 409 and zero keys sent.
            def fail_cap(*args, stdin=None):
                if args[0] == 'capture-pane':
                    return subprocess.CompletedProcess(['tmux'], 1, '', 'no pane')
                return fake_tmux(*args, stdin=stdin)

            with mock.patch.object(ds, 'term_tmux_run', side_effect=fail_cap):
                r_nc = dh.post('/api/terms/ct-mq/chat/reply', {
                    'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                    'answers': [{'choices': ['1']}, {'choices': ['1']}, {'text': 'hi'}],
                }, jar)
            self.assertEqual(r_nc.status, 409)
            self.assertEqual(keys_sent, [])

            # Screen mismatch before Q2 -> stops after step 0, does not consume, returns 409.
            screens = iter(['Which scope?\n1. UI\n2. API'] + ['Wrong screen'] * 3)
            r_mm = dh.post('/api/terms/ct-mq-mm/chat/reply', {
                'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                'answers': [{'choices': ['1']}, {'choices': ['2']}, {'text': 'hi'}],
            }, jar)
            self.assertEqual(r_mm.status, 409)
            self.assertEqual(keys_sent, [('send-keys', '-t', '%7', '-l', '--', '1')])
            self.assertFalse(io_mod.is_prompt_consumed('ct-mq-mm', '%7', mq3['id'], 1))
            self.assertEqual(cleared, [])

            # The first answer arrived late. Retrying on the second tab must leave it alone.
            keys_sent.clear()
            retry = {'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                     'answers': [{'choices': ['1']}, {'choices': ['2']}, {'text': 'hi'}]}
            screens = iter(['Which scope?\nPick colors?'])
            self.assertEqual(dh.post('/api/terms/ct-mq-mm/chat/reply', retry, jar).status, 409)
            self.assertEqual(keys_sent, [])
            second = 'Ask before you Submit.\nAsk Scope ✔   Colors   Extra   Submit\n1. Red\n2. Blue'
            third = 'Ask Scope ✔   Colors ✔   Extra   Submit\n1. No\n2. Yes'
            submit = 'Review answers\n1. Submit answers\n2. Cancel'

            def editor(page, value=''):
                return page + '\n❯ 3. ' + value + '\nenter to submit'

            screens = iter([second, third, editor(third), editor(third, 'hi'), submit])
            resumed = dh.post('/api/terms/ct-mq-mm/chat/reply', retry, jar)
            self.assertEqual(resumed.status, 200, resumed.text)
            self.assertEqual([args[-1] for args in keys_sent], ['2', 'Right', '3', 'hi', 'Enter', '1'])
            self.assertEqual(len(cleared), 1)
            cleared.clear()
            keys_sent.clear()
            screens = iter([third, third, third, third])
            stopped = dh.post('/api/terms/ct-mq/chat/reply', retry, jar)
            self.assertEqual(stopped.status, 409)
            self.assertIn('Claude has your answers 1 and 2. Press Submit answer', stopped.text)
            self.assertEqual([args[-1] for args in keys_sent], ['3'])
            self.assertEqual(cleared, [])

            # On a low pane only the tabs fit above the options. A capture must separate each
            # write, or Claude treats the number, answer and Enter as one paste.
            keys_sent.clear()
            reads_at_send.clear()
            reads = 0
            first = 'Ask Scope   Colors   Extra   Submit\n1. UI\n2. API'

            screens = iter([
                first, editor(first), editor(first, 'one'),
                editor(first, 'one'), second, editor(second), editor(second, 'two'),
                second + '\n❯ 3. [✔] two',
                third, editor(third), editor(third, 'three'),
                *([editor(third, 'three')] * 4), submit,
            ])
            r_ok = dh.post('/api/terms/ct-mq-long/chat/reply', {
                'paneId': '%7', 'promptId': mq3['id'], 'rev': 1, 'action': 'submit',
                'answers': [{'text': 'one'}, {'text': 'two'}, {'text': 'three'}],
            }, jar)
            self.assertEqual(r_ok.status, 200, r_ok.text)
            self.assertEqual(r_ok.json()['keys'], [
                '3', 'one', 'Enter', '3', 'two', 'Enter', 'Enter', '3', 'three', 'Enter', 'Enter', '1'])
            self.assertEqual(reads_at_send, [1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 15, 16])
            self.assertEqual(len(cleared), 1)

        # Remote SSH multi-question verifies screens and passes consume only on the final SSH send.
        rem_screens = iter([
            'Ask before you Submit.\nWhich scope?\n1. UI',
            'Pick colors?\n1. Red',
            'Any extra note?\n1. No',
            editor('Any extra note?\n1. No'),
            editor('Any extra note?\n1. No', 'ok'),
            '1. Submit answers\n2. Cancel',
        ])
        send_cmds = []
        rem_pinfo = json.dumps({
            'pmeta': f'waiting\tquestion\t100\t100\tclaude\t1\t{json.dumps(mq3, separators=(",", ":"))}',
            'screen': None, 'now': 105.0, 'kind': 'lane-fast',
        })

        def fake_rem_ssh(argv, timeout, label, *, stdin=None):
            cmd = argv[-1]
            if 'display-message' in cmd:
                line1 = '%3\tlane-fast\trepo\tclaude\ts1\t/tmp/t.jsonl\t\t\t\t/tmp/repo\t0\tmax\tclaude\t100\n'
                return _ok_tmux(line1 + tp.TERM_CHAT_PROMPT_SEP + rem_pinfo)
            if 'capture-pane' in cmd:
                return _ok_tmux(next(rem_screens))
            if 'send-keys' in cmd:
                send_cmds.append(cmd)
                return _ok_tmux('')
            return _ok_tmux('')

        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('box', 'ops@box.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/ct.sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh', side_effect=fake_rem_ssh):
            r_rem = ds._term_host.term_host_chat_reply(
                'host-ct-mq', 'max', prompt_id=mq3['id'], rev=1, action='submit',
                answers=[{'choices': ['1']}, {'choices': ['2']}, {'text': 'ok'}], pane_id='%3',
            )
        self.assertEqual(r_rem['consumed'], True)
        self.assertEqual(len(send_cmds), 6)
        for cmd in send_cmds[:-1]:
            self.assertNotIn('set-option -p -u -t %3 @conveyor_agent_prompt', cmd)
        self.assertIn('set-option -p -u -t %3 @conveyor_agent_prompt', send_cmds[-1])


if __name__ == '__main__':
    unittest.main()
