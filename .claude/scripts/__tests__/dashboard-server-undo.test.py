# SPDX-License-Identifier: Apache-2.0
"""POST /control with undoes, a Rules Undo of a setting (undoes_ok() and undoes_script(), dashboard_server_base.py), and
the record read, through dashboard_server.py's handler in this process (dashboard_handlers.py). The cases check the
commands the host would run (the conveyor.sh stub records each call, and its CONVEYOR_UNDOES)."""
import json
import os
import unittest

import dashboard_handlers as dh
from dashboard_handlers import RULINGS, F, act, calls, fresh_control


class Undo(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_prices_of_a_pack_are_taken(self):
        # Bug it catches: the server refused Use the machine's price or its Undo, or took an Undo whose entry is no object.
        from dashboard_server_control import _settings_ok
        entry = '{"input":7,"output":9,"cacheRead":1}'
        for args, ok in ((['machine', 'm-1', 'from', entry], True), (['pack', 'm-1', entry], True), (['pack', 'm-1', '7'], False), (['pack', 'm-1'], False)):
            self.assertIs(bool(_settings_ok('prices', args)), ok, args)

    def test_undoes_reaches_the_engine(self):
        # Bug it catches: a Rules Undo wrote its value over a newer save from another tab (45 to 14 days, Undo, 60 saved
        # elsewhere, Undo again sent 14 over the 60). The change it undoes goes to the engine's write as CONVEYOR_UNDOES,
        # which makes it again under the lock of that write (undokept(), lib/control.sh); its refusal (exit 3) answers 412.
        # The split limits, in the pack, go the same way. So do Auto-pick models by card group (pick-models), whose Undo
        # the host took with no undoes and so wrote the old Reviewer list over a newer one. So do `heals` step settings
        # (#3923 D5), including CLI-explicit and default steps.
        for body, argv in (({**act('rules', 'healsdays=14'), 'undoes': [['rules', ['healsdays=45']]]}, 'control rules healsdays=14'),
                           ({**act('split-limits', 'files=6'), 'undoes': [['split-limits', ['files=8']]]}, 'split-limits files=6'),
                           # All five limits in one save: the Board server refused partFiles, and any save of five.
                           ({**act('split-limits', 'doneWhen=5', 'files=6', 'areas=3', 'chars=4000', 'partFiles=4'), 'undoes': [['split-limits', ['partFiles=default']]]},
                            'split-limits doneWhen=5 files=6 areas=3 chars=4000 partFiles=4'),
                           ({**act('pick-models', 'reviewer', 'clear'), 'undoes': [['pick-models', ['reviewer', 'gpt-6-sol']]]}, 'pick models reviewer clear'),
                           ({**act('heals', 'check.second', 'default'),
                             'undoes': [['heals', ['check.second', 'opencode', 'openrouter/deepseek/deepseek-v4.1-flash-1017', 'high']]]},
                            'control heals check.second default'),
                           ({**act('heals', 'check.second', 'antigravity', 'gemini-2.5-pro', 'low'),
                             'undoes': [['heals', ['check.second', 'default']]]},
                            'control heals check.second antigravity gemini-2.5-pro low')):
            with self.subTest(body=body):
                fresh_control()
                out = dh.ctl(body, self.ct)
                self.assertEqual(out.status, 200, f'POST /control {body} answered {out!r}')
                want = f'{json.dumps(body["undoes"])} {argv}'
                self.assertEqual(dh.lines(os.path.join(F, 'undoes-calls'))[0], want, f'POST /control {body}')
                fresh_control()
                dh.write(os.path.join(F, 'undoes-moved'), 'rules.healsdays is 60 now, not 45')
                out = dh.ctl(body, self.ct)
                self.assertEqual(out.status, 412, f'POST /control {body} over a newer save answered {out!r}')

    def test_undoes_of_another_shape_is_refused(self):
        # Bug it catches (#3923 D5): undoes the engine does not check (on an action that is no setting, including
        # non-step heals batch/docs/harm/drop/fixed/keep, with setup: true, or with a step the route would refuse)
        # reaching the host, so the Undo would write unchecked or fail late.
        hid, docs = 'h671e9b63eaad', 'd0123456789ab'
        body = {**act('rules', 'healsdays=14'), 'undoes': [['rules', ['healsdays=45']]]}
        heals_undo = [['heals', ['check.first', 'default']]]
        for bad in ({**act('hold', '5'), 'undoes': [['rules', ['healsdays=45']]]}, {**body, 'setup': True}, {**body, 'undoes': []},
                    {**body, 'undoes': [['hold', ['5']]]}, {**body, 'undoes': [['rules', 'healsdays=45']]}, {**body, 'undoes': [['rules']]},
                    {**body, 'undoes': [['cap', ['x;y']]]}, {**body, 'undoes': {'rules': 1}},
                    {**act('heals', 'batch', 'area:board', hid), 'undoes': heals_undo},
                    {**act('heals', 'docs', 'area:docs', docs), 'undoes': heals_undo},
                    {**act('heals', 'harm', hid), 'undoes': heals_undo},
                    {**act('heals', 'drop', hid), 'undoes': heals_undo},
                    {**act('heals', 'fixed', hid), 'undoes': heals_undo},
                    {**act('heals', 'keep', docs), 'undoes': heals_undo},
                    {**body, 'undoes': [['heals', ['batch', 'area:board', hid]]]},
                    {**body, 'undoes': [['heals', ['harm', hid]]]},
                    {**body, 'undoes': [['heals', ['check.third', 'default']]]},
                    {**body, 'undoes': [['heals', ['check.first']]]},
                    {**body, 'undoes': [['heals', []]]},
                    {**body, 'undoes': [['heals', 'check.first']]},
                    {**body, 'undoes': [['heals', ['check.first', 'opencode', 'default']]]},
                    {**body, 'undoes': [['heals', ['check.first', 'opencode', 'm', 'loud']]]},
                    {**body, 'undoes': [['heals', ['check.first', 'opencode', 'm', 'high', 'extra']]]}):
            with self.subTest(body=bad):
                fresh_control()
                self.assertEqual((dh.ctl(bad, self.ct).status, calls()), (400, ''), f'POST /control {bad} ran: {calls()!r}')

    def test_lower_cap_undo_is_one_step(self):
        # Bug it catches (self-heals list): the Undo of a lower cap went as a lanes step and a cap step, and a save made
        # since that the host refused one for left the other saved. It is now one step, `cap <n> keep edit <lanes> from
        # <lanes>`, which the engine saves whole or not at all: the server must pass that shape on, and refuse it with a
        # lanes list that is not one.
        cap = ['3', 'keep', 'edit', '[null,null,["test"]]', 'from', '[[],[]]']
        fresh_control()
        out = dh.ctl({**act('cap', *cap), 'undoes': [['cap', ['2']]]}, self.ct)
        self.assertEqual((out.status, dh.lines(os.path.join(F, 'undoes-calls'))[0]), (200, f'[["cap", ["2"]]] control cap {" ".join(cap)}'),
                         f'POST /control cap {cap} answered {out!r}')
        for bad in (cap[:4] + ['from', '[null]'], cap[:3] + ['[]'] + cap[4:], cap[:2] + ['lanes'] + cap[3:]):
            with self.subTest(args=bad):
                fresh_control()
                self.assertEqual((dh.ctl(act('cap', *bad), self.ct).status, calls()), (400, ''), f'POST /control cap {bad} ran: {calls()!r}')

    def test_record_read_logs_no_ruling(self):
        # Bug it catches: a read of the record (record), which changes nothing, wrote a "Board control: record" ruling
        # row with the whole record as its answer.
        fresh_control()
        dh.write(RULINGS, '')
        out = dh.ctl(act('record'), self.ct)
        self.assertEqual((out.status, dh.read(RULINGS)), (200, ''), f'POST /control record answered {out!r}')


if __name__ == '__main__':
    unittest.main()
