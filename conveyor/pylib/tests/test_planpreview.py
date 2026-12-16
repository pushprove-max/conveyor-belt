# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/planreads.py
"""A partial page must neither expose unfinished markup nor swallow the final answer."""
import hashlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from pylib import planpreview as preview
from pylib import planreads

PAGE = '<html>\n<style>b{color:red}</style><body><p title=">">é</p>'


class Preview(unittest.TestCase):
    def test_pauses(self):
        # A '>' inside an unfinished construct is not a new safe point.
        for tail in ('<p title=">', '<!-- <div>', '<style>b{color: red', '<script>"<p>"'):
            with self.subTest(tail=tail):
                self.assertEqual(preview.Page(PAGE + tail).end, len(PAGE))
        for text in ('<html><style></style>', '<html><body><p>', '<style><body>'):
            self.assertEqual(preview.Page(text).end, 0)

    def test_throttle_and_bytes(self):
        # A pause must publish pending growth on the deadline, even without a new event.
        with tempfile.TemporaryDirectory() as d, patch.object(preview.time, "monotonic") as clock:
            clock.return_value = 10
            data = (PAGE + "<br>").encode()
            run = preview.Preview(f"{d}/2", len(data), d)
            run.append("<!-- From: a.txt --><ht")
            run.append(PAGE[3:])
            run.delay()
            run.append("<br>")
            clock.return_value = 11
            self.assertEqual(run.delay(), 1)
            self.assertEqual(run.seq, 1)
            clock.return_value = 12
            run.delay()
            meta = json.loads(Path(d, "2.preview.json").read_bytes())
            self.assertEqual(meta["seq"], 2)
            self.assertEqual(meta["sha256"], hashlib.sha256(data).hexdigest())
            self.assertEqual(meta["bytes"], len(data))
            run.append("<p>")
            clock.return_value = 15
            run.delay()
            self.assertEqual(Path(d, "2.preview.html").read_bytes(), data)

    def test_failed_write(self):
        # A failed rename must not lose usage on the delta or the next whole message.
        step = {"step_type": "agent_response", "text_delta": PAGE, "usage": {"output_tokens": 1}}
        delta = json.dumps({"event": "step_update", "step_update": step}).encode() + b"\n"
        answer = b'{"event":"result","result":{"response":"whole"}}\n'
        out = io.BytesIO()
        with patch.object(preview.select, "select", return_value=([0], [], [])), \
                patch.object(preview.os, "read", side_effect=[delta, answer, b""]), \
                patch.object(preview, "writeatomic", return_value=False), \
                patch.object(preview.sys, "stdout", buffer=out), self.assertLogs(preview.__name__):
            preview.filter_stream(preview.Preview("2", 1000, "."))
        self.assertEqual(out.getvalue(), delta + answer)

    def test_only_completed_reads_keep_five_relative_paths(self):
        with tempfile.TemporaryDirectory() as d:
            run = preview.Preview(f"{d}/2", 1000, d)
            for i in range(7):
                path = Path(d, str(i))
                path.touch()
                block = {"type": "tool_use", "id": str(i), "name": "Read", "input": {"file_path": str(path)}}
                run.event({"type": "assistant", "message": {"content": [block]}})
                result = {"type": "tool_result", "tool_use_id": str(i), "is_error": i == 6}
                run.event({"type": "user", "message": {"content": [result]}})
            meta = json.loads(Path(d, "2.preview.json").read_bytes())
            self.assertEqual(meta["activity"], {"reads": 6, "files": list("12345")})

    def test_activity_counts_shell_and_step_reads_consistently_with_reads(self):
        # Bug it catches: E5 — Codex shell reads (sed/cat/rg) and Antigravity RUNNING->DONE reads were missed when
        # live activity counted only Read/read_file/view_file instead of reusing planreads.Reads.
        with tempfile.TemporaryDirectory() as d:
            wt = Path(d, "wt")
            wt.mkdir()
            (wt / "a.txt").write_text("one\n", encoding="utf-8")
            out = Path(d, "1.out")
            lines = [
                {"type": "item.started", "item": {"id": "c1", "type": "command_execution", "command": "sed -n 1,80p a.txt"}},
                {"type": "item.completed", "item": {"id": "c1", "type": "command_execution", "command": "sed -n 1,80p a.txt", "exit_code": 0}},
                {"type": "item.completed", "item": {"id": "c2", "type": "command_execution", "command": "/bin/bash -lc \"cd /tmp && cat a.txt\"", "exit_code": 0}},
                {"type": "item.completed", "item": {"id": "c3", "type": "command_execution", "command": "ls -la", "exit_code": 0}},
                {"type": "tool_use", "part": {"id": "o1", "tool": "bash", "state": {"status": "completed", "input": {"command": "cat a.txt"}}}},
                {"event": "step_update", "step_update": {"step_index": 1, "state": "RUNNING", "step_type": "tool", "tool_name": "read_file", "args": {"Path": "a.txt"}}},
                {"event": "step_update", "step_update": {"step_index": 1, "state": "DONE", "step_type": "tool", "tool_name": "read_file"}},
            ]
            out.write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            got = planreads.activity(str(out), str(wt))
            self.assertEqual(got["phase"], "reading")
            self.assertEqual(got["reads"], 3)
            self.assertEqual(len(got["recent"]), 5)
            self.assertTrue(all(len(s) <= 80 for s in got["recent"]))
            # Symlink, directory and missing paths safely return default activity.
            link = Path(d, "link.out")
            os.symlink(out, link)
            empty = {"phase": "starting", "reads": 0, "recent": []}
            self.assertEqual(planreads.activity(str(link), str(wt)), empty)
            self.assertEqual(planreads.activity(str(wt), str(wt)), empty)
            self.assertEqual(planreads.activity(str(Path(d, "missing.out")), str(wt)), empty)
