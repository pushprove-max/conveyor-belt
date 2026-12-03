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

    def test_realpath_containment_is_a_finding_in_the_lint_form(self):
        # Bug: a path resolved with os.path.realpath, checked to be in a folder, then opened landed with no finding,
        # though a symlink can change between the check and the open (.conveyor/rules/guards.md).
        text = ("import os\n\n\ndef read(x, root):\n    p = os.path.realpath(x)\n    if p.startswith(root):\n"
                "        return open(p).read()\n")
        self.put("a.py", text)
        rc, lines, _ = self.run_main("a.py")
        self.assertEqual((rc, lines), (1, [f"a.py:6: realpath-contain: {lint.RWHY}"]), f"a.py: {text!r}")

    def test_every_form_of_realpath_containment_is_a_finding(self):
        # Bug: an alias of os or os.path, `from os.path import realpath`, a name taken from the resolved one, the
        # resolved path as startswith's argument, os.path.commonpath, a relpath checked for `..`, a call inline, a
        # top-level check or a lambda hid the check.
        text = ("import os as o\nimport os.path as op\nfrom os import path as P\nfrom os.path import realpath as rp\n"
                "\n\ndef f(x, r):\n    a = o.path.realpath(x)\n    b = a + '/'\n    b.startswith(r)\n"
                "    r.startswith(op.realpath(x))\n    o.path.commonpath([P.realpath(x), r])\n"
                "    c = rp(x)\n    n = o.path.relpath(c, r)\n    n.startswith('..')\n"
                "    o.path.relpath(rp(x), r).startswith('..')\n\n\nrp(1).startswith('/')\n"
                "g = lambda x: o.path.realpath(x).startswith('/')\n")
        self.assertEqual(self.found("a.py", text), [(10, "realpath-contain"), (11, "realpath-contain"),
                                                    (12, "realpath-contain"), (15, "realpath-contain"),
                                                    (16, "realpath-contain"), (19, "realpath-contain"),
                                                    (20, "realpath-contain")])

    def test_relpath_compared_with_parent_is_a_finding(self):
        # Bug: a relpath of a resolved path checked by comparing it, or its first part, with `..` or os.pardir (or
        # `..` found in it) was no finding, though it is the same containment check as startswith; a relpath compared
        # with anything else is no check.
        text = ("import os\n\n\ndef f(x, r):\n    n = os.path.relpath(os.path.realpath(x), r)\n    a = n == '..'\n"
                "    b = n.split(os.sep)[0] != os.pardir\n    c = '../' in n\n    d = n == 'a.py'\n    return a, b, c, d\n")
        self.assertEqual(self.found("a.py", text), [(6, "realpath-contain"), (7, "realpath-contain"),
                                                    (8, "realpath-contain")])

    def test_relpath_checked_against_a_collection_of_parent_markers_is_a_finding(self):
        # Bug: a relpath's first part checked with `in` or `not in` against a set, tuple or list that holds os.pardir
        # or `..` was no finding, as only the outer operands were read; a collection with no parent marker is no check.
        text = ("import os\n\n\ndef f(x, r):\n    p = os.path.realpath(x)\n"
                "    if os.path.relpath(p, r).split(os.sep, 1)[0] not in {os.pardir}:\n        open(p)\n"
                "    a = os.path.relpath(p, r).split(os.sep)[0] in ('..', '.')\n"
                "    b = os.path.relpath(p, r) in ['a', 'b']\n    return a, b\n")
        self.assertEqual(self.found("a.py", text), [(6, "realpath-contain"), (8, "realpath-contain")])

    def test_file_exemption_does_not_hide_a_callers_value(self):
        # Bug: a realpath of a path joined from __file__ and a caller's name was exempt as a __file__ use, though the
        # caller picks the path that is checked and opened; a path from __file__ and os names alone stays exempt.
        text = ("import os\nfrom os.path import join, dirname\n\n\ndef f(x, root):\n"
                "    p = os.path.realpath(os.path.join(os.path.dirname(__file__), x))\n"
                "    if p.startswith(root):\n        open(p)\n"
                "    q = os.path.realpath(join(dirname(__file__), '..', 'a'))\n    q.startswith(root)\n"
                "    os.path.realpath(__file__, strict=x.s).startswith(root)\n")
        self.assertEqual(self.found("a.py", text), [(7, "realpath-contain"), (11, "realpath-contain")])

    def test_file_exemption_does_not_hide_an_env_value_or_a_shadowed_os_name(self):
        # Bug: a realpath of __file__ joined with an os.environ read was exempt, as only os and __file__ were named;
        # and a parameter or assignment that shadows an os.path name made its call look like os.path's.
        text = ("import os\nfrom os.path import join\n\n\ndef f(root):\n"
                "    p = os.path.realpath(os.path.join(os.path.dirname(__file__), os.environ['INPUT_PATH']))\n"
                "    p.startswith(root)\n\n\ndef g(root, join):\n"
                "    os.path.realpath(join(__file__, 'a')).startswith(root)\n"
                "    os.path.realpath(os.path.join(__file__, 'a')).startswith(root)\n")
        self.assertEqual(self.found("a.py", text), [(7, "realpath-contain"), (11, "realpath-contain")])

    def test_file_exemption_does_not_hide_a_parameter_named_file(self):
        # Bug: a parameter named __file__ (or an assignment to it) was read as the module's own path and exempt,
        # though the caller supplies the path that is checked and opened.
        text = ("import os\n\n\ndef read(__file__, root):\n    p = os.path.realpath(__file__)\n"
                "    if p.startswith(root):\n        return open(p).read()\n")
        self.assertEqual(self.found("a.py", text), [(6, "realpath-contain")], f"a.py: {text!r}")
        put = "import os\n__file__ = input()\nos.path.realpath(__file__).startswith('/')\n"
        self.assertEqual(self.found("b.py", put), [(3, "realpath-contain")], f"b.py: {put!r}")

    def test_file_exemption_does_not_hide_file_bound_by_an_os_import(self):
        # Bug: `from os import curdir as __file__` made __file__ the working folder, which the caller picks, yet the
        # check was exempt, as rebound() skips os and os.path imports.
        for imp in ("from os import curdir as __file__", "from os.path import sep as __file__",
                    "import os.path as __file__"):
            text = (f"import os\n{imp}\n\n\ndef read(root):\n"
                    "    p = os.path.realpath(os.path.join(__file__, 'report.json'))\n"
                    "    if p.startswith(root):\n        return open(p).read()\n")
            self.assertEqual(self.found("a.py", text), [(7, "realpath-contain")], f"a.py: {text!r}")

    def test_one_name_imported_as_two_os_path_functions_may_be_either(self):
        # Bug: `from os.path import realpath as resolve` at module scope and `dirname as resolve` in another function
        # made every resolve() read as dirname, so a realpath containment check in read() was no finding; nor may
        # such a name exempt a __file__ path.
        text = ("from os.path import realpath as resolve\n\n\ndef read(x, root):\n    p = resolve(x)\n"
                "    if p.startswith(root):\n        return open(p).read()\n\n\n"
                "def other(y):\n    from os.path import dirname as resolve\n    return resolve(y)\n")
        self.assertEqual(self.found("a.py", text), [(6, "realpath-contain")], f"a.py: {text!r}")
        mixed = ("import os\nfrom os.path import dirname as d\n\n\ndef f(root):\n"
                 "    os.path.realpath(d(__file__)).startswith(root)\n\n\n"
                 "def g(x):\n    from os.path import expanduser as d\n    return d(x)\n")
        self.assertEqual(self.found("b.py", mixed), [(6, "realpath-contain")], f"b.py: {mixed!r}")

    def test_import_os_path_binds_os_for_both_rules(self):
        # Bug: `import os.path` binds os, but os.fsync and os.path.realpath under it were no finding.
        text = "import os.path\n\n\ndef f(x, fd):\n    os.fsync(fd)\n    return os.path.realpath(x).startswith('/')\n"
        self.assertEqual(self.found("a.py", text), [(5, "raw-fsync"), (6, "realpath-contain")])

    def test_realpath_not_used_as_a_containment_check_is_no_finding(self):
        # Bug: a realpath of __file__, a realpath used as a key or compared whole, a relpath only printed, a resolved
        # name checked in another function or before it was resolved, or a realpath not taken from os was a finding.
        text = ("import os\nimport mylib\n\nHERE = os.path.dirname(os.path.realpath(__file__))\n"
                "HERE.startswith('/')\nos.path.realpath(__file__).startswith('/')\n\n\n"
                "def f(x, r, keys):\n    k = os.path.realpath(x)\n    keys[k] = 1\n    print(os.path.relpath(k, r))\n"
                "    return k == r\n\n\ndef g(k, r):\n    mylib.realpath(k).startswith(r)\n    return k.startswith(r)\n"
                "\n\ndef h(x):\n    x.startswith('file://')\n    x = os.path.realpath(x)\n    return x\n")
        self.assertEqual(self.found("a.py", text), [])

    def test_realpath_containment_opt_out_needs_its_why(self):
        # Bug: a check kept on purpose with its why was a finding, a bare marker hid one, or a test file was read.
        check = "import os\n\n\ndef f(x, r):\n    return os.path.realpath(x).startswith(r)\n"
        why = check.replace("    return", "    # lint-traps: the name is only shown, never opened\n    return")
        self.assertEqual(self.found("a.py", why), [])
        bare = check.replace("    return", "    # lint-traps:\n    return")
        self.assertEqual(self.found("b.py", bare), [(6, "realpath-contain")])
        self.assertEqual(self.found("tests/c.py", check), [])
        # Bug: a marker followed only by a form feed (or a vertical tab), which is no why, hid either rule's finding.
        for i, blank in enumerate(("\f", " \v")):
            mark = f"    # lint-traps:{blank}\n"
            self.assertEqual(self.found(f"ff{i}.py", check.replace("    return", mark + "    return")),
                             [(6, "realpath-contain")], f"marker {mark!r}")
            self.assertEqual(self.found(f"fs{i}.py", RAW.replace("    os.fsync", mark + "    os.fsync")),
                             [(6, "raw-fsync")], f"marker {mark!r}")
        # A why after a form feed is still a why.
        self.assertEqual(self.found("fw.py", why.replace("lint-traps: ", "lint-traps:\f")), [])

    def test_opt_out_marker_inside_a_string_hides_no_finding(self):
        # Bug: the opt-out was searched in raw lines, so a string that holds `# lint-traps: x` on the line above (or a
        # line of a triple-quoted string) hid a realpath-contain or raw-fsync finding with no comment at all.
        check = ("import os\n\n\ndef read(root, name):\n    p = os.path.realpath(os.path.join(root, name))\n"
                 "    label = \"# lint-traps: status\"\n    if p.startswith(root):\n        return open(p).read()\n"
                 "    return label\n")
        self.assertEqual(self.found("a.py", check), [(7, "realpath-contain")])
        raw = RAW.replace("    os.fsync", "    s = '''\n    # lint-traps: in a string'''\n    os.fsync")
        self.assertEqual(self.found("b.py", raw), [(7, "raw-fsync")])
        # A real comment after code on the line above still opts out.
        kept = check.replace("\"# lint-traps: status\"", "\"x\"  # lint-traps: the name is only shown")
        self.assertEqual(self.found("c.py", kept), [])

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
