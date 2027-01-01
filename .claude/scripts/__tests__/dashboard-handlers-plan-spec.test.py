# SPDX-License-Identifier: Apache-2.0
"""The Plan spec routes (/api/plans/seed, /api/plans/<id>/spec, /api/plans/<id>/spec-sync) and the Terminal-to-Plan bridge
(POST /api/terms/<id>/plan-seed), through dashboard_server.py's handler in this process. The Conveyor host is the ssh stub of
dashboard_handlers.py. It runs this checkout's own conveyor.sh on a project of the case, so a wrong option, order or quote of
a host command fails here. The terminal sessions are real ones of an isolated tmux server. A `host-` id is a session of a
second server, the build host's, whose files are at their paths only while an ssh command runs (machines())."""
import base64
import hashlib
import io
import json
import os
import re
import shlex
import subprocess
import sys
import unittest
import urllib.parse
from types import SimpleNamespace
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, F, ds
from term_tmux_helpers import REAL_TMUX, TmuxTestCase

NOBODY = '0123456789ab'
PW2 = 'ana horse battery'
PNG = base64.b64encode(b'\x89PNG\r\n\x1a\n' + b'0' * 16).decode()
SEAT = {'cli': 'claude', 'model': 'claude-opus-5-6', 'effort': 'high'}
PROJ = os.path.join(dh.TOP, 'plan-project')
SPEC = '# Login page\n\nIt\'s "one" $page; `ok`\r\nLast line é'
GONE = 'Source session is no longer live; upload the revised .md file or sync from Chat.'
# stub: a step or a draft starts a paid run, so it only records its arguments and message here and counts the run, as
# plango() (conveyor/lib/planlaunch.sh) does. Every other command is the real engine's.
ENGINE = r'''#!/usr/bin/env bash
case "$1 $2" in
  'plan step' | 'plan draft')
    printf '%s\n' "${*:1:5}" >> "F/launches"
    [ ! -e "F/launch-refuse" ] || { echo "conveyor: the account is at its limit; nothing started" >&2; exit 2; }
    [ $# = 5 ] || cat "${!#}" > "F/launch-message"
    p=$CONVEYOR_MAIN/conveyor/state/plans/$3/plan.json; r=$(jq '.run = 1' "$p") && printf '%s\n' "$r" > "$p" ;;
  *) exec bash "ROOT/conveyor/conveyor.sh" "$@" ;;
esac
'''


def spec(text=SPEC, **more):
    return {'name': 'login.md', 'markdown': text, **more}


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


class PlanSpecCase(TmuxTestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        dh.fresh_control()
        # stub: the launch checks for Claude on PATH before the test engine records the request.
        dh.write(os.path.join(dh.BIN, 'claude'), '#!/bin/sh\nexit 1\n', 0o755)
        dh.write(os.path.join(HM, 'conveyor', 'conveyor.sh'), ENGINE.replace('"F/', f'"{F}/').replace('"ROOT/', f'"{dh.ROOT}/'), 0o755)
        self.addCleanup(dh.shutil.rmtree, PROJ, True)
        dh.pack(PROJ, 'Quinn')
        subprocess.run(['git', 'init', '-q', PROJ], check=True)
        dh.host_file([{'repo': 'sample', 'main': PROJ, 'ledger': dh.L}, {'repo': 'other', 'main': HM, 'ledger': dh.L2}])
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        self.adm = dh.login()[1]

    def seed(self, text=SPEC, *, source=None, **more):
        r = dh.post('/api/plans/seed', {'repo': 'sample', 'spec': spec(text, **(source or {})), **more}, self.adm)
        self.assertEqual(r.status, 201, r)
        return r.json()['plan']

    def record(self, plan):
        with open(os.path.join(PROJ, 'conveyor', 'state', 'plans', plan, 'plan.json'), encoding='utf-8') as f:
            return json.load(f)

    def read(self, plan):
        r = dh.get(f'/api/plans/{plan}/spec?repo=sample', self.adm)
        self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
        return r.json()

    def assert_nothing_ran(self):
        self.assertEqual(dh.read(os.path.join(F, 'ssh-calls')), '', 'the host was asked')

    def assert_refused(self, r, code, text):
        self.assertEqual(r.status, code, r)
        self.assertIn(text, r.text)

    def host_mockup_max(self, most):
        """The mockup limit of the Conveyor host set to most bytes, with the Board's own copy left as it is."""
        path = os.path.join(HM, 'conveyor', 'lib', 'mockup-max.json')
        self.addCleanup(dh.write, path, dh.read(path))
        dh.write(path, json.dumps({'bytes': most}))

    def machines(self):
        """This machine and the build host, each with its session sid, that session's folder, disk, where the test finds the
        files of folder, and its tmux. The build host has its own tmux server, and folder is there only while ssh runs: a
        read of its session or file on this machine finds nothing."""
        folder, start, tmux = self.terminals('host-work')
        start('ct-h')
        host = SimpleNamespace(sid='host-ct-h', folder=folder, disk=folder + '.away', start=start, tmux=tmux)
        env = ''.join(f'export {k}={os.environ[k]}; ' for k in ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_TMUX_BIN'))
        # stub: dh's ssh, with the build host's tmux server and its folder in place while the command runs.
        dh.write(os.path.join(dh.BIN, 'ssh'), dh.SSH_STUB.replace('"F/', f'"{F}/').replace(
            'sh -c', f"{env}mv '{host.disk}' '{folder}'; trap \"mv '{folder}' '{host.disk}'\" EXIT\nsh -c"), 0o755)
        os.rename(folder, host.disk)
        folder, start, tmux = self.terminals()
        start('ct-1')
        return SimpleNamespace(sid='ct-1', folder=folder, disk=folder, start=start, tmux=tmux), host

    def terminals(self, name='work'):
        """A folder of files, and a function that starts a session of an owner and project on a new isolated tmux server."""
        _, sock, _, env = self._start_tmux_fixture()
        folder = os.path.join(dh.M, name)
        os.makedirs(folder)

        def tmux(*args):
            subprocess.run([REAL_TMUX, '-N', '-S', sock, *args], env=env, capture_output=True, text=True, check=True)

        def start(sid, owner='max', repo='sample'):
            # The pane says when it is up: its folder can be moved only once its process is in it.
            up = f'{shlex.join([REAL_TMUX, "-N", "-S", sock])} wait-for -S up-{sid}; exec cat -'
            tmux('new-session', '-d', '-s', sid, '-c', folder, 'sh', '-c', up, ';', 'set-option', '-t', f'={sid}:', '@conveyor_owner', owner,
                 ';', 'set-option', '-t', f'={sid}:', '@conveyor_repo', repo)
            tmux('wait-for', f'up-{sid}')
        return folder, start, tmux

    def bridge(self, sid, body, jar=None):
        return dh.post(f'/api/terms/{sid}/plan-seed', body, self.adm if jar is None else jar)


class PlanSpecRoutes(PlanSpecCase):
    def test_each_route_checks_the_login_the_page_the_admin_and_the_grant(self):
        # Bugs it catches: a route that skips one of its checks, or asks the host before the check refuses.
        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        writes = (('/api/plans/seed', {'repo': 'sample', 'spec': spec()}),
                  (f'/api/plans/{NOBODY}/spec', {'repo': 'sample', 'rev': 1, 'spec': spec()}),
                  (f'/api/plans/{NOBODY}/spec-sync', {'repo': 'sample', 'rev': 1}),
                  ('/api/terms/ct-1/plan-seed', {'path': '/tmp/a.md', 'preview': True}))
        for path, body in writes:
            with self.subTest(path):
                self.assertEqual(dh.post(path, body).status, 401)
                self.assertEqual(dh.post(path, body, self.adm, origin='https://evil.example.com').status, 403)
                self.assertEqual(dh.post(path, body, self.adm, ctype='text/plain').status, 403)
                self.assert_refused(dh.post(path, body, ana), 403, 'only an admin')
        self.assertEqual(dh.get(f'/api/plans/{NOBODY}/spec?repo=sample').status, 401)
        for path in (f'/api/plans/{NOBODY}/spec', f'/api/plans/{NOBODY}/spec?repo=a%20b', '/api/plans/NOTANID/spec?repo=sample'):
            self.assertEqual(dh.get(path, self.adm).status, 400, path)
        self.assert_nothing_ran()
        plan = self.seed()
        self.assertEqual(dh.get(f'/api/plans/{plan}/spec?repo=sample', ana).status, 200, 'a member reads a spec')
        # An admin with no terminal access: neither the bridge nor a sync may read a file of a session.
        r = dh.post(f'/api/plans/{plan}/spec', {'repo': 'sample', 'rev': 1, 'spec': spec('# B', sourcePath='/etc/hostname', sourceSessionId='ct-1')}, self.adm)
        self.assertEqual(r.status, 200, r)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['off']))
        with mock.patch.object(ds, 'term_tmux_run', side_effect=AssertionError('a session was read with no grant')):
            for path, body in (writes[3], (f'/api/plans/{plan}/spec-sync', {'repo': 'sample', 'rev': 2})):
                r = dh.post(path, body, self.adm)
                self.assertEqual(r.status, 403, r)

    def test_seed_read_and_update(self):
        # Bugs it catches: text changed on its way to the host and back, a title, mockup, screenshot or source that is lost, an
        # update that ignores its revision, and unchanged text shown as a change.
        plan = self.seed(title="Max's page", usd=7.5, seat=SEAT, mockup={'name': 'page.html', 'html': '<p>é</p>'},
                         shots=[{'name': 'one two', 'data': PNG}])
        rec = self.record(plan)
        self.assertEqual([rec[k] for k in ('name', 'planusd', 'cli', 'state', 'run', 'planRev')], ["Max's page", 7.5, 'claude', 'seeded', 0, 1])
        self.assertEqual([s['name'] for s in rec['shots']], ['one two'])
        folder = os.path.join(PROJ, 'conveyor', 'state', 'plans', plan, 'artifacts')
        self.assertEqual(dh.read(os.path.join(folder, 'mockup', 'v1')), '<p>é</p>')
        got = self.read(plan)
        self.assertEqual([got[k] for k in ('name', 'markdown', 'sha256', 'sourcePath')], ['login.md', SPEC, sha(SPEC), None])

        path, new = f'/api/plans/{plan}/spec', spec('# New', sourcePath='/w/a b.md', sourceSessionId='ct-1')
        r = dh.post(path, {'repo': 'sample', 'rev': 1, 'spec': new}, self.adm)
        self.assertEqual((r.status, r.json()), (200, {'plan': plan, 'rev': 2, 'changed': True, 'message': 'Spec updated · rev 2'}))
        r = dh.post(path, {'repo': 'sample', 'rev': 2, 'spec': new}, self.adm)
        self.assertEqual((r.status, r.json()['rev'], r.json()['changed']), (200, 2, False))
        got = self.read(plan)
        self.assertEqual([got[k] for k in ('markdown', 'sourcePath', 'sourceSessionId')], ['# New', '/w/a b.md', 'ct-1'])
        self.assertEqual(dh.post(path, {'repo': 'sample', 'rev': 1, 'spec': spec('# Stale')}, self.adm).status, 409)
        self.assertEqual(self.read(plan)['markdown'], '# New', 'a stale update changed the spec')
        self.assertEqual(dh.get(f'/api/plans/{NOBODY}/spec?repo=sample', self.adm).status, 404)
        self.assert_refused(dh.post(f'/api/plans/{NOBODY}/spec', {'repo': 'sample', 'rev': 1, 'spec': new}, self.adm), 409, 'is no plan')

    def test_payload_limits(self):
        # Bugs it catches: a limit counted in characters, a limit that is a copy of the engine's, a NUL, lone surrogate or bad field
        # that reaches the host, and a field that is dropped with no word (a message with no launch).
        engine = dh.read(os.path.join(dh.ROOT, 'conveyor', 'lib', 'planspec.sh'))
        most = int(re.search(r'^PLANSPECBYTES=(\d+)', engine, re.MULTILINE).group(1))
        page = json.loads(dh.read(os.path.join(dh.ROOT, 'conveyor', 'lib', 'mockup-max.json')))['bytes']
        full = 'é' * (most // 2)
        shot = {'name': 'a', 'data': PNG}

        def seed(**more):
            return {'repo': 'sample', 'spec': spec(), **more}
        for body, code in (
            (seed(spec=spec(full + 'a')), 413), (seed(mockup={'name': 'a.html', 'html': '<' * (page + 1)}), 413),
            (seed(spec=spec('a\0b')), 400), (seed(spec=spec(' \n')), 400), (seed(spec=spec(7)), 400), (seed(spec='text'), 400),
            (seed(spec={'name': '../a.md', 'markdown': 'a'}), 400), (seed(spec=spec(sourcePath='a\nb')), 400), (seed(spec=spec(extra='a')), 400),
            (seed(title='a' * 81), 400), (seed(shots=[shot] * 9), 400), (seed(shots=[{'name': 'a', 'data': 'AAAA'}]), 400),
            (seed(mockup={'name': 'a.html', 'html': '<p>\0'}), 400), (seed(usd=0), 400), (seed(launch='step'), 400),
            (seed(launch='file', seat=SEAT), 400), (seed(message='Hello', seat=SEAT), 400), (seed(rev=1), 400),
        ):
            with self.subTest(code=code, keys=sorted(body)):
                r = dh.post('/api/plans/seed', body, self.adm)
                self.assertEqual(r.status, code, r)
        for more in ('"spec":{"name":"a.md","markdown":"a\\ud800"}',
                     f'"spec":{{"name":"a.md","markdown":"a"}},"seat":{json.dumps(SEAT)},"launch":"step","message":"a\\ud800"'):
            r = dh.post('/api/plans/seed', f'{{"repo":"sample",{more}}}', self.adm)
            self.assertEqual(r.status, 400, r)
        with mock.patch.object(ds, 'lib_max', return_value=4):
            self.assert_refused(dh.post('/api/plans/seed', seed(spec=spec('12345')), self.adm), 413, 'over the 4 byte limit')
        for body, code in (({'spec': spec(full + 'a'), 'rev': 1}, 413), ({'spec': spec()}, 400), ({'spec': spec(), 'rev': '1'}, 400)):
            self.assertEqual(dh.post(f'/api/plans/{NOBODY}/spec', {'repo': 'sample', **body}, self.adm).status, code)
        # A seed asks the host for its mockup limit alone.
        self.assertNotIn('conveyor.sh', dh.read(os.path.join(F, 'ssh-calls')), 'a refused payload reached the engine')
        self.assertEqual(self.read(self.seed(full))['bytes'], most, 'a spec at the limit was not saved whole')
        self.assertEqual(dh.get('/api/plans?repo=sample', self.adm).headers.get('X-Plan-Spec-Bytes'), str(most), 'the limit the page shows')
        # Bug it catches: the plan list hides the reason for which each change of a spec is refused.
        with mock.patch.object(ds, 'lib_max', side_effect=ValueError('/é/planspec.sh: no limit')):
            r = dh.get('/api/plans?repo=sample', self.adm)
            why = urllib.parse.unquote(r.headers.get('X-Plan-Spec-Error'))
            self.assertEqual((r.status, r.headers.get('X-Plan-Spec-Bytes')), (200, None))
            self.assertIn('/é/planspec.sh: no limit', why)
            self.assert_refused(dh.post(f'/api/plans/{NOBODY}/spec', {'repo': 'sample', 'spec': spec(), 'rev': 1}, self.adm), 500, why)

    def test_a_seed_refused_before_its_body_is_read_ends_the_connection(self):
        # Bug it catches: the unread seed body parsed as the next request of the connection, when the host gives no mockup limit.
        dh.write(os.path.join(F, 'ssh-down'), '')
        body = json.dumps({'repo': 'sample', 'spec': spec()}).encode()
        cookie, plans = ('Cookie', self.adm.header()), '/api/plans?repo=sample'
        raw = b''
        for line, head, sent in (('POST /api/plans/seed', [*dh.page(), cookie, ('Content-Length', str(len(body)))], body),
                                 (f'GET {plans}', [('Host', dh.H), cookie], b'')):
            raw += (f'{line} HTTP/1.1\r\n' + ''.join(f'{k}: {v}\r\n' for k, v in head) + '\r\n').encode() + sent
        h = ds.Handler.__new__(ds.Handler)
        h.server, h.client_address, h.directory, h.request = dh.SERVER, ('127.0.0.1', 50000), dh.OUT, None
        h.rfile, h.wfile, h.close_connection = io.BytesIO(raw), io.BytesIO(), True
        h.handle()
        head, _, rest = h.wfile.getvalue().decode().partition('\r\n\r\n')
        self.assertRegex(head, r'\AHTTP/1\.1 502 ')
        self.assertIn('\r\nConnection: close', head)
        self.assertEqual(rest, 'buildhost did not answer', 'the unread body was answered as a request')
        os.remove(os.path.join(F, 'ssh-down'))
        self.assertEqual(dh.get(plans, self.adm).status, 200, 'the Plan GET fails on a new connection too')

    def test_seed_can_start_the_first_run(self):
        # Bugs it catches: a launch at the wrong revision or with no message, and a failed launch that hides the plan it left.
        for launch, message, want in (('step', None, ds.PLAN_SPEC_START), ('step', 'Keep it small.', 'Keep it small.'), ('draft', None, '')):
            with self.subTest(launch=launch, message=message):
                dh.write(os.path.join(F, 'launch-message'), '')
                r = dh.post('/api/plans/seed', {'repo': 'sample', 'spec': spec(), 'launch': launch, 'seat': SEAT,
                                                **({'message': message} if message else {})}, self.adm)
                self.assertEqual(r.status, 202, r)
                plan = r.json()['plan']
                self.assertEqual(r.json(), {'plan': plan, 'run': 1, 'repo': 'sample', 'url': f'/?repo=sample&plan={plan}#plan/decisions'})
                self.assertEqual(dh.lines(os.path.join(F, 'launches'))[-1], f'plan {launch} {plan} --rev 1')
                self.assertEqual(dh.read(os.path.join(F, 'launch-message')), want)
        dh.write(os.path.join(F, 'launch-refuse'), '')
        r = dh.post('/api/plans/seed', {'repo': 'sample', 'spec': spec(), 'launch': 'draft', 'seat': SEAT}, self.adm)
        self.assert_refused(r, 409, 'at its limit')
        kept = re.search(r'saved as plan ([0-9a-f]{12}), but its first run did not start', r.text)
        self.assertIsNotNone(kept, r)
        self.assertEqual(self.read(kept.group(1))['markdown'], SPEC)

    def test_a_plan_marked_for_admins_only_does_not_exist_for_a_member(self):
        # Bug it catches (#4725): a member read a Local Markdown issue, which only an admin may read, in the plan started
        # from it: in its record, or quoted in its talk, log, draft, spec, mockup or screenshot.
        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        plan, page, words = self.seed('# Keep the order.'), '<p>Keep the order.</p>', 'Keep the order.'
        folder = os.path.join(PROJ, 'conveyor', 'state', 'plans', plan)
        line = json.dumps({'run': 1, 'role': 'assistant', 'kind': 'text', 'text': words}) + '\n'
        for name, text in (('messages.jsonl', line), ('events.jsonl', line), ('artifacts/mockup/page.html', page),
                           ('artifacts/decision/batch', json.dumps({'plan': 'layout', 'mockup': None, 'issues': [{'title': 'Queue order', 'body': words}]}))):
            dh.write(os.path.join(folder, name), text)
        os.makedirs(os.path.join(folder, 'attachments'), exist_ok=True)
        with open(os.path.join(folder, 'attachments', f'{NOBODY}.png'), 'wb') as f:
            f.write(base64.b64decode(PNG))
        reads = [f'/api/plans/%s/{x}repo=sample' for x in ('talk?', 'log?cursor=0&', 'draft?', 'spec?', f'shots/{NOBODY}?')]
        reads.append(f'/plan/mockup?repo=sample&id=%s&name=page.html&sha256={sha(page)}')
        live = '/plan/mockup-live?repo=sample&id=%s&run=1&seq=1'  # no run here: a member of a readable plan gets no page either
        lists = ('/api/plans?repo=sample', '/api/plans?repo=sample&includeTrash=1')
        record = os.path.join(folder, 'plan.json')
        kept = json.loads(dh.read(record))
        for who in (self.adm, ana):
            for path in reads:
                r = dh.get(path % plan, who)
                self.assertEqual(r.status, 200, (path, r))
                self.assertTrue('/shots/' in path or words in r.text, (path, r))
            for path in lists:
                self.assertEqual([p['id'] for p in dh.get(path, who).json()], [plan], path)
        missing = 'conveyor: no plan %s on this host'
        for path in (*reads, live):
            r = dh.get(path % NOBODY, ana)
            self.assertEqual((r.status, r.text), (404, missing % NOBODY), path)
        # Each mark that is not a plain false, and a record that cannot be read, is for admins only too. So is a record of
        # more than one object: the last of them, which has no mark, gave a member the plan.
        for text, paths in ((json.dumps({**kept, 'adminOnly': True}), (*reads, live)), (json.dumps({**kept, 'adminOnly': None}), reads[:1]),
                            ('{"id"', reads[:1]), (json.dumps({**kept, 'adminOnly': True}) + '\n{}', reads[:1]), ('', reads[:1])):
            dh.write(record, text)
            for path in paths:
                r = dh.get(path % plan, ana)
                self.assertEqual((r.status, r.text), (404, missing % plan), (path, text))
            for path in lists:
                r = dh.get(path, ana)
                self.assertEqual((r.status, r.text and r.json()), (200, []), (path, text))
        dh.write(record, json.dumps({**kept, 'adminOnly': True}))
        for path in reads:
            self.assertEqual(dh.get(path % plan, self.adm).status, 200, path)
        self.assertEqual([p['id'] for p in dh.get(lists[0], self.adm).json()], [plan])

    def test_a_member_gets_nothing_of_an_admin_plan_through_another_plan(self):
        # Bugs it catches (#4725): the seat costs of a member's list named the reviews of a hidden plan, a local plan that
        # had lost its mark was listed, and a live preview of a readable plan read each hidden plan too.
        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        hidden, plan = self.seed('# Keep the order.'), self.seed('# Sort by name.')
        plans = os.path.join(PROJ, 'conveyor', 'state', 'plans')
        record = os.path.join(plans, hidden, 'plan.json')
        kept = json.loads(dh.read(record))
        seat = {'cli': 'codex', 'effort': 'low', 'review': 1, 'seat': 1, 'usd': 2}
        dh.write(os.path.join(plans, 'spend.jsonl'), ''.join(json.dumps({**seat, 'plan': p, 'model': m}) + '\n'
                                                             for p, m in ((hidden, 'model-hidden'), (plan, 'model-open'))))

        def seats(who):
            rows = dh.get('/api/plans?repo=sample', who).json()
            return [(p['id'], sorted(s['model'] for s in p['seatUsd'])) for p in rows if p['id'] == plan or who is ana]
        for mark in ({'adminOnly': True}, {'issueTarget': 'local:/srv/issues'}):  # the second: the mark is missing
            dh.write(record, json.dumps({**kept, **mark}))
            self.assertEqual(seats(ana), [(plan, ['model-open'])], mark)
            self.assertEqual(seats(self.adm), [(plan, ['model-hidden', 'model-open'])], mark)
            self.assertEqual(dh.get(f'/api/plans/{hidden}/spec?repo=sample', ana).status, 404, mark)
        for ext in ('json', 'html'):
            dh.write(os.path.join(plans, plan, 'runs', f'1.preview.{ext}'), '{}')
        dh.write(record, '{"id"')  # a read of this record fails the whole list, with 409
        live = f'/plan/mockup-live?repo=sample&id={plan}&run=1&seq=1'  # no live run: 404 once the list is read
        self.assertEqual([dh.get(live, who).status for who in (self.adm, ana)], [409, 404])

    def test_the_issue_list_and_the_found_issue_are_those_of_the_projects_tracker(self):
        # Bugs it catches (#4725): the list asked GitHub whatever the project's tracker, a failed read did not name the
        # tracker, and the answer to a stopped filing took only a GitHub link.
        path = os.path.join(PROJ, '.conveyor', 'project.json')
        pack = json.loads(dh.read(path))
        dh.write(path, json.dumps({**pack, 'tracker': {'type': 'local', 'storage': 'state', 'forge': 'none'}}))
        r = dh.get('/api/plans/issues?repo=sample', self.adm)
        self.assertEqual((r.status, r.text and r.json()), (200, {'issues': []}), r)
        # Bug it catches (#4725): a member, whom /api/tracker/local/issues refuses, read the local issues here.
        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        self.assert_refused(dh.get('/api/plans/issues?repo=sample', ana), 403, 'Only an admin can read the Local Markdown issues')
        # Bug it catches (#4725): an admin's switch to Local Markdown, saved after the check of the type and before the
        # list, gave the member the local issues. This python3 saves that switch when the check of the type has ended.
        local, switch, py = dh.read(path), os.path.join(F, 'switch.json'), os.path.join(dh.BIN, 'python3')
        dh.write(path, json.dumps({**pack, 'tracker': {'type': 'gitlab', 'host': 'gitlab.example.com', 'repo': 'o/r', 'forge': 'none'}}))
        dh.write(switch, local)
        self.addCleanup(lambda: os.path.exists(py) and os.remove(py))
        dh.write(py, f'#!/usr/bin/env bash\n{shlex.quote(sys.executable)} "$@"; rc=$?\n'
                     f'[[ " $* " != *" tracker_type "* ]] || cp {shlex.quote(switch)} {shlex.quote(path)}\nexit $rc\n', 0o755)
        r = dh.get('/api/plans/issues?repo=sample', ana)
        os.remove(py)
        self.assertEqual(dh.read(path), local, 'the switch was not saved between the check and the list')
        self.assert_refused(r, 409, "the project's issue tracker was changed during the read")
        dh.write(path, json.dumps({**pack, 'tracker': {'type': 'jira', 'host': 'https://jira.example.com', 'project': 'ABC', 'forge': 'none'}}))
        self.assert_refused(dh.get('/api/plans/issues?repo=sample', self.adm), 409, 'Jira gave no issue list: ')
        plan = self.seed()
        answer = {'repo': 'sample', 'rev': 1, 'journalSha': 'a' * 64, 'at': 1, 'resolution': 'found'}
        for bad in ('ABC-12;id', 'ABC-', 'ABC-12?x', '-12'):
            self.assertEqual(dh.post(f'/api/plans/{plan}/file', {**answer, 'url': bad}, self.adm).status, 400, bad)
        for good in ('ABC-12', '#2', 'https://jira.example.com/browse/ABC-12'):
            r = dh.post(f'/api/plans/{plan}/file', {**answer, 'url': good}, self.adm)
            self.assert_refused(r, 409, 'conveyor: ')
        # Bug it catches (#4725): only the number of the picked ABC-12 was read, so a project moved to DEF gave DEF-12.
        dh.write(path, json.dumps({**pack, 'tracker': {'type': 'jira', 'host': 'https://jira.example.com', 'project': 'DEF', 'forge': 'none'}}))
        start = {'repo': 'sample', **SEAT, 'message': 'Refine.'}
        link = 'https://jira.example.com/browse/ABC-12'
        self.assert_refused(dh.post('/api/plans', {**start, 'issue': 'ABC-12', 'issueFrom': link}, self.adm), 409, "'ABC-12' belongs to project 'ABC', expected 'DEF'")
        # Bug it catches (#4725): a pick from the GitHub list, whose rows have no issueFrom, was read from the new tracker.
        self.assert_refused(dh.post('/api/plans', {**start, 'issue': 12}, self.adm), 409, 'Issue 12 was picked from the list of another issue tracker')
        for bad in ('', 'a\nb', 7):
            self.assertEqual(dh.post('/api/plans', {**start, 'issue': 'ABC-12', 'issueFrom': bad}, self.adm).status, 400, bad)
        for bad in ('ABC-12;id', 'ABC-0', '12', '', 0, True, None):
            self.assertEqual(dh.post('/api/plans', {**start, 'issue': bad}, self.adm).status, 400, bad)
        dh.write(path, json.dumps(pack))
        self.assert_refused(dh.post('/api/plans', {**start, 'issue': 'ABC-12'}, self.adm), 409, 'on GitHub, which has no issue ABC-12')

class TerminalPlanBridge(PlanSpecCase):
    def test_sync_reads_the_source_file_again(self):
        # Bugs it catches: a sync that drops the spec's name or source, ignores its revision, works for only a local or only a
        # remote session, or writes a stale sync to the audit log as a good one.
        for m in self.machines():
            sid, path, disk = m.sid, os.path.join(m.folder, 'login.md'), os.path.join(m.disk, 'login.md')
            with self.subTest(sid):
                dh.write(disk, '# One')
                plan = self.bridge(sid, {'repo': 'sample', 'path': path}).json()['plan']
                sync = f'/api/plans/{plan}/spec-sync'
                dh.write(disk, '# Two')
                r = dh.post(sync, {'repo': 'sample', 'rev': 1}, self.adm)
                self.assertEqual((r.status, r.json()['rev'], r.json()['changed']), (200, 2, True), r)
                self.assertEqual([dh.last_row(dh.AU)[k] for k in ('action', 'result', 'sessionId')], ['term-plan-sync', 'ok', sid])
                got = self.read(plan)
                self.assertEqual([got[k] for k in ('name', 'markdown', 'sourcePath', 'sourceSessionId')], ['login.md', '# Two', path, sid])
                dh.write(disk, '# Three')
                self.assertEqual(dh.post(sync, {'repo': 'sample', 'rev': 1}, self.adm).status, 409, 'a stale sync was taken')
                self.assertEqual([dh.last_row(dh.AU)[k] for k in ('action', 'result')], ['term-plan-sync', 'refused'])

    def test_sync_refuses_a_session_whose_process_has_exited(self):
        # Bug it catches: tmux keeps the pane of an exited process (remain-on-exit), so has-session still finds the session and
        # a sync read its file as if it were live.
        for m in self.machines():
            with self.subTest(m.sid):
                dh.write(os.path.join(m.disk, 'login.md'), '# New')
                pane = f'={m.sid.removeprefix("host-")}:'
                m.tmux('set-option', '-w', '-t', pane, 'remain-on-exit', 'on', ';',
                       'set-hook', '-w', '-t', pane, 'pane-died', 'wait-for -S died', ';', 'send-keys', '-t', pane, 'C-d')
                m.tmux('wait-for', 'died')
                plan = self.seed(source={'sourcePath': os.path.join(m.folder, 'login.md'), 'sourceSessionId': m.sid})
                r = dh.post(f'/api/plans/{plan}/spec-sync', {'repo': 'sample', 'rev': 1}, self.adm)
                self.assert_refused(r, 409, GONE)
                self.assertIn('has exited', r.text)
                self.assertEqual(self.read(plan)['markdown'], SPEC)

    def test_sync_refuses_an_unsafe_file_and_a_session_that_is_gone(self):
        # Bugs it catches: a sync that follows a link, reads another user's session, or gives anything but the 409 that says
        # what to do when the session is gone, was never a terminal's, or is on a build host that does not know it.
        folder, start, tmux = self.terminals()
        path = os.path.join(folder, 'login.md')
        start('ct-1')
        start('ct-ana', owner='ana')
        plan = self.seed(source={'sourcePath': path, 'sourceSessionId': 'ct-1'})
        sync = f'/api/plans/{plan}/spec-sync'
        os.symlink(folder, path)
        self.assert_refused(dh.post(sync, {'repo': 'sample', 'rev': 1}, self.adm), 403, 'symlink')
        os.remove(path)
        os.symlink(folder, os.path.join(folder, 'linked'))
        linked = self.seed(source={'sourcePath': os.path.join(folder, 'linked', 'login.md'), 'sourceSessionId': 'ct-1'})
        dh.write(path, '# New')
        self.assert_refused(dh.post(f'/api/plans/{linked}/spec-sync', {'repo': 'sample', 'rev': 1}, self.adm), 403, 'symlink')
        # Bug it catches: linked/.. erased as text, so the sync saves the login.md beside a link to another tree.
        os.symlink(PROJ, os.path.join(folder, 'away'))
        away = self.seed(source={'sourcePath': os.path.join(folder, 'away', '..', 'login.md'), 'sourceSessionId': 'ct-1'})
        self.assert_refused(dh.post(f'/api/plans/{away}/spec-sync', {'repo': 'sample', 'rev': 1}, self.adm), 403, 'symlink')
        self.assertEqual(self.read(away)['markdown'], SPEC, 'a refused sync changed the spec')
        os.remove(path)
        self.assert_refused(dh.post(sync, {'repo': 'sample', 'rev': 1}, self.adm), 404, 'File not found')
        dh.write(path, 'a' * (ds.plan_spec_max() + 1))
        self.assert_refused(dh.post(sync, {'repo': 'sample', 'rev': 1}, self.adm), 413, f'{ds.plan_spec_max() + 1} bytes')
        dh.write(path, '# New')
        tmux('kill-session', '-t', '=ct-1')
        r = dh.post(sync, {'repo': 'sample', 'rev': 1}, self.adm)
        self.assert_refused(r, 409, GONE)
        self.assertIn('terminal session not found', r.text)
        self.assertEqual(self.read(plan)['markdown'], SPEC, 'a refused sync changed the spec')
        for source, code, text in (({'sourceSessionId': 'host-ct-1', 'sourcePath': path}, 409, 'terminal session not found: host-ct-1'),
                                   ({'sourceSessionId': 'ct-ana', 'sourcePath': path}, 403, 'only the session owner'),
                                   ({'sourcePath': path}, 409, GONE), ({}, 409, 'no source file')):
            rev = self.record(plan)['planRev']
            r = dh.post(f'/api/plans/{plan}/spec', {'repo': 'sample', 'rev': rev, 'spec': spec(f'# {text}', **source)}, self.adm)
            self.assertEqual(r.status, 200, r)
            self.assert_refused(dh.post(sync, {'repo': 'sample', 'rev': rev + 1}, self.adm), code, text)

    def test_preview_shows_the_spec_its_mockups_and_its_plans(self):
        # Bugs it catches: a preview that misses a sibling mockup or its size, takes a link for one, calls changed text in sync,
        # shows a plan that is filing, or reads only a local or only a remote session.
        machines = self.machines()
        machines[0].start('ct-2', repo='elsewhere')
        text = '```\n# Not this\n```\n# Login page #\nBody'
        same, name, filing = self.seed(text), self.seed('# Older'), self.seed('# Filing')
        dh.write(os.path.join(PROJ, 'conveyor', 'state', 'plans', filing, 'filing', 'batch.json'),
                 json.dumps({'plan': {'name': 'plan', 'sha256': '0' * 64}, 'issues': [{'at': 1, 'title': 'Part', 'body': 'Part.'}]}))
        other = dh.post('/api/plans/seed', {'repo': 'sample', 'spec': {'name': 'other.md', 'markdown': text}}, self.adm).json()['plan']
        for rev, m in enumerate(machines, 2):
            folder, path = m.folder, os.path.join(m.folder, 'login.md')
            with self.subTest(m.sid):
                dh.write(os.path.join(m.disk, 'login.md'), text)
                for at, page in enumerate(('old.html', 'new.html')):
                    dh.write(os.path.join(m.disk, page), '<p>')
                    os.utime(os.path.join(m.disk, page), (at, at))
                os.symlink('new.html', os.path.join(m.disk, 'login.html'))
                r = dh.post(f'/api/plans/{name}/spec', {'repo': 'sample', 'rev': rev - 1, 'spec': spec('# Old', sourcePath=path)}, self.adm)
                self.assertEqual(r.status, 200, r)
                r = self.bridge(m.sid, {'path': path, 'preview': True})
                self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'), r)
                got = r.json()
                self.assertEqual((got['repo'], got['repos'], got['title']), ('sample', ['other', 'sample'], 'Login page'))
                self.assertEqual(got['spec'], {'name': 'login.md', 'path': path, 'bytes': len(text), 'lines': 5, 'sha256': sha(text), 'excerpt': text})
                self.assertEqual(got['siblingMockups'], [{'name': 'new.html', 'path': os.path.join(folder, 'new.html'), 'bytes': 3, 'oversize': False}])
                self.assertEqual([(p['id'], p['rev'], p['inSync']) for p in got['matchingPlans']], [(name, rev, False), (same, 1, True)],
                                 f'the plan of the path comes first, then the one of the name; not {other} or {filing}')
        path = os.path.join(machines[0].folder, 'login.md')
        got = self.bridge('ct-2', {'path': path, 'preview': True}).json()
        self.assertEqual((got['repo'], got['matchingPlans']), (None, []), 'a session of an unknown project')
        got = self.bridge('ct-2', {'path': path, 'preview': True, 'repo': 'sample'}).json()
        self.assertEqual((got['repo'], len(got['matchingPlans'])), ('sample', 2))

    def test_the_mockup_limit_is_the_conveyor_hosts(self):
        # Bug it catches: the Board's own limit in place of the host's, so a preview offers a mockup that the host then refuses.
        folder, start, _ = self.terminals()
        path, page = os.path.join(folder, 'login.md'), os.path.join(folder, 'login-mockup.html')
        start('ct-1')
        dh.write(path, SPEC)
        dh.write(page, '<html>')
        for most, oversize in ((6, False), (5, True)):
            self.host_mockup_max(most)
            got = self.bridge('ct-1', {'path': path, 'preview': True}).json()['siblingMockups']
            self.assertEqual([(m['name'], m['oversize']) for m in got], [('login-mockup.html', oversize)])
        for r in (self.bridge('ct-1', {'repo': 'sample', 'path': path, 'includeMockupPath': page}),
                  dh.post('/api/plans/seed', {'repo': 'sample', 'spec': spec(), 'mockup': {'name': 'a.html', 'html': '<html>'}}, self.adm)):
            self.assert_refused(r, 413, 'over the 5 byte limit')

    def test_preview_gives_the_title_that_the_plan_shows(self):
        # Bug it catches: a second heading reader on the Board, with another title than the plan list for a byte order mark, a
        # tab after the #, a long heading or an HTML block.
        folder, start, _ = self.terminals()
        path = os.path.join(folder, 'login.md')
        start('ct-1')
        for text, want in (('\ufeff# Login page\n', 'Login page'), ('Intro\n<pre>\n# Not this\n</pre>\n#\tLogin page ##\n', 'Login page'),
                           ('# ' + 'word ' * 20, 'word ' * 15 + 'word…')):
            with self.subTest(text=text):
                dh.write(path, text)
                self.assertEqual(self.bridge('ct-1', {'path': path, 'preview': True}).json()['title'], want)
                plan = self.seed(text)
                shown = {p['id']: p['title'] for p in dh.get('/api/plans?repo=sample', self.adm).json()}
                self.assertEqual(shown[plan], want)
        dh.write(path, 'No heading')
        self.assertEqual(self.bridge('ct-1', {'path': path, 'preview': True}).json()['title'], 'login')

    def test_the_same_text_with_a_source_saves_the_source(self):
        # Bug it catches: a file sent to a plan that has its text already was answered 201, but its source was dropped, so the
        # next sync said that the spec has no source file. A new source that kept the revision let an update based on the plan
        # as it was before replace it, and the next sync read the other file.
        folder, start, _ = self.terminals()
        path = os.path.join(folder, 'login.md')
        dh.write(path, '# One')
        start('ct-1')
        plan = self.seed('# One')
        r = self.bridge('ct-1', {'repo': 'sample', 'path': path, 'targetPlanId': plan, 'targetRev': 1})
        self.assertEqual((r.status, r.json()['rev'], r.json()['changed']), (201, 2, True), r)
        other = {'repo': 'sample', 'rev': 1, 'spec': spec('# One', sourcePath='/w/other.md', sourceSessionId='ct-1')}
        self.assertEqual(dh.post(f'/api/plans/{plan}/spec', other, self.adm).status, 409, 'a stale update replaced the source')
        self.assertEqual(self.read(plan)['sourcePath'], path)
        dh.write(path, '# Two')
        r = dh.post(f'/api/plans/{plan}/spec-sync', {'repo': 'sample', 'rev': 2}, self.adm)
        self.assertEqual((r.status, r.json()['rev']), (200, 3), r)
        self.assertEqual(self.read(plan)['markdown'], '# Two')

    def test_submit_creates_or_updates_a_plan(self):
        # Bugs it catches: a submission that loses the source, the title or the mockup, makes a new plan in place of an update,
        # ignores the revision, or leaves no audit line.
        for m in self.machines():
            sid, path, page = m.sid, os.path.join(m.folder, 'login.md'), os.path.join(m.folder, 'login.html')
            disk = os.path.join(m.disk, 'login.md')
            with self.subTest(sid):
                dh.write(os.path.join(m.disk, 'login.html'), '<p>é</p>')
                dh.write(disk, SPEC)
                r = self.bridge(sid, {'repo': 'sample', 'path': path, 'title': 'My page', 'includeMockupPath': page, 'preview': False})
                self.assertEqual(r.status, 201, r)
                plan = r.json()['plan']
                url = f'/?repo=sample&plan={plan}#plan/decisions'
                self.assertEqual(r.json(), {'plan': plan, 'repo': 'sample', 'rev': 1, 'updated': False, 'url': url})
                rec = self.record(plan)
                with open(disk, encoding='utf-8', newline='') as f:
                    self.assertEqual((rec['name'], rec['spec']['sha256']), ('My page', sha(f.read())))
                self.assertEqual((rec['spec']['sourcePath'], rec['spec']['sourceSessionId']), (path, sid))
                self.assertEqual(dh.read(os.path.join(PROJ, 'conveyor', 'state', 'plans', plan, 'artifacts', 'mockup', 'v1')), '<p>é</p>')
                dh.write(disk, '# Next')
                update = {'repo': 'sample', 'path': path, 'targetPlanId': plan, 'targetRev': 1}
                r = self.bridge(sid, update)
                self.assertEqual((r.status, r.json()), (201, {'plan': plan, 'repo': 'sample', 'rev': 2, 'updated': True, 'changed': True, 'url': url}))
                row = dh.last_row(dh.AU)
                self.assertEqual([row[k] for k in ('action', 'by', 'result', 'sessionId', 'plan')], ['term-plan-seed', 'max', 'ok', sid, plan])
                self.assertEqual(self.bridge(sid, update).status, 409, 'a stale update was taken')
                self.assertEqual(dh.last_row(dh.AU)['result'], 'refused')
        r = self.bridge('ct-1', {'repo': 'sample', 'markdown': '# Edited'})
        self.assertEqual(r.status, 201, r)
        got = self.read(r.json()['plan'])
        self.assertEqual([got[k] for k in ('name', 'markdown', 'sourcePath', 'sourceSessionId')], ['session-ct-1.md', '# Edited', None, 'ct-1'])

    def test_a_spec_that_changed_after_its_preview_is_not_saved(self):
        # Bug it catches: a file that the agent edits between the preview and the confirmation updates a plan, and makes its
        # drafts stale, while the dialog showed Already in sync; or a new plan gets a text that the user did not see.
        for m in self.machines():
            with self.subTest(m.sid):
                path, disk = os.path.join(m.folder, 'login.md'), os.path.join(m.disk, 'login.md')
                dh.write(disk, '# One')
                plan = self.seed('# One', source={'sourcePath': path})
                seen = self.bridge(m.sid, {'path': path, 'preview': True}).json()['spec']['sha256']
                dh.write(disk, '# Two')
                new = {'repo': 'sample', 'path': path, 'specSha256': seen}
                sync = {**new, 'targetPlanId': plan, 'targetRev': 1}
                before = len(dh.get('/api/plans?repo=sample', self.adm).json())
                for body in (new, sync):
                    self.assert_refused(self.bridge(m.sid, body), 409, 'The spec changed after the preview')
                self.assertEqual((self.read(plan)['markdown'], self.record(plan)['planRev']), ('# One', 1))
                self.assertEqual(len(dh.get('/api/plans?repo=sample', self.adm).json()), before)
                self.assertEqual(self.bridge(m.sid, {**sync, 'specSha256': sha('# Two')}).status, 201)
        for bad in ({'repo': 'sample', 'path': path, 'specSha256': 'f' * 63}, {'repo': 'sample', 'markdown': '# A', 'specSha256': 'f' * 64}):
            self.assertEqual(self.bridge('ct-1', bad).status, 400)

    def test_a_remote_session_gives_its_brief_but_starts_no_cli(self):
        # Bug it catches: the brief that Continue in… sends to Plan refused for a session of the build host, or made from the
        # folder and transcript of this machine.
        host = self.machines()[1]
        for args in (['init', '-q'], ['-c', 'user.name=T', '-c', 'user.email=t@example.com', 'commit', '-q', '--allow-empty', '-m', 'One']):
            subprocess.run(['git', '-C', host.disk, *args], check=True)
        head = subprocess.run(['git', '-C', host.disk, 'rev-parse', 'HEAD'], check=True, capture_output=True, text=True).stdout.strip()
        dh.write(os.path.join(host.disk, 'login.md'), SPEC)
        body, url = {'targetCli': 'codex', 'targetLane': 'lane-research', 'preview': True}, f'/api/terms/{host.sid}/handoff'
        r = dh.post(url, body, self.adm)
        self.assertEqual(r.status, 200, r)
        self.assertEqual((r.json()['packet']['gitSha'], r.json()['packet']['originalTask']), (head, ''), 'a session with no transcript')
        transcript = os.path.join(os.path.expanduser('~'), '.claude', 'projects', 'work', 'cl-h.jsonl')
        dh.write(transcript, json.dumps({'type': 'user', 'uuid': 'u1', 'timestamp': '2027-01-01T00:00:00Z',
                                         'message': {'role': 'user', 'content': 'Redesign the login'}}) + '\n')
        self.addCleanup(os.remove, transcript)
        for key, value in (('kind', 'lane-fast'), ('cli', 'claude'), ('agent_session', 'cl-h'), ('agent_transcript', transcript)):
            host.tmux('set-option', '-t', '=ct-h:', f'@conveyor_{key}', value)
        got = dh.post(url, body, self.adm).json()
        self.assertEqual([got['packet'][k] for k in ('repo', 'gitSha', 'changedFiles', 'originalTask', 'warnings')],
                         ['sample', head, ['?? login.md'], 'Redesign the login', []])
        self.assertIn('## Original task\nRedesign the login', got['brief'])
        self.assert_refused(dh.post(url, {**body, 'preview': False}, self.adm), 400, 'not supported for remote sessions')
        host.start('ct-ana', owner='ana')
        self.assert_refused(dh.post('/api/terms/host-ct-ana/handoff', body, self.adm), 403, 'only the session owner')

    def test_a_failed_git_status_is_not_zero_changed_files(self):
        # Bug it catches: a repository whose index Git cannot read looks like one with no changed files, so the brief goes to
        # Plan with no file list and no warning; or a folder that is no repository gets that warning.
        body = {'targetCli': 'codex', 'targetLane': 'lane-fast', 'preview': True}
        for m in self.machines():
            with self.subTest(m.sid):
                packet = dh.post(f'/api/terms/{m.sid}/handoff', body, self.adm).json()['packet']
                self.assertEqual((packet['changedFiles'], packet['warnings']), ([], []), 'no repository')
                subprocess.run(['git', '-C', m.disk, 'init', '-q'], check=True)
                dh.write(os.path.join(m.disk, 'login.md'), SPEC)
                dh.write(os.path.join(m.disk, '.git', 'index'), 'not an index, and longer than its header')
                r = dh.post(f'/api/terms/{m.sid}/handoff', body, self.adm)
                self.assertEqual(r.status, 200, r)
                got = r.json()
                self.assertIsNone(got['packet']['changedFiles'])
                self.assertEqual(got['warnings'], ['Git could not read the changed files, so their list is missing: fatal: index file corrupt'])
                self.assertIn(f"Warnings:\n- {got['warnings'][0]}", got['brief'])

    def test_unsafe_files_and_requests_make_no_plan(self):
        # Bugs it catches: a link, folder, device, large, binary or missing file taken as a spec, a mockup read past its checks,
        # an update that drops a title in silence, and a session of another user read.
        machines = self.machines()
        machines[0].start('ct-ana', owner='ana')
        files = {'good.md': b'# Good', 'good.html': b'<p>', 'big.md': b'a' * (ds.plan_spec_max() + 1), 'latin.md': b'\xff\xfe',
                 'nul.md': b'a\0', 'blank.md': b' \n'}
        for m in reversed(machines):
            sid, good = m.sid, os.path.join(m.folder, 'good.md')
            for name, data in files.items():
                with open(os.path.join(m.disk, name), 'wb') as f:
                    f.write(data)
            for name, to in (('link.md', 'good.md'), ('link.html', 'good.html'), ('linked', '.'), ('link-away', PROJ)):
                os.symlink(to, os.path.join(m.disk, name))
            os.mkdir(os.path.join(m.disk, 'folder.md'))
            os.mkfifo(os.path.join(m.disk, 'pipe.md'))
            os.mkdir(os.path.join(m.disk, 'locked'))
            os.chmod(os.path.join(m.disk, 'locked'), 0o444)  # can be listed, not entered
            # Bugs the .. paths catch: link-away/.., gone/.. or locked/.. erased as text, so the good.md beside it is saved, and
            # a missing folder looked up through link-away, so the refusal does not name the link.
            for name, code in (('link.md', 403), ('linked/good.md', 403), ('link-away/../good.md', 403), ('link-away/.git/../../good.md', 403),
                               ('link-away/missing/../../good.md', 403), ('locked/../good.md', 403), ('gone/../good.md', 404),
                               ('good.md/../good.md', 403), ('folder.md', 403), ('pipe.md', 403), ('gone.md', 404), ('big.md', 413),
                               ('latin.md', 400), ('nul.md', 400), ('blank.md', 400), ('good.html', 400)):
                if name.startswith('locked') and os.geteuid() == 0:
                    continue  # root enters every folder
                path = os.path.join(m.folder, name)
                for body in ({'path': path, 'preview': True}, {'repo': 'sample', 'path': path}):
                    with self.subTest(sid=sid, name=name, body=sorted(body)):
                        r = self.bridge(sid, body)
                        self.assertEqual(r.status, code, r)
                        self.assertEqual('symlink' in r.text, name.startswith('link'), r)
            for page in ('link.html', 'linked/good.html', 'link-away/../good.html'):
                self.assert_refused(self.bridge(sid, {'repo': 'sample', 'path': good, 'includeMockupPath': os.path.join(m.folder, page)}), 403, 'symlink')
            private = os.path.join(m.disk, 'private')
            os.mkdir(private)
            dh.write(os.path.join(private, 'in.md'), '# In')
            os.chmod(private, 0o111)  # can be entered, not listed
            self.addCleanup(os.chmod, private, 0o755)
            # Bug it catches: a path through a real folder refused, with a .. or because the folder cannot be listed.
            for path in ('good.md', 'folder.md/../good.md', 'private/../good.md'):
                with self.subTest(sid=sid, path=path):
                    r = self.bridge(sid, {'path': path, 'preview': True})
                    self.assertEqual(r.status, 200, r)
                    self.assertEqual(r.json()['spec']['path'], good, 'a path in the session folder')
            # The file is read before the plan is looked for. A preview would list the folder.
            self.assert_refused(self.bridge(sid, {'repo': 'sample', 'path': 'private/in.md', 'targetPlanId': NOBODY, 'targetRev': 1}), 409, 'is no plan')
        # A home folder that the system reaches through a link is no unsafe path.
        with mock.patch.dict(os.environ, HOME=os.path.join(machines[0].folder, 'linked')):
            r = self.bridge('ct-1', {'path': '~/good.md', 'preview': True})
            self.assertEqual((r.status, r.json()['spec']['path']), (200, good), r)
            # Bug it catches: the linked home folder, allowed above, also allowed when a .. removes it.
            self.assert_refused(self.bridge('ct-1', {'path': '~/../good.md', 'preview': True}), 403, 'symlink')
        target = {'repo': 'sample', 'path': good, 'targetPlanId': NOBODY, 'targetRev': 1}
        for body in ({'repo': 'sample', 'path': good, 'markdown': 'a'}, {'repo': 'sample'}, {'path': good}, {**target, 'title': 'New'},
                     {k: v for k, v in target.items() if k != 'targetRev'}, {'repo': 'sample', 'path': good, 'includeMockupPath': good},
                     {'repo': 'sample', 'fromSession': True}, {'path': good, 'preview': 1}):
            with self.subTest(body=body):
                self.assertEqual(self.bridge('ct-1', body).status, 400)
        self.assert_refused(self.bridge('ct-ana', {'repo': 'sample', 'path': good}), 403, 'only the session owner')
        self.assertEqual(self.bridge('ct-gone', {'repo': 'sample', 'path': good}).status, 404)
        self.assert_refused(self.bridge('ct-1', target), 409, 'is no plan')
        self.assertFalse(os.path.isdir(os.path.join(PROJ, 'conveyor', 'state', 'plans', NOBODY)))
        self.assertEqual(dh.get('/api/plans?repo=sample', self.adm).json(), [], 'a refused request made a plan')
        dh.write(os.path.join(F, 'ssh-down'), '')
        for m in machines:
            r = self.bridge(m.sid, {'repo': 'sample', 'path': os.path.join(m.folder, 'good.md')})
            self.assertEqual(r.status, 502, 'the host is down')

    def test_from_session_reads_the_newest_markdown_file(self):
        # Bugs it catches: a brief of the Chat in place of a file, so a session with a spec and no Chat messages was refused, a
        # link or an older file taken, and an empty folder that gives anything but the reason.
        body = {'fromSession': True, 'preview': True}
        for m in self.machines():
            with self.subTest(m.sid):
                self.assert_refused(self.bridge(m.sid, body), 404, 'has no .md file')
                for at, name in enumerate(('a-old.md', 'spec.MD', 'notes.txt')):
                    dh.write(os.path.join(m.disk, name), f'# {name}')
                    os.utime(os.path.join(m.disk, name), (at, at))
                os.symlink('a-old.md', os.path.join(m.disk, 'z-link.md'))
                r = self.bridge(m.sid, body)
                self.assertEqual(r.status, 200, r)
                got = r.json()['spec']
                self.assertEqual((got['name'], got['path'], got['sha256']), ('spec.MD', os.path.join(m.folder, 'spec.MD'), sha('# spec.MD')))


if __name__ == '__main__':
    unittest.main()
