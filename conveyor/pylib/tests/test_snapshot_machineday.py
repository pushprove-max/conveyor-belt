# SPDX-License-Identifier: Apache-2.0
"""The health part's loop state under the all-projects daily limit (Machine, pylib/snapshot/healthrun.py, with
statenow() and machinedaywhy(), pylib/snapshot/healthin.py). Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_machineday.py."""
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/healthin.py
import importlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
healthin = importlib.import_module("pylib.snapshot.healthin")
healthrun = importlib.import_module("pylib.snapshot.healthrun")

WHY = "today's spend of every project, $0.90, is 90% or more of the $1 all-projects daily limit"


class MachineDay(unittest.TestCase):
    def machine(self, day, says=None):
        quiet = {k: mock.Mock(return_value=None) for k in ("blocknow", "pushing", "pushlast", "mhost", "guardhold")}
        f = mock.Mock(cards="/nonexistent")
        f.get.return_value = 3
        f.path.return_value = "/nonexistent"
        with mock.patch.multiple(healthin, machinedaywhy=day, loopruns=mock.Mock(return_value=says is not None),
                                 says=mock.Mock(return_value=says), ghwait=mock.Mock(return_value=None),
                                 ghok=mock.Mock(return_value=(False, None, None)), **quiet), \
                mock.patch.multiple(healthrun.procs, snaphook=mock.Mock(), dfk=mock.Mock(return_value=None)):
            return healthrun.Machine(f, {}, None, lambda: None, 0)

    def test_saved_issue_wait(self):
        # The Board lost the loop's stale-list reason whenever GitHub had no rate limit.
        reason = "The saved list of open issues is too old."
        m = self.machine(mock.Mock(return_value=None), {"state": "running", "reason": reason})
        self.assertEqual((m.state, m.why), ("running", reason))

    def test_the_all_projects_limit_is_read_once(self):
        # Bug it catches: Machine read the all-projects limit three times (statenow() for the state, machinedaywhy()
        # again for its reason, statenow() again for runst). Each read runs `conveyor.sh state-dir` for every other
        # project of the host file. One read now gives the state, the reason and runst.
        day = mock.Mock(return_value=WHY)
        m = self.machine(day)
        self.assertEqual((m.state, m.why, m.runst), ("paused by all-projects daily limit", WHY, "paused by all-projects daily limit"))
        self.assertEqual(day.call_count, 1, day.call_args_list)

    def test_otherspent_prices_newer_engine_fields_for_another_project(self):
        # Bug it catches: otherspent() called records.checked() and dropped card lines with fields this engine does not
        # know, even when another project's day file was stale (>15 min) and its .checked carried a newer engine's sum.
        # Here own spends $0.45 and other spends $0.50 on a line with an unknown field ($0.95 total >= 90% of dayUsd 1).
        with tempfile.TemporaryDirectory() as d:
            own_st, other_st = os.path.join(d, "own-st"), os.path.join(d, "other-st")
            own_m, other_m = os.path.join(d, "own-main"), os.path.join(d, "other-main")
            for p in (own_st, other_st, own_m, other_m):
                os.mkdir(p)
            n = 1793534400
            host = os.path.join(d, "host.json")
            with open(host, "w", encoding="utf-8") as fh:
                json.dump({"dayUsd": 1, "records": [{"repo": "own", "main": own_m}, {"repo": "other", "main": other_m}]}, fh)
            for st, usd, at in ((own_st, 0.45, n), (other_st, 0.0, n - 901)):
                p = os.path.join(st, "cards.jsonl.day")
                with open(p, "w", encoding="utf-8") as fh:
                    fh.write(json.dumps({"usd": usd}) + "\n")
                os.utime(p, (at, at))
            line = {"card": "c1", "issue": 0, "step": "build", "time": "2026-11-01T12:00:00Z",
                    "tokens": {"claude": 25000, "codex": 0}, "result": "ok", "sha": "", "reason": "",
                    "repo": "other", "model": "claude-opus-5-5", "futureField": 1,
                    "usage": {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 25000}}
            with open(os.path.join(other_st, "cards.jsonl"), "w", encoding="utf-8") as fh:
                fh.write(json.dumps(line) + "\n")
            with open(os.path.join(other_st, "cards.jsonl.checked"), "w", encoding="utf-8") as fh:
                fh.write('0 0 0 0\n{"check":"1 1","unknown":{"count":0,"newest":null,"lines":[]}}\n')
            f = healthin.Facts.for_project(own_st, own_m, "own", host, str(n), os.defpath)
            sd = subprocess.CompletedProcess([], 0, stdout=other_st + "\n", stderr="")
            with mock.patch.object(healthin, "_run", return_value=sd):
                got = healthin.machinedaywhy(f, lambda: None)
            self.assertEqual(got, "today's spend of every project, $0.95, is 90% or more of the $1 all-projects daily limit")

    def test_statenow_quiet_hours(self):
        # Bug caught: healthin.statenow() disagreed with state() during recurring UTC quiet hours (same-day or
        # overnight wrap), failed to resume at exact end time, or let quiet hours override pause/stop/guard/disk.
        f = mock.Mock(host=os.path.join(tempfile.gettempdir(), "conveyor-no-host", "host.json"))
        f.get.return_value = 2
        for hm, want in (("12:59", "running"), ("13:00", "paused by quiet hours (until 21:00 UTC)"),
                         ("20:59", "paused by quiet hours (until 21:00 UTC)"), ("21:00", "running")):
            f.clockstr.return_value = f"2026-01-01T{hm}:00Z"
            self.assertEqual(healthin.statenow(f, {"rules": {"quiet": "13:00-21:00"}}, None, None, lambda: None), want, hm)
        for hm, want in (("21:59", "running"), ("22:00", "paused by quiet hours (until 06:00 UTC)"),
                         ("00:00", "paused by quiet hours (until 06:00 UTC)"),
                         ("05:59", "paused by quiet hours (until 06:00 UTC)"), ("06:00", "running")):
            f.clockstr.return_value = f"2026-01-01T{hm}:00Z"
            self.assertEqual(healthin.statenow(f, {"rules": {"quiet": "22:00-06:00"}}, None, None, lambda: None), want, hm)
        f.clockstr.return_value = "2026-01-01T00:00:00Z"
        q = {"rules": {"quiet": "22:00-06:00"}}
        self.assertEqual(healthin.statenow(f, {**q, "mode": "pause"}, None, None, lambda: None), "paused")
        self.assertEqual(healthin.statenow(f, {**q, "mode": "stop"}, None, None, lambda: None), "stopped")
        self.assertEqual(healthin.statenow(f, {**q, "guard": 80}, 85, None, lambda: None), "paused by guard")
        self.assertEqual(healthin.statenow(f, q, None, 1048576, lambda: None), "paused: free disk 1 GB under the 2 GB floor")

    def test_mhost_pause_until(self):
        # Bug caught: healthin.mhost() dropped host.json pauseUntil during timed machine pause, leaked it when not
        # paused, or forwarded a malformed timestamp.
        with tempfile.TemporaryDirectory() as d:
            host = os.path.join(d, "host.json")
            f = mock.Mock(host=host)
            with mock.patch.object(healthin, "nohost", return_value=False):
                cases = (
                    ({"mode": "pause", "pauseUntil": "2026-12-21T05:00:00Z"},
                     {"cap": None, "paused": True, "pauseUntil": "2026-12-21T05:00:00Z"}),
                    ({"mode": "pause", "pauseUntil": "not-a-date"}, {"cap": None, "paused": True}),
                    ({"mode": "pause"}, {"cap": None, "paused": True}),
                    ({"cap": 2, "pauseUntil": "2026-12-21T05:00:00Z"}, {"cap": 2, "paused": False}),
                )
                for data, want in cases:
                    with open(host, "w", encoding="utf-8") as fh:
                        json.dump(data, fh)
                    self.assertEqual(healthin.mhost(f), want, data)


if __name__ == "__main__":
    unittest.main()
