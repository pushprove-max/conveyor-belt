# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/planreads.py
"""A partial page must neither expose unfinished markup nor swallow the final answer."""
import hashlib
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import threading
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
            self.assertEqual(meta["activity"], {
                "reads": 6,
                "files": list("12345"),
                "phase": "reading",
                "recent": [f"Reading {i}" for i in range(7)],
            })

    def test_describe_tracks_phase_and_recent_across_tool_thinking_and_writing(self):
        # Bug it catches: Preview.describe() published only completed reads ({reads, files}), leaving phase and
        # recent missing during tool, thinking, and writing events, or rewriting preview.json on unchanged HTML deltas.
        with tempfile.TemporaryDirectory() as d:
            (Path(d, "a.txt")).write_text("hi\n", encoding="utf-8")
            run = preview.Preview(f"{d}/2", 1000, d)
            desc = Path(d, "2.preview.json")
            with patch.object(preview, "writeatomic", wraps=preview.writeatomic) as write:
                # Pending tool publishes reading phase before the read completes.
                run.event({"type": "tool_use", "part": {"id": "o1", "tool": "read", "state": {"status": "pending", "input": {}}}})
                self.assertEqual(json.loads(desc.read_bytes())["activity"], {
                    "reads": 0, "files": [], "phase": "reading", "recent": ["Reading files"],
                })
                self.assertEqual(write.call_count, 1)
                # Completed read upgrades the label in place and records reads + files.
                run.event({"type": "tool_use", "part": {"id": "o1", "tool": "read", "state": {"status": "completed", "input": {"file_path": str(Path(d, "a.txt"))}}}})
                self.assertEqual(json.loads(desc.read_bytes())["activity"], {
                    "reads": 1, "files": ["a.txt"], "phase": "reading", "recent": ["Reading a.txt"],
                })
                self.assertEqual(write.call_count, 2)
                # Thinking event updates phase immediately.
                run.event({"event": "step_update", "step_update": {"step_index": 2, "state": "ACTIVE", "step_type": "thinking"}})
                self.assertEqual(json.loads(desc.read_bytes())["activity"], {
                    "reads": 1, "files": ["a.txt"], "phase": "thinking", "recent": ["Reading a.txt"],
                })
                self.assertEqual(write.call_count, 3)
                # Streamed writing status line transitions phase and appends once.
                run.event({"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text"}}})
                self.assertEqual(json.loads(desc.read_bytes())["activity"]["phase"], "writing")
                self.assertEqual(write.call_count, 4)
                run.event({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Drafting mockup.\n"}}})
                self.assertEqual(json.loads(desc.read_bytes())["activity"], {
                    "reads": 1, "files": ["a.txt"], "phase": "writing", "recent": ["Reading a.txt", "Drafting mockup."],
                })
                self.assertEqual(write.call_count, 5)
                # Unchanged HTML delta must not trigger another descriptor write.
                run.event({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "<html><body>hi</body></html>"}}})
                self.assertEqual(write.call_count, 5)

    def test_mockup_html_and_css_deltas_do_not_leak_into_recent(self):
        # Bug it catches: E1 — streamed or whole mockup HTML/CSS (after <!-- From: ... -->, <!doctype html>, or <html>)
        # leaked CSS rules such as ":root { --bg" or body lines into activity.recent, including on unindexed deltas.
        with tempfile.TemporaryDirectory() as d:
            desc = Path(d, "2.preview.json")
            # Case 1: Indexed Claude delta matching the exact E1 proof, followed by CSS/body deltas.
            run = preview.Preview(f"{d}/2", 2000, d)
            run.event({"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "<!-- From: a.css -->\n<!doctype html>\n<html><head><style>\n  :root { --bg"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": ": #fff; }\n  body { color: #000; }\n</style></head>\n<body>\nHello\n</body></html>"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_stop", "index": 0}})
            self.assertEqual(json.loads(desc.read_bytes())["activity"], {
                "reads": 0, "files": [], "phase": "writing", "recent": [],
            })

            # Case 2: Unindexed deltas split across comment/doctype/CSS and a second block with multi-line comment.
            run = preview.Preview(f"{d}/2", 2000, d)
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "<!-- From:\n"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "  a.css -->\n<!doctype html>\n<html><style>\n  :root { --bg"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": ": #000; }\n</style><body>Body line\n</body></html>"}}})
            # Whole assistant message with same-line comment + HTML.
            run.event({"type": "assistant", "message": {"content": [{"type": "text", "text": "<!-- From: a.css --><html><head><style>\n  :root { --x: 1; }\n</style></head><body>Hi</body></html>"}]}})
            self.assertEqual(json.loads(desc.read_bytes())["activity"]["recent"], [])

            # Case 3: Unfinished CSS fragment after a comment with no trailing newline (before HTML starts) is held.
            run = preview.Preview(f"{d}/2", 2000, d)
            run.event({"type": "stream_event", "event": {"type": "content_block_start", "index": 1, "content_block": {"type": "text"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "<!-- From: a.css -->\n  :root { --fg"}}})
            self.assertEqual(json.loads(desc.read_bytes())["activity"]["recent"], [])

            # Case 4: Prose before HTML is kept, and prose mentioning inline <html> is preserved.
            run = preview.Preview(f"{d}/2", 2000, d)
            run.event({"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text"}}})
            run.event({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Drafting mockup.\n<!-- From: a.css -->\n<!doctype html>\n<html><style>\n  :root { --bg: #000; }\n"}}})
            run.event({"type": "item.completed", "item": {"type": "agent_message", "text": "I will check the <html> element."}})
            self.assertEqual(json.loads(desc.read_bytes())["activity"]["recent"], [
                "Drafting mockup.",
                "I will check the <html> element.",
            ])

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
            # Check existing assertions with unwrapped Codex bash -lc command.
            self.assertEqual(got["phase"], "reading")
            self.assertEqual(got["reads"], 3)
            self.assertEqual(len(got["recent"]), 5)
            self.assertEqual(got["recent"][1], "Running cd /tmp && cat a.txt")
            self.assertTrue(all(len(s) <= 80 for s in got["recent"]))
            # Symlink, directory and missing paths safely return default activity.
            link = Path(d, "link.out")
            os.symlink(out, link)
            empty = {"phase": "starting", "reads": 0, "recent": []}
            self.assertEqual(planreads.activity(str(link), str(wt)), empty)
            self.assertEqual(planreads.activity(str(wt), str(wt)), empty)
            self.assertEqual(planreads.activity(str(Path(d, "missing.out")), str(wt)), empty)

    def test_activity_antigravity_tool_info_thinking_and_streamed_response(self):
        # Bug it catches: Antigravity tool_info.parameters, SearchDirectory, thinking, and streamed ACTIVE->DONE
        # agent_response deltas were dropped or kept generic fallback labels when RUNNING omitted parameters.
        with tempfile.TemporaryDirectory() as d:
            wt = Path(d, "wt")
            wt.mkdir()
            (wt / "a.txt").write_text("one\n", encoding="utf-8")
            (wt / "sub").mkdir()
            out = Path(d, "agy.out")
            lines = [
                # RUNNING without params -> DONE with tool_info.parameters must upgrade in place and count as 1 read.
                {"event": "step_update", "step_update": {"step_index": 1, "state": "RUNNING", "step_type": "tool", "tool_name": "read_file"}},
                {"event": "step_update", "step_update": {"step_index": 2, "state": "RUNNING", "step_type": "tool", "tool_name": "find_by_name", "tool_info": {"parameters": {"SearchDirectory": str(wt / "sub")}}}},
                {"event": "step_update", "step_update": {"step_index": 1, "state": "DONE", "step_type": "tool", "tool_name": "read_file", "tool_info": {"parameters": {"Path": str(wt / "a.txt")}}}},
                # DONE without params must not regress a label already populated on RUNNING.
                {"event": "step_update", "step_update": {"step_index": 2, "state": "DONE", "step_type": "tool", "tool_name": "find_by_name"}},
                # Legacy args fallback still works when tool_info.parameters is absent.
                {"event": "step_update", "step_update": {"step_index": 3, "state": "DONE", "step_type": "tool", "tool_name": "read_file", "args": {"Path": "a.txt"}}},
                # Thinking step sets phase to thinking.
                {"event": "step_update", "step_update": {"step_index": 4, "state": "ACTIVE", "step_type": "thinking"}},
            ]
            out.write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            got = planreads.activity(str(out), str(wt))
            self.assertEqual(got["phase"], "thinking")
            self.assertEqual(got["reads"], 3)
            self.assertEqual(got["recent"], ["Reading a.txt", "Searching sub", "Reading a.txt"])

            # Streamed agent_response across ACTIVE -> RUNNING -> DONE (empty DONE delta) surfaces the full line once.
            stream_lines = lines + [
                {"event": "step_update", "step_update": {"step_index": 5, "state": "ACTIVE", "step_type": "agent_response", "text_delta": "Drafting "}},
                {"event": "step_update", "step_update": {"step_index": 5, "state": "RUNNING", "step_type": "agent_response", "text_delta": "API_KEY=top"}},
                {"event": "step_update", "step_update": {"step_index": 5, "state": "ACTIVE", "step_type": "agent_response", "text_delta": "secret plan.\nMore text"}},
                {"event": "step_update", "step_update": {"step_index": 5, "state": "DONE", "step_type": "agent_response", "text_delta": ""}},
                # Code-fence-only response does not leak code body.
                {"event": "step_update", "step_update": {"step_index": 6, "state": "ACTIVE", "step_type": "agent_response", "text_delta": "```json\n{\"secret\":1}\n"}},
                {"event": "step_update", "step_update": {"step_index": 6, "state": "DONE", "step_type": "agent_response", "text_delta": "```"}},
            ]
            out.write_text("\n".join(json.dumps(x) for x in stream_lines) + "\n", encoding="utf-8")
            got = planreads.activity(str(out), str(wt))
            self.assertEqual(got["phase"], "writing")
            self.assertEqual(got["recent"][-1], "Drafting [redacted] plan.")
            self.assertEqual(got["recent"].count("Drafting [redacted] plan."), 1)
            self.assertNotIn("topsecret", json.dumps(got))
            self.assertNotIn("secret\":1", json.dumps(got))

    def test_activity_codex_opencode_claude_stream_and_15_cap(self):
        # Bug it catches: Codex bash -lc wrappers consumed 80-char budget and reasoning/non-command items were dropped;
        # OpenCode list/reasoning/repeat part.id failed to label or update; Claude stream_event crashed or lost blocks;
        # and recent was capped at 5 instead of 15 entries.
        with tempfile.TemporaryDirectory() as d:
            wt = Path(d, "wt")
            wt.mkdir()
            (wt / "a.txt").write_text("one\n", encoding="utf-8")
            out = Path(d, "mixed.out")
            lines = [
                {"type": "item.completed", "item": {"id": "cx1", "type": "command_execution", "command": f"/bin/zsh -lc 'cat {wt}/a.txt'", "exit_code": 0}},
                {"type": "item.completed", "item": {"id": "cx_bad", "type": "command_execution", "command": "bash -lc 'echo \"unterminated", "exit_code": 1}},
                {"type": "item.completed", "item": {"id": "cx_mcp", "type": "mcp_tool_call", "server": "docs", "tool": "search", "arguments": {"query": "routing"}}},
                {"type": "item.started", "item": {"id": "cx_web", "type": "web_search"}},
                {"type": "item.completed", "item": {"id": "cx_web", "type": "web_search", "query": "python shlex"}},
                {"type": "item.completed", "item": {"id": "cx_fc", "type": "file_change", "changes": [{"path": str(wt / "a.txt"), "kind": "update"}]}},
                {"type": "item.completed", "item": {"id": "cx_r", "type": "reasoning", "text": "**Check routing**\nDetails"}},
                {"type": "tool_use", "part": {"id": "oc1", "tool": "list", "state": {"status": "pending", "input": {}}}},
                {"type": "tool_use", "part": {"id": "oc1", "tool": "list", "state": {"status": "completed", "input": {"path": str(wt)}}}},
                {"type": "reasoning", "part": {"text": "Comparing options"}},
                # Claude stream_event: malformed payloads ignored, tool_use upgraded on assistant, multi-turn index 0 reused.
                {"type": "stream_event", "event": "bad"},
                {"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "tool_use", "id": "cl1", "name": "Read", "input": {}}}},
                {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "cl1", "name": "Read", "input": {"file_path": str(wt / "a.txt")}}]}},
                {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "cl1", "content": "ok"}]}},
                {"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text"}}},
                {"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Part one "}}},
                {"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "part two"}}},
                {"type": "stream_event", "event": {"type": "content_block_stop", "index": 0}},
                {"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "text"}}},
                {"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Second turn"}}},
                {"type": "stream_event", "event": {"type": "content_block_stop", "index": 0}},
            ]
            out.write_text("\n".join(json.dumps(x) for x in lines) + "\n", encoding="utf-8")
            got = planreads.activity(str(out), str(wt))
            self.assertEqual(got["phase"], "writing")
            self.assertEqual(got["reads"], 2)
            self.assertEqual(got["recent"], [
                "Running cat a.txt",
                "Running bash -lc 'echo \"unterminated",
                "docs.search: routing",
                "Searching python shlex",
                "Editing a.txt",
                "Thinking: Check routing",
                "Listing .",
                "Thinking: Comparing options",
                "Reading a.txt",
                "Part one part two",
                "Second turn",
            ])

            # 18 distinct items retain the latest 15, all <= 80 chars, worktree-stripped, and redacted.
            cap_lines = []
            for i in range(18):
                fname = f"f{i:02d}.txt"
                (wt / fname).write_text("x\n", encoding="utf-8")
                cap_lines.append({"type": "item.completed", "item": {"id": f"r{i}", "type": "command_execution", "command": f"/bin/bash -lc 'cat {wt}/{fname} # token=sec{i}'", "exit_code": 0}})
            out.write_text("\n".join(json.dumps(x) for x in cap_lines) + "\n", encoding="utf-8")
            got = planreads.activity(str(out), str(wt))
            self.assertEqual(got["reads"], 18)
            self.assertEqual(len(got["recent"]), 15)
            self.assertEqual(got["recent"][0], "Running cat f03.txt # [redacted]")
            self.assertEqual(got["recent"][-1], "Running cat f17.txt # [redacted]")
            self.assertTrue(all(len(s) <= 80 for s in got["recent"]))
            self.assertNotIn(str(wt), json.dumps(got))
            self.assertNotIn("sec17", json.dumps(got))


class ReviewWatch(unittest.TestCase):
    def test_blind_mode_suppresses_prose_across_all_clis(self):
        # Bug it catches: blind reviewer seats leaked assistant text, reasoning prose, findings, or quotes into
        # seats/<k>.live.json instead of emitting only sanitized tool labels and Thinking / Writing answer.
        with tempfile.TemporaryDirectory() as d:
            wt = Path(d, "wt")
            wt.mkdir()
            (wt / "notes.txt").write_text("secret\n", encoding="utf-8")
            act = planreads._Activity(str(wt), blind=True)
            events = [
                {"type": "assistant", "message": {"content": [
                    {"type": "thinking", "thinking": "SECRET_CLAUDE_THINK"},
                    {"type": "tool_use", "id": "t1", "name": "Read", "input": {"file_path": str(wt / "notes.txt")}},
                    {"type": "text", "text": "P0 finding: SECRET_CLAUDE_TEXT"},
                ]}},
                {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": "ok"}]}},
                {"type": "stream_event", "event": {"type": "content_block_start", "index": 0, "content_block": {"type": "thinking"}}},
                {"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "thinking_delta", "text": "SECRET_STREAM_THINK"}}},
                {"type": "stream_event", "event": {"type": "content_block_start", "index": 1, "content_block": {"type": "text"}}},
                {"type": "stream_event", "event": {"type": "content_block_delta", "index": 1, "delta": {"type": "text_delta", "text": "SECRET_STREAM_TEXT\n"}}},
                {"type": "stream_event", "event": {"type": "content_block_stop", "index": 1}},
                {"type": "item.completed", "item": {"id": "cx1", "type": "reasoning", "text": "SECRET_CODEX_REASON"}},
                {"type": "item.completed", "item": {"id": "cx2", "type": "agent_message", "text": "SECRET_CODEX_MSG"}},
                {"type": "reasoning", "part": {"text": "SECRET_OC_REASON"}},
                {"type": "text", "part": {"text": "SECRET_OC_TEXT"}},
                {"event": "step_update", "step_update": {"step_index": 1, "state": "ACTIVE", "step_type": "thinking"}},
                {"event": "step_update", "step_update": {"step_index": 2, "state": "ACTIVE", "step_type": "agent_response", "text_delta": "SECRET_AGY_TEXT\n"}},
                {"event": "step_update", "step_update": {"step_index": 2, "state": "DONE", "step_type": "agent_response", "text_delta": ""}},
            ]
            for ev in events:
                act.feed(ev)
            self.assertEqual(act.reads, 1)
            self.assertEqual(act.phase, "writing")
            self.assertEqual(act.recent, [
                "Thinking",
                "Reading notes.txt",
                "Writing answer",
                "Thinking",
                "Writing answer",
                "Thinking",
                "Writing answer",
                "Thinking",
                "Writing answer",
                "Thinking",
                "Writing answer",
            ])
            self.assertNotIn("SECRET_", json.dumps(act.recent))

    def test_watch_stream_forwards_raw_writes_0600_and_skips_missing_dir(self):
        # Bug it catches: watcher altered forwarded bytes, dropped non-JSON or partial EOF lines, wrote live.json
        # with loose permissions, leaked prose into the usage pipe temp file, or crashed when the seats directory
        # did not exist (direct prvblind() calls).
        with tempfile.TemporaryDirectory() as d:
            wt = Path(d, "wt")
            wt.mkdir()
            (wt / "a.txt").write_text("hi\n", encoding="utf-8")
            raw_in = (
                b"not-json-banner\n"
                + json.dumps({"type": "item.completed", "item": {"id": "c1", "type": "command_execution", "command": "cat a.txt", "exit_code": 0}}).encode() + b"\n"
                + json.dumps({"type": "item.completed", "item": {"type": "agent_message", "text": "PRIVATE_FINDING"}}).encode() + b"\n"
                + b'{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":10}}'
            )
            live = Path(d, "1.live.json")
            seen_usage_files = []
            r_fd, w_fd = os.pipe()
            req_r, req_w = os.pipe()
            res_r, res_w = os.pipe()

            def fake_planuse():
                with os.fdopen(req_r, "r", encoding="utf-8") as rf, os.fdopen(res_w, "w", encoding="utf-8") as wf:
                    for path in rf:
                        p = path.strip()
                        seen_usage_files.append((p, stat.S_IMODE(os.stat(p).st_mode), Path(p).read_text(encoding="utf-8")))
                        wf.write(json.dumps({"usage": {"input": 80, "write": 0, "write1h": 0, "read": 20, "output": 10}}) + "\n")
                        wf.flush()

            t = threading.Thread(target=fake_planuse)
            t.start()
            try:
                os.write(w_fd, raw_in)
                os.close(w_fd)
                w_fd = -1
                out = io.BytesIO()
                planreads.watch_stream(str(live), 1, "reviewer", "codex", "gpt-6.1-sol", "low", str(wt),
                                       blind=True, in_fd=r_fd, out_stream=out, usage_req_fd=req_w, usage_res_fd=res_r)
            finally:
                os.close(r_fd)
                os.close(req_w)
                os.close(res_r)
                if w_fd >= 0:
                    os.close(w_fd)
                t.join(timeout=5)
            self.assertEqual(out.getvalue(), raw_in)
            self.assertEqual(stat.S_IMODE(live.stat().st_mode), 0o600)
            self.assertEqual(len(seen_usage_files), 1)
            upath, umode, ucontent = seen_usage_files[0]
            self.assertEqual(umode, 0o600)
            self.assertNotIn("PRIVATE_FINDING", ucontent)
            self.assertFalse(os.path.exists(upath))
            data = json.loads(live.read_bytes())
            self.assertEqual(set(data), {"seat", "role", "cli", "model", "effort", "phase", "reads", "recent", "lastOutputAt", "usage"})
            self.assertEqual(data["reads"], 1)
            self.assertEqual(data["phase"], "writing")
            self.assertEqual(data["recent"], ["Running cat a.txt", "Writing answer"])
            self.assertNotIn("PRIVATE_FINDING", json.dumps(data))
            self.assertEqual(data["usage"], {"input": 80, "write": 0, "write1h": 0, "read": 20, "output": 10})
            self.assertIsNotNone(data["lastOutputAt"])

    def test_watch_stream_skips_missing_dir(self):
        # Bug it catches: watcher crashed when the seats directory did not exist (direct prvblind() calls).
        with tempfile.TemporaryDirectory() as d:
            missing = Path(d, "no-such-dir", "1.live.json")
            r_fd, w_fd = os.pipe()
            try:
                os.write(w_fd, b"plain-line\n")
                os.close(w_fd)
                w_fd = -1
                out = io.BytesIO()
                planreads.watch_stream(str(missing), 1, "reviewer", "codex", "gpt-6.1-sol", "low", d, blind=True, in_fd=r_fd, out_stream=out)
            finally:
                os.close(r_fd)
                if w_fd >= 0:
                    os.close(w_fd)
            self.assertEqual(out.getvalue(), b"plain-line\n")
            self.assertFalse(missing.exists())

    def test_watch_stream_throttles_deltas_and_flushes_on_phase_change_and_eof(self):
        # Bug it catches: watcher either rewrote live.json on every delta inside the throttle window or failed to
        # flush immediately on a phase/tool change and on EOF.
        with tempfile.TemporaryDirectory() as d, patch.object(planreads.time, "monotonic") as clock, \
                patch.object(planreads, "writeatomic", wraps=planreads.writeatomic) as writer:
            clock.side_effect = [10.0, 10.1, 10.2, 10.2, 10.3, 10.3, 10.4]
            live = Path(d, "1.live.json")
            payload = b"".join([
                json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "a"}}}).encode() + b"\n",
                json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "b"}}}).encode() + b"\n",
                json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "c"}}}).encode() + b"\n",
            ])
            r_fd, w_fd = os.pipe()
            try:
                os.write(w_fd, payload)
                os.close(w_fd)
                w_fd = -1
                out = io.BytesIO()
                planreads.watch_stream(str(live), 1, "reviewer", "claude", "claude-sonnet-5-5", "high", d, blind=True, in_fd=r_fd, out_stream=out, throttle=0.5)
            finally:
                os.close(r_fd)
                if w_fd >= 0:
                    os.close(w_fd)
            # Initial publish (10.0), first phase transition to writing (10.1), and final EOF flush for dirty lines (10.4).
            self.assertEqual(writer.call_count, 3)
            self.assertEqual(json.loads(live.read_bytes())["phase"], "writing")

    def test_usage_event_filter_keeps_planuse_fields_and_strips_prose(self):
        # Bug it catches: _usage_event() dropped fields planuse()'s jq readers need (such as thread_id, step_start,
        # or init.model) or forwarded assistant prose, thinking, or tool payloads to the usage temp file.
        self.assertEqual(
            planreads._usage_event("claude", {
                "type": "assistant",
                "message": {"id": "m1", "model": "claude-sonnet-5-5", "content": [{"type": "text", "text": "SECRET"}],
                            "usage": {"input_tokens": 10, "output_tokens": 2}},
            }),
            {"type": "assistant", "message": {"id": "m1", "model": "claude-sonnet-5-5", "usage": {"input_tokens": 10, "output_tokens": 2}}},
        )
        self.assertEqual(
            planreads._usage_event("claude", {"type": "result", "result": "SECRET", "usage": {"input_tokens": 1, "output_tokens": 1}}),
            {"type": "result", "usage": {"input_tokens": 1, "output_tokens": 1}},
        )
        self.assertIsNone(planreads._usage_event("claude", {"type": "assistant", "message": {"id": "m2", "content": [{"type": "text", "text": "SECRET"}]}}))

        self.assertEqual(
            planreads._usage_event("codex", {"type": "thread.started", "thread_id": "th-1"}),
            {"type": "thread.started", "thread_id": "th-1"},
        )
        self.assertEqual(
            planreads._usage_event("codex", {"type": "turn.completed", "usage": {"input_tokens": 100, "output_tokens": 10}}),
            {"type": "turn.completed", "usage": {"input_tokens": 100, "output_tokens": 10}},
        )
        self.assertIsNone(planreads._usage_event("codex", {"type": "item.completed", "item": {"type": "agent_message", "text": "SECRET"}}))

        self.assertEqual(planreads._usage_event("opencode", {"type": "step_start", "part": {"text": "SECRET"}}), {"type": "step_start"})
        self.assertEqual(
            planreads._usage_event("opencode", {"type": "step_finish", "part": {"tokens": {"input": 20}, "cost": 0.01, "reason": "SECRET"}}),
            {"type": "step_finish", "part": {"tokens": {"input": 20}, "cost": 0.01}},
        )

        self.assertEqual(
            planreads._usage_event("antigravity", {"event": "init", "init": {"model": "gemini-4", "cwd": "/x"}}),
            {"event": "init", "init": {"model": "gemini-4"}},
        )
        self.assertEqual(
            planreads._usage_event("antigravity", {"event": "step_update", "step_update": {"state": "DONE", "text_delta": "SECRET", "usage": {"input_tokens": 5}}}),
            {"event": "step_update", "step_update": {"state": "DONE", "usage": {"input_tokens": 5}}},
        )
        self.assertIsNone(planreads._usage_event("antigravity", {"event": "step_update", "step_update": {"state": "ACTIVE", "text_delta": "SECRET"}}))
        self.assertEqual(
            planreads._usage_event("antigravity", {"event": "result", "result": {"response": "SECRET", "usage": {"input_tokens": 5}}}),
            {"event": "result", "result": {"usage": {"input_tokens": 5}}},
        )

    def test_cli_watch_smoke(self):
        # Bug it catches: --watch CLI flag parsing or module execution broke outside direct function calls.
        with tempfile.TemporaryDirectory() as d:
            live = Path(d, "2.live.json")
            line = b'{"type":"assistant","message":{"content":[{"type":"text","text":"SECRET"}]}}\n'
            env = {**os.environ, "PYTHONPATH": str(Path(__file__).resolve().parents[2])}
            proc = subprocess.run(
                [sys.executable, "-S", "-c", "import runpy,sys; m=sys.argv.pop(1); runpy.run_module(m, run_name='__main__')",
                 "pylib.planreads", "--watch", str(live), "--seat", "2", "--role", "reviewer",
                 "--cli", "claude", "--model", "claude-sonnet-5-5", "--effort", "high", "--checkout", d, "--blind"],
                input=line, capture_output=True, env=env, check=True,
            )
            self.assertEqual(proc.stdout, line)
            self.assertEqual(stat.S_IMODE(live.stat().st_mode), 0o600)
            self.assertEqual(json.loads(live.read_bytes())["recent"], ["Writing answer"])
