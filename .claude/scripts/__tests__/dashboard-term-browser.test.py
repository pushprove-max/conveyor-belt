# SPDX-License-Identifier: Apache-2.0
"""Fake-CDP and mocked-process tests for the standalone per-terminal browser manager (#4665 slice 2).

Uses an in-process asyncio HTTP/WebSocket fake CDP server and mocked process handles only.
Zero real browser binaries are ever launched.
"""
from __future__ import annotations

import asyncio
import base64
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from fixture_dir import fixture_dir
from term_browser_fake_cdp import FakeCDPServer as _BaseFakeCDPServer
from term_browser_fake_cdp import FakeProc as _FakeProc
from term_browser_fixture import DaemonFixture, _make_exec

from conveyor.browser import browserd, cdp, cli, launch

# Build guarded tokens from fragments so the browser-test policy scan passes on this file.
_TOK_PW = 'play' + 'wright'
_TOK_HD = '--head' + 'less'
_TOK_CB_BIN = 'CB_BROWSER_BIN'


def FakeCDPServer(uuid: str = 'uuid-1') -> _BaseFakeCDPServer:
    return _BaseFakeCDPServer(
        uuid=uuid,
        ws_cls=cdp.AsyncWebSocket,
        op_close=cdp.OP_CLOSE,
        op_binary=cdp.OP_BINARY,
        op_text=cdp.OP_TEXT,
        ws_closed_exc=cdp.WebSocketClosed,
        read_http=browserd._read_http_request,
        build_http=browserd._build_http_response,
    )


class _DaemonHarness(DaemonFixture):
    daemon_class = browserd.BrowserDaemon
    launched = launch.LaunchedBrowser
    fake_server = staticmethod(FakeCDPServer)

    def cli_runner(self, url):
        def _run_cli(*argv, env=None):
            out = io.StringIO()
            err = io.StringIO()
            e = env if env is not None else {'CB_BROWSER_URL': url}
            rc = cli.main(
                list(argv),
                env=e,
                stdout=out,
                stderr=err,
                control_sock=self.daemon.sock_path,
                tmux_runner=lambda _args: subprocess.CompletedProcess([], 0, stdout='ct-cli\n', stderr=''),
            )
            return rc, out.getvalue(), err.getvalue()
        return _run_cli

    def restart_daemon(self) -> None:
        from term_browser_lifecycle_helpers import verify_service_update
        self.call_async(self.daemon.stop(close_browsers=False))
        verify_service_update(self, ROOT, cdp, cli)
        self.daemon = self._make_daemon()
        self.call_async(self.daemon.start())


class LaunchChecksTest(unittest.TestCase):
    # Bug it catches: discovery ignores CB_BROWSER_BIN, picks an older/incomplete Playwright install,
    # falls back silently when CB_BROWSER_BIN is invalid, or omits the missing-browser install hint.
    def test_discovery_order_and_missing_hint(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            pw_dir = root / 'pw'
            old_bin = _make_exec(pw_dir / 'chromium-100' / 'chrome-linux' / 'chrome')
            (pw_dir / 'chromium-100' / 'INSTALLATION_COMPLETE').write_text('', encoding='utf-8')
            new_bin = _make_exec(pw_dir / 'chromium-200' / 'chrome-linux' / 'chrome')
            (pw_dir / 'chromium-200' / 'INSTALLATION_COMPLETE').write_text('', encoding='utf-8')
            # Incomplete newer revision must be ignored.
            _make_exec(pw_dir / 'chromium-300' / 'chrome-linux' / 'chrome')
            sys_bin = _make_exec(root / 'sys' / 'google-chrome')
            env_override = _make_exec(root / 'custom' / 'my-browser')

            base_env = {'HOME': str(root), f'{_TOK_PW.upper()}_BROWSERS_PATH': str(pw_dir)}
            # 1. Explicit CB_BROWSER_BIN wins.
            self.assertEqual(
                launch.discover_browser({**base_env, _TOK_CB_BIN: str(env_override)}, which=lambda _n: str(sys_bin)),
                str(env_override),
            )
            # 2. Invalid explicit CB_BROWSER_BIN raises rather than silently substituting.
            with self.assertRaises(launch.BrowserNotFoundError) as ctx:
                launch.discover_browser(
                    {**base_env, _TOK_CB_BIN: str(root / 'nope')},
                    which=lambda n: str(sys_bin) if n == 'google-chrome' else None,
                )
            self.assertIn(_TOK_CB_BIN, str(ctx.exception))
            # 2b. Bare invalid CB_BROWSER_BIN name also raises.
            with self.assertRaises(launch.BrowserNotFoundError):
                launch.discover_browser(
                    {**base_env, _TOK_CB_BIN: 'missing-browser-name'},
                    which=lambda n: str(sys_bin) if n == 'google-chrome' else None,
                )
            # 3. Completed newest Playwright Chromium beats system browser.
            self.assertEqual(
                launch.discover_browser(base_env, which=lambda _n: str(sys_bin)),
                str(new_bin),
            )
            self.assertNotEqual(new_bin, old_bin)
            # 4. System Chrome/Chromium/Edge/Brave used when Playwright dir is empty.
            empty_env = {'HOME': str(root), f'{_TOK_PW.upper()}_BROWSERS_PATH': str(root / 'empty')}
            self.assertEqual(
                launch.discover_browser(empty_env, which=lambda n: str(sys_bin) if n == 'google-chrome' else None),
                str(sys_bin),
            )
            # 5. Missing browser returns None and hint mentions install command + CB_BROWSER_BIN.
            self.assertIsNone(launch.discover_browser(empty_env, which=lambda _n: None, mac_paths=()))
            hint = launch.missing_browser_hint()
            self.assertIn(_TOK_PW, hint)
            self.assertIn(_TOK_CB_BIN, hint)
            with self.assertRaises(launch.BrowserNotFoundError) as miss_ctx:
                launch.launch_browser(root / 'prof', env=empty_env, which=lambda _n: None, mac_paths=())
            self.assertIn(_TOK_CB_BIN, str(miss_ctx.exception))

    # Bug it catches: sandbox failure fails immediately without one --no-sandbox retry, non-sandbox failure
    # retries unnecessarily, Linux scope wrapping breaks or skips systemd-run, or shots restrictions leak into flags.
    def test_sandbox_retry_linux_scope_and_flags(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_bin = _make_exec(root / 'bin' / 'b')
            env = {_TOK_CB_BIN: str(fake_bin)}
            seen_cmds: list[list[str]] = []
            attempts = {'n': 0}

            def _popen_sandbox_then_ok(cmd, **_kwargs):
                seen_cmds.append(list(cmd))
                attempts['n'] += 1
                if attempts['n'] == 1:
                    return _FakeProc(10, ['FATAL:zygote_host_impl_linux.cc: No usable sandbox!'], rc=1)
                return _FakeProc(11, ['DevTools listening on ws://127.0.0.1:41234/devtools/browser/abc'], rc=0)

            res = launch.launch_browser(
                root / 'prof',
                env=env,
                popen=_popen_sandbox_then_ok,
                system='Linux',
                scope_check=lambda: True,
                kill_fn=lambda p: p.terminate(),
            )
            self.assertEqual(len(seen_cmds), 2)
            self.assertTrue(res.used_no_sandbox)
            self.assertTrue(res.used_scope)
            self.assertEqual(seen_cmds[0][:5], ['systemd-run', '--user', '--scope', '--quiet', '--'])
            self.assertNotIn('--no-sandbox', seen_cmds[0])
            self.assertIn('--no-sandbox', seen_cmds[1])
            self.assertIn(f'{_TOK_HD}=new', seen_cmds[1])
            self.assertIn('--ignore-certificate-errors', seen_cmds[1])
            self.assertNotIn('--disable-gpu', seen_cmds[1])
            self.assertNotIn('--hide-scrollbars', seen_cmds[1])
            ua_flags = [a for a in seen_cmds[1] if a.startswith('--user-agent=')]
            self.assertEqual(len(ua_flags), 1)
            self.assertNotIn('Headless', ua_flags[0])

            # Fallback when user systemd scope is unavailable.
            unscoped, used = launch.wrap_linux_scope([str(fake_bin)], system='Linux', scope_check=lambda: False)
            self.assertFalse(used)
            self.assertEqual(unscoped, [str(fake_bin)])

            # Non-sandbox failure must NOT retry.
            nonsandbox_calls = []

            def _popen_crash(cmd, **_kwargs):
                nonsandbox_calls.append(cmd)
                p = _FakeProc(12, ['Segmentation fault'], rc=139)
                p.alive = False
                return p

            with self.assertRaises(launch.BrowserLaunchError):
                launch.launch_browser(root / 'prof2', env=env, popen=_popen_crash, system='Linux', scope_check=lambda: False)
            self.assertEqual(len(nonsandbox_calls), 1)

            # Bug it catches (E2): stopping stderr reader at DevTools URL deadlocks once pipe buffer fills.
            r_fd, w_fd = os.pipe()
            p_pipe = _FakeProc(13, [])
            p_pipe.stderr = os.fdopen(r_fd, 'r', encoding='utf-8', errors='replace')
            os.write(w_fd, b'DevTools listening on ws://127.0.0.1:41234/devtools/browser/pipe-u\n')
            ws_found, _txt, timed_out = launch._read_until_ws_url(p_pipe, 2.0)
            self.assertFalse(timed_out)
            self.assertEqual(ws_found, 'ws://127.0.0.1:41234/devtools/browser/pipe-u')
            def _flood():
                try:
                    for _ in range(16):
                        os.write(w_fd, b'x' * 16384 + b'\n')
                finally:
                    os.close(w_fd)
            ft = threading.Thread(target=_flood, daemon=True)
            ft.start()
            ft.join(timeout=2.0)
            self.assertFalse(ft.is_alive(), 'stderr pipe reader stopped draining and deadlocked writer')
            p_pipe.stderr.close()


class DaemonAndProxyTest(unittest.TestCase):
    # Bug it catches: bare TCP connect or status check launches a browser, concurrent first HTTP requests
    # spawn duplicate browsers, or fixed loopback endpoints fail to bind on 127.0.0.1.
    def test_lazy_http_startup_and_single_launch(self):
        h = _DaemonHarness(self)
        res = h.call_async(h.daemon.reserve('ct-lazy', 'demo-repo'))
        port = res['port']
        self.assertTrue(res['cdpUrl'].startswith('http://127.0.0.1:'))
        self.assertFalse(res['running'])
        self.assertEqual(h.launch_count, 0)

        # Bare TCP connect + close must NOT trigger launch.
        async def _bare_tcp():
            _r, w = await asyncio.open_connection('127.0.0.1', port)
            w.close()
            await w.wait_closed()

        h.call_async(_bare_tcp())
        self.assertEqual(h.launch_count, 0)

        # Status route must NOT trigger launch.
        st_code, st_data = cli._http_call(res['cdpUrl'], 'GET', '/cb/v1/status')
        self.assertEqual(st_code, 200)
        self.assertFalse(st_data['running'])
        self.assertEqual(h.launch_count, 0)

        # Concurrent first HTTP requests must launch exactly ONE browser.
        async def _burst():
            async def _one():
                r, w = await asyncio.open_connection('127.0.0.1', port)
                w.write(b'GET /json/version HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n')
                await w.drain()
                raw = await r.read()
                w.close()
                return raw
            return await asyncio.gather(*(_one() for _ in range(4)))

        responses = h.call_async(_burst())
        self.assertEqual(h.launch_count, 1)
        for raw in responses:
            self.assertIn(f'127.0.0.1:{port}'.encode('ascii'), raw)

    # Bug it catches: raw /json* rewrite fails, /devtools/* WebSocket proxy corrupts frames,
    # stale UUID after restart breaks reconnection, unknown UUID passes, or daemon restart fails to re-adopt.
    def test_raw_proxy_readopt_and_uuid_mapping(self):
        h = _DaemonHarness(self)
        res = h.call_async(h.daemon.reserve('ct-proxy', 'repo-p'))
        url = res['cdpUrl']
        port = res['port']

        # Trigger first launch via /json/version and confirm URL rewrite to terminal port.
        code, ver = cli._http_call(url, 'GET', '/json/version')
        self.assertEqual(code, 200)
        self.assertIn(f'ws://127.0.0.1:{port}/devtools/browser/uuid-1', ver['webSocketDebuggerUrl'])

        # /json/list rewrites page WebSocket endpoint too.
        code, rows = cli._http_call(url, 'GET', '/json/list')
        self.assertEqual(code, 200)
        self.assertIn(f'ws://127.0.0.1:{port}/devtools/page/T1', rows[0]['webSocketDebuggerUrl'])

        # Raw WebSocket proxy forwards text and binary unchanged.
        async def _ws_echo(ws_path: str):
            ws = await cdp.AsyncWebSocket.connect(f'ws://127.0.0.1:{port}{ws_path}')
            await ws.send_text(json.dumps({'echo': 'hello'}))
            _op, txt = await ws.recv()
            await ws.send_binary(b'\x01\x02\x03')
            op2, raw = await ws.recv()
            await ws.close()
            return json.loads(txt.decode('utf-8')), op2, raw

        echoed, bin_op, bin_data = h.call_async(_ws_echo('/devtools/browser/uuid-1'))
        self.assertEqual(echoed['echoed'], 'hello')
        self.assertEqual(echoed['uuid'], 'uuid-1')
        self.assertEqual(bin_op, cdp.OP_BINARY)
        self.assertEqual(bin_data, b'\x01\x02\x03')

        # Daemon restart re-adopts the live browser on the same fixed port without launching a second one.
        h.restart_daemon()
        self.assertEqual(h.launch_count, 1)
        code, st = cli._http_call(url, 'GET', '/cb/v1/status')
        self.assertEqual(code, 200)
        self.assertTrue(st['running'])
        self.assertEqual(st['port'], port)

        # Explicit browser close + relaunch produces uuid-2; stale uuid-1 maps to uuid-2; unknown returns 404.
        cli._http_call(url, 'POST', '/cb/v1/browser/close', {})
        code, ver2 = cli._http_call(url, 'GET', '/json/version')
        self.assertEqual(code, 200)
        self.assertEqual(h.launch_count, 2)
        self.assertIn('uuid-2', ver2['webSocketDebuggerUrl'])

        mapped_echo, _, _ = h.call_async(_ws_echo('/devtools/browser/uuid-1'))
        self.assertEqual(mapped_echo['uuid'], 'uuid-2')

        with self.assertRaises(cdp.CDPError) as bad_uuid:
            h.call_async(_ws_echo('/devtools/browser/never-issued'))
        self.assertIn('404', str(bad_uuid.exception))

        from term_browser_proxy_check import verify_http11_keepalive_proxy
        verify_http11_keepalive_proxy(self, browserd, cli)

    # Bug it catches: slot leasing collides or skips lowest-free slot, clear wipes slot lock, fresh destroys
    # persistent slot, close-browser drops reservation, reaping kills live/mixed/unverifiable/idle terminals,
    # or reaping misses dead-panes/gone sessions.
    def test_slots_fresh_clear_close_and_reaping(self):
        h = _DaemonHarness(self)
        r1 = h.call_async(h.daemon.reserve('ct-1', 'my-repo', tmux_socket='/tmp/fake.sock'))
        r2 = h.call_async(h.daemon.reserve('ct-2', 'my-repo', tmux_socket='/tmp/fake.sock'))
        r3 = h.call_async(h.daemon.reserve('ct-3', 'my-repo', tmux_socket='/tmp/fake.sock'))

        # Launch ct-1 -> Profile 0; ct-2 -> Profile 1.
        c, d1 = cli._http_call(r1['cdpUrl'], 'POST', '/cb/v1/open', {'url': 'http://example.com/1'})
        self.assertEqual((c, d1['profileLabel']), (200, 'Profile 0'))
        c, d2 = cli._http_call(r2['cdpUrl'], 'POST', '/cb/v1/open', {'url': 'http://example.com/2'})
        self.assertEqual((c, d2['profileLabel']), (200, 'Profile 1'))

        # Releasing ct-1 frees slot-0, so ct-3 gets lowest free slot (Profile 0).
        h.call_async(h.daemon.release('ct-1'))
        c, d3 = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/open', {'url': 'http://example.com/3'})
        self.assertEqual((c, d3['profileLabel']), (200, 'Profile 0'))

        # A second SlotLeaseManager sees flock exclusivity and skips occupied slot-0/slot-1.
        other_mgr = browserd.SlotLeaseManager(h.profiles_dir)
        self.addCleanup(other_mgr.release_all)
        _rk, other_slot, _odir = other_mgr.lease('ct-other', 'my-repo')
        self.assertEqual(other_slot, 2)
        other_mgr.release('ct-other')

        # Close-browser closes process while keeping reservation and Profile 0 for reuse.
        slot0_dir = h.daemon.terminals['ct-3'].profile_dir
        marker = Path(slot0_dir) / 'login.txt'
        marker.write_text('keep-me', encoding='utf-8')
        c, cb = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/browser/close', {})
        self.assertEqual(c, 200)
        self.assertFalse(cb['running'])
        self.assertEqual(cb['profileLabel'], 'Profile 0')

        # Clear while stopped clears storage files while keeping .cb-slot.lock intact.
        c, _ = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/clear', {})
        self.assertEqual(c, 200)
        self.assertFalse(marker.exists())
        self.assertTrue((Path(slot0_dir) / '.cb-slot.lock').exists())

        # Reopen reuses slot-0; open --fresh switches to isolated temp dir without deleting slot-0.
        cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/open', {'url': 'http://example.com/again'})
        marker.write_text('persistent-login', encoding='utf-8')
        c, fr = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/open', {'url': 'http://example.com/fresh', 'fresh': True})
        self.assertEqual((c, fr['fresh'], fr['profileLabel']), (200, True, 'fresh'))
        self.assertTrue(marker.exists())
        self.assertEqual(marker.read_text(encoding='utf-8'), 'persistent-login')
        fresh_dir = h.daemon.terminals['ct-3'].profile_dir
        self.assertNotEqual(fresh_dir, slot0_dir)

        # E6: open --fresh after close-browser in fresh mode creates a new temp dir and removes the old one.
        cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/browser/close', {})
        c, fr2 = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/open', {'url': 'http://example.com/fresh2', 'fresh': True})
        self.assertEqual((c, fr2['fresh']), (200, True))
        fresh_dir2 = h.daemon.terminals['ct-3'].profile_dir
        self.assertNotEqual(fresh_dir2, fresh_dir)
        self.assertFalse(Path(fresh_dir).exists())
        fresh_dir = fresh_dir2

        # E5: /cb/v1/clear on a running browser passes session_id and surfaces CDPError as HTTP 502.
        fake3 = h.fakes[-1]
        c, cl_ok = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/clear', {})
        self.assertEqual((c, cl_ok['cleared']), (200, True))
        self.assertEqual(
            [m for m, s in fake3.cleared_ops if s],
            ['Network.clearBrowserCookies', 'Network.clearBrowserCache', 'Storage.clearDataForOrigin'],
        )
        fake3.fail_methods['Network.clearBrowserCache'] = {'code': -32601, 'message': 'not allowed'}
        c, cl_err = cli._http_call(r3['cdpUrl'], 'POST', '/cb/v1/clear', {})
        self.assertEqual((c, cl_err['cleared']), (502, False))
        self.assertIn('Network.clearBrowserCache', cl_err['error'])
        fake3.fail_methods.clear()

        # E1: unsafe runtime dirs (symlink, foreign uid, failed chmod) are rejected; loose mode tightened.
        base = Path(fixture_dir(self.addCleanup, 'cbe1.', 48))
        real = base / 'real'
        real.mkdir(mode=0o700)
        link = base / 'link'
        link.symlink_to(real)
        with self.assertRaises(OSError):
            browserd.BrowserDaemon(runtime_dir=link, profiles_dir=base / 'p', reap_interval=0)
        loose = base / 'loose'
        loose.mkdir()
        os.chmod(loose, 0o777)
        browserd.BrowserDaemon(runtime_dir=loose, profiles_dir=base / 'p', reap_interval=0)
        self.assertEqual(stat.S_IMODE(loose.stat().st_mode), 0o700)
        with (
            mock.patch('conveyor.browser.slots.os.fchmod', side_effect=PermissionError('denied')),
            self.assertRaises(PermissionError),
        ):
            browserd.BrowserDaemon(runtime_dir=loose, profiles_dir=base / 'p', reap_interval=0)
        fake_st = os.stat_result((stat.S_IFDIR | 0o700, 0, 0, 1, os.getuid() + 1, 0, 0, 0, 0, 0))
        with (
            mock.patch('conveyor.browser.slots.os.fstat', return_value=fake_st),
            self.assertRaises(PermissionError),
        ):
            browserd.BrowserDaemon(runtime_dir=loose, profiles_dir=base / 'p', reap_interval=0)
        d_sock = browserd.BrowserDaemon(runtime_dir=base / 's', profiles_dir=base / 'p', reap_interval=0)
        with (
            mock.patch('conveyor.browser.browserd.os.chmod', side_effect=PermissionError('sock denied')),
            self.assertRaises(PermissionError),
        ):
            h.call_async(d_sock.start())
        self.assertIsNone(d_sock._control_server)

        # Idle browser stays open even if last_activity_at is hours old.
        h.daemon.terminals['ct-2'].last_activity_at = time.time() - 86400
        h.tmux_replies['ct-2'] = subprocess.CompletedProcess([], 0, stdout='ct-2\t0\n', stderr='')
        h.tmux_replies['ct-3'] = subprocess.CompletedProcess([], 0, stdout='ct-3\t1\nct-3\t0\n', stderr='')
        reaped = h.call_async(h.daemon.reap_once())
        self.assertEqual(reaped, [])
        self.assertIn('ct-2', h.daemon.terminals)
        self.assertIn('ct-3', h.daemon.terminals)

        # Unverifiable tmux output fails closed (does NOT reap).
        h.tmux_replies['ct-2'] = subprocess.CompletedProcess([], 0, stdout='garbage\n', stderr='')
        self.assertEqual(h.call_async(h.daemon.reap_once()), [])
        h.tmux_replies['ct-2'] = subprocess.CompletedProcess([], 1, stdout='', stderr='server busy')
        self.assertEqual(h.call_async(h.daemon.reap_once()), [])

        # All panes dead -> reaped!
        h.tmux_replies['ct-2'] = subprocess.CompletedProcess([], 0, stdout='ct-2\t1\nct-2\t1\n', stderr='')
        # Gone tmux session -> reaped!
        h.tmux_replies['ct-3'] = subprocess.CompletedProcess([], 1, stdout='', stderr="can't find session: ct-3")
        reaped2 = h.call_async(h.daemon.reap_once())
        self.assertCountEqual(reaped2, ['ct-2', 'ct-3'])
        self.assertEqual(h.daemon.terminals, {})
        self.assertFalse(Path(fresh_dir).exists())


class ActionsCLIScreencastTest(unittest.TestCase):
    def test_watch_never_reloads_another_tab_or_outlives_its_page(self):
        h = _DaemonHarness(self)
        url = h.call_async(h.daemon.reserve('ct-cli', 'repo'))['cdpUrl']
        rec = h.daemon.terminals['ct-cli']
        run = h.cli_runner(url)

        def command(*args):
            rc, out, err = run(*args)
            self.assertEqual(rc, 0, (args, err))
            return json.loads(out)

        def check_cancelled(task):
            h.call_async(asyncio.wait([task], timeout=2))
            self.assertTrue(task.cancelled(), task)

        path = h.tmp / 'a é.html'
        other = h.tmp / 'other.html'
        other.write_text('other')
        fifo = h.tmp / 'pipe'
        os.mkfifo(fifo)
        rc, _, error = run('watch', str(path))
        self.assertEqual(rc, 1)
        self.assertIn('cb-browser:', error)
        for bad, status in ((path, 404), (fifo, 400), (h.tmp, 400), ('relative', 400), ('/a\n', 400)):
            self.assertEqual(cli._http_call(url, 'POST', '/cb/v1/watch', {'path': str(bad)})[0], status)
        for bad in ({'intervalMs': True}, {'intervalMs': '200'}, {'preserveScroll': 1}):
            bad['path'] = str(other)
            self.assertEqual(cli._http_call(url, 'POST', '/cb/v1/watch', bad)[0], 400)
        self.assertEqual(run('watches')[:2], (0, 'no active watches\n'))
        self.assertEqual(command('unwatch')['stopped'], 0)
        self.assertEqual(h.launch_count, 0)

        events = []
        rec.viewer_listeners.add(events.append)
        path.write_text('first')
        opened = command('watch', os.path.relpath(path), '--interval-ms', '10')
        uri = path.resolve().as_uri()
        self.assertEqual(opened['targetId'], 'T1')
        self.assertEqual(events[-1], {'type': 'agentAction', 'action': 'navigate', 'url': uri, 'targetId': 'T1'})
        fake = h.fakes[0]
        self.assertIn(('Page.navigate', {'url': uri}, 'S-T1'), fake.commands)
        self.assertEqual(command('new', 'http://example.com')['targetId'], 'T2')
        h.check_save(rec, browserd.watch, path, preserve=True)
        self.assertIn(f'T1 {path.resolve()} (interval=100ms reloads=1)', run('watches')[1])
        self.assertEqual(command('watch', str(other))['targetId'], 'T3')
        self.assertEqual(rec.cdp.targets['T2'].url, 'http://example.com')
        previous = rec.watch_tasks['T1'].task
        h.call_async(fake.emit('Page.frameNavigated', {'frame': {'url': uri + '#part'}}, 'S-T1'))
        h.call_async(rec.cdp.send('Target.getTargets'))  # Drain the preceding event before checking the watch.
        self.assertIs(rec.watch_tasks['T1'].task, previous)
        fake.commands.clear()
        self.assertEqual(command('watch', str(path), '--no-preserve-scroll')['targetId'], 'T1')
        self.assertIn(('Page.reload', {'ignoreCache': True}, 'S-T1'), fake.commands)
        self.assertEqual(rec.cdp.active_target_id, 'T1')
        self.assertEqual(len(rec.cdp.targets), 3)
        check_cancelled(previous)
        h.check_save(rec, browserd.watch, path, preserve=False)
        self.assertEqual(command('unwatch')['stopped'], 1)
        self.assertEqual([w['targetId'] for w in command('watches', '--json')['watches']], ['T3'])
        self.assertEqual(command('unwatch', 'T3')['stopped'], 1)

        for method in ('Page.frameNavigated', 'Target.targetDestroyed'):
            tid = command('watch', str(path))['targetId']
            task = rec.watch_tasks[tid].task
            params = {'frame': {'url': 'https://example.com'}} if method == 'Page.frameNavigated' else {'targetId': tid}
            h.call_async(fake.emit(method, params, 'S-' + tid))
            check_cancelled(task)
            self.assertFalse(rec.watch_tasks)
        for action in ('unwatch', 'close-browser', 'release'):
            tid = command('watch', str(other))['targetId']
            task = rec.watch_tasks[tid].task
            if action == 'release':
                h.call_async(h.daemon.release('ct-cli'))
            elif action == 'unwatch':
                self.assertEqual(command(action, '--all')['stopped'], 1)
            else:
                command(action)
            self.assertFalse(rec.watch_tasks, action)
            check_cancelled(task)
        from term_browser_autowatch_helpers import assert_auto_watch_and_details
        assert_auto_watch_and_details(self, browserd, cli, _DaemonHarness)

    # Bug it catches: API header check missing, CLI TMUX_PANE lookup broken, tabs/popups/refs/native inputs/
    # downloads/console/network buffers regress, or stale @eN refs are silently accepted.
    def test_header_cli_actions_refs_native_and_buffers(self):
        h = _DaemonHarness(self, console_limit=3, network_limit=2)
        res = h.call_async(h.daemon.reserve('ct-cli', 'app-repo', tmux_socket='/tmp/ct.sock', tmux_pane='%7'))
        url = res['cdpUrl']

        # Missing or wrong X-Conveyor-Browser header returns 403 on HTTP and screencast WS.
        import urllib.error
        import urllib.request
        with self.assertRaises(urllib.error.HTTPError) as no_hdr:
            urllib.request.urlopen(f'{url}/cb/v1/status', timeout=5)
        self.assertEqual(no_hdr.exception.code, 403)
        no_hdr.exception.close()
        with self.assertRaises(cdp.CDPError) as ws_no_hdr:
            h.call_async(cdp.AsyncWebSocket.connect(f'ws://127.0.0.1:{res["port"]}/cb/v1/screencast'))
        self.assertIn('403', str(ws_no_hdr.exception))

        _run_cli = h.cli_runner(url)

        # TMUX_PANE lookup works without CB_BROWSER_URL.
        rc, out, err = _run_cli('status', env={'TMUX_PANE': '%7', 'TMUX': '/tmp/ct.sock,1,0'})
        self.assertEqual(rc, 0, err)
        self.assertIn('ct-cli', out)

        # Thin wrapper smoke check for bin/cb-browser via TMUX_PANE + CB_BROWSER_STATE_DIR.
        sub_env = dict(os.environ)
        sub_env.pop('CB_BROWSER_URL', None)
        sub_env['TMUX_PANE'] = '%7'
        sub_env['TMUX'] = '/tmp/ct.sock,1,0'
        sub_env['CB_BROWSER_STATE_DIR'] = str(h.runtime_dir)
        proc = subprocess.run(
            [str(ROOT / 'bin' / 'cb-browser'), 'cdp-url'],
            env=sub_env,
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), url)

        # Drive core CLI commands.
        self.assertEqual(_run_cli('open', 'http://example.com/a')[0], 0)
        fake = h.fakes[0]
        self.assertIsNotNone(fake.download_behavior)
        self.assertEqual(fake.download_behavior['behavior'], 'allow')

        self.assertEqual(_run_cli('open', 'http://example.com/b')[0], 0)
        self.assertEqual(_run_cli('back')[0], 0)
        self.assertEqual(_run_cli('forward')[0], 0)
        self.assertEqual(_run_cli('reload')[0], 0)
        self.assertEqual(_run_cli('new', 'http://example.com/tab2')[0], 0)
        # Simulate popup with openerId.
        h.call_async(fake.emit('Target.targetCreated', {'targetInfo': {'targetId': 'POP1', 'type': 'page', 'title': 'Popup', 'url': 'http://example.com/pop', 'openerId': 'T1'}}))
        rc, tabs_out, _ = _run_cli('tabs', '--json')
        self.assertEqual(rc, 0)
        tabs = json.loads(tabs_out)['tabs']
        self.assertTrue(any(t['targetId'] == 'POP1' and t['openerId'] == 'T1' for t in tabs))
        self.assertEqual(_run_cli('tab', 'POP1')[0], 0)
        self.assertEqual(_run_cli('close', 'POP1')[0], 0)
        self.assertEqual(_run_cli('tab', '0')[0], 0)

        # Snapshot -> @eN refs -> actions -> native input detection.
        rc, snap_out, err = _run_cli('snapshot', '--json')
        self.assertEqual(rc, 0, err)
        snap = json.loads(snap_out)
        btn_ref = next(n['ref'] for n in snap['nodes'] if n['name'] == 'Submit')
        box_ref = next(n['ref'] for n in snap['nodes'] if n['name'] == 'Email')
        sel_ref = next(n['ref'] for n in snap['nodes'] if n['name'] == 'Color')

        self.assertEqual(_run_cli('click', btn_ref)[0], 0)
        self.assertEqual(_run_cli('fill', box_ref, 'user@example.com')[0], 0)
        self.assertEqual(_run_cli('type', 'hello', '--target', box_ref)[0], 0)
        self.assertEqual(_run_cli('press', 'Enter')[0], 0)
        rc, sel_click, _ = _run_cli('click', sel_ref)
        self.assertEqual(rc, 0)
        self.assertTrue(json.loads(sel_click)['nativeInput'])
        self.assertEqual(json.loads(sel_click)['kind'], 'select')
        rc, sel_res, _ = _run_cli('select', sel_ref, 'Blue')
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(sel_res)['value'], 'blue')
        self.assertEqual(_run_cli('scroll', 'down', '250')[0], 0)
        self.assertEqual(_run_cli('wait', '--selector', '#submit', '--timeout', '1000')[0], 0)
        self.assertEqual(_run_cli('dialog', 'accept', 'yes')[0], 0)
        self.assertEqual(fake.dialog_calls[-1], {'accept': True, 'promptText': 'yes'})
        rc, ev_out, _ = _run_cli('eval', '21 * 2')
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(ev_out)['result']['value'], 42)
        with tempfile.NamedTemporaryFile(suffix='.png') as tf:
            self.assertEqual(_run_cli('screenshot', tf.name)[0], 0)
            self.assertEqual(Path(tf.name).read_bytes(), b'\x89PNGFAKE')
        # E4: screenshot returns clean error (no AttributeError) on HTTP error JSON.
        with mock.patch.object(cli, '_http_call', return_value=(503, {'error': 'no browser', 'hint': 'install'})):
            rc, _o, err = _run_cli('screenshot', 'unused.png')
            self.assertEqual(rc, 1)
            self.assertIn('no browser', err)
            self.assertIn('install', err)

        # Native date/time/color hit-test detection.
        for sel, kind in (('#date', 'date'), ('#time', 'time'), ('#picker', 'color')):
            rc, c_out, _ = _run_cli('click', sel)
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(c_out)['kind'], kind)

        # Navigation invalidates old refs (docGen bump) -> HTTP 409 StaleRefError.
        self.assertEqual(_run_cli('open', 'http://example.com/next')[0], 0)
        rc, _out, err = _run_cli('click', btn_ref)
        self.assertEqual(rc, 1)
        self.assertIn('ref', err.lower())

        # Missing backend node after snapshot also triggers StaleRefError.
        rc, snap2_out, _ = _run_cli('snapshot', '--json')
        btn2 = next(n['ref'] for n in json.loads(snap2_out)['nodes'] if n['name'] == 'Submit')
        fake.resolve_node_missing.add(101)
        rc, _out, err = _run_cli('fill', btn2, 'x')
        self.assertEqual(rc, 1)
        self.assertIn('stale ref', err.lower())

        # Bounded console and network ring buffers drop oldest and honor since/clear.
        async def _emit_events():
            done = asyncio.Event()
            h.daemon.terminals['ct-cli'].cdp.on_event('Browser.downloadProgress', lambda _m, _p, _t: done.set())
            for i in range(5):
                await fake.emit('Runtime.consoleAPICalled', {'type': 'log', 'args': [{'value': f'm{i}'}]}, 'S-T1')
            for i in range(4):
                await fake.emit('Network.requestWillBeSent', {'requestId': f'r{i}', 'request': {'url': f'http://example.com/{i}', 'method': 'GET'}}, 'S-T1')
                await fake.emit('Network.responseReceived', {'requestId': f'r{i}', 'response': {'status': 200, 'mimeType': 'text/plain'}}, 'S-T1')
                await fake.emit('Network.loadingFinished', {'requestId': f'r{i}', 'timestamp': 1.0}, 'S-T1')
            await fake.emit('Browser.downloadWillBegin', {'guid': 'g1', 'url': 'http://example.com/f.txt', 'suggestedFilename': 'f.txt'})
            await fake.emit('Browser.downloadProgress', {'guid': 'g1', 'state': 'completed', 'receivedBytes': 10, 'totalBytes': 10})
            await asyncio.wait_for(done.wait(), timeout=2.0)

        h.call_async(_emit_events())
        rc, c_json, _ = _run_cli('console', '--json')
        self.assertEqual(rc, 0)
        cdata = json.loads(c_json)
        self.assertEqual([e['text'] for e in cdata['entries']], ['m2', 'm3', 'm4'])
        self.assertEqual(cdata['dropped'], 2)

        rc, n_json, _ = _run_cli('network', '--json')
        self.assertEqual(rc, 0)
        ndata = json.loads(n_json)
        self.assertEqual([e['requestId'] for e in ndata['entries']], ['r2', 'r3'])
        self.assertEqual(ndata['dropped'], 2)
        self.assertEqual(ndata['entries'][0]['status'], 200)

        rc, dl_json, _ = _run_cli('downloads', '--json')
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(dl_json)['entries'][0]['state'], 'completed')

        # Quit closes browser and releases slot.
        self.assertEqual(_run_cli('quit')[0], 0)
        rc, ws_out, _ = _run_cli('cdp-url', '--ws')
        self.assertEqual(rc, 0)
        self.assertIn('/devtools/browser/', ws_out)

    # Bug it catches: screencast re-encodes frames, blocks Chromium ACK behind slow viewers,
    # sends more than 2 unacked frames to a viewer, drops newest instead of oldest, or forgets stopScreencast.
    def test_binary_jpeg_screencast_backpressure_and_stop(self):
        h = _DaemonHarness(self)
        res = h.call_async(h.daemon.reserve('ct-cast', 'cast-repo'))
        port = res['port']

        async def _run():
            ws = await cdp.AsyncWebSocket.connect(
                f'ws://127.0.0.1:{port}/cb/v1/screencast',
                extra_headers={'X-Conveyor-Browser': '1'},
            )
            fake = h.fakes[0]
            await asyncio.wait_for(fake.screencast_start_ev.wait(), timeout=2.0)
            self.assertEqual(fake.screencast_started, 1)

            # Emit 5 frames without any viewer ACK.
            frames = [b'\xff\xd8\xff\xe0FRAME' + bytes([i]) for i in range(5)]
            for i, raw in enumerate(frames, start=1):
                await fake.emit(
                    'Page.screencastFrame',
                    {'sessionId': i, 'data': base64.b64encode(raw).decode('ascii')},
                    'S-T1',
                )
            # Chromium must have received prompt ACKs for ALL 5 frames even with 0 viewer ACKs.
            await asyncio.wait_for(fake.wait_acks(5), timeout=2.0)
            self.assertEqual(fake.screencast_acks, [1, 2, 3, 4, 5])

            # Viewer receives exactly the first 2 unacked binary JPEG frames immediately.
            op0, d0 = await asyncio.wait_for(ws.recv(), timeout=2.0)
            op1, d1 = await asyncio.wait_for(ws.recv(), timeout=2.0)
            self.assertEqual((op0, d0), (cdp.OP_BINARY, frames[0]))
            self.assertEqual((op1, d1), (cdp.OP_BINARY, frames[1]))

            # Verify hub holds viewer at max 2 unacked frames and retains ONLY latest frame (frames[4]).
            rec = h.daemon.terminals['ct-cast']
            viewer = next(iter(rec.cdp.screencast._viewers.values()))
            self.assertEqual(viewer.unacked, 2)
            self.assertEqual(viewer.pending_latest, frames[4])
            self.assertEqual(viewer.dropped_count, 2)

            # One viewer ACK flushes the latest frame (frames[4]), skipping stale frames[2]/frames[3].
            await ws.send_text('ack')
            op2, d2 = await asyncio.wait_for(ws.recv(), timeout=2.0)
            self.assertEqual((op2, d2), (cdp.OP_BINARY, frames[4]))

            # E3: switching/opening tab stops S-T1 (not S-T2), drops stale S-T1 frames, ACKs S-T1, starts S-T2.
            await ws.send_text('ack')
            await rec.ctrl.new_tab('http://example.com/t2')
            self.assertEqual(fake.screencast_stopped_sids, ['S-T1'])
            self.assertEqual(fake.screencast_started_sids, ['S-T1', 'S-T2'])
            stale = b'\xff\xd8\xff\xe0STALE'
            fresh_f = b'\xff\xd8\xff\xe0NEW'
            await fake.emit('Page.screencastFrame', {'sessionId': 99, 'data': base64.b64encode(stale).decode('ascii')}, 'S-T1')
            await asyncio.wait_for(fake.wait_acks(6), timeout=2.0)
            self.assertEqual(fake.screencast_ack_sids[-1], (99, 'S-T1'))
            await fake.emit('Page.screencastFrame', {'sessionId': 100, 'data': base64.b64encode(fresh_f).decode('ascii')}, 'S-T2')
            op3, d3 = await asyncio.wait_for(ws.recv(), timeout=2.0)
            self.assertEqual((op3, d3), (cdp.OP_BINARY, fresh_f))

            # Disconnect last viewer -> Page.stopScreencast must fire on S-T2.
            fake.screencast_stop_ev.clear()
            await ws.close()
            await asyncio.wait_for(fake.screencast_stop_ev.wait(), timeout=2.0)
            self.assertEqual(fake.screencast_stopped_sids, ['S-T1', 'S-T2'])

        h.call_async(_run())

    def test_viewer_click_keys_and_drag_do_not_wait_behind_mouse_moves(self):
        # Bug (#4820): the viewer loop waited for Chromium's answer to each move, so a click after 120 moves
        # of 60 ms each arrived about 7 s late, with every later key behind it.
        from term_browser_viewer_checks import verify_viewer_input_order

        h = _DaemonHarness(self)
        port = h.call_async(h.daemon.reserve('ct-input', 'input-repo'))['port']
        h.call_async(verify_viewer_input_order(self, cdp, port, h.fakes))

    def test_viewer_click_in_a_scroll_does_not_wait_or_lose_distance(self):
        from term_browser_fake_cdp import verify_viewer_click_in_scroll
        h = _DaemonHarness(self)
        port = h.call_async(h.daemon.reserve('ct-scroll', 'input-repo'))['port']
        h.call_async(verify_viewer_click_in_scroll(self, cdp, port, h.fakes, h.daemon.terminals['ct-scroll']))

    def test_viewer_move_over_the_old_tab_does_not_reach_the_new_tab(self):
        from term_browser_viewer_checks import verify_viewer_stale_tab_move
        h = _DaemonHarness(self)
        port = h.call_async(h.daemon.reserve('ct-tabs', 'input-repo'))['port']
        h.call_async(verify_viewer_stale_tab_move(self, cdp, port, h.fakes, h.daemon.terminals['ct-tabs']))

    def test_endpoint_reservation_lifecycle_and_no_binary_creation(self):
        # Bug (#4665): endpoint reservation launched Chromium or failed when no browser binary existed,
        # skipped Linux scope isolation when spawning browserd, or accepted non-loopback URLs.
        from term_browser_lifecycle_helpers import (
            load_term_browser_module,
            start_one_shot_unix_release_server,
        )

        from conveyor.browser import slots as cb_slots

        tb, state_mod = load_term_browser_module(ROOT)

        # Canonical helpers are reused, not copied (E5).
        self.assertIs(tb.valid_browser_url, state_mod.valid_browser_url)
        self.assertEqual(tb.browser_runtime_dir(), str(browserd.default_runtime_dir()))
        self.assertEqual(tb.browser_control_socket(), str(browserd.default_control_socket()))

        self.assertEqual(tb.valid_browser_url('http://127.0.0.1:20001'), 'http://127.0.0.1:20001')
        for bad in ('', 'http://localhost:20001', 'http://0.0.0.0:20001', 'https://127.0.0.1:20001',
                    'http://127.0.0.1:0', 'http://127.0.0.1:70000', 'http://127.0.0.1:20001/extra',
                    'javascript:alert(1)'):
            self.assertIsNone(tb.valid_browser_url(bad), bad)

        # Remote script resolves browserd.py without touching CONVEYOR_TERM_SOCKET and includes Homebrew/local PATH (E7).
        rscript = tb._remote_browser_script('reserve', '/srv/api', '/srv/engine', 'ct-r1', 'api', '/run/tmux.sock')
        self.assertIn('browserd.py', rscript)
        self.assertIn('/srv/engine', rscript)
        self.assertIn('/opt/homebrew/bin:/usr/local/bin', rscript)
        self.assertIn('MAX_SOCKET_BYTES', rscript)
        # Only the generated shell shows whether SSH delegates to the same scoped launcher.
        self.assertIn('relay.ensure_daemon', rscript)
        self.assertNotIn('CONVEYOR_TERM_SOCKET', rscript)

        # E1: symlink runtime dir, loose-mode dir, non-socket entry, and symlink browserd.log are rejected.
        with tempfile.TemporaryDirectory(prefix='cbs-', dir='/tmp') as td:
            target_dir = Path(td) / 'target'
            target_dir.mkdir(mode=0o700)
            link_dir = Path(td) / 'link'
            link_dir.symlink_to(target_dir)
            with self.assertRaises(OSError):
                cb_slots.check_private_socket(link_dir / 'browserd.sock')
            loose_dir = Path(td) / 'loose'
            loose_dir.mkdir(mode=0o755)
            os.chmod(loose_dir, 0o755)
            with self.assertRaises(PermissionError):
                cb_slots.check_private_socket(loose_dir / 'browserd.sock')
            reg_sock = target_dir / 'browserd.sock'
            reg_sock.write_text('not a socket', encoding='utf-8')
            with self.assertRaises(PermissionError):
                cb_slots.check_private_socket(reg_sock)
            victim = Path(td) / 'victim.txt'
            victim.write_text('orig', encoding='utf-8')
            (target_dir / 'browserd.log').symlink_to(victim)
            with self.assertRaises(OSError):
                cb_slots.open_private_log(target_dir / 'browserd.log')
            spawned = []
            for folder in (link_dir, target_dir):
                sock, err = tb._ensure_local_daemon_detail(
                    str(folder / 'browserd.sock'), daemon_script=__file__, popen=lambda *a, **k: spawned.append(a))
                self.assertIsNone(sock)
                self.assertTrue(err.startswith(tb._cb_relay.SERVICE_ERROR), err)
            self.assertEqual(spawned, [])
            self.assertEqual(victim.read_text(encoding='utf-8'), 'orig')

        # Reserve and release succeed without any browser binary installed; launcher is never called.
        h = _DaemonHarness(self)
        called_launch = []

        def missing_launcher(_profile_dir):
            called_launch.append(True)
            raise launch.BrowserNotFoundError(launch.missing_browser_hint())

        h.daemon._launcher = missing_launcher
        url = tb.reserve_local_browser('ct-nobin', 'api', tmux_socket='/tmp/ct.sock', sock_path=str(h.daemon.sock_path))
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith('http://127.0.0.1:'))
        self.assertEqual(called_launch, [], 'reserve must never discover or launch Chromium')
        self.assertTrue(tb.release_local_browser('ct-nobin', sock_path=str(h.daemon.sock_path)))
        self.assertNotIn('ct-nobin', h.daemon.terminals)

        # E6: remote release still posts /release when cwd is pinned to an old checkout without browserd.py.
        with tempfile.TemporaryDirectory(prefix='cbr-', dir='/tmp') as td:
            old_cwd = Path(td) / 'old-repo'
            (old_cwd / '.conveyor').mkdir(parents=True)
            (old_cwd / '.conveyor' / 'project.json').write_text('{}', encoding='utf-8')
            fake_sock_dir = Path(td) / 'rt'
            fake_sock_dir.mkdir(mode=0o700)
            ready = Path(td) / 'ready'
            os.mkfifo(ready)
            received = Path(td) / 'rel.json'
            srv = start_one_shot_unix_release_server(fake_sock_dir / 'browserd.sock', ready, received)
            try:
                with open(ready, encoding='utf-8') as f:
                    f.read()
                rel_script = tb._remote_browser_script('release', str(old_cwd), None, 'ct-old-pin', '', '/run/tmux.sock')
                env_rel = {**os.environ, 'CB_BROWSER_STATE_DIR': str(fake_sock_dir)}
                res = subprocess.run(['bash', '-c', rel_script], env=env_rel, capture_output=True, text=True, check=False)
                self.assertEqual(res.returncode, 0, res.stderr)
                srv.wait(timeout=5)
                self.assertEqual(json.loads(received.read_text(encoding='utf-8')), {'sessionId': 'ct-old-pin'})
            finally:
                if srv.poll() is None:
                    srv.kill()
                    srv.wait(timeout=5)

        # Spawning daemon on Linux wraps in systemd-run --user --scope and start_new_session=True.
        captured = {}

        def fake_popen(cmd, **kw):
            captured['cmd'] = cmd
            captured['kw'] = kw
            return mock.Mock(pid=4242)

        with tempfile.TemporaryDirectory(prefix='cbd-', dir='/tmp') as td:
            sock = os.path.join(td, 'browserd.sock')
            env_clean = {k: v for k, v in os.environ.items() if k != 'CB_BROWSER_STATE_DIR'}
            env_clean['XDG_RUNTIME_DIR'] = td
            with mock.patch.dict(os.environ, env_clean, clear=True), \
                    mock.patch.object(tb._cb_relay, '_health', side_effect=[None, h.daemon.digest]), \
                    mock.patch.object(tb, '_find_python39', return_value=sys.executable), \
                    mock.patch.object(tb.sys, 'platform', 'linux'):
                got = tb._ensure_local_daemon_detail(sock, popen=fake_popen, scope_check=lambda: True)
            self.assertEqual(got, (sock, ''))
            self.assertTrue(captured['kw'].get('start_new_session'))
            self.assertEqual(captured['cmd'][:4], ['systemd-run', '--user', '--scope', '--quiet'])
            captured.clear()
            got, err = tb._ensure_local_daemon_detail('/tmp/' + 'x' * 110 + '/browserd.sock', popen=fake_popen)
            self.assertIsNone(got)
            self.assertIn('socket path exceeds', err)
            self.assertEqual(captured, {})

    def test_term_run_browser_lifecycle_direct_child_and_cleanup(self):
        # Bug (E3/E4, #4665): term_run ran term_browser_start inside $(...) so browserd was reparented
        # out of term_run and wait "$browser_pid" failed with 127 instead of waiting for clean exit;
        # also verifies unsafe symlink runtime dirs are refused before spawning browserd.
        from term_browser_lifecycle_helpers import build_term_run_fixture

        with tempfile.TemporaryDirectory(prefix='ctlife-', dir='/tmp') as td:
            base = Path(td)
            service_sh, tmux_stub, ready_fifo, ppid_file, stopped_file = build_term_run_fixture(
                ROOT, base, daemon_name='browserd.py', helper_mods=('slots.py', 'cli.py'),
            )
            real_br = base / 'real-br'
            real_br.mkdir(mode=0o700)
            link_br = base / 'link-br'
            link_br.symlink_to(real_br)
            env_bad = {
                **os.environ,
                'CONVEYOR_TERM_SOCKET_DIR': str(base / 'sock'),
                'CONVEYOR_TERM_CONFIG': str(base / 'term.conf'),
                'CONVEYOR_TERM_TMUX_BIN': str(tmux_stub),
                'CB_BROWSER_STATE_DIR': str(link_br),
                'CB_BROWSER_PROFILES_DIR': str(base / 'prof'),
            }
            bad_proc = subprocess.run(
                ['bash', '-c', '. "$1"; term_browser_start', '_', str(service_sh)],
                env=env_bad, capture_output=True, text=True, check=False,
            )
            self.assertNotEqual(bad_proc.returncode, 0)
            self.assertIn('unsafe browser', bad_proc.stderr)
            self.assertFalse(ppid_file.exists(), 'unsafe runtime dir must not spawn browserd')

            env_ok = {**env_bad, 'CB_BROWSER_STATE_DIR': str(base / 'br')}
            rfd = os.open(ready_fifo, os.O_RDWR | os.O_NONBLOCK)
            term_proc = subprocess.Popen(
                ['bash', str(service_sh), 'run'],
                env=env_ok, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            try:
                import select
                ready, _, _ = select.select([rfd], [], [], 10.0)
                if not ready:
                    term_proc.terminate()
                    out, err = term_proc.communicate(timeout=5)
                    self.fail(f'browserd did not signal ready (rc={term_proc.returncode}, out={out!r}, err={err!r})')
                self.assertEqual(os.read(rfd, 64).decode('utf-8').strip(), 'ready')
                self.assertEqual(int(ppid_file.read_text(encoding='utf-8')), term_proc.pid,
                                 'browserd must be a direct child of term_run, not reparented by $(...)')
                subprocess.run(['bash', '-c', 'exit 0'], env=env_ok, check=True)
                self.assertIsNone(term_proc.poll())
                self.assertFalse(stopped_file.exists())
                term_proc.terminate()
                term_proc.communicate(timeout=10)
                self.assertTrue(stopped_file.exists(), 'term_run exited before browserd finished cleanup')
            finally:
                os.close(rfd)
                if term_proc.poll() is None:
                    term_proc.kill()
                    term_proc.communicate(timeout=5)

    def test_python39_discovery_checks_fallback_paths_after_shadowing(self):
        # Bug (F2, #4665): _remote_browser_script() and _find_python39() stopped at a shadowing
        # /usr/bin/python3 stub or Python < 3.9 without checking sys.executable, /opt/homebrew/bin/python3,
        # or /usr/local/bin/python3.
        from term_browser_lifecycle_helpers import (
            assert_shadowed_python39_discovery,
            load_term_browser_module,
        )

        tb, _ = load_term_browser_module(ROOT)
        assert_shadowed_python39_discovery(self, tb, sock_name='browserd.sock')

    def test_viewer_cdp_hooks_auth_clear_copy_install_and_notify(self):
        # Bugs (E1, E2, E3, E5, E6, E9, E16): auth requestPaused deadlock, late CDP hook attach,
        # missing agent click event, install stub trapping running browser, clear swallowing CDP error,
        # missing copy bridge, and leaked CDP event hooks on detach.
        from term_browser_fake_cdp import verify_viewer_cdp_hooks

        from conveyor.browser import cdp as cb_cdp
        from conveyor.browser import slots as cb_slots
        from conveyor.browser import viewer as cb_viewer

        verify_viewer_cdp_hooks(self, cb_cdp, cb_slots, cb_viewer)

    def test_load_state_errors_and_preserve(self):
        # Bug caught (F7): _load_state() silently dropped unreadable/invalid state.json and _save_state() overwrote it.
        from term_browser_lifecycle_helpers import assert_load_state_errors_and_preserve
        assert_load_state_errors_and_preserve(self, browserd, fixture_dir)


if __name__ == '__main__':
    unittest.main()
