# SPDX-License-Identifier: Apache-2.0
"""Process-limit guards for step.turn(), split from test_step.py to keep it under the 1000-line size limit."""
# unit: conveyor/pylib/foreman/step.py
import json
import signal
import sys
import unittest
from unittest import mock

from pylib.foreman import step
from pylib.tests.foreman.step_fixture import TurnCase, event


class TurnProcess(TurnCase):

    def test_failed_exit_discards_valid_answer(self):
        """A real pipe and exit prove the prompt goes to stdin and EOF alone cannot authorize an action."""
        code = f"import sys; assert sys.stdin.read().endswith('prompt'); print({json.dumps([event()])!r}); sys.exit(7)"
        self.driver.argv.return_value = [sys.executable, "-c", code]
        self.refused("status 7")

    def test_timeout_rechecks_identity(self):
        """A different leader at the end of the grace period must not receive KILL."""
        self.driver.argv.return_value = [sys.executable, "-c", "import signal; signal.pause()"]
        with mock.patch.object(step, "SECONDS", 0), mock.patch.object(step, "started", side_effect=["a", "a", "b"]), \
                mock.patch.object(step.time, "sleep") as grace, mock.patch.object(step.os, "killpg", wraps=step.os.killpg) as send:
            self.refused("timed out")
            grace.assert_called_once_with(5)
            send.assert_called_once_with(mock.ANY, signal.SIGTERM)

    def test_overflow_discards_complete_prefix(self):
        """A valid answer padded past the byte limit must be discarded even when the child ignores TERM."""
        code = (f"import signal, sys; signal.signal(signal.SIGTERM, signal.SIG_IGN); sys.stdin.read(); "
                f"print({json.dumps([event()])!r} + ' ' * 4096, flush=True); signal.pause()")
        self.driver.argv.return_value = [sys.executable, "-c", code]
        with mock.patch.object(step, "MAX_BYTES", 4096), mock.patch.object(step.time, "sleep"), \
                mock.patch.object(step.os, "killpg", wraps=step.os.killpg) as send:
            self.refused("output limit")
            self.assertEqual([call.args[1] for call in send.call_args_list], [signal.SIGTERM, signal.SIGKILL])


if __name__ == "__main__":
    unittest.main()
