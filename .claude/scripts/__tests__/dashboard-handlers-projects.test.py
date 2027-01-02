# SPDX-License-Identifier: Apache-2.0
"""Tests for /api/projects/* (dashboard_server_projects.py) through Handler in-process
(dashboard_handlers.py): admin-only auth and CSRF on project routes, unsaved tracker testing, async 202 start/retry
with ruling logs, 404 unknown job id and 409 running job id, token isolation across responses/logs/argv/files,
host_argv() routing on two-machine SSH setups, and idempotent host.json record updates."""
import datetime
import json
import os
import shlex
import stat
import subprocess
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, LOG, RULINGS, M, ds

PW_MEMBER = 'ana horse battery'
SECRET = 'tok_super_secret_9876543210'
JOB_1 = 'pa-20261223T010000Z-101-1'
JOB_2 = 'pa-20261223T010500Z-102-2'

OPTIONS_OK = {'starters': ['empty'], 'github': {'installed': True, 'signedIn': True, 'account': 'octo'}}
INSPECT_OK = {
    'source': '/srv/repos/demo',
    'kind': 'folder',
    'remoteUrl': 'https://github.com/example/demo.git',
    'name': 'demo',
    'defaultBranch': 'main',
    'hasUncommittedChanges': False,
    'tracker': {'type': 'github', 'repo': 'example/demo'},
    'questions': [],
}
JOB_RUNNING = {
    'id': JOB_1,
    'kind': 'folder',
    'name': 'newproj',
    'targetDir': '/srv/repos/newproj',
    'state': 'running',
    'steps': [
        {'name': 'check', 'state': 'done', 'lastLine': 'ok', 'reason': None},
        {'name': 'setup', 'state': 'running', 'lastLine': '', 'reason': None},
        {'name': 'doctor', 'state': 'waiting', 'lastLine': '', 'reason': None},
    ],
}
JOB_DONE = {
    **JOB_RUNNING,
    'state': 'done',
    'steps': [
        {'name': 'check', 'state': 'done', 'lastLine': 'ok', 'reason': None},
        {'name': 'setup', 'state': 'done', 'lastLine': 'ok', 'reason': None},
        {'name': 'doctor', 'state': 'done', 'lastLine': 'ok', 'reason': None},
    ],
}

POST_BODIES = (
    ('/api/projects/folders', {}),
    ('/api/projects/inspect', {'target': '/srv/repos/demo'}),
    ('/api/projects/test', {'tracker': {'type': 'github', 'repo': 'example/demo'}}),
    ('/api/projects/start', {'kind': 'add', 'target': '/srv/repos/demo', 'answers': {}}),
    ('/api/projects/retry', {'id': JOB_1}),
    ('/api/projects/copy', {'id': JOB_1}),
    ('/api/projects/register', {'id': JOB_1}),
)


def _cp(argv, rc=0, out='', err=''):
    return subprocess.CompletedProcess(argv, rc, out, err)


def _rulings():
    return [json.loads(line) for line in dh.lines(RULINGS) if line.strip()]


def _wrap_driver(rc=0, stdout='', stderr='', latency_ms=12):
    return json.dumps({'rc': rc, 'stdout': stdout, 'stderr': stderr, 'latencyMs': latency_ms}) + '\n'


def _read_host_json():
    with open(ds.host_path(), encoding='utf-8') as f:
        return json.load(f)


class ProjectsHandlerTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        self.adm = dh.login(trust=True, label='proj-admin')[1]
        self.assertIsNone(dh.cli_add('ana', PW_MEMBER, admin=False))
        self.mem = dh.login(user='ana', password=PW_MEMBER, trust=True, label='proj-mem')[1]
        # The copy to the Board's machine runs on after the case, with a real ssh. dashboard-terminal-remote-projects.test.py
        # tests it. Here each copy is made at once, which takes the job out of the pending file.
        self.enterContext(mock.patch.object(ds, 'start_copy', side_effect=lambda job_id, _main: ds.remove_pending(job_id)))

    def _mock_host(self, target='user@buildhost', host='buildhost', engine=HM):
        return mock.patch.object(ds, 'conveyor_host', return_value=(host, target, engine, {'sample': HM}))

    def test_non_admin_gets_403_and_anon_gets_401_on_project_routes(self):
        # Bug caught: any signed-in non-admin or anonymous caller inspecting, testing, starting, reading, or retrying project jobs.
        for path in ('/api/projects/options', '/api/projects/logins', f'/api/projects/job?id={JOB_1}'):
            self.assertEqual(dh.get(path, self.mem).status, 403, path)
            self.assertEqual(dh.get(path, dh.Jar()).status, 401, path)
        for path, body in POST_BODIES:
            self.assertEqual(dh.post(path, body, self.mem).status, 403, path)
            self.assertEqual(dh.post(path, body, dh.Jar()).status, 401, path)

    def test_cross_site_post_refused_on_all_post_routes(self):
        # Bug caught: CSRF via cross-origin Origin or non-JSON Content-Type triggering project inspection, tests, or jobs.
        for path, body in POST_BODIES:
            self.assertEqual(dh.post(path, body, self.adm, origin='https://evil.example').status, 403, f'origin {path}')
            self.assertEqual(dh.post(path, body, self.adm, ctype='text/plain').status, 403, f'ctype {path}')

    def test_start_returns_202_while_running_and_job_returns_steps(self):
        # Bug caught: POST /api/projects/start blocking or omitting the job id, or GET /api/projects/job dropping steps.
        def fake_run(argv, timeout, env=None, stdin=None):
            if stdin is not None:
                return _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))
            return _cp(argv, 0, json.dumps(JOB_RUNNING))

        with mock.patch.object(ds, 'run_script', side_effect=fake_run):
            r_start = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': '/srv/repos/newproj',
                'answers': {'name': 'newproj'},
            }, self.adm)
            self.assertEqual(r_start.status, 202, r_start.text)
            self.assertEqual(r_start.json(), {'id': JOB_1, 'state': 'running'})
            self.assertEqual(r_start.headers.get('Cache-Control'), 'no-store')

            r_job = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
            self.assertEqual(r_job.status, 200, r_job.text)
            body = r_job.json()
            self.assertEqual(body['id'], JOB_1)
            self.assertEqual(body['state'], 'running')
            self.assertEqual([s['name'] for s in body['steps']], ['check', 'setup', 'doctor'])

    def test_remote_ssh_uses_host_argv_and_get_is_read_only(self):
        # Bug caught: remote build host commands bypassing host_argv(), or GET /api/projects/job writing host.json instead of returning registered.
        host_argv_calls = []
        real_host_argv = ds.host_argv

        def spy_host_argv(target, script):
            host_argv_calls.append((target, script))
            return real_host_argv(target, script)

        def fake_run(argv, timeout, env=None, stdin=None):
            if 'project options --json' in argv[-1]:
                return _cp(argv, 0, json.dumps(OPTIONS_OK))
            if 'tracker auth list --json' in argv[-1]:
                return _cp(argv, 0, json.dumps([{'type': 'github', 'ref': 'demo', 'token': SECRET}]))
            if 'project inspect' in argv[-1]:
                return _cp(argv, 0, json.dumps(INSPECT_OK))
            if 'project status' in argv[-1]:
                return _cp(argv, 0, json.dumps(JOB_DONE))
            if stdin is not None and '"tracker"' in stdin:
                raw_test = json.dumps({
                    'ok': True,
                    'type': 'github',
                    'host': 'github.com',
                    'repo': 'example/demo',
                    'visibility': 'private',
                    'checks': [
                        {'name': 'auth', 'ok': True, 'detail': 'ok'},
                        {'name': 'access', 'ok': True, 'detail': 'ok'},
                        {'name': 'labels', 'ok': True, 'detail': 'ok'},
                        {'name': 'visibility', 'ok': True, 'detail': 'private'},
                    ],
                })
                return _cp(argv, 0, _wrap_driver(0, stdout=raw_test))
            return _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))

        before_host = _read_host_json()
        with (mock.patch.object(ds, 'host_argv', side_effect=spy_host_argv),
              mock.patch.object(ds, 'run_script', side_effect=fake_run)):
            r_opts = dh.get('/api/projects/options', self.adm)
            self.assertEqual(r_opts.status, 200)
            self.assertEqual(r_opts.json().get('folderBase'), os.path.dirname(HM))
            # Bug caught: Review did not know that the Board makes a copy, which Claude Code then trusts.
            self.assertIs(r_opts.json()['copiesHere'], True)
            # A remote wizard must read the build host's names without returning credentials.
            logins = dh.get('/api/projects/logins', self.adm)
            self.assertEqual(logins.json(), {'logins': [{'ref': 'demo', 'type': 'github'}]})
            self.assertEqual(dh.post('/api/projects/inspect', {'target': '/srv/repos/demo'}, self.adm).status, 200)
            self.assertEqual(dh.post('/api/projects/test', {
                'tracker': {'type': 'github', 'repo': 'example/demo'},
            }, self.adm).status, 200)
            self.assertEqual(dh.post('/api/projects/start', {
                'kind': 'create',
                'name': 'newproj',
                'folder': '/srv/repos/newproj',
                'starter': 'empty',
                'home': 'local',
                'answers': {},
            }, self.adm).status, 202)
            r1 = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
            r2 = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
            self.assertEqual(r1.status, 200, r1.text)
            self.assertEqual(r2.status, 200, r2.text)
            self.assertFalse(r1.json()['registered'])
            self.assertFalse(r2.json()['registered'])
            self.assertEqual(dh.post('/api/projects/retry', {'id': JOB_1}, self.adm).status, 202)

        # Bug caught (E5): all routes (options, logins, inspect, test, start, job x2, retry) must pass through host_argv().
        self.assertEqual(len(host_argv_calls), 8)
        self.assertTrue(all(target == 'user@buildhost' for target, _ in host_argv_calls))
        # GET /api/projects/job leaves host.json unchanged; start/retry persist the 0600 pending entry.
        self.assertEqual(_read_host_json(), before_host)
        pend_path = ds.PENDING_PROJECTS_FILE
        self.assertEqual(stat.S_IMODE(os.stat(pend_path).st_mode), 0o600)
        pending = ds.read_pending()
        self.assertEqual([(e['job'], e['host']) for e in pending], [(JOB_1, 'buildhost')])

    def test_remote_host_record_refuses_conflicting_name_and_skips_one_machine(self):
        # Bug caught: overwriting an existing host.json entry with a different main path, or enqueuing/modifying host.json on a local setup.
        dh.host_file([
            {'repo': 'sample', 'main': HM},
            {'repo': 'newproj', 'main': '/srv/other/newproj'},
        ])
        before = _read_host_json()
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(JOB_DONE))):
            r = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
            self.assertEqual(r.status, 200, r.text)
            body = r.json()
            self.assertFalse(body['registered'])
            self.assertFalse(body['registrationPending'])
            self.assertIn('different record named newproj', body['registrationError'])
        self.assertEqual(_read_host_json(), before)

        # Bug caught (E3): poller leaves host.json unchanged, logs the conflict, and keeps the pending entry so fixing
        # the conflict registers the project on the next poll instead of leaving it stranded forever.
        ds.enqueue_pending(JOB_1, 'buildhost')
        poller = ds.PendingProjects(dh.OUT)
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(JOB_DONE))):
            self.assertTrue(poller.poll_once())
        self.assertEqual(_read_host_json(), before)
        self.assertEqual([(e['job'], e['host']) for e in ds.read_pending()], [(JOB_1, 'buildhost')])
        self.assertIn('different record named newproj', LOG.getvalue())

        # Once the owner renames the conflicting record, GET reports registrationPending=True and the next poll adds it.
        dh.host_file([
            {'repo': 'sample', 'main': HM},
            {'repo': 'oldproj', 'main': '/srv/other/newproj'},
        ])
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(JOB_DONE))):
            r_queued = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
            self.assertEqual(r_queued.status, 200, r_queued.text)
            self.assertFalse(r_queued.json()['registered'])
            self.assertTrue(r_queued.json()['registrationPending'])
            self.assertNotIn('registrationError', r_queued.json())
            self.assertFalse(poller.poll_once())
        self.assertEqual(ds.read_pending(), [])
        self.assertIn({'repo': 'newproj', 'main': '/srv/repos/newproj'}, _read_host_json()['records'])

        # Bug caught: the page told the user of an unqueued done job to edit conveyor/host.json by hand.
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps({**JOB_DONE, 'id': JOB_2, 'name': 'legacy', 'targetDir': '/srv/repos/legacy'}))):
            r_legacy = dh.get(f'/api/projects/job?id={JOB_2}', self.adm)
            self.assertEqual(r_legacy.status, 200, r_legacy.text)
            self.assertFalse(r_legacy.json()['registered'])
            self.assertFalse(r_legacy.json()['registrationPending'])
            err = r_legacy.json()['registrationError']
            self.assertIn('not on the Board yet', err)
            self.assertNotIn('host.json', err)

        # Reset host.json. On one machine the job waits too, for the Board to turn the Conveyor plugin on at its end.
        dh.host_file([
            {'repo': 'sample', 'main': HM},
            {'repo': 'newproj', 'main': '/srv/other/newproj'},
        ])
        before = _read_host_json()
        with (self._mock_host(target=None, host='local', engine=M),
              mock.patch.object(ds, 'run_script', side_effect=lambda argv, *a, **k: _cp(
                  argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n') if k.get('stdin') is not None else json.dumps(JOB_DONE)))):
            r_start = dh.post('/api/projects/start', {
                'kind': 'add', 'target': '/srv/repos/newproj', 'answers': {'name': 'newproj'},
            }, self.adm)
            self.assertEqual(r_start.status, 202, r_start.text)
            r = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
            self.assertEqual(r.status, 200, r.text)
            self.assertFalse(r.json()['registered'])
        self.assertEqual([(e['job'], e['host']) for e in ds.read_pending()], [(JOB_1, 'local')])
        ds.remove_pending(JOB_1)
        self.assertEqual(_read_host_json(), before)

    def test_poller_registers_finished_remote_job_without_status_get(self):
        # Bug caught (D1): finished remote project never registered when the page is closed (no GET /api/projects/job sent).
        job_state = {'doc': JOB_RUNNING}
        checked = threading.Event()
        ssh_calls = []

        def fake_run(argv, timeout, env=None, stdin=None):
            if stdin is not None:
                return _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))
            ssh_calls.append(argv[-1])
            checked.set()
            return _cp(argv, 0, json.dumps(job_state['doc']))

        poller = ds.PendingProjects(dh.OUT, interval=0.05)
        ds.POLLER[0] = poller
        thread = threading.Thread(target=poller.run, daemon=True)
        try:
            with mock.patch.object(ds, 'run_script', side_effect=fake_run):
                # Idle poller makes no SSH calls when nothing is pending.
                self.assertFalse(poller.poll_once())
                self.assertEqual(ssh_calls, [])

                thread.start()
                r_start = dh.post('/api/projects/start', {
                    'kind': 'add', 'target': '/srv/repos/newproj', 'answers': {'name': 'newproj'},
                }, self.adm)
                self.assertEqual(r_start.status, 202, r_start.text)
                self.assertTrue(checked.wait(timeout=5), 'poller did not check pending remote job')
                self.assertEqual(stat.S_IMODE(os.stat(ds.PENDING_PROJECTS_FILE).st_mode), 0o600)
                self.assertEqual(len(ds.read_pending()), 1)

                # Transition remote job to done without sending any GET /api/projects/job request.
                done_checked = threading.Event()
                orig_run = fake_run

                def run_done(argv, timeout, env=None, stdin=None):
                    res = orig_run(argv, timeout, env=env, stdin=stdin)
                    done_checked.set()
                    return res

                job_state['doc'] = JOB_DONE
                with mock.patch.object(ds, 'run_script', side_effect=run_done):
                    poller.wake()
                    self.assertTrue(done_checked.wait(timeout=5), 'poller did not re-check finished remote job')
                    # One final poll_once guarantees host.json write finished before asserting.
                    poller.poll_once()
        finally:
            poller.stop()
            ds.POLLER[0] = None
            thread.join(timeout=5)

        self.assertEqual(ds.read_pending(), [])
        doc = _read_host_json()
        self.assertIn({'repo': 'newproj', 'main': '/srv/repos/newproj'}, doc['records'])
        self.assertIn({'repo': 'newproj', 'main': '/srv/repos/newproj'}, ds.read_host_file(M)['records'])

    def test_poller_resumes_pending_remote_job_after_server_restart(self):
        # Bug caught (D2): restarting the Board server while a remote job runs lost track of the pending registration.
        def start_run(argv, timeout, env=None, stdin=None):
            if stdin is not None:
                return _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))
            return _cp(argv, 0, json.dumps(JOB_RUNNING))

        poller1 = ds.PendingProjects(dh.OUT, interval=60.0)
        ds.POLLER[0] = poller1
        with mock.patch.object(ds, 'run_script', side_effect=start_run):
            r_start = dh.post('/api/projects/start', {
                'kind': 'add', 'target': '/srv/repos/newproj', 'answers': {'name': 'newproj'},
            }, self.adm)
            self.assertEqual(r_start.status, 202, r_start.text)
            self.assertTrue(poller1.poll_once())
        poller1.stop()
        ds.POLLER[0] = None

        # Simulate server restart: in-memory state cleared, pending file preserved on disk with mode 0600.
        dh.restart()
        self.assertEqual(stat.S_IMODE(os.stat(ds.PENDING_PROJECTS_FILE).st_mode), 0o600)
        self.assertEqual([(e['job'], e['host']) for e in ds.read_pending()], [(JOB_1, 'buildhost')])

        registered = threading.Event()

        def done_run(argv, timeout, env=None, stdin=None):
            return _cp(argv, 0, json.dumps(JOB_DONE))

        poller2 = ds.PendingProjects(dh.OUT, interval=60.0)
        real_poll_once = poller2.poll_once

        def tracked_poll():
            more = real_poll_once()
            if not more:
                registered.set()
            return more

        poller2.poll_once = tracked_poll
        ds.POLLER[0] = poller2
        thread2 = threading.Thread(target=poller2.run, daemon=True)
        try:
            with mock.patch.object(ds, 'run_script', side_effect=done_run):
                thread2.start()
                self.assertTrue(registered.wait(timeout=5), 'restarted poller did not register finished remote job')
        finally:
            poller2.stop()
            ds.POLLER[0] = None
            thread2.join(timeout=5)

        self.assertEqual(ds.read_pending(), [])
        self.assertIn({'repo': 'newproj', 'main': '/srv/repos/newproj'}, ds.read_host_file(M)['records'])

    def test_status_get_of_finished_job_writes_no_file(self):
        # Bug caught (D3): GET /api/projects/job wrote host.json, lock files, or pending files when inspecting a done job.
        hpath = ds.host_path()
        hdir = os.path.dirname(hpath)
        auth_dir = os.path.dirname(ds.AUTH)

        def snapshot(folder):
            return {
                name: (os.stat(os.path.join(folder, name)).st_mtime_ns, os.path.getsize(os.path.join(folder, name)))
                for name in sorted(os.listdir(folder))
            }

        before_h = snapshot(hdir)
        before_a = snapshot(auth_dir)
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(JOB_DONE))):
            r_unreg = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
        self.assertEqual(r_unreg.status, 200, r_unreg.text)
        self.assertFalse(r_unreg.json()['registered'])
        self.assertEqual(snapshot(hdir), before_h)
        self.assertEqual(snapshot(auth_dir), before_a)

        # Idempotent _ensure_host_record adds once and returns False on repeat; subsequent GET reports registered=True without writing.
        self.assertTrue(ds._ensure_host_record('newproj', '/srv/repos/newproj'))
        self.assertFalse(ds._ensure_host_record('newproj', '/srv/repos/newproj'))
        after_h = snapshot(hdir)
        after_a = snapshot(auth_dir)
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(JOB_DONE))):
            r_reg = dh.get(f'/api/projects/job?id={JOB_1}', self.adm)
        self.assertEqual(r_reg.status, 200, r_reg.text)
        self.assertTrue(r_reg.json()['registered'])
        self.assertEqual(snapshot(hdir), after_h)
        self.assertEqual(snapshot(auth_dir), after_a)

    def test_poller_failed_retry_unreachable_and_expiry_rules(self):
        # Bug caught: a failed job or an unreachable host dropped the entry, expired (>7d) entry polled SSH forever, or a
        # Board retry waited for the 5 minutes of the failed read before it.
        poller = ds.PendingProjects(dh.OUT)
        job_failed = {**JOB_RUNNING, 'state': 'failed'}

        # Unreachable host (ssh rc 255) keeps the entry.
        ds.enqueue_pending(JOB_1, 'buildhost')
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 255, '', 'connection refused')):
            self.assertTrue(poller.poll_once())
        self.assertEqual([e['job'] for e in ds.read_pending()], [JOB_1])

        # A failed job keeps its entry. A retry from the Board is read at the next poll.
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(job_failed))):
            self.assertTrue(poller.poll_once())
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))):
            self.assertEqual(dh.post('/api/projects/retry', {'id': JOB_1}, self.adm).status, 202)

        # A retry that arrives during the read of the failed job must not wait for that read's 5 minutes.
        def retry_during_poll(argv, timeout, env=None, stdin=None):
            ds.enqueue_pending(JOB_1, 'buildhost')
            return _cp(argv, 0, json.dumps(job_failed))

        for _ in range(2):
            with mock.patch.object(ds, 'run_script', side_effect=retry_during_poll) as read:
                self.assertTrue(poller.poll_once())
                read.assert_called_once()
        self.assertEqual([e['job'] for e in ds.read_pending()], [JOB_1])

        # Entry older than 7 days is removed with a server log line and no SSH call.
        old_at = (datetime.datetime.now(datetime.timezone(datetime.timedelta(0))) - datetime.timedelta(days=8)).strftime('%Y-%m-%dT%H:%M:%SZ')  # Python 3.9+; ruff 0.17 enables UP017 by default
        ds.enqueue_pending(JOB_2, 'buildhost', at=old_at)
        ds.remove_pending(JOB_1)
        with mock.patch.object(ds, 'run_script') as spy_run:
            self.assertFalse(poller.poll_once())
            spy_run.assert_not_called()
        self.assertEqual(ds.read_pending(), [])
        self.assertIn(JOB_2, LOG.getvalue())
        self.assertIn('older than 7 days', LOG.getvalue())

        # Bug caught (F2): a failing closing read returned False with no log, leaving pending jobs unpolled.
        ds.enqueue_pending(JOB_1, 'buildhost')
        saved = ds.read_pending()
        for err in (OSError('disk error'), ValueError('corrupt pending file')):
            before = len(LOG.getvalue())
            with (mock.patch.object(ds._projects_pending, 'read_pending', side_effect=[saved, err]),
                  mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(JOB_RUNNING)))):
                self.assertTrue(poller.poll_once())
            self.assertIn(str(err), LOG.getvalue()[before:])
        ds.remove_pending(JOB_1)

    def test_token_never_leaks_in_response_logs_or_argv(self):
        # Bug caught: raw token appearing in HTTP responses, ruling logs, stderr logs, command argv, or temp answers files.
        seen_argv = []
        seen_stdin = []
        seen_files = []

        def fake_run(argv, timeout, env=None, stdin=None):
            seen_argv.append(list(argv))
            seen_stdin.append(stdin)
            # Execute the real host driver with a stub conveyor.sh that echoes the token back on stderr and checks answers file.
            stub = os.path.join(HM, 'conveyor', 'conveyor.sh')
            dh.write(stub, f'''#!/usr/bin/env bash
for a in "$@"; do
  if [ "$prev" = "--answers" ]; then cat "$a" > "{dh.F}/seen-answers.json"; fi
  prev=$a
done
if [ "$1" = "tracker" ]; then
  echo '{{"ok":false,"type":"gitlab","host":"gitlab.example.com","repo":"g/p","checks":[{{"name":"auth","ok":false,"detail":"bad {SECRET}"}}]}}'
  exit 1
fi
echo "failed with {SECRET}" >&2
exit 1
''', 0o755)
            # Run the generated bash script locally through bash -c (replacing ssh).
            res = subprocess.run(['bash', '-c', argv[-1]], input=stdin, capture_output=True, text=True, timeout=15, check=False)
            ans_path = os.path.join(dh.F, 'seen-answers.json')
            if os.path.isfile(ans_path):
                seen_files.append(dh.read(ans_path))
                os.remove(ans_path)
            return res

        with mock.patch.object(ds, 'run_script', side_effect=fake_run):
            r_test = dh.post('/api/projects/test', {
                'tracker': {'type': 'gitlab', 'host': 'gitlab.example.com', 'repo': 'g/p'},
                'auth': {'ref': 'gl-tok', 'type': 'gitlab', 'method': 'token', 'token': SECRET},
            }, self.adm)
            r_start = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': 'https://gitlab.example.com/g/p.git',
                'answers': {
                    'targetDir': '/srv/repos/gp',
                    'tracker': {'type': 'gitlab', 'host': 'gitlab.example.com', 'repo': 'g/p', 'authRef': 'gl-tok'},
                    'authRef': {'ref': 'gl-tok', 'type': 'gitlab', 'method': 'token', 'host': 'gitlab.example.com'},
                },
                'token': SECRET,
            }, self.adm)
            r_retry = dh.post('/api/projects/retry', {'id': JOB_1, 'token': SECRET}, self.adm)

        self.assertEqual(r_test.status, 200, r_test.text)
        self.assertEqual(r_start.status, 409, r_start.text)
        self.assertEqual(r_retry.status, 502, r_retry.text)
        for resp in (r_test.text, r_start.text, r_retry.text):
            self.assertNotIn(SECRET, resp)
            self.assertIn('[redacted]', resp)
        for argv in seen_argv:
            self.assertNotIn(SECRET, ' '.join(argv))
        self.assertTrue(all(SECRET in (s or '') for s in seen_stdin))
        self.assertTrue(seen_files)
        for ans_txt in seen_files:
            self.assertNotIn(SECRET, ans_txt)
        self.assertNotIn(SECRET, LOG.getvalue())
        self.assertNotIn(SECRET, json.dumps(_rulings()))

    def test_start_and_retry_each_log_one_ruling_row_with_user_and_no_secret(self):
        # Bugs caught: missing or secret-bearing ruling log rows; a retry reply without the notice that the token was not used.
        said = f'project job {JOB_1} has saved its login already: the retry uses that login, not the token on stdin'
        def fake_run(argv, timeout, env=None, stdin=None):
            return _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n', stderr=f'bash: setlocale\nconveyor: {said}\n'))

        with mock.patch.object(ds, 'run_script', side_effect=fake_run):
            r_start = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': 'https://gitlab.example.com/g/p.git',
                'answers': {'authRef': {'ref': 'gl-tok', 'type': 'gitlab', 'method': 'token'}},
                'token': SECRET,
            }, self.adm)
            r_retry = dh.post('/api/projects/retry', {'id': JOB_1, 'token': SECRET}, self.adm)

        self.assertEqual(r_start.status, 202, r_start.text)
        self.assertEqual(r_retry.status, 202, r_retry.text)
        self.assertEqual(r_retry.json(), {'id': JOB_1, 'state': 'running', 'notice': said})
        rows = _rulings()
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0]['question'], 'Board project add')
        self.assertEqual(rows[0]['user'], 'max')
        self.assertIn(JOB_1, rows[0]['answer'])
        self.assertEqual(rows[1]['question'], 'Board project retry')
        self.assertEqual(rows[1]['user'], 'max')
        self.assertEqual(rows[1]['answer'], JOB_1)
        self.assertNotIn(SECRET, json.dumps(rows))

    def test_unknown_job_returns_404_and_running_job_returns_409_with_id(self):
        # Bug caught: unknown job ids returning 502 instead of 404, or start/retry during an active job dropping the running job id.
        def fake_run(argv, timeout, env=None, stdin=None):
            if 'project status' in argv[-1]:
                return _cp(argv, 1, '', f'conveyor: project job {JOB_2} not found\n')
            payload = json.loads(stdin or '{}')
            if payload.get('cliArgs', [''])[0] == 'retry' and payload['cliArgs'][1] == JOB_2:
                return _cp(argv, 0, _wrap_driver(1, stderr=f'conveyor: project job {JOB_2} not found\n'))
            return _cp(argv, 0, _wrap_driver(1, stderr=f'conveyor: project job {JOB_1} is already running\n'))

        with mock.patch.object(ds, 'run_script', side_effect=fake_run):
            r_job = dh.get(f'/api/projects/job?id={JOB_2}', self.adm)
            self.assertEqual(r_job.status, 404, r_job.text)

            r_retry_missing = dh.post('/api/projects/retry', {'id': JOB_2}, self.adm)
            self.assertEqual(r_retry_missing.status, 404, r_retry_missing.text)

            r_start_busy = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': '/srv/repos/demo',
                'answers': {},
            }, self.adm)
            self.assertEqual(r_start_busy.status, 409, r_start_busy.text)
            self.assertEqual(r_start_busy.json().get('runningJobId'), JOB_1)

            r_retry_busy = dh.post('/api/projects/retry', {'id': JOB_1}, self.adm)
            self.assertEqual(r_retry_busy.status, 409, r_retry_busy.text)
            self.assertEqual(r_retry_busy.json().get('runningJobId'), JOB_1)

        # Bad job id shape is refused with 400.
        self.assertEqual(dh.get('/api/projects/job?id=../etc/passwd', self.adm).status, 400)
        self.assertEqual(dh.post('/api/projects/retry', {'id': '../bad'}, self.adm).status, 400)

    def test_retry_gives_the_worker_the_changed_answers(self):
        # Bug caught: the Board dropped the new answers of a retry, so setup read the first, missing key file again. The
        # engine and its worker are the real ones: only the worker shows which answers setup read.
        repo, bin_dir = os.path.join(dh.F, 'retry-repo'), os.path.join(dh.F, 'retry-bin')
        who = ['-c', 'user.name=Dana', '-c', 'user.email=dana@example.com']
        # The project's origin is a folder, so that no step asks a network host. The -c after clone stays in its config.
        for args in (['init', '-q', f'{repo}.origin'],
                     ['-C', f'{repo}.origin', *who, 'commit', '-q', '--allow-empty', '-m', 'first'],
                     ['clone', '-q', *who, f'{repo}.origin', repo]):
            subprocess.run(['git', *args], check=True)
        # stub: claude and codex, so no real CLI runs; systemctl, so the worker starts without the host's systemd.
        for name in ('claude', 'codex', 'systemctl'):
            dh.write(os.path.join(bin_dir, name), '#!/usr/bin/env bash\nexit 1\n', 0o755)
        machine = os.path.join(os.environ['XDG_CONFIG_HOME'], 'conveyor', 'machine')
        given = ['--owner', 'Dana', '--product', 'src/', '--test', 't', '--fast-lane', 'no', '--research-lane', 'no',
                 '--spine', 'no', '--survey', 'no', '--pin', '--claude-key']

        def setup_reason(path, key_file, **body):
            reply = dh.post(path, {**body, 'answers': {'setupArgs': [*given, key_file]}}, self.adm)
            self.assertEqual(reply.status, 202, reply.text)
            job_id = reply.json()['id']
            # The worker holds this lock from before the reply until its last write.
            subprocess.run(['flock', '-w', '60', os.path.join(machine, 'project-add.lock'), 'true'], check=True)
            with open(os.path.join(machine, 'project-jobs', f'{job_id}.state.json'), encoding='utf-8') as f:
                steps = json.load(f)['steps']
            return job_id, next(s['reason'] for s in steps if s['name'] == 'setup') or steps

        with self._mock_host(target=None, engine=dh.ROOT), \
                mock.patch.dict(os.environ, PATH=bin_dir + os.pathsep + os.environ['PATH']):
            first, second = os.path.join(dh.F, 'no-such-key-1'), os.path.join(dh.F, 'no-such-key-2')
            job_id, reason = setup_reason('/api/projects/start', first, kind='add', target=repo)
            self.assertIn(first, reason)
            self.assertIn(second, setup_reason('/api/projects/retry', second, id=job_id)[1])

    def test_validation_rejects_secrets_in_answers_and_mismatched_auth(self):
        # Bug caught: accepting secrets inside answers/tracker, mismatched auth/tracker types, or unsupported flags for local home.
        # Secret inside tracker
        r = dh.post('/api/projects/test', {'tracker': {'type': 'github', 'token': SECRET}}, self.adm)
        self.assertEqual(r.status, 400, r.text)
        self.assertNotIn(SECRET, r.text)
        # Mismatched auth type
        r = dh.post('/api/projects/test', {
            'tracker': {'type': 'github'},
            'auth': {'ref': 'gl', 'type': 'gitlab', 'method': 'cli'},
        }, self.adm)
        self.assertEqual(r.status, 400, r.text)
        # Secret inside answers
        r = dh.post('/api/projects/start', {
            'kind': 'add',
            'target': '/srv/repos/demo',
            'answers': {'authRef': {'ref': 'gl', 'type': 'gitlab', 'method': 'token', 'token': SECRET}},
        }, self.adm)
        self.assertEqual(r.status, 400, r.text)
        self.assertNotIn(SECRET, r.text)
        # Token without authRef.method == 'token'
        r = dh.post('/api/projects/start', {
            'kind': 'add',
            'target': '/srv/repos/demo',
            'answers': {},
            'token': SECRET,
        }, self.adm)
        self.assertEqual(r.status, 400, r.text)
        self.assertNotIn(SECRET, r.text)
        # public with home='local'
        r = dh.post('/api/projects/start', {
            'kind': 'create',
            'name': 'demo',
            'folder': '/srv/repos/demo',
            'starter': 'empty',
            'home': 'local',
            'public': True,
            'answers': {},
        }, self.adm)
        self.assertEqual(r.status, 400, r.text)

    def _run_test_driver_stub(self, seen_cfgs):
        def fake_run(argv, timeout, env=None, stdin=None):
            stub = os.path.join(HM, 'conveyor', 'conveyor.sh')
            dh.write(stub, f'''#!/usr/bin/env bash
prev=""
cfg=""
for a in "$@"; do
  if [ "$prev" = "--config" ]; then cfg=$a; fi
  prev=$a
done
cat "$cfg" > "{dh.F}/seen-tracker-cfg.json"
python3 - "$cfg" <<'PY'
import json, sys
c = json.load(open(sys.argv[1], encoding='utf-8'))
if c['type'] == 'linear':
    print(json.dumps({{
        'ok': True, 'type': 'linear', 'host': 'api.linear.app', 'repo': None, 'visibility': 'private',
        'checks': [
            {{'name': 'config', 'ok': True, 'detail': 'linear'}},
            {{'name': 'auth', 'ok': True, 'detail': 'ok'}},
            {{'name': 'team', 'ok': True, 'detail': 'team ENG'}},
            {{'name': 'states', 'ok': True, 'detail': 'states ok'}},
            {{'name': 'labels', 'ok': True, 'detail': 'labels ok'}},
            {{'name': 'forge', 'ok': c.get('forge') == 'none', 'detail': 'forge none' if c.get('forge') == 'none' else 'no git checkout'}},
        ],
    }}))
elif c['type'] == 'gitlab':
    print(json.dumps({{
        'ok': True, 'type': 'gitlab', 'host': c.get('host'), 'repo': c.get('repo'), 'visibility': 'private',
        'checks': [
            {{'name': 'auth', 'ok': True, 'detail': 'ok'}},
            {{'name': 'access', 'ok': True, 'detail': 'ok'}},
            {{'name': 'labels', 'ok': True, 'detail': 'ok'}},
            {{'name': 'visibility', 'ok': True, 'detail': 'private'}},
        ],
    }}))
else:
    print(json.dumps({{
        'ok': True, 'type': 'local', 'checks': [
            {{'name': 'config', 'ok': True, 'detail': 'local'}},
            {{'name': 'auth', 'ok': True, 'detail': 'no auth'}},
            {{'name': 'storage', 'ok': True, 'detail': 'writable'}},
        ],
    }}))
PY
''', 0o755)
            # Point PYTHONPATH at PLUGIN_ROOT/conveyor for pylib imports while engine stays HM (stubbed conveyor.sh).
            old_pp = f'PYTHONPATH={shlex.quote(HM + "/conveyor")}'
            new_pp = f'PYTHONPATH={shlex.quote(os.path.join(ds.PLUGIN_ROOT, "conveyor"))}'
            self.assertIn(old_pp, argv[-1])
            script = argv[-1].replace(old_pp, new_pp, 1)
            res = subprocess.run(['bash', '-c', script], input=stdin, capture_output=True, text=True, timeout=15, check=False)
            cfg_path = os.path.join(dh.F, 'seen-tracker-cfg.json')
            if os.path.isfile(cfg_path):
                seen_cfgs.append(json.loads(dh.read(cfg_path)))
                os.remove(cfg_path)
            return res

        return fake_run

    def test_unsaved_linear_and_local_tracker_checks_succeed(self):
        # Bug caught (E1): unsaved Linear and local tracker tests failed because raw checks lacked access/visibility
        # and Linear forge pairing failed inside an empty temp dir instead of using remoteUrl.
        seen_cfgs = []
        with mock.patch.object(ds, 'run_script', side_effect=self._run_test_driver_stub(seen_cfgs)):
            r_ln = dh.post('/api/projects/test', {
                'tracker': {'type': 'linear', 'team': 'ENG'},
                'auth': {'ref': 'ln-tok', 'type': 'linear', 'method': 'token', 'token': SECRET},
                'remoteUrl': 'https://github.com/example/demo.git',
            }, self.adm)
            r_ln_bad_forge = dh.post('/api/projects/test', {
                'tracker': {'type': 'linear', 'team': 'ENG'},
                'auth': {'ref': 'ln-tok', 'type': 'linear', 'method': 'token', 'token': SECRET},
                'remoteUrl': 'ssh://git@internal.example/demo.git',
            }, self.adm)
            r_loc = dh.post('/api/projects/test', {
                'tracker': {'type': 'local', 'storage': 'state'},
            }, self.adm)

        self.assertEqual(r_ln.status, 200, r_ln.text)
        ln_body = r_ln.json()
        self.assertTrue(ln_body['ok'], ln_body)
        self.assertTrue(all(c['ok'] for c in ln_body['checks']), ln_body)
        self.assertEqual(seen_cfgs[0].get('forge'), 'none')
        self.assertNotIn(SECRET, r_ln.text)

        self.assertEqual(r_ln_bad_forge.status, 200, r_ln_bad_forge.text)
        bad_body = r_ln_bad_forge.json()
        self.assertFalse(bad_body['ok'], bad_body)
        by_name = {c['name']: c for c in bad_body['checks']}
        self.assertFalse(by_name['access']['ok'], bad_body)
        self.assertIn('forge:', by_name['access']['detail'])
        self.assertNotIn(SECRET, r_ln_bad_forge.text)

        self.assertEqual(r_loc.status, 200, r_loc.text)
        loc_body = r_loc.json()
        self.assertTrue(loc_body['ok'], loc_body)
        self.assertEqual([c['name'] for c in loc_body['checks']], ['auth', 'access', 'labels', 'visibility'])
        self.assertTrue(all(c['ok'] for c in loc_body['checks']), loc_body)

    def test_url_credentials_and_bad_remote_url_rejected(self):
        # Bug caught (E3/E4): inspect/start passing URL credentials into argv, and bad remoteUrl swallowed instead of 400.
        bad_targets = (
            f'https://{SECRET}@github.com/example/demo.git',
            f'ssh://user:{SECRET}@github.com/example/demo.git',
            f'user:{SECRET}@github.com:example/demo.git',
        )
        with mock.patch.object(ds, 'run_script') as spy_run:
            for target in bad_targets:
                r_ins = dh.post('/api/projects/inspect', {'target': target}, self.adm)
                self.assertEqual(r_ins.status, 400, f'inspect {target}: {r_ins.text}')
                self.assertNotIn(SECRET, r_ins.text)

                r_add = dh.post('/api/projects/start', {'kind': 'add', 'target': target, 'answers': {}}, self.adm)
                self.assertEqual(r_add.status, 400, f'start add {target}: {r_add.text}')
                self.assertNotIn(SECRET, r_add.text)

            r_bad_remote = dh.post('/api/projects/test', {
                'tracker': {'type': 'github'},
                'remoteUrl': 'ssh://[bad/x',
            }, self.adm)
            self.assertEqual(r_bad_remote.status, 400, r_bad_remote.text)
            spy_run.assert_not_called()

        # Valid SSH URL without password and folder paths remain accepted.
        with mock.patch.object(ds, 'run_script', return_value=_cp(['ssh'], 0, json.dumps(INSPECT_OK))):
            r_ok_ssh = dh.post('/api/projects/inspect', {'target': 'ssh://git@github.com/example/demo.git'}, self.adm)
            self.assertEqual(r_ok_ssh.status, 200, r_ok_ssh.text)
            r_ok_dir = dh.post('/api/projects/inspect', {'target': '/srv/repos/demo'}, self.adm)
            self.assertEqual(r_ok_dir.status, 200, r_ok_dir.text)

        # Bug caught (E4): driver itself must report rc=2 instead of swallowing parse_remote() ValueError.
        proj_mod = __import__('dashboard_server_projects')
        res = subprocess.run(
            ['python3', '-S', '-c', proj_mod._PROJECT_TEST_DRIVER],
            env={**os.environ, 'PYTHONPATH': os.path.join(ds.PLUGIN_ROOT, 'conveyor')},
            input=json.dumps({'engine': ds.PLUGIN_ROOT, 'tracker': {'type': 'github'}, 'auth': None, 'remoteUrl': 'ssh://[bad/x'}),
            capture_output=True, text=True, timeout=15, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        wrap = json.loads(res.stdout.strip().splitlines()[-1])
        self.assertEqual(wrap['rc'], 2, wrap)
        self.assertIn('invalid remoteUrl', wrap['stderr'])

    def test_remote_url_allows_http_and_local_folder_origins(self):
        # Bug caught (E6): POST /api/projects/test and its driver refused http:// and local directory remoteUrl values
        # that POST /api/projects/inspect itself returns for folder origins.
        seen_cfgs = []
        with mock.patch.object(ds, 'run_script', side_effect=self._run_test_driver_stub(seen_cfgs)):
            r_http = dh.post('/api/projects/test', {
                'tracker': {'type': 'gitlab'},
                'remoteUrl': 'http://gitlab.example.com/g/p.git',
            }, self.adm)
            r_dir = dh.post('/api/projects/test', {
                'tracker': {'type': 'local', 'storage': 'state'},
                'remoteUrl': '/srv/repos/origin.git',
            }, self.adm)
            r_rel = dh.post('/api/projects/test', {
                'tracker': {'type': 'local', 'storage': 'state'},
                'remoteUrl': '../origin.git',
            }, self.adm)
            r_file = dh.post('/api/projects/test', {
                'tracker': {'type': 'local', 'storage': 'state'},
                'remoteUrl': 'file:///srv/repos/origin.git',
            }, self.adm)

        self.assertEqual(r_http.status, 200, r_http.text)
        self.assertTrue(r_http.json()['ok'], r_http.text)
        self.assertEqual(seen_cfgs[0].get('host'), 'gitlab.example.com')
        self.assertEqual(seen_cfgs[0].get('repo'), 'g/p')
        for r in (r_dir, r_rel, r_file):
            self.assertEqual(r.status, 200, r.text)
            self.assertTrue(r.json()['ok'], r.text)

        # Credentials and malformed addresses on the expanded remoteUrl schemes remain refused.
        bad_remotes = (
            f'http://{SECRET}@gitlab.example.com/g/p.git',
            f'git+ssh://user:{SECRET}@example.com/org/repo.git',
            f'git://{SECRET}@example.com/org/repo.git',
            f'file://user:{SECRET}@host/srv/repos/origin.git',
            'http://[bad/x',
            'ftp://example.com/g/p.git',
        )
        with mock.patch.object(ds, 'run_script') as spy_run:
            for remote_url in bad_remotes:
                r = dh.post('/api/projects/test', {'tracker': {'type': 'gitlab'}, 'remoteUrl': remote_url}, self.adm)
                self.assertEqual(r.status, 400, f'{remote_url}: {r.text}')
                self.assertNotIn(SECRET, r.text)
            spy_run.assert_not_called()


    def test_options_folder_base_skips_root_and_bad_paths(self):
        # Bug caught (E3): GET /api/projects/options proposed /repos/<name> instead of deriving a parent folder
        # from host.json records, or returned '/' / traversed paths.
        base_fn = ds._default_folder_base
        self.assertEqual(base_fn({'root': '/demo', 'bad': '/a/../b', 'ok': '/home/dev/work/app/'}), '/home/dev/work')
        self.assertIsNone(base_fn({'root': '/demo'}))
        self.assertIsNone(base_fn({}))

    def test_projects_post_test_auth_only_uses_check_tracker_and_validates(self):
        # Bug caught (E11): POST /api/projects/test ran reach_check() on an uncreated GitHub repo instead of authOnly.
        for bad in (
            {'tracker': {'type': 'github'}, 'authOnly': 'yes'},
            {'tracker': {'type': 'linear', 'team': 'ENG'}, 'authOnly': True},
        ):
            with self.subTest(bad=bad), mock.patch.object(ds, 'run_script') as spy_run:
                r = dh.post('/api/projects/test', bad, self.adm)
                self.assertEqual(r.status, 400, r.text)
                self.assertNotIn(SECRET, r.text)
                spy_run.assert_not_called()

        # Run the real _PROJECT_TEST_DRIVER -> pylib.project _check-tracker handoff with a fake gh on PATH.
        bin_dir = os.path.join(dh.F, 'authonly-bin')
        gh_path = os.path.join(bin_dir, 'gh')
        # stub: simulate gh auth token succeeding while gh repo view fails for an uncreated GitHub repo.
        dh.write(gh_path, '#!/usr/bin/env bash\nif [ "$1" = "auth" ] && [ "$2" = "token" ]; then echo "gho_fake"; exit 0; fi\necho "repo not found" >&2\nexit 1\n', 0o755)
        gh_fail_dir = os.path.join(dh.F, 'authonly-bin-fail')
        gh_fail = os.path.join(gh_fail_dir, 'gh')
        # stub: a signed-out CLI can only see the credential supplied by Test connection.
        dh.write(gh_fail, '#!/usr/bin/env bash\n'
                 'if [[ $1 == auth && $2 == token && $GH_TOKEN == "$EXPECTED_TOKEN" ]]; then echo ok; exit 0; fi\n'
                 'echo "not logged into github" >&2\nexit 1\n', 0o755)

        def run_local(extra_path):
            def _fn(argv, timeout, env=None, stdin=None):
                child_env = dict(os.environ, PATH=f'{extra_path}:{os.environ.get("PATH", "")}')
                child_env['EXPECTED_TOKEN'] = SECRET
                return subprocess.run(['bash', '-c', argv[-1]], input=stdin, env=child_env, capture_output=True, text=True, timeout=15, check=False)
            return _fn

        with mock.patch.object(ds, 'run_script', side_effect=run_local(bin_dir)):
            r_ok = dh.post('/api/projects/test', {
                'tracker': {'type': 'github', 'repo': 'octo-user/new-app', 'visibility': 'private'},
                'authOnly': True,
            }, self.adm)
        self.assertEqual(r_ok.status, 200, r_ok.text)
        ok_body = r_ok.json()
        self.assertTrue(ok_body['ok'], ok_body)
        self.assertEqual(ok_body['repo'], 'octo-user/new-app')
        self.assertEqual([c['name'] for c in ok_body['checks']], ['auth', 'access', 'labels', 'visibility'])
        self.assertTrue(all(c['ok'] for c in ok_body['checks']), ok_body)

        with mock.patch.object(ds, 'run_script', side_effect=run_local(gh_fail_dir)):
            # Planned repositories used to reject token and env logins or drop them before _check-tracker.
            for auth in ({'method': 'token', 'token': SECRET}, {'method': 'env', 'envVar': 'EXPECTED_TOKEN'}):
                result = dh.post('/api/projects/test', {
                    'tracker': {'type': 'github', 'repo': 'octo-user/new-app'},
                    'auth': {'ref': 'gh-t', 'type': 'github', **auth},
                    'authOnly': True,
                }, self.adm)
                self.assertEqual(result.status, 200, result.text)
                self.assertNotIn(SECRET, result.text)
                self.assertTrue(result.json()['ok'], result.text)
            r_bad = dh.post('/api/projects/test', {
                'tracker': {'type': 'github', 'repo': 'octo-user/new-app'},
                'authOnly': True,
            }, self.adm)
        self.assertEqual(r_bad.status, 200, r_bad.text)
        bad_body = r_bad.json()
        self.assertFalse(bad_body['ok'], bad_body)
        self.assertFalse(bad_body['checks'][0]['ok'], bad_body)
        self.assertIn('not logged into github', bad_body['checks'][0]['detail'])

    def test_start_validates_and_forwards_reviewed_answer(self):
        # Bug caught: Board server rejected valid answers.reviewed, accepted malformed shapes, or dropped reviewed before forwarding to project add/create.
        sha40 = 'a' * 40
        sha64 = 'b' * 64
        forwarded = []

        def fake_run(argv, timeout, env=None, stdin=None):
            forwarded.append(json.loads(stdin))
            return _cp(argv, 0, _wrap_driver(0, stdout=f'{JOB_1}\n'))

        with mock.patch.object(ds, 'run_script', side_effect=fake_run):
            r_add = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': '/srv/repos/demo',
                'answers': {'name': 'demo', 'reviewed': {'commit': sha40, 'commands': False}},
            }, self.adm)
            self.assertEqual(r_add.status, 202, r_add.text)

            r_create = dh.post('/api/projects/start', {
                'kind': 'create',
                'name': 'demo2',
                'folder': '/srv/repos/demo2',
                'starter': 'https://example.com/team/template.git',
                'home': 'local',
                'answers': {'reviewed': {'commit': sha64, 'commands': True}},
            }, self.adm)
            self.assertEqual(r_create.status, 202, r_create.text)

            r_null = dh.post('/api/projects/start', {
                'kind': 'add',
                'target': '/srv/repos/demo3',
                'answers': {'name': 'demo3', 'reviewed': None},
            }, self.adm)
            self.assertEqual(r_null.status, 202, r_null.text)

        self.assertEqual(forwarded[0]['answers']['reviewed'], {'commit': sha40, 'commands': False})
        self.assertEqual(forwarded[1]['answers']['reviewed'], {'commit': sha64, 'commands': True})
        self.assertNotIn('reviewed', forwarded[2]['answers'])

        for bad in (
            'yes',
            [],
            {'commit': sha40},
            {'commands': True},
            {'commit': sha40, 'commands': True, 'extra': 1},
            {'commit': 'abc123', 'commands': True},
            {'commit': 'A' * 40, 'commands': True},
            {'commit': sha40, 'commands': 'true'},
            {'commit': sha40, 'commands': 1},
        ):
            with self.subTest(reviewed=bad), mock.patch.object(ds, 'run_script') as spy_run:
                r = dh.post('/api/projects/start', {
                    'kind': 'add',
                    'target': '/srv/repos/demo',
                    'answers': {'name': 'demo', 'reviewed': bad},
                }, self.adm)
                self.assertEqual(r.status, 400, f'{bad}: {r.text}')
                spy_run.assert_not_called()


if __name__ == '__main__':
    unittest.main()
