# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: user, session, MFA, certificate, and password setup routes.
# Handler (dashboard_server_handler.py) inherits Users.
import io
import json
import secrets
import sys
import time
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_remote_pair as _remote_pair
import dashboard_server_webpush as _webpush
import segno
from dashboard_server_auth import (
    Refused,
    audit,
    change_store,
    devices_of,
    drop_setups,
    mfa_key,
    mfa_on,
    mfa_setup,
    need,
    password_ok,
    password_problem,
    read_store,
    role_of,
    set_hash,
    sha,
    totp,
    user_action,
    users_of,
)
from dashboard_server_base import (
    LOCAL,
    MAX_LOGIN_BODY,
    MAX_USERS_BODY,
    MFA_ISSUER,
    NO_LOGIN_HERE,
)


class Users:
    """Mixin adding /login, /logout, /me, /users, /me/qr, /conveyor.cer, and /setup routes to Handler."""

    def login(self):
        """POST /login {user, password, trust, label}, then, for a user with MFA on, POST /login {code} with the
        pp_mfa cookie the first step set (202). The lockout check, each compare and the failure record happen under
        one lock; no password, code or token reaches a log or a reply body."""
        if not self.own_page():
            return self.send_error(403)
        length = self.headers.get('Content-Length', '')
        if not length.isdigit() or int(length) > _base.MAX_LOGIN_BODY:
            return self.send_error(413)
        try:
            body = json.loads(self.rfile.read(int(length)))
        except ValueError:
            return self.send_error(400)
        if isinstance(body, dict) and set(body) == {'code'}:
            return self.login_code(body['code'])
        if isinstance(body, dict) and 'pair' in body and set(body) <= {'pair', 'label'}:
            return _remote_pair.redeem_pair(self, body)
        if not (isinstance(body, dict) and isinstance(body.get('user'), str) and isinstance(body.get('password'), str)
                and isinstance(body.get('trust'), bool)):
            return self.send_error(400)
        label = body.get('label', '')
        if not isinstance(label, str) or len(label) > 40 or not label.isprintable():
            return self.reply(400, 'Use at most 40 printable characters for the device name. Use ordinary spaces.')
        with _base.LOGIN:
            now = time.time()
            try:
                store = _auth.parse_store()
            except OSError:
                return self.reply(503, 'the login store cannot be read or written: no login was completed')
            if not any(u.get('hash') for u in _auth.users_of(store).values()):
                return self.reply(503, _base.NO_PASSWORD)
            if now < _base.LOCKED[0]:
                return self.reply(429, 'too many failed logins: try again in 15 minutes')
            if not _auth.password_ok(store, body['user'], body['password']):
                return self.failed('wrong user or password', now)
            name = body['user']
            epoch = store['users'][name].get('epoch')
            if store['users'][name].get('mfa'):
                # The failures are not cleared: a password alone must not reset the count against the code.
                token = secrets.token_urlsafe(32)
                for k in [k for k, v in _base.MFA_PENDING.items() if v['exp'] <= now]:
                    del _base.MFA_PENDING[k]
                _base.MFA_PENDING[_auth.sha(token)] = {'user': name, 'epoch': epoch, 'trust': body['trust'], 'label': label, 'exp': now + _base.MFA_TTL}
                return self.reply(202, 'enter the code from your authenticator app', {'Set-Cookie': _auth.cookie('pp_mfa', token, _base.MFA_TTL)})
            _base.FAILS.clear()
            try:
                cookies = _auth.start_session(name, epoch, body['trust'], label, now, False,
                                              _auth.own_cookies(self.headers.get('Cookie', '')).get('pp_device'))
            except OSError:
                return self.reply(503, 'the login store cannot be read or written: no login was completed')
        if cookies is None:
            return self.reply(401, 'your login changed: log in again')
        self.logged_in(cookies)

    def failed(self, text, now):
        """A failed password or code: counted toward the lockout (under LOGIN); the reply is 401 text."""
        _auth.record_login_failure(now)
        return self.reply(401, text)

    def login_code(self, code):
        """The code step: the login the pp_mfa cookie names, if it has not expired, ends in a session when code is the
        user's TOTP code or one of their recovery codes (mfa_passes)."""
        if not _auth.mfa_code_ok(code):
            return self.send_error(400)
        jar = _auth.own_cookies(self.headers.get('Cookie', ''))
        key = _auth.sha(jar['pp_mfa']) if 'pp_mfa' in jar else None
        with _base.LOGIN:
            now = time.time()
            if now < _base.LOCKED[0]:
                return self.reply(429, 'too many failed logins: try again in 15 minutes')
            p = _base.MFA_PENDING.get(key)
            if p is None or now >= p['exp']:
                _base.MFA_PENDING.pop(key, None)
                return self.reply(401, 'the code step has expired: log in again')

            def check(s):
                u = _auth.users_of(s).get(p['user'])
                if u is None or u.get('epoch') != p['epoch']:
                    return None
                return _auth.mfa_passes(u, code, now)
            try:
                ok = _auth.change_store(check)
            except OSError:
                return self.reply(503, 'the login store cannot be read or written: no login was completed')
            if ok is None:
                del _base.MFA_PENDING[key]
                return self.reply(401, 'the password changed: log in again')
            if not ok:
                return self.failed('wrong code', now)
            del _base.MFA_PENDING[key]
            _base.FAILS.clear()
            try:
                cookies = _auth.start_session(p['user'], p['epoch'], p['trust'], p['label'], now, True, jar.get('pp_device'))
            except OSError:
                return self.reply(503, 'the login store cannot be read or written: no login was completed')
        if cookies is None:
            return self.reply(401, 'the password changed: log in again')
        self.logged_in(cookies + [_auth.cookie('pp_mfa', '', 0)])

    def logged_in(self, cookies):
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', '2')
        for c in cookies:
            self.send_header('Set-Cookie', c)
        self.end_headers()
        self.wfile.write(b'ok')

    def logout(self):
        """POST /logout: ends this browser's login on the server (end_session) and clears its cookies; each device
        dropped is audited. Same origin check as /login; a body is read and not used. A browser with no login gets
        the same 200, so a second logout is no error; but one that still sends a pp_device cookie (a stale one too)
        gets 503 when the login store cannot be read or written, as its device may not be removed."""
        if not self.own_page():
            return self.send_error(403)
        length = self.headers.get('Content-Length', '0')
        if not length.isdigit() or int(length) > _base.MAX_LOGIN_BODY:
            return self.send_error(413)
        self.rfile.read(int(length))
        try:
            with _base.LOGIN:
                dropped = _auth.end_session(_auth.own_cookies(self.headers.get('Cookie', '')))
        except OSError:
            return self.reply(503, 'the login store cannot be read or written: no trusted device was removed')
        for name, device in dropped:
            _auth.audit(name, 'logout', name, device=device)
        self.logged_in([_auth.cookie('pp_session', '', 0), _auth.cookie('pp_device', '', 0), _auth.cookie('pp_term', '', 0)])

    def users_get(self, path):
        """GET /me: the logged-in user's own record. GET /users: every user's (admin only, 403 for a member). Never a
        hash, a salt, a device's token hash or a setup token. LOCAL's own record is its name and role alone, with
        local: true (it has no password, MFA or devices); /users carries the "No login on this device" setting. The
        device this request logged in by (authed()'s login_device) has current: true. setupExpires: setup_expires()."""
        store = read_store()
        live = _auth.setup_expires(store)
        user = self.authed(store)
        if not user:
            return self.reply(401, 'log in to see users')
        users = users_of(store)
        if path == '/users' and role_of(store, user) != 'admin':
            return self.reply(403, 'only an admin manages users')
        here = self.login_device

        def shown(name, u):
            return {'user': name, 'role': u.get('role'), 'created': u.get('created'), 'lastLogin': u.get('lastLogin'),
                    'mfa': bool(u.get('mfa')), 'password': bool(u.get('hash')), 'setupExpires': live.get(name),
                    'devices': sorted(({'id': i, 'label': d.get('label'), 'created': d.get('created'), 'used': d.get('used'),
                                        'current': name == user and i == here}
                                       for i, d in devices_of(u).items() if isinstance(d, dict)), key=lambda d: str(d['created']))}
        if path == '/me':
            headers = {'Cache-Control': 'no-store'}
            try:  # the host main /control steers, so a test can see the running server's is its own before a POST
                headers['X-Conveyor-Main'] = _control.conveyor_host()[2]
            except ValueError:
                pass
            me = {'user': LOCAL, 'role': 'admin', 'local': True} if user == LOCAL else shown(user, users[user])
            return self.json_reply(200, me, headers)
        self.json_reply(200, {'me': user, 'users': [shown(n, users[n]) for n in sorted(users)], _base.NO_LOGIN_HERE: _auth.no_login_here(store)},
                        {'Cache-Control': 'no-store'})

    def users_post(self, path):
        """POST /me {action: password, old, new | mfa-setup | mfa-on, code | mfa-off | revoke, device}: a user's own
        password, MFA (mfa-setup replies {secret, uri}; mfa-on, {recovery}: each shown this once) and devices.
        POST /users {action, user, role?, device?}: add (a setup link), role, reset (a setup link; ends their sessions),
        mfa-off, revoke, remove; {action: no-login-here, on}: the "No login on this device" setting; admin only, 403 for
        a member. LOCAL has no account to change at /me (409). Each names its user (as: sent_for()); each is audited."""
        if not self.own_page():
            return self.send_error(403)
        store = read_store()
        user = self.authed(store)
        if not user:
            return self.reply(401, 'log in to manage users')
        if path == '/users' and role_of(store, user) != 'admin':
            return self.reply(403, 'only an admin manages users')
        if path == '/me' and user == LOCAL:
            return self.reply(409, 'this device has no password, authenticator or devices: it needs no login')
        # /me's password change carries the old and the new password, each as long as /setup and /login take one.
        body = self.json_body(2 * MAX_LOGIN_BODY if path == '/me' else MAX_USERS_BODY)
        if body is None:
            return None
        action = body.get('action')
        if not isinstance(action, str):
            return self.send_error(400)
        return Users._user_action(self, path, user, action, body)

    def _user_action(self, path, user, action, body):
        if path == '/me':
            keys = {'password': {'action', 'old', 'new'}, 'mfa-off': {'action'}, 'revoke': {'action', 'device'},
                    'mfa-setup': {'action'}, 'mfa-on': {'action', 'code'}}.get(action)
            if keys is None or set(body) - {'as'} != keys or not all(isinstance(body[k], str) for k in keys):
                return self.send_error(400)
            name, role, device = user, None, body.get('device')
            if action == 'password' and password_problem(body['new'], user):
                return self.reply(400, password_problem(body['new'], user))
        elif action == 'no-login-here':
            if set(body) - {'as'} != {'action', 'on'} or not isinstance(body['on'], bool):
                return self.send_error(400)
            name, role, device = LOCAL, None, None
        else:
            keys = {'add': {'role'}, 'role': {'role'}, 'revoke': {'device'}}.get(action, set()) | {'action', 'user'}
            if action not in ('add', 'role', 'reset', 'mfa-off', 'revoke', 'remove') or set(body) - {'as'} != keys \
                    or not all(isinstance(body[k], str) for k in keys):
                return self.send_error(400)
            name, role, device = body['user'], body.get('role'), body.get('device')
        return Users._change_user(self, path, user, action, body, name, role, device)

    def _change_user(self, path, user, action, body, name, role, device):
        def act(store):
            # Checked again under the store's lock: a login ended, a role taken away or a password reset refuses it.
            users = users_of(store)
            if self.authed(store) != user:
                raise Refused('log in to manage users', 401)
            if path == '/users' and role_of(store, user) != 'admin':
                raise Refused('only an admin manages users', 403)
            _auth.sent_for(store, user, body)
            if action == 'no-login-here':
                store[NO_LOGIN_HERE] = body['on']
                return {'done': action, NO_LOGIN_HERE: body['on']}
            if action == 'password':
                if not password_ok(store, user, body['old']):
                    # 403, not 401: the user is logged in, and the page sends a 401 to /login.
                    raise Refused('the current password is wrong', 403)
                return set_hash(store, need(store, name), body['new'])
            if action == 'mfa-setup':
                return mfa_setup(users[user], user)
            if action == 'mfa-on':
                return {'recovery': mfa_on(users[user], body['code'], time.time())}
            token = user_action(store, action, name, role, device)
            return {'link': '/setup#' + token, 'expires': _auth.setup_expires(store)[name]} if token else {'done': action}
        try:
            shown = change_store(act)
        except Refused as e:
            return self.reply(e.code, str(e))
        except OSError:  # the store, or its folder, that cannot be read or written: change_store changed nothing
            return self.reply(503, 'the login store cannot be read or written: no change was made')
        if action in ('revoke', 'remove'):
            _webpush.prune_removed(user=name, device=device if action == 'revoke' else None)
        elif action in ('role', 'no-login-here', 'mfa-on', 'mfa-off', 'reset', 'password'):
            _webpush.wake_sessions()
        audit(user, 'set-password' if action == 'password' else action, name, **({'role': role} if role else {}),
              **({'device': device} if device else {}), **({'on': body['on']} if action == 'no-login-here' else {}))
        print(f'dashboard: user {action} {name} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        self.json_reply(200, shown or {'done': action})

    def mfa_qr(self):
        """GET /me/qr: the QR code (SVG) of the logged-in user's MFA setup under way, when the query names them (qr_pending)."""
        user = self.authed()
        try:
            pending = _auth.qr_pending(user, urllib.parse.urlsplit(self.path).query)
        except _auth.Refused as e:
            return self.reply(e.code, str(e))
        uri = totp(mfa_key().decrypt(pending.encode()).decode()).provisioning_uri(name=user, issuer_name=MFA_ISSUER)
        out = io.BytesIO()
        segno.make(uri, error='m').save(out, kind='svg', scale=6, border=4, dark='#000', light='#fff')
        body = out.getvalue()
        self.send_response(200)
        self.send_header('Content-Type', 'image/svg+xml')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def board_cert(self):
        """GET /conveyor.cer: the Board's public TLS certificate (never the key) for installing on an iPhone."""
        if not self.authed():
            return self.reply(401, 'log in to get the certificate')
        try:
            with open(_base.CERT, 'rb') as f:
                body = f.read()
        except OSError:
            return self.reply(404, 'no certificate: run dashboard_server.py make-cert')
        if b'PRIVATE KEY' in body:
            return self.reply(500, 'certificate file holds a private key; refusing to send it')
        self.send_response(200)
        self.send_header('Content-Type', 'application/x-x509-ca-cert')
        self.send_header('Content-Disposition', 'attachment; filename="conveyor.cer"')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def setup_password(self):
        """POST /setup {token, password}: a setup link sets its user's password, once, within SETUP_TTL."""
        if not self.own_page():
            return self.send_error(403)
        body = self.json_body(MAX_LOGIN_BODY)
        if body is None:
            return None
        if set(body) != {'token', 'password'} or not all(isinstance(body[k], str) for k in body):
            return self.send_error(400)
        rec = read_store().get('setups', {}).get(sha(body['token'])) or {}  # its user's name is in the login body
        if password_problem(body['password'], rec.get('user', '')):
            return self.reply(400, password_problem(body['password'], rec.get('user', '')))

        def use(store):
            drop_setups(store)  # the expired ones
            rec = store['setups'].pop(sha(body['token']), None)
            if rec is None or rec.get('user') not in users_of(store):
                return None
            set_hash(store, store['users'][rec['user']], body['password'])
            return rec['user']
        try:
            name = _auth.change_store(use)
        except OSError:  # the store, or its folder, that cannot be read or written: change_store changed nothing
            return self.reply(503, 'the login store cannot be read or written: no password was set')
        if name is None:
            return self.reply(410, 'this setup link has been used or has expired: ask an admin for a new one')
        audit(name, 'setup', name)
        self.reply(200, 'password set: log in')
