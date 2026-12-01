# SPDX-License-Identifier: Apache-2.0
"""Cases of bench/swe_harness.py, its main() called in this process: the task list and a grade's class, tests, the
reference fix's size and the patch's measures (lintClean, provesFix, clean), with no text of a reference fix or hidden
test left on disk, and the dataset lock against a trial. Stand-ins: the datasets and swebench modules (sys.modules), the
official harness's run_evaluation and Docker (subprocess.run answers them; a container is a copy of the case's base
repository, its commands run on this machine). git, ruff (as the module `python -m ruff` finds) and a task's test
command are the real ones."""
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.dirname(HERE)
spec = importlib.util.spec_from_file_location('swe_harness', os.path.join(HERE, 'swe_harness.py'))
H = importlib.util.module_from_spec(spec)
spec.loader.exec_module(H)

REAL_RUN, REAL_RMTREE, REAL_FLOCK = subprocess.run, shutil.rmtree, fcntl.flock
ENV = 'source /opt/miniconda3/bin/activate && conda activate testbed'
# Task o__p-1 has the hidden tests t1 and t2 (fail to pass) and t3 and t4 (pass to pass), and a reference fix of one code
# file (lib/x.py: 1 line added, 1 removed) and one test file (tests/test_x.py: 2 added). The reference fix's text holds
# REFFIX and the hidden tests' HIDDENTEST. Task o__p-2 is a second row with one hidden test, t1.
FIX = ('diff --git a/lib/x.py b/lib/x.py\n--- a/lib/x.py\n+++ b/lib/x.py\n@@ -1,2 +1,2 @@\n keep\n-REFFIX-old\n+REFFIX-new\n'
       'diff --git a/tests/test_x.py b/tests/test_x.py\n--- a/tests/test_x.py\n+++ b/tests/test_x.py\n@@ -1 +1,3 @@\n keep\n+REFFIX-test\n+REFFIX-test\n')
ROWS = [{'instance_id': 'o__p-1', 'repo': 'o/p', 'version': '1', 'base_commit': 'c1', 'problem_statement': 'issue 1', 'patch': FIX,
         'test_patch': 'HIDDENTEST-1', 'FAIL_TO_PASS': json.dumps(['t1', 't2']), 'PASS_TO_PASS': json.dumps(['t3', 't4'])},
        {'instance_id': 'o__p-2', 'repo': 'o/p', 'version': '1', 'base_commit': 'c2', 'problem_statement': 'issue 2', 'patch': 'REFFIX-2',
         'test_patch': 'HIDDENTEST-2', 'FAIL_TO_PASS': json.dumps(['t1']), 'PASS_TO_PASS': '[]'}]
ALL = ['t1', 't2', 't3', 't4']
# A patch that fixes the code file as the reference fix does (2 code lines), the base of the grade cases.
PATCH = 'diff --git a/lib/x.py b/lib/x.py\n--- a/lib/x.py\n+++ b/lib/x.py\n@@ -1,2 +1,2 @@\n keep\n-# old\n+# new\n'
UNUSED = 'import os\n\n\ndef f():\n    return os.getcwd()\n'
UNUSED_JSON = 'import os\nimport json\n\n\ndef f():\n    return os.getcwd()\n'
TESTPY = 'import sys\nsys.path.insert(0, "lib")\nimport x\nassert x.f() %s\n'
BUSY = 'conveyor: a SWE-bench trial, grade or task list read on this machine uses the dataset'


# A JSON value with each bool marked as one, so a comparison holds true apart from 1 and false apart from 0 (Python's
# True == 1, where the result's JSON, as jq reads it, keeps them apart); a number stays a number (2 == 2.0, as in jq).
def typed(v):
    if isinstance(v, bool):
        return ('bool', v)
    if isinstance(v, dict):
        return {k: typed(x) for k, x in v.items()}
    if isinstance(v, list):
        return [typed(x) for x in v]
    return v


# A patch of those lines (git diff text), each ended with a newline.
def diff(*lines):
    return ''.join(line + '\n' for line in lines)


# A patch that renames lib/x.py to lib/y.py (git diff text, with rename detection as the trial's diff makes it), with
# one hunk from line 1: <old> lines of the base's file and <new> of the patch's, given as the hunk's lines.
def renamed(old, new, *hunk):
    return diff('diff --git a/lib/x.py b/lib/y.py', 'similarity index 80%', 'rename from lib/x.py', 'rename to lib/y.py',
                '--- a/lib/x.py', '+++ b/lib/y.py', f'@@ -1,{old} +1,{new} @@', *hunk)


class Harness(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The one file fixture: ruff as `python -m ruff` finds it on PYTHONPATH, the ruff on PATH.
        cls.root = tempfile.mkdtemp(prefix='swe-harness-test-')
        os.makedirs(os.path.join(cls.root, 'mods', 'ruff'))
        with open(os.path.join(cls.root, 'mods', 'ruff', '__main__.py'), 'w') as f:
            f.write('import os, sys\nos.execvp("ruff", ["ruff"] + sys.argv[1:])\n')

    @classmethod
    def tearDownClass(cls):
        REAL_RMTREE(cls.root, ignore_errors=True)

    def setUp(self):
        self.c = tempfile.mkdtemp(dir=self.root)
        for d in ('tmp', 'home'):
            os.makedirs(os.path.join(self.c, d))
        self.reads, self.passed, self.patch, self.on_evaluate, self.trial = 0, ALL, None, None, None
        home = os.path.join(self.c, 'home')
        # HF_DATASETS_CACHE: a cache the harness must not use (private_cache() drops it), so a row kept there is a leak.
        env = {'PYTHONPATH': os.path.join(self.root, 'mods'), 'PYTHONDONTWRITEBYTECODE': '1', 'HOME': home,
               'XDG_CONFIG_HOME': os.path.join(home, '.config'), 'HF_HOME': os.path.join(home, 'hf'),
               'HF_DATASETS_CACHE': os.path.join(home, 'hf', 'ds'), 'TMPDIR': os.path.join(self.c, 'tmp')}
        datasets = types.ModuleType('datasets')
        datasets.load_dataset = self.load_dataset
        swebench, harness, constants = (types.ModuleType(n) for n in ('swebench', 'swebench.harness', 'swebench.harness.constants'))
        # The stand-in task's test command is python3, which runs a test file as a script.
        constants.MAP_REPO_VERSION_TO_SPECS = {'o/p': {'1': {'test_cmd': 'python3'}}}
        for p in (mock.patch.dict(os.environ, env), mock.patch.object(tempfile, 'tempdir', env['TMPDIR']),
                  mock.patch.dict(sys.modules, {'datasets': datasets, 'swebench': swebench, 'swebench.harness': harness,
                                                'swebench.harness.constants': constants}),
                  mock.patch('subprocess.run', side_effect=self.answer)):
            p.start()
            self.addCleanup(p.stop)
        # main() sets SIGTERM and SIGHUP: each is put back for the next case.
        for s in (signal.SIGTERM, signal.SIGHUP):
            self.addCleanup(signal.signal, s, signal.getsignal(s))

    # assertEqual of a result's JSON values, a bool never equal to a number (typed).
    def same(self, got, want, msg):
        self.assertEqual(typed(got), typed(want), msg)

    # The stand-in load_dataset keeps its download in the cache it is given, as the real one does.
    def load_dataset(self, name, split, revision):
        self.reads += 1
        d = os.path.join(os.environ.get('HF_DATASETS_CACHE') or os.path.join(os.environ['HF_HOME'], 'datasets'), name)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, revision + '.json'), 'w') as f:
            f.write(json.dumps(ROWS))
        return [dict(r) for r in ROWS]

    def answer(self, args, *a, **kw):
        if args[:3] == [sys.executable, '-m', 'swebench.harness.run_evaluation']:
            return self.evaluate(args, kw['cwd'])
        if args[0] == 'docker':
            return self.docker(args, kw)
        return REAL_RUN(args, *a, **kw)

    # The official harness: it passes the tests in self.passed, and resolves the task only from a .jsonl file of that
    # one row and the patch given; it writes its report and the instance's report as the official one does.
    def evaluate(self, args, cwd):
        if self.on_evaluate:
            self.on_evaluate()
        a = dict(zip(args[3::2], args[4::2]))
        i, raw = a['--instance_ids'], a['--dataset_name']
        with open(raw) as f:
            rows = [json.loads(line) for line in f]
        with open(a['--predictions_path']) as f, open(self.patch) as p:
            given = json.loads(f.read())['model_patch'] == p.read()

        def part(k):
            n = json.loads(rows[0][k])
            return {'success': [t for t in n if t in self.passed], 'failure': [t for t in n if t not in self.passed]}
        st = {'FAIL_TO_PASS': part('FAIL_TO_PASS'), 'PASS_TO_PASS': part('PASS_TO_PASS')}
        ok = (raw.endswith('.jsonl') and [r['instance_id'] for r in rows] == [i] and given
              and not st['FAIL_TO_PASS']['failure'] and not st['PASS_TO_PASS']['failure'])
        with open(os.path.join(cwd, f"conveyor.{a['--run_id']}.json"), 'w') as f:
            f.write(json.dumps({'resolved_ids': [i] if ok else []}))
        d = os.path.join(cwd, 'logs', 'run_evaluation', a['--run_id'], 'conveyor', i)
        os.makedirs(d)
        with open(os.path.join(d, 'report.json'), 'w') as f:
            f.write(json.dumps({i: {'resolved': ok, 'tests_status': st}}))
        return subprocess.CompletedProcess(args, 0, '', '')

    # Docker: a container is a copy of $C/base in $C/box (/testbed), the patch copied in is $C/box.patch, and a command
    # runs on this machine in $C/box, with the conda commands that start the task's environment doing nothing. With
    # $C/nodocker, no container starts.
    def docker(self, args, kw):
        box, rc = os.path.join(self.c, 'box'), 0
        if args[1] == 'run':
            if os.path.exists(os.path.join(self.c, 'nodocker')):
                rc = 1
            else:
                REAL_RMTREE(box, ignore_errors=True)
                shutil.copytree(os.path.join(self.c, 'base'), box)
        elif args[1] == 'cp' and ':/testbed/' in args[2]:
            try:
                shutil.copy(os.path.join(box, args[2].split(':/testbed/', 1)[1]), args[3])
            except OSError:
                rc = 1
        elif args[1] == 'cp':
            shutil.copy(args[2], box + '.patch')
        elif args[1] == 'exec':
            cmd = 'source() { :; }; conda() { :; }; ' + args[-1].replace('/tmp/conveyor.patch', box + '.patch')
            return REAL_RUN(['bash', '-c', cmd], cwd=box, capture_output=True, text=True, timeout=kw.get('timeout'))
        elif args[1] == 'rm':
            REAL_RMTREE(box, ignore_errors=True)
        else:
            rc = 1
        return subprocess.CompletedProcess(args, rc, '', '')

    def git(self, *a):
        REAL_RUN(['git', *a], check=True, capture_output=True)

    # The base commit's files, in the repository $C/base.
    def base(self, files):
        b = os.path.join(self.c, 'base')
        REAL_RMTREE(b, ignore_errors=True)
        self.write(b, files)
        self.git('-C', b, 'init', '-q')
        self.git('-C', b, 'add', '-A')
        self.git('-C', b, '-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-q', '-m', 'base')

    def write(self, folder, files):
        for p, text in files.items():
            os.makedirs(os.path.dirname(os.path.join(folder, p)), exist_ok=True)
            with open(os.path.join(folder, p), 'w') as f:
                f.write(text)

    def main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = H.main(list(argv))
        return rc, out.getvalue(), err.getvalue()

    # Grades the patch text with the tests <passed> passing, through main(); the result as JSON. A case that made no base
    # repository grades against the default one (lib/x.py of PATCH), made here so a case that grades nothing makes none.
    def grade(self, patch, passed=ALL, task='o__p-1'):
        if not os.path.isdir(os.path.join(self.c, 'base')):
            self.base({'lib/x.py': 'keep\n# old\n'})
        self.passed, self.patch = passed, os.path.join(self.c, 'patch')
        with open(self.patch, 'w') as f:
            f.write(patch)
        rc, out, err = self.main('grade', 'o/ds', 'rev1', task, self.patch, os.path.join(self.c, 'grade'), 'r1')
        self.assertEqual(rc, 0, f'grade o/ds rev1 {task} failed: {out} {err}')
        return json.loads(out)

    # Grades the change of those files of the base repository (git's own diff, a new file too), every test passing.
    def grade_files(self, files):
        w = os.path.join(self.c, 'work')
        shutil.copytree(os.path.join(self.c, 'base'), w)
        self.write(w, files)
        self.git('-C', w, 'add', '-A', '-N')
        diff = REAL_RUN(['git', '-C', w, 'diff', '--src-prefix=a/', '--dst-prefix=b/'], check=True, capture_output=True, text=True)
        return self.grade(diff.stdout)

    # Each file under the case's folder that holds text of a reference fix or a hidden test.
    def leaks(self):
        found = []
        for d, _, names in os.walk(self.c):
            for n in names:
                with open(os.path.join(d, n), 'rb') as f:
                    text = f.read()
                if b'REFFIX' in text or b'HIDDENTEST' in text:
                    found.append(os.path.join(d, n))
        return found

    # Project A's trial: the real swe_trial of bench/swe_arms.sh (its work, swe_trialrun, a stand-in that holds until
    # release(), or 30 s at most, and then adds trial to $C/order), once it holds the dataset lock. It runs in bash, as
    # the lock is only seen to hold between two processes and a trial's lock is bash's flock on the file the harness
    # locks. The 30 s end lets a harness that waits for the lock where it must not fail its case, not hang it.
    def hold_trial(self):
        fifo, err = os.path.join(self.c, 'go'), os.path.join(self.c, 'trial.err')
        os.mkfifo(fifo)
        script = ('. "$HERE/bench/swe.sh" || exit 9\n'
                  'swe_trialrun() { exec {r}<>"$FIFO"; echo held; read -r -t 30 _ <&"$r"; echo trial >> "$ORDER"; }\nswe_trial\n')
        env = dict(os.environ, HERE=SRC, RTAG='a', ST=os.path.join(self.c, 'a-state'), FIFO=fifo, ORDER=os.path.join(self.c, 'order'))
        with open(err, 'w') as e:
            self.trial = subprocess.Popen(['bash', '-c', script], env=env, stdout=subprocess.PIPE, stderr=e, text=True)
        self.addCleanup(self.end_trial)
        held = self.trial.stdout.readline()
        with open(err) as e:
            self.assertEqual(held, 'held\n', f"project A's trial (swe_trial) did not start: {e.read()}")

    # Lets the trial go (it has the FIFO open from before it said held); wait: until it has ended.
    def release(self, wait=True):
        with contextlib.suppress(OSError):
            fd = os.open(os.path.join(self.c, 'go'), os.O_WRONLY | os.O_NONBLOCK)
            os.write(fd, b'go\n')
            os.close(fd)
        if wait:
            self.trial.wait(timeout=60)

    def end_trial(self):
        if self.trial.poll() is None:
            self.trial.kill()
            self.trial.wait()
        self.trial.stdout.close()

    def order(self):
        p = os.path.join(self.c, 'order')
        return open(p).read().split() if os.path.exists(p) else []


class Grade(Harness):
    # Bug: a result kept only resolved yes or no, so a patch that fixed the task and broke another test looked the same as
    # one that fixed nothing. A patch that makes every fail-to-pass test pass and fails one pass-to-pass test is broke,
    # with the counts and the failed test's name; the reference fix's size is kept, and no text of the reference fix or of
    # a hidden test stays in the result or the grade's folder.
    def test_broke(self):
        out = self.grade(PATCH, ['t1', 't2', 't3'])
        self.same([out['resolved'], out['class'], out['tests']],
                         [False, 'broke', {'failToPass': {'passed': 2, 'failed': 0, 'failedTests': []},
                                           'passToPass': {'passed': 1, 'failed': 1, 'failedTests': ['t4']}}],
                         f'a patch that fixes the task and breaks one other test is not class broke with its counts and the failed test: {out}')
        self.same(out['ref'], {'code': {'files': 1, 'added': 1, 'removed': 1}, 'test': {'files': 1, 'added': 2, 'removed': 0}},
                         f"the reference fix's size (code and test files) is not kept: {out}")
        # Bug: an unresolved patch was counted clean when its other measures held. The patch is a comment swap, so lint,
        # size and strays all hold, and resolved is the only measure that can make clean false.
        m = out['measures']
        # typed() first: a bool size then fails the <= with a TypeError, where Python (and jq) would order true below 2.
        self.same([m['lintClean'], m['strays'], typed(m['size']) <= 2, m['clean']], [True, False, True, False],
                         f'an unresolved patch whose lint, size and strays hold is not clean false: {out}')
        self.assertEqual(self.leaks(), [], f'text of the reference fix or a hidden test is on disk after the grade: {out}')
        self.assertNotRegex(json.dumps(out), 'REFFIX|HIDDENTEST', 'text of the reference fix or a hidden test is in the result')

    # Bug: a result kept only resolved yes or no, so a patch that fixed part of the task looked the same as one that fixed
    # none. A patch that makes one of the two fail-to-pass tests pass is partial, with its counts.
    def test_partial(self):
        out = self.grade(PATCH, ['t1', 't3', 't4'])
        self.same([out['class'], out['tests']['failToPass']['passed'], out['tests']['failToPass']['failed']], ['partial', 1, 1],
                         f'a patch that makes some fail-to-pass tests pass is not class partial: {out}')

    # Bug: the same, for a patch that fixed nothing: it is nofix, with the fail-to-pass tests it left failing by name.
    def test_nofix(self):
        out = self.grade(PATCH, ['t3', 't4'])
        self.same([out['class'], out['tests']['failToPass']['passed'], out['tests']['failToPass']['failedTests']], ['nofix', 0, ['t1', 't2']],
                         f'a patch that makes no fail-to-pass test pass is not class nofix: {out}')

    # Bug: the class rules above must not mark a full fix as partial or broke: a patch that passes every hidden test is
    # resolved true, class resolved, with no pass-to-pass failure.
    def test_resolved(self):
        out = self.grade(PATCH)
        self.same([out['resolved'], out['class'], out['tests']['passToPass']['failed']], [True, 'resolved', 0],
                         f'a patch that passes every hidden test is not class resolved: {out}')


class Measures(Harness):
    # Bugs: a patch that changed a file the reference fix leaves alone (a stray) showed no sign of it, and its size against
    # the reference fix was not kept. A patch of 4 code lines against the reference fix's 2 is size 2.0; one in another
    # code file is strays true; a test file of the patch is not a stray and its added lines are test lines.
    def test_size(self):
        out = self.grade('diff --git a/lib/x.py b/lib/x.py\n--- a/lib/x.py\n+++ b/lib/x.py\n@@ -1,4 +1,4 @@\n keep\n-a\n-b\n+c\n+d\n keep\n'
                         'diff --git a/tests/test_new.py b/tests/test_new.py\n--- /dev/null\n+++ b/tests/test_new.py\n@@ -0,0 +1,3 @@\n+one\n+two\n+three\n')
        m = {k: v for k, v in out['measures'].items() if k not in ('lintClean', 'provesFix', 'clean')}
        self.same(m, {'files': 2, 'codeAdded': 2, 'codeRemoved': 2, 'testAdded': 3, 'size': 2, 'strays': False},
                         f"the patch measures of twice the reference fix's code lines, in its file and a new test file, are not size 2.0, strays false: {out}")

    def test_stray(self):
        out = self.grade('diff --git a/lib/y.py b/lib/y.py\n--- a/lib/y.py\n+++ b/lib/y.py\n@@ -1 +1 @@\n--- a line that starts with dashes\n+new\n')
        m = out['measures']
        self.same([m['strays'], m['codeAdded'], m['codeRemoved']], [True, 1, 1],
                         f'a patch that changes a code file the reference fix does not change is not strays true (a removed line of dashes counts as a line): {out}')
        # Bug: a resolved patch with a stray file was counted clean.
        self.assertIs(m['clean'], False, f'a resolved patch with strays true is not clean false: {out}')

    # Bug: clean ignored the size limit: a resolved, lint clean patch with no strays that changes 8 code lines against the
    # reference fix's 2 (size 4, over 2) was counted clean.
    def test_cleansize(self):
        self.base({'lib/x.py': 'x = 1\ny = 2\n'})
        m = self.grade_files({'lib/x.py': 'a = 1\nb = 2\nc = 3\nd = 4\ne = 5\nf = 6\n'})['measures']
        self.same([m['lintClean'], m['strays'], m['size'], m['clean']], [True, False, 4, False],
                         f'a resolved, lint clean patch of size 4 with no strays is not clean false: {m}')

    # Bug: a measure that could not be taken was counted as false. With Docker not answering, lintClean is not known: a
    # resolved patch of the reference fix's size with no strays is clean null (not known), never false.
    def test_cleanunknown(self):
        open(os.path.join(self.c, 'nodocker'), 'w').close()
        self.base({'lib/x.py': 'x = 1\ny = 2\n'})
        m = self.grade_files({'lib/x.py': 'x = 1\ny = 3\n'})['measures']
        self.same([m['lintClean'], m['strays'], m['size'], m['clean']], [None, False, 1, None],
                         f'a resolved patch whose lintClean could not be measured is not clean null: {m}')

    # Bug: a result did not say whether the patch's new test shows the fix. A new test that fails on the base commit (with
    # only the patch's test files) and passes with the patch is provesFix true; a new test that also passes on the base
    # commit proves nothing, so false.
    def test_provesfix(self):
        self.base({'lib/x.py': 'def f():\n    return 1\n'})
        m = self.grade_files({'lib/x.py': 'def f():\n    return 2\n', 'tests/test_f.py': TESTPY % '== 2'})['measures']
        self.assertIs(m['provesFix'], True, f'a new test that fails on the base commit and passes with the patch is not provesFix true: {m}')

    def test_provesnot(self):
        self.base({'lib/x.py': 'def f():\n    return 1\n'})
        m = self.grade_files({'lib/x.py': 'def f():\n    return 2\n', 'tests/test_f.py': TESTPY % 'in (1, 2)'})['measures']
        self.assertIs(m['provesFix'], False, f'a new test that also passes on the base commit is not provesFix false: {m}')


class Lint(Harness):
    # Bug: a result did not say whether the patch left the code clean. A patch that adds an unused import is lintClean
    # false; a patch that adds none is true, even when the file already had an unused import (the base's own problem).
    def test_dirty(self):
        self.base({'lib/x.py': UNUSED})
        m = self.grade_files({'lib/x.py': 'import os\nimport sys\n\n\ndef f():\n    return os.getcwd()\n'})['measures']
        self.assertIs(m['lintClean'], False, f'a patch that adds an unused import is not lintClean false: {m}')
        # Bug: a resolved patch with a lint finding was counted clean.
        self.assertIs(m['clean'], False, f'a resolved patch that is not lint clean is not clean false: {m}')

    # Bug: ruff ran as `python -m ruff` in the patched folder, so a patch that adds ruff.py ran its own code as ruff (here
    # it prints no findings): the unused import the patch also adds went unseen, and lintClean was true.
    def test_shadow(self):
        self.base({'lib/x.py': UNUSED})
        m = self.grade_files({'lib/x.py': 'import os\nimport sys\n\n\ndef f():\n    return os.getcwd()\n', 'ruff.py': 'print("[]")\n'})['measures']
        self.assertIs(m['lintClean'], False, f'a patch that adds an unused import and a ruff.py is not lintClean false (the ruff.py ran as ruff): {m}')

    def test_clean(self):
        self.base({'lib/x.py': UNUSED_JSON})
        m = self.grade_files({'lib/x.py': 'import os\nimport json\n\n\ndef f():\n    return os.getcwd() + "/"\n'})['measures']
        self.assertIs(m['lintClean'], True, f'a patch that adds no problem, in a file that had an unused import, is not lintClean true: {m}')
        # Clean is resolved, lint clean, size 1 here (at most 2) and no strays: all four hold.
        self.assertIs(m['clean'], True, f"a resolved, lint clean patch of the reference fix's size in its own file is not clean true: {m}")

    # Bug: the lint of a patch that renames a Python file was not measured (lintClean null): only the new path was copied
    # from the base, where it is not, so the patch did not apply. Here the rename adds an unused import.
    def test_rename(self):
        self.base({'lib/x.py': UNUSED})
        m = self.grade(renamed(5, 6, ' import os', '+import sys', ' ', ' ', ' def f():', '     return os.getcwd()'))['measures']
        self.assertIs(m['lintClean'], False, f'a patch that renames lib/x.py to lib/y.py and adds an unused import is not lintClean false: {m}')

    # Bug: with git's default core.quotePath, a rename to "lib/café b/y.py" is written with quoted, escaped paths
    # ("b/lib/caf\303\251 b/y.py"); the file header did not match (or matched only its last " b/y.py\""), so the file
    # was not linted and lintClean stayed true.
    def test_quoted(self):
        self.base({'lib/x.py': UNUSED})
        m = self.grade(diff('diff --git a/lib/x.py "b/lib/caf\\303\\251 b/y.py"', 'similarity index 80%', 'rename from lib/x.py',
                            'rename to "lib/caf\\303\\251 b/y.py"', '--- a/lib/x.py', '+++ "b/lib/caf\\303\\251 b/y.py"',
                            '@@ -1,4 +1,5 @@', ' import os', '+import sys', ' ', ' ', ' def f():'))['measures']
        self.assertIs(m['lintClean'], False, f'a patch that renames lib/x.py to a quoted "b/lib/caf\\303\\251 b/y.py" and adds an unused import is not lintClean false: {m}')

    # Bug: the same quoted header of a new file, lib/café.py with an unused import, was not matched, so the new file was
    # not linted and lintClean stayed true.
    def test_quotedadd(self):
        m = self.grade(diff('diff --git "a/lib/caf\\303\\251.py" "b/lib/caf\\303\\251.py"', 'new file mode 100644', '--- /dev/null',
                            '+++ "b/lib/caf\\303\\251.py"', '@@ -0,0 +1 @@', '+import sys'))['measures']
        self.assertIs(m['lintClean'], False, f'a patch that adds a quoted "b/lib/caf\\303\\251.py" with an unused import is not lintClean false: {m}')

    # The base's own findings of a file the patch renames are not new: the unused import lib/x.py had at the base, still
    # in lib/y.py, leaves the patch lintClean true (read under the old path alone, it would be new in lib/y.py).
    def test_moved(self):
        self.base({'lib/x.py': UNUSED_JSON})
        m = self.grade(renamed(6, 6, ' import os', ' import json', ' ', ' ', ' def f():', '-    return os.getcwd()', '+    return os.getcwd() + "/"'))['measures']
        self.assertIs(m['lintClean'], True, f'a patch that renames lib/x.py, whose unused import was there at the base, to lib/y.py is not lintClean true: {m}')

    # Bug: a quoted source path ("rename from \"lib/caf\303\251.py\"") read as is names no base file, so the renamed file
    # was not copied from the base, the patch did not apply and lintClean was null, not true (its unused import is the base's).
    def test_quotedfrom(self):
        self.base({'lib/café.py': UNUSED_JSON})
        m = self.grade(diff('diff --git "a/lib/caf\\303\\251.py" b/lib/y.py', 'similarity index 80%', 'rename from "lib/caf\\303\\251.py"',
                            'rename to lib/y.py', '--- "a/lib/caf\\303\\251.py"', '+++ b/lib/y.py', '@@ -1,6 +1,6 @@', ' import os',
                            ' import json', ' ', ' ', ' def f():', '-    return os.getcwd()', '+    return os.getcwd() + "/"'))['measures']
        self.assertIs(m['lintClean'], True, f'a patch that renames a quoted "lib/caf\\303\\251.py", whose unused import was there at the base, to lib/y.py is not lintClean true: {m}')


# Bug: the harness kept every dataset row (each task's reference fix and hidden tests) in the state folder and in Hugging
# Face's cache, where a card's sessions, a shell as the same account, could read them while they built the task. Nothing
# holding a reference fix or hidden test may stay once tasks or grade ends; the grade still reads the one task's row,
# from a .jsonl file (the only local form the official harness loads besides .json and .parquet).
class Leak(Harness):
    def test_tasks(self):
        lst = os.path.join(self.c, 'list')
        rc, out, err = self.main('tasks', 'o/ds', 'rev1', lst)
        self.assertEqual(rc, 0, f'tasks o/ds rev1 failed: {out} {err}')
        with open(lst) as f:
            tasks = [json.loads(line) for line in f]
        self.assertEqual([t['id'] for t in tasks], ['o__p-1', 'o__p-2'], f"the task list is not the dataset's tasks: {tasks}")
        # Bug: the test command ran `docker run` of the task's image, which a card building inside that image cannot start.
        self.assertEqual(tasks[0]['cmd'], ENV + ' && python3', f'the task\'s test command is not the one run in its own container: {tasks[0]}')
        # Bug: a card's one-file test command ran outside the task's environment (python3 with no pytest or task
        # packages): the task names the commands that start it, for the pack's test.fileCommand (swe_filecmd).
        self.assertEqual(tasks[0]['env'], ENV, f'the task does not name the commands that start its environment: {tasks[0]}')
        self.assertEqual(self.leaks(), [], 'a reference fix or hidden test stayed on disk after the task list was made')

    def test_grade(self):
        out = self.grade('fixed\n', ['t1'], 'o__p-2')
        self.assertIs(out['resolved'], True, f"the grade did not give the official harness the task's own row as a .jsonl file: {out}")
        # Bug: the harness run, and so its container (sweb.eval.<task>.<run id>), did not name the benchmark run, so a
        # Stop of that run could not find the grading container to remove it.
        g = os.path.join(self.c, 'grade')
        self.assertTrue(os.path.exists(os.path.join(g, 'conveyor.conveyor-r1-o__p-2.json')),
                        f"the grade's harness run did not carry the benchmark run's ID: {os.listdir(g)}")
        self.assertEqual(self.leaks(), [], 'a reference fix or hidden test stayed on disk after the grade')

    # Bug: a grade of a task the dataset does not have must not pass as a grade: it ends with exit 3 (the harness could
    # not run it), which the bench records apart from a failed patch.
    def test_missing(self):
        self.patch = os.path.join(self.c, 'patch')
        open(self.patch, 'w').close()
        rc, out, err = self.main('grade', 'o/ds', 'rev1', 'o__p-9', self.patch, os.path.join(self.c, 'grade9'), 'r1')
        self.assertEqual(rc, 3, f'a task missing from the dataset was not reported as one the harness could not run: {out} {err}')

    # Bug: `bench swe stop` sends SIGTERM to the grade, which then ended without removing its cache and the row in it. The
    # official harness's run gets the SIGTERM; a handler of the case's own, which does nothing, is the one in force unless
    # main() sets its own.
    def test_sigterm(self):
        signal.signal(signal.SIGTERM, lambda *a: None)
        self.on_evaluate = lambda: os.kill(os.getpid(), signal.SIGTERM)
        with self.assertRaises(SystemExit) as e:
            self.grade(PATCH)
        self.assertEqual(e.exception.code, 128 + signal.SIGTERM, 'a grade given SIGTERM did not end')
        self.assertEqual(os.listdir(os.path.join(self.c, 'tmp')), [], 'a grade stopped with SIGTERM left its cache on disk')
        self.assertEqual(self.leaks(), [], 'a grade stopped with SIGTERM left the reference fix and hidden tests on disk')

    # Bug: the harness's SIGTERM handler raised inside the final rmtree of its cache, so a SIGTERM then left the folder,
    # with the task's rows, on disk. A stand-in shutil.rmtree sends the harness SIGTERM as it starts on the cache.
    def test_termrm(self):
        def rmtree(p, *a, **k):
            if os.path.basename(p).startswith('conveyor-swe-'):
                os.kill(os.getpid(), signal.SIGTERM)
            return REAL_RMTREE(p, *a, **k)
        with mock.patch('shutil.rmtree', side_effect=rmtree), contextlib.suppress(SystemExit):
            self.grade(PATCH)
        tmp = os.listdir(os.path.join(self.c, 'tmp'))
        self.assertEqual([n for n in tmp if n.startswith('conveyor-swe-')], [], f'a SIGTERM during the rmtree of grade o/ds rev1 o__p-1 left its cache folder: {tmp}')


class Lock(Harness):
    # Bug: the dataset lock was each project's own, so a grade of one project put the dataset's rows on disk while a card
    # of another project built, its sessions a shell as the same account. Project A's trial and then project B's grade:
    # the grade does not read the dataset until the trial ends. The grade's flock lets the trial go only when the grade
    # asks for the lock in a way that waits (no LOCK_NB); an ask that does not wait meets the trial's lock still held
    # and fails, as it would while a trial runs. By then the dataset is not read, and once the grade holds the lock the
    # trial has ended.
    def test_gradewaits(self):
        self.hold_trial()
        seen = []

        def flock(f, op):
            seen.append(self.reads)
            if not op & fcntl.LOCK_NB:
                self.release(wait=False)
            REAL_FLOCK(f, op)
            seen.append(self.order())
        with mock.patch('fcntl.flock', side_effect=flock):
            out = self.grade(PATCH)
        self.assertEqual(seen, [0, ['trial']],
                         f"project B's grade (grade o/ds rev1 o__p-1) read the dataset, or held the lock, while project A's trial (swe_trial) ran: reads, then order: {seen}")
        self.assertIs(out['resolved'], True, f"project B's grade (grade o/ds rev1 o__p-1) after the trial did not grade: {out}")

    # Bug: the task list's read waited for the dataset lock as a grade does, so a Start of project B with no saved task
    # list waited, before its run was recorded, for project A's trial of up to hours: the Board's Start timed out and Stop
    # found no run. While A's trial runs, tasks fails at once with its conveyor: line, and reads no row. Bug: that line
    # said a trial ran when another project's grade or task list read held the lock; the line names all three, as the lock
    # does not say which holds it.
    def test_tasksbusy(self):
        self.hold_trial()
        lst = os.path.join(self.c, 'list')
        rc, out, err = self.main('tasks', 'o/ds', 'rev1', lst)
        self.release()
        self.assertEqual(rc, 1, f"tasks o/ds rev1 while project A's trial (swe_trial) ran did not fail at once: {out} {err}")
        self.assertTrue(err.startswith(BUSY), f"tasks o/ds rev1 while project A's trial (swe_trial) ran did not give its conveyor: line: {err}")
        self.assertEqual([self.reads, os.path.exists(lst)], [0, False], f"tasks o/ds rev1 while project A's trial (swe_trial) ran read the dataset: {out} {err}")


if __name__ == '__main__':
    unittest.main()
