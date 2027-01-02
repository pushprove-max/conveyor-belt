# SPDX-License-Identifier: Apache-2.0
import contextlib
import importlib.util
import io
import json
import os
import sqlite3
import subprocess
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


def _claude_line(at, rid, cwd, sess="s1", model="claude-sonnet-5-5", inp=100, w5=20, w1=0, read=50, out=30):
    return json.dumps({
        "type": "assistant", "timestamp": limit.iso(at), "requestId": rid, "cwd": cwd, "sessionId": sess,
        "message": {"model": model, "usage": {
            "input_tokens": inp, "cache_read_input_tokens": read, "output_tokens": out,
            "cache_creation": {"ephemeral_5m_input_tokens": w5, "ephemeral_1h_input_tokens": w1},
        }},
    }) + "\n"


def _run_build(status, usage_path, now, cache_dir, projects, sessions, roots, env):
    buf = io.StringIO()
    with mock.patch.dict(os.environ, env, clear=False), \
            mock.patch.object(limit._requests, "_codex_cached_read", return_value=None), \
            mock.patch.object(limit._requests, "antigravity", return_value=None), redirect_stdout(buf):
        rc = limit.build(status, str(usage_path), now, str(cache_dir), str(projects),
                         str(sessions) if sessions else None, roots or [])
    return rc, json.loads(buf.getvalue())


def _build_at_prices(root, host, prices, checkout):
    """What `dashboard_limit.py build` prints for the Board's checkout, with PP_PRICES prices, all under root."""
    (root / "host.json").write_text(json.dumps(host))
    (root / "cache").mkdir()
    (root / "home/.claude/projects").mkdir(parents=True, exist_ok=True)
    env = {"HOME": str(root / "home"), "PP_HOST": str(root / "host.json"), "PP_PRICES": json.dumps(prices),
           "CONVEYOR_SCRATCH": str(root), "CONVEYOR_CODEX_REVIEW_HOME": str(root / "no-review"),
           "ANTIGRAVITY_APP_DATA_DIR": "", "XDG_DATA_HOME": str(root / "share"), "XDG_STATE_HOME": str(root / "state")}
    buf = io.StringIO()
    # using(): the prices do not reach the next test.
    with mock.patch.dict(os.environ, env), mock.patch.object(limit._requests, "antigravity", return_value=None), \
            limit._pricing.using(limit._pricing.tables_of({})), redirect_stdout(buf):
        limit.main(["", "build", "missing", str(root / "usage"), str(MIDWEEK_NOW), str(root / "cache"),
                    str(root / "home/.claude/projects"), str(root / "sessions"), str(checkout)])
    return json.loads(buf.getvalue())


class OutsideCostTotals(unittest.TestCase):
    def test_all_cost_sources_sum_antigravity_and_opencode_lanes_and_dedupe(self):
        # Bug it catches (#4638 D1/D2/D3): Antigravity and OpenCode lane calls were skipped or zeroed,
        # unknown-model calls emptied known spend, and duplicate/resumed calls or grouped Foremen double-counted.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            home.mkdir()
            cache = root / "cache"
            cache.mkdir()
            projects = home / ".claude/projects/p"
            projects.mkdir(parents=True)
            sessions = root / "sessions"
            sessions.mkdir()
            proj_a = root / "proj-a"
            proj_b = root / "proj-b"
            lane_agy = root / "lanes/proj-a-research"
            lane_oc = root / "lanes/proj-b-fast"
            card_wt = root / "cards/c20261230T120000-proj-a-42"
            for d in (proj_a / "conveyor/state/foreman", proj_b / "conveyor/state", lane_agy, lane_oc, card_wt):
                d.mkdir(parents=True)
            # Mark Claude Foreman session under group [proj-a, proj-b]; must count once under proj-a.
            (proj_a / "conveyor/state/foreman/session").write_text("fm-claude-1\n")
            (projects / "fm.jsonl").write_text(
                _claude_line(MIDWEEK_NOW, "r-fm", str(proj_a), sess="fm-claude-1", model="claude-sonnet-5-5",
                             inp=1_000_000, w5=0, w1=0, read=0, out=0)
                + _claude_line(MIDWEEK_NOW, "r-card", str(card_wt), sess="card-1", model="claude-sonnet-5-5",
                               inp=1_000_000, w5=0, w1=0, read=0, out=0)
                + _claude_line(MIDWEEK_NOW, "r-owner", str(root / "personal"), sess="own-1", model="claude-sonnet-5-5",
                               inp=1_000_000, w5=0, w1=0, read=0, out=0)
            )
            os.utime(projects / "fm.jsonl", (MIDWEEK_NOW, MIDWEEK_NOW))
            # Antigravity data dir: one research lane session (effort suffix, inherited model, dup response_id,
            # and one unknown model call) plus one unrelated owner session.
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            cs_db = agy_dir / "conversation_summaries.db"
            with contextlib.closing(sqlite3.connect(cs_db)) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT, spawner_conversation_id TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-lane", json.dumps([f"file://{lane_agy}"]), "", ""))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-own", json.dumps([f"file://{root / 'personal'}"]), "", ""))
                db.commit()
            tf_lane = agy_dir / "brain/ag-lane/.system_generated/logs/transcript_full.jsonl"
            tf_lane.parent.mkdir(parents=True)
            agy_lines = [
                {"step_index": 1, "response_id": "resp-1", "model": "gemini-4-neon-high", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW)},
                # No model: inherits gemini-4-neon-high from call above.
                {"step_index": 2, "response_id": "resp-2", "input_tokens": 500_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW)},
                # Duplicate response_id (resumed replay): must count once.
                {"step_index": 3, "response_id": "resp-1", "model": "gemini-4-neon-high", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW)},
                # Unknown model: leaves known sum intact and counts 1 call with no price.
                {"step_index": 4, "response_id": "resp-unk", "model": "nonexistent-model-xyz", "input_tokens": 1000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW)},
            ]
            tf_lane.write_text("\n".join(json.dumps(x) for x in agy_lines) + "\n")
            os.utime(tf_lane, (MIDWEEK_NOW, MIDWEEK_NOW))
            tf_own = agy_dir / "brain/ag-own/.system_generated/logs/transcript_full.jsonl"
            tf_own.parent.mkdir(parents=True)
            tf_own.write_text(json.dumps({"step_index": 1, "response_id": "resp-own", "model": "gemini-4-neon-high", "input_tokens": 5_000_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW)}) + "\n")
            # OpenCode db: one fast lane session (cost > 0, cost == 0 fallback to price table), plus owner session.
            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            ms = MIDWEEK_NOW * 1000
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?)", ("oc-lane", None, str(lane_oc)))
                db.execute("INSERT INTO session_v2 VALUES (?,?,?)", ("oc-own", None, str(root / "personal")))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m1", "oc-lane", ms, ms, json.dumps({
                    "tokens": {"input": 100, "output": 10, "reasoning": 5, "cache": {"read": 0, "write": 0}},
                    "cost": 1.25, "model": {"providerID": "opencode", "id": "custom-model"},
                })))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m2", "oc-lane", ms, ms, json.dumps({
                    "tokens": {"input": 1_000_000, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": 0, "model": {"providerID": "anthropic", "id": "claude-sonnet-5-5"},
                })))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m-own", "oc-own", ms, ms, json.dumps({
                    "tokens": {"input": 1_000_000, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": 99.0, "model": {"providerID": "opencode", "id": "custom-model"},
                })))
                db.commit()
            host = root / "host.json"
            host.write_text(json.dumps({
                "records": [
                    {"repo": "proj-a", "main": str(proj_a), "lanes": {"research": {"worktree": str(lane_agy)}}},
                    {"repo": "proj-b", "main": str(proj_b), "lanes": {"fast": {"worktree": str(lane_oc)}}},
                    {"repo": "proj-c", "main": str(root / "proj-c")},
                ],
                "foreman": {"groups": [["proj-a", "proj-b", "proj-c"]]},
            }))
            env = {
                "HOME": str(home), "PP_HOST": str(host), "CONVEYOR_SCRATCH": str(root),
                "CONVEYOR_CODEX_REVIEW_HOME": str(root / "no-review"),
                "XDG_DATA_HOME": str(home / ".local/share"),
                "XDG_STATE_HOME": str(home / ".local/state"),
                "ANTIGRAVITY_APP_DATA_DIR": "",
            }
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj_a), str(proj_b)], env)
            self.assertAlmostEqual(out["outside"]["Foreman"]["usd"], 2.0)
            self.assertEqual(out["outside"]["Foreman"]["leftOut"], 0)
            self.assertAlmostEqual(out["outside"]["Lanes"]["usd"], 7.75)
            self.assertEqual(out["outside"]["Lanes"]["leftOut"], 1)
            self.assertFalse(out["outside"]["Lanes"]["partial"])
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["today"]["Foreman"]["usd"], 2.0)
            self.assertEqual(out["outsideByRepo"]["proj-b"]["today"]["Foreman"]["usd"], 0.0)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["today"]["Lanes"]["usd"], 4.5)
            self.assertEqual(out["outsideByRepo"]["proj-a"]["today"]["Lanes"]["leftOut"], 1)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-b"]["today"]["Lanes"]["usd"], 3.25)
            # Configured grouped project with no lanes and no Foreman state must still appear in outsideByRepo (E2).
            self.assertIn("proj-c", out["outsideByRepo"])
            self.assertEqual(out["outsideByRepo"]["proj-c"]["today"]["Foreman"]["usd"], 0.0)
            self.assertEqual(out["outsideByRepo"]["proj-c"]["today"]["Lanes"]["usd"], 0.0)
            self.assertFalse(out["outsideByRepo"]["proj-c"]["week"]["Lanes"]["partial"])
            # Refresh with unchanged files must return exact same figures without double-counting.
            _, out2 = _run_build("missing", root / "usage", MIDWEEK_NOW + 60, cache, home / ".claude/projects", sessions, [str(proj_a), str(proj_b)], env)
            self.assertAlmostEqual(out2["outside"]["Lanes"]["usd"], 7.75)
            self.assertEqual(out2["outside"]["Lanes"]["leftOut"], 1)
            # Appending a new line and inserting a new DB row adds only the new calls.
            with tf_lane.open("a") as fh:
                fh.write(json.dumps({"step_index": 5, "response_id": "resp-5", "model": "gemini-4-neon-high", "input_tokens": 100_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW + 60)}) + "\n")
            os.utime(tf_lane, (MIDWEEK_NOW + 60, MIDWEEK_NOW + 60))
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m3", "oc-lane", ms + 60000, ms + 60000, json.dumps({
                    "tokens": {"input": 10, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": 0.5, "model": {"providerID": "opencode", "id": "custom-model"},
                })))
                db.commit()
            _, out3 = _run_build("missing", root / "usage", MIDWEEK_NOW + 120, cache, home / ".claude/projects", sessions, [str(proj_a), str(proj_b)], env)
            self.assertAlmostEqual(out3["outside"]["Lanes"]["usd"], 7.75 + 0.30 + 0.50)

    def test_unreadable_agy_lane_file_marks_only_lanes_partial(self):
        # Bug it catches (#4638): one unreadable lane session must not mark Foreman partial or drop readable lane spend.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            cache = root / "cache"
            cache.mkdir(parents=True)
            lane = root / "lane"
            lane.mkdir()
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?)", ("good", json.dumps([f"file://{lane}"])))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?)", ("bad", json.dumps([f"file://{lane}"])))
                db.commit()
            good = agy_dir / "brain/good/.system_generated/logs/transcript_full.jsonl"
            bad = agy_dir / "brain/bad/.system_generated/logs/transcript_full.jsonl"
            for p in (good, bad):
                p.parent.mkdir(parents=True)
                p.write_text(json.dumps({"step_index": 1, "response_id": p.parts[-4], "model": "gemini-4-neon-high", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW)}) + "\n")
                os.utime(p, (MIDWEEK_NOW, MIDWEEK_NOW))
            host = {"records": [{"repo": "p", "main": str(root / "p"), "lanes": {"research": {"worktree": str(lane)}}}]}
            lmap = [(str(lane), "p")]
            real_open = limit._starters.open_validated_file

            def deny_bad(path, allowed_roots):
                if str(path) == str(bad):
                    raise PermissionError(13, "denied", str(path))
                return real_open(path, allowed_roots)

            missed = []
            with mock.patch.dict(os.environ, {"ANTIGRAVITY_APP_DATA_DIR": "", "XDG_STATE_HOME": str(home / ".local/state")}), \
                    mock.patch.object(limit._starters, "open_validated_file", deny_bad):
                extra = limit.antigravity_lane_requests(home, cache, MIDWEEK_NOW - 60, MIDWEEK_NOW, lmap, missed=missed)
            out = limit.outside_cost([], host, str(root / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW, {}, None,
                                     extra_lanes=extra, lane_missed=missed)
            self.assertAlmostEqual(out["Lanes"]["usd"], 3.0)
            self.assertTrue(out["Lanes"]["partial"])
            self.assertFalse(out["Foreman"]["partial"])

    def test_ledger_cost_keeps_known_sum_when_one_entry_is_unpriced(self):
        # Bug it catches (#4638 D2): ledger_cost returned usd=None if any single entry had usd=None.
        with tempfile.TemporaryDirectory() as tmp:
            ok = {"time": limit.iso(MIDWEEK_NOW), "usd": 1.25, "step": {"tokens": {"claude": 100}}}
            unk = {"time": limit.iso(MIDWEEK_NOW), "usd": None, "step": {"tokens": {"claude": 50}}}
            Path(tmp, "plans").mkdir()
            Path(tmp, "plans/spend.jsonl").write_text(json.dumps(ok) + "\n" + json.dumps(unk) + "\n")
            row = limit.ledger_cost([tmp], "plans/spend.jsonl", MIDWEEK_NOW - 60, MIDWEEK_NOW)
            self.assertAlmostEqual(row["usd"], 1.25)
            self.assertEqual(row["tokens"], 150)
            self.assertEqual(row["leftOut"], 1)

    def test_lane_cache_stores_raw_models_for_later_price_overrides(self):
        # Bug it catches (E5): _agy_row() and _oc_row() cached resolved models, so later price overrides were ignored.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, cache, lane = root / "home", root / "cache", root / "lane"
            for d in (cache, lane):
                d.mkdir(parents=True)
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?)", ("c1", json.dumps([f"file://{lane}"])))
                db.commit()
            tf = agy_dir / "brain/c1/.system_generated/logs/transcript_full.jsonl"
            tf.parent.mkdir(parents=True)
            tf.write_text(json.dumps({
                "step_index": 1, "response_id": "r1", "model": "gemini-3.7-flash-high",
                "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0,
                "created_at": limit.iso(MIDWEEK_NOW),
            }) + "\n")
            os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))
            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?)", ("s1", None, str(lane)))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m1", "s1", MIDWEEK_NOW * 1000, MIDWEEK_NOW * 1000, json.dumps({
                    "tokens": {"input": 1_000_000, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": 0, "model": {"providerID": "custom", "id": "my-model"},
                })))
                db.commit()
            lmap = [(str(lane), "p")]
            env = {"ANTIGRAVITY_APP_DATA_DIR": "", "XDG_STATE_HOME": str(home / ".local/state"),
                   "XDG_DATA_HOME": str(home / ".local/share")}
            with mock.patch.dict(os.environ, env):
                agy_rows = limit.antigravity_lane_requests(home, cache, MIDWEEK_NOW - 60, MIDWEEK_NOW, lmap)
                oc_rows = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 60, MIDWEEK_NOW, lmap)
                before = limit._outside.summarize_items([(r[0], r[1]) for r in agy_rows + oc_rows])
                self.assertIsNone(before["usd"])
                self.assertEqual(before["leftOut"], 2)
                overrides = {
                    "gemini-3.7-flash": (1.5, 6.0, 0.15),
                    "opencode:custom/my-model": (2.5, 10.0, 0.25),
                }
                with mock.patch.dict(limit._pricing.PRICES, overrides):
                    agy_cached = limit.antigravity_lane_requests(home, cache, MIDWEEK_NOW - 60, MIDWEEK_NOW, lmap)
                    oc_cached = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 60, MIDWEEK_NOW, lmap)
                    after = limit._outside.summarize_items([(r[0], r[1]) for r in agy_cached + oc_cached])
                self.assertAlmostEqual(after["usd"], 4.0)
                self.assertEqual(after["leftOut"], 0)

    def test_lane_readers_skip_old_agy_and_use_opencode_cursor(self):
        # Bug it catches (E6): cold-cache Antigravity read old transcripts, and OpenCode re-parsed every message on DB change.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, cache, lane = root / "home", root / "cache", root / "lane"
            for d in (cache, lane):
                d.mkdir(parents=True)
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?)", ("old", json.dumps([f"file://{lane}"])))
                db.commit()
            old_tf = agy_dir / "brain/old/.system_generated/logs/transcript_full.jsonl"
            old_tf.parent.mkdir(parents=True)
            old_tf.write_text("{}\n")
            os.utime(old_tf, (MIDWEEK_NOW - 8 * 86400, MIDWEEK_NOW - 8 * 86400))
            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            ms = MIDWEEK_NOW * 1000
            msg = lambda cost: json.dumps({
                "tokens": {"input": 10, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                "cost": cost, "model": {"providerID": "opencode", "id": "custom"},
            })
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?)", ("s1", None, str(lane)))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m1", "s1", ms - 1000, ms - 1000, msg(1.0)))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m2", "s1", ms, ms, msg(2.0)))
                db.commit()
            lmap = [(str(lane), "p")]
            env = {"ANTIGRAVITY_APP_DATA_DIR": "", "XDG_STATE_HOME": str(home / ".local/state"),
                   "XDG_DATA_HOME": str(home / ".local/share")}
            opened = []
            real_open = open
            def spy_open(path, *args, **kwargs):
                opened.append(str(path))
                return real_open(path, *args, **kwargs)
            parsed = []
            real_oc_row = limit._outside._oc_row
            def spy_oc_row(mid, tc, raw):
                parsed.append(mid)
                return real_oc_row(mid, tc, raw)
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(limit._outside, "open", spy_open, create=True), \
                    mock.patch.object(limit._outside, "_oc_row", spy_oc_row):
                limit.antigravity_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW, lmap)
                self.assertNotIn(str(old_tf), opened)
                first = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW, lmap)
                self.assertEqual(parsed, ["m1", "m2"])
                self.assertAlmostEqual(sum(r[1] for r in first), 3.0)
                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m3", "s1", ms + 1000, ms + 1000, msg(0.5)))
                    db.commit()
                parsed.clear()
                second = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 10, lmap)
                # time_updated >= cursor skips older m1 while keeping the frontier m2 re-readable for same-ms updates.
                self.assertEqual(parsed, ["m2", "m3"])
                self.assertAlmostEqual(sum(r[1] for r in second), 3.5)

    def test_ledger_cost_empty_previous_keeps_unpriced_or_unread_none(self):
        # Bug it catches (E7): summarize_items([]) passed 0/0.0 into ledger_cost(), turning unread/unpriced ledgers into $0.00 and 0 tokens.
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "state"
            (state / "foreman").mkdir(parents=True)
            entry = {"time": limit.iso(MIDWEEK_NOW), "usd": None, "step": {"model": "unknown-agy", "unread": True}}
            (state / "foreman/antigravity-spend.jsonl").write_text(json.dumps(entry) + "\n")
            host = {"records": [{"repo": "p", "main": str(Path(tmp) / "p")}]}
            today, _, _ = limit.outside_totals([], host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW, {str(state): "p"})
            self.assertIsNone(today["Foreman"]["usd"])
            self.assertIsNone(today["Foreman"]["tokens"])
            self.assertEqual(today["Foreman"]["leftOut"], 1)

    def test_opencode_cursor_reads_in_place_updated_messages(self):
        # Bug it catches (F1, #4638 follow-up): opencode_lane_requests() cursored on (time_created, id) and
        # advanced sess_cur when _oc_row() returned None, permanently skipping OpenCode rows finalized in place.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home, cache, lane = root / "home", root / "cache", root / "lane"
            for d in (cache, lane):
                d.mkdir(parents=True)
            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            ms = MIDWEEK_NOW * 1000
            tick = [MIDWEEK_NOW]

            def touch_db():
                tick[0] += 1
                os.utime(oc_db, (tick[0], tick[0]))

            def body(inp, out, cost):
                return json.dumps({
                    "tokens": {"input": inp, "output": out, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": cost, "model": {"providerID": "opencode", "id": "custom"},
                })

            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?)", ("s1", None, str(lane)))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m-empty", "s1", ms, ms, "{}"))
                db.commit()
            touch_db()

            lmap = [(str(lane), "p")]
            env = {"ANTIGRAVITY_APP_DATA_DIR": "", "XDG_STATE_HOME": str(home / ".local/state"),
                   "XDG_DATA_HOME": str(home / ".local/share")}
            with mock.patch.dict(os.environ, env):
                # In-progress row with no tokens returns None and must not advance the cursor.
                r1 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                self.assertEqual(r1, [])

                # Finalize m-empty in place (same id, time_created, and time_updated).
                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("UPDATE session_message SET data = ? WHERE id = ?", (body(100, 10, 1.25), "m-empty"))
                    db.commit()
                touch_db()
                r2 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                self.assertEqual(len(r2), 1)
                self.assertAlmostEqual(r2[0][1], 1.25)
                self.assertEqual((r2[0][0][2], r2[0][0][6]), (100, 10))

                # Empty assistant row before a completed row, then finalized in place via time_updated.
                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m-empty-2", "s1", ms + 100, ms + 100, "{}"))
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m-done", "s1", ms + 200, ms + 200, body(50, 5, 0.50)))
                    db.commit()
                touch_db()
                r3 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                self.assertAlmostEqual(sum(r[1] for r in r3 if r[1] is not None), 1.75)

                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("UPDATE session_message SET time_updated = ?, data = ? WHERE id = ?",
                               (ms + 500, body(250, 25, 2.00), "m-empty-2"))
                    db.commit()
                touch_db()
                r4 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                self.assertEqual(len(r4), 3)
                self.assertAlmostEqual(sum(r[1] for r in r4 if r[1] is not None), 3.75)

                # Partial row with tokens and cost=0, finalized in place first at same time_updated, then later time_updated.
                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m-partial", "s1", ms + 600, ms + 600, body(10, 0, 0)))
                    db.commit()
                touch_db()
                r5 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                part5 = [r for r in r5 if r[0][0] == (ms + 600) / 1000.0]
                self.assertEqual((len(part5), part5[0][1], part5[0][0][2]), (1, None, 10))

                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("UPDATE session_message SET data = ? WHERE id = ?", (body(200, 20, 3.00), "m-partial"))
                    db.commit()
                touch_db()
                r6 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                part6 = [r for r in r6 if r[0][0] == (ms + 600) / 1000.0]
                self.assertEqual((len(part6), part6[0][1], part6[0][0][2], part6[0][0][6]), (1, 3.00, 200, 20))
                self.assertAlmostEqual(sum(r[1] for r in r6 if r[1] is not None), 6.75)

                with contextlib.closing(sqlite3.connect(oc_db)) as db:
                    db.execute("UPDATE session_message SET time_updated = ?, data = ? WHERE id = ?",
                               (ms + 900, body(500, 50, 4.00), "m-partial"))
                    db.commit()
                touch_db()
                r7 = limit.opencode_lane_requests(home, cache, MIDWEEK_NOW - 86400, MIDWEEK_NOW + 60, lmap)
                part7 = [r for r in r7 if r[0][0] == (ms + 600) / 1000.0]
                self.assertEqual((len(part7), part7[0][1], part7[0][0][2], part7[0][0][6]), (1, 4.00, 500, 50))
                self.assertAlmostEqual(sum(r[1] for r in r7 if r[1] is not None), 7.75)

    def test_each_project_counts_at_its_own_prices_in_force(self):
        # Bug it catches (#4730): the prices of the Board's own checkout counted the lanes of every project, so the $7 of
        # one pack priced a project at the machine's $5; and a price saved later priced the calls made before it.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            projects, cache, run = root / "home/.claude/projects", root / "cache", root / "run"
            mains = {r: root / r for r in ("proj-a", "proj-b")}
            lanes = {r: root / f"lanes/{r}" for r in mains}
            for d in (projects / "p", cache, run, *mains.values(), *lanes.values()):
                d.mkdir(parents=True)
            call = {"model": "gemini-4-neon", "inp": 1_000_000, "w5": 0, "read": 0, "out": 0}
            (projects / "p/s.jsonl").write_text(
                _claude_line(MIDWEEK_NOW - 5, "r-a", str(lanes["proj-a"]), **call)
                + _claude_line(MIDWEEK_NOW - 100, "r-b1", str(lanes["proj-b"]), **call)
                + _claude_line(MIDWEEK_NOW - 5, "r-b2", str(lanes["proj-b"]), **call))
            os.utime(projects / "p/s.jsonl", (MIDWEEK_NOW, MIDWEEK_NOW))
            host = root / "host.json"
            host.write_text(json.dumps({"records": [
                {"repo": r, "main": str(mains[r]), "lanes": {"fast": {"worktree": str(lanes[r])}}} for r in mains]}))
            rate = {n: {"gemini-4-neon": {"input": n, "output": n, "cacheRead": n}} for n in (3, 5, 7)}
            was = [{"until": limit.iso(MIDWEEK_NOW - 50), "prices": rate[3]}]
            (run / "conveyor.json").write_text(json.dumps({"records": [
                {"repo": "proj-a", "snap": {"prices": {"overrides": rate[7], "machine": rate[5], "machineWas": was}}},
                {"repo": "proj-b", "snap": {"prices": {"overrides": rate[5], "was": was}}}]}))
            script = Path(__file__).parents[1] / "dashboard_limit.sh"
            prices = subprocess.run(["bash", "-c", '. "$1" && limit_prices', "_", str(script)], check=True, text=True,
                                    capture_output=True, env={**os.environ, "RUN": str(run)}).stdout
            env = {"HOME": str(root / "home"), "PP_HOST": str(host), "PP_PRICES": prices, "CONVEYOR_SCRATCH": str(root),
                   "CONVEYOR_CODEX_REVIEW_HOME": str(root / "no-review"), "ANTIGRAVITY_APP_DATA_DIR": "",
                   "XDG_DATA_HOME": str(root / "share"), "XDG_STATE_HOME": str(root / "state")}
            buf = io.StringIO()
            # using(): the saved prices do not reach the next test.
            with mock.patch.dict(os.environ, env), mock.patch.object(limit._requests, "antigravity", return_value=None), \
                    limit._pricing.using(limit._pricing.tables_of({})), redirect_stdout(buf):
                limit.main(["", "build", "missing", str(root / "usage"), str(MIDWEEK_NOW), str(cache), str(projects),
                            str(root / "sessions"), str(mains["proj-a"])])
            out = json.loads(buf.getvalue())
            self.assertEqual({r: out["outsideByRepo"][r]["today"]["Lanes"]["usd"] for r in mains}, {"proj-a": 7.0, "proj-b": 8.0})
            self.assertEqual(out["outside"]["Lanes"]["usd"], 15.0)
            self.assertEqual(out["machineToday"]["spentUsd"], 13.0)

    def test_opencode_lane_call_counts_at_the_projects_price_over_the_reported_cost(self):
        # Bug it catches: the $2 OpenCode reported for a lane's call counted in the project's daily spend in place of the
        # $7 its pack sets. A call before the price was set, and one of a model with no price, keep the reported cost.
        # Also: a call of an alias of Gemini 4 Carbon, its cost reported or not, counted at the $2 of before December 1,
        # 2026 in place of $4.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main, lane, db_path = root / "proj-a", root / "lane", root / "share/opencode/opencode.db"
            for d in (main, lane, db_path.parent):
                d.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(db_path)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?)", ("s1", None, str(lane)))
                for mid, ago, model, cost in (("new", 5, "custom", 2), ("old", 100, "custom", 0.25), ("other", 5, "free", 0.5),
                                              ("dated", 5, "carbon", 1), ("dated0", 5, "carbon", 0)):
                    at = (MIDWEEK_NOW - ago) * 1000
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", (mid, "s1", at, at, json.dumps({
                        "tokens": {"input": 1_000_000, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                        "cost": cost, "model": {"providerID": "acme", "id": model}})))
                db.commit()
            host = {"records": [{"repo": "proj-a", "main": str(main), "lanes": {"fast": {"worktree": str(lane)}}}]}
            own = {"opencode:acme/custom": {"input": 7, "output": 7, "cacheRead": 7},
                   "gemini-4-carbon": {"aliases": ["opencode:acme/carbon"]},
                   "": {"was": [{"until": limit.iso(MIDWEEK_NOW - 50), "prices": {"opencode:acme/custom": None}}]}}
            out = _build_at_prices(root, host, {"machine": {}, "projects": {"proj-a": own}}, main)
            self.assertEqual(out["outsideLimit"]["proj-a"]["usd"]["Lanes"], 15.75)

    def _ssh_today(self, host, projects, *remotes):
        """Today's dollars of 1M input tokens run in the clone of the first of remotes (each cloned into one folder), the
        build machine over SSH: $3 at the machine's price. projects: {project: its pack's price}."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            clones, logs = [root / f"code/c{i}" for i in range(len(remotes))], root / "home/.claude/projects/p"
            logs.mkdir(parents=True)
            for clone, remote in zip(clones, remotes):
                (clone / ".conveyor").mkdir(parents=True)
                (clone / ".conveyor/project.json").write_text("{}")
                for args in (["init", "-q"], ["remote", "add", "origin", f"https://github.com/{remote}.git"]):
                    subprocess.run(["git", "-C", str(clone), *args], check=True)
            (logs / "s.jsonl").write_text(
                _claude_line(MIDWEEK_NOW - 5, "r1", str(clones[0]), model="gemini-4-neon", inp=1_000_000, w5=0, read=0, out=0))
            os.utime(logs / "s.jsonl", (MIDWEEK_NOW, MIDWEEK_NOW))

            def rate(n):
                return {"gemini-4-neon": {"input": n, "output": n, "cacheRead": n}}
            out = _build_at_prices(root, {"host": "build", "ssh": "build.example.com", "local": False, **host},
                                   {"machine": rate(3), "projects": {r: rate(n) for r, n in projects.items()}}, clones[0])
            return out["today"]["spentUsd"]

    def test_today_counts_a_local_clone_of_an_ssh_project_at_the_projects_price(self):
        # Bug it catches: with the build machine over SSH, the Board's checkout is a clone at a path no record has, so
        # Today counted it at the machine's $3 in place of its project's $7.
        recs = [{"repo": r, "main": f"/srv/none/{r}"} for r in ("proj-b", "proj-a")]
        self.assertEqual(self._ssh_today({"records": recs}, {"proj-b": 5, "proj-a": 7}, "example/proj-a"), 7.0)

    def test_today_takes_no_projects_price_when_clones_of_two_repositories_have_its_name(self):
        # Bug it catches: a clone of org1/alpha counted at the $7 of the record alpha, which can be org2/alpha.
        recs = [{"repo": "alpha", "main": "/srv/none/alpha"}]
        self.assertEqual(self._ssh_today({"records": recs}, {"alpha": 7}, "org1/alpha", "org2/alpha"), 3.0)

    def test_today_counts_at_the_sole_projects_price_with_no_records(self):
        # Bug it catches: a clone whose repository is named project, the name of the one project of a host file with no
        # records, counted at the machine's $3 in place of its pack's $7.
        self.assertEqual(self._ssh_today({"main": "/srv/none/project"}, {"project": 7}, "example/project"), 7.0)

    def test_outside_models_are_those_the_lanes_ran(self):
        # Bug it catches: the alert of a model with no price asked for a price of no model (<synthetic>, an agy call that
        # names none), or for one named with its speed, which no price in the list can answer.
        with tempfile.TemporaryDirectory() as tmp:
            lane = Path(tmp) / "lane"
            lane.mkdir()
            host = {"records": [{"repo": "p", "main": str(Path(tmp) / "p"), "lanes": {"fast": {"worktree": str(lane)}}}]}
            names = ["new-x:fast", "new-y" + limit.UNKNOWN_TIER, "<synthetic>", "unknown Antigravity model", "claude-opus-5-5"]
            rows = [[MIDWEEK_NOW - 10, m, 0, 0, 0, 0, 5] for m in names]
            ran = {}
            limit.outside_totals([(rows, [(str(lane), "s1")] * len(rows))], host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60,
                                 MIDWEEK_NOW, {}, models_out=ran)
            self.assertEqual(ran, {"p": ["claude-opus-5-5", "new-x", "new-y"]})

    def test_outside_limit_separates_local_and_remote_foreman_ledgers_and_skips_lost_reads(self):
        # Bug it catches (#4639): including local Foreman ledgers on a 1-machine setup double-counts them,
        # omitting Board Foreman ledgers on a 2-machine setup drops them, and a lost read would overwrite today's file with $0.
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "state"
            (state / "foreman").mkdir(parents=True)
            entry = {"time": limit.iso(MIDWEEK_NOW), "usd": 5.0, "step": {"model": "unknown-agy", "tokens": {"agy": 1}}}
            (state / "foreman/antigravity-spend.jsonl").write_text(json.dumps(entry) + "\n")
            host = {"records": [{"repo": "p", "main": str(Path(tmp) / "p")}]}
            lim_local, lim_remote, lim_lost, lim_fm_lost, lim_ln_part, lim_ln_all = {}, {}, {}, {}, {}, {}
            limit.outside_totals([], host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                 {str(state): "p"}, limit_out=lim_local, include_fm_ledgers=False)
            limit.outside_totals([], host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                 {str(state): "p"}, limit_out=lim_remote, include_fm_ledgers=True)
            limit.outside_totals([], host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                 {str(state): "p"}, main_lost=True, limit_out=lim_lost, include_fm_ledgers=False)
            # Bug it catches (#4639 E5): summarize_items([], partial=True) returns usd=0.0 (not None), and a partial
            # lane read with another CLI succeeding returns a non-None float; both must skip writing outside-cost.json.
            limit.outside_totals([], host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                 {str(state): "p"}, fm_lost_states=(str(state),), limit_out=lim_fm_lost, include_fm_ledgers=False)
            lane_wt = Path(tmp) / "lane"
            lane_wt.mkdir()
            lane_host = {"records": [{"repo": "p", "main": str(Path(tmp) / "p"), "lanes": {"fast": {"worktree": str(lane_wt)}}}]}
            lane_src = [([[MIDWEEK_NOW - 10, "claude-opus-5-5", 0, 0, 0, 0, 500000]], [(str(lane_wt), "s1")])]
            limit.outside_totals(lane_src, lane_host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                 {str(state): "p"}, lane_missed=[("opencode", "p", "read failed")], limit_out=lim_ln_part, include_fm_ledgers=False)
            limit.outside_totals(lane_src, lane_host, str(Path(tmp) / "p"), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                 {str(state): "p"}, lane_missed=[("opencode", None, "read failed")], limit_out=lim_ln_all, include_fm_ledgers=False)
            self.assertEqual(lim_local["p"]["usd"], {"Foreman": 0.0, "Lanes": 0.0})
            self.assertEqual(lim_remote["p"]["usd"], {"Foreman": 5.0, "Lanes": 0.0})
            self.assertNotIn("p", lim_lost)
            self.assertNotIn("p", lim_fm_lost)
            self.assertNotIn("p", lim_ln_part)
            self.assertNotIn("p", lim_ln_all)


if __name__ == "__main__":
    unittest.main()
