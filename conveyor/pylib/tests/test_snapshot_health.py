# SPDX-License-Identifier: Apache-2.0
"""The snapshot's health builders (pylib/snapshot/health.py, stuck.py): each part on fixtures, against the part the jq
of lib/snapshot.sh and lib/views.sh made of the same fixtures (EXPECT, written as jq -c writes it). Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_health.py."""
# unit: conveyor/pylib/snapshot/health.py
# unit: conveyor/pylib/snapshot/stuck.py
# unit: conveyor/pylib/snapshot/healthin.py
# unit: conveyor/pylib/snapshot/healthrun.py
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
        '"log":"/l","fix":{"card":"cE","issue":0,"state":"build","needsYou":false}}'),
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
    def test_withdrawal_is_not_a_split_check(self):
        """With the rule Off, a withdrawn plan alone showed a Split check row with zero checks."""
        rec = [ln("c7", 7, "split", "09:00:00", result="ended"), ln("c7", 7, "review", "09:01:00", result="GO")]
        self.assertIsNone(health.lineparts(rec, [], set(), NOW, CTL, YES, LINTYES)["split"])

    def test_lineparts(self):
        """The parts of health made of the card lines: a block for a yes apart from the others, review-retry's give-back
        read from the retried lines, a block a landing followed left out, the unpushed landing and the failed pushes
        after it, the refusals and flaky pushes of the 24 hours alone, untimed, split and unchecked."""
        self.assertEqual(enc(health.lineparts(REC, OLD, AHEAD, NOW, CTL, YES, LINTYES)), EXPECT["lineparts"])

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


if __name__ == "__main__":
    unittest.main()
