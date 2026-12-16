# SPDX-License-Identifier: Apache-2.0
"""pylib/claim/settle.py: the merge of a card's change onto main at its landing claim (settle(), lib/claim.sh).
Run by conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_claim_settle.py."""
# unit: conveyor/pylib/claim/settle.py
# unit: conveyor/pylib/claim/__main__.py
# unit: conveyor/pylib/diffid.py
import contextlib
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
settle = importlib.import_module("pylib.claim.settle")
locks = importlib.import_module("pylib.locks")
daemon = importlib.import_module("pylib.daemon")

WAIT = 10  # seconds a thread is waited for at most, so a lock the merge waits on fails the case rather than hangs it
NINE = [f"l{n}" for n in range(1, 10)]
# git with no host configuration, and a name for its commits.
GITENV = {"GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_AUTHOR_NAME": "t",
          "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"}


class Card(unittest.TestCase):
    """A card's worktree, wt, on its base commit; main (onto) one commit past it."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        env = mock.patch.dict(os.environ, GITENV)
        env.start()
        self.addCleanup(env.stop)
        self.cards = tmp.name
        self.wt = self.worktree("c7")

    def git(self, wt, *args):
        return subprocess.run(["git", "-C", wt, *args], capture_output=True, text=True, check=True).stdout.strip()

    def put(self, wt, name, lines):
        with open(os.path.join(wt, name), "w", encoding="utf-8") as f:
            f.write("".join(x + "\n" for x in lines))

    def worktree(self, name):
        wt = os.path.join(self.cards, name)
        os.makedirs(wt)
        self.git(wt, "init", "-q")
        self.put(wt, "a.txt", NINE)
        self.put(wt, "a.test.sh", ["t1", "t2"])
        self.git(wt, "add", "-A")
        self.git(wt, "commit", "-qm", "base")
        return wt

    def moves(self, wt, main, card):
        """main's edit committed (onto), the worktree back on its base with the card's edit staged: (onto, base)."""
        base = self.git(wt, "rev-parse", "HEAD")
        for name, lines in main.items():
            self.put(wt, name, lines)
        self.git(wt, "commit", "-qam", "main moves")
        onto = self.git(wt, "rev-parse", "HEAD")
        self.git(wt, "reset", "-q", "--hard", base)
        for name, lines in card.items():
            self.put(wt, name, lines)
        self.git(wt, "add", "-A")
        return onto, base

    def move(self, wt, onto, base):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = settle.main([self.cards, "move", wt, onto, base])
        return rc, out.getvalue()

    def staged(self, wt, name):
        return self.git(wt, "show", f":{name}").split("\n")

    def conflict(self, wt, more=()):
        """Main and the card both change l4 of a.txt, the card adding the lines more at its end: (onto, base)."""
        return self.moves(wt, {"a.txt": [*NINE[:3], "main4", *NINE[4:]]}, {"a.txt": [*NINE[:3], "seven", *NINE[4:], *more]})

    def ready(self, wt, record=None):
        """<wt>.ready written as record, or read back when record is None."""
        if record is None:
            with open(wt + ".ready", encoding="utf-8") as f:
                return json.load(f)
        with open(wt + ".ready", "w", encoding="utf-8") as f:
            json.dump(record, f)
        return record

    def contended(self, lock, call):
        """call() run in a thread while this case holds the lock on the file lock, as the other writer (tested(),
        claim()) does: waits until call asks for that lock (an event, set as it calls locks.held), then runs the
        yielded writer's step and lets the lock go. Gives call's result. Thread: only a second holder of the lock shows
        that call waits for it at its weak point."""
        asked, got, real = threading.Event(), [], locks.held

        def spy(path, *a, **k):
            if path == lock:
                asked.set()
            return real(path, *a, **k)

        def run():
            got.append(call())
        with real(lock), mock.patch.object(locks, "held", spy), contextlib.redirect_stdout(io.StringIO()):
            t = threading.Thread(target=run)
            t.start()
            self.assertTrue(asked.wait(WAIT), f"the call did not take the lock on {lock}")
            yield
        t.join(WAIT)
        self.assertEqual(len(got), 1, f"the call did not end once the lock on {lock} was let go")
        yield got[0]


class Move(Card):
    def test_a_patch_that_applies_moves_with_exit_0(self):
        # Bug it catches: a change that applies onto main as it is sent on to a merge (exit other than 0), or its
        # <worktree>.base left behind as if the move had not ended.
        onto, base = self.moves(self.wt, {"a.txt": [*NINE[:8], "main9"]}, {"a.txt": ["seven", *NINE[1:]]})
        self.assertEqual(self.move(self.wt, onto, base), (0, ""))
        self.assertEqual(self.git(self.wt, "rev-parse", "HEAD"), onto)
        self.assertEqual(self.staged(self.wt, "a.txt"), ["seven", *NINE[1:8], "main9"])
        self.assertFalse(os.path.exists(self.wt + ".base"))
        self.assertTrue(os.path.getsize(self.wt + ".patch"))

    def test_a_clean_three_way_merge_of_the_same_change_exits_3(self):
        # Bug it catches: a change whose context main moved (l6 between, l4 changed) went to a fitting session though
        # git merges it with no conflict and the card's own lines are the same. Also (self-heals entry hd490afc37d2a):
        # move() started bash (lib/claim.sh cardpatch()) for the change's id, before the move and again after the
        # three-way merge, though the move may start git alone; or the id made here is not the one lib/claim.sh's
        # cardpatch() gives, so the ids the engine keeps (testedhere()) no longer match.
        onto, base = self.moves(self.wt, {"a.txt": [*NINE[:5], "main6", *NINE[6:]]}, {"a.txt": [*NINE[:3], "seven", *NINE[4:]]})
        sh = subprocess.run(["bash", "-c", '. "$0/lib/portable.sh" && . "$0/lib/claim.sh" && cardpatch "$1"', CONVEYOR, self.wt],
                            capture_output=True, text=True, check=True).stdout.strip()
        ran, real = [], subprocess.run

        def spy(argv, *a, **k):
            ran.append(argv[0])
            return real(argv, *a, **k)
        with mock.patch.object(settle.subprocess, "run", spy):
            self.assertEqual(settle.cardpatch(self.wt), sh)
            self.assertEqual(self.move(self.wt, onto, base), (3, ""))
        self.assertEqual(self.staged(self.wt, "a.txt"), [*NINE[:3], "seven", "l5", "main6", *NINE[6:]])
        self.assertTrue(sh)
        self.assertEqual(set(ran), {"git"})

    def test_a_clean_three_way_merge_with_a_root_file_named_head_exits_3(self):
        # Self-heals entry h5ce2963b52f1. Bug it catches: with a root file named HEAD in the worktree, git diff without
        # `--` refused `HEAD` as ambiguous, so cardpatch() returned "" and move() sent a clean merge to a fitting session.
        self.put(self.wt, "HEAD", ["root head file"])
        self.git(self.wt, "add", "HEAD")
        self.git(self.wt, "commit", "-qm", "add HEAD file")
        onto, base = self.moves(self.wt, {"a.txt": [*NINE[:5], "main6", *NINE[6:]]}, {"a.txt": [*NINE[:3], "seven", *NINE[4:]]})
        sh = subprocess.run(["bash", "-c", '. "$0/lib/portable.sh" && . "$0/lib/claim.sh" && cardpatch "$1"', CONVEYOR, self.wt],
                            capture_output=True, text=True, check=True).stdout.strip()
        self.assertTrue(sh)
        self.assertEqual(settle.cardpatch(self.wt), sh)
        self.assertEqual(self.move(self.wt, onto, base), (3, ""))
        self.assertEqual(self.staged(self.wt, "a.txt"), [*NINE[:3], "seven", "l5", "main6", *NINE[6:]])

    def test_two_cases_added_at_one_place_in_a_test_file_conflict_with_exit_5(self):
        # Bug it catches (issue 2994): the move merged a test file's conflict keeping both sides (a union merge of its
        # own, exit 4), so two cases added at one place both landed with no check, a duplicate or a broken file left.
        onto, base = self.moves(self.wt, {"a.test.sh": ["t1", "t2", "main"]}, {"a.test.sh": ["t1", "t2", "card"]})
        rc, out = self.move(self.wt, onto, base)
        tree, files = out.rstrip("\n").split("\n")
        self.assertEqual((rc, files), (5, "a.test.sh"))
        self.assertIn("<<<<<<< ours", self.git(self.wt, "show", f"{tree}:a.test.sh"))
        self.assertEqual((self.git(self.wt, "rev-parse", "HEAD"), self.git(self.wt, "status", "--porcelain")), (onto, ""))

    def test_a_test_file_changed_at_two_places_merges_clean_with_exit_3(self):
        # Bug it catches: a test file left out of every merge driver no longer merged edits at different places (main
        # changes t1, the card adds a case after t2: its plain apply fails on the context) with no session.
        onto, base = self.moves(self.wt, {"a.test.sh": ["main1", "t2"]}, {"a.test.sh": ["t1", "t2", "card"]})
        self.assertEqual(self.move(self.wt, onto, base), (3, ""))
        self.assertEqual(self.staged(self.wt, "a.test.sh"), ["main1", "t2", "card"])

    def test_a_merge_union_line_of_the_repository_still_keeps_both_sides(self):
        # Bug it catches: the move read no merge driver of the repository's own .gitattributes (as for the
        # line-a-fact map .conveyor/engine-areas.json), so two lines added at its end went to a session.
        self.put(self.wt, ".gitattributes", ["/a.map merge=union"])
        self.put(self.wt, "a.map", ["m1", "m2"])
        self.git(self.wt, "add", "-A")
        self.git(self.wt, "commit", "-qm", "a map merged by union")
        onto, base = self.moves(self.wt, {"a.map": ["m1", "m2", "main"]}, {"a.map": ["m1", "m2", "card"]})
        self.assertEqual(self.move(self.wt, onto, base), (3, ""))
        self.assertEqual(self.staged(self.wt, "a.map"), ["m1", "m2", "main", "card"])

    def test_conflicts_left_exit_5_with_the_marked_tree_and_the_files(self):
        # Bug it catches: settle() lost the tree with the markers or the files that conflict, which hold the fitting
        # session to its conflicts (inconflicts()), or the worktree was not put back on main for that session.
        onto, base = self.conflict(self.wt)
        rc, out = self.move(self.wt, onto, base)
        tree, files = out.rstrip("\n").split("\n")
        self.assertEqual((rc, files), (5, "a.txt"))
        self.assertIn("<<<<<<< ours", self.git(self.wt, "show", f"{tree}:a.txt"))
        self.assertEqual((self.git(self.wt, "rev-parse", "HEAD"), self.git(self.wt, "status", "--porcelain")), (onto, ""))
        with open(self.wt + ".base", encoding="utf-8") as f:
            self.assertEqual(f.read(), base + "\n")

    def test_a_call_it_does_not_understand_exits_2(self):
        # Bug it catches: an onto that reads as an option of git (--hard) given to git reset, or a call with a missing
        # argument run anyway: claim.sh's settle() blocks the card on any exit but 0, 3 and 5.
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(settle.main([self.cards, "move", self.wt, "--hard", "x"]), 2)
            self.assertEqual(settle.main([self.cards, "move", self.wt]), 2)
        self.assertIn("onto: not a commit or tree: '--hard'", err.getvalue())

    def test_two_cards_merge_at_once_under_the_records_lock(self):
        # Bug it catches: a merge that takes the lock on the card records, which settle()'s caller can hold, waits for
        # ever; two cards' merges at once (the daemon serves each call in a thread) must each end with its own exit.
        # Threads: only a second caller running at the same time shows the merges share nothing.
        other = self.worktree("c8")
        calls = [(self.wt, *self.conflict(self.wt)), (other, *self.moves(other, {"a.txt": [*NINE[:8], "main9"]}, {"a.txt": ["eight", *NINE[1:]]}))]
        got, gate = {}, threading.Barrier(2, timeout=WAIT)

        def run(wt, onto, base):
            gate.wait()
            got[wt] = settle.move(wt, onto, base)
        with locks.held(os.path.join(self.cards, "cards.jsonl")), contextlib.redirect_stdout(io.StringIO()):
            ts = [threading.Thread(target=run, args=c) for c in calls]
            for t in ts:
                t.start()
            for t in ts:
                t.join(WAIT)
        self.assertEqual(got, {self.wt: 5, other: 0})

    def test_the_daemon_serves_the_claim_module(self):
        # Bug it catches: claimpy() with CONVEYOR_STDB_SOCK set asks the daemon's module claim; with none registered
        # every merge at landing failed with exit 2.
        onto, base = self.moves(self.wt, {"a.txt": [*NINE[:8], "main9"]}, {"a.txt": ["seven", *NINE[1:]]})
        self.assertEqual(daemon.MODULES["claim"].run(self.cards, ["move", self.wt, onto, base]), 0)

    def test_the_fitting_path_gives_way_under_the_records_lock(self):
        # Bug it catches: settle()'s give-way while a session fits the card read the other claims with no lock on the
        # card records: a claim() that wrote a claim on the same file meanwhile (here, while the give-way waits on
        # that lock) was not among the cards it gave way for.
        lock = os.path.join(self.cards, "cards.jsonl")
        with open(self.wt + ".claim", "w", encoding="utf-8") as f:
            json.dump({"pid": os.getpid(), "paths": ["a.txt"], "held": True, "gave": 0}, f)
        g = self.contended(lock, lambda: settle.main([self.cards, "giveway", "c7", self.wt, "3", lock]))
        next(g)
        with open(os.path.join(self.cards, "c8.claim"), "w", encoding="utf-8") as f:
            json.dump({"pid": os.getpid(), "paths": ["a.txt"], "held": False}, f)
        self.assertEqual(next(g), 0)
        with open(self.wt + ".claim", encoding="utf-8") as f:
            self.assertEqual(json.load(f), {"pid": os.getpid(), "paths": ["a.txt"], "held": False, "away": True, "gave": 1,
                                            "for": ["c8"], "to": None, "fixing": False, "fix": False, "red": False})


class Fast(Card):
    def fit(self, answer, more=()):
        """The conflict of l4 left by move (the card adding the lines more at the end), then fastprep, the judge's
        answer written, fastapply: its result, the prompt and the programs it ran. <wt>.ready holds a test pass."""
        self.ready(self.wt, {"tested": True, "tree": "before"})
        onto, base = self.conflict(self.wt, more)
        tree = self.move(self.wt, onto, base)[1].split("\n")[0]
        folder = tempfile.mkdtemp(dir=self.cards)
        ran, real = [], subprocess.run

        def spy(argv, *a, **k):
            ran.append(argv[0])
            return real(argv, *a, **k)
        out = io.StringIO()
        with mock.patch.object(settle.subprocess, "run", spy), contextlib.redirect_stdout(out):
            self.assertTrue(settle.fastprep(self.wt, folder, onto, ["a.txt"]))
            with open(self.wt + ".judge", "w", encoding="utf-8") as f:
                f.write(answer)
            return settle.fastapply(self.wt, folder, tree), out.getvalue(), ran

    def test_an_answer_that_merges_is_staged_in_process(self):
        # Bug it catches: the fast resolver ran pylib.fastfit as a second python3 (a fork for each call), or its merge
        # was not staged, or <worktree>.fastfit did not list the tree and the file it merged (testkeep() then drops the
        # passes of each file main changed), or its test pass stayed on <wt>.ready (testedhere() then lets the merge
        # land untested).
        fitted, prompt, ran = self.fit('{"1": "main4\\nseven"}')
        self.assertTrue(fitted)
        self.assertIn("||||||| ", prompt)
        self.assertEqual(set(ran), {"git"})
        self.assertEqual(self.staged(self.wt, "a.txt"), [*NINE[:3], "main4", "seven", *NINE[4:]])
        with open(self.wt + ".fastfit", encoding="utf-8") as f:
            self.assertEqual(f.read(), f"tree\t{self.git(self.wt, 'write-tree')}\na.txt\n")
        self.assertEqual(self.ready(self.wt), {"tree": "before"})

    def test_a_staged_line_that_reads_as_a_marker_does_not_fit(self):
        # Bug it catches: fastapply staged a merge with a conflict marker line in its diff and it landed. The answer
        # itself holds none (pylib/fastfit.py lets it through); the card's own `=======` line, outside the conflict,
        # is one only fastapply's check of the staged diff finds.
        fitted, _, _ = self.fit('{"1": "main4\\nseven"}', ["======="])
        self.assertFalse(fitted)
        self.assertFalse(os.path.exists(self.wt + ".fastfit"))
        self.assertEqual(self.ready(self.wt), {"tested": True, "tree": "before"})


class Inside(unittest.TestCase):
    MARKED = b"l1\n<<<<<<< ours\nmain4\n=======\nseven\n>>>>>>> theirs\nl5\n"

    def test_a_line_added_next_to_a_conflict_is_inside_it(self):
        # Bug it catches: a hunk that only adds (-b,0: after line b) read as one that changes line b, as the rest are,
        # so a merge that adds a line just after the `>>>>>>>` line was checked as a change outside its conflicts, and
        # one after the line past it was not.
        self.assertTrue(settle.inside(self.MARKED, b"@@ -6,0 +6 @@\n+x\n"))
        self.assertFalse(settle.inside(self.MARKED, b"@@ -7,0 +7 @@\n+x\n"))

    def test_a_diff_with_no_hunk_or_another_line_is_outside(self):
        # Bug it catches: an empty diff, or a mode change (`old mode`), taken as a change inside the conflicts.
        self.assertFalse(settle.inside(self.MARKED, b""))
        self.assertFalse(settle.inside(self.MARKED, b"old mode 100644\nnew mode 100755\n@@ -3 +3 @@\n-main4\n+x\n"))


if __name__ == "__main__":
    unittest.main()
