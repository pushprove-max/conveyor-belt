# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/common.py, the Python twins of conveyor/foreman/lib.sh's functions that the ported Foreman scripts use
(issue 2681): a case for each, with the missing or unreadable file its bash twin handles. Each case runs in a folder of
its own and puts back the module's globals, the environment and the working folder. Run by conveyor/unit/unit.sh when
pylib/foreman/common.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import fcntl
import io
import json
import multiprocessing
import os
import shutil
import signal
import subprocess
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr
from unittest import mock

from pylib.foreman import (
    common,
    common_claim,
    common_local,
    files,
    main,
    note,
    run,
    start,
)
from pylib.tests.foreman.common_fixture import Base


class GitMain(Base):
    def test_git_main(self):
        # Bug caught: CONVEYOR_MAIN of a worktree taken as the worktree, not the main checkout (lib.sh's sed of /.git).
        wt = self.t + "/wt"
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "-c", "user.email=t@example.com", "-c", "user.name=t", "commit",
                        "-q", "--allow-empty", "-m", "one"], check=True)
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "worktree", "add", "-q", "--detach", wt], check=True)
        here = os.getcwd()
        self.addCleanup(os.chdir, here)
        os.chdir(wt)
        self.assertEqual(common.git_main(), common.CONVEYOR_MAIN)
        os.makedirs(self.t + "/none")
        os.chdir(self.t + "/none")
        with mock.patch.dict(os.environ, {"GIT_CEILING_DIRECTORIES": self.t}):
            self.assertEqual(common.git_main(), "")


class Init(Base):
    def test_init_names_and_folder(self):
        # Bug caught: the Foreman's name or folder read from another place than lib.sh's (foreman.name, its default,
        # and CONVEYOR_FOREMAN_DIR), so a wake went to another Foreman's pending folder.
        os.environ.update(XDG_CONFIG_HOME=self.t + "/cfg", CONVEYOR_FOREMAN_DIR=self.t + "/fd2", CONVEYOR_MAIN=self.t + "/alpha")
        os.makedirs(self.t + "/cfg/conveyor")
        common.init()
        self.assertEqual((common.HOSTF, common.FD, common.NAME, common.PENDING, common.MARK),
                         (self.t + "/cfg/conveyor/host.json", self.t + "/fd2", "Foreman", self.t + "/fd2/pending", self.t + "/fd2/session"))
        with open(self.t + "/cfg/conveyor/host.json", "w", encoding="utf-8") as f:
            json.dump({"foreman": {"name": "Gaffer"}}, f)
        common.init()
        self.assertEqual(common.NAME, "Gaffer")
        with open(self.t + "/cfg/conveyor/host.json", "w", encoding="utf-8") as f:
            f.write('{"foreman": "x"}')
        common.init()
        self.assertEqual(common.NAME, "Foreman", "a foreman key that is no object names no Foreman, as jq's // reads it")

    def test_init_state_folder(self):
        # Bug caught: with no CONVEYOR_FOREMAN_DIR, a folder other than `foreman` in the state folder the host file names.
        os.environ.update(XDG_CONFIG_HOME=self.t + "/cfg", CONVEYOR_MAIN=self.t + "/alpha")
        os.makedirs(self.t + "/cfg/conveyor")
        with open(self.t + "/cfg/conveyor/host.json", "w", encoding="utf-8") as f:
            json.dump({"stateDir": self.t + "/state"}, f)
        common.init()
        self.assertEqual(common.FD, self.t + "/state/foreman")


class Records(Base):
    def test_records(self):
        # Bug caught: the records read out of their order, or a host file with no records giving none, not this checkout.
        self.host({"records": [{"repo": "alpha", "main": "/a"}, {"repo": "beta", "main": "/b"}]})
        self.assertEqual(common.records(), [("alpha", "/a"), ("beta", "/b")])
        self.host({})
        self.assertEqual(common.records(), [("alpha", common.CONVEYOR_MAIN)], "no records: this checkout, named for its folder")

    def test_records_no_host_file(self):
        # Bug caught: no host file taken as records not understood, so `foreman.sh off` (mine, via the claim) failed and
        # left the waiter on, where the engine's projects() (lib/machine.sh) reads it as this checkout alone.
        self.assertFalse(os.path.exists(common.HOSTF))
        self.assertEqual(common.records(), [("alpha", common.CONVEYOR_MAIN)])
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)])

    def test_records_empty_list(self):
        # Bug caught: {"records": []} (the last project's record removed) taken as records not understood, so
        # `foreman.sh off` (mine, via the claim) failed and left the waiter on, where projects() reads it as no projects.
        self.host({"records": []})
        self.assertEqual(common.records(), [])
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)], "a checkout no record names is its own")

    def test_records_no_host_file_space_in_path(self):
        # Bug caught: with no host file, a checkout path with a space refused as if a host record named it, so
        # `foreman.sh off` failed where projects() takes any path that starts with /.
        common.CONVEYOR_MAIN = self.main("work projects/alpha")
        self.assertEqual(common.records(), [("alpha", common.CONVEYOR_MAIN)])
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)])

    def test_records_folder_name_with_a_space(self):
        # Bug caught: the record a checkout gets with no host file, or one with no records key, was named for its folder
        # and refused for the space in `alpha project`, by records() and by its bash twin in lib.sh, so `foreman.sh off`
        # failed and left the waiter on. A host record's name still has no space (test_records_not_understood).
        common.CONVEYOR_MAIN = self.main("alpha project")
        self.assertEqual(common.records(), [("alpha project", common.CONVEYOR_MAIN)], "no host file")
        self.host({})
        self.assertEqual(common.records(), [("alpha project", common.CONVEYOR_MAIN)], "a host file with no records key")
        os.makedirs(self.t + "/cfg/conveyor")
        shutil.copy(common.HOSTF, self.t + "/cfg/conveyor/host.json")
        lib = os.path.join(os.path.dirname(os.path.dirname(common.__file__)), "..", "foreman", "lib.sh")
        run = subprocess.run(["bash", "-c", '. "$1" && records', "_", lib], capture_output=True, text=True, timeout=60, check=False,
                             env={**os.environ, "XDG_CONFIG_HOME": self.t + "/cfg", "CONVEYOR_MAIN": common.CONVEYOR_MAIN})
        self.assertEqual((run.stdout, run.stderr), (f"alpha project\t{common.CONVEYOR_MAIN}\n", ""), "lib.sh records")

    def test_records_not_understood(self):
        # Bug caught: a host file that does not read, or a record of a bad shape, taken as no record (a Foreman of
        # nothing) where lib.sh says the records are not understood.
        for h in ("{broken", {"records": [{"repo": "a b", "main": "/a"}]}, {"records": [{"repo": "a", "main": "/a"}] * 2},
                  {"records": [{"repo": "a", "main": "/a b"}]}, {"records": [{"repo": "a", "main": "rel"}]}):
            with self.subTest(host=h):
                self.host(h)
                err = io.StringIO()
                with redirect_stderr(err):
                    self.assertIsNone(common.records())
                self.assertIn("are not understood", err.getvalue())


class RepoName(Base):
    def test_repo_name(self):
        # Bug caught: a pack that does not read, or a missing checkout, failing the name in place of origin's or none.
        m = self.main("beta", "git@example.com:owner/gamma.git")
        self.assertEqual(common.repo_name(m), "gamma")
        os.makedirs(m + "/.conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{broken")
        self.assertEqual(common.repo_name(m), "gamma", "a pack that does not read names origin")
        self.assertEqual(common.repo_name(self.t + "/missing"), "", "no checkout there: no name")


class Ledger(Base):
    def test_ledger(self):
        # Bug caught: a main with no checkout here given as the ledger, or this checkout's own repo not found by origin.
        beta = self.main("beta")
        self.assertEqual(common.ledger("beta", beta), beta)
        self.assertIsNone(common.ledger("beta", self.t + "/elsewhere"), "a main with no checkout here, of another repo")
        self.main("alpha", "https://example.com/owner/delta")
        self.assertEqual(common.ledger("delta", self.t + "/elsewhere"), common.CONVEYOR_MAIN, "a record of this checkout's repo")


class Mine(Base):
    def test_mine_group(self):
        # Bug caught: a Foreman's group read in the records' order, or with a record of no group in it.
        b = self.main("beta")
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}, {"repo": "beta", "main": b}, {"repo": "c", "main": "/c"}],
                   "foreman": {"groups": [["beta", "alpha"]]}})
        self.assertEqual(common.mine(), [("beta", b), ("alpha", common.CONVEYOR_MAIN)], "the group, in its order")

    def test_mine_own_by_link(self):
        # Bug caught: a record naming this checkout by a link not taken as its own, or a checkout no record names given none.
        os.symlink(common.CONVEYOR_MAIN, self.t + "/link")
        self.host({"records": [{"repo": "alpha", "main": self.t + "/link"}]})
        self.assertEqual(common.mine(), [("alpha", self.t + "/link")], "a record naming this checkout by a link")
        self.host({"records": [{"repo": "z", "main": "/z"}]})
        self.assertEqual(common.mine(), [("alpha", common.CONVEYOR_MAIN)], "a checkout no record names: its own")

    def test_mine_not_understood(self):
        # Bug caught: a project in two groups (two Foremen) or a host file that does not read, taken as a Foreman of
        # its own checkout alone.
        for h in ({"records": [{"repo": "alpha", "main": "/a"}], "foreman": {"groups": [["alpha"], ["alpha"]]}},
                  {"records": [{"repo": "alpha", "main": "/a"}], "foreman": {"groups": "alpha"}}, "{broken"):
            with self.subTest(host=h):
                self.host(h)
                with redirect_stderr(io.StringIO()):
                    self.assertIsNone(common.mine())

    def test_mine_require_record_single_machine(self):
        # Bug caught: single-machine host.json (no ssh, or invalid ssh) accepting a local checkout whose path differs
        # from record.main even when its repo name matches.
        self.main("alpha", "git@example.com:owner/alpha.git")
        for host in ({"records": [{"repo": "alpha", "main": "/remote/alpha"}]},
                     {"ssh": "-o bad", "records": [{"repo": "alpha", "main": "/remote/alpha"}]}):
            with self.subTest(host=host):
                self.host(host)
                self.assertEqual(common.mine(require_record=True), [])
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}]})
        self.assertEqual(common.mine(require_record=True), [("alpha", common.CONVEYOR_MAIN)])

    def test_mine_require_record_remote_ssh(self):
        # Bug caught: remote-SSH host.json rejecting the workstation's local checkout matching record.repo when
        # record.main is a remote path, or accepting an unregistered repo, a local .git checkout, or a different slug.
        self.main("alpha", "git@example.com:owner/alpha.git")
        remote = "/mnt/build/alpha"
        self.host({"ssh": "buildhost", "records": [{"repo": "alpha", "main": remote}]})
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "owner", "alpha")) as read:
            self.assertEqual(common.mine(require_record=True), [("alpha", remote)])
            read.assert_called_once_with(remote)
        # SSH unavailable (host_identity returns None): do not block on transient SSH failure.
        with mock.patch.object(common_local, "host_identity", return_value=None):
            self.assertEqual(common.mine(require_record=True), [("alpha", remote)])
        # Empty placeholder folder at record.main (no .git) is still treated as a remote path.
        empty = self.t + "/empty-alpha"
        os.mkdir(empty)
        self.host({"ssh": "buildhost", "records": [{"repo": "alpha", "main": empty}]})
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "owner", "alpha")):
            self.assertEqual(common.mine(require_record=True), [("alpha", empty)])
        # Group and own_only preserve the remote record paths.
        self.host({"ssh": "buildhost", "foreman": {"groups": [["beta", "alpha"]]},
                   "records": [{"repo": "alpha", "main": remote}, {"repo": "beta", "main": "/mnt/build/beta"}]})
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "owner", "alpha")):
            self.assertEqual(common.mine(require_record=True), [("beta", "/mnt/build/beta"), ("alpha", remote)])
            self.assertEqual(common.mine(own_only=True, require_record=True), [("alpha", remote)])
        # A disagreeing remote rejects an unrelated repo with the same name. Bug caught: the Git host was left out, so
        # another host's owner/alpha passed for this one.
        self.host({"ssh": "buildhost", "records": [{"repo": "alpha", "main": remote}]})
        for other in (("example.com", "other", "alpha"), ("git.example.org", "owner", "alpha")):
            with self.subTest(remote=other), mock.patch.object(common_local, "host_identity", return_value=other):
                self.assertEqual(common.mine(require_record=True), [])
        # Conflicting local checkout at record.main and unregistered repo both fail closed without SSH.
        other = self.main("other-alpha")
        for recs in ([{"repo": "alpha", "main": other}], [{"repo": "other", "main": remote}]):
            with self.subTest(records=recs):
                self.host({"ssh": "buildhost", "records": recs})
                with mock.patch.object(common_local, "host_identity") as read:
                    self.assertEqual(common.mine(require_record=True), [])
                    read.assert_not_called()
        # Local-only remote URL (no git identity) matches by repo_name without SSH.
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "remote", "set-url", "origin", "/srv/git/alpha.git"], check=True)
        self.host({"ssh": "buildhost", "records": [{"repo": "alpha", "main": remote}]})
        with mock.patch.object(common_local, "host_identity") as read:
            self.assertEqual(common.mine(require_record=True), [("alpha", remote)])
            read.assert_not_called()
        # Bug caught: a project whose name is not its repository's had no Foreman and no ledger here. Its saved
        # identity names the repository's owner too, so it goes before another record that has the repository's name.
        subprocess.run(["git", "-C", common.CONVEYOR_MAIN, "remote", "set-url", "origin", "git@example.com:owner/alpha.git"], check=True)
        os.makedirs(common.CONVEYOR_MAIN + "/.conveyor")
        with open(common.CONVEYOR_MAIN + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        os.environ["XDG_DATA_HOME"] = self.t + "/data"
        self.host({"ssh": "buildhost", "records": [{"repo": "alpha", "main": "/mnt/build/fork"}, {"repo": "web", "main": remote}]})
        common_local._remember_identity("buildhost", "web", remote, ("example.com", "owner", "alpha"))
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "owner", "alpha")):
            self.assertEqual(common.mine(require_record=True), [("web", remote)])
        self.assertEqual(common.ledger("web", remote), common.CONVEYOR_MAIN)
        # Missing records key still fails closed under require_record=True.
        self.host({"ssh": "buildhost"})
        self.assertEqual(common.mine(require_record=True), [])


class Marked(Base):
    def test_marked(self):
        # Bug caught: a missing or empty session file (the role off) failing, or the mark read with its time.
        self.assertEqual(common.marked(), "", "no session file: no mark")
        os.makedirs(common.FD)
        with open(common.MARK, "w", encoding="utf-8") as f:
            f.write("sess-1 2026-11-25T11:00:00Z\n")
        self.assertEqual(common.marked(), "sess-1")
        with open(common.MARK, "w", encoding="utf-8") as f:
            f.write("")
        self.assertEqual(common.marked(), "", "an empty session file (the role off): no mark")


class Holder(Base):
    def setUp(self):
        super().setUp()
        os.environ.update(XDG_STATE_HOME=self.t, CLAUDE_CONFIG_DIR=self.t)

    def test_simultaneous(self):
        """Two terminals observing no holder cannot both win. A reused PID cannot revive the winner."""
        ctx = multiprocessing.get_context("fork")
        ready = ctx.Barrier(2, timeout=10)
        release = ctx.Event()
        reader, writer = ctx.Pipe(False)

        def compete(cli):
            ready.wait()
            try:
                with common_claim.terminal_claim(cli, "") as sid:
                    writer.send(sid)
                    release.wait(10)
            except RuntimeError:
                writer.send("")

        # Separate processes exercise the OS lock and its release on exit.
        workers = [ctx.Process(target=compete, args=(cli,)) for cli in ("codex", "opencode")]
        for worker in workers:
            worker.start()
        writer.close()
        try:
            results = [reader.recv(), reader.recv()]
            sid = common.marked()
            self.assertRegex(sid, r"^fm-(codex|opencode)-[0-9a-f]{32}$")
            self.assertCountEqual(results, [sid, ""])
            self.assertTrue(common.foreman(sid))
        finally:
            reader.close()
            release.set()
            for worker in workers:
                worker.join()
        self.assertEqual([w.exitcode for w in workers], [0, 0])
        os.mkdir(self.t + "/sessions")
        with open(f"{self.t}/sessions/{os.getpid()}.json", "w", encoding="utf-8") as f:
            json.dump({"sessionId": sid, "pid": os.getpid()}, f)
        self.assertFalse(common.foreman(sid))
        with mock.patch.object(common, "ask", return_value=(0, "")) as ask:
            self.assertEqual(note.put(sid, "card", "", "text", common.mine()), 1)
            ask.assert_not_called()
        self.assertEqual(os.stat(f"{common.FD}/{sid}.lock").st_size, 0)
        self.assertEqual(common.locked(start.auto_, "next"), (0, ""))
        self.assertEqual(common.marked(), "next")
        self.assertFalse(os.path.exists(f"{common.FD}/{sid}.lock"))

    def test_child_cannot_keep_role(self):
        """A child still running after its terminal exits must not keep the holder lock alive."""
        ctx = multiprocessing.get_context("fork")
        started = ctx.Event()
        release = ctx.Event()

        def wait():
            started.set()
            release.wait(10)

        # Only a fork without an exec exposes an inherited open lock descriptor.
        child = ctx.Process(target=wait)
        try:
            with common_claim.terminal_claim("codex", "") as sid:
                child.start()
                self.assertTrue(started.wait(10))
            self.assertTrue(child.is_alive())
            self.assertFalse(common.holds(sid))
            with common_claim.terminal_claim("codex", sid) as new:
                self.assertNotEqual(new, sid)
                self.assertTrue(common.holds(new))
        finally:
            release.set()
            child.join()

    def test_picker(self):
        """An explicit launch cannot bypass the question or apply its answer to a third holder."""
        os.environ.update(CONVEYOR_FOREMAN="1", CONVEYOR_PIN="1")
        with common_claim.terminal_claim("antigravity", "") as sid:
            with mock.patch.multiple(run, SID="new", VALS=[{"source": "startup"}]), mock.patch.object(run, "say") as say:
                self.assertEqual(start.start(), 0)
            question = say.call_args.args[0]["hookSpecificOutput"]["additionalContext"]
            self.assertIn("Leave it", question)
            self.assertIn(f"claim new {sid}`", question)
            self.assertTrue(common.foreman(sid))
            self.assertEqual(common.locked(start.auto_, "ordinary"), (0, sid))
            self.assertEqual(common_claim.claim("third", sid), 0)
            self.assertFalse(common.foreman(sid))
            self.assertTrue(os.path.exists(f"{common.FD}/{sid}.lock"))
            self.assertIn(sid, common._read(common.FD + "/former").splitlines())
            self.assertFalse(os.path.exists(common_claim.markfile(sid)))
            with mock.patch.object(common, "init"), mock.patch.object(run, "out"), mock.patch.object(run, "MAIN"), \
                    mock.patch.multiple(main.common_filing, SF="", TID=""):
                self.assertEqual(main.main(["claim", "new", sid]), 1)
            self.assertEqual(common.marked(), "third")
        self.assertFalse(os.path.exists(f"{common.FD}/{sid}.lock"))

    def test_off_session(self):
        """Off must pass the caller's ID, protect a successor even after notice and allow a new session to stop it."""
        self.assertEqual(common_claim.claim("old"), 0)
        self.assertEqual(common_claim.claim("dead"), 0)
        self.assertEqual(common_claim.told("old"), 0)
        with mock.patch.object(common, "init"), mock.patch.object(run, "out") as out, mock.patch.object(run, "MAIN"), \
                mock.patch.multiple(main.common_filing, SF="", TID=""), mock.patch("sys.stderr", io.StringIO()) as err:
            for args in (["bad/id"], ["new", "extra"]):
                self.assertEqual(main.main(["off", *args]), 2)
            self.assertIn("usage: foreman.sh off", err.getvalue())
            self.assertEqual(main.main(["off", "old"]), 1)
            self.assertEqual(common.marked(), "dead")
            self.assertEqual(main.main(["off", "new"]), 0)
            self.assertEqual(common.marked(), "")
            self.assertEqual(main.main(["off", "new"]), 0)
            self.assertIn("Foreman mode is off", out.call_args.args[0])

    def _pack(self, root, data=None):
        os.makedirs(root + "/.conveyor", exist_ok=True)
        with open(root + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            json.dump({} if data is None else data, f)

    def _lib_fd(self, path_prefix=None):
        lib = os.path.join(common.CODE, "foreman", "lib.sh")
        env = {k: v for k, v in os.environ.items() if k != "CONVEYOR_FOREMAN_DIR"}
        if path_prefix:
            env["PATH"] = path_prefix + ":" + env.get("PATH", "")
        r = subprocess.run(["bash", "-c", '. "$1" && printf %s "$FD"', "_", lib],
                           capture_output=True, text=True, timeout=60, check=False, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def _ssh_stub(self, name, body):
        bin_dir = self.t + "/" + name
        os.mkdir(bin_dir)
        with open(bin_dir + "/ssh", "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\n" + body)
        os.chmod(bin_dir + "/ssh", 0o755)
        return bin_dir

    def test_init_remote_ssh_group_shared_fd(self):
        # Bug caught (#3777): in remote-SSH groups, launching from a non-first member fell back to CONVEYOR_MAIN in
        # both common.init() and lib.sh instead of resolving the first member's local checkout, splitting state/foreman.
        ws = self.t + "/ws"
        alpha = self.main("ws/alpha", "git@example.com:org/alpha.git")
        beta = self.main("ws/beta", "git@example.com:org/beta.git")
        empty = self.t + "/empty-alpha"
        os.mkdir(empty)
        self._pack(alpha)
        self._pack(beta)
        cfg = self.t + "/cfg"
        os.makedirs(cfg + "/conveyor", exist_ok=True)
        os.environ.update(XDG_CONFIG_HOME=cfg, XDG_DATA_HOME=self.t + "/data", CONVEYOR_MAIN=beta)
        host_path = cfg + "/conveyor/host.json"

        def write_host(data):
            with open(host_path, "w", encoding="utf-8") as f:
                json.dump(data, f)

        want_alpha = alpha + "/conveyor/state/foreman"
        write_host({"ssh": "buildhost", "foreman": {"groups": [["alpha", "beta"]]},
                    "records": [{"repo": "alpha", "main": empty}, {"repo": "beta", "main": "/mnt/build/beta"}]})
        with mock.patch.object(common, "askrun", side_effect=AssertionError("init must not run SSH")):
            common.init()
        self.assertEqual(common.FD, want_alpha, "common.init() ignores empty placeholder dir and finds sibling")
        self.assertEqual(self._lib_fd(), want_alpha, "lib.sh resolves the same shared FD as common.init()")

        # Separate parent folder resolved via foreman registry and via records[].ledger.
        away = self.main("elsewhere/alpha", "https://example.com/org/alpha.git")
        self._pack(away)
        shutil.rmtree(ws + "/alpha")
        os.makedirs(self.t + "/data/conveyor", exist_ok=True)
        away_fd = away + "/conveyor/state/foreman"
        os.makedirs(away_fd, exist_ok=True)
        with open(self.t + "/data/conveyor/foremen", "w", encoding="utf-8") as f:
            f.write(away_fd + "\n")
        common.init()
        self.assertEqual(common.FD, away_fd, "registry candidate resolves non-sibling first member")
        self.assertEqual(self._lib_fd(), away_fd, "lib.sh matches registry resolution")
        os.unlink(self.t + "/data/conveyor/foremen")
        os.makedirs(away + "/.claude/metrics", exist_ok=True)
        write_host({"ssh": "buildhost", "foreman": {"groups": [["alpha", "beta"]]},
                    "records": [{"repo": "alpha", "main": "/mnt/build/alpha",
                                 "ledger": away + "/.claude/metrics/decisions.jsonl"},
                                {"repo": "beta", "main": "/mnt/build/beta"}]})
        common.init()
        self.assertEqual(common.FD, away_fd, "nested ledger path resolves first member")
        self.assertEqual(self._lib_fd(), away_fd, "lib.sh matches ledger resolution")

    def test_init_remote_ssh_group_disambiguates_fork_sibling(self):
        # Bug caught (#3777 E1/E3): when a fork clone sits next to the first group member, returning None split beta
        # into its own state/foreman, and calling host_identity() on every init()/lib.sh call flipped FD back to beta
        # whenever the build host was unreachable. Resolving once and caching in remote-identities.json keeps beta
        # on alpha's FD with no SSH calls even when the host is offline.
        alpha = self.main("ws/alpha", "https://example.com/org/alpha.git")
        clash = self.main("ws/alpha-other", "https://example.com/other/alpha.git")
        beta = self.main("ws/beta", "git@example.com:org/beta.git")
        for root in (alpha, clash, beta):
            self._pack(root)
        cfg = self.t + "/cfg"
        data = self.t + "/data"
        os.makedirs(cfg + "/conveyor", exist_ok=True)
        os.environ.update(XDG_CONFIG_HOME=cfg, XDG_DATA_HOME=data, CONVEYOR_MAIN=beta)
        common.HOSTF = cfg + "/conveyor/host.json"
        self.host({"ssh": "buildhost", "foreman": {"groups": [["alpha", "beta"]]},
                   "records": [{"repo": "alpha", "main": "/mnt/build/alpha"}, {"repo": "beta", "main": "/mnt/build/beta"}]})
        want_alpha = alpha + "/conveyor/state/foreman"
        cache_path = data + "/conveyor/remote-identities.json"

        # Cold start while offline must not persist None, so recovery resolves alpha once SSH answers.
        with mock.patch.object(common_local, "host_identity", return_value=None):
            common.init()
        self.assertFalse(os.path.exists(cache_path))
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "org", "alpha")) as hs:
            common.init()
        hs.assert_called_once_with("/mnt/build/alpha")
        self.assertEqual(common.FD, want_alpha, "host_identity disambiguates fork sibling so beta shares alpha's FD")
        self.assertTrue(os.path.isfile(cache_path))

        # Once cached, both common.init() and lib.sh keep alpha's FD when SSH is unreachable and never call SSH.
        with mock.patch.object(common_local, "host_identity", side_effect=AssertionError("cached identity must not call SSH")):
            common.init()
        self.assertEqual(common.FD, want_alpha, "offline init() keeps cached alpha FD without calling SSH")
        ssh_mark = self.t + "/ssh-called"
        bin_dir = self._ssh_stub("bin", f": > {ssh_mark!r}\nexit 255\n")
        self.assertEqual(self._lib_fd(bin_dir), want_alpha, "lib.sh keeps cached alpha FD without calling SSH")
        self.assertFalse(os.path.exists(ssh_mark), "lib.sh must not invoke ssh once the slug is cached")

        # Removing the matching clone must not silently flip to the remaining fork clone.
        shutil.rmtree(alpha)
        with mock.patch.object(common_local, "host_identity", side_effect=AssertionError("cached identity must not call SSH")):
            common.init()
        self.assertEqual(common.FD, beta + "/conveyor/state/foreman")

        # A remote slug matching neither local clone is neither accepted nor persisted.
        fresh = self.t + "/data-mismatch"
        os.environ["XDG_DATA_HOME"] = fresh
        alpha = self.main("ws/alpha", "https://example.com/org/alpha.git")
        self._pack(alpha)
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "someone", "alpha")):
            common.init()
        self.assertEqual(common.FD, beta + "/conveyor/state/foreman")
        self.assertFalse(os.path.exists(fresh + "/conveyor/remote-identities.json"))

        # Cold-start lib.sh with no cache file must disambiguate via SSH and match common.init(), caching the slug.
        cold = self.t + "/data-cold-lib"
        os.environ["XDG_DATA_HOME"] = cold
        ssh_bin = self._ssh_stub("bin-cold", "printf '%s\\n' 'https://example.com/org/alpha.git'\n")
        self.assertEqual(self._lib_fd(ssh_bin), want_alpha, "cold-start lib.sh must match common.init()")
        self.assertTrue(os.path.isfile(cold + "/conveyor/remote-identities.json"))

    def test_remote_checkout_cache_locks_before_read(self):
        # Bug caught (#3777 E3): updating remote-identities.json without holding its lock before reading loses a
        # concurrent writer's cached slug entry.
        alpha = self.main("ws/alpha", "https://example.com/org/alpha.git")
        alpha_clash = self.main("ws/alpha-other", "https://example.com/other/alpha.git")
        beta = self.main("ws/beta", "git@example.com:org/beta.git")
        for root in (alpha, alpha_clash, beta):
            self._pack(root)
        data = self.t + "/data"
        cdir = data + "/conveyor"
        os.makedirs(cdir, exist_ok=True)
        os.environ.update(XDG_DATA_HOME=data, CONVEYOR_MAIN=beta)
        common.CONVEYOR_MAIN = beta
        self.host({"ssh": "buildhost", "foreman": {"groups": [["alpha", "beta"]]},
                   "records": [{"repo": "alpha", "main": "/mnt/build/alpha"}, {"repo": "beta", "main": "/mnt/build/beta"}]})
        lock_fd = os.open(cdir + "/" + common_local.CACHE_LOCK, os.O_RDWR | os.O_CREAT, 0o600)
        self.addCleanup(os.close, lock_fd)
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        real_flock = fcntl.flock
        entering = threading.Event()

        def tracked_flock(fd, op):
            if fd != lock_fd:
                entering.set()
            return real_flock(fd, op)

        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "org", "alpha")), \
                mock.patch.object(common_local.fcntl, "flock", side_effect=tracked_flock), \
                ThreadPoolExecutor(max_workers=1) as pool:
            fut = pool.submit(common_local.local_checkout, "alpha", "/mnt/build/alpha")
            self.assertTrue(entering.wait(5), "writer did not attempt to lock remote-identities.lock")
            other_key = common_local._cache_key("buildhost", "gamma", "/mnt/build/gamma")
            with open(cdir + "/" + common_local.CACHE_NAME, "w", encoding="utf-8") as f:
                json.dump({other_key: "example.com/org/gamma"}, f)
            real_flock(lock_fd, fcntl.LOCK_UN)
            got = fut.result(5)
        self.assertEqual(got, alpha)
        with open(cdir + "/" + common_local.CACHE_NAME, encoding="utf-8") as f:
            saved = json.load(f)
        alpha_key = common_local._cache_key("buildhost", "alpha", "/mnt/build/alpha")
        self.assertEqual(saved, {alpha_key: "example.com/org/alpha", other_key: "example.com/org/gamma"})

    def test_files_project_remote_ssh_fallback(self):
        # Bug caught (#3777): files._project() ran git ls-files on remote records[].main without falling back to the
        # local checkout, rejecting every tracked file read in remote-SSH setups.
        alpha = self.main("ws/alpha", "git@example.com:org/alpha.git")
        beta = self.main("ws/beta", "git@example.com:org/beta.git")
        self._pack(alpha)
        self._pack(beta)
        for root, rel in ((alpha, "plan.md"), (beta, "doc.txt")):
            with open(root + "/" + rel, "w", encoding="utf-8") as f:
                f.write("ok\n")
            subprocess.run(["git", "-C", root, "add", rel], check=True)
        os.environ["XDG_DATA_HOME"] = self.t + "/data"
        common.CONVEYOR_MAIN = beta
        self.host({"ssh": "buildhost", "foreman": {"groups": [["alpha", "beta"]]},
                   "records": [{"repo": "alpha", "main": "/mnt/build/alpha"},
                               {"repo": "beta", "main": "/mnt/build/beta"},
                               {"repo": "gamma", "main": "/mnt/build/gamma"}]})
        self.assertEqual(files._project("beta", "doc.txt"), (beta, "doc.txt"))
        self.assertEqual(files._project("beta", "/mnt/build/beta/doc.txt"), (beta, "doc.txt"))
        self.assertEqual(files._project("beta", beta + "/doc.txt"), (beta, "doc.txt"))
        self.assertEqual(files._project("alpha", "plan.md"), (alpha, "plan.md"))
        self.assertEqual(files._project("alpha", "/mnt/build/alpha/plan.md"), (alpha, "plan.md"))
        with self.assertRaises(ValueError):
            files._project("beta", "untracked.txt")
        with self.assertRaises(ValueError):
            files._project("gamma", "missing.txt")
        clash = self.main("ws/alpha-other", "https://example.com/other/alpha.git")
        self._pack(clash)
        with mock.patch.object(common_local, "host_identity", return_value=None), self.assertRaises(ValueError):
            files._project("alpha", "plan.md")
        with mock.patch.object(common_local, "host_identity", return_value=("example.com", "org", "alpha")):
            self.assertEqual(files._project("alpha", "plan.md"), (alpha, "plan.md"))
        with mock.patch.object(common_local, "host_identity", side_effect=AssertionError("cached identity must not call SSH")):
            self.assertEqual(files._project("alpha", "plan.md"), (alpha, "plan.md"))

    def test_group_pin_remote_ssh_and_versions(self):
        # Bug caught (#3777): remote-SSH group claim_() ran local `cd <remote-path>` and `-ef` checks (always failing),
        # and local groups failed when one member used its checkout and another used $VERSIONS/<sha>.
        sha = "a" * 40
        other_sha = "b" * 40
        self.main("alpha", "git@example.com:org/alpha.git")
        self.host({"ssh": "buildhost", "foreman": {"groups": [["alpha", "beta"]]},
                   "records": [{"repo": "alpha", "main": "/mnt/build/alpha"},
                               {"repo": "beta", "main": "/mnt/build/beta"}]})
        real_out = common._out

        def no_remote_local_cd(argv, *a, **kw):
            self.assertNotIn("/mnt/build/", " ".join(argv), "remote-SSH claim_() must not run local cd on remote path")
            return real_out(argv, *a, **kw)

        with mock.patch.object(common_claim, "_engine_commit", return_value=sha), \
                mock.patch.object(common, "_out", side_effect=no_remote_local_cd), \
                mock.patch.object(common, "askrun", return_value=(0, f"{sha}\n{sha}\n")) as ask:
            with common_claim.terminal_claim("codex", "") as sid:
                self.assertTrue(common.holds(sid))
            self.assertEqual(ask.call_args.kwargs["host"], "buildhost")
            self.assertIn("/mnt/build/alpha", ask.call_args.args[0])
            self.assertIn("/mnt/build/beta", ask.call_args.args[0])

        for rc, out, want in ((0, f"{sha}\n{other_sha}\n", "same Conveyor engine"),
                              (1, "", "same Conveyor engine"),
                              (255, "", "could not check group Conveyor engines")):
            with self.subTest(rc=rc, out=out), \
                    mock.patch.object(common_claim, "_engine_commit", return_value=sha), \
                    mock.patch.object(common, "askrun", return_value=(rc, out)), \
                    mock.patch("sys.stderr", new_callable=io.StringIO) as err:
                with self.assertRaises(RuntimeError), common_claim.terminal_claim("codex", sid):
                    self.fail("mismatched or unreachable remote group claimed")
                self.assertIn(want, err.getvalue())

        with mock.patch.object(common_claim, "_engine_commit", return_value=None), \
                mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            with self.assertRaises(RuntimeError), common_claim.terminal_claim("codex", sid):
                self.fail("unknown local commit claimed over SSH")
            self.assertIn("could not determine the local Conveyor engine commit", err.getvalue())

        # Local checkout + $VERSIONS/<sha> at the same commit pass; uninstalled version fails.
        beta = self.main("beta")
        os.environ["XDG_DATA_HOME"] = self.t + "/data"
        ver_eng = f"{self.t}/data/conveyor/versions/{sha}/conveyor/conveyor.sh"
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}, {"repo": "beta", "main": beta}],
                   "foreman": {"groups": [["alpha", "beta"]]}})
        self._pack(common.CONVEYOR_MAIN, {})
        self._pack(beta, {"plugin": {"commit": sha}})
        os.symlink(common.CODE, common.CONVEYOR_MAIN + "/conveyor")
        with mock.patch.object(common_claim, "_engine_commit", return_value=sha), \
                mock.patch("sys.stderr", new_callable=io.StringIO):
            with self.assertRaises(RuntimeError), common_claim.terminal_claim("codex", sid):
                self.fail("uninstalled version claimed")
            os.makedirs(os.path.dirname(ver_eng), exist_ok=True)
            with open(ver_eng, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\n")
            with common_claim.terminal_claim("codex", sid) as sid2:
                self.assertTrue(common.holds(sid2))

    def test_group_pin(self):
        """A mixed group cannot publish a terminal mark. An unrelated pin must not block or lose its holder."""
        beta = self.main("beta")
        other = self.main("other")
        records = [{"repo": os.path.basename(m), "main": m} for m in (common.CONVEYOR_MAIN, beta, other)]
        self.host({"records": records, "foreman": {"groups": [["alpha", "beta"]]}})
        for rec in records:
            os.mkdir(rec["main"] + "/.conveyor")
            with open(rec["main"] + "/.conveyor/project.json", "w", encoding="utf-8") as f:
                json.dump({}, f)
        with mock.patch.multiple(common, FD=other, MARK=other + "/session", CONVEYOR_MAIN=other):
            self.assertEqual(common_claim.claim("separate"), 0)
        os.symlink(common.CODE, common.CONVEYOR_MAIN + "/conveyor")
        with self.assertRaises(RuntimeError), common_claim.terminal_claim("codex", ""):
            self.fail("mixed engines claimed")
        self.assertFalse(os.path.exists(common.MARK))
        os.symlink(common.CODE, beta + "/conveyor")
        with common_claim.terminal_claim("codex", "") as sid:
            self.assertTrue(common.holds(sid))
            self.assertEqual(common._read(common_claim.markfile(sid)), common.FD)
        self.assertEqual(common._read(other + "/session").split()[0], "separate")


class CcPid(Base):
    def test_cc_pid(self):
        # Bug caught: the session's process looked for from this process, not its parent, as lib.sh's $PPID starts.
        os.environ["CLAUDE_CONFIG_DIR"] = self.t + "/claude"
        self.assertIsNone(common.cc_pid(), "no sessions folder: none")
        os.makedirs(self.t + "/claude/sessions")
        with open(f"{self.t}/claude/sessions/{os.getpid()}.json", "w", encoding="utf-8") as f:
            f.write("{}")
        self.assertIsNone(common.cc_pid(), "this process itself is not an ancestor")
        with open(f"{self.t}/claude/sessions/{os.getppid()}.json", "w", encoding="utf-8") as f:
            f.write("{}")
        self.assertEqual(common.cc_pid(), str(os.getppid()))

    def test_cc_pid_one_ps(self):
        # Moved from foreman-title.test.sh (lib.sh cc_pid is gone). Bug caught: one ps for each ancestor, each a read
        # of every process, made a claim or start slow on a busy machine (foreman-size.test.sh ran past its time limit
        # under the test step's strace). The session here is the parent's parent, so the walk passes an ancestor.
        real = shutil.which("ps")
        gp = subprocess.run([real or "ps", "-o", "ppid=", "-p", str(os.getppid())], capture_output=True, text=True, check=False).stdout.strip()
        if not gp.isdigit() or int(gp) <= 1:
            self.skipTest(f"this process's parent has no parent of its own to walk to ({gp!r})")
        os.environ["CLAUDE_CONFIG_DIR"] = self.t + "/claude"
        os.makedirs(self.t + "/claude/sessions")
        with open(f"{self.t}/claude/sessions/{gp}.json", "w", encoding="utf-8") as f:
            f.write("{}")
        # A ps on PATH that counts its calls in calls, then runs the real ps, so the walk is the real one.
        os.makedirs(self.t + "/bin")
        with open(self.t + "/bin/ps", "w", encoding="utf-8") as f:
            f.write(f"#!/bin/sh\necho x >> '{self.t}/calls'\nexec '{real}' \"$@\"\n")
        os.chmod(self.t + "/bin/ps", 0o755)
        os.environ["PATH"] = self.t + "/bin:" + os.environ["PATH"]
        self.assertEqual(common.cc_pid(), gp, f"the session's process, {gp}, the parent of this process's parent")
        with open(self.t + "/calls", encoding="utf-8") as f:
            self.assertEqual(len(f.read().split()), 1, "ps calls for one walk")


class HostSsh(Base):
    def test_host_ssh(self):
        # Bug caught: an ssh value that starts with - (an ssh option) given as the target, or no host file failing.
        self.assertEqual(common.host_ssh(), "", "no host file: no target")
        self.host({"ssh": "user@box.example.com"})
        self.assertEqual(common.host_ssh(), "user@box.example.com")
        self.host({"ssh": "-oProxyCommand=x"})
        self.assertEqual(common.host_ssh(), "", "an option is no host name")


class EngineAt(Base):
    def test_engine_at(self):
        # Bug caught: the main path cut at a space or a quote in the command ask sends.
        m = f"{self.t}/it's a main"
        os.makedirs(m + "/.conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        r = subprocess.run(["bash", "-c", common.engine_at(m) + ' && printf %s "$e"'], capture_output=True, text=True, check=False)
        self.assertEqual((r.returncode, r.stdout), (0, m + "/conveyor/conveyor.sh"))
        os.unlink(m + "/.conveyor/project.json")
        r = subprocess.run(["bash", "-c", common.engine_at(m) + ' && printf %s "$e"'], capture_output=True, text=True, check=False)
        self.assertNotEqual(r.returncode, 0, "a main with no pack names no engine")

    def test_ask_finds_jq_of_homebrew(self):
        # Bug caught: over SSH a Mac's PATH has no Homebrew folder, so jq is not found and no engine starts.
        m = self.t + "/main"
        os.makedirs(m + "/bin")
        os.makedirs(m + "/conveyor")
        with open(m + "/bin/jq", "w", encoding="utf-8") as f:
            f.write(f'#!/bin/sh\nprintf %s "$PATH" > {m}/seen\n')
        os.chmod(m + "/bin/jq", 0o755)
        with open(m + "/conveyor/conveyor.sh", "w", encoding="utf-8") as f:
            f.write('echo "ran $*"\n')
        with mock.patch.dict(os.environ, PATH=f"{m}/bin:/usr/bin:/bin"):
            self.assertEqual(common.ask("alpha", m, "status"), (0, "ran status\n"))
        with open(m + "/seen", encoding="utf-8") as f:
            self.assertEqual(f.read().split(":")[-2:], ["/opt/homebrew/bin", "/usr/local/bin"])


class AskRun(Base):
    def test_askrun(self):
        # Bug caught: the ask's exit code lost, or its stderr mixed into the output when the caller did not ask for it.
        self.assertEqual(common.askrun("echo out; echo err >&2; exit 3"), (3, "out\n"))
        self.assertEqual(common.askrun("echo out; echo err >&2", merge=True), (0, "out\nerr\n"))

    def test_askrun_limit(self):
        # Bug caught: an ask past its limit left running (or its child holding the pipe), so the caller waited on it.
        t = time.monotonic()
        rc, _ = common.askrun("sleep 30 & sleep 30", limit=0.3)
        self.assertEqual(rc, 124)
        self.assertLess(time.monotonic() - t, 10)

    def test_kill_not_permitted(self):
        # Bug caught: macOS's EPERM for a group that has ended left _limited as a traceback, with no exit code.
        send = os.killpg

        def killpg(pgid, sig):
            send(pgid, sig)
            if sig == signal.SIGKILL:
                raise PermissionError(1, "Operation not permitted")

        with mock.patch.object(os, "killpg", side_effect=killpg):
            self.assertEqual(common._limited(["bash", "-c", "trap '' TERM; echo out; sleep 30"], 0.2), (137, "out\n"))

    def test_pipe_held_after_kill(self):
        # Bug caught: a child out of the killed group held stdout and stderr, and the caller waited until it ended.
        # set -m gives the child a process group of its own.
        said, t = [], time.monotonic()
        rc, out = common._limited(["bash", "-c", "trap '' TERM; set -m; sleep 20 & echo $!; echo err >&2; wait"], 0.5, err=said.append)
        took = time.monotonic() - t
        os.kill(int(out), signal.SIGKILL)
        self.assertEqual((rc, said), (137, ["err"]))
        self.assertLess(took, 5.5)


class Ask(Base):
    def test_ask_seam(self):
        # Bug caught: CONVEYOR_FOREMAN_ASK not run in place of the engine, or run without the repo, main and command.
        os.environ["CONVEYOR_FOREMAN_ASK"] = 'echo "$CONVEYOR_REPO|$CONVEYOR_MAIN|$CONVEYOR_CMD"; exit 4'
        self.assertEqual(common.ask("beta", "/b", "foreman", "note", "two words"), (4, "beta|/b|foreman note two words\n"))

    def test_ask_runs_the_engine(self):
        # Bug caught: an argument with spaces or quotes split, or the record's main not given, on the way to the engine.
        m = self.main("beta")
        os.makedirs(m + "/.conveyor")
        os.makedirs(m + "/conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        with open(m + "/conveyor/conveyor.sh", "w", encoding="utf-8") as f:
            f.write('printf "%s|" "$CONVEYOR_MAIN" "$CONVEYOR_RETRYBY" "$@"\n')
        self.assertEqual(common.ask("beta", m, "retry", "it's \"x\"  y"), (0, f"{m}|foreman|retry|it's \"x\"  y|"))
        # A Foreman status that invokes the full export builds both heavy panels on every poll.
        self.assertEqual(common.ask("beta", m, "snapshot", "--fresh"), (0, f"{m}||snapshot|--live|--fresh|"))
        rc, _ = common.ask("beta", self.t + "/missing", "control")
        self.assertNotEqual(rc, 0, "a main that is not there: the ask fails")
        with self.assertRaises(ValueError):
            common.ask("beta", m, "card", "title", "body")

    def test_status_ask_sends_the_filed_issues(self):
        # Issue 3294. Bug caught: `foreman.sh ask <record> foreman status` sent no part of this machine's filed.txt, so
        # the status, run where the record is with no filed.txt, named each issue the Foreman filed as one it did not.
        m = self.main("beta")
        os.makedirs(m + "/.conveyor")
        os.makedirs(m + "/conveyor")
        with open(m + "/.conveyor/project.json", "w", encoding="utf-8") as f:
            f.write("{}")
        with open(m + "/conveyor/conveyor.sh", "w", encoding="utf-8") as f:
            f.write('printf "%s|%s" "${CONVEYOR_FOREMAN_FILED-unset}" "$*"\n')
        os.makedirs(common.FD, exist_ok=True)
        common.filed_put("beta", range(1, 503))  # 502 issues: the newest 500 (3 to 502) go
        common.filed_put("other", [503])  # another record's issue is not beta's
        rc, out = common.ask("beta", m, "foreman", "status")
        # An unqualified status would hide #7 in every other project on beta's host.
        self.assertEqual((rc, out), (0, ",".join(map(str, range(3, 503))) + "|foreman status beta"))
        self.assertEqual(common.ask("beta", m, "foreman", "status", "other"), (0, "unset|foreman status other"))
        self.assertEqual(common.ask("beta", m, "control"), (0, "unset|control"), "only foreman status gets the issues")


class Lock(Base):
    def test_locked(self):
        # Bug caught: the lock not taken when the Foreman's folder is not there yet, or freed with no turn of its own.
        self.assertEqual(common.locked(lambda a: a + 1, 41), 42, "no folder yet: it is made, the lock taken")
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            self.assertEqual(f.read().split()[0], str(os.getpid()), "the free writes this process's turn")

    def test_locked_held(self):
        # Bug caught: a lock held by another (a claim) for the whole wait not waited for, so the note was written
        # while the role moved.
        os.makedirs(common.FD)
        os.environ["CONVEYOR_FOREMAN_LOCK_WAIT"] = "0.3"
        with open(common.FD + "/claim.lock", "a") as other:
            import fcntl
            fcntl.flock(other, fcntl.LOCK_EX)
            ran = []
            self.assertEqual(common.locked(ran.append, 1), 1)
            self.assertEqual(ran, [], "the function ran without the lock")

    def test_lockturn_lockfree(self):
        # Bug caught: a free that leaves the old turn or the lock's file open, or a wait that is not a number taking the lock.
        os.makedirs(common.FD)
        fd = os.open(common.FD + "/claim.lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT)
        self.assertTrue(common.lockturn(fd))
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            first = f.read()
        common.lockfree(fd)
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            self.assertNotEqual(f.read(), first, "the free writes a turn of its own")
        with self.assertRaises(OSError):
            os.close(fd)
        os.environ["CONVEYOR_FOREMAN_LOCK_WAIT"] = "x"
        fd = os.open(common.FD + "/claim.lock", os.O_WRONLY | os.O_APPEND)
        self.addCleanup(os.close, fd)
        self.assertFalse(common.lockturn(fd), "a wait that is not a number takes no lock")

    def test_lockfree_no_turn(self):
        # Bug caught: a free that only writes over a turn already there, so with no claim.turn (bash lockfree's > makes
        # one) a waiter reads no new turn and gives up while the lock changes hands; and the lock's file left open.
        os.makedirs(common.FD)
        fd = os.open(common.FD + "/claim.lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT)
        self.assertFalse(os.path.exists(common.FD + "/claim.turn"))
        common.lockfree(fd)
        with open(common.FD + "/claim.turn", encoding="utf-8") as f:
            self.assertEqual(f.read().split()[0], str(os.getpid()), "the free makes the missing turn with its own")
        with self.assertRaises(OSError):
            os.close(fd)


class PendingPut(Base):
    def test_pending_put(self):
        # Bug caught: a wake named in another form than <UTC time>-<pid>-<x>.wake (which the waiter sorts by), or its text changed.
        self.assertTrue(common.pending_put("Alert: one\nAlert: two\n"))
        ws = os.listdir(common.PENDING)
        self.assertEqual(len(ws), 1)
        self.assertRegex(ws[0], rf"^\d{{8}}T\d{{6}}Z-{os.getpid()}-.+\.wake$")
        with open(f"{common.PENDING}/{ws[0]}", encoding="utf-8") as f:
            self.assertEqual(f.read(), "Alert: one\nAlert: two\n")

    def test_pending_put_unwritable(self):
        # Bug caught: a wake not written reported as put, so the watcher exited as if it had woken the Foreman.
        os.makedirs(common.FD)
        with open(common.PENDING, "w", encoding="utf-8") as f:
            f.write("a file where the folder goes")
        self.assertFalse(common.pending_put("x\n"))


class RecMain(Base):
    def test_recmain(self):
        # Bug caught: a record looked for among this Foreman's own records alone, or a missing host file failing.
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN}, {"repo": "beta", "main": "/b"}]})
        self.assertEqual(common.recmain("beta"), "/b", "a record not of mine is found among all records")
        self.assertIsNone(common.recmain("gamma"))
        os.unlink(common.HOSTF)
        self.assertIsNone(common.recmain("beta"), "no host file: no record")


class Slugs(Base):
    def test_slug_of(self):
        # Bug caught: a local remote (a path, file://) read as a hosted repository, so a record matched another project.
        for u, want in (("git@github.com:Example/Alpha.git", "example/alpha"), ("https://github.com/example/beta/", "example/beta"),
                        ("https://github.com/example/beta.git", "example/beta"), ("/srv/git/alpha", None),
                        ("file:///srv/alpha", None), ("./alpha", None), ("~/alpha", None), ("alpha", None), ("", None),
                        ("https://github.com/ex ample/a", None)):
            self.assertEqual(common.slug_of(u), want, f"slug_of({u!r})")

    def test_record_of(self):
        # Bug caught: a record named for the repository whose main has another owner's repository of that name was taken
        # (another project), and letter case kept a match apart.
        recs = [("alpha", self.main("alpha", "https://github.com/example/alpha")),
                ("beta", self.main("beta", "https://github.com/other/beta")),
                ("gamma", self.t + "/gamma-not-here"), ("empty", "")]
        self.assertEqual(common.record_of("Example/ALPHA", recs), recs[0], "the record whose main has the repository")
        self.assertIsNone(common.record_of("example/beta", recs), "beta's main has other/beta: another project")
        self.assertEqual(common.record_of("example/gamma", recs), recs[2],
                         "a record whose main cannot be read here (no ssh host) is found by its name")
        self.assertIsNone(common.record_of("example/delta", recs), "no record of that repository or name")
        self.assertIsNone(common.record_of("example/alpha", []), "no records")


class Sections(unittest.TestCase):
    def test_sections(self):
        # Bug caught: a `###` subheading ended a section; a heading after a quote in prose, indented four spaces, in a
        # quote block or with no space after `##` was read as one; a second section of the same name was not read.
        text = ("intro\n## Cause\nc1\n### Sub\nc2\nSee \"## Notes\n    ## Design\n> ## Design\n##Design\n  ## Design  \nd1\n"
                "# Title\nt1\n## Design\nd2\n##\nz\n")
        self.assertEqual(common.sections(text),
                         [(None, ["intro"]), ("Cause", ["c1", "### Sub", "c2", "See \"## Notes", "    ## Design", "> ## Design",
                                                        "##Design"]),
                          ("Design", ["d1"]), (None, ["t1"]), ("Design", ["d2"]), (None, ["z", ""])])
        self.assertTrue(common.has_heading(text, "Design"))
        self.assertFalse(common.has_heading(text, "design"), "the title is read in its letter case")
        self.assertFalse(common.has_heading(text, "Notes"), "a heading after a quote in prose is none")
        self.assertEqual(common.sections(""), [(None, [""])], "an empty text has no section")

    def test_unfenced_why_twin(self):
        # Bug caught: the Python twin of lib/issueform.sh UNFENCED_WHY drifted from it, so check-issue and the hook named
        # a body the fence reader refuses in other words than gh_write and conveyor.sh parts.
        r = subprocess.run(["bash", "-c", '. "$1" && printf %s "$UNFENCED_WHY"', "_", f"{common.CODE}/lib/issueform.sh"],
                           capture_output=True, text=True, check=False)
        self.assertEqual((r.returncode, r.stdout), (0, common.UNFENCED_WHY), f"lib/issueform.sh UNFENCED_WHY: {r.stderr}")


if __name__ == "__main__":
    unittest.main()
