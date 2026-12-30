# SPDX-License-Identifier: Apache-2.0
"""Lane filing through its server and its build-record handoff."""
import base64
import contextlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from pylib.foreman import common, filing, lane_files, run


class LaneFiles(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        pack = self.root / ".conveyor"
        pack.mkdir()
        (pack / "project.json").write_text('{"review":{"pageFiles":["web/"]}}')
        env = patch.dict(os.environ, CONVEYOR_MAIN=tmp.name, CONVEYOR_RESEARCH_REPORTS=tmp.name + "/reports")
        env.start()
        self.addCleanup(env.stop)

    def test_opened_outside_reports_and_stale_update(self):
        # A design opened outside the reports folder was invisible to the next filing.
        source = self.root / "tabs.html"
        source.write_text("<p>Design</p>")
        folder = self.root / "research-filer"
        with patch.object(common, "FD", str(self.root / "research")):
            list(lane_files.activity({"tool_input": {"file_path": str(source)}}, "", None))
            with patch.object(lane_files.subprocess, "check_output", return_value=b"web/page.js\0"), \
                    self.assertRaisesRegex(ValueError, "tabs.html"):
                lane_files.prepare({"body": "Change the tabs in page.js"}, folder, "")
            index = folder / "issue-9.json"
            index.write_text(json.dumps({"source": str(source)}))
            os.utime(index, (1, 1))
            # Claude needs model context, and a completed issue must stop prompting for updates.
            event = json.dumps({"cwd": str(self.root), "tool_name": "Bash", "tool_input": {"command": "pwd"}})
            with patch.dict(os.environ, CONVEYOR_LANE="research", CONVEYOR_LANE_FILER=""), \
                    patch.object(run, "IN", event), patch.object(run, "say") as say, \
                    patch.object(lane_files, "subprocess") as proc:
                proc.run.return_value.returncode = 0
                proc.run.return_value.stdout = '{"state":"OPEN"}'
                filing.admit()
                note = say.call_args.args[0]
                self.assertIn("--mockup-update 9", note["hookSpecificOutput"]["additionalContext"])
                self.assertEqual(note["systemMessage"], note["hookSpecificOutput"]["additionalContext"])
                proc.run.return_value.stdout = '{"state":"CLOSED","stateReason":"COMPLETED"}'
                self.assertIn("#9 is already built", next(lane_files.activity({}, "pwd", None)))
                self.assertFalse(index.exists())

    def test_slash_prose_cannot_hide_missing_files(self):
        # Two words separated by a slash used to pass even under a project folder.
        paths = ["src/missing", "reports/data", "other/data.tsv", "C:/data", r"C:\data", "./data", "~/data", "/data"]
        # Emphasis used to hide both the project folder and the extension.
        body = "p50/p95 Claude/Codex/OpenCode 24/7 src/known\n" + " ".join(paths)
        body += "\nRead **src/lib/missing.sh**, **/srv/notes/design.md**, *src/other* and __other/file.tsv__."
        with patch.object(lane_files.subprocess, "check_output", return_value=b"src/known\0"), \
                patch.object(common, "HOSTF"), patch.object(common, "host_file"), \
                patch.object(lane_files.plugin_issue, "path_check", return_value=""), self.assertRaises(ValueError) as error:
            lane_files.check(body, {}, set(), self.root)
        expected = ["line 2: " + p for p in paths]
        expected += ["line 3: " + p for p in ("src/lib/missing.sh", "/srv/notes/design.md", "src/other", "other/file.tsv")]
        self.assertEqual(str(error.exception).split("basename: ")[1].split(", "), expected)

    def test_remote_store_preserves_bytes_and_uses_remote_main(self):
        # A local-only store would leave the card on the SSH host without the attachment.
        record = self.root / "mockups"
        data = {"notes.txt": base64.b64encode(b"notes\n").decode(), "mockup.html": base64.b64encode(b"<html>").decode()}

        def ask(repo, main, *args, infile, merge, host):
            self.assertEqual((repo, main, host), ("alpha", "/remote/alpha", "build"))
            self.assertEqual(args[:2], ("mockup", "--lane"))
            with open(infile) as source, patch("sys.stdin", source), contextlib.redirect_stdout(io.StringIO()) as out:
                lane_files.record(record, list(args[2:]))
            return 0, out.getvalue()

        with patch.object(common, "ask", ask), patch.object(common, "HOSTF"), patch.object(common, "CONVEYOR_MAIN"):
            target = "build\talpha\t/remote/alpha"
            key = lane_files.store(target, "stage", files=data)
            lane_files.store(target, "bind", key, "9")
            self.assertTrue((record / "9.html").is_file())
            lane_files.store(target, "clear", "9")
            self.assertFalse((record / "9.html").exists())
            self.assertFalse((record / "9.bundle").exists())
        self.assertEqual((record / key / "notes.txt").read_bytes(), b"notes\n")

    def test_last_cannot_count_an_unfiled_view(self):
        # A partial filing must leave the other view uncovered until a second issue claims or omits it.
        req = {"source": "tabs.html", "files": {"mockup.html": "PGh0bWw+"}, "clicks": ["initial"]}
        with patch.object(lane_files.subprocess, "run", return_value=lane_files.subprocess.CompletedProcess(
                [], 0, '["initial","Other"]')):
            lane_files.views(req, self.root)
            self.assertEqual(req["note"], "Views left: Other")
            req["last"] = True
            with self.assertRaisesRegex(ValueError, "Other"):
                lane_files.views(req, self.root)
            (self.root / "issue-1.json").write_text(json.dumps(req["index"]))
            req["clicks"] = ["Other"]
            lane_files.views(req, self.root)
            self.assertEqual(req["note"], "Views left: none")

    def test_help_reports_shots_capture_widths(self):
        # Bug it catches (#4529): research-file help omitted shots capture widths, inviting uncaptured viewport criteria.
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            lane_files.main(["help"])
        text = out.getvalue()
        self.assertIn("`conveyor.sh shots` captures only 1280px, 660px, 390px", text)
        self.assertIn("do not require uncaptured viewport widths unless the issue defines a custom check command.", text)
