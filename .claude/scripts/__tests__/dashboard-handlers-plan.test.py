# SPDX-License-Identifier: Apache-2.0
"""The planner's routes (dashboard_server_plans.py) through dashboard_server.py's handler in this process
(dashboard_handlers.py), on the test host over the ssh stub: every route needs a login, a POST is an admin's from the
Board's own page, a cursor GET is any user's from anywhere, an id of another shape runs nothing, a log read gives the
whole lines after its cursor, and a launch answers 202 while its run goes on."""
import base64
import contextlib
import hashlib
import json
import os
import re
import shutil
import signal
import tempfile
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, F, calls, ds, fresh_control
from dashboard_plan_limits import PlanLimits
from dashboard_plan_stub import PLAN_STUB

ID = '0123456789ab'
PW2 = 'ana horse battery'
START = {'repo': 'sample', 'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'high', 'usd': 2.5, 'message': 'Plan the login page.'}
POSTS = (('/api/plans', START), (f'/api/plans/{ID}/step', {'repo': 'sample', 'rev': 3, 'message': 'And the logout.'}),
         (f'/api/plans/{ID}/resume', {'repo': 'sample', 'rev': 3}),
         (f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': 2}), (f'/api/plans/{ID}/preflight', {'repo': 'sample', 'rev': 3}),
         (f'/api/plans/{ID}/file', {'repo': 'sample', 'rev': 3}))
SEAT = {'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'high'}
REVIEW = {'repo': 'sample', 'rev': 3, 'seats': [dict(SEAT, lens='security'), dict(SEAT, model='claude-sonnet-5-5', lens='ux')], 'judge': dict(SEAT, effort='max')}
DECLINE = {'repo': 'sample', 'finding': 'F2', 'how': 'decline', 'reason': 'Out of scope: the logout is its own issue.', 'round': 1}
POSTS += ((f'/api/plans/{ID}/review', REVIEW), (f'/api/plans/{ID}/decide', DECLINE), (f'/api/plans/{ID}/budget', {'repo': 'sample', 'rev': 3, 'usd': 12.5}))
LOG = f'/api/plans/{ID}/log?repo=sample&cursor=0'
EVENTS = os.path.join(F, 'state', 'plans', ID, 'events.jsonl')
MOCKUP = os.path.join(F, 'state', 'plans', ID, 'artifacts', 'mockup', 'page.html')
MOCKUP_GET = f'/plan/mockup?repo=sample&id={ID}&name=page.html'


def mockup_get(text):
    """The GET of page.html as the Mockup lab asks for it: by its name and the sha256 of text, its version's bytes."""
    return f'{MOCKUP_GET}&sha256={hashlib.sha256(text.encode()).hexdigest()}'


class PlanRoutes(PlanLimits):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        dh.write(os.path.join(HM, 'conveyor', 'conveyor.sh'), PLAN_STUB.replace('"F/', f'"{F}/'), 0o755)
        fresh_control()
        dh.write(os.path.join(F, 'state', 'plans', ID, 'plan.json'), '{"run":1}')
        with open(os.path.join(dh.ROOT, 'conveyor', 'lib', 'mockup-max.json'), encoding='utf-8') as f:  # the host's mockup limit
            dh.write(os.path.join(HM, 'conveyor', 'lib', 'mockup-max.json'), f.read())
        self.adm = dh.login(trust=True, label='plan-test')[1]
        self.addCleanup(self.end_runner)

    def end_runner(self):
        """Each stub run's child stopped (a start's and a step's), so the next case in this process starts with none (pool-safe)."""
        for pid in dh.lines(os.path.join(F, 'runner-pid')):
            with contextlib.suppress(OSError, ValueError):
                os.kill(int(pid), signal.SIGKILL)

    def assert_nothing_ran(self, what):
        self.assertEqual(calls(), '', f'{what}: the host was asked {calls()!r}')

    def test_every_route_needs_a_login(self):
        # Bug it catches: a plan route served (or a plan started) to a caller with no login.
        for path, body in POSTS:
            r = dh.post(path, body)
            self.assertEqual(r.status, 401, f'post_needs_login: POST {path} {body} with no login answered {r!r}')
        for path in (LOG, '/api/plans?repo=sample'):
            r = dh.get(path)
            self.assertEqual(r.status, 401, f'get_needs_login: GET {path} with no login answered {r!r}')
        self.assert_nothing_ran('no_login_runs_nothing')

    def test_post_needs_the_boards_page_and_a_cursor_get_does_not(self):
        # Bug it catches: another site's page starting a plan from the owner's browser, or a log read refused because
        # a GET has no JSON type and no Origin of the page's (own_page() applied to a GET).
        for path, body in POSTS:
            r = dh.post(path, body, self.adm, origin='https://evil.example.com')
            self.assertEqual(r.status, 403, f'foreign_post_refused: POST {path} {body} from a foreign Origin answered {r!r}')
        self.assert_nothing_ran('foreign_post_runs_nothing')
        r = dh.get(LOG, self.adm, headers=[('Origin', 'https://evil.example.com')])
        self.assertEqual(r.status, 200, f'cursor_get_not_own_page: GET {LOG} with a foreign Origin answered {r!r}')

    def test_a_member_reads_but_cannot_launch_stop_or_file(self):
        # Bug it catches: a member starting a model's run, stopping one or filing cards (is_admin() not checked).
        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        for path, body in POSTS:
            r = dh.post(path, body, ana)
            self.assertEqual(r.status, 403, f'member_refused: POST {path} {body} by a member answered {r!r}')
        self.assert_nothing_ran('member_post_runs_nothing')
        r = dh.get(LOG, ana)
        self.assertEqual(r.status, 200, f'member_reads_log: GET {LOG} by a member answered {r!r}')
        r = dh.get('/api/plans?repo=sample', ana)
        self.assertEqual((r.status, r.json()), (200, [{'id': ID, 'run': 1}]), f'member_reads_list: GET /api/plans by a member answered {r!r}')
        self.assertEqual(r.headers.get('X-Plan-Access'), 'read', 'members must see a read-only plan list')
        self.assertEqual(dh.get('/api/plans?repo=sample', self.adm).headers.get('X-Plan-Access'), 'write')
        r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': 1}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: run 1 stopped'), f'admin_stops: POST stop by an admin answered {r!r}')

    def test_trash_is_opt_in_and_writes_cannot_omit_the_revision_or_exceed_limits(self):
        limits = self.launch_limits()
        for act in ('delete', 'restore'):
            path = f'/api/plans/{ID}/{act}'
            self.assertEqual(dh.post(path, {'repo': 'sample'}, self.adm).status, 400)
            self.assertEqual(dh.post(path, {'repo': 'sample', 'rev': 'x' * 4096}, self.adm).status, 413)
        self.assert_nothing_ran('invalid trash requests')
        for suffix in ('', '&includeTrash=1'):
            self.assertEqual(dh.get('/api/plans?repo=sample' + suffix, self.adm).status, 200)
        for act in ('delete', 'restore'):
            self.assertEqual(dh.post(f'/api/plans/{ID}/{act}', {'repo': 'sample', 'rev': 3}, self.adm).status, 200)
        self.assertEqual(calls().splitlines(), [f'CONVEYOR_MAIN={HM} plan {args}' for args in
                         ('list', 'list --all', f'delete {ID} --rev 3', f'restore {ID} --rev 3')])
        self.assertEqual(limits, [20] * 4)

    def test_copy_returns_only_the_new_id_without_starting_a_run(self):
        path = f'/api/plans/{ID}/copy'
        body = {'repo': 'sample', 'rev': 3, 'name': 'New (copy)'}
        self.assertEqual(dh.post(path, dict(body, name=' ' * 4096 + 'x'), self.adm).status, 413)
        self.assertEqual(dh.post(path, dict(body, name='a' * 81), self.adm).status, 400)
        r = dh.post(path, body, self.adm)
        self.assertEqual((r.status, r.text), (200, 'fedcba987654'))
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} plan copy {ID} --rev 3 -')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), body['name'])

    def test_move_invokes_plan_move_and_forwards_refusal(self):
        # Bug it catches (#3891): POST /api/plans/<id>/move dropped target or rev, accepted invalid bodies, or hid engine refusals.
        path = f'/api/plans/{ID}/move'
        for bad in ({'repo': 'sample', 'rev': 3}, {'repo': 'sample', 'to': 'sample', 'rev': 3},
                    {'repo': 'sample', 'to': '../evil', 'rev': 3}, {'repo': 'sample', 'to': 'widgetshop', 'rev': '3'},
                    {'repo': 'sample', 'to': 'widgetshop', 'rev': 3, 'extra': 1}):
            self.assertEqual(dh.post(path, bad, self.adm).status, 400, f'bad body {bad!r} accepted')
        self.assert_nothing_ran('invalid_move_runs_nothing')
        r = dh.post(path, {'repo': 'sample', 'to': 'widgetshop', 'rev': 3}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID} moved to widgetshop'))
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} plan move {ID} --to widgetshop --rev 3')
        dh.write(os.path.join(F, 'move-refuse'), '1')
        refused = dh.post(path, {'repo': 'sample', 'to': 'widgetshop', 'rev': 3}, self.adm)
        self.assertEqual(refused.status, 409)
        self.assertIn('filed issue', refused.text)

    def test_budget_validates_usd_and_invokes_plan_budget(self):
        # Bug it catches (#3903): POST /api/plans/<id>/budget accepted invalid usd/rev/extra keys or omitted usd/--rev when calling plan budget.
        path = f'/api/plans/{ID}/budget'
        for bad_usd in (0, 0.0, -5, -0.01, True, False, '12.5', None, 'abc', 1000000, 1.1234567):
            r = dh.post(path, {'repo': 'sample', 'rev': 3, 'usd': bad_usd}, self.adm)
            self.assertEqual(r.status, 400, f'bad usd {bad_usd!r} answered {r!r}')
        for bad in ({'repo': 'sample', 'rev': 3}, {'repo': 'sample', 'usd': 12.5},
                    {'repo': 'sample', 'rev': '3', 'usd': 12.5},
                    {'repo': 'sample', 'rev': 3, 'usd': 12.5, 'extra': 1}):
            r = dh.post(path, bad, self.adm)
            self.assertEqual(r.status, 400, f'bad body {bad!r} answered {r!r}')
        self.assert_nothing_ran('invalid_budget_runs_nothing')
        limits = self.launch_limits()
        r = dh.post(path, {'repo': 'sample', 'rev': 3, 'usd': 12.5}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: budget set to 12.5; planRev 4'))
        r = dh.post(path, {'repo': 'sample', 'rev': 4, 'usd': 15}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: budget set to 15; planRev 5'))
        self.assertEqual(calls().splitlines(), [f'CONVEYOR_MAIN={HM} plan budget {ID} 12.5 --rev 3',
                                                f'CONVEYOR_MAIN={HM} plan budget {ID} 15 --rev 4'])
        self.assertEqual(limits, [ds.PLAN_READ_LIMIT, ds.PLAN_READ_LIMIT])

    def test_rename_bounds_the_body_and_keeps_the_name_out_of_the_command(self):
        path = f'/api/plans/{ID}/rename'
        body = {'repo': 'sample', 'rev': 3, 'name': "Queue ' $(filters)"}
        self.assertEqual(dh.post(path, dict(body, description='x' * ds.PLAN_BODY), self.adm).status, 413)
        for name, status in [('a\u2028b', 400), ('a' * 81, 400), (None, 400)]:
            r = dh.post(path, dict(body, name=name), self.adm)
            self.assertEqual((r.status, r.headers.get_content_type()), (status, 'text/plain'))
            self.assertIn('name', r.text)
        self.assert_nothing_ran('bad_name_runs_nothing')
        self.assertEqual(dh.post(path, body, self.adm).status, 200)
        self.end_runner()
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} plan rename {ID} --rev 3 -')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), body['name'])

    def test_stop_and_resume_name_the_confirmed_rev_to_the_host(self):
        # Bug it catches: a Stop confirmed on run 1 that names only the plan, so a run started from the CLI between the
        # Board's last read and the host's command is the one stopped (or resumed): the host is given --rev, which
        # `plan stop|resume` checks, and a body with no rev, or one of another shape, runs nothing.
        for act in ('stop', 'resume'):
            path = f'/api/plans/{ID}/{act}'
            for body in ({'repo': 'sample'}, {'repo': 'sample', 'rev': True}, {'repo': 'sample', 'rev': -1},
                         {'repo': 'sample', 'rev': '3'}, {'repo': 'sample', 'rev': 1.5}):
                r = dh.post(path, body, self.adm)
                self.assertEqual(r.status, 400, f'rev_refused: POST {path} {body} answered {r!r}')
        self.assert_nothing_ran('bad_rev_runs_nothing')
        r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 7, 'run': 1}, self.adm)
        self.assertEqual(r.status, 200, f'stop_rev: POST stop with rev 7 answered {r!r}')
        r = dh.post(f'/api/plans/{ID}/resume', {'repo': 'sample', 'rev': 8}, self.adm)
        self.assertEqual(r.status, 202, f'resume_rev: POST resume with rev 8 answered {r!r}')
        self.end_runner()
        for want in (f'plan stop {ID} --rev 7 1', f'plan resume {ID} --rev 8'):
            self.assertIn(f'CONVEYOR_MAIN={HM} {want}\n', calls(), f'rev_sent: the host was not asked {want!r}')

    def test_file_names_the_confirmed_rev_to_the_host(self):
        # Bug it catches: File sent only the plan's id, so a batch that another session drafted again and had reviewed
        # after the owner's preflight and Confirm was filed in its place: the host is given --rev, which `plan file`
        # checks under the plan's lock, and a body with no rev, or one of another shape, runs nothing.
        path = f'/api/plans/{ID}/file'
        for body in ({'repo': 'sample'}, {'repo': 'sample', 'rev': '3'}, {'repo': 'sample', 'rev': -1}):
            r = dh.post(path, body, self.adm)
            self.assertEqual(r.status, 400, f'file_rev_refused: POST {path} {body} answered {r!r}')
        self.assert_nothing_ran('file_bad_rev_runs_nothing')
        r = dh.post(path, {'repo': 'sample', 'rev': 9}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID} is filed'), f'file_rev: POST {path} with rev 9 answered {r!r}')
        self.assertIn(f'CONVEYOR_MAIN={HM} plan file {ID} --rev 9', calls().splitlines(), f'file_rev_sent: the host was asked {calls()!r}')

    def test_step_review_and_preflight_require_and_forward_the_confirmed_rev(self):
        # Self-heals entry h590143dbb905 (B4). Bug it catches: step, review (multi-seat and one-seat forms) and
        # preflight carried no rev, so a plan changed by another session between Confirm and the POST got a paid turn,
        # a paid review or a preflight on the newer revision with no refusal.
        one_seat = {'repo': 'sample', 'reviewer': dict(SEAT, cli='codex', model='gpt-6.2-sol', effort='low'), 'judge': SEAT}
        bases = (
            (f'/api/plans/{ID}/step', {'repo': 'sample', 'message': 'Next.'}),
            (f'/api/plans/{ID}/review', {'repo': 'sample', 'seats': [dict(SEAT, lens='security')]}),
            (f'/api/plans/{ID}/review', one_seat),
            (f'/api/plans/{ID}/preflight', {'repo': 'sample'}),
        )
        for path, base in bases:
            for extra in ({}, {'rev': '5'}, {'rev': -1}, {'rev': True}, {'rev': 1.5}):
                body = {**base, **extra}
                r = dh.post(path, body, self.adm)
                self.assertEqual(r.status, 400, f'rev_refused: POST {path} {body} answered {r!r}')
        self.assert_nothing_ran('step_review_preflight_bad_rev_runs_nothing')
        self.assertEqual(dh.post(f'/api/plans/{ID}/step', {'repo': 'sample', 'rev': 5, 'message': 'Next.'}, self.adm).status, 202)
        self.assertEqual(dh.post(f'/api/plans/{ID}/review', {'repo': 'sample', 'rev': 6, 'seats': [dict(SEAT, lens='security')]}, self.adm).status, 202)
        self.assertEqual(dh.post(f'/api/plans/{ID}/review', {**one_seat, 'rev': 7}, self.adm).status, 202)
        self.assertEqual(dh.post(f'/api/plans/{ID}/preflight', {'repo': 'sample', 'rev': 8}, self.adm).status, 200)
        self.end_runner()
        got = calls()
        for want in (
            f'plan step {ID} --rev 5 -',
            f'plan review {ID} --rev 6 --seat claude,claude-opus-5-5,high,security',
            f'plan review {ID} --rev 7 --seat codex,gpt-6.2-sol,low,general --judge claude,claude-opus-5-5,high',
            f'plan preflight {ID} --rev 8',
        ):
            self.assertIn(want, got, f'rev_sent: the host was not asked {want!r}; got {got!r}')

    def test_file_never_turns_a_partial_answer_into_an_unconditional_retry(self):
        path = f'/api/plans/{ID}/file'
        base = {'repo': 'sample', 'rev': 3, 'journalSha': 'a' * 64, 'at': 2}
        url = 'https://github.com/o/r/issues/202'
        absent = dict(base, resolution='absent')
        found = dict(base, resolution='found', url=url)
        for bad in (base, dict(absent, url=url), dict(base, resolution='found'), dict(found, at=True),
                    dict(found, at=41), dict(found, journalSha='A' * 64), dict(found, url=url + '?'),
                    dict(found, url=url + '1' * 2048), dict(base, resolution='retry')):
            self.assertEqual(dh.post(path, bad, self.adm).status, 400, bad)
        self.assert_nothing_ran('bad_file_answer')
        for body, flag in ((found, f'--found {url}'), (absent, '--not-filed')):
            self.assertEqual(dh.post(path, body, self.adm).status, 200)
            self.assertIn(f'plan file {ID} --rev 3 --journal-sha {base["journalSha"]} --at 2 {flag}', calls())

    def test_file_queue_forwards_flag_enforces_release_right_and_logs_releaser(self):
        # Bug it catches (#3926): plan file endpoint dropped queue: true, accepted non-boolean/false queue values,
        # skipped the release-right check on queued filings, or failed to record the pressing user as the releaser.
        path = f'/api/plans/{ID}/file'
        for bad in (False, 1, 'true', None):
            r = dh.post(path, {'repo': 'sample', 'rev': 9, 'queue': bad}, self.adm)
            self.assertEqual(r.status, 400, f'file_queue_bad_refused: queue={bad!r} answered {r!r}')
        self.assert_nothing_ran('file_queue_bad_runs_nothing')

        dh.write(dh.RULINGS, '')
        # File and queue inherited the launcher's Foreman marks and failed to release.
        conv = os.path.join(HM, 'conveyor', 'conveyor.sh')
        dh.write(conv, 'test -z "$CONVEYOR_FOREMAN$CLAUDE_CODE_SESSION_ID$CONVEYOR_LANE" || exit 1\n' + dh.read(conv), 0o755)
        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN='1', CLAUDE_CODE_SESSION_ID='session', CONVEYOR_LANE='research'):
            r = dh.post(path, {'repo': 'sample', 'rev': 9, 'queue': True}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID} is filed'), f'file_queue_ok: {r!r}')
        self.assertIn(f'CONVEYOR_MAIN={HM} plan file {ID} --rev 9 --queue', calls().splitlines())
        row = dh.last_row(dh.RULINGS)
        self.assertEqual((row['question'], row['user'], row['source']),
                         (f'Board plan: file {ID} --queue', dh.login.__defaults__[4], 'dashboard'))

        url = 'https://github.com/o/r/issues/202'
        r = dh.post(path, {'repo': 'sample', 'rev': 3, 'journalSha': 'a' * 64, 'at': 2,
                           'resolution': 'found', 'url': url, 'queue': True}, self.adm)
        self.assertEqual(r.status, 200, f'file_queue_recovery: {r!r}')
        self.assertIn(f'plan file {ID} --rev 3 --journal-sha {"a" * 64} --at 2 --found {url} --queue', calls())

        with mock.patch('dashboard_server_plans.can_release', return_value=False):
            lst = dh.get('/api/plans?repo=sample', self.adm)
            self.assertEqual((lst.headers.get('X-Plan-Access'), lst.headers.get('X-Plan-Release')), ('write', 'read'))
            before = calls()
            denied = dh.post(path, {'repo': 'sample', 'rev': 9, 'queue': True}, self.adm)
            self.assertEqual(denied.status, 403, f'file_queue_no_release: {denied!r}')
            self.assertEqual(calls(), before, 'denied queue filing must run nothing')
            held = dh.post(path, {'repo': 'sample', 'rev': 9}, self.adm)
            self.assertEqual(held.status, 200, f'file_held_still_allowed: {held!r}')

        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        self.assertEqual(dh.get('/api/plans?repo=sample', ana).headers.get('X-Plan-Release'), 'write')
        self.assertEqual(dh.post(path, {'repo': 'sample', 'rev': 9, 'queue': True}, ana).status, 403)

    def test_file_resume_of_queued_journal_enforces_release_right_and_logs_releaser_without_flag(self):
        # Bug it catches (#3926, E1): resuming a stopped queued filing without queue: true in the POST body
        # bypassed can_release() and skipped log_ruling() even though pfclaim() keeps queue: true and releases.
        path = f'/api/plans/{ID}/file'
        journal = os.path.join(F, 'state', 'plans', ID, 'filing', 'journal.json')
        os.makedirs(os.path.dirname(journal), exist_ok=True)
        try:
            dh.write(journal, json.dumps({'queue': True, 'queued': None}))
            with mock.patch('dashboard_server_plans.can_release', return_value=False):
                denied = dh.post(path, {'repo': 'sample', 'rev': 3, 'journalSha': 'a' * 64, 'at': 2,
                                        'resolution': 'absent'}, self.adm)
                self.assertEqual(denied.status, 403, f'queued_journal_denied: {denied!r}')
                self.assertNotIn(' plan file ', calls(), 'denied queued journal resume must not run plan file')

            dh.write(dh.RULINGS, '')
            resumed = dh.post(path, {'repo': 'sample', 'rev': 3, 'journalSha': 'a' * 64, 'at': 2,
                                     'resolution': 'absent'}, self.adm)
            self.assertEqual(resumed.status, 200, f'queued_journal_resumed: {resumed!r}')
            row = dh.last_row(dh.RULINGS)
            self.assertEqual((row['question'], row['user'], row['source']),
                             (f'Board plan: file {ID} --queue', dh.login.__defaults__[4], 'dashboard'))

            dh.write(dh.RULINGS, '')
            dh.write(journal, json.dumps({'queue': True, 'queued': '2026-12-21T23:00:00Z'}))
            with mock.patch('dashboard_server_plans.can_release', return_value=False):
                already = dh.post(path, {'repo': 'sample', 'rev': 3}, self.adm)
                self.assertEqual(already.status, 200, f'already_queued_not_blocked: {already!r}')
            self.assertEqual(dh.read(dh.RULINGS), '', 'already-released journal must not log another ruling')
        finally:
            if os.path.exists(journal):
                os.remove(journal)

    def test_stop_of_a_review_round_names_the_round_to_the_host(self):
        # Bug it catches: Stop review confirmed on round 1 named no round, so a round 2 started since (same planRev) was
        # the one stopped: the host is given --round, which `plan stop` checks; a round with a run, or of another shape,
        # runs nothing.
        path = f'/api/plans/{ID}/stop'
        # An untargeted stop could end a replacement run.
        for body in ({'repo': 'sample', 'rev': 3}, {'repo': 'sample', 'rev': 3, 'round': 1, 'run': 1}, {'repo': 'sample', 'rev': 3, 'round': 0},
                     {'repo': 'sample', 'rev': 3, 'round': '1'}, {'repo': 'sample', 'rev': 3, 'round': True}):
            r = dh.post(path, body, self.adm)
            self.assertEqual(r.status, 400, f'round_refused: POST {path} {body} answered {r!r}')
        self.assert_nothing_ran('bad_round_runs_nothing')
        # A run's shorter timeout cut off the reply during the review's 120 s shutdown window.
        limits = self.launch_limits()
        r = dh.post(path, {'repo': 'sample', 'rev': 3, 'round': 2}, self.adm)
        self.assertEqual(r.status, 200, f'stop_round: POST stop with round 2 answered {r!r}')
        self.assertGreater(limits[-1], 120)
        self.assertIn(f'CONVEYOR_MAIN={HM} plan stop {ID} --rev 3 --round 2', calls().splitlines(), f'round_sent: the host was asked {calls()!r}')

    def test_preflight_answers_with_the_validators_own_refusal(self):
        # Bug it catches: Stage 5's preflight (parts/plan-file.js) shown a pass for a refused batch, or a refusal with
        # no reason of the host's batch validator (`plan preflight`), as a stop's and a filing's reply was 200 alone; or
        # a refusal cut to its last line, the count, with the line that names the uncovered control dropped
        # (mockupfile(), commands/parts.sh, prints each control line before the count).
        path = f'/api/plans/{ID}/preflight'
        r = dh.post(path, {'repo': 'sample', 'rev': 3}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID} passes each check of its filing; nothing filed'),
                         f'preflight_passes: POST {path} answered {r!r}')
        dh.write(os.path.join(F, 'preflight-refuse'), '')
        r = dh.post(path, {'repo': 'sample', 'rev': 3}, self.adm)
        self.assertEqual((r.status, r.text), (409, 'conveyor: mockup line 3: <button>Start</button>\nconveyor: planissues: 1 line(s) of the mockup ui draw a control'),
                         f'preflight_refused: POST {path} answered {r!r}')
        self.assertIn(f'plan preflight {ID} --rev 3', calls(), f'preflight_runs_plan_preflight: the host was asked {calls()!r}')

    def test_bad_and_traversing_ids_run_nothing(self):
        # Bug it catches: an id or cursor of another shape put into the host's command or path (../ out of the plans
        # folder), or a cursor the tail cannot take.
        bad = ('/api/plans/../log?repo=sample&cursor=0', '/api/plans/..%2f..%2fetc/log?repo=sample&cursor=0',
               '/api/plans/0123456789a/log?repo=sample&cursor=0', f'/api/plans/{ID}/log?repo=sample&cursor=-1',
               f'/api/plans/{ID}/log?repo=sample', f'/api/plans/{ID}/log?repo=../x&cursor=0', '/api/plans/x/../../log?repo=sample&cursor=0')
        for path in bad:
            r = dh.get(path, self.adm)
            self.assertIn(r.status, (400, 404), f'bad_get_refused: GET {path} answered {r!r}')
        for path in ('/api/plans/../stop', '/api/plans/..%2fetc/file', '/api/plans/0123456789AB/resume'):
            r = dh.post(path, {'repo': 'sample'}, self.adm)
            self.assertEqual(r.status, 400, f'bad_post_refused: POST {path} answered {r!r}')
        self.assert_nothing_ran('bad_id_runs_nothing')

    def test_cursor_polling_gives_whole_lines_after_the_cursor(self):
        # Bug it catches: a log read that gives the events again from the start, skips one, or gives a line still being
        # written (then counts it, so its end is never read).
        e = [json.dumps({'run': 1, 'kind': 'text', 'text': f't{i}'}) for i in range(3)]
        dh.write(EVENTS, f'{e[0]}\n{e[1]}\n{{"run": 1, "ki')
        r = dh.get(LOG, self.adm)
        self.assertEqual((r.status, r.json()), (200, {'events': [json.loads(e[0]), json.loads(e[1])], 'cursor': 2, 'more': False}),
                         f'first_read: GET {LOG} answered {r!r}')
        dh.write(EVENTS, f'{e[0]}\n{e[1]}\n{e[2]}\n')
        path = f'/api/plans/{ID}/log?repo=sample&cursor=2'
        r = dh.get(path, self.adm)
        self.assertEqual(r.json(), {'events': [json.loads(e[2])], 'cursor': 3, 'more': False}, f'next_read: GET {path} answered {r!r}')
        path = f'/api/plans/{ID}/log?repo=sample&cursor=3'
        r = dh.get(path, self.adm)
        self.assertEqual(r.json(), {'events': [], 'cursor': 3, 'more': False}, f'read_at_end: GET {path} answered {r!r}')
        path = '/api/plans/aaaaaaaaaaaa/log?repo=sample&cursor=0'
        r = dh.get(path, self.adm)
        self.assertEqual(r.status, 404, f'no_such_plan: GET {path} answered {r!r}')

    def test_draft_requires_login_and_never_caches_source(self):
        path = f'/api/plans/{ID}/draft?repo=sample'
        self.assertEqual(dh.get(path).status, 401)
        self.assertIn(dh.get(path.replace(ID, '..'), self.adm).status, (400, 404))
        self.assert_nothing_ran('bad_draft_runs_nothing')
        r = dh.get(path, self.adm)
        self.assertEqual((r.status, r.headers.get('Cache-Control')), (200, 'no-store'))
        self.assertEqual(r.json()['markdown'], '# Plan')

    def test_repair_starts_a_run_with_the_selected_issues_on_stdin(self):
        data = {'draftPoints': [{'kind': 'cause', 'issue': 2, 'line': None, 'text': 'Missing cause'}],
                'issues': [{'at': 2, 'title': 'Keep filters', 'body': 'Save the selection.'}]}
        r = dh.post(f'/api/plans/{ID}/repair', dict(data, repo='sample', rev=3), self.adm)
        self.assertEqual(r.status, 202)
        self.assertIn(f'CONVEYOR_MAIN={HM} plan repair {ID} --rev 3 -', calls().splitlines())
        self.assertEqual(json.loads(dh.read(os.path.join(F, 'plan-stdin'))), data)

    def test_draft_fixes_keep_the_revision_and_only_resend_starts_a_run(self):
        path = f'/api/plans/{ID}/'
        body = {'repo': 'sample', 'rev': 3}
        for choice in (True, 0, 'leave now'):
            self.assertEqual(dh.post(path + 'choice', dict(body, line=7, choice=choice), self.adm).status, 400)
        self.assert_nothing_ran('invalid choice')
        for act, fields, command in [('choice', {'line': 7, 'choice': 2}, f'edit {ID} --rev 3 7 2'),
                                     ('recover', {}, f'recover {ID} --rev 3'), ('resend', {}, f'resend {ID} --rev 3')]:
            r = dh.post(path + act, dict(body, **fields), self.adm)
            self.assertEqual(r.status, 202 if act == 'resend' else 200)
            self.assertIn(f'CONVEYOR_MAIN={HM} plan {command}', calls().splitlines())

    def test_edit_accepts_one_standalone_issue_but_refuses_an_empty_batch(self):
        path = f'/api/plans/{ID}/edit'
        draft = {'markdown': '# Plan', 'issues': [{'title': 'Keep filters', 'body': 'Save the selection.'}]}
        body = dict(draft, repo='sample', rev=3)
        self.assertEqual(dh.post(path, dict(body, issues=[]), self.adm).status, 400)
        self.assertEqual(dh.post(path, body, self.adm).status, 200)
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} plan edit {ID} --rev 3 -')
        self.assertEqual(json.loads(dh.read(os.path.join(F, 'plan-stdin'))), draft)

    def test_edit_refuses_extra_fields_and_streams_large_drafts_on_the_given_revision(self):
        path = f'/api/plans/{ID}/edit'
        issue = {'title': 'Keep filters', 'body': 'é' * 65000}
        draft = {'markdown': '# Plan', 'issues': [issue, issue]}
        body = dict(draft, repo='sample', rev=3)
        for bad in (dict(body, mockup='other'), dict(body, issues=[issue, dict(issue, at=1)]),
                    dict(body, markdown='é' * 65536), dict(body, markdown='\0')):
            self.assertEqual(dh.post(path, bad, self.adm).status, 400)
        self.assert_nothing_ran('bad_edit_runs_nothing')
        self.assertEqual(dh.post(path, body, self.adm).status, 200)
        self.assertEqual(calls(), f'CONVEYOR_MAIN={HM} plan edit {ID} --rev 3 -')
        self.assertEqual(json.loads(dh.read(os.path.join(F, 'plan-stdin'))), draft)

    def test_talk_read_gives_the_saved_messages(self):
        # Bug it catches: a plan resumed after a reload showed an empty chat, as no route gave its saved talk
        # (messages.jsonl); and a talk read with no login, or of an id of another shape, that runs on the host.
        talk = f'/api/plans/{ID}/talk?repo=sample'
        m = [{'run': 1, 'role': 'user', 'text': 'Plan the login page.'}, {'run': 1, 'role': 'assistant', 'text': 'Two decisions.'}]
        dh.write(os.path.join(F, 'state', 'plans', ID, 'messages.jsonl'), ''.join(json.dumps(x) + '\n' for x in m))
        r = dh.get(talk)
        self.assertEqual(r.status, 401, f'talk_needs_login: GET {talk} with no login answered {r!r}')
        for path in ('/api/plans/../talk?repo=sample', '/api/plans/0123456789a/talk?repo=sample', f'/api/plans/{ID}/talk?repo=../x'):
            r = dh.get(path, self.adm)
            self.assertIn(r.status, (400, 404), f'bad_talk_refused: GET {path} answered {r!r}')
        self.assert_nothing_ran('bad_talk_runs_nothing')
        r = dh.get(talk, self.adm)
        self.assertEqual((r.status, r.json()), (200, {'messages': m}), f'talk_read: GET {talk} answered {r!r}')
        path = '/api/plans/aaaaaaaaaaaa/talk?repo=sample'
        r = dh.get(path, self.adm)
        self.assertEqual(r.status, 404, f'no_such_plan: GET {path} answered {r!r}')

    def test_a_launch_answers_202_while_its_run_lives(self):
        # Bug it catches: a launch that waits for its run (or its output) before it answers, so the page's request meets
        # the handler's timeout; a launch let run for longer than the handler's timeout; a message lost on its way to the
        # host's stdin.
        asked = self.launch_limits()
        r = dh.post('/api/plans', START, self.adm)
        self.assertEqual((r.status, r.json()), (202, {'plan': ID, 'run': 1, 'runId': f'{ID}.1'}), f'start_202: POST /api/plans {START} answered {r!r}')
        pid = int(dh.lines(os.path.join(F, 'runner-pid'))[-1])
        os.kill(pid, 0)  # ProcessLookupError: the reply came only after the run had ended
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), START['message'], 'start_message_on_stdin')
        self.assertIn(f'CONVEYOR_MAIN={HM} plan start --cli claude --model claude-opus-5-5 --effort high --usd 2.5 -', calls(), 'start_command')
        r = dh.post(f'/api/plans/{ID}/step', {'repo': 'sample', 'rev': 3, 'message': 'And the logout.'}, self.adm)
        self.assertEqual((r.status, r.json()['runId']), (202, f'{ID}.2'), f'step_202: POST step answered {r!r}')
        self.assert_under_handler_timeout(asked, 'launch_limit')

    def test_the_one_seat_review_runs_plan_review(self):
        # Bug it catches: the one-seat review body ({repo, rev, reviewer, judge}, which the server still takes beside Review
        # plan's seats) refused, or run as a command of its own apart from Review plan's; or a reviewer with a lens or a
        # bad model put into the command.
        rv = {'repo': 'sample', 'rev': 3, 'reviewer': dict(SEAT, cli='codex', model='gpt-6.2-sol', effort='low'), 'judge': SEAT}
        for body in (dict(rv, reviewer=dict(rv['reviewer'], lens='ux')), dict(rv, reviewer=dict(rv['reviewer'], model='a,b')),
                     {k: v for k, v in rv.items() if k != 'judge'}, dict(rv, seats=[dict(SEAT, lens='ux')])):
            r = dh.post(f'/api/plans/{ID}/review', body, self.adm)
            self.assertEqual(r.status, 400, f'bad_review_refused: POST review {body} answered {r!r}')
        self.assert_nothing_ran('bad_reviews_run_nothing')
        r = dh.post(f'/api/plans/{ID}/review', rv, self.adm)
        self.assertEqual((r.status, r.text), (202, f'conveyor: plan {ID}: review round 1 started'), f'review_202: POST review {rv} answered {r!r}')
        self.assertIn(f'plan review {ID} --rev 3 --seat codex,gpt-6.2-sol,low,general --judge claude,claude-opus-5-5,high', calls(), 'review_command')

    def test_a_step_with_a_seat_runs_plan_step_on_it(self):
        # Follow-up of 3237 (F2). Bug it catches: a step's seat (the Board's /model on an open plan) refused, or left
        # out of the host's command, so the turn ran on the plan's first seat; or a seat of another shape put into it.
        step = {'repo': 'sample', 'rev': 3, 'message': 'Why B?'}
        for seat in (dict(SEAT, model='a b'), {'cli': 'codex', 'model': 'gpt-6.2-sol'}, dict(SEAT, lens='ux'), 'codex'):
            r = dh.post(f'/api/plans/{ID}/step', dict(step, seat=seat), self.adm)
            self.assertEqual(r.status, 400, f'bad_seat_refused: POST step with seat {seat!r} answered {r!r}')
        self.assert_nothing_ran('bad_seats_run_nothing')
        r = dh.post(f'/api/plans/{ID}/step', dict(step, seat={'cli': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'low'}), self.adm)
        self.assertEqual((r.status, r.json()['runId']), (202, f'{ID}.2'), f'step_seat_202: POST step with a seat answered {r!r}')
        self.assertIn(f'plan step {ID} --cli codex --model gpt-6.2-sol --effort low --rev 3 -', calls(), 'step_seat_command')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), 'Why B?', 'step_seat_message_on_stdin')

    def test_resume_with_a_seat_runs_plan_resume_on_it(self):
        # Issue 3902. Bug it catches: POST /api/plans/<id>/resume rejected a seat override or dropped it before
        # calling `plan resume`, or let an invalid seat shape reach the host.
        base = {'repo': 'sample', 'rev': 3}
        for seat in (dict(SEAT, model='a b'), {'cli': 'codex', 'model': 'gpt-6.2-sol'}, dict(SEAT, lens='ux'), 'codex'):
            r = dh.post(f'/api/plans/{ID}/resume', dict(base, seat=seat), self.adm)
            self.assertEqual(r.status, 400, f'bad_resume_seat_refused: POST resume with seat {seat!r} answered {r!r}')
        self.assert_nothing_ran('bad_resume_seats_run_nothing')
        r = dh.post(f'/api/plans/{ID}/resume', dict(base, seat={'cli': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'low'}), self.adm)
        self.assertEqual((r.status, r.json()['runId']), (202, f'{ID}.2'), f'resume_seat_202: POST resume with a seat answered {r!r}')
        self.assertIn(f'plan resume {ID} --cli codex --model gpt-6.2-sol --effort low --rev 3', calls(), 'resume_seat_command')

    def test_stop_names_only_the_requested_run(self):
        for run in ('2', True, 0, 2.0):
            r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': run}, self.adm)
            self.assertEqual(r.status, 400, f'bad_run_refused: POST stop with run {run!r} answered {r!r}')
        self.assert_nothing_ran('bad_bodies_run_nothing')
        limits = self.launch_limits()
        r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': 2}, self.adm)
        self.assertEqual(r.status, 200, f'stop_run_200: POST stop with run 2 answered {r!r}')
        self.assertEqual(limits, [ds.PLAN_STOP_LIMIT], 'ordinary runs must not wait for review shutdown')
        self.assertTrue(calls().endswith(f'plan stop {ID} --rev 3 2'), f'stop_names_its_run: the host was asked {calls()!r}')

    def test_a_launch_that_hangs_is_cut_at_its_limit(self):
        # Bug it catches: a launch with no bound, or with one of the handler's timeout or more, which holds the request
        # past that timeout when the host hangs.
        dh.write(os.path.join(F, 'plan-hang'), '')
        asked = self.launch_limits(cap=1)  # the production limit is checked, then cut to 1 s: else this case waits it out
        r = dh.post('/api/plans', START, self.adm)
        self.assertEqual(r.status, 504, f'hang_504: POST /api/plans on a host that hangs answered {r!r}')
        self.assert_under_handler_timeout(asked, 'hang_limit')

    def test_a_review_runs_plan_review_and_answers_once_its_round_starts(self):
        # Bug it catches: Review plan sent as a planner turn (no reviewer or Judge runs, no round.json), each reviewer
        # put on one seat, the Judge left out, or a review whose round runs for minutes held until it ends (past the
        # handler's timeout) or ended with the request.
        asked = self.launch_limits()
        r = dh.post(f'/api/plans/{ID}/review', REVIEW, self.adm)
        self.assertEqual((r.status, r.text), (202, f'conveyor: plan {ID}: review round 1 started'), f'review_202: POST review {REVIEW} answered {r!r}')
        os.kill(int(dh.lines(os.path.join(F, 'runner-pid'))[-1]), 0)  # ProcessLookupError: the review ended with the request
        self.assertIn(f'plan review {ID} --rev 3 --seat claude,claude-opus-5-5,high,security --seat claude,claude-sonnet-5-5,high,ux '
                      '--judge claude,claude-opus-5-5,max', calls(), 'review_command')
        self.assert_under_handler_timeout(asked, 'review_limit')

    def test_review_finished_before_pid_poll_is_not_refused(self):
        dh.write(os.path.join(F, 'review-done'), '')
        r = dh.post(f'/api/plans/{ID}/review', REVIEW, self.adm)
        self.assertEqual(r.status, 202, r.text)

    def test_a_review_the_host_refuses_answers_its_reason(self):
        # Bug it catches: a review that prvfreeze() refused (a live run, a spent cap) told as started, or with no reason.
        dh.write(os.path.join(F, 'review-refuse'), '')
        r = dh.post(f'/api/plans/{ID}/review', REVIEW, self.adm)
        self.assertEqual((r.status, r.text), (409, f'conveyor: plan {ID} has a live run: review it when the run ends; nothing started'),
                         f'review_refused: POST review on a host that refuses it answered {r!r}')

    def test_a_pick_runs_plan_pick_on_its_rev(self):
        # Review follow-ups of 3218, F2 and F3. Bug it catches: the Board had no route to store a pick, so Send choices
        # only sent a planner turn and the Decisions tick stayed off. A pick runs `plan pick` on the rev the Board
        # showed; an option or decision name of another shape runs nothing.
        pick = {'repo': 'sample', 'decision': 'd1', 'option': 'H', 'rev': 3}
        r = dh.post(f'/api/plans/{ID}/pick', pick, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: the decision d1 stored; planRev 4'), f'pick_200: POST pick {pick} answered {r!r}')
        self.assertIn(f'plan pick {ID} d1 H --rev 3', calls(), f'pick_command: POST pick {pick} ran {calls()!r}')
        # Clear pick used to reject the engine's none option.
        r = dh.post(f'/api/plans/{ID}/pick', dict(pick, option='none'), self.adm)
        self.assertEqual(r.status, 200)
        self.assertIn(f'plan pick {ID} d1 none --rev 3', calls())
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        for body in (dict(pick, option=''), dict(pick, option='I'), dict(pick, decision='-x'), dict(pick, decision='a b'),
                     dict(pick, rev='3'), {k: v for k, v in pick.items() if k != 'rev'}):
            r = dh.post(f'/api/plans/{ID}/pick', body, self.adm)
            self.assertEqual(r.status, 400, f'bad_pick_refused: POST pick {body} answered {r!r}')
        self.assert_nothing_ran('bad_pick_runs_nothing')

    def test_a_draft_runs_plan_draft_on_its_rev_and_answers_as_a_step(self):
        # Bug it catches: Review plan on a batch that is not fresh had no route to draft it first, so the review was
        # refused (prvfreeze(): "run plan draft"); a draft that answers with no run the page can follow; a draft on a
        # rev that is not a number reaching the host.
        draft = {'repo': 'sample', 'rev': 3}
        r = dh.post(f'/api/plans/{ID}/draft', draft, self.adm)
        self.assertEqual((r.status, r.json()), (202, {'plan': ID, 'run': 2, 'runId': f'{ID}.2'}), f'draft_202: POST draft {draft} answered {r!r}')
        self.assertIn(f'CONVEYOR_MAIN={HM} plan draft {ID} --rev 3\n', calls(), f'draft_command: POST draft {draft} ran {calls()!r}')
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        for body in (dict(draft, rev='3'), dict(draft, rev=1.5), {'repo': 'sample'}, dict(draft, message=' \n'),
                     dict(draft, message=None), dict(draft, message='a\x00b'), dict(draft, seat={'cli': 'codex'}),
                     dict(draft, seat=dict(SEAT, model='a b'))):
            r = dh.post(f'/api/plans/{ID}/draft', body, self.adm)
            self.assertEqual(r.status, 400, f'bad_draft_refused: POST draft {body} answered {r!r}')
        self.assert_nothing_ran('bad_draft_runs_nothing')

    def test_draft_forwards_the_seat_and_revision_message_independently(self):
        # A draft could drop the seat, pass the message as an argument or ask for stdin without a message.
        flags = ' --cli claude --model claude-opus-5-5 --effort high'
        for extra, args in (({'seat': SEAT}, flags + ' --rev 3'), ({'message': 'Split it.'}, ' --rev 3 -'),
                            ({'seat': SEAT, 'message': 'Keep $1.\nAdd tests.'}, flags + ' --rev 3 -')):
            r = dh.post(f'/api/plans/{ID}/draft', dict(extra, repo='sample', rev=3), self.adm)
            self.assertEqual(r.status, 202, extra)
            self.assertIn(f'plan draft {ID}{args}\n', calls(), extra)
            if 'message' in extra:
                self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), extra['message'])

    def test_a_decision_runs_plan_decide_with_its_reason_on_stdin(self):
        # Bug it catches: a decline kept only on the Board (the filing gate still sees the P0 open), its reason lost on
        # its way to `plan decide`, or a body of another shape (a decline with no reason, a seat with a comma) run.
        r = dh.post(f'/api/plans/{ID}/decide', DECLINE, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: finding F2 of review round 1: decline'), f'decide_200: POST decide {DECLINE} answered {r!r}')
        self.assertIn(f'plan decide {ID} F2 decline - --round 1', calls(), 'decide_command')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), DECLINE['reason'], 'decide_reason_on_stdin')
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        # Bug it catches: a Reopen of a recorded decline refused on its way, so the decline stays in the gate's exceptions;
        # or its decided dropped, so `plan decide` cannot refuse it over a newer decline of the same finding.
        reopen = {'repo': 'sample', 'finding': 'F2', 'how': 'open', 'round': 3, 'decided': 2}
        r = dh.post(f'/api/plans/{ID}/decide', reopen, self.adm)
        self.assertEqual(r.status, 200, f'reopen_200: POST decide {reopen} answered {r!r}')
        self.assertIn(f'plan decide {ID} F2 open --round 3 --decided 2', calls(), f'reopen_command: POST decide {reopen} ran {calls()!r}')
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        # A decision with no round, or one not a whole number above 0, is refused: `plan decide` would then record it
        # on whatever round is the latest, another finding of the same id.
        nr = {k: v for k, v in DECLINE.items() if k != 'round'}
        bad = ({'repo': 'sample', 'finding': 'F2', 'how': 'decline', 'round': 1}, dict(DECLINE, how='accept'), dict(DECLINE, finding='F0'),
               nr, dict(DECLINE, round='1'), dict(DECLINE, round=0), dict(DECLINE, round=True), dict(reopen, reason='why'),
               dict(DECLINE, how='reopen'), dict(REVIEW, seats=[]), dict(REVIEW, seats=[dict(SEAT, lens='a,b')]),
               dict(REVIEW, seats=[SEAT]), dict(REVIEW, judge=dict(SEAT, lens='ux')))
        for body in bad:
            path = f'/api/plans/{ID}/{"review" if "seats" in body else "decide"}'
            r = dh.post(path, body, self.adm)
            self.assertEqual(r.status, 400, f'bad_body_refused: POST {path} {body} answered {r!r}')
        self.assert_nothing_ran('bad_body_runs_nothing')

    def test_a_decision_with_a_null_reason_reads_no_stdin(self):
        # Issue 3237 (A9). Bug it catches: an accept with "reason": null, which the body check takes, ran `plan decide
        # ... -`, so the host read a reason from stdin the server never gave, and refused it or waited to its limit.
        body = {'repo': 'sample', 'finding': 'F2', 'how': 'accept', 'round': 1, 'reason': None}
        r = dh.post(f'/api/plans/{ID}/decide', body, self.adm)
        self.assertEqual(r.status, 200, f'null_reason_200: POST decide {body} answered {r!r}')
        self.assertIn(f'plan decide {ID} F2 accept --round 1', calls(), f'null_reason_command: POST decide {body} ran {calls()!r}')

    def test_a_batch_decision_validates_entries_and_runs_one_plan_decide(self):
        # Bug it catches (#3949): POST /api/plans/<id>/decide rejected multi-finding `findings` arrays, allowed
        # duplicate/malformed entries or mixing single and batch keys, or dropped per-finding decided counts.
        batch = {'repo': 'sample', 'findings': [{'finding': 'F1', 'decided': 0}, {'finding': 'F3', 'decided': 2}], 'how': 'accept', 'round': 2}
        r = dh.post(f'/api/plans/{ID}/decide', batch, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: finding F1,F3 of review round 1: accept'), f'batch_200: {r!r}')
        self.assertIn(f'plan decide {ID} F1,F3 accept --round 2 --decided 0,2', calls(), f'batch_command: {calls()!r}')
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        decline = {'repo': 'sample', 'findings': [{'finding': 'F1', 'decided': 1}, {'finding': 'F2', 'decided': 0}], 'how': 'decline', 'round': 2, 'reason': 'No need'}
        r = dh.post(f'/api/plans/{ID}/decide', decline, self.adm)
        self.assertEqual(r.status, 200, f'batch_decline_200: {r!r}')
        self.assertIn(f'plan decide {ID} F1,F2 decline - --round 2 --decided 1,0', calls(), f'batch_decline_command: {calls()!r}')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), 'No need', 'batch_decline_stdin')
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        many = {'repo': 'sample', 'findings': [{'finding': f'F{i}', 'decided': 0} for i in range(1, 201)], 'how': 'accept', 'round': 1}
        r = dh.post(f'/api/plans/{ID}/decide', many, self.adm)
        self.assertEqual(r.status, 200, f'batch_200_max: {r!r}')
        self.assertIn(f'plan decide {ID} ' + ','.join(f'F{i}' for i in range(1, 201)) + ' accept --round 1 --decided ' + ','.join(['0'] * 200), calls())
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        bad = (
            dict(batch, findings=[]),
            dict(batch, findings=[{'finding': f'F{i}', 'decided': 0} for i in range(1, 202)]),
            dict(batch, findings=[{'finding': 'F1', 'decided': 0}, {'finding': 'F1', 'decided': 1}]),
            dict(batch, findings=[{'finding': 'F0', 'decided': 0}]),
            dict(batch, findings=[{'finding': 'F1,F2', 'decided': 0}]),
            dict(batch, findings=[{'finding': 'F1'}]),
            dict(batch, findings=[{'finding': 'F1', 'decided': -1}]),
            dict(batch, findings=[{'finding': 'F1', 'decided': True}]),
            dict(batch, findings=[{'finding': 'F1', 'decided': 0, 'extra': 1}]),
            dict(batch, finding='F1'),
            dict(batch, decided=0),
            {'repo': 'sample', 'how': 'accept', 'round': 1},
            dict(batch, findings='F1'),
        )
        for body in bad:
            r = dh.post(f'/api/plans/{ID}/decide', body, self.adm)
            self.assertEqual(r.status, 400, f'bad_batch_refused: {body} answered {r!r}')
        self.assert_nothing_ran('bad_batch_runs_nothing')

    def test_a_message_of_the_most_characters_of_4_bytes_each_is_taken(self):
        # Issue 3237 (B12). Bug it catches: the body limit, 4 bytes (then 6) for each character of a message, answered
        # 413 to a message the message check takes: 20000 characters out of the BMP, which Python's default json.dumps
        # writes as a 😀 surrogate pair, 12 bytes each.
        body = json.dumps({'repo': 'sample', 'rev': 3, 'message': '\U0001F600' * 20000})
        r = dh.post(f'/api/plans/{ID}/step', body, self.adm)
        self.assertEqual(r.status, 202, f'step_of_20000_escaped_astral_characters_202: POST step answered {r!r}')

    def test_retired_lab_writes_and_frame_tracking_return_404(self):
        path = f'/api/plans/{ID}'
        pins = {'repo': 'sample', 'pins': [], 'base': []}
        self.assertEqual(dh.call('PUT', path + '/pins', pins, dh.page(), self.adm).status, 404)
        self.assertEqual(dh.post(path + '/mockup', {'repo': 'sample', 'message': 'Draw'}, self.adm).status, 404)
        self.assertEqual(dh.get('/plan/mockup-seen?frame=' + 'a' * 32, self.adm).status, 404)
        self.assert_nothing_ran('retired routes')

    def test_issues_include_open_records_beyond_the_default_30(self):
        rows = [{'number': n, 'title': 'Queue', 'labels': [{'name': 'bug'}], 'body': 'Order'} for n in range(1, 32)]
        dh.write(os.path.join(F, 'issues'), json.dumps(rows))
        gh = os.path.join(dh.BIN, 'gh')
        stub = dh.read(gh)
        self.addCleanup(dh.write, gh, stub, 0o755)
        # stub: the shared gh records calls but does not model issue list's default limit.
        dh.write(gh, stub + r'''
[[ $* =~ --limit\ ([0-9]+) ]]
jq ".[:${BASH_REMATCH[1]:-30}]" "F/issues"
'''.replace('"F/', f'"{F}/'), 0o755)
        asked = self.launch_limits()
        r = dh.get('/api/plans/issues?repo=sample', self.adm)
        self.assertEqual(r.status, 200, r.body)
        self.assertEqual(r.json(), {'issues': rows})
        self.assertEqual(asked, [15])
        self.assertEqual(dh.lines(os.path.join(F, 'gh-pwd')), [HM])
        self.assertRegex(dh.read(os.path.join(F, 'gh-calls')), r'^issue list --state open .*--json number,title,labels,body')

    def test_null_decision_does_not_hide_plans_or_strip_option_css_and_svg(self):
        options = [{'visualHtml': '<p style="color:red">Go</p>'}, {'visualHtml': '<svg><circle r="5"/></svg>'}]
        dh.write(os.path.join(F, 'live'), json.dumps([{'decisions': [None, {'options': options}]}]))
        r = dh.get('/api/plans?repo=sample', self.adm)
        self.assertEqual(r.status, 200)
        self.assertEqual(r.json()[0]['decisions'], [None, {'options': options}])

    def test_archive_and_issue_writes_require_the_confirmed_revision(self):
        body = {'repo': 'sample', 'rev': 4}
        for act in ('archive', 'unarchive', 'purge', 'update-issue'):
            url = f'/api/plans/{ID}/{act}'
            self.assertEqual(dh.post(url, {'repo': 'sample'}, self.adm).status, 400)
            self.assertEqual(dh.post(url, body, self.adm).status, 200)
            self.assertTrue(calls().endswith(f'plan {act} {ID} --rev 4'), calls())
        # The name-only byte limit used to reject a rename with a 6000-character description.
        rename = dict(body, name='Queue', description="It's $(echo safe)".ljust(6000, 'x'))
        self.assertEqual(dh.post(f'/api/plans/{ID}/rename', rename, self.adm).status, 200)
        self.assertTrue(calls().endswith(' --description ' + rename['description']), calls())

    def test_start_sends_issue_and_image_without_overwriting_message(self):
        shot = {'name': 'screen', 'data': '/9j/'}
        for bad in (dict(START, issue=True), dict(START, shots=[shot] * 9)):
            self.assertEqual(dh.post('/api/plans', bad, self.adm).status, 400)
        self.assert_nothing_ran('invalid start')
        r = dh.post('/api/plans', dict(START, issue=7, shots=[shot]), self.adm)
        self.assertEqual(r.status, 202, repr(r))
        self.assertIn('--issue 7 --shot screen ', calls())
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), START['message'])
        with open(os.path.join(F, 'start-image'), 'rb') as image:
            self.assertEqual(image.read(), base64.b64decode(shot['data']))

    def test_shots_round_trip_only_bounded_images_and_delete_the_requested_id(self):
        path = f'/api/plans/{ID}/shots'
        body = {'repo': 'sample', 'name': 'screen'}
        png = b'\x89PNG\r\n\x1a\n'
        for bad in (b'<svg/>', png.ljust(5242881, b'x')):
            r = dh.post(path, dict(body, data=base64.b64encode(bad).decode()), self.adm)
            self.assertEqual(r.status, 400)
        self.assert_nothing_ran('invalid image')
        r = dh.post(path, dict(body, data=base64.b64encode(png).decode()), self.adm)
        self.assertEqual((r.status, r.text), (200, 'fedcba987654'))
        url = path + '/' + r.text
        get = url + '?repo=sample'
        self.assertEqual(dh.get(get).status, 401)
        r = dh.get(get, self.adm)
        self.assertEqual((r.status, r.body, r.headers['Content-Type']), (200, png, 'image/png'))
        self.assertEqual(r.headers['X-Content-Type-Options'], 'nosniff')
        dh.write(os.path.join(F, 'state', 'plans', ID, 'attachments', 'fedcba987654.png'), '<svg/>')
        self.assertEqual(dh.get(get, self.adm).status, 400)
        self.assertEqual(dh.call('DELETE', url, {'repo': 'sample'}, dh.page(), self.adm).status, 200)
        self.assertEqual(dh.get(get, self.adm).status, 404)

    def test_an_admin_made_a_member_mid_request_runs_nothing(self):
        # Bug it catches: is_admin() read only before the body, so a user on a trusted device (whose cookie a role change
        # leaves valid) made a member while a Stop's body was on its way still stops the run.
        dh.cli_add('bo', PW2, admin=True)
        real = ds.Handler.json_body

        def body_then_demote(h, limit):
            got = real(h, limit)
            ds.change_store(lambda st: ds.user_action(st, 'role', 'max', 'member'))
            return got
        with mock.patch.object(ds.Handler, 'json_body', body_then_demote):
            r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': 1}, self.adm)
        self.assertEqual(r.status, 403, f'demoted_mid_request: POST /api/plans/{ID}/stop by max, made a member as its body came, answered {r!r}')
        self.assert_nothing_ran('demoted_runs_nothing')

    def test_live_mockup_only_serves_the_current_checked_page(self):
        # A stale run or a snapshot replaced between reads must never supply the preview.
        url = f'/plan/mockup-live?repo=sample&id={ID}&run=2&seq=3'
        base = os.path.join(F, 'state', 'plans', ID, 'runs', '2.preview')
        styled = '<style>p{color:red}</style><p>Hi</p>'
        page = styled + '<script>bad()</script>'
        preview = {'seq': 3, 'bytes': len(page), 'sha256': hashlib.sha256(page.encode()).hexdigest()}
        live = {'run': 2, 'kind': 'mockup', 'alive': True, 'preview': preview}
        listing = os.path.join(F, 'live')
        dh.write(listing, json.dumps([{'id': ID, 'live': live}]))
        dh.write(base + '.json', json.dumps(dict(run=2, **preview)))
        dh.write(base + '.html', page)
        dh.write(MOCKUP, page)
        self.assertEqual(dh.get(url).status, 401)
        r = dh.get(url, self.adm)
        self.assertEqual(r.status, 200, repr(r))
        self.assertEqual(r.text, styled)
        self.assertIn("style-src 'unsafe-inline'", r.headers['Content-Security-Policy'])
        self.assertIn('img-src data:', r.headers['Content-Security-Policy'])
        self.assertEqual(r.headers['X-Preview-Seq'], '3')
        saved = dh.get(mockup_get(page), self.adm)
        for key in ('Content-Security-Policy', 'X-Content-Type-Options', 'Referrer-Policy', 'Cache-Control', 'Content-Type'):
            self.assertEqual(r.headers[key], saved.headers[key], key)
        self.assertEqual(dh.get(url[:-1] + '2', self.adm).status, 409)
        other = '123456789abc'
        for suffix in ('.html', '.json'):
            dh.write(base.replace(ID, other) + suffix, page)
        self.assertEqual(dh.get(url.replace(ID, other), self.adm).status, 404)
        dh.write(base + '.html', page.replace('Hi', 'No'))
        self.assertEqual(dh.get(url, self.adm).status, 409)
        dh.write(base + '.html', page)
        for suffix in ('.html', '.json'):
            path = base + suffix
            os.rename(path, path + '.real')
            os.symlink(path + '.real', path)
            self.assertEqual(dh.get(url, self.adm).status, 404, suffix)
            os.replace(path + '.real', path)
        live['alive'] = False
        dh.write(listing, json.dumps([{'id': ID, 'live': live}]))
        self.assertEqual(dh.get(url, self.adm).status, 404)

    def test_mockup_needs_a_login_and_a_checked_id_and_name(self):
        # Bug it catches: a mockup served with no login, refused to an iframe's GET (own_page() applied to it), or an
        # id or name of another shape (../ out of the plan's mockups) or a link out of the plans folder read on the host;
        # or one asked for with no sha256 of the shape planmockups() gives (by name alone, any version of that name).
        dh.write(MOCKUP, '<p>ok</p>')
        ok = mockup_get('<p>ok</p>')
        r = dh.get(ok)
        self.assertEqual(r.status, 401, f'mockup_needs_login: GET {ok} with no login answered {r!r}')
        sha = '&sha256=' + 'a' * 64
        bad = tuple(p + sha for p in (
            '/plan/mockup?repo=sample&id=0123456789ab&name=../../plan.json', '/plan/mockup?repo=sample&id=0123456789ab&name=..',
            '/plan/mockup?repo=sample&id=0123456789ab&name=.hidden', '/plan/mockup?repo=sample&id=0123456789ab',
            '/plan/mockup?repo=sample&id=..%2F..&name=page.html', '/plan/mockup?repo=sample&id=0123456789AB&name=page.html',
            '/plan/mockup?repo=../x&id=0123456789ab&name=page.html', '/plan/mockup?repo=sample&id=0123456789ab&name=a%2Fb')) + (
            MOCKUP_GET, MOCKUP_GET + '&sha256=' + 'A' * 64, MOCKUP_GET + '&sha256=' + 'a' * 63)
        for path in bad:
            r = dh.get(path, self.adm)
            self.assertEqual(r.status, 400, f'mockup_bad_refused: GET {path} answered {r!r}')
        self.assert_nothing_ran('mockup_bad_runs_nothing')
        os.makedirs(os.path.join(F, 'outside'), exist_ok=True)
        dh.write(os.path.join(F, 'outside', 'secret.html'), '<p>secret</p>')
        os.symlink(os.path.join(F, 'outside', 'secret.html'), os.path.join(os.path.dirname(MOCKUP), 'link.html'))
        r = dh.get(mockup_get('<p>secret</p>').replace('page.html', 'link.html'), self.adm)
        self.assertEqual(r.status, 404, f'mockup_link_refused: GET of a mockup that links out of the plans folder answered {r!r}')
        r = dh.get(ok.replace('page.html', 'none.html'), self.adm)
        self.assertEqual(r.status, 404, f'mockup_missing: GET of a mockup the plan has not answered {r!r}')
        dh.cli_add('ana', PW2)
        r = dh.get(ok, dh.login(user='ana', password=PW2)[1], headers=[('Origin', 'https://evil.example.com')])
        self.assertEqual((r.status, r.text), (200, '<p>ok</p>'), f'mockup_no_own_page: GET {ok} by a member with a foreign Origin answered {r!r}')

    def test_mockup_saved_again_is_refused_under_the_old_sha256(self):
        # Bug it catches: a version saved again under the same name served to a page that asks for the old sha256, so
        # the Mockup lab shows the new text under the pins and boxes keyed by the old digest.
        dh.write(MOCKUP, '<p>old</p>')
        old = mockup_get('<p>old</p>')
        dh.write(MOCKUP, '<p>new</p>')
        r = dh.get(old, self.adm)
        self.assertEqual((r.status, r.text), (409, f'conveyor: mockup page.html of plan {ID} was saved again; read the plan again to see it'),
                         f'mockup_stale_sha_refused: GET {old} after page.html was saved again answered {r!r}')
        r = dh.get(mockup_get('<p>new</p>'), self.adm)
        self.assertEqual((r.status, r.text), (200, '<p>new</p>'), f'mockup_new_sha_served: GET by the new sha256 answered {r!r}')

    def test_mockup_goes_out_cleaned_under_the_sandbox_csp(self):
        # Bug it catches: the model-written mockup served as it is, so its script, event handler or outside URL runs or
        # loads in the Board's origin, or served with any CSP but the exact sandbox one, a sniffable type or a Referer.
        page = ('<html><body onload="steal()"><script>steal()</script><div class="c" onclick="steal()">Hi</div>'
                '<img src="https://e.example.com/t.png"><a href="javascript:steal()">j</a></body></html>')
        dh.write(MOCKUP, page)
        r = dh.get(mockup_get(page), self.adm)
        self.assertEqual(r.status, 200, f'mockup_served: GET {MOCKUP_GET} answered {r!r}')
        self.assertEqual(r.text, '<html><body><div class="c">Hi</div><img><a>j</a></body></html>', f'mockup_cleaned: GET {MOCKUP_GET} answered {r!r}')
        want = {'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; "
                "script-src 'none'; connect-src 'none'; form-action 'none'; object-src 'none'; frame-ancestors 'self'; sandbox",
                'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer', 'Content-Type': 'text/html; charset=utf-8'}
        got = {k: r.headers.get_all(k) for k in want}
        self.assertEqual(got, {k: [v] for k, v in want.items()}, f'mockup_headers: GET {MOCKUP_GET} sent {got}')

    def test_mockup_source_goes_out_whole_as_plain_text(self):
        # Bug it catches: stage 5's Mockup control map counted the lines of the cleaned page, so a control in a script
        # mockup_clean() drops was lost and each later control got the line of another; or the source went out as a
        # page a browser runs, or with an invalid source query.
        page = '<html><body>\n<script>v.innerHTML = "<button>Theme</button>"</script>\n<button>Go</button>\n</body></html>'
        dh.write(MOCKUP, page)
        url = mockup_get(page) + '&source=1'
        r = dh.get(url, self.adm)
        self.assertEqual((r.status, r.text), (200, page), f'mockup_source: GET {url} answered {r!r}')
        want = {'Content-Type': 'text/plain; charset=utf-8', 'X-Content-Type-Options': 'nosniff',
                'Content-Security-Policy': dh.get(mockup_get(page), self.adm).headers.get('Content-Security-Policy')}
        got = {k: r.headers.get_all(k) for k in want}
        self.assertEqual(got, {k: [v] for k, v in want.items()}, f'mockup_source_headers: GET {url} sent {got}')
        for bad in (mockup_get(page) + '&source=0', url + '&frame=' + 'a' * 32):
            self.assertEqual(dh.get(bad, self.adm).status, 400, f'mockup_source_refused: GET {bad}')

    def test_mockup_pick_stamps_and_emits_nonced_csp_only_when_allowed(self):
        # Bug it catches: spoofed data-cb-* attributes, pick=1 accepted on source=1/frame/live, or lost scriptless CSP.
        raw = ('<!doctype html>\n<html><body>\n'
               '<button data-cb-line="999" data-cb-n="999" data-cb-evil="x" onclick="evil()">Save</button>\n'
               '<script>steal()</script><a href="javascript:steal()">Link</a>\n</body></html>')
        self.assertEqual(ds.mockup_clean(raw), '<!DOCTYPE html>\n<html><body>\n<button>Save</button>\n<a>Link</a>\n</body></html>')
        stamped = ds.mockup_clean(raw, stamp=True)
        for bad_s in ('data-cb-evil', 'data-cb-line="999"', '<script', 'onclick', 'javascript:'):
            self.assertNotIn(bad_s, stamped)
        self.assertIn('<button data-cb-line="3" data-cb-n="3">Save</button>', stamped)
        self.assertIn('<a data-cb-line="4" data-cb-n="4">Link</a>', stamped)
        dh.write(MOCKUP, raw)
        plain_url, pick_url = mockup_get(raw), mockup_get(raw) + '&pick=1'
        plain_res = dh.get(plain_url, self.adm)
        self.assertEqual((plain_res.status, plain_res.headers.get('Content-Security-Policy')), (200, ds.PLAN_MOCKUP_CSP))
        self.assertNotIn('<script', plain_res.text)
        self.assertNotIn('data-cb-line', plain_res.text)
        r1, r2 = dh.get(pick_url, self.adm), dh.get(pick_url, self.adm)
        self.assertEqual(r1.status, 200)
        self.assertTrue(r1.text.startswith('<!DOCTYPE html><script nonce="'))
        csp1, csp2 = r1.headers.get('Content-Security-Policy'), r2.headers.get('Content-Security-Policy')
        m1, m2 = re.search(r"script-src 'nonce-([0-9a-f]{32})'", csp1), re.search(r"script-src 'nonce-([0-9a-f]{32})'", csp2)
        self.assertTrue(m1 and m2 and m1.group(1) != m2.group(1), f'bad nonces: {csp1!r} / {csp2!r}')
        self.assertEqual(csp1, "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; "
                         f"script-src 'nonce-{m1.group(1)}'; script-src-attr 'none'; connect-src 'none'; "
                         "form-action 'none'; frame-ancestors 'self'; sandbox allow-scripts")
        self.assertIn(f'<script nonce="{m1.group(1)}">', r1.text)
        self.assertIn('<button data-cb-line="3" data-cb-n="3">Save</button>', r1.text)
        for bad in (pick_url + '&source=1', pick_url + '&frame=' + 'a' * 32, plain_url + '&pick=0', plain_url + '&pick=', pick_url + '&pick=1'):
            self.assertEqual(dh.get(bad, self.adm).status, 400, bad)
        self.assertEqual(dh.get(f'/plan/mockup-live?repo=sample&id={ID}&run=2&seq=3&pick=1', self.adm).status, 400)

    def test_mockup_limit_is_the_hosts_mockup_max(self):
        # Bug it catches: the Board serving by a size limit of its own instead of conveyor/lib/mockup-max.json, or
        # silently falling back when mockup-max.json is missing, malformed, or schema-invalid.
        j = os.path.join(HM, 'conveyor', 'lib', 'mockup-max.json')
        dh.write(MOCKUP, '<p>ninebytes</p>')
        dh.write(j, '{"bytes": 8}\n')
        r = dh.get(mockup_get('<p>ninebytes</p>'), self.adm)
        self.assertEqual((r.status, r.text), (409, 'the mockup is over 8 bytes'), f'mockup_over_host_max: GET {MOCKUP_GET} answered {r!r}')
        for bad in ('{"bytes": 8.5}\n', '{"bytes": true}\n', '{"bytes": 0}\n', '{"bytes": 8, "extra": 1}\n',
                    '{bad}\n', '{"bytes": 8}{"bytes": 8}\n'):
            with self.subTest(bad=bad):
                dh.write(j, bad)
                r = dh.get(mockup_get('<p>ninebytes</p>'), self.adm)
                self.assertEqual((r.status, r.text), (409, f'{j}: expected JSON object {{"bytes": <positive integer>}}'),
                                 f'mockup_max_shape_refused: GET {MOCKUP_GET} answered {r!r}')
        os.unlink(j)
        r = dh.get(mockup_get('<p>ninebytes</p>'), self.adm)
        self.assertEqual((r.status, r.text), (409, f'{j}: expected JSON object {{"bytes": <positive integer>}}'),
                         f'mockup_max_missing_refused: GET {MOCKUP_GET} answered {r!r}')

    def test_plan_studio_actions_find_brew_jq_and_gh_over_minimal_macos_ssh_path(self):
        # Bug it catches (#3791): plan_launch_script, plan_review_script, plan_preview_script (via plan_mockup_limit),
        # and plan_issues called bare jq or gh without sourcing portable.sh && p_path, failing over macOS SSH whose
        # default PATH lacks Homebrew's bin folder.
        with tempfile.TemporaryDirectory() as d:
            sysdir, brewbin = os.path.join(d, 'sys'), os.path.join(d, 'bin')
            os.makedirs(sysdir)
            os.makedirs(brewbin)
            for tool in ('bash', 'cat', 'dirname', 'find', 'grep', 'head', 'mkdir', 'mktemp', 'printf', 'rm', 'seq', 'sleep', 'wc'):
                os.symlink(shutil.which(tool), os.path.join(sysdir, tool))
            dh.write(os.path.join(sysdir, 'uname'), '#!/bin/sh\necho Darwin\n', 0o755)
            dh.write(os.path.join(sysdir, 'gtimeout'), '#!/bin/sh\nexit 0\n', 0o755)
            sha256sum = shutil.which('sha256sum')
            dh.write(os.path.join(sysdir, 'shasum'), f'#!/bin/sh\nexec {sha256sum}\n', 0o755)
            os.symlink(shutil.which('jq'), os.path.join(brewbin, 'jq'))
            # stub: gh lives only in fake Homebrew bin (not on initial SSH PATH) and answers one open issue.
            dh.write(os.path.join(brewbin, 'gh'), '#!/bin/sh\necho \'[{"number":1,"title":"T","labels":[],"body":"B"}]\'\n', 0o755)
            ssh = os.path.join(dh.BIN, 'ssh')
            orig_ssh = dh.read(ssh)
            self.addCleanup(dh.write, ssh, orig_ssh, 0o755)
            dh.write(ssh, f'#!/usr/bin/env bash\nenv -i PATH={sysdir} {sysdir}/bash -c "${{@: -1}}"\n', 0o755)

            for path, body in (
                ('/api/plans', START),
                (f'/api/plans/{ID}/step', {'repo': 'sample', 'rev': 3, 'message': 'Step.'}),
                (f'/api/plans/{ID}/draft', {'repo': 'sample', 'rev': 3}),
                (f'/api/plans/{ID}/resume', {'repo': 'sample', 'rev': 3}),
            ):
                with self.subTest(path=path):
                    r = dh.post(path, body, self.adm)
                    self.assertEqual(r.status, 202, f'{path} failed: {r!r}')
            r = dh.post(f'/api/plans/{ID}/review', REVIEW, self.adm)
            self.assertEqual(r.status, 202, f'review failed: {r!r}')
            r = dh.get('/api/plans/issues?repo=sample', self.adm)
            self.assertEqual((r.status, r.json()), (200, {'issues': [{'number': 1, 'title': 'T', 'labels': [], 'body': 'B'}]}), f'issues failed: {r!r}')

            base = os.path.join(F, 'state', 'plans', ID, 'runs', '2.preview')
            page = '<p>Hi</p>'
            preview = {'seq': 3, 'bytes': len(page), 'sha256': hashlib.sha256(page.encode()).hexdigest()}
            dh.write(os.path.join(F, 'live'), json.dumps([{'id': ID, 'live': {'run': 2, 'kind': 'mockup', 'alive': True, 'preview': preview}}]))
            dh.write(base + '.json', json.dumps(dict(run=2, **preview)))
            dh.write(base + '.html', page)
            r = dh.get(f'/plan/mockup-live?repo=sample&id={ID}&run=2&seq=3', self.adm)
            self.assertEqual((r.status, r.text), (200, page), f'mockup-live failed: {r!r}')


if __name__ == '__main__':
    unittest.main()
