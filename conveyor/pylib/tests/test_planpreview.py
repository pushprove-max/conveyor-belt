# SPDX-License-Identifier: Apache-2.0
"""A partial page must neither expose unfinished markup nor swallow the final answer."""
import hashlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from pylib import planpreview as preview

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
