# SPDX-License-Identifier: Apache-2.0
"""Exercise the Board route with a stand-in for each machine's control command."""
import json
import shlex
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as dh
from pylib.login_accounts import host_lock, read_host_doc_locked, write_host_doc_locked


class Compact(unittest.TestCase):
    def test_save_cannot_skip_local_or_hide_a_failed_host_write(self):
        dh.fresh()
        admin = dh.login(trust=True)[1]
        password = 'sample battery horse'
        self.assertIsNone(dh.cli_add('member', password))
        member = dh.login(user='member', password=password, trust=True, label='member')[1]
        remote = Path(dh.T, 'host.json')
        local = Path(dh.M, 'host.json')
        for path in (local, remote):
            path.write_text(json.dumps({'other': path.parent.name, 'compact': {'codex': 'cli'}}))

        def command(argv, timeout):
            script = argv[-1]
            if argv[0] == 'ssh':
                self.assertEqual(argv[-2], 'buildbox')
                script = shlex.split(script)[-1]
                self.assertIn('p_path', script)
                self.assertIn('/remote/main/conveyor/conveyor.sh', script)
                path = remote
            else:
                self.assertEqual(argv[:2], ['bash', '-c'])
                path = local
            action, setting, cli, value = shlex.split(script)[-4:]
            self.assertEqual((action, setting, cli), ('control', 'compact', 'claude'))
            with host_lock(str(path)) as (fd, name):
                doc, mode, _ = read_host_doc_locked(fd, name, str(path))
                if path == remote and value == 'cli':
                    return subprocess.CompletedProcess(argv, 1, '', 'disk full')
                doc['compact'][cli] = int(value) if value.isdigit() else value
                write_host_doc_locked(fd, name, doc, mode, str(path))
            return subprocess.CompletedProcess(argv, 0, '', '')

        def save(value, jar=admin):
            return dh.post('/api/clis/compact', {'cli': 'claude', 'value': value}, jar)

        host = ('builder', 'buildbox', '/remote/main', {})
        with patch.object(dh.ds, 'conveyor_host', return_value=host), patch.object(
                dh.ds, 'run_script', side_effect=command) as run:
            self.assertEqual(save(350000, member).status, 403)
            for bad in (99999, 1000001, 350000.5):
                self.assertEqual(save(bad).status, 400)
            run.assert_not_called()
            result = save(350000)
            self.assertEqual(result.status, 200, result.text)
            for path in (local, remote):
                self.assertEqual(json.loads(path.read_text()), {
                    'other': path.parent.name, 'compact': {'codex': 'cli', 'claude': 350000}})
            failed = save('cli')
            self.assertEqual(failed.status, 502)
            self.assertIn('builder: disk full', failed.text)
            self.assertEqual(json.loads(remote.read_text())['compact']['claude'], 350000)
            self.assertEqual(json.loads(local.read_text())['compact']['claude'], 'cli')


if __name__ == '__main__':
    unittest.main()
