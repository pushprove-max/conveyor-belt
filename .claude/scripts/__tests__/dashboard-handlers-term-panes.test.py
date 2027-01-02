# SPDX-License-Identifier: Apache-2.0
"""Multi-pane tmux session liveness and dead-pane exit status tests (local and remote helpers)."""
import os
import shlex
import shutil
import socket
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
import term_ws_helpers as twh
from dashboard_handlers import ds

REAL_TMUX = shutil.which('tmux')


class TerminalPaneLiveness(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _setup_pane_fixture(self):
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        sample_dir = os.path.join(dh.M, 'sample-repo')
        os.makedirs(sample_dir, exist_ok=True)
        host_data = {
            'host': socket.gethostname().split('.')[0],
            'main': sample_dir,
            'records': [{'repo': 'sample', 'main': sample_dir}],
        }
        sock_dir, sock, env, saved = twh.start_isolated_tmux(
            self, prefix='ctp.', real_tmux=REAL_TMUX, host_data=host_data, set_socket_env=True,
        )
        self.addCleanup(twh.stop_isolated_tmux, sock_dir, sock, env, saved, REAL_TMUX)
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

    def _make_host_tmux_stub(self, tmux_ok):
        # Match term_tmux_host_run(..., *, poll=None) and record poll flags (1.68.0 release fix: probe passes poll=True).
        polls = []

        def fake_host_tmux(_t, _s, args, timeout=None, *, poll=None):
            polls.append(poll)
            return tmux_ok(*args, timeout=timeout)

        return fake_host_tmux, polls

    def _install_ssh_stub(self, log_path):
        # Local ssh stub runs remote commands against the fixture's real tmux socket and counts calls.
        dh.write(os.path.join(dh.BIN, 'ssh'),
                 f'#!/bin/sh\nprintf "call\\n" >> {shlex.quote(log_path)}\n'
                 'for cmd; do :; done\nexec env -u TMUX sh -c "$cmd"\n',
                 mode=0o755)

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
        sock = os.path.join(os.environ['CONVEYOR_TERM_SOCKET_DIR'], 'tmux.sock')
        ssh_log = os.path.join(dh.M, 'ssh.log')
        self._with_temp_probe_cache(target, sock)
        self._install_ssh_stub(ssh_log)

        fake_host_tmux, polls = self._make_host_tmux_stub(tmux_ok)

        host_rows = ds.term_host_list_sessions(target, 'buildbox', sock)
        self.assertEqual([(s['id'], s['dead'], s['exitStatus']) for s in host_rows], [('host-mixed', False, None)])
        self.assertEqual(len(dh.lines(ssh_log)), 1)  # A second SSH call only for the panes made each full list slower (#4762).
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', target, '', {})), \
                mock.patch.object(ds, 'term_tmux_host_run', side_effect=fake_host_tmux):
            probe_start = len(polls)
            self.assertEqual(ds.term_host_pane_dead_status('host-mixed'), (False, None))
            self.assertEqual(polls[probe_start:], [True])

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

        # Bug (#4762): the full list of a live split session started a second tmux command to read its panes.
        orig_tmux_run = ds.term_tmux_run
        seen_cmds = []

        def spy_tmux_run(*args, **kw):
            seen_cmds.append(args[0] if args else '')
            return orig_tmux_run(*args, **kw)

        tmux_ok('kill-session', '-t', '=mixed')
        tmux_ok('new-session', '-d', '-s', 'all-live', '-c', sample_dir)
        tmux_ok('split-window', '-t', '=all-live:', 'cat')
        with mock.patch.object(ds, 'term_tmux_run', side_effect=spy_tmux_run):
            live_rows = ds.term_list_sessions()
        self.assertEqual([(s['id'], s['dead'], s['paneCount']) for s in live_rows], [('all-live', False, 2)])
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
        sock = os.path.join(os.environ['CONVEYOR_TERM_SOCKET_DIR'], 'tmux.sock')
        self._with_temp_probe_cache(target, sock)
        self._install_ssh_stub(os.path.join(dh.M, 'ssh.log'))

        fake_host_tmux, polls = self._make_host_tmux_stub(tmux_ok)

        host_rows = ds.term_host_list_sessions(target, 'buildbox', sock)
        self.assertEqual([(s['id'], s['dead'], s['exitStatus']) for s in host_rows], [('host-dead-active', True, 7)])
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', target, '', {})), \
                mock.patch.object(ds, 'term_tmux_host_run', side_effect=fake_host_tmux):
            probe_start = len(polls)
            self.assertEqual(ds.term_host_pane_dead_status('host-dead-active'), (True, 7))
            self.assertEqual(polls[probe_start:], [True])

    def test_multipane_pane_scoped_aggregation_done_note_and_rename(self):
        # Bug (#4505): pane-scoped (-p) hooks must aggregate across live panes (waiting > working > done > idle),
        # preserve done+agentDoneAt and sanitized 80-byte agentNote, and rename @conveyor_label cleanly.
        jar, sample_dir, tmux = self._setup_pane_fixture()
        tmux('new-session', '-d', '-s', 'split-s', '-c', sample_dir, 'sleep 60')
        tmux('split-window', '-t', '=split-s:', '-c', sample_dir, 'sleep 60')
        panes = tmux('list-panes', '-t', '=split-s:', '-F', '#{pane_id} #{pane_active}').stdout.splitlines()
        bg_pane = next(ln.split()[0] for ln in panes if ln.endswith(' 0'))
        act_pane = next(ln.split()[0] for ln in panes if ln.endswith(' 1'))
        sock = os.path.join(os.environ['CONVEYOR_TERM_SOCKET_DIR'], 'tmux.sock')
        hook_sh = os.path.join(dh.ROOT, 'hooks', 'term-state.sh')
        base_env = dict(os.environ, TMUX=f'{sock},1,0', CONVEYOR_TERM_SOCKET=sock, CONVEYOR_TERM_TMUX_BIN=REAL_TMUX)
        # Active pane is idle; background pane requests permission with ANSI/bidi/control/long note.
        long_note = '\x1b[31mBash:\u202e git push\norigin main ' + ('x' * 90)
        subprocess.run(['bash', hook_sh, 'set', 'idle'], env=dict(base_env, TMUX_PANE=act_pane), check=True)
        subprocess.run(['bash', hook_sh, 'set', '--note', long_note, 'waiting', 'permission'],
                       env=dict(base_env, TMUX_PANE=bg_pane), check=True)
        with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                ds, 'term_host_status_sessions', return_value=([], None)):
            row = dh.get('/api/terms?state=1', jar).json()['sessions'][0]
            self.assertEqual(row['paneCount'], 2)
            self.assertEqual((row['agentState'], row['agentDetail']), ('waiting', 'permission'))
            self.assertIn(row['agentPaneIndex'], (1, 2))
            self.assertTrue(row['agentNote'].startswith('Bash: git push origin main '))
            self.assertNotIn('\x1b', row['agentNote'])
            self.assertNotIn('\u202e', row['agentNote'])
            self.assertLessEqual(len(row['agentNote'].encode('utf-8')), 80)

        # Transition active pane working -> Stop (done), background pane idle -> done wins with agentDoneAt.
        subprocess.run(['bash', hook_sh, 'set', 'idle'], env=dict(base_env, TMUX_PANE=bg_pane), check=True)
        subprocess.run(['bash', hook_sh, 'set', 'working'], env=dict(base_env, TMUX_PANE=act_pane), check=True)
        subprocess.run(['bash', hook_sh, 'set', '--stop', 'idle'], env=dict(base_env, TMUX_PANE=act_pane), check=True)
        with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                ds, 'term_host_status_sessions', return_value=([], None)):
            row = dh.get('/api/terms?state=1', jar).json()['sessions'][0]
            self.assertEqual(row['agentState'], 'done')
            self.assertTrue(row.get('agentDoneAt'))
        # Bug (#4762): the full list, which the page reads on focus, had only the active pane, so the unread mark of a turn
        # that finished in the background pane went until the next activity poll.
        tmux('select-pane', '-t', bg_pane)
        full = dh.get('/api/terms', jar).json()['sessions'][0]
        self.assertEqual((full['agentState'], full.get('agentDoneAt'), full['paneCount']), ('done', row['agentDoneAt'], 2))
        tmux('select-pane', '-t', act_pane)

        # POST /api/terms/rename enforces auth, origin, strict body, 1-64 sanitized chars, and persists @conveyor_label.
        self.assertEqual(dh.post('/api/terms/rename', {'sessionId': 'split-s', 'label': 'x'}).status, 401)
        self.assertEqual(dh.post('/api/terms/rename', {'sessionId': 'split-s', 'label': 'x'}, jar, origin=None).status, 403)
        for bad in ('', '   ', '\u202e\x07', 'a' * 65):
            self.assertEqual(dh.post('/api/terms/rename', {'sessionId': 'split-s', 'label': bad}, jar).status, 400, repr(bad))
        self.assertEqual(dh.post('/api/terms/rename', {'sessionId': 'missing', 'label': 'ok'}, jar).status, 404)
        ok = dh.post('/api/terms/rename', {'sessionId': 'split-s', 'label': '  foreman\u202e (new)  '}, jar)
        self.assertEqual((ok.status, ok.json()), (200, {'sessionId': 'split-s', 'label': 'foreman (new)'}))
        reloaded = {s['id']: s for s in dh.get('/api/terms', jar).json()['sessions']}['split-s']
        self.assertEqual(reloaded['label'], 'foreman (new)')
        # Bug (#4505 E5): trailing ';' in rename label or hook note must not split tmux argv commands.
        for semi_label in (';', 'a;'):
            r_semi = dh.post('/api/terms/rename', {'sessionId': 'split-s', 'label': semi_label}, jar)
            self.assertEqual((r_semi.status, r_semi.json()), (200, {'sessionId': 'split-s', 'label': semi_label}))
            reloaded = {s['id']: s for s in dh.get('/api/terms', jar).json()['sessions']}['split-s']
            self.assertEqual(reloaded['label'], semi_label)
        for semi_note in (';', 'a;'):
            subprocess.run(['bash', hook_sh, 'set', '--note', semi_note, 'working'],
                           env=dict(base_env, TMUX_PANE=act_pane), check=True)
            with mock.patch.object(ds, '_STATE_CACHE', {}), mock.patch.object(
                    ds, 'term_host_status_sessions', return_value=([], None)):
                row = dh.get('/api/terms?state=1', jar).json()['sessions'][0]
                self.assertEqual((row['agentState'], row['agentNote']), ('working', semi_note))
                # Bug (#4762): the next prompt erased the end of the last turn, and its unread mark with it.
                self.assertEqual(row.get('agentDoneAt'), full['agentDoneAt'])
        with mock.patch.object(ds._term_host, 'term_host_rename_session',
                               return_value={'sessionId': 'host-abc', 'label': 'remote-lbl'}) as rem:
            r = dh.post('/api/terms/rename', {'sessionId': 'host-abc', 'label': 'remote-lbl'}, jar)
            self.assertEqual(r.status, 200)
            rem.assert_called_once_with('host-abc', 'remote-lbl')
        with mock.patch.object(ds._term_host, '_term_require_remote_host',
                               return_value=('buildbox', 'ops@buildbox.example.com', '', {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/tmux.sock'), \
                mock.patch.object(ds._term_host, 'term_tmux_host_run',
                                  return_value=subprocess.CompletedProcess([], 0, '', '')) as host_run:
            ds._term_host.term_host_rename_session('host-abc', ';')
            self.assertEqual(host_run.call_args[0][2][-1], r'\;')

    def test_multiwindow_override_preserves_bg_window_waiting_and_single_pane_clears_note(self):
        # Bug (#4505 E3): aggregate_session_panes checked pane_active without window_active, letting the active
        # window's capture override erase a background window's waiting hook state.
        # Bug (#4505 E6): term_reuse_panes left stale agentNote on single-pane sessions overridden to idle.
        sessions = [{'id': 'mw', 'kind': 'foreman', 'dead': False, 'agentState': 'working', 'agentNote': 'old'}]
        pane_rows = [
            # Window 1 (active window, active pane): stale working overridden to idle.
            ['mw', '0', '%0', '0', '1', '1', 'working', '', '100', '', 'claude', '100', 'Bash: old'],
            # Window 2 (background window, active pane): waiting on permission.
            ['mw', '0', '%1', '0', '0', '1', 'waiting', 'permission', '105', '', 'claude', '105', 'Bash: git push'],
        ]
        ds._term_state.aggregate_session_panes(
            sessions, pane_rows,
            active_overrides={'mw': {'agentState': 'idle', 'agentSource': 'pane'}},
        )
        self.assertEqual(sessions[0]['paneCount'], 2)
        self.assertEqual((sessions[0]['agentState'], sessions[0]['agentDetail']), ('waiting', 'permission'))
        self.assertEqual(sessions[0]['agentNote'], 'Bash: git push')

        single = {'id': 'sp', 'kind': 'foreman', 'dead': False, 'agentState': 'working',
                  'agentDetail': 'permission', 'agentNote': 'Bash: npm test', 'agentSource': 'hook'}
        key = ('sp', '1', 'foreman', 'working', 'permission', '100', 'claude', '100')
        ds._term_state.term_reuse_panes({key: single}, {key: {'agentState': 'idle', 'agentSource': 'pane'}})
        self.assertEqual(single['agentState'], 'idle')
        self.assertNotIn('agentDetail', single)
        self.assertNotIn('agentNote', single)


if __name__ == '__main__':
    unittest.main()
