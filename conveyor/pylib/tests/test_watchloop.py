# SPDX-License-Identifier: Apache-2.0
"""watchloop (the loopNow of `conveyor.sh watch`'s lag and loop lines): what loop.json says now, which the reader lays
over a kept snapshot's counts. Bug it catches: the reader kept a timed-out rebuild's old health.loop and building as
live, so the pane's rebuilding note spun after the card ended; a count of an odd shape must read as null, never as a
build. Run by conveyor/unit/unit.sh when pylib/watchloop.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import os
import tempfile
import unittest

from pylib import watchloop


def now(loop, building, waiting):
    return {'loop': loop, 'building': building, 'waitingCount': waiting}


class LoopNow(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = tmp.name

    def loop_json(self, text):
        with open(os.path.join(self.state, 'loop.json'), 'w') as f:
            f.write(text)

    def test_loop_json_s_counts_as_loopNow_and_odd_ones_as_null(self):
        for text, runs, want in [('{"pid": 1, "building": 2, "waiting": 1}', True, now(True, 2, 1)),
                                 ('{"pid": 1, "building": 0, "waiting": 0}', True, now(True, 0, 0)),
                                 ('{"pid": 1, "building": "2", "waiting": -1}', True, now(True, None, None)),
                                 ('{"pid": 1, "building": true, "waiting": 1.5}', True, now(True, None, None)),
                                 ('{"pid": 1}', True, now(True, None, None)),
                                 ('[1, 2]', True, now(True, None, None)),
                                 ('{not json', True, None),  # cannot be read: no loopNow, never a guess
                                 ('{"pid": 1, "building": 3}', False, now(False, None, None)),  # no loop: no counts
                                 ('{"pid": 1, "building": 3}', None, None)]:  # its running unknown
            with self.subTest(text=text, runs=runs):
                self.loop_json(text)
                self.assertEqual(watchloop.loop_now(self.state, runs), want, f'loop.json {text}, runs {runs}')

    def test_no_loop_json_with_the_loop_running_is_counts_of_null(self):
        self.assertEqual(watchloop.loop_now(self.state, True), now(True, None, None), 'no loop.json in an empty state folder')

    def test_a_loop_line_goes_only_on_a_change_since_the_last_loop_or_lag_line(self):
        lines = watchloop.LoopLines(self.state)
        self.loop_json('{"pid": 1, "building": 1, "waiting": 0}')
        self.assertEqual(lines.lag(True), {'loopNow': now(True, 1, 0)}, 'the lag line')
        self.assertIsNone(lines.changed(True), 'a loop line after a lag line that said the same')
        self.loop_json('{"pid": 1, "building": 0, "waiting": 0}')
        self.assertEqual(lines.changed(True), now(True, 0, 0), 'the card ended: no loop line')
        self.assertIsNone(lines.changed(True), 'a second loop line with no change')
        self.loop_json('{not json')
        self.assertEqual((lines.lag(True), lines.changed(True)), ({}, None), 'loop.json it cannot read gave a loopNow')
        self.loop_json('{"pid": 1, "building": 0, "waiting": 0}')
        self.assertEqual(lines.changed(True), now(True, 0, 0), 'after a lag line with none, the counts did not go again')


if __name__ == '__main__':
    unittest.main()
