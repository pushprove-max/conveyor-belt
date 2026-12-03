# SPDX-License-Identifier: Apache-2.0
"""The snapshot's record assembled in one process from its source inputs (pylib/snapshot/assemble.py): a state
folder, a cards folder, main's checkout with its pack and the GitHub folder `watch` keeps, read by the package's
readers and given to snapmain.out(); the same record through the daemon (stdb_rpc -m snapshot) and through
python3 -S -m pylib.snapshot; and the folder's turn each read of the state database takes in the daemon. Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_assemble.py."""
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/__main__.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/daemon.py
import calendar
import contextlib
import importlib
import io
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
assemble = importlib.import_module("pylib.snapshot.assemble")
records = importlib.import_module("pylib.snapshot.records")
procs = importlib.import_module("pylib.snapshot.procs")
daemon = importlib.import_module("pylib.daemon")
tables = importlib.import_module("pylib.tables")
rpchelp = importlib.import_module("pylib.tests.rpchelp")
snapfix = importlib.import_module("pylib.tests.snapfix")

NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))
LANDED, OPEN = "c20261110T010000-ex-4", "c20261110T020000-ex-5"
PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "true"}, "push": {"env": {}}, "models": {}}
# Issue 4 landed today (its card's lines), 5 has a card building, 11 has none: the pick list holds 11 alone.
ISSUES = [{"number": n, "title": t, "labels": [], "body": "", "createdAt": "2026-11-09T00:00:00Z", "author": {"login": "dana"},
           "authorAssociation": "OWNER"} for n, t in ((4, "four"), (5, "five"), (11, "eleven"))]


def line(card, issue, step, t, **kw):
    return json.dumps({"card": card, "issue": issue, "step": step, "time": f"2026-11-10T{t}Z", "result": "ok", "sha": "",
                       "reason": "", "repo": "ex", "tokens": {"claude": 0, "codex": 0}, **kw}, separators=(",", ":"))


CARDS = [line(LANDED, 4, "picked", "01:00:00", title="four"), line(LANDED, 4, "landed", "03:00:00", sha="a" * 40, product=True),
         line(OPEN, 5, "picked", "02:00:00", title="five"),
         # A worktree line whose process is gone: shut ends the open card, so its commands are ["shut"] (acts.py).
         line(OPEN, 5, "worktree", "02:01:00", pid=2 ** 22 + 7, started="Mon Jan  1 00:00:00 2001")]


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def fixture(d):
    """The folders of one project and the facts its snapshot is asked with (facts.py's keys)."""
    main, st, cards, gh = (os.path.join(d, n) for n in ("main", "state", "cards", "github"))
    write(os.path.join(main, ".conveyor", "project.json"), json.dumps(PACK))
    git = ["git", "-C", main, "-c", "user.name=t", "-c", "user.email=t@example.com"]
    for a in (["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-qm", "pack"]):
        subprocess.run(git + a, check=True, capture_output=True)
    write(os.path.join(st, "cards.jsonl"), "".join(x + "\n" for x in CARDS))
    write(os.path.join(st, "control.json"), "{}\n")
    write(os.path.join(gh, "issues"), json.dumps(ISSUES))
    os.makedirs(cards)
    return st, [f"main={main}", f"cards={cards}", "repo=example/ex", f"host={d}/host.json", f"home={d}", f"github={gh}",
                f"now={NOW}", "tz=UTC", f"testpool=2:{d}/slots", f"cache={d}/cache", "shut=shut by hand", "ownshut=shut by the owner",
                "engshut=shut by the engine", "nobenefit=no live benefit", "cap0=6", "lanesmax=100", "maxreviews=3",
                'efforts={"claude":["low","high"]}', "snapkeep=20", "pushkeep=100", "flakydays=14", "locklimit=5", "tamax=3",
                "tadebugmax=3", "tadebuglimit=2700", "nodeps=worktree: no dependencies", 'lanekinds=["issue","followup"]',
                "nowmax=3", "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$", 'models0={"claude":["claude-opus-5-5"]}',
                "clinames=", "clibin={}", "clittl=600", "limitcmd=false", f"bwhy={json.dumps(snapfix.BWHY)}"]


class Assemble(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.st, cls.args = fixture(cls.dir)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, ignore_errors=True)

    def setUp(self):
        # The daemon's setup sets CONVEYOR_STDB_MEM and the tables' locks for the process: each is put back.
        for p in (mock.patch.dict(os.environ), mock.patch.object(tables, "MEMLOCK", tables.MEMLOCK),
                  mock.patch.object(tables, "NEWLOCK", tables.NEWLOCK), mock.patch.object(daemon, "REQ", None),
                  mock.patch.dict(daemon.MODULES), mock.patch.object(sys, "stdout", sys.stdout), mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)

    def run_(self, args):
        return run_in(self.st, args)

    def test_record_from_source_inputs(self):
        """Bug caught: snapmain.out() is given inputs no reader collects (no assemble.py), so the record is never made
        from the state folder: here the landed card, the card on the belt and the issue the pick takes next must come
        from cards.jsonl and the GitHub folder's issues alone. And the snapshot is whole, not the shell's intermediate
        record: what the shell adds after it is there (each column's since from the moved.json it writes, HISTORY and
        historySum, the Declined part, reviewerRates, selfheals, prices, the card commands), and cols is not."""
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        r = json.loads(out)
        self.assertEqual([c["card"] for c in r["landed"]], [LANDED], out[:600])
        self.assertEqual([c["card"] for c in r["belt"]], [OPEN], out[:600])
        self.assertEqual([x["issue"] for x in r["queue"]["order"]], [11], out[:600])
        self.assertEqual([r["day"], r["health"]["time"], r["landedCount"]], ["2026-11-10", "2026-11-10T12:00:00Z", 1])
        self.assertEqual(r["testSlots"], {"used": 0, "of": 2})
        with open(os.path.join(self.st, "moved.json"), encoding="utf-8") as f:
            self.assertEqual({k: v["col"] for k, v in json.load(f).items()}, {"4": "held", "5": "belt", "11": "queue"})
        with open(os.path.join(self.st, "history.json"), encoding="utf-8") as f:
            self.assertEqual([c["card"] for c in json.load(f)["landed"]], [LANDED])
        self.assertEqual((r["queue"]["order"][0]["since"], r["open"]["held"][0]["since"], "cols" in r), ("2026-11-10T12:00:00Z",) * 2 + (False,))
        self.assertRegex(r["historySum"], "^[0-9]+-[0-9]+$")
        self.assertEqual([r[k] for k in ("declined", "declinedRest", "reviewerRates", "landedEstimate")], [[], [], [], 0])
        # The card commands come from the open card's lines through assemble's acts input: given {} it shows [].
        self.assertEqual((r["selfheals"]["entries"], r["belt"][0]["acts"], r["prices"]["overrides"], bool(r["prices"]["builtIn"])),
                         ([], ["shut"], {}, True))

    def test_control_read_before_records(self):
        """Bug caught: the control record is read live after the card records are copied, so a hold a split puts
        between the two reads (splitcheck(), lib/slices.sh: the split line first, then the hold) shows its issue
        held with no split line in the copied records. Here the hold of #11 is written while the copy reads the
        records: the snapshot must show the control record as it was before, with #11 still queued."""
        ctl = os.path.join(self.st, "control.json")
        self.addCleanup(write, ctl, "{}\n")
        real = records.ask

        def ask(folder, qs):
            if qs and qs[0] == ("lines", ["cards"]) and len(qs) > 1:
                write(ctl, '{"held": [11]}\n')
            return real(folder, qs)
        with mock.patch.object(records, "ask", ask):
            rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        with open(ctl, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["held"], [11], "the hold was not written during the copy")
        r = json.loads(out)
        self.assertEqual([x["issue"] for x in r["queue"]["order"]], [11], out[:600])

    def test_pause_hook_points(self):
        """Bug caught: the Python build has no pause points, so a case that holds the build through CONVEYOR_SNAP_HOOK
        (snaphook(), lib/views.sh) never holds it. The hook must run with one argument at copied, rows, health and
        cardruns, in that order, and the build must wait for it: here it is held at copied until the case lets it go.
        An empty CONVEYOR_SNAP_HOOK runs nothing."""
        with tempfile.TemporaryDirectory() as d:
            log, at, go, hook = (os.path.join(d, n) for n in ("log", "at", "go", "hook"))
            os.mkfifo(at)
            os.mkfifo(go)
            write(hook, f'#!/bin/sh\necho "$#:$1" >> {shlex.quote(log)}\n'
                        f'[ "$1" != copied ] || {{ echo > {shlex.quote(at)}; read -r _ < {shlex.quote(go)}; }}\n')
            os.chmod(hook, 0o755)
            os.environ["CONVEYOR_SNAP_HOOK"] = hook
            got = []

            def build():
                got.append(self.run_(self.args))
                # A build that never reached the hook lets the case's read of at end (no reader: nothing to free).
                with contextlib.suppress(OSError):
                    os.close(os.open(at, os.O_WRONLY | os.O_NONBLOCK))
            t = threading.Thread(target=build)
            t.start()
            with open(at, encoding="utf-8") as f:
                f.read()
            held = t.is_alive()
            with open(log, encoding="utf-8") as f:
                before = f.read().split()
            if held:
                with open(go, "w", encoding="utf-8") as f:
                    f.write("\n")
            t.join(120)
            self.assertTrue(held and before == ["1:copied"], f"the build did not wait at copied for the hook: {before}")
            self.assertFalse(t.is_alive(), "the build did not end once the hook let it go")
            rc, _, err = got[0]
            self.assertEqual(rc, 0, err)
            with open(log, encoding="utf-8") as f:
                self.assertEqual(f.read().split(), ["1:copied", "1:rows", "1:health", "1:cardruns"])
            os.environ["CONVEYOR_SNAP_HOOK"] = ""
            with mock.patch.object(procs.subprocess, "run") as run:
                procs.snaphook("rows")
            run.assert_not_called()

    def test_pushed_red_fix_with_empty_remote_facts(self):
        """Bug caught: with the facts remote= and branch= empty (read them from the pack, facts.py), health's push read
        kept the empty values (setdefault), so the main-red queue checked refs/remotes// and showed a push-only fix
        still queued after its commit reached origin/main. Here the first fix's commit is on refs/remotes/origin/main
        and no pushed record names it: it must leave the queue's red list, while a second push-only fix whose commit
        the remote lacks stays (so a snapshot that drops every push-only fix, or reads no red record, fails too)."""
        main, red = os.path.join(self.dir, "main"), os.path.join(self.st, "mainred.json")

        def git(*a):
            return subprocess.run(["git", "-C", main, *a], check=True, capture_output=True, text=True).stdout.strip()
        sha = git("rev-parse", "HEAD")
        # A commit on no ref, so the fixture's main and its other cases stay as they were.
        later = git("commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "later fix")
        git("update-ref", "refs/remotes/origin/main", sha)
        self.addCleanup(subprocess.run, ["git", "-C", main, "update-ref", "-d", "refs/remotes/origin/main"], capture_output=True)
        write(red, json.dumps({"reds": [{"sha": s, "cases": [], "push": {"check": "push"}, "card": None} for s in (sha, later)]}))
        self.addCleanup(os.remove, red)
        rc, out, err = self.run_([*self.args, "remote=", "branch="])
        self.assertEqual(rc, 0, err)
        self.assertEqual([x["sha"] for x in json.loads(out)["queue"]["red"]], [later],
                         f"remote= branch=, fix {sha} on origin/main, fix {later} not: {out[:600]}")

    def test_refused_and_unreadable(self):
        """Bug caught: a call with a needed fact left out, or a state folder whose records do not read, prints a record
        made of nothing in place of stopping: exit 2 and exit 1, each with no record."""
        rc, out, err = self.run_([a for a in self.args if not a.startswith("cards=")])
        self.assertEqual((rc, out), (2, ""), err)
        self.assertIn("needed: cards", err)
        with tempfile.TemporaryDirectory() as d:
            st, args = fixture(d)
            write(os.path.join(st, "cards.jsonl"), '{"card":"x","issue":1,"step":"landed"}\n')
            with mock.patch.object(records, "quarantine", lambda f, err: False):
                rc, out, err = run_in(st, args)
        self.assertEqual((rc, out), (1, ""), err)

    def test_daemon_serves_snapshot(self):
        """Bug caught: the daemon registers no module snapshot (stdb_rpc -m snapshot reaches the unknown-module
        refusal), or answers it otherwise than the record run on its own."""
        want = self.run_(self.args)
        daemon.start()
        self.addCleanup(lambda: [m[0].close() for m in [tables.MEMS.pop(self.st, None)] if m and m[0]])
        fs = [(b"M", b"snapshot"), (b"F", self.st.encode())] + [(b"A", a.encode()) for a in self.args] + [(b"D", b"")]
        rc, out, err = rpchelp.rpc(daemon, *fs)
        self.assertEqual((rc, settled(out), err), (want[0], settled(want[1]), want[2]))

    def test_module_entry(self):
        """Bug caught: python3 -S -m pylib.snapshot has no __main__.py to run, or prints another record than the call
        in process. A process of its own, as the entry is what is checked: no call in this process runs it."""
        want = self.run_(self.args)
        r = subprocess.run([sys.executable, "-S", "-m", "pylib.snapshot", self.st, *self.args], cwd=CONVEYOR, capture_output=True,
                           text=True, timeout=120, check=False)
        self.assertEqual((r.returncode, settled(r.stdout)), (want[0], settled(want[1])), r.stderr)
        r = subprocess.run([sys.executable, "-S", "-m", "pylib.snapshot"], cwd=CONVEYOR, capture_output=True, text=True, timeout=60,
                           check=False)
        self.assertEqual((r.returncode, r.stderr.strip()), (2, assemble.USAGE))


def settled(out):
    """The record printed, less the two readings of the machine that move between two calls (the disk's free KB and
    the time the GitHub folder was read)."""
    r = json.loads(out)
    for k in ("diskFreeKb", "ghRead"):
        r["health"].pop(k)
    return r


def run_in(st, args):
    """assemble.run()'s (exit, stdout, stderr) in this process."""
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = assemble.run(st, args)
    return rc, out.getvalue(), err.getvalue()


class Reads(unittest.TestCase):
    def test_landed_list_and_test_cards(self):
        """Bug caught: the landed list (landedall(), as upread() maps it) or the cards with no GitHub issue (TACARDS, as
        the snapshot's jq reads them) read otherwise than the shell: a line with no issue number taken, a short line
        given no empty sha and time, a record with no list read as one, or a `was` that is not a list kept in tid."""
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(st=d)
            empty = {"tac": {}, "tid": {}, "queued": None}
            self.assertEqual((assemble.landedtsv(f), assemble.tacards(f)), ([], empty))
            write(os.path.join(d, "landed.tsv"), "c1\t4\tabc\t2026-11-10T01:00:00Z\nc2\t5\nc3\tx\nc4\n\n")
            self.assertEqual(assemble.landedtsv(f), [
                {"card": "c1", "issue": 4, "step": "landed", "sha": "abc", "time": "2026-11-10T01:00:00Z"},
                {"card": "c2", "issue": 5, "step": "landed", "sha": "", "time": ""}])
            p = os.path.join(d, "testactions", "cards.json")
            for text, want in (("", empty), ("[]", empty), ('{"cards": 1}', {"tac": {}, "tid": {}, "queued": None})):
                write(p, text)
                self.assertEqual(assemble.tacards(f), want, text)
            es = [{"id": "t1", "card": "c1", "body": "b", "was": ["c0"]}, {"id": "t2"}, {"card": "c9", "filed": 7}, 3]
            write(p, json.dumps({"cards": es}))
            self.assertEqual(assemble.tacards(f), {
                "tac": {"c1": {"body": "b", "filed": None, "filedUrl": None}, "c9": {"body": None, "filed": 7, "filedUrl": None}},
                "tid": {"t1": {"card": "c1", "all": ["t1", "c1", "c0"]}, "t2": {"card": None, "all": ["t2"]}}, "queued": es[:3]})
            write(p, json.dumps({"cards": [{"id": "t1", "was": "c0"}, {"id": "t2"}]}))
            self.assertEqual(assemble.tacards(f)["tid"], {})


class Turn(unittest.TestCase):
    # A fixture of its own (the case appends to its records), and the same patches as Assemble's cases.
    setUpClass, tearDownClass = classmethod(Assemble.setUpClass.__func__), classmethod(Assemble.tearDownClass.__func__)
    setUp = Assemble.setUp
    st: str
    args: list

    def test_state_call_waits_for_the_snapshots_read(self):
        """Bug caught: in the daemon the snapshot reads the folder's database in memory outside the folder's turn, so a
        state call of the same folder (staterun()) writes the records in the middle of the snapshot's read. What must
        stay true: a state call through the daemon waits while the snapshot's read of that folder holds the turn. The
        snapshot is paused inside its read of the card lines; a `stdb append cards` sent through the daemon then must
        wait for the turn, the records unchanged, and go on once the read ends; the snapshot holds the records as they
        were. Two daemon calls in threads, as the daemon serves each call in a thread of its own: the wait is on the
        turn's lock, which no call in one thread can show."""
        daemon.start()
        self.addCleanup(lambda: [m[0].close() for m in [tables.MEMS.pop(self.st, None)] if m and m[0]])
        paused, go, waited, ended = threading.Event(), threading.Event(), threading.Event(), threading.Event()

        class Turnlock:
            """The folder's lock, which says when a caller has to wait for it."""
            def __init__(self):
                self.lock = threading.Lock()

            def __enter__(self):
                if not self.lock.acquire(blocking=False):
                    waited.set()
                    self.lock.acquire()
                return self

            def __exit__(self, *a):
                self.lock.release()
        setattr(tables, "NEWLOCK", Turnlock)  # noqa: B010 (a lock of another type than the module's)
        state = importlib.import_module("pylib.state")
        real, snap = state.answer, []

        def answer(db, q, a):
            if threading.current_thread() is snap[0] and (q, a) == ("lines", ["cards"]) and not paused.is_set():
                paused.set()
                go.wait(60)
            return real(db, q, a)
        new = line("c20261110T040000-ex-12", 12, "picked", "04:00:00", title="twelve")
        got = {}

        def call(name, *fs):
            got[name] = rpchelp.rpc(daemon, *fs)
            if name == "append":
                ended.set()
                waited.set()
        snap.append(threading.Thread(target=call, args=("snapshot", (b"M", b"snapshot"), (b"F", self.st.encode()),
                                                        *[(b"A", a.encode()) for a in self.args], (b"D", b""))))
        app = threading.Thread(target=call, args=("append", (b"F", self.st.encode()), (b"A", b"append"), (b"A", b"cards"), (b"D", b""),
                                                  (b"I", (new + "\n").encode()), (b"E", b"")))
        with mock.patch.object(state, "answer", answer):
            snap[0].start()
            self.assertTrue(paused.wait(60), "the snapshot never read the card lines")
            app.start()
            waited.wait(60)
            with open(os.path.join(self.st, "cards.jsonl"), encoding="utf-8") as f:
                during = (ended.is_set(), f.read())
            go.set()
            for t in (snap[0], app):
                t.join(60)
        self.assertEqual(during, (False, "".join(x + "\n" for x in CARDS)), "the append did not wait for the snapshot's turn")
        self.assertEqual(got["append"][0], 0, got["append"])
        with open(os.path.join(self.st, "cards.jsonl"), encoding="utf-8") as f:
            self.assertEqual(f.read().splitlines()[-1], new)
        rc, out, err = got["snapshot"]
        self.assertEqual((rc, [c["card"] for c in json.loads(out)["belt"]]), (0, [OPEN]), err)


if __name__ == "__main__":
    unittest.main()
