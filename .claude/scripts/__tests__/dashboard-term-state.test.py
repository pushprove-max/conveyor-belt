# SPDX-License-Identifier: Apache-2.0
"""Terminal activity rules with fixed tmux and observation times."""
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
        self.assertEqual(len(ds.TERM_TMUX_LIST_FMT.split('\t')), 29)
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
