# SPDX-License-Identifier: Apache-2.0
"""POST /logout, through dashboard_server.py's handler in this process (dashboard_handlers.py): the browser's session
ends on the server and the trusted device it logged in by leaves the store, so a copy of either cookie kept from
before the logout lets no one in. Other logins of the same user stay."""
import json
import os
import unittest

import dashboard_handlers as dh
from dashboard_handlers import AU


class Logout(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def me(self, jar):
        return dh.get('/me', jar).status

    def test_logout_ends_session_and_trusted_device(self):
        # Bug caught: a logout that only clears the browser's cookies, so a copy of them still logs in.
        jar = dh.login(trust=True, label='phone')[1]
        kept = dh.Jar(jar)
        r = dh.post('/logout', {}, jar, save=jar)
        self.assertEqual(r.status, 200, f'POST /logout answered {r!r}')
        self.assertEqual(dict(jar), {}, 'logout_clears_cookies: the reply left a Board cookie in the browser')
        # Checked in the server's session table: /me alone also refuses a session whose device is gone.
        self.assertNotIn(dh.ds.sha(kept['pp_session']), dh.ds.SESSIONS, 'logout_ends_session: the session token is still live')
        self.assertEqual(self.me(kept.only('pp_session')), 401, 'logout_ends_session: the old pp_session still logs in')
        self.assertEqual(self.me(kept.only('pp_device')), 401, 'logout_drops_device: the old pp_device still logs in')
        self.assertIsNone(dh.device_id('phone'), 'logout_drops_device: the device is still in the store')
        rows = [json.loads(x) for x in dh.lines(AU)]
        self.assertEqual([(x['by'], x['action'], x['user']) for x in rows if x['action'] == 'logout'], [('max', 'logout', 'max')],
                         'logout_audited: the dropped device has no audit line')

    def test_logout_after_restart_drops_device(self):
        # Bug caught: the device found only through the in-memory session, which a server restart empties.
        jar = dh.login(trust=True, label='phone')[1]
        dh.restart()
        kept = dh.Jar(jar)
        self.assertEqual(dh.post('/logout', {}, jar, save=jar).status, 200)
        self.assertIsNone(dh.device_id('phone'), 'logout_after_restart: the device is still in the store')
        self.assertEqual(self.me(kept), 401, 'logout_after_restart: the old cookies still log in')

    def test_ended_session_cannot_drop_device(self):
        # Bug caught: a copied pp_session that a password change already ended still removes the owner's trusted device.
        jar = dh.login(trust=True, label='phone')[1]
        stolen = jar.only('pp_session')
        r = dh.post('/me', {'action': 'password', 'old': dh.PW, 'new': 'another long passphrase', 'as': dh.as_of(jar)}, jar)
        self.assertEqual(r.status, 200, f'the password change answered {r!r}')
        self.assertEqual(self.me(stolen), 401, 'the password change did not end the copied session')
        self.assertEqual(dh.post('/logout', {}, stolen).status, 200)
        self.assertIsNotNone(dh.device_id('phone'), 'logout_ended_session: an ended session dropped the trusted device')
        self.assertEqual(self.me(jar.only('pp_device')), 200, "logout_ended_session: the owner's device no longer logs in")

    def test_session_past_its_device_cannot_drop_device(self):
        # Bug caught: a session made on a trusted device near its end outlives the device; /me refuses it, but a copied
        # pp_session still removed the expired device's record through POST /logout.
        jar = dh.login(trust=True, label='phone')[1]
        stolen = jar.only('pp_session')
        made = dh.ds.stamp(dh.ds.time.time() - dh.ds.DEVICE_TTL - 60)

        def expire(store):
            store['users']['max']['devices'][dh.device_id('phone')]['created'] = made
        dh.edit_store(expire)
        self.assertEqual(self.me(stolen), 401, 'the session of an expired device still logs in')
        self.assertEqual(dh.post('/logout', {}, stolen).status, 200)
        self.assertIsNotNone(dh.device_id('phone'), 'logout_device_expired: a session /me refuses dropped the device record')

    @unittest.skipIf(os.geteuid() == 0, 'root reads a file of mode 000')
    def test_unreadable_store_is_not_wiped(self):
        # Bug caught: change_store read an unreadable login store as {} and wrote that back, so a logout with no
        # login and a stale pp_device erased every user, setup link and the no-login-here setting.
        dh.login(trust=True, label='phone')
        before = dh.store()
        os.chmod(dh.AUTH, 0o000)
        try:
            r = dh.post('/logout', {}, dh.Jar(pp_device='stale'))
        finally:
            os.chmod(dh.AUTH, 0o600)
        self.assertEqual(r.status, 503, f'logout_unreadable_store: POST /logout answered {r!r}')
        self.assertEqual(dh.store(), before, 'logout_unreadable_store: the login store was replaced')

    def test_logout_keeps_other_logins(self):
        # Bug caught: a logout that ends every session or drops every device of the user, not this browser's alone.
        phone = dh.login(trust=True, label='phone')[1]
        laptop = dh.login(trust=True, label='laptop')[1]
        plain = dh.login(trust=False)[1]
        self.assertEqual(dh.post('/logout', {}, phone).status, 200)
        self.assertIsNone(dh.device_id('phone'))
        self.assertIsNotNone(dh.device_id('laptop'), 'logout_keeps_others: another trusted device was dropped')
        self.assertEqual(self.me(laptop.only('pp_session')), 200, "logout_keeps_others: another device's session ended")
        self.assertEqual(self.me(plain), 200, 'logout_keeps_others: a session without trust ended')

    def test_logout_of_untrusted_session(self):
        # Bug caught: a session with no trusted device left open, or a device of another login dropped with it.
        laptop = dh.login(trust=True, label='laptop')[1]
        plain = dh.login(trust=False)[1]
        kept = dh.Jar(plain)
        self.assertEqual(dh.post('/logout', {}, plain).status, 200)
        self.assertEqual(self.me(kept), 401, 'logout_untrusted: the session still logs in')
        self.assertIsNotNone(dh.device_id('laptop'), 'logout_untrusted: another trusted device was dropped')
        self.assertEqual(self.me(laptop), 200)

    def test_foreign_origin_is_refused_and_ends_nothing(self):
        # Bug caught: another site's page ends the owner's login. Both cookies are checked after the 403: a refused
        # request that still ended the session or dropped the device would fail here.
        jar = dh.login(trust=True, label='phone')[1]
        r = dh.post('/logout', {}, jar, origin='https://example.com')
        self.assertEqual(r.status, 403, f'POST /logout from another origin answered {r!r}')
        self.assertEqual(self.me(jar.only('pp_session')), 200, 'logout_foreign: the refused request ended the session')
        self.assertEqual(self.me(jar.only('pp_device')), 200, 'logout_foreign: the refused request dropped the device')
        self.assertIsNotNone(dh.device_id('phone'))

    def test_session_cookie_alone_drops_its_device_only(self):
        # Bug caught: a logout with a session cookie and no device cookie that also drops a device whose record has
        # no token hash (no cookie's hash, None, matching its missing one).
        jar = dh.login(trust=True, label='phone')[1]
        dh.edit_store(lambda s: s['users']['max']['devices'].update(odd={'label': 'odd', 'created': dh.ds.stamp()}))
        self.assertEqual(dh.post('/logout', {}, jar.only('pp_session')).status, 200)
        self.assertIsNone(dh.device_id('phone'), "logout_session_only: the session's device is still in the store")
        self.assertIn('odd', dh.store()['users']['max']['devices'], 'logout_session_only: a device with no hash was dropped')

    def test_no_login_or_stale_cookies_change_nothing(self):
        # Bug caught: a 4xx for a browser already logged out, or a stale cookie that changes the store.
        dh.login(trust=True, label='phone')
        before = dh.store()
        self.assertEqual(dh.post('/logout', {}).status, 200, 'logout_no_cookies: a second logout is an error')
        stale = dh.Jar(pp_session='stale', pp_device='stale')
        self.assertEqual(dh.post('/logout', {}, stale).status, 200, 'logout_stale: stale cookies are an error')
        self.assertEqual(dh.store(), before, 'logout_no_cookies: the store changed')


if __name__ == '__main__':
    unittest.main()
