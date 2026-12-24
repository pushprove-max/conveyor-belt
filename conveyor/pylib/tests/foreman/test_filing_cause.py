# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_cause.py, the Foreman's filing checks (issue 2684): the allowlist of filing commands
(filing_shape, read through filing_read as the hook reads it), the body file reader (body_read) and its races, the
repository it allows, the command's exit codes, and the one section reader every check reads a body by (a heading in a
fenced block is no section). The hook's own runs are in conveyor/foreman/filing-cause.test.sh. Each case runs in a
folder of its own and puts back the environment and the working folder. Run by conveyor/unit/unit.sh when
pylib/foreman/filing_cause.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing_exceptions.py
# unit: conveyor/pylib/foreman/filing_donewhen.py
# unit: conveyor/pylib/foreman/check_issue.py
# unit: conveyor/lib/issueform.sh
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr
from unittest import mock

from pylib.foreman import (
    check_issue,
    common,
    filing_cause,
    filing_donewhen,
    filing_exceptions,
    filing_target,
)

FORM = "gh issue create --title '<title>' --body-file <path>"
GOOD = """## What happens now
The pane shows no board.
## Cause
The file is never trimmed.
Benefit: the pane shows the board in the live case.
## Done when
- A test shows the board in the pane."""
NC = GOOD.replace("## Cause\nThe file is never trimmed.\n", "")
MAX = filing_cause.BODY_MAX


def hook(cmd, cwd=None):
    """The hook input of a Bash call of cmd, run in cwd when given."""
    return json.dumps({"tool_input": {"command": cmd}, **({"cwd": cwd} if cwd else {})})


class Base(unittest.TestCase):
    """A temp folder TMP (TMPDIR), a repository M (CONVEYOR_MAIN), a folder OUT outside both, and in TMP a folder d with
    the body NC, which OUT/d mirrors with OUTSIDE."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        self.tmp, self.m, self.out = self.t + "/tmp", self.t + "/alpha", self.t + "/out"
        for p in (self.tmp, self.m, self.out, self.out + "/d", self.tmp + "/d"):
            os.mkdir(p)
            os.chmod(p, 0o755)
        self.d = self.tmp + "/d"
        self.write(self.d + "/body.md", NC + "\n")
        self.write(self.out + "/d/body.md", "OUTSIDE\n")
        env = mock.patch.dict(os.environ, TMPDIR=self.tmp, CONVEYOR_MAIN=self.m)
        env.start()
        self.addCleanup(env.stop)
        cwd = os.getcwd()
        self.addCleanup(os.chdir, cwd)

    @staticmethod
    def write(p, text):
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)

    def read(self, cmd, cwd=None):
        """filing_read of cmd, with files.jq taken to find every command a filing (files.test.sh tests files.jq)."""
        with mock.patch.object(filing_cause, "files", return_value=True):
            return filing_cause.filing_read(hook(cmd, cwd))

    def unread(self, p, has):
        """body_read of p raises Unread holding has, and reads no body."""
        with self.assertRaises(filing_cause.Unread, msg=f"body_read({p!r}) read a body") as e:
            filing_cause.body_read(p, self.m)
        self.assertIn(has, str(e.exception), f"body_read({p!r})")

    def race(self, at, before=None, after=None, ino=None):
        """body_read's steps at the path at changed: before and after it enters the folder of at, and ino before it
        reads the inode of at's name in the folder it entered."""
        enter, devino = filing_cause._enter, filing_cause._devino_at
        d, name = at[:at.rindex("/")] + "/", at.rsplit("/", 1)[1]

        def entered(x):
            if x == d and before:
                before()
            enter(x)
            if x == d and after:
                after()

        def inode(n):
            if n == name and ino:
                ino()
            return devino(n)
        return mock.patch.multiple(filing_cause, _enter=entered, _devino_at=inode)

    def out_link(self):
        os.rename(self.d, self.d + ".in")
        os.symlink(self.out + "/d", self.d)

    def in_dir(self):
        os.unlink(self.d)
        os.rename(self.d + ".in", self.d)


class Shapes(Base):
    def test_shapes_refused(self):
        # Bug caught: a shape the reader did not refuse was parsed on, and an issue with no Cause section got through.
        # Each refusal names its construct and the canonical form, and no body is read.
        for c, w in (("cat b.md | gh issue create --body-file -", "a pipe (|)"),
                     ("gh issue create --body-file b.md; echo ok", "a command list (;)"),
                     ("gh issue create --body-file b.md && echo ok", "a command list (&&)"),
                     ("false || gh issue create --body-file b.md", "a command list (||)"),
                     ("gh issue create --body-file b.md\necho ok", "a line break"),
                     ("gh issue create --body-file b.md &", "a background job or a redirection (&)"),
                     ("gh issue create --body-file b.md &>/dev/null", "a background job or a redirection (&)"),
                     ("gh issue create --body-file - <<EOF\nx\nEOF", "a here-document (<<)"),
                     ("gh issue create --body-file - <<< 'x'", "a here-string (<<<)"),
                     ("gh issue create --body-file - < b.md", "a redirection (<)"),
                     ("gh issue create --body-file b.md >/dev/null", "a redirection (>)"),
                     ("gh issue create --body-file b.md >| out", "a redirection (>|)"),
                     ("gh issue create --body-file b.md 0>&1", "a redirection (>)"),
                     ("gh issue create --body-file <(cat b.md)", "a process substitution (<(...))"),
                     ("gh issue create --body-file b.md --title >(cat)", "a process substitution (>(...))"),
                     ('gh issue create --title "$(date)" --body-file b.md', "a command substitution ($(...))"),
                     ("gh issue create --title $(date) --body-file b.md", "a command substitution ($(...))"),
                     ("gh issue create --title `date` --body-file b.md", "a command substitution (`...`)"),
                     ('gh issue create --title "`date`" --body-file b.md', "a command substitution (`...`)"),
                     ('gh issue create --title "$t" --body-file b.md', "an expansion ($)"),
                     ("gh issue create --body-file $f", "an expansion ($)"),
                     ("gh issue create --title $'a\\nb' --body-file b.md", "a $'...' quote"),
                     ('gh issue create --title "a\\"b" --body-file b.md', "a backslash (\\)"),
                     ("gh issue create --title a\\ b --body-file b.md", "a backslash (\\)"),
                     ("(gh issue create --body-file b.md)", "a subshell or a group (()"),
                     ("{ gh issue create --body-file b.md; }", "a brace ({)"),
                     ("gh issue create --body-file b.md # note", "a comment (#)"),
                     ("gh issue create --body-file *.md", "a glob (*)"),
                     ("gh issue create --body-file ~/b.md", "a tilde (~)"),
                     ("gh issue create --title 'open --body-file b.md", "a quote left open (')"),
                     ("GH_REPO=o/n gh issue create --body-file b.md", "neither gh issue create nor foreman.sh ask"),
                     ("env gh issue create --body-file b.md", "neither gh issue create nor foreman.sh ask"),
                     ("gh api repos/o/n/issues -F body=@b.md", "not gh issue create (gh api"),
                     ("gh issue new --body-file b.md", "not gh issue create (gh issue new)")):
            f = self.read(c)
            self.assertIsNotNone(f, f"the command was not read as a filing; command: {c!r}")
            self.assertTrue(w in f.refuse and FORM in f.refuse and not f.dw,
                            f"the command was not refused naming {w!r} and the --body-file form; command: {c!r}; refusal:"
                            f" {f.refuse}; body read: {f.dw!r}")

    def test_inline_and_options(self):
        # Bug caught: `--body` text was parsed as Bash quotes, and an option whose value gh takes (`--title -F x.md`)
        # moved the body file the hook read away from the one gh files.
        for c, w in (("gh issue create --title t --body 'It breaks.'", "an inline body (--body)"),
                     ("gh issue create --title t --body='It breaks.'", "an inline body (--body="),
                     ("gh issue create --title t -b 'It breaks.'", "an inline body (-b)"),
                     ("gh issue create --title t -b'It breaks.' --body-file b.md", "an inline body (-bIt breaks.)"),
                     ("gh issue create --title t --body-file a.md --body-file b.md", "a second --body-file"),
                     ("gh issue create --title t --body-file -", "a body read from stdin"),
                     ("gh issue create --title t --body-file ''", "an empty --body-file"),
                     ("gh issue create --title t", "no --body-file"),
                     ("gh issue create --title t --web --body-file b.md", "an option the hook does not read (--web)"),
                     ("gh issue create --title t -Fb.md", "a word that is no option"),
                     ("gh issue create extra --body-file b.md", "a word that is no option"),
                     ("gh issue create --body-file b.md --title", "the option --title with no value"),
                     ("gh issue create -R o/n -R o/m --body-file b.md", "a second --repo"),
                     ("gh issue create -R o --body-file b.md", "a repository that is not owner/name"),
                     ("foreman.sh ask alpha testissue x.test.sh t", "a testissue with 2 words"),
                     ("foreman.sh ask 'al pha' testissue x.test.sh t b", "a project name that is not one plain word")):
            with self.assertRaises(filing_cause.Refused, msg=f"filing_shape did not refuse {c!r}") as e:
                filing_cause.filing_shape(c)
            self.assertIn(w, str(e.exception), f"filing_shape({c!r})")
        sh = filing_cause.filing_shape("gh issue create --title -F --body-file b.md")
        self.assertEqual(sh.file, "b.md", "the value of --title was read as an option")
        sh = filing_cause.filing_shape("gh issue create -l 'docs, Bug' --body-file b.md")
        self.assertTrue(sh.bug, "a label list with Bug in it is a bug label, in any letter case")
        self.assertFalse(filing_cause.filing_shape("gh issue create -l debug --body-file b.md").bug, "debug is no bug")
        # body=False (filing_target): a bare gh issue create is read, as the research lane's filer sends one.
        self.assertEqual(filing_cause.filing_shape("gh issue create", body=False).kind, "gh")
        sh = filing_cause.filing_shape("bash /p/foreman.sh ask beta testissue t.sh 'x' 'the body'")
        self.assertEqual((sh.kind, sh.project, sh.ti, sh.words[-1]), ("testissue", "beta", True, "the body"))


class Root(Base):
    def test_root_is_conveyor_main(self):
        # Bug caught: the hook took the checkout of the command's folder (git rev-parse --show-toplevel), so from a
        # linked worktree it refused a body in the main checkout that check-issue accepts, and outside git it took any
        # folder for the repository. w is another Git checkout, so a hook that trusts the checkout the command runs in,
        # when it has one, reads wt.md and fails here.
        w, o = self.t + "/wt", self.out + "/plain"
        subprocess.run(["git", "init", "-q", w], check=True)
        os.mkdir(o)
        for p in (self.m + "/body.md", w + "/wt.md", o + "/plain.md", self.tmp + "/good.md"):
            self.write(p, GOOD + "\n")
        f = self.read(f"gh issue create --title t --body-file {self.m}/body.md", w)
        self.assertEqual((f.refuse, f.dw), ("", GOOD), f"a body in CONVEYOR_MAIN was not read from the folder {w}")
        with redirect_stderr(io.StringIO()) as err:
            self.assertEqual(check_issue.main([self.m + "/body.md"]), 0, f"check-issue refused the body the hook reads: {err.getvalue()}")
        f = self.read("gh issue create --title t --body-file wt.md", w)
        self.assertIn("outside the temp folder", f.refuse, f"a body in the checkout {w} the command runs in was read")
        del os.environ["CONVEYOR_MAIN"]
        f = self.read("gh issue create --title t --body-file plain.md", o)
        self.assertTrue("outside the temp folder" in f.refuse and "and the repository" not in f.refuse,
                        f"with no CONVEYOR_MAIN, a body in the folder {o} was read as in a repository: {f.refuse}")
        f = self.read(f"gh issue create --title t --body-file {self.tmp}/good.md", o)
        self.assertEqual((f.refuse, f.dw), ("", GOOD), "with no CONVEYOR_MAIN, a body in the temp folder was not read")

    def test_an_empty_kind_is_refused(self):
        # Bug caught: an empty --kind was taken as feat (kind=${3:-feat}), so the argument error went unseen: GOOD passes
        # as fix or feat, and the run ended 0 where an unknown kind is a usage error, 2.
        self.write(self.m + "/body.md", GOOD + "\n")
        with redirect_stderr(io.StringIO()) as err:
            self.assertEqual(check_issue.main([self.m + "/body.md", "--kind", ""]), 2, "check-issue took --kind '' as a kind")
        self.assertIn('the kind is fix or feat, not ""', err.getvalue())


class Races(Base):
    """body_read checks the file it opened, not the path before it opens it: a link or a size that changes between the
    open and the read is caught. Each case changes the path at one step of body_read (Base.race)."""

    def test_link_out_after_resolve(self):
        # Bug caught (review F2): the path was resolved in the temp folder, then the folder became a link out of it. The
        # file opened (GOOD, in the temp folder) was checked and passed, so the hook approved the command, and gh, which
        # opens the path again, sent the file outside. The path no longer names the file opened when the read ends.
        self.write(self.d + "/body.md", GOOD + "\n")
        at = self.d + "/body.md"
        with self.race(at, after=self.out_link):
            f = self.read(f"gh issue create --title t --body-file {at}", "/")
        self.assertTrue("changed while it was read" in f.refuse and not f.dw and os.path.islink(self.d),
                        f"the hook approved {at}, made a link out after the path was resolved; refusal: {f.refuse}")

    def test_link_out_at_open(self):
        # The file opened is outside (the folder a link at the open), and the path is a folder in the temp folder when
        # resolved.
        self.out_link()
        with self.race(self.d + "/body.md", before=self.in_dir):
            self.unread(self.d + "/body.md", "changed while it was read")

    def test_link_out_again_at_inode(self):
        # Bug caught (the review's proof): the folder is a link out at the open, the folder in the temp folder as the
        # path resolves, and a link out again as the inode is read by its resolved path, which then named the outside
        # file opened. The inode is read in the folder resolved, which a link cannot move.
        self.out_link()
        with self.race(self.d + "/body.md", before=self.in_dir, ino=self.out_link):
            self.unread(self.d + "/body.md", "changed while it was read")

    def test_others_folder_moved_out(self):
        # Bug caught (review E1): the folder is a link out at the open, an empty folder another user made as the path
        # resolves, and after its path is read that folder is moved out with the file opened put in it as body.md: the
        # inode matched and the path was in the temp folder. A folder others can write to (777) stands in for another
        # user's. Bug caught (review F1): the same with a folder of mode 775 in the user's own group, which can have
        # other members (staff on macOS).
        self.out_link()
        for mode in (0o777, 0o775):
            with self.subTest(mode=oct(mode)):
                def others(mode=mode):
                    os.unlink(self.d)
                    os.mkdir(self.d)
                    os.chmod(self.d, mode)
                    os.chown(self.d, -1, os.getegid())

                def move_out():
                    os.rename(self.d, self.out + "/e")
                    os.rename(self.out + "/d/body.md", self.out + "/e/body.md")
                with self.race(self.d + "/body.md", before=others, ino=move_out):
                    self.unread(self.d + "/body.md", f"the folder {self.d}, ")
                os.rename(self.out + "/e/body.md", self.out + "/d/body.md")
                os.rmdir(self.out + "/e")
                os.symlink(self.out + "/d", self.d)

    def test_grown_past_limit(self):
        # Bug caught: the size was counted by its own open before the read, so a file that grew after it was read whole.
        # Bug caught too: a read with no bound read the whole grown file and then refused it by its size; the read
        # stops at BODY_MAX + 1 bytes, which the bytes it read show.
        g = self.tmp + "/grow.md"
        self.write(g, "a\n")

        def grow():
            with open(g, "ab") as f:
                f.write(b"y" * 1048576)
        got, read = [], os.read

        def counted(fd, n):
            b = read(fd, n)
            got.append(len(b))
            return b
        with self.race(g, after=grow), mock.patch.object(filing_cause.os, "read", side_effect=counted):
            self.unread(g, "the file is 1048578 bytes, over the limit of 262144 bytes")
        self.assertEqual(sum(got), MAX + 1, "the read of a file that grew to 1048578 bytes did not stop at BODY_MAX + 1")


class Limits(Base):
    def test_claude_scratch_outside_tmpdir(self):
        # Claude writes outside TMPDIR. Trusting the whole temp parent would also admit other users and links out.
        uid = os.geteuid()
        parents = tuple(self.t + p for p in filing_cause.CLAUDE_PARENTS)
        with mock.patch.object(filing_cause, "CLAUDE_PARENTS", parents), mock.patch.dict(os.environ, TMPDIR=self.out):
            for parent in (self.t + "/private/tmp", self.tmp):
                folder = f"{parent}/claude-{uid}"
                os.makedirs(folder + "/session", mode=0o700)
                os.chmod(folder, 0o700)
                body = folder + "/session/body.md"
                self.write(body, GOOD)
                f = self.read(f"gh issue create --title t --body-file {body}")
                self.assertEqual((f.refuse, f.dw), ("", GOOD), body)
            os.chmod(folder, 0o775)
            self.unread(body, f"the folder {folder}, ")
            os.chmod(folder, 0o700)
            os.environ["TMPDIR"] = parent
            other = f"{parent}/claude-{uid + 1}"
            os.mkdir(other)
            self.write(other + "/body.md", GOOD)
            self.unread(other + "/body.md", "your Claude scratch folder")
            with mock.patch.object(os, "geteuid", return_value=uid + 1):
                self.unread(other + "/body.md", f"the folder {other}, ")
            os.symlink(self.d + "/body.md", folder + "/link.md")
            self.unread(folder + "/link.md", "your Claude scratch folder")

    def test_sizes(self):
        # A file of exactly BODY_MAX bytes is read whole, an empty one as empty, one byte over is refused by its size.
        self.write(self.tmp + "/max.md", "x" * MAX)
        self.write(self.tmp + "/empty.md", "")
        self.write(self.tmp + "/over.md", "x" * (MAX + 1))
        self.assertEqual(len(filing_cause.body_read(self.tmp + "/max.md", self.m)), MAX, "a file at the limit")
        self.assertEqual(filing_cause.body_read(self.tmp + "/empty.md", self.m), "", "an empty file")
        self.unread(self.tmp + "/over.md", "the file is 262145 bytes, over the limit of 262144 bytes")
        # CRLF line ends are read as LF, the last line breaks and NULs taken out, as bash read the file.
        self.write(self.tmp + "/crlf.md", "a\r\nb\0c\r\n\n")
        self.assertEqual(filing_cause.body_read(self.tmp + "/crlf.md", self.m), "a\nbc\r")

    def test_folder_modes(self):
        # Only the folders below the temp folder must be the user's alone: a temp folder all users write to, as /tmp is
        # (1777), still gives a body file; a folder in it others can write to does not, nor one its group can write to
        # when that is the user's own group. Bug caught (review F1): a folder of mode 775 of the user's group was read.
        self.write(self.tmp + "/max.md", GOOD)
        os.chmod(self.tmp, 0o1777)
        try:
            self.assertEqual(filing_cause.body_read(self.tmp + "/max.md", self.m), GOOD, "a temp folder of mode 1777")
        finally:
            os.chmod(self.tmp, 0o755)
        for name, mode in (("o", 0o757), ("g", 0o775)):
            os.mkdir(f"{self.tmp}/{name}")
            os.chmod(f"{self.tmp}/{name}", mode)
            os.chown(f"{self.tmp}/{name}", -1, os.getegid())
            self.write(f"{self.tmp}/{name}/max.md", GOOD)
            self.unread(f"{self.tmp}/{name}/max.md", f"the folder {self.tmp}/{name}, ")

    def test_paths(self):
        # A path with no folder is read in the folder this runs in; a folder is no file; a missing file, a link out of
        # the temp folder and the repository, and a path that only starts with the repository's name are refused; a
        # path that is a link (two here) to a file in the temp folder is followed and read, not refused as changed.
        self.write(self.tmp + "/max.md", GOOD)
        os.chdir(self.tmp)
        self.assertEqual(filing_cause.body_read("max.md", self.m), GOOD, "a body path with no folder")
        self.unread(self.d + "/", "not a regular file")
        self.unread(self.tmp + "/none.md", "none.md: no such file")
        os.symlink(self.out + "/d/body.md", self.tmp + "/link.md")
        self.unread(self.tmp + "/link.md", f"resolves to {self.out}/d/body.md, which is outside the temp folder {self.tmp} and the repository {self.m}")
        os.mkdir(self.m + "2")
        self.write(self.m + "2/body.md", GOOD)
        self.unread(self.m + "2/body.md", "outside the temp folder")
        os.symlink("d/body.md", self.tmp + "/in1.md")
        os.symlink(self.tmp + "/in1.md", self.tmp + "/in2.md")
        self.assertEqual(filing_cause.body_read(self.tmp + "/in2.md", self.m), NC, "a link to a link in the temp folder")


class Command(Base):
    def run_main(self, raw):
        stdin, out = io.TextIOWrapper(io.BytesIO(raw.encode())), io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        with mock.patch("sys.stdin", stdin), mock.patch("sys.stdout", out):
            rc = filing_cause.main([])
            out.flush()
        return rc, out.buffer.getvalue().decode()

    def test_exit_codes(self):
        # foreman.sh filing reads the exit: 3 for a command that files no issue (it goes on), 0 with the refusal or
        # nothing. Bug caught: a command that files no issue printed nothing and ended 0, as a filing that passes.
        self.assertEqual(self.run_main(hook("ls -la")), (3, ""), "ls files no issue")
        self.assertEqual(self.run_main("not json"), (3, ""), "a hook input that does not read files no issue")
        self.write(self.tmp + "/good.md", GOOD)
        self.assertEqual(self.run_main(hook(f"gh issue create --title t --body-file {self.tmp}/good.md")), (0, ""))
        self.write(self.tmp + "/nc.md", NC)
        self.assertEqual(self.run_main(hook(f"gh issue create --title t --body-file {self.tmp}/nc.md")),
                         (0, filing_cause.NO_CAUSE + "\n"), "a fix issue with no Cause section")

    def test_plan_line_refused(self):
        # Bug caught: a body with a `Plan:` line, the line only `ask <project> planissues` writes once each item of the
        # plan is in a body, was filed with gh issue create, so a plan's issues went out with no check that its items
        # are all filed. A body with no such line (a `Plan:` mid-line, or in a fenced block) is filed as before.
        cases = [("Plan: plan.md 0123456789ab\n", True), ("  Plan: plan.md 0123456789ab\n", True), ("Plan:\n", True),
                 ("Plan: a.md 0123456789ab\nPlan: b.md ba9876543210\n", True),
                 ("The `Plan:` line is written by planissues.\n", False), ("plan: x\n", False),
                 ("```\nPlan: plan.md 0123456789ab\n```\n", False), ("", False)]
        for i, (extra, refused) in enumerate(cases):
            self.write(f"{self.tmp}/p{i}.md", GOOD + "\n" + extra)
            for cmd in (f"gh issue create --title t --body-file {self.tmp}/p{i}.md",
                        f"gh issue create --title t -F {self.tmp}/p{i}.md"):
                rc, out = self.run_main(hook(cmd))
                self.assertEqual((rc, out), (0, filing_cause.PLAN_LINE + "\n" if refused else ""), f"{cmd}: {extra!r}")
        self.assertIn("ask <project> planissues", filing_cause.PLAN_LINE, "the refusal names the command to use")

    def test_search_for_testissue_is_no_filing(self):
        # Bug caught: a search whose pattern names `conveyor.sh testissue` was read as a testissue filing and refused
        # with the Cause text, so the Foreman could not search its guide. A real testissue ask is still a filing.
        self.assertIsNone(filing_cause.filing_read(hook("rg -n 'conveyor.sh testissue' docs/foreman.md")))
        f = filing_cause.filing_read(hook("bash foreman.sh ask alpha testissue t.test.sh 'Title' 'body'"))
        self.assertTrue(f is not None and f.ti, "the testissue ask")

    def test_non_gh_refusal_names_part_and_reason(self):
        # Bug caught (#3981): filing_read returned the generic FS_REFUSAL blaming `;` or `$(...)` for commands with no
        # plain filing, hiding which curl part triggered files.jq and why.
        k2 = "curl -s -m 20 -X POST \"$(cat $D/sink.url)\" -d '{\"t\":1}'"
        for cmd in (k2, f"echo setup; {k2}"):
            f = filing_cause.filing_read(hook(cmd))
            self.assertIsNotNone(f, cmd)
            self.assertTrue(k2 in f.refuse and "address is computed" in f.refuse and "command list (;)" not in f.refuse,
                            f"unexpected refusal for {cmd!r}: {f.refuse}")
        bt = "curl -s -m 20 -X POST \"`cat $D/sink.url`\" -d '{\"t\":1}'"
        f = filing_cause.filing_read(hook(bt))
        self.assertTrue(f is not None and f'"{bt}"' in f.refuse and "address is computed" in f.refuse, f"refusal: {f and f.refuse}")
        f = filing_cause.filing_read(hook("curl -sS -K - https://api.resend.com/webhooks"))
        self.assertTrue(f is not None and "(-K -)" in f.refuse and "https://api.resend.com/webhooks" in f.refuse,
                        f"refusal: {f and f.refuse}")
        f = filing_cause.filing_read(hook('curl -s -H "Authorization: token $K" -d \'{"t":1}\' https://api.github.com/repos/o/n/issues'))
        self.assertTrue(f is not None and "GitHub issues" in f.refuse and "address is computed" not in f.refuse,
                        f"refusal: {f and f.refuse}")
        f = filing_cause.filing_read(hook("echo hi; gh issue create --title x --body-file b.md"))
        self.assertTrue(f is not None and "has a command list (;)" in f.refuse, f"refusal: {f and f.refuse}")


class FencedDoneWhen(Base):
    def test_fenced_done_when_is_no_section(self):
        # D2: an issue body with a fenced code block that holds a `## Done when` line is read the same way by every
        # check: the heading in the fence is not a section. Bug caught: a check that read the body with its fences in
        # took the fenced section for the issue's own (the exceptions check refused a fenced flat docs line, the Done-when
        # check passed a fenced bullet), so the hook, check-issue and gh_write disagreed on one body.
        # Each check is also asserted to read the body by common.sections (a spy on it): a check with a section reader
        # of its own fails there, even where its result agrees on this body. filing_target reads the command alone, so
        # it reads no section and its record is the same whatever the body holds.
        body = ("## Cause\nThe cached row stays stale.\n## Design\nKept in notes.json under rows.\nBenefit: the row shows.\n"
                "```\n## Done when\n- docs/x.md says no tests run\n```")
        seen, real = [], common.sections

        def spy(t, heads=False):
            seen.append(t)
            return real(t, heads)

        def by_sections(name, text, call):
            """call()'s result, asserting that it read text by common.sections."""
            seen.clear()
            with mock.patch.object(common, "sections", spy):
                got = call()
            self.assertIn(text, seen, f"{name} did not read the body by common.sections")
            return got

        text = common.unfenced(body)
        self.assertNotIn("Done when", [n for n, _ in common.sections(text)], "common.sections")
        self.assertIsNone(by_sections("the exceptions check", text, lambda: filing_exceptions.issue_no_exceptions(text)),
                          "the exceptions check read the fenced line")
        why = by_sections("the Done-when check", text, lambda: filing_donewhen.issue_no_donewhen(body))
        self.assertEqual(why, filing_donewhen.ISSUEFORM_WHY, "the Done-when check passed a fenced section")
        self.assertEqual(by_sections("check-issue", text, lambda: check_issue.check(body, "fix")),
                         [why.removeprefix("Not run: ")], "check-issue")
        self.write(self.tmp + "/b.md", body)
        cmd = f"gh issue create --repo example/alpha --title t --label bug --body-file {self.tmp}/b.md"
        self.assertEqual(by_sections("the hook", text, lambda: filing_cause.verdict(self.read(cmd))), why, "the hook")
        seen.clear()
        with mock.patch.object(common, "sections", spy):
            got = filing_target.filing_targets(hook(cmd), [("alpha", self.m)])
        self.assertEqual((got, seen), ([("alpha", self.m)], []), "filing_target read the body, or not the command's record")
        # The same section out of its fence is read by each check: the test would see a reader that skips the section.
        plain = body.replace("```\n", "").removesuffix("\n```")
        text = common.unfenced(plain)
        self.assertIn("Done when", [n for n, _ in common.sections(text)])
        self.assertTrue(filing_exceptions.issue_no_exceptions(text), "the unfenced flat docs line is refused")
        self.assertIsNone(by_sections("the Done-when check", text, lambda: filing_donewhen.issue_no_donewhen(plain)),
                          "the unfenced section passes issueform")

    def test_indented_done_when_is_no_section(self):
        # Bug caught: the exceptions check read an indented `## Done when` example under `## Notes` as the issue's
        # Done-when section and refused its flat docs line, though issueform reads only the heading at the line start.
        body = ("## Notes\n- Example:\n ## Done when\n - docs/x.md says no tests run\n"
                "## Done when\n- A test shows the row.\n")
        self.assertIsNone(filing_exceptions.issue_no_exceptions(common.unfenced(body)))

    def test_two_done_when_headings_named_by_line(self):
        # Bug caught: the hook's Done-when check (issue_no_donewhen) gave issueform's generic "add the section" text for
        # a body with two Done-when headings, dropping the ISSUEFORM_TWICE text that names their lines, which
        # check-issue gives for the same body: the Foreman was told to add a section the body already has.
        body = ("## Cause\nThe cached row stays stale.\nBenefit: the row shows.\n## Done when\n- The row shows.\n"
                "## Done when\n- The list shows.\n")
        self.write(self.tmp + "/b.md", body)
        cmd = f"gh issue create --repo example/alpha --title t --label bug --body-file {self.tmp}/b.md"
        why = filing_cause.verdict(self.read(cmd))
        self.assertEqual(why, filing_donewhen.ISSUEFORM_TWICE.replace("<lines>", "4, 6"), f"the hook's refusal of {body!r}")

    def test_fenced_line_in_one_section(self):
        # Bug caught: a fenced `## Example` after the section's last bullet, then `### Notes` and a bullet, was refused,
        # as with the fences out the section ran past `### Notes` to `- y`, though DONEWHEN reads `- x` alone, the
        # section's one item. Bug caught too: with one Done-when heading, a fenced `## Example` before the bullet was
        # refused with ISSUEFORM_WHY, which names no line and says to add the section the body has: it names line 3.
        # Bug caught too (review E4): with a fenced Done-when section before the real one, the reading up to `### Notes`
        # found `- x` in both, so the hook passed a body whose items DONEWHEN reads from the fenced section.
        # The first two bodies go through the filing hook itself, the caller a filing meets.
        head = "## Cause\nThe cached row stays stale.\nBenefit: the row shows.\n"
        for body, want in ((head + "## Done when\n- x\n```\n## Example\n```\n### Notes\n- y\n", ""),
                           (head + "~~~\n## Done when\n- x\n~~~\n## Done when\n- x\n### Notes\n- y\n",
                            filing_donewhen.ISSUEFORM_TWICE.replace("<lines>", "5, 8"))):
            self.write(self.tmp + "/b.md", body)
            cmd = f"gh issue create --repo example/alpha --title t --label bug --body-file {self.tmp}/b.md"
            self.assertEqual(filing_cause.verdict(self.read(cmd)), want, f"the hook's verdict of {body!r}")
        ok, why, _ = filing_donewhen.issueform("## Done when\n~~~\n## Example\n~~~\n- x")
        self.assertEqual((ok, why), (False, filing_donewhen.ISSUEFORM_FENCED.replace("<line>", "3")),
                         "the refusal does not name the fenced line that ends the section")

    def test_no_break_space_bullet_is_no_item(self):
        # Bug caught: a bullet `- <no-break space>` counted as text, so the hook passed a Done-when section with no
        # item DONEWHEN reads, a fenced `## Example`, `### Notes` and `- y` after it too. Through the filing hook;
        # IssueformTwin holds gh_write's issueform to the same verdict on this body.
        body = "## Cause\nThe cached row stays stale.\nBenefit: the row shows.\n## Done when\n- \xa0\n```\n## Example\n```\n### Notes\n- y\n"
        self.write(self.tmp + "/b.md", body)
        cmd = f"gh issue create --repo example/alpha --title t --label bug --body-file {self.tmp}/b.md"
        self.assertEqual(filing_cause.verdict(self.read(cmd)), filing_donewhen.ISSUEFORM_WHY, f"the hook's verdict of {body!r}")


class SectionContent(Base):
    """## Cause and ## Design must hold at least 20 real characters, excluding whitespace, metadata and placeholders."""

    @staticmethod
    def fix_body(cause_block):
        return (f"## What happens now\nThe pane shows no board.\n{cause_block}"
                "Benefit: the pane shows the board in the live case.\n## Done when\n- A test shows the board.\n")

    @staticmethod
    def build_body(design_block):
        return (f"## What to build\nAdd a button to reload the list.\n{design_block}"
                "Benefit: the owner can reload the list.\n## Done when\n- A test reloads the list.\n")

    def verdict_of(self, body, extra=""):
        self.write(self.tmp + "/sec.md", body)
        cmd = f"gh issue create --title t{extra} --body-file {self.tmp}/sec.md"
        return filing_cause.verdict(self.read(cmd))

    def test_cause_missing_empty_metadata_length_placeholders_and_fenced(self):
        # Bug caught: issue_no_cause only checked heading presence (has_heading), so empty, metadata-only,
        # short (< 20 chars), placeholder (TODO/TBD/...), and fenced-heading ## Cause sections passed filing checks.
        self.assertIn("20 characters", filing_cause.NO_CAUSE)
        refused = (
            ("missing", ""),
            ("empty", "## Cause\n\n"),
            ("spaces-only", "## Cause\n   \t \xa0  \n"),
            ("metadata-only", ("## Cause\nBenefit: fixes the broken dashboard panel.\nGuards: blocks regressions.\n"
                               "Depends on: #1234\nLabels: bug, area:foreman\nRelease fix: 1.0.0\n")),
            ("19-chars", f"## Cause\n{'a' * 19}\n"),
            ("19-chars-plus-spaces-and-meta", f"## Cause\n{'a' * 10}   {'b' * 9}\nGuards: long guard text here.\n"),
            ("todo", "## Cause\nTODO\n"),
            ("todo-long", "## Cause\n- **TODO:** fill in the root cause later\n"),
            ("tbd", "## Cause\nTBD — investigate why this fails\n"),
            ("fixme", "## Cause\nFIXME: trace the stale reader\n"),
            ("xxx", "## Cause\nXXX replace this stub before filing\n"),
            ("na", "## Cause\n- **N/A**.\n"),
            ("ellipsis", "## Cause\n...\n"),
            ("many-dots", "## Cause\n........................\n"),
            ("angle-placeholder", "## Cause\n<...>\n"),
            ("backtick-angle-placeholder", "## Cause\n`<explain the root cause here>`\n"),
            ("bracket-placeholder", "## Cause\n[describe why the bug happens]\n"),
            ("fenced-heading", "```\n## Cause\nThe file is never trimmed when rotated.\n```\n"),
            ("fenced-content-only", "## Cause\n```\nThe file is never trimmed when rotated.\n```\n"),
            ("wrong-case-heading", "## cause\nThe file is never trimmed when rotated.\n"),
            ("numbered-heading", "## 1. Cause\nThe file is never trimmed when rotated.\n"),
            ("colon-heading", "## Cause:\nThe file is never trimmed when rotated.\n"),
        )
        for name, block in refused:
            with self.subTest(case=name):
                body = self.fix_body(block)
                self.assertTrue(filing_cause.issue_no_cause(common.unfenced(body), False), name)
                self.assertEqual(self.verdict_of(body), filing_cause.NO_CAUSE, name)
                self.assertEqual(check_issue.check(body, "fix"), [filing_cause.NO_CAUSE.removeprefix("Not run: ")], name)
        passed = (
            ("20-chars", f"## Cause\n{'a' * 20}\n"),
            ("20-chars-split", f"## Cause\n{'a' * 10}  \n{'b' * 10}\n"),
            ("real-prose-with-todo-word", "## Cause\nTodos are kept in state.json.\n"),
            ("real-prose-with-na-prefix", "## Cause\nN/A values stay cached on reload.\n"),
            ("real-prose-plus-meta", "## Cause\nThe file is never trimmed.\nDepends on: #12\n"),
        )
        for name, block in passed:
            with self.subTest(case=name):
                body = self.fix_body(block)
                self.assertFalse(filing_cause.issue_no_cause(common.unfenced(body), False), name)
                self.assertEqual(self.verdict_of(body), "", name)
                self.assertEqual(check_issue.check(body, "fix"), [], name)
        # Mockup lines: metadata alone in ## Cause also counts as 0 real chars.
        self.assertTrue(filing_cause.issue_no_cause("## What happens now\nBroken.\n## Cause\nMockup lines: M1-10\n", False))
        # Applicability preserved: non-fix body without ## What happens now needs no ## Cause; --label bug does.
        feat = "Benefit: adds a feature.\n## Done when\n- A test shows it.\n"
        self.assertEqual(self.verdict_of(feat), "")
        self.assertEqual(self.verdict_of(feat, " --label bug"), filing_cause.NO_CAUSE)

    def test_design_missing_empty_metadata_length_placeholders_and_fenced(self):
        # Bug caught: issue_no_design only checked heading presence (has_heading), so empty, metadata-only,
        # short (< 20 chars), placeholder (TODO/TBD/...), and fenced-heading ## Design sections passed filing checks.
        self.assertIn("20 characters", filing_cause.NO_DESIGN)
        refused = (
            ("missing", ""),
            ("empty", "## Design\n\n"),
            ("spaces-only", "## Design\n   \t \xa0  \n"),
            ("metadata-only", ("## Design\nBenefit: makes reloads explicit.\nGuards: keeps data fresh.\n"
                               "Depends on: #1234\nLabels: area:foreman\n")),
            ("19-chars", f"## Design\n{'a' * 19}\n"),
            ("19-chars-plus-stub", f"## Design\n{'a' * 19}\nTODO: pick storage key later\n"),
            ("todo", "## Design\nTODO\n"),
            ("tbd", "## Design\nTBD: decide where the state lives\n"),
            ("fixme", "## Design\nFIXME: pick the single reader\n"),
            ("xxx", "## Design\nXXX fill in design choices here\n"),
            ("na", "## Design\nN/A\n"),
            ("ellipsis", "## Design\n...\n"),
            ("unicode-ellipsis", "## Design\n…\n"),
            ("angle-placeholder", "## Design\n<...>\n"),
            ("backtick-angle-placeholder", "## Design\n`<specify the file and key here>`\n"),
            ("bracket-placeholder", "## Design\n[describe the single reader here]\n"),
            ("fenced-heading", "```\n## Design\nStore the state in notes.json under rows.\n```\n"),
            ("wrong-case-heading", "## design\nStore the state in notes.json under rows.\n"),
            ("numbered-heading", "## 1. Design\nStore the state in notes.json under rows.\n"),
            ("colon-heading", "## Design:\nStore the state in notes.json under rows.\n"),
        )
        for name, block in refused:
            with self.subTest(case=name):
                body = self.build_body(block)
                self.assertTrue(filing_cause.issue_no_design(common.unfenced(body)), name)
                self.assertEqual(self.verdict_of(body), filing_cause.NO_DESIGN, name)
                self.assertEqual(check_issue.check(body, "feat"), [filing_cause.NO_DESIGN.removeprefix("Not run: ")], name)
        passed = (
            ("20-chars", f"## Design\n{'a' * 20}\n"),
            ("20-chars-split", f"## Design\n{'a' * 11}\n{'b' * 9}\n"),
            ("real-prose-with-meta", "## Design\nStore the state in notes.json.\nLabels: area:foreman\n"),
        )
        for name, block in passed:
            with self.subTest(case=name):
                body = self.build_body(block)
                self.assertFalse(filing_cause.issue_no_design(common.unfenced(body)), name)
                self.assertEqual(self.verdict_of(body), "", name)
                self.assertEqual(check_issue.check(body, "feat"), [], name)
        # Applicability preserved: body without ## What to build needs no ## Design even if ## Design is empty.
        plain = "## Design\nTODO\nBenefit: keeps docs current.\n## Done when\n- A test checks docs.\n"
        self.assertFalse(filing_cause.issue_no_design(common.unfenced(plain)))
        self.assertEqual(self.verdict_of(plain), "")


class IssueformTwin(unittest.TestCase):
    def test_issueform_twin(self):
        # Bug caught: the hook's issueform (filing_donewhen, Python) drifted from gh_write's (lib/issueform.sh): the hook
        # passed a body gh_write refuses, or refused it with another text, or DONEWHEN read other items than it passed.
        # Each body is one shape the bash tests of issueform name (conveyor/tests/issueform.test.sh,
        # filing-donewhen.test.sh); one bash run reads them all, and each result must be the same. A bash run, as the
        # twin is checked against the bash function itself, which no direct Python call can show.
        nb = " "
        bodies = [
            "", "Benefit: a row.", "## Done when\n- x", "## done when\n- The row shows.\nBenefit: a row.",
            "Benefit: a row.\n## Done when\nThe row shows.", "Benefit: a row.\n## Done when\n## Notes\n- The row shows.",
            "Benefit: a row.\n## Done when\n- ", "Benefit: a row.\n```\n## Done when\n- The row shows.\n```",
            "Benefit: a row.\n### Done when\n- The row shows.", 'Benefit: a row.\nSee "## Done when\n- The row shows.',
            "Benefit: a row.\n    ## Done when\n- The row shows.", "Fix it.\n\n  ## Done when\n- x",
            "Benefit: a row.\n## Done when\n## Done when\n- The row shows.",
            "Benefit: a row.\n```\n## Done when\n```\n## Done when\n- The row shows.",
            "- a\n-\t~~~\n  ```\n## Done when\n- x\n```", "1. a\n2.\t~~~\n   ```\n## Done when\n- x\n```",
            "## Done when\n```text\n## Example\n```\n- x", "## Done when\n- x\n```bash\n# run it\n```\n- y",
            "## Done when\n- x\n```\n- sample\n```", "Fix it.\n\n## Done when\n- x\n\n## Done when\n- y",
            "## Done when\n- x\n```\n## Example\n```\n### Notes\n- y", "## Done when\n~~~\n## Example\n~~~\n- x",
            "## Done when\n  - x\n```\n- s\n```", "## Done when\n- x\n```\n  # x\n## y\n```\n- z",
            "~~~\n## Done when\n- x\n~~~\n## Done when\n- x\n### Notes\n- y",
            "```\n## Done when\n- an example\n```\n\n## Done when\n- x\n# done when",
            "## Done when\n```\n## Done when\n```\n- x", "## Done when\n- x\n```\n## Done when\n```\n- y",
            "## Done when\r\n- x\r\n~~~\r\nexample\r\n~~~\r\n## Done when\r\n- y\r\n",
            "## Done when\n- x\n```\n## Done when\n- an example\n```",
            "## Done when\n- x\n\n## Notes\n\n```\n## Done when\n- an example\n```",
            "## Done when\r\n- x\r\n# Notes\r\n~~~\r\n# done when\r\n~~~\r\n```\r\n## Done when",
            "## Done when\n- x\n```\n  - sample\n## Done when\n```",
            "## Done when\n- x\n```bash\necho hi\n```\n- y", "```\r\nx\r\n```\r\n## Done when\r\n- x",
            "Fix it.\r\n\r\n## DONE WHEN\r\n  - x\r\n", "-\tA list item with a tab after its marker.\n\n## Done when\n-\tx",
            f"## Done when\n- x\n~~~\n - sample\n-{nb}example\n## Done when\n~~~", f"## Done when\n~~~\n##{nb}Example\n~~~\n- x",
            f"## Done when\n- x\n## Done when{nb}\n- y", f"## Done when\n- x\n##{nb}Done when\n- y",
            "## Done when\n- x\n##\x1cDone when\n- y", "## Done when\n- x\ry", "<div>\n## Done when\n- x",
            '## Done when\n- "Save" shows the new row.', "## Done when\n* x", "# Done when\n- x",
            "# Done when\n- a\n  ## Done when\n- b", "## Done when\n* a\n  ## Done when\n- b",
            # Bug caught: `- <no-break space>` was a bullet with text to both gates, and no item to DONEWHEN.
            f"## Done when\n- {nb}", f"## Done when\n- {nb}\n```\n## Example\n```\n### Notes\n- y",
            f"## Done when\n- {nb}x",
        ]
        # Bug caught (review E6): the hook read the section to its next `##` heading, so it passed a bullet after a
        # `### Notes` line that gh_write ends the section at. Each line that can end or start a section, between the
        # heading and the bullet, and each heading shape, is held to gh_write's reading.
        bodies += [f"## Done when\n{m}\n- x" for m in ("### Notes", "#### x", "\t# x", "  # x", "   ## Notes", "#", "##",
                                                         "#x", "  ### y", "\t### y", "    # x")]
        bodies += [f"{h}\n- x" for h in ("   ## Done when", " ## Done when", "##\tDone when", "##  done WHEN  ",
                                         "#  Done when", "##Done when", "## Done when:")]
        run = ('. "$1" || exit 3; while IFS= read -r -d "" b; do out=$(issueform "$b"); rc=$?; '
               'printf "%s\\0%s\\0" "$rc" "$out"; done')
        r = subprocess.run(["bash", "-c", run, "_", f"{common.CODE}/lib/issueform.sh"], check=False, capture_output=True,
                           input="".join(b + "\0" for b in bodies).encode())
        self.assertEqual(r.returncode, 0, f"lib/issueform.sh did not run: {r.stderr.decode()}")
        got = r.stdout.decode().split("\0")[:-1]
        self.assertEqual(len(got), 2 * len(bodies), f"bash read another count of bodies: {got}")
        for i, b in enumerate(bodies):
            ok, said, _ = filing_donewhen.issueform(b)
            self.assertEqual((0 if ok else 1, said.rstrip("\n")), (int(got[2 * i]), got[2 * i + 1]),
                             f"the Python issueform and lib/issueform.sh read the body {b!r} apart")


if __name__ == "__main__":
    unittest.main()
