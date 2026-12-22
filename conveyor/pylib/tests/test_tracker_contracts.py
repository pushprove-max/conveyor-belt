# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/base.py
# unit: conveyor/pylib/forge/base.py
# unit: conveyor/pylib/tracker/cli.py
"""Unit tests for TrackerBase, ForgeBase, capabilities_for, and tracker.cli.

Run by conveyor/unit/unit.sh when pylib/tracker/base.py, pylib/forge/base.py, or
pylib/tracker/cli.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_tracker_contracts.
"""
import contextlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.forge.base import ForgeBase
from pylib.tracker import auth, cli
from pylib.tracker.base import (
    CAPABILITY_KEYS,
    TRACKER_TYPES,
    TrackerBase,
    UnsupportedCapabilityError,
    capabilities_for,
    positive_int,
)


def _capture_cli(argv):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = cli.main(argv)
    return rc, out.getvalue(), err.getvalue()


def _init_git_repo(path, remote_url=None, pack=None):
    os.makedirs(path, exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)
    if remote_url is not None:
        subprocess.run(["git", "-C", path, "remote", "add", "origin", remote_url], check=True)
    if pack is not None:
        os.makedirs(os.path.join(path, ".conveyor"), exist_ok=True)
        with open(os.path.join(path, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            json.dump(pack, f)


class TrackerAndForgeContractsTests(unittest.TestCase):
    def test_tracker_base_abstract_and_optional_methods(self):
        # Bug caught: TrackerBase missing a required abstract operation or failing to raise on optional defaults.
        expected_abstract = {
            "capabilities",
            "auth_status",
            "reach_check",
            "list_issues",
            "get_issue",
            "create_issue",
            "edit_issue",
            "comment_issue",
            "close_issue",
            "reopen_issue",
            "list_labels",
            "create_label",
            "label_events",
            "search_issues",
            "issue_url",
        }
        self.assertEqual(TrackerBase.__abstractmethods__, frozenset(expected_abstract))

        attrs = {name: (lambda self, *a, **kw: None) for name in expected_abstract}
        minimal_cls = type("MinimalTracker", (TrackerBase,), attrs)
        inst = minimal_cls()
        with self.assertRaises(UnsupportedCapabilityError):
            inst.edit_history(1)
        with self.assertRaises(UnsupportedCapabilityError):
            inst.attach_subissues(1, [2])
        with self.assertRaises(UnsupportedCapabilityError):
            inst.rate_limit()

    def test_forge_base_abstract_methods(self):
        # Bug caught: ForgeBase missing a required abstract forge operation.
        expected_abstract = {
            "repo_slug",
            "repo_visibility",
            "pr_list",
            "pr_view",
            "pr_create",
            "pr_edit",
            "pr_merge",
            "merge_commit_allowed",
            "commit_status_get",
            "commit_status_set",
            "release_create",
        }
        self.assertEqual(ForgeBase.__abstractmethods__, frozenset(expected_abstract))

    def test_capabilities_for_all_types_and_copy_isolation(self):
        # Bug caught: unknown tracker type accepted, missing capability keys, or callers mutating shared dict.
        self.assertEqual(TRACKER_TYPES, auth.AUTH_TYPES)
        for ttype in TRACKER_TYPES:
            caps = capabilities_for(ttype)
            self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
            self.assertTrue(all(isinstance(v, bool) for v in caps.values()))
        local_caps = capabilities_for("local")
        self.assertFalse(local_caps["auth_required"])
        self.assertFalse(local_caps["forge"])
        local_caps["forge"] = True
        self.assertFalse(capabilities_for("local")["forge"])
        with self.assertRaises(ValueError):
            capabilities_for("jira")

    def test_positive_int_parses_strict_positive_values(self):
        # Bug caught: positive_int accepting booleans, zero, negatives, non-ASCII digits, or malformed values.
        for raw, expected in ((1, 1), (42, 42), ("1", 1), ("007", 7), ("42", 42)):
            with self.subTest(raw=raw):
                self.assertEqual(positive_int(raw), expected)
        for bad in (
            True,
            False,
            0,
            "0",
            "00",
            -1,
            "-1",
            "-42",
            "٢",
            "２",
            "²",
            None,
            "",
            " ",
            " 1",
            "1 ",
            "+1",
            "#1",
            "1.0",
            1.5,
            1.0,
            "abc",
            [],
            {},
        ):
            with self.subTest(bad=bad):
                self.assertIsNone(positive_int(bad))


class TrackerCliTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.orig_cwd = os.getcwd()
        self.addCleanup(os.chdir, self.orig_cwd)
        self.xdg = os.path.join(self.tmp.name, "xdg")
        self.env_patch = mock.patch.dict(
            os.environ,
            {"XDG_CONFIG_HOME": self.xdg, "HOME": os.path.join(self.tmp.name, "home")},
            clear=False,
        )
        self.env_patch.start()
        self.addCleanup(self.env_patch.stop)

    def test_detect_reports_payload_and_rejects_unparseable(self):
        # Bug caught: detect --json returning wrong remote coordinates or passing unparseable remotes.
        repo = os.path.join(self.tmp.name, "repo")
        _init_git_repo(repo, remote_url="https://gitlab.example.com/grp/sub/app.git")
        os.chdir(repo)
        rc, out, err = _capture_cli(["detect", "--json"])
        self.assertEqual(rc, 0, err)
        payload = json.loads(out)
        self.assertEqual(payload["remoteUrl"], "https://gitlab.example.com/grp/sub/app.git")
        self.assertEqual(payload["provider"], "gitlab")
        self.assertEqual(payload["repo"], "grp/sub/app")

        subprocess.run(["git", "-C", repo, "remote", "set-url", "origin", "https://dev.azure.com/acme/bad"], check=True)
        rc, out, err = _capture_cli(["detect", "--json"])
        self.assertEqual(rc, 1)
        self.assertIn("could not parse", err)

    def test_capabilities_uses_pack_default_and_rejects_bad_type(self):
        # Bug caught: capabilities ignoring pack tracker.type or accepting invalid --type values.
        repo = os.path.join(self.tmp.name, "repo")
        _init_git_repo(repo, pack={"tracker": {"type": "linear", "team": "ENG"}})
        os.chdir(repo)
        rc, out, err = _capture_cli(["capabilities", "--json"])
        self.assertEqual(rc, 0, err)
        data = json.loads(out)
        self.assertEqual(data["type"], "linear")
        self.assertFalse(data["capabilities"]["forge"])

        rc, _out, err = _capture_cli(["capabilities", "--type", "invalid"])
        self.assertEqual(rc, 2)
        self.assertIn("invalid tracker type", err)

    def test_tracker_test_checks_auth_ref_env_token_and_mismatch(self):
        # Bug caught: tracker test leaking raw tokens/env values or passing missing/mismatched/non-string authRef.
        repo = os.path.join(self.tmp.name, "repo")
        secret = "tok-very-secret-5678"
        auth.set_ref("lin-tok", tracker_type="linear", method="token", host="api.linear.app", token=secret)
        auth.set_ref("lin-env", tracker_type="linear", method="env", host="api.linear.app", env_var="TEST_LIN_TOK")

        _init_git_repo(repo, pack={"tracker": {"type": "linear", "host": "api.linear.app", "team": "ENG", "forge": "none", "authRef": "lin-tok"}})
        os.chdir(repo)
        ok_reach = {"ok": True, "type": "linear", "host": "api.linear.app", "team": "ENG", "checks": [{"name": "auth", "ok": True, "detail": "ok"}]}
        with mock.patch("pylib.tracker.linear.LinearTracker.reach_check", return_value=ok_reach):
            rc, out, err = _capture_cli(["test", "--json"])
        self.assertEqual(rc, 0, err)
        self.assertNotIn(secret, out)
        self.assertIn("****5678", out)

        # Missing env var fails, present env var passes without printing its value.
        with open(os.path.join(repo, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            json.dump({"tracker": {"type": "linear", "team": "ENG", "forge": "none", "authRef": "lin-env"}}, f)
        env_secret = "env-val-never-print"
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("TEST_LIN_TOK", None)
            rc, out, _err = _capture_cli(["test", "--json"])
            self.assertEqual(rc, 1)
            self.assertFalse(json.loads(out)["ok"])
        with (
            mock.patch.dict(os.environ, {"TEST_LIN_TOK": env_secret}, clear=False),
            mock.patch("pylib.tracker.linear.LinearTracker.reach_check", return_value=ok_reach),
        ):
            rc, out, err = _capture_cli(["test", "--json"])
            self.assertEqual(rc, 0, err)
            self.assertNotIn(env_secret, out)

        # Mismatched tracker type fails.
        with open(os.path.join(repo, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            json.dump({"tracker": {"type": "github", "authRef": "lin-tok"}}, f)
        rc, out, _err = _capture_cli(["test", "--json"])
        self.assertEqual(rc, 1)
        self.assertIn("expected 'github'", out)

        # Non-string authRef must fail instead of silently falling back to CLI lookup.
        with open(os.path.join(repo, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            json.dump({"tracker": {"type": "github", "authRef": ""}}, f)
        rc, _out, err = _capture_cli(["test", "--json"])
        self.assertEqual(rc, 1)
        self.assertIn("invalid tracker.authRef", err)


if __name__ == "__main__":
    unittest.main()
