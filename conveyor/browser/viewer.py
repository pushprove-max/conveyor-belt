# SPDX-License-Identifier: Apache-2.0
"""Multiplexed live viewer WebSocket handler (/cb/v1/viewer) for browserd."""
from __future__ import annotations

import asyncio
import base64
import json
import sys
from pathlib import Path
from typing import Any

if __package__:
    from . import cdp as _cdp
    from . import launch as _launch
else:
    import cdp as _cdp
    import launch as _launch

# A command that fails with one of these is reported to the viewer and its loop goes on.
_COMMAND_ERRORS = (_cdp.CDPError, ValueError, KeyError, TypeError, OSError, TimeoutError)
_NATIVE_PICK_JS = (Path(__file__).parent / 'native_pick.js').read_text(encoding='utf-8')
_MOUSE_EVENTS = {
    'move': 'mouseMoved',
    'down': 'mousePressed',
    'up': 'mouseReleased',
    'wheel': 'mouseWheel',
}
_KEY_EVENTS = {
    'down': 'keyDown',
    'up': 'keyUp',
    'rawDown': 'rawKeyDown',
    'char': 'char',
}
_KEY_DOM_CODES: dict[str, tuple[str, int]] = {
    'Enter': ('Enter', 13),
    'Tab': ('Tab', 9),
    'Escape': ('Escape', 27),
    'Backspace': ('Backspace', 8),
    'Delete': ('Delete', 46),
    'ArrowUp': ('ArrowUp', 38),
    'ArrowDown': ('ArrowDown', 40),
    'ArrowLeft': ('ArrowLeft', 37),
    'ArrowRight': ('ArrowRight', 39),
    'Home': ('Home', 36),
    'End': ('End', 35),
    'PageUp': ('PageUp', 33),
    'PageDown': ('PageDown', 34),
    ' ': ('Space', 32),
}


async def _safe_send(ws: _cdp.AsyncWebSocket, msg: dict[str, Any]) -> None:
    if ws.closed:
        return
    try:
        await ws.send_text(json.dumps(msg, separators=(',', ':')))
    except (_cdp.WebSocketClosed, OSError, ConnectionError):
        pass


async def _read_history(ws: _cdp.AsyncWebSocket, rec: Any, state: dict[str, Any],
                        cdp: Any, active: _cdp.TargetState) -> None:
    loop = asyncio.get_running_loop()
    deadline = loop.time() + 2
    sid = active.session_id

    def current() -> bool:
        return (not ws.closed and rec.cdp is cdp and cdp.connected
                and state.get('history_task') is asyncio.current_task()
                and cdp.targets.get(cdp.active_target_id) is active and active.session_id == sid)

    while current():
        try:
            history = await cdp.send('Page.getNavigationHistory', session_id=sid, timeout=deadline - loop.time())
            index = history['currentIndex']
            can_back = index > 0
            can_forward = index + 1 < len(history['entries'])
        except _COMMAND_ERRORS as exc:
            remaining = deadline - loop.time()
            if isinstance(exc, _cdp.CDPError) and str(exc) == 'Not attached to an active page' and remaining > 0:
                await asyncio.sleep(min(0.1, remaining))
                if loop.time() < deadline:
                    continue
            if current():
                print(f'browserd: Cannot read navigation history: {exc}', file=sys.stderr, flush=True)
            return
        if current():
            active.extra.update(canBack=can_back, canForward=can_forward)
            await _emit_tabs(ws, rec)
        return


def _cancel_history(state: dict[str, Any]) -> None:
    task = state.pop('history_task', None)
    if task:
        task.cancel()


async def _emit_tabs(ws: _cdp.AsyncWebSocket, rec: Any, *, history_state: dict[str, Any] | None = None,
                     navigated: str | None = None) -> None:
    if rec.cdp is None or not rec.cdp.connected:
        await _safe_send(ws, {'type': 'tabs', 'tabs': [], 'activeTargetId': None})
        return
    cdp = rec.cdp
    active = cdp.targets.get(cdp.active_target_id)
    # URLs alone cannot distinguish a new visit from Back or Forward. Only
    # refresh on navigation or activation, never for frames or title updates.
    if history_state is not None:
        _cancel_history(history_state)
        if active and active.session_id:
            history_state['history_task'] = asyncio.create_task(_read_history(ws, rec, history_state, cdp, active))
    pages = cdp.page_targets()
    tabs = [
        {
            'index': idx,
            'targetId': p.target_id,
            'title': p.title,
            'url': p.url,
            'openerId': p.opener_id,
            'active': p.target_id == cdp.active_target_id,
            'canBack': p.extra.get('canBack', False),
            'canForward': p.extra.get('canForward', False),
        }
        for idx, p in enumerate(pages)
    ]
    await _safe_send(ws, {'type': 'tabs', 'tabs': tabs, 'activeTargetId': cdp.active_target_id,
                          'navigatedTargetId': navigated})


async def _emit_status(ws: _cdp.AsyncWebSocket, rec: Any, *, streaming: bool) -> None:
    st = rec.status_dict()
    st['type'] = 'status'
    st['streaming'] = streaming
    await _safe_send(ws, st)


async def _start_stream(ws: _cdp.AsyncWebSocket, rec: Any, state: dict[str, Any], opts: dict[str, Any] | None = None) -> bool:
    if state['viewer'] is not None:
        if opts is not None and rec.cdp is not None and opts != getattr(rec.cdp, '_screencast_opts', {}):
            rec.cdp._screencast_opts = opts
            await rec.cdp.screencast.restart_if_active()
        return True
    try:
        await rec.daemon_ensure(rec)
    except (_launch.BrowserNotFoundError, _launch.BrowserLaunchError, _cdp.CDPError, OSError, TimeoutError) as exc:
        if isinstance(exc, _launch.BrowserNotFoundError):
            await _safe_send(ws, {
                'type': 'browserMissing',
                'error': str(exc),
                'hint': rec.browser_hint or _launch.missing_browser_hint(),
            })
        else:
            await _safe_send(ws, {'type': 'error', 'message': str(exc)})
        return False
    assert rec.cdp is not None
    if opts is not None:
        rec.cdp._screencast_opts = opts
    _attach_cdp_hooks(ws, rec, state)
    await _enable_file_chooser_on_active(rec, state)
    viewer = await rec.cdp.screencast.subscribe(ws.send_binary, with_meta=True)
    state['viewer'] = viewer
    await _emit_status(ws, rec, streaming=True)
    await _emit_tabs(ws, rec, history_state=state)
    await _emit_downloads(ws, rec)
    return True


def _parse_stream_opts(msg: dict[str, Any]) -> dict[str, Any]:
    opts: dict[str, Any] = {}
    q = msg.get('quality')
    if isinstance(q, (int, float)) and not isinstance(q, bool):
        opts['quality'] = max(20, min(95, int(q)))
    for src_key, dst_key in (('maxWidth', 'maxWidth'), ('maxHeight', 'maxHeight')):
        v = msg.get(src_key)
        if isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0:
            opts[dst_key] = max(160, min(3840, int(v)))
    return opts


def _format_download(entry: dict[str, Any], download_dir: str) -> dict[str, Any]:
    import os
    guid = str(entry.get('guid') or '')
    fpath = str(entry.get('filePath') or '')
    suggested = str(entry.get('suggestedFilename') or '')
    fname = os.path.basename(fpath) if fpath else os.path.basename(suggested.replace('\\', '/'))
    host_path = fpath or (os.path.join(download_dir, fname) if (download_dir and fname) else '')
    return {
        'dlId': guid,
        'guid': guid,
        'url': str(entry.get('url') or ''),
        'filename': fname or suggested or 'download',
        'suggestedFilename': suggested,
        'hostPath': host_path,
        'state': str(entry.get('state') or 'inProgress'),
        'receivedBytes': int(entry.get('receivedBytes') or 0),
        'totalBytes': int(entry.get('totalBytes') or 0),
        'timestamp': entry.get('timestamp'),
    }


async def _emit_downloads(ws: _cdp.AsyncWebSocket, rec: Any) -> None:
    if rec.cdp is None:
        await _safe_send(ws, {'type': 'downloads', 'entries': []})
        return
    dl_dir = str(getattr(rec, 'download_dir', '') or '')
    snap = rec.cdp.download_buf.snapshot()
    entries = [_format_download(e, dl_dir) for e in snap.get('entries', []) if isinstance(e, dict)]
    await _safe_send(ws, {'type': 'downloads', 'entries': entries})


def _validate_chooser_files(raw_files: Any) -> list[str]:
    if not isinstance(raw_files, list):
        raise TypeError('files must be a list')
    out: list[str] = []
    for item in raw_files:
        if not isinstance(item, str) or not item.startswith('/') or any(ord(ch) < 32 or ord(ch) == 127 for ch in item):
            raise ValueError(f'invalid chooser file path: {item!r}')
        out.append(item)
    return out


async def _enable_file_chooser_on_active(rec: Any, state: dict[str, Any]) -> None:
    if rec.cdp is None or not rec.cdp.connected:
        return
    try:
        _, sid = await rec.cdp.ensure_session()
    except _cdp.CDPError:
        return
    sids = state.setdefault('intercept_sids', set())
    if sid in sids:
        return
    try:
        await rec.cdp.send('Page.setInterceptFileChooserDialog', {'enabled': True}, session_id=sid)
        sids.add(sid)
    except _cdp.CDPError:
        pass


async def _disable_file_chooser_all(rec: Any, state: dict[str, Any]) -> None:
    sids = list(state.get('intercept_sids') or ())
    if state.get('intercept_sids') is not None:
        state['intercept_sids'].clear()
    if not sids or rec.cdp is None or not rec.cdp.connected:
        return
    for sid in sids:
        try:
            await rec.cdp.send('Page.setInterceptFileChooserDialog', {'enabled': False}, session_id=sid)
        except _cdp.CDPError:
            pass


async def _handle_file_chooser_result(ws: _cdp.AsyncWebSocket, rec: Any, msg: dict[str, Any]) -> None:
    if rec.cdp is None or not rec.cdp.connected:
        await _safe_send(ws, {'type': 'fileChooser', 'open': False, 'applied': False})
        return
    raw_files = msg.get('files') or []
    if not raw_files:
        await _safe_send(ws, {'type': 'fileChooser', 'open': False, 'applied': False})
        return
    files = _validate_chooser_files(raw_files)
    bid = int(msg.get('backendNodeId') or 0)
    if bid <= 0:
        raise ValueError('backendNodeId must be a positive integer')
    _, sid = await rec.cdp.ensure_session()
    await rec.cdp.send('DOM.setFileInputFiles', {'files': files, 'backendNodeId': bid}, session_id=sid)
    await _safe_send(ws, {'type': 'fileChooser', 'open': False, 'applied': True, 'count': len(files)})


async def _handle_viewport(ws: _cdp.AsyncWebSocket, rec: Any, msg: dict[str, Any]) -> None:
    if rec.cdp is None or not rec.cdp.connected:
        return
    _, sid = await rec.cdp.ensure_session()
    mode = str(msg.get('mode') or 'fit')
    if mode == 'responsive':
        width = max(240, min(3840, int(msg.get('width') or 390)))
        height = max(240, min(3840, int(msg.get('height') or 844)))
        dpr = max(1.0, min(4.0, float(msg.get('deviceScaleFactor') or 1.0)))
        mobile = bool(msg.get('mobile', width < 768))
        await rec.cdp.send('Emulation.setDeviceMetricsOverride', {
            'width': width, 'height': height, 'deviceScaleFactor': dpr, 'mobile': mobile,
        }, session_id=sid)
        await _safe_send(ws, {'type': 'viewport', 'mode': 'responsive', 'width': width, 'height': height})
    else:
        await rec.cdp.send('Emulation.clearDeviceMetricsOverride', session_id=sid)
        await _safe_send(ws, {'type': 'viewport', 'mode': 'fit'})


async def _stop_stream(rec: Any, state: dict[str, Any]) -> None:
    _cancel_history(state)
    viewer = state.get('viewer')
    state['viewer'] = None
    if viewer is not None and rec.cdp is not None:
        await rec.cdp.screencast.unsubscribe(viewer.viewer_id)


def notify_viewers(rec: Any, event: dict[str, Any]) -> None:
    """Broadcast a daemon event (e.g. cdpAttached or agentAction) to attached viewer sockets."""
    listeners = getattr(rec, 'viewer_listeners', None)
    if not listeners:
        return
    for fn in list(listeners):
        fn(event)


def _detach_cdp_hooks(state: dict[str, Any]) -> None:
    cdp = state.get('hooked_cdp')
    entries = state.get('hook_entries') or []
    if cdp is not None and entries:
        for ev_name, wrapper in entries:
            cdp.off_event(ev_name, wrapper)
    state['hook_entries'] = []
    state['hooked_cdp'] = None


async def _disable_fetch_if_active(rec: Any, state: dict[str, Any]) -> None:
    sid = state.get('fetch_sid')
    state['fetch_sid'] = ''
    if sid and rec.cdp is not None and rec.cdp.connected:
        try:
            await rec.cdp.send('Fetch.disable', session_id=sid)
        except _cdp.CDPError:
            pass


def _attach_cdp_hooks(ws: _cdp.AsyncWebSocket, rec: Any, state: dict[str, Any]) -> None:
    if rec.cdp is None:
        return
    if state.get('hooked_cdp') is rec.cdp:
        return
    _detach_cdp_hooks(state)
    cdp = rec.cdp
    state['hooked_cdp'] = cdp
    state['hook_entries'] = []
    loop = asyncio.get_running_loop()

    def _spawn(coro: Any) -> None:
        if ws.closed:
            return
        t = loop.create_task(coro)
        state['tasks'].add(t)
        t.add_done_callback(state['tasks'].discard)

    async def _on_target_change(_method: str, params: dict[str, Any], _tid: str | None) -> None:
        info = params.get('targetInfo') or {}
        if _method == 'Target.targetCreated' and info.get('type') == 'page' and info.get('openerId'):
            new_tid = info.get('targetId', '')
            if new_tid and new_tid in cdp.targets:
                cdp.active_target_id = new_tid
                try:
                    await _enable_file_chooser_on_active(rec, state)
                    await cdp.screencast.restart_if_active()
                except _cdp.CDPError:
                    pass
        elif _method == 'Target.targetDestroyed':
            destroyed = params.get('targetId', '')
            opener = state['openers'].pop(destroyed, '')
            if opener and opener in cdp.targets:
                cdp.active_target_id = opener
                try:
                    await _enable_file_chooser_on_active(rec, state)
                    await cdp.screencast.restart_if_active()
                except _cdp.CDPError:
                    pass
        if info.get('openerId') and info.get('targetId'):
            state['openers'][info['targetId']] = info['openerId']
        refresh = state['viewer'] is not None and _method == 'Target.targetDestroyed'
        await _emit_tabs(ws, rec, history_state=state if refresh else None)

    async def _on_nav(_method: str, params: dict[str, Any], target_id: str | None) -> None:
        frame = params.get('frame') or {}
        target = cdp.targets.get(target_id)
        if not target or rec.cdp is not cdp:
            return
        if _method == 'Page.navigatedWithinDocument':
            if params.get('frameId') != target.frame_id:
                return
            if params.get('url'):
                target.url = params['url']
        if not frame.get('parentId'):
            if target_id == state.get('picker_target'):
                state.pop('picker_target', None)
            viewing = state['viewer'] is not None
            refresh = viewing and target_id == cdp.active_target_id
            await _emit_tabs(ws, rec, history_state=state if refresh else None,
                             navigated=None if frame.get('unreachableUrl') else target_id)
            # The daemon reports agent actions. A live viewer can also navigate by hand.
            if viewing:
                return
            url = str(frame.get('url') or '')
            if url and url != 'about:blank' and target_id == cdp.active_target_id:
                await _safe_send(ws, {'type': 'agentAction', 'action': 'navigate', 'url': url, 'targetId': target_id})

    async def _on_dialog_open(_method: str, params: dict[str, Any], target_id: str | None) -> None:
        await _safe_send(ws, {
            'type': 'dialog',
            'open': True,
            'dialogType': params.get('type', 'alert'),
            'message': params.get('message', ''),
            'defaultPrompt': params.get('defaultPrompt', ''),
            'url': params.get('url', ''),
            'targetId': target_id or '',
        })

    async def _on_dialog_closed(_method: str, _params: dict[str, Any], target_id: str | None) -> None:
        await _safe_send(ws, {'type': 'dialog', 'open': False, 'targetId': target_id or ''})

    async def _on_response(_method: str, params: dict[str, Any], target_id: str | None) -> None:
        resp = params.get('response') or {}
        if params.get('type') == 'Document' and resp.get('status') == 401:
            await _safe_send(ws, {
                'type': 'authChallenge',
                'open': True,
                'url': resp.get('url', ''),
                'status': 401,
                'realm': (resp.get('headers') or {}).get('www-authenticate', ''),
                'targetId': target_id or '',
            })

    async def _on_request_paused(_method: str, params: dict[str, Any], target_id: str | None) -> None:
        req_id = params.get('requestId', '')
        if not req_id or not target_id:
            return
        st = cdp.targets.get(target_id)
        if st is None or not st.session_id:
            return
        try:
            await cdp.send('Fetch.continueRequest', {'requestId': req_id}, session_id=st.session_id)
        except _cdp.CDPError:
            pass

    async def _on_auth_req(_method: str, params: dict[str, Any], target_id: str | None) -> None:
        pending = state.get('pending_auth')
        req_id = params.get('requestId', '')
        if not req_id or not target_id:
            return
        st = cdp.targets.get(target_id)
        if st is None or not st.session_id:
            return
        if pending:
            state['pending_auth'] = None
            resp_obj: dict[str, Any] = {'response': 'ProvideCredentials', **pending}
            try:
                await cdp.send('Fetch.continueWithAuth', {'requestId': req_id, 'authChallengeResponse': resp_obj}, session_id=st.session_id)
            finally:
                state['fetch_sid'] = ''
                try:
                    await cdp.send('Fetch.disable', session_id=st.session_id)
                except _cdp.CDPError:
                    pass
                await _safe_send(ws, {'type': 'authChallenge', 'open': False, 'targetId': target_id})
        else:
            await cdp.send('Fetch.continueWithAuth', {'requestId': req_id, 'authChallengeResponse': {'response': 'Default'}}, session_id=st.session_id)

    async def _on_download_event(_method: str, params: dict[str, Any], _target_id: str | None) -> None:
        guid = str(params.get('guid') or '')
        if not guid:
            return
        entry = cdp.download_buf.find_by('guid', guid) or {'guid': guid, **params}
        dl_dir = str(getattr(rec, 'download_dir', '') or '')
        await _safe_send(ws, {'type': 'download', 'download': _format_download(entry, dl_dir)})

    async def _on_file_chooser(_method: str, params: dict[str, Any], target_id: str | None) -> None:
        await _safe_send(ws, {
            'type': 'fileChooser',
            'open': True,
            'backendNodeId': int(params.get('backendNodeId') or 0),
            'frameId': str(params.get('frameId') or ''),
            'mode': str(params.get('mode') or 'selectSingle'),
            'targetId': target_id or '',
        })

    for ev_name, cb in (
        ('Target.targetCreated', _on_target_change),
        ('Target.targetInfoChanged', _on_target_change),
        ('Target.targetDestroyed', _on_target_change),
        ('Page.frameNavigated', _on_nav),
        ('Page.navigatedWithinDocument', _on_nav),
        ('Page.javascriptDialogOpening', _on_dialog_open),
        ('Page.javascriptDialogClosed', _on_dialog_closed),
        ('Page.fileChooserOpened', _on_file_chooser),
        ('Browser.downloadWillBegin', _on_download_event),
        ('Browser.downloadProgress', _on_download_event),
        ('Network.responseReceived', _on_response),
        ('Fetch.requestPaused', _on_request_paused),
        ('Fetch.authRequired', _on_auth_req),
    ):
        wrapper = lambda m, p, t, fn=cb: _spawn(fn(m, p, t))
        cdp.on_event(ev_name, wrapper)
        state['hook_entries'].append((ev_name, wrapper))


class _PointerLane:
    """Sends mouse moves, or wheel steps, without holding the viewer's loop.

    One is in progress at a time, until a later action needs the waiting ones in Chromium before it.
    """

    def __init__(self, ws: _cdp.AsyncWebSocket) -> None:
        self._ws = ws
        self._waiting: list[tuple[Any, str, dict[str, Any]]] = []
        self._tasks: set[asyncio.Task[None]] = set()

    def put(self, cdp: Any, sid: str, params: dict[str, Any]) -> None:
        """Replace the waiting move with this newer one, or add this wheel step to the last waiting step."""
        if params['type'] == 'mouseMoved':
            self._waiting.clear()
        elif self._waiting:
            old_cdp, old_sid, old = self._waiting[-1]
            # Another tab, place or modifier (Ctrl+wheel zooms) is a different action: that step waits on its own.
            if old_cdp is cdp and old_sid == sid and all(old[k] == params[k] for k in ('x', 'y', 'modifiers')):
                params['deltaX'] += old['deltaX']
                params['deltaY'] += old['deltaY']
                self._waiting.pop()
        self._waiting.append((cdp, sid, params))
        if not self._tasks:
            self._start_next()

    def _start_next(self) -> None:
        if self._waiting:
            task = asyncio.get_running_loop().create_task(self._deliver(*self._waiting.pop(0)))
            self._tasks.add(task)
            task.add_done_callback(self._ended)

    def _ended(self, task: asyncio.Task[None]) -> None:
        self._tasks.discard(task)
        if not self._tasks:
            self._start_next()

    def drop_hover(self) -> None:
        """Drop a waiting move that is not part of a drag."""
        self._waiting = [item for item in self._waiting if item[2].get('buttons')]

    async def write_waiting(self) -> None:
        """Return when no move waits and the last one is written to Chromium; its answer can still be due."""
        while self._waiting and self._tasks:
            await asyncio.wait(self._tasks)
        # One turn of the event loop lets a task that was just made write its move.
        await asyncio.sleep(0)

    async def write_all(self) -> None:
        """Write each waiting step to Chromium now, in order, without a wait for an answer."""
        while self._waiting:
            self._start_next()
        await asyncio.sleep(0)  # The new tasks write in this turn of the event loop.

    async def finish(self) -> None:
        """Write each waiting step, then wait for Chromium's answers to all of them together."""
        await self.write_all()
        while self._tasks:
            await asyncio.wait(self._tasks)

    def in_progress(self) -> bool:
        return bool(self._tasks)

    def cancel(self) -> None:
        self._waiting.clear()
        for task in self._tasks:
            task.cancel()

    async def _deliver(self, cdp: Any, sid: str, params: dict[str, Any]) -> None:
        try:
            await cdp.send('Input.dispatchMouseEvent', params, session_id=sid)
        except _COMMAND_ERRORS as exc:
            await _safe_send(self._ws, {'type': 'error', 'message': str(exc)})


def _pointer_lane(ws: _cdp.AsyncWebSocket, state: dict[str, Any], ev: str) -> _PointerLane:
    lanes = state.setdefault('pointer_lanes', {})
    if ev not in lanes:
        lanes[ev] = _PointerLane(ws)
    return lanes[ev]


async def _handle_mouse(ws: _cdp.AsyncWebSocket, rec: Any, state: dict[str, Any], msg: dict[str, Any]) -> None:
    if rec.cdp is None or rec.ctrl is None or not rec.cdp.connected:
        return
    ev = _MOUSE_EVENTS.get(str(msg.get('event') or ''))
    if not ev:
        return
    x = float(msg.get('x') or 0)
    y = float(msg.get('y') or 0)
    if ev == 'mouseReleased' and state.pop('picker_button', None) == msg.get('button', 'left'):
        return
    if ev in ('mousePressed', 'mouseReleased'):
        moves = _pointer_lane(ws, state, 'mouseMoved')
        if ev == 'mousePressed':
            moves.drop_hover()
        await moves.write_waiting()
        # Chromium gets the scroll before the press, in order. The press does not wait for its answers.
        await _pointer_lane(ws, state, 'mouseWheel').write_all()
    st, sid = await rec.cdp.ensure_session()
    if ev == 'mouseMoved':
        shown = msg.get('targetId')
        if shown and shown != st.target_id:
            return  # The pointer was over another tab's picture; the active tab's first picture ends this.
    if ev == 'mousePressed':
        state.pop('picker_button', None)
        state.pop('picker', None)
        state.pop('picker_target', None)
        if msg.get('targetId') and msg['targetId'] != st.target_id:
            state['picker_button'] = msg.get('button', 'left')
            return
        state['picker_target'] = st.target_id
        wheel = _pointer_lane(ws, state, 'mouseWheel')
        # Chromium answers a hit test ahead of queued wheel steps. Where the scroll can bring a native input
        # to this point, the hit test must come after them.
        if wheel.in_progress():
            try:
                must_wait = await rec.ctrl.scroll_may_bring_native_input(sid, x, y)
            except _COMMAND_ERRORS as exc:
                # Report it, and keep the click: after the scroll, the hit test is right without this check.
                await _safe_send(ws, {
                    'type': 'error',
                    'message': f'The click waits for the scroll, because the check for native inputs failed: {exc}',
                })
                must_wait = True
            if must_wait:
                await wheel.finish()
        native = await rec.ctrl.hit_test_native_input(sid, x, y)
        if native is not None:
            state['picker_button'] = msg.get('button', 'left')
            if native.get('disabled') or not state.get('picker_target'):
                return
            state['picker'] = (sid, msg.get('pressId'), native['backendDOMNodeId'], native['kind'])
            await _safe_send(ws, {'type': 'nativeInput', 'x': x, 'y': y, 'targetId': st.target_id,
                                  'pressId': msg.get('pressId'), **native})
            return
        state.pop('picker_target', None)
    params: dict[str, Any] = {'type': ev, 'x': x, 'y': y, 'modifiers': int(msg.get('modifiers') or 0)}
    if ev in ('mousePressed', 'mouseReleased'):
        params['button'] = str(msg.get('button') or 'left')
        params['clickCount'] = int(msg.get('clickCount') or 1)
    elif ev == 'mouseWheel':
        params['deltaX'] = float(msg.get('deltaX') or 0)
        params['deltaY'] = float(msg.get('deltaY') or 0)
    else:
        held = int(msg.get('buttons') or 0) & 7
        if held:
            params['buttons'] = held
            params['button'] = 'left' if held & 1 else ('right' if held & 2 else 'middle')
    if ev in ('mouseMoved', 'mouseWheel'):
        _pointer_lane(ws, state, ev).put(rec.cdp, sid, params)
        return
    await rec.cdp.send('Input.dispatchMouseEvent', params, session_id=sid)


async def _handle_key(rec: Any, msg: dict[str, Any]) -> None:
    if rec.cdp is None or not rec.cdp.connected:
        return
    ev = _KEY_EVENTS.get(str(msg.get('event') or ''))
    if not ev:
        return
    key = str(msg.get('key') or '')
    code_default, vk_default = _KEY_DOM_CODES.get(key, (str(msg.get('code') or key), int(msg.get('keyCode') or 0)))
    params: dict[str, Any] = {
        'type': ev,
        'key': key,
        'code': str(msg.get('code') or code_default),
        'modifiers': int(msg.get('modifiers') or 0),
        'windowsVirtualKeyCode': int(msg.get('keyCode') or vk_default),
        'nativeVirtualKeyCode': int(msg.get('keyCode') or vk_default),
    }
    text = msg.get('text')
    if isinstance(text, str) and text and ev in ('keyDown', 'char'):
        params['text'] = text
    _, sid = await rec.cdp.ensure_session()
    await rec.cdp.send('Input.dispatchKeyEvent', params, session_id=sid)


async def _handle_nav(ws: _cdp.AsyncWebSocket, rec: Any, state: dict[str, Any], msg: dict[str, Any]) -> None:
    action = str(msg.get('action') or '')
    if not await _start_stream(ws, rec, state):
        return
    ctrl = rec.ctrl
    if ctrl is None:
        return
    if action == 'open':
        await ctrl.open_url(str(msg.get('url') or 'about:blank'))
    elif action == 'back':
        await ctrl.back()
    elif action == 'forward':
        await ctrl.forward()
    elif action == 'reload':
        await ctrl.reload()
    elif action == 'newTab':
        await ctrl.new_tab(str(msg.get('url') or 'about:blank'))
        await _enable_file_chooser_on_active(rec, state)
    elif action == 'switchTab':
        await ctrl.switch_tab(str(msg.get('targetId') or ''))
        await _enable_file_chooser_on_active(rec, state)
    elif action == 'closeTab':
        await ctrl.close_tab(msg.get('targetId'))
        await _enable_file_chooser_on_active(rec, state)
    await _emit_tabs(ws, rec, history_state=state if action in ('switchTab', 'newTab', 'closeTab') else None)


async def _handle_command(
    ws: _cdp.AsyncWebSocket,
    daemon: Any,
    rec: Any,
    state: dict[str, Any],
    msg: dict[str, Any],
) -> None:
    mtype = str(msg.get('type') or '')
    if mtype in ('key', 'insertText'):
        # A scroll step must not land after a later key such as End.
        await _pointer_lane(ws, state, 'mouseWheel').finish()
    elif mtype in ('nav', 'snap', 'clear', 'close'):
        # These can end the tab, whose Chromium session then never answers, or show the scrolled page.
        for lane in list(state.get('pointer_lanes', {}).values()):
            await lane.finish()
    if mtype == 'ping':
        await _safe_send(ws, {'type': 'pong'})
        return
    if mtype == 'ack':
        viewer = state.get('viewer')
        if viewer is not None and rec.cdp is not None:
            await rec.cdp.screencast.ack_viewer(viewer.viewer_id, max(1, int(msg.get('count') or 1)))
        return
    if mtype == 'status':
        await _emit_status(ws, rec, streaming=state.get('viewer') is not None)
        await _emit_tabs(ws, rec)
        return
    if mtype == 'stream':
        if msg.get('active'):
            await _start_stream(ws, rec, state, _parse_stream_opts(msg))
        else:
            await _stop_stream(rec, state)
            await _emit_status(ws, rec, streaming=False)
        return
    if mtype == 'downloads':
        await _emit_downloads(ws, rec)
        return
    if mtype == 'fileChooserResult':
        await _handle_file_chooser_result(ws, rec, msg)
        return
    if mtype == 'viewport':
        await _handle_viewport(ws, rec, msg)
        return
    if mtype == 'mouse':
        await _handle_mouse(ws, rec, state, msg)
        return
    if mtype == 'key':
        await _handle_key(rec, msg)
        return
    if mtype == 'insertText':
        if rec.ctrl is not None:
            await rec.ctrl.type_text(str(msg.get('text') or ''))
        return
    if mtype == 'copy':
        req_id = msg.get('id')
        text = ''
        if rec.cdp is not None and rec.cdp.connected:
            _, sid = await rec.cdp.ensure_session()
            res = await rec.cdp.send(
                'Runtime.evaluate',
                {
                    'expression': (
                        '(() => {'
                        ' try {'
                        '   const el = document.activeElement;'
                        '   if (el && (el.tagName === "INPUT" || el.tagName === "TEXTAREA")'
                        '       && typeof el.selectionStart === "number" && typeof el.selectionEnd === "number") {'
                        '     return el.value.slice(el.selectionStart, el.selectionEnd);'
                        '   }'
                        '   const sel = window.getSelection();'
                        '   return sel ? String(sel) : "";'
                        ' } catch (_) { return ""; }'
                        '})()'
                    ),
                    'returnByValue': True,
                },
                session_id=sid,
            )
            val = (res.get('result') or {}).get('value')
            if isinstance(val, str):
                text = val
        await _safe_send(ws, {'type': 'clipboard', 'id': req_id, 'text': text})
        return
    if mtype == 'nav':
        state.pop('picker_target', None)
        await _handle_nav(ws, rec, state, msg)
        return
    if mtype == 'dialog':
        if rec.ctrl is not None:
            await rec.ctrl.dialog(str(msg.get('action') or 'dismiss'), msg.get('text'))
        return
    if mtype == 'nativeSelect':
        if rec.cdp is not None and rec.cdp.connected:
            st, sid = await rec.cdp.ensure_session()
            bid = int(msg.get('backendDOMNodeId') or 0)
            picker = state.get('picker')
            if (not picker or picker[:3] != (sid, msg.get('pressId'), bid)
                    or state.get('picker_target') != st.target_id or msg.get('targetId') != st.target_id):
                return
            val = str(msg.get('value') or '')
            resolved = await rec.cdp.send('DOM.resolveNode', {'backendNodeId': bid}, session_id=sid)
            oid = resolved.get('object', {}).get('objectId')
            if state.pop('picker_target', None) != st.target_id or rec.cdp.active_target_id != st.target_id:
                return
            if not oid:
                raise ValueError('Could not find the original page control')
            result = await rec.cdp.send(
                'Runtime.callFunctionOn',
                {
                    'objectId': oid,
                    'functionDeclaration': _NATIVE_PICK_JS,
                    'arguments': [{'value': val}, {'value': msg.get('index')}, {'value': picker[3]}],
                },
                session_id=sid,
            )
            if 'exceptionDetails' in result:
                raise ValueError(f'Could not set the page control: {result["exceptionDetails"]}')
        return
    if mtype == 'auth':
        if rec.cdp is None or not rec.cdp.connected:
            return
        if msg.get('action') == 'submit':
            state['pending_auth'] = {'username': str(msg.get('username') or ''), 'password': str(msg.get('password') or '')}
            _, sid = await rec.cdp.ensure_session()
            await rec.cdp.send('Fetch.enable', {
                'patterns': [{'urlPattern': '*', 'resourceType': 'Document', 'requestStage': 'Request'}],
                'handleAuthRequests': True,
            }, session_id=sid)
            state['fetch_sid'] = sid
            try:
                await rec.ctrl.reload()
            except Exception:
                state['pending_auth'] = None
                await _disable_fetch_if_active(rec, state)
                raise
        else:
            state['pending_auth'] = None
            await _disable_fetch_if_active(rec, state)
            await _safe_send(ws, {'type': 'authChallenge', 'open': False})
        return
    if mtype == 'snap':
        req_id = msg.get('id')
        if rec.ctrl is None:
            await _safe_send(ws, {'type': 'snap', 'id': req_id, 'error': 'browser not running'})
            return
        png = await rec.ctrl.screenshot(fmt='png')
        st = rec.cdp.targets.get(rec.cdp.active_target_id or '') if rec.cdp else None
        await _safe_send(ws, {
            'type': 'snap',
            'id': req_id,
            'data': base64.b64encode(png).decode('ascii'),
            'url': st.url if st else '',
            'title': st.title if st else '',
        })
        return
    if mtype == 'clear':
        ok, err = await daemon._clear_browsing_data(rec)
        if not ok:
            await _safe_send(ws, {'type': 'error', 'message': err})
            return
        await _safe_send(ws, {'type': 'cleared', 'profileLabel': rec.profile_label()})
        return
    if mtype == 'close':
        await _stop_stream(rec, state)
        _detach_cdp_hooks(state)
        await daemon._close_browser(rec)
        await _safe_send(ws, {'type': 'closed', 'profileLabel': rec.profile_label()})
        await _emit_status(ws, rec, streaming=False)
        return
    if mtype == 'install':
        if (rec.cdp is not None and rec.cdp.connected) or _launch.discover_browser():
            await _emit_status(ws, rec, streaming=state.get('viewer') is not None)
            await _emit_tabs(ws, rec)
            return
        await _safe_send(ws, {
            'type': 'browserMissing',
            'error': 'Automatic browser install is not available here.',
            'hint': _launch.missing_browser_hint(),
        })


async def handle_viewer_ws(
    daemon: Any,
    rec: Any,
    headers: dict[str, str],
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
) -> None:
    """Serve multiplexed binary JPEG + JSON control frames for the /terminal live viewer."""
    ws_key = headers.get('sec-websocket-key', '')
    if not ws_key:
        writer.write(daemon.build_http_response(400, 'Bad Request', b'{"error":"missing Sec-WebSocket-Key"}'))
        await writer.drain()
        return
    rec.daemon_ensure = daemon._ensure_browser
    client_ws = await _cdp.AsyncWebSocket.accept(reader, writer, ws_key)
    state: dict[str, Any] = {
        'viewer': None, 'hooked_cdp': None, 'hook_entries': [], 'intercept_sids': set(),
        'openers': {}, 'pending_auth': None, 'fetch_sid': '', 'tasks': set(),
    }
    loop = asyncio.get_running_loop()

    def _on_daemon_event(event: dict[str, Any]) -> None:
        if client_ws.closed:
            return
        if event.get('type') == 'cdpAttached':
            # Attach synchronously so Page.frameNavigated hooks are live before open_url fires.
            _attach_cdp_hooks(client_ws, rec, state)
            t0 = loop.create_task(_enable_file_chooser_on_active(rec, state))
            t1 = loop.create_task(_emit_status(client_ws, rec, streaming=state.get('viewer') is not None))
            t2 = loop.create_task(_emit_tabs(client_ws, rec))
            for t in (t0, t1, t2):
                state['tasks'].add(t)
                t.add_done_callback(state['tasks'].discard)
            return
        t = loop.create_task(_safe_send(client_ws, event))
        state['tasks'].add(t)
        t.add_done_callback(state['tasks'].discard)

    listeners = getattr(rec, 'viewer_listeners', None)
    if listeners is not None:
        listeners.add(_on_daemon_event)
    daemon.viewers.add(client_ws)
    try:
        await _emit_status(client_ws, rec, streaming=False)
        await _emit_tabs(client_ws, rec)
        if rec.cdp is not None and rec.cdp.connected:
            _attach_cdp_hooks(client_ws, rec, state)
            await _enable_file_chooser_on_active(rec, state)
        while not client_ws.closed:
            op, data = await client_ws.recv()
            if op == _cdp.OP_CLOSE:
                break
            if op == _cdp.OP_TEXT:
                try:
                    msg = json.loads(data.decode('utf-8'))
                except (ValueError, UnicodeDecodeError):
                    continue
                if isinstance(msg, dict):
                    navigating = msg.get('type') == 'nav'
                    target_id = rec.cdp.active_target_id if navigating and rec.cdp else None
                    try:
                        await _handle_command(client_ws, daemon, rec, state, msg)
                    except _COMMAND_ERRORS as exc:
                        # The first navigation can start the browser and create its first tab.
                        if navigating and target_id is None and rec.cdp:
                            target_id = rec.cdp.active_target_id
                        await _safe_send(client_ws, {'type': 'error', 'message': str(exc), 'targetId': target_id})
            elif op == _cdp.OP_BINARY and data:
                viewer = state.get('viewer')
                if viewer is not None and rec.cdp is not None:
                    await rec.cdp.screencast.ack_viewer(viewer.viewer_id, 1)
    except (_cdp.WebSocketClosed, OSError, ConnectionError, asyncio.CancelledError):
        pass
    finally:
        daemon.viewers.discard(client_ws)
        if listeners is not None:
            listeners.discard(_on_daemon_event)
        _detach_cdp_hooks(state)
        if not listeners:
            await _disable_file_chooser_all(rec, state)
        await _disable_fetch_if_active(rec, state)
        for lane in state.get('pointer_lanes', {}).values():
            lane.cancel()
        for t in list(state['tasks']):
            t.cancel()
        await _stop_stream(rec, state)
        await client_ws.close()
