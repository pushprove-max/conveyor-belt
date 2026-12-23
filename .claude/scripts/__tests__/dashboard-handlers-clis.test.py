# SPDX-License-Identifier: Apache-2.0
"""Tests for GET /api/clis (dashboard_server_clis.py) through Handler in-process (dashboard_handlers.py):
auth (401), role-based outputTail filtering (member vs admin), parallel two-machine SSH probing with
portable_path, drift and merged machine-tagged history shaping, single-machine mode, completed-worker
sanitized cli-versions.json write + drop_reads() + dashboard.sh --publish refresh, symlink refusal,
error handling, and RESTART_FILES tracking."""
import copy
import json
import os
import subprocess
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import OUT, ds, fresh_control

PW_MEMBER = 'ana horse battery'
TAIL_HOST = 'upgraded claude 1.0.0 -> 1.1.0\nAuthorization: Bearer [REDACTED]\n'
TAIL_LOCAL = 'upgraded codex 0.1.0 -> 0.2.0\n'


def _cp(argv, rc=0, out='', err=''):
    return subprocess.CompletedProcess(argv, rc, out, err)


def _status(
    *,
    checked_at='2026-12-23T18:00:00Z',
    claude_ver='1.1.0',
    codex_ver='0.2.0',
    opencode_ver='2.0.1',
    worker=None,
    history=None,
):
    return {
        'checkedAt': checked_at,
        'pathSource': 'machine-service',
        'effectivePath': '/usr/local/bin:/usr/bin',
        'busyUnknown': False,
        'clis': {
            'claude': {
                'cli': 'claude', 'bin': 'claude', 'path': '/usr/local/bin/claude',
                'version': claude_ver, 'latest': '1.1.0', 'state': 'up-to-date',
                'belowMinimum': False, 'method': 'npm', 'canUpdate': True,
                'busyCards': [], 'busyProcesses': [],
            },
            'codex': {
                'cli': 'codex', 'bin': 'codex', 'path': '/usr/local/bin/codex',
                'version': codex_ver, 'latest': '0.2.0', 'state': 'up-to-date',
                'belowMinimum': False, 'method': 'npm', 'canUpdate': True,
                'busyCards': [], 'busyProcesses': [],
            },
            'opencode': {
                'cli': 'opencode', 'bin': 'opencode',
                'path': '/usr/local/bin/opencode' if opencode_ver else None,
                'version': opencode_ver, 'latest': '2.0.1',
                'state': 'up-to-date' if opencode_ver else 'not-installed',
                'belowMinimum': False, 'method': 'npm', 'canUpdate': opencode_ver is not None,
                'busyCards': [], 'busyProcesses': [],
            },
        },
        'worker': copy.deepcopy(worker),
        'history': copy.deepcopy(history) if history is not None else [],
    }


def _host_fixture():
    return _status(
        checked_at='2026-12-23T18:05:00Z',
        claude_ver='1.1.0',
        codex_ver='0.2.0',
        opencode_ver='2.0.1',
        worker={
            'jobId': 'cu-host-1', 'cli': 'claude', 'state': 'updating',
            'fromVersion': '1.0.0', 'toVersion': None, 'outputTail': TAIL_HOST,
        },
        history=[
            {
                'jobId': 'cu-host-0', 'ts': '2026-12-23T17:00:00Z', 'cli': 'claude',
                'fromVersion': '1.0.0', 'toVersion': '1.1.0', 'status': 'done',
                'smokeOk': True, 'outputTail': TAIL_HOST,
            },
        ],
    )


def _local_fixture():
    return _status(
        checked_at='2026-12-23T18:10:00Z',
        claude_ver='1.0.5',
        codex_ver='0.2.0',
        opencode_ver=None,
        worker={
            'jobId': 'cu-local-1', 'cli': 'codex', 'state': 'updating',
            'fromVersion': '0.1.0', 'toVersion': None, 'outputTail': TAIL_LOCAL,
        },
        history=[
            {
                'jobId': 'cu-local-0', 'ts': '2026-12-23T17:30:00Z', 'cli': 'codex',
                'fromVersion': '0.1.0', 'toVersion': '0.2.0', 'status': 'done',
                'smokeOk': True, 'outputTail': TAIL_LOCAL,
            },
        ],
    )


def _read_restart_files():
    svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
    res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                         capture_output=True, text=True, check=True)
    return set(res.stdout.splitlines())


class ClisGetRoute(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        fresh_control()
        self.adm = dh.login(trust=True, label='clis-admin')[1]
        self.assertIsNone(dh.cli_add('ana', PW_MEMBER, admin=False))
        self.mem = dh.login(user='ana', password=PW_MEMBER, trust=True, label='clis-mem')[1]

    def _mock_host(self, target=None, host='buildbox', engine='/remote/main', records=None):
        recs = {'sample': '/remote/main'} if records is None else records
        p = mock.patch.object(ds, 'conveyor_host', return_value=(host, target, engine, recs))
        p.start()
        self.addCleanup(p.stop)

    def _mock_run(self, fn):
        p = mock.patch.object(ds, 'run_script', side_effect=fn)
        p.start()
        self.addCleanup(p.stop)

    def test_unauthenticated_get_returns_401_without_running_command(self):
        # Bug caught: GET /api/clis bypassing authed() and probing the host for anonymous callers.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, '{}'))[1])
        r = dh.get('/api/clis')
        self.assertEqual(r.status, 401, r.text)
        self.assertEqual(calls, [])

    def test_member_gets_200_with_output_tail_stripped(self):
        # Bug caught: non-admin members receiving outputTail in worker or history entries (host, local, or top-level).
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')

        def fake_run(argv, _timeout, **_kw):
            if argv[0] == 'ssh':
                return _cp(argv, 0, json.dumps(_host_fixture()))
            return _cp(argv, 0, json.dumps(_local_fixture()))

        self._mock_run(fake_run)
        r = dh.get('/api/clis', self.mem)
        self.assertEqual(r.status, 200, r.text)
        self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
        data = r.json()
        self.assertTrue(data['twoMachine'])
        self.assertIsInstance(data['host']['worker'], dict)
        self.assertIsInstance(data['local']['worker'], dict)
        self.assertNotIn('outputTail', data['host']['worker'])
        self.assertNotIn('outputTail', data['local']['worker'])
        self.assertEqual(len(data['host']['history']), 1)
        self.assertEqual(len(data['local']['history']), 1)
        self.assertEqual(len(data['history']), 2)
        for entry in (*data['host']['history'], *data['local']['history'], *data['history']):
            self.assertNotIn('outputTail', entry)

    def test_admin_gets_200_with_sanitized_output_tail_included(self):
        # Bug caught: over-stripping outputTail for admins on GET /api/clis.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')

        def fake_run(argv, _timeout, **_kw):
            if argv[0] == 'ssh':
                return _cp(argv, 0, json.dumps(_host_fixture()))
            return _cp(argv, 0, json.dumps(_local_fixture()))

        self._mock_run(fake_run)
        r = dh.get('/api/clis', self.adm)
        self.assertEqual(r.status, 200, r.text)
        data = r.json()
        self.assertEqual(data['host']['history'][0]['outputTail'], TAIL_HOST)
        self.assertEqual(data['local']['history'][0]['outputTail'], TAIL_LOCAL)
        self.assertEqual(data['host']['worker']['outputTail'], TAIL_HOST)
        self.assertEqual(data['local']['worker']['outputTail'], TAIL_LOCAL)
        by_machine = {e['machine']: e for e in data['history']}
        self.assertEqual(by_machine['host']['outputTail'], TAIL_HOST)
        self.assertEqual(by_machine['local']['outputTail'], TAIL_LOCAL)

    def test_two_machine_probes_in_parallel_and_shapes_drift_and_history(self):
        # Bug caught: serial host+local probing, missing portable_path on SSH call, wrong drift diff, or untagged/unsorted history.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        barrier = threading.Barrier(2, timeout=5)
        seen = []
        lock = threading.Lock()

        def fake_run(argv, _timeout, **_kw):
            with lock:
                seen.append(argv)
            barrier.wait()
            if argv[0] == 'ssh':
                return _cp(argv, 0, json.dumps(_host_fixture()))
            return _cp(argv, 0, json.dumps(_local_fixture()))

        self._mock_run(fake_run)
        r = dh.get('/api/clis', self.adm)
        self.assertEqual(r.status, 200, r.text)
        data = r.json()

        ssh_calls = [a for a in seen if a[0] == 'ssh']
        local_calls = [a for a in seen if a[0] == 'bash']
        self.assertEqual(len(ssh_calls), 1)
        self.assertEqual(len(local_calls), 1)
        self.assertIn('/remote/main/conveyor/lib/portable.sh', ssh_calls[0][-1])
        self.assertIn('p_path', ssh_calls[0][-1])
        self.assertIn('clis status --json', ssh_calls[0][-1])
        self.assertIn('clis status --json', local_calls[0][-1])

        self.assertTrue(data['twoMachine'])
        self.assertEqual(data['checkedAt'], '2026-12-23T18:10:00Z')
        self.assertEqual(data['host']['history'][0]['jobId'], 'cu-host-0')
        self.assertEqual(data['local']['history'][0]['jobId'], 'cu-local-0')
        self.assertEqual(
            [e['machine'] for e in data['history']],
            ['local', 'host'],
        )
        self.assertEqual(
            [e['jobId'] for e in data['history']],
            ['cu-local-0', 'cu-host-0'],
        )
        self.assertEqual(
            data['drift'],
            {
                'hasDrift': True,
                'clis': {
                    'claude': {'host': '1.1.0', 'local': '1.0.5'},
                    'opencode': {'host': '2.0.1', 'local': None},
                },
            },
        )

    def test_single_machine_returns_null_local_and_no_drift(self):
        # Bug caught: single-machine setup attempting a second local probe or returning bogus drift.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []

        def fake_run(argv, _timeout, **_kw):
            calls.append(argv)
            return _cp(argv, 0, json.dumps(_host_fixture()))

        self._mock_run(fake_run)
        r = dh.get('/api/clis', self.adm)
        self.assertEqual(r.status, 200, r.text)
        data = r.json()
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][0], 'bash')
        self.assertIn('clis status --json', calls[0][-1])
        self.assertFalse(data['twoMachine'])
        self.assertIsNone(data['local'])
        self.assertEqual(data['drift'], {'hasDrift': False, 'clis': {}})
        self.assertEqual(len(data['history']), 1)
        self.assertEqual(data['history'][0]['machine'], 'host')

    def test_completed_worker_writes_sanitized_cli_versions_and_publishes_once(self):
        # Bug caught: completed worker failing to persist sanitized cli-versions.json, skipping drop_reads() /
        # dashboard.sh --publish with dash_env(), leaking outputTail into cli-versions.json, or republishing on every poll.
        self._mock_host(target=None, host='local', engine=dh.M)
        done_worker = {
            'jobId': 'cu-done-1', 'cli': 'claude', 'state': 'done',
            'fromVersion': '1.0.0', 'toVersion': '1.1.0',
            'completedAt': '2026-12-23T18:20:00Z', 'outputTail': TAIL_HOST,
        }
        payload = _status(
            claude_ver='1.1.0',
            worker=done_worker,
            history=[{
                'jobId': 'cu-done-1', 'ts': '2026-12-23T18:20:00Z', 'cli': 'claude',
                'fromVersion': '1.0.0', 'toVersion': '1.1.0', 'status': 'done',
                'smokeOk': True, 'outputTail': TAIL_HOST,
            }],
        )
        # Seed a stale cli-versions.json with the pre-update version and no worker.
        cv_path = os.path.join(OUT, 'cli-versions.json')
        dh.write(cv_path, json.dumps({'twoMachine': False, 'host': _status(claude_ver='1.0.0'), 'local': None}))
        pub_calls = []

        def fake_run(argv, _timeout, env=None, **_kw):
            if argv[0] == 'bash' and '--publish' in argv:
                pub_calls.append((argv, env))
                return _cp(argv, 0, '')
            return _cp(argv, 0, json.dumps(payload))

        self._mock_run(fake_run)
        with mock.patch.object(ds, 'drop_reads') as drop_mock:
            r1 = dh.get('/api/clis', self.adm)
            self.assertEqual(r1.status, 200, r1.text)
            self.assertEqual(r1.json()['history'][0]['outputTail'], TAIL_HOST)
            drop_mock.assert_called_once_with()
            self.assertEqual(len(pub_calls), 1)
            pub_argv, pub_env = pub_calls[0]
            self.assertEqual(pub_argv, ['bash', os.path.join(dh.SCRIPTS, 'dashboard.sh'), '--publish'])
            self.assertEqual(pub_env['CONVEYOR_DASHBOARD_DIR'], OUT)
            self.assertTrue(pub_env.get('CONVEYOR_MAIN'))

            saved = json.loads(dh.read(cv_path))
            self.assertEqual(saved['host']['clis']['claude']['version'], '1.1.0')
            self.assertNotIn('outputTail', saved['host']['worker'])
            self.assertNotIn('outputTail', saved['host']['history'][0])
            self.assertNotIn('outputTail', saved['history'][0])

            # Second poll with identical completed worker state must not rewrite or republish.
            r2 = dh.get('/api/clis', self.adm)
            self.assertEqual(r2.status, 200, r2.text)
            drop_mock.assert_called_once_with()
            self.assertEqual(len(pub_calls), 1)

    def test_symlink_cli_versions_is_not_followed_or_overwritten(self):
        # Bug caught: GET /api/clis following or overwriting a symlinked $OUT/cli-versions.json.
        self._mock_host(target=None, host='local', engine=dh.M)
        real_target = os.path.join(dh.F, 'keep-me.json')
        dh.write(real_target, '{"keep":true}\n')
        os.symlink(real_target, os.path.join(OUT, 'cli-versions.json'))
        done = _status(worker={
            'jobId': 'cu-sym-1', 'cli': 'claude', 'state': 'done',
            'completedAt': '2026-12-23T18:25:00Z',
        })
        pub_calls = []

        def fake_run(argv, _timeout, **_kw):
            if '--publish' in argv:
                pub_calls.append(argv)
            return _cp(argv, 0, json.dumps(done))

        self._mock_run(fake_run)
        r = dh.get('/api/clis', self.adm)
        self.assertEqual(r.status, 200, r.text)
        self.assertEqual(pub_calls, [])
        self.assertEqual(dh.read(real_target), '{"keep":true}\n')
        self.assertTrue(os.path.islink(os.path.join(OUT, 'cli-versions.json')))

    def test_error_paths_and_partial_local_failure(self):
        # Bug caught: SSH failure/timeout/malformed JSON returning 200 or partial local failure hiding host status.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')

        # Host SSH disconnect -> 502.
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 255 if argv[0] == 'ssh' else 0,
                                                   '' if argv[0] == 'ssh' else json.dumps(_local_fixture())))
        self.assertEqual(dh.get('/api/clis', self.adm).status, 502)

        # Host timeout -> 504.
        def timeout_host(argv, timeout, **_k):
            if argv[0] == 'ssh':
                raise subprocess.TimeoutExpired(argv, timeout)
            return _cp(argv, 0, json.dumps(_local_fixture()))

        self._mock_run(timeout_host)
        self.assertEqual(dh.get('/api/clis', self.adm).status, 504)

        # Malformed host JSON shape -> 502.
        for bad in ({'clis': []}, {'clis': {}, 'worker': 'bad'}, {'clis': {}, 'history': ['bad']}):
            self._mock_run(lambda argv, _t, b=bad, **_k: _cp(argv, 0, json.dumps(b if argv[0] == 'ssh' else _local_fixture())))
            self.assertEqual(dh.get('/api/clis', self.adm).status, 502, bad)

        # Partial local failure -> 200 with host intact, local.error and drift.error populated, no cli-versions write.
        done_host = _host_fixture()
        done_host['worker'] = {'jobId': 'cu-p-1', 'cli': 'claude', 'state': 'done', 'completedAt': '2026-12-23T18:30:00Z'}
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps(done_host)) if argv[0] == 'ssh'
                       else _cp(argv, 1, '', 'local clis failed'))
        r = dh.get('/api/clis', self.adm)
        self.assertEqual(r.status, 200, r.text)
        data = r.json()
        self.assertEqual(data['host']['clis']['claude']['version'], '1.1.0')
        self.assertIn('local clis failed', data['local']['error'])
        self.assertIn('local clis failed', data['drift']['error'])
        self.assertFalse(os.path.exists(os.path.join(OUT, 'cli-versions.json')))

    def test_restart_files_includes_dashboard_server_clis(self):
        # Bug caught: omitting dashboard_server_clis.py from RESTART_FILES leaves running servers stale after update.
        self.assertIn('.claude/scripts/dashboard_server_clis.py', _read_restart_files())


if __name__ == '__main__':
    unittest.main()
