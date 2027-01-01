# SPDX-License-Identifier: Apache-2.0
"""POST /control's tests-trim action (dashboard_server_teststrim.py), the Tests page's Trim Tests view, through
dashboard_server.py's handler in this process (dashboard_handlers.py): the command each shape runs, and that a refused
request runs nothing. What the commands do is in conveyor/tests/trimtests.test.sh."""
import json
import shlex
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, PW, act, calls, fresh_control

RUN = f'CONVEYOR_MAIN={HM} tests trim '
ID = '0123456789ab'
CASE = "a 'quoted' $(touch x) <img src=x onerror=alert(1)>"
CHOICES = {'groups': [{'name': 'Loop', 'files': [{'file': 't/a.test.sh', 'id': ID, 'sec': 9, 'picks': {CASE: 'keep'}}]}]}


class TestsTrim(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, args, jar=None):
        fresh_control()
        self.out = dh.ctl(act('tests-trim', *args), self.ct if jar is None else jar)
        return self.out.status, calls()

    def test_each_button_runs_its_command(self):
        # Bug it catches: a button refused as no action (400), or a case name that the host's shell reads as a command.
        text = json.dumps(CHOICES, separators=(',', ':'))
        for args in (('scan', 't/a.test.sh', 't/b.test.mjs'), ('stop',), ('save', text), ('cards', text), ('back', ID, 't/a.test.sh', CASE)):
            with self.subTest(args=args[0]):
                self.assertEqual(self.ctl(args), (200, RUN + ' '.join(args)), f'answered {self.out!r}')

    def test_the_command_is_quoted(self):
        # Bug it catches: a case name left bare in the shell's text, where $(...) runs.
        import dashboard_server_teststrim as trim
        self.assertEqual(shlex.split(trim.tests_trim_script(['back', ID, 't/a.test.sh', CASE], 'conv')),
                         ['conv', 'tests', 'trim', 'back', ID, 't/a.test.sh', CASE])

    def test_other_shapes_run_nothing(self):
        # Bug it catches: a path that leaves the checkout or reads as a flag, a file twice (two calls paid), or text that is no
        # JSON reaching the host.
        for args in ((), ('scan',), ('scan', '../a.test.sh'), ('scan', '-a'), ('scan', 't/a.test.sh', 't/a.test.sh'), ('stop', 'x'), ('save', '{'),
                     ('cards', '[]'), ('cards', '{"groups":[],"x":1}'), ('back', 'x', 't/a.test.sh', 'one'), ('back', ID, 't/a.test.sh', 'a\nb'), ('run',)):
            with self.subTest(args=args):
                self.assertEqual(self.ctl(args), (400, ''), f'answered {self.out!r}')

    def test_a_member_starts_nothing(self):
        # Bug it catches: a member who spends the Tests model's calls or makes cards that remove tests.
        self.assertIsNone(dh.cli_add('quinn', PW))
        member = dh.login(trust=True, label='member', user='quinn')[1]
        for args in (('scan', 't/a.test.sh'), ('stop',), ('cards', json.dumps(CHOICES))):
            with self.subTest(args=args[0]):
                self.assertEqual(self.ctl(args, member), (403, ''), f'answered {self.out!r}')


if __name__ == '__main__':
    unittest.main()
