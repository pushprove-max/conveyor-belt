# SPDX-License-Identifier: Apache-2.0
"""Terminal HTTP routes (/api/terms, /api/terms/unlock, /api/terms/lock, /api/terms/ticket, /api/terms/policy),
shared own_origin(), single-use 15 s tickets, Terms-before-Plans MRO, RESTART_FILES tracking, and secret-free audit
logging tested through dashboard_server.py's Handler in-process."""
import email.message
import errno
import json
import os
import socket
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, PORT, PW, H, U, ds, enable_mfa, next_totp

PW2 = 'ana horse battery'
MDNS_HOST = f'mybox.local:{PORT}'
MDNS_ORIGIN = f'https://{MDNS_HOST}'


def audit_rows():
    return [json.loads(line) for line in dh.lines(AU) if line.strip()]


def unlock_local(jar, code=None, *, host=H, origin=U, client='127.0.0.1'):
    body = {} if code is None else {'code': code}
    return dh.call('POST', '/api/terms/unlock', body, dh.page(origin=origin, host=host), jar, jar, client=client)


def enroll_admin_mfa_session(origin=MDNS_ORIGIN):
    """Enable MFA on max, enroll admin-mfa for origin, and log in with trust=True so max has pp_session + pp_device."""
    secret, _, _ = enable_mfa('max')
    assert dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', origin]) is None
    r, jar = dh.login(trust=True, label='term-laptop', password=PW, user='max')
    assert r.status == 202
    code, t_login = next_totp('max', secret)
    with mock.patch.object(ds.time, 'time', return_value=t_login):
        assert dh.code_with(jar, code).status == 200
    return secret, jar, t_login


class TerminalHttpRoutes(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def test_get_terms_direct_access_in_local_mode_and_refuses_non_admin_and_wrong_host(self):
        # Bug: GET /api/terms answering without auth, requiring pp_term unlock in local mode, blocking remote admins,
        # exposing sessions to non-admin members, or accepting non-own-origin hosts.
        self.assertEqual(dh.get('/api/terms').status, 401, 'unauthenticated GET /api/terms must return 401')
        self.assertEqual(dh.get('/api/terms/unknown').status, 401, 'unauthenticated unknown sub-route must return 401')
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)
        self.assertEqual(dh.get('/api/terms/unknown', jar).status, 404, 'authenticated unknown sub-route must return 404')

        # Default (absent dashboard-term.json): direct access on loopback and for remote admin; no expiresAt fields.
        r_def = dh.get('/api/terms', jar)
        self.assertEqual((r_def.status, r_def.headers.get('Cache-Control')), (200, 'no-store'))
        body = r_def.json()
        self.assertEqual((body['mode'], body['enrolled'], body['unlocked']), ('local', True, True))
        self.assertEqual((body['sessions'], body['targets']), ([], []))
        self.assertNotIn('expiresAt', body)
        self.assertNotIn('maxExpiresAt', body)

        remote_host = f'192.0.2.5:{PORT}'
        r_def_remote = dh.call('GET', '/api/terms', jar=jar, headers=[('Host', remote_host)], client='192.0.2.10')
        self.assertEqual(r_def_remote.status, 200)
        self.assertEqual((r_def_remote.json()['mode'], r_def_remote.json()['unlocked']), ('local', True))

        # Non-admin member is refused with 403 admin-required on both loopback and remote, matching /history.
        for peer, host in (('127.0.0.1', H), ('192.0.2.10', remote_host)):
            r_mem = dh.call('GET', '/api/terms', jar=ana, headers=[('Host', host)], client=peer)
            r_hist = dh.call('GET', '/api/terms/sess-1/history', jar=ana, headers=[('Host', host)], client=peer)
            self.assertEqual((r_mem.status, r_mem.headers.get('Cache-Control'), r_mem.text),
                             (403, 'no-store', 'admin access is required to use terminals'))
            self.assertEqual((r_mem.status, r_mem.headers.get('Cache-Control'), r_mem.text),
                             (r_hist.status, r_hist.headers.get('Cache-Control'), r_hist.text))
        mem_audits = {(r['action'], r.get('result'), r.get('status'), r.get('reason')) for r in audit_rows()}
        self.assertIn(('term-status', 'refused', 403, 'admin-required'), mem_audits)
        self.assertIn(('term-history', 'refused', 403, 'admin-required'), mem_audits)

        # Non-own-origin Host is refused session metadata in local mode.
        r_bad_host = dh.get('/api/terms', jar, headers=[('Host', f'evil.example.com:{PORT}')])
        self.assertEqual(r_bad_host.json(), {'mode': 'local', 'enrolled': True, 'unlocked': False})

        # Explicit off mode: capability-only fields, no sessions or targets.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        r_off = dh.get('/api/terms', jar)
        self.assertEqual((r_off.status, r_off.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual(r_off.json(), {'mode': 'off', 'enrolled': False, 'unlocked': False})

        # Explicit local mode stays directly accessible with no pp_term cookie.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        r_loc = dh.get('/api/terms', jar)
        self.assertEqual((r_loc.status, r_loc.json()['mode'], r_loc.json()['unlocked']), (200, 'local', True))
        self.assertNotIn('pp_term', jar)

    def test_get_terms_admin_mfa_refuses_pp_device_only_and_wrong_host(self):
        # Bug: GET /api/terms in admin-mfa exposing session metadata to pp_device-only or wrong-Host requests.
        secret, jar, t_login = enroll_admin_mfa_session(MDNS_ORIGIN)
        code, t_un = next_totp('max', secret, now=t_login + 30)
        with mock.patch.object(ds.time, 'time', return_value=t_un):
            r_un = dh.call('POST', '/api/terms/unlock', {'code': code},
                           dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar, jar)
        self.assertEqual(r_un.status, 200)
        with mock.patch.object(ds.time, 'time', return_value=t_un + 1):
            ok = dh.get('/api/terms', jar, headers=[('Host', MDNS_HOST)])
            self.assertEqual((ok.status, ok.json()['unlocked'], 'sessions' in ok.json()), (200, True, True))
            # pp_device + pp_term without pp_session must NOT get session metadata.
            dev_only = jar.only('pp_device', 'pp_term')
            r_dev = dh.get('/api/terms', dev_only, headers=[('Host', MDNS_HOST)])
            self.assertEqual(r_dev.json(), {'mode': 'admin-mfa', 'enrolled': True, 'unlocked': False})
            # Valid pp_session + pp_term on a different Host must NOT get session metadata.
            r_host = dh.get('/api/terms', jar, headers=[('Host', H)])
            self.assertEqual(r_host.json(), {'mode': 'admin-mfa', 'enrolled': True, 'unlocked': False})

    def test_shared_own_origin_checks_origin_host_and_port_for_posts_and_ws(self):
        # Bug: own_origin() and own_page() diverging, blocking *.ts.net or LAN hostnames, or accepting DNS-rebindable
        # hosts, bare suffixes, suffix spoofs, wrong ports, or bad IPv6.
        for origin, host, port in (
            (U, H, PORT),
            (f'https://[::1]:{PORT}', f'[::1]:{PORT}', PORT),
            (f'https://localhost:{PORT}', f'localhost:{PORT}', PORT),
            (MDNS_ORIGIN, MDNS_HOST, PORT),
            ('https://mybox.local', 'mybox.local', 443),
            ('https://[::1]', '[::1]', 443),
            (f'https://mybox.tail1234.ts.net:{PORT}', f'mybox.tail1234.ts.net:{PORT}', PORT),
            ('https://mybox.ts.net', 'mybox.ts.net', 443),
            (f'https://mybox.lan:{PORT}', f'mybox.lan:{PORT}', PORT),
            (f'https://mybox.home.arpa:{PORT}', f'mybox.home.arpa:{PORT}', PORT),
            (f'https://mybox.internal:{PORT}', f'mybox.internal:{PORT}', PORT),
        ):
            self.assertTrue(ds.own_origin_ok(origin, host, port), f'should accept {(origin, host, port)!r}')
        for origin, host, port in (
            (None, H, PORT),
            ('', H, PORT),
            (f'http://{H}', H, PORT),
            (f'http://mybox.tail1234.ts.net:{PORT}', f'mybox.tail1234.ts.net:{PORT}', PORT),
            (f'https://evil.example.com:{PORT}', f'evil.example.com:{PORT}', PORT),
            (f'https://evil.example.com:{PORT}', H, PORT),
            (f'https://evil.example.com:{PORT}', f'mybox.tail1234.ts.net:{PORT}', PORT),
            (f'https://ts.net:{PORT}', f'ts.net:{PORT}', PORT),
            (f'https://.ts.net:{PORT}', f'.ts.net:{PORT}', PORT),
            (f'https://-bad.ts.net:{PORT}', f'-bad.ts.net:{PORT}', PORT),
            (f'https://mybox.ts.net.evil.com:{PORT}', f'mybox.ts.net.evil.com:{PORT}', PORT),
            (f'https://lan:{PORT}', f'lan:{PORT}', PORT),
            (f'https://home.arpa:{PORT}', f'home.arpa:{PORT}', PORT),
            (f'https://internal:{PORT}', f'internal:{PORT}', PORT),
            (f'https://mybox.tail1234.ts.net:{PORT + 1}', f'mybox.tail1234.ts.net:{PORT + 1}', PORT),
            (U, '127.0.0.1:9999', PORT),
            ('https://127.0.0.1', '127.0.0.1', PORT),
            (f'https://[127.0.0.1]:{PORT}', f'[127.0.0.1]:{PORT}', PORT),
            (f'https://::1:{PORT}', f'::1:{PORT}', PORT),
        ):
            self.assertFalse(ds.own_origin_ok(origin, host, port), f'should refuse {(origin, host, port)!r}')
        # Verify Handler.own_origin() accepts WS GET (no JSON Content-Type) while Handler.own_page() still requires JSON.
        h = ds.Handler.__new__(ds.Handler)
        h.server = dh.SERVER
        h.headers = {'Host': H, 'Origin': U}
        self.assertTrue(h.own_origin())
        self.assertFalse(h.own_page())
        h.headers['Content-Type'] = dh.J
        self.assertTrue(h.own_page())

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_tailscale_lan_and_enrolled_origins_on_terminal_api_and_ws(self):
        # Bug (#3759): *.ts.net, explicit LAN hostnames, and enrolled/pinned HTTPS origins (including port-443 proxy
        # origins) returned 403 on /api/terms* or /ws/term/*, or cross-origin CSWSH Origin headers bypassed own_origin().
        _, jar = dh.login()

        def ws_headers(host, origin, ticket):
            return [
                ('Host', host),
                ('Origin', origin),
                ('Upgrade', 'websocket'),
                ('Connection', 'Upgrade'),
                ('Sec-WebSocket-Version', '13'),
                ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
                ('Sec-WebSocket-Protocol', f'{ds.TERM_WS_PROTO}, {ds.TERM_WS_TICKET_PREFIX}{ticket}'),
            ]

        def check_ws_allowed(sess_id, host, origin, client_jar, client='192.0.2.10'):
            tk = dh.call('POST', '/api/terms/ticket', {'sessionId': sess_id},
                         dh.page(origin=origin, host=host), client_jar, client=client)
            self.assertEqual(tk.status, 200, f'ticket failed for {origin!r}: {tk!r}')
            with mock.patch.object(ds, 'term_wsproto', return_value=object()), \
                    mock.patch.object(ds, '_term_ws_check_session',
                                      side_effect=lambda h, *_: (h.reply(200, 'ws-ok'), (False, None))[1]):
                r = dh.call('GET', f'/ws/term/{sess_id}', jar=client_jar,
                            headers=ws_headers(host, origin, tk.json()['ticket']), client=client)
            self.assertEqual((r.status, r.text), (200, 'ws-ok'), f'ws failed for {origin!r}: {r!r}')

        # Local mode: *.ts.net and explicit LAN hostnames succeed on /terminal, /api/terms, /api/terms/ticket, /ws/term/*.
        for host in (f'mybox.tail1234.ts.net:{PORT}', f'mybox.lan:{PORT}',
                     f'mybox.home.arpa:{PORT}', f'mybox.internal:{PORT}'):
            origin = f'https://{host}'
            self.assertEqual(dh.call('GET', '/terminal', jar=jar, headers=[('Host', host)], client='192.0.2.10').status, 200)
            st = dh.call('GET', '/api/terms', jar=jar, headers=[('Host', host), ('Origin', origin)], client='192.0.2.10')
            self.assertEqual((st.status, st.json()['unlocked']), (200, True), f'/api/terms failed for {host!r}')
            check_ws_allowed('term-1', host, origin, jar)
            # Cross-origin CSWSH Origin header must be refused with 403 on both /api/terms/ticket and /ws/term/*.
            evil = f'https://evil.example.com:{PORT}'
            self.assertEqual(dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                                     dh.page(origin=evil, host=host), jar, client='192.0.2.10').status, 403)
            r_cswsh = dh.call('GET', '/ws/term/term-1', jar=jar,
                              headers=ws_headers(host, evil, 'a' * 32), client='192.0.2.10')
            self.assertEqual(r_cswsh.status, 403, f'CSWSH must be rejected for {host!r}')

        # Enrolled admin-mfa origin on a custom hostname (port 443 proxy origin) succeeds across all routes.
        ext_host = 'board.example.com'
        ext_origin = f'https://{ext_host}'
        secret, mfa_jar, t_login = enroll_admin_mfa_session(ext_origin)
        self.assertTrue(ds.own_origin_ok(ext_origin, ext_host, PORT))
        self.assertFalse(ds.own_origin_ok(f'{ext_origin}:443', f'{ext_host}:443', PORT))
        self.assertFalse(ds.own_origin_ok('https://evil.example.com', ext_host, PORT))
        code, t_un = next_totp('max', secret, now=t_login + 30)
        with mock.patch.object(ds.time, 'time', return_value=t_un):
            self.assertEqual(dh.call('GET', '/terminal', jar=mfa_jar,
                                     headers=[('Host', ext_host)], client='192.0.2.10').status, 200)
            r_un = dh.call('POST', '/api/terms/unlock', {'code': code},
                           dh.page(origin=ext_origin, host=ext_host), mfa_jar, mfa_jar, client='192.0.2.10')
            self.assertEqual(r_un.status, 200, f'admin-mfa unlock failed for enrolled origin: {r_un!r}')
            r_st = dh.call('GET', '/api/terms', jar=mfa_jar,
                           headers=[('Host', ext_host), ('Origin', ext_origin)], client='192.0.2.10')
            self.assertEqual((r_st.status, r_st.json()['unlocked']), (200, True))
            check_ws_allowed('term-2', ext_host, ext_origin, mfa_jar)
            # Cross-origin CSWSH against enrolled host must be rejected with 403 and audited as own-origin.
            r_cswsh_mfa = dh.call('GET', '/ws/term/term-2', jar=mfa_jar,
                                  headers=ws_headers(ext_host, 'https://evil.example.com', 'b' * 32),
                                  client='192.0.2.10')
            self.assertEqual(r_cswsh_mfa.status, 403)
            # Once policy is turned off, the previously enrolled hostname is no longer accepted.
            self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
            self.assertFalse(ds.own_origin_ok(ext_origin, ext_host, PORT))
        ws_refusals = {(r['action'], r.get('status'), r.get('reason')) for r in audit_rows()}
        self.assertIn(('term-ws', 403, 'own-origin'), ws_refusals)

    def test_unlock_and_lock_enforce_own_page_admin_role_and_local_no_cookie(self):
        # Bug: unlock/lock bypassing own_page(), allowing non-admin members, or minting unnecessary pp_term cookies in
        # local mode.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, ana = dh.login(user='ana', password=PW2)
        self.assertEqual(unlock_local(ana).status, 403, 'non-admin member must not unlock local terminals')

        # noLoginHere loopback (LOCAL) succeeds with no password and no pp_term cookie; lock stays 200 idempotent.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        jar = dh.Jar()
        self.assertEqual(dh.post('/api/terms/unlock', {}, jar, ctype='text/plain').status, 403)
        self.assertEqual(dh.post('/api/terms/unlock', {'extra': '1'}, jar).status, 400)
        # Bug: POST /api/terms/unlock {"password":"x"} in local mode returned 200 and silently ignored password.
        self.assertEqual(dh.post('/api/terms/unlock', {'password': 'x'}, jar).status, 400)
        r = dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar)
        self.assertEqual((r.status, r.json()), (200, {'mode': 'local', 'enrolled': True, 'unlocked': True}))
        self.assertNotIn('pp_term', jar)
        r_lock = dh.call('POST', '/api/terms/lock', b'', dh.page(), jar, jar)
        self.assertEqual((r_lock.status, r_lock.json()), (200, {'unlocked': False}))
        self.assertIn('max-age=0', r_lock.headers.get('Set-Cookie', '').lower())
        # In local mode, Board auth still grants terminal access after lock.
        self.assertEqual(dh.get('/api/terms', jar).json()['unlocked'], True)
        self.assertEqual(dh.post('/api/terms/lock', {}, jar).status, 200, 'lock when already locked must stay 200')

    def test_order_refuses_missing_login_and_locked_terminal(self):
        path = '/api/terms/order'
        body = {'order': ['a', 'b']}
        self.assertEqual(dh.post(path, body).status, 401)
        _, jar, _ = enroll_admin_mfa_session()
        self.assertEqual(dh.post(path, body, jar, host=MDNS_HOST, origin=MDNS_ORIGIN).status, 403)

    def test_perf_refuses_untrusted_or_excess_reports_and_keeps_only_200_private_lines(self):
        url = '/api/terms/perf'
        body = {'oldWidth': 390, 'oldHeight': 844, 'width': 844, 'height': 390, 'renderer': 'dom', 'embedded': 0,
                'browser': 'Safari/18.2', 'gapMs': 2000, 'fits': 1, 'resizes': 1, 'bytes': 100, 'longTaskMs': 1100}
        self.assertEqual(dh.post(url, body).status, 401)
        _, jar = dh.login()
        self.assertEqual(dh.post(url, body, jar, origin=None).status, 403)
        self.assertEqual(dh.post(url, dict(body, session='secret'), jar).status, 400)
        self.assertEqual(dh.post(url, dict(body, browser='private device'), jar).status, 400)
        self.assertEqual(dh.post(url, dict(body, fits=True), jar).status, 400)
        self.assertEqual(dh.post(url, dict(body, browser='x' * 2048), jar).status, 413)
        path = os.path.join(os.path.dirname(AU), 'term-perf.jsonl')
        self.assertFalse(os.path.exists(path))
        dh.write(path, ''.join(json.dumps(dict(body, time=i)) + '\n' for i in range(200)))
        with mock.patch.object(ds._term, '_PERF_TIMES', ds._term._PERF_TIMES.copy()), \
                mock.patch.object(time, 'monotonic', return_value=100) as clock:
            for _ in range(6):
                self.assertEqual(dh.post(url, body, jar).status, 200)
            self.assertEqual(dh.post(url, body, jar).status, 429)
            clock.return_value += 60
            self.assertEqual(dh.post(url, body, jar).status, 200)
        rows = [json.loads(line) for line in dh.lines(path)]
        self.assertEqual(len(rows), 200)
        self.assertEqual(rows[0]['time'], 7)
        self.assertGreater(rows[-1].pop('time'), 199)
        self.assertEqual(rows[-1], body)
        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)

    def test_ticket_enforces_own_page_grant_and_origin(self):
        # Bug: POST /api/terms/ticket skipping own_page(), grant, or enrolled origin checks, or extending idleExp.
        secret, jar, t_login = enroll_admin_mfa_session(MDNS_ORIGIN)
        # Missing own_page() checks -> 403.
        for origin, ctype, host in (
            (MDNS_ORIGIN, 'text/plain', MDNS_HOST),
            (None, dh.J, MDNS_HOST),
            (f'https://evil.example.com:{PORT}', dh.J, MDNS_HOST),
            (f'https://evil.example.com:{PORT}', dh.J, f'evil.example.com:{PORT}'),
            (f'https://mybox.local:{PORT + 1}', dh.J, f'mybox.local:{PORT + 1}'),
        ):
            r = dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, jar, origin=origin, ctype=ctype, host=host)
            self.assertEqual(r.status, 403, f'own_page must refuse {(origin, ctype, host)!r}: {r!r}')
        # Unauthenticated -> 401; authenticated without pp_term grant -> 403.
        self.assertEqual(dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, None,
                                 origin=MDNS_ORIGIN, host=MDNS_HOST).status, 401)
        self.assertEqual(dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, jar,
                                 origin=MDNS_ORIGIN, host=MDNS_HOST).status, 403)

        # Unlock admin-mfa and verify origin, pp_device-only, bad sessionId, and valid ticket issuance.
        code, t_un = next_totp('max', secret, now=t_login + 30)
        with mock.patch.object(ds.time, 'time', return_value=t_un):
            self.assertEqual(dh.call('POST', '/api/terms/unlock', {'code': code},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar, jar).status, 200)
        with mock.patch.object(ds.time, 'time', return_value=t_un + 120):
            # Valid Board origin (127.0.0.1) passes own_page() yet fails enrolled origin check!
            self.assertEqual(dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, jar, origin=U, host=H).status, 403)
            # pp_device + pp_term without pp_session fails grant check.
            self.assertEqual(dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, jar.only('pp_device', 'pp_term'),
                                     origin=MDNS_ORIGIN, host=MDNS_HOST).status, 403)
            # Invalid sessionId refused with 400.
            for bad in ({'sessionId': ''}, {'sessionId': '../bad'}, {'sessionId': 'ok', 'extra': '1'}):
                self.assertEqual(dh.post('/api/terms/ticket', bad, jar, origin=MDNS_ORIGIN, host=MDNS_HOST).status, 400)
            # Valid ticket issued with 15 s TTL and no idleExp/maxExp expiry fields on the grant.
            r_ok = dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, jar, origin=MDNS_ORIGIN, host=MDNS_HOST)
            self.assertEqual((r_ok.status, r_ok.headers.get('Cache-Control')), (200, 'no-store'))
            data = r_ok.json()
            self.assertEqual((data['sessionId'], data['expiresIn']), ('term-1', 15))
            self.assertTrue(isinstance(data['ticket'], str) and len(data['ticket']) >= 32)
            g = ds.term_check_grant(jar.header(), host=MDNS_HOST, origin=MDNS_ORIGIN, now=t_un + 120)
            self.assertIsNotNone(g)
            self.assertNotIn('idleExp', g)
            # Logging out immediately invalidates the admin-mfa session, grant, and outstanding ticket.
            self.assertEqual(dh.post('/logout', {}, jar, origin=MDNS_ORIGIN, host=MDNS_HOST).status, 200)
            self.assertIsNone(ds.term_consume_ticket(data['ticket'], session_id='term-1', origin=MDNS_ORIGIN,
                                                     peer_ip='127.0.0.1', host=MDNS_HOST, server_port=PORT,
                                                     now=t_un + 121))

    def test_ticket_atomic_single_use_bindings_expiry_and_revocation(self):
        # Bug: ticket reusable across threads/calls, usable past 15 s, unbound to session/origin/peer/auth, or alive after logout.
        self.assertIsNone(dh.cli_add('other', PW2, admin=True))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        _, other_jar = dh.login(user='other', password=PW2)
        t0 = time.time()
        with mock.patch.object(ds.time, 'time', return_value=t0):
            tk1 = dh.post('/api/terms/ticket', {'sessionId': 'sess-a'}, jar).json()['ticket']
            tk_exp = dh.post('/api/terms/ticket', {'sessionId': 'sess-b'}, jar).json()['ticket']
            tk_race = dh.post('/api/terms/ticket', {'sessionId': 'sess-c'}, jar).json()['ticket']
            tk_logout = dh.post('/api/terms/ticket', {'sessionId': 'sess-d'}, jar).json()['ticket']

        # Wrong session_id, wrong origin, wrong peer_ip, and another admin's session cookie are all refused.
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-other', origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=MDNS_ORIGIN, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=U, peer_ip='192.0.2.9',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=other_jar.header(), now=t0 + 1))

        # Matching bindings succeed once at t0 + 14.9 s; second attempt returns None.
        got = ds.term_consume_ticket(tk1, session_id='sess-a', origin=U, peer_ip='::ffff:127.0.0.1',
                                     host=H, server_port=PORT, cookies=jar.header(), now=t0 + 14.9)
        self.assertIsNotNone(got)
        self.assertEqual((got['user'], got['sessionId'], got['peerIp']), ('max', 'sess-a', '127.0.0.1'))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 14.95))

        # Exact 15-second expiry refuses consumption.
        self.assertIsNone(ds.term_consume_ticket(tk_exp, session_id='sess-b', origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 15.0))

        # Concurrent consumption across 8 threads succeeds for at most 1 caller (atomic pop under LOGIN).
        barrier = threading.Barrier(8)
        results = []

        def worker():
            barrier.wait()
            results.append(ds.term_consume_ticket(tk_race, session_id='sess-c', origin=U, peer_ip='127.0.0.1',
                                                  host=H, server_port=PORT, cookies=jar.header(), now=t0 + 2))

        threads = [threading.Thread(target=worker) for _ in range(8)]
        for th in threads:
            th.start()
        for th in threads:
            th.join()
        self.assertEqual(sum(r is not None for r in results), 1, f'expected exactly 1 winner, got {results!r}')

        # Logging out immediately invalidates outstanding tickets bound to that Board session.
        with mock.patch.object(ds.time, 'time', return_value=t0 + 3):
            self.assertEqual(dh.post('/logout', {}, jar).status, 200)
        self.assertIsNone(ds.term_consume_ticket(tk_logout, session_id='sess-d', origin=U, peer_ip='127.0.0.1',
                                                 now=t0 + 4))

    def test_terms_precedes_plans_in_mro_and_restart_files_tracks_term_part(self):
        # Bug: Plans preceding Terms in MRO (returning 403 for POST /api/terms/*), breaking Plans/unknown POSTs,
        # or dashboard_service.sh RESTART_FILES omitting dashboard_server_term.py.
        mro = ds.Handler.__mro__
        self.assertLess(mro.index(ds.Pages), mro.index(ds.Terms))
        self.assertLess(mro.index(ds.Terms), mro.index(ds.Plans))
        self.assertLess(mro.index(ds.Plans), mro.index(ds.http.server.SimpleHTTPRequestHandler))

        _, jar = dh.login()
        # POST /api/terms/lock reaches Terms (200), /api/terms/nope reaches Terms (404), NOT Plans' 403.
        self.assertEqual(dh.post('/api/terms/lock', {}, jar).status, 200)
        self.assertEqual(dh.post('/api/terms/nope', {}, jar).status, 404)
        # Plans routes still dispatch through Terms -> Plans, and unknown POSTs still return 403.
        self.assertEqual(dh.post('/api/plans/nope', {'repo': 'sample'}, jar).status, 404)
        self.assertEqual(dh.post('/unknown-route', {}, jar).status, 403)

        # Source dashboard_service.sh in bash and verify RESTART_FILES includes dashboard_server_term.py.
        svc = os.path.join(dh.SCRIPTS, 'dashboard_service.sh')
        res = subprocess.run(['bash', '-c', 'source "$1" && printf "%s\\n" "${RESTART_FILES[@]}"', '_', svc],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'sourcing dashboard_service.sh failed: {res.stderr!r}')
        tracked = set(res.stdout.splitlines())
        self.assertIn('.claude/scripts/dashboard_server_term_policy.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term.py', tracked)
        self.assertIn('.claude/scripts/dashboard_server_term_state.py', tracked)

    def test_audit_records_unlock_lock_ticket_and_refusals_without_secrets(self):
        # Bug: missing audit entries for terminal actions/refusals, or leaking passwords, TOTP codes, cookies, or tickets.
        secret, jar, t_login = enroll_admin_mfa_session(MDNS_ORIGIN)
        bad_pw = 'wrong-secret-password-999'
        # Refusals: unauth GET (401), bad own_page POST (403), wrong TOTP code (401), locked ticket (403),
        # malformed/oversized/invalid ticket bodies (400/413).
        self.assertEqual(dh.get('/api/terms').status, 401)
        self.assertEqual(dh.post('/api/terms/unlock', {'password': bad_pw}, jar, origin='https://evil.example.com:8443',
                                 host=MDNS_HOST).status, 403)
        self.assertEqual(dh.post('/api/terms/ticket', {'sessionId': 'sess-1'}, jar,
                                 origin=MDNS_ORIGIN, host=MDNS_HOST).status, 403)
        self.assertEqual(dh.post('/api/terms/ticket', {'sessionId': ''}, jar,
                                 origin=MDNS_ORIGIN, host=MDNS_HOST).status, 400)
        self.assertEqual(dh.call('POST', '/api/terms/ticket', b'{not-json',
                                 dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar).status, 400)
        self.assertEqual(dh.call('POST', '/api/terms/ticket', b'x' * (ds.TERM_TICKET_BODY + 1),
                                 dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar).status, 413)
        code_ok, t_un = next_totp('max', secret, now=t_login + 30)
        wrong_code = '000000' if code_ok != '000000' else '111111'
        with mock.patch.object(ds.time, 'time', return_value=t_un):
            self.assertEqual(dh.call('POST', '/api/terms/unlock', {'code': wrong_code},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar, jar).status, 401)
            r_un = dh.call('POST', '/api/terms/unlock', {'code': code_ok},
                           dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar, jar)
            self.assertEqual(r_un.status, 200)
            r_tk = dh.post('/api/terms/ticket', {'sessionId': 'sess-1'}, jar, origin=MDNS_ORIGIN, host=MDNS_HOST)
            self.assertEqual(r_tk.status, 200)
            ticket = r_tk.json()['ticket']
            pp_term_val = jar['pp_term']
            pp_sess_val = jar['pp_session']
            self.assertEqual(dh.post('/api/terms/lock', {}, jar, origin=MDNS_ORIGIN, host=MDNS_HOST, save=jar).status, 200)

        rows = audit_rows()
        pairs = {(r['action'], r.get('result'), r.get('status')) for r in rows}
        for want in (
            ('term-status', 'refused', 401),
            ('term-unlock', 'refused', 403),
            ('term-unlock', 'refused', 401),
            ('term-unlock', 'ok', None),
            ('term-ticket', 'refused', 403),
            ('term-ticket', 'refused', 400),
            ('term-ticket', 'ok', None),
            ('term-lock', 'ok', None),
        ):
            self.assertIn(want, pairs, f'missing audit entry {want!r} in {pairs!r}')
        bad_bodies = [r for r in rows if r['action'] == 'term-ticket' and r.get('result') == 'refused'
                      and r.get('reason') == 'bad-body']
        self.assertEqual(len(bad_bodies), 3, f'expected 3 bad-body ticket audits, got {bad_bodies!r}')

        raw = dh.read(AU) + dh.LOG.getvalue()
        for secret_val in (PW, bad_pw, secret, code_ok, wrong_code, pp_term_val, pp_sess_val, ticket):
            self.assertNotIn(secret_val, raw, 'secret leaked into audit log or stderr')

    @mock.patch.object(dh, 'OUT', dh.VIEW)
    def test_terminal_page_routes_enforce_auth_keep_query_set_frame_self_and_keep_board_csp(self):
        # Bug: /terminal aliases missing auth/query preservation or frame-ancestors 'self', header leaking to Board
        # routes, or wasm-unsafe-eval leaking into index.html's CSP.
        import gzip

        page = dh.read(os.path.join(dh.VIEW, 'terminal.html')).encode()
        accept = [('Accept-Encoding', 'gzip')]
        _, jar = dh.login()

        for route in ('/terminal', '/terminal/', '/terminal.html'):
            with self.subTest(route=route):
                url = route + '?open=api'
                redir = dh.get(url)
                self.assertEqual(redir.status, 302)
                self.assertEqual(redir.headers.get('Location'), '/login?next=' + dh.ds.urllib.parse.quote_plus(url))
                self.assertEqual(redir.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")

                plain = dh.get(url, jar)
                self.assertEqual(plain.status, 200)
                self.assertEqual(plain.body, page)
                self.assertEqual(plain.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")

                gz = dh.get(url, jar, headers=accept)
                self.assertEqual(gz.status, 200)
                self.assertEqual(gz.headers.get('Content-Encoding'), 'gzip')
                self.assertEqual(gz.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
                self.assertEqual(gzip.decompress(gz.body), page)

                tag = gz.headers.get('ETag')
                self.assertTrue(tag)
                not_mod = dh.get(url, jar, headers=accept + [('If-None-Match', tag)])
                self.assertEqual(not_mod.status, 304)
                self.assertEqual(not_mod.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")

        # Check asset auth and default frame-ancestors 'none' on other Board routes.
        for asset in ('/terminal.css', '/terminal.js'):
            self.assertEqual(dh.get(asset).status, 302, f'{asset} must require auth')
        board = dh.get('/index.html', jar)
        self.assertEqual(board.status, 200)
        self.assertEqual(board.headers.get('Content-Security-Policy'), "frame-ancestors 'none'")
        self.assertIn(b"script-src 'self'", board.body)
        self.assertIn(b"frame-src 'self'", board.body)
        self.assertNotIn(b'wasm-unsafe-eval', board.body)
        self.assertNotRegex(page, rb'(?is)<meta\b[^>]*http-equiv\s*=\s*["\']?Content-Security-Policy')

    def test_policy_post_enforces_own_page_and_live_admin_session(self):
        # Bug: POST /api/terms/policy bypassing own_page(), accepting malformed/oversized bodies, trusting pp_device
        # alone for admin-mfa/remote/downgrade changes, letting members update policy, or allowing remote local mode.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        self.assertIsNone(dh.cli_add('other', PW2, admin=True))
        secret, trusted_jar, _ = enroll_admin_mfa_session(MDNS_ORIGIN)
        code, t_now = next_totp('max', secret)

        # own_page() refusals -> 403; unauthenticated -> 401.
        for origin, ctype, host in (
            (MDNS_ORIGIN, 'text/plain', MDNS_HOST),
            (None, dh.J, MDNS_HOST),
            (f'https://evil.example.com:{PORT}', dh.J, MDNS_HOST),
            (f'https://mybox.local:{PORT + 1}', dh.J, f'mybox.local:{PORT + 1}'),
        ):
            r = dh.post('/api/terms/policy', {'mode': 'off'}, trusted_jar, origin=origin, ctype=ctype, host=host)
            self.assertEqual(r.status, 403, f'own_page must refuse {(origin, ctype, host)!r}')
        self.assertEqual(dh.post('/api/terms/policy', {'mode': 'off'}, None, origin=MDNS_ORIGIN, host=MDNS_HOST).status, 401)

        # Invalid body shapes, types, and oversized bodies -> 400 / 413.
        for bad in (
            {},
            {'mode': 'bogus'},
            {'mode': 123},
            {'mode': 'off', 'owner': 'max'},
            {'mode': 'local', 'extra': '1'},
            {'mode': 'local', 'owner': '../bad'},
            {'mode': 'local', 'origin': 42},
            {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN},
            {'mode': 'admin-mfa', 'code': code},
        ):
            r = dh.post('/api/terms/policy', bad, trusted_jar, origin=MDNS_ORIGIN, host=MDNS_HOST)
            self.assertEqual(r.status, 400, f'expected 400 for {bad!r}')
        self.assertEqual(dh.call('POST', '/api/terms/policy', b'{bad-json',
                                 dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), trusted_jar).status, 400)
        self.assertEqual(dh.call('POST', '/api/terms/policy', b'x' * (ds.TERM_POLICY_BODY + 1),
                                 dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), trusted_jar).status, 413)

        # Member live session refused (403) even when carrying an admin's trusted pp_device cookie.
        _, ana_jar = dh.login(user='ana', password=PW2)
        mixed = dh.Jar({'pp_session': ana_jar['pp_session'], 'pp_device': trusted_jar['pp_device']})
        self.assertEqual(dh.post('/api/terms/policy', {'mode': 'off'}, mixed, origin=MDNS_ORIGIN, host=MDNS_HOST).status, 403)

        # Admin pp_device alone refused (401) for admin-mfa, remote off/local, and downgrading active admin-mfa even on loopback.
        dev_only = trusted_jar.only('pp_device')
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        with mock.patch.object(ds.time, 'time', return_value=t_now):
            self.assertEqual(dh.call('POST', '/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), dev_only, client='127.0.0.1').status, 401)
            self.assertEqual(dh.call('POST', '/api/terms/policy', {'mode': 'off'},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), dev_only, client='192.0.2.10').status, 401)
            self.assertEqual(dh.call('POST', '/api/terms/policy', {'mode': 'local'},
                                     dh.page(), dev_only, client='127.0.0.1').status, 401)
            self.assertEqual(dh.call('POST', '/api/terms/policy', {'mode': 'off'},
                                     dh.page(), dev_only, client='127.0.0.1').status, 401)
            # Loopback LOCAL (no pp_session) cannot enable admin-mfa or downgrade active admin-mfa.
            self.assertEqual(dh.call('POST', '/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code},
                                     dh.page(), client='127.0.0.1').status, 401)
            self.assertEqual(dh.call('POST', '/api/terms/policy', {'mode': 'local'},
                                     dh.page(), client='127.0.0.1').status, 401)
            # Remote live admin session cannot switch to local (403 non-loopback).
            self.assertEqual(dh.call('POST', '/api/terms/policy', {'mode': 'local'},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), trusted_jar,
                                     client='192.0.2.10').status, 403)
            # Another admin's live session cannot enroll max as admin-mfa owner (403 owner-mismatch).
            _, other_jar = dh.login(user='other', password=PW2)
            self.assertEqual(dh.call('POST', '/api/terms/policy',
                                     {'mode': 'admin-mfa', 'owner': 'max', 'origin': MDNS_ORIGIN, 'code': code},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), other_jar).status, 403)

    def test_policy_post_local_enrollment_preserves_owner_pinning_and_loopback_rules(self):
        # Bug: HTTP local enrollment failing to preserve owner pinning, accepting non-loopback origins/non-admin owners,
        # allowing ambiguous loopback enrollment, or following a symlinked dashboard-term.json.
        self.assertIsNone(dh.cli_add('second', PW2, admin=True))
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        dh.edit_store(lambda st: st.update(noLoginHere=True))

        # With no policy file and two admins, omitting owner on loopback LOCAL fails with 409 owner-ambiguous.
        self.assertEqual(dh.post('/api/terms/policy', {'mode': 'local'}).status, 409)
        self.assertEqual(dh.post('/api/terms/policy', {'mode': 'local', 'owner': 'ana'}).status, 409)
        self.assertEqual(dh.post('/api/terms/policy', {'mode': 'local', 'owner': 'second', 'origin': MDNS_ORIGIN}).status, 400)
        self.assertEqual(dh.post('/api/terms/policy', {'mode': 'local', 'owner': 'second', 'origin': U + '/'}).status, 400)

        # Place a symlink at dashboard-term.json; HTTP local enrollment replaces it atomically without touching target.
        target = os.path.join(dh.T, 'symlink-target.json')
        dh.write(target, '{"sentinel":true}')
        os.symlink(target, ds.TERM_POLICY)
        r_pin = dh.post('/api/terms/policy', {'mode': 'local', 'owner': 'second', 'origin': U})
        self.assertEqual((r_pin.status, r_pin.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual((r_pin.json()['mode'], r_pin.json()['enrolled'], r_pin.json()['owner'], r_pin.json()['origin']),
                         ('local', True, 'second', U))
        self.assertFalse(os.path.islink(ds.TERM_POLICY), 'symlink must be replaced with a regular file')
        self.assertEqual(dh.read(target), '{"sentinel":true}', 'symlink target must never be modified')
        self.assertEqual(stat.S_IMODE(os.stat(ds.TERM_POLICY).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(ds.TERM_POLICY + '.lock').st_mode), 0o600)
        leftovers = [f for f in os.listdir(os.path.dirname(ds.TERM_POLICY)) if f.endswith('.tmp')]
        self.assertEqual(leftovers, [])

        # Subsequent loopback LOCAL update omitting owner preserves pinned owner "second".
        r_keep = dh.post('/api/terms/policy', {'mode': 'local'})
        self.assertEqual(r_keep.status, 200)
        self.assertEqual((r_keep.json()['owner'], r_keep.json()['origin']), ('second', None))
        self.assertEqual(ds.read_term_policy()['owner'], 'second')

        # Named admin session on loopback defaults to itself, and respects an explicit owner name.
        _, max_jar = dh.login(user='max', password=PW)
        r_max = dh.post('/api/terms/policy', {'mode': 'local'}, max_jar)
        self.assertEqual((r_max.status, r_max.json()['owner']), (200, 'max'))
        r_named = dh.post('/api/terms/policy', {'mode': 'local', 'owner': 'second'}, max_jar)
        self.assertEqual((r_named.status, r_named.json()['owner']), (200, 'second'))

    def test_policy_post_admin_mfa_requires_exact_origin_mfa_and_fresh_code(self):
        # Bug: admin-mfa HTTP enrollment accepting non-MFA admins, non-exact HTTPS origins, consuming a valid TOTP on
        # invalid origin, skipping the isolated 60s cooldown, mutating global LOCKED, or allowing TOTP replay.
        _, jar = dh.login(user='max', password=PW)
        # Admin without MFA configured -> 409.
        r_nomfa = dh.post('/api/terms/policy', {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': '123456'}, jar)
        self.assertEqual(r_nomfa.status, 409)

        secret, jar, _ = enable_mfa('max')
        code, t_en = next_totp('max', secret)
        with mock.patch.object(ds.time, 'time', return_value=t_en):
            # Non-exact/invalid origins fail 400 without consuming the valid TOTP code.
            for bad_origin in ('', 'http://board.example.com:8443', 'https://board.example.com/',
                               'https://board.example.com:443', 'https://BOARD.example.com',
                               'https://board.example.com/term', 'https://user@board.example.com'):
                r_bad = dh.post('/api/terms/policy', {'mode': 'admin-mfa', 'origin': bad_origin, 'code': code}, jar)
                self.assertEqual(r_bad.status, 400, f'should refuse origin {bad_origin!r}')
            # Empty code -> 401; malformed code -> 400.
            self.assertEqual(dh.post('/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': ''}, jar).status, 401)
            self.assertEqual(dh.post('/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': '123456\n'}, jar).status, 400)
            # Valid exact origin + fresh code succeeds (proving earlier refusals did not consume code).
            r_ok = dh.post('/api/terms/policy', {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code}, jar)
            self.assertEqual((r_ok.status, r_ok.headers.get('Cache-Control')), (200, 'no-store'))
            self.assertEqual((r_ok.json()['mode'], r_ok.json()['enrolled'], r_ok.json()['owner'], r_ok.json()['origin']),
                             ('admin-mfa', True, 'max', MDNS_ORIGIN))
            self.assertEqual(stat.S_IMODE(os.stat(ds.TERM_POLICY).st_mode), 0o600)
            pol = ds.read_term_policy()
            self.assertEqual((pol['mode'], pol['owner'], pol['origin']), ('admin-mfa', 'max', MDNS_ORIGIN))
            # Replaying the exact same TOTP code immediately fails 401 (mfa_passes persisted totpStep under store lock).
            self.assertEqual(dh.post('/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code}, jar).status, 401)

        # Isolated 60s per-user cooldown applies to wrong codes on POST /api/terms/policy without touching FAILS/LOCKED.
        ds.FAILS.clear()
        ds.LOCKED[0] = 0.0
        ds.TERM_MFA_FAILS.clear()
        code2, t_lock = next_totp('max', secret, now=t_en + 30)
        wrong = '000000' if code2 != '000000' else '111111'
        with mock.patch.object(ds.time, 'time', return_value=t_lock):
            for _ in range(ds.LOCK_AFTER):
                self.assertEqual(dh.post('/api/terms/policy',
                                         {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': wrong}, jar).status, 401)
            self.assertEqual((ds.FAILS, ds.LOCKED[0]), ([], 0.0))
            self.assertEqual(dh.post('/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code2}, jar).status, 429)
            self.assertEqual(dh.login(password=PW, user='max')[0].status, 202)
        # Cooldown lifts after 60 seconds and does not leave a 15-minute lockout.
        code3, t_after = next_totp('max', secret, now=t_lock + 60)
        with mock.patch.object(ds.time, 'time', return_value=t_after):
            self.assertEqual(dh.post('/api/terms/policy',
                                     {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code3}, jar).status, 200)

    def test_policy_post_revokes_grants_tickets_clears_cache_and_audits_without_secrets(self):
        # Bug: mode changes or disable leaving TERM_GRANTS/TERM_TICKETS active, leaving stale TERM_POLICY_CACHE,
        # omitting audit rows, leaking secrets, or breaking CLI enrollment.
        secret, jar, _ = enable_mfa('max')
        code_loc, t_login = next_totp('max', secret)
        with mock.patch.object(ds.time, 'time', return_value=t_login):
            self.assertEqual(unlock_local(jar, code=code_loc).status, 200)
            local_saved = dh.Jar(jar)
            local_ticket = dh.post('/api/terms/ticket', {'sessionId': 'sess-local'}, jar).json()['ticket']

        # Switch local -> admin-mfa: clears cache and revokes local WS ticket immediately.
        code1, t1 = next_totp('max', secret, now=t_login + 30)
        with mock.patch.object(ds.time, 'time', return_value=t1):
            r_mfa = dh.post('/api/terms/policy', {'mode': 'admin-mfa', 'origin': MDNS_ORIGIN, 'code': code1}, jar, save=jar)
        self.assertEqual((r_mfa.status, r_mfa.json()['revoked']), (200, True))
        self.assertIn('max-age=0', r_mfa.headers.get('Set-Cookie', '').lower())
        self.assertEqual((ds.TERM_GRANTS, ds.TERM_TICKETS), ({}, {}))
        self.assertIsNone(ds.term_check_grant(local_saved.header(), peer_ip='127.0.0.1', host=H,
                                              server_port=PORT, origin=U, now=t1 + 1))
        self.assertIsNone(ds.term_consume_ticket(local_ticket, session_id='sess-local', origin=U,
                                                 peer_ip='127.0.0.1', host=H, server_port=PORT, now=t1 + 1))
        self.assertEqual(ds.read_term_policy()['mode'], 'admin-mfa')

        # Unlock in admin-mfa, issue WS ticket, then disable via POST /api/terms/policy {"mode": "off"}.
        code2, t2 = next_totp('max', secret, now=t1 + 30)
        with mock.patch.object(ds.time, 'time', return_value=t2):
            self.assertEqual(dh.call('POST', '/api/terms/unlock', {'code': code2},
                                     dh.page(origin=MDNS_ORIGIN, host=MDNS_HOST), jar, jar).status, 200)
            mfa_ticket = dh.post('/api/terms/ticket', {'sessionId': 'sess-mfa'}, jar,
                                 origin=MDNS_ORIGIN, host=MDNS_HOST).json()['ticket']
            r_off = dh.post('/api/terms/policy', {'mode': 'off'}, jar,
                            origin=MDNS_ORIGIN, host=MDNS_HOST, save=jar)
        self.assertEqual((r_off.status, r_off.json()['mode'], r_off.json()['revoked']), (200, 'off', True))
        self.assertEqual((ds.TERM_GRANTS, ds.TERM_TICKETS), ({}, {}))
        self.assertIsNone(ds.term_consume_ticket(mfa_ticket, session_id='sess-mfa', origin=MDNS_ORIGIN,
                                                 peer_ip='127.0.0.1', host=MDNS_HOST, server_port=PORT, now=t2 + 1))
        self.assertEqual(dh.get('/api/terms', jar).json(), {'mode': 'off', 'enrolled': False, 'unlocked': False})
        self.assertEqual(stat.S_IMODE(os.stat(ds.TERM_POLICY).st_mode), 0o600)

        # CLI enrollment still works identically after HTTP updates.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        self.assertEqual(ds.read_term_policy()['mode'], 'local')

        # Audit records term-policy actions without leaking secrets.
        rows = [r for r in audit_rows() if r['action'] == 'term-policy']
        modes = {(r['result'], r.get('mode'), r.get('prevMode')) for r in rows}
        self.assertIn(('ok', 'admin-mfa', 'local'), modes)
        self.assertIn(('ok', 'off', 'admin-mfa'), modes)
        raw = dh.read(AU) + dh.LOG.getvalue()
        for val in (PW, secret, code1, code2, local_ticket, mfa_ticket, jar['pp_session']):
            self.assertNotIn(val, raw, 'secret leaked into audit log or stderr')

    def test_ws_ticket_expiry_judged_at_validation_time(self):
        # Bug (E1, E2): deferred consume re-checked expiry after slow session/slot checks, and
        # term_issue_ticket's sweep (or a concurrent replay after exp) deleted the waiting ticket.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        sid = 'ct-0123456789ab'
        tk = dh.post('/api/terms/ticket', {'sessionId': sid}, jar)
        self.assertEqual(tk.status, 200)
        tok = tk.json()['ticket']

        base_t = time.time()
        clock = [base_t]
        sent = []
        replies = []

        class _FakeConn:
            def settimeout(self, _timeout):
                pass

            def sendall(self, data):
                sent.append(bytes(data))

            def setblocking(self, _flag):
                pass

            def setsockopt(self, _level, _optname, _value):
                pass

        def _slow_check(*_args, **_kwargs):
            clock[0] = base_t + ds.TERM_TICKET_TTL + 1
            # Trigger term_issue_ticket's expiry sweep while this upgrade is still in flight.
            other_tk = dh.post('/api/terms/ticket', {'sessionId': 'ct-abcdef012345'}, jar)
            self.assertEqual(other_tk.status, 200)
            # Neither an unexpired nor an expired replay may claim or delete the held ticket.
            for replay_t in (base_t, clock[0]):
                self.assertIsNone(ds.term_consume_ticket(
                    tok, session_id=sid, origin=U, peer_ip='127.0.0.1',
                    host=H, server_port=PORT, cookies=jar.header(), now=replay_t,
                ))
            return True, ['true']

        hdrs = email.message.Message()
        for k, v in (
            ('Host', H),
            ('Origin', U),
            ('Cookie', jar.header()),
            ('Upgrade', 'websocket'),
            ('Connection', 'Upgrade'),
            ('Sec-WebSocket-Version', '13'),
            ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
            ('Sec-WebSocket-Protocol', f'conveyor-term-v1, conveyor-ticket-{tok}'),
        ):
            hdrs[k] = v
        h = ds.Handler.__new__(ds.Handler)
        h.server = dh.SERVER
        h.client_address = ('127.0.0.1', 50000)
        h.path = f'/ws/term/{sid}'
        h.headers = hdrs
        h.connection = _FakeConn()
        h.rfile = mock.Mock(read1=mock.Mock(return_value=b''))
        h.reply = lambda status, body, _hdrs=None: replies.append((status, body))
        h._term_audit = lambda *_args, **_kwargs: None

        with mock.patch.object(ds.time, 'time', side_effect=lambda: clock[0]), \
                mock.patch.object(ds, '_term_ws_check_session', side_effect=_slow_check), \
                mock.patch.object(ds, '_term_spawn_attach', return_value=(-1, None)), \
                mock.patch.object(ds, '_term_ws_pump', return_value='client-close'):
            ds.term_ws_serve(h, f'/ws/term/{sid}', 'max', ds.read_store(), ds.term_wsproto())

        self.assertEqual(replies, [], f'unexpected error reply after valid ticket: {replies}')
        self.assertEqual(len(sent), 1)
        self.assertTrue(sent[0].startswith(b'HTTP/1.1 101 '), sent[0][:80])
        self.assertIsNone(ds.term_consume_ticket(
            tok, session_id=sid, origin=U, peer_ip='127.0.0.1',
            host=H, server_port=PORT, cookies=jar.header(), now=base_t,
        ))

    def test_ws_serve_enables_tcp_nodelay_and_tolerates_oserror(self):
        # Bug (#3831): term_ws_serve() never enabled TCP_NODELAY on upgraded terminal WebSocket sockets,
        # risking Nagle + delayed-ACK stalls; non-TCP sockets raising OSError must still proceed.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(unlock_local(jar).status, 200)
        sid = 'ct-0123456789ab'

        def _run_upgrade(conn):
            tk = dh.post('/api/terms/ticket', {'sessionId': sid}, jar)
            self.assertEqual(tk.status, 200)
            tok = tk.json()['ticket']
            hdrs = email.message.Message()
            for k, v in (
                ('Host', H),
                ('Origin', U),
                ('Cookie', jar.header()),
                ('Upgrade', 'websocket'),
                ('Connection', 'Upgrade'),
                ('Sec-WebSocket-Version', '13'),
                ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
                ('Sec-WebSocket-Protocol', f'conveyor-term-v1, conveyor-ticket-{tok}'),
            ):
                hdrs[k] = v
            replies, audits = [], []
            h = ds.Handler.__new__(ds.Handler)
            h.server = dh.SERVER
            h.client_address = ('127.0.0.1', 50000)
            h.path = f'/ws/term/{sid}'
            h.headers = hdrs
            h.connection = conn
            h.rfile = mock.Mock(read1=mock.Mock(return_value=b''))
            h.reply = lambda status, body, _hdrs=None: replies.append((status, body))
            h._term_audit = lambda action, *args, **kw: audits.append((action, kw))
            m_pump = mock.Mock(return_value='client-close')
            with mock.patch.object(ds, '_term_ws_check_session', return_value=(True, ['true'])), \
                    mock.patch.object(ds, '_term_spawn_attach', return_value=(-1, None)), \
                    mock.patch.object(ds, '_term_ws_pump', m_pump):
                ds.term_ws_serve(h, f'/ws/term/{sid}', 'max', ds.read_store(), ds.term_wsproto())
            return replies, audits, m_pump.call_count

        class _Conn:
            def __init__(self, *, sockopt_err=None, send_err=None):
                self.calls = []
                self._sockopt_err = sockopt_err
                self._send_err = send_err

            def settimeout(self, _timeout):
                pass

            def sendall(self, _data):
                self.calls.append(('sendall',))
                if self._send_err is not None:
                    raise self._send_err

            def setblocking(self, _flag):
                pass

            def setsockopt(self, level, optname, value):
                self.calls.append(('setsockopt', level, optname, value))
                if self._sockopt_err is not None:
                    raise self._sockopt_err

        # Upgraded TCP socket gets TCP_NODELAY enabled strictly after HTTP 101 send.
        tcp_conn = _Conn()
        replies, audits, pump_calls = _run_upgrade(tcp_conn)
        self.assertEqual(replies, [])
        self.assertEqual(pump_calls, 1)
        self.assertEqual(tcp_conn.calls, [('sendall',), ('setsockopt', socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)])
        self.assertNotIn('handshake-send-failed', [kw.get('reason') for _, kw in audits])

        # Non-TCP sockets (e.g. Unix socketpairs) raising OSError on TCP_NODELAY still proceed.
        unix_conn = _Conn(sockopt_err=OSError(errno.ENOPROTOOPT, 'non-TCP socket'))
        replies, audits, pump_calls = _run_upgrade(unix_conn)
        self.assertEqual(replies, [])
        self.assertEqual(pump_calls, 1)
        self.assertEqual(unix_conn.calls, [('sendall',), ('setsockopt', socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)])
        self.assertNotIn('handshake-send-failed', [kw.get('reason') for _, kw in audits])

        # Failed handshake send returns handshake-send-failed without calling setsockopt.
        broken_conn = _Conn(send_err=OSError(errno.EPIPE, 'broken pipe'))
        replies, audits, pump_calls = _run_upgrade(broken_conn)
        self.assertEqual(replies, [])
        self.assertEqual(pump_calls, 0)
        self.assertEqual(broken_conn.calls, [('sendall',)])
        self.assertIn('handshake-send-failed', [kw.get('reason') for _, kw in audits])

    def _post_image(self, sid, body, ctype, jar, *, origin=U, host=H):
        headers = [('Host', host), ('Content-Type', ctype)] + ([('Origin', origin)] if origin else [])
        return dh.call('POST', f'/api/terms/{sid}/image', body, headers, jar)

    def test_image_upload_saves_private_file_and_returns_path(self):
        # Bug (#3835, D3): POST /api/terms/<id>/image failed to save PNG bytes under conveyor-term-images/<id>/
        # with mode 0600 or return its absolute path.
        _, jar = dh.login()
        sid = 'ct-img001'
        png = b'\x89PNG\r\n\x1a\nfake-png-bytes'
        sessions = [{'id': sid, 'kind': 'shell-local', 'repo': 'api', 'owner': 'max', 'dead': False}]
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                    mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
                r = self._post_image(sid, png, 'image/png', jar)
            self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'))
            path = r.json()['path']
            expected_dir = os.path.join(tmp, 'conveyor-term-images', sid)
            self.assertEqual(os.path.dirname(path), expected_dir)
            self.assertTrue(path.endswith('.png'))
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(tmp, 'conveyor-term-images')).st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(os.stat(expected_dir).st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600)
            with open(path, 'rb') as f:
                self.assertEqual(f.read(), png)

    def test_image_upload_refuses_oversize_wrong_type_remote_and_unauth(self):
        # Bug (#3835, D4; #4549 D6): POST /api/terms/<id>/image accepted >25 MiB bodies, non-image Content-Type, remote
        # shell-host sessions, or unauthenticated/non-admin callers.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        _, jar = dh.login()
        _, ana = dh.login(user='ana', password=PW2)
        local_sid = 'ct-img002'
        sessions = [{'id': local_sid, 'kind': 'shell-local', 'repo': 'api', 'owner': 'max', 'dead': False}]
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
            self.assertEqual(self._post_image(local_sid, b'png', 'image/png', None).status, 401)
            self.assertEqual(self._post_image(local_sid, b'png', 'image/png', ana).status, 403)
            self.assertEqual(self._post_image(local_sid, b'png', 'image/png', jar, origin=None).status, 403)
            r_big = self._post_image(local_sid, b'x' * (ds.TERM_IMAGE_BODY + 1), 'image/png', jar)
            self.assertEqual(r_big.status, 413)
            self.assertIn('25 MiB', r_big.text)
            r_type = self._post_image(local_sid, b'hello', 'text/plain', jar)
            self.assertEqual(r_type.status, 415)
            r_host = self._post_image('host-ct-remote1', b'png', 'image/png', jar)
            self.assertEqual(r_host.status, 409)
            self.assertEqual(r_host.text, 'Image paste works in sessions on this machine only.')
            self.assertFalse(os.path.exists(os.path.join(tmp, 'conveyor-term-images')))

    def test_image_upload_prunes_files_older_than_24_hours(self):
        # Bug (#3835, D5): stale files older than 24 hours in conveyor-term-images were left behind on upload.
        _, jar = dh.login()
        sid = 'ct-img003'
        sessions = [{'id': sid, 'kind': 'shell-local', 'repo': 'api', 'owner': 'max', 'dead': False}]
        with tempfile.TemporaryDirectory() as tmp:
            old_dir = os.path.join(tmp, 'conveyor-term-images', 'ct-old')
            os.makedirs(old_dir, mode=0o700)
            old_file = os.path.join(old_dir, '20260101T000000Z-1.png')
            fresh_file = os.path.join(old_dir, 'fresh.png')
            for fp in (old_file, fresh_file):
                with open(fp, 'wb') as f:
                    f.write(b'old')
            now = time.time()
            os.utime(old_file, (now - 86401, now - 86401))
            os.utime(fresh_file, (now - 3600, now - 3600))
            with mock.patch.object(tempfile, 'gettempdir', return_value=tmp), \
                    mock.patch.object(ds, 'term_list_sessions', return_value=sessions):
                r = self._post_image(sid, b'new-png', 'image/png', jar)
            self.assertEqual(r.status, 200)
            self.assertFalse(os.path.exists(old_file))
            self.assertTrue(os.path.exists(fresh_file))
            self.assertTrue(os.path.exists(r.json()['path']))


if __name__ == '__main__':
    unittest.main()
