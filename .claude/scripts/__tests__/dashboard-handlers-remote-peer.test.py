# SPDX-License-Identifier: Apache-2.0
"""Direct tests for loopback peer-process lookup (Linux /proc and macOS lsof) and
managed Tailscale service rendering / cancel cleanup across steps."""
import os
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest import mock

from dashboard_handlers import ds

SCRIPTS = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
if SCRIPTS not in sys.path:
    sys.path.insert(0, SCRIPTS)

import dashboard_server_remote_install as inst
import dashboard_server_remote_peer as peer


class LoopbackPeerLookup(unittest.TestCase):
    def _make_proc(self, root, *, inode='12345', pid='4242', comm='tailscaled', exe='/opt/homebrew/bin/tailscaled',
                   cmdline=b'tailscaled\x00--tun=userspace-networking\x00', tcp_lines=None, write_comm=True):
        net_dir = os.path.join(root, 'net')
        os.makedirs(net_dir, exist_ok=True)
        if tcp_lines is None:
            # 127.0.0.1:50000 (0xC350) -> 127.0.0.1:8790 (0x2256), state 01 (ESTABLISHED)
            tcp_lines = [
                '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
                f'   0: 0100007F:C350 0100007F:2256 01 00000000:00000000 00:00000000 00000000  1000        0 {inode}',
            ]
        with open(os.path.join(net_dir, 'tcp'), 'w', encoding='utf-8') as f:
            f.write('\n'.join(tcp_lines) + '\n')
        pid_dir = os.path.join(root, pid)
        fd_dir = os.path.join(pid_dir, 'fd')
        os.makedirs(fd_dir, exist_ok=True)
        os.symlink(f'socket:[{inode}]', os.path.join(fd_dir, '7'))
        if write_comm:
            with open(os.path.join(pid_dir, 'comm'), 'w', encoding='utf-8') as f:
                f.write(comm + '\n')
        os.symlink(exe, os.path.join(pid_dir, 'exe'))
        with open(os.path.join(pid_dir, 'cmdline'), 'wb') as f:
            f.write(cmdline)

    def test_linux_proc_detects_tailscaled_other_and_unknown(self):
        # Bug: /proc parser misreads little-endian IP/port, misses tailscaled, or trusts unknown/unreadable peers.
        with tempfile.TemporaryDirectory() as d:
            p1 = os.path.join(d, 'tailscaled-proc')
            self._make_proc(p1, comm='tailscaled', exe='/usr/bin/tailscaled')
            with mock.patch.object(inst, '_managed_tailscaled_path', return_value=''):
                res = peer._identify_peer_linux('127.0.0.1', 50000, '127.0.0.1', 8790, proc_root=p1)
                self.assertEqual(res, {'pids': [4242], 'isTailscaled': True})

            p2 = os.path.join(d, 'curl-proc')
            self._make_proc(p2, pid='5151', comm='curl', exe='/usr/bin/curl', cmdline=b'curl\x00https://localhost:8790\x00')
            with mock.patch.object(inst, '_managed_tailscaled_path', return_value=''):
                res = peer._identify_peer_linux('127.0.0.1', 50000, '127.0.0.1', 8790, proc_root=p2)
                self.assertEqual(res, {'pids': [5151], 'isTailscaled': False})

            # Missing matching socket row returns None (fail closed).
            with mock.patch.object(inst, '_managed_tailscaled_path', return_value=''):
                self.assertIsNone(peer._identify_peer_linux('127.0.0.1', 59999, '127.0.0.1', 8790, proc_root=p2))

            # Unreadable / missing comm returns None (fail closed).
            p3 = os.path.join(d, 'unreadable-proc')
            self._make_proc(p3, write_comm=False)
            with mock.patch.object(inst, '_managed_tailscaled_path', return_value=''):
                self.assertIsNone(peer._identify_peer_linux('127.0.0.1', 50000, '127.0.0.1', 8790, proc_root=p3))

    def test_macos_lsof_detects_tailscaled_other_and_unknown(self):
        # Bug: lsof parser confuses server socket direction, trusts tailscaled, or fails open on errors/empty output.
        def fake_lsof(out, rc=0):
            return mock.patch.object(
                peer.subprocess, 'run',
                return_value=subprocess.CompletedProcess(['lsof'], rc, out, ''),
            )

        with mock.patch.object(peer, 'find_lsof', return_value='/usr/sbin/lsof'):
            # Server direction + client direction (tailscaled).
            out_ts = (
                'p999\ncpython3\nn127.0.0.1:8790->127.0.0.1:50000\n'
                'p4242\nctailscaled\nn127.0.0.1:50000->127.0.0.1:8790\n'
            )
            with fake_lsof(out_ts):
                self.assertEqual(peer._identify_peer_macos('127.0.0.1', 50000, '127.0.0.1', 8790),
                                 {'pids': [4242], 'isTailscaled': True})

            # Normal client app (Safari).
            out_app = 'p5151\ncSafari\nn127.0.0.1:50000->127.0.0.1:8790\n'
            with fake_lsof(out_app):
                self.assertEqual(peer._identify_peer_macos('127.0.0.1', 50000, '127.0.0.1', 8790),
                                 {'pids': [5151], 'isTailscaled': False})

            # Server direction only (client missing) -> fail closed (None).
            with fake_lsof('p999\ncpython3\nn127.0.0.1:8790->127.0.0.1:50000\n'):
                self.assertIsNone(peer._identify_peer_macos('127.0.0.1', 50000, '127.0.0.1', 8790))

            # lsof error or empty output -> fail closed (None).
            with fake_lsof('', rc=1):
                self.assertIsNone(peer._identify_peer_macos('127.0.0.1', 50000, '127.0.0.1', 8790))
            with fake_lsof(''):
                self.assertIsNone(peer._identify_peer_macos('127.0.0.1', 50000, '127.0.0.1', 8790))

    def test_service_files_use_userspace_mode_and_restart_at_login(self):
        # Bug: generated launchd plist or systemd unit omits userspace-networking, socket, statedir, or restart policy.
        plist = inst.render_launchd_plist('/opt/homebrew/bin/tailscaled', '/tmp/ts.sock', '/tmp/state', '/tmp/ts.log')
        for want in ('com.conveyor.tailscale', '--tun=userspace-networking', '--socket=/tmp/ts.sock',
                     '--statedir=/tmp/state', '<key>RunAtLoad</key><true/>', '<key>KeepAlive</key><true/>'):
            self.assertIn(want, plist)

        unit = inst.render_systemd_unit('/data/bin/tailscaled', '/data/ts.sock', '/data/state')
        for want in ('--tun=userspace-networking', '--socket=/data/ts.sock', '--statedir=/data/state',
                     'Restart=always', 'WantedBy=default.target'):
            self.assertIn(want, unit)

    def test_cancel_cleans_up_for_every_step_macos_and_linux(self):
        # Bug: Cancel at step 1, 2, 3, or 4 leaves a service file or state folder behind.
        for os_name in ('Darwin', 'Linux'):
            for step in (1, 2, 3, 4):
                with self.subTest(os=os_name, step=step), tempfile.TemporaryDirectory() as d:
                    auth = os.path.join(d, 'dashboard-auth.json')
                    home = os.path.join(d, 'home')
                    xdg = os.path.join(d, 'xdg')
                    os.makedirs(home, exist_ok=True)
                    with mock.patch.object(inst._base, 'AUTH', auth), \
                            mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': os_name, 'HOME': home, 'XDG_CONFIG_HOME': xdg}), \
                            mock.patch.object(inst.subprocess, 'run',
                                              return_value=subprocess.CompletedProcess([], 0, '', '')):
                        os.makedirs(inst.ts_state_dir(), mode=0o700, exist_ok=True)
                        svc = inst.service_file_path()
                        os.makedirs(os.path.dirname(svc), exist_ok=True)
                        with open(svc, 'w', encoding='utf-8') as f:
                            f.write('unit\n')
                        inst._update_job(status='running', step=step, managed=True,
                                         authUrl='https://login.tailscale.com/a/secret')
                        inst.cancel_install()
                        self.assertFalse(os.path.exists(svc), f'{os_name} step {step}: service left behind')
                        self.assertFalse(os.path.exists(inst.ts_state_dir()), f'{os_name} step {step}: state dir left behind')
                        self.assertIsNone(inst.job_public_state()['authUrl'])

    def test_cancel_macos_uninstalls_brew_and_keeps_managed_on_failure(self):
        # Bug (E2): cancelling macOS step 2-4 leaves Homebrew formula installed with managed=False.
        import json
        for brew_rc, want_ok, want_managed, want_status in (
            (0, True, False, 'cancelled'),
            (1, False, True, 'failed'),
        ):
            with self.subTest(brew_rc=brew_rc), tempfile.TemporaryDirectory() as d:
                auth = os.path.join(d, 'dashboard-auth.json')
                home = os.path.join(d, 'home')
                os.makedirs(home, exist_ok=True)
                calls = []
                def fake_run(argv, _calls=calls, _brew_rc=brew_rc, **kwargs):
                    _calls.append(list(argv))
                    rc = _brew_rc if argv[:3] == ['/opt/homebrew/bin/brew', 'uninstall', '--formula'] else 0
                    return subprocess.CompletedProcess(argv, rc, '', 'uninstall failed' if rc else '')
                with mock.patch.object(inst._base, 'AUTH', auth), \
                        mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Darwin', 'HOME': home}), \
                        mock.patch.object(inst, 'find_brew', return_value='/opt/homebrew/bin/brew'), \
                        mock.patch.object(inst.subprocess, 'run', side_effect=fake_run):
                    inst._update_job(
                        status='running', step=3, managed=True, installedByConveyor=True, method='brew',
                        binPath='/opt/homebrew/bin/tailscale', tailscaledPath='/opt/homebrew/bin/tailscaled',
                    )
                    res = inst.cancel_install()
                    self.assertEqual(res['ok'], want_ok)
                    self.assertEqual(res['install']['managed'], want_managed)
                    self.assertEqual(res['install']['status'], want_status)
                    self.assertIn(['/opt/homebrew/bin/brew', 'uninstall', '--formula', 'tailscale'], calls)
                    with open(inst.ts_job_path(), encoding='utf-8') as f:
                        saved = json.load(f)
                    self.assertEqual(bool(saved.get('managed')), want_managed)

    def test_cancel_brew_failure_resets_retry_to_step_two(self):
        # Bug: _finish_cancel deletes the plist, socket, and state dir then writes failedStep=3/4 on brew uninstall failure, so retry skips step 2.
        import json
        for step in (3, 4):
            for brew_path in ('/opt/homebrew/bin/brew', None):
                with self.subTest(step=step, brew=brew_path), tempfile.TemporaryDirectory() as d:
                    auth = os.path.join(d, 'dashboard-auth.json')
                    home = os.path.join(d, 'home')
                    os.makedirs(home, exist_ok=True)
                    fake_bin = os.path.join(d, 'fake-bin')
                    os.makedirs(fake_bin, exist_ok=True)
                    ts_bin = os.path.join(fake_bin, 'tailscale')
                    tsd_bin = os.path.join(fake_bin, 'tailscaled')
                    for p in (ts_bin, tsd_bin):
                        with open(p, 'w', encoding='utf-8') as f:
                            f.write('#!/bin/sh\n')
                        os.chmod(p, 0o755)
                    steps_run = []
                    def fake_run(argv, _brew_path=brew_path, **kwargs):
                        rc = 1 if _brew_path and argv[:3] == [_brew_path, 'uninstall', '--formula'] else 0
                        return subprocess.CompletedProcess(argv, rc, '', 'uninstall failed' if rc else '')
                    try:
                        with mock.patch.object(inst._base, 'AUTH', auth), \
                                mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Darwin', 'HOME': home}), \
                                mock.patch.object(inst, 'find_brew', return_value=brew_path), \
                                mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                                mock.patch.object(inst.subprocess, 'run', side_effect=fake_run), \
                                mock.patch.object(inst, '_step_start_service', side_effect=lambda *_, _s=steps_run: _s.append(2)), \
                                mock.patch.object(inst, '_step_signin', side_effect=lambda *_, _s=steps_run: _s.append(3)), \
                                mock.patch.object(inst, '_step_enable_serve', side_effect=lambda *_, _s=steps_run: _s.append(4)):
                            os.makedirs(inst.ts_state_dir(), mode=0o700, exist_ok=True)
                            with open(inst.ts_socket_path(), 'w', encoding='utf-8') as f:
                                f.write('')
                            plist = inst.launchd_plist_path()
                            os.makedirs(os.path.dirname(plist), exist_ok=True)
                            with open(plist, 'w', encoding='utf-8') as f:
                                f.write('<plist/>\n')
                            inst._update_job(
                                status='running', step=step, managed=True, installedByConveyor=True, method='brew',
                                binPath=ts_bin, tailscaledPath=tsd_bin,
                            )
                            res = inst.cancel_install()
                            self.assertFalse(res['ok'])
                            self.assertFalse(os.path.exists(plist))
                            self.assertFalse(os.path.exists(inst.ts_state_dir()))
                            self.assertFalse(os.path.exists(inst.ts_socket_path()))
                            self.assertTrue(res['install']['managed'])
                            self.assertEqual(res['install']['status'], 'failed')
                            self.assertEqual(res['install']['step'], 2)
                            self.assertEqual(res['install']['failedStep'], 2)
                            with open(inst.ts_job_path(), encoding='utf-8') as f:
                                saved = json.load(f)
                            self.assertEqual(saved.get('failedStep'), 2)

                            code, payload = inst.start_install(8790, 'admin', (), retry=True)
                            self.assertEqual(code, 202, repr(payload))
                            self.assertEqual(payload['install']['step'], 2)
                            with inst._JOB_LOCK:
                                t = inst._ACTIVE_THREAD
                            if t is not None:
                                t.join(timeout=5)
                                self.assertFalse(t.is_alive())
                            self.assertEqual(steps_run, [2, 3, 4])
                    finally:
                        with inst._JOB_LOCK:
                            t = inst._ACTIVE_THREAD
                        if t is not None and t.is_alive():
                            inst._CANCEL_EVENT.set()
                            t.join(timeout=5)
                        inst._CANCEL_EVENT.clear()
                        with inst._JOB_LOCK:
                            inst._ACTIVE_THREAD = None
                            inst._ACTIVE_PROC = None

    def test_job_public_state_reconciles_stale_jobs_after_restart(self):
        # Bug (E3): stale running/waiting-signin job reports active=True forever after a Board restart.
        import json

        import dashboard_server_remote as remote
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            with mock.patch.object(inst._base, 'AUTH', auth):
                # Stale running step 1 -> failed step 1, active=False.
                inst._update_job(status='running', step=1, managed=True)
                pub = inst.job_public_state()
                self.assertEqual(pub['status'], 'failed')
                self.assertEqual(pub['failedStep'], 1)
                self.assertFalse(pub['active'])

                # Stale waiting-signin with Tailscale already signed in -> failed step 4, active=False.
                ts_bin = os.path.join(d, 'fake-tailscale')
                with open(ts_bin, 'w', encoding='utf-8') as f:
                    f.write('#!/bin/sh\n')
                os.chmod(ts_bin, 0o755)
                os.makedirs(os.path.dirname(inst.ts_socket_path()), exist_ok=True)
                with open(inst.ts_socket_path(), 'w', encoding='utf-8') as f:
                    f.write('')
                inst._update_job(status='waiting-signin', step=3, managed=True, binPath=ts_bin, tailscaledPath=ts_bin,
                                 authUrl='https://login.tailscale.com/a/old')
                signed_in_json = json.dumps({'BackendState': 'Running', 'Self': {'DNSName': 'b.ts.net.'},
                                             'CurrentTailnet': {'MagicDNSEnabled': True}, 'CertDomains': ['b.ts.net']})
                with mock.patch.object(remote, '_run_ts_json', return_value=(json.loads(signed_in_json), None)):
                    pub2 = inst.job_public_state()
                self.assertEqual(pub2['status'], 'failed')
                self.assertEqual(pub2['failedStep'], 4)
                self.assertIsNone(pub2['authUrl'])
                self.assertFalse(pub2['active'])

                # Stale waiting-signin when still logged out -> failed step 3, active=False.
                inst._update_job(status='waiting-signin', step=3, managed=True, binPath=ts_bin, tailscaledPath=ts_bin)
                with mock.patch.object(remote, '_run_ts_json', return_value=({'BackendState': 'NeedsLogin'}, None)):
                    pub3 = inst.job_public_state()
                self.assertEqual(pub3['status'], 'failed')
                self.assertEqual(pub3['failedStep'], 3)
                self.assertFalse(pub3['active'])


class SignInBackgroundProcess(unittest.TestCase):
    """Direct tests for Step 3 running `tailscale up --json` in the background and error scrubbing."""

    def _pid_alive(self, pid):
        try:
            os.kill(pid, 0)
            return True
        except ProcessLookupError:
            return False
        except PermissionError:
            return True

    def _reset_inst(self):
        inst._CANCEL_EVENT.clear()
        inst._STOP_EVENT.clear()
        with inst._JOB_LOCK:
            inst._ACTIVE_THREAD = None
            inst._ACTIVE_PROC = None

    def _write_up_stub(self, path, body):
        """Write an executable stand-in `tailscale` script for Step 3 tests."""
        with open(path, 'w', encoding='utf-8') as f:
            f.write('#!/usr/bin/env bash\n' + body)
        os.chmod(path, 0o755)

    def _wait_for_pid_file(self, pid_file, timeout=3.0):
        import time
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if os.path.exists(pid_file):
                with open(pid_file, encoding='utf-8') as f:
                    raw = f.read().strip()
                if raw.isdigit():
                    return int(raw)
            time.sleep(0.02)
        self.fail(f'stand-in tailscale up did not write {pid_file} in time')

    def _wait_for_state(self, pred, timeout=3.0):
        import time
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            j = inst.read_job()
            if pred(j):
                return j
            time.sleep(0.02)
        return inst.read_job()

    def test_signin_stays_waiting_past_30s_shows_link_then_ends_up_and_enters_serve(self):
        # Bug (#4690): _step_signin ran `up --json` with a 30s timeout, failing with Command '[...]' and hiding authUrl.
        import threading
        import time

        import dashboard_server_remote as remote
        import dashboard_server_remote_signin as signin

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            home = os.path.join(d, 'home')
            os.makedirs(home, exist_ok=True)
            ts_bin = os.path.join(d, 'tailscale')
            tsd_bin = os.path.join(d, 'tailscaled')
            pid_file = os.path.join(d, 'up.pid')
            url_from_up = 'https://login.tailscale.com/a/fromup1'
            url_newer = 'https://login.tailscale.com/a/newer2'
            self._write_up_stub(
                ts_bin,
                f'echo $$ > {pid_file!r}\n'
                f'printf \'{{"AuthURL":"{url_from_up}"}}\\n\'\n'
                'exec sleep 120\n',
            )
            self._write_up_stub(tsd_bin, 'exit 0\n')
            real_mono = time.monotonic
            clock_offset = [0.0]
            serve_called = threading.Event()
            status_state = [{'BackendState': 'NeedsLogin', 'AuthURL': ''}]

            def fake_mono():
                return real_mono() + clock_offset[0]

            def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None):
                return dict(status_state[0]), None

            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                    mock.patch.object(inst, '_step_enable_serve', side_effect=lambda *_: serve_called.set()), \
                    mock.patch.object(signin.time, 'monotonic', side_effect=fake_mono), \
                    mock.patch.object(inst.time, 'monotonic', side_effect=fake_mono), \
                    mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                inst._update_job(status='failed', step=3, failedStep=3, managed=True,
                                 binPath=ts_bin, tailscaledPath=tsd_bin)
                code, _ = inst.start_install(8790, 'admin', (), retry=True)
                self.assertEqual(code, 202)
                up_pid = self._wait_for_pid_file(pid_file)
                self.addCleanup(lambda: os.kill(up_pid, 9) if self._pid_alive(up_pid) else None)
                j = self._wait_for_state(lambda x: x.get('authUrl') == url_from_up)
                self.assertEqual(j.get('status'), 'waiting-signin')
                self.assertEqual(j.get('authUrl'), url_from_up)
                # Jump past the old 30s timeout: must stay waiting-signin with the link and `up` still running.
                clock_offset[0] = 60.0
                time.sleep(0.2)
                j2 = inst.read_job()
                self.assertEqual(j2.get('status'), 'waiting-signin', repr(j2))
                self.assertEqual(j2.get('authUrl'), url_from_up)
                self.assertTrue(self._pid_alive(up_pid), 'up process must keep running while waiting')
                # Link update from status --json replaces the old link.
                status_state[0] = {'BackendState': 'NeedsLogin', 'AuthURL': url_newer}
                j3 = self._wait_for_state(lambda x: x.get('authUrl') == url_newer)
                self.assertEqual(j3.get('authUrl'), url_newer)
                # Once status turns Running, `up` is terminated and Step 4 (Serve) runs.
                status_state[0] = {'BackendState': 'Running', 'Self': {'DNSName': 'box.ts.net.'}}
                self.assertTrue(serve_called.wait(timeout=3.0), 'must proceed to Serve step')
                with inst._JOB_LOCK:
                    t = inst._ACTIVE_THREAD
                if t is not None:
                    t.join(timeout=3.0)
                self.assertFalse(self._pid_alive(up_pid), 'up process must be ended after sign-in completes')

    def test_signin_up_exits_zero_keeps_waiting_and_shows_newest_link(self):
        # Bug (#4690): if `up` exits 0 while status is still NeedsLogin, the newest link must stay shown.
        import threading

        import dashboard_server_remote as remote

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            ts_bin = os.path.join(d, 'tailscale')
            url_one = 'https://login.tailscale.com/a/first1'
            url_two = 'https://login.tailscale.com/a/second2'
            self._write_up_stub(ts_bin, f'printf \'{{"AuthURL":"{url_one}"}}\\n\'\nexit 0\n')
            status_state = [{'BackendState': 'NeedsLogin', 'AuthURL': url_one}]

            def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None):
                return dict(status_state[0]), None

            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                t = threading.Thread(target=inst._step_signin, args=(ts_bin,), daemon=True)
                t.start()
                j1 = self._wait_for_state(lambda x: x.get('authUrl') == url_one)
                self.assertEqual(j1.get('status'), 'waiting-signin')
                status_state[0] = {'BackendState': 'NeedsLogin', 'AuthURL': url_two}
                j2 = self._wait_for_state(lambda x: x.get('authUrl') == url_two)
                self.assertEqual(j2.get('authUrl'), url_two)
                status_state[0] = {'BackendState': 'Running', 'Self': {'DNSName': 'box.ts.net.'}}
                t.join(timeout=3.0)
                self.assertFalse(t.is_alive())
                self.assertIsNone(inst.read_job().get('authUrl'))

    def test_signin_up_error_fails_with_last_line_and_no_command_line(self):
        # Bug (#4690): failed `up` must show its last error line with no command line or home path.
        import dashboard_server_remote as remote

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            home = os.path.join(d, 'fake-home')
            os.makedirs(home, exist_ok=True)
            ts_bin = os.path.join(d, 'tailscale')
            tsd_bin = os.path.join(d, 'tailscaled')
            self._write_up_stub(
                ts_bin,
                'echo "first warning line" >&2\n'
                f'echo "fatal: {home}/.config/conveyor/ts.sock rejected auth" >&2\n'
                'exit 1\n',
            )
            self._write_up_stub(tsd_bin, 'exit 0\n')
            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                    mock.patch.object(remote, '_run_ts_json', return_value=({'BackendState': 'NeedsLogin'}, None)):
                inst._update_job(status='failed', step=3, failedStep=3, managed=True,
                                 binPath=ts_bin, tailscaledPath=tsd_bin)
                code, _ = inst.start_install(8790, 'admin', (), retry=True)
                self.assertEqual(code, 202)
                j = self._wait_for_state(lambda x: x.get('status') == 'failed' and x.get('error'))
                with inst._JOB_LOCK:
                    t = inst._ACTIVE_THREAD
                if t is not None:
                    t.join(timeout=3.0)
                self.assertEqual(j['failedStep'], 3)
                self.assertIn('rejected auth', j['error'])
                self.assertNotIn('first warning line', j['error'])
                self.assertNotIn(home, j['error'])
                self.assertNotIn("Command '", j['error'])
                self.assertNotIn('--socket=', j['error'])

    def test_signin_cancel_and_restart_stop_up_process(self):
        # Bug (#4690): Cancel or Board restart during Step 3 must leave no `up` process alive,
        # and restart must keep the managed service so Try again resumes with status --json's link.
        import dashboard_server_remote as remote

        for mode in ('cancel', 'restart'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as d:
                self._reset_inst()
                auth = os.path.join(d, 'dashboard-auth.json')
                home = os.path.join(d, 'home')
                os.makedirs(home, exist_ok=True)
                fake_bin = os.path.join(d, 'bin')
                os.makedirs(fake_bin, exist_ok=True)
                ts_bin = os.path.join(fake_bin, 'tailscale')
                tsd_bin = os.path.join(fake_bin, 'tailscaled')
                pid_file = os.path.join(d, 'up.pid')
                url_st = 'https://login.tailscale.com/a/fromstatus'
                self._write_up_stub(
                    ts_bin,
                    f'echo $$ > {pid_file!r}\n'
                    'exec sleep 120\n',
                )
                self._write_up_stub(tsd_bin, 'exit 0\n')
                with mock.patch.object(inst._base, 'AUTH', auth), \
                        mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Linux', 'HOME': home, 'XDG_CONFIG_HOME': os.path.join(d, 'xdg')}), \
                        mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                        mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                        mock.patch.object(inst.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, '', '')), \
                        mock.patch.object(remote, '_run_ts_json', return_value=({'BackendState': 'NeedsLogin', 'AuthURL': url_st}, None)):
                    os.makedirs(inst.ts_state_dir(), mode=0o700, exist_ok=True)
                    with open(inst.ts_socket_path(), 'w', encoding='utf-8') as f:
                        f.write('')
                    inst._update_job(status='failed', step=3, failedStep=3, managed=True,
                                     binPath=ts_bin, tailscaledPath=tsd_bin)
                    code, _ = inst.start_install(8790, 'admin', (), retry=True)
                    self.assertEqual(code, 202)
                    up_pid = self._wait_for_pid_file(pid_file)
                    self.addCleanup(lambda p=up_pid: os.kill(p, 9) if self._pid_alive(p) else None)
                    self._wait_for_state(lambda x, _u=url_st: x.get('status') == 'waiting-signin' and x.get('authUrl') == _u)
                    if mode == 'cancel':
                        inst.cancel_install()
                        self.assertFalse(self._pid_alive(up_pid), 'Cancel must leave no up process')
                        self.assertFalse(os.path.exists(inst.ts_state_dir()))
                    else:
                        inst.stop_active_proc()
                        self.assertFalse(self._pid_alive(up_pid), 'Board shutdown must leave no up process')
                        self.assertTrue(os.path.isdir(inst.ts_state_dir()), 'restart must keep managed state dir')
                        # After restart, job_public_state marks waiting-signin as failed step 3 for Try again.
                        pub = inst.job_public_state()
                        self.assertEqual((pub['status'], pub['failedStep']), ('failed', 3))
                        # Try again resumes Step 3 and shows the link from status --json.
                        if os.path.exists(pid_file):
                            os.remove(pid_file)
                        code2, _ = inst.start_install(8790, 'admin', (), retry=True)
                        self.assertEqual(code2, 202)
                        up_pid2 = self._wait_for_pid_file(pid_file)
                        self.addCleanup(lambda p=up_pid2: os.kill(p, 9) if self._pid_alive(p) else None)
                        j_retry = self._wait_for_state(lambda x, _u=url_st: x.get('status') == 'waiting-signin' and x.get('authUrl') == _u)
                        self.assertEqual(j_retry['authUrl'], url_st)
                        inst.stop_active_proc()
                self._reset_inst()

    def test_timeout_and_error_scrubbing_hide_commands_and_home_paths(self):
        # Bug (#4690): TimeoutExpired in another step or _run_ts_json error exposes argv and home paths.
        import dashboard_server_remote as remote
        import dashboard_server_remote_signin as signin

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            home = os.path.join(d, 'my-home')
            os.makedirs(home, exist_ok=True)
            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(inst, '_step_install',
                                      side_effect=subprocess.TimeoutExpired([f'{home}/brew', 'install'], 300)):
                inst._run_job(1, 8790, 'admin', ())
                j = inst.read_job()
                self.assertEqual(j['failedStep'], 1)
                self.assertEqual(j['error'], 'Getting Tailscale took too long.')
                self.assertNotIn(home, j['error'])
                self.assertNotIn('Command', j['error'])

            raw = f"Command '['{home}/tailscale', '--socket={home}/ts.sock', 'up']' timed out after 30 seconds"
            scrubbed = signin.scrub_error_text(raw)
            self.assertNotIn(home, scrubbed)
            self.assertNotIn('--socket=', scrubbed)
            self.assertNotIn("['", scrubbed)

            fake_proc = subprocess.CompletedProcess([], 1, '', f'denied for {home}/ts.sock')
            with mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(remote, '_run_ts', return_value=fake_proc):
                _, err = remote._run_ts_json(f'{home}/tailscale', [f'--socket={home}/ts.sock', 'status', '--json'])
            self.assertIn('denied for', err)
            self.assertNotIn(home, err)
            self.assertNotIn('--socket=', err)

    def test_signin_up_error_as_status_turns_running_succeeds(self):
        # Bug (#4690): if `up` exits non-zero right as status turns Running, Step 3 must succeed.
        import dashboard_server_remote as remote

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            ts_bin = os.path.join(d, 'tailscale')
            self._write_up_stub(ts_bin, 'echo "late error" >&2\nexit 1\n')
            calls = [0]

            def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None):
                calls[0] += 1
                if calls[0] == 1:
                    return {'BackendState': 'NeedsLogin'}, None
                return {'BackendState': 'Running', 'Self': {'DNSName': 'box.ts.net.'}}, None

            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                inst._step_signin(ts_bin)
                self.assertIsNone(inst.read_job().get('authUrl'))

    def test_sibling_subprocess_errors_hide_commands_and_home_paths(self):
        # Bug (F1 follow-up to #4690): sibling Serve/uninstall/logout error handlers leak raw
        # TimeoutExpired command lines, --socket flags, or home-folder paths to the Remote access page.
        import dashboard_server_remote as remote

        self._reset_inst()
        self.addCleanup(self._reset_inst)

        class _FakeHandler:
            def __init__(self):
                self.server = SimpleNamespace(server_address=('127.0.0.1', 8790))

            def json_reply(self, code, payload, _headers=None):
                return code, payload

        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            home = os.path.join(d, 'my-home')
            os.makedirs(home, exist_ok=True)
            sock_flag = f'--socket={home}/ts.sock'
            ts_bin = f'{home}/tailscale'
            brew_bin = f'{home}/brew'
            ready_info = (
                {'fqdn': 'box.ts.net', 'running': True, 'magicDns': True, 'certReady': True},
                {
                    'ports': {
                        '443': {'status': 'free', 'owned': False, 'conflict': False, 'funnel': False},
                        '8443': {'status': 'free', 'owned': False, 'conflict': False, 'funnel': False},
                    },
                    'ownedPort': None,
                    'funnelActive': False,
                    'tcpForwardAlert': False,
                    'alerts': [],
                },
            )
            handler = _FakeHandler()

            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home, 'CONVEYOR_HOST_OS': 'Darwin'}):
                # _turn_serve_off: TimeoutExpired, OSError with home path, nonzero stderr with home path.
                with mock.patch.object(remote, '_run_ts',
                                       side_effect=subprocess.TimeoutExpired([ts_bin, sock_flag, 'serve', '--https=443', 'off'], 15)):
                    err = remote._turn_serve_off(ts_bin, 443, base_args=[sock_flag])
                self.assertIn('timed out', err)
                self.assertNotIn(home, err)
                self.assertNotIn('--socket=', err)
                self.assertNotIn('Command', err)

                with mock.patch.object(remote, '_run_ts', side_effect=OSError(None, f'denied at {home}/ts.sock')):
                    err = remote._turn_serve_off(ts_bin, 443, base_args=[sock_flag])
                self.assertIn('denied at', err)
                self.assertNotIn(home, err)

                with mock.patch.object(remote, '_run_ts',
                                       return_value=subprocess.CompletedProcess([], 1, '', f'failed {sock_flag} at {home}/ts.sock')):
                    err = remote._turn_serve_off(ts_bin, 443, base_args=[sock_flag])
                self.assertIn('failed', err)
                self.assertNotIn(home, err)
                self.assertNotIn('--socket=', err)

                # _remote_enable: TimeoutExpired, 502 nonzero stderr, 403 Linux operator-denial stderr.
                with mock.patch.object(remote, 'find_tailscale', return_value=ts_bin), \
                        mock.patch.object(remote, '_check_enable_ready', return_value=(ready_info, None)), \
                        mock.patch.object(remote, '_tailscale_target', return_value=(ts_bin, [], False)):
                    with mock.patch.object(remote, '_run_ts',
                                           side_effect=subprocess.TimeoutExpired([ts_bin, sock_flag, 'serve', '--bg'], 15)):
                        code, body = remote._remote_enable(handler, 'admin', False)
                    self.assertEqual(code, 502)
                    self.assertIn('timed out', body['error'])
                    self.assertNotIn(home, body['error'])
                    self.assertNotIn('--socket=', body['error'])
                    self.assertNotIn('Command', body['error'])

                    with mock.patch.object(remote, '_run_ts',
                                           return_value=subprocess.CompletedProcess([], 1, '', f'serve err {sock_flag} {home}/ts.sock')):
                        code, body = remote._remote_enable(handler, 'admin', False)
                    self.assertEqual(code, 502)
                    self.assertIn('serve err', body['error'])
                    self.assertNotIn(home, body['error'])
                    self.assertNotIn('--socket=', body['error'])

                    with mock.patch.object(remote.sys, 'platform', 'linux'), \
                            mock.patch.object(remote, '_run_ts',
                                               return_value=subprocess.CompletedProcess([], 1, '', f'access denied for {home}/ts.sock')):
                        code, body = remote._remote_enable(handler, 'admin', False)
                    self.assertEqual(code, 403)
                    self.assertTrue(body.get('permissionRequired'))
                    self.assertIn('access denied', body['error'])
                    self.assertNotIn(home, body['error'])

                # _uninstall_brew_formula: TimeoutExpired and OSError with home path.
                job = {'installedByConveyor': True, 'method': 'brew'}
                with mock.patch.object(inst, 'find_brew', return_value=brew_bin):
                    with mock.patch.object(inst.subprocess, 'run',
                                           side_effect=subprocess.TimeoutExpired([brew_bin, 'uninstall', '--formula', 'tailscale'], 300)):
                        ok, err = inst._uninstall_brew_formula(job)
                    self.assertFalse(ok)
                    self.assertIn('timed out', err)
                    self.assertNotIn(home, err)
                    self.assertNotIn('Command', err)

                    with mock.patch.object(inst.subprocess, 'run', side_effect=OSError(None, f'brew missing at {home}/bin')):
                        ok, err = inst._uninstall_brew_formula(job)
                    self.assertFalse(ok)
                    self.assertIn('brew missing', err)
                    self.assertNotIn(home, err)

                # remove_managed logout: TimeoutExpired and OSError with home path.
                stub_ts = os.path.join(d, 'stub-ts')
                self._write_up_stub(stub_ts, 'exit 0\n')
                for exc, want in (
                    (subprocess.TimeoutExpired([stub_ts, f'--socket={inst.ts_socket_path()}', 'logout'], 15), 'timed out'),
                    (OSError(None, f'logout boom at {home}/ts.sock'), 'logout boom'),
                ):
                    os.makedirs(inst.ts_state_dir(), mode=0o700, exist_ok=True)
                    with open(inst.ts_socket_path(), 'w', encoding='utf-8') as f:
                        f.write('')
                    inst._update_job(status='connected', managed=True, installedByConveyor=False,
                                     binPath=stub_ts, tailscaledPath=stub_ts)
                    with mock.patch.object(remote, '_run_ts_json', return_value=({}, None)), \
                            mock.patch.object(inst, '_stop_and_remove_service'), \
                            mock.patch.object(inst.subprocess, 'run', side_effect=exc):
                        res = inst.remove_managed(8790, ())
                    self.assertTrue(res['removed'])
                    warn = res['warnings'][0]
                    self.assertIn(want, warn)
                    self.assertNotIn(home, warn)
                    self.assertNotIn('--socket=', warn)
                    self.assertNotIn('Command', warn)

    def test_serve_finally_stops_active_proc_on_interrupt_and_selector_error(self):
        # Bug (F2 follow-up to #4690): serve() skips _shutdown_server() on SIGINT or selector error
        # and fails to call _remote_install.stop_active_proc(), leaving tailscale up running.
        for exc in (KeyboardInterrupt(), OSError('select boom')):
            with self.subTest(exc=type(exc).__name__):
                stop_proc = mock.MagicMock()
                shutdown = mock.MagicMock()
                fake_srv = mock.MagicMock()
                fake_srv.serve_forever.return_value = None
                fake_sel = mock.MagicMock()
                fake_sel.__enter__.return_value = fake_sel
                fake_sel.__exit__.return_value = False
                fake_sel.select.side_effect = exc
                fake_poller = mock.MagicMock()
                fake_feed = mock.MagicMock()
                old_feed = ds._feed.FEED[0]
                old_poller = ds._projects_pending.POLLER[0]
                self.addCleanup(lambda f=old_feed, p=old_poller: (
                    ds._feed.FEED.__setitem__(0, f),
                    ds._projects_pending.POLLER.__setitem__(0, p),
                ))

                with mock.patch.object(ds.os.path, 'exists', return_value=True), \
                        mock.patch.object(ds.ssl, 'SSLContext', return_value=mock.MagicMock()), \
                        mock.patch.object(ds, 'Server', return_value=fake_srv), \
                        mock.patch.object(ds._feed, 'Feed', return_value=fake_feed), \
                        mock.patch.object(ds._projects_pending, 'PendingProjects', return_value=fake_poller), \
                        mock.patch.object(ds._webpush.PUSH_SERVICE, 'start'), \
                        mock.patch.object(ds._webpush.PUSH_SERVICE, 'stop'), \
                        mock.patch.object(ds._remote_install, 'stop_active_proc', stop_proc), \
                        mock.patch.object(ds, '_shutdown_server', shutdown), \
                        mock.patch.object(ds.selectors, 'DefaultSelector', return_value=fake_sel), \
                        self.assertRaises(type(exc)):
                    ds.serve(8790, '.')

                shutdown.assert_not_called()
                fake_poller.stop.assert_called_once()
                stop_proc.assert_called_once()


if __name__ == '__main__':
    unittest.main()
