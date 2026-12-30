# SPDX-License-Identifier: Apache-2.0
"""Remote SSH passive window-size sync tests (dashboard_server_term_host.py)."""
import json
import os
import shlex
import shutil
import subprocess
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import ds
from fixture_dir import fixture_dir

REAL_TMUX = shutil.which('tmux')


class RemoteTerminalPassiveTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        if not REAL_TMUX:
            self.skipTest('tmux not installed')

    def _short_dir(self, prefix):
        return fixture_dir(self.addCleanup, prefix, 24)

    def _start_remote_tmux(self):
        sock_dir = self._short_dir('rmp.')
        sock = os.path.join(sock_dir, 'tmux.sock')
        env = dict(os.environ)
        env.pop('TMUX', None)
        env['TERM'] = 'xterm-256color'
        subprocess.run([REAL_TMUX, '-f', '/dev/null', '-S', sock, 'new-session', '-d', '-s', 'ct-remp01',
                        '-x', '135', '-y', '45', 'sleep 30'], env=env, check=True)
        subprocess.run([REAL_TMUX, '-N', '-S', sock, 'set-option', '-t', 'ct-remp01', 'status', 'on'],
                       env=env, check=True)
        self.addCleanup(
            lambda: subprocess.run([REAL_TMUX, '-N', '-S', sock, 'kill-server'],
                                   env=env, capture_output=True, check=False)
        )
        return sock, env

    def _install_ssh_stub(self, log_path, remote_sock, mode_file):
        # Local ssh stub runs the remote command against the isolated tmux fixture and records argv/opts.
        stub = f'''#!/usr/bin/env python3
import json, os, subprocess, sys
log_path = {log_path!r}
remote_sock = {remote_sock!r}
mode_file = {mode_file!r}
argv = sys.argv[1:]
opts = []
i = 0
while i < len(argv):
    if argv[i] == '-tt':
        i += 1
    elif argv[i] == '-o' and i + 1 < len(argv):
        opts.append(argv[i + 1])
        i += 2
    elif argv[i] == '--':
        i += 1
        break
    else:
        break
cmd = ' '.join(argv[i + 1:]) if i + 1 < len(argv) else ''
with open(log_path, 'a', encoding='utf-8') as f:
    f.write(json.dumps({{'opts': opts, 'cmd': cmd}}) + '\\n')
if mode_file and os.path.exists(mode_file):
    mode = open(mode_file, encoding='utf-8').read().strip()
    if mode == 'badsize':
        sys.stdout.write('bogus\\n')
        sys.exit(0)
    if mode == 'cmderr':
        sys.stderr.write('unknown format variable\\n')
        sys.exit(1)
env = dict(os.environ)
env.pop('TMUX', None)
env['CONVEYOR_TERM_SOCKET'] = remote_sock
sys.exit(subprocess.call(['sh', '-c', cmd], env=env))
'''
        dh.write(os.path.join(dh.BIN, 'ssh'), stub, mode=0o755)

    def test_remote_passive_attach_resize_and_size_errors(self):
        # Bug (#4546 D1/D2): remote SSH passive sessions lacked initial tmux window size (plus status line),
        # did not follow remote window resizes over the shared poll connection, or swallowed size-read failures.
        remote_sock, env = self._start_remote_tmux()
        base = self._short_dir('rmb.')
        log_path = os.path.join(base, 'ssh.jsonl')
        mode_file = os.path.join(base, 'mode')
        remote_cwd = os.path.join(base, 'repo')
        os.makedirs(remote_cwd)
        self._install_ssh_stub(log_path, remote_sock, mode_file)
        host_json = {
            'host': 'buildbox',
            'ssh': 'ops@buildbox.example.com',
            'main': remote_cwd,
            'records': [{'repo': 'api', 'main': remote_cwd}],
        }
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(host_json))
        sid = f'{ds.TERM_HOST_SESSION_PREFIX}ct-remp01'

        argv, size, err = ds.term_host_check_passive_session(sid)
        self.assertIsNone(err)
        self.assertEqual(size, (135, 46))
        want_p = f'exec "$t" {shlex.join(["-N", "-S", remote_sock, "attach-session", "-f", "ignore-size", "-t", "=ct-remp01"])}'
        self.assertTrue(argv[-1].endswith(want_p))

        # Resize remote window to 120x40 and verify term_host_passive_status reports (120, 41) using poll mux opts.
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'resize-window', '-t', '=ct-remp01:', '-x', '120', '-y', '40'],
                       env=env, check=True)
        before = len(dh.lines(log_path))
        self.assertEqual(ds.term_host_passive_status(sid), ((False, None), (120, 41)))
        poll_entry = json.loads(dh.lines(log_path)[before])
        self.assertTrue(any(o.startswith('ControlMaster=') and o != 'ControlMaster=no' for o in poll_entry['opts']),
                        f'expected shared poll mux opts, got: {poll_entry["opts"]!r}')

        # Unparseable stdout and non-absent/non-not-found tmux errors return size=None with an error message.
        dh.write(mode_file, 'badsize')
        _, bad_size, bad_err = ds.term_host_check_passive_session(sid)
        self.assertIsNone(bad_size)
        self.assertIn('ops@buildbox.example.com', bad_err)

        dh.write(mode_file, 'cmderr')
        _, err_size, cmd_err = ds.term_host_check_passive_session(sid)
        self.assertIsNone(err_size)
        self.assertIn('ops@buildbox.example.com', cmd_err)

        # Verify remote passive error message propagates through term_ws_serve without spawning.
        mock_h = mock.MagicMock()
        mock_h.connection = mock.MagicMock()
        mock_h.rfile = mock.MagicMock()
        slot = mock.MagicMock()
        slot.shutdown.is_set.return_value = False
        slot.released = mock.MagicMock()
        ctx = {'origin': 'https://127.0.0.1:8443', 'peer_ip': '127.0.0.1',
               'host': '127.0.0.1:8443', 'server_port': 8443, 'cookies': ''}
        validated = (sid, 'tok-1', {'user': 'tester', 'mode': 'local'}, ctx, (80, 24, True), object())
        with mock.patch.object(ds._term_ws, '_term_ws_validate_upgrade', return_value=validated), \
                mock.patch.object(ds._term_ws_proto, '_term_ws_accept',
                                   return_value=(object(), object(), object(), b'HTTP/1.1 101 Switching Protocols\r\n\r\n')), \
                mock.patch.object(ds._term_ws, '_term_ws_acquire_slot', return_value=slot), \
                mock.patch.object(ds._term_grants, 'term_consume_ticket', return_value=validated[2]), \
                mock.patch.object(ds._term_ws_proto, '_term_drain_rfile', return_value=b''), \
                mock.patch.object(ds._term_ws, '_term_ws_enable_nodelay'), \
                mock.patch.object(ds._term_ws, '_term_ws_pump', return_value='window-size-error') as m_pump, \
                mock.patch.object(ds, '_term_spawn_attach', side_effect=AssertionError('must not spawn on bad size')):
            ds.term_ws_serve(mock_h, f'/ws/term/{sid}?passive=1', 'tester', object(), object())
        m_pump.assert_called_once()
        self.assertIn('ops@buildbox.example.com', m_pump.call_args.kwargs['fatal_error'])

    def test_remote_copy_mode_status_and_exit_reuse_poll_mux(self):
        # Bug (#4550 slice 1): remote copy-mode status/exit skipped the cached socket or poll mux, or failed to
        # detect and cancel tmux copy mode on a remote build-host session.
        remote_sock, env = self._start_remote_tmux()
        base = self._short_dir('rmc.')
        log_path = os.path.join(base, 'ssh.jsonl')
        mode_file = os.path.join(base, 'mode')
        remote_cwd = os.path.join(base, 'repo')
        os.makedirs(remote_cwd)
        self._install_ssh_stub(log_path, remote_sock, mode_file)
        host_json = {
            'host': 'buildbox',
            'ssh': 'ops@buildbox.example.com',
            'main': remote_cwd,
            'records': [{'repo': 'api', 'main': remote_cwd}],
        }
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps(host_json))
        sid = f'{ds.TERM_HOST_SESSION_PREFIX}ct-remp01'
        self.assertEqual(ds.term_copy_mode_status(sid), (False, False))
        subprocess.run([REAL_TMUX, '-N', '-S', remote_sock, 'copy-mode', '-t', '=ct-remp01:'], env=env, check=True)
        before = len(dh.lines(log_path))
        self.assertEqual(ds.term_copy_mode_status(sid), (True, False))
        poll_entry = json.loads(dh.lines(log_path)[before])
        self.assertTrue(any(o.startswith('ControlMaster=') and o != 'ControlMaster=no' for o in poll_entry['opts']))
        self.assertEqual(ds.term_exit_copy_mode(sid), (False, False))
        self.assertEqual(ds.term_copy_mode_status(sid), (False, False))


if __name__ == '__main__':
    unittest.main()
