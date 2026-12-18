# SPDX-License-Identifier: Apache-2.0
"""Terminal policy defaults, enrollment, MFA-aware pinning, pp_term cookie parsing, and 15 m / 8 h unlock grants
(dashboard_server_term_policy.py, dashboard_server_term_grants.py, dashboard_server_term.py, and
dashboard_server_auth.py) tested through dashboard_server.py in-process."""
import errno
import json
import os
import stat
import subprocess
import sys
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import AU, PORT, PW, H, U, ds, enable_mfa, next_totp, pyotp

PW2 = 'ana horse battery'
REMOTE_ORIGIN = 'https://board.example.com:8443'
REMOTE_HOST = 'board.example.com:8443'


def term_policy_path():
    return ds.TERM_POLICY


class TerminalPolicyAndPinning(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def test_fresh_install_defaults_to_local_on_loopback_and_ignores_host_config(self):
        # Bug: missing dashboard-term.json defaulting to off instead of loopback-only local, honoring host.json keys,
        # allowing non-loopback unlock before admin-mfa enrollment, or ignoring explicit mode "off".
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildhost',
            'terminals': {'mode': 'admin-mfa', 'enabled': True, 'owner': 'evil', 'origin': REMOTE_ORIGIN},
            'records': [{'repo': 'sample'}],
        }))
        self.assertFalse(os.path.exists(term_policy_path()))
        self.assertIs(ds.read_term_policy(), ds.TERM_DEFAULT_POLICY)
        state = ds.term_policy_state()
        self.assertEqual(
            (state['enabled'], state['mode'], state['default'], state['owner'], state['origin'], state['reason']),
            (True, 'local', True, 'max', None, None),
        )
        # Non-loopback peer, non-loopback Host, and wrong port are still refused before admin-mfa enrollment.
        for peer, host, origin, label in (
            ('192.0.2.10', H, U, 'non-loopback peer'),
            ('127.0.0.1', REMOTE_HOST, REMOTE_ORIGIN, 'non-loopback host'),
            ('127.0.0.1', '127.0.0.1:9999', 'https://127.0.0.1:9999', 'wrong port'),
        ):
            with self.assertRaises(ds.Refused, msg=label) as ctx:
                ds.term_unlock(peer_ip=peer, host=host, server_port=PORT, origin=origin, password=PW)
            self.assertEqual(ctx.exception.code, 403, label)
        # Loopback unlock works out of the box with the sole passworded admin's password.
        t0 = time.time()
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password='wrong password', now=t0)
        self.assertEqual(ctx.exception.code, 401)
        grant = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0)
        hdr = f"pp_term={grant['token']}"
        self.assertIsNotNone(ds.term_check_grant(hdr, peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 1))
        self.assertIsNone(ds.term_check_grant(hdr, peer_ip='192.0.2.10', host=H, server_port=PORT, origin=U, now=t0 + 1))

        # Explicit mode "off" disables terminals, evicts active grants, and refuses unlock until re-enabled via CLI.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        self.assertEqual(ds.read_term_policy()['mode'], 'off')
        off_state = ds.term_policy_state()
        self.assertEqual((off_state['enabled'], off_state['mode'], off_state['reason']), (False, 'off', 'off'))
        self.assertIsNone(ds.term_check_grant(hdr, peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 2))
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0 + 2)
        self.assertEqual(ctx.exception.code, 403)

    def test_absent_policy_fails_closed_with_zero_or_multiple_admins(self):
        # Bug: absent dashboard-term.json picking an arbitrary admin when multiple admins exist or enabling with none.
        self.assertIsNone(dh.cli_add('second', PW2, admin=True))
        amb = ds.term_policy_state()
        self.assertEqual((amb['enabled'], amb['mode'], amb['reason']), (False, 'off', 'owner-ambiguous'))
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW)
        self.assertEqual(ctx.exception.code, 403)
        empty = ds.term_policy_state(store={'users': {}})
        self.assertEqual((empty['enabled'], empty['mode'], empty['reason']), (False, 'off', 'owner-missing'))

    def test_symlink_non_regular_unreadable_or_corrupt_policy_fails_closed_to_off(self):
        # Bug: symlinked, non-regular, unreadable (non-ENOENT), malformed, or incomplete dashboard-term.json files
        # falling back to default local or bypassing private 0600 policy storage.
        target = os.path.join(dh.T, 'fake-term.json')
        dh.write(target, json.dumps({'mode': 'local', 'owner': 'max', 'epoch': dh.store()['users']['max']['epoch'],
                                     'mfaDigest': ds.term_mfa_digest(dh.store()['users']['max']), 'origin': None}))
        os.symlink(target, term_policy_path())
        self.assertEqual(ds.read_term_policy(), {'mode': 'off'})
        self.assertFalse(ds.term_policy_state()['enabled'])
        os.unlink(term_policy_path())
        # Non-regular file (directory).
        os.mkdir(term_policy_path())
        self.assertEqual(ds.read_term_policy(), {'mode': 'off'})
        self.assertFalse(ds.term_policy_state()['enabled'])
        os.rmdir(term_policy_path())
        # Malformed JSON.
        dh.write(term_policy_path(), '{not valid json', mode=0o600)
        self.assertEqual(ds.read_term_policy(), {'mode': 'off'})
        self.assertFalse(ds.term_policy_state()['enabled'])
        # Explicit incomplete {"mode": "local"} (even with "default": true) must never match TERM_DEFAULT_POLICY.
        for bad_pol in ({'mode': 'local'}, {'mode': 'local', 'default': True}):
            dh.write(term_policy_path(), json.dumps(bad_pol), mode=0o600)
            st = ds.term_policy_state()
            self.assertEqual((st['enabled'], st['mode'], st['reason']), (False, 'off', 'invalid-policy'))
        # Non-ENOENT OSError on open (e.g. EACCES, mocked so the check holds even as root) fails closed to off.
        ds.TERM_POLICY_CACHE[:] = [None, None]
        with mock.patch.object(ds.os, 'open', side_effect=OSError(errno.EACCES, 'permission denied')) as mock_open:
            self.assertEqual(ds.read_term_policy(), {'mode': 'off'})
            self.assertFalse(ds.term_policy_state()['enabled'])
            self.assertTrue(mock_open.called)

    def test_cli_enrollment_writes_0600_policy_and_rejects_bad_args(self):
        # Bug: CLI enrollment writing world-readable policy files, leaking secrets, or accepting invalid owners/origins.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        # Reject non-admin, unknown user, missing owner, missing/non-HTTPS/malformed origins, and non-loopback local origin.
        bad_invocations = [
            [],
            ['bogus'],
            ['off', '--owner', 'max'],
            ['local'],
            ['local', '--owner', 'ghost'],
            ['local', '--owner', 'ana'],
            ['local', '--owner', 'max', '--origin', REMOTE_ORIGIN],
            ['local', '--owner', 'max', '--origin', 'http://127.0.0.1:8443'],
            ['local', '--owner', 'max', '--extra', '1'],
            ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN],  # max has no MFA yet
        ]
        for argv in bad_invocations:
            self.assertIsNotNone(dh.quiet(ds.cli_terminals, argv), f'should refuse CLI args: {argv!r}')
        self.assertFalse(os.path.exists(term_policy_path()), 'refused enrollments must not create dashboard-term.json')

        # Enroll local via CLI.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        self.assertEqual(stat.S_IMODE(os.stat(term_policy_path()).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(term_policy_path() + '.lock').st_mode), 0o600)
        leftovers = [f for f in os.listdir(os.path.dirname(term_policy_path())) if f.endswith('.tmp')]
        self.assertEqual(leftovers, [], 'atomic temp+rename must leave no .tmp files')
        pol = ds.read_term_policy()
        self.assertEqual((pol['mode'], pol['owner'], pol['epoch'], pol['origin']),
                         ('local', 'max', dh.store()['users']['max']['epoch'], None))
        self.assertEqual(pol['mfaDigest'], ds.term_mfa_digest(dh.store()['users']['max']))
        self.assertTrue(ds.term_policy_state()['enabled'])

        # Enable MFA on max and verify admin-mfa origin allowlist rejections + success.
        secret, _, _ = enable_mfa('max')
        for bad_origin in ('', 'http://board.example.com:8443', 'https://board.example.com/', 'https://board.example.com/term',
                           'https://user@board.example.com', 'https://board.example.com:0', 'https://board.example.com:08443',
                           'https://*.example.com', 'https://board.example.com?x=1'):
            argv = ['admin-mfa', '--owner', 'max'] + (['--origin', bad_origin] if bad_origin else [])
            self.assertIsNotNone(dh.quiet(ds.cli_terminals, argv), f'should refuse origin {bad_origin!r}')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        self.assertEqual(stat.S_IMODE(os.stat(term_policy_path()).st_mode), 0o600)
        pol = ds.read_term_policy()
        self.assertEqual((pol['mode'], pol['owner'], pol['origin']), ('admin-mfa', 'max', REMOTE_ORIGIN))
        # Neither raw TOTP secret nor password appears in dashboard-term.json or audit log.
        raw_files = dh.read(term_policy_path()) + dh.read(AU)
        self.assertNotIn(secret, raw_files)
        self.assertNotIn(PW, raw_files)

        # CLI `terminals off` disables enrollment and keeps 0600 permissions.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        self.assertEqual(stat.S_IMODE(os.stat(term_policy_path()).st_mode), 0o600)
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['mode']), (False, 'off'))

    def test_mfa_removal_and_replacement_invalidate_enrollment_without_epoch_bump(self):
        # Bug: removing or replacing MFA does not bump user epoch, which would leave stale terminal enrollment active.
        secret1, jar, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        epoch_before = dh.store()['users']['max']['epoch']
        code1, t1 = next_totp('max', secret1)
        unlocked = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=code1, now=t1)
        term_jar = dh.Jar({**jar, 'pp_term': unlocked['token']})
        self.assertIsNotNone(ds.term_check_grant(term_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN, now=t1))

        # MFA removal via /me mfa-off leaves epoch unchanged yet immediately invalidates enrollment and grant.
        r = dh.post('/me', {'action': 'mfa-off', 'as': dh.as_of(jar)}, jar)
        self.assertEqual(r.status, 200)
        self.assertEqual(dh.store()['users']['max']['epoch'], epoch_before, 'mfa-off does not bump epoch')
        state = ds.term_policy_state()
        self.assertEqual((state['enabled'], state['reason']), (False, 'mfa-changed'))
        self.assertIsNone(ds.term_check_grant(term_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN, now=t1 + 1))

        # Re-enable MFA, re-enroll, unlock, then replace MFA via re-enroll (mfa-setup + mfa-on).
        secret2, jar2, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        epoch_before = dh.store()['users']['max']['epoch']
        code2, t2 = next_totp('max', secret2, now=t1 + 60)
        unlocked2 = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar2.header(), code=code2, now=t2)
        term_jar2 = dh.Jar({**jar2, 'pp_term': unlocked2['token']})

        # Starting mfa-setup without verifying mfa-on keeps the active secret and enrollment intact.
        setup = dh.post('/me', {'action': 'mfa-setup', 'as': dh.as_of(jar2)}, jar2)
        self.assertEqual(setup.status, 200)
        secret3 = setup.json()['secret']
        self.assertTrue(ds.term_policy_state()['enabled'])
        self.assertIsNotNone(ds.term_check_grant(term_jar2.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN, now=t2 + 1))

        # Completing mfa-on replaces the TOTP secret without bumping epoch -> invalidates enrollment and grant.
        on = dh.post('/me', {'action': 'mfa-on', 'code': pyotp.TOTP(secret3).now(), 'as': dh.as_of(jar2)}, jar2)
        self.assertEqual(on.status, 200)
        self.assertEqual(dh.store()['users']['max']['epoch'], epoch_before, 'mfa-on re-enroll does not bump epoch')
        state = ds.term_policy_state()
        self.assertEqual((state['enabled'], state['reason']), (False, 'mfa-changed'))
        self.assertIsNone(ds.term_check_grant(term_jar2.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN, now=t2 + 2))
        with self.assertRaises(ds.Refused) as ctx:
            c3, t3 = next_totp('max', secret3, now=t2 + 60)
            ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar2.header(), code=c3, now=t3)
        self.assertEqual(ctx.exception.code, 403)

    def test_password_reset_role_demotion_and_mfa_addition_invalidate_local_enrollment(self):
        # Bug: password reset, role demotion, or adding MFA after local enrollment leaving stale enrollment valid.
        self.assertIsNone(dh.cli_add('second', PW2, admin=True))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        t0 = time.time()
        grant = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0)
        hdr = f"pp_term={grant['token']}"
        self.assertIsNotNone(ds.term_check_grant(hdr, peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 1))

        # Password change bumps epoch and invalidates enrollment and active grant.
        with dh.mock_ask('new correct password'):
            self.assertIsNone(dh.quiet(ds.cli_set_password, 'max'))
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['reason']), (False, 'epoch-changed'))
        self.assertIsNone(ds.term_check_grant(hdr, peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 2))

        # Re-enroll, then demote max to member -> invalidates enrollment.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        self.assertIsNone(dh.quiet(ds.cli_action, 'role', 'max', 'member'))
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['reason']), (False, 'owner-not-admin'))

        # Promote max back, re-enroll with MFA off, then turn MFA on (no epoch bump) -> invalidates enrollment.
        self.assertIsNone(dh.quiet(ds.cli_action, 'role', 'max', 'admin'))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        epoch_before = dh.store()['users']['max']['epoch']
        enable_mfa('max', password='new correct password')
        self.assertEqual(dh.store()['users']['max']['epoch'], epoch_before)
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['reason']), (False, 'mfa-changed'))

    def test_cli_subprocess_smoke(self):
        # Bug: dashboard_server.py __main__ CLI dispatch failing to route the terminals subcommand.
        server_py = os.path.join(dh.SCRIPTS, 'dashboard_server.py')
        res = subprocess.run([sys.executable, server_py, 'terminals', 'local', '--owner', 'max'],
                             capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, f'CLI failed: {res.stdout!r} {res.stderr!r}')
        self.assertIn('terminals enrolled: local', res.stdout)
        self.assertEqual(stat.S_IMODE(os.stat(term_policy_path()).st_mode), 0o600)
        self.assertEqual(ds.read_term_policy()['mode'], 'local')


class TerminalUnlockAndGrants(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def test_own_cookies_parses_pp_term_among_foreign_cookies(self):
        # Bug: own_cookies() omitting pp_term or dropping it when foreign apps send malformed cookies on the same host.
        header = 'x={"a":1}; sess=a b; pp_session=s1; pp_term=t1; pp_term=t2; pp_device=d1; pp_mfa=m1; y={"b":2}'
        self.assertEqual(ds.own_cookies(header),
                         {'pp_session': 's1', 'pp_term': 't1', 'pp_device': 'd1', 'pp_mfa': 'm1'})

    def test_local_unlock_requires_loopback_password_and_optional_mfa(self):
        # Bug: local terminal unlock accepting non-loopback peer/Host, skipping owner password under noLoginHere,
        # skipping TOTP when MFA is configured, or failing to share LOCKED throttling.
        # Turn noLoginHere ON to verify ordinary Board loopback stays unchanged while terminal unlock still requires password.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        self.assertEqual(dh.get('/me').json()['user'], ds.LOCAL, 'noLoginHere ordinary Board access stays unchanged')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))

        # Non-loopback peer, non-loopback Host, wrong port, and mismatched Origin are refused.
        for peer, host, origin, label in (
            ('192.0.2.10', H, U, 'non-loopback peer'),
            ('127.0.0.1', f'evil.example.com:{PORT}', f'https://evil.example.com:{PORT}', 'non-loopback host'),
            ('127.0.0.1', '127.0.0.1:9999', 'https://127.0.0.1:9999', 'wrong port'),
            ('127.0.0.1', H, 'https://evil.example.com:8443', 'wrong origin'),
            ('127.0.0.1', H, None, 'missing origin'),
        ):
            with self.assertRaises(ds.Refused, msg=label) as ctx:
                ds.term_unlock(peer_ip=peer, host=host, server_port=PORT, origin=origin, password=PW)
            self.assertEqual(ctx.exception.code, 403, label)

        # Wrong password refused with 401 and feeds shared LOCKED throttling.
        t0 = time.time()
        for _ in range(ds.LOCK_AFTER):
            with self.assertRaises(ds.Refused) as ctx:
                ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password='wrong password', now=t0)
            self.assertEqual(ctx.exception.code, 401)
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0 + 1)
        self.assertEqual(ctx.exception.code, 429, 'shared LOCKED must throttle terminal unlock')
        self.assertEqual(dh.login(password=PW, user='max')[0].status, 429, 'shared LOCKED also throttles Board login')

        # Reset lockout and verify IPv4, IPv6, IPv4-mapped IPv6, and localhost unlock with Secure; HttpOnly; SameSite=Strict.
        dh.restart()
        for peer, host, origin in (
            ('127.0.0.1', H, U),
            ('::1', f'[::1]:{PORT}', f'https://[::1]:{PORT}'),
            ('::ffff:127.0.0.1', f'localhost:{PORT}', f'https://localhost:{PORT}'),
        ):
            res = ds.term_unlock(peer_ip=peer, host=host, server_port=PORT, origin=origin, password=PW, now=t0)
            self.assertIn('HttpOnly', res['cookie'])
            self.assertIn('Secure', res['cookie'])
            self.assertIn('SameSite=Strict', res['cookie'])
            self.assertTrue(res['cookie'].startswith(f"pp_term={res['token']};"))
            # Grant check refuses non-loopback peer even with valid pp_term token.
            self.assertIsNone(ds.term_check_grant(f"pp_term={res['token']}", peer_ip='192.0.2.10', host=host,
                                                  server_port=PORT, origin=origin, now=t0 + 1))
            self.assertIsNotNone(ds.term_check_grant(f"pp_term={res['token']}", peer_ip=peer, host=host,
                                                     server_port=PORT, origin=origin, now=t0 + 1))

        # When owner has MFA configured, local unlock requires password + fresh TOTP (no replay).
        secret, _, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW)
        self.assertEqual(ctx.exception.code, 401, 'local with MFA must refuse password alone')
        code, t_mfa = next_totp('max', secret)
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, code='123456\n', now=t_mfa)
        self.assertEqual(ctx.exception.code, 400, 'malformed MFA code must be refused with 400 via shared mfa_code_ok')
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, code='000000', now=t_mfa)
        self.assertEqual(ctx.exception.code, 401, 'local with MFA must refuse wrong TOTP')
        ok = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, code=code, now=t_mfa)
        self.assertTrue(ok['token'])
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, code=code, now=t_mfa)
        self.assertEqual(ctx.exception.code, 401, 'replayed TOTP must be refused')

    def test_admin_mfa_refuses_pp_device_only_and_requires_session_fresh_totp_and_exact_origin(self):
        # Bug: admin-mfa accepting pp_device alone, noLoginHere loopback, another admin, replayed TOTP, or wrong Origin.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        self.assertIsNone(dh.cli_add('other', PW2, admin=True))
        secret, _, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))

        # Log in with trust=True so max has both pp_session and pp_device.
        r, trusted_jar = dh.login(trust=True, label='laptop', password=PW, user='max')
        self.assertEqual(r.status, 202)
        c_login, _ = next_totp('max', secret)
        self.assertEqual(dh.code_with(trusted_jar, c_login).status, 200)
        self.assertIn('pp_session', trusted_jar)
        self.assertIn('pp_device', trusted_jar)
        device_only = trusted_jar.only('pp_device')
        # Ordinary Board access still works with pp_device alone.
        self.assertEqual(dh.get('/index.html', device_only).status, 200, 'ordinary Board pp_device access stays unchanged')

        # 1. Refuses pp_device alone even with fresh TOTP and exact Origin.
        code1, t1 = next_totp('max', secret)
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=device_only.header(), code=code1, now=t1)
        self.assertEqual(ctx.exception.code, 401, 'admin-mfa must refuse pp_device-only auth')

        # 2. Refuses noLoginHere loopback with no pp_session.
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies='', code=code1, now=t1)
        self.assertEqual(ctx.exception.code, 401, 'admin-mfa must refuse noLoginHere without pp_session')

        # 3. Refuses another admin's live pp_session.
        _, other_jar = dh.login(password=PW2, user='other')
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=other_jar.header(), code=code1, now=t1)
        self.assertEqual(ctx.exception.code, 401, 'admin-mfa must refuse non-owner admin session')

        # 4. Refuses mismatched or missing Origin even with live owner pp_session + fresh TOTP.
        for bad_origin in (None, '', 'http://board.example.com:8443', 'https://board.example.com',
                           'https://board.example.com:8443/', 'https://evil.example.com:8443'):
            with self.assertRaises(ds.Refused, msg=f'origin={bad_origin!r}') as ctx:
                ds.term_unlock(origin=bad_origin, host=REMOTE_HOST, cookies=trusted_jar.header(), code=code1, now=t1)
            self.assertEqual(ctx.exception.code, 403, f'origin={bad_origin!r}')

        # 5. Succeeds with live owner pp_session + fresh TOTP + exact Origin (note code1 was not consumed by refusals).
        res = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=trusted_jar.header(), code=code1, now=t1)
        self.assertIn('SameSite=Strict', res['cookie'])
        self.assertIn('HttpOnly', res['cookie'])
        self.assertIn('Secure', res['cookie'])

        # 6. Replayed TOTP is refused.
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=trusted_jar.header(), code=code1, now=t1)
        self.assertEqual(ctx.exception.code, 401, 'admin-mfa must refuse replayed TOTP')

        # 7. Grant validation requires matching live pp_session + exact Origin (never pp_device alone).
        with_session = dh.Jar({'pp_session': trusted_jar['pp_session'], 'pp_term': res['token']})
        with_device = dh.Jar({'pp_device': trusted_jar['pp_device'], 'pp_term': res['token']})
        self.assertIsNotNone(ds.term_check_grant(with_session.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                                 require_origin=True, now=t1 + 1))
        self.assertIsNone(ds.term_check_grant(with_device.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                              require_origin=True, now=t1 + 1))
        self.assertIsNone(ds.term_check_grant(with_session.header(), host=REMOTE_HOST, origin='https://other.example.com:8443',
                                              require_origin=True, now=t1 + 1))

        # 8. Logout invalidates the admin-mfa pp_term grant immediately.
        self.assertEqual(dh.post('/logout', {}, trusted_jar).status, 200)
        self.assertIsNone(ds.term_check_grant(with_session.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                              require_origin=True, now=t1 + 2))

    def test_grant_expires_after_15m_inactivity_and_is_not_extended_by_output_or_checks(self):
        # Bug: background terminal output or non-input status checks extending the 15-minute inactivity TTL.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        t0 = time.time()
        res = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0)
        hdr = f"pp_term={res['token']}"
        kw = {'peer_ip': '127.0.0.1', 'host': H, 'server_port': PORT, 'origin': U}

        # Repeated non-input checks and background output (user_input=False) must NOT extend idleExp.
        for offset in (300, 600, 840, 899):
            g_check = ds.term_check_grant(hdr, now=t0 + offset, **kw)
            self.assertIsNotNone(g_check, f'should still be valid at +{offset}s')
            self.assertEqual(g_check['idleExp'], t0 + ds.TERM_IDLE_TTL)
            g_out = ds.term_touch_grant(hdr, user_input=False, now=t0 + offset, **kw)
            self.assertIsNotNone(g_out, f'output check should still see valid grant at +{offset}s')
            self.assertEqual(g_out['idleExp'], t0 + ds.TERM_IDLE_TTL, 'background output must never extend idleExp')

        # Exactly at 15 minutes (900 s), grant expires and genuine user input cannot revive it.
        self.assertIsNone(ds.term_check_grant(hdr, now=t0 + 900, **kw))
        self.assertIsNone(ds.term_touch_grant(hdr, user_input=True, now=t0 + 900, **kw))

    def test_genuine_user_input_extends_idle_ttl_up_to_8h_max_and_restart_clears_grants(self):
        # Bug: genuine user input failing to extend 15 m inactivity TTL, or extending past the 8 h absolute ceiling,
        # or grants surviving a server restart.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        t0 = time.time()
        res = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0)
        hdr = f"pp_term={res['token']}"
        kw = {'peer_ip': '127.0.0.1', 'host': H, 'server_port': PORT, 'origin': U}

        # User input every 10 minutes keeps grant alive past 15 m up to the 8-hour ceiling.
        t = t0
        while t + 600 < t0 + ds.TERM_MAX_TTL:
            t += 600
            g = ds.term_touch_grant(hdr, user_input=True, now=t, **kw)
            self.assertIsNotNone(g, f'active user input at +{int(t - t0)}s must keep grant alive')
            self.assertLessEqual(g['idleExp'], t0 + ds.TERM_MAX_TTL)

        # Input at 7 h 59 m 50 s caps idleExp at 8 h max (28800 s).
        g_near = ds.term_touch_grant(hdr, user_input=True, now=t0 + ds.TERM_MAX_TTL - 10, **kw)
        self.assertIsNotNone(g_near)
        self.assertEqual(g_near['idleExp'], t0 + ds.TERM_MAX_TTL)
        self.assertIsNotNone(ds.term_check_grant(hdr, now=t0 + ds.TERM_MAX_TTL - 1, **kw))
        # At 8 h exact, grant expires regardless of recent user input.
        self.assertIsNone(ds.term_check_grant(hdr, now=t0 + ds.TERM_MAX_TTL, **kw))

        # Server restart clears in-memory grants while preserving 0600 dashboard-term.json on disk.
        res2 = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0)
        hdr2 = f"pp_term={res2['token']}"
        self.assertIsNotNone(ds.term_check_grant(hdr2, now=t0 + 1, **kw))
        dh.restart()
        self.assertTrue(ds.term_policy_state()['enabled'])
        self.assertIsNone(ds.term_check_grant(hdr2, now=t0 + 2, **kw))

        # Explicit revoke clears grant and returns a max-age=0 clearing cookie.
        res3 = ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, password=PW, now=t0)
        hdr3 = f"pp_term={res3['token']}"
        clear_cookie = ds.term_revoke_grant(hdr3)
        self.assertIn('pp_term=;', clear_cookie)
        self.assertIn('max-age=0', clear_cookie)
        self.assertIsNone(ds.term_check_grant(hdr3, now=t0 + 1, **kw))


if __name__ == '__main__':
    unittest.main()
