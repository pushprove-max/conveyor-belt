# SPDX-License-Identifier: Apache-2.0
"""Lane filing through its server and its build-record handoff."""
import base64
import contextlib
import io
import json
import os
import re
import subprocess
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

    def _client_req(self, args, body):
        out = io.StringIO()
        with patch("sys.stdin", io.StringIO(body)), contextlib.redirect_stdout(out):
            lane_files.client(args)
        return json.loads(out.getvalue())

    def test_unknown_paths_pass_without_path_check_or_ssh(self):
        # Bug caught (#4559): unknown/new/API paths were refused and triggered path_check over SSH with the local path.
        old_cwd = os.getcwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, old_cwd)
        cfg = self.root / "config"
        (cfg / "conveyor").mkdir(parents=True)
        (cfg / "conveyor" / "host.json").write_text(json.dumps({
            "ssh": "build.example.com",
            "records": [{"repo": "alpha", "main": "/remote/only/alpha"}],
        }))
        body = (
            "Benefit: unblock filing.\n\n"
            "Files: conveyor/lib/runwake.sh conveyor/lib/new_file.sh parts/rules-rows.js\n"
            "Fragments: // /commits/ /check-runs\n"
            "Addresses: https://api.github.com/repos/example/alpha/commits http://localhost:3000/api localhost:8080/x 127.0.0.1:9000/y\n"
            "Missing local: /nonexistent/file.txt ~/missing.md $HOME/missing.md ${HOME}/missing.md reports/missing.md\n"
            "p50/p95 Claude/Codex/OpenCode 24/7\n\n"
            "## Done when\n- Filed cleanly.\n"
        )
        req = self._client_req(["Unblock lanes"], body)
        out = io.StringIO()
        with patch.dict(os.environ, XDG_CONFIG_HOME=str(cfg), HOME=str(self.root / "home")), \
                patch.object(lane_files.subprocess, "check_output", return_value=b"web/page.js\0"), \
                patch.object(lane_files.plugin_issue, "path_check", side_effect=AssertionError("path_check called")), \
                patch.object(common, "askrun", side_effect=AssertionError("ssh called")), \
                contextlib.redirect_stdout(out):
            lane_files.prepare(req, self.root, "")
        prepared = json.loads(out.getvalue())
        self.assertNotIn("attached", prepared)
        self.assertNotIn("files", prepared)
        # Same rule applies for --edit.
        edit_req = self._client_req(["--edit", "7"], body)
        out = io.StringIO()
        with patch.dict(os.environ, XDG_CONFIG_HOME=str(cfg), HOME=str(self.root / "home")), \
                patch.object(lane_files.subprocess, "check_output", return_value=b"web/page.js\0"), \
                patch.object(lane_files.plugin_issue, "path_check", side_effect=AssertionError("path_check called")), \
                patch.object(common, "askrun", side_effect=AssertionError("ssh called")), \
                contextlib.redirect_stdout(out):
            lane_files.prepare(edit_req, self.root, "")
        self.assertEqual(json.loads(out.getvalue())["edit"], 7)

    def test_existing_local_files_require_attach_or_mockup(self):
        # Bug caught (#4559): files that exist only on the lane's machine must still be refused unless attached.
        old_cwd = os.getcwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, old_cwd)
        home = self.root / "home"
        home.mkdir()
        wt = self.root / "worktree"
        (self.root / "reports" / "research").mkdir(parents=True)
        report = self.root / "reports" / "research" / "note.md"
        report.write_text("report")
        ext_dir = Path(tempfile.mkdtemp())
        self.addCleanup(ext_dir.rmdir)
        same_name = ext_dir / "note.md"
        self.addCleanup(same_name.unlink, missing_ok=True)
        same_name.write_text("other note")
        home_file = home / "scratch.md"
        home_file.write_text("home")
        ext_file = ext_dir / "ext.txt"
        self.addCleanup(ext_file.unlink, missing_ok=True)
        ext_file.write_text("ext")
        mockup = self.root / "reports" / "research" / "tabs.html"
        mockup.write_text("<p>tabs</p>")

        git_main = self.root / "repo"
        git_main.mkdir()
        (git_main / ".conveyor").mkdir()
        (git_main / ".conveyor" / "project.json").write_text('{"review":{"pageFiles":["web/"]}}')
        tracked_report = git_main / "reports" / "project.txt"
        tracked_report.parent.mkdir(parents=True)
        tracked_report.write_text("project report\n")
        untracked_report = git_main / "reports" / "local.txt"
        untracked_report.write_text("local report\n")
        subprocess.run(["git", "-C", str(git_main), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(git_main), "add", "reports/project.txt"], check=True)
        subprocess.run(["git", "-C", str(git_main), "-c", "user.name=T", "-c", "user.email=t@example.com",
                        "commit", "-q", "-m", "init"], check=True)
        subprocess.run(["git", "-C", str(git_main), "worktree", "add", "-q", "--detach", str(wt), "HEAD"], check=True)
        wt_tracked_report = wt / "reports" / "wt-only.txt"
        wt_tracked_report.write_text("tracked only in wt\n")
        subprocess.run(["git", "-C", str(wt), "add", "reports/wt-only.txt"], check=True)
        wt_report = wt / "reports" / "research" / "wt-note.md"
        wt_report.parent.mkdir(parents=True)
        wt_report.write_text("wt report")
        wt_tracked = wt / "src" / "wt.sh"
        wt_tracked.parent.mkdir()
        wt_tracked.write_text("#!/bin/sh\n")

        bad_body = (
            f"See reports/research/note.md, ./reports/research/note.md, **reports/research/note.md**,\n"
            f"reports/research/note.md:2, {untracked_report}, {wt_report}, {ext_file}, ~/scratch.md, $HOME/scratch.md, ${{HOME}}/scratch.md.\n"
        )
        with patch.dict(os.environ, HOME=str(home), CONVEYOR_MAIN=str(git_main)), \
                self.assertRaises(ValueError) as error:
            lane_files.check(bad_body, {}, set(), self.root)
        msg = str(error.exception)
        self.assertIn("--attach <file>", msg)
        for token in ("reports/research/note.md", "./reports/research/note.md", "reports/research/note.md:2",
                      str(untracked_report), str(wt_report), str(ext_file), "~/scratch.md", "$HOME/scratch.md", "${HOME}/scratch.md"):
            self.assertIn(token, msg)

        # Bug caught (E1): Git-tracked project files under reports/ must not be refused as unattached local reports.
        # Absolute paths inside the main checkout or a linked worktree outside reports/ are also allowed.
        main_file = git_main / "src" / "main.sh"
        main_file.parent.mkdir()
        main_file.write_text("#!/bin/sh\n")
        os.chdir(git_main)
        with patch.dict(os.environ, HOME=str(home), CONVEYOR_MAIN=str(git_main)):
            lane_files.check(
                f"See reports/project.txt, ./reports/project.txt, {tracked_report}, "
                f"{wt / 'reports' / 'project.txt'}, {wt_tracked_report}, {main_file} and {wt_tracked}.",
                {}, set(), self.root,
            )
        os.chdir(self.root)

        # Attaching reports/research/note.md allows that file and still refuses another file with the same basename.
        req_ok = self._client_req(["With attach", "--attach", str(report)],
                                  "Benefit: ok.\nSee reports/research/note.md.\n\n## Done when\n- Done.\n")
        with patch.dict(os.environ, HOME=str(home)), \
                patch.object(lane_files.subprocess, "check_output", return_value=b""), \
                patch.object(lane_files, "store", return_value="lane-1"), \
                contextlib.redirect_stdout(io.StringIO()):
            lane_files.prepare(req_ok, self.root, "")

        req_wrong = self._client_req(["Wrong same name", "--attach", str(report)],
                                     f"Benefit: bad.\nSee {same_name}.\n\n## Done when\n- Done.\n")
        with patch.dict(os.environ, HOME=str(home)), \
                patch.object(lane_files.subprocess, "check_output", return_value=b""), \
                patch.object(lane_files, "store", side_effect=AssertionError("store called")), \
                self.assertRaisesRegex(ValueError, f"--attach <file>.*{re.escape(str(same_name))}"):
            lane_files.prepare(req_wrong, self.root, "")

        # Passing a report HTML via --mockup allows mentioning it in the body.
        req_mock = self._client_req(["Mock", "--mockup", str(mockup)],
                                    "Benefit: ok.\nSee reports/research/tabs.html and web/index.html.\n\n## Done when\n- Matches.\n")
        with patch.dict(os.environ, HOME=str(home)), \
                patch.object(lane_files.subprocess, "check_output", return_value=b"web/index.html\0"), \
                patch.object(lane_files, "views"), \
                patch.object(lane_files, "store", return_value="lane-2"), \
                contextlib.redirect_stdout(io.StringIO()):
            lane_files.prepare(req_mock, self.root, "")

        # prepare() refuses attachment payloads that omit matching absolute source paths.
        with self.assertRaisesRegex(ValueError, "source path of each attachment"):
            lane_files.prepare({"body": "hi", "files": {"note.md": "YQ=="}}, self.root, "")

    def test_no_path_check_call_and_help_mentions_attach(self):
        # Bug caught (#4559): lane_files.py must not call plugin_issue.path_check() or instruct tracked-only paths.
        src = Path(lane_files.__file__).read_text()
        self.assertNotIn("path_check", src)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            lane_files.main(["help"])
        self.assertIn("--attach <file>", out.getvalue())
        self.assertIn("Beside: #N <what each card changes>` when cards share a file, and start both", out.getvalue())
        self.assertIn("Depends on: #N` only when this card needs the result of #N, or both rewrite the same lines or function", out.getvalue())
        self.assertNotIn("Use tracked paths", out.getvalue())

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
