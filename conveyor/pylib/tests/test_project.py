# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/project.py
"""Unit tests for conveyor/pylib/project.py.

Run with: PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_project.
"""
import os
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib import local_checkout, project


class ProjectUnitTests(unittest.TestCase):
    def test_run_git_timeout_does_not_leak_url_or_command(self):
        # Bug caught: TimeoutExpired formatted the raw git command containing a token-in-username URL.
        secret_url = "https://ghp_timeout_secret@github.com/acme/private.git"
        timeout_err = subprocess.TimeoutExpired(
            cmd=["git", "clone", "--", secret_url, "/tmp/copy"],
            timeout=60,
        )
        with (
            mock.patch("pylib.project.subprocess.run", side_effect=timeout_err),
            self.assertRaises(project.ProjectError) as ctx,
        ):
            project._run_git(["clone", "--", secret_url, "/tmp/copy"], timeout=60, raw_urls=(secret_url,))
        self.assertNotIn("ghp_timeout_secret", str(ctx.exception))
        self.assertIn("timed out", str(ctx.exception))

    def test_redact_text_strips_origin_and_scp_credentials(self):
        # Bug caught: git errors printing only scheme://TOKEN@host or user:pass@host leaked credentials.
        self.assertEqual(
            project._redact_text(
                "fatal: could not read Password for 'https://ghp_abc@github.com': terminal prompts disabled",
                ("https://ghp_abc@github.com/acme/private.git",),
            ),
            "fatal: could not read Password for 'https://github.com': terminal prompts disabled",
        )
        self.assertEqual(
            project._redact_text(
                "fatal: auth failed for user:s3cret@gitlab.example.com:grp/app.git",
                ("user:s3cret@gitlab.example.com:grp/app.git",),
            ),
            "fatal: auth failed for user@gitlab.example.com:grp/app.git",
        )

    def test_validate_url_refuses_malformed_ipv6_and_port_with_usage_error(self):
        # Bug caught: malformed IPv6 or port URLs raised raw ValueError tracebacks instead of exit-2 usage errors.
        for bad in (
            "https://[::1/acme/app.git",
            "https://user:s3cret@[::1/acme/app.git",
            "https://github.com:badport/acme/app.git",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(project._UsageError) as ctx:
                    project._validate_url(bad)
                self.assertNotIn("s3cret", str(ctx.exception))

    def test_is_local_dir_remote_matches_setup_forms(self):
        # Bug caught: project.py omitted file:// remotes, sending local file:// origins to _cmd_detect().
        with tempfile.TemporaryDirectory() as tmp:
            bare = os.path.join(tmp, "origin.git")
            os.mkdir(bare)
            self.assertTrue(local_checkout.is_local_dir_remote(f"file://{bare}", tmp))
            self.assertTrue(local_checkout.is_local_dir_remote(f"file://localhost{bare}", tmp))
            self.assertTrue(local_checkout.is_local_dir_remote(bare, tmp))
            self.assertTrue(local_checkout.is_local_dir_remote("origin.git", tmp))
            self.assertFalse(local_checkout.is_local_dir_remote("file://", tmp))
            self.assertFalse(local_checkout.is_local_dir_remote("https://github.com/acme/app.git", tmp))
            self.assertFalse(local_checkout.is_local_dir_remote("git@github.com:acme/app.git", tmp))

    def test_parse_inspect_args_requires_json(self):
        # Bug caught: undocumented plain-text output branch ran when --json was omitted.
        with self.assertRaises(project._UsageError):
            project._parse_inspect_args(["/tmp/repo"])
        self.assertEqual(project._parse_inspect_args(["/tmp/repo", "--json"]), "/tmp/repo")


if __name__ == "__main__":
    unittest.main()
