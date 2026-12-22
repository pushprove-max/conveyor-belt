# SPDX-License-Identifier: Apache-2.0
"""Tests for /api/tracker/* (dashboard_server_tracker.py) through Handler in-process (dashboard_handlers.py):
auth/CSRF/admin gating, secret rejection and token masking, provider switch active-card guard (HTTP 409),
default GitHub behavior when tracker block is omitted, detect/test 4-point checks, unused authRef DELETE guard,
RESTART_FILES tracking, and real host-driver execution against a temp project pack + pack.sh check."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import RULINGS, ds, fresh_control

PW_MEMBER = 'ana horse battery'
RAW_TOKEN = 'glpat-super-secret-value-9f3a'
ENGINE_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))


def _cp(argv, rc=0, out='', err=''):
    return subprocess.CompletedProcess(argv, rc, out, err)


def _rulings():
    return [json.loads(line) for line in dh.lines(RULINGS) if line.strip()]


def _delete(path, jar=None, origin=None):
    return dh.call('DELETE', path, headers=dh.page(origin=dh.U if origin is None else origin), jar=jar)


def _host_exec_local(op, payload, repo_root, env_extra=None):
    """Run dashboard_server_tracker._HOST_DRIVER directly against repo_root and ENGINE_ROOT."""
    dst = __import__('dashboard_server_tracker')
    env = dict(os.environ, PYTHONPATH=os.path.join(ENGINE_ROOT, 'conveyor'), CONVEYOR_MAIN=repo_root, CONVEYOR_TRACKER_OP=op)
    if env_extra:
        env.update(env_extra)
    stdin = json.dumps({**payload, 'engine': ENGINE_ROOT, 'root': repo_root}) + '\n'
    return subprocess.run(
        [sys.executable, '-S', '-c', dst._HOST_DRIVER],
        env=env, input=stdin, capture_output=True, text=True, timeout=30, check=False,
    )


def _minimal_pack(tracker=None):
    doc = {
        'owner': {'name': 'owner'},
        'labels': {
            'built': 'awaiting-deploy',
            'followup': 'conveyor-followup',
            'type': 'bug',
            'priorities': ['P0', 'P1'],
            'areaPrefix': 'area:',
            'nonProductAreas': ['area:engine'],
        },
        'productPaths': ['src/'],
        'linkFromMain': [],
        'push': {'env': {}, 'check': False},
        'remote': 'origin',
        'defaultBranch': 'main',
        'models': {'allowed': {'claude': ['claude-sonnet-5-5'], 'codex': ['gpt-6.1-sol'], 'claude-reviewer': ['claude-sonnet-5-5']}},
        'test': {'command': 'true'},
        'tunables': {'poll': 10},
    }
    if tracker is not None:
        doc['tracker'] = tracker
    return doc


class TrackerRoutes(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        fresh_control()
        self.adm = dh.login(trust=True, label='trk-admin')[1]
        self.assertIsNone(dh.cli_add('ana', PW_MEMBER, admin=False))
        self.mem = dh.login(user='ana', password=PW_MEMBER, trust=True, label='trk-mem')[1]

    def _mock_host(self, target=None, host='buildbox', engine='/remote/main', records=None):
        recs = {'sample': '/remote/sample'} if records is None else records
        p = mock.patch.object(ds, 'conveyor_host', return_value=(host, target, engine, recs))
        p.start()
        self.addCleanup(p.stop)

    def _mock_run(self, fn):
        p = mock.patch.object(ds, 'run_script', side_effect=fn)
        p.start()
        self.addCleanup(p.stop)

    def test_get_config_allows_member_and_admin_and_masks_tokens(self):
        # Bug caught: GET /api/tracker/config letting unauthenticated callers read config, blocking members, or leaking raw tokens.
        self._mock_host()
        payload = {
            'tracker': {'type': 'github'},
            'configured': False,
            'authRefs': [{'ref': 'gitlab-corp', 'type': 'gitlab', 'method': 'token', 'token': RAW_TOKEN}],
            'activeCards': 0,
            'activeCardIds': [],
            'detected': {'provider': 'github', 'host': 'github.com', 'slug': 'o/r', 'tracker': {'type': 'github', 'repo': 'o/r'}},
            'remoteUrl': 'https://github.com/o/r.git',
            'capabilities': {'close_on_push': True},
        }
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps(payload)))

        self.assertEqual(dh.get('/api/tracker/config?repo=sample').status, 401)
        rm = dh.get('/api/tracker/config?repo=sample', self.mem)
        self.assertEqual(rm.status, 200, rm.text)
        dm = rm.json()
        self.assertFalse(dm['isAdmin'])
        self.assertFalse(dm['configured'])
        self.assertEqual(dm['tracker']['type'], 'github')
        self.assertNotIn(RAW_TOKEN, rm.text)
        self.assertEqual(dm['authRefs'][0]['token'], '****9f3a')

        ra = dh.get('/api/tracker/config?repo=sample', self.adm)
        self.assertEqual(ra.status, 200, ra.text)
        self.assertTrue(ra.json()['isAdmin'])
        self.assertNotIn(RAW_TOKEN, ra.text)

    def test_mutating_routes_enforce_csrf_auth_and_admin(self):
        # Bug caught: member, unauthenticated caller, or cross-origin request reaching POST/DELETE /api/tracker/*.
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))
        for path, body in (
            ('/api/tracker/detect', {'repo': 'sample'}),
            ('/api/tracker/test', {'repo': 'sample', 'tracker': {'type': 'local', 'storage': 'state'}}),
            ('/api/tracker/config', {'repo': 'sample', 'tracker': {'type': 'local', 'storage': 'state'}}),
        ):
            self.assertEqual(dh.post(path, body).status, 401, path)
            self.assertEqual(dh.post(path, body, self.mem).status, 403, path)
            self.assertEqual(dh.post(path, body, self.adm, origin='https://evil.example').status, 403, path)
        self.assertEqual(_delete('/api/tracker/auth?ref=gitlab-corp&repo=sample').status, 401)
        self.assertEqual(_delete('/api/tracker/auth?ref=gitlab-corp&repo=sample', self.mem).status, 403)
        self.assertEqual(_delete('/api/tracker/auth?ref=gitlab-corp&repo=sample', self.adm, origin='https://evil.example').status, 403)

    def test_config_rejects_secrets_and_unknown_fields_and_bad_queries(self):
        # Bug caught: secret fields or invalid keys passing through POST /api/tracker/config into .conveyor/project.json.
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))
        for secret_key in ('token', 'apiKey', 'pat', 'password', 'secret'):
            r = dh.post('/api/tracker/config', {
                'repo': 'sample',
                'tracker': {'type': 'gitlab', 'project': 'g/r', secret_key: RAW_TOKEN},
            }, self.adm)
            self.assertEqual(r.status, 400, (secret_key, r.text))
            self.assertIn(secret_key, r.text)
            self.assertNotIn(RAW_TOKEN, r.text)

        self.assertEqual(dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'gitlab', 'bogusField': True},
        }, self.adm).status, 400)
        self.assertEqual(dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'azure-devops', 'markdownFields': True},
        }, self.adm).status, 400)
        # Bug caught (E12): bad authRef error prefixed with 'tracker.' directly instead of naming tracker.authRef.
        r_bad_ref = dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'gitlab', 'project': 'g/r', 'authRef': 'gitlab corp'},
        }, self.adm)
        self.assertEqual(r_bad_ref.status, 400, r_bad_ref.text)
        self.assertIn("tracker.authRef: invalid auth ref 'gitlab corp'", r_bad_ref.json()['error'])
        self.assertNotIn('tracker.invalid auth ref', r_bad_ref.json()['error'])
        self.assertEqual(dh.get('/api/tracker/config', self.adm).status, 400)
        self.assertEqual(dh.get('/api/tracker/config?repo=sample&extra=1', self.adm).status, 400)
        self.assertEqual(dh.get('/api/tracker/config?repo=sample&repo=other', self.adm).status, 400)
        self.assertEqual(dh.get('/api/tracker/config?repo=unknown', self.adm).status, 404)

    def test_unknown_fields_use_shared_check_extra_and_preserve_error_format(self):
        # Bug caught (F1): tracker routes kept a duplicate _check_extra instead of calling dashboard_server_base.check_extra,
        # risking drifted sorting or label prefix wording for unknown fields across route families.
        import dashboard_server_base as dsb
        import dashboard_server_tracker as dst
        self.assertTrue(callable(dsb.check_extra))
        self.assertFalse(hasattr(dst, '_check_extra'))
        self._mock_host()
        self._mock_run(lambda argv, _t, **_k: self.fail(f'unexpected host call: {argv}'))
        cases = (
            ('/api/tracker/detect', {'repo': 'sample', 'zTop': 1, 'aTop': 2}, 'unknown field(s): aTop, zTop'),
            ('/api/tracker/config', {'repo': 'sample', 'tracker': {'type': 'gitlab', 'project': 'g/r', 'zField': 1, 'aField': 2}},
             'unknown tracker.field(s): aField, zField'),
            ('/api/tracker/config', {'repo': 'sample', 'tracker': {'type': 'gitlab', 'project': 'g/r'},
                                     'auth': {'ref': 'gl', 'zAuth': 1, 'aAuth': 2}},
             'unknown auth.field(s): aAuth, zAuth'),
            ('/api/tracker/local/issues/check', {'body': '## Done when\n- ok\n', 'zLocal': 1, 'aLocal': 2},
             'unknown field(s): aLocal, zLocal'),
        )
        for path, body, expected in cases:
            with self.subTest(path=path, expected=expected):
                r = dh.post(path, body, self.adm)
                self.assertEqual(r.status, 400, (path, r.text))
                self.assertEqual(r.json()['error'], expected)
        ok = dh.post('/api/tracker/local/issues/check', {'body': '## Done when\n- ok\n'}, self.adm)
        self.assertEqual(ok.status, 200, ok.text)

    def test_detect_and_test_normalize_four_point_checks(self):
        # Bug caught: POST /api/tracker/test omitting one of the 4 required checks or failing to rename GitHub's 'repo' check to 'access'.
        self._mock_host()

        def fake_run(argv, _t, stdin=None, **_k):
            if 'tracker detect --json' in argv[-1]:
                return _cp(argv, 0, json.dumps({'provider': 'gitlab', 'host': 'gitlab.example.com', 'slug': 'team/app', 'tracker': {'type': 'gitlab', 'project': 'team/app'}}))
            data = json.loads(stdin)
            self.assertEqual(data['auth']['token'], RAW_TOKEN)
            return _cp(argv, 0, json.dumps({
                'ok': True, 'type': 'github', 'host': 'github.com', 'repo': 'o/r', 'visibility': 'private', 'latencyMs': 12,
                'checks': [
                    {'name': 'auth', 'ok': True, 'detail': 'ok'},
                    {'name': 'repo', 'ok': True, 'detail': 'repo reachable'},
                    {'name': 'labels', 'ok': True, 'detail': 'labels ok'},
                    {'name': 'visibility', 'ok': True, 'detail': 'private'},
                ],
            }))

        self._mock_run(fake_run)
        rd = dh.post('/api/tracker/detect', {'repo': 'sample'}, self.adm)
        self.assertEqual(rd.status, 200, rd.text)
        self.assertEqual(rd.json()['provider'], 'gitlab')

        rt = dh.post('/api/tracker/test', {
            'repo': 'sample',
            'tracker': {'type': 'github', 'repo': 'o/r'},
            'auth': {'ref': 'gh-test', 'type': 'github', 'method': 'token', 'token': RAW_TOKEN},
        }, self.adm)
        self.assertEqual(rt.status, 200, rt.text)
        body = rt.json()
        self.assertNotIn(RAW_TOKEN, rt.text)
        self.assertEqual([c['name'] for c in body['checks']], ['auth', 'access', 'labels', 'visibility'])
        self.assertTrue(body['ok'])

    def test_switch_returns_409_when_active_cards_running_and_saves_when_idle(self):
        # Bug caught: switching tracker.type while cards run, or echoing saved raw tokens in POST /api/tracker/config response.
        self._mock_host()
        calls = []

        def fake_run(argv, _t, stdin=None, **_k):
            calls.append((argv, stdin))
            if len(calls) == 1:
                return _cp(argv, 4, json.dumps({
                    'error': 'cannot switch issue tracker while 2 card(s) are running: c1, c2',
                    'activeCardIds': ['c1', 'c2'], 'activeCards': 2,
                }))
            return _cp(argv, 0, json.dumps({
                'ok': True, 'switched': True, 'tracker': {'type': 'gitlab', 'project': 'g/r', 'authRef': 'gl-main'},
                'authSaved': 'gl-main', 'authRefs': [{'ref': 'gl-main', 'type': 'gitlab', 'method': 'token', 'token': RAW_TOKEN}],
                'heldIssues': 3, 'heldNote': None,
            }))

        self._mock_run(fake_run)
        r409 = dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'gitlab', 'project': 'g/r'},
        }, self.adm)
        self.assertEqual(r409.status, 409, r409.text)
        self.assertEqual(r409.json()['activeCardIds'], ['c1', 'c2'])

        r200 = dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'gitlab', 'project': 'g/r'},
            'auth': {'ref': 'gl-main', 'type': 'gitlab', 'method': 'token', 'token': RAW_TOKEN},
        }, self.adm)
        self.assertEqual(r200.status, 200, r200.text)
        self.assertNotIn(RAW_TOKEN, r200.text)
        self.assertEqual(r200.json()['authRefs'][0]['token'], '****9f3a')
        self.assertEqual(r200.json()['heldIssues'], 3)
        self.assertEqual(r200.json()['tracker']['authRef'], 'gl-main')
        self.assertTrue(any('tracker config sample' in x.get('question', '') for x in _rulings()))

    def test_delete_auth_refuses_in_use_and_removes_unused(self):
        # Bug caught: deleting a machine-local authRef still referenced by a project's .conveyor/project.json.
        self._mock_host()
        calls = []

        def fake_run(argv, _t, stdin=None, **_k):
            calls.append(json.loads(stdin))
            if len(calls) == 1:
                return _cp(argv, 4, json.dumps({'error': "auth profile 'gl-main' is still used by: sample", 'usedBy': ['sample']}))
            return _cp(argv, 0, json.dumps({'ok': True, 'removed': 'gl-old', 'authRefs': []}))

        self._mock_run(fake_run)
        r409 = _delete('/api/tracker/auth?ref=gl-main&repo=sample', self.adm)
        self.assertEqual(r409.status, 409, r409.text)
        self.assertEqual(r409.json()['usedBy'], ['sample'])

        r200 = _delete('/api/tracker/auth?ref=gl-old&repo=sample', self.adm)
        self.assertEqual(r200.status, 200, r200.text)
        self.assertTrue(r200.json()['ok'])

    def test_restart_files_tracks_dashboard_server_tracker(self):
        # Bug caught: omitting dashboard_server_tracker.py from RESTART_FILES leaves running servers stale after auto-update.
        svc = os.path.join(ENGINE_ROOT, '.claude', 'scripts', 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', f'source "{svc}" && printf "%s\\n" "${{RESTART_FILES[@]}}"'],
                             capture_output=True, text=True, check=True)
        self.assertIn('.claude/scripts/dashboard_server_tracker.py', res.stdout.splitlines())

    def test_host_driver_real_pack_save_and_delete_auth_guard(self):
        # Bug caught: _HOST_DRIVER writing schema-invalid tracker JSON, escaping UTF-8, bypassing pack.lock, or deleting an authRef in use.
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            os.makedirs(os.path.join(repo, '.conveyor'))
            subprocess.run(['git', 'init', '-q', repo], check=True)
            subprocess.run(['git', '-C', repo, 'remote', 'add', 'origin', 'https://gitlab.example.com/team/sub/app.git'], check=True)
            pack_doc = _minimal_pack()
            pack_doc['owner']['name'] = 'René'
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(pack_doc, f, indent=2, ensure_ascii=False)
            env_extra = {'XDG_CONFIG_HOME': xdg, 'XDG_DATA_HOME': xdg_data}

            # Default unconfigured pack reads as github with configured=False.
            rget = _host_exec_local('get', {}, repo, env_extra)
            self.assertEqual(rget.returncode, 0, rget.stderr + rget.stdout)
            got = json.loads(rget.stdout)
            self.assertFalse(got['configured'])
            self.assertEqual(got['tracker'], {'type': 'github'})

            # Save gitlab config with token -> passes pack.sh check via packset(), preserves UTF-8 verbatim, writes masked token to 0600 tracker-auth.json, no secret in project.json.
            rsave = _host_exec_local('save', {
                'tracker': {'type': 'gitlab', 'project': 'team/sub/app', 'authRef': 'gl-corp', 'useWorkItems': True},
                'auth': {'ref': 'gl-corp', 'type': 'gitlab', 'method': 'token', 'token': RAW_TOKEN},
            }, repo, env_extra)
            self.assertEqual(rsave.returncode, 0, rsave.stderr + rsave.stdout)
            saved = json.loads(rsave.stdout)
            self.assertTrue(saved['switched'])
            self.assertNotIn(RAW_TOKEN, rsave.stdout)
            with open(os.path.join(repo, '.conveyor', 'project.json'), encoding='utf-8') as f:
                pack_text = f.read()
            self.assertNotIn(RAW_TOKEN, pack_text)
            self.assertIn('René', pack_text)
            self.assertNotIn('\\u00e9', pack_text)
            auth_file = os.path.join(xdg, 'conveyor', 'tracker-auth.json')
            self.assertEqual(os.stat(auth_file).st_mode & 0o777, 0o600)

            # Delete authRef while still referenced by repo -> exit 4 (HTTP 409).
            rdel_busy = _host_exec_local('delete-auth', {'ref': 'gl-corp', 'records': {'sample': repo}}, repo, env_extra)
            self.assertEqual(rdel_busy.returncode, 4, rdel_busy.stdout + rdel_busy.stderr)
            self.assertEqual(json.loads(rdel_busy.stdout)['usedBy'], ['sample'])

            # Switching to local removes authRef usage; then deleting gl-corp succeeds.
            rback = _host_exec_local('save', {'tracker': {'type': 'local', 'storage': 'state', 'forge': 'none'}}, repo, env_extra)
            self.assertEqual(rback.returncode, 0, rback.stderr + rback.stdout)
            rdel_ok = _host_exec_local('delete-auth', {'ref': 'gl-corp', 'records': {'sample': repo}}, repo, env_extra)
            self.assertEqual(rdel_ok.returncode, 0, rdel_ok.stderr + rdel_ok.stdout)
            self.assertEqual(json.loads(rdel_ok.stdout)['authRefs'], [])

    def test_validate_tracker_reads_auth_types_and_schema_dynamically(self):
        # Bug caught (E3): hardcoded TRACKER_TYPES/TRACKER_FIELDS rejecting new AUTH_TYPES or schema fields.
        dst = __import__('dashboard_server_tracker')
        tauth = dst._tracker_auth_mod()
        with mock.patch.object(tauth, 'AUTH_TYPES', (*tauth.AUTH_TYPES, 'custom-tracker')):
            clean, err = dst._validate_tracker({'type': 'custom-tracker'})
            self.assertIsNone(err)
            self.assertEqual(clean, {'type': 'custom-tracker'})
        fake_props = {'type': {'type': 'string', 'enum': ['github']}, 'extraFlag': {'type': 'boolean'}}
        with mock.patch.object(dst, '_tracker_schema_props', return_value=fake_props):
            clean, err = dst._validate_tracker({'type': 'github', 'extraFlag': True})
            self.assertIsNone(err)
            self.assertEqual(clean, {'type': 'github', 'extraFlag': True})

    def test_save_waits_for_pack_lock_and_preserves_concurrent_pack_write(self):
        # Bug caught (E1): tracker save overwriting a concurrent packset() write when pack.lock is held.
        import fcntl
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            state_dir = os.path.join(repo, 'conveyor', 'state')
            os.makedirs(os.path.join(repo, '.conveyor'))
            os.makedirs(state_dir)
            subprocess.run(['git', 'init', '-q', repo], check=True)
            pack_path = os.path.join(repo, '.conveyor', 'project.json')
            with open(pack_path, 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack({'type': 'local', 'storage': 'state'}), f, indent=2)
            lock_path = os.path.join(state_dir, 'pack.lock')
            dst = __import__('dashboard_server_tracker')
            env = dict(os.environ, XDG_CONFIG_HOME=xdg, XDG_DATA_HOME=xdg_data,
                       PYTHONPATH=os.path.join(ENGINE_ROOT, 'conveyor'), CONVEYOR_MAIN=repo, CONVEYOR_TRACKER_OP='save')
            stdin = json.dumps({'tracker': {'type': 'local', 'storage': 'repo', 'path': '.conveyor/issues'}, 'engine': ENGINE_ROOT, 'root': repo}) + '\n'
            with open(lock_path, 'a+', encoding='utf-8') as lf:
                fcntl.flock(lf.fileno(), fcntl.LOCK_EX)
                proc = subprocess.Popen(
                    [sys.executable, '-S', '-c', dst._HOST_DRIVER],
                    env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                )
                assert proc.stdin is not None
                proc.stdin.write(stdin)
                proc.stdin.close()
                # Simulate another writer completing while holding pack.lock.
                with open(pack_path, encoding='utf-8') as f:
                    cur = json.load(f)
                cur['owners'] = ['alice']
                with open(pack_path, 'w', encoding='utf-8') as f:
                    json.dump(cur, f, indent=2)
                fcntl.flock(lf.fileno(), fcntl.LOCK_UN)
                out_s, err_s = proc.communicate(timeout=30)
            self.assertEqual(proc.returncode, 0, out_s + err_s)
            with open(pack_path, encoding='utf-8') as f:
                final = json.load(f)
            self.assertEqual(final['owners'], ['alice'])
            self.assertEqual(final['tracker']['storage'], 'repo')

    def test_active_cards_fails_closed_on_command_not_found(self):
        # Bug caught (E4): active_cards treating "jq: command not found" as zero running cards during a switch.
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            fake_engine = os.path.join(td, 'engine')
            os.makedirs(os.path.join(repo, '.conveyor'))
            os.makedirs(os.path.join(fake_engine, 'conveyor'))
            subprocess.run(['git', 'init', '-q', repo], check=True)
            pack_path = os.path.join(repo, '.conveyor', 'project.json')
            with open(pack_path, 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack(), f, indent=2)
            conv_sh = os.path.join(fake_engine, 'conveyor', 'conveyor.sh')
            with open(conv_sh, 'w', encoding='utf-8') as f:
                f.write('#!/usr/bin/env bash\necho "jq: command not found" >&2\nexit 127\n')
            os.chmod(conv_sh, 0o755)
            dst = __import__('dashboard_server_tracker')
            env = dict(os.environ, XDG_CONFIG_HOME=xdg, XDG_DATA_HOME=xdg_data,
                       PYTHONPATH=os.path.join(ENGINE_ROOT, 'conveyor'), CONVEYOR_MAIN=repo, CONVEYOR_TRACKER_OP='save')
            stdin = json.dumps({'tracker': {'type': 'local', 'storage': 'state'}, 'engine': fake_engine, 'root': repo}) + '\n'
            r = subprocess.run([sys.executable, '-S', '-c', dst._HOST_DRIVER], env=env, input=stdin, capture_output=True, text=True, timeout=20, check=False)
            self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn('command not found', r.stdout)
            with open(pack_path, encoding='utf-8') as f:
                self.assertNotIn('tracker', json.load(f))

    def test_test_tracker_draft_token_not_faked_and_github_verifies_token(self):
        # Bug caught (E5): Test connection reporting auth OK for any non-empty draft token without verifying it.
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            fake_bin = os.path.join(td, 'bin')
            os.makedirs(os.path.join(repo, '.conveyor'))
            os.makedirs(fake_bin)
            subprocess.run(['git', 'init', '-q', repo], check=True)
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack(), f, indent=2)
            env_extra = {'XDG_CONFIG_HOME': xdg, 'XDG_DATA_HOME': xdg_data}

            # Non-GitHub draft token must fail closed (not implemented yet).
            r_gl = _host_exec_local('test', {
                'tracker': {'type': 'gitlab', 'project': 'g/r'},
                'auth': {'ref': 'gl-test', 'type': 'gitlab', 'method': 'token', 'token': 'x'},
            }, repo, env_extra)
            self.assertEqual(r_gl.returncode, 0, r_gl.stderr + r_gl.stdout)
            gl_res = json.loads(r_gl.stdout)
            self.assertFalse(gl_res['ok'])
            auth_chk = next(c for c in gl_res['checks'] if c['name'] == 'auth')
            self.assertFalse(auth_chk['ok'])
            self.assertIn('not implemented yet', auth_chk['detail'])

            # GitHub draft token must be passed to gh via GH_TOKEN and real reach_check result returned.
            gh_stub = os.path.join(fake_bin, 'gh')
            with open(gh_stub, 'w', encoding='utf-8') as f:
                # stub: verify draft GH_TOKEN flows into GitHubTracker.reach_check without hitting the network.
                f.write(
                    '#!/usr/bin/env bash\n'
                    'if [ "${GH_TOKEN:-}" != "good-tok" ]; then echo "bad credentials" >&2; exit 1; fi\n'
                    'case "$1 $2" in\n'
                    '  "auth token") echo "good-tok" ;;\n'
                    '  "repo view") echo \'{"nameWithOwner":"o/r","visibility":"PRIVATE"}\' ;;\n'
                    '  "label list") echo \'[]\' ;;\n'
                    '  *) echo "unexpected $*" >&2; exit 1 ;;\n'
                    'esac\n'
                )
            os.chmod(gh_stub, 0o755)
            path_env = {**env_extra, 'PATH': fake_bin + os.pathsep + os.environ.get('PATH', '')}
            r_bad = _host_exec_local('test', {
                'tracker': {'type': 'github', 'repo': 'o/r'},
                'auth': {'ref': 'gh-t', 'type': 'github', 'method': 'token', 'token': 'bad-tok'},
            }, repo, path_env)
            self.assertFalse(json.loads(r_bad.stdout)['ok'])
            r_ok = _host_exec_local('test', {
                'tracker': {'type': 'github', 'repo': 'o/r'},
                'auth': {'ref': 'gh-t', 'type': 'github', 'method': 'token', 'token': 'good-tok'},
            }, repo, path_env)
            self.assertTrue(json.loads(r_ok.stdout)['ok'], r_ok.stdout + r_ok.stderr)

    def test_test_tracker_draft_github_uses_pack_remote(self):
        # Bug caught (E13): draft GitHub token/env test ignored the pack's remote and fell back to origin.
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            fake_bin = os.path.join(td, 'bin')
            os.makedirs(os.path.join(repo, '.conveyor'))
            os.makedirs(fake_bin)
            subprocess.run(['git', 'init', '-q', repo], check=True)
            subprocess.run(['git', '-C', repo, 'remote', 'add', 'origin', 'https://github.com/origin-owner/app.git'], check=True)
            subprocess.run(['git', '-C', repo, 'remote', 'add', 'upstream', 'https://github.com/upstream-owner/app.git'], check=True)
            pack_doc = _minimal_pack()
            pack_doc['remote'] = 'upstream'
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(pack_doc, f, indent=2)
            gh_stub = os.path.join(fake_bin, 'gh')
            with open(gh_stub, 'w', encoding='utf-8') as f:
                # stub: assert gh repo view receives upstream-owner/app for draft GitHub token/env checks without network access.
                f.write(
                    '#!/usr/bin/env bash\n'
                    'if [ "${GH_TOKEN:-}" != "good-tok" ]; then echo "bad credentials" >&2; exit 1; fi\n'
                    'case "$1 $2" in\n'
                    '  "auth token") echo "good-tok" ;;\n'
                    '  "repo view") printf \'{"nameWithOwner":"%s","visibility":"PRIVATE"}\\n\' "$3" ;;\n'
                    '  "label list") echo \'[]\' ;;\n'
                    '  *) echo "unexpected $*" >&2; exit 1 ;;\n'
                    'esac\n'
                )
            os.chmod(gh_stub, 0o755)
            base_env = {
                'XDG_CONFIG_HOME': xdg,
                'XDG_DATA_HOME': xdg_data,
                'PATH': fake_bin + os.pathsep + os.environ.get('PATH', ''),
                'TEST_GH_TOKEN': 'good-tok',
            }
            for auth in (
                {'ref': 'gh-t', 'type': 'github', 'method': 'token', 'token': 'good-tok'},
                {'ref': 'gh-e', 'type': 'github', 'method': 'env', 'envVar': 'TEST_GH_TOKEN'},
            ):
                r = _host_exec_local('test', {'tracker': {'type': 'github'}, 'auth': auth}, repo, base_env)
                self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
                body = json.loads(r.stdout)
                self.assertTrue(body['ok'], body)
                self.assertEqual(body['repo'], 'upstream-owner/app', body)

    def test_switch_holds_existing_open_issues_in_control_record(self):
        # Bug caught (E9): tracker switch skipping control start held / control hold for existing open issues.
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            fake_bin = os.path.join(td, 'bin')
            os.makedirs(os.path.join(repo, '.conveyor'))
            os.makedirs(fake_bin)
            subprocess.run(['git', 'init', '-q', repo], check=True)
            subprocess.run(['git', '-C', repo, 'remote', 'add', 'origin', 'https://github.com/owner/app.git'], check=True)
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack({'type': 'local', 'storage': 'state'}), f, indent=2)
            gh_stub = os.path.join(fake_bin, 'gh')
            with open(gh_stub, 'w', encoding='utf-8') as f:
                # stub: return two open GitHub issues during tracker switch so control hold runs without network access.
                f.write(
                    '#!/usr/bin/env bash\n'
                    'case "$1 $2" in\n'
                    '  "auth token") echo "tok" ;;\n'
                    '  "issue list") echo \'[{"number":12,"title":"A","body":"","labels":[],"state":"OPEN"},{"number":19,"title":"B","body":"","labels":[],"state":"OPEN"}]\' ;;\n'
                    '  "repo view") echo \'{"nameWithOwner":"owner/app","visibility":"PRIVATE"}\' ;;\n'
                    '  "api graphql") echo \'{"data":{"repository":{"nameWithOwner":"owner/app","issues":{"nodes":[{"number":12,"body":"","authorAssociation":"OWNER","author":{"login":"owner"},"editor":null,"parent":null,"subIssues":{"nodes":[]}},{"number":19,"body":"","authorAssociation":"OWNER","author":{"login":"owner"},"editor":null,"parent":null,"subIssues":{"nodes":[]}}]}}}}\' ;;\n'
                    '  *) echo "[]" ;;\n'
                    'esac\n'
                )
            os.chmod(gh_stub, 0o755)
            env_extra = {
                'XDG_CONFIG_HOME': xdg,
                'XDG_DATA_HOME': xdg_data,
                'PATH': fake_bin + os.pathsep + os.environ.get('PATH', ''),
            }
            rsave = _host_exec_local('save', {'tracker': {'type': 'github', 'repo': 'owner/app'}}, repo, env_extra)
            self.assertEqual(rsave.returncode, 0, rsave.stdout + rsave.stderr)
            saved = json.loads(rsave.stdout)
            self.assertTrue(saved['switched'])
            self.assertEqual(saved['heldIssues'], 2, saved)
            with open(os.path.join(repo, 'conveyor', 'state', 'control.json'), encoding='utf-8') as f:
                ctl = json.load(f)
            self.assertEqual(ctl.get('start'), 'held')
            self.assertIn(12, ctl.get('held', []))
            self.assertIn(19, ctl.get('held', []))


if __name__ == '__main__':
    unittest.main()
