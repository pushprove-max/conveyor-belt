# SPDX-License-Identifier: Apache-2.0
"""POST /control authorization for push-ci (dashboard_server_control.py, dashboard_server_base.py,
dashboard_server_handler.py) through dashboard_server.py's handler in this process (dashboard_handlers.py)."""
import unittest

import dashboard_handlers as dh
from dashboard_handlers import act, calls, fresh_control

MEMBER_PW = 'viewer horse battery'


class PushCiControl(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.adm = dh.login(trust=True, label='pushci-admin')[1]
        dh.cli_add('viewer', MEMBER_PW)
        self.member = dh.login(user='viewer', password=MEMBER_PW)[1]

    def test_admin_can_send_push_ci_on_off_and_default_across_paths(self):
        # Bug caught: _policy_ok, SETUP_SAME, or UNDO_ACTIONS omitted push-ci, refusing valid admin writes.
        self.assertEqual(dh.ds.setup_rules('push-ci', ['off']), ['push-ci'])
        for v in ('on', 'off', 'default'):
            for mode, body in (
                ('direct', act('push-ci', v)),
                ('undo', {**act('push-ci', v), 'undoes': [['push-ci', ['on' if v == 'off' else 'off']]]}),
                ('setup', {**act('push-ci', v), 'setup': True}),
            ):
                with self.subTest(value=v, mode=mode):
                    fresh_control()
                    out = dh.ctl(body, self.adm)
                    self.assertEqual(out.status, 200, f'admin {mode} push-ci {v} answered {out!r}')
                    self.assertIn(f'control push-ci {v}', calls(), f'admin {mode} push-ci {v} ran: {calls()!r}')

    def test_invalid_push_ci_shapes_are_refused(self):
        # Bug caught: _policy_ok accepted unexpected push-ci arguments before reaching the engine.
        for args in ([], ['maybe'], ['on', 'off'], ['default', 'extra'], ['true']):
            with self.subTest(args=args):
                fresh_control()
                out = dh.ctl(act('push-ci', *args), self.adm)
                self.assertEqual((out.status, calls()), (400, ''), f'push-ci {args} answered {out!r}')

    def test_member_is_rejected_for_direct_undo_and_setup_push_ci(self):
        # Bug caught: _admin_required missed push-ci, allowing non-admins to disable remote checks via direct, Undo, or Setup paths.
        for v in ('on', 'off', 'default'):
            for mode, body in (
                ('direct', act('push-ci', v)),
                ('undo', {**act('push-ci', v), 'undoes': [['push-ci', ['on']]]}),
                ('setup', {**act('push-ci', v), 'setup': True}),
            ):
                with self.subTest(value=v, mode=mode):
                    fresh_control()
                    out = dh.ctl(body, self.member)
                    self.assertEqual(out.status, 403, f'member {mode} push-ci {v} answered {out!r}')
                    self.assertEqual(calls(), '', f'member {mode} push-ci {v} ran host command: {calls()!r}')
                    self.assertIn('only an admin', out.text.lower())

    def test_github_checks_settings_and_jobs_are_an_admins_and_take_only_their_shapes(self):
        # Bugs caught: a member starts a job or changes a check; a value of another shape reaches the host; a path with a
        # space or a * is split or read by the host's shell; the start runs as a control setting.
        wf = '.github/workflows/build.yml'
        good = {
            ('github-checks', 'setup', 'card', 'new', '--os', 'linux,windows'): 'github-checks start setup card new --os linux,windows',
            ('github-checks', 'setup', 'deploy', 'write', '--draft', 'a' * 64): f'github-checks start setup deploy write --draft {"a" * 64}',
            ('github-checks', 'write'): 'github-checks start write',
            ('card-checks', 'workflow', wf): f'control card-checks workflow {wf}',
            ('card-checks', 'paths', 'a b/*'): 'control card-checks paths a b/*',
            ('deploy-checks', 'workflow', 'clear'): 'control deploy-checks workflow clear',
            ('push-checks', 'test (linux)'): 'control push-checks test (linux)',
        }
        for args, ran in good.items():
            with self.subTest(args=args):
                fresh_control()
                out = dh.ctl(act(*args), self.member)
                self.assertEqual((out.status, calls()), (403, ''), f'member {args} answered {out!r}')
                out = dh.ctl(act(*args), self.adm)
                self.assertEqual(out.status, 200, f'admin {args} answered {out!r}')
                self.assertIn(ran, calls())
        for args in (['github-checks', 'setup', 'card', 'new', '--os', 'bsd'], ['github-checks', 'setup', 'card', 'use', '../x.yml'], ['github-checks'], ['github-checks', 'setup', 'deploy', 'write'],
                     ['card-checks', 'wait', '21'], ['card-checks', 'paths'], ['card-checks', 'paths', 'a\nb'], ['deploy-checks', 'paths', 'a'], ['push-checks']):
            with self.subTest(args=args):
                fresh_control()
                out = dh.ctl(act(*args), self.adm)
                self.assertEqual((out.status, calls()), (400, ''), f'{args} answered {out!r}')

    def test_github_checks_reads_run_on_the_host_and_log_no_ruling(self):
        # Bugs caught: a read that a member can use to list GitHub; a read that writes a ruling row; a host's refusal lost.
        url = '/api/github-checks/{}?repo=sample{}'
        for what, more, ran in (('state', '', 'state --json'), ('list', '', 'list --json'), ('secrets', '', 'secrets deploy write --json'),
                                ('show', '&purpose=card&os=linux', 'show card new --os linux')):
            with self.subTest(what=what):
                fresh_control()
                before = dh.read(dh.RULINGS)
                got = dh.get(url.format(what, more), self.adm)
                self.assertEqual((got.status, got.json()['data']), (200, {'card': None} if what != 'show' else '{"card":null}\n'), f'{what} answered {got!r}')
                self.assertIn(f'github-checks {ran}', calls())
                self.assertEqual(dh.read(dh.RULINGS), before)
                self.assertEqual(dh.get(url.format(what, more), self.member).status, 200 if what == 'state' else 403)
        self.assertEqual(dh.get(url.format('show', '&purpose=card&use=x'), self.adm).status, 400)
        dh.write(f'{dh.F}/conveyor-refuse', 'could not read repository')
        got = dh.get(url.format('list', ''), self.adm)
        self.assertEqual((got.status, got.text), (502, 'conveyor: could not read repository'))

    def test_land_without_its_check_is_one_command_of_an_admin(self):
        # Bugs caught: the belt's Land without it ran no command or another card's, did not say who pressed it, or ran
        # for a user who is no admin.
        card = 'c20261101T000000-belt-7'
        fresh_control()
        self.assertEqual(dh.ctl(act('skip-github', card), self.adm).status, 200)
        self.assertRegex(calls(), rf"github-checks skip {card} --by '?Board user ")
        for args in ([], [card, card], ['--help'], ['7']):
            with self.subTest(args=args):
                fresh_control()
                self.assertEqual((dh.ctl(act('skip-github', *args), self.adm).status, calls()), (400, ''))
        fresh_control()
        out = dh.ctl(act('skip-github', card), self.member)
        self.assertEqual((out.status, calls()), (403, ''))
        self.assertIn('only an admin', out.text.lower())


if __name__ == '__main__':
    unittest.main()
