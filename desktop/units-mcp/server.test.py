# SPDX-License-Identifier: Apache-2.0
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import server


class PulseTest(unittest.TestCase):
    def test_chat_titles_and_exact_fit_host_use_pulse(self):
        for kind in ("tools", "resources"):
            item = server.answer({"method": f"{kind}/list"}, None)[kind][0]
            self.assertEqual(item["title" if kind == "tools" else "name"], "Conveyor /pulse")

        # The old CONVEYOR heading pushed the host out even when /pulse fit exactly.
        line = "/pulse  today $0.00  ● box"
        self.assertEqual(server.head_lines("box", [], False, w=len(line))[0], line)

    def test_feed_dir_runs_bundled_helper_and_fails_when_missing(self):
        # Bug it catches: server.py scraping FEED_DIR from units.tsx or silently returning None when
        # the bundled units-feed-dir.sh helper is missing from a Desktop .mcpb bundle.
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            srv = root / "bundle" / "server.py"
            srv.parent.mkdir(parents=True)
            helper = srv.parent / "units-feed-dir.sh"
            with mock.patch.object(server, "HERE", srv.parent):
                with self.assertRaises(FileNotFoundError):
                    server.feed_dir(d)
                helper.write_text("#!/usr/bin/env bash\necho /board/out\n", encoding="utf-8")
                self.assertEqual(server.feed_dir(d), "/board/out")
                helper.write_text("#!/usr/bin/env bash\nexit 4\n", encoding="utf-8")
                self.assertIsNone(server.feed_dir(d))


if __name__ == "__main__":
    unittest.main()
