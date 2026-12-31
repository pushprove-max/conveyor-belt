# SPDX-License-Identifier: Apache-2.0
"""Focused tests for Codex guard actions and Codex guards inside atomic account-policy CAS updates."""
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import dashboard_handlers as dh
import dashboard_server_accounts as accts
import dashboard_server_accounts_validate as aval
from dashboard_handlers import ds


class CodexAccountPolicyTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        accts.reset_state()
        self.admin = dh.login(trust=True, label='acct-policy-admin')[1]
        out = dh.post('/users', {'action': 'add', 'user': 'member1', 'role': 'member', 'as': dh.as_of(self.admin)}, jar=self.admin)
        self.assertEqual(out.status, 200)
        tok = json.loads(out.body)['link'].split('#', 1)[1]
        self.assertEqual(dh.post('/setup', {'token': tok, 'password': 'member one battery horse'}).status, 200)
        r_m, self.member = dh.login(user='member1', password='member one battery horse')
        self.assertEqual(r_m.status, 200)

    def tearDown(self):
        accts.reset_state()

    def test_codex_guards_require_admin_and_validate_in_account_policy(self):
        # Bug caught: non-admin member could mutate codex-guard or codex-guard-5h, or account-policy rejected Codex guards.
        pol_ok = json.dumps({
            'expected': {'codexGuard': None, 'codexGuard5h': None},
            'set': {'codexGuard': 95, 'codexGuard5h': 80},
        })
        for act, args in (
            ('codex-guard', ['95']),
            ('codex-guard-5h', ['80']),
            ('account-policy', [pol_ok]),
        ):
            with self.subTest(action=act):
                r = dh.ctl(dh.act(act, *args), self.member)
                self.assertEqual(r.status, 403, f'member changed {act}: {r.status} {r.body!r}')
        self.assertTrue(aval.account_control_ok('account-policy', [pol_ok]))
        self.assertFalse(aval.account_control_ok('account-policy', [json.dumps({'expected': {}, 'set': {'codexGuard': 0}})]))
        self.assertFalse(aval.account_control_ok('account-policy', [json.dumps({'expected': {}, 'set': {'codexGuard5h': True}})]))
        cp = subprocess.CompletedProcess([], 3, '', 'conveyor: account-policy is stale (codexGuard changed); nothing changed\n')
        with mock.patch.object(ds, 'run_script', return_value=cp):
            r = dh.ctl(dh.act('account-policy', pol_ok), self.admin)
        self.assertEqual(r.status, 412)

    def test_routes_account_policy_and_rollover_projection_jq_parity(self):
        # Bug caught: routes.account_policy() failing to apply codexGuard/codexGuard5h atomically or mutating on stale CAS,
        # or rowsview/metrics/track diverging from jq/rows.jq, jq/metrics.jq, and jq/track.jq on account/attemptAccounts/attemptReasons.
        repo_root = os.path.abspath(os.path.join(HERE, '..', '..', '..'))
        conveyor_dir = os.path.join(repo_root, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        from pylib import rowsview
        from pylib.control import routes as ctrl_routes
        from pylib.snapshot import metrics as snap_metrics
        from pylib.snapshot import track as snap_track

        c = {'mode': 'run', 'guard': 98, 'guard5h': None, 'codexGuard': None, 'codexGuard5h': None}
        payload = json.dumps({
            'expected': {'codexGuard': None, 'codexGuard5h': None},
            'set': {'codexGuard': 95, 'codexGuard5h': 80},
        })
        ctrl_routes.account_policy(c, 'account-policy', [payload], {})
        self.assertEqual(c['codexGuard'], 95)
        self.assertEqual(c['codexGuard5h'], 80)

        stale_before = dict(c)
        with self.assertRaises(ctrl_routes.Refused) as ctx:
            ctrl_routes.account_policy(c, 'account-policy', [payload], {})
        self.assertEqual(ctx.exception.code, 3)
        self.assertEqual(c, stale_before, 'stale account-policy must not partially mutate control record')

        pt = '2026-12-31T00:00:00Z'
        raw_step = {
            'step': 'build',
            'time': '2026-12-31T00:02:00Z',
            'sec': 120,
            'result': 'ok',
            'model': 'claude-opus-5-6',
            'effort': 'medium',
            'tokens': {'claude': 180, 'codex': 0},
            'route': 'subscription',
            'account': 'third',
            'attemptAccounts': [None, 'second', 'third'],
            'attemptReasons': ['Weekly limit hit', 'Sign in needed'],
        }
        sl = rowsview.stepline(raw_step, pt)
        self.assertEqual(sl['account'], 'third')
        self.assertEqual(sl['attemptAccounts'], [None, 'second', 'third'])
        self.assertEqual(sl['attemptReasons'], ['Weekly limit hit', 'Sign in needed'])

        sp = rowsview.spentline({'time': raw_step['time'], 'spent': raw_step}, pt)
        self.assertEqual(sp['account'], 'third')
        self.assertEqual(sp['attemptAccounts'], [None, 'second', 'third'])
        self.assertEqual(sp['attemptReasons'], ['Weekly limit hit', 'Sign in needed'])

        step_for_metrics = {**sl, 'usd': 1.42}
        tl = snap_metrics.timeline(step_for_metrics)
        self.assertEqual(tl['account'], 'third')
        self.assertEqual(tl['attemptAccounts'], [None, 'second', 'third'])
        self.assertEqual(tl['attemptReasons'], ['Weekly limit hit', 'Sign in needed'])

        lm = snap_track.lmodel({'step': 'build', 'time': raw_step['time'], 'cli': 'claude'}, step_for_metrics)
        self.assertEqual(lm['account'], 'third')
        self.assertEqual(lm['attemptAccounts'], [None, 'second', 'third'])
        self.assertEqual(lm['attemptReasons'], ['Weekly limit hit', 'Sign in needed'])
        self.assertEqual(lm['route'], 'subscription')

        jq_dir = os.path.join(conveyor_dir, 'jq')
        def run_jq_lib(jq_file, expr, inp, extra_args=()):
            with open(os.path.join(jq_dir, jq_file), encoding='utf-8') as fh:
                lib = fh.read()
            cp = subprocess.run(
                ['jq', '-c', *extra_args, f'{lib}\n{expr}'],
                input=json.dumps(inp),
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(cp.returncode, 0, f'{jq_file} failed: {cp.stderr}')
            return json.loads(cp.stdout)

        rows_in = [
            {'card': 'c1', 'issue': 1, 'step': 'picked', 'time': pt, 'result': 'ok', 'tokens': {'claude': 0, 'codex': 0}},
            {'card': 'c1', 'issue': 1, **raw_step},
            {'card': 'c1', 'issue': 1, 'step': 'blocked', 'time': raw_step['time'], 'result': 'fail', 'reason': 'stopped', 'tokens': {'claude': 0, 'codex': 0}, 'spent': raw_step},
        ]
        cp_rows = subprocess.run(
            ['jq', '-c', '--argjson', 'max', '3', '--arg', 'nodeps', 'nodeps', '--arg', 'yes', 'yes', '--arg', 'lintyes', 'lintyes',
             '--arg', 'shut', 'shut', '--arg', 'ownshut', 'ownshut', '--arg', 'engshut', 'engshut',
             '-f', os.path.join(jq_dir, 'rows.jq')],
            input=json.dumps(rows_in),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(cp_rows.returncode, 0, f'rows.jq failed: {cp_rows.stderr}')
        jq_steps = json.loads(cp_rows.stdout)[0]['steps']
        for got, want in ((jq_steps[0], sl), (jq_steps[1], sp)):
            self.assertEqual(got['account'], want['account'])
            self.assertEqual(got['attemptAccounts'], want['attemptAccounts'])
            self.assertEqual(got['attemptReasons'], want['attemptReasons'])

        card_in = {
            'card': 'c1', 'issue': 1, 'step': 'landed', 'startedAt': pt, 'usd': 1.42,
            'steps': [step_for_metrics], 'x': {'log': [], 'endAt': raw_step['time'], 'depth': 0, 'followups': []},
        }
        jq_tl = run_jq_lib('metrics.jq', 'cardm(0; []; []; []; {}; 60; true) | .timeline[0]', card_in)
        self.assertEqual(jq_tl['account'], 'third')
        self.assertEqual(jq_tl['attemptAccounts'], [None, 'second', 'third'])
        self.assertEqual(jq_tl['attemptReasons'], ['Weekly limit hit', 'Sign in needed'])

        jq_lm = run_jq_lib(
            'track.jq',
            'lmodel(.; $log; 0)',
            {'steps': [step_for_metrics]},
            ('--argjson', 'log', json.dumps([{'step': 'build', 'time': raw_step['time'], 'cli': 'claude'}])),
        )
        self.assertEqual(jq_lm['account'], 'third')
        self.assertEqual(jq_lm['attemptAccounts'], [None, 'second', 'third'])
        self.assertEqual(jq_lm['attemptReasons'], ['Weekly limit hit', 'Sign in needed'])
        self.assertEqual(jq_lm['route'], 'subscription')


if __name__ == '__main__':
    unittest.main()
