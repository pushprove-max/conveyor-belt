# SPDX-License-Identifier: Apache-2.0
"""Contract tests for pylib.snapshot.panels."""
import contextlib
import io
import json
import os
import shutil
import socket
import sys
import tempfile
import time
import unittest
import unittest.mock

HERE = os.path.dirname(os.path.abspath(__file__))
CONVEYOR = os.path.dirname(os.path.dirname(HERE))
ROOT = os.path.dirname(CONVEYOR)
SCRIPTS = os.path.join(ROOT, ".claude", "scripts")
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

from pylib.snapshot import heals as snapshot_heals
from pylib.snapshot import panels as snapshot_panels
from pylib.tests.snap_panels_fix import AT, LOCAL_DAY, NOW, _snap
from pylib.tests.snap_panels_fix import _rich_fixture as _base_rich_fixture


def _rich_fixture():
    fixture = _base_rich_fixture()
    conv = fixture[0]
    conv["records"][0]["snap"]["selfheals"]["deadcode"] = {"open": [{"pairId": "c"}]}
    conv["records"][0]["snap"]["selfheals"]["contracts"] = {"open": [{"pairId": "d"}]}
    conv["records"][0]["snap"]["selfheals"]["security"] = {"open": [{"pairId": "e"}], "repoVisibility": "public"}
    conv["records"][0]["snap"]["selfheals"]["leaks"] = {"open": [{"pairId": "f"}]}
    conv["records"][0]["snap"]["selfheals"]["concurrency"] = {"open": [{"pairId": "g"}], "run": {"id": "0123456789ab", "state": "done"}}
    conv["records"][0]["snap"]["selfheals"]["perf"] = {"open": [{"pairId": "h"}], "resourceCounts": {"CPU": 1}}
    return fixture


class SnapshotPanelsTest(unittest.TestCase):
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
                "--kinds", os.path.join(SCRIPTS, "dashboard_needs.json"),
                "--ctl0", os.path.join(CONVEYOR, "lib", "control-defaults.json"),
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

    def test_old_cost_notices_do_not_reappear_in_needs_or_cost(self):
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        conv["records"][0]["snap"]["cost"]["alerts"] = [
            {"card": f"c{i}", "title": "old cost notice"} for i in range(7)
        ]
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        panels = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))["panels"]
        self.assertNotIn("old cost notice", json.dumps(panels["needs"]["data"]["entries"]))
        cost = panels["cost"]["data"]
        self.assertEqual(set(cost), {"cards", "cardsError", "sessions", "sessionsError"})
        self.assertEqual({r["card"]: (r["todayUsd"], r["weekUsd"]) for r in cost["cards"]["perCard"]},
                         {"c1": (1.5, 1.5), "c3": (3, 9.5)})

    def test_push_request_reaches_another_browser_only_for_the_requested_fix(self):
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        fm["foremen"][0]["delivery"] = {"pushRequests": [{"repo": "p0", "card": "fix", "since": AT}]}
        for record in conv["records"]:
            record["snap"]["needsYou"]["blocked"] = [{"card": "fix", "issue": 0, "push": True}]
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        panels = json.loads(self._run_py_panels("full", paths))["panels"]
        rows = panels["needs"]["data"]["cards"]["blocked"]
        self.assertEqual([(r["repo"], r.get("pushAskedAt")) for r in rows if r.get("push")], [("p0", AT), ("p1", None)])
        # An expired Foreman note must not bring a consumed request back.
        answered = json.loads(self._run_py_panels("full", paths, fnt=json.dumps({"push/p0": AT})))["panels"]
        self.assertFalse(any(r.get("pushAskedAt") for r in answered["needs"]["data"]["cards"]["blocked"]))
        # A bare null cannot tell a tab which local request the expired note answered.
        self.assertEqual([r.get("pushAnsweredAt") for r in answered["needs"]["data"]["cards"]["blocked"]
                          if r.get("push") and r["repo"] == "p0"], [AT])

    def test_a_push_that_runs_has_its_own_needs_you_row(self):
        # Bug it catches: Needs You had no row, so no Push anyway, while a push ran; or its row read as a push that failed.
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        runs, gone = (r["snap"]["health"] for r in conv["records"][:2])
        landed = [{"card": "c1", "issue": 1}, {"card": "c2", "issue": 2}]
        push = {"job": "7.1", "started": AT, "stage": "hook", "by": "loop", "files": None, "stale": False, "tail": ["x"]}
        runs.update(pushing=push, unpushed=landed)
        gone.update(pushing={**push, "stale": True}, unpushed=landed)
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        cards = json.loads(self._run_py_panels("full", paths))["panels"]["needs"]["data"]["cards"]
        self.assertEqual([{k: r[k] for k in ("repo", "card", "since", "landed", "pushing")} for r in cards["pushRuns"]],
                         [{"repo": "p0", "card": "push 7.1", "since": AT, "landed": 2, "pushing": {"stage": "hook", "by": "loop", "files": None}}])
        self.assertNotIn("push 7.1", [r["card"] for r in cards["blocked"]])

    def test_the_suite_of_push_landed_has_the_row_of_its_push(self):
        # Bug it catches: while the full suite of Push landed ran, and after it failed, reached its time limit or ended in
        # an error, Needs You had no row, so no Push anyway; or Run full test suite, which pushes nothing, got one.
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        landed = [{"card": "c1", "issue": 1, "sha": "abc", "since": AT}]
        runs = {"how": "push", "since": AT, "sha": "abc", "counts": {"files": {"failed": ["a.test.sh"]}}}
        red = {"kind": "run", "push": True, "state": "failed", "sha": "abc", "started": AT, "time": AT, "cases": [{"case": "a.test.sh"}]}
        for r in conv["records"]:
            r["snap"]["health"].update(pushing=None, pushLast=None, pushError=None, unpushed=landed)
            r["snap"]["needsYou"]["blocked"] = []
        got = []
        for running, last in ((runs, None), ({**runs, "how": "run"}, None), (None, {**red, "push": False}),
                              (None, {**red, "pushed": {"ok": True}}), # it pushed: only skipped files failed in it
                              *((None, {**red, "state": s}) for s in ("failed", "cut", "error"))):
            for r in conv["records"]:
                r["snap"]["fullTest"] = None
            conv["records"][0]["snap"]["fullTest"] = {"command": True, "running": running, "last": last}
            paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
            rows = json.loads(self._run_py_panels("full", paths))["panels"]["needs"]["data"]["cards"]["pushRuns"]
            got.append([(r["repo"], r["since"], r["unpushed"], r["fullTest"]) for r in rows])
        waits = [{"sha": "abc", "since": AT}]
        self.assertEqual(got, [
            [("p0", AT, waits, {"command": True, "running": {"how": "push", "counts": runs["counts"]}, "last": None})], [], [], [],
            *([("p0", AT, waits, {"command": True, "running": None, "last": {**red, "state": s}})] for s in ("failed", "cut", "error"))])

    def test_a_failed_push_that_asks_nothing_of_the_owner_has_a_needs_you_row(self):
        # Bug it catches: while the fix card of a failed push was queued or building, or after a first failure of git or
        # the network, Needs You had no row, so no Push anyway, though landed commits waited; or it had two.
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        landed = [{"card": "c1", "issue": 1}]
        last = {"ok": False, "started": True, "sha": "abc", "check": "a.test.sh", "time": AT, "log": "x"}
        error = {"sha": "abc", "kind": "check", "check": "a.test.sh", "failedChecks": ["a.test.sh"], "time": AT, "reason": "x",
                 "fix": {"card": "c9", "state": "building", "needsYou": False}}
        for r in conv["records"]:
            r["snap"]["health"].update(pushing=None, pushLast=None, pushError=None, unpushed=[])
        for r in conv["records"][:2]:
            r["snap"]["health"].update(pushLast=last, pushError=error, unpushed=landed)
        for r, rows in zip(conv["records"][:2], ([], [{"card": "push", "issue": 0, "push": True}])):
            r["snap"]["needsYou"]["blocked"] = rows
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        cards = json.loads(self._run_py_panels("full", paths))["panels"]["needs"]["data"]["cards"]
        self.assertEqual([{k: r.get(k) for k in ("repo", "landed", "pushing", "last", "error")} for r in cards["pushRuns"]],
                         [{"repo": "p0", "landed": 1, "pushing": None,
                           "last": {"ok": False, "started": True, "sha": "abc", "check": "a.test.sh", "stopped": None},
                           "error": {"sha": "abc", "kind": "check", "check": "a.test.sh", "failedChecks": ["a.test.sh"]}}])

    def test_compact_board_does_not_drop_the_push_step_before_pulse_loads_landed(self):
        steps = [{}, {}, {}, {}, {}, {"state": "now"}]
        snap = _snap(landed=[{"card": "c1", "step": "landed", "pushed": False, "track": {"steps": steps}}])
        row = snapshot_panels._board_of({"repo": "one", "snap": snap}, None)["landed"][0]
        self.assertIs(row["pushed"], False)
        self.assertEqual(row["track"]["steps"][5]["state"], "now")

    def test_push_panels_do_not_drop_merge_status_or_card_count(self):
        snap = _snap(packLandAs="pr", packPrMerge="idle")
        record = {"repo": "one", "snap": snap}
        for key, value in (("landingPr", {"number": 42, "cards": 2, "url": "https://example.com/pull/42"}),
                           ("landingMerged", {"number": 42, "merged": AT})):
            snap["health"] = {key: value}
            belt = snapshot_panels._panel_belt([record], None, [], [], [])["data"]
            for row in (snapshot_panels._board_of(record, None), belt["pushes"][0]):
                self.assertEqual(row[key], value)
                self.assertEqual((row["packLandAs"], row["packPrMerge"]), ("pr", "idle"))
        # Bug caught (self-heals h5da238a50113): board dropped health.ahead when pushing was None, forcing the
        # Waiting for a push tile to read stale pushLast.ahead.
        snap["health"] = {"ahead": 3, "pushing": None, "pushLast": {"ok": True, "ahead": 0}}
        board = snapshot_panels._board_of(record, None)
        self.assertEqual(board["ahead"], 3)

    def test_belt_keeps_push_progress_and_only_its_own_landing_details(self):
        """A commit reference alone lost the title, cost and batch state on Live Floor."""
        snap = _snap(landed=[{"card": "c1", "title": "First", "usd": 2}, {"card": "c2"}])
        snap["health"].update(unpushed=[{"card": "c1"}], pushing={"files": {"done": ["a"]}})
        records = [{"repo": "one", "snap": snap}]
        data = snapshot_panels._panel_belt(records, None, [], snapshot_panels._landed_cards(records), [])["data"]
        push, = data["pushes"]
        self.assertEqual([(c["title"], c["usd"]) for c in push["landed"]], [("First", 2)])
        self.assertEqual(push["pushing"]["files"]["done"], ["a"])

    def test_rich_fixture_full_limit_and_history(self):
        """Bug caught: limit and history output losing fields from the full panel build."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        # Both projections used to drop a split part's title when no landed row supplied it.
        snap = conv["records"][0]["snap"]
        # Old usage looked current in Pulse, Board and Rules when the summaries lost the reading's time or state.
        old = "2026-12-09T11:00:00Z"
        lim["limit"].update(readAt=old, reading="stale")
        snap["health"]["guard"].update(readAt=old, state="backoff")
        conv["records"][1]["snap"]["limits"] = [{"pct": 10, "readAt": AT}, {"pct": 55, "readAt": old}]
        part = snap["health"]["unpushed"][0]
        # Dropping the outside breakdown here made it invisible to the Cost panel.
        lim["limit"]["outside"] = {"Foreman": {"tokens": 131, "usd": 0.5}}
        # Remote plans and self-heals vanished when the Board looked for ledgers in its own checkout.
        from pylib.tests import asmfix
        asmfix.putback(self)
        with tempfile.TemporaryDirectory() as host:
            st, args = asmfix.fixture(host)
            step = {"cli": "claude", "usage": {"input": 7, "write": 3, "write1h": 2, "read": 900, "output": 5}}
            entry = {"time": "2026-11-10T11:00:00Z", "step": step, "usd": 0.25}
            asmfix.write(os.path.join(st, "plans/spend.jsonl"), json.dumps(entry) + "\n"
                         + json.dumps(dict(entry, time="2026-11-09T11:00:00Z")) + "\n")
            asmfix.write(os.path.join(st, "heals-spend.jsonl"), json.dumps(dict(entry, usd=0.5)) + "\n")
            asmfix.write(os.path.join(st, "research-spend.jsonl"), json.dumps(dict(entry, usd=1)) + "\n")
            asmfix.write(os.path.join(st, "bench-spend.jsonl"), json.dumps(dict(entry, usd=None)) + "\n")
            asmfix.write(os.path.join(st, "testactions-spend.jsonl"), json.dumps(dict(entry, usd=0.75)) + "\n")
            rc, out, err = asmfix.run_in(st, args)
            self.assertEqual(rc, 0, err)
            snap["cost"]["outside"] = json.loads(out)["cost"]["outside"]
        snap["cost"]["todayTokens"] = 49
        # A live feed hid the old snapshot. Date it on the Board clock, even when the build host clock differs.
        snap.update(snapshotAt="2026-12-09T11:50:00Z", snapshotEvery=300, summaryBuilding=True)
        part.update(issue=0, name="Split part of #1", title="Update the Board")
        snap["pushLandings"] = {part["card"]: {"title": "", "usd": 2}}
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        fnt_s = json.dumps(fnt)
        header, limited = self._run_py_panels("limit", paths, fnt=fnt_s, inst="bbbbbbbbbbbb", idle="600").splitlines()
        self.assertEqual(json.loads(header)["limit"], {"usedPct": 40, "resetsAt": lim["limit"]["resetsAt"],
                                                       "readAt": old, "reading": "stale"})
        for name in ("board", "rules"):
            data = json.loads(limited)["panels"][name]["data"]
            self.assertEqual(data["limit"], {"pct": 40, "from": "loop", "readAt": old, "state": "backoff"})
            self.assertEqual(data["others"]["p1"]["limit"], {"pct": 55, "from": "loop", "readAt": old, "state": None})
        # Matching nulls hid a missing projection in limit.json.
        projection = json.loads(header)["projection"]
        self.assertEqual(projection, {"ptsPerHour": 6, "projectedPct": 52, "hoursToReset": 2})
        self.assertEqual(projection, json.loads(limited)["panels"]["metrics"]["data"]["limitProjection"])
        # Cost lost the local source and Projects lost the CLI for models without a known prefix.
        full = self._run_py_panels("full", paths, fnt=fnt_s, inst="aaaaaaaaaaaa", idle="null")
        panels = json.loads(full)["panels"]
        self.assertEqual(panels["machine"]["data"]["projects"][0]["models"]["reviewer"]["cli"], "claude")
        self.assertEqual(panels["cost"]["data"]["sessions"]["machine"], "board-01")
        self.assertEqual(panels["cost"]["data"]["sessions"]["todayRequests"], 7)
        self.assertEqual(panels["cost"]["data"]["sessions"]["todayUsd"], 12.5)
        self.assertTrue(panels["cost"]["data"]["sessions"]["todayComplete"])
        self.assertEqual(panels["belt"]["data"]["snapshots"][0],
                         {"repo": "p0", "at": AT, "every": 300, "building": True, "failed": False, "down": False})
        cost = panels["cost"]["data"]
        self.assertEqual(cost["sessions"]["outside"], lim["limit"]["outside"])
        # Dropping the unpriced requests made a partial week look complete.
        self.assertEqual(cost["sessions"]["unpricedRequests"], 2)
        host_cost, missing = cost["sessions"]["buildCosts"]
        self.assertIsNone(missing)
        self.assertEqual({k: (v["tokens"], v["usd"]) for k, v in host_cost.items()},
                         {"Plans": (17, 0.25), "Self-heals": (17, 0.5),
                          "Research reviews": (17, 1), "Compare readings": (17, None),
                          "Test actions": (17, 0.75)})
        self.assertEqual(cost["cards"]["byRepo"][conv["records"][0]["repo"]]["todayTokens"], 49)
        # A cycle read has no record.live. It must not hide a gone push behind a connection error.
        self.assertFalse(panels["board"]["data"]["unreachable"])
        self.assertFalse(panels["belt"]["data"]["pushes"][0]["unreachable"])
        self.assertEqual(panels["board"]["data"]["unpushed"][0]["title"], "Update the Board")
        self.assertEqual(panels["belt"]["data"]["pushes"][0]["unpushed"][0]["title"], "Update the Board")
        history = json.loads(self._run_py_panels("history", paths))
        # History must carry full reason counts even when the panel has only a few rows.
        self.assertEqual(history["panels"]["declined"]["data"]["heals"][0]["droppedByReason"], {"fixed": 5499, "harm": 1})
        self.assertEqual(history["panels"], {k: panels[k] for k in ("metrics", "cost", "declined")})

    def test_error_and_empty_records(self):
        """Bug caught: Python assembly crashing when records is null, empty, or limit is null."""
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
            header, full = self._run_py_panels("limit", paths).splitlines()
            self.assertIsNone(json.loads(header)["limit"])
            history = json.loads(self._run_py_panels("history", paths))
            panels = json.loads(full)["panels"]
            self.assertEqual(history["panels"], {k: panels[k] for k in ("metrics", "cost", "declined")})

    def test_history_ignores_missing_and_malformed_non_history_fields(self):
        """Bug caught: history mode reading non-history files or failing on malformed non-history snapshot fields."""
        conv, lim, *_ = _rich_fixture()
        conv["records"][0]["snap"].update({"belt": "bad", "needsYou": "bad", "health": "bad", "queue": "bad"})
        paths = self._write_inputs(conv, lim)
        out = json.loads(self._run_py_panels("history", paths))
        self.assertEqual(sorted(out["panels"].keys()), ["cost", "declined", "metrics"])
        # Catch history losing audit findings or inventing them for older snapshots.
        rows = out["panels"]["declined"]["data"]["heals"]
        for key in ("fallbacks", "guards", "deadcode", "contracts", "security", "leaks", "concurrency", "perf"):
            self.assertEqual(rows[0][key], conv["records"][0]["snap"]["selfheals"][key])
            self.assertIsNone(rows[1][key])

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

    def test_machine_pause_until_and_quiet(self):
        """Bug caught: machine.pauseUntil, machine.projects[].pauseUntil, or rules.quiet missing."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        conv["records"][0]["snap"]["health"]["machine"].update({"paused": True, "pauseUntil": "2026-12-09T14:00:00Z"})
        conv["records"][0]["snap"]["control"].update({"mode": "pause", "pauseUntil": "2026-12-09T13:30:00Z"})
        conv["records"][0]["snap"]["control"]["rules"]["quiet"] = "22:00-06:00"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        out = json.loads(self._run_py_panels("limit", paths, fnt=json.dumps(fnt), inst="bbbbbbbbbbbb", idle="600").splitlines()[1])
        machine = out["panels"]["machine"]["data"]
        self.assertEqual(machine["pauseUntil"], "2026-12-09T14:00:00Z")
        self.assertEqual(machine["projects"][0]["pauseUntil"], "2026-12-09T13:30:00Z")
        self.assertEqual(machine["projects"][0]["rules"]["quiet"], "22:00-06:00")

    def test_conveyor_update_and_skipped(self):
        """Bug caught: health and machine panels omitting conveyorUpdate, reading mismatched installs,
        or losing skipped tags or 12-char board_install prefix matching."""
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
        doc = json.loads(self._run_py_panels("limit", paths, fnt=json.dumps(fnt), inst="bbbbbbbbbbbb", idle="600").splitlines()[1])
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertEqual(cu, doc["panels"]["machine"]["data"]["conveyorUpdate"])
        self.assertEqual(cu["skipped"], "v1.62.0")
        self.assertFalse(cu["drift"])
        self.assertEqual(cu["host"], {"name": "devbox", "version": "1.61.0", "commit": host_sha})
        self.assertEqual(cu["board"], {"version": "1.61.0", "commit": host_sha})
        self.assertEqual(cu["autoSkipReason"], "outside-window")
        self.assertNotIn("launcherFromHost", cu)

    def test_checkout_lost_host_policy_and_check(self):
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        update = {"policy": {"mode": "auto", "channel": "main", "when": "idle"}, "channel": "main",
                  "checkedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - 600)),
                  "latest": {"version": "acb7ad0", "commit": "a" * 40, "publishedAt": None, "url": None, "notes": None},
                  "defaultVersion": "a" * 40, "error": None}
        conv["records"][0]["snap"]["health"]["machineUpdate"] = update
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        cu = json.loads(self._run_py_panels("full", paths))["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertEqual({key: cu[key] for key in update}, update)
        self.assertNotIn("launcher", cu)
        self.assertNotIn("launcherFromHost", cu)
        launcher = {"path": "~/.local/bin/conveyor", "state": "absent", "target": None}
        conv["records"][0]["snap"]["health"]["machineUpdate"] = {**update, "launcher": launcher}
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        cu = json.loads(self._run_py_panels("full", paths))["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertEqual(cu["launcher"], launcher)
        self.assertTrue(cu["launcherFromHost"])
        conv["records"][0]["snap"]["health"]["machineUpdate"] = {**update, "launcher": None}
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        cu = json.loads(self._run_py_panels("full", paths))["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertNotIn("launcher", cu)
        self.assertNotIn("launcherFromHost", cu)

    def test_conveyor_update_drift_and_odd_inputs(self):
        """Bug caught: SSH host-vs-Board version/commit drift misreported, checkout mode losing drift, or invalid/symlink
        update-dismissed.json and wrong-install conveyor-update.json leaking stale state."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        host_sha = "a" * 40
        conv["records"][0]["snap"]["health"].update({"machineCommit": host_sha, "machineVersion": "1.60.0"})
        fnt_s = json.dumps(fnt)
        # 1. Version + commit mismatch on installed Board.
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, cupd={"install": "aaaaaaaaaaaa", "latest": None}, dism={"skipped": None}, plugin_ver="1.61.0")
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
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst="bbbbbbbbbbbb"))
        self.assertTrue(doc["panels"]["health"]["data"]["conveyorUpdate"]["drift"])
        # 3. Full 40-char install folder matching host commit -> board.commit is full SHA and drift is False.
        inst_root = os.path.join(self.tmp, host_sha)
        os.makedirs(os.path.join(inst_root, ".claude-plugin"))
        with open(os.path.join(inst_root, ".claude-plugin", "plugin.json"), "w", encoding="utf-8") as f:
            json.dump({"version": "1.61.0"}, f)
        paths["board_root"] = inst_root
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=host_sha[:12]))
        cu = doc["panels"]["machine"]["data"]["conveyorUpdate"]
        self.assertFalse(cu["drift"])
        self.assertEqual(cu["board"]["commit"], host_sha)
        # 4. Checkout mode (inst="") over SSH with differing host version -> drift True and board.commit None.
        conv["records"][0]["snap"]["health"]["machineVersion"] = "1.60.0"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.61.0")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertTrue(cu["drift"])
        self.assertIsNone(cu["board"]["commit"])

    def test_conveyor_update_invalid_dismissed_and_unreachable(self):
        """Bug caught: extra-key or symlink update-dismissed.json leaking a skipped tag, or unreachable host
        (records: None) crashing or emitting bogus drift in health.conveyorUpdate."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        board_sha = "b" * 40
        conv["records"][0]["snap"]["health"].update({"machineCommit": "a" * 40, "machineVersion": "1.60.0"})
        fnt_s = json.dumps(fnt)
        # Extra key and symlink update-dismissed.json are ignored as skipped: None.
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, dism={"skipped": "v9.9.9", "extra": 1}, plugin_ver="1.60.0")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        self.assertIsNone(doc["panels"]["health"]["data"]["conveyorUpdate"]["skipped"])
        real_dism = os.path.join(self.tmp, "real-dism.json")
        with open(real_dism, "w", encoding="utf-8") as f:
            json.dump({"skipped": "v9.9.9"}, f)
        os.unlink(paths["dism"])
        os.symlink(real_dism, paths["dism"])
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        self.assertIsNone(doc["panels"]["health"]["data"]["conveyorUpdate"]["skipped"])
        # Unreachable host (records: None) emits health.conveyorUpdate with drift False and machine.data None.
        conv_down = {"host": "devbox", "local": False, "reachable": False, "error": "host down", "records": None}
        paths = self._write_inputs(conv_down, lim, dec, lanes, fm, upd, plugin_ver="1.61.0")
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=board_sha[:12]))
        cu = doc["panels"]["health"]["data"]["conveyorUpdate"]
        self.assertFalse(cu["drift"])
        self.assertEqual(cu["host"], {"name": "devbox", "version": None, "commit": None})
        self.assertIsNone(doc["panels"]["machine"]["data"])

    def test_health_does_not_turn_an_unreadable_push_into_a_live_one(self):
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        unknown = {"unknown": "Cannot read push records"}
        conv["records"][0]["snap"]["health"].update(pushing=unknown, unpushed=None)
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        data = self._run_py_panels("full", paths)
        self.assertEqual(json.loads(data)["panels"]["health"]["data"]["records"][0]["pushing"], unknown)

    def test_health_dropped_restart_reason(self):
        conv, lim, dec, lanes, fm, upd, _ = _rich_fixture()
        conv["records"][0]["snap"]["health"]["restartWait"] = "the issue check"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        records = json.loads(self._run_py_panels("full", paths))["panels"]["health"]["data"]["records"]
        self.assertEqual(records[0]["restartWait"], "the issue check")
        self.assertNotIn("restartWait", records[1])

    def test_issue_url_and_tracker_health(self):
        """Bug caught: _link() ignored issueUrl (including explicit null for local trackers) or dropped
        trackerType/trackerHealth from health.records."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        conv["records"][0]["snap"]["health"].update({
            "dispatch": {"start": 0.125, "push": 0},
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
        doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))
        cards = {c["card"]: c for c in doc["panels"]["landed"]["data"]["cards"]}
        self.assertEqual(cards["c-local"]["issueKey"], "LOC-9")
        self.assertIsNone(cards["c-local"]["url"])
        gl_card = next(c for c in cards.values() if c.get("issueKey") == "ENG-42")
        self.assertEqual(gl_card["url"], "https://gitlab.example.com/grp/proj/-/issues/42")
        rec0 = doc["panels"]["health"]["data"]["records"][0]
        # The Health panel lost the latest dispatch waits, including an immediate push.
        self.assertEqual(rec0["dispatch"], {"start": 0.125, "push": 0})
        self.assertEqual(rec0["trackerType"], "gitlab")
        self.assertEqual(rec0["trackerHealth"]["type"], "gitlab")

    def test_retrying_and_followup_tracker_keys_and_urls(self):
        """Bug caught: panels.py dropped fixKey/fixUrl on retrying items and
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
        doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))
        retrying = next(x for x in doc["panels"]["needs"]["data"]["retrying"] if x["card"] == "c-push-fail")
        self.assertEqual((retrying["fix"], retrying["fixKey"], retrying["fixUrl"]), (106, "ENG-106", gl_fix))
        landed = next(x for x in doc["panels"]["landed"]["data"]["cards"] if x.get("issueKey") == "ENG-42")
        self.assertEqual((landed["followupKey"], landed["followupUrl"]), ("ENG-105", gl_fu))

    def test_board_issues_now_and_stream_live(self):
        """Bug caught: missing board.streamLive / board.issuesNow or leaking
        issuesNow when a record is stale or the payload is malformed."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        line = {
            "at": "2026-12-09T12:01:00Z",
            "issues": [{"issue": 99, "title": "Just filed", "priority": "P1", "areas": ["area:ui"], "held": True, "now": False}],
        }
        conv["records"][0]["live"] = True
        conv["records"][0]["issuesNow"] = line
        conv["records"][1]["live"] = False
        conv["records"][1]["unreachable"] = True
        conv["reachable"] = False
        conv["records"][1]["issuesNow"] = line
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.60.0")
        py_out = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))
        self.assertTrue(py_out["panels"]["board"]["data"]["streamLive"])
        # Live Floor must not blame a push for a different project's broken SSH stream.
        self.assertEqual([p["unreachable"] for p in py_out["panels"]["belt"]["data"]["pushes"]], [False, True])
        self.assertTrue(py_out["panels"]["board"]["data"]["others"]["p1"]["unreachable"])
        self.assertEqual(py_out["panels"]["board"]["data"]["issuesNow"], line)
        self.assertFalse(py_out["panels"]["board"]["data"]["others"]["p1"]["streamLive"])
        self.assertIsNone(py_out["panels"]["board"]["data"]["others"]["p1"]["issuesNow"])
        # Malformed issuesNow is dropped identically on both paths.
        conv["records"][0]["issuesNow"] = {"at": 123, "issues": []}
        # The host answered with a snapshot error, so p1 is still stale but reachable.
        conv["reachable"] = True
        conv["records"][1]["unreachable"] = False
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, plugin_ver="1.60.0")
        panels = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt), inst=""))["panels"]
        self.assertIsNone(panels["board"]["data"]["issuesNow"])
        self.assertFalse(panels["board"]["data"]["others"]["p1"]["unreachable"])
        self.assertFalse(panels["belt"]["data"]["pushes"][1]["unreachable"])

    def test_cli_versions_and_odd_inputs(self):
        """Bug caught: panels.py omitting cliVersions,
        following symlinked cli-versions.json, blocking on a FIFO, or failing on absent/invalid/non-object JSON."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        fnt_s = json.dumps(fnt)
        sample = {
            "twoMachine": True,
            "checkedAt": AT,
            "host": {
                "clis": {"claude": {"version": "2.0.1", "latest": "2.0.2", "state": "update"}},
                "worker": None,
                "history": [],
            },
            "local": {
                "clis": {"claude": {"version": "2.0.1", "latest": "2.0.2", "state": "update"}},
                "worker": None,
                "history": [],
            },
            "drift": {"hasDrift": False, "clis": {}},
            "history": [],
        }
        # Valid object -> exposed verbatim in health.data.cliVersions (not machine.data).
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, cli_versions=sample)
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst="bbbbbbbbbbbb"))
        self.assertEqual(doc["panels"]["health"]["data"]["cliVersions"], sample)
        self.assertNotIn("cliVersions", doc["panels"]["machine"]["data"])

        # Absent -> null.
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd, cli_versions=None)
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        self.assertIsNone(doc["panels"]["health"]["data"]["cliVersions"])

        # Symlink to valid JSON and dangling symlink -> null.
        real_cv = os.path.join(self.tmp, "real-cli-versions.json")
        with open(real_cv, "w", encoding="utf-8") as f:
            json.dump(sample, f)
        for target in (real_cv, os.path.join(self.tmp, "does-not-exist.json")):
            if os.path.islink(paths["cli_versions"]) or os.path.exists(paths["cli_versions"]):
                os.unlink(paths["cli_versions"])
            os.symlink(target, paths["cli_versions"])
            doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
            self.assertIsNone(doc["panels"]["health"]["data"]["cliVersions"])
        os.unlink(paths["cli_versions"])

        # Invalid JSON, empty file, valid non-object JSON, and directory -> null.
        for bad_raw in ("{not json", "", "[]", "123", '"str"', "true", "null"):
            with open(paths["cli_versions"], "w", encoding="utf-8") as f:
                f.write(bad_raw)
            doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
            self.assertIsNone(doc["panels"]["health"]["data"]["cliVersions"], f"expected null for {bad_raw!r}")
        os.unlink(paths["cli_versions"])
        os.mkdir(paths["cli_versions"])
        doc = json.loads(self._run_py_panels("full", paths, fnt=fnt_s, inst=""))
        self.assertIsNone(doc["panels"]["health"]["data"]["cliVersions"])
        os.rmdir(paths["cli_versions"])

        # Non-regular FIFO must be rejected without blocking.
        if hasattr(os, "mkfifo"):
            fifo = os.path.join(self.tmp, "cli-versions.fifo")
            os.mkfifo(fifo)
            self.assertIsNone(snapshot_panels._read_regular_json(fifo, reject_symlink=True))

    def test_remote_ci_projected_separately_and_missing_defaults_to_unknown(self):
        """Bug caught: panels dropped remoteCi, mixed it into local checkRun/checkRuns, or omitted unknown fallback for older SSH engines."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        ci_red = {"mode": "on", "sha": "b" * 40, "names": ["Gate"], "state": "red",
                  "reason": "Gate (ci: failure)", "url": "https://github.com/o/r/runs/9", "checks": [], "unpushed": 2}
        local_cr = {"name": "suite", "done": 1, "all": 2, "counts": {"passed": 1, "failed": 0, "running": 1, "queued": 0, "reused": 0}}
        snap0 = conv["records"][0]["snap"]
        snap0["remoteCi"] = ci_red
        snap0["packPushCi"] = ["Gate"]
        snap0["ciWorkflowProtected"] = True
        snap0["control"]["pushCi"] = True
        snap0["checkRun"] = local_cr
        # Record 1 simulates an older remote SSH engine omitting remoteCi completely.
        conv["records"][1]["snap"].pop("remoteCi", None)
        conv["records"][1]["snap"].get("health", {}).pop("remoteCi", None)
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        panels = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))["panels"]
        # Board keeps local checkRuns separate from remoteCi.
        self.assertEqual(panels["board"]["data"]["remoteCi"], ci_red)
        self.assertEqual(panels["board"]["data"]["checkRuns"][0]["name"], "suite")
        self.assertEqual(panels["board"]["data"]["others"]["p1"]["remoteCi"]["state"], "unknown")
        # Needs You push failures with an open landing PR carry normalized remoteCi (unknown for older SSH engine).
        snap0["health"]["landingPr"] = {"number": 418, "url": "https://github.com/o/r/pull/418", "cards": 1}
        snap0["needsYou"]["blocked"] = [{"card": "c-pf-0", "issue": 0, "push": True, "reason": "hook failed"}]
        conv["records"][1]["snap"]["health"]["landingPr"] = {"number": 419, "url": "https://github.com/o/r2/pull/419", "cards": 1}
        conv["records"][1]["snap"]["needsYou"]["blocked"] = [{"card": "c-pf-1", "issue": 0, "push": True, "reason": "hook failed"}]
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        panels = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))["panels"]
        ny_push = {row["card"]: row for row in panels["needs"]["data"]["cards"]["blocked"] if row.get("push")}
        self.assertEqual(ny_push["c-pf-0"]["remoteCi"], ci_red)
        self.assertEqual(ny_push["c-pf-1"]["remoteCi"]["state"], "unknown")
        # Belt push rows carry remoteCi and control.pushCi separately from local checkRun.
        pushes = {row["repo"]: row for row in panels["belt"]["data"]["pushes"]}
        self.assertEqual(pushes["p0"]["remoteCi"], ci_red)
        self.assertEqual(pushes["p0"]["control"]["pushCi"], True)
        self.assertEqual(pushes["p0"]["checkRun"]["name"], "suite")
        self.assertEqual(pushes["p1"]["remoteCi"]["state"], "unknown")
        # Release records carry remoteCi (unknown for older remote SSH engine).
        rel = {row["repo"]: row for row in panels["release"]["data"]["records"]}
        self.assertEqual(rel["p0"]["remoteCi"], ci_red)
        self.assertEqual(rel["p1"]["remoteCi"]["state"], "unknown")
        # Rules carry remoteCi, packPushCi, and ciWorkflowProtected.
        rules = panels["rules"]["data"]
        self.assertEqual((rules["remoteCi"], rules["packPushCi"], rules["ciWorkflowProtected"]), (ci_red, ["Gate"], True))
        self.assertEqual(rules["others"]["p1"]["remoteCi"]["state"], "unknown")

    def test_release_records_name_the_deployment_workflow(self):
        """Bug caught: the Release panel had no deployment test step before a release had run one."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        conv["records"][0]["snap"]["control"]["deployChecksWorkflow"] = ".github/workflows/deploy.yml"
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        records = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))["panels"]["release"]["data"]["records"]
        self.assertEqual([r["deployWorkflow"] for r in records[:2]], [".github/workflows/deploy.yml", None])

    def test_heals_full_and_split_snapshots_include_cli_catalog_and_unjudged(self):
        """Bug caught (#4680): full or split Self-heals snapshots dropped clis, models, testsSeat, audits, or unjudged/watermarkHeld/expectedPairs/decidedPairs."""
        import subprocess
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        acts = os.path.join(self.tmp, "testactions")
        sdir = os.path.join(acts, "ssot")
        os.makedirs(sdir, exist_ok=True)
        u_item = {"pairId": "duplicate-helper:0123456789abcdef", "detector": "duplicate-helper",
                  "location": "a.py:12", "cause": "refused", "refusedBy": "claude:claude-opus-5-6:medium"}
        with open(os.path.join(sdir, "findings.json"), "w", encoding="utf-8") as f:
            json.dump({"findings": [], "unjudged": [u_item],
                       "lastCoverage": {"scannedFiles": 15, "skipped": {}, "candidateGroupsTotal": 15,
                                        "includedGroups": 15, "expectedPairs": 15, "truncated": False}}, f)
        rec = {"id": "abcdef012345", "action": "ssot-audit", "state": "done", "start": AT, "end": AT,
               "commit": "a" * 40, "watermarkHeld": True, "cli": "claude", "model": "claude-opus-5-6",
               "effort": "medium", "fallbacks": [{"cli": "opencode", "model": "ollama/qwen3-coder", "effort": "default"}]}
        ssot_part = snapshot_heals.auditpart(acts, [rec], "ssot")
        tied = [{"id": f"{i:012x}", "action": "ssot-audit", "state": "running", "pid": os.getpid(), "start": AT, "asked": 1000 + i} for i in (1, 2)]
        self.assertEqual((snapshot_heals.auditpart(acts, tied, "ssot")["run"]["id"], snapshot_heals.auditpart(acts, tied, "ssot")["run"]["asked"]), ("000000000002", 1002))
        self.assertEqual(ssot_part["unjudged"], [u_item])
        self.assertTrue(ssot_part["watermarkHeld"])
        self.assertEqual((ssot_part["expectedPairs"], ssot_part["decidedPairs"]), (15, None))
        self.assertEqual(ssot_part["run"]["fallbacks"], rec["fallbacks"])

        clis = {"claude": {"models": ["claude-opus-5-6"], "efforts": ["medium"]},
                "opencode": {"models": ["ollama/qwen3-coder"], "efforts": ["default"]}}
        models = {"claude": ["claude-opus-5-6"], "opencode": ["ollama/qwen3-coder"]}
        audits_cfg = {"ssot": {"model": {"cli": "claude", "model": "claude-opus-5-6", "effort": "medium"}, "fallbacks": []}}
        tests_seat = {"cli": "claude", "model": "claude-opus-5-6", "effort": "medium"}
        s0 = conv["records"][0]["snap"]
        s0["modelSettings"]["judge"]["clis"] = clis
        s0["modelSettings"]["builder"]["models"] = models
        s0["testActions"]["models"] = models
        s0["control"]["tests"] = tests_seat
        s0["control"]["audits"] = audits_cfg
        s0["selfheals"]["ssot"] = ssot_part
        pat_scan = {"running": None, "latest": {"id": "abcdef012345", "patterns": [{"id": "p1"}], "cards": [], "filed": {}},
                    "watermarkSha": "b" * 40, "commitsSinceWatermark": 2, "lastScanId": "abcdef012345",
                    "lastScanAt": AT, "patterns": [{"id": "p1", "status": "proposed"}], "tracked": []}
        s0["selfheals"]["patternScan"] = pat_scan

        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        full_doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))
        full_heals = full_doc["panels"]["declined"]["data"]["heals"][0]
        self.assertEqual(full_heals["clis"], clis)
        self.assertEqual(full_heals["models"], models)
        self.assertEqual(full_heals["testsSeat"], tests_seat)
        self.assertEqual(full_heals["audits"], audits_cfg)
        self.assertEqual(full_heals["patternScan"], pat_scan)
        self.assertEqual(full_heals["ssot"]["unjudged"], [u_item])
        self.assertEqual((full_heals["ssot"]["expectedPairs"], full_heals["ssot"]["decidedPairs"]), (15, None))

        meta = {k: v for k, v in conv["records"][0].items() if k != "snap"}
        # Split Self-heals snapshots omit testActions (assemble.py skips testsin() when panel == "heals").
        split_snap = {k: s0[k] for k in ("control", "modelSettings", "selfheals")}
        proc = subprocess.run([sys.executable, "-S", "-m", "pylib.snapshot.tabs", "project", "heals", json.dumps(meta)],
                              input=json.dumps(split_snap), text=True, capture_output=True,
                              env={**os.environ, "PYTHONPATH": CONVEYOR}, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        split_heals = json.loads(proc.stdout)
        for k in ("clis", "models", "testsSeat", "audits", "ssot", "patternScan"):
            self.assertEqual(split_heals[k], full_heals[k], f"split snapshot mismatch on {k}")

    def test_audit_partial_pair_does_not_finish_group_or_resume_stale_checkpoint(self):
        acts = os.path.join(self.tmp, "testactions")
        os.makedirs(os.path.join(acts, "ssot"), exist_ok=True)
        cov = {"scannedFiles": 8, "candidateGroupsTotal": 2, "handledGroups": 1, "includedGroups": 1, "reviewedGroups": 0,
               "remainingGroups": 1, "reviewedPairs": 1, "remainingPairs": 2, "submittedPairs": 3, "resumable": True}
        run = {"id": "abcdef012345", "state": "running", "start": AT, "coverage": cov, "model": "m",
               "cli": "claude", "effort": "low", "fallbacks": [], "commit": "a" * 40}
        run["retry"] = {"cli": "antigravity", "model": "gemini-helium-medium", "effort": "medium", "pairIds": ["b"]}
        part = snapshot_heals.auditpart(acts, [run], "ssot")
        self.assertEqual(part["run"]["model"], "gemini-helium-medium", "live retry showed the original judge")
        self.assertEqual((part["expectedPairs"], part["decidedPairs"], part["run"]["coverage"]["reviewedGroups"]), (3, 1, 0))
        run.update(state="timed out", end=AT)
        checkpoint = {"scanId": run["id"], "digest": json.dumps(["evidence", ["claude", "m", "low", [], None]]),
                      "result": {"cards": [], "findings": [], "skipped": [{"pairId": "a", "fingerprint": "b" * 64}]}}
        with open(os.path.join(acts, "ssot", "findings.json"), "w") as f:
            json.dump({"continuations": {"scope": checkpoint}}, f)
        self.assertTrue(snapshot_heals.auditpart(acts, [run], "ssot")["run"]["canContinue"])
        run["model"] = "other"
        self.assertFalse(snapshot_heals.auditpart(acts, [run], "ssot")["run"].get("canContinue"))

    def test_perf_audit_fields_states_and_full_counts(self):
        """Catch a raw profile field in the snapshot, a hot cost kept after its profile expired (the store still says
        hot), a broken cost shown as none, and filter counts made after the 200 cut."""
        late = "2026-12-09T11:59:59Z"  # one second before AT

        def cost(state, until=AT, **more):
            return {"state": state, "text": "480 ms CPU", "freshUntil": until, **more}

        def finding(pid, resource="CPU", **more):
            return {"pairId": pid, "status": "Open", "writtenAt": AT, "resource": resource, **more}

        fs = [finding("hot", measured=cost("hot", entries=["raw"], path="/private/run.json"), invariant="i" * 401,
                      amplifier="a" * 400, complexity="O(n) -> O(1)", profileState="stale"),
              finding("expired", "RAM", measured=cost("hot", late)),
              finding("stale", "Disk I/O", measured=cost("stale"),
                      corroboration={"mode": "skeptic", "verdict": "disputed"}),
              finding("static", "Responsiveness"),
              finding("broken", "GPU", measured={"state": "hot", "text": "480 ms CPU"}, amplifier=7)]
        rec = {"action": "perf-audit", "id": "abcdef012345", "state": "done", "start": AT,
               "profile": {"used": True, "warning": "w" * 401, "name": "/private/run.json"}}
        acts = os.path.join(self.tmp, "testactions")
        os.makedirs(os.path.join(acts, "perf"))

        def part_of(findings):
            with open(os.path.join(acts, "perf", "findings.json"), "w", encoding="utf-8") as f:
                json.dump({"findings": findings}, f)
            return snapshot_heals.auditpart(acts, [rec], "perf", NOW)

        part = part_of(fs)
        got = {x["pairId"]: x for x in part["open"]}
        self.assertEqual(got["hot"]["measured"], cost("hot"))
        self.assertEqual({k: x["profileState"] for k, x in got.items()},
                         {"hot": "fresh", "expired": "stale", "stale": "stale", "static": "none", "broken": None})
        self.assertEqual(got["expired"]["measured"], {"state": "stale", "freshUntil": late})
        self.assertEqual((got["hot"]["invariant"], got["hot"]["amplifier"]), ("i" * 399 + "…", "a" * 400))
        self.assertTrue({"resource", "amplifier", "measured"}.isdisjoint(got["broken"]))
        self.assertEqual(part["run"]["profile"], {"used": True, "warning": "w" * 400, "state": None})
        self.assertNotIn("/private", json.dumps(part))
        for until, state in ((AT, "fresh"), (late, "stale")):  # a used profile with no finding of its own
            rec["profile"]["freshUntil"] = until
            self.assertEqual(part_of([])["run"]["profile"]["state"], state, until)
        self.assertEqual(part["resourceCounts"], {"CPU": 1, "RAM": 1, "Disk I/O": 1, "Responsiveness": 1})
        self.assertEqual(part["signalCounts"], {"hot": 1, "stale": 2, "disputed": 1})
        cut = part_of(fs + [finding(f"new{i}", writtenAt="2099-01-01T00:00:00Z", measured=cost("hot")) for i in range(250)])
        self.assertEqual((len(cut["open"]), cut["openTotal"]), (200, 255))
        self.assertEqual((cut["resourceCounts"]["CPU"], cut["resourceCounts"]["RAM"]), (251, 1))
        self.assertEqual(cut["signalCounts"], {"hot": 251, "stale": 2, "disputed": 1})

    def test_heals_auditpart_and_snapshots_project_corroboration_and_skeptic(self):
        """Bug caught (#4682): auditpart() or full/split snapshots dropped run.skeptic, failed to bound corroboration/counterQuote, or passed invalid corroboration."""
        import subprocess
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        acts = os.path.join(self.tmp, "testactions")
        sdir = os.path.join(acts, "ssot")
        os.makedirs(sdir, exist_ok=True)
        exact_q = "q" * 1024
        over_q = "x" * 1025
        findings = [
            {"pairId": "diverged-contract:1111111111111111", "status": "Open", "scanId": "abcdef012345",
             "corroboration": {"mode": "skeptic", "verdict": "confirmed", "by": "b" * 260, "note": "n" * 420}},
            {"pairId": "diverged-contract:2222222222222222", "status": "Open", "scanId": "abcdef012345",
             "corroboration": {"mode": "skeptic", "verdict": "disputed", "by": "codex:s:medium",
                               "note": "guard present", "counterLoc": "l" * 280, "counterQuote": over_q}},
            {"pairId": "diverged-contract:3333333333333333", "status": "Open", "scanId": "abcdef012345",
             "corroboration": {"mode": "skeptic", "verdict": "disputed", "by": "codex:s:medium",
                               "note": "exact cap", "counterLoc": "a.py:1", "counterQuote": exact_q}},
            {"pairId": "diverged-contract:4444444444444444", "status": "Open", "scanId": "abcdef012345",
             "corroboration": {"mode": "other", "verdict": "confirmed", "by": "x", "note": "bad mode"}},
            {"pairId": "diverged-contract:5555555555555555", "status": "Open", "scanId": "abcdef012345",
             "corroboration": {"mode": "skeptic", "verdict": "bogus", "by": "x", "note": "bad verdict"}},
        ]
        with open(os.path.join(sdir, "findings.json"), "w", encoding="utf-8") as f:
            json.dump({"findings": findings}, f)
        skeptic = {"cli": "codex", "model": "gpt-6.1-sol", "effort": "medium"}
        rec = {"id": "abcdef012345", "action": "ssot-audit", "state": "done", "start": AT, "end": AT,
               "commit": "a" * 40, "cli": "claude", "model": "claude-opus-5-6", "effort": "medium", "skeptic": skeptic}
        ssot_part = snapshot_heals.auditpart(acts, [rec], "ssot")
        self.assertEqual(ssot_part["run"]["skeptic"], skeptic)
        by_id = {x["pairId"]: x for x in ssot_part["open"]}
        c1 = by_id["diverged-contract:1111111111111111"]["corroboration"]
        self.assertEqual(c1["verdict"], "confirmed")
        self.assertEqual((len(c1["by"]), len(c1["note"])), (240, 400))
        c2 = by_id["diverged-contract:2222222222222222"]["corroboration"]
        self.assertEqual(c2["verdict"], "disputed")
        self.assertEqual(len(c2["counterLoc"]), 260)
        self.assertEqual(c2["counterQuote"], "x" * 1023 + "…")
        c3 = by_id["diverged-contract:3333333333333333"]["corroboration"]
        self.assertEqual(c3["counterQuote"], exact_q)
        self.assertNotIn("corroboration", by_id["diverged-contract:4444444444444444"])
        self.assertNotIn("corroboration", by_id["diverged-contract:5555555555555555"])

        # Preview truncation covers standalone run cards carrying corroboration.counterQuote.
        rec["cards"] = [{"pairId": "diverged-contract:2222222222222222", "n": 1,
                         "corroboration": {"counterQuote": over_q}}]
        card_part = snapshot_heals.auditpart(acts, [rec], "ssot")
        self.assertEqual(card_part["run"]["cards"][0]["corroboration"]["counterQuote"], "x" * 1023 + "…")

        s0 = conv["records"][0]["snap"]
        s0["selfheals"]["ssot"] = ssot_part
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        full_doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))
        full_ssot = full_doc["panels"]["declined"]["data"]["heals"][0]["ssot"]
        self.assertEqual(full_ssot["run"]["skeptic"], skeptic)
        self.assertEqual(full_ssot["open"], ssot_part["open"])

        meta = {k: v for k, v in conv["records"][0].items() if k != "snap"}
        split_snap = {k: s0[k] for k in ("control", "modelSettings", "selfheals")}
        proc = subprocess.run([sys.executable, "-S", "-m", "pylib.snapshot.tabs", "project", "heals", json.dumps(meta)],
                              input=json.dumps(split_snap), text=True, capture_output=True,
                              env={**os.environ, "PYTHONPATH": CONVEYOR}, check=False)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        split_ssot = json.loads(proc.stdout)["ssot"]
        self.assertEqual(split_ssot["run"]["skeptic"], skeptic)
        self.assertEqual(split_ssot["open"], ssot_part["open"])

    def test_heals_pattern_scan_falls_back_to_tests_when_absent_from_selfheals(self):
        """Bug caught (#4683): older full snapshots holding patternScan only under tests dropped it from Self-heals."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        pat_scan = {"running": None, "latest": None, "watermarkSha": None, "commitsSinceWatermark": None,
                    "lastScanId": None, "lastScanAt": None, "patterns": [], "tracked": []}
        s0 = conv["records"][0]["snap"]
        s0["selfheals"].pop("patternScan", None)
        s0["tests"]["patternScan"] = pat_scan
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        full_doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))
        self.assertEqual(full_doc["panels"]["declined"]["data"]["heals"][0]["patternScan"], pat_scan)

    def test_running_pattern_scan_sets_has_text_and_tracks_log_in_heals_rev(self):
        """Bug caught (#4683 E1): selfheals.patternScan.running omitted hasText and tabs.revisions() ignored <id>.txt,
        so running Commit Patterns scans never showed Show output or Copy log in Code Audits."""
        from pylib.snapshot import acts as snap_acts
        from pylib.snapshot import tabs as snap_tabs
        from pylib.tests.test_snapshot_tail import F as TailF

        rid = "abcdef012345"
        with tempfile.TemporaryDirectory() as st:
            ta = os.path.join(st, "testactions")
            os.makedirs(ta, exist_ok=True)
            rec = {"id": rid, "action": "pattern-scan", "state": "running", "pid": os.getpid(), "start": AT}
            with open(os.path.join(ta, f"{rid}.json"), "w", encoding="utf-8") as fh:
                json.dump(rec, fh)
            f = TailF(st, pack={})
            k = type("K", (), {"revs": {"selfheals": "r1"}, "cards": [], "retried": [], "ended": [],
                               "actions": snap_acts.actrecords(ta)})()

            snap_no_log = snapshot_heals.healssnap(f)
            self.assertIs(snap_no_log["patternScan"]["running"]["hasText"], False)
            _, hs_no_log, _ = snap_tabs.revisions(f, k, {}, "c0")

            log_path = os.path.join(ta, f"{rid}.txt")
            with open(log_path, "w", encoding="utf-8") as fh:
                fh.write("scan line 1\n")
            snap_with_log = snapshot_heals.healssnap(f)
            self.assertIs(snap_with_log["patternScan"]["running"]["hasText"], True)
            _, hs_with_log, _ = snap_tabs.revisions(f, k, {}, "c0")
            self.assertNotEqual(hs_no_log, hs_with_log)

            with open(log_path, "a", encoding="utf-8") as fh:
                fh.write("scan line 2\n")
            _, hs_grown, _ = snap_tabs.revisions(f, k, {}, "c0")
            self.assertNotEqual(hs_with_log, hs_grown)


if __name__ == "__main__":
    unittest.main()
