# SPDX-License-Identifier: Apache-2.0
"""fastfit.apply (fastfit(), lib/claim.sh): the judge's answer written in place of each conflict of the merged files.
Run by conveyor/unit/unit.sh when pylib/fastfit.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/fastfit.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/tests/rpchelp.py
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from pylib import daemon, fastfit
from pylib.tests import rpchelp

CONFLICT = ["<<<<<<< ours", "main", "||||||| base", "base", "=======", "card", ">>>>>>> theirs"]


class Apply(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = self._tmp.name
        self.merged = os.path.join(self.root, "merged")
        self.tree = os.path.join(self.root, "tree")
        os.makedirs(self.merged)
        os.makedirs(self.tree)

    def files(self, texts):
        """Writes each merged file and the list of them; gives the list's path."""
        for name, lines in texts.items():
            with open(os.path.join(self.merged, name), "w", encoding="utf-8") as f:
                f.write("\n".join(lines))
        listing = os.path.join(self.root, "files")
        with open(listing, "w", encoding="utf-8") as f:
            f.write("".join(n + "\n" for n in texts))
        return listing

    def answer(self, text):
        path = os.path.join(self.root, "answer")
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return path

    def tree_text(self, name):
        with open(os.path.join(self.tree, name), encoding="utf-8") as f:
            return f.read()

    def test_each_conflict_of_two_files_gets_its_text(self):
        # Bug it catches: the numbers counted per file, or a text put in the wrong conflict's place.
        listing = self.files({"a.py": ["top", *CONFLICT, "mid", *CONFLICT, "end"], "b.py": [*CONFLICT]})
        fastfit.apply(self.tree, self.merged, listing,
                      self.answer('The texts: {"1": "one\\n", "2": "two", "3": "three\\nthree b"} done'))
        self.assertEqual(self.tree_text("a.py"), "top\none\nmid\ntwo\nend")
        self.assertEqual(self.tree_text("b.py"), "three\nthree b")

    def test_an_empty_text_drops_the_conflict(self):
        # Bug it catches: an empty answer kept as one blank line.
        listing = self.files({"a.py": ["top", *CONFLICT, "end"]})
        fastfit.apply(self.tree, self.merged, listing, self.answer('{"1": ""}'))
        self.assertEqual(self.tree_text("a.py"), "top\nend")

    def test_a_bad_answer_writes_nothing(self):
        # Bug it catches: a file written before a later conflict's text is found missing, marked or extra.
        listing = self.files({"a.py": [*CONFLICT], "b.py": [*CONFLICT]})
        for text, why in (("no object", "no JSON object"), ("[1]", "no JSON object"),
                          ('{"1": "x"}', "conflict 2 no text"), ('{"1": "x", "2": 2}', "conflict 2 no text"),
                          ('{"1": "x", "2": "=======\\ny"}', "conflict marker"),
                          ('{"1": "x", "2": "y", "3": "z"}', "3 texts for 2 conflicts")):
            with self.subTest(answer=text):
                with self.assertRaisesRegex(ValueError, why):
                    fastfit.apply(self.tree, self.merged, listing, self.answer(text))
                self.assertEqual(os.listdir(self.tree), [])

    def test_a_conflict_that_does_not_end_fails(self):
        listing = self.files({"a.py": CONFLICT[:-1]})
        with self.assertRaisesRegex(ValueError, "does not end"):
            fastfit.apply(self.tree, self.merged, listing, self.answer('{"1": "x"}'))
        self.assertEqual(os.listdir(self.tree), [])

    def test_an_empty_list_and_no_conflict_take_an_empty_answer(self):
        # A list with no file, and a file with no conflict, need no text: the file is written as it was.
        listing = self.files({})
        fastfit.apply(self.tree, self.merged, listing, self.answer("{}"))
        self.assertEqual(os.listdir(self.tree), [])
        listing = self.files({"a.py": ["plain"]})
        fastfit.apply(self.tree, self.merged, listing, self.answer("{}"))
        self.assertEqual(self.tree_text("a.py"), "plain")

    def test_a_missing_merged_file_fails(self):
        listing = self.files({})
        with open(listing, "w", encoding="utf-8") as f:
            f.write("gone.py\n")
        with self.assertRaises(FileNotFoundError):
            fastfit.apply(self.tree, self.merged, listing, self.answer("{}"))


class Changed(unittest.TestCase):
    def test_counts_hunk_lines_of_two_files_but_not_markers_or_headers(self):
        # Bug it catches: a marker line the answer removed, or a ---/+++ file header, counted as a changed line, so a
        # small merge went to review (fithigh(), lib/claim.sh); or the second file's lines not counted.
        lines = ["diff --git a/a.py b/a.py", "index 1..2 100644", "--- a/a.py", "+++ b/a.py",
                 "@@ -2,7 +2,1 @@", "-<<<<<<< ours", "-main", "-||||||| base", "-base", "-=======",
                 "-card", "->>>>>>> theirs", "+both", "diff --git a/b.py b/b.py", "--- a/b.py",
                 "+++ b/b.py", "@@ -1 +1 @@", "-=======x", "+--- not a header"]
        self.assertEqual(fastfit.changed("\n".join(lines)), 6)

    def test_an_empty_diff_counts_none(self):
        self.assertEqual(fastfit.changed(""), 0)


class Daemon(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = self._tmp.name
        for p in (mock.patch.object(daemon, "REQ", None),
                  mock.patch.dict(daemon.MODULES),
                  mock.patch.object(sys, "stdout", sys.stdout),
                  mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)
        daemon.start()

    def rpc(self, args, data=None):
        fs = [(b"M", b"fastfit"), (b"F", self.root.encode())]
        fs += [(b"A", a.encode()) for a in args] + [(b"D", b"")]
        if data is not None:
            fs += [(b"I", data.encode()), (b"E", b"")]
        return rpchelp.rpc(daemon, *fs)

    def standalone(self, args, data=None):
        conveyor = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        r = subprocess.run([sys.executable, "-S", "-m", "pylib.fastfit", *args],
                           input="" if data is None else data, capture_output=True, text=True,
                           env=dict(os.environ, PYTHONPATH=conveyor), check=False)
        return r.returncode, r.stdout, r.stderr

    # Bug it catches: fastfit served by the daemon drifts from standalone python3 on stdout, stderr or exit code,
    # or accepts a relative path argument instead of rejecting it through daemon.mine().
    def test_daemon_matches_standalone(self):
        diff = "diff --git a/a.py b/a.py\n@@ -1,3 +1,1 @@\n-<<<<<<< ours\n-old\n->>>>>>> theirs\n+new\n"
        merged = os.path.join(self.root, "merged")
        os.makedirs(merged)
        with open(os.path.join(merged, "a.py"), "w", encoding="utf-8") as f:
            f.write("\n".join(CONFLICT))
        listing = os.path.join(self.root, "files")
        with open(listing, "w", encoding="utf-8") as f:
            f.write("a.py\n")

        for args, data in (
            (["changed"], diff),
            (["prompt", merged, listing], None),
            (["bad"], None),
            (["prompt", merged, os.path.join(self.root, "missing")], None),
        ):
            with self.subTest(args=args):
                self.assertEqual(self.rpc(args, data), self.standalone(args, data))

        self.assertEqual(self.rpc(["prompt", "rel", listing])[0], 2)


if __name__ == "__main__":
    unittest.main()
