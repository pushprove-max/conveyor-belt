# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/watch_idle.py's owner_since: which user line after a keepalive ping is the owner's. Run by
conveyor/unit/unit.sh when pylib/foreman/watch_idle.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, watch_idle

AT = 1796083200  # the ping's epoch, 2026-12-01T00:00:00Z


class OwnerSince(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)

    def transcript(self, text):
        path = os.path.join(self.t, "s.jsonl")
        with open(path, "w", encoding="utf-8") as f:
            f.write(json.dumps({"type": "user", "timestamp": "2026-12-01T00:01:00Z",
                                "message": {"role": "user", "content": text}}) + "\n")
        return path

    def test_owner_quoting_the_ping_is_the_owner(self):
        # Bug caught: a user line that held "Keepalive: idle " anywhere was taken for the ping, so an owner who asked
        # about a ping within 5 minutes of it, with a reply that wrote the cache and read none, stopped the pings.
        self.assertTrue(watch_idle.owner_since(self.transcript('Why did I get "Keepalive: idle 50 min"?'), AT))
        ping = watch_idle.PING.format(idle=50, count=1, max=watch_idle.MAX_PINGS)
        self.assertFalse(watch_idle.owner_since(self.transcript(ping), AT), "the ping's own line")

    def test_owner_pasting_the_whole_ping_on_its_own_line_is_the_owner(self):
        # Bug caught: an owner line that pasted the whole ping on a line of its own, under a question, was read as the
        # ping (a line of it matched PING_RE), so with a reply that wrote the cache and read none the pings stopped.
        # The waiter relayed the ping alone (last-wake.txt): the question is in no wake, so the line is the owner's.
        ping = watch_idle.PING.format(idle=50, count=1, max=watch_idle.MAX_PINGS)
        with mock.patch.object(common, "FD", self.t):
            with open(self.t + "/last-wake.txt", "w", encoding="utf-8") as f:
                f.write(ping)
            self.assertTrue(watch_idle.owner_since(self.transcript("Why did I get this?\n" + ping), AT))
            self.assertFalse(watch_idle.owner_since(self.transcript(ping), AT), "the relayed ping's own line")


if __name__ == "__main__":
    unittest.main()
