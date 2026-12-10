# SPDX-License-Identifier: Apache-2.0
"""tools/suiteaudit.py: the suite's facts of the checkout it is given (--repo), not of main's checkout, which the
Board's snapshot reads. Run by conveyor/unit/unit.sh when a file below changes: PYTHONPATH=conveyor python3 -S -m
unittest."""
# unit: conveyor/tools/suiteaudit.py
import contextlib
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

TOOL = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'tools',
                    'suiteaudit.py')
SPEC = importlib.util.spec_from_file_location('suiteaudit', TOOL)
assert SPEC and SPEC.loader
sa = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sa)


class CopySuite(unittest.TestCase):
    # Bug it catches: main() took the test files and their cases from the snapshot, which reads main's checkout, so a
    # suite-plan session's facts did not match its own copy. The snapshot here gives b.test.sh one case and lists
    # c.test.sh; the checkout has b.test.sh with two cases and no c.test.sh. The facts must give b.test.sh two cases
    # and leave c.test.sh out.
    def test_facts_count_the_cases_of_the_checkout_not_the_snapshot(self):
        with tempfile.TemporaryDirectory() as d:
            repo, state = os.path.join(d, 'repo'), os.path.join(d, 'state')
            os.mkdir(repo)
            os.mkdir(state)
            with open(os.path.join(repo, 'b.test.sh'), 'w', encoding='utf-8') as fh:
                fh.write('t_one() {\n:\n}\nt_two() {\n:\n}\n')
            for cmd in (['init', '-q'], ['add', 'b.test.sh'],
                        ['-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-qm', 'b']):
                subprocess.run(['git', '-C', repo, *cmd], check=True, capture_output=True)
            with open(os.path.join(state, 'suiteruns.jsonl'), 'w', encoding='utf-8') as fh:
                fh.write(json.dumps({'time': '2026-11-01T00:00:00Z', 'files': {'b.test.sh': {'sec': 2, 'cpu': 1}}}) + '\n')
            snap = json.dumps({'control': {}, 'tests': {'files': [{'file': 'b.test.sh', 'cases': ['t_one']},
                                                                  {'file': 'c.test.sh', 'cases': ['t_c']}]}})
            out = os.path.join(d, 'facts.json')
            with mock.patch.object(sa, 'snapshot', return_value=snap), contextlib.redirect_stderr(io.StringIO()) as err:
                rc = sa.main(['--repo', repo, '--state', state, '--host', os.path.join(d, 'none.json'), '--shm', d,
                              '--out', out])
            self.assertEqual(rc, 0, err.getvalue())
            with open(out, encoding='utf-8') as fh:
                rows = json.load(fh)['slowest']
            self.assertEqual([(r['file'], r['cases']) for r in rows], [('b.test.sh', 2)],
                             'the facts did not count the cases of the checkout given (--repo)')


if __name__ == '__main__':
    unittest.main()
