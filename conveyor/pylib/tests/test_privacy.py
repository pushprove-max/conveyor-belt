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

    def test_scaled_pictures_are_skipped_without_hiding_nearby_email(self):
        import json

        address = f"contact{AT}gmail.com"
        longer = f"contact{AT}2x.png.org"
        line = f"icon{AT}2x.png, {address} logo{AT}12x.JPEG: {longer} badge{AT}3x.svg"
        rc, out, err = self._run_main(["--json"], line.encode())
        self.assertEqual((rc, err), (1, b""))
        self.assertEqual([hit["text"] for hit in json.loads(out)], [address, longer])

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
            cwd = os.getcwd()
            try:
                # Bind relative to d so long TMPDIR paths stay within AF_UNIX sun_path limits.
                os.chdir(d)
                s.bind("sock")
                os.chdir(cwd)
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
                os.chdir(cwd)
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

            # A scan of standard input takes a file with no name, and a mask takes a folder. A scan of a file takes neither.
            for maker, args, payload in (
                    ("TemporaryFile", ["-"], b"clean\n"),
                    ("TemporaryDirectory", ["--terms", terms, "--mask", "k"], b'{"k":"secret"}\n')):
                with self.subTest(args=args), mock.patch.object(
                    privacy.tempfile, maker, side_effect=FileNotFoundError("No usable temporary directory found"),
                ):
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
        # the paths of a user named home or Users and reported them clean instead of matching default output.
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

    def test_accepted_hits_validation_partition_and_redaction(self):
        # Bug it catches (#4010 slice 2): accepted hits must deduplicate valid non-token triples, reject tokens and
        # malformed shapes, enforce exact (field, kind, text) matching, and never leak matched text in audit notes or
        # blocked hit summaries.
        import json as _json
        email = f"alice{AT}gmail.com"
        home = f"{H}/alice"
        tok = "sk-" + "z" * 24
        accepted = privacy.parse_accepted_hits([
            {"field": "title", "kind": "private term", "text": "Zed"},
            {"field": "title", "kind": "private term", "text": "Zed"},
            {"field": "body", "kind": "email", "text": email},
        ])
        self.assertEqual(len(accepted), 2)
        for bad in (
            None,
            "oops",
            [{"field": "other", "kind": "email", "text": email}],
            [{"field": "body", "kind": "token", "text": tok}],
            [{"field": "body", "kind": "email", "text": ""}],
            [{"field": "body", "kind": "email", "text": "a\nb"}],
            [{"field": "body", "kind": "unknown", "text": "x"}],
            [{"field": "body", "kind": "email", "text": email, "extra": 1}],
        ):
            with self.assertRaises((TypeError, ValueError), msg=repr(bad)):
                privacy.parse_accepted_hits(bad)

        hits = [
            {"field": "title", "line": 1, "start": 0, "end": 3, "text": "Zed", "kind": "private term"},
            {"field": "body", "line": 1, "start": 0, "end": len(email), "text": email, "kind": "email"},
            {"field": "body", "line": 2, "start": 0, "end": len(home), "text": home, "kind": "home path"},
        ]
        matched, unaccepted = privacy.partition_accepted(hits, accepted)
        self.assertEqual([h["kind"] for h in matched], ["private term", "email"])
        self.assertEqual([h["kind"] for h in unaccepted], ["home path"])
        note = privacy.accepted_counts_note(matched)
        self.assertEqual(note, " (accepted privacy hits: email: 1, private term: 1)")
        self.assertNotIn("Zed", note)
        self.assertNotIn(email, note)

        raw_body = _json.dumps([
            {"field": "-", "line": 1, "start": 0, "end": len(email), "text": email, "kind": "email"},
            {"field": "-", "line": 2, "start": 0, "end": len(home), "text": home, "kind": "home path"},
            {"field": "-", "line": 3, "start": 0, "end": len(tok), "text": tok, "kind": "token"},
        ])
        blocked_body = privacy.check_accepted_hits(raw_body, "body", accepted)
        self.assertEqual(blocked_body, ["body line 2: home path", "body line 3: token"])
        self.assertNotIn(home, "\n".join(blocked_body))
        self.assertNotIn(tok, "\n".join(blocked_body))
        # A body accept must never allow the same hit in title or other.
        raw_email = _json.dumps([{"field": "-", "line": 1, "start": 0, "end": len(email), "text": email, "kind": "email"}])
        self.assertEqual(privacy.check_accepted_hits(raw_email, "title", accepted), ["title line 1: email"])
        self.assertEqual(privacy.check_accepted_hits(raw_email, "other", accepted), ["line 1: email"])

        with tempfile.TemporaryDirectory() as d:
            af = os.path.join(d, "accept.json")
            with open(af, "w", encoding="utf-8") as fh:
                _json.dump([{"field": "body", "kind": "token", "text": tok}], fh)
            with self.assertRaises(privacy.PrivacyError):
                privacy.load_accepted_file(af)
            with self.assertRaises(privacy.PrivacyError):
                privacy.load_accepted_file(os.path.join(d, "missing.json"))

    @staticmethod
    def _u16_entry(text, needle, kind, line=1, nth=0):
        idx = -1
        for _ in range(nth + 1):
            idx = text.index(needle, idx + 1)
        start = len(text[:idx].encode("utf-16-le")) // 2
        end = start + len(needle.encode("utf-16-le")) // 2
        return {"field": "-", "line": line, "start": start, "end": end, "text": needle, "kind": kind}

    def test_check_decoded_hits_allows_same_hit_provenance(self):
        # Bug it catches (#4010 slice 2 E1): backslash-escaped accepted hits (including UTF-16 emoji offsets and
        # double-escaped straddling \n before an email) must pass when their decoded hit comes from the same raw hit.
        import json as _json
        home_raw = f'{H}/alice\\"'
        home_dec = f'{H}/alice"'
        line = f'\U0001f680 open \\"{home_raw} failed\n'
        dec_line = f'\U0001f680 open "{home_dec} failed\n\n'
        raw_hits = [self._u16_entry(line.split("\n")[0], home_raw, "home path")]
        dec_hits = _json.dumps([self._u16_entry(dec_line.split("\n")[0], home_dec, "home path")])
        accepted = privacy.parse_accepted_hits([{"field": "body", "kind": "home path", "text": home_raw}])
        self.assertEqual(privacy.check_decoded_hits(line, raw_hits, dec_line, dec_hits, 1, "body", accepted), ([], True))
        first_esc = line.index('\\"')
        trace = [[{"o": first_esc, "l": 2, "r": '"'}, {"o": line.index('\\"', first_esc + 2), "l": 2, "r": '"'}]]
        self.assertEqual(privacy.check_decoded_hits(line, raw_hits, dec_line, dec_hits, 1, "body", accepted, trace), ([], False))

        # Decoded hit with no raw hits fails immediately without requesting trace.
        self.assertEqual(
            privacy.check_decoded_hits(line, [], dec_line, dec_hits, 1, "body", accepted),
            (["body line 1: home path"], False),
        )

        # Double-escaped straddling \\n before email passes on pass 2.
        email = f"alice{AT}gmail.com"
        raw2 = f"foo\\\\n{email}"
        dec2 = f"foo\\n{email}\nfoo\n{email}\n"
        raw2_hits = [self._u16_entry(raw2, f"n{email}", "email")]
        dec2_hits = _json.dumps([self._u16_entry(email, email, "email", line=3)])
        acc2 = privacy.parse_accepted_hits([{"field": "body", "kind": "email", "text": f"n{email}"}])
        trace2 = [[{"o": 3, "l": 2, "r": "\\"}], [{"o": 3, "l": 2, "r": "\n"}]]
        self.assertEqual(privacy.check_decoded_hits(raw2, raw2_hits, dec2, dec2_hits, 1, "body", acc2, trace2), ([], False))

    def test_check_decoded_hits_blocks_overlapping_unaccepted(self):
        # Bug it catches (#4010 slice 2 E6): an overlapping accepted raw hit must NOT hide a decoded email, home path,
        # longer private term, token, second hit inside one raw hit, or a trace mismatch.
        import json as _json
        zed_acc = privacy.parse_accepted_hits([{"field": "body", "kind": "private term", "text": "Zed"}])
        raw_em = "mail Zed\\u0040gmail.com"
        dec_em = f"mail Zed{AT}gmail.com\n"
        zed_raw = [self._u16_entry(raw_em, "Zed", "private term")]
        em_dec_hits = _json.dumps([
            self._u16_entry(dec_em.rstrip("\n"), f"Zed{AT}gmail.com", "email"),
            self._u16_entry(dec_em.rstrip("\n"), "Zed", "private term"),
        ])
        tr_em = [[{"o": raw_em.index("\\u0040"), "l": 6, "r": AT}]]
        cases = [
            (raw_em, zed_raw, dec_em, em_dec_hits, zed_acc, tr_em, ["body line 1: email"]),
            ("/\\u0068ome/Zed", [self._u16_entry("/\\u0068ome/Zed", "Zed", "private term")], f"{H}/Zed\n",
             _json.dumps([self._u16_entry(f"{H}/Zed", f"{H}/Zed", "home path")]), zed_acc,
             [[{"o": 1, "l": 6, "r": "h"}]], ["body line 1: home path"]),
            ("Zed\\u0043orp", [self._u16_entry("Zed\\u0043orp", "Zed", "private term")], "ZedCorp\n",
             _json.dumps([self._u16_entry("ZedCorp", "ZedCorp", "private term")]), zed_acc,
             [[{"o": 3, "l": 6, "r": "C"}]], ["body line 1: private term"]),
            (f"{H}/alice\\u0020\\u002fhome\\u002fbob",
             [self._u16_entry(f"{H}/alice\\u0020\\u002fhome\\u002fbob", f"{H}/alice\\u0020\\u002fhome\\u002fbob", "home path")],
             f"{H}/alice {H}/bob\n",
             _json.dumps([self._u16_entry(f"{H}/alice {H}/bob", f"{H}/alice", "home path"),
                          self._u16_entry(f"{H}/alice {H}/bob", f"{H}/bob", "home path")]),
             privacy.parse_accepted_hits([{"field": "body", "kind": "home path", "text": f"{H}/alice\\u0020\\u002fhome\\u002fbob"}]),
             [[{"o": 11, "l": 6, "r": " "}, {"o": 17, "l": 6, "r": "/"}, {"o": 27, "l": 6, "r": "/"}]],
             ["body line 1: home path"]),
            (f"foo\\nZed{AT}gmail.com", [self._u16_entry(f"foo\\nZed{AT}gmail.com", f"nZed{AT}gmail.com", "email")],
             f"foo\nZed{AT}gmail.com\n",
             _json.dumps([self._u16_entry(f"Zed{AT}gmail.com", f"Zed{AT}gmail.com", "email", line=2),
                          self._u16_entry(f"Zed{AT}gmail.com", "Zed", "private term", line=2)]),
             privacy.parse_accepted_hits([{"field": "body", "kind": "email", "text": f"nZed{AT}gmail.com"}]),
             [[{"o": 3, "l": 2, "r": "\n"}]], ["body line 2: private term"]),
        ]
        for raw, r_hits, dec, d_hits, acc, tr, want in cases:
            with self.subTest(raw=raw):
                self.assertEqual(privacy.check_decoded_hits(raw, r_hits, dec, d_hits, 1, "body", acc, tr), (want, False))

        # Decoded token overlapping accepted raw hit is blocked immediately without trace.
        tok = "sk-" + "a-" + "Zed" + "-1234567890123456"
        dec_tok = _json.dumps([{"field": "-", "line": 1, "start": 0, "end": len(tok), "text": tok, "kind": "token"}])
        self.assertEqual(privacy.check_decoded_hits(raw_em, zed_raw, dec_em, dec_tok, 1, "body", zed_acc), (["body line 1: token"], False))

        # Trace mismatch with actual jq decoded text fails closed.
        with self.assertRaises(privacy.PrivacyError):
            privacy.check_decoded_hits(raw_em, zed_raw, "different\n", em_dec_hits, 1, "body", zed_acc, tr_em)

    def test_vendored_mode_skips_email_and_terms_keeps_home_and_token(self):
        # Bug it catches (#4603): --vendored must pass over email and private term hits (reporting counts on stderr
        # without matched text), still refuse home paths and tokens on stdout (exit 1), fail closed on errors (exit 2),
        # and reject invalid flag combinations.
        with tempfile.TemporaryDirectory() as d:
            terms = os.path.join(d, "terms")
            clean_v = os.path.join(d, "lib.min.js")
            tok_v = os.path.join(d, "tok.min.js")
            home_v = os.path.join(d, "home.min.js")
            email = f"author{AT}gmail.com"
            tok = "ghp_" + "a" * 36
            home = f"{H}/alice/x"
            with open(terms, "w", encoding="utf-8") as fh:
                fh.write("case:Zed\n")
            with open(clean_v, "w", encoding="utf-8") as fh:
                fh.write(f"/* {email} */\nfunction Zed(){{}}\n")
            with open(tok_v, "w", encoding="utf-8") as fh:
                fh.write(f"/* {email} */\nconst k = '{tok}';\n")
            with open(home_v, "w", encoding="utf-8") as fh:
                fh.write(f"Zed\n{home}\n")

            rc, out, err = self._run_main(["--terms", terms, "--vendored", clean_v])
            self.assertEqual(rc, 0)
            self.assertEqual(out, b"")
            self.assertEqual(err.decode("utf-8"), f"privacy: passed over 2 hits in {clean_v}\n")
            self.assertNotIn(email, err.decode("utf-8"))
            self.assertNotIn("Zed", err.decode("utf-8"))

            rc, out, err = self._run_main(["--terms", terms, "--vendored", tok_v])
            self.assertEqual(rc, 1)
            self.assertEqual(out.decode("utf-8"), f"{tok_v}:2: token\n")
            self.assertEqual(err.decode("utf-8"), f"privacy: passed over 1 hit in {tok_v}\n")
            self.assertNotIn(tok, out.decode("utf-8"))

            rc, out, err = self._run_main(["--terms", terms, "--vendored", home_v])
            self.assertEqual(rc, 1)
            self.assertEqual(out.decode("utf-8"), f"{home_v}:2: home path\n")
            self.assertEqual(err.decode("utf-8"), f"privacy: passed over 1 hit in {home_v}\n")

            # Without --vendored, email and private term still fail.
            rc, out, err = self._run_main(["--terms", terms, clean_v])
            self.assertEqual(rc, 1)
            self.assertIn(f"{clean_v}:1: email", out.decode("utf-8"))
            self.assertIn(f"{clean_v}:2: private term", out.decode("utf-8"))
            self.assertEqual(err, b"")

            # Missing file exits 2 with no passed-over note emitted.
            rc, out, err = self._run_main(["--terms", terms, "--vendored", clean_v, os.path.join(d, "missing")])
            self.assertEqual(rc, 2)
            self.assertEqual(out, b"")
            self.assertNotIn(b"passed over", err)

            for bad_args in (
                ("--vendored", "--vendored", clean_v),
                ("--vendored", "--json", clean_v),
                ("--json", "--vendored", clean_v),
                ("--terms", terms, "--vendored", "--mask", "k"),
                ("--terms", terms, "--mask", "k", "--vendored"),
            ):
                with self.subTest(args=bad_args):
                    rc, out, err = self._run_main(bad_args)
                    self.assertEqual(rc, 2)
                    self.assertEqual(out, b"")
                    self.assertNotEqual(err, b"")


if __name__ == "__main__":
    unittest.main()
