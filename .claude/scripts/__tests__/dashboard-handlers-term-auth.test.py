# SPDX-License-Identifier: Apache-2.0
"""Terminal policy defaults, enrollment, MFA-aware pinning, pp_term cookie parsing, Board-session local auth
(loopback + remote admin, no password prompt or 15 m / 8 h expiry), and opt-in admin-mfa unlock grants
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
        # Bug: missing dashboard-term.json defaulting to off instead of local, honoring host.json keys,
        # requiring a separate pp_term password on loopback, blocking remote admins, or ignoring explicit mode "off".
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'), json.dumps({
            'host': 'buildhost',
            'terminals': {'mode': 'admin-mfa', 'enabled': True, 'owner': 'evil', 'origin': REMOTE_ORIGIN},
            'records': [{'repo': 'sample'}],
        }))
        self.assertFalse(os.path.exists(term_policy_path()))
        self.assertIs(ds.read_term_policy(), ds.TERM_DEFAULT_POLICY)
        state = ds.term_policy_state()
        self.assertEqual(
            (state['enabled'], state['mode'], state['default'], state['owner'], state['origin'], state['mfaRequired'],
             state['reason']),
            (True, 'local', True, 'max', None, False, None),
        )
        # Wrong port and non-own-origin hosts are still refused; loopback noLoginHere needs no password/pp_term.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        for peer, host, origin, label in (
            ('192.0.2.10', H, U, 'non-loopback peer without session'),
            ('127.0.0.1', REMOTE_HOST, REMOTE_ORIGIN, 'non-own-origin host'),
            ('127.0.0.1', '127.0.0.1:9999', 'https://127.0.0.1:9999', 'wrong port'),
        ):
            self.assertIsNone(ds.term_check_grant('', peer_ip=peer, host=host, server_port=PORT, origin=origin), label)
        t0 = time.time()
        local_grant = ds.term_check_grant('', peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0)
        self.assertIsNotNone(local_grant)
        self.assertEqual((local_grant['user'], local_grant['mode']), (ds.LOCAL, 'local'))
        # No 15m/8h expiry on local access.
        self.assertIsNotNone(ds.term_check_grant('', peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U,
                                                now=t0 + 24 * 3600))
        # Remote authenticated Board admin works without TOTP or pinned --origin, following the Board session TTL.
        _, admin_jar = dh.login(password=PW, user='max')
        remote_host = f'192.0.2.5:{PORT}'
        remote_origin = f'https://{remote_host}'
        remote_grant = ds.term_check_grant(admin_jar.header(), peer_ip='192.0.2.10', host=remote_host,
                                           server_port=PORT, origin=remote_origin, now=t0 + 10 * 3600)
        self.assertIsNotNone(remote_grant)
        self.assertEqual((remote_grant['user'], remote_grant['mode']), ('max', 'local'))
        self.assertIsNone(ds.term_check_grant(admin_jar.header(), peer_ip='192.0.2.10', host=remote_host,
                                              server_port=PORT, origin=remote_origin, now=t0 + ds.SESSION_TTL + 1))

        # Explicit mode "off" disables terminals and refuses access until re-enabled via CLI.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        self.assertEqual(ds.read_term_policy()['mode'], 'off')
        off_state = ds.term_policy_state()
        self.assertEqual((off_state['enabled'], off_state['mode'], off_state['reason']), (False, 'off', 'off'))
        self.assertIsNone(ds.term_check_grant('', peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 2))
        self.assertIsNone(ds.term_check_grant(admin_jar.header(), peer_ip='192.0.2.10', host=remote_host,
                                              server_port=PORT, origin=remote_origin, now=t0 + 2))
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 2)
        self.assertEqual(ctx.exception.code, 403)

    def test_absent_policy_stays_local_with_zero_or_multiple_admins_and_requires_admin_auth(self):
        # Bug: absent dashboard-term.json locking out multiple admins or letting non-admin members access terminals.
        self.assertIsNone(dh.cli_add('second', PW2, admin=True))
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        st_multi = ds.term_policy_state()
        self.assertEqual((st_multi['enabled'], st_multi['mode'], st_multi['owner'], st_multi['reason']),
                         (True, 'local', None, None))
        _, second_jar = dh.login(password=PW2, user='second')
        _, ana_jar = dh.login(password=PW2, user='ana')
        self.assertIsNotNone(ds.term_check_grant(second_jar.header(), peer_ip='127.0.0.1', host=H,
                                                 server_port=PORT, origin=U))
        self.assertIsNone(ds.term_check_grant(ana_jar.header(), peer_ip='127.0.0.1', host=H,
                                              server_port=PORT, origin=U))
        # Empty store with noLoginHere off denies access even though policy defaults to local.
        empty_st = ds.term_policy_state(store={'users': {}, 'noLoginHere': False})
        self.assertEqual((empty_st['enabled'], empty_st['mode'], empty_st['owner']), (True, 'local', None))
        self.assertIsNone(ds.term_check_grant('', peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U,
                                              store={'users': {}, 'noLoginHere': False}))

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

    def test_password_reset_and_mfa_change_preserve_local_mode_while_role_demotion_invalidates(self):
        # Bug: password reset or MFA changes resetting explicit local mode to off via epoch/mfaDigest pinning
        # when no admin-mfa policy is active (while role demotion must still invalidate enrollment).
        self.assertIsNone(dh.cli_add('second', PW2, admin=True))
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login(password=PW, user='max')
        t0 = time.time()
        self.assertIsNotNone(ds.term_check_grant(jar.header(), peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 1))

        # Password change bumps epoch: ends old Board session, yet keeps explicit local mode enabled.
        with dh.mock_ask('new correct password'):
            self.assertIsNone(dh.quiet(ds.cli_set_password, 'max'))
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['mode']), (True, 'local'))
        self.assertIsNone(ds.term_check_grant(jar.header(), peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U, now=t0 + 2))
        _, new_jar = dh.login(password='new correct password', user='max')
        self.assertIsNotNone(ds.term_check_grant(new_jar.header(), peer_ip='127.0.0.1', host=H, server_port=PORT,
                                                 origin=U, now=t0 + 3))

        # MFA addition, re-enroll, and removal all preserve explicit local mode.
        secret1, mfa_jar, _ = enable_mfa('max', password='new correct password')
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['mode']), (True, 'local'))
        self.assertIsNotNone(ds.term_check_grant(mfa_jar.header(), peer_ip='127.0.0.1', host=H, server_port=PORT,
                                                 origin=U, now=t0 + 4))
        setup = dh.post('/me', {'action': 'mfa-setup', 'as': dh.as_of(mfa_jar)}, mfa_jar)
        self.assertEqual(setup.status, 200)
        secret2 = setup.json()['secret']
        self.assertEqual(dh.post('/me', {'action': 'mfa-on', 'code': pyotp.TOTP(secret2).now(),
                                         'as': dh.as_of(mfa_jar)}, mfa_jar).status, 200)
        self.assertNotEqual(secret1, secret2)
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['mode']), (True, 'local'))
        self.assertEqual(dh.post('/me', {'action': 'mfa-off', 'as': dh.as_of(mfa_jar)}, mfa_jar).status, 200)
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['mode']), (True, 'local'))

        # Role demotion to member STILL invalidates explicit local enrollment.
        self.assertIsNone(dh.quiet(ds.cli_action, 'role', 'max', 'member'))
        self.assertEqual((ds.term_policy_state()['enabled'], ds.term_policy_state()['reason']), (False, 'owner-not-admin'))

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

    def test_local_reuses_board_auth_without_password_or_mfa_and_enforces_origin_and_role(self):
        # Bug: local mode requiring a separate password or MFA unlock, rejecting remote admins without admin-mfa,
        # accepting wrong Host/Origin, or letting a member session fall through to an admin device/LOCAL.
        self.assertIsNone(dh.cli_add('ana', PW2, admin=False))
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        self.assertEqual(dh.get('/me').json()['user'], ds.LOCAL, 'noLoginHere ordinary Board access stays unchanged')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))

        # Non-loopback peer without session, non-own-origin Host, wrong port, and mismatched Origin are refused.
        for peer, host, origin, label in (
            ('192.0.2.10', H, U, 'non-loopback peer without auth'),
            ('127.0.0.1', f'evil.example.com:{PORT}', f'https://evil.example.com:{PORT}', 'non-own-origin host'),
            ('127.0.0.1', '127.0.0.1:9999', 'https://127.0.0.1:9999', 'wrong port'),
            ('127.0.0.1', H, 'https://evil.example.com:8443', 'wrong origin'),
            ('127.0.0.1', H, None, 'missing origin'),
        ):
            with self.assertRaises(ds.Refused, msg=label) as ctx:
                ds.term_require_grant('', peer_ip=peer, host=host, server_port=PORT, origin=origin)
            self.assertEqual(ctx.exception.code, 403 if 'peer' not in label else 401, label)

        # Loopback IPv4, IPv6, IPv4-mapped IPv6, and localhost work directly with no password or pp_term cookie.
        t0 = time.time()
        for peer, host, origin in (
            ('127.0.0.1', H, U),
            ('::1', f'[::1]:{PORT}', f'https://[::1]:{PORT}'),
            ('::ffff:127.0.0.1', f'localhost:{PORT}', f'https://localhost:{PORT}'),
        ):
            res = ds.term_unlock(peer_ip=peer, host=host, server_port=PORT, origin=origin, now=t0)
            self.assertIsNone(res['token'])
            self.assertIsNone(res['cookie'])
            g = ds.term_check_grant('', peer_ip=peer, host=host, server_port=PORT, origin=origin, now=t0 + 1)
            self.assertIsNotNone(g)
            self.assertEqual((g['user'], g['mode']), (ds.LOCAL, 'local'))
            # Without auth cookies, non-loopback peer is still refused.
            self.assertIsNone(ds.term_check_grant('', peer_ip='192.0.2.10', host=host, server_port=PORT,
                                                  origin=origin, now=t0 + 1))

        # Member pp_session never gains terminal access even when carrying an admin's trusted pp_device cookie.
        _, admin_jar = dh.login(trust=True, label='laptop', password=PW, user='max')
        _, ana_jar = dh.login(password=PW2, user='ana')
        mixed = dh.Jar({'pp_session': ana_jar['pp_session'], 'pp_device': admin_jar['pp_device']})
        self.assertIsNone(ds.term_check_grant(mixed.header(), peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U))
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_require_grant(mixed.header(), peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U)
        self.assertEqual(ctx.exception.code, 403)

        # Remote admin with normal Board session or trusted pp_device works with no TOTP or pinned --origin.
        enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        r_mfa, mfa_jar = dh.login(trust=True, label='remote', password=PW, user='max')
        self.assertEqual(r_mfa.status, 202)
        c_login, t_mfa = next_totp('max', dh.ds.mfa_key().decrypt(dh.store()['users']['max']['totp'].encode()).decode())
        self.assertEqual(dh.code_with(mfa_jar, c_login).status, 200)
        remote_host = f'192.0.2.5:{PORT}'
        remote_origin = f'https://{remote_host}'
        for jar_use in (mfa_jar.only('pp_session'), mfa_jar.only('pp_device')):
            g = ds.term_check_grant(jar_use.header(), peer_ip='192.0.2.10', host=remote_host, server_port=PORT,
                                    origin=remote_origin, now=t_mfa + 1)
            self.assertIsNotNone(g)
            self.assertEqual((g['user'], g['mode']), ('max', 'local'))
        # Board restart keeps noLoginHere loopback and trusted pp_device remote admin immediately reachable.
        dh.restart()
        self.assertIsNotNone(ds.term_check_grant('', peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U,
                                                now=t_mfa + 2))
        self.assertIsNotNone(ds.term_check_grant(mfa_jar.only('pp_device').header(), peer_ip='192.0.2.10',
                                                host=remote_host, server_port=PORT, origin=remote_origin,
                                                now=t_mfa + 2))
        self.assertIsNone(ds.term_check_grant(mfa_jar.only('pp_session').header(), peer_ip='192.0.2.10',
                                              host=remote_host, server_port=PORT, origin=remote_origin,
                                              now=t_mfa + 2))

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

    def test_admin_mfa_grant_has_no_15m_or_8h_expiry_and_follows_board_session(self):
        # Bug: 15-minute idle or 8-hour absolute expiry cutting off an active terminal grant before the Board session
        # ends, or explicit revoke failing to clear an admin-mfa pp_term grant.
        self.assertFalse(hasattr(ds, 'TERM_IDLE_TTL'))
        self.assertFalse(hasattr(ds, 'TERM_MAX_TTL'))
        self.assertFalse(hasattr(ds, 'term_touch_grant'))
        secret, jar, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        code, t0 = next_totp('max', secret)
        res = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=code, now=t0)
        self.assertNotIn('idleExp', res['grant'])
        self.assertNotIn('maxExp', res['grant'])
        term_jar = dh.Jar({**jar, 'pp_term': res['token']})

        # Remains valid past 15 minutes and past 8 hours while bound pp_session is live.
        for offset in (900, 28800, 36000):
            g = ds.term_check_grant(term_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                    require_origin=True, now=t0 + offset)
            self.assertIsNotNone(g, f'grant should stay valid at +{offset}s')

        # Explicit revoke clears grant and returns a max-age=0 clearing cookie.
        clear_cookie, revoked = ds._term_revoke_grant_info(term_jar.header())
        self.assertEqual(revoked, res['grant'])
        self.assertIn('pp_term=;', clear_cookie)
        self.assertIn('max-age=0', clear_cookie)
        self.assertIsNone(ds.term_check_grant(term_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                              require_origin=True, now=t0 + 1))

    def test_admin_mfa_unlock_prunes_dead_grants_after_session_expiry(self):
        # Bug: admin-mfa grants staying in TERM_GRANTS forever after their bound pp_session expired without logout.
        secret, jar1, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        code1, t1 = next_totp('max', secret)
        res1 = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar1.header(), code=code1, now=t1)
        old_key = ds.sha(res1['token'])
        term_jar1 = dh.Jar({**jar1, 'pp_term': res1['token']})
        tk1 = ds.term_issue_ticket(term_jar1.header(), 'term-1', peer_ip='127.0.0.1', host=REMOTE_HOST,
                                   server_port=PORT, origin=REMOTE_ORIGIN, now=t1)['ticket']
        self.assertIn(old_key, ds.TERM_GRANTS)
        self.assertIn(ds.sha(tk1), ds.TERM_TICKETS)

        # Expire the first session past SESSION_TTL and unlock from a fresh Board session.
        t2 = t1 + ds.SESSION_TTL + 60
        c_login, t2 = next_totp('max', secret, now=t2)
        with mock.patch.object(ds.time, 'time', return_value=t2):
            r_login, jar2 = dh.login(password=PW, user='max')
            self.assertEqual(r_login.status, 202)
            self.assertEqual(dh.code_with(jar2, c_login).status, 200)
        code2, t2 = next_totp('max', secret, now=t2)
        res2 = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar2.header(), code=code2, now=t2)
        new_key = ds.sha(res2['token'])
        self.assertNotIn(old_key, ds.TERM_GRANTS)
        self.assertNotIn(ds.sha(tk1), ds.TERM_TICKETS)
        self.assertEqual(set(ds.TERM_GRANTS), {new_key})

    def test_explicit_local_origin_pinning_still_enforced(self):
        # Bug: explicit dashboard-term.json origin pinning in local mode being ignored.
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max', '--origin', U]))
        _, jar = dh.login(password=PW, user='max')
        self.assertIsNotNone(ds.term_check_grant(jar.header(), peer_ip='127.0.0.1', host=H, server_port=PORT,
                                                 origin=U))
        self.assertIsNone(ds.term_check_grant(jar.header(), peer_ip='192.0.2.10', host=f'192.0.2.5:{PORT}',
                                              server_port=PORT, origin=f'https://192.0.2.5:{PORT}'))
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_require_grant(jar.header(), peer_ip='192.0.2.10', host=f'192.0.2.5:{PORT}',
                                  server_port=PORT, origin=f'https://192.0.2.5:{PORT}')
        self.assertEqual(ctx.exception.code, 403)

    def test_pp_device_only_login_for_terminal_renders_signin_and_keeps_device(self):
        # Bug: when pp_session expires while pp_device is valid, /login?next=/terminal (or / and /index.html with
        # tab=terminal) redirected to / instead of rendering a fresh session sign-in, trapping the user into logging
        # out and revoking pp_device.
        secret, _, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        r, jar = dh.login(trust=True, label='laptop', password=PW, user='max')
        self.assertEqual(r.status, 202)
        c_login, _ = next_totp('max', secret)
        self.assertEqual(dh.code_with(jar, c_login).status, 200)
        dev_id = dh.device_id('laptop')
        self.assertTrue(dev_id)

        # Expire pp_session (simulate restart dropping in-memory SESSIONS) while keeping valid pp_device.
        ds.SESSIONS.clear()
        dev_only = jar.only('pp_device')
        expired_both = dh.Jar({'pp_session': jar['pp_session'], 'pp_device': jar['pp_device']})
        for path in ('/login?next=%2Fterminal', '/login?next=%2Fterminal%3Fpulse%3D1',
                     '/login?next=%2Fterminal%2F', '/login?next=%2Fterminal.html',
                     '/login?next=%2F%3Ftab%3Dterminal%26session%3Dct-1',
                     '/login?next=%2Findex.html%3Ftab%3Dterminal%26session%3Dct-1'):
            for j, label in ((dev_only, 'pp_device only'), (expired_both, 'expired pp_session + pp_device')):
                res = dh.get(path, j)
                self.assertEqual(res.status, 200, f'{path} with {label} must render login page')
                self.assertIn(b'login-password', res.body)

        # Non-terminal /login and off-origin next values still redirect to / when pp_device is valid.
        for path in ('/login', '/login?next=%2F',
                     '/login?next=%2F%3Ftab%3Dlive%26session%3Dct-1',
                     '/login?next=%2Findex.html%3Ftab%3Dboard',
                     '/login?next=%2F%3Ftab%3D%26tab%3Dterminal',
                     '/login?next=%2F%2Fevil.example.com%2Fterminal',
                     '/login?next=%2F%2Fevil.example.com%2F%3Ftab%3Dterminal',
                     '/login?next=https%3A%2F%2Fevil.example.com%2Fterminal',
                     '/login?next=https%3A%2F%2Fevil.example.com%2F%3Ftab%3Dterminal',
                     '/login?next=%2F%5Cterminal',
                     '/login?next=%2F%5C%3Ftab%3Dterminal'):
            res = dh.get(path, dev_only)
            self.assertEqual((res.status, res.headers.get('Location')), (302, '/'), path)

        # Fresh sign-in with trust=False (the default login form) starts a new pp_session and keeps the user's valid
        # pp_device cookie instead of clearing it (catches reverting elif trust: in start_session()).
        r2, fresh_jar = dh.login(trust=False, label='laptop', password=PW, user='max', send=dev_only)
        self.assertEqual(r2.status, 202)
        fresh_jar['pp_device'] = dev_only['pp_device']  # browser sends existing pp_device with pp_mfa
        c_reauth, t_reauth = next_totp('max', secret)
        with mock.patch.object(ds.time, 'time', return_value=t_reauth):
            self.assertEqual(dh.code_with(fresh_jar, c_reauth).status, 200)
        self.assertEqual(dh.device_id('laptop'), dev_id, 're-auth must keep existing pp_device without revoking it')
        self.assertEqual(fresh_jar.get('pp_device'), dev_only['pp_device'],
                         'untrusted re-auth must keep the browser pp_device cookie')
        # With a live pp_session, /login?next=... for terminal pages still redirects to /.
        with mock.patch.object(ds.time, 'time', return_value=t_reauth + 1):
            for path in ('/login?next=%2Fterminal',
                         '/login?next=%2F%3Ftab%3Dterminal%26session%3Dct-1',
                         '/login?next=%2Findex.html%3Ftab%3Dterminal%26session%3Dct-1'):
                res_live = dh.get(path, fresh_jar)
                self.assertEqual((res_live.status, res_live.headers.get('Location')), (302, '/'), path)
        # Fresh session can unlock admin-mfa terminals.
        c_term, t_term = next_totp('max', secret, now=t_reauth + 60)
        unlocked = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=fresh_jar.header(),
                                  code=c_term, now=t_term)
        self.assertIn('pp_term', unlocked['cookie'])

    def test_logout_clears_pp_term_cookie(self):
        # Bug: logout() only emitted clearing Set-Cookie headers for pp_session and pp_device, leaving a stale
        # pp_term cookie in the browser.
        _, jar = dh.login(trust=True, label='laptop', password=PW, user='max')
        res = dh.post('/logout', {}, dh.Jar({**jar, 'pp_term': 'stale-term-token'}))
        self.assertEqual(res.status, 200)
        cookies = res.headers.get_all('Set-Cookie') or []
        by_name = {c.split('=', 1)[0]: c for c in cookies}
        for name in ('pp_session', 'pp_device', 'pp_term'):
            self.assertIn(name, by_name, f'logout must emit Set-Cookie for {name}: {cookies!r}')
            hdr = by_name[name].lower()
            self.assertTrue(hdr.startswith(f'{name}=;'), by_name[name])
            for attr in ('max-age=0', 'path=/', 'httponly', 'secure', 'samesite=strict' if name != 'pp_device' else 'samesite=lax'):
                self.assertIn(attr, hdr, f'{name}: {by_name[name]!r}')

    def test_this_device_accepts_portless_localhost(self):
        # Bug: this_device() used rpartition(':'), rejecting portless Host: localhost (and mis-splitting [::1]) on
        # port 443 even though own_origin_ok() accepts portless hosts on default port 443.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        st = ds.read_store()

        def check(peer, host, port):
            h = type('H', (), {'client_address': (peer, 50000), 'headers': {'Host': host},
                               'server': type('S', (), {'server_address': ('127.0.0.1', port)})()})()
            return ds.Handler.this_device(h, st)

        for host in ('localhost', '127.0.0.1', '[::1]'):
            self.assertTrue(check('127.0.0.1', host, 443), f'portless {host} on 443')
            self.assertEqual(check('127.0.0.1', host, 443), ds.own_origin_ok(f'https://{host}', host, 443), host)
            self.assertFalse(check('127.0.0.1', host, PORT), f'portless {host} must not match non-443 port {PORT}')
            self.assertFalse(check('192.0.2.10', host, 443), f'non-loopback peer for {host}')
        self.assertTrue(check('127.0.0.1', f'localhost:{PORT}', PORT))
        self.assertFalse(check('127.0.0.1', 'evil.example.com', 443))

    def test_admin_mfa_wrong_code_uses_isolated_60s_per_user_cooldown(self):
        # Bug: wrong MFA codes on /terminal mutated global Board FAILS/LOCKED into a 15-minute lockout instead of
        # an in-memory per-user cooldown capped at 60 seconds.
        self.assertIsNone(dh.cli_add('other', PW2, admin=True))
        secret, _, _ = enable_mfa('max')
        secret_other, _, _ = enable_mfa('other', password=PW2)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        r, jar = dh.login(password=PW, user='max')
        self.assertEqual(r.status, 202)
        c_login, t0 = next_totp('max', secret)
        with mock.patch.object(ds.time, 'time', return_value=t0):
            self.assertEqual(dh.code_with(jar, c_login).status, 200)
        code_ok, t1 = next_totp('max', secret, now=t0 + 30)
        wrong = '000000' if code_ok != '000000' else '111111'

        # LOCK_AFTER wrong codes trigger a 60 s per-user cooldown, leaving global FAILS/LOCKED and /login untouched.
        for _ in range(ds.LOCK_AFTER):
            with self.assertRaises(ds.Refused) as ctx:
                ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=wrong, now=t1)
            self.assertEqual(ctx.exception.code, 401)
        self.assertEqual(ds.FAILS, [])
        self.assertEqual(ds.LOCKED[0], 0.0)
        with self.assertRaises(ds.Refused) as ctx:
            ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=code_ok, now=t1 + 1)
        self.assertEqual(ctx.exception.code, 429)
        self.assertIn('seconds', str(ctx.exception))
        # Ordinary Board login still succeeds immediately.
        with mock.patch.object(ds.time, 'time', return_value=t1 + 2):
            self.assertEqual(dh.login(password=PW, user='max')[0].status, 202)
        # Another admin's terminal MFA attempts are unaffected by max's cooldown.
        r_other, other_jar = dh.login(password=PW2, user='other')
        self.assertEqual(r_other.status, 202)
        c_other_login, t_other = next_totp('other', secret_other, now=t1 + 2)
        with mock.patch.object(ds.time, 'time', return_value=t_other):
            self.assertEqual(dh.code_with(other_jar, c_other_login).status, 200)
        c_other, t_other_pol = next_totp('other', secret_other, now=t_other + 30)
        wrong_other = '000000' if c_other != '000000' else '111111'
        with mock.patch.object(ds.time, 'time', return_value=t_other_pol):
            r_other_pol = dh.post('/api/terms/policy',
                                  {'mode': 'admin-mfa', 'origin': REMOTE_ORIGIN, 'code': wrong_other}, other_jar)
        self.assertEqual(r_other_pol.status, 401, 'other admin must not inherit max terminal MFA cooldown')

        # Cooldown lifts at +60 s and a valid code clears failure tracking.
        code_after, t_after = next_totp('max', secret, now=t1 + 60)
        with mock.patch.object(ds.time, 'time', return_value=t_after):
            _, jar_after = dh.login(password=PW, user='max')
            c_login2, t_after = next_totp('max', secret, now=t_after)
            self.assertEqual(dh.code_with(jar_after, c_login2).status, 200)
        code_after, t_after = next_totp('max', secret, now=t_after + 30)
        unlocked = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar_after.header(),
                                  code=code_after, now=t_after)
        self.assertIn('pp_term', unlocked['cookie'])
        self.assertNotIn('max', ds.TERM_MFA_FAILS)
        # Cooldown state is in-memory only and clears on restart.
        self.assertIn('other', ds.TERM_MFA_FAILS)
        dh.restart()
        self.assertEqual(ds.TERM_MFA_FAILS, {})

    def test_admin_mfa_grants_persist_across_restart(self):
        # Bug: memory-only TERM_GRANTS wiped admin-mfa unlock grants on every Board restart, or leaked/accepted
        # grants without pp_session or matching pp_device.
        secret, _, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
        r, jar = dh.login(trust=True, label='term-laptop', password=PW, user='max')
        self.assertEqual(r.status, 202)
        c_login, t0 = next_totp('max', secret)
        with mock.patch.object(ds.time, 'time', return_value=t0):
            self.assertEqual(dh.code_with(jar, c_login).status, 200)
        code1, t1 = next_totp('max', secret, now=t0 + 30)
        res = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=code1, now=t1)
        term_jar = dh.Jar({**jar, 'pp_term': res['token']})

        # Persisted file uses mode 0600, leaves no .tmp files, and contains no raw tokens or secrets.
        gpath = ds.TERM_GRANTS_FILE
        self.assertEqual(stat.S_IMODE(os.stat(gpath).st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(os.stat(gpath + '.lock').st_mode), 0o600)
        self.assertEqual([f for f in os.listdir(os.path.dirname(gpath)) if f.endswith('.tmp')], [])
        raw = dh.read(gpath)
        for val in (PW, secret, code1, res['token'], jar['pp_session'], jar['pp_device']):
            self.assertNotIn(val, raw, 'raw secret or cookie leaked into dashboard-term-grants.json')

        # Simulate a second trusted device for mismatch testing, then restart the Board.
        r_dev2, jar_dev2 = dh.login(trust=True, label='other-laptop', password=PW, user='max')
        self.assertEqual(r_dev2.status, 202)
        c_dev2, t_dev2 = next_totp('max', secret, now=t1 + 30)
        with mock.patch.object(ds.time, 'time', return_value=t_dev2):
            self.assertEqual(dh.code_with(jar_dev2, c_dev2).status, 200)
        dh.restart()
        self.assertEqual((ds.TERM_GRANTS, ds.SESSIONS), ({}, {}))

        t_after = t_dev2 + 5
        # Trusted-device session with (pp_session, pp_device, pp_term) stays unlocked and can issue/consume WS tickets.
        with mock.patch.object(ds.time, 'time', return_value=t_after), \
                mock.patch.object(ds, 'term_list_sessions', return_value=[]), \
                mock.patch.object(ds._term_host, 'term_host_status_sessions', return_value=([], None)):
            r_get = dh.get('/api/terms', term_jar, headers=[('Host', REMOTE_HOST)])
            self.assertEqual((r_get.status, r_get.json()['unlocked']), (200, True))
            tk = ds.term_issue_ticket(term_jar.header(), 'term-1', peer_ip='127.0.0.1', host=REMOTE_HOST,
                                      server_port=PORT, origin=REMOTE_ORIGIN, now=t_after)['ticket']
            self.assertIsNotNone(ds.term_consume_ticket(tk, session_id='term-1', origin=REMOTE_ORIGIN,
                                                        peer_ip='127.0.0.1', host=REMOTE_HOST, server_port=PORT,
                                                        cookies=term_jar.header(), now=t_after + 1))

        # Refuses missing pp_session, missing pp_device after restart, and mismatched pp_device (without deleting grant).
        wrong_dev = dh.Jar({'pp_session': jar['pp_session'], 'pp_device': jar_dev2['pp_device'],
                            'pp_term': res['token']})
        for bad_jar, label in (
            (term_jar.only('pp_device', 'pp_term'), 'pp_device + pp_term without pp_session'),
            (term_jar.only('pp_session', 'pp_term'), 'pp_session + pp_term without pp_device'),
            (wrong_dev, 'mismatched pp_device'),
        ):
            self.assertIsNone(ds.term_check_grant(bad_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                                  require_origin=True, now=t_after), label)
        self.assertIsNotNone(ds.term_check_grant(term_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                                 require_origin=True, now=t_after))

    def test_admin_mfa_persisted_grants_clear_on_logout_revoke_and_fail_closed(self):
        # Bug: persisted admin-mfa grants surviving logout or device revocation, or trusting symlinked/corrupt files.
        secret, _, _ = enable_mfa('max')
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))

        def unlock_trusted(label, now):
            r, jar = dh.login(trust=True, label=label, password=PW, user='max')
            self.assertEqual(r.status, 202)
            c_login, t = next_totp('max', secret, now=now)
            with mock.patch.object(ds.time, 'time', return_value=t):
                self.assertEqual(dh.code_with(jar, c_login).status, 200)
            c_un, t = next_totp('max', secret, now=t + 30)
            res = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=c_un, now=t)
            return dh.Jar({**jar, 'pp_term': res['token']}), t

        # Logout removes the persisted grant so another restart does not revive it.
        term_jar, t1 = unlock_trusted('logout-laptop', time.time())
        self.assertEqual(dh.post('/logout', {}, term_jar, origin=REMOTE_ORIGIN, host=REMOTE_HOST).status, 200)
        dh.restart()
        self.assertIsNone(ds.term_check_grant(term_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                              require_origin=True, now=t1 + 2))

        # Revoking the bound trusted device also invalidates and prunes a persisted grant.
        term_rev_jar, t_rev = unlock_trusted('revoke-me', t1 + 30)
        dh.restart()
        self.assertIsNotNone(ds.term_check_grant(term_rev_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                                 require_origin=True, now=t_rev + 1))
        self.assertIsNone(dh.quiet(ds.cli_action, 'revoke', 'max', None, dh.device_id('revoke-me')))
        self.assertIsNone(ds.term_check_grant(term_rev_jar.header(), host=REMOTE_HOST, origin=REMOTE_ORIGIN,
                                              require_origin=True, now=t_rev + 2))
        self.assertEqual(ds.TERM_GRANTS, {})
        self.assertEqual(json.loads(dh.read(ds.TERM_GRANTS_FILE)), {'grants': {}})

        # Symlinked or malformed dashboard-term-grants.json fails closed to {}.
        gpath = ds.TERM_GRANTS_FILE
        target = os.path.join(dh.T, 'fake-grants.json')
        dh.write(target, json.dumps({'grants': {ds.sha('x'): {
            'user': 'max', 'mode': 'admin-mfa', 'epoch': dh.store()['users']['max']['epoch'],
            'mfaDigest': ds.term_mfa_digest(dh.store()['users']['max']), 'origin': REMOTE_ORIGIN,
            'session': ds.sha('s'), 'sessionExp': t_rev + 3600, 'device': 'dev-x', 'created': t_rev,
        }}}), mode=0o600)
        os.unlink(gpath)
        os.symlink(target, gpath)
        ds.TERM_GRANTS_CACHE[0] = None
        with ds.LOGIN:
            ds._term_load_grants_locked()
        self.assertEqual(ds.TERM_GRANTS, {})
        os.unlink(gpath)
        dh.write(gpath, '{"grants":{"bad":1}}', mode=0o600)
        ds.TERM_GRANTS_CACHE[0] = None
        with ds.LOGIN:
            ds._term_load_grants_locked()
        self.assertEqual(ds.TERM_GRANTS, {})

    def test_user_has_password_rejects_malformed_and_type_mismatched_records(self):
        # Bug: caching user_has_password() hiding malformed hash/salt/scrypt params or letting float 8.0 hit cached int 8.
        valid = dict(dh.store()['users']['max'])
        self.assertTrue(ds.user_has_password(valid))
        bad_records = [
            None,
            [],
            'not-a-dict',
            {k: v for k, v in valid.items() if k != 'hash'},
            {k: v for k, v in valid.items() if k != 'salt'},
            {k: v for k, v in valid.items() if k != 'n'},
            {k: v for k, v in valid.items() if k != 'r'},
            {k: v for k, v in valid.items() if k != 'p'},
            {**valid, 'hash': ''},
            {**valid, 'hash': 'zzzz'},
            {**valid, 'hash': 'abc'},
            {**valid, 'hash': 123},
            {**valid, 'hash': []},
            {**valid, 'salt': 'zzzz'},
            {**valid, 'salt': None},
            {**valid, 'n': 0},
            {**valid, 'n': 1000},
            {**valid, 'n': True},
            {**valid, 'n': 2 ** 30},
            {**valid, 'n': float(valid['n'])},
            {**valid, 'r': 0},
            {**valid, 'r': float(valid['r'])},
            {**valid, 'r': []},
            {**valid, 'p': 0},
            {**valid, 'p': float(valid['p'])},
            {**valid, 'p': {}},
        ]
        cached_len = len(ds._PASSWORD_VALID_CACHE)
        for bad in bad_records:
            self.assertFalse(ds.user_has_password(bad), f'should reject {bad!r}')
        self.assertEqual(len(ds._PASSWORD_VALID_CACHE), cached_len, 'invalid records must not be cached')

    def test_repeated_term_checks_skip_scrypt_until_user_record_changes(self):
        # Bug: user_has_password() running hashlib.scrypt() (~205 ms) on every term_check_grant() / term_policy_state() call.
        orig_scrypt = ds.hashlib.scrypt
        orig_params = dict(ds.SCRYPT)
        try:
            ds.SCRYPT = {'n': 2 ** 14, 'r': 8, 'p': 5}
            dh.edit_store(lambda st: (st.update(noLoginHere=True), ds.set_hash(st, st['users']['max'], PW)))
            ds._PASSWORD_VALID_CACHE.clear()
            with mock.patch.object(ds.hashlib, 'scrypt', wraps=orig_scrypt) as spy:
                # Default local mode: first call validates via scrypt once; repeats skip scrypt and stay under 1 ms.
                self.assertTrue(ds.term_policy_state()['enabled'])
                self.assertEqual(spy.call_count, 1)
                t0 = time.perf_counter()
                for _ in range(10):
                    self.assertTrue(ds.term_policy_state()['enabled'])
                    self.assertIsNotNone(ds.term_check_grant('', peer_ip='127.0.0.1', host=H, server_port=PORT, origin=U))
                per_call_ms = (time.perf_counter() - t0) * 1000 / 20
                self.assertEqual(spy.call_count, 1)
                self.assertLess(per_call_ms, 1.0)

                # Changing hash, salt, or scrypt params invalidates the cache key and re-runs scrypt.
                base = dict(dh.store()['users']['max'])
                changed_hash = {**base, 'hash': '00' * 32}
                self.assertTrue(ds.user_has_password(changed_hash))
                self.assertEqual(spy.call_count, 2)
                changed_salt = {**base, 'salt': '11' * 16}
                self.assertTrue(ds.user_has_password(changed_salt))
                self.assertEqual(spy.call_count, 3)
                changed_params = {**base, 'n': 2 ** 4, 'r': 8, 'p': 1}
                self.assertTrue(ds.user_has_password(changed_params))
                self.assertEqual(spy.call_count, 4)

                # Enrolled admin-mfa mode also reuses the cached validation across repeated term_check_grant() calls.
                secret, jar, _ = enable_mfa('max')
                self.assertIsNone(dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', REMOTE_ORIGIN]))
                code, t1 = next_totp('max', secret)
                res = ds.term_unlock(origin=REMOTE_ORIGIN, host=REMOTE_HOST, cookies=jar.header(), code=code, now=t1)
                term_jar = dh.Jar({**jar, 'pp_term': res['token']})
                spy.reset_mock()
                for _ in range(5):
                    self.assertTrue(ds.term_policy_state()['enabled'])
                    self.assertIsNotNone(ds.term_check_grant(term_jar.header(), host=REMOTE_HOST,
                                                              origin=REMOTE_ORIGIN, require_origin=True, now=t1 + 1))
                self.assertEqual(spy.call_count, 0)
        finally:
            ds.SCRYPT = orig_params

    def test_proxied_spoofed_localhost_refused_on_terms_unlock_and_ws_ticket(self):
        # Bug (#4634): a proxied request connecting from loopback with spoofed Host: localhost:<port> bypasses login
        # on /api/terms, /api/terms/unlock, /api/terms/ticket, and /ws/term, or reuses a direct loopback WS ticket.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        local_host = f'localhost:{PORT}'
        local_origin = f'https://{local_host}'
        ws_headers = [
            ('Host', local_host), ('Origin', local_origin), ('Connection', 'Upgrade'), ('Upgrade', 'websocket'),
            ('Sec-WebSocket-Version', '13'), ('Sec-WebSocket-Key', 'dGhlIHNhbXBsZSBub25jZQ=='),
        ]
        # Direct loopback without proxy headers still succeeds on /api/terms, unlock, and ticket issuance.
        with mock.patch.object(ds, 'term_list_sessions', return_value=[]):
            r_direct = dh.call('GET', '/api/terms', headers=[('Host', local_host)], client='127.0.0.1')
        self.assertEqual(r_direct.status, 200, repr(r_direct))
        self.assertEqual(r_direct.json()['unlocked'], True)
        r_direct_unlock = dh.call('POST', '/api/terms/unlock', {}, dh.page(origin=local_origin, host=local_host),
                                  client='127.0.0.1')
        self.assertEqual((r_direct_unlock.status, r_direct_unlock.json()['unlocked']), (200, True))
        r_direct_ticket = dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                                  dh.page(origin=local_origin, host=local_host), client='127.0.0.1')
        self.assertEqual(r_direct_ticket.status, 200)
        ticket = r_direct_ticket.json()['ticket']

        # Proxied requests with spoofed Host: localhost:<port> are refused across /api/terms, unlock, ticket, and /ws/term.
        for extra in (
            [('X-Forwarded-Host', 'board.example.ts.net')],
            [('X-Forwarded-For', '100.64.0.1')],
            [('Tailscale-User-Login', 'alice@example.com')],
        ):
            r_get = dh.call('GET', '/api/terms', headers=[('Host', local_host), *extra], client='127.0.0.1')
            self.assertEqual(r_get.status, 401, f'GET /api/terms {extra!r}: {r_get!r}')
            r_un = dh.call('POST', '/api/terms/unlock', {}, dh.page(origin=local_origin, host=local_host) + extra,
                           client='127.0.0.1')
            self.assertEqual(r_un.status, 401, f'POST /api/terms/unlock {extra!r}: {r_un!r}')
            r_tk = dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                           dh.page(origin=local_origin, host=local_host) + extra, client='127.0.0.1')
            self.assertEqual(r_tk.status, 401, f'POST /api/terms/ticket {extra!r}: {r_tk!r}')
            r_ws = dh.call('GET', '/ws/term/term-1',
                           headers=ws_headers + [('Sec-WebSocket-Protocol', f'conveyor-term-v1.{ticket}'), *extra],
                           client='127.0.0.1')
            self.assertEqual(r_ws.status, 401, f'GET /ws/term/term-1 {extra!r}: {r_ws!r}')

        # Even with a valid admin session cookie, a ticket issued on direct loopback cannot be consumed on a proxied
        # request because Handler.parse_request() strips client_address[0] to the proxied/sentinel IP.
        _, admin_jar = dh.login(password=PW, user='max')
        r_tk_adm = dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                           dh.page(origin=local_origin, host=local_host), jar=admin_jar, client='127.0.0.1')
        self.assertEqual(r_tk_adm.status, 200)
        adm_ticket = r_tk_adm.json()['ticket']
        self.assertIsNone(ds.term_consume_ticket(
            adm_ticket, session_id='term-1', origin=local_origin,
            peer_ip=ds.proxied_peer_ip('127.0.0.1', {'X-Forwarded-For': '100.64.0.1'}),
            host=local_host, server_port=PORT, cookies=admin_jar.header(),
        ))
        self.assertIsNone(ds.term_consume_ticket(
            adm_ticket, session_id='term-1', origin=local_origin,
            peer_ip=ds.proxied_peer_ip('127.0.0.1', {'X-Forwarded-Host': 'board.example.ts.net'}),
            host=local_host, server_port=PORT, cookies=admin_jar.header(),
        ))
        # Direct loopback still consumes the ticket cleanly.
        self.assertIsNotNone(ds.term_consume_ticket(
            adm_ticket, session_id='term-1', origin=local_origin, peer_ip='127.0.0.1',
            host=local_host, server_port=PORT, cookies=admin_jar.header(),
        ))

    def test_managed_tailscaled_loopback_peer_requires_login_and_caches_per_connection(self):
        # Bug: managed userspace-networking tailscaled forwards remote traffic from 127.0.0.1 with forged Host: localhost:<port>,
        # letting remote callers bypass "No login on this device" for pages, API, and terminal unless the owning process is checked.
        dh.edit_store(lambda st: st.update(noLoginHere=True))
        local_host = f'localhost:{PORT}'
        local_origin = f'https://{local_host}'

        with mock.patch.object(ds._remote_install, 'is_managed_running', return_value=True):
            # 1. Connection from managed tailscaled gets login page / 401 and no terminal.
            with mock.patch.object(ds._remote_install, 'identify_loopback_peer',
                                   return_value={'pids': [4242], 'isTailscaled': True}) as look:
                r_page = dh.call('GET', '/', headers=[('Host', local_host)], client='127.0.0.1')
                self.assertEqual(r_page.status, 302, repr(r_page))
                self.assertTrue(r_page.headers.get('Location', '').startswith('/login'), repr(r_page))
                r_api = dh.call('GET', '/me', headers=[('Host', local_host)], client='127.0.0.1')
                self.assertEqual(r_api.status, 401, repr(r_api))
                r_term = dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                                 dh.page(origin=local_origin, host=local_host), client='127.0.0.1')
                self.assertEqual(r_term.status, 401, repr(r_term))
                self.assertEqual(look.call_count, 3, 'each new connection performs its own lookup')

            # 2. Unknown program (None) fails closed to login page / 401 and no terminal.
            with mock.patch.object(ds._remote_install, 'identify_loopback_peer', return_value=None):
                r_page = dh.call('GET', '/', headers=[('Host', local_host)], client='127.0.0.1')
                self.assertEqual(r_page.status, 302, repr(r_page))
                self.assertTrue(r_page.headers.get('Location', '').startswith('/login'), repr(r_page))
                r_api = dh.call('GET', '/me', headers=[('Host', local_host)], client='127.0.0.1')
                self.assertEqual(r_api.status, 401, repr(r_api))
                r_term = dh.call('POST', '/api/terms/ticket', {'sessionId': 'term-1'},
                                 dh.page(origin=local_origin, host=local_host), client='127.0.0.1')
                self.assertEqual(r_term.status, 401, repr(r_term))

            # 3. Another local program gets in as now.
            with mock.patch.object(ds._remote_install, 'identify_loopback_peer',
                                   return_value={'pids': [5151], 'isTailscaled': False}):
                r_api = dh.call('GET', '/me', headers=[('Host', local_host)], client='127.0.0.1')
                self.assertEqual(r_api.status, 200, repr(r_api))
                self.assertEqual(r_api.json().get('local'), True)

            # 4. Lookup answer is cached per handler connection only.
            with mock.patch.object(ds._remote_install, 'identify_loopback_peer',
                                   return_value={'pids': [4242], 'isTailscaled': True}) as look:
                h = type('H', (), {'client_address': ('127.0.0.1', 50001), '_raw_peer': ('127.0.0.1', 50001),
                                    'headers': {'Host': local_host},
                                    'server': type('S', (), {'server_address': ('127.0.0.1', PORT)})()})()
                self.assertFalse(ds.loopback_connection_trusted(h))
                self.assertFalse(ds.loopback_connection_trusted(h))
                self.assertEqual(look.call_count, 1)
                h2 = type('H', (), {'client_address': ('127.0.0.1', 50002), '_raw_peer': ('127.0.0.1', 50002),
                                     'headers': {'Host': local_host},
                                     'server': type('S', (), {'server_address': ('127.0.0.1', PORT)})()})()
                self.assertFalse(ds.loopback_connection_trusted(h2))
                self.assertEqual(look.call_count, 2)


if __name__ == '__main__':
    unittest.main()
