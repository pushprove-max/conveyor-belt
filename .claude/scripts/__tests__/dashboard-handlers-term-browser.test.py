# SPDX-License-Identifier: Apache-2.0
"""Mocked local and remote SSH terminal endpoint provisioning tests (#4665 slice 3)."""
import json
import os
import socket
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from fixture_dir import fixture_dir
from term_tmux_helpers import REAL_TMUX, TmuxTestCase


def _unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


class TerminalBrowserProvisioning(TmuxTestCase):
    def setUp(self):
        dh.fresh()

    def _setup_local_host(self):
        repo = os.path.join(dh.M, 'project-repo')
        os.makedirs(repo, exist_ok=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({'host': short_host, 'main': repo}))
        return repo

    def test_local_terminal_reserves_injects_env_and_exposes_option(self):
        # Bug (#4665): local terminal creation omitted CB_BROWSER_URL/PLAYWRIGHT_MCP_CDP_ENDPOINT from
        # tmux new-session -e, dropped @conveyor_browser, or leaked reservations on failure/kill.
        _, sock, log, _ = self._start_tmux_fixture()
        self._setup_local_host()
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(_unlock_local(jar).status, 200)

        url = 'http://127.0.0.1:20123'
        reserved = []
        released = []

        def fake_reserve(sid, repo, tmux_socket=''):
            reserved.append((sid, repo, tmux_socket))
            return url

        def fake_release(sid):
            released.append(sid)
            return True

        with mock.patch.object(ds._term_browser, 'reserve_local_browser', side_effect=fake_reserve), \
                mock.patch.object(ds._term_browser, 'release_local_browser', side_effect=fake_release):
            r = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
            self.assertEqual(r.status, 201, r.text)
            s = r.json()
            self.assertEqual(s.get('browserUrl'), url)
            self.assertEqual(reserved, [(s['id'], 'project', sock)])

            tmux_lines = dh.lines(log)
            self.assertTrue(
                any(
                    f'-e CB_BROWSER_URL={url} -e PLAYWRIGHT_MCP_CDP_ENDPOINT={url} -s {s["id"]} -c ' in ln
                    and f'@conveyor_browser {url}' in ln
                    for ln in tmux_lines
                ),
                f'expected -e env injection before -s/-c and @conveyor_browser in {tmux_lines!r}',
            )

            listed = dh.get('/api/terms', jar).json()['sessions']
            match = next(x for x in listed if x['id'] == s['id'])
            self.assertEqual(match.get('browserUrl'), url)

            r_kill = dh.post('/api/terms/kill', {'sessionId': s['id']}, jar)
            self.assertEqual(r_kill.status, 200, r_kill.text)
            self.assertEqual(released, [s['id']])

            # Failed new-session releases the reservation instead of leaking it.
            real_run = ds.term_tmux_run

            def fail_new_session(*args, **kw):
                if args and args[0] == 'new-session':
                    return subprocess.CompletedProcess(['tmux'], 1, '', 'boom\n')
                return real_run(*args, **kw)

            with mock.patch.object(ds, 'term_tmux_run', side_effect=fail_new_session):
                r_fail = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
            self.assertEqual(r_fail.status, 502)
            self.assertEqual(len(reserved), 2)
            self.assertEqual(len(released), 2)
            self.assertEqual(released[-1], reserved[-1][0])

            # When reservation returns None (no daemon/binary), terminal creation still succeeds.
            with mock.patch.object(ds._term_browser, 'reserve_local_browser', return_value=None):
                r_none = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
            self.assertEqual(r_none.status, 201, r_none.text)
            self.assertNotIn('browserUrl', r_none.json())

    def test_remote_terminal_reserves_on_remote_host_and_releases_on_failure_or_kill(self):
        # Bug (#4665): remote shell-host creation did not reserve on the remote host, omitted -e injection
        # or @conveyor_browser, or failed to release reservations on kill/new-session error.
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        base = fixture_dir(self.addCleanup, 'ctb.', 24)
        sock_dir = fixture_dir(self.addCleanup, 'ctrs.', 24)
        remote_sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(sock_dir, 'term.conf')
        remote_cwd = os.path.join(base, 'remote-api')
        os.makedirs(remote_cwd)
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n', mode=0o600)
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        res = subprocess.run([REAL_TMUX, '-S', remote_sock, '-f', cfg, 'start-server'],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.addCleanup(
            lambda: subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'kill-server'],
                                   env=env, capture_output=True, check=False)
        )

        dh.write(
            os.path.join(dh.M, 'conveyor', 'host.json'),
            json.dumps({
                'host': 'buildbox',
                'ssh': 'ops@buildbox.example.com',
                'main': remote_cwd,
                'records': [
                    {'repo': 'old-pinned', 'main': os.path.join(base, 'old-pinned')},
                    {'repo': 'api', 'main': remote_cwd},
                ],
            }),
        )
        local_sock_dir = fixture_dir(self.addCleanup, 'ctls.', 24)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(_unlock_local(jar).status, 200)

        ssh_log = os.path.join(base, 'ssh.log')
        stub = f'''#!/usr/bin/env python3
import os, subprocess, sys
argv = sys.argv[1:]
i = argv.index('--') + 1
cmd = ' '.join(argv[i + 1:])
with open({ssh_log!r}, 'a', encoding='utf-8') as f:
    f.write(cmd + '\\n')
env = dict(os.environ)
env.pop('TMUX', None)
env['CONVEYOR_TERM_SOCKET'] = {remote_sock!r}
sys.exit(subprocess.call(['sh', '-c', cmd], env=env))
'''
        dh.write(os.path.join(dh.BIN, 'ssh'), stub, mode=0o755)

        url = 'http://127.0.0.1:20456'
        remote_res = []
        remote_rel = []

        def fake_r_reserve(target, r_sock, sid, repo, cwd, engine=None):
            remote_res.append((target, r_sock, sid, repo, cwd, engine))
            return url

        def fake_r_release(target, r_sock, sid, cwd, engine=None):
            remote_rel.append((target, r_sock, sid, cwd, engine))
            return True

        with mock.patch.dict(os.environ, CONVEYOR_TERM_SOCKET_DIR=local_sock_dir), \
                mock.patch.object(ds._term_browser, 'reserve_remote_browser', side_effect=fake_r_reserve), \
                mock.patch.object(ds._term_browser, 'release_remote_browser', side_effect=fake_r_release), \
                mock.patch.object(ds._term_browser, 'reserve_local_browser', side_effect=AssertionError('must not reserve locally')):
            r = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar)
            self.assertEqual(r.status, 201, r.text)
            s = r.json()
            raw_sid = s['id'][len(ds.TERM_HOST_SESSION_PREFIX):]
            self.assertEqual(s.get('browserUrl'), url)
            self.assertEqual(
                remote_res,
                [('ops@buildbox.example.com', remote_sock, raw_sid, 'api', remote_cwd, remote_cwd)],
            )

            cmds = dh.lines(ssh_log)
            self.assertTrue(
                any(
                    f'-e CB_BROWSER_URL={url} -e PLAYWRIGHT_MCP_CDP_ENDPOINT={url} -s {raw_sid} -c ' in c
                    and f'@conveyor_browser {url}' in c
                    for c in cmds
                ),
                f'expected remote -e env injection before -s/-c and @conveyor_browser in {cmds!r}',
            )

            listed = dh.get('/api/terms', jar).json()['sessions']
            match = next(x for x in listed if x['id'] == s['id'])
            self.assertEqual(match.get('browserUrl'), url)

            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': s['id']}, jar).status, 200)
            self.assertEqual(len(remote_rel), 1)
            self.assertEqual(remote_rel[0][2], raw_sid)
            # Bug (E6, #4665): kill must not pass records[0]'s path (which may be pinned to an old checkout).
            self.assertEqual(remote_rel[0][3], '')

            real_host_run = ds._term_host.term_tmux_host_run

            def fail_remote_new(target, r_sock, args, *a, **kw):
                if args and args[0] == 'new-session':
                    return subprocess.CompletedProcess(['ssh'], 1, '', 'tmux boom\n')
                return real_host_run(target, r_sock, args, *a, **kw)

            with mock.patch.object(ds._term_host, 'term_tmux_host_run', side_effect=fail_remote_new):
                r_fail = dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'api'}, jar)
            self.assertEqual(r_fail.status, 502)
            self.assertEqual(len(remote_res), 2)
            self.assertEqual(len(remote_rel), 2)
            self.assertEqual(remote_rel[-1][2], remote_res[-1][2])

    def test_prune_releases_dead_local_and_remote_browsers(self):
        # Bug (E8, #4665): POST /api/terms/prune killed dead sessions without releasing their browser reservations,
        # leaving profile slots leased until the daemon's periodic reap loop ran.
        self._start_tmux_fixture()
        self._setup_local_host()
        dh.write(
            os.path.join(dh.M, 'conveyor', 'host.json'),
            json.dumps({
                'host': 'buildbox',
                'ssh': 'ops@buildbox.example.com',
                'main': os.path.join(dh.M, 'project-repo'),
                'records': [{'repo': 'api', 'main': '/srv/api'}],
            }),
        )
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(_unlock_local(jar).status, 200)

        local_rel = []
        remote_rel = []

        def fake_local_tmux(*args, **_kw):
            if args and args[0] == 'list-panes':
                sid = args[args.index('-t') + 1].lstrip('=')
                dead = '1' if sid == 'ct-dead' else '0'
                return subprocess.CompletedProcess(['tmux'], 0, f'{sid}\t{dead}\n', '')
            return subprocess.CompletedProcess(['tmux'], 0, '', '')

        def fake_remote_tmux(_target, _sock, args, **_kw):
            if args and args[0] == 'list-panes':
                sid = args[args.index('-t') + 1].lstrip('=')
                dead = '1' if sid == 'ct-rdead' else '0'
                return subprocess.CompletedProcess(['ssh'], 0, f'{sid}\t{dead}\n', '')
            return subprocess.CompletedProcess(['ssh'], 0, '', '')

        with mock.patch.object(ds, 'term_tmux_run', side_effect=fake_local_tmux), \
                mock.patch.object(ds._term_host, 'term_tmux_host_run', side_effect=fake_remote_tmux), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/run/r.sock'), \
                mock.patch.object(ds._term_browser, 'release_local_browser',
                                  side_effect=lambda sid: local_rel.append(sid) or True), \
                mock.patch.object(ds._term_browser, 'release_remote_browser',
                                  side_effect=lambda *a: remote_rel.append(a) or True):
            r = dh.post(
                '/api/terms/prune',
                {'sessionIds': ['ct-dead', 'ct-live', 'host-ct-rdead', 'host-ct-rlive']},
                jar,
            )
        self.assertEqual(r.status, 200, r.text)
        body = r.json()
        self.assertEqual(body['killed'], ['ct-dead', 'host-ct-rdead'])
        self.assertEqual(local_rel, ['ct-dead'])
        self.assertEqual(
            remote_rel,
            [('ops@buildbox.example.com', '/run/r.sock', 'ct-rdead', '', os.path.join(dh.M, 'project-repo'))],
        )


if __name__ == '__main__':
    unittest.main()
