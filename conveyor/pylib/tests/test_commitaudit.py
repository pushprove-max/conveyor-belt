# SPDX-License-Identifier: Apache-2.0
"""tools/commitaudit.py, the diff scan: each built-in trap (PATTERNS) over its own fixture lines, its hit lines
warned and its safe lines not (issue 3058: the 1.36.0 scan's 13 warnings were all false hits of raw-realpath and
test-sleep), pylib/shellline.py's here-documents, and landed()'s count of a landed pattern before and after it.
Run by conveyor/unit/unit.sh when a file below changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/tools/commitaudit.py
# unit: conveyor/pylib/shellline.py
# unit: conveyor/pylib/landrate.py
# unit: conveyor/pylib/ruletext.py
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from pylib import healaudit, shellline
from pylib.snapshot.suite import psheals

TOOL = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'tools',
                    'commitaudit.py')
SPEC = importlib.util.spec_from_file_location('commitaudit', TOOL)
assert SPEC and SPEC.loader
ca = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ca)
OLDREALPATH = ca.CODE + r'.*\brealpath\b'
OLDSLEEP = ca.CODE + r'(.*[\s;&|(])?sleep\s+[0-9]'


def wrong(entries):
    """The fixture lines each of <entries> (PATTERNS) gets wrong, as `<id>: <hit|safe> <file>: <line>`; a trap with no
    fixtures, or no hit line, is one too."""
    out = []
    for i, entry in enumerate(entries, 1):
        p = {**ca.pattern(entry, f'built-in pattern {i}'), 'view': ca.VIEWS.get(entry['id'])}
        fx = entry.get('fixtures') or {}
        if not fx.get('hit'):
            out.append(f'{p["id"]}: no fixtures hit line')
        for kind in ('hit', 'safe'):
            out += [f'{p["id"]}: {kind} {f}: {line}' for f, line in fx.get(kind, [])
                    if ca.matches(p, f, line) != (kind == 'hit')]
    return out


def swapped(pid, **keys):
    return [{**e, **keys} if e['id'] == pid else e for e in ca.PATTERNS]


class Fixtures(unittest.TestCase):
    def test_each_trap_warns_its_hit_lines_and_not_its_safe_lines(self):
        # The 13 false hits of the 1.36.0 scan are safe lines: a rule as wide as before warns them again.
        self.assertEqual(wrong(ca.PATTERNS), [])
        self.assertTrue(all(e['fixtures']['hit'] for e in ca.PATTERNS))

    def test_a_trap_with_no_fixtures_fails(self):
        # A new trap could land with no lines of its own, and nothing would hold its rule.
        entries = [{k: v for k, v in e.items() if k != 'fixtures'} for e in ca.PATTERNS[:1]]
        self.assertEqual(wrong(entries), ['raw-fsync: no fixtures hit line'])

    def test_realpath_of_every_file_type_warns_os_path_realpath(self):
        # raw-realpath read Python's os.path.realpath as the shell command (6 false hits in 1.36.0).
        got = wrong(swapped('raw-realpath', regex=OLDREALPATH, files=[]))
        self.assertIn('raw-realpath: safe conveyor/pylib/snapshot/healthin.py: '
                      + ca.PATTERNS[1]['fixtures']['safe'][1][1], got)
        # In a shell file too, a Python os.path.realpath (codex-dispatch.sh:266) or realpath in quoted text is no call.
        got = wrong(swapped('raw-realpath', regex=OLDREALPATH))
        self.assertIn('raw-realpath: safe x.sh: roots = [os.path.realpath(r) for r in roots]', got)
        with mock.patch.object(shellline.Shell, 'kept', lambda self: True):
            self.assertIn('raw-realpath: safe x.sh: echo "use realpath here"', wrong(ca.PATTERNS))

    def test_realpath_without_its_shell_file_limit_warns_a_non_shell_file(self):
        # With only the `files: ['*.sh']` limit lost, a realpath command written in a non-shell file (a doc) is warned.
        self.assertEqual(wrong(swapped('raw-realpath', files=[])), ['raw-realpath: safe docs/x.md: realpath -m "$p"'])

    def test_sleep_zero_warns_without_its_exception(self):
        got = wrong(swapped('test-sleep', regex=OLDSLEEP))
        # sleep 0 waits for nothing; revive.test.sh:48 was warned for its `sleep 0 &` stand-in.
        self.assertIn('test-sleep: safe conveyor/tests/x.test.sh: sleep 0', got)
        self.assertIn('test-sleep: safe conveyor/tests/x.test.sh: sleep 0.0', got)

    def test_explained_sleep_warns_without_its_exception(self):
        with mock.patch.object(shellline, 'explained', lambda comment: False):
            got = wrong(ca.PATTERNS)
        self.assertIn('test-sleep: safe conveyor/tests/doctorchecks.test.sh: ' + ca.PATTERNS[3]['fixtures']['safe'][4][1],
                      got)

    def test_quoted_sleep_warns_without_its_exception(self):
        with mock.patch.object(shellline.Shell, 'kept', lambda self: True):
            got = wrong(ca.PATTERNS)
        self.assertIn('test-sleep: safe .claude/hooks/__tests__/bash-guardrails-deadline.test.sh: '
                      + ca.PATTERNS[3]['fixtures']['safe'][6][1], got)


class Lines(unittest.TestCase):
    def test_here_document_and_quoted_block_lines_are_not_shell(self):
        # codex-dispatch.sh:266, Python in a here-document inside $(...), was read as shell.
        lines = ['x=$(python3 - <<\'PY\'', 'p = realpath (q)', 'PY', ') && realpath y', "python3 -c '", 'realpath (z)',
                 "'", 'cat <<-EOF', '\trealpath', '\tEOF', 'echo "$(realpath a)"', '# do not', 'realpath b']
        self.assertEqual(shellline.shelllines(lines), {1, 4, 5, 8, 11, 12, 13})

    def test_matches_drops_a_hit_of_a_here_document_line(self):
        m = ca.Matches(ca.patterns(None), '/nonexistent', 'HEAD')
        m.files['a.sh'] = ['cat <<EOF', 'realpath x', 'EOF', 'realpath y']
        m.line('add', 'a.sh', 2, 'realpath x')
        m.line('add', 'a.sh', 4, 'realpath y')
        self.assertEqual([(p['id'], no) for p, _, no in m.found], [('raw-realpath', 4)])

    def test_matches_reads_a_sleep_with_the_quotes_and_here_documents_of_the_lines_before(self):
        # surveytimes.test.sh:55 (fde29abda): a sleep in quoted text opened on line 53, with a `# sleep:` comment after
        # the closing quote, was read as code; gitlimit.test.sh:31 (fa623d1fc): a sleep in a here-document was warned.
        m = ca.Matches(ca.patterns(None), '/nonexistent', 'HEAD')
        f = 'conveyor/tests/x.test.sh'
        m.files[f] = ["echo 'a", '  b', "  sleep 5' > x # sleep: the stand-in runs past its limit", "echo 'a", "  sleep 5' > x",
                      "{ cat <<'EOF'; echo b; } > y", '  sleep 60', 'EOF', 'sleep 2']
        for no, text in enumerate(m.files[f], 1):
            m.line('add', f, no, text)
        self.assertEqual([(p['id'], no) for p, _, no in m.found], [('test-sleep', 9)])

    def test_the_comment_of_a_line_is_never_quoted_text(self):
        self.assertEqual(shellline.Shell().line("echo '# sleep: x'; sleep 5"), ("echo '           ; sleep 5", ''))
        self.assertEqual(shellline.sleepcode('sleep 5 # sleep: why'), '')


HIT = 't=$(date -d "x" +%s)'  # a line of gnu-only-call
SLOW = {'id': 'slow-line', 'regex': '^(a|aa)+$', 'files': ['*.sh'], 'reason': 'its search of a long line never ends'}


def history(repo):
    """A repository made with git fast-import (one process for 300 commits), and the marks of its commits. main: a
    root; 70 commits of src/notes.txt (in the area src, no .sh file: no exposure); a hit in other/b.sh (outside src);
    50 commits of src/a.sh, 2 of them hits; L, a hit in src/a.sh; 120 commits of src/a.sh with no hit (M1..M120, M100
    a line the SLOW search never ends on) and a hit in other/b.sh after M50. short, from L: 100 commits of
    src/notes.txt, then 20 of src/a.sh with no hit (S1..S120). moved, from M120: MV, other/b.sh (a hit) moved to src/c.sh
    with no line changed. out, from M120: O1 adds src/d.sh of 10 lines; OUT moves it to other/d.sh and removes a line."""
    out, marks = [], {}

    def commit(ref, files, name=None, parent=None):
        n = len(marks) + 1
        marks[name or n] = n
        out.append(f'commit refs/heads/{ref}\nmark :{n}\ncommitter t <t@example.com> {1700000000 + n * 60} +0000\n'
                   f'data 2\nc\n' + (f'from :{parent}\n' if parent else ''))
        out.extend(f'M 100644 inline {p}\ndata {len(t) + 1}\n{t}\n\n' for p, t in files.items())
    commit('main', {'src/a.sh': 'echo 0', 'src/notes.txt': 'n0', 'other/b.sh': 'echo 0'})
    for i in range(70):
        commit('main', {'src/notes.txt': f'n{i + 1}'})
    commit('main', {'other/b.sh': HIT})
    for i in range(50):
        commit('main', {'src/a.sh': HIT.replace('x', str(i)) if i in (10, 30) else f'echo {i + 1}'})
    commit('main', {'src/a.sh': HIT}, 'L')
    for i in range(1, 121):
        commit('main', {'src/a.sh': 'a' * 60 + '!' if i == 100 else f'echo m{i}'}, f'M{i}')
        if i == 50:
            commit('main', {'other/b.sh': HIT + ' # after'})
    for i in range(120):
        commit('short', {'src/notes.txt' if i < 100 else 'src/a.sh': f's{i}'}, f'S{i + 1}', marks['L'] if i == 0 else None)
    commit('moved', {}, 'MV', marks['M120'])
    out.append('R other/b.sh src/c.sh\n\n')
    body = [f'echo d{i}' for i in range(10)]
    commit('out', {'src/d.sh': '\n'.join(body)}, 'O1', marks['M120'])
    commit('out', {'other/d.sh': '\n'.join(body[1:])}, 'OUT')
    out.append('D src/d.sh\n\n')
    mf = os.path.join(repo, 'marks')
    subprocess.run(['git', 'init', '-q', '-b', 'main', repo], check=True)
    subprocess.run(['git', '-C', repo, 'fast-import', '--quiet', f'--export-marks={mf}'], input=''.join(out).encode(),
                   check=True)
    with open(mf, encoding='utf-8') as fh:
        sha = dict(x.split() for x in fh.read().splitlines())
    return {k: sha[f':{v}'] for k, v in marks.items()}


class Landed(unittest.TestCase):
    """landed(): the hits and exposed commits of a landed pattern's detector over as many commits before landedSha as
    after it, in its area, and their state (issue 3094: the before rate was the model's own number a week)."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo = os.path.join(cls.tmp.name, 'r')
        cls.sha = history(cls.repo)
        cls.pats = ca.patterns(None)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def entry(self, at, area='src', sig='gnu-only-call'):
        return {'id': f'p-{at.lower()}', 'landedSha': self.sha[at], 'signature': sig, 'area': area}

    def counts(self, head, *entries):
        out = ca.landed(self.repo, head, 0, self.pats, None, list(entries), [])
        return [(x['before'], x['after'], x['outcome']) for x in out]

    def test_two_of_50_before_and_0_of_120_after_is_lower_after(self):
        # Bugs caught: no count before landedSha (the model's own rate), a side of another number of commits, landedSha
        # (a hit) on a side ({3, 51} before or {1, 121} after), and a commit outside the card's area (other/b.sh, a hit
        # on each side) counted: with no area, both sides take it. With 0 hits on both sides (M70: 50 commits each way
        # of src/a.sh), the state says so.
        head = self.sha['M120']
        got = self.counts(head, self.entry('L'), self.entry('L', area=None), self.entry('M70'))
        self.assertEqual(got, [({'hits': 2, 'exposed': 50}, {'hits': 0, 'exposed': 120}, 'Lower after'),
                               ({'hits': 3, 'exposed': 51}, {'hits': 1, 'exposed': 121}, 'Lower after'),
                               ({'hits': 0, 'exposed': 50}, {'hits': 0, 'exposed': 50}, 'No hits before or after')])

    def test_twenty_exposed_commits_after_is_not_enough_commits(self):
        # Bug caught: a share of 0 in 20 exposed commits after read as Lower after: too few commits to compare.
        got = self.counts(self.sha['S120'], self.entry('L'))
        self.assertEqual(got, [({'hits': 2, 'exposed': 50}, {'hits': 0, 'exposed': 20}, 'Not enough commits')])

    def test_a_file_moved_into_the_area_from_outside_it_is_no_exposure(self):
        # Bug caught: the log read with -M but only the area's paths does not see a move's source outside the area, so
        # MV (other/b.sh, a hit, moved to src/c.sh) read as a new file of src: one more exposed commit and a hit after.
        got = self.counts(self.sha['MV'], self.entry('M119'))
        self.assertEqual(got, [({'hits': 0, 'exposed': 2}, {'hits': 0, 'exposed': 1}, 'Not enough commits')])

    def test_a_file_moved_out_of_the_area_with_a_line_removed_is_exposure(self):
        # Bug caught: a moved file's removed lines were filed under its new path, so OUT (src/d.sh moved to other/d.sh,
        # a line removed) was outside src and gave no exposure: after was M120 and O1 alone.
        got = self.counts(self.sha['OUT'], self.entry('M119'))
        self.assertEqual(got, [({'hits': 0, 'exposed': 3}, {'hits': 0, 'exposed': 3}, 'Not enough commits')])

    def test_a_count_over_the_time_limit_gives_no_rate_and_the_dossier_is_made(self):
        # Bug caught: a count that never ends (SLOW on M100's line) holds the scan until its own limit fails it, or
        # one that is ended fails the dossier or gives numbers. The limit is cut to 1 second: the count runs that long.
        # That the scan then ends done with such a dossier is t_patternstorecount (conveyor/tests/patternstore.test.sh).
        d = self.tmp.name
        pf, lf, out = (os.path.join(d, x) for x in ('pats.json', 'landed.json', 'out.json'))
        with open(pf, 'w', encoding='utf-8') as fh:
            json.dump([SLOW], fh)
        with open(lf, 'w', encoding='utf-8') as fh:
            json.dump([self.entry('L', sig='slow-line')], fh)
        with mock.patch.object(ca, 'COUNTSEC', 1):
            rc = ca.main(['--repo', self.repo, '--since', 'all', '--diffs', 'none', '--patterns', pf, '--landed', lf,
                          '--out', out])
        self.assertEqual(rc, 0)
        with open(out, encoding='utf-8') as fh:
            got = json.load(fh)['landed']
        self.assertEqual([(x['before'], x['after'], x['outcome']) for x in got],
                         [(None, None, 'Rate not available: time limit')])

    def test_a_scan_of_the_self_heals_alone_gives_no_commit_audit(self):
        # Bug caught: --source selfheals wrote the whole commit audit (bugCommits, cascades, hotspots and the rest)
        # beside selfHeals, so a scan of the self-heals alone read the commits too. It keeps the range it read and the
        # defenses, which the scan's reader checks a card against (psparse(), lib/patternscan.sh).
        d = tempfile.mkdtemp(dir=self.tmp.name)
        out = os.path.join(d, 'out.json')
        rc = ca.main(['--repo', self.repo, '--head', self.sha['M70'], '--diffs', 'none', '--source', 'selfheals',
                      '--state', d, '--out', out])
        self.assertEqual(rc, 0)
        with open(out, encoding='utf-8') as fh:
            got = json.load(fh)
        self.assertEqual(sorted(got), ['defenses', 'headSha', 'mode', 'range', 'repo', 'scannedCommits', 'selfHeals'])

    def test_large_range_keeps_both_ends_and_bursts_across_review_pages(self):
        d = tempfile.mkdtemp(dir=self.tmp.name)
        subprocess.run(['git', 'init', '-q', '-b', 'main', d], check=True)
        stream = []
        for i in range(20001):
            # The five findings of f0 span the entire history. All commits have the same time.
            file = f'f{i // 5}.sh' if i < 155 else 'f0.sh'
            message = f'fix(x): [P1] {file}:1 fix' if (i < 154 and i != 4) or i == 20000 else 'other'
            stream.append(f'commit refs/heads/main\ncommitter t <t@example.com> 1700000000 +0000\n'
                          f'data {len(message)}\n{message}\nM 100644 inline {file}\ndata {len(str(i))}\n{i}\n\n')
        subprocess.run(['git', '-C', d, 'fast-import', '--quiet'], input=''.join(stream).encode(), check=True)
        with mock.patch('sys.stdout', new_callable=io.StringIO) as prompt:
            self.assertEqual(ca.main(['--repo', d, '--since', 'all', '--diffs', 'none', '--prompt',
                                      '--shas', d + '/shas', '--out', d + '/facts']), 0)
        pages = [json.loads(line) for line in prompt.getvalue().splitlines()]
        expected = ca.git(d, 'rev-list', 'HEAD').splitlines()
        self.assertEqual(len(expected), 20001)
        with open(d + '/shas', encoding='ascii') as fh:
            self.assertEqual(fh.read().splitlines(), expected)
        self.assertEqual([c['sha'] for p in pages for c in p.get('commits', [])], expected)
        self.assertTrue(all(p['scannedCommits'] == 20001 for p in pages))
        self.assertEqual(len([h for p in pages for h in p['hotspots']]), 31)
        bursts = [b for p in pages for b in p['cascades']]
        self.assertEqual(len(bursts), 30)
        self.assertEqual(next(b['sampleShas'] for b in bursts if b['file'] == 'f0.sh'),
                         [expected[0], *expected[-4:]])

    def test_model_samples_truncated_the_boards_harm_and_cluster_lists(self):
        d = tempfile.mkdtemp(dir=self.tmp.name)
        scan = '0000000000c7'
        with open(os.path.join(d, 'selfheals.jsonl'), 'w', encoding='utf-8') as fh:
            for i in range(40):
                print(json.dumps({'id': f'h{i:012x}', 'effect': 'harm', 'finding': f'[P1] group{i % 20:02}'}), file=fh)
        # The built-in family vocabulary has fewer than 20 groups.
        families = [(f'group{i:02}', f'group{i:02}') for i in range(20)]
        with mock.patch.object(healaudit, 'FAMILIES', families), mock.patch('sys.stdout', new_callable=io.StringIO) as prompt:
            rc = ca.main(['--repo', self.repo, '--head', self.sha['M70'], '--diffs', 'none', '--source', 'selfheals',
                          '--state', d, '--prompt', '--out', os.path.join(d, scan + '.facts')])
        self.assertEqual(rc, 0)
        board, model = psheals(d, scan), json.loads(prompt.getvalue())['selfHeals']
        for key, count in [('promoteHarm', 40), ('clusters', 20)]:
            self.assertEqual(len(board[key]), count)
            self.assertEqual(model[key + 'Count'], count)
            self.assertEqual(model[key], board[key])

    def test_overflow_pages_keep_every_stale_entry_without_diff_signatures(self):
        d = tempfile.mkdtemp(dir=self.tmp.name)
        with open(os.path.join(d, 'selfheals.jsonl'), 'w', encoding='utf-8') as fh:
            for i in range(50):
                p = f'gone{i}/' + 'x' * 2700 + '.sh'
                fh.write(json.dumps({'id': f'h{i}', 'finding': f'[P2] {p}:3 A finding on a deleted file.',
                                     'batched': None}) + '\n')
        out = os.path.join(d, 'out.json')
        with mock.patch('sys.stdout', new_callable=io.StringIO) as prompt:
            rc = ca.main(['--repo', self.repo, '--head', self.sha['M70'], '--diffs', 'none', '--source', 'selfheals',
                          '--state', d, '--prompt', '--out', out])
        self.assertEqual(rc, 0)
        lines = prompt.getvalue().splitlines()
        self.assertGreater(len(lines), 1)
        self.assertTrue(all(len(line.encode()) <= ca.MAXBYTES for line in lines))
        with open(out, encoding='utf-8') as fh:
            got = json.load(fh)
        self.assertNotIn('diffSignatures', got)
        self.assertEqual(len(got['selfHeals']['dropStale']), 50)
        self.assertEqual([x for line in lines for x in json.loads(line)['selfHeals']['dropStale']],
                         got['selfHeals']['dropStale'])


# The rules of the fixture repository of Similar: each paragraph is over 100 characters, so a note cuts it.
SRCRULE = ('Each shell script quotes every variable expansion before it passes the value to a command, so a path '
           'with spaces stays one word.')
TESTRULE = ('A test names the bug it catches in its name or in a comment beside it, and its assertion fails when that '
            'bug comes back.')
WEBHEAD = 'Web pages stop idle drawer views safely'
WEBRULE = 'A page escapes each value it draws from a record before it puts the value into the markup of the drawer view.'
SECRET = 'An outside rule file holds private words that the scan never reads: zebra quokka narwhal okapi tapir.'
CORERULE = 'A card never writes a code file from the shell with a redirect, a heredoc or a script that opens it.'


class Similar(unittest.TestCase):
    """similar() (pylib/ruletext.py notes()): the note on a card whose RULE line is like a rule the project has
    (issue 3092: no code compared a card's rule with the rule files, so a card that repeats a rule cost a build)."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.repo, out = os.path.join(cls.tmp.name, 'r'), os.path.join(cls.tmp.name, 'outside')
        files = {'.conveyor/project.json': json.dumps({'areas': {'src/*.sh': '.conveyor/rules/src.md', 'web/*.js': '.conveyor/rules/web.md',
                                                                 'lib/*': 'linked.md'}}),
                 '.conveyor/card-rules.md': '# Card rules\n\nIntro text of the pack.\n\n- {}\n  comment {}\n'.format(*TESTRULE.split(' comment ')),
                 '.conveyor/rules/src.md': f'{SRCRULE}\n', '.conveyor/rules/web.md': f'# {WEBHEAD}\n\n- {WEBRULE}\n',
                 'src/a.sh': 'echo a\n', 'web/a.js': 'x\n', 'doc/a.txt': 'y\n'}
        os.makedirs(out)
        with open(os.path.join(out, 'secret.md'), 'w', encoding='utf-8') as fh:
            fh.write(SECRET + '\n')
        with open(os.path.join(out, 'card-core.md'), 'w', encoding='utf-8') as fh:
            fh.write(CORERULE + '\n')
        g = ['git', '-C', cls.repo, '-c', 'user.name=t', '-c', 'user.email=t@example.com']
        subprocess.run(['git', 'init', '-q', cls.repo], check=True)
        cls.sha = {}
        for name, paths in (('base', [p for p in files if not p.startswith(('src/', 'web/', 'doc/'))]),
                            ('src', ['src/a.sh']), ('web', ['web/a.js']), ('doc', ['doc/a.txt'])):
            for p in paths:
                os.makedirs(os.path.dirname(os.path.join(cls.repo, p)), exist_ok=True)
                with open(os.path.join(cls.repo, p), 'w', encoding='utf-8') as fh:
                    fh.write(files[p])
            subprocess.run([*g, 'add', '-A'], check=True)
            subprocess.run([*g, 'commit', '-qm', name], check=True)
            cls.sha[name] = subprocess.run([*g, 'rev-parse', 'HEAD'], check=True, capture_output=True, text=True).stdout.strip()
        # An area rule path in the repository that is a link to a file outside it.
        os.symlink(os.path.join(out, 'secret.md'), os.path.join(cls.repo, 'linked.md'))
        cls.core = os.path.join(out, 'card-core.md')

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def notes(self, *cards):
        with mock.patch.dict(os.environ, {'CONVEYOR_CARD_RULES': self.core}):
            return ca.similar(self.repo, list(cards))

    @staticmethod
    def card(n, tier, rule, target='x/y.md', proof=()):
        return {'n': n, 'tier': tier, 'target': target, 'proof': list(proof), 'rule': rule,
                'title': f'Card {n}', 'body': 'Text.\n## Done when\n- [ ] It holds.'}

    def test_an_area_rule_card_that_says_a_rule_in_another_word_order_gets_the_note(self):
        # Bug caught: a card that repeats an area rule in other words gets no note (no comparison, or the order counts),
        # or the note changes the card (its checkbox or text).
        c = self.card(1, 'AREA-RULE', 'Before a value passes to a command, every variable expansion of each shell script is quoted.',
                      target='.conveyor/rules/src.md')
        kept = json.loads(json.dumps(c))
        self.assertEqual(self.notes(c), {'1': f'Similar to a rule you have, in .conveyor/rules/src.md: {SRCRULE[:100]}'})
        self.assertEqual(c, kept)

    def test_a_lint_card_that_says_a_text_rule_gets_the_note_with_the_added_sentence(self):
        # Bug caught: a check card that repeats a rule of the pack's card rules (a list item over two lines) gets no
        # note, or a note with no word on whether the check replaces the rule.
        c = self.card(2, 'LINT', 'Each test names in its name or a comment the bug it catches.')
        self.assertEqual(self.notes(c), {'2': f'Similar to a rule you have, in .conveyor/card-rules.md: {TESTRULE[:100]} '
                                              "If this check replaces that rule, say so in the card's text before you file it."})

    def test_a_rule_under_the_share_and_a_card_with_no_rule_get_no_note(self):
        # Bug caught: a rule that shares under 0.6 of its words with each paragraph (3 of 8 here) gets a note, or a
        # card with no RULE line is compared, or fails the comparison.
        low = self.card(3, 'BRIEF-HINT', 'A test names its bug before the build starts the deploy pipeline.')
        self.assertEqual(self.notes(low, self.card(4, 'AREA-RULE', None, target='.conveyor/rules/src.md')), {})

    def test_an_excerpt_cut_inside_a_code_span_drops_the_open_backtick(self):
        # Bug caught: the 100-character cut of the core rule on event barriers ends inside its `sleep` code span, so the
        # note holds an unmatched backtick that the Board's drawer shows raw.
        core = os.path.join(os.path.dirname(os.path.dirname(TOOL)), 'rules', 'card-core.md')
        with mock.patch.dict(os.environ, {'CONVEYOR_CARD_RULES': core}):
            got = ca.similar(self.repo, [self.card(12, 'BRIEF-HINT', 'Never poll with sleep when an event barrier exists.')])
        self.assertEqual(got, {'12': 'Similar to a rule you have, in card-core.md: Wait on an event barrier (FIFO, promise, '
                                     'channel) or a virtual clock where one exists, never a'})

    def test_a_heading_is_not_a_rule(self):
        # Bug caught: a Markdown heading that shares the card's words (all 5 here) gives a note that quotes the
        # heading, though no paragraph or list item of the file reaches the share.
        c = self.card(11, 'AREA-RULE', 'Stop idle drawer views safely.', target='.conveyor/rules/web.md')
        self.assertEqual(self.notes(c), {})

    def test_an_area_rule_file_is_compared_only_with_a_card_of_its_target_or_of_a_proof_commit_in_its_area(self):
        # Bug caught: an area rule file compared with every card (a note from a rule the card's area does not have),
        # or with none, or a RULE-AUDIT card (whose subject is the rule files) compared.
        rule = 'A page escapes each value from a record before it goes into the markup of the drawer view.'
        got = self.notes(self.card(5, 'AREA-RULE', rule, target='.conveyor/rules/web.md'),
                         self.card(6, 'TEST-INVARIANT', rule, proof=[self.sha['web'], 'h0123456789ab']),
                         self.card(7, 'AREA-RULE', rule, target='.conveyor/rules/src.md', proof=[self.sha['src'], self.sha['doc']]),
                         self.card(8, 'RULE-AUDIT', rule, target='.conveyor/rules/web.md'))
        self.assertEqual(sorted(got), ['5', '6'])
        self.assertTrue(got['5'].startswith('Similar to a rule you have, in .conveyor/rules/web.md: '), got)

    def test_a_rule_file_outside_the_repository_is_named_by_its_file_name_alone(self):
        # Bug caught: the core card rules of the engine, outside the project's repository, named by a folder of the
        # host (a home path in a card).
        got = self.notes(self.card(9, 'BRIEF-HINT', 'A card never writes a code file from the shell with a heredoc or a redirect.'))
        self.assertEqual(got, {'9': f'Similar to a rule you have, in card-core.md: {CORERULE[:100]}'})

    def test_an_area_rule_path_linked_outside_the_repository_is_not_read(self):
        # Bug caught: an area rule path of the pack that is a link out of the repository is read, and its text goes
        # into the scan's record in a note.
        got = self.notes(self.card(10, 'AREA-RULE', 'The scan never reads private words: zebra quokka narwhal okapi tapir.', target='linked.md'))
        self.assertEqual(got, {})
        self.assertNotIn('zebra', json.dumps(got))

    def test_the_scan_dossier_counts_no_words_of_an_area_rule_linked_outside_the_repository(self):
        # Bug caught: defenses() follows the linked.md link out of the repository and puts the outside file's word
        # count in the dossier's defenses.areaRules.
        out = os.path.join(self.tmp.name, 'dossier.json')
        with mock.patch.dict(os.environ, {'CONVEYOR_CARD_RULES': self.core}):
            self.assertEqual(ca.main(['--repo', self.repo, '--since', 'all', '--diffs', 'none', '--out', out]), 0)
        with open(out, encoding='utf-8') as fh:
            got = json.load(fh)['defenses']
        self.assertEqual({r['file']: r['words'] for r in got['areaRules']},
                         {'.conveyor/rules/src.md': len(SRCRULE.split()), '.conveyor/rules/web.md': len(WEBRULE.split()) + len(WEBHEAD.split()) + 2,
                          'linked.md': None})
        self.assertIsInstance(got['cardRulesWords'], int)
        # The missing card rules test used to leave a null byte limit in the model's dossier.
        self.assertNotIn('cardCoreLimit', got)


class SamplesCap(unittest.TestCase):
    def test_samples_uses_healaudit_maxsamples(self):
        # Bug caught: commitaudit.py redefined MAXSAMPLES instead of importing pylib.healaudit.MAXSAMPLES, so a
        # change to healaudit.MAXSAMPLES left sampleShas capped differently from selfHeals sampleIds.
        assert SPEC and SPEC.loader
        self.assertEqual(ca.MAXSAMPLES, healaudit.MAXSAMPLES)
        with mock.patch.object(sys, 'path', list(sys.path)), mock.patch.object(healaudit, 'MAXSAMPLES', 3):
            fresh = importlib.util.module_from_spec(SPEC)
            SPEC.loader.exec_module(fresh)
        commits = [{'sha': f's{i}', 'time': i} for i in range(6)]
        self.assertEqual(fresh.samples(commits), ['s5', 's4', 's3'])


if __name__ == '__main__':
    unittest.main()
