# SPDX-License-Identifier: Apache-2.0
"""POST /control's release --plain (Order first's release, parts/rules-produce.js) and hold --released (its Undo's
hold), through dashboard_server.py's handler in this process (dashboard_handlers.py): the answer is the host's whole
output, the engine's line that names the issues it released or held and then the record, not the last line alone. The conveyor.sh stub prints a record for each
control call. A shape POST /control refuses is answered with the action and arguments it refused. Also merge-pr (the
Board's Merge): a merge made with a failed follow-up (`pr merge` exit 3) is answered as done, with both lines."""
import json
import os
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, act, calls, fresh_control


class PlainRelease(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_answer_keeps_the_engine_line(self):
        # Bug it catches: the answer was cut to its last line, the record, so the Board could not read which issues the
        # host released, and Undo of Order first held again an issue another tab had queued meanwhile.
        fresh_control()
        out = dh.ctl(act('release', '--plain', '5', '6'), self.ct)
        self.assertEqual((out.status, out.text, calls()),
                         (200, '{"mode":"run"}\n{"mode":"run"}', f'CONVEYOR_MAIN={HM} control release --plain 5 6\nCONVEYOR_MAIN={HM} control'),
                         f'plain_release_answer_whole: POST /control release --plain 5 6 answered {out!r}, calls {calls()!r}')

    def test_released_hold_is_sent_and_answered_whole(self):
        # Bug it catches: Undo of Order first's hold --released <time> (the hold the host makes only of issues no other
        # tab held or queued again since) was refused as no hold of issue numbers, or answered with the record alone,
        # so the Board could not say which issues stayed queued. A time of any other shape is still refused.
        fresh_control()
        out = dh.ctl(act('hold', '--released', '2026-01-01T00:00:00Z', '5', '6'), self.ct)
        self.assertEqual((out.status, out.text, calls()),
                         (200, '{"mode":"run"}\n{"mode":"run"}', f'CONVEYOR_MAIN={HM} control hold --released 2026-01-01T00:00:00Z 5 6\nCONVEYOR_MAIN={HM} control'),
                         f'released_hold_answer_whole: POST /control hold --released 2026-01-01T00:00:00Z 5 6 answered {out!r}, calls {calls()!r}')
        fresh_control()
        out = dh.ctl(act('hold', '--released', 'soon', '5'), self.ct)
        self.assertEqual((out.status, calls()), (400, ''), f'released_hold_bad_time: POST /control hold --released soon 5 answered {out!r}, calls {calls()!r}')

    def test_refusal_names_what_it_refused(self):
        # Bug it catches: a shape control_ok refuses was answered with a bare 400, so the Board could not say which
        # action or value was refused (an hour of 24 for the survey).
        fresh_control()
        out = dh.ctl(act('test-settings', 'survey-hour', '24'), self.ct)
        self.assertEqual((out.status, calls()), (400, ''), f'refusal_named: POST /control test-settings survey-hour 24 answered {out!r}, calls {calls()!r}')
        self.assertIn('test-settings', out.text, f'refusal_named: POST /control test-settings survey-hour 24 answered {out!r}')
        self.assertIn('["survey-hour", "24"]', out.text, f'refusal_named: POST /control test-settings survey-hour 24 answered {out!r}')

    def test_merge_made_with_a_failed_follow_up_is_done(self):
        # Bug it catches: `pr merge` exits 3 when GitHub merged the pull request but main or an issue was not brought in
        # line after it; the server answered 409, so the Board kept Merge, and a second click sent another merge-pr.
        # The answer is 200 with the merged line and what failed after it. A refusal (exit 2) stays a 409.
        fresh_control()
        dh.write(dh.os.path.join(dh.F, 'pr-after'), 'main here was not brought to origin/main after the merge: offline')
        out = dh.ctl(act('merge-pr', '5'), self.ct)
        said = ('conveyor: pull request #5 is merged into origin/main\n'
                'conveyor: main here was not brought to origin/main after the merge: offline')
        self.assertEqual((out.status, out.text), (200, said),
                         f'merge_follow_up_failed: POST /control merge-pr 5 answered {out!r}, calls {calls()!r}')
        fresh_control()
        dh.write(dh.os.path.join(dh.F, 'conveyor-refuse'), 'no pull request is open; nothing merged')
        out = dh.ctl(act('merge-pr', '5'), self.ct)
        self.assertEqual(out.status, 409, f'merge_refused: POST /control merge-pr 5 answered {out!r}, calls {calls()!r}')

    def test_merge_pr_timeout_outlasts_push_fetch_and_reports_post_merge_stall_as_done(self):
        # Bug it catches (self-heals h3a626121eb4a, h0c90c2790911): merge-pr had no CONTROL_TIMEOUT entry (100 s total),
        # far below default pushTimeout (900 s) for prfetch(), and a timeout after GitHub merged still returned 504 so
        # the Board kept Merge available instead of treating the merge as done.
        with open(os.path.join(dh.ROOT, 'conveyor', 'schema', 'pack.schema.json'), encoding='utf-8') as f:
            push_timeout = json.load(f)['properties']['tunables']['properties']['pushTimeout']['default']
        self.assertGreaterEqual(dh.ds.CONTROL_TIMEOUT.get('merge-pr', 0), push_timeout + 90,
                                'CONTROL_TIMEOUT["merge-pr"] must outlast default pushTimeout + kill-after + gh merge')
        # watchdog: exercises real run_script() SIGKILL + pipe drain on a stalled post-merge fetch (0.2 s limit).
        fresh_control()
        dh.write(os.path.join(dh.F, 'pr-stall'), '1')
        with mock.patch.object(dh.ds, 'control_timeout', return_value=0.2):
            out = dh.ctl(act('merge-pr', '5'), self.ct)
        self.assertEqual(out.status, 200, f'post_merge_stall: POST /control merge-pr 5 answered {out!r}')
        self.assertIn('conveyor: pull request #5 is merged into origin/main', out.text, f'post_merge_stall: {out!r}')
        self.assertIn('did not finish', out.text, f'post_merge_stall: {out!r}')
        # A stall before GitHub merges still returns 504 so Merge stays available.
        fresh_control()
        dh.write(os.path.join(dh.F, 'pr-stall-before'), '1')
        with mock.patch.object(dh.ds, 'control_timeout', return_value=0.2):
            out = dh.ctl(act('merge-pr', '5'), self.ct)
        self.assertEqual(out.status, 504, f'pre_merge_stall: POST /control merge-pr 5 answered {out!r}')

    def test_release_skip_sets_board_wait_bound(self):
        # Bug it catches (self-heals he52cc4a0b527): release-run skip now waits until completion by default, so the
        # Board must pass CONVEYOR_RELSKIP_WAIT=30 to stay inside control_timeout('release-run').
        script = dh.ds.control_script('release-run', ['skip', '1.2.3'], '/eng', 'alice', '/main')
        self.assertIn('CONVEYOR_RELSKIP_WAIT=30 ', script, f'release-run skip script lacked wait bound: {script!r}')
        self.assertIn('release-run skip 1.2.3', script, f'release-run skip script wrong: {script!r}')


if __name__ == '__main__':
    unittest.main()
