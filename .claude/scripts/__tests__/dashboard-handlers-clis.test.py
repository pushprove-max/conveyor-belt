# SPDX-License-Identifier: Apache-2.0
"""Tests for GET /api/clis, POST /api/clis/check, and POST /api/clis/update (dashboard_server_clis.py) through
Handler in-process (dashboard_handlers.py): auth (401/403), origin checks (403), strict body validation (400/413),
post-body auth re-check, role-based outputTail filtering, parallel two-machine SSH probing with portable_path,
sanitized cli-versions.json write + drop_reads() + dashboard.sh --publish refresh, symlink refusal, log-first
ruling audit ordering, 409/400/502/504 forwarding, async 202 launch, and RESTART_FILES tracking."""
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


def _read_rulings():
    if not os.path.exists(dh.RULINGS):
        return []
    with open(dh.RULINGS, encoding='utf-8') as f:
        return [json.loads(line) for line in f if line.strip()]


class _ClisTestCase(unittest.TestCase):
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


class ClisGetRoute(_ClisTestCase):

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
        # Bug caught: omitting dashboard_server_clis.py or dashboard_clis.py from RESTART_FILES leaves running servers stale after update.
        tracked = _read_restart_files()
        self.assertIn('.claude/scripts/dashboard_server_clis.py', tracked)
        self.assertIn('.claude/scripts/dashboard_clis.py', tracked)


class ClisPostRoutes(_ClisTestCase):
    def test_check_rejects_unauthenticated_non_admin_and_missing_origin(self):
        # Bug caught: POST /api/clis/check running without valid origin, session, or admin role.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, '{}'))[1])
        self.assertEqual(dh.post('/api/clis/check', {}, self.adm, origin=None).status, 403)
        self.assertEqual(dh.post('/api/clis/check', {}, None).status, 401)
        self.assertEqual(dh.post('/api/clis/check', {}, self.mem).status, 403)
        self.assertEqual(calls, [])

    def test_check_rejects_invalid_body_and_oversized_body(self):
        # Bug caught: POST /api/clis/check accepting non-boolean force, unknown keys, or oversized bodies.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, '{}'))[1])
        self.assertEqual(dh.post('/api/clis/check', {'force': 'yes'}, self.adm).status, 400)
        self.assertEqual(dh.post('/api/clis/check', {'force': 1}, self.adm).status, 400)
        self.assertEqual(dh.post('/api/clis/check', {'cli': 'claude'}, self.adm).status, 400)
        self.assertEqual(dh.post('/api/clis/check', {'x': 'a' * (ds.MAX_CLIS_BODY + 1)}, self.adm).status, 413)
        self.assertEqual(calls, [])

    def test_post_body_auth_recheck_blocks_revoked_or_demoted_caller(self):
        # Bug caught: caller revoked or demoted while request body arrives still launching check or update.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, '{}'))[1])
        # Revoked between pre-body and post-body authed() -> 401.
        with mock.patch.object(ds.Handler, 'authed', side_effect=['max', None]):
            r = dh.post('/api/clis/check', {}, self.adm)
        self.assertEqual(r.status, 401, r.text)
        # Demoted between pre-body and post-body is_admin() -> 403.
        with mock.patch.object(ds, 'is_admin', side_effect=[True, False]):
            r = dh.post('/api/clis/update', {'cli': 'claude'}, self.adm)
        self.assertEqual(r.status, 403, r.text)
        self.assertEqual(calls, [])
        self.assertEqual(_read_rulings(), [])

    def test_admin_check_two_machine_publishes_sanitized_versions_and_returns_full_json(self):
        # Bug caught: POST /api/clis/check not running --force --json in parallel with portable_path and
        # CLIS_CHECK_LIMIT=90, leaking outputTail into cli-versions.json, skipping drop_reads() / --publish
        # with dash_env(), or stripping outputTail from the admin reply.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        barrier = threading.Barrier(2, timeout=5)
        seen = []
        pub_calls = []
        lock = threading.Lock()

        def fake_run(argv, timeout, env=None, **_kw):
            if argv[0] == 'bash' and '--publish' in argv:
                pub_calls.append((argv, env))
                return _cp(argv, 0, '')
            with lock:
                seen.append((argv, timeout))
            barrier.wait()
            return _cp(argv, 0, json.dumps(_host_fixture() if argv[0] == 'ssh' else _local_fixture()))

        self._mock_run(fake_run)
        cv_path = os.path.join(OUT, 'cli-versions.json')
        with mock.patch.object(ds, 'drop_reads') as drop_mock:
            r = dh.post('/api/clis/check', {}, self.adm)
        self.assertEqual(r.status, 200, r.text)
        self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
        data = r.json()
        self.assertTrue(data['twoMachine'])
        self.assertEqual(data['host']['worker']['outputTail'], TAIL_HOST)
        self.assertEqual(data['local']['worker']['outputTail'], TAIL_LOCAL)
        self.assertEqual(data['host']['history'][0]['outputTail'], TAIL_HOST)
        self.assertEqual(data['local']['history'][0]['outputTail'], TAIL_LOCAL)

        ssh_calls = [(a, t) for a, t in seen if a[0] == 'ssh']
        local_calls = [(a, t) for a, t in seen if a[0] == 'bash']
        self.assertEqual(len(ssh_calls), 1)
        self.assertEqual(len(local_calls), 1)
        self.assertEqual(ssh_calls[0][1], ds.CLIS_CHECK_LIMIT)
        self.assertEqual(local_calls[0][1], ds.CLIS_CHECK_LIMIT)
        self.assertIn('/remote/main/conveyor/lib/portable.sh', ssh_calls[0][0][-1])
        self.assertIn('p_path', ssh_calls[0][0][-1])
        self.assertIn('clis check --force --json', ssh_calls[0][0][-1])
        self.assertIn('clis check --force --json', local_calls[0][0][-1])

        drop_mock.assert_called_once_with()
        self.assertEqual(len(pub_calls), 1)
        pub_argv, pub_env = pub_calls[0]
        self.assertEqual(pub_argv, ['bash', os.path.join(dh.SCRIPTS, 'dashboard.sh'), '--publish'])
        self.assertEqual(pub_env['CONVEYOR_DASHBOARD_DIR'], OUT)
        self.assertTrue(pub_env.get('CONVEYOR_MAIN'))

        saved = json.loads(dh.read(cv_path))
        self.assertTrue(saved['twoMachine'])
        self.assertNotIn('outputTail', saved['host']['worker'])
        self.assertNotIn('outputTail', saved['local']['worker'])
        for entry in (*saved['host']['history'], *saved['local']['history'], *saved['history']):
            self.assertNotIn('outputTail', entry)

    def test_admin_check_force_false_and_symlink_protection(self):
        # Bug caught: force=false still passing --force, or POST /api/clis/check overwriting a symlinked cli-versions.json.
        self._mock_host(target=None, host='local', engine=dh.M)
        real_target = os.path.join(dh.F, 'keep-check.json')
        dh.write(real_target, '{"keep":true}\n')
        os.symlink(real_target, os.path.join(OUT, 'cli-versions.json'))
        seen = []

        def fake_run(argv, _timeout, **_kw):
            seen.append(argv)
            return _cp(argv, 0, json.dumps(_host_fixture()))

        self._mock_run(fake_run)
        r = dh.post('/api/clis/check', {'force': False}, self.adm)
        self.assertEqual(r.status, 200, r.text)
        self.assertEqual(len(seen), 1)
        self.assertIn('clis check --json', seen[0][-1])
        self.assertNotIn('--force', seen[0][-1])
        self.assertEqual(dh.read(real_target), '{"keep":true}\n')
        self.assertTrue(os.path.islink(os.path.join(OUT, 'cli-versions.json')))

    def test_check_partial_local_failure_skips_publish_and_keeps_host(self):
        # Bug caught: partial local failure on POST /api/clis/check persisting broken local error into cli-versions.json.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps(_host_fixture())) if argv[0] == 'ssh'
                       else _cp(argv, 1, '', 'local check failed'))
        r = dh.post('/api/clis/check', {}, self.adm)
        self.assertEqual(r.status, 200, r.text)
        self.assertIn('local check failed', r.json()['local']['error'])
        self.assertFalse(os.path.exists(os.path.join(OUT, 'cli-versions.json')))

    def test_update_rejects_auth_origin_and_schema_errors(self):
        # Bug caught: POST /api/clis/update accepting bad cli/machine/force, local on single-machine, or unauthorized calls.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, '{}'))[1])
        self.assertEqual(dh.post('/api/clis/update', {'cli': 'claude'}, self.adm, origin=None).status, 403)
        self.assertEqual(dh.post('/api/clis/update', {'cli': 'claude'}, None).status, 401)
        self.assertEqual(dh.post('/api/clis/update', {'cli': 'claude'}, self.mem).status, 403)
        for bad in (
            {},
            {'cli': 'bash'},
            {'cli': 123},
            {'cli': 'claude', 'machine': 'remote'},
            {'cli': 'claude', 'machine': None},
            {'cli': 'claude', 'force': 'true'},
            {'cli': 'claude', 'force': 1},
            {'cli': 'claude', 'extra': True},
            {'cli': 'claude', 'machine': 'local'},
        ):
            r = dh.post('/api/clis/update', bad, self.adm)
            self.assertEqual(r.status, 400, f'{bad} -> {r!r}')
        self.assertEqual(dh.post('/api/clis/update', {'cli': 'claude', 'x': 'a' * (ds.MAX_CLIS_BODY + 1)}, self.adm).status, 413)
        self.assertEqual(calls, [])
        self.assertEqual(_read_rulings(), [])

    def test_update_ruling_log_failure_returns_500_without_launching(self):
        # Bug caught: launching `conveyor.sh clis update` even when ruling audit logging fails.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, '{}'))[1])
        with mock.patch.object(ds, 'log_ruling', side_effect=OSError('disk full')):
            r = dh.post('/api/clis/update', {'cli': 'claude'}, self.adm)
        self.assertEqual(r.status, 500, r.text)
        self.assertIn('ruling NOT logged', r.text)
        self.assertEqual(calls, [])

    def test_update_forwards_busy_locked_manual_and_invalid_launch_replies(self):
        # Bug caught: swallowing exit 3/4 busy/lock JSON as 502 instead of 409, exit 2 as 502 instead of 400,
        # or accepting exit 0 without a valid jobId as HTTP 202.
        self._mock_host(target=None, host='local', engine=dh.M)
        busy = {
            'ok': False, 'error': 'busy', 'cli': 'claude', 'busyUnknown': False,
            'busyCards': [{'card': 'c1', 'project': 'sample'}],
            'busyProcesses': [{'pid': 42, 'role': 'foreman', 'command': 'claude'}],
            'requiresForce': True,
        }
        locked = {
            'ok': False, 'error': 'locked', 'cli': 'claude',
            'lockFile': '/tmp/cli-update.lock', 'worker': {'jobId': 'cu-old', 'state': 'updating'},
        }
        manual = {
            'ok': False, 'error': 'manual', 'cli': 'antigravity',
            'method': 'manual', 'manualReason': 'unsupported',
        }
        for rc, out, err, want_code, want_body in (
            (3, json.dumps(busy), '', 409, busy),
            (4, json.dumps(locked), '', 409, locked),
            (2, json.dumps(manual), '', 400, manual),
            (1, '', 'boom on host', 502, {'ok': False, 'error': 'boom on host'}),
        ):
            self._mock_run(lambda argv, _t, rc=rc, out=out, err=err, **_k: _cp(argv, rc, out, err))
            r = dh.post('/api/clis/update', {'cli': 'claude'}, self.adm)
            self.assertEqual(r.status, want_code, r.text)
            self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
            self.assertEqual(r.json(), want_body)

        for bad_out in (
            'not json',
            json.dumps({'ok': False}),
            json.dumps({'ok': True, 'cli': 'claude'}),
            json.dumps({'ok': True, 'worker': {'jobId': 'cu-nested'}}),
        ):
            self._mock_run(lambda argv, _t, out=bad_out, **_k: _cp(argv, 0, out))
            r = dh.post('/api/clis/update', {'cli': 'claude'}, self.adm)
            self.assertEqual(r.status, 502, f'{bad_out} -> {r!r}')

    def test_admin_update_logs_ruling_before_launch_and_returns_202(self):
        # Bug caught: logging the ruling after launching `clis update`, omitting portable_path/force/--json,
        # using wrong timeout, or returning wrong 202 payload shape.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        events = []

        def fake_run(argv, timeout, **_kw):
            # Assert ruling row is already flushed to disk before run_script executes.
            self.assertEqual(len(_read_rulings()), 1)
            events.append(('run', argv, timeout))
            return _cp(argv, 0, json.dumps({
                'ok': True, 'jobId': 'cu-job-1', 'cli': 'claude', 'state': 'starting',
                'path': '/usr/local/bin/claude', 'fromVersion': '1.0.0',
                'method': 'npm', 'forced': True,
                'lockFile': '/remote/lock', 'stateFile': '/remote/state', 'historyFile': '/remote/hist',
            }))

        self._mock_run(fake_run)
        r = dh.post('/api/clis/update', {'cli': 'claude', 'machine': 'host', 'force': True}, self.adm)
        self.assertEqual(r.status, 202, r.text)
        self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
        self.assertEqual(r.json(), {
            'status': 'started',
            'machine': 'host',
            'cli': 'claude',
            'jobId': 'cu-job-1',
            'worker': {
                'jobId': 'cu-job-1', 'cli': 'claude', 'state': 'starting',
                'path': '/usr/local/bin/claude', 'fromVersion': '1.0.0',
                'method': 'npm', 'forced': True,
            },
        })
        self.assertEqual(len(events), 1)
        _, argv, timeout = events[0]
        self.assertEqual(argv[0], 'ssh')
        self.assertEqual(timeout, ds.CLIS_LAUNCH_LIMIT)
        self.assertIn('/remote/main/conveyor/lib/portable.sh', argv[-1])
        self.assertIn('p_path', argv[-1])
        self.assertIn('clis update claude --force --json', argv[-1])

        rulings = _read_rulings()
        self.assertEqual(len(rulings), 1)
        self.assertEqual(rulings[0]['user'], 'max')
        self.assertEqual(rulings[0]['answer'], 'claude on host (force)')

        # Two-machine machine='local' runs locally without ssh.
        local_calls = []
        self._mock_run(lambda argv, timeout, **_kw: (
            local_calls.append((argv, timeout)),
            _cp(argv, 0, json.dumps({'ok': True, 'jobId': 'cu-loc-1', 'cli': 'codex', 'state': 'starting'})),
        )[1])
        # A worker in the Board service's cgroup dies on restart.
        with mock.patch.dict(os.environ, INVOCATION_ID='board'), mock.patch('sys.platform', 'linux'):
            r2 = dh.post('/api/clis/update', {'cli': 'codex', 'machine': 'local'}, self.adm)
        self.assertIn('systemd-run --user --scope', local_calls[0][0][-1])
        self.assertEqual(r2.status, 202, r2.text)
        self.assertEqual(r2.json()['machine'], 'local')
        self.assertEqual(r2.json()['jobId'], 'cu-loc-1')
        self.assertEqual(local_calls[0][0][0], 'bash')
        self.assertEqual(local_calls[0][1], ds.CLIS_LAUNCH_LIMIT)
        self.assertIn('clis update codex --json', local_calls[0][0][-1])
        self.assertNotIn('--force', local_calls[0][0][-1])

    def test_timeout_and_dropped_ssh_preserve_ruling_and_get_returns_completed_worker(self):
        # Bug caught: timed-out or dropped-SSH update launch losing its audit row, or subsequent GET /api/clis
        # failing to return the detached worker's completion and history.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')

        # 1. Timeout -> 504, audit row preserved.
        def timeout_run(argv, timeout, **_kw):
            raise subprocess.TimeoutExpired(argv, timeout)

        self._mock_run(timeout_run)
        r_to = dh.post('/api/clis/update', {'cli': 'claude', 'machine': 'host'}, self.adm)
        self.assertEqual(r_to.status, 504, r_to.text)
        self.assertEqual(len(_read_rulings()), 1)
        self.assertEqual(_read_rulings()[0]['answer'], 'claude on host')

        # 2. Dropped SSH (exit 255) -> 502, second audit row preserved.
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 255, '', 'Connection reset'))
        r_drop = dh.post('/api/clis/update', {'cli': 'codex', 'machine': 'host'}, self.adm)
        self.assertEqual(r_drop.status, 502, r_drop.text)
        self.assertEqual(len(_read_rulings()), 2)
        self.assertEqual(_read_rulings()[1]['answer'], 'codex on host')

        # 3. Subsequent GET /api/clis observes the detached worker's terminal state and history.
        completed = _status(
            claude_ver='1.2.0',
            worker={
                'jobId': 'cu-job-after', 'cli': 'claude', 'state': 'done',
                'fromVersion': '1.1.0', 'toVersion': '1.2.0',
                'completedAt': '2026-12-23T19:00:00Z', 'outputTail': TAIL_HOST,
            },
            history=[{
                'jobId': 'cu-job-after', 'ts': '2026-12-23T19:00:00Z', 'cli': 'claude',
                'fromVersion': '1.1.0', 'toVersion': '1.2.0', 'status': 'done',
                'smokeOk': True, 'outputTail': TAIL_HOST,
            }],
        )
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps(completed if argv[0] == 'ssh' else _local_fixture())))
        r_adm = dh.get('/api/clis', self.adm)
        self.assertEqual(r_adm.status, 200, r_adm.text)
        adm_data = r_adm.json()
        self.assertEqual(adm_data['host']['worker']['state'], 'done')
        self.assertEqual(adm_data['host']['worker']['outputTail'], TAIL_HOST)
        self.assertEqual(adm_data['host']['history'][0]['jobId'], 'cu-job-after')
        self.assertEqual(adm_data['host']['history'][0]['outputTail'], TAIL_HOST)

        r_mem = dh.get('/api/clis', self.mem)
        self.assertEqual(r_mem.status, 200, r_mem.text)
        mem_data = r_mem.json()
        self.assertEqual(mem_data['host']['worker']['state'], 'done')
        self.assertNotIn('outputTail', mem_data['host']['worker'])
        self.assertNotIn('outputTail', mem_data['host']['history'][0])


if __name__ == '__main__':
    unittest.main()
