# SPDX-License-Identifier: Apache-2.0
import contextlib
import importlib.util
import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("dashboard_limit", Path(__file__).parents[1] / "dashboard_limit.py")
limit = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = limit
spec.loader.exec_module(limit)

MIDWEEK_NOW = int(limit.epoch("2027-01-21T15:00:00Z"))


class StarterReadersTests(unittest.TestCase):
    def test_f4_starter_chat_imports_without_datetime_utc(self):
        # Bug it catches (F4): dashboard_server_term_chat_step.py imported datetime.UTC (Python 3.11+),
        # breaking dashboard_limit.py build on Python 3.9/3.10.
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
