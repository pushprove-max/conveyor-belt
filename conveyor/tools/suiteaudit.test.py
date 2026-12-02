# SPDX-License-Identifier: Apache-2.0
"""Cases of tools/suiteaudit.py, its audit() called in this process on fixture data (a checkout, a state folder and a
host file in a temp folder, the suite's files and control record as the snapshot gives them, and a fixed machine): the
CPU budget, the buckets by runner and folder, the 1-case floor and its overhead, the accelerators that are off and the
anti-patterns of each language. No test runs: the fixture's test files are only read. The engine's commands are not
run here (subprocess.run is replaced): conveyor/tests/suiteaudit.test.sh runs them."""
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('suiteaudit', os.path.join(HERE, 'suiteaudit.py'))
A = importlib.util.module_from_spec(spec)
spec.loader.exec_module(A)

MACHINE = {'cpus': 8, 'ramMB': 16384, 'shm': {'path': '/dev/shm', 'totalMB': 8192, 'freeMB': 8000, 'writable': True},
           'linux': True, 'taskset': True}
# The control record as the snapshot gives it: control-defaults.json's values where the record sets none.
CONTROL = {'suiteMode': 'serial', 'suiteAtOnce': 2}
FILES = {
    # one case, the least CPU of the shell files with one case: the shell floor
    't/one.test.sh': 't_one() {\n  true\n}\n',
    # two cases, a sleep, runners run from a shell file (node with a flag before --test, bash on another test file),
    # and a commented sleep that is no hit
    't/two.test.sh': 't_a() {\n  sleep 2\n}\n# sleep 5\nt_b() {\n  node --test x.test.mjs\n'
                     '  (cd "$R" && X=1 bash .claude/a.test.sh) > out\n  node --max-old-space-size=4096 --test "$t"\n}\n',
    # two cases and less CPU than t/one.test.sh: no floor, as it has two cases
    't/pair.test.sh': 't_c() {\n  true\n}\nt_d() {\n  true\n}\n',
    # timed only in the archived (ended) and the retried card lines
    'arc/ended.test.py': 'x = 1\n',
    'arc/retried.test.py': 'x = 1\n',
    # no case marker: no count, so no floor although its CPU is the least of all
    't/plain.test.sh': 'echo ok\n',
    # node's process starts: execSync, the asynchronous execFile and spawn; a RegExp's .exec( is none
    'web/a.test.mjs': "test('a', async () => { await new Promise(r => setTimeout(r, 500)); execSync('ls') })\n"
                      "execFile('x', cb)\nconst c = spawn('x')\nconst m = /x/.exec(s)\n",
    'py/b.test.py': 'import subprocess, time\ndef test_b():\n    time.sleep(1)\n    subprocess.run(["x"])\n',
    'go/c_test.go': 'func TestC(t *testing.T) {\n\ttime.Sleep(time.Second)\n\texec.Command("x")\n}\n',
    'rs/d.rs': '#[test]\nfn d() { std::thread::sleep(d); Command::new("x"); }\n',
    'rb/e_test.rb': "it 'e' do\n  sleep 1\n  system('x')\nend\n",
    # the runner the pack's test.wholeCommands names (as ./run.test.sh): it runs the other files again
    'run.test.sh': 'for f in t/*.test.sh; do bash "$f"; done\n',
}
# The suite as the snapshot lists it: every file above, and gone.test.sh, which this checkout no longer has.
SUITE_FILES = sorted(FILES) + ['gone.test.sh']
SUITE = [
    # an older run: its time of t/one.test.sh is replaced by the newer run's
    {'time': '2026-01-01T00:00:00Z', 'files': {'t/one.test.sh': {'sec': 9.0, 'cpu': 9.0}}},
    {'time': '2026-01-02T00:00:00Z', 'how': 'release', 'files': {
        't/one.test.sh': {'sec': 1.0, 'cpu': 0.5}, 't/two.test.sh': {'sec': 30.0, 'cpu': 4.0},
        't/plain.test.sh': {'sec': 0.1, 'cpu': 0.1}, 't/pair.test.sh': {'sec': 0.2, 'cpu': 0.2},
        'web/a.test.mjs': {'sec': 2.0, 'cpu': 1.5},
        'py/b.test.py': {'sec': 0.4, 'cpu': 0.3}, 'go/c_test.go': {'sec': 3.0, 'cpu': 3.0},
        'rs/d.rs': {'sec': 1.0, 'cpu': 1.0}, 'missing.test.sh': {'sec': 5.0, 'cpu': 5.0},
        'run.test.sh': {'sec': 40.0, 'cpu': 1000.0}}},
]
CARDS = [
    # a newer card time of a suite-timed file is not taken; one of a file no suite run timed is; carried and partial
    # files are an earlier step's
    {'step': 'test', 'result': 'pass', 'times': {'t/one.test.sh': 99.0, 'rb/e_test.rb': 2.0, 'old.test.sh': 7.0, 'part.test.sh': 7.0},
     'clocks': {'rb/e_test.rb': 2.5, 'old.test.sh': 7.0, 'part.test.sh': 7.0}, 'carried': ['old.test.sh'], 'partial': ['part.test.sh']},
    {'step': 'build', 'times': {'other.test.sh': 50.0}},
]
# Older card lines: an archived card's (archive/ended.jsonl) and a retried card's (retried.jsonl); the retried line's
# time of rb/e_test.rb is older than the card records' and is replaced.
ENDED = [{'step': 'test', 'times': {'arc/ended.test.py': 0.7}, 'clocks': {'arc/ended.test.py': 0.8}}]
RETRIED = [{'step': 'test', 'times': {'arc/retried.test.py': 0.6, 'rb/e_test.rb': 50.0},
            'clocks': {'arc/retried.test.py': 0.6, 'rb/e_test.rb': 50.0}}]
EVERY = ['testTmpfs', 'test.poolCommand', 'test.cache', 'test.shellAccel', 'suiteAtOnce']


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as fh:
        fh.write(text)


def lines(recs):
    return ''.join(json.dumps(r) + '\n' for r in recs)


def fixture(root, pack=None, host=None, suite=SUITE, cards=CARDS, extra='', files=None, older=False):
    repo, state = os.path.join(root, 'repo'), os.path.join(root, 'state')
    for f, text in dict(FILES, **(files or {})).items():
        write(os.path.join(repo, f), text)
    if older:
        write(os.path.join(state, 'archive', 'ended.jsonl'), lines(ENDED))
        write(os.path.join(state, 'retried.jsonl'), lines(RETRIED))
    if pack is not None:
        write(os.path.join(repo, '.conveyor', 'project.json'), json.dumps(pack))
    if host is not None:
        write(os.path.join(root, 'host.json'), json.dumps(host))
    write(os.path.join(state, 'suiteruns.jsonl'), lines(suite) + extra)
    write(os.path.join(state, 'cards.jsonl'), lines(cards))
    return repo, state, os.path.join(root, 'host.json')


def toggles(d, pack=None, host=None, control=CONTROL, mach=MACHINE):
    """The accelerators that are off for one pack, host file and control record, on a checkout with no times."""
    return A.audit(*fixture(d, pack=pack, host=host, suite=[], cards=[]), 10, mach, [], control)['disabled']


class Audit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        repo, cls.state, host = fixture(cls.tmp, pack={'test': {'wholeCommands': ['./run.test.sh']}},
                                        host={'reserveCores': 2, 'testSlots': 3}, extra='not json\n[1]\n', older=True)
        cls.f = A.audit(repo, cls.state, host, 5, MACHINE, SUITE_FILES, CONTROL)
        cls.rows = {r['file']: r for r in cls.f['slowest']}

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp)

    def test_budget(self):
        # Bug caught: a budget of every core, not the cores left once reserveCores keeps 2, or of hours, not minutes.
        t = self.f['target']
        self.assertEqual((t['cores'], t['cpuBudget']), (6, 6 * 5 * 60))
        self.assertAlmostEqual(t['cpuTotal'], 0.5 + 4 + 0.1 + 0.2 + 1.5 + 0.3 + 3 + 1 + 2 + 0.7 + 0.6)
        self.assertEqual((t['noCpu'], t['untimed']), (0, []))
        self.assertTrue(t['fits'])
        self.assertEqual((self.f['host']['testSlots'], self.f['host']['pool']), (3, 3))
        # A list that names every core keeps all but one; a value of no core shape keeps none.
        self.assertEqual(A.reserved(list(range(8)), 8), 7)
        self.assertEqual(A.reserved(8, 8), 7)
        self.assertEqual(A.reserved('2', 8), 0)
        # Bug caught: cores kept from the budget on a machine with no taskset, where slot_reserved() keeps none.
        self.assertEqual(A.reserved(2, 8, taskset=False), 0)
        with self.assertRaises(A.argparse.ArgumentTypeError):
            A.minutes('0')

    def test_runner_not_counted(self):
        # Bug caught: the runner test.wholeCommands names (its 1000 CPU seconds are its case files' again) counted
        # beside the files it runs, so the suite's CPU was counted twice and did not fit.
        self.assertNotIn('run.test.sh', self.rows)
        self.assertTrue(self.f['target']['fits'])

    def test_buckets(self):
        # Bug caught: an older suite run's time kept over the newer one, a card's time taken over a suite run's, or a
        # bad line dropped with no trace.
        self.assertEqual(self.rows['t/one.test.sh']['cpu'], 0.5)
        self.assertEqual((self.rows['rb/e_test.rb']['cpu'], self.rows['rb/e_test.rb']['source']), (2.0, 'card'))
        # Bug caught: a carried or partial file's time, or a step's other than the test step's, taken as its own.
        times = A.timings(self.state, [])[0]
        for f in ('old.test.sh', 'part.test.sh', 'other.test.sh'):
            self.assertNotIn(f, times)
        # Bug caught: an archived or retried card's time lost (lib/testfiles.sh testlines() reads both).
        self.assertEqual(self.rows['arc/ended.test.py']['cpu'], 0.7)
        self.assertEqual(self.rows['arc/retried.test.py']['cpu'], 0.6)
        self.assertEqual(self.f['byRunner']['shell'], {'files': 4, 'cpu': 4.8, 'wall': 31.3})
        self.assertEqual(self.f['byFolder']['t'], {'files': 4, 'cpu': 4.8, 'wall': 31.3})
        self.assertEqual(next(iter(self.f['byRunner'])), 'shell')
        self.assertEqual(self.f['slowest'][0]['file'], 't/two.test.sh')
        self.assertEqual(self.f['sources']['suiteRuns'], 2)
        self.assertEqual(self.f['sources']['cardLines'], 3)
        self.assertEqual([s.rsplit(':', 1)[1] for s in self.f['sources']['skipped']], ['3', '4'])

    def test_not_in_suite(self):
        # Bug caught: a timed file deleted from the checkout (missing.test.sh), or a suite file this checkout no
        # longer has (gone.test.sh), still counted in the suite's totals and slowest.
        self.assertNotIn('missing.test.sh', self.rows)
        self.assertEqual((self.f['sources']['gone'], self.f['sources']['notSuite']), (1, 2))
        self.assertEqual(self.f['sources']['files'], 11)

    def test_floor(self):
        # Bug caught: a file with no case count or with two cases taken for a runner's 1-case floor, or an overhead
        # that is not the floor's CPU times the runner's files. t/pair.test.sh has two cases and less CPU than
        # t/one.test.sh, so a floor that takes two-case files names it.
        shell = next(x for x in self.f['floors'] if x['runner'] == 'shell')
        self.assertEqual((shell['file'], shell['cpu'], shell['overhead']), ('t/one.test.sh', 0.5, 2.0))
        self.assertIsNone(self.rows['t/plain.test.sh']['cases'])
        self.assertEqual(self.rows['t/pair.test.sh']['cases'], 2)
        self.assertEqual(self.f['floor']['file'], 'py/b.test.py')

    def test_waits(self):
        # Bug caught: a file that waits (30 s wall on 4 s CPU) not named, or a fast file named.
        self.assertEqual([(w['file'], w['ratio']) for w in self.f['waits']], [('t/two.test.sh', 7.5)])

    def test_anti_patterns(self):
        # Bug caught: a language's sleep or process start not found, or a commented-out line counted.
        got = {(a['file'], a['pattern']): a['lines'] for a in self.f['antiPatterns']}
        self.assertEqual(got[('t/two.test.sh', 'sleep')], [2])
        # Bug caught: bash on another test file, or node with a flag before --test, not found as a runner run.
        self.assertEqual(got[('t/two.test.sh', 'wraps a runner')], [6, 7, 8])
        for f in ('web/a.test.mjs', 'py/b.test.py', 'go/c_test.go', 'rs/d.rs', 'rb/e_test.rb'):
            self.assertIn((f, 'sleep'), got, f)
            self.assertIn((f, 'child process'), got, f)
        # Bug caught: node's asynchronous execFile() and spawn() not found, or a RegExp's .exec() taken for one.
        self.assertEqual(got[('web/a.test.mjs', 'child process')], [1, 2, 3])
        self.assertEqual(self.f['antiPatternCounts']['shell'], {'sleep': 1, 'wraps a runner': 1})
        self.assertNotIn(('t/one.test.sh', 'sleep'), got)

    def test_toggles_off(self):
        # Bug caught: an accelerator called on when it is set off: no RAM disk, the cache off, one file at once.
        with tempfile.TemporaryDirectory() as d:
            got = toggles(d, pack={'test': {'cache': 'off'}}, host={'testTmpfs': False},
                          control={'suiteMode': 'parallel', 'suiteAtOnce': 1})
        self.assertEqual(got, EVERY)

    def test_toggles_unset(self):
        # Bug caught: an accelerator called on when nothing sets it (the control record's defaults: serial), or the
        # RAM disk taken where there is none.
        with tempfile.TemporaryDirectory() as d:
            got = toggles(d, mach=dict(MACHINE, shm=None))
        self.assertEqual(got, EVERY)

    def test_toggles_on(self):
        # Bug caught: an accelerator called off when it is set on.
        with tempfile.TemporaryDirectory() as d:
            got = toggles(d, pack={'test': {'cache': 'manifest', 'shellAccel': True, 'poolCommand': 'pool'}},
                          host={'testTmpMB': 100}, control={'suiteMode': 'parallel', 'suiteAtOnce': 4})
        self.assertEqual(got, [])

    def test_tmpfs_as_engine_takes_it(self):
        # Bug caught: testTmpfs called on where testtmpfs() (lib/testtmpfs.sh) gives /tmp: a RAM disk with less than
        # 2 x pool x testTmpMB free, not writable or not on Linux, a bad testTmpMB, or a named folder that is not
        # there, cannot be written or is in $HOME.
        on = A.tmpfson
        self.assertTrue(on('auto', 2048, 1, MACHINE))  # 4096 MB needed, 8000 free
        self.assertFalse(on('auto', 2048, 8, MACHINE))  # 32768 MB needed
        self.assertTrue(on('auto', '100', 8, MACHINE))  # jq's tostring takes "100" as 100
        for mb in (0, -1, 1.5, True, 'x', 10**7):
            self.assertFalse(on('auto', mb, 1, MACHINE), mb)
        self.assertFalse(on('auto', 1, 1, dict(MACHINE, linux=False)))
        self.assertFalse(on('auto', 1, 1, dict(MACHINE, shm=dict(MACHINE['shm'], writable=False))))
        self.assertFalse(on('auto', 1, 1, dict(MACHINE, shm=None)))
        self.assertFalse(on('fast', 1, 1, MACHINE))
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {'HOME': os.path.join(d, 'home')}):
            os.makedirs(os.path.join(d, 'home', 'tmp'))
            self.assertTrue(on(d, 2048, 8, MACHINE))
            self.assertFalse(on(os.path.join(d, 'none'), 2048, 8, MACHINE))
            self.assertFalse(on(os.path.join(d, 'home', 'tmp'), 2048, 8, MACHINE))

    def test_atonce_capped_by_slots(self):
        # Bug caught: suiteAtOnce called on when relatonce() (commands/release-prep.sh) caps it at one test slot.
        ctl = {'suiteMode': 'parallel', 'suiteAtOnce': 4}
        one = A.accelerators({}, {}, ctl, MACHINE, 1)[0]['suiteAtOnce']
        three = A.accelerators({}, {}, dict(ctl, suiteAtOnce=4.7), MACHINE, 3)[0]['suiteAtOnce']
        self.assertEqual((one['files'], one['on']), (1, False))
        self.assertEqual((three['files'], three['on']), (3, True))
        # testSlots of the host file, at most the cores, sizes the pool the audit passes on.
        with tempfile.TemporaryDirectory() as d:
            f = A.audit(*fixture(d, host={'testSlots': 1}, suite=[], cards=[]), 10, MACHINE, [], ctl)
        self.assertEqual((f['host']['pool'], f['accelerators']['suiteAtOnce']['on']), (1, False))

    def test_wall_only_and_top(self):
        # One fixture of wall-only suite times (cpu null, lib/testlist.sh) for 22 files on a machine with no taskset.
        # Bugs caught: a missing CPU time summed as 0 so the suite fits, a wall-only file named a wait, cores kept
        # from the budget where slot_reserved() keeps none, and slowest not cut at 20 files.
        names = [f'many/f{i:02}.test.sh' for i in range(22)]
        suite = [{'files': {n: {'sec': 1.0 + i, 'cpu': None} for i, n in enumerate(names)}}]
        with tempfile.TemporaryDirectory() as d:
            f = A.audit(*fixture(d, host={'reserveCores': 2}, suite=suite, cards=[], files={n: '' for n in names}),
                        10, dict(MACHINE, taskset=False), names, CONTROL)
        t = f['target']
        self.assertEqual((t['cores'], t['cpuBudget']), (8, 8 * 10 * 60))
        self.assertEqual((t['cpuTotal'], t['fits'], t['noCpu'], t['untimed']), (None, None, 22, []))
        self.assertEqual(f['byRunner']['shell']['cpu'], None)
        self.assertEqual(f['byFolder']['many']['wall'], sum(1.0 + i for i in range(22)))
        self.assertEqual(f['waits'], [])
        self.assertEqual([r['file'] for r in f['slowest']], names[::-1][:20])

    def test_untimed_suite_file(self):
        # Bug caught: a suite file no run timed left out of the totals, so the suite was said to fit: on a checkout
        # with no history at all, cpuTotal 0 and fits true. One file is timed, one is not.
        with tempfile.TemporaryDirectory() as d:
            f = A.audit(*fixture(d, suite=SUITE[1:2], cards=[]), 10, MACHINE, ['t/one.test.sh', 'arc/ended.test.py'],
                        CONTROL)
        t = f['target']
        self.assertEqual((t['cpuTotal'], t['wallTotal'], t['fits'], t['noCpu'], t['untimed']),
                         (None, None, None, 1, ['arc/ended.test.py']))
        self.assertEqual((f['byFolder']['arc']['cpu'], f['byFolder']['t']['cpu']), (None, 0.5))

    def test_snapshot_shape(self):
        # Bug caught: a removed file taken into the suite, or a snapshot of another shape read as an empty suite
        # (which fits): each is refused, naming the part.
        files, ctl = A.fromsnapshot(json.dumps({'control': CONTROL, 'tests': {'files': [
            {'file': 'a.test.sh'}, {'file': 'b.test.sh', 'removed': True}, {'file': 'c.test.sh', 'removed': False}]}}))
        self.assertEqual((files, ctl), (['a.test.sh', 'c.test.sh'], CONTROL))
        for text, part in (('', 'not JSON'), ('[]', 'control'), ('{"control": {}}', 'tests.files'),
                           ('{"control": {}, "tests": {"files": {}}}', 'tests.files'),
                           ('{"control": {}, "tests": {"files": [{"file": "a"}, {"file": ""}]}}', 'tests.files[1]'),
                           ('{"control": {}, "tests": {"files": [{"file": "a", "removed": "yes"}]}}', 'tests.files[0]')):
            with self.assertRaisesRegex((ValueError, TypeError), part.replace('[', r'\['), msg=text):
                A.fromsnapshot(text)

    def test_engine_answers(self):
        # Bug caught: a failed engine command, or a state-dir answer that is no one folder, read as a state folder.
        def ran(out, rc=0, err=''):
            return mock.patch.object(A.subprocess, 'run', return_value=subprocess.CompletedProcess([], rc, out, err))
        with ran('/s/state\n') as run:
            self.assertEqual(A.statefolder('/r'), '/s/state')
        self.assertEqual((run.call_args.args[0][1:], run.call_args.kwargs['cwd']), ([A.ENGINE, 'state-dir'], '/r'))
        for out in ('', 'state\n', '/a\n/b\n'):
            with ran(out), self.assertRaisesRegex(ValueError, 'no one folder', msg=out):
                A.statefolder('/r')
        with ran('/s\n', 1, 'x\nconveyor: the host file cannot be read\n'), \
                self.assertRaisesRegex(ValueError, r'state-dir failed \(exit 1\): conveyor: the host file'):
            A.statefolder('/r')

    def test_machine_and_cli(self):
        # Bug caught: a RAM disk read when it is not there, --out not written, or a failed engine command not
        # stopping the command.
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(A.machine(d)['shm']['path'], d)
            self.assertTrue(A.machine(d)['shm']['writable'])
            self.assertIsNone(A.machine(os.path.join(d, 'none'))['shm'])
            repo, state, host = fixture(os.path.join(d, 'x'), suite=SUITE[1:], cards=[])
            out = os.path.join(d, 'facts.json')
            snap = json.dumps({'control': CONTROL, 'tests': {'files': [{'file': 't/one.test.sh'}]}})
            argv = ['--repo', repo, '--state', state, '--host', host, '--shm', d, '--out', out]
            with mock.patch.object(A.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, snap, '')):
                self.assertEqual(A.main(argv), 0)
            with open(out, encoding='utf-8') as fh:
                self.assertEqual(json.load(fh)['target']['cpuTotal'], 0.5)
            with mock.patch.object(A.subprocess, 'run', return_value=subprocess.CompletedProcess([], 2, '', 'no')), \
                    mock.patch('sys.stderr'):
                self.assertEqual(A.main(argv), 1)


if __name__ == '__main__':
    unittest.main()
