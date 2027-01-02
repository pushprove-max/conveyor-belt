# SPDX-License-Identifier: Apache-2.0
"""In-process fake HTTP + RFC 6455 WebSocket CDP server for mocked browser manager tests."""
from __future__ import annotations

import asyncio
import base64
import io
import json
import time
from collections.abc import Callable
from typing import Any
from urllib.parse import urlparse


class FakeProc:
    def __init__(self, pid: int, stderr_lines: list[str], rc: int = 0) -> None:
        self.pid = pid
        self._rc = rc
        self.alive = True
        self.terminated = False
        self.stderr = io.StringIO(''.join(line + '\n' for line in stderr_lines))

    def poll(self):
        return None if self.alive else self._rc

    def terminate(self):
        self.terminated = True
        self.alive = False

    def kill(self):
        self.terminated = True
        self.alive = False

    def wait(self, timeout=None):
        return self._rc


class FakeCDPServer:
    """Minimal in-process HTTP + RFC 6455 WebSocket fake CDP server."""

    def __init__(
        self,
        uuid: str = 'uuid-1',
        *,
        ws_cls: Any,
        op_close: int,
        op_binary: int,
        op_text: int,
        ws_closed_exc: type[BaseException],
        read_http: Callable[[asyncio.StreamReader], Any],
        build_http: Callable[..., bytes],
    ) -> None:
        self.uuid = uuid
        self._ws_cls = ws_cls
        self._op_close = op_close
        self._op_binary = op_binary
        self._op_text = op_text
        self._ws_closed_exc = ws_closed_exc
        self._read_http = read_http
        self._build_http = build_http
        self.server: asyncio.AbstractServer | None = None
        self.port = 0
        self.commands: list[tuple[str, dict, str | None]] = []
        self.screencast_acks: list[int] = []
        self.screencast_ack_sids: list[tuple[int, str | None]] = []
        self.screencast_started = 0
        self.screencast_started_sids: list[str | None] = []
        self.screencast_stopped = 0
        self.screencast_stopped_sids: list[str | None] = []
        self.screencast_start_ev = asyncio.Event()
        self.screencast_stop_ev = asyncio.Event()
        self.ack_ev = asyncio.Event()
        self.fail_methods: dict[str, dict] = {}
        self.active_ws: set[Any] = set()
        self.targets: dict[str, dict] = {
            'T1': {'targetId': 'T1', 'type': 'page', 'title': 'Start', 'url': 'about:blank', 'openerId': ''},
        }
        self.history = ['about:blank']
        self.hist_idx = 0
        self.resolve_node_missing: set[int] = set()
        self.node_tags: dict[int, tuple[str, list[str]]] = {
            101: ('BUTTON', []),
            102: ('INPUT', ['type', 'text']),
            103: ('SELECT', ['name', 'color']),
            104: ('INPUT', ['type', 'date', 'value', '2026-12-30']),
            105: ('INPUT', ['type', 'color', 'value', '#ff0000']),
            106: ('INPUT', ['type', 'time', 'value', '09:30']),
            107: ('A', ['href', 'http://example.com']),
        }
        self.location_bid = 103
        self.page_offset: tuple[float, float] = (0, 0)
        self.location_map: dict[tuple[int, int], int] | None = None
        self.select_value = 'red'
        self.select_info: dict[int, dict[str, Any]] = {}
        self.dialog_calls: list[dict] = []
        self.download_behavior: dict | None = None
        self.cleared_ops: list[tuple[str, str | None]] = []
        self.eval_results: dict[str, object] = {}

    @property
    def ws_url(self) -> str:
        return f'ws://127.0.0.1:{self.port}/devtools/browser/{self.uuid}'

    async def start(self) -> None:
        self.server = await asyncio.start_server(self._handle, host='127.0.0.1', port=0)
        self.port = self.server.sockets[0].getsockname()[1]

    async def stop(self) -> None:
        for ws in list(self.active_ws):
            await ws.close()
        self.active_ws.clear()
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()
            self.server = None

    async def wait_acks(self, count: int) -> None:
        while len(self.screencast_acks) < count:
            self.ack_ev.clear()
            if len(self.screencast_acks) >= count:
                return
            await self.ack_ev.wait()

    async def emit(self, method: str, params: dict, session_id: str | None = None) -> None:
        msg: dict = {'method': method, 'params': params}
        if session_id:
            msg['sessionId'] = session_id
        raw = json.dumps(msg)
        for ws in list(self.active_ws):
            if not ws.closed:
                await ws.send_text(raw)

    async def _handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            req = await self._read_http(reader)
            if req is None:
                return
            _method, target, headers, _body = req
            path = urlparse(target).path
            if path == '/json/version':
                data = {
                    'Browser': 'FakeChromium/131.0',
                    'webSocketDebuggerUrl': self.ws_url,
                }
                writer.write(self._build_http(200, 'OK', json.dumps(data).encode('utf-8')))
                await writer.drain()
                return
            if path in ('/json', '/json/list'):
                rows = [
                    {
                        'id': t['targetId'],
                        'type': t['type'],
                        'title': t['title'],
                        'url': t['url'],
                        'webSocketDebuggerUrl': f'ws://127.0.0.1:{self.port}/devtools/page/{t["targetId"]}',
                    }
                    for t in self.targets.values()
                ]
                writer.write(self._build_http(200, 'OK', json.dumps(rows).encode('utf-8')))
                await writer.drain()
                return
            if path.startswith('/devtools/'):
                expected = f'/devtools/browser/{self.uuid}'
                if path.startswith('/devtools/browser/') and path != expected:
                    writer.write(self._build_http(404, 'Not Found', b'{"error":"bad uuid"}'))
                    await writer.drain()
                    return
                ws_key = headers.get('sec-websocket-key', '')
                ws = await self._ws_cls.accept(reader, writer, ws_key)
                self.active_ws.add(ws)
                try:
                    while not ws.closed:
                        op, data = await ws.recv()
                        if op == self._op_close:
                            break
                        if op == self._op_binary:
                            await ws.send_binary(data)
                            continue
                        if op != self._op_text:
                            continue
                        msg = json.loads(data.decode('utf-8'))
                        if msg.get('echo'):
                            await ws.send_text(json.dumps({'echoed': msg['echo'], 'uuid': self.uuid}))
                            continue
                        await self._dispatch(ws, msg)
                except (self._ws_closed_exc, OSError):
                    pass
                finally:
                    self.active_ws.discard(ws)
                    await ws.close()
                return
            writer.write(self._build_http(404, 'Not Found', b'{}'))
            await writer.drain()
        finally:
            try:
                writer.close()
            except OSError:
                pass

    async def _dispatch(self, ws: Any, msg: dict) -> None:
        mid = msg.get('id')
        method = msg.get('method', '')
        params = msg.get('params') or {}
        sid = msg.get('sessionId')
        self.commands.append((method, params, sid))

        result: dict = {}
        error: dict | None = None

        if method == 'Target.getTargets':
            result = {'targetInfos': list(self.targets.values())}
        elif method == 'Target.createTarget':
            tid = f'T{len(self.targets) + 1}'
            self.targets[tid] = {
                'targetId': tid,
                'type': 'page',
                'title': 'New',
                'url': params.get('url', 'about:blank'),
                'openerId': '',
            }
            result = {'targetId': tid}
        elif method == 'Target.attachToTarget':
            tid = params['targetId']
            result = {'sessionId': f'S-{tid}'}
        elif method == 'Target.closeTarget':
            self.targets.pop(params.get('targetId'), None)
            result = {'success': True}
        elif method == 'Page.getFrameTree':
            result = {'frameTree': {'frame': {'id': 'F1', 'url': 'about:blank'}}}
        elif method == 'Page.navigate':
            url = params['url']
            self.targets['T1']['url'] = url
            self.history = self.history[: self.hist_idx + 1]
            self.history.append(url)
            self.hist_idx = len(self.history) - 1
            result = {'frameId': 'F1'}
        elif method == 'Page.getNavigationHistory':
            entries = [{'id': i + 1, 'url': u} for i, u in enumerate(self.history)]
            result = {'currentIndex': self.hist_idx, 'entries': entries}
        elif method == 'Page.navigateToHistoryEntry':
            eid = int(params['entryId'])
            self.hist_idx = max(0, min(len(self.history) - 1, eid - 1))
            self.targets['T1']['url'] = self.history[self.hist_idx]
        elif method == 'Accessibility.getFullAXTree':
            result = {
                'nodes': [
                    {'ignored': True, 'role': {'value': 'button'}, 'backendDOMNodeId': 999},
                    {'role': {'value': 'button'}, 'name': {'value': 'Submit'}, 'backendDOMNodeId': 101},
                    {'role': {'value': 'textbox'}, 'name': {'value': 'Email'}, 'value': {'value': ''}, 'backendDOMNodeId': 102},
                    {'role': {'value': 'combobox'}, 'name': {'value': 'Color'}, 'value': {'value': self.select_value}, 'backendDOMNodeId': 103},
                    {'role': {'value': 'link'}, 'name': {'value': 'Docs'}, 'backendDOMNodeId': 107},
                ]
            }
        elif method == 'DOM.getDocument':
            result = {'root': {'nodeId': 1}}
        elif method == 'DOM.querySelector':
            sel = params.get('selector', '')
            mapping = {'#submit': 101, '#email': 102, '#color': 103, '#date': 104, '#picker': 105, '#time': 106}
            result = {'nodeId': mapping.get(sel, 101 if sel else 0)}
        elif method == 'DOM.describeNode':
            bid = params.get('backendNodeId') or params.get('nodeId') or 101
            tag, attrs = self.node_tags.get(bid, ('DIV', []))
            result = {'node': {'backendNodeId': bid, 'nodeName': tag, 'attributes': attrs}}
        elif method == 'DOM.resolveNode':
            bid = params.get('backendNodeId')
            if bid in self.resolve_node_missing:
                error = {'code': -32000, 'message': 'No node with given id found'}
            else:
                result = {'object': {'objectId': f'OBJ-{bid}'}}
        elif method == 'DOM.getContentQuads':
            result = {'quads': [[10, 20, 110, 20, 110, 60, 10, 60]]}
        elif method == 'DOM.getNodeForLocation':
            if self.location_map is not None:
                bid = self.location_map.get((params['x'], params['y']))
                if bid is None:
                    error = {'code': -32000, 'message': 'No node found at given location'}
                else:
                    result = {'backendNodeId': bid}
            else:
                result = {'backendNodeId': self.location_bid}
        elif method == 'Runtime.callFunctionOn':
            oid = params.get('objectId', '')
            fn = params.get('functionDeclaration', '')
            args = params.get('arguments') or []
            if 'this.options' in fn and 'want' not in fn:
                bid = int(oid[4:]) if oid.startswith('OBJ-') and oid[4:].isdigit() else 103
                default = {'value': self.select_value, 'options': [
                    {'value': 'red', 'label': 'Red', 'selected': self.select_value == 'red', 'disabled': False},
                    {'value': 'blue', 'label': 'Blue', 'selected': self.select_value == 'blue', 'disabled': False},
                ]}
                result = {'result': {'value': self.select_info.get(bid, default)}}
            elif 'want' in fn:
                want = args[0]['value'] if args else ''
                if oid != 'OBJ-103':
                    result = {'result': {'value': {'ok': False, 'error': 'element is not a <select>'}}}
                elif want in ('red', 'Red'):
                    self.select_value = 'red'
                    result = {'result': {'value': {'ok': True, 'value': 'red', 'label': 'Red'}}}
                elif want in ('blue', 'Blue'):
                    self.select_value = 'blue'
                    result = {'result': {'value': {'ok': True, 'value': 'blue', 'label': 'Blue'}}}
                else:
                    result = {'result': {'value': {'ok': False, 'error': f'option not found: {want}'}}}
            elif args:
                result = {'result': {'value': {'value': args[0]['value']}}}
            else:
                result = {'result': {'value': {}}}
        elif method == 'Runtime.evaluate':
            expr = params.get('expression', '')
            val = self.eval_results.get(expr, True if 'querySelector' in expr or 'includes' in expr else 42)
            result = {'result': {'type': type(val).__name__, 'value': val}}
        elif method == 'Page.handleJavaScriptDialog':
            self.dialog_calls.append(dict(params))
        elif method == 'Page.captureScreenshot':
            result = {'data': base64.b64encode(b'\x89PNGFAKE').decode('ascii')}
        elif method == 'Browser.setDownloadBehavior':
            self.download_behavior = dict(params)
        elif method in self.fail_methods:
            error = dict(self.fail_methods[method])
        elif method == 'Page.getLayoutMetrics':
            result = {'cssVisualViewport': {'pageX': self.page_offset[0], 'pageY': self.page_offset[1]}}
        elif method in ('Network.clearBrowserCookies', 'Network.clearBrowserCache', 'Storage.clearDataForOrigin'):
            self.cleared_ops.append((method, sid))
        elif method == 'Page.startScreencast':
            self.screencast_started += 1
            self.screencast_started_sids.append(sid)
            self.screencast_start_ev.set()
        elif method == 'Page.stopScreencast':
            self.screencast_stopped += 1
            self.screencast_stopped_sids.append(sid)
            self.screencast_stop_ev.set()
        elif method == 'Page.screencastFrameAck':
            fsid = int(params['sessionId'])
            self.screencast_acks.append(fsid)
            self.screencast_ack_sids.append((fsid, sid))
            self.ack_ev.set()

        if isinstance(mid, int):
            resp: dict = {'id': mid}
            if error is not None:
                resp['error'] = error
            else:
                resp['result'] = result
            await ws.send_text(json.dumps(resp))


def verify_viewer_cdp_hooks(test, cb_cdp, cb_slots, cb_viewer):
    """Run focused viewer CDP hook, auth, clear, copy, install, and notify checks against fake doubles."""

    class _FakeWs:
        def __init__(self):
            self.closed = False
            self.sent = []

        async def send_text(self, text):
            self.sent.append(json.loads(text))

        async def send_binary(self, _data):
            pass

        async def close(self):
            self.closed = True

    class _FakeCdp:
        def __init__(self):
            self.connected = True
            self.targets = {'t1': cb_cdp.TargetState(target_id='t1', target_type='page', session_id='s1', attached=True, url='http://localhost:3000')}
            self.active_target_id = 't1'
            self._event_hooks = {}
            self.calls = []
            self.fail_clear = False
            self.history_refusals = 0

        def on_event(self, m, cb):
            self._event_hooks.setdefault(m, []).append(cb)

        def off_event(self, m, cb):
            hooks = self._event_hooks.get(m)
            if hooks and cb in hooks:
                hooks.remove(cb)
            if hooks == []:
                self._event_hooks.pop(m, None)

        def page_targets(self):
            return list(self.targets.values())

        async def ensure_session(self, tid=None):
            key = tid or self.active_target_id
            st = self.targets[key]
            return st, st.session_id

        async def send(self, method, params=None, session_id=None, timeout=None):
            self.calls.append((method, params, session_id))
            if self.fail_clear and method == 'Network.clearBrowserCookies':
                raise cb_cdp.CDPError('cookies locked')
            if method == 'Page.getNavigationHistory':
                if self.history_refusals:
                    self.history_refusals -= 1
                    raise cb_cdp.CDPError('Not attached to an active page')
                return {'currentIndex': 1, 'entries': [{'id': 1}, {'id': 2}]}
            if method == 'Runtime.evaluate':
                return {'result': {'value': 'copied text'}}
            return {}

    class _FakeCtrl:
        def __init__(self, c):
            self.c = c

        async def reload(self):
            self.c.calls.append(('Page.reload', None, 's1'))

        async def new_tab(self, url='about:blank'):
            self.c.targets['t2'] = cb_cdp.TargetState(target_id='t2', target_type='page', session_id='s2', attached=True, url=url)
            self.c.active_target_id = 't2'

        async def switch_tab(self, tid):
            self.c.active_target_id = tid

        async def close_tab(self, tid=None):
            target = tid or self.c.active_target_id
            self.c.targets.pop(target, None)
            self.c.active_target_id = next(iter(self.c.targets))

    class _FakeDaemon:
        async def _clear_browsing_data(self, r):
            if r.cdp.fail_clear:
                return False, 'clear failed: Network.clearBrowserCookies: cookies locked'
            return True, ''

    async def _run():
        rec = cb_slots.TerminalRecord(session_id='ct-v1', repo='demo', port=20100)
        rec.cdp = _FakeCdp()
        rec.ctrl = _FakeCtrl(rec.cdp)
        ws = _FakeWs()
        state = {'viewer': None, 'hooked_cdp': None, 'hook_entries': [], 'openers': {}, 'pending_auth': None, 'fetch_sid': '', 'tasks': set()}
        cb_viewer._attach_cdp_hooks(ws, rec, state)
        test.assertIn('Fetch.requestPaused', rec.cdp._event_hooks)

        # E1: Fetch.requestPaused continues the request instead of deadlocking reload().
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {'type': 'auth', 'action': 'submit', 'username': 'u', 'password': 'p'})
        test.assertEqual(state['fetch_sid'], 's1')
        for cb in list(rec.cdp._event_hooks['Fetch.requestPaused']):
            cb('Fetch.requestPaused', {'requestId': 'req-1'}, 't1')
        await asyncio.sleep(0)
        test.assertTrue(any(m == 'Fetch.continueRequest' and p == {'requestId': 'req-1'} for m, p, _ in rec.cdp.calls))
        # Cancel disables Fetch.
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {'type': 'auth', 'action': 'cancel'})
        test.assertTrue(any(m == 'Fetch.disable' for m, _, _ in rec.cdp.calls))

        # E6: clear error is reported instead of cleared.
        rec.cdp.fail_clear = True
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {'type': 'clear'})
        test.assertEqual(ws.sent[-1]['type'], 'error')
        test.assertIn('clear failed', ws.sent[-1]['message'])

        # E9: copy reads selection and emits clipboard message.
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {'type': 'copy', 'id': 7})
        test.assertEqual(ws.sent[-1], {'type': 'clipboard', 'id': 7, 'text': 'copied text'})

        # E5: install on a running browser emits status + tabs, never browserMissing.
        ws.sent.clear()
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {'type': 'install'})
        test.assertEqual([m['type'] for m in ws.sent], ['status', 'tabs'])

        # E2/E3: notify_viewers delivers events synchronously to registered listeners.
        seen = []
        rec.viewer_listeners.add(seen.append)
        cb_viewer.notify_viewers(rec, {'type': 'agentAction', 'action': 'click', 'x': 120, 'y': 240})
        test.assertEqual(seen, [{'type': 'agentAction', 'action': 'click', 'x': 120, 'y': 240}])
        rec.viewer_listeners.discard(seen.append)

        # A page swap must publish the address before history recovers, without a browser error.
        ws.sent.clear()
        state['viewer'] = object()
        page = rec.cdp.targets['t1']
        page.url = 'https://example.com/next'
        page.extra['canForward'] = True
        rec.cdp.history_refusals = 2
        for cb in rec.cdp._event_hooks['Page.frameNavigated']:
            cb('Page.frameNavigated', {'frame': {'url': page.url}}, 't1')
        await asyncio.gather(*state['tasks'])
        test.assertEqual(ws.sent[0]['tabs'][0]['url'], page.url)
        test.assertTrue(ws.sent[0]['tabs'][0]['canForward'])
        await state['history_task']
        test.assertEqual([m['type'] for m in ws.sent], ['tabs', 'tabs'])
        updated = ws.sent[-1]['tabs'][0]
        test.assertTrue(updated['canBack'])
        test.assertFalse(updated['canForward'])
        state['viewer'] = None

        # E16: _detach_cdp_hooks removes every registered CDP hook.
        cb_viewer._detach_cdp_hooks(state)
        test.assertEqual(rec.cdp._event_hooks, {})

        # #4668: fileChooserResult validates absolute paths and forwards to DOM.setFileInputFiles;
        # viewport toggles Emulation device metrics override explicitly.
        rec.cdp.calls.clear()
        ws.sent.clear()
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {
            'type': 'fileChooserResult',
            'backendNodeId': 42,
            'files': ['/tmp/conveyor-term-uploads/ct-v1/logo.png'],
        })
        test.assertEqual(rec.cdp.calls[-1], (
            'DOM.setFileInputFiles',
            {'files': ['/tmp/conveyor-term-uploads/ct-v1/logo.png'], 'backendNodeId': 42},
            's1',
        ))
        test.assertEqual(ws.sent[-1], {'type': 'fileChooser', 'open': False, 'applied': True, 'count': 1})
        with test.assertRaises(ValueError):
            await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {
                'type': 'fileChooserResult',
                'backendNodeId': 42,
                'files': ['relative/path.png'],
            })
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {
            'type': 'viewport', 'mode': 'responsive', 'width': 390, 'height': 844, 'mobile': True,
        })
        test.assertEqual(rec.cdp.calls[-1][0], 'Emulation.setDeviceMetricsOverride')
        test.assertEqual(rec.cdp.calls[-1][1]['width'], 390)
        await cb_viewer._handle_command(ws, _FakeDaemon(), rec, state, {'type': 'viewport', 'mode': 'fit'})
        test.assertEqual(rec.cdp.calls[-1][0], 'Emulation.clearDeviceMetricsOverride')

        # E4 (#4668): newTab, switchTab, and closeTab enable Page.setInterceptFileChooserDialog
        # on the newly active target session so file inputs work in every tab.
        state['viewer'] = object()
        state['intercept_sids'] = {'s1'}
        rec.cdp.calls.clear()
        await cb_viewer._handle_nav(ws, rec, state, {'type': 'nav', 'action': 'newTab', 'url': 'http://localhost:3000/new'})
        test.assertIn(('Page.setInterceptFileChooserDialog', {'enabled': True}, 's2'), rec.cdp.calls)
        rec.cdp.targets['t3'] = cb_cdp.TargetState(target_id='t3', target_type='page', session_id='s3', attached=True, url='http://localhost:3000/three')
        rec.cdp.calls.clear()
        await cb_viewer._handle_nav(ws, rec, state, {'type': 'nav', 'action': 'switchTab', 'targetId': 't3'})
        test.assertIn(('Page.setInterceptFileChooserDialog', {'enabled': True}, 's3'), rec.cdp.calls)
        rec.cdp.targets = {
            't2': cb_cdp.TargetState(target_id='t2', target_type='page', session_id='s2', attached=True, url='http://localhost:3000/two'),
            't4': cb_cdp.TargetState(target_id='t4', target_type='page', session_id='s4', attached=True, url='http://localhost:3000/four'),
        }
        rec.cdp.active_target_id = 't2'
        rec.cdp.calls.clear()
        await cb_viewer._handle_nav(ws, rec, state, {'type': 'nav', 'action': 'closeTab', 'targetId': 't2'})
        test.assertIn(('Page.setInterceptFileChooserDialog', {'enabled': True}, 's4'), rec.cdp.calls)

    asyncio.run(_run())


async def _recv_json(ws: Any, cdp_mod: Any, wanted: Callable[[dict], bool]) -> dict:
    """Return the next JSON message that `wanted` accepts; pass over the others and the frames."""
    while True:
        op, data = await asyncio.wait_for(ws.recv(), timeout=5.0)
        if op == cdp_mod.OP_TEXT and wanted(msg := json.loads(data)):
            return msg


async def _open_viewer(cdp_mod: Any, port: int) -> Any:
    """Connect a real viewer socket and return it once the page streams."""
    ws = await cdp_mod.AsyncWebSocket.connect(
        f'ws://127.0.0.1:{port}/cb/v1/viewer',
        extra_headers={'X-Conveyor-Browser': '1'},
    )
    await ws.send_text(json.dumps({'type': 'stream', 'active': True}))
    await _recv_json(ws, cdp_mod, lambda m: bool(m.get('streaming')))
    return ws


async def verify_viewer_input_order(test: Any, cdp_mod: Any, port: int, fakes: list[FakeCDPServer]) -> None:
    """Drive a real viewer socket while the fake answers each move and wheel step after 60 ms (#4820)."""
    ws = await _open_viewer(cdp_mod, port)

    async def _mouse(event: str, x: int, **extra: Any) -> None:
        await ws.send_text(json.dumps({'type': 'mouse', 'event': event, 'x': x, 'y': 5, **extra}))

    async def _key(key: str) -> None:
        await ws.send_text(json.dumps({'type': 'key', 'event': 'down', 'key': key, 'text': key}))

    inputs: list[dict] = []
    pressed, finished = asyncio.Event(), asyncio.Event()
    answers: set[asyncio.Task[None]] = set()
    in_progress = {'mouseMoved': 0, 'mouseWheel': 0}
    most = dict(in_progress)

    try:
        fake = fakes[0]
        fake.location_bid = 101  # A plain button: a press on the default <select> opens the native picker.
        answer = fake._dispatch

        async def _answer_late(fake_ws: Any, msg: dict, kind: str) -> None:
            await asyncio.sleep(0.06)  # Chromium's measured answer time, not a poll.
            in_progress[kind] -= 1
            await answer(fake_ws, msg)

        async def _slow_dispatch(fake_ws: Any, msg: dict) -> None:
            params = msg.get('params') or {}
            if str(msg.get('method')).startswith('Input.'):
                inputs.append(params)
                kind = params['type']
                if kind == 'mousePressed':
                    pressed.set()
                if params.get('key') == 'z':
                    finished.set()
                if kind in in_progress:
                    # Answer in a task, so that a second move sent before this answer is seen as it arrives.
                    in_progress[kind] += 1
                    most[kind] = max(most[kind], in_progress[kind])
                    task = asyncio.create_task(_answer_late(fake_ws, msg, kind))
                    answers.add(task)
                    task.add_done_callback(answers.discard)
                    return
            await answer(fake_ws, msg)

        fake._dispatch = _slow_dispatch
        for x in range(120):
            await _mouse('move', x)
        sent_at = time.monotonic()
        await _mouse('down', 500, button='left')
        await asyncio.wait_for(pressed.wait(), timeout=9.0)
        test.assertLess(time.monotonic() - sent_at, 0.5)

        await _mouse('up', 500, button='left')
        for key in 'abc':
            await _key(key)
        await _mouse('down', 600, button='left')
        for x in range(601, 611):
            await _mouse('move', x, buttons=1)
        await _mouse('up', 611, button='left')
        for _ in range(50):
            await _mouse('wheel', 620, deltaY=10)
        for _ in range(3):
            await _mouse('wheel', 20, deltaY=10)  # Another scroll area.
        await _key('y')
        for i in range(40):
            await _mouse('wheel', 620, deltaY=1, modifiers=(i % 2) * 2)  # No two in a row can be added.
        await _key('z')
        await asyncio.wait_for(finished.wait(), timeout=9.0)
        if answers:
            await asyncio.wait(answers)
    finally:
        await ws.close()

    # A press or a release never starts a second move before the answer.
    test.assertEqual(most['mouseMoved'], 1)
    kinds = [p['type'] for p in inputs]
    click = kinds.index('mousePressed')
    test.assertEqual(set(kinds[:click]), {'mouseMoved'})
    # The click lands at its own position with no older move after it, then the keys in order.
    test.assertEqual(
        [(p['type'], p.get('x', p.get('key'))) for p in inputs[click:click + 6]],
        [('mousePressed', 500), ('mouseReleased', 500), ('keyDown', 'a'), ('keyDown', 'b'),
         ('keyDown', 'c'), ('mousePressed', 600)],
    )
    release = kinds.index('mouseReleased', click + 2)
    held = inputs[click + 6:release]
    test.assertEqual({(p['type'], p.get('button'), p.get('buttons')) for p in held}, {('mouseMoved', 'left', 1)})
    test.assertEqual((held[-1]['x'], inputs[release]['x']), (610, 611))
    # Waiting wheel steps are added together: each area gets its whole distance in few steps, before the later key.
    later = next(i for i, p in enumerate(inputs) if p.get('key') == 'y')
    wheel = inputs[release + 1:later]
    test.assertEqual({p['type'] for p in wheel}, {'mouseWheel'})
    test.assertEqual([sum(p['deltaY'] for p in wheel if p['x'] == x) for x in (620, 20)], [500, 30])
    test.assertLess(len(wheel), 10)
    # Bug: a key dropped all but the newest 3 waiting steps that cannot be added, so scroll distance was lost.
    backlog = inputs[later + 1:-1]
    test.assertEqual([(p['deltaY'], p['modifiers']) for p in backlog], [(1, 0), (1, 2)] * 20)


async def verify_viewer_click_in_scroll(
    test: Any, cdp_mod: Any, port: int, fakes: list[FakeCDPServer], rec: Any,
) -> None:
    """Scroll while the pointer moves, then click, while the fake holds back its answer to each wheel step."""
    ws = await _open_viewer(cdp_mod, port)
    inputs: list[dict] = []
    held: list[tuple[Any, dict]] = []
    handles: list[str] = []  # The object group of each handle that the page still keeps.
    pressed, looked = asyncio.Event(), asyncio.Event()

    def _el(name: str, *children: dict, bid: int = 0, **extra: Any) -> dict:
        return {'nodeName': name, 'backendNodeId': bid, 'children': list(children), **extra}

    def _served(node: dict, depth: int, pierce: bool) -> dict:
        """Cut the tree as Chromium does: to `depth` (-1 is all), and with empty shadow roots unless `pierce`."""
        out = {**node, 'children': [_served(c, depth - 1, pierce) for c in node['children']] if depth else []}
        if 'shadowRoots' in node:
            out['shadowRoots'] = [_served(r, depth if pierce else 0, pierce) for r in node['shadowRoots']]
        return out

    # A fixed <select> in the header, over a page of plain content.
    page = _el('#document', _el('HEADER', _el('SELECT', bid=103)), _el('MAIN', _el('BUTTON', bid=101)))
    script_sees_native = True
    steps = [(600 + i, 10 + i) for i in range(8)]

    async def _scroll() -> None:
        for x, delta in steps:
            await ws.send_text(json.dumps({'type': 'mouse', 'event': 'move', 'x': x, 'y': 5}))
            await ws.send_text(json.dumps({'type': 'mouse', 'event': 'wheel', 'x': x, 'y': 5, 'deltaY': delta}))

    try:
        fake = fakes[0]
        fake.location_bid = 101  # A plain button, not the default <select>.
        answer = fake._dispatch

        async def _hold_wheel_answers(fake_ws: Any, msg: dict) -> None:
            method, params = msg.get('method'), msg.get('params') or {}
            if method == 'Input.dispatchMouseEvent':
                inputs.append(params)
                if params['type'] == 'mousePressed':
                    pressed.set()
                if params['type'] == 'mouseWheel':
                    held.append((fake_ws, msg))
                    return
            result = None
            if method == 'Runtime.evaluate' and params['expression'] == 'document':
                result = {'result': {'type': 'object', 'objectId': 'DOC'}}
            elif method == 'Runtime.evaluate' and 'querySelectorAll' in params['expression']:
                result = {'result': {'type': 'boolean', 'value': script_sees_native}}
            elif method == 'DOM.describeNode' and params.get('objectId') == 'DOC':
                result = {'node': _served(page, params.get('depth', 1), params.get('pierce', False))}
            elif method == 'Runtime.callFunctionOn' and params['objectId'] == 'DOC':
                # dashboard-view.terminal-browser.test.mjs checks the function itself, on these two layouts.
                asked = [arg.get('objectId', arg.get('value')) for arg in params['arguments']]
                result = {'result': {'type': 'boolean', 'value': asked[0] >= 700 and 'OBJ-108' in asked}}
            resolved = method == 'DOM.resolveNode' and params['backendNodeId'] not in fake.resolve_node_missing
            if resolved or (method == 'Runtime.evaluate' and result and 'objectId' in result['result']):
                handles.append(params.get('objectGroup', 'never released'))
            elif method == 'Runtime.releaseObjectGroup':
                handles[:] = [group for group in handles if group != params['objectGroup']]
            if result is None:
                await answer(fake_ws, msg)
            else:
                await fake_ws.send_text(json.dumps({'id': msg['id'], 'result': result}))
            if method in ('Runtime.callFunctionOn', 'DOM.getNodeForLocation'):
                looked.set()

        fake._dispatch = _hold_wheel_answers
        await _scroll()
        # The copy's answer comes after Chromium read all that was written before it.
        await ws.send_text(json.dumps({'type': 'copy'}))
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'clipboard')
        test.assertEqual([p['type'] for p in inputs].count('mouseWheel'), 1, 'a scroll alone sends one step at a time')

        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'down', 'x': 700, 'y': 5, 'button': 'left'}))
        # Bug: the click waited for Chromium's answer to the wheel steps, which are all held back here, because of
        # the header's <select>, which no scroll can bring under the pointer.
        await asyncio.wait_for(pressed.wait(), timeout=5.0)
        # Bug: the click dropped the oldest waiting steps. Each one arrives at its own place, before the press.
        before = inputs[:next(i for i, p in enumerate(inputs) if p['type'] == 'mousePressed')]
        test.assertEqual([(p['x'], p['deltaY']) for p in before if p['type'] == 'mouseWheel'], steps)
        # Bug: each click in a scroll left a handle in Chromium for the document and for every select.
        test.assertEqual(handles, [])

        # Bug: when the header's select was gone before the check could look at it, the click waited with no error.
        fake.resolve_node_missing.add(103)
        pressed.clear()
        await _scroll()
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'down', 'x': 700, 'y': 5, 'button': 'left'}))
        error = await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'error')
        test.assertIn('No node with given id found', error['message'])
        test.assertEqual(handles, [], 'a failed check releases its handles too')
        for late in held:
            await answer(*late)
        held.clear()
        await asyncio.wait_for(pressed.wait(), timeout=5.0)  # The reported click is not lost.
        fake.resolve_node_missing.clear()

        # Bug: with two selects in a closed shadow root on a plain <div>, which page script cannot see, the hit test
        # ran before the queued scroll, so the click opened the picker of the select that the scroll moved away.
        # That first select is there until the wheel steps are answered.
        pane = _el('DIV', _el('SELECT', bid=103), _el('SELECT', bid=108))
        page = _el('#document', _el('DIV', shadowRoots=[_el('#document-fragment', pane, shadowRootType='closed')]))
        script_sees_native = False
        opts_108 = [
            {'value': 'small', 'label': 'Small', 'selected': True, 'disabled': False},
            {'value': 'large', 'label': 'Large', 'selected': False, 'disabled': False},
        ]
        fake.node_tags[108] = ('SELECT', ['name', 'size'])
        fake.select_info[108] = {'value': 'small', 'disabled': False, 'options': opts_108}
        fake.location_map = {(700, 5): 103, (700, 105): 103, (820, 495): 108, (820, 595): 101, (820, 695): 109}
        looked.clear()
        await _scroll()
        # Bug: the pane starts at x=700. The hit test rounds 699.8 to 700, but the check before it did not.
        press = {'type': 'mouse', 'event': 'down', 'x': 699.8, 'y': 5, 'button': 'left', 'pressId': 7}
        await ws.send_text(json.dumps(press))
        await ws.send_text(json.dumps({**press, 'event': 'up'}))
        await asyncio.wait_for(looked.wait(), timeout=5.0)
        for _ in range(2):  # Two round trips: a hit test that does not wait for the scroll is answered by then.
            await rec.cdp.send('Target.getTargets')
        fake.page_offset = (120, 490)  # Horizontal and vertical scroll bring 108 to viewport (699.8, 5).
        for late in held:
            await answer(*late)
        picker = await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'nativeInput')
        test.assertEqual((picker['backendDOMNodeId'], picker['pressId'], picker['x'], picker['y']), (108, 7, 699.8, 5))
        test.assertEqual(picker['options'], opts_108)
        # The intercepted press must not leak a release or let an old pick change another tab.
        pick = {'type': 'nativeSelect', 'backendDOMNodeId': 108, 'targetId': picker['targetId'],
                'pressId': 7, 'value': 'large', 'index': 1}
        for change in [{'targetId': 'another'}, {'backendDOMNodeId': 103}, {'pressId': 6}, {}, {}]:
            await ws.send_text(json.dumps({**pick, **change}))
        await ws.send_text(json.dumps({'type': 'copy'}))
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'clipboard')
        test.assertFalse(any(p['type'] == 'mouseReleased' and p['x'] == 699.8 for p in inputs))
        picks = [(p['objectId'], [a['value'] for a in p['arguments']]) for method, p, _ in fake.commands
                 if method == 'Runtime.callFunctionOn' and 'function nativePick' in p['functionDeclaration']]
        test.assertEqual(picks, [('OBJ-108', ['large', 1, 'select'])])

        # Scrolled hit test: disabled 109 stays inert; y=105 hits button 101 at doc (820,595) not select 103 at (700,105).
        fake.node_tags[109] = ('SELECT', ['disabled', ''])
        fake.select_info[109] = {'value': 'small', 'disabled': True, 'options': opts_108}
        for y_vp in (205, 105):
            await ws.send_text(json.dumps({'type': 'mouse', 'event': 'down', 'x': 699.8, 'y': y_vp, 'button': 'left'}))
            await ws.send_text(json.dumps({'type': 'mouse', 'event': 'up', 'x': 699.8, 'y': y_vp, 'button': 'left'}))
        seen_msgs: list[dict] = []
        await ws.send_text(json.dumps({'type': 'copy'}))
        while (msg := json.loads((await asyncio.wait_for(ws.recv(), timeout=5.0))[1])).get('type') != 'clipboard':
            seen_msgs.append(msg)
        test.assertFalse(any(m.get('type') == 'nativeInput' for m in seen_msgs))
        test.assertFalse(any(p['type'] == 'mouseReleased' and p['y'] == 205 for p in inputs))
        test.assertEqual([(p['x'], p['y']) for p in inputs if p['y'] == 105], [(699.8, 105), (699.8, 105)])

        # Coordinate click uses page offset yet returns/dispatches viewport coords; selector click and hover skip metrics.
        cmd_click = await rec.ctrl.click({'x': 699.8, 'y': 5})
        test.assertEqual((cmd_click['backendDOMNodeId'], cmd_click['x'], cmd_click['y'], cmd_click['options']), (108, 699.8, 5, opts_108))
        btn_click = await rec.ctrl.click({'x': 699.8, 'y': 105})
        test.assertEqual((btn_click['nativeInput'], btn_click['x'], btn_click['y']), (False, 699.8, 105))
        test.assertEqual([(p['x'], p['y']) for p in inputs if p['y'] == 105][-3:], [(699.8, 105)] * 3)
        metrics_n = sum(1 for m, _, _ in fake.commands if m == 'Page.getLayoutMetrics')
        await rec.ctrl.click('#color')
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'move', 'x': 50, 'y': 50}))
        await ws.send_text(json.dumps({'type': 'copy'}))
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'clipboard')
        test.assertEqual(sum(1 for m, _, _ in fake.commands if m == 'Page.getLayoutMetrics'), metrics_n)
        fake.fail_methods['Page.getLayoutMetrics'] = {'code': -32000, 'message': 'metrics failed'}
        with test.assertRaisesRegex(cdp_mod.CDPError, 'metrics failed'):
            await rec.ctrl.hit_test_native_input(rec.cdp.targets['T1'].session_id, 699.8, 5)
        fake.fail_methods.pop('Page.getLayoutMetrics', None)
        # Bug: rounding after adding an odd scroll offset flipped round(104.5)=104 to round(595.5)=596.
        fake.page_offset = (120, 491)
        fake.location_map = {(820, 595): 101, (820, 596): 108}
        half_click = await rec.ctrl.click({'x': 699.8, 'y': 104.5})
        test.assertEqual((half_click['nativeInput'], half_click['x'], half_click['y']), (False, 699.8, 104.5))
    finally:
        await ws.close()


async def verify_viewer_stale_tab_move(
    test: Any, cdp_mod: Any, port: int, fakes: list[FakeCDPServer], rec: Any,
) -> None:
    """Send moves that name the tab of the picture on display while another tab is active in the service."""
    ws = await _open_viewer(cdp_mod, port)

    async def _send(**msg: Any) -> None:
        await ws.send_text(json.dumps(msg))

    async def _all_handled() -> None:
        await _send(type='copy')  # Its answer comes after Chromium read all that was written before it.
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'clipboard')

    async def _tabs_with_active(target_id: str) -> None:
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'tabs' and m.get('activeTargetId') == target_id)

    def _moves() -> list[tuple[float, str | None]]:
        return [(p['x'], sid) for method, p, sid in fakes[0].commands if method == 'Input.dispatchMouseEvent']

    try:
        await _send(type='nav', action='newTab', url='about:blank')
        await _tabs_with_active('T2')
        await _send(type='nav', action='switchTab', targetId='T1')
        await _send(type='mouse', event='move', x=9, y=5, targetId='T2')  # The page still shows T2.
        await _send(type='mouse', event='move', x=10, y=5, targetId='T1')
        await _all_handled()
        # Bug: the move at 9, over the picture of T2, was sent to T1.
        test.assertEqual(_moves(), [(10, 'S-T1')])

        # Bug: after an agent changed to the same tab a second time, each later move was dropped. The first
        # picture of that tab names it, and a move over that picture gets through.
        await rec.ctrl.switch_tab('T2')
        await _send(type='mouse', event='move', x=11, y=5, targetId='T1')
        await _send(type='nav', action='switchTab', targetId='T1')
        await _all_handled()
        await rec.ctrl.switch_tab('T2')
        jpeg = base64.b64encode(b'\xff\xd8\xff\xe0T2').decode('ascii')
        await fakes[0].emit('Page.screencastFrame', {'sessionId': 7, 'data': jpeg}, 'S-T2')
        op, frame = await asyncio.wait_for(ws.recv(), timeout=5.0)
        if op == cdp_mod.OP_TEXT:  # The switch's history update can arrive after the clipboard reply.
            test.assertEqual(json.loads(frame)['type'], 'tabs')
            op, frame = await asyncio.wait_for(ws.recv(), timeout=5.0)
        test.assertEqual(op, cdp_mod.OP_BINARY)
        shown = json.loads(frame[4:4 + int.from_bytes(frame[:4], 'big')])['targetId']
        await _send(type='mouse', event='move', x=12, y=5, targetId=shown)
        await _all_handled()
        test.assertEqual(_moves(), [(10, 'S-T1'), (12, 'S-T2')])
    finally:
        await ws.close()


def verify_http11_keepalive_proxy(test: Any, browserd_mod: Any, cli_mod: Any) -> None:
    # Bug (#4699): _proxy_json_http sent HTTP/1.0 and read until EOF; Chrome 159 drops HTTP/1.0 with
    # 0 bytes and keeps HTTP/1.1 connections open after Content-Length, returning 502.
    import tempfile
    from pathlib import Path

    async def _run() -> None:
        release = asyncio.Event()
        seen_protos: list[str] = []
        mode = {'kind': 'keepalive'}

        async def _fake_chrome(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
            try:
                head = await reader.readuntil(b'\r\n\r\n')
                req_line = head.decode('latin-1').split('\r\n', 1)[0]
                proto = req_line.split(' ', 2)[2]
                seen_protos.append(proto)
                if proto == 'HTTP/1.0':
                    writer.close()
                    await writer.wait_closed()
                    return
                if mode['kind'] == 'bad-cl':
                    writer.write(b'HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\nhello')
                    await writer.drain()
                    await release.wait()
                    return
                if mode['kind'] == 'chunked':
                    writer.write(b'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n')
                    await writer.drain()
                    await release.wait()
                    return
                port = writer.get_extra_info('sockname')[1]
                body = json.dumps({
                    'Browser': 'Chrome/159.0',
                    'webSocketDebuggerUrl': f'ws://127.0.0.1:{port}/devtools/browser/uuid-159',
                }).encode('utf-8')
                raw = (
                    f'HTTP/1.1 200 OK\r\n'
                    f'Content-Type: application/json; charset=utf-8\r\n'
                    f'Content-Length: {len(body)}\r\n\r\n'
                ).encode('latin-1') + body
                writer.write(raw)
                await writer.drain()
                # Keep the HTTP/1.1 connection open after the body, like Chrome 159.
                await release.wait()
            except (asyncio.IncompleteReadError, ConnectionError, OSError):
                pass
            finally:
                try:
                    writer.close()
                except OSError:
                    pass

        upstream = await asyncio.start_server(_fake_chrome, host='127.0.0.1', port=0)
        up_port = upstream.sockets[0].getsockname()[1]

        with tempfile.TemporaryDirectory(prefix='cb159-', dir='/tmp') as td:
            daemon = browserd_mod.BrowserDaemon(runtime_dir=Path(td) / 'rt', profiles_dir=Path(td) / 'prof')
            rec = browserd_mod.TerminalRecord(session_id='ct-159', repo='demo', port=0, browser_port=up_port)
            rec.cdp = type('_LiveCdp', (), {'connected': True})()
            proxy = await asyncio.start_server(
                lambda r, w: daemon._handle_term_conn(rec, r, w), host='127.0.0.1', port=0,
            )
            rec.port = proxy.sockets[0].getsockname()[1]
            url = f'http://127.0.0.1:{rec.port}'
            try:
                loop = asyncio.get_running_loop()
                code, data = await loop.run_in_executor(None, lambda: cli_mod._http_call(url, 'GET', '/json/version', timeout=3.0))
                test.assertEqual(code, 200)
                test.assertEqual(data['Browser'], 'Chrome/159.0')
                test.assertEqual(data['webSocketDebuggerUrl'], f'ws://127.0.0.1:{rec.port}/devtools/browser/uuid-159')
                test.assertEqual(seen_protos, ['HTTP/1.1'])

                mode['kind'] = 'bad-cl'
                code_bad, data_bad = await loop.run_in_executor(None, lambda: cli_mod._http_call(url, 'GET', '/json/version', timeout=3.0))
                test.assertEqual(code_bad, 502)
                test.assertEqual(data_bad, {'error': 'invalid upstream HTTP'})

                mode['kind'] = 'chunked'
                code_ch, data_ch = await loop.run_in_executor(None, lambda: cli_mod._http_call(url, 'GET', '/json/version', timeout=3.0))
                test.assertEqual(code_ch, 502)
                test.assertEqual(data_ch, {'error': 'invalid upstream HTTP'})
            finally:
                release.set()
                proxy.close()
                await proxy.wait_closed()
                upstream.close()
                await upstream.wait_closed()

    asyncio.run(_run())
