# SPDX-License-Identifier: Apache-2.0
"""Unit tests for private client auth link cleanup in client.run_login()."""
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)

from pylib.foreman import client, common
from pylib.tests.foreman.common_fixture import Base

CLI_LAYOUT = (
    ("codex", ".codex", ".codex"),
    ("opencode", ".local/share/opencode", "data/opencode"),
)


class RunLoginAuth(Base):
    def _cli_stub(self, name, body):
        # stub: run_login() executes the CLI binary as a subprocess under umask 0077 in a private cwd.
        binary = Path(self.t, name)
        binary.write_text(f"#!{sys.executable}\nimport os, pathlib\n{body}\n", encoding="utf-8")
        binary.chmod(0o700)
        return str(binary)

    def _seed_host(self, source, token="stale-host"):
        host = Path(self.t, source)
        host.mkdir(parents=True, exist_ok=True)
        (host / "auth.json").write_text(token, encoding="utf-8")

    def test_run_login_unlinks_managed_auth_symlink_and_preserves_retry(self):
        # Bug caught: run_login() leaving the managed auth.json symlink and ../.foreman-auth.json causes EACCES on
        # CLI write and lets retry _auth() overwrite the new credentials with the stale host file.
        Path(common.FD).mkdir()
        for cli, source, destination in CLI_LAYOUT:
            with self.subTest(cli=cli):
                self._seed_host(source, "stale-host")
                with mock.patch.dict(os.environ, {"HOME": self.t}, clear=True):
                    env = client.profile(cli)
                    private = Path(env["HOME"], destination)
                    target = private / "auth.json"
                    saved = private.parent / ".foreman-auth.json"
                    self.assertTrue(target.is_symlink())
                    self.assertEqual(target.readlink(), saved)
                    self.assertTrue(saved.is_file())

                    binary = self._cli_stub(
                        f"{cli}-login",
                        f"target = {str(target)!r}\n"
                        f"saved = {str(saved)!r}\n"
                        "assert not os.path.lexists(target), f'{target} still exists'\n"
                        "assert not os.path.lexists(saved), f'{saved} still exists'\n"
                        "pathlib.Path(target).write_text('fresh-private', encoding='utf-8')",
                    )
                    self.assertEqual(client.run_login(cli, binary), 0)
                    self.assertFalse(target.is_symlink())
                    self.assertTrue(target.is_file())
                    self.assertEqual(target.read_text(encoding="utf-8"), "fresh-private")
                    self.assertFalse(os.path.lexists(saved))

                    # Retry path: profile() calls _auth() and must keep the regular private auth.json.
                    client.profile(cli)
                    self.assertFalse(target.is_symlink())
                    self.assertEqual(target.read_text(encoding="utf-8"), "fresh-private")
                    self.assertFalse(os.path.lexists(saved))

    def test_run_login_refuses_unexpected_auth_symlink(self):
        # Bug caught: run_login() unlinking an unexpected auth.json symlink or ../.foreman-auth.json instead of
        # refusing before starting the CLI.
        Path(common.FD).mkdir()
        for cli, source, destination in CLI_LAYOUT:
            with self.subTest(cli=cli):
                self._seed_host(source, "stale-host")
                with mock.patch.dict(os.environ, {"HOME": self.t}, clear=True):
                    env = client.profile(cli)
                    private = Path(env["HOME"], destination)
                    target = private / "auth.json"
                    saved = private.parent / ".foreman-auth.json"
                    outside = Path(self.t, f"{cli}-outside.json")
                    outside.write_text("keep", encoding="utf-8")
                    target.unlink()
                    target.symlink_to(outside)
                    marker = Path(self.t, f"{cli}-ran")
                    binary = self._cli_stub(f"{cli}-unexpected", f"pathlib.Path({str(marker)!r}).touch()")

                    with self.assertRaisesRegex(ValueError, "unexpected credential link"):
                        client.run_login(cli, binary)
                    self.assertTrue(target.is_symlink())
                    self.assertEqual(target.readlink(), outside)
                    self.assertTrue(saved.is_file())
                    self.assertFalse(marker.exists())

    def test_run_login_keeps_private_file_and_clears_stale_saved(self):
        # Bug caught: run_login() removing an existing regular private auth.json or leaving an orphan
        # ../.foreman-auth.json behind on re-login.
        Path(common.FD).mkdir()
        for cli, source, destination in CLI_LAYOUT:
            with self.subTest(cli=cli):
                self._seed_host(source, "stale-host")
                with mock.patch.dict(os.environ, {"HOME": self.t}, clear=True):
                    env = client.profile(cli)
                    private = Path(env["HOME"], destination)
                    target = private / "auth.json"
                    saved = private.parent / ".foreman-auth.json"
                    target.unlink()
                    target.write_text("existing-private", encoding="utf-8")
                    # client.profile() already left saved as a 0400 orphan copy of the host auth file.
                    self.assertTrue(saved.is_file())

                    binary = self._cli_stub(
                        f"{cli}-relogin",
                        f"target = {str(target)!r}\n"
                        f"saved = {str(saved)!r}\n"
                        "assert os.path.isfile(target) and not os.path.islink(target)\n"
                        "assert not os.path.lexists(saved)\n"
                        "assert pathlib.Path(target).read_text(encoding='utf-8') == 'existing-private'",
                    )
                    self.assertEqual(client.run_login(cli, binary), 0)
                    self.assertEqual(target.read_text(encoding="utf-8"), "existing-private")
                    self.assertFalse(os.path.lexists(saved))

    def test_run_login_unlinks_broken_managed_symlink(self):
        # Bug caught: run_login() skipping a dangling managed auth.json symlink because exists() is False.
        Path(common.FD).mkdir()
        for cli, source, destination in CLI_LAYOUT:
            with self.subTest(cli=cli):
                self._seed_host(source, "stale-host")
                with mock.patch.dict(os.environ, {"HOME": self.t}, clear=True):
                    env = client.profile(cli)
                    private = Path(env["HOME"], destination)
                    target = private / "auth.json"
                    saved = private.parent / ".foreman-auth.json"
                    saved.unlink()
                    self.assertTrue(target.is_symlink())
                    self.assertFalse(target.exists())

                    binary = self._cli_stub(
                        f"{cli}-broken",
                        f"assert not os.path.lexists({str(target)!r})\n"
                        f"pathlib.Path({str(target)!r}).write_text('repaired', encoding='utf-8')",
                    )
                    self.assertEqual(client.run_login(cli, binary), 0)
                    self.assertFalse(target.is_symlink())
                    self.assertEqual(target.read_text(encoding="utf-8"), "repaired")


if __name__ == "__main__":
    unittest.main()
