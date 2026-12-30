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


if __name__ == '__main__':
    unittest.main()
