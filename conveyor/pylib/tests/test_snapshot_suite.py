# SPDX-License-Identifier: Apache-2.0
"""The snapshot's tests.settings.survey, tests.suitePlan, tests.suiteNow, tests.patternScan, serena and bench made in
Python (pylib/snapshot/suite.py, bench.py), against the shell's (surveystate(), lib/survey.sh; spsnap() and spnow(),
lib/suiteplan.sh; pssnap(), lib/patternscan.sh; serenastatus(), lib/serena.sh; the bench part of snapshot() with swe_versionsnow(), bench/swe.sh, and
the jq of lib/snapshot.sh that puts them in the record) on the same state folder: each field the same JSON text,
number for number and key for key. Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_suite.py."""
# unit: conveyor/pylib/snapshot/suite.py
# unit: conveyor/pylib/snapshot/bench.py
import contextlib
import importlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
jqv = importlib.import_module("pylib.snapshot.jqv")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = jqv.enc

NOW = snapfix.NOW
DEAD = 2 ** 22 + 7
PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "bash run-tests.sh"}, "push": {"env": {}}, "models": {}}
FIELDS = ("survey", "suitePlan", "suiteNow", "patternScan", "serena", "bench")


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def jl(*xs):
    return "".join((x if isinstance(x, str) else json.dumps(x, separators=(",", ":"))) + "\n" for x in xs)


def line(card, issue, step, t, **kw):
    return {"card": card, "issue": issue, "step": step, "time": f"2026-11-{t}Z", "result": "ok", "sha": kw.pop("sha", ""),
            "reason": "", "repo": "ex", "tokens": {"claude": 0, "codex": 0}, **kw}


def gitdo(repo, *a):
    return subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", *a], check=True,
                          capture_output=True, text=True).stdout.strip()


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
    whose running run's process is gone; a source with releases, a peeled tag, a bad name and main; a serena that prints
    two lines."""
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
    # entry, so a reader that drops them shows); the store as psstore() writes it, with a key the snapshot leaves out.
    scan = {"action": "pattern-scan", "state": "done", "commit": s1, "cli": "claude", "model": "m", "effort": "low", "mode": "history",
            "since": "all", "area": None, "diffSpec": None, "diffs": "hotspots", "patterns": False, "cards": [{"n": 1}],
            "skipped": [{"line": 3, "why": "CARD 2 names no pattern"}]}
    # a1 has the self-heal triage of a scan of both sources (its clusterBatches false: []), and its dossier a
    # selfHeals with a key the snapshot leaves out.
    write(os.path.join(ta, "0000000000a1.json"), json.dumps({**scan, "id": "0000000000a1", "start": "2026-11-04T00:00:00Z", "end": "2026-11-06T02:00:00Z",
                                                             "source": "both", "promoteHarm": [{"id": "h00000000000a", "severity": "P1", "reason": "r"}],
                                                             "dropStale": [{"id": "h00000000000b", "kind": "duplicate", "reason": "r"}], "clusterBatches": False,
                                                             "filed": {"1": "#5", "2": 7}}))
    write(os.path.join(ta, "0000000000a1.facts"), json.dumps({"range": "all", "selfHeals": {
        "openCount": 3, "promoteHarm": [{"id": "h00000000000a", "severity": "P1"}], "dropStale": [], "clusters": [{"id": "race", "count": 2, "sampleIds": ["h00000000000a"]}],
        "escalationRadar": {"count": 1, "areas": [{"area": "engine", "count": 1}], "files": [], "families": []}}}))
    write(os.path.join(ta, "0000000000a2.json"), json.dumps({**scan, "id": "0000000000a2", "start": "2026-11-06T00:00:00Z", "end": "2026-11-06T01:00:00Z"}))
    write(os.path.join(ta, "0000000000a3.json"), json.dumps({**scan, "id": "0000000000a3", "start": "2026-11-09T00:00:00Z", "state": "failed"}))
    # Not yet ended: a4 says running but its runner is gone (testacts() sets it failed); a5 and a6 queued, a6 asked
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
    # stub: a serena on PATH whose --version prints two lines, as the real one does not run here.
    write(os.path.join(d, "bin", "serena"), "#!/bin/sh\nprintf 'serena 1.2.3\\nmore\\n'\n")
    os.chmod(os.path.join(d, "bin", "serena"), 0o755)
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


# The shell snapshot's parts on the fixture, as snapshot() makes them (the records read from a copy, READ, as there;
# its kept parts in a folder of their own, so the Python snapshot makes serena itself), then its own jq that puts them
# in the record. $5 is the bench block of snapshot() and $6 that jq, both cut from lib/snapshot.sh.
SHELL = r"""
export CONVEYOR_MAIN=$1 CONVEYOR_CARDS=$2 XDG_CONFIG_HOME=$3
. "$4/conveyor.sh" state-dir > /dev/null && for l in $SNAPLIBS; do . "$4/lib/$l.sh" || exit 9; done && names || exit 9
d=$(mktemp -d) && SNAPPARTS=$d/parts && READ=$d/rec || exit 9
cp "$STATE" "$READ" 2>/dev/null || : > "$READ"
svy=$(surveystate 2>/dev/null) && [ -n "$svy" ] || svy=null
snappart serena "$(serenakey)" "$d/serena" serenastatus 2>/dev/null && [ -s "$d/serena" ] || echo null > "$d/serena"
eval "$5"
jq -cn --argjson tp '[{"settings": {}}]' --argjson svy "$svy" --slurpfile spl <(spsnap) --slurpfile spn <(spnow) --slurpfile pss <(pssnap) --slurpfile sr "$d/serena" \
  --slurpfile bn "$d/bench" --argjson bv "$bv" "{} | .serena = \$sr[0] | $6 | {survey: .tests.settings.survey, suitePlan: .tests.suitePlan,
  suiteNow: .tests.suiteNow, patternScan: .tests.patternScan, serena, bench}"
jq -cn --argjson tdx "${TADEBUGMAX:-null}" --argjson tdl "${TADEBUGLIMIT:-null}" --argjson tam "${TAMAX:-null}" --argjson fd "$FLAKY_DAYS" \
  '{tdx: $tdx, tdl: $tdl, tam: $tam, fd: $fd}'
rm -rf "$d"
"""


def shellparts():
    """(the bench block of snapshot(), its jq that puts tests and bench in the record), cut from lib/snapshot.sh."""
    s = snapfix.source("lib/snapshot.sh")
    b = re.search(r'^  echo null > "\$d/bench"\n.*?^  fi$', s, re.MULTILINE | re.DOTALL)
    t = re.search(r"(\.tests = \(\$tp\[0\] .*?\.suiteNow = \$spn\[0\] else \. end\)).*?(\.bench = \(\$bn\[0\] .*? end\))", s)
    if b is None or t is None or ".serena = $sr[0]" not in s:
        raise AssertionError("lib/snapshot.sh makes bench, tests.suitePlan or serena with no shell this test can find")
    return b[0], f"{t[1]} | {t[2]}"


def stale(st, src):
    """versions.json as the hour before NOW's left it for the source src: one hour old, so a snapshot that keeps the
    list longer than its hour (a day) reads it in place of the source."""
    hour = time.strftime("%Y-%m-%dT%H", time.gmtime(NOW - 3600))
    write(os.path.join(st, "bench", "swe", "versions.json"), json.dumps({"key": f"{src} {hour}", "versions": [{"name": "v0.1.0", "commit": "abc"}]}))


class Same(unittest.TestCase):
    def compare(self, full, gone=None, acts=None):
        """gone: a bench source that is no folder (one that cannot be read, or a URL git reads), with stale() kept
        versions of it; acts: more files of the test actions' folder, {name: text, or a value written as JSON}."""
        with tempfile.TemporaryDirectory() as d:
            main, st, src = fixture(d, full)
            for n, v in (acts or {}).items():
                write(os.path.join(st, "testactions", n), v if isinstance(v, str) else json.dumps(v))
            if gone:
                src = gone
                stale(st, src)
            os.makedirs(os.path.join(d, "shm"))
            # PATH: the stub serena first (full), and no folder of a serena of this machine; the tmpfs folder of
            # testtmpfs() in d.
            path = [p for p in os.environ.get("PATH", "").split(":") if p and not os.path.exists(os.path.join(p, "serena"))]
            env = {"PATH": ":".join(([f"{d}/bin"] if full else []) + path), "CONVEYOR_TEST_SHM": os.path.join(d, "shm")}
            shenv = {**env, "TZ": "UTC", "CONVEYOR_TEST_POOL": f"2:{d}/slots", "SNAPLIBS": snapfix.quoted("commands/snapshot.sh", "SNAPLIBS"),
                     **({"CONVEYOR_BENCH_SOURCE": src} if src else {})}
            rc, out, err = snapfix.bash(SHELL, "-", main, os.path.join(d, "cards"), os.path.join(d, "cfg"), CONVEYOR, *shellparts(), **shenv)
            self.assertEqual(rc, 0, err[-2000:])
            got, consts = out.splitlines()
            want = jqv.loads(got)
            if gone:
                # The shell kept the list under this hour: put back the earlier hour's, so the Python snapshot reads it.
                stale(st, src)
            pout, perr = io.StringIO(), io.StringIO()
            with mock.patch.dict(os.environ, env), contextlib.redirect_stdout(pout), contextlib.redirect_stderr(perr):
                rc = assemble.run(st, [*snapfix.snapargs(main, d, json.loads(consts)), *([f"benchsource={src}"] if src else [])])
            self.assertEqual(rc, 0, perr.getvalue()[-2000:])
            r = jqv.loads(pout.getvalue())
            py = {"survey": r["tests"]["settings"]["survey"], "suitePlan": r["tests"]["suitePlan"], "suiteNow": r["tests"]["suiteNow"],
                  "patternScan": r["tests"]["patternScan"], "serena": r["serena"], "bench": r["bench"]}
            for k in FIELDS:
                self.assertEqual(enc(py[k]), enc(want[k]), f"{k}: the Python snapshot's is the first, the shell's the second")
            self.assertEqual(list(r).index("serena"), list(r).index("lintCommands") + 1, "serena is not where the shell puts it")
            self.assertEqual(list(r)[list(r).index("testMap") + 1], "bench", "bench is not where the shell puts it")
            vp = os.path.join(st, "bench", "swe", "versions.json")
            if not os.path.exists(vp):
                return py, None
            with open(vp, encoding="utf-8") as fh:
                return py, json.load(fh)

    def test_fields_as_the_shell(self):
        """Bug caught: the Python snapshot has no survey, suitePlan, suiteNow, serena or bench (left to this part of
        the port), or makes one otherwise than the shell on the same files: the survey's next date past the kept
        period, the plan taken, its run before, its cards' landed time by issue, entry and landed list, its run after
        that holds their commits (not the newest), a run's CPU and wait, the cores less those kept, an accelerator,
        serena's first line, a gone run shown stopped, the solo key, or the versions in release order."""
        py, _ = self.compare(True)
        # The fixture reaches the branches it is built for: without them the comparison above proves little.
        self.assertEqual((py["survey"]["next"], py["survey"]["last"]), ("2026-11-23", {"period": "2026-W47", "issue": 12, "at": None}))
        p = py["suitePlan"]
        self.assertEqual((p["id"], p["landed"], p["before"]["time"], p["after"]["time"], p["filed"]),
                         ("p2", "2026-11-08T02:00:00Z", "2026-11-05T00:00:00Z", "2026-11-09T00:00:00Z", {"1": "#21", "2": "e1", "3": "#22"}))
        a = py["suiteNow"]["accelerators"]
        # testTmpfs "auto" takes the tmpfs folder on Linux only: on macOS both snapshots give /tmp, so off.
        linux = sys.platform.startswith("linux")
        self.assertEqual((a["testTmpfs"]["on"], a["test.poolCommand"]["on"], a["test.cache"]["on"]), (linux, True, True))
        self.assertEqual((py["serena"]["version"], py["bench"]["live"]["state"]), ("serena 1.2.3", "stopped"))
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
                         ("both", ["h00000000000a"], "duplicate", [], {"1": "#5"}))
        self.assertEqual((sorted(lt["selfHeals"]), lt["selfHeals"]["escalationRadar"]["count"], lt["selfHeals"]["clusters"][0]["id"]),
                         (["clusters", "dropStale", "escalationRadar", "promoteHarm"], 1, "race"))
        # Bug caught: the tracked rates of a landed pattern not shown, or shown for one with no measure since its
        # landing (p3), a rate that is no number (p4) or a pattern not landed (p5).
        self.assertEqual(s["tracked"], [{"id": "p2", "landedSha": s["watermarkSha"], "baselinePerWeek": 2, "afterPerWeek": 0.5, "delta": -1.5}])
        # Bugs caught: the commits on main after the watermark (s1; main has s2 and s3 after it) not counted; running
        # given as a record whose runner is gone (a4), as the newest queued one (a5) not the one asked first (a6), or
        # not at all.
        self.assertEqual((s["commitsSinceWatermark"], s["running"]["id"], s["running"]["state"], next(iter(s))), (2, "0000000000a6", "queued", "running"))

    def test_no_source_state(self):
        """Bug caught: with no survey record, suite plan, suite run, host file, board, kept versions or serena, the
        Python snapshot gives these fields otherwise than the shell (a plan or run where the shell has null, a survey
        with a last, serena installed, a board of its own)."""
        py, _ = self.compare(False)
        # Bug caught too: with no pattern scan and no store, tests.patternScan missing or null where the Board reads
        # its keys, not those of the empty store with nothing running.
        self.assertEqual((py["survey"]["last"], py["suitePlan"], py["suiteNow"]["run"], py["serena"]["installed"], py["patternScan"]),
                         (None, None, None, False, {"running": None, "latest": None, "watermarkSha": None, "commitsSinceWatermark": None,
                                                    "lastScanId": None, "lastScanAt": None, "patterns": [], "tracked": []}))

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
        # b3's dossier does not read (cut short): bug caught, the snapshot fails on it or gives a selfHeals from it.
        py, _ = self.compare(False, acts={"0000000000b1.json": live, "0000000000b2.json": queued, "0000000000b3.json": done,
                                          "0000000000b3.facts": '{"selfHeals": {', "patterns.json": store, **newer})
        s = py["patternScan"]
        self.assertEqual((s["running"], s["latest"]["id"], s["commitsSinceWatermark"], s["lastScanId"]), (live, "0000000000b3", None, "0000000000b1"))
        self.assertEqual((s["latest"]["selfHeals"], s["latest"]["source"], s["latest"]["promoteHarm"]), (None, None, []))

    def test_stale_versions(self):
        """Bug caught: when the bench source cannot be read, the Python snapshot does not fall back to the last list
        kept for that source in an earlier hour as the shell does, or does not keep it under this hour (so the source
        is asked again on each snapshot)."""
        py, kept = self.compare(False, gone="/nonexistent/conveyor-src")
        self.assertEqual(py["bench"], {"versions": [{"name": "v0.1.0", "commit": "abc"}]})
        self.assertEqual(kept, {"key": "/nonexistent/conveyor-src 2026-11-10T12", "versions": [{"name": "v0.1.0", "commit": "abc"}]})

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
            py, kept = self.compare(False, gone=bundle)
        self.assertEqual(py["bench"], {"versions": fresh})
        self.assertEqual(kept, {"key": f"{bundle} 2026-11-10T12", "versions": fresh})


if __name__ == "__main__":
    unittest.main()
