# SPDX-License-Identifier: Apache-2.0
"""The planner's routes (dashboard_server_plans.py) through dashboard_server.py's handler in this process
(dashboard_handlers.py), on the test host over the ssh stub: every route needs a login, a POST is an admin's from the
Board's own page, a cursor GET is any user's from anywhere, an id of another shape runs nothing, a log read gives the
whole lines after its cursor, and a launch answers 202 while its run goes on."""
import contextlib
import hashlib
import json
import os
import signal
import threading
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, F, calls, ds, fresh_control

ID = '0123456789ab'
PW2 = 'ana horse battery'
# stub: the host's conveyor.sh for `plan` and `state-dir`: it records each call, keeps a start's or step's message (its
# stdin), and starts a run as plango() (lib/planrun.sh) does, a child that outlives the command and holds none of its
# descriptors; plan-hang makes a launch hang, as a host that never answers. A review writes its round.json with its own
# pid, as prvfreeze() does, then lives on as its round runs; review-refuse makes it refuse, as prvfreeze() does.
PLAN_STUB = r'''#!/usr/bin/env bash
printf '%s %s\n' "CONVEYOR_MAIN=$CONVEYOR_MAIN" "$*" >> "F/conveyor-calls"
[ "$1" != state-dir ] || { echo "F/state"; exit 0; }
case $2 in
  start|step|mockup|draft|resume)
    [ "$2" = resume ] || [ "$2" = draft ] || cat > "F/plan-stdin"
    [ ! -e "F/plan-hang" ] || exec sleep 30
    if [ "$2" = start ]; then id=0123456789ab; rm -f "F/state/plans/$id/plan.json"; else id=$3; fi
    p="F/state/plans/$id"; mkdir -p "$p"
    n=$(jq -r '.run // 0' "$p/plan.json" 2>/dev/null || echo 0); echo "{\"run\":$((n + 1))}" > "$p/plan.json"
    ( exec sleep 30 ) > /dev/null 2>&1 < /dev/null &
    echo $! >> "F/runner-pid"
    [ "$2" != start ] || echo "$id" ;;
  review)
    if [ -e "F/review-done" ]; then
      r="F/state/plans/$3/reviews/1"; mkdir -p "$r"; echo '{"round":1,"state":"done","pid":null}' > "$r/round.json"
      exit 0
    fi
    [ ! -e "F/review-refuse" ] || { echo "conveyor: plan $3 has a live run: review it when the run ends; nothing started" >&2; exit 2; }
    r="F/state/plans/$3/reviews/1"; mkdir -p "$r"; echo "{\"round\":1,\"state\":\"running\",\"pid\":$$}" > "$r/round.json"
    echo $$ >> "F/runner-pid"; exec sleep 30 ;;
  decide) [ "$6" != - ] || cat > "F/plan-stdin"; echo "conveyor: plan $3: finding $4 of review round 1: $5" ;;
  rename) cat > "F/plan-stdin" ;;
  edit) cat > "F/plan-stdin"; echo 'Draft saved · rev 4' ;;
  copy) cat > "F/plan-stdin"; echo fedcba987654 ;;
  pick) echo "conveyor: plan $3: the decision $4 stored; planRev $(($7 + 1))" ;;
  pins) [ "$4" != - ] || cat > "F/plan-stdin"; echo "conveyor: plan $3: pins stored; planRev unchanged" ;;
  stop) echo "conveyor: plan $3: run 1 stopped" ;;
  preflight) [ ! -e "F/preflight-refuse" ] || { echo "conveyor: mockup line 3: <button>Start</button>" >&2; echo "conveyor: planissues: 1 line(s) of the mockup ui draw a control" >&2; exit 1; }
    echo "conveyor: plan $3 passes each check of its filing; nothing filed" ;;
  file) echo "conveyor: plan $3 is filed" ;;
  read-draft) echo '{"rev":3,"markdown":"# Plan","issues":[],"mockup":null}' ;;
  list) if [ -f "F/live" ]; then cat "F/live"; else echo '[{"id":"0123456789ab","run":1}]'; fi ;;
esac
'''
START = {'repo': 'sample', 'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'high', 'usd': 2.5, 'message': 'Plan the login page.'}
POSTS = (('/api/plans', START), (f'/api/plans/{ID}/step', {'repo': 'sample', 'message': 'And the logout.'}),
         (f'/api/plans/{ID}/mockup', {'repo': 'sample', 'message': 'Draw it.'}), (f'/api/plans/{ID}/resume', {'repo': 'sample', 'rev': 3}),
         (f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': 2}), (f'/api/plans/{ID}/preflight', {'repo': 'sample'}),
         (f'/api/plans/{ID}/file', {'repo': 'sample', 'rev': 3}))
SEAT = {'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'high'}
REVIEW = {'repo': 'sample', 'seats': [dict(SEAT, lens='security'), dict(SEAT, model='claude-sonnet-5-5', lens='ux')], 'judge': dict(SEAT, effort='max')}
DECLINE = {'repo': 'sample', 'finding': 'F2', 'how': 'decline', 'reason': 'Out of scope: the logout is its own issue.', 'round': 1}
POSTS += ((f'/api/plans/{ID}/review', REVIEW), (f'/api/plans/{ID}/decide', DECLINE))
LOG = f'/api/plans/{ID}/log?repo=sample&cursor=0'
EVENTS = os.path.join(F, 'state', 'plans', ID, 'events.jsonl')
MOCKUP = os.path.join(F, 'state', 'plans', ID, 'artifacts', 'mockup', 'page.html')
MOCKUP_GET = f'/plan/mockup?repo=sample&id={ID}&name=page.html'


def mockup_get(text):
    """The GET of page.html as the Mockup lab asks for it: by its name and the sha256 of text, its version's bytes."""
    return f'{MOCKUP_GET}&sha256={hashlib.sha256(text.encode()).hexdigest()}'


class PlanRoutes(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        dh.write(os.path.join(HM, 'conveyor', 'conveyor.sh'), PLAN_STUB.replace('"F/', f'"{F}/'), 0o755)
        fresh_control()
        dh.write(os.path.join(F, 'state', 'plans', ID, 'plan.json'), '{"run":1}')
        with open(os.path.join(dh.ROOT, 'conveyor', 'commands', 'mockup.sh'), encoding='utf-8') as f:  # the host's MOCKUP_MAX
            dh.write(os.path.join(HM, 'conveyor', 'commands', 'mockup.sh'), f.read())
        self.adm = dh.login(trust=True, label='plan-test')[1]
        self.addCleanup(self.end_runner)

    def end_runner(self):
        """Each stub run's child stopped (a start's and a step's), so the next case in this process starts with none (pool-safe)."""
        for pid in dh.lines(os.path.join(F, 'runner-pid')):
            with contextlib.suppress(OSError, ValueError):
                os.kill(int(pid), signal.SIGKILL)

    def launch_limits(self, cap=None):
        """run_script with each limit it is asked for kept in the list returned; cap: the limit it is run with instead,
        so a case of a hang does not wait the production limit out."""
        asked, real = [], ds.run_script

        def run(argv, limit, **k):
            asked.append(limit)
            return real(argv, limit if cap is None else cap, **k)
        patch = mock.patch.object(ds, 'run_script', run)
        patch.start()
        self.addCleanup(patch.stop)
        return asked

    def assert_under_handler_timeout(self, asked, what):
        self.assertTrue(asked and all(x < ds.Handler.timeout for x in asked),
                        f'{what}: run_script was asked for limits {asked}, not each under the handler timeout of {ds.Handler.timeout} s')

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

    def test_rename_bounds_the_body_and_keeps_the_name_out_of_the_command(self):
        path = f'/api/plans/{ID}/rename'
        body = {'repo': 'sample', 'rev': 3, 'name': "Queue ' $(filters)"}
        for name, status in [(' ' * 4096 + 'x', 413), ('a\u2028b', 400), ('a' * 81, 400), (None, 400)]:
            self.assertEqual(dh.post(path, dict(body, name=name), self.adm).status, status)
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
        r = dh.post(path, {'repo': 'sample', 'rev': 3, 'round': 2}, self.adm)
        self.assertEqual(r.status, 200, f'stop_round: POST stop with round 2 answered {r!r}')
        self.assertIn(f'CONVEYOR_MAIN={HM} plan stop {ID} --rev 3 --round 2', calls().splitlines(), f'round_sent: the host was asked {calls()!r}')

    def test_preflight_answers_with_the_validators_own_refusal(self):
        # Bug it catches: Stage 5's preflight (parts/plan-file.js) shown a pass for a refused batch, or a refusal with
        # no reason of the host's batch validator (`plan preflight`), as a stop's and a filing's reply was 200 alone; or
        # a refusal cut to its last line, the count, with the line that names the uncovered control dropped
        # (mockupfile(), commands/parts.sh, prints each control line before the count).
        path = f'/api/plans/{ID}/preflight'
        r = dh.post(path, {'repo': 'sample'}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID} passes each check of its filing; nothing filed'),
                         f'preflight_passes: POST {path} answered {r!r}')
        dh.write(os.path.join(F, 'preflight-refuse'), '')
        r = dh.post(path, {'repo': 'sample'}, self.adm)
        self.assertEqual((r.status, r.text), (409, 'conveyor: mockup line 3: <button>Start</button>\nconveyor: planissues: 1 line(s) of the mockup ui draw a control'),
                         f'preflight_refused: POST {path} answered {r!r}')
        self.assertIn(f'plan preflight {ID}', calls(), f'preflight_runs_plan_preflight: the host was asked {calls()!r}')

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
        r = dh.post(f'/api/plans/{ID}/step', {'repo': 'sample', 'message': 'And the logout.'}, self.adm)
        self.assertEqual((r.status, r.json()['runId']), (202, f'{ID}.2'), f'step_202: POST step answered {r!r}')
        self.assert_under_handler_timeout(asked, 'launch_limit')

    def test_the_one_seat_review_runs_plan_review(self):
        # Bug it catches: the one-seat review body ({repo, reviewer, judge}, which the server still takes beside Review
        # plan's seats) refused, or run as a command of its own apart from Review plan's; or a reviewer with a lens or a
        # bad model put into the command.
        rv = {'repo': 'sample', 'reviewer': dict(SEAT, cli='codex', model='gpt-6.2-sol', effort='low'), 'judge': SEAT}
        for body in (dict(rv, reviewer=dict(rv['reviewer'], lens='ux')), dict(rv, reviewer=dict(rv['reviewer'], model='a,b')),
                     {k: v for k, v in rv.items() if k != 'judge'}, dict(rv, seats=[dict(SEAT, lens='ux')])):
            r = dh.post(f'/api/plans/{ID}/review', body, self.adm)
            self.assertEqual(r.status, 400, f'bad_review_refused: POST review {body} answered {r!r}')
        self.assert_nothing_ran('bad_reviews_run_nothing')
        r = dh.post(f'/api/plans/{ID}/review', rv, self.adm)
        self.assertEqual((r.status, r.text), (202, f'conveyor: plan {ID}: review round 1 started'), f'review_202: POST review {rv} answered {r!r}')
        self.assertIn(f'plan review {ID} --seat codex,gpt-6.2-sol,low,general --judge claude,claude-opus-5-5,high', calls(), 'review_command')

    def test_a_step_with_a_seat_runs_plan_step_on_it(self):
        # Follow-up of 3237 (F2). Bug it catches: a step's seat (the Board's /model on an open plan) refused, or left
        # out of the host's command, so the turn ran on the plan's first seat; or a seat of another shape put into it.
        step = {'repo': 'sample', 'message': 'Why B?'}
        for seat in (dict(SEAT, model='a b'), {'cli': 'codex', 'model': 'gpt-6.2-sol'}, dict(SEAT, lens='ux'), 'codex'):
            r = dh.post(f'/api/plans/{ID}/step', dict(step, seat=seat), self.adm)
            self.assertEqual(r.status, 400, f'bad_seat_refused: POST step with seat {seat!r} answered {r!r}')
        self.assert_nothing_ran('bad_seats_run_nothing')
        r = dh.post(f'/api/plans/{ID}/step', dict(step, seat={'cli': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'low'}), self.adm)
        self.assertEqual((r.status, r.json()['runId']), (202, f'{ID}.2'), f'step_seat_202: POST step with a seat answered {r!r}')
        self.assertIn(f'plan step {ID} --cli codex --model gpt-6.2-sol --effort low -', calls(), 'step_seat_command')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), 'Why B?', 'step_seat_message_on_stdin')

    def test_a_mockup_and_a_stop_of_one_run_reach_their_commands(self):
        # Bug it catches: the mockup sent as a plain planner turn, which saves no mockup; a Stop that names no run, so
        # it stops a run started since; or a run of another shape put into the host's command.
        for run in ('2', True, 0, 2.0):
            r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': run}, self.adm)
            self.assertEqual(r.status, 400, f'bad_run_refused: POST stop with run {run!r} answered {r!r}')
        self.assert_nothing_ran('bad_bodies_run_nothing')
        r = dh.post(f'/api/plans/{ID}/mockup', {'repo': 'sample', 'message': 'Draw it.'}, self.adm)
        self.assertEqual((r.status, r.json()['runId']), (202, f'{ID}.2'), f'mockup_202: POST mockup answered {r!r}')
        self.assertEqual(dh.read(os.path.join(F, 'plan-stdin')), 'Draw it.', 'mockup_message_on_stdin')
        self.assertIn(f'plan mockup {ID} -', calls(), 'mockup_command')
        r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample', 'rev': 3, 'run': 2}, self.adm)
        self.assertEqual(r.status, 200, f'stop_run_200: POST stop with run 2 answered {r!r}')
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
        self.assertIn(f'plan review {ID} --seat claude,claude-opus-5-5,high,security --seat claude,claude-sonnet-5-5,high,ux '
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
        pick = {'repo': 'sample', 'decision': 'd1', 'option': 'B', 'rev': 3}
        r = dh.post(f'/api/plans/{ID}/pick', pick, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: the decision d1 stored; planRev 4'), f'pick_200: POST pick {pick} answered {r!r}')
        self.assertIn(f'plan pick {ID} d1 B --rev 3', calls(), f'pick_command: POST pick {pick} ran {calls()!r}')
        # Clear pick used to reject the engine's none option.
        r = dh.post(f'/api/plans/{ID}/pick', dict(pick, option='none'), self.adm)
        self.assertEqual(r.status, 200)
        self.assertIn(f'plan pick {ID} d1 none --rev 3', calls())
        dh.write(os.path.join(F, 'conveyor-calls'), '')
        for body in (dict(pick, option=''), dict(pick, option='E'), dict(pick, decision='-x'), dict(pick, decision='a b'),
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
        for body in (dict(draft, rev='3'), dict(draft, rev=1.5), {'repo': 'sample'}, dict(draft, message='Draft it.')):
            r = dh.post(f'/api/plans/{ID}/draft', body, self.adm)
            self.assertEqual(r.status, 400, f'bad_draft_refused: POST draft {body} answered {r!r}')
        self.assert_nothing_ran('bad_draft_runs_nothing')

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

    def test_a_message_of_the_most_characters_of_4_bytes_each_is_taken(self):
        # Issue 3237 (B12). Bug it catches: the body limit, 4 bytes (then 6) for each character of a message, answered
        # 413 to a message the message check takes: 20000 characters out of the BMP, which Python's default json.dumps
        # writes as a 😀 surrogate pair, 12 bytes each.
        body = json.dumps({'repo': 'sample', 'message': '\U0001F600' * 20000})
        r = dh.post(f'/api/plans/{ID}/step', body, self.adm)
        self.assertEqual(r.status, 202, f'step_of_20000_escaped_astral_characters_202: POST step answered {r!r}')

    def test_a_pins_put_runs_plan_pins_with_the_checks_of_a_post(self):
        # Bug it catches: the Mockup lab's pins kept nowhere (no PUT route), or kept from a member, another site's page
        # or a body of another shape; or kept with no base (the list the lab last read), so a tab that had not read
        # another tab's pin erased it.
        pins = {'repo': 'sample', 'pins': [{'id': 'pin-1', 'note': 'Bigger Save, «green»'}], 'base': [{'id': 'pin-2'}]}
        put = f'/api/plans/{ID}/pins'
        dh.cli_add('ana', PW2)
        ana = dh.login(user='ana', password=PW2)[1]
        refused = ((dh.page(), ana, pins, 403), (dh.page(origin='https://evil.example.com'), self.adm, pins, 403),
                   (dh.page(), self.adm, dict(pins, pins=[1]), 400), (dh.page(), self.adm, dict(pins, pins={}), 400),
                   (dh.page(), self.adm, dict(pins, rev=1), 400), (dh.page(), self.adm, dict(pins, repo='../x'), 400),
                   (dh.page(), self.adm, {'repo': 'sample', 'pins': []}, 400), (dh.page(), self.adm, dict(pins, base=[1]), 400))
        for head, jar, body, status in refused:
            r = dh.call('PUT', put, body, head, jar)
            self.assertEqual(r.status, status, f'pins_refused: PUT {put} {body} with {head} answered {r!r}')
            # A refusal can come before the body is read: the rest of it must not be read as the next request.
            self.assertEqual(r.headers.get('Connection'), 'close', f'pins_refused_closes: PUT {put} {body} with {head} answered {r!r}')
        r = dh.post(put, pins, self.adm)
        self.assertEqual(r.status, 404, f'pins_post_no_route: POST {put} answered {r!r}')
        self.assert_nothing_ran('pins_refused_runs_nothing')
        r = dh.call('PUT', put, pins, dh.page(), self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: pins stored; planRev unchanged'), f'pins_put: PUT {put} {pins} answered {r!r}')
        self.assertEqual(calls().split(' ', 1)[1], f'plan pins {ID} -', f'pins_put_command: PUT {put} asked the host {calls()!r}')
        self.assertEqual(json.loads(dh.read(os.path.join(F, 'plan-stdin'))), {'pins': pins['pins'], 'base': pins['base']},
                         f'pins_on_stdin: PUT {put} gave the host another body')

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
        # A sandboxed navigation needs proof of the exact frame served under the mockup's own policy.
        token = '1' * 32
        seen = '/plan/mockup-seen?frame=' + token
        r = dh.get(url + '&frame=' + token, self.adm)
        self.assertEqual(r.status, 200, repr(r))
        self.assertEqual(r.text, styled)
        self.assertIn("style-src 'unsafe-inline'", r.headers['Content-Security-Policy'])
        self.assertIn('img-src data:', r.headers['Content-Security-Policy'])
        self.assertEqual(dh.get(seen + '&preview=1', self.adm).headers['X-Preview-Seq'], '3')
        self.assertEqual(dh.get(seen, self.adm).status, 404)
        self.assertEqual(r.headers['X-Preview-Seq'], '3')
        saved = dh.get(mockup_get(page), self.adm)
        for key in ('Content-Security-Policy', 'X-Content-Type-Options', 'Referrer-Policy', 'Cache-Control', 'Content-Type'):
            self.assertEqual(r.headers[key], saved.headers[key], key)
        self.assertEqual(dh.get(url[:-1] + '2&frame=' + '2' * 32, self.adm).status, 409)
        self.assertEqual(dh.get('/plan/mockup-seen?frame=' + '2' * 32 + '&preview=1', self.adm).status, 404)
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

    def test_mockup_frame_token_is_noted_only_when_served(self):
        # Bug it catches: Save of a pin put on a frame that got the 409 of a version saved again, kept once the version
        # was restored to its sha256, as only reads apart from the frame were asked; plan/mockup-seen must answer by the
        # frame's own GET: 200 only when that user's frame of the token was served, 404 for a 409 or another user's.
        dh.write(MOCKUP, '<p>old</p>')
        old = mockup_get('<p>old</p>')
        dh.write(MOCKUP, '<p>new</p>')
        refused, served = old + '&frame=' + 'a' * 32, mockup_get('<p>new</p>') + '&frame=' + 'b' * 32
        self.assertEqual(dh.get(refused, self.adm).status, 409, f'frame_409: GET {refused} after page.html was saved again')
        self.assertEqual(dh.get(served, self.adm).status, 200, f'frame_200: GET {served}')
        dh.write(MOCKUP, '<p>old</p>')  # restored: a read of old now passes, but the frame of token a got the 409
        r = dh.get('/plan/mockup-seen?frame=' + 'a' * 32, self.adm)
        self.assertEqual(r.status, 404, f'seen_409_frame: GET plan/mockup-seen of the refused frame answered {r!r}')
        r = dh.get('/plan/mockup-seen?frame=' + 'b' * 32, self.adm)
        self.assertEqual((r.status, r.json()), (200, {'served': True}), f'seen_served_frame: GET plan/mockup-seen of the served frame answered {r!r}')
        dh.cli_add('ana', PW2)
        r = dh.get('/plan/mockup-seen?frame=' + 'b' * 32, dh.login(user='ana', password=PW2)[1])
        self.assertEqual(r.status, 404, f'seen_other_user: GET plan/mockup-seen of another user\'s frame answered {r!r}')
        for bad in (old + '&frame=' + 'A' * 32, old + '&frame=x', '/plan/mockup-seen?frame=x', '/plan/mockup-seen'):
            r = dh.get(bad, self.adm)
            self.assertEqual(r.status, 400, f'frame_bad_shape: GET {bad} answered {r!r}')

    def test_mockup_seen_waits_for_a_frame_still_served(self):
        # Bug it catches: GET plan/mockup-seen answered 404 for a frame whose page was written but whose token was not
        # yet noted (the frame's load, or a Save on a frame that still loads, asked first), so the Board marked a good
        # frame bad and drew it new, back at the top. The frame's GET is held just before it notes its token, and
        # plan/mockup-seen is asked then from another thread, as a second request of the server. The frame's GET goes on
        # only once plan/mockup-seen is blocked on the frame's event (the server's real wait) or has answered: with no
        # wait it answers while the token is still not noted, so the case fails every run, not by the threads' order.
        dh.write(MOCKUP, '<p>slow</p>')
        token = 'd' * 32
        at_note, go, asked, out = threading.Event(), threading.Event(), threading.Event(), {}
        real_note, real_threading = ds.plan_frame_note, ds.threading

        def held_note(user, t):
            at_note.set()
            go.wait(10)
            real_note(user, t)

        class SpyEvent(threading.Event):
            def wait(self, timeout=None):
                if threading.current_thread() is asker:
                    if timeout is not None:
                        return False  # A slow transfer outlasts the read deadline while its token is still pending.
                    asked.set()  # plan/mockup-seen is blocked on the frame's event: the frame's GET may go on
                return super().wait(timeout)

        class SpyThreading:  # the server's threading, with each Event it makes a SpyEvent
            Event = SpyEvent

            def __getattr__(self, name):
                return getattr(real_threading, name)

        def seen():
            out['seen'] = dh.get('/plan/mockup-seen?frame=' + token, self.adm)
            asked.set()  # it answered with no wait

        url = mockup_get('<p>slow</p>') + '&frame=' + token
        asker = threading.Thread(target=seen)
        with mock.patch.object(ds, 'plan_frame_note', held_note), mock.patch.object(ds, 'threading', SpyThreading()):
            frame = threading.Thread(target=lambda: out.__setitem__('frame', dh.get(url, self.adm)))
            frame.start()
            self.assertTrue(at_note.wait(10), f'frame_held: GET {url} never came to note its token')
            asker.start()
            asked.wait(10)
            go.set()
            frame.join(10)
            asker.join(10)
        self.assertEqual(out['frame'].status, 200, f'frame_served: GET {url} answered {out["frame"]!r}')
        r = out.get('seen')
        self.assertEqual(r and (r.status, r.text), (200, '{"served": true}'),
                         f'seen_while_noting: GET plan/mockup-seen?frame={token} while the frame\'s GET noted its token answered {r!r}')

    def test_mockup_frame_token_outlives_a_restart(self):
        # Bug it catches: the frames served were noted in the server's memory alone, so after `dashboard.sh --restart`
        # Save of a pin put on a frame served before it got 404, and a good pin was refused.
        dh.write(MOCKUP, '<p>kept</p>')
        served = mockup_get('<p>kept</p>') + '&frame=' + 'c' * 32
        self.assertEqual(dh.get(served, self.adm).status, 200, f'frame_served: GET {served}')
        with ds.PLAN_FRAMES_LOCK:
            ds.PLAN_FRAMES.clear()  # a restart: a new server starts with no frame in memory
        r = dh.get('/plan/mockup-seen?frame=' + 'c' * 32, self.adm)
        self.assertEqual((r.status, r.text), (200, '{"served": true}'), f'seen_after_restart: GET plan/mockup-seen of a frame served before the restart answered {r!r}')
        dh.cli_add('ana', PW2)
        r = dh.get('/plan/mockup-seen?frame=' + 'c' * 32, dh.login(user='ana', password=PW2)[1])
        self.assertEqual(r.status, 404, f'seen_other_user_after_restart: GET plan/mockup-seen of another user\'s frame answered {r!r}')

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
        # page a browser runs, or with a frame token, which only the lab's frame may note.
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

    def test_mockup_clean_keeps_only_what_its_allowlist_names(self):
        # Bug it catches: a script, an event handler or an outside URL that gets past the rewrite in a shape a plain
        # pattern misses: a self-closing or SVG script, a CSS escape that spells url(, image-set() of a string, @import,
        # @font-face, or an unclosed ( that hides a url( from the check.
        hostile = ('<!doctype html><style>@import "https://e.example.com/a.css";.a{color:red;background:url(https://e.example.com/x.png)}'
                   '.b{background:u\\72l(https://e.example.com/y)}.c{background-image:image-set("https://e.example.com/z.png" 1x)}'
                   '@font-face{src:url(https://e.example.com/f.woff)}.d{color:calc(1px;background:url(https://e.example.com/q)}'
                   '.e{background:url("data:image/png;base64,AAAA")}@media (min-width: 600px){.f{margin:calc(1px + 2px)}}</style>'
                   '<svg><script>x()</script><a href="https://e.example.com">s</a></svg><script/>'
                   '<p style="color:blue;background:url(https://e.example.com/s)" data-k="1" onmouseover="x()">Hi &lt;b&gt;</p>'
                   '<a href="#top">t</a><a href="https://e.example.com">e</a><img src="data:image/png;base64,AAAA" alt="ok">'
                   '<iframe src="https://e.example.com"></iframe><form action="https://e.example.com"><button formaction="https://e.example.com">b</button></form>'
                   '<!-- note --><div>open')
        want = ('<!DOCTYPE html><style>.a{color:red}\n.b{}\n.c{}\n.d{}\n.e{background:url("data:image/png;base64,AAAA")}\n'
                '@media (min-width: 600px){.f{margin:calc(1px + 2px)}}</style>'
                '<p style="color:blue" data-k="1">Hi &lt;b&gt;</p><a href="#top">t</a><a>e</a>'
                '<img src="data:image/png;base64,AAAA" alt="ok"><button>b</button><div>open</div>')
        got = ds.mockup_clean(hostile)
        self.assertEqual(got, want, f'mockup_clean: of {hostile!r} gave {got!r}')

    def test_mockup_clean_edges(self):
        cases = (
            # Bug it catches: a comment dropped from a url/**/( and the two halves written out again as url(.
            ('comment_split_url', '<style>.g{color:red;background:url/**/("https://e.example.com/u")}</style>',
             '<style>.g{color:red}</style>'),
            # Bug it catches: a comment written out as a space, so .card/**/.active becomes the descendant selector
            # .card .active and no longer styles the element with both classes.
            ('comment_joins_selector', '<style>.card/* x */.active{color:red}</style><p class="card active">Notes</p>',
             '<style>.card/**/.active{color:red}</style><p class="card active">Notes</p>'),
            # Bug it catches: a leading comment hides the name from the start-anchored checks, so /**/@page gets past
            # the at-rule allowlist and /**/padding:1rem is dropped.
            ('comment_before_name', '<style>/* Print */@page{margin:1cm}.card{color:red;/* Layout */padding:1rem}</style>',
             '<style>.card{color:red;padding:1rem}</style>'),
            # Bug it catches: each < of the CSS escaped, so a range query no longer applies; a string's < stays escaped.
            ('media_range', '<style>@media (width < 600px){.h{content:"a<b"}}</style>',
             '<style>@media (width < 600px){.h{content:"a\\3c b"}}</style>'),
            # Bug it catches: an <embed> (no end tag) dropped with all the page after it.
            ('embed_void', '<embed src="preview.pdf"><p>Notes</p>', '<p>Notes</p>'))
        for name, page, want in cases:
            with self.subTest(name):
                got = ds.mockup_clean(page)
                self.assertEqual(got, want, f'mockup_clean_{name}: of {page!r} gave {got!r}')

    def test_mockup_limit_is_the_hosts_mockup_max(self):
        # Bug it catches: the Board serving by a size limit of its own, not the MOCKUP_MAX line the host stores by, or
        # serving by a line of a shape it does not read.
        sh = os.path.join(HM, 'conveyor', 'commands', 'mockup.sh')
        dh.write(MOCKUP, '<p>ninebytes</p>')
        dh.write(sh, 'MOCKUP_MAX=$((2 * 4))\n')
        r = dh.get(mockup_get('<p>ninebytes</p>'), self.adm)
        self.assertEqual((r.status, r.text), (409, 'the mockup is over 8 bytes'), f'mockup_over_host_max: GET {MOCKUP_GET} answered {r!r}')
        dh.write(sh, 'MOCKUP_MAX=$(( 8 ))\n')
        r = dh.get(mockup_get('<p>ninebytes</p>'), self.adm)
        self.assertEqual((r.status, r.text), (409, f'{sh}: one MOCKUP_MAX line of a known shape expected, not: 1:MOCKUP_MAX=$(( 8 ))'),
                         f'mockup_max_shape_refused: GET {MOCKUP_GET} answered {r!r}')


if __name__ == '__main__':
    unittest.main()
