# SPDX-License-Identifier: Apache-2.0
"""The clone that a Foreman starts in, through main.launch with real git repositories: a clone made once stayed old, and
a Foreman read its project's old docs, rules and pack there. The real take and the hooks of each CLI are in
conveyor/tests/installbootstrap.test.sh (foremanengine)."""
# unit: conveyor/pylib/foremanclone.py
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from pylib import foremanclone
from pylib.foreman import common, main, run, terminal
from pylib.tests.foreman.common_fixture import install_engine

PIN = "a" * 40
MINE = common.mine  # the real one: setUp gives the clone a record


def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@example.com", "-c", "user.name=t", *args],
                          capture_output=True, text=True, check=True).stdout.strip()


class ForemanClone(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        self.top = Path(tmp.name).resolve()
        self.source, self.clone = self.top / "source", self.top / "alpha"
        subprocess.run(["git", "init", "-q", "-b", "main", str(self.source)], check=True)
        self.commit("old", {"plugin": {"commit": PIN}, "remote": "origin", "defaultBranch": "main"})
        subprocess.run(["git", "clone", "-q", str(self.source), str(self.clone)], check=True)
        self.old = git(self.clone, "rev-parse", "HEAD")
        install_engine(self.top / "data", PIN)
        self.host = self.top / "host.json"
        self.host.write_text(json.dumps({"local": False, "ssh": "buildbox"}), encoding="utf-8")
        env = {"HOME": str(self.top), "XDG_DATA_HOME": str(self.top / "data"), "PATH": os.environ["PATH"],
               "GIT_CONFIG_GLOBAL": os.devnull}
        for p in (mock.patch.dict(os.environ, env, clear=True), mock.patch.object(run, "MAIN", str(self.clone)),
                  mock.patch.object(common, "CONVEYOR_MAIN", str(self.clone)), mock.patch.object(common, "HOSTF", str(self.host)),
                  mock.patch.object(common, "FD", str(self.top / "fd")),
                  mock.patch.object(common, "mine", return_value=[("alpha", str(self.clone))]),
                  mock.patch.object(main.shutil, "which", return_value="/bin/codex")):
            p.start()
            self.addCleanup(p.stop)
        os.chdir(self.clone)

    def commit(self, text, pack=None):
        """A commit in the project's repository. Returns its id."""
        (self.source / "rules.md").write_text(text, encoding="utf-8")
        if pack:
            (self.source / ".conveyor").mkdir(exist_ok=True)
            (self.source / ".conveyor" / "project.json").write_text(json.dumps(pack), encoding="utf-8")
        git(self.source, "add", "-A")
        git(self.source, "commit", "-qm", text)
        return git(self.source, "rev-parse", "HEAD")

    def start(self):
        """(HEAD of the clone when the Foreman started, or None when none did, what the launcher printed)."""
        heads, out = [], io.StringIO()

        def launch(*_args, **_kw):
            heads.append(git(self.clone, "rev-parse", "HEAD"))
            return 0

        with mock.patch.object(terminal, "launch", side_effect=launch), mock.patch("sys.stdout", out), \
                mock.patch("sys.stderr", out):
            rc = main.launch(["--cli", "codex"])
        self.assertEqual(rc, 0 if heads else 1, out.getvalue())
        return (heads or [None])[0], out.getvalue()

    def stays(self, *texts):
        """The Foreman starts in the clone as it was, and one line has the texts."""
        before = git(self.clone, "status", "--porcelain"), git(self.clone, "rev-parse", "HEAD")
        head, out = self.start()
        self.assertEqual((git(self.clone, "status", "--porcelain"), head), before, out)
        lines = [x for x in out.splitlines() if "was not updated" in x]
        self.assertEqual(len(lines), 1, out)
        for text in texts:
            self.assertIn(text, lines[0])

    def test_clean_clone_starts_at_the_newest_main(self):
        # Bug: nothing moved the clone after it was made. One in daily use was 1001 commits behind.
        self.commit("two")
        newest = self.commit("three")
        (self.clone / "notes.txt").write_text("a file that git does not track", encoding="utf-8")
        head, out = self.start()
        self.assertEqual(head, newest)
        self.assertNotIn("was not updated", out)
        self.assertEqual(git(self.clone, "status", "--porcelain"), "?? notes.txt")

    def test_changed_file_stays(self):
        self.commit("two")
        self.commit("three")
        (self.clone / "rules.md").write_text("mine", encoding="utf-8")
        self.stays("it has changed files that git tracks", "It is 2 commits behind origin/main")
        self.assertEqual((self.clone / "rules.md").read_text(encoding="utf-8"), "mine")

    def test_other_branch_stays(self):
        self.commit("two")
        git(self.clone, "switch", "-qc", "topic")
        self.stays("it is on the branch topic, not main", "It is 1 commit behind origin/main")
        self.assertEqual(git(self.clone, "rev-parse", "main"), self.old)

    def test_own_commit_stays(self):
        self.commit("two")
        git(self.clone, "commit", "-q", "--allow-empty", "-m", "mine")
        self.stays("it has 1 commit of its own", "It is 1 commit behind origin/main")

    def test_untracked_file_in_the_way_stays(self):
        # git itself refuses this move: its reason shows, and the file is not lost.
        (self.source / "plan.md").write_text("theirs", encoding="utf-8")
        self.commit("two")
        (self.clone / "plan.md").write_text("mine", encoding="utf-8")
        self.stays("git merge failed: ", "plan.md", "It is 1 commit behind origin/main")
        self.assertEqual((self.clone / "plan.md").read_text(encoding="utf-8"), "mine")

    def test_ignored_file_in_the_way_stays(self):
        # Bug: git replaced the ignored local plugin settings with no word when main began to track that path.
        name = ".claude/settings.local.json"
        for repo, text in ((self.source, "theirs"), (self.clone, "mine")):
            (repo / ".claude").mkdir()
            (repo / name).write_text(text, encoding="utf-8")
        self.commit("two")
        with open(self.clone / ".git" / "info" / "exclude", "a", encoding="utf-8") as f:
            f.write(f"/{name}\n")
        self.stays("git merge failed: ", name, "It is 1 commit behind origin/main")
        self.assertEqual((self.clone / name).read_text(encoding="utf-8"), "mine")

    def test_clone_of_no_registered_project_is_not_touched(self):
        # Bug: the clone moved first, and only then the start was refused as no record names its project.
        self.commit("two")
        self.host.write_text(json.dumps({"local": False, "ssh": "buildbox", "records": [
            {"repo": "beta", "main": "/srv/beta"}]}), encoding="utf-8")
        with mock.patch.object(common, "mine", MINE):
            head, out = self.start()
        self.assertIsNone(head)
        self.assertIn(f"check the record for {self.clone}", out)
        self.assertEqual([git(self.clone, "rev-parse", ref) for ref in ("HEAD", "origin/main")], [self.old] * 2)

    def test_no_network_stays(self):
        # The count of an earlier fetch is all that is known, and a clone that git could move is not moved either.
        self.commit("two")
        git(self.clone, "fetch", "-q")
        self.source.rename(self.top / "gone")
        self.stays("git fetch failed: ", "It is 1 commit behind origin/main as of the last fetch that worked")

    def test_slow_fetch_stays(self):
        # A fetch with no answer would keep the Foreman from starting. It is stopped at the limit.
        self.commit("two")
        slow = self.top / "slow-ssh"
        slow.write_text("#!/bin/sh\nexec sleep 60\n", encoding="utf-8")
        slow.chmod(0o755)
        git(self.clone, "remote", "set-url", "origin", "git@git.example.com:acme/alpha.git")
        with mock.patch.dict(os.environ, GIT_SSH_COMMAND=str(slow)), mock.patch.object(foremanclone, "FETCH_LIMIT", 0.3):
            self.stays("git fetch took more than 0.3 s", "It is 0 commits behind origin/main as of the last fetch")

    def test_the_loops_checkout_stays(self):
        # With no remote build host, the loop builds and lands in this checkout.
        self.commit("two")
        self.host.write_text(json.dumps({"records": []}), encoding="utf-8")
        head, out = self.start()
        self.assertEqual(head, self.old)
        self.assertNotIn("was not updated", out)
        self.assertEqual(git(self.clone, "rev-parse", "origin/main"), self.old)

    def test_newer_pin_that_does_not_install_stops_the_start(self):
        # The update can bring a pack that pins another commit. Hooks with no engine do nothing and say nothing.
        pin = "b" * 40
        newest = self.commit("two", {"plugin": {"commit": pin}, "remote": "origin", "defaultBranch": "main"})
        engine = self.top / "conveyor.sh"
        engine.write_text(f'[ "$*" = "install {pin}" ] && echo "fatal: no such commit" >&2; exit 1\n', encoding="utf-8")
        with mock.patch.object(foremanclone, "ENGINE_SH", str(engine)):
            head, out = self.start()
            self.assertIsNone(head)
            self.assertIn(f"codex did not start: conveyor.sh install {pin} failed in {self.clone}: fatal: no such commit", out)
            install_engine(self.top / "data", pin)
            self.assertEqual(self.start()[0], newest)

    def test_take_that_fails_after_the_install_stops_the_start(self):
        # Bug: `take wait` put the engine here and then ended with an error, and the Foreman started all the same.
        pin = "b" * 40
        self.commit("two", {"plugin": {"follow": "main"}, "remote": "origin", "defaultBranch": "main"})
        install_engine(self.top / "data", pin)
        engine = self.top / "conveyor.sh"
        engine.write_text(f'echo \'{{"commit": "{pin}"}}\' > "$CONVEYOR_MAIN/.git/conveyor-engine.json"\n'
                          'echo "a release run is under way" >&2; exit 1\n', encoding="utf-8")
        with mock.patch.object(foremanclone, "ENGINE_SH", str(engine)):
            head, out = self.start()
        self.assertIsNone(head)
        self.assertIn(f"codex did not start: conveyor.sh take wait failed in {self.clone}: a release run is under way", out)

    def test_pack_that_conveyor_refuses_stops_the_start(self):
        # Bug: a second reader of the pack took one with a pin and a follow, which each conveyor.sh command refuses.
        self.commit("two", {"plugin": {"commit": PIN, "follow": "main"}, "remote": "origin", "defaultBranch": "main"})
        (self.clone / ".git" / "conveyor-engine.json").write_text(json.dumps({"commit": PIN}), encoding="utf-8")
        head, out = self.start()
        self.assertIsNone(head)
        self.assertIn("both plugin.commit and plugin.follow are set", out)


if __name__ == "__main__":
    unittest.main()
