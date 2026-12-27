# SPDX-License-Identifier: Apache-2.0
"""Tests of conveyor_pytest_worker.py, the built-in worker for the pack's test.poolCommand.

pytest is not installed here: its stand-in (a `pytest` package on PYTHONPATH) runs a file's test_ functions as pytest
does, prints `pid=<its process>` and returns pytest's exit status. The three fixture files each add one to a counter
in a shared module and assert that it is 1, so a file passes only when it does not see the globals an earlier file set.
"""
import hashlib
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
WORKER = os.path.join(HERE, 'conveyor_pytest_worker.py')

# stub: pytest is not installed on the hosts that run this test; it marks each import of pytest, validates plugins'
# pytest_* hook signatures by parameter name as pluggy does, and runs test_ functions
STANDIN = '''import importlib.util, inspect, os, sys
with open(os.environ['MARK'], 'a') as f:
    f.write('pytest\\n')
class Report:
    def __init__(self, failed=True):
        self.failed = failed
def _hooks(plugins):
    out = []
    for p in plugins:
        for name in dir(p):
            if not name.startswith('pytest_'):
                continue
            fn = getattr(p, name)
            if not callable(fn):
                continue
            if name != 'pytest_runtest_logreport':
                raise TypeError('unknown pytest hook: ' + name)
            params = list(inspect.signature(fn).parameters.values())
            if any(x.kind not in (inspect.Parameter.POSITIONAL_OR_KEYWORD, inspect.Parameter.KEYWORD_ONLY)
                   or x.name not in ('report',) for x in params):
                raise TypeError('bad hook signature for ' + name)
            out.append((fn, [x.name for x in params]))
    return out
def main(args, plugins=()):
    hooks = _hooks(plugins)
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
            for fn, names in hooks:
                fn(**{k: Report(False) for k in names})
        except AssertionError:
            failed += 1
            print(name + ' FAILED')
            # As pytest/pluggy calls a plugin's hook by parameter name with the failed report of a case.
            for fn, names in hooks:
                fn(**{k: Report(True) for k in names})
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
    # A passing case (must not make the mark), a failed case, then one that passes only when the failure made the mark.
    'tests/test_red.py': 'import os\n\ndef test_0_passes_without_red():\n'
                         '    assert not os.path.exists(os.environ["CONVEYOR_TEST_RED"])\n\n'
                         'def test_a_fails():\n    assert False\n\n'
                         'def test_b_sees_red():\n    assert os.path.exists(os.environ["CONVEYOR_TEST_RED"])\n',
}
# The worker with fork() off, as off Linux: argv[1] is its path, the rest its arguments. A script file, not `-c`:
# the worker starts its command line again for its child, and before Python 3.10 it has only sys.argv to start.
IN_PROCESS = ('import importlib.util, sys\n'
              'spec = importlib.util.spec_from_file_location("conveyor_pytest_worker", sys.argv[1])\n'
              'w = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(w)\n'
              'w._forks = lambda: False\nsys.exit(w.main(sys.argv[2:]))\n')
# The worker as Python 3.9 runs it, which has no sys.orig_argv: argv[1] is its path, the rest its arguments.
NO_ORIG_ARGV = ('import importlib.util, sys\n'
                'if hasattr(sys, "orig_argv"):\n    del sys.orig_argv\n'
                'spec = importlib.util.spec_from_file_location("conveyor_pytest_worker", sys.argv[1])\n'
                'w = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(w)\nsys.exit(w.main(sys.argv[2:]))\n')
# Three files, an empty line (skipped), a path with no file (pytest's usage error: FAIL)
STDIN = 'tests/test_a.py\ntests/test_b.py\n\ntests/test_c.py\ntests/none.py\n'
WANT = [('tests/test_a.py', 'ok'), ('tests/test_b.py', 'FAIL'), ('tests/test_c.py', 'ok'), ('tests/none.py', 'FAIL')]


class Reporter(unittest.TestCase):
    def test_teardown_failure_replaces_pass_with_all_phase_times_and_excludes_skips(self):
        spec = importlib.util.spec_from_file_location('conveyor_pytest', Path(HERE) / 'conveyor_pytest.py')
        reporter = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(reporter)
        with tempfile.TemporaryDirectory() as log, mock.patch.dict(os.environ, CONVEYOR_TEST_LOG=log):
            results = Path(log) / 'results'
            key = hashlib.sha1(b'test_a.py\tgroup::a').hexdigest()
            for name, outcome in [('group::a', 'ok'), ('skip', 'skip'), ('group::a', 'fail')]:
                nodeid = 'test_a.py::' + name
                for phase, duration in [('setup', 0.125), ('call', 0.5), ('teardown', 0.25)]:
                    reporter.pytest_runtest_logreport(mock.Mock(
                        nodeid=nodeid, when=phase, duration=duration,
                        failed=phase == 'teardown' and outcome == 'fail',
                        skipped=phase == 'call' and outcome == 'skip'))
                reporter.pytest_runtest_logfinish(nodeid, None)
                self.assertEqual(list(results.iterdir()), [results / key])
                if outcome != 'skip':
                    line = (results / key).read_text()
                    self.assertTrue(line.endswith('\n'))
                    self.assertEqual(json.loads(line), {
                        'file': 'test_a.py', 'case': name, 'result': outcome, 'sec': 0.875})
            self.assertTrue((Path(log) / 'cases' / 'failed' / key).is_file())
            self.assertFalse((Path(log) / 'cases' / 'ok' / key).exists())


class Worker(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The red mark of the run this test file is in (a pool worker's): a worker under test must not make it.
        cls.outer_red = os.environ.pop('CONVEYOR_TEST_RED', None)
        cls.tmp = os.path.realpath(tempfile.mkdtemp())
        cls.repo, cls.lib = os.path.join(cls.tmp, 'repo'), os.path.join(cls.tmp, 'lib')
        cls.in_process, cls.no_orig_argv = os.path.join(cls.tmp, 'in_process.py'), os.path.join(cls.tmp, 'no_orig.py')
        for rel, text in list(FIXTURE.items()) + [('../lib/pytest/__init__.py', STANDIN), ('../in_process.py', IN_PROCESS),
                                                  ('../no_orig.py', NO_ORIG_ARGV)]:
            p = os.path.normpath(os.path.join(cls.repo, rel))
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, 'w') as f:
                f.write(text)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)
        if cls.outer_red is not None:
            os.environ['CONVEYOR_TEST_RED'] = cls.outer_red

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
        self.assertEqual(p.returncode, 0, f'the worker did not exit 0 at the end of stdin {STDIN!r}: {err}')
        a, b, c, none = self.protocol(out)
        # The guard the pool starts (p.pid) runs no project code: the worker is its child, the files' common parent.
        worker = re.search(r'ppid=(\d+)', a)
        self.assertTrue(worker, f'tests/test_a.py did not print its parent:\n{out}')
        worker = int(worker.group(1))
        self.assertNotEqual(worker, p.pid, f'the files ran in forks of the guard, not of its child:\n{out}')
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
        # The result stream is the worker's descriptor 1 (not the sys.stdout object, which project code shares), so
        # descriptor 1 is a file here while main() runs.
        sys.stdout.flush()
        with tempfile.TemporaryFile() as f:
            saved = os.dup(1)
            try:
                os.dup2(f.fileno(), 1)
                os.chdir(self.repo)
                sys.path.insert(0, self.lib)
                with mock.patch.object(sys, 'platform', 'darwin'), mock.patch.object(sys, 'stdin', io.StringIO(STDIN)), \
                        mock.patch.dict(os.environ, {'MARK': os.path.join(self.tmp, 'mark-in')}), \
                        mock.patch.object(os, 'fork', side_effect=AssertionError('fork() called off Linux')):
                    code = w._serve([])
            finally:
                sys.stdout.flush()
                os.dup2(saved, 1)
                os.close(saved)
                os.chdir(cwd)
                sys.path[:] = path
                for m in set(sys.modules) - mods:
                    del sys.modules[m]
            f.seek(0)
            out = f.read().decode()
        self.assertEqual(code, 0, out)
        a, _, c, _ = self.protocol(out)
        self.assertIn(f'pid={os.getpid()} ', a, f'the file did not run in the worker itself:\n{out}')
        self.assertIn('test_c PASSED', c, f'test_c saw the module globals of an earlier file:\n{out}')
        heavy = [m for m in self.marks(os.path.join(self.tmp, 'mark-in')) if m.startswith('heavy=')]
        self.assertEqual(heavy, [f'heavy={os.getpid()}'],
                         f'conftest.py\'s imports were taken out after a file, so a later file imported them again: {heavy}')

    # Bug caught: the output of a failing file held `-- ok <file>` as it was, which the pool (fp_end(), lib/fileeach.sh)
    # reads first as the file's end, so the file passed. The line is still shown, with a space before it. A real
    # process on both paths: the pool reads the worker's own stdout and stderr, which a mocked sys.stdout cannot show.
    def test_forged_end_line(self):
        for how, argv in (('fork', [WORKER]), ('in process', [self.in_process, WORKER])):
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

    # Bug caught: the worker imported the root's conftest.py with the result stream as its stdout and stderr, so a
    # forged `-- ok <file>` it printed reached the stream as it was, before the file's own end line, and the pool
    # (fp_end(), lib/fileeach.sh) read it as that file's end: a failing file passed. A real process on both paths, as
    # above: the pool reads the worker's own descriptors 1 and 2, which a mocked sys.stdout cannot show.
    def test_conftest_cannot_forge_end_line(self):
        repo = os.path.join(self.tmp, 'repo-conftest')
        forged = '-- ok tests/test_b.py'
        for rel, text in (('conftest.py', (f'import os, sys\nprint({forged!r})\nsys.stderr.write({forged!r} + "\\n")\n'
                                           f'os.write(1, {forged!r}.encode() + b"\\n")\n')),
                          ('tests/test_b.py', 'def test_b():\n    assert False\n')):
            os.makedirs(os.path.dirname(os.path.join(repo, rel)), exist_ok=True)
            with open(os.path.join(repo, rel), 'w') as f:
                f.write(text)
        for how, argv in (('fork', [WORKER]), ('in process', [self.in_process, WORKER])):
            with self.subTest(how):
                if how == 'fork' and not sys.platform.startswith('linux'):
                    self.skipTest('fork() per file is the Linux path')
                env = dict(os.environ, PYTHONPATH=self.lib, MARK=os.path.join(self.tmp, 'mark-conftest'))
                p = subprocess.run([sys.executable] + argv, input='tests/test_b.py\n', capture_output=True, text=True,
                                   cwd=repo, env=env, timeout=60, check=False)
                lines = (p.stdout + p.stderr).splitlines()
                self.assertEqual([x for x in lines if x in (forged, '-- FAIL tests/test_b.py')], ['-- FAIL tests/test_b.py'],
                                 f'{how}: the end lines of tests/test_b.py:\n{p.stdout}{p.stderr}')
                self.assertEqual(lines.count(' ' + forged), 3,
                                 f'{how}: conftest.py\'s three lines were not shown:\n{p.stdout}{p.stderr}')
                self.assertEqual(p.returncode, 0, f'{how}: {p.stderr}')

    # Bugs caught: project code that wrote `-- ok <file>` to each descriptor it held put an unescaped end line in the
    # stream before the file's real `-- FAIL`, so the pool (fp_end(), lib/fileeach.sh) passed the failing file. It
    # could, as a file's fork kept the worker's saved stderr, and as the root's conftest.py (both paths) and a file off
    # Linux ran in the process that held the saved stdout and stderr. A real process on both paths: the descriptors
    # are those of the worker as started by the pool.
    def test_project_code_holds_no_stream_descriptor(self):
        repo = os.path.join(self.tmp, 'repo-fds')
        forged = '-- ok tests/test_b.py'
        every = ('import os\nfor fd in range(256):\n    try:\n'
                 f'        os.write(fd, {forged!r}.encode() + b"\\n")\n    except OSError:\n        pass\n')
        os.makedirs(os.path.join(repo, 'tests'), exist_ok=True)
        for rel, text in (('conftest.py', every), ('tests/test_b.py', every + '\ndef test_b():\n    assert False\n')):
            with open(os.path.join(repo, rel), 'w') as f:
                f.write(text)
        for how, argv in (('fork', [WORKER]), ('in process', [self.in_process, WORKER])):
            with self.subTest(how):
                if how == 'fork' and not sys.platform.startswith('linux'):
                    self.skipTest('fork() per file is the Linux path')
                env = dict(os.environ, PYTHONPATH=self.lib, MARK=os.path.join(self.tmp, 'mark-fds'))
                p = subprocess.run([sys.executable] + argv, input='tests/test_b.py\n', capture_output=True, text=True,
                                   cwd=repo, env=env, timeout=60, check=False)
                lines = (p.stdout + p.stderr).splitlines()
                self.assertEqual([x for x in lines if x in (forged, '-- FAIL tests/test_b.py')],
                                 ['-- FAIL tests/test_b.py'],
                                 f'{how}: conftest.py and tests/test_b.py, which write {forged!r} to each descriptor '
                                 f'they hold: the end lines:\n{p.stdout}{p.stderr}')
                self.assertEqual(p.returncode, 0, f'{how}: {p.stderr}')

    # Bug caught: what project code writes to descriptors 1 and 2 after a file's run (a thread a test left running)
    # was not copied out before that file's end line, so it showed after the end line, as the next file's output, or
    # went straight to the result stream, where its `-- ok <file>` was read as the file's end. _run is faked: it
    # writes as such a thread would, outside the file's relayed pipe, so the timing is not left to a real thread.
    def test_output_after_a_file_shows_before_its_end(self):
        spec = importlib.util.spec_from_file_location('conveyor_pytest_worker', WORKER)
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)

        def run(pytest, args, res=1, hide=()):
            os.write(1, f'-- ok {args[-1]}\n'.encode())
            return False, 0.0, 0.0

        sys.stdout.flush()
        with tempfile.TemporaryFile() as f:
            saved = os.dup(1)
            try:
                os.dup2(f.fileno(), 1)
                with mock.patch.dict(sys.modules, {'pytest': mock.Mock()}), mock.patch.object(w, '_run', run), \
                        mock.patch.object(w, '_conftest', lambda: None), \
                        mock.patch.object(sys, 'stdin', io.StringIO('tests/a.py\ntests/b.py\n')):
                    code = w._serve([])
            finally:
                os.dup2(saved, 1)
                os.close(saved)
            f.seek(0)
            out = f.read().decode()
        self.assertEqual(code, 0, out)
        want = []
        for path in ('tests/a.py', 'tests/b.py'):
            want += [f'== {path}', f' -- ok {path}', f'TESTRUN sec\t{path}\t0.000\t0.000', f'-- FAIL {path}']
        self.assertEqual(out.splitlines(), want, 'each file\'s run wrote `-- ok <file>` to descriptor 1 outside its '
                                                 'pipe: the result stream')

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

    # Bug caught: the guard (_guard()) kept a line of its child that has no key, or a line's text before the key, as it
    # was, so an end line that project code wrote reached the result stream; or it cut a worker line that came after
    # a file's last output with no newline. Empty input, two keyed lines, and a part line left for the next read.
    def test_guard_keeps_only_keyed_lines(self):
        spec = importlib.util.spec_from_file_location('conveyor_pytest_worker', WORKER)
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        key = b'k' * 32
        self.assertEqual(w._escaped(b'', b'', key), (b'', b''))
        data = (b'-- ok tests/b.py\n-- FAIL tests/b.py' + key + b'TESTRUN sec\ttests/b.py\t0.1\t0.1\n' +
                key + b'-- FAIL tests/b.py\n' + b'-- ok tests/b.py' + key)
        self.assertEqual(w._escaped(b'', data, key),
                         (b' -- ok tests/b.py\n -- FAIL tests/b.pyTESTRUN sec\ttests/b.py\t0.1\t0.1\n-- FAIL tests/b.py\n',
                          b'-- ok tests/b.py' + key), f'the guard\'s lines of {data!r}')

    # Bug caught: the worker in the guard's child ran with a key it could not read whole (none, or cut short), so its
    # own lines had no key or a wrong one, and the guard escaped each end line: every file failed with no reason shown.
    def test_child_refuses_a_bad_key(self):
        spec = importlib.util.spec_from_file_location('conveyor_pytest_worker', WORKER)
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        for key in (b'', b'k' * 31, b'k' * 33):
            with self.subTest(key=key):
                r, kw = os.pipe()
                os.write(kw, key)
                os.close(kw)
                err = io.StringIO()
                with mock.patch.dict(os.environ, {w._KEY: str(r)}), mock.patch.object(sys, 'stderr', err), \
                        mock.patch.object(w, '_serve', side_effect=AssertionError('_serve ran')):
                    code = w.main([])
                self.assertEqual(code, 1, f'key {key!r}')
                self.assertIn(f'the key from descriptor {r} is {len(key)} bytes', err.getvalue())

    # Bug caught: on Python 3.9, which has no sys.orig_argv, the guard raised AttributeError as it started its child,
    # so the pool failed each file with no run. A real process: the guard starts its child from its own command line.
    def test_guard_starts_without_orig_argv(self):
        env = dict(os.environ, PYTHONPATH=self.lib, MARK=os.path.join(self.tmp, 'mark-noorig'))
        p = subprocess.run([sys.executable, self.no_orig_argv, WORKER], input='tests/test_a.py\ntests/test_b.py\n',
                           capture_output=True, text=True, cwd=self.repo, env=env, timeout=60, check=False)
        ends = [x for x in p.stdout.splitlines() if x.startswith(('-- ok ', '-- FAIL '))]
        self.assertEqual(ends, ['-- ok tests/test_a.py', '-- FAIL tests/test_b.py'],
                         f'the worker with no sys.orig_argv, on tests/test_a.py and tests/test_b.py:\n{p.stdout}{p.stderr}')
        self.assertEqual(p.returncode, 0, p.stderr)

    # Bug caught: the worker never made its CONVEYOR_TEST_RED mark, or _Red's pytest_runtest_logreport hook used a
    # parameter name pluggy would reject or made the mark on a passing case. STANDIN enforces pluggy's hook-name and
    # keyword-argument (`report=`) contract so a misnamed parameter fails plugin registration. test_0_passes_without_red
    # passes only while the mark is absent; test_b_sees_red passes only once test_a_fails made it. A real process, as
    # the pool starts the worker (the guard, then the fork for the file on Linux).
    def test_failed_case_makes_the_red_mark_while_its_file_runs(self):
        red = os.path.join(self.tmp, 'w.red')
        env = dict(os.environ, PYTHONPATH=self.lib, MARK=os.path.join(self.tmp, 'mark-red'), CONVEYOR_TEST_RED=red)
        p = subprocess.run([sys.executable, WORKER], input='tests/test_red.py\n', capture_output=True, text=True,
                           cwd=self.repo, env=env, timeout=60, check=False)
        self.assertTrue(os.path.exists(red), f'no red mark was made:\n{p.stdout}{p.stderr}')
        self.assertIn('test_0_passes_without_red PASSED', p.stdout, f'a passing case saw the red mark:\n{p.stdout}')
        self.assertIn('test_b_sees_red PASSED', p.stdout, f'the mark was not made as the case failed:\n{p.stdout}')
        self.assertIn('-- FAIL tests/test_red.py', p.stdout.splitlines(), p.stdout)


if __name__ == '__main__':
    unittest.main()
