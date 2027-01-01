# SPDX-License-Identifier: Apache-2.0
"""tools/detectors.py, the test of a match that a pattern scan's model gave for a LINT pattern on the commits its cards
cite, and the count of a landed pattern's detector (commitaudit.py landed()) with pylib/detector.py's file rules
(issue 3094: a pattern with no fixed signature had no detector, so nobody could tell if its card helped).
Run by conveyor/unit/unit.sh when a file below changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/tools/detectors.py
# unit: conveyor/pylib/detector.py
# unit: conveyor/tools/commitaudit.py
# unit: conveyor/pylib/healaudit.py
import datetime
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

TOOL = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'tools',
                    'detectors.py')
SPEC = importlib.util.spec_from_file_location('detectors', TOOL)
assert SPEC and SPEC.loader
dt = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(dt)
ca = dt.ca
DATE = r'\bdate\s+-d\b'
TESTRX = r'(^|/)[^/]*\.test\.[^/]*$'  # what lib/prompts.sh GLOBRX makes of *.test.*


def history(repo):
    """A repository made with git fast-import, and the SHAs of its commits by name. R, the root: src/a.sh (100 lines),
    src/b.sh, src/c.sh and src/m.sh (each a `date -d` line), fixtures/f.sh, tests/x.test.sh and docs/n.md. The proof
    commits: P1 adds a `date -d` line to b.sh; P2, a fix, swaps it for p_date; P3 and P4 change c.sh's `date -d` line
    (a hit on both sides); P5, a fix, adds a p_date line; P6 adds src/e.sh; P7 adds src/s.sh, a line SLOW never ends on.
    The counts: B1..B4, then L (landedSha, docs only), then Q1..Q4, each the same change: a `date -d` line in
    fixtures/f.sh; src/m.sh moved with no line changed; a `date -d` line and a sleep in tests/x.test.sh; a `date -d`
    line in src/b.sh."""
    out, marks, text = [], {}, {}

    def commit(name, files, msg='feat: x', drop=None):
        n = len(marks) + 1
        marks[name] = n
        out.append(f'commit refs/heads/main\nmark :{n}\ncommitter t <t@example.com> {1700000000 + n * 60} +0000\n'
                   f'data {len(msg)}\n{msg}\n')
        for p, t in files.items():
            text[p] = t
            out.append(f'M 100644 inline {p}\ndata {len(t) + 1}\n{t}\n\n')
        if drop:
            out.append(f'R {drop[0]} {drop[1]}\n\n')
    commit('R', {'src/a.sh': '\n'.join(f'echo {i}' for i in range(100)), 'src/b.sh': 'echo b',
                 'src/c.sh': 'v=$(date -d a)', 'src/m.sh': 'w=$(date -d m)', 'fixtures/f.sh': 'echo f',
                 'tests/x.test.sh': 'echo t', 'docs/n.md': 'n'})
    commit('P1', {'src/b.sh': 'echo b\nt=$(date -d now)'})
    commit('P2', {'src/b.sh': 'echo b\nt=$(p_date now)'}, 'fix: p_date')
    commit('P3', {'src/c.sh': 'v=$(date -d b)'})
    commit('P4', {'src/c.sh': 'v=$(date -d c)'})
    commit('P5', {'src/b.sh': 'echo b\nt=$(p_date now)\ns=$(p_date x)'}, 'fix: p_date again')
    commit('P6', {'src/e.sh': 'echo e'})
    commit('P7', {'src/s.sh': 'a' * 60 + '!'})
    for side, mv in (('B', ('src/m.sh', 'src/m1.sh')), ('Q', ('src/m1.sh', 'src/m2.sh'))):
        if side == 'Q':
            commit('L', {'docs/n.md': 'n2'})
        k = side.lower()
        commit(f'{side}1', {'fixtures/f.sh': text['fixtures/f.sh'] + f'\n{k}=$(date -d f)'})
        commit(f'{side}2', {}, drop=mv)
        commit(f'{side}3', {'tests/x.test.sh': text['tests/x.test.sh'] + f'\n{k}=$(date -d t)\nsleep 5'})
        commit(f'{side}4', {'src/b.sh': text['src/b.sh'] + f'\n{k}=$(date -d q)'})
    mf = os.path.join(repo, 'marks')
    subprocess.run(['git', 'init', '-q', '-b', 'main', repo], check=True)
    subprocess.run(['git', '-C', repo, 'fast-import', '--quiet', f'--export-marks={mf}'], input=''.join(out).encode(),
                   check=True)
    with open(mf, encoding='utf-8') as fh:
        sha = dict(x.split() for x in fh.read().splitlines())
    return {k: sha[f':{v}'] for k, v in marks.items()}


class Detectors(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo = os.path.join(cls.tmp.name, 'r')
        cls.sha = history(cls.repo)
        cls.head = cls.sha['Q4']

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def prove(self, match, glob, *names):
        r = dt.prove(self.repo, self.head, TESTRX, match, glob, [self.sha[n] for n in names])
        return r['matched'], r['why']

    def test_a_match_of_a_line_added_in_one_proof_commit_and_removed_by_a_fix_in_another_is_matched(self):
        # Bug caught: a fix commit's removed line not read as the unwanted code (P2 would not show), or the share of
        # the head's lines counted over fixtures/ and test files too: 4 `date -d` lines of the 109 of src is 3.7%.
        r = dt.prove(self.repo, self.head, TESTRX, DATE, '*.sh', [self.sha['P1'], self.sha['P2']])
        self.assertEqual(r, {'matched': True, 'shows': 2, 'proofs': 2, 'why': None})

    def test_each_match_that_does_not_fit_the_unwanted_code_of_its_proof_commits_is_not_matched_with_why(self):
        # Bugs caught: a line on both sides of a commit (P3, P4) taken as the pattern; a fix's added line (P2, P5)
        # taken as the unwanted code; 1 proof commit of 3 enough; one commit cited twice counted twice; and a match
        # that fits every line (.*, shown by P1 and P6, which add lines only) kept as a detector.
        got = [self.prove(DATE, '*.sh', 'P3', 'P4'), self.prove(r'\bp_date\b', '*.sh', 'P2', 'P5'),
               self.prove(DATE, '*.sh', 'P1', 'P3', 'P4'), self.prove(DATE, '*.sh', 'P1', 'P1'),
               self.prove('.*', '*', 'P1', 'P6')]
        self.assertEqual(got, [(False, 'shows in 0 of 2 proof commits'), (False, 'shows in 0 of 2 proof commits'),
                               (False, 'shows in 1 of 3 proof commits'), (False, 'shows in 1 of 1 proof commits'),
                               (False, 'fits 100% of the lines')])

    def test_a_match_that_breaks_a_limit_is_not_matched_with_the_limit_named(self):
        # Bugs caught: a match over 200 characters, one that does not compile, or one whose glob fits no file of the
        # head tested anyway.
        got = [self.prove('x' * 201, '*.sh', 'P1', 'P2'), self.prove('(', '*.sh', 'P1', 'P2')[1].split(':')[0],
               self.prove(DATE, '*.py', 'P1', 'P2')]
        self.assertEqual(got, [(False, 'over the 200-character limit'), 'the regular expression does not compile',
                               (False, 'the glob fits no file')])

    def test_a_match_that_never_ends_is_stopped_at_the_time_limit_and_the_test_ends(self):
        # Bug caught: a test with no time limit of its own holds the scan's end until the scan's limit fails it. The
        # limit is cut to 1 second: the test runs that long. The match after it is still tested.
        out, limits, limited = io.StringIO(), [], dt.limited
        ms = [{'id': 'slow', 'match': '^(a|aa)+$', 'glob': '*.sh', 'proofs': [self.sha['P7'], self.sha['P6']]},
              {'id': 'date', 'match': DATE, 'glob': '*.sh', 'proofs': [self.sha['P1'], self.sha['P2']]}]

        def roomy(argv, sec):
            # On a busy machine the good match's own test (--prove) can take over 1 second: only it gets more time.
            limits.append(sec)
            return limited(argv, 60 if argv[-2] == '--prove' and DATE in json.loads(argv[-1]) else sec)

        with mock.patch.object(dt, 'COUNTSEC', 1), mock.patch('sys.stdin', io.StringIO(json.dumps(ms))), \
                mock.patch.object(dt, 'limited', roomy), mock.patch('sys.stdout', out):
            rc = dt.main(['--repo', self.repo, '--head', self.head, '--tests', TESTRX])
        self.assertEqual(rc, 0)
        self.assertEqual(set(limits), {1})
        self.assertEqual([(x['id'], x['matched'], x['why']) for x in json.loads(out.getvalue())],
                         [('slow', False, 'its test ran over the 1-second time limit'), ('date', True, None)])

    def test_the_count_leaves_out_fixtures_moves_and_test_files_but_for_a_test_file_detector(self):
        # Bugs caught: a hit under fixtures/ (B1, Q1) or a moved file's lines (B2, Q2: src/m.sh's `date -d` line)
        # counted; a hit in a test file (B3, Q3) counted for a match of *.sh or *, or not counted for one of
        # *.test.sh or for the fixed test-sleep; and a fixed signature of *.sh files (gnu-only-call, p5) that still
        # counted the `date -d` lines under fixtures/ and in the test file (3 hits a side, not 1). Each side's one
        # counted commit of src is B4 or Q4.
        def entry(i, sig=None, glob=None):
            return {'id': f'p{i}', 'landedSha': self.sha['L'], 'signature': sig, 'area': None,
                    **({'match': DATE, 'matchGlob': glob} if glob else {})}
        es = [entry(1, glob='*.sh'), entry(2, glob='*'), entry(3, glob='*.test.sh'), entry(4, sig='test-sleep'),
              entry(5, sig='gnu-only-call')]
        got = ca.landed(self.repo, self.head, 0, ca.patterns(None), None, es, [], TESTRX)
        one = {'hits': 1, 'exposed': 1}
        self.assertEqual([(x['id'], x['before'], x['after']) for x in got],
                         [('p1', one, one), ('p2', one, one), ('p3', one, one), ('p4', one, one), ('p5', one, one)])

    def test_a_scan_of_the_self_heals_alone_keeps_the_landed_measurements(self):
        # Bug caught: --source selfheals kept only its own keys and dropped landed, so psstore() (lib/patternscan.sh)
        # read no measurement and kept a landed pattern's old counts. p5 is measured as in the case above.
        with tempfile.TemporaryDirectory(dir=self.tmp.name) as d:
            out, lf = os.path.join(d, 'out.json'), os.path.join(d, 'landed.json')
            with open(lf, 'w', encoding='utf-8') as fh:
                json.dump([{'id': 'p5', 'landedSha': self.sha['L'], 'signature': 'gnu-only-call', 'area': None}], fh)
            rc = ca.main(['--repo', self.repo, '--head', self.head, '--diffs', 'none', '--source', 'selfheals',
                          '--state', d, '--landed', lf, '--tests', TESTRX, '--out', out])
            with open(out, encoding='utf-8') as fh:
                got = json.load(fh)
        self.assertEqual(rc, 0)
        self.assertNotIn('bugCommits', got)
        one = {'hits': 1, 'exposed': 1}
        self.assertEqual([(x['id'], x['before'], x['after']) for x in got.get('landed', [])], [('p5', one, one)])

    def test_a_glob_with_a_set_of_characters_is_tested(self):
        # Bug caught: the glob check refused a file glob with a [...] set, which fnmatch reads, so the match of
        # src/[ab].sh (2 `date -d` lines of the 105 of a.sh and b.sh) was never tested on its proof commits.
        self.assertEqual(self.prove(DATE, 'src/[ab].sh', 'P1', 'P2'), (True, None))

    def test_a_set_with_any_printable_character_is_tested(self):
        # Bug caught (self-heals entry h44ea71d4415b): the glob check refused an `@` inside a [...] set, which fnmatch
        # reads, so src/[!@].sh, which fits src/b.sh, was never tested on its proof commits. A set with a space in it,
        # and an @ outside a set, are still refused.
        self.assertEqual(self.prove(DATE, 'src/[!@].sh', 'P1', 'P2'), (True, None))
        self.assertEqual([dt.limits(DATE, g) is None for g in ('src/[!@].sh', 'src/[a b].sh', 'src/@.sh')], [True, False, False])

    def test_landed_with_heal_ids_runs_healtimes_through_commitaudit(self):
        # Self-heals entry hd63f6f0eac44. Bug caught: commitaudit.py:699 only calls healtimes() when a landed entry
        # carries healIds, so no check exercised healtimes()'s epoch() parsing through its real caller. Includes a valid
        # entry before landedSha (h000000000001), a non-string id entry before it, an unparseable time (ignored as
        # None), and a dropped entry after landedSha (h000000000003).
        landed_t = int(ca.git(self.repo, 'log', '-1', '--format=%ct', self.sha['L']))
        iso = lambda ts: datetime.datetime.fromtimestamp(ts, datetime.UTC).strftime('%Y-%m-%dT%H:%M:%SZ')
        with tempfile.TemporaryDirectory(dir=self.tmp.name) as d:
            out, lf = os.path.join(d, 'out.json'), os.path.join(d, 'landed.json')
            with open(os.path.join(d, 'selfheals.jsonl'), 'w', encoding='utf-8') as fh:
                rows = ({'id': 'h000000000001', 'time': iso(landed_t - 86400), 'finding': '[P2] src/b.sh:1: x'},
                        {'id': 'h000000000002', 'time': 'not-a-time', 'finding': '[P2] src/b.sh:2: y'},
                        {'id': 9, 'time': iso(landed_t - 3600), 'finding': '[P2] src/b.sh:3: z'})
                fh.writelines(json.dumps(row) + '\n' for row in rows)
            with open(os.path.join(d, 'healsdropped.jsonl'), 'w', encoding='utf-8') as fh:
                fh.write(json.dumps({'id': 'h000000000003', 'time': iso(landed_t + 86400), 'finding': '[P2] src/b.sh:4: w'}) + '\n')
            with open(lf, 'w', encoding='utf-8') as fh:
                json.dump([{'id': 'p5', 'landedSha': self.sha['L'], 'signature': 'gnu-only-call', 'area': None,
                            'healIds': ['h000000000001']}], fh)
            rc = ca.main(['--repo', self.repo, '--head', self.head, '--diffs', 'none', '--source', 'selfheals',
                          '--state', d, '--landed', lf, '--tests', TESTRX, '--out', out])
            with open(out, encoding='utf-8') as fh:
                got = json.load(fh)
        self.assertEqual(rc, 0)
        self.assertEqual([(x['id'], x['baselineHealsPerWeek'], x['afterHealsPerWeek']) for x in got.get('landed', [])],
                         [('p5', 2.0, 1.0)])


if __name__ == '__main__':
    unittest.main()
