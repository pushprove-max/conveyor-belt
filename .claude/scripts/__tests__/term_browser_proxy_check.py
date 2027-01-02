# SPDX-License-Identifier: Apache-2.0
"""HTTP/1.1 keep-alive proxy check helper for mocked terminal browser tests."""
from __future__ import annotations

import asyncio
import json
from typing import Any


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
