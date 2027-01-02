# SPDX-License-Identifier: Apache-2.0
"""Shared snapshot panel fixture extracted from test_snapshot_panels.py to keep the test file under 1000 lines."""
import contextlib
import io
import json
import os
import shutil
import socket
import tempfile
import time
import unittest
import unittest.mock

from pylib.snapshot import panels as snapshot_panels

_HERE = os.path.dirname(os.path.abspath(__file__))
_CONVEYOR = os.path.dirname(os.path.dirname(_HERE))
_ROOT = os.path.dirname(_CONVEYOR)
_SCRIPTS = os.path.join(_ROOT, ".claude", "scripts")

NOW = 1796817600  # 2026-12-09T12:00:00Z
AT = "2026-12-09T12:00:00Z"
LOCAL_DAY = "2026-12-09"


class PanelsHarnessTestCase(unittest.TestCase):
    """Shared unittest harness for writing panel inputs and invoking pylib.snapshot.panels.main."""

    def setUp(self):
        hostname = unittest.mock.patch.object(socket, "gethostname", return_value="board-01")
        hostname.start()
        self.addCleanup(hostname.stop)
        self.tmp = tempfile.mkdtemp(prefix="snap-panels-test.")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.run_dir = os.path.join(self.tmp, "run")
        os.makedirs(self.run_dir)

    def _write_json_or_rm(self, path, obj):
        if os.path.islink(path) or os.path.exists(path):
            os.unlink(path)
        if obj is not None:
            with open(path, "w", encoding="utf-8") as f:
                json.dump(obj, f)

    def _write_inputs(self, conv, lim, dec=None, lanes=None, fm=None, upd=None, cupd=None, dism=None, cli_versions=None, plugin_ver=None):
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
        cv_path = os.path.join(self.tmp, "cli-versions.json")
        self._write_json_or_rm(upd_path, upd)
        self._write_json_or_rm(cupd_path, cupd)
        self._write_json_or_rm(dism_path, dism)
        if os.path.isdir(cv_path) and not os.path.islink(cv_path):
            shutil.rmtree(cv_path)
        self._write_json_or_rm(cv_path, cli_versions)
        pdir = os.path.join(self.tmp, ".claude-plugin")
        pfile = os.path.join(pdir, "plugin.json")
        if plugin_ver is not None:
            os.makedirs(pdir, exist_ok=True)
            self._write_json_or_rm(pfile, {"version": plugin_ver})
        elif os.path.exists(pfile) or os.path.islink(pfile):
            os.unlink(pfile)
        paths["upd"] = upd_path
        paths["cupd"] = cupd_path
        paths["dism"] = dism_path
        paths["cli_versions"] = cv_path
        paths["board_root"] = self.tmp
        return paths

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
                "--kinds", os.path.join(_SCRIPTS, "dashboard_needs.json"),
                "--ctl0", os.path.join(_CONVEYOR, "lib", "control-defaults.json"),
                "--upd-file", paths["upd"],
                "--conveyor-upd-file", paths["cupd"],
                "--dismissed-file", paths["dism"],
                "--cli-versions-file", paths["cli_versions"],
                "--board-root", paths["board_root"],
                "--fnt", fnt, "--inst", inst,
                "--at", AT, "--idle", str(idle), "--local-day", LOCAL_DAY,
            ]
            if mode == "limit":
                argv.append("--limit")
        rc, stdout, stderr = self._call_py_panels(argv)
        self.assertEqual(rc, 0, f"py panels {mode} failed: {stderr}")
        return stdout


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
            "fallbacks": {"open": [{"pairId": "a"}], "openTotal": 201},
            "guards": {"filed": [{"pairId": "b"}]},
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
            "droppedByReason": {"fixed": 5499, "harm": 1},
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
            "postCheckError": "post-check worker stopped",
            "queueError": "Last queue read at 2026-11-10T11:50:00Z. HTTP 503",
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
            "limitReadings24h": [[NOW - 3600, "", 32], [NOW - 600, "", 40]],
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
            "limitReadings24h": [[NOW - 7200, "", 28], [NOW - 3600, "", 32]],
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
                  "today": {"spentUsd": 0, "requests": 0, "complete": False},
                  "machineToday": {"spentUsd": 12.5, "requests": 7, "complete": True},
                  "cost": {"week": 55.25, "unpricedRequests": 2}},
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
