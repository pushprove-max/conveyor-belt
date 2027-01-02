# SPDX-License-Identifier: Apache-2.0
"""Preexec-free PTY launcher helper tests (conveyor_pty_exec.py)."""
import errno
import fcntl
import json
import os
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
import dashboard_server as ds
from dashboard_handlers import AU, PW

PTY_EXEC = os.path.join(dh.SCRIPTS, 'conveyor_pty_exec.py')


def read_pty_all(master_fd, proc, timeout=10.0):
    """Drain master_fd until EOF or process exit without busy-sleeping."""
    chunks = []
    deadline = time.monotonic() + timeout
    while True:
        left = max(0.0, deadline - time.monotonic())
        if left == 0.0:
            break
        rlist, _, _ = select.select([master_fd], [], [], min(0.2, left))
        if rlist:
            try:
                data = os.read(master_fd, 4096)
            except OSError as e:
                if e.errno == errno.EIO:
                    break
                raise
            if not data:
                break
            chunks.append(data)
        elif proc.poll() is not None:
            break
    rc = proc.wait(timeout=max(1.0, deadline - time.monotonic()))
    return rc, b''.join(chunks).decode('utf-8', 'replace')


class ConveyorPtyExecTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _run_pty(self, cmd, *, use_slave_fd=True):
        """Run conveyor_pty_exec.py against a real PTY without preexec_fn; return (rc, output, slave_name)."""
        master_fd, slave_fd = os.openpty()
        slave_name = os.ttyname(slave_fd)
        try:
            if use_slave_fd:
                proc = subprocess.Popen(
                    [sys.executable, PTY_EXEC, '--slave-fd', str(slave_fd), '--', *cmd],
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                    pass_fds=(slave_fd,), close_fds=True,
                )
            else:
                proc = subprocess.Popen(
                    [sys.executable, PTY_EXEC, '--', *cmd],
                    stdin=slave_fd, stdout=slave_fd, stderr=slave_fd, close_fds=True,
                )
            os.close(slave_fd)
            slave_fd = -1
            rc, out = read_pty_all(master_fd, proc)
        finally:
            os.close(master_fd)
            if slave_fd >= 0:
                os.close(slave_fd)
        return rc, out, slave_name

    def test_conveyor_pty_exec_acquires_ctty_without_preexec_fn(self):
        # Bug: conveyor_pty_exec.py failing to acquire a controlling terminal via setsid()+TIOCSCTTY without
        # preexec_fn, failing to bind stdio, or leaving SIGPIPE ignored for exec'd programs.
        probe = (
            'import json, os\n'
            'ctty_ok = False\n'
            'try:\n'
            '    fd = os.open("/dev/tty", os.O_RDWR)\n'
            '    os.close(fd)\n'
            '    ctty_ok = True\n'
            'except OSError:\n'
            '    pass\n'
            'print(json.dumps({\n'
            '    "ctty_ok": ctty_ok,\n'
            '    "sid_eq_pid": os.getsid(0) == os.getpid(),\n'
            '    "fg_pgrp_ok": os.tcgetpgrp(0) == os.getpgrp(),\n'
            '    "stdio": [os.ttyname(0), os.ttyname(1), os.ttyname(2)],\n'
            '}))\n'
        )
        # Mode 1: explicit --slave-fd passed via pass_fds (no preexec_fn).
        rc, out, slave_name = self._run_pty([sys.executable, '-c', probe], use_slave_fd=True)
        self.assertEqual(rc, 0, f'pty_exec --slave-fd failed: {out!r}')
        info = json.loads(out.strip().splitlines()[-1])
        self.assertTrue(info['ctty_ok'], f'failed to acquire /dev/tty: {info!r}')
        self.assertTrue(info['sid_eq_pid'], f'setsid did not create new session: {info!r}')
        self.assertTrue(info['fg_pgrp_ok'], f'TIOCSCTTY did not bind fg pgrp: {info!r}')
        self.assertEqual(info['stdio'], [slave_name, slave_name, slave_name])

        # Mode 2: default fd 0 (stdin/stdout/stderr bound to slave_fd, no preexec_fn).
        rc2, out2, slave_name2 = self._run_pty([sys.executable, '-c', probe], use_slave_fd=False)
        self.assertEqual(rc2, 0, f'pty_exec default fd 0 failed: {out2!r}')
        info2 = json.loads(out2.strip().splitlines()[-1])
        self.assertTrue(info2['ctty_ok'] and info2['sid_eq_pid'] and info2['fg_pgrp_ok'])
        self.assertEqual(info2['stdio'], [slave_name2, slave_name2, slave_name2])

        # Verify SIGPIPE is restored to SIG_DFL for exec'd non-Python programs.
        rc_pipe, _, _ = self._run_pty(['/bin/sh', '-c', 'kill -PIPE $$'], use_slave_fd=True)
        self.assertEqual(rc_pipe, -signal.SIGPIPE, f'expected SIGPIPE (-{signal.SIGPIPE}), got {rc_pipe}')

    def test_conveyor_pty_exec_exits_cleanly_on_exec_and_usage_failures(self):
        # Bug: conveyor_pty_exec.py crashing with a Python traceback or wrong exit code on exec or arg failures.
        rc_missing, out_missing, _ = self._run_pty(['/nonexistent/conveyor-no-such-bin'], use_slave_fd=True)
        self.assertEqual(rc_missing, 127, f'expected exit 127 for ENOENT, got {rc_missing}: {out_missing!r}')
        self.assertIn('cannot exec', out_missing)
        self.assertNotIn('Traceback', out_missing)

        noexec = os.path.join(dh.M, 'not-exec')
        dh.write(noexec, '#!/bin/sh\necho hi\n', mode=0o600)
        rc_perm, out_perm, _ = self._run_pty([noexec], use_slave_fd=True)
        self.assertEqual(rc_perm, 126, f'expected exit 126 for EACCES, got {rc_perm}: {out_perm!r}')
        self.assertIn('cannot exec', out_perm)
        self.assertNotIn('Traceback', out_perm)

        bad_empty = subprocess.run([sys.executable, PTY_EXEC], capture_output=True, text=True, check=False)
        self.assertEqual(bad_empty.returncode, 2)
        self.assertNotIn('Traceback', bad_empty.stderr)
        bad_notty = subprocess.run([sys.executable, PTY_EXEC, '--', '/bin/true'],
                                   stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False)
        self.assertEqual(bad_notty.returncode, 2)
        self.assertIn('not a TTY', bad_notty.stderr)
        self.assertNotIn('Traceback', bad_notty.stderr)

    @unittest.skipUnless(shutil.which('tmux'), 'tmux required')
    def test_passive_spawn_uses_ignore_size_and_preserves_tmux_window_size(self):
        # Bug (#4546 D1): attaching a passive viewer left its PTY at 80x24 instead of matching the tmux window
        # plus status-line rows (135x46 for a 135x45 window with status on), or omitted -f ignore-size.
        sock_dir = tempfile.mkdtemp(dir='/tmp', prefix='ct-')
        self.addCleanup(shutil.rmtree, sock_dir, ignore_errors=True)
        sock = os.path.join(sock_dir, 't.sock')
        sid = 'ct-passive01'
        env = dict(os.environ)
        env.pop('TMUX', None)
        env['TERM'] = 'xterm-256color'
        subprocess.run(['tmux', '-S', sock, 'new-session', '-d', '-s', sid, '-x', '135', '-y', '45', 'sleep 30'],
                       env=env, check=True)
        subprocess.run(['tmux', '-N', '-S', sock, 'set-option', '-t', sid, 'status', 'on'],
                       env=env, check=True)
        self.addCleanup(lambda: subprocess.run(['tmux', '-N', '-S', sock, 'kill-server'],
                                               env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False))
        # Attach a real 135x46 desktop client (45 window rows + 1 status line) via conveyor_pty_exec for SIGWINCH.
        desk_m, desk_s = os.openpty()
        fcntl.ioctl(desk_m, termios.TIOCSWINSZ, struct.pack('HHHH', 46, 135, 0, 0))
        desk_proc = subprocess.Popen(
            [sys.executable, PTY_EXEC, '--slave-fd', str(desk_s), '--',
             'tmux', '-N', '-S', sock, 'attach-session', '-t', f'={sid}'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            pass_fds=(desk_s,), close_fds=True, env=env,
        )
        os.close(desk_s)
        self.addCleanup(lambda: (ds._term_reap_attach(desk_proc), os.close(desk_m)))
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            if subprocess.check_output(
                ['tmux', '-N', '-S', sock, 'list-windows', '-t', f'={sid}', '-F', '#{window_width} #{window_height}'],
                env=env, text=True,
            ).strip() == '135 45':
                break
            select.select([], [], [], 0.05)

        # Wrap the real tmux binary on our private socket so _term_spawn_attach exercises its real passive argv path.
        svc = os.path.join(dh.M, 'fake-svc.sh')
        dh.write(svc, f'#!/usr/bin/env bash\nshift\nexec tmux -N -S {sock} "$@"\n', mode=0o700)
        with self.assertRaises(ValueError):
            ds._term_spawn_attach(sid, passive=True)
        with mock.patch.object(ds, 'TERM_SERVICE_SCRIPT', svc), \
                mock.patch.object(ds, '_term_set_winsize', wraps=ds._term_set_winsize) as m_ws, \
                mock.patch.object(ds.subprocess, 'Popen', wraps=subprocess.Popen) as m_popen:
            master_fd, proc = ds._term_spawn_attach(sid, cols=135, rows=46, passive=True)
        self.addCleanup(lambda: (ds._term_reap_attach(proc), os.close(master_fd)))
        m_ws.assert_called_once_with(master_fd, 135, 46)
        spawned_cmd = m_popen.call_args[0][0]
        self.assertIn('attach-session', spawned_cmd)
        self.assertIn('-f', spawned_cmd)
        self.assertIn('ignore-size', spawned_cmd)
        self.assertNotIn('-r', spawned_cmd)

        # Wait until the passive client registers in tmux and verify flags, 135x46 client size, and 135x45 window.
        deadline = time.monotonic() + 3.0
        clients = ''
        while time.monotonic() < deadline and 'ignore-size' not in clients:
            clients = subprocess.check_output(
                ['tmux', '-N', '-S', sock, 'list-clients', '-F', '#{client_width} #{client_height} #{client_flags}'],
                env=env, text=True,
            ).strip()
            if 'ignore-size' not in clients:
                select.select([], [], [], 0.05)
        passive_lines = [ln for ln in clients.splitlines() if 'ignore-size' in ln]
        self.assertEqual(len(passive_lines), 1, f'expected one ignore-size client, got: {clients!r}')
        self.assertTrue(passive_lines[0].startswith('135 46 '), f'unexpected passive client size: {passive_lines[0]!r}')
        self.assertNotIn('read-only', passive_lines[0])
        # Even a subsequent TIOCSWINSZ on the passive PTY must not resize the desktop window.
        fcntl.ioctl(master_fd, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 46, 0, 0))
        deadline = time.monotonic() + 0.3
        while time.monotonic() < deadline:
            select.select([], [], [], 0.05)
        dims = subprocess.check_output(
            ['tmux', '-N', '-S', sock, 'list-windows', '-t', f'={sid}', '-F', '#{window_width} #{window_height}'],
            env=env, text=True,
        ).strip()
        self.assertEqual(dims, '135 45')


class TerminalPruneRouteTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _audit_rows(self):
        return [json.loads(line) for line in dh.lines(AU) if line.strip()]

    def test_prune_auth_and_body_validation(self):
        # Bug (#4504): POST /api/terms/prune bypassing auth/origin/admin/policy checks, accepting malformed
        # sessionIds, or omitting secret-free term-prune audit entries.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        self.assertIsNone(dh.cli_add('ana', 'ana pass phrase', admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password='ana pass phrase')

        self.assertEqual(dh.post('/api/terms/prune', {'sessionIds': ['ct-dead1']}, None).status, 401)
        self.assertEqual(dh.post('/api/terms/prune', {'sessionIds': ['ct-dead1']}, jar, origin=None).status, 403)
        self.assertEqual(dh.post('/api/terms/prune', {'sessionIds': ['ct-dead1']}, ana).status, 403)
        for bad in (
            {},
            {'sessionId': 'ct-dead1'},
            {'sessionIds': 'ct-dead1'},
            {'sessionIds': ['ct-dead1'], 'extra': True},
            {'sessionIds': ['']},
            {'sessionIds': ['../bad']},
            {'sessionIds': ['-flag']},
            {'sessionIds': [f'ct-{i}' for i in range(129)]},
        ):
            self.assertEqual(dh.post('/api/terms/prune', bad, jar).status, 400, f'expected 400 for {bad!r}')

        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        self.assertEqual(dh.post('/api/terms/prune', {'sessionIds': ['ct-dead1']}, jar).status, 403)

        rows = self._audit_rows()
        pairs = {(r['action'], r.get('result'), r.get('status'), r.get('reason')) for r in rows}
        for want in (
            ('term-prune', 'refused', 401, 'unauthenticated'),
            ('term-prune', 'refused', 403, 'own-page'),
            ('term-prune', 'refused', 403, 'admin-required'),
            ('term-prune', 'refused', 400, 'bad-body'),
            ('term-prune', 'refused', 403, 'disabled'),
        ):
            self.assertIn(want, pairs, f'missing audit record {want!r} in {pairs!r}')
        raw = dh.read(AU) + dh.LOG.getvalue()
        for secret in (PW, jar['pp_session']):
            self.assertNotIn(secret, raw, 'secret leaked into audit log or stderr')

    def test_prune_removes_only_wholly_dead_and_fails_closed_on_races(self):
        # Bug (#4504): POST /api/terms/prune killing live, mixed multi-pane, raced-restarted, or unverifiable
        # sessions, failing to drop tickets, or mishandling remote host-* targets.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        killed_local = []
        killed_remote = []
        local_panes = {
            'ct-dead1': (0, 'ct-dead1\t1\n', ''),
            'ct-dead2': (0, 'ct-dead2\t1\nct-dead2\t1\n', ''),
            'ct-live': (0, 'ct-live\t0\n', ''),
            'ct-mixed': (0, 'ct-mixed\t1\nct-mixed\t0\n', ''),
            'ct-raced': (0, 'ct-raced\t0\n', ''),
            'ct-empty': (0, '', ''),
            'ct-bad': (0, 'ct-bad\tmaybe\n', ''),
            'ct-wrong': (0, 'ct-other\t1\n', ''),
            'ct-gone': (1, '', "can't find session: ct-gone"),
        }
        remote_panes = {
            'ct-remdead': (0, 'ct-remdead\t1\n', ''),
            'ct-remlive': (0, 'ct-remlive\t1\nct-remlive\t0\n', ''),
        }

        def fake_local(*args, **_kw):
            if args[0] == 'list-panes':
                sid = args[3].lstrip('=')
                rc, out, err = local_panes[sid]
                return subprocess.CompletedProcess(['tmux'], rc, stdout=out, stderr=err)
            if args[0] == 'kill-session':
                sid = args[2].lstrip('=')
                killed_local.append(sid)
                return subprocess.CompletedProcess(['tmux'], 0, stdout='', stderr='')
            raise AssertionError(f'unexpected local tmux args: {args!r}')

        def fake_remote(_target, _sock, args, **_kw):
            if args[0] == 'list-panes':
                sid = args[3].lstrip('=')
                rc, out, err = remote_panes[sid]
                return subprocess.CompletedProcess(['ssh'], rc, stdout=out, stderr=err)
            if args[0] == 'kill-session':
                sid = args[2].lstrip('=')
                killed_remote.append(sid)
                return subprocess.CompletedProcess(['ssh'], 0, stdout='', stderr='')
            raise AssertionError(f'unexpected remote tmux args: {args!r}')

        t0 = time.time()
        with mock.patch.object(ds.time, 'time', return_value=t0):
            tk_dead = dh.post('/api/terms/ticket', {'sessionId': 'ct-dead1'}, jar).json()['ticket']
            tk_live = dh.post('/api/terms/ticket', {'sessionId': 'ct-live'}, jar).json()['ticket']

        ids = [
            'ct-dead1', 'ct-dead1', 'ct-dead2', 'ct-live', 'ct-mixed', 'ct-raced',
            'ct-empty', 'ct-bad', 'ct-wrong', 'ct-gone', 'host-ct-remdead', 'host-ct-remlive',
        ]
        # Catch duplicate classify_panes_dead copies drifting between prune and browser reaping.
        self.assertIs(ds._term_prune.classify_panes_dead, ds._term_browser._cb_slots.classify_panes_dead)
        self.assertIs(ds._term_browser._cb_browserd.classify_panes_dead, ds._term_browser._cb_slots.classify_panes_dead)

        # Bug (F1, #4665): remote prune must not invoke unstubbed remote browser SSH.
        with mock.patch.object(ds._term, 'term_tmux_run', side_effect=fake_local), \
                mock.patch.object(ds._term_host, '_term_require_remote_host', return_value=('buildbox', 'box', None, {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/sock'), \
                mock.patch.object(ds._term_host, '_term_run_isolated_ssh',
                                  side_effect=AssertionError('must not invoke unstubbed ssh')), \
                mock.patch.object(ds._term_host, 'term_tmux_host_run', side_effect=fake_remote):
            r_empty = dh.post('/api/terms/prune', {'sessionIds': []}, jar)
            self.assertEqual((r_empty.status, r_empty.json()), (200, {'killed': [], 'skipped': []}))
            resp = dh.post('/api/terms/prune', {'sessionIds': ids}, jar)

        self.assertEqual((resp.status, resp.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual(resp.json(), {
            'killed': ['ct-dead1', 'ct-dead2', 'host-ct-remdead'],
            'skipped': [
                {'sessionId': 'ct-live', 'reason': 'live'},
                {'sessionId': 'ct-mixed', 'reason': 'mixed'},
                {'sessionId': 'ct-raced', 'reason': 'live'},
                {'sessionId': 'ct-empty', 'reason': 'unverifiable'},
                {'sessionId': 'ct-bad', 'reason': 'unverifiable'},
                {'sessionId': 'ct-wrong', 'reason': 'unverifiable'},
                {'sessionId': 'ct-gone', 'reason': 'not-found'},
                {'sessionId': 'host-ct-remlive', 'reason': 'mixed'},
            ],
        })
        self.assertEqual(killed_local, ['ct-dead1', 'ct-dead2'])
        self.assertEqual(killed_remote, ['ct-remdead'])
        self.assertIsNone(ds.term_consume_ticket(
            tk_dead, session_id='ct-dead1', origin=dh.U, peer_ip='127.0.0.1',
            host=dh.H, server_port=dh.PORT, cookies=jar.header(), now=t0 + 1,
        ))
        self.assertIsNotNone(ds.term_consume_ticket(
            tk_live, session_id='ct-live', origin=dh.U, peer_ip='127.0.0.1',
            host=dh.H, server_port=dh.PORT, cookies=jar.header(), now=t0 + 1,
        ))
        ok_audits = [r for r in self._audit_rows() if r['action'] == 'term-prune' and r.get('result') == 'ok']
        self.assertEqual(len(ok_audits), 2)
        self.assertEqual(ok_audits[-1]['killedCount'], 3)
        self.assertEqual(ok_audits[-1]['skippedCount'], 8)


if __name__ == '__main__':
    unittest.main()
