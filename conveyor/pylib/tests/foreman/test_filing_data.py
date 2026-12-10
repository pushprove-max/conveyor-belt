# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_data.py's Data check through its Foreman callers: the filing ask (common_filing.ask, its
`written by part <k>` bullet and a checkout on the build host), the hook's _data with a checkout on the build host, and
`conveyor.sh foreman check-issue` (check_issue.main). The hook's own runs are in conveyor/foreman/filing-hook.test.sh (t_data), the engine's
in conveyor/tests/filingdata.test.sh.
Run by conveyor/unit/unit.sh when either file changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing_data.py
# unit: conveyor/pylib/foreman/common_filing.py
# unit: conveyor/pylib/foreman/check_issue.py
# unit: conveyor/pylib/foreman/filing.py
import io
import os
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr
from types import SimpleNamespace
from unittest import mock

from pylib.foreman import check_issue, common, common_filing, filing, plugin_issue

ONE = "## Cause\nNo plan is stored.\nBenefit: the owner decides.\n## Done when\n- The plan is stored.\n"
TWO = ('## Cause\nThe panel shows no plan.\nBenefit: the owner decides.\nMockup lines: M1-M2\n## Controls\n'
       '- "Plan": no action\n## Data\n- the plan: written by <k>\n## Done when\n- The panel shows the plan.\n')


class Ask(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.m = d.name

    def ask(self, k, ssh=""):
        """common_filing.ask of a split of two parts, part 2 written by k, in the record whose main is self.m, the ssh
        target ssh: (exit, stderr, the part counts askfiling was given). Nothing runs: askfiling and the plugin check
        are the seams."""
        got, err = [], io.StringIO()
        with mock.patch.object(common_filing, "askfiling", side_effect=lambda *a, **kw: got.append(a[3]) or 0), \
                mock.patch.object(plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.object(common, "host_ssh", return_value=ssh), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "45"}), redirect_stderr(err):
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)  # patch.dict puts it back
            rc, _ = common_filing.ask("alpha", self.m, "parts", "41", "--new", "Store", ONE, "Panel", TWO.replace("<k>", k))
        return rc, err.getvalue(), got

    def test_a_part_names_another_part_of_the_same_split(self):
        # Bug caught: a part that draws data its sibling part writes had no way to say so, or named a part the split
        # does not have (part 3 of 2) and was filed, so the data had no writer in a real run.
        self.assertEqual(self.ask("part 1"), (0, "", [2]))
        rc, err, got = self.ask("part 3")
        self.assertEqual((rc, got), (2, []), err)
        self.assertIn('part 2: Not run: the `## Data` bullet "- the plan: written by part 3" names part 3', err)

    def test_a_checkout_on_the_build_host_is_left_to_the_engine(self):
        # Bug caught: with the host file's ssh target, the record's main is a path on the build host, and the ask opened
        # it here and refused each file writer before ssh ran; the engine there checks it (issueform()). A test file is
        # no writer on either machine, so it is still refused here.
        os.rmdir(self.m)
        self.assertEqual(self.ask("lib/store.sh:store_put", "build"), (0, "", [2]))
        rc, err, got = self.ask("lib/store.test.sh:store_put", "build")
        self.assertEqual((rc, got), (2, []), err)
        self.assertIn("a test is not a writer: `lib/store.test.sh`", err)


class Hook(unittest.TestCase):
    def test_the_hook_leaves_a_build_host_checkout_to_the_engine(self):
        # Bug caught: with the host file's ssh target, a `gh issue create -R` filing in the project had its file writer
        # read at the record's main, a path on the build host, here, and was denied. The Foreman's session and the
        # filing the hook reads are the seams; the main named is no folder of this machine.
        f = SimpleNamespace(card=False, ti=False, refuse="", text=common.unfenced(TWO.replace("<k>", "lib/store.sh:store_put")))
        with mock.patch.object(common, "foreman", return_value=True), \
                mock.patch.object(filing, "filing_read", return_value=f), \
                mock.patch.object(common, "host_ssh", return_value="build"):
            self.assertEqual(filing._data([("example/alpha", "/srv/no-such-checkout")]), "")
            f.text = f.text.replace("lib/store.sh", "lib/store.test.sh")
            self.assertIn("a test is not a writer: `lib/store.test.sh`", filing._data([("example/alpha", "/srv/no-such-checkout")]))


class CheckIssue(unittest.TestCase):
    def test_check_issue_reports_the_data_refusal(self):
        # Bug caught: `conveyor.sh foreman check-issue` passed a body that the hook refuses for its Data section, so the
        # Foreman's check said yes to an issue that could not be filed. The writer is read in CONVEYOR_MAIN.
        with tempfile.TemporaryDirectory() as m, mock.patch.dict(os.environ, {"CONVEYOR_MAIN": m}):
            os.mkdir(m + "/lib")
            with open(m + "/lib/store.sh", "w") as f:
                f.write("store_put() { :; }\n")
            subprocess.run(["git", "init", "-q", m], check=True)
            subprocess.run(["git", "-C", m, "add", "lib/store.sh"], check=True)
            for name, k in (("good.md", "lib/store.sh:store_put"), ("gone.md", "lib/store.sh:store_get")):
                with open(f"{m}/{name}", "w") as f:
                    f.write(TWO.replace("<k>", k))
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/good.md"]), 0, err.getvalue())
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/gone.md"]), 1, err.getvalue())
            self.assertIn("names `store_get`, which is not in `lib/store.sh`", err.getvalue())


if __name__ == "__main__":
    unittest.main()
