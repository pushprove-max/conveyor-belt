# SPDX-License-Identifier: Apache-2.0
"""Terminal HTTP routes (/api/terms, /api/terms/unlock, /api/terms/lock, /api/terms/ticket), shared own_origin(),
single-use 15 s tickets, Terms-before-Plans MRO, RESTART_FILES tracking, and secret-free audit logging tested through
dashboard_server.py's Handler in-process."""
import json
import os
import subprocess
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


def unlock_local(jar, password=PW, code=None, *, host=H, origin=U, client='127.0.0.1'):
    body = {'password': password} if code is None else {'password': password, 'code': code}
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

    def test_get_terms_capability_only_before_unlock_and_refuses_metadata_without_grant(self):
        # Bug: GET /api/terms answering without auth, leaking sessions/targets before unlock, or extending idleExp.
        self.assertEqual(dh.get('/api/terms').status, 401, 'unauthenticated GET /api/terms must return 401')
        self.assertEqual(dh.get('/api/terms/unknown').status, 401, 'unauthenticated unknown sub-route must return 401')
        _, jar = dh.login()
        self.assertEqual(dh.get('/api/terms/unknown', jar).status, 404, 'authenticated unknown sub-route must return 404')

        # Default (absent dashboard-term.json): local on loopback, off on non-loopback; capability-only before unlock.
        r_def = dh.get('/api/terms', jar)
        self.assertEqual((r_def.status, r_def.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual(r_def.json(), {'mode': 'local', 'enrolled': True, 'unlocked': False})
        r_def_remote = dh.call('GET', '/api/terms', jar=jar, client='192.0.2.10')
        self.assertEqual(r_def_remote.json(), {'mode': 'off', 'enrolled': False, 'unlocked': False})
        r_def_host = dh.get('/api/terms', jar, headers=[('Host', MDNS_HOST)])
        self.assertEqual(r_def_host.json(), {'mode': 'off', 'enrolled': False, 'unlocked': False})

        # Explicit off mode: capability-only fields, no sessions or targets.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        r_off = dh.get('/api/terms', jar)
        self.assertEqual((r_off.status, r_off.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual(r_off.json(), {'mode': 'off', 'enrolled': False, 'unlocked': False})

        # Enrolled local mode before unlock: capability-only fields, never sessions/targets/owner.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        r_locked = dh.get('/api/terms', jar)
        self.assertEqual(r_locked.status, 200)
        self.assertEqual(r_locked.json(), {'mode': 'local', 'enrolled': True, 'unlocked': False})

        # Unlock via HTTP -> GET /api/terms returns sessions/targets and does NOT extend idleExp.
        t0 = time.time()
        with mock.patch.object(ds.time, 'time', return_value=t0):
            r_un = unlock_local(jar)
        self.assertEqual(r_un.status, 200)
        self.assertIn('pp_term', jar)
        self.assertNotIn(jar['pp_term'], r_un.text, 'raw pp_term cookie must never appear in JSON body')
        with mock.patch.object(ds.time, 'time', return_value=t0 + 300):
            r_open = dh.get('/api/terms', jar)
        self.assertEqual(r_open.status, 200)
        body = r_open.json()
        self.assertEqual((body['mode'], body['enrolled'], body['unlocked']), ('local', True, True))
        self.assertEqual((body['sessions'], body['targets']), ([], []))
        self.assertEqual(body['expiresAt'], ds.stamp(t0 + ds.TERM_IDLE_TTL), 'GET /api/terms must not extend idleExp')

        # Non-loopback peer, expired grant (at 15 m), or locked grant must refuse session metadata.
        with mock.patch.object(ds.time, 'time', return_value=t0 + 301):
            r_remote = dh.call('GET', '/api/terms', jar=jar, client='192.0.2.10')
        self.assertEqual(r_remote.json(), {'mode': 'local', 'enrolled': True, 'unlocked': False})
        with mock.patch.object(ds.time, 'time', return_value=t0 + ds.TERM_IDLE_TTL):
            r_exp = dh.get('/api/terms', jar)
        self.assertEqual(r_exp.json(), {'mode': 'local', 'enrolled': True, 'unlocked': False})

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
        # Bug: own_origin() and own_page() diverging or accepting DNS-rebindable hosts, wrong ports, or bad IPv6.
        for origin, host, port in (
            (U, H, PORT),
            (f'https://[::1]:{PORT}', f'[::1]:{PORT}', PORT),
            (f'https://localhost:{PORT}', f'localhost:{PORT}', PORT),
            (MDNS_ORIGIN, MDNS_HOST, PORT),
            ('https://mybox.local', 'mybox.local', 443),
            ('https://[::1]', '[::1]', 443),
        ):
            self.assertTrue(ds.own_origin_ok(origin, host, port), f'should accept {(origin, host, port)!r}')
        for origin, host, port in (
            (None, H, PORT),
            ('', H, PORT),
            (f'http://{H}', H, PORT),
            (f'https://evil.example.com:{PORT}', f'evil.example.com:{PORT}', PORT),
            (f'https://evil.example.com:{PORT}', H, PORT),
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

    def test_unlock_and_lock_enforce_own_page_owner_and_cookie_revocation(self):
        # Bug: unlock/lock bypassing own_page(), allowing non-owner local unlock, or leaving grants alive after lock.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, ana = dh.login(user='ana', password=PW2)
        self.assertEqual(unlock_local(ana).status, 403, 'non-owner member must not unlock local terminals')

        # noLoginHere loopback (LOCAL) can unlock with owner password; lock clears cookie and revokes grant.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        jar = dh.Jar()
        self.assertEqual(dh.post('/api/terms/unlock', {'password': PW}, jar, ctype='text/plain').status, 403)
        self.assertEqual(dh.post('/api/terms/unlock', {'password': PW, 'extra': '1'}, jar).status, 400)
        r = unlock_local(jar)
        self.assertEqual(r.status, 200)
        sc = r.headers.get('Set-Cookie', '')
        self.assertTrue('HttpOnly' in sc and 'Secure' in sc and 'SameSite=Strict' in sc, f'bad cookie: {sc!r}')
        saved_cookie = dh.Jar(jar)
        # Lock with empty body revokes grant and clears pp_term; second lock is idempotent.
        r_lock = dh.call('POST', '/api/terms/lock', b'', dh.page(), jar, jar)
        self.assertEqual((r_lock.status, r_lock.json()), (200, {'unlocked': False}))
        self.assertNotIn('pp_term', jar)
        self.assertIn('max-age=0', r_lock.headers.get('Set-Cookie', '').lower())
        self.assertEqual(dh.get('/api/terms', saved_cookie).json()['unlocked'], False, 'revoked pp_term must not work')
        self.assertEqual(dh.post('/api/terms/lock', {}, jar).status, 200, 'lock when already locked must stay 200')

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
            # Valid ticket issued with 15 s TTL and no idleExp extension.
            r_ok = dh.post('/api/terms/ticket', {'sessionId': 'term-1'}, jar, origin=MDNS_ORIGIN, host=MDNS_HOST)
            self.assertEqual((r_ok.status, r_ok.headers.get('Cache-Control')), (200, 'no-store'))
            data = r_ok.json()
            self.assertEqual((data['sessionId'], data['expiresIn']), ('term-1', 15))
            self.assertTrue(isinstance(data['ticket'], str) and len(data['ticket']) >= 32)
            g = ds.term_check_grant(jar.header(), host=MDNS_HOST, origin=MDNS_ORIGIN, now=t_un + 120)
            self.assertEqual(g['idleExp'], t_un + ds.TERM_IDLE_TTL, 'ticket issuance must not extend idleExp')
            # Logging out immediately invalidates the admin-mfa session, grant, and outstanding ticket.
            self.assertEqual(dh.post('/logout', {}, jar, origin=MDNS_ORIGIN, host=MDNS_HOST).status, 200)
            self.assertIsNone(ds.term_consume_ticket(data['ticket'], session_id='term-1', origin=MDNS_ORIGIN,
                                                     peer_ip='127.0.0.1', host=MDNS_HOST, server_port=PORT,
                                                     now=t_un + 121))

    def test_ticket_atomic_single_use_bindings_expiry_and_revocation(self):
        # Bug: ticket reusable across threads/calls, usable past 15 s, unbound to session/origin/peer/grant, or alive after lock.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        t0 = time.time()
        with mock.patch.object(ds.time, 'time', return_value=t0):
            self.assertEqual(unlock_local(jar).status, 200)
            tk1 = dh.post('/api/terms/ticket', {'sessionId': 'sess-a'}, jar).json()['ticket']
            tk_exp = dh.post('/api/terms/ticket', {'sessionId': 'sess-b'}, jar).json()['ticket']
            tk_race = dh.post('/api/terms/ticket', {'sessionId': 'sess-c'}, jar).json()['ticket']
            tk_lock = dh.post('/api/terms/ticket', {'sessionId': 'sess-d'}, jar).json()['ticket']

        # Wrong session_id, wrong origin, wrong peer_ip, and wrong pp_term cookie are all refused.
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-other', origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=MDNS_ORIGIN, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=U, peer_ip='192.0.2.9',
                                                 host=H, server_port=PORT, cookies=jar.header(), now=t0 + 1))
        self.assertIsNone(ds.term_consume_ticket(tk1, session_id='sess-a', origin=U, peer_ip='127.0.0.1',
                                                 host=H, server_port=PORT, cookies='pp_term=wrong', now=t0 + 1))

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

        # Locking immediately invalidates outstanding tickets for that grant.
        with mock.patch.object(ds.time, 'time', return_value=t0 + 3):
            self.assertEqual(dh.post('/api/terms/lock', {}, jar, save=jar).status, 200)
        self.assertIsNone(ds.term_consume_ticket(tk_lock, session_id='sess-d', origin=U, peer_ip='127.0.0.1',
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
    def test_terminal_page_routes_enforce_auth_keep_query_set_frame_none_and_keep_board_csp(self):
        # Bug: /terminal aliases missing auth/query preservation or frame-ancestors 'none', header leaking to Board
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
                self.assertEqual(redir.headers.get('Content-Security-Policy'), "frame-ancestors 'none'")

                plain = dh.get(url, jar)
                self.assertEqual(plain.status, 200)
                self.assertEqual(plain.body, page)
                self.assertEqual(plain.headers.get('Content-Security-Policy'), "frame-ancestors 'none'")

                gz = dh.get(url, jar, headers=accept)
                self.assertEqual(gz.status, 200)
                self.assertEqual(gz.headers.get('Content-Encoding'), 'gzip')
                self.assertEqual(gz.headers.get('Content-Security-Policy'), "frame-ancestors 'none'")
                self.assertEqual(gzip.decompress(gz.body), page)

                tag = gz.headers.get('ETag')
                self.assertTrue(tag)
                not_mod = dh.get(url, jar, headers=accept + [('If-None-Match', tag)])
                self.assertEqual(not_mod.status, 304)
                self.assertEqual(not_mod.headers.get('Content-Security-Policy'), "frame-ancestors 'none'")

        # Check asset auth and non-leak of frame-ancestors header onto other Board routes.
        for asset in ('/terminal.css', '/terminal.js'):
            self.assertEqual(dh.get(asset).status, 302, f'{asset} must require auth')
        board = dh.get('/index.html', jar)
        self.assertEqual(board.status, 200)
        self.assertIsNone(board.headers.get('Content-Security-Policy'))
        self.assertNotIn(b'wasm-unsafe-eval', board.body)
        self.assertIn(b"script-src 'self' 'wasm-unsafe-eval'", page)


if __name__ == '__main__':
    unittest.main()
