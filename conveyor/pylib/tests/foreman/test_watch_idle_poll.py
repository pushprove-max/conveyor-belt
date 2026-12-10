# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/watch_idle.py's poll: which user line after a keepalive ping is the owner's (owner_since), read
through the poll that resets or stops the pings. Run by conveyor/unit/unit.sh when watch_idle.py changes:
PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/watch_idle.py
import json
import os
import re
import shutil
import tempfile
import time
import unittest
from unittest import mock

from pylib.foreman import common, watch_idle

AT = 1796083200  # the last ping's epoch, 2026-12-01T00:00:00Z
NOW = AT + 70 + watch_idle.IDLE_S  # the poll: IDLE_S after the last turn
PING = watch_idle.PING.format(idle=50, count=1, max=watch_idle.MAX_PINGS)


class Poll(unittest.TestCase):
    """A Foreman folder whose keepalive.txt says ping 1 went out at AT, and a transcript of the ping's turn, then (when
    a test gives one) a user line, then a turn that wrote the cache and read none (a model switch)."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        fd = self.t + "/foreman"
        os.makedirs(fd + "/pending")
        old = (common.FD, common.MARK, common.PENDING)
        self.addCleanup(lambda: setattr(common, "FD", old[0]) or setattr(common, "MARK", old[1])
                        or setattr(common, "PENDING", old[2]))
        common.FD, common.MARK, common.PENDING = fd, fd + "/session", fd + "/pending"
        self.write(common.MARK, "s1\n")
        self.write(fd + "/keepalive.txt", f"1 {AT}\n")
        proj = self.t + "/checkout"
        env = mock.patch.dict(os.environ, CLAUDE_CONFIG_DIR=self.t + "/cfg", CLAUDE_PROJECT_DIR=proj,
                              CONVEYOR_FOREMAN_NOW=str(NOW))
        env.start()
        self.addCleanup(env.stop)
        self.tr = f"{self.t}/cfg/projects/{re.sub(r'[^A-Za-z0-9]', '-', proj)}/s1.jsonl"
        os.makedirs(os.path.dirname(self.tr))

    @staticmethod
    def write(p, text):
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)

    @staticmethod
    def line(kind, at, **message):
        return json.dumps({"type": kind, "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(at)),
                           "message": {"role": kind, **message}}) + "\n"

    def poll(self, ping, owner):
        """poll() with the ping's user line ping and the owner's line owner (None: none); keepalive.txt after it."""
        lines = [self.line("user", AT, content=ping),
                 self.line("assistant", AT + 5, usage={"cache_creation_input_tokens": 10, "cache_read_input_tokens": 9000})]
        if owner is not None:
            lines.append(self.line("user", AT + 60, content=owner))
        lines.append(self.line("assistant", AT + 70, usage={"cache_creation_input_tokens": 5000, "cache_read_input_tokens": 0}))
        self.write(self.tr, "".join(lines))
        watch_idle.poll()
        with open(common.FD + "/keepalive.txt", encoding="utf-8") as f:
            return f.read()

    def test_owner_quoting_the_whole_ping_is_the_owner(self):
        # Bug caught: a user line that held the whole ping anywhere, in the owner's own words, was taken for the ping,
        # so an owner who asked about it within 5 minutes, with a reply that wrote the cache and read none, stopped the
        # pings (keepalive.txt "10 <AT>") where the count goes back to 0 and ping 1 goes out.
        self.assertEqual(self.poll(PING, f'Why did I get "{PING.rstrip()}"?'), f"1 {NOW}\n")
        self.assertEqual(len(os.listdir(common.PENDING)), 1, "the ping put")

    def test_the_pings_own_cold_turn_stops_the_pings(self):
        # The ping's line, a whole line after another wake's line, is no owner's: its own turn that wrote the cache and
        # read none stops the pings (10 at the last ping's time), and no ping is put. Catches a ping read as the owner.
        # The waiter relayed both wakes together, so both lines are in last-wake.txt.
        self.write(common.FD + "/last-wake.txt", "alpha: #4 is blocked\n" + PING)
        self.assertEqual(self.poll("alpha: #4 is blocked\n" + PING, None), f"{watch_idle.MAX_PINGS} {AT}\n")
        self.assertEqual(os.listdir(common.PENDING), [])

    def test_owner_pasting_the_relayed_lines_in_another_order_is_the_owner(self):
        # Bug caught (review E2): the waiter relayed a blocked wake and the ping together; the owner pasted the ping's
        # line then the blocked line. Each line was in last-wake.txt, so the message was read as the relayed ping and
        # the owner's cold reply stopped the pings ("10 <AT>"), where the count goes back to 0 and ping 1 goes out.
        self.write(common.FD + "/last-wake.txt", "alpha: #4 is blocked\n" + PING)
        self.assertEqual(self.poll("alpha: #4 is blocked\n" + PING, PING + "alpha: #4 is blocked\n"), f"1 {NOW}\n")
        self.assertEqual(len(os.listdir(common.PENDING)), 1, "the ping put")


if __name__ == "__main__":
    unittest.main()
