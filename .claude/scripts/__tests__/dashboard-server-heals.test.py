# SPDX-License-Identifier: Apache-2.0
"""POST /control's heals action (dashboard_server_control.py) for the Self-heals tab's Queue again on a row of Moved up
to harm: `heals harm --again <id>` runs `conveyor.sh heals harm --again <id>` (healsharmagain(), lib/healsharmagain.sh),
through dashboard_server.py's handler in this process (dashboard_handlers.py). Each case checks the command the host
would run (the conveyor.sh stub records it), and that a refused request runs nothing. A Self-heals row of the Rules
tab's Models & AI (heals <step> <model> [<effort>] | default) runs `conveyor.sh control heals`."""
import math
import os
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, F, act, calls, fresh_control

ID = 'h671e9b63eaad'  # an entry of the self-heals list, as healsadd() names one


class HealsHarmAgain(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def ctl(self, body):
        self.out = dh.ctl(body, self.ct)
        return self.out.status

    def ran(self):
        return dh.read(os.path.join(F, 'conveyor-argv')).split('\0')[:-1]

    def test_again_reaches_its_command(self):
        # Bug it catches: Queue again's `heals harm --again <id>` refused as no entry id (--again is none), so the row's
        # button could never queue its card; heals harm of ids still runs as before.
        for body, want in ((act('heals', 'harm', '--again', ID), ['heals', 'harm', '--again', ID]),
                           (act('heals', 'harm', ID), ['heals', 'harm', ID])):
            with self.subTest(body=body):
                fresh_control()
                self.assertEqual((self.ctl(body), self.ran(), calls().split(' ', 1)[0]), (200, want, f'CONVEYOR_MAIN={HM}'),
                                 f'heals_harm_again_accepted: POST /control {body} answered {self.out!r}')

    def test_again_other_shapes_run_nothing(self):
        # One id alone: none, two, a bad id, or --again given twice or after the id is refused (400), and nothing runs.
        for args in (('harm', '--again'), ('harm', '--again', ID, 'h0123456789ab'), ('harm', '--again', 'h-1;id'),
                     ('harm', '--again', '--again', ID), ('harm', ID, '--again')):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls()), (400, ''), f'heals_harm_again_refused: POST /control {body} answered {self.out!r}')

    def test_step_model_runs_control_heals(self):
        # Bug it catches: a Self-heals row of the Rules tab (heals <step> <model> [<effort>] | default) runs
        # `conveyor.sh heals batch ...` or is refused, so the step's model never changes; other shapes run nothing.
        for args in (('check.first', 'gpt-5.5-mini', 'high'), ('fix.second', 'default')):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls().split('\n')[0].split(' ', 1)[1]), (200, ' '.join(('control', 'heals') + args)),
                                 f'heals_step_model: POST /control {body} answered {self.out!r}')
        for args in (('check.third', 'm'), ('fix.judge', 'default', 'high'), ('fix.judge', 'm', 'loud'), ('fix.judge',)):
            with self.subTest(args=args):
                fresh_control()
                body = act('heals', *args)
                self.assertEqual((self.ctl(body), calls()), (400, ''), f'heals_step_model_refused: POST /control {body} answered {self.out!r}')


class _Feed:
    """The live feed as part() reads it: data.js as it is now."""
    def __init__(self, data):
        self.data = data

    def look(self):
        pass

    def wait(self, _version, _timeout):
        return 1, self.data, None, None, None


class PartAgain(unittest.TestCase):
    def test_part_says_when_its_snapshot_began_and_when_it_answered(self):
        # Bug it catches (issue 3139): the batch sheet whose filing got no answer read GET /part?tab=heals with no time
        # on it, so a list from before the filing's marks read as "Nothing was filed"; the sheet judges only a snapshot
        # the collector began at or after the Board's X-Answered-At.
        dh.fresh()
        jar = dh.login(trust=True, label='part-test')[1]
        data = {'updatedAt': '2026-12-08T00:00:00Z', 'panels': {}}
        parts = {'declined': {'error': None, 'data': {'heals': []}}}
        with mock.patch.object(dh.ds, 'FEED', [_Feed(data)]), mock.patch.object(dh.ds, 'part_of', lambda p, r, t: parts):
            before = math.floor(time.time())
            r = dh.get('/part?repo=sample&tab=heals', jar)
            after = math.ceil(time.time())
        self.assertEqual((r.status, r.json()), (200, {'panels': parts, 'updatedAt': '2026-12-08T00:00:00Z'}), f'GET /part?repo=sample&tab=heals answered {r!r}')
        at = int(r.headers.get('X-Answered-At') or 0)
        self.assertTrue(before <= at <= after, f'GET /part?repo=sample&tab=heals: X-Answered-At {at} not in [{before}, {after}]')


if __name__ == '__main__':
    unittest.main()
