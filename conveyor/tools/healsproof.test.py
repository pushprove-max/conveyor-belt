# SPDX-License-Identifier: Apache-2.0
"""Cases of tools/healsproof.py, its proof() called in this process: the Python part of the proof that a change of a file
altered only its comments (healsproof(), conveyor/lib/healsproof.sh). A fix that passes it may land with no review, so
a change of code that passes would land unreviewed code on main. conveyor/tests/healsproof.test.sh runs the command."""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('healsproof', os.path.join(HERE, 'healsproof.py'))
P = importlib.util.module_from_spec(spec)
spec.loader.exec_module(P)

PY = '"""Reads the list."""\nimport os\n\n\ndef f(x):\n    """Returns x."""\n    # adds one\n    return x + 1\n'


class Proof(unittest.TestCase):
    def check(self, want, after):
        code, why = P.proof(PY, after)
        self.assertEqual(code, want, f'proof of the change to <<{after}>> gave {code} ({why}), not {want}')
        return why

    # Bug caught: a proof that compared text, or kept docstrings, failed a fix of a comment or a docstring.
    def test_comment_and_docstring_pass(self):
        self.check(0, PY.replace('adds one', 'adds one to x'))
        self.check(0, PY.replace('Returns x.', 'Returns x plus one.'))
        self.check(0, PY.replace('Reads the list.', 'Reads the open list.'))

    # Bug caught: a proof that did not compare the syntax trees passed a changed line of code.
    def test_code_fails(self):
        self.assertIn('the code differs', self.check(1, PY.replace('x + 1', 'x + 2')))
        self.assertIn('the code differs', self.check(1, PY.replace('import os', 'import sys')))

    # Bug caught: a text that does not parse passed, or raised in place of a fail with its reason.
    def test_no_parse_fails(self):
        self.assertIn('does not parse', self.check(2, PY.replace('return x', 'return (x')))


if __name__ == '__main__':
    unittest.main()
