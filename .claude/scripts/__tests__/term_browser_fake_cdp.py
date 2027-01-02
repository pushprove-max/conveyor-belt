# SPDX-License-Identifier: Apache-2.0
"""In-process fake HTTP + RFC 6455 WebSocket CDP server for mocked browser manager tests."""
from __future__ import annotations

import asyncio
import base64
import io
import json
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
        elif method == 'Page.createIsolatedWorld':
            result = {'executionContextId': 901}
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
            oid = str(params.get('objectId') or '')
            bid = (
                int(oid[4:]) if oid.startswith('OBJ-') and oid[4:].isdigit()
                else (params.get('backendNodeId') or params.get('nodeId') or 101)
            )
            tag, attrs = self.node_tags.get(bid, ('DIV', []))
            result = {'node': {'backendNodeId': bid, 'nodeName': tag, 'attributes': attrs}}
        elif method == 'DOM.getBoxModel':
            q = [0, 0, 1280, 0, 1280, 720, 0, 720]
            result = {'model': {'content': q, 'border': q}}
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
            if 'elementsFromPoint' in fn:
                result = {'result': {'type': 'object', 'objectId': 'ARR-LOC'}}
            elif 'this.options' in fn and 'want' not in fn:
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
        elif method == 'Runtime.getProperties' and params.get('objectId') == 'ARR-LOC':
            result = {'result': [{'name': '0', 'value': {'type': 'object', 'objectId': f'OBJ-{self.location_bid}'}}]}
        elif method == 'Runtime.evaluate':
            expr = params.get('expression', '')
            if expr == 'document':
                result = {'result': {'type': 'object', 'objectId': 'DOC'}}
            else:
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

        shadow_roots: dict[int, list[dict[str, Any]]] = {}
        frame_docs: dict[int, str] = {}
        frame_ids_by_bid: dict[int, str] = {}
        frame_sizes: dict[int, dict[str, float]] = {}
        box_models: dict[int, dict[str, list[float]]] = {}
        pseudo_elements: dict[int, list[dict[str, Any]]] = {}
        from term_browser_viewer_checks import (
            hits_scope,
            map_local_box,
            verify_e7_e8_hit_tests,
        )

        pseudo_styles: dict[tuple[int, str], dict[str, str]] = {}
        pseudo_cdp_styles: dict[int, dict[str, str]] = {}
        pseudo_above: dict[tuple[int, str, int], bool] = {}
        pseudo_above_args: list[tuple[int, str, int, dict[str, str] | None]] = []
        pseudo_calls: list[tuple[int, str]] = []
        css_calls: list[int] = []
        view_state: dict[str, float] = {'zoom': 1.0}
        # Topmost-first painted boxes (bid, left, top, right, bottom) per TreeScope.
        # 'DOC' and shadow scopes use document coords (shifted by fake.page_offset); frame docs use local viewport coords.
        layers: dict[str, list[tuple[int, float, float, float, float]]] = {}
        efp_calls: list[tuple[str, float, float]] = []
        arr_items: dict[str, list[int]] = {}
        bid_scope: dict[int, str] = {}
        arr_seq = 0
        main_world_poisoned = False

        def _rect_quad(l: float, t: float, r: float, b: float) -> list[float]:
            return [l, t, r, t, r, b, l, b]

        def _get_model(bid: int) -> dict[str, list[float]] | None:
            if bid in box_models:
                return box_models[bid]
            order = [bid_scope[bid]] if bid in bid_scope else []
            order += [s for s in layers if s not in order]
            for scope in order:
                for xbid, l, t, r, b in layers.get(scope, []):
                    if xbid == bid:
                        if scope.startswith('FRAME-DOC-'):
                            q = map_local_box(scope, l, t, r, b, frame_docs, box_models, frame_sizes)
                            return {'border': q, 'content': q} if q else None
                        ox, oy = fake.page_offset
                        q = _rect_quad(l - ox, t - oy, r - ox, b - oy)
                        return {'border': q, 'content': q}
            return None

        def _hits_scope(scope: str, cx: float, cy: float) -> list[int]:
            return hits_scope(
                scope, cx, cy, page_offset=fake.page_offset, frame_docs=frame_docs,
                frame_sizes=frame_sizes, layers=layers, box_models=box_models,
                pseudo_elements=pseudo_elements, bid_scope=bid_scope,
                page_zoom=view_state['zoom'],
            )

        async def _hold_wheel_answers(fake_ws: Any, msg: dict) -> None:
            nonlocal arr_seq
            method, params = msg.get('method'), msg.get('params') or {}
            if method == 'Input.dispatchMouseEvent':
                inputs.append(params)
                if params['type'] == 'mousePressed':
                    pressed.set()
                if params['type'] == 'mouseWheel':
                    held.append((fake_ws, msg))
                    return
            result = None
            if method in fake.fail_methods:
                await fake_ws.send_text(json.dumps({'id': msg['id'], 'error': dict(fake.fail_methods[method])}))
                return
            if method == 'Page.getFrameTree':
                children = [{'frame': {'id': fid, 'url': 'about:blank'}} for fid in frame_ids_by_bid.values()]
                result = {'frameTree': {'frame': {'id': 'F1', 'url': 'about:blank'}, 'childFrames': children}}
            elif method == 'Page.createIsolatedWorld':
                fid = params['frameId']
                ctx_id = 901 if fid == 'F1' else 902
                result = {'executionContextId': ctx_id}
            elif method == 'Runtime.evaluate' and params['expression'] == 'document':
                ctx = params.get('contextId')
                if ctx == 901:
                    result = {'result': {'type': 'object', 'objectId': 'DOC'}}
                elif ctx == 902:
                    result = {'result': {'type': 'object', 'objectId': 'FRAME-DOC-300'}}
                else:
                    result = {'result': {'type': 'object', 'objectId': 'POISON-DOC' if main_world_poisoned else 'DOC'}}
            elif method == 'Runtime.evaluate' and 'querySelectorAll' in params['expression']:
                result = {'result': {'type': 'boolean', 'value': script_sees_native}}
            elif method == 'DOM.describeNode' and params.get('objectId') == 'DOC':
                result = {'node': _served(page, params.get('depth', 1), params.get('pierce', False))}
            elif method == 'DOM.describeNode' and str(params.get('objectId', '')).startswith('OBJ-'):
                bid = int(params['objectId'][4:])
                tag, attrs = fake.node_tags.get(bid, ('DIV', []))
                node: dict[str, Any] = {'backendNodeId': bid, 'nodeName': tag, 'attributes': attrs}
                if bid in shadow_roots:
                    node['shadowRoots'] = shadow_roots[bid]
                if bid in frame_ids_by_bid:
                    node['frameId'] = frame_ids_by_bid[bid]
                if bid in pseudo_elements:
                    node['pseudoElements'] = pseudo_elements[bid]
                result = {'node': node}
            elif method == 'DOM.getBoxModel':
                model = _get_model(params['backendNodeId'])
                if model is None:
                    await fake_ws.send_text(json.dumps({
                        'id': msg['id'], 'error': {'code': -32000, 'message': 'Could not compute box model.'},
                    }))
                    return
                result = {'model': model}
            elif method == 'Runtime.callFunctionOn' and params['objectId'] == 'DOC' and 'elementsFromPoint' not in params['functionDeclaration']:
                # dashboard-view.terminal-browser.test.mjs checks the function itself, on these two layouts.
                asked = [arg.get('objectId', arg.get('value')) for arg in params['arguments']]
                result = {'result': {'type': 'boolean', 'value': type(asked[0]) is int and asked[0] == 699 and 'OBJ-108' in asked}}
            elif method == 'Runtime.callFunctionOn' and 'elementsFromPoint' in params['functionDeclaration']:
                scope = params['objectId']
                cx, cy = params['arguments'][0]['value'], params['arguments'][1]['value']
                efp_calls.append((scope, cx, cy))
                arr_seq += 1
                aid = f'ARR-{arr_seq}'
                arr_items[aid] = [108] if scope == 'POISON-DOC' else _hits_scope(scope, cx, cy)
                result = {'result': {'type': 'object', 'objectId': aid}}
            elif method == 'Runtime.getProperties' and str(params.get('objectId', '')).startswith('ARR-'):
                bids = arr_items.get(params['objectId'], [])
                result = {'result': [
                    {'name': str(i), 'value': {'type': 'object', 'objectId': f'OBJ-{bid}'}} for i, bid in enumerate(bids)
                ]}
            elif method == 'Runtime.callFunctionOn' and 'pointerEvents' in params['functionDeclaration']:
                bid = int(params['objectId'][4:])
                pseudo = params['arguments'][0]['value']
                pseudo_calls.append((bid, pseudo))
                # Match Chromium rejecting ::scroll-button without its direction argument.
                if pseudo == '::scroll-button':
                    result = {'result': {'type': 'boolean', 'value': False}}
                else:
                    st = pseudo_styles.get((bid, pseudo), {'pointerEvents': 'auto', 'visibility': 'visible'})
                    result = {'result': {'type': 'boolean', 'value': st['pointerEvents'] != 'none' and st['visibility'] == 'visible'}}
            elif method == 'CSS.enable':
                result = {}
            elif method == 'DOM.pushNodesByBackendIdsToFrontend':
                result = {'nodeIds': [bid + 1000 for bid in params['backendNodeIds']]}
            elif method == 'CSS.getComputedStyleForNode':
                pe_bid = params['nodeId'] - 1000
                css_calls.append(pe_bid)
                st = pseudo_cdp_styles.get(pe_bid, {'pointer-events': 'auto', 'visibility': 'visible'})
                result = {'computedStyle': [{'name': k, 'value': v} for k, v in st.items()]}
            elif method == 'Runtime.callFunctionOn' and 'function pseudoAbove' in params['functionDeclaration']:
                bid = int(params['objectId'][4:])
                pseudo = params['arguments'][0]['value']
                target_bid = int(params['arguments'][1]['objectId'][4:])
                pstyle = params['arguments'][2]['value'] if len(params['arguments']) > 2 else None
                pseudo_above_args.append((bid, pseudo, target_bid, pstyle))
                result = {'result': {'type': 'boolean', 'value': pseudo_above.get((bid, pseudo, target_bid), True)}}
            elif method == 'Runtime.callFunctionOn' and 'clientWidth' in params['functionDeclaration']:
                bid = int(params['objectId'][4:])
                result = {'result': {'value': frame_sizes[bid]}}
            resolved = method == 'DOM.resolveNode' and params['backendNodeId'] not in fake.resolve_node_missing
            returned_obj = (
                method in ('Runtime.evaluate', 'Runtime.callFunctionOn')
                and result
                and 'objectId' in result.get('result', {})
            )
            if resolved or returned_obj:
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
        fake.node_tags[200] = ('DIV', [])
        shadow_roots[200] = [{'shadowRootType': 'closed', 'backendNodeId': 201}]
        layers['DOC'] = [
            (200, 699, 0, 700, 10),
            (200, 819, 490, 820, 500),
            (101, 819, 590, 820, 600),
            (109, 819, 690, 820, 700),
        ]
        layers['OBJ-201'] = [
            (103, 699, 0, 700, 10),
            (108, 819, 490, 820, 500),
        ]
        looked.clear()
        await _scroll()
        # Bug: the pane ends at x=700; the pre-scroll check floors 699.8 to 699 and elementFromPoint gets exact 699.8.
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
        test.assertEqual(efp_calls[-2:], [('DOC', 699.8, 5), ('OBJ-201', 699.8, 5)])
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

        # Scrolled hit test: disabled 109 stays inert; y=105 hits button 101 at doc (819.8,595) not select 103.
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

        # Coordinate click uses exact viewport coords without Page.getLayoutMetrics or DOM.getNodeForLocation.
        cmd_click = await rec.ctrl.click({'x': 699.8, 'y': 5})
        test.assertEqual((cmd_click['backendDOMNodeId'], cmd_click['x'], cmd_click['y'], cmd_click['options']), (108, 699.8, 5, opts_108))
        btn_click = await rec.ctrl.click({'x': 699.8, 'y': 105})
        test.assertEqual((btn_click['nativeInput'], btn_click['x'], btn_click['y']), (False, 699.8, 105))
        test.assertEqual([(p['x'], p['y']) for p in inputs if p['y'] == 105][-3:], [(699.8, 105)] * 3)
        await rec.ctrl.click('#color')
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'move', 'x': 50, 'y': 50}))
        await ws.send_text(json.dumps({'type': 'copy'}))
        await _recv_json(ws, cdp_mod, lambda m: m.get('type') == 'clipboard')
        test.assertEqual(sum(1 for m, _, _ in fake.commands if m in ('Page.getLayoutMetrics', 'DOM.getNodeForLocation')), 0)
        fake.fail_methods['Runtime.evaluate'] = {'code': -32000, 'message': 'eval failed'}
        with test.assertRaisesRegex(cdp_mod.CDPError, 'eval failed'):
            await rec.ctrl.hit_test_native_input(rec.cdp.targets['T1'].session_id, 699.8, 5)
        fake.fail_methods.pop('Runtime.evaluate', None)

        # Bug (E1/E2): integer lookup hit the wrong element at doc y=596.5 (scrollY=491, viewport y=105.5).
        handles_before = list(handles)
        fake.page_offset = (120, 491)
        # E1: select ending at doc y=596.25 misses press at doc y=596.5; HTML fills the viewport.
        fake.node_tags[110] = ('HTML', [])
        layers['DOC'] = [(108, 0, 576.25, 1000, 596.25), (110, 0, 0, 2000, 2000)]
        e1_start, e1_efp = len(inputs), len(efp_calls)
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'down', 'x': 700, 'y': 105.5, 'button': 'left'}))
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'up', 'x': 700, 'y': 105.5, 'button': 'left'}))
        e1_msgs: list[dict] = []
        await ws.send_text(json.dumps({'type': 'copy'}))
        while (msg := json.loads((await asyncio.wait_for(ws.recv(), timeout=5.0))[1])).get('type') != 'clipboard':
            e1_msgs.append(msg)
        test.assertFalse(any(m.get('type') == 'nativeInput' for m in e1_msgs))
        test.assertEqual([(p['type'], p['y']) for p in inputs[e1_start:]], [('mousePressed', 105.5), ('mouseReleased', 105.5)])
        # In-viewport DOC hit returns the document element, so _elements_at_point does not retry.
        test.assertEqual(efp_calls[e1_efp:], [('DOC', 700, 105.5)])
        # Exclusive bottom edge misses; inclusive fractional top edge hits.
        layers['DOC'] = [(108, 0, 576.5, 1000, 596.5)]
        test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])
        layers['DOC'] = [(108, 0, 596.25, 1000, 616.25)]
        hit_in = await rec.ctrl.click({'x': 700, 'y': 105.5})
        test.assertEqual((hit_in['nativeInput'], hit_in['backendDOMNodeId']), (True, 108))
        # E2: button stacked above select through doc y=596.25 leaves select exposed at doc y=596.5.
        layers['DOC'] = [(101, 0, 500, 1000, 596.25), (108, 0, 576, 1000, 597)]
        e2_hit = await rec.ctrl.click({'x': 700, 'y': 105.5})
        test.assertEqual((e2_hit['nativeInput'], e2_hit['backendDOMNodeId']), (True, 108))
        # Non-select native input (date) with a fractional edge outside doc y=596.5 also misses.
        layers['DOC'] = [(104, 0, 576.25, 1000, 596.25)]
        test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])

        # E3: same-origin iframe at viewport y=100 with transform: scale(2) and top-left origin.
        fake.page_offset = (0, 0)
        fake.node_tags[300] = ('IFRAME', [])
        frame_docs[300] = 'FRAME-DOC-300'
        frame_ids_by_bid[300] = 'F300'
        frame_sizes[300] = {'w': 200, 'h': 100}
        box_models[300] = {
            'border': [0, 100, 400, 100, 400, 300, 0, 300],
            'content': [0, 100, 400, 100, 400, 300, 0, 300],
        }
        layers['DOC'] = [(300, 0, 100, 400, 300)]
        layers['FRAME-DOC-300'] = [(108, 0, 30, 200, 50), (104, 0, 60, 200, 80)]
        e3_hit = await rec.ctrl.click({'x': 50, 'y': 180})
        test.assertEqual((e3_hit['nativeInput'], e3_hit['backendDOMNodeId']), (True, 108))
        test.assertEqual(efp_calls[-1], ('FRAME-DOC-300', 25.0, 40.0))
        test.assertFalse((await rec.ctrl.click({'x': 50, 'y': 159.5}))['nativeInput'])
        test.assertEqual(efp_calls[-1], ('FRAME-DOC-300', 25.0, 29.75))
        e3_date = await rec.ctrl.click({'x': 50, 'y': 240})
        test.assertEqual((e3_date['nativeInput'], e3_date['kind'], e3_date['backendDOMNodeId']), (True, 'date', 104))
        # Rotated same-origin iframe: 200x100 rotated 90deg CW around (0, 0).
        rot_quad = [0, 0, 0, 200, -100, 200, -100, 0]
        box_models[300] = {'border': rot_quad, 'content': rot_quad}
        layers['DOC'] = [(300, -100, 0, 0, 200)]
        rot_hit = await rec.ctrl.click({'x': -40, 'y': 50})
        test.assertEqual((rot_hit['nativeInput'], rot_hit['backendDOMNodeId']), (True, 108))
        test.assertEqual(efp_calls[-1], ('FRAME-DOC-300', 50.0, 40.0))

        # E4: select starting at doc y=597 (inside elementsFromPoint's 1px box for press y=596.5) must not open.
        fake.page_offset = (120, 491)
        layers['DOC'] = [(108, 0, 597, 1000, 617), (101, 0, 500, 1000, 620)]
        test.assertFalse((await rec.ctrl.click({'x': 700, 'y': 105.5}))['nativeInput'])
        # E5: press on a 10px iframe border at y=105 must not open a select at child y=0..20 (content y=110..210).
        fake.page_offset = (0, 0)
        box_models[300] = {'border': _rect_quad(0, 100, 220, 220), 'content': _rect_quad(10, 110, 210, 210)}
        layers['DOC'] = [(300, 0, 100, 220, 220), (108, 0, 100, 220, 220)]
        layers['FRAME-DOC-300'] = [(108, 0, 0, 200, 20)]
        test.assertFalse((await rec.ctrl.click({'x': 50, 'y': 105}))['nativeInput'])
        e5_in = await rec.ctrl.click({'x': 50, 'y': 115})
        test.assertEqual((e5_in['nativeInput'], e5_in['backendDOMNodeId']), (True, 108))
        # E6: main-world elementFromPoint/elementsFromPoint override cannot redirect a button press to a decoy select.
        main_world_poisoned = True
        layers['DOC'] = [(101, 0, 50, 1000, 200)]
        e6_start = len(inputs)
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'down', 'x': 700, 'y': 105.5, 'button': 'left'}))
        await ws.send_text(json.dumps({'type': 'mouse', 'event': 'up', 'x': 700, 'y': 105.5, 'button': 'left'}))
        e6_msgs: list[dict] = []
        await ws.send_text(json.dumps({'type': 'copy'}))
        while (msg := json.loads((await asyncio.wait_for(ws.recv(), timeout=5.0))[1])).get('type') != 'clipboard':
            e6_msgs.append(msg)
        test.assertFalse(any(m.get('type') == 'nativeInput' for m in e6_msgs))
        test.assertEqual([(p['type'], p['y']) for p in inputs[e6_start:]], [('mousePressed', 105.5), ('mouseReleased', 105.5)])
        await verify_e7_e8_hit_tests(
            test, rec, fake, layers=layers, box_models=box_models, frame_docs=frame_docs,
            frame_ids_by_bid=frame_ids_by_bid, frame_sizes=frame_sizes,
            pseudo_elements=pseudo_elements, pseudo_styles=pseudo_styles,
            pseudo_cdp_styles=pseudo_cdp_styles, pseudo_above=pseudo_above,
            pseudo_above_args=pseudo_above_args, pseudo_calls=pseudo_calls,
            css_calls=css_calls, efp_calls=efp_calls, view_state=view_state,
        )
        test.assertEqual(handles, handles_before, 'hit test releases every resolved object handle')
    finally:
        await ws.close()
