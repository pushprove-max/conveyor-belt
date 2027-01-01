# SPDX-License-Identifier: Apache-2.0
"""Login PATH ordering tests for Fast lane and Research lane sessions launched in conveyor-term (#3880)."""
import json
import os
import select
import shutil
import socket
import subprocess
import tempfile
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from term_lane_helpers import write_fake_login_shell

REAL_TMUX = shutil.which('tmux')


def _init_repo_with_lanes(base, name):
    main = os.path.join(base, name)
    os.makedirs(main, exist_ok=True)
    subprocess.run(['git', '-C', main, 'init', '-q', '-b', 'main'], check=True)
    subprocess.run(['git', '-C', main, 'config', 'user.email', 'test@example.com'], check=True)
    subprocess.run(['git', '-C', main, 'config', 'user.name', 'Test'], check=True)
    dh.write(os.path.join(main, 'README.md'), 'init\n')
    dh.write(os.path.join(main, '.conveyor', 'project.json'),
             json.dumps({'lanes': {'research': {'cli': 'codex', 'model': 'cx-build', 'effort': 'high'}}}))
    subprocess.run(['git', '-C', main, 'add', '.'], check=True)
    subprocess.run(['git', '-C', main, 'commit', '-qm', 'init'], check=True)
    fast_wt = os.path.join(base, f'{name}-fast-lane')
    res_wt = os.path.join(base, f'{name}-research')
    subprocess.run(['git', '-C', main, 'worktree', 'add', '-q', '-b', 'fast-lane', fast_wt], check=True)
    subprocess.run(['git', '-C', main, 'worktree', 'add', '-q', '--detach', res_wt], check=True)
    return main, fast_wt, res_wt


def _read_fifo_kv(testcase, rfd, timeout, msg):
    """Read key=value lines up to __END__ from a non-blocking FIFO fd without hanging if no writer appears."""
    deadline = time.monotonic() + timeout
    buf = b''
    while b'__END__\n' not in buf:
        left = deadline - time.monotonic()
        testcase.assertGreater(left, 0, msg)
        ready, _, _ = select.select([rfd], [], [], left)
        testcase.assertTrue(ready, msg)
        chunk = os.read(rfd, 4096)
        if chunk:
            buf += chunk
    text = buf.split(b'__END__\n', 1)[0].decode('utf-8')
    return dict(line.rstrip('\n').split('=', 1) for line in text.splitlines() if '=' in line)


class TerminalLaneLoginPathTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _start_tmux(self, server_env):
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        sock_dir = tempfile.mkdtemp(prefix='ctlp.')
        os.chmod(sock_dir, 0o700)
        sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(sock_dir, 'term.conf')
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n', mode=0o600)
        res = subprocess.run([REAL_TMUX, '-S', sock, '-f', cfg, 'start-server'],
                             env=server_env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'tmux start-server failed: {res.stderr!r}')
        saved = {k: os.environ.get(k) for k in ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_TMUX_BIN')}
        os.environ['CONVEYOR_TERM_SOCKET_DIR'] = sock_dir
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ['CONVEYOR_TERM_TMUX_BIN'] = REAL_TMUX

        def cleanup():
            subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'],
                           env=server_env, capture_output=True, check=False)
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            shutil.rmtree(sock_dir, ignore_errors=True)

        self.addCleanup(cleanup)

    def _write_host(self):
        short_host = socket.gethostname().split('.')[0]
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': short_host,
            'main': os.path.join(dh.M, 'api'),
            'records': [{'repo': 'api', 'main': os.path.join(dh.M, 'api')}],
        }))

    def _enroll_and_unlock(self):
        self._write_host()
        _, jar = dh.login()
        owner = dh.get('/me', jar).json()['user']
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', owner]))
        self.assertEqual(dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar).status, 200)
        return jar

    def test_fast_check_failure_reaches_terminal_without_starting_cli(self):
        import dashboard_server_term_lane as lane

        _, wt, _ = _init_repo_with_lanes(dh.M, 'api')
        self._write_host()
        engine = os.path.join(dh.M, 'check.sh')
        dh.write(engine, 'echo "Fast self-check list failed: cannot list" >&2\nexit 1\n')
        # stub: any CLI output means the failed check allowed the terminal to start.
        dh.write(os.path.join(dh.BIN, 'codex'), '#!/bin/sh\necho started\n', mode=0o755)
        with mock.patch.object(lane._term_foreman, '_term_foreman_script', return_value=engine), \
                mock.patch.object(lane._term, '_term_create_session') as launch:
            lane.term_create_lane_fast('api', 'codex', 'owner')
        result = subprocess.run(['sh', '-c', launch.call_args.kwargs['command']], cwd=wt, input='\n',
                                capture_output=True, text=True, check=False, env=dict(os.environ, PATH=dh.BIN + ':/usr/bin:/bin'))
        self.assertEqual(result.returncode, 1)
        self.assertIn('Fast self-check list failed: cannot list', result.stderr)
        self.assertNotIn('started', result.stdout)

    def _fast_start(self, existing):
        """Start a Fast lane for api while existing sessions are listed; returns the session and the tmux verbs run."""
        import dashboard_server_term_lane as lane

        _init_repo_with_lanes(dh.M, 'api')
        self._write_host()
        verbs = []

        def tmux(*args, **_kw):
            verbs.append(args[0] if args else 'socket-path')
            return subprocess.CompletedProcess(['tmux'], 0, '', '')

        def listed(**_kw):
            self.assertTrue(ds.TERM_LOCAL_SESSIONS_LOCK.locked(), 'the sessions must be read under the create lock')
            return existing

        with mock.patch.object(ds, 'term_list_sessions', side_effect=listed), \
                mock.patch.object(ds, 'term_tmux_run', side_effect=tmux):
            try:
                return lane.term_create_lane_fast('api', 'codex', 'owner'), verbs
            except ds.Refused as exc:
                return exc, verbs

    def test_fast_start_refuses_a_second_live_writer_under_the_create_lock(self):
        # Bug (#4822): a fresh Fast lane start never looked for a live writer, so two sessions wrote in one worktree.
        got, verbs = self._fast_start([{'id': 'ct-live', 'kind': 'lane-fast', 'repo': 'api'}])
        self.assertIsInstance(got, ds.Refused)
        self.assertEqual((got.code, got.reason), (409, 'pane-busy'))
        self.assertEqual(str(got), 'Fast lane for api already has an active session (ct-live)')
        self.assertEqual(verbs, [], 'a refused start must run no tmux command')

    def test_fast_start_ignores_dead_other_repo_and_other_kind_sessions(self):
        # Bug (#4822): a check that ignores dead, repo or kind would block a free Fast lane.
        got, verbs = self._fast_start([
            {'id': 'ct-dead', 'kind': 'lane-fast', 'repo': 'api', 'dead': True},
            {'id': 'ct-web', 'kind': 'lane-fast', 'repo': 'web'},
            {'id': 'ct-res', 'kind': 'lane-research', 'repo': 'api'},
            {'id': 'ct-sh', 'kind': 'shell-local', 'repo': 'api'},
        ])
        self.assertNotIsInstance(got, ds.Refused, got)
        self.assertEqual((got['kind'], got['repo']), ('lane-fast', 'api'))
        self.assertIn('new-session', verbs)

    def test_fast_and_research_lanes_resolve_login_zsh_path_with_engine_bin_first(self):
        # Bug (#3880): Fast lane and Research lane CLI commands ran under non-login `sh -c`, omitting login profile
        # PATH entries (so codex/orca were missing) and not keeping pinned engine bin/ first after profile rewrites.
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        base = tempfile.mkdtemp(prefix='ctl-lane-zsh.')
        self.addCleanup(shutil.rmtree, base, True)
        home_dir = os.path.join(base, 'home')
        zdot_dir = os.path.join(base, 'zdot')
        login_bin = os.path.join(base, 'login-bin')
        os.makedirs(home_dir)
        os.makedirs(zdot_dir)
        os.makedirs(login_bin)
        fifo = os.path.join(base, 'probe.fifo')
        os.mkfifo(fifo)

        api, _, _ = _init_repo_with_lanes(dh.M, 'api')
        api_real = os.path.realpath(api)
        plugin_bin = os.path.join(ds.PLUGIN_ROOT, 'bin')

        # Fake zsh simulates macOS /etc/zprofile path_helper reordering PATH and ~/.zprofile adding login_bin and running `set --`.
        fake_zsh = os.path.join(base, 'zsh')
        write_fake_login_shell(
            fake_zsh,
            '"${ZDOTDIR:-$HOME}/.zprofile"',
            '  PATH="/usr/local/bin:/usr/bin:/bin${PATH:+:$PATH}"; export PATH\n',
        )
        dh.write(
            os.path.join(zdot_dir, '.zprofile'),
            f'set -- clobbered-arg1 clobbered-arg2\nPATH="{login_bin}:$PATH"; export PATH\n',
        )
        probe_body = (
            '#!/bin/sh\n'
            f'orca_p=$(command -v orca 2>/dev/null || echo "")\n'
            f'printf "PATH=%s\\nCV_BIN=%s\\nCV_CMD=%s\\nMAIN=%s\\nCARD=%s\\nORCA=%s\\n__END__\\n" '
            f'"$PATH" "${{__cv_bin-<unset>}}" "${{__cv_cmd-<unset>}}" '
            f'"${{CONVEYOR_MAIN-<unset>}}" "${{CONVEYOR_CARD-<unset>}}" "$orca_p" > "{fifo}"\n'
            'exec cat\n'
        )
        # stub: stand in for codex only inside login_bin (absent from tmux server base PATH) to verify login PATH lookup.
        dh.write(os.path.join(login_bin, 'codex'), probe_body, mode=0o755)
        dh.write(os.path.join(login_bin, 'orca'), '#!/bin/sh\nexit 0\n', mode=0o755)
        fake_conv = os.path.join(base, 'conveyor.sh')
        checks = os.path.join(base, 'checks')
        dh.write(fake_conv, f'if [ "$2" = fast ]; then echo "$*" >> "{checks}"; exit 0; fi\n' + probe_body, mode=0o755)

        server_env = {
            'PATH': '/usr/bin:/bin',
            'HOME': home_dir,
            'ZDOTDIR': zdot_dir,
            'SHELL': fake_zsh,
            'CONVEYOR_CARD': 'stale-card',
        }
        self._start_tmux(server_env)
        jar = self._enroll_and_unlock()

        rfd = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
        self.addCleanup(os.close, rfd)
        for body in (
            # The next start must use the same login PATH and run the check again.
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'codex'},
            {'kind': 'lane-fast', 'repo': 'api', 'cli': 'codex'},
            {'kind': 'lane-research', 'repo': 'api', 'cli': 'codex'},
        ):
            with mock.patch.object(ds._term_foreman, '_term_foreman_script', return_value=fake_conv):
                r = dh.post('/api/terms', body, jar)
            self.assertEqual(r.status, 201, f'{body}: {r.body!r}')
            kv = _read_fifo_kv(
                self, rfd, 10.0,
                f'{body}: lane probe did not write FIFO within 10s (login PATH was not loaded or CLI failed to start)',
            )
            self.assertEqual(dh.post('/api/terms/kill', {'sessionId': r.json()['id']}, jar).status, 200)
            parts = kv.get('PATH', '').split(':')
            self.assertEqual(parts[0], plugin_bin, f'{body}: engine bin/ must be first in {parts!r}')
            self.assertIn(login_bin, parts, f'{body}: login PATH dir missing from {parts!r}')
            self.assertEqual(kv.get('ORCA'), os.path.join(login_bin, 'orca'), f'{body}: sibling CLI orca missing')
            self.assertEqual(kv.get('CV_BIN'), '<unset>', f'{body}: __cv_bin leaked into CLI env')
            self.assertEqual(kv.get('CV_CMD'), '<unset>', f'{body}: __cv_cmd leaked into CLI env')
            self.assertEqual(kv.get('MAIN'), api_real, f'{body}: CONVEYOR_MAIN mismatch')
            self.assertEqual(kv.get('CARD'), '<unset>', f'{body}: CONVEYOR_CARD not unset')
        self.assertEqual(dh.lines(checks), ['lane fast check --cli codex'] * 2)

    def _make_fake_bash_fixture(self):
        base = tempfile.mkdtemp(prefix='ctl-lane-bash.')
        self.addCleanup(shutil.rmtree, base, True)
        home_dir = os.path.join(base, 'home')
        login_bin = os.path.join(base, 'login-bin')
        os.makedirs(home_dir)
        os.makedirs(login_bin)
        fake_bash = os.path.join(base, 'bash')
        # Hermetic stub for bash -l -c so host /etc/profile and /etc/profile.d/* are never read.
        write_fake_login_shell(fake_bash, '"$HOME/.bash_profile"')
        dh.write(os.path.join(home_dir, '.bash_profile'),
                 f'set -- clobbered\nPATH="{login_bin}:$PATH"; export PATH\n')
        return home_dir, login_bin, fake_bash

    def test_login_bash_keeps_engine_bin_first_and_login_path(self):
        # Bug (#3880): bash login profiles that rewrite PATH or run `set --` must keep eng_bin first, include login_bin, and unset helper vars.
        home_dir, login_bin, fake_bash = self._make_fake_bash_fixture()
        eng_bin = os.path.join(ds.PLUGIN_ROOT, 'bin')
        probe = 'printf "%s|%s|%s\\n" "$PATH" "${__cv_bin-<unset>}" "${__cv_cmd-<unset>}"'
        res = subprocess.run(
            ['/bin/sh', '-c', ds.term_prepend_path_cmd(eng_bin, probe)],
            env={'PATH': '/usr/bin:/bin', 'HOME': home_dir, 'SHELL': fake_bash},
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        path_val, cv_bin, cv_cmd = res.stdout.strip().split('|', 2)
        self.assertEqual(path_val.split(':')[0], eng_bin)
        self.assertIn(login_bin, path_val.split(':'))
        self.assertEqual((cv_bin, cv_cmd), ('<unset>', '<unset>'))

    def test_non_posix_shell_falls_back_to_posix_sh(self):
        # Bug (#3880): non-POSIX shells (fish) must fall back to POSIX sh without syntax error and keep eng_bin first.
        base = tempfile.mkdtemp(prefix='ctl-lane-fish.')
        self.addCleanup(shutil.rmtree, base, True)
        eng_bin = os.path.join(ds.PLUGIN_ROOT, 'bin')
        probe = 'printf "%s|%s|%s\\n" "$PATH" "${__cv_bin-<unset>}" "${__cv_cmd-<unset>}"'
        res = subprocess.run(
            ['/bin/sh', '-c', ds.term_prepend_path_cmd(eng_bin, probe)],
            env={'PATH': '/usr/bin:/bin', 'HOME': base, 'SHELL': '/opt/homebrew/bin/fish'},
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        path_val, cv_bin, cv_cmd = res.stdout.strip().split('|', 2)
        self.assertEqual(path_val.split(':')[0], eng_bin)
        self.assertEqual((cv_bin, cv_cmd), ('<unset>', '<unset>'))

    def test_missing_bin_dir_resolves_login_path_without_plugin_bin(self):
        # Bug (#3880): missing engine bin_dir (None) must still resolve login PATH without prepending PLUGIN_ROOT/bin.
        home_dir, login_bin, fake_bash = self._make_fake_bash_fixture()
        eng_bin = os.path.join(ds.PLUGIN_ROOT, 'bin')
        probe = 'printf "%s|%s|%s\\n" "$PATH" "${__cv_bin-<unset>}" "${__cv_cmd-<unset>}"'
        res = subprocess.run(
            ['/bin/sh', '-c', ds.term_prepend_path_cmd(None, probe)],
            env={'PATH': '/usr/bin:/bin', 'HOME': home_dir, 'SHELL': fake_bash},
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        path_val, cv_bin, cv_cmd = res.stdout.strip().split('|', 2)
        parts = path_val.split(':')
        self.assertIn(login_bin, parts)
        self.assertNotIn(eng_bin, parts)
        self.assertEqual((cv_bin, cv_cmd), ('<unset>', '<unset>'))


if __name__ == '__main__':
    unittest.main()
