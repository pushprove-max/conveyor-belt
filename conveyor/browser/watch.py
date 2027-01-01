# SPDX-License-Identifier: Apache-2.0
"""Live local file previews owned by the terminal's browser daemon."""
from __future__ import annotations

import asyncio
import os
import stat
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

if __package__:
    from . import cdp, viewer
else:
    import cdp
    import viewer


@dataclass
class Watch:
    path: str
    url: str
    interval: int
    preserve: bool
    signature: tuple[int, int, int]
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


def prepare(rec, method: str, route: str, body: dict[str, Any]) -> tuple[int, dict | Watch]:
    """Return an HTTP response or a validated watch (status zero) for lazy launch."""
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
    if type(interval) is not int or not isinstance(preserve, bool):
        return 400, {'error': 'intervalMs must be an integer and preserveScroll must be a boolean'}
    try:
        real = os.path.realpath(path)
        st = os.stat(real)
    except (FileNotFoundError, NotADirectoryError) as exc:
        return 404, {'error': str(exc)}
    except (OSError, ValueError) as exc:
        return 400, {'error': str(exc)}
    if not stat.S_ISREG(st.st_mode):
        return 400, {'error': f'not a regular file: {real}'}
    return 0, Watch(real, Path(real).as_uri(), max(100, min(interval, 5000)), preserve, _signature(st))


def _notify(rec, tid, entry, action):
    viewer.notify_viewers(rec, {'type': 'agentAction', 'action': action, 'url': entry.url, 'targetId': tid})


async def start(rec, entry: Watch):
    client, ctrl = rec.cdp, rec.ctrl
    active = client.targets.get(client.active_target_id)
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
    _notify(rec, tid, entry, 'navigate')
    return dict(entry.info(tid), watching=True, profileLabel=rec.profile_label())


async def _evaluate(client, sid, expression):
    try:
        result = await client.send('Runtime.evaluate', {'expression': expression, 'returnByValue': True},
                                   session_id=sid, timeout=2)
        return result.get('result', {}).get('value')
    except cdp.CDPError:
        return None  # Scroll is best effort when the document blocks evaluation.


async def _reload(rec, client, tid, entry):
    sid = client.targets[tid].session_id
    pos = await _evaluate(client, sid, '[window.scrollX, window.scrollY]') if entry.preserve else None
    restore = (isinstance(pos, list) and len(pos) == 2 and
               all(type(v) in (int, float) for v in pos) and any(pos))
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
            await _evaluate(client, sid, f'window.scrollTo({pos[0]}, {pos[1]})')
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
