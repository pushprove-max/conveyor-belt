# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/common_wake.py, the wake's functions ported from lib.sh and owed.sh, called directly for the cases no
command run shows at once (watch-setaside.test.sh and watch-landed.test.sh run the watcher); the status tail through
its callers, `foreman status` (watch_conveyor.status) and `hooks/units-fetch.sh foreman`. Run by conveyor/unit/unit.sh when
pylib/foreman/common_wake.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone, as the Test step runs it:
python3 conveyor/pylib/tests/foreman/test_common_wake.py."""
import contextlib
import importlib
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")
watch_conveyor = importlib.import_module("pylib.foreman.watch_conveyor")
R = importlib.import_module("pylib.foreman.watch_record")
ROOT = os.path.dirname(CODE)

# foremanOf(<the fields of a units-fetch.sh foreman row>, <session>) of hooks/sources.ts, printed as JSON: node -e
# <this> <sources.ts> <the fields as JSON> <session>.
FOREMAN_OF = r"""
import { register } from 'node:module';
import { pathToFileURL } from 'node:url';
register('data:text/javascript,' + encodeURIComponent(`export async function resolve(s, c, next) {
  if (/^[.][.]?[/]/.test(s) && !/[.][a-z]+$/.test(s)) { try { return await next(s + '.ts', c) } catch {} }
  return next(s, c) }`));
const { foremanOf } = await import(pathToFileURL(process.argv[1]).href);
console.log(JSON.stringify(foremanOf(JSON.parse(process.argv[2]), process.argv[3])));
"""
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
        with open(self.t + "/conveyor-polls.log", "w", encoding="utf-8") as f:
            f.write("2026-12-06T14:37:09Z 2026-12-06T14:37:11Z 2s alpha ok\n")

    def status(self):
        """The watcher and waiter lines of `foreman status` (watch_conveyor.status, the real caller of status_tail),
        with one record whose own lines (status_one, not under test here) print nothing."""
        saved = (R.RECS, signal.getsignal(signal.SIGTERM))
        self.addCleanup(signal.signal, signal.SIGTERM, saved[1])
        self.addCleanup(setattr, R, "RECS", saved[0])
        R.RECS = [("alpha", self.t)]
        out = io.StringIO()
        with mock.patch.object(watch_conveyor, "status_one"), contextlib.redirect_stdout(out):
            self.assertEqual(watch_conveyor.status(""), 0, f"status of {self.t}")
        return out.getvalue().splitlines()

    def log(self, *lines):
        with open(self.t + "/waiter.log", "w", encoding="utf-8") as f:
            f.write("".join(x + "\n" for x in lines))

    def test_down_since_from_the_move_to_a_new_install(self):
        # Bug caught: waiter.sh stops the watchers, logs "moves to the install <v>" and clears its EXIT trap before it
        # runs the new copy; a copy that ends before its own trap is set writes no end line, so the first end line is
        # the one the status read writes, dated now. The move line cleared the outage start, so both views showed the
        # time of that read in place of the move's. The Python view (`foreman status`) and the bash one (lib.sh
        # down_since, read by `hooks/units-fetch.sh foreman` for /units) must both date it from the move.
        self.log("2026-12-06T14:37:00Z 41 started from /v/a", "2026-12-06T14:37:11Z 41 " + common_wake.MOVES + "b",
                 "2026-12-06T14:37:41Z 42 " + common_wake.REVIVE_TRY + "/v/b (try 1 of 10)")
        self.assertEqual(self.status()[0], "watcher: down since 2026-12-06T14:37:11Z; last poll ended "
                         "2026-12-06T14:37:11Z, took 2 s (alpha ok)", f"status of {self.t}")
        # One CLI run: lib.sh down_since is bash, and its one reader is units-fetch.sh's foreman line.
        self.log("2026-12-06T14:37:00Z 41 started from /v/a", "2026-12-06T14:37:11Z 41 " + common_wake.MOVES + "b")
        os.makedirs(self.t + "/p/.conveyor")
        for name, text in (("p/.conveyor/project.json", "{}\n"), ("session", "s1 0\n")):
            with open(f"{self.t}/{name}", "w", encoding="utf-8") as f:
                f.write(text)
        run = subprocess.run(["bash", os.path.join(ROOT, "hooks/units-fetch.sh"), "foreman"], cwd=self.t + "/p",
                             env={**os.environ, "CONVEYOR_FOREMAN_DIR": self.t, "HOME": self.t},
                             capture_output=True, text=True, timeout=60, check=False)
        rows = [x.split("\t") for x in run.stdout.splitlines() if x.startswith("foreman\t")]
        self.assertEqual([r[-1] for r in rows], ["2026-12-06T14:37:11Z"], f"units-fetch.sh foreman: {run.stdout}{run.stderr}")
        # Bug caught (self-heals list, D2): /units (hooks/units.tsx) shows that row through foremanOf (hooks/sources.ts),
        # which could drop its last field and say only why no waiter runs. One node run of the real function: Node
        # strips the module's types, and a resolve hook gives its extensionless imports their .ts.
        shown = subprocess.run(["node", "--max-old-space-size=4096", "--no-warnings", "--input-type=module", "-e", FOREMAN_OF,
                                os.path.join(ROOT, "hooks/sources.ts"), json.dumps(rows[0][1:]), rows[0][1]],
                               capture_output=True, text=True, timeout=60, check=False)
        self.assertIn("watcher: down since 2026-12-06T14:37:11Z (", shown.stdout, f"foremanOf of {rows[0][1:]}: {shown.stderr}")
        # A new copy that did start (its "started from" line) ends that outage: the move no longer dates one.
        self.log("2026-12-06T14:37:11Z 41 " + common_wake.MOVES + "b", "2026-12-06T14:37:12Z 43 started from /v/b",
                 "2026-12-06T15:00:00Z 43 ended: the session ended")
        self.assertEqual(self.status()[0], "watcher: down since 2026-12-06T15:00:00Z; last poll ended "
                         "2026-12-06T14:37:11Z, took 2 s (alpha ok)", f"status of {self.t}")

    def test_down_since_while_no_poller_runs(self):
        # Bug caught (issue 3015): with no waiter, and so no poller, running, the status gave the last poll alone and no
        # way to tell how long the watcher had been down. Its watcher line now says since when: the waiter's end time.
        # The retry line after it, with no end line last, makes the read write an end line dated now: the time shown
        # must stay the first end of the outage, not move to that read.
        self.log("2026-12-06T14:37:00Z 41 started", "2026-12-06T14:37:11Z 41 ended: its hook was ended",
                 "2026-12-06T14:37:41Z 42 " + common_wake.REVIVE_TRY + "/v/abc (try 1 of 10)")
        self.assertEqual(self.status(),
                         ["watcher: down since 2026-12-06T14:37:11Z; last poll ended 2026-12-06T14:37:11Z, took 2 s (alpha ok)",
                          "waiter: starting again"], f"status of {self.t}")

    def test_down_since_while_a_held_waiter_leaves_the_poller_out(self):
        # Bug caught: a waiter that listens with watch-conveyor.sh left out (watchers.down names it) runs no poller, yet
        # the status said nothing of since when; it is down since watchers.down was written. Another watcher left out
        # does not stop the polls. The listening waiter is a sleep whose args name waiter.sh, as waiter_state reads them.
        w = subprocess.Popen([self.t + "/conveyor/foreman/waiter.sh", "60"], executable="sleep")
        self.addCleanup(w.wait)
        self.addCleanup(w.kill)
        with open(self.t + "/waiter.pid", "w", encoding="utf-8") as f:
            f.write(f"{w.pid} abc\n")
        with open(self.t + "/watchers.down", "w", encoding="utf-8") as f:
            f.write("watch-conveyor.sh\n")
        os.utime(self.t + "/watchers.down", (1796567831, 1796567831))
        self.assertEqual(self.status(), [("watcher: down since 2026-12-06T14:37:11Z; last poll ended 2026-12-06T14:37:11Z, "
                                          "took 2 s (alpha ok)"), "waiter: listening"], f"status of {self.t}")
        with open(self.t + "/watchers.down", "w", encoding="utf-8") as f:
            f.write("watch-limit.sh\n")
        self.assertEqual(self.status()[0], "watcher: last poll ended 2026-12-06T14:37:11Z, took 2 s (alpha ok)",
                         f"status of {self.t}")


if __name__ == "__main__":
    unittest.main()
