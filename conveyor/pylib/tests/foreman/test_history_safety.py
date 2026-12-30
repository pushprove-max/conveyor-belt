# SPDX-License-Identifier: Apache-2.0
"""No-follow, nonblocking, bounded I/O checks for Foreman turns.jsonl (pylib/foreman/history.py)."""
# unit: conveyor/pylib/foreman/history.py
# unit: conveyor/pylib/foreman/files.py
# unit: conveyor/pylib/nofollow.py
import io
import json
import os
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, common_claim, history, step


def _row(seq, turn, mark, kind, data):
    return json.dumps({"seq": seq, "turn": turn, "mark": mark, "utc": 1700000000 + seq, "kind": kind, "data": data}) + "\n"


class HistorySafety(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.fd = tmp.name
        roots = mock.patch.multiple(common, FD=self.fd, MARK=os.path.join(self.fd, "session"),
                                    HOSTF=os.path.join(self.fd, "host.json"), CONVEYOR_MAIN=os.path.join(self.fd, "project"))
        roots.start()
        self.addCleanup(roots.stop)
        env = mock.patch.dict(os.environ, XDG_STATE_HOME=self.fd, CODEX_HOME=self.fd, XDG_DATA_HOME=self.fd)
        env.start()
        self.addCleanup(env.stop)
        holder = common_claim.terminal_claim("codex", "")
        holder.__enter__()
        self.addCleanup(holder.__exit__, None, None, None)
        self.mark = common_claim.terminal_sid
        self.path = os.path.join(self.fd, "turns.jsonl")

    # Bug it catches: history._load/_put/_compact opened turns.jsonl without O_NOFOLLOW/O_NONBLOCK or single-link
    # checks, so symlinks redirected writes, FIFOs blocked, and hard links aliased external files.
    def test_load_put_and_compact_reject_symlink_fifo_and_hardlink(self):
        outside = tempfile.TemporaryDirectory()
        self.addCleanup(outside.cleanup)
        target = os.path.join(outside.name, "turns.jsonl")
        with open(target, "w", encoding="utf-8") as f:
            f.write(_row(1, 1, self.mark, "owner", {}))

        hard_src = os.path.join(self.fd, "other.jsonl")
        with open(hard_src, "w", encoding="utf-8") as f:
            f.write(_row(1, 1, self.mark, "owner", {}))

        cases = (
            ("symlink", lambda: os.symlink(target, self.path)),
            ("dangling", lambda: os.symlink(os.path.join(outside.name, "missing"), self.path)),
            ("fifo", lambda: os.mkfifo(self.path)),
            ("hardlink", lambda: os.link(hard_src, self.path)),
        )
        for name, make in cases:
            with self.subTest(kind=name):
                if os.path.lexists(self.path):
                    os.unlink(self.path)
                make()
                h = history.History(self.mark)
                with self.assertRaises(step.Pause):
                    h._load()
                with self.assertRaises(step.Pause):
                    h._put("owner", {})
                h.last = {"seq": 2, "turn": 1, "mark": self.mark, "utc": 1700000002, "kind": "accepted", "data": {}}
                with self.assertRaises(step.Pause):
                    h._compact()

    # Bug it catches: history._read iterated unbounded lines and _load had no file cap, allowing an oversized record
    # or line to exhaust memory instead of pausing cleanly without truncating.
    def test_load_and_read_reject_oversized_file_and_line(self):
        line1 = _row(1, 1, self.mark, "owner", {"text": "a" * 80})
        line2 = _row(2, 1, self.mark, "accepted", {})
        data = (line1 + line2).encode()
        with open(self.path, "wb") as f:
            f.write(data)

        # Exact boundary passes.
        with mock.patch.object(history, "MAX_FILE_BYTES", len(data)), \
                mock.patch.object(history, "MAX_LINE_BYTES", len(line1)):
            h = history.History(self.mark)
            h._load()
            self.assertEqual(h.size, len(data))

        # File one byte over cap is rejected by _load.
        with mock.patch.object(history, "MAX_FILE_BYTES", len(data) - 1), \
                self.assertRaisesRegex(step.Pause, "exceeds"):
            history.History(self.mark)._load()

        # Single line one byte over cap is rejected by _read without truncating.
        with mock.patch.object(history, "MAX_LINE_BYTES", len(line1) - 1), \
                mock.patch.object(history, "MAX_FILE_BYTES", len(data) + 100), \
                self.assertRaisesRegex(step.Pause, "Line exceeds"):
            history.History(self.mark)._read(io.BytesIO(data))

    # Bug it catches: refactoring _put must preserve the pending-result settling exception (history.py:291-296)
    # when the terminal no longer holds the role.
    def test_put_preserves_settling_exception(self):
        h = history.History(self.mark)
        h.turn = 1
        h._put("owner", {})
        req = {"act": {"project": "project", "verb": "retry", "args": [], "rulingId": None},
               "files": [], "target": "123", "sha256": "0" * 64}
        pending = {"seq": 2, "turn": 1, "mark": self.mark, "utc": 1700000002, "kind": "request", "data": req}
        h.active.append(pending)
        h.pending = pending
        h.seq = 2
        with mock.patch.object(h, "current", return_value=False):
            with self.assertRaisesRegex(step.Pause, "no longer holds the role"):
                h._put("correction", {"check": "state"})
            row = h._put("result", {"call": 2, "exit": 0, "refs": [], "error": None})
        self.assertEqual(row["kind"], "result")
        self.assertEqual(row["data"]["call"], 2)

    # Bug it catches: refusing symlinks in parent directory components broke Foreman history when FD sits under a
    # symlinked ancestor (e.g., macOS /var -> /private/var).
    def test_symlinked_parent_dir_allows_history_io(self):
        parent = tempfile.TemporaryDirectory()
        self.addCleanup(parent.cleanup)
        link = os.path.join(parent.name, "fd-link")
        os.symlink(self.fd, link)
        with mock.patch.object(common, "FD", link):
            h = history.History(self.mark)
            h.turn = 1
            h._put("owner", {})
            h._put("accepted", {})
            h2 = history.History(self.mark)
            h2._load()
            self.assertEqual(h2.seq, 2)
            h2._compact()
            assert h2.last is not None
            self.assertEqual(h2.last["seq"], 2)

    # Bug it catches (#4513): History._compact() dropped owner/reply turns so chat history vanished on compaction;
    # turns-display.jsonl must retain bounded rows with stable seq, turn, and mark IDs and reject unsafe files.
    def test_compact_preserves_bounded_display_history(self):
        h = history.History(self.mark)
        h.turn = 1
        h._put("owner", {"text": "first prompt"})
        h._put("reply", {"text": "first reply"})
        h._put("accepted", {})
        h._compact()
        display_path = os.path.join(self.fd, history.DISPLAY_NAME)
        with open(display_path, encoding="utf-8") as f:
            rows = [json.loads(line) for line in f]
        self.assertEqual([(r["seq"], r["turn"], r["mark"], r["kind"]) for r in rows], [
            (1, 1, self.mark, "owner"),
            (2, 1, self.mark, "reply"),
            (3, 1, self.mark, "accepted"),
        ])

        # Second turn and second compaction keep prior display rows intact and enforce DISPLAY_LIMIT.
        h.turn = 4
        h._put("owner", {"text": "second prompt"})
        h._put("reply", {"text": "second reply"})
        h._put("accepted", {})
        h._compact()
        with open(display_path, encoding="utf-8") as f:
            rows = [json.loads(line) for line in f]
        self.assertEqual([r["seq"] for r in rows], [1, 2, 3, 4, 5, 6])
        with mock.patch.object(history, "DISPLAY_LIMIT", 260):
            h._compact()
        with open(display_path, "rb") as f:
            capped = f.read()
        self.assertLessEqual(len(capped), 260)
        kept = [json.loads(line) for line in capped.decode("utf-8").splitlines()]
        self.assertEqual(kept[-1]["seq"], 6)
        self.assertLess(len(kept), 6)

        # Symlinked turns-display.jsonl must be rejected on compaction.
        outside = tempfile.TemporaryDirectory()
        self.addCleanup(outside.cleanup)
        os.unlink(display_path)
        os.symlink(os.path.join(outside.name, "display.jsonl"), display_path)
        with self.assertRaises(step.Pause):
            h._compact()


if __name__ == "__main__":
    unittest.main()
