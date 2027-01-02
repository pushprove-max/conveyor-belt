# SPDX-License-Identifier: Apache-2.0
"""Check tests.settings.survey (surveystate()), tests.suiteNow (spnow()), tests.suitePlan and tests.patternScan
in pylib/snapshot/suite.py and bench in bench.py. Compare shared fields with the JSON the bash snapshot gave
on the same state folder, number for number and key for key. Also check trend and comparison.
Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_suite.py."""
# unit: conveyor/pylib/snapshot/suite.py
# unit: conveyor/pylib/snapshot/bench.py
import contextlib
import importlib
import io
import json
import os
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
procs = importlib.import_module("pylib.snapshot.procs")
jqv = importlib.import_module("pylib.snapshot.jqv")
snapfix = importlib.import_module("pylib.tests.snapfix")
suite = importlib.import_module("pylib.snapshot.suite")
bench = importlib.import_module("pylib.snapshot.bench")
hostcli = importlib.import_module("pylib.snapshot.hostcli")
enc = jqv.enc

NOW = snapfix.NOW
DEAD = 2 ** 22 + 7
PACK = snapfix.PACK
FIELDS = ("survey", "suitePlan", "suiteNow", "patternScan", "bench")
# Expected bench.soloKey when no builder seat is set in control.json and Claude is installed.
DEFAULT_SOLO_KEY = f"solo-{json.loads(snapfix.source('lib/control-defaults.json'))['model']['model']}"


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def jl(*xs):
    return "".join((x if isinstance(x, str) else json.dumps(x, separators=(",", ":"))) + "\n" for x in xs)


def line(card, issue, step, t, **kw):
    return {"card": card, "issue": issue, "step": step, "time": f"2026-11-{t}Z", "result": "ok", "sha": kw.pop("sha", ""),
            "reason": "", "repo": "ex", "tokens": {"claude": 0, "codex": 0}, **kw}


gitdo = snapfix.gitdo


def commit(repo, msg):
    write(os.path.join(repo, "f.txt"), msg + "\n")
    gitdo(repo, "add", "-A")
    gitdo(repo, "commit", "-qm", msg)
    return gitdo(repo, "rev-parse", "HEAD")


def state(d, st, s1, s2, s3):
    """The state files each field reads: a weekly survey whose kept period (an older file's month) is next week's, so
    the next is the week after; three suite plans (an older one done, the newest still running, so the one between is
    taken) whose filings landed by issue, by a card that picked the entry again (its landed line in the ended list), and
    by the landed list; suite runs before the history's start, without a wall, before the plan, and two after its cards
    landed of which only the older holds their commits; a host file with the tmpfs on at 1 MB and a core kept; a board
    whose running run's process is gone; and a source with releases, a peeled tag, a bad name and main."""
    write(os.path.join(st, "control.json"), json.dumps({"testsFrom": "2026-11-02T00:00:00Z"}))
    write(os.path.join(st, "survey.json"), json.dumps({"month": "2026-W47", "issue": 12, "at": 5}))
    # Card ids of CARDIDRE's form and whole landed lines: the copy's check sets aside a line of any other.
    cl, cp = "c20261107T230000-ex-21", "c20261108T010000-ex-0"
    write(os.path.join(st, "cards.jsonl"), jl(line(cl, 21, "picked", "07T23:00:00"), line(cl, 21, "landed", "08T00:00:00", sha=s2, product=False),
                                              line(cp, 0, "picked", "08T01:00:00", entry="e1")))
    write(os.path.join(st, "archive", "ended.jsonl"), jl(line(cp, 0, "landed", "08T02:00:00", sha=s3, product=False)))
    write(os.path.join(st, "landed.tsv"), f"c20261106T000000-ex-22\t22\t{s2}\t2026-11-07T00:00:00Z\nshort\t1\n")
    write(os.path.join(st, "suiteruns.jsonl"), jl(
        {"time": "2026-11-01T00:00:00Z", "wall": 50, "files": {}},
        {"time": "2026-11-05T00:00:00Z", "wall": 40, "yieldSec": 3, "files": {"a": {"cpu": 1.25}, "b": {"cpu": 2}, "c": {}}},
        {"time": "2026-11-05T06:00:00Z", "files": {}},
        {"time": "2026-11-09T00:00:00Z", "wall": 30, "sha": s3, "yieldSec": 2.5, "files": {"a": {"cpu": 1}}},
        {"time": "2026-11-09T05:00:00Z", "wall": 20, "sha": s1, "files": {}}, "not json"))
    ta = os.path.join(st, "testactions")
    plan = {"action": "suite-plan", "state": "done", "end": "2026-11-06T01:00:00Z", "commit": s1, "target": 10, "toggles": None,
            "cards": [{"n": 1, "title": "split a"}], "skipped": False, "accelerators": {"testTmpfs": {"on": True, "value": "auto"}},
            "filed": {"1": "#21", "2": "e1", "3": "#22", "4": 7}}
    write(os.path.join(ta, "p1.json"), json.dumps({**plan, "id": "p1", "start": "2026-11-04T00:00:00Z", "filed": {}}))
    write(os.path.join(ta, "p2.json"), json.dumps({**plan, "id": "p2", "start": "2026-11-06T00:00:00Z", "asked": "x"}))
    write(os.path.join(ta, "p3.json"), json.dumps({**plan, "id": "p3", "start": "2026-11-09T00:00:00Z", "state": "running"}))
    write(os.path.join(ta, "j.json"), json.dumps({"id": "j", "action": "judge", "state": "done", "start": "2026-11-10T00:00:00Z"}))
    # Pattern scans: a1 started first and ended last, so the store's lastScanId is a1; a2 started later and ended done
    # first; the newest failed. a1 is taken as the one that ended done last (its patterns false: []; its skipped one
    # entry, so a reader that drops them shows); the store as psstore() writes it, with a key the snapshot leaves out. a1
    # filed its cards as an issue and a card (the Board marks them filed), and a third value that is no text, which the
    # snapshot leaves out.
    scan = {"action": "pattern-scan", "state": "done", "commit": s1, "cli": "claude", "model": "m", "effort": "low", "mode": "history",
            "since": "all", "area": None, "diffSpec": None, "diffs": "hotspots", "patterns": False, "cards": [{"n": 1}],
            "skipped": [{"line": 3, "why": "CARD 2 names no pattern"}]}
    # a1 has the self-heal triage of a scan of both sources (its clusterBatches false: []), and its dossier a
    # selfHeals with a key the snapshot leaves out.
    write(os.path.join(ta, "0000000000a1.json"), json.dumps({**scan, "id": "0000000000a1", "start": "2026-11-04T00:00:00Z", "end": "2026-11-06T02:00:00Z",
                                                             "source": "both", "promoteHarm": [{"id": "h00000000000a", "severity": "P1", "reason": "r"}],
                                                             "dropStale": [{"id": "h00000000000b", "kind": "duplicate", "reason": "r"}], "clusterBatches": False,
                                                             "filed": {"1": "#31", "2": "c20261106T020000-ex-2", "3": 7}}))
    write(os.path.join(ta, "0000000000a1.facts"), json.dumps({"range": "all", "selfHeals": {
        "openCount": 3, "promoteHarm": [{"id": "h00000000000a", "severity": "P1"}], "dropStale": [], "clusters": [{"id": "race", "count": 2, "sampleIds": ["h00000000000a"]}],
        "escalationRadar": {"count": 1, "areas": [{"area": "engine", "count": 1}], "files": [], "families": []}}}))
    write(os.path.join(ta, "0000000000a2.json"), json.dumps({**scan, "id": "0000000000a2", "start": "2026-11-06T00:00:00Z", "end": "2026-11-06T01:00:00Z"}))
    write(os.path.join(ta, "0000000000a3.json"), json.dumps({**scan, "id": "0000000000a3", "start": "2026-11-09T00:00:00Z", "state": "failed"}))
    # Not yet ended: a4 says running but its runner is gone (markdead() sets it failed); a5 and a6 queued, a6 asked
    # first, a5 with the later start, so a5 is first in the records' newest-first list and a6 is the one to take.
    write(os.path.join(ta, "0000000000a4.json"), json.dumps({**scan, "id": "0000000000a4", "start": "2026-11-10T03:00:00Z", "state": "running", "pid": DEAD}))
    write(os.path.join(ta, "0000000000a5.json"), json.dumps({**scan, "id": "0000000000a5", "start": "2026-11-10T02:00:00Z", "state": "queued", "asked": 2}))
    write(os.path.join(ta, "0000000000a6.json"), json.dumps({**scan, "id": "0000000000a6", "start": "2026-11-10T01:00:00Z", "state": "queued", "asked": 1}))
    write(os.path.join(ta, "patterns.json"), json.dumps({"watermarkSha": s1, "lastScanId": "0000000000a1", "lastScanAt": "2026-11-06T02:00:00Z",
                                                         "patterns": [{"id": "p1", "status": "proposed", "baselinePerWeek": 0.5},
                                                                      {"id": "p2", "status": "landed", "landedSha": s1, "baselinePerWeek": 2, "afterPerWeek": 0.5},
                                                                      {"id": "p3", "status": "landed", "baselinePerWeek": 1, "afterPerWeek": None},
                                                                      {"id": "p4", "status": "landed", "baselinePerWeek": True, "afterPerWeek": 1},
                                                                      {"id": "p5", "status": "filed", "baselinePerWeek": 1, "afterPerWeek": 0}], "other": 1}))
    write(os.path.join(d, "cfg", "conveyor", "host.json"), json.dumps({"testTmpfs": "auto", "testTmpMB": 1, "reserveCores": [0]}))
    write(os.path.join(st, "bench", "swe", "board.json"), json.dumps({
        "live": {"state": "running", "pid": DEAD, "current": "t1", "active": ["a"], "run": "r1"}, "soloKey": "stale",
        "versions": [{"name": "old"}], "expected": {"x": 1}}))
    src = os.path.join(d, "src")
    gitdo(d, "init", "-q", "-b", "main", src)
    commit(src, "a")
    gitdo(src, "tag", "v1.2.0")
    commit(src, "b")
    gitdo(src, "tag", "-a", "-m", "ten", "v1.10.0")
    gitdo(src, "tag", "v2.0")
    commit(src, "c")
    return src


def fixture(d, full):
    """Main's checkout (s1, s2, s3: its commits; the state folder inside it, as the shell finds it with no host file's
    record) and, with full, the state files state() writes and the bench source (None without)."""
    main = os.path.join(d, "main")
    st = os.path.join(main, "conveyor", "state")
    pack = json.loads(json.dumps(PACK))
    if full:
        pack["test"].update(survey="weekly", surveyHour=3, poolCommand="run-pool", cache="manifest")
    write(os.path.join(main, ".conveyor", "project.json"), json.dumps(pack))
    write(os.path.join(main, ".gitignore"), "conveyor/\n")
    gitdo(d, "init", "-q", "-b", "main", main)
    s1, s2, s3 = (commit(main, x) for x in ("one", "two", "three"))
    os.makedirs(st, exist_ok=True)
    os.makedirs(os.path.join(d, "cards"))
    return main, st, (state(d, st, s1, s2, s3) if full else None)


# The engine's limits the snapshot is asked with (FLAKY_DAYS, lib/flaky.sh; TAMAX, lib/testaction.sh; TADEBUGMAX and
# TADEBUGLIMIT, lib/testdebug.sh).
LIMITS = {"fd": 7, "tam": 3, "tdx": 3, "tdl": 2700}
# The fields of a state folder with no source state (no survey record, suite plan or run, host file, board or kept
# versions), with 16 cores, as the bash snapshot gave them.
BARE = {"survey": {"on": "off", "hour": 3, "last": None, "next": None,
                   "hours": [(NOW + (i - 12) * 3600) * 1000 for i in range(24)]}, "suitePlan": None,
        "suiteNow": {"run": None, "cores": 16, "accelerators": {"testTmpfs": {"value": "auto", "on": "{linux}"},
                                                               "test.poolCommand": {"value": None, "on": False}, "test.cache": {"value": "off", "on": False}},
                     "trend": [], "comparison": None,
                     "weeklyCardCost": {"days": 7, "top": [], "unmeasuredRuns": 0}},
        "patternScan": {"running": None, "latest": None, "watermarkSha": None, "commitsSinceWatermark": None, "lastScanId": None, "lastScanAt": None,
                        "patterns": [], "tracked": []},
        "bench": None}
# The fields of the whole fixture (state()), as the bash snapshot gave them.
SCANKEYS = {"action": "pattern-scan", "state": "done", "commit": "{s1}", "cli": "claude", "model": "m", "effort": "low", "mode": "history", "since": "all",
            "area": None, "diffSpec": None, "diffs": "hotspots"}
WAITING_COST = {"usd": None, "state": "waiting", "freshness": "waiting", "complete": False, "estimated": False,
                "pendingCall": False, "unpriced": 0, "model": None, "cli": None, "effort": None,
                "attempts": 0, "completed": 0, "updatedAt": None, "seq": 0}
FULL = {
    # A local hour resolved on the snapshot day instead of the next survey day gives the wrong date on the Board.
    "survey": {"on": "weekly", "hour": 3, "last": {"period": "2026-W47", "issue": 12, "at": None}, "next": "2026-11-23",
               "hours": [(NOW + (13 * 24 + i - 12) * 3600) * 1000 for i in range(24)]},
    "suitePlan": {"id": "p2", "start": "2026-11-06T00:00:00Z", "end": "2026-11-06T01:00:00Z", "commit": "{s1}", "target": 10, "toggles": [],
                  "cards": [{"n": 1, "title": "split a"}], "skipped": [], "accelerators": {"testTmpfs": {"on": True, "value": "auto"}},
                  "filed": {"1": "#21", "2": "e1", "3": "#22"}, "before": {"time": "2026-11-05T00:00:00Z", "wall": 40, "cpu": 3.25},
                  "landed": "2026-11-08T02:00:00Z", "after": {"time": "2026-11-09T00:00:00Z", "wall": 30, "cpu": 1}},
    "suiteNow": {"run": {"time": "2026-11-09T05:00:00Z", "wall": 20, "yieldSec": None, "cpu": None, "files": 0}, "cores": 15,
                 "accelerators": {"testTmpfs": {"value": "auto", "on": "{linux}"}, "test.poolCommand": {"value": "run-pool", "on": True},
                                  "test.cache": {"value": "manifest", "on": True}},
                 "trend": [{"time": "2026-11-05T00:00:00Z", "sha": None, "wall": 40, "cpu": 3.25, "files": 3, "yieldSec": 3},
                           {"time": "2026-11-09T00:00:00Z", "sha": "{s3}", "wall": 30, "cpu": 1, "files": 1, "yieldSec": None},
                           {"time": "2026-11-09T05:00:00Z", "sha": "{s1}", "wall": 20, "cpu": None, "files": 0, "yieldSec": None}],
                 "comparison": {"previous": {"time": "2026-11-09T00:00:00Z", "sha": "{s3}", "wall": 30, "cpu": 1, "files": 1, "yieldSec": None},
                                "latest": {"time": "2026-11-09T05:00:00Z", "sha": "{s1}", "wall": 20, "cpu": None, "files": 0, "yieldSec": None},
                                "populationChanged": True,
                                "counts": {"startedFailing": 0, "passedAgain": 0, "added": 0, "absent": 1, "unknown": 0, "latestUnknown": 0},
                                "skip": {"skipped": None, "todo": None, "reportingFiles": 0, "totalFiles": 0},
                                "preview": {"startedFailing": [], "passedAgain": [], "added": [], "absent": ["a"]},
                                "slower": []},
                 "weeklyCardCost": {"days": 7, "top": [], "unmeasuredRuns": 0}},
    "patternScan": {
        # A lost runner must report failure separately from the last completed scan and the queued one.
        "status": {"id": "0000000000a4", "start": "2026-11-10T03:00:00Z", "state": "failed",
                   "scannedCommits": None, "total": None, "reviewed": None, "remaining": None,
                   "activeWindow": None, "partialReason": None, "canContinue": None,
                   **{k: v for k, v in SCANKEYS.items() if k not in ("action", "state")}, "reason": assemble.acts.DEAD_RUN},
        "running": {**SCANKEYS, "state": "queued", "patterns": False, "cards": [{"n": 1}], "skipped": [{"line": 3, "why": "CARD 2 names no pattern"}], "id": "0000000000a6",
                    "start": "2026-11-10T01:00:00Z", "asked": 1, "cost": {**WAITING_COST, "model": "m", "cli": "claude", "effort": "low"}},
        "latest": {"id": "0000000000a1", "start": "2026-11-04T00:00:00Z", "end": "2026-11-06T02:00:00Z",
                   **{k: v for k, v in SCANKEYS.items() if k not in ("action", "state")}, "source": "both", "patterns": [], "cards": [{"n": 1}],
                   "skipped": [{"line": 3, "why": "CARD 2 names no pattern"}], "promoteHarm": [{"id": "h00000000000a", "severity": "P1", "reason": "r"}],
                   "dropStale": [{"id": "h00000000000b", "kind": "duplicate", "reason": "r"}], "clusterBatches": [],
                   "filed": {"1": "#31", "2": "c20261106T020000-ex-2"},
                   "selfHeals": {"promoteHarm": [{"id": "h00000000000a", "severity": "P1"}], "dropStale": [],
                                 "escalationRadar": {"count": 1, "areas": [{"area": "engine", "count": 1}], "files": [], "families": []},
                                 "clusters": [{"id": "race", "count": 2, "sampleIds": ["h00000000000a"]}]}},
        "watermarkSha": "{s1}", "commitsSinceWatermark": 2, "lastScanId": "0000000000a1", "lastScanAt": "2026-11-06T02:00:00Z",
        "patterns": [{"id": "p1", "status": "proposed", "baselinePerWeek": 0.5},
                     {"id": "p2", "status": "landed", "landedSha": "{s1}", "baselinePerWeek": 2, "afterPerWeek": 0.5},
                     {"id": "p3", "status": "landed", "baselinePerWeek": 1, "afterPerWeek": None},
                     {"id": "p4", "status": "landed", "baselinePerWeek": True, "afterPerWeek": 1},
                     {"id": "p5", "status": "filed", "baselinePerWeek": 1, "afterPerWeek": 0}],
        "tracked": [{"id": "p2", "landedSha": "{s1}", "before": None, "after": None, "outcome": None, "estimate": {"baselinePerWeek": 2, "afterPerWeek": 0.5}}]},
    # soloKey uses control-defaults.json's builder model once clinames=claude marks Claude installed.
    "bench": {"live": {"state": "stopped", "pid": DEAD, "current": None, "active": None, "run": "r1"}, "soloKey": DEFAULT_SOLO_KEY,
              "versions": [{"name": "main", "commit": "{main}"}, {"name": "v1.10.0", "commit": "{v1.10.0}"}, {"name": "v1.2.0", "commit": "{v1.2.0}"}],
              "expected": {"x": 1}}}



def stale(st, src):
    """versions.json as the hour before NOW's left it for the source src: one hour old, so a snapshot that keeps the
    list longer than its hour (a day) reads it in place of the source."""
    hour = time.strftime("%Y-%m-%dT%H", time.gmtime(NOW - 3600))
    write(os.path.join(st, "bench", "swe", "versions.json"), json.dumps({"key": f"{src} {hour}", "versions": [{"name": "v0.1.0", "commit": "abc"}]}))


class Same(unittest.TestCase):
    def compare(self, full, want, gone=None, acts=None, board=None):
        """The five fields of the Python snapshot on the fixture, each the same JSON text, number for number and key
        for key, as want (the bash snapshot's, with "{d}": the fixture's folder, "{s1}": main's first commit, "{main}",
        "{v1.10.0}" and "{v1.2.0}": the bench source's commits, "{linux}": whether this is Linux, "{pid}": this
        process), with 16 cores. gone: a bench source that is no folder (one that cannot be read, or a URL git reads),
        with stale() kept versions of it; acts: more files of the test actions' folder, {name: text, or a value written
        as JSON}; board: bench/swe/board.json written as JSON. Gives (the fields, the kept versions)."""
        with tempfile.TemporaryDirectory() as d:
            main, st, src = fixture(d, full)
            subs = {"{d}": d, "{linux}": sys.platform.startswith("linux"), "{pid}": os.getpid(),
                    "{s1}": gitdo(main, "rev-list", "--max-parents=0", "HEAD"), "{s3}": gitdo(main, "rev-parse", "HEAD")}
            if src:
                subs.update({f"{{{v}}}": gitdo(src, "rev-parse", f"{v}^{{commit}}") for v in ("main", "v1.10.0", "v1.2.0")})
            for n, v in (acts or {}).items():
                write(os.path.join(st, "testactions", n), v if isinstance(v, str) else json.dumps(v))
            if board is not None:
                write(os.path.join(st, "bench", "swe", "board.json"), json.dumps(board))
            if gone:
                src = gone
                stale(st, src)
            # When full or a board is present, stub claude on PATH with clinames=claude so the snapshot checks that the
            # builder seat reaches bench.soloKey.
            use_bin = full or board is not None
            if use_bin:
                # stub: claude executable on PATH so hostclis() reports Claude installed without calling a real CLI.
                write(os.path.join(d, "bin", "claude"), "#!/bin/sh\nexit 0\n")
                os.chmod(os.path.join(d, "bin", "claude"), 0o755)
            os.makedirs(os.path.join(d, "shm"))
            # PATH: d/bin first (stub claude when use_bin); the tmpfs folder of testtmpfs() in d.
            path = [p for p in os.environ.get("PATH", "").split(":") if p]
            env = {"PATH": ":".join(([f"{d}/bin"] if use_bin else []) + path), "CONVEYOR_TEST_SHM": os.path.join(d, "shm")}
            args = [a if a != "clinames=" else "clinames=claude" for a in snapfix.snapargs(main, d, LIMITS)] if use_bin else snapfix.snapargs(main, d, LIMITS)
            pout, perr = io.StringIO(), io.StringIO()
            with mock.patch.dict(os.environ, env), mock.patch.object(procs, "ncpu", lambda: 16), contextlib.redirect_stdout(pout), \
                    contextlib.redirect_stderr(perr):
                # With no bench source, one that is not there: never this checkout's origin, which differs from one
                # machine to another.
                rc = assemble.run(st, [*args, f"benchsource={src or os.path.join(d, 'nosource')}"])
            self.assertEqual(rc, 0, perr.getvalue()[-2000:])
            r = jqv.loads(pout.getvalue())
            py = {"survey": r["tests"]["settings"]["survey"], "suitePlan": r["tests"]["suitePlan"], "suiteNow": r["tests"]["suiteNow"],
                  "patternScan": r["tests"]["patternScan"], "bench": r["bench"]}
            for k in FIELDS:
                self.assertEqual(enc(py[k]), enc(snapfix.fill(want[k], subs)), f"{k}: the Python snapshot's is the first, the bash snapshot's the second")
            self.assertNotIn("serena", r, "retired serena key must not be in snapshot")
            self.assertEqual(list(r)[list(r).index("testMap") + 1], "bench", "bench is not where the bash snapshot put it")
            vp = os.path.join(st, "bench", "swe", "versions.json")
            if not os.path.exists(vp):
                return py, None
            with open(vp, encoding="utf-8") as fh:
                return py, json.load(fh)

    def test_fields(self):
        """Bug caught: the Python snapshot has no survey, suitePlan, suiteNow, patternScan or bench (left to this part of
        the port), or makes one otherwise than the shell on the same files: the survey's next date past the kept
        period, the plan taken, its run before, its cards' landed time by issue, entry and landed list, its run after
        that holds their commits (not the newest), a run's CPU and wait, the cores less those kept, an accelerator,
        a gone run shown stopped, the solo key, or the versions in release order. And the latest
        pattern scan's filed cards dropped (filed always {}), so the Board no longer marks a filed scan card as filed,
        or kept with a value that is no text."""
        # A full build used to read the same plan again for scans, actions and audits.
        with mock.patch("builtins.open", wraps=open) as opened:
            py, _ = self.compare(True, FULL)
        reads = [c for c in opened.call_args_list if str(c.args[0]).endswith("/testactions/p2.json")
                 and "w" not in c.args[1:]]
        self.assertEqual(len(reads), 1, reads)
        # The fixture reaches the branches it is built for: without them the comparison above proves little.
        self.assertEqual((py["survey"]["next"], py["survey"]["last"]), ("2026-11-23", {"period": "2026-W47", "issue": 12, "at": None}))
        p = py["suitePlan"]
        self.assertEqual((p["id"], p["landed"], p["before"]["time"], p["after"]["time"], p["filed"]),
                         ("p2", "2026-11-08T02:00:00Z", "2026-11-05T00:00:00Z", "2026-11-09T00:00:00Z", {"1": "#21", "2": "e1", "3": "#22"}))
        a = py["suiteNow"]["accelerators"]
        # testTmpfs "auto" takes the tmpfs folder on Linux only: on macOS both snapshots give /tmp, so off.
        linux = sys.platform.startswith("linux")
        self.assertEqual((a["testTmpfs"]["on"], a["test.poolCommand"]["on"], a["test.cache"]["on"]), (linux, True, True))
        self.assertEqual(py["bench"]["live"]["state"], "stopped")
        self.assertEqual([x["name"] for x in py["bench"]["versions"]], ["main", "v1.10.0", "v1.2.0"])
        # Bugs caught: the snapshot did not publish the store's watermark with the scan that ended done last, took the
        # scan that started last (a2), or left out latest's commit, cards or skipped (the Board's Latest scan reads them).
        s = py["patternScan"]
        self.assertEqual((s["latest"]["id"], s["latest"]["patterns"], s["lastScanId"], [p["id"] for p in s["patterns"]], "other" in s),
                         ("0000000000a1", [], "0000000000a1", ["p1", "p2", "p3", "p4", "p5"], False))
        self.assertEqual((s["latest"]["commit"], s["latest"]["cards"], s["latest"]["skipped"]),
                         (s["watermarkSha"], [{"n": 1}], [{"line": 3, "why": "CARD 2 names no pattern"}]))
        # Bugs caught: the Board's self-heal triage (parts/tests-patterns.js) has no data: latest leaves out its source,
        # its triage lines, the cards filed or its dossier's selfHeals, or gives that part's other keys (openCount).
        lt = s["latest"]
        self.assertEqual((lt["source"], [x["id"] for x in lt["promoteHarm"]], lt["dropStale"][0]["kind"], lt["clusterBatches"], lt["filed"]),
                         ("both", ["h00000000000a"], "duplicate", [], {"1": "#31", "2": "c20261106T020000-ex-2"}))
        self.assertEqual((sorted(lt["selfHeals"]), lt["selfHeals"]["escalationRadar"]["count"], lt["selfHeals"]["clusters"][0]["id"]),
                         (["clusters", "dropStale", "escalationRadar", "promoteHarm"], 1, "race"))
        # Bug caught: the old rates of a landed pattern (only the old keys) not shown as an estimate, or shown for one
        # with no measure since its landing (p3), a rate that is no number (p4) or a pattern not landed (p5).
        self.assertEqual(s["tracked"], [{"id": "p2", "landedSha": s["watermarkSha"], "before": None, "after": None, "outcome": None,
                                         "estimate": {"baselinePerWeek": 2, "afterPerWeek": 0.5}}])
        # Bugs caught: the commits on main after the watermark (s1; main has s2 and s3 after it) not counted; running
        # given as a record whose runner is gone (a4), as the newest queued one (a5) not the one asked first (a6), or
        # not at all.
        self.assertEqual((s["commitsSinceWatermark"], s["running"]["id"], s["running"]["state"], next(iter(s))), (2, "0000000000a6", "queued", "status"))

    def test_no_source_state(self):
        """Bug caught: with no survey record, suite plan, suite run, host file, board or kept versions, the
        Python snapshot gives these fields otherwise than the shell (a plan or run where the shell has null, a survey
        with a last, a board of its own)."""
        py, _ = self.compare(False, BARE)
        # Bug caught too: with no pattern scan and no store, tests.patternScan missing or null where the Board reads
        # its keys, not those of the empty store with nothing running.
        self.assertEqual((py["survey"]["last"], py["suitePlan"], py["suiteNow"]["run"], py["patternScan"]),
                         (None, None, None, {"running": None, "latest": None, "watermarkSha": None, "commitsSinceWatermark": None,
                                             "lastScanId": None, "lastScanAt": None, "patterns": [], "tracked": []}))

    def test_tracked_counts_timeouts_and_old_rate_estimates(self):
        """Keep counts (c1), timeouts (c2) and old rates as estimates (o1). Exclude a counted pattern with
        no signature (n1), an unlanded pattern (f1) and a nonnumeric rate (o2)."""
        store = {"watermarkSha": None, "lastScanId": None, "lastScanAt": None, "patterns": [
            {"id": "c1", "status": "landed", "landedSha": "a" * 40, "before": {"hits": 2, "exposed": 50}, "after": {"hits": 0, "exposed": 120},
             "outcome": "Lower after", "baselinePerWeek": 17, "afterPerWeek": 0},
            {"id": "c2", "status": "landed", "landedSha": "b" * 40, "before": None, "after": None, "outcome": "Rate not available: time limit"},
            {"id": "o1", "status": "landed", "landedSha": "c" * 40, "baselinePerWeek": 2, "afterPerWeek": 0.5},
            {"id": "n1", "status": "landed", "before": None, "after": None, "outcome": None, "baselinePerWeek": 1, "afterPerWeek": 3},
            {"id": "f1", "status": "filed", "before": {"hits": 1, "exposed": 40}, "after": {"hits": 1, "exposed": 40}, "outcome": "Not lower after"},
            {"id": "o2", "status": "landed", "baselinePerWeek": True, "afterPerWeek": 1}]}
        with tempfile.TemporaryDirectory() as d:
            ta = os.path.join(d, "testactions")
            write(os.path.join(ta, "patterns.json"), json.dumps(store))
            py = suite.psnap(types.SimpleNamespace(st=d), assemble.acts.actrecords(ta))
        self.assertEqual(py["tracked"], [
            {"id": "c1", "landedSha": "a" * 40, "before": {"hits": 2, "exposed": 50}, "after": {"hits": 0, "exposed": 120}, "outcome": "Lower after", "estimate": None},
            {"id": "c2", "landedSha": "b" * 40, "before": None, "after": None, "outcome": "Rate not available: time limit", "estimate": None},
            {"id": "o1", "landedSha": "c" * 40, "before": None, "after": None, "outcome": None, "estimate": {"baselinePerWeek": 2, "afterPerWeek": 0.5}}])

    def test_running_pattern_scan(self):
        """Bugs caught: the pattern scan running now (b1) not given as tests.patternScan.running when 21 newer actions
        push it out of the 20 records testacts() lists, or a queued one (b2, in that list) given instead; latest taken
        from the store's lastScanId (b1, which wrote the store and is not done yet) and not the scan that ended done
        (b3); or, with a watermark that main does not hold, a count of commits where the shell gives null."""
        live = {"id": "0000000000b1", "action": "pattern-scan", "state": "running", "pid": os.getpid(), "start": "2026-11-01T00:00:00Z"}
        queued = {"id": "0000000000b2", "action": "pattern-scan", "state": "queued", "asked": 0, "start": "2026-11-30T00:00:00Z"}
        done = {"id": "0000000000b3", "action": "pattern-scan", "state": "done", "start": "2026-10-01T00:00:00Z", "end": "2026-10-02T00:00:00Z"}
        store = {"watermarkSha": "f" * 40, "lastScanId": "0000000000b1", "lastScanAt": None, "patterns": []}
        newer = {f"j{n:02d}.json": {"id": f"j{n:02d}", "action": "judge", "state": "done", "start": f"2026-11-{n + 2:02d}T00:00:00Z"} for n in range(21)}
        # An interrupted scan must expose its unfinished review without replacing the last fileable proposals.
        partial = {"id": "0000000000b4", "start": "2026-10-03T00:00:00Z", "state": "stopped", "scannedCommits": 20001,
                   "total": 3, "reviewed": 2, "remaining": 1, "activeWindow": None, "partialReason": "stopped", "canContinue": True}
        want = {**BARE, "patternScan": {
            "status": {**partial, "end": "2026-10-03T00:10:00Z", "canContinue": False,
                       "checkpointReason": "The checkpoint key is missing or invalid."},
            "running": {**live, "pid": "{pid}", "cost": WAITING_COST}, "latest": {"id": "0000000000b3", "start": "2026-10-01T00:00:00Z", "end": "2026-10-02T00:00:00Z",
                                                            **{k: None for k in SCANKEYS if k not in ("action", "state")}, "source": None,
                                                            "patterns": [], "cards": [], "skipped": [], "promoteHarm": [], "dropStale": [], "clusterBatches": [],
                                                            "filed": {}, "selfHeals": None},
            "watermarkSha": "f" * 40, "commitsSinceWatermark": None, "lastScanId": "0000000000b1", "lastScanAt": None, "patterns": [], "tracked": []}}
        # b3's dossier does not read (cut short): bug caught, the snapshot fails on it or gives a selfHeals from it.
        py, _ = self.compare(False, want, acts={"0000000000b1.json": live, "0000000000b2.json": queued, "0000000000b3.json": done,
                                          "0000000000b4.json": {**partial, "action": "pattern-scan", "end": "2026-10-03T00:10:00Z"},
                                          "0000000000b3.facts": '{"selfHeals": {', "patterns.json": store, **newer})
        s = py["patternScan"]
        self.assertEqual((s["running"], s["latest"]["id"], s["commitsSinceWatermark"], s["lastScanId"]), ({**live, "cost": WAITING_COST}, "0000000000b3", None, "0000000000b1"))
        self.assertEqual((s["latest"]["selfHeals"], s["latest"]["source"], s["latest"]["promoteHarm"]), (None, None, []))

    def test_pattern_scan_latest_keeps_continue_id(self):
        """Bug caught: psnap() omitted continueId from latest, so a completed continued scan credited saved patterns
        to the last run once a new scan started."""
        prior_id = "0000000000c1"
        done = {"id": "0000000000c2", "action": "pattern-scan", "state": "done", "start": "2026-10-01T00:00:00Z",
                "end": "2026-10-02T00:00:00Z", "scannedCommits": 10, "total": 2, "reviewed": 2, "remaining": 0,
                "canContinue": False, "continueId": prior_id}
        want = {**BARE, "patternScan": {
            "status": {"id": done["id"], "start": done["start"], "state": "done", "scannedCommits": 10,
                       "total": 2, "reviewed": 2, "remaining": 0, "activeWindow": None, "partialReason": None,
                       "canContinue": False, "end": done["end"], "continueId": prior_id},
            "running": None,
            "latest": {"id": done["id"], "start": done["start"], "end": done["end"],
                       **{k: None for k in SCANKEYS if k not in ("action", "state")}, "source": None,
                       "scannedCommits": 10, "reviewed": 2, "remaining": 0, "total": 2, "continueId": prior_id,
                       "patterns": [], "cards": [], "skipped": [], "promoteHarm": [], "dropStale": [],
                       "clusterBatches": [], "filed": {}, "selfHeals": None},
            "watermarkSha": None, "commitsSinceWatermark": None, "lastScanId": None, "lastScanAt": None,
            "patterns": [], "tracked": []}}
        py, _ = self.compare(False, want, acts={f"{done['id']}.json": done})
        self.assertEqual(py["patternScan"]["latest"]["continueId"], prior_id)

    def test_pattern_scan_explains_missing_windows_and_changed_revision(self):
        key = "a" * 64
        scan = {"id": "0000000000b4", "action": "pattern-scan", "state": "stopped", "commit": "b" * 40,
                "checkpoint": key, "reviewed": 1, "total": 3, "remaining": 2, "canContinue": True}
        records = types.SimpleNamespace(scans=[scan], store=None)
        with tempfile.TemporaryDirectory() as st, mock.patch.object(suite, "audit_head", return_value=scan["commit"]) as head:
            f = types.SimpleNamespace(st=st)
            def status():
                return suite.psnap(f, records)["status"]

            missing = status()
            self.assertFalse(missing["canContinue"])
            self.assertIn("saved evidence windows", missing["checkpointReason"])
            write(os.path.join(st, "testactions", f"pattern-{key}", "1"), "{}")
            self.assertTrue(status()["canContinue"])
            head.return_value = "c" * 40
            stale = status()
            self.assertFalse(stale["canContinue"])
            self.assertIn("revision differs", stale["checkpointReason"])

    def test_stale_versions(self):
        """Bug caught: when the bench source cannot be read, the Python snapshot does not fall back to the last list
        kept for that source in an earlier hour as the shell does, or does not keep it under this hour (so the source
        is asked again on each snapshot)."""
        py, kept = self.compare(False, {**BARE, "bench": {"versions": [{"name": "v0.1.0", "commit": "abc"}]}}, gone="/nonexistent/conveyor-src")
        self.assertEqual(py["bench"], {"versions": [{"name": "v0.1.0", "commit": "abc"}]})
        self.assertEqual(kept, {"key": "/nonexistent/conveyor-src 2026-11-10T12", "versions": [{"name": "v0.1.0", "commit": "abc"}]})

    def test_unread_source_drops_kept_board_versions(self):
        """Bug caught: when no list of the bench source can be read now (the origin unreachable, none kept for it),
        the snapshot gave board.json's versions, which `bench swe versions` wrote from another source (a fork), so the
        Board listed the fork's releases. versions must be null then, the rest of board.json kept."""
        fork = {"live": None, "versions": [{"name": "v9.9.9", "commit": "f0"}], "max": 3}
        want = {"live": None, "versions": None, "max": 3, "soloKey": DEFAULT_SOLO_KEY}
        py, kept = self.compare(False, {**BARE, "bench": want}, board=fork)
        self.assertEqual(py["bench"], want)
        self.assertIsNone(kept["versions"])

    def test_url_source_read_again(self):
        """Bug caught: when the bench source is a URL (no folder) that git can read and versions.json holds only an
        earlier hour's list, the Python snapshot gives that stale list and does not read the source again with
        git ls-remote, as the shell does once its cache hour ends. The kept list is one hour old (stale()), so a list
        kept for a day fails here too."""
        with tempfile.TemporaryDirectory() as d:
            # A git bundle: a file, not a folder, that git ls-remote reads as it reads a URL, with no network.
            repo, bundle = os.path.join(d, "r"), os.path.join(d, "src.bundle")
            gitdo(d, "init", "-q", "-b", "main", repo)
            c = commit(repo, "a")
            gitdo(repo, "tag", "v1.0.0")
            gitdo(repo, "bundle", "create", "-q", bundle, "--all")
            fresh = [{"name": "main", "commit": c}, {"name": "v1.0.0", "commit": c}]
            py, kept = self.compare(False, {**BARE, "bench": {"versions": fresh}}, gone=bundle)
        self.assertEqual(py["bench"], {"versions": fresh})
        self.assertEqual(kept, {"key": f"{bundle} 2026-11-10T12", "versions": fresh})

    def test_own_source_fetched_tag(self):
        """Bug caught: with this checkout's origin as the bench source, versionsnow() gave the list `bench swe
        versions` kept this hour in place of the checkout's tags, so a release tag fetched after that read (v1.1.0)
        stayed hidden until the hour turned. The kept main, read from the origin itself, still stands over the
        checkout's older origin/main."""
        with tempfile.TemporaryDirectory() as d:
            repo, st, url = os.path.join(d, "eng"), os.path.join(d, "st"), "https://example.com/eng.git"
            gitdo(d, "init", "-q", "-b", "main", repo)
            c1 = commit(repo, "a")
            gitdo(repo, "tag", "v1.0.0")
            c2 = commit(repo, "b")
            gitdo(repo, "tag", "v1.1.0")
            gitdo(repo, "remote", "add", "origin", url)
            gitdo(repo, "update-ref", "refs/remotes/origin/main", c1)
            write(os.path.join(st, "bench", "swe", "versions.json"),
                  json.dumps({"key": f"{url} 2026-11-10T12", "versions": [{"name": "main", "commit": c2}, {"name": "v1.0.0", "commit": c1}]}))
            f = types.SimpleNamespace(st=st, code=repo, main=repo, o={}, clock=lambda: NOW)
            self.assertEqual(bench.versionsnow(f), [{"name": "main", "commit": c2}, {"name": "v1.1.0", "commit": c2}, {"name": "v1.0.0", "commit": c1}])

    def test_solokey_tracks_installed_claude_builder(self):
        """Bug caught: a solo run acquired a Claude model that Claude never reported."""
        f = types.SimpleNamespace(efforts=json.loads(snapfix.efforts()))
        for report, control, want in (
            ({}, {}, "solo-default"),
            ({"claude": None}, {}, "solo-default"),
            ({"claude": ["claude-opus-5-5"]}, {}, "solo-claude-opus-5-5"),
            ({"claude": None, "codex": ["gpt-x"]}, {"model": {"cli": "codex", "model": "gpt-x"}}, "solo-default"),
        ):
            h = hostcli.Host(f, control)
            h.report = report
            self.assertEqual(bench.solokey(h), want, (report, control))


class SuiteTrend(unittest.TestCase):
    def _spnow(self, runs, history_start="2026-11-02T00:00:00Z"):
        with tempfile.TemporaryDirectory() as d:
            st = os.path.join(d, "state")
            os.makedirs(st)
            write(os.path.join(st, "suiteruns.jsonl"), jl(*runs))
            f = types.SimpleNamespace(st=st, host=os.path.join(d, "no-host.json"), home=d, get=lambda _k: None)
            ctl = {"testsFrom": history_start} if history_start is not None else {}
            with mock.patch.object(procs, "ncpu", lambda: 4), mock.patch.object(procs, "reserved", lambda _h, _n: []):
                return suite.spnow(f, ctl, None)

    def test_zero_and_one_eligible_run(self):
        """Bug caught: 0 or 1 eligible whole runs emits a broken comparison or omits empty trend instead of null comparison."""
        zero = self._spnow([])
        self.assertEqual((zero["run"], zero["trend"], zero["comparison"]), (None, [], None))
        one = self._spnow([{"time": "2026-11-05T00:00:00Z", "how": "full", "sha": "a" * 40, "wall": 12, "yieldSec": 4,
                            "files": {"t/a.test.sh": {"result": "ok", "cpu": 1.5, "sec": 2}}}])
        self.assertEqual(one["trend"], [{"time": "2026-11-05T00:00:00Z", "sha": "a" * 40, "wall": 12, "cpu": 1.5, "files": 1, "yieldSec": 4}])
        self.assertIsNone(one["comparison"])

    def test_trend_bounds_order_and_exclusions(self):
        """Bug caught: trend exceeds 20 runs, orders newest-first, embeds per-file maps, includes hand/null-wall/bool-wall entries, or alters suiteNow.run."""
        eligible = [{"time": f"2026-11-{i + 2:02d}T00:00:00Z", "how": "full", "sha": f"{i:07x}", "wall": 100 - i, "yieldSec": i % 3,
                     "files": {"a": {"result": "ok", "cpu": 1.0}}} for i in range(25)]
        # Pre-historyStart exclusion is covered by Same.test_fields (which has fewer than 20 eligible runs).
        runs = [
            {"time": "2026-11-28T00:00:00Z", "how": "full", "wall": None, "files": {}},
            {"time": "2026-11-28T01:00:00Z", "how": "full", "wall": True, "files": {}},
            *reversed(eligible),
            {"time": "2026-11-29T00:00:00Z", "how": "hand", "sha": "f" * 40, "wall": 5, "files": {"h": {"result": "fail"}}},
        ]
        got = self._spnow(runs)
        trend = got["trend"]
        self.assertEqual(len(trend), 20)
        self.assertEqual([x["sha"] for x in trend], [f"{i:07x}" for i in range(5, 25)])
        self.assertEqual(set(trend[0]), {"time", "sha", "wall", "cpu", "files", "yieldSec"})
        # suiteNow.run stays untouched (suitetimed() matches suitewhole(), which still sees numeric wall on the hand run).
        self.assertEqual(got["run"]["time"], "2026-11-29T00:00:00Z")
        self.assertEqual(got["comparison"]["latest"]["sha"], f"{24:07x}")
        self.assertEqual(got["comparison"]["previous"]["sha"], f"{23:07x}")

    def test_comparison_transitions_unknown_and_population(self):
        """Bug caught: unknown results counted as pass/transition, added/absent files counted as transitions, or same-count swapped files hide populationChanged."""
        prev = {"time": "2026-11-05T00:00:00Z", "wall": 20, "files": {
            "sf": {"result": "ok"}, "pa": {"result": "fail"}, "keep_ok": {"result": "ok"}, "keep_fail": {"result": "fail"},
            "unk_to_fail": {"result": None}, "fail_to_unk": {"result": "fail"}, "ok_to_unk": {"result": "ok"},
            "str_unk": {"result": "unknown"}, "gone": {"result": "fail"}, "bad_entry": "not-a-dict"}}
        cur = {"time": "2026-11-06T00:00:00Z", "wall": 18, "files": {
            "sf": {"result": "fail"}, "pa": {"result": "ok"}, "keep_ok": {"result": "ok"}, "keep_fail": {"result": "fail"},
            "unk_to_fail": {"result": "fail"}, "fail_to_unk": {"result": None}, "ok_to_unk": {"result": "skipped"},
            "str_unk": {"result": "ok"}, "fresh": {"result": "ok"}, "bad_entry": {"result": "fail"}}}
        cmp_ = self._spnow([prev, cur])["comparison"]
        self.assertIs(cmp_["populationChanged"], True)
        self.assertEqual(cmp_["counts"], {"startedFailing": 1, "passedAgain": 1, "added": 1, "absent": 1, "unknown": 5, "latestUnknown": 2})
        self.assertEqual(cmp_["preview"], {"startedFailing": ["sf"], "passedAgain": ["pa"], "added": ["fresh"], "absent": ["gone"]})

    def test_comparison_skip_coverage_preserves_nulls(self):
        """Bug caught: missing/null skip or todo coerced to zero, excluded files counted in reportingFiles, or explicit zeros treated as null."""
        base = {"time": "2026-11-05T00:00:00Z", "wall": 10, "files": {"a": {"result": "ok"}}}
        # All null/missing skips
        s_none = self._spnow([base, {"time": "2026-11-06T00:00:00Z", "wall": 10, "files": {
            "a": {"result": "ok", "skipped": None, "todo": None}, "b": {"result": "ok"}}}])["comparison"]["skip"]
        self.assertEqual(s_none, {"skipped": None, "todo": None, "reportingFiles": 0, "totalFiles": 2})
        # Partial coverage with explicit zero, non-null skipped only, and null entry
        s_part = self._spnow([base, {"time": "2026-11-06T00:00:00Z", "wall": 10, "files": {
            "a": {"result": "ok", "skipped": 0, "todo": 2},
            "b": {"result": "ok", "skipped": 1, "todo": None},
            "c": {"result": "ok", "skipped": -1, "todo": True},
            "d": {"result": "ok"}}}])["comparison"]["skip"]
        self.assertEqual(s_part, {"skipped": 1, "todo": 2, "reportingFiles": 2, "totalFiles": 4})
        # Explicit zeros only
        s_zero = self._spnow([base, {"time": "2026-11-06T00:00:00Z", "wall": 10, "files": {
            "a": {"result": "ok", "skipped": 0, "todo": 0}}}])["comparison"]["skip"]
        self.assertEqual(s_zero, {"skipped": 0, "todo": 0, "reportingFiles": 1, "totalFiles": 1})
        # Non-dict files map preserves totalFiles=None
        s_bad = self._spnow([base, {"time": "2026-11-06T00:00:00Z", "wall": 10, "files": []}])["comparison"]
        self.assertIs(s_bad["populationChanged"], True)
        self.assertEqual(s_bad["skip"], {"skipped": None, "todo": None, "reportingFiles": 0, "totalFiles": None})

    def test_suite_plan_after_picks_first_qualifying_run(self):
        """Bug caught: spsnap() sorted qualifying runs after landed newest-first, so a later run replaced the first run's SAVES comparison."""
        with tempfile.TemporaryDirectory() as d:
            main, st, _ = fixture(d, True)
            s3 = gitdo(main, "rev-parse", "HEAD")
            write(os.path.join(st, "suiteruns.jsonl"), jl(
                {"time": "2026-11-05T00:00:00Z", "wall": 40, "files": {"a": {"cpu": 100}}},
                {"time": "2026-11-09T00:00:00Z", "wall": 30, "sha": s3, "files": {"a": {"cpu": 95}}},
                {"time": "2026-11-09T05:00:00Z", "wall": 20, "sha": s3, "files": {"a": {"cpu": 85}}},
            ))
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
            self.assertEqual(rc, 0, err.getvalue()[-2000:])
            after = jqv.loads(out.getvalue())["tests"]["suitePlan"]["after"]
            self.assertEqual(after, {"time": "2026-11-09T00:00:00Z", "wall": 30, "cpu": 95})

    def test_comparison_preview_bounds_and_slower_top_five(self):
        """Bug caught: preview exceeds 10 per bucket, slower exceeds 5 or includes faster/missing/invalid timings, or comparison embeds file maps."""
        prev_files: dict[str, dict[str, object]] = {f"sf{i:02d}": {"result": "ok"} for i in range(12)}
        prev_files.update({f"pa{i:02d}": {"result": "fail"} for i in range(12)})
        prev_files.update({f"ab{i:02d}": {"result": "ok"} for i in range(12)})
        cur_files: dict[str, dict[str, object]] = {f"sf{i:02d}": {"result": "fail"} for i in range(12)}
        cur_files.update({f"pa{i:02d}": {"result": "ok"} for i in range(12)})
        cur_files.update({f"ad{i:02d}": {"result": "ok"} for i in range(12)})
        # Timing cases: 6 cpu increases, 1 sec fallback increase, plus faster/unchanged/missing/invalid
        for i in range(6):
            prev_files[f"slow{i}"] = {"result": "ok", "cpu": 1.0, "sec": 10.0}
            cur_files[f"slow{i}"] = {"result": "ok", "cpu": 1.0 + (i + 1) * 0.5, "sec": 1.0}
        prev_files["sec_only"] = {"result": "ok", "cpu": None, "sec": 2.0}
        cur_files["sec_only"] = {"result": "ok", "cpu": 5.0, "sec": 12.0}
        prev_files["faster"] = {"result": "ok", "cpu": 5.0}
        cur_files["faster"] = {"result": "ok", "cpu": 1.0}
        prev_files["same"] = {"result": "ok", "cpu": 2.0}
        cur_files["same"] = {"result": "ok", "cpu": 2.0}
        prev_files["one_sided"] = {"result": "ok", "cpu": 1.0}
        cur_files["one_sided"] = {"result": "ok"}
        prev_files["neg"] = {"result": "ok", "cpu": -1.0}
        cur_files["neg"] = {"result": "ok", "cpu": 5.0}
        prev_files["bool_t"] = {"result": "ok", "cpu": True}
        cur_files["bool_t"] = {"result": "ok", "cpu": 5.0}
        cmp_ = self._spnow([{"time": "2026-11-05T00:00:00Z", "wall": 50, "files": prev_files},
                            {"time": "2026-11-06T00:00:00Z", "wall": 60, "files": cur_files}])["comparison"]
        self.assertEqual({k: len(v) for k, v in cmp_["preview"].items()}, {"startedFailing": 10, "passedAgain": 10, "added": 10, "absent": 10})
        self.assertEqual(cmp_["preview"]["startedFailing"][0], "sf00")
        self.assertEqual(cmp_["counts"]["startedFailing"], 12)
        self.assertEqual(cmp_["slower"], [
            {"file": "sec_only", "previous": 2.0, "latest": 12.0, "delta": 10.0, "metric": "sec"},
            {"file": "slow5", "previous": 1.0, "latest": 4.0, "delta": 3.0, "metric": "cpu"},
            {"file": "slow4", "previous": 1.0, "latest": 3.5, "delta": 2.5, "metric": "cpu"},
            {"file": "slow3", "previous": 1.0, "latest": 3.0, "delta": 2.0, "metric": "cpu"},
            {"file": "slow2", "previous": 1.0, "latest": 2.5, "delta": 1.5, "metric": "cpu"},
        ])
        self.assertNotIn("files", cmp_)
        self.assertIsInstance(cmp_["previous"]["files"], int)
        self.assertIsInstance(cmp_["latest"]["files"], int)


if __name__ == "__main__":
    unittest.main()
