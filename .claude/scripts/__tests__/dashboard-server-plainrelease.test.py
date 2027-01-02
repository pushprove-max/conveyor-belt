# SPDX-License-Identifier: Apache-2.0
"""POST /control's release --plain (Order first's release, parts/rules-produce.js) and hold --released (its Undo's
hold), through dashboard_server.py's handler in this process (dashboard_handlers.py): the answer is the host's whole
output, the engine's line that names the issues it released or held and then the record, not the last line alone. The conveyor.sh stub prints a record for each
control call. A shape POST /control refuses is answered with the action and arguments it refused. Also merge-pr (the
Board's Merge): a merge made with a failed follow-up (`pr merge` exit 3) is answered as done, with both lines."""
import json
import os
import select
import signal
import subprocess
import sys
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, act, calls, fresh_control


class PlainRelease(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_owner_actions_inherited_the_board_launchers_foreman_marks(self):
        conv = os.path.join(HM, 'conveyor', 'conveyor.sh')
        self.addCleanup(dh.write, conv, dh.read(conv), 0o755)
        # stub: refuse every invocation carrying the Board launcher's session marks.
        dh.write(conv, 'test -z "$CONVEYOR_FOREMAN$CLAUDE_CODE_SESSION_ID$CONVEYOR_LANE"\n', 0o755)
        env = dict(os.environ, CONVEYOR_FOREMAN='1', CLAUDE_CODE_SESSION_ID='session', CONVEYOR_LANE='research')
        for action, args in [('release', ['5']), ('now', ['5']), ('unlabel', ['5', 'held']),
                             ('retry', ['5']), ('comment-retry', ['5', 'Try again']),
                             ('heals', ['batch', 'engine', '--queue'])]:
            script = dh.ds.control_script(action, args, HM, None, HM)
            run = subprocess.run(['bash', '-c', script], env=env, capture_output=True, text=True, check=False)
            with self.subTest(action=action):
                self.assertEqual(run.returncode, 0, f'{action}: {run.stderr}')

    def test_now_selection_reaches_only_its_remote_record_once(self):
        fresh_control()
        remote = os.path.join(HM, 'remote only')
        dh.host_file([{'repo': 'sample', 'main': HM, 'ledger': dh.L},
                      {'repo': 'other', 'main': remote, 'ledger': dh.L + '.other'}])
        card = 'c20261201T000001-t-0'
        for ids in [[], ['7', '7'], ['7', '8;'], [card + '1'], list(map(str, range(1, 52)))]:
            self.assertEqual(dh.ctl(act('now', '--batch', *ids), self.ct).status, 400, ids)
        body = dict(act('now', '--batch', '7', card), repo='other')
        reply = dh.ctl(body, self.ct)
        self.assertEqual(reply.status, 200, reply)
        self.assertEqual(calls(), f'CONVEYOR_MAIN={remote} control now --batch 7 {card}')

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

    def test_benefit_undo_accepts_issues_and_rejects_bad_args(self):
        # Bug it catches: POST /control refused release --benefit, release --undo or now --undo, dropped the saved line
        # for release/now, or accepted card ids or bad times for them.
        fresh_control()
        out = dh.ctl(act('release', '--benefit', '5', '6'), self.ct)
        self.assertEqual((out.status, out.text, calls()),
                         (200, '{"mode":"run"}\n{"mode":"run"}', f'CONVEYOR_MAIN={HM} control release --benefit 5 6\nCONVEYOR_MAIN={HM} control'),
                         f'release_benefit_ok: {out!r}')
        for bad_args in (['--benefit'], ['--benefit', 'c20261201T000000-p-0']):
            fresh_control()
            out = dh.ctl(act('release', *bad_args), self.ct)
            self.assertEqual((out.status, calls()), (400, ''), f'release_benefit_bad({bad_args}): {out!r}')
        fresh_control()
        out = dh.ctl(act('release', '5'), self.ct)
        self.assertEqual((out.status, out.text), (200, '{"mode":"run"}'), f'release_plain_issue_json_only: {out!r}')
        fresh_control()
        out = dh.ctl(act('unpin', '--was', '["5"]', '5'), self.ct)
        self.assertEqual((out.status, calls()), (200, f'CONVEYOR_MAIN={HM} control unpin --was ["5"] 5\nCONVEYOR_MAIN={HM} control'), f'unpin_was_ok: {out!r}')
        fresh_control()
        out = dh.ctl(act('unpin', '--was', '[5]', '5'), self.ct)
        self.assertEqual((out.status, calls()), (400, ''), f'unpin_was_bad: {out!r}')
        fresh_control()
        out = dh.ctl(act('now', '5'), self.ct)
        self.assertEqual((out.status, out.text), (200, '{"mode":"run"}\n{"mode":"run"}'), f'now_whole_ok: {out!r}')
        for action in ('release', 'now'):
            fresh_control()
            out = dh.ctl(act(action, '--undo', '2026-12-01T00:00:00Z', '5', '6'), self.ct)
            self.assertEqual((out.status, out.text, calls()),
                             (200, '{"mode":"run"}', f'CONVEYOR_MAIN={HM} control {action} --undo 2026-12-01T00:00:00Z 5 6\nCONVEYOR_MAIN={HM} control'),
                             f'{action}_undo_ok: {out!r}')
            for bad_args in (['--undo', 'bad', '5'], ['--undo', '2026-12-01T00:00:00Z'], ['--undo', '2026-12-01T00:00:00Z', 'c20261201T000000-p-0']):
                fresh_control()
                out = dh.ctl(act(action, *bad_args), self.ct)
                self.assertEqual((out.status, calls()), (400, ''), f'{action}_undo_bad({bad_args}): {out!r}')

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

    def wait_for_merge(self, timeout):
        # Startup can outlast the short watchdog under load. Wait for stdout without consuming
        # the merge line, then time the real communicate and its subsequent pipe drain.
        communicate = subprocess.Popen.communicate
        self.merge_started = None

        def after_ready(proc, *args, **kwargs):
            if self.merge_started is None and kwargs.get('timeout') == timeout:
                ready, _, _ = select.select([proc.stdout], [], [], 10)
                self.assertTrue(ready, 'child did not report the merge before the watchdog started')
                self.merge_started = time.monotonic()
            return communicate(proc, *args, **kwargs)

        return mock.patch.object(subprocess.Popen, 'communicate', after_ready)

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
        with mock.patch.object(dh.ds, 'control_timeout', return_value=0.2), self.wait_for_merge(0.2):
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

    def test_deploy_again_is_sent_and_a_malformed_one_refused(self):
        # Bug it catches: Run it again of a failed deployment test was refused as no release-run action; or a retry with no
        # version, or with a flag of the suite (which the other forms take off before the check), reached the host.
        fresh_control()
        out = dh.ctl(act('release-run', 'deploy', 'again', '1.2.3'), self.ct)
        self.assertEqual((out.status, calls()), (200, f'CONVEYOR_MAIN={HM} release-run deploy again 1.2.3'), f'deploy_again_sent: {out!r}')
        for args in (['deploy'], ['deploy', '1.2.3'], ['deploy', 'again'], ['deploy', 'again', '1.2'], ['deploy', 'again', '1.2.3; id'],
                     ['deploy', 'now', '1.2.3'], ['again', '1.2.3'], ['deploy', 'again', '1.2.3', '1.2.4'],
                     ['deploy', 'again', '1.2.3', '--serial'], ['deploy', 'again', '1.2.3', '--machine', 'local']):
            with self.subTest(args=args):
                fresh_control()
                out = dh.ctl(act('release-run', *args), self.ct)
                self.assertEqual((out.status, calls()), (400, ''), f'deploy_again_malformed: release-run {args} answered {out!r}')

    def test_the_fix_card_of_a_deployment_test_names_its_release_run(self):
        # Bug it catches: the server refused the release run that File a fix card names, or sent a malformed one to the host.
        fresh_control()
        run = 'release-1.2.3-4242-20261230T100000Z'
        out = dh.ctl(act('release-run', 'fixcards', '1.2.3', 'deploy', run), self.ct)
        self.assertEqual((out.status, calls()), (200, f'CONVEYOR_MAIN={HM} release-run fixcards 1.2.3 deploy {run}'), f'deploy_fixcard_sent: {out!r}')
        for args in (['fixcards', '1.2.3', 'deploy'], ['fixcards', '1.2.3', 'deploy', '1002'], ['fixcards', '1.2.3', 'suite', run],
                     ['fixcards', '1.2', 'deploy', run], ['fixcards', '1.2.3', 'deploy', run + '; id'], ['fixcards', '1.2.3', 'deploy', run, '--serial']):
            with self.subTest(args=args):
                fresh_control()
                out = dh.ctl(act('release-run', *args), self.ct)
                self.assertEqual((out.status, calls()), (400, ''), f'deploy_fixcard_malformed: release-run {args} answered {out!r}')

    def test_run_script_timeout_does_not_block_on_escaped_child_pipes(self):
        # Bug it catches (self-heals h33ace5c12547): run_script() called unbounded p.communicate() after killpg(),
        # blocking until a grandchild in its own process group (like GNU timeout) closed stdout/stderr.
        # watchdog: exercises real run_script() timeout when a separate-pgrp grandchild holds stdout/stderr open.
        pidfile = os.path.join(dh.F, 'escaped-child.pid')
        child = (
            'import os, sys, time; '
            'r, w = os.pipe(); '
            'pid = os.fork(); '
            '(os.close(r), os.setpgrp(), os.write(w, b"1"), os.close(w), time.sleep(5), os._exit(0)) if pid == 0 else None; '
            'os.close(w); os.read(r, 1); os.close(r); '
            'open(sys.argv[1], "w").write(str(pid)); '
            'print("conveyor: pull request #5 is merged into origin/main", flush=True); '
            'time.sleep(5)'
        )
        try:
            with self.wait_for_merge(0.3), self.assertRaises(subprocess.TimeoutExpired) as ctx:
                dh.ds.run_script([sys.executable, '-c', child, pidfile], 0.3)
            elapsed = time.monotonic() - self.merge_started
            exc = ctx.exception
            self.assertLess(elapsed, 2.0, f'run_script blocked {elapsed:.2f}s waiting on escaped child pipes')
            self.assertEqual(exc.timeout, 0.3, f'run_script lost caller timeout: {exc.timeout!r}')
            self.assertIsInstance(exc.stdout, str, f'run_script stdout not str: {type(exc.stdout)}')
            self.assertIn('conveyor: pull request #5 is merged into origin/main', exc.stdout,
                          f'run_script dropped pre-stall stdout: {exc.stdout!r}')
            self.assertEqual(exc.stderr, '', f'run_script empty stderr not str: {exc.stderr!r}')
        finally:
            try:
                os.kill(int(dh.read(pidfile)), signal.SIGKILL)
            except (OSError, ValueError):
                pass
            try:
                os.remove(pidfile)
            except OSError:
                pass


if __name__ == '__main__':
    unittest.main()
