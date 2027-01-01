# SPDX-License-Identifier: Apache-2.0
"""Lazy wsproto loading (503 only on WS upgrades) and local tmux session management
(POST /api/terms, GET /api/terms, POST /api/terms/kill) via term_tmux()
tested through dashboard_server.py's Handler in-process."""
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, PORT, PW, H, U, ds
from term_tmux_helpers import REAL_TMUX, TmuxTestCase

REQ_FILE = os.path.join(dh.SCRIPTS, 'requirements.txt')
TERM_SVC = os.path.join(dh.SCRIPTS, 'dashboard_term_service.sh')


def audit_rows():
    return [json.loads(line) for line in dh.lines(AU) if line.strip()]


def unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


class TerminalWsprotoAndSessions(TmuxTestCase):
    def setUp(self):
        dh.fresh()

    def test_order_keeps_restarted_agents_and_drops_ended_shell_on_save(self):
        _, jar = dh.login()
        path = '/api/terms/order'
        local = [{'id': 'sh', 'repo': 'api', 'kind': 'shell-local'}, {'id': 'fm', 'repo': 'api', 'kind': 'foreman'}]
        remote = [{'id': 'host-r', 'repo': 'web', 'kind': 'lane-research'},
                  {'id': 'host-s', 'repo': 'web', 'kind': 'shell-host'}]
        with mock.patch.object(ds, 'term_list_sessions', return_value=local), \
                mock.patch.object(ds._term_host, 'term_host_status_sessions', return_value=(remote, None)):
            def ids():
                return [row['id'] for row in dh.get('/api/terms', jar).json()['sessions']]

            order = ['host-s', 'host-r', 'fm', 'sh']
            self.assertEqual(dh.post(path, {'order': order}, jar).status, 200)
            self.assertEqual(ids(), order)
            remote[0]['id'] = 'host-new'
            local[1]['id'] = 'new'
            local.insert(0, {'id': 'extra', 'repo': 'api', 'kind': 'shell-local'})
            local.insert(0, {'id': 'other', 'repo': 'docs', 'kind': 'shell-local'})
            self.assertEqual(ids(), ['host-s', 'host-new', 'new', 'sh', 'extra', 'other'])
            ended = remote.pop()
            self.assertEqual(dh.post(path, {'order': order}, jar).status, 409)
            self.assertEqual(dh.post(path, {'order': ids()}, jar).status, 200)
            remote.insert(0, ended)
            self.assertEqual(ids()[:2], ['host-new', 'host-s'])

    def test_wsproto_pinned_and_server_starts_without_wsproto_503_only_on_ws(self):
        # Bug: eager wsproto import crashing Board startup on older venvs, breaking ordinary routes without wsproto,
        # or failing to return 503 on terminal WebSocket upgrades.
        # Text check: tests run offline and cannot run pip install --require-hashes against PyPI.
        req_text = dh.read(REQ_FILE)
        for pkg in ('wsproto', 'h11'):
            line = next((ln for ln in req_text.splitlines() if ln.startswith(f'{pkg}==')), '')
            self.assertTrue(line, f'{pkg} must be pinned in requirements.txt')
            hashes = re.findall(r'--hash=sha256:[0-9a-f]{64}', line)
            self.assertGreaterEqual(len(hashes), 2, f'{pkg} must include full PyPI sha256 hashes: {line!r}')

        # Fresh Python process with wsproto and h11 blocked must still load dashboard_server.py cleanly.
        probe = (
            'import importlib.abc, importlib.util, os, sys\n'
            'class BlockWs(importlib.abc.MetaPathFinder):\n'
            '    def find_spec(self, name, path, target=None):\n'
            '        if name == "wsproto" or name.startswith("wsproto.") or name == "h11" or name.startswith("h11."):\n'
            '            raise ModuleNotFoundError(f"blocked {name}")\n'
            '        return None\n'
            'sys.meta_path.insert(0, BlockWs())\n'
            'spec = importlib.util.spec_from_file_location("dashboard_server_probe", sys.argv[1])\n'
            'mod = importlib.util.module_from_spec(spec)\n'
            'spec.loader.exec_module(mod)\n'
            'assert mod.term_wsproto() is None, "expected None when wsproto is blocked"\n'
            'print("OK")\n'
        )
        run = subprocess.run([sys.executable, '-c', probe, os.path.join(dh.SCRIPTS, 'dashboard_server.py')],
                             capture_output=True, text=True, timeout=30, check=False)
        self.assertEqual((run.returncode, run.stdout.strip()), (0, 'OK'), f'server load failed without wsproto: {run.stderr!r}')

        # In-process routes with wsproto unimportable: ordinary Board routes succeed, only /ws/term/* returns 503.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        with mock.patch.dict(sys.modules, {'wsproto': None, 'h11': None}):
            self.assertIsNone(ds.term_wsproto())
            self.assertEqual(dh.get('/', jar).status, 200)
            self.assertEqual(dh.get('/me', jar).status, 200)
            self.assertEqual(dh.get('/api/terms', jar).status, 200)
            self.assertEqual(unlock_local(jar).status, 200)
            self.assertEqual(dh.get('/api/terms', jar).status, 200)
            # /ws/term/<id> enforces auth (401) and origin (403) before returning 503 for missing wsproto.
            self.assertEqual(dh.get('/ws/term/ct-1').status, 401)
            self.assertEqual(dh.get('/ws/term/ct-1', jar).status, 403)
            r_ws = dh.get('/ws/term/ct-1', jar, headers=[('Origin', U), ('Upgrade', 'websocket'), ('Connection', 'Upgrade')])
            self.assertEqual(r_ws.status, 503)
            self.assertEqual(r_ws.headers.get('Cache-Control'), 'no-store')
            self.assertIn('/conveyor-belt:setup', r_ws.text)

        # When wsproto and h11 are importable, term_wsproto() succeeds and /ws/term/<id> no longer returns 503
        # (it reaches upgrade validation and returns 400 when RFC 6455 upgrade headers are missing).
        fake_ws = types.ModuleType('wsproto')
        fake_h11 = types.ModuleType('h11')
        with mock.patch.dict(sys.modules, {'wsproto': fake_ws, 'h11': fake_h11}):
            self.assertIs(ds.term_wsproto(), fake_ws)
            r_ws_ok = dh.get('/ws/term/ct-1', jar, headers=[('Origin', U), ('Upgrade', 'websocket'), ('Connection', 'Upgrade')])
            self.assertEqual(r_ws_ok.status, 400)

        # Verify RESTART_FILES tracks the split grants and WebSocket parts alongside dashboard_server_term.py.
        svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'sourcing dashboard_service.sh failed: {res.stderr!r}')
        tracked = set(res.stdout.splitlines())
        self.assertIn('.claude/scripts/dashboard_server_term_grants.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_ws_proto.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_ws.py', tracked)

    def _setup_default_host(self):
        """Write a default single-machine host.json ({host, main}) resolving to record 'project'."""
        local_repo = os.path.join(dh.M, 'project-repo')
        os.makedirs(local_repo, exist_ok=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({'host': short_host, 'main': local_repo}))
        return local_repo

    def test_create_list_and_kill_local_shell_sessions_via_term_tmux(self):
        # Bug: POST /api/terms failing to create shell-local sessions via tmux -N, dropping earlier sessions,
        # ignoring unlock grants, or POST /api/terms/kill failing to end sessions and revoke tickets.
        _, sock, log, _ = self._start_tmux_fixture()
        local_repo = self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()

        # Auth and own_page guards on create and kill; local mode needs no separate pp_term unlock.
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, None).status, 401)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': 'ct-1'}, None).status, 401)
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar, ctype='text/plain').status, 403)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': 'ct-1'}, jar, origin=None).status, 403)

        # Read initial empty sessions and targets directly via Board session, then create first shell-local session.
        r_init = dh.get('/api/terms', jar)
        self.assertEqual((r_init.status, r_init.json()['sessions']), (200, []))
        self.assertEqual(r_init.json()['targets'], [{'kind': 'shell-local', 'repo': 'project', 'label': 'project shell'}])

        r1 = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual((r1.status, r1.headers.get('Cache-Control')), (201, 'no-store'))
        s1 = r1.json()
        self.assertRegex(s1['id'], r'^ct-[0-9a-f]{12}$')
        self.assertEqual((s1['kind'], s1['repo'], s1['label'], s1['owner'], s1['attached'], s1['attachedCount']),
                         ('shell-local', 'project', 'project shell', 'max', 0, 0))

        # Every tmux call passed through term_tmux() with -N -S <sock> and TMUX unset.
        tmux_lines = dh.lines(log)
        self.assertTrue(tmux_lines, 'expected tmux wrapper calls')
        for ln in tmux_lines:
            self.assertTrue(ln.startswith(f'TMUX=<unset>\t-N -S {sock} '), f'bad tmux invocation: {ln!r}')
        self.assertTrue(any(f'new-session -d -P -F #{{session_created}} -s {s1["id"]} -c {local_repo}' in ln for ln in tmux_lines))

        # Session metadata lives in tmux options and survives a Board server restart.
        dh.restart()
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        listed = dh.get('/api/terms', jar).json()['sessions']
        self.assertEqual([(s['id'], s['kind'], s['repo'], s['owner'], s['label']) for s in listed],
                         [(s1['id'], 'shell-local', 'project', 'max', 'project shell')])

        # There is no limit on sessions: 12 more start, and the first one is still there.
        for _ in range(12):
            r_last = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
            self.assertEqual(r_last.status, 201)
        s_last = r_last.json()
        remaining = [s['id'] for s in dh.get('/api/terms', jar).json()['sessions']]
        self.assertEqual(len(remaining), 13)
        self.assertIn(s1['id'], remaining)

        # Killing s_last ends the session, and revokes its ticket.
        t0 = time.time()
        with mock.patch.object(ds.time, 'time', return_value=t0):
            tk = dh.post('/api/terms/ticket', {'sessionId': s_last['id']}, jar).json()['ticket']
        r_kill = dh.post('/api/terms/kill', {'sessionId': s_last['id']}, jar)
        self.assertEqual((r_kill.status, r_kill.headers.get('Cache-Control'), r_kill.json()),
                         (200, 'no-store', {'killed': True, 'sessionId': s_last['id']}))
        self.assertIsNone(ds.term_consume_ticket(tk, session_id=s_last['id'], origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertEqual(len(dh.get('/api/terms', jar).json()['sessions']), 12)
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar).status, 201)

    def test_kill_validation_audit_and_absent_service_behaviour(self):
        # Bug: missing audit entries for create/kill, leaking secrets on create/kill, accepting bad sessionId on kill,
        # or crashing GET /api/terms / failing to return 503 on POST /api/terms/kill when conveyor-term is absent.
        _, sock, _, env = self._start_tmux_fixture()
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        s1 = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar).json()
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': s1['id']}, jar).status, 200)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': s1['id']}, jar).status, 404)
        for bad in ({'sessionId': ''}, {'sessionId': '../bad'}, {'sessionId': '-flag'}, {'sessionId': 'ok', 'extra': '1'}):
            self.assertEqual(dh.post('/api/terms/kill', bad, jar).status, 400)

        rows = audit_rows()
        pairs = {(r['action'], r.get('result'), r.get('status'), r.get('reason')) for r in rows}
        for want in (
            ('term-create', 'ok', None, None),
            ('term-kill', 'ok', None, None),
            ('term-kill', 'refused', 404, 'not-found'),
            ('term-kill', 'refused', 400, 'bad-body'),
        ):
            self.assertIn(want, pairs, f'missing audit record {want!r} in {pairs!r}')
        raw = dh.read(AU) + dh.LOG.getvalue()
        for secret_val in (PW, jar['pp_session']):
            self.assertNotIn(secret_val, raw, 'secret leaked into audit log or stderr')

        # When conveyor-term stops (socket absent): GET /api/terms returns empty sessions, POST /api/terms/kill returns 503.
        subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'], env=env, capture_output=True, check=False)
        if os.path.exists(sock):
            os.unlink(sock)
        self.assertEqual(dh.get('/api/terms', jar).json()['sessions'], [])
        r_down_kill = dh.post('/api/terms/kill', {'sessionId': s1['id']}, jar)
        self.assertEqual(r_down_kill.status, 503)
        self.assertNotIn('/conveyor-belt:setup', r_down_kill.text)
        self.assertIn('dashboard_term_service.sh ensure', r_down_kill.text)

    def test_absent_service_messages_omit_stale_setup_hint(self):
        # Bug: POST /api/terms returning the stale '/conveyor-belt:setup' 503 message from term_list_sessions
        # (after ensure exits 0 but the socket stays absent) or _term_create_session (when new-session reports absent).
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        absent = subprocess.CompletedProcess(['tmux'], 1, '', 'conveyor-term: tmux socket absent\n')
        ok_empty = subprocess.CompletedProcess(['tmux'], 0, '', '')

        # Proof input: list-sessions absent -> ensure exits 0 -> retry list-sessions still absent (term_list_sessions).
        calls = []

        def fake_absent_after_ensure(*args, **kw):
            calls.append((kw.get('action', 'tmux'), args))
            return ok_empty if kw.get('action') == 'ensure' else absent

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_absent_after_ensure):
            r_retry = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(r_retry.status, 503)
        self.assertNotIn('/conveyor-belt:setup', r_retry.text)
        self.assertIn('dashboard_term_service.sh ensure', r_retry.text)
        self.assertEqual([c[0] for c in calls], ['tmux', 'ensure', 'tmux'])

        # Same stale-message path on new-session reporting absent (_term_create_session).
        def fake_new_session_absent(*args, **kw):
            return absent if args[:1] == ('new-session',) else ok_empty

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_new_session_absent):
            r_new = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(r_new.status, 503)
        self.assertNotIn('/conveyor-belt:setup', r_new.text)
        self.assertIn('dashboard_term_service.sh ensure', r_new.text)

    def test_create_local_shell_auto_starts_tmux_on_private_socket(self):
        # Bug: POST /api/terms failing with 503 when conveyor-term has not been manually installed or started,
        # or GET /api/terms / POST /api/terms/kill auto-starting tmux when the socket directory is absent.
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        # Keep socket path short (< 85 bytes) for Unix domain socket sun_path limits on macOS and Linux.
        base = tempfile.mkdtemp(prefix='cta.')
        sock_dir = os.path.join(base, 's')
        sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(base, 'conveyor-term.conf')
        stub_bin = os.path.join(base, 'bin')
        os.makedirs(stub_bin)
        # Force the direct detached tmux path so this test never depends on or creates units in the host's user bus.
        dh.write(os.path.join(stub_bin, 'systemctl'), '#!/usr/bin/env bash\nexit 1\n', mode=0o755)
        dh.write(
            os.path.join(stub_bin, 'systemd-run'),
            '#!/usr/bin/env bash\necho "unexpected systemd-run call in direct-start test" >&2\nexit 1\n',
            mode=0o755,
        )
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        keys = ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_CONFIG', 'CONVEYOR_TERM_TMUX_BIN', 'PATH')
        saved = {k: os.environ.get(k) for k in keys}
        os.environ['CONVEYOR_TERM_SOCKET_DIR'] = sock_dir
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ['CONVEYOR_TERM_CONFIG'] = cfg
        os.environ['CONVEYOR_TERM_TMUX_BIN'] = REAL_TMUX
        os.environ['PATH'] = stub_bin + os.pathsep + saved['PATH'] if saved['PATH'] else stub_bin

        def cleanup():
            subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'],
                           env=env, capture_output=True, check=False)
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            shutil.rmtree(base, ignore_errors=True)

        self.addCleanup(cleanup)
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        # GET /api/terms and POST /api/terms/kill must not auto-start tmux when the socket directory is missing.
        self.assertEqual(dh.get('/api/terms', jar).json()['sessions'], [])
        self.assertFalse(os.path.exists(sock_dir), 'GET /api/terms must not create conveyor-term socket dir')
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': 'ct-0123456789ab'}, jar).status, 503)
        self.assertFalse(os.path.exists(sock_dir), 'POST /api/terms/kill must not create conveyor-term socket dir')

        # POST /api/terms auto-starts detached tmux on a private 0700 socket with 0600 config and succeeds.
        r_create = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(r_create.status, 201, f'auto-start create failed: {r_create!r}')
        sid = r_create.json()['id']
        self.assertEqual(os.lstat(sock_dir).st_mode & 0o777, 0o700)
        self.assertEqual(os.lstat(cfg).st_mode & 0o777, 0o600)
        self.assertTrue(os.path.exists(sock))

        # Session survives a Board server restart on the dedicated conveyor-term socket.
        dh.restart()
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        self.assertEqual([s['id'] for s in dh.get('/api/terms', jar).json()['sessions']], [sid])

    def test_refusal_audit_reasons_and_list_errors_are_not_hidden(self):
        # Bug: audit reason matching words inside client repo names or tmux error messages (E1), and GET /api/terms
        # returning 200 with sessions: [] when tmux fails for a non-absent reason such as bad socket-dir mode (E2).
        sock_dir, _, _, _ = self._start_tmux_fixture()
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        # E1: repo name containing "disabled" must still audit as invalid-repo, not disabled.
        r_repo = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'disabled-app'}, jar)
        self.assertEqual(r_repo.status, 409)
        self.assertIn('disabled-app', r_repo.text)
        # E1 & E2: non-absent socket-dir failure (mode 0755) must return 502 on GET and POST, audited as tmux-failed.
        os.chmod(sock_dir, 0o755)
        try:
            r_get = dh.get('/api/terms', jar)
            r_create = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        finally:
            os.chmod(sock_dir, 0o700)
        self.assertEqual(r_get.status, 502)
        self.assertEqual(r_get.headers.get('Cache-Control'), 'no-store')
        self.assertEqual(r_create.status, 502)

        # E2: timeout raised by term_tmux_run must also return 504 on GET /api/terms, not 200 [].
        with mock.patch.object(ds, 'run_script', side_effect=subprocess.TimeoutExpired(['bash'], 1)):
            r_timeout = dh.get('/api/terms', jar)
        self.assertEqual(r_timeout.status, 504)

        pairs = {(r['action'], r.get('result'), r.get('status'), r.get('reason')) for r in audit_rows()}
        for want in (
            ('term-create', 'refused', 409, 'invalid-repo'),
            ('term-status', 'refused', 502, 'tmux-failed'),
            ('term-create', 'refused', 502, 'tmux-failed'),
            ('term-status', 'refused', 504, 'service-unavailable'),
        ):
            self.assertIn(want, pairs, f'missing audit record {want!r} in {pairs!r}')

    def test_create_rejects_arbitrary_cwd_command_env_kinds_unknown_repo_and_handles_external_sessions(self):
        # Bug: POST /api/terms accepting arbitrary cwd/command/env or unsupported launcher kinds, allowing unknown or
        # missing repos, or failing/under-counting external tmux sessions on the conveyor-term socket.
        _, sock, _, env = self._start_tmux_fixture()
        sample_dir = os.path.join(dh.M, 'sample-repo')
        os.makedirs(sample_dir)
        missing_dir = os.path.join(dh.M, 'does-not-exist')
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': sample_dir,
            'records': [
                {'repo': 'sample', 'main': sample_dir},
                {'repo': 'missing', 'main': missing_dir},
            ],
        }))

        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        # Only repos whose local checkout exists appear in shell-local targets.
        self.assertEqual(dh.get('/api/terms', jar).json()['targets'],
                         [{'kind': 'shell-local', 'repo': 'sample', 'label': 'sample shell'}])

        # Reject arbitrary cwd, command, cmd, args, env, shell, unsupported kinds, missing/bad repo.
        for bad in (
            {'kind': 'shell-local', 'repo': 'sample', 'cwd': '/tmp'},
            {'kind': 'shell-local', 'repo': 'sample', 'command': 'id'},
            {'kind': 'shell-local', 'repo': 'sample', 'cmd': ['/bin/sh']},
            {'kind': 'shell-local', 'repo': 'sample', 'args': ['-c', 'id']},
            {'kind': 'shell-local', 'repo': 'sample', 'env': {'LD_PRELOAD': '/tmp/x.so'}},
            {'kind': 'shell-local', 'repo': 'sample', 'shell': '/bin/sh'},
            {'kind': 'foreman', 'repo': 'sample'},
            {'kind': 'lane', 'repo': 'sample'},
            {'kind': 'ssh', 'repo': 'sample'},
            {'kind': 'shell-local'},
            {'kind': 'shell-local', 'repo': '../etc'},
            {'kind': 'shell-local', 'repo': ''},
        ):
            r = dh.post('/api/terms', bad, jar)
            self.assertEqual(r.status, 400, f'expected 400 for {bad!r}, got {r!r}')

        # Reject unknown repo not in host file and repo whose local checkout directory is missing.
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'other'}, jar).status, 409)
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'missing'}, jar).status, 409)
        self.assertEqual(dh.get('/api/terms', jar).json()['sessions'], [], 'rejected creates must not spawn sessions')

        # External tmux session with no @conveyor_* options parses cleanly, and 9 new sessions leave it alone.
        ext = subprocess.run([REAL_TMUX, '-N', '-S', sock, 'new-session', '-d', '-s', 'ext-1', '-c', sample_dir],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(ext.returncode, 0, ext.stderr)
        listed = dh.get('/api/terms', jar).json()['sessions']
        self.assertEqual(len(listed), 1)
        self.assertEqual((listed[0]['id'], listed[0]['kind'], listed[0]['repo'], listed[0]['owner'], listed[0]['label']),
                         ('ext-1', 'external', None, None, 'ext-1'))
        for _ in range(9):
            self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'sample'}, jar).status, 201)
        remaining_ids = [s['id'] for s in dh.get('/api/terms', jar).json()['sessions']]
        self.assertEqual(len(remaining_ids), 10)
        self.assertIn('ext-1', remaining_ids)

    def _setup_sample_fixture(self):
        _, sock, _, env = self._start_tmux_fixture()
        sample_dir = os.path.join(dh.M, 'sample-repo')
        os.makedirs(sample_dir, exist_ok=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': sample_dir,
            'records': [{'repo': 'sample', 'main': sample_dir}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()

        def tmux_ok(*args, timeout=None):
            res = subprocess.run([REAL_TMUX, '-N', '-S', sock, *args], env=env, capture_output=True, text=True,
                                 check=False, timeout=timeout)
            self.assertEqual(res.returncode, 0, res.stderr)
            return res

        return jar, sample_dir, tmux_ok

    def test_state_shares_unattached_output_and_wait_without_restarting_the_wait_clock(self):
        jar, _, tmux = self._setup_sample_fixture()
        path = '/api/terms?state=1'
        # The real server must see output without any attached client or keyboard activity.
        tmux('new-session', '-d', '-s', 'busy', 'bash', '-c',
             'echo "Esc to cancel"; tmux wait-for -S ready; '
             'until read -rt 0.05; do echo "Esc to cancel"; done; '
             'echo "Esc to cancel"; tmux wait-for -S quiet; read -r')
        tmux('wait-for', 'ready', timeout=5)
        tmux('set-option', '-t', '=busy:', '@conveyor_agent_state', 'working', ';',
             'set-option', '-t', '=busy:', '@conveyor_agent_at', '100')
        log = os.path.join(os.environ['CONVEYOR_TERM_SOCKET_DIR'], 'tmux.log')
        gate = threading.Barrier(3)

        def poll():
            gate.wait(timeout=5)
            return dh.get(path, jar).json()

        working = {'id': 'busy', 'label': 'busy', 'dead': False, 'agentState': 'working', 'agentSource': 'hook',
                   'agentUpdatedAt': ds.stamp(100)}
        with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                ds, 'term_host_status_sessions', return_value=([], None)) as host:
            with mock.patch.object(ds, 'term_repo_catalog') as catalog, mock.patch.object(
                    ds, 'term_foreman_status_fields') as foreman, ThreadPoolExecutor(3) as pool:
                replies = [pool.submit(poll) for _ in range(3)]
                for reply in replies:
                    self.assertEqual(reply.result(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [working]})
                catalog.assert_not_called()
                foreman.assert_not_called()
                host.assert_called_once()
                self.assertEqual(len(dh.lines(log)), 1)
            self.assertEqual(dh.get(path).status, 401)
            tmux('send-keys', '-t', '=busy:', 'Enter')
            tmux('wait-for', 'quiet', timeout=5)
            attached, active = tmux('list-sessions', '-F', '#{session_attached} #{window_activity}').stdout.split()
            self.assertEqual(attached, '0')
            with mock.patch.object(ds._term_state, 'time', wraps=time) as clock:
                start = time.monotonic()
                for elapsed in (4, 9):
                    clock.monotonic.return_value = start + elapsed
                    clock.time.return_value = int(active) + elapsed - 1
                    waiting = dict(working, agentState='waiting', agentSource='pane', agentDetail='prompt',
                                   agentUpdatedAt=ds.stamp(int(active) + 3))
                    self.assertEqual(dh.get(path, jar).json(), {'mode': 'local', 'unlocked': True, 'doneSec': 60, 'sessions': [waiting]})
                self.assertEqual(len(dh.lines(log)), 3)
                full = dh.get('/api/terms', jar).json()['sessions'][0]
                self.assertEqual({k: full[k] for k in waiting}, waiting)
                self.assertNotIn('source-file', dh.lines(log)[-1])

    def test_permission_redraw_keeps_wait_time_and_cancel_eventually_goes_idle(self):
        jar, _, tmux = self._setup_sample_fixture()
        # Only a status read through tmux proves we capture even before three quiet seconds.
        tmux('new-session', '-d', '-s', 'busy', 'bash', '-c',
             'echo "Yes, allow"; tmux wait-for -S drawn; read -r; '
             r'printf "\033[2J\033[H> "; tmux wait-for -S cancelled; read -r')
        tmux('wait-for', 'drawn', timeout=5)
        tmux('set-option', '-t', '=busy:', '@conveyor_agent_state', 'waiting', ';',
             'set-option', '-t', '=busy:', '@conveyor_agent_detail', 'permission', ';',
             'set-option', '-t', '=busy:', '@conveyor_agent_at', '100')
        with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                ds, 'term_host_status_sessions', return_value=([], None)), mock.patch.object(
                ds._term_state, 'time', wraps=time) as clock:
            def poll(now, activity):
                clock.time.return_value = clock.monotonic.return_value = now
                fmt = ds.TERM_TMUX_LIST_FMT.replace('#{window_activity}', str(activity))
                with mock.patch.object(ds, 'TERM_TMUX_LIST_FMT', fmt):
                    return dh.get('/api/terms?state=1', jar).json()['sessions'][0]

            waiting = poll(102, 101)
            self.assertEqual(waiting['agentState'], 'waiting')
            self.assertEqual(waiting['agentUpdatedAt'], ds.stamp(100))
            self.assertEqual(poll(110, 101), waiting)
            tmux('send-keys', '-t', '=busy:', 'Enter')
            tmux('wait-for', 'cancelled', timeout=5)
            self.assertEqual(poll(120, 119)['agentState'], 'working')
            self.assertEqual(poll(1000, 119)['agentState'], 'idle')

    def test_new_output_preserves_unhooked_working_state_and_time_on_both_reads(self):
        jar, _, tmux = self._setup_sample_fixture()
        self._start_cat_session(tmux, 'busy',
                                'set-option', '-t', '=busy:', '@conveyor_kind', 'foreman')
        path = '/api/terms?state=1'
        # Advance tmux output timestamps without waiting for a wall-clock second.
        with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                ds, 'term_host_status_sessions', return_value=([], None)), mock.patch.object(
                ds._term_state, 'time', wraps=time) as clock:
            for now, urls in ((100, [path]), (105, ['/api/terms', path])):
                clock.time.return_value = clock.monotonic.return_value = now
                fmt = ds.TERM_TMUX_LIST_FMT.replace('#{window_activity}', str(now))
                with mock.patch.object(ds, 'TERM_TMUX_LIST_FMT', fmt):
                    for url in urls:
                        row = dh.get(url, jar).json()['sessions'][0]
                        self.assertEqual((row['agentState'], row['agentSource'], row['agentUpdatedAt']),
                                         ('working', 'pane', ds.stamp(100)))

    def test_slow_capture_keeps_hook_without_erasing_the_last_pane_result(self):
        jar, _, tmux = self._setup_sample_fixture()
        self._start_cat_session(tmux, 'slow',
                                'set-option', '-t', '=slow:', '@conveyor_agent_state', 'working', ';',
                                'set-option', '-t', '=slow:', '@conveyor_agent_at', '100')

        def stall(proc, data=None, timeout=None):
            self.assertIn(b'capture-pane -p -J -t =slow:\n', data)
            self.assertLessEqual(timeout, 1)
            # Keep stdin open so the real tmux client waits for the capture commands.
            proc.wait(timeout=timeout)

        with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                ds, 'term_host_status_sessions', return_value=([], None)), mock.patch.object(
                ds._term_state, 'time', wraps=time) as clock:
            clock.time.return_value = time.time() + 65
            path = '/api/terms?state=1'
            idle = dh.get(path, jar).json()['sessions'][0]
            self.assertEqual(idle['agentState'], 'idle')
            clock.time.return_value += 5
            clock.monotonic.return_value = time.monotonic() + 5
            with mock.patch.object(subprocess.Popen, 'communicate', stall):
                start = time.monotonic()
                row = dh.get(path, jar).json()['sessions'][0]
                self.assertLess(time.monotonic() - start, 2)
            self.assertEqual((row['agentState'], row['agentSource']), ('working', 'hook'))
            full = dh.get('/api/terms', jar).json()['sessions'][0]
            self.assertEqual({k: full[k] for k in idle}, idle)
            clock.monotonic.return_value += 5
            self.assertEqual(dh.get(path, jar).json()['sessions'], [idle])
            # A warm cache must never bypass unlock or off mode.
            locked = dh.get(path, jar, headers=[('Host', f'evil.example.com:{PORT}')])
            self.assertEqual(locked.json(), {'mode': 'local', 'enrolled': True, 'unlocked': False})
            self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
            self.assertEqual(dh.get(path, jar).json(), {'mode': 'off', 'enrolled': False, 'unlocked': False})

    def test_dead_and_mixed_pane_sessions_are_listed_and_kept(self):
        # Bug: a multi-pane session with one live pane shown as dead, or a new session ending one that is there.
        jar, sample_dir, tmux_ok = self._setup_sample_fixture()
        for name in ('live-old', 'mixed-panes', 'dead-one', 'live-a', 'live-b', 'live-c', 'live-d', 'live-e'):
            tmux_ok('new-session', '-d', '-s', name, '-c', sample_dir)
        tmux_ok('set-option', '-t', '=dead-one:', 'remain-on-exit', 'on')
        tmux_ok('respawn-pane', '-k', '-t', '=dead-one:', 'true')
        tmux_ok('set-option', '-t', '=mixed-panes:', 'remain-on-exit', 'on')
        # A dead active pane must not hide the live sibling's hook state.
        tmux_ok('split-window', '-t', '=mixed-panes:', 'true')
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            dead_out = tmux_ok('list-sessions', '-F', '#{session_name} #{pane_dead}').stdout.splitlines()
            dead_set = {line for line in dead_out if line.endswith(' 1')}
            if 'dead-one 1' in dead_set and 'mixed-panes 1' in dead_set:
                break
            time.sleep(0.02)  # wait for tmux remain-on-exit pane exit status
        self.assertIn('dead-one 1', dead_set)
        self.assertIn('mixed-panes 1', dead_set)

        # A dead session must not retain a hook badge, and arbitrary detail must never reach the client.
        for name, detail in (('live-old', 'permission'), ('live-a', 'private text'),
                             ('mixed-panes', 'permission'), ('dead-one', 'auth')):
            tmux_ok('set-option', '-t', f'={name}:', '@conveyor_agent_state', 'waiting', ';',
                    'set-option', '-t', f'={name}:', '@conveyor_agent_detail', detail, ';',
                    'set-option', '-t', f'={name}:', '@conveyor_agent_at', '1700000000')

        # GET /api/terms reports dead/exitStatus and history captures dead-pane output (including visible lines).
        sessions_before = {s['id']: s for s in dh.get('/api/terms', jar).json()['sessions']}
        hook = {'agentState': 'waiting', 'agentSource': 'hook', 'agentUpdatedAt': '2023-11-14T22:13:20Z'}
        permission = dict(hook, agentDetail='permission')
        for name, expected in (('live-old', permission), ('mixed-panes', permission), ('live-a', hook), ('dead-one', {})):
            self.assertEqual({k: v for k, v in sessions_before[name].items() if k.startswith('agent')}, expected, name)
        self.assertEqual((sessions_before['dead-one']['dead'], sessions_before['dead-one']['exitStatus']), (True, 0))
        self.assertEqual((sessions_before['live-old']['dead'], sessions_before['live-old']['exitStatus']), (False, None))
        dead_hist = dh.get('/api/terms/dead-one/history', jar)
        self.assertEqual(dead_hist.status, 200)
        self.assertTrue(any('Pane is dead' in ln for ln in dead_hist.json()['lines']), dead_hist.json())

        self.assertFalse(sessions_before['mixed-panes']['dead'])

        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'sample'}, jar).status, 201)
        after = {s['id'] for s in dh.get('/api/terms', jar).json()['sessions']}
        self.assertEqual(len(after), 9)
        self.assertLessEqual(set(sessions_before), after)

    def test_dead_pane_reports_exit_code_and_captures_visible_output_without_scrollback(self):
        # Bug (#3742): GET /api/terms omitted dead/exitStatus, and GET /api/terms/<id>/history used -E -1 /
        # history_size == 0 short-circuiting so immediate-exit error lines were missing from captured output.
        jar, sample_dir, tmux_ok = self._setup_sample_fixture()
        tmux_ok('new-session', '-d', '-s', 'fail-fast', '-c', sample_dir)
        tmux_ok('set-option', '-t', '=fail-fast:', 'remain-on-exit', 'on')
        tmux_ok('wait-for', '-L', 'dead-fail-fast')
        tmux_ok('set-hook', '-t', '=fail-fast:', 'pane-died', 'wait-for -U dead-fail-fast')
        tmux_ok('respawn-pane', '-k', '-t', '=fail-fast:',
                "sh -c 'echo first-out; echo second-err >&2; exit 7'")
        tmux_ok('wait-for', '-L', 'dead-fail-fast', timeout=5)
        tmux_ok('wait-for', '-U', 'dead-fail-fast')
        tmux_ok('set-hook', '-u', '-t', '=fail-fast:', 'pane-died')
        dead_row = next((s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == 'fail-fast'), None)
        self.assertIsNotNone(dead_row)
        self.assertEqual((dead_row['dead'], dead_row['exitStatus']), (True, 7))
        hist = dh.get('/api/terms/fail-fast/history', jar)
        self.assertEqual(hist.status, 200)
        lines = hist.json()['lines']
        self.assertIn('first-out', lines)
        self.assertIn('second-err', lines)
        self.assertTrue(any('Pane is dead (status 7' in ln for ln in lines), lines)

    def test_history_invalid_utf8_returns_replacement_chars_not_500(self):
        # Bug (#3760): run_script() used Popen(..., text=True) without encoding='utf-8', errors='replace',
        # so invalid UTF-8 bytes in tmux history output raised an uncaught UnicodeDecodeError (HTTP 500).
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        real_run_script = ds.run_script
        raw_payload = [sys.executable, '-c', 'import sys; sys.stdout.buffer.write(b"1\\t0\\t0\\nbad:\\xff\\xfe:ok\\n")']
        calls = []

        def fake_term_tmux(*args, timeout=ds.TERM_TMUX_TIMEOUT, action='tmux'):
            calls.append(args)
            return real_run_script(raw_payload, timeout)

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_term_tmux):
            r = dh.get('/api/terms/ct-utf8/history', jar)
        self.assertEqual(r.status, 200, f'expected 200 with replacement chars, got {r!r}')
        data = r.json()
        self.assertEqual(data['lines'], ['bad:\ufffd\ufffd:ok'])
        self.assertEqual((data['historySize'], data['alternateOn']), (1, False))
        self.assertNotIn('truncated', data)
        self.assertEqual(len(calls), 1, f'history should issue 1 tmux call, got {calls!r}')
        self.assertTrue(any('-J' in a for a in calls[0]), f'expected -J in capture-pane args: {calls[0]!r}')

        # Defensive UnicodeDecodeError handling in term_tmux_run maps to 502 tmux-failed.
        with (mock.patch.object(ds, 'run_script', side_effect=UnicodeDecodeError('utf-8', b'\xff', 0, 1, 'bad')),
              self.assertRaises(ds.Refused) as ctx):
            ds.term_tmux_run('has-session', '-t', '=ct-utf8')
        self.assertEqual((ctx.exception.code, ctx.exception.reason), (502, 'tmux-failed'))

    def test_history_single_call_joins_wrapped_lines_validates_metadata_and_caps_4mib(self):
        # Bug (#3760): _term_capture_history_with split metadata and capture into 2 tmux calls (race),
        # omitted -J (splitting wrapped lines), used .strip() on metadata, and had no 4 MiB output cap.
        _, sock, log, _ = self._start_tmux_fixture()
        sample_dir = os.path.join(dh.M, 'sample-repo')
        os.makedirs(sample_dir, exist_ok=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': sample_dir,
            'records': [{'repo': 'sample', 'main': sample_dir}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        wrapped = 'W' * 40

        def tmux_ok(*args, timeout=None):
            res = subprocess.run([REAL_TMUX, '-N', '-S', sock, *args], env=env, capture_output=True, text=True,
                                 check=False, timeout=timeout)
            self.assertEqual(res.returncode, 0, res.stderr)
            return res

        # Run printf directly (no interactive shell prompt/readline race with send-keys).
        tmux_ok('wait-for', '-L', 'wrap-done')
        cmd = (f'printf "{wrapped}\\n\\n\\n\\n\\n\\n\\n"; '
               f'{shlex.quote(REAL_TMUX)} -N -S {shlex.quote(sock)} wait-for -U wrap-done; '
               'exec sleep 60')
        tmux_ok('new-session', '-d', '-x', '20', '-y', '5', '-s', 'wrap-test', '-c', sample_dir,
                'sh', '-c', cmd)
        tmux_ok('wait-for', '-L', 'wrap-done', timeout=5)
        tmux_ok('wait-for', '-U', 'wrap-done')

        dh.write(log, '')
        r_wrap = dh.get('/api/terms/wrap-test/history', jar)
        self.assertEqual(r_wrap.status, 200)
        wrap_data = r_wrap.json()
        self.assertIn(wrapped, wrap_data['lines'], f'expected joined wrapped line in {wrap_data["lines"]!r}')
        self.assertGreater(wrap_data['historySize'], 0)
        self.assertFalse(wrap_data['alternateOn'])
        self.assertNotIn('truncated', wrap_data)
        tmux_calls = [ln for ln in dh.lines(log) if 'wrap-test' in ln]
        self.assertEqual(len(tmux_calls), 1, f'expected 1 tmux call for history, got {tmux_calls!r}')

        # Strict single-line metadata validation rejects malformed outputs.
        for bad_meta in ('', '1\t0\t0', '\n1\t0\t0\n', '1\t0\t0 \n', '\u0662\t0\t0\n',
                         '1\t2\t0\n', '1\t0\t2\n', '0\t0\t0\nextra\n'):
            with mock.patch.object(ds, 'term_tmux_run',
                                   return_value=subprocess.CompletedProcess(['tmux'], 0, bad_meta, '')):
                r_bad = dh.get('/api/terms/wrap-test/history', jar)
            self.assertEqual(r_bad.status, 502, f'expected 502 for bad metadata {bad_meta!r}, got {r_bad!r}')

        # Multi-line output over 4 MiB drops oldest lines, sets truncated: True, and caps JSON <= 4 MiB.
        big_lines = ''.join(f'line-{i:04d}-' + ('x' * 5000) + '\n' for i in range(950))
        with mock.patch.object(ds, 'term_tmux_run',
                               return_value=subprocess.CompletedProcess(['tmux'], 0, f'950\t1\t0\n{big_lines}', '')):
            r_big = dh.get('/api/terms/wrap-test/history', jar)
        self.assertEqual(r_big.status, 200)
        big_data = r_big.json()
        self.assertTrue(big_data.get('truncated'), 'expected truncated: True above 4 MiB')
        self.assertEqual((big_data['historySize'], big_data['alternateOn']), (950, True))
        self.assertNotIn('line-0000-', big_data['lines'][0])
        self.assertTrue(big_data['lines'][-1].startswith('line-0949-'))
        self.assertLessEqual(len(r_big.text.encode('utf-8')), 4 * 1024 * 1024)

        # Single oversized multi-byte line trims from the front cleanly as valid UTF-8 <= 4 MiB JSON.
        huge_mb = '1\t0\t0\n' + ('\u00e9' * 800000) + 'TAIL\n'
        with mock.patch.object(ds, 'term_tmux_run',
                               return_value=subprocess.CompletedProcess(['tmux'], 0, huge_mb, '')):
            r_mb = dh.get('/api/terms/wrap-test/history', jar)
        self.assertEqual(r_mb.status, 200)
        mb_data = r_mb.json()
        self.assertTrue(mb_data.get('truncated'))
        self.assertEqual(len(mb_data['lines']), 1)
        self.assertTrue(mb_data['lines'][0].endswith('TAIL'))
        self.assertLessEqual(len(r_mb.text.encode('utf-8')), 4 * 1024 * 1024)

    @staticmethod
    def _run_in_thread(fn, timeout=2.0):
        box = []
        t = threading.Thread(target=lambda: box.append(fn()), daemon=True)
        t.start()
        t.join(timeout=timeout)
        return t, box

    def _assert_local_create_kill_while_remote_blocks(self, jar, remote_op, orig_run_script):
        entered = threading.Event()
        release = threading.Event()
        block_cmd = 'list-sessions' if remote_op == 'create' else 'kill-session'

        def fake_run_script(argv, timeout):
            if argv and argv[0] == 'ssh':
                cmd = argv[-1]
                if block_cmd in cmd:
                    entered.set()
                    release.wait(timeout=5.0)
                    out = (1, '', 'no sessions\n') if block_cmd == 'list-sessions' else (0, '', '')
                    return subprocess.CompletedProcess(argv, *out)
                if 'new-session' in cmd:
                    return subprocess.CompletedProcess(argv, 0, '1700000000\n', '')
                return subprocess.CompletedProcess(argv, 0, '/run/user/1000/conveyor-term/tmux.sock\n', '')
            return orig_run_script(argv, timeout)

        remote_box = []
        local_threads = []
        remote_thread = None
        try:
            with mock.patch.object(ds, 'run_script', side_effect=fake_run_script):
                if remote_op == 'create':
                    body, path, want = {'kind': 'shell-host', 'repo': 'project'}, '/api/terms', 201
                else:
                    body, path, want = {'sessionId': 'host-ct-0123456789ab'}, '/api/terms/kill', 200
                remote_thread = threading.Thread(
                    target=lambda: remote_box.append(dh.post(path, body, jar)),
                    daemon=True,
                )
                remote_thread.start()
                self.assertTrue(entered.wait(timeout=5.0), f'remote {remote_op} SSH call did not block')

                t_create, create_box = self._run_in_thread(
                    lambda: dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
                )
                local_threads.append(t_create)
                self.assertFalse(t_create.is_alive(), f'local create blocked while remote {remote_op} SSH call held lock')
                self.assertEqual(len(create_box), 1, 'local create raised an exception')
                self.assertEqual(create_box[0].status, 201, f'local create returned {create_box[0]!r}')
                sid = create_box[0].json()['id']

                t_kill, kill_box = self._run_in_thread(
                    lambda: dh.post('/api/terms/kill', {'sessionId': sid}, jar)
                )
                local_threads.append(t_kill)
                self.assertFalse(t_kill.is_alive(), f'local kill blocked while remote {remote_op} SSH call held lock')
                self.assertEqual(len(kill_box), 1, 'local kill raised an exception')
                self.assertEqual(kill_box[0].status, 200, f'local kill returned {kill_box[0]!r}')
                self.assertEqual(kill_box[0].json(), {'killed': True, 'sessionId': sid})

                release.set()
                remote_thread.join(timeout=5.0)
                self.assertFalse(remote_thread.is_alive(), f'remote {remote_op} thread did not exit')
                self.assertEqual(len(remote_box), 1, f'remote {remote_op} raised an exception')
                self.assertEqual(remote_box[0].status, want, f'remote {remote_op} returned {remote_box[0]!r}')
        finally:
            release.set()
            if remote_thread is not None:
                remote_thread.join(timeout=5.0)
            for t in local_threads:
                t.join(timeout=5.0)

    def test_local_create_and_kill_succeed_while_remote_ssh_blocks(self):
        # Bug (#3756 D2): shared TERM_SESSIONS_LOCK held across blocking remote SSH calls freezes local
        # terminal create and kill.
        self._start_tmux_fixture()
        local_repo = os.path.join(dh.M, 'project-repo')
        os.makedirs(local_repo, exist_ok=True)
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildbox',
            'ssh': 'ops@buildbox.example.com',
            'main': local_repo,
            'records': [{'repo': 'project', 'main': local_repo}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        orig_run_script = ds.run_script
        for remote_op in ('create', 'kill'):
            with self.subTest(remote_op=remote_op):
                self._assert_local_create_kill_while_remote_blocks(jar, remote_op, orig_run_script)

    def test_attach_command_defaults_to_env_unset_tmux_and_no_start(self):
        # Bug (#3755 D2): term_attach_command() omitted env -u TMUX and defaulted no_start=False, so pasting
        # attachCommand when conveyor-term is down spawned a bare server and pasting inside tmux failed nesting.
        _, sock, _, _ = self._start_tmux_fixture()
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        self.assertEqual(
            ds.term_attach_command('/tmp/a/tmux.sock', 'ct-0123456789ab'),
            "env -u TMUX tmux -N -S '/tmp/a/tmux.sock' attach-session -t '=ct-0123456789ab'",
        )
        self.assertEqual(
            ds.term_attach_command('/tmp/a/tmux.sock', 'ct-0123456789ab', no_start=False),
            "env -u TMUX tmux -S '/tmp/a/tmux.sock' attach-session -t '=ct-0123456789ab'",
        )
        remote_cmd = ds.term_host_attach_command('ops@buildbox.example.com', '/run/user/1000/conveyor-term/tmux.sock',
                                                 'ct-0123456789ab')
        remote_script = shlex.split(remote_cmd)[-1]
        self.assertIn(ds._TERM_REMOTE_TMUX_RESOLVE, remote_script)
        self.assertIn('exec env -u TMUX "$t" -N -S \'/run/user/1000/conveyor-term/tmux.sock\'', remote_script)
        # Bug (E1): copied remote attachCommand ran bare `tmux`, failing when Homebrew is off non-interactive PATH.
        with tempfile.TemporaryDirectory(prefix='attfb.') as tmpd:
            env_only = os.path.join(tmpd, 'bin')
            os.makedirs(env_only)
            os.symlink(shutil.which('env'), os.path.join(env_only, 'env'))
            brew_bin = os.path.join(tmpd, 'brew-tmux')
            local_bin = os.path.join(tmpd, 'local-tmux')
            dh.write(brew_bin, '#!/bin/sh\nprintf "brew:%s:TMUX=%s\\n" "$*" "${TMUX-UNSET}"\n', mode=0o755)
            dh.write(local_bin, '#!/bin/sh\nprintf "local:%s:TMUX=%s\\n" "$*" "${TMUX-UNSET}"\n', mode=0o755)
            fb_script = (remote_script
                         .replace('/opt/homebrew/bin/tmux', brew_bin)
                         .replace('/usr/local/bin/tmux', local_bin))
            res_fb = subprocess.run(['/bin/sh', '-c', fb_script],
                                    env={'HOME': tmpd, 'PATH': env_only, 'TMUX': 'nested'},
                                    capture_output=True, text=True, check=False)
            self.assertEqual(res_fb.returncode, 0, res_fb.stderr)
            self.assertEqual(
                res_fb.stdout.strip(),
                'brew:-N -S /run/user/1000/conveyor-term/tmux.sock attach-session -t =ct-0123456789ab:TMUX=UNSET',
            )
            os.chmod(brew_bin, 0o644)
            res_local = subprocess.run(['/bin/sh', '-c', fb_script],
                                       env={'HOME': tmpd, 'PATH': env_only, 'TMUX': 'nested'},
                                       capture_output=True, text=True, check=False)
            self.assertEqual(res_local.returncode, 0, res_local.stderr)
            self.assertEqual(
                res_local.stdout.strip(),
                'local:-N -S /run/user/1000/conveyor-term/tmux.sock attach-session -t =ct-0123456789ab:TMUX=UNSET',
            )

        r_new = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(r_new.status, 201)
        sess = r_new.json()
        want = f"env -u TMUX tmux -N -S '{sock}' attach-session -t '={sess['id']}'"
        self.assertEqual(sess['attachCommand'], want)
        listed = dh.get('/api/terms', jar).json()['sessions']
        self.assertEqual([s['attachCommand'] for s in listed if s['id'] == sess['id']], [want])

    def test_ws_ticket_preserved_on_transient_502_503_504(self):
        # Bug (#3756): single-use WS ticket was consumed before transient 502/503/504 session and slot checks,
        # burning tickets when a transient failure occurred before HTTP 101.
        self._start_tmux_fixture()
        self._setup_default_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        created = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(created.status, 201)
        sid = created.json()['id']
        tk = dh.post('/api/terms/ticket', {'sessionId': sid}, jar)
        self.assertEqual(tk.status, 200)
        tok = tk.json()['ticket']
        ws_hdrs = [
            ('Origin', U),
            ('Upgrade', 'websocket'),
            ('Connection', 'Upgrade'),
            ('Sec-WebSocket-Version', '13'),
            ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
            ('Sec-WebSocket-Protocol', f'conveyor-term-v1, conveyor-ticket-{tok}'),
        ]
        # 502, 503, 504 from session check must leave ticket unconsumed and absent from responses/audit.
        for code, reason in ((502, 'tmux-failed'), (503, 'service-unavailable'), (504, 'service-unavailable')):
            with mock.patch.object(ds, 'term_tmux_run', side_effect=ds._term_refuse(f'err-{code}', code, reason)):
                r = dh.get(f'/ws/term/{sid}', jar, headers=ws_hdrs)
            self.assertEqual(r.status, code)
            self.assertNotIn(tok, r.text)
            self.assertNotIn(tok, dh.read(AU))

        # 503 from slot acquisition (a server shutdown) must also preserve the ticket.
        with mock.patch.object(ds, '_term_ws_acquire_slot', side_effect=lambda h, u, t, s: (
            h.reply(503, 'server is restarting', {'Cache-Control': 'no-store'}), None
        )[1]):
            r_cap = dh.get(f'/ws/term/{sid}', jar, headers=ws_hdrs)
        self.assertEqual(r_cap.status, 503)
        self.assertNotIn(tok, r_cap.text)
        self.assertNotIn(tok, dh.read(AU))

        # Same ticket must still be valid for exactly one consumption, then replay fails.
        self.assertIsNotNone(ds.term_consume_ticket(
            tok, session_id=sid, origin=U, peer_ip='127.0.0.1',
            host=H, server_port=PORT, cookies=jar.header(),
        ))
        self.assertIsNone(ds.term_consume_ticket(
            tok, session_id=sid, origin=U, peer_ip='127.0.0.1',
            host=H, server_port=PORT, cookies=jar.header(),
        ))

    def test_foreman_external_refusal_starts_no_session(self):
        # Bug (E1, #3758): a 409 non-takeover Foreman refusal changed the sessions that were open.
        fake_sessions = [
            {'id': f'ct-{i:012x}', 'kind': 'shell-local', 'repo': 'project', 'dead': False}
            for i in range(3)
        ]
        checkout = {
            'primaryRepo': 'project',
            'projects': ['project'],
            'group': False,
            'cwd': dh.M,
            'foremanDir': dh.M,
        }
        with mock.patch.object(ds, '_term_resolve_foreman_checkout', return_value=checkout), \
                mock.patch.object(ds, '_term_foreman_script', return_value=os.path.join(dh.M, 'conveyor.sh')), \
                mock.patch.object(ds._term_foreman, '_term_host_meta', return_value={}), \
                mock.patch.object(ds, 'term_foreman_external', return_value=True), \
                mock.patch.object(ds, 'term_list_sessions', return_value=fake_sessions), \
                mock.patch.object(ds, 'term_tmux_run') as tmux_mock, \
                self.assertRaises(ds.Refused) as ctx:
            ds.term_create_foreman('project', 'claude', 'max')
        self.assertEqual(ctx.exception.code, 409)
        self.assertEqual(ctx.exception.reason, 'foreman-external')
        self.assertIn('Take over in the session rail', str(ctx.exception))
        tmux_mock.assert_not_called()


if __name__ == '__main__':
    unittest.main()
