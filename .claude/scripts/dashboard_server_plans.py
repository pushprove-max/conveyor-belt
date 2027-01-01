# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the planner's routes, `conveyor.sh plan` (commands/plan.sh) of one record of conveyor/host.json, run on the Conveyor host
# over ssh, or here on one machine. Handler (dashboard_server_handler.py) takes them from Plans. Every route needs a
# login (401 with none). A POST or DELETE is taken from the Board's own page only (own_page(), 403), and only from an admin (403
# for a member): each starts a model's run or a review, stops one, stores a pick, records a finding's disposition or files cards. A GET (the list, a run's log by its cursor, the
# saved talk, a mockup) is any logged-in user's, but for a plan marked for admins only (plan_read()), and needs no own_page(): a browser sends it with no JSON type.
#   GET  /api/plans?repo=<repo>[&includeTrash=1]         the plans, newest first (`plan list`)
#   GET  /api/plans/<id>/log?repo=<repo>&cursor=<n>      the plan's events after its first n lines (events.jsonl)
#   GET  /api/plans/<id>/talk?repo=<repo>                the plan's saved talk, {messages} (messages.jsonl)
#   POST /api/plans {repo, cli, model, effort, message[, usd, issue, issueFrom, shots]}   `plan start`, the message on
#                                                        stdin. issueFrom is the from of the issue's row in the list below; an
#                                                        issue with none was read from GitHub, whose rows have none
#   POST /api/plans/<id>/step {repo, rev, message[, seat]}  `plan step [--cli --model --effort] --rev <rev> -`
#   GET  /api/plans/issues?repo=<repo>                   the open issues of the project's tracker (tracker_planissues()),
#                                                        those of Local Markdown for an admin alone
#   POST /api/plans/<id>/draft {repo, rev[, message, seat]}  `plan draft [--cli --model --effort] --rev <rev> [-]`
#   POST /api/plans/<id>/resume {repo, rev[, seat]}     `plan resume [--cli --model --effort] --rev <rev>`
#   POST /api/plans/<id>/edit {repo, rev, markdown, issues}       `plan edit <id> --rev <rev> -`
#   POST /api/plans/<id>/rename or /copy {repo, rev, name}        `plan rename | copy <id> --rev <rev> -` (rename also takes description)
#   POST /api/plans/<id>/move {repo, to, rev}                    `plan move <id> --to <to> --rev <rev>`
#   POST /api/plans/<id>/stop {repo, rev, run | round}   `plan stop --rev <rev>` requires exactly one target,
#                                                        a run number or a review round (`--round <round>`)
#   POST /api/plans/<id>/preflight {repo, rev}           `plan preflight --rev <rev>`: each check of a filing, nothing filed
#   POST /api/plans/<id>/file {repo, rev[, queue]}       recovery adds journalSha, at, resolution and a found issue's url
#   POST /api/plans/<id>/review {repo, rev, seats[, judge]}  `plan review --rev <rev>`, each seat {cli, model, effort, lens} a --seat,
#                                                        the judge {cli, model, effort} the --judge (plan_review_script())
#   POST /api/plans/<id>/review {repo, rev, reviewer, judge}  the same with one seat: the reviewer {cli, model, effort}, with
#                                                        the lens general (plan_review_body())
#   POST /api/plans/<id>/decide {repo, finding, how, round[, decided][, reason]}   `plan decide ... --round <round>
#                                                        [--decided <decided>]`, the reason on stdin; or `findings`
#                                                        (1 to 200 `{finding, decided}` objects) in place of `finding`
#                                                        and `decided`
#   POST /api/plans/<id>/pick {repo, decision, option, rev}   `plan pick <id> <decision> <option> --rev <rev>`
#   POST /api/plans/<id>/budget {repo, rev, usd}                 `plan budget <id> <usd> --rev <rev>`
#   POST /api/plans/<id>/{archive,unarchive,purge,update-issue} {repo, rev}
#   POST /api/plans/<id>/shots {repo, name, data}        one screenshot, data in base64. A start takes a list of these without repo.
#   GET /api/plans/<id>/shots/<shotId>?repo=<repo>       DELETE takes {repo}
#   GET  /api/plans/<id>/spec?repo=<repo>                the plan's spec with its markdown (`plan read-spec`)
#   POST /api/plans/seed {repo, spec[, title, mockup, shots, seat, usd, launch, message]}   `plan seed`: 201 {plan, repo, rev,
#                                                        url}; with launch (step or draft, needs a seat) that run is
#                                                        started too: 202 {plan, run, repo, url}
#   POST /api/plans/<id>/spec {repo, rev, spec}          `plan spec --rev <rev> -`: {plan, rev, changed, message}. A spec is
#                                                        {name, markdown[, sourcePath, sourceSessionId]}
#   POST /api/plans/<id>/spec-sync {repo, rev}           the same, with the text read again from the spec's sourcePath in its
#                                                        terminal session (dashboard_server_term_plan.py)
#   GET  /plan/mockup?repo=<repo>&id=<id>&name=<name>&sha256=<sha256>
#                                                        the plan's mockup <name> (`plan artifact <id> mockup`) while
#                                                        its sha256 is <sha256>, for the page's iframe: rewritten by
#                                                        mockup_clean(), with PLAN_MOCKUP_CSP; &source=1 gives plain text
# A start, step, draft or resume starts the run in the background on the host and returns: the reply is 202 {plan, run,
# runId} once the host has the run, within PLAN_LAUNCH_LIMIT, before the handler's own timeout. The page then reads
# the run's output by its log route, from the cursor each reply gives.
import base64
import json
import re
import secrets
import shlex
import subprocess
import sys
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_patterns as _patterns
import dashboard_server_ssh as _ssh
import dashboard_server_term_plan as _term_plan
from dashboard_server_plans_mockup import (
    mockup_clean,
    mockup_picker_html,
    plan_mockup_max_script,
    plan_mockup_script,
    plan_preview_script,
)

PLAN_ID = re.compile(r'[0-9a-f]{12}')  # a plan's id, as planok() (lib/planrun.sh) takes it
PLAN_CURSOR = re.compile(r'0|[1-9][0-9]{0,8}')  # the count of events.jsonl lines the page has read
PLAN_USD = re.compile(r'[0-9]{1,6}(\.[0-9]{1,6})?')  # a plan's cap in dollars, as planstart() and planbudget() take it
PLAN_LOG = re.compile(r'/api/plans/([^/]*)/log')
PLAN_DRAFT = re.compile(r'/api/plans/([^/]*)/draft')
PLAN_TALK = re.compile(r'/api/plans/([^/]*)/talk')
PLAN_ACT = re.compile(r'/api/plans/([^/]*)/(step|shots|archive|unarchive|purge|update-issue|draft|edit|choice|recover|resend|repair|resume|stop|preflight|file|review|decide|rename|copy|move|delete|restore|pick|budget|spec|spec-sync)')
PLAN_SPEC = re.compile(r'/api/plans/([^/]*)/spec')
PLAN_SHOT = re.compile(r'/api/plans/([^/]*)/shots/([^/]*)')
PLAN_LAUNCH_LIMIT = 20  # seconds a start, step, draft, resume or review may take on the host: under the handler's timeout of 30
PLAN_REVIEW_WAIT = 75  # the most checks, 0.2 s apart, a review's launch makes for its round: 15 s, under PLAN_LAUNCH_LIMIT
PLAN_LENS = re.compile(r'[a-z][a-z0-9-]{0,31}')  # a reviewer's lens, as prvseats() (lib/planreview.sh) takes it
PLAN_FINDING = re.compile(r'F[1-9][0-9]{0,5}')  # a finding's id, as prvreview() names it
PLAN_ROUND_MAX = 999999  # the highest review round `plan decide --round` takes, and its highest --decided (prvdecide())
PLAN_READ_LIMIT = 20  # seconds a list or a log read may take
PLAN_STOP_LIMIT = 60  # a stop ends the run's CLI and drops its worktree
PLAN_REVIEW_STOP_LIMIT = 135  # prvhalt waits up to 120 s before escalation and worktree cleanup
PLAN_PREFLIGHT_LIMIT = 120  # a preflight checks each issue of the batch and reads the place they are filed in
PLAN_FILE_LIMIT = 300  # a filing makes each issue of the plan in the project's tracker
# The issue that --found names, as pfclaim() (conveyor/commands/plan-file.sh) takes it: a key (ABC-12, #14) or a link.
PLAN_FOUND = re.compile(r'(?:https?://[\w.-]+(?::[0-9]+)?/(?:[\w.~%-]+/)*)?(?:#?[1-9][0-9]*|[A-Z][A-Z0-9_]*-[1-9][0-9]*)(?:(?<=[0-9])/[\w.~%-]*)?', re.ASCII)
PLAN_ISSUE_KEY = re.compile(r'[A-Z][A-Z0-9_]{0,63}-[1-9][0-9]{0,9}')  # the issue a plan starts from, by its key, as planstart() takes it
PLAN_ISSUE_FROM = re.compile(r'[^\x00-\x1f\x7f]{1,4096}')  # where that issue was listed: its link, or the store of one with no link
PLAN_LOG_LINES = 200  # the most events one log read gives; the page reads on from the cursor it is given
PLAN_ARTIFACT = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,63}')  # an artifact's name, as prvartifact() (lib/planreview.sh) takes it
PLAN_SHA = re.compile(r'[0-9a-f]{64}')  # a mockup version's sha256, as planmockups() (lib/planrun.sh) gives it
PLAN_MOCKUP_CSP = ("default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; script-src 'none'; "
                   "connect-src 'none'; form-action 'none'; object-src 'none'; frame-ancestors 'self'; sandbox")


def plan_mockup_pick_csp(nonce):
    return ("default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; "
            f"script-src 'nonce-{nonce}'; script-src-attr 'none'; connect-src 'none'; "
            "form-action 'none'; frame-ancestors 'self'; sandbox allow-scripts")
PLAN_MESSAGE_MAX = 20000  # the most characters of one message to the planner
# The most bytes of a POST's body read: each character of a message up to 12 bytes as JSON writes it (4 of UTF-8, a
# control character's \u001f escape, or a character out of the BMP as an escaped surrogate pair, 😀, as
# Python's default json.dumps writes it), and room for the rest of the body.
PLAN_BODY = 12 * PLAN_MESSAGE_MAX + 4096
PLAN_SHOT_MAX = 5 << 20
PLAN_SHOT_COUNT = 8
PLAN_SHOT_BODY = 4 * ((PLAN_SHOT_MAX + 2) // 3) + 4096
PLAN_JSON_BYTE = 6  # the most bytes JSON writes for one byte of UTF-8 text (\u001f)
PLAN_SPEC_ACTS = ('seed', 'spec', 'spec-sync')
PLAN_SPEC_START = 'Plan from the attached spec. Ask only about the choices that it leaves open.'  # a first step sent with no message
PLAN_SPEC_SAID = re.compile(r'Spec (updated|source updated|unchanged) · rev ([0-9]{1,9})')  # planspecstore()'s answer (conveyor/lib/planspec.sh)
PLAN_CHANGES = ('archive', 'unarchive', 'purge', 'update-issue')
PLAN_KEYS = {'start': ({'repo', 'cli', 'model', 'effort', 'message'}, {'usd', 'issue', 'issueFrom', 'shots'}), 'step': ({'repo', 'rev', 'message'}, {'seat'}),
             'resume': ({'repo', 'rev'}, {'seat'}), 'stop': ({'repo', 'rev'}, {'run', 'round'}),
             'draft': ({'repo', 'rev'}, {'message', 'seat'}), 'preflight': ({'repo', 'rev'}, set()),
             'file': ({'repo', 'rev'}, {'journalSha', 'at', 'resolution', 'url', 'queue'}),
             'review': ({'repo', 'rev', 'seats'}, {'judge'}), 'decide': ({'repo', 'how', 'round'}, {'finding', 'decided', 'findings', 'reason'}),
             'delete': ({'repo', 'rev'}, set()), 'restore': ({'repo', 'rev'}, set()),
             'rename': ({'repo', 'rev', 'name'}, {'description'}),
             'repair': ({'repo', 'rev', 'draftPoints', 'issues'}, set()),
             'edit': ({'repo', 'rev', 'markdown', 'issues'}, set()),
             'choice': ({'repo', 'rev', 'line', 'choice'}, set()),
             'recover': ({'repo', 'rev'}, set()), 'resend': ({'repo', 'rev'}, set()),
             'copy': ({'repo', 'rev', 'name'}, set()),
             'move': ({'repo', 'to', 'rev'}, set()),
             'pick': ({'repo', 'decision', 'option', 'rev'}, set()),
             'budget': ({'repo', 'rev', 'usd'}, set()),
             'seed': ({'repo', 'spec'}, {'title', 'mockup', 'shots', 'seat', 'usd', 'launch', 'message'}),
             'spec': ({'repo', 'rev', 'spec'}, set()), 'spec-sync': ({'repo', 'rev'}, set()),
             **{act: ({'repo', 'rev'}, set()) for act in PLAN_CHANGES},
             'shots': ({'repo', 'name', 'data'}, set()), 'remove': ({'repo'}, set())}
PLAN_REV_MAX = 999999999  # the largest planRev `plan <act> --rev` takes (plancmd(), lib/planrun.sh)
PLAN_LIMITS = {'start': PLAN_LAUNCH_LIMIT, 'step': PLAN_LAUNCH_LIMIT, 'resume': PLAN_LAUNCH_LIMIT,
               'choice': PLAN_PREFLIGHT_LIMIT, 'recover': PLAN_PREFLIGHT_LIMIT, 'resend': PLAN_LAUNCH_LIMIT, 'repair': PLAN_LAUNCH_LIMIT,
               'edit': PLAN_PREFLIGHT_LIMIT, 'draft': PLAN_LAUNCH_LIMIT, 'stop': PLAN_STOP_LIMIT, 'preflight': PLAN_PREFLIGHT_LIMIT, 'file': PLAN_FILE_LIMIT, 'review': PLAN_LAUNCH_LIMIT,
               'decide': PLAN_READ_LIMIT, 'rename': PLAN_READ_LIMIT, 'copy': PLAN_READ_LIMIT, 'move': PLAN_READ_LIMIT, 'delete': PLAN_READ_LIMIT, 'restore': PLAN_READ_LIMIT,
               'pick': PLAN_READ_LIMIT, 'budget': PLAN_READ_LIMIT, 'shots': PLAN_READ_LIMIT, 'remove': PLAN_READ_LIMIT, **dict.fromkeys(PLAN_CHANGES, PLAN_READ_LIMIT)}
PLAN_ANSWERS = ('edit', 'choice', 'recover', 'stop', 'preflight', 'file', 'decide', 'rename', 'copy', 'move', 'delete', 'restore', 'pick', 'budget', 'shots', 'remove', *PLAN_CHANGES)  # the acts whose reply is the host's answer, with no run started
PLAN_REVIEW_LENS = 'general'  # the lens of the one seat of a review of the {repo, rev, reviewer, judge} form (plan_review_body())
PLAN_RUN_MAX = 999999999  # the most a run's number may be, as plancmd() (lib/planrun.sh) takes a stop's run


def plan_message_ok(x):
    return isinstance(x, str) and 1 <= len(x) <= PLAN_MESSAGE_MAX and not x.isspace() and not re.search(r'[\x00\ud800-\udfff]', x)


def plan_seat_ok(s, keys):
    """Whether s is a seat of exactly keys ({cli, model, effort}, and lens for a reviewer), each of its shape."""
    return (isinstance(s, dict) and set(s) == keys and all(isinstance(v, str) for v in s.values()) and s['cli'] in _base.SEAT_CLIS
            and _base.MODEL.fullmatch(s['model']) is not None and s['effort'] in _base.EFFORTS
            and ('lens' not in keys or PLAN_LENS.fullmatch(s['lens']) is not None))


def plan_review_body(act, body):
    """A review's body of the one-seat form, {repo, rev, reviewer, judge}, as the {repo, rev, seats, judge} of stage 4's Review
    plan: one --seat, the Reviewer's with the lens PLAN_REVIEW_LENS. Any other act's or body's body as it came, for
    plan_body_ok() to check."""
    if (act == 'review' and isinstance(body, dict) and set(body) == {'repo', 'rev', 'reviewer', 'judge'} and isinstance(body['reviewer'], dict)
            and 'lens' not in body['reviewer']):
        return {'repo': body['repo'], 'rev': body['rev'], 'seats': [{**body['reviewer'], 'lens': PLAN_REVIEW_LENS}], 'judge': body['judge']}
    return body


def plan_stop_ok(body):
    """Whether the request names exactly one valid run or review round."""
    if 'round' in body:
        return 'run' not in body and type(body['round']) is int and 1 <= body['round'] <= PLAN_ROUND_MAX
    return type(body.get('run')) is int and 1 <= body['run'] <= PLAN_RUN_MAX


def plan_keys_ok(act, body):
    """Whether body has each key act needs (PLAN_KEYS) and no other, and its repo, message and rev are of their shape."""
    need, may = PLAN_KEYS[act]
    if not (need <= set(body) <= need | may) or not isinstance(body['repo'], str) or not _base.REPO.fullmatch(body['repo']):
        return False
    return (('message' not in body or plan_message_ok(body['message']))
            and ('rev' not in need or (type(body['rev']) is int and 0 <= body['rev'] <= PLAN_REV_MAX)))


def plan_edit_ok(body):
    issues = body['issues']
    return (isinstance(issues, list) and 1 <= len(issues) <= 40
            and all(isinstance(x, dict) and x.keys() == {'title', 'body'} for x in issues)
            and all(isinstance(s, str) and s.strip() and not re.search(r'[\x00\ud800-\udfff]', s)
                    and len(s.encode('utf-8')) <= 131071
                    for s in [body['markdown'], *(v for x in issues for v in x.values())]))


def can_release(user):
    """Whether user may release an issue on the Board, matching POST /control release (admin or member)."""
    return bool(user) and _auth.role_of(_auth.read_store(), user) in ('admin', 'member')


def plan_file_ok(body):
    if 'queue' in body and body['queue'] is not True:
        return False
    if not (set(body) - {'repo', 'rev', 'queue'}):  # plan_keys_ok already checked repo and rev
        return True
    sha, at, url = body.get('journalSha'), body.get('at'), body.get('url')
    if not (isinstance(sha, str) and PLAN_SHA.fullmatch(sha) and type(at) is int and 1 <= at <= 40):
        return False
    if body.get('resolution') == 'absent':
        return 'url' not in body
    return (body.get('resolution') == 'found' and isinstance(url, str) and len(url) <= 2048
            and PLAN_FOUND.fullmatch(url) is not None)


def plan_image(data):
    try:
        raw = base64.b64decode(data, validate=True)
    except ValueError:
        return None
    if len(raw) <= PLAN_SHOT_MAX:
        if raw.startswith(b'\x89PNG\r\n\x1a\n'):
            return 'png', raw
        if raw.startswith(b'\xff\xd8\xff'):
            return 'jpg', raw
        if raw.startswith(b'RIFF') and raw[8:12] == b'WEBP':
            return 'webp', raw
    return None


def plan_shot_ok(shot):
    return (isinstance(shot, dict) and shot.keys() == {'name', 'data'}
            and isinstance(shot['name'], str) and 1 <= len(shot['name']) <= 255
            and not re.search(r'[\x00-\x1f\ud800-\udfff]', shot['name'])
            and isinstance(shot['data'], str) and plan_image(shot['data']) is not None)


def plan_shots_ok(shots):
    return isinstance(shots, list) and len(shots) <= PLAN_SHOT_COUNT and all(map(plan_shot_ok, shots))


def plan_name_ok(name):
    """Whether name is a plan's name as plannameread() (conveyor/lib/planrename.sh) takes it."""
    return (isinstance(name, str) and not re.search(r'[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]', name)
            and 1 <= len(name.strip()) <= 80)


def plan_spec_max():
    """The most bytes of a spec, PLANSPECBYTES of conveyor/lib/planspec.sh. Refused (500) with its reason."""
    try:
        most = _patterns.lib_max(_control.PLUGIN_ROOT, 'planspec.sh', 'PLANSPECBYTES')
    except (OSError, ValueError) as e:
        raise _auth.Refused(f'Cannot read the spec limit: {e}', 500) from None
    if most is None:
        raise _auth.Refused('Cannot read the spec limit: conveyor/lib/planspec.sh is missing.', 500)
    return most


def plan_spec_body():
    """The most bytes of a POST's body with a spec: its text as JSON, and room for its name, its source and the rest."""
    return PLAN_JSON_BYTE * plan_spec_max() + 65536


def plan_text_check(text, what, limit):
    """Refused unless text is not blank, is UTF-8 with no NUL (400) and is at most limit bytes (413)."""
    if not isinstance(text, str) or not text.strip() or re.search(r'[\x00\ud800-\udfff]', text):
        raise _auth.Refused(f'{what} must be UTF-8 text with no NUL character, and not blank.', 400)
    size = len(text.encode())
    if size > limit:
        raise _auth.Refused(f'{what} is {size} bytes, over the {limit} byte limit.', 413)


def plan_line_ok(s, most):
    return isinstance(s, str) and s.strip() != '' and len(s) <= most and not re.search(r'[\x00-\x1f\x7f\u2028\u2029\ud800-\udfff]', s)


def plan_file_name_ok(name):
    """Whether name is a file name as planspecval() (conveyor/lib/planspec.sh) takes a spec's."""
    return plan_line_ok(name, 128) and not re.search(r'[/\\]', name) and name not in ('.', '..')


def plan_spec_check(act, body, mockup_max=None):
    """Refused, with why, unless the spec of a seed or spec body, and a seed's own fields, are ones the host can take. A seed
    with a mockup needs mockup_max, the host's limit (plan_mockup_max())."""
    spec = body['spec']
    if not (isinstance(spec, dict) and {'name', 'markdown'} <= set(spec) <= {'name', 'markdown', 'sourcePath', 'sourceSessionId'}
            and plan_file_name_ok(spec['name']) and all(plan_line_ok(v, 4096) for k, v in spec.items() if k.startswith('source'))):
        raise _auth.Refused('Check the spec: it takes a file name, its markdown, and optionally sourcePath and sourceSessionId on one line each.', 400)
    plan_text_check(spec['markdown'], 'The spec', plan_spec_max())
    if act != 'seed':
        return
    if 'title' in body and not plan_name_ok(body['title']):
        raise _auth.Refused('Enter a title of 1 to 80 characters on one line.', 400)
    if 'mockup' in body:
        mockup = body['mockup']
        if not (isinstance(mockup, dict) and mockup.keys() == {'name', 'html'} and plan_file_name_ok(mockup['name'])):
            raise _auth.Refused('Check the mockup: it takes a file name and its html.', 400)
        plan_text_check(mockup['html'], 'The mockup', mockup_max)
    if not plan_shots_ok(body.get('shots', [])):
        raise _auth.Refused(f'Attach up to {PLAN_SHOT_COUNT} PNG, JPEG or WebP screenshots of up to {PLAN_SHOT_MAX} bytes each.', 400)
    if 'usd' in body and not plan_usd_ok(body['usd']) or 'seat' in body and not plan_seat_ok(body['seat'], {'cli', 'model', 'effort'}):
        raise _auth.Refused('Check the budget and the CLI, model and effort.', 400)
    if 'launch' in body and (body['launch'] not in ('step', 'draft') or 'seat' not in body):
        raise _auth.Refused('Give launch as step or draft, with the seat that runs it.', 400)
    if 'message' in body and 'launch' not in body:
        raise _auth.Refused('A message needs a launch: with none, no planner reads it.', 400)


def plan_decide_ok(body):
    """Whether a decide body uses either one {finding[, decided]} or 1..200 unique {finding, decided} entries."""
    how, why, n = body['how'], body.get('reason'), body['round']
    if (how not in ('accept', 'defer', 'decline', 'open') or type(n) is not int or not 1 <= n <= PLAN_ROUND_MAX
            or (why is not None if how != 'decline' else not plan_message_ok(why))):
        return False
    if 'findings' in body:
        items = body['findings']
        if ('finding' in body or 'decided' in body or not isinstance(items, list) or not 1 <= len(items) <= 200):
            return False
        seen = set()
        for item in items:
            if not isinstance(item, dict) or set(item) != {'finding', 'decided'}:
                return False
            f, k = item['finding'], item['decided']
            if (not isinstance(f, str) or PLAN_FINDING.fullmatch(f) is None or f in seen
                    or type(k) is not int or not 0 <= k <= PLAN_ROUND_MAX):
                return False
            seen.add(f)
        return True
    if 'finding' not in body:
        return False
    f, k = body['finding'], body.get('decided', 0)
    return (isinstance(f, str) and PLAN_FINDING.fullmatch(f) is not None
            and type(k) is int and 0 <= k <= PLAN_ROUND_MAX)


def plan_body_ok(act, body):
    """Whether body is the JSON object act takes (PLAN_KEYS): each key it needs, no other, each value of its shape. A
    review's count of seats is the host's to check (prvseats()): the cap is its PRVSEATS."""
    if (not plan_keys_ok(act, body) or (act == 'edit' and not plan_edit_ok(body))
            or (act == 'file' and not plan_file_ok(body))
            or (act == 'budget' and not plan_usd_ok(body['usd']))
            or (act == 'repair' and not all(isinstance(body[k], list) and body[k] for k in ('draftPoints', 'issues')))
            or (act == 'choice' and not plan_choice_ok(body))):
        return False
    if act == 'shots':
        return plan_shot_ok({'name': body['name'], 'data': body['data']})
    if act in ('rename', 'copy'):
        desc = body.get('description', '')
        return isinstance(desc, str) and not re.search(r'[\x00\ud800-\udfff]', desc) and plan_name_ok(body['name'])
    if act == 'move':
        return isinstance(body['to'], str) and _base.REPO.fullmatch(body['to']) is not None and body['to'] != body['repo']
    if act == 'stop':
        return plan_stop_ok(body)
    if act in ('step', 'draft', 'resume'):
        return 'seat' not in body or plan_seat_ok(body['seat'], {'cli', 'model', 'effort'})
    if act == 'review':
        seats, judge = body['seats'], body.get('judge')
        return (isinstance(seats, list) and len(seats) >= 1 and all(plan_seat_ok(s, {'cli', 'model', 'effort', 'lens'}) for s in seats)
                and (judge is None or plan_seat_ok(judge, {'cli', 'model', 'effort'})))
    if act == 'decide':
        return plan_decide_ok(body)
    if act == 'pick':  # a decision's saved name, and an option or the engine's clear command
        d = body['decision']
        return isinstance(d, str) and PLAN_ARTIFACT.fullmatch(d) is not None and body['option'] in (*'ABCDEFGH', 'none')
    return act != 'start' or plan_start_ok(body)


def plan_choice_ok(body):
    choice = body['choice']
    return (type(body['line']) is int and 0 < body['line'] <= PLAN_REV_MAX
            and (choice in ('leave', 'remove', 'note') or type(choice) is int and 1 <= choice <= 99))


def plan_usd_ok(usd):
    return type(usd) in (int, float) and not isinstance(usd, bool) and usd > 0 and PLAN_USD.fullmatch(str(usd)) is not None


def plan_start_ok(body):
    if not plan_shots_ok(body.get('shots', [])):
        return False
    issue = body.get('issue', 1)
    if not (0 < issue < 10**10 if type(issue) is int else isinstance(issue, str) and PLAN_ISSUE_KEY.fullmatch(issue)):
        return False
    if 'issueFrom' in body and not ('issue' in body and isinstance(body['issueFrom'], str) and PLAN_ISSUE_FROM.fullmatch(body['issueFrom'])):
        return False
    usd, cli, model, effort = body.get('usd', 1), body['cli'], body['model'], body['effort']
    return (all(isinstance(x, str) for x in (cli, model, effort)) and cli in _base.SEAT_CLIS and _base.MODEL.fullmatch(model) is not None
            and effort in _base.EFFORTS and plan_usd_ok(usd))


def plan_rev_args(act, body):
    rev = f'--rev {int(body["rev"])}'
    if act == 'choice':
        return f'{rev} {body["line"]} {body["choice"]}'
    if act == 'file':
        if 'resolution' in body:
            answer = f'--found {shlex.quote(body["url"])}' if body['resolution'] == 'found' else '--not-filed'
            rev = f'{rev} --journal-sha {body["journalSha"]} --at {body["at"]} {answer}'
        if body.get('queue') is True:
            rev += ' --queue'
        return rev
    return rev + (' -' if act in ('edit', 'rename', 'copy') else '')


def plan_stage_script(count):
    """Keep payload bytes off argv and stage them on the host, including over SSH: stdin's first count lines, each in
    base64, become the files 0, 1, ... of the folder $t, and the rest of stdin its file message."""
    unpack = """import base64, pathlib, sys
for i in range(int(sys.argv[2])):
    (pathlib.Path(sys.argv[1]) / str(i)).write_bytes(base64.b64decode(sys.stdin.buffer.readline()))
(pathlib.Path(sys.argv[1]) / 'message').write_bytes(sys.stdin.buffer.read())
"""
    return ('t=$(mktemp -d) || exit 1; trap \'rm -rf "$t"\' EXIT; '
            f'python3 -c {shlex.quote(unpack)} "$t" {count} || exit 1; ')


def plan_spec_args(spec):
    return ''.join(f' {flag} {shlex.quote(spec[k])}' for flag, k in (('--name', 'name'), ('--source-path', 'sourcePath'),
                                                                   ('--source-session', 'sourceSessionId')) if k in spec)


def plan_seed_files(body):
    """The files a checked seed stages before its spec, each in base64: its shots, then its mockup, then its first message."""
    texts = [body['mockup']['html']] if 'mockup' in body else []
    if 'message' in body or body.get('launch') == 'step':
        texts.append(body.get('message', PLAN_SPEC_START))
    return [shot['data'] for shot in body.get('shots', [])] + [base64.b64encode(t.encode()).decode() for t in texts]


def plan_seed_script(conv, body, main):
    """The host's command for a checked seed, its stdin plan_seed_files() a line each, then the spec: prints the plan's id
    and its planRev, or with a launch the number of the run it started. A launch that fails leaves the plan, and says so."""
    q = shlex.quote
    shots, count = body.get('shots', []), len(plan_seed_files(body))
    args = plan_spec_args(body['spec'])
    if 'title' in body:
        args += f' --title {q(body["title"])}'
    if 'seat' in body:
        args += plan_seat_args(body['seat'])
    if 'usd' in body:
        args += f' --usd {q(str(body["usd"]))}'
    if 'mockup' in body:
        args += f' --mockup "$t/{len(shots)}"'
    for i, shot in enumerate(shots):
        args += f' --shot {q(shot["name"])} "$t/{i}"'
    head = f'{_base.portable_path(main)}{plan_stage_script(count)}id=$({conv} plan seed{args} "$t/message") || exit{PLAN_ID_CHECK}'
    if 'launch' not in body:
        return head + plan_id_script(conv, '.planRev')
    message = f' "$t/{count - 1}"' if 'message' in body or body['launch'] == 'step' else ''
    return (f'{head}{conv} plan {body["launch"]} "$id" --rev 1{message} || {{ r=$?; '
            'echo "The spec is saved as plan $id, but its first run did not start. Open the plan to start it." >&2; exit "$r"; }; '
            + plan_id_script(conv, '.run'))


def plan_upload_script(act, conv, plan, body):
    q = shlex.quote
    shots = [body] if act == 'shots' else body.get('shots', [])
    prep = plan_stage_script(len(shots)) if shots else ''
    if act == 'shots':
        return prep + f'{conv} plan shots add {plan} {q(body["name"])} "$t/0"'
    args = f' --usd {q(str(body["usd"]))}' if 'usd' in body else ''
    if 'issue' in body:
        args += f' --from {q(body.get("issueFrom", "github"))} --issue {body["issue"]}'
    for i, shot in enumerate(shots):
        args += f' --shot {q(shot["name"])} "$t/{i}"'
    msg = '"$t/message"' if shots else '-'
    return prep + f'id=$({conv} plan start --cli {q(body["cli"])} --model {q(body["model"])} --effort {q(body["effort"])}{args} {msg}) || exit'


def plan_script(act, conv, plan, body, main):
    """The host's command for a checked act of the plan (None for a start). conv is the record's conveyor.sh. A start,
    step, draft or resume then prints the plan's id and the number of the run it started, from the plan's record in the
    state folder (`conveyor.sh state-dir`, lib/planrun.sh's PLANS)."""
    q = shlex.quote
    if act == 'stop':
        return (f'{conv} plan stop {q(plan)} --rev {int(body["rev"])}' + (f' {int(body["run"])}' if 'run' in body else '')
                + (f' --round {int(body["round"])}' if 'round' in body else ''))
    if act == 'move':
        return f'{conv} plan move {q(plan)} --to {q(body["to"])} --rev {int(body["rev"])}'
    if act in ('preflight', 'file', 'edit', 'choice', 'recover', 'rename', 'copy', 'delete', 'restore', *PLAN_CHANGES):
        command = 'edit' if act == 'choice' else act
        if act == 'file':
            conv = _base.OWNER_ENV + conv
        desc = f' --description {q(body["description"])}' if 'description' in body else ''
        return f'{conv} plan {command} {q(plan)} {plan_rev_args(act, body)}{desc}'
    if act == 'decide':
        # The reason file `-` only with a reason to give on stdin: a null reason of an accept or a defer has none, and
        # `plan decide` read stdin the server never gave it.
        if 'findings' in body:
            fs = ','.join(x['finding'] for x in body['findings'])
            ks = f' --decided {",".join(str(x["decided"]) for x in body["findings"])}'
        else:
            fs = body['finding']
            ks = f' --decided {body["decided"]}' if 'decided' in body else ''
        return (f'{conv} plan decide {q(plan)} {q(fs)} {q(body["how"])}{" -" if body.get("reason") is not None else ""} --round {body["round"]}{ks}')
    if act == 'remove':
        return f'{conv} plan shots remove {plan} {body["shotId"]}'
    if act == 'pick':
        return f'{conv} plan pick {q(plan)} {q(body["decision"])} {q(body["option"])} --rev {int(body["rev"])}'
    if act == 'budget':
        return f'{conv} plan budget {q(plan)} {q(str(body["usd"]))} --rev {int(body["rev"])}'
    if act == 'review':
        return plan_review_script(conv, plan, body, main)
    return plan_launch_script(act, conv, plan, body, main)


PLAN_ID_CHECK = '; [[ $id =~ ^[0-9a-f]{12}$ ]] || { echo "the host gave no plan id" >&2; exit 1; }; '


def plan_id_script(conv, field):
    """The end of a host command that made or started the plan $id: prints the id, then the number field of its record."""
    return f'd=$({conv} state-dir) && printf "%s\\n" "$id" && jq -r {field} "$d/plans/$id/plan.json"'


def plan_id_number(out):
    """(the plan's id, the number) of plan_id_script()'s output, or None when it is of another shape."""
    got = out.split()
    return (got[0], int(got[1])) if len(got) == 2 and PLAN_ID.fullmatch(got[0]) and got[1].isdigit() else None


def plan_seat_args(seat):
    q = shlex.quote
    return f' --cli {q(seat["cli"])} --model {q(seat["model"])} --effort {q(seat["effort"])}'


def plan_launch_script(act, conv, plan, body, main):
    q = shlex.quote
    if act in ('start', 'shots'):
        head = plan_upload_script(act, conv, plan, body)
        if act == 'shots':
            return head
    else:
        arg = f' --rev {int(body["rev"])}'
        if 'seat' in body:
            arg = plan_seat_args(body['seat']) + arg
        if 'message' in body or act == 'repair':
            arg += ' -'
        head = f'{conv} plan {act} {q(plan)}{arg} || exit; id={q(plan)}'
    return _base.portable_path(main) + head + PLAN_ID_CHECK + plan_id_script(conv, '.run')


def plan_review_script(conv, plan, body, main):
    """The host's command for a checked review: `plan review` started in the background, as its round runs to its end
    (prvreview(), minutes), with HUP ignored so it outlives the ssh session. The command waits, at most
    PLAN_REVIEW_WAIT checks, for the round.json that names the review's pid (prvfreeze() writes it, as the round
    starts) and prints that round's number. If the review ends before the poll sees its pid, keep its exit status."""
    q = shlex.quote
    seats = ' '.join(f'--seat {q(",".join((s["cli"], s["model"], s["effort"], s["lens"])))}' for s in body['seats'])
    j = body.get('judge')
    judge = f' --judge {q(",".join((j["cli"], j["model"], j["effort"])))}' if j else ''
    return (f'trap "" HUP; {_base.portable_path(main)}'
            f'd=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; '
            f'p="$d/plans/"{q(plan)}; e=$(mktemp) || exit 1; '
            f'{conv} plan review {q(plan)} --rev {int(body["rev"])} {seats}{judge} > /dev/null 2> "$e" < /dev/null & k=$!; '
            f'for _ in $(seq {PLAN_REVIEW_WAIT}); do kill -0 "$k" 2> /dev/null; a=$?; '
            'n=$(jq -r --argjson k "$k" \'select(.pid == $k) | .round\' "$p"/reviews/*/round.json 2> /dev/null | head -n 1); '
            f'[ -z "$n" ] || {{ rm -f "$e"; echo "conveyor: plan "{q(plan)}": review round $n started"; exit 0; }}; '
            '[ "$a" = 0 ] || { wait "$k"; r=$?; cat "$e" >&2; rm -f "$e"; exit "$r"; }; sleep 0.2; done; '
            f'rm -f "$e"; echo "conveyor: plan "{q(plan)}": the review has no round after {PLAN_REVIEW_WAIT // 5} s; it may start yet" >&2; exit 1')


def plan_file_queue_script(conv, main, plan):
    """Print 'queued' when plan's filing journal exists with queue true and queued null."""
    p = shlex.quote(plan)
    return (f'{_base.portable_path(main)}'
            f'd=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; '
            f'j="$d/plans/"{p}"/filing/journal.json"; [ ! -f "$j" ] || '
            'jq -r \'if .queue == true and (.queued == null) then "queued" else "" end\' "$j"')


def plan_dir_script(conv, plan, main=None):
    """The start of the host's command for a read of one plan's files: p set to the plan's folder. Exit 4 when the
    record has no such plan or, with main (the host's Conveyor checkout), only an admin may read it (planmember())."""
    p = shlex.quote(plan)
    path, may = (_base.portable_path(main), f' && . {shlex.quote(main + "/conveyor/lib/planlist.sh")} && PLANS="$d/plans" planmember {p}') if main else ('', '')
    return (f'{path}d=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; '
            f'p="$d/plans/"{p}; [ -f "$p/plan.json" ]{may} || {{ echo "conveyor: no plan "{p}" on this host" >&2; exit 4; }}; ')


def plan_log_script(conv, plan, cursor):
    """The host's command for a log read: the lines of the plan's events.jsonl after its first cursor lines, at most
    PLAN_LOG_LINES; none while it has no events. Exit 4 when the record has no such plan."""
    return (plan_dir_script(conv, plan)
            + f'[ ! -f "$p/events.jsonl" ] || tail -n +{int(cursor) + 1} "$p/events.jsonl" | head -n {PLAN_LOG_LINES}')


def plan_spec_read_script(conv, plan):
    """The host's command for a spec read. Exit 4 when the record has no such plan."""
    return plan_dir_script(conv, plan) + f'{conv} plan read-spec {plan}'


def plan_url(repo, plan):
    """The Board's own address of the plan's page."""
    return f'/?repo={repo}&plan={plan}#plan/decisions'


def plan_talk_script(conv, plan):
    """The host's command for a talk read: the plan's messages.jsonl (lib/planrun.sh), its saved talk; none while it
    has no message. Exit 4 when the record has no such plan."""
    return plan_dir_script(conv, plan) + '[ ! -f "$p/messages.jsonl" ] || cat "$p/messages.jsonl"'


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
    """Handler's methods for the planner's routes. Handler puts Plans after Pages and Terms and before
    SimpleHTTPRequestHandler: Handler's do_GET and do_POST hand a path they do not serve through Terms here."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/plans' or path.startswith('/api/plans/'):
            return self.plans_get(path)
        if path == '/plan/mockup':
            return self.plan_mockup()
        if path == '/plan/mockup-live':
            return self.plan_preview()
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/plans' or path.startswith('/api/plans/'):
            return self.plans_post(path)
        return self.send_error(403)

    def do_PUT(self):
        return self.send_error(404)

    def do_DELETE(self):
        if urllib.parse.urlsplit(self.path).path.startswith('/api/tracker/'):
            return self.tracker_delete(self.path)
        return self.plans_post(urllib.parse.urlsplit(self.path).path, delete=True)

    def plan_record(self, repo):
        """(host, ssh target, the record's conveyor.sh command, the host's Conveyor checkout, project checkout) for repo, or None when the
        reply has been sent."""
        try:
            host, target, main, records = _control.conveyor_host()
        except ValueError as e:
            return self.reply(503, str(e))
        if repo not in records:
            return self.reply(409, f'conveyor/host.json has no record {repo}; nothing changed')
        q = shlex.quote
        return host, target, f'CONVEYOR_MAIN={q(records[repo])} bash {q(main + "/conveyor/conveyor.sh")}', main, records[repo]

    def plan_host(self, host, target, script, limit, stdin=None):
        """The host's run of script (host_argv(), run_script(), bounded by limit): the run, or None when the reply has
        been sent (504 when it did not end in time, 502 when ssh did not reach the host, 404 for no such plan (exit 4), 403
        for what the user may not read (exit 77), 409 for any other refusal; with the host's reason, each line of its error
        output)."""
        argv = _ssh.host_argv(target, script)
        try:
            run = _control.run_script(argv, limit, **({} if stdin is None else {'stdin': stdin}))
        except subprocess.TimeoutExpired:
            return self.reply(504, f'{host} did not answer in {limit} s; the plan may or may not have changed')
        except OSError as e:
            return self.reply(500, f'could not start {argv[0]}: {e}')
        except UnicodeDecodeError:
            return self.reply(502, f'{host} gave an answer that is not UTF-8 text')
        if run.returncode == 255 and target is not None:
            return self.reply(502, f'{host} did not answer')
        if run.returncode != 0:
            # Each line: a refusal can name what to fix before its last line (each mockup control no issue builds, then
            # their count: mockupfile(), commands/parts.sh).
            why = run.stderr.strip() or f'{host} refused it (exit {run.returncode})'
            return self.reply({4: 404, 77: 403}.get(run.returncode, 409), why)
        return run

    def plan_mockup_max(self):
        """The most bytes of a mockup that the Conveyor host takes, from its own setting: the Board can run on another machine
        with another one. None when the reply has been sent."""
        try:
            host, target, main, _ = _control.conveyor_host()
        except ValueError as e:
            return self.reply(503, str(e))
        run = self.plan_host(host, target, plan_mockup_max_script(main) + 'echo "$max"', PLAN_READ_LIMIT)
        if run is None:
            return None
        if not re.fullmatch(r'[1-9][0-9]{0,15}', run.stdout.strip()):
            return self.reply(502, 'the host gave no mockup limit')
        return int(run.stdout)

    def plan_read(self, rec, user, plan, script):
        """plan_host() of a read: of one plan, which answers a member as a missing one when it is for admins only, or of the list (None)."""
        gate = '' if plan is None or _auth.is_admin(user) else plan_dir_script(rec[2], plan, rec[3])
        return self.plan_host(rec[0], rec[1], gate + script, PLAN_READ_LIMIT)

    def plan_shot(self, rec, user, plan, shot):
        script = plan_dir_script(rec[2], plan) + (
            'a="$p/attachments"; [[ ! -L $d/plans && ! -L $p && ! -L $a ]] || exit 4; '
            f'for f in "$a/{shot}".*; do [[ -f $f && ! -L $f ]] || continue; '
            f'head -c {PLAN_SHOT_MAX + 1} "$f" | base64; exit; done; exit 4')
        run = self.plan_read(rec, user, plan, script)
        if run is None:
            return
        image = plan_image(''.join(run.stdout.split()))
        if not image:
            return self.reply(400, 'Use a PNG, JPEG or WebP screenshot.')
        ext, data = image
        self.wfile.write(self.reply_head(200, _base.SHOT_TYPES[ext], data,
                                         {'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store'}))

    def plan_issues(self, rec, admin):
        """The open issues, those of a Local Markdown project for an admin alone, as in tracker_get()."""
        script = (f'cd -- {shlex.quote(rec[4])} || exit 1; {_base.portable_path(rec[3])}'
                  f'. {shlex.quote(rec[3] + "/conveyor/lib/splithelpers.sh")} && tracker_planissues'
                  + ('' if admin else ' --no-local'))
        run = self.plan_host(rec[0], rec[1], script, 15)
        if run is None:
            return
        try:
            rows = json.loads(run.stdout)
            if not isinstance(rows, list):
                raise TypeError
        except (TypeError, ValueError):
            return self.reply(502, 'the project gave no issue list')
        return self.json_reply(200, {'issues': rows}, {'Cache-Control': 'no-store'})

    def plans_get(self, path):
        """Read a list, issues, a screenshot, log, talk or draft for a logged-in user."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the plans')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, cursor = (query.get('repo') or [''])[0], (query.get('cursor') or [''])[0]
        log, talk = PLAN_LOG.fullmatch(path), PLAN_TALK.fullmatch(path)
        draft, spec = PLAN_DRAFT.fullmatch(path), PLAN_SPEC.fullmatch(path)
        shot = PLAN_SHOT.fullmatch(path)
        issues = path == '/api/plans/issues'
        if path != '/api/plans' and not (issues or shot or log or talk or draft or spec):
            return self.send_error(404)
        if (not _base.REPO.fullmatch(repo) or log and not (PLAN_ID.fullmatch(log.group(1)) and PLAN_CURSOR.fullmatch(cursor))
                or shot and not all(PLAN_ID.fullmatch(key) for key in shot.groups())
                or any(m and not PLAN_ID.fullmatch(m.group(1)) for m in (talk, draft, spec))):
            return self.reply(400, 'no repo, plan id or cursor of the shape the Board names')
        rec = self.plan_record(repo)
        if rec is None:
            return None
        if shot:
            return self.plan_shot(rec, user, *shot.groups())
        if issues:
            return self.plan_issues(rec, _auth.is_admin(user))
        script = (plan_log_script(rec[2], log.group(1), cursor) if log else plan_talk_script(rec[2], talk.group(1)) if talk
                  else f'{rec[2]} plan read-draft {draft.group(1)}' if draft
                  else plan_spec_read_script(rec[2], spec.group(1)) if spec
                  else f'{rec[2]} plan list' + (' --all' if query.get('includeTrash') == ['1'] else '') + ('' if _auth.is_admin(user) else ' --member'))
        run = self.plan_read(rec, user, next((m.group(1) for m in (log, talk, draft, spec) if m), None), script)
        if run is None:
            return None
        if log:
            return self.json_reply(200, plan_events(run.stdout, int(cursor)), {'Cache-Control': 'no-store'})
        if talk:  # each whole line of messages.jsonl, as a log read gives its events
            return self.json_reply(200, {'messages': plan_events(run.stdout, 0)['events']}, {'Cache-Control': 'no-store'})
        return self.plan_list_reply(run.stdout, 'draft' if draft else 'spec' if spec else 'list of plans', user)

    def plan_list_reply(self, text, what, user):
        try:
            plans = json.loads(text)
        except ValueError:
            return self.reply(502, f'the host gave no {what}')
        headers = {'Cache-Control': 'no-store', 'X-Plan-Access': 'write' if _auth.is_admin(user) else 'read',
                   'X-Plan-Release': 'write' if can_release(user) else 'read'}
        try:
            headers['X-Plan-Spec-Bytes'] = str(plan_spec_max())
        except _auth.Refused as e:  # the page turns its spec changes off with this reason (offWhy() of parts/plan-spec.js)
            headers['X-Plan-Spec-Error'] = urllib.parse.quote(str(e))
        return self.json_reply(200, plans, headers)

    def plan_preview(self):
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the mockup')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
        repo, plan, run, seq = (query[k][0] if len(query.get(k, [])) == 1 else '' for k in ('repo', 'id', 'run', 'seq'))
        if ('pick' in query or not (_base.REPO.fullmatch(repo) and PLAN_ID.fullmatch(plan)
                and all(PLAN_CURSOR.fullmatch(n) and n != '0' for n in (run, seq)))):
            return self.reply(400, 'check the project, plan, run and preview number')
        rec = self.plan_record(repo)
        if rec is None:
            return
        page = self.plan_read(rec, user, plan, plan_preview_script(rec[2], rec[3], plan, run, seq, _auth.is_admin(user)))
        if page is not None:
            self.mockup_reply(page.stdout, seq=seq)

    def plan_mockup(self):
        """GET /plan/mockup?repo=<repo>&id=<id>&name=<name>&sha256=<sha256>: any logged-in user's (plan_read()), and no own_page(),
        as an iframe sends it; the version's text only while its sha256 is the one asked for (plan_mockup_script()).
        The mockup is model-written HTML: as a page it goes out only as mockup_clean() writes it; with source=1, as the
        stored text, as text/plain under nosniff, which no browser runs. Both go under PLAN_MOCKUP_CSP (no script, no
        fetch, a sandbox of its own), and the page's address goes to no other site."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the plan\'s mockup')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
        repo, plan, name, sha = ((query.get(k) or [''])[0] for k in ('repo', 'id', 'name', 'sha256'))
        source, pick = query.get('source'), query.get('pick')
        if not (_base.REPO.fullmatch(repo) and PLAN_ID.fullmatch(plan) and PLAN_ARTIFACT.fullmatch(name)
                and PLAN_SHA.fullmatch(sha) and (source is None or source == ['1'] and 'frame' not in query)
                and (pick is None or pick == ['1'] and source is None and 'frame' not in query)):
            return self.reply(400, 'check the project, plan, mockup name, sha256 and source')
        rec = self.plan_record(repo)
        if rec is None:
            return
        run = self.plan_read(rec, user, plan, plan_mockup_script(rec[2], rec[3], plan, name, sha))
        if run is None:
            return
        self.mockup_reply(run.stdout, source is not None, pick=pick is not None)

    def mockup_reply(self, text, source=False, seq=None, pick=False):
        if pick:
            nonce = secrets.token_hex(16)
            body = mockup_picker_html(mockup_clean(text, stamp=True), nonce).encode()
            csp = plan_mockup_pick_csp(nonce)
        else:
            body = (text if source else mockup_clean(text)).encode()
            csp = PLAN_MOCKUP_CSP
        self.send_response(200)
        if seq:
            self.send_header('X-Preview-Seq', seq)
        for k, v in (('Content-Type', f'text/{"plain" if source else "html"}; charset=utf-8'), ('Content-Length', str(len(body))),
                     ('Content-Security-Policy', csp), ('Permissions-Policy', 'microphone=()'),
                     ('X-Content-Type-Options', 'nosniff'),
                     ('Referrer-Policy', 'no-referrer'), ('Cache-Control', 'no-store')):
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def plans_post(self, path, delete=False):
        """Plan writes require an admin on the Board's own page."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to plan')
        if not _auth.is_admin(user):
            return self.reply(403, 'only an admin starts, stops or files a plan')
        m = PLAN_SHOT.fullmatch(path) if delete else PLAN_ACT.fullmatch(path)
        if not m and (delete or path not in ('/api/plans', '/api/plans/seed')):
            return self.send_error(404)
        act, plan = (('remove' if delete else m.group(2)), m.group(1)) if m else ('start' if path == '/api/plans' else 'seed', None)
        if (delete and not PLAN_ID.fullmatch(m.group(2))) or (plan is not None and not PLAN_ID.fullmatch(plan)):
            return self.reply(400, 'check the plan and screenshot ids')
        limits = {'edit': 16 << 20, 'repair': 16 << 20, 'start': PLAN_BODY + PLAN_SHOT_COUNT * PLAN_SHOT_BODY, 'shots': PLAN_SHOT_BODY,
                  'copy': 4096, 'move': 4096, 'delete': 4096, 'restore': 4096, 'spec-sync': 4096}
        mockup_max = None
        if act in ('seed', 'spec'):
            try:
                limits['spec'] = plan_spec_body()
            except _auth.Refused as e:
                return self.reply(e.code, str(e))
        if act == 'seed':
            mockup_max = self.plan_mockup_max()
            if mockup_max is None:
                return None
            limits['seed'] = limits['spec'] + limits['start'] + PLAN_JSON_BYTE * mockup_max
        body = self.json_body(limits.get(act, PLAN_BODY))
        if body is None:
            return None
        body = plan_review_body(act, body)
        if not plan_body_ok(act, body):
            if act in ('rename', 'copy'):
                return self.reply(400, 'Check the plan and description. Enter a name of 1 to 80 characters on one line.')
            return self.reply(400, f'Check the project, revision and fields for the plan action {act}.')
        if act in ('seed', 'spec'):
            try:
                plan_spec_check(act, body, mockup_max)
            except _auth.Refused as e:
                return self.reply(e.code, str(e))
        return self.plan_write(act, plan, body, user, m.group(2) if delete else None)

    def plan_write(self, act, plan, body, user, shot):
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, 'log in to plan')
        if not _auth.is_admin(user):  # made a member while the body was on its way: a trusted device still lets them in
            return self.reply(403, 'only an admin starts, stops or files a plan')
        if shot:
            body['shotId'] = shot
        if act == 'file' and body.get('queue') is True and not can_release(user):
            return self.reply(403, 'you do not have permission to release an issue')
        if act in PLAN_SPEC_ACTS:
            return self.plan_spec_act(act, plan, body, user)
        return self.plan_act(act, plan, body, user)

    def plan_seed(self, rec, body):
        """The plan made from a checked seed body on rec's host: {plan, repo, url} with its rev, or with a launch its run.
        None when the reply has been sent."""
        given = ''.join(f + '\n' for f in plan_seed_files(body)) + body['spec']['markdown']
        run = self.plan_host(rec[0], rec[1], plan_seed_script(rec[2], body, rec[3]), PLAN_LAUNCH_LIMIT, given)
        if run is None:
            return None
        got = plan_id_number(run.stdout)
        if got is None:
            return self.reply(502, 'the host gave no plan id and number')
        return {'plan': got[0], 'run' if 'launch' in body else 'rev': got[1], 'repo': body['repo'], 'url': plan_url(body['repo'], got[0])}

    def plan_spec_put(self, rec, plan, rev, spec):
        """The checked spec saved on the plan at revision rev: {plan, rev, changed, message}. None when the reply has been sent."""
        run = self.plan_host(rec[0], rec[1], f'{rec[2]} plan spec {plan} --rev {rev}{plan_spec_args(spec)} -', PLAN_READ_LIMIT, spec['markdown'])
        if run is None:
            return None
        said = PLAN_SPEC_SAID.fullmatch(run.stdout.strip())
        if said is None:
            return self.reply(502, 'the host did not say whether the spec changed')
        return {'plan': plan, 'rev': int(said.group(2)), 'changed': said.group(1) != 'unchanged', 'message': said.group(0)}

    def plan_spec_sync(self, rec, plan, rev, user):
        """plan_spec_put() of the plan's spec, its text read again from its source file. None when the reply has been sent."""
        run = self.plan_host(rec[0], rec[1], plan_spec_read_script(rec[2], plan), PLAN_READ_LIMIT)
        if run is None:
            return None
        try:
            saved = json.loads(run.stdout)
            spec = {k: saved[k] for k in ('name', 'sourcePath', 'sourceSessionId')}
        except (KeyError, TypeError, ValueError):
            return self.reply(502, 'the host gave no spec')
        try:
            return _term_plan.term_plan_sync(self, user, spec, lambda text: self.plan_spec_put(rec, plan, rev, {**spec, 'markdown': text}))
        except _auth.Refused as e:
            return self.reply(e.code, str(e))

    def plan_spec_act(self, act, plan, body, user):
        rec = self.plan_record(body['repo'])
        if rec is None:
            return None
        print(f'dashboard: plan {act} {plan or "new"} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        code = 200 if act != 'seed' else 202 if 'launch' in body else 201
        got = (self.plan_seed(rec, body) if act == 'seed' else self.plan_spec_put(rec, plan, body['rev'], body['spec']) if act == 'spec'
               else self.plan_spec_sync(rec, plan, body['rev'], user))
        return None if got is None else self.json_reply(code, got, {'Cache-Control': 'no-store'})

    def plan_file_queued(self, rec, plan, body, user):
        """Whether a plan-file call queues issues, or None once a refusal or host error was sent."""
        if body.get('queue') is True:
            return True
        check = self.plan_host(rec[0], rec[1], plan_file_queue_script(rec[2], rec[3], plan), PLAN_READ_LIMIT)
        if check is None:
            return None
        queued = check.stdout.strip() == 'queued'
        if queued and not can_release(user):
            self.reply(403, 'you do not have permission to release an issue')
            return None
        return queued

    def plan_act(self, act, plan, body, user):
        """The checked act run on the host: a launch's (a start's, a step's, a draft's or a resume's) 202 {plan, run,
        runId}; a review's 202 with its round when known; a stop's, a preflight's, a decision's or a filing's 200
        with the host's answer."""
        rec = self.plan_record(body['repo'])
        if rec is None:
            return None
        queued_filing = self.plan_file_queued(rec, plan, body, user) if act == 'file' else False
        if queued_filing is None:
            return None
        print(f'dashboard: plan {act} {plan or "new"} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        given = body.get('message', body.get('reason', body.get('name')))
        if act == 'shots' or body.get('shots'):
            shots = [body] if act == 'shots' else body['shots']
            given = ''.join(shot['data'] + '\n' for shot in shots) + body.get('message', '')
        if act in ('edit', 'repair'):
            # The host checks the repair selection against the saved draft under the plan lock.
            given = json.dumps({k: v for k, v in body.items() if k not in ('repo', 'rev')},
                               separators=(',', ':'), ensure_ascii=act == 'repair')
        limit = PLAN_REVIEW_STOP_LIMIT if act == 'stop' and 'round' in body else PLAN_LIMITS[act]
        run = self.plan_host(rec[0], rec[1], plan_script(act, rec[2], plan, body, rec[3]), limit, given)
        if run is None:
            return None
        if act == 'copy' and not PLAN_ID.fullmatch(run.stdout.strip()):
            return self.reply(502, 'the host gave no copy id')
        if act in PLAN_ANSWERS:
            return self.plan_answer(act, plan, body, user, run.stdout.strip() or 'done', queued=queued_filing)
        if act == 'review':
            return self.reply(202, run.stdout.strip() or 'started')
        got = plan_id_number(run.stdout)
        if got is None:
            return self.reply(502, 'the host gave no plan id and run')
        return self.json_reply(202, {'plan': got[0], 'run': got[1], 'runId': f'{got[0]}.{got[1]}'})

    def plan_answer(self, act, plan, body, user, out, queued=False):
        if act == 'file' and (queued or body.get('queue') is True):
            said = (out.splitlines() or ['done'])[-1]
            try:
                _control.log_ruling(f'Board plan: file {plan} --queue', said, user)
            except OSError:
                return self.reply(500, f'{said}; ruling NOT logged')
        return self.reply(200, out)
