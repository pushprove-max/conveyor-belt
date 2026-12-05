# SPDX-License-Identifier: Apache-2.0
"""The dashboard's page server is the one thing on the home LAN that accepts a write. These cases hold the boundary,
each request sent through dashboard_server.py's handler in this process (dashboard_handlers.py): every route but the
login's needs the login, nothing in the served folder is writable, a write comes only from the page's own address,
an answer to an open decision goes to its project's ledger and the ruling log, and every refusal changes nothing.
The real TLS server and the loop that runs it are dashboard-server.test.sh's; its live feed (GET /events) over the
socket is dashboard-stream.test.sh's."""
import io
import json
import os
import stat
import subprocess
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import (
    ASKED,
    AUTH,
    L2,
    OUT,
    PW,
    RULINGS,
    A,
    F,
    H,
    J,
    L,
    M,
    U,
    ds,
)

TOOLONG = 'a' * 5000  # a password /login's 4096-byte body cannot carry
PAGES = ('/', '/index.html', '/data.js', '/panels/belt.js', '/nope/x')


def dash(updated, cards):
    data = json.dumps({'updatedAt': updated, 'panels': {'belt': {'error': None, 'data': {'cards': cards}}, 'health': {'error': None, 'data': {'n': 1}}}})
    dh.write(os.path.join(OUT, 'data.js'), f'window.DASH = {data};\n')


def decision(*args, env=None):
    return subprocess.run(['bash', os.path.join(dh.SCRIPTS, 'decision.sh'), *args], capture_output=True, text=True, check=False,
                          env=dict(os.environ, CONVEYOR_MAIN=M, **(env or {})))


class Case(unittest.TestCase):
    def setUp(self):
        dh.fresh()

    def routes_refused(self, case):
        """No login: every page is a redirect to /login with no body, every write is a 401, and nothing moved."""
        before = dh.snap()
        for p in PAGES:
            for m in ('GET', 'HEAD'):
                r = dh.get(p, method=m)
                self.assertEqual((r.status, r.headers.get('Location'), r.body), (302, '/login', b''), f'{case}: {m} {p}')
        self.assertEqual(dh.call('PUT', '/data.js', 'window.DASH = {};', dh.page()).status, 501, f'{case}: PUT /data.js')
        r = dh.post('/answer', dh.ans('d-ship', 'yes'))
        self.assertEqual((r.status, r.text), (401, 'log in to answer'), f'{case}: POST /answer')
        self.assertEqual(dh.snap(), before, f'{case}: a refused request changed the served folder, ledger, ruling log or unsent folder')


class Basics(Case):
    def test_no_password_set_refuses_answers(self):
        dh.write(AUTH, '{"noLoginHere": false}')
        r, _ = dh.login(label='x')
        self.assertEqual((r.status, r.text), (503, 'no dashboard user: run dashboard_server.py add-user <user> --admin'), 'POST /login with no user')
        self.routes_refused('no_password_set_refuses_answers')

    def test_set_password(self):
        dh.write(AUTH, '{"noLoginHere": false}')
        self.assertIsNotNone(dh.cli_add('max', 'short'), 'set_password: add-user took a 5-character password')
        # A password /login's 4096-byte body cannot carry would lock its user out.
        self.assertIsNotNone(dh.cli_add('max', TOOLONG), 'set_password: add-user took a password too long to log in with')
        self.assertIsNone(dh.cli_add('max', PW), 'set_password: add-user refused a good password')
        self.assertEqual(stat.S_IMODE(os.stat(AUTH).st_mode), 0o600, 'set_password: the store is not mode 0600')
        self.assertEqual(dh.store()['users']['max']['role'], 'admin', 'first_user_is_admin: add-user max with no --admin')

    def test_login(self):
        self.assertEqual(dh.login(label='x', password='wrong password here')[0].status, 401, 'wrong_password_refused')
        self.assertEqual(dh.login(trust=True, label='main-test')[0].status, 200, 'login: the right password')
        # The login page calls the device name optional and sends it empty when it is left blank.
        self.assertEqual(dh.login(label='')[0].status, 200, 'login_with_no_device_name')

    def test_files_are_served_and_revalidated(self):
        _, jar = dh.login(trust=True, label='main-test')
        self.assertEqual(dh.get('/index.html', jar).text, 'page\n', 'serves_the_page: GET /index.html')
        dh.write(os.path.join(OUT, 'panels', 'belt.js'), 'belt\n')
        dh.write(os.path.join(OUT, 'data.js'), 'window.DASH = {};\n')
        # A browser's own guess at freshness kept an old app.js running after an update; every file is revalidated.
        for f in ('/index.html', '/data.js', '/panels/belt.js'):
            self.assertEqual(dh.get(f, jar).headers.get('Cache-Control'), 'no-cache', f'files_are_revalidated: GET {f}')
        self.assertEqual(dh.get('/panels/belt.js', jar).text, 'belt\n', 'serves_the_panel_files: GET /panels/belt.js')
        # A browser refuses to run a module (Belt 3D's vendored three.js) served without a JavaScript type.
        dh.write(os.path.join(OUT, 'vendor', 'three', 'three.module.min.js'), 'export {};\n')
        r = dh.get('/vendor/three/three.module.min.js', jar)
        self.assertEqual(r.headers.get_content_type(), 'text/javascript', f"serves_modules_as_javascript: {r.headers.get('Content-Type')}")
        # The tab icon is served as SVG (dashboard-local.test.sh's page_names_its_tab_icon, through the handler).
        r = dh.get('/icon.svg', jar)
        self.assertEqual((r.status, r.headers.get_content_type(), r.text), (200, 'image/svg+xml', dh.read(os.path.join(OUT, 'icon.svg'))),
                         'page_names_its_tab_icon: GET /icon.svg')

    def test_events_refused_without_login(self):
        dash('2026-11-10T12:00:00Z', [])
        r = dh.get('/events')
        self.assertEqual(r.status, 401, f'events_refused_without_login: GET /events with no cookie: {r!r}')
        self.assertNotIn('DASH', r.text)
        self.assertNotIn('event:', r.text)

    def test_served_folder_is_read_only(self):
        # The page keeps its layout in the browser: the logged-in page itself can write no file, by any method or path.
        _, jar = dh.login(trust=True, label='main-test')
        dh.write(os.path.join(OUT, 'panels', 'belt.js'), 'belt\n')
        dash('2026-11-10T12:00:00Z', [])
        files = sorted(os.path.join(d, f) for d, _, fs in os.walk(dh.T) for f in fs)
        before = dh.snap()
        for m in ('PUT', 'DELETE', 'PATCH'):
            for path in ('/layout', '/data.js', '/index.html', '/panels/belt.js', '/../outside'):
                r = dh.call(m, path, '{"order":["belt"]}', dh.page(), jar)
                self.assertGreaterEqual(r.status, 400, f'served_folder_is_read_only: {m} {path} answered {r!r}')
        # dashboard-local.test.sh's loop_keeps_no_layout: a layout is not taken (501), and no layout file is written.
        self.assertEqual(dh.call('PUT', '/layout', '{"order":["belt"]}', dh.page(), jar).status, 501, 'loop_keeps_no_layout: PUT /layout')
        self.assertEqual(dh.snap(), before, 'served_folder_is_read_only: a refused write changed a file')
        self.assertEqual(sorted(os.path.join(d, f) for d, _, fs in os.walk(dh.T) for f in fs), files, 'served_folder_is_read_only: a stray file')

    def test_every_route_needs_login(self):
        dh.write(os.path.join(OUT, 'panels', 'belt.js'), 'belt\n')
        dash('2026-11-10T12:00:00Z', [])
        self.routes_refused('every_route_needs_login')
        for m in ('GET', 'HEAD'):
            self.assertEqual(dh.get('/login', method=m).status, 200, f'login_page_is_public: {m} /login with no cookie')

    def test_history(self):
        # GET /history (#524): the older entries the snapshot no longer carries, as dashboard.sh --history gives them (here
        # its copy of the last minute); behind the login; a history it cannot give is a 502 that says why, never an empty one.
        _, jar = dh.login(trust=True, label='main-test')
        with mock.patch.dict(os.environ, CONVEYOR_DASHBOARD_DIR=OUT):
            self.assertEqual(dh.get('/history').status, 401, 'history_needs_login: GET /history with no cookie')
            dh.write(os.path.join(OUT, 'cache', 'history.json'), json.dumps(
                {'updatedAt': '2026-11-10T12:00:00Z', 'panels': {'landed': {'error': None, 'data': {'day': '2026-11-10', 'cards': []}}}}))
            r = dh.get('/history', jar)
            self.assertEqual(r.json()['panels']['landed']['data']['day'], '2026-11-10', f'history_gives_dashboard_history: {r!r}')
            os.remove(os.path.join(OUT, 'cache', 'history.json'))
            r = dh.get('/history', jar)
            self.assertEqual(r.status, 502, f'history_failure_is_a_502_with_why: {r!r}')
            self.assertIn('no history: this checkout has no conveyor/host.json', r.text)

    def test_history_patch(self):
        # Bug (#2626): a read each minute after a card landed got the whole history again (tens of MB), as its ETag
        # had changed. A read whose If-None-Match names a copy the server sent gets only the patch from it; one that
        # names no such copy, or a change the patch cannot give exactly (1 to true), gets the whole copy.
        _, jar = dh.login(trust=True, label='main-test')
        path = os.path.join(OUT, 'cache', 'history.json')
        cards = [{'card': f'c1-{i}', 'title': f'Card {i}', 'ok': 1} for i in range(40)]

        def serve(cards, since=None):
            dh.write(path, json.dumps({'updatedAt': '2026-11-10T12:00:00Z', 'panels': {'landed': {'error': None, 'data': {'cards': cards}}}}))
            r = dh.get('/history', jar, headers=[('If-None-Match', since)] if since else ())
            self.assertEqual(r.status, 200, f'GET /history with If-None-Match {since}: {r!r}')
            return r.json(), r.headers['ETag']

        with mock.patch.dict(os.environ, CONVEYOR_DASHBOARD_DIR=OUT):
            whole, k1 = serve(cards)
            self.assertEqual(whole['panels']['landed']['data']['cards'], cards, 'history_first_read_is_whole')
            new = {'card': 'c1-40', 'title': 'Card 40', 'ok': 1}
            got, k2 = serve([new] + cards, k1)
            self.assertEqual(got, {'base': k1, 'updatedAt': '2026-11-10T12:00:00Z', 'patch': {'o': {'landed': {
                'o': {'data': {'o': {'cards': {'a': [0, 40, [new]]}}, 'x': []}}, 'x': []}}, 'x': []}},
                f'history_patch_after_a_card_lands: If-None-Match {k1}')
            got, _ = serve([new] + cards, '"not-sent"')
            self.assertEqual(len(got['panels']['landed']['data']['cards']), 41, 'history_whole_for_a_copy_not_sent: If-None-Match "not-sent"')
            got, _ = serve([dict(new, ok=True)] + cards, k2)
            self.assertIs(got['panels']['landed']['data']['cards'][0]['ok'], True, f'history_whole_when_1_becomes_true: If-None-Match {k2}')
            os.remove(path)

    def test_login_page(self):
        # The login page is the Board's: its own stylesheet, the Board's icon, its title, and no host project's name. A
        # browser with no login loads those files and the page's script, and nothing else: the Board's ct-shell.css,
        # which the login page does not load, is behind the login like every other file. Bugs: a file the page loads left
        # out of LOGIN_FILES is a 302 to /login, so the page shows unstyled; one left in is public for no use.
        r = dh.get('/login')
        for want in ('<link rel="stylesheet" href="login.css">', '<link rel="icon" type="image/svg+xml" href="icon.svg">',
                     '<title>Conveyor Board</title>', '<script src="login.js"></script>'):
            self.assertIn(want, r.text, 'login_page_uses_its_own_style: GET /login')
        host = 'push' 'prove'  # the name split, so this file does not name it either
        self.assertNotIn(host, r.text.lower() + dh.read(os.path.join(dh.VIEW, 'login.js')).lower(), 'login_page_names_no_host_project')
        for f in ('login.css', 'icon.svg', 'login.js'):
            r = dh.get('/' + f)
            self.assertEqual((r.status, r.text), (200, dh.read(os.path.join(OUT, f))), f'login_files_are_public: GET /{f}')
        for p in ('/login.html', '/account.js', '/ct-shell.css'):
            self.assertEqual(dh.get(p).status, 302, f'only_the_login_files_are_public: GET {p}')


class Answers(Case):
    """POST /answer answers one open decision, at the snapshot the page read, and logs the ruling. The decision is in
    the ledger the host file's record names (records[].ledger), never the server's own checkout's."""

    def setUp(self):
        super().setUp()
        self.jar = dh.login(trust=True, label='main-test')[1]
        dh.ledgers()

    def send(self, want, case, body, path='/answer', ctype=J, origin=U, host=H):
        r = dh.post(path, body, self.jar, origin, ctype, host=host)
        self.assertEqual(r.status, want, f'{case}: POST {path} {body} (Origin {origin}, Host {host}, {ctype}) answered {r!r}')
        return r

    def test_answer_refusals_change_nothing(self):
        a = dh.ans('d-ship', 'yes')
        # Both writes come from the page's own address only. A JSON content type forces another site's page to ask
        # first, the Origin must be the page's own, and the Host must be a name another site cannot point at this
        # machine (DNS rebinding: its page then has a matching Origin), on this server's port.
        self.send(403, 'answer_without_origin_refused', a, origin=None)
        self.send(403, 'answer_from_another_origin_refused', a, origin='https://evil.example')
        self.send(403, 'answer_from_a_rebinding_name_refused', a, origin=f'https://evil.example:{dh.PORT}', host=f'evil.example:{dh.PORT}')
        self.send(403, 'answer_as_a_form_refused', a, ctype='text/plain')
        self.send(403, 'answer_on_another_path_refused', a, path='/p/x/answer')
        self.send(400, 'two_line_answer_refused', dh.ans('d-ship', 'yes\nrm -rf'))
        self.send(400, 'answer_naming_no_project_refused', {'id': 'd-ship', 'answer': 'yes', 'askedAt': ASKED})
        self.send(400, 'project_like_a_path_refused', dh.ans('d-ship', 'yes', repo='../x'))
        r = self.send(409, 'project_with_no_ledger_refused', dh.ans('d-ship', 'yes', repo='noledger'))
        self.assertEqual(r.text, 'conveyor/host.json names no decision ledger for noledger; nothing recorded')
        self.send(400, 'empty_answer_refused', dh.ans('d-ship', ''))
        self.send(400, 'id_with_a_space_refused', dh.ans('d ship', 'yes'))
        self.send(400, 'id_like_an_option_refused', dh.ans('--correct', 'yes'))
        self.send(400, 'asked_at_not_a_time_refused', dh.ans('d-ship', 'yes', 'yesterday'))
        self.send(400, 'unknown_key_refused', dict(a, correct=True))
        self.send(413, 'oversized_answer_refused', dh.ans('d-ship', 'a' * 5000))
        # A decision re-asked or reopened since the page read it has a newer askedAt: decision.sh refuses, nothing is logged.
        r = self.send(409, 'answer_to_a_reasked_decision_refused', dh.ans('d-ship', 'yes', '2026-10-18T11:00:00Z'))
        self.assertIn('reopened after this answer read it', r.text, "answer_to_a_reasked_decision_refused: decision.sh's reason is the body")
        self.assertEqual((len(dh.lines(L)), len(dh.lines(L2)), dh.read(RULINGS)), (2, 1, ''), 'answer_refusals_change_nothing')

    def test_answer_goes_to_its_projects_ledger(self):
        # The same decision id in another project is that project's: the answer goes to the ledger its record names.
        self.send(200, 'answer_goes_to_its_projects_ledger', dh.ans('d-ship', 'next week', repo='widgetshop'))
        row = dh.last_row(L2)
        self.assertEqual((row['id'], row['answer'], len(dh.lines(L))), ('d-ship', 'next week', 2), 'answer_goes_to_its_projects_ledger')
        self.assertEqual(dh.last_row(RULINGS)['question'], 'Ship the shop?')
        self.assertFalse(os.path.exists(os.path.join(M, '.claude', 'metrics', 'decisions.jsonl')))

    def test_answer_is_recorded_once(self):
        r = self.send(200, 'answer_is_recorded', dh.ans('d-ship', 'ship Monday'))
        self.assertRegex(r.text, r'^recorded, ruling r-\d{8}-\d{6}-1-[0-9a-f]{6} logged$', 'answer_is_recorded')
        # The row marked owner (decisions.answeredby.jsonl): needsmain() dates a release the owner asked for on the Board.
        row = dh.last_row(L)
        self.assertEqual((row['id'], row['answer']), ('d-ship', 'ship Monday'))
        self.assertIsNotNone(row['answeredAt'])
        marks = [json.loads(x) for x in dh.lines(L[:-len('.jsonl')] + '.answeredby.jsonl')]
        self.assertEqual([m['by'] for m in marks if m['row'] == row], ['owner'], f"answer_is_recorded (as the owner's): {marks}")
        rulings = [json.loads(x) for x in dh.lines(RULINGS)]
        self.assertEqual(len(rulings), 1, f'answer_is_logged_as_a_ruling: {rulings}')
        g = rulings[0]
        self.assertRegex(g['id'], r'^r-\d{8}-\d{6}-1-[0-9a-f]{6}$')
        self.assertEqual((g['source'], g['pick'], g['user'], g['question'], g['answer']), ('dashboard', 'dashboard', 'max', 'Ship it?', 'ship Monday'))
        self.assertEqual((g.get('session'), g.get('cwd'), g.get('annotations')), (None, None, None))
        self.assertRegex(g['utc'], r'^[0-9-]{10}T[0-9:]{8}Z$')
        self.assertRegex(g['et'], r' E[DS]T$')
        # Bug caught: the answer was handed to send-to-pane.sh, which is archived, so every answer came back 502 "NOT sent".
        self.assertEqual(dh.read(os.path.join(F, 'sends')), '', 'answer_is_sent_nowhere: an Orca call')
        self.assertFalse(os.path.exists(os.path.join(M, 'dashboard-unsent', 'd-ship.json')), 'answer_is_sent_nowhere: an unsent record')
        r = self.send(409, 'second_answer_still_refused', dh.ans('d-ship', 'no'))
        self.assertIn('already answered', r.text)
        self.send(409, 'second_answer_still_refused', dh.ans('d-ship', 'ship Monday'))
        self.assertEqual((len(dh.lines(RULINGS)), dh.read(os.path.join(F, 'sends'))), (1, ''), 'second_answer_still_refused: a ruling or a message')

    def test_ruling_not_logged_is_loud(self):
        # A ruling that could not be logged is said, never swallowed: the answer stands, the ruling does not.
        os.chmod(RULINGS, 0o444)
        r = self.send(500, 'ruling_not_logged_is_loud', dh.ans('d-other', 'later'))
        self.assertIn('answer recorded, ruling NOT logged', r.text)
        self.assertEqual((dh.last_row(L)['id'], dh.last_row(L)['answer']), ('d-other', 'later'), 'ruling_not_logged_is_loud: the answer stands')

    def test_resend_of_a_kept_record(self):
        # A record an earlier version kept for an answer it could not pass on. The page posts that answer again: one
        # that still stands is cleared, a corrected or reopened one is retired; no ledger row, no ruling, no Orca call.
        def keep(i, answer):
            dh.write(os.path.join(M, 'dashboard-unsent', i + '.json'), json.dumps({'id': i, 'askedAt': ASKED, 'answer': answer, 'ruling': 'r-old'}))
        with open(L, 'a') as f:
            f.write(''.join(dh.dec(i, ASKED, f'Question for {i}?') for i in ('d-left', 'd-fix', 'd-reopen')))
        env = {'CONVEYOR_LEDGER': L}
        for args in (('answer', 'd-left', 'go'), ('answer', 'd-fix', 'no'), ('answer', 'd-reopen', 'yes'), ('reopen', 'd-reopen')):
            self.assertEqual(decision(*args, env=env).returncode, 0, f"resend: decision.sh {' '.join(args)}")
        keep('d-left', 'go'), keep('d-fix', 'yes'), keep('d-reopen', 'yes')
        rows, rulings = len(dh.lines(L)), len(dh.lines(RULINGS))
        for want, case, i, answer, text in ((200, 'leftover_unsent_record_cleared', 'd-left', 'go', 'recorded, ruling r-old logged'),
                                            (409, 'resend_after_correct_retired', 'd-fix', 'yes', 'superseded: the decision now says no'),
                                            (409, 'resend_after_reopen_retired', 'd-reopen', 'yes', 'superseded: the decision was reopened')):
            self.assertEqual(self.send(want, case, dh.ans(i, answer)).text, text, case)
            self.assertFalse(os.path.exists(os.path.join(M, 'dashboard-unsent', i + '.json')), f'{case}: the kept record is left')
        self.assertEqual((len(dh.lines(L)), len(dh.lines(RULINGS)), dh.read(os.path.join(F, 'sends'))), (rows, rulings, ''),
                         'leftover_unsent_record_cleared: a resend wrote a ledger row, a ruling or an Orca call')
        # Bug caught: a kept record names no project, so another project's open decision with the same id and askedAt
        # was taken for it, refused as "reopened" and left unanswered. It is recorded as any other; the record is left.
        with open(L2, 'a') as f:
            f.write(dh.dec('d-cross', ASKED, 'Cross the streams?'))
        keep('d-cross', 'yes')
        r = self.send(200, 'kept_record_of_another_project_does_not_block', dh.ans('d-cross', 'yes', repo='widgetshop'))
        self.assertRegex(r.text, r'^recorded, ruling r-\d{8}-\d{6}-\d*-[0-9a-f]{6} logged$')
        self.assertEqual((dh.last_row(L2)['id'], dh.last_row(L2)['answer']), ('d-cross', 'yes'))
        self.assertTrue(os.path.exists(os.path.join(M, 'dashboard-unsent', 'd-cross.json')), 'kept_record_of_another_project_does_not_block')

    def test_options_match_answer_validation(self):
        # The card's buttons are answers /answer takes: decision.sh --options uses Python's printable test, so a Unicode
        # space or format character is refused at add, never offered as a button that answers 400: a no-break space, a
        # line separator, a zero-width space and an ideographic space, by their code points. Each option is then posted
        # to /answer: bug caught, /answer refusing an option decision.sh offers (café) passed, as only decision.sh ran.
        odd = [chr(c).join(('No', 'thanks') if c == 0xA0 else 'ab') for c in (0xA0, 0x2028, 0x200B, 0x3000)]
        for n, o in enumerate(['café', 'Go ahead', *odd]):
            err = decision('add', f'opt-{n}', f'Is option {n} fine?', 'Yes', 'main', '--options', json.dumps(['Yes', o])).stderr
            self.assertEqual('--options takes' not in err, o.isprintable(), f'options_match_answer_validation: decision.sh on {o!r}: {err}')
            with open(L, 'a') as f:
                f.write(dh.dec(f'opt-{n}', ASKED, f'Is option {n} fine?'))
            self.send(200 if o.isprintable() else 400, f'options_match_answer_validation: /answer on {o!r}', dh.ans(f'opt-{n}', o))


class Sessions(Case):
    """What the login lets in and what it keeps out. Each case that logs in uses a jar of its own."""

    def setUp(self):
        super().setUp()
        dh.ledgers()
        dash('2026-11-10T12:00:05Z', [{'card': 'c1'}])

    def answer_with(self, jar, i):
        with open(L, 'a') as f:
            f.write(dh.dec(i, ASKED, f'Question for {i}?'))
        return dh.post('/answer', dh.ans(i, 'go'), jar).status

    def test_login_then_answer_records(self):
        _, j1 = dh.login(label='plain')
        self.assertEqual(self.answer_with(j1, 'd-login1'), 200, 'login_then_answer_records')
        self.assertEqual((dh.last_row(L)['answer'], len(dh.lines(RULINGS))), ('go', 1), 'login_then_answer_records')

    def test_trusted_device(self):
        # A trusted device is let back in after the server restarts; a session that was not trusted is not.
        _, j1 = dh.login(label='plain')
        _, j2 = dh.login(trust=True, label='phone-2')
        dh.restart()
        self.assertEqual(dh.get('/index.html', j1).status, 302, 'restart_logs_untrusted_sessions_out')
        self.assertEqual(self.answer_with(j2, 'd-login2'), 200, 'trusted_device_answers_after_restart')
        # Bug: a trusted device whose session had ended met the login form, and each "Trust this device" from that
        # browser added one more device to the user's list.
        dev = j2.only('pp_device')
        self.assertEqual(dh.get('/', dev).status, 200, 'trusted_device_cookie_alone_lets_in: GET /')
        r = dh.get('/login', dev)
        self.assertEqual((r.status, r.headers.get('Location')), (302, '/'), 'login_page_sends_a_trusted_device_to_the_board: GET /login')
        n, again = len(dh.devices()), dh.Jar(dev)
        r, _ = dh.login(again, trust=True, label='phone-2b', send=dev)
        self.assertEqual((r.status, len(dh.devices()), dh.device_id('phone-2b'), again['pp_device']), (200, n, None, dev['pp_device']),
                         f'trusted_login_keeps_the_browsers_device: {dh.devices()}')
        # Bug: another local app's cookie with JSON or a space in it made the cookie parser drop every cookie.
        dh.restart()
        self.assertEqual(dh.get('/index.html', headers=dh.among_foreign(j2)).status, 200, 'trusted_device_among_foreign_cookies_signs_in_after_restart')
        self.assertEqual(len(dh.devices()), n, 'trusted_device_among_foreign_cookies_signs_in_after_restart: the device list changed')
        _, j7 = dh.login(label='plain-7')
        self.assertEqual(dh.get('/index.html', headers=dh.among_foreign(j7)).status, 200, 'session_among_foreign_cookies_is_used')

    def test_revoke(self):
        # F02: a revoke takes effect on the next request, for the device and the session made with it, with no restart.
        _, j2 = dh.login(trust=True, label='phone-2')
        _, j3 = dh.login(trust=True, label='phone-3')
        self.assertEqual(dh.get('/index.html', j3).status, 200)
        self.assertIsNone(dh.quiet(ds.cli_revoke, dh.device_id('phone-3')), 'revoked_device_ends_its_session: revoke')
        before = dh.snap()
        self.assertEqual(dh.get('/data.js', j3).status, 302, 'revoked_device_ends_its_session: GET /data.js')
        self.assertEqual(self.answer_with(j3, 'd-rev'), 401, 'revoked_device_ends_its_session: POST /answer')
        self.assertIsNone(dh.last_row(L)['answeredAt'], 'revoked_device_ends_its_session: the ledger moved')
        self.assertEqual(dh.snap()[0], before[0], 'revoked_device_ends_its_session: the served folder moved')
        self.assertEqual(dh.get('/index.html', j2).status, 200, 'revoked_device_ends_its_session: another device lost access')
        # `revoke all` also ends a session made without a trusted device (the epoch moves) and every device.
        _, j4 = dh.login(label='plain-4')
        self.assertIsNone(dh.quiet(ds.cli_revoke, 'all'))
        self.assertEqual((dh.get('/index.html', j4).status, dh.get('/index.html', j2).status), (302, 302), 'revoke_all_ends_untrusted_session')
        self.assertEqual(dh.devices(), [], 'revoke_all_ends_untrusted_session: devices are still listed')

    def test_password_change_keeps_devices(self):
        # A new password ends every session (the epoch moves) but keeps the trusted devices (the owner's ruling).
        _, j6 = dh.login(trust=True, label='phone-6')
        with dh.mock_ask(PW):
            self.assertIsNone(dh.quiet(ds.cli_set_password, 'max'))
        self.assertEqual(dh.get('/index.html', j6.only('pp_session')).status, 302, 'password_change_keeps_devices: the old session')
        self.assertEqual(dh.get('/index.html', j6.only('pp_device')).status, 200, 'password_change_keeps_devices: the device cookie')
        self.assertIsNotNone(dh.device_id('phone-6'), 'password_change_keeps_devices: the device is no longer listed')

    def racing_login(self, change):
        """POST /login whose store changes (change) between its password check and its session: (status, new devices,
        sessions of the user's current epoch)."""
        check = ds.password_ok

        def racing(store, user, pw):
            good = check(store, user, pw)
            ds.change_store(change)
            return good
        before = len(dh.store()['users']['max'].get('devices', {}))
        body = json.dumps({'user': 'max', 'password': PW, 'trust': True, 'label': 'race'}).encode()
        codes = []
        h = type('H', (), {})()
        h.own_page, h.headers, h.rfile, h.wfile = (lambda: True), {'Content-Length': str(len(body))}, io.BytesIO(body), io.BytesIO()
        h.reply = lambda code, text: codes.append(code)
        h.send_error = h.send_response = codes.append
        h.send_header = h.end_headers = lambda *a: None
        with mock.patch.object(ds, 'password_ok', racing):
            ds.Handler.login(h)
        u = dh.store()['users']['max']
        return codes[0], len(u.get('devices', {})) - before, sum(v['epoch'] == u['epoch'] for v in ds.SESSIONS.values())

    def test_login_across_a_store_change_is_refused(self):
        # A login that checked the old password and finishes after a change must still be refused, and add no device
        # and no live session: set-password's change (the epoch moves), and MFA turned on (mfa_on leaves the epoch).
        self.assertEqual(self.racing_login(lambda st: st['users']['max'].update(epoch=st['users']['max']['epoch'] + 1)), (401, 0, 0),
                         'login_across_password_change_is_refused: status, new devices, live sessions')
        self.assertEqual(self.racing_login(lambda st: st['users']['max'].update(mfa=True)), (401, 0, 0),
                         'login_across_mfa_on_is_refused: status, new devices, live sessions')

    def test_expired_device_is_refused(self):
        # R04: a device older than its cookie's year is refused by the server, whatever cookie a client keeps sending.
        _, j5 = dh.login(trust=True, label='old-5')
        old = dh.device_id('old-5')
        dh.edit_store(lambda st: st['users']['max']['devices'][old].update(created='2025-01-01T00:00:00Z'))
        self.assertEqual((dh.get('/index.html', j5.only('pp_device')).status, dh.get('/index.html', j5).status), (302, 302),
                         'expired_device_is_refused: a device cookie past its year still gets in')

    def test_device_keeps_its_last_use(self):
        # A trusted device keeps when it was last used: set at its login, then moved by a use through its cookie or a
        # session it made, once the last one recorded is DEVICE_USED_EVERY old, and left alone by a use within that.
        _, j7 = dh.login(trust=True, label='used-7')
        d7 = dh.device_id('used-7')

        def dev():
            return dh.store()['users']['max']['devices'][d7]

        def set_used(t):
            dh.edit_store(lambda st: st['users']['max']['devices'][d7].update(used=t))
        self.assertEqual(dev()['used'], dev()['created'], 'device_keeps_its_last_use: not set at login')
        for jar in (j7.only('pp_device'), j7.only('pp_session')):
            set_used('2025-01-01T00:00:00Z')
            self.assertEqual(dh.get('/index.html', jar).status, 200)
            self.assertNotEqual(dev()['used'], '2025-01-01T00:00:00Z', f'device_keeps_its_last_use: a use through {list(jar)}')
            recent = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - 60))
            set_used(recent)
            self.assertEqual(dh.get('/index.html', jar).status, 200)
            self.assertEqual(dev()['used'], recent, f'device_keeps_its_last_use: a use through {list(jar)} a minute after the last')

    def test_cookies_are_secure(self):
        # Both cookies are HttpOnly and Secure. The session is SameSite=Strict; the device is SameSite=Lax, so a link
        # from another app or site still lets a trusted device in (bug: it met the login).
        r, _ = dh.login(trust=True, label='phone-6')
        sets = {c.split('=', 1)[0]: c for c in r.headers.get_all('Set-Cookie')}
        for name, site in (('pp_session', 'SameSite=Strict'), ('pp_device', 'SameSite=Lax')):
            for attr in ('HttpOnly', 'Secure', site):
                self.assertIn('; ' + attr, sets[name], f'cookies_are_secure: {name} lacks {attr}')

    def test_parallel_trusted_logins_keep_every_device(self):
        # 5 trusted logins at once each keep their device (the store is read, changed and written under one lock).
        n = len(dh.devices())
        threads = [threading.Thread(target=dh.login, kwargs={'trust': True, 'label': f'par-{i}'}) for i in range(5)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        self.assertEqual(len(dh.devices()), n + 5, f'parallel_trusted_logins_keep_every_device: {dh.devices()}')


class Lockout(Case):
    def test_login_lockout_after_five_failures(self):
        for i in range(1, 6):
            self.assertEqual(dh.login(password=f'wrong password {i}')[0].status, 401, f'login_lockout_after_five_failures: miss {i}')
        self.assertEqual((dh.login(password='wrong password 6')[0].status, dh.login()[0].status), (429, 429),
                         'login_lockout_after_five_failures: the sixth try, or the right password')

    def test_lockout_holds_under_parallel_logins(self):
        # Parallel attempts cannot slip past the count: 20 wrong logins at once give exactly five 401 and fifteen 429.
        codes = []
        threads = [threading.Thread(target=lambda i=i: codes.append(dh.login(password=f'wrong password {i}')[0].status)) for i in range(20)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        self.assertEqual((codes.count(401), codes.count(429)), (5, 15), f'lockout_holds_under_parallel_logins: {sorted(codes)}')


class Restart(Case):
    """POST /restart kicks the collector job through dashboard.sh --restart. launchctl and systemctl stubs record argv,
    so none reaches this machine's own."""

    def setUp(self):
        super().setUp()
        for c in ('launchctl', 'systemctl'):
            dh.write(os.path.join(dh.BIN, c), f'#!/usr/bin/env bash\nprintf \'%s %s\\n\' {c} "$*" >> "{F}/restarts"\n'
                     f'[ ! -e "{F}/restart-fail" ] || {{ echo \'restart refused\' >&2; exit 1; }}\n', 0o755)
        self.stamp = os.path.join(A, 'dashboard-restart-at')
        self.jar = dh.login(trust=True, label='restart-test')[1]
        env = mock.patch.dict(os.environ, CONVEYOR_HOST_OS='Darwin')
        env.start()
        self.addCleanup(env.stop)

    def rst(self, jar, path='/restart', origin=U):
        return dh.post(path, '{}', jar, origin)

    def restarts(self):
        return dh.lines(os.path.join(F, 'restarts'))

    def test_restart(self):
        r = self.rst(self.jar)
        # The command runs after the reply, in the request's own handler: once the call returns it has run.
        self.assertEqual((r.status, r.text), (202, 'restarting'), 'restart_runs_one_kickstart')
        self.assertEqual(self.restarts(), [f'launchctl kickstart -k gui/{os.getuid()}/com.conveyor.dashboard'], 'restart_runs_one_kickstart')
        self.assertIn('dashboard: restart requested by max from 127.0.0.1 at ', dh.LOG.getvalue(), 'restart_runs_one_kickstart: no log line')
        r = self.rst(self.jar)
        self.assertEqual(r.status, 429, f'restart_twice_in_a_minute_refused: {r!r}')
        self.assertIn('restarted under a minute ago', r.text)
        # The server is a child of the job the restart kills, so the cooldown is a file and outlives the server.
        dh.restart()
        self.assertEqual(self.rst(self.jar).status, 429, 'restart_cooldown_survives_server_restart')
        self.assertEqual(len(self.restarts()), 1, 'restart_twice_in_a_minute_refused: a second command ran')

    def test_restart_refusals_run_nothing(self):
        r = self.rst(dh.Jar())
        self.assertEqual((r.status, 'log in to restart' in r.text), (401, True), f'restart_logged_out_refused: {r!r}')
        self.assertEqual(self.rst(self.jar, origin='https://evil.example').status, 403, 'restart_from_another_origin_refused')
        self.assertEqual(self.rst(self.jar, '/p/x/restart').status, 403, 'restart_on_another_path_refused')
        self.assertEqual(self.restarts(), [], 'restart_refusals_run_nothing')
        self.assertFalse(os.path.exists(self.stamp), 'restart_refusals_run_nothing: a refused request wrote the cooldown stamp')

    def test_restart_command_failure_logged(self):
        # A failing command leaves its reason in the log, since the 202 has gone out by then.
        dh.write(os.path.join(F, 'restart-fail'), 'x\n')
        self.assertEqual(self.rst(self.jar).status, 202, 'restart_command_failure_logged')
        self.assertRegex(dh.LOG.getvalue(), r'dashboard: restart FAILED \(exit 1\): .*restart refused', 'restart_command_failure_logged')


if __name__ == '__main__':
    unittest.main()
