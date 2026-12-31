# SPDX-License-Identifier: Apache-2.0
"""Tests for /api/accounts/*, /ws/accounts/login, and /control account-policy gating (dashboard_server_accounts*.py)
through Handler in-process (dashboard_handlers.py): auth/CSRF/admin/session/flowToken isolation (including LOCAL tabs),
Cache-Control: no-store on all responses, all 4 providers over local and mocked SSH transport, once-only stdin code,
SSH reply loss and Board restart recovery, independent URL validation and fixed error codes, canary secret absence,
OpenCode terminal-grant gating + single-use ticket + non-tmux WS PTY (OSC52 stripping, zero scrollback, pgid cleanup),
and atomic account-policy control validation plus RESTART_FILES coverage."""
import contextlib
import importlib
import io
import json
import os
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
import dashboard_handlers_accounts_helpers as ah
import dashboard_server_accounts as accts
import dashboard_server_accounts_validate as aval
import dashboard_server_accounts_ws as aws
import dashboard_server_term_policy as tp
import dashboard_server_update as upd
from dashboard_handlers import OUT, RULINGS, ds

PW_ADMIN2 = 'admin two battery horse'
PW_MEMBER = 'member one battery horse'
JOB_CL = 'lg-1700000001-0123abcd'
JOB_CX = 'lg-1700000002-0123abcd'
JOB_AG = 'lg-1700000003-0123abcd'
JOB_OC = 'lg-1700000004-0123abcd'

CANARY_CODE = 'CANARY_CODE_9x7z2q'
CANARY_URL = 'https://claude.ai/oauth/authorize?s=CANARY_URL_8m4n2p'
CANARY_DEV_CODE = 'DEVX-9988'
CANARY_EMAIL = 'canary-secret@example.com'


def _cp(argv, rc=0, out='', err=''):
    return subprocess.CompletedProcess(argv, rc, out, err)


def _rulings():
    return [json.loads(line) for line in dh.lines(RULINGS) if line.strip()]


def _req(method, path, body=None, headers=None, jar=None, client='127.0.0.1'):
    hdrs = []
    if headers:
        hdrs.extend(headers)
    if body is not None:
        hdrs.append(('Content-Type', dh.J))
    return dh.call(method, path, body=b'' if body is None else body, headers=hdrs, jar=jar, client=client)


def _hdrs(origin=None, host=None):
    h = [('Origin', origin or dh.U)]
    if host:
        h.append(('Host', host))
    return h


def _parse_json(resp):
    return resp.json()


def _pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def _pgid_alive(pgid):
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False


def _read_restart_files():
    svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
    res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                         capture_output=True, text=True, check=True)
    return set(res.stdout.splitlines())


class AccountsBase(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        accts.reset_state()
        fpath = accts._flow_store_path()
        if os.path.exists(fpath):
            os.remove(fpath)
        self.admin = dh.login(trust=True, label='acct-admin')[1]
        self._add_user('admin2', 'admin', PW_ADMIN2)
        self._add_user('member1', 'member', PW_MEMBER)
        r_a2, self.admin2 = dh.login(user='admin2', password=PW_ADMIN2)
        self.assertEqual(r_a2.status, 200)
        r_m1, self.member = dh.login(user='member1', password=PW_MEMBER)
        self.assertEqual(r_m1.status, 200)

    def tearDown(self):
        accts.reset_state()

    def _add_user(self, name, role, password):
        out = dh.post('/users', {'action': 'add', 'user': name, 'role': role, 'as': dh.as_of(self.admin)}, jar=self.admin)
        self.assertEqual(out.status, 200, f'add user {name} failed: {out.status} {out.body!r}')
        tok = _parse_json(out)['link'].split('#', 1)[1]
        out = dh.post('/setup', {'token': tok, 'password': password})
        self.assertEqual(out.status, 200, f'setup user {name} failed: {out.status} {out.body!r}')

    def _start_job(self, cli, job_id, *, jar=None, intent='add', account='work', prompt=None,
                   target=None, local_mode=False):
        def fake_run(argv, timeout, env=None, stdin=None):
            return _cp(argv, 0, json.dumps({
                'ok': True, 'jobId': job_id, 'cli': cli, 'intent': intent,
                'account': None if cli in ('antigravity', 'opencode') else account,
                'phase': 'waiting', 'prompt': prompt, 'error': None,
                'expiresAt': '2030-01-01T00:00:00Z', 'startedAt': '2026-12-30T00:00:00Z',
                'updatedAt': '2026-12-30T00:00:00Z', 'codeAccepted': False,
            }))
        body = {'cli': cli, 'intent': intent}
        if cli in ('claude', 'codex') and account is not None:
            body['account'] = account
        hdrs = _hdrs(origin=dh.U, host=dh.H) if local_mode else _hdrs()
        send_jar = None if local_mode else (jar or self.admin)
        with mock.patch.object(accts._control, 'conveyor_host', return_value=('box', target, '/opt/conv', {'demo': '/opt/demo'})), \
             mock.patch.object(accts._control, 'board_main', return_value='/opt/conv'), \
             mock.patch.object(accts._control, 'run_script', side_effect=fake_run):
            resp = _req('POST', '/api/accounts/login/start', body, headers=hdrs, jar=send_jar)
        self.assertEqual(resp.status, 200, f'start failed: {resp.status} {resp.body!r}')
        self.assertEqual(resp.headers.get('Cache-Control'), 'no-store')
        return _parse_json(resp)['flowToken']


class TestAccountsAuthAndPolicy(AccountsBase):
    def test_auth_origin_admin_session_and_no_store_on_all_routes(self):
        # Bug caught: an /api/accounts/* route allowed unauth, member, cross-origin, wrong-session,
        # or wrong-flowToken callers, or omitted Cache-Control: no-store on an error or success reply.
        tok = self._start_job('claude', JOB_CL, prompt={'url': CANARY_URL})
        routes = [
            ('/api/accounts/list', {}),
            ('/api/accounts/login/start', {'cli': 'claude', 'intent': 'add', 'account': 'second'}),
            ('/api/accounts/login/poll', {'jobId': JOB_CL, 'flowToken': tok}),
            ('/api/accounts/login/code', {'jobId': JOB_CL, 'flowToken': tok, 'code': 'abc-123'}),
            ('/api/accounts/login/cancel', {'jobId': JOB_CL, 'flowToken': tok}),
            ('/api/accounts/login/ticket', {'jobId': JOB_CL, 'flowToken': tok}),
            ('/api/accounts/remove', {'cli': 'claude', 'account': 'work'}),
        ]
        for path, body in routes:
            with self.subTest(path=path, case='unauth'):
                r = _req('POST', path, body, headers=_hdrs())
                self.assertEqual(r.status, 401)
                self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
            with self.subTest(path=path, case='member'):
                r = _req('POST', path, body, headers=_hdrs(), jar=self.member)
                self.assertEqual(r.status, 403)
                self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
            with self.subTest(path=path, case='cross-origin'):
                r = _req('POST', path, body, headers=_hdrs(origin='https://evil.example'), jar=self.admin)
                self.assertEqual(r.status, 403)
                self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
        for path, body in routes[2:6]:
            with self.subTest(path=path, case='wrong-session'):
                r = _req('POST', path, body, headers=_hdrs(), jar=self.admin2)
                self.assertEqual(r.status, 403)
                self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
            wrong = {**body, 'flowToken': 'Z' * 43}
            with self.subTest(path=path, case='wrong-flowToken'):
                r = _req('POST', path, wrong, headers=_hdrs(), jar=self.admin)
                self.assertEqual(r.status, 403)
                self.assertEqual(r.headers.get('Cache-Control'), 'no-store')

    def test_separate_local_tabs_cannot_cross_access_flows(self):
        # Bug caught: LOCAL admin mode shares one username so a second tab without the initiating
        # flowToken could poll, submit code to, cancel, or take an OpenCode ticket for tab 1's login.
        def set_local(store):
            store[ds.NO_LOGIN_HERE] = True
        ds.change_store(set_local)
        tok = self._start_job('opencode', JOB_OC, intent='reauth', prompt={'mode': 'pty'}, local_mode=True)
        local_hdrs = _hdrs(origin=dh.U, host=dh.H)
        for path, extra in (
            ('/api/accounts/login/poll', {}),
            ('/api/accounts/login/code', {'code': '123456'}),
            ('/api/accounts/login/cancel', {}),
            ('/api/accounts/login/ticket', {}),
        ):
            r = _req('POST', path, {'jobId': JOB_OC, 'flowToken': 'B' * 43, **extra},
                     headers=local_hdrs)
            self.assertEqual(r.status, 403, f'LOCAL wrong token leaked {path}: {r.status}')
            self.assertEqual(r.headers.get('Cache-Control'), 'no-store')
        # Initiating tab with matching flowToken succeeds on poll.
        with mock.patch.object(accts._control, 'conveyor_host', return_value=('box', None, '/opt/conv', {'demo': '/opt/demo'})), \
             mock.patch.object(accts._control, 'board_main', return_value='/opt/conv'), \
             mock.patch.object(accts._control, 'run_script', return_value=_cp([], 0, json.dumps({
                 'ok': True, 'job': {
                     'jobId': JOB_OC, 'cli': 'opencode', 'intent': 'reauth', 'account': None,
                     'phase': 'waiting', 'prompt': {'mode': 'pty'}, 'error': None,
                 },
             }))):
            r = _req('POST', '/api/accounts/login/poll', {'jobId': JOB_OC, 'flowToken': tok},
                     headers=local_hdrs)
        self.assertEqual(r.status, 200)
        self.assertEqual(r.headers.get('Cache-Control'), 'no-store')

    def test_control_account_policy_mutations_require_admin_and_validate_atomic_payload(self):
        # Bug caught: non-admin member could mutate account, review-account, account-order,
        # account-policy, guard, or guard-5h on POST /control, or bad policy payloads bypassed validation.
        pol_ok = json.dumps({'expected': {'guard': 50}, 'set': {'guard': 75, 'accountOrder': {'claude': [None, 'work']}}})
        actions = [
            ('account', ['work']),
            ('review-account', ['work']),
            ('account-order', ['claude', 'default', 'work']),
            ('account-policy', [pol_ok]),
            ('guard', ['80']),
            ('guard-5h', ['70']),
        ]
        for act, args in actions:
            with self.subTest(action=act):
                r = dh.ctl(dh.act(act, *args), self.member)
                self.assertEqual(r.status, 403, f'member changed {act}: {r.status} {r.body!r}')
        # Bad shapes rejected (boolean as int, reserved codex name, empty set, extra keys).
        self.assertFalse(aval.account_control_ok('account-order', ['codex', 'review']))
        self.assertFalse(aval.account_control_ok('account-policy', [json.dumps({'expected': {}, 'set': {'guard': True}})]))
        self.assertFalse(aval.account_control_ok('account-policy', [json.dumps({'expected': {}, 'set': {}})]))
        self.assertFalse(aval.account_control_ok('account-policy', [json.dumps({'expected': {}, 'set': {'guard': 50}, 'extra': 1})]))
        self.assertTrue(aval.account_control_ok('account-policy', [pol_ok]))
        # Stale exit 3 from host maps to HTTP 412.
        with mock.patch.object(ds, 'run_script', return_value=_cp([], 3, '', 'conveyor: account-policy is stale (guard changed); nothing changed\n')):
            r = dh.ctl(dh.act('account-policy', pol_ok), self.admin)
        self.assertEqual(r.status, 412)

    def test_restart_files_include_new_account_modules(self):
        # Bug caught: dashboard_service.sh RESTART_FILES missed a new startup module so Board updates skipped restart.
        rf = _read_restart_files()
        for rel in (
            '.claude/scripts/dashboard_server_accounts.py',
            '.claude/scripts/dashboard_server_accounts_validate.py',
            '.claude/scripts/dashboard_server_accounts_ws.py',
        ):
            self.assertIn(rel, rf)

    def test_flow_store_outside_web_root_and_conv_cmd_reused(self):
        # Bug caught: flow metadata inside static served directory let signed-in members read active admin
        # flows via GET /account-login-flows.json (E1), or duplicated _conv_cmd drifted from _update (E4).
        self._start_job('claude', JOB_CL, prompt={'url': CANARY_URL})
        flow_path = accts._flow_store_path()
        self.assertTrue(os.path.isfile(flow_path))
        self.assertEqual(os.path.dirname(os.path.realpath(flow_path)), os.path.dirname(os.path.realpath(ds.AUTH)))
        self.assertNotEqual(os.path.dirname(os.path.realpath(flow_path)), os.path.realpath(OUT))
        self.assertFalse(os.path.exists(os.path.join(OUT, 'account-login-flows.json')))
        self.assertEqual(stat.S_IMODE(os.stat(flow_path).st_mode), 0o600)
        r = _req('GET', '/account-login-flows.json', jar=self.member)
        self.assertEqual(r.status, 404, f'member read flow store: {r.status} {r.body!r}')
        self.assertFalse(hasattr(accts, '_conv_cmd'))
        self.assertFalse(hasattr(aws, '_pty_script'))
        self.assertIs(accts._update._conv_cmd, upd._conv_cmd)
        self.assertIs(aws._update._conv_cmd, upd._conv_cmd)

    def test_member_preset_cannot_mutate_guard_or_accounts(self):
        # Bug caught: non-admin members bypassed admin_required() on guard/account/review-account via
        # preset apply/putback/undo with CONVEYOR_PRESET_MEMBER=1 (E3).
        conv_dir = os.path.join(dh.ROOT, 'conveyor')
        with ah.conveyor_pylib(conv_dir):
            from pylib.control import presets as cp
            from pylib.control.core import Refused
            rec = {
                'cap': 6, 'guard': 75, 'account': 'work', 'reviewAccount': 'work',
                'suiteMachine': {'kind': 'local'}, 'lanes': [], 'rules': {},
                'preset': {'id': 'p1', 'version': 1, 'at': '2026-12-30T00:00:00Z',
                           'set': {'guard': 75}, 'was': {'preset': None, 'guard': 50}},
            }
            preset = {'id': 'p1', 'name': 'Test', 'version': 1,
                      'set': {'guard': None, 'account': 'other', 'reviewAccount': 'other', 'cap': 4}}
            opts = {
                'member': True, 'missing': [], 'host': '/nonexistent', 'suitetag': 't',
                'presettop': ['cap', 'guard', 'account', 'reviewAccount', 'suiteMachine'],
                'presetrules': [], 'boxes': [],
            }
            d = cp.diff(rec, preset, opts)
            by_key = {ch['key']: ch['kept'] for ch in d['changes']}
            self.assertIsNone(by_key['cap'])
            self.assertIn('only an admin', by_key['guard'] or '')
            self.assertIn('only an admin', by_key['account'] or '')
            self.assertIn('only an admin', by_key['reviewAccount'] or '')
            for blocked_key in ('guard', 'account', 'reviewAccount'):
                rec_u = {**rec, 'preset': {**rec['preset'], 'was': {'preset': None, blocked_key: 'old'}}}
                with mock.patch.object(cp, 'record', return_value=(rec_u, [])), self.assertRaises(Refused):
                    cp.undo(opts, [], lambda *_: None)
            # Shell presetdiff()/presetundosh() enforce the same restriction.
            with tempfile.TemporaryDirectory() as tmp:
                host = os.path.join(tmp, 'host.json')
                with open(host, 'w', encoding='utf-8') as f:
                    json.dump({'accounts': [{'name': 'other', 'configDir': '~/.claude-other'}]}, f)
                sh_diff = ah.run_shell_presetdiff(conv_dir, host, rec, preset)
                sh_kept = {ch['key']: ch['kept'] for ch in sh_diff['changes']}
                self.assertIn('only an admin', sh_kept['guard'] or '')
                self.assertIn('only an admin', sh_kept['account'] or '')
                self.assertIn('only an admin', sh_kept['reviewAccount'] or '')


class TestAccountsLifecycleAndCanaries(AccountsBase):
    def test_all_four_providers_local_and_ssh_code_stdin_cancel_timeout_ssh_loss_and_restart_recovery(self):
        # Bug caught: Board leaked secrets into argv/rulings/logs/flows, failed over mocked SSH transport,
        # lost flow binding across Board restart, or echoed raw host stderr on SSH reply loss / timeout.
        seen_argv = []
        seen_stdin = []
        stderr_buf = io.StringIO()

        def host_info_ssh():
            return ('buildhost', 'user@buildhost', '/opt/conv', {'demo': '/opt/demo'})

        with contextlib.redirect_stderr(stderr_buf):
            # 1. Claude over SSH: start, poll, stdin-only code, once-only refusal, completion.
            tok_cl = self._start_job('claude', JOB_CL, prompt={'url': CANARY_URL}, target='user@buildhost')

            def code_run(argv, timeout, env=None, stdin=None):
                seen_argv.append(argv)
                seen_stdin.append(stdin)
                if len(seen_stdin) == 1:
                    return _cp(argv, 0, json.dumps({'ok': True, 'jobId': JOB_CL, 'accepted': True}))
                return _cp(argv, 4, json.dumps({'ok': False, 'error': 'code_already_used', 'message': 'already used'}))

            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', side_effect=code_run):
                r1 = _req('POST', '/api/accounts/login/code', {'jobId': JOB_CL, 'flowToken': tok_cl, 'code': CANARY_CODE}, headers=_hdrs(), jar=self.admin)
                r2 = _req('POST', '/api/accounts/login/code', {'jobId': JOB_CL, 'flowToken': tok_cl, 'code': CANARY_CODE}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r1.status, 200)
            self.assertEqual(r2.status, 409)
            self.assertEqual(_parse_json(r2)['error'], 'code_already_used')
            self.assertEqual(seen_stdin[0], CANARY_CODE + '\n')
            self.assertNotIn(CANARY_CODE, json.dumps(seen_argv))

            # Verify persisted flow file sits beside AUTH (outside web root), mode 0600, zero secrets.
            flow_path = accts._flow_store_path()
            self.assertEqual(os.path.dirname(os.path.realpath(flow_path)), os.path.dirname(os.path.realpath(ds.AUTH)))
            self.assertEqual(stat.S_IMODE(os.stat(flow_path).st_mode), 0o600)
            with open(flow_path, encoding='utf-8') as fh:
                flow_disk = fh.read()
            for secret in (CANARY_CODE, CANARY_URL, CANARY_DEV_CODE, CANARY_EMAIL, tok_cl):
                self.assertNotIn(secret, flow_disk)

            # Simulate real Board restart: clear BOTH in-memory flow cache AND ds.SESSIONS (E2).
            accts.reset_state()
            ds.SESSIONS.clear()
            # Wrong flowToken still rejected after restart.
            r_bad = _req('POST', '/api/accounts/login/poll', {'jobId': JOB_CL, 'flowToken': 'X' * 43}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_bad.status, 403)
            # Trusted-device admin with original flowToken recovers after SESSIONS was cleared.
            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', return_value=_cp([], 0, json.dumps({
                     'ok': True, 'job': {
                         'jobId': JOB_CL, 'cli': 'claude', 'intent': 'add', 'account': 'work',
                         'phase': 'succeeded', 'prompt': {'url': CANARY_URL}, 'error': None,
                         'errorDetail': CANARY_EMAIL,
                     },
                 }))):
                r_poll = _req('POST', '/api/accounts/login/poll', {'jobId': JOB_CL, 'flowToken': tok_cl}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_poll.status, 200, f'restart recovery failed: {r_poll.status} {r_poll.body!r}')
            job_done = _parse_json(r_poll)['job']
            self.assertEqual(job_done['phase'], 'succeeded')
            self.assertIsNone(job_done['prompt'])
            self.assertNotIn('errorDetail', job_done)

            # 2. Codex device flow + cancel + conflict_committing.
            tok_cx = self._start_job('codex', JOB_CX, prompt={'url': 'https://auth.openai.com/codex/device', 'code': CANARY_DEV_CODE})
            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', return_value=_cp([], 4, json.dumps({
                     'ok': False, 'error': 'conflict_committing',
                     'job': {'jobId': JOB_CX, 'cli': 'codex', 'intent': 'add', 'account': 'work', 'phase': 'committing', 'prompt': None},
                 }))):
                r_cc = _req('POST', '/api/accounts/login/cancel', {'jobId': JOB_CX, 'flowToken': tok_cx}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_cc.status, 409)
            self.assertEqual(_parse_json(r_cc)['error'], 'conflict_committing')

            # 3. Antigravity verification_required + SSH reply loss (255) + timeout.
            tok_ag = self._start_job('antigravity', JOB_AG, intent='reauth', prompt=None, target='user@buildhost')
            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', return_value=_cp([], 255, '', CANARY_EMAIL)):
                r_drop = _req('POST', '/api/accounts/login/poll', {'jobId': JOB_AG, 'flowToken': tok_ag}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_drop.status, 502)
            self.assertEqual(_parse_json(r_drop)['error'], 'host_unreachable')
            self.assertNotIn(CANARY_EMAIL, r_drop.body.decode())

            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', side_effect=subprocess.TimeoutExpired(['ssh'], 30)):
                r_to = _req('POST', '/api/accounts/login/poll', {'jobId': JOB_AG, 'flowToken': tok_ag}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_to.status, 504)
            self.assertEqual(_parse_json(r_to)['error'], 'host_timeout')

            # 4. host_too_old mapping when older host engine lacks login subcommand.
            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', return_value=_cp([], 2, '', 'usage: conveyor.sh login <cli>\n')):
                r_old = _req('POST', '/api/accounts/list', {}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_old.status, 501)
            self.assertEqual(_parse_json(r_old)['error'], 'host_too_old')

            # 5. Inventory preserves hasCredentials/configDir/home, drops mode/path/email, and strips activeJob prompt.
            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', side_effect=[
                     _cp([], 0, json.dumps({'ok': True, 'accounts': {
                         'claude': [{'name': 'default', 'isDefault': True, 'configDir': '~/.claude',
                                     'hasCredentials': True, 'email': CANARY_EMAIL, 'sig': 'abcd',
                                     'mode': 'default', 'path': '/bad', 'state': None}],
                         'codex': [{'name': 'cx', 'isDefault': False, 'home': '~/.codex-cx',
                                    'hasCredentials': False, 'sig': None, 'state': None}],
                         'antigravity': [], 'opencode': [],
                     }})),
                     _cp([], 0, json.dumps({'ok': True, 'job': {
                         'jobId': JOB_CX, 'cli': 'codex', 'intent': 'add', 'account': 'work',
                         'phase': 'waiting', 'prompt': {'url': 'https://auth.openai.com/codex/device', 'code': CANARY_DEV_CODE},
                     }})),
                 ]):
                r_list = _req('POST', '/api/accounts/list', {}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_list.status, 200)
            txt = r_list.body.decode()
            self.assertNotIn(CANARY_EMAIL, txt)
            self.assertNotIn(CANARY_DEV_CODE, txt)
            listed = _parse_json(r_list)
            self.assertIsNone(listed['activeJob']['prompt'])
            c0 = listed['accounts']['claude'][0]
            self.assertEqual(c0['configDir'], '~/.claude')
            self.assertIs(c0['hasCredentials'], True)
            self.assertNotIn('mode', c0)
            self.assertNotIn('path', c0)
            x0 = listed['accounts']['codex'][0]
            self.assertEqual(x0['home'], '~/.codex-cx')
            self.assertIs(x0['hasCredentials'], False)

            # 6. Remove returns 409 with affectedProjects / preserves credentials on success.
            with mock.patch.object(accts._control, 'conveyor_host', side_effect=host_info_ssh), \
                 mock.patch.object(accts._control, 'run_script', return_value=_cp([], 1, json.dumps({
                     'ok': False, 'error': 'account_in_use', 'affectedProjects': ['demo', '../bad'],
                 }))):
                r_rm = _req('POST', '/api/accounts/remove', {'cli': 'claude', 'account': 'work'}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r_rm.status, 409)
            self.assertEqual(_parse_json(r_rm)['affectedProjects'], ['demo'])

        # Canary check across rulings, stderr logs, and argv.
        rulings_text = json.dumps(_rulings())
        logs_text = stderr_buf.getvalue()
        for secret in (CANARY_CODE, CANARY_URL, CANARY_DEV_CODE, CANARY_EMAIL, tok_cl, tok_cx, tok_ag):
            self.assertNotIn(secret, rulings_text, f'canary leaked into rulings: {secret}')
            self.assertNotIn(secret, logs_text, f'canary leaked into logs: {secret}')

    def test_board_independently_validates_urls_and_maps_unknown_errors(self):
        # Bug caught: Board trusted tampered host prompt/verification URLs (localhost redirect, wrong callback,
        # disallowed challenge param, HTTP, userinfo/port/fragment) or forwarded raw CLI error text.
        bad_claude = [
            'http://claude.ai/oauth/authorize?s=1',
            'https://claude.ai:8443/oauth/authorize?s=1',
            'https://user@claude.ai/oauth/authorize?s=1',
            'https://claude.ai/oauth/authorize?s=1#frag',
            'https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%3A9999%2Fcb',
            'https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2Flocalhost%2Fcb',
            'https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2F%5B%3A%3Affff%3A127.0.0.1%5D%2Fcb',
            'https://evil.example/oauth/authorize?s=1',
        ]
        for url in bad_claude:
            self.assertIsNone(aval.validate_claude_auth_url(url), url)
        self.assertIsNotNone(aval.validate_claude_auth_url('https://claude.ai/oauth/authorize?s=shortOpaque99'))
        self.assertIsNotNone(aval.validate_claude_auth_url('https://claude.com/cai/oauth/authorize?code=true&scope=user'))

        self.assertIsNone(aval.validate_codex_device_url('https://auth.openai.com/codex/device?evil=1'))
        self.assertIsNotNone(aval.validate_codex_device_url('https://auth.openai.com/codex/device'))

        self.assertIsNone(aval.validate_agy_auth_url('https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=https%3A%2F%2Fevil.example%2Fcb'))
        self.assertIsNotNone(aval.validate_agy_auth_url('https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=https%3A%2F%2Fantigravity.google%2Foauth-callback'))

        good_ch = 'https://accounts.google.com/v3/signin/continue?sarp=1&scc=1&continue=https%3A%2F%2Fantigravity.google%2F'
        bad_ch = 'https://accounts.google.com/v3/signin/continue?evil=1'
        self.assertIsNotNone(aval.validate_agy_challenge_url(good_ch))
        self.assertIsNone(aval.validate_agy_challenge_url(bad_ch))

        # Handler strips invalid URL and returns invalid_prompt_url.
        tok = self._start_job('claude', JOB_CL, prompt=None)
        with mock.patch.object(accts._control, 'conveyor_host', return_value=('box', None, '/opt/conv', {'demo': '/opt/demo'})), \
             mock.patch.object(accts._control, 'board_main', return_value='/opt/conv'), \
             mock.patch.object(accts._control, 'run_script', return_value=_cp([], 0, json.dumps({
                 'ok': True, 'job': {
                     'jobId': JOB_CL, 'cli': 'claude', 'intent': 'add', 'account': 'work',
                     'phase': 'waiting', 'prompt': {'url': bad_claude[4]}, 'error': 'raw_secret_err ' + CANARY_EMAIL,
                 },
             }))):
            r = _req('POST', '/api/accounts/login/poll', {'jobId': JOB_CL, 'flowToken': tok}, headers=_hdrs(), jar=self.admin)
        self.assertEqual(r.status, 502)
        obj = _parse_json(r)
        self.assertEqual(obj['error'], 'invalid_prompt_url')
        self.assertIsNone(obj['job']['prompt'])
        self.assertNotIn(CANARY_EMAIL, r.body.decode())
        # E10: Board validator shares canonical constants/validators from pylib while staying strict.
        with ah.conveyor_pylib(os.path.join(dh.ROOT, 'conveyor')):
            from pylib import login_common as lc
            from pylib.control import routes as croutes
            for name in ('SUPPORTED_CLIS', 'MULTI_ACCOUNT_CLIS', 'INTENTS', 'ACTIVE_PHASES', 'TERMINAL_PHASES',
                         'JOB_ID_RE', 'MAX_URL_LENGTH', 'MAX_CODE_BYTES', 'AGY_CALLBACK', 'AGY_CHALLENGE_PARAMS', 'AGY_CONTINUE_HOSTS'):
                self.assertIs(getattr(aval, name), getattr(lc, name), name)
            self.assertIs(aval.CODEX_RESERVED, croutes.CODEX_RESERVED)
            self.assertIs(aval.POLICY_KEYS, croutes.POLICY_KEYS)
        self.assertIsNone(aval.validate_claude_auth_url('https://claude.ai/oauth/authorize?s=abc.'))
        self.assertFalse(aval.is_valid_code('abc\n'))

    def test_list_surfaces_structured_status_errors_without_leaking(self):
        # Bug caught: _acct_list() silently dropped structured login status errors (returning activeJob:null without statusError) (E12).
        inv = {'ok': True, 'accounts': {'claude': [], 'codex': [], 'antigravity': [], 'opencode': []}}
        cases = [
            ({'ok': False, 'error': 'invalid_input', 'message': CANARY_EMAIL}, 'invalid_input'),
            ({'ok': True, 'job': {'bad': 1}}, 'host_error'),
        ]
        for st_reply, want in cases:
            err_log = io.StringIO()
            with mock.patch.object(accts._control, 'conveyor_host', return_value=('box', None, '/opt/conv', {'demo': '/opt/demo'})), \
                 mock.patch.object(accts._control, 'board_main', return_value='/opt/conv'), \
                 mock.patch.object(accts._control, 'run_script', side_effect=[_cp([], 0, json.dumps(inv)), _cp([], 0, json.dumps(st_reply))]), \
                 contextlib.redirect_stderr(err_log):
                r = _req('POST', '/api/accounts/list', {}, headers=_hdrs(), jar=self.admin)
            self.assertEqual(r.status, 200)
            obj = _parse_json(r)
            self.assertIsNone(obj['activeJob'])
            self.assertEqual(obj.get('statusError'), want)
            self.assertIn(want, err_log.getvalue())
            self.assertNotIn(CANARY_EMAIL, r.body.decode() + err_log.getvalue())

    def test_real_board_to_host_handoff_local_and_ssh(self):
        # Bug caught: mocked run_script hid real Board-to-host conveyor.sh login|account handoff bugs across
        # local and mocked SSH transport, FIFO code delivery, inventory keys (E7), and remove (E6).
        with tempfile.TemporaryDirectory() as tmp:
            home = os.path.join(tmp, 'home')
            xdg = os.path.join(tmp, 'xdg')
            bin_dir = os.path.join(tmp, 'bin')
            os.makedirs(home)
            os.makedirs(os.path.join(xdg, 'conveyor'))
            os.makedirs(bin_dir)
            ah.install_handoff_stubs(bin_dir)

            env_patch = {
                'HOME': home, 'XDG_CONFIG_HOME': xdg,
                'PATH': bin_dir + os.pathsep + os.environ.get('PATH', ''),
            }

            def poll_until(job_id, tok, want_phase):
                end = time.monotonic() + 10.0
                last = None
                while time.monotonic() < end:
                    r = _req('POST', '/api/accounts/login/poll', {'jobId': job_id, 'flowToken': tok},
                             headers=_hdrs(), jar=self.admin)
                    last = _parse_json(r)
                    if r.status == 200 and last.get('job', {}).get('phase') == want_phase:
                        return last['job']
                    time.sleep(0.05)
                self.fail(f'job {job_id} did not reach {want_phase}: {last}')

            with mock.patch.dict(os.environ, env_patch), \
                 mock.patch.object(accts._control, 'conveyor_host', return_value=('box', None, dh.ROOT, {})), \
                 mock.patch.object(accts._control, 'board_main', return_value=tmp):
                # Local Claude: real start -> waiting -> stdin code -> succeeded -> list -> remove.
                r = _req('POST', '/api/accounts/login/start', {'cli': 'claude', 'intent': 'add', 'account': 'work'},
                         headers=_hdrs(), jar=self.admin)
                self.assertEqual(r.status, 200, r.body)
                st_cl = _parse_json(r)
                jid, tok = st_cl['job']['jobId'], st_cl['flowToken']
                job = poll_until(jid, tok, 'waiting')
                self.assertEqual(job['prompt']['url'], 'https://claude.ai/oauth/authorize?s=handoffOk1')
                r_code = _req('POST', '/api/accounts/login/code', {'jobId': jid, 'flowToken': tok, 'code': 'handoff-code'},
                              headers=_hdrs(), jar=self.admin)
                self.assertEqual(r_code.status, 200, r_code.body)
                done = poll_until(jid, tok, 'succeeded')
                self.assertIsNone(done['prompt'])
                r_list = _req('POST', '/api/accounts/list', {}, headers=_hdrs(), jar=self.admin)
                self.assertEqual(r_list.status, 200, r_list.body)
                self.assertNotIn('handoff-secret@example.com', r_list.body.decode())
                work_ent = next(e for e in _parse_json(r_list)['accounts']['claude'] if e['name'] == 'work')
                self.assertEqual(work_ent['configDir'], '~/.claude-work')
                self.assertIs(work_ent['hasCredentials'], True)
                r_rm = _req('POST', '/api/accounts/remove', {'cli': 'claude', 'account': 'work'},
                            headers=_hdrs(), jar=self.admin)
                self.assertEqual(r_rm.status, 200, r_rm.body)
                self.assertTrue(os.path.isdir(os.path.join(home, '.claude-work')))

            with mock.patch.dict(os.environ, env_patch), \
                 mock.patch.object(accts._control, 'conveyor_host', return_value=('box', 'user@mockhost', dh.ROOT, {})):
                # Mocked SSH Codex: start -> waiting -> cancel.
                r = _req('POST', '/api/accounts/login/start', {'cli': 'codex', 'intent': 'add', 'account': 'cxwork'},
                         headers=_hdrs(), jar=self.admin)
                self.assertEqual(r.status, 200, r.body)
                sc = _parse_json(r)
                jcx, tcx = sc['job']['jobId'], sc['flowToken']
                job_cx = poll_until(jcx, tcx, 'waiting')
                self.assertEqual(job_cx['prompt']['code'], 'HNDX-4455')
                r_can = _req('POST', '/api/accounts/login/cancel', {'jobId': jcx, 'flowToken': tcx},
                             headers=_hdrs(), jar=self.admin)
                self.assertEqual(r_can.status, 200, r_can.body)
                self.assertEqual(_parse_json(r_can)['job']['phase'], 'cancelled')

                # Mocked SSH Antigravity: VALIDATION_REQUIRED -> verification_required.
                r = _req('POST', '/api/accounts/login/start', {'cli': 'antigravity', 'intent': 'reauth'},
                         headers=_hdrs(), jar=self.admin)
                self.assertEqual(r.status, 200, r.body)
                sa = _parse_json(r)
                job_ag = poll_until(sa['job']['jobId'], sa['flowToken'], 'failed')
                self.assertEqual(job_ag['error'], 'verification_required')
                self.assertTrue((job_ag.get('verificationUrl') or '').startswith('https://accounts.google.com/v3/signin/continue?'))

                # Mocked SSH OpenCode: start -> waiting (pty) -> cancel.
                r = _req('POST', '/api/accounts/login/start', {'cli': 'opencode', 'intent': 'reauth'},
                         headers=_hdrs(), jar=self.admin)
                self.assertEqual(r.status, 200, r.body)
                so = _parse_json(r)
                joc, toc = so['job']['jobId'], so['flowToken']
                job_oc = poll_until(joc, toc, 'waiting')
                self.assertEqual(job_oc['prompt'], {'mode': 'pty'})
                r_can = _req('POST', '/api/accounts/login/cancel', {'jobId': joc, 'flowToken': toc},
                             headers=_hdrs(), jar=self.admin)
                self.assertEqual(r_can.status, 200, r_can.body)


class TestOpenCodeTicketAndWs(AccountsBase):
    def setUp(self):
        super().setUp()
        self._orig_pol = tp.TERM_POLICY
        fd, self._pol_path = tempfile.mkstemp()
        os.close(fd)
        tp.TERM_POLICY = self._pol_path
        with open(tp.TERM_POLICY, 'w', encoding='utf-8') as f:
            json.dump({'mode': 'off'}, f)
        tp.TERM_POLICY_CACHE[:] = [None, None]
        self._orig_timeout = aws.ACCT_WS_TIMEOUT

    def tearDown(self):
        aws.ACCT_WS_TIMEOUT = self._orig_timeout
        tp.TERM_POLICY = self._orig_pol
        tp.TERM_POLICY_CACHE[:] = [None, None]
        if os.path.exists(self._pol_path):
            os.remove(self._pol_path)
        super().tearDown()

    def _enable_local_term(self):
        if os.path.exists(tp.TERM_POLICY):
            os.remove(tp.TERM_POLICY)
        tp.TERM_POLICY_CACHE[:] = [None, None]
        def set_local(store):
            store[ds.NO_LOGIN_HERE] = True
        ds.change_store(set_local)

    def test_ticket_requires_terminal_grant_and_is_single_use(self):
        # Bug caught: OpenCode ticket bypassed terminal grant policy or could be reused twice.
        tok = self._start_job('opencode', JOB_OC, intent='reauth', prompt={'mode': 'pty'})
        r_off = _req('POST', '/api/accounts/login/ticket', {'jobId': JOB_OC, 'flowToken': tok}, headers=_hdrs(), jar=self.admin)
        self.assertEqual(r_off.status, 403)
        self.assertEqual(r_off.headers.get('Cache-Control'), 'no-store')

        # Non-OpenCode job rejected.
        tok_cl = self._start_job('claude', JOB_CL, prompt={'url': CANARY_URL})
        r_cl = _req('POST', '/api/accounts/login/ticket', {'jobId': JOB_CL, 'flowToken': tok_cl}, headers=_hdrs(), jar=self.admin)
        self.assertEqual(r_cl.status, 400)
        self.assertEqual(r_cl.headers.get('Cache-Control'), 'no-store')

        # Enable local terminal policy and issue ticket.
        self._enable_local_term()
        local_hdrs = _hdrs(origin=dh.U, host=dh.H)
        tok2 = self._start_job('opencode', JOB_OC, intent='reauth', prompt={'mode': 'pty'}, local_mode=True)
        r_ok = _req('POST', '/api/accounts/login/ticket', {'jobId': JOB_OC, 'flowToken': tok2},
                    headers=local_hdrs)
        self.assertEqual(r_ok.status, 200)
        self.assertEqual(r_ok.headers.get('Cache-Control'), 'no-store')
        obj = _parse_json(r_ok)
        self.assertFalse(obj['autoLinks'])
        self.assertFalse(obj['osc52'])
        self.assertEqual(obj['scrollback'], 0)
        ticket = obj['ticket']
        # Single-use reserve + consume rejects a second use.
        _, gkey, _ = aws._require_grant('', peer_ip='127.0.0.1', host=dh.H,
                                        server_port=dh.PORT, origin=dh.U)
        rec, hold = aws.reserve_ticket(ticket, grant_key=gkey, session_key='local', user=ds.LOCAL,
                                       job_id=JOB_OC, origin=dh.U, peer_ip='127.0.0.1')
        self.assertIsNotNone(rec)
        self.assertIsNotNone(aws.consume_ticket(ticket, hold, grant_key=gkey, session_key='local', user=ds.LOCAL,
                                                job_id=JOB_OC, origin=dh.U, peer_ip='127.0.0.1'))
        self.assertIsNone(aws.reserve_ticket(ticket, grant_key=gkey, session_key='local', user=ds.LOCAL,
                                             job_id=JOB_OC, origin=dh.U, peer_ip='127.0.0.1'))

    def test_osc52_stripper_handles_chunk_boundaries_and_bel_st(self):
        # Bug caught: split OSC52 clipboard escape sequences leaked across PTY chunk boundaries.
        s = aval.Osc52Stripper()
        out = b''
        for part in (b'before\x1b]', b'52;c;c2Vj', b'cmV0\x07mid', b'\x1b]52;p;abc', b'\x1b\\after'):
            out += s.feed(part)
        out += s.flush()
        self.assertEqual(out, b'beforemidafter')

    def test_ws_pty_strips_osc52_uses_fixed_command_and_cleans_up_pgid_on_close_and_timeout(self):
        # Bug caught: OpenCode WS PTY spawned tmux, leaked OSC52, retained scrollback, or left a live child
        # process in the PTY process group on WS close or timeout.
        try:
            wsproto_mod = importlib.import_module('wsproto')
            ws_events = importlib.import_module('wsproto.events')
        except ImportError:
            self.skipTest('wsproto not installed in this Python')

        self.assertIsNone(aws.parse_ws_query(f'job={JOB_OC}&tmux=1'))
        self.assertIsNotNone(aws.parse_ws_query(f'job={JOB_OC}&cols=80&rows=24'))

        with tempfile.TemporaryDirectory() as tmp:
            conv_dir = os.path.join(tmp, 'conveyor')
            pid_file = os.path.join(tmp, 'child.pid')
            argv_file = os.path.join(tmp, 'argv.json')
            ah.write_fake_pty_conveyor(conv_dir)

            # Auth, origin, query, and ticket gates on GET /ws/accounts/login through Handler.
            r_unauth = _req('GET', f'/ws/accounts/login?job={JOB_OC}', headers=_hdrs())
            self.assertEqual(r_unauth.status, 401)
            self.assertEqual(r_unauth.headers.get('Cache-Control'), 'no-store')
            r_member = _req('GET', f'/ws/accounts/login?job={JOB_OC}', headers=_hdrs(), jar=self.member)
            self.assertEqual(r_member.status, 403)
            self.assertEqual(r_member.headers.get('Cache-Control'), 'no-store')
            r_origin = _req('GET', f'/ws/accounts/login?job={JOB_OC}',
                            headers=_hdrs(origin='https://evil.example'), jar=self.admin)
            self.assertEqual(r_origin.status, 403)
            self.assertEqual(r_origin.headers.get('Cache-Control'), 'no-store')

            self._enable_local_term()
            local_hdrs = _hdrs(origin=dh.U, host=dh.H)
            ws_headers = local_hdrs + [
                ('Upgrade', 'websocket'), ('Connection', 'Upgrade'),
                ('Sec-WebSocket-Version', '13'),
                ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
                ('Sec-WebSocket-Protocol', 'conveyor-term-v1, conveyor-ticket-bad'),
            ]
            r_badq = _req('GET', f'/ws/accounts/login?job={JOB_OC}&tmux=1', headers=ws_headers)
            self.assertEqual(r_badq.status, 400)
            self.assertEqual(r_badq.headers.get('Cache-Control'), 'no-store')
            r_badt = _req('GET', f'/ws/accounts/login?job={JOB_OC}', headers=ws_headers)
            self.assertEqual(r_badt.status, 403)
            self.assertEqual(r_badt.headers.get('Cache-Control'), 'no-store')

            # Real Handler GET /ws/accounts/login -> accounts_ws() -> serve_opencode_ws() over socketpair.
            # Covers E5 (production command construction, single-use ticket, OSC52, pgid cleanup) and E9 (grant revocation).
            for case in ('close', 'cancel', 'timeout', 'revoke'):
                with self.subTest(case=case):
                    if os.path.exists(pid_file):
                        os.remove(pid_file)
                    if os.path.exists(argv_file):
                        os.remove(argv_file)
                    # Ensure local term policy is enabled for each iteration (revoke disables it).
                    if os.path.exists(tp.TERM_POLICY):
                        os.remove(tp.TERM_POLICY)
                    tp.TERM_POLICY_CACHE[:] = [None, None]
                    tok_oc = self._start_job('opencode', JOB_OC, intent='reauth', prompt={'mode': 'pty'}, local_mode=True)
                    r_tk = _req('POST', '/api/accounts/login/ticket', {'jobId': JOB_OC, 'flowToken': tok_oc},
                                headers=local_hdrs)
                    self.assertEqual(r_tk.status, 200, r_tk.body)
                    ticket = _parse_json(r_tk)['ticket']

                    srv_sock, cli_sock = socket.socketpair()
                    cli_sock.settimeout(5.0)
                    cli_ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.CLIENT)
                    req_bytes = cli_ws.send(ws_events.Request(
                        host=dh.H, target=f'/ws/accounts/login?job={JOB_OC}&cols=80&rows=24',
                        subprotocols=['conveyor-term-v1', f'conveyor-ticket-{ticket}'],
                        extra_headers=[(b'Origin', dh.U.encode())],
                    ))
                    cli_sock.sendall(req_bytes)

                    h = ds.Handler.__new__(ds.Handler)
                    h.server, h.client_address, h.directory = dh.SERVER, ('127.0.0.1', 50000), OUT
                    h.request = h.connection = srv_sock
                    h.rfile = srv_sock.makefile('rb')
                    h.wfile = srv_sock.makefile('wb', buffering=0)
                    h.close_connection = True

                    env_patch = {'PIDF': pid_file, 'ARGVF': argv_file}
                    orig_to, orig_rc = aws.ACCT_WS_TIMEOUT, aws.ACCT_WS_RECHECK_INTERVAL

                    def run_ws(handler=h, c_name=case, env_p=env_patch, o_to=orig_to, o_rc=orig_rc, ss=srv_sock):
                        try:
                            with mock.patch.dict(os.environ, env_p), \
                                 mock.patch.object(aws._control, 'conveyor_host', return_value=('box', None, tmp, {})), \
                                 mock.patch.object(aws._control, 'board_main', return_value=tmp), \
                                 mock.patch.object(aws._control, 'run_script', return_value=_cp([], 0, '{"ok":true,"job":null}')):
                                if c_name == 'timeout':
                                    aws.ACCT_WS_TIMEOUT = 0.35
                                if c_name == 'revoke':
                                    aws.ACCT_WS_RECHECK_INTERVAL = 0.05
                                handler.handle_one_request()
                        finally:
                            aws.ACCT_WS_TIMEOUT, aws.ACCT_WS_RECHECK_INTERVAL = o_to, o_rc
                            with contextlib.suppress(OSError):
                                handler.rfile.close()
                            with contextlib.suppress(OSError):
                                handler.wfile.close()
                            with contextlib.suppress(OSError):
                                ss.close()

                    t = threading.Thread(target=run_ws)
                    t.start()
                    got_text = []
                    got_bytes = bytearray()
                    got_close = []
                    end = time.monotonic() + 3.0
                    while time.monotonic() < end and b'B\n' not in got_bytes:
                        data = cli_sock.recv(4096)
                        if not data:
                            break
                        cli_ws.receive_data(data)
                        for ev in cli_ws.events():
                            if isinstance(ev, ws_events.TextMessage):
                                got_text.append(ev.data)
                            elif isinstance(ev, ws_events.BytesMessage):
                                got_bytes.extend(ev.data)
                            elif isinstance(ev, ws_events.CloseConnection):
                                got_close.append(ev)
                    if case == 'close':
                        cli_sock.sendall(cli_ws.send(ws_events.CloseConnection(code=1000)))
                    elif case == 'cancel':
                        cli_sock.sendall(cli_ws.send(ws_events.TextMessage(data='{"type":"close"}')))
                    elif case == 'revoke':
                        # Turn off terminal policy mid-session; active WS must close with 1008 and kill pgid.
                        with open(tp.TERM_POLICY, 'w', encoding='utf-8') as f:
                            json.dump({'mode': 'off'}, f)
                        tp.TERM_POLICY_CACHE[:] = [None, None]
                        end2 = time.monotonic() + 3.0
                        while time.monotonic() < end2 and not got_close:
                            try:
                                data = cli_sock.recv(4096)
                            except (OSError, TimeoutError):
                                break
                            if not data:
                                break
                            cli_ws.receive_data(data)
                            for ev in cli_ws.events():
                                if isinstance(ev, ws_events.CloseConnection):
                                    got_close.append(ev)
                    t.join(timeout=5.0)
                    cli_sock.close()

                    self.assertFalse(t.is_alive())
                    self.assertIn('"autoLinks":false', got_text[0])
                    self.assertIn('"osc52":false', got_text[0])
                    self.assertIn('"scrollback":0', got_text[0])
                    self.assertEqual(bytes(got_bytes), b'AB\n')
                    with open(pid_file, encoding='utf-8') as fh:
                        pgid_s, cpid_s = fh.read().split(':')
                    self.assertFalse(_pid_alive(int(cpid_s)), f'child pid survived {case}')
                    self.assertFalse(_pgid_alive(int(pgid_s)), f'child pgid survived {case}')
                    with open(argv_file, encoding='utf-8') as fh:
                        argv_seen = json.loads(fh.read())
                    self.assertEqual(argv_seen[:2], ['login', 'pty'])
                    self.assertIn(JOB_OC, argv_seen)
                    self.assertNotIn('tmux', ' '.join(argv_seen))
                    if case == 'revoke':
                        self.assertTrue(got_close and got_close[0].code == 1008, f'expected 1008 close on revoke: {got_close}')
                    # Ticket must be consumed and rejected on replay.
                    replay_hdrs = local_hdrs + [
                        ('Upgrade', 'websocket'), ('Connection', 'Upgrade'),
                        ('Sec-WebSocket-Version', '13'),
                        ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
                        ('Sec-WebSocket-Protocol', f'conveyor-term-v1, conveyor-ticket-{ticket}'),
                    ]
                    if case != 'revoke':
                        r_replay = _req('GET', f'/ws/accounts/login?job={JOB_OC}', headers=replay_hdrs)
                        self.assertEqual(r_replay.status, 403, f'ticket replay allowed: {r_replay.status}')

    def test_ws_pump_handles_nonblocking_want_write_and_partial_send(self):
        # Bug caught: _send_ws() used blocking sock.sendall() and aborted on SSLWantWriteError/BlockingIOError (E8).
        try:
            wsproto_mod = importlib.import_module('wsproto')
            ws_events = importlib.import_module('wsproto.events')
        except ImportError:
            self.skipTest('wsproto not installed in this Python')

        class FlakySendSock:
            def __init__(self, real):
                self._real = real
                self.calls = 0

            def fileno(self):
                return self._real.fileno()

            def recv(self, n):
                return self._real.recv(n)

            def send(self, data):
                self.calls += 1
                if self.calls == 1:
                    raise ssl.SSLWantWriteError('retry write')
                if self.calls == 2:
                    raise BlockingIOError('would block')
                if self.calls == 3:
                    return self._real.send(data[:3])
                return self._real.send(data)

        srv_sock, cli_sock = socket.socketpair()
        srv_sock.setblocking(False)
        cli_sock.settimeout(5.0)
        flaky = FlakySendSock(srv_sock)
        proc = subprocess.Popen(
            [sys.executable, '-c', 'import sys; sys.stdout.write("OK\\n"); sys.stdout.flush()'],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            start_new_session=True,
        )
        aws_ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.SERVER)
        cli_ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.CLIENT)
        aws_ws.receive_data(cli_ws.send(ws_events.Request(host='127.0.0.1', target='/ws/accounts/login', subprotocols=['conveyor-term-v1'])))
        _ = list(aws_ws.events())
        cli_ws.receive_data(aws_ws.send(ws_events.AcceptConnection(subprotocol='conveyor-term-v1')))
        _ = list(cli_ws.events())

        out = {}
        def run():
            try:
                out['reason'] = aws._pump_pty(
                    flaky, proc, aws_ws, ws_events, importlib.import_module('wsproto.utilities'),
                    b'', timeout_sec=5.0,
                )
            finally:
                aws._kill_proc_group(proc, grace=1.0)
                aws._close_proc_pipes(proc)

        t = threading.Thread(target=run)
        t.start()
        got_bytes = bytearray()
        end = time.monotonic() + 3.0
        while time.monotonic() < end and b'OK\n' not in got_bytes:
            data = cli_sock.recv(4096)
            if not data:
                break
            cli_ws.receive_data(data)
            for ev in cli_ws.events():
                if isinstance(ev, ws_events.BytesMessage):
                    got_bytes.extend(ev.data)
        t.join(timeout=5.0)
        srv_sock.close()
        cli_sock.close()
        self.assertEqual(bytes(got_bytes), b'OK\n')
        self.assertNotEqual(out.get('reason'), 'send-failed')
        self.assertGreaterEqual(flaky.calls, 4)

    def test_opencode_poll_silence_expiry_kills_pgid(self):
        # Bug caught: browser loss (OpenCode poll silence) left login_pty running with a live child process group.
        conv_dir = os.path.join(dh.ROOT, 'conveyor')
        with ah.conveyor_pylib(conv_dir):
            from pylib import login_common as lc
            from pylib import login_pty as lp
            with tempfile.TemporaryDirectory() as tmp:
                bin_dir = os.path.join(tmp, 'bin')
                xdg = os.path.join(tmp, 'xdg')
                os.makedirs(bin_dir)
                pid_file = os.path.join(tmp, 'oc.pid')
                # stub: records OpenCode PTY pgid/child pid and sleeps until terminated on poll silence.
                fake_oc = os.path.join(bin_dir, 'opencode')
                with open(fake_oc, 'w', encoding='utf-8') as f:
                    f.write(
                        '#!/usr/bin/env python3\n'
                        'import os, signal, subprocess, sys, time\n'
                        f'p = subprocess.Popen(["sleep", "30"])\n'
                        f'open({pid_file!r}, "w").write(f"{{os.getpgrp()}}:{{p.pid}}")\n'
                        'signal.signal(signal.SIGTERM, lambda *_: (p.terminate(), sys.exit(143)))\n'
                        'time.sleep(30)\n'
                    )
                os.chmod(fake_oc, 0o755)
                paths = lc.host_paths({'HOME': tmp, 'XDG_CONFIG_HOME': xdg, 'XDG_DATA_HOME': os.path.join(tmp, 'data')})
                lc.save_login_state(paths, {
                    'jobId': JOB_OC, 'cli': 'opencode', 'intent': 'reauth', 'account': None,
                    'phase': 'waiting', 'prompt': {'mode': 'pty'}, 'error': None,
                    'expiresAtEpoch': time.time() + 60, 'pollSilenceSeconds': 0.2,
                    'lastPollEpoch': time.time() - 5.0, 'startedAt': '2026-12-30T00:00:00Z',
                })
                rfd, wfd = os.pipe()
                try:
                    with os.fdopen(rfd, 'rb', buffering=0) as fake_stdin, \
                         mock.patch.object(sys, 'stdin', fake_stdin), \
                         mock.patch.dict(os.environ, {'PATH': bin_dir + os.pathsep + os.environ.get('PATH', '')}):
                        rc = lp.run_pty(paths, JOB_OC, 80, 24)
                finally:
                    os.close(wfd)
                self.assertNotEqual(rc, 0)
                st = lc.read_private_json(paths.login_state, label='login state')
                self.assertEqual(st['phase'], 'expired')
                self.assertEqual(st['error'], 'login_expired')
                self.assertIsNone(st['prompt'])
                if os.path.exists(pid_file):
                    with open(pid_file, encoding='utf-8') as fh:
                        pgid_s, cpid_s = fh.read().split(':')
                    self.assertFalse(_pid_alive(int(cpid_s)))
                    self.assertFalse(_pgid_alive(int(pgid_s)))


if __name__ == '__main__':
    unittest.main()
