# SPDX-License-Identifier: Apache-2.0
"""Contract tests for pylib.snapshot.panels.limit_summary(), and for the limit marks that hostcli.acctseatblocked() reads."""
# unit: conveyor/pylib/snapshot/hostcli.py
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONVEYOR = os.path.dirname(os.path.dirname(HERE))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

from pylib.snapshot import panels as snapshot_panels

AT = "2026-12-09T12:00:00Z"


class LimitSummaryTest(unittest.TestCase):
    def test_limit_summary_includes_codex_and_antigravity_only_when_read_or_used(self):
        # Bug it catches (#4510): limit.json dropped Codex and Antigravity, so /pulse only saw Claude.
        base = {"panels": {"health": {"data": {"limit": {"usedPct": 68, "resetsAt": AT, "readAt": AT, "reading": "fresh"}}},
                           "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 70, "hoursToReset": 2}}},
                           "machine": {"data": {"projects": [{"repo": "p0", "models": {"builder": {"cli": "claude"}}}]}},
                           "board": {"data": {"repo": "p0", "modelSettings": {}}}}}
        absent = snapshot_panels.limit_summary(base)
        self.assertNotIn("antigravity", absent)
        self.assertNotIn("codex", absent)
        base["panels"]["machine"]["data"]["projects"][0]["models"]["reviewer"] = {"cli": "antigravity"}
        seat_only = snapshot_panels.limit_summary(base)
        self.assertEqual(seat_only["antigravity"]["groups"], [])
        self.assertFalse(seat_only["antigravity"]["installed"])
        ag = {"readAt": AT, "installed": True, "error": None, "groups": [{"name": "Gemini Models", "usedPct": 4.55, "resetsAt": AT, "fiveHour": {"usedPct": 6.08, "end": AT}}]}
        cx = {"usedPct": 34, "resetsAt": AT, "readAt": AT, "fiveHour": None}
        full_doc = {**base, "panels": {**base["panels"], "health": {"data": {"limit": {
            "usedPct": 68, "resetsAt": AT, "readAt": AT, "reading": "fresh", "codex": cx, "antigravity": ag}}}}}
        full = snapshot_panels.limit_summary(full_doc)
        self.assertEqual(full["codex"], cx)
        self.assertEqual(full["antigravity"], ag)
        self.assertEqual(full["limit"], {"usedPct": 68, "resetsAt": AT, "readAt": AT, "reading": "fresh"})

    def test_limit_summary_prefers_health_limits_and_merges_newer_login(self):
        # Bug it catches (#4510 E10): limit.json read only health.limit (Board account A at 12%) and omitted card account B (68%).
        doc = {"panels": {
            "health": {"data": {
                "limit": {"usedPct": 12, "resetsAt": AT, "readAt": AT, "reading": "fresh"},
                "limits": [
                    {"repo": "p0", "account": "work", "email": "b@example.com", "pct": 68, "readAt": "2026-12-29T18:00:00Z"},
                    {"repo": "p1", "account": "alt", "email": "c@example.com", "pct": 40, "readAt": "2026-12-29T18:00:00Z"},
                ],
                "accounts": {"list": [
                    {"machine": None, "name": "default", "email": "a@example.com", "usedPct": 12, "readAt": "2026-12-29T18:05:00Z"},
                    {"machine": None, "name": "work", "email": "b@example.com", "usedPct": 71, "resetsAt": AT, "readAt": "2026-12-29T18:05:00Z"},
                ]},
            }},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 75, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {"builder": {"cli": "claude"}}}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual(summary["limit"]["usedPct"], 12)
        self.assertEqual([(c["account"], c["usedPct"]) for c in summary["claude"]], [("default", 12), ("work", 71), ("alt", 40)])
        self.assertEqual(summary["claude"][1]["resetsAt"], AT)

    def test_limit_summary_keeps_board_account_and_active_zero_usage_antigravity_group(self):
        # Bug it catches (#4510): limit_summary dropped a separate Board login (12%) when accounts.list was empty,
        # and dropped Claude and GPT models at 0% even when an Antigravity seat used gpt-oss-120b-medium.
        ag_groups = [
            {"name": "Gemini Models", "usedPct": 5, "resetsAt": AT, "fiveHour": {"usedPct": 0, "end": AT}},
            {"name": "Claude and GPT models", "usedPct": 0, "resetsAt": AT, "fiveHour": {"usedPct": 0, "end": AT}},
        ]
        doc = {"panels": {
            "health": {"data": {
                "host": {"name": "buildbox", "local": False},
                "limit": {
                    "usedPct": 12, "resetsAt": AT, "readAt": AT, "reading": "fresh",
                    "account": {"email": "board@example.com"},
                    "antigravity": {"readAt": AT, "installed": True, "error": None, "groups": ag_groups},
                },
                "limits": [{"repo": "p0", "account": "work", "email": "build@example.com", "pct": 68, "readAt": AT}],
                "accounts": {"list": []},
            }},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 70, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {
                "builder": {"cli": "claude", "model": "claude-sonnet-4"},
                "reviewer": {"cli": "antigravity", "model": "gpt-oss-120b-medium"},
            }}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual([(c["account"], c["usedPct"]) for c in summary["claude"]], [("work", 68), ("default", 12)])
        self.assertEqual([g["name"] for g in summary["antigravity"]["groups"]], ["Gemini Models", "Claude and GPT models"])

        # Same-email Board and build readings collapse to one row; overriding reviewer to Gemini drops 0% Claude and GPT.
        doc["panels"]["health"]["data"]["limit"]["account"]["email"] = "build@example.com"
        doc["panels"]["board"]["data"]["modelSettings"] = {
            "reviewer": {"agent": "antigravity", "model": "gemini-4-helium"},
        }
        same = snapshot_panels.limit_summary(doc)
        self.assertEqual([(c["account"], c["usedPct"]) for c in same["claude"]], [("work", 68)])
        self.assertEqual([g["name"] for g in same["antigravity"]["groups"]], ["Gemini Models"])

    def test_limit_summary_merges_signed_out_login(self):
        # Bug it catches (#4510 E2): a signed-out login that lost its email stayed on a second row.
        doc = {"panels": {
            "health": {"data": {
                "host": {"name": "buildbox", "local": False},
                "accounts": {"list": [
                    {"machine": None, "name": "default", "email": "shared@example.com", "usedPct": 12, "readAt": "2026-12-29T18:00:00Z"},
                    {"machine": "buildbox", "name": "work", "email": None, "usedPct": None, "error": "HTTP 401"},
                ]},
                "limits": [{"repo": "p0", "account": "work", "email": "shared@example.com", "pct": 68, "readAt": "2026-12-29T18:05:00Z"}],
                "limit": {
                    "usedPct": 12, "resetsAt": AT, "readAt": AT, "reading": "fresh",
                },
            }},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 70, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {"builder": {"cli": "claude"}}}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual(len(summary["claude"]), 1)
        self.assertEqual((summary["claude"][0]["usedPct"], summary["claude"][0]["error"]), (68, "HTTP 401"))

    def test_accounts_of_keeps_listed_as_and_limit_summary_merges_alias_and_track_records(self):
        # Bug it catches (#4510 E2, E3): panels_views dropped listedAs so a signed-out aliased login appeared twice,
        # and limit_summary skipped card track.records when looking for CLIs.
        from pylib.snapshot import panels_views
        lim = {"accounts": {"here": [], "host": {"name": "buildbox", "error": None, "accounts": [
            {"name": "acct-b", "listedAs": ["acct-a", "acct-b"], "email": None, "usedPct": None, "error": "HTTP 401", "default": False},
        ]}}}
        accts = panels_views._accounts_of([], lim)["list"]
        self.assertEqual(accts[0]["listedAs"], ["acct-a", "acct-b"])
        doc = {"panels": {
            "health": {"data": {
                "host": {"name": "buildbox", "local": False},
                "accounts": {"list": accts},
                "limits": [{"repo": "p0", "account": "acct-a", "email": "shared@example.com", "pct": 68, "readAt": AT}],
                "limit": {"usedPct": 68, "resetsAt": AT, "readAt": AT, "reading": "fresh", "account": {"email": "shared@example.com"}},
            }},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 70, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {"builder": {"cli": "claude"}}}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
            "belt": {"data": {"cards": [{"repo": "p0", "cli": "claude", "track": {"records": [{"cli": "antigravity"}]}}]}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual(len(summary["claude"]), 1)
        self.assertEqual((summary["claude"][0]["usedPct"], summary["claude"][0]["error"]), (68, "HTTP 401"))
        self.assertIn("antigravity", summary)

    def test_default_flag_merges_named_account_pointing_at_default_folder(self):
        # Bug it catches (F2, E2): panels_views dropped default and limit_summary ignored it, so a signed-out
        # named account pointing at ~/.claude appeared twice beside the implicit default build account once it lost its email.
        from pylib.snapshot import panels_views
        lim = {"accounts": {"here": [], "host": {"name": "buildbox", "error": None, "accounts": [
            {"name": "work", "listedAs": ["work"], "email": None, "usedPct": None, "error": "HTTP 401", "default": True},
        ]}}}
        accts = panels_views._accounts_of([], lim)["list"]
        self.assertTrue(accts[0]["default"])
        doc = {"panels": {
            "health": {"data": {
                "host": {"name": "buildbox", "local": False},
                "accounts": {"list": accts},
                "limits": [
                    {"repo": "p0", "account": None, "email": "shared@example.com", "pct": 68, "readAt": AT},
                    {"repo": "p0", "account": "work", "email": None, "pct": None, "readAt": None},
                ],
                "limit": {"usedPct": 68, "resetsAt": AT, "readAt": AT, "reading": "fresh", "account": {"email": "shared@example.com"}},
            }},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 70, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {"builder": {"cli": "claude"}}}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual(len(summary["claude"]), 1)
        self.assertEqual((summary["claude"][0]["usedPct"], summary["claude"][0]["error"]), (68, "HTTP 401"))

    def test_implicit_default_does_not_collide_with_account_named_default(self):
        # Bug it catches (E1): a named account pointing at ~/.claude (default: True) collided with a separate account
        # literally named "default" at ~/.claude-other, merging them and copying the signed-out error.
        from pylib.snapshot import panels_views
        lim = {"accounts": {"here": [], "host": {"name": "buildbox", "error": None, "accounts": [
            {"name": "default", "listedAs": ["default"], "email": "other@example.com", "usedPct": 20, "readAt": AT, "default": False},
            {"name": "work", "listedAs": ["work"], "email": None, "usedPct": None, "error": "HTTP 401", "default": True},
        ]}}}
        accts = panels_views._accounts_of([], lim)["list"]
        doc = {"panels": {
            "health": {"data": {
                "host": {"name": "buildbox", "local": False},
                "accounts": {"list": accts},
                "limits": [
                    {"repo": "p0", "account": "default", "email": "other@example.com", "pct": 20, "readAt": AT},
                    {"repo": "p0", "account": "work", "email": "work@example.com", "pct": 68, "readAt": AT},
                ],
                "limit": {"usedPct": 20, "resetsAt": AT, "readAt": AT, "reading": "fresh", "account": {"email": "other@example.com"}},
            }},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 70, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {"builder": {"cli": "claude"}}}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual(len(summary["claude"]), 2)
        by_acct = {c["account"]: c for c in summary["claude"]}
        self.assertEqual((by_acct["default"]["usedPct"], by_acct["default"]["error"]), (20, None))
        self.assertEqual((by_acct["work"]["usedPct"], by_acct["work"]["error"]), (68, "HTTP 401"))

    def test_antigravity_limit_holds_only_its_models_group(self):
        # Bug it catches (#4732): the Board showed no hold for a builder whose agy models group is at its limit, or one
        # for the other group, for a builder on the API route or after a sign-in to another Google account, where
        # acctseatblocked() of lib/accounts.sh picks.
        import contextlib
        import hashlib
        import io
        import json
        import tempfile
        from unittest import mock

        from pylib.snapshot import hostcli
        from pylib.tests import snapfix
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(st=d, host=os.path.join(d, "host.json"), efforts=["medium"], home=d, o={"agydata": d})
            os.mkdir(os.path.join(d, "machine"))
            sig = hashlib.sha256(b"one@example.com").hexdigest()[:16]
            snapfix.write(os.path.join(d, "machine", "account-state.json"),
                          json.dumps({"antigravity:third-party": {"sig": sig, "why": "limit", "until": 9e9}}))
            for model, role, login, want in (("claude-a", None, "one", True), ("gemini-a", None, "one", False),
                                             ("claude-a", "fallback", "one", True), ("claude-a", "proxy", "one", False),
                                             ("claude-a", None, "two", False)):
                with self.subTest(model=model, role=role, login=login):
                    snapfix.write(os.path.join(d, "antigravity-oauth-token"), json.dumps({"id_token_email": f"{login}@example.com"}))
                    snapfix.write(f.host, json.dumps({"antigravityProxy": {"kind": "api", "roles": {"builder": role}}} if role else {}))
                    h = hostcli.Host(f, {"model": {"model": model, "cli": "antigravity"}})
                    h.catalog = json.dumps({"antigravity": ["claude-a", "gemini-a"]})
                    self.assertEqual(hostcli.acctseatblocked(h), want)
            # Bug it catches: a proxy that does not read stopped the whole snapshot, or nothing named it.
            snapfix.write(os.path.join(d, "antigravity-oauth-token"), json.dumps({"id_token_email": "one@example.com"}))
            snapfix.write(f.host, json.dumps({"antigravityProxy": "bad"}))
            h = hostcli.Host(f, {"model": {"model": "claude-a", "cli": "antigravity"}})
            h.catalog = json.dumps({"antigravity": ["claude-a", "gemini-a"]})
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertTrue(hostcli.acctseatblocked(h))
            self.assertIn("antigravityProxy", err.getvalue())

    def test_snapshot_cache_fact_overrides_daemon_xdg_cache_home(self):
        # Bug it catches (#4510 E1, F1): snapshot assemble.py and hostcli.backoff ignored the caller's cache fact.
        import io
        import json
        import tempfile
        import time
        from unittest import mock

        from pylib.snapshot import assemble, healthin, hostcli
        from pylib.snapshot import facts as snap_facts
        with tempfile.TemporaryDirectory() as tmp:
            daemon_cache = os.path.join(tmp, "daemon")
            caller_cache = os.path.join(tmp, "caller")
            home = os.path.join(tmp, "home")
            os.makedirs(home)
            acct_dir = os.path.join(home, ".claude-work")
            os.makedirs(acct_dir)
            host_file = os.path.join(tmp, "host.json")
            with open(host_file, "w") as fh:
                json.dump({"accounts": [{"name": "work", "configDir": acct_dir}]}, fh)
            f = snap_facts.Facts.for_project(tmp, tmp, "p0", host_file)
            f.home = home
            f.clibin = {"antigravity": "/bin/agy"}
            f.clinames = ""
            f.o["panel"] = "live"
            usage = healthin.dashboard(f)
            now = int(time.time())
            for root, pct in ((daemon_cache, 99.0), (caller_cache, 42.0)):
                ag_dir = os.path.join(root, "conveyor", "accounts")
                os.makedirs(ag_dir, exist_ok=True)
                with open(os.path.join(ag_dir, "antigravity-limit.json"), "w") as fh:
                    json.dump({"at": now, "readAt": usage.iso(now), "error": None, "groups": [
                        {"name": "Gemini Models", "usedPct": pct, "resetsAt": usage.iso(now + 600), "fiveHour": None}
                    ]}, fh)
            with mock.patch.dict(os.environ, {"XDG_CACHE_HOME": daemon_cache}):
                f.o["cache"] = ""
                self.assertEqual(usage.accounts_cache(f.home, f.o.get("cache")), os.path.join(home, ".cache", "conveyor", "accounts"))
                f.o["cache"] = caller_cache
                path, _ = usage.account_cache(usage.accounts_cache(home, caller_cache), acct_dir)
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "w") as fh:
                    json.dump({"error": "rate limited (429)", "next": 9999999999}, fh)
                self.assertTrue(hostcli.backoff(f, ["work"]))
                with mock.patch.object(f, "which", return_value="/bin/agy"), \
                        mock.patch.object(assemble, "build_live", return_value={"cost": {}}), \
                        mock.patch.object(assemble, "readcontrol", return_value={}), \
                        mock.patch.object(assemble.records, "ctlfacts", return_value={}), \
                        mock.patch.object(healthin, "refreshmode", side_effect=lambda _f, out, _live: out), \
                        mock.patch.object(usage, "codex", return_value={"readAt": None}), \
                        mock.patch.object(usage, "build_host_cost", return_value={}), \
                        mock.patch.object(usage._requests.shutil, "which", return_value="/bin/agy"), \
                        mock.patch.object(usage._requests.subprocess, "run", side_effect=AssertionError("fresh cache must not rerun agy")):
                    built = assemble.build(f, io.StringIO())
                self.assertEqual(built["antigravityLimit"]["groups"][0]["usedPct"], 42.0)
                f.o["cache"] = os.path.join(tmp, "other")
                self.assertFalse(hostcli.backoff(f, ["work"]))

    def test_antigravity_cache_drops_expired_buckets_after_reset(self):
        # Bug it catches (#4510 E5): a fresh cached 100% reading stayed full after its reset time passed.
        import json
        import tempfile
        from unittest import mock

        from pylib.snapshot import facts as snap_facts
        from pylib.snapshot import healthin
        now = 1800000000
        with tempfile.TemporaryDirectory() as tmp:
            usage = healthin.dashboard(snap_facts.Facts.for_project(tmp, tmp, "p0", ""))
            with open(os.path.join(tmp, "antigravity-limit.json"), "w") as fh:
                json.dump({"at": now, "readAt": usage.iso(now), "error": None, "groups": [
                    {"name": "Gemini Models", "usedPct": 100.0, "resetsAt": usage.iso(now + 60),
                     "fiveHour": {"usedPct": 80.0, "end": usage.iso(now + 600)}}]}, fh)
            run = mock.Mock(side_effect=AssertionError("fresh cache must not rerun agy"))
            with mock.patch.object(usage._requests.shutil, "which", return_value="/bin/agy"), \
                    mock.patch.object(usage._requests.subprocess, "run", run):
                after = usage.antigravity(tmp, now + 180)["groups"][0]
                self.assertEqual((after["usedPct"], after["resetsAt"], after["fiveHour"]["usedPct"]), (None, None, 80.0))
                # Also drop an expired five-hour bucket inside the same 5-minute TTL window.
                with open(os.path.join(tmp, "antigravity-limit.json"), "w") as fh:
                    json.dump({"at": now + 100, "readAt": usage.iso(now + 100), "error": None, "groups": [
                        {"name": "Gemini Models", "usedPct": 100.0, "resetsAt": usage.iso(now + 120),
                         "fiveHour": {"usedPct": 80.0, "end": usage.iso(now + 150)}}]}, fh)
                both_expired = usage.antigravity(tmp, now + 200)["groups"][0]
                self.assertEqual((both_expired["usedPct"], both_expired["resetsAt"], both_expired["fiveHour"]), (None, None, None))
            self.assertEqual(run.call_count, 0)

    def test_antigravity_expiry_reuses_shared_timestamp_parser(self):
        # Bug it catches (F3): panels_hist copied datetime.fromisoformat parsing into _parse_ag_ts instead of
        # sharing one parser with dashboard_limit_usage.epoch(), risking drift between fresh and cached responses.
        from unittest import mock

        from pylib.snapshot import facts as snap_facts
        from pylib.snapshot import healthin, panels_hist

        self.assertFalse(hasattr(panels_hist, "_parse_ag_ts"))
        now = 1800000000
        usage = healthin.dashboard(snap_facts.Facts.for_project(".", ".", "p0", ""))
        self.assertEqual(usage.epoch("2026-12-01T02:00:00+02:00"), usage.epoch("2026-12-01T00:00:00Z"))
        self.assertEqual(panels_hist.iso_epoch("2026-12-01T00:00:00.500Z"), usage.epoch("2026-12-01T00:00:00Z") + 0.5)
        self.assertIsNone(panels_hist.iso_epoch("not-a-date"))
        groups = [
            {"name": "Z-expired", "usedPct": 100.0, "resetsAt": usage.iso(now - 1), "fiveHour": None},
            {"name": "Offset-expired", "usedPct": 100.0, "resetsAt": "2027-01-15T10:00:00+02:00", "fiveHour": None},
            {"name": "Frac-live", "usedPct": 20.0, "resetsAt": "2027-01-15T08:00:00.500Z", "fiveHour": None},
            {"name": "Bad-reset", "usedPct": 90.0, "resetsAt": "not-a-date", "fiveHour": None},
        ]
        # 2027-01-15T08:00:00Z == 1800000000
        live = {g["name"]: g for g in panels_hist.live_ag_groups(groups, now)}
        self.assertIsNone(live["Z-expired"]["usedPct"])
        self.assertIsNone(live["Offset-expired"]["usedPct"])
        self.assertEqual(live["Frac-live"]["usedPct"], 20.0)
        self.assertIsNone(live["Bad-reset"]["usedPct"])
        # Confirm both usage.epoch and live_ag_groups call panels_hist.iso_epoch.
        calls = []
        real_iso_epoch = panels_hist.iso_epoch

        def spy(s, dt=None):
            calls.append(s)
            return real_iso_epoch(s, dt=dt)

        with mock.patch.object(panels_hist, "iso_epoch", spy):
            usage.epoch("2027-01-15T08:00:01Z")
            panels_hist.live_ag_groups([{"name": "G", "usedPct": 1.0, "resetsAt": "2027-01-15T08:00:02Z"}], now)
        self.assertEqual(calls, ["2027-01-15T08:00:01Z", "2027-01-15T08:00:02Z"])

    def test_limit_summary_keeps_multiple_codex_accounts_and_error(self):
        # Bug it catches (F5): limit_summary() emitted only four fields of hl["codex"], dropping the second Codex
        # account and probe error from the published summary read by Pulse.
        cx_a = {"account": "a@example.com", "usedPct": 35, "resetsAt": AT, "readAt": AT, "fiveHour": None, "error": "timeout"}
        cx_b = {"account": "b@example.com", "usedPct": 42, "resetsAt": AT, "readAt": AT, "fiveHour": {"usedPct": 10, "end": AT}, "error": None}
        doc = {"panels": {
            "health": {"data": {"limit": {
                "usedPct": 20, "resetsAt": AT, "readAt": AT, "reading": "fresh",
                "codex": cx_a, "codexAccounts": [cx_a, cx_b],
            }}},
            "metrics": {"data": {"limitProjection": {"ptsPerHour": 1, "projectedPct": 25, "hoursToReset": 2}}},
            "machine": {"data": {"projects": [{"repo": "p0", "models": {"reviewer": {"cli": "codex"}}}]}},
            "board": {"data": {"repo": "p0", "modelSettings": {}}},
        }}
        summary = snapshot_panels.limit_summary(doc)
        self.assertEqual(summary["codex"], {
            "usedPct": 35, "resetsAt": AT, "readAt": AT, "fiveHour": None,
            "account": "a@example.com", "error": "timeout",
        })
        self.assertEqual(summary["codexAccounts"], [
            {"usedPct": 35, "resetsAt": AT, "readAt": AT, "fiveHour": None, "account": "a@example.com", "error": "timeout"},
            {"usedPct": 42, "resetsAt": AT, "readAt": AT, "fiveHour": {"usedPct": 10, "end": AT}, "account": "b@example.com"},
        ])
        # Error-only Codex reading (no usedPct or readAt) is still published.
        err_only = {"account": "a@example.com", "usedPct": None, "resetsAt": None, "readAt": None, "fiveHour": None, "error": "timeout"}
        doc_err = {**doc, "panels": {**doc["panels"], "health": {"data": {"limit": {
            "usedPct": 20, "resetsAt": AT, "readAt": AT, "reading": "fresh",
            "codex": err_only, "codexAccounts": [err_only],
        }}}}}
        summary_err = snapshot_panels.limit_summary(doc_err)
        self.assertEqual(summary_err["codex"]["error"], "timeout")
        self.assertEqual(summary_err["codexAccounts"], [
            {"usedPct": None, "resetsAt": None, "readAt": None, "fiveHour": None, "account": "a@example.com", "error": "timeout"},
        ])


if __name__ == "__main__":
    unittest.main()
