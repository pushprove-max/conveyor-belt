# SPDX-License-Identifier: Apache-2.0
"""Focused tests for Jira auth.user handling across /api/projects/test and /api/projects/start."""
import json
import os
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds

SECRET = 'tok_super_secret_9876543210'
JOB_1 = 'pa-20261223T010000Z-101-1'


def _cp(argv, rc=0, stdout='', stderr=''):
    return subprocess.CompletedProcess(argv, rc, stdout, stderr)


def _wrap_driver(rc=0, stdout='', stderr='', latency_ms=12):
    return json.dumps({'rc': rc, 'stdout': stdout, 'stderr': stderr, 'latencyMs': latency_ms}) + '\n'


class ProjectsJiraHandlerTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.adm = dh.login(trust=True, label='proj-jira-admin')[1]

    def test_jira_wizard_test_and_start_preserve_user(self):
        # Bug caught (E2): POST /api/projects/test ignored auth.user for Jira and POST /api/projects/start stripped answers.authRef.user.
        seen_envs = []

        def fake_test_run(argv, timeout, env=None, stdin=None):
            payload = json.loads(stdin)
            seen_script = argv[-1]
            self.assertIn('env["JIRA_EMAIL"] = jira_user', seen_script)
            self.assertIn('env.pop("JIRA_EMAIL", None)', seen_script)
            seen_envs.append(payload.get('auth'))
            out = {
                'ok': True, 'type': 'jira', 'host': payload['tracker']['host'], 'repo': payload['tracker']['project'],
                'visibility': 'private', 'latencyMs': 5, 'checks': [
                    {'name': 'auth', 'ok': True, 'detail': 'ok'},
                    {'name': 'access', 'ok': True, 'detail': 'ok'},
                    {'name': 'labels', 'ok': True, 'detail': 'ok'},
                    {'name': 'visibility', 'ok': True, 'detail': 'private'},
                ],
            }
            return _cp(argv, 0, _wrap_driver(0, stdout=json.dumps(out)))

        with mock.patch.object(ds, 'run_script', side_effect=fake_test_run):
            rt = dh.post('/api/projects/test', {
                'tracker': {'type': 'jira', 'host': 'https://example.atlassian.net', 'project': 'CHK'},
                'auth': {
                    'ref': 'jira-chk', 'type': 'jira', 'method': 'token',
                    'host': 'https://example.atlassian.net', 'user': 'dev@example.com', 'token': SECRET,
                },
            }, self.adm)
        self.assertEqual(rt.status, 200, rt.text)
        self.assertEqual(seen_envs[0]['user'], 'dev@example.com')

        # Execute the real _PROJECT_TEST_DRIVER env handling with a fake conveyor.sh that prints JIRA_EMAIL.
        fake_engine = os.path.join(dh.F, 'jira-env-engine')
        fake_conv = os.path.join(fake_engine, 'conveyor', 'conveyor.sh')
        # stub: print JIRA_EMAIL inside the real _PROJECT_TEST_DRIVER subprocess to verify propagation and ambient clearing.
        dh.write(
            fake_conv,
            '#!/usr/bin/env bash\n'
            'printf \'{"ok":true,"type":"jira","visibility":"private","checks":['
            '{"name":"auth","ok":true,"detail":"email=%s"},'
            '{"name":"access","ok":true,"detail":"ok"},'
            '{"name":"labels","ok":true,"detail":"ok"},'
            '{"name":"visibility","ok":true,"detail":"private"}]}\\n\' "${JIRA_EMAIL:-UNSET}"\n',
            0o755,
        )
        with (
            mock.patch.dict(os.environ, {'JIRA_EMAIL': 'ambient@example.com'}),
            mock.patch.object(ds, 'run_script', side_effect=lambda argv, timeout, env=None, stdin=None: subprocess.run(
                ['bash', '-c', argv[-1]],
                input=json.dumps({**json.loads(stdin), 'engine': fake_engine}),
                env=dict(os.environ, PYTHONPATH=os.path.join(ds.PLUGIN_ROOT, 'conveyor')),
                capture_output=True, text=True, timeout=15, check=False,
            )),
        ):
            rc_cloud = dh.post('/api/projects/test', {
                'tracker': {'type': 'jira', 'host': 'https://example.atlassian.net', 'project': 'CHK'},
                'auth': {'ref': 'jira-chk', 'type': 'jira', 'method': 'token', 'user': 'dev@example.com', 'token': SECRET},
            }, self.adm)
            rc_srv = dh.post('/api/projects/test', {
                'tracker': {'type': 'jira', 'host': 'https://jira.example.com', 'project': 'OPS'},
                'auth': {'ref': 'jira-ops', 'type': 'jira', 'method': 'token', 'token': SECRET},
            }, self.adm)
        self.assertEqual(rc_cloud.json()['checks'][0]['detail'], 'email=dev@example.com')
        self.assertEqual(rc_srv.json()['checks'][0]['detail'], 'email=UNSET')

        forwarded = []
        with mock.patch.object(ds, 'run_script', side_effect=lambda argv, timeout, env=None, stdin=None: (
            forwarded.append(json.loads(stdin)) or _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))
        )):
            rs = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': '/srv/repos/demo',
                'answers': {
                    'name': 'demo',
                    'tracker': {'type': 'jira', 'host': 'https://example.atlassian.net', 'project': 'CHK', 'authRef': 'jira-chk'},
                    'authRef': {
                        'ref': 'jira-chk', 'type': 'jira', 'method': 'token',
                        'host': 'https://example.atlassian.net', 'user': 'dev@example.com',
                    },
                },
                'token': SECRET,
            }, self.adm)
        self.assertEqual(rs.status, 202, rs.text)
        self.assertEqual(forwarded[0]['answers']['authRef']['user'], 'dev@example.com')

        with mock.patch.object(ds, 'run_script') as spy_run:
            rbad = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': '/srv/repos/demo',
                'answers': {
                    'name': 'demo',
                    'tracker': {'type': 'jira', 'host': 'https://example.atlassian.net', 'project': 'CHK', 'authRef': 'jira-chk'},
                    'authRef': {'ref': 'jira-chk', 'type': 'jira', 'method': 'token', 'user': 'not-an-email'},
                },
                'token': SECRET,
            }, self.adm)
        self.assertEqual(rbad.status, 400, rbad.text)
        spy_run.assert_not_called()


if __name__ == '__main__':
    unittest.main()
