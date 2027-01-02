# SPDX-License-Identifier: Apache-2.0
"""Live local file previews owned by the terminal's browser daemon."""
from __future__ import annotations

import asyncio
import json
import os
import stat
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

if __package__:
    from . import cdp, launch, viewer
else:
    import cdp
    import launch
    import viewer


@dataclass
class Watch:
    path: str
    url: str
    interval: int
    preserve: bool
    signature: tuple[int, int, int]
    auto: bool = False
    reloads: int = 0
    task: asyncio.Task | None = None

    def info(self, tid):
        return {'targetId': tid, 'path': self.path, 'url': self.url,
                'intervalMs': self.interval, 'preserveScroll': self.preserve}


def _signature(st):
    return st.st_mtime_ns, st.st_size, st.st_ino


def _list(rec):
    return [dict(entry.info(tid), reloads=entry.reloads) for tid, entry in rec.watch_tasks.items()]


def on_target_destroyed(rec, target_id):
    entry = rec.watch_tasks.pop(target_id, None)
    if entry:
        entry.task.cancel()


def stop_all(rec):
    for tid in list(rec.watch_tasks):
        on_target_destroyed(rec, tid)


def on_frame_navigated(rec, target_id, frame):
    entry = rec.watch_tasks.get(target_id)
    if entry and not frame.get('parentId') and frame.get('url', '').partition('#')[0] != entry.url:
        on_target_destroyed(rec, target_id)


def attach(rec, client):
    stop_all(rec)
    client.on_event('Target.targetDestroyed', lambda _, p, tid: on_target_destroyed(rec, p['targetId']))
    client.on_event('Page.frameNavigated', lambda _, p, tid: on_frame_navigated(rec, tid, p['frame']))


def browser_state(rec, launcher) -> tuple[bool, str]:
    """Return (available, error) without conflating invalid CB_BROWSER_BIN with ordinary absence."""
    if rec.cdp is not None or launcher is not launch.launch_browser:
        return True, ''
    try:
        return launch.discover_browser() is not None, ''
    except launch.BrowserNotFoundError as exc:
        return False, str(exc)


def status_response(rec, launcher) -> tuple[dict[str, Any], dict[str, str]]:
    """Build /cb/v1/status payload and X-Conveyor-Browser-State header from browser_state()."""
    has_browser, browser_err = browser_state(rec, launcher)
    data = {**rec.status_dict(), 'hasBrowser': has_browser}
    if browser_err:
        data['browserError'] = browser_err
        state = 'error'
    else:
        state = 'available' if has_browser else 'absent'
    return data, {'X-Conveyor-Browser-State': state}


def prepare(rec, method: str, route: str, body: dict[str, Any], *, launcher=None) -> tuple[int, dict | Watch]:
    """Return an HTTP response or a validated watch (status zero) for lazy launch."""
    if route == '/cb/v1/watch' and method == 'POST' and body.get('auto') is True and launcher is not None:
        has_browser, browser_err = browser_state(rec, launcher)
        if browser_err:
            rec.last_error = browser_err
            return 503, {'error': browser_err, 'hint': rec.browser_hint}
        if not has_browser:
            return 200, {'skipped': True, 'reason': 'no-browser', 'watching': False}
    if method == 'GET' and route == '/cb/v1/watch':
        return 200, {'watches': _list(rec)}
    if method != 'POST':
        return 405, {'error': 'method not allowed'}
    if route == '/cb/v1/unwatch':
        all_tabs = body.get('all', False)
        if not isinstance(all_tabs, bool) or ('targetId' in body and (
                all_tabs or not isinstance(body['targetId'], str) or not body['targetId'])):
            return 400, {'error': 'expected a targetId or all: true'}
        before = len(rec.watch_tasks)
        if all_tabs:
            stop_all(rec)
        elif rec.cdp:
            on_target_destroyed(rec, body.get('targetId', rec.cdp.active_target_id))
        return 200, {'stopped': before - len(rec.watch_tasks), 'watches': _list(rec)}

    path = body.get('path')
    if not isinstance(path, str) or not os.path.isabs(path) or any(ord(c) < 32 or ord(c) == 127 for c in path):
        return 400, {'error': 'watch requires an absolute path without control characters'}
    interval = body.get('intervalMs', 200)
    preserve = body.get('preserveScroll', True)
    auto = body.get('auto', False)
    if type(interval) is not int or not isinstance(preserve, bool) or not isinstance(auto, bool):
        return 400, {'error': 'intervalMs must be an integer and preserveScroll/auto must be booleans'}
    try:
        real = os.path.realpath(path)
        st = os.stat(real)
    except (FileNotFoundError, NotADirectoryError) as exc:
        return 404, {'error': str(exc)}
    except (OSError, ValueError) as exc:
        return 400, {'error': str(exc)}
    if not stat.S_ISREG(st.st_mode):
        return 400, {'error': f'not a regular file: {real}'}
    if auto:
        if any(entry.path == real for entry in rec.watch_tasks.values()):
            rec.auto_watched.add(real)
            return 200, {'skipped': True, 'reason': 'already-watched', 'path': real, 'watching': True}
        if real in rec.auto_watched:
            return 200, {'skipped': True, 'reason': 'already-auto-watched', 'path': real, 'watching': False}
    return 0, Watch(real, Path(real).as_uri(), max(100, min(interval, 5000)), preserve, _signature(st), auto=auto)


def _notify(rec, tid, entry, action):
    viewer.notify_viewers(rec, {'type': 'agentAction', 'action': action, 'url': entry.url, 'targetId': tid})


async def start(rec, entry: Watch):
    # Serialize watch starts per terminal so concurrent hooks cannot open duplicate tabs for one file.
    async with rec.watch_lock:
        if entry.auto:
            if any(w.path == entry.path for w in rec.watch_tasks.values()):
                rec.auto_watched.add(entry.path)
                return {'skipped': True, 'reason': 'already-watched', 'path': entry.path, 'watching': True}
            if entry.path in rec.auto_watched:
                return {'skipped': True, 'reason': 'already-auto-watched', 'path': entry.path, 'watching': False}
        client, ctrl = rec.cdp, rec.ctrl
        active = client.targets.get(client.active_target_id)
        for existing_tid, existing in rec.watch_tasks.items():
            if existing.path == entry.path and existing_tid in client.targets:
                tid = existing_tid
                await ctrl.switch_tab(tid)
                await ctrl.reload(tid, ignore_cache=True)
                break
        else:
            for page in client.page_targets():
                if page.url.partition('#')[0] == entry.url:
                    tid = page.target_id
                    await ctrl.switch_tab(tid)
                    await ctrl.reload(tid, ignore_cache=True)
                    break
            else:
                if active and active.url in ('', 'about:blank'):
                    result = await ctrl.open_url(entry.url)
                else:
                    result = await ctrl.new_tab(entry.url)
                tid = result['targetId']
        if rec.cdp is not client or not client.connected or tid not in client.targets:
            raise ValueError('watch tab closed during navigation')
        on_target_destroyed(rec, tid)
        entry.task = asyncio.create_task(_poll(rec, client, tid, entry))
        rec.watch_tasks[tid] = entry
        rec.auto_watched.add(entry.path)
        _notify(rec, tid, entry, 'navigate')
        return dict(entry.info(tid), watching=True, profileLabel=rec.profile_label())


async def _evaluate(client, sid, expression):
    try:
        result = await client.send('Runtime.evaluate', {'expression': expression, 'returnByValue': True},
                                   session_id=sid, timeout=2)
        return result.get('result', {}).get('value')
    except cdp.CDPError:
        return None  # Scroll is best effort when the document blocks evaluation.


_VIEW_STATE_JS = "({scroll:[window.scrollX,window.scrollY],details:Array.from(document.querySelectorAll('details'),d=>d.open)})"


async def _reload(rec, client, tid, entry):
    sid = client.targets[tid].session_id
    state = await _evaluate(client, sid, _VIEW_STATE_JS) if entry.preserve else None
    scroll = state.get('scroll') if isinstance(state, dict) else None
    details = state.get('details') if isinstance(state, dict) else None
    has_scroll = (isinstance(scroll, list) and len(scroll) == 2 and
                  all(type(v) in (int, float) for v in scroll) and any(scroll))
    has_details = (isinstance(details, list) and bool(details) and
                   all(isinstance(v, bool) for v in details))
    restore = has_scroll or has_details
    if restore:
        loaded = asyncio.get_running_loop().create_future()

        def on_load(_, params, target):
            if target == tid and not loaded.done():
                loaded.set_result(None)

        client.on_event('Page.loadEventFired', on_load)
    try:
        await rec.ctrl.reload(tid, ignore_cache=True)
        entry.reloads += 1
        _notify(rec, tid, entry, 'reload')
        if restore:
            # Try the current document even if a resource is still loading.
            await asyncio.wait([loaded], timeout=2)
            parts = []
            # Restore <details> before scrolling because expanding sections changes document height.
            if has_details:
                parts.append(
                    f'const _d={json.dumps(details)};'
                    'document.querySelectorAll("details").forEach((d,i)=>{if(i<_d.length)d.open=_d[i]})'
                )
            if has_scroll:
                parts.append(f'window.scrollTo({scroll[0]},{scroll[1]})')
            await _evaluate(client, sid, ';'.join(parts))
    finally:
        if restore:
            client.off_event('Page.loadEventFired', on_load)


async def _poll(rec, client, tid, entry):
    delay = entry.interval / 1000
    try:
        while client.connected and tid in client.targets:
            await asyncio.sleep(delay)
            try:
                candidate = _signature(os.stat(entry.path))
                if candidate == entry.signature or not candidate[1]:
                    continue
                await asyncio.sleep(min(0.1, delay / 2))
                if candidate != _signature(os.stat(entry.path)):
                    continue
            except OSError:
                continue  # An editor can briefly remove the file while replacing it.
            if not client.connected or tid not in client.targets:
                return
            entry.signature = candidate
            await _reload(rec, client, tid, entry)
    except (cdp.CDPError, ValueError) as exc:
        print(f'browserd: watch stopped for {entry.path}: {exc}', file=sys.stderr, flush=True)
    finally:
        if rec.watch_tasks.get(tid) is entry:
            del rec.watch_tasks[tid]
