# SPDX-License-Identifier: Apache-2.0
"""Host command timeouts observed through the Plan handler."""
from unittest import TestCase, mock

from dashboard_handlers import ds


class PlanLimits(TestCase):
    def launch_limits(self, cap=None):
        """run_script with each limit it is asked for kept in the list returned; cap: the limit it is run with instead,
        so a case of a hang does not wait the production limit out."""
        asked, real = [], ds.run_script

        def run(argv, limit, **k):
            asked.append(limit)
            return real(argv, limit if cap is None else cap, **k)
        patch = mock.patch.object(ds, 'run_script', run)
        patch.start()
        self.addCleanup(patch.stop)
        return asked

    def assert_under_handler_timeout(self, asked, what):
        self.assertTrue(asked and all(x < ds.Handler.timeout for x in asked),
                        f'{what}: run_script was asked for limits {asked}, not each under the handler timeout of {ds.Handler.timeout} s')
