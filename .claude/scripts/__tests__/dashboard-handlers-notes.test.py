# SPDX-License-Identifier: Apache-2.0
"""GET and POST /release-notes: the Release panel's read and Save of a version's release notes, through
dashboard_server.py's handler in this process (dashboard_handlers.py). The host is the one conveyor/host.json names;
the ssh stub runs its command here, where the host's conveyor.sh names the state folder (F/state) and the real
relnotesfile() (conveyor/lib/relskip.sh) and notes-check.sh (conveyor/tools/) name the file and check it."""
import os
import shutil
import subprocess
import unittest

import dashboard_handlers as dh
from dashboard_handlers import HM, ROOT, F, U

NOTES = os.path.join(F, 'state', 'release', '1.1.0.md')
ON_MAIN = 'Notes committed on main.\n'


class Notes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The host's main: a git checkout whose head holds docs/releases/1.0.0.md, as a version released by hand.
        dh.fresh()
        dh.control_setup()
        os.makedirs(os.path.join(HM, 'conveyor', 'tools'), exist_ok=True)
        shutil.copy(os.path.join(ROOT, 'conveyor', 'tools', 'notes-check.sh'), os.path.join(HM, 'conveyor', 'tools'))
        dh.write(os.path.join(HM, 'docs', 'releases', '1.0.0.md'), ON_MAIN)
        git = ['git', '-C', HM, '-c', 'user.name=t', '-c', 'user.email=t@example.com']
        for args in (['init', '-q'], ['add', 'docs'], ['commit', '-qm', 'notes']):
            subprocess.run(git + args, check=True, capture_output=True)

    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.jar = dh.login(trust=True, label='notes-test')[1]

    def read(self, version):
        r = dh.get(f'/release-notes?repo=sample&version={version}', self.jar)
        self.assertEqual(r.status, 200, f'GET /release-notes of {version} answered {r!r}')
        return r.json()

    def save(self, body, origin=U):
        return dh.post('/release-notes', body, self.jar, origin)

    # Bug this guards (#2148): Save must write the text into the file the release reads, run the style check on it,
    # and return its findings with the Save done, never refused for them.
    def test_save_writes_the_draft_and_returns_the_style_findings(self):
        r = self.save({'repo': 'sample', 'version': '1.1.0', 'text': '### Fixed\r\nIssue #12 is fixed.'})
        self.assertEqual(r.status, 200, f'POST /release-notes of 1.1.0 answered {r!r}')
        self.assertEqual(dh.read(NOTES), '### Fixed\nIssue #12 is fixed.\n', 'the text saved, line ends made \\n, one at its end')
        self.assertEqual(r.json(), {'checked': True, 'findings': [
            'release/1.1.0.md:1: a ### heading: ### Fixed', 'release/1.1.0.md:2: an issue or pull request number: Issue #12 is fixed.']})
        self.assertEqual(self.read('1.1.0'), {'source': 'draft', 'text': '### Fixed\nIssue #12 is fixed.\n'}, 'the draft saved reads back')
        r = self.save({'repo': 'sample', 'version': '1.1.0', 'text': 'Clean notes.\n'})
        self.assertEqual((r.status, r.json(), dh.read(NOTES)), (200, {'checked': True, 'findings': []}, 'Clean notes.\n'),
                         'a second Save replaces the draft whole, and a clean one has no findings')

    # Bug this guards (#2148): a version with no draft shows main's docs/releases/<version>.md; one with neither, none.
    def test_read_falls_back_to_main_then_to_none(self):
        self.assertEqual(self.read('1.0.0'), {'source': 'main', 'text': ON_MAIN})
        self.assertEqual(self.read('2.0.0'), {'source': 'none', 'text': ''})
        dh.write(NOTES.replace('1.1.0', '1.0.0'), ' \n')
        self.assertEqual(self.read('1.0.0'), {'source': 'main', 'text': ON_MAIN}, 'a draft of blanks is no draft')

    # Bug this guards: a write from another site, a version or repo of another shape, or empty notes saves nothing.
    def test_refused_saves_write_nothing(self):
        cases = (
            ({'repo': 'sample', 'version': '1.1.0', 'text': 'x'}, 'https://evil.example', 403),
            ({'repo': 'sample', 'version': '1.1', 'text': 'x'}, U, 400),
            ({'repo': 'sample', 'version': '../1.1.0', 'text': 'x'}, U, 400),
            ({'repo': 'a b', 'version': '1.1.0', 'text': 'x'}, U, 400),
            ({'repo': 'sample', 'version': '1.1.0', 'text': ' \n'}, U, 400),
            ({'repo': 'sample', 'version': '1.1.0'}, U, 400),
            ({'repo': 'other', 'version': '1.1.0', 'text': 'x'}, U, 409),
        )
        for body, origin, status in cases:
            with self.subTest(body=body, origin=origin):
                r = self.save(body, origin)
                self.assertEqual(r.status, status, f'POST /release-notes {body} from {origin} answered {r!r}')
                self.assertFalse(os.path.exists(NOTES), f'POST /release-notes {body} from {origin} saved {dh.read(NOTES)!r}')
        r = dh.get('/release-notes?repo=sample&version=1.1', self.jar)
        self.assertEqual(r.status, 400, f'GET /release-notes of 1.1 answered {r!r}')


if __name__ == '__main__':
    unittest.main()
