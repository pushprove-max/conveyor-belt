# SPDX-License-Identifier: Apache-2.0
import importlib.util
import io
import json
import os
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("dashboard_limit", Path(__file__).parents[1] / "dashboard_limit.py")
limit = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = limit
spec.loader.exec_module(limit)

# Thursday 15:00 UTC: >72 h after host-local Monday and >=3 h after host-local midnight in every timezone.
MIDWEEK_NOW = int(limit.epoch("2027-01-21T15:00:00Z"))


def _fake_agy_run(version, usage_fn):
    """Build a subprocess.run fake answering `--version` with `version` and delegating usage calls."""
    def fake_run(cmd, *args, **kwargs):
        if cmd[1:] == ["--version"]:
            return mock.Mock(returncode=0, stdout=version)
        return usage_fn(cmd, *args, **kwargs)
    return fake_run


class AntigravityUsage(unittest.TestCase):
    def test_parse_antigravity_usage_converts_remaining_to_used_and_rejects_bad_shapes(self):
        # Bug it catches (#4510): agy reports remaining_fraction; 0.9545 and 0.9392 must yield 5% and 6% used (rounded).
        now = MIDWEEK_NOW
        payload = {"command": {"data": {"groups": [
            {"name": "Gemini Models", "buckets": [
                {"window": "weekly", "remaining_fraction": 0.9545, "reset_time": limit.iso(now + limit.DAY)},
                {"window": "5h", "remaining_fraction": 0.9392, "reset_time": limit.iso(now + 3600)},
            ]},
            {"name": "Claude and GPT models", "buckets": [
                {"window": "weekly", "remaining_fraction": 1.0},
            ]},
        ]}}}
        groups = limit.parse_antigravity_usage(json.dumps(payload), now)
        self.assertEqual(len(groups), 2)
        self.assertEqual(round(groups[0]["usedPct"]), 5)
        self.assertEqual(round(groups[0]["fiveHour"]["usedPct"]), 6)
        self.assertEqual((groups[1]["usedPct"], groups[1]["resetsAt"], groups[1]["fiveHour"]), (0.0, None, None))
        for bad in ("{}", json.dumps({"command": {"data": {"groups": [{"name": "G", "buckets": [{"window": "weekly", "remaining_fraction": 1.5}]}]}}}),
                    json.dumps({"command": {"data": {"groups": [{"name": "G", "buckets": [{"window": "weekly", "remaining_fraction": True}]}]}}})):
            with self.assertRaises((ValueError, TypeError)):
                limit.parse_antigravity_usage(bad, now)

    def test_antigravity_caches_for_five_minutes_and_keeps_old_reading_on_failure(self):
        # Bug it catches (#4510): agy must run at most once per 5 min, only when installed, and failures must not hide the last reading or invent 0%.
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(limit._requests.shutil, "which", return_value=None):
                self.assertIsNone(limit.antigravity(tmp, MIDWEEK_NOW))
            raw = json.dumps({"command": {"data": {"groups": [
                {"name": "Gemini Models", "buckets": [{"window": "weekly", "remaining_fraction": 0.9545, "reset_time": limit.iso(MIDWEEK_NOW + limit.DAY)}]}
            ]}}})
            state = {"rc": 0, "stdout": raw}
            run = mock.Mock(side_effect=_fake_agy_run("1.6.5", lambda cmd, **kw: mock.Mock(returncode=state["rc"], stdout=state["stdout"])))
            with mock.patch.object(limit._requests.shutil, "which", return_value="/bin/agy"), \
                    mock.patch.object(limit._requests.subprocess, "run", run):
                first = limit.antigravity(tmp, MIDWEEK_NOW)
                second = limit.antigravity(tmp, MIDWEEK_NOW + 60)
                usage_calls = [c for c in run.call_args_list if c.args[0][1:] != ["--version"]]
                self.assertEqual(len(usage_calls), 1)
                self.assertEqual((round(first["groups"][0]["usedPct"]), first["error"]), (5, None))
                self.assertEqual(second["readAt"], first["readAt"])
                self.assertEqual(usage_calls[0].kwargs["timeout"], 20)
                state.update(rc=1, stdout="")
                failed = limit.antigravity(tmp, MIDWEEK_NOW + limit.ACCOUNT_TTL + 1)
                usage_calls = [c for c in run.call_args_list if c.args[0][1:] != ["--version"]]
                self.assertEqual(len(usage_calls), 2)
                self.assertEqual(failed["error"], "exit 1")
                self.assertEqual(round(failed["groups"][0]["usedPct"]), 5)
                self.assertEqual(failed["readAt"], first["readAt"])
                with mock.patch.object(limit, "active_folder", return_value={"email": "a@example.com", "folder": tmp}):
                    got = limit._usage.snapshot_usage({"records": [{"snap": {"antigravityLimit": failed}}]}, MIDWEEK_NOW + 301)
                self.assertEqual(got["antigravity"], failed)

    def test_snapshot_usage_drops_expired_antigravity_buckets_after_reset(self):
        # Bug it catches (F4): snapshot_usage passed an expired 100% Antigravity bucket straight to build(),
        # skipping the cache reader so On the Belt kept showing "Limit reached" after reset.
        ag = {"readAt": limit.iso(MIDWEEK_NOW), "installed": True, "error": None, "groups": [
            {"name": "Gemini Models", "usedPct": 100.0, "resetsAt": limit.iso(MIDWEEK_NOW + 60),
             "fiveHour": {"usedPct": 40.0, "end": limit.iso(MIDWEEK_NOW + 600)}},
        ]}
        with mock.patch.object(limit._usage, "active_folder", return_value={"email": "a@example.com", "folder": "/tmp"}):
            got = limit._usage.snapshot_usage({"records": [{"snap": {"antigravityLimit": ag}}]}, MIDWEEK_NOW + 120)
        grp = got["antigravity"]["groups"][0]
        self.assertEqual((grp["usedPct"], grp["resetsAt"], grp["fiveHour"]["usedPct"]), (None, None, 40.0))
        self.assertEqual(ag["groups"][0]["usedPct"], 100.0)

    def test_antigravity_serializes_concurrent_callers_across_projects(self):
        # Bug it catches (#4510 E4): two concurrent snapshot builds with an expired cache both passed the cache check and ran agy.
        with tempfile.TemporaryDirectory() as tmp:
            raw = json.dumps({"command": {"data": {"groups": [
                {"name": "Gemini Models", "buckets": [{"window": "weekly", "remaining_fraction": 0.95, "reset_time": limit.iso(MIDWEEK_NOW + limit.DAY)}]}
            ]}}})
            entered, release, looked = threading.Event(), threading.Event(), threading.Event()
            results, real_read = {}, limit._requests._read_ag_cache

            def read(path):
                kept = real_read(path)
                if threading.current_thread().name == "second":
                    looked.set()  # The second caller has seen the old cache before the first one writes.
                return kept

            def fake_run(cmd, *args, **kwargs):
                entered.set()
                assert release.wait(timeout=5), "first caller was not released"
                return mock.Mock(returncode=0, stdout=raw)

            def worker(key, now):
                results[key] = limit.antigravity(tmp, now)

            run = mock.Mock(side_effect=_fake_agy_run("1.6.5", fake_run))
            with mock.patch.object(limit._requests.shutil, "which", return_value="/bin/agy"), \
                    mock.patch.object(limit._requests, "_read_ag_cache", read), \
                    mock.patch.object(limit._requests.subprocess, "run", run):
                t1 = threading.Thread(target=worker, args=("first", MIDWEEK_NOW))
                t2 = threading.Thread(target=worker, args=("second", MIDWEEK_NOW - 0.1), name="second")
                t1.start()
                assert entered.wait(timeout=5), "first caller did not enter agy"
                t2.start()
                assert looked.wait(timeout=5), "second caller did not read the cache"
                release.set()
                t1.join(timeout=5)
                t2.join(timeout=5)
            usage_calls = [c for c in run.call_args_list if c.args[0][1:] != ["--version"]]
            self.assertEqual(len(usage_calls), 1)
            self.assertEqual(results["first"], results["second"])
            self.assertEqual(round(results["second"]["groups"][0]["usedPct"]), 5)

    def test_remote_board_does_not_run_local_antigravity(self):
        # Bug it catches (#4510 E5): a Board machine connected to a remote build host ran its own local agy when the snapshot omitted antigravityLimit.
        with tempfile.TemporaryDirectory() as tmp:
            host_file = Path(tmp, "host.json")
            host_file.write_text(json.dumps({"local": False, "ssh": "builder", "host": "buildhost"}))
            readings = Path(tmp, "readings.json")
            readings.write_text(json.dumps({"account": {"folder": tmp, "email": "a@example.com"}, "claude": {}, "codex": {}, "antigravity": None}))
            env = {"PP_HOST": str(host_file), "PP_LIMIT_READINGS": str(readings)}
            out = io.StringIO()
            ag = mock.Mock(side_effect=AssertionError("remote Board must not invoke local agy"))
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._requests, "antigravity", ag), \
                    mock.patch.object(limit._requests, "requests", return_value=None), \
                    mock.patch.object(limit._requests, "codex_requests", return_value=None), \
                    mock.patch.object(limit._requests, "codex", return_value={"readAt": None, "usedPct": None, "resetsAt": None}), \
                    mock.patch.object(limit._requests, "codex_subscription", return_value=False), \
                    mock.patch.object(limit._requests, "codex_history", return_value=[]), \
                    mock.patch.object(limit._requests, "outside_cost", return_value={"Foreman": {}}), \
                    redirect_stdout(out):
                rc = limit.build("not-measured", str(Path(tmp, "missing")), MIDWEEK_NOW, tmp, tmp)
            self.assertEqual(rc, 0)
            self.assertEqual(ag.call_count, 0)
            self.assertIsNone(json.loads(out.getvalue())["antigravity"])

    def test_local_board_and_snapshot_share_antigravity_cache(self):
        # Bug it catches (#4510 E19): local Board build() wrote to its project cache_dir instead of the shared
        # XDG_CACHE_HOME/conveyor/accounts cache used by snapshot assemble.py, so agy could run twice in 5 min.
        with tempfile.TemporaryDirectory() as tmp:
            project_cache = Path(tmp, "project-cache")
            xdg_cache = Path(tmp, "xdg-cache")
            project_cache.mkdir()
            readings = Path(tmp, "readings.json")
            readings.write_text(json.dumps({"account": {"folder": tmp, "email": "a@example.com"}, "claude": {}, "codex": {}, "antigravity": None}))
            raw = json.dumps({"command": {"data": {"groups": [
                {"name": "Gemini Models", "buckets": [{"window": "weekly", "remaining_fraction": 0.95, "reset_time": limit.iso(MIDWEEK_NOW + limit.DAY)}]}
            ]}}})
            run = mock.Mock(side_effect=_fake_agy_run("1.6.5", lambda cmd, **kw: mock.Mock(returncode=0, stdout=raw)))
            env = {"XDG_CACHE_HOME": str(xdg_cache), "PP_LIMIT_READINGS": str(readings),
                   "PP_HOST": "", "CONVEYOR_MAIN": "", "CONVEYOR_CARDS": ""}
            out = io.StringIO()
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._requests.shutil, "which", return_value="/bin/agy"), \
                    mock.patch.object(limit._requests.subprocess, "run", run), \
                    mock.patch.object(limit._requests, "requests", return_value=None), \
                    mock.patch.object(limit._requests, "codex_requests", return_value=None), \
                    mock.patch.object(limit._requests, "codex", return_value={"readAt": None, "usedPct": None, "resetsAt": None}), \
                    mock.patch.object(limit._requests, "codex_subscription", return_value=False), \
                    mock.patch.object(limit._requests, "codex_history", return_value=[]), \
                    mock.patch.object(limit._requests, "outside_cost", return_value={"Foreman": {}}), \
                    redirect_stdout(out):
                rc = limit.build("not-measured", str(Path(tmp, "missing")), MIDWEEK_NOW, str(project_cache), tmp)
                self.assertEqual(rc, 0)
                snap_ag = limit.antigravity(limit.accounts_cache(tmp), MIDWEEK_NOW + 60, binary="/bin/agy")
            usage_calls = [c for c in run.call_args_list if c.args[0][1:] != ["--version"]]
            self.assertEqual(len(usage_calls), 1)
            self.assertEqual(round(json.loads(out.getvalue())["antigravity"]["groups"][0]["usedPct"]), 5)
            self.assertEqual(snap_ag["readAt"], json.loads(out.getvalue())["antigravity"]["readAt"])
            self.assertFalse((project_cache / "antigravity-limit.json").exists())
            self.assertTrue((xdg_cache / "conveyor" / "accounts" / "antigravity-limit.json").exists())


if __name__ == "__main__":
    unittest.main()
