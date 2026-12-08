# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after the pages part, not a module of its own: the
# planner's routes, `conveyor.sh plan` (commands/plan.sh) of one record of conveyor/host.json, run on the Conveyor host
# over ssh, or here on one machine. Handler (dashboard_server_handler.py) takes them from Plans. Every route needs a
# login (401 with none). A POST is taken from the Board's own page only (own_page(), 403), and only from an admin (403
# for a member): each starts a model's run, stops one or files cards. A GET (the list, a run's log by its cursor) is any
# logged-in user's, and needs no own_page(): a browser sends it with no JSON type.
#   GET  /api/plans?repo=<repo>                          the plans, newest first (`plan list`)
#   GET  /api/plans/<id>/log?repo=<repo>&cursor=<n>      the plan's events after its first n lines (events.jsonl)
#   POST /api/plans {repo, cli, model, effort, message[, usd]}   `plan start`, the message on stdin
#   POST /api/plans/<id>/step {repo, message}            `plan step`, the message on stdin
#   POST /api/plans/<id>/resume {repo}                   `plan resume`
#   POST /api/plans/<id>/stop {repo}                     `plan stop`
#   POST /api/plans/<id>/file {repo}                     `plan file`
# A start, step or resume starts the run in the background on the host and returns: the reply is 202 {plan, run,
# runId} once the host has the run, within PLAN_LAUNCH_LIMIT, before the handler's own timeout. The page then reads
# the run's output by its log route, from the cursor each reply gives.
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import re  # already in the namespace run_part() gives, as json above
import shlex  # already in the namespace run_part() gives, as json above
import subprocess  # already in the namespace run_part() gives, as json above
import sys  # already in the namespace run_part() gives, as json above
import urllib.parse  # already in the namespace run_part() gives, as json above

PLAN_ID = re.compile(r'[0-9a-f]{12}')  # a plan's id, as planok() (lib/planrun.sh) takes it
PLAN_CURSOR = re.compile(r'0|[1-9][0-9]{0,8}')  # the count of events.jsonl lines the page has read
PLAN_USD = re.compile(r'[0-9]{1,6}(\.[0-9]{1,6})?')  # a plan's cap in dollars, as planstart() takes --usd
PLAN_LOG = re.compile(r'/api/plans/([^/]*)/log')
PLAN_ACT = re.compile(r'/api/plans/([^/]*)/(step|resume|stop|file)')
PLAN_LAUNCH_LIMIT = 20  # seconds a start, step or resume may take on the host: under the handler's timeout of 30
PLAN_READ_LIMIT = 20  # seconds a list or a log read may take
PLAN_STOP_LIMIT = 60  # a stop ends the run's CLI and drops its worktree
PLAN_FILE_LIMIT = 300  # a filing makes each issue of the plan on GitHub
PLAN_LOG_LINES = 200  # the most events one log read gives; the page reads on from the cursor it is given
PLAN_MESSAGE_MAX = 20000  # the most characters of one message to the planner
PLAN_BODY = 4 * PLAN_MESSAGE_MAX  # a message's characters may be up to 3 bytes each, with the rest of the body
PLAN_KEYS = {'start': ({'repo', 'cli', 'model', 'effort', 'message'}, {'usd'}), 'step': ({'repo', 'message'}, set()),
             'resume': ({'repo'}, set()), 'stop': ({'repo'}, set()), 'file': ({'repo'}, set())}
PLAN_LIMITS = {'start': PLAN_LAUNCH_LIMIT, 'step': PLAN_LAUNCH_LIMIT, 'resume': PLAN_LAUNCH_LIMIT,
               'stop': PLAN_STOP_LIMIT, 'file': PLAN_FILE_LIMIT}


def plan_message_ok(x):
    return isinstance(x, str) and 1 <= len(x) <= PLAN_MESSAGE_MAX and not x.isspace() and '\x00' not in x


def plan_body_ok(act, body):
    """Whether body is the JSON object act takes (PLAN_KEYS): each key it needs, no other, each value of its shape."""
    need, may = PLAN_KEYS[act]
    g = globals()  # REPO, SEAT_CLIS, MODEL and EFFORTS: the base part's, run in this namespace
    if not (need <= set(body) <= need | may) or not isinstance(body['repo'], str) or not g['REPO'].fullmatch(body['repo']):
        return False
    if 'message' in need and not plan_message_ok(body['message']):
        return False
    if act != 'start':
        return True
    usd, cli, model, effort = body.get('usd', 1), body['cli'], body['model'], body['effort']
    return (all(isinstance(x, str) for x in (cli, model, effort)) and cli in g['SEAT_CLIS'] and g['MODEL'].fullmatch(model) is not None
            and effort in g['EFFORTS'] and type(usd) in (int, float) and usd > 0 and PLAN_USD.fullmatch(str(usd)) is not None)


def plan_script(act, conv, plan, body):
    """The host's command for a checked act of the plan (None for a start). conv is the record's conveyor.sh. A start,
    step or resume then prints the plan's id and the number of the run it started, from the plan's record in the state
    folder (`conveyor.sh state-dir`, lib/planrun.sh's PLANS)."""
    q = shlex.quote
    if act in ('stop', 'file'):
        return f'{conv} plan {act} {q(plan)}'
    if act == 'start':
        usd = f' --usd {q(str(body["usd"]))}' if 'usd' in body else ''
        head = f'id=$({conv} plan start --cli {q(body["cli"])} --model {q(body["model"])} --effort {q(body["effort"])}{usd} -) || exit'
    else:
        head = f'{conv} plan {act} {q(plan)}{" -" if act == "step" else ""} || exit; id={q(plan)}'
    return (head + f'; [[ $id =~ ^[0-9a-f]{{12}}$ ]] || {{ echo "the host gave no plan id" >&2; exit 1; }}; '
            f'd=$({conv} state-dir) && printf "%s\\n" "$id" && jq -r .run "$d/plans/$id/plan.json"')


def plan_log_script(conv, plan, cursor):
    """The host's command for a log read: the lines of the plan's events.jsonl after its first cursor lines, at most
    PLAN_LOG_LINES; none while it has no events. Exit 4 when the record has no such plan."""
    p = shlex.quote(plan)
    return (f'd=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; '
            f'p="$d/plans/"{p}; [ -f "$p/plan.json" ] || {{ echo "conveyor: no plan "{p}" on this host" >&2; exit 4; }}; '
            f'[ ! -f "$p/events.jsonl" ] || tail -n +{int(cursor) + 1} "$p/events.jsonl" | head -n {PLAN_LOG_LINES}')


def plan_events(out, cursor):
    """The reply of a log read: each whole line of out as its event (a line that is not JSON is left out, and counted),
    the cursor after the last whole line, and whether more may follow. A last line with no newline is being written:
    it is left for the next read."""
    whole = out.split('\n')[:-1]
    events = []
    for line in whole:
        try:
            events.append(json.loads(line))
        except ValueError:
            continue
    return {'events': events, 'cursor': cursor + len(whole), 'more': len(whole) >= PLAN_LOG_LINES}


class Plans:
    """Handler's methods for the planner's routes. Handler puts Plans after Pages and before
    SimpleHTTPRequestHandler: Handler's do_GET and do_POST hand a path they do not serve here."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/plans' or path.startswith('/api/plans/'):
            return self.plans_get(path)
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/plans' or path.startswith('/api/plans/'):
            return self.plans_post(path)
        return self.send_error(403)

    def plan_record(self, repo):
        """(host, ssh target, the record's conveyor.sh command) for repo, or None when the reply has been sent."""
        try:
            host, target, main, records = globals()['conveyor_host']()  # the control part's
        except ValueError as e:
            return self.reply(503, str(e))
        if repo not in records:
            return self.reply(409, f'conveyor/host.json has no record {repo}; nothing changed')
        q = shlex.quote
        return host, target, f'CONVEYOR_MAIN={q(records[repo])} bash {q(main + "/conveyor/conveyor.sh")}'

    def plan_host(self, host, target, script, limit, stdin=None):
        """The host's run of script (host_argv(), run_script(), bounded by limit): the run, or None when the reply has
        been sent (504 when it did not end in time, 502 when ssh did not reach the host, 404 for no such plan, 409 with
        the host's reason for any other refusal)."""
        g = globals()  # host_argv and run_script: the pages and control parts'
        argv = g['host_argv'](target, script)
        try:
            run = g['run_script'](argv, limit, **({} if stdin is None else {'stdin': stdin}))
        except subprocess.TimeoutExpired:
            return self.reply(504, f'{host} did not answer in {limit} s; the plan may or may not have changed')
        except OSError as e:
            return self.reply(500, f'could not start {argv[0]}: {e}')
        if run.returncode == 255 and target is not None:
            return self.reply(502, f'{host} did not answer')
        if run.returncode != 0:
            why = (run.stderr.strip().splitlines() or [f'{host} refused it (exit {run.returncode})'])[-1]
            return self.reply(404 if run.returncode == 4 else 409, why)
        return run

    def plans_get(self, path):
        """GET /api/plans (the list) and GET /api/plans/<id>/log (a run's events from the cursor): any logged-in user's."""
        if not self.authed():
            return self.reply(401, 'log in to see the plans')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, cursor = (query.get('repo') or [''])[0], (query.get('cursor') or [''])[0]
        log = PLAN_LOG.fullmatch(path)
        if path != '/api/plans' and not log:
            return self.send_error(404)
        if not globals()['REPO'].fullmatch(repo) or log and not (PLAN_ID.fullmatch(log.group(1)) and PLAN_CURSOR.fullmatch(cursor)):
            return self.reply(400, 'no repo, plan id or cursor of the shape the Board names')
        rec = self.plan_record(repo)
        if rec is None:
            return None
        script = plan_log_script(rec[2], log.group(1), cursor) if log else f'{rec[2]} plan list'
        run = self.plan_host(rec[0], rec[1], script, PLAN_READ_LIMIT)
        if run is None:
            return None
        if log:
            return self.json_reply(200, plan_events(run.stdout, int(cursor)), {'Cache-Control': 'no-store'})
        try:
            plans = json.loads(run.stdout)
        except ValueError:
            return self.reply(502, 'the host gave no list of plans')
        return self.json_reply(200, plans, {'Cache-Control': 'no-store'})

    def plans_post(self, path):
        """POST /api/plans (a start) and /api/plans/<id>/<step|resume|stop|file>: an admin's, from the Board's page."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to plan')
        if not globals()['is_admin'](user):  # the auth part's
            return self.reply(403, 'only an admin starts, stops or files a plan')
        m = None if path == '/api/plans' else PLAN_ACT.fullmatch(path)
        if path != '/api/plans' and not m:
            return self.send_error(404)
        act, plan = (m.group(2), m.group(1)) if m else ('start', None)
        if plan is not None and not PLAN_ID.fullmatch(plan):
            return self.reply(400, 'no plan id of the shape the Board names')
        body = self.json_body(PLAN_BODY)
        if body is None:
            return None
        if not plan_body_ok(act, body):
            return self.send_error(400)
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, 'log in to plan')
        if not globals()['is_admin'](user):  # made a member while the body was on its way: a trusted device still lets them in
            return self.reply(403, 'only an admin starts, stops or files a plan')
        return self.plan_act(act, plan, body, user)

    def plan_act(self, act, plan, body, user):
        """The checked act run on the host: a launch's 202 {plan, run, runId}; a stop's or a filing's 200 with the
        host's answer."""
        rec = self.plan_record(body['repo'])
        if rec is None:
            return None
        print(f'dashboard: plan {act} {plan or "new"} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        run = self.plan_host(rec[0], rec[1], plan_script(act, rec[2], plan, body), PLAN_LIMITS[act], body.get('message'))
        if run is None:
            return None
        if act in ('stop', 'file'):
            return self.reply(200, run.stdout.strip() or 'done')
        got = run.stdout.split()
        if len(got) != 2 or not PLAN_ID.fullmatch(got[0]) or not got[1].isdigit():
            return self.reply(502, 'the host gave no plan id and run')
        return self.json_reply(202, {'plan': got[0], 'run': int(got[1]), 'runId': f'{got[0]}.{got[1]}'})
