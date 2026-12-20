# SPDX-License-Identifier: Apache-2.0
"""Unit and CLI parity tests for conveyor/pylib/pack.py.

Note: intentionally omits `# unit: conveyor/lib/pack.sh` because conveyor/unit/unit.test.sh
asserts that a change to pack.sh runs zero unit cases.
"""
from __future__ import annotations

import contextlib
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
pack = importlib.import_module("pylib.pack")
PACK_SH = os.path.join(CONVEYOR, "lib", "pack.sh")

SCHEMA = {
    "type": "object",
    "required": ["a"],
    "additionalProperties": False,
    "properties": {
        "a": {"type": "integer", "minimum": 1, "maximum": 10},
        "s": {"type": "string", "minLength": 2, "pattern": r"\A[a-z]+\z", "default": "ok"},
        "opt": {"type": "string"},
        "l": {"type": "array", "minItems": 1, "maxItems": 2, "items": {"enum": ["p", "q"]}},
        "m": {"type": "object", "additionalProperties": {"type": "boolean"}},
        "plugin": {
            "type": "object",
            "additionalProperties": False,
            "properties": {"commit": {"type": "string"}, "follow": {"enum": ["main", "releases"]}},
        },
        "lint": {
            "type": "object",
            "properties": {
                "commands": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {"run": {"type": "string"}, "size": {"type": "integer"}},
                    },
                }
            },
        },
        "review": {
            "type": "object",
            "properties": {
                "minReviews": {"type": "integer", "default": 1},
                "maxReviews": {"type": "integer", "default": 3},
                "screenshots": {
                    "type": "object",
                    "properties": {"dir": {"type": "string"}, "command": {"type": "string"}, "before": {"type": "boolean"}},
                },
            },
        },
        "pick": {
            "type": "object",
            "properties": {
                "builder": {
                    "type": "object",
                    "additionalProperties": {
                        "type": "object",
                        "properties": {
                            "min": {"enum": ["low", "medium", "high"]},
                            "max": {"enum": ["low", "medium", "high"]},
                        },
                    },
                }
            },
        },
    },
}


class PackCheckTests(unittest.TestCase):
    def _run_main(self, argv, stdin_bytes=b""):
        out, err = io.StringIO(), io.StringIO()
        orig_stdin = sys.stdin
        sys.stdin = io.TextIOWrapper(io.BytesIO(stdin_bytes))
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = pack.main(argv)
        finally:
            sys.stdin = orig_stdin
        return rc, out.getvalue(), err.getvalue()

    def test_jq_regex_az_anchors_reject_trailing_newline(self):
        # Bug it catches: Python re does not support \z and treats $ as matching before a trailing newline.
        # Delegating to jq preserves \A/\z semantics verbatim.
        schema = json.dumps(SCHEMA).encode()
        rc, _, err = self._run_main(["check-text", "p.json"], json.dumps({"a": 1, "s": "abc\n"}).encode() + b"\0" + schema)
        self.assertEqual(rc, 1)
        self.assertIn('does not match \\A[a-z]+\\z', err)
        rc, _, err = self._run_main(["check-text", "p.json"], json.dumps({"a": 1, "s": "abc"}).encode() + b"\0" + schema)
        self.assertEqual(rc, 0)
        self.assertEqual(err, "")

    def test_check_pack_text_errors_and_gone_and_special_rules(self):
        # Bug it catches: dropped checks, altered error wording, or PACKGONE ignored wrongly during refactor.
        bad = {
            "a": 0,
            "s": "X",
            "l": ["p", "z", "p"],
            "m": {"k": 1},
            "x": 1,
            "judge": {},
            "landBatch": 8,
            "plugin": {"commit": "c", "follow": "main"},
            "lint": {"commands": [{"run": "a", "size": 1}, {}]},
            "review": {"minReviews": 4, "screenshots": {"before": True}},
            "pick": {"builder": {"m1": {"min": "high", "max": "low"}}},
        }
        err_buf = io.StringIO()
        with contextlib.redirect_stderr(err_buf):
            rc = pack.check_pack_text("lbl", json.dumps(bad).encode(), json.dumps(SCHEMA).encode())
        self.assertEqual(rc, 1)
        err = err_buf.getvalue()
        for expected in (
            "conveyor pack: lbl: .a: 0 is below 1",
            'conveyor pack: lbl: .s: shorter than 2',
            'conveyor pack: lbl: .s: "X" does not match \\A[a-z]+\\z',
            "conveyor pack: lbl: .l: more than 2 items",
            'conveyor pack: lbl: .l[1]: "z" is not one of ["p","q"]',
            "conveyor pack: lbl: .m.k: number, not boolean",
            "conveyor pack: lbl: .x: not a field of the schema",
            "conveyor pack: lbl: .judge: the pack holds the review judge no more:",
            "conveyor pack: lbl: .plugin: both commit and follow are set:",
            "conveyor pack: lbl: .lint.commands[0]: both run and size are set:",
            "conveyor pack: lbl: .lint.commands[1]: neither run nor size is set:",
            "conveyor pack: lbl: .review.minReviews: 4 is more than review.maxReviews 3",
            "conveyor pack: lbl: .review.screenshots: before is true but no command is set:",
            "conveyor pack: lbl: .pick.builder.m1: min high comes after max low",
        ):
            self.assertIn(expected, err)
        self.assertNotIn("landBatch", err)

    def test_check_pack_text_empty_multidoc_bad_json_and_missing_separator(self):
        # Bug it catches: empty/multi-doc/corrupt inputs or missing check-text separator passing silently.
        schema = json.dumps(SCHEMA).encode()
        rc, _, err = self._run_main(["check-text", "lbl"], b"\0" + schema)
        self.assertEqual(rc, 1)
        self.assertIn("0 JSON documents, not one", err)

        rc, _, err = self._run_main(["check-text", "lbl"], b'{"a":1}\n{"a":2}\0' + schema)
        self.assertEqual(rc, 1)
        self.assertIn("2 JSON documents, not one", err)

        rc, _, err = self._run_main(["check-text", "lbl"], b'{"a":\0' + schema)
        self.assertEqual(rc, 1)
        self.assertIn("not readable JSON:", err)

        rc, _, err = self._run_main(["check-text", "lbl"], b'{"a":1}')
        self.assertEqual(rc, 2)
        self.assertIn("missing text separator", err)

    def test_check_pack_missing_and_unknown_keyword(self):
        # Bug it catches: missing pack file or unknown schema keyword not failing closed.
        with tempfile.TemporaryDirectory() as d:
            missing = os.path.join(d, "nope.json")
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                rc = pack.check_pack(missing, schema_path=os.path.join(d, "s.json"))
            self.assertEqual(rc, 1)
            self.assertIn(f"conveyor pack: {missing}: no such file", err_buf.getvalue())

            sp = os.path.join(d, "schema.json")
            pp = os.path.join(d, "pack.json")
            with open(sp, "w", encoding="utf-8") as f:
                json.dump({"type": "object", "if": {}}, f)
            with open(pp, "w", encoding="utf-8") as f:
                json.dump({}, f)
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                rc = pack.check_pack(pp, schema_path=sp)
            self.assertEqual(rc, 1)
            self.assertIn("the schema uses if, which pack.sh does not check", err_buf.getvalue())

    def test_check_links_valid_invalid_and_corrupt(self):
        # Bug it catches: test-links.json keys with ** inside a path part or invalid JSON passing pack.sh check.
        with tempfile.TemporaryDirectory() as d:
            pp = os.path.join(d, "project.json")
            lf = os.path.join(d, "test-links.json")
            self.assertEqual(pack.check_links(pp), 0)

            with open(lf, "w", encoding="utf-8") as f:
                json.dump({"src/a/**": ["t/a.test.sh"]}, f)
            self.assertEqual(pack.check_links(pp), 0)

            with open(lf, "w", encoding="utf-8") as f:
                json.dump({"a/b**": ["t/a.test.sh"]}, f)
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(pack.check_links(pp), 1)
            self.assertIn('the key "a/b**" has ** inside a path part', err_buf.getvalue())

            with open(lf, "w", encoding="utf-8") as f:
                f.write("[1, 2]")
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(pack.check_links(pp), 1)
            self.assertIn("not one JSON object", err_buf.getvalue())

            with open(lf, "w", encoding="utf-8") as f:
                f.write("{")
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                self.assertEqual(pack.check_links(pp), 1)
            self.assertIn("not readable JSON:", err_buf.getvalue())

    def test_get_field_string_json_default_absent_and_unknown(self):
        # Bug it catches: pack.sh get altering quoting, defaults, empty output, or exit 2 on unknown fields.
        with tempfile.TemporaryDirectory() as d:
            sp = os.path.join(d, "schema.json")
            pp = os.path.join(d, "project.json")
            with open(sp, "w", encoding="utf-8") as f:
                json.dump(SCHEMA, f)
            with open(pp, "w", encoding="utf-8") as f:
                json.dump({"a": 3, "m": {"flag": True}}, f)

            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                self.assertEqual(pack.get_field("s", pp, sp), 0)
            self.assertEqual(out.getvalue(), "ok\n")

            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                self.assertEqual(pack.get_field("m.flag", pp, sp), 0)
            self.assertEqual(out.getvalue(), "true\n")

            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                self.assertEqual(pack.get_field("opt", pp, sp), 0)
            self.assertEqual(out.getvalue(), "")

            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                self.assertEqual(pack.get_field("nope", pp, sp), 2)
            self.assertEqual(err.getvalue(), "conveyor pack: nope: not a field of the schema\n")

    def test_pack_sh_cli_and_sourced_contract(self):
        # Bug it catches: thin pack.sh entrypoint breaking CLI exit codes or sourced globals required by packread.sh.
        p = subprocess.run(["bash", PACK_SH], capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 2)
        self.assertEqual(p.stdout, "")
        self.assertEqual(p.stderr, "usage: pack.sh check [<pack>] | get <field> [<pack>]\n")

        repo_pack = os.path.join(os.path.dirname(CONVEYOR), ".conveyor", "project.json")
        p_check = subprocess.run(["bash", PACK_SH, "check", repo_pack], capture_output=True, text=True, check=False)
        self.assertEqual(p_check.returncode, 0, p_check.stderr)

        p_get = subprocess.run(["bash", PACK_SH, "get", "does.not.exist", repo_pack], capture_output=True, text=True, check=False)
        self.assertEqual(p_get.returncode, 2)
        self.assertIn("not a field of the schema", p_get.stderr)

        for bad_cmd in ("check-file", "check-text"):
            p_bad = subprocess.run(["bash", PACK_SH, bad_cmd, "x"], capture_output=True, text=True, check=False)
            self.assertEqual(p_bad.returncode, 2)
            self.assertEqual(p_bad.stdout, "")
            self.assertEqual(p_bad.stderr, "usage: pack.sh check [<pack>] | get <field> [<pack>]\n")

        probe = subprocess.run(
            ["bash", "-c", '. "$1" && printf "%s\\n" "$SCHEMA" "$PACKGONE" && [ -z "${CHECK+x}" ] && [ -n "$GET" ] && [ -n "$LINKBAD" ] && declare -F packcheck >/dev/null && packcheck "$2" && [ -z "${PACKLIB+x}" ] && [ -z "${PACKJQ+x}" ]', "_", PACK_SH, repo_pack],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(probe.returncode, 0, probe.stderr)
        lines = probe.stdout.splitlines()
        self.assertTrue(lines[0].endswith("/conveyor/schema/pack.schema.json"))
        self.assertEqual(json.loads(lines[1]), ["landBatch"])


if __name__ == "__main__":
    unittest.main()
