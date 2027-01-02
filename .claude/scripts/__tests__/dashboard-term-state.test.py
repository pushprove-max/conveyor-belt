# SPDX-License-Identifier: Apache-2.0
"""Terminal activity rules with fixed tmux and observation times."""
import contextlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from dashboard_handlers import ds
from fixture_dir import fixture_dir


class TerminalState(unittest.TestCase):
    def test_only_recent_visible_prompts_after_three_quiet_seconds_can_interrupt_work(self):
        def observe(screen, now=103, state='working'):
            return ds.term_agent_state('foreman', state, '', '99', 'cli', '100', screen=screen, now=now)

        self.assertEqual(observe('Esc to cancel', 102.99)['agentState'], 'working')
        self.assertEqual(observe('Thinking…\nWhich file?')['agentState'], 'working')
        self.assertEqual(observe('Allow once\n' + 'Thinking…\n' * 12)['agentState'], 'working')
        self.assertEqual(observe('Allow once', state='idle')['agentState'], 'idle')
        for anchor in ('[Y/n]', '[y/N]', '(y/n)', 'Esc to cancel', 'Enter to confirm',
                       'Press Enter to continue', 'Take over / Leave it'):
            self.assertEqual(observe(anchor + '\n' + ' \nline\n' * 11),
                             {'agentState': 'waiting', 'agentSource': 'pane', 'agentDetail': 'prompt'}, anchor)
        for anchor in ('Allow once', 'Allow always', 'Yes, allow', 'Do you want to proceed?'):
            self.assertEqual(observe(anchor, state=''),
                             {'agentState': 'waiting', 'agentSource': 'pane', 'agentDetail': 'permission'}, anchor)

    def test_codex_approval_stays_waiting_past_idle_timeout(self):
        screen = '1. Yes, proceed\nPress enter to confirm or esc to cancel'
        self.assertEqual(ds.term_agent_state('lane-fast', 'working', '', '99', 'codex', '100',
                                             screen=screen, now=161),
                         {'agentState': 'waiting', 'agentSource': 'pane', 'agentDetail': 'permission'})

    def test_claude_folder_trust_question_waits_for_an_answer(self):
        # Bug: Claude Code 2.1.358 writes "enter to confirm" in lower case, so the rail said Working at this question.
        screen = ('Trust this folder?\n/srv/shop\nFiles here can run code without asking. Learn more\n'
                  '❯ No, exit\n  Yes, I trust this folder\nenter to confirm · esc to cancel')
        self.assertEqual(ds.term_agent_state('foreman', '', '', '', 'claude', '100', screen=screen, now=103),
                         {'agentState': 'waiting', 'agentSource': 'pane', 'agentDetail': 'prompt'})

    def test_approved_claude_command_resumes_before_post_tool_hook(self):
        hook = ('foreman', 'waiting', 'permission', '100', 'claude')
        self.assertEqual(ds.term_agent_state(*hook, '100', now=103)['agentState'], 'waiting')
        self.assertEqual(ds.term_agent_state(*hook, '101', screen='Running', now=104),
                         {'agentState': 'working', 'agentSource': 'pane'})
        self.assertEqual(ds.term_agent_state(*hook, '101', screen='Yes, allow', now=104)['agentState'], 'waiting')

    def test_interrupted_hook_goes_idle_only_when_both_hook_and_output_are_stale(self):
        def observe(at, activity, screen='Thinking'):
            return ds.term_agent_state('foreman', 'working', '', at, 'cli', activity, screen=screen, now=161)

        self.assertEqual(observe('100', '100'), {'agentState': 'idle', 'agentSource': 'pane'})
        self.assertEqual(observe('100', '161')['agentState'], 'working')
        self.assertEqual(observe('100', '101')['agentState'], 'working')
        self.assertEqual(observe('160', '100')['agentState'], 'working')
        self.assertEqual(observe('100', '100', 'Allow once')['agentState'], 'waiting')

    def test_only_a_return_to_shell_after_the_hook_clears_its_state_and_detail(self):
        for kind in ('shell-local', 'shell-host'):
            idle = {'agentSource': 'shell', 'agentState': 'idle'}
            for command in ('sh', '-bash', 'zsh', 'fish', 'dash', 'ksh', 'tcsh', 'csh'):
                self.assertEqual(ds.term_agent_state(kind, '', '', '', command, '100'), idle, command)
            self.assertEqual(ds.term_agent_state(kind, '', '', '', 'make', '100'),
                             {'agentSource': 'shell', 'agentState': 'working'})
            hook = (kind, 'waiting', 'question', '100')
            self.assertEqual(ds.term_agent_state(*hook, 'cli', '101')['agentSource'], 'hook')
            self.assertEqual(ds.term_agent_state(*hook, '-bash', '100')['agentDetail'], 'question')
            self.assertEqual(ds.term_agent_state(*hook, '-bash', '101'), idle)

    def _base_session_fields(self, *, sid='ct-1', mode='', model='', effort='', browser='', kind='lane-fast', cli='claude'):
        return [
            sid, '1700000000', '0', kind, 'api', 'max', 'lbl', cli, '/tmp/s', '0', '', mode,
            'working', '', '1700000010', 'claude', '1700000011', '120', '40', '', '',
            model, effort, browser,
        ]

    def _row_at(self, state, at, now, *, done_at='', cli='codex'):
        fields = self._base_session_fields(cli=cli)
        fields[12], fields[14], fields[19] = state, str(at), str(done_at)
        with mock.patch.object(ds._term_state._core.time, 'time', return_value=now):
            return ds._term_parse_session_line('\t'.join(fields))

    def test_a_finished_turn_is_idle_after_one_minute_for_each_cli(self):
        # Bug (#4762): only Claude sends an event after the end of a turn, so the others said "Finished turn" for hours.
        for cli in ('antigravity', 'codex', 'opencode', 'claude'):
            for now, state in ((1060, 'done'), (1061, 'idle'), (4600, 'idle')):
                row = self._row_at('done', 1000, now, done_at=1000, cli=cli)
                self.assertEqual((row['agentState'], row['agentDoneAt'], row.get('agentJustDone', False)),
                                 (state, ds.stamp(1000), state == 'done'), (cli, now))
        # Claude's idle_prompt event came: the stored state is idle, and the end of the turn stays for the unread mark.
        row = self._row_at('idle', 1058, 1059, done_at=1000, cli='claude')
        self.assertEqual((row['agentState'], row['agentDoneAt']), ('idle', ds.stamp(1000)))
        self.assertNotIn('agentJustDone', row)
        # An idle session that finished no turn gets no end time, so no unread mark.
        self.assertNotIn('agentDoneAt', self._row_at('idle', 1000, 4600))

    def test_a_wait_and_work_do_not_become_idle_with_age(self):
        # Bug it catches: an age rule on each state, which hides a question that is an hour old.
        for state in ('waiting', 'working'):
            self.assertEqual(self._row_at(state, 1000, 4600)['agentState'], state)

    def _split_row(self, now, *panes, ids=('%1', '%2', '%3')):
        """The session row for panes of (state, at, done_at)."""
        rows = [['ct-1', '0', ids[i - 1], str(i), '1', str(int(i == 1)), state, '', str(at), str(done_at), 'codex', '1000', '']
                for i, (state, at, done_at) in enumerate(panes, 1)]
        session = {'id': 'ct-1', 'kind': 'lane-research'}
        with mock.patch.object(ds._term_state._core.time, 'time', return_value=now):
            ds._term_state.aggregate_session_panes([session], rows)
        return session

    def test_a_finished_pane_keeps_its_end_time_beside_a_later_idle_pane(self):
        # Bug it catches: after the minute both panes are idle, the later one wins, and the unread mark goes.
        session = self._split_row(4600, ('done', 1000, 1000), ('idle', 3000, ''))
        self.assertEqual((session['agentState'], session.get('agentDoneAt')), ('idle', ds.stamp(1000)))

    def test_a_finished_pane_keeps_its_end_time_beside_a_pane_that_works_or_waits(self):
        # Bug it catches: the other pane, or a later turn in a third one, hid the end of the turn. Its alert never came, and
        # its unread mark came back when the pane with the later turn closed.
        for state in ('working', 'waiting'):
            for now, just in ((1030, {'agentJustDone': True}), (4600, {})):
                session = self._split_row(now, ('done', 990, 990), (state, 1020, ''), ('done', 1000, 1000))
                self.assertEqual((session['agentState'], session['agentPaneIndex']), (state, 2), now)
                turns = [{k: v for k, v in session.items() if k in ('agentDoneAt', 'agentJustDone')},
                         *session.get('agentMoreDone', [])]
                self.assertEqual(turns, [{'agentDoneAt': ds.stamp(1000), **just},
                                         {'agentDoneAt': ds.stamp(990), 'agentDonePane': '%1', **just}], (state, now))

    def test_panes_that_finish_in_the_same_second_are_two_turns(self):
        # Bug it catches: the turns were kept by their end in whole seconds, so the second pane's alert never came.
        session = self._split_row(1030, ('done', 1000, 1000), ('working', 1020, ''), ('done', 1000, 1000))
        turn = {'agentDoneAt': ds.stamp(1000), 'agentJustDone': True}
        self.assertEqual(({k: session[k] for k in turn}, session['agentDonePane'], session['agentMoreDone']),
                         (turn, '%1', [{**turn, 'agentDonePane': '%3'}]))

    def test_a_pane_that_finishes_in_the_second_of_a_closed_one_gives_its_own_alert(self):
        # Bug it catches: the key was the end and a place in the list, so the second pane's turn took the key of the closed
        # pane's turn, and its alert never came.
        prefs = {'enabled': True, 'events': {'terminal': True}}
        for left in (1, 2):  # The panes that stay open: with one, its row replaces the session's own state.
            seen, alerts, prev = set(), [], [self._split_row(1000, *[('working', 990, '')] * 3)]
            reads = ((1000, [('%1', 'done', 1000), ('%2', 'working', ''), ('%3', 'working', '')]),
                     (1001, [('%2', 'done', 1000), ('%3', 'working', '')][:left]),
                     (1002, [('%2', 'done', 1000)]))
            for now, panes in reads:
                session = self._split_row(now, *[(state, 1000, done) for _, state, done in panes],
                                          ids=[pane for pane, *_ in panes])
                ds._webpush.rearm_terminal_seen([session], seen, prev)
                events = ds._webpush.terminal_diff(prev, [session], prefs, seen)
                seen.update(event['key'] for event in events)
                alerts.append(len(events))
                prev = [session]
            self.assertEqual(alerts, [1, 1, 0], left)

    def test_a_new_turn_keeps_the_end_of_the_last_one(self):
        # Bug it catches: the next prompt took the unread mark away before the owner opened the session, and no alert came
        # when it followed the end of the turn between two polls.
        for now, just in ((1030, True), (4600, False)):
            for state in ('working', 'waiting'):
                row = self._row_at(state, 1020, now, done_at='1000+')
                self.assertEqual((row['agentState'], row['agentDoneAt'], row.get('agentJustDone', False)),
                                 (state, ds.stamp(1000), just), now)
        # The active pane of a split session, whose state comes from its screen, keeps it too.
        pane = ['ct-1', '0', '%1', '1', '1', '1', 'working', '', '1020', '1000+', 'codex', '1000', '']
        session = {'id': 'ct-1', 'kind': 'lane-research'}
        ds._term_state.aggregate_session_panes([session], [pane, [*pane[:5], '0', *pane[6:9], '', *pane[10:]]],
                                               active_overrides={'ct-1': {'agentState': 'waiting', 'agentSource': 'pane'}})
        self.assertEqual((session['agentState'], session.get('agentDoneAt')), ('waiting', ds.stamp(1000)))

    def test_a_wait_for_done_does_not_match_the_turn_before_an_interrupted_one(self):
        # Bug it catches: the kept end of an earlier turn ended the wait, though the newest turn did not finish.
        core = ds._term_state._core
        row = self._row_at('idle', 2000, 4600, done_at='1000+')
        with mock.patch.object(core, '_cli_batch_sessions', return_value=[row]), \
                mock.patch.object(core.time, 'monotonic', side_effect=(0, 0, 0, 9)), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(core._cli_wait('svc', 'ct-1', 'done', 5), 124)

    def test_a_wait_for_done_goes_on_while_another_pane_works(self):
        # Bug it catches: the end of a turn in one pane ended the wait for a session that works.
        core, rows = ds._term_state._core, []
        for state in ('working', 'idle'):
            rows.append([{'id': 'ct-1', 'agentState': state, 'agentDoneAt': ds.stamp(1000)}])
        with mock.patch.object(core, '_cli_batch_sessions', side_effect=rows) as read, mock.patch.object(core.time, 'sleep'):
            self.assertEqual(core._cli_wait('svc', 'ct-1', 'done', 5), 0)
        self.assertEqual(read.call_count, 2)

    def test_a_read_that_the_end_of_the_wait_cuts_short_is_a_timeout_of_the_wait(self):
        # Bug it catches: on a busy machine the last read, which gets only the time that is left, did not finish, and the
        # wait said that tmux failed (exit 1) in place of its own timeout (exit 124). A read with its full time still does.
        core = ds._term_state._core
        for timeout, code, text in (('1', 124, 'timed out waiting for session ct-1'), ('60', 1, 'tmux did not finish in time')):
            err = io.StringIO()
            with mock.patch.object(core, 'term_batch_state', side_effect=subprocess.TimeoutExpired('tmux', 2)), \
                    contextlib.redirect_stderr(err):
                self.assertEqual(core.main(['svc', 'wait', 'ct-1', 'done', timeout]), code, err.getvalue())
            self.assertIn(text, err.getvalue())

    def test_the_full_list_keeps_what_the_poll_saw_in_the_active_pane_of_a_split_session(self):
        # Bug it catches: reading all panes for the full list put the hook's working over the prompt on the screen.
        line = '\t'.join(self._base_session_fields() + ['%1', '', '', '', '', '1700000020'])
        session = ds._term_parse_session_line(line)
        session.update(agentState='waiting', agentSource='pane', agentDetail='prompt')
        panes = ''.join('\t'.join(['', 'ct-1', '0', f'%{i}', str(i), '1', active, state, '', '1700000010', '', 'claude',
                                   '1700000011', '', '1700000020']) + '\n'
                        for i, active, state in ((0, '1', 'working'), (1, '0', 'idle')))
        row, = ds._term_reconcile_sessions([session], line + '\n' + panes)
        self.assertEqual((row['agentState'], row['agentDetail'], row['paneCount']), ('waiting', 'prompt', 2))

    def test_parse_session_fields_sanitizes_metadata_and_omits_blank_values(self):
        # Bug (#4629/#4665): term_parse_session_fields dropped @conveyor_model/@conveyor_effort/@conveyor_browser
        # or leaked raw/blank values.
        parse = ds._term_state._core.term_parse_session_fields
        fmt_fields = ds._term_state._core.TERM_TMUX_LIST_FMT.split('\t')
        self.assertEqual(len(fmt_fields), 24)
        self.assertEqual(fmt_fields[21:24], ['#{@conveyor_model}', '#{@conveyor_effort}', '#{@conveyor_browser}'])

        panes = {}
        line = '\t'.join(self._base_session_fields(
            mode=' \x1b[32mauto\x1b[0m\u200b ',
            model='\x1b[31mclaude-sonnet-4-6\x1b[0m\r\n',
            effort='  high\u202e  ',
            browser='  \x1b[36mhttp://127.0.0.1:20123\x1b[0m\r\n ',
        ))
        item, sock = parse(line, panes=panes)
        self.assertEqual(sock, '/tmp/s')
        self.assertEqual(item['mode'], 'auto')
        self.assertEqual(item['model'], 'claude-sonnet-4-6')
        self.assertEqual(item['effort'], 'high')
        self.assertEqual(item['browserUrl'], 'http://127.0.0.1:20123')
        self.assertEqual(item['cols'], 120)
        self.assertEqual(item['rows'], 40)
        self.assertEqual(item['agentState'], 'working')
        self.assertEqual(len(panes), 1)

        blank_line = '\t'.join(self._base_session_fields(
            sid='ct-2', mode='   ', model='\x1b[31m\x1b[0m', effort='\u200b\r\n', browser='  \u200b ',
        ))
        blank_item, _ = parse(blank_line)
        for key in ('mode', 'model', 'effort', 'browserUrl'):
            self.assertNotIn(key, blank_item)

        legacy_item, _ = parse('ct-3\t1700000000\t0\tforeman\tapi\tmax\tlbl\tclaude\t/tmp/s\t0\t')
        for key in ('mode', 'model', 'effort', 'browserUrl'):
            self.assertNotIn(key, legacy_item)

        # Bug (E2, #4665): attacker-set @conveyor_browser values must not leak non-loopback or bad-scheme URLs.
        for bad in (
            'javascript:alert(1)',
            'https://attacker.example/cdp',
            'http://localhost:20001',
            'http://0.0.0.0:20001',
            'http://127.0.0.1:0',
            'http://127.0.0.1:00080',
            'http://127.0.0.1:70000',
            'http://127.0.0.1:20001/extra',
        ):
            bad_item, _ = parse('\t'.join(self._base_session_fields(sid='ct-bad', browser=bad)))
            self.assertNotIn('browserUrl', bad_item, bad)

    def test_parse_session_line_preserves_pane_and_chat_identity_with_29_fields(self):
        # Bug (#4629/#4665): expanding base TERM_TMUX_LIST_FMT to 24 fields without shifting _term_parse_session_line's
        # extra slice to parts[24:29] breaks paneId, agentSessionId, and chatSupported.
        # The host's clock and the pane and window counts come after the 29.
        self.assertEqual(ds.TERM_TMUX_LIST_FMT.split('\t')[24:29], [
            '#{pane_id}', '#{@conveyor_agent_session}', '#{@conveyor_foreman_session}', '#{@conveyor_foreman_cli}',
            '#{@conveyor_foreman_dir}'])
        extra = ['%42', 'sess-abc', '', '', '']
        full_line = '\t'.join(self._base_session_fields(
            mode='yolo', model='opus', effort='xhigh', browser='http://127.0.0.1:20222',
        ) + extra)
        item = ds._term_parse_session_line(full_line)
        self.assertEqual(item['mode'], 'yolo')
        self.assertEqual(item['model'], 'opus')
        self.assertEqual(item['effort'], 'xhigh')
        self.assertEqual(item['browserUrl'], 'http://127.0.0.1:20222')
        self.assertEqual(item['paneId'], '%42')
        self.assertEqual(item['agentSessionId'], 'sess-abc')
        self.assertTrue(item['chatSupported'])

        foreman_line = '\t'.join(self._base_session_fields(
            sid='ct-fm', kind='foreman', cli='', mode='auto', model='gpt-5.4', effort='medium',
        ) + ['%7', '', 'fm-99', 'codex', '/tmp/fm'])
        fm_item = ds._term_parse_session_line(foreman_line)
        self.assertEqual(fm_item['paneId'], '%7')
        self.assertEqual(fm_item['agentSessionId'], 'fm-99')
        self.assertTrue(fm_item['chatSupported'])
        self.assertEqual((fm_item['mode'], fm_item['model'], fm_item['effort']), ('auto', 'gpt-5.4', 'medium'))
        self.assertNotIn('browserUrl', fm_item)

    def test_status_read_exposes_metadata_and_omits_blank_or_identity_fields(self):
        # Bug (#4629): term_status_read stripped mode/model/effort from /api/terms?state=1 or leaked identity keys.
        local = [
            ds._term_parse_session_line('\t'.join(self._base_session_fields(
                sid='ct-local', mode='auto', model='\x1b[32msonnet\x1b[0m', effort='high',
            ) + ['%1', 'local-sid', '', '', ''])),
            ds._term_parse_session_line('\t'.join(self._base_session_fields(
                sid='ct-blank', mode='  ', model='', effort='\u200b',
            ) + ['%2', 'blank-sid', '', '', ''])),
        ]
        remote = [
            dict(ds._term_parse_session_line('\t'.join(self._base_session_fields(
                sid='ct-remote', mode='yolo', model='gpt-5.4', effort='low',
            ) + ['%3', 'remote-sid', '', '', ''])), id='host-ct-remote'),
        ]
        with mock.patch.object(ds._term_state, '_STATE_CACHE', {}), \
                mock.patch.object(ds._term_state, '_term_batch_state', return_value=(local, {})), \
                mock.patch.object(ds._term_state._host, 'term_host_status_sessions', return_value=(remote, None)), \
                mock.patch.object(ds._term_state, '_read_order', return_value=[]):
            res = ds._term_state.term_status_read()
        by_id = {row['id']: row for row in res['sessions']}
        self.assertEqual(by_id['ct-local']['mode'], 'auto')
        self.assertEqual(by_id['ct-local']['model'], 'sonnet')
        self.assertEqual(by_id['ct-local']['effort'], 'high')
        self.assertNotIn('paneId', by_id['ct-local'])
        self.assertNotIn('agentSessionId', by_id['ct-local'])
        for key in ('mode', 'model', 'effort', 'paneId', 'agentSessionId'):
            self.assertNotIn(key, by_id['ct-blank'])
        self.assertEqual(by_id['host-ct-remote']['mode'], 'yolo')
        self.assertEqual(by_id['host-ct-remote']['model'], 'gpt-5.4')
        self.assertEqual(by_id['host-ct-remote']['effort'], 'low')

    def test_claude_background_counts_from_transcript(self):
        # Bug (#4980): Claude used Stop-hook @conveyor_background counts instead of len(tasks.running()).
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cl_path = root / 'claude-4980.jsonl'
            cl_path.write_text('', encoding='utf-8')

            def run(sid, path):
                opts = {
                    'session_name': sid, '@conveyor_kind': 'foreman', '@conveyor_repo': 'repo',
                    '@conveyor_cli': 'claude', '@conveyor_agent_session': sid,
                    '@conveyor_agent_transcript': str(path), 'pane_id': '%1', 'pane_dead': '0',
                    'pane_current_path': str(root), '@conveyor_background': '1798887435.995760:22',
                }
                line = re.sub(r'#\{([^}]+)\}', lambda m: opts.get(m[1], ''), ds.TERM_TMUX_LIST_FMT)
                bg = {}
                row = ds._term._term_parse_session_line(line, background=bg)
                self.assertEqual((bg[sid]['transcriptPath'], bg[sid]['cwd']), (str(path), str(root)))
                with mock.patch.object(
                    ds._term_chat_norm, '_resolve_transcript_target',
                    return_value=(str(path), [str(root)], sid),
                ):
                    ds._term_state.update_background([row], bg)
                return row

            self.assertNotIn('agentBackground', run('ct-4980-0', cl_path))
            recs = [
                {'type': 'assistant', 'uuid': 'a1', 'timestamp': '2027-01-01T10:00:00Z', 'message': {'content': [
                    {'type': 'tool_use', 'id': 'c1', 'name': 'Bash', 'input': {'command': 'sleep 10'}},
                    {'type': 'tool_use', 'id': 'c2', 'name': 'Agent', 'input': {'description': 'Worker'}},
                ]}},
                {'type': 'user', 'uuid': 'u1', 'timestamp': '2027-01-01T10:00:01Z', 'message': {'content': [
                    {'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'Task id: cmd-1'},
                    {'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'Async agent launched successfully. agentId: ag-1'},
                ]}},
            ]
            cl_path.write_text(''.join(json.dumps(r) + '\n' for r in recs), encoding='utf-8')
            self.assertEqual(run('ct-4980-2', cl_path)['agentBackground'], 2)
            recs.append({
                'type': 'user', 'uuid': 'u2', 'timestamp': '2027-01-01T10:00:10Z',
                'origin': {'kind': 'task-notification'},
                'message': {'content': '<task-notification><task-id>cmd-1</task-id><status>completed</status></task-notification>'},
            })
            cl_path.write_text(''.join(json.dumps(r) + '\n' for r in recs), encoding='utf-8')
            self.assertEqual(run('ct-4980-1', cl_path)['agentBackground'], 1)
            miss = run('ct-4980-miss', root / 'missing.jsonl')
            self.assertIn('Could not read background tasks for claude', miss['agentBackgroundError'])

    @unittest.skipUnless(shutil.which('tmux'), 'tmux not installed')
    def test_remote_claude_background_single_ssh_and_incremental_cache(self):
        # Bug (#4980 E1): remote Claude polls made an extra SSH request and reread the transcript from byte 0.
        import dashboard_server_term_chat_tasks as chat_tasks
        import dashboard_server_term_host as term_host

        with tempfile.TemporaryDirectory(prefix='ct4980-') as tmp:
            root = Path(tmp)
            sock = os.path.join(fixture_dir(self.addCleanup, 'ct4980.', 24), 'tmux.sock')
            proj = root / '.claude' / 'projects' / 'repo'
            proj.mkdir(parents=True)
            cl_path = proj / 's-4980.jsonl'
            init_line = json.dumps({'type': 'user', 'uuid': 'u0', 'timestamp': '2027-01-01T09:59:00Z',
                                    'message': {'content': 'hi'}}) + '\n'
            cl_path.write_text(init_line, encoding='utf-8')
            env = {k: v for k, v in os.environ.items()
                   if k not in ('TMUX', 'XDG_STATE_HOME', 'CLAUDE_CONFIG_DIR', 'CODEX_HOME', 'ANTIGRAVITY_APP_DATA_DIR')}
            env['HOME'] = str(root)
            subprocess.run([
                'tmux', '-S', sock, '-f', '/dev/null', 'new-session', '-d', '-s', 'ct-4980', 'cat',
                ';', 'set-option', '-t', '=ct-4980:', '@conveyor_kind', 'foreman',
                ';', 'set-option', '-t', '=ct-4980:', '@conveyor_repo', 'repo',
                ';', 'set-option', '-t', '=ct-4980:', '@conveyor_cli', 'claude',
                ';', 'set-option', '-t', '=ct-4980:', '@conveyor_agent_session', 's-4980',
                ';', 'set-option', '-t', '=ct-4980:', '@conveyor_agent_transcript', str(cl_path),
            ], env=env, check=True)
            self.addCleanup(subprocess.run, ['tmux', '-S', sock, 'kill-server'],
                            env=env, capture_output=True, check=False)

            bin_dir = root / 'bin'
            bin_dir.mkdir()
            ssh_log = root / 'ssh.log'
            ssh_stub = bin_dir / 'ssh'
            ssh_stub.write_text(
                '#!/bin/sh\nfor cmd; do :; done\nprintf "CALL\\n" >> "$SSH_LOG"\nexec sh -c "$cmd"\n',
                encoding='utf-8',
            )
            ssh_stub.chmod(0o755)
            offsets = []
            real_remote_script = ds._term_chat_norm.remote_script

            def spy_remote_script(**kwargs):
                opts = kwargs.get('opts') or {}
                if 'taskCache' in opts:
                    offsets.append(opts['taskCache']['host-ct-4980']['offset'])
                else:
                    offsets.append(0)
                return real_remote_script(**kwargs)

            def poll():
                ssh_log.write_text('', encoding='utf-8')
                rows = term_host.term_host_list_sessions(
                    'ops@box.example.com', 'box', sock, deadline=time.monotonic() + 5, observations={})
                calls = [line for line in ssh_log.read_text(encoding='utf-8').splitlines() if line]
                return rows[0], calls

            run_env = {**env, 'PATH': f'{bin_dir}:{env.get("PATH", "")}', 'SSH_LOG': str(ssh_log)}
            with mock.patch.dict(os.environ, run_env, clear=True), \
                    mock.patch.dict(chat_tasks._remote_task_cache, clear=True), \
                    mock.patch.dict(chat_tasks._remote_child_done, clear=True), \
                    mock.patch.object(ds._term_chat_norm, 'remote_script', side_effect=spy_remote_script):
                # Poll 1 (cold): 1 SSH call only, reads transcript once, caches state.
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertNotIn('agentBackground', row)
                self.assertNotIn('agentBackgroundError', row)
                self.assertEqual(offsets, [0])

                # Poll 2 (unchanged): 1 SSH call only, no remote_script(), no reread.
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertNotIn('agentBackground', row)
                self.assertEqual(len(offsets), 1)

                # Poll 3 (transcript grew with 2 running tasks): 1 SSH call only, resumes from offset.
                recs = [
                    {'type': 'assistant', 'uuid': 'a1', 'timestamp': '2027-01-01T10:00:00Z', 'message': {'content': [
                        {'type': 'tool_use', 'id': 'c1', 'name': 'Bash', 'input': {'command': 'sleep 10'}},
                        {'type': 'tool_use', 'id': 'c2', 'name': 'Agent', 'input': {'description': 'Worker'}},
                    ]}},
                    {'type': 'user', 'uuid': 'u1', 'timestamp': '2027-01-01T10:00:01Z', 'message': {'content': [
                        {'type': 'tool_result', 'tool_use_id': 'c1', 'content': 'Task id: cmd-1'},
                        {'type': 'tool_result', 'tool_use_id': 'c2', 'content': 'Async agent launched successfully. agentId: ag-1'},
                    ]}},
                ]
                grown = init_line + ''.join(json.dumps(r) + '\n' for r in recs)
                cl_path.write_text(grown, encoding='utf-8')
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertEqual(row.get('agentBackground'), 2, row)
                self.assertEqual(offsets[-1], len(init_line.encode('utf-8')))

                # Poll 4 (unchanged with 2 running): 1 SSH call only.
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertEqual(row.get('agentBackground'), 2, row)
                self.assertEqual(len(offsets), 2)

                # Poll 5 (one ended): 1 SSH call only, resumes from previous end, count drops to 1.
                end_line = json.dumps({
                    'type': 'user', 'uuid': 'u2', 'timestamp': '2027-01-01T10:00:10Z',
                    'origin': {'kind': 'task-notification'},
                    'message': {'content': '<task-notification><task-id>cmd-1</task-id><status>completed</status></task-notification>'},
                }) + '\n'
                cl_path.write_text(grown + end_line, encoding='utf-8')
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertEqual(row.get('agentBackground'), 1, row)
                self.assertEqual(offsets[-1], len(grown.encode('utf-8')))

                # Bug (#4980 E3): chmod 000 on a cached transcript must not serve the cached count.
                if os.geteuid() != 0:
                    cl_path.chmod(0)
                    try:
                        row, calls = poll()
                        self.assertEqual(len(calls), 1, calls)
                        self.assertNotIn('agentBackground', row)
                        self.assertIn('agentBackgroundError', row)
                        self.assertNotIn('host-ct-4980', chat_tasks._remote_task_cache)
                    finally:
                        cl_path.chmod(0o644)
                    # Re-warm cache before testing symlink replacement.
                    row, calls = poll()
                    self.assertEqual(len(calls), 1, calls)
                    self.assertEqual(row.get('agentBackground'), 1, row)

                # Restore cl_path before next check.
                real_target = root / 'outside.jsonl'
                real_target.write_text('', encoding='utf-8')
                cl_path.unlink()
                cl_path.symlink_to(real_target)
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertIn('agentBackgroundError', row)
                self.assertNotIn('host-ct-4980', chat_tasks._remote_task_cache)

                # Bug (#4980 E3): Antigravity data dir aged out of registry must fail the cached check.
                agy_dir = root / 'agy-old'
                agy_log = agy_dir / 'brain' / 's-agy' / '.system_generated' / 'logs' / 'transcript.jsonl'
                agy_log.parent.mkdir(parents=True)
                agy_log.write_text('', encoding='utf-8')
                agy_st = agy_log.stat()
                state_dir = root / '.local' / 'state' / 'conveyor'
                state_dir.mkdir(parents=True)
                reg_path = state_dir / 'agy-data-dirs.json'
                now_i = int(time.time())
                chk_script = chat_tasks.remote_bg_check_script(
                    [['host-agy', 'antigravity', str(agy_log), agy_st.st_dev, agy_st.st_ino, agy_st.st_size, agy_st.st_mtime_ns]],
                    ds._term_chat_norm,
                )
                reg_path.write_text(json.dumps({str(agy_dir): now_i - 60}), encoding='utf-8')
                res_ok = subprocess.run([sys.executable, '-IS', '-c', chk_script], env=run_env,
                                        capture_output=True, text=True, check=True)
                self.assertEqual(json.loads(res_ok.stdout), {'host-agy': 1})
                reg_path.write_text(json.dumps({str(agy_dir): now_i - 31 * 86400}), encoding='utf-8')
                res_old = subprocess.run([sys.executable, '-IS', '-c', chk_script], env=run_env,
                                         capture_output=True, text=True, check=True)
                self.assertEqual(json.loads(res_old.stdout), {'host-agy': 0})

                # Bug (#4980): remote_bg_check_script reuses _resolve_transcript_target for Claude and Codex roots.
                cx_dir = root / '.codex' / 'sessions' / '2027' / '01' / '01'
                cx_dir.mkdir(parents=True)
                cx_log = cx_dir / 'rollout-1.jsonl'
                cx_log.write_text('', encoding='utf-8')
                cx_st = cx_log.stat()
                cx_script = chat_tasks.remote_bg_check_script(
                    [['host-cx', 'codex', str(cx_log), cx_st.st_dev, cx_st.st_ino, cx_st.st_size, cx_st.st_mtime_ns]],
                    ds._term_chat_norm,
                )
                res_cx_ok = subprocess.run([sys.executable, '-IS', '-c', cx_script], env=run_env,
                                           capture_output=True, text=True, check=True)
                self.assertEqual(json.loads(res_cx_ok.stdout), {'host-cx': 1})
                res_cx_moved = subprocess.run([sys.executable, '-IS', '-c', cx_script],
                                              env={**run_env, 'CODEX_HOME': str(root / 'other-codex')},
                                              capture_output=True, text=True, check=True)
                self.assertEqual(json.loads(res_cx_moved.stdout), {'host-cx': 0})

                # Bug (#4980 E2): GET /api/terms batch path (deadline=None, batch=True) uses 1 SSH call.
                cl_path.unlink()
                cl_path.write_text(init_line, encoding='utf-8')
                ssh_log.write_text('', encoding='utf-8')
                rows_no_dl = term_host.term_host_list_sessions('ops@box.example.com', 'box', sock, batch=True)
                calls_no_dl = [line for line in ssh_log.read_text(encoding='utf-8').splitlines() if line]
                self.assertEqual(len(calls_no_dl), 1, calls_no_dl)
                self.assertNotIn('agentBackground', rows_no_dl[0])
                self.assertNotIn('agentBackgroundError', rows_no_dl[0])

                # Bug (#4980 E5): GET /api/terms batch path keeps a cached waiting permission prompt.
                waiting_obs = {'agentState': 'waiting', 'agentSource': 'pane', 'agentDetail': 'permission',
                               'agentUpdatedAt': ds.stamp(100)}
                with mock.patch.object(ds._term_state, '_term_previous_panes',
                                       side_effect=lambda panes: {k: waiting_obs for k in panes}):
                    rows_wait = term_host.term_host_list_sessions('ops@box.example.com', 'box', sock, batch=True)
                self.assertEqual((rows_wait[0].get('agentState'), rows_wait[0].get('agentDetail'),
                                  rows_wait[0].get('waitingSince')),
                                 ('waiting', 'permission', ds.stamp(100)))

                # Bug (#4980): remote_bg_command resolves Python outside PATH and keeps tmux rows without Python.
                import dashboard_server_term_browser as term_browser
                no_py_dir = root / 'no-py-bin'
                no_py_dir.mkdir()
                for tool in ('tmux', 'sh', 'head', 'cat'):
                    found = shutil.which(tool)
                    if found:
                        (no_py_dir / tool).symlink_to(found)
                with mock.patch.object(term_browser, '_PYTHON_CANDIDATES', ('python3', 'python', sys.executable)):
                    rows_ext_py = term_host.term_host_list_sessions('ops@box.example.com', 'box', sock, batch=True)
                self.assertEqual(rows_ext_py[0]['id'], 'host-ct-4980')
                self.assertNotIn('agentBackgroundError', rows_ext_py[0])
                with mock.patch.object(term_browser, '_PYTHON_CANDIDATES', ('missing-py-4980',)), \
                        mock.patch.dict(os.environ, {**run_env, 'PATH': f'{bin_dir}:{no_py_dir}'}, clear=True):
                    rows_no_py = term_host.term_host_list_sessions(
                        'ops@box.example.com', 'box', sock, deadline=time.monotonic() + 5, observations={})
                self.assertEqual(rows_no_py[0]['id'], 'host-ct-4980')

                # Bug (#4980): early tmux exit (no sessions) returns immediately without hanging on stdin.
                empty_sock = os.path.join(fixture_dir(self.addCleanup, 'ct4980e.', 24), 'tmux.sock')
                subprocess.run(['tmux', '-S', empty_sock, '-f', '/dev/null', 'new-session', '-d', '-s', 'tmp', 'cat',
                                ';', 'kill-session', '-t', '=tmp:'], env=env, check=True)
                self.addCleanup(subprocess.run, ['tmux', '-S', empty_sock, 'kill-server'],
                                env=env, capture_output=True, check=False)
                t0 = time.monotonic()
                empty_rows = term_host.term_host_list_sessions(
                    'ops@box.example.com', 'box', empty_sock, deadline=time.monotonic() + 5, observations={})
                self.assertEqual(empty_rows, [])
                self.assertLess(time.monotonic() - t0, 3.0)

                # Bug (#4980): bg_timeout keeps a valid background count after tmux consumes most of deadline.
                cl_path.write_text(grown, encoding='utf-8')
                chat_tasks._remote_task_cache.clear()
                mono_vals = iter([11.8, 11.8, 12.1])
                orig_mono = time.monotonic

                def fake_mono():
                    return next(mono_vals, orig_mono())

                def fake_read_lists(proc, mkr, _dl):
                    return ds._term_state._core._term_read_lists(proc, mkr, orig_mono() + 5, monotonic_fn=orig_mono)

                marker = 'm' * 32
                bg_box = {}
                on_bg, on_trailer, on_bg_error, apply_bg = ds._term_state.make_remote_bg_handler(
                    bg_box, 'ops@box.example.com')

                def parse_bg(rows, panes):
                    parsed, _ = term_host._term_host_rows(rows, 'ops@box.example.com', 'box', sock, panes, bg_box)
                    return parsed

                import shlex
                sessions_bt, _ = ds._term_state._core.term_batch_state(
                    12.0,
                    lambda args: [
                        'sh', '-c',
                        ds._term_state.remote_bg_command(
                            f'tmux -N -S {shlex.quote(sock)} {shlex.join(args)}', marker),
                    ],
                    parse_bg, lambda _run: [], prefix='host-', capture=False, marker=marker,
                    list_fmt=ds.TERM_TMUX_LIST_FMT, panes_fmt=ds._term.TERM_TMUX_PANES_STATE_FMT,
                    read_lists_fn=fake_read_lists, on_bg=on_bg, on_trailer=on_trailer,
                    on_bg_error=on_bg_error, bg_timeout=2.0, monotonic_fn=fake_mono,
                )
                self.assertIn('host-ct-4980', bg_box)
                apply_bg(sessions_bt)
                self.assertEqual(sessions_bt[0].get('agentBackground'), 2, sessions_bt)
                self.assertNotIn('agentBackgroundError', sessions_bt[0])

                # Restore cl_path as symlink check expectation wasn't needed after this point.
                real_target = root / 'outside.jsonl'
                real_target.write_text('', encoding='utf-8')
                cl_path.unlink()
                cl_path.symlink_to(real_target)
                row, calls = poll()
                self.assertEqual(len(calls), 1, calls)
                self.assertIn('agentBackgroundError', row)
                self.assertNotIn('host-ct-4980', chat_tasks._remote_task_cache)

            # Bug (#4980 E4): term_ssh_tmux_argv supports omitting exec without duplicating socket/tmux logic.
            warm_no_exec = term_host.term_ssh_tmux_argv('ops@box.example.com', sock, ['-u', 'list-sessions'],
                                                        poll=True, use_exec=False)
            self.assertIn(f'"$t" -N -S {sock} -u list-sessions', warm_no_exec[-1])
            self.assertNotIn('exec "$t"', warm_no_exec[-1])
            with self.assertRaises(ValueError):
                term_host.term_ssh_tmux_argv('ops@box.example.com', '../bad', ['list-sessions'], use_exec=False)

            # Invalid taskCache shapes fail closed.
            with self.assertRaisesRegex(ValueError, 'invalid taskCache option'):
                chat_tasks.background_counts(ds._term_chat_norm, {}, [], task_cache_in={'s': 'bad'})
            bad_reply = subprocess.CompletedProcess(['ssh'], 0, json.dumps({
                'counts': {'host-ct-4980': 0}, 'childDone': {},
                'taskCache': {'host-ct-4980': {
                    'source': 'claude', 'path': str(cl_path), 'real': str(cl_path),
                    'dev': 1, 'ino': 1, 'size': 0, 'mtimeNs': 0, 'offset': 0,
                    'unchanged': True, 'hasPendingChild': False,
                }},
            }), '')
            with mock.patch.dict(chat_tasks._remote_task_cache, clear=True), \
                    mock.patch.object(term_host, '_term_run_isolated_ssh', return_value=bad_reply):
                bad_rows = [{'id': 'host-ct-4980'}]
                ds._term_state.update_background(bad_rows, {'host-ct-4980': {
                    'kind': 'foreman', 'repo': 'repo', 'cli': 'claude', 'agentSessionId': 's-4980',
                }}, 'ops@box.example.com')
                self.assertIn('invalid remote background task counts', bad_rows[0]['agentBackgroundError'])

            # Bug (#4980 E6): untimed Codex calls and completions round-trip through Tasks.from_state / cache reply.
            cx_root = root / '.codex' / 'sessions' / '2027' / '01' / '02'
            cx_root.mkdir(parents=True, exist_ok=True)
            cx_file = cx_root / 'rollout-1-cx-e6.jsonl'
            cx_file.write_text(
                json.dumps({'type': 'response_item', 'payload': {
                    'type': 'function_call', 'call_id': 'xc1', 'name': 'shell_command', 'arguments': '{}'}}) + '\n',
                encoding='utf-8',
            )
            untimed_tasks = chat_tasks.Tasks()
            untimed_tasks.codex({'type': 'response_item', 'payload': {
                'type': 'function_call', 'call_id': 'xc1', 'name': 'shell_command', 'arguments': '{}'}}, None)
            untimed_tasks.start('tid-1', 'xc0', None, kind='run')
            untimed_tasks.end('tid-1', 'ok', None)
            restored = chat_tasks.Tasks.from_state(untimed_tasks.dump_state())
            self.assertIsNotNone(restored)
            self.assertEqual(restored.calls['xc1'], ('shell_command', '', None))
            self.assertIsNone(restored.ends['tid-1'])
            st = cx_file.stat()
            cx_reply = json.dumps({
                'counts': {'host-cx': 0, 'host-cl': 2}, 'childDone': {},
                'taskCache': {'host-cx': {
                    'source': 'codex', 'path': str(cx_file), 'real': str(cx_file),
                    'dev': st.st_dev, 'ino': st.st_ino, 'size': st.st_size, 'mtimeNs': st.st_mtime_ns,
                    'offset': st.st_size, 'unchanged': False, 'hasPendingChild': False,
                    'state': untimed_tasks.dump_state(),
                }},
            })
            bg_e6 = {'host-cx': {'cli': 'codex', 'agentSessionId': 'cx-e6', 'transcriptPath': str(cx_file)},
                     'host-cl': {'cli': 'claude', 'agentSessionId': 'cl-e6'}}
            mkeys = {sid: chat_tasks.task_cache_key(m['cli'], m) for sid, m in bg_e6.items()}
            with mock.patch.dict(chat_tasks._remote_task_cache, clear=True):
                got_counts = ds._term_state._parse_remote_bg_reply(
                    cx_reply, bg_e6, 'ops@box.example.com', mkeys, {}, chat_tasks)
            self.assertEqual(got_counts, {'host-cx': 0, 'host-cl': 2})


if __name__ == '__main__':
    unittest.main()
