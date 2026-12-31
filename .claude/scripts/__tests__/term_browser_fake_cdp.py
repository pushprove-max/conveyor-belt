# SPDX-License-Identifier: Apache-2.0
"""In-process fake HTTP + RFC 6455 WebSocket CDP server for mocked browser manager tests."""
from __future__ import annotations

import asyncio
import base64
import json
from collections.abc import Callable
from typing import Any
from urllib.parse import urlparse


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
        self.select_value = 'red'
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
            result = {'backendNodeId': self.location_bid}
        elif method == 'Runtime.callFunctionOn':
            oid = params.get('objectId', '')
            fn = params.get('functionDeclaration', '')
            args = params.get('arguments') or []
            if 'this.options' in fn and 'want' not in fn:
                result = {
                    'result': {
                        'value': {
                            'value': self.select_value,
                            'options': [
                                {'value': 'red', 'label': 'Red', 'selected': self.select_value == 'red', 'disabled': False},
                                {'value': 'blue', 'label': 'Blue', 'selected': self.select_value == 'blue', 'disabled': False},
                            ],
                        }
                    }
                }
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
