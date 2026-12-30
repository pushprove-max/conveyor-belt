# SPDX-License-Identifier: Apache-2.0
"""Unit tests for conveyor/pylib/tracker/writegate.py."""
from __future__ import annotations

import importlib
import io
import os
import subprocess
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
ghwrite = importlib.import_module("pylib.tracker.writegate")

# Built dynamically so this test file holds no literal home path.
H = "/home"


class GhWriteTests(unittest.TestCase):
    def _run_main(self, argv, stdin_bytes=b""):
        orig_in, orig_out, orig_err = sys.stdin, sys.stdout, sys.stderr
        out_buf, err_buf = io.BytesIO(), io.BytesIO()
        in_w = io.TextIOWrapper(io.BytesIO(stdin_bytes), encoding="utf-8")
        out_w = io.TextIOWrapper(out_buf, encoding="utf-8", write_through=True)
        err_w = io.TextIOWrapper(err_buf, encoding="utf-8", write_through=True)
        sys.stdin, sys.stdout, sys.stderr = in_w, out_w, err_w
        try:
            rc = ghwrite.main(list(argv))
            out_w.flush()
            err_w.flush()
        finally:
            sys.stdin, sys.stdout, sys.stderr = orig_in, orig_out, orig_err
        return rc, out_buf.getvalue(), err_buf.getvalue()

    def test_gh_cmd_and_gh_value(self):
        # Bug it catches: pre-command --repo/-R or command aliases losing their value options or hiding -F.
        self.assertEqual(ghwrite.gh_cmd([]), b" ")
        self.assertEqual(ghwrite.gh_cmd([b"api"]), b"api ")
        self.assertEqual(ghwrite.gh_cmd([b"--repo", b"o/r", b"issue", b"close", b"7"]), b"issue close")
        self.assertEqual(ghwrite.gh_cmd([b"-R", b"o/r", b"api", b"repos/o/r/issues/7/comments"]), b"api repos/o/r/issues/7/comments")
        self.assertIn(b"--comment", ghwrite.gh_value([b"--repo", b"o/r", b"issue", b"close", b"7"]))
        self.assertNotIn(b"--comment", ghwrite.gh_value([b"pr", b"review", b"7"]))
        self.assertNotIn(b"-c", ghwrite.gh_value([b"pr", b"review", b"7"]))
        self.assertIn(b"-m", ghwrite.gh_value([b"issue", b"new"]))
        self.assertIn(b"-f", ghwrite.gh_value([b"-R", b"o/r", b"api", b"graphql"]))

    def test_parse_args_flags_and_edge_cases(self):
        # Bug it catches: short-option grouping, -- end-of-options, api @file, or --body value starting with -b/-F mis-parsed.
        cases = [
            ([b"issue", b"comment", b"7", b"--body-file", b"/tmp/a"], [(4, b"", b""), (5, b"", b"/tmp/a")]),
            ([b"issue", b"comment", b"7", b"--body-file=/tmp/a"], [(4, b"--body-file=", b"/tmp/a")]),
            ([b"issue", b"comment", b"7", b"-wF", b"/tmp/a"], [(4, b"-wF", b""), (5, b"", b"/tmp/a")]),
            ([b"issue", b"comment", b"7", b"-F=/tmp/a"], [(4, b"-F=", b"/tmp/a")]),
            ([b"issue", b"comment", b"7", b"-F=", b"/tmp/a"], [(4, b"-F=", b""), (5, b"", b"/tmp/a")]),
            ([b"pr", b"review", b"7", b"-cF", b"/tmp/a"], [(4, b"-cF", b""), (5, b"", b"/tmp/a")]),
            ([b"release", b"create", b"v1", b"--notes-file=/tmp/n"], [(4, b"--notes-file=", b"/tmp/n")]),
            ([b"api", b"repos/o/r/issues/7/comments", b"-Fbody=@/tmp/a"], [(3, b"-Fbody=@", b"/tmp/a")]),
            ([b"api", b"repos/o/r/issues/7/comments", b"--field=body=@/tmp/a"], [(3, b"--field=body=@", b"/tmp/a")]),
            ([b"api", b"repos/o/r/issues/7/comments", b"--field", b"body=@/tmp/a"], [(3, b"", b""), (4, b"body=@", b"/tmp/a")]),
            ([b"api", b"repos/o/r/issues/7/comments", b"--field=x=1"], [(3, b"", b"")]),
            ([b"issue", b"comment", b"7", b"--body", b"-Foo"], [(4, b"", b""), (5, b"", b"")]),
            ([b"issue", b"comment", b"7", b"--", b"--body-file=/tmp/a"], [(4, b"", b""), (5, b"", b"")]),
            ([b"issue", b"comment", b"7", b"-F", b""], [(4, b"-F", b""), (5, b"", b"")]),
        ]
        for argv, want_pairs in cases:
            parsed = ghwrite.parse_args(argv)
            got = [(it.n, it.pre, it.src) for it in parsed.items if it.n >= want_pairs[0][0]]
            self.assertEqual(got, want_pairs, msg=f"argv={argv!r}")

        # --body value containing -b must stay verbatim (not sliced after b).
        p = ghwrite.parse_args([b"issue", b"create", b"--body", b"-abc", b"-R=o/other"])
        self.assertEqual(p.body_arg, b"-abc")
        self.assertEqual(p.items[3].body_val, b"-abc")
        self.assertEqual(p.repo, b"o/other")

        # --repo consuming -- does not end option parsing for later flags.
        p2 = ghwrite.parse_args([b"--repo", b"--", b"issue", b"comment", b"7", b"--body-file=/tmp/a"])
        self.assertEqual(p2.repo, b"--")
        self.assertEqual(p2.items[-1].src, b"/tmp/a")

    def test_gh_named_empty_prefixes(self):
        # Bug it catches: empty cards/state_dir inserting <cards>/<state> between every byte.
        self.assertEqual(ghwrite.gh_named(b"abc", b"", b""), b"abc")
        self.assertEqual(ghwrite.gh_named(b"/c/x and /s/y", b"/c", b"/s"), b"<cards>/x and <state>/y")

    def test_prepare_files_raw_scan_and_stdin(self):
        # Bug it catches: prepare mixing decoded text into raw scan (pluginissue), touching stdin without -, or dropping NULs.
        with tempfile.TemporaryDirectory() as d:
            cards = os.path.join(d, "cards")
            state = os.path.join(d, "state")
            scan = os.path.join(d, "scan.txt")
            meta = os.path.join(d, "scan.meta")
            body_prefix = os.path.join(d, "scan.body")
            src = os.path.join(d, "in.txt")
            with open(src, "wb") as fh:
                fh.write(f"ok {cards}/a\x00\\u002f{H[1:]}/u\n".encode())

            orig_stdin = sys.stdin
            sys.stdin = io.TextIOWrapper(io.BytesIO(b"should-not-be-read"))
            try:
                res = ghwrite.prepare_files(
                    [b"issue", b"create", b"--title", b"t", b"--body", b"-abc", b"--body-file", os.fsencode(src)],
                    os.fsencode(cards),
                    os.fsencode(state),
                    scan,
                    body_prefix,
                    meta,
                )
            finally:
                sys.stdin = orig_stdin

            self.assertEqual(res["cmd"], b"issue create")
            self.assertEqual(res["body"], f"ok {cards}/a\x00\\u002f{H[1:]}/u\n".encode())
            with open(f"{body_prefix}.8", "rb") as fh:
                self.assertEqual(fh.read(), f"ok <cards>/a\x00\\u002f{H[1:]}/u\n".encode())
            with open(scan, "rb") as fh:
                scan_bytes = fh.read()
            self.assertIn(f"<cards>/a\x00\\u002f{H[1:]}/u\n".encode(), scan_bytes)
            # Raw scan file holds pre-unescape text only (decoding stays in Bash via jq UNESCAPE).
            self.assertNotIn(f"{H}/u".encode(), scan_bytes)
            with open(meta, "rb") as fh:
                parts = fh.read()[:-1].split(b"\x00")
            self.assertEqual(parts[0], b"issue create")
            self.assertEqual(parts[1], b"-")
            self.assertEqual(parts[2], f"ok {cards}/a\\u002f{H[1:]}/u\n".encode())
            self.assertEqual(parts[-1], os.fsencode(f"{body_prefix}.8"))

            # Missing file fails closed with GhWriteError (exit 3 in CLI).
            with self.assertRaises(ghwrite.GhWriteError):
                ghwrite.prepare_files(
                    [b"issue", b"comment", b"7", b"--body-file", os.fsencode(os.path.join(d, "missing"))],
                    os.fsencode(cards),
                    os.fsencode(state),
                    scan,
                    body_prefix,
                    meta,
                )

    def _assert_prepare_preserves_stdin(self, *, expect_fd3_occupied=False):
        with tempfile.TemporaryDirectory() as d:
            cards = os.path.join(d, "cards")
            state = os.path.join(d, "state")
            scan = os.path.join(d, "scan.txt")
            meta = os.path.join(d, "scan.meta")
            body_prefix = os.path.join(d, "scan.body")
            r_fd, w_fd = os.pipe()
            in_r, in_w = os.pipe()
            try:
                if expect_fd3_occupied:
                    self.assertGreater(r_fd, 3)
                os.write(w_fd, b"issue\x00comment\x007\x00--body\x00hello\x00")
                os.close(w_fd)
                w_fd = -1
                os.write(in_w, b"caller-stdin-bytes")
                os.close(in_w)
                in_w = -1
                env = {**os.environ, "PYTHONPATH": CONVEYOR}
                # Include 3 in pass_fds when r_fd != 3: close_fds runs after preexec_fn and would otherwise close it.
                pass_fds = (r_fd,) if r_fd == 3 else (3, r_fd)
                proc = subprocess.run(
                    [sys.executable, "-S", "-m", "pylib.tracker.writegate", "prepare", cards, state, scan, body_prefix, meta],
                    stdin=in_r,
                    pass_fds=pass_fds,
                    env=env,
                    preexec_fn=(lambda: os.dup2(r_fd, 3)) if r_fd != 3 else None,
                    capture_output=True,
                    check=False,
                )
                self.assertEqual(proc.returncode, 0, msg=proc.stderr.decode("utf-8", "replace"))
                self.assertEqual(os.read(in_r, 64), b"caller-stdin-bytes")
            finally:
                for fd in (r_fd, w_fd, in_r, in_w):
                    if fd >= 0:
                        os.close(fd)

    def test_prepare_preserves_caller_stdin_when_no_dash(self):
        # Bug it catches: prepare reading caller fd 0 when no argument extracts `-`, breaking stdin passthrough to gh.
        self._assert_prepare_preserves_stdin()

    def test_prepare_preserves_caller_stdin_when_fd3_open(self):
        # Bug it catches: preexec_fn dup2(r_fd, 3) closed by close_fds when parent holds fd 3 open (e.g. postcheck.sh).
        fd = os.open(os.devnull, os.O_RDONLY)
        try:
            self._assert_prepare_preserves_stdin(expect_fd3_occupied=True)
        finally:
            os.close(fd)

    def test_cli_value_zero_args_and_unknown_subcommand(self):
        # Bug it catches: zero-arg value mis-reading an empty arg or unknown subcommand exiting 0.
        rc, out, err = self._run_main(["value"], stdin_bytes=b"")
        self.assertEqual((rc, err), (0, b""))
        self.assertIn(b" --body ", out)
        self.assertNotIn(b" --comment ", out)

        rc, _out, err = self._run_main(["parse"], stdin_bytes=b"")
        self.assertEqual(rc, 2)
        self.assertIn(b"unknown command", err)


if __name__ == "__main__":
    unittest.main()
