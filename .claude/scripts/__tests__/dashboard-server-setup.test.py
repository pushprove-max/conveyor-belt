# SPDX-License-Identifier: Apache-2.0
"""POST /control with setup: true, the Rules tab's Setup box (setup_rules() and SETUP_SAME, dashboard_server_base.py),
and POST /control record, the read a Rules Undo makes before it writes, through dashboard_server.py's handler in this
process (dashboard_handlers.py). The case checks the commands the host would run (the conveyor.sh stub records each
call)."""
import json
import os
import shlex
import subprocess
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, ROOT, F, act, calls, fresh_control, read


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

    def test_every_default_rule_maps_away_from_never_and_area_maps_to_never(self):
        # Bug it catches (#3918): setup_rule_row() took any rule missing from the hand-kept SETUP_NAMED set (such as
        # quiet, blockrun and p2followups) for an area label and returned 'never', so setupkept() refused the save
        # whenever Never build was already confirmed.
        defaults_path = os.path.join(ROOT, 'conveyor', 'lib', 'control-defaults.json')
        with open(defaults_path, encoding='utf-8') as f:
            rules = json.load(f)['rules']
        with open(os.path.join(ROOT, '.conveyor', 'project.json'), encoding='utf-8') as f:
            prefix = json.load(f)['labels']['areaPrefix']
        for key in rules:
            if key == 'never':
                continue
            with self.subTest(key=key):
                row = dh.ds.setup_rules('rules', [f'{key}=on'])
                self.assertNotEqual(row, ['never'], f'rule {key} mapped to never')
        self.assertEqual(dh.ds.setup_rules('rules', [f'{prefix}engine=off']), ['never'])
        self.assertEqual(dh.ds.setup_rules('rules', ['P0=on', 'P3=off', 'followups=on']), ['build'])
        self.assertEqual(dh.ds.setup_rules('rules', ['pushbatchwhen=2', 'pushbatchtests=all']), ['pushbatch'])
        self.assertEqual(dh.ds.setup_rules('rules', ['mutwhen=test', 'mutmin=80']), ['mutation'])
        self.assertEqual(dh.ds.setup_rules('rules', ['reviewsmax=5', 'reviewsmin=2', 'minorstop=on']),
                         ['reviewsmax', 'reviewsmin', 'minorstop'])

    def test_quiet_off_setup_sends_quiet_setup_key(self):
        # Bug it catches (#3918): saving Quiet hours at Off in the Setup box passed CONVEYOR_SETUP_KEYS=["never"]
        # instead of ["quiet"], causing the engine to refuse the change as already set.
        fresh_control()
        out = dh.ctl({**act('rules', 'quiet=off'), 'setup': True}, self.ct)
        self.assertEqual(out.status, 200, f'POST /control rules quiet=off with setup answered {out!r}')
        self.assertIn('control rules quiet=off', calls(), f'POST /control rules quiet=off with setup ran: {calls()!r}')
        ssh_script = shlex.split(read(os.path.join(F, 'ssh-calls')))[-1]
        self.assertTrue(ssh_script.startswith('export CONVEYOR_SETUP_KEYS=\'["quiet"]\'; '),
                        f'expected quiet setup key in {ssh_script!r}')

    def test_unreadable_defaults_refuses_setup_rules(self):
        # Bug it catches (#3918): guessing a row (such as 'never') when control-defaults.json cannot be read or has
        # a bad shape instead of refusing the setup action with that reason and running no command.
        with tempfile.TemporaryDirectory() as tmp:
            bad_cases = {
                'missing': None,
                'invalid-json': '{not json',
                'top-list': '[]',
                'missing-rules': '{}',
                'rules-list': '{"rules": []}',
                'rules-empty': '{"rules": {}}',
                'empty-key': '{"rules": {"": true}}',
            }
            for name, content in bad_cases.items():
                with self.subTest(case=name):
                    path = os.path.join(tmp, f'{name}.json')
                    if content is not None:
                        with open(path, 'w', encoding='utf-8') as f:
                            f.write(content)
                    fresh_control()
                    with mock.patch.object(dh.ds, 'CONTROL_DEFAULTS', path):
                        out = dh.ctl({**act('rules', 'quiet=off'), 'setup': True}, self.ct)
                        self.assertEqual(out.status, 503, f'{name}: answered {out!r}')
                        self.assertIn(path, out.body.decode(), f'{name}: reply omitted path: {out.body!r}')
                        self.assertEqual(calls(), '', f'{name}: ran {calls()!r}')
                        # Grouped keys must also refuse rather than bypass the defaults read.
                        grouped = dh.ctl({**act('rules', 'P0=on'), 'setup': True}, self.ct)
                        self.assertEqual(grouped.status, 503, f'{name} grouped: answered {grouped!r}')
                        self.assertEqual(calls(), '', f'{name} grouped: ran {calls()!r}')

    def test_restart_files_tracks_control_defaults(self):
        # Bug it catches (#3918, E1): setup_rule_names() caches control-defaults.json for the server's lifetime, so
        # omitting it from RESTART_FILES leaves a running server treating a newly added rule as 'never' after update.
        svc = os.path.join(ROOT, '.claude', 'scripts', 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'sourcing dashboard_service.sh failed: {res.stderr!r}')
        tracked = set(res.stdout.splitlines())
        self.assertIn('conveyor/lib/control-defaults.json', tracked)


if __name__ == '__main__':
    unittest.main()
