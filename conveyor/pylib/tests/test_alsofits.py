# SPDX-License-Identifier: Apache-2.0
"""tools/detectors.py alsoFits: the recent commits that a pattern's detector also fits, outside its proof commits
(issue 3093: the owner had no view of what a detector fits beyond the commits the model picked, so a bad detector, or
a pattern worth a card, did not show). Run by conveyor/unit/unit.sh when a file below changes:
PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/tools/detectors.py
# unit: conveyor/tools/commitaudit.py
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
FILLERS = 591
STEP = 600  # seconds between two commits


def history(repo):
    """A repository made with git fast-import: (the SHAs of its commits by name, their times). 600 commits and a merge,
    oldest first: R, the root (src/a.sh of 200 lines, src/b.sh, src/c.sh and src/m.sh with a `date -d` line, and
    tests/x.test.sh); F1..F591, each a line of docs/n.md; H1 (a proof) adds a `date -d` line to b.sh; X1, a fix and a
    proof, swaps c.sh's for p_date; H2 adds one to b.sh; MV moves src/m.sh to src/m1.sh; SL adds `sleep 5` to
    tests/x.test.sh; H3 adds src/d.sh with one; S, on a branch from F10, changes docs/s.md; M merges S and adds
    src/m2.sh with one (a line of the merge alone); H4 adds one to b.sh."""
    out, marks, times = [], {}, {}

    def commit(name, files, msg='feat: x', branch='main', parent=None, merge=None, move=None):
        n = len(marks) + 1
        marks[name], times[name] = n, 1700000000 + n * STEP
        out.append(f'commit refs/heads/{branch}\nmark :{n}\ncommitter t <t@example.com> {times[name]} +0000\n'
                   f'data {len(msg)}\n{msg}\n' + (f'from :{marks[parent]}\n' if parent else '')
                   + (f'merge :{marks[merge]}\n' if merge else ''))
        for p, t in files.items():
            out.append(f'M 100644 inline {p}\ndata {len(t) + 1}\n{t}\n\n')
        if move:
            out.append(f'R {move[0]} {move[1]}\n\n')
    commit('R', {'src/a.sh': '\n'.join(f'echo {i}' for i in range(200)), 'src/b.sh': 'echo b',
                 'src/c.sh': 'v=$(date -d a)', 'src/m.sh': 'w=$(date -d m)', 'tests/x.test.sh': 'echo t'})
    for i in range(1, FILLERS + 1):
        commit(f'F{i}', {'docs/n.md': f'n{i}'})
    commit('H1', {'src/b.sh': 'echo b\nh1=$(date -d a)'})
    commit('X1', {'src/c.sh': 'v=$(p_date a)'}, 'fix: p_date')
    commit('H2', {'src/b.sh': 'echo b\nh1=$(date -d a)\nh2=$(date -d b)'})
    commit('MV', {}, move=('src/m.sh', 'src/m1.sh'))
    commit('SL', {'tests/x.test.sh': 'echo t\nsleep 5'})
    commit('H3', {'src/d.sh': 'd=$(date -d d)'})
    commit('S', {'docs/s.md': 's'}, branch='side', parent='F10')
    commit('M', {'src/m2.sh': 'e=$(date -d e)'}, 'Merge side', parent='H3', merge='S')
    commit('H4', {'src/b.sh': 'echo b\nh1=$(date -d a)\nh2=$(date -d b)\nh4=$(date -d c)'})
    mf = os.path.join(repo, 'marks')
    subprocess.run(['git', 'init', '-q', '-b', 'main', repo], check=True)
    subprocess.run(['git', '-C', repo, 'fast-import', '--quiet', f'--export-marks={mf}'], input=''.join(out).encode(),
                   check=True)
    with open(mf, encoding='utf-8') as fh:
        sha = dict(x.split() for x in fh.read().splitlines())
    return {k: sha[f':{v}'] for k, v in marks.items()}, times


class AlsoFits(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo = os.path.join(cls.tmp.name, 'r')
        cls.sha, cls.time = history(cls.repo)
        cls.head = cls.sha['H4']

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def main(self, entries):
        out = io.StringIO()
        with mock.patch('sys.stdin', io.StringIO(json.dumps(entries))), mock.patch('sys.stdout', out):
            rc = dt.main(['--repo', self.repo, '--head', self.head, '--tests', TESTRX])
        self.assertEqual(rc, 0)
        return json.loads(out.getvalue())

    def at(self, name, file, line):
        return {'sha': self.sha[name], 'file': file, 'line': line}

    def test_a_match_counts_the_other_commits_it_fits_newest_first_in_the_newest_500(self):
        # Bugs caught: no pass at all (D1); the proof commit H1 counted as a hit (4, not 3); a sample out of order, or
        # with a wrong file or line; and the pass reading the whole history (600 commits, not 500: D4). The 500 are
        # H4, S, H3, SL, MV and H2 (the merge M and the proofs H1 and X1 left out), then F591 down to F98.
        got = dt.alsofits(self.repo, self.head, TESTRX, {'match': DATE, 'glob': '*.sh'}, [self.sha['H1'], self.sha['X1']])
        self.assertEqual(got, {'hits': 3, 'commits': 500, 'partial': False, 'head': self.head,
                               'days': round((self.time['H4'] - self.time['F98']) / 86400, 1),
                               'sample': [self.at('H4', 'src/b.sh', 4), self.at('H3', 'src/d.sh', 1),
                                          self.at('H2', 'src/b.sh', 3)]})

    def test_the_fixed_test_sleep_counts_its_hit_in_a_test_file(self):
        # Bugs caught: no pass for a fixed signature, or one that left test files out for test-sleep, whose files are
        # test files alone (pylib/detector.py skipper()): SL's sleep in tests/x.test.sh is its one hit.
        got = dt.alsofits(self.repo, self.head, TESTRX, 'test-sleep', [])
        self.assertEqual((got['hits'], got['sample']), (1, [self.at('SL', 'tests/x.test.sh', 2)]))

    def test_a_merge_and_a_moved_files_lines_are_no_hits_and_a_pattern_with_no_detector_has_none(self):
        # Bugs caught: the merge M counted as a commit read (601, not 600, with no limit) or its own line in src/m2.sh
        # as a hit; MV's move of src/m.sh counted as a new `date -d` line in src/m1.sh; and a match whose test failed
        # (so its pattern has no detector) given an alsoFits all the same. The glob src/m?.sh fits src/m1.sh and
        # src/m2.sh alone, not the root's src/m.sh.
        with tempfile.TemporaryDirectory() as d, mock.patch.object(dt, 'ALSOMAX', 1000):
            got = dt.also(self.repo, self.head, {'match': DATE, 'glob': 'src/m?.sh'}, TESTRX, [], os.path.join(d, 'o'))
        self.assertEqual((got['hits'], got['commits']), (0, 600))
        r = self.main([{'id': 'weak', 'match': r'\bp_date\b', 'glob': '*.sh', 'proofs': [self.sha['H1'], self.sha['X1']]}])
        self.assertEqual([(x['matched'], x['alsoFits']) for x in r], [(False, None)])

    def test_a_pass_ended_by_the_time_limit_keeps_what_it_read_and_the_match_stays_matched(self):
        # Bugs caught: a pass that the time limit ends keeps nothing, or is not marked partial, or takes the passed
        # match test with it. The fake time limit ends the --also child right after it wrote its 40th commit, as the
        # real kill would; the match test runs for real.
        real, save = dt.limited, ca.writeatomic

        class Ended(Exception):
            pass

        def write(path, text):
            save(path, text)
            if json.loads(text)['commits'] == 40:
                raise Ended
            return True

        def limited(argv, sec):
            if argv[-2] != '--also':
                return real(argv, sec)
            with mock.patch.object(dt.ca, 'writeatomic', write):
                try:
                    dt.also(*json.loads(argv[-1]))
                except Ended:
                    return None
            return 0, '', ''
        with mock.patch.object(dt, 'limited', limited):
            r = self.main([{'id': 'date', 'match': DATE, 'glob': '*.sh', 'proofs': [self.sha['H1'], self.sha['X1']]}])
        self.assertEqual([(x['matched'], x['why'], x['alsoFits']['commits'], x['alsoFits']['partial']) for x in r],
                         [(True, None, 40, True)])


if __name__ == '__main__':
    unittest.main()
