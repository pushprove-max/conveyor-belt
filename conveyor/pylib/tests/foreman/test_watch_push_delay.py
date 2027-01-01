# SPDX-License-Identifier: Apache-2.0
"""The Foreman's wakes for a push that runs too long and for landed work that waits while pushes fail (health's pushSlow
and pushLate, pylib/snapshot/health.py and healthrun.py; watch_jq.py; watch_record.keepkeys()): each case builds the real
snapshot of a project at a time and gives it to a real poll of the watcher. Run by conveyor/unit/unit.sh when a module
named below changes, or alone: python3 conveyor/pylib/tests/foreman/test_watch_push_delay.py."""
# unit: conveyor/pylib/snapshot/health.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/acts.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/foreman/common.py
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/foreman/lib.sh
import calendar
import fcntl
import importlib
import json
import os
import sys
import tempfile
import time
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
asmfix = importlib.import_module("pylib.tests.asmfix")
acts = importlib.import_module("pylib.snapshot.acts")
views = importlib.import_module("pylib.views")
common = importlib.import_module("pylib.foreman.common")
delivery = importlib.import_module("pylib.foreman.delivery")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
watch_conveyor = importlib.import_module("pylib.foreman.watch_conveyor")
R = importlib.import_module("pylib.foreman.watch_record")
KINDS = os.path.join(os.path.dirname(CODE), ".claude", "scripts", "dashboard_needs.json")
START = calendar.timegm((2026, 11, 10, 6, 0, 0))  # when the push starts, and when the oldest landing landed
FIX = "c20261110T053000-ex-0"
with open(os.path.join(CODE, "lib", "paths.sh"), encoding="utf-8") as _fh:
    BATCHWAIT, BATCHFIX = (x.rstrip().split("=", 1)[1][1:-1] for x in _fh if x.startswith(("PUSHBATCHWAIT=", "PUSHBATCHFIX=")))


def iso(minutes):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(START + minutes * 60))


class PushDelay(unittest.TestCase):
    """A project whose main has a landing not pushed (issue 4) and, after it, a commit that changes a.test.sh."""

    @classmethod
    def setUpClass(cls):
        td = tempfile.TemporaryDirectory()
        cls.addClassCleanup(td.cleanup)
        cls.st, cls.args = asmfix.fixture(td.name)
        cls.main = os.path.join(td.name, "main")
        git = asmfix.snapfix.gitdo
        git(cls.main, "remote", "add", "origin", "https://example.com/example/ex.git")
        git(cls.main, "update-ref", "refs/remotes/origin/main", git(cls.main, "rev-parse", "HEAD"))

        def commit(name):
            asmfix.write(os.path.join(cls.main, name), name)
            git(cls.main, "add", name)
            git(cls.main, "commit", "-qm", name)
            return git(cls.main, "rev-parse", "HEAD")
        cls.sha, cls.later = commit("src.txt"), commit("a.test.sh")
        cls.lines = [asmfix.line(asmfix.LANDED, 4, "picked", "01:00:00", title="four"),
                     asmfix.line(asmfix.LANDED, 4, "landed", "06:00:00", sha=cls.sha, product=True)]

    def setUp(self):
        asmfix.putback(self)
        td = tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        self.pend = os.path.join(td.name, "pending")
        os.makedirs(self.pend)
        for mod, attr, val in ((common, "FD", td.name), (common, "PENDING", self.pend), (R, "SEEN", td.name + "/reported.txt"),
                               (R, "HELDF", td.name + "/held.txt"), (R, "KINDS", KINDS), (R, "RECS", [("ex", self.main)]),
                               (R, "PROBLEMS", watch_jq.problems())):
            p = mock.patch.object(mod, attr, val)
            p.start()
            self.addCleanup(p.stop)
        self.asked = set()
        self.pack()
        self.control(push=True)
        self.records()
        for name in ("pushing", "pushwait", "mainred.json"):
            if os.path.exists(os.path.join(self.st, name)):
                os.unlink(os.path.join(self.st, name))

    def pack(self, **tunables):
        asmfix.write(os.path.join(self.main, ".conveyor", "project.json"), json.dumps({**asmfix.PACK, "tunables": tunables}))

    def control(self, **rules):
        asmfix.write(os.path.join(self.st, "control.json"), json.dumps({"rules": rules}))

    def records(self, *more):
        asmfix.write(os.path.join(self.st, "cards.jsonl"), "\n".join([*self.lines, *more]) + "\n")

    def cardlines(self):
        with open(os.path.join(self.st, "cards.jsonl"), encoding="utf-8") as fh:
            return fh.read().splitlines()

    def pushing(self, stage="tests", pid=None, **kw):
        asmfix.write(os.path.join(self.st, "pushing"), json.dumps(
            {"pid": pid or os.getpid(), "since": iso(1), "started": iso(0), "sha": self.sha, "stage": stage, "base": [], **kw}))

    def failed(self, *at):
        """A failed push of the landing at each of the minutes, the last a stopped one."""
        why = [{"result": "fail", "kind": "check", "check": "a.test.sh", "failedChecks": ["a.test.sh", "b.test.sh"]},
               {"result": "stopped", "reason": "the Foreman stopped it:\n its fix is on main"}]
        self.records(*(asmfix.line(asmfix.LANDED, 4, "push", iso(m)[11:19], sha=self.sha, **w) for m, w in zip(at, why, strict=False)))

    def waits(self, held):
        """The push worker's record of why it holds the push."""
        asmfix.write(os.path.join(self.st, "pushwait"), json.dumps(
            {"pid": 1, "at": iso(59), "sha": self.sha, "held": held, "turns": 4}))

    def argsat(self, minutes):
        return [*(a for a in self.args if not a.startswith("now=")), f"now={START + minutes * 60}",
                f"pushbatchwait={BATCHWAIT}", f"pushbatchfix={BATCHFIX}"]

    def built(self, minutes):
        rc, snap, err = asmfix.run_in(self.st, self.argsat(minutes))
        self.assertEqual(rc, 0, err)
        return snap

    def queue(self, minutes, snap=None):
        """One poll of the watcher, minutes after START, given the snapshot built then or snap: its wakes stay pending."""
        now = START + minutes * 60
        snap = snap or self.built(minutes)

        def ask(_repo, _main, *a, **_kw):
            self.asked.add(a[0])
            return (0, snap.rstrip("\n")) if a[0] == "snapshot" else (0, json.dumps(json.loads(snap)["health"]))
        with mock.patch.object(R, "ask", side_effect=ask), mock.patch.object(watch_conveyor, "ended", return_value=False):
            watch_conveyor.Poll(now).run()

    def poll(self, minutes, snap=None):
        """The late-push lines of each wake that queue() puts in pending, which are then taken out."""
        self.queue(minutes, snap)
        out = []
        for name in sorted(os.listdir(self.pend)):
            if name.endswith(".wake"):
                with open(os.path.join(self.pend, name), encoding="utf-8") as fh:
                    got = [x for x in fh.read().split("\n") if "a push has run for" in x or "is not pushed; " in x]
                out += [got] if got else []
            os.unlink(os.path.join(self.pend, name))
        return out

    def due(self, minutes):
        """Which of the minutes queue a late-push wake, each exactly one wake of one line."""
        got = [(m, self.poll(m)) for m in minutes]
        for m, w in got:
            self.assertIn([len(x) for x in w], ([], [1]), f"minute {m}: {w}")
        return [m for m, w in got if w]

    def test_slow_push_wakes_once_at_each_limit_in_any_stage(self):
        # Bug it catches: a push that ran on gave no wake, or gave one at each poll or at each new stage.
        got = []
        for m, stage in ((19, "worktree"), (20, "tests"), (21, "search"), (39, "ready"), (40, "hook"), (41, "ended")):
            self.pushing(stage)
            got += [m] if self.poll(m) else []
        self.assertEqual(got, [20, 40])
        # The wake is decided from the two reads alone: no other command, so no test run and no model call.
        self.assertLessEqual(self.asked, {"snapshot", "health"})

    def test_the_snapshot_carries_the_push_id(self):
        # Bug it catches: the snapshot's push had no id, so the Foreman could not name the push it looked at to push-stop.
        self.pushing(job="41.17")
        self.assertEqual(json.loads(self.built(1))["health"]["pushing"]["job"], "41.17")

    def test_slow_push_names_its_files_commits_and_fixes(self):
        # Bug it catches: the wake left out what the Foreman must know to judge the push: a failed file with a later
        # commit, one with an open fix card and one that nothing works on read alike.
        self.records(asmfix.line(FIX, 0, "picked", "05:30:00", title="Main is red"),
                     asmfix.line(FIX, 0, "start", "05:31:00", of="build"))
        asmfix.write(os.path.join(self.st, "mainred.json"), json.dumps(
            {"reds": [{"sha": self.sha, "card": FIX, "cases": [{"case": "b", "file": "b.test.sh"}]}]}))
        files = ["a.test.sh", "b.test.sh", "c.test.sh"]
        self.pushing(files={"chosen": [*files, "d.test.sh", "e.test.sh"], "done": files, "failed": files,
                            "running": ["d.test.sh", "e.test.sh"], "skipped": 0})
        [[line]] = self.poll(20)
        for want in (f"for 20 minutes: commit {self.sha[:12]}, stage tests; running d.test.sh, e.test.sh;",
                     f"a.test.sh (later commit {self.later[:12]})", f"b.test.sh (fix card {FIX}, build)",
                     "c.test.sh (no later commit or fix card)", "2 commit(s) not pushed (#4)"):
            self.assertIn(want, line)

    def test_slow_push_names_no_running_file_while_it_waits_for_a_slot(self):
        # Bug it catches: the first chosen file read as running while the run still waited for a test slot.
        self.pushing(files={"chosen": ["d.test.sh"], "done": [], "failed": [], "running": [], "skipped": 0})
        [[line]] = self.poll(20)
        self.assertIn("stage tests; its record names no running test file; failed files: none recorded;", line)

    def test_slow_push_names_a_fix_card_not_picked_yet(self):
        # Bug it catches: a queued fix that no card has picked has no issue, and the snapshot stopped with a KeyError.
        asmfix.write(os.path.join(self.st, "mainred.json"), json.dumps(
            {"reds": [{"sha": self.sha, "card": None, "cases": [{"case": "b", "file": "b.test.sh"}]}]}))
        self.pushing(files={"chosen": ["b.test.sh"], "done": ["b.test.sh"], "failed": ["b.test.sh"], "running": [], "skipped": 0})
        [[line]] = self.poll(20)
        self.assertIn("b.test.sh (fix card not picked yet)", line)

    def test_slow_push_names_a_later_commit_of_a_linked_file(self):
        # Bug it catches: a commit that corrects a source file linked to the failed test, and not the test itself, read as
        # no later commit. The push record links the file of c, main-red the file of b; nothing links one to d.
        # The later commit changes a.test.sh alone, so it stands for the linked source here.
        asmfix.write(os.path.join(self.st, "mainred.json"), json.dumps({"reds": [
            {"sha": self.sha, "card": None, "cases": [{"case": "b", "file": "b.test.sh", "links": {"a.test.sh": ["b.test.sh"]}}]}]}))
        files = ["b.test.sh", "c.test.sh", "d.test.sh"]
        self.pushing(files={"chosen": files, "done": files, "failed": files, "running": [], "skipped": 0,
                            "links": {"b.test.sh": [], "c.test.sh": [":(top,glob)a.*"], "d.test.sh": []}})
        [[line]] = self.poll(20)
        for want in (f"b.test.sh (later commit {self.later[:12]}; fix card not picked yet)",
                     f"c.test.sh (later commit {self.later[:12]})", "d.test.sh (no later commit or fix card)"):
            self.assertIn(want, line)

    def test_slow_push_tells_long_file_names_apart(self):
        # Bug it catches: main-red was matched by a test file's first 100 characters, so the commit and the fix card of
        # one failed file were credited to another one in the same long folder. a.test.sh stands for the linked source.
        first, second = (f"{'deep/' * 24}{x}.test.sh" for x in ("first", "second"))
        self.assertEqual(first[:100], second[:100])
        asmfix.write(os.path.join(self.st, "mainred.json"), json.dumps({"reds": [
            {"sha": self.sha, "card": None, "cases": [{"case": "x", "file": first, "links": {"a.test.sh": [first]}}]}]}))
        files = [first, second]
        self.pushing("retry", files={"chosen": files, "done": [], "failed": files, "now": second})
        [[line]] = self.poll(20)
        self.assertIn(f"failed files: {first} (later commit {self.later[:12]}; fix card not picked yet), "
                      f"{second} (no later commit or fix card); waiting", line)

    def test_slow_push_names_failed_files_that_run_again(self):
        # Bug it catches: the retry stage moves the failed files to chosen, so the wake said that none had failed.
        self.pushing("retry", files={"chosen": ["a.test.sh", "b.test.sh"], "done": ["a.test.sh"], "failed": [], "now": "b.test.sh"})
        [[line]] = self.poll(20)
        self.assertIn("running b.test.sh; failed files: b.test.sh (no later commit or fix card); waiting", line)

    def test_a_dead_push_is_not_slow(self):
        # Bug it catches: the record that a killed push left behind woke the Foreman for a push that no longer runs.
        self.pushing(pid=2 ** 22 + 7)
        self.assertEqual(self.due((20, 40)), [])

    def test_an_older_snapshot_repeats_no_slow_push_wake(self):
        # Bug it catches: after the 40-minute wake, a snapshot kept from minute 39 dropped that key and gave the
        # 20-minute wake again.
        self.pushing()
        self.assertEqual(self.due((20, 40, 39, 41)), [20, 40])

    def test_a_kept_snapshot_gives_both_wakes_as_of_now(self):
        # Bug it catches: a read of a kept snapshot takes the push of now (endedrows()), but kept pushSlow and pushLate
        # of its build, so a push slow since then gave no wake until the next build. Bug it catches too: one wake file held
        # both, so the waiter could not relay them in two turns.
        kept = json.loads(self.built(5))
        self.failed(10, 30)
        self.pushing()
        lines = views.health(views.records("".join(x + "\n" for x in self.cardlines()).encode()))
        now = acts.endedrows(lines, self.st, kept, {"ended": [], "endClosed": []}, self.argsat(60))["pushNow"]
        snap = json.dumps({**kept, "health": {**kept["health"], **now}})
        [[late], [slow]] = sorted(self.poll(60, snap))
        self.assertIn("a push has run for 60 minutes", slow)
        self.assertIn("landed 60 minutes ago", late)
        self.assertEqual(self.poll(60, snap), [])

    def test_two_due_wakes_each_get_a_turn_when_the_push_ends_first(self):
        # Bug it catches: two late wakes due in one Foreman turn were relayed together in the next one; and the second,
        # left for the next poll, was lost when the push went through before that poll.
        home = os.path.dirname(self.pend)
        asmfix.write(os.path.join(home, "session"), "s1\n")
        env = {"HOME": home, "XDG_CONFIG_HOME": home, "XDG_DATA_HOME": home, "XDG_STATE_HOME": home, "CONVEYOR_FOREMAN_ASK": "exit 1"}
        # Bugs it catches too: with names random after the second, the newer wake could go first (mkstemp's names fall here,
        # so they sort the two the wrong way round); and the blocked wake of a project named like a late one waited.
        self.failed(10, 30)
        self.pushing()
        with mock.patch.object(common.tempfile, "_get_candidate_names", return_value=iter(["zz", "yy", "xx", "ww"])):
            self.queue(60)
        common.pending_put(watch_conveyor.wake(["Work: slow push\tblocked:c4\tblocked\t#4\t#4 is blocked: no build"]))
        # The push goes through: its failed pushes stay in the records, and neither wake is due at the next poll.
        os.unlink(os.path.join(self.st, "pushing"))
        self.records(*self.cardlines()[len(self.lines):], asmfix.line(asmfix.LANDED, 4, "pushed", "07:00:30", sha=self.sha))
        git = asmfix.snapfix.gitdo
        self.addCleanup(git, self.main, "update-ref", "refs/remotes/origin/main", git(self.main, "rev-parse", "refs/remotes/origin/main"))
        git(self.main, "update-ref", "refs/remotes/origin/main", self.later)
        self.assertIsNone(json.loads(self.built(61))["health"]["pushLate"])
        self.queue(61)
        turns = []
        with mock.patch.dict(os.environ, env), mock.patch.object(common, "MARK", os.path.join(home, "session")), \
                mock.patch.object(common, "CONVEYOR_MAIN", self.main):
            # The real waiter (--pending) picks the wakes of each turn.
            while got := delivery.batch("s1"):
                turns.append([x in got["text"] for x in ("a push has run for 60 minutes", "landed 60 minutes ago", "#4 is blocked")])
                delivery.settle("s1", got["files"])
                self.assertLess(len(turns), 4, "a settled wake came back")
        # The slow push's wake was put first. The blocked card's wake waits for neither.
        self.assertEqual(turns, [[True, False, True], [False, True, False]])

    def test_limits_come_from_the_pack(self):
        # Bug it catches: a project's own limits were ignored for the defaults.
        self.pack(pushSlowMin=5, pushWaitMin=30)
        self.pushing()
        self.assertEqual(self.due((4, 5, 9, 10)), [5, 10])
        os.unlink(os.path.join(self.st, "pushing"))
        self.failed(10, 20)
        self.assertEqual(self.due((29, 30, 59, 60)), [30, 60])

    def test_landed_work_wakes_at_each_limit_and_names_the_pushes(self):
        # Bug it catches: landed work waited behind failing pushes with no wake, or the wake left out a push or why it failed.
        self.failed(10, 30)
        self.assertEqual(self.poll(59), [])
        [[line]] = self.poll(60)
        for want in (f"#4 landed 60 minutes ago as {self.sha[:12]} and is not pushed; 2 pushes failed or were stopped",
                     f"{iso(10)} of {self.sha[:12]}: a.test.sh, b.test.sh failed",
                     f"{iso(30)} of {self.sha[:12]}: stopped: the Foreman stopped it: its fix is on main"):
            self.assertIn(want, line)
        self.assertEqual(self.due((61, 119, 120, 121)), [120])

    def test_landed_work_repeats_an_interval_after_a_late_second_failure(self):
        # Bug it catches: a second failure at minute 100 woke then and again at 120, not one interval later.
        self.failed(10, 100)
        self.assertEqual(self.due((99, 100, 120, 159, 160)), [100, 160])

    def test_one_failed_push_is_no_late_landing(self):
        # Bug it catches: one failure, which the loop tries again by itself, woke the Foreman.
        self.failed(10)
        self.assertEqual(self.due((60, 120)), [])

    def test_owner_hold_gives_no_wake(self):
        # Bug it catches: the owner turned automatic pushes off, and the wake still asked why nothing was pushed.
        self.failed(10, 30)
        self.control(push=False)
        self.assertEqual(self.due((60,)), [])
        self.control(push=True)
        self.assertEqual(self.due((61,)), [61])

    def test_batch_hold_gives_no_wake(self):
        # Bug it catches: a push that waits for its combined test run to be due, or for the fix of a check that failed in
        # that run, was reported as late.
        self.failed(10, 30)
        self.control(push=True, pushbatch=True)
        for m, held in ((60, BATCHWAIT), (61, BATCHFIX)):
            self.waits(held)
            self.assertEqual(self.due((m,)), [], held)
        # The wait between two tries of a failed push is no hold of that rule: the wake comes.
        self.waits("its last push failed; the next try waits for the pack's pushRetry time")
        self.assertEqual(self.due((62,)), [62])

    def test_release_hold_gives_no_wake_and_repeats_none(self):
        # Bug it catches: a release run that holds each push woke the Foreman, or its hold, once ended, gave the
        # wake of the same interval a second time.
        self.failed(10, 30)
        self.assertEqual(self.due((60,)), [60])
        with open(os.path.join(self.st, "release.hold"), "a", encoding="utf-8") as fh:
            fcntl.flock(fh, fcntl.LOCK_EX)
            self.assertEqual(self.due((70, 120)), [])
        self.assertEqual(self.due((121, 122)), [121])
        with open(os.path.join(self.st, "release.hold"), "a", encoding="utf-8") as fh:
            fcntl.flock(fh, fcntl.LOCK_EX)
            self.assertEqual(self.due((130,)), [])
        self.assertEqual(self.due((131,)), [])


if __name__ == "__main__":
    unittest.main()
