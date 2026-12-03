# SPDX-License-Identifier: Apache-2.0
"""The check run the snapshot shows (release.checkrun(), pylib/snapshot/release.py) when two snapshots ask for it at
once: the progress command runs once. Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_checkrun.py."""
# unit: conveyor/pylib/snapshot/release.py
import fcntl
import importlib
import os
import shlex
import shutil
import sys
import tempfile
import threading
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
release = importlib.import_module("pylib.snapshot.release")


class CheckRunAtOnce(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d, True)
        self.ran = os.path.join(self.d, "ran")
        cmd = f"echo x >> {shlex.quote(self.ran)}; echo '{{\"run\": null}}'"
        self.f = type("F", (), {"main": self.d, "st": self.d, "get": lambda _, k: {"progress": cmd} if k == "checks" else None})()

    def test_two_readers_at_the_lock_run_the_command_once(self):
        """Bug caught: two snapshots that asked at once each ran the progress command (its answer's age was read before
        checkrun.json.lock was taken, or the lock was not taken), so a slow progress command ran once a snapshot. Here
        the case holds the lock until both readers have called flock on it (an event barrier on the real flock, no
        poll): both are then at the lock before either reads the answer's age, and the command must run once."""
        real, lock = fcntl.flock, os.path.join(self.d, "checkrun.json.lock")
        at, both, n = threading.Lock(), threading.Event(), [0]

        def flock(fd, op):
            # checkrun()'s one flock is the take of checkrun.json.lock (an exclusive one that waits).
            if op == fcntl.LOCK_EX:
                with at:
                    n[0] += 1
                    if n[0] == 2:
                        both.set()
            return real(fd, op)
        got = []
        with open(lock, "a") as held:
            real(held, fcntl.LOCK_EX)
            with mock.patch.object(release.fcntl, "flock", flock):
                ts = [threading.Thread(target=lambda: got.append(release.checkrun(self.f))) for _ in range(2)]
                for t in ts:
                    t.start()
                reached = both.wait(30)
                real(held, fcntl.LOCK_UN)
                for t in ts:
                    t.join(30)
        self.assertTrue(reached, f"two readers at once did not both reach the progress command's lock: {n[0]} did")
        with open(self.ran, encoding="utf-8") as h:
            self.assertEqual(h.read().count("x"), 1, "the progress command ran more than once for two snapshots at the lock at once")
        self.assertEqual(len(got), 2, "a reader did not end once the lock was free")
        self.assertEqual(got[0], got[1], "the two readers at once gave different answers")


if __name__ == "__main__":
    unittest.main()
