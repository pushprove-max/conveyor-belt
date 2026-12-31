# SPDX-License-Identifier: Apache-2.0
"""pylib/locks.py's lock, shared with the bash engine's flock, and pylib/claim/state.py's claims written under it.
Run by conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_claim_state.py."""
# unit: conveyor/pylib/locks.py
# unit: conveyor/pylib/claim/state.py
# unit: conveyor/pylib/claim/args.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/tests/rpchelp.py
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
procs = importlib.import_module("pylib.snapshot.procs")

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
        st = procs.started(os.getpid())
        want_start = {"started": st} if st else {}
        for c in ("c7-7", "c8-8"):
            self.assertEqual(self.get(c + ".claim"), {"pid": os.getpid(), **want_start, "paths": ["a.txt"], "held": True, "gave": 0, "passed": False})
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

    # Bug it catches: claim()'s reader of the other claims (live) skipped a live claim (a card with an old stack mark
    # from before stacking was removed went unseen, so two cards on one file did not wait on each other); or the
    # files a claim shares with the card's change (shared, what it waits on) lost their order, a repeated file, or
    # matched a file the change does not hold.
    def test_live_keeps_each_claim_and_names_the_shared_files(self):
        me = ["a.txt", "b.txt"]
        self.assertEqual(cs.live(self.cards, "c1-1", me), [], "an empty cards folder has claims")
        pid = os.getpid()
        self.put("c1-1.claim", {"pid": pid, "paths": me, "held": True})
        self.put("c2-2.claim", {"pid": pid, "paths": ["b.txt", 7, {"a": 1}, "c.txt", "a.txt", "b.txt"], "held": True})
        self.put("c3-3.claim", {"pid": pid, "paths": ["a.txt"], "held": False})
        self.put("c3-3.stack", {"on": "c1-1", "base": "h3"})  # an old stack mark (stacking is gone): kept all the same
        self.put("c5-5.claim", {"pid": pid, "paths": ["c.txt"], "held": False})
        got = cs.live(self.cards, "c1-1", me)
        self.assertEqual([(c["card"], c["shared"]) for c in got], [("c2-2", ["b.txt", "a.txt", "b.txt"]), ("c3-3", ["a.txt"]), ("c5-5", [])],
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
        ]
        for argv, stdin, named in cases:
            with self.subTest(argv=argv):
                rc, err = self.call(*argv, stdin=stdin)
                self.assertEqual(rc, 2, f"{argv} with stdin {stdin!r} was not refused: {err}")
                self.assertIn(named, err, f"{argv} with stdin {stdin!r} was refused without naming {named}")
                self.assertEqual(sorted(os.listdir(self.cards)), [], f"{argv} wrote a file")


class Safety(Folder):
    def cli(self, *argv):
        err = io.StringIO()
        out = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(out):
            return cs.main(list(argv)), out.getvalue(), err.getvalue()

    # Bug it catches: unrestricted open()/json.load() followed symlinks (including dangling ones), blocked on FIFOs,
    # accepted hard links, and read unbounded files.
    def test_load_put_and_read_reject_unsafe_files(self):
        outside = tempfile.TemporaryDirectory()
        self.addCleanup(outside.cleanup)
        target = os.path.join(outside.name, "secret.claim")
        with open(target, "w", encoding="utf-8") as f:
            json.dump({"card": "c1-1", "pid": os.getpid(), "paths": ["a.txt"], "held": True}, f)

        sym = os.path.join(self.cards, "sym.claim")
        os.symlink(target, sym)
        dangle = os.path.join(self.cards, "dangle.claim")
        os.symlink(os.path.join(outside.name, "missing.claim"), dangle)
        fifo = os.path.join(self.cards, "fifo.claim")
        os.mkfifo(fifo)
        hard_src = os.path.join(self.cards, "orig.json")
        hard = os.path.join(self.cards, "hard.claim")
        self.put("orig.json", {"pid": os.getpid(), "paths": ["a.txt"], "held": True})
        os.link(hard_src, hard)
        big = os.path.join(self.cards, "big.claim")
        with open(big, "w", encoding="utf-8") as f:
            f.write('{"pad":"' + ("x" * cs.LIMIT) + '"}')

        for bad in (sym, dangle, fifo, hard, big):
            with self.subTest(path=os.path.basename(bad)):
                with self.assertRaises(cs.UnsafeState):
                    cs.load(bad)
                if bad != big:
                    with self.assertRaises(cs.UnsafeState):
                        cs.put(bad, {"pid": os.getpid(), "paths": []})
                rc, _, err = self.cli("read", self.cards, bad)
                self.assertEqual(rc, 1, f"read accepted {bad}: {err}")
        with self.assertRaises(cs.UnsafeState):
            cs.put(os.path.join(self.cards, "too-big.claim"), {"pad": "x" * cs.LIMIT})

        # Symlinked cards directory (e.g., macOS /var -> /private/var or symlinked CONVEYOR_CARDS) must still work;
        # symlinks inside it must still fail closed.
        symdir = os.path.join(outside.name, "cards-link")
        os.symlink(self.cards, symdir)
        linked = os.path.join(symdir, "via-link.claim")
        cs.put(linked, {"pid": os.getpid(), "paths": ["a.txt"], "held": True})
        self.assertEqual(cs.load(linked)["paths"], ["a.txt"])
        with self.assertRaises(cs.UnsafeState):
            cs.load(os.path.join(symdir, "sym.claim"))

        # Genuinely missing claim returns exit 0 with empty stdout; corrupt JSON fails closed with exit 1.
        rc, out, err = self.cli("read", self.cards, os.path.join(self.cards, "nope.claim"))
        self.assertEqual((rc, out, err), (0, "", ""))
        corrupt = os.path.join(self.cards, "corrupt.claim")
        self.put("corrupt.claim", "{not json")
        rc, _, _ = self.cli("read", self.cards, corrupt)
        self.assertEqual(rc, 1)

    # Bug it catches: put() wrote to predictable <path>.new paths, allowing a pre-planted symlink to redirect writes.
    def test_put_ignores_predictable_dot_new_and_leaves_none(self):
        outside = tempfile.TemporaryDirectory()
        self.addCleanup(outside.cleanup)
        victim = os.path.join(outside.name, "victim")
        with open(victim, "w", encoding="utf-8") as f:
            f.write("untouched")
        dest = os.path.join(self.cards, "c7-7.claim")
        os.symlink(victim, dest + ".new")
        cs.put(dest, {"pid": os.getpid(), "paths": ["a.txt"], "held": True})
        with open(victim, encoding="utf-8") as f:
            self.assertEqual(f.read(), "untouched")
        self.assertEqual(self.get("c7-7.claim"), {"pid": os.getpid(), "paths": ["a.txt"], "held": True})
        self.assertEqual(os.stat(dest).st_mode & 0o777, 0o600)

    # Bug it catches: checking PID liveness alone lets a reused PID hold another card’s claim.
    def test_start_identity_rejects_stale_pid_reuse(self):
        pid = os.getpid()
        real = procs.started(pid)
        self.assertTrue(real)
        stale = "Mon Jan  1 00:00:00 2024"
        self.assertNotEqual(real, stale)

        self.put("c1-1.claim", cs.record(pid, ["a.txt"], {"past": [], "fit": []}, {"gave": 0, "passed": False}, {"gave": 0}, cs.NONE))
        self.assertEqual(self.get("c1-1.claim")["started"], real)
        self.put("c2-2.claim", {"pid": pid, "started": stale, "paths": ["b.txt"], "held": True})
        self.put("c3-3.claim", {"pid": pid, "started": "", "paths": ["c.txt"], "held": True})
        self.assertEqual([c["card"] for c in cs.claims(self.cards, "none")], ["c1-1"])


class Daemon(Folder):
    def setUp(self):
        super().setUp()
        self.daemon = importlib.import_module("pylib.daemon")
        self.rpchelp = importlib.import_module("pylib.tests.rpchelp")
        for p in (mock.patch.object(self.daemon, "REQ", None),
                  mock.patch.dict(self.daemon.MODULES),
                  mock.patch.object(sys, "stdout", sys.stdout),
                  mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)
        self.daemon.start()

    def rpc(self, folder, args, data=None):
        fs = [(b"M", b"claimstate"), (b"F", folder.encode())]
        fs += [(b"A", a.encode()) for a in args] + [(b"D", b"")]
        if data is not None:
            fs += [(b"I", data.encode()), (b"E", b"")]
        return self.rpchelp.rpc(self.daemon, *fs)

    def standalone(self, cmd, folder, args, data=None):
        env = dict(os.environ, PYTHONPATH=CONVEYOR)
        r = subprocess.run([sys.executable, "-S", "-m", "pylib.claim.state", cmd, folder, *args],
                           input="" if data is None else data, capture_output=True, text=True, env=env, check=False)
        return r.returncode, r.stdout, r.stderr

    # Bug it catches: claimstate served by the daemon drifts from standalone python3 on stdout, stderr or exit code,
    # accepts an unsafe relative path, or leaks state between two different card folders.
    def test_daemon_matches_standalone_and_isolates_folders(self):
        pid = os.getpid()
        other = tempfile.TemporaryDirectory()
        self.addCleanup(other.cleanup)
        self.put("c1-1.claim", {"pid": pid, "paths": ["a.txt"], "held": True})
        other_claim = os.path.join(other.name, "c2-2.claim")
        with open(other_claim, "w", encoding="utf-8") as f:
            json.dump({"pid": pid, "paths": ["b.txt"], "held": True}, f)

        c1_path = os.path.join(self.cards, "c1-1.claim")
        for folder, cmd, args, data in (
            (self.cards, "read", [c1_path], None),
            (self.cards, "read", [os.path.join(self.cards, "corrupt.claim")], None),
            (self.cards, "live", ["c9-9"], '["a.txt"]'),
            (self.cards, "live", ["c9-9"], '{"bad": 1}'),
            (other.name, "live", ["c9-9"], '["b.txt"]'),
            (self.cards, "waiting", ["c1-1"], None),
            (self.cards, "waiting", ["../bad"], None),
            (self.cards, "orderfix", ["c1-1", "[]", "", ""], ""),
            (self.cards, "orderfix", ["c1-1", "{}", "", ""], ""),
            (self.cards, "giveway", ["c9-9", os.path.join(self.cards, "c9-9"), "later", "3"], None),
        ):
            if os.path.basename(args[0]) == "corrupt.claim":
                self.put("corrupt.claim", "{not json")
            with self.subTest(cmd=cmd, folder=os.path.basename(folder), args=args):
                want = self.standalone(cmd, folder, args, data)
                got = self.rpc(folder, [cmd, *args], data)
                self.assertEqual(got, want)

        # Sequential calls across two folders must not see each other's claims.
        _, out1, _ = self.rpc(self.cards, ["live", "c9-9"], '["a.txt", "b.txt"]')
        _, out2, _ = self.rpc(other.name, ["live", "c9-9"], '["a.txt", "b.txt"]')
        self.assertEqual([c["card"] for c in json.loads(out1)], ["c1-1"])
        self.assertEqual([c["card"] for c in json.loads(out2)], ["c2-2"])

        # Accepted and refused claim/giveway writes match standalone.
        wt = os.path.join(self.cards, "c3-3")
        claim_args = ["claim", "c3-3", wt, str(pid), "{}", "{}", '{"for": []}', "[]"]
        claim_in = '["x.txt"]\n{"past": [], "fit": []}\n'
        open(wt + ".cpatch.new", "w").close()
        want = self.standalone("claim", self.cards, claim_args[1:], claim_in)
        self.assertEqual(want, (0, "", ""))
        with open(wt + ".claim", "r", encoding="utf-8") as f:
            want_claim = f.read()
        os.remove(wt + ".claim")
        os.remove(wt + ".cpatch")
        open(wt + ".cpatch.new", "w").close()
        got = self.rpc(self.cards, claim_args, claim_in)
        self.assertEqual(got, want)
        with open(wt + ".claim", "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), want_claim)

        bad_claim = ["claim", "c3-3", wt, "badpid", "{}", "{}", '{"for": []}', "[]"]
        got_bad = self.rpc(self.cards, bad_claim, claim_in)
        self.assertEqual(got_bad[0], 2)
        self.assertEqual(got_bad, self.standalone("claim", self.cards, bad_claim[1:], claim_in))

        gw_args = ["giveway", "c3-3", wt, "", "3"]
        want = self.standalone("giveway", self.cards, gw_args[1:])
        self.assertEqual(want, (0, "", ""))
        with open(wt + ".claim", "r", encoding="utf-8") as f:
            want_gw = f.read()
        with open(wt + ".claim", "w", encoding="utf-8") as f:
            f.write(want_claim)
        got = self.rpc(self.cards, gw_args)
        self.assertEqual(got, want)
        with open(wt + ".claim", "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), want_gw)

        # Already away: giveway refuses with exit 1 on both.
        want = self.standalone("giveway", self.cards, gw_args[1:])
        self.assertEqual(want, (1, "", ""))
        self.assertEqual(self.rpc(self.cards, gw_args), want)

        self.assertEqual(self.rpc(self.cards, ["read", "rel.claim"])[0], 2)


if __name__ == "__main__":
    unittest.main()
