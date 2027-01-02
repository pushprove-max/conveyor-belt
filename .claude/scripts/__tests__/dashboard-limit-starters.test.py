# SPDX-License-Identifier: Apache-2.0
import contextlib
import importlib.util
import io
import json
import os
import sqlite3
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


def _run_build(status, usage_path, now, cache_dir, projects, sessions, roots, env, *, lane_live=None):
    buf = io.StringIO()
    with mock.patch.dict(os.environ, env, clear=False), \
            mock.patch.object(limit._requests, "_codex_cached_read", return_value=None), \
            mock.patch.object(limit._requests, "antigravity", return_value=None), \
            mock.patch.object(limit._starters, "lane_live_sessions", return_value={} if lane_live is None else lane_live), \
            redirect_stdout(buf):
        rc = limit.build(status, str(usage_path), now, str(cache_dir), str(projects),
                         str(sessions) if sessions else None, roots or [])
    return rc, json.loads(buf.getvalue())


def _claude_tool_use(at, sid, cwd, tid, cmd, entrypoint="cli"):
    return json.dumps({
        "type": "assistant", "timestamp": limit.iso(at), "sessionId": sid, "cwd": cwd, "entrypoint": entrypoint,
        "message": {"content": [{"type": "tool_use", "id": tid, "name": "Bash", "input": {"command": cmd}}]},
    }) + "\n"


def _claude_tool_result(at, sid, cwd, tid, text, entrypoint="cli", tur=None):
    rec = {
        "type": "user", "timestamp": limit.iso(at), "sessionId": sid, "cwd": cwd, "entrypoint": entrypoint,
        "message": {"content": [{"type": "tool_result", "tool_use_id": tid, "content": text}]},
    }
    if tur is not None:
        rec["toolUseResult"] = tur
    return json.dumps(rec) + "\n"


def _claude_sdk_line(at, rid, sid, cwd, inp, *, entrypoint="sdk-cli", model="claude-sonnet-5-5"):
    return json.dumps({
        "type": "assistant", "timestamp": limit.iso(at), "requestId": rid, "cwd": cwd,
        "sessionId": sid, "entrypoint": entrypoint,
        "message": {"model": model, "usage": {
            "input_tokens": inp, "cache_read_input_tokens": 0, "output_tokens": 0,
            "cache_creation": {"ephemeral_5m_input_tokens": 0, "ephemeral_1h_input_tokens": 0},
        }},
    }) + "\n"


def _codex_rollout(path, sid, start_at, cwd, source, lines=(), *, parent_id=None, thread_id=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    meta_payload = {"id": thread_id or sid, "cwd": cwd, "source": source, "timestamp": limit.iso(start_at)}
    if parent_id:
        meta_payload["parent_thread_id"] = parent_id
    out = [json.dumps({"type": "session_meta", "timestamp": limit.iso(start_at), "payload": meta_payload})]
    out.extend(json.dumps(x) for x in lines)
    path.write_text("\n".join(out) + "\n")
    os.utime(path, (start_at + 60, start_at + 60))


def _codex_usage(at, rid, model="gpt-5-codex", inp=1_000_000, cached=0, write=0, out=0, tier="default"):
    return [
        {"type": "event_msg", "timestamp": limit.iso(at), "payload": {
            "type": "thread_settings_applied", "thread_settings": {"model": model, "service_tier": tier},
        }},
        {"type": "token_usage_record", "timestamp": limit.iso(at), "payload": {
            "response_id": rid, "usage": {
                "input_tokens": inp, "cached_input_tokens": cached,
                "cache_write_input_tokens": write, "output_tokens": out,
            },
        }},
    ]


def _setup_cli_env(root, host_obj):
    home = root / "home"
    cache = root / "cache"
    sessions = root / "sessions"
    projects = home / ".claude/projects/p"
    for d in (projects, cache, sessions):
        d.mkdir(parents=True, exist_ok=True)
    host = root / "host.json"
    host.write_text(json.dumps(host_obj))
    env = {
        "HOME": str(home), "PP_HOST": str(host), "CONVEYOR_SCRATCH": str(root),
        "CONVEYOR_CODEX_REVIEW_HOME": str(root / "no-review"),
        "XDG_DATA_HOME": str(home / ".local/share"),
        "XDG_STATE_HOME": str(home / ".local/state"),
        "ANTIGRAVITY_APP_DATA_DIR": "",
    }
    return home, cache, projects, sessions, env


class StarterCliAttribution(unittest.TestCase):
    def test_claude_foreman_detached_codex_and_scratch_all_clis_with_children(self):
        # Bug it catches (#4981 D1/D2): detached codex exec in checkout and claude -p, agy, opencode run
        # (and their child sessions) in scratch folders were dropped from Foreman row, outside-cost.json, and outside-models.json.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            scratch = root / "scratch"
            (proj / "conveyor/state/foreman").mkdir(parents=True)
            scratch.mkdir()
            (proj / "conveyor/state/foreman/session").write_text("fm-cl\n")
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj)}]},
            )
            t0 = MIDWEEK_NOW - 600
            fm_lines = [
                _claude_line(t0, "r-fm-0", str(proj), sess="fm-cl", model="claude-sonnet-5-5", inp=1_000_000, w5=0, read=0, out=0),
                _claude_tool_use(t0, "fm-cl", str(proj), "tcx", "codex exec -m gpt-5-codex 'build' & echo $!"),
                _claude_tool_result(t0 + 46, "fm-cl", str(proj), "tcx", "12345"),
                _claude_tool_use(t0 + 120, "fm-cl", str(proj), "tcl", "claude -p 'review'"),
                _claude_tool_result(t0 + 130, "fm-cl", str(proj), "tcl", "ok"),
                _claude_tool_use(t0 + 220, "fm-cl", str(proj), "tag", "agy -p 'check'"),
                _claude_tool_result(t0 + 230, "fm-cl", str(proj), "tag", "ok"),
                _claude_tool_use(t0 + 320, "fm-cl", str(proj), "toc", "opencode run 'plan'"),
                _claude_tool_result(t0 + 330, "fm-cl", str(proj), "toc", "ok"),
                _claude_tool_use(t0 + 420, "fm-cl", str(proj), "tscr", "bash scripts/helper.sh"),
                _claude_tool_result(t0 + 430, "fm-cl", str(proj), "tscr", "ok"),
            ]
            (projects / "fm.jsonl").write_text("".join(fm_lines))
            os.utime(projects / "fm.jsonl", (MIDWEEK_NOW, MIDWEEK_NOW))

            _codex_rollout(
                sessions / "rollout-cx-1.jsonl", "cx-1", t0 + 3, str(proj), "exec",
                _codex_usage(t0 + 500, "cx-r1", model="claude-sonnet-5-5", inp=1_000_000),
            )
            _codex_rollout(
                sessions / "rollout-cx-child.jsonl", "cx-child", t0 + 400, str(proj),
                {"subagent": {"thread_spawn": {"parent_thread_id": "cx-1"}}},
                _codex_usage(t0 + 405, "cx-rc1", model="claude-sonnet-5-5", inp=500_000),
                parent_id="cx-1",
            )
            (projects / "sub.jsonl").write_text(
                json.dumps({"type": "user", "timestamp": limit.iso(t0 + 125), "sessionId": "cl-sub", "cwd": str(scratch), "entrypoint": "sdk-cli"}) + "\n"
                + _claude_sdk_line(t0 + 128, "r-sub", "cl-sub", str(scratch), 500_000)
            )
            os.utime(projects / "sub.jsonl", (MIDWEEK_NOW, MIDWEEK_NOW))

            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT, spawner_conversation_id TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-sub", json.dumps([f"file://{scratch}"]), "", ""))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-kid", json.dumps([f"file://{scratch}"]), "ag-sub", ""))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-scr", json.dumps([f"file://{proj}"]), "", ""))
                db.commit()
            for cid, at, rid, inp in (
                ("ag-sub", t0 + 225, "ag-r1", 1_000_000),
                ("ag-kid", t0 + 500, "ag-r2", 500_000),
                ("ag-scr", t0 + 425, "ag-r3", 2_000_000),
            ):
                tf = agy_dir / f"brain/{cid}/.system_generated/logs/transcript_full.jsonl"
                tf.parent.mkdir(parents=True)
                tf.write_text(json.dumps({
                    "step_index": 1, "response_id": rid, "model": "gemini-4-neon-high",
                    "input_tokens": inp, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(at),
                }) + "\n")
                os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))

            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-sub", None, str(scratch), (t0 + 325) * 1000))
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-kid", "oc-sub", str(scratch), (t0 + 500) * 1000))
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-scr", None, str(proj), (t0 + 425) * 1000))
                for mid, sid, at, cost in (("om1", "oc-sub", t0 + 326, 1.5), ("om2", "oc-kid", t0 + 501, 0.5), ("om3", "oc-scr", t0 + 426, 9.0)):
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", (mid, sid, at * 1000, at * 1000, json.dumps({
                        "tokens": {"input": 100, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                        "cost": cost, "model": {"providerID": "opencode", "id": "custom"},
                    })))
                db.commit()

            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out["outside"]["Foreman"]["usd"], 12.5)
            self.assertAlmostEqual(out["outsideLimit"]["proj-a"]["usd"]["Foreman"], 12.5)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["today"]["Foreman"]["usd"], 12.5)
            self.assertIn("claude-sonnet-5-5", out["outsideModels"]["proj-a"])
            self.assertIn("gemini-4-neon-high", out["outsideModels"]["proj-a"])
            self.assertIn("opencode:opencode/custom", out["outsideModels"]["proj-a"])
            _, out2 = _run_build("missing", root / "usage", MIDWEEK_NOW + 30, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out2["outside"]["Foreman"]["usd"], 12.5)

    def test_foremen_and_lanes_on_all_four_clis_start_scratch_runs(self):
        # Bug it catches (#4981 D3/D4): interactive Foremen (Codex, Antigravity, OpenCode) and fast/research lanes
        # on all four CLIs starting CLI runs in scratch folders were dropped from Foreman/Lanes totals and outside-cost.json.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            fast = root / "lanes/fast"
            research = root / "lanes/research"
            scratch = root / "scratch"
            for d in (proj / "conveyor/state/foreman", fast, research, scratch):
                d.mkdir(parents=True)
            (proj / "conveyor/state/foreman/session").write_text("fm-cx\n")
            (proj / "conveyor/state/foreman/former").write_text("fm-ag\nfm-oc\n")
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj), "lanes": {
                    "fast": {"worktree": str(fast)},
                    "research": {"worktree": str(research)},
                }}]},
            )
            t0 = MIDWEEK_NOW - 1000
            _codex_rollout(
                sessions / "rollout-fm.jsonl", "fm-cx", t0, str(proj), "cli",
                [
                    {"type": "response_item", "timestamp": limit.iso(t0), "payload": {
                        "type": "function_call", "call_id": "fc1", "name": "exec_command",
                        "arguments": json.dumps({"cmd": "claude -p 'from codex fm'"}),
                    }},
                    {"type": "response_item", "timestamp": limit.iso(t0 + 10), "payload": {
                        "type": "function_call_output", "call_id": "fc1", "output": "ok",
                    }},
                ],
            )
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT, spawner_conversation_id TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("fm-ag", json.dumps([f"file://{proj}"]), "", ""))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ln-ag", json.dumps([f"file://{research}"]), "", ""))
                db.commit()
            for cid, cmd, at in (("fm-ag", "codex exec 'from agy fm'", t0 + 100), ("ln-ag", "claude -p 'from agy lane'", t0 + 500)):
                tf = agy_dir / f"brain/{cid}/.system_generated/logs/transcript_full.jsonl"
                tf.parent.mkdir(parents=True)
                tf.write_text("\n".join(json.dumps(x) for x in [
                    {"step_index": 1, "step_type": "assistant", "created_at": limit.iso(at), "tool_calls": [
                        {"id": "c1", "name": "run_command", "args": {"CommandLine": json.dumps(cmd)}},
                    ]},
                    {"step_index": 2, "step_type": "generic", "created_at": limit.iso(at + 10), "tool_use_id": "c1", "content": "ok"},
                ]) + "\n")
                os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))

            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)")
                for sid, d, cmd, at in (
                    ("fm-oc", str(proj), "agy -p 'from oc fm'", t0 + 200),
                    ("ln-oc", str(fast), "codex exec 'from oc lane'", t0 + 600),
                ):
                    db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", (sid, None, d, at * 1000))
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", (f"m-{sid}", sid, at * 1000, (at + 10) * 1000, "{}"))
                    db.execute("INSERT INTO session_part VALUES (?,?,?,?,?,?,?)", (
                        sid, f"m-{sid}", 0, "tool", f"call-{sid}", (at + 10) * 1000,
                        json.dumps({"tool": "bash", "state": {"status": "completed", "input": {"command": cmd}, "output": "ok",
                                                              "time": {"start": at * 1000, "end": (at + 10) * 1000}}}),
                    ))
                db.commit()

            (projects / "ln-cl.jsonl").write_text(
                _claude_tool_use(t0 + 300, "ln-cl", str(research), "t1", "opencode run 'from cl lane'")
                + _claude_tool_result(t0 + 310, "ln-cl", str(research), "t1", "ok")
            )
            (projects / "cl-from-cx-fm.jsonl").write_text(
                _claude_sdk_line(t0 + 5, "c-fm-cx", "cl-from-cx-fm", str(scratch), 500_000)
            )
            (projects / "cl-from-ag-ln.jsonl").write_text(
                _claude_sdk_line(t0 + 505, "c-ln-ag", "cl-from-ag-ln", str(scratch), 250_000)
            )
            for name in ("ln-cl.jsonl", "cl-from-cx-fm.jsonl", "cl-from-ag-ln.jsonl"):
                os.utime(projects / name, (MIDWEEK_NOW, MIDWEEK_NOW))
            _codex_rollout(
                sessions / "rollout-ln-cx.jsonl", "ln-cx", t0 + 400, str(fast), "cli",
                [
                    {"type": "response_item", "timestamp": limit.iso(t0 + 400), "payload": {
                        "type": "function_call", "call_id": "fc2", "name": "exec_command",
                        "arguments": json.dumps({"cmd": "agy -p 'from cx lane'"}),
                    }},
                    {"type": "response_item", "timestamp": limit.iso(t0 + 410), "payload": {
                        "type": "function_call_output", "call_id": "fc2", "output": "ok",
                    }},
                ],
            )
            _codex_rollout(sessions / "rollout-from-ag-fm.jsonl", "cx-from-ag-fm", t0 + 105, str(scratch), "exec",
                           _codex_usage(t0 + 108, "rx1", model="claude-sonnet-5-5", inp=1_000_000))
            _codex_rollout(sessions / "rollout-from-oc-ln.jsonl", "cx-from-oc-ln", t0 + 605, str(scratch), "exec",
                           _codex_usage(t0 + 608, "rx2", model="claude-sonnet-5-5", inp=500_000))

            for cid, at, inp in (("ag-from-oc-fm", t0 + 205, 1_000_000), ("ag-from-cx-ln", t0 + 405, 500_000)):
                with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                    db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", (cid, json.dumps([f"file://{scratch}"]), "", ""))
                    db.commit()
                tf = agy_dir / f"brain/{cid}/.system_generated/logs/transcript_full.jsonl"
                tf.parent.mkdir(parents=True)
                tf.write_text(json.dumps({
                    "step_index": 1, "response_id": cid, "model": "gemini-4-neon-high",
                    "input_tokens": inp, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(at),
                }) + "\n")
                os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))

            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-from-cl-ln", None, str(scratch), (t0 + 305) * 1000))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m-oc-cl", "oc-from-cl-ln", (t0 + 306) * 1000, (t0 + 306) * 1000, json.dumps({
                    "tokens": {"input": 100, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": 1.25, "model": {"providerID": "opencode", "id": "custom"},
                })))
                db.commit()

            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out["outside"]["Foreman"]["usd"], 6.0)
            self.assertAlmostEqual(out["outsideLimit"]["proj-a"]["usd"]["Foreman"], 6.0)
            self.assertAlmostEqual(out["outside"]["Lanes"]["usd"], 4.25)
            self.assertAlmostEqual(out["outsideLimit"]["proj-a"]["usd"]["Lanes"], 4.25)

    def test_three_day_old_run_owner_exclusions_spend_dedupe_and_tiebreak(self):
        # Bug it catches (#4981 D5/D6/D7): 3-day-old missing runs stayed out of 7-day cost, manual/interactive runs
        # or spend-file sessions double-counted, and overlapping Foremen/lanes counted a run twice.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj_a = root / "proj-a"
            proj_b = root / "proj-b"
            lane_a = root / "lanes/a-fast"
            scratch = root / "scratch"
            card_wt = root / "cards/c20261230T120000-proj-a-9"
            for d in (proj_a / "conveyor/state/foreman", proj_a / "conveyor/state/plans",
                      proj_b / "conveyor/state/foreman", lane_a, scratch, card_wt):
                d.mkdir(parents=True)
            (proj_a / "conveyor/state/foreman/session").write_text("fm-a\n")
            (proj_a / "conveyor/state/foreman/former").write_text("fm-old\n")
            (proj_b / "conveyor/state/foreman/session").write_text("fm-b\n")
            (proj_a / "conveyor/state/plans/spend.jsonl").write_text(
                json.dumps({"time": limit.iso(MIDWEEK_NOW), "usd": 1.0, "step": {"cli": "codex", "cxThread": {"id": "cx-plan"}, "tokens": {"codex": 1}}}) + "\n"
            )
            (proj_a / "conveyor/state/foreman/antigravity-spend.jsonl").write_text(
                json.dumps({"time": limit.iso(MIDWEEK_NOW), "base": {"id": "ag-spent"}, "usd": 1.0, "step": {"model": "gemini-4-neon", "tokens": {"agy": 1}}}) + "\n"
            )
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [
                    {"repo": "proj-a", "main": str(proj_a), "lanes": {"fast": {"worktree": str(lane_a)}}},
                    {"repo": "proj-b", "main": str(proj_b)},
                ]},
            )
            three_days_ago = MIDWEEK_NOW - 3 * 86400
            t0 = MIDWEEK_NOW - 600
            (projects / "fm-old.jsonl").write_text(
                _claude_tool_use(three_days_ago, "fm-old", str(proj_a), "old1", "codex exec '3d'")
                + _claude_tool_result(three_days_ago + 10, "fm-old", str(proj_a), "old1", "ok")
                + _claude_tool_use(three_days_ago + 100, "fm-old", str(proj_a), "old-open", "codex exec 'stale'")
            )
            (projects / "fm-a.jsonl").write_text(
                _claude_tool_use(t0, "fm-a", str(proj_a), "ta", "codex exec 'a'")
                + _claude_tool_result(t0 + 60, "fm-a", str(proj_a), "ta", "ok")
            )
            (projects / "fm-b.jsonl").write_text(
                _claude_tool_use(t0 + 10, "fm-b", str(proj_b), "tb", "codex exec 'b'")
                + _claude_tool_result(t0 + 60, "fm-b", str(proj_b), "tb", "ok")
            )
            (projects / "ln-a.jsonl").write_text(
                _claude_tool_use(t0 + 20, "ln-a", str(lane_a), "tl", "codex exec 'l'")
                + _claude_tool_result(t0 + 60, "ln-a", str(lane_a), "tl", "ok")
            )
            (projects / "cl-manual.jsonl").write_text(
                _claude_sdk_line(t0 + 30, "r-manual-cl", "cl-manual", str(proj_a), 2_000_000, entrypoint="cli")
            )
            for name in ("fm-old.jsonl", "fm-a.jsonl", "fm-b.jsonl", "ln-a.jsonl", "cl-manual.jsonl"):
                os.utime(projects / name, (MIDWEEK_NOW, MIDWEEK_NOW))
            _codex_rollout(sessions / "r-3d.jsonl", "cx-3d", three_days_ago + 2, str(scratch), "exec",
                           _codex_usage(three_days_ago + 5, "r3d", model="claude-sonnet-5-5", inp=1_000_000))
            _codex_rollout(sessions / "r-in-a.jsonl", "cx-in-a", t0 + 25, str(proj_a), "exec",
                           _codex_usage(t0 + 28, "ra", model="claude-sonnet-5-5", inp=500_000))
            _codex_rollout(sessions / "r-scratch.jsonl", "cx-scratch", t0 + 25, str(scratch), "exec",
                           _codex_usage(t0 + 28, "rs", model="claude-sonnet-5-5", inp=750_000))
            _codex_rollout(sessions / "r-cli.jsonl", "cx-cli", t0 + 25, str(proj_a), "cli",
                           _codex_usage(t0 + 28, "rc", model="claude-sonnet-5-5", inp=3_000_000))
            _codex_rollout(sessions / "r-owner.jsonl", "cx-owner", MIDWEEK_NOW - 10, str(proj_a), "exec",
                           _codex_usage(MIDWEEK_NOW - 5, "ro", model="claude-sonnet-5-5", inp=3_000_000))
            _codex_rollout(sessions / "r-card.jsonl", "cx-card", t0 + 25, str(card_wt), "exec",
                           _codex_usage(t0 + 28, "rcd", model="claude-sonnet-5-5", inp=3_000_000))
            _codex_rollout(sessions / "r-plan.jsonl", "cx-plan", t0 + 25, str(proj_a), "exec",
                           _codex_usage(t0 + 28, "rp", model="claude-sonnet-5-5", inp=3_000_000))

            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj_a)], env)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["today"]["Foreman"]["usd"], 2.0)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["week"]["Foreman"]["usd"], 4.0)
            self.assertAlmostEqual(out["outsideLimit"]["proj-a"]["usd"]["Foreman"], 1.0)
            self.assertAlmostEqual(out["outsideLimit"]["proj-a"]["usd"]["Lanes"], 1.5)
            self.assertEqual(out["outsideByRepo"]["proj-b"]["today"]["Foreman"]["usd"], 0.0)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["today"]["Lanes"]["usd"], 1.5)
            self.assertAlmostEqual(out["outside"]["Foreman"]["usd"], 2.0)
            self.assertAlmostEqual(out["outsideWeek"]["Foreman"]["usd"], 4.0)
            self.assertAlmostEqual(out["outside"]["Lanes"]["usd"], 1.5)

    def test_unreadable_spend_file_marks_only_owning_foreman_partial(self):
        # Bug it catches (#4981): an unreadable spend file silently skipped exclusions and could double-count.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj_a = root / "proj-a"
            proj_b = root / "proj-b"
            (proj_a / "conveyor/state/plans").mkdir(parents=True)
            (proj_b / "conveyor/state").mkdir(parents=True)
            bad = proj_a / "conveyor/state/plans/spend.jsonl"
            bad.write_text("not-json\n")
            host = {"records": [{"repo": "proj-a", "main": str(proj_a)}, {"repo": "proj-b", "main": str(proj_b)}]}
            holders = {str(proj_a / "conveyor/state"): "proj-a", str(proj_b / "conveyor/state"): "proj-b"}
            fm_lost = []
            limit._starters.excluded_session_ids(holders, lost_states=fm_lost)
            lim = {}
            _, _, by_repo = limit.outside_totals([], host, str(proj_a), MIDWEEK_NOW - 60, MIDWEEK_NOW - 60, MIDWEEK_NOW,
                                                 holders, fm_lost_states=fm_lost, limit_out=lim)
            self.assertTrue(by_repo["proj-a"]["today"]["Foreman"]["partial"])
            self.assertFalse(by_repo["proj-a"]["today"]["Lanes"]["partial"])
            self.assertFalse(by_repo["proj-b"]["today"]["Foreman"]["partial"])
            self.assertNotIn("proj-a", lim)
            self.assertIn("proj-b", lim)

    def test_bg_command_stays_open_until_task_notification_and_updates_incrementally(self):
        # Bug it catches (#4981): background commands closed at launch instead of task end,
        # missing CLI runs started while the background command ran.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            scratch = root / "scratch"
            (proj / "conveyor/state/foreman").mkdir(parents=True)
            scratch.mkdir()
            (proj / "conveyor/state/foreman/session").write_text("fm-bg\n")
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj)}]},
            )
            t0 = MIDWEEK_NOW - 600
            fm_file = projects / "fm-bg.jsonl"
            fm_file.write_text(
                _claude_tool_use(t0, "fm-bg", str(proj), "tbg", "codex exec 'bg'")
                + _claude_tool_result(t0 + 1, "fm-bg", str(proj), "tbg", "Started", tur={"backgroundTaskId": "bg-1"})
            )
            os.utime(fm_file, (t0 + 1, t0 + 1))
            _codex_rollout(sessions / "r-bg.jsonl", "cx-bg", t0 + 200, str(scratch), "exec",
                           _codex_usage(t0 + 205, "rbg", model="claude-sonnet-5-5", inp=1_000_000))
            _, out1 = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out1["outside"]["Foreman"]["usd"], 2.0)
            with fm_file.open("a") as fh:
                fh.write(json.dumps({
                    "type": "user", "timestamp": limit.iso(t0 + 300), "sessionId": "fm-bg", "cwd": str(proj),
                    "message": {"content": "<task-notification><task-id>bg-1</task-id><status>completed</status></task-notification>"},
                }) + "\n")
            os.utime(fm_file, (MIDWEEK_NOW + 10, MIDWEEK_NOW + 10))
            _codex_rollout(sessions / "r-late.jsonl", "cx-late", t0 + 400, str(scratch), "exec",
                           _codex_usage(t0 + 405, "rlate", model="claude-sonnet-5-5", inp=1_000_000))
            _, out2 = _run_build("missing", root / "usage", MIDWEEK_NOW + 20, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out2["outside"]["Foreman"]["usd"], 2.0)

    def test_e1_unsafe_agy_id_and_symlink_rejected_and_e4_transcript_jsonl(self):
        # Bug it catches (#4981 E1/E4): unsafe conversation_id or symlink escaped Antigravity root,
        # and transcript.jsonl lane commands were skipped when transcript_full.jsonl was absent.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            lane = root / "lanes/research"
            scratch = root / "scratch"
            outside = root / "outside"
            for d in (proj / "conveyor/state/foreman", lane, scratch, outside / "brain/esc/.system_generated/logs"):
                d.mkdir(parents=True)
            (outside / "brain/esc/.system_generated/logs/transcript_full.jsonl").write_text(json.dumps({
                "step_index": 1, "response_id": "esc-1", "model": "gemini-4-neon-high",
                "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(MIDWEEK_NOW - 10),
            }) + "\n")
            home, cache, _projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj), "lanes": {"research": {"worktree": str(lane)}}}]},
            )
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            t0 = MIDWEEK_NOW - 300
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT, spawner_conversation_id TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", (str(outside / "brain/esc"), json.dumps([f"file://{lane}"]), "", ""))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ln-fallback", json.dumps([f"file://{lane}"]), "", ""))
                db.commit()
            tf = agy_dir / "brain/ln-fallback/.system_generated/logs/transcript.jsonl"
            tf.parent.mkdir(parents=True)
            tf.write_text("\n".join(json.dumps(x) for x in [
                {"step_index": 1, "step_type": "assistant", "created_at": limit.iso(t0), "tool_calls": [
                    {"id": "c1", "name": "run_command", "args": {"CommandLine": json.dumps("codex exec 'from transcript.jsonl'")}},
                ]},
                {"step_index": 2, "step_type": "generic", "created_at": limit.iso(t0 + 10), "tool_use_id": "c1", "content": "ok"},
            ]) + "\n")
            os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))
            _codex_rollout(sessions / "r-e4.jsonl", "cx-e4", t0 + 3, str(scratch), "exec",
                           _codex_usage(t0 + 5, "re4", model="claude-sonnet-5-5", inp=1_000_000))
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out["outside"]["Lanes"]["usd"], 2.0)
            self.assertTrue(out["outside"]["Lanes"]["partial"])

            # Also verify a symlinked transcript under a valid ID is rejected by open_validated_regular.
            sym_dir = agy_dir / "brain/sym-conv/.system_generated/logs"
            sym_dir.mkdir(parents=True)
            (sym_dir / "transcript_full.jsonl").symlink_to(outside / "brain/esc/.system_generated/logs/transcript_full.jsonl")
            missed = []
            res, _ = limit._starters.scan_jsonl_commands(
                str(sym_dir / "transcript_full.jsonl"), "antigravity", None, MIDWEEK_NOW - 86400,
                missed_cb=lambda p, e: missed.append((p, e)), allowed_roots=[str(agy_dir)],
            )
            self.assertIsNone(res)
            self.assertTrue(missed)

    def test_e2_starter_sig_handles_mixed_end_none_and_float(self):
        # Bug it catches (#4981 E2): two launches at the same timestamp with float vs None end crashed starter_sig().
        w_done = ("Foreman", "proj-a", "/p", 100.0, 120.0, "opencode run 'a'", True, 120.0)
        w_open = ("Foreman", "proj-a", "/p", 100.0, None, "opencode run 'b'", True, 100.0)
        sig1 = limit._starters.starter_sig([w_done, w_open], "opencode")
        sig2 = limit._starters.starter_sig([w_open, w_done], "opencode")
        self.assertTrue(sig1)
        self.assertEqual(sig1, sig2)

    def test_e3_private_foreman_profiles_and_client_json_not_skipped_as_starter(self):
        # Bug it catches (#4981 E3 / F1): managed OpenCode Foremen run with deny_all and no native tools
        # (conveyor/pylib/foreman/step.py:208), so client.json excludes nativeId from cost double-counting
        # without suppressing starter scanning for interactive OpenCode Foremen in the user DB.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            scratch = root / "scratch"
            fm_dir = proj / "conveyor/state/foreman"
            oc_priv = fm_dir / "clients/opencode/data/opencode/opencode.db"
            for d in (oc_priv.parent, scratch):
                d.mkdir(parents=True)
            (fm_dir / "session").write_text("fm-opencode-1\n")
            (fm_dir / "former").write_text("ses_int\n")
            (fm_dir / "client.json").write_text(json.dumps({"mark": "fm-opencode-1", "cli": "opencode", "nativeId": "ses_priv", "root": str(proj)}))
            t0 = MIDWEEK_NOW - 300
            # Managed profile contains only deny_all step parts (step-start, text, step-finish) — no bash tool.
            with contextlib.closing(sqlite3.connect(oc_priv)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("ses_priv", None, str(proj), t0 * 1000))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m1", "ses_priv", t0 * 1000, (t0 + 10) * 1000, json.dumps({
                    "tokens": {"input": 100, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                    "cost": 5.0, "model": {"providerID": "opencode", "id": "custom"},
                })))
                for ordinal, ptype, pdata in (
                    (0, "step-start", {"type": "step-start"}),
                    (1, "text", {"type": "text", "text": '{"reply":{"text":"ok"}}'}),
                    (2, "step-finish", {"type": "step-finish", "reason": "stop"}),
                ):
                    db.execute("INSERT INTO session_part VALUES (?,?,?,?,?,?,?)", (
                        "ses_priv", "m1", ordinal, ptype, None, (t0 + 10) * 1000, json.dumps(pdata),
                    ))
                db.commit()
            home, cache, _projects, sessions, env = _setup_cli_env(root, {"records": [{"repo": "proj-a", "main": str(proj)}]})
            # Interactive OpenCode Foreman in user XDG DB can run bash.
            oc_user = home / ".local/share/opencode/opencode.db"
            oc_user.parent.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(oc_user)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("ses_int", None, str(proj), t0 * 1000))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("mi", "ses_int", t0 * 1000, (t0 + 10) * 1000, "{}"))
                db.execute("INSERT INTO session_part VALUES (?,?,?,?,?,?,?)", (
                    "ses_int", "mi", 0, "tool", "call-int", (t0 + 10) * 1000,
                    json.dumps({"tool": "bash", "state": {"status": "completed", "input": {"command": "codex exec 'int'"}, "output": "ok",
                                                          "time": {"start": t0 * 1000, "end": (t0 + 10) * 1000}}}),
                ))
                db.commit()
            cost_excl, starter_excl = limit._starters.spend_exclusions({str(proj / "conveyor/state"): "proj-a"}, cache_dir=str(cache))
            self.assertIn("ses_priv", cost_excl)
            self.assertNotIn("ses_priv", starter_excl)
            _codex_rollout(sessions / "r-int.jsonl", "cx-int", t0 + 3, str(scratch), "exec",
                           _codex_usage(t0 + 5, "rint", model="claude-sonnet-5-5", inp=1_000_000))
            _codex_rollout(sessions / "r-unclaimed.jsonl", "cx-un", t0 - 120, str(scratch), "exec",
                           _codex_usage(t0 - 118, "run", model="claude-sonnet-5-5", inp=1_000_000))
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertAlmostEqual(out["outside"]["Foreman"]["usd"], 2.0)

    def test_e5_e6_plan_worktree_excluded_and_closed_lane_does_not_claim_later_manual_run(self):
        # Bug it catches (#4981 E5/E6): Antigravity plan in $CARDS/plans/<hex>.<n> without agyId double-counted
        # into Foreman, and a closed lane with an abandoned open command claimed a later manual run.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            lane = root / "lanes/fast"
            plan_wt = root / "cards/plans/0123456789ab.1"
            for d in (proj / "conveyor/state/foreman", proj / "conveyor/state/plans", lane, plan_wt):
                d.mkdir(parents=True)
            (proj / "conveyor/state/foreman/session").write_text("fm-cl\n")
            (proj / "conveyor/state/plans/spend.jsonl").write_text(
                json.dumps({"time": limit.iso(MIDWEEK_NOW), "usd": 1.0, "step": {"cli": "antigravity", "model": "gemini-4-neon-high", "tokens": {"claude": 1}}}) + "\n"
            )
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj), "lanes": {"fast": {"worktree": str(lane)}}}]},
            )
            t0 = MIDWEEK_NOW - 600
            (projects / "fm-cl.jsonl").write_text(
                _claude_tool_use(t0, "fm-cl", str(proj), "tp", "conveyor.sh plan start --cli antigravity")
                + _claude_tool_result(t0 + 10, "fm-cl", str(proj), "tp", "ok")
            )
            (projects / "ln-abandoned.jsonl").write_text(
                _claude_tool_use(t0, "ln-abandoned", str(lane), "ta", "codex exec 'abandoned'")
            )
            for name in ("fm-cl.jsonl", "ln-abandoned.jsonl"):
                os.utime(projects / name, (t0 + 10, t0 + 10))
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT, spawner_conversation_id TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-plan", json.dumps([f"file://{plan_wt}"]), "", ""))
                db.commit()
            tf = agy_dir / "brain/ag-plan/.system_generated/logs/transcript_full.jsonl"
            tf.parent.mkdir(parents=True)
            tf.write_text(json.dumps({
                "step_index": 1, "response_id": "rp1", "model": "gemini-4-neon-high",
                "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(t0 + 5),
            }) + "\n")
            os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))
            _codex_rollout(sessions / "r-manual.jsonl", "cx-manual", t0 + 300, str(proj), "exec",
                           _codex_usage(t0 + 305, "rman", model="claude-sonnet-5-5", inp=1_000_000))
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertEqual(out["outside"]["Foreman"]["usd"], 0.0)
            self.assertEqual(out["outside"]["Lanes"]["usd"], 0.0)

    def test_e7_child_sessions_keep_parent_project(self):
        # Bug it catches (#4981 E7): child Codex/Antigravity/OpenCode sessions with a cwd/workspace in another
        # Foreman's checkout switched projects instead of staying with their parent run.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj_a = root / "proj-a"
            proj_b = root / "proj-b"
            scratch = root / "scratch"
            for d in (proj_a / "conveyor/state/foreman", proj_b / "conveyor/state/foreman", scratch):
                d.mkdir(parents=True)
            (proj_a / "conveyor/state/foreman/session").write_text("fm-a\n")
            (proj_b / "conveyor/state/foreman/session").write_text("fm-b\n")
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj_a)}, {"repo": "proj-b", "main": str(proj_b)}]},
            )
            t0 = MIDWEEK_NOW - 600
            (projects / "fm-a.jsonl").write_text(
                _claude_tool_use(t0, "fm-a", str(proj_a), "ta", "codex exec 'a' && agy -p 'a' && opencode run 'a'")
                + _claude_tool_result(t0 + 30, "fm-a", str(proj_a), "ta", "ok")
            )
            (projects / "fm-b.jsonl").write_text(
                _claude_tool_use(t0 + 10, "fm-b", str(proj_b), "tb", "codex exec 'b' && agy -p 'b' && opencode run 'b'")
                + _claude_tool_result(t0 + 40, "fm-b", str(proj_b), "tb", "ok")
            )
            for name in ("fm-a.jsonl", "fm-b.jsonl"):
                os.utime(projects / name, (MIDWEEK_NOW, MIDWEEK_NOW))
            # Parent starts at t0 + 15 in scratch -> latest starter is fm-b (t0 + 10).
            # Child runs in proj-a checkout -> must still stay with fm-b!
            _codex_rollout(sessions / "r-parent.jsonl", "cx-p", t0 + 15, str(scratch), "exec",
                           _codex_usage(t0 + 18, "rp", model="claude-sonnet-5-5", inp=1_000_000))
            _codex_rollout(sessions / "r-child.jsonl", "cx-c", t0 + 20, str(proj_a),
                           {"subagent": {"thread_spawn": {"parent_thread_id": "cx-p"}}},
                           _codex_usage(t0 + 22, "rc", model="claude-sonnet-5-5", inp=500_000), parent_id="cx-p")
            agy_dir = home / ".gemini/antigravity-cli"
            agy_dir.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(agy_dir / "conversation_summaries.db")) as db:
                db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, parent_conversation_id TEXT, spawner_conversation_id TEXT)")
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-p", json.dumps([f"file://{scratch}"]), "", ""))
                db.execute("INSERT INTO conversation_summaries VALUES (?,?,?,?)", ("ag-c", json.dumps([f"file://{proj_a}"]), "ag-p", ""))
                db.commit()
            for cid, inp in (("ag-p", 1_000_000), ("ag-c", 500_000)):
                tf = agy_dir / f"brain/{cid}/.system_generated/logs/transcript_full.jsonl"
                tf.parent.mkdir(parents=True)
                tf.write_text(json.dumps({
                    "step_index": 1, "response_id": cid, "model": "gemini-4-neon-high",
                    "input_tokens": inp, "cache_read_tokens": 0, "output_tokens": 0, "created_at": limit.iso(t0 + 15),
                }) + "\n")
                os.utime(tf, (MIDWEEK_NOW, MIDWEEK_NOW))
            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-p", None, str(scratch), (t0 + 15) * 1000))
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-c", "oc-p", str(proj_a), (t0 + 20) * 1000))
                for mid, sid, cost in (("mp", "oc-p", 1.0), ("mc", "oc-c", 0.5)):
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", (mid, sid, (t0 + 16) * 1000, (t0 + 16) * 1000, json.dumps({
                        "tokens": {"input": 100, "output": 0, "reasoning": 0, "cache": {"read": 0, "write": 0}},
                        "cost": cost, "model": {"providerID": "opencode", "id": "custom"},
                    })))
                db.commit()
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj_a)], env)
            self.assertEqual(out["outsideByRepo"]["proj-a"]["today"]["Foreman"]["usd"], 0.0)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-b"]["today"]["Foreman"]["usd"], 9.0)

    def test_e8_e10_incremental_exclusions_opencode_cursor_and_malformed_command_partial(self):
        # Bug it catches (#4981 E8/E10): malformed JSONL/OpenCode command lines silently skipped records
        # without marking partial, and cached bad spend/command records cleared partial on the next refresh.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            (proj / "conveyor/state/foreman").mkdir(parents=True)
            (proj / "conveyor/state/plans").mkdir(parents=True)
            (proj / "conveyor/state/foreman/session").write_text("fm-bad\n")
            home, cache, projects, sessions, env = _setup_cli_env(root, {"records": [{"repo": "proj-a", "main": str(proj)}]})
            t0 = MIDWEEK_NOW - 300
            fm_file = projects / "fm-bad.jsonl"
            fm_file.write_text(
                _claude_line(t0, "r-bad-0", str(proj), sess="fm-bad", inp=100, w5=0, read=0, out=0)
                + "{bad-json\n"
            )
            os.utime(fm_file, (MIDWEEK_NOW, MIDWEEK_NOW))
            # First read marks partial; second read (cache hit) MUST keep marking partial.
            _, out1 = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env)
            _, out2 = _run_build("missing", root / "usage", MIDWEEK_NOW + 10, cache, home / ".claude/projects", sessions, [str(proj)], env)
            self.assertTrue(out1["outsideByRepo"]["proj-a"]["today"]["Foreman"]["partial"])
            self.assertTrue(out2["outsideByRepo"]["proj-a"]["today"]["Foreman"]["partial"])
            self.assertNotIn("proj-a", out2["outsideLimit"])

            # Bad spend file stays partial on cached hit via spend_exclusions(cache_dir=...).
            bad_spend = proj / "conveyor/state/plans/spend.jsonl"
            bad_spend.write_text("{corrupt\n")
            holders = {str(proj / "conveyor/state"): "proj-a"}
            lost1, lost2 = [], []
            limit._starters.spend_exclusions(holders, lost_states=lost1, cache_dir=str(cache))
            limit._starters.spend_exclusions(holders, lost_states=lost2, cache_dir=str(cache))
            self.assertEqual(lost1, [str(proj / "conveyor/state")])
            self.assertEqual(lost2, [str(proj / "conveyor/state")])

            # OpenCode incremental cursor advances and malformed part data marks partial on both reads.
            oc_db = home / ".local/share/opencode/opencode.db"
            oc_db.parent.mkdir(parents=True)
            with contextlib.closing(sqlite3.connect(oc_db)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-inc", None, str(proj), t0 * 1000))
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m1", "oc-inc", t0 * 1000, (t0 + 5) * 1000, "{}"))
                db.execute("INSERT INTO session_part VALUES (?,?,?,?,?,?,?)", (
                    "oc-inc", "m1", 0, "tool", "c1", (t0 + 5) * 1000,
                    json.dumps({"tool": "bash", "state": {"status": "completed", "input": {"command": "codex exec '1'"}, "output": "ok",
                                                          "time": {"start": t0 * 1000, "end": (t0 + 5) * 1000}}}),
                ))
                db.commit()
                old_ent = limit._starters.extract_opencode_commands(db, "oc-inc", t0 - 3600, db_ino=1, covers_cutoff=True)
                self.assertEqual(old_ent["cursor"], (t0 + 5) * 1000)
                self.assertIn("c1", old_ent["cmds"])
                db.execute("INSERT INTO session_message VALUES (?,?,?,?,?)", ("m2", "oc-inc", (t0 + 20) * 1000, (t0 + 25) * 1000, "{}"))
                db.execute("INSERT INTO session_part VALUES (?,?,?,?,?,?,?)", (
                    "oc-inc", "m2", 0, "tool", "c2", (t0 + 25) * 1000, "{bad-part",
                ))
                db.commit()
                missed_oc = []
                new_ent = limit._starters.extract_opencode_commands(
                    db, "oc-inc", t0 - 3600, old_entry=old_ent, db_ino=1, covers_cutoff=True,
                    missed_cb=lambda s, e: missed_oc.append((s, e)),
                )
                self.assertEqual(new_ent["cursor"], (t0 + 25) * 1000)
                self.assertIn("c1", new_ent["cmds"])
                self.assertTrue(new_ent["bad"])
                self.assertTrue(missed_oc)

    def test_f2_resumed_fast_lane_closes_abandoned_cmd_and_live_lane_waits_past_grace(self):
        # Bug it catches (F2): resuming a closed Fast lane extended an abandoned foreground Bash call across
        # an earlier manual codex exec run, while a live quiet lane waiting >60s before starting codex exec was dropped.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            lane = root / "lanes/fast"
            scratch = root / "scratch"
            for d in (proj / "conveyor/state/foreman", lane, scratch):
                d.mkdir(parents=True)
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj), "lanes": {"fast": {"worktree": str(lane)}}}]},
            )
            t0 = MIDWEEK_NOW - 10000
            # Resumed lane: Bash at t0 with no tool_result, snapshot at t0+7199, user prompt at t0+7200.
            (projects / "ln-resumed.jsonl").write_text(
                _claude_tool_use(t0, "ln-resumed", str(lane), "tr", "codex exec 'abandoned'")
                + json.dumps({"type": "file-history-snapshot", "timestamp": limit.iso(t0 + 7199)}) + "\n"
                + json.dumps({"type": "user", "timestamp": limit.iso(t0 + 7200), "sessionId": "ln-resumed",
                              "cwd": str(lane), "message": {"role": "user", "content": "resumed prompt"}}) + "\n"
            )
            os.utime(projects / "ln-resumed.jsonl", (t0 + 7200, t0 + 7200))
            # Manual run an hour after t0 — MUST NOT be claimed by ln-resumed.
            _codex_rollout(sessions / "r-manual.jsonl", "cx-manual", t0 + 3600, str(proj), "exec",
                           _codex_usage(t0 + 3605, "rman", model="claude-sonnet-5-5", inp=1_000_000))
            # Live quiet lane: Bash at t_live waits 120s before launching codex exec in scratch — MUST be claimed.
            t_live = MIDWEEK_NOW - 300
            (projects / "ln-live.jsonl").write_text(
                _claude_tool_use(t_live, "ln-live", str(lane), "tl", "sleep 120 && codex exec 'delayed'")
            )
            os.utime(projects / "ln-live.jsonl", (t_live, t_live))
            _codex_rollout(sessions / "r-delayed.jsonl", "cx-delayed", t_live + 120, str(scratch), "exec",
                           _codex_usage(t_live + 125, "rdel", model="claude-sonnet-5-5", inp=500_000))
            _, out = _run_build(
                "missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj)], env,
                lane_live={"ln-resumed": t0 + 7200, "ln-live": t_live - 10},
            )
            self.assertAlmostEqual(out["outside"]["Lanes"]["usd"], 1.0)
            self.assertEqual(out["outside"]["Foreman"]["usd"], 0.0)
            # Closing the live lane pane after Codex records usage (before Bash writes a result) keeps the run in Lanes.
            _, out_after_close = _run_build(
                "missing", root / "usage", MIDWEEK_NOW + 30, cache, home / ".claude/projects", sessions, [str(proj)], env,
                lane_live={},
            )
            self.assertAlmostEqual(out_after_close["outside"]["Lanes"]["usd"], 1.0)
            self.assertEqual(out_after_close["outside"]["Foreman"]["usd"], 0.0)

    def test_e3_failed_tmux_read_marks_lanes_partial(self):
        # Bug it catches (E3): a failed conveyor-term tmux query returned {} without adding to lane_missed,
        # publishing an incomplete Lanes total as complete and emitting outsideLimit.
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory(prefix="cv-rt-", dir="/tmp") as rt_tmp:
            root = Path(tmp)
            proj = root / "proj-a"
            lane = root / "lanes/fast"
            rt = Path(rt_tmp)
            sock_dir = rt / "conveyor-term"
            bin_dir = root / "bin"
            for d in (proj / "conveyor/state/foreman", lane, sock_dir, bin_dir):
                d.mkdir(parents=True)
            os.chmod(sock_dir, 0o755)
            # stub: dashboard_term_service.sh calls term_tmux_bin before term_verify_socket_dir.
            fake_tmux = bin_dir / "tmux"
            fake_tmux.write_text("#!/bin/sh\necho 'tmux 3.4'\n")
            os.chmod(fake_tmux, 0o755)
            home, cache, _projects, sessions, env = _setup_cli_env(
                root, {"records": [{"repo": "proj-a", "main": str(proj), "lanes": {"fast": {"worktree": str(lane)}}}]},
            )
            env["XDG_RUNTIME_DIR"] = str(rt)
            env["CONVEYOR_TERM_SOCKET_DIR"] = str(sock_dir)
            env["PATH"] = f"{bin_dir}:{os.environ.get('PATH', '')}"
            buf = io.StringIO()
            err = io.StringIO()
            with mock.patch.dict(os.environ, env, clear=False), \
                    mock.patch.object(limit._requests, "_codex_cached_read", return_value=None), \
                    mock.patch.object(limit._requests, "antigravity", return_value=None), \
                    redirect_stdout(buf), contextlib.redirect_stderr(err):
                limit.build("missing", str(root / "usage"), MIDWEEK_NOW, str(cache), str(home / ".claude/projects"), str(sessions), [str(proj)])
            out = json.loads(buf.getvalue())
            self.assertIn("refusing socket directory with mode 755 (want 0700)", err.getvalue())
            self.assertTrue(out["outside"]["Lanes"]["partial"])
            self.assertTrue(out["outsideByRepo"]["proj-a"]["today"]["Lanes"]["partial"])
            self.assertNotIn("proj-a", out["outsideLimit"])

    def test_f3_codex_child_in_other_lane_keeps_parent_project(self):
        # Bug it catches (F3): outside_totals() checked _match_lane(folder) with the child Codex cwd instead
        # of root_cwd, charging a project-B Foreman child working in project-A's lane to project-A's Lanes.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            proj_a = root / "proj-a"
            proj_b = root / "proj-b"
            lane_a = root / "lanes/a-fast"
            scratch = root / "scratch"
            for d in (proj_a / "conveyor/state/foreman", proj_b / "conveyor/state/foreman", lane_a, scratch):
                d.mkdir(parents=True)
            (proj_a / "conveyor/state/foreman/session").write_text("fm-a\n")
            (proj_b / "conveyor/state/foreman/session").write_text("fm-b\n")
            home, cache, projects, sessions, env = _setup_cli_env(
                root, {"records": [
                    {"repo": "proj-a", "main": str(proj_a), "lanes": {"fast": {"worktree": str(lane_a)}}},
                    {"repo": "proj-b", "main": str(proj_b)},
                ]},
            )
            t0 = MIDWEEK_NOW - 600
            (projects / "fm-b.jsonl").write_text(
                _claude_tool_use(t0, "fm-b", str(proj_b), "tb", "codex exec 'b'")
                + _claude_tool_result(t0 + 40, "fm-b", str(proj_b), "tb", "ok")
            )
            os.utime(projects / "fm-b.jsonl", (MIDWEEK_NOW, MIDWEEK_NOW))
            # Parent in scratch -> fm-b; child cwd in lane_a -> must stay with fm-b!
            _codex_rollout(sessions / "r-p1.jsonl", "cx-p1", t0 + 5, str(scratch), "exec",
                           _codex_usage(t0 + 8, "rp1", model="claude-sonnet-5-5", inp=1_000_000))
            _codex_rollout(sessions / "r-c1.jsonl", "cx-c1", t0 + 10, str(lane_a),
                           {"subagent": {"thread_spawn": {"parent_thread_id": "cx-p1"}}},
                           _codex_usage(t0 + 12, "rc1", model="claude-sonnet-5-5", inp=500_000), parent_id="cx-p1")
            # Inverse: parent in lane_a -> proj-a Lanes; child cwd in scratch -> must stay with proj-a Lanes!
            _codex_rollout(sessions / "r-p2.jsonl", "cx-p2", t0 + 15, str(lane_a), "exec",
                           _codex_usage(t0 + 18, "rp2", model="claude-sonnet-5-5", inp=250_000))
            _codex_rollout(sessions / "r-c2.jsonl", "cx-c2", t0 + 20, str(scratch),
                           {"subagent": {"thread_spawn": {"parent_thread_id": "cx-p2"}}},
                           _codex_usage(t0 + 22, "rc2", model="claude-sonnet-5-5", inp=250_000), parent_id="cx-p2")
            _, out = _run_build("missing", root / "usage", MIDWEEK_NOW, cache, home / ".claude/projects", sessions, [str(proj_a)], env)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-b"]["today"]["Foreman"]["usd"], 3.0)
            self.assertAlmostEqual(out["outsideByRepo"]["proj-a"]["today"]["Lanes"]["usd"], 1.0)

    def test_f4_starter_chat_imports_without_datetime_utc(self):
        # Bug it catches (F4): dashboard_server_term_chat_step.py imported datetime.UTC (Python 3.11+),
        # breaking dashboard_limit.py build on Python 3.9/3.10.
        import subprocess
        scripts = str(Path(__file__).parents[1])
        code = (
            "import datetime, sys, types\n"
            f"sys.path.insert(0, {scripts!r})\n"
            "dt_mod = types.ModuleType('datetime')\n"
            "for k in dir(datetime):\n"
            "    if k != 'UTC':\n"
            "        setattr(dt_mod, k, getattr(datetime, k))\n"
            "sys.modules['datetime'] = dt_mod\n"
            "import dashboard_limit_starters_readers as r\n"
            "mods = r._chat_mods()\n"
            "assert len(mods) == 6\n"
            "assert mods[0]._iso_ts(1700000000) == '2023-11-14T22:13:20Z'\n"
            "assert mods[0]._iso_sec('2027-01-01T00:00:00Z') == 1798761600.0\n"
        )
        run = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, check=False)
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_f5_task_notification_shared_with_board_tasks(self):
        # Bug it catches (F5): _CommandTasks.notification() duplicated Tasks.notification()'s origin and regex logic.
        step_mod, tasks_mod, agy_mod, msg_mod, codex_mod, _ = limit._starters._readers._chat_mods()
        cls = limit._starters._readers._make_command_tasks(step_mod, tasks_mod, agy_mod, msg_mod, codex_mod)
        ct = cls()
        bt = tasks_mod.Tasks()
        t0 = MIDWEEK_NOW - 300
        # Start a background command in both trackers.
        for tracker in (ct, bt):
            tracker.call("c-bg", "Bash", {"command": "codex exec 'bg'"}, limit.iso(t0))
            tracker.start("tid-1", "c-bg", limit.iso(t0))
        notif = "<task-notification><task-id>tid-1</task-id><status>completed</status></task-notification>"
        # origin_kind='human' must be ignored by both.
        ct.notification(notif, limit.iso(t0 + 10), origin_kind="human")
        bt.notification(notif, limit.iso(t0 + 10), origin_kind="human")
        self.assertIsNone(ct.cmds["c-bg"][1])
        self.assertEqual(bt.tasks["tid-1"]["status"], "running")
        # Embedded notification ignored when search_embedded=False, accepted when True.
        wrapped = f"prefix {notif} suffix"
        ct.notification(wrapped, limit.iso(t0 + 20), search_embedded=False)
        bt.notification(wrapped, limit.iso(t0 + 20), search_embedded=False)
        self.assertIsNone(ct.cmds["c-bg"][1])
        self.assertEqual(bt.tasks["tid-1"]["status"], "running")
        ct.notification(wrapped, limit.iso(t0 + 30), search_embedded=True)
        bt.notification(wrapped, limit.iso(t0 + 30), search_embedded=True)
        self.assertEqual(ct.cmds["c-bg"][1], t0 + 30)
        self.assertEqual(bt.tasks["tid-1"]["status"], "ok")

    def test_f6_opencode_commands_reuse_normalize_opencode_row(self):
        # Bug it catches (F6): extract_opencode_commands() reimplemented _normalize_opencode_row() tool parsing
        # and dropped startedCids / turnTs across resumed human user prompts.
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "opencode.db"
            t0 = MIDWEEK_NOW - 600
            with contextlib.closing(sqlite3.connect(db_path)) as db:
                db.execute("CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, time_created INT)")
                db.execute("CREATE TABLE session_message (id TEXT, seq INT, session_id TEXT, type TEXT, time_created INT, time_updated INT, data TEXT)")
                db.execute("CREATE TABLE session_part (session_id TEXT, message_id TEXT, ordinal INT, type TEXT, call_id TEXT, time_updated INT, data TEXT)")
                db.execute("INSERT INTO session_v2 VALUES (?,?,?,?)", ("oc-1", None, tmp, t0 * 1000))
                rows = [
                    ("m1", 1, "assistant", t0, "tool", "cq", {"tool": "question", "state": {"status": "completed", "input": {"question": "codex exec 'no'"}}}),
                    ("m2", 2, "assistant", t0 + 5, "tool-invocation", "cfg", {"tool": "bash", "state": {"status": "pending", "input": {"command": "codex exec 'fg'"}, "time": {"start": (t0 + 5) * 1000}}}),
                    ("m3", 3, "assistant", t0 + 10, "tool", "cbg", {"tool": "bash", "state": {"status": "completed", "input": {"command": "codex exec 'bg'"}, "output": "Command running in background with ID: bg-oc-1", "time": {"start": (t0 + 10) * 1000}}}),
                    ("m4", 4, "user", t0 + 3600, "text", None, {"text": "resumed prompt"}),
                    ("m5", 5, "assistant", t0 + 3610, "tool", "cbad", None),
                ]
                for mid, seq, mtype, at, ptype, cid, pdata in rows:
                    db.execute("INSERT INTO session_message VALUES (?,?,?,?,?,?,?)", (mid, seq, "oc-1", mtype, at * 1000, at * 1000, "{}"))
                    raw = "{bad" if pdata is None else json.dumps(pdata)
                    db.execute("INSERT INTO session_part VALUES (?,?,?,?,?,?,?)", ("oc-1", mid, 0, ptype, cid, at * 1000, raw))
                db.commit()
                missed = []
                ent = limit._starters.extract_opencode_commands(
                    db, "oc-1", t0 - 3600, db_ino=1, covers_cutoff=True, missed_cb=lambda s, e: missed.append((s, e)),
                )
            self.assertNotIn("cq", ent["cmds"])
            self.assertEqual(ent["cmds"]["cfg"][1], t0 + 10)
            self.assertIsNone(ent["cmds"]["cbg"][1])
            self.assertIn("cbg", ent["startedCids"])
            self.assertTrue(ent["bad"])
            self.assertTrue(missed)


if __name__ == "__main__":
    unittest.main()
