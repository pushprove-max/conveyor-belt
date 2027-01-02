# SPDX-License-Identifier: Apache-2.0
"""Direct tests for managed Tailscale Step 3 sign-in polling, background `tailscale up --json`,
link reuse/expiry, error scrubbing, and server shutdown cleanup."""
import json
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
            status_state = [{'BackendState': 'NeedsLogin', 'AuthURL': ''}]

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
        # and restart must keep the managed service so Try again resumes Step 3 cleanly.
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
                url_st = 'https://login.tailscale.com/a/fromup'
                self._write_up_stub(
                    ts_bin,
                    f'echo $$ > {pid_file!r}\n'
                    f'printf \'{{"AuthURL":"{url_st}"}}\\n\'\n'
                    'exec sleep 120\n',
                )
                self._write_up_stub(tsd_bin, 'exit 0\n')
                with mock.patch.object(inst._base, 'AUTH', auth), \
                        mock.patch.dict(os.environ, {'CONVEYOR_HOST_OS': 'Linux', 'HOME': home, 'XDG_CONFIG_HOME': os.path.join(d, 'xdg')}), \
                        mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                        mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                        mock.patch.object(inst.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, '', '')), \
                        mock.patch.object(remote, '_run_ts_json', return_value=({'BackendState': 'NeedsLogin'}, None)):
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

    def test_signin_keeps_valid_link_without_calling_up_and_proceeds_when_running(self):
        # Bug (#4692): Try again always ran `tailscale up --json`, replacing a still-good NeedsLogin link.
        import threading

        import dashboard_server_remote as remote
        import dashboard_server_remote_signin as signin

        for source in ('prefs', 'status'):
            with self.subTest(source=source), tempfile.TemporaryDirectory() as d:
                self._reset_inst()
                auth = os.path.join(d, 'dashboard-auth.json')
                home = os.path.join(d, 'home')
                os.makedirs(home, exist_ok=True)
                ts_bin = os.path.join(d, 'tailscale')
                tsd_bin = os.path.join(d, 'tailscaled')
                up_log = os.path.join(d, 'up.log')
                url_good = 'https://login.tailscale.com/a/keepgood1'
                self._write_up_stub(ts_bin, f'echo "$*" >> {up_log!r}\nexit 1\n')
                self._write_up_stub(tsd_bin, 'exit 0\n')
                seen_at = 1000.0
                now_val = [seen_at + 600.0]
                serve_called = threading.Event()
                status_state = [{'BackendState': 'NeedsLogin', 'AuthURL': url_good}]
                if source == 'status':
                    status_state[0]['WantRunning'] = True
                ts_calls = []

                def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None,
                                     _calls=ts_calls, _state=status_state, _src=source):
                    _calls.append(list(args))
                    if args[-2:] == ['debug', 'prefs']:
                        if _src == 'status':
                            raise AssertionError('debug prefs unnecessary when status carries WantRunning bool')
                        return {'WantRunning': True}, None
                    return dict(_state[0]), None

                with mock.patch.object(inst._base, 'AUTH', auth), \
                        mock.patch.dict(os.environ, {'HOME': home}), \
                        mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                        mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                        mock.patch.object(inst, '_step_enable_serve', side_effect=lambda *_, _e=serve_called: _e.set()), \
                        mock.patch.object(signin.time, 'time', side_effect=lambda _n=now_val: _n[0]), \
                        mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                    inst._update_job(
                        status='failed', step=3, failedStep=3, managed=True,
                        binPath=ts_bin, tailscaledPath=tsd_bin,
                        authUrlSeen=url_good, authUrlSeenAt=seen_at,
                    )
                    code, _ = inst.start_install(8790, 'admin', (), retry=True)
                    self.assertEqual(code, 202)
                    j = self._wait_for_state(
                        lambda x, _u=url_good: x.get('status') == 'waiting-signin' and x.get('authUrl') == _u
                    )
                    self.assertEqual(j.get('authUrl'), url_good)
                    self.assertFalse(j.get('authUrlReplaced'))
                    self.assertEqual(j.get('authUrlSeenAt'), seen_at, 'keeping a link must not reset its first-seen time')
                    self.assertFalse(os.path.exists(up_log), 'tailscale up must not be called for a valid kept link')
                    status_state[0] = {'BackendState': 'Running', 'Self': {'DNSName': 'box.ts.net.'}}
                    self.assertTrue(serve_called.wait(timeout=3.0), 'must proceed to Serve step when status turns Running')
                    with inst._JOB_LOCK:
                        t = inst._ACTIVE_THREAD
                    if t is not None:
                        t.join(timeout=3.0)
                    self.assertFalse(os.path.exists(up_log))
                    done = inst.read_job()
                    self.assertIsNone(done.get('authUrl'))
                    self.assertIsNone(done.get('authUrlSeen'))
                    self.assertIsNone(done.get('authUrlSeenAt'))
                self._reset_inst()

    def test_signin_no_link_calls_up_once_and_shows_its_link(self):
        # Bug (#4692): when status --json has no link, `up` must run once and show its link without calling debug prefs.
        import dashboard_server_remote as remote

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            home = os.path.join(d, 'home')
            os.makedirs(home, exist_ok=True)
            ts_bin = os.path.join(d, 'tailscale')
            tsd_bin = os.path.join(d, 'tailscaled')
            up_log = os.path.join(d, 'up.log')
            url_from_up = 'https://login.tailscale.com/a/onlyup1'
            self._write_up_stub(
                ts_bin,
                f'echo "$*" >> {up_log!r}\n'
                f'printf \'{{"AuthURL":"{url_from_up}"}}\\n\'\n'
                'exec sleep 120\n',
            )
            self._write_up_stub(tsd_bin, 'exit 0\n')
            ts_calls = []

            def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None):
                ts_calls.append(list(args))
                return {'BackendState': 'NeedsLogin', 'AuthURL': ''}, None

            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                    mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                inst._update_job(status='failed', step=3, failedStep=3, managed=True,
                                 binPath=ts_bin, tailscaledPath=tsd_bin)
                code, _ = inst.start_install(8790, 'admin', (), retry=True)
                self.assertEqual(code, 202)
                j = self._wait_for_state(lambda x: x.get('authUrl') == url_from_up)
                self.assertEqual(j.get('authUrl'), url_from_up)
                self.assertFalse(j.get('authUrlReplaced'))
                inst.stop_active_proc()
                with inst._JOB_LOCK:
                    t = inst._ACTIVE_THREAD
                if t is not None:
                    t.join(timeout=3.0)
            with open(up_log, encoding='utf-8') as f:
                up_lines = [ln.strip() for ln in f if ln.strip()]
            self.assertEqual(len(up_lines), 1, repr(up_lines))
            self.assertIn('up --json', up_lines[0])
            self.assertFalse(any(c[-2:] == ['debug', 'prefs'] for c in ts_calls), repr(ts_calls))

    def test_signin_replaces_when_not_want_running_never_shows_old_link(self):
        # Bug (#4692): when WantRunning is false and `up` replaces a link, the page must never show the old link.
        import dashboard_server_remote as remote

        self._reset_inst()
        self.addCleanup(self._reset_inst)
        with tempfile.TemporaryDirectory() as d:
            auth = os.path.join(d, 'dashboard-auth.json')
            home = os.path.join(d, 'home')
            os.makedirs(home, exist_ok=True)
            ts_bin = os.path.join(d, 'tailscale')
            tsd_bin = os.path.join(d, 'tailscaled')
            url_old = 'https://login.tailscale.com/a/olddead1'
            url_new = 'https://login.tailscale.com/a/newfresh1'
            self._write_up_stub(
                ts_bin,
                f'printf \'{{"AuthURL":"{url_old}"}}\\n\'\n'
                'sleep 0.15\n'
                f'printf \'{{"AuthURL":"{url_new}"}}\\n\'\n'
                'exec sleep 120\n',
            )
            self._write_up_stub(tsd_bin, 'exit 0\n')
            seen_auth_urls = []
            orig_update = inst._update_job

            def spy_update(**fields):
                if 'authUrl' in fields:
                    seen_auth_urls.append(fields['authUrl'])
                return orig_update(**fields)

            def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None):
                if args[-2:] == ['debug', 'prefs']:
                    return {'WantRunning': False}, None
                return {'BackendState': 'NeedsLogin', 'AuthURL': url_old}, None

            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                    mock.patch.object(inst, '_update_job', side_effect=spy_update), \
                    mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                inst._update_job(status='failed', step=3, failedStep=3, managed=True,
                                 binPath=ts_bin, tailscaledPath=tsd_bin)
                code, _ = inst.start_install(8790, 'admin', (), retry=True)
                self.assertEqual(code, 202)
                j = self._wait_for_state(lambda x: x.get('authUrl') == url_new)
                self.assertEqual(j.get('authUrl'), url_new)
                self.assertFalse(j.get('authUrlReplaced'))
                inst.stop_active_proc()
                with inst._JOB_LOCK:
                    t = inst._ACTIVE_THREAD
                if t is not None:
                    t.join(timeout=3.0)
            self.assertNotIn(url_old, seen_auth_urls, f'old link must never be published: {seen_auth_urls!r}')
            self.assertIn(url_new, seen_auth_urls)

    def test_signin_replaces_expired_link_and_sets_replaced_flag(self):
        # Bug (#4692): a link first seen over 30 minutes ago must be replaced by `up`, never shown, and flagged.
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
            url_old = 'https://login.tailscale.com/a/expiredold1'
            url_new = 'https://login.tailscale.com/a/replacednew1'
            self._write_up_stub(
                ts_bin,
                f'printf \'{{"AuthURL":"{url_new}"}}\\n\'\n'
                'exec sleep 120\n',
            )
            self._write_up_stub(tsd_bin, 'exit 0\n')
            seen_auth_urls = []
            orig_update = inst._update_job

            def spy_update(**fields):
                if 'authUrl' in fields:
                    seen_auth_urls.append(fields['authUrl'])
                return orig_update(**fields)

            def fake_run_ts_json(ts_path, args, timeout=15, allow_empty=False, base_args=None):
                if args[-2:] == ['debug', 'prefs']:
                    return {'WantRunning': True}, None
                return {'BackendState': 'NeedsLogin', 'AuthURL': url_old}, None

            seen_at = 1000.0
            now_val = seen_at + signin.AUTH_URL_MAX_AGE_SECONDS + 1.0
            with mock.patch.object(inst._base, 'AUTH', auth), \
                    mock.patch.dict(os.environ, {'HOME': home}), \
                    mock.patch.object(inst, 'SIGNIN_POLL_SECONDS', 0.05), \
                    mock.patch.object(inst, 'find_system_tailscale', return_value=None), \
                    mock.patch.object(inst, '_update_job', side_effect=spy_update), \
                    mock.patch.object(signin.time, 'time', return_value=now_val), \
                    mock.patch.object(remote, '_run_ts_json', side_effect=fake_run_ts_json):
                inst._update_job(
                    status='failed', step=3, failedStep=3, managed=True,
                    binPath=ts_bin, tailscaledPath=tsd_bin,
                    authUrlSeen=url_old, authUrlSeenAt=seen_at,
                )
                code, _ = inst.start_install(8790, 'admin', (), retry=True)
                self.assertEqual(code, 202)
                j = self._wait_for_state(lambda x: x.get('authUrl') == url_new)
                self.assertEqual(j.get('authUrl'), url_new)
                self.assertTrue(j.get('authUrlReplaced'))
                self.assertEqual(j.get('authUrlSeen'), url_new)
                self.assertEqual(j.get('authUrlSeenAt'), now_val)
                inst.stop_active_proc()
                with inst._JOB_LOCK:
                    t = inst._ACTIVE_THREAD
                if t is not None:
                    t.join(timeout=3.0)
            self.assertNotIn(url_old, seen_auth_urls, f'expired link must never be published: {seen_auth_urls!r}')
            self.assertIn(url_new, seen_auth_urls)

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

    def test_managed_uninstall_skips_serve_off_on_damaged_store(self):
        # Bug: remove_managed() drops the Serve hostname check (exp_host=None) when AUTH fails to parse,
        # turning off a Serve proxy for a hostname that differs from the saved one.
        port = 8790
        serve_cfg = {
            'TCP': {'443': {'HTTPS': True}},
            'Web': {
                'other.example.ts.net:443': {
                    'Handlers': {'/': {'Proxy': f'https+insecure://127.0.0.1:{port}'}},
                },
            },
        }
        raw_damaged = b'{"remote":{"origin":"https://saved.example.ts.net","port":443},"extra":NaN}'
        with tempfile.TemporaryDirectory() as d:
            auth_path = os.path.join(d, 'dashboard-auth.json')
            with open(auth_path, 'wb') as f:
                f.write(raw_damaged)
            ts_dir = os.path.join(d, 'tailscale')
            os.makedirs(os.path.join(ts_dir, 'state'), mode=0o700, exist_ok=True)
            with open(os.path.join(ts_dir, 'tailscaled.sock'), 'w', encoding='utf-8') as f:
                f.write('')
            bin_dir = os.path.join(d, 'bin')
            os.makedirs(bin_dir, exist_ok=True)
            ts_log = os.path.join(d, 'ts.log')
            ts_stub = os.path.join(bin_dir, 'tailscale')
            # stub: records tailscale invocations and returns canned serve status JSON for a mismatched host.
            self._write_up_stub(
                ts_stub,
                f'printf "%s\\n" "$*" >> {json.dumps(ts_log)}\n'
                'if [[ "${1:-}" == --socket=* ]]; then shift; fi\n'
                f'if [[ "$*" == "serve status --json" ]]; then printf \'%s\\n\' {json.dumps(json.dumps(serve_cfg))}; exit 0; fi\n'
                'if [[ "${1:-}" == "serve" && "${2:-}" == --https=* && "${3:-}" == "off" ]]; then exit 0; fi\n'
                'if [[ "${1:-}" == "logout" ]]; then exit 0; fi\n'
                'exit 1\n',
            )
            # stub: prevents remove_managed() from calling the host systemd user manager.
            self._write_up_stub(os.path.join(bin_dir, 'systemctl'), 'exit 0\n')
            with open(os.path.join(d, 'tailscale-install.json'), 'w', encoding='utf-8') as f:
                json.dump({'managed': True, 'installedByConveyor': False,
                           'binPath': ts_stub, 'tailscaledPath': ts_stub}, f)
            env = dict(
                os.environ,
                HOME=d,
                XDG_CONFIG_HOME=os.path.join(d, 'config'),
                CONVEYOR_HOST_OS='Linux',
                CONVEYOR_DASHBOARD_AUTH=auth_path,
                CONVEYOR_DASHBOARD_PORT=str(port),
                PATH=f'{bin_dir}:{os.environ["PATH"]}',
            )
            res = subprocess.run(
                [sys.executable, os.path.join(SCRIPTS, 'dashboard_server_remote.py'), 'uninstall', '--port', str(port)],
                env=env, capture_output=True, text=True, check=False,
            )
            with open(ts_log, encoding='utf-8') as f:
                logged = f.read()
            with open(auth_path, 'rb') as f:
                after_bytes = f.read()
            self.assertEqual(res.returncode, 1, f'stderr={res.stderr!r}')
            self.assertIn(auth_path, res.stderr)
            self.assertIn('could not read remote config', res.stderr)
            self.assertIn('serve status --json', logged)
            self.assertIn('logout', logged)
            self.assertNotIn('serve --https=443 off', logged)
            self.assertEqual(after_bytes, raw_damaged)

    def test_validate_auth_url_allowlist(self):
        # Bug: lookalike or non-HTTPS URLs pass authUrl validation.
        val = ds._remote_install.validate_auth_url
        self.assertEqual(val('https://login.tailscale.com/a/12345'), 'https://login.tailscale.com/a/12345')
        for bad in (
            'http://login.tailscale.com/a/12345',
            'https://login.tailscale.com.evil.example/a/12345',
            'https://evil.example/login.tailscale.com/a/12345',
            'https://login.tailscale.com@evil.example/a/12345',
            'https://login.tailscale.com/a/12345\\bad',
            'https://login.tailscale.com/a/12345\nx',
            '',
            None,
        ):
            self.assertIsNone(val(bad), f'must reject {bad!r}')


if __name__ == '__main__':
    unittest.main()
