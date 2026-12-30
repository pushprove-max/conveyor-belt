# SPDX-License-Identifier: Apache-2.0
"""Site frameability check route tests (GET /api/terms/frame-check?url=<url>, #4570)."""
import email.message
import json
import os
import socket
import subprocess
import unittest
import urllib.parse
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import H, ds


def _msg(pairs):
    m = email.message.Message()
    for k, v in pairs:
        m.add_header(k, v)
    return m


def _dns(ip, port=443):
    fam = socket.AF_INET6 if ':' in ip else socket.AF_INET
    return [(fam, socket.SOCK_STREAM, 6, '', (ip, port))]


class _FakeResp:
    def __init__(self, status, headers):
        self.status = status
        self.headers = _msg(headers)


class _FakeConn:
    def __init__(self, reply_fn, log, ip, port):
        self._reply_fn = reply_fn
        self._log = log
        self._ip = ip
        self._port = port
        self.closed = False

    def request(self, method, target, headers=None):
        self._log.append((self._ip, self._port, method, target, dict(headers or {})))
        self._last = (method, target)

    def getresponse(self):
        method, target = self._last
        return self._reply_fn(self._ip, self._port, method, target)

    def close(self):
        self.closed = True


class TerminalFrameCheckRoute(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def _get(self, raw_url, jar=None, *, host=H, extra_headers=None):
        qs = f'?url={urllib.parse.quote(raw_url, safe="")}' if raw_url is not None else ''
        hdrs = [('Host', host)] + list(extra_headers or [])
        return dh.call('GET', f'/api/terms/frame-check{qs}', b'', hdrs, jar)

    def test_auth_and_query_allowlist(self):
        # Bug (#4570): /api/terms/frame-check must require auth and terminal grant and reject malformed queries.
        self.assertEqual(self._get('https://example.com').status, 401)
        _, jar = dh.login()
        bad_qs = [
            '',
            '?foo=https://example.com',
            '?url=https://example.com&extra=1',
            '?url=https://example.com&url=https://other.example',
            '?url=',
            '?url=https://example.com/%0a',
            '?url=' + urllib.parse.quote('https://example.com/' + 'a' * 2100, safe=''),
            '?url=' + urllib.parse.quote('file:///etc/passwd', safe=''),
            '?url=' + urllib.parse.quote('javascript:alert(1)', safe=''),
            '?url=' + urllib.parse.quote('https://user:pass@example.com/', safe=''),
        ]
        for qs in bad_qs:
            r = dh.call('GET', f'/api/terms/frame-check{qs}', b'', [('Host', H)], jar)
            self.assertEqual(r.status, 400, f'expected 400 for query {qs!r}')
            self.assertEqual(r.headers.get('Cache-Control'), 'no-store')

    def test_refuses_loopback_private_link_local_and_ipv6_without_connecting(self):
        # Bug (#4570, D4): private, loopback, link-local, CGNAT, or IPv6-mapped addresses must be refused before dial.
        _, jar = dh.login()
        cases = [
            ('http://127.0.0.1/', '127.0.0.1'),
            ('http://127.0.0.1:8080/secret', '127.0.0.1'),
            ('http://10.0.0.1/', '10.0.0.1'),
            ('http://172.16.5.4/', '172.16.5.4'),
            ('http://192.168.1.2/', '192.168.1.2'),
            ('http://169.254.169.254/latest/meta-data/', '169.254.169.254'),
            ('http://100.64.0.1/', '100.64.0.1'),
            ('http://0.0.0.0/', '0.0.0.0'),
            ('http://[::1]/', '::1'),
            ('http://[::ffff:127.0.0.1]/', '::ffff:127.0.0.1'),
            ('http://[fd00::1]/', 'fd00::1'),
            ('http://[fe80::1]/', 'fe80::1%eth0'),
        ]
        with mock.patch.object(ds._term_frame, '_open_pinned_connection') as dial:
            for url, ip in cases:
                with mock.patch.object(ds._term_frame.socket, 'getaddrinfo', return_value=_dns(ip)):
                    r = self._get(url, jar)
                self.assertEqual(r.status, 400, f'expected 400 for {url} ({ip})')
                body = json.loads(r.body)
                self.assertEqual(body['allowed'], False)
                self.assertEqual(body['reason'], 'blocked-address')
            self.assertEqual(dial.call_count, 0, 'must never open a socket to a non-public address')

    def test_refuses_public_redirect_to_private_address(self):
        # Bug (#4570, D4): a public host redirecting to 127.0.0.1 or a private IP must be refused on the hop.
        _, jar = dh.login()
        dialed = []

        def fake_dns(host, port, type=0):
            if host == 'pub.example':
                return _dns('93.184.216.34', port)
            if host == '127.0.0.1':
                return _dns('127.0.0.1', port)
            if host == '10.0.0.5':
                return _dns('10.0.0.5', port)
            raise OSError('unexpected host')

        def fake_conn(parsed, ip, timeout):
            def reply(_ip, _port, _method, target):
                if target == '/to-loopback':
                    return _FakeResp(302, [('Location', 'http://127.0.0.1/admin')])
                return _FakeResp(302, [('Location', 'http://10.0.0.5/internal')])
            return _FakeConn(reply, dialed, ip, parsed['port'])

        with (
            mock.patch.object(ds._term_frame.socket, 'getaddrinfo', side_effect=fake_dns),
            mock.patch.object(ds._term_frame, '_open_pinned_connection', side_effect=fake_conn),
        ):
            r1 = self._get('https://pub.example/to-loopback', jar)
            r2 = self._get('https://pub.example/to-rfc1918', jar)

        self.assertEqual(r1.status, 400)
        self.assertEqual(json.loads(r1.body)['reason'], 'blocked-address')
        self.assertEqual(r2.status, 400)
        self.assertEqual(json.loads(r2.body)['reason'], 'blocked-address')
        self.assertEqual([d[0] for d in dialed], ['93.184.216.34', '93.184.216.34'])

    def test_headers_no_cookie_and_head_fallback_to_get(self):
        # Bug (#4570, D2/D3/D4): frame-check must parse X-Frame-Options and CSP frame-ancestors,
        # retry GET on 405, and never send Cookie, Authorization, or Referer headers.
        _, jar = dh.login()
        dialed = []
        responses = {
            '/deny': _FakeResp(200, [('X-Frame-Options', 'DENY')]),
            '/same': _FakeResp(200, [('X-Frame-Options', 'SAMEORIGIN')]),
            '/csp-none': _FakeResp(200, [('Content-Security-Policy', "default-src 'self'; frame-ancestors 'none'")]),
            '/csp-self': _FakeResp(200, [('Content-Security-Policy', "frame-ancestors 'self'")]),
            '/csp-other': _FakeResp(200, [('Content-Security-Policy', 'frame-ancestors https://other.example')]),
            '/csp-multi': _FakeResp(200, [
                ('Content-Security-Policy', 'frame-ancestors *'),
                ('Content-Security-Policy', "frame-ancestors 'none'"),
            ]),
            '/csp-star': _FakeResp(200, [('Content-Security-Policy', 'frame-ancestors *')]),
            '/csp-board': _FakeResp(200, [('Content-Security-Policy', f'frame-ancestors http://{H}')]),
            '/open': _FakeResp(200, [('Content-Type', 'text/html')]),
            '/get-only': None,
        }

        def fake_conn(parsed, ip, timeout):
            def reply(_ip, _port, method, target):
                if target == '/get-only':
                    if method == 'HEAD':
                        return _FakeResp(405, [])
                    return _FakeResp(200, [('X-Frame-Options', 'DENY')])
                return responses[target]
            return _FakeConn(reply, dialed, ip, parsed['port'])

        extra = [
            ('Authorization', 'Bearer secret-token'),
            ('Referer', f'http://{H}/terminal'),
        ]
        with (
            mock.patch.object(ds._term_frame.socket, 'getaddrinfo', return_value=_dns('93.184.216.34')),
            mock.patch.object(ds._term_frame, '_open_pinned_connection', side_effect=fake_conn),
        ):
            for path, want in [
                ('/deny', False),
                ('/same', False),
                ('/csp-none', False),
                ('/csp-self', False),
                ('/csp-other', False),
                ('/csp-multi', False),
                ('/csp-star', True),
                ('/csp-board', True),
                ('/open', True),
                ('/get-only', False),
            ]:
                r = self._get(f'https://pub.example{path}', jar, extra_headers=extra)
                self.assertEqual(r.status, 200, f'expected 200 for {path}')
                body = json.loads(r.body)
                self.assertEqual(body['allowed'], want, f'wrong verdict for {path}: {body}')
                self.assertEqual(body['origin'], 'https://pub.example')

        self.assertTrue(len(dialed) >= 11)
        for _ip, _port, _method, _target, hdrs in dialed:
            low = {k.lower() for k in hdrs}
            self.assertNotIn('cookie', low)
            self.assertNotIn('authorization', low)
            self.assertNotIn('referer', low)
        # Verify HEAD -> GET fallback ran on /get-only.
        get_only_methods = [d[2] for d in dialed if d[3] == '/get-only']
        self.assertEqual(get_only_methods, ['HEAD', 'GET'])

    def test_restart_files_includes_term_frame(self):
        # Bug (#4570): omitting dashboard_server_term_frame.py from RESTART_FILES leaves running servers stale.
        svc = os.path.join(os.path.dirname(os.path.dirname(__file__)), 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=True)
        self.assertIn('.claude/scripts/dashboard_server_term_frame.py', res.stdout.splitlines())

    def test_handles_invalid_url_http_exception_and_unicode_errors(self):
        # Bug (#4570, E4): spaces/non-ASCII in URLs or redirects or non-HTTP ports crashed _probe_url()
        # with InvalidURL/UnicodeEncodeError/BadStatusLine instead of returning 400 or 502.
        import http.client
        _, jar = dh.login()

        def fake_conn(parsed, ip, timeout):
            def reply(_ip, _port, _method, target):
                if target == '/a b':
                    raise http.client.InvalidURL("URL can't contain control characters. '/a b'")
                if target == '/redir-space':
                    return _FakeResp(302, [('Location', '/a b')])
                if target == '/redir-nonascii':
                    return _FakeResp(302, [('Location', '/café')])
                if target == '/redir-bad-ipv6':
                    return _FakeResp(302, [('Location', 'http://[bad')])
                if target == '/café':
                    raise UnicodeEncodeError('ascii', '/café', 4, 5, 'ordinal not in range(128)')
                if target == '/ssh-banner':
                    raise http.client.BadStatusLine('SSH-2.0-OpenSSH_9.0')
                return _FakeResp(200, [])
            return _FakeConn(reply, [], ip, parsed['port'])

        with (
            mock.patch.object(ds._term_frame.socket, 'getaddrinfo', return_value=_dns('93.184.216.34')),
            mock.patch.object(ds._term_frame, '_open_pinned_connection', side_effect=fake_conn),
        ):
            r_space = self._get('https://pub.example/a b', jar)
            self.assertEqual((r_space.status, json.loads(r_space.body)['reason']), (400, 'bad-url'))
            r_rspace = self._get('https://pub.example/redir-space', jar)
            self.assertEqual((r_rspace.status, json.loads(r_rspace.body)['reason']), (502, 'bad-redirect'))
            r_runi = self._get('https://pub.example/redir-nonascii', jar)
            self.assertEqual((r_runi.status, json.loads(r_runi.body)['reason']), (502, 'unreachable'))
            r_rbad = self._get('https://pub.example/redir-bad-ipv6', jar)
            self.assertEqual((r_rbad.status, json.loads(r_rbad.body)['reason']), (502, 'bad-redirect'))
            r_ssh = self._get('https://pub.example/ssh-banner', jar)
            self.assertEqual((r_ssh.status, json.loads(r_ssh.body)['reason']), (502, 'unreachable'))


if __name__ == '__main__':
    unittest.main()
