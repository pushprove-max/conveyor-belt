# SPDX-License-Identifier: Apache-2.0
"""Direct CLI limit probe tests (Codex app-server, Claude rate_limit_event, Antigravity version gate)
and Python 3.9 / facade-patch compatibility checks for dashboard_limit.py."""
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("dashboard_limit", Path(__file__).parents[1] / "dashboard_limit.py")
limit = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = limit
spec.loader.exec_module(limit)

MIDWEEK_NOW = int(limit.epoch("2027-01-21T15:00:00Z"))


def _codex_limit_line(at, used, resets_at):
    return json.dumps({
        "type": "event_msg", "timestamp": limit.iso(at),
        "payload": {"rate_limits": {"primary": {"window_minutes": 10080, "used_percent": used, "resets_at": resets_at}}},
    }) + "\n"


def _fake_agy_run(version, usage_fn):
    def fake_run(cmd, *args, **kwargs):
        if cmd[1:] == ["--version"]:
            return mock.Mock(returncode=0, stdout=version)
        return usage_fn(cmd, *args, **kwargs)
    return fake_run


def _write_codex_rpc_stub(path, account_reply, rl_reply, delay=0.0):
    # stub: exercises the real stdio JSON-RPC handshake and timeout in codex_app_server()
    script = f"""#!/usr/bin/env python3
import json, sys, time
counter = sys.argv[0] + ".count"
with open(counter, "a") as f:
    f.write("1\\n")
if {delay!r} > 0:
    time.sleep({delay!r})
for line in sys.stdin:
    msg = json.loads(line)
    mid, method = msg.get("id"), msg.get("method")
    if method == "initialize":
        print(json.dumps({{"id": mid, "result": {{}}}}), flush=True)
    elif method == "account/read":
        print(json.dumps({{"id": mid, **({account_reply!r})}}), flush=True)
    elif method == "account/rateLimits/read":
        print(json.dumps({{"id": mid, **({rl_reply!r})}}), flush=True)
"""
    path.write_text(script)
    path.chmod(0o755)
    return str(path)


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


class DirectCliLimits(unittest.TestCase):
    def test_codex_app_server_beats_old_session_and_uses_window_duration(self):
        # Bug it catches (#4511 D1): Codex showed an old session file at 34% instead of the live app-server answer at 35%,
        # and assumed primary is always 7-day instead of checking windowDurationMins.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sessions, cache = root / "codex" / "sessions", root / "cache"
            sessions.mkdir(parents=True)
            now = MIDWEEK_NOW
            old_at = now - 6000
            (sessions / "old.jsonl").write_text(_codex_limit_line(old_at, 34, now + limit.DAY))
            stub = _write_codex_rpc_stub(
                root / "codex-stub.py",
                {"result": {"account": {"type": "chatgpt", "email": "a@example.com"},
                            "workspaceRouting": {"chatgptAccountId": "acct-a"}}},
                {"result": {"accountId": "acct-a", "rateLimits": {
                    "primary": {"usedPercent": 12, "windowDurationMins": 300, "resetsAt": now + 3600},
                    "secondary": {"usedPercent": 35, "windowDurationMins": 10080, "resetsAt": now + limit.DAY},
                }}},
            )
            wall = [now + 25.0]
            real_rpc = limit._probes.codex_app_server

            def timed_rpc(*args, **kwargs):
                res = real_rpc(*args, **kwargs)
                wall[0] += 1.4
                return res

            env = {"XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": str(root / "review")}
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._probes.time, "time", side_effect=lambda: wall[0]), \
                    mock.patch.object(limit._probes, "codex_app_server", side_effect=timed_rpc):
                got = limit.codex(str(sessions), now, cache_dir=str(cache), binary=stub)
                again = limit.codex(str(sessions), now + 60, cache_dir=str(cache), binary=stub)
            # Bug it catches (#4511 E1, E12): must record the wall-clock answer time (now + 26s), not collect start
            # (now) or collect start + probe duration (now + 1s).
            self.assertEqual((got["usedPct"], got["readAt"], got["error"]), (35, limit.iso(now + 26), None))
            self.assertEqual(got["fiveHour"], {"usedPct": 12, "end": limit.iso(now + 3600)})
            self.assertEqual((got["account"], got["accountId"]), ("a@example.com", "acct-a"))
            self.assertEqual(again["readAt"], got["readAt"])
            self.assertEqual(len((root / "codex-stub.py.count").read_text().splitlines()), 1)

    def test_codex_app_server_failure_keeps_session_reading_and_reason(self):
        # Bug it catches (#4511 D2, E2): when codex app-server failed or timed out — even after an earlier probe succeeded
        # and cached 35% — the session file's 34% with its own time or the error reason was lost.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sessions, cache = root / "codex" / "sessions", root / "cache"
            sessions.mkdir(parents=True)
            now = MIDWEEK_NOW
            old_at = now - 6000
            (sessions / "old.jsonl").write_text(_codex_limit_line(old_at, 34, now + limit.DAY))
            ok_stub = _write_codex_rpc_stub(
                root / "codex-ok.py",
                {"result": {"account": {"email": "a@example.com"}}},
                {"result": {"accountId": "acct-a", "rateLimits": {
                    "primary": {"usedPercent": 35, "windowDurationMins": 10080, "resetsAt": now + limit.DAY},
                }}},
            )
            fail_stub = _write_codex_rpc_stub(root / "codex-fail.py", {"result": {}}, {"error": "boom"})
            env = {"XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": str(root / "review")}
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._probes.time, "time", return_value=now + 1):
                first = limit.codex(str(sessions), now, cache_dir=str(cache), binary=ok_stub)
                got = limit.codex(str(sessions), now + limit.ACCOUNT_TTL + 1, cache_dir=str(cache), binary=fail_stub)
            self.assertEqual(first["usedPct"], 35)
            self.assertEqual((got["usedPct"], got["readAt"]), (34, limit.iso(old_at)))
            self.assertIn("boom", got["error"])

    def test_codex_keeps_app_account_on_newer_session_and_reprobes_on_auth_change(self):
        # Bug it catches (#4511 E13, E15): a newer anonymous session file must neither hide a known Codex account
        # (collapsing Board=A and Host=B into one row) nor inherit A's name after auth.json switches to B.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            codex_home = root / "codex"
            sessions, cache = codex_home / "sessions", root / "cache"
            sessions.mkdir(parents=True)
            now = MIDWEEK_NOW
            (codex_home / "auth.json").write_text(json.dumps({"auth_mode": "chatgpt", "tokens": {"account_id": "id-a"}}))
            stub_a = _write_codex_rpc_stub(
                root / "codex-a.py",
                {"result": {"account": {"email": "a@example.com"}}},
                {"result": {"accountId": "id-a", "rateLimits": {
                    "primary": {"usedPercent": 35, "windowDurationMins": 10080, "resetsAt": now + limit.DAY},
                }}},
            )
            stub_b = _write_codex_rpc_stub(
                root / "codex-b.py",
                {"result": {"account": {"email": "b@example.com"}}},
                {"result": {"accountId": "id-b", "rateLimits": {
                    "primary": {"usedPercent": 42, "windowDurationMins": 10080, "resetsAt": now + limit.DAY},
                }}},
            )
            env = {"XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": str(root / "review")}
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._probes.time, "time", return_value=now - 120):
                limit.codex(str(sessions), now - 120, cache_dir=str(cache), binary=stub_a)
                (sessions / "newer.jsonl").write_text(_codex_limit_line(now - 30, 40, now + limit.DAY))
                got_same = limit.codex(str(sessions), now, cache_dir=str(cache), binary=stub_a)
            # Newer session reading beats older cached app-server answer while keeping known account A.
            self.assertEqual((got_same["account"], got_same["accountId"], got_same["usedPct"], got_same["readAt"]),
                             ("a@example.com", "id-a", 40, limit.iso(now - 30)))
            host_b = {"account": "b@example.com", "accountId": "id-b", "usedPct": 42,
                      "resetsAt": limit.iso(now + limit.DAY), "readAt": limit.iso(now - 60)}
            merged = limit.merge_codex_accounts([got_same], [host_b], now)
            self.assertEqual([(r["account"], r["usedPct"]) for r in merged], [("a@example.com", 40), ("b@example.com", 42)])
            # Failed refresh on the SAME auth.json keeps session reading, error, and known account A (still 2 rows).
            fail_same = _write_codex_rpc_stub(root / "codex-fail-same.py", {"result": {}}, {"error": "timeout"})
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._probes.time, "time", return_value=now + limit.ACCOUNT_TTL + 1):
                got_fail_same = limit.codex(str(sessions), now + limit.ACCOUNT_TTL + 1, cache_dir=str(cache), binary=fail_same)
            self.assertEqual((got_fail_same["account"], got_fail_same["accountId"], got_fail_same["usedPct"], got_fail_same["readAt"]),
                             ("a@example.com", "id-a", 40, limit.iso(now - 30)))
            self.assertIn("timeout", got_fail_same["error"])
            merged_fail = limit.merge_codex_accounts([got_fail_same], [host_b], now + limit.ACCOUNT_TTL + 1)
            self.assertEqual([(r["account"], r["usedPct"]) for r in merged_fail], [("a@example.com", 40), ("b@example.com", 42)])
            # Switching auth.json invalidates the cached account A probe instead of keeping A's name or reading.
            (codex_home / "auth.json").write_text(json.dumps({"auth_mode": "chatgpt", "tokens": {"account_id": "id-b"}}))
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._probes.time, "time", return_value=now):
                got_switched = limit.codex(str(sessions), now, cache_dir=str(cache), binary=stub_b)
            self.assertEqual((got_switched["account"], got_switched["accountId"], got_switched["usedPct"]), ("b@example.com", "id-b", 42))
            # If the probe fails right after switching logins, A's old cached reading is never carried over.
            fail_stub = _write_codex_rpc_stub(root / "codex-fail.py", {"result": {}}, {"error": "down"})
            (codex_home / "auth.json").write_text(json.dumps({"auth_mode": "chatgpt", "tokens": {"account_id": "id-c"}}))
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._probes.time, "time", return_value=now + 10):
                got_fail = limit.codex(str(sessions), now + 10, cache_dir=str(cache), binary=fail_stub)
            self.assertEqual((got_fail["usedPct"], got_fail["readAt"]), (40, limit.iso(now - 30)))
            self.assertIsNone(got_fail.get("account"))
            self.assertIn("down", got_fail["error"])

    def test_codex_keyring_login_switch_detects_new_account_without_repolling_same_account(self):
        # Bug it catches (#4511): with keyring storage (no auth.json), both logins had authSig=None so switching
        # A -> B served A until TTL expired. Same account must skip account/rateLimits/read; switched account refreshes.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            codex_home = root / "codex"
            sessions, cache = codex_home / "sessions", root / "cache"
            sessions.mkdir(parents=True)
            (codex_home / "config.toml").write_text('cli_auth_credentials_store = "keyring"\n')
            now = MIDWEEK_NOW
            # stub: logs each RPC method called so the test asserts rateLimits/read is skipped on unchanged login
            def mk_stub(name, email, aid, pct):
                p = root / name
                p.write_text(f"""#!/usr/bin/env python3
import json, sys
log = sys.argv[0] + ".methods"
for line in sys.stdin:
    msg = json.loads(line)
    mid, method = msg.get("id"), msg.get("method")
    with open(log, "a") as f:
        f.write(str(method) + "\\n")
    if method == "initialize":
        print(json.dumps({{"id": mid, "result": {{}}}}), flush=True)
    elif method == "account/read":
        print(json.dumps({{"id": mid, "result": {{"account": {{"email": {email!r}}}, "workspaceRouting": {{"chatgptAccountId": {aid!r}}}}}}}), flush=True)
    elif method == "account/rateLimits/read":
        print(json.dumps({{"id": mid, "result": {{"accountId": {aid!r}, "rateLimits": {{
            "primary": {{"usedPercent": {pct!r}, "windowDurationMins": 10080, "resetsAt": {now + limit.DAY!r}}}
        }}}}}}), flush=True)
""")
                p.chmod(0o755)
                return str(p)
            stub_a = mk_stub("codex-kr-a.py", "a@example.com", "id-a", 35)
            stub_b = mk_stub("codex-kr-b.py", "b@example.com", "id-b", 42)
            env = {"XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": str(root / "review")}
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._probes.time, "time", return_value=now - 120):
                first = limit.codex(str(sessions), now - 120, cache_dir=str(cache), binary=stub_a)
                same = limit.codex(str(sessions), now, cache_dir=str(cache), binary=stub_a)
                switched = limit.codex(str(sessions), now, cache_dir=str(cache), binary=stub_b)
            self.assertEqual((first["account"], first["usedPct"]), ("a@example.com", 35))
            self.assertEqual((same["account"], same["usedPct"]), ("a@example.com", 35))
            rl_calls_a = [m for m in (root / "codex-kr-a.py.methods").read_text().splitlines() if m == "account/rateLimits/read"]
            self.assertEqual(rl_calls_a, ["account/rateLimits/read"])
            self.assertEqual((switched["account"], switched["accountId"], switched["usedPct"]), ("b@example.com", "id-b", 42))

    def test_claude_rate_limit_event_beats_address_for_card_account_only_and_skips_fetch(self):
        # Bug it catches (#4511 D3): card rate_limit_event lines were ignored, leaking HTTP 429s and stale percents;
        # events must stay scoped to the card's own account and preserve active 429 backoff entries.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            main = root / "repo"
            cards = root / "conveyor-cards"
            state = main / "conveyor" / "state"
            acct_a = home / ".claude"
            acct_b = home / ".claude-b"
            cache = root / "cache"
            for d in (main, cards, state, acct_a, acct_b, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({
                "records": [{"repo": "repo", "main": str(main)}],
                "accounts": [{"name": "b", "configDir": str(acct_b)}],
            }))
            (state / "cards.jsonl").write_text(
                json.dumps({"card": "c20261229T000001-repo-1", "step": "worktree", "account": "b"}) + "\n"
                + json.dumps({"card": "c20261229T000002-repo-2", "step": "worktree", "account": "unknown"}) + "\n"
            )
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            ev = lambda u, r, at: json.dumps({"type": "rate_limit_event", "timestamp": limit.iso(at),
                "rate_limit_info": {"unifiedWindows": {"seven_day": {"utilization": u, "resetsAt": r}}}
            }) + "\n"
            out_b = cards / "c20261229T000001-repo-1.out"
            out_b.write_text(ev(0.51, reset, now - 60))
            os.utime(out_b, (now - 60, now - 60))
            out_u = cards / "c20261229T000002-repo-2.out"
            out_u.write_text(ev(0.99, reset, now - 10))
            os.utime(out_u, (now - 10, now - 10))
            cpath_b, _ = limit.account_cache(str(cache), str(acct_b))
            Path(cpath_b).write_text(json.dumps({
                "at": now - 600, "next": now + 3600, "bodyAt": now - 600,
                "body": {"seven_day": {"utilization": 40, "resets_at": limit.iso(reset)}},
                "error": "rate limited (429); retry after 3600 s",
            }))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            usage_fn = mock.Mock(return_value=({"seven_day": {"utilization": 20, "resets_at": limit.iso(reset)}}, None))
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._usage, "usage", usage_fn), \
                    mock.patch.object(limit._usage.time, "time", return_value=now):
                got_b = limit.account_reading(str(cache), str(acct_b), now)
                # Bug it catches (#4511 E18): default fetch() (called by engine LIMIT_CMD) must reuse a fresh card event
                # with its own readAt instead of calling Anthropic.
                buf = io.StringIO()
                with redirect_stdout(buf):
                    rc = limit.main(["dashboard_limit.py", "fetch", str(acct_b), str(cache)])
                got_a = limit.account_reading(str(cache), str(acct_a), now)
            self.assertEqual((got_b["body"]["seven_day"]["utilization"], got_b["bodyAt"]), (51.0, now - 60))
            self.assertEqual(rc, 0)
            fetched_b = json.loads(buf.getvalue())
            self.assertEqual((fetched_b["seven_day"]["utilization"], fetched_b["readAt"]), (51.0, limit.iso(now - 60)))
            self.assertEqual(got_a["body"]["seven_day"]["utilization"], 20)
            self.assertEqual(usage_fn.call_count, 1)
            self.assertEqual(usage_fn.call_args.args[0], str(acct_a))
            kept_b = json.loads(Path(cpath_b).read_text())
            self.assertEqual((kept_b["next"], kept_b["bodyAt"]), (now + 3600, now - 600))

    def test_accounts_shared_row_prefers_newer_card_rate_limit_event(self):
        # Bug it catches (#4511 E3): accounts() returned only the cached shared usage file (40%) even when a newer
        # card rate_limit_event (51%) existed for that account.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards, cache = root / "home", root / "repo", root / "conveyor-cards", root / "cache"
            state, acct = main / "conveyor" / "state", home / ".claude"
            for d in (main, cards, state, acct, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({"records": [{"repo": "repo", "main": str(main)}]}))
            (state / "cards.jsonl").write_text(json.dumps({"card": "c20261229T000001-repo-0", "step": "worktree"}) + "\n")
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            usage_file = cache / "usage.json"
            usage_file.write_text(json.dumps({
                "account": {"folder": str(acct), "email": "a@example.com"},
                "seven_day": {"utilization": 40, "resets_at": limit.iso(reset)},
            }))
            os.utime(usage_file, (now - 120, now - 120))
            # Bug it catches (#4511 E11): real card .events lines date rate_limit_event with `written_at`, not `timestamp`.
            events_a = cards / "c20261229T000001-repo-0.events"
            events_a.write_text(json.dumps({
                "type": "rate_limit_event",
                "rate_limit_info": {
                    "status": "allowed",
                    "resetsAt": int(reset),
                    "rateLimitType": "seven_day",
                    "overageStatus": "rejected",
                    "overageDisabledReason": "org_level_disabled",
                    "isUsingOverage": False,
                    "unifiedWindows": {"seven_day": {"utilization": 0.51, "resetsAt": reset, "status": "allowed"}},
                    "usageScopes": {"others": {"000000000001": {"utilization": 0, "resets_at": int(reset), "at_limit": False}}},
                },
                "uuid": "00000000-0000-0000-0000-000000000001",
                "session_id": "00000000-0000-0000-0000-000000000002",
                "written_at": limit.iso(now - 60).replace("Z", ".260Z"),
            }) + "\n")
            os.utime(events_a, (now - 60, now - 60))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            with mock.patch.dict(os.environ, env):
                rows = limit.accounts(str(cache), now, str(usage_file))
            row = next(r for r in rows if r["folder"] == str(acct))
            self.assertEqual((row["usedPct"], row["readAt"], row["error"]), (51.0, limit.iso(now - 60).replace("Z", ".26Z"), None))

    def test_claude_card_event_preserves_subsecond_timestamp(self):
        # Bug it catches (#4511 E16): truncating written_at to whole seconds made a 12:00:00.260Z card reading
        # lose to an older 12:00:00.100 endpoint answer in account_reading(), and truncating mtime in cached_usage()
        # inverted the reverse comparison.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards, cache = root / "home", root / "repo", root / "conveyor-cards", root / "cache"
            state, acct = main / "conveyor" / "state", home / ".claude"
            for d in (main, cards, state, acct, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({"records": [{"repo": "repo", "main": str(main)}]}))
            (state / "cards.jsonl").write_text(json.dumps({"card": "c20261229T000001-repo-1", "step": "worktree"}) + "\n")
            base = MIDWEEK_NOW
            reset = base + limit.DAY
            out_a = cards / "c20261229T000001-repo-1.out"
            out_a.write_text(json.dumps({
                "type": "rate_limit_event",
                "written_at": limit.iso(base).replace("Z", ".260Z"),
                "rate_limit_info": {"unifiedWindows": {"seven_day": {"utilization": 0.51, "resetsAt": reset}}},
            }) + "\n")
            os.utime(out_a, (base + 0.26, base + 0.26))
            cpath, _ = limit.account_cache(str(cache), str(acct))
            Path(cpath).write_text(json.dumps({
                "at": base + 0.1, "next": base + limit.ACCOUNT_TTL, "bodyAt": base + 0.1,
                "body": {"seven_day": {"utilization": 40, "resets_at": limit.iso(reset)}}, "error": None,
            }))
            usage_file = cache / "usage.json"
            usage_file.write_text(json.dumps({
                "account": {"folder": str(acct), "email": "a@example.com"},
                "seven_day": {"utilization": 60, "resets_at": limit.iso(reset)},
            }))
            os.utime(usage_file, (base + 0.5, base + 0.5))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            with mock.patch.dict(os.environ, env):
                got = limit.account_reading(str(cache), str(acct), base + 10)
                _, cached_at = limit.cached_usage("fresh", str(usage_file))
            self.assertEqual(got["body"]["seven_day"]["utilization"], 51.0)
            self.assertAlmostEqual(got["bodyAt"], base + 0.26, places=3)
            self.assertAlmostEqual(cached_at, base + 0.5, places=3)
            # Bug it catches (#4511 E16): fetch() must preserve subsecond precision so snapshot -> Board comparison keeps 51%.
            Path(cpath).write_text(json.dumps({
                "at": base + 0.1, "next": base + limit.ACCOUNT_TTL, "bodyAt": base + 0.1,
                "body": {"seven_day": {"utilization": 40, "resets_at": limit.iso(reset)}}, "error": None,
            }))
            fetch_buf = io.StringIO()
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._usage.time, "time", return_value=base + 10), \
                    redirect_stdout(fetch_buf):
                self.assertEqual(limit.fetch(str(acct), str(cache)), 0)
            fetched = json.loads(fetch_buf.getvalue())
            self.assertAlmostEqual(limit.epoch(fetched["readAt"]), base + 0.26, places=3)
            self.assertEqual(fetched["seven_day"]["utilization"], 51.0)
            with mock.patch.dict(os.environ, env):
                acct_rows = limit.accounts(str(cache), base + 10)
            acct_row = next(r for r in acct_rows if r["folder"] == str(acct))
            self.assertAlmostEqual(limit.epoch(acct_row["readAt"]), base + 0.26, places=3)
            self.assertEqual(acct_row["usedPct"], 51.0)

    def test_fetch_reuses_fresh_card_event_without_calling_anthropic_and_picks_newer_cache(self):
        # Bug it catches (#4511 E18): when a card emitted a fresh event and the Board cached a newer endpoint answer
        # a second later, default fetch() skipped reuse and called Anthropic again.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards, cache = root / "home", root / "repo", root / "conveyor-cards", root / "cache"
            state, acct = main / "conveyor" / "state", home / ".claude"
            for d in (main, cards, state, acct, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({"records": [{"repo": "repo", "main": str(main)}]}))
            (state / "cards.jsonl").write_text(json.dumps({"card": "c20261229T000001-repo-1", "step": "worktree"}) + "\n")
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            out = cards / "c20261229T000001-repo-1.out"
            out.write_text(json.dumps({
                "type": "rate_limit_event", "written_at": limit.iso(now - 60),
                "rate_limit_info": {"unifiedWindows": {"seven_day": {"utilization": 0.51, "resetsAt": reset}}},
            }) + "\n")
            os.utime(out, (now - 60, now - 60))
            cpath, _ = limit.account_cache(str(cache), str(acct))
            Path(cpath).write_text(json.dumps({
                "at": now - 59, "next": now + 241, "bodyAt": now - 59,
                "body": {"seven_day": {"utilization": 54, "resets_at": limit.iso(reset)}}, "error": None,
            }))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            usage_fn = mock.Mock(side_effect=AssertionError("must not call Anthropic while card event is fresh"))
            buf = io.StringIO()
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._usage, "usage", usage_fn), \
                    mock.patch.object(limit._usage.time, "time", return_value=now), \
                    redirect_stdout(buf):
                rc = limit.fetch(str(acct), str(cache))
            got = json.loads(buf.getvalue())
            self.assertEqual(rc, 0)
            self.assertEqual(usage_fn.call_count, 0)
            self.assertEqual((got["seven_day"]["utilization"], got["readAt"]), (54, limit.iso(now - 59)))

    def test_fetch_ignores_card_event_from_previous_login_in_same_folder(self):
        # Bug it catches (#4511): after switching login A -> B in the same config folder, fetch() must not return
        # A's fresh card event with B's metadata (or B's untagged legacy card event).
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards, cache = root / "home", root / "repo", root / "conveyor-cards", root / "cache"
            state, acct = main / "conveyor" / "state", home / ".claude"
            for d in (main, cards, state, acct, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({"records": [{"repo": "repo", "main": str(main)}]}))
            sig_a = limit._usage._email_sig("a@example.com")
            (home / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "b@example.com"}}))
            (state / "cards.jsonl").write_text(
                json.dumps({"card": "c20261229T000001-repo-1", "step": "worktree", "accountSig": sig_a}) + "\n"
                + json.dumps({"card": "c20261229T000002-repo-2", "step": "worktree"}) + "\n"
            )
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            for cid, pct in (("c20261229T000001-repo-1", 0.91), ("c20261229T000002-repo-2", 0.92)):
                out = cards / f"{cid}.out"
                out.write_text(json.dumps({
                    "type": "rate_limit_event", "written_at": limit.iso(now - 30),
                    "rate_limit_info": {"unifiedWindows": {"seven_day": {"utilization": pct, "resetsAt": reset}}},
                }) + "\n")
                os.utime(out, (now - 30, now - 30))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            usage_fn = mock.Mock(return_value=({"seven_day": {"utilization": 12, "resets_at": limit.iso(reset)}}, None))
            buf = io.StringIO()
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._usage, "usage", usage_fn), \
                    mock.patch.object(limit._usage.time, "time", return_value=now - 30), \
                    redirect_stdout(buf):
                rc = limit.fetch(str(acct), str(cache))
            got = json.loads(buf.getvalue())
            self.assertEqual(rc, 0)
            self.assertEqual(usage_fn.call_count, 1)
            self.assertEqual((got["seven_day"]["utilization"], got["account"]["email"]), (12, "b@example.com"))
            # Positive handoff check: a card event tagged with B's own accountSig IS accepted without calling Anthropic.
            sig_b = limit._usage._email_sig("b@example.com")
            with (state / "cards.jsonl").open("a") as f:
                f.write(json.dumps({"card": "c20261229T000003-repo-3", "step": "worktree", "accountSig": sig_b}) + "\n")
            out_b = cards / "c20261229T000003-repo-3.out"
            out_b.write_text(json.dumps({
                "type": "rate_limit_event", "written_at": limit.iso(now - 20),
                "rate_limit_info": {"unifiedWindows": {"seven_day": {"utilization": 0.27, "resetsAt": reset}}},
            }) + "\n")
            os.utime(out_b, (now - 20, now - 20))
            buf_b = io.StringIO()
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._usage, "usage", usage_fn), \
                    mock.patch.object(limit._usage.time, "time", return_value=now), \
                    redirect_stdout(buf_b):
                self.assertEqual(limit.fetch(str(acct), str(cache)), 0)
            got_b = json.loads(buf_b.getvalue())
            self.assertEqual(usage_fn.call_count, 1)
            self.assertEqual((got_b["seven_day"]["utilization"], got_b["account"]["email"]), (27.0, "b@example.com"))

    def test_card_rate_limit_ignores_event_without_timestamp(self):
        # Bug it catches (#4511 E4): dating a timestampless rate_limit_event by file mtime let a later log write
        # make an old 51% reading beat a newer 60% endpoint answer and skip refreshing.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards, cache = root / "home", root / "repo", root / "conveyor-cards", root / "cache"
            state, acct = main / "conveyor" / "state", home / ".claude"
            for d in (main, cards, state, acct, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({"records": [{"repo": "repo", "main": str(main)}]}))
            (state / "cards.jsonl").write_text(json.dumps({"card": "c20261229T000001-repo-1", "step": "worktree"}) + "\n")
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            out = cards / "c20261229T000001-repo-1.out"
            out.write_text(
                json.dumps({"type": "rate_limit_event", "rate_limit_info": {
                    "unifiedWindows": {"seven_day": {"utilization": 0.51, "resetsAt": reset}}
                }}) + "\n" + json.dumps({"type": "result"}) + "\n"
            )
            os.utime(out, (now - 10, now - 10))
            cpath, _ = limit.account_cache(str(cache), str(acct))
            Path(cpath).write_text(json.dumps({
                "at": now - 60, "next": now + 240, "bodyAt": now - 60,
                "body": {"seven_day": {"utilization": 60, "resets_at": limit.iso(reset)}}, "error": None,
            }))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            with mock.patch.dict(os.environ, env):
                self.assertEqual(limit.card_rate_limit(str(acct), now), (None, None))
                got = limit.account_reading(str(cache), str(acct), now)
            self.assertEqual((got["body"]["seven_day"]["utilization"], got["bodyAt"]), (60, now - 60))

    def test_fetch_does_not_return_stale_card_event_on_endpoint_error(self):
        # Bug it catches (#4511 E5): when fetch() hit HTTP 401 or 429 backoff with only a >5m card event,
        # returning exit 0 let callers stamp the stale event as fresh and lose the error.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, main, cards, cache = root / "home", root / "repo", root / "conveyor-cards", root / "cache"
            state, acct = main / "conveyor" / "state", home / ".claude"
            for d in (main, cards, state, acct, cache):
                d.mkdir(parents=True)
            host_file = root / "host.json"
            host_file.write_text(json.dumps({"records": [{"repo": "repo", "main": str(main)}]}))
            (state / "cards.jsonl").write_text(json.dumps({"card": "c20261229T000001-repo-1", "step": "worktree"}) + "\n")
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            out = cards / "c20261229T000001-repo-1.out"
            out.write_text(json.dumps({"type": "rate_limit_event", "timestamp": limit.iso(now - 600),
                "rate_limit_info": {"unifiedWindows": {"seven_day": {"utilization": 0.51, "resetsAt": reset}}}
            }) + "\n")
            os.utime(out, (now - 600, now - 600))
            env = {"HOME": str(home), "PP_HOST": str(host_file), "CONVEYOR_CARDS": str(cards), "CONVEYOR_MAIN": str(main)}
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._usage, "usage", return_value=(None, "HTTP 401")), \
                    mock.patch.object(limit._usage.time, "time", return_value=now):
                so, se = io.StringIO(), io.StringIO()
                with redirect_stdout(so), mock.patch.object(sys, "stderr", se):
                    rc = limit.fetch(str(acct), str(cache))
                self.assertEqual((rc, so.getvalue()), (1, ""))
                self.assertIn("HTTP 401", se.getvalue())
                cpath, _ = limit.account_cache(str(cache), str(acct))
                Path(cpath).write_text(json.dumps({
                    "at": now - 60, "next": now + 600, "bodyAt": None, "body": None,
                    "error": "rate limited (429); retry after 600 s",
                }))
                so, se = io.StringIO(), io.StringIO()
                with redirect_stdout(so), mock.patch.object(sys, "stderr", se):
                    rc = limit.fetch(str(acct), str(cache))
                self.assertEqual((rc, so.getvalue()), (1, ""))
                self.assertIn("rate limited (429)", se.getvalue())

    def test_project_card_sources_uses_engine_cards_folder_rules(self):
        # Bug it catches (#4511 E8): the Python cards-folder parser stripped whitespace and defaulted to conveyor-cards,
        # diverging from paths.sh keptcards()/choosecards() when sibling projects exist.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj_a, proj_b = root / "proj-a", root / "proj-b"
            state_a, state_b = proj_a / "conveyor" / "state", proj_b / "conveyor" / "state"
            cards_a = root / "conveyor-cards-proj-a"
            for d in (state_a, state_b, cards_a, root / "conveyor-cards"):
                d.mkdir(parents=True)
            (state_a / "cards-folder").write_text("conveyor-cards \n")
            host = {"records": [{"repo": "proj-a", "main": str(proj_a)}, {"repo": "proj-b", "main": str(proj_b)}]}
            host_file = root / "host.json"
            host_file.write_text(json.dumps(host))
            env = {k: v for k, v in os.environ.items() if k not in ("CONVEYOR_CARDS", "CONVEYOR_MAIN")}
            env["PP_HOST"] = str(host_file)
            with mock.patch.dict(os.environ, env, clear=True):
                sources = limit._probes._project_card_sources(host)
            self.assertEqual(sources, [(str(cards_a), str(state_a))])

    def test_antigravity_version_gates_command_and_blocks_old_versions(self):
        # Bug it catches (#4511 D4): agy <1.1.11 treated `-p /usage` as a paid model turn; 1.5.22+ uses `usage`.
        raw = json.dumps({"command": {"data": {"groups": [
            {"name": "Gemini Models", "buckets": [{"window": "weekly", "remaining_fraction": 0.9, "reset_time": limit.iso(MIDWEEK_NOW + limit.DAY)}]}
        ]}}})
        for ver, want_cmd in (
            ("1.1.10", None),
            ("1.5.21", ["/bin/agy", "-p", "/usage", "--output-format", "json"]),
            ("1.5.22", ["/bin/agy", "usage", "--output-format", "json"]),
        ):
            with self.subTest(ver=ver), tempfile.TemporaryDirectory() as tmp:
                run = mock.Mock(side_effect=_fake_agy_run(ver, lambda cmd, **kw: mock.Mock(returncode=0, stdout=raw)))
                with mock.patch.object(limit._requests.shutil, "which", return_value="/bin/agy"), \
                        mock.patch.object(limit._requests.subprocess, "run", run):
                    got = limit.antigravity(tmp, MIDWEEK_NOW)
                usage_calls = [c for c in run.call_args_list if c.args[0][1:] != ["--version"]]
                if want_cmd is None:
                    self.assertEqual(usage_calls, [])
                    self.assertIn("1.1.10", got["error"])
                else:
                    self.assertEqual(len(usage_calls), 1)
                    self.assertEqual(usage_calls[0].args[0], want_cmd)
                    self.assertNotIn("--disable-slash-commands", usage_calls[0].args[0])
                    self.assertEqual(usage_calls[0].kwargs["env"]["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")
                    self.assertEqual(run.call_args_list[0].kwargs["env"]["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")
                    self.assertEqual((round(got["groups"][0]["usedPct"]), got["error"]), (10, None))

    def test_merge_codex_accounts_dedupes_same_splits_two_and_never_guesses_unknown(self):
        # Bug it catches (#4511 D5): same Codex account on Board and build host must collapse to one row (keeping local error),
        # two accounts must stay two rows, and unknown account readings must never invent an extra row.
        now = MIDWEEK_NOW
        reset = limit.iso(now + limit.DAY)
        mk = lambda acct, aid, pct, at, err=None: {
            "account": acct, "accountId": aid, "usedPct": pct, "resetsAt": reset, "readAt": limit.iso(at), "error": err,
        }
        same = limit.merge_codex_accounts([mk("a@example.com", "id-a", 34, now - 120, "timeout")],
                                          [mk("a@example.com", "id-a", 35, now - 60)], now)
        self.assertEqual(len(same), 1)
        self.assertEqual((same[0]["account"], same[0]["usedPct"], same[0]["error"]), ("a@example.com", 35, "timeout"))
        two = limit.merge_codex_accounts([mk("a@example.com", "id-a", 34, now - 120)],
                                         [mk("b@example.com", "id-b", 42, now - 60)], now)
        self.assertEqual([(r["account"], r["usedPct"]) for r in two], [("b@example.com", 42), ("a@example.com", 34)])
        one_anon = limit.merge_codex_accounts([mk(None, None, 34, now - 120)],
                                              [mk("a@example.com", "id-a", 35, now - 60)], now)
        self.assertEqual(len(one_anon), 1)
        self.assertEqual(one_anon[0]["usedPct"], 35)
        two_plus_anon = limit.merge_codex_accounts([mk(None, None, 99, now)], two, now)
        self.assertEqual([r["account"] for r in two_plus_anon], ["b@example.com", "a@example.com"])
        with mock.patch.object(limit, "active_folder", return_value={"email": "x@example.com", "folder": "/tmp"}):
            snap = limit._usage.snapshot_usage({"records": [
                {"snap": {"codexLimit": mk("a@example.com", "id-a", 34, now - 120)}},
                {"snap": {"codexLimit": mk("b@example.com", "id-b", 42, now - 60)}},
            ]}, now)
        self.assertEqual([r["account"] for r in snap["codexAccounts"]], ["b@example.com", "a@example.com"])

    def test_snapshot_usage_keeps_five_hour_only_codex_reading(self):
        # Bug it catches (#4511 E7): snapshot_usage() dropped a live build-machine Codex reading that had only a 5-hour window.
        now = MIDWEEK_NOW
        cx = {"account": "a@example.com", "accountId": "id-a", "usedPct": None, "resetsAt": None,
              "fiveHour": {"usedPct": 15, "end": limit.iso(now + 3600)}, "readAt": limit.iso(now - 30), "error": None}
        with mock.patch.object(limit, "active_folder", return_value={"email": "x@example.com", "folder": "/tmp"}):
            snap = limit._usage.snapshot_usage({"records": [{"snap": {"codexLimit": cx}}]}, now)
        self.assertEqual(len(snap["codexAccounts"]), 1)
        self.assertEqual((snap["codexAccounts"][0]["account"], snap["codexAccounts"][0]["fiveHour"]["usedPct"]), ("a@example.com", 15))

    def test_resolve_cards_and_state_reexecs_older_bash_before_sourcing_conveyor(self):
        # Bug it catches (#4511 E20): on macOS when /bin/bash 3.2 precedes Homebrew bash on PATH, sourcing conveyor.sh
        # exec'd Homebrew bash with stdout redirected to /dev/null and dropped the trailing printf.
        real_bash = shutil.which("bash")
        real_portable = Path(limit.__file__).resolve().parents[2] / "conveyor" / "lib" / "portable.sh"
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = root / "engine"
            (engine / "lib").mkdir(parents=True)
            sysdir, brew = root / "sys", root / "brew"
            sysdir.mkdir()
            for d in ("coreutils", "findutils", "gnu-sed", "grep"):
                (brew / "opt" / d / "libexec" / "gnubin").mkdir(parents=True)
            (brew / "bin").mkdir(parents=True)
            (brew / "bin" / "gtimeout").write_text("#!/bin/sh\nexit 0\n")
            os.chmod(brew / "bin" / "gtimeout", 0o755)
            # Separate file (not a symlink to real_bash) so `p_bash`'s `-ef` check treats it as a distinct bash.
            (brew / "bin" / "bash").write_text(f'#!/bin/sh\nexec "{real_bash}" "$@"\n')
            os.chmod(brew / "bin" / "bash", 0o755)
            os.symlink(real_bash, sysdir / "bash")
            (sysdir / "uname").write_text("#!/bin/sh\necho Darwin\n")
            os.chmod(sysdir / "uname", 0o755)
            for tool in ("dirname", "printf"):
                tpath = shutil.which(tool)
                if tpath:
                    os.symlink(tpath, sysdir / tool)
            # Simulate macOS bash 3.2 on the first invocation only, then behave like the real bash on re-exec.
            (engine / "lib" / "portable.sh").write_text(
                f'. "{real_portable}"\n'
                'p_bashok() {\n'
                '  if [ -z "${_TEST_REEXEC:-}" ]; then export _TEST_REEXEC=1; return 1; fi\n'
                '  [ "${BASH_VERSINFO[0]}" -gt "${1%%.*}" ] || '
                '{ [ "${BASH_VERSINFO[0]}" -eq "${1%%.*}" ] && [ "${BASH_VERSINFO[1]}" -ge "${1#*.}" ]; }\n'
                '}\n'
            )
            cards, state = root / "cards", root / "state"
            (engine / "conveyor.sh").write_text(
                'HERE=.; [[ ${BASH_SOURCE[0]} != */* ]] || HERE=${BASH_SOURCE[0]%/*}; HERE=$(cd "$HERE" && pwd -P)\n'
                '. "$HERE/lib/portable.sh" && p_path && p_bash 5.1 "$HERE/conveyor.sh" "$@" || exit 1\n'
                f'CARDS={cards}; ST={state}\n'
            )
            env = {k: v for k, v in os.environ.items() if k not in ("_TEST_REEXEC", "P_CALLERPATH")}
            env["PATH"] = f"{sysdir}:{brew / 'bin'}"
            with mock.patch.dict(os.environ, env, clear=True):
                got = limit._probes._resolve_cards_and_state(str(engine), str(root / "repo"))
            self.assertEqual(got, (str(cards), str(state)))

    def test_account_reading_respects_legacy_429_backoff_without_email_sig(self):
        # Bug it catches (#4511 E21): account_reading() skipped active 429 backoff in a pre-upgrade cache file without
        # emailSig and called usage() during backoff; it must honor the backoff without leaking an unverified body,
        # while still letting a different identified login refresh.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            acct, cache = root / "claude-a", root / "cache"
            acct.mkdir()
            cache.mkdir()
            (acct / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "a@example.com"}}))
            now = MIDWEEK_NOW
            reset = now + limit.DAY
            cpath, _ = limit.account_cache(str(cache), str(acct))
            Path(cpath).write_text(json.dumps({
                "at": now - 60, "next": now + 3600, "bodyAt": now - 600,
                "body": {"seven_day": {"utilization": 40, "resets_at": limit.iso(reset)}},
                "error": "rate limited (429); retry after 3600 s",
            }))
            usage_fn = mock.Mock(return_value=({"seven_day": {"utilization": 25, "resets_at": limit.iso(reset)}}, None))
            with mock.patch.object(limit._probes, "card_rate_limit", return_value=(None, None)), \
                    mock.patch.object(limit._usage, "usage", usage_fn):
                got = limit.account_reading(str(cache), str(acct), now)
            self.assertEqual(usage_fn.call_count, 0)
            self.assertEqual((got["next"], got["error"]), (now + 3600, "rate limited (429); retry after 3600 s"))
            self.assertEqual((got["body"], got["bodyAt"]), (None, None))
            Path(cpath).write_text(json.dumps({
                "at": now - 60, "next": now + 3600, "bodyAt": now - 600,
                "emailSig": limit._usage._email_sig("other@example.com"),
                "body": {"seven_day": {"utilization": 40, "resets_at": limit.iso(reset)}},
                "error": "rate limited (429); retry after 3600 s",
            }))
            with mock.patch.object(limit._probes, "card_rate_limit", return_value=(None, None)), \
                    mock.patch.object(limit._usage, "usage", usage_fn):
                got_other = limit.account_reading(str(cache), str(acct), now)
            self.assertEqual(usage_fn.call_count, 1)
            self.assertEqual(got_other["body"]["seven_day"]["utilization"], 25)

    def test_account_reading_reuses_newer_cache_while_card_event_fresh(self):
        # Bug it catches (F1): account_reading() called usage() while a card rate_limit_event was under 5 minutes old
        # whenever a newer cached endpoint answer existed (kept_at > ev_at) and next had passed after a 429 retry wait.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            acct, cache = root / "claude-a", root / "cache"
            acct.mkdir()
            cache.mkdir()
            (acct / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "a@example.com"}}))
            t0 = MIDWEEK_NOW
            reset = t0 + limit.DAY
            ev_body = {"seven_day": {"utilization": 51.0, "resets_at": limit.iso(reset)}}
            kept_body = {"seven_day": {"utilization": 54.0, "resets_at": limit.iso(reset)}}
            sig = limit._usage._email_sig("a@example.com")
            cpath, _ = limit.account_cache(str(cache), str(acct))
            Path(cpath).write_text(json.dumps({
                "at": t0 + 15, "next": t0 + 75, "bodyAt": t0 + 10, "emailSig": sig,
                "body": kept_body, "error": "rate limited (429); retry after 60 s",
            }))
            usage_fn = mock.Mock(side_effect=AssertionError("must not call Anthropic while card event is fresh"))
            with mock.patch.object(limit._probes, "card_rate_limit", return_value=(ev_body, t0)), \
                    mock.patch.object(limit._usage, "usage", usage_fn):
                got = limit.account_reading(str(cache), str(acct), t0 + 80)
            self.assertEqual(usage_fn.call_count, 0)
            self.assertEqual((got["body"]["seven_day"]["utilization"], got["bodyAt"]), (54.0, t0 + 10))
            # A corrupt non-dict cached body must fall back to the fresh card event instead of returning None.
            Path(cpath).write_text(json.dumps({
                "at": t0 + 15, "next": t0 + 75, "bodyAt": t0 + 10, "emailSig": sig,
                "body": None, "error": "rate limited (429); retry after 60 s",
            }))
            with mock.patch.object(limit._probes, "card_rate_limit", return_value=(ev_body, t0)), \
                    mock.patch.object(limit._usage, "usage", usage_fn):
                got_ev = limit.account_reading(str(cache), str(acct), t0 + 80)
            self.assertEqual((got_ev["body"]["seven_day"]["utilization"], got_ev["bodyAt"]), (51.0, t0))

    def test_codex_cred_store_absent_key_in_config_toml(self):
        # Bug it catches (F2): _codex_cred_store() returned None when config.toml existed without
        # cli_auth_credentials_store, making codex_subscription() return None and _codex_needs_account_check() True.
        with tempfile.TemporaryDirectory() as tmp:
            codex_home = Path(tmp) / "codex"
            sessions = codex_home / "sessions"
            sessions.mkdir(parents=True)
            (codex_home / "config.toml").write_text('model = "gpt-5"\n')
            self.assertEqual(limit._requests._codex_cred_store(str(codex_home)), "absent")
            self.assertIs(limit.codex_subscription(str(sessions)), False)
            self.assertIs(limit._requests._codex_needs_account_check(str(codex_home), None), False)
            # Non-string cli_auth_credentials_store remains unknown (None).
            (codex_home / "config.toml").write_text("cli_auth_credentials_store = 123\n")
            self.assertIsNone(limit._requests._codex_cred_store(str(codex_home)))
            self.assertIsNone(limit.codex_subscription(str(sessions)))
            self.assertIs(limit._requests._codex_needs_account_check(str(codex_home), None), True)

    def test_codex_probe_cache_ttl_starts_at_probe_start(self):
        # Bug it catches (F4): _codex_cached_read() stored collect start time (now) instead of when the probe started,
        # letting a second caller start another Codex probe less than 5 minutes after the first probe started.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sessions, cache = root / "codex" / "sessions", root / "cache"
            sessions.mkdir(parents=True)
            t0 = MIDWEEK_NOW
            stub = _write_codex_rpc_stub(
                root / "codex-ttl.py",
                {"result": {"account": {"email": "a@example.com"}}},
                {"result": {"accountId": "id-a", "rateLimits": {
                    "primary": {"usedPercent": 35, "windowDurationMins": 10080, "resetsAt": t0 + limit.DAY},
                }}},
            )
            wall = [t0 + 10.0]
            env = {"XDG_DATA_HOME": tmp, "CONVEYOR_CODEX_REVIEW_HOME": str(root / "review")}
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._probes.time, "time", side_effect=lambda: wall[0]):
                limit.codex(str(sessions), t0, cache_dir=str(cache), binary=stub)
                wall[0] = t0 + 300.0
                limit.codex(str(sessions), t0 + 300, cache_dir=str(cache), binary=stub)
                self.assertEqual(len((root / "codex-ttl.py.count").read_text().splitlines()), 1)
                wall[0] = t0 + 310.0
                limit.codex(str(sessions), t0 + 310, cache_dir=str(cache), binary=stub)
                self.assertEqual(len((root / "codex-ttl.py.count").read_text().splitlines()), 2)
            # Failed probe entries also measure TTL from probe start, not collect start.
            fail_cache = root / "fail-cache"
            fail_stub = _write_codex_rpc_stub(root / "codex-ttl-fail.py", {"result": {}}, {"error": "boom"})
            wall[0] = t0 + 10.0
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._probes.time, "time", side_effect=lambda: wall[0]):
                limit.codex(str(sessions), t0, cache_dir=str(fail_cache), binary=fail_stub)
                wall[0] = t0 + 300.0
                limit.codex(str(sessions), t0 + 300, cache_dir=str(fail_cache), binary=fail_stub)
                self.assertEqual(len((root / "codex-ttl-fail.py.count").read_text().splitlines()), 1)

    def test_choose_reading_orders_all_source_pairs_and_isolates_logins_and_deadlines(self):
        # Bug it catches (limit-reading-pick-forks): fetch(), account_reading() and accounts() each compared reading
        # times separately, so fixes drifted across sources, logins, and 429 deadlines.
        now = MIDWEEK_NOW
        sig_a = limit._usage._email_sig("a@example.com")
        sig_b = limit._usage._email_sig("b@example.com")
        body = lambda pct: {"seven_day": {"utilization": pct, "resets_at": limit.iso(now + limit.DAY)}}
        make = {
            "kept": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, "emailSig": sig_a, "error": None, **kw},
            "event": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, **kw},
            "shared": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, "error": None, **kw},
            "host": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, **kw},
        }
        names = ("kept", "event", "shared", "host")
        for i, first in enumerate(names):
            for second in names[i + 1:]:
                for newer, older in ((first, second), (second, first)):
                    got = limit.choose_reading(now, email_sig=sig_a, **{
                        newer: make[newer](now - 10, 71),
                        older: make[older](now - 20, 42),
                    })
                    self.assertEqual((got["source"], got["body"]["seven_day"]["utilization"], got["bodyAt"], got["mayFetch"]),
                                     (newer, 71, now - 10, False), (first, second, newer))
        # Tie-break order matches existing callers: shared > event > kept > host.
        for expected, subset in (
            ("shared", ("host", "kept", "event", "shared")),
            ("event", ("host", "kept", "event")),
            ("kept", ("host", "kept")),
        ):
            got = limit.choose_reading(now, email_sig=sig_a, **{n: make[n](now - 15, 50) for n in subset})
            self.assertEqual(got["source"], expected, subset)
        # Another login's readings and 429 deadline never count.
        other_deadline = {"emailSig": sig_b, "next": now + 600, "error": "rate limited (429); retry after 600 s"}
        got_other = limit.choose_reading(
            now, email_sig=sig_a,
            kept=make["kept"](now - 10, 11, emailSig=sig_b, error="HTTP 401"),
            event=make["event"](now - 10, 12, emailSig=sig_b),
            shared=make["shared"](now - 10, 13, emailSig=sig_b, error="HTTP 403"),
            host=make["host"](now - 10, 14, emailSig=sig_b),
            deadline=other_deadline,
        )
        self.assertEqual((got_other["body"], got_other["bodyAt"], got_other["error"], got_other["inBackoff"], got_other["mayFetch"]),
                         (None, None, None, False, True))
        # Legacy cache without emailSig rejects body for a named login, honors 429 backoff, and keeps local HTTP 401 over newer host.
        legacy_429 = {"body": body(30), "bodyAt": now - 600, "next": now + 600, "error": "rate limited (429); retry after 600 s"}
        got_legacy = limit.choose_reading(now, email_sig=sig_a, kept=legacy_429, deadline=legacy_429)
        self.assertEqual((got_legacy["body"], got_legacy["inBackoff"], got_legacy["mayFetch"], got_legacy["next"]),
                         (None, True, False, now + 600))
        legacy_401 = {"body": body(30), "bodyAt": now - 600, "error": "HTTP 401"}
        got_401 = limit.choose_reading(now, email_sig=sig_a, kept=legacy_401, host=make["host"](now - 30, 68), deadline=legacy_401)
        self.assertEqual((got_401["source"], got_401["body"]["seven_day"]["utilization"], got_401["error"]),
                         ("host", 68, "HTTP 401"))
        # Placeholder "not read yet" stays only with no body; active 429 blocks fetch; non-429 next and >60s future skew do not.
        self.assertEqual(limit.choose_reading(now, email_sig=sig_a, shared={"body": None, "bodyAt": None, "error": "not read yet"})["error"],
                         "not read yet")
        self.assertIsNone(limit.choose_reading(now, email_sig=sig_a, shared={"body": None, "bodyAt": None, "error": "not read yet"},
                                               event=(body(55), now - 60))["error"])
        stale_net = {"body": None, "bodyAt": None, "emailSig": sig_a, "next": now + 300, "error": "network error"}
        self.assertTrue(limit.choose_reading(now, email_sig=sig_a, kept=stale_net, deadline=stale_net)["mayFetch"])
        skew = limit.choose_reading(now, email_sig=sig_a, event=(body(55), now + 120))
        self.assertEqual((skew["fresh"], skew["mayFetch"]), (False, True))
        # Expired 429 with no fresh reading allows fetching again.
        expired_429 = {"body": body(30), "bodyAt": now - 600, "emailSig": sig_a, "next": now - 1,
                       "error": "rate limited (429); retry after 600 s"}
        self.assertEqual((limit.choose_reading(now, email_sig=sig_a, kept=expired_429, deadline=expired_429)["inBackoff"],
                          limit.choose_reading(now, email_sig=sig_a, kept=expired_429, deadline=expired_429)["mayFetch"]),
                         (False, True))

    def test_fetch_and_account_reading_agree_on_reading_and_request_choice(self):
        # Bug it catches (limit-reading-pick-forks): fetch() and account_reading() disagreed on whether to call usage()
        # for a fresh kept answer and for a same-login non-429 error with a future next timestamp.
        now = MIDWEEK_NOW
        reset = now + limit.DAY
        sig_a = limit._usage._email_sig("a@example.com")
        sig_b = limit._usage._email_sig("b@example.com")
        b = lambda pct: {"seven_day": {"utilization": pct, "resets_at": limit.iso(reset)}}
        cases = [
            ("fresh kept no event", {"at": now - 60, "next": now + 240, "bodyAt": now - 60, "body": b(41), "error": None, "emailSig": sig_a},
             (None, None), 41, now - 60, 0),
            ("fresh event newer than kept", {"at": now - 90, "next": now + 210, "bodyAt": now - 90, "body": b(41), "error": None, "emailSig": sig_a},
             (b(52), now - 30), 52, now - 30, 0),
            ("fresh kept newer than event", {"at": now - 20, "next": now + 280, "bodyAt": now - 20, "body": b(63), "error": None, "emailSig": sig_a},
             (b(52), now - 30), 63, now - 20, 0),
            ("stale kept active 429", {"at": now - 600, "next": now + 300, "bodyAt": now - 600, "body": b(41),
                                       "error": "rate limited (429); retry after 300 s", "emailSig": sig_a},
             (None, None), None, None, 0),
            ("stale kept expired 429", {"at": now - 600, "next": now - 1, "bodyAt": now - 600, "body": b(41),
                                        "error": "rate limited (429); retry after 600 s", "emailSig": sig_a},
             (None, None), 99, now, 1),
            ("same-login non-429 error future next", {"at": now - 30, "next": now + 270, "bodyAt": None, "body": None,
                                                      "error": "network error", "emailSig": sig_a},
             (None, None), 99, now, 1),
            ("wrong-login kept active 429", {"at": now - 30, "next": now + 600, "bodyAt": now - 30, "body": b(11),
                                             "error": "rate limited (429); retry after 600 s", "emailSig": sig_b},
             (None, None), 99, now, 1),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            acct, cache = root / "acct", root / "cache"
            acct.mkdir()
            cache.mkdir()
            (acct / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "a@example.com"}}))
            cpath, _ = limit.account_cache(str(cache), str(acct))
            for label, kept, ev, exp_pct, exp_at, exp_calls in cases:
                with self.subTest(label):
                    Path(cpath).write_text(json.dumps(kept))
                    u_ar = mock.Mock(return_value=(b(99), None))
                    with mock.patch.object(limit._probes, "card_rate_limit", return_value=ev), \
                            mock.patch.object(limit._usage, "usage", u_ar):
                        ar = limit.account_reading(str(cache), str(acct), now)
                    self.assertEqual(u_ar.call_count, exp_calls, label)
                    Path(cpath).write_text(json.dumps(kept))
                    u_f = mock.Mock(return_value=(b(99), None))
                    out, err = io.StringIO(), io.StringIO()
                    with mock.patch.object(limit._probes, "card_rate_limit", return_value=ev), \
                            mock.patch.object(limit._usage, "usage", u_f), \
                            mock.patch.object(limit._usage.time, "time", return_value=now), \
                            redirect_stdout(out), mock.patch.object(sys, "stderr", err):
                        rc = limit.fetch(str(acct), str(cache))
                    self.assertEqual(u_f.call_count, exp_calls, label)
                    if exp_pct is None:
                        self.assertEqual(rc, 1, label)
                        self.assertIn("rate limited (429)", err.getvalue(), label)
                    else:
                        self.assertEqual(rc, 0, label)
                        fetched = json.loads(out.getvalue())
                        self.assertEqual(ar["body"]["seven_day"]["utilization"], exp_pct, label)
                        self.assertEqual(fetched["seven_day"]["utilization"], exp_pct, label)
                        self.assertEqual(ar["bodyAt"], exp_at, label)
                        if "readAt" in fetched:
                            self.assertAlmostEqual(limit.epoch(fetched["readAt"]), exp_at, places=3, msg=label)


if __name__ == "__main__":
    unittest.main()
