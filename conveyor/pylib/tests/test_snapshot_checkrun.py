# SPDX-License-Identifier: Apache-2.0
"""The check run the snapshot shows (release.checkrun(), pylib/snapshot/release.py) when two snapshots ask for it at
once: the progress command runs once; the counts of a running release's record (release.running()); and the closing
mark of an ended one whose run still holds the release lock (release.release()). Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_checkrun.py."""
# unit: conveyor/pylib/snapshot/release.py
import fcntl
import importlib
import json
import os
import shlex
import shutil
import subprocess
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
        self.f = type("F", (), {"main": self.d, "st": self.d, "cards": os.path.join(self.d, "cards"), "binpath": os.defpath,
                                "get": lambda _, k: {"progress": cmd} if k == "checks" else None})()

    def test_the_command_runs_on_the_snapshots_main_not_the_daemons(self):
        """Bug caught: in the state daemon the progress command ran on the daemon's environment, so a conveyor command
        in it (`control hold`) read the CONVEYOR_MAIN of the daemon (another checkout's state, or none) in place of the
        snapshot's. Here the process's own environment names another main, cards folder and PATH."""
        cmd = 'printf \'{"run": null, "m": "%s", "c": "%s", "p": "%s"}\' "$CONVEYOR_MAIN" "$CONVEYOR_CARDS" "$PATH"'
        with mock.patch.dict(os.environ, {"CONVEYOR_MAIN": "/elsewhere", "CONVEYOR_CARDS": "/elsewhere/cards", "PATH": "/elsewhere/bin"}), \
                mock.patch.object(release, "checkok", lambda s: s):
            got = release.progress(self.f, cmd)
        self.assertEqual(got, f'{{"run": null, "m": "{self.d}", "c": "{self.f.cards}", "p": "{os.defpath}"}}',
                         "the progress command did not run on the snapshot's main, cards folder and PATH alone")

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


class ReleaseDrafts(unittest.TestCase):
    def test_cached_main_hides_a_rewritten_draft(self):
        """A second writer can change the notes without changing the version list or main's head."""
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(st=d, state=os.path.join(d, "state"), o={"branch": "main"})
            os.mkdir(os.path.join(d, "release"))
            path = os.path.join(d, "release", "1.3.0.md")
            with mock.patch.object(release, "git", side_effect=["head", "", "tree"] * 2), \
                    mock.patch.object(release, "made", return_value={"head": "head"}) as made:
                with open(path, "w", encoding="utf-8") as draft:
                    draft.write("Old notes")
                before = release.releasemain(f)
                with open(path, "w", encoding="utf-8") as draft:
                    draft.write("New notes")
                after = release.releasemain(f)
            made.assert_called_once()
            self.assertEqual(after["drafts"], ["1.3.0"])
            self.assertNotEqual(before["draftRevisions"]["1.3.0"], after["draftRevisions"]["1.3.0"])


class ReleaseKeepsPrepCounts(unittest.TestCase):
    def test_a_release_that_reuses_the_prep_result_keeps_its_counts(self):
        """Bug caught: a release that took over release-prep's passed suite (suiteResult kept by relstart(),
        commands/release-prep.sh) had its record's counts replaced, while it ran, by suiteprog()'s raw counts from the
        prep's worktree logs: the one case judged flaky counted as a failure, and Pulse showed `1 failure`."""
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        rd = os.path.join(d, "cards", "release")
        for k, case in (("ok", "a.test.sh:t_one"), ("failed", "b.test.sh:t_flaky")):
            os.makedirs(os.path.join(rd, "wt.testlog", "cases", k))
            open(os.path.join(rd, "wt.testlog", "cases", k, case), "w").close()
        f = type("F", (), {"main": d, "cards": os.path.join(d, "cards"), "o": {"branch": "main"}, "get": lambda _, k: None})()
        r = {"kind": "release", "version": "1.2.0", "state": "running", "sha": "a" * 40, "suiteResult": "passed", "done": 2, "failed": 0,
             "cases": []}
        # The run is live: its lock is held, so release() reads the record as running (a free lock ends it as stopped).
        def read(rec):
            with open(os.path.join(rd, "run.json"), "w") as out:
                json.dump(rec, out)
            with open(os.path.join(rd, "lock"), "a") as held:
                fcntl.flock(held, fcntl.LOCK_EX)
                return release.release(f)

        got = read(r)
        self.assertEqual((got["done"], got["failed"], got["cases"]), (2, 0, []), "the reused result's counts were replaced by the worktree's raw counts")
        # Bug caught: the reused result dropped all of suiteprog()'s fields, so the Release panel lost its totals and its
        # Test files measure (relstart() copies no files of a passed prep). The flaky file's FAIL stays out of them.
        with open(os.path.join(rd, "wt.testlog", "suite.log"), "w") as log:
            log.write("TESTRUN cases=2\nTESTRUN files=2\n-- ok a.test.sh\n-- FAIL b.test.sh\n")
        got = read(r)
        self.assertEqual((got.get("of"), got.get("files")), (2, {"done": 2, "of": 2, "failed": []}), "the reused result lost the worktree's totals or test files")
        # A release running its own suite (no suiteResult: hoststart() deletes it) still counts from the worktree.
        own = read({k: v for k, v in r.items() if k != "suiteResult"})
        self.assertEqual((own["done"], own["failed"]), (2, 1), "a release's own suite is no longer counted from its worktree")


class ReleaseClosing(unittest.TestCase):
    def test_an_ended_run_that_still_holds_the_lock_is_closing(self):
        """Bug caught: once relcov() took the coverage mark out, the record was ended while release-prep still held the
        release lock to give back the box (hostfinish()); the snapshot read it as closed, and the Release panel enabled
        Release, which release-run then refused. Such a record must read closing, and not once the lock is free."""
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        rd = os.path.join(d, "cards", "release")
        os.makedirs(rd)
        f = type("F", (), {"main": d, "cards": os.path.join(d, "cards"), "o": {"branch": "main"}, "get": lambda _, k: None})()
        with open(os.path.join(rd, "run.json"), "w") as out:
            json.dump({"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "refused", "sha": "a" * 40,
                       "ended": "2026-12-01T10:00:00Z"}, out)
        with open(os.path.join(rd, "lock"), "a") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            self.assertIs(release.release(f).get("closing"), True, "an ended run whose process still holds the release lock reads as closed")
        self.assertNotIn("closing", release.release(f), "a run that let the lock go still reads as closing")

    def test_ended_run_with_pid_only_skips_flock_when_dead(self):
        """Self-heals entry hbceb99239604. Bug caught: an ended pre-upgrade record with pid but no started fell through
        to heldlock(), briefly taking the free release lock with flock so a concurrent release-run exited 2. When that
        pid is already gone, release() must never call flock; when alive and holding the lock it reads closing; when
        alive with a free lock (reused pid) it does not stick as closing."""
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        rd = os.path.join(d, "cards", "release")
        os.makedirs(rd)
        f = type("F", (), {"main": d, "cards": os.path.join(d, "cards"), "o": {"branch": "main"}, "get": lambda _, k: None})()
        gone = subprocess.Popen(["true"])
        gone.wait()

        def write(pid):
            with open(os.path.join(rd, "run.json"), "w", encoding="utf-8") as out:
                json.dump({"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "refused",
                           "sha": "a" * 40, "ended": "2026-12-01T10:00:00Z", "pid": pid}, out)

        write(gone.pid)
        with mock.patch.object(release.fcntl, "flock", side_effect=AssertionError("the snapshot took the release lock")):
            self.assertNotIn("closing", release.release(f), "a dead pid-only record still probed the release lock")
        write(os.getpid())
        with open(os.path.join(rd, "lock"), "a", encoding="utf-8") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            self.assertIs(release.release(f).get("closing"), True, "a live pid-only record holding the lock must read closing")
        self.assertNotIn("closing", release.release(f), "a reused live pid with a free lock must not read closing")

    def test_release_adds_area_labels_from_pack(self):
        """Bug caught (#4508 E3, E5): release() returned alone entries with no area field and ignored cases/files.failed
        when alone was empty; it also must reuse areaof() from conveyor/lib/areas.sh so unmatched root files keep other."""
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        rd = os.path.join(d, "cards", "release")
        os.makedirs(rd)
        pack = {
            "labels.areaPaths": {
                "paths": {
                    ".claude/scripts/": "area:board",
                    "conveyor/": "area:other-engine",
                    "conveyor/tests/": "area:engine/tests",
                },
                "other": "area:plugin",
            },
            "labels.areaPrefix": "area:",
        }
        f = type("F", (), {"main": d, "cards": os.path.join(d, "cards"), "o": {"branch": "main"},
                           "get": lambda _, k: pack.get(k)})()
        rec = {"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "failed", "sha": "a" * 40,
               "ended": "2026-12-01T10:00:00Z", "alone": [
                   {"case": ".claude/scripts/__tests__/a.test.mjs: one", "verdict": "failed", "line": "boom"},
                   {"case": "conveyor/tests/b.test.sh: two", "verdict": "failed", "line": "boom"},
                   {"case": "plain.test.sh: three", "verdict": "failed", "line": "boom"},
                   {"case": "conveyor/tests/c.test.sh: four", "verdict": "failed", "area": "Custom"},
               ]}
        with open(os.path.join(rd, "run.json"), "w", encoding="utf-8") as out:
            json.dump(rec, out)
        got = release.release(f)
        self.assertEqual([c.get("area") for c in got["alone"]], ["Board", "Engine", "Plugin", "Custom"])
        self.assertEqual(got["fileAreas"]["conveyor/tests/b.test.sh"], "Engine")
        self.assertEqual(got["fileAreas"]["plain.test.sh"], "Plugin")
        with open(os.path.join(rd, "run.json"), encoding="utf-8") as stored:
            self.assertNotIn("area", json.load(stored)["alone"][0], "release() must not mutate run.json")
        # relsuite release writes cases strings and files.failed with empty alone.
        rec2 = {"kind": "release", "step": "release", "version": "1.2.0", "state": "failed", "sha": "a" * 40,
                "ended": "2026-12-01T10:00:00Z", "alone": [], "cases": [".claude/scripts/__tests__/a.test.mjs: one"],
                "files": {"failed": [".claude/scripts/__tests__/a.test.mjs", "conveyor/tests/b.test.sh"]}}
        with open(os.path.join(rd, "run.json"), "w", encoding="utf-8") as out:
            json.dump(rec2, out)
        got2 = release.release(f)
        self.assertEqual(got2["fileAreas"], {".claude/scripts/__tests__/a.test.mjs": "Board", "conveyor/tests/b.test.sh": "Engine"})


if __name__ == "__main__":
    unittest.main()
