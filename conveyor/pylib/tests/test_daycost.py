# SPDX-License-Identifier: Apache-2.0
"""All-cost daily dollar limit accounting and outside-cost.json writer-to-reader handoff (#4639).
Run: python3 -S -m unittest conveyor/pylib/tests/test_daycost.py."""
# unit: conveyor/pylib/daycost.py
# unit: conveyor/pylib/recordserver.py
# unit: conveyor/pylib/snapshot/healthin.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/panels.py
import contextlib
import importlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ROOT = os.path.dirname(CONVEYOR)
SCRIPTS = os.path.join(ROOT, ".claude", "scripts")
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
if SCRIPTS not in sys.path:
    sys.path.insert(0, SCRIPTS)

daycost = importlib.import_module("pylib.daycost")
healthin = importlib.import_module("pylib.snapshot.healthin")
healthrun = importlib.import_module("pylib.snapshot.healthrun")
panels = importlib.import_module("pylib.snapshot.panels")
recordserver = importlib.import_module("pylib.recordserver")
limit = importlib.import_module("dashboard_limit")

NOW = int(limit.epoch("2027-01-21T15:00:00Z"))
TODAY = daycost.day_str(NOW)
YESTERDAY = daycost.day_str(NOW - 86400)


def _write_json(path, obj):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(obj) + "\n", encoding="utf-8")


def _claude_line(at, rid, cwd, sess="s1", model="claude-sonnet-5-5", inp=100, out=0):
    return json.dumps({
        "type": "assistant", "timestamp": limit.iso(at), "requestId": rid, "cwd": cwd, "sessionId": sess,
        "message": {"model": model, "usage": {
            "input_tokens": inp, "cache_read_input_tokens": 0, "output_tokens": out,
            "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 0},
        }},
    }) + "\n"


def _card_line(at_iso, repo, out_tokens):
    # claude-opus-5-5 output is $20/M tokens: 3_000_000 output tokens = $60.00.
    return {
        "card": "c1", "issue": 1, "step": "build", "time": at_iso,
        "tokens": {"claude": out_tokens, "codex": 0}, "result": "ok", "sha": "", "reason": "",
        "repo": repo, "model": "claude-opus-5-5",
        "usage": {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": out_tokens},
    }


def _sync_outside_sh(host_file, cache_dir, main_dir, payload_json, state_dir):
    """Run dashboard_limit.sh's real sync_outside_cost() against a local stub conveyor.sh state-dir."""
    wrapper = Path(main_dir) / "conveyor" / "conveyor.sh"
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    wrapper.write_text(f'#!/usr/bin/env bash\n[ "$1" = state-dir ] && echo {state_dir!r}\n', encoding="utf-8")
    wrapper.chmod(0o755)
    script = r'''
source "$HERE/dashboard_ssh.sh"
source "$HERE/dashboard_limit.sh"
hostof() {
  local r rc=0
  r=$(bash "$HERE/hostfile.sh" "$PP_MAIN") || rc=$?
  { IFS= read -r -d '' host; IFS= read -r -d '' main; IFS= read -r -d '' engine; IFS= read -r -d '' target
    IFS= read -r -d '' recs; IFS= read -r -d '' why; IFS= read -r -d '' remote; } < <(jq -j '(.host // ""), "\u0000", (.main // ""), "\u0000",
      (.engine // ""), "\u0000", (.target // ""), "\u0000", (.records | if . == null then "" else tojson end), "\u0000",
      (.error // ""), "\u0000", (if .local == false then "1" else "" end), "\u0000"' <<<"$r")
  engine=$PP_MAIN
  return "$rc"
}
sync_outside_cost "$PAYLOAD"
'''
    env = dict(os.environ, HERE=SCRIPTS, HOST_FILE=host_file, PP_MAIN=main_dir,
               XDG_CONFIG_HOME=str(Path(host_file).parent.parent),
               CACHE=cache_dir, RUN=cache_dir, SSH_LIMIT="10", PAYLOAD=payload_json)
    return subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True, check=False)


class DayCostTests(unittest.TestCase):
    def test_outside_models_reach_the_project(self):
        # Bug it catches: a model only a lane or the Foreman ran never reached the engine's look for models with no price
        # (noprice(), lib/control.sh), or stayed there after the week it ran in, or went when the cost of a lost read did.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main, st, cache, host = root / "p", root / "state", root / "cache", root / "xdg" / "conveyor" / "host.json"
            for d in (main, st, cache):
                d.mkdir()
            _write_json(host, {"main": str(main), "stateDir": str(st), "records": [{"repo": "p", "main": str(main)}]})
            row = {"day": TODAY, "readAt": "x", "usd": {"Foreman": 1, "Lanes": 0}, "unpriced": {"Foreman": 0, "Lanes": 0}}
            for payload, want in (({"outsideModels": {"p": ["ran-lane"]}}, ["ran-lane"]),
                                  ({"outsideLimit": {"p": row}, "outsideModels": {}}, [])):
                res = _sync_outside_sh(str(host), str(cache), str(main), json.dumps(payload), str(st))
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(json.loads((st / "outside-models.json").read_text()), want)
            self.assertEqual(json.loads((st / daycost.OUTSIDE_FILE).read_text()), row)

    def test_read_outside_strict_allowlist_and_errors(self):
        # Bug it catches (#4639): accepting unknown keys (like Plans/Self-heals) would double-count local ledgers,
        # and broken/missing files must report an error to Health instead of failing silently or stopping the belt.
        with tempfile.TemporaryDirectory() as tmp:
            # Missing file
            parts, unp, ra, err = daycost.read_outside(tmp, TODAY)
            self.assertEqual((parts, unp, ra), ({}, 0, None))
            self.assertIn("missing", err)

            # Valid today
            valid = {"day": TODAY, "readAt": limit.iso(NOW), "usd": {"Foreman": 21.0, "Lanes": 10.0}, "unpriced": {"Foreman": 0, "Lanes": 1}}
            _write_json(Path(tmp) / daycost.OUTSIDE_FILE, valid)
            parts, unp, ra, err = daycost.read_outside(tmp, TODAY)
            self.assertEqual((parts, unp, ra, err), ({"Foreman": 21.0, "Lanes": 10.0}, 1, limit.iso(NOW), None))

            # Yesterday counts as 0 with no Health error
            _write_json(Path(tmp) / daycost.OUTSIDE_FILE, dict(valid, day=YESTERDAY))
            parts, unp, ra, err = daycost.read_outside(tmp, TODAY)
            self.assertEqual((parts, unp, ra, err), ({}, 0, None, None))

            # Reject broken JSON, unexpected top/nested keys, bool/negative usd, float unpriced, bad day/readAt
            bad_cases = [
                "{not json",
                dict(valid, extra=1),
                dict(valid, usd={"Foreman": 1.0, "Plans": 5.0}),
                dict(valid, usd={"Foreman": True, "Lanes": 0}),
                dict(valid, usd={"Foreman": -1.0, "Lanes": 0}),
                dict(valid, unpriced={"Foreman": 1.5, "Lanes": 0}),
                dict(valid, day="2027-02-30"),
                dict(valid, readAt="not-a-time"),
            ]
            for bad in bad_cases:
                p = Path(tmp) / daycost.OUTSIDE_FILE
                p.write_text(bad if isinstance(bad, str) else json.dumps(bad), encoding="utf-8")
                parts, unp, ra, err = daycost.read_outside(tmp, TODAY)
                self.assertEqual((parts, unp, ra), ({}, 0, None), bad)
                self.assertIsNotNone(err, bad)
                self.assertIsNotNone(daycost.outside_error(tmp), bad)

    def test_daywhy_and_machinedaywhy_split_and_stale_timestamp(self):
        # Bug it catches (#4639): pause reasons dropped the cost split or stale Board reading time,
        # or broke existing cards-only wording when no outside spend exists.
        self.assertEqual(
            daycost.daywhy(10, {"usd": 9.5, "parts": {"cards": 9.5}}, NOW),
            "today's spend $9.50 is 90% or more of the $10 daily limit",
        )
        fresh = {"usd": 1362, "parts": {"cards": 1190, "Foreman": 121, "Lanes": 51}, "outsideReadAt": limit.iso(NOW - 60)}
        self.assertEqual(
            daycost.daywhy(1500, fresh, NOW),
            "today's spend $1362 is 90% or more of the $1500 daily limit (cards $1190, Foreman $121, lanes $51)",
        )
        stale_at = limit.iso(NOW - 1200)
        stale = dict(fresh, outsideReadAt=stale_at)
        self.assertEqual(
            daycost.daywhy(1500, stale, NOW),
            f"today's spend $1362 is 90% or more of the $1500 daily limit (cards $1190, Foreman $121, lanes $51; outside cost read at {stale_at})",
        )
        self.assertEqual(
            daycost.machinedaywhy(1500, 1362, {"cards": 1190, "Foreman": 121, "Lanes": 51}, stale_at, NOW),
            f"today's spend of every project, $1362, is 90% or more of the $1500 all-projects daily limit (cards $1190, Foreman $121, lanes $51; outside cost read at {stale_at})",
        )

    def test_writer_to_reader_handoff_no_double_count_and_health_error(self):
        # Bug it catches (#4639 D1/D2/D3/D4): Board-written outside-cost.json must pause at $100 with cards $60 + outside $31,
        # pick with yesterday's file, count build-host plan/self-heal/antigravity-Foreman calls once, and fall back to cards
        # with Health warning when broken. Exercises both real readers: healthin.dayspent() and recordserver dayspent.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main = root / "proj"
            st = root / "state"
            cache = root / "cache"
            projects = root / "claude_projects"
            lane_wt = root / "lanes" / "fast"
            home = root / "home"
            for d in (main / ".conveyor", st / "foreman", st / "plans", cache, projects, lane_wt, home):
                d.mkdir(parents=True, exist_ok=True)
            _write_json(main / ".conveyor" / "project.json", {"prices": {"claude-opus-5-5": {"input": 4, "output": 20, "cacheRead": 0.4, "cacheWrite": 5}}})

            host = {
                "main": str(main),
                "stateDir": str(st),
                "records": [{"repo": "p", "main": str(main), "lanes": {"fast": {"worktree": str(lane_wt)}}}],
            }
            host_file = root / "xdg" / "conveyor" / "host.json"
            _write_json(host_file, host)

            # Foreman Claude transcript: $21 (1_050_000 output tokens at $20/M for claude-opus-5-5)
            fm_sid = "11111111-1111-1111-1111-111111111111"
            (st / "foreman" / "session").write_text(fm_sid + "\n", encoding="utf-8")
            fm_path = projects / "fm.jsonl"
            fm_path.write_text(
                _claude_line(NOW - 30, "r-fm", str(main), sess=fm_sid, model="claude-opus-5-5", inp=0, out=1_050_000),
                encoding="utf-8",
            )
            os.utime(fm_path, (NOW, NOW))
            # Lane Claude transcript: $10 (500_000 output tokens at $20/M)
            ln_path = projects / "ln.jsonl"
            ln_path.write_text(
                _claude_line(NOW - 20, "r-ln", str(lane_wt), sess="ln-1", model="claude-opus-5-5", inp=0, out=500_000),
                encoding="utf-8",
            )
            os.utime(ln_path, (NOW, NOW))
            # Local build-host ledgers (NOT included in local outside-cost.json):
            # plans $4 + self-heals $3 + antigravity Foreman $5 = $12 (must be counted ONCE!)
            at_iso = limit.iso(NOW - 10)
            _write_json(st / "plans" / "spend.jsonl", {"time": at_iso, "usd": 4.0, "step": {"tokens": {"claude": 1}}})
            _write_json(st / "heals-spend.jsonl", {"time": at_iso, "usd": 3.0, "step": {"tokens": {"claude": 1}}})
            _write_json(st / "foreman" / "antigravity-spend.jsonl", {"time": at_iso, "usd": 5.0, "step": {"model": "unknown-agy", "tokens": {"agy": 1}}})

            # Cards: $60
            card = _card_line(at_iso, "p", 3_000_000)
            card_raw = json.dumps(card)
            (st / "cards.jsonl").write_text(card_raw + "\n", encoding="utf-8")
            (st / "cards.jsonl.retried").write_text("", encoding="utf-8")

            # Run real Board builder
            usage = root / "usage.json"
            buf = io.StringIO()
            env = {
                "PP_HOST": str(host_file),
                "PP_SCRATCH": str(root / "scratch"),
                "HOME": str(home),
                "XDG_CONFIG_HOME": str(root / "xdg"),
                "XDG_CACHE_HOME": str(cache),
            }
            with mock.patch.dict(os.environ, env, clear=False), \
                    mock.patch.object(limit._requests, "_codex_cached_read", return_value=None), \
                    mock.patch.object(limit._requests, "antigravity", return_value=None), \
                    contextlib.redirect_stdout(buf):
                rc = limit.build("missing", str(usage), NOW, str(cache), str(projects), None, [str(main)])
            self.assertEqual(rc, 0)
            built = json.loads(buf.getvalue())
            # 1-machine outsideLimit excludes foreman/antigravity-spend.jsonl ($5) so Foreman is $21, not $26.
            self.assertEqual(built["outsideLimit"]["p"]["usd"], {"Foreman": 21.0, "Lanes": 10.0})
            self.assertEqual(built["outsideLimit"]["p"]["day"], TODAY)
            raw_text = json.dumps(built["outsideLimit"]["p"])
            for secret in (str(main), str(lane_wt), fm_sid, "r-fm"):
                self.assertNotIn(secret, raw_text)

            # Write via dashboard_limit.sh sync_outside_cost()
            res = _sync_outside_sh(str(host_file), str(cache), str(main), json.dumps(built), str(st))
            self.assertEqual(res.returncode, 0, res.stderr)
            out_file = st / daycost.OUTSIDE_FILE
            self.assertTrue(out_file.is_file())
            mtime1 = out_file.stat().st_mtime_ns
            # Second identical refresh must not rewrite the file
            res2 = _sync_outside_sh(str(host_file), str(cache), str(main), json.dumps(built), str(st))
            self.assertEqual(res2.returncode, 0, res2.stderr)
            self.assertEqual(out_file.stat().st_mtime_ns, mtime1)

            # Bug it catches (#4639): in jq, `($lim[$r.repo] | objects) as $v` dropped the whole reduce stream when an
            # earlier repo was omitted from outsideLimit, preventing later healthy repos from being written.
            st2 = root / "state2"
            st2.mkdir()
            two_host = root / "xdg2" / "conveyor" / "host.json"
            _write_json(two_host, {
                "main": str(main),
                "stateDir": str(st),
                "records": [{"repo": "lost", "main": str(main)}, {"repo": "p", "main": str(main)}],
            })
            two_cache = root / "cache2"
            two_cache.mkdir()
            res3 = _sync_outside_sh(str(two_host), str(two_cache), str(main), json.dumps(built), str(st2))
            self.assertEqual(res3.returncode, 0, res3.stderr)
            self.assertTrue((st2 / daycost.OUTSIDE_FILE).is_file())

            # Reader 1: healthin.dayspent()
            f = healthin.Facts.for_project(str(st), str(main), "p", str(host_file), str(NOW), os.defpath)
            s_health = healthin.dayspent(f, [card_raw])
            # Total: cards $60 + Foreman ($21 file + $5 agy ledger = $26) + lanes $10 + plans $4 + self-heals $3 = $103
            self.assertAlmostEqual(s_health["usd"], 103.0)
            self.assertAlmostEqual(s_health["parts"]["Foreman"], 26.0)
            self.assertAlmostEqual(s_health["parts"]["Lanes"], 10.0)
            self.assertAlmostEqual(s_health["parts"]["plans"], 4.0)
            self.assertAlmostEqual(s_health["parts"]["self-heals"], 3.0)
            why = healthin.daywhy({"rules": {"dayusd": 100}}, s_health, NOW)
            self.assertEqual(
                why,
                "today's spend $103 is 90% or more of the $100 daily limit (cards $60, Foreman $26, lanes $10, plans $4, self-heals $3)",
            )

            # Reader 2: recordserver.py dayspent query
            start, end = daycost.day_bounds(NOW)
            rs_buf = io.StringIO()
            with contextlib.redirect_stdout(rs_buf):
                recordserver.answer(str(st), {}, ["dayspent", "p", str(start), str(end)], json.dumps({"claude-opus-5-5": {"input": 4, "output": 20, "cacheRead": 0.4, "cacheWrite": 5}}).encode(), "")
            s_rs = json.loads(rs_buf.getvalue())
            self.assertAlmostEqual(s_rs["usd"], 103.0)
            self.assertEqual(s_rs["parts"], s_health["parts"])

            # Verify D1 exact numbers without local ledgers: $60 cards + $31 outside file pauses at $100; yesterday picks
            for rel in ("plans/spend.jsonl", "heals-spend.jsonl", "foreman/antigravity-spend.jsonl"):
                (st / rel).unlink()
            s_d1 = healthin.dayspent(f, [card_raw])
            self.assertAlmostEqual(s_d1["usd"], 91.0)
            self.assertEqual(
                healthin.daywhy({"rules": {"dayusd": 100}}, s_d1, NOW),
                "today's spend $91 is 90% or more of the $100 daily limit (cards $60, Foreman $21, lanes $10)",
            )
            _write_json(out_file, dict(built["outsideLimit"]["p"], day=YESTERDAY))
            s_yday = healthin.dayspent(f, [card_raw])
            self.assertAlmostEqual(s_yday["usd"], 60.0)
            self.assertIsNone(healthin.daywhy({"rules": {"dayusd": 100}}, s_yday, NOW))

            # Broken file: counts cards only, and Health exposes outsideCostError
            out_file.write_text("{broken", encoding="utf-8")
            s_bad = healthin.dayspent(f, [card_raw])
            self.assertAlmostEqual(s_bad["usd"], 60.0)
            self.assertIsNone(healthin.daywhy({"rules": {"dayusd": 100}}, s_bad, NOW))
            err = daycost.outside_error(str(st))
            self.assertIn("not valid JSON", err)
            rec = panels._health_record({"snap": {"health": {"outsideCostError": err}}})
            self.assertEqual(rec["outsideCostError"], err)

    def test_host_ledgers_delegates_to_build_host_cost(self):
        # Bug it catches (#4639 E3): copying the five build-host ledger paths in daycost.py misses any new ledger
        # added to the canonical dashboard_limit.build_host_cost().
        with tempfile.TemporaryDirectory() as tmp:
            fake_dash = mock.Mock()
            fake_dash.ledger_cost.return_value = {"usd": 0.0, "leftOut": 0}
            fake_dash.build_host_cost.return_value = {
                "Plans": {"usd": 4.0, "leftOut": 1},
                "Future ledger": {"usd": 7.0, "leftOut": 0},
            }
            out = daycost.total(tmp, 60.0, 0, NOW - 60, NOW + 60, {}, fake_dash)
            fake_dash.build_host_cost.assert_called_once()
            self.assertAlmostEqual(out["usd"], 71.0)
            self.assertEqual(out["unpriced"], 1)
            self.assertEqual(out["parts"], {"cards": 60.0, "plans": 4.0, "future ledger": 7.0})
            self.assertIn("future ledger $7", daycost.daywhy(75, out, NOW))

    def test_host_ledgers_drop_the_prices_another_call_left(self):
        # Bug it catches: a daemon call of another pack left its price for a model this pack does not price, and the
        # day's spend counted a ledger step at that price.
        with tempfile.TemporaryDirectory() as tmp:
            ledger = Path(tmp, "foreman", "antigravity-spend.jsonl")
            ledger.parent.mkdir()
            usage = {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 1000000}
            ledger.write_text(json.dumps({"time": limit.iso(NOW), "usd": None, "step": {"model": "m-left", "usage": usage}}) + "\n")
            self.addCleanup(limit._pricing._reset_builtins)
            limit.work_cost({"steps": [], "prices": {"m-left": {"input": 1, "output": 10, "cacheRead": 1}}})
            self.assertEqual(daycost.host_ledgers_cost(tmp, NOW - 60, NOW + 60, {}, limit), ({}, 1))

    def test_refreshmode_and_machine_panel_use_all_cost_day_spent(self):
        # Bug it catches (#4639 E1/E7): refreshmode() and panels._panel_machine() read card-only cost.todayExact,
        # clearing paused by daily limit / stripping the split reason on snapshots and clearing the Machine bar border.
        f = mock.Mock(get=lambda _k: None, clockstr=lambda: limit.iso(NOW))
        live_run = {"mode": "run", "pauseUntil": None, "guard": 98}
        stale_at = limit.iso(NOW - 1200)
        snap_base = {
            "control": {"mode": "run", "pauseUntil": None, "guard": 98, "rules": {"dayusd": 100}},
            "health": {"state": "paused by daily limit", "reason": "old", "time": limit.iso(NOW),
                       "guard": None, "diskFreeKb": 10000000},
            "cost": {
                "todayExact": 60.0,
                "daySpent": {"usd": 91.0, "parts": {"cards": 60.0, "Foreman": 21.0, "Lanes": 10.0},
                             "outsideReadAt": stale_at},
            },
        }
        out = healthin.refreshmode(f, snap_base, live_run)
        self.assertEqual(out["health"]["state"], "paused by daily limit")
        self.assertEqual(
            out["health"]["reason"],
            f"today's spend $91 is 90% or more of the $100 daily limit (cards $60, Foreman $21, lanes $10; outside cost read at {stale_at})",
        )
        # Cards $95 + Foreman $10 must NOT rewrite reason to card-only $95
        snap_over = {
            **snap_base,
            "cost": {"todayExact": 95.0, "daySpent": {"usd": 105.0, "parts": {"cards": 95.0, "Foreman": 10.0}}},
        }
        out_over = healthin.refreshmode(f, snap_over, live_run)
        self.assertEqual(
            out_over["health"]["reason"],
            "today's spend $105 is 90% or more of the $100 daily limit (cards $95, Foreman $10)",
        )
        # Machine panel todayExact uses daySpent.usd when present, falling back to card-only todayExact when absent
        recs = [
            {"repo": "a", "snap": {"day": TODAY, "belt": [], "needsYou": {"waiting": [], "blocked": []},
                                   "health": {"time": limit.iso(NOW), "state": "running", "machine": {"dayUsd": 100}},
                                   "cost": {"today": 60.0, "todayExact": 60.0, "daySpent": {"usd": 91.0}}}},
            {"repo": "b", "snap": {"day": TODAY, "belt": [], "needsYou": {"waiting": [], "blocked": []},
                                   "health": {"time": limit.iso(NOW), "state": "running", "machine": {"dayUsd": 100}},
                                   "cost": {"today": 2.0, "todayExact": 2.0}}},
        ]
        mp = panels._panel_machine({"host": "h", "local": True}, recs, None, {}, {}, {}, [], NOW, TODAY, None, None)
        self.assertAlmostEqual(mp["data"]["todayExact"], 93.0)


if __name__ == "__main__":
    unittest.main()
