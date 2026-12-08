# SPDX-License-Identifier: Apache-2.0
"""The planner's routes (dashboard_server_plans.py) through dashboard_server.py's handler in this process
(dashboard_handlers.py), on the test host over the ssh stub: every route needs a login, a POST is an admin's from the
Board's own page, a cursor GET is any user's from anywhere, an id of another shape runs nothing, a log read gives the
whole lines after its cursor, and a launch answers 202 while its run goes on."""
import contextlib
import json
import os
import signal
import unittest
from unittest import mock

import dashboard_handlers as dh
from dashboard_handlers import HM, F, calls, ds, fresh_control

ID = '0123456789ab'
PW2 = 'ana horse battery'
# stub: the host's conveyor.sh for `plan` and `state-dir`: it records each call, keeps a start's or step's message (its
# stdin), and starts a run as plango() (lib/planrun.sh) does, a child that outlives the command and holds none of its
# descriptors; plan-hang makes a launch hang, as a host that never answers.
PLAN_STUB = r'''#!/usr/bin/env bash
printf '%s %s\n' "CONVEYOR_MAIN=$CONVEYOR_MAIN" "$*" >> "F/conveyor-calls"
[ "$1" != state-dir ] || { echo "F/state"; exit 0; }
case $2 in
  start|step|resume)
    [ "$2" = resume ] || cat > "F/plan-stdin"
    [ ! -e "F/plan-hang" ] || exec sleep 30
    if [ "$2" = start ]; then id=0123456789ab; rm -f "F/state/plans/$id/plan.json"; else id=$3; fi
    p="F/state/plans/$id"; mkdir -p "$p"
    n=$(jq -r '.run // 0' "$p/plan.json" 2>/dev/null || echo 0); echo "{\"run\":$((n + 1))}" > "$p/plan.json"
    ( exec sleep 30 ) > /dev/null 2>&1 < /dev/null &
    echo $! >> "F/runner-pid"
    [ "$2" != start ] || echo "$id" ;;
  stop) echo "conveyor: plan $3: run 1 stopped" ;;
  file) echo "conveyor: plan $3 is filed" ;;
  list) echo '[{"id":"0123456789ab","run":1}]' ;;
esac
'''
START = {'repo': 'sample', 'cli': 'claude', 'model': 'claude-opus-5-5', 'effort': 'high', 'usd': 2.5, 'message': 'Plan the login page.'}
POSTS = (('/api/plans', START), (f'/api/plans/{ID}/step', {'repo': 'sample', 'message': 'And the logout.'}),
         (f'/api/plans/{ID}/resume', {'repo': 'sample'}), (f'/api/plans/{ID}/stop', {'repo': 'sample'}),
         (f'/api/plans/{ID}/file', {'repo': 'sample'}))
LOG = f'/api/plans/{ID}/log?repo=sample&cursor=0'
EVENTS = os.path.join(F, 'state', 'plans', ID, 'events.jsonl')


class PlanRoutes(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        dh.control_setup()
        dh.write(os.path.join(HM, 'conveyor', 'conveyor.sh'), PLAN_STUB.replace('"F/', f'"{F}/'), 0o755)
        fresh_control()
        dh.write(os.path.join(F, 'state', 'plans', ID, 'plan.json'), '{"run":1}')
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
        r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample'}, self.adm)
        self.assertEqual((r.status, r.text), (200, f'conveyor: plan {ID}: run 1 stopped'), f'admin_stops: POST stop by an admin answered {r!r}')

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

    def test_a_launch_that_hangs_is_cut_at_its_limit(self):
        # Bug it catches: a launch with no bound, or with one of the handler's timeout or more, which holds the request
        # past that timeout when the host hangs.
        dh.write(os.path.join(F, 'plan-hang'), '')
        asked = self.launch_limits(cap=1)  # the production limit is checked, then cut to 1 s: else this case waits it out
        r = dh.post('/api/plans', START, self.adm)
        self.assertEqual(r.status, 504, f'hang_504: POST /api/plans on a host that hangs answered {r!r}')
        self.assert_under_handler_timeout(asked, 'hang_limit')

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
            r = dh.post(f'/api/plans/{ID}/stop', {'repo': 'sample'}, self.adm)
        self.assertEqual(r.status, 403, f'demoted_mid_request: POST /api/plans/{ID}/stop by max, made a member as its body came, answered {r!r}')
        self.assert_nothing_ran('demoted_runs_nothing')


if __name__ == '__main__':
    unittest.main()
