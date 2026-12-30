# SPDX-License-Identifier: Apache-2.0
"""Preexec-free PTY launcher helper tests (conveyor_pty_exec.py)."""
import errno
import json
import os
import select
import signal
import subprocess
import sys
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, PW, ds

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
        with mock.patch.object(ds._term, 'term_tmux_run', side_effect=fake_local), \
                mock.patch.object(ds._term_host, '_term_require_remote_host', return_value=('buildbox', 'box', None, {})), \
                mock.patch.object(ds._term_host, 'term_host_socket_path', return_value='/tmp/sock'), \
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
