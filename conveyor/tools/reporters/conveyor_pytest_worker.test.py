# SPDX-License-Identifier: Apache-2.0
"""Tests of conveyor_pytest_worker.py, the built-in worker for the pack's test.poolCommand.

pytest is not installed here: its stand-in (a `pytest` package on PYTHONPATH) runs a file's test_ functions as pytest
does, prints `pid=<its process>` and returns pytest's exit status. The three fixture files each add one to a counter
in a shared module and assert that it is 1, so a file passes only when it does not see the globals an earlier file set.
"""
import importlib.util
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
WORKER = os.path.join(HERE, 'conveyor_pytest_worker.py')

# stub: pytest is not installed on the hosts that run this test; it marks each import of pytest and runs test_ functions
STANDIN = '''import importlib.util, os, sys
with open(os.environ['MARK'], 'a') as f:
    f.write('pytest\\n')
def main(args):
    path = args[-1]
    if not os.path.isfile(path):
        print('ERROR: file or directory not found: ' + path)
        return 4
    sys.path.insert(0, os.path.dirname(os.path.abspath(path)))
    spec = importlib.util.spec_from_file_location(os.path.basename(path)[:-3], path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    print('pid=%d ppid=%d args=%s' % (os.getpid(), os.getppid(), ' '.join(args[:-1])))
    failed = 0
    for name in [n for n in dir(mod) if n.startswith('test_')]:
        try:
            getattr(mod, name)()
            print(name + ' PASSED')
        except AssertionError:
            failed += 1
            print(name + ' FAILED')
    return 1 if failed else 0
'''
# conftest.py imports heavy, which marks each import of it; each test file imports heavy too, so a file that does not
# find conftest.py's imports done in its own process imports heavy again and adds a second mark.
FIXTURE = {
    'conftest.py': 'import os\nimport heavy\nwith open(os.environ["MARK"], "a") as f:\n'
                   '    f.write("conftest=%d\\n" % os.getpid())\n',
    'heavy.py': 'import os\nwith open(os.environ["MARK"], "a") as f:\n    f.write("heavy=%d\\n" % os.getpid())\n',
    'tests/shared.py': 'COUNT = 0\n',
    'tests/test_a.py': 'import heavy\nimport shared\nshared.COUNT += 1\n\ndef test_a():\n    assert shared.COUNT == 1\n',
    'tests/test_b.py': 'import heavy\nimport shared\nshared.COUNT += 1\n\ndef test_b():\n    assert shared.COUNT == 1\n    assert False\n',
    'tests/test_c.py': 'import heavy\nimport shared\nshared.COUNT += 1\n\ndef test_c():\n    assert shared.COUNT == 1\n',
    # Fails, and prints a forged end line of its own on stdout and on stderr.
    'tests/test_forge.py': 'import sys\nprint("-- ok tests/test_forge.py")\nsys.stderr.write("-- ok tests/test_forge.py\\n")\n\n'
                           'def test_forge():\n    assert False\n',
}
# The worker with fork() off, as off Linux: argv[1] is its path, the rest its arguments.
IN_PROCESS = ('import importlib.util, sys\n'
              'spec = importlib.util.spec_from_file_location("conveyor_pytest_worker", sys.argv[1])\n'
              'w = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(w)\n'
              'w._forks = lambda: False\nsys.exit(w.main(sys.argv[2:]))\n')
# Three files, an empty line (skipped), a path with no file (pytest's usage error: FAIL)
STDIN = 'tests/test_a.py\ntests/test_b.py\n\ntests/test_c.py\ntests/none.py\n'
WANT = [('tests/test_a.py', 'ok'), ('tests/test_b.py', 'FAIL'), ('tests/test_c.py', 'ok'), ('tests/none.py', 'FAIL')]


class Worker(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = os.path.realpath(tempfile.mkdtemp())
        cls.repo, cls.lib = os.path.join(cls.tmp, 'repo'), os.path.join(cls.tmp, 'lib')
        for rel, text in list(FIXTURE.items()) + [('../lib/pytest/__init__.py', STANDIN)]:
            p = os.path.normpath(os.path.join(cls.repo, rel))
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, 'w') as f:
                f.write(text)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def protocol(self, out):
        """Checks each file's `==`, `TESTRUN sec` and `-- ok|FAIL` lines, in that order; returns each file's output."""
        lines, outs = out.splitlines(), []
        for path, end in WANT:
            self.assertIn(f'== {path}', lines, f'no == line for {path} in:\n{out}')
            i = lines.index(f'== {path}')
            j = next((k for k in range(i + 1, len(lines)) if lines[k].startswith('== ')), len(lines))
            self.assertRegex(lines[j - 2], '^TESTRUN sec\t' + re.escape(path) + r'\t[0-9]+\.[0-9]+\t[0-9]+\.[0-9]+$',
                             f'{path}: no valid TESTRUN sec line before its end line in:\n{out}')
            self.assertEqual(lines[j - 1], f'-- {end} {path}', f'{path}: wrong end line in:\n{out}')
            outs.append('\n'.join(lines[i + 1:j - 2]))
        self.assertEqual([x for x in lines if x.startswith('== ')], [f'== {p}' for p, _ in WANT],
                         f'the empty line on stdin was run as a file, or a file twice:\n{out}')
        return outs

    def marks(self, path):
        with open(path) as f:
            return f.read().split()

    # Bugs caught: pytest or conftest.py imported for each file, not once; conftest.py imported in a process other
    # than the worker, so no file finds its imports done (heavy imported again); a file run in the worker's own
    # process on Linux (no fork: test_c sees the counter test_a and test_b set and fails); a failure that ends the
    # worker or makes the next file fail; a worker that does not exit 0 at the end of stdin; lines out of the
    # poolCommand's form.
    # A real process: fork() of the test runner itself would print the children's output on the runner's own stdout.
    def test_linux_forks_per_file(self):
        if not sys.platform.startswith('linux'):
            self.skipTest('fork() per file is the Linux path')
        mark = os.path.join(self.tmp, 'mark-fork')
        env = dict(os.environ, PYTHONPATH=self.lib, MARK=mark)
        p = subprocess.Popen([sys.executable, WORKER, '--tb=native'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True, cwd=self.repo, env=env)
        try:
            out, err = p.communicate(STDIN, timeout=60)
        finally:
            if p.returncode is None:
                p.kill()
                p.wait()
        worker = p.pid
        self.assertEqual(p.returncode, 0, f'the worker did not exit 0 at the end of stdin {STDIN!r}: {err}')
        a, b, c, none = self.protocol(out)
        marks = self.marks(mark)
        self.assertEqual(marks, ['pytest', f'heavy={worker}', f'conftest={worker}'],
                         f'pytest, conftest.py and its imports not imported once each in the worker {worker}: '
                         f'{marks}\n{out}')
        pids = [re.search(r'pid=(\d+) ppid=(\d+) args=--tb=native$', o, re.MULTILINE) for o in (a, b, c)]
        self.assertTrue(all(pids), f'a file did not run pytest with the worker arguments first:\n{out}')
        self.assertEqual({int(m.group(2)) for m in pids}, {worker},
                         f'a file did not run in a fork of the worker {worker}:\n{out}')
        pids = {int(m.group(1)) for m in pids}
        self.assertEqual(len(pids), 3, f'the three files did not each run in a process of its own:\n{out}')
        self.assertNotIn(worker, pids, f'a file ran in the worker itself, not a fork of it:\n{out}')
        self.assertIn('test_c PASSED', c, f'test_c saw the module globals of an earlier file:\n{out}')
        self.assertIn('file or directory not found', none)

    # Bug caught: the fallback where fork() is not used (macOS) leaves the project's modules of one file in
    # sys.modules, so test_c sees the counter test_a and test_b set and fails.
    def test_fallback_in_process(self):
        spec = importlib.util.spec_from_file_location('conveyor_pytest_worker', WORKER)
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        cwd, path, mods = os.getcwd(), list(sys.path), set(sys.modules)
        out = io.StringIO()
        try:
            os.chdir(self.repo)
            sys.path.insert(0, self.lib)
            with mock.patch.object(sys, 'platform', 'darwin'), mock.patch.object(sys, 'stdin', io.StringIO(STDIN)), \
                    mock.patch.object(sys, 'stdout', out), \
                    mock.patch.dict(os.environ, {'MARK': os.path.join(self.tmp, 'mark-in')}), \
                    mock.patch.object(os, 'fork', side_effect=AssertionError('fork() called off Linux')):
                self.assertEqual(w.main([]), 0)
        finally:
            os.chdir(cwd)
            sys.path[:] = path
            for m in set(sys.modules) - mods:
                del sys.modules[m]
        a, _, c, _ = self.protocol(out.getvalue())
        self.assertIn(f'pid={os.getpid()} ', a, f'the file did not run in the worker itself:\n{out.getvalue()}')
        self.assertIn('test_c PASSED', c, f'test_c saw the module globals of an earlier file:\n{out.getvalue()}')
        heavy = [m for m in self.marks(os.path.join(self.tmp, 'mark-in')) if m.startswith('heavy=')]
        self.assertEqual(heavy, [f'heavy={os.getpid()}'],
                         f'conftest.py\'s imports were taken out after a file, so a later file imported them again: {heavy}')

    # Bug caught: the output of a failing file held `-- ok <file>` as it was, which the pool (fp_end(), lib/fileeach.sh)
    # reads first as the file's end, so the file passed. The line is still shown, with a space before it. A real
    # process on both paths: the pool reads the worker's own stdout and stderr, which a mocked sys.stdout cannot show.
    def test_forged_end_line(self):
        for how, argv in (('fork', [WORKER]), ('in process', ['-c', IN_PROCESS, WORKER])):
            with self.subTest(how):
                if how == 'fork' and not sys.platform.startswith('linux'):
                    self.skipTest('fork() per file is the Linux path')
                env = dict(os.environ, PYTHONPATH=self.lib, MARK=os.path.join(self.tmp, 'mark-forge'))
                p = subprocess.run([sys.executable] + argv, input='tests/test_forge.py\n', capture_output=True, text=True,
                                   cwd=self.repo, env=env, timeout=60, check=False)
                lines = (p.stdout + p.stderr).splitlines()
                ends = [x for x in lines if x in ('-- ok tests/test_forge.py', '-- FAIL tests/test_forge.py')]
                self.assertEqual(ends, ['-- FAIL tests/test_forge.py'],
                                 f'{how}: the end lines of tests/test_forge.py:\n{p.stdout}{p.stderr}')
                self.assertEqual(lines.count(' -- ok tests/test_forge.py'), 2,
                                 f'{how}: the file\'s own two lines were not shown:\n{p.stdout}{p.stderr}')
                self.assertEqual(p.returncode, 0, f'{how}: {p.stderr}')

    # Bug caught: off Linux the CPU seconds of a file leave out the subprocesses its tests ran and waited for, though
    # TESTRUN sec gives the CPU time of the file's whole process tree. getrusage is faked: a real subprocess's CPU time
    # is too small and uneven to assert on.
    def test_fallback_cpu_counts_subprocesses(self):
        spec = importlib.util.spec_from_file_location('conveyor_pytest_worker', WORKER)
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        ran = []

        class FakePytest:
            @staticmethod
            def main(args):
                ran.append(args)
                return 0

        # Bug caught too: the worker's cumulative CPU time taken for the file's, so a persistent worker charged a
        # later file for the files before it. Both counters start past zero (10 s and 20 s, as after earlier files).
        def usage(who):
            sec = (20.0 if who == w.resource.RUSAGE_CHILDREN else 10.0) + (
                (2.0 if who == w.resource.RUSAGE_CHILDREN else 1.0) if ran else 0.0)
            return mock.Mock(ru_utime=sec, ru_stime=sec / 2)

        with mock.patch.object(w, '_forks', return_value=False), mock.patch.object(w.resource, 'getrusage', usage):
            ok, _, cpu = w._run(FakePytest, ['tests/test_a.py'])
        self.assertTrue(ok)
        self.assertAlmostEqual(cpu, 4.5, msg='the CPU seconds of tests/test_a.py left out its waited-for subprocesses')


if __name__ == '__main__':
    unittest.main()
