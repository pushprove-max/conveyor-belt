# SPDX-License-Identifier: Apache-2.0
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import contextmanager, redirect_stdout
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("dashboard_limit", Path(__file__).parents[1] / "dashboard_limit.py")
limit = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = limit
spec.loader.exec_module(limit)


class UsagePricing(unittest.TestCase):
    def test_project_prices_keep_astra_long_prompt_rate(self):
        # A pack entry that repeats the short rate also overrides the long rate.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        pack = Path(__file__).parents[3] / ".conveyor/project.json"
        board.use_prices(json.loads(pack.read_text()).get("prices", {}))
        row = [0, "gpt-6.3-astra", 270_000, 1000, 0, 1000, 1000]
        self.assertAlmostEqual(board.price(row), 2.2104)
        row[2] += 1
        self.assertAlmostEqual(board.price(row), 4.400816)

    def test_gemini_helium_slugs_price_without_pack_override(self):
        # Bug: agy 1.6.0 gemini-helium slugs reported as unpriced without a built-in PRICES row.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        slugs = ["gemini-helium", "gemini-helium-low", "gemini-helium-medium",
                 "gemini-helium-high", "gemini-helium-xhigh"]
        for slug in slugs:
            with self.subTest(slug=slug):
                self.assertEqual(board.known(slug), "gemini-helium")
                self.assertEqual(board.rate_at(board.known(slug), "2026-12-18T00:00:00Z"), (1.50, 7.50, 0.075))
        self.assertEqual(board.unpriced({"models": slugs, "prices": {}}), [])

    def test_gemini_4_helium_slugs_price_as_gemini_helium(self):
        # Bug #3826: gemini-4-helium-high stripped to gemini-4-helium and missed the gemini-helium PRICES row.
        slugs = ["gemini-4-helium", "gemini-4-helium-low", "gemini-4-helium-medium",
                 "gemini-4-helium-high", "gemini-4-helium-xhigh"]
        for slug in slugs:
            with self.subTest(slug=slug):
                self.assertEqual(limit.known(slug), "gemini-helium")
        self.assertEqual(limit.unpriced({"models": ["gemini-4-helium-high"]}), [])
        self.assertEqual(limit.unpriced({"models": slugs}), [])

    def test_claude_5_6_prices_and_effort_suffix_without_pack_override(self):
        # Bug: claude-opus-5-6, claude-sonnet-5-6, claude-opus-5-6:fast, and effort-suffixed slugs were unpriced.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        usage = {"input": 1_000_000, "output": 100_000, "read": 500_000, "write": 0, "write1h": 0}
        cases = [
            ("claude-opus-5-6", "claude-opus-5-6", 6.1),
            ("claude-opus-5-6-high", "claude-opus-5-6", 6.1),
            ("claude-sonnet-5-6", "claude-sonnet-5-6", 3.05),
            ("claude-sonnet-5-6-high", "claude-sonnet-5-6", 3.05),
            ("claude-opus-5-6:fast", "claude-opus-5-6:fast", 12.2),
        ]
        self.assertEqual(board.unpriced({"models": [m for m, _, _ in cases], "prices": {}}), [])
        steps = [{"step": "build", "time": "2026-12-21T12:00:00Z", "model": m, "usage": dict(usage)}
                 for m, _, _ in cases]
        out = board.card_costs({"since": "2026-12-01T00:00:00Z", "prices": {}, "cards": [{"steps": steps}]})
        for step, (model, priced_as, want_usd) in zip(out["cards"][0]["steps"], cases):
            with self.subTest(model=model):
                self.assertEqual(board.known(model), priced_as)
                self.assertEqual(step["pricedAs"], priced_as)
                self.assertAlmostEqual(step["usd"], want_usd)
                self.assertNotIn("unpriced", step)


class UsageHistory(unittest.TestCase):
    def test_poll_keeps_five_hour_samples_once_without_changing_weekly_rows(self):
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(io.StringIO()):
            cache = Path(tmp) / "cache"
            cache.mkdir()
            usage = cache / "usage.json"
            now = 1800000000
            reset = limit.iso(now + 3600)
            five = {"utilization": 0, "resets_at": reset}
            usage.write_text(json.dumps({"account": {"folder": "one"}, "five_hour": five,
                                         "seven_day": {"utilization": 42, "resets_at": limit.iso(now + limit.DAY)}}))
            os.utime(usage, (now, now))
            projects = str(Path(tmp) / "projects")
            with mock.patch.object(limit._requests, "antigravity", return_value=None):
                limit.build("fresh", usage, now, str(cache), projects)
                limit.build("stale", usage, now + 1, str(cache), projects)
                history = cache / "limit-5h-history.jsonl"
                self.assertEqual(json.loads(history.read_text()),
                                 {"at": limit.iso(now), "pct": 0, "resetsAt": reset, "folder": "one"})
                usage.write_text(json.dumps({"five_hour": {**five, "utilization": 12}}))
                os.utime(usage, (now, now))
                limit.build("fresh", usage, now + 2, str(cache), projects)
            self.assertEqual(limit.read_five_hour_history(history), [(now, 12, now + 3600)])
            self.assertEqual(limit.read_five_hour_history(history, "one"), [(now, 0, now + 3600)])
            self.assertEqual(json.loads((cache / "limit-history.jsonl").read_text()),
                             {"at": limit.iso(now), "pct": 42, "folder": "one"})

    def test_rewrite_trims_only_samples_older_than_thirty_days_across_accounts(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "limit-5h-history.jsonl"
            now = 1800000000
            cutoff = now - 30 * limit.DAY
            for at in (cutoff - 1, cutoff):
                limit.record_five_hour(path, at, 10, cutoff + 60, at, "one")
            limit.record_five_hour(path, now, 20, now + 60, now, "two")
            self.assertEqual(limit.read_five_hour_history(path, "one"), [(cutoff, 10, cutoff + 60)])
            self.assertEqual(limit.read_five_hour_history(path, "two"), [(now, 20, now + 60)])


def _claude_line(at, rid, cwd, sess="s1", model="claude-sonnet-5-5", inp=100, w5=20, w1=0, read=50, out=30):
    return json.dumps({
        "type": "assistant", "timestamp": limit.iso(at), "requestId": rid, "cwd": cwd, "sessionId": sess,
        "message": {"model": model, "usage": {
            "input_tokens": inp, "cache_read_input_tokens": read, "output_tokens": out,
            "cache_creation": {"ephemeral_5m_input_tokens": w5, "ephemeral_1h_input_tokens": w1},
        }},
    }) + "\n"


def _codex_usage_line(at, rid, inp=200, cached=50, out=40):
    return json.dumps({
        "type": "token_usage_record", "timestamp": limit.iso(at),
        "payload": {"response_id": rid, "usage": {"input_tokens": inp, "cached_input_tokens": cached, "output_tokens": out}},
    }) + "\n"


def _codex_limit_line(at, used, resets_at):
    return json.dumps({
        "type": "event_msg", "timestamp": limit.iso(at),
        "payload": {"rate_limits": {"primary": {"window_minutes": 10080, "used_percent": used, "resets_at": resets_at}}},
    }) + "\n"


def _run_build(status, usage, now, cache, projects, sessions=None, roots=None, env=None):
    buf = io.StringIO()
    with mock.patch.dict(os.environ, env or {}, clear=False), \
            mock.patch.object(limit._requests, "antigravity", return_value=None), redirect_stdout(buf):
        rc = limit.build(status, str(usage), now, str(cache), str(projects),
                         str(sessions) if sessions is not None else None, roots)
    return rc, json.loads(buf.getvalue())


# Thursday 15:00 UTC: >72 h after host-local Monday and >=3 h after host-local midnight in every timezone.
MIDWEEK_NOW = int(limit.epoch("2027-01-21T15:00:00Z"))


@contextmanager
def _count_cache_parses(*paths):
    counts = {str(p): 0 for p in paths}
    real_load = limit.json.load

    def counting_load(fp, *a, **kw):
        name = getattr(fp, "name", None)
        if name in counts:
            counts[name] += 1
        return real_load(fp, *a, **kw)

    with mock.patch.object(limit.json, "load", side_effect=counting_load):
        yield counts


class RequestCacheAndRows(unittest.TestCase):
    def test_codex_does_not_drop_a_zero_secondary_window_or_reuse_it_after_removal(self):
        now = 1800000000
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {
            "XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": tmp,
        }):
            log = Path(tmp) / "card.jsonl"
            event = json.loads(_codex_limit_line(now, 18, now + limit.DAY))
            event["payload"]["rate_limits"]["secondary"] = {
                "window_minutes": 300, "used_percent": 0, "resets_at": now + 600,
            }
            log.write_text(json.dumps(event) + "\n")
            self.assertEqual(limit.codex(tmp, now)["fiveHour"], {"usedPct": 0, "end": limit.iso(now + 600)})
            event["payload"]["rate_limits"]["secondary"] = None
            with log.open("a") as f:
                f.write(json.dumps(event) + "\n")
            self.assertIsNone(limit.codex(tmp, now).get("fiveHour"))

    def test_yesterdays_codex_and_another_claude_login_cannot_displace_the_card_readings(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            sessions = root / "sessions"
            sessions.mkdir()
            (sessions / "old.jsonl").write_text(_codex_limit_line(now - limit.DAY, 18, reset))
            account = {"email": "a@example.com", "folder": tmp}
            row = {"email": account["email"], "readAt": limit.iso(now - 180), "pct": 61, "resetsAt": limit.iso(reset)}
            cx = {"readAt": limit.iso(now), "usedPct": 10, "resetsAt": limit.iso(reset), "windowStart": limit.iso(reset - limit.WEEK)}
            snap = {"codexLimit": cx, "limits": [row, dict(row, pct=80, readAt=limit.iso(now - 400))]}
            other = {"limits": [dict(row, email="b@example.com", pct=99, readAt=limit.iso(now))]}
            with mock.patch.object(limit, "active_folder", return_value=account):
                readings = limit._usage.snapshot_usage({"records": [{"snap": snap}, {"snap": other}]}, now)
                self.assertFalse(limit._usage.snapshot_usage({"records": [{"snap": other}]}, now)["skip"])
                self.assertFalse(limit._usage.snapshot_usage({"records": [{"snap": snap}]}, now + 120)["skip"])
            path = root / "readings"
            path.write_text(json.dumps(readings))
            env = {"PP_LIMIT_READINGS": str(path), "PP_SCRATCH": tmp, "HOME": tmp,
                   "CONVEYOR_CODEX_REVIEW_HOME": tmp, "XDG_DATA_HOME": tmp}
            rc, out = _run_build("not-measured", root / "missing", now, root, root / "projects", sessions, env=env)
            self.assertEqual(rc, 0)
            self.assertEqual((out["codex"]["usedPct"], out["codex"]["readAt"]), (10, cx["readAt"]))
            self.assertEqual((out["usedPct"], out["readAt"]), (61, row["readAt"]))

    def test_accounts_keeps_local_401_error_when_host_reading_is_newer(self):
        # Bug it catches (#4510 E9): a newer host reading replaced kept before copying the Board machine's HTTP 401 error.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            now = MIDWEEK_NOW
            cache_dir = root / "cache"
            cache_dir.mkdir()
            folder = str(root / ".claude")
            (root / ".claude").mkdir()
            email = "shared@example.com"
            (root / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": email}}))
            host_body = {"seven_day": {"utilization": 68, "resets_at": limit.iso(now + limit.DAY)}}
            local_kept = {"at": now - 120, "next": now + 180, "body": host_body, "bodyAt": now - 600, "error": "HTTP 401"}
            with mock.patch.dict(os.environ, {"HOME": tmp, "XDG_CONFIG_HOME": str(root / "xdg")}), \
                 mock.patch.object(limit._usage, "config_folders", return_value=[(folder, str(root / ".claude.json"))]), \
                 mock.patch.object(limit._usage, "active_folder", return_value={"folder": folder, "email": email}), \
                 mock.patch.object(limit._usage, "foreman_sessions", return_value=set()), \
                 mock.patch.object(limit._usage, "collected_usage", return_value={"claude": {email: {"body": host_body, "bodyAt": now - 30}}}), \
                 mock.patch.object(limit._usage, "account_cache", return_value=(str(cache_dir / "a.json"), local_kept)), \
                 mock.patch.object(limit._usage, "account_reading", return_value=local_kept):
                rows = limit._usage.accounts(str(cache_dir), now)
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["usedPct"], 68)
            self.assertEqual(rows[0]["error"], "HTTP 401")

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
            run = mock.Mock(return_value=mock.Mock(returncode=0, stdout=raw))
            with mock.patch.object(limit._requests.shutil, "which", return_value="/bin/agy"), \
                    mock.patch.object(limit._requests.subprocess, "run", run):
                first = limit.antigravity(tmp, MIDWEEK_NOW)
                second = limit.antigravity(tmp, MIDWEEK_NOW + 60)
                self.assertEqual(run.call_count, 1)
                self.assertEqual((round(first["groups"][0]["usedPct"]), first["error"]), (5, None))
                self.assertEqual(second["readAt"], first["readAt"])
                self.assertEqual(run.call_args.kwargs["timeout"], 20)
                run.return_value = mock.Mock(returncode=1, stdout="")
                failed = limit.antigravity(tmp, MIDWEEK_NOW + limit.ACCOUNT_TTL + 1)
                self.assertEqual(run.call_count, 2)
                self.assertEqual(failed["error"], "exit 1")
                self.assertEqual(round(failed["groups"][0]["usedPct"]), 5)
                self.assertEqual(failed["readAt"], first["readAt"])
                with mock.patch.object(limit, "active_folder", return_value={"email": "a@example.com", "folder": tmp}):
                    got = limit._usage.snapshot_usage({"records": [{"snap": {"antigravityLimit": failed}}]}, MIDWEEK_NOW + 301)
                self.assertEqual(got["antigravity"], failed)

    def test_antigravity_serializes_concurrent_callers_across_projects(self):
        # Bug it catches (#4510 E4): two concurrent snapshot builds with an expired cache both passed the cache check and ran agy.
        import threading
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

            def fake_run(*args, **kwargs):
                entered.set()
                assert release.wait(timeout=5), "first caller was not released"
                return mock.Mock(returncode=0, stdout=raw)

            def worker(key, now):
                results[key] = limit.antigravity(tmp, now)

            run = mock.Mock(side_effect=fake_run)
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
            self.assertEqual(run.call_count, 1)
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
            run = mock.Mock(return_value=mock.Mock(returncode=0, stdout=raw))
            env = {"XDG_CACHE_HOME": str(xdg_cache), "PP_LIMIT_READINGS": str(readings)}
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
            self.assertEqual(run.call_count, 1)
            self.assertEqual(round(json.loads(out.getvalue())["antigravity"]["groups"][0]["usedPct"]), 5)
            self.assertEqual(snap_ag["readAt"], json.loads(out.getvalue())["antigravity"]["readAt"])
            self.assertFalse((project_cache / "antigravity-limit.json").exists())
            self.assertTrue((xdg_cache / "conveyor" / "accounts" / "antigravity-limit.json").exists())

    def test_foreman_streams_survive_scratch_cleanup_without_recounting_agy_resumes(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(sys, "path", sys.path.copy()):
            holders = limit._usage.project_states({}, tmp)
            from pylib.foreman import common, step
            folder = Path(next(iter(holders)), "foreman")
            folder.mkdir(parents=True)
            driver = mock.Mock(cli="opencode", model="example")
            driver.inspect.side_effect = lambda argv, cwd, env: {
                "authenticated": True, "deny_all": True, "tools": [], "cwd": cwd, "env": env}
            events = [{"type": "step_finish", "part": {"tokens": {"input": 4, "output": 6}, "cost": 0.2}}]
            # A base holding only the last delta overcharges the third turn.
            for count in (100, 150, 200):
                events.append({"event": "result", "result": {"status": "SUCCESS", "conversation_id": "abc",
                               "usage": {"input_tokens": count, "cache_read_tokens": 30, "output_tokens": 5}}})
            with mock.patch.object(common, "FD", str(folder)), mock.patch.object(step.client, "profile", return_value={}), \
                    mock.patch.object(step.client, "scratch_root", return_value=tmp), mock.patch.object(step, "_child") as child:
                for event in events:
                    child.return_value = json.dumps(event).encode()
                    step._run(driver, [], "prompt")
                    driver.cli, driver.model = "antigravity", "gemini-4-neon"
            row = limit._requests.outside_cost([], {}, tmp, 0, float("inf"), holders, None)["Foreman"]
            self.assertEqual(row["tokens"], 185)
            self.assertAlmostEqual(row["usd"], 0.2 + limit.price([0, "gemini-4-neon", 170, 0, 0, 30, 5]))

    def test_plan_ledger_includes_safety_tokens_without_cache_reads(self):
        with tempfile.TemporaryDirectory() as tmp:
            part = {"usage": {"input": 1000, "write": 4, "read": 9000, "output": 10}}
            step = {"tokens": {"codex": 1100}, "stats": {"approvals": {"parts": [part]}}}
            entry = {"time": limit.iso(MIDWEEK_NOW), "step": step, "usd": 0.1}
            Path(tmp, "spend.jsonl").write_text(json.dumps(entry) + "\n")
            row = limit._requests.ledger_cost([tmp], "spend.jsonl", MIDWEEK_NOW, MIDWEEK_NOW)
            self.assertEqual((row["tokens"], row["usd"]), (2114, 0.1))

    def test_codex_sort_judge_uses_recorded_tokens_without_a_one_hour_write_field(self):
        # The review reader records tokens and a four-part split. Requiring Claude's write1h loses the judge.
        with tempfile.TemporaryDirectory() as tmp:
            step = {"cli": "codex", "tokens": {"codex": 19},
                    "usage": {"input": 10, "write": 2, "read": 500, "output": 7}}
            entry = {"time": limit.iso(MIDWEEK_NOW), "step": step, "usd": 0.1}
            Path(tmp, "heals-spend.jsonl").write_text(json.dumps(entry) + "\n")
            row = limit._requests.ledger_cost([tmp], "heals-spend.jsonl", MIDWEEK_NOW, MIDWEEK_NOW)
            self.assertEqual((row["tokens"], row["usd"]), (19, 0.1))

    def test_remote_foreman_uses_local_session_without_opening_build_host_main(self):
        # Bug: reading the SSH host's stateDir locally can charge an unrelated session to the Foreman.
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"XDG_DATA_HOME": tmp}):
            root = Path(tmp)
            for state, sid in (("local/conveyor/state", "here"), ("remote-state", "away")):
                mark = root / state / "foreman/session"
                mark.parent.mkdir(parents=True)
                mark.write_text(sid)
            host = {"local": False, "ssh": "builder", "stateDir": str(root / "remote-state"),
                    "records": [{"repo": "sample", "main": str(root / "missing")}]}
            self.assertEqual(limit._usage.foreman_sessions(host, str(root / "local")), {"here"})

    def test_unmetered_research_launch_is_not_zero_lane_spend(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            mark = root / "conveyor/state/lanes/research/opencode-unmetered"
            mark.parent.mkdir(parents=True)
            mark.touch()
            os.utime(mark, (MIDWEEK_NOW, MIDWEEK_NOW))
            for folder in ("projects", "sessions"):
                (root / folder).mkdir()
            host = root / "host.json"
            host.write_text(json.dumps({"records": [{"repo": "a", "main": str(root / "first")},
                                                     {"repo": "b", "main": tmp}],
                                        "foreman": {"groups": [["a", "b"]]}}))
            env = {"PP_HOST": str(host), "CONVEYOR_SCRATCH": tmp, "CONVEYOR_CODEX_REVIEW_HOME": tmp, "XDG_DATA_HOME": tmp}
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, root, root / "projects", root / "sessions", [tmp], env)
            self.assertIsNone(out["outside"]["Lanes"]["tokens"])
            self.assertIsNone(out["outside"]["Lanes"]["usd"])
            self.assertTrue(out["outside"]["Lanes"]["unmetered"])
            # An ended session must not leave every later day unknown.
            _, later = _run_build("missing", root / "usage", MIDWEEK_NOW + limit.DAY, root,
                                  root / "projects", root / "sessions", [tmp], env)
            self.assertFalse(later["outside"]["Lanes"].get("unmetered"))

    def test_unmetered_lane_does_not_hide_codex_read_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            mark = root / "conveyor/state/lanes/research/antigravity-unmetered"
            mark.parent.mkdir(parents=True)
            mark.touch()
            log = root / "sessions/rollout-denied.jsonl"
            log.parent.mkdir()
            log.touch()
            for path in (mark, log):
                os.utime(path, (MIDWEEK_NOW, MIDWEEK_NOW))
            env = {"PP_HOST": "", "CONVEYOR_SCRATCH": tmp, "CONVEYOR_CODEX_REVIEW_HOME": tmp, "XDG_DATA_HOME": tmp}

            def deny_log(path, *args, **kwargs):
                if path == str(log):
                    raise PermissionError(13, "denied", path)
                return open(path, *args, **kwargs)

            with mock.patch.object(limit._requests, "open", deny_log, create=True):
                _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, root, root / "projects", log.parent, [tmp], env)
            self.assertTrue(out["outside"]["Lanes"]["unmetered"])
            self.assertTrue(out["outside"]["Foreman"]["partial"])

    def test_unused_cli_does_not_warn_about_unread_sessions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            projects = root / "projects"
            projects.mkdir()
            env = {"PP_HOST": "", "CONVEYOR_SCRATCH": tmp, "CONVEYOR_CODEX_REVIEW_HOME": tmp + "/review", "XDG_DATA_HOME": tmp}

            def build(folder, now=MIDWEEK_NOW):
                return _run_build("missing", root / "usage", now, root, folder, root / "sessions", [tmp], env)[1]

            # Without Codex, Cost warned about unread requests even on an idle Claude-only machine.
            idle = build(projects, MIDWEEK_NOW - 1)["machineToday"]
            self.assertEqual(idle["requests"], 0)
            self.assertTrue(idle["complete"])
            log = projects / "sessions.jsonl"
            log.write_text(_claude_line(MIDWEEK_NOW, "only", tmp))
            os.utime(log, (MIDWEEK_NOW, MIDWEEK_NOW))
            out = build(projects)
            self.assertEqual(out["today"]["requests"], 1)
            self.assertEqual(out["machineToday"]["requests"], 1)
            self.assertTrue(out["machineToday"]["complete"])
            self.assertFalse(out["outside"]["Foreman"]["partial"])
            # A missing Claude folder is harmless too, but a non-directory still signals a failed read.
            for folder, partial in ((root / "absent", False), (log, True)):
                out = build(folder)
                self.assertEqual(out["outside"]["Foreman"]["partial"], partial)
                self.assertEqual(out["machineToday"]["complete"], not partial)

    def test_outside_sessions_are_priced_separately_from_cards_and_personal_work(self):
        # Bug: the project filter lost lanes and temporary worktrees, and the machine total included personal work.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo, projects, sessions = root / "repo", root / "projects", root / "sessions"
            mark = repo / "conveyor/state/foreman/session"
            for folder in (mark.parent, projects, sessions):
                folder.mkdir(parents=True)
            # A takeover dropped former sessions, and Codex rollouts use the native ID, not the mark.
            sid = "fm-codex-" + "a" * 32
            native = "01234567-89ab-cdef-0123-456789abcdef"
            mark.write_text(sid)
            mark.with_name("former").write_text("foreman-1 off told\n")
            mark.with_name("client.json").write_text(json.dumps({"cli": "codex", "mark": sid, "nativeId": native, "root": str(repo)}))
            host = root / "host.json"
            host.write_text(json.dumps({"records": [{"main": str(repo), "lanes": {"fast": {"worktree": str(root / "lane")}}}]}))
            now = MIDWEEK_NOW
            log = projects / "sessions.jsonl"
            log.write_text(_claude_line(now, "fm", str(repo), "foreman-1")
                           + _claude_line(now, "lane", str(root / "lane/src"))
                           + _claude_line(now, "personal", str(repo))
                           + _claude_line(now, "card", str(root / "lane/c20260101T000000-r-1")))
            request = json.loads(_codex_usage_line(now, "fm-codex"))
            request["payload"]["usage"]["cache_write_input_tokens"] = 10
            # The Foreman has a private CODEX_HOME. The normal account folder stays empty.
            private = mark.parent / "clients/codex/.codex/sessions"
            private.mkdir(parents=True)
            cx = private / f"rollout-2026-01-01T00-00-00-{native}.jsonl"
            cx.write_text(json.dumps({"type": "session_meta", "payload": {"cwd": str(root / "plans/abcdef123456.review1")}}) + "\n"
                          + json.dumps({"type": "event_msg", "payload": {"type": "thread_settings_applied",
                                        "thread_settings": {"model": "gpt-6.1-sol", "service_tier": "default"}}}) + "\n"
                          + json.dumps(request) + "\n")
            for path in (cx, log):
                os.utime(path, (now, now))
            _, out = _run_build("missing", root / "usage", now, root, projects, sessions, [str(repo)],
                                {"PP_HOST": str(host), "CONVEYOR_SCRATCH": tmp, "CONVEYOR_CODEX_REVIEW_HOME": tmp + "/review"})
            self.assertEqual(out["today"]["requests"], 2)
            # Cost lost other working folders and the private Foreman when it used the strip's project total.
            self.assertEqual(out["machineToday"]["requests"], 5)
            self.assertGreater(out["machineToday"]["spentUsd"], out["today"]["spentUsd"])
            self.assertEqual({k: v["tokens"] for k, v in out["outside"].items()},
                             {"Foreman": 340, "Lanes": 150})
            for group in out["outside"].values():
                self.assertGreater(group["usd"], 0)

    def test_card_only_rollout_is_missing_from_spend_and_limits_without_the_engine_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cards = root / "conveyor" / "codex" / "sessions"
            cards.mkdir(parents=True)
            user = root / "user"
            user.mkdir()
            (user / "auth.json").write_text('{"auth_mode":"chatgpt"}')
            now = MIDWEEK_NOW
            log = cards / "card.jsonl"
            log.write_text(_codex_usage_line(now - 60, "card") + _codex_limit_line(now - 60, 18, now + limit.DAY))
            os.utime(log, (now - 60, now - 60))
            env = {"XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": str(root / "review")}
            with mock.patch.dict(os.environ, env):
                sessions = str(user / "sessions")
                self.assertTrue(limit.codex_subscription(sessions))
                self.assertEqual(limit.codex(sessions, now)["usedPct"], 18)
                rows = limit.codex_requests(limit.codex_sources(sessions), str(root / "cache.json"), now - limit.DAY, now, [])
                self.assertEqual(len(rows), 1)

    def test_build_parses_request_caches_and_codex_rows_once_and_keeps_codex_history(self):
        # Bug: one build() call re-parsed limit-requests.json and codex-requests.json for each helper call
        # and evaluated codex_row() twice per valid token_usage_record line.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache, projects, sessions = root / "cache", root / "projects", root / "codex-sessions"
            repo, review_home, scratch = root / "repo", root / "codex-review", root / "scratch"
            for d in (cache, projects / "p1", sessions, repo, review_home, scratch):
                d.mkdir(parents=True)
            now = MIDWEEK_NOW
            usage = cache / "usage.json"
            usage.write_text(json.dumps({"seven_day": {"utilization": 25, "resets_at": limit.iso(now + 2 * limit.DAY)}}))
            os.utime(usage, (now, now))
            (root / "billing.json").write_text(json.dumps({"billing": "api", "weeklyLimitUsd": 500}))
            claude_log = projects / "p1" / "sess.jsonl"
            claude_log.write_text(_claude_line(now - 60, "req-1", str(repo)))
            os.utime(claude_log, (now - 60, now - 60))
            codex_log = sessions / "cx1.jsonl"
            codex_log.write_text(
                json.dumps({"type": "session_meta", "payload": {"cwd": str(repo)}}) + "\n"
                + json.dumps({"type": "event_msg", "payload": {"type": "thread_settings_applied",
                              "thread_settings": {"model": "gpt-6.1-sol", "service_tier": "default"}}}) + "\n"
                + _codex_usage_line(now - 120, "resp-1")
                + _codex_usage_line(now - 60, "resp-2")
                + json.dumps({"type": "token_usage_record", "timestamp": limit.iso(now - 30), "payload": {}}) + "\n"
                + _codex_limit_line(now - 60, 18.0, now + 3 * limit.DAY)
            )
            os.utime(codex_log, (now - 30, now - 30))
            claude_cache, codex_cache = cache / "limit-requests.json", cache / "codex-requests.json"
            claude_cache.write_text(json.dumps({"version": 8, "offsets": {}, "requests": {}, "cwd": {}, "session": {},
                                                "side": {}, "unread": [], "complete": True,
                                                "covered": [now - limit.WEEK, now - 600], "cycle": now - 600}))
            codex_cache.write_text(json.dumps({"version": 6, "files": {}, "requests": {}, "cwd": {}, "session": {},
                                               "unread": [], "complete": True,
                                               "covered": [now - limit.WEEK, now - 600], "cycle": now - 600}))
            env = {"CONVEYOR_CODEX_REVIEW_HOME": str(review_home), "CONVEYOR_SCRATCH": str(scratch)}
            codex_row_calls = []
            real_codex_row = limit.codex_row

            def counting_codex_row(r, model, tier):
                codex_row_calls.append(r.get("payload", {}).get("response_id"))
                return real_codex_row(r, model, tier)

            with _count_cache_parses(claude_cache, codex_cache) as parses, \
                 mock.patch.object(limit, "codex_row", side_effect=counting_codex_row):
                rc, out = _run_build("fresh", usage, now, cache, projects, sessions, [str(repo)], env)
            self.assertEqual(rc, 0)
            self.assertEqual(parses, {str(claude_cache): 1, str(codex_cache): 1})
            self.assertEqual(codex_row_calls, ["resp-1", "resp-2", None])
            self.assertEqual(out["requests"], 1)
            self.assertEqual(out["api"]["requests"], 4)
            self.assertEqual(out["today"]["requests"], 4)
            self.assertEqual(out["codex"]["history"], [{"at": limit.iso(now - 60), "pct": 18.0}])
            # A later build keeps earlier codex_history() observations persisted on disk.
            with open(codex_log, "a") as f:
                f.write(_codex_limit_line(now + 30, 22.0, now + 3 * limit.DAY))
            os.utime(codex_log, (now + 30, now + 30))
            _, out2 = _run_build("fresh", usage, now + 60, cache, projects, sessions, [str(repo)], env)
            self.assertEqual(out2["codex"]["history"],
                             [{"at": limit.iso(now - 60), "pct": 18.0}, {"at": limit.iso(now + 30), "pct": 22.0}])
            self.assertEqual(len((cache / "codex-limit-history.jsonl").read_text().splitlines()), 2)

    def test_cache_writes_skips_card_attribution_outside_day_filter_with_parity(self):
        # Bug: cache_writes() ran card_of() attribution on every row before filtering to the active 24 h window.
        now = MIDWEEK_NOW
        card_a = "c20261215T010204-repo-12"
        card_b = "c20261215T010205-repo-13"
        old_folder_1 = "/tmp/cards/c20261214T010203-repo-10"
        old_folder_2 = "/tmp/cards/c20261215T010203-repo-11"
        missing_folder = f"/tmp/cards/{card_b}"
        zero_folder = "/tmp/cards/c20261215T010206-repo-14"
        in_day_folder = f"/tmp/cards/{card_a}"
        advisor = [now - 3600, "claude-opus-5-5", 10, 40, 10, 5, 20]
        rows = [
            [now - 2 * limit.DAY, "claude-sonnet-5-5", 10, 500, 0, 5, 10],         # 48 h old: excluded
            [now - limit.DAY - 1, "claude-sonnet-5-5", 10, 400, 0, 5, 10],         # 24 h + 1 s old: excluded
            [now - limit.DAY, "claude-sonnet-5-5", 10, 100, 20, 5, 10],            # exact 24 h boundary: included
            [now - 3600, "claude-sonnet-5-5", 10, 50, 30, 5, 10, advisor],         # in-day + advisor call: included
            [now - 1800, "claude-sonnet-5-5", None, 200, 0, 5, 10],                # unknown input count: excluded
            [now - 600, "claude-sonnet-5-5", 10, 70, 5, 5, 10],                    # non-card folder: counted in total only
            [now - 300, "claude-sonnet-5-5", 10, 0, 0, 5, 10],                     # zero cache writes: no card entry
        ]
        places = [
            (old_folder_1, "s0"), (old_folder_2, "s1"), (in_day_folder, "s2"),
            (in_day_folder, "s2"), (missing_folder, "s4"), ("/tmp/other", "s5"), (zero_folder, "s6"),
        ]
        seen_folders = []
        real_card_of = limit.card_of

        def tracking_card_of(folder):
            seen_folders.append(folder)
            return real_card_of(folder)

        with mock.patch.object(limit, "card_of", side_effect=tracking_card_of):
            got = limit.cache_writes(rows, now, places)
        self.assertNotIn(old_folder_1, seen_folders)
        self.assertNotIn(old_folder_2, seen_folders)
        self.assertNotIn(missing_folder, seen_folders)
        self.assertEqual(got, {
            "write": 260,
            "write1h": 65,
            "cards": [
                {"card": card_a, "model": "claude-sonnet-5-5", "first": now - limit.DAY, "last": now - 3600,
                 "write": 150, "write1h": 50},
                {"card": card_a, "model": "claude-opus-5-5", "first": now - 3600, "last": now - 3600,
                 "write": 40, "write1h": 10},
            ],
        })
        self.assertIsNone(limit.cache_writes(None, now, places))
        self.assertEqual(limit.cache_writes(rows, now, None), {"write": 260, "write1h": 65, "cards": []})

    def test_cache_reuse_preserves_schema_upgrade_and_coverage_extension(self):
        # Bug: reusing an in-memory request cache across build() helpers could skip schema upgrades
        # (Claude v7 -> v9, Codex v5 -> v6) or falsely reuse a narrower subscription coverage window for API week.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache, projects, sessions = root / "cache", root / "projects", root / "codex-sessions"
            review_home, scratch = root / "codex-review", root / "scratch"
            for d in (cache, projects / "p1", sessions, review_home, scratch):
                d.mkdir(parents=True)
            now = MIDWEEK_NOW
            monday = limit.epoch(limit.api_week(None, None, now)["windowStart"])
            usage = cache / "usage.json"
            # Subscription window starts 12 h ago while API Monday is >72 h earlier: Call 2 must extend coverage.
            usage.write_text(json.dumps({"seven_day": {"utilization": 10, "resets_at": limit.iso(now + 6 * limit.DAY + 43200)}}))
            os.utime(usage, (now, now))
            (root / "billing.json").write_text(json.dumps({"billing": "api", "weeklyLimitUsd": 500}))
            env = {"CONVEYOR_CODEX_REVIEW_HOME": str(review_home), "CONVEYOR_SCRATCH": str(scratch)}
            old_log = projects / "p1" / "mon.jsonl"
            old_log.write_text(_claude_line(monday + 60, "req-mon", "/tmp/work"))
            os.utime(old_log, (monday + 60, monday + 60))
            cur_log = projects / "p1" / "now.jsonl"
            line1 = _claude_line(now - 120, "req-now1", "/tmp/work")
            cur_log.write_text(line1)
            os.utime(cur_log, (now - 120, now - 120))
            cx_log = sessions / "cx.jsonl"
            cx_log.write_text(
                json.dumps({"type": "turn_context", "payload": {"model": "gpt-6.1-sol"}}) + "\n"
                + _codex_usage_line(now - 90, "cx-1")
            )
            os.utime(cx_log, (now - 90, now - 90))
            claude_cache, codex_cache = cache / "limit-requests.json", cache / "codex-requests.json"
            claude_cache.write_text(json.dumps({"version": 7, "offsets": {str(cur_log): len(line1)}, "requests": {},
                                                "cwd": {}, "session": {}, "side": {}, "unread": [], "complete": True,
                                                "covered": [monday, now], "cycle": now}))
            codex_cache.write_text(json.dumps({"version": 5, "files": {str(cx_log): [9999, "gpt-6.1-sol", None, None]},
                                               "requests": {}, "cwd": {}, "session": {}, "unread": [], "complete": True,
                                               "covered": [monday, now], "cycle": now}))
            with _count_cache_parses(claude_cache, codex_cache) as parses:
                _, out = _run_build("fresh", usage, now, cache, projects, sessions, None, env)
            self.assertEqual(parses, {str(claude_cache): 1, str(codex_cache): 1})
            self.assertEqual(out["requests"], 1)  # only req-now1 in the 12 h subscription window
            self.assertEqual(out["api"]["requests"], 3)  # req-mon + req-now1 + cx-1 after coverage extended to monday
            saved = json.loads(claude_cache.read_text())
            self.assertEqual(saved["version"], 9)
            self.assertNotIn("side", saved)
            self.assertEqual(saved["covered"][0], monday)
            self.assertEqual(saved["offsets"][str(cur_log)], len(line1))
            self.assertEqual(json.loads(codex_cache.read_text())["version"], 6)

            # Dropping the v8 side map must not replay the transcripts.
            saved.update(version=8, side={key: False for key in saved["requests"]})
            claude_cache.write_text(json.dumps(saved))
            with mock.patch.object(limit._usage, "request_row", wraps=limit.request_row) as parse:
                _, upgraded = _run_build("fresh", usage, now + 60, cache, projects, sessions, None, env)
            parse.assert_not_called()
            self.assertEqual(upgraded["api"]["requests"], 3)
            self.assertNotIn("side", json.loads(claude_cache.read_text()))

            # Idle cycles rewrote both caches. Skipping the write must still serve later helpers from memory.
            readers = limit._requests
            with readers.request_cache_scope() as memo, mock.patch.object(readers, "_save_cache") as save:
                stamp = now + 120
                self.assertEqual(len(readers.requests(projects, claude_cache, monday, stamp)), 2)
                self.assertEqual(len(readers.codex_requests([sessions], codex_cache, monday, stamp)), 1)
                save.assert_not_called()
                for path in (claude_cache, codex_cache):
                    self.assertTrue(readers.reuses(memo[str(path)], monday, stamp))
                    self.assertEqual(memo[str(path)]["covered"], [monday, stamp])
                # Moving the start earlier changes coverage even with no additional rows.
                readers.requests(projects, claude_cache, monday - 1, stamp)
                save.assert_called_once()
                self.assertEqual(save.call_args.args[1]["covered"], [monday - 1, stamp])

    def test_cache_reuse_preserves_expiration_and_offset_handling(self):
        # Bug: reusing the request cache across build() helpers could retain expired >2-week rows,
        # fail to advance offsets on appended lines, or miss truncation resets when a file shrinks.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache, projects, scratch = root / "cache", root / "projects", root / "scratch"
            for d in (cache, projects / "p1", scratch):
                d.mkdir(parents=True)
            now = MIDWEEK_NOW
            usage = cache / "usage.json"
            usage.write_text(json.dumps({"seven_day": {"utilization": 10, "resets_at": limit.iso(now + 5 * limit.DAY)}}))
            os.utime(usage, (now, now))
            env = {"CONVEYOR_SCRATCH": str(scratch)}
            cur_log = projects / "p1" / "now.jsonl"
            line1 = _claude_line(now - 120, "req-now1", "/tmp/work")
            cur_log.write_text(line1)
            os.utime(cur_log, (now - 120, now - 120))
            rewritten = projects / "p1" / "shrunk.jsonl"
            long_line = _claude_line(now - 180, "req-long-original-id", "/tmp/work/long/path", sess="session-long")
            rewritten.write_text(long_line)
            os.utime(rewritten, (now - 180, now - 180))
            claude_cache = cache / "limit-requests.json"
            _run_build("fresh", usage, now, cache, projects, None, None, env)
            saved = json.loads(claude_cache.read_text())
            saved["requests"]["req-expired"] = [now - 2 * limit.WEEK - 10, "claude-sonnet-5-5", 10, 0, 0, 0, 10]
            saved["cwd"]["req-expired"], saved["session"]["req-expired"] = "/tmp/work", "s0"
            claude_cache.write_text(json.dumps(saved))
            line2 = _claude_line(now + 30, "req-now2", "/tmp/work")
            with open(cur_log, "a") as f:
                f.write(line2)
            os.utime(cur_log, (now + 30, now + 30))
            short_line = _claude_line(now + 20, "r", "/tmp/w", sess="s", inp=1, w5=0, w1=0, read=0, out=1)
            self.assertLess(len(short_line), saved["offsets"][str(rewritten)])
            rewritten.write_text(short_line)
            os.utime(rewritten, (now + 20, now + 20))
            with _count_cache_parses(claude_cache) as parses:
                _, out = _run_build("fresh", usage, now + 60, cache, projects, None, None, env)
            self.assertEqual(parses[str(claude_cache)], 1)
            saved2 = json.loads(claude_cache.read_text())
            self.assertNotIn("req-expired", saved2["requests"])
            self.assertEqual(set(saved2["requests"]), {"req-now1", "req-long-original-id", "req-now2", "r"})
            self.assertEqual(saved2["offsets"][str(cur_log)], len(line1) + len(line2))
            self.assertEqual(saved2["offsets"][str(rewritten)], len(short_line))
            self.assertEqual(out["requests"], 4)

    def test_cache_reuse_preserves_unread_paths_deletions_and_completeness(self):
        # Bug: reusing an incomplete request cache in build() could mark it complete or lose unread paths
        # before the unread path is read or deleted, or lose cached rows when a read file is deleted.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache, projects, scratch = root / "cache", root / "projects", root / "scratch"
            for d in (cache, projects / "p1", scratch):
                d.mkdir(parents=True)
            now = MIDWEEK_NOW
            usage = cache / "usage.json"
            usage.write_text(json.dumps({"seven_day": {"utilization": 15, "resets_at": limit.iso(now + 6 * limit.DAY)}}))
            os.utime(usage, (now, now))
            env = {"CONVEYOR_SCRATCH": str(scratch)}
            ghost = projects / "p1" / "ghost.jsonl"
            ghost.write_text("")
            os.utime(ghost, (now - 3 * limit.DAY, now - 3 * limit.DAY))
            ephemeral = projects / "p1" / "ephemeral.jsonl"
            ephemeral.write_text(_claude_line(now - 60, "req-keep", "/tmp/work"))
            os.utime(ephemeral, (now - 60, now - 60))
            claude_cache = cache / "limit-requests.json"
            claude_cache.write_text(json.dumps({
                "version": 8, "offsets": {}, "requests": {}, "cwd": {}, "session": {}, "side": {},
                "unread": [str(ghost)], "complete": False, "covered": [now - limit.DAY, now - 120], "cycle": now - 120,
            }))
            with _count_cache_parses(claude_cache) as parses:
                _run_build("fresh", usage, now, cache, projects, None, None, env)
            self.assertEqual(parses[str(claude_cache)], 1)
            saved = json.loads(claude_cache.read_text())
            self.assertEqual(saved["unread"], [str(ghost)])
            self.assertFalse(saved["complete"])
            self.assertIn("req-keep", saved["requests"])
            # Deleting both files clears the unread path (complete becomes True) and drops ephemeral's offset
            # while keeping its already-cached request row.
            ghost.unlink()
            ephemeral.unlink()
            with _count_cache_parses(claude_cache) as parses2:
                _, out2 = _run_build("fresh", usage, now + 60, cache, projects, None, None, env)
            self.assertEqual(parses2[str(claude_cache)], 1)
            saved2 = json.loads(claude_cache.read_text())
            self.assertEqual(saved2["unread"], [])
            self.assertTrue(saved2["complete"])
            self.assertNotIn(str(ephemeral), saved2["offsets"])
            self.assertIn("req-keep", saved2["requests"])
            self.assertEqual(out2["requests"], 1)


ZERO_USAGE = {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 0}


class CardCostsZeroToken(unittest.TestCase):
    def test_zero_token_rejected_steps_price_at_zero_and_stay_out_of_seen(self):
        # Bug: rejected/misspelled model slugs with all-zero usage and no unread error stayed unpriced
        # and entered part["seen"], causing false Needs You -> Models with no price alerts.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        since = "2026-12-01T00:00:00Z"
        steps = [
            {"step": "split", "model": "bad-slug", "time": "2026-12-19T10:00:00Z", "usage": dict(ZERO_USAGE)},
            {"step": "build", "model": "bad-bymodel", "time": "2026-12-19T10:01:00Z", "usage": dict(ZERO_USAGE),
             "stats": {"byModel": {"bad-bymodel": dict(ZERO_USAGE)}}},
            {"step": "review", "model": "opencode:vendor/bad", "time": "2026-12-19T10:02:00Z", "usage": dict(ZERO_USAGE)},
            {"step": "judge", "model": "claude-opus-5-5", "time": "2026-12-19T10:03:00Z", "usage": dict(ZERO_USAGE)},
        ]
        out = board.card_costs({"since": since, "cards": [{"steps": steps}]})
        got = out["cards"][0]["steps"]
        for s in got:
            self.assertEqual(s["usd"], 0, f"expected $0 for {s['model']}")
            self.assertNotIn("unpriced", s)
        self.assertEqual(out["cards"][0]["usd"], 0)
        # Known zero-token step keeps pricedAs/pricedBy so metrics.py/metrics.jq do not count it as leftOut.
        self.assertEqual(got[3]["pricedAs"], "claude-opus-5-5")
        self.assertEqual(got[3]["pricedBy"], {"claude-opus-5-5": {"usd": 0.0, "tokens": 0}})
        self.assertEqual(out["seen"], [])

    def test_nonzero_unread_and_positive_cost_steps_keep_unpriced_and_seen_behavior(self):
        # Bug: guarding zero-token rejected steps must not hide unknown models that ran tokens,
        # unread steps (which may have consumed tokens), corrupt byModel counts, or OpenCode fees.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        since = "2026-12-01T00:00:00Z"
        steps = [
            {"step": "build", "model": "unknown-used", "time": "2026-12-19T10:00:00Z",
             "usage": {**ZERO_USAGE, "input": 100}},
            {"step": "review", "model": "unknown-unread", "time": "2026-12-19T10:01:00Z",
             "unread": "truncated", "usage": dict(ZERO_USAGE)},
            {"step": "fix", "model": "claude-opus-5-5", "time": "2026-12-19T10:02:00Z",
             "usage": dict(ZERO_USAGE), "stats": {"byModel": {"unknown-bymodel": {**ZERO_USAGE, "input": 50}}}},
            {"step": "judge", "model": "opencode:vendor/fee", "time": "2026-12-19T10:03:00Z",
             "usage": {**ZERO_USAGE, "cost": 0.05}},
            {"step": "build", "model": "claude-opus-5-5", "time": "2026-12-19T10:04:00Z",
             "usage": {**ZERO_USAGE, "input": 10},
             "alsoUsed": [{"model": "rejected-retry", "usage": dict(ZERO_USAGE)}]},
            {"step": "build", "model": "unknown-corrupt", "time": "2026-12-19T10:05:00Z",
             "usage": dict(ZERO_USAGE), "stats": {"byModel": {"unknown-corrupt": {"input": "bad"}}}},
        ]
        out = board.card_costs({"since": since, "cards": [{"steps": steps}]})
        got = out["cards"][0]["steps"]
        self.assertIsNone(got[0]["usd"])
        self.assertIn("no price for its model: unknown-used", got[0]["unpriced"])
        self.assertIsNone(got[1]["usd"])
        self.assertIn("could not be read", got[1]["unpriced"])
        self.assertIsNone(got[2]["usd"])
        self.assertIn("unknown-bymodel", got[2]["unpriced"])
        self.assertEqual(got[3]["usd"], 0.05)
        self.assertNotIn("unpriced", got[3])
        self.assertIsNotNone(got[4]["usd"])
        self.assertIsNone(got[5]["usd"])
        self.assertIn("unknown-corrupt", got[5]["unpriced"])
        seen = {x["model"]: x for x in out["seen"]}
        self.assertEqual(set(seen), {"unknown-used", "unknown-unread", "unknown-bymodel",
                                     "opencode:vendor/fee", "claude-opus-5-5", "unknown-corrupt"})
        for m in ("unknown-used", "unknown-unread", "unknown-bymodel", "unknown-corrupt"):
            self.assertIsNone(seen[m]["as"])
        self.assertNotIn("rejected-retry", seen)

    def test_work_cost_live_zero_stays_unknown(self):
        # Bug: a running live session with live.zero=True must stay unpriced (state: unknown), not $0.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        out = board.work_cost({"steps": [], "live": {"step": "build", "model": "bad-slug", "zero": True, "usage": dict(ZERO_USAGE)}})
        self.assertIsNone(out["usd"])
        self.assertEqual(out["state"], "unknown")
        self.assertEqual(out["unpriced"], 1)

    def test_step_that_ran_no_model_prices_at_zero_and_with_model_stays_unpriced(self):
        # Bug #3892: a whole-feature review that failed before any model ran (tokens 0, no model, no usage)
        # stayed unpriced ("no token split recorded") for 7 days instead of pricing at $0.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        since = "2026-12-01T00:00:00Z"
        zero_tk = {"claude": 0, "codex": 0}
        steps = [
            {"step": "whole", "time": "2026-12-20T13:41:59Z", "tokens": dict(zero_tk)},
            {"step": "whole", "time": "2026-12-20T13:42:00Z", "tokens": dict(zero_tk), "ran": False},
            {"step": "whole", "time": "2026-12-20T13:42:01Z", "tokens": dict(zero_tk), "model": "claude-opus-5-5"},
            {"step": "whole", "time": "2026-12-20T13:42:02Z", "tokens": {"claude": 1, "codex": 0}},
            {"step": "whole", "time": "2026-12-20T13:42:03Z", "tokens": dict(zero_tk),
             "stats": {"byModel": {"claude-opus-5-5": {"input": 0}}}},
            {"step": "whole", "time": "2026-12-20T13:42:04Z", "tokens": dict(zero_tk),
             "stats": {"byModel": {"<synthetic>": {"input": 0}}}},
            {"step": "whole", "time": "2026-12-20T13:42:05Z", "tokens": dict(zero_tk),
             "stats": {"models": ["m1", "m2"]}},
            {"step": "whole", "time": "2026-12-20T13:42:06Z"},
            {"step": "whole", "time": "2026-12-20T13:42:07Z", "tokens": dict(zero_tk), "ran": 0, "model": "claude-opus-5-5"},
            {"step": "whole", "time": "2026-12-20T13:42:08Z", "tokens": dict(zero_tk), "unread": "truncated"},
        ]
        out = board.card_costs({"since": since, "cards": [{"steps": steps, "models": {"claude": "claude-opus-5-5"},
                                                           "live": {"step": "build", "tokens": dict(zero_tk)}}]})
        got = out["cards"][0]["steps"]
        for i in (0, 1, 5):
            with self.subTest(i=i):
                self.assertEqual(got[i]["usd"], 0)
                self.assertNotIn("unpriced", got[i])
        for i in (2, 3, 4, 6, 7, 8, 9):
            with self.subTest(i=i):
                self.assertIsNone(got[i]["usd"])
                self.assertIn("unpriced", got[i])
        self.assertIsNone(out["cards"][0]["live"]["usd"])


class Python39Compat(unittest.TestCase):
    def test_epoch_accepts_z_without_py311_fromisoformat(self):
        # Bug: epoch() dropped .replace("Z", "+00:00"), so Python 3.9/3.10 fromisoformat() rejected Z stamps as None.
        import datetime as real_dt

        class Py39DateTime(real_dt.datetime):
            @classmethod
            def fromisoformat(cls, text):
                if text.endswith("Z"):
                    raise ValueError(f"Invalid isoformat string: {text!r}")
                return real_dt.datetime.fromisoformat(text)

        want = limit.epoch("2026-12-01T00:00:00+00:00")
        with mock.patch.object(limit, "datetime", Py39DateTime):
            self.assertEqual(limit.epoch("2026-12-01T00:00:00Z"), want)

    def test_facade_patch_reaches_all_limit_owners(self):
        # Bug: _OWNERS kept only the last module holding a shared name, so patching limit.datetime missed _usage and _pricing.
        sentinel = object()
        with mock.patch.object(limit, "datetime", sentinel):
            self.assertIs(limit._usage.datetime, sentinel)
            self.assertIs(limit._pricing.datetime, sentinel)
            self.assertIs(limit._requests.datetime, sentinel)


if __name__ == "__main__":
    unittest.main()
