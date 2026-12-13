# SPDX-License-Identifier: Apache-2.0
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from pylib import codexstream


class CodexStream(unittest.TestCase):
    def test_resume_excludes_previous_spend_and_progress_messages(self):
        total = {"inputTokens": 110, "cachedInputTokens": 15, "outputTokens": 40}
        before = {"input_tokens": 100, "cached_input_tokens": 12, "output_tokens": 30}
        notifications = [
            ("item/completed", {"item": {"type": "agentMessage", "id": "a", "text": "progress"}}),
            ("item/completed", {"item": {"type": "agentMessage", "id": "b", "text": "page"}}),
            ("thread/tokenUsage/updated", {"tokenUsage": {"total": total}}),
            ("turn/completed", {"turn": {"id": "2", "status": "completed"}}),
        ]
        lines = (json.dumps({"method": method, "params": params}) for method, params in notifications)
        with patch("sys.stdout", new_callable=io.StringIO) as out:
            codexstream.events(lines, "thread", "2", before)
        page, end = map(json.loads, out.getvalue().splitlines())
        self.assertEqual(page["item"]["text"], "page")
        self.assertEqual(end["usage"], {"input_tokens": 10, "cached_input_tokens": 3, "output_tokens": 10})

    def test_missing_deltas_fall_back_until_version_changes(self):
        def schema(args, **_):
            Path(args[-1], "ServerNotification.json").write_text("[]")

        with tempfile.TemporaryDirectory() as state, patch("subprocess.check_output") as version, \
                patch("subprocess.run", side_effect=schema) as generate:
            version.side_effect = ["codex 1", "codex 1", "codex 2"]
            for _ in range(3):
                self.assertEqual(codexstream.main(state, "run", "model", "low", ""), 3)
            self.assertEqual(generate.call_count, 2)
