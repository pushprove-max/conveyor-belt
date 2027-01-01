# SPDX-License-Identifier: Apache-2.0
import base64
import json
import os
import shutil
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

import dashboard_handlers as h

# Load the collector up to its command table. Use the same kept parts as a live publish.
PUBLISH = r'''
source <(sed '/^case "${1:-}" in/,$d' "$0")
set -e
NOW=1796817600
RUN=$(mktemp -d "$OUT/run.XXXXXX")
cd "$RUN"
cat > conveyor.json
echo '{"limit":null}' > limit.json
echo '{"decisions":null,"unsent":[]}' > decisions.json
echo '{"records":[{"repo":"sample","fast":{"present":true,"ahead":7}}]}' > lanes.json
foremen conveyor.json > foremen.json
publish
'''


class Units(unittest.TestCase):
    def setUp(self):
        h.fresh()
        h.control_setup()
        out = Path(h.OUT)
        for file in ('pulse.html', 'actions.json'):
            shutil.copy(Path(h.VIEW) / file, out)
        (out / 'cache').mkdir()
        # Bug it catches (d06270844): remote host.json must not probe records[].main locally; foremen() reads
        # $OUT/foremen/<repo> when no local checkout matches, ignoring any stale session under h.HM.
        fm = out / 'foremen' / 'sample'
        fm.mkdir(parents=True, exist_ok=True)
        at = '2026-12-09T12:00:00Z'
        (fm / 'session').write_text(f'fm-side {at}\n')
        (fm / 'waiter.pid').write_text('42 abc123 41 fm-side\n')
        (fm / 'watchers.down').write_text('watch-limit.sh\n')
        stale_fm = Path(h.HM, 'conveyor/state/foreman')
        stale_fm.mkdir(parents=True, exist_ok=True)
        (stale_fm / 'session').write_text(f'fm-stale {at}\n')
        h.write(os.path.join(h.BIN, 'ps'), '''#!/bin/sh
echo "42 41 bash /conveyor/foreman/waiter.sh"
echo "43 42 python3 -m pylib.foreman.watch_conveyor"
''', 0o755)
        parts = json.loads(Path(h.HERE, 'units-actions.json').read_text())['panels']
        needs = parts['needs']['data']['cards']
        yes, blocked = needs['waiting'][0], needs['blocked'][0]
        h.write(os.path.join(h.F, 'waiting'), str(yes['issue']))
        for c in (yes, blocked):
            c['card'] = f"c20261209T120000-sample-{c['issue']}"
        debug = parts['tests']['data']['testActions']
        debug['actions'][0]['round'] = 'abcdef012345'
        self.snap = {
            'time': at, 'day': at[:10], 'needsYou': {**needs, 'before': []}, 'testActions': debug,
            'queue': {'next': [], 'order': []}, 'belt': [], 'landed': [], 'landedCount': 0,
            'health': {'loop': True, 'builderCap': 3, 'blocked': [], 'waiting': [], 'stuck': [], 'unpushed': []},
            'control': {'mode': 'pause'}, 'cost': {'today': 0, 'week': 0, 'cards': [], 'landedAfter': {}},
        }

    def _page_reply(self, url, body, jar, evidence):
        if url.startswith('/ws/feed'):
            reply = h.feed_socket(jar, url)
            self.assertEqual(reply.status, 101)
            return list(h.feed_messages(reply))
        if body:
            reply = h.ctl(body, jar, path=url)
        else:
            with patch.object(h.ds, 'run_script', evidence):
                reply = h.get(url, jar)
        self.assertEqual(reply.status, 200, f'{url} {body}: {reply}')
        return reply.text

    def test_published_changes_and_requests_reach_the_other_end(self):
        # A hand-built panel or a permissive fetch stub hides dropped fields and invalid card or round IDs.
        _, jar = h.login()
        snap = self.snap
        yes = snap['needsYou']['waiting'][0]

        def publish():
            record = {'repo': 'sample', 'steered': True, 'snap': snap}
            subprocess.run(['bash', '-c', PUBLISH, h.SCRIPTS + '/dashboard.sh'], check=True,
                           env=dict(os.environ, CONVEYOR_DASHBOARD_DIR=h.OUT),
                           input=json.dumps({'host': 'buildhost', 'reachable': True, 'records': [record]}), text=True)

        publish()
        feed = h.ds.Feed(h.OUT)
        wait = feed.wait

        # Deliver a second publication at the stream's wait, then disconnect without a timer or a socket.
        def advance(version, timeout):
            if version is not None:
                if snap['belt']:
                    raise BrokenPipeError
                snap['belt'] = [
                    {'issue': 19, 'card': 'c19', 'title': 'Read inputs', 'step': 'build',
                     'live': {'action': 'Read: inputs.js'}},
                    {'issue': 21, 'card': 'c21', 'title': 'Check inputs', 'step': 'test',
                     'track': {'at': 3, 'tests': {'done': 3, 'of': 8}}},
                ]
                snap['queue']['order'] = [{'issue': 22, 'title': 'Next input'}]
                snap['landed'] = [{'issue': 20, 'card': 'c20', 'title': 'Saved input', 'time': snap['time']}]
                snap.update(landedCount=1, control={'mode': 'run'}, metrics={'rates': {'h24': {'cardsPerHour': 6}}})
                publish()
                feed.look()
            return wait(version, 0)

        def evidence(args, timeout, env=None):
            flag, repo, *ids = args[2:]
            self.assertEqual(repo, 'sample')
            if flag == '--shot':
                self.assertEqual(ids[0], yes['card'])
                body = base64.b64encode(ids[1].encode()).decode()
            elif flag == '--debug':
                self.assertEqual(ids, ['abcdef012345'])
                body = json.dumps({'debuggers': [{'text': 'debug output'}]})
            else:
                self.assertEqual((flag, ids), ('--excerpts', [yes['card']]))
                body = json.dumps({'excerpts': [{'at': yes['files']['paths'][0], 'from': 184, 'lines': ['saved source']}]})
            return subprocess.CompletedProcess(args, 0, body)

        feed.wait = advance
        with patch.object(h.ds, 'FEED', [feed]), subprocess.Popen(
            ['node', str(Path(h.HERE, 'units-chain.mjs'))], text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE
        ) as page:
            try:
                for line in page.stdout:
                    url, body = json.loads(line)
                    reply = self._page_reply(url, body, jar, evidence)
                    print(json.dumps(reply), file=page.stdin, flush=True)
            finally:
                page.stdin.close()
            self.assertEqual(page.wait(), 0)

    def test_framing_headers_for_pulse_login_and_board(self):
        # Bug it catches (#3717): /pulse lacked frame-ancestors 'self' for /terminal embedding, /login or /index.html
        # lacked frame-ancestors 'none', or CSP weakened /pulse script-src.
        import gzip

        pulse_page = (Path(h.VIEW) / 'pulse.html').read_bytes()
        login_page = (Path(h.VIEW) / 'login.html').read_bytes()
        shutil.copy(Path(h.VIEW) / 'terminal.html', Path(h.OUT))
        accept = [('Accept-Encoding', 'gzip')]
        _, jar = h.login()
        # A member must neither see the push and merge buttons nor dispatch their requests directly.
        self.assertIsNone(h.cli_add('member', h.PW))
        _, member = h.login(user='member')
        controls = {
            'push-now': h.act('push-now'),
            'merge-pr': h.act('merge-pr', '12'),
            'full-test-push': h.act('full-test', 'push'),
            'push-anyway': h.act('push-anyway', 'a' * 40),
        }
        for cookies, allowed in ((jar, True), (member, False)):
            ids = {a['id'] for a in json.loads(h.get('/actions.json', cookies).body)}
            self.assertIn('pause', ids)
            self.assertIn('full-test', ids)
            for action in controls:
                self.assertEqual(action in ids, allowed, action)
        for action, body in controls.items():
            self.assertEqual(h.ctl(body, member).status, 403, action)

        def check_page(url, expected, csp, cookies=None):
            plain = h.get(url, cookies)
            self.assertEqual(plain.status, 200)
            self.assertEqual(plain.body, expected)
            self.assertEqual(plain.headers.get('Content-Security-Policy'), csp)
            gz = h.get(url, cookies, headers=accept)
            self.assertEqual(gz.status, 200)
            self.assertEqual(gz.headers.get('Content-Encoding'), 'gzip')
            self.assertEqual(gz.headers.get('Content-Security-Policy'), csp)
            self.assertEqual(gzip.decompress(gz.body), expected)
            tag = gz.headers.get('ETag')
            self.assertTrue(tag)
            not_mod = h.get(url, cookies, headers=accept + [('If-None-Match', tag)])
            self.assertEqual(not_mod.status, 304)
            self.assertEqual(not_mod.headers.get('Content-Security-Policy'), csp)

        for route in ('/pulse', '/pulse/', '/pulse.html'):
            with self.subTest(route=route):
                url = route + '?project=sample'
                res_302 = h.get(url)
                self.assertEqual(res_302.status, 302)
                self.assertEqual(res_302.headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
                check_page(url, pulse_page, "frame-ancestors 'self'", jar)

        # No browser runs here to enforce the meta CSP, so check pulse.html text directly.
        self.assertIn(b"script-src 'self'", pulse_page)
        self.assertNotIn(b'wasm-unsafe-eval', pulse_page)

        # /login and /login.html both serve unauthenticated and redirect when signed in.
        for route in ('/login', '/login.html'):
            check_page(route, login_page, "frame-ancestors 'none'")
            login_redir = h.get(route, jar)
            self.assertEqual(login_redir.status, 302)
            self.assertEqual(login_redir.headers.get('Location'), '/')
            self.assertEqual(login_redir.headers.get('Content-Security-Policy'), "frame-ancestors 'none'")

        self.assertEqual(h.get('/terminal', jar).headers.get('Content-Security-Policy'), "frame-ancestors 'self'")
        self.assertEqual(h.get('/index.html', jar).headers.get('Content-Security-Policy'), "frame-ancestors 'none'")

    def _bare_handler(self, path='/', method='GET'):
        import io

        req = h.ds.Handler.__new__(h.ds.Handler)
        req.path, req.command, req.headers, req.close_connection = path, method, {}, True
        req.request_version, req.requestline, req.wfile = 'HTTP/1.1', f'{method} {path} HTTP/1.1', io.BytesIO()
        req.send_response_only = lambda code, msg=None: None
        return req

    def test_csp_normalization_and_no_store_headers(self):
        # Bug it catches (#3763): encoded/mixed-case/double-slash/dot paths bypassed CSP selection, Board/API/error
        # replies lacked frame-ancestors 'none', mockup replies risked duplicate CSP headers, and /me and /users
        # lacked Cache-Control: no-store.
        _, jar = h.login()
        shutil.copy(Path(h.VIEW) / 'terminal.html', Path(h.OUT))

        for path in ('/%74erminal', '/terminal//', '/./pulse.html', '/Terminal.html'):
            with self.subTest(path=path):
                self.assertEqual(h.get(path, jar).headers.get_all('Content-Security-Policy'), ["frame-ancestors 'self'"])
        for path in ('/LOGIN.HTML', '/%6cogin.html'):
            with self.subTest(path=path):
                res = h.get(path, jar)
                self.assertEqual((res.status, res.headers.get('Location')), (302, '/'))
                self.assertEqual(res.headers.get_all('Content-Security-Policy'), ["frame-ancestors 'none'"])

        for res in (
            h.get('/', jar),
            h.get('/index.html', jar),
            h.get('/setup'),
            h.get('/me', jar),
            h.get('/users', jar),
            h.get('/does-not-exist', jar),
            h.get('/me'),
        ):
            self.assertEqual(res.headers.get_all('Content-Security-Policy'), ["frame-ancestors 'none'"])

        mk_req = self._bare_handler('/plan/mockup')
        mk_req.mockup_reply('<p>hi</p>', source=True)
        mk_raw = mk_req.wfile.getvalue().decode()
        self.assertEqual(mk_raw.count('Content-Security-Policy:'), 1)
        self.assertIn(h.ds.PLAN_MOCKUP_CSP, mk_raw)

        for path in ('/me', '/users'):
            res = h.get(path, jar)
            self.assertEqual((res.status, res.headers.get('Cache-Control')), (200, 'no-store'))

    def test_static_headers_post_query_and_resolve_dir(self):
        # Bug it catches (#3763): send_static lacked nosniff, gzip check was case-sensitive, .mjs lacked a JS MIME
        # type, note_act preview returned text/plain, POST with query strings missed routes, and resolve_dir emitted
        # protocol-relative // Locations.
        import gzip

        _, jar = h.login()
        out = Path(h.OUT)
        (out / 'sub').mkdir(exist_ok=True)
        (out / 'UPPER.JS').write_text('console.log(1);\n')
        (out / 'mod.mjs').write_text('export const x = 1;\n')

        plain_mjs = h.get('/mod.mjs', jar)
        self.assertEqual(plain_mjs.status, 200)
        self.assertEqual(plain_mjs.headers.get('X-Content-Type-Options'), 'nosniff')
        self.assertEqual(plain_mjs.headers.get('Content-Type'), 'text/javascript')
        gz_upper = h.get('/UPPER.JS', jar, headers=[('Accept-Encoding', 'gzip')])
        self.assertEqual(gz_upper.status, 200)
        self.assertEqual(gz_upper.headers.get('X-Content-Type-Options'), 'nosniff')
        self.assertEqual(gz_upper.headers.get('Content-Encoding'), 'gzip')
        self.assertEqual(gzip.decompress(gz_upper.body), b'console.log(1);\n')

        notes = out / 'plugin-bugs.md'
        line = '- 2026-12-19 a sample bug'
        notes.write_text(f'# Plugin problems\n{line}\n')
        bugs = {'panels': {'health': {'data': {'pluginBugs': [{'file': str(notes), 'repo': 'sample'}]}}}}
        (out / 'data.js').write_text(f'window.DATA = {json.dumps(bugs)};\n')
        with patch.object(h.ds, 'plugin_repo', return_value='example/conveyor-belt'):
            prev = h.post('/plugin-preview?x=1', {'file': str(notes), 'line': line}, jar)
        self.assertEqual((prev.status, prev.headers.get('Content-Type')), (200, 'application/json'), prev)
        self.assertEqual(prev.json()['repo'], 'example/conveyor-belt')

        self.assertEqual(h.post('/login?x=1', {'user': 'max', 'password': 'wrong', 'trust': False}).status, 401)
        self.assertEqual(h.ctl(h.act('record'), jar, path='/control?x=1').status, 200)
        self.assertEqual(h.post('/answer?x=1', {}, jar).status, 400)

        for raw_path, want in (('/sub', '/sub/'), ('/sub?a=1', '/sub/?a=1')):
            with self.subTest(raw_path=raw_path):
                reply = h.get(raw_path, jar)
                self.assertEqual((reply.status, reply.headers.get('Location')), (301, want))
        for raw_path, want in (('//evil.com', '/'), ('//evil.com/sub', '/sub/'), ('///evil.com', '/evil.com/')):
            with self.subTest(raw_path=raw_path):
                req = self._bare_handler(raw_path)
                req.resolve_dir(str(out))
                loc = next(ln.split(': ', 1)[1].strip() for ln in req.wfile.getvalue().decode().splitlines() if ln.startswith('Location: '))
                self.assertFalse(loc.startswith('//'), f'protocol-relative Location for {raw_path}: {loc}')
                self.assertEqual(loc, want)


if __name__ == '__main__':
    unittest.main()
