# SPDX-License-Identifier: Apache-2.0
"""POST /control's tests-reset action (dashboard_server_testsreset.py), the Tests page's Suite reset view, through
dashboard_server.py's handler in this process (dashboard_handlers.py): [report] runs `conveyor.sh tests reset report
--board`, [plan, <plan json>] runs `tests reset save <plan json>` (the engine's writer of the plan file; its own case,
t_testsresetboard in conveyor/tests/testsreset.test.sh, shows the file written) then the report again, and [apply, --plan,
<blob id>] runs `tests reset apply --plan <blob id>`. Each case checks the commands the host would run (the conveyor.sh stub records each call), the
plan file the stub's save leaves in main's checkout, apply's whole answer, and that a refused request runs nothing."""
import json
import os
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, PW, F, act, calls, fresh_control

PLAN = {'spine': ['t/a.test.sh'], 'keep': ['t/b.test.sh', 't/helpers/h.sh'], 'remove': ['t/old.test.mjs', 't/c.test.py'],
        'undecided': ['t/new.test.sh']}
SAVE = f'CONVEYOR_MAIN={HM} tests reset save '
BLOB = '0123456789abcdef0123456789abcdef01234567'  # the report's committedId: the plan the view reviewed


class TestsReset(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, body, jar=None):
        self.out = dh.ctl(body, self.ct if jar is None else jar)
        return self.out.status

    def test_report_save_and_apply_run_their_commands(self):
        # Bug it catches: the view's open, Save plan or the second press of Review and apply refused as no action (400),
        # sent to another command, Save plan's four lists changed or cut on the way to the engine's writer of the plan
        # file, the report not built again after a save (the view would show the plan as it was), or apply sent with
        # --no-replay or --large, which skip the engine's guards, or without the reviewed plan's id (the apply would make
        # the branch of whatever plan main holds by then).
        fresh_control()
        self.assertEqual((self.ctl(act('tests-reset', 'report')), calls()), (200, f'CONVEYOR_MAIN={HM} tests reset report --board'),
                         f'tests_reset_report: POST /control tests-reset report answered {self.out!r}')
        fresh_control()
        plan_file = os.path.join(HM, '.conveyor', 'tests-reset.plan.json')
        if os.path.exists(plan_file):
            os.remove(plan_file)
        self.assertEqual(self.ctl(act('tests-reset', 'plan', json.dumps(PLAN))), 200, f'tests_reset_plan: answered {self.out!r}')
        save, again = (calls().split('\n') + [''])[:2]
        self.assertTrue(save.startswith(SAVE), f'tests_reset_plan: the host ran {calls()!r}, not {SAVE}<plan>')
        self.assertEqual(json.loads(save[len(SAVE):]), PLAN, f'tests_reset_plan: the plan saved is {save!r}')
        self.assertEqual(again, f'CONVEYOR_MAIN={HM} tests reset report --board', f'tests_reset_plan: after the save the host ran {calls()!r}')
        # Bug it catches: Save plan run outside main's checkout, or its plan cut as one argument, so no plan file is
        # left where `tests reset plan` writes it (the stub engine's save writes its argument there, as the engine does).
        with open(plan_file) as fh:
            self.assertEqual(json.load(fh), PLAN, f'tests_reset_plan: the plan file at {plan_file} is not the plan saved')
        fresh_control()
        self.assertEqual((self.ctl(act('tests-reset', 'apply', '--plan', BLOB)), calls()), (200, f'CONVEYOR_MAIN={HM} tests reset apply --plan {BLOB}'),
                         f'tests_reset_apply: POST /control tests-reset apply answered {self.out!r}')
        # Bug it catches: the apply's answer cut to its last line (the rule line), so the view could not show the
        # branch, the files removed or the lines that still name a removed file.
        for line in ('made the branch tests-reset: 2 test file(s) removed', 'Lines of the branch that still name a removed file (1)',
                     'README.md:3: see t/old.test.mjs'):
            self.assertIn(line, self.out.text, f'tests_reset_apply: the answer {self.out.text!r} lacks {line!r}')

    def test_engine_refusal_is_the_answer(self):
        # Bug it catches: apply's refusal (here: no replay for the plan) lost, or answered as done, so the view would
        # show a branch that was never made.
        why = 'tests reset apply: there is no .conveyor/tests-reset.replay.json: run tests reset replay first, or give --no-replay; nothing changed'
        fresh_control()
        dh.write(os.path.join(F, 'conveyor-refuse'), why)
        self.assertEqual(self.ctl(act('tests-reset', 'apply', '--plan', BLOB)), 409, f'tests_reset_refused: POST /control tests-reset apply answered {self.out!r}')
        self.assertIn(why, self.out.text, f'tests_reset_refused: the answer {self.out!r} does not give the reason')

    def test_other_shapes_run_nothing(self):
        # Bug it catches: a body the Board never sends reaching the host: no word, another word, apply with a flag that
        # skips a guard, apply with no plan id or one that is no blob id, a plan with a list missing, another key, a path
        # twice or in two lists, a path that leaves the checkout or reads as a flag, a list that is no list, or text that
        # is no JSON.
        def plan(**k):
            return json.dumps({**PLAN, **k})
        bad = [(), ('replay',), ('report', '--board'), ('apply', '--no-replay'), ('apply', '--large'), ('apply',),
               ('apply', '--plan'), ('apply', '--plan', 'HEAD'), ('apply', '--plan', BLOB + ';x'), ('apply', '--plan', BLOB, '--large'), ('plan',),
               ('plan', json.dumps({k: v for k, v in PLAN.items() if k != 'undecided'})), ('plan', plan(extra=[])),
               ('plan', plan(keep=['t/a.test.sh'])), ('plan', plan(undecided=['t/new.test.sh', 't/new.test.sh'])),
               ('plan', plan(remove=['../x.test.sh'])), ('plan', plan(remove=['-x.test.sh'])), ('plan', plan(spine='t/a.test.sh')),
               ('plan', 'not json'), ('plan', json.dumps(PLAN), 'more')]
        for args in bad:
            with self.subTest(args=args):
                fresh_control()
                self.assertEqual((self.ctl(act('tests-reset', *args)), calls()), (400, ''), f'tests_reset_refused_shape: POST /control tests-reset {args} answered {self.out!r}')

    def test_member_saves_and_applies_nothing(self):
        # Bug it catches: a member who writes the plan or makes the branch that removes test files; the view's open
        # (report, which reads) stays theirs.
        self.assertIsNone(dh.cli_add('quinn', PW), 'tests_reset_member: quinn could not be added')
        member = dh.login(trust=True, label='member', user='quinn')[1]
        for args in (('plan', json.dumps(PLAN)), ('apply', '--plan', BLOB)):
            with self.subTest(args=args):
                fresh_control()
                self.assertEqual((self.ctl(act('tests-reset', *args), member), calls()), (403, ''), f'tests_reset_member: POST /control tests-reset {args[0]} answered {self.out!r}')
                self.assertIn('only an admin', self.out.text)
        fresh_control()
        self.assertEqual(self.ctl(act('tests-reset', 'report'), member), 200, f'tests_reset_member: report answered {self.out!r}')


if __name__ == '__main__':
    unittest.main()
