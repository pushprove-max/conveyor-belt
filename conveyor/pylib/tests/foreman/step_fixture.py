# SPDX-License-Identifier: Apache-2.0
"""Shared terminal step.turn() fixture and event builder for test_step.py and test_step_turn.py."""
import io
import json
import os
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, common_claim, step


def event(text='{"reply":"done"}', **changes):
    return {"id": "a-1", "text": text, "finished": True, "error": False, **changes}


class TurnCase(unittest.TestCase):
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
