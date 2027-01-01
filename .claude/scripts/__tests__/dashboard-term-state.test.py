# SPDX-License-Identifier: Apache-2.0
"""Terminal activity rules with fixed tmux and observation times."""
import contextlib
import io
import subprocess
import unittest
from unittest import mock

from dashboard_handlers import ds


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


if __name__ == '__main__':
    unittest.main()
