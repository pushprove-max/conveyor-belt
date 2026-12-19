# SPDX-License-Identifier: Apache-2.0
"""Multi-pane tmux session liveness and dead-pane exit status tests (local and remote helpers)."""
import json
import os
import shutil
import socket
import subprocess
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds

REAL_TMUX = shutil.which('tmux')


class TerminalPaneLiveness(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _start_tmux_fixture(self):
        """Start an isolated 0700 tmux server for pane liveness checks."""
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        # Keep socket path short (< 85 bytes) for Unix domain socket sun_path limits on macOS and Linux.
        sock_dir = tempfile.mkdtemp(prefix='ctp.')
        os.chmod(sock_dir, 0o700)
        sock = os.path.join(sock_dir, 'tmux.sock')
        cfg = os.path.join(sock_dir, 'term.conf')
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\n', mode=0o600)
        env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        res = subprocess.run([REAL_TMUX, '-S', sock, '-f', cfg, 'start-server'],
                             env=env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'tmux start-server failed: {res.stderr!r}')

        saved = {k: os.environ.get(k) for k in ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_TMUX_BIN')}
        os.environ['CONVEYOR_TERM_SOCKET_DIR'] = sock_dir
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ['CONVEYOR_TERM_TMUX_BIN'] = REAL_TMUX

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
        return sock, env

    def _setup_pane_fixture(self):
        sock, env = self._start_tmux_fixture()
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

    def test_parse_session_panes_dead_is_strict(self):
        # Bug (#3755 D4, F2): multi-pane liveness parser must report alive if any pane is live, return the active
        # pane's exit status (matching list-sessions) when all panes are dead, and reject malformed lines.
        self.assertEqual(ds._term_parse_session_panes_dead('1\t0\t1\t1\n0\t\t1\t0\n'), (False, None))
        self.assertEqual(ds._term_parse_session_panes_dead('1\t0\t1\t0\n1\t7\t1\t1\n'), (True, 7))
        self.assertEqual(ds._term_parse_session_panes_dead('1\t7\t1\t0\n1\t\t1\t1\n'), (True, None))
        self.assertEqual(ds._term_parse_session_panes_dead('1\t0\t1\t0\n1\t7\t1\t1\n1\t2\t0\t1\n'), (True, 7))
        bad_outputs = (
            '',
            '\n',
            '1\t0\n',
            '0\t\t1\t1\n\n',
            '0\t\t1\t1\ngarbage\n',
            '1\t0\t1\t1\nextra\n',
            '0\t\t1\t1\r',
            '1\t0\t1\t0\n1\t7\t0\t1\n',
            '1\t0\t1\t1\n1\t7\t1\t1\n',
            '1\t0\t2\t1\n',
            '1\t0\t1\t2\n',
        )
        for bad in bad_outputs:
            self.assertIsNone(ds._term_parse_session_panes_dead(bad), f'expected None for {bad!r}')

    def _with_temp_probe_cache(self, target, sock):
        prev_sock = ds._TERM_HOST_SOCK_CACHE.get(target)
        prev_backoff = ds._TERM_HOST_PROBE_BACKOFF.get(target)

        def restore():
            if prev_sock is None:
                ds._TERM_HOST_SOCK_CACHE.pop(target, None)
            else:
                ds._TERM_HOST_SOCK_CACHE[target] = prev_sock
            if prev_backoff is None:
                ds._TERM_HOST_PROBE_BACKOFF.pop(target, None)
            else:
                ds._TERM_HOST_PROBE_BACKOFF[target] = prev_backoff

        self.addCleanup(restore)
        ds._TERM_HOST_SOCK_CACHE[target] = sock
        ds._TERM_HOST_PROBE_BACKOFF.pop(target, None)

    def test_multipane_session_with_dead_active_pane_stays_alive(self):
        # Bug (#3755 D4): session liveness read #{pane_dead} from the active pane only, falsely marking a
        # multi-pane session dead when a dead pane had focus in list-sessions or pane_dead probes.
        jar, sample_dir, tmux_ok = self._setup_pane_fixture()
        tmux_ok('new-session', '-d', '-s', 'mixed', '-c', sample_dir)
        tmux_ok('set-option', '-t', '=mixed:', 'remain-on-exit', 'on')
        tmux_ok('wait-for', '-L', 'mp-dead-1')
        tmux_ok('set-hook', '-t', '=mixed:', 'pane-died', 'wait-for -U mp-dead-1')
        tmux_ok('split-window', '-t', '=mixed:', "sh -c 'exit 7'")
        tmux_ok('wait-for', '-L', 'mp-dead-1', timeout=5)
        tmux_ok('wait-for', '-U', 'mp-dead-1')

        # Confirm the dead split pane is active so raw list-sessions reports 1\t7.
        raw_list = tmux_ok('list-sessions', '-F', '#{session_name}\t#{pane_dead}\t#{pane_dead_status}').stdout.strip()
        self.assertEqual(raw_list, 'mixed\t1\t7')

        # Local GET /api/terms and term_pane_dead_status must both report the session alive.
        row = next(s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == 'mixed')
        self.assertEqual((row['dead'], row['exitStatus']), (False, None))
        self.assertEqual(ds.term_pane_dead_status('mixed'), (False, None))

        # Remote sibling helpers (term_host_list_sessions / term_host_pane_dead_status) must report alive too.
        target = 'ops@buildbox.example.com'
        self._with_temp_probe_cache(target, '/tmp/tmux.sock')

        def fake_host_tmux(_t, _s, args, timeout=None):
            return tmux_ok(*args, timeout=timeout)

        with mock.patch.object(ds, 'term_tmux_host_run', side_effect=fake_host_tmux):
            host_rows = ds.term_host_list_sessions(target, 'buildbox', '/tmp/tmux.sock')
        self.assertEqual([(s['id'], s['dead'], s['exitStatus']) for s in host_rows], [('host-mixed', False, None)])
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', target, '', {})), \
                mock.patch.object(ds, 'term_tmux_host_run', side_effect=fake_host_tmux):
            self.assertEqual(ds.term_host_pane_dead_status('host-mixed'), (False, None))

        # Once the remaining live pane also exits, both APIs report the session dead.
        tmux_ok('select-pane', '-t', '=mixed:0.0')
        tmux_ok('wait-for', '-L', 'mp-dead-2')
        tmux_ok('set-hook', '-t', '=mixed:', 'pane-died', 'wait-for -U mp-dead-2')
        tmux_ok('respawn-pane', '-k', '-t', '=mixed:0.0', "sh -c 'exit 9'")
        tmux_ok('wait-for', '-L', 'mp-dead-2', timeout=5)
        tmux_ok('wait-for', '-U', 'mp-dead-2')
        tmux_ok('set-hook', '-u', '-t', '=mixed:', 'pane-died')
        dead_row = next(s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == 'mixed')
        self.assertEqual((dead_row['dead'], dead_row['exitStatus']), (True, 9))
        self.assertEqual(ds.term_pane_dead_status('mixed'), (True, 9))

        # No extra list-panes call when all sessions are already reported alive.
        orig_tmux_run = ds.term_tmux_run
        seen_cmds = []

        def spy_tmux_run(*args, **kw):
            seen_cmds.append(args[0] if args else '')
            return orig_tmux_run(*args, **kw)

        tmux_ok('kill-session', '-t', '=mixed')
        tmux_ok('new-session', '-d', '-s', 'all-live', '-c', sample_dir)
        with mock.patch.object(ds, 'term_tmux_run', side_effect=spy_tmux_run):
            live_rows = ds.term_list_sessions()
        self.assertEqual([(s['id'], s['dead']) for s in live_rows], [('all-live', False)])
        self.assertEqual(seen_cmds, ['list-sessions'])

    def test_all_dead_panes_report_active_pane_exit_status(self):
        # Bug (#3755 F2): when remain-on-exit leaves all panes dead with pane 0 exiting 0 and active pane 1
        # exiting 7, term_pane_dead_status() returned the first pane's exit code (0) while GET /api/terms kept
        # the active pane's exit code (7), so the WS exited banner and API row disagreed.
        jar, sample_dir, tmux_ok = self._setup_pane_fixture()
        tmux_ok('new-session', '-d', '-s', 'dead-active', '-c', sample_dir)
        tmux_ok('set-option', '-t', '=dead-active:', 'remain-on-exit', 'on')
        tmux_ok('wait-for', '-L', 'f2-dead-0')
        tmux_ok('set-hook', '-t', '=dead-active:', 'pane-died', 'wait-for -U f2-dead-0')
        tmux_ok('respawn-pane', '-k', '-t', '=dead-active:0.0', "sh -c 'exit 0'")
        tmux_ok('wait-for', '-L', 'f2-dead-0', timeout=5)
        tmux_ok('wait-for', '-U', 'f2-dead-0')
        tmux_ok('wait-for', '-L', 'f2-dead-1')
        tmux_ok('set-hook', '-t', '=dead-active:', 'pane-died', 'wait-for -U f2-dead-1')
        tmux_ok('split-window', '-t', '=dead-active:0', "sh -c 'exit 7'")
        tmux_ok('wait-for', '-L', 'f2-dead-1', timeout=5)
        tmux_ok('wait-for', '-U', 'f2-dead-1')
        tmux_ok('set-hook', '-u', '-t', '=dead-active:', 'pane-died')

        row = next(s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == 'dead-active')
        self.assertEqual((row['dead'], row['exitStatus']), (True, 7))
        self.assertEqual(ds.term_pane_dead_status('dead-active'), (True, 7))

        target = 'ops@buildbox.example.com'
        self._with_temp_probe_cache(target, '/tmp/tmux.sock')

        def fake_host_tmux(_t, _s, args, timeout=None):
            return tmux_ok(*args, timeout=timeout)

        with mock.patch.object(ds, 'term_tmux_host_run', side_effect=fake_host_tmux):
            host_rows = ds.term_host_list_sessions(target, 'buildbox', '/tmp/tmux.sock')
        self.assertEqual([(s['id'], s['dead'], s['exitStatus']) for s in host_rows], [('host-dead-active', True, 7)])
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', target, '', {})), \
                mock.patch.object(ds, 'term_tmux_host_run', side_effect=fake_host_tmux):
            self.assertEqual(ds.term_host_pane_dead_status('host-dead-active'), (True, 7))


if __name__ == '__main__':
    unittest.main()
