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
                json.dump({"type": "object", "if": {"else": {}}, "then": {}}, f)
            with open(pp, "w", encoding="utf-8") as f:
                json.dump({}, f)
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                rc = pack.check_pack(pp, schema_path=sp)
            self.assertEqual(rc, 1)
            self.assertIn("the schema uses else, which pack.sh does not check", err_buf.getvalue())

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

    def _base_pack_without_tracker(self):
        repo_pack = os.path.join(os.path.dirname(CONVEYOR), ".conveyor", "project.json")
        with open(repo_pack, encoding="utf-8") as f:
            base = json.load(f)
        base.pop("tracker", None)
        return base

    def _write_pack(self, path, obj):
        with open(path, "w", encoding="utf-8") as f:
            json.dump(obj, f)

    def _check_with_stderr(self, path):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            return pack.check_pack(path), err.getvalue()

    def test_tracker_schema_omitted_and_valid(self):
        # Bug it catches: pack.schema.json rejecting packs without tracker, failing to default omitted tracker.type
        # to github, or rejecting valid tracker blocks for any of the five providers.
        base = self._base_pack_without_tracker()
        valid_trackers = [
            {"type": "github", "host": "github.com", "repo": "example-org/example-repo", "visibility": "public", "closeOnPush": True, "forge": "same", "authRef": "gh-main"},
            {"type": "gitlab", "host": "gitlab.example.com", "repo": "group/sub/repo", "project": "42", "visibility": "private", "syncPriority": True, "forge": "same", "authRef": "gl-main"},
            {"type": "azure-devops", "host": "dev.azure.com", "org": "example-org", "project": "app", "repo": "app", "workItemType": "User Story", "areaPath": "app\\Team", "stateMap": {"open": "New", "closed": "Done"}, "markdownFields": ["System.Description"], "useWorkItems": True, "forge": "auto", "authRef": "azdo-main"},
            {"type": "linear", "org": "example-org", "team": "ENG", "stateMap": {"open": "Todo", "closed": "Done"}, "syncPriority": False, "forge": "none", "authRef": "linear-main"},
            {"type": "local", "storage": "state", "path": "issues", "autoCommit": False, "forge": "none"},
            {"type": "local", "storage": "repo", "path": ".issues", "autoCommit": True, "forge": "auto"},
        ]
        with tempfile.TemporaryDirectory() as d:
            pp = os.path.join(d, "project.json")
            self._write_pack(pp, base)
            rc, err = self._check_with_stderr(pp)
            self.assertEqual(rc, 0, err)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(pack.get_field("tracker", pp), 0)
            self.assertEqual(json.loads(out.getvalue()), {"type": "github"})

            for candidate in (base, {**base, "tracker": {}}):
                with self.subTest(tracker=candidate.get("tracker")):
                    self._write_pack(pp, candidate)
                    rc, err = self._check_with_stderr(pp)
                    self.assertEqual(rc, 0, err)
                    out = io.StringIO()
                    with contextlib.redirect_stdout(out):
                        self.assertEqual(pack.get_field("tracker.type", pp), 0)
                    self.assertEqual(out.getvalue(), "github\n")

            for tracker in valid_trackers:
                with self.subTest(tracker=tracker):
                    self._write_pack(pp, {**base, "tracker": tracker})
                    rc, err = self._check_with_stderr(pp)
                    self.assertEqual(rc, 0, err)

            # CLI smoke check for valid tracker block through conveyor/lib/pack.sh.
            self._write_pack(pp, {**base, "tracker": valid_trackers[1]})
            p_ok = subprocess.run(["bash", PACK_SH, "check", pp], capture_output=True, text=True, check=False)
            self.assertEqual(p_ok.returncode, 0, p_ok.stderr)

    def test_tracker_schema_secrets_and_invalid(self):
        # Bug it catches: pack.sh check accepting embedded secret keys without directing users to tracker.authRef,
        # or accepting invalid tracker enums, null, or unknown fields.
        base = self._base_pack_without_tracker()
        with tempfile.TemporaryDirectory() as d:
            pp = os.path.join(d, "project.json")
            for secret_key in ("token", "apiKey", "pat", "password"):
                with self.subTest(secret_key=secret_key):
                    self._write_pack(pp, {**base, "tracker": {"type": "gitlab", secret_key: "redacted-value"}})
                    rc, err = self._check_with_stderr(pp)
                    self.assertEqual(rc, 1)
                    self.assertIn(f".tracker.{secret_key}:", err)
                    self.assertIn("not allowed in .conveyor/project.json", err)
                    self.assertIn("tracker.authRef", err)

            # CLI smoke check for secret-bearing tracker block through conveyor/lib/pack.sh.
            self._write_pack(pp, {**base, "tracker": {"type": "github", "token": "redacted-value"}})
            p_sec = subprocess.run(["bash", PACK_SH, "check", pp], capture_output=True, text=True, check=False)
            self.assertEqual(p_sec.returncode, 1)
            self.assertIn(".tracker.token:", p_sec.stderr)
            self.assertIn("tracker.authRef", p_sec.stderr)

            for bad_tracker, expected in (
                (None, ".tracker: null, not object"),
                ({"type": "bogus"}, '.tracker.type: "bogus" is not one of'),
                ({"type": "local", "storage": "cloud"}, '.tracker.storage: "cloud" is not one of'),
                ({"visibility": "internal"}, '.tracker.visibility: "internal" is not one of'),
                ({"forge": "custom"}, '.tracker.forge: "custom" is not one of'),
                ({"unknownField": "x"}, ".tracker.unknownField: not a field of the schema"),
            ):
                with self.subTest(bad_tracker=bad_tracker):
                    self._write_pack(pp, {**base, "tracker": bad_tracker})
                    rc, err = self._check_with_stderr(pp)
                    self.assertEqual(rc, 1)
                    self.assertIn(expected, err)

    def test_push_ci_validation_and_release_suite_rejection(self):
        # Bug caught: push.ci accepting empty arrays, leading whitespace, newlines, or conveyor/release-suite (self-deadlock).
        base = {
            "owner": {"name": "o"},
            "labels": {"built": "b", "followup": "f", "type": "t", "priorities": ["P1"], "areaPrefix": "a:", "nonProductAreas": []},
            "productPaths": ["src/"],
            "test": {"command": "pytest"},
            "linkFromMain": [],
            "push": {"env": {}},
            "remote": "origin",
            "defaultBranch": "main",
            "models": {},
        }
        with tempfile.TemporaryDirectory() as d:
            pp = os.path.join(d, "project.json")
            self._write_pack(pp, {**base, "push": {"env": {}, "ci": ["Gate", "Build & Test"]}})
            rc, err = self._check_with_stderr(pp)
            self.assertEqual((rc, err), (0, ""))

            for bad_ci, expected in (
                ([], ".push.ci: fewer than 1 items"),
                ([""], ".push.ci[0]: shorter than 1"),
                ([" leading"], ".push.ci[0]:"),
                (["line1\n"], ".push.ci[0]:"),
                (["conveyor/release-suite"], "cannot name conveyor/release-suite"),
                (["Conveyor/Release-Suite"], "cannot name conveyor/release-suite"),
                ("Gate", ".push.ci: string, not array"),
            ):
                with self.subTest(bad_ci=bad_ci):
                    self._write_pack(pp, {**base, "push": {"env": {}, "ci": bad_ci}})
                    rc, err = self._check_with_stderr(pp)
                    self.assertEqual(rc, 1)
                    self.assertIn(expected, err)


if __name__ == "__main__":
    unittest.main()
