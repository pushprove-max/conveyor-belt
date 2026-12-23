# SPDX-License-Identifier: Apache-2.0
"""Unit and CLI parity tests for conveyor/pylib/privacy.py."""
from __future__ import annotations

import importlib
import io
import os
import pty
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
privacy = importlib.import_module("pylib.privacy")
CHECK_SH = os.path.join(CONVEYOR, "privacy", "check.sh")

# Built dynamically so this test file contains no literal emails, home paths, or tokens.
AT = "@"
H = "/home"
U = "/Users"


class PrivacyTests(unittest.TestCase):
    def _run_main(self, argv, stdin_bytes=b""):
        orig_in, orig_out, orig_err = sys.stdin, sys.stdout, sys.stderr
        out_buf, err_buf = io.BytesIO(), io.BytesIO()
        in_w = io.TextIOWrapper(io.BytesIO(stdin_bytes), encoding="utf-8")
        out_w = io.TextIOWrapper(out_buf, encoding="utf-8", write_through=True)
        err_w = io.TextIOWrapper(err_buf, encoding="utf-8", write_through=True)
        sys.stdin, sys.stdout, sys.stderr = in_w, out_w, err_w
        try:
            rc = privacy.main(list(argv))
            out_w.flush()
            err_w.flush()
        finally:
            sys.stdin, sys.stdout, sys.stderr = orig_in, orig_out, orig_err
        return rc, out_buf.getvalue(), err_buf.getvalue()

    def test_builtin_patterns_exceptions_and_terms(self):
        # Bug it catches: regex/exception drift or leaking matched secrets/terms in output.
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "f.txt")
            terms = os.path.join(d, "terms")
            tok = "ghp_" + "a" * 36
            lines = [
                "clean",
                f"someone{AT}gmail.com",
                f"x{AT}users.noreply.github.com",
                f"t{AT}example.com",
                f"x{AT}ci.example.org, y{AT}EXAMPLE.NET.",
                f"t{AT}example.com and x{AT}example.com.mail.io",
                f"x{AT}notexample.com",
                f"git{AT}github.com: Permission denied",
                f"someone{AT}github.com",
                f"support{AT}github.com: the bot",
                f"user{AT}1000.service by someone{AT}gmail.com",
                f"{H}/alice/x",
                f"{H}/dev/x and {U}/dev.",
                f"{H}/.claude",
                f"PATH={H}/dev:{H}/alice/bin",
                f"$C{H}/hf tmp{H}/x",
                "task-django__django-15347",
                tok,
                "Zed said",
                "zed",
                "Zedd",
                "Ann",
            ]
            with open(f, "w", encoding="utf-8") as fh:
                fh.write("\n".join(lines) + "\n")
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("case:Zed\n# a note\n\nann\nnowhere\n")

            rc, out, err = self._run_main(["--terms", terms, f])
            self.assertEqual(rc, 1)
            self.assertEqual(err, b"")
            want = "\n".join([
                f"{f}:2: email",
                f"{f}:6: email",
                f"{f}:7: email",
                f"{f}:9: email",
                f"{f}:11: email",
                f"{f}:12: home path",
                f"{f}:15: home path",
                f"{f}:18: token",
                f"{f}:19: private term (terms file line 1)",
                f"{f}:22: private term (terms file line 4)",
            ]) + "\n"
            self.assertEqual(out.decode("utf-8"), want)
            self.assertNotIn("Zed", out.decode("utf-8"))
            self.assertNotIn(tok, out.decode("utf-8"))

    def test_url_userinfo_email_exception(self):
        # Bug (#3989): URL logins after <scheme>:// read as emails, blocking releases on made-up user:pass URLs.
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "u.txt")
            tok = "ghp_" + "a" * 36
            lines = [
                f"https://user{AT}github.com/org/repo",
                f"https://user:pass{AT}github.com/org/repo.git",
                f"http://user:pass{AT}real.host.io:8080/org/repo",
                f"git+https://user:pass{AT}github.com/org/repo",
                f"ssh://user:pass{AT}github.com/org/repo",
                f"https://:pass{AT}github.com/org/repo",
                f"https://alice{AT}corp.io{AT}github.com/org/repo",
                f"https://alice{AT}corp.io:pass{AT}github.com/org/repo",
                f"https://user:alice{AT}corp.io{AT}github.com/org/repo",
                f"https://alice{AT}gmail.com{AT}example.com/org/repo",
                f"https://noreply:alice{AT}gmail.com{AT}github.com/org/repo",
                f"https://alice{AT}gmail.com:noreply{AT}github.com/org/repo",
                f"https://alice%40corp.io{AT}github.com/org/repo",
                f"https://alice%40corp.io:pass{AT}github.com/org/repo",
                f"https://user:alice%40corp.io{AT}github.com/org/repo",
                f"https://user%%40:pass{AT}github.com/org/repo",
                f"https://user:pass{AT}github.com/alice{AT}gmail.com",
                f"https://user:pass{AT}github.com?to=alice{AT}gmail.com",
                f"https://user:pass{AT}github.com#alice{AT}gmail.com",
                f"https://example.com?to=alice{AT}gmail.com",
                f"mailto:alice{AT}gmail.com",
                f"user:pass{AT}github.com:org/repo.git",
                f"https://user:pass{AT}github.com/org/repo by alice{AT}gmail.com",
                f"https://user:pass{AT}github.com,alice{AT}gmail.com",
                f"https://corp.io|alice{AT}gmail.com",
                f"https://corp.io\\nalice{AT}gmail.com",
                f"https://corp.io^alice{AT}gmail.com",
                f"https://corp.io—alice{AT}gmail.com",
                f"alice{AT}gmail.com:noreply{AT}corp.io",
                f"https://user:{tok}{AT}github.com/org/repo",
            ]
            with open(f, "w", encoding="utf-8") as fh:
                fh.write("\n".join(lines) + "\n")

            rc, out, err = self._run_main([f])
            self.assertEqual(rc, 1)
            self.assertEqual(err, b"")
            want = [f"{f}:{n}: email" for n in range(7, 30)] + [f"{f}:30: token"]
            self.assertEqual(out.decode("utf-8"), "\n".join(want) + "\n")
            for sep in ("|", "\\n", "^", "—"):
                with self.subTest(sep=sep):
                    self.assertTrue(privacy._keep_email_match(f"https://corp.io{sep}alice{AT}gmail.com".encode()))

    def test_binary_nul_home_and_media_exemption(self):
        # Bug it catches: non-binary-safe grep dropping hits after NUL, or media exemption applying to stdin.
        with tempfile.TemporaryDirectory() as d:
            bf = os.path.join(d, "f.bin")
            with open(bf, "wb") as fh:
                fh.write(f"x\n{H}/dev\0y\n{H}/alice\0z\n".encode("ascii"))
            rc, out, err = self._run_main([bf])
            self.assertEqual(rc, 1)
            self.assertEqual(out.decode("utf-8"), f"{bf}:3: home path\n")
            self.assertEqual(err, b"")

            terms = os.path.join(d, "terms")
            gif = os.path.join(d, "a.GIF")
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("case:Zed\n")
            with open(gif, "wb") as fh:
                fh.write(f"GIF89a\0xQ{AT}fs.gt\n{H}/alice/x\nZed\n".encode("ascii"))

            rc, out, _ = self._run_main(["--terms", terms, gif])
            self.assertEqual(rc, 1)
            self.assertEqual(out.decode("utf-8"), f"{gif}:2: home path\n")

            with open(gif, "rb") as fh:
                raw_gif = fh.read()
            rc, out, _ = self._run_main(["--terms", terms, "-"], stdin_bytes=raw_gif)
            self.assertEqual(rc, 1)
            self.assertIn("-:3: private term (terms file line 1)", out.decode("utf-8"))

    def test_mask_mode(self):
        # Bug it catches: --mask failing on regex metachars, case sensitivity, nested fields, or empty case: terms.
        with tempfile.TemporaryDirectory() as d:
            terms = os.path.join(d, "terms")
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("# hosts\n\nbuildbox\nv1.2+\ncase:Zed\ncase:\n")
            payload = (
                b'{"title":"buildbox","nested":{"a":"BuildBox v1.2+ Zed zed buildboxes v1x2+"},'
                b'"keep":"buildbox"}\n'
            )
            rc, out, err = self._run_main(["--terms", terms, "--mask", "nested"], stdin_bytes=payload)
            self.assertEqual(rc, 0, err)
            self.assertEqual(
                out.decode("utf-8"),
                '{"title":"buildbox","nested":{"a":"[private] [private] [private] zed buildboxes v1x2+"},"keep":"buildbox"}\n',
            )

            rc, _, _ = self._run_main(["--terms", terms, "--mask", "nested"], stdin_bytes=b"{bad")
            self.assertEqual(rc, 2)

    def test_errors_socket_and_clean_stdin(self):
        # Bug it catches: unreadable/dir/socket terms file passing clean.
        with tempfile.TemporaryDirectory() as d:
            ok = os.path.join(d, "ok")
            with open(ok, "w", encoding="utf-8") as fh:
                fh.write("clean\n")
            sock = os.path.join(d, "sock")
            s = socket.socket(socket.AF_UNIX)
            try:
                s.bind(sock)
                for args in (
                    ("--terms", os.path.join(d, "missing"), ok),
                    ("--terms", d, ok),
                    ("--terms", sock, ok),
                    (d,),
                    ("--mask", "a"),
                    ("--terms", ok, "--mask"),
                ):
                    with self.subTest(args=args):
                        rc, out, err = self._run_main(args)
                        self.assertEqual(rc, 2, (args, out, err))
            finally:
                s.close()

            rc, out, _ = self._run_main([], stdin_bytes=b"clean\n")
            self.assertEqual(rc, 0)
            self.assertEqual(out, b"")

    def test_check_sh_cli_and_tty_smoke(self):
        # Bug it catches: check.sh PYMOD loader failing to run pylib.privacy, or bare TTY call hanging.
        p = subprocess.run(
            ["bash", CHECK_SH],
            input=f"someone{AT}gmail.com\n".encode("ascii"),
            capture_output=True,
            check=False,
        )
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertEqual(p.stdout, b"-:1: email\n")
        self.assertEqual(p.stderr, b"")

        master, slave = pty.openpty()
        proc = subprocess.Popen(
            ["bash", CHECK_SH],
            stdin=slave,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            close_fds=True,
            start_new_session=True,
        )
        os.close(slave)
        try:
            out, err = proc.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            os.close(master)
            proc.communicate(timeout=5)
            self.fail("TTY check.sh hung instead of exiting 2")
        os.close(master)
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(out, b"")
        self.assertIn(b"usage: check.sh", err)

    def test_error_paths_exit_2_not_1(self):
        # Bug it catches: temp-dir, unexpected Python, or PYMOD-loader failures exiting 1 with empty stdout, which
        # callers such as gh_write() treat as a clean scan and post unscanned text.
        with tempfile.TemporaryDirectory() as d:
            ok = os.path.join(d, "ok")
            terms = os.path.join(d, "terms")
            with open(ok, "w", encoding="utf-8") as fh:
                fh.write("clean\n")
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("secret\n")

            with mock.patch.object(
                privacy.tempfile, "TemporaryDirectory",
                side_effect=FileNotFoundError("No usable temporary directory found"),
            ):
                for args, payload in (([ok], b""), (["--terms", terms, "--mask", "k"], b'{"k":"secret"}\n')):
                    with self.subTest(args=args):
                        rc, out, err = self._run_main(args, stdin_bytes=payload)
                        self.assertEqual(rc, 2)
                        self.assertEqual(out, b"")
                        self.assertIn(b"No usable temporary directory found", err)

            with mock.patch.object(privacy, "scan_file", side_effect=RuntimeError("boom secret")):
                rc, out, err = self._run_main([ok])
                self.assertEqual(rc, 2)
                self.assertEqual(out, b"")
                self.assertEqual(err, b"privacy: unexpected error (RuntimeError)\n")

            fake_priv = os.path.join(d, "privacy")
            fake_lib = os.path.join(d, "lib")
            os.makedirs(fake_priv)
            os.makedirs(fake_lib)
            fake_check = os.path.join(fake_priv, "check.sh")
            shutil.copy2(CHECK_SH, fake_check)
            with open(os.path.join(fake_lib, "records.sh"), "w", encoding="utf-8") as fh:
                fh.write("# no PYMOD here\n")
            p = subprocess.run(["bash", fake_check, ok], capture_output=True, check=False)
            self.assertEqual(p.returncode, 2, p.stderr)
            self.assertEqual(p.stdout, b"")
            self.assertIn(b"no PYMOD", p.stderr)

    def test_json_mode_reports_spans_and_default_stays_redacted(self):
        # Bug it catches (#4010): --json must report exact UTF-16 field/line/start/end/text/kind for private term,
        # email, home path, and token (stripping delimiters, skipping nested homes, deduplicating) while default output
        # stays unchanged and never reveals matched text.
        import json as _json
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "note.txt")
            terms = os.path.join(d, "terms")
            tok = "sk-" + "b" * 24
            email = f"alice{AT}gmail.com"
            home = f"{H}/alice"
            lines = [
                f"note · \U0001f534 {email}: check Zed and zed",
                f"$C{home} then {home} and {home}",
                f"KEY={tok}",
            ]
            with open(f, "w", encoding="utf-8") as fh:
                fh.write("\n".join(lines) + "\n")
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("case:Zed\nzed\n")

            rc_def, out_def, err_def = self._run_main(["--terms", terms, f])
            self.assertEqual(rc_def, 1)
            self.assertEqual(err_def, b"")
            def_text = out_def.decode("utf-8")
            for secret in (email, home, tok, "Zed", "zed"):
                self.assertNotIn(secret, def_text)

            rc, out, err = self._run_main(["--terms", terms, "--json", f])
            self.assertEqual(rc, 1)
            self.assertEqual(err, b"")
            hits = _json.loads(out.decode("utf-8"))
            self.assertNotIn("terms file line", out.decode("utf-8"))
            got = [(h["field"], h["line"], h["text"], h["kind"]) for h in hits]
            self.assertEqual(got, [
                (f, 1, email, "email"),
                (f, 1, "Zed", "private term"),
                (f, 1, "zed", "private term"),
                (f, 2, home, "home path"),
                (f, 2, home, "home path"),
                (f, 3, tok, "token"),
            ])
            for h in hits:
                u16 = lines[h["line"] - 1].encode("utf-16-le")
                sliced = u16[h["start"] * 2:h["end"] * 2].decode("utf-16-le")
                self.assertEqual(sliced, h["text"], h)
            # Duplicate real home path hits must occupy distinct offsets, skipping nested $C/home/alice.
            self.assertLess(hits[3]["end"], hits[4]["start"])

    def test_json_mode_clean_usage_and_errors(self):
        # Bug it catches (#4010): --json on clean input, invalid flag combinations, or unreadable terms must return
        # exact exit codes (0, 2, 2) with valid [] JSON on clean and empty stdout on errors, never leaking text.
        import json as _json
        with tempfile.TemporaryDirectory() as d:
            ok = os.path.join(d, "ok")
            with open(ok, "w", encoding="utf-8") as fh:
                fh.write("all clean\n")
            rc, out, err = self._run_main(["--json", ok])
            self.assertEqual((rc, _json.loads(out.decode("utf-8")), err), (0, [], b""))

            for bad_args in (
                ("--terms", ok, "--json", "--mask", "k"),
                ("--terms", ok, "--mask", "k", "--json"),
                ("--json", "--json", ok),
                ("--terms", os.path.join(d, "missing"), "--json", ok),
            ):
                with self.subTest(args=bad_args):
                    rc, out, err = self._run_main(bad_args)
                    self.assertEqual(rc, 2)
                    self.assertEqual(out, b"")
                    self.assertNotEqual(err, b"")

            terms = os.path.join(d, "terms")
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("SecretWord\n")
            p = subprocess.run(
                ["bash", CHECK_SH, "--json", "--terms", terms],
                input=f"SecretWord {H}/bob\n".encode("ascii"),
                capture_output=True,
                check=False,
            )
            self.assertEqual(p.returncode, 1, p.stderr)
            self.assertEqual(_json.loads(p.stdout.decode("utf-8")), [
                {"field": "-", "line": 1, "start": 0, "end": 10, "text": "SecretWord", "kind": "private term"},
                {"field": "-", "line": 1, "start": 11, "end": 20, "text": f"{H}/bob", "kind": "home path"},
            ])

    def test_json_mode_home_named_home_or_users(self):
        # Bug it catches (E2): HOME_SED renames nested /home/ or /Users/ segments to home_/Users_, so --json dropped
        # paths like /Users/home/notes or /home/home/x and reported them clean instead of matching default output.
        import json as _json
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "h.txt")
            lines = [
                f"{U}/home/notes",
                f"{H}/home/x",
                f"{H}/Users/x",
                f"{U}/Users/x",
                f"{H}/home/home/x",
                f"{U}/home_ {U}/home/x",
                f"{U}/home/x {U}/home_",
                f"PATH={H}/dev:{U}/home/bin",
                f"x{U}/home/nested",
            ]
            with open(f, "w", encoding="utf-8") as fh:
                fh.write("\n".join(lines) + "\n")

            rc_def, out_def, err_def = self._run_main([f])
            self.assertEqual((rc_def, err_def), (1, b""))
            def_lines = [int(ln.split(":")[1]) for ln in out_def.decode("utf-8").splitlines()]
            self.assertEqual(def_lines, [1, 2, 3, 4, 5, 6, 7, 8])

            rc, out, err = self._run_main(["--json", f])
            self.assertEqual((rc, err), (1, b""))
            hits = _json.loads(out.decode("utf-8"))
            self.assertEqual([(h["line"], h["text"], h["kind"]) for h in hits], [
                (1, f"{U}/home", "home path"),
                (2, f"{H}/home", "home path"),
                (3, f"{H}/Users", "home path"),
                (4, f"{U}/Users", "home path"),
                (5, f"{H}/home", "home path"),
                (6, f"{U}/home_", "home path"),
                (6, f"{U}/home", "home path"),
                (7, f"{U}/home", "home path"),
                (7, f"{U}/home_", "home path"),
                (8, f"{U}/home", "home path"),
            ])
            for h in hits:
                self.assertEqual(lines[h["line"] - 1][h["start"]:h["end"]], h["text"], h)

            with mock.patch.object(privacy, "_find_home_match", return_value=None):
                rc_err, out_err, err_err = self._run_main(["--json", f])
                self.assertEqual(rc_err, 2)
                self.assertEqual(out_err, b"")
                self.assertIn(b"could not locate matched home path", err_err)


if __name__ == "__main__":
    unittest.main()
