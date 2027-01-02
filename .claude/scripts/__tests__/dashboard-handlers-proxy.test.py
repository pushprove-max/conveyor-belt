# SPDX-License-Identifier: Apache-2.0
"""Proxy loopback trust stripping, keep-alive peer reset, and Tailscale Funnel refusal through dashboard_server.py's
handler in this process (dashboard_handlers.py)."""
import json
import unittest

import dashboard_handlers as dh
from dashboard_handlers import OUT, ds


class ProxyLoopbackAndFunnel(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.edit_store(lambda st: st.update(noLoginHere=True))

    def test_proxied_helpers_strip_only_loopback_trust(self):
        # Bug (#4634): proxy/Tailscale headers failing to strip loopback trust, granting loopback trust to a
        # non-loopback peer, or misclassifying empty/whitespace Tailscale-Funnel-Request values.
        for peer, hdrs, want in (
            ('127.0.0.1', {'Host': f'localhost:{dh.PORT}'}, '127.0.0.1'),
            ('::1', {'Host': f'localhost:{dh.PORT}'}, '::1'),
            ('127.0.0.1', {'X-Forwarded-Host': 'board.example.ts.net'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-Host': ''}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-Proto': 'https'}, '0.0.0.0'),
            ('127.0.0.1', {'Tailscale-User-Login': 'alice@example.com'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '100.64.0.1'}, '100.64.0.1'),
            ('127.0.0.1', {'X-Forwarded-For': '127.0.0.1, 100.64.0.2'}, '100.64.0.2'),
            ('127.0.0.1', {'X-Forwarded-For': '127.0.0.1'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '::1'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '::ffff:127.0.0.1'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': 'not-an-ip'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '100.64.0.1:99999'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '100.64.0.1:\u00b2'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '100.64.0.1:' + '1' * 4301}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '100.64.0.1:\u00b2, 100.64.0.4'}, '100.64.0.4'),
            ('127.0.0.1', {'X-Forwarded-For': '[2001:db8::1]:\u00b2'}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': '[2001:db8::1]:' + '1' * 4301}, '0.0.0.0'),
            ('127.0.0.1', {'X-Forwarded-For': 'fe80::1%eth0'}, '0.0.0.0'),
            ('::ffff:127.0.0.1', {'X-Forwarded-For': '100.64.0.9'}, '100.64.0.9'),
            ('127.0.0.1', {'Forwarded': 'by=127.0.0.1;for=100.64.0.3;proto=https'}, '100.64.0.3'),
            ('127.0.0.1', {'Forwarded': 'for="[2001:db8::1]:4711"'}, '2001:db8::1'),
            ('127.0.0.1', {'Forwarded': 'for="[2001:db8::1]:\u00b2"'}, '0.0.0.0'),
            ('127.0.0.1', {'Forwarded': 'for=127.0.0.1'}, '0.0.0.0'),
            ('192.0.2.10', {'X-Forwarded-For': '127.0.0.1'}, '192.0.2.10'),
        ):
            self.assertEqual(ds.proxied_peer_ip(peer, hdrs), want, f'{peer} {hdrs!r}')
        self.assertTrue(ds.is_funnel_request({'Tailscale-Funnel-Request': '?1'}))
        self.assertTrue(ds.is_funnel_request({'tailscale-funnel-request': '1'}))
        self.assertFalse(ds.is_funnel_request({'Tailscale-Funnel-Request': ''}))
        self.assertFalse(ds.is_funnel_request({'Tailscale-Funnel-Request': '   '}))
        self.assertFalse(ds.is_funnel_request({'Tailscale-User-Login': 'alice@example.com'}))

    def test_proxied_me_refused_and_direct_loopback_allowed(self):
        # Bug (#4634): a reverse proxy (e.g. tailscale serve) connecting from loopback with spoofed Host: localhost:<port>
        # impersonates LOCAL admin on GET /me instead of getting 401; non-loopback peers must also never gain LOCAL via
        # X-Forwarded-For: 127.0.0.1.
        local_host = f'localhost:{dh.PORT}'
        direct = dh.call('GET', '/me', headers=[('Host', local_host)], client='127.0.0.1')
        self.assertEqual((direct.status, direct.json()['user']), (200, ds.LOCAL))
        for client, extra in (
            ('127.0.0.1', [('X-Forwarded-Host', 'board.example.ts.net')]),
            ('127.0.0.1', [('X-Forwarded-For', '100.64.0.1')]),
            ('127.0.0.1', [('X-Forwarded-For', '127.0.0.1')]),
            ('127.0.0.1', [('X-Forwarded-For', '::ffff:127.0.0.1')]),
            ('127.0.0.1', [('X-Forwarded-Proto', 'https')]),
            ('127.0.0.1', [('Forwarded', 'for=100.64.0.5;proto=https')]),
            ('127.0.0.1', [('Tailscale-User-Login', 'alice@example.com')]),
            ('127.0.0.1', [('Tailscale-Funnel-Request', '')]),
            ('::1', [('X-Forwarded-Host', 'board.example.ts.net')]),
            ('::ffff:127.0.0.1', [('X-Forwarded-For', '100.64.0.1')]),
            ('192.0.2.10', [('X-Forwarded-For', '127.0.0.1')]),
        ):
            r = dh.call('GET', '/me', headers=[('Host', local_host), *extra], client=client)
            self.assertEqual(r.status, 401, f'client={client} headers={extra!r}: {r!r}')
            self.assertNotIn(ds.LOCAL, r.text)

    def test_keepalive_resets_client_address_per_request(self):
        # Bug (#4634): mutating self.client_address without saving self._raw_peer lets a proxied request poison
        # subsequent keep-alive requests (or keep a spoofed peer IP) on the same connection.
        import http.client
        import io

        local_host = f'localhost:{dh.PORT}'
        raw = (
            f'GET /me HTTP/1.1\r\nHost: {local_host}\r\nX-Forwarded-For: 100.64.0.1\r\n\r\n'
            f'GET /me HTTP/1.1\r\nHost: {local_host}\r\n\r\n'
            f'GET /me HTTP/1.1\r\nHost: {local_host}\r\nX-Forwarded-Host: board.example.ts.net\r\n\r\n'
            f'GET /me HTTP/1.1\r\nHost: {local_host}\r\nConnection: close\r\n\r\n'
        ).encode()
        h = ds.Handler.__new__(ds.Handler)
        h.server, h.client_address, h.directory, h.request = dh.SERVER, ('127.0.0.1', 50000), OUT, None
        h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), io.BytesIO(), False
        seen = []
        while not h.close_connection:
            h.handle_one_request()
            seen.append(h.client_address[0])
        self.assertEqual(seen, ['100.64.0.1', '127.0.0.1', '0.0.0.0', '127.0.0.1'])
        class _KeepOpen(io.BytesIO):
            def close(self):
                pass

        buf = _KeepOpen(h.wfile.getvalue())
        sock = type('S', (), {'makefile': lambda _self, *a, **k: buf})()
        statuses = []
        for _ in range(4):
            resp = http.client.HTTPResponse(sock, method='GET')
            resp.begin()
            statuses.append((resp.status, resp.read()))
        io.BytesIO.close(buf)
        self.assertEqual([s for s, _ in statuses], [401, 200, 401, 200])
        self.assertEqual(json.loads(statuses[1][1])['user'], ds.LOCAL)
        self.assertEqual(json.loads(statuses[3][1])['user'], ds.LOCAL)

    def test_proxied_malformed_port_returns_401_not_crash(self):
        # Bug (#4634, E1): non-ASCII digits (e.g. raw 0xb2 -> '²', where str.isdigit() is True) or overlong ASCII digit
        # ports (>4300 digits) in X-Forwarded-For or Forwarded raise ValueError in _parse_client_ip(), crashing
        # Handler.parse_request() and dropping the connection instead of skipping the token and falling back to 0.0.0.0.
        import http.client
        import io

        local_host = f'localhost:{dh.PORT}'.encode()
        overlong = b'1' * 4301
        for hdr in (
            b'X-Forwarded-For: 100.64.0.1:\xb2',
            b'X-Forwarded-For: 100.64.0.1:' + overlong,
            b'X-Forwarded-For: [2001:db8::1]:\xb2',
            b'X-Forwarded-For: [2001:db8::1]:' + overlong,
            b'Forwarded: for="[2001:db8::1]:\xb2"',
            b'Forwarded: for="100.64.0.1:' + overlong + b'"',
        ):
            raw = b'GET /me HTTP/1.1\r\nHost: ' + local_host + b'\r\n' + hdr + b'\r\n\r\n'
            h = ds.Handler.__new__(ds.Handler)
            h.server, h.client_address, h.directory, h.request = dh.SERVER, ('127.0.0.1', 50000), OUT, None
            h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), io.BytesIO(), True
            h.handle_one_request()
            resp = http.client.HTTPResponse(dh._Sock(h.wfile.getvalue()), method='GET')
            resp.begin()
            body = resp.read()
            self.assertEqual((resp.status, h.client_address[0]), (401, '0.0.0.0'), f'{hdr[:60]!r}: {body!r}')
            self.assertNotIn(ds.LOCAL.encode(), body)

    def test_tailscale_funnel_request_refused_with_403(self):
        # Bug (#4634): accidental Tailscale Funnel exposure must be refused with 403 before any route or auth check runs.
        _, adm = dh.login(label='funnel-admin')
        local_host = f'localhost:{dh.PORT}'
        for hdr_name, val, jar in (
            ('Tailscale-Funnel-Request', '?1', None),
            ('tailscale-funnel-request', '1', adm),
            ('TAILSCALE-FUNNEL-REQUEST', 'true', adm),
        ):
            r = dh.call('GET', '/me', headers=[('Host', local_host), (hdr_name, val)], jar=jar, client='127.0.0.1')
            self.assertEqual(r.status, 403, f'{hdr_name}={val!r}: {r!r}')
            self.assertEqual(r.headers.get('Connection', '').lower(), 'close')


if __name__ == '__main__':
    unittest.main()
