# SPDX-License-Identifier: Apache-2.0
"""pylib/locks.py's lock, shared with the bash engine's flock, and pylib/claim/state.py's claims written under it.
Run by conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_claim_state.py."""
# unit: conveyor/pylib/locks.py
# unit: conveyor/pylib/claim/state.py
# unit: conveyor/pylib/claim/args.py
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
locks = importlib.import_module("pylib.locks")
cs = importlib.import_module("pylib.claim.state")

WAIT = 10  # seconds an event barrier waits at most, so a broken lock fails the case rather than hangs it


class Folder(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cards = tmp.name
        self.lock = os.path.join(self.cards, "cards.jsonl")

    def put(self, name, o):
        with open(os.path.join(self.cards, name), "w", encoding="utf-8") as f:
            f.write(o if isinstance(o, str) else json.dumps(o))

    def get(self, name):
        with open(os.path.join(self.cards, name), encoding="utf-8") as f:
            return json.load(f)


class Interlock(Folder):
    # Bug it catches: a Python lock that is not bash's flock (an fcntl.lockf/POSIX lock, or another file) lets a
    # Python writer and a bash one rewrite the same claim at once. bash's own flock(1) is the other holder here: no
    # direct call can show that the two kinds of lock exclude each other.
    def test_bash_flock_and_python_lock_exclude_each_other(self):
        sh = '( flock 9 && echo locked && { read -r _ || :; } ) 9>>"$1"'
        with subprocess.Popen(["bash", "-c", sh, "sh", self.lock], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as p:
            out, inp = p.stdout, p.stdin
            assert out is not None and inp is not None
            self.assertEqual(out.readline(), "locked\n", f"bash could not take its flock on {self.lock}")
            with self.assertRaises(BlockingIOError, msg=f"Python took the lock on {self.lock} while bash's flock held it"), \
                    locks.held(self.lock, wait=False):
                pass
            inp.close()
            self.assertEqual(p.wait(), 0)
        with locks.held(self.lock, wait=False):
            r = subprocess.run(["bash", "-c", 'flock -n 9 9>>"$1"', "sh", self.lock], check=False)
            self.assertEqual(r.returncode, 1, f"bash's flock -n on {self.lock} was granted while Python held the lock")
        with locks.held(self.lock, wait=False):  # let go when the block ended
            pass


class Claims(Folder):
    def claim(self, card, paths, wait, lock=None):
        open(os.path.join(self.cards, card + ".cpatch.new"), "w").close()
        cs.claim(self.cards, card, os.path.join(self.cards, card), os.getpid(), paths, wait, {"gave": 0, "passed": False},
                 {"gave": 0, "was": False}, cs.NONE, [], lock=lock)

    # Bug it catches: two cards' claims that run at once, each reading the other claims and rewriting them, lose one
    # card's marks or write over a claim the other just wrote. With the lock, the second claim begins only after the
    # first ended: #7 goes past #9 as an ordered card (passed, fit dropped), then #8 as a ready one, which marks #9 fit
    # only when it was not passed before, so #9 ends passed and not fit, and both claims hold their files.
    def test_two_concurrent_claims_serialize_and_both_succeed(self):
        self.put("c9-9.claim", {"pid": os.getpid(), "paths": ["a.txt"], "held": False, "fit": True})
        log, a_in, b_at_lock, probe = [], threading.Event(), threading.Event(), []
        record, flock, files = cs.record, locks.fcntl.flock, cs.files

        def held_back(*args):  # #7's claim, inside the lock, stays there until #8 waits for that lock
            log.append(threading.current_thread().name + " in")
            if threading.current_thread().name == "c7-7":
                a_in.set()
                self.assertTrue(b_at_lock.wait(WAIT), "#8's claim never came to the lock")
                try:
                    with locks.held(self.lock, wait=False):
                        probe.append("free")
                except BlockingIOError:
                    probe.append("held")
            return record(*args)

        def at_lock(fd, op):
            if threading.current_thread().name == "c8-8":
                b_at_lock.set()
            return flock(fd, op)

        def last(*args):  # the claim's last step (the claims away it names), still inside the lock
            log.append(threading.current_thread().name + " last")
            return files(*args)

        def run(card, wait):
            self.claim(card, ["a.txt"], wait, lock=self.lock)

        with mock.patch.object(cs, "record", side_effect=held_back), mock.patch.object(locks.fcntl, "flock", side_effect=at_lock), \
                mock.patch.object(cs, "files", side_effect=last):
            a = threading.Thread(target=run, name="c7-7", args=("c7-7", {"past": ["c9-9"], "fit": []}))
            b = threading.Thread(target=run, name="c8-8", args=("c8-8", {"past": [], "fit": ["c9-9"]}))
            a.start()
            self.assertTrue(a_in.wait(WAIT), "#7's claim never came inside the lock")
            b.start()
            a.join(WAIT)
            b.join(WAIT)
        self.assertEqual(probe, ["held"], "the lock was free while #7's claim was inside it")
        self.assertEqual(log, ["c7-7 in", "c7-7 last", "c8-8 in", "c8-8 last"], "the two claims ran at once")
        for c in ("c7-7", "c8-8"):
            self.assertEqual(self.get(c + ".claim"), {"pid": os.getpid(), "paths": ["a.txt"], "held": True, "gave": 0, "passed": False})
            self.assertTrue(os.path.exists(os.path.join(self.cards, c + ".cpatch")), f"{c}'s change was not kept")
        self.assertEqual(self.get("c9-9.claim"), {"pid": os.getpid(), "paths": ["a.txt"], "held": False, "passed": True, "fit": False})

    # Bug it catches: a claim of a card whose process ended, or that is not one JSON object with a list of files, held
    # other cards back (a card waited for good on a dead card), or one bad file made every reader fail.
    def test_claims_reads_live_object_claims_alone(self):
        self.assertEqual(cs.claims(self.cards, "c1-1"), [], "an empty cards folder has claims")
        with subprocess.Popen(["true"]) as p:
            p.wait()
        live = {"pid": os.getpid(), "paths": ["a.txt"], "held": True}
        self.put("c1-1.claim", live)
        self.put("c2-2.claim", live)
        self.put("c3-3.claim", dict(live, pid=p.pid))
        self.put("c4-4.claim", "{not json")
        self.put("c5-5.claim", dict(live, paths="a.txt"))
        self.put("c6-6.claim", dict(live, pid=True))
        self.assertEqual(cs.claims(self.cards, "c1-1"), [dict(live, card="c2-2")])

    # Bug it catches: claim()'s reader of the other claims (live) let a card wait on a card stacked on it (which lands
    # after it, so the two waited on each other), or skipped one stacked on another base or on another card; or the
    # files a claim shares with the card's change (shared, what it waits on) lost their order, a repeated file, or
    # matched a file the change does not hold. git's answer of each worktree's HEAD is given here (the only process).
    def test_live_skips_cards_stacked_on_it_and_names_the_shared_files(self):
        me = ["a.txt", "b.txt"]
        self.assertEqual(cs.live(self.cards, "c1-1", me), [], "an empty cards folder has claims")
        pid = os.getpid()
        self.put("c1-1.claim", {"pid": pid, "paths": me, "held": True})
        self.put("c2-2.claim", {"pid": pid, "paths": ["b.txt", 7, {"a": 1}, "c.txt", "a.txt", "b.txt"], "held": True})
        self.put("c3-3.claim", {"pid": pid, "paths": ["a.txt"], "held": False})
        self.put("c3-3.stack", {"on": "c1-1", "base": "h3"})  # stacked on c1-1 at its HEAD: left out
        self.put("c4-4.claim", {"pid": pid, "paths": ["a.txt"], "held": False})
        self.put("c4-4.stack", {"on": "c1-1", "base": "old"})  # its HEAD moved off the base: kept
        self.put("c5-5.claim", {"pid": pid, "paths": ["c.txt"], "held": False})
        self.put("c5-5.stack", {"on": "c2-2", "base": "h5"})  # stacked on another card: kept
        heads = {os.path.join(self.cards, c): "h" + c[1] + "\n" for c in ("c3-3", "c4-4", "c5-5")}

        def git(argv, **_):
            self.assertEqual(argv[:2] + argv[3:], ["git", "-C", "rev-parse", "HEAD"], f"git called as {argv}")
            return subprocess.CompletedProcess(argv, 0, heads[argv[2]], "")

        with mock.patch.object(cs.subprocess, "run", side_effect=git):
            got = cs.live(self.cards, "c1-1", me)
        self.assertEqual([(c["card"], c["shared"]) for c in got], [("c2-2", ["b.txt", "a.txt", "b.txt"]), ("c4-4", ["a.txt"]), ("c5-5", [])],
                         f"live of c1-1 on {me}: {got}")


class Calls(Folder):
    def call(self, *argv, stdin=""):
        err = io.StringIO()
        with mock.patch.object(sys, "stdin", io.StringIO(stdin)), contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            return cs.main(list(argv)), err.getvalue()

    # Bug it catches: a call whose wait, files, stdin lines or ready lines are of another shape than claim.sh sends was
    # read as some claim anyway (a card written as holding its files when it was to wait, or a ready card dropped),
    # with no word of which argument was wrong. Each is refused, exit 2, naming the argument or the line, and nothing written.
    def test_calls_of_another_shape_are_refused_naming_the_argument(self):
        claim = ("claim", self.cards, "c7-7", self.cards + "/c7-7", "77", "{}", "{}", '{"for": []}', "[]")
        held = '\n{"past": [], "fit": []}\n'
        cases = [
            (claim, '["a"]\n{"past": "c8-8"}\n', "wait:"),
            (claim, '["a"]\n{"on": "../x"}\n', "wait:"),
            (claim, '"a"' + held, "paths:"),
            (claim, '["a"]\n', "stdin: not two lines"),
            (claim, '["a"]' + held + "{}\n", "stdin: not two lines"),
            (claim[:4] + ("0",) + claim[5:], '["a"]' + held, "pid:"),
            (claim[:-1], '["a"]' + held, "usage"),
            (("live", self.cards, "c7-7"), '{"a": 1}', "paths:"),
            (("orderfix", self.cards, "c7-7", "[]", "", "c8-8\t5\nc9-9 6"), "", "rdy line 2:"),
            (("orderfix", self.cards, "c7-7", "{}", "", ""), "", "order:"),
            (("giveway", self.cards, "c7-7", self.cards + "/c7-7", "later", "3"), "", "kind:"),
            (("turntake", self.cards, "c7-7"), "", "usage"),
        ]
        for argv, stdin, named in cases:
            with self.subTest(argv=argv):
                rc, err = self.call(*argv, stdin=stdin)
                self.assertEqual(rc, 2, f"{argv} with stdin {stdin!r} was not refused: {err}")
                self.assertIn(named, err, f"{argv} with stdin {stdin!r} was refused without naming {named}")
                self.assertEqual(sorted(os.listdir(self.cards)), [], f"{argv} wrote a file")


if __name__ == "__main__":
    unittest.main()
