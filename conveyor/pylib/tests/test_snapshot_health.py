# SPDX-License-Identifier: Apache-2.0
"""The snapshot's health builders (pylib/snapshot/health.py, stuck.py): each part on fixtures, against the part the jq
of lib/snapshot.sh and lib/views.sh made of the same fixtures (EXPECT, written as jq -c writes it). Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_health.py."""
# unit: conveyor/pylib/snapshot/health.py
# unit: conveyor/pylib/snapshot/stuck.py
# unit: conveyor/pylib/snapshot/healthin.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/dispatch.py
# unit: conveyor/pylib/snapshot/acts.py
# unit: conveyor/pylib/snapshot/assemble.py
import calendar
import contextlib
import importlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
health = importlib.import_module("pylib.snapshot.health")
healthin = importlib.import_module("pylib.snapshot.healthin")
stuck = importlib.import_module("pylib.snapshot.stuck")
views = importlib.import_module("pylib.views")
enc = views.enc

NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))
DAY0 = "2026-11-10T"
YES, LINTYES = "needs yes:", "lint yes:"


def ln(card, issue, step, at, **kw):
    """A line as health reads it (HEALTHLINE)."""
    return {"card": card, "issue": issue, "step": step, "of": None, "time": f"{DAY0}{at}Z", "result": "ok", "followups": None, **kw}


# Card records: cA landed and not pushed, its lint skipped, and two failed pushes after it, the last a failed check whose
# fix is cE; cB blocked for a yes; cC blocked by its review, given back by review-retry (in OLD); cD blocked, then landed;
# cH blocked, then a pushed line (no block: rows.jq's closing line);
# cE a main-red fix building; cF a Tests page card; tests refused and run untimed; two cards the split rule checked; pushes
# into pull requests.
REC = [ln("cA", 1, "picked", "01:00:00"), ln("cA", 1, "lint", "01:30:00", skipped=True), ln("cA", 1, "landed", "02:00:00", sha="s1"),
       ln("cA", 1, "push", "02:10:00", result="fail", sha="s1", reason="r1", kind=None, check=None, log=None),
       ln("cA", 1, "push", "02:20:00", result="fail", sha="s1", reason="r2", kind="check", check="lint", log="/l"),
       ln("cB", 2, "blocked", "03:00:00", reason="needs yes: a visible change"),
       ln("cC", 3, "blocked", "04:00:00", reason="the fix for [P1] x did not hold after 3 rounds"),
       ln("cD", 4, "blocked", "05:00:00", reason="x"), ln("cD", 4, "landed", "06:00:00", sha="s0"),
       ln("cE", 0, "picked", "07:00:00", mainRed="abcdef0123456789"), ln("cE", 0, "start", "07:01:00", of="build"),
       ln("cF", 0, "picked", "07:10:00", testFile="t/x.test.sh"),
       ln("cG", 5, "test", "08:00:00", refused="too big"), {**ln("cG", 5, "test", "x", refused="old"), "time": "2026-11-08T08:00:00Z"},
       ln("cG", 5, "test", "08:30:00", result="pass", times=None), ln("cG", 5, "test", "08:40:00", result="fail", selected={"files": 2}),
       ln("cG", 5, "test", "08:50:00", result="pass", selected={"files": 0}),
       ln("cS", 9, "split", "09:00:00", result="kept"), ln("cS", 9, "worktree", "09:01:00"),
       ln("cS", 9, "review", "09:30:00", result="NO-GO", accepted=0), ln("cS", 9, "fix", "09:40:00"),
       ln("cT", 10, "split", "09:50:00", result="split"),
       ln("cA", 1, "pushed", "10:00:00", pr=40, flaky={"files": ["a.test.sh"], "issues": [7, 8]}),
       ln("cD", 4, "pushed", "10:10:00", pr=41), ln("cX", 6, "pushed", "10:20:00", pr=39),
       ln("cH", 7, "blocked", "11:00:00", reason="z"), ln("cH", 7, "pushed", "11:05:00")]
OLD = [ln("cC0", 3, "blocked", "00:30:00", reason="y", retriedAt="2026-11-10T03:30:00Z", retriedBy="review-retry"),
       ln("cF0", 0, "picked", "00:10:00", noIssue="Card: tidy")]
AHEAD = {"s1"}
CTL = {"held": [8], "rules": {"push": True}}
RED = [{"check": "lint", "card": "cE"}, {"check": "other", "card": None}]
# The fix of the failed check not picked yet, while the loop is paused: the owner must act.
RED2 = [{"check": "lint", "card": None}]
CTX = {"loop": True, "state": "running", "ctl": CTL}
LP = {"number": 41, "url": "u", "merge": "m", "carried": ["cZ", "cD"]}
LM = {"number": 40, "merged": "2026-11-10T10:30:00Z", "carried": ["cD"]}
STOPTEXT = "100\t\t1793000000\n100\tcA\t1793000000\n200\tcA\t1793000100\n300\tcB\t1793000200\n"
TREES = {"100": [100, 101], "200": [200, 201], "300": [300]}

EXPECT = {
    "lineparts": ('{"blocked":[{"card":"cC","issue":3,"reason":"the fix for [P1] x did not hold after 3 rounds","since":"2026-1'
        '1-10T04:00:00Z","reviewRetried":true}],"waiting":[{"card":"cB","issue":2,"reason":"needs yes: a visible chan'
        'ge","since":"2026-11-10T03:00:00Z"}],"unpushed":[{"card":"cA","issue":1,"sha":"s1","since":"2026-11-10T02:00'
        ':00Z"}],"pushFailingSince":"2026-11-10T02:10:00Z","pushFails":2,"pushFlaky":{"time":"2026-11-10T10:00:00Z","'
        'card":"cA","issue":1,"files":["a.test.sh"],"issues":[7,8],"held":[8]},"refused":[{"card":"cG","issue":5,"rea'
        'son":"too big","since":"2026-11-10T08:00:00Z"}],"untimed":2,"split":{"kept":{"cards":1,"reviewed":1,"go":1,"'
        'fixes":1},"wouldSplit":{"cards":0,"reviewed":0,"go":0,"fixes":0},"split":1},"unchecked":1}'),
    "lineparts0": ('{"blocked":[],"waiting":[],"unpushed":[],"pushFailingSince":null,"pushFails":0,"pushFlaky":null,"refused":[]'
        ',"untimed":0,"split":null,"unchecked":0}'),
    "pusherror": ('{"time":"2026-11-10T02:20:00Z","sha":"s1","reason":"r2","kind":"check","check":"lint","card":"cA","issue":1,'
        '"log":"/l","fix":{"card":"cE","issue":0,"state":"build","needsYou":false,"since":"2026-11-10T07:01:00Z"}}'),
    "pusherror2": ('{"time":"2026-11-10T02:20:00Z","sha":"s1","reason":"r2","kind":"check","check":"lint","card":"cA","issue":1,'
        '"log":"/l","fix":{"card":null,"state":"queued","needsYou":true}}'),
    "landing": ('[{"number":41,"url":"u","merge":"m","carried":["cZ","cD"],"cards":2},{"number":40,"merged":"2026-11-10T10:30'
        ':00Z","issues":[1,4,6],"cards":["cA","cD","cX"]}]'),
    "names": '[{"card":"cE","x":[{"card":"cF0","name":"Card: tidy"}],"name":"Main is red (abcdef012345)"},{"card":"cA"}]',
    "stopped": ('{"engine":{"pid":100,"since":"2026-10-26T07:33:20Z","pids":[100,101]},"cards":{"cA":{"pid":100,"of":"engine"'
        ',"since":"2026-10-26T07:33:20Z","own":{"pid":200,"since":"2026-10-26T07:35:00Z","pids":[200,201]}},"cB":{"pi'
        'd":300,"of":"card","since":"2026-10-26T07:36:40Z","pids":[300]}}}'),
    "cores": ('[{"reserved":[2,3],"slots":6,"unavailable":null},{"reserved":[],"slots":null,"unavailable":"taskset (util-li'
        'nux) is not installed"},{"used":1,"of":4},null]'),
}


class Health(unittest.TestCase):
    def test_board_missing_start_and_push_waits(self):
        asmfix = importlib.import_module("pylib.tests.asmfix")
        panels = importlib.import_module("pylib.snapshot.panels")
        with tempfile.TemporaryDirectory() as tmp:
            asmfix.putback(self)
            st, args = asmfix.fixture(tmp)
            with open(os.path.join(st, "dispatch.jsonl"), "w", encoding="utf-8") as stream:
                for action, seconds in [("start", 2), ("push", 1)] + [("start", 0.5)] * 95 + [("start", 3)] * 5:
                    print(json.dumps({"action": action, "card": "c1", "kind": "end", "event": 1000000,
                                      "choice": 1500000, "started": (seconds + 1) * 1000000}), file=stream)
            with open(os.path.join(st, "record.error"), "w") as stream:
                stream.write("The record server failed to start.")
            rc, out, err = asmfix.run_in(st, args)
            self.assertEqual(rc, 0, err)
            record = panels._health_record({"snap": json.loads(out)})
            # Last waits hid the 95th percentile and a dead server looked healthy.
            self.assertEqual(record["dispatch"], {"start": 3, "push": 1, "startP95": 0.5, "pushP95": 1,
                                                  "startCount": 100, "pushCount": 1})
            self.assertIn("failed to start", record["recordError"])

    def test_stale_push_check_does_not_claim_a_loop_step_is_stuck(self):
        at = DAY0 + "11:55:00Z"
        landing = {"card": "ca", "issue": 7, "sha": "abc", "since": at}
        wait = stuck.pushwaits({"at": at}, [landing], [], True, CTL, None, 60, NOW)
        self.assertEqual(wait["held"], f"the last recorded push check was at {at}")

    def test_stale_queue_fault_reaches_board(self):
        """A running loop hid ten minutes of failed reads from the Board."""
        asmfix = importlib.import_module("pylib.tests.asmfix")
        panels = importlib.import_module("pylib.snapshot.panels")
        with tempfile.TemporaryDirectory() as tmp:
            asmfix.putback(self)
            st, args = asmfix.fixture(tmp)
            queue = os.path.join(st, "issues.json")
            asmfix.write(queue, "[]")
            saved = asmfix.NOW - 600
            os.utime(queue, (saved, saved))
            asmfix.write(queue + ".err", "HTTP 503\n")
            run = importlib.import_module("pylib.snapshot.healthrun")
            self.assertIsNone(run.queue_error(queue, asmfix.NOW - 1))
            with mock.patch.object(healthin, "loopruns", return_value=True):
                rc, out, err = asmfix.run_in(st, args)
            self.assertEqual(rc, 0, err)
            record = panels._health_record({"snap": json.loads(out)})
            self.assertIn("2026-11-10T11:50:00Z", record["queueError"])
            self.assertIn("HTTP 503", record["queueError"])
            os.rename(queue, queue + ".waiting")
            self.assertIn("first queue", run.queue_error(queue, asmfix.NOW))

    def test_delayed_restart_reaches_health_with_blocker(self):
        asmfix = importlib.import_module("pylib.tests.asmfix")
        panels = importlib.import_module("pylib.snapshot.panels")
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(healthin, "loopruns", return_value=True):
            asmfix.putback(self)
            st, args = asmfix.fixture(tmp)
            for age, expected in ((900, None), (901, "the issue check")):
                restart = {"since": asmfix.NOW - age, "reason": "the issue check"}
                asmfix.write(os.path.join(st, "loop.json"), json.dumps({"restart": restart}))
                rc, out, err = asmfix.run_in(st, args)
                self.assertEqual(rc, 0, err)
                record = panels._health_record({"snap": json.loads(out)})
                self.assertEqual(record.get("restartWait"), expected)

    def test_killed_postcheck_reaches_health(self):
        # A killed worker leaves no error of its own. Its PID can belong to another process now.
        run = importlib.import_module("pylib.snapshot.healthrun")
        panels = importlib.import_module("pylib.snapshot.panels")
        with tempfile.TemporaryDirectory() as st, mock.patch.object(run.procs, "alive", return_value=False) as alive:
            with open(os.path.join(st, "postcheck.running"), "w") as out:
                out.write("42 Wed Dec 23 10:00:00 2026\n")
            record = panels._health_record({"snap": {"health": {"postCheckError": run.posterror(st)}}})
            alive.assert_called_once_with(42, "Wed Dec 23 10:00:00 2026")
            self.assertIn("stopped", record["postCheckError"])

    def test_withdrawal_is_not_a_split_check(self):
        """With the rule Off, a withdrawn plan alone showed a Split check row with zero checks."""
        rec = [ln("c7", 7, "split", "09:00:00", result="ended"), ln("c7", 7, "review", "09:01:00", result="GO")]
        self.assertIsNone(health.lineparts(rec, [], set(), NOW, CTL, YES, LINTYES)["split"])

    def test_lineparts(self):
        """The parts of health made of the card lines: a block for a yes apart from the others, review-retry's give-back
        read from the retried lines, a block a landing followed left out, the unpushed landing and the failed pushes
        after it, the refusals and flaky pushes of the 24 hours alone, untimed, split and unchecked."""
        self.assertEqual(enc(health.lineparts(REC, OLD, AHEAD, NOW, CTL, YES, LINTYES)), EXPECT["lineparts"])

    def test_only_landing_renews_review_retry(self):
        """The watcher offered a second retry after an owner retry, before the issue landed."""
        old = [ln("first", 3, "blocked", "01:00:00", retriedAt=f"{DAY0}01:10:00Z", retriedBy="review-retry"),
               ln("second", 3, "blocked", "02:00:00", retriedAt=f"{DAY0}02:10:00Z", retriedBy="owner")]
        rec = [ln("current", 3, "blocked", "04:00:00", reason="the fix for [P1] a.txt did not hold after 1 round")]
        self.assertTrue(health.blocks(health.cards(rec), rec, old, {})[0]["reviewRetried"])
        rec.insert(0, ln("land", 3, "landed", "03:00:00"))
        self.assertNotIn("reviewRetried", health.blocks(health.cards(rec), rec, old, {})[0])

    def test_review_retry_is_counted_for_a_part(self):
        """Bug caught: health gave no reviewRetried on a card of issue 0, so a part's second block looked like its first.
        p2 follows p1, given back by review-retry; q1 is another part; r2 fixes the main-red commit of r1. The review
        blocked b1, a land-branch card of branch b, and b2 is its next card, by entry e9, which holds b1 in its was; c is
        a later, unrelated card of a new branch b, which counted b1's retry when the branch's name was the key; p3 is a
        land-branch card of part p1 (its entry), blocked by its review too; n names no key. The pick (no retriedBy) gave back a review block of g1 and a failed build of h1, and the owner a
        review block of o1: only g2 is the second such block of its part."""
        why = "the fix for [P1] a.txt did not hold after 1 round"
        back = {"reason": why, "retriedAt": f"{DAY0}02:00:00Z"}
        old = [x for c, kw, end in (("p1", {"entry": "p1"}, {"retriedBy": "review-retry"}), ("r1", {"mainRed": "abc"}, {"retriedBy": "review-retry"}),
                                    ("b1", {"branch": "b"}, {"retriedBy": "review-retry"}), ("g1", {"entry": "g1"}, {}),
                                    ("h1", {"entry": "h1"}, {"reason": "the build failed"}), ("o1", {"entry": "o1"}, {"retriedBy": "owner"}))
               for x in (ln(c, 0, "picked", "01:00:00", **kw), ln(c, 0, "blocked", "01:30:00", **{**back, **end}))]
        # The owner's retry must leave the pick's earlier retry of g1 counted against g2.
        old.extend([ln("gm", 0, "picked", "02:10:00", entry="g1"),
                    ln("gm", 0, "blocked", "02:20:00", reason=why, retriedAt=f"{DAY0}02:30:00Z", retriedBy="owner")])
        rec = [x for c, kw in (("p2", {"entry": "p1"}), ("q1", {"entry": "q1"}), ("r2", {"mainRed": "abc"}),
                               ("b2", {"noIssue": "Branch: b", "entry": "e9"}), ("c", {"branch": "b"}),
                               ("p3", {"branch": "p1", "entry": "p1"}), ("n", {}), ("g2", {"entry": "g1"}), ("h2", {"entry": "h1"}), ("o2", {"entry": "o1"}))
               for x in (ln(c, 0, "picked", "03:00:00", **kw), ln(c, 0, "blocked", "04:00:00", reason=why))]
        tc = {"cards": [{"id": "e9", "card": "b2", "was": ["b1"]}, {"id": "q1", "card": None}]}
        self.assertEqual({b["card"]: b.get("reviewRetried") for b in health.blocks(health.cards(rec), rec, old, tc)},
                         {"p2": True, "q1": False, "r2": True, "b2": True, "c": False, "p3": True, "n": None, "g2": True, "h2": False, "o2": False})

    def test_push_after_failed_filing_stays_blocked(self):
        """Bug caught: a card that landed, then failed to file its follow-ups (a blocked line with filing: landfile(),
        lib/cardland.sh), then pushed was read as landed, so the Foreman's blocked list dropped it. A blocked line with
        no filing before a push (a loop restart blocked a card that had landed) still does not count. Bug caught too: a
        filing failure recorded before blocked lines had filing (cH: no filing, the filing failure's reason) was dropped."""
        why = {5: "r5", 6: "r6", 7: "the card landed, but the engine could not file its follow-ups. The findings are in the kept review: x"}
        rec = [ln(c, n, s, at, **kw) for c, n in (("cF", 5), ("cG", 6), ("cH", 7)) for s, at, kw in
               (("landed", "01:00:00", {"sha": "s", "filing": True}), ("blocked", "01:01:00", {"reason": why[n], "filing": True if n == 5 else None}),
                ("pushed", "01:02:00", {}))]
        self.assertEqual([[b["card"], b["reason"]] for b in health.blocks(health.cards(rec), rec, [])], [["cF", "r5"], ["cH", why[7]]])

    def test_holder_state_skips_fit_and_land(self):
        """Bug caught: holder() took a card's state from its raw last line, so a main-red fix card given a
        fit line (or a refused land line) showed as "fit" or "land" in pushError.fix and in a stuck card's waitsOn until
        its next line. Those lines leave the card at its stage (rowsview.NOTL), as the rows readers read it: the state
        is that stage. A card of NOTL lines alone keeps its last line's step."""
        rec = [ln("cR", 9, "picked", "01:00:00"), ln("cR", 9, "start", "01:01:00", of="build"),
               ln("cR", 9, "fit", "01:02:00", fitKind="clean"), ln("cR", 9, "land", "01:03:00", result="refused"),
               ln("cS", 8, "build", "01:00:00"), ln("cS", 8, "loopend", "01:01:00"),
               ln("cT", 7, "fit", "01:00:00", fitKind="clean")]
        for name, cs in (("health.cards", health.cards(rec)), ("stuck.opencards", stuck.opencards(rec, {}, {}, {}))):
            with self.subTest(name):
                self.assertEqual([health.holder(c, cs, [])["state"] for c in ("cR", "cS", "cT")], ["build", "build", "fit"])

    def test_lineparts_empty(self):
        """No card lines: every list empty, split null (bug: a builder that reads the first line of none)."""
        self.assertEqual(enc(health.lineparts([], [], set(), NOW, None, YES, LINTYES)), EXPECT["lineparts0"])

    def test_pusherror(self):
        """pushError names the last failed push and, for a failed check, the main-red card that fixes it (building: the
        loop acts) or that it is queued while the loop is paused (the owner must act); none while every landing is pushed."""
        self.assertEqual(enc(health.pusherror(REC, OLD, AHEAD, RED, CTX)), EXPECT["pusherror"])
        self.assertEqual(enc(health.pusherror(REC, OLD, AHEAD, RED2, {**CTX, "state": "paused"})), EXPECT["pusherror2"])
        self.assertIsNone(health.pusherror(REC, OLD, set(), RED, CTX))

    def test_landing(self):
        """landingPr counts its cards once each, its pushes and those it carries; landingMerged closes the issues of the
        pushes up to it and of the cards it carried, and names those cards (a fix card with no issue has only its ID)."""
        self.assertEqual(enc([health.landingpr(REC, LP), health.landingmerged(REC, LM)]), EXPECT["landing"])
        self.assertEqual([health.landingpr(REC, None), health.landingmerged(REC, None)], [None, None])

    def test_names(self):
        """A card with no issue is named from its picked line, the retried lines' too, on every object that names it."""
        nm = health.names(REC, OLD)
        self.assertEqual(enc(health.withnames([{"card": "cE", "x": [{"card": "cF0", "name": "old"}]}, {"card": "cA"}], nm)), EXPECT["names"])

    def test_stopped(self):
        """The stopped engine, a card under it with its own process stopped too, and a card stopped alone, each with the
        stopped processes under it; none stopped is the empty record."""
        self.assertEqual(enc(health.stopped(STOPTEXT, "100", TREES)), EXPECT["stopped"])
        self.assertEqual(enc(health.stopped("", "", {})), '{"engine":null,"cards":{}}')

    def test_cores_and_slots(self):
        """cores and testSlots, read or not."""
        self.assertEqual(enc([health.cores(["2", "3", ""], 6, ""), health.cores([], None, "taskset (util-linux) is not installed"),
                              health.testslots(1, 4), health.testslots(None, None)]), EXPECT["cores"])

    def test_no_program(self):
        """Every health builder runs in this process: one that starts a program (jq) fails here."""
        def refuse(*_a, **_k):
            raise AssertionError("a builder started a program")
        with mock.patch.object(subprocess.Popen, "__init__", refuse), mock.patch.object(os, "system", refuse), \
                mock.patch.object(os, "posix_spawn", refuse), mock.patch.object(os, "posix_spawnp", refuse), mock.patch.object(os, "fork", refuse):
            calls = [lambda: health.lineparts(REC, OLD, AHEAD, NOW, CTL, YES, LINTYES), lambda: health.pusherror(REC, OLD, AHEAD, RED, CTX),
                     lambda: health.landingpr(REC, LP), lambda: health.landingmerged(REC, LM),
                     lambda: health.withnames([{"card": "cE"}], health.names(REC, OLD)), lambda: health.stopped(STOPTEXT, "100", TREES),
                     lambda: health.cores(["2"], 6, ""), lambda: health.testslots(1, 4)]
            got = [f() for f in calls]
        self.assertTrue(all(x is not None for x in got), got)


class MachineInfoTest(unittest.TestCase):
    def test_machineinfo_reads_live_loop_and_falls_back_to_engine_manifest(self):
        """Bug caught: healthin.machineinfo() accepting non-hex commits (path traversal into versions/<mc>),
        reporting a dead loop's commit, or following symlinked plugin.json when reject_symlink=True."""
        tmp = tempfile.mkdtemp(prefix="snap-minfo.")
        self.addCleanup(shutil.rmtree, tmp, True)
        cfg = os.path.join(tmp, "cfg")
        mach = os.path.join(cfg, "machine")
        versions = os.path.join(tmp, "versions")
        code_root = os.path.join(tmp, "engine")
        mc = "a" * 40
        os.makedirs(mach)
        os.makedirs(os.path.join(versions, mc, ".claude-plugin"))
        os.makedirs(os.path.join(code_root, ".claude-plugin"))
        with open(os.path.join(versions, mc, ".claude-plugin", "plugin.json"), "w", encoding="utf-8") as fh:
            json.dump({"version": "1.60.0"}, fh)
        with open(os.path.join(code_root, ".claude-plugin", "plugin.json"), "w", encoding="utf-8") as fh:
            json.dump({"version": "1.61.0"}, fh)
        f = types.SimpleNamespace(host=os.path.join(cfg, "host.json"), code=os.path.join(code_root, "conveyor"), o={"versions": versions})
        with open(os.path.join(mach, "loop.json"), "w", encoding="utf-8") as fh:
            json.dump({"pid": 42, "started": "now", "commit": mc}, fh)
        with mock.patch.object(healthin.procs, "alive", return_value=True):
            self.assertEqual(healthin.machineinfo(f), (mc, "1.60.0"))
        with mock.patch.object(healthin.procs, "alive", return_value=False):
            self.assertEqual(healthin.machineinfo(f), (None, "1.61.0"))
        with open(os.path.join(mach, "loop.json"), "w", encoding="utf-8") as fh:
            json.dump({"pid": 42, "started": "now", "commit": "../evil"}, fh)
        with mock.patch.object(healthin.procs, "alive", return_value=True):
            self.assertEqual(healthin.machineinfo(f), (None, "1.61.0"))
        sym_root = os.path.join(tmp, "sym")
        os.makedirs(os.path.join(sym_root, ".claude-plugin"))
        os.symlink(os.path.join(code_root, ".claude-plugin", "plugin.json"), os.path.join(sym_root, ".claude-plugin", "plugin.json"))
        self.assertIsNone(healthin.plugin_version(sym_root, reject_symlink=True))

    def test_snapshot_health_and_panels_handoff_machine_drift(self):
        """Bug caught: healthrun.body() omitting machineCommit/machineVersion from snap.health or panels.py
        failing to read the producer's fields into health/machine conveyorUpdate drift."""
        asmfix = importlib.import_module("pylib.tests.asmfix")
        panels = importlib.import_module("pylib.snapshot.panels")
        tmp = tempfile.mkdtemp(prefix="snap-drift.")
        self.addCleanup(shutil.rmtree, tmp, True)
        asmfix.putback(self)
        st, args = asmfix.fixture(tmp)
        mc = "a" * 40
        versions = os.path.join(tmp, "versions")
        asmfix.write(os.path.join(versions, mc, ".claude-plugin", "plugin.json"), json.dumps({"version": "1.60.0"}))
        asmfix.write(os.path.join(tmp, "machine", "loop.json"), json.dumps({"pid": 42, "started": "now", "commit": mc}))
        with mock.patch.object(healthin.procs, "alive", return_value=True):
            rc, out, err = asmfix.run_in(st, args + [f"versions={versions}"])
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        self.assertEqual(snap["health"]["machineCommit"], mc)
        self.assertEqual(snap["health"]["machineVersion"], "1.60.0")
        # Bug caught (review F2): with no Git remote and no pushed commit, healthrun.pushes() walked all of main, so
        # health.ahead, pushing.ahead and pushLast.ahead reported the whole local history instead of None.
        self.assertIsNone(snap["health"]["pushing"])
        self.assertIsNone(snap["health"]["ahead"])
        # Bug caught (self-heals h5da238a50113): healthrun.body() sent ahead only inside pushing, leaving board.ahead
        # absent when no push was running once a remote commit exists.
        main_dir = os.path.join(tmp, "main")
        base_sha = subprocess.run(["git", "-C", main_dir, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
        subprocess.run(["git", "-C", main_dir, "remote", "add", "origin", "https://example.com/example/ex.git"], check=True)
        subprocess.run(["git", "-C", main_dir, "update-ref", "refs/remotes/origin/main", base_sha], check=True)
        subprocess.run(["git", "-C", main_dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "ahead"], check=True)
        with mock.patch.object(healthin.procs, "alive", return_value=True):
            rc2, out2, err2 = asmfix.run_in(st, args + [f"versions={versions}"])
        self.assertEqual(rc2, 0, err2)
        snap = json.loads(out2)
        self.assertIsNone(snap["health"]["pushing"])
        self.assertEqual(snap["health"]["ahead"], 1)
        # Bug caught (review E2 / E8): after removing the only remote, a saved pushed record still resolves locally;
        # healthrun.pushes() must report ahead as None while keeping the saved pushed commit in the exclusion walk so
        # already-pushed cards do not return to health.unpushed.
        ahead_sha = subprocess.run(["git", "-C", main_dir, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
        asmfix.write(os.path.join(st, "pushed"), f"{base_sha} origin main\n")
        base_rec = {"tokens": {"claude": 0, "codex": 0}, "result": "ok", "reason": "", "repo": "ex"}
        with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as rf:
            rf.write(json.dumps({**base_rec, "card": "c20261229T000010-ex-1", "issue": 1, "step": "landed", "sha": base_sha, "product": True, "time": "2026-12-29T00:00:00Z"}) + "\n")
            rf.write(json.dumps({**base_rec, "card": "c20261229T000010-ex-1", "issue": 1, "step": "pushed", "sha": base_sha, "time": "2026-12-29T00:00:01Z"}) + "\n")
            rf.write(json.dumps({**base_rec, "card": "c20261229T000011-ex-2", "issue": 2, "step": "landed", "sha": ahead_sha, "product": True, "time": "2026-12-29T00:00:02Z"}) + "\n")
        subprocess.run(["git", "-C", main_dir, "remote", "remove", "origin"], check=True)
        with mock.patch.object(healthin.procs, "alive", return_value=True):
            rc3, out3, err3 = asmfix.run_in(st, args + [f"versions={versions}"])
        self.assertEqual(rc3, 0, err3)
        snap3 = json.loads(out3)
        self.assertIsNone(snap3["health"]["ahead"])
        self.assertEqual([x["card"] for x in snap3["health"]["unpushed"]], ["c20261229T000011-ex-2"])
        board_root = os.path.join(tmp, "board")
        asmfix.write(os.path.join(board_root, ".claude-plugin", "plugin.json"), json.dumps({"version": "1.61.0"}))
        pdir = os.path.join(tmp, "panels")
        conv = {"host": "exhost", "local": False, "reachable": True, "error": None, "records": [{"repo": "example/ex", "snap": snap}]}
        for name, val in (("conv.json", conv), ("lim.json", {"limit": None}),
                          ("dec.json", {"decisions": [], "error": None}), ("lanes.json", {"records": [], "error": None}),
                          ("fm.json", {"foremen": [], "error": None}), ("kinds.json", {}), ("ctl0.json", {})):
            asmfix.write(os.path.join(pdir, name), json.dumps(val))
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = panels.main([
                "--mode", "full", "--conv", os.path.join(pdir, "conv.json"), "--lim", os.path.join(pdir, "lim.json"),
                "--dec", os.path.join(pdir, "dec.json"), "--lanes", os.path.join(pdir, "lanes.json"),
                "--fm", os.path.join(pdir, "fm.json"), "--kinds", os.path.join(pdir, "kinds.json"),
                "--ctl0", os.path.join(pdir, "ctl0.json"), "--at", "2026-11-10T12:00:00Z",
                "--board-root", board_root, "--inst", "bbbbbbbbbbbb",
            ])
        self.assertEqual(rc, 0)
        doc = json.loads(buf.getvalue())
        expected = {
            "skipped": None,
            "drift": True,
            "host": {"name": "exhost", "version": "1.60.0", "commit": mc},
            "board": {"version": "1.61.0", "commit": "bbbbbbbbbbbb"},
        }
        self.assertEqual(doc["panels"]["health"]["data"]["conveyorUpdate"], expected)
        self.assertEqual(doc["panels"]["machine"]["data"]["conveyorUpdate"], expected)
        self.assertEqual(doc["panels"]["board"]["data"]["others"]["example/ex"]["ahead"], snap["health"]["ahead"])


class RefreshMode(unittest.TestCase):
    def _facts(self, min_free=3, clock="2026-11-10T18:00:00Z"):
        return types.SimpleNamespace(
            get=lambda k: min_free if k == "tunables.minFreeDiskGb" else None,
            clockstr=lambda: clock,
        )

    def _snap(self, ctl=None, health_over=None, cost=None):
        c = {"mode": "pause", "pauseUntil": "2026-11-10T14:00:00Z", "guard": 98, "held": [4], "pinned": [5],
             "signin": "signed out", "rules": {}}
        if ctl:
            c.update(ctl)
        h = {"state": "paused", "reason": "signed out", "time": "2026-11-10T12:00:00Z", "diskFreeKb": 10 * 1048576,
             "guard": {"at": 98, "reading": 50, "window": "seven_day"}}
        if health_over:
            h.update(health_over)
        return {"control": c, "health": h, "cost": {"todayExact": 1.0} if cost is None else cost}

    def test_resume_updates_only_mode_fields_and_preserves_held_and_pinned(self):
        """Bug caught: refreshing live mode overwrites held, pinned, or other control fields, mutates the input
        snapshot, or leaves health.state paused / stale pause reason after a resume."""
        snap = self._snap()
        before = json.dumps(snap, sort_keys=True)
        live = {"mode": "run", "pauseUntil": None, "guard": 95, "held": [4, 99], "pinned": [9], "signin": "new"}
        out = healthin.refreshmode(self._facts(), snap, live)
        self.assertEqual(json.dumps(snap, sort_keys=True), before)
        self.assertEqual(out["control"], {
            "mode": "run", "pauseUntil": None, "guard": 95, "held": [4], "pinned": [5],
            "signin": "signed out", "rules": {},
        })
        self.assertEqual((out["health"]["state"], out["health"]["reason"]), ("running", None))

    def test_pause_and_guard_and_running_reason(self):
        """Bug caught: pause loses signin reason, running loses ghwait reason, or guard changes mis-handle weekly
        vs five-hour windows."""
        f = self._facts()
        s_run = self._snap(ctl={"mode": "run", "pauseUntil": None},
                           health_over={"state": "running", "reason": "GitHub limit until 13:00Z"})
        same = healthin.refreshmode(f, s_run, {"mode": "run", "pauseUntil": None, "guard": 98})
        self.assertEqual((same["health"]["state"], same["health"]["reason"]), ("running", "GitHub limit until 13:00Z"))
        paused = healthin.refreshmode(f, s_run, {"mode": "pause", "pauseUntil": None, "guard": 98})
        self.assertEqual((paused["health"]["state"], paused["health"]["reason"]), ("paused", "signed out"))
        s_wk = self._snap(ctl={"mode": "run", "pauseUntil": None, "guard": 90},
                          health_over={"state": "paused by guard", "reason": None,
                                       "guard": {"at": 90, "reading": 92, "window": "seven_day"}})
        self.assertEqual(healthin.refreshmode(f, s_wk, {"mode": "run", "guard": 98})["health"]["state"], "running")
        self.assertEqual(healthin.refreshmode(f, s_wk, {"mode": "run", "guard": 92})["health"]["state"], "paused by guard")
        s_5h = self._snap(ctl={"mode": "run", "pauseUntil": None, "guard": 98},
                          health_over={"state": "paused by guard", "reason": None,
                                       "guard": {"at": 80, "reading": 85, "window": "five_hour"}})
        self.assertEqual(healthin.refreshmode(f, s_5h, {"mode": "run", "guard": 99})["health"]["state"], "paused by guard")

    def test_preserves_disk_daily_quiet_and_stopped_states(self):
        """Bug caught: refreshmode clears states driven by disk space, daily limit, all-projects daily limit,
        quiet hours, or a stopped loop instead of leaving them until the next snapshot."""
        f = self._facts(min_free=3, clock="2026-11-10T18:00:00Z")
        live_run = {"mode": "run", "pauseUntil": None, "guard": 98}

        disk_state = "paused: free disk 1.5 GB under the 3 GB floor"
        s_disk = self._snap(health_over={"state": disk_state, "reason": None, "diskFreeKb": int(1.5 * 1048576)})
        out_disk = healthin.refreshmode(f, s_disk, live_run)
        self.assertEqual((out_disk["health"]["state"], out_disk["health"]["reason"]), (disk_state, None))

        s_day = self._snap(ctl={"rules": {"dayusd": 10}},
                           health_over={"state": "paused by daily limit", "reason": "old"},
                           cost={"todayExact": 9.5})
        out_day = healthin.refreshmode(f, s_day, live_run)
        self.assertEqual(out_day["health"]["state"], "paused by daily limit")
        self.assertIn("$9.50", out_day["health"]["reason"])

        s_day_none = self._snap(ctl={"rules": {"dayusd": 10}},
                                health_over={"state": "paused by daily limit", "reason": "kept reason"},
                                cost={"todayExact": None})
        out_day_none = healthin.refreshmode(f, s_day_none, live_run)
        self.assertEqual((out_day_none["health"]["state"], out_day_none["health"]["reason"]),
                         ("paused by daily limit", "kept reason"))

        all_reason = "today's spend of every project, $0.90, is 90% or more of the $1 all-projects daily limit"
        s_all = self._snap(ctl={"mode": "run", "pauseUntil": None},
                           health_over={"state": "paused by all-projects daily limit", "reason": all_reason})
        out_all = healthin.refreshmode(f, s_all, live_run)
        self.assertEqual((out_all["health"]["state"], out_all["health"]["reason"]),
                         ("paused by all-projects daily limit", all_reason))

        # Snapshot time 02:30 UTC is inside quiet hours 01:00-06:00, even though f.clockstr() is 18:00 UTC.
        s_quiet = self._snap(ctl={"rules": {"quiet": "01:00-06:00"}},
                             health_over={"state": "paused by quiet hours (until 06:00 UTC)", "reason": None,
                                          "time": "2026-11-10T02:30:00Z"})
        out_quiet = healthin.refreshmode(f, s_quiet, live_run)
        self.assertEqual((out_quiet["health"]["state"], out_quiet["health"]["reason"]),
                         ("paused by quiet hours (until 06:00 UTC)", None))

        s_stop = self._snap(ctl={"mode": "stop", "pauseUntil": None},
                            health_over={"state": "stopped", "reason": None})
        out_stop = healthin.refreshmode(f, s_stop, {"mode": "stop", "pauseUntil": None, "guard": 90})
        self.assertEqual((out_stop["health"]["state"], out_stop["health"]["reason"]), ("stopped", None))

    def test_resume_keeps_daily_limits_from_run_state(self):
        """Bug caught: resuming from paused or stopped clears an all-projects daily limit (or a daily limit when
        cost.todayExact is null) recorded in health.runState, or leaks the old pause signin reason onto it."""
        f = self._facts()
        live_run = {"mode": "run", "pauseUntil": None, "guard": 98}

        s_paused_all = self._snap(health_over={"state": "paused", "reason": "signed out",
                                               "runState": "paused by all-projects daily limit"})
        out_paused_all = healthin.refreshmode(f, s_paused_all, live_run)
        self.assertEqual((out_paused_all["health"]["state"], out_paused_all["health"]["reason"]),
                         ("paused by all-projects daily limit", None))

        s_stopped_all = self._snap(ctl={"mode": "stop", "pauseUntil": None},
                                   health_over={"state": "stopped", "reason": None,
                                                "runState": "paused by all-projects daily limit"})
        out_stopped_all = healthin.refreshmode(f, s_stopped_all, live_run)
        self.assertEqual((out_stopped_all["health"]["state"], out_stopped_all["health"]["reason"]),
                         ("paused by all-projects daily limit", None))

        s_paused_day_none = self._snap(ctl={"rules": {"dayusd": 10}},
                                       health_over={"state": "paused", "reason": "signed out",
                                                    "runState": "paused by daily limit"},
                                       cost={"todayExact": None})
        out_paused_day_none = healthin.refreshmode(f, s_paused_day_none, live_run)
        self.assertEqual((out_paused_day_none["health"]["state"], out_paused_day_none["health"]["reason"]),
                         ("paused by daily limit", None))

    def test_unreadable_live_control_or_snapshot_unchanged(self):
        """Bug caught: refreshmode alters or fails on a snapshot when live control.json is unreadable (None),
        the snapshot control is null, or health.state is control record unreadable."""
        f = self._facts()
        snap = self._snap()
        for bad in (None, "bad", []):
            self.assertIs(healthin.refreshmode(f, snap, bad), snap)
        no_ctl = {"control": None, "health": {"state": "control record unreadable", "reason": "bad"}}
        self.assertIs(healthin.refreshmode(f, no_ctl, {"mode": "run", "pauseUntil": None, "guard": 98}), no_ctl)
        loop_unreadable = self._snap(health_over={"state": "control record unreadable", "reason": "loop saw bad"})
        self.assertIs(healthin.refreshmode(f, loop_unreadable, {"mode": "run", "pauseUntil": None, "guard": 98}),
                      loop_unreadable)

    def test_resume_during_snapshot_build_updates_mode_and_keeps_held(self):
        """Bug caught: assemble.build() ignores a control resume saved after copied() read control.json, so
        snapshot.json reports paused until the next build; or it also copies the newer held list from live
        control.json instead of keeping the copy's held list."""
        import shlex
        asmfix = importlib.import_module("pylib.tests.asmfix")
        tmp = tempfile.mkdtemp(prefix="snap-resume.")
        self.addCleanup(shutil.rmtree, tmp, True)
        asmfix.putback(self)
        st, args = asmfix.fixture(tmp)
        ctl = os.path.join(st, "control.json")
        asmfix.write(ctl, json.dumps({"mode": "pause", "pauseUntil": "2026-11-10T14:00:00Z", "guard": 98, "held": [4]}) + "\n")
        hook = os.path.join(tmp, "hook.sh")
        asmfix.write(hook, f'#!/bin/sh\n[ "$1" = rows ] || exit 0\n'
                           f'printf \'%s\\n\' \'{{"mode":"run","pauseUntil":null,"guard":95,"held":[4,11]}}\' > {shlex.quote(ctl)}\n')
        os.chmod(hook, 0o755)
        rc, out, err = asmfix.run_in(st, args + [f"snaphook={hook}"])
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        self.assertEqual(snap["control"]["mode"], "run")
        self.assertIsNone(snap["control"]["pauseUntil"])
        self.assertEqual(snap["control"]["guard"], 95)
        self.assertEqual(snap["control"]["held"], [4])
        self.assertEqual(snap["health"]["state"], "running")
        self.assertIsNone(snap["health"]["reason"])

    def _file_fixture(self, snap=None, ctl=None):
        tmp = tempfile.mkdtemp(prefix="snap-mode-file.")
        self.addCleanup(shutil.rmtree, tmp, True)
        kept = os.path.join(tmp, "snapshot.json")
        ctl_path = os.path.join(tmp, "control.json")
        defaults_path = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(__file__))),
                                     "lib", "control-defaults.json")
        ctlfacts = {"lanekinds": ["issue", "followup"], "lanesmax": 100, "nowmax": 3,
                    "cardidre": r"^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$"}
        if snap is not None:
            with open(kept, "w", encoding="utf-8") as fh:
                json.dump(snap, fh)
            os.utime(kept, (1700000000, 1700000000))
        if ctl is not None:
            with open(ctl_path, "w", encoding="utf-8") as fh:
                json.dump(ctl, fh)
        return tmp, kept, ctl_path, defaults_path, ctlfacts

    @staticmethod
    def _read(path):
        with open(path, encoding="utf-8") as fh:
            return fh.read()

    def test_refreshmode_file_updates_mode_moves_mtime_and_preserves_held(self):
        """Bug caught: patching snapshot.json on a control mode change fails to replace the file atomically,
        leaves mtime unchanged so live readers miss it, or overwrites held/order fields."""
        snap = self._snap(
            ctl={"mode": "run", "pauseUntil": None, "guard": 98, "held": [4, 9], "order": [7], "signin": None},
            health_over={"state": "running", "reason": None, "time": "2026-11-10T12:00:00Z"},
        )
        _, kept, ctl_path, defaults_path, ctlfacts = self._file_fixture(
            snap=snap,
            ctl={"mode": "pause", "pauseUntil": "2026-11-10T14:00:00Z", "guard": 90, "held": [4, 99], "order": [1]},
        )
        before = os.stat(kept)
        changed = healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts)
        after = os.stat(kept)
        self.assertTrue(changed)
        self.assertNotEqual(after.st_ino, before.st_ino)
        self.assertEqual(after.st_mtime_ns, before.st_mtime_ns + 1_000_000)
        got = json.loads(self._read(kept))
        self.assertEqual(got["control"]["mode"], "pause")
        self.assertEqual(got["control"]["pauseUntil"], "2026-11-10T14:00:00Z")
        self.assertEqual(got["control"]["guard"], 90)
        self.assertEqual(got["control"]["held"], [4, 9])
        self.assertEqual(got["control"]["order"], [7])
        self.assertEqual(got["health"]["state"], "paused")
        self.assertIsNone(got["health"]["reason"])
        # Same-tick write steps mtime_ns by exactly +1 ms from the prior snapshot time, never jumping to wall clock.
        with open(ctl_path, "w", encoding="utf-8") as fh:
            json.dump({"mode": "run", "pauseUntil": None, "guard": 90}, fh)
        now_ns = after.st_mtime_ns + 5_000_000_000
        os.utime(kept, ns=(now_ns, now_ns))
        os.utime(ctl_path, ns=(now_ns, now_ns))
        self.assertTrue(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        self.assertEqual(os.stat(kept).st_mtime_ns, now_ns + 1_000_000)

    def test_pause_uses_live_signin_instead_of_stale_snapshot_signin(self):
        """Bug caught: after control resume clears signin to null, a subsequent control pause before the next
        snapshot build resurrected the snapshot's old control.signin as health.reason."""
        f = self._facts()
        snap = self._snap(
            ctl={"mode": "pause", "pauseUntil": None, "guard": 98, "signin": "auth failed"},
            health_over={"state": "paused", "reason": "auth failed"},
        )
        resumed = healthin.refreshmode(f, snap, {"mode": "run", "pauseUntil": None, "guard": 98, "signin": None})
        self.assertEqual((resumed["health"]["state"], resumed["health"]["reason"]), ("running", None))
        repaused = healthin.refreshmode(f, resumed, {"mode": "pause", "pauseUntil": None, "guard": 98, "signin": None})
        self.assertEqual((repaused["health"]["state"], repaused["health"]["reason"]), ("paused", None))
        new_fail = healthin.refreshmode(f, resumed, {"mode": "pause", "pauseUntil": None, "guard": 98, "signin": "re-auth"})
        self.assertEqual((new_fail["health"]["state"], new_fail["health"]["reason"]), ("paused", "re-auth"))

    def test_refreshmode_file_updates_under_build_lock_and_skips_unreadable(self):
        """Bug caught: refreshmode_file skipped mode updates while snapshot.json.lock was held by a running build,
        or failed/rewrote snapshot.json when control.json or snapshot.json was missing, empty, or corrupt."""
        from .. import locks
        snap = self._snap(health_over={"state": "running", "reason": None})
        _, kept, ctl_path, defaults_path, ctlfacts = self._file_fixture(
            snap=snap, ctl={"mode": "pause", "pauseUntil": None, "guard": 98},
        )
        stat_before = os.stat(kept)
        # Held build lock: still patches snapshot.json immediately without waiting for the build to end.
        with locks.held(kept + ".lock", wait=False):
            self.assertTrue(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        self.assertNotEqual(os.stat(kept).st_ino, stat_before.st_ino)
        self.assertEqual(os.stat(kept).st_mtime_ns, stat_before.st_mtime_ns + 1_000_000)
        self.assertEqual(json.loads(self._read(kept))["health"]["state"], "paused")
        raw_before = self._read(kept)
        # Missing, empty, or corrupt control.json leaves snapshot.json untouched.
        os.remove(ctl_path)
        self.assertFalse(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        for bad in ("", "{not json"):
            with open(ctl_path, "w", encoding="utf-8") as fh:
                fh.write(bad)
            self.assertFalse(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        self.assertEqual(self._read(kept), raw_before)
        # Corrupt or missing snapshot.json returns False without creating or overwriting it.
        with open(ctl_path, "w", encoding="utf-8") as fh:
            json.dump({"mode": "pause", "pauseUntil": None, "guard": 98}, fh)
        with open(kept, "w", encoding="utf-8") as fh:
            fh.write("{corrupt")
        self.assertFalse(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        self.assertEqual(self._read(kept), "{corrupt")
        os.remove(kept)
        self.assertFalse(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        self.assertFalse(os.path.exists(kept))

    def test_refreshmode_file_waits_for_pub_lock_and_patches_target(self):
        """Bug caught: refreshmode_file raced with snapshot publishing instead of serializing on
        snapshot.json.pub.lock, or shifted a staged target file's build-start mtime."""
        import threading

        from .. import locks
        snap_pause = self._snap(
            ctl={"mode": "pause", "pauseUntil": None, "guard": 98, "held": [4], "signin": None},
            health_over={"state": "paused", "reason": None},
        )
        tmp, kept, ctl_path, defaults_path, ctlfacts = self._file_fixture(
            snap=snap_pause, ctl={"mode": "run", "pauseUntil": None, "guard": 98},
        )
        staged = os.path.join(tmp, "snapshot.json.staged")
        with open(staged, "w", encoding="utf-8") as fh:
            json.dump(snap_pause, fh)
        staged_ns = 1700000123_000_000_000
        os.utime(staged, ns=(staged_ns, staged_ns))
        # Direct target patch (as snapkeep() runs under pub.lock) updates mode and keeps mtime exact.
        self.assertTrue(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts, target=staged))
        self.assertEqual(os.stat(staged).st_mtime_ns, staged_ns)
        self.assertEqual(json.loads(self._read(staged))["control"]["mode"], "run")
        self.assertEqual(json.loads(self._read(kept))["control"]["mode"], "pause")
        # While pub.lock is held, refreshmode_file waits until release and patches the newly published snapshot.
        started = threading.Event()
        result = []

        def run():
            started.set()
            result.append(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))

        with locks.held(kept + ".pub.lock", wait=False):
            t = threading.Thread(target=run)
            t.start()
            self.assertTrue(started.wait(5))
            # Publish a fresh snapshot still carrying mode=pause and clear/set live mode=run while holding pub.lock.
            os.replace(staged, kept)
            with open(kept, "w", encoding="utf-8") as fh:
                json.dump(snap_pause, fh)
            os.utime(kept, ns=(staged_ns, staged_ns))
        t.join(5)
        self.assertFalse(t.is_alive())
        self.assertEqual(result, [True])
        self.assertEqual(json.loads(self._read(kept))["control"]["mode"], "run")
        self.assertEqual(os.stat(kept).st_mtime_ns, staged_ns + 1_000_000)

    def test_refreshmode_file_noop_when_unchanged(self):
        """Bug caught: refreshmode_file rewrites snapshot.json and moves its mtime when mode, pauseUntil,
        guard, health.state, and health.reason did not change."""
        snap = self._snap(
            ctl={"mode": "pause", "pauseUntil": None, "guard": 98, "signin": None},
            health_over={"state": "paused", "reason": None},
        )
        _, kept, ctl_path, defaults_path, ctlfacts = self._file_fixture(
            snap=snap, ctl={"mode": "pause", "pauseUntil": None, "guard": 98},
        )
        before = os.stat(kept)
        self.assertFalse(healthin.refreshmode_file(self._facts(), kept, ctl_path, defaults_path, ctlfacts))
        after = os.stat(kept)
        self.assertEqual((after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns))

    def test_old_pushed_card_not_stuck_and_still_in_landing_merged(self):
        """Bug caught (#4578): indexed() added lone pushed lines of cards over 30 days old into k.cards when
        landingpr.json had a merge record; ending() leaves a pushed-only card open, so health.stuck reported landed
        cards as stuck."""
        import time
        asmfix = importlib.import_module("pylib.tests.asmfix")
        now = int(time.time())
        old_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 31 * 86400))
        old_tag = time.strftime("%Y%m%dT%H%M%S", time.gmtime(now - 31 * 86400))
        old_card = f"c{old_tag}-ex-1956"
        stuck_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - 2 * 86400))
        stuck_tag = time.strftime("%Y%m%dT%H%M%S", time.gmtime(now - 2 * 86400))
        stuck_card = f"c{stuck_tag}-ex-2001"
        base = {"result": "ok", "sha": "", "reason": "", "repo": "ex", "tokens": {"claude": 0, "codex": 0}}
        old_lines = [
            json.dumps({**base, "card": old_card, "issue": 1956, "step": "picked", "time": old_at, "title": "old"}, separators=(",", ":")),
            json.dumps({**base, "card": old_card, "issue": 1956, "step": "landed", "time": old_at, "sha": "a" * 40, "product": True}, separators=(",", ":")),
            json.dumps({**base, "card": old_card, "issue": 1956, "step": "pushed", "time": old_at, "pr": 41}, separators=(",", ":")),
        ]
        stuck_lines = [
            json.dumps({**base, "card": stuck_card, "issue": 2001, "step": "picked", "time": stuck_at, "title": "stuck"}, separators=(",", ":")),
            json.dumps({**base, "card": stuck_card, "issue": 2001, "step": "worktree", "time": stuck_at,
                        "pid": 2 ** 22 + 7, "started": "Mon Jan  1 00:00:00 2001"}, separators=(",", ":")),
        ]
        with tempfile.TemporaryDirectory(prefix="snap-old-pushed.") as tmp:
            main = os.path.join(tmp, "main")
            cards_dir = os.path.join(tmp, "cards")
            st = os.path.join(main, "conveyor", "state")
            cfg = os.path.join(tmp, "cfg")
            os.makedirs(cards_dir)
            os.makedirs(cfg)
            asmfix.write(os.path.join(main, ".conveyor", "project.json"), json.dumps(asmfix.PACK))
            git = ["git", "-C", main, "-c", "user.name=t", "-c", "user.email=t@example.com"]
            for args in (["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-qm", "pack"]):
                subprocess.run(git + args, check=True, capture_output=True)
            cards_path = os.path.join(st, "cards.jsonl")
            asmfix.write(cards_path, "\n".join(old_lines) + "\n")
            asmfix.write(os.path.join(st, "control.json"), "{}\n")
            asmfix.write(os.path.join(st, "landingpr.json"),
                         json.dumps({"number": 42, "merged": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now))}) + "\n")
            asmfix.write(os.path.join(st, "clis.json"),
                         json.dumps({"at": now, "clis": {"claude": ["m"], "codex": ["x"], "opencode": None, "antigravity": None}, "px": False}) + "\n")
            snapgh = os.path.join(st, "snapgh")
            asmfix.write(os.path.join(snapgh, "issues"), "[]\n")
            asmfix.write(os.path.join(snapgh, "gh"), "true\n")
            asmfix.write(os.path.join(snapgh, "ghreach"), "true\n")
            asmfix.write(os.path.join(snapgh, "at"), "")
            os.utime(os.path.join(snapgh, "at"), (now + 3600, now + 3600))
            env = {**os.environ, "HOME": tmp, "XDG_CONFIG_HOME": cfg, "CONVEYOR_MAIN": main, "CONVEYOR_CARDS": cards_dir}
            env.pop("CONVEYOR_STDB_SOCK", None)
            cmd = ["bash", os.path.join(CONVEYOR, "conveyor.sh"), "snapshot"]
            # Issue #4578 Done-when requires running conveyor.sh snapshot end to end.
            res = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=60, check=False)
            self.assertEqual(res.returncode, 0, res.stderr)
            snap = json.loads(res.stdout)
            self.assertEqual(snap["health"]["stuck"], [])
            self.assertIn(old_card, snap["health"]["landingMerged"]["cards"])
            self.assertIn(1956, snap["health"]["landingMerged"]["issues"])
            with open(cards_path, "a", encoding="utf-8") as fh:
                fh.write("\n".join(stuck_lines) + "\n")
            res2 = subprocess.run(cmd + ["--fresh"], env=env, capture_output=True, text=True, timeout=60, check=False)
            self.assertEqual(res2.returncode, 0, res2.stderr)
            snap2 = json.loads(res2.stdout)
            self.assertEqual([x["card"] for x in snap2["health"]["stuck"]], [stuck_card])
            self.assertIn(old_card, snap2["health"]["landingMerged"]["cards"])
            self.assertIn(1956, snap2["health"]["landingMerged"]["issues"])

    def test_indexed_cache_hit_keeps_oldpushed_for_landing_merged(self):
        """Bug caught (#4578): omitting oldpushed from indexed()'s cache[window] names drops older merged PR cards on
        warm daemon reads."""
        asmfix = importlib.import_module("pylib.tests.asmfix")
        records = importlib.import_module("pylib.snapshot.records")
        old_card = "c20261010T010000-ex-1956"
        lines = [
            asmfix.line(old_card, 1956, step, "01:00:00", **kw).replace("2026-11-10", "2026-10-10")
            for step, kw in (("picked", {"title": "old"}), ("landed", {"sha": "a" * 40, "product": True}), ("pushed", {"pr": 41}))
        ]
        with tempfile.TemporaryDirectory(prefix="snap-old-cache.") as tmp:
            asmfix.putback(self)
            st, args = asmfix.fixture(tmp)
            asmfix.write(os.path.join(st, "cards.jsonl"), "\n".join(lines) + "\n")
            asmfix.write(os.path.join(st, "landingpr.json"), '{"number":42,"merged":"2026-11-10T10:00:00Z"}\n')
            base_args = args + ["panel=base"]
            rc1, out1, err1 = asmfix.run_in(st, base_args)
            self.assertEqual(rc1, 0, err1)
            snap1 = json.loads(out1)
            self.assertEqual(snap1["health"]["stuck"], [])
            self.assertEqual(snap1["health"]["landingMerged"]["cards"], [old_card])
            # Second indexed() call in the same turn cache hits cache[window] (ids is None).
            f = asmfix.assemble.Facts(st, asmfix.assemble.parse(base_args))
            config = asmfix.assemble.summary_config(f)
            k1, rc = records.copy(f, asmfix.ISSUES, io.StringIO(), config)
            self.assertEqual(rc, 0)
            self.assertEqual(k1.cards, [])
            self.assertEqual(len(k1.oldpushed), 1)
            k2, rc = records.copy(f, asmfix.ISSUES, io.StringIO(), config)
            self.assertEqual(rc, 0)
            self.assertEqual(k2.cards, [])
            self.assertEqual(k2.oldpushed, k1.oldpushed)
            rc2, out2, err2 = asmfix.run_in(st, base_args)
            self.assertEqual(rc2, 0, err2)
            snap2 = json.loads(out2)
            self.assertEqual(snap2["health"]["stuck"], [])
            self.assertEqual(snap2["health"]["landingMerged"]["cards"], [old_card])


class PushFixRecheck(unittest.TestCase):
    """Bug caught (#4618): fixof() marked a just-picked fix card gone when the read card records lacked its first line."""

    def setUp(self):
        self.asmfix = importlib.import_module("pylib.tests.asmfix")
        self.acts = importlib.import_module("pylib.snapshot.acts")
        self.records = importlib.import_module("pylib.snapshot.records")
        self.watch_jq = importlib.import_module("pylib.foreman.watch_jq")
        self.R = importlib.import_module("pylib.foreman.watch_record")
        self.addCleanup(setattr, self.R, "PROBLEMS", self.R.PROBLEMS)
        self.R.PROBLEMS = self.watch_jq.problems()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.asmfix.putback(self)
        self.st, self.args = self.asmfix.fixture(self.tmp.name)
        self.main = os.path.join(self.tmp.name, "main")
        self.sha = subprocess.run(["git", "-C", self.main, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
        self.fix_card = "c20261230T182156-ex-0"
        self.changed = [
            json.loads(self.asmfix.line("c1", 1, "picked", "01:00:00")),
            json.loads(self.asmfix.line("c1", 1, "landed", "02:00:00", sha=self.sha, product=True)),
            json.loads(self.asmfix.line("c1", 1, "push", "02:10:00", sha=self.sha, result="fail", kind="check", check="lint", reason="r")),
        ]
        self.asmfix.write(os.path.join(self.st, "control.json"), json.dumps({"rules": {"push": True}}))
        self.asmfix.write(os.path.join(self.st, "mainred.json"), json.dumps({"reds": [{"sha": self.sha, "card": self.fix_card, "push": {"check": "lint"}}]}))

    def _ended(self, loop=True):
        kept = {"health": {"loop": loop, "state": "running", "only": False}}
        return self.acts.endedrows(self.changed, self.st, kept, {"ended": [], "endClosed": []}, self.args)["pushNow"]["pushError"]

    def _wake(self, pe, loop=True):
        h = {"loop": loop, "gh": True, "time": f"{DAY0}12:00:00Z", "pushFailingSince": f"{DAY0}02:10:00Z",
             "state": "running", "blocked": [], "waiting": [], "stuck": [], "pushError": pe}
        args = ("--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                "--argjson", "await", "[]", "--argjson", "kept", "[]", "--argjson", "owed", "[]", "--argjson", "hist", "[null]",
                "--slurpfile", "kinds", os.path.join(os.path.dirname(CONVEYOR), ".claude", "scripts", "dashboard_needs.json"))
        rc, rows = self.R.problems(json.dumps({"belt": [], "queue": {}, "health": h}), *args)
        self.assertEqual(rc, 0, rows)
        return [r.split("\t") for r in rows if r.startswith("push")]

    def test_stale_records_reread_finds_picked_card_and_wakes_in_flight(self):
        self.records.append(self.st, "cards", self.asmfix.line(self.fix_card, 0, "picked", "02:11:00", mainRed=self.sha))
        pe = self._ended()
        self.assertEqual((pe["fix"]["card"], pe["fix"]["state"], pe["fix"]["needsYou"]), (self.fix_card, "picked", False))
        self.assertEqual(pe["fix"]["since"], f"{DAY0}02:11:00Z")
        rows = self._wake(pe)
        self.assertEqual(len(rows), 1, rows)
        self.assertEqual(rows[0][:2], [f"push:{self.sha}:{self.fix_card}:flight", "push fix in flight"])
        self.assertIn(f"its fix card {self.fix_card} is in flight, in its picked step", rows[0][3])
        self.assertNotIn("is gone", rows[0][3])

    def test_live_worktree_or_process_without_line_is_starting_and_absent_is_gone(self):
        procs = importlib.import_module("pylib.snapshot.procs")
        cards_dir = next(a.split("=", 1)[1] for a in self.args if a.startswith("cards="))
        wt = os.path.join(cards_dir, self.fix_card)
        # No line, no worktree, no process -> gone.
        pe = self._ended()
        self.assertEqual((pe["fix"]["state"], pe["fix"]["needsYou"]), ("gone", True))
        self.assertIn(f"its fix card {self.fix_card} is gone", self._wake(pe)[0][3])
        # Worktree directory exists -> starting (in flight while loop runs, needsYou when stopped).
        os.makedirs(wt)
        pe = self._ended(loop=True)
        self.assertEqual((pe["fix"]["state"], pe["fix"]["needsYou"]), ("starting", False))
        self.assertIn(f"its fix card {self.fix_card} is in flight, in its starting step", self._wake(pe)[0][3])
        self.assertEqual((self._ended(loop=False)["fix"]["state"], self._ended(loop=False)["fix"]["needsYou"]), ("starting", True))
        os.rmdir(wt)
        # Real .live shape from watch() (no "started"): dead pid -> gone, live pid -> starting.
        live_file = wt + ".live"
        self.asmfix.write(live_file, json.dumps({"step": "build", "at": f"{DAY0}02:11:00Z", "last": None, "turns": 0, "pid": 2 ** 22 + 7}))
        self.assertEqual((self._ended()["fix"]["state"], self._ended()["fix"]["needsYou"]), ("gone", True))
        self.asmfix.write(live_file, json.dumps({"step": "build", "at": f"{DAY0}02:11:00Z", "last": None, "turns": 0, "pid": os.getpid()}))
        self.assertEqual((self._ended()["fix"]["state"], self._ended()["fix"]["needsYou"]), ("starting", False))
        os.unlink(live_file)
        # Real loop.json shape from turnsay(): stale or unrelated loop -> gone; live loop listing card or others -> starting.
        loop_file = os.path.join(self.st, "loop.json")
        self_started = procs.started(os.getpid())
        self.asmfix.write(loop_file, json.dumps({"pid": os.getpid(), "started": "stale", "state": "running", "cards": [self.fix_card], "others": []}))
        self.assertEqual((self._ended()["fix"]["state"], self._ended()["fix"]["needsYou"]), ("gone", True))
        self.asmfix.write(loop_file, json.dumps({"pid": os.getpid(), "started": self_started, "state": "running", "cards": [], "others": []}))
        self.assertEqual((self._ended()["fix"]["state"], self._ended()["fix"]["needsYou"]), ("gone", True))
        self.asmfix.write(loop_file, json.dumps({"pid": os.getpid(), "started": self_started, "state": "running", "cards": [self.fix_card], "others": []}))
        self.assertEqual((self._ended(loop=True)["fix"]["state"], self._ended(loop=True)["fix"]["needsYou"]), ("starting", False))
        self.assertEqual((self._ended(loop=False)["fix"]["state"], self._ended(loop=False)["fix"]["needsYou"]), ("starting", True))
        self.asmfix.write(loop_file, json.dumps({"pid": os.getpid(), "started": self_started, "state": "running", "cards": [], "others": [self.fix_card]}))
        self.assertEqual((self._ended(loop=True)["fix"]["state"], self._ended(loop=True)["fix"]["needsYou"]), ("starting", False))

    def test_blocked_or_closed_card_found_on_reread_still_asks(self):
        pick = self.asmfix.line(self.fix_card, 0, "picked", "02:11:00", mainRed=self.sha)
        blk = self.asmfix.line(self.fix_card, 0, "blocked", "02:12:00", reason="tests failed")
        self.records.rewrite(self.st, "cards", (pick + "\n" + blk + "\n").encode("utf-8"))
        pe = self._ended()
        self.assertEqual((pe["fix"]["state"], pe["fix"]["needsYou"], pe["fix"]["reason"]), ("blocked", True, "tests failed"))
        cls = self.asmfix.line(self.fix_card, 0, "closed", "02:12:00", reason="done")
        self.records.rewrite(self.st, "cards", (pick + "\n" + cls + "\n").encode("utf-8"))
        pe = self._ended()
        self.assertEqual((pe["fix"]["state"], pe["fix"]["needsYou"]), ("closed", True))

    def test_push_fix_between_the_two_steps_of_a_shut_is_not_blocked(self):
        """Bug caught (#4808): a push's fix card that `shut` ended, its closed line not written yet, was put back in
        needsYou.blocked by the push item, and named blocked by the push wake and by the card that waits on it."""
        waiter = "c20261110T021300-ex-6"
        lines = [*map(json.dumps, self.changed), self.asmfix.line(self.fix_card, 0, "picked", "02:11:00", mainRed=self.sha),
                 self.asmfix.line(waiter, 6, "picked", "02:13:00"), self.asmfix.line(waiter, 6, "start", "02:14:00", of="test")]
        cards_dir = next(a.split("=", 1)[1] for a in self.args if a.startswith("cards="))
        self.asmfix.write(os.path.join(cards_dir, waiter + ".live"), json.dumps(
            {"step": "test", "at": f"{DAY0}02:14:00Z", "last": f"{DAY0}11:59:00Z", "turns": 0, "pid": os.getpid(), "waits": {"on": self.fix_card}}))
        for reason, state in (("shut by the owner", "closed"), ("shut by the engine", "closed"), ("tests failed", "blocked")):
            with self.subTest(reason=reason):
                blk = self.asmfix.line(self.fix_card, 0, "blocked", "02:15:00", reason=reason)
                self.records.rewrite(self.st, "cards", ("\n".join([*lines, blk]) + "\n").encode("utf-8"))
                rc, out, err = self.asmfix.run_in(self.st, self.args)
                self.assertEqual(rc, 0, err)
                snap = json.loads(out)
                self.assertEqual(self.fix_card in [x["card"] for x in snap["needsYou"]["blocked"]], state == "blocked")
                self.assertEqual([x["waitsOn"]["state"] for x in snap["health"]["waitingOnCard"]], [state])
                for pe in (snap["health"]["pushError"], self._ended()):
                    self.assertEqual((pe["fix"]["state"], pe["fix"]["needsYou"]), (state, True))
                    self.assertIn(f"its fix card {self.fix_card} is {state}", self._wake(pe)[0][3])

    def test_endedrows_waits_for_mainred_lock_during_pick(self):
        import fcntl
        lock_path = os.path.join(self.st, "mainred.json.lock")
        real_flock = fcntl.flock
        with open(lock_path, "a", encoding="utf-8") as lk:
            real_flock(lk, fcntl.LOCK_EX)
            appended = []

            def flock_hook(fd, op):
                try:
                    return real_flock(fd, op)
                except BlockingIOError:
                    if not appended and op == (fcntl.LOCK_SH | fcntl.LOCK_NB):
                        appended.append(True)
                        self.records.append(self.st, "cards", self.asmfix.line(self.fix_card, 0, "picked", "02:11:00", mainRed=self.sha))
                        real_flock(lk, fcntl.LOCK_UN)
                    raise

            with mock.patch.object(fcntl, "flock", side_effect=flock_hook):
                pe = self._ended()
        self.assertTrue(appended)
        self.assertEqual((pe["fix"]["card"], pe["fix"]["state"], pe["fix"]["needsYou"]), (self.fix_card, "picked", False))


if __name__ == "__main__":
    unittest.main()
