# SPDX-License-Identifier: Apache-2.0
"""Users, through dashboard_server.py's handler in this process (dashboard_handlers.py). An admin manages every user
from the Board; a member uses the Board and manages only their own password, MFA and devices. The server refuses a
member every user-management route (403). Each user-management action is audited, with no secret in the line. MFA is
each user's choice: TOTP per RFC 6238 as authenticator apps read it (SHA-1, 6 digits, 30 s), through pyotp."""
import base64
import datetime
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import time
import unittest
import urllib.parse
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import (
    AU,
    AUTH,
    HM,
    LOG,
    OUT,
    PW,
    RULINGS,
    L,
    M,
    act,
    calls,
    ds,
    fresh_control,
    pyotp,
)

PW2, PW3 = 'ana horse battery', 'bo horse battery'
STAMP = re.compile(r'^[0-9-]{10}T[0-9:]{8}Z$')


def ua(jar, action, user, key=None, value=None):
    """POST /users {action, user[, key: value]} as the page sends it, naming the user it shows (as)."""
    return dh.post('/users', dict({'action': action, 'user': user, 'as': dh.as_of(jar)}, **({key: value} if key else {})), jar)


def me(jar, body):
    """POST /me as the page sends it: as, the user it shows, unless body names one."""
    return dh.post('/me', {'as': dh.as_of(jar), **body}, jar)


def qr(jar, sent=None):
    """GET /me/qr as the page asks it: the user it shows (sent, else GET /me's) and created in the query."""
    sent = dh.as_of(jar) if sent is None else sent
    return dh.get('/me/qr?' + urllib.parse.urlencode({k: v for k, v in sent.items() if v is not None}), jar)


def setup_with(link, password):
    return dh.post('/setup', {'token': link[len('/setup#'):], 'password': password})


def audit_after(n):
    return ','.join('{by} {action} {user}'.format(**r) for r in map(json.loads, dh.lines(AU)[n:]))


class Users(unittest.TestCase):
    def setUp(self):
        self.enterContext(mock.patch.dict(os.environ, XDG_CACHE_HOME=os.path.join(M, 'cache')))
        dh.fresh()
        dh.control_setup()
        self.ct = dh.login(trust=True, label='control-test')[1]
        dh.restart()
        self.adm = dh.login(label='admin-test')[1]

    def status(self, jar, path='/index.html'):
        return dh.get(path, jar).status

    def test_login_page_loads_the_focus_helpers_with_no_login(self):
        # Bug: login.html loads focus.js (the Board's focus helpers) before login.js; behind the login, the login
        # page's script stops at its first focus call. The login page's files load with no login; the Board does not.
        paths = ('/focus.js', '/refusals.js', '/parts/ct-push.js', '/login.js', '/index.html')
        self.assertEqual([self.status(None, p) for p in paths], [200, 200, 200, 200, 302])

    def test_manifest_and_icons_public_and_linked(self):
        # Bug it catches (#4576): manifest/icons return 404 or wrong MIME type, require login, are omitted from
        # page_files(), or pages fail to link them / block manifest loading via CSP.
        assets = (
            ('/manifest.webmanifest', 'application/manifest+json'),
            ('/icon-180.png', 'image/png'),
            ('/icon-192.png', 'image/png'),
            ('/icon-512.png', 'image/png'),
        )
        for route, _ in assets:
            shutil.copy(os.path.join(dh.VIEW, route[1:]), OUT)
        for jar in (None, self.adm):
            for route, ctype in assets:
                r = dh.get(route, jar)
                self.assertEqual((r.status, r.headers.get_content_type()), (200, ctype), f'{route} logged_in={jar is not None}')
        manifest = dh.get('/manifest.webmanifest', None).json()
        self.assertEqual(manifest.get('name'), 'Conveyor')
        self.assertEqual(manifest.get('short_name'), 'Conveyor')
        self.assertEqual(manifest.get('display'), 'standalone')
        self.assertEqual(manifest.get('start_url'), '/')
        self.assertEqual(manifest.get('scope'), '/')
        self.assertEqual({i['sizes'] for i in manifest.get('icons', ())}, {'180x180', '192x192', '512x512'})
        for page, prefix, has_csp in (('index.html', '', True), ('login.html', '', True), ('terminal.html', '/', False)):
            html = dh.read(os.path.join(dh.VIEW, page))
            self.assertIn(f'<link rel="manifest" href="{prefix}manifest.webmanifest">', html, page)
            self.assertIn(f'<link rel="apple-touch-icon" sizes="180x180" href="{prefix}icon-180.png">', html, page)
            if has_csp:
                self.assertIn("manifest-src 'self'", html, page)
        service_sh = os.path.join(os.path.dirname(dh.VIEW), 'scripts', 'dashboard_service.sh')
        proc = subprocess.run(
            ['bash', '-c', '. "$1" && (cd "$2" && page_files .)', '_', service_sh, dh.VIEW],
            check=True, capture_output=True, text=True,
        )
        listed = set(proc.stdout.splitlines())
        for name in ('manifest.webmanifest', 'icon-180.png', 'icon-192.png', 'icon-512.png'):
            self.assertIn(name, listed)

    def test_certificate_requires_server_auth_and_is_served_only_to_signed_in_users(self):
        # Bug it catches (#4576): cli_make_cert omits extendedKeyUsage=serverAuth (iOS refuses to trust), cert_problem
        # keeps an old cert without serverAuth, or GET /conveyor.cer leaks the key or serves logged-out callers.
        tls = os.path.join(dh.A, 'dashboard-tls')
        cert, key = os.path.join(tls, 'cert.pem'), os.path.join(tls, 'key.pem')
        os.makedirs(tls, mode=0o700, exist_ok=True)
        with mock.patch.object(ds, 'TLS', tls), mock.patch.object(ds, 'CERT', cert), mock.patch.object(ds, 'KEY', key), \
                mock.patch.object(ds._base, 'CERT', cert), mock.patch.object(ds._base, 'KEY', key), \
                mock.patch.object(ds._auth, 'TLS', tls), mock.patch.object(ds._auth, 'CERT', cert), mock.patch.object(ds._auth, 'KEY', key):
            # Make an older-style certificate without extendedKeyUsage=serverAuth.
            subprocess.run(['openssl', 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256',
                            '-pkeyopt', 'ec_param_enc:named_curve', '-nodes', '-days', '825',
                            '-keyout', key, '-out', cert, '-subj', '/CN=old.local',
                            '-addext', 'subjectAltName=DNS:old.local,DNS:localhost,IP:127.0.0.1'],
                           check=True, capture_output=True, text=True)
            self.assertIn('serverAuth', ds.cert_problem() or '')
            dh.quiet(ds.cli_make_cert, False)
            self.assertIsNone(ds.cert_problem())
            out = subprocess.run(['openssl', 'x509', '-in', cert, '-noout', '-text'], check=True, capture_output=True, text=True).stdout
            self.assertIn('TLS Web Server Authentication', out)
            dates = subprocess.run(['openssl', 'x509', '-in', cert, '-noout', '-dates'], check=True, capture_output=True, text=True).stdout
            nb = datetime.datetime.strptime(re.search(r'notBefore=(.+)', dates).group(1).strip(), '%b %d %H:%M:%S %Y %Z')
            na = datetime.datetime.strptime(re.search(r'notAfter=(.+)', dates).group(1).strip(), '%b %d %H:%M:%S %Y %Z')
            self.assertLessEqual((na - nb).days, 825)
            # Logged-out callers are refused; logged-in callers get only the public cert.
            self.assertEqual(dh.get('/conveyor.cer', None).status, 401)
            r = dh.get('/conveyor.cer', self.adm)
            self.assertEqual((r.status, r.headers.get_content_type()), (200, 'application/x-x509-ca-cert'))
            self.assertIn('attachment', r.headers.get('Content-Disposition', ''))
            with open(cert, 'rb') as f:
                self.assertEqual(r.body, f.read())
            self.assertNotIn(b'PRIVATE KEY', r.body)
            # Even if cert.pem were mistakenly replaced with a private key, refuse to serve it.
            with open(key, 'rb') as src, open(cert, 'wb') as dst:
                dst.write(src.read())
            refused = dh.get('/conveyor.cer', self.adm)
            self.assertEqual(refused.status, 500)
            self.assertNotIn(b'PRIVATE KEY', refused.body)

    def test_signed_out_address_goes_with_the_login(self):
        # Bug: a signed-out Board link (a release's notes: /?project=…&version=…) was sent to a bare /login, so signing
        # in opened the Board's start, not the notes. The redirect names the address (next=) for login.js to go back to.
        got = [dh.get(p).headers.get('Location') for p in ('/?project=acme%2Fapp&version=1.2.0', '/')]
        self.assertEqual(got, ['/login?next=%2F%3Fproject%3Dacme%252Fapp%26version%3D1.2.0', '/login'], 'signed_out_address_goes_with_the_login')

    def test_users_list_the_live_setup_link(self):
        # Bug: no way for the Board to tell a used setup link from a new one: a user who set a password with it and
        # was reset again by another admin waits for a link again, and the Board offered the used one, which /setup
        # refuses. An add or a reset replies when its link ends; GET /users lists that while it is the live link.
        def listed():
            return next(u['setupExpires'] for u in dh.get('/users', self.adm).json()['users'] if u['user'] == 'cy')
        first = ua(self.adm, 'add', 'cy', 'role', 'member').json()
        self.assertEqual(listed(), first['expires'], 'users_list_the_live_setup_link')
        self.assertEqual(setup_with(first['link'], PW3).status, 200)
        self.assertIsNone(listed(), 'a_used_setup_link_is_listed_no_more')
        again = ua(self.adm, 'reset', 'cy').json()
        self.assertEqual((listed(), again['expires'] != first['expires']), (again['expires'], True), 'a_reset_lists_its_new_link_not_the_used_one')

    def member(self, name, password, label):
        """name added by the admin and set up through its link, then logged in trusting a browser of its own."""
        r = ua(self.adm, 'add', name, 'role', 'member')
        self.assertEqual(r.status, 200, repr(r))
        self.assertEqual(setup_with(r.json()['link'], password).status, 200)
        return dh.login(trust=True, label=label, password=password, user=name)[1]

    def audit_holds_no_secret(self, n, want, secrets):
        rows = [json.loads(x) for x in dh.lines(AU)]
        for r in rows:
            self.assertEqual(set(r) - {'action', 'by', 'device', 'role', 'time', 'user'}, set(), f'audit_log_says_who_what_whom_when: {r}')
            self.assertRegex(r['time'], STAMP)
        self.assertEqual('{by} {action} {user} {role}'.format(**rows[0]), 'cli add max admin')
        self.assertEqual(audit_after(n), want, 'audit_log_says_who_what_whom_when')
        self.assertEqual(stat.S_IMODE(os.stat(AU).st_mode), 0o600, 'audit_log_is_private')
        for u in dh.store()['users'].values():
            secrets += [u.get('hash'), u.get('salt')]
        for s in filter(None, secrets):
            self.assertNotIn(s, dh.read(AU) + LOG.getvalue(), 'audit_line_holds_no_secret: a password, hash or link token is in the audit log or the server log')

    def test_users(self):
        au0 = len(dh.lines(AU))
        ana, link, link_bo = self.users_added()
        self.users_member_refused(ana)
        longpw = self.users_own_account(ana)
        self.users_act_as(ana)
        self.audit_holds_no_secret(au0, 'max add ana,ana setup ana,max add bo,ana mfa-off ana,ana set-password ana,ana set-password ana,ana set-password ana',
                                   [PW, PW2, PW3, longpw, link[len('/setup#'):], link_bo[len('/setup#'):]])

    def users_added(self):
        """ana added from the Board and set up through her link, logged in trusting her phone; bo added, his link
        expired: (ana's jar, her link, his link)."""
        # Add from the Board: a one-time setup link (no password shown or sent); the new user sets their own, then logs in.
        r = ua(self.adm, 'add', 'ana', 'role', 'member')
        link = r.json()['link']
        self.assertRegex(link, r'^/setup#.{41}', f'admin_adds_a_user_with_a_setup_link: {r!r}')
        u = dh.store()['users']['ana']
        self.assertEqual([u['role'], 'hash' in u, u['mfa'], u['lastLogin']], ['member', False, False, None], 'admin_adds_a_user_with_a_setup_link')
        self.assertEqual(dh.login(password=PW2, user='ana')[0].status, 401, 'added_user_has_no_password_until_setup')
        self.assertEqual(dh.get('/setup').status, 200, 'setup_page_is_public')
        self.assertEqual(setup_with(link, 'short').status, 400, 'setup_refuses_a_short_password')
        self.assertEqual(setup_with(link, PW2).status, 200, 'setup_link_sets_the_password')
        self.assertEqual(setup_with(link, 'another password').status, 410, 'setup_link_works_once')
        r, ana = dh.login(trust=True, label='ana-phone', password=PW2, user='ana')
        self.assertEqual((r.status, self.status(ana)), (200, 200), 'added_user_logs_in_after_setup')
        self.assertRegex(dh.store()['users']['ana']['lastLogin'], STAMP, 'login_records_last_login')
        # A setup link lasts 24 h: one past that is refused.
        link_bo = ua(self.adm, 'add', 'bo', 'role', 'member').json()['link']
        left = next(s['exp'] - time.time() for s in dh.store()['setups'].values() if s['user'] == 'bo')
        self.assertTrue(86000 < left <= 86400, f'setup_link_lasts_24_hours: {left} s left')
        dh.edit_store(lambda st: [s.update(exp=1) for s in st['setups'].values()])
        self.assertEqual(setup_with(link_bo, PW3).status, 410, 'setup_link_expires')
        self.assertNotIn('hash', dh.store()['users']['bo'], 'setup_link_expires')
        return ana, link, link_bo

    def users_member_refused(self, ana):
        # A member: GET /me is their own record; every user-management route is 403, and nothing in the store moves.
        r = dh.get('/me', ana)
        j = r.json()
        self.assertEqual((r.status, j['user'], j['role'], [d['label'] for d in j['devices']]), (200, 'ana', 'member', ['ana-phone']), 'member_sees_their_own_record')
        self.assertRegex(j['devices'][0]['used'], STAMP)
        self.assertNotRegex(r.text, 'sha|hash|salt', 'member_sees_their_own_record')
        # Of a user's trusted devices, only the one a request comes from is marked current, by its session alone or by its
        # device cookie alone; on another browser (the admin's) none is. Bug: every device read alike, so a user could
        # revoke the one in use.
        tablet = dh.login(trust=True, label='ana-tablet', password=PW2, user='ana')[1]
        for jar, here in ((ana, 'ana-phone'), (tablet, 'ana-tablet')):
            for c in ('pp_session', 'pp_device'):
                marks = {d['label']: d['current'] for d in dh.get('/me', jar.only(c)).json()['devices']}
                self.assertEqual(marks, {'ana-phone': here == 'ana-phone', 'ana-tablet': here == 'ana-tablet'},
                                 f'own_device_is_marked_current: GET /me from {here} with {c} alone')
        seen = next(u for u in dh.get('/users', self.adm).json()['users'] if u['user'] == 'ana')
        self.assertEqual([d['current'] for d in seen['devices']], [False, False], 'own_device_is_marked_current: GET /users from the admin browser')
        before = dh.read(AUTH)
        self.assertEqual(dh.get('/users', ana).status, 403, 'member_refused_the_users_list')
        for b in ('add zed role admin', 'role ana role admin', 'role max role member', 'reset max', 'mfa-off max', 'revoke max device all', 'remove max', 'remove bo'):
            self.assertEqual(ua(ana, *b.split()).status, 403, f'member_refused_every_user_action: {b}')
        self.assertEqual(dh.read(AUTH), before, 'member_refused_every_user_action: the store changed')
        # Where a release's suite runs sends the release commit to that machine: a member's change is refused and reaches
        # no host; Check the box, which only reads, answers a member, with --no-create (bug: it could create a devbox).
        for b in ('suite-machine ssh box.example.com', 'suite-machine devbox', 'suite-machine local', 'suite-machine actions --machines 12', 'suite-workflow-add', 'suite-workflow-merge 418'):
            fresh_control()
            self.assertEqual((dh.ctl(act(*b.split()), ana).status, calls()), (403, ''), f'member_refused_the_suite_machine: {b}')
        fresh_control()
        self.assertEqual((dh.ctl(act('suite-machine-check'), ana).status, calls()), (200, f'CONVEYOR_MAIN={HM} suite-machine check --json --no-create'),
                         'member_may_check_the_suite_machine')
        # Bug it catches (#4613): release-run fixcards must be accepted by _release_ok so File fix cards works.
        import tempfile

        import dashboard_server_control as _ctrl
        import dashboard_server_suite as _suite
        self.assertTrue(_ctrl.control_ok({'action': 'release-run', 'args': ['fixcards', '1.24.0'], 'repo': 'app'}),
                        'release_run_fixcards_accepted')
        # Bug it catches (#4613): Merge #n must refuse any PR that workflow add did not open, verify it changes only the
        # workflow file matching suite-machine workflow show, use gh_run() for tracker.authRef, and merge with --match-head-commit.
        with tempfile.TemporaryDirectory() as td:
            log = os.path.join(td, 'calls.log')
            conv_path = os.path.join(td, 'conveyor.sh')
            gh_path = os.path.join(td, 'gh')
            wf_yaml = 'name: Conveyor release suite\non:\n  workflow_dispatch:\n'
            wf_b64 = base64.b64encode(wf_yaml.encode()).decode()
            wf_tampered_b64 = base64.b64encode(b'name: Tampered\non:\n  push:\n').decode()
            proj_dir = os.path.join(td, 'proj')
            os.makedirs(os.path.join(proj_dir, '.conveyor'), exist_ok=True)
            with open(os.path.join(proj_dir, '.conveyor', 'project.json'), 'w') as f:
                f.write(json.dumps({'tracker': {'type': 'github', 'authRef': 'test-gh'}}))
            xdg_dir = os.path.join(td, 'xdg')
            auth_dir = os.path.join(xdg_dir, 'conveyor')
            os.makedirs(auth_dir, mode=0o700, exist_ok=True)
            auth_path = os.path.join(auth_dir, 'tracker-auth.json')
            with open(auth_path, 'w') as f:
                f.write(json.dumps({'version': 1, 'refs': {'test-gh': {'type': 'github', 'method': 'env', 'host': 'github.com', 'envVar': 'TEST_GH_AUTH'}}}))
            os.chmod(auth_path, 0o600)
            # stub: simulates conveyor.sh suite-machine check/workflow show and gh-write pr merge
            with open(conv_path, 'w') as f:
                f.write(
                    '#!/usr/bin/env bash\n'
                    'echo "conv:$*" >> "$TEST_LOG"\n'
                    'if [ "$1" = suite-machine ] && [ "$2" = check ]; then printf "%s\\n" "$TEST_CHECK_JSON"; exit 1; fi\n'
                    'if [ "$1" = suite-machine ] && [ "$2" = workflow ] && [ "$3" = show ]; then printf "%s" "$TEST_WF_YAML"; exit 0; fi\n'
                    'exit 0\n'
                )
            # stub: simulates gh api for repo, PR metadata, PR files, and PR workflow contents; requires GH_TOKEN from gh_run()
            with open(gh_path, 'w') as f:
                f.write(
                    '#!/usr/bin/env bash\n'
                    'echo "gh:tok=${GH_TOKEN:+set}:$*" >> "$TEST_LOG"\n'
                    'if [ "${GH_TOKEN:-}" != "secret-from-authref" ]; then echo "missing GH_TOKEN" >&2; exit 1; fi\n'
                    'if [[ "$2" == "repos/o/r" ]]; then printf \'{"default_branch":"main"}\\n\'; exit 0; fi\n'
                    'if [[ "$2" == "repos/o/r/pulls/418" ]]; then printf "%s\\n" "$TEST_PR_JSON"; exit 0; fi\n'
                    'if [[ "$2" == "repos/o/r/pulls/418/files?per_page=2" ]]; then printf "%s\\n" "$TEST_FILES_JSON"; exit 0; fi\n'
                    'if [[ "$2" == "repos/o/r/contents/.github/workflows/conveyor-suite.yml?ref=abc123" ]]; then printf "%s\\n" "$TEST_CONTENT_JSON"; exit 0; fi\n'
                    'exit 1\n'
                )
            os.chmod(conv_path, 0o755)
            os.chmod(gh_path, 0o755)
            repo_root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
            script = _suite.suite_workflow_script('suite-workflow-merge', ['418'], f'bash {conv_path}', repo_root, proj_dir)
            env = dict(os.environ, PATH=f'{td}:{os.environ.get("PATH", "")}', XDG_CONFIG_HOME=xdg_dir, TEST_LOG=log, TEST_WF_YAML=wf_yaml, TEST_GH_AUTH='secret-from-authref')
            one_file = [{'filename': '.github/workflows/conveyor-suite.yml', 'status': 'added'}]
            ok_content = {'type': 'file', 'encoding': 'base64', 'path': '.github/workflows/conveyor-suite.yml', 'content': wf_b64 + '\n'}
            bad_content = dict(ok_content, content=wf_tampered_b64)
            wrong = {'workflow': {'state': 'in_pr', 'pr': 999, 'url': 'https://github.com/o/r/pull/999'}}
            r1 = subprocess.run(['bash', '-c', script], env=dict(env, TEST_CHECK_JSON=json.dumps(wrong), TEST_PR_JSON='{}', TEST_FILES_JSON='[]', TEST_CONTENT_JSON='{}'), capture_output=True, text=True, check=False)
            self.assertEqual(r1.returncode, 2, f'wrong PR number refused: {r1.stderr}')
            self.assertNotIn('gh-write pr merge', dh.read(log))
            right = {'workflow': {'state': 'in_pr', 'pr': 418, 'url': 'https://github.com/o/r/pull/418'}}
            open(log, 'w').close()
            bad_pr = {'number': 418, 'state': 'open', 'changed_files': 1, 'head': {'ref': 'other/branch', 'sha': 'abc123', 'repo': {'full_name': 'o/r'}}, 'base': {'ref': 'main'}}
            r2 = subprocess.run(['bash', '-c', script], env=dict(env, TEST_CHECK_JSON=json.dumps(right), TEST_PR_JSON=json.dumps(bad_pr), TEST_FILES_JSON=json.dumps(one_file), TEST_CONTENT_JSON=json.dumps(ok_content)), capture_output=True, text=True, check=False)
            self.assertEqual(r2.returncode, 2, f'changed head branch refused: {r2.stderr}')
            self.assertNotIn('gh-write pr merge', dh.read(log))
            open(log, 'w').close()
            ok_pr = {'number': 418, 'state': 'open', 'changed_files': 1, 'head': {'ref': 'conveyor/suite-workflow', 'sha': 'abc123', 'repo': {'full_name': 'o/r'}}, 'base': {'ref': 'main'}}
            two_files = one_file + [{'filename': 'evil.sh', 'status': 'added'}]
            r_files = subprocess.run(['bash', '-c', script], env=dict(env, TEST_CHECK_JSON=json.dumps(right), TEST_PR_JSON=json.dumps(ok_pr), TEST_FILES_JSON=json.dumps(two_files), TEST_CONTENT_JSON=json.dumps(ok_content)), capture_output=True, text=True, check=False)
            self.assertEqual(r_files.returncode, 2, f'extra changed file refused: {r_files.stderr}')
            self.assertNotIn('gh-write pr merge', dh.read(log))
            open(log, 'w').close()
            r_cnt = subprocess.run(['bash', '-c', script], env=dict(env, TEST_CHECK_JSON=json.dumps(right), TEST_PR_JSON=json.dumps(ok_pr), TEST_FILES_JSON=json.dumps(one_file), TEST_CONTENT_JSON=json.dumps(bad_content)), capture_output=True, text=True, check=False)
            self.assertEqual(r_cnt.returncode, 2, f'tampered workflow content refused: {r_cnt.stderr}')
            self.assertNotIn('gh-write pr merge', dh.read(log))
            open(log, 'w').close()
            r3 = subprocess.run(['bash', '-c', script], env=dict(env, TEST_CHECK_JSON=json.dumps(right), TEST_PR_JSON=json.dumps(ok_pr), TEST_FILES_JSON=json.dumps(one_file), TEST_CONTENT_JSON=json.dumps(ok_content)), capture_output=True, text=True, check=False)
            self.assertEqual(r3.returncode, 0, f'matching workflow PR merges: {r3.stderr}')
            self.assertIn('gh:tok=set:api repos/o/r', dh.read(log))
            self.assertIn('gh-write pr merge 418 --repo o/r --merge --match-head-commit abc123', dh.read(log))
        # Bug it catches (#4613 E1): suite-workflow-show must return the full multi-line YAML and log no ruling row.
        fresh_control()
        wf_full = 'name: Conveyor release suite\non:\n  workflow_dispatch:\n  # last line\n'
        with mock.patch.object(dh.ds, 'run_script', return_value=subprocess.CompletedProcess([], 0, wf_full, '')):
            r_show = dh.ctl(act('suite-workflow-show'), ana)
        self.assertEqual((r_show.status, r_show.body.decode()), (200, wf_full.strip()), 'suite_workflow_show_returns_full_yaml')
        self.assertNotIn('suite-workflow-show', dh.read(dh.RULINGS) if os.path.exists(dh.RULINGS) else '', 'suite_workflow_show_logs_no_ruling')
        # A member's preset actions carry the member's mark, so an apply, putback or Undo keeps the suite machine (bug:
        # a member set where the release suite runs through a preset, past the admin's suite-machine action); an
        # admin's carry none.
        member_calls = os.path.join(dh.F, 'member-calls')
        for jar, want in ((ana, 'preset apply night --version 2\n'), (self.adm, None)):
            fresh_control()
            self.assertEqual((dh.ctl(act('preset', 'apply', 'night', '--version', '2'), jar).status,
                              dh.read(member_calls) if os.path.exists(member_calls) else None), (200, want), 'member_preset_keeps_the_suite_machine')
        # An action that is not a string is a bad request, not a crash (a list cannot be looked up in the action table).
        self.assertEqual(me(ana, {'action': []}).status, 400, 'malformed_own_action_is_400')
        self.assertEqual(dh.post('/users', {'action': [], 'user': 'example'}, self.adm).status, 400, 'malformed_user_action_is_400')
        self.assertEqual(dh.read(AUTH), before, 'malformed_user_action_is_400: the store changed')

    def users_own_account(self, ana):
        # A member manages their own devices, MFA and password only.
        maxdev = dh.device_id('control-test')
        self.assertEqual(me(ana, {'action': 'revoke', 'device': maxdev}).status, 409, 'member_cannot_revoke_anothers_device')
        self.assertEqual(dh.device_id('control-test'), maxdev, 'member_cannot_revoke_anothers_device')
        dh.edit_store(lambda st: st['users']['ana'].update(mfa=True))
        self.assertEqual((me(ana, {'action': 'mfa-off'}).status, dh.store()['users']['ana']['mfa']), (200, False), 'member_turns_off_own_mfa')
        # A wrong current password must not be 401, which sends the page to /login.
        self.assertEqual(me(ana, {'action': 'password', 'old': 'wrong password', 'new': PW3}).status, 403, 'own_password_needs_the_current_one')
        self.assertEqual(me(ana, {'action': 'password', 'old': PW2, 'new': PW3}).status, 200, 'member_sets_own_password')
        r, ana2 = dh.login(password=PW3, user='ana')
        self.assertEqual((r.status, dh.login(password=PW2, user='ana')[0].status), (200, 401), 'member_sets_own_password')
        # {"user":"ana","password":"","trust":false,"label":""} is 53 bytes, so 4043 characters is the longest password
        # that logs in. It can be set, and changed both to and from (old and new travel in one body).
        longpw = 'a' * 4043
        self.assertEqual(me(ana2, {'action': 'password', 'old': PW3, 'new': longpw}).status, 200, 'long_password_can_be_changed')
        r, ana2 = dh.login(label='', password=longpw, user='ana')
        self.assertEqual(r.status, 200, 'long_password_can_be_changed: login')
        self.assertEqual(me(ana2, {'action': 'password', 'old': longpw, 'new': PW3}).status, 200, 'long_password_can_be_changed: back')
        r, ana2 = dh.login(password=PW3, user='ana')
        self.assertEqual(r.status, 200, 'long_password_can_be_changed: login after')
        # One /me's 8192-byte body carries but /login's 4096 does not is refused, and the sessions and password stay.
        self.assertEqual(me(ana2, {'action': 'password', 'old': PW3, 'new': 'a' * 5000}).status, 400, 'own_password_too_long_to_log_in_with_refused')
        self.assertEqual((self.status(ana2), dh.login(password=PW3, user='ana')[0].status), (200, 200), 'own_password_too_long_to_log_in_with_refused')
        return longpw

    def users_act_as(self, ana):
        # One browser: the admin logs in trusting it, then ana logs in without trust. The admin's device cookie must go,
        # or once ana's session ends that browser is the admin again with no password asked.
        shared = dh.Jar()
        self.assertEqual(dh.login(shared, True, 'shared', send=shared)[0].status, 200)
        self.assertIn('pp_device', shared)
        self.assertEqual(dh.login(shared, False, 'shared', PW3, 'ana', send=shared)[0].status, 200)
        self.assertNotIn('pp_device', shared, "switch_user_clears_device_cookie: the admin's device cookie outlived ana's untrusted login")
        self.assertEqual(self.status(shared.only('pp_device')), 302, 'switch_user_clears_device_cookie')
        # A Board action records the acting user: the approval line, the log line and the ruling row name ana.
        fresh_control()
        dh.write(os.path.join(dh.F, 'waiting'), '12\n')
        self.assertEqual(dh.ctl(act('approve', '12'), ana).status, 200, 'board_action_records_the_user')
        self.assertRegex(dh.read(os.path.join(dh.F, 'gh-body')), r'(?m)^Visible change approved: Quinn, .* \(Board user ana\)$', 'board_action_records_the_user')
        self.assertIn('dashboard: control approve 12 by ana from ', LOG.getvalue(), 'board_action_records_the_user: no log line names ana')
        g = dh.last_row(RULINGS)
        self.assertEqual((g['question'], g['user'], g['source']), ('Board control: approve 12', 'ana', 'dashboard'), 'board_action_logs_a_ruling_naming_the_user')
        dh.write(L, dh.dec('d-ana', dh.ASKED, 'Question for d-ana?'))
        self.assertEqual(dh.post('/answer', dh.ans('d-ana', 'go'), ana).status, 200, 'answer_records_the_user')
        self.assertEqual(dh.last_row(RULINGS)['user'], 'ana', 'answer_records_the_user')

    def test_refusals_show_reasons_instead_of_html_without_changing_origin_or_login_denials(self):
        body = dh.ans('d-bad', 'two\nlines')
        for path, sent, status, reason in (
                ('/login', {'user': 'ana', 'password': 'example', 'trust': True, 'label': 'office\u00a0phone'}, 400, 'device name'),
                ('/answer', body, 400, 'one line'),
                ('/answer', '{', 400, 'JSON'),
                ('/answer', 'x' * (ds.MAX_ANSWER_BODY + 1), 413, 'too large'),
                ('/control', {}, 400, 'action'),
                ('/api/plans/missing', {}, 404, 'find'),
                ('/unknown', {}, 403, 'POST')):
            r = dh.post(path, sent, self.adm)
            self.assertEqual((r.status, r.headers.get_content_type()), (status, 'text/plain'), (path, r))
            self.assertIn(reason, r.text)
            self.assertNotIn('<', r.text)
        foreign = dh.post('/answer', body, self.adm, origin='https://other.example.com')
        self.assertEqual((foreign.status, foreign.headers.get_content_type()), (403, 'text/html'))
        self.assertIn('Forbidden', foreign.text)
        signed_out = dh.post('/answer', body)
        self.assertEqual((signed_out.status, signed_out.text), (401, 'log in to answer'))

    def test_wrong_content_type_from_the_board_does_not_get_the_foreign_origin_html(self):
        r = dh.post('/answer', {}, self.adm, ctype='text/plain')
        self.assertEqual((r.status, r.headers.get_content_type()), (403, 'text/plain'))
        self.assertIn('application/json', r.text)
        for jar, origin in ((self.adm, 'https://other.example.com'), (None, dh.U)):
            r = dh.post('/answer', {}, jar, origin=origin, ctype='text/plain')
            self.assertEqual((r.status, r.headers.get_content_type()), (403, 'text/html'))

    def test_pasted_answer_saves_spaces_and_keeps_joined_emoji_without_allowing_controls(self):
        dh.write(L, dh.dec('d-paste', dh.ASKED, 'Proceed?'))
        for char in ('\x00', '\r', '\n', '\u2028', '\u2029'):
            line = 'one' + char + 'two'
            self.assertEqual(dh.post('/answer', dh.ans('d-paste', line), self.adm).status, 400, repr(line))
            self.assertFalse(ds.control_ok(act('test-issue', 'a.py', line, 'body')), repr(line))
        pasted = 'go\u00a0now\t👩‍💻'
        # A batch must pass normalized titles and bodies to the host for every file.
        issues = act('test-issue', 'a.py', pasted, 'first\n' + pasted, 'b.py', 'a\tb', 'c\u2003d')
        self.assertTrue(ds.control_ok(issues))
        self.assertEqual(issues['args'], ['a.py', 'go now 👩‍💻', 'first\ngo now 👩‍💻', 'b.py', 'a b', 'c d'])
        self.assertFalse(ds.control_ok(act('comment-retry', '12', 'bad\x07body')))
        self.assertEqual(dh.post('/answer', dh.ans('d-paste', pasted), self.adm).status, 200)
        self.assertEqual(dh.last_row(L)['answer'], 'go now 👩‍💻')

    def test_admins(self):
        ana = self.member('ana', PW3, 'ana-phone')
        ana2 = dh.login(password=PW3, user='ana')[1]
        link_bo = ua(self.adm, 'add', 'bo', 'role', 'member').json()['link']
        au0 = len(dh.lines(AU))
        # An admin's actions. A role change ends that user's sessions (a session-only cookie is refused); reset ends theirs only.
        session = ana2.only('pp_session')
        self.assertEqual(self.status(session), 200)
        self.assertEqual((ua(self.adm, 'role', 'ana', 'role', 'admin').status, dh.store()['users']['ana']['role']), (200, 'admin'), 'admin_makes_a_user_admin')
        self.assertEqual((self.status(session), self.status(self.adm)), (302, 200), 'role_change_ends_that_users_sessions')
        r = dh.get('/users', ana)
        self.assertEqual((r.status, [u['user'] for u in r.json()['users']]), (200, ['ana', 'bo', 'max']), 'an_admin_lists_users')
        self.assertEqual(ua(self.adm, 'role', 'ana', 'role', 'member').status, 200, 'admin_makes_a_user_member')
        session = dh.login(password=PW3, user='ana')[1].only('pp_session')
        r = ua(self.adm, 'reset', 'ana')
        link = r.json()['link']
        self.assertTrue(link.startswith('/setup#'), f'admin_resets_a_password: {r!r}')
        self.assertEqual((self.status(session), self.status(self.adm)), (302, 200), 'reset_ends_that_users_sessions_only')
        self.assertEqual((dh.login(password=PW3, user='ana')[0].status, setup_with(link, PW3).status, dh.login(password=PW3, user='ana')[0].status),
                         (401, 200, 200), 'reset_password_is_set_through_its_link')
        ana3 = dh.login(password=PW3, user='ana')[1]
        dh.edit_store(lambda st: st['users']['ana'].update(mfa=True))
        self.assertEqual((ua(self.adm, 'mfa-off', 'ana').status, dh.store()['users']['ana']['mfa']), (200, False), 'admin_turns_off_a_users_mfa')
        device = ana.only('pp_device')
        self.assertEqual((self.status(device), ua(self.adm, 'revoke', 'ana', 'device', 'all').status, self.status(device), dh.devices('ana')),
                         (200, 200, 302, []), 'admin_revokes_a_users_devices')
        # The last admin cannot be removed or made a member; a removed user's sessions and devices end at once.
        for r, case in ((ua(self.adm, 'role', 'max', 'role', 'member'), 'last_admin_cannot_be_demoted'), (ua(self.adm, 'remove', 'max'), 'last_admin_cannot_be_removed')):
            self.assertEqual((r.status, 'last admin' in r.text), (409, True), f'{case}: {r!r}')
        ana4 = dh.login(trust=True, label='ana-phone-4', password=PW3, user='ana')[1]
        self.assertEqual(self.status(ana4), 200)
        self.assertEqual((ua(self.adm, 'remove', 'ana').status, 'ana' in dh.store()['users']), (200, False), 'admin_removes_a_user')
        self.assertEqual([self.status(j) for j in (ana4, ana4.only('pp_device'), ana3)], [302] * 3, 'removed_users_sessions_and_devices_end_at_once')
        # The command line, for the first user and recovery: add, set-role, mfa-off, devices, remove; the last user stays.
        self.assertIsNone(dh.cli_add('cy', PW3, admin=True), 'cli_add_user_admin')
        self.assertEqual(dh.store()['users']['cy']['role'], 'admin', 'cli_add_user_admin')
        self.assertIsNone(dh.quiet(ds.cli_action, 'role', 'cy', 'member'))
        self.assertEqual(dh.store()['users']['cy']['role'], 'member', 'cli_set_role')
        self.assertIsNotNone(dh.quiet(ds.cli_action, 'role', 'max', 'member'), 'cli_last_admin_cannot_be_demoted')
        dh.edit_store(lambda st: st['users']['cy'].update(mfa=True))
        self.assertIsNone(dh.quiet(ds.cli_action, 'mfa-off', 'cy'))
        self.assertEqual(dh.store()['users']['cy']['mfa'], False, 'cli_mfa_off')
        # A removed user's name given again is a new user: the removed one's session does not come back with it.
        self.assertIsNone(dh.cli_add('dee', PW3))
        r, dee = dh.login(password=PW3, user='dee')
        self.assertEqual(r.status, 200, 'reused_name: dee could not log in')
        self.assertIsNone(dh.quiet(ds.cli_action, 'remove', 'dee'))
        self.assertIsNone(dh.cli_add('dee', PW3))
        self.assertEqual(self.status(dee), 302, 'reused_name_does_not_revive_the_removed_users_sessions')
        for name in ('dee', 'cy', 'bo'):
            self.assertIsNone(dh.quiet(ds.cli_action, 'remove', name), f'cli_remove_user: {name}')
        why = dh.quiet(ds.cli_action, 'remove', 'max')
        self.assertIn('last user', why or '', 'last_user_cannot_be_removed')
        self.assertEqual(list(dh.store()['users']), ['max'], 'last_user_cannot_be_removed')
        self.audit_holds_no_secret(au0, 'max role ana,max role ana,max reset ana,ana setup ana,max mfa-off ana,max revoke ana,max remove ana,cli add cy,'
                                   'cli role cy,cli mfa-off cy,cli add dee,cli remove dee,cli add dee,cli remove dee,cli remove cy,cli remove bo',
                                   [PW, PW3, link[len('/setup#'):], link_bo[len('/setup#'):]])

    def test_user_action_rechecks_its_login_under_the_lock(self):
        # A request whose login ends while its body is on its way changes nothing: an admin made a member mid-request
        # adds no one, and a password reset mid-request is not overwritten with a password checked against the old one.
        self.member('bo', PW3, 'bo-phone')
        ds.change_store(lambda st: ds.set_hash(st, st['users']['bo'], 'bo old password'))

        def run(user, path, body, meanwhile):
            tok = 'race-' + user
            ds.SESSIONS[ds.sha(tok)] = {'exp': time.time() + 60, 'epoch': ds.read_store()['users'][user]['epoch'], 'device': None, 'user': user}
            codes = []
            h = type('H', (), {})()
            h.headers, h.client_address = {'Cookie': 'pp_session=' + tok}, ('192.0.2.1', 0)
            h.own_page = lambda: True
            h.authed = lambda store=None: ds.Handler.authed(h, store)
            h.this_device = lambda store: ds.Handler.this_device(h, store)
            h.json_body = lambda limit: (ds.change_store(meanwhile), body)[1]
            h.reply = lambda code, text, headers=None: codes.append(code)
            h.json_reply = lambda code, data: codes.append(code)
            ds.Handler.users_post(h, path)
            return codes[0]
        a = run('max', '/users', {'action': 'add', 'user': 'intruder', 'role': 'admin'},
                lambda st: (ds.user_action(st, 'role', 'bo', 'admin'), ds.user_action(st, 'role', 'max', 'member')))
        self.assertEqual((a, 'intruder' in dh.store()['users']), (401, False), 'user_action_rechecks_its_login_under_the_lock: demoted admin adds')
        ds.change_store(lambda st: (ds.user_action(st, 'role', 'max', 'admin'), ds.user_action(st, 'role', 'bo', 'member')))
        b = run('bo', '/me', {'action': 'password', 'old': 'bo old password', 'new': 'bo new password'}, lambda st: ds.user_action(st, 'reset', 'bo'))
        self.assertEqual((b, 'hash' in dh.store()['users']['bo']), (401, False), 'user_action_rechecks_its_login_under_the_lock: reset mid-request')

    def test_a_write_for_another_user_than_the_login_is_refused(self):
        # Bug: a tab still showing a member's Account, after an admin logged in in another tab, sends Set up
        # authenticator with the admin's cookie, and the server answers the admin's new secret, which the tab draws for
        # the member. The page names the user it shows (as); the server refuses the write for any other login.
        bo = self.member('bo', PW3, 'bo-phone')
        as_bo = {'user': 'bo', 'created': dh.get('/me', bo).json()['created']}
        as_max = {'user': 'max', 'created': dh.get('/me', self.adm).json()['created']}
        n = len(dh.lines(AU))
        r = me(self.adm, {'action': 'mfa-setup', 'as': as_bo})
        self.assertEqual((r.status, b'secret' in r.body), (409, False), 'mfa-setup sent for bo with max\'s cookie: no secret')
        self.assertNotIn('totpPending', dh.store()['users']['max'], 'no setup started for max')
        self.assertEqual(me(self.adm, {'action': 'mfa-on', 'code': '123456', 'as': as_bo}).status, 409, 'mfa-on sent for bo')
        r = dh.post('/users', {'action': 'add', 'user': 'cy', 'role': 'member', 'as': as_bo}, self.adm)
        self.assertEqual((r.status, b'link' in r.body, 'cy' in dh.store()['users']), (409, False, False), 'a /users write sent for bo')
        self.assertEqual(me(self.adm, {'action': 'mfa-setup', 'as': {**as_max, 'created': '2020-01-01T00:00:00Z'}}).status, 409,
                         'a write sent for an earlier account of the same name')
        self.assertEqual(audit_after(n), '', 'nothing refused is audited')
        # Each shape of as other than {user: str, created: str or null} is refused.
        for odd in ('max', None, [], {'user': 'max'}, {**as_max, 'role': 'admin'}, {'user': 'max', 'created': 1}, {'user': 1, 'created': None}):
            self.assertEqual(me(self.adm, {'action': 'mfa-setup', 'as': odd}).status, 400, f'as: {odd!r}')
        # A tab loaded before writes named their user sends no as: refused too, or it acts for the cookie's user (max)
        # and the old member's tab draws max's secret.
        r = dh.post('/me', {'action': 'mfa-setup'}, self.adm)
        self.assertEqual((r.status, b'secret' in r.body, b'reload' in r.body), (400, False, True), 'mfa-setup with no as from an old tab')
        r = dh.post('/users', {'action': 'add', 'user': 'cy', 'role': 'member'}, self.adm)
        self.assertEqual((r.status, b'link' in r.body, 'cy' in dh.store()['users']), (400, False, False), 'a /users write with no as')
        self.assertNotIn('totpPending', dh.store()['users']['max'], 'no odd or missing as starts a setup')
        # The shown user's own write still acts.
        r = me(self.adm, {'action': 'mfa-setup', 'as': as_max})
        self.assertEqual((r.status, b'secret' in r.body), (200, True), 'mfa-setup sent for max with max\'s cookie')
        self.assertEqual(dh.post('/users', {'action': 'add', 'user': 'cy', 'role': 'member', 'as': as_max}, self.adm).status, 200)

    def test_the_qr_for_another_user_than_the_login_is_refused(self):
        # Bug: a member's tab whose mfa-setup answer came after an admin logged in in another tab asked GET /me/qr with
        # the admin's cookie, and the server drew the admin's pending secret as a QR in the member's wizard. The page
        # names the user it shows in the query; the server refuses the QR for any other login.
        bo = self.member('bo', PW3, 'bo-phone')
        as_bo = {'user': 'bo', 'created': dh.get('/me', bo).json()['created']}
        as_max = {'user': 'max', 'created': dh.get('/me', self.adm).json()['created']}
        self.assertEqual(me(self.adm, {'action': 'mfa-setup'}).status, 200, 'max has a setup under way')
        r = qr(self.adm, as_bo)
        self.assertEqual((r.status, '<svg' in r.text), (409, False), 'the QR asked for bo with max\'s cookie')
        r = qr(self.adm, {**as_max, 'created': '2020-01-01T00:00:00Z'})
        self.assertEqual((r.status, '<svg' in r.text), (409, False), 'the QR asked for an earlier account of the same name')
        # No user named (a page loaded before the QR named one), or a query of any other shape: refused.
        for q in ('', '?t=1', '?user=max&user=max', '?user=max&created=a&created=b', '?user=max&role=admin', '?created=x'):
            r = dh.get('/me/qr' + q, self.adm)
            self.assertEqual((r.status, '<svg' in r.text), (400, False), f'GET /me/qr{q}')
        r = qr(self.adm, as_max)
        self.assertEqual((r.status, '<svg' in r.text), (200, True), 'the QR asked for max with max\'s cookie')
        self.assertEqual(dh.get(f"/me/qr?user=max&created={urllib.parse.quote(as_max['created'])}&t=1", self.adm).status, 200,
                         'the page\'s cache-busting t is allowed')

    def test_board_action_rechecks_its_login_after_the_body(self):
        # A Board action whose user is removed while its body is on its way runs nothing: no control reaches the host,
        # no answer reaches decision.sh. Bug: the login was checked only before the body was read.
        ran = []

        def run(path, body):
            ds.change_store(lambda st: ds.user_action(st, 'add', 'gone', 'member'))
            tok = 'race-gone'
            ds.SESSIONS[ds.sha(tok)] = {'exp': time.time() + 60, 'epoch': ds.read_store()['users']['gone']['epoch'], 'device': None, 'user': 'gone'}
            codes = []

            class Body:
                def read(self, n):
                    ds.change_store(lambda st: ds.user_action(st, 'remove', 'gone'))
                    return body
            h = type('H', (), {})()
            h.path, h.command, h.rfile, h.client_address = path, 'POST', Body(), ('192.0.2.1', 0)
            h.headers = {'Cookie': 'pp_session=' + tok, 'Content-Length': str(len(body))}
            h.own_page = lambda: True
            h.authed = lambda store=None: ds.Handler.authed(h, store)
            h.this_device = lambda store: ds.Handler.this_device(h, store)
            h.reply = lambda code, text, headers=None: codes.append(code)
            h.send_error = lambda code: codes.append(code)
            h.control = lambda: ds.Handler.control(h)
            ds.Handler.do_POST(h)
            return codes[0]
        with mock.patch.object(ds, 'run_script', lambda args, timeout, env=None: ran.append(args[0]) or (_ for _ in ()).throw(OSError('must not run'))):
            got = (run('/control', b'{"action":"pause","args":[],"repo":"sample"}'),
                   run('/answer', b'{"id":"d-race","answer":"yes","askedAt":"2026-10-18T12:00:00Z","repo":"sample"}'), ran)
        self.assertEqual(got, (401, 401, []), 'board_action_rechecks_its_login_after_the_body: control status, answer status, ran')

    def test_plugin_note_rechecks_its_login_after_the_body(self):
        # Bug: plugin_note() checked the login only before the body was read, so a session an admin revoked while
        # a Dismiss body was on its way still removed the note here and ran note-drop on the build machine.
        self.member('bo', PW3, 'bo-phone')
        notes = os.path.join(dh.TOP, 'plugin-bugs.md')
        line = '- 2026-12-03 a note to dismiss'
        dh.write(notes, f'# Plugin problems\n{line}\n')
        bugs = {'panels': {'health': {'data': {'pluginBugs': [{'file': notes, 'repo': 'sample'}]}}}}
        dh.write(os.path.join(OUT, 'data.js'), f'window.DATA = {json.dumps(bugs)};\n')
        tok, dropped, codes = 'race-bo', [], []
        ds.SESSIONS[ds.sha(tok)] = {'exp': time.time() + 60, 'epoch': dh.store()['users']['bo']['epoch'],
                                    'device': dh.device_id('bo-phone'), 'user': 'bo'}
        h = type('H', (), {})()
        h.headers, h.client_address, h.directory = {'Cookie': 'pp_session=' + tok}, ('192.0.2.1', 0), OUT
        h.own_page = lambda: True
        h.authed = lambda store=None: ds.Handler.authed(h, store)
        h.this_device = lambda store: ds.Handler.this_device(h, store)
        h.json_body = lambda limit: (ds.change_store(lambda st: ds.user_action(st, 'revoke', 'bo', device='all')),
                                     {'file': notes, 'line': line})[1]
        h.reply = lambda code, text, headers=None: codes.append(code)
        h.send_error = codes.append
        h.note_act = lambda *a: ds.Handler.note_act(h, *a)
        h.note_remove = lambda *a: ds.Handler.note_remove(h, *a)
        h.note_drop_far = lambda line, repos: dropped.append(line)
        ds.Handler.plugin_note(h, 'dismiss')
        self.assertEqual((codes, line in dh.lines(notes), dropped), ([401], True, []),
                         f'plugin_note_rechecks_its_login_after_the_body: POST /plugin-dismiss {{file, line: {line!r}}}, session '
                         'revoked mid-body: reply codes, note still here, note-drop runs')


class Mfa(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def test_totp_rfc6238_vectors_window_and_replay(self):
        # Bugs: a code accepted outside the step either side of now, or twice (a replay). RFC 6238 Appendix B, SHA-1:
        # the seed "12345678901234567890", 8 digits; the server's 6-digit codes are their last 6.
        seed = base64.b32encode(b'12345678901234567890').decode()
        vec = {59: '94287082', 1111111109: '07081804', 1111111111: '14050471', 1234567890: '89005924', 2000000000: '69279037', 20000000000: '65353130'}
        self.assertTrue(all(pyotp.TOTP(seed, digits=8, digest=hashlib.sha1, interval=30).at(t) == c for t, c in vec.items()), '8-digit vectors')
        self.assertTrue(all(ds.totp(seed).at(t) == c[-6:] for t, c in vec.items()), '6-digit vectors')
        now, t = 1234567890, ds.totp(seed)
        st = now // 30
        self.assertEqual([ds.totp_step(seed, t.generate_otp(st + d), now, -1) for d in (-2, -1, 0, 1, 2)], [None, st - 1, st, st + 1, None], 'the window')
        self.assertIsNone(ds.totp_step(seed, t.generate_otp(st), now, st), 'replay')
        self.assertEqual(ds.totp_step(seed, t.generate_otp(st + 1), now, st), st + 1, 'the next step')

    def test_mfa(self):
        secret, code, bad, recovery = self.mfa_turned_on()
        # Login with MFA on: the password gives no session, only the code step; the next step's code logs in, once.
        taken = dh.store()['users']['mia']['totpStep']
        r, mia2 = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, sorted(mia2), dh.get('/index.html', mia2).status), (202, ['pp_mfa'], 302), 'mfa_password_alone_opens_nothing')
        c = code(taken + 1)
        self.assertEqual((dh.code_with(mia2, c).status, dh.get('/index.html', mia2).status), (200, 200), 'mfa_valid_code_logs_in')
        r, mia3 = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(mia3, c).status, dh.get('/index.html', mia3).status), (202, 401, 302), 'mfa_reused_code_refused')
        self.assertEqual(dh.code_with(dh.Jar(), c).status, 401, 'mfa_code_without_a_password_step_refused')
        # A recovery code works once in place of a code, typed with or without its dashes; a trusted device then skips both steps.
        r, mia4 = dh.login(trust=True, label='mia-phone', password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(mia4, recovery[0].replace('-', '')).status, len(dh.store()['users']['mia']['recovery'])),
                         (202, 200, 9), 'mfa_recovery_code_works')
        r, mia5 = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(mia5, recovery[0]).status), (202, 401), 'mfa_recovery_code_works_once')
        device = mia4.only('pp_device')
        self.assertEqual(dh.get('/index.html', device).status, 200, 'mfa_trusted_device_skips_the_code')
        # The code step finds its pp_mfa cookie among other apps' cookies that Python's cookie parser rejects.
        r, miaf = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(miaf, recovery[1], dh.among_foreign(miaf)).status), (202, 200), 'mfa_code_step_among_foreign_cookies')
        # Lockout: two wrong passwords, a right one (which does not clear the count while the code is owed), then three
        # wrong codes make LOCK_AFTER, one of them not ASCII (counted like any other): every login is refused until it
        # lifts. A restart starts the count at 0.
        dh.restart()
        for _ in range(2):
            self.assertEqual(dh.login(password='wrong password here', user='mia')[0].status, 401, 'lockout: a wrong password')
        r, mia6 = dh.login(password=PW2, user='mia')
        self.assertEqual(r.status, 202, 'lockout: the password step')
        for c in (bad, 'é', bad):
            self.assertEqual(dh.code_with(mia6, c).status, 401, f'lockout: the wrong code {c!r}')
        self.assertEqual((dh.login(password=PW2, user='mia')[0].status, dh.login()[0].status), (429, 429), 'mfa_code_failures_count_toward_lockout')
        # MFA off (from the account): the secret and recovery codes go, and the password alone logs in again.
        dh.restart()
        self.assertEqual(me(device, {'action': 'mfa-off'}).status, 200, 'mfa_off_drops_the_secret')
        u = dh.store()['users']['mia']
        self.assertEqual([u['mfa'], 'totp' in u, 'recovery' in u, 'totpStep' in u], [False, False, False, False], 'mfa_off_drops_the_secret')
        self.assertEqual(dh.login(password=PW2, user='mia')[0].status, 200, 'mfa_off_drops_the_secret: login')
        self.assertNotIn(secret, LOG.getvalue() + dh.read(AU) + dh.read(AUTH), 'mfa_secret_never_logged')

    def test_reenroll_keeps_the_codes_until_verified(self):
        # Bug: a re-enroll that needs the codes off first, so a setup given up (Cancel) leaves the account with no MFA
        # and its authenticator and recovery codes dead. The setup gives a new secret; the codes in use work until
        # mfa-on verifies it, then the new secret and new recovery codes replace them.
        secret, _, _, recovery = self.mfa_turned_on()
        r, mia = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(mia, recovery[0]).status), (202, 200), 'reenroll: mia logs in')
        before = dh.store()['users']['mia']
        r = me(mia, {'action': 'mfa-setup'})
        new = r.json()['secret']
        self.assertEqual((r.status, new != secret, qr(mia).status), (200, True, 200), 'reenroll_gives_a_new_secret_while_on')
        u = dh.store()['users']['mia']
        self.assertEqual([u['mfa'], u['totp'], u['recovery']], [True, before['totp'], before['recovery']], 'reenroll_keeps_the_codes_in_use')
        r, mia2 = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(mia2, recovery[1]).status), (202, 200), 'reenroll_given_up_leaves_the_recovery_codes_working')
        r = me(mia, {'action': 'mfa-on', 'code': pyotp.TOTP(new).now()})
        self.assertEqual((r.status, len(r.json()['recovery'])), (200, 10), 'reenroll_verified_gives_new_recovery_codes')
        u = dh.store()['users']['mia']
        self.assertEqual([u['mfa'], u['totp'] != before['totp'], 'totpPending' in u, len(u['recovery'])], [True, True, False, 10], 'reenroll_verified_replaces_the_secret')
        r, mia3 = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.code_with(mia3, recovery[2]).status), (202, 401), 'reenroll_verified_ends_the_old_recovery_codes')

    def mfa_turned_on(self):
        """mia added, and her MFA turned on from her account: (the secret, its code generator, a wrong code, the
        recovery codes)."""
        self.assertIsNone(dh.cli_add('mia', PW2), 'mfa: mia could not be added')
        r, mia = dh.login(password=PW2, user='mia')
        self.assertEqual((r.status, dh.get('/index.html', mia).status), (200, 200), 'mfa_off_logs_in_with_the_password_alone')
        self.assertEqual(me(mia, {'action': 'mfa-on', 'code': '123456'}).status, 409, 'mfa_on_needs_a_setup_first')
        r = me(mia, {'action': 'mfa-setup'})
        secret = r.json()['secret']
        self.assertRegex(secret, r'^[A-Z2-7]{32}$', 'mfa_setup_gives_the_secret_and_uri')
        self.assertEqual(r.json()['uri'], f'otpauth://totp/Conveyor:mia?secret={secret}&issuer=Conveyor', 'mfa_setup_gives_the_secret_and_uri')
        u = dh.store()['users']['mia']
        self.assertEqual([u['mfa'], 'totpPending' in u, 'totp' in u], [False, True, False], 'mfa_secret_is_kept_encrypted_with_a_0600_key')
        self.assertNotIn(secret, dh.read(AUTH))
        self.assertEqual(stat.S_IMODE(os.stat(os.path.join(dh.A, 'dashboard-mfa.key')).st_mode), 0o600, 'mfa_secret_is_kept_encrypted_with_a_0600_key')
        r = qr(mia)
        self.assertEqual((r.status, r.headers.get_content_type(), '<svg' in r.text), (200, 'image/svg+xml', True), 'mfa_setup_shows_a_qr')
        self.assertEqual(qr(None, {'user': 'mia', 'created': None}).status, 401, 'mfa_qr_needs_the_login')
        code = pyotp.TOTP(secret).generate_otp
        s0 = int(time.time()) // 30
        bad = f'{(int(code(s0)) + 1) % 1000000:06d}'
        # A code that is not ASCII is a wrong code too (compare_digest raised on it); a lone surrogate is valid JSON
        # that no str.encode() takes: each refused as a wrong code, not a crash of the request.
        for c, case in ((bad, 'mfa_on_needs_one_valid_code'), ('é', 'mfa_on_refuses_a_non_ascii_code'), ('\ud800', 'mfa_on_refuses_a_lone_surrogate_code')):
            r = dh.post('/me', f'{{"action":"mfa-on","code":{json.dumps(c)},"as":{json.dumps(dh.as_of(mia))}}}', mia)
            self.assertEqual((r.status, dh.store()['users']['mia']['mfa']), (403, False), f'{case}: {r!r}')
        r = me(mia, {'action': 'mfa-on', 'code': code(s0)})
        recovery = r.json()['recovery']
        self.assertEqual((r.status, len(recovery), len(set(recovery))), (200, 10, 10), 'mfa_on_with_a_valid_code_gives_10_recovery_codes')
        u, raw = dh.store()['users']['mia'], dh.read(AUTH)
        self.assertEqual([u['mfa'], 'totp' in u, 'totpPending' in u, len(u['recovery'])], [True, True, False, 10], 'mfa_on_keeps_only_hashes_and_the_encrypted_secret')
        for s in recovery + [c.replace('-', '').replace(' ', '') for c in recovery] + [secret]:
            self.assertNotIn(s, raw, 'mfa_on_keeps_only_hashes_and_the_encrypted_secret')
        self.assertEqual(qr(mia).status, 404, 'mfa_secret_is_not_shown_again_once_on')
        return secret, code, bad, recovery

    def test_no_secret_in_files(self):
        # Nothing secret is written down: not the password, not either cookie, in the served folder, the logs, the
        # unsent folder or the store.
        r, jar = dh.login(trust=True, label='secret-7')
        self.assertEqual(r.status, 200)
        files = [os.path.join(d, f) for top in (OUT, os.path.join(M, 'dashboard-unsent')) for d, _, fs in os.walk(top) for f in fs]
        text = ''.join(dh.read(p) for p in files + [RULINGS, AUTH, L]) + LOG.getvalue()
        for s in (PW, jar['pp_session'], jar['pp_device']):
            self.assertNotIn(s, text, 'no_secret_in_files: a secret is written in plain text')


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
