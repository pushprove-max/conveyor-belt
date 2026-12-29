# SPDX-License-Identifier: Apache-2.0
import io
import json
import os
import sqlite3
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

with patch.object(sys, "path", [str(Path(__file__).resolve().parents[1]), *sys.path]):
    import dashboard_lane_run


class LaneRun(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        env = patch.dict(os.environ, {"HOME": home.name}, clear=True)
        env.start()
        self.addCleanup(env.stop)

    def lookup(self, *paths):
        with redirect_stdout(io.StringIO()) as out:
            dashboard_lane_run.main(["--now", "1700000100", "--active", "30", *paths])
        return json.loads(out.getvalue())

    def database(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(path, isolation_level=None)
        self.addCleanup(db.close)
        return db

    def test_newest_per_lane_ignores_children_and_uses_running_state(self):
        db = self.database(self.home / ".gemini/antigravity-cli/conversation_summaries.db")
        db.execute("CREATE TABLE conversation_summaries(workspace_uris, parent_conversation_id, "
                   "last_modified_time, status, title, preview)")
        db.executemany("INSERT INTO conversation_summaries VALUES (?,?,?,?,?,?)", [
            ('["file:///old","file:///a%20b","file:///shared"]', "",
             "2023-11-14 22:13:20.123456789+00:00", "CASCADE_RUN_STATUS_RUNNING", "", "x" * 161),
            ('["file:///a%20b"]', "parent", "2023-11-14T22:14:59Z", "", "child", ""),
        ])
        db = self.database(self.home / ".local/share/opencode/opencode.db")
        db.execute("CREATE TABLE session_v2(directory, parent_id, time_created, time_updated, "
                   "time_busy, time_idle, title)")
        db.executemany("INSERT INTO session_v2 VALUES (?,?,1700000000000,?,?,?,?)", [
            ("/shared", None, 1700000010000, 10, None, "busy"),
            ("/a b", None, 1699999999000, None, None, "older"),
            ("/shared", "parent", 1700000099000, 10, 20, "child"),
            ("/idle", None, 1700000070000, 10, 20, "idle"),
        ])
        runs = self.lookup("/a b", "/shared", "/idle", "/a")
        self.assertEqual(runs["/a b"], {
            "startedAt": "2023-11-14T22:13:20Z", "lastAt": "2023-11-14T22:13:20Z",
            "active": True, "cli": "antigravity", "topic": "x" * 160,
        })
        self.assertEqual(runs["/shared"], {
            "startedAt": "2023-11-14T22:13:20Z", "lastAt": "2023-11-14T22:13:30Z",
            "active": True, "cli": "opencode", "topic": "busy",
        })
        self.assertFalse(runs["/idle"]["active"])
        self.assertIsNone(runs["/a"])

    def test_registered_profiles_remain_visible_with_an_explicit_profile_without_rewriting_state(self):
        os.environ["ANTIGRAVITY_APP_DATA_DIR"] = str(self.home / "explicit")
        registry = self.home / ".local/state/conveyor/agy-data-dirs.json"
        registry.parent.mkdir(parents=True)
        entries = json.dumps({str(self.home / "expired"): 1, str(self.home / "invalid"): "today",
                              str(self.home / "registered"): 1700000000})
        registry.write_text(entries)
        for name in ("explicit", "registered", "expired", "invalid"):
            self.database(self.home / name / "conversation_summaries.db").execute(
                """CREATE TABLE conversation_summaries AS SELECT ? workspace_uris,
                   NULL parent_conversation_id, 1700000000 last_modified_time,
                   '' status, ? title, '' preview""", (json.dumps(["file:///" + name]), name))
        runs = self.lookup("/registered", "/explicit", "/expired", "/invalid")
        self.assertEqual(runs["/registered"]["topic"], "registered")
        self.assertEqual(runs["/explicit"]["topic"], "explicit")
        self.assertIsNone(runs["/expired"])
        self.assertIsNone(runs["/invalid"])
        self.assertEqual(registry.read_text(), entries)

    def test_locked_corrupt_and_missing_databases_do_not_hide_recent_codex(self):
        self.database(self.home / ".local/share/opencode/opencode.db").execute("BEGIN EXCLUSIVE")
        bad = self.home / ".gemini/antigravity-cli/conversation_summaries.db"
        bad.parent.mkdir(parents=True)
        bad.write_bytes(b"corrupt database")
        os.environ["ANTIGRAVITY_APP_DATA_DIR"] = str(self.home / "other")
        self.database(self.home / "other/conversation_summaries.db").execute(
            """CREATE TABLE conversation_summaries AS SELECT '["file:///other"]' workspace_uris,
               NULL parent_conversation_id, '2023-11-14T22:13:20Z' last_modified_time,
               '' status, 'other' title, '' preview""")
        os.environ["CODEX_HOME"] = str(self.home / "custom")
        folder = self.home / "custom/sessions/2023/11/14"
        folder.mkdir(parents=True)
        for i in range(201):
            path = folder / f"rollout-{i}.jsonl"
            meta = {"type": "session_meta", "timestamp": "2023-11-14T22:13:20Z",
                    "payload": {"cwd": "/excluded" if i == 200 else "/lane"}}
            prompt = {"type": "response_item", "payload": {
                "type": "message", "role": "user",
                "content": [{"type": "input_text", "text": f"{i} " + "y" * 180}],
            }}
            path.write_text(json.dumps(meta) + "\n" + json.dumps(prompt) + "\n")
            os.utime(path, (1700000090 - i,) * 2)
        self.assertEqual(self.lookup("/lane", "/excluded", "/other"), {
            "/other": {"startedAt": "2023-11-14T22:13:20Z", "lastAt": "2023-11-14T22:13:20Z",
                       "active": False, "cli": "antigravity", "topic": "other"},
            "/lane": {"startedAt": "2023-11-14T22:13:20Z", "lastAt": "2023-11-14T22:14:50Z",
                      "active": True, "cli": "codex", "topic": "0 " + "y" * 158},
            "/excluded": None,
        })


if __name__ == "__main__":
    unittest.main()
