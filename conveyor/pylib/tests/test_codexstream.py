# SPDX-License-Identifier: Apache-2.0
import io
import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from pylib import codex_checks, codexstream


class CodexStream(unittest.TestCase):
    def test_step_crossing_midnight_counts_next_days_guardian(self):
        with tempfile.TemporaryDirectory() as tmp:
            month = Path(tmp) / "2026/01"
            roll = month / "01/rollout-test-thread.jsonl"
            guardian = month / "02/rollout-test-guardian.jsonl"
            roll.parent.mkdir(parents=True)
            guardian.parent.mkdir()
            # Codex writes UTC with Z (rejected by Python 3.9/3.10), but folders use local time.
            def utc(local):
                return local.astimezone(timezone(timedelta(0))).strftime("%Y-%m-%dT%H:%M:%SZ")

            start = utc(datetime(2026, 1, 1, 23, 59))
            end = utc(datetime(2026, 1, 2, 0, 1))
            roll.write_text(json.dumps({"timestamp": start, "payload": {"type": "task_started", "turn_id": "t"}}) + "\n"
                            + json.dumps({"timestamp": end, "payload": {"type": "task_complete"}}) + "\n")
            events = [
                {"source": {"subagent": {"other": "guardian"}}, "parent_thread_id": "thread"},
                {"type": "task_started", "turn_attribution": {"parent_turn_id": "t"}},
                {"role": "user", "content": [{"text": ">>> APPROVAL REQUEST START\n"},
                                             {"text": "Planned action JSON:\n"},
                                             {"text": '{"tool":"exec_command","sandbox_permissions":"require_escalated"}'}]},
            ]
            guardian.write_text("".join(json.dumps({"payload": e}) + "\n" for e in events))
            self.assertEqual(codex_checks.checks(roll), {"checks": 1, "causes": {"outside the sandbox": 1}})

    def test_split_patch_does_not_lose_the_steps_approval_counts(self):
        blocks = ["Planned action JSON:\n", '{"patch":"first', 'last","tool":"apply_patch"}',
                  ">>> APPROVAL REQUEST END\n", "other context"]
        self.assertEqual(codex_checks.cause([{"text": s} for s in blocks]), "patch")

    def test_resume_leaves_thread_total_for_reader_and_excludes_progress_messages(self):
        total = {"inputTokens": 110, "cachedInputTokens": 15, "outputTokens": 40}
        notifications = [
            ("item/completed", {"item": {"type": "agentMessage", "id": "a", "text": "progress"}}),
            ("item/completed", {"item": {"type": "agentMessage", "id": "b", "text": "page"}}),
            ("thread/tokenUsage/updated", {"tokenUsage": {"total": total}}),
            ("turn/completed", {"turn": {"id": "2", "status": "completed"}}),
        ]
        lines = (json.dumps({"method": method, "params": params}) for method, params in notifications)
        with patch("sys.stdout", new_callable=io.StringIO) as out:
            codexstream.events(lines, "thread", "2")
        page, end = map(json.loads, out.getvalue().splitlines())
        self.assertEqual(page["item"]["text"], "page")
        self.assertEqual(end["usage"], {"input_tokens": 110, "cached_input_tokens": 15, "output_tokens": 40})

    def test_missing_deltas_fall_back_until_version_changes(self):
        def schema(args, **_):
            Path(args[-1], "ServerNotification.json").write_text("[]")

        with tempfile.TemporaryDirectory() as state, patch("subprocess.check_output") as version, \
                patch("subprocess.run", side_effect=schema) as generate:
            version.side_effect = ["codex 1", "codex 1", "codex 2"]
            for _ in range(3):
                self.assertEqual(codexstream.main(state, "run", "model", "low", ""), 3)
            self.assertEqual(generate.call_count, 2)
