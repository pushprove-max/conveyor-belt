# SPDX-License-Identifier: Apache-2.0
"""Isolated tmux server for Board session tests."""
import os
import select
import shutil
import subprocess
import tempfile
import time
import unittest

import dashboard_handlers as dh

REAL_TMUX = shutil.which('tmux')


class TmuxTestCase(unittest.TestCase):
    def _start_tmux_fixture(self):
        """Start an isolated 0700 tmux server and wrap REAL_TMUX to record every term_tmux() invocation."""
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        # Keep socket path short (< 85 bytes) for Unix domain socket sun_path limits on macOS and Linux.
        sock_dir = tempfile.mkdtemp(prefix='ct.')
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
        return sock_dir, sock, log, env

    def _start_cat_session(self, tmux, name, *extra):
        """Start a detached `cat -` session and wait for child exec so pane_current_command is stable."""
        args = ['new-session', '-d', '-s', name, 'cat', '-']
        if extra:
            args.extend([';', *extra])
        tmux(*args)
        # Real tmux child exec cannot use a Python barrier; poll until pane_current_command settles at 'cat'.
        deadline = time.monotonic() + 3.0
        while tmux('display-message', '-p', '-t', f'={name}:', '#{pane_current_command}').stdout.strip() != 'cat':
            if time.monotonic() >= deadline:
                self.fail(f'timed out waiting for tmux session {name!r} pane command to become cat')
            select.select([], [], [], 0.01)
