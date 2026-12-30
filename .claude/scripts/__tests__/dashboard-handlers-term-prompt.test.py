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


if __name__ == '__main__':
    unittest.main()
