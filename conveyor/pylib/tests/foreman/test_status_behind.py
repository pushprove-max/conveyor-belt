# SPDX-License-Identifier: Apache-2.0
"""The "behind the card records" part of the belt line in `conveyor.sh foreman status` (watch_conveyor.status_belt(),
pylib/foreman/watch_conveyor.py) and its limit, facts.old_after() of facts.snapold(). Bug it catches: the status called
the snapshot behind as soon as a card record changed, also while a build of normal length ran, where the Board's Health
panel (oldMs, parts/health-snap.js) does not call it Old. Run by conveyor/unit/unit.sh when watch_conveyor.py or
facts.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/watch_conveyor.py
# unit: conveyor/pylib/snapshot/facts.py
import contextlib
import io
import json
import os
import shutil
import signal
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, common_wake, watch_conveyor, watch_jq
from pylib.foreman import watch_record as R
from pylib.snapshot import facts

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
NOW = 1796338200  # 2026-12-03T22:50:00Z
LIVE = "acme: 2 on the belt now, from loop.json and the card records"
BEHIND = LIVE + " (the snapshot, as of 2026-12-03T22:45:00Z, is behind the card records: it lists 1)"
# The status's limit with no measured build time: a minute (SNAPOLD, 30 s, + 30 s for the build; never under 60 s).
MINUTE = 60


def snap(age, p95):
    """A snapshot whose card records changed after its build began, with 2 cards running now and 1 on its belt."""
    s = {"snapshotAt": "2026-12-03T22:45:00Z", "recordsNewer": True, "controlNewer": False,
         "recordsNow": {"running": 2, "landed": 0}, "belt": [{"issue": 7, "step": "build", "title": "t"}],
         "health": {"snapshotBuildP95": p95}}
    if age is not None:
        s["snapshotAge"] = age
    return json.dumps(s)


def belt_line(rec, kept=0):
    with contextlib.redirect_stdout(io.StringIO()) as o:
        watch_conveyor.status_belt("acme", rec, NOW, kept)
    return o.getvalue().splitlines()[0]


class StatusBehind(unittest.TestCase):

    def test_live_summary_keeps_heals_count_and_no_tests_notice(self):
        data = json.loads(snap(0, 0))
        data.update(testSummary={"noTestsYet": True}, selfheals={"areas": [{"count": 2}, {"count": 3}]})
        with contextlib.redirect_stdout(io.StringIO()) as out:
            watch_conveyor.status_belt("acme", json.dumps(data), NOW, 0)
        self.assertIn("no tests yet", out.getvalue())
        self.assertIn("self-heals list: 5 finding", out.getvalue())

    def test_status_explains_why_no_tests_ran(self):
        data = json.loads(snap(0, 0))
        data["tests"] = {"noTestsYet": True}
        self.assertIn("no tests yet", belt_line(json.dumps(data)))

    # Bug it catches (#2985): a build of p95 102 s called behind during the capped cooldown and next build, while the
    # Health panel shows no Old there, or not called behind just past it (a ">=" in place of ">", or a limit too long).
    def test_measured_build_time_moves_the_limit(self):
        lim = facts.snapold() + 2 * 102 + 300
        self.assertEqual(belt_line(snap(lim, 102)), LIVE)
        self.assertEqual(belt_line(snap(lim + 0.001, 102)), BEHIND)

    # Bug it catches: with no measured build time (fewer than 5 builds: snapshotBuildP95 null, or a health record
    # with none) the limit is not the Health panel's default, a minute: behind at it, or not behind just past it.
    def test_no_build_time_takes_the_default_minute(self):
        for p95 in (None, "102", 0):
            with self.subTest(p95=p95):
                self.assertEqual(belt_line(snap(MINUTE, p95)), LIVE)
                self.assertEqual(belt_line(snap(MINUTE + 0.001, p95)), BEHIND)

    # Bug it catches: a snapshot of no known age (an older engine's, an odd snapshotAge, or a kept one whose time since
    # its read does not read) losing the behind part.
    def test_unknown_age_stays_behind(self):
        for age, kept in ((None, 0), ("150", 0), (150, None)):
            with self.subTest(age=age, kept=kept):
                self.assertEqual(belt_line(snap(age, 102), kept), BEHIND)

    # Bug it catches: a SNAPOLD that does not read crashing the status, or saying nothing; or the limit then ignoring
    # the measured build time and rest, as the Health panel did on the Board's poll
    # with no snapshotEvery.
    def test_snapold_that_does_not_read_is_said(self):
        for age, line in ((504, LIVE), (504.001, BEHIND)):
            with self.subTest(age=age), mock.patch.object(watch_conveyor, "snapold", side_effect=ValueError("snapshot.sh:34: SNAPOLD=x")), \
                    contextlib.redirect_stdout(io.StringIO()) as o:
                watch_conveyor.status_belt("acme", snap(age, 102), NOW, 0)
            self.assertEqual(o.getvalue().splitlines()[:2],
                             ["acme: the snapshot's age limit does not read: snapshot.sh:34: SNAPOLD=x", line])


class StatusAnswered(unittest.TestCase):

    # #3041. Bug it catches: a card whose decision `decide` answered (its belt row answered, snapprint()) still showed
    # as "waits for your decision" until its own process wrote the start line. A card still asking keeps that text, one
    # that a kept snapshot's needsYou.asks does not hold too (picked after that build: recordsNow's started).
    def test_answered_card_resumes(self):
        s = {"snapshotAt": "2026-12-03T22:45:00Z", "recordsNewer": False,
             "belt": [{"card": "c7", "issue": 7, "step": "decision", "title": "t", "answered": True},
                      {"card": "c8", "issue": 8, "step": "decision", "title": "u", "fromRecords": True}],
             "needsYou": {"asks": []}}
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_belt("acme", json.dumps(s), NOW, 0)
        rows = [x for x in o.getvalue().splitlines() if x.startswith("  #")]
        self.assertEqual([x.split(" ? ")[0] for x in rows], ["  #7 answered, resumes", "  #8 waits for your decision"], o.getvalue())


class StatusUnknown(unittest.TestCase):
    """The status says what its snapshot cannot show, in place of a line it leaves out."""
    OPEN = "held: unknown, the open issues could not be read"
    CTL = "the control record changed after the snapshot (as of 2026-12-03T22:45:00Z): its pinned and now lines can be behind"

    def lines(self, **top):
        s = {"snapshotAt": "2026-12-03T22:45:00Z", "recordsNewer": False, "controlNewer": False, "belt": [], "open": {"held": []},
             "control": {"now": []}} | top
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_belt("acme", json.dumps(s), NOW, 0)
        return o.getvalue().splitlines()

    # Bug it catches: with the GitHub issue list not read (open null) the status printed no held line and no word that
    # the open issues could not be read, so a held issue looked released.
    def test_open_issues_not_read_is_said(self):
        self.assertIn(self.OPEN, self.lines(open=None))
        self.assertNotIn(self.OPEN, self.lines())

    # Bug it catches: after `control now <card>`, a status read from the kept snapshot built before it printed no now
    # line and no word that the control record changed since, so the card looked not added.
    def test_control_change_since_is_said(self):
        self.assertIn(self.CTL, self.lines(controlNewer=True))
        self.assertNotIn(self.CTL, self.lines())


class StatusKeptSnapshot(unittest.TestCase):
    """status_snap() then status_belt(), as status_one() calls them, with the new read failed or not."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        self.addCleanup(setattr, common, "FD", common.FD)
        common.FD, self.errf = self.t, self.t + "/err"
        # The tests' clock (R.now_of()), at NOW until an ask moves it.
        env = mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_NOW": str(NOW)})
        env.start()
        self.addCleanup(env.stop)

    def status(self, ask_rc, rec, kept_at=None):
        if kept_at is not None:
            p = f"{self.t}/conveyor-snapshot-acme.json"
            with open(p, "w", encoding="utf-8") as f:
                f.write(rec + "\n")
            os.utime(p, (kept_at, kept_at))
        with mock.patch.object(R, "ask", return_value=(ask_rc, rec if ask_rc == 0 else "")), \
                contextlib.redirect_stdout(io.StringIO()) as o:
            got, kept, now, _stale = watch_conveyor.status_snap("acme", "main", self.errf)
            watch_conveyor.status_belt("acme", got, now, kept)
        return next(x for x in o.getvalue().splitlines() if x.startswith(LIVE))

    # Bug it catches: a new read failed and the status shows the snapshot kept 5 minutes ago,
    # read then at 55 s; it is now 355 s old, but its age at that read (under the minute) left out the behind part.
    def test_kept_snapshot_counts_the_time_since_its_read(self):
        self.assertEqual(self.status(1, snap(55, None), kept_at=NOW - 300), BEHIND)

    # Bug it catches: a kept snapshot read just now called behind on its fallback alone, inside its limit.
    def test_kept_snapshot_read_now_is_inside_the_limit(self):
        self.assertEqual(self.status(1, snap(55, None), kept_at=NOW), LIVE)

    # Bug it catches: a snapshot read now aged by its own kept file's time (the file it is written to then).
    def test_snapshot_read_now_counts_no_time_since(self):
        self.assertEqual(self.status(0, snap(55, None)), LIVE)


class StatusClock(unittest.TestCase):
    """`conveyor.sh foreman status` (watch_conveyor.status()) of one project whose snapshot ask takes 45 s (the test
    clock moved on in the ask, as the ask's limit, ASK_LIMIT, can take): each age is from the clock after the read."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (R, "KINDS"), (R, "PROBLEMS"), (R, "SEEN"), (R, "RECS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        self.addCleanup(signal.signal, signal.SIGTERM, signal.getsignal(signal.SIGTERM))
        # What watch_conveyor.setup() sets at the watcher's start, the Foreman folder an empty one.
        common.FD, R.SEEN, R.RECS = self.t, self.t + "/conveyor-reported.txt", [("acme", "main")]
        R.KINDS, R.PROBLEMS = CODE + "/../.claude/scripts/dashboard_needs.json", watch_jq.problems()
        env = mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_NOW": str(NOW)})
        env.start()
        self.addCleanup(env.stop)

    def status(self, ask_rc, rec):
        def ask(*_a, **_k):
            os.environ["CONVEYOR_FOREMAN_NOW"] = str(NOW + 45)
            return ask_rc, rec if ask_rc == 0 else ""
        with mock.patch.object(R, "ask", side_effect=ask), mock.patch.object(common_wake, "recheck", lambda _r, _m, rec, _s, **_k: rec), \
                mock.patch.object(common_wake, "status_tail"), contextlib.redirect_stdout(io.StringIO()) as o:
            self.assertEqual(watch_conveyor.status("acme"), 0)
        return o.getvalue().splitlines()

    # Bug it catches (#2985): a new read that failed after its 45 s limit, the snapshot kept 2 s before status started
    # and 55 s old at its read: it is 102 s old, past the minute, but the age from the clock before the ask (57 s) left
    # out the behind part.
    def test_kept_snapshot_counts_the_asks_time(self):
        p = f"{self.t}/conveyor-snapshot-acme.json"
        with open(p, "w", encoding="utf-8") as fh:
            fh.write(snap(55, None) + "\n")
        os.utime(p, (NOW - 2, NOW - 2))
        self.assertIn(BEHIND, self.status(124, ""))

    # Bug it catches: an answer `decide` took 30 s before status started, read 45 s into the status, shown as taken
    # 30 s ago ("0m ago") in place of 75 s ago ("1m ago").
    def test_answered_age_is_from_the_read(self):
        s = {"snapshotAt": "2026-12-03T22:49:00Z", "recordsNewer": False, "needsYou": {"asks": []},
             "belt": [{"card": "c7", "issue": 7, "step": "decision", "title": "t", "answered": True, "answeredAt": "2026-12-03T22:49:30Z"}]}
        rows = [x.split(" ? ")[0] for x in self.status(0, json.dumps(s)) if x.startswith("  #7")]
        self.assertEqual(rows, ["  #7 answered 1m ago, resumes"])


class SnapOld(unittest.TestCase):

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)

    def read(self, text):
        p = self.t + "/snapshot.sh"
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)
        return facts.snapold(p)

    # Bug it catches: the status's period not the one the engine's refresh (snapdue(), commands/snapshot.sh) reads.
    def test_reads_the_engines_file(self):
        self.assertIsInstance(facts.snapold(), int)
        self.assertEqual(self.read('# the kept snapshot is SNAPOLD seconds old\nKEPT=$ST/x SNAPOLD=45 SNAPGAP=5\n'
                                   'snapdue() { ! p_newer "$KEPT" "$SNAPOLD"; }\n'), 45)

    # Bug it catches: a file that sets SNAPOLD in no shape the reader knows read as some number.
    def test_refuses_what_it_does_not_know(self):
        for text, said in (("X=1\n", "set 0 times"), ("SNAPOLD=30\nSNAPOLD=60\n", "set 2 times, not once (lines [1, 2])"),
                           ("A=1\nSNAPOLD=30s\n", "snapshot.sh:2: SNAPOLD=30s is not"), ("SNAPOLD=0\n", ":1: SNAPOLD=0 is not"),
                           ('SNAPOLD="$X"\n', ':1: SNAPOLD="$X" is not')):
            with self.subTest(text=text):
                with self.assertRaises(ValueError) as e:
                    self.read(text)
                self.assertIn(said, str(e.exception))


class OldAfterTwin(unittest.TestCase):

    # Bug it catches: old_after() and the Health panel's oldMs() giving two limits. A run of the page's own file under
    # node, as the JS function cannot be called from Python.
    def test_same_values_as_the_health_panel(self):
        cases = [[30, 24], [60, 168], [30, 102], [300, 4], [30, None], [None, 168], [0, 168], [10, None], ["300", 168], [60, -5]]
        js = ("const fs=require('fs');let m;new Function('window',fs.readFileSync(process.argv[1],'utf8'))"
              "({DASH_APP:{part:(n,f)=>{m=f({});}}});"
              "console.log(JSON.stringify(JSON.parse(process.argv[2]).map(([e,p])=>m.oldMs(e,p)/1000)))")
        out = subprocess.run(["node", "-e", js, os.path.join(CODE, "..", ".claude", "dashboard", "parts", "health-snap.js"),
                              json.dumps(cases)], capture_output=True, text=True, timeout=60, check=True).stdout
        self.assertEqual([facts.old_after(e, p) for e, p in cases], json.loads(out), cases)


if __name__ == "__main__":
    unittest.main()
