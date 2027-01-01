# SPDX-License-Identifier: Apache-2.0
"""Tests for gating Claude-only Foreman settings writes when Claude is absent while preserving multi-CLI Foreman."""
import io
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import common, main, run, terminal


class ForemanClaudeGating(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fd = os.path.join(self.tmp.name, "fd")
        self.main = os.path.join(self.tmp.name, "repo")
        os.makedirs(self.main)
        self.addCleanup(os.chdir, os.getcwd())
        for patcher in (
            mock.patch.dict(os.environ),
            mock.patch.object(common, "FD", self.fd),
            mock.patch.object(common, "HOSTF", os.path.join(self.tmp.name, "host.json")),
            mock.patch.object(run, "MAIN", self.main),
            mock.patch.object(common, "marked", return_value=""),
            mock.patch.object(common, "mine", return_value=[("alpha", self.main)]),
            mock.patch.object(main, "_pinned", return_value=True),
            mock.patch.object(common, "_hostjson", return_value={"foreman": {}}),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)
        os.environ.update(
            HOME=self.tmp.name,
            XDG_DATA_HOME=self.tmp.name,
            XDG_CONFIG_HOME=self.tmp.name,
            CODEX_HOME=os.path.join(self.tmp.name, ".codex"),
        )
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        os.environ.pop("CONVEYOR_AGY_HOOKS", None)
        os.environ.pop("CONVEYOR_OPENCODE_PLUGINS", None)

    def test_setup_skips_claude_local_settings_when_claude_absent_and_keeps_codex_hooks(self):
        """Bug caught: foreman setup unconditionally created main/.claude/settings.local.json with no Claude CLI or
        config folder present."""
        codex_dir = Path(os.environ["CODEX_HOME"])
        codex_dir.mkdir(parents=True)
        out = io.StringIO()
        err = io.StringIO()
        with mock.patch("shutil.which", side_effect=lambda name: "/bin/codex" if name == "codex" else None), \
                mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            rc = main.setup([])
        self.assertEqual(rc, 0, err.getvalue())
        self.assertIn("skipped Claude local settings", out.getvalue())
        self.assertFalse(os.path.exists(os.path.join(self.main, ".claude")))
        self.assertTrue(os.path.isfile(os.path.join(self.fd, "settings.json")))
        self.assertTrue((codex_dir / "hooks.json").is_file())

    def test_multicli_foreman_launch_does_not_require_claude(self):
        """Bug caught: foreman --cli codex must continue launching cleanly when claude is absent."""
        with mock.patch.object(main, "_launch_ok", return_value="/bin/codex") as ok, \
                mock.patch.object(terminal, "launch", return_value=0) as launch, \
                mock.patch("sys.stdout", io.StringIO()):
            rc = main.launch(["--cli", "codex"])
        self.assertEqual(rc, 0)
        ok.assert_called_once_with("codex", update=True)
        # main._launch_cli() always passes model=model (None when --model is omitted) to terminal.launch().
        launch.assert_called_once_with("codex", "/bin/codex", False, model=None, tokens="240000")
        self.assertTrue(os.path.isfile(os.path.join(self.fd, "state.md")))
        self.assertFalse(os.path.exists(os.path.join(self.main, ".claude")))
