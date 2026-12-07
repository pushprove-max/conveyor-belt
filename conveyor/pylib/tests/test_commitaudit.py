# SPDX-License-Identifier: Apache-2.0
"""tools/commitaudit.py, the diff scan: each built-in trap (PATTERNS) over its own fixture lines, its hit lines
warned and its safe lines not (issue 3058: the 1.36.0 scan's 13 warnings were all false hits of raw-realpath and
test-sleep), and pylib/shellline.py's here-documents.
Run by conveyor/unit/unit.sh when either file changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/tools/commitaudit.py
# unit: conveyor/pylib/shellline.py
import importlib.util
import os
import unittest
from unittest import mock

from pylib import shellline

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


if __name__ == '__main__':
    unittest.main()
