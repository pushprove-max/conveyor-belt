# SPDX-License-Identifier: Apache-2.0
"""Tests for /api/update and /api/update/* (dashboard_server_update.py) through Handler in-process
(dashboard_handlers.py): auth/CSRF, admin-only gating, strict body and query validation, engine command wiring,
202 async handoff vs sync 200 pin, atomic update-dismissed.json writes, ruling logs, two-machine SSH ordering
(remote self-update -> remote servicecheck -> local install/launcher/board), and RESTART_FILES tracking."""
import ast
import json
import os
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import OUT, RULINGS, ds, fresh_control

SHA_A = 'a' * 40
SHA_B = 'b' * 40
PW_MEMBER = 'ana horse battery'

STATUS_OK = {
    'running': {'version': '1.2.3', 'commit': SHA_A, 'source': 'install', 'machineCommit': SHA_A, 'defaultVersion': SHA_A},
    'policy': {'mode': 'auto', 'channel': 'releases', 'when': 'idle', 'windowUtc': '03:00-05:00',
               'checkMinutes': 30, 'keepVersions': 3, 'pin': None},
    'pin': None,
    'launcher': {'path': '$HOME/.local/bin/conveyor', 'state': 'user-managed', 'target': None},
    'cache': None,
    'installed': [{'commit': SHA_A, 'version': '1.2.3'}],
    'activity': {'activeCards': 0, 'releaseRunning': False, 'releaseRepo': None},
    'projects': [],
}
VERSIONS_OK = {'running': SHA_A, 'previous': None, 'limit': 20, 'versions': [{'version': '1.2.3', 'commit': SHA_A}]}
POLICY_OK = {'mode': 'notify', 'channel': 'main', 'when': 'window', 'windowUtc': '02:00-04:00',
             'checkMinutes': 60, 'keepVersions': 5, 'pin': None}
CHECK_OK = {'checkedAt': '2026-12-20T00:00:00Z', 'channel': 'releases',
            'latest': {'version': 'v1.3.0', 'commit': SHA_B}, 'error': None}

POST_CASES = (
    ('/api/update/check', {}),
    ('/api/update/apply', {'target': SHA_B, 'mode': 'idle'}),
    ('/api/update/rollback', {'target': SHA_A, 'mode': 'now', 'reason': 'bad release'}),
    ('/api/update/pin', {'target': SHA_B, 'version': 'v1.3.0', 'mode': 'idle'}),
    ('/api/update/unpin', {}),
    ('/api/update/cancel', {}),
    ('/api/update/skip', {'version': 'v1.3.0'}),
    ('/api/update/policy', {'mode': 'notify'}),
)


def _cp(argv, rc=0, out='', err=''):
    return subprocess.CompletedProcess(argv, rc, out, err)


def _rulings():
    return [json.loads(line) for line in dh.lines(RULINGS) if line.strip()]


def _is_main_guard(node):
    return (
        isinstance(node, ast.If)
        and isinstance(node.test, ast.Compare)
        and isinstance(node.test.left, ast.Name)
        and node.test.left.id == '__name__'
        and len(node.test.ops) == 1
        and isinstance(node.test.ops[0], ast.Eq)
        and len(node.test.comparators) == 1
        and isinstance(node.test.comparators[0], ast.Constant)
        and node.test.comparators[0].value == '__main__'
    )


def _iter_startup_nodes(node):
    for child in ast.iter_child_nodes(node):
        if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)) or _is_main_guard(child):
            continue
        yield child
        yield from _iter_startup_nodes(child)


def _import_names(node):
    if isinstance(node, ast.Import):
        return [alias.name for alias in node.names]
    if isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
        return [node.module, *(f'{node.module}.{alias.name}' for alias in node.names if alias.name != '*')]
    return []


def _resolve_local_module(mod_name, search_dirs):
    parts = mod_name.split('.')
    for base in search_dirs:
        for cand in (os.path.join(base, *parts) + '.py', os.path.join(base, *parts, '__init__.py')):
            if os.path.isfile(cand):
                return cand
    return None


def _server_startup_modules(entry_path, root, search_dirs):
    seen = set()
    stack = [entry_path]
    while stack:
        path = stack.pop()
        rel = os.path.relpath(path, root).replace(os.sep, '/')
        if rel in seen:
            continue
        seen.add(rel)
        with open(path, encoding='utf-8') as fh:
            tree = ast.parse(fh.read(), path)
        for node in _iter_startup_nodes(tree):
            for name in _import_names(node):
                cand = _resolve_local_module(name, search_dirs)
                if cand is not None:
                    stack.append(cand)
    return seen


def _read_restart_files():
    svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
    res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                         capture_output=True, text=True, check=True)
    return set(res.stdout.splitlines())


class UpdateRoutes(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        fresh_control()
        self.adm = dh.login(trust=True, label='upd-admin')[1]
        self.assertIsNone(dh.cli_add('ana', PW_MEMBER, admin=False))
        self.mem = dh.login(user='ana', password=PW_MEMBER, trust=True, label='upd-mem')[1]

    def _mock_host(self, target=None, host='buildbox', engine='/remote/main', records=None):
        recs = {'sample': '/remote/main'} if records is None else records
        p = mock.patch.object(ds, 'conveyor_host', return_value=(host, target, engine, recs))
        p.start()
        self.addCleanup(p.stop)

    def _mock_run(self, fn):
        p = mock.patch.object(ds, 'run_script', side_effect=fn)
        p.start()
        self.addCleanup(p.stop)

    def test_get_routes_require_auth_and_allow_member_and_admin(self):
        # Bug caught: GET /api/update or /api/update/versions bypassing authed(), blocking members, or dropping skipped.
        self._mock_host(target=None, host='local', engine=dh.M)
        dh.write(os.path.join(OUT, 'update-dismissed.json'), '{"skipped":"v1.3.0"}\n')
        calls = []

        def fake_run(argv, timeout, **_kw):
            calls.append(argv[-1])
            if 'status --json' in argv[-1]:
                return _cp(argv, 0, json.dumps(STATUS_OK))
            if 'versions' in argv[-1]:
                return _cp(argv, 0, json.dumps(VERSIONS_OK))
            return _cp(argv, 1, '', 'unexpected')

        self._mock_run(fake_run)
        for path in ('/api/update', '/api/update/versions'):
            self.assertEqual(dh.get(path).status, 401)
            for jar in (self.mem, self.adm):
                r = dh.get(path, jar)
                self.assertEqual(r.status, 200, (path, r.text))
                data = r.json()
                self.assertIsInstance(data, dict)
                if path == '/api/update':
                    self.assertEqual(data['skipped'], 'v1.3.0')
                    self.assertEqual(data['running']['commit'], SHA_A)
                else:
                    self.assertEqual(data['versions'][0]['commit'], SHA_A)
        self.assertTrue(any('self-update status --json' in c for c in calls))
        self.assertTrue(any('self-update versions --json' in c for c in calls))

    def test_get_versions_rejects_bad_limit_and_unknown_query_keys(self):
        # Bug caught: invalid ?limit= or extra query keys reaching self-update versions.
        self._mock_host(target=None, host='local', engine=dh.M)
        calls = []
        self._mock_run(lambda argv, _t, **_k: (calls.append(argv), _cp(argv, 0, json.dumps(VERSIONS_OK)))[1])
        for bad in ('limit=0', 'limit=51', 'limit=abc', 'limit=1&limit=2', 'foo=bar'):
            r = dh.get(f'/api/update/versions?{bad}', self.adm)
            self.assertEqual(r.status, 400, (bad, r.text))
        self.assertEqual(calls, [])
        r = dh.get('/api/update/versions?limit=15', self.adm)
        self.assertEqual(r.status, 200)
        self.assertIn('--limit 15', calls[0][-1])

    def test_all_post_routes_enforce_csrf_auth_and_admin_role(self):
        # Bug caught: non-admin member, unauthenticated caller, or cross-origin request reaching any mutating update route.
        self._mock_host(target=None, host='local', engine=dh.M)
        ran = []
        self._mock_run(lambda argv, _t, **_k: (ran.append(argv), _cp(argv, 0, '{}'))[1])
        for path, body in POST_CASES:
            self.assertEqual(dh.post(path, body, self.adm, origin='https://evil.example').status, 403, path)
            self.assertEqual(dh.post(path, body, self.adm, ctype='text/plain').status, 403, path)
            self.assertEqual(dh.post(path, body).status, 401, path)
            r_mem = dh.post(path, body, self.mem)
            self.assertEqual(r_mem.status, 403, (path, r_mem.text))
            self.assertEqual(r_mem.text, 'only an admin manages Conveyor updates')
        self.assertEqual(dh.post('/api/update/bogus', {}, self.adm).status, 404)
        self.assertEqual(ran, [])
        self.assertEqual(_rulings(), [])

    def test_validation_rejects_bad_targets_oversized_body_and_out_of_range_policy(self):
        # Bug caught: arbitrary URLs/refs, short SHAs, >4096-byte bodies, bool-as-int, or invalid policy values passing validation.
        self._mock_host(target=None, host='local', engine=dh.M)
        ran = []
        self._mock_run(lambda argv, _t, **_k: (ran.append(argv), _cp(argv, 0, '{}'))[1])

        big = {'reason': 'x' * 5000}
        self.assertEqual(dh.post('/api/update/apply', big, self.adm).status, 413)

        bad_cases = (
            ('/api/update/apply', {'target': 'https://evil.example/repo.git'}),
            ('/api/update/apply', {'target': 'refs/heads/main'}),
            ('/api/update/apply', {'target': 'main'}),
            ('/api/update/apply', {'target': 'a' * 39}),
            ('/api/update/apply', {'target': 'A' * 40}),
            ('/api/update/apply', {'target': None}),
            ('/api/update/apply', {'scope': 'board-only'}),
            ('/api/update/apply', {'scope': 'other', 'target': SHA_B}),
            ('/api/update/apply', {'mode': 'force'}),
            ('/api/update/apply', {'reason': 'line1\nline2'}),
            ('/api/update/apply', {'reason': 'r' * 241}),
            ('/api/update/apply', {'extra': 1}),
            ('/api/update/rollback', {'target': 'v1.2.3'}),
            ('/api/update/rollback', {'target': None}),
            ('/api/update/pin', {}),
            ('/api/update/pin', {'target': 'v1.2.3'}),
            ('/api/update/pin', {'target': SHA_B, 'version': ''}),
            ('/api/update/pin', {'target': SHA_B, 'version': 'v1\x00'}),
            ('/api/update/unpin', {'target': SHA_B}),
            ('/api/update/cancel', {'force': True}),
            ('/api/update/check', {'channel': 'nightly'}),
            ('/api/update/check', {'channel': None}),
            ('/api/update/check', {'force': 'yes'}),
            ('/api/update/skip', {'version': '1.2.3'}),
            ('/api/update/skip', {'version': 'main'}),
            ('/api/update/skip', {'skipped': 'v1.2.3'}),
            ('/api/update/policy', {}),
            ('/api/update/policy', {'mode': 'always'}),
            ('/api/update/policy', {'channel': 'beta'}),
            ('/api/update/policy', {'when': 'boot'}),
            ('/api/update/policy', {'windowUtc': '24:00-05:00'}),
            ('/api/update/policy', {'windowUtc': '03:00-05:60'}),
            ('/api/update/policy', {'checkMinutes': 14}),
            ('/api/update/policy', {'checkMinutes': 1441}),
            ('/api/update/policy', {'checkMinutes': True}),
            ('/api/update/policy', {'keepVersions': 1}),
            ('/api/update/policy', {'keepVersions': 11}),
            ('/api/update/policy', {'keepVersions': False}),
            ('/api/update/policy', {'unknown': 1}),
        )
        for path, body in bad_cases:
            r = dh.post(path, body, self.adm)
            self.assertEqual(r.status, 400, (path, body, r.status, r.text))
        self.assertEqual(ran, [])
        self.assertEqual(_rulings(), [])

    def test_unknown_fields_use_shared_check_extra_and_preserve_error_format(self):
        # Bug caught (F1): update routes kept a duplicate _check_extra instead of calling dashboard_server_base.check_extra,
        # risking drifted sorting or label prefix wording for unknown fields across route families.
        import dashboard_server_base as dsb
        import dashboard_server_update as dsu
        self.assertTrue(callable(dsb.check_extra))
        self.assertFalse(hasattr(dsu, '_check_extra'))
        self._mock_host(target=None, host='local', engine=dh.M)
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps(CHECK_OK)))
        cases = (
            ('/api/update/apply', {'target': SHA_B, 'zExtra': 1, 'aExtra': 2}, 'unknown field(s): aExtra, zExtra'),
            ('/api/update/policy', {'zOpt': 1, 'aOpt': 2}, 'unknown policy field(s): aOpt, zOpt'),
        )
        for path, body, expected in cases:
            with self.subTest(path=path, expected=expected):
                r = dh.post(path, body, self.adm)
                self.assertEqual(r.status, 400, (path, r.text))
                self.assertEqual(r.text, expected)
        ok = dh.post('/api/update/check', {'channel': 'main', 'force': True}, self.adm)
        self.assertEqual(ok.status, 200, ok.text)

    def test_sync_actions_policy_check_unpin_cancel_and_rulings(self):
        # Bug caught: JSON policy keys not mapped to engine CLI keys (window/every/keep), or rulings omitted on POSTs.
        self._mock_host(target=None, host='local', engine=dh.M)
        cmds = []

        def fake_run(argv, _timeout, **_kw):
            cmds.append(argv[-1])
            cmd = argv[-1]
            if 'self-update check' in cmd:
                return _cp(argv, 0, json.dumps(CHECK_OK))
            if 'self-update policy' in cmd:
                return _cp(argv, 0, json.dumps(POLICY_OK))
            if 'self-update unpin' in cmd:
                return _cp(argv, 0, json.dumps(STATUS_OK['policy']))
            if 'self-update cancel' in cmd:
                return _cp(argv, 0, 'conveyor: self-update cancel requested\n')
            return _cp(argv, 1, '', 'unexpected')

        self._mock_run(fake_run)
        self.assertEqual(dh.post('/api/update/check', {'channel': 'main', 'force': True}, self.adm).status, 200)
        self.assertEqual(dh.post('/api/update/policy', {
            'mode': 'notify', 'channel': 'main', 'when': 'window',
            'windowUtc': '02:00-04:00', 'checkMinutes': 60, 'keepVersions': 5,
        }, self.adm).status, 200)
        self.assertEqual(dh.post('/api/update/unpin', {}, self.adm).status, 200)
        self.assertEqual(dh.post('/api/update/cancel', {}, self.adm).status, 200)

        self.assertIn('self-update check --channel main --force --json', cmds[0])
        self.assertIn('mode=notify channel=main when=window window=02:00-04:00 every=60 keep=5', cmds[1])
        self.assertIn('self-update unpin', cmds[2])
        self.assertIn('self-update cancel', cmds[3])
        rs = _rulings()
        self.assertEqual([r['question'] for r in rs], [
            'Board update check', 'Board update policy', 'Board update unpin', 'Board update cancel',
        ])
        self.assertTrue(all(r['user'] == 'max' for r in rs))

    def test_skip_writes_dismissed_atomically_clears_null_and_refuses_symlink(self):
        # Bug caught: skip writing wrong JSON key ("version" instead of "skipped") or following a symlink.
        path = os.path.join(OUT, 'update-dismissed.json')
        r = dh.post('/api/update/skip', {'version': 'v1.4.2'}, self.adm)
        self.assertEqual(r.status, 200)
        self.assertEqual(r.json(), {'skipped': 'v1.4.2'})
        self.assertEqual(json.loads(dh.read(path)), {'skipped': 'v1.4.2'})

        r2 = dh.post('/api/update/skip', {'version': None}, self.adm)
        self.assertEqual(r2.status, 200)
        self.assertEqual(json.loads(dh.read(path)), {'skipped': None})

        os.remove(path)
        victim = os.path.join(dh.F, 'victim.json')
        dh.write(victim, '{"keep":true}')
        os.symlink(victim, path)
        r3 = dh.post('/api/update/skip', {'version': 'v1.5.0'}, self.adm)
        self.assertEqual(r3.status, 409)
        self.assertEqual(dh.read(victim), '{"keep":true}')
        self.assertEqual(len(_rulings()), 2)

    def test_pin_running_commit_returns_200_sync_and_different_commit_returns_202(self):
        # Bug caught: pinning at already-running commit needlessly triggering 202 async switch, or switching commit returning 200.
        self._mock_host(target=None, host='local', engine=dh.M)
        cmds = []

        def fake_run(argv, _timeout, **_kw):
            cmds.append(argv[-1])
            if 'status --json' in argv[-1]:
                return _cp(argv, 0, json.dumps(STATUS_OK))
            if 'self-update pin' in argv[-1]:
                return _cp(argv, 0, json.dumps(POLICY_OK))
            return _cp(argv, 1, '', 'unexpected')

        self._mock_run(fake_run)
        r_same = dh.post('/api/update/pin', {'target': SHA_A, 'version': 'v1.2.3', 'reason': 'hold'}, self.adm)
        self.assertEqual(r_same.status, 200, r_same.text)
        self.assertIn('self-update status --json', cmds[0])
        self.assertIn(f'self-update pin {SHA_A} --version v1.2.3 --by max --reason hold', cmds[1])
        self.assertNotIn('--now', cmds[1])

        cmds.clear()
        r_diff = dh.post('/api/update/pin', {'target': SHA_B, 'mode': 'now', 'reason': 'pin b'}, self.adm)
        self.assertEqual(r_diff.status, 202, r_diff.text)
        self.assertEqual(r_diff.json()['target'], SHA_B)
        self.assertIn(f'self-update pin {SHA_B} --by max --reason \'pin b\' --now', cmds[1])
        self.assertEqual([r['answer'] for r in _rulings()], [
            f'{SHA_A} (running): hold',
            f'{SHA_B} (now): pin b',
        ])

    def test_checkout_pin_matching_install_still_starts_switch(self):
        self._mock_host(target=None, host='local', engine=dh.M)
        status = dict(STATUS_OK, running=dict(STATUS_OK['running'], machineState='checkout', machineCommit=None))
        self._mock_run(lambda argv, _t, **_kw: _cp(argv, 0, json.dumps(status if 'status --json' in argv[-1] else POLICY_OK)))
        response = dh.post('/api/update/pin', {'target': SHA_A}, self.adm)
        self.assertEqual(response.status, 202, response.text)

    def test_pin_fails_closed_when_status_fails(self):
        # Bug caught: pin swallowing a self-update status error and blindly returning 202 to start a switch.
        self._mock_host(target=None, host='local', engine=dh.M)
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 1, '', 'status unavailable'))
        r = dh.post('/api/update/pin', {'target': SHA_B, 'mode': 'idle'}, self.adm)
        self.assertEqual(r.status, 502, r.text)
        self.assertIn('status unavailable', r.text)
        self.assertEqual(_rulings(), [])

    def test_two_machine_ssh_order_and_servicecheck_gate(self):
        # Bug caught: local Board/launcher renewal running before remote servicecheck() succeeds, or running when servicecheck() fails.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        steps = []
        fail_check = [False]

        def fake_run(argv, _timeout, **_kw):
            is_ssh = argv[0] == 'ssh'
            script = argv[-1]
            if is_ssh and 'self-update apply' in script:
                steps.append('remote-apply')
                self.assertIn('portable.sh', script)
                self.assertIn(f'--target {SHA_B}', script)
                return _cp(argv, 0, 'conveyor: self-update update started\n')
            if is_ssh and 'servicecheck' in script:
                steps.append('remote-servicecheck')
                if fail_check[0]:
                    return _cp(argv, 1, '', 'servicecheck failed: loop still on old commit')
                return _cp(argv, 0, f'REMOTE_TARGET={SHA_B}\n')
            if not is_ssh and 'install' in script and 'board' in script and '_su_refresh_launcher' in script:
                steps.append('local-renew')
                self.assertIn(SHA_B, script)
                self.assertIn('_su_launcher_ok', script)
                self.assertLess(script.index('_su_launcher_ok'), script.index('enginerecord'))
                self.assertLess(script.index('_su_launcher_ok'), script.index('_su_refresh_launcher'))
                self.assertLess(script.index('_su_refresh_launcher'), script.index(' board'))
                return _cp(argv, 0, 'ok\n')
            return _cp(argv, 1, '', f'unexpected: {argv}')

        self._mock_run(fake_run)
        r = dh.post('/api/update/apply', {'target': SHA_B, 'mode': 'now'}, self.adm)
        self.assertEqual(r.status, 202, r.text)
        self.assertEqual(steps, ['remote-apply', 'remote-servicecheck', 'local-renew'])

        steps.clear()
        fail_check[0] = True
        r2 = dh.post('/api/update/apply', {'target': SHA_B, 'mode': 'idle'}, self.adm)
        self.assertEqual(r2.status, 202, r2.text)
        self.assertEqual(steps, ['remote-apply', 'remote-servicecheck'])

    def test_board_only_sync_and_rollback_wire_commands_and_rulings(self):
        # Bug caught: board-only scope touching the remote host, or rollback passing --target instead of positional sha.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        events = []

        def fake_run(argv, _timeout, **_kw):
            is_ssh = argv[0] == 'ssh'
            script = argv[-1]
            events.append((is_ssh, script))
            if is_ssh and 'servicecheck' in script:
                return _cp(argv, 0, f'REMOTE_TARGET={SHA_A}\n')
            return _cp(argv, 0, 'ok\n')

        self._mock_run(fake_run)
        r_board = dh.post('/api/update/apply', {'scope': 'board-only', 'target': SHA_B}, self.adm)
        self.assertEqual(r_board.status, 202, r_board.text)
        self.assertEqual(r_board.json()['scope'], 'board-only')
        self.assertEqual(len(events), 1)
        self.assertFalse(events[0][0])
        self.assertIn(f'install {SHA_B}', events[0][1])

        events.clear()
        r_rb = dh.post('/api/update/rollback', {'target': SHA_A, 'mode': 'now', 'reason': 'regress'}, self.adm)
        self.assertEqual(r_rb.status, 202, r_rb.text)
        self.assertTrue(events[0][0])
        self.assertIn(f'self-update rollback {SHA_A} --now --reason regress', events[0][1])
        self.assertNotIn('--target', events[0][1])
        self.assertEqual(len(_rulings()), 2)

    def test_restart_files_tracks_dashboard_server_update(self):
        # Bug caught: omitting dashboard_server_update.py from RESTART_FILES leaves running servers stale after auto-update.
        self.assertIn('.claude/scripts/dashboard_server_update.py', _read_restart_files())

    def test_restart_files_tracks_all_server_startup_modules(self):
        # Bug caught (#3956): omitting dashboard_server_notes.py or dashboard_server_testsreset.py (or any future module
        # imported at dashboard_server.py startup) from RESTART_FILES leaves running servers on old code after update.
        root = os.path.dirname(os.path.dirname(dh.SCRIPTS))
        search_dirs = (dh.SCRIPTS, os.path.join(root, 'conveyor'))
        loaded = _server_startup_modules(os.path.join(dh.SCRIPTS, 'dashboard_server.py'), root, search_dirs)
        missing = sorted(loaded - _read_restart_files())
        self.assertEqual(missing, [], f'RESTART_FILES missing startup modules loaded by dashboard_server.py: {missing}')

    def test_get_update_refuses_malformed_and_symlinked_dismissed_file(self):
        # Bug caught: GET /api/update silently returning skipped: null on extra keys, bad JSON, invalid tag, or symlink.
        self._mock_host(target=None, host='local', engine=dh.M)
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, json.dumps(STATUS_OK)))
        dism = os.path.join(OUT, 'update-dismissed.json')
        for bad in ('{"skipped":"v1.1.0","extra":1}\n', '{not-json\n', '{"skipped":"main"}\n', '{"skipped":123}\n'):
            dh.write(dism, bad)
            r = dh.get('/api/update', self.adm)
            self.assertEqual(r.status, 500, (bad, r.status, r.text))
            self.assertIn('update-dismissed.json', r.text)
        os.remove(dism)
        target = os.path.join(dh.F, 'real-dismissed.json')
        dh.write(target, '{"skipped":"v1.1.0"}\n')
        os.symlink(target, dism)
        r_sym = dh.get('/api/update', self.adm)
        self.assertEqual(r_sym.status, 500, r_sym.text)
        self.assertIn('symlink', r_sym.text)

    def test_apply_records_reason_in_ruling(self):
        # Bug caught: POST /api/update/apply accepting reason and silently dropping it from the ruling row.
        self._mock_host(target=None, host='local', engine=dh.M)
        self._mock_run(lambda argv, _t, **_k: _cp(argv, 0, 'conveyor: self-update update started\n'))
        r = dh.post('/api/update/apply', {'target': SHA_B, 'mode': 'idle', 'reason': 'hotfix'}, self.adm)
        self.assertEqual(r.status, 202, r.text)
        rs = _rulings()
        self.assertEqual(len(rs), 1)
        self.assertEqual(rs[0]['answer'], f'{SHA_B} (machine, idle): hotfix')

    def test_remote_wait_script_waits_past_150s_while_draining_and_checks_service(self):
        # Bug caught: two-machine wait script aborting idle drain after 150 s before remote worker reaches done.
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        wait_calls = []

        def fake_run(argv, timeout, **_kw):
            script = argv[-1]
            if 'servicecheck' in script:
                wait_calls.append((timeout, script))
                return _cp(argv, 0, f'REMOTE_TARGET={SHA_B}\n')
            return _cp(argv, 0, 'ok\n')

        self._mock_run(fake_run)
        r = dh.post('/api/update/apply', {'target': SHA_B, 'mode': 'idle'}, self.adm)
        self.assertEqual(r.status, 202, r.text)
        self.assertEqual(len(wait_calls), 1)
        wait_timeout, wrapped = wait_calls[0]
        self.assertGreaterEqual(wait_timeout, 7200)

        # Run the actual wait script with a fake draining->done state and a sleep shim that jumps past 150 s.
        import importlib
        dsu = importlib.import_module('dashboard_server_update')
        fake_home = os.path.join(dh.F, 'remote-home')
        mach = os.path.join(fake_home, '.config', 'conveyor', 'machine')
        fake_main = os.path.join(dh.F, 'remote-main')
        lib_dir = os.path.join(fake_main, 'conveyor', 'lib')
        os.makedirs(mach, exist_ok=True)
        os.makedirs(lib_dir, exist_ok=True)
        dh.write(os.path.join(lib_dir, 'portable.sh'), 'p_path() { :; }\n')
        dh.write(os.path.join(lib_dir, 'install.sh'),
                 'servicecheck() { printf "CHECKED=%s\\n" "$1"; [ "$1" = "' + SHA_B + '" ]; }\n')
        st_file = os.path.join(mach, 'self-update.json')
        lk_file = os.path.join(mach, 'self-update.lock')
        dh.write(st_file, json.dumps({'state': 'draining', 'target': {'commit': SHA_B}, 'error': None}))
        dh.write(lk_file, '')
        script = dsu._remote_wait_and_check_script(fake_main, SHA_B)
        harness = (
            'exec 7>"$LK"; flock -n 7 || exit 9; '
            'sleep_n=0; sleeps=(); '
            'sleep() { sleeps+=("$1"); sleep_n=$((sleep_n + 1)); '
            'if [ "$sleep_n" -eq 1 ]; then SECONDS=$((SECONDS + 200)); '
            'elif [ "$sleep_n" -eq 2 ]; then printf \'{"state":"done","target":{"commit":"%s"},"error":null}\\n\' "$SHA" > "$ST"; fi; }; '
            'export -f sleep 2>/dev/null || :; '
            + script + '; '
            'rc=$?; printf "SLEEPS=%s\\n" "${sleeps[*]}"; exit "$rc"'
        )
        env = dict(os.environ, HOME=fake_home, XDG_CONFIG_HOME=os.path.join(fake_home, '.config'),
                   LK=lk_file, ST=st_file, SHA=SHA_B)
        res = subprocess.run(['bash', '-c', harness], capture_output=True, text=True, env=env, timeout=15, check=False)
        self.assertEqual(res.returncode, 0, (res.stdout, res.stderr))
        self.assertIn(f'CHECKED={SHA_B}', res.stdout)
        self.assertIn(f'REMOTE_TARGET={SHA_B}', res.stdout)
        self.assertIn('SLEEPS=15 15', res.stdout)
        self.assertIn(f'CONVEYOR_RESTART_LIMIT:-{dsu.UPDATE_REMOTE_DRAIN_MIN}', wrapped)

    def test_local_board_script_refuses_missing_launcher_before_enginerecord(self):
        # Bug caught (E5): _local_board_script called _su_refresh_launcher without _su_launcher_ok, so a target
        # lacking bin/conveyor with a regular-file launcher failed with raw cat output instead of the guard message.
        import importlib
        dsu = importlib.import_module('dashboard_server_update')
        fake_home = os.path.join(dh.F, 'lb-home')
        launcher_dir = os.path.join(fake_home, '.local', 'bin')
        launcher = os.path.join(launcher_dir, 'conveyor')
        ver_dir = os.path.join(fake_home, '.local', 'share', 'conveyor', 'versions', SHA_B)
        local_root = os.path.join(dh.F, 'lb-root')
        local_conv = os.path.join(local_root, 'conveyor')
        local_main = os.path.join(dh.F, 'lb-main')
        board_log = os.path.join(dh.F, 'lb-board.log')
        os.makedirs(launcher_dir, exist_ok=True)
        os.makedirs(ver_dir, exist_ok=True)
        os.makedirs(local_conv, exist_ok=True)
        os.makedirs(os.path.join(local_main, '.git'), exist_ok=True)
        os.makedirs(os.path.join(local_main, '.conveyor'), exist_ok=True)
        dh.write(launcher, '#!/bin/sh\n# keep user launcher\n')
        os.chmod(launcher, 0o755)
        dh.write(os.path.join(local_main, '.conveyor', 'project.json'), json.dumps({'plugin': {'follow': 'releases'}}))
        os.symlink(os.path.join(dh.ROOT, 'conveyor', 'lib'), os.path.join(local_conv, 'lib'))
        dh.write(os.path.join(local_conv, 'conveyor.sh'),
                 f'#!/bin/sh\n[ "$1" = board ] && printf "%s\\n" "$*" >> {board_log!r}\nexit 0\n')
        script = dsu._local_board_script(local_main, local_root, SHA_B)
        env = dict(os.environ, HOME=fake_home,
                   XDG_DATA_HOME=os.path.join(fake_home, '.local', 'share'),
                   XDG_CONFIG_HOME=os.path.join(fake_home, '.config'))
        res = subprocess.run(['bash', '-c', script], capture_output=True, text=True, env=env, timeout=15, check=False)
        self.assertEqual(res.returncode, 1, (res.stdout, res.stderr))
        self.assertIn(f'target {SHA_B} lacks bin/conveyor; launcher left untouched', res.stderr)
        with open(launcher, encoding='utf-8') as f:
            self.assertEqual(f.read(), '#!/bin/sh\n# keep user launcher\n')
        self.assertFalse(os.path.exists(os.path.join(local_main, '.git', 'conveyor-engine.json')))
        self.assertFalse(os.path.exists(board_log))

    def test_apply_without_target_omits_flag_and_skips_remote_wait_when_up_to_date(self):
        # Bug caught (#4624 E1): POST /api/update/apply without target on two-machine SSH waited on stale
        # self-update.json (or hung until timeout) when remote self-update apply printed "engine is up to date".
        self._mock_host(target='user@buildbox', host='buildbox', engine='/remote/main')
        steps = []

        def fake_run(argv, _timeout, **_kw):
            script = argv[-1]
            if 'self-update apply' in script:
                steps.append(script)
                return _cp(argv, 0, f'conveyor: engine is up to date ({SHA_B[:7]})\n')
            steps.append('unexpected-follow-up')
            return _cp(argv, 1, '', f'unexpected: {argv}')

        self._mock_run(fake_run)
        r = dh.post('/api/update/apply', {'mode': 'idle'}, self.adm)
        self.assertEqual(r.status, 202, r.text)
        self.assertEqual(r.json()['target'], None)
        self.assertEqual(len(steps), 1, steps)
        self.assertIn('self-update apply', steps[0])
        self.assertNotIn('--target', steps[0])
        rs = _rulings()
        self.assertEqual(len(rs), 1)
        self.assertEqual(rs[0]['answer'], 'latest (machine, idle)')


if __name__ == '__main__':
    unittest.main()
