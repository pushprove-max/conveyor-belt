# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/auth.py
"""Unit tests for conveyor/pylib/tracker/auth.py.

Run by conveyor/unit/unit.sh when pylib/tracker/auth.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_tracker_auth.
"""
import contextlib
import fcntl
import io
import json
import os
import stat
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

from pylib.tracker import auth


def _capture_main(argv, stdin_text=""):
    out, err = io.StringIO(), io.StringIO()
    stdin = mock.Mock()
    stdin.buffer = io.BytesIO(stdin_text.encode("utf-8"))
    with mock.patch("sys.stdin", stdin), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = auth.main(argv)
    return rc, out.getvalue(), err.getvalue()


class TrackerAuthPathAndMask(unittest.TestCase):
    def test_auth_path_resolution_and_refusals(self):
        # Bug caught: auth_path ignoring XDG_CONFIG_HOME, dropping $HOME/.config fallback,
        # or accepting unset/relative/traversal paths.
        self.assertEqual(
            auth.auth_path({"XDG_CONFIG_HOME": "/xdg", "HOME": "/acct/u"}),
            "/xdg/conveyor/tracker-auth.json",
        )
        self.assertEqual(
            auth.auth_path({"XDG_CONFIG_HOME": "", "HOME": "/acct/u"}),
            "/acct/u/.config/conveyor/tracker-auth.json",
        )
        self.assertEqual(
            auth.auth_path({"HOME": "/acct/u"}),
            "/acct/u/.config/conveyor/tracker-auth.json",
        )
        for bad in (
            {},
            {"XDG_CONFIG_HOME": "", "HOME": ""},
            {"XDG_CONFIG_HOME": "rel/xdg"},
            {"XDG_CONFIG_HOME": "/xdg/../escape"},
            {"HOME": "rel/home"},
        ):
            with self.subTest(env=bad), self.assertRaises(auth.AuthError):
                auth.auth_path(bad)

    def test_mask_token_hides_short_and_shows_last_four(self):
        # Bug caught: short tokens (<= 4 chars) printed in full or long tokens leaking prefix chars.
        self.assertEqual(auth.mask_token("a"), "****")
        self.assertEqual(auth.mask_token("abcd"), "****")
        self.assertEqual(auth.mask_token("abcde"), "****bcde")
        self.assertEqual(auth.mask_token("glpat-secret-9876"), "****9876")


class TrackerAuthStore(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.xdg = os.path.join(self.tmp.name, "xdg")
        self.path = os.path.join(self.xdg, "conveyor", auth.AUTH_FILE)

    def test_crud_all_methods_mode_0600_and_no_temp_leftovers(self):
        # Bug caught: store dropped optional fields, left insecure mode or temp files, leaked raw tokens
        # from set_ref/list_refs, or created directories on read-only list of an absent store.
        self.assertEqual(auth.list_refs(path=self.path), [])
        self.assertFalse(os.path.exists(self.xdg))

        secret = "glpat-super-secret-4321"
        saved_cli = auth.set_ref(
            "gh-main", tracker_type="github", method="cli", host="github.example.com", path=self.path
        )
        saved_env = auth.set_ref(
            "ado-work",
            tracker_type="azure-devops",
            method="env",
            host="dev.azure.com",
            org="acme",
            env_var="ADO_PAT",
            path=self.path,
        )
        saved_tok = auth.set_ref(
            "gl-self",
            tracker_type="gitlab",
            method="token",
            host="gitlab.example.com",
            org="team",
            token=secret,
            path=self.path,
        )
        self.assertEqual(saved_cli, {"type": "github", "method": "cli", "host": "github.example.com"})
        self.assertEqual(
            saved_env,
            {"type": "azure-devops", "method": "env", "host": "dev.azure.com", "org": "acme", "envVar": "ADO_PAT"},
        )
        self.assertEqual(saved_tok["token"], "****4321")
        self.assertNotIn(secret, json.dumps(saved_tok))

        mode = stat.S_IMODE(os.stat(self.path).st_mode)
        self.assertEqual(mode, 0o600)
        names = sorted(os.listdir(os.path.dirname(self.path)))
        self.assertEqual(names, [auth.AUTH_FILE, auth.LOCK_FILE])

        listed = auth.list_refs(path=self.path)
        self.assertEqual([item["ref"] for item in listed], ["ado-work", "gh-main", "gl-self"])
        self.assertNotIn(secret, json.dumps(listed))
        self.assertEqual(listed[2]["token"], "****4321")

        # Replacing a token entry with cli drops the old raw token completely.
        auth.set_ref("gl-self", tracker_type="gitlab", method="cli", host="gitlab.example.com", path=self.path)
        with open(self.path, encoding="utf-8") as f:
            raw_disk = f.read()
        self.assertNotIn(secret, raw_disk)

        auth.remove_ref("ado-work", path=self.path)
        self.assertEqual([item["ref"] for item in auth.list_refs(path=self.path)], ["gh-main", "gl-self"])

        with self.assertRaisesRegex(auth.AuthError, "not found"):
            auth.remove_ref("missing", path=self.path)

    def test_remove_on_absent_store_creates_nothing(self):
        # Bug caught: remove_ref created conveyor/ and tracker-auth.lock when the store did not exist.
        with self.assertRaisesRegex(auth.AuthError, "not found"):
            auth.remove_ref("ghost", path=self.path)
        self.assertFalse(os.path.exists(self.xdg))

    def test_validation_rejects_bad_entries_and_corrupt_store(self):
        # Bug caught: store accepted invalid refs/methods/fields or silently repaired corrupt JSON.
        bad_calls = [
            {"ref": "../bad", "tracker_type": "github", "method": "cli"},
            {"ref": "r1", "tracker_type": "bogus", "method": "cli"},
            {"ref": "r1", "tracker_type": "github", "method": "oauth"},
            {"ref": "r1", "tracker_type": "github", "method": "cli", "env_var": "X"},
            {"ref": "r1", "tracker_type": "github", "method": "cli", "token": "secret"},
            {"ref": "r1", "tracker_type": "github", "method": "env"},
            {"ref": "r1", "tracker_type": "github", "method": "env", "env_var": "1BAD"},
            {"ref": "r1", "tracker_type": "github", "method": "env", "env_var": "OK", "token": "secret"},
            {"ref": "r1", "tracker_type": "linear", "method": "token"},
            {"ref": "r1", "tracker_type": "linear", "method": "token", "token": ""},
            {"ref": "r1", "tracker_type": "linear", "method": "token", "token": "bad\nline"},
            {"ref": "r1", "tracker_type": "linear", "method": "token", "token": "tok-secret-1", "env_var": "NO"},
            {"ref": "r1", "tracker_type": "jira", "method": "token", "token": "tok-secret-2", "user": "not-an-email"},
            {"ref": "r1", "tracker_type": "jira", "method": "token", "token": "tok-secret-2", "user": "a:b@example.com"},
            {"ref": "r1", "tracker_type": "local", "method": "cli", "host": "bad host"},
        ]
        for kwargs in bad_calls:
            with self.subTest(kwargs=kwargs):
                with self.assertRaises(auth.AuthError) as ctx:
                    auth.set_ref(path=self.path, new=False, **kwargs)
                tok = kwargs.get("token")
                if tok:
                    self.assertNotIn(tok, str(ctx.exception))

        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        bad_docs = [
            "{not json",
            "[]",
            json.dumps({"version": True, "refs": {}}),
            json.dumps({"version": 2, "refs": {}}),
            json.dumps({"version": 1, "refs": {}, "extra": 1}),
            json.dumps({"version": 1, "refs": {"ok": {"type": "github", "method": "cli", "extra": 1}}}),
        ]
        for doc in bad_docs:
            with open(self.path, "w", encoding="utf-8") as f:
                f.write(doc)
            with self.subTest(doc=doc), self.assertRaises(auth.AuthError):
                auth.list_refs(path=self.path)

    def test_refuses_symlinks_hardlinks_fifos_and_wrong_owner(self):
        # Bug caught: store followed symlinked auth file/lock/dir, accepted hard links or FIFOs,
        # or skipped st_uid ownership checks on files and directories.
        folder = os.path.dirname(self.path)
        os.makedirs(folder, exist_ok=True)
        real = os.path.join(self.tmp.name, "real.json")
        with open(real, "w", encoding="utf-8") as f:
            f.write('{"version": 1, "refs": {}}\n')

        # Symlinked auth file.
        os.symlink(real, self.path)
        with self.assertRaisesRegex(auth.AuthError, "symlink"):
            auth.list_refs(path=self.path)
        with self.assertRaisesRegex(auth.AuthError, "symlink"):
            auth.set_ref("r1", tracker_type="github", method="cli", path=self.path)
        os.unlink(self.path)

        # Hard-linked auth file.
        os.link(real, self.path)
        with self.assertRaisesRegex(auth.AuthError, "hard link"):
            auth.list_refs(path=self.path)
        with self.assertRaisesRegex(auth.AuthError, "single-link|hard link"):
            auth.set_ref("r1", tracker_type="github", method="cli", path=self.path)
        os.unlink(self.path)

        # FIFO auth file.
        os.mkfifo(self.path)
        with self.assertRaisesRegex(auth.AuthError, "FIFO"):
            auth.list_refs(path=self.path)
        with self.assertRaisesRegex(auth.AuthError, "FIFO"):
            auth.set_ref("r1", tracker_type="github", method="cli", path=self.path)
        os.unlink(self.path)

        # Symlinked lock file.
        lock_path = os.path.join(folder, auth.LOCK_FILE)
        if os.path.lexists(lock_path):
            os.unlink(lock_path)
        os.symlink(real, lock_path)
        with self.assertRaisesRegex(auth.AuthError, "symlink"):
            auth.set_ref("r1", tracker_type="github", method="cli", path=self.path)
        os.unlink(lock_path)

        # Wrong-owner directory/file/lock checks (mock getuid since non-root tests cannot chown).
        auth.set_ref("r1", tracker_type="github", method="cli", path=self.path)
        with mock.patch("os.getuid", return_value=os.getuid() + 1):
            with self.assertRaisesRegex(auth.AuthError, "wrong owner"):
                auth.list_refs(path=self.path)
            with self.assertRaisesRegex(auth.AuthError, "wrong owner"):
                auth.set_ref("r2", tracker_type="github", method="cli", path=self.path)

        # Symlinked parent conveyor/ directory.
        link_xdg = os.path.join(self.tmp.name, "link-xdg")
        os.makedirs(link_xdg, exist_ok=True)
        os.symlink(folder, os.path.join(link_xdg, auth.AUTH_DIR))
        link_path = os.path.join(link_xdg, auth.AUTH_DIR, auth.AUTH_FILE)
        with self.assertRaisesRegex(auth.AuthError, "symlink"):
            auth.list_refs(path=link_path)
        with self.assertRaisesRegex(auth.AuthError, "symlink"):
            auth.set_ref("r3", tracker_type="github", method="cli", path=link_path)

    def test_set_ref_waits_for_exclusive_flock_and_keeps_concurrent_write(self):
        # Bug caught: reading tracker-auth.json before acquiring tracker-auth.lock allowed a
        # concurrent writer's update to be silently overwritten.
        folder = os.path.dirname(self.path)
        os.makedirs(folder, exist_ok=True)
        lock_path = os.path.join(folder, auth.LOCK_FILE)
        holder_fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
        self.addCleanup(os.close, holder_fd)
        fcntl.flock(holder_fd, fcntl.LOCK_EX)

        reached = threading.Event()
        real_flock = fcntl.flock
        errors: list[BaseException] = []

        def _spy_flock(fd, op):
            if fd != holder_fd and op == fcntl.LOCK_EX:
                reached.set()
            return real_flock(fd, op)

        def _writer():
            try:
                auth.set_ref("first", tracker_type="github", method="cli", path=self.path)
            except (auth.AuthError, OSError, RuntimeError, TypeError, ValueError) as exc:
                errors.append(exc)

        with mock.patch.object(auth.fcntl, "flock", side_effect=_spy_flock):
            t = threading.Thread(target=_writer)
            t.start()
            self.assertTrue(reached.wait(timeout=5), "writer did not reach exclusive flock")
            # Simulate another writer completing while holding the lock, just before release.
            payload = {"version": 1, "refs": {"second": {"type": "linear", "method": "env", "envVar": "LIN_KEY"}}}
            with open(self.path, "w", encoding="utf-8") as f:
                json.dump(payload, f)
            real_flock(holder_fd, fcntl.LOCK_UN)
            t.join(timeout=5)
            self.assertFalse(t.is_alive(), "writer stayed blocked after lock release")

        self.assertEqual(errors, [])
        refs = [item["ref"] for item in auth.list_refs(path=self.path)]
        self.assertEqual(refs, ["first", "second"])


class TrackerAuthCli(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.env = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": self.tmp.name, "HOME": self.tmp.name}, clear=False)
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_concurrent_new_saves_cannot_replace_the_winner(self):
        args = ["auth", "set", "shared", "--type", "linear", "--method", "env", "--env-var"]
        names = ["FIRST_KEY", "SECOND_KEY"]
        ready = threading.Barrier(2, timeout=5)
        real_flock = fcntl.flock

        def together(fd, op):
            # Both saves must reach the lock before either can create the entry.
            ready.wait()
            return real_flock(fd, op)

        err = io.StringIO()
        with mock.patch.object(fcntl, "flock", together), contextlib.redirect_stderr(err), \
                contextlib.redirect_stdout(io.StringIO()), ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(auth.main, [args + [name, "--new"] for name in names]))

        self.assertCountEqual(results, [0, 1], err.getvalue())
        self.assertIn("a login named shared exists already", err.getvalue())
        self.assertEqual(auth.get_ref("shared")["envVar"], names[results.index(0)])

        rc, _, error = _capture_main(args + ["REPLACEMENT_KEY"])
        self.assertEqual(rc, 0, error)
        self.assertEqual(auth.get_ref("shared")["envVar"], "REPLACEMENT_KEY")

    def test_cli_masks_secrets_refuses_argv_token_and_supports_help(self):
        # Bug caught: CLI accepted --token on argv, echoed raw secrets on set/list, or failed --help.
        rc, out, err = _capture_main(["--help"])
        self.assertEqual(rc, 0)
        self.assertIn("tracker auth set", out)
        self.assertEqual(err, "")

        secret = "lin_api_secret_wxyz"
        rc, out, err = _capture_main(
            ["auth", "set", "lin1", "--type", "linear", "--method", "token", "--token", secret]
        )
        self.assertEqual(rc, 2)
        self.assertIn("--token-stdin", err)
        self.assertNotIn(secret, out + err)

        rc, out, err = _capture_main(
            ["auth", "set", "lin1", "--type", "linear", "--method", "token", "--token-stdin"],
            stdin_text=secret + "\n",
        )
        self.assertEqual(rc, 0, err)
        self.assertNotIn(secret, out + err)

        rc, out, err = _capture_main(["auth", "list"])
        self.assertEqual(rc, 0, err)
        self.assertIn("****wxyz", out)
        self.assertNotIn(secret, out + err)

        rc, out, err = _capture_main(["auth", "list", "--json"])
        self.assertEqual(rc, 0, err)
        self.assertNotIn(secret, out + err)
        data = json.loads(out)
        self.assertEqual(data, [{"ref": "lin1", "type": "linear", "method": "token", "token": "****wxyz"}])

        rc, out, err = _capture_main(["auth", "remove", "lin1"])
        self.assertEqual(rc, 0, err)
        rc, out, err = _capture_main(["auth", "list"])
        self.assertEqual(rc, 0, err)
        self.assertIn("No tracker auth entries configured.", out)


if __name__ == "__main__":
    unittest.main()
