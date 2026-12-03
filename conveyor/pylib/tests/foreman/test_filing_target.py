# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_target.py, the records a filing command files in (issue 2684): filing_targets reads only the
shapes filing_cause.filing_shape allows, filing_checkout finds the record of the command's folder, and filing_left
splits the records left held into this filing's and another's. The hook's own runs are in
conveyor/foreman/filing-target.test.sh. Each case runs in a folder of its own and puts back the module's globals and the
environment. Run by conveyor/unit/unit.sh when pylib/foreman/filing_target.py changes:
PYTHONPATH=conveyor python3 -S -m unittest."""
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, filing_target


class Base(unittest.TestCase):
    """Two records, alpha and beta, each a main checkout whose origin is example/<name>, and no ssh host."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        hostf = mock.patch.object(common, "HOSTF", self.t + "/no-host.json")
        hostf.start()
        self.addCleanup(hostf.stop)
        self.recs = []
        for p in ("alpha", "beta"):
            m = f"{self.t}/{p}"
            subprocess.run(["git", "init", "-q", m], check=True)
            subprocess.run(["git", "-C", m, "remote", "add", "origin", f"https://github.com/example/{p}"], check=True)
            self.recs.append((p, m))

    def shot(self, cmd, cwd=None):
        """The record names filing_targets gives for cmd run in cwd (alpha's main), comma-separated, or "?"."""
        raw = json.dumps({"cwd": cwd or self.recs[0][1], "tool_input": {"command": cmd}})
        try:
            return ",".join(r for r, _ in filing_target.filing_targets(raw, self.recs))
        except filing_target.Unknown:
            return "?"


class Targets(Base):
    def test_shapes(self):
        # Bug caught: an odd shape read as another project's (a value taken for an option, a body or a quoted text taken
        # for a command) moved the hold there; any compound command is "?", as its parts are never parsed.
        for want, c in (("alpha", 'gh issue create --title "a b" --body-file x'), ("alpha", "gh issue create"),
                        ("alpha", "gh issue create --title -R --body-file example/beta"),
                        ("beta", "gh issue create -R example/beta --title x"),
                        ("beta", "gh issue create --repo=example/beta --title x"),
                        ("beta", "foreman.sh ask beta testissue t.sh 'x' 'y'"),
                        ("beta", "bash /p/foreman.sh ask beta testissue t.sh 'x' 'y'"),
                        ("?", "gh issue create -R example/beta --title x; gh issue create --repo=example/alpha"),
                        ("?", "gh -Rexample/beta issue 'create' --title x"),
                        ("?", "gh issue create -R example/beta --title x 2>&1"),
                        ("?", "gh issue create --title x --body-file - < body.md"),
                        ("?", "bash conveyor.sh gh-write issue create -R example/beta --title x"),
                        ("?", "curl --netrc https://api.github.com/repos/example/beta/issues -d @x.json"),
                        ("?", 'gh issue create --title x --body="$(cat good.md)"'),
                        ("?", "gh issue create --title x --body y"), ("?", 'gh issue create -R"$repo" --title x'),
                        ("beta", 'gh issue create --re"po"=example/beta --title x'),
                        ("?", "gh issue create -R example/alpha -R example/beta"),
                        ("?", 'gh issue create -R "example/a b"'), ("?", "gh issue create --title x -R"),
                        ("?", "GH_REPO=example/beta gh issue create"), ("?", "env gh issue create -R example/beta"),
                        ("?", "gh issue create -ew"), ("?", 'gh issue "$sub" --title x'),
                        ("?", "(cd ../beta && gh issue create --title x)"),
                        # A here-document, quoted or not, is no plain command: neither is read.
                        ("?", "gh issue create --body-file - <<'BODY'\ncd ../beta; gh issue create -R example/beta\nBODY"),
                        ("?", "gh issue create --body-file - <<BODY\n$(gh issue create -R example/beta)\nBODY"),
                        # A repository no record is for: no record builds its issues, so none is held.
                        ("", "gh issue create -R example/gamma --title x")):
            self.assertEqual(self.shot(c), want, f"filing_targets read the command {c!r}")

    def test_checkout(self):
        # The record of the command's folder: a worktree of a main with no remote is that main's record; a folder that
        # is no checkout, and a checkout with no remote that is no record's main, are not read. Bug caught: a folder in
        # no record's checkout was taken for the first record.
        bare = self.t + "/bare"
        subprocess.run(["git", "init", "-q", bare], check=True)
        subprocess.run(["git", "-C", bare, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q",
                        "--allow-empty", "-m", "t"], check=True)
        subprocess.run(["git", "-C", bare, "worktree", "add", "-q", self.t + "/wt"], check=True)
        recs = self.recs + [("bare", bare)]
        self.assertEqual(filing_target.filing_checkout(self.t + "/wt", recs), ("bare", bare), "a worktree of a record's main")
        with self.assertRaisesRegex(filing_target.Unknown, "is no git checkout"):
            filing_target.filing_checkout(self.t, recs)
        with self.assertRaisesRegex(filing_target.Unknown, "has no remote and is no record's main"):
            filing_target.filing_checkout(self.t + "/wt", self.recs)

    def test_left_and_cli(self):
        # Bug caught (#1970): filed asked the Foreman to set back another project's record. Only this filing's records
        # are its own; with a command whose records cannot be read, all are another filing's.
        raw = json.dumps({"cwd": self.recs[0][1], "tool_input": {"command": "gh issue create --title x"}})
        self.assertEqual(filing_target.filing_left(raw, self.recs, ["alpha", "beta"]), ("alpha", "beta"))
        bad = json.dumps({"tool_input": {"command": "gh issue create -R $r"}})
        self.assertEqual(filing_target.filing_left(bad, self.recs, ["alpha", "beta"]), ("", "alpha beta"))
        records = "".join(f"{r}\t{m}\n" for r, m in self.recs)
        for argv, stdin, want in ((["targets", records], raw, (0, f"alpha\t{self.recs[0][1]}\n")),
                                  (["targets", records], bad, (1, "an expansion ($), in: gh issue create -R $r")),
                                  (["targets", records], "{", (1, "the hook input was not read")),
                                  (["left", records, "alpha beta"], raw, (0, "alpha\nbeta\n")),
                                  (["left", records], raw, (2, ""))):
            out = io.StringIO()
            with mock.patch("sys.stdin", io.TextIOWrapper(io.BytesIO(stdin.encode()))), mock.patch("sys.stdout", out), \
                    mock.patch("sys.stderr", io.StringIO()), mock.patch.object(common, "host_file", return_value=common.HOSTF):
                rc = filing_target.main(argv)
            self.assertEqual((rc, out.getvalue()), want, f"filing-target.sh {argv[0]} with {len(argv) - 1} arguments")


if __name__ == "__main__":
    unittest.main()
