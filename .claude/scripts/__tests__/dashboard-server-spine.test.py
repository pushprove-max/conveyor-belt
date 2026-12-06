# SPDX-License-Identifier: Apache-2.0
"""POST /control's spine action (dashboard_server_spine.py), the Rules tab's Card Spine Save, through
dashboard_server.py's handler in this process (dashboard_handlers.py): `spine add <file>... remove <file>...` runs
the one call `conveyor.sh tests spine add <file>... remove <file>... --commit no`. Each case checks the commands the host
would run (the conveyor.sh stub records each call), and that a refused shape runs nothing."""
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, act, calls, fresh_control

A, B, C = 'conveyor/tests/a.test.sh', 'conveyor/tests/b.test.sh', '.claude/scripts/__tests__/c.test.mjs'


class Spine(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, body):
        self.out = dh.ctl(body, self.ct)
        return self.out.status

    def test_save_runs_one_tests_spine_call(self):
        # Bug it catches: a Save refused as no action (400), sent to another command, split into two calls (a refusal of
        # the second would leave the first written), or run with no --commit answer (the command then only asks its question).
        cases = (
            (act('spine', 'add', A, C, 'remove', B), [f'tests spine add {A} {C} remove {B} --commit no']),
            (act('spine', 'add', A), [f'tests spine add {A} --commit no']),
            (act('spine', 'remove', A, B), [f'tests spine remove {A} {B} --commit no']))
        for body, want in cases:
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), calls().split('\n')), (200, [f'CONVEYOR_MAIN={HM} {x}' for x in want]),
                                 f'spine_accepted: POST /control {body} answered {self.out!r}')

    def test_other_shapes_run_nothing(self):
        # Bug it catches: a body the Board never sends reaching the host: no file, a part with no file, remove before
        # add, a part twice, a file twice, a path that leaves the checkout or reads as a flag, or another word.
        bad = [(), ('add',), ('remove',), ('add', A, 'remove'), ('remove', A, 'add', B), ('add', A, 'add', B), ('add', A, A),
               ('add', A, 'remove', A), ('add', '-x'), ('add', '../a.test.sh'), ('add', 'a/../b.test.sh'), ('add', '/etc/passwd'),
               ('clear',), ('show', A)]
        for args in bad:
            with self.subTest(args=args):
                fresh_control()
                self.assertEqual((self.ctl(act('spine', *args)), calls()), (400, ''), f'spine_refused: POST /control spine {args} answered {self.out!r}')


if __name__ == '__main__':
    unittest.main()
