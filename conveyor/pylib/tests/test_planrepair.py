# SPDX-License-Identifier: Apache-2.0
"""Unit tests for conveyor/pylib/planrepair.py (issue #4002)."""
import io
import json
import sys
import unittest
from unittest import mock

from pylib import planrepair


class PlanRepairTests(unittest.TestCase):
    def run_main(self, argv, text):
        out = io.BytesIO()
        stdin = io.TextIOWrapper(io.BytesIO(text.encode("utf-8", "surrogateescape")), encoding="utf-8")
        stdout = io.TextIOWrapper(out, encoding="utf-8")
        with mock.patch.object(sys, "stdin", stdin), mock.patch.object(sys, "stdout", stdout):
            rc = planrepair.main(argv)
            stdout.flush()
        return rc, out.getvalue().decode("utf-8", "surrogateescape")

    def test_shell_quotes_in_issue_body_repaired_faithfully(self):
        # Bug it catches (#4002): 10 unescaped shell quotes in one issue body (such as [ -S "$sock" ]) made fromjson
        # discard the entire finished draft.
        raw = (
            '[\n'
            '  {"title": "First", "body": "Plain body."},\n'
            '  {\n'
            '    "title": "Second",\n'
            '    "body": "Run `[ -S "$sock" ]`, `[ -f "$pid" ]`, `echo "$a" "$b" "$c"`."\n'
            '  }\n'
            ']'
        )
        issues, quotes, controls = planrepair.repair_issues(raw)
        self.assertEqual(len(issues), 2)
        self.assertEqual(quotes, 10)
        self.assertEqual(controls, 0)
        self.assertEqual(
            issues[1]["body"],
            'Run `[ -S "$sock" ]`, `[ -f "$pid" ]`, `echo "$a" "$b" "$c"`.',
        )

    def test_quotes_before_comma_colon_and_brace(self):
        # Bug it catches (#4002): unescaped quotes adjacent to ",", ":" or "}" trigger property-name and delimiter
        # errors rather than only missing-comma errors; ambiguous `"b": "c"` after a comma must be refused as an extra key.
        raw = '[{"title": "Delims", "body": "Use "a", -f "c" and echo "}" here."}]'
        issues, quotes, controls = planrepair.repair_issues(raw)
        self.assertEqual(quotes, 6)
        self.assertEqual(controls, 0)
        self.assertEqual(issues[0]["body"], 'Use "a", -f "c" and echo "}" here.')

        ambig = '[{"title": "Delims", "body": "Use "a", "b": "c" and echo "}" here."}]'
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(ambig)
        self.assertIn('key other than title, body or planItems ("b")', str(ctx.exception))
        self.assertIn("issue 1, line 1", str(ctx.exception))

    def test_literal_newline_and_tab_with_unescaped_quotes(self):
        # Bug it catches (#4002): literal newlines and tabs inside a string with unescaped quotes caused parse errors.
        raw = (
            '[{"title": "Ctrl",\n'
            '  "body": "Check [ -S "$sock" ]\n'
            '\tnext line\r\n'
            'end"}]'
        )
        issues, quotes, controls = planrepair.repair_issues(raw)
        self.assertEqual(quotes, 2)
        self.assertEqual(controls, 4)
        self.assertEqual(issues[0]["body"], 'Check [ -S "$sock" ]\n\tnext line\r\nend')

    def test_already_escaped_quotes_and_even_backslashes_preserved(self):
        # Bug it catches (#4002): escaping an already-escaped quote or miscounting an even backslash run corrupts text.
        raw = r'[{"title": "Esc", "body": "Keep \"ok\" and path \\"$sock\\""}]'
        issues, quotes, controls = planrepair.repair_issues(raw)
        self.assertEqual(quotes, 2)
        self.assertEqual(controls, 0)
        self.assertEqual(issues[0]["body"], 'Keep "ok" and path \\"$sock\\"')

    def test_cutoff_unterminated_string_and_eof_fail_with_place(self):
        # Bug it catches (#4002): a truncated block must never be repaired; the failure must name issue, line and snippet.
        cases = [
            '[\n  {"title": "One", "body": "ok"},\n  {\n    "title": "Two",\n    "body": "cut off here',
            '[\n  {"title": "One", "body": "ok"},\n  {\n    "title": "Two",\n    "body": "done"',
        ]
        for raw in cases:
            with self.subTest(raw=raw):
                with self.assertRaises(planrepair.RepairError) as ctx:
                    planrepair.repair_issues(raw)
                msg = str(ctx.exception)
                self.assertTrue(msg.startswith("its issues block is cut off"), msg)
                self.assertIn("issue 2, line 3", msg)
                self.assertIn('"', msg)

    def test_invalid_escape_fails_immediately_with_place(self):
        # Bug it catches (#4002): non-repairable parser errors must stop and name the issue, line and snippet.
        raw = (
            '[\n'
            '  {"title": "One", "body": "ok"},\n'
            '  {\n'
            '    "title": "Two",\n'
            '    "body": "bad \\q escape"\n'
            '  }\n'
            ']'
        )
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(raw)
        msg = str(ctx.exception)
        self.assertTrue(msg.startswith("its issues block is not JSON"), msg)
        self.assertIn("issue 2, line 3", msg)
        self.assertIn("bad \\q escape", msg)

    def test_max_500_quotes_limit(self):
        # Bug it catches (#4002): unbounded repair loops on corrupt blocks; stops after 500 quote marks.
        body = " ".join('"$x"' for _ in range(251))  # 502 unescaped quote marks
        raw = '[{"title": "Many", "body": "' + body + '"}]'
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(raw)
        msg = str(ctx.exception)
        self.assertIn("after 500 quote marks repaired", msg)
        self.assertIn("issue 1, line 1", msg)

    def test_repair_keeps_plan_items(self):
        # Repair must not discard the assignments before the draft can insert them.
        issues, _, _ = planrepair.repair_issues('[{"planItems":[2,1],"title":"One","body":"say "hi""}]')
        self.assertEqual(issues[0]["planItems"], [2, 1])

    def test_extra_key_after_repair_fails_with_issue_and_place(self):
        # A repaired block with an unknown key must fail naming issue and place.
        raw = (
            '[\n'
            '  {"title": "One", "body": "ok"},\n'
            '  {\n'
            '    "title": "Two",\n'
            '    "body": "run [ -S "$sock" ]",\n'
            '    "priority": "P1"\n'
            '  }\n'
            ']'
        )
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(raw)
        msg = str(ctx.exception)
        self.assertIn('key other than title, body or planItems ("priority")', msg)
        self.assertIn("issue 2, line 4", msg)
        self.assertIn("priority", msg)

    def test_missing_or_nontext_field_after_repair_fails_with_place(self):
        # Bug it catches (#4002): repaired items missing title/body or with non-string values must fail naming place.
        missing = '[{"title": "One", "body": "a "b""}, {"title": "Two"}]'
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(missing)
        self.assertIn('missing "body"', str(ctx.exception))
        self.assertIn("issue 2, line 1", str(ctx.exception))

        nontext = '[{"title": "One", "body": "a "b""}, {"title": 42, "body": "ok"}]'
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(nontext)
        self.assertIn('non-text "title"', str(ctx.exception))
        self.assertIn("issue 2, line 1", str(ctx.exception))

    def test_duplicate_key_from_unescaped_json_example_refused(self):
        # Bug it catches (#4002): json.loads silently dropped an earlier "body" when an unescaped example split it
        # into two keys with the same name, losing the start of the issue body while reporting repair success.
        raw = '[{"title": "T", "body": "Now \'{"title": "x", "body": "y"}\' fails.\\n\\n## Cause\\n..."}]'
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(raw)
        msg = str(ctx.exception)
        self.assertIn('repeated key ("body")', msg)
        self.assertIn("issue 1, line 1", msg)
        self.assertIn('"body": "y"', msg)

        nested = '[{"title": "One", "body": "ok"}, {\n  "title": "Two",\n  "body": "a",\n  "body": "b"\n}]'
        with self.assertRaises(planrepair.RepairError) as ctx:
            planrepair.repair_issues(nested)
        msg = str(ctx.exception)
        self.assertIn('repeated key ("body")', msg)
        self.assertIn("issue 2, line 4", msg)

    def test_added_escapes_only_rejects_text_edits(self):
        # Bug it catches (#4002): repair must reject any change other than added backslashes before quotes or raw \n/\t/\r.
        self.assertTrue(planrepair._added_escapes_only('a"b\nc\td', r'a\"b\nc\td'))
        self.assertFalse(planrepair._added_escapes_only('a"b', 'a"c'))
        self.assertFalse(planrepair._added_escapes_only('a"b', r'a\"x'))
        self.assertFalse(planrepair._added_escapes_only('ab', r'a\b'))

    def test_cli_exit_codes_and_surrogate_roundtrip(self):
        # Bug it catches (#4002): plandraftsave() depends on exit 0 JSON, exit 3 reason, exit 64 bad argv, and byte preservation.
        self.assertEqual(self.run_main(["arg"], "[]")[0], 64)
        rc, out = self.run_main([], '[{"title": "T", "body": "run "$x" \udcff"}]')
        self.assertEqual(rc, 0)
        parsed = json.loads(out)
        self.assertEqual(parsed["quotes"], 2)
        self.assertEqual(parsed["controls"], 0)
        self.assertEqual(parsed["issues"][0]["body"], 'run "$x" \udcff')

        rc, out = self.run_main([], '[{"title": "T", "body": "cut')
        self.assertEqual(rc, 3)
        self.assertTrue(out.startswith("its issues block is cut off"), out)


if __name__ == "__main__":
    unittest.main()
