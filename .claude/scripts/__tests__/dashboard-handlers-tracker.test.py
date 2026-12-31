# SPDX-License-Identifier: Apache-2.0
"""Tests for /api/tracker/* (dashboard_server_tracker.py) through Handler in-process (dashboard_handlers.py):
auth/CSRF/admin gating, secret rejection and token masking, provider switch active-card guard (HTTP 409),
default GitHub behavior when tracker block is omitted, detect/test 4-point checks, unused authRef DELETE guard,
RESTART_FILES tracking, and real host-driver execution against a temp project pack + pack.sh check."""
import base64
import http.server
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


def _graphql_reply(query):
    def conn(nodes):
        return {'nodes': nodes, 'pageInfo': {'hasNextPage': False, 'endCursor': None}}
    if 'viewer' in query:
        return 200, {'data': {'viewer': {'id': 'u-1', 'displayName': 'owner'}}}
    if 'teams(' in query:
        return 200, {'data': {'teams': conn([{'id': 't-1', 'key': 'ENG', 'name': 'Eng'}])}}
    if 'states(' in query:
        return 200, {'data': {'team': {'states': conn([
            {'id': 's1', 'name': 'Done', 'type': 'completed', 'position': 1},
            {'id': 's2', 'name': 'Canceled', 'type': 'canceled', 'position': 2},
        ])}}}
    if 'labels(' in query:
        return 200, {'data': {'team': {'labels': conn([])}}}
    return 404, {'errors': [{'message': query[:40]}]}


class _StandInHandler(http.server.BaseHTTPRequestHandler):
    good_tok = ''
    expected_basic = ''

    def log_message(self, fmt, *args):
        return

    def _reply(self, code, data):
        raw = json.dumps(data).encode()
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.headers.get('Authorization') != self.expected_basic:
            return self._reply(401, {'message': 'Invalid PAT'})
        if self.path.endswith('/states?api-version=7.1'):
            return self._reply(200, {'value': [{'name': s} for s in ('New', 'Active', 'Closed', 'Removed')]})
        if '/_apis/projects/myproj?' in self.path:
            return self._reply(200, {'name': 'myproj', 'visibility': 'private'})
        return self._reply(404, {'message': self.path})

    def do_POST(self):
        length = int(self.headers.get('Content-Length') or 0)
        body = json.loads(self.rfile.read(length).decode()) if length else {}
        if self.path == '/graphql':
            if self.headers.get('Authorization') != self.good_tok:
                return self._reply(401, {'errors': [{'message': 'Invalid API key'}]})
            return self._reply(*_graphql_reply(body.get('query', '')))
        if self.headers.get('Authorization') != self.expected_basic:
            return self._reply(401, {'message': 'Invalid PAT'})
        return self._reply(200, {'workItems': []})


def _make_standin_handler(good_tok):
    expected_basic = 'Basic ' + base64.b64encode(f':{good_tok}'.encode()).decode('ascii')

    class StandIn(_StandInHandler):
        pass

    StandIn.good_tok = good_tok
    StandIn.expected_basic = expected_basic
    return StandIn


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
                'tracker': {'type': 'gitlab', 'repo': 'g/r', secret_key: RAW_TOKEN},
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
            'tracker': {'type': 'gitlab', 'repo': 'g/r', 'authRef': 'gitlab corp'},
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
            ('/api/tracker/config', {'repo': 'sample', 'tracker': {'type': 'gitlab', 'repo': 'g/r', 'zField': 1, 'aField': 2}},
             'unknown tracker.field(s): aField, zField'),
            ('/api/tracker/config', {'repo': 'sample', 'tracker': {'type': 'gitlab', 'repo': 'g/r'},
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
                return _cp(argv, 0, json.dumps({'provider': 'gitlab', 'host': 'gitlab.example.com', 'slug': 'team/app', 'tracker': {'type': 'gitlab', 'repo': 'team/app'}}))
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
                'ok': True, 'switched': True, 'tracker': {'type': 'gitlab', 'repo': 'g/r', 'authRef': 'gl-main'},
                'authSaved': 'gl-main', 'authRefs': [{'ref': 'gl-main', 'type': 'gitlab', 'method': 'token', 'token': RAW_TOKEN}],
                'heldIssues': 3, 'heldNote': None,
            }))

        self._mock_run(fake_run)
        r409 = dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'gitlab', 'repo': 'g/r'},
        }, self.adm)
        self.assertEqual(r409.status, 409, r409.text)
        self.assertEqual(r409.json()['activeCardIds'], ['c1', 'c2'])

        r200 = dh.post('/api/tracker/config', {
            'repo': 'sample',
            'tracker': {'type': 'gitlab', 'repo': 'g/r'},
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
                'tracker': {'type': 'gitlab', 'repo': 'team/sub/app', 'authRef': 'gl-corp', 'useWorkItems': True},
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

    def _start_standin(self, good_tok):
        import http.server
        import threading
        srv = http.server.HTTPServer(('127.0.0.1', 0), _make_standin_handler(good_tok))
        thr = threading.Thread(target=srv.serve_forever, daemon=True)
        thr.start()
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)
        return f'http://127.0.0.1:{srv.server_address[1]}'

    def _run_gitlab_draft(self, repo, env_extra, good_tok, auth_obj):
        dst = __import__('dashboard_server_tracker')
        gl_wrap = (
            'import email.message, io, json, urllib.error, urllib.parse\n'
            'from pylib.forge import gitlab as fg\n'
            'class _R:\n'
            '  def __init__(self, b): self._b = io.BytesIO(json.dumps(b).encode()); self.headers = {}\n'
            '  def read(self, n=-1): return self._b.read(n)\n'
            '  def __enter__(self): return self\n'
            '  def __exit__(self, *a): return None\n'
            'class _O:\n'
            '  def open(self, req, timeout=None):\n'
            f'    if dict(req.header_items()).get("Authorization") != "Bearer {good_tok}":\n'
            '      raise urllib.error.HTTPError(req.full_url, 401, "Unauthorized", email.message.Message(), io.BytesIO(b"{\\"message\\":\\"401\\"}"))\n'
            '    p = urllib.parse.urlparse(req.full_url).path\n'
            '    if p == "/api/v4/user": return _R({"username": "owner"})\n'
            '    if p == "/api/v4/projects/grp%2Fsub%2Fapp": return _R({"path_with_namespace": "grp/sub/app", "visibility": "private"})\n'
            '    if p == "/api/v4/projects/grp%2Fsub%2Fapp/labels": return _R([])\n'
            '    raise urllib.error.HTTPError(req.full_url, 404, "Not Found", email.message.Message(), io.BytesIO(b"{}"))\n'
            'fg.urllib.request.build_opener = lambda *a: _O()\n'
            + dst._HOST_DRIVER
        )
        gl_env = {**os.environ, **env_extra, 'PYTHONPATH': os.path.join(ENGINE_ROOT, 'conveyor'),
                  'CONVEYOR_MAIN': repo, 'CONVEYOR_TRACKER_OP': 'test', 'DRAFT_GL_TOK': good_tok}
        gl_in = json.dumps({'tracker': {'type': 'gitlab', 'host': 'gitlab.example.com', 'repo': 'grp/sub/app'},
                            'auth': auth_obj, 'engine': ENGINE_ROOT, 'root': repo}) + '\n'
        return subprocess.run([sys.executable, '-S', '-c', gl_wrap], env=gl_env, input=gl_in,
                              capture_output=True, text=True, timeout=30, check=False)

    def _assert_draft_result(self, res, expect_ok, secrets, check_name=None):
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        body = json.loads(res.stdout)
        self.assertNotIn('not implemented yet', res.stdout)
        for secret in secrets:
            self.assertNotIn(secret, res.stdout)
        actual = next(c for c in body['checks'] if c['name'] == check_name)['ok'] if check_name else body['ok']
        self.assertEqual(actual, expect_ok, body)
        if not expect_ok and not check_name:
            self.assertFalse(next(c for c in body['checks'] if c['name'] == 'auth')['ok'])

    def test_test_tracker_uses_live_checks_for_all_providers(self):
        # Bug caught (E5): test_tracker returning 'not implemented yet' for GitLab/Azure DevOps/Linear or skipping live token verification.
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
            good_tok = 'draft-good-tok-4321'
            url = self._start_standin(good_tok)

            for auth_obj, expect_ok in (
                ({'ref': 'gl-t', 'type': 'gitlab', 'method': 'token', 'token': 'bad-gl-tok'}, False),
                ({'ref': 'gl-t', 'type': 'gitlab', 'method': 'token', 'token': good_tok}, True),
                ({'ref': 'gl-e', 'type': 'gitlab', 'method': 'env', 'envVar': 'DRAFT_GL_TOK'}, True),
            ):
                self._assert_draft_result(self._run_gitlab_draft(repo, env_extra, good_tok, auth_obj), expect_ok, (good_tok, 'bad-gl-tok'))

            for auth_obj, expect_ok in (
                ({'ref': 'az-t', 'type': 'azure-devops', 'method': 'token', 'token': 'bad-pat'}, False),
                ({'ref': 'az-t', 'type': 'azure-devops', 'method': 'token', 'token': good_tok}, True),
                ({'ref': 'az-e', 'type': 'azure-devops', 'method': 'env', 'envVar': 'DRAFT_AZ_PAT'}, True),
            ):
                r_az = _host_exec_local('test', {'tracker': {'type': 'azure-devops', 'host': url, 'org': 'acme', 'project': 'myproj'},
                                                 'auth': auth_obj}, repo, {**env_extra, 'DRAFT_AZ_PAT': good_tok})
                self._assert_draft_result(r_az, expect_ok, (good_tok, 'bad-pat'))

            for auth_obj, expect_ok in (
                ({'ref': 'ln-t', 'type': 'linear', 'method': 'token', 'token': 'bad-lin-key'}, False),
                ({'ref': 'ln-t', 'type': 'linear', 'method': 'token', 'token': good_tok}, True),
                ({'ref': 'ln-e', 'type': 'linear', 'method': 'env', 'envVar': 'DRAFT_LIN_KEY'}, True),
            ):
                r_ln = _host_exec_local('test', {'tracker': {'type': 'linear', 'host': url, 'team': 'ENG', 'forge': 'none'},
                                                 'auth': auth_obj}, repo, {**env_extra, 'DRAFT_LIN_KEY': good_tok})
                self._assert_draft_result(r_ln, expect_ok, (good_tok, 'bad-lin-key'))
                norm_ln = __import__('dashboard_server_tracker')._normalize_checks(json.loads(r_ln.stdout)['checks'])
                self.assertEqual([c['name'] for c in norm_ln], ['auth', 'access', 'labels', 'visibility'])
                if expect_ok:
                    self.assertTrue(all(c['ok'] for c in norm_ln), norm_ln)

            # Bug caught (E1): Linear with valid auth but missing team must fail overall ok and access check.
            r_ln_team = _host_exec_local('test', {'tracker': {'type': 'linear', 'host': url, 'team': 'NOPE', 'forge': 'none'},
                                                  'auth': {'ref': 'ln-t', 'type': 'linear', 'method': 'token', 'token': good_tok}},
                                         repo, env_extra)
            self.assertEqual(r_ln_team.returncode, 0, r_ln_team.stderr + r_ln_team.stdout)
            body_ln_team = json.loads(r_ln_team.stdout)
            self.assertFalse(body_ln_team['ok'], body_ln_team)
            by_ln = {c['name']: c for c in body_ln_team['checks']}
            self.assertTrue(by_ln['auth']['ok'], body_ln_team)
            self.assertFalse(by_ln['access']['ok'], body_ln_team)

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
            for tok, expect_ok in (('bad-tok', False), ('good-tok', True)):
                r_gh = _host_exec_local('test', {'tracker': {'type': 'github', 'repo': 'o/r'},
                                                 'auth': {'ref': 'gh-t', 'type': 'github', 'method': 'token', 'token': tok}}, repo, path_env)
                self._assert_draft_result(r_gh, expect_ok, (tok,))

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

    def test_test_tracker_invalid_github_host_returns_failed_auth(self):
        # Bug caught (E5): _token_env() raising TrackerError outside _run_test_path()'s try crashed POST /api/tracker/test with HTTP 502 instead of HTTP 200 and a failed auth check.
        with tempfile.TemporaryDirectory() as td:
            repo = os.path.join(td, 'repo')
            os.makedirs(os.path.join(repo, '.conveyor'))
            subprocess.run(['git', 'init', '-q', repo], check=True)
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack(), f, indent=2)
            tok = 'bad-gh-tok-9876'
            env_tok = 'bad-env-tok-6543'
            env_extra = {
                'XDG_CONFIG_HOME': os.path.join(td, 'xdg'),
                'XDG_DATA_HOME': os.path.join(td, 'data'),
                'TEST_GH_TOKEN': env_tok,
            }
            self._mock_host(records={'sample': repo})

            def fake_run(argv, _t, stdin=None, **_k):
                payload = json.loads(stdin)
                return _host_exec_local('test', payload, repo, env_extra)

            self._mock_run(fake_run)
            for auth, secret in (
                ({'ref': 'gh-default', 'type': 'github', 'method': 'token', 'host': 'https://ghe.example.com', 'token': tok}, tok),
                ({'ref': 'gh-default', 'type': 'github', 'method': 'env', 'host': 'https://ghe.example.com', 'envVar': 'TEST_GH_TOKEN'}, env_tok),
            ):
                r = dh.post('/api/tracker/test', {
                    'repo': 'sample',
                    'tracker': {'type': 'github', 'host': 'https://ghe.example.com', 'repo': 'o/r'},
                    'auth': auth,
                }, self.adm)
                self.assertEqual(r.status, 200, (auth['method'], r.text))
                self.assertNotIn(secret, r.text)
                body = r.json()
                self.assertFalse(body['ok'], body)
                auth_chk = next(c for c in body['checks'] if c['name'] == 'auth')
                self.assertFalse(auth_chk['ok'], body)
                self.assertIn('invalid GitHub host', auth_chk['detail'], body)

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
            # Numbers seen or released on the old tracker must not bypass future holds.
            state = os.path.join(repo, 'conveyor', 'state')
            os.makedirs(state)
            with open(os.path.join(state, 'control.json'), 'w', encoding='utf-8') as f:
                json.dump({'start': 'queue', 'startSeen': [40], 'released': {'40': '2026-12-01T00:00:00Z'}}, f)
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
            # A tracker switch used to put every open issue in Held by you.
            self.assertTrue({12, 19}.issubset(ctl['startSeen']))
            self.assertNotIn(40, ctl['startSeen'])
            self.assertNotIn('40', ctl['released'])
            self.assertTrue({12, 19}.isdisjoint(ctl.get('handHeld', [])))

    def test_jira_connection_test_and_save_pass_user_and_open_count(self):
        # Bug caught: dashboard_server_tracker dropping Jira auth.user during draft test or save, or missing open count.
        import base64
        import http.server
        import threading

        email = 'bot@example.com'
        tok = 'jira-draft-secret-7777'
        expected = 'Basic ' + base64.b64encode(f'{email}:{tok}'.encode()).decode('ascii')

        class _H(http.server.BaseHTTPRequestHandler):
            def _run(self):
                n = int(self.headers.get('Content-Length') or '0')
                if n:
                    self.rfile.read(n)
                auth = self.headers.get('Authorization', '')
                if self.path == '/rest/api/3/project/PROJ' and not auth:
                    code, body = 403, {'errorMessages': ['denied']}
                elif auth != expected:
                    code, body = 401, {'errorMessages': ['unauthorized']}
                elif self.path == '/rest/api/3/myself':
                    code, body = 200, {'accountId': 'u1', 'displayName': 'Bot'}
                elif self.path == '/rest/api/3/project/PROJ':
                    code, body = 200, {'key': 'PROJ'}
                elif self.path == '/rest/api/3/search/jql':
                    code, body = 200, {
                        'issues': [
                            {'id': '1', 'key': 'PROJ-1', 'fields': {'summary': 'One'}},
                            {'id': '2', 'key': 'PROJ-2', 'fields': {'summary': 'Two'}},
                            {'id': '3', 'key': 'PROJ-3', 'fields': {'summary': 'Three'}},
                        ],
                        'isLast': True,
                    }
                else:
                    code, body = 404, {'errorMessages': [self.path]}
                data = json.dumps(body).encode('utf-8')
                self.send_response(code)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = _run
            do_POST = _run

            def log_message(self, _fmt, *_args):
                return None

        srv = http.server.HTTPServer(('127.0.0.1', 0), _H)
        thr = threading.Thread(target=srv.serve_forever, daemon=True)
        thr.start()
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)
        base_url = f'http://127.0.0.1:{srv.server_address[1]}'

        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            xdg_data = os.path.join(td, 'data')
            repo = os.path.join(td, 'repo')
            os.makedirs(os.path.join(repo, '.conveyor'))
            subprocess.run(['git', 'init', '-q', repo], check=True)
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack(), f, indent=2)
            env_extra = {'XDG_CONFIG_HOME': xdg, 'XDG_DATA_HOME': xdg_data}

            dst = __import__('dashboard_server_tracker')
            clean_auth, aerr = dst._validate_auth(
                {'ref': 'jira-main', 'type': 'jira', 'method': 'token', 'host': base_url, 'user': email, 'token': tok},
                'jira',
            )
            self.assertIsNone(aerr)
            self.assertEqual(clean_auth['user'], email)

            rtest = _host_exec_local('test', {
                'tracker': {'type': 'jira', 'host': base_url, 'project': 'PROJ', 'forge': 'none'},
                'auth': clean_auth,
            }, repo, env_extra)
            self.assertEqual(rtest.returncode, 0, rtest.stdout + rtest.stderr)
            res = json.loads(rtest.stdout)
            self.assertTrue(res['ok'], res)
            self.assertEqual(res['visibility'], 'private')
            by_name = {c['name']: c for c in res['checks']}
            self.assertIn('3 open issues match', by_name['access']['detail'])
            self.assertNotIn(tok, rtest.stdout)

            rsave = _host_exec_local('save', {
                'tracker': {'type': 'jira', 'host': base_url, 'project': 'PROJ', 'forge': 'none', 'authRef': 'jira-main'},
                'auth': clean_auth,
            }, repo, env_extra)
            self.assertEqual(rsave.returncode, 0, rsave.stdout + rsave.stderr)
            saved = json.loads(rsave.stdout)
            self.assertEqual(saved['authSaved'], 'jira-main')
            self.assertEqual(saved['authRefs'][0]['user'], email)
            self.assertNotIn(tok, rsave.stdout)

    def test_jira_forge_failure_and_server_draft_ignores_ambient_jira_email(self):
        # Bug caught (E1, E2): Jira Test connection returned ok:true when forge pairing failed on an unsupported remote,
        # and leaked ambient host JIRA_EMAIL into Server/DC draft token/env tests (switching PAT to Cloud Basic/v3).
        import http.server
        import threading

        pat = 'jira-server-pat-8888'
        seen = []

        class _H(http.server.BaseHTTPRequestHandler):
            def _run(self):
                n = int(self.headers.get('Content-Length') or '0')
                if n:
                    self.rfile.read(n)
                auth = self.headers.get('Authorization', '')
                seen.append((self.command, self.path, auth))
                if self.path == '/rest/api/2/project/OPS' and not auth:
                    code, body = 403, {'errorMessages': ['denied']}
                elif auth != f'Bearer {pat}':
                    code, body = 401, {'errorMessages': ['expected Bearer PAT']}
                elif self.path == '/rest/api/2/myself':
                    code, body = 200, {'name': 'svc', 'displayName': 'Service'}
                elif self.path == '/rest/api/2/project/OPS':
                    code, body = 200, {'key': 'OPS'}
                elif self.path == '/rest/api/2/search':
                    code, body = 200, {
                        'startAt': 0, 'maxResults': 50, 'total': 2,
                        'issues': [
                            {'id': '1', 'key': 'OPS-1', 'fields': {'summary': 'One'}},
                            {'id': '2', 'key': 'OPS-2', 'fields': {'summary': 'Two'}},
                        ],
                    }
                else:
                    code, body = 404, {'errorMessages': [self.path]}
                data = json.dumps(body).encode('utf-8')
                self.send_response(code)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_GET = _run
            do_POST = _run

            def log_message(self, _fmt, *_args):
                return None

        srv = http.server.HTTPServer(('127.0.0.1', 0), _H)
        thr = threading.Thread(target=srv.serve_forever, daemon=True)
        thr.start()
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)
        base_url = f'http://127.0.0.1:{srv.server_address[1]}'

        dst = __import__('dashboard_server_tracker')
        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, 'xdg')
            repo = os.path.join(td, 'repo')
            os.makedirs(os.path.join(repo, '.conveyor'))
            subprocess.run(['git', 'init', '-q', repo], check=True)
            subprocess.run(['git', '-C', repo, 'remote', 'add', 'origin', 'https://git.example.org/acme/app.git'], check=True)
            with open(os.path.join(repo, '.conveyor', 'project.json'), 'w', encoding='utf-8') as f:
                json.dump(_minimal_pack(), f, indent=2)

            # E1: unsupported remote with default forge='auto' must fail ok and surface forge error in normalized access check.
            env_bad_forge = {'XDG_CONFIG_HOME': xdg, 'JIRA_EMAIL': 'ambient@example.com'}
            rf = _host_exec_local('test', {
                'tracker': {'type': 'jira', 'host': base_url, 'project': 'OPS', 'forge': 'auto'},
                'auth': {'ref': 'jira-srv', 'type': 'jira', 'method': 'token', 'host': base_url, 'token': pat},
            }, repo, env_bad_forge)
            self.assertEqual(rf.returncode, 0, rf.stdout + rf.stderr)
            fres = json.loads(rf.stdout)
            self.assertFalse(fres['ok'], fres)
            norm_f = {c['name']: c for c in dst._normalize_checks(fres['checks'])}
            self.assertFalse(norm_f['access']['ok'], norm_f)
            self.assertIn('forge:', norm_f['access']['detail'])
            self.assertIn('2 open issues match', norm_f['access']['detail'])
            self.assertTrue(all(p.startswith('/rest/api/2/') for _m, p, _a in seen), seen)
            self.assertFalse(any(a.startswith('Basic ') for _m, _p, a in seen), seen)

            # E2: both token and env draft Server tests ignore ambient JIRA_EMAIL and return the open-issue count.
            for draft_auth, extra_env in (
                ({'ref': 'jira-srv', 'type': 'jira', 'method': 'token', 'host': base_url, 'token': pat}, {}),
                ({'ref': 'jira-srv-e', 'type': 'jira', 'method': 'env', 'host': base_url, 'envVar': 'TEST_JIRA_PAT'}, {'TEST_JIRA_PAT': pat}),
            ):
                seen.clear()
                env_ok = {'XDG_CONFIG_HOME': xdg, 'JIRA_EMAIL': 'ambient@example.com', **extra_env}
                rt = _host_exec_local('test', {
                    'tracker': {'type': 'jira', 'host': base_url, 'project': 'OPS', 'forge': 'none'},
                    'auth': draft_auth,
                }, repo, env_ok)
                self.assertEqual(rt.returncode, 0, rt.stdout + rt.stderr)
                tres = json.loads(rt.stdout)
                self.assertTrue(tres['ok'], tres)
                norm = {c['name']: c for c in dst._normalize_checks(tres['checks'])}
                self.assertIn('2 open issues match', norm['access']['detail'])
                self.assertTrue(all(p.startswith('/rest/api/2/') for _m, p, _a in seen), seen)
                self.assertFalse(any(a.startswith('Basic ') for _m, _p, a in seen), seen)
                self.assertNotIn(pat, rt.stdout)


if __name__ == '__main__':
    unittest.main()
