# SPDX-License-Identifier: Apache-2.0
"""Unit tests for conveyor/pylib/local_checkout.py.

Run by conveyor/unit/unit.sh when pylib/local_checkout.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_local_checkout.
"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib import local_checkout


def _init_repo(path, remote=None, pack_remote=None):
    os.makedirs(os.path.join(path, ".conveyor"), exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)
    subprocess.run(
        ["git", "-C", path, "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "init"],
        check=True,
    )
    pack = {}
    if pack_remote is not None:
        pack["remote"] = pack_remote
    with open(os.path.join(path, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
        json.dump(pack, f)
    if remote is not None:
        subprocess.run(["git", "-C", path, "remote", "add", pack_remote or "origin", remote], check=True)
    return os.path.realpath(path)


def _add_worktree(main, wt):
    subprocess.run(["git", "-C", main, "worktree", "add", "-q", "--detach", wt], check=True)
    return os.path.realpath(wt)


class IsRemoteHost(unittest.TestCase):
    def test_matches_hostfile_semantics(self):
        # Bug caught: remote-vs-local classification diverging from .claude/scripts/hostfile.sh.
        me = local_checkout.this_host()
        self.assertFalse(local_checkout.is_remote_host(None))
        self.assertFalse(local_checkout.is_remote_host([]))
        self.assertFalse(local_checkout.is_remote_host({}))
        self.assertFalse(local_checkout.is_remote_host({"host": "buildbox", "ssh": None}))
        self.assertFalse(local_checkout.is_remote_host({"host": me, "ssh": "builder"}))
        self.assertTrue(local_checkout.is_remote_host({"host": "buildbox", "ssh": "builder"}))
        self.assertTrue(local_checkout.is_remote_host({"host": "buildbox", "ssh": ""}))
        self.assertTrue(local_checkout.is_remote_host({"local": False, "target": "builder"}))
        self.assertFalse(local_checkout.is_remote_host({"local": True, "ssh": "builder"}))
        self.assertEqual(local_checkout.ssh_target({"local": False, "target": "builder"}), "builder")
        self.assertEqual(local_checkout.ssh_target({"host": "buildbox", "ssh": "bad target!"}), "")
        self.assertEqual(local_checkout.ssh_target({"host": me, "ssh": "builder"}), "")

    def test_records_from_host_default(self):
        # Bug caught: host.json without records dropping the default project record that hostfile.sh synthesizes.
        self.assertEqual(
            local_checkout.records_from_host({"main": "/srv/app"}),
            [{"repo": "project", "main": "/srv/app"}],
        )
        self.assertEqual(
            local_checkout.records_from_host({}, checkout="/srv/fallback"),
            [{"repo": "project", "main": "/srv/fallback"}],
        )
        self.assertEqual(local_checkout.records_from_host({"records": [{"repo": "alpha", "main": "/a"}]}),
                         [{"repo": "alpha", "main": "/a"}])

    def test_records_from_host_and_load_reject_invalid(self):
        # Bug caught: broken host.json or non-object/invalid records entries silently dropped or treated as local.
        with self.assertRaisesRegex(TypeError, "JSON object"):
            local_checkout.records_from_host([])
        for bad in (
            [],
            "bad",
            [{"repo": "alpha", "main": "/x"}, "bad"],
            [{"repo": "bad/name", "main": "/x"}],
            [{"repo": "alpha", "main": "relative/x"}],
            [{"repo": "alpha", "main": "/x\nb"}],
        ):
            with self.subTest(records=bad), self.assertRaisesRegex(ValueError, "records are not understood"):
                local_checkout.records_from_host({"records": bad})

        with tempfile.TemporaryDirectory() as d:
            for name, content, exc_cls, pat in (
                ("broken.json", "{", ValueError, "."),
                ("array.json", "[]", TypeError, "JSON object"),
                ("badrec.json", '{"records":[{"repo":"alpha","main":"/x"},"bad"]}', ValueError, "records are not understood"),
            ):
                p = os.path.join(d, name)
                with open(p, "w", encoding="utf-8") as f:
                    f.write(content)
                with self.subTest(file=name), self.assertRaisesRegex(exc_cls, pat):
                    local_checkout.load_host_config(p)


class ParseGitRemote(unittest.TestCase):
    def test_allowlist_and_normalization(self):
        # Bug caught: looser URL parsing dropping host/owner identity or accepting local/file paths.
        self.assertEqual(
            local_checkout.parse_git_remote("https://GitHub.com:443/Acme/Alpha.git"),
            ("github.com", "acme", "alpha"),
        )
        self.assertEqual(
            local_checkout.parse_git_remote("git@github.com:Acme/Alpha.git"),
            ("github.com", "acme", "alpha"),
        )
        self.assertEqual(
            local_checkout.parse_git_remote("ssh://git@[2001:0db8::1]:22/org/sub/repo"),
            ("[2001:db8::1]", "org/sub", "repo"),
        )
        self.assertEqual(
            local_checkout.parse_git_remote("https://git.example.com:8443/org/repo.git"),
            ("git.example.com:8443", "org", "repo"),
        )
        for bad in ("", "/abs/path", "./rel", "~/repo", "file:///tmp/repo", "https://example.com/org/repo?x=1",
                    "https://example.com/org/../repo", "git@example.com:repo", "https://example.com/a\nb"):
            with self.subTest(bad=bad):
                self.assertIsNone(local_checkout.parse_git_remote(bad))


class LocalCheckout(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        self.env = mock.patch.dict(os.environ, {"XDG_DATA_HOME": os.path.join(self.t, "xdg-data")})
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_local_record_main(self):
        # Bug caught: valid local records[].main failing to resolve to its realpath.
        repo = _init_repo(os.path.join(self.t, "alpha"), remote="https://github.com/acme/alpha.git")
        host_cfg = {"host": local_checkout.this_host()}
        recs = [{"repo": "alpha", "main": repo}]
        self.assertEqual(local_checkout.local_checkout("alpha", recs, host_cfg), repo)
        self.assertIsNone(local_checkout.local_checkout("missing", recs, host_cfg))

    def test_remote_nonexistent_main_matches_local_without_touching_remote(self):
        # Bug caught: remote-SSH records[].main being probed locally via os.lstat/git -C or failing to match local checkout.
        sib = _init_repo(os.path.join(self.t, "alpha-local"), remote="git@github.com:acme/alpha.git")
        other = _init_repo(os.path.join(self.t, "beta-local"), remote="git@github.com:acme/beta.git")
        remote_main = "/remote-only-host/nonexistent/alpha"
        host_cfg = {"host": "buildbox", "ssh": "builder"}
        recs = [{"repo": "alpha", "main": remote_main}]

        real_lstat = os.lstat
        real_run = subprocess.run
        lstat_paths = []
        run_argvs = []

        def spy_lstat(path, *args, **kwargs):
            lstat_paths.append(os.fspath(path))
            return real_lstat(path, *args, **kwargs)

        def spy_run(argv, *args, **kwargs):
            run_argvs.append(list(argv))
            return real_run(argv, *args, **kwargs)

        with mock.patch("os.lstat", side_effect=spy_lstat), mock.patch("subprocess.run", side_effect=spy_run):
            got = local_checkout.local_checkout("alpha", recs, host_cfg, fallback_main=other)

        self.assertEqual(got, sib)
        self.assertFalse(any(remote_main in p for p in lstat_paths), f"lstat touched remote path: {lstat_paths}")
        self.assertFalse(any(remote_main in str(a) for a in run_argvs), f"subprocess touched remote path: {run_argvs}")

    def test_remote_ambiguous_requires_expected_identity(self):
        # Bug caught: ambiguous same-name repos on different owners/hosts silently picking the wrong local checkout.
        one = _init_repo(os.path.join(self.t, "a1"), remote="git@github.com:org1/alpha.git")
        two = _init_repo(os.path.join(self.t, "a2"), remote="git@github.com:org2/alpha.git")
        host_cfg = {"host": "buildbox", "ssh": "builder"}
        recs = [{"repo": "alpha", "main": "/remote/alpha"}]
        self.assertIsNone(local_checkout.local_checkout("alpha", recs, host_cfg, fallback_main=one))
        self.assertEqual(
            local_checkout.local_checkout(
                "alpha", recs, host_cfg, fallback_main=one, expected=("github.com", "org2", "alpha")
            ),
            two,
        )

    def test_remote_cached_identity_disambiguates_and_never_flips(self):
        # Bug caught (E1): host_local_main / Board foremen() ignored remote-identities.json, hiding a running Foreman
        # when fork siblings existed; once cached, deleting the matched clone must return None rather than flip.
        one = _init_repo(os.path.join(self.t, "a1"), remote="git@github.com:org1/alpha.git")
        two = _init_repo(os.path.join(self.t, "a2"), remote="git@github.com:org2/alpha.git")
        host_cfg = {"host": "buildbox", "ssh": "builder"}
        recs = [{"repo": "alpha", "main": "/remote/alpha"}]
        cdir = local_checkout.cache_dir()
        os.makedirs(cdir, exist_ok=True)
        with open(os.path.join(cdir, local_checkout.CACHE_NAME), "w", encoding="utf-8") as f:
            json.dump({local_checkout.cache_key("builder", "alpha", "/remote/alpha"): "github.com/org2/alpha"}, f)
        self.assertEqual(local_checkout.local_checkout("alpha", recs, host_cfg, fallback_main=one), two)
        shutil.rmtree(two)
        self.assertIsNone(local_checkout.local_checkout("alpha", recs, host_cfg, fallback_main=one))

    def test_remote_lane_worktree_git_common_dir(self):
        # Bug caught: remote-SSH lane worktree not resolving to its owned main checkout via git-common-dir.
        main = _init_repo(os.path.join(self.t, "alpha-main"), remote="https://github.com/acme/alpha.git")
        wt = _add_worktree(main, os.path.join(self.t, "alpha-wt"))
        host_cfg = {"host": "buildbox", "ssh": "builder"}
        recs = [{"repo": "alpha", "main": "/remote/alpha"}]
        self.assertEqual(local_checkout.local_checkout("alpha", recs, host_cfg, worktree=wt), main)
        recs_lane = [{"repo": "alpha", "main": "/remote/alpha", "lanes": {"research": {"worktree": wt}}}]
        self.assertEqual(local_checkout.local_checkout("alpha", recs_lane, host_cfg), main)

    def test_symlink_and_wrong_owner_rejected(self):
        # Bug caught: accepting symlinked checkouts/worktrees/.git or directories owned by another uid.
        real = _init_repo(os.path.join(self.t, "alpha"), remote="https://github.com/acme/alpha.git")
        wt = _add_worktree(real, os.path.join(self.t, "alpha-wt"))
        sym_repo = os.path.join(self.t, "alpha-link")
        sym_wt = os.path.join(self.t, "alpha-wt-link")
        os.symlink(real, sym_repo)
        os.symlink(wt, sym_wt)

        local_cfg = {"host": local_checkout.this_host()}
        remote_cfg = {"host": "buildbox", "ssh": "builder"}

        # Symlinked main checkout (local mode)
        self.assertIsNone(local_checkout.local_checkout("alpha", [{"repo": "alpha", "main": sym_repo}], local_cfg))
        # Symlinked explicit worktree (remote mode) must fail closed even with valid fallback_main
        self.assertIsNone(
            local_checkout.local_checkout(
                "alpha", [{"repo": "alpha", "main": "/remote/alpha"}], remote_cfg, fallback_main=real, worktree=sym_wt
            )
        )
        # Symlinked .git inside a real directory
        fake_git = os.path.join(self.t, "fake-git")
        os.makedirs(os.path.join(fake_git, ".conveyor"))
        with open(os.path.join(fake_git, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            f.write("{}")
        os.symlink(os.path.join(real, ".git"), os.path.join(fake_git, ".git"))
        self.assertIsNone(local_checkout.local_checkout("alpha", [{"repo": "alpha", "main": fake_git}], local_cfg))

        # Wrong owner (os.getuid() differs from directory st_uid)
        wrong_uid = os.getuid() + 1
        with mock.patch("os.getuid", return_value=wrong_uid):
            self.assertIsNone(local_checkout.local_checkout("alpha", [{"repo": "alpha", "main": real}], local_cfg))
            self.assertIsNone(
                local_checkout.local_checkout(
                    "alpha", [{"repo": "alpha", "main": "/remote/alpha"}], remote_cfg, worktree=wt
                )
            )

    def test_state_dir_for_main(self):
        # Bug caught: state_dir_for_main mis-resolved local stateDir or probed remote-SSH records[].main locally.
        main = os.path.join(self.t, "repo")
        other = os.path.join(self.t, "other")
        link = os.path.join(self.t, "repo-link")
        ext = os.path.join(self.t, "ext-state")
        os.makedirs(main)
        os.makedirs(other)
        os.symlink(main, link)
        default = os.path.join(main, "conveyor", "state")

        self.assertEqual(local_checkout.state_dir_for_main(main, {"stateDir": ext}), ext)
        self.assertEqual(local_checkout.state_dir_for_main(main, {"main": main, "stateDir": ext}), ext)
        self.assertEqual(local_checkout.state_dir_for_main(main, {"main": link, "stateDir": ext}), ext)
        self.assertEqual(
            local_checkout.state_dir_for_main(main, {"records": [{"repo": "r", "main": link}], "stateDir": ext}),
            ext,
        )
        self.assertEqual(local_checkout.state_dir_for_main(main, {"main": other, "stateDir": ext}), default)
        self.assertEqual(local_checkout.state_dir_for_main(main, {"main": "", "stateDir": ext}), default)
        self.assertEqual(local_checkout.state_dir_for_main(main, {"stateDir": 123}), default)
        remote = {
            "host": "remote.example.com",
            "ssh": "builder@remote.example.com",
            "records": [{"repo": "r", "main": "/nonexistent/remote/repo"}],
            "stateDir": ext,
        }
        with mock.patch("os.path.realpath", side_effect=AssertionError("must not call realpath on remote")):
            self.assertEqual(local_checkout.state_dir_for_main(main, remote), default)


if __name__ == "__main__":
    unittest.main()
