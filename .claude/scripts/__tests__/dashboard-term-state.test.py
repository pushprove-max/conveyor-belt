# SPDX-License-Identifier: Apache-2.0
"""Terminal activity rules with fixed tmux and observation times."""
import unittest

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


if __name__ == '__main__':
    unittest.main()
