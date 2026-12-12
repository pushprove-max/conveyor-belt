# SPDX-License-Identifier: Apache-2.0
"""POST /control with setup: true, the Rules tab's Setup box (setup_rules() and SETUP_SAME, dashboard_server_base.py),
and POST /control record, the read a Rules Undo makes before it writes, through dashboard_server.py's handler in this
process (dashboard_handlers.py). The case checks the commands the host would run (the conveyor.sh stub records each
call)."""
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, act, calls, fresh_control


class Setup(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_copied_guard5h_and_its_undo_reach_control(self):
        # The host refused both Setup and Undo even though a plain guard-5h save worked.
        self.assertEqual(dh.ds.setup_rules('guard-5h', ['80']), ['guard5h'])
        self.assertEqual(dh.ctl({**act('guard-5h', '80'), 'setup': True}, self.ct).status, 200)
        undo = {**act('guard-5h', 'off'), 'undoes': [['guard-5h', ['80']]]}
        self.assertEqual(dh.ctl(undo, self.ct).status, 200)

    def test_fix_session_is_a_setup_rule(self):
        # Bug it catches: the Setup box's Fix session step (parts/rules-setup.js) sends fix-session with setup: true,
        # and the host refused it (400, "the setup does not send fix-session"), as SETUP_SAME did not name it.
        for v in ('resume', 'fresh'):
            with self.subTest(value=v):
                fresh_control()
                out = dh.ctl({**act('fix-session', v), 'setup': True}, self.ct)
                self.assertEqual(out.status, 200, f'POST /control fix-session {v} with setup answered {out!r}')
                self.assertIn(f'control fix-session {v}', calls(), f'POST /control fix-session {v} with setup ran: {calls()!r}')

    def test_build_prompt_is_a_setup_rule(self):
        # Bug it catches: the Setup box asks Build prompt (its row is in the Rules tab's Reviews part), and a click
        # there sends build-prompt with setup: true; the host refused it (400, "the setup does not send build-prompt"),
        # as SETUP_SAME did not name it.
        for v in ('full', 'lean'):
            with self.subTest(value=v):
                fresh_control()
                out = dh.ctl({**act('build-prompt', v), 'setup': True}, self.ct)
                self.assertEqual(out.status, 200, f'POST /control build-prompt {v} with setup answered {out!r}')
                self.assertIn(f'control build-prompt {v}', calls(), f'POST /control build-prompt {v} with setup ran: {calls()!r}')

    def test_healbatch_is_its_own_setup_row(self):
        # Bug it catches: setup_rules() booked `rules healbatch=on` (Auto-file self-heals batches) as the row Never
        # build, as SETUP_NAMED did not name it, so the Setup box marked the wrong row as set.
        self.assertEqual(dh.ds.setup_rules('rules', ['healbatch=on']), ['healbatch'])

    def test_batchsize_takes_1_to_20_alone(self):
        # Bug it catches: the host refused the row Batch card size's `rules batchsize=5` (400), or booked it as the
        # row Never build, or passed a size `control rules` refuses (0, 21, x, or on as an area rule's word).
        fresh_control()
        out = dh.ctl({**act('rules', 'batchsize=5'), 'setup': True}, self.ct)
        self.assertEqual(out.status, 200, f'POST /control rules batchsize=5 with setup answered {out!r}')
        self.assertIn('control rules batchsize=5', calls(), f'POST /control rules batchsize=5 with setup ran: {calls()!r}')
        self.assertEqual(dh.ds.setup_rules('rules', ['batchsize=5']), ['batchsize'])
        for v in ('0', '21', 'x', 'on', '05'):
            with self.subTest(value=v):
                fresh_control()
                out = dh.ctl(act('rules', f'batchsize={v}'), self.ct)
                self.assertEqual((out.status, calls()), (400, ''), f'POST /control rules batchsize={v} answered {out!r}, ran {calls()!r}')

    def test_record_only_reads(self):
        # Bug it catches: a Rules Undo wrote its value over a newer save from another tab, as the Board could not read
        # the record again first (undoRun, panels/rules.js). record runs `control` alone, which changes nothing; with
        # args or setup: true it is refused before any command runs.
        fresh_control()
        out = dh.ctl(act('record'), self.ct)
        self.assertEqual((out.status, calls()), (200, f'CONVEYOR_MAIN={HM} control'), f'POST /control record answered {out!r}')
        for body in (act('record', 'pause'), {**act('record'), 'setup': True}):
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((dh.ctl(body, self.ct).status, calls()), (400, ''), f'POST /control {body} ran: {calls()!r}')

    def test_build_prompt_setup_refuses_another_word(self):
        # Bug it catches: a setup send of build-prompt with a value `control build-prompt` does not take reaching the
        # engine (its usage error after a run) in place of the host's 400 with no command run: the host's value check
        # (dashboard_server_control.py) must refuse it before the setup's rule check (SETUP_SAME) lets it through.
        for args in (['bare'], [], ['full', 'lean']):
            with self.subTest(args=args):
                fresh_control()
                out = dh.ctl({**act('build-prompt', *args), 'setup': True}, self.ct)
                self.assertEqual(out.status, 400, f'POST /control build-prompt {args} with setup answered {out!r}')
                self.assertNotIn('build-prompt', calls(), f'POST /control build-prompt {args} with setup ran: {calls()!r}')


if __name__ == '__main__':
    unittest.main()
