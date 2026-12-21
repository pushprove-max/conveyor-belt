# SPDX-License-Identifier: Apache-2.0
"""Foreman terminal launcher tests (dashboard_server_term_foreman.py): strict git remote identity matching,
directory ownership verification, grouped Foreman resolution, official `foreman --cli <cli>` launch inside
conveyor-term tmux, external-terminal detection, and RESTART_FILES tracking."""
import fcntl
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds

REAL_TMUX = shutil.which('tmux')


def unlock_local(jar):
    return dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)


def init_git_repo(path, remote_url, remote_name='origin', with_pack=True, with_conveyor=False):
    os.makedirs(path, exist_ok=True)
    subprocess.run(['git', 'init', '-q', path], check=True)
    if remote_url:
        subprocess.run(['git', '-C', path, 'remote', 'add', remote_name, remote_url], check=True)
    if with_pack:
        pack = {'remote': remote_name} if remote_name != 'origin' else {}
        dh.write(os.path.join(path, '.conveyor', 'project.json'), json.dumps(pack))
    if with_conveyor:
        dh.write(os.path.join(path, 'conveyor', 'conveyor.sh'), '#!/usr/bin/env bash\nread -r _ || true\n', mode=0o755)
    return path


class TerminalForemanLauncher(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _start_tmux_fixture(self):
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        sock_dir = tempfile.mkdtemp(prefix='ctf.')
        os.chmod(sock_dir, 0o700)
        sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(sock_dir, 'term.conf')
        log = os.path.join(sock_dir, 'tmux.log')
        wrap = os.path.join(sock_dir, 'tmux-wrap')
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n', mode=0o600)
        dh.write(
            wrap,
            '#!/usr/bin/env bash\n'
            f'printf "TMUX=%s\\t" "${{TMUX-<unset>}}" >> "{log}"\n'
            f'printf "%s\\n" "$*" >> "{log}"\n'
            f'exec "{REAL_TMUX}" "$@"\n',
            mode=0o755,
        )
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        res = subprocess.run([REAL_TMUX, '-S', sock, '-f', cfg, 'start-server'],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'tmux start-server failed: {res.stderr!r}')
        saved = {k: os.environ.get(k) for k in ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_TMUX_BIN')}
        os.environ['CONVEYOR_TERM_SOCKET_DIR'] = sock_dir
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ['CONVEYOR_TERM_TMUX_BIN'] = wrap

        def cleanup():
            subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'],
                           env=env, capture_output=True, check=False)
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            shutil.rmtree(sock_dir, ignore_errors=True)

        self.addCleanup(cleanup)
        return sock_dir, sock, log

    def test_parse_git_remote_requires_exact_host_owner_and_name(self):
        # Bug: basename-only matching conflated evil/app or gitlab.example.com/org/app with github.com/org/app.
        parse = ds._term_local_checkout_mod().parse_git_remote
        self.assertEqual(parse('git@github.com:Org/App.git'), ('github.com', 'org', 'app'))
        self.assertEqual(parse('https://github.com/Org/App.git'), ('github.com', 'org', 'app'))
        self.assertEqual(parse('https://github.com:443/org/app/'), ('github.com', 'org', 'app'))
        self.assertEqual(parse('ssh://git@github.com:22/org/app.git'), ('github.com', 'org', 'app'))
        self.assertEqual(parse('ssh://git@gitlab.example.com:2222/org/app.git'), ('gitlab.example.com:2222', 'org', 'app'))
        self.assertNotEqual(parse('https://github.com/evil/app.git'), parse('https://github.com/org/app.git'))
        self.assertNotEqual(parse('https://gitlab.example.com/org/app.git'), parse('https://github.com/org/app.git'))
        for bad in ('', '/tmp/app', '../app', '~/app', 'file:///tmp/app.git', 'https://github.com/app',
                    'https://github.com/org/../app.git', 'https://github.com/org/app.git?x=1',
                    'https://github.com:notport/org/app.git'):
            self.assertIsNone(parse(bad), f'must reject invalid remote {bad!r}')

    def test_foreman_cli_validation_and_grouped_checkout_launch(self):
        # Bug: POST /api/terms refused kind=foreman, accepted invalid clis, failed to resolve a group's first project,
        # or did not launch the official `foreman --cli <cli>` command inside conveyor-term tmux.
        _, _, log = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'api-repo'), 'git@github.com:org/api.git', with_conveyor=True)
        web = init_git_repo(os.path.join(dh.M, 'web-repo'), 'git@github.com:org/web.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [
                {'repo': 'api', 'main': api},
                {'repo': 'web', 'main': web},
            ],
            'foreman': {'groups': [['api', 'web']]},
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for bad in (
            {'kind': 'foreman', 'repo': 'api'},
            {'kind': 'foreman', 'repo': 'api', 'cli': 'bash'},
            {'kind': 'foreman', 'repo': 'api', 'cli': 'claude', 'extra': '1'},
            {'kind': 'foreman', 'repo': '../bad', 'cli': 'claude'},
            {'kind': 'shell-local', 'repo': 'api', 'cli': 'claude'},
        ):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')

        # Requesting the group's secondary project ('web') resolves to first project ('api').
        r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'web', 'cli': 'codex'}, jar)
        self.assertEqual((r.status, r.headers.get('Cache-Control')), (201, 'no-store'))
        sess = r.json()
        self.assertEqual(sess['kind'], 'foreman')
        self.assertEqual(sess['repo'], 'api')
        self.assertEqual(sess['cli'], 'codex')
        self.assertEqual(sess['group'], True)
        self.assertEqual(sess['projects'], ['api', 'web'])
        self.assertEqual(sess['external'], False)
        self.assertEqual(sess['label'], 'api foreman (codex)')

        tmux_lines = dh.lines(log)
        launch_line = next((ln for ln in tmux_lines if f'-s {sess["id"]} -c {os.path.realpath(api)}' in ln), '')
        self.assertTrue(launch_line, f'expected tmux new-session in {os.path.realpath(api)}: {tmux_lines!r}')
        self.assertIn('foreman --cli codex', launch_line)
        self.assertIn(os.path.join(ds.PLUGIN_ROOT, 'conveyor', 'conveyor.sh'), launch_line)
        self.assertNotIn(os.path.join(os.path.realpath(api), 'conveyor', 'conveyor.sh'), launch_line)
        self.assertIn('@conveyor_kind foreman', launch_line)
        self.assertIn('@conveyor_repo api', launch_line)
        self.assertIn('@conveyor_cli codex', launch_line)

        listed = dh.get('/api/terms', jar).json()
        self.assertEqual(len(listed['sessions']), 1)
        self.assertEqual(listed['sessions'][0]['cli'], 'codex')
        self.assertEqual(listed['foremen'], [{
            'repo': 'api',
            'projects': ['api', 'web'],
            'group': True,
            'external': False,
            'managed': True,
            'sessionId': sess['id'],
        }])
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

    def test_foreman_rejects_symlink_wrong_owner_and_basename_only_remote_collisions(self):
        # Bug: resolving a Foreman checkout by URL basename or accepting a symlink/wrong-owner directory allowed
        # launching in an attacker's or wrong project's repository.
        self._start_tmux_fixture()
        parent = os.path.dirname(dh.M)
        evil = init_git_repo(os.path.join(parent, 'a-evil-app'), 'https://github.com/evil/app.git', with_conveyor=True)
        other_host = init_git_repo(os.path.join(parent, 'b-other-app'), 'https://gitlab.example.com/org/app.git', with_conveyor=True)
        good = init_git_repo(os.path.join(parent, 'c-good-app'), 'git@github.com:org/app.git', with_conveyor=True)
        symlink_app = os.path.join(parent, 'd-symlink-app')
        os.symlink(good, symlink_app)
        self.addCleanup(lambda: [shutil.rmtree(p, ignore_errors=True) for p in (evil, other_host, good)]
                        + ([os.unlink(symlink_app)] if os.path.islink(symlink_app) else []))

        # Single-machine symlink checkout must be refused.
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': symlink_app,
            'records': [{'repo': 'app', 'main': symlink_app}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        self.assertEqual(dh.post('/api/terms', {'kind': 'foreman', 'repo': 'app', 'cli': 'claude'}, jar).status, 409)

        # Wrong-owner directory must be refused.
        real_lstat = os.lstat
        with mock.patch.object(os, 'lstat', side_effect=lambda p: mock.Mock(
            st_mode=real_lstat(p).st_mode, st_uid=os.getuid() + 1 if p == good else real_lstat(p).st_uid
        )):
            self.assertIsNone(ds._term_local_checkout_mod().owned_main_checkout(good))

        # SSH build-host mode: evil/app and gitlab.example.com/org/app sort before good (github.com/org/app)
        # and share basename "app"; exact remote verification must pick good only.
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildhost',
            'ssh': 'buildhost',
            'main': '/remote/app',
            'records': [{'repo': 'app', 'main': '/remote/app'}],
        }))
        orig_run = ds.run_script

        def fake_ssh(args, timeout, env=None, stdin=None):
            if args and args[0] == 'ssh':
                return subprocess.CompletedProcess(args, 0, 'https://github.com/org/app.git\n', '')
            return orig_run(args, timeout, env=env, stdin=stdin)

        with mock.patch.object(ds, 'run_script', side_effect=fake_ssh):
            resolved = ds._term_resolve_foreman_checkout('app')
        self.assertEqual(resolved['cwd'], os.path.realpath(good))

        # When SSH cannot read the remote identity, refuse rather than falling back to basename matching.
        def fail_ssh(args, timeout, env=None, stdin=None):
            if args and args[0] == 'ssh':
                return subprocess.CompletedProcess(args, 1, '', 'unreachable')
            return orig_run(args, timeout, env=env, stdin=stdin)

        with mock.patch.object(ds, 'run_script', side_effect=fail_ssh), self.assertRaises(ds.Refused) as ctx:
            ds._term_resolve_foreman_checkout('app')
        self.assertEqual(ctx.exception.code, 409)

    def test_external_foreman_detection_and_restart_files(self):
        # Bug: live external Foreman (lock file or waiter.pid) was not reported as external: true, or a dead mark /
        # managed conveyor-term session was falsely flagged as external.
        _, _, _ = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'ext-api'), 'git@github.com:org/ext-api.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'ext-api', 'main': api}],
        }))
        fd = os.path.join(api, 'conveyor', 'state', 'foreman')
        os.makedirs(fd, exist_ok=True)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        # Case 1: live terminal Foreman lock (fm-codex-<32hex>.lock held exclusively).
        sid = 'fm-codex-' + 'a' * 32
        dh.write(os.path.join(fd, 'session'), f'{sid} 2026-12-18T12:00:00Z\n')
        lock_path = os.path.join(fd, f'{sid}.lock')
        with open(lock_path, 'wb') as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                got = dh.get('/api/terms', jar).json()
                self.assertEqual(got['foremen'][0]['external'], True)
                self.assertEqual(got['foremen'][0]['managed'], False)

                # Non-takeover launch refuses with 409 and spawns no session while an external Foreman holds the lock.
                r_ref = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'ext-api', 'cli': 'claude'}, jar)
                self.assertEqual(r_ref.status, 409)
                got_ref = dh.get('/api/terms', jar).json()
                self.assertEqual(got_ref['sessions'], [])
                self.assertEqual(got_ref['foremen'][0]['managed'], False)
                self.assertEqual(got_ref['foremen'][0]['external'], True)

                # Explicit takeover launches inside conveyor-term with external: true and takeover: true.
                r_new = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'ext-api', 'cli': 'claude', 'takeover': True}, jar)
                self.assertEqual(r_new.status, 201)
                self.assertEqual(r_new.json()['external'], True)
                self.assertEqual(r_new.json()['takeover'], True)
                after = dh.get('/api/terms', jar).json()
                self.assertEqual(after['foremen'][0]['managed'], True)
                self.assertEqual(after['foremen'][0]['external'], False)
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r_new.json()['id']}, jar).status, 200)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)

        # Released lock is no longer external.
        self.assertEqual(dh.get('/api/terms', jar).json()['foremen'][0]['external'], False)

        # Case 2: delegate to engine start.running() — a reused non-waiter PID is rejected, while a real waiter.sh
        # process is detected as external (E1).
        claude_sid = '11111111-2222-3333-4444-555555555555'
        dh.write(os.path.join(fd, 'session'), f'{claude_sid} 2026-12-18T12:00:00Z\n')
        dh.write(os.path.join(fd, 'waiter.pid'), f'{os.getpid()} deadbeef {os.getpid()} {claude_sid}\n')
        self.assertEqual(dh.get('/api/terms', jar).json()['foremen'][0]['external'], False)
        fake_waiter = subprocess.Popen(
            [sys.executable, '-c', 'import time; time.sleep(60)', '/tmp/test/conveyor/foreman/waiter.sh'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.addCleanup(lambda: (fake_waiter.poll() is None and fake_waiter.terminate(), fake_waiter.wait()))
        dh.write(os.path.join(fd, 'waiter.pid'), f'{fake_waiter.pid} deadbeef {os.getpid()} {claude_sid}\n')
        self.assertEqual(dh.get('/api/terms', jar).json()['foremen'][0]['external'], True)
        dh.write(os.path.join(fd, 'waiter.pid'), f'999999 deadbeef 999999 {claude_sid}\n')
        self.assertEqual(dh.get('/api/terms', jar).json()['foremen'][0]['external'], False)

    def test_external_foreman_stale_claude_transcript_and_restart_files(self):
        # Bug (E1): a Claude Foreman whose transcript is older than GONE (86400 s) is gone to the engine, but the old
        # copied holder check still reported external: true.
        self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'ext-stale'), 'git@github.com:org/ext-stale.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'ext-stale', 'main': api}],
        }))
        fd = os.path.join(api, 'conveyor', 'state', 'foreman')
        os.makedirs(fd, exist_ok=True)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        claude_sid = '11111111-2222-3333-4444-555555555555'
        dh.write(os.path.join(fd, 'session'), f'{claude_sid} 2026-12-18T12:00:00Z\n')
        cc_dir = os.path.join(dh.M, 'claude-cfg')
        proj_dir = os.path.join(cc_dir, 'projects', 'ext-stale')
        os.makedirs(proj_dir, exist_ok=True)
        dh.write(os.path.join(cc_dir, 'sessions', f'{os.getpid()}.json'),
                 json.dumps({'sessionId': claude_sid, 'pid': os.getpid()}))
        transcript = os.path.join(proj_dir, f'{claude_sid}.jsonl')
        dh.write(transcript, '{}\n')
        saved_cc = os.environ.get('CLAUDE_CONFIG_DIR')
        os.environ['CLAUDE_CONFIG_DIR'] = cc_dir
        self.addCleanup(lambda: os.environ.pop('CLAUDE_CONFIG_DIR', None) if saved_cc is None
                        else os.environ.__setitem__('CLAUDE_CONFIG_DIR', saved_cc))
        self.assertEqual(dh.get('/api/terms', jar).json()['foremen'][0]['external'], True)
        old_t = os.path.getmtime(transcript) - 86401
        os.utime(transcript, (old_t, old_t))
        self.assertEqual(dh.get('/api/terms', jar).json()['foremen'][0]['external'], False)

        # Verify RESTART_FILES includes the new Foreman terminal server part.
        svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn('.claude/scripts/dashboard_server_term_foreman.py', set(res.stdout.splitlines()))

    def test_ssh_mode_detects_local_external_foreman_and_symlink_pack_returns_none(self):
        # Bug (E2): with an ssh target in host.json, GET /api/terms ignored the local checkout's Foreman folder and
        # reported external: false.
        # Bug (E4): _term_read_json_nofollow called os.open outside its try, leaking ELOOP on a symlinked project.json.
        self._start_tmux_fixture()
        parent = os.path.dirname(dh.M)
        local_app = init_git_repo(os.path.join(parent, 'ssh-local-app'), 'git@github.com:org/sshapp.git',
                                  with_conveyor=True)
        self.addCleanup(lambda: shutil.rmtree(local_app, ignore_errors=True))
        xdg = os.path.join(dh.M, 'xdg')
        fd = os.path.join(local_app, 'conveyor', 'state', 'foreman')
        os.makedirs(fd, exist_ok=True)
        dh.write(os.path.join(xdg, 'conveyor', 'foremen'), f'{fd}\n')
        saved_xdg = os.environ.get('XDG_DATA_HOME')
        os.environ['XDG_DATA_HOME'] = xdg
        self.addCleanup(lambda: os.environ.pop('XDG_DATA_HOME', None) if saved_xdg is None
                        else os.environ.__setitem__('XDG_DATA_HOME', saved_xdg))

        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildhost',
            'ssh': 'buildhost',
            'main': '/remote/sshapp',
            'records': [{'repo': 'sshapp', 'main': '/remote/sshapp'}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        sid = 'fm-codex-' + 'b' * 32
        dh.write(os.path.join(fd, 'session'), f'{sid} 2026-12-18T12:00:00Z\n')
        lock_path = os.path.join(fd, f'{sid}.lock')
        with open(lock_path, 'wb') as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                got = dh.get('/api/terms', jar).json()
                self.assertEqual(got['foremen'][0]['repo'], 'sshapp')
                self.assertEqual(got['foremen'][0]['external'], True)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)

        # Symlinked .conveyor/project.json must return None rather than raising ELOOP.
        pack = os.path.join(local_app, '.conveyor', 'project.json')
        target = os.path.join(local_app, '.conveyor', 'real.json')
        os.replace(pack, target)
        os.symlink(target, pack)
        self.assertIsNone(ds._term_read_json_nofollow(pack))
        self.assertIsNone(ds._term_local_checkout_mod().checkout_remote(local_app))

    def test_invalid_foreman_groups_refused_in_get_and_post(self):
        # Bug (F2, #3710 follow-up): malformed or duplicate foreman.groups silently fell back to [], reporting
        # group: false rows with no error on GET /api/terms and launching a failing Foreman on POST /api/terms.
        self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'grp-api'), 'git@github.com:org/grp-api.git', with_conveyor=True)
        web = init_git_repo(os.path.join(dh.M, 'grp-web'), 'git@github.com:org/grp-web.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for bad_groups in ([['api', 'web'], ['web']], 'bad', ['api'], [['api', 1]]):
            dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
                'host': short_host,
                'main': api,
                'records': [
                    {'repo': 'api', 'main': api},
                    {'repo': 'web', 'main': web},
                ],
                'foreman': {'groups': bad_groups},
            }))
            r_get = dh.get('/api/terms', jar)
            self.assertEqual(r_get.status, 200)
            body = r_get.json()
            self.assertEqual(body['foremen'], [], f'must not list ungrouped rows for {bad_groups!r}: {body!r}')
            self.assertIn('foreman.groups', body.get('foremenError', ''), f'missing foremenError for {bad_groups!r}')
            self.assertEqual(body['sessions'], [])

            r_post = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'api', 'cli': 'claude'}, jar)
            self.assertEqual(r_post.status, 503, f'must refuse launch for {bad_groups!r}: {r_post.text!r}')
            self.assertIn('foreman.groups', r_post.text)
            self.assertEqual(dh.get('/api/terms', jar).json()['sessions'], [])

        # null and false remain valid "no groups" values matching pylib/foreman/common.py and foreman/lib.sh.
        for empty_groups in (None, False):
            dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
                'host': short_host,
                'main': api,
                'records': [
                    {'repo': 'api', 'main': api},
                    {'repo': 'web', 'main': web},
                ],
                'foreman': {'groups': empty_groups},
            }))
            body = dh.get('/api/terms', jar).json()
            self.assertNotIn('foremenError', body)
            self.assertEqual([f['repo'] for f in body['foremen']], ['api', 'web'])

    def test_foreman_takeover_validation_and_env_signaling(self):
        # Bug: POST /api/terms rejected takeover: true, accepted non-boolean/non-foreman takeover, or omitted
        # CONVEYOR_FOREMAN_TAKEOVER=1 when launching the Foreman for claim handoff.
        _, _, log = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'to-api'), 'git@github.com:org/to-api.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'to-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for bad in (
            {'kind': 'foreman', 'repo': 'to-api', 'cli': 'claude', 'takeover': 'yes'},
            {'kind': 'foreman', 'repo': 'to-api', 'cli': 'claude', 'takeover': 1},
            {'kind': 'foreman', 'repo': 'to-api', 'cli': 'claude', 'takeover': True, 'extra': '1'},
            {'kind': 'shell-local', 'repo': 'to-api', 'takeover': True},
        ):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')

        r_plain = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'to-api', 'cli': 'codex', 'takeover': False}, jar)
        self.assertEqual(r_plain.status, 201)
        s_plain = r_plain.json()
        self.assertNotIn('takeover', s_plain)
        plain_line = next((ln for ln in dh.lines(log) if f'-s {s_plain["id"]} ' in ln), '')
        self.assertTrue(plain_line)
        self.assertNotIn('CONVEYOR_FOREMAN_TAKEOVER=1', plain_line)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': s_plain['id']}, jar).status, 200)

        r_to = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'to-api', 'cli': 'codex', 'takeover': True}, jar)
        self.assertEqual(r_to.status, 201)
        s_to = r_to.json()
        self.assertEqual(s_to['takeover'], True)
        to_line = next((ln for ln in dh.lines(log) if f'-s {s_to["id"]} ' in ln), '')
        self.assertTrue(to_line)
        self.assertIn('CONVEYOR_FOREMAN_TAKEOVER=1', to_line)
        self.assertIn('foreman --cli codex', to_line)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': s_to['id']}, jar).status, 200)

    def test_dead_foreman_session_does_not_hide_external_foreman(self):
        # Bug (E1): with remain-on-exit on, a dead Foreman pane stayed in conveyor-term and caused
        # term_foreman_statuses() and term_foreman_external() to report managed: true / external: false.
        _, sock, _ = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'dead-fm-api'), 'git@github.com:org/dead-fm-api.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'dead-fm-api', 'main': api}],
        }))
        fd = os.path.join(api, 'conveyor', 'state', 'foreman')
        os.makedirs(fd, exist_ok=True)
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}

        def tmux_ok(*args, timeout=None):
            res = subprocess.run([REAL_TMUX, '-N', '-S', sock, *args], env=env, capture_output=True, text=True,
                                 check=False, timeout=timeout)
            self.assertEqual(res.returncode, 0, res.stderr)
            return res

        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        tmux_ok('set-option', '-gw', 'remain-on-exit', 'on')
        r_old = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'dead-fm-api', 'cli': 'claude'}, jar)
        self.assertEqual(r_old.status, 201)
        old_id = r_old.json()['id']
        tmux_ok('wait-for', '-L', 'dead-fm')
        tmux_ok('set-hook', '-t', f'={old_id}:', 'pane-died', 'wait-for -U dead-fm')
        tmux_ok('respawn-pane', '-k', '-t', f'={old_id}:', 'false')
        tmux_ok('wait-for', '-L', 'dead-fm', timeout=5)
        tmux_ok('wait-for', '-U', 'dead-fm')
        tmux_ok('set-hook', '-u', '-t', f'={old_id}:', 'pane-died')

        sid = 'fm-codex-' + 'b' * 32
        dh.write(os.path.join(fd, 'session'), f'{sid} 2026-12-18T12:00:00Z\n')
        lock_path = os.path.join(fd, f'{sid}.lock')
        with open(lock_path, 'wb') as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                got = dh.get('/api/terms', jar).json()
                dead_sess = next((s for s in got['sessions'] if s['id'] == old_id), None)
                self.assertIsNotNone(dead_sess)
                self.assertEqual(dead_sess['dead'], True)
                fm = got['foremen'][0]
                self.assertEqual((fm['managed'], fm['external'], fm['sessionId']), (False, True, None))

                r_ref = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'dead-fm-api', 'cli': 'codex', 'takeover': False}, jar)
                self.assertEqual(r_ref.status, 409)
                self.assertEqual([s['id'] for s in dh.get('/api/terms', jar).json()['sessions']], [old_id])

                r_new = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'dead-fm-api', 'cli': 'codex', 'takeover': True}, jar)
                self.assertEqual(r_new.status, 201)
                self.assertEqual(r_new.json()['external'], True)
                self.assertEqual(r_new.json()['takeover'], True)
                after = dh.get('/api/terms', jar).json()['foremen'][0]
                self.assertEqual((after['managed'], after['external'], after['sessionId']),
                                 (True, False, r_new.json()['id']))
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r_new.json()['id']}, jar).status, 200)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)

    def test_attach_command_quoting_and_session_metadata(self):
        # Bug: GET /api/terms and POST /api/terms omitted attachCommand or failed to single-quote socket paths and
        # session names with spaces, single quotes, or shell metacharacters.
        _, sock, _ = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'att-api'), 'git@github.com:org/att-api.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'att-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        quoted = ds.term_attach_command("/tmp/it's $HOME $(id);a/tmux.sock", 'ct-0123456789ab')
        self.assertEqual(
            quoted,
            "env -u TMUX tmux -N -S '/tmp/it'\"'\"'s $HOME $(id);a/tmux.sock' attach-session -t '=ct-0123456789ab'",
        )
        for bad_sock, bad_sid in (
            ('relative/tmux.sock', 'ct-1'),
            ('/tmp/bad\nsock', 'ct-1'),
            ('/tmp/tmux.sock', '../bad'),
            ('/tmp/tmux.sock', 'ct;id'),
        ):
            self.assertIsNone(ds.term_attach_command(bad_sock, bad_sid))

        r_new = dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'att-api'}, jar)
        self.assertEqual(r_new.status, 201)
        sess = r_new.json()
        want = f"env -u TMUX tmux -N -S '{sock}' attach-session -t '={sess['id']}'"
        self.assertEqual(sess['attachCommand'], want)

        listed = dh.get('/api/terms', jar).json()['sessions']
        self.assertEqual(len(listed), 1)
        self.assertEqual(listed[0]['attachCommand'], want)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

    def test_foreman_dir_for_matches_common_init_state_dir_rule(self):
        # Bug (#3758): _term_foreman_dir_for() compared against hostfile.sh's hostMain (board_main() fallback)
        # instead of paths.sh's owner (raw.main // raw.records[0].main // null), missing stateDir on non-hostMain
        # projects and falsely assigning stateDir to board_main().
        api = init_git_repo(os.path.join(dh.M, 'sd-api'), 'git@github.com:org/sd-api.git', with_conveyor=True)
        web = init_git_repo(os.path.join(dh.M, 'sd-web'), 'git@github.com:org/sd-web.git', with_conveyor=True)
        state_dir = os.path.join(dh.M, 'shared-state')
        api_link = os.path.join(dh.M, 'sd-api-link')
        os.symlink(api, api_link)
        short_host = socket.gethostname().split('.')[0]

        # No top-level main: records[0].main (api) owns stateDir even when board_main() is dh.M; web keeps its own.
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'stateDir': state_dir,
            'records': [{'repo': 'sd-api', 'main': api}, {'repo': 'sd-web', 'main': web}],
        }))
        meta = ds._term_host_meta()
        self.assertEqual(ds._term_foreman_dir_for(api, meta), os.path.join(state_dir, 'foreman'))
        self.assertEqual(ds._term_foreman_dir_for(web, meta), os.path.join(web, 'conveyor', 'state', 'foreman'))
        self.assertEqual(ds._term_foreman_dir_for(dh.M, meta), os.path.join(dh.M, 'conveyor', 'state', 'foreman'))

        # Neither main nor records: stateDir applies to every checkout (paths.sh $o == null).
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'stateDir': state_dir,
        }))
        meta_none = ds._term_host_meta()
        self.assertEqual(ds._term_foreman_dir_for(api, meta_none), os.path.join(state_dir, 'foreman'))
        self.assertEqual(ds._term_foreman_dir_for(web, meta_none), os.path.join(state_dir, 'foreman'))

        # Explicit symlinked main matches realpath(api); empty string main matches no checkout (jq "" // ...).
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api_link,
            'stateDir': state_dir,
            'records': [{'repo': 'sd-api', 'main': api}, {'repo': 'sd-web', 'main': web}],
        }))
        meta_link = ds._term_host_meta()
        self.assertEqual(ds._term_foreman_dir_for(api, meta_link), os.path.join(state_dir, 'foreman'))
        self.assertEqual(ds._term_foreman_dir_for(web, meta_link), os.path.join(web, 'conveyor', 'state', 'foreman'))

        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': '',
            'stateDir': state_dir,
            'records': [{'repo': 'sd-api', 'main': api}],
        }))
        meta_empty = ds._term_host_meta()
        self.assertEqual(ds._term_foreman_dir_for(api, meta_empty), os.path.join(api, 'conveyor', 'state', 'foreman'))

        # Verify live external Foreman detection uses stateDir/foreman for non-hostMain records[0].
        fd = os.path.join(state_dir, 'foreman')
        os.makedirs(fd, exist_ok=True)
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'stateDir': state_dir,
            'records': [{'repo': 'sd-api', 'main': api}, {'repo': 'sd-web', 'main': web}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        sid = 'fm-codex-' + 'c' * 32
        dh.write(os.path.join(fd, 'session'), f'{sid} 2026-12-18T12:00:00Z\n')
        with open(os.path.join(fd, f'{sid}.lock'), 'wb') as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                foremen = {f['repo']: f for f in dh.get('/api/terms', jar).json()['foremen']}
                self.assertEqual(foremen['sd-api']['external'], True)
                self.assertEqual(foremen['sd-web']['external'], False)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)

    def test_local_foreman_dir_requires_ownership_and_unambiguous_full_remote_identity(self):
        # Bug (#3758): _term_local_foreman_dir() accepted symlinks/wrong-owner/non-git primary_main directories and
        # in SSH mode picked the first basename-only match even when distinct (host, owner, name) remotes collided.
        parent = os.path.dirname(dh.M)
        evil = init_git_repo(os.path.join(parent, 'l-a-evil-dup'), 'https://github.com/evil/dupapp.git', with_conveyor=True)
        other_host = init_git_repo(os.path.join(parent, 'l-b-other-dup'), 'https://gitlab.example.com/org/dupapp.git', with_conveyor=True)
        good = init_git_repo(os.path.join(parent, 'l-c-good-dup'), 'git@github.com:org/dupapp.git', with_conveyor=True)
        same_https = init_git_repo(os.path.join(parent, 'l-d-same-one'), 'https://github.com/org/oneapp.git', with_conveyor=True)
        same_ssh = init_git_repo(os.path.join(parent, 'l-e-same-one'), 'git@github.com:org/oneapp.git', with_conveyor=True)
        sym = os.path.join(parent, 'l-f-sym-dup')
        os.symlink(good, sym)
        plain_dir = os.path.join(parent, 'l-g-plain')
        os.makedirs(plain_dir, exist_ok=True)
        self.addCleanup(lambda: [shutil.rmtree(p, ignore_errors=True) for p in (evil, other_host, good, same_https, same_ssh, plain_dir)]
                        + ([os.unlink(sym)] if os.path.islink(sym) else []))

        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': sym,
            'records': [{'repo': 'dupapp', 'main': sym}],
        }))
        meta_local = ds._term_host_meta()
        # Symlink, non-git dir, and wrong-owner dir must all be refused.
        self.assertIsNone(ds._term_local_foreman_dir('dupapp', sym, meta_local))
        self.assertIsNone(ds._term_local_foreman_dir('dupapp', plain_dir, meta_local))
        real_lstat = os.lstat
        with mock.patch.object(os, 'lstat', side_effect=lambda p: mock.Mock(
            st_mode=real_lstat(p).st_mode, st_uid=os.getuid() + 1 if p == good else real_lstat(p).st_uid
        )):
            self.assertIsNone(ds._term_local_foreman_dir('dupapp', good, meta_local))

        # SSH mode with colliding (host, owner, name) remotes sharing basename 'dupapp' must refuse to guess.
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildhost',
            'ssh': 'buildhost',
            'main': '/remote/dupapp',
            'records': [
                {'repo': 'dupapp', 'main': '/remote/dupapp'},
                {'repo': 'oneapp', 'main': '/remote/oneapp'},
            ],
        }))
        meta_ssh = ds._term_host_meta()
        self.assertIsNone(ds._term_local_foreman_dir('dupapp', '/remote/dupapp', meta_ssh))
        # Multiple clones sharing the exact same canonical (host, owner, name) identity still resolve cleanly.
        self.assertEqual(
            ds._term_local_foreman_dir('oneapp', '/remote/oneapp', meta_ssh),
            os.path.join(os.path.realpath(same_https), 'conveyor', 'state', 'foreman'),
        )

    def test_foreman_new_recovery_flag(self):
        # Bug (#3776): /terminal had no --new recovery path on POST /api/terms to recover from a missing or
        # unrecoverable prior Foreman conversation.
        _, _, log = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'new-api'), 'git@github.com:org/new-api.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'new-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for bad in (
            {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': 'yes'},
            {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': 1},
            {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': None},
            {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': True, 'extra': 1},
            {'kind': 'shell-local', 'repo': 'new-api', 'new': True},
        ):
            self.assertEqual(dh.post('/api/terms', bad, jar).status, 400, f'should reject {bad!r}')

        r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': True}, jar)
        self.assertEqual(r.status, 201)
        sess = r.json()
        self.assertEqual(sess['new'], True)
        launch_line = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} ' in ln), '')
        self.assertIn('foreman --cli codex --new', launch_line)
        self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # External Foreman lock still refuses new: true without takeover: true; succeeds when both are true.
        fd = os.path.join(api, 'conveyor', 'state', 'foreman')
        os.makedirs(fd, exist_ok=True)
        sid = 'fm-codex-' + 'd' * 32
        dh.write(os.path.join(fd, 'session'), f'{sid} 2026-12-18T12:00:00Z\n')
        with open(os.path.join(fd, f'{sid}.lock'), 'wb') as lock_f:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                self.assertEqual(
                    dh.post('/api/terms', {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': True}, jar).status,
                    409,
                )
                r_both = dh.post(
                    '/api/terms',
                    {'kind': 'foreman', 'repo': 'new-api', 'cli': 'codex', 'new': True, 'takeover': True},
                    jar,
                )
                self.assertEqual(r_both.status, 201)
                both = r_both.json()
                self.assertEqual((both['new'], both['takeover'], both['external']), (True, True, True))
                both_line = next((ln for ln in dh.lines(log) if f'-s {both["id"]} ' in ln), '')
                self.assertIn('CONVEYOR_FOREMAN_TAKEOVER=1', both_line)
                self.assertIn('foreman --cli codex --new', both_line)
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': both['id']}, jar).status, 200)
            finally:
                fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)

    def test_foreman_permission_mode_validation_and_flags(self):
        # Bug (#3839): POST /api/terms ignored or rejected mode ('auto'|'yolo') on kind=foreman, passed invalid
        # modes, accepted mode='yolo' as a silent no-op on non-Claude Foremen (terminal.launch deny_all), or passed
        # -- / hook-bypass flags to Claude Foreman.
        _, _, log = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'mode-api'), 'git@github.com:org/mode-api.git', with_conveyor=True)
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'mode-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for bad_mode in (None, '', 'AUTO', 'yolo ', 'bypassPermissions', True, 0, [], {}):
            r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'mode-api', 'cli': 'claude', 'mode': bad_mode}, jar)
            self.assertEqual(r.status, 400, f'should reject foreman mode={bad_mode!r}')
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-local', 'repo': 'mode-api', 'mode': 'auto'}, jar).status, 400)
        self.assertEqual(dh.post('/api/terms', {'kind': 'shell-host', 'repo': 'mode-api', 'mode': 'yolo'}, jar).status, 400)

        # Claude Foreman: default omits -> auto; explicit auto/yolo appends --permission-mode without '--'.
        for req_mode, want_mode, want_flag in (
            (None, 'auto', '--permission-mode auto'),
            ('auto', 'auto', '--permission-mode auto'),
            ('yolo', 'yolo', '--permission-mode bypassPermissions'),
        ):
            body = {'kind': 'foreman', 'repo': 'mode-api', 'cli': 'claude'}
            if req_mode is not None:
                body['mode'] = req_mode
            r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 201, r.body)
            sess = r.json()
            self.assertEqual(sess['mode'], want_mode)
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} ' in ln), '')
            self.assertIn(f'foreman --cli claude {want_flag} ; set-option', launch)
            self.assertIn(f'@conveyor_mode {want_mode}', launch)
            self.assertNotIn(' -- --permission-mode', launch)
            self.assertNotIn('--dangerously-bypass-hook-trust', launch)
            self.assertNotIn('--bare', launch)
            listed = next(s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == sess['id'])
            self.assertEqual(listed['mode'], want_mode)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

        # Non-Claude Foreman CLIs use terminal.launch (deny_all) with no extra CLI args: accept auto, reject yolo.
        for cli in ('codex', 'opencode', 'antigravity'):
            r_yolo = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'mode-api', 'cli': cli, 'mode': 'yolo'}, jar)
            self.assertEqual(r_yolo.status, 400, f'should reject {cli}/yolo: {r_yolo.body!r}')
            self.assertIn(b'deny_all', r_yolo.body)
            r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'mode-api', 'cli': cli, 'mode': 'auto'}, jar)
            self.assertEqual(r.status, 201, f'{cli}/auto: {r.body!r}')
            sess = r.json()
            self.assertEqual(sess['mode'], 'auto')
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} ' in ln), '')
            self.assertIn(f'foreman --cli {cli} ; set-option', launch)
            self.assertIn('@conveyor_mode auto', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

    def test_foreman_model_validation_and_flags(self):
        # Bug (#3853): POST /api/terms rejected or dropped model for kind=foreman, did not pass --model <flag>
        # (with opencode: stripped for OpenCode) to foreman launch, or accepted disallowed/cross-CLI models.
        _, _, log = self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'model-api'), 'git@github.com:org/model-api.git', with_conveyor=True)
        dh.write(os.path.join(api, '.conveyor', 'project.json'), json.dumps({
            'models': {'allowed': {
                'claude': ['cl-1'],
                'codex': ['cx-rev-only'],
                'codex-builder': ['cx-build'],
                'opencode': ['opencode:p/m'],
                'antigravity': ['gem-1'],
            }},
        }))
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'model-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        conveyor_dir = os.path.join(ds.PLUGIN_ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        from pylib.foreman import antigravity as fm_agy
        from pylib.foreman import codex as fm_codex
        from pylib.foreman import main as fm_main
        from pylib.foreman import opencode as fm_oc

        # Selected model: verify server passes --model <flag> and handoff through main.launch + driver argv().
        driver_cls = {'codex': fm_codex.Codex, 'opencode': fm_oc.OpenCode, 'antigravity': fm_agy.Antigravity}
        for cli, model, flag_val, want_tail in (
            ('claude', 'cl-1', 'cl-1', '--model cl-1 --permission-mode auto'),
            ('codex', 'cx-build', 'cx-build', '--model cx-build'),
            ('opencode', 'opencode:p/m', 'p/m', '--model p/m'),
            ('antigravity', 'gem-1', 'gem-1', '--model gem-1'),
        ):
            r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'model-api', 'cli': cli, 'model': model}, jar)
            self.assertEqual(r.status, 201, f'{cli}/{model}: {r.body!r}')
            sess = r.json()
            self.assertEqual(sess['model'], model)
            launch = next((ln for ln in dh.lines(log) if f'-s {sess["id"]} ' in ln), '')
            self.assertIn(f'foreman --cli {cli} {want_tail} ; set-option', launch)
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': sess['id']}, jar).status, 200)

            # Verify the emitted foreman argv passes through main.launch() with the exact CLI --model flag.
            foreman_args = ['--cli', cli, '--model', flag_val]
            if cli == 'claude':
                foreman_args.extend(['--permission-mode', 'auto'])
                with mock.patch.object(fm_main, '_launch_ok', return_value='/usr/bin/claude'), \
                        mock.patch.object(fm_main, '_claude', return_value=0) as cl_mock, \
                        mock.patch.object(fm_main.run, 'out'):
                    self.assertEqual(fm_main.launch(foreman_args), 0)
                cl_mock.assert_called_once_with(['--model', 'cl-1', '--permission-mode', 'auto'], False)
            else:
                with mock.patch.object(fm_main, '_launch_ok', return_value=f'/usr/bin/{cli}'), \
                        mock.patch.object(fm_main, '_state', return_value=True), \
                        mock.patch.object(fm_main.terminal, 'launch', return_value=0) as tl_mock, \
                        mock.patch.object(fm_main.run, 'out'):
                    self.assertEqual(fm_main.launch(foreman_args), 0)
                tl_mock.assert_called_once_with(cli, f'/usr/bin/{cli}', False, model=flag_val)
                drv = driver_cls[cli](f'/usr/bin/{cli}', model=flag_val)
                argv = drv.argv(None)
                idx = argv.index('--model')
                self.assertEqual(argv[idx + 1], flag_val)

        # CLI default (omitted or empty model) launches with no --model flag anywhere.
        for cli in ('claude', 'codex', 'opencode', 'antigravity'):
            for body in (
                {'kind': 'foreman', 'repo': 'model-api', 'cli': cli},
                {'kind': 'foreman', 'repo': 'model-api', 'cli': cli, 'model': ''},
            ):
                r = dh.post('/api/terms', body, jar)
                self.assertEqual(r.status, 201, f'{cli}/{body!r}: {r.body!r}')
                launch = next((ln for ln in dh.lines(log) if f'-s {r.json()["id"]} ' in ln), '')
                self.assertNotIn('--model', launch)
                self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)
                if cli != 'claude':
                    self.assertNotIn('--model', driver_cls[cli](f'/usr/bin/{cli}').argv(None))

        # Disallowed, cross-CLI, reviewer-only, and malformed models return 400.
        for cli, bad_model in (
            ('claude', 'cx-build'),
            ('codex', 'cx-rev-only'),
            ('opencode', 'p/m'),
            ('antigravity', '-bad'),
            ('claude', None),
            ('claude', 123),
        ):
            r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'model-api', 'cli': cli, 'model': bad_model}, jar)
            self.assertEqual(r.status, 400, f'should reject {cli}/{bad_model!r}: {r.status} {r.body!r}')

        # main.launch() rejects empty, invalid, duplicate, non-Claude '='-form, and extra non-Claude flags alongside --model.
        for bad_args in (
            ['--cli', 'codex', '--model'],
            ['--cli', 'codex', '--model', ''],
            ['--cli', 'codex', '--model', '-flag'],
            ['--cli', 'codex', '--model', 'a', '--model', 'b'],
            ['--cli', 'codex', '--model=a'],
            ['--cli', 'codex', '--model', 'a', '--other'],
        ):
            with mock.patch('sys.stderr'), mock.patch.object(fm_main.run, 'out'):
                self.assertEqual(fm_main.launch(bad_args), 2, f'should reject {bad_args!r}')

    def test_claude_model_equals_passthrough(self):
        # Bug (E1): _parse_launch() rejected --model=<m> for Claude Foreman launches instead of passing it through
        # as an extra argument unchanged.
        conveyor_dir = os.path.join(ds.PLUGIN_ROOT, 'conveyor')
        if conveyor_dir not in sys.path:
            sys.path.insert(0, conveyor_dir)
        from pylib.foreman import main as fm_main
        with mock.patch.object(fm_main, '_launch_ok', return_value='/usr/bin/claude'), \
                mock.patch.object(fm_main, '_claude', return_value=0) as cl_eq_mock, \
                mock.patch.object(fm_main.run, 'out'):
            self.assertEqual(fm_main.launch(['--model=claude-sonnet-5-5']), 0)
        cl_eq_mock.assert_called_once_with(['--model=claude-sonnet-5-5'], False)

    def test_unreadable_pack_refuses_models0_fallback(self):
        # Bug (E2): when .conveyor/project.json exists but cannot be read (invalid JSON or symlink),
        # term_allowed_models() fell back to MODELS0 instead of refusing as the engine's modelsallowed() does.
        self._start_tmux_fixture()
        api = init_git_repo(os.path.join(dh.M, 'badpack-api'), 'git@github.com:org/badpack-api.git', with_conveyor=True)
        pack = os.path.join(api, '.conveyor', 'project.json')
        target = os.path.join(api, '.conveyor', 'real.json')
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': api,
            'records': [{'repo': 'badpack-api', 'main': api}],
        }))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)

        for label, prepare in (
            ('invalid-json', lambda: dh.write(pack, '{not json')),
            ('non-object-json', lambda: dh.write(pack, '[]')),
        ):
            with self.subTest(case=label):
                prepare()
                models = dh.get('/api/terms', jar).json()['models']
                r = dh.post('/api/terms', {'kind': 'foreman', 'repo': 'badpack-api', 'cli': 'claude',
                                           'model': 'claude-opus-5-5'}, jar)
                self.assertNotIn('badpack-api', models)
                self.assertEqual(r.status, 400, f'{label} should refuse MODELS0 fallback: {r.status} {r.body!r}')

        meta = ds._term_foreman._term_host_meta()
        os.remove(pack)
        self.assertIn('claude-opus-5-5', ds._term_foreman.term_allowed_models(api, meta)['claude'])
        dh.write(target, json.dumps({'models': {'allowed': {'claude': ['cl-1']}}}))
        os.symlink(target, pack)
        self.assertIsNone(ds._term_foreman.term_allowed_models(api, meta))


if __name__ == '__main__':
    unittest.main()
