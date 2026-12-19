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

import dashboard_handlers as dh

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


if __name__ == '__main__':
    unittest.main()
