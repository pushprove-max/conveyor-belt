# SPDX-License-Identifier: Apache-2.0
"""POST /control's approve and decline (dashboard_server_control.py) of an issue whose card waits for the owner's yes,
through dashboard_server.py's handler in this process (dashboard_handlers.py): the host's retry of the card carries
CONVEYOR_RETRYYES, the card's id, which `conveyor.sh retry` keeps as the owner's answer to the yes (retriedBy yes,
commands/retry.sh), not as the owner's own retry. The conveyor.sh stub records each call that carries it."""
import os
import unittest

import dashboard_handlers as dh
from dashboard_handlers import F, act, fresh_control


class YesRetry(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]

    def test_answer_retries_as_the_yes(self):
        # Self-heals entries hace9997fce65 and hccdfa6769594. Bug it catches: Decline ran a plain `retry`, kept as
        # retriedBy owner, which reset review-retry's count, so review-retry gave the issue back a second time.
        for action in ('approve', 'decline'):
            with self.subTest(action=action):
                fresh_control()
                dh.write(os.path.join(F, 'waiting'), '12\n')
                out = dh.ctl(act(action, '12'), self.ct)
                self.assertEqual((out.status, dh.read(os.path.join(F, 'yes-calls'))), (200, 'c1 retry 12\n'),
                                 f'{action}_retries_as_the_yes: POST /control {action} 12 answered {out!r}')


if __name__ == '__main__':
    unittest.main()
