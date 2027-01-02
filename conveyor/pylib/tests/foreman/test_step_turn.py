# SPDX-License-Identifier: Apache-2.0
"""Process-limit guards for step.turn(), split from test_step.py to keep it under the 1000-line size limit."""
# unit: conveyor/pylib/foreman/step.py
import io
import json
import os
import signal
import sys
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, common_claim, step


def event(text='{"reply":"done"}', **changes):
    return {"id": "a-1", "text": text, "finished": True, "error": False, **changes}


class TurnProcess(unittest.TestCase):
    def setUp(self):
        self.driver = mock.Mock(model=None)
        self.driver.cli = "codex"
        self.policy = {"authenticated": True, "deny_all": True, "tools": []}
        self.driver.inspect.side_effect = lambda argv, cwd, env: {"cwd": cwd, "env": env, **self.policy}
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        roots = mock.patch.multiple(common, FD=tmp.name, MARK=tmp.name + "/session", HOSTF=tmp.name + "/host.json",
                                    CONVEYOR_MAIN=tmp.name + "/project")
        roots.start()
        self.addCleanup(roots.stop)
        env = mock.patch.dict(os.environ, XDG_STATE_HOME=tmp.name, CODEX_HOME=tmp.name, XDG_DATA_HOME=tmp.name)
        env.start()
        self.addCleanup(env.stop)
        holder = common_claim.terminal_claim("codex", "")
        holder.__enter__()
        self.addCleanup(holder.__exit__, None, None, None)
        self.driver.events = json.loads
        self.reader = mock.Mock(return_value=None)
        self.err = io.StringIO()
        patch = mock.patch("sys.stderr", self.err)
        patch.start()
        self.addCleanup(patch.stop)

    def refused(self, reason):
        self.assertIsNone(step.turn(self.driver, "prompt", self.reader, "a-1"))
        self.reader.assert_not_called()
        self.driver.argv.assert_called_once_with("a-1")
        self.assertIn(reason, self.err.getvalue())
        self.assertIn("pending", self.err.getvalue())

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
