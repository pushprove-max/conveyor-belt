# SPDX-License-Identifier: Apache-2.0
"""Model and effort flag tests for Foreman non-Claude drivers (codex, opencode, antigravity)."""
import tempfile
import unittest
from unittest import mock

from pylib.foreman import antigravity, codex, opencode


class ForemanDriverModelFlags(unittest.TestCase):
    def test_driver_model_flag_and_inspect(self):
        # Bug caught (#3853, #3861): Foreman non-Claude drivers did not include -m/--model or effort flags in argv()
        # or rejected them in inspect() because tail-position checks assumed fixed args.
        for cli, cls, native_id, model, effort, flag, want_val, extra_toks in (
            ("codex", codex.Codex, "11111111-1111-4111-8111-111111111111", "cx-1", "high",
             "-m", "cx-1", ("-c", 'model_reasoning_effort="high"')),
            ("opencode", opencode.OpenCode, "ses_1234", "p/m", "low",
             "-m", "p/m#low", ()),
            ("antigravity", antigravity.Antigravity, "cv-1234", "gem-1", "high",
             "--model", "gem-1", ("--effort", "high")),
        ):
            with self.subTest(cli=cli):
                drv = cls(f"/usr/bin/{cli}", model=model, effort=effort)
                for sid in (None, native_id):
                    argv = drv.argv(sid)
                    idx = argv.index(flag)
                    self.assertEqual(argv[idx + 1], want_val)
                    for tok in extra_toks:
                        self.assertIn(tok, argv)
                    with tempfile.TemporaryDirectory() as cwd, \
                            mock.patch.object(drv, "_check"), \
                            mock.patch.object(drv, "exists", return_value=True), \
                            mock.patch.object(antigravity, "_isolated"):
                        got = drv.inspect(argv, cwd, {"HOME": cwd, "XDG_CONFIG_HOME": cwd})
                        self.assertTrue(got["deny_all"])
                bare = cls(f"/usr/bin/{cli}").argv(None)
                self.assertNotIn("-m", bare)
                self.assertNotIn("--model", bare)
                self.assertNotIn("--effort", bare)
        # Antigravity skips a conflicting --effort when model slug already ends with a different effort suffix.
        self.assertNotIn("--effort", antigravity.Antigravity("/usr/bin/agy", model="gem-1-low", effort="high").argv(None))


if __name__ == "__main__":
    unittest.main()
