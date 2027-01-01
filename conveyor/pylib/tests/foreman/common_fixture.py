# SPDX-License-Identifier: Apache-2.0
"""A temporary Foreman checkout and host file for common.py tests."""
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common

GLOBALS = ("CONVEYOR_MAIN", "HOSTF", "FD", "NAME", "MARK", "PENDING")


def install_engine(data, commit):
    """An install of the Conveyor commit under the data folder data (XDG_DATA_HOME), as far as a start looks at it."""
    folder = os.path.join(data, "conveyor", "versions", commit, "conveyor")
    os.makedirs(folder)
    with open(os.path.join(folder, "conveyor.sh"), "x", encoding="utf-8"):
        pass


class Base(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        saved = {k: getattr(common, k) for k in GLOBALS}
        self.addCleanup(lambda: [setattr(common, k, v) for k, v in saved.items()])
        env = mock.patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        send = mock.patch("pylib.foreman.stop._run", return_value=(0, ""))
        send.start()
        self.addCleanup(send.stop)
        # An inherited card would wrap the Foreman's guarded pitfalls command in test_group_start.
        # Inherited tmux vars would let hooks/term-state.sh write to the caller's live pane.
        for k in ("CONVEYOR_CARD", "CONVEYOR_FOREMAN_ASK", "CONVEYOR_REVIEWRETRY", "CONVEYOR_FOREMAN_LOCK_WAIT",
                  "CONVEYOR_FOREMAN_DIR", "CONVEYOR_FOREMAN_FILED",
                  "TMUX", "TMUX_PANE", "CONVEYOR_TERM", "CONVEYOR_TERM_SOCKET"):
            os.environ.pop(k, None)
        common.HOSTF = self.t + "/host.json"
        common.FD = self.t + "/fd"
        common.MARK = common.FD + "/session"
        common.PENDING = common.FD + "/pending"
        common.CONVEYOR_MAIN = self.main("alpha")

    def main(self, name, remote=None):
        """A checkout <t>/<name>, a git repository with origin at remote when given."""
        m = f"{self.t}/{name}"
        if not os.path.isdir(m):
            subprocess.run(["git", "init", "-q", m], check=True)
        if remote:
            subprocess.run(["git", "-C", m, "remote", "add", "origin", remote], check=True)
        return m

    def host(self, h):
        with open(common.HOSTF, "w", encoding="utf-8") as f:
            f.write(h if isinstance(h, str) else json.dumps(h))
