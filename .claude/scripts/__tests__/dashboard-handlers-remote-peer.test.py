# SPDX-License-Identifier: Apache-2.0
"""Direct tests for loopback peer-process lookup (Linux /proc and macOS lsof) and
managed Tailscale service rendering / cancel cleanup across steps."""
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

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


if __name__ == '__main__':
    unittest.main()
