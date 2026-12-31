# SPDX-License-Identifier: Apache-2.0
"""Tests for the wizard's folder list, POST /api/projects/folders (dashboard_server_projects.py)."""
import os
import subprocess
import unittest
from pathlib import Path
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, ds


class ProjectsFoldersHandlerTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.adm = dh.login(trust=True, label='proj-folders-admin')[1]

    def test_folders_over_ssh_preserves_quotes_links_and_git_flags_but_excludes_files(self):
        root = Path(dh.F) / "build tree's base"
        repo = root / "repo's folder"
        root.mkdir()
        subprocess.run(['git', 'init', '-q', str(repo)], check=True)
        (root / 'link').symlink_to(repo)
        # A looping link must not hide the readable folders beside it.
        (root / 'loop').symlink_to('loop')
        (root / '.hidden').mkdir()
        (root / 'file').touch()
        dh.host_file([{'repo': 'sample', 'main': str(repo), 'ledger': dh.L}])
        route = '/api/projects/folders'
        response = dh.post(route, {}, self.adm)
        self.assertEqual(response.status, 200, response.text)
        self.assertEqual(response.json(), {
            'path': str(root), 'parent': dh.F, 'git': False,
            'folders': [
                {'name': '.hidden', 'hidden': True, 'git': False},
                {'name': 'link', 'hidden': False, 'git': True},
                {'name': repo.name, 'hidden': False, 'git': True},
            ],
        })
        opened = dh.post(route, {'path': str(repo)}, self.adm).json()
        self.assertTrue(opened['git'])
        self.assertEqual(opened['parent'], str(root))
        (Path(dh.F) / 'ssh-down').touch()
        failed = dh.post(route, {'path': str(root)}, self.adm)
        self.assertEqual(failed.status, 502)
        self.assertIn('did not answer', failed.json()['error'])

    def test_folders_without_records_starts_in_build_home(self):
        home = Path(dh.F) / 'home'
        home.mkdir()
        with (mock.patch.dict(os.environ, HOME=str(home)),
              mock.patch.object(ds, 'conveyor_host', return_value=('local', None, HM, {}))):
            result = dh.post('/api/projects/folders', {}, self.adm)
        self.assertEqual(result.json(), {'path': str(home), 'parent': dh.F, 'git': False, 'folders': []})

    def test_folders_reports_invalid_missing_and_unreadable_paths_instead_of_empty_lists(self):
        locked = Path(dh.F) / 'locked'
        locked.mkdir(mode=0)
        self.addCleanup(locked.chmod, 0o700)
        with mock.patch.object(ds, 'conveyor_host', return_value=('local', None, HM, {'sample': HM})):
            for path, reason in [('relative', 'absolute'), ('/a/../b', '..'), (None, 'absolute'),
                                 (str(locked), 'Permission denied'),
                                 (str(Path(dh.F) / 'missing'), 'No such file')]:
                with self.subTest(path=path):
                    result = dh.post('/api/projects/folders', {'path': path}, self.adm)
                    self.assertEqual(result.status, 400, result.text)
                    self.assertIn(reason, result.json()['error'])


if __name__ == '__main__':
    unittest.main()
