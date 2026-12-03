# SPDX-License-Identifier: Apache-2.0
"""The lint script for raw os.fsync in Python files (.conveyor/lint-py-traps.py). Bug it catches: a Python file could
sync with os.fsync alone, which on macOS leaves the data in the drive's cache (a power cut then loses it), and land
with no lint finding; conveyor/foreman/archive.py did so until it moved to flushed() of conveyor/pylib/tables.py."""
import contextlib
import importlib.util
import io
import json
import os
import shlex
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SCRIPT = os.path.join(HERE, "lint-py-traps.py")
spec = importlib.util.spec_from_file_location("lint_py_traps", SCRIPT)
lint = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lint)

RAW = "import os\n\n\ndef sync(fd):\n    os.fsync(fd)\n"
FLUSHED = ("import fcntl\nimport os\n\n\ndef flushed(fd):\n    full = getattr(fcntl, 'F_FULLFSYNC', None)\n"
           "    if full is None:\n        os.fsync(fd)\n    else:\n        fcntl.fcntl(fd, full)\n")


class LintPyTraps(unittest.TestCase):
    def setUp(self):
        self.cwd = os.getcwd()
        self.dir = tempfile.TemporaryDirectory()
        os.chdir(self.dir.name)

    def tearDown(self):
        os.chdir(self.cwd)
        self.dir.cleanup()

    def put(self, path, text):
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return path

    def run_main(self, *paths):
        """(exit, stdout lines, stderr) of the script's main() on paths."""
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = lint.main(list(paths))
        return rc, out.getvalue().splitlines(), err.getvalue()

    def found(self, path, text):
        """The (line, rule) findings of text written at path."""
        self.put(path, text)
        rc, lines, err = self.run_main(path)
        got = [(int(x.split(":")[1]), x.split(":")[2].strip()) for x in lines]
        self.assertEqual(rc, 1 if got else 0, f"{path}: {text!r}: exit {rc}, {lines}, {err}")
        return got

    def test_raw_fsync_is_a_finding_in_the_lint_form(self):
        # Bug: a raw os.fsync landed with no finding, or one the engine cannot read (not `<file>:<line>: <rule>: <why>`).
        self.put("a.py", RAW)
        rc, lines, _ = self.run_main("a.py")
        self.assertEqual((rc, lines), (1, [f"a.py:5: raw-fsync: {lint.WHY}"]), f"a.py: {RAW!r}")

    def test_flushed_call_is_no_finding(self):
        # Bug: the fix the finding asks for (a call of flushed()) was itself a finding.
        text = "from conveyor.pylib.tables import flushed\n\n\ndef sync(fd):\n    flushed(fd)\n"
        self.assertEqual(self.found("a.py", text), [])

    def test_every_form_of_os_fsync_is_a_finding(self):
        # Bug: an alias of os, `from os import fsync` (with or without `as`), a top-level call, a lambda, or a second
        # call in the file hid the raw sync.
        text = ("import os as o\nfrom os import fsync\nfrom os import fsync as fs\n\no.fsync(0)\n"
                "def f(fd):\n    fsync(fd)\n    fs(fd)\n\n\ng = lambda fd: o.fsync(fd)\n")
        self.assertEqual(self.found("a.py", text),
                         [(5, "raw-fsync"), (7, "raw-fsync"), (8, "raw-fsync"), (11, "raw-fsync")])

    def test_names_not_bound_to_os_are_no_finding(self):
        # Bug: an fsync of another object, or a name fsync not taken from os, was a finding.
        text = "import mydb\n\n\ndef fsync(fd):\n    mydb.fsync(fd)\n\n\nfsync(0)\n"
        self.assertEqual(self.found("a.py", text), [])

    def test_function_that_asks_for_full_fsync_is_no_finding(self):
        # Bug: a function that uses F_FULLFSYNC where fcntl has it and os.fsync where not was a finding.
        self.assertEqual(self.found("b.py", FLUSHED.replace("flushed", "sync")), [])
        # Its guard covers that function only: a raw os.fsync in a sibling function of the file is still one.
        self.assertEqual(self.found("c.py", FLUSHED + "\n\ndef other(fd):\n    os.fsync(fd)\n"), [(14, "raw-fsync")])

    def test_tables_flushed_is_exempt_by_path_and_name(self):
        # Bug: the one os.fsync that flushed() of conveyor/pylib/tables.py needs was a finding, or the exemption
        # covered another function of tables.py or a flushed() of another file.
        bare = "import os\n\n\ndef flushed(fd):\n    os.fsync(fd)\n"
        self.assertEqual(self.found("conveyor/pylib/tables.py", bare), [])
        self.assertEqual(self.found("conveyor/pylib/other.py", bare), [(5, "raw-fsync")])
        self.assertEqual(self.found("conveyor/pylib/tables.py", bare + "\n\ndef g(fd):\n    os.fsync(fd)\n"),
                         [(9, "raw-fsync")])

    def test_opt_out_needs_its_why(self):
        # Bug: a line kept on purpose with its why on it or above it was a finding; a bare marker hid one.
        above = "import os\n# lint-traps: a scratch file a power cut may lose\nos.fsync(0)\n"
        self.assertEqual(self.found("a.py", above), [])
        self.assertEqual(self.found("b.py", "import os\nos.fsync(0)  # lint-traps: a scratch file\n"), [])
        self.assertEqual(self.found("c.py", "import os\n# lint-traps:\nos.fsync(0)\n"), [(3, "raw-fsync")])

    def test_test_files_are_not_read(self):
        # Bug: a test's stand-in os.fsync (as archive.test.py has) was a finding.
        for p in ("test_a.py", "a_test.py", "a.test.py", "tests/h.py", "x/__tests__/h.py"):
            self.assertEqual(self.found(p, RAW), [], p)
        # A file named only like a test folder is read: conveyor/pylib/snapshot/tests.py is engine code.
        self.assertEqual(self.found("snapshot/tests.py", RAW), [(5, "raw-fsync")])

    def test_two_files_each_reported_and_an_empty_one_passes(self):
        # Bug: the second file's finding was lost, or an empty file failed.
        self.put("a.py", RAW)
        self.put("b.py", RAW)
        self.put("e.py", "")
        rc, lines, _ = self.run_main("a.py", "e.py", "b.py")
        self.assertEqual((rc, [x.split(": ")[0] for x in lines]), (1, ["a.py:5", "b.py:5"]))

    def test_file_it_cannot_read_exits_2(self):
        # Bug: a missing, unparsable or non-Python file looked like a pass, and a finding beside it hid the error.
        self.put("bad.py", "def f(:\n")
        self.put("a.py", RAW)
        self.put("a.sh", "echo\n")
        for args, why in ((["gone.py"], "gone.py cannot be read"), (["bad.py", "a.py"], "bad.py:1: cannot be parsed"),
                          (["a.sh"], "a.sh is not a .py file")):
            rc, _, err = self.run_main(*args)
            self.assertEqual(rc, 2, f"{args}: {err}")
            self.assertIn(why, err, f"{args}")

    def test_main_has_no_finding(self):
        # Bug: the pack's own Python files had a raw os.fsync, so a card that touched one failed lint.
        files = subprocess.run(["git", "-C", ROOT, "ls-files", "-z", "*.py"], capture_output=True, check=True,
                               text=True).stdout.split("\0")
        os.chdir(ROOT)
        rc, lines, err = self.run_main(*[f for f in files if f])
        self.assertEqual((rc, lines, err), (0, [], ""))

    def test_pack_command_findings_are_read_by_the_engine(self):
        # Bug: the pack had no lint command that runs the script, so a raw os.fsync landed with no finding.
        # A CLI smoke: the pack's own `run` text and the engine's lintfindings, which a direct call cannot show.
        with open(os.path.join(ROOT, ".conveyor", "project.json"), encoding="utf-8") as f:
            cmds = [c for c in json.load(f)["lint"]["commands"] if "lint-py-traps.py" in c.get("run", "")]
        self.assertEqual([c["files"] for c in cmds], [["*.py"]])
        os.makedirs(".conveyor")
        with open(SCRIPT, encoding="utf-8") as s:
            self.put(".conveyor/lint-py-traps.py", s.read())
        self.put("d/a.py", RAW)
        run = cmds[0]["run"].replace("{files}", shlex.quote("d/a.py"))
        sh = (f'{run} > out; echo "exit $?"; printf "d/a.py\\0" > paths; . {shlex.quote(ROOT)}/conveyor/lib/lint.sh '
              "&& lintfindings out paths | jq -c '[.file, .line, .code]'")
        got = subprocess.run(["bash", "-o", "pipefail", "-c", sh], capture_output=True, text=True, check=False)
        self.assertEqual(got.stdout.splitlines(), ["exit 1", '["d/a.py",5,"raw-fsync:"]'], got.stderr)


if __name__ == "__main__":
    unittest.main()
