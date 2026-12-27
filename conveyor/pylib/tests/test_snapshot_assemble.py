# SPDX-License-Identifier: Apache-2.0
"""The snapshot's record assembled in one process from its source inputs (pylib/snapshot/assemble.py): a state
folder, a cards folder, main's checkout with its pack and the GitHub folder `watch` keeps, read by the package's
readers and given to snapmain.out(); the same record through the daemon (stdb_rpc -m snapshot) and through
python3 -S -m pylib.snapshot; and the folder's turn each read of the state database takes in the daemon. Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_assemble.py."""
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/wakes.py
# unit: conveyor/pylib/snapshot/__main__.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/cardruns.py
# unit: conveyor/pylib/views.py
# unit: conveyor/pylib/rowsview.py
# unit: conveyor/pylib/snapshot/jqv.py
# unit: conveyor/pylib/snapshot/snapcost.py
# unit: conveyor/pylib/snapshot/metrics.py
# unit: conveyor/pylib/tables.py
import contextlib
import fcntl
import glob
import importlib
import io
import json
import os
import shlex
import shutil
import signal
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
parts = importlib.import_module("pylib.snapshot.parts")
healthin = importlib.import_module("pylib.snapshot.healthin")
daemon = importlib.import_module("pylib.daemon")
tables = importlib.import_module("pylib.tables")
rpchelp = importlib.import_module("pylib.tests.rpchelp")
snapfix = importlib.import_module("pylib.tests.snapfix")
oldhelpers = importlib.import_module("pylib.tests.oldhelpers")
cardruns = importlib.import_module("pylib.cardruns")

asmfix = importlib.import_module("pylib.tests.asmfix")
# The fixture this file shares with test_snapshot_steppills.py (asmfix.py).
NOW, LANDED, OPEN, UNPUSHED, PACK, ISSUES, CARDS = asmfix.NOW, asmfix.LANDED, asmfix.OPEN, asmfix.UNPUSHED, asmfix.PACK, asmfix.ISSUES, asmfix.CARDS
line, write, fixture, putback, run_in = asmfix.line, asmfix.write, asmfix.fixture, asmfix.putback, asmfix.run_in


class Assemble(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.st, cls.args = fixture(cls.dir)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir, ignore_errors=True)

    def setUp(self):
        putback(self)

    def run_(self, args):
        return run_in(self.st, args)

    def test_foreman_delivery(self):
        """A stale consumer must not hide a disconnected chat or the wakes left when monitoring expires."""
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(parts, "foremandir", return_value=folder):
            write(folder + "/session", "chat\n")
            lease = {"session": "chat", "mark": assemble.wakes.generation(os.stat(folder + "/session")),
                     "generation": "current", "activity": NOW, "heartbeat": NOW}
            consumer = {"session": "chat", "generation": "current", "heartbeat": NOW, "pid": 12, "started": "then"}

            def check(monitoring, delivery, summaries):
                write(folder + "/delivery.json", json.dumps(lease))
                write(folder + "/wait-consumer.json", json.dumps(consumer))
                with mock.patch.object(assemble.wakes, "alive", return_value=True):
                    rc, out, err = self.run_(self.args)
                self.assertEqual(rc, 0, err)
                self.assertEqual(json.loads(out)["foreman"]["delivery"], {
                    "monitoring": monitoring, "delivery": delivery, "pendingCount": len(summaries), "pendingSummary": summaries})

            check("running", "armed", [])
            consumer["generation"] = "old"
            check("running", "missing", [])
            write(folder + "/pending/b.wake", "x" * 201)
            write(folder + "/pending/a.wake", "blocked\nprivate details\n")
            check("running", "missing", ["blocked", "x" * 200])
            lease["activity"] -= 4 * 3600
            check("expired", "missing", ["blocked", "x" * 200])

    def test_record_from_source_inputs(self):
        """Bug caught: snapmain.out() is given inputs no reader collects (no assemble.py), so the record is never made
        from the state folder: here the landed card, the card on the belt and the issue the pick takes next must come
        from cards.jsonl and the GitHub folder's issues alone. And the snapshot is whole, not the shell's intermediate
        record: what the shell adds after it is there (each column's since from the moved.json it writes, HISTORY and
        historySum, the Declined part, reviewerRates, selfheals, prices, the card commands), and cols is not."""
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        r = json.loads(out)
        # Retired trials must neither enter costs nor ask the owner for a decision.
        self.assertNotIn("trials", r["cost"])
        self.assertNotIn("pick", r["needsYou"])
        self.assertEqual([c["card"] for c in r["landed"]], [LANDED], out[:600])
        self.assertEqual([c["card"] for c in r["belt"]], [OPEN], out[:600])
        self.assertEqual([x["issue"] for x in r["queue"]["order"]], [11], out[:600])
        self.assertEqual([r["day"], r["health"]["time"], r["landedCount"]], ["2026-11-10", "2026-11-10T12:00:00Z", 1])
        self.assertEqual(r["testSlots"], {"used": 0, "of": 2})
        with open(os.path.join(self.st, "moved.json"), encoding="utf-8") as f:
            self.assertEqual({k: v["col"] for k, v in json.load(f).items()}, {"4": "held", "5": "belt", "11": "queue"})
        # HISTORY carries the snapshot's day: the Board lays its landings only into a record of that day.
        with open(os.path.join(self.st, "history.json"), encoding="utf-8") as f:
            self.assertEqual([(h := json.load(f))["day"], [c["card"] for c in h["landed"]]], ["2026-11-10", [LANDED]])
        self.assertEqual((r["queue"]["order"][0]["since"], r["open"]["held"][0]["since"], "cols" in r), ("2026-11-10T12:00:00Z",) * 2 + (False,))
        self.assertRegex(r["historySum"], "^[0-9]+-[0-9]+$")
        self.assertEqual([r[k] for k in ("declined", "declinedRest", "reviewerRates", "landedEstimate")], [[], [], [], 0])
        # The card commands come from the open card's lines through assemble's acts input: given {} it shows [].
        self.assertEqual((r["selfheals"]["entries"], r["belt"][0]["acts"], r["prices"]["overrides"], bool(r["prices"]["builtIn"])),
                         ([], ["shut"], {}, True))
        # Suite-machine defaults flow from control-defaults.json through assemble -> snapmain for the Board.
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            self.assertEqual(r["suiteDefaults"], json.load(f)["defaults"]["suiteMachine"])

    def test_guard_windows_do_not_split_jitter_or_charge_restart_gaps(self):
        os.environ.pop("CONVEYOR_STDB_MEM", None)
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["metrics"]["guardWindows"], [])

        # A version 2 database without guardlog used to break the next snapshot before it read the transitions.
        with contextlib.closing(tables.connect(self.st)) as db:
            db.execute("DROP TABLE guardlog")
            db.execute("DELETE FROM files WHERE name = 'guardlog'")
            db.execute("PRAGMA user_version=2")

        def at(hm):
            return f"2026-11-10T{hm}:00Z"

        def history(name, rows):
            path = os.path.join(self.st, name + ".jsonl")
            self.addCleanup(os.unlink, path)
            write(path, "".join(json.dumps(r) + "\n" for r in rows))

        history("limit", [{"time": at("02:00"), "pct": 50, "fiveHourPct": 81, "fiveHourResetsAt": at("06:00")},
                          {"time": at("02:10"), "pct": 66, "fiveHourResetsAt": at("06:01")},
                          {"time": at("02:20"), "account": "other", "pct": 75, "fiveHourResetsAt": at("06:00")},
                          *[{"time": f"2026-11-{d:02}T02:00:00Z", "pct": 1, "fiveHourResetsAt": f"2026-11-{d:02}T06:00:00Z",
                             "account": a} for d in range(1, 8) for a in ("", "other", "third")]])
        history("guard-transitions", [{"time": at(t), "event": e, "account": a, "window": "seven_day", "resetsAt": at("12:00")}
                                      for t, e, a in [("02:05", "hold", ""), ("04:00", "change", "other"), ("04:05", "clear", "other")]])
        history("samples", [{"time": at("02:06"), "slots": 0, "state": "paused by guard", "wait": {"5": "guard"}},
                            {"time": at("03:55"), "slots": 0, "state": "paused by guard"},
                            {"time": at("04:01"), "slots": 1, "state": "running", "wait": {"5": "guard", "6": "guard"}}])
        path = os.path.join(self.st, "cards.jsonl")
        self.addCleanup(write, path, "\n".join(CARDS) + "\n")
        write(path, "\n".join([*CARDS, line(OPEN, 5, "warm", "02:10:00"),
                               line(OPEN, 5, "warm", "07:00:00", pingedAt=at("02:15"), result="failed",
                                    reason="the ping read none of the session's cache (cache write 12 tokens): the cache had gone cold")]) + "\n")
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        windows = json.loads(out)["metrics"]["guardWindows"]
        self.assertEqual(len(windows), 20)
        self.assertEqual(windows[:2], [
            {"account": "", "resetsAt": at("06:01"), "peakFiveHourPct": 81, "peakWeeklyPct": 66, "guardSec": 120, "holds": 1, "warmPings": 2, "warmCold": 1},
            {"account": "other", "resetsAt": at("06:00"), "peakFiveHourPct": None, "peakWeeklyPct": 75, "guardSec": 60, "holds": 0, "warmPings": 0, "warmCold": 0}])

    def test_all_projects_daily_limit_in_health(self):
        """Bug caught: the snapshot's health said "running" under `conveyor.sh machine daylimit 1` with $0.90 spent
        today and the project's own daily limit off, so the Foreman said no loop is running for a loop the all-projects
        daily limit paused. The host file's one record is this project, its spend its loop's fresh day file."""
        host, day = os.path.join(self.dir, "host.json"), os.path.join(self.st, "cards.jsonl.day")
        write(host, json.dumps({"dayUsd": 1, "records": [{"repo": "ex", "main": os.path.join(self.dir, "main")}]}))
        write(day, '{"usd":0.9}\n')
        os.utime(day, (NOW, NOW))
        for p in (host, day):
            self.addCleanup(os.remove, p)
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        h = json.loads(out)["health"]
        self.assertEqual((h["state"], h["reason"]), ("paused by all-projects daily limit",
                         "today's spend of every project, $0.90, is 90% or more of the $1 all-projects daily limit"))

    def test_start_plan_inputs_reach_the_record(self):
        """Bug caught: the snapshot still publishes a separate model list that can go stale, or Start plan loses
        the research lane's reports. Check the newest first, with its "# " title, and
        a link in reports/ left out. The host file's one record is this project, with its research lane."""
        rw = os.path.join(self.dir, "research")
        host = os.path.join(self.dir, "host.json")
        write(host, json.dumps({"records": [{"repo": "ex", "main": os.path.join(self.dir, "main"), "lanes": {"research": {"worktree": rw}}}]}))
        write(os.path.join(rw, "reports", "2026-12-05", "queue.md"), "Intro\n# Queue latency\n")
        write(os.path.join(rw, "reports", "audit.md"), "no title here\n")
        os.utime(os.path.join(rw, "reports", "2026-12-05", "queue.md"), (NOW - 60, NOW - 60))
        os.utime(os.path.join(rw, "reports", "audit.md"), (NOW, NOW))
        os.symlink(host, os.path.join(rw, "reports", "link.md"))
        self.addCleanup(os.remove, host)
        self.addCleanup(shutil.rmtree, rw, True)
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        r = json.loads(out)
        self.assertNotIn("planModels", r)
        self.assertEqual(r["researchReports"], [{"path": "reports/audit.md", "title": ""},
                                                {"path": "reports/2026-12-05/queue.md", "title": "Queue latency"}])

    def test_price_table_not_run(self):
        """Bug caught: the snapshot drops the third value of parts.priced() (whether the price table ran) and shows the
        unpriced steps' sum, 0, as the dollars of today, the 7 days and a landed card, where it must show none (null);
        or a price table that cannot be loaded loses the cards themselves: the card on the belt, the landed card with
        its push, each with no dollars. Bug caught too: with the price table failing, every landing showed as pushed:
        UNPUSHED landed main's own commit, which no remote ref holds, so it stays unpushed."""
        path = os.path.join(self.st, "cards.jsonl")
        with open(path, encoding="utf-8") as f:
            was = f.read()
        self.addCleanup(write, path, was)
        sha = subprocess.run(["git", "-C", os.path.join(self.dir, "main"), "rev-parse", "HEAD"], check=True, capture_output=True,
                             text=True).stdout.strip()
        write(path, was + "".join(x + "\n" for x in (line(UNPUSHED, 6, "picked", "04:00:00", title="six"),
                                                     line(UNPUSHED, 6, "landed", "05:00:00", sha=sha, product=True))))
        with mock.patch.object(healthin, "dashboard", side_effect=OSError("dashboard_limit.py does not load")):
            rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        r = json.loads(out)
        self.assertEqual(([r["cost"][k] for k in ("today", "week", "perLanded")], r["prices"]), ([None] * 3, None), out[:600])
        self.assertEqual(([[c["card"], c["usd"]] for c in r["belt"]], sorted([c["card"], c["usd"], c["pushed"]] for c in r["landed"])),
                         ([[OPEN, None]], [[LANDED, None, True], [UNPUSHED, None, False]]), out[:600])

    def test_moved_out_part_not_landed(self):
        """Bug caught: a blocked split part the owner dropped with `shut <card id> --moved` ends with a closed line
        whose reason is MOVEDOUT; the row gave it no blockedAt (rows.jq reads the shut reasons alone), so landed()
        (metrics.py) read it as landed: Landed today listed it and landedCount counted it, though it did not land."""
        path, part = os.path.join(self.st, "cards.jsonl"), "c20261110T060000-ex-0"
        with open(path, encoding="utf-8") as f:
            was = f.read()
        self.addCleanup(write, path, was)
        mv = snapfix.quoted("lib/paths.sh", "MOVEDOUT")
        write(path, was + "".join(x + "\n" for x in (line(part, 0, "picked", "06:00:00", title="part", noIssue="Split part of #4"),
                                                     line(part, 0, "blocked", "06:30:00", result="fail", reason="build: failed"),
                                                     line(part, 0, "closed", "07:00:00", reason=mv))))
        rc, out, err = self.run_(self.args + [f"movedout={mv}"])
        self.assertEqual(rc, 0, err)
        r = json.loads(out)
        self.assertEqual(([c["card"] for c in r["landed"]], r["landedCount"]), ([LANDED], 1), out[:600])

    def test_build_p95_from_stage_times(self):
        """Bug caught (#2950): the Board's Old limit for the snapshot counted 30 s for a build that takes minutes, so
        the row showed on a healthy host. The build's health part gives snapshotBuildP95, the p95 of total over the
        last 50 builds of snapshot.json.times: here 10 older builds of 900 s go before 50 of 2.5 s to 125 s (shuffled,
        the 125 s first), so the p95 (the 48th of 50) is 120 s. A window of 51 takes a 900 s build in (122.5 s), and
        one of 49 drops the 125 s build (117.5 s). With 4 builds it is null: the Board keeps its 30 s."""
        path = os.path.join(self.st, "snapshot.json.times")
        self.addCleanup(lambda: os.path.exists(path) and os.unlink(path))
        new = [i * 2.5 for i in range(1, 51)]
        new = new[-1:] + new[1:-1:2] + new[:-1:2]
        write(path, "".join(json.dumps({"ok": True, "s": {"python": 1.0, "total": t}}) + "\n" for t in [900.0] * 10 + new))
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["health"]["snapshotBuildP95"], 120.0)
        write(path, "".join(json.dumps({"s": {"total": t}}) + "\n" for t in (300.0, 400.0, 500.0, 600.0)))
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        self.assertIsNone(json.loads(out)["health"]["snapshotBuildP95"], "4 builds give a p95")

    def test_health_gives_the_run_state_and_nowmax(self):
        """Bug caught: the Board judged a Run it sent before the next snapshot with its own copy of the picker's
        checks, and promised Start now a slot beyond the cap with no count of how many the engine runs there. Health
        gives both from the engine: runState, the state of the record with mode run (here a stopped record that
        would run), and nowMax, the fact NOWMAX (nowmax=3 in the fixture's facts)."""
        ctl = os.path.join(self.st, "control.json")
        self.addCleanup(write, ctl, "{}\n")
        write(ctl, '{"mode": "stop"}\n')
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        h = json.loads(out)["health"]
        self.assertEqual([h["state"], h["runState"], h["nowMax"]], ["stopped", "running", 3], out[:600])
        # Bug caught (self-heals h18e91fc6c6c9): hardcoding runState to "running" passed the no-limit case above; a
        # stopped record under a daily limit must report that limit in runState, and an unreadable record gives None.
        host, day = os.path.join(self.dir, "host.json"), os.path.join(self.st, "cards.jsonl.day")
        write(host, json.dumps({"dayUsd": 1, "records": [{"repo": "ex", "main": os.path.join(self.dir, "main")}]}))
        write(day, '{"usd":0.9}\n')
        os.utime(day, (NOW, NOW))
        for p in (host, day):
            self.addCleanup(os.remove, p)
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        h = json.loads(out)["health"]
        self.assertEqual([h["state"], h["runState"]], ["stopped", "paused by all-projects daily limit"], out[:600])
        write(ctl, "{\n")
        rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        h = json.loads(out)["health"]
        self.assertEqual([h["state"], h["runState"]], ["control record unreadable", None], out[:600])

    def test_health_dayends_is_the_build_hosts_midnight(self):
        """Bug caught: the Foreman, polling a build host over SSH, judged a daily-limit pause by its own local date, so
        a host in another zone whose limit had reset still read as paused. health.dayEnds is the build host's next
        local midnight: at NOW (12:00Z) in XST+5 (07:00 local), 05:00Z the next day, not UTC's 00:00Z. The zone is
        the build's tz fact (lib/snapshot.sh passes its TZ), as the fixture's tz=UTC is."""
        rc, out, err = self.run_([x for x in self.args if not x.startswith("tz=")] + ["tz=XST+5"])
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["health"]["dayEnds"], "2026-11-11T05:00:00Z", out[:600])

    def test_control_read_before_records(self):
        """Bug caught: the control record is read live after the card records are copied, so a hold a split puts
        between the two reads (splitcheck(), lib/slices.sh: the split line first, then the hold) shows its issue
        held with no split line in the copied records. Here the hold of #11 is written while the copy reads the
        records: the snapshot must show the control record as it was before, with #11 still queued."""
        ctl = os.path.join(self.st, "control.json")
        self.addCleanup(write, ctl, "{}\n")
        real = records.ask

        def ask(folder, qs):
            if qs and qs[0][0] == "since" and qs[0][1][:1] == ["cards"] and len(qs) > 1:
                write(ctl, '{"held": [11]}\n')
            return real(folder, qs)
        with mock.patch.object(records, "ask", ask):
            rc, out, err = self.run_(self.args)
        self.assertEqual(rc, 0, err)
        with open(ctl, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["held"], [11], "the hold was not written during the copy")
        r = json.loads(out)
        self.assertEqual([x["issue"] for x in r["queue"]["order"]], [11], out[:600])

    def test_adopt_lock_limit(self):
        """Bug caught (#1489, the Python port of the shell's t_snaplimit): the snapshot's adopt of new issues waited on
        the card records' lock past its limit, wrote its hold without the lock, or gave up the copy with it. Here
        another writer holds the lock past the limit (1 s) while the control record holds every issue from #0 on and
        has seen none: copy() must return 3 (the copy taken, the hold not saved) and leave the control record as it was."""
        ctl = os.path.join(self.st, "control.json")
        self.addCleanup(write, ctl, "{}\n")
        was = '{"start":"held","startHeld":[{"from":0,"to":null}]}\n'
        write(ctl, was)
        f = assemble.Facts(self.st, assemble.parse([*self.args, "locklimit=1"]))
        err = io.StringIO()
        with open(f.state, "a", encoding="utf-8") as other:
            fcntl.flock(other, fcntl.LOCK_EX)
            k, rc = records.copy(f, ISSUES, err)
        self.assertEqual(rc, 3, f"copy() of a lock held past its limit: {err.getvalue()}")
        # Bug caught too (self-heals batch): the adopt gave up with no word on err, so no log said the new issues
        # were not held, as lockedfor() says a step that ran out of time.
        self.assertIn("conveyor: the snapshot's adopt ran out of time: the card records' lock was not free within 1 s", err.getvalue())
        with open(ctl, encoding="utf-8") as h:
            self.assertEqual(h.read(), was, "adopt wrote its hold without the card records' lock")
        self.assertIn(LANDED, "".join(k.cards), "the copy was not taken once adopt gave up")
        # The same record with the lock free: adopt holds the new issues, so the fixture does reach the hold.
        k, rc = records.copy(f, ISSUES, err)
        with open(ctl, encoding="utf-8") as h:
            self.assertEqual((rc, json.load(h).get("held")), (0, [4, 5, 11]), err.getvalue())

    def test_pause_hook_points(self):
        """Bug caught: the Python build has no pause points, so a case that holds the build through CONVEYOR_SNAP_HOOK
        (snaphook(), lib/views.sh) never holds it. The hook must run with one argument at copied, rows, health,
        cardruns and tests (the tests part computed, none kept), in that order, and the build must wait for it: here it is held at copied until the case lets it go.
        Bug caught too: the hook was read from the build's own environment, which the daemon's build (stdb_rpc -m
        snapshot) has not, so a case held no daemon build (snapshotlate, pushblockpickafter): the hook is the fact
        snaphook, here with no CONVEYOR_SNAP_HOOK in the environment. An empty fact, or none, runs nothing, though the
        environment names a hook."""
        with tempfile.TemporaryDirectory() as d:
            log, at, go, hook = (os.path.join(d, n) for n in ("log", "at", "go", "hook"))
            os.mkfifo(at)
            os.mkfifo(go)
            write(hook, f'#!/bin/sh\necho "$#:$1" >> {shlex.quote(log)}\n'
                        f'[ "$1" != copied ] || {{ echo > {shlex.quote(at)}; read -r _ < {shlex.quote(go)}; }}\n')
            os.chmod(hook, 0o755)
            os.environ.pop("CONVEYOR_SNAP_HOOK", None)
            # No kept part, as on a fresh fixture: the tests part is computed, so its point runs too. Bug caught: the
            # case passed only when an earlier case of the class had kept the tests part, and failed run alone.
            shutil.rmtree(os.path.join(self.st, parts.PARTS), ignore_errors=True)
            got = []

            def build():
                got.append(self.run_([*self.args, f"snaphook={hook}"]))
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
                self.assertEqual(f.read().split(), ["1:copied", "1:rows", "1:health", "1:cardruns", "1:tests"])
            os.environ["CONVEYOR_SNAP_HOOK"] = hook
            with mock.patch.object(procs.subprocess, "run") as run:
                procs.snaphook(assemble.Facts(self.st, assemble.parse([*self.args, "snaphook="])), "rows")
                procs.snaphook(assemble.Facts(self.st, assemble.parse(self.args)), "rows")
            run.assert_not_called()

    def test_pushed_red_fix_with_empty_remote_facts(self):
        """Bug caught: with the facts remote= and branch= empty (read them from the pack, facts.py), health's push read
        kept the empty values (setdefault), so the main-red queue checked refs/remotes// and showed a push-only fix
        still queued after its commit reached origin/main. Here the first fix's commit is on refs/remotes/origin/main
        and no pushed record names it: it must leave the queue's red list, while a second push-only fix whose commit
        the remote lacks stays (so a snapshot that drops every push-only fix, or reads no red record, fails too)."""
        main, red = os.path.join(self.dir, "main"), os.path.join(self.st, "mainred.json")

        def git(*a):
            return snapfix.gitdo(main, *a)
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

    def test_presets_hand_no_missing_cli(self):
        """Bug caught: presetlist() looked each CLI of clinames up on the caller's path on every snapshot, to hand the
        preset list a missing word (here codex and opencode, on no path=) that the list (listing(), control/presets.py)
        never reads. The snapshot (assemble.run(), presetlist()'s caller) hands missing= empty."""
        ctl = importlib.import_module("pylib.control")
        words = []

        def spy(w, needed):  # the words presetlist() hands the preset reader, then the real reader
            words.extend(x for x in w if x.startswith("missing="))
            return real(w, needed)
        real = ctl.options
        args = [a for a in self.args if not a.startswith("clinames=")] + [
            "clinames=codex opencode", f"path={self.dir}/nobin", f"presets0={self.dir}/nopresets0.json",
            f"presets={self.dir}/nopresets.json", "presettop=[]", "presetrules=[]", "suitetag=conveyor-suite-ex"]
        # Bug caught (self-heals h62e18dd74c8d): asmfix.fixture() wrote no github/gh, so run_() ran the host's gh.
        real_run, gh_calls = healthin.subprocess.run, []

        def no_gh(cmd, *a, **k):
            if cmd and cmd[0] == "gh":
                gh_calls.append(cmd)
            return real_run(cmd, *a, **k)
        with mock.patch.object(ctl, "options", spy), mock.patch.object(healthin.subprocess, "run", side_effect=no_gh):
            rc, _out, err = self.run_(args)
        self.assertEqual(rc, 0, err)
        self.assertEqual(gh_calls, [], f"snapshot ran the host's gh: {gh_calls}")
        self.assertEqual(words, ["missing="], "the snapshot handed the preset list a missing word it never reads")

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


def ended(card, issue, t, stop, res="NO-GO"):
    """A card's review line; with stop, the one that ended its reviews (loopstop(), lib/card.sh)."""
    return line(card, issue, "review", t, result=res, **({"stop": stop, "pass": 1, "rounds": 0} if stop else {}))


class ReviewStops(unittest.TestCase):

    def setUp(self):
        putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = fixture(d)

    def test_last_review_line_of_the_last_fifty_cards(self):
        """Bug caught: the record's reviewStops counts more or other cards than the last 50 that ended their reviews
        (the oldest, c400's max-reviews, is the 52nd), counts a card by a review line other than its last (c410 ended
        on new-p2 and was reviewed again, c1's first review had no stop), counts landed cards alone (none of these
        landed), or orders two cards of one second by the place of their lines, which the archive or `retry` changes,
        not by card id: c501's repeat is written before c500's go, both at 05:00:00, and c501's id is the later, so
        its repeat is the newer and c500's go falls out of the 50."""
        cards = [line("c20261110T040000-ex-400", 400, "picked", "04:00:00"), ended("c20261110T040000-ex-400", 400, "04:00:30", "max-reviews"),
                 ended("c20261110T090000-ex-501", 501, "05:00:00", "repeat"), ended("c20261110T080000-ex-500", 500, "05:00:00", "go", "GO")]
        for i in range(1, 50):
            c, t = f"c20261110T0{5 + i // 60}{i % 60:02d}00-ex-{i}", f"0{5 + i // 60}:{i % 60:02d}:30"
            cards += [line(c, i, "picked", t), ended(c, i, t, "go", "GO")]
        cards += [ended("c20261110T050100-ex-1", 1, "05:00:40", None),  # c1's first review: a fix round followed
                  ended("c20261110T064000-ex-410", 410, "06:40:00", "new-p2"), ended("c20261110T064000-ex-410", 410, "06:41:00", None)]
        write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in CARDS + cards))
        rc, out, err = run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["reviewStops"], {"go": 49, "newP2": 0, "maxReviews": 0, "repeat": 1, "other": 0})


class SameBytes(unittest.TestCase):
    def test_old_and_new_helpers_write_the_same_snapshot(self):
        """Bug caught: a helper that does its repeated work once a build (views.text() and enc(), cardruns.epoch(),
        jqv.jin(), and sort_by(), group_by() and unique() by one key a value) changes a byte of the snapshot, here of
        records with a quote, a backslash, non-ASCII letters, DEL and a float; or a memo kept from an earlier build
        gives this one a stale result: the wrong time planted for the landed line's time must not reach the
        snapshot, as build() empties the memos when it starts. Each build in a new fixture at the same path, as a
        second build in one folder reads the files the first one kept. The wall clock advances ten minutes while
        the fixture's snapshot time, commit, GitHub read, disk space, cores and available tools stay fixed."""
        putback(self)
        os.environ.update(GIT_AUTHOR_DATE="2026-11-10T00:00:00Z", GIT_COMMITTER_DATE="2026-11-10T00:00:00Z")
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        odd = [line("c20261110T060000-ex-6", 6, "picked", "06:00:00", title='say "hi" \\ to Zoë\x7f'),
               line("c20261110T060000-ex-6", 6, "blocked", "06:30:00", reason='build: ünïcode "quoted" \\ failed', took=1.5)]
        outs = []
        for clock, helpers in ((NOW, oldhelpers.patched), (NOW + 600, contextlib.nullcontext)):
            shutil.rmtree(d)
            os.makedirs(d)
            st, args = fixture(d)
            write(os.path.join(st, "cards.jsonl"), "".join(x + "\n" for x in CARDS + odd))
            # A live serena --version can time out on just one build. Keep tool lookup and Git refs local.
            args.extend([f"path={d}/cards", f"benchsource={d}/main"])
            os.utime(os.path.join(d, "github", "gh"), (NOW, NOW))
            cardruns.EPOCHS["2026-11-10T03:00:00Z"] = 0
            with helpers(), mock.patch("time.time", return_value=clock), \
                    mock.patch.object(procs, "dfk", return_value=1000), mock.patch.object(procs, "ncpu", return_value=2):
                rc, out, err = run_in(st, args)
            self.assertEqual(rc, 0, err)
            outs.append(out)
        if outs[0] != outs[1]:
            self.fail(asmfix.snapshot_diff(*outs))
        self.assertIn("Zoë", outs[1])


class Reads(unittest.TestCase):
    def test_landed_list_and_test_cards(self):
        """Bug caught: the landed list (landedall(), as the server maps it) or the cards with no GitHub issue (TACARDS, as
        the snapshot's jq reads them) read otherwise than the shell: a line with no issue number taken, a short line
        given no empty sha and time, a record with no list read as one, or a `was` that is not a list kept in tid."""
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(st=d)
            empty = {"tac": {}, "tid": {}, "queued": None}
            self.assertEqual((records.landedtsv(f), assemble.tacards(f)), ([], empty))
            write(os.path.join(d, "landed.tsv"), "c1\t4\tabc\t2026-11-10T01:00:00Z\nc2\t5\nc3\tx\nc4\n\n")
            self.assertEqual(records.landedtsv(f), [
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


class EmptyRead(unittest.TestCase):
    def setUp(self):
        putback(self)

    def test_board_clears_wait_after_last_followup_closed(self):
        """Bug caught (#3050): #7 landed and filed its one follow-up #9, which then closed without landing, and no open
        issue was left: an empty list has no readAt, so the Board kept the card with no GitHub issue that depends on
        #7 waiting on it. The snapshot reads the empty read's time from issuesread.json (inputs() gives ISSUESREAD to
        cards.readat()). The card that waits with no file is test_queue_cards_empty_read (test_snapshot_parts.py)."""
        with tempfile.TemporaryDirectory() as d:
            st, args = fixture(d)
            with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as f:
                f.writelines(line("c20261110T050000-ex-7", 7, s, t, **kw) + "\n" for s, t, kw in (
                    ("picked", "05:00:00", {"title": "seven"}), ("landed", "05:00:01", {"sha": "b" * 40, "product": True, "filing": True}),
                    ("filed", "05:00:02", {"followups": [9]})))
            write(os.path.join(st, "testactions", "cards.json"), json.dumps({"cards": [
                {"id": "e1", "card": None, "title": "Needs 7", "time": "2026-11-10T06:00:00Z", "body": "Do it.\nDepends on: #7", "released": True}]}))
            write(os.path.join(d, "github", "issues"), "[]")
            write(os.path.join(st, "issuesread.json"), '{"readAt":"2026-11-10T07:00:00Z"}\n')
            rc, out, err = run_in(st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual([c["waitsFor"] for c in json.loads(out)["queue"]["cards"]], [[]], out[:600])


class QueueRecords(unittest.TestCase):
    def setUp(self):
        putback(self)

    def test_queue_reads_the_card_records(self):
        """The queue's waits come from the card records the build reads (inputs(), snapbelt.queue()). Bugs caught
        (review): the split and filing checks passed their inputs to cards.py by hand, so a build that did not pass
        them on still showed slice s1 of #5, whose split card cS was given back before a split line recorded its plan,
        as ready (no wait on #5), and #8's wait on #7, whose landed card still files its follow-ups and whose issue a
        push closed, as "open, no card"."""
        with tempfile.TemporaryDirectory() as d:
            st, args = fixture(d)
            cs = "c20261110T040000-ex-5"
            with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as f:
                f.writelines(line(c, n, s, t, **kw) + "\n" for c, n, s, t, kw in (
                    (cs, 5, "picked", "03:59:00", {"title": "five"}),
                    (cs, 5, "start", "04:00:00", {"of": "file", "plan": {"cards": True, "split": {"verdict": "split", "slices": []}}}),
                    ("c20261110T050000-ex-7", 7, "picked", "05:00:00", {"title": "seven"}),
                    ("c20261110T050000-ex-7", 7, "landed", "05:00:01", {"sha": "b" * 40, "product": True, "filing": True})))
            write(os.path.join(st, "testactions", "cards.json"), json.dumps({"cards": [
                {"id": "s1", "card": None, "title": "S", "time": "2026-11-10T06:00:00Z", "label": "Split part of #5", "released": True,
                 "body": f"Follow-up of #5: slice 1 of 2. Conveyor card {cs} split #5.\nDo it."}]}))
            write(os.path.join(d, "github", "issues"), json.dumps(ISSUES + [{**ISSUES[0], "number": 8, "title": "eight", "body": "Depends on: #7"}]))
            rc, out, err = run_in(st, args)
            self.assertEqual(rc, 0, err)
            q = json.loads(out)["queue"]
            self.assertEqual([c["waitsFor"] for c in q["cards"]], [[5]])
            # The shared pick answer must keep the same split and filing waits on the Board.
            self.assertEqual({x["id"]: x["waitsFor"] for x in q["picks"]["waiting"] if "waitsFor" in x},
                             {"s1": [5], 8: [7]})
            self.assertEqual([w["waitsOn"] for w in q["waiting"] if w["issue"] == 8], [[{"issue": 7, "state": "filing its follow-ups"}]])


class Turn(unittest.TestCase):
    # A fixture for each case (each appends to its records), and the same patches as Assemble's cases.
    def setUp(self):
        putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = fixture(d)

    def test_state_call_waits_for_the_snapshots_card_read(self):
        """Bug caught: the card read of records.ask() (state.since() of cards) moved out of the folder's turn. The
        snapshot pauses at that read (waits())."""
        self.waits("since", lambda db, folder, a: a[:1] == ["cards"])

    def test_state_call_waits_for_the_snapshots_retried_read(self):
        """Bug caught: the retried read of records.ask() (state.answer() of lines retried) moved out of the folder's
        turn, the card read before it left in: a pause at the card read alone does not see it. The snapshot pauses at
        that read (waits())."""
        self.waits("answer", lambda db, q, a: (q, a) == ("lines", ["retried"]))

    def waits(self, name, at):
        """Bug caught: in the daemon the snapshot reads the folder's database in memory outside the folder's turn, so a
        state call of the same folder (staterun()) writes the records in the middle of the snapshot's read. What must
        stay true: a state call through the daemon waits while the snapshot's read of that folder holds the turn. The
        snapshot is paused inside its read, at the first call of state.<name> whose arguments at() takes: a read moved
        before the turn then pauses outside it, and the append goes on. A `stdb append cards` sent through the daemon
        then must wait for the turn, the records unchanged, and go on once the read ends; the snapshot holds the
        records as they were. Two daemon calls in threads, as the daemon serves each call in a thread of its own: the
        wait is on the turn's lock, which no call in one thread can show."""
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
        real, snap = getattr(state, name), []

        def read(*xs):
            if threading.current_thread() is snap[0] and at(*xs) and not paused.is_set():
                paused.set()
                go.wait(60)
            return real(*xs)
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
        with mock.patch.object(state, name, read):
            snap[0].start()
            self.assertTrue(paused.wait(60), f"the snapshot never made the state.{name} read the case pauses at")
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

    def test_copy_reads_mainred_and_records_under_one_lock(self):
        """Bug caught: copy() read the main-red record's push entries under MAINRED.lock and let the lock go before
        ask() copied the card records, so a fix card that redpick() (lib/mainred.sh) named and appended its picked line
        for between the two reads showed picked with no push entry naming it. What must stay true: the copy holds both
        or neither, as redheld() (lib/views.sh) reads them. The other writer acts at the weak point, the ask() of the
        records: it takes MAINRED.lock exclusive as redpick() does, without waiting (the copy holding it shared stops
        it), and once it has it names the fix card in the record and appends its picked line through the state module."""
        f = assemble.Facts(self.st, assemble.parse(self.args))
        p, red = f.path("MAINRED"), "c20261110T050000-ex-12"
        pick = line(red, 12, "picked", "05:00:00", title="Push blocked: lint fails on main")
        real = records.ask

        def picks():
            write(p, json.dumps({"reds": [{"card": red, "push": {"check": "lint"}}]}) + "\n")
            records.append(self.st, "cards", pick)

        def ask(folder, qs):
            if qs and qs[0][0] == "since":
                with open(p + ".lock", "a", encoding="utf-8") as lk:
                    try:
                        fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        pass  # the copy holds the lock: redpick() waits for it
                    else:
                        picks()
            return real(folder, qs)
        with mock.patch.object(records, "ask", ask):
            k, _ = records.copy(f, None, io.StringIO())
        both = ([x["card"] for x in k.redpush], any(red in x for x in k.cards))
        self.assertIn(both, (([], False), ([red], True)), "the copy holds the fix card's picked line with no push entry, or the reverse")
        if both[0] == []:
            # The pick waited for the copy: the next copy shows it whole, so the fixture does reach the pick.
            picks()
            k, _ = records.copy(f, None, io.StringIO())
            self.assertEqual(([x["card"] for x in k.redpush], any(red in x for x in k.cards)), ([red], True))


class Kept(unittest.TestCase):
    """The kept copy of the card records and the row summary (records.keepcopy(), rowsio.keptrows()), in the shell's
    files: cards.jsonl.copy (.at, .counts), cards.jsonl.rows and the counts file (snapshot.json.records). Each case has
    a fixture of its own, as each writes to the records. The state database's `since` answers and the runs of the view
    rows with kept states are noted through spies on the real functions."""

    def setUp(self):
        putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, args = fixture(d)
        self.recs, self.copyf, self.counts = (os.path.join(self.st, n) for n in ("cards.jsonl", "cards.jsonl.copy", "snapshot.json.records"))
        self.args = [*args, f"counts={self.counts}"]
        state, rowsview = importlib.import_module("pylib.state"), importlib.import_module("pylib.rowsview")
        self.since, self.rowsruns = [], []
        since, rows = state.since, rowsview.rows

        def spysince(db, folder, a):
            out = since(db, folder, a)
            self.since.append(out[0])
            return out

        def spyrows(lines, consts, kept=None):
            if kept is not None:
                self.rowsruns.append(f"{len(lines)}:{len(kept)}")
            return rows(lines, consts, kept)
        for p in (mock.patch.object(state, "since", spysince), mock.patch.object(rowsview, "rows", spyrows)):
            p.start()
            self.addCleanup(p.stop)

    def build(self):
        self.since.clear()
        self.rowsruns.clear()
        rc, out, err = run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        return json.loads(out)

    def text(self, name):
        with open(os.path.join(self.st, name), encoding="utf-8") as f:
            return f.read()

    def rowsof(self):
        """The row summary's card lines: its first line names the copy's lineage, which each whole copy makes anew."""
        return self.text("cards.jsonl.rows").split("\n", 1)[1]

    def add(self, *lines):
        with open(self.recs, "a", encoding="utf-8") as f:
            f.write("".join(x + "\n" for x in lines))

    def test_second_build_reads_the_new_line_alone(self):
        """Bug caught (#1564, snapbuilds under the Python build): each Python build read every card line from the state
        database and made every row from them, so the Board fell minutes behind on a long history. After one new line
        the second build must ask the database for the bytes past the first build's copy and get that line's bytes
        alone, give the view rows that line and its card's kept state alone, and keep rows and line counts equal to a
        whole build's. No build leaves its link to the kept copy."""
        self.build()
        size = os.path.getsize(self.recs)
        self.assertEqual((self.text("cards.jsonl.copy"), self.rowsruns), (self.text("cards.jsonl"), [f"{len(CARDS)}:0"]))
        self.assertEqual(self.text("cards.jsonl.copy.at").split()[3], str(size), "the .at line is not <end> <mark> <lineage> <bytes>")
        one = self.rowsof()
        nl = line(OPEN, 5, "build", "02:10:00")
        self.add(nl)
        self.build()
        two = self.rowsof()
        got = self.since[0].split()
        self.assertEqual((got[0], got[3]), (str(size), str(len(nl) + 1)), f"the database's since answer after one new line: {self.since}")
        self.assertEqual(self.rowsruns, ["1:1"], "the view rows was given other than the new line and its card's kept state")
        self.assertEqual(self.text("cards.jsonl.copy"), self.text("cards.jsonl"))
        self.assertEqual(sorted(self.text("snapshot.json.records").splitlines()), sorted([f"2\t{LANDED}", f"3\t{OPEN}"]))
        mine = [x for x in two.splitlines() if x.startswith(json.dumps(OPEN))]
        self.assertTrue(len(mine) == 1 and mine[0] not in one, f"the second build's rows do not show {OPEN}'s new line: {mine}")
        self.assertEqual(glob.glob(self.copyf + ".r*"), [], "a build left its link to the kept copy")
        os.remove(os.path.join(self.st, "cards.jsonl.rows"))
        self.build()
        self.assertEqual(self.rowsruns, [f"{len(CARDS) + 1}:0"], "the reference build was not a whole one")
        self.assertEqual(two, self.rowsof(), "the rows after one new line differ from a whole build's")

    def test_rewritten_records_are_read_whole(self):
        """Bug caught (snaprewrite under the Python build): a copy and a summary kept from before a rewrite of the
        records (`retry` moves a card's lines out) are no longer the records' first bytes, and reading on past their
        end keeps the moved card. Rewritten in place with two lines of a new card past the old end: the next build
        must read the whole records, and its rows lose the moved card, gain the new one and equal a whole build's."""
        self.build()
        new = "c20261110T040000-ex-12"
        rest = [x for x in CARDS if LANDED not in x] + [line(new, 12, "picked", "04:00:00", title="twelve")] + [
            line(new, 12, "build", f"04:0{t}:00") for t in range(1, 5)]
        write(self.recs, "".join(x + "\n" for x in rest))
        self.assertGreater(os.path.getsize(self.recs), len(self.text("cards.jsonl.copy")), "the fixture's rewrite is not longer")
        self.build()
        self.assertEqual(self.since[0].split()[0::3], ["0", str(os.path.getsize(self.recs))], f"the since answer: {self.since}")
        self.assertEqual((self.text("cards.jsonl.copy"), self.rowsruns), (self.text("cards.jsonl"), [f"{len(rest)}:0"]))
        two = self.rowsof()
        self.assertEqual([json.loads(x.split("\t")[0]) for x in two.splitlines()], [OPEN, new])
        os.remove(os.path.join(self.st, "cards.jsonl.rows"))
        self.build()
        self.assertEqual(two, self.rowsof(), "the rows after the rewrite differ from a whole build's")

    def test_stale_kept_files_read_whole(self):
        """Bug caught: a kept copy that cannot be trusted (its .at line garbled or empty, its counts or the copy gone)
        read on from a wrong place, and a row summary with a line of another shape failed the build. Each must make
        the next build read the whole records (since from 0, or the view rows given every line), with rows equal to a
        whole build's. Two new lines of two cards first, so the summary holds the cards they name."""
        self.build()
        self.add(line(OPEN, 5, "build", "02:10:00"), line("c20261110T040000-ex-12", 12, "picked", "04:00:00", title="twelve"))
        self.build()
        self.assertEqual(self.rowsruns, ["2:1"], "two new lines of two cards (one new) are not read past the summary")
        whole = self.rowsof()
        for name, how in ((".at", "x 1"), (".at", ""), (".counts", None), ("", None)):
            with self.subTest(file=f"cards.jsonl.copy{name}", text=how):
                p = self.copyf + name
                if how is None:
                    os.remove(p)
                else:
                    write(p, how)
                self.build()
                self.assertEqual(self.since[0].split()[0], "0", f"with {p} as {how!r} the build did not read the whole records")
                self.assertEqual((self.text("cards.jsonl.copy"), self.rowsof()), (self.text("cards.jsonl"), whole))
        write(os.path.join(self.st, "cards.jsonl.rows"), self.text("cards.jsonl.rows").replace("\t", " ", 1))
        self.build()
        self.assertEqual((self.rowsruns, self.rowsof()), ([f"{len(CARDS) + 2}:0"], whole), "a summary line of another shape")

    def test_unread_since_answer_stops_the_build(self):
        """Bug caught: a `since` answer whose first line is not `<from> <end> <mark> <bytes>` was taken as a copy of
        no new line, and the build went on from a copy that is not the records. It must stop (exit 1, no record) and
        say the copy could not be taken, leaving no link and the kept copy as it was."""
        self.build()
        kept = self.text("cards.jsonl.copy")
        self.add(line(OPEN, 5, "build", "02:10:00"))
        for first in ("", "1 2 x", "a 2 x 4"):
            with self.subTest(first=first), mock.patch.object(records.state, "since", lambda db, folder, a, first=first: [first]):
                rc, out, err = run_in(self.st, self.args)
                self.assertEqual((rc, out), (1, ""), err)
                self.assertIn("cannot copy the card records", err)
                self.assertEqual((self.text("cards.jsonl.copy"), glob.glob(self.copyf + ".r*")), (kept, []))

    def test_dropped_line_reads_on_by_sum(self):
        """Bug caught: with a line the check drops from the copy (a step a newer engine writes), the copy read is not
        the kept copy, so its lineage cannot name the summary (the shell's READG=''): the summary is summed by the
        crc of the lines read instead. The next build after one more line must still read on past the summary (the
        view rows given that line and its card's state alone), with rows equal to a whole build's."""
        self.add(line(OPEN, 5, "zzlater", "02:05:00"))
        self.build()
        self.assertEqual(self.rowsruns, [f"{len(CARDS)}:0"], "the dropped line was given to the view rows")
        self.add(line(OPEN, 5, "build", "02:10:00"))
        self.build()
        self.assertEqual(self.rowsruns, ["1:1"], "the build after a dropped line did not read on past the summary")
        two = self.rowsof()
        os.remove(os.path.join(self.st, "cards.jsonl.rows"))
        self.build()
        self.assertEqual(two, self.rowsof(), "the rows after a dropped line differ from a whole build's")

    def test_held_build_keeps_its_copy(self):
        """Bug caught (snapcopyheld under the Python build): a build reads the kept copy through its link
        (cards.jsonl.copy.r<pid>), the same file. A second build that adds a new line while the first still runs must
        write the copy anew, never add to it in place, or the first build's copy changes under it. The first build is
        held at rows through the fact snaphook, in a thread; the second runs as a process of its own (one build at a
        time in a process: assemble.LOCK), so what is checked is the real link of a held build."""
        self.build()
        self.add(line(OPEN, 5, "build", "02:10:00"))
        before = self.text("cards.jsonl")
        with tempfile.TemporaryDirectory() as d:
            at, go, hook, hold = (os.path.join(d, n) for n in ("at", "go", "hook", "hold"))
            os.mkfifo(at)
            os.mkfifo(go)
            # Only the first build to reach rows is held: it renames hold away.
            write(hook, f'#!/bin/sh\n[ "$1" = rows ] && mv {shlex.quote(hold)} {shlex.quote(hold)}.d 2>/dev/null || exit 0\n'
                        f'echo > {shlex.quote(at)}; read -r _ < {shlex.quote(go)}\n')
            os.chmod(hook, 0o755)
            write(hold, "")
            got = []

            def first():
                got.append(run_in(self.st, [*self.args, f"snaphook={hook}"]))
                with contextlib.suppress(OSError):
                    os.close(os.open(at, os.O_WRONLY | os.O_NONBLOCK))
            t = threading.Thread(target=first)
            t.start()
            try:
                with open(at, encoding="utf-8") as f:
                    f.read()
                lk = f"{self.copyf}.r{os.getpid()}"
                self.assertTrue(t.is_alive() and os.path.samefile(lk, self.copyf), "the first build is not held with its link to the kept copy")
                self.add(line(OPEN, 5, "review", "02:20:00", result="GO"))
                r = subprocess.run([sys.executable, "-S", "-m", "pylib.snapshot", self.st, *self.args], cwd=CONVEYOR, capture_output=True,
                                   text=True, timeout=120, check=False)
                self.assertEqual(r.returncode, 0, r.stderr)
                with open(lk, encoding="utf-8") as f:
                    self.assertEqual(f.read(), before, "the held build's copy changed under it")
                self.assertEqual(self.text("cards.jsonl.copy"), self.text("cards.jsonl"), "the kept copy is not the records after the second build")
            finally:
                if t.is_alive():
                    with open(go, "w", encoding="utf-8") as f:
                        f.write("\n")
                t.join(120)
        self.assertEqual(got[0][0], 0, got[0][2])
        self.assertFalse(os.path.exists(lk), "the held build left its link")


class Stop(unittest.TestCase):
    def test_hup_removes_link(self):
        # Bug it catches: a snapshot run alone that a HUP stops (as `timeout` or a closed terminal sends) ended with no
        # finally run and left its link to the kept copy in the state folder (stoppable() without SIGHUP). A process of
        # its own, as a signal ends the process: it makes the link, sets stoppable(), says the link's path, then waits
        # for the HUP.
        with tempfile.TemporaryDirectory() as d:
            st = os.path.join(d, "cards.jsonl")
            code = ("import os, sys, types\nfrom pylib.snapshot import assemble, records\n"
                    "f = types.SimpleNamespace(state=sys.argv[1])\nlk = records.link(f)\nopen(lk, 'w').close()\n"
                    "assemble.stoppable(f)\nprint(lk, flush=True)\nsys.stdin.read()\n")
            with subprocess.Popen([sys.executable, "-S", "-c", code, st], cwd=CONVEYOR, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  text=True) as p:
                try:
                    lk = (p.stdout.readline() if p.stdout else "").rstrip("\n")
                    self.assertTrue(lk.startswith(d + os.sep), f"the process did not set stoppable() and say its link: {lk!r}")
                    self.assertTrue(os.path.exists(lk), "the process made no link")
                    p.send_signal(signal.SIGHUP)
                    self.assertEqual(p.wait(60), -signal.SIGHUP, "the process did not end by the HUP")
                finally:
                    if p.poll() is None:
                        p.kill()
            self.assertFalse(os.path.exists(lk), "a snapshot stopped by HUP left its link to the kept copy")


if __name__ == "__main__":
    unittest.main()
