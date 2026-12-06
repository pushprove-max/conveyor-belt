# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/common_wake.py, the wake's functions ported from lib.sh and owed.sh, called directly for the cases no
command run shows at once (watch-setaside.test.sh and watch-landed.test.sh run the watcher). Run by conveyor/unit/unit.sh when
pylib/foreman/common_wake.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone, as the Test step runs it:
python3 conveyor/pylib/tests/foreman/test_common_wake.py."""
import contextlib
import importlib
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")

N1 = "conveyor: a set-aside record of card c9 passes the record check now, but its lines have left the state"
N2 = "conveyor: a set-aside record of card c7 passes the record check now; it is back in the state"
N3 = N2.replace("c7", "c6")


class SetAsideKeep(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)

    def test_setasidekeep(self):
        # Moved from watch-setaside.test.sh (lib.sh setasidekeep is gone): a kept file with a note already woken (its
        # key in the reported keys) and one not, and the read's notes, two of them and one a copy of the kept one. Bug
        # caught: a woken note kept on would never leave the file, and one not woken dropped is lost; a note kept twice
        # would be a second row. Then all woken, and no notes: the file goes.
        f, seen = self.t + "/kept.txt", self.t + "/kept.seen"
        key = {n: common_wake.setasiderows(n)[0].split("\t")[0] for n in (N1, N2, N3)}
        with open(f, "w", encoding="utf-8") as o:
            o.write(f"{N1}\n{N2}\n")
        with open(seen, "w", encoding="utf-8") as o:
            o.write(f"beta/{key[N1]}\n")
        self.assertTrue(common_wake.setasidekeep(f, "beta", f"{N2}\n{N3}", seen))
        with open(f, encoding="utf-8") as i:
            self.assertEqual(i.read(), f"{N2}\n{N3}\n", "the woken note stays, or a note not woken is lost or kept twice")
        with open(seen, "a", encoding="utf-8") as o:
            o.write(f"beta/{key[N3]}\nbeta/{key[N2]}\n")
        self.assertTrue(common_wake.setasidekeep(f, "beta", "", seen))
        self.assertFalse(os.path.exists(f), "every note woken and none read: the file stays")


class OwedLines(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        self.recs = []
        for name, url in (("alpha", "https://github.com/example/alpha"), ("beta", "git@github.com:example/beta.git")):
            subprocess.run(["git", "init", "-q", f"{self.t}/{name}"], check=True)
            subprocess.run(["git", "-C", f"{self.t}/{name}", "remote", "add", "origin", url], check=True)
            self.recs.append((name, f"{self.t}/{name}"))
        saved = common.HOSTF
        self.addCleanup(setattr, common, "HOSTF", saved)
        common.HOSTF = self.t + "/no-host.json"  # no ssh host: a record is read on this machine alone

    def test_owed_lines(self):
        # The port of owed.sh owed_lines (issue 2685). Bugs caught: an issue of another project of the group, or of a
        # repository another record holds, woke this project; one line's issue named twice gave two wakes; a done item
        # or a line with no owed check gave one; a state file missing, empty or no file stopped the watcher.
        st = self.t + "/state.md"
        lines = ["- OWED: check #7 and beta #5, and #7 again", "- OWED compare example/beta#10 with example/alpha#11",
                 "- OWED check https://github.com/example/alpha/issues/12 and zed #13", "- DONE OWED check #14",
                 "  OWED check #15 (under the done item)", "- OWED checklist #16"]
        with open(st, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        got = common_wake.owed_lines(st, "alpha", self.recs)
        self.assertEqual([(n, x) for n, x, _ in got], [(7, lines[0]), (11, lines[1]), (12, lines[2]), (13, lines[2])],
                         f"owed lines of alpha in {lines}")
        self.assertEqual(len({s for _, _, s in got}), 3, "one cksum a line")
        self.assertEqual([n for n, _, _ in common_wake.owed_lines(st, "beta", self.recs)], [7, 5, 10, 13], "owed lines of beta")
        with open(self.t + "/empty.md", "w", encoding="utf-8"):
            pass
        for p in (self.t + "/missing.md", self.t + "/empty.md", self.t):
            with self.subTest(state=p):
                self.assertEqual(common_wake.owed_lines(p, "alpha", self.recs), [])


class StatusTail(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        saved = common.FD
        self.addCleanup(setattr, common, "FD", saved)
        common.FD = self.t

    def test_down_since_while_no_poller_runs(self):
        # Bug caught (issue 3015): with no waiter, and so no poller, running, the status gave the last poll alone and no
        # way to tell how long the watcher had been down. Its watcher line now says since when: the waiter's end time.
        # The retry line after it, with no end line last, makes the read write an end line dated now: the time shown
        # must stay the first end of the outage, not move to that read.
        with open(self.t + "/waiter.log", "w", encoding="utf-8") as f:
            f.write("2026-12-06T14:37:00Z 41 started\n2026-12-06T14:37:11Z 41 ended: its hook was ended\n"
                    "2026-12-06T14:37:41Z 42 " + common_wake.REVIVE_TRY + "/v/abc (try 1 of 10)\n")
        with open(self.t + "/conveyor-polls.log", "w", encoding="utf-8") as f:
            f.write("2026-12-06T14:37:09Z 2026-12-06T14:37:11Z 2s alpha ok\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            common_wake.status_tail()
        self.assertEqual(out.getvalue().splitlines(),
                         ["watcher: down since 2026-12-06T14:37:11Z; last poll ended 2026-12-06T14:37:11Z, took 2 s (alpha ok)",
                          "waiter: starting again"], f"status of {self.t}")

    def test_down_since_while_a_held_waiter_leaves_the_poller_out(self):
        # Bug caught: a waiter that listens with watch-conveyor.sh left out (watchers.down names it) runs no poller, yet
        # the status said nothing of since when; it is down since watchers.down was written. Another watcher left out
        # does not stop the polls.
        with open(self.t + "/watchers.down", "w", encoding="utf-8") as f:
            f.write("watch-conveyor.sh\n")
        os.utime(self.t + "/watchers.down", (1796567831, 1796567831))
        self.assertEqual(common_wake.down_since("listening"), "2026-12-06T14:37:11Z", f"down_since of {self.t}")
        with open(self.t + "/watchers.down", "w", encoding="utf-8") as f:
            f.write("watch-limit.sh\n")
        self.assertEqual(common_wake.down_since("listening"), "", f"down_since of {self.t}")


if __name__ == "__main__":
    unittest.main()
