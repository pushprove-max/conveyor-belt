# SPDX-License-Identifier: Apache-2.0
"""Isolated daemon loop with fake process and tmux fixtures."""
from __future__ import annotations

import asyncio
import os
import stat
import subprocess
import threading
import unittest
from pathlib import Path
from unittest import mock

from fixture_dir import fixture_dir
from term_browser_fake_cdp import FakeProc as _FakeProc


def _make_exec(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text('#!/bin/sh\nexit 0\n', encoding='utf-8')
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


class DaemonFixture:
    """Runs BrowserDaemon on a background thread with an isolated temp dir and fake CDP servers."""

    def __init__(self, test_case: unittest.TestCase, *, console_limit: int = 500, network_limit: int = 500) -> None:
        self.tc = test_case
        self.tmp = Path(fixture_dir(test_case.addCleanup, 'cb.', 48))
        self.runtime_dir = self.tmp / 'rt'
        self.profiles_dir = self.tmp / 'profiles'
        self.launch_count = 0
        self.launched_profiles: list[str] = []
        self.fakes: list[object] = []
        self.next_uuid_idx = 0
        self.tmux_replies: dict[str, subprocess.CompletedProcess] = {}
        self.killed_procs: list[_FakeProc] = []
        self.console_limit = console_limit
        self.network_limit = network_limit
        self.loop = asyncio.new_event_loop()
        self.thread = threading.Thread(target=self._run_loop, daemon=True)
        self.thread.start()
        self.daemon = self._make_daemon()
        self.call_async(self.daemon.start())
        test_case.addCleanup(self.shutdown)

    def _run_loop(self) -> None:
        asyncio.set_event_loop(self.loop)
        self.loop.run_forever()

    def call_async(self, coro):
        return asyncio.run_coroutine_threadsafe(coro, self.loop).result(timeout=10)

    def _make_daemon(self):
        def _fake_launcher(profile_dir: str):
            self.launch_count += 1
            self.launched_profiles.append(profile_dir)
            self.next_uuid_idx += 1
            fake = self.fake_server(uuid=f'uuid-{self.next_uuid_idx}')
            self.call_async(fake.start())
            self.fakes.append(fake)
            proc = _FakeProc(pid=40000 + self.launch_count, stderr_lines=[f'DevTools listening on {fake.ws_url}'])
            return self.launched(
                proc=proc,
                binary='/fake/bin',
                ws_url=fake.ws_url,
                host='127.0.0.1',
                port=fake.port,
                browser_uuid=fake.uuid,
                used_no_sandbox=False,
                used_scope=False,
                command=['/fake/bin'],
            )

        def _fake_tmux(args: list[str]) -> subprocess.CompletedProcess:
            # Find session id after '-t'
            sid = ''
            if '-t' in args:
                sid = args[args.index('-t') + 1].lstrip('=')
            return self.tmux_replies.get(
                sid,
                subprocess.CompletedProcess(args, 0, stdout=f'{sid}\t0\n', stderr=''),
            )

        def _fake_kill(proc) -> None:
            self.killed_procs.append(proc)
            proc.terminate()

        return self.daemon_class(
            runtime_dir=self.runtime_dir,
            profiles_dir=self.profiles_dir,
            port_min=0,
            port_max=0,
            launcher=_fake_launcher,
            pid_alive_fn=lambda pid: bool(pid and pid >= 40000),
            tmux_runner=_fake_tmux,
            kill_fn=_fake_kill,
            reap_interval=0,
            console_limit=self.console_limit,
            network_limit=self.network_limit,
        )

    def check_save(self, rec, watch, path, *, preserve):
        """Wait for actual stat ticks and CDP messages across a partial save."""
        fake = self.fakes[0]
        fake.commands.clear()
        restored = threading.Event()
        reloaded = threading.Event()
        dispatch = fake._dispatch
        read = watch._VIEW_STATE_JS
        fake.eval_results[read] = {'scroll': [12, 345], 'details': [True, False]}

        async def observe(ws, msg):
            await dispatch(ws, msg)
            if msg['method'] == 'Page.reload':
                await fake.emit('Page.loadEventFired', {}, msg['sessionId'])
            if 'window.scrollTo' in msg.get('params', {}).get('expression', ''):
                restored.set()

        def notify(event):
            if event.get('action') == 'reload' and event['targetId'] == 'T1':
                reloaded.set()

        def tick():
            seen = threading.Event()

            def sample(name):
                try:
                    return os.stat(name)
                finally:
                    seen.set()

            with mock.patch.object(watch, 'os', stat=sample):
                self.tc.assertTrue(seen.wait(3), 'poll stopped during partial save')

        rec.viewer_listeners.add(notify)
        try:
            with mock.patch.object(fake, '_dispatch', observe):
                if preserve:
                    path.write_bytes(b'')
                    tick()
                    tick()
                    self.tc.assertFalse(reloaded.is_set(), 'reloaded a truncated file')
                    path.write_text('edited in place')
                else:
                    replacement = path.with_suffix('.tmp')
                    replacement.write_text('atomic edit')
                    path.unlink()
                    tick()
                    self.tc.assertFalse(reloaded.is_set(), 'reloaded a missing file')
                    os.replace(replacement, path)
                self.tc.assertTrue(reloaded.wait(4), 'save did not reload the watched target')
                if preserve:
                    self.tc.assertTrue(restored.wait(4), 'scroll was lost after reload')
        finally:
            rec.viewer_listeners.remove(notify)
        expected = [('Page.reload', {'ignoreCache': True}, 'S-T1')]
        if preserve:
            expected.insert(0, ('Runtime.evaluate', {'expression': read, 'returnByValue': True}, 'S-T1'))
            expected.append(('Runtime.evaluate', {
                'expression': (
                    'const _d=[true, false];'
                    'document.querySelectorAll("details").forEach((d,i)=>{if(i<_d.length)d.open=_d[i]});'
                    'window.scrollTo(12,345)'
                ),
                'returnByValue': True,
            }, 'S-T1'))
        self.tc.assertEqual(fake.commands, expected)

    def shutdown(self) -> None:
        try:
            self.call_async(self.daemon.stop(close_browsers=True))
        except (OSError, RuntimeError, TimeoutError):
            pass
        for fake in self.fakes:
            try:
                self.call_async(fake.stop())
            except (OSError, RuntimeError, TimeoutError):
                pass
        self.loop.call_soon_threadsafe(self.loop.stop)
        self.thread.join(timeout=5)
        self.loop.close()
