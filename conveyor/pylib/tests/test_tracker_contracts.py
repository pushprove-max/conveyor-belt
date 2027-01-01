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
import sys
import tempfile
import unittest
from typing import Any
from unittest import mock

from pylib.forge.base import ForgeBase
from pylib.tracker import auth, cli
from pylib.tracker.azdo import AzdoTracker
from pylib.tracker.base import (
    CAPABILITY_KEYS,
    TRACKER_TYPES,
    TrackerBase,
    TrackerError,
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

    def test_azure_devops_takes_one_tag_off_with_one_read(self):
        # Bugs caught: a removal that read the relations, children and team members, that dropped the other tags, or that
        # wrote over a tag saved after the read, as the write did not name the revision it rests on.
        drv = AzdoTracker(org="acme", project="proj", env={"AZDO_PAT": "pat"})
        item = {"id": 50, "rev": 7, "fields": {"System.Tags": "bug; Awaiting-Deploy; P1"}}
        with mock.patch.object(drv, "_request_json", side_effect=[item, {}]) as request:
            drv.remove_label("#50", "awaiting-deploy")
        read, write = request.call_args_list
        self.assertEqual(read.args[0], "GET")
        self.assertTrue(read.args[1].endswith("&fields=System.Tags"), read.args[1])
        self.assertEqual((write.args[0], write.kwargs["body"]),
                         ("PATCH", [{"op": "test", "path": "/rev", "value": 7},
                                    {"op": "add", "path": "/fields/System.Tags", "value": "bug; P1"}]))

    def test_azure_devops_keeps_a_tag_saved_after_the_read(self):
        # Bug caught: a tag that another user saved between the read and the write was erased by the write of the older list.
        drv = AzdoTracker(org="acme", project="proj", env={"AZDO_PAT": "pat"})
        item: dict[str, Any] = {"rev": 7, "tags": "bug; awaiting-deploy"}

        def server(method: str, _url: str, *, body: Any = None, **_kw: Any) -> dict[str, Any]:
            if method == "GET":
                answer = {"id": 50, "rev": item["rev"], "fields": {"System.Tags": item["tags"]}}
                item.update(rev=8, tags="bug; awaiting-deploy; urgent")  # the other user's save
                return answer
            for op in body:
                if op["op"] == "test" and op["path"] == "/rev" and op["value"] != item["rev"]:
                    raise TrackerError("the work item was changed")
            item.update(rev=item["rev"] + 1, tags=body[-1]["value"])
            return {}

        with (mock.patch.object(drv, "_request_json", side_effect=server),
              self.assertRaisesRegex(TrackerError, "the work item was changed")):
            drv.remove_label("#50", "awaiting-deploy")
        self.assertEqual(item["tags"], "bug; awaiting-deploy; urgent")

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
        # Bug caught: ci_state made abstract (breaking GitLab/AzDO) or silently returning green.
        from pylib.forge.azdo import AzdoForge
        from pylib.forge.base import ForgeError
        from pylib.forge.gitlab import GitLabForge
        for cls in (GitLabForge, AzdoForge):
            self.assertIs(cls.ci_state, ForgeBase.ci_state)
        attrs = {name: (lambda self, *a, **kw: None) for name in expected_abstract}
        minimal_forge = type("MinimalForge", (ForgeBase,), attrs)()
        with self.assertRaisesRegex(ForgeError, "remote CI checks are not supported on this forge"):
            minimal_forge.ci_state("abc123", ["Gate"])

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
            capabilities_for("bogus")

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

    def test_token_env_for_all_trackers(self):
        # Bug caught: _token_env failing to scope AZDO_PAT/LINEAR_API_KEY to tracker host or leaving stale TOKEN_HOST_ENV.
        tok = "secret-unsaved-tok-4321"
        base = {"PATH": "/usr/bin", auth.TOKEN_HOST_ENV: "https://stale.example"}

        gh_cloud = cli._token_env({"type": "github"}, tok, base)
        self.assertEqual(gh_cloud["GH_TOKEN"], tok)
        self.assertNotIn(auth.TOKEN_HOST_ENV, gh_cloud)
        gh_ent = cli._token_env({"type": "github", "host": "GH.Corp.Example"}, tok, base)
        self.assertEqual(gh_ent["GH_HOST"], "gh.corp.example")
        self.assertEqual(gh_ent["GH_ENTERPRISE_TOKEN"], tok)
        self.assertNotIn("GH_TOKEN", gh_ent)
        self.assertNotIn(auth.TOKEN_HOST_ENV, gh_ent)
        # Bug caught (E3): unset tracker.host with ambient GH_HOST must use GH_ENTERPRISE_TOKEN and clear stale GH_TOKEN.
        gh_env_host = cli._token_env(
            {"type": "github", "repo": "o/r"},
            tok,
            {**base, "GH_HOST": "GHE.Corp.Example", "GH_TOKEN": "stale-gh-tok"},
        )
        self.assertEqual(gh_env_host["GH_HOST"], "ghe.corp.example")
        self.assertEqual(gh_env_host["GH_ENTERPRISE_TOKEN"], tok)
        self.assertNotIn("GH_TOKEN", gh_env_host)
        # Explicit github.com overrides ambient GH_HOST and clears stale GH_ENTERPRISE_TOKEN.
        gh_override = cli._token_env(
            {"type": "github", "host": "github.com"},
            tok,
            {**base, "GH_HOST": "ghe.corp.example", "GH_ENTERPRISE_TOKEN": "stale-ent-tok"},
        )
        self.assertEqual(gh_override["GH_HOST"], "github.com")
        self.assertEqual(gh_override["GH_TOKEN"], tok)
        self.assertNotIn("GH_ENTERPRISE_TOKEN", gh_override)
        with self.assertRaises(TrackerError):
            cli._token_env({"type": "github", "host": "https://bad.example"}, tok, base)
        self.assertEqual(cli._token_env({"type": "gitlab"}, tok, base)["GITLAB_TOKEN"], tok)
        az_env = cli._token_env({"type": "azure-devops", "host": "http://127.0.0.1:9999"}, tok, base)
        self.assertEqual(az_env["AZDO_PAT"], tok)
        self.assertEqual(az_env[auth.TOKEN_HOST_ENV], "http://127.0.0.1:9999")
        lin_env = cli._token_env({"type": "linear", "host": "http://127.0.0.1:8888"}, tok, base)
        self.assertEqual(lin_env["LINEAR_API_KEY"], tok)
        self.assertEqual(lin_env[auth.TOKEN_HOST_ENV], "http://127.0.0.1:8888")
        loc_env = cli._token_env({"type": "local"}, tok, base)
        self.assertNotIn(auth.TOKEN_HOST_ENV, loc_env)

    def test_unsaved_config_token_stdin_and_auth_dedup(self):
        # Bug caught: unsaved --config/--token-stdin writing auth files, leaking tokens, accepting --token/--token-stdin on local, or duplicating auth checks.
        tok = "secret-unsaved-tok-4321"
        repo = os.path.join(self.tmp.name, "unsaved-repo")
        _init_git_repo(repo)
        os.chdir(repo)
        cfg_file = os.path.join(self.tmp.name, "cfg.json")
        with open(cfg_file, "w", encoding="utf-8") as f:
            json.dump({"type": "gitlab", "host": "gitlab.example.com", "repo": "grp/app", "authRef": "stale-ref"}, f)

        seen: dict[str, Any] = {}

        def fake_reach(tracker, root, *, include_auth, remote=None, env=None):
            seen["tracker"] = tracker
            seen["token"] = (env or {}).get("GITLAB_TOKEN")
            seen["include_auth"] = include_auth
            return "gitlab.example.com", "grp/app", "private", [
                {"name": "auth", "ok": False, "detail": f"bad token {tok}"},
                {"name": "repo", "ok": False, "detail": "skipped"},
            ]

        with (
            mock.patch.object(cli, "_driver_reach", side_effect=fake_reach),
            mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(f"{tok}\n".encode()))),
        ):
            rc, out, err = _capture_cli(["test", "--config", cfg_file, "--token-stdin", "--json"])
        self.assertEqual(rc, 1, err)
        self.assertEqual(seen["token"], tok)
        self.assertNotIn("authRef", seen["tracker"])
        self.assertNotIn(tok, out)
        self.assertNotIn(tok, err)
        self.assertIn("[redacted]", out)
        self.assertIsNone(json.loads(out)["authRef"])
        self.assertFalse(os.path.exists(os.path.join(self.xdg, "conveyor", auth.AUTH_FILE)))

        # Refuse --token on argv and --token-stdin on local.
        rc, _out, err = _capture_cli(["test", "--token", tok])
        self.assertEqual(rc, 2)
        self.assertIn("--token-stdin", err)
        local_cfg = os.path.join(self.tmp.name, "local.json")
        with open(local_cfg, "w", encoding="utf-8") as f:
            json.dump({"type": "local", "storage": "state"}, f)
        rc, _out, err = _capture_cli(["test", "--config", local_cfg, "--token-stdin", "--json"])
        self.assertEqual(rc, 1)
        self.assertIn("not supported for tracker type 'local'", err)

        # authRef with azure-devops replaces checks[-1] on failing driver auth check instead of duplicating auth.
        auth.set_ref("ado-tok", tracker_type="azure-devops", method="token", host="dev.azure.com", token=tok)
        fail_extra = [{"name": "auth", "ok": False, "detail": "HTTP 401"}, {"name": "access", "ok": False, "detail": "skipped"}]
        with mock.patch.object(cli, "_driver_reach", return_value=("dev.azure.com", None, None, fail_extra)):
            _h, _r, _v, checks = cli._run_test_checks(
                {"type": "azure-devops", "org": "acme", "project": "p", "authRef": "ado-tok"}, repo
            )
        auth_checks = [c for c in checks if c["name"] == "auth"]
        self.assertEqual(len(auth_checks), 1)
        self.assertFalse(auth_checks[0]["ok"])
        self.assertEqual(auth_checks[0]["authRef"], "ado-tok")

    def test_github_auth_ref_env_and_token_call_driver_reach(self):
        # Bug caught: F3 _run_test_checks skipped GitHub driver reach check for env and saved token authRefs.
        repo = os.path.join(self.tmp.name, "gh-auth-repo")
        _init_git_repo(repo, pack={"tracker": {"type": "github", "repo": "acme/app"}})
        env_tok = "ghp_env_secret_1234"
        saved_tok = "ghp_saved_secret_5678"
        auth.set_ref("gh-env", tracker_type="github", method="env", env_var="TEST_GH_PAT")
        auth.set_ref("gh-tok", tracker_type="github", method="token", host="ghe.example.com", token=saved_tok)

        seen_envs: list[dict] = []

        def fake_reach(tracker, root, *, include_auth=False, remote=None, env=None):
            seen_envs.append(dict(env or {}))
            tok = (env or {}).get("GH_ENTERPRISE_TOKEN") or (env or {}).get("GH_TOKEN") or ""
            return "github.com", "acme/app", "private", [
                {"name": "repo", "ok": False, "detail": f"HTTP 401 bad {tok}"},
            ]

        with mock.patch.object(cli, "_driver_reach", side_effect=fake_reach):
            _h, _r, _v, checks_env = cli._run_test_checks(
                {"type": "github", "repo": "acme/app", "authRef": "gh-env"},
                repo,
                env={"PATH": "/usr/bin", "TEST_GH_PAT": env_tok},
            )
            self.assertEqual(seen_envs[-1]["GH_TOKEN"], env_tok)
            self.assertFalse(any(c["name"] == "repo" and c["ok"] for c in checks_env))
            self.assertNotIn(env_tok, json.dumps(checks_env))

            _h, _r, _v, checks_tok = cli._run_test_checks(
                {"type": "github", "host": "ghe.example.com", "repo": "acme/app", "authRef": "gh-tok"},
                repo,
                env={"PATH": "/usr/bin"},
            )
            self.assertEqual(seen_envs[-1]["GH_ENTERPRISE_TOKEN"], saved_tok)
            self.assertEqual(seen_envs[-1]["GH_HOST"], "ghe.example.com")
            self.assertNotIn(saved_tok, json.dumps(checks_tok))

            # Host mismatch on GitHub token authRef fails closed without calling the driver.
            calls_before = len(seen_envs)
            _h, _r, _v, checks_bad = cli._run_test_checks(
                {"type": "github", "host": "github.com", "repo": "acme/app", "authRef": "gh-tok"},
                repo,
                env={"PATH": "/usr/bin"},
            )
            self.assertEqual(len(seen_envs), calls_before)
            self.assertFalse(checks_bad[-1]["ok"])
            self.assertIn("scoped to", checks_bad[-1]["detail"])

        with mock.patch.object(cli, "_driver_reach", side_effect=cli.TrackerError(f"boom {env_tok}")):
            with self.assertRaises(cli.TrackerError) as ctx:
                cli._run_test_checks(
                    {"type": "github", "repo": "acme/app", "authRef": "gh-env"},
                    repo,
                    env={"PATH": "/usr/bin", "TEST_GH_PAT": env_tok},
                )
            self.assertNotIn(env_tok, str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
