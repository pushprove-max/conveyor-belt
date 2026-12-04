# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/main.py: foreman.sh procedures "<section>" (issue 2751), and ask planissues --mockup (AskPlanMockup,
issue 2771). The Foreman read all of procedures.md (12.7K
characters) at each step that needed one section of it, and each read stayed in its context. Each case calls
main.procedures on the plugin's own procedures.md, with stdout and stderr caught, and puts them back. Run by
conveyor/unit/unit.sh when pylib/foreman/main.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import io
import os
import unittest
from unittest import mock

from pylib.foreman import common, main

PROC = os.path.join(common.FHERE, "procedures.md")


class Procedures(unittest.TestCase):
    def run_it(self, *args):
        out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            rc = main.procedures(list(args))
        return rc, out.buffer.getvalue().decode("utf-8"), err.getvalue()

    def test_section_alone(self):
        """Bug it catches: a section form that printed the whole file, ran on into the next section ("A mockup issue"),
        or lost a line of its own (its Benefit:/Guards: rule): the output is the file's section, byte for byte."""
        rc, out, err = self.run_it("filing an issue")  # case ignored: the heading is "Filing an issue"
        with open(PROC, encoding="utf-8") as f:
            text = f.read()
        want = "## Filing an issue\n" + text.split("\n## Filing an issue\n", 1)[1].split("\n## ", 1)[0] + "\n"
        self.assertIn("Benefit:", want)
        self.assertEqual((rc, out, err), (0, want, ""))
        self.assertNotIn("## A mockup issue", out)

    def test_last_section(self):
        """Bug it catches: the last section, with no heading after it, cut short or empty."""
        with open(PROC, encoding="utf-8") as f:
            text = f.read()
        last = text[text.rindex("\n## ") + 1:]
        rc, out, _ = self.run_it(last.splitlines()[0][3:].upper())
        self.assertEqual((rc, out), (0, last))

    def test_no_such_section(self):
        """Bug it catches: a name that matches no heading printing the whole file or nothing to say why, so the Foreman
        reads 12.7K characters or guesses."""
        rc, out, err = self.run_it("nosuch")
        with open(PROC, encoding="utf-8") as f:
            heads = [x[3:] for x in f.read().splitlines() if x.startswith("## ")]
        self.assertGreaterEqual(len(heads), 2)
        self.assertEqual((rc, out), (2, ""))
        self.assertEqual(err, 'no section "nosuch"; sections:\n' + "".join(h + "\n" for h in heads))

    def test_part_of_a_heading(self):
        """Bug it catches: a match on part of a heading ("issue" is in two), which picks one at random for the step."""
        rc, out, err = self.run_it("issue")
        self.assertEqual((rc, out), (2, ""))
        self.assertTrue(err.startswith('no section "issue"; sections:\n'), err)

    def test_empty_name(self):
        """Bug it catches: an empty name (an unset shell variable) matching the first heading or the whole file."""
        rc, out, err = self.run_it("")
        self.assertEqual((rc, out), (2, ""))
        self.assertTrue(err.startswith('no section ""; sections:\n'), err)

    def test_no_argument_whole_file(self):
        """Bug it catches: the plain form losing the whole file, which a step with no section name still needs."""
        with open(PROC, "rb") as f:
            whole = f.read()
        rc, out, err = self.run_it()
        self.assertEqual((rc, out.encode("utf-8"), err), (0, whole, ""))

    def test_two_arguments(self):
        """Bug it catches: a section name not quoted (two words, two arguments) read as its first word alone."""
        rc, out, err = self.run_it("filing", "an issue")
        self.assertEqual((rc, out), (2, ""))
        self.assertIn('usage: foreman.sh procedures ["<section>"]', err)


class AskPlanMockup(unittest.TestCase):
    """foreman.sh ask <project> planissues <plan> --mockup <file> (issue 2771): the mockup is a file of the Foreman's
    machine, so the ask sends it on stdin (ASK_IN) and the command reads `-`, as `ask <project> mockup` does. Bug it
    catches: the path was passed on to a project run over ssh, where the file is not, and the filing was refused."""

    def ask(self, *rest):
        calls, err = [], io.StringIO()
        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(main.common_filing, "ask", side_effect=lambda *a, **k: calls.append((a, k)) or (0, "")), \
                mock.patch("sys.stderr", err):
            rc = main.ask_cmd(["alpha", *rest])
        return rc, calls, err.getvalue()

    def test_local_mockup_goes_on_stdin(self):
        rc, calls, _ = self.ask("planissues", "plan.md", "--mockup", PROC, "One", "body")
        self.assertEqual((rc, calls), (0, [(("alpha", "/main", "planissues", "plan.md", "--mockup", "-", "One", "body"),
                                            {"envs": {"ASK_IN": PROC}})]), "ask planissues --mockup <a local file>")

    def test_missing_mockup_files_nothing(self):
        # Bug it catches: a mockup path the Foreman's machine cannot read was sent on, so the refusal came from the
        # build machine with no word of whose machine lacks it.
        gone = PROC + ".none.html"  # beside procedures.md in the plugin, never there
        rc, calls, err = self.ask("planissues", "plan.md", "--mockup", gone, "One", "body")
        self.assertEqual((rc, calls), (1, []), f"ask planissues --mockup {gone}")
        self.assertIn(f"the mockup {gone} is not a file that can be read: nothing filed", err)


if __name__ == "__main__":
    unittest.main()
