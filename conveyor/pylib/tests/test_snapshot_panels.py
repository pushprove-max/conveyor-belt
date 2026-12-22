# SPDX-License-Identifier: Apache-2.0
"""Parity and contract tests for pylib.snapshot.panels vs the standalone jq fallback."""
import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONVEYOR = os.path.dirname(os.path.dirname(HERE))
ROOT = os.path.dirname(CONVEYOR)
SCRIPTS = os.path.join(ROOT, ".claude", "scripts")
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

from pylib.snapshot import panels as snapshot_panels

NOW = 1796817600  # 2026-12-09T12:00:00Z
AT = "2026-12-09T12:00:00Z"
LOCAL_DAY = "2026-12-09"


def _snap(**overrides):
    base = {
        "time": AT,
        "day": LOCAL_DAY,
        "testSkip": True,
        "landedCount": 0,
        "landedUsd": 0,
        "landedEstimate": 0,
        "needsYou": {"waiting": [], "blocked": [], "before": []},
        "belt": [],
        "queue": {"next": [], "order": [], "holding": [], "skipped": [], "waiting": [], "cards": []},
        "landed": [],
        "health": {
            "time": AT,
            "loop": True,
            "state": "running",
            "newest": AT,
            "blocked": [],
            "waiting": [],
            "stuck": [],
            "unpushed": [],
            "builderCap": 3,
        },
        "cost": {
            "today": 0,
            "week": 0,
            "perLanded": None,
            "landedAfter": {"1": 0, "2": 0, "3": 0, "more": 0},
            "unpricedSteps": 0,
            "cards": [],
            "unpriced": [],
            "picks": [],
        },
    }
    base.update(overrides)
    return base


def _rich_fixture():
    s0 = _snap(
        testSkip=True,
        landedCount=2,
        landedUsd=3.75,
        landedEstimate=1,
        autopilot={"on": False, "standing": ["first-test-retry"]},
        areaPrefix="area:",
        packLandAs="pr",
        packPrMerge="squash",
        packPick={"lists": {"claude": ["m-b"]}, "efforts": ["low", "high"]},
        packSplit={"max": 4},
        packReviews={"max": 2},
        reviewStops={"limit": 3},
        standing=["first-test-retry"],
        pushCheck=True,
        lintCommands=[{"run": "ruff", "files": "*.py"}],
        serena={"installed": True, "path": "/usr/bin/serena", "version": "1.0"},
        accounts=["acct-a"],
        limits=[{"account": "acct-a", "uses": ["build"], "pct": 42, "readAt": AT, "email": "a@example.com"}],
        inFlight=[{"account": "acct-a", "reviewAccount": "acct-b"}],
        modelSettings={
            "builder": {"model": "m-b", "effort": "high"},
            "reviewer": {"agent": "claude", "model": "m-r", "effort": "medium"},
            "judge": {"model": "m-j", "effort": "low", "clis": {"claude": True}},
        },
        control={"mode": "run", "account": "acct-a", "reviewAccount": "acct-b", "judgeOn": True,
                 "order": [10], "guard": 95, "suiteMachine": "m1", "suiteMode": "parallel",
                 "rules": {"healsdays": 14}, "heals": {"on": True}},
        belt=[
            {"card": "c-b1", "issue": 100, "title": "Building card", "step": "build", "lane": 1,
             "followup": True, "landed": False, "usd": 1.25, "estimate": True, "reading": True,
             "stalls": 2, "beyond": "now", "live": {"turns": 7}, "reviews": [{"round": 1, "verdict": "NO-GO", "counts": {"p1": 1}}],
             "track": {"files": ["a.py"], "tests": None, "steps": [], "at": AT, "since": AT,
                       "records": [{"name": "fix", "at": AT, "reason": "the Done-when check failed: item 1"}],
                       "detail": [{"name": "follow-ups filed", "state": "done"}]}},
            {"card": "c-r1", "issue": 101, "title": "Review card", "step": "review", "review": 1, "of": 2,
             "landed": False, "offCap": True, "usd": 0.5, "reading": True, "done": {"step": "land"}},
            {"card": "c-old-land", "issue": 102, "title": "Old landed retry", "step": "push", "landed": True,
             "track": {"steps": [{}, {}, {}, {}, {}, {"state": "failed"}], "reason": "push rejected"},
             "parent": 0},
            {"card": "c-fix-102", "issue": 103, "title": "Fix for 102", "step": "build", "landed": False, "parent": 102},
            {"card": "c-today-pf", "issue": 10, "title": "Today push fail", "step": "push", "landed": True,
             "track": {"steps": [{}, {}, {}, {}, {}, {"state": "failed"}], "reason": "push timeout"}},
        ],
        queue={
            "next": [{"issue": 20, "title": "Next 20"}],
            "order": [{"issue": 20, "title": "Next 20", "followup": True}],
            "holding": [{"issue": 21, "title": "Held 21", "waitsFor": [20], "followup": True}],
            "skipped": [{"issue": 22, "title": "Skip 22"}],
            "waiting": [{"issue": 23, "title": "Wait 23", "waitsFor": [20]}],
            "cards": [{"card": "c-q", "cardKind": "followup", "held": True, "rule": "r", "waitsFor": [20],
                       "release": "now", "pins": ["c-q-pin"], "part": {"n": 2, "of": 2}}],
            "laneBusy": ["bug"],
            "red": [{"card": "c-red"}],
            "unserved": [{"kind": "weird", "count": 2}, {"kind": "zero", "count": 0}],
        },
        open={
            "count": 3,
            "split": {"queued": 1},
            "held": [
                {"issue": 21, "title": "Held 21", "priority": "P1", "by": {"role": "outside", "login": "u"},
                 "from": "ext", "reasons": [{"kind": "you", "split": False}, {"kind": "label", "label": "hold"},
                                            {"kind": "waits", "waitsFor": [99]}]},
                {"issue": 24, "title": "Waits held", "reasons": [{"kind": "waits", "waitsFor": [20]}]},
            ],
            "issues": [{"issue": 20, "title": "Next 20"}, {"issue": 300, "title": "Open opt"}],
            "umbrellas": [{"issue": 50, "title": "Umb", "parts": [20]}],
        },
        awaitingDeploy=[{"issue": 40, "title": "Built 40", "since": AT}],
        mainTest={"issue": 55, "cases": ["t1"], "from": "a", "to": "b", "since": AT},
        needsYou={
            "waiting": [{"card": "c-w1", "issue": 60, "title": "Vis", "sentence": "adds btn", "since": AT,
                         "reviews": [{"round": 1, "verdict": "GO"}], "metrics": {"usd": 0.25, "estimate": True}}],
            "blocked": [
                {"card": "c-bl1", "issue": 61, "title": "Blk", "reason": "oops", "tail": "t", "since": AT,
                 "foreman": {"note": "checking", "ask": False, "since": "2026-12-09T11:55:00Z"}},
                {"card": "c-bl2", "issue": 0, "name": "Main red fix", "title": "Red", "reason": "push", "push": True,
                 "since": AT, "foreman": {"note": "need owner", "ask": True, "since": "2026-12-09T11:50:00Z"}},
                {"card": "c-bl3", "issue": 62, "title": "Retried note", "reason": "gone", "since": AT,
                 "foreman": {"note": "old", "ask": False, "since": "2026-12-09T11:00:00Z"}},
            ],
            "before": [{"card": "c-bf", "issue": 63, "title": "Before"}],
            "pipeline": [{"card": "c-pl", "issue": 64, "title": "Pipe"}],
            "farDeps": [{"card": "c-fd", "issue": 65, "title": "Far"}],
            "shutDeps": [{"issue": 66, "dependency": 12, "direct": True}],
            "asks": [{"card": "c-ask", "issue": 67, "title": "Ask"}],
            "heldCards": [{"card": "c-hc", "label": "Follow-up"}],
            "engine": {"triage": {"diag": "update"}, "commit": "abc", "reason": "r", "since": AT},
            "testRules": {"triage": {"diag": "cap"}, "time": AT, "matched": 10, "cap": 5},
            "prices": {"triage": {"diag": "price"}, "models": ["unknown-m"]},
        },
        recordsNewer=True,
        snapshotAt="2026-12-09T11:50:00Z",
        recordsNow={
            "building": 2,
            "waiting": [{"card": "c-w1", "issue": 60, "title": "Vis", "since": AT},
                        {"card": "c-w-new", "issue": 68, "title": "New wait", "sentence": "s", "since": AT}],
            "blocked": [{"card": "c-bl1", "issue": 61, "title": "Blk", "since": AT},
                        {"card": "c-q-pin", "issue": 0, "name": "Part", "title": "From pin",
                         "reason": "blocked", "since": AT, "waitsOn": "c-other"}],
        },
        landed=[
            {"card": "c20261209T114000-p0-10", "issue": 10, "title": "first", "step": "landed",
             "time": "2026-12-09T11:50:00Z", "totalSec": 900, "usd": 1.5, "estimate": True, "reviews": 1,
             "split": {"result": "split", "filed": [11]}},
            {"card": "c-today-pf", "issue": 10, "title": "Today push fail", "step": "landed",
             "time": "2026-12-09T11:45:00Z", "usd": 2.25, "reviews": 2},
            {"card": "c20261209T112000-p0-11", "issue": 11, "title": "second", "step": "closed",
             "time": "2026-12-09T11:40:00Z", "usd": 0, "reviews": 0, "split": {"result": "split", "cards": ["c-1"]}},
        ],
        branches=[{"card": "c-br", "issue": 0, "title": "Fast fix", "step": "landed", "time": AT}],
        declined=[{"id": "d1", "time": "2026-12-09T11:50:00Z", "card": "c1", "issue": 10, "finding": "f1",
                   "by": "judge", "why": "w1", "review": "2026-12-09T11:50:00Z"}],
        declinedRest=[{"id": "d2", "time": "2026-12-09T11:40:00Z", "card": "c2", "issue": 11, "finding": "f2",
                       "by": "owner", "why": "w2", "dismissed": {"time": AT, "by": "owner"}}],
        selfheals={
            "sorted": {"time": AT},
            "areas": [{"area": "area:engine", "count": 2}],
            "batched": {"h1": "c-batch-1"},
            "stepModels": {"check.first": "m-h"},
            "entries": [
                {"id": "legacy1", "time": AT, "card": "c1", "issue": 1, "area": "area:engine",
                 "finding": "f", "why": "the next turn picks it up"},
                {"id": "explicit1", "time": AT, "card": "c2", "issue": 2, "area": "area:engine",
                 "finding": "f2", "heal": "wait", "why": "the next turn picks it up"},
            ],
            "docs": {"areas": [], "batched": {"d1": 42}, "entries": [
                {"id": "doc1", "time": AT, "card": "c3", "issue": 3, "area": "area:docs",
                 "finding": "df", "why": "readme comment drift"},
            ]},
            "dropped": [
                {"id": "hx1", "time": AT, "card": "c4", "issue": 4, "finding": "xf", "why": "xw",
                 "dropped": {"time": AT, "why": "fixed", "batch": "c-b", "filed": "c-b"}},
                {"id": "hx2", "time": AT, "card": "c5", "issue": 5, "finding": "xf2", "why": "xw2",
                 "dropped": {"time": AT, "why": "aged"}},
            ],
            "droppedTotal": 5500,
        },
        suiteDefaults={"size": "8x16", "idleStop": "", "dir": 123},
        checkRun={"name": "ci", "done": 2, "all": 3, "counts": {"failed": 1}},
        flaky=[{"case": "flaky_a", "count": 2, "issue": 10}],
        tests={"files": [{"file": "a.test.sh", "runs": [{"card": "c20261209T114000-p0-10", "sec": 1.2}],
                          "failures": [{"issue": 10, "why": "boom"}],
                          "optimize": [{"issue": 300, "state": "open"}, {"issue": 301, "state": "open"}]}]},
        testActions={"limit": 5, "actions": [], "models": True, "debug": {}, "extra": "drop"},
        testMap={"a.py": ["a.test.sh"]},
        bench={"runs": []},
        drift={"ok": True},
        health={
            "time": "2026-12-09T11:59:00Z", "dayEnds": "2026-12-10T05:00:00Z",
            "loop": True, "state": "running", "runState": "run", "nowMax": 2, "newest": AT,
            "blocked": [], "waiting": [], "stuck": [], "builderCap": 3, "waitingCount": 1,
            "unpushed": [{"card": "c-u", "issue": 10, "sha": "abc", "since": AT}],
            "pushing": {"pid": 42, "tail": "long", "stale": True},
            "landingPr": {"number": 416, "url": "https://example.com/pull/416"},
            "machine": {"cap": 4, "dayUsd": 800},
            "cores": {"kept": 2, "left": 4},
            "routes": {"subscription": {"roles": ["builder", "reviewer"]}},
            "guard": {"reading": 40, "state": "ok"},
        },
        cost={
            "today": 3.75, "todayExact": 3.0, "week": 20.5, "perLanded": 4.1,
            "landedAfter": {"1": 3, "2": 2, "3": 0, "more": 0},
            "firstGo": 0.6, "firstGoCount": 3, "firstGoOf": 5, "unpricedSteps": 1,
            "todayLeftOut": 1, "weekLeftOut": 2, "perLandedLeftOut": 1,
            "todayEstimate": 1, "weekEstimate": 2, "perLandedEstimate": 1,
            "unpriced": [{"card": "c1", "issue": 10, "step": "build", "time": AT, "why": "no price", "name": "n"}],
            "cards": [{"card": "c1", "issue": 10, "title": "first", "state": "landed", "runs": 1,
                       "today": 1.5, "week": 1.5, "todayEstimate": 1, "weekEstimate": 1, "name": "n"}],
            "picks": [{"group": "small", "builder": "m-b", "n": 2}],
            "replay": {"at": AT, "differ": [{"issue": 10, "card": "c1", "why": "split"}]},
        },
        reviewerRates=[{"model": "m-r", "kept": 4, "total": 5}],
        metrics={
            "today": {"landed": 2},
            "week": {"landed": 5, "blocked": 1, "firstReviewGo": 3, "firstReviewOf": 5,
                     "firstReviewPass": 0.6, "leadSec": {"p50": 1200}},
            "prev": {"landed": 4}, "days": [{"day": LOCAL_DAY, "landed": 2}], "slots": [{"hour": 11, "used": 1}],
            "guardWindows": [{"holds": 1}],
            "rates": {"h24": {"buckets": [{"start": "2026-12-09T11:00:00Z", "runningHours": 1}],
                              "cardsPerHour": 1.5, "usdPerHour": 3.25},
                      "d7": {"runningHours": 10, "landed": 5, "usd": 20.5, "cardsPerHour": 0.5, "usdPerHour": 2.05}},
            "projection": {"limitPts24h": 8},
            "cards": [{"card": "c1", "issue": 10, "title": "first", "state": "landed", "at": AT,
                       "metrics": {"leadSec": 1000}, "name": "n"}],
            "steps": [{"card": "c1", "issue": 10, "steps": [{"step": "build", "sec": 30}], "name": "n"}],
        },
    )
    s1 = _snap(
        testSkip=False,
        landedCount=1,
        landedUsd=3.0,
        autopilot={"on": True},
        selfheals={"entries": [], "dropped": [], "droppedTotal": -1},
        cost={
            "today": 3.0, "todayExact": 2.5, "week": 9.5, "perLanded": 3.1667,
            "landedAfter": {"1": 2, "2": 1, "3": 0, "more": 0},
            "firstGo": 0.667, "firstGoCount": 2, "firstGoOf": 3, "unpricedSteps": 0,
            "todayLeftOut": 0, "weekLeftOut": 0, "perLandedLeftOut": 0,
            "todayEstimate": 0, "weekEstimate": 0, "perLandedEstimate": 0,
            "unpriced": [], "cards": [{"card": "c3", "issue": 20, "title": "other", "state": "closed", "runs": 1,
                                       "today": 3, "week": 9.5}], "picks": [],
        },
        metrics={
            "today": {"landed": 1},
            "week": {"landed": 3, "blocked": 0, "firstReviewGo": 2, "firstReviewOf": 3,
                     "firstReviewPass": 0.667, "leadSec": {"p50": 800}},
            "guardWindows": [],
            "rates": {"h24": {"buckets": [{"start": "2026-12-09T10:00:00Z", "runningHours": 1}],
                              "cardsPerHour": 0.5, "usdPerHour": 1.5},
                      "d7": {"runningHours": 5, "landed": 3, "usd": 9.5, "cardsPerHour": 0.6, "usdPerHour": 1.9}},
            "projection": {"limitPts24h": 4},
            "cards": [{"card": "c3", "issue": 20, "title": "other", "state": "closed", "at": AT,
                       "metrics": {"leadSec": 800}}],
            "steps": [],
        },
    )
    conv = {
        "host": "devbox",
        "local": False,
        "reachable": True,
        "error": None,
        "stream": {"live": True, "heardAt": AT, "since": None, "error": None},
        "records": [
            {"repo": "p0", "steered": True, "repoUrl": "https://example.com/org/p0", "readAt": AT,
             "lastPushAt": AT, "retried": [{"card": "c-bl3", "issue": 62, "held": True}], "snap": s0},
            {"repo": "p1", "steered": False, "repoUrl": "https://example.com/org/p1", "readAt": AT,
             "lastPushAt": None, "retried": [], "snap": s1},
        ],
    }
    lim = {
        "limit": {"usedPct": 40, "resetsAt": "2026-12-09T14:00:00Z",
                  "history": [{"at": "2026-12-09T11:30:00Z", "pct": 38}],
                  "today": {"spentUsd": 12.5, "complete": True}, "cost": {"week": 55.25}},
        "accounts": {
            "here": [{"name": "local", "email": "l@example.com", "usedPct": 10, "fiveHourPct": 5,
                      "resetsAt": AT, "readAt": AT, "error": None, "foreman": True}],
            "host": {"name": "devbox", "error": None, "accounts": [
                {"name": "h1", "email": "h@example.com", "usedPct": 40, "fiveHourPct": 20,
                 "resetsAt": AT, "readAt": AT, "error": None, "default": True, "listedAs": ["acct-a"]},
                {"name": "h2", "email": "h2@example.com", "usedPct": 15, "fiveHourPct": 5,
                 "resetsAt": AT, "readAt": AT, "error": None, "default": False, "listedAs": ["acct-b"]},
            ]},
        },
        "error": None,
    }
    dec = {"decisions": [{"repo": "p0", "id": "dec1", "question": "ship?"}], "error": None}
    lanes = {
        "error": None,
        "records": [
            {"repo": "p0", "fast": {"present": True, "ahead": 1, "branch": "fast-fix", "first": "Fast fix"},
             "research": {"branch": "r", "run": None}},
            {"repo": "p1", "fast": {"present": False, "ahead": 0, "branch": "", "first": ""}, "research": None},
        ],
    }
    fm = {
        "error": None,
        "foremen": [
            {"projects": ["p0"], "held": False, "waiting": ["existing wait"],
             "pluginBugs": 1, "pluginBugsFile": "/tmp/pb.md", "pluginBugsUrl": "plugin-bugs/p0.txt",
             "pluginNotes": [{"text": "n1"}]},
        ],
    }
    upd = {"checkedAt": AT, "head": "abc", "error": None, "ahead": 0, "moved": None, "install": "bbbbbbbbbbbb"}
    fnt = {"p0": "2026-12-09T11:55:00Z"}
    return conv, lim, dec, lanes, fm, upd, fnt


class SnapshotPanelsParityTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="snap-panels-test.")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        # Standalone Board copy without conveyor/pylib so dashboard_panels.sh uses the jq fallback.
        self.standalone = os.path.join(self.tmp, "standalone")
        os.makedirs(os.path.join(self.standalone, ".claude", "scripts"))
        os.makedirs(os.path.join(self.standalone, "conveyor", "lib"))
        shutil.copy2(os.path.join(SCRIPTS, "dashboard_panels.sh"), os.path.join(self.standalone, ".claude", "scripts"))
        shutil.copy2(os.path.join(SCRIPTS, "dashboard_panels_history.sh"), os.path.join(self.standalone, ".claude", "scripts"))
        shutil.copy2(os.path.join(SCRIPTS, "dashboard_needs.json"), os.path.join(self.standalone, ".claude", "scripts"))
        shutil.copy2(os.path.join(CONVEYOR, "lib", "heals.sh"), os.path.join(self.standalone, "conveyor", "lib"))
        shutil.copy2(os.path.join(CONVEYOR, "lib", "control-defaults.json"), os.path.join(self.standalone, "conveyor", "lib"))
        self.run_dir = os.path.join(self.tmp, "run")
        os.makedirs(self.run_dir)

    def _write_json_or_rm(self, path, obj):
        if os.path.islink(path) or os.path.exists(path):
            os.unlink(path)
        if obj is not None:
            with open(path, "w", encoding="utf-8") as f:
                json.dump(obj, f)

    def _write_inputs(self, conv, lim, dec=None, lanes=None, fm=None, upd=None, cupd=None, dism=None, plugin_ver=None):
        def dump(name, obj):
            p = os.path.join(self.run_dir, name)
            with open(p, "w", encoding="utf-8") as f:
                json.dump(obj, f)
            return p

        paths = {
            "conv": dump("conveyor.json", conv),
            "lim": dump("limit.json", lim),
        }
        if dec is not None:
            paths["dec"] = dump("decisions.json", dec)
        if lanes is not None:
            paths["lanes"] = dump("lanes.json", lanes)
        if fm is not None:
            paths["fm"] = dump("foremen.json", fm)
        upd_path = os.path.join(self.tmp, "update.json")
        cupd_path = os.path.join(self.tmp, "conveyor-update.json")
        dism_path = os.path.join(self.tmp, "update-dismissed.json")
        self._write_json_or_rm(upd_path, upd)
        self._write_json_or_rm(cupd_path, cupd)
        self._write_json_or_rm(dism_path, dism)
        pdir = os.path.join(self.standalone, ".claude-plugin")
        pfile = os.path.join(pdir, "plugin.json")
        if plugin_ver is not None:
            os.makedirs(pdir, exist_ok=True)
            self._write_json_or_rm(pfile, {"version": plugin_ver})
        elif os.path.exists(pfile) or os.path.islink(pfile):
            os.unlink(pfile)
        paths["upd"] = upd_path
        paths["cupd"] = cupd_path
        paths["dism"] = dism_path
        paths["board_root"] = self.standalone
        return paths

    def _run_jq_panels(self, mode, fnt="{}", inst="", idle="null", here=None):
        here = here or os.path.join(self.standalone, ".claude", "scripts")
        env = dict(os.environ)
        env.update(
            TZ="UTC",
            HERE=here,
            RUN=self.run_dir,
            OUT=self.tmp,
            NOW=str(NOW),
            IDLE_CYCLE="" if idle == "null" else str(idle),
        )
        board_expr = f'board_install() {{ printf %s {json.dumps(inst)}; }}'
        fnt_expr = f"foreman_notes() {{ printf %s '{fnt}'; }}"
        script = (
            f'set -euo pipefail; '
            f'iso() {{ date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }}; '
            f'{fnt_expr}; '
            f'. "$HERE/dashboard_panels.sh"; '
            f'{board_expr}; '
            f'panels {mode}'
        )
        p = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, f"jq panels {mode} failed: {p.stderr}")
        return p.stdout

    def _call_py_panels(self, argv):
        old_tz = os.environ.get("TZ")
        out = io.StringIO()
        err = io.StringIO()
        try:
            os.environ["TZ"] = "UTC"
            if hasattr(time, "tzset"):
                time.tzset()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = snapshot_panels.main(argv)
        finally:
            if old_tz is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = old_tz
            if hasattr(time, "tzset"):
                time.tzset()
        return rc, out.getvalue(), err.getvalue()

    def _run_py_panels(self, mode, paths, fnt="{}", inst="", idle="null"):
        if mode == "history":
            argv = ["--mode", "history", "--conv", paths["conv"], "--lim", paths["lim"], "--at", AT]
        else:
            argv = [
                "--mode", "full",
                "--conv", paths["conv"], "--lim", paths["lim"],
                "--dec", paths["dec"], "--lanes", paths["lanes"], "--fm", paths["fm"],
                "--kinds", os.path.join(SCRIPTS, "dashboard_needs.json"),
                "--ctl0", os.path.join(CONVEYOR, "lib", "control-defaults.json"),
                "--upd-file", paths["upd"],
                "--conveyor-upd-file", paths["cupd"],
                "--dismissed-file", paths["dism"],
                "--board-root", paths["board_root"],
                "--fnt", fnt, "--inst", inst,
                "--at", AT, "--idle", str(idle), "--local-day", LOCAL_DAY,
            ]
            if mode == "limit":
                argv.append("--limit")
        rc, stdout, stderr = self._call_py_panels(argv)
        self.assertEqual(rc, 0, f"py panels {mode} failed: {stderr}")
        return stdout

    def _assert_parity(self, mode, paths, fnt="{}", inst="", idle="null", here=None):
        jq_out = self._run_jq_panels(mode, fnt=fnt, inst=inst, idle=idle, here=here)
        py_out = self._run_py_panels(mode, paths, fnt=fnt, inst=inst, idle=idle)
        jq_lines = jq_out.splitlines()
        py_lines = py_out.splitlines()
        self.assertEqual(len(jq_lines), len(py_lines), f"line count mismatch for {mode}")
        for i, (jl, pl) in enumerate(zip(jq_lines, py_lines)):
            self.assertEqual(json.loads(pl), json.loads(jl), f"structural mismatch for {mode} line {i}")
            self.assertEqual(pl, jl, f"byte mismatch for {mode} line {i}")

    def test_rich_fixture_full_limit_and_history_parity(self):
        """Bug caught: Python panel assembly drifting from jq fallback across any of the 15 panels or --limit header."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        fnt_s = json.dumps(fnt)
        self._assert_parity("limit", paths, fnt=fnt_s, inst="bbbbbbbbbbbb", idle="600")
        self._assert_parity("full", paths, fnt=fnt_s, inst="aaaaaaaaaaaa", idle="null")
        self._assert_parity("history", paths)

    def test_error_and_empty_records_parity(self):
        """Bug caught: Python assembly crashing or diverging when records is null, empty, or limit is null."""
        dec = {"decisions": None, "error": "no ledger"}
        lanes = {"error": "lanes failed", "records": None}
        fm = {"error": "fm failed", "foremen": None}
        for conv, lim in [
            ({"host": "devbox", "reachable": False, "error": "host down", "records": None},
             {"limit": None, "error": "no limit"}),
            ({"host": "devbox", "local": True, "reachable": True, "error": None, "records": []},
             {"limit": None, "error": None}),
        ]:
            paths = self._write_inputs(conv, lim, dec, lanes, fm)
            self._assert_parity("limit", paths)
            self._assert_parity("history", paths)

    def test_history_ignores_missing_and_malformed_non_history_fields(self):
        """Bug caught: history mode reading non-history files or failing on malformed non-history snapshot fields."""
        conv, lim, *_ = _rich_fixture()
        conv["records"][0]["snap"].update({"belt": "bad", "needsYou": "bad", "health": "bad", "queue": "bad"})
        paths = self._write_inputs(conv, lim)
        out = json.loads(self._run_py_panels("history", paths))
        self.assertEqual(sorted(out["panels"].keys()), ["cost", "declined", "landed", "metrics"])
        self.assertEqual(len(out["panels"]["landed"]["data"]["cards"]), 3)

    def test_malformed_json_and_missing_required_file_fail(self):
        """Bug caught: silently defaulting malformed or missing required inputs instead of exiting nonzero."""
        bad = os.path.join(self.tmp, "bad.json")
        with open(bad, "w", encoding="utf-8") as f:
            f.write("{not json")
        lim = os.path.join(self.tmp, "lim.json")
        with open(lim, "w", encoding="utf-8") as f:
            f.write('{"limit":null}')
        for conv_path in (bad, os.path.join(self.tmp, "missing.json")):
            rc, _stdout, stderr = self._call_py_panels(
                ["--mode", "history", "--conv", conv_path, "--lim", lim, "--at", AT]
            )
            self.assertNotEqual(rc, 0)
            self.assertIn("panel assembly failed", stderr)

    def test_machine_pause_until_and_quiet_parity(self):
        """Bug caught: machine.pauseUntil, machine.projects[].pauseUntil, or rules.quiet missing or diverging
        between Python panels.py and jq fallback dashboard_panels.sh."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        conv["records"][0]["snap"]["health"]["machine"].update({"paused": True, "pauseUntil": "2026-12-09T14:00:00Z"})
        conv["records"][0]["snap"]["control"].update({"mode": "pause", "pauseUntil": "2026-12-09T13:30:00Z"})
        conv["records"][0]["snap"]["control"]["rules"]["quiet"] = "22:00-06:00"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        self._assert_parity("limit", paths, fnt=json.dumps(fnt), inst="bbbbbbbbbbbb", idle="600")
        out = json.loads(self._run_py_panels("limit", paths, fnt=json.dumps(fnt), inst="bbbbbbbbbbbb", idle="600").splitlines()[1])
        machine = out["panels"]["machine"]["data"]
        self.assertEqual(machine["pauseUntil"], "2026-12-09T14:00:00Z")
        self.assertEqual(machine["projects"][0]["pauseUntil"], "2026-12-09T13:30:00Z")
        self.assertEqual(machine["projects"][0]["rules"]["quiet"], "22:00-06:00")

    def test_conveyor_update_and_skipped_parity(self):
        """Bug caught: health and machine panels omitting conveyorUpdate, reading mismatched installs, or diverging
        between Python panels.py and jq fallback on skipped tags or 12-char board_install prefix matching."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        host_sha = "b" * 12 + "1" * 28
        conv["records"][0]["snap"]["health"].update({"machineCommit": host_sha, "machineVersion": "1.61.0"})
        cupd = {
            "checkedAt": AT,
            "install": "bbbbbbbbbbbb",
            "channel": "releases",
            "current": {"version": "1.61.0", "commit": host_sha, "source": "install", "machineCommit": host_sha, "defaultVersion": host_sha},
            "latest": {"version": "1.62.0", "commit": "c" * 40, "tag": "v1.62.0"},
            "policy": {"mode": "auto", "when": "window", "windowUtc": "23:00-02:00", "channel": "releases", "pin": None},
            "pin": None,
            "launcher": {"path": "$HOME/.local/bin/conveyor", "state": "user-managed", "target": None},
            "worker": None,
            "error": None,
            "autoApplied": False,
            "autoSkipReason": "outside-window",
            "backoffUntil": None,
        }
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, cupd=cupd, dism={"skipped": "v1.62.0"}, plugin_ver="1.61.0")
        self._assert_parity("limit", paths, fnt=json.dumps(fnt), inst="bbbbbbbbbbbb", idle="600")
        doc = json.loads(self._run_py_panels("limit", paths, fnt=json.dumps(fnt), inst="bbbbbbbbbbbb", idle="600").splitlines()[1])
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertEqual(cu, doc["panels"]["machine"]["data"]["conveyorUpdate"])
        self.assertEqual(cu["skipped"], "v1.62.0")
        self.assertFalse(cu["drift"])
        self.assertEqual(cu["host"], {"name": "devbox", "version": "1.61.0", "commit": host_sha})
        self.assertEqual(cu["board"], {"version": "1.61.0", "commit": host_sha})
        self.assertEqual(cu["autoSkipReason"], "outside-window")

    def test_conveyor_update_drift_and_odd_inputs_parity(self):
        """Bug caught: SSH host-vs-Board version/commit drift misreported, checkout mode losing drift, or invalid/symlink
        update-dismissed.json and wrong-install conveyor-update.json leaking stale state."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        host_sha = "a" * 40
        conv["records"][0]["snap"]["health"].update({"machineCommit": host_sha, "machineVersion": "1.60.0"})
        fnt_s = json.dumps(fnt)
        # 1. Version + commit mismatch on installed Board.
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, cupd={"install": "aaaaaaaaaaaa", "latest": None}, dism={"skipped": None}, plugin_ver="1.61.0")
        self._assert_parity("full", paths, fnt=fnt_s, inst="bbbbbbbbbbbb")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst="bbbbbbbbbbbb"))
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertEqual(cu, doc["panels"]["machine"]["data"]["conveyorUpdate"])
        self.assertNotIn("latest", cu)
        self.assertTrue(cu["drift"])
        self.assertIsNone(cu["skipped"])
        self.assertEqual(cu["host"], {"name": "devbox", "version": "1.60.0", "commit": host_sha})
        self.assertEqual(cu["board"], {"version": "1.61.0", "commit": "bbbbbbbbbbbb"})
        # 2. Matching version, differing commit -> drift True.
        conv["records"][0]["snap"]["health"]["machineVersion"] = "1.61.0"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.61.0")
        self._assert_parity("full", paths, fnt=fnt_s, inst="bbbbbbbbbbbb")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst="bbbbbbbbbbbb"))
        self.assertTrue(doc["panels"]["health"]["data"]["conveyorUpdate"]["drift"])
        # 3. Full 40-char install folder matching host commit -> board.commit is full SHA and drift is False.
        inst_root = os.path.join(self.tmp, host_sha)
        os.makedirs(os.path.join(inst_root, ".claude", "scripts"))
        os.makedirs(os.path.join(inst_root, ".claude-plugin"))
        os.makedirs(os.path.join(inst_root, "conveyor", "lib"))
        for name in ("dashboard_panels.sh", "dashboard_panels_history.sh", "dashboard_needs.json"):
            shutil.copy2(os.path.join(SCRIPTS, name), os.path.join(inst_root, ".claude", "scripts"))
        shutil.copy2(os.path.join(CONVEYOR, "lib", "heals.sh"), os.path.join(inst_root, "conveyor", "lib"))
        shutil.copy2(os.path.join(CONVEYOR, "lib", "control-defaults.json"), os.path.join(inst_root, "conveyor", "lib"))
        with open(os.path.join(inst_root, ".claude-plugin", "plugin.json"), "w", encoding="utf-8") as f:
            json.dump({"version": "1.61.0"}, f)
        paths["board_root"] = inst_root
        self._assert_parity("full", paths, fnt=fnt_s, inst=host_sha[:12], here=os.path.join(inst_root, ".claude", "scripts"))
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=host_sha[:12]))
        cu = doc["panels"]["machine"]["data"]["conveyorUpdate"]
        self.assertFalse(cu["drift"])
        self.assertEqual(cu["board"]["commit"], host_sha)
        # 4. Checkout mode (inst="") over SSH with differing host version -> drift True and board.commit None.
        conv["records"][0]["snap"]["health"]["machineVersion"] = "1.60.0"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.61.0")
        self._assert_parity("full", paths, fnt=fnt_s, inst="")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertTrue(cu["drift"])
        self.assertIsNone(cu["board"]["commit"])

    def test_conveyor_update_invalid_dismissed_and_unreachable_parity(self):
        """Bug caught: extra-key or symlink update-dismissed.json leaking a skipped tag, or unreachable host
        (records: None) crashing or emitting bogus drift in health.conveyorUpdate."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        board_sha = "b" * 40
        conv["records"][0]["snap"]["health"].update({"machineCommit": "a" * 40, "machineVersion": "1.60.0"})
        fnt_s = json.dumps(fnt)
        # Extra key and symlink update-dismissed.json are ignored as skipped: None.
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, dism={"skipped": "v9.9.9", "extra": 1}, plugin_ver="1.60.0")
        self._assert_parity("full", paths, fnt=fnt_s, inst="")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        self.assertIsNone(doc["panels"]["health"]["data"]["conveyorUpdate"]["skipped"])
        real_dism = os.path.join(self.tmp, "real-dism.json")
        with open(real_dism, "w", encoding="utf-8") as f:
            json.dump({"skipped": "v9.9.9"}, f)
        os.unlink(paths["dism"])
        os.symlink(real_dism, paths["dism"])
        self._assert_parity("full", paths, fnt=fnt_s, inst="")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        self.assertIsNone(doc["panels"]["health"]["data"]["conveyorUpdate"]["skipped"])
        # Unreachable host (records: None) emits health.conveyorUpdate with drift False and machine.data None.
        conv_down = {"host": "devbox", "local": False, "reachable": False, "error": "host down", "records": None}
        paths = self._write_inputs(conv_down, lim, dec, lanes, fm, upd, plugin_ver="1.61.0")
        self._assert_parity("full", paths, fnt=fnt_s, inst=board_sha[:12])
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=board_sha[:12]))
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertFalse(cu["drift"])
        self.assertEqual(cu["host"], {"name": "devbox", "version": None, "commit": None})
        self.assertIsNone(doc["panels"]["machine"]["data"])

    def test_issue_url_and_tracker_health_parity(self):
        """Bug caught: link($r) / _link() ignored issueUrl (including explicit null for local trackers) or dropped
        trackerType/trackerHealth from health.records between Python panels.py and jq dashboard_panels.sh."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        conv["records"][0]["snap"]["health"].update({
            "trackerType": "gitlab",
            "trackerHealth": {"type": "gitlab", "ok": True, "reached": True, "why": None, "readAt": "1"},
        })
        conv["records"][0]["snap"]["landed"][0].update({
            "issueKey": "ENG-42",
            "issueUrl": "https://gitlab.example.com/grp/proj/-/issues/42",
        })
        conv["records"][1]["snap"]["landed"] = [{
            **conv["records"][0]["snap"]["landed"][0],
            "card": "c-local",
            "issue": 9,
            "issueKey": "LOC-9",
            "issueUrl": None,
        }]
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.60.0")
        self._assert_parity("full", paths, fnt=json.dumps(fnt), inst="")
        doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))
        cards = {c["card"]: c for c in doc["panels"]["landed"]["data"]["cards"]}
        self.assertEqual(cards["c-local"]["issueKey"], "LOC-9")
        self.assertIsNone(cards["c-local"]["url"])
        gl_card = next(c for c in cards.values() if c.get("issueKey") == "ENG-42")
        self.assertEqual(gl_card["url"], "https://gitlab.example.com/grp/proj/-/issues/42")
        rec0 = doc["panels"]["health"]["data"]["records"][0]
        self.assertEqual(rec0["trackerType"], "gitlab")
        self.assertEqual(rec0["trackerHealth"]["type"], "gitlab")

    def test_retrying_and_followup_tracker_keys_and_urls_parity(self):
        """Bug caught: panels.py / dashboard_panels.sh dropped fixKey/fixUrl on retrying items and
        followupKey/followupUrl on landed cards when deriving them from belt/queue metadata."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        gl_fu = "https://gitlab.example.com/grp/proj/-/issues/105"
        gl_fix = "https://gitlab.example.com/grp/proj/-/issues/106"
        conv["records"][0]["snap"]["belt"].append({
            "card": "c-fu", "issue": 105, "issueKey": "ENG-105", "issueUrl": gl_fu,
            "title": "Follow-up", "step": "build", "landed": False,
        })
        conv["records"][0]["snap"]["belt"].append({
            "card": "c-push-fail", "issue": 104, "issueKey": "ENG-104",
            "title": "Push fail", "step": "push", "landed": True,
            "track": {"steps": [{}, {}, {}, {}, {}, {"state": "failed"}], "reason": "push error"},
        })
        conv["records"][0]["snap"]["belt"].append({
            "card": "c-fix", "issue": 106, "issueKey": "ENG-106", "issueUrl": gl_fix,
            "title": "Fix", "step": "build", "landed": False, "parent": 104,
        })
        conv["records"][0]["snap"]["landed"][0].update({
            "issueKey": "ENG-42",
            "issueUrl": "https://gitlab.example.com/grp/proj/-/issues/42",
            "followups": [105],
        })
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.60.0")
        self._assert_parity("full", paths, fnt=json.dumps(fnt), inst="")
        doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))
        retrying = next(x for x in doc["panels"]["needs"]["data"]["retrying"] if x["card"] == "c-push-fail")
        self.assertEqual((retrying["fix"], retrying["fixKey"], retrying["fixUrl"]), (106, "ENG-106", gl_fix))
        landed = next(x for x in doc["panels"]["landed"]["data"]["cards"] if x.get("issueKey") == "ENG-42")
        self.assertEqual((landed["followupKey"], landed["followupUrl"]), ("ENG-105", gl_fu))

    def test_snapshot_emitters_issue_meta_and_tracker_health(self):
        """Bug caught: snapshot/issues.py, snapshot/healthin.py, and snapshot/snapdefs.py never emitted
        issueKey, issueUrl, trackerType, or trackerHealth into snapshot records."""
        from unittest import mock

        from pylib.snapshot import healthin as snap_healthin
        from pylib.snapshot import issues as snap_issues
        from pylib.snapshot.snapdefs import Snap

        fake_f = mock.Mock()
        fake_f.github = ""
        fake_f.main = "/repo"
        fake_f.now = "1700000000"
        fake_f.clock.return_value = 1700000000.0
        fake_f.get.return_value = "linear"
        fake_f.path.return_value = "/nonexistent-control"

        fake_drv = mock.Mock()
        fake_drv.list_issues.return_value = [
            {"number": 42, "key": "ENG-42", "url": "https://linear.example.com/issue/ENG-42", "body": "", "labels": []},
        ]
        fake_drv.auth_status.return_value = {"ok": True}
        fake_drv.reach_check.return_value = {"ok": True}

        with mock.patch.object(snap_issues, "get_tracker", return_value=fake_drv), \
                mock.patch.object(snap_healthin, "get_tracker", return_value=fake_drv):
            got_issues = snap_issues.openissues(fake_f, snap_issues.FIELDS)
            tt, th = snap_healthin.trackerhealth(fake_f)

        self.assertEqual(got_issues[0]["key"], "ENG-42")
        self.assertEqual(got_issues[0]["url"], "https://linear.example.com/issue/ENG-42")
        self.assertEqual(tt, "linear")
        self.assertEqual((th["type"], th["ok"], th["reached"]), ("linear", True, True))

        s = Snap({
            "hs": {"time": AT, "trackerType": "linear", "unpushed": []},
            "control": {}, "all": [[], []], "iss": got_issues, "max": 3,
            "tt": {"tac": {}, "tid": {}}, "ow": [], "q": {}, "lim": [], "wait": 300,
        })
        self.assertEqual(s.issmeta({"issue": 42}), {
            "issueKey": "ENG-42",
            "issueUrl": "https://linear.example.com/issue/ENG-42",
        })
        self.assertEqual(s.issmeta({"issue": 99}), {"issueKey": "#99"})

        s_local = Snap({
            "hs": {"time": AT, "trackerType": "local", "unpushed": []},
            "control": {}, "all": [[], []], "iss": [{"number": 7, "key": "LOC-7", "url": None}], "max": 3,
            "tt": {"tac": {}, "tid": {}}, "ow": [], "q": {}, "lim": [], "wait": 300,
        })
        self.assertEqual(s_local.issmeta({"issue": 7}), {"issueKey": "LOC-7", "issueUrl": None})
        self.assertEqual(s_local.issmeta({"issue": 8}), {"issueKey": "#8", "issueUrl": None})

    def test_tracker_openissues_benefityes_no_edit_history(self):
        """Bug caught: snapshot/issues.py skipped benefit approval checks on non-GitHub trackers, leaving
        owner-approved issues held as nobenefit on the Board while the engine picked them."""
        from unittest import mock

        from pylib.snapshot import benefitwait as snap_bw
        from pylib.snapshot import issues as snap_issues

        fake_f = mock.Mock()
        fake_f.github = ""
        fake_f.main = "/repo"
        fake_f.now = "1700000000"
        fake_f.clock.return_value = 1700000000.0
        fake_f.get.side_effect = lambda key: "local" if key == "tracker.type" else ["owner"] if key == "owners" else None
        fake_f.path.return_value = "/nonexistent-control"

        issues_data = [
            {"number": 1, "title": "A", "body": "Benefit: Not measured", "labels": []},
            {"number": 2, "title": "B", "body": "Benefit: Not measured", "labels": []},
            {"number": 3, "title": "C", "body": "Benefit: Not measured", "labels": []},
            {"number": 4, "title": "D", "body": "Benefit: Not measured", "labels": []},
        ]
        by_num = {
            1: {"comments": [{"author": {"login": "owner"}, "body": "Benefit approved: ship it", "lastEditedAt": None}]},
            2: {"comments": [{"author": {"login": "owner"}, "body": "Benefit approved: ship it", "lastEditedAt": "2026-12-20T00:00:00Z"}]},
            3: {"comments": []},
            4: {"comments": [{"author": {"login": "other"}, "body": "Benefit approved: lgtm", "lastEditedAt": None}]},
        }
        labels_by_num = {
            1: [],
            2: [],
            3: [{"event": "labeled", "actor": {"login": "owner"}, "label": {"name": "benefit-approved"}}],
            4: [{"event": "labeled", "actor": {"login": "other"}, "label": {"name": "benefit-approved"}}],
        }
        fake_drv = mock.Mock()
        fake_drv.capabilities.return_value = {"edit_history": False}
        fake_drv.auth_status.return_value = {"ok": True, "login": "owner"}
        fake_drv.list_issues.return_value = issues_data
        fake_drv.get_issue.side_effect = lambda n: by_num[n]
        fake_drv.label_events.side_effect = lambda n: labels_by_num[n]

        with mock.patch.object(snap_issues, "get_tracker", return_value=fake_drv), \
                mock.patch.object(snap_issues, "gh", side_effect=AssertionError("gh must not be called")):
            got = snap_issues.openissues(fake_f, snap_issues.FIELDS)

        self.assertEqual([i.get("benefitYes") for i in got], [True, False, True, False])
        self.assertEqual([snap_bw.benefitwait(i) for i in got], [False, True, False, True])

    def test_trackerhealth_preserves_why_on_reach_failure(self):
        """Bug caught: healthin.trackerhealth() dropped reach_check's why/error whenever auth_status returned ok=True."""
        from unittest import mock

        from pylib.snapshot import healthin as snap_healthin

        fake_f = mock.Mock(main="/repo")
        fake_f.get.return_value = "linear"
        fake_drv = mock.Mock()
        fake_drv.auth_status.return_value = {"ok": True}
        fake_drv.reach_check.return_value = {"ok": False, "why": "API endpoint unreachable"}
        with mock.patch.object(snap_healthin, "get_tracker", return_value=fake_drv):
            tt, th = snap_healthin.trackerhealth(fake_f)
        self.assertEqual(tt, "linear")
        self.assertEqual((th["ok"], th["reached"], th["why"]), (True, False, "API endpoint unreachable"))

    def test_trackerhealth_emits_rate_limit_from_driver_and_ghlimit(self):
        """Bug caught (E8): healthin.trackerhealth() never emitted rateLimit, so Health never showed rate-limit detail."""
        import json
        import tempfile
        from unittest import mock

        from pylib.snapshot import healthin as snap_healthin

        fake_f = mock.Mock(main="/repo", github="")
        fake_f.get.return_value = "linear"
        fake_f.path.return_value = "/nonexistent-ghlimit"
        fake_drv = mock.Mock()
        fake_drv.auth_status.return_value = {"ok": True}
        fake_drv.reach_check.return_value = {"ok": True}
        fake_drv.rate_limit.return_value = {"remaining": 420, "limit": 500, "resetAt": "2027-01-01T00:00:00Z"}
        with mock.patch.object(snap_healthin, "get_tracker", return_value=fake_drv):
            _tt, th = snap_healthin.trackerhealth(fake_f)
        self.assertEqual(th["rateLimit"], {"remaining": 420, "limit": 500, "resetAt": "2027-01-01T00:00:00Z"})

        with tempfile.TemporaryDirectory() as td:
            lim = os.path.join(td, "ghlimit")
            with open(lim, "w", encoding="utf-8") as fh:
                json.dump({"until": "2099-01-01T00:00:00Z"}, fh)
            fake_f.st = td
            _tt2, th2 = snap_healthin.trackerhealth(fake_f)
        self.assertEqual(th2["rateLimit"], {"limited": True, "until": "2099-01-01T00:00:00Z"})

    def test_healthrun_emits_tracker_type_health_and_before_meta(self):
        """Bug caught: healthrun.py omitted trackerType/trackerHealth from the health record or dropped
        issueKey/issueUrl on before entries for non-GitHub trackers."""
        from unittest import mock

        from pylib.snapshot import healthin as snap_healthin
        from pylib.snapshot import healthrun as snap_healthrun

        fake_f = mock.Mock(main="/repo", cards="/nonexistent", st="/nonexistent", repo="example/ex", nowmax=3)
        fake_f.get.side_effect = lambda key: "gitlab" if key == "tracker.type" else [] if key == "labels.nonProductAreas" else None
        fake_f.o = {}
        fake_f.tun.return_value = 60
        fake_f.names.return_value = (None, "", "")
        fake_f.path.return_value = "/nonexistent-file"

        issues = [{
            "number": 12,
            "key": "GL-12",
            "url": "https://gitlab.example.com/grp/proj/-/issues/12",
            "title": "Visible change",
            "body": "## What customers or staff will see\n\nA new status badge.\n",
            "labels": [],
            "createdAt": AT,
        }]
        bf = snap_healthrun.befores(fake_f, issues, [], {})
        self.assertEqual([(b["issue"], b["issueKey"], b["issueUrl"]) for b in bf],
                         [(12, "GL-12", "https://gitlab.example.com/grp/proj/-/issues/12")])

        fake_th = {"type": "gitlab", "ok": True, "reached": True, "why": None, "readAt": "123"}
        quiet = {k: mock.Mock(return_value=None) for k in ("blocknow", "pushing", "pushlast", "mhost", "guardhold", "capnow")}
        with mock.patch.multiple(snap_healthin, loopruns=mock.Mock(return_value=False),
                                 machinedaywhy=mock.Mock(return_value=None),
                                 trackerhealth=mock.Mock(return_value=("gitlab", fake_th)),
                                 machineinfo=mock.Mock(return_value=(None, None)),
                                 machinerefuses=mock.Mock(return_value=False),
                                 **quiet), \
                mock.patch.multiple(snap_healthrun.procs, snaphook=mock.Mock(), dfk=mock.Mock(return_value=None)), \
                mock.patch.multiple(snap_healthrun.hostcli, inforce=mock.Mock(return_value={"models": {}, "efforts": {}}),
                                    homes=mock.Mock(return_value=[]), routesnow=mock.Mock(return_value={})), \
                mock.patch.object(snap_healthrun, "timesadd", side_effect=lambda _f, d: d):
            m = snap_healthrun.Machine(fake_f, {}, None, lambda: None, NOW)
            k = mock.Mock(redpush=[], cards="", unknown=None)
            v = {"m": m, "now": NOW, "files": {"live": {}, "proof": {}, "testout": {}}, "gone": [],
                 "st": {"engine": None, "cards": {}}, "ahead": [], "carry": [], "own": {}, "guard": None,
                 "pool": None, "host": None, "cyc": [], "bf": bf, "pl": None, "lp": None, "lm": None}
            out = snap_healthrun.body(fake_f, k, {}, [], [], v)
        self.assertEqual(out["trackerType"], "gitlab")
        self.assertEqual(out["trackerHealth"], fake_th)
        self.assertEqual(out["before"], bf)

    def test_benefit_edit_history_false_ignores_body_edits(self):
        """Bug caught: benefit.benefityes(..., edit_history=False) still fell through to bytext() and accepted
        body-only approvals when a tracker had no edit history."""
        from pylib.snapshot import benefit as snap_benefit

        body_approval = "Benefit: Not measured\nBenefit approved: owner ok"
        iss = [{"number": 10, "body": "Benefit: Not measured"}]
        r = {
            "data": {
                "viewer": {"login": "owner"},
                "repository": {
                    "owner": {"login": "owner"},
                    "i10": {
                        "number": 10,
                        "body": body_approval,
                        "author": {"login": "owner"},
                        "userContentEdits": {"totalCount": 0, "nodes": []},
                        "comments": {"nodes": []},
                        "timelineItems": {"nodes": []},
                    },
                },
            },
        }
        self.assertEqual(snap_benefit.benefityes(iss, r, ["owner"], edit_history=True)[0]["benefitYes"], True)
        self.assertEqual(snap_benefit.benefityes(iss, r, ["owner"], edit_history=False)[0]["benefitYes"], False)


    def test_board_issues_now_and_stream_live_parity(self):
        """Bug caught: panels.py and dashboard_panels.sh diverging on board.streamLive / board.issuesNow or leaking
        issuesNow when a record is stale or the payload is malformed."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        line = {
            "at": "2026-12-09T12:01:00Z",
            "issues": [{"issue": 99, "title": "Just filed", "priority": "P1", "areas": ["area:ui"], "held": True, "now": False}],
        }
        conv["records"][0]["live"] = True
        conv["records"][0]["issuesNow"] = line
        conv["records"][1]["live"] = False
        conv["records"][1]["issuesNow"] = line
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.60.0")
        self._assert_parity("full", paths, fnt=json.dumps(fnt), inst="")
        py_out = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))
        self.assertTrue(py_out["panels"]["board"]["data"]["streamLive"])
        self.assertEqual(py_out["panels"]["board"]["data"]["issuesNow"], line)
        self.assertFalse(py_out["panels"]["board"]["data"]["others"]["p1"]["streamLive"])
        self.assertIsNone(py_out["panels"]["board"]["data"]["others"]["p1"]["issuesNow"])
        # Malformed issuesNow is dropped identically on both paths.
        conv["records"][0]["issuesNow"] = {"at": 123, "issues": []}
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.60.0")
        self._assert_parity("full", paths, fnt=json.dumps(fnt), inst="")
        self.assertIsNone(json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))["panels"]["board"]["data"]["issuesNow"])


if __name__ == "__main__":
    unittest.main()
