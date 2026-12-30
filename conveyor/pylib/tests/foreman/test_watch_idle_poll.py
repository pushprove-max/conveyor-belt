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
from pathlib import Path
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
        os.environ.update(HOME=self.t, XDG_CACHE_HOME=self.t)
        for key in ("ANTHROPIC_BASE_URL", "ANTHROPIC_API_KEY"):
            os.environ.pop(key, None)
        host = mock.patch.object(common, "HOSTF", self.t + "/host.json")
        host.start()
        self.addCleanup(host.stop)
        self.tr = f"{self.t}/cfg/projects/{re.sub(r'[^A-Za-z0-9]', '-', proj)}/s1.jsonl"
        os.makedirs(os.path.dirname(self.tr))
        self.write(self.tr, self.line("assistant", AT + 70))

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

    def usage(self, window, pct, reset=True, folder="cfg"):
        root = self.t + "/conveyor/accounts"
        os.makedirs(root, exist_ok=True)
        path, _ = watch_idle.dashboard().account_cache(root, os.path.realpath(self.t + "/" + folder))
        data = {"utilization": pct}
        if reset:
            data["resets_at"] = time.strftime("%Y-%m-%dT%H:%M:%S.000+00:00", time.gmtime(NOW + 120))
        self.write(path, json.dumps({"body": {window: data}, "at": NOW, "bodyAt": NOW - 1800}))

    def paused(self, window, pct, ceiling=90):
        with mock.patch("urllib.request.urlopen") as fetch:
            self.assertFalse(watch_idle.poll())
            os.environ["CONVEYOR_FOREMAN_NOW"] = str(NOW + 60)
            self.assertFalse(watch_idle.poll())
            fetch.assert_not_called()
        self.assertEqual(os.listdir(common.PENDING), [])
        self.assertEqual(watch_idle.pings(common.FD + "/keepalive.txt"), (1, AT))
        line, = Path(common.FD, "keepalive.log").read_text().splitlines()
        self.assertIn(f"{window} {pct}%, ceiling {ceiling}%", line)
        self.assertNotIn("@", line)
        self.assertNotIn(self.t, line)

    def test_weekly_ceiling_pauses_once_until_reset(self):
        self.usage("seven_day", 90)
        self.paused("seven_day", 90)
        os.environ["CONVEYOR_FOREMAN_NOW"] = str(NOW + 120)
        self.assertTrue(watch_idle.poll())
        self.assertEqual(watch_idle.pings(common.FD + "/keepalive.txt"), (2, NOW + 120))

    def test_five_hour_pause_lifts_on_lower_reading(self):
        self.usage("five_hour", 95)
        self.paused("five_hour", 95)
        self.usage("five_hour", 89)
        self.assertTrue(watch_idle.poll())

    def test_only_mapped_limit_pauses_and_board_reading_takes_priority(self):
        self.write(common.HOSTF, json.dumps({"accounts": [{"name": "mine", "configDir": "~/cfg"}],
                                            "foreman": {"keepaliveMaxPct": 80}}))
        self.write(self.t + "/limit.jsonl", json.dumps({"account": "mine", "pct": 10, "fiveHourPct": 82,
                                                       "fiveHourResetsAt": "2026-12-02T00:00:00Z"}) + "\n"
                   + json.dumps({"account": "other", "pct": 99, "resetsAt": "2026-12-02T00:00:00Z"}) + "\n")
        self.paused("five_hour", 82, 80)
        self.usage("seven_day", 20)
        self.assertTrue(watch_idle.poll())

    def test_fractional_limit_jsonl_timestamp_without_reset_pauses_keepalive(self):
        # Bug it catches (F3): cached_usage() read limit.jsonl time with cardruns.epoch(), which rejected fractional
        # ISO-8601 timestamps written from Claude rate_limit_event lines, skipping quota_pause() when resetsAt was None.
        self.write(common.HOSTF, json.dumps({"accounts": [{"name": "mine", "configDir": "~/cfg"}],
                                            "foreman": {"keepaliveMaxPct": 90}}))
        ts = time.strftime("%Y-%m-%dT%H:%M:%S.26Z", time.gmtime(NOW - 120))
        self.write(self.t + "/limit.jsonl", json.dumps({"account": "mine", "pct": 95, "resetsAt": None, "time": ts}) + "\n")
        self.paused("seven_day", 95, 90)

    def test_missing_weekly_reset_uses_body_age_even_after_failed_refresh(self):
        self.write(common.HOSTF, '{"foreman":{"keepaliveMaxPct":true}}')
        self.usage("seven_day", 91, reset=False)
        self.assertFalse(watch_idle.poll())
        os.environ["CONVEYOR_FOREMAN_NOW"] = str(NOW + 1)
        self.assertTrue(watch_idle.poll())

    def test_no_reading_for_this_folder_leaves_ping_due(self):
        self.usage("seven_day", 99, folder="other")
        self.assertTrue(watch_idle.poll())

    def test_zero_disables_quota_pause(self):
        self.usage("seven_day", 99)
        self.write(common.HOSTF, '{"foreman":{"keepaliveMaxPct":0}}')
        self.assertTrue(watch_idle.poll())

    def test_api_route_ignores_subscription_ceiling(self):
        self.usage("seven_day", 99)
        os.environ["ANTHROPIC_BASE_URL"] = "https://example.com"
        self.assertTrue(watch_idle.poll())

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
