# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the planner's routes, `conveyor.sh plan` (commands/plan.sh) of one record of conveyor/host.json, run on the Conveyor host
# over ssh, or here on one machine. Handler (dashboard_server_handler.py) takes them from Plans. Every route needs a
# login (401 with none). A POST or DELETE is taken from the Board's own page only (own_page(), 403), and only from an admin (403
# for a member): each starts a model's run or a review, stops one, stores a pick, records a finding's disposition or files cards. A GET (the list, a run's log by its cursor, the
# saved talk, a mockup) is any logged-in user's, and needs no own_page(): a browser sends it with no JSON type.
#   GET  /api/plans?repo=<repo>[&includeTrash=1]         the plans, newest first (`plan list`)
#   GET  /api/plans/<id>/log?repo=<repo>&cursor=<n>      the plan's events after its first n lines (events.jsonl)
#   GET  /api/plans/<id>/talk?repo=<repo>                the plan's saved talk, {messages} (messages.jsonl)
#   POST /api/plans {repo, cli, model, effort, message[, usd, issue, shots]}   `plan start`, the message on stdin
#   POST /api/plans/<id>/step {repo, rev, message[, seat]}  `plan step [--cli --model --effort] --rev <rev> -`
#   GET  /api/plans/issues?repo=<repo>                   open GitHub issues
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
#                                                        [--decided <decided>]`, the reason on stdin
#   POST /api/plans/<id>/pick {repo, decision, option, rev}   `plan pick <id> <decision> <option> --rev <rev>`
#   POST /api/plans/<id>/budget {repo, rev, usd}                 `plan budget <id> <usd> --rev <rev>`
#   POST /api/plans/<id>/{archive,unarchive,purge,update-issue} {repo, rev}
#   POST /api/plans/<id>/shots {repo, name, data}        one screenshot, data in base64. A start takes a list of these without repo.
#   GET /api/plans/<id>/shots/<shotId>?repo=<repo>       DELETE takes {repo}
#   GET  /plan/mockup?repo=<repo>&id=<id>&name=<name>&sha256=<sha256>
#                                                        the plan's mockup <name> (`plan artifact <id> mockup`) while
#                                                        its sha256 is <sha256>, for the page's iframe: rewritten by
#                                                        mockup_clean(), with PLAN_MOCKUP_CSP; &source=1 gives plain text
# A start, step, draft or resume starts the run in the background on the host and returns: the reply is 202 {plan, run,
# runId} once the host has the run, within PLAN_LAUNCH_LIMIT, before the handler's own timeout. The page then reads
# the run's output by its log route, from the cursor each reply gives.
import base64
import html  # the mockup's text and attribute values escaped again (mockup_clean())
import html.parser
import json
import re
import shlex
import subprocess
import sys
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_ssh as _ssh

PLAN_ID = re.compile(r'[0-9a-f]{12}')  # a plan's id, as planok() (lib/planrun.sh) takes it
PLAN_CURSOR = re.compile(r'0|[1-9][0-9]{0,8}')  # the count of events.jsonl lines the page has read
PLAN_USD = re.compile(r'[0-9]{1,6}(\.[0-9]{1,6})?')  # a plan's cap in dollars, as planstart() and planbudget() take it
PLAN_LOG = re.compile(r'/api/plans/([^/]*)/log')
PLAN_DRAFT = re.compile(r'/api/plans/([^/]*)/draft')
PLAN_TALK = re.compile(r'/api/plans/([^/]*)/talk')
PLAN_ACT = re.compile(r'/api/plans/([^/]*)/(step|shots|archive|unarchive|purge|update-issue|draft|edit|resume|stop|preflight|file|review|decide|rename|copy|move|delete|restore|pick|budget)')
PLAN_SHOT = re.compile(r'/api/plans/([^/]*)/shots/([^/]*)')
PLAN_LAUNCH_LIMIT = 20  # seconds a start, step, draft, resume or review may take on the host: under the handler's timeout of 30
PLAN_REVIEW_WAIT = 75  # the most checks, 0.2 s apart, a review's launch makes for its round: 15 s, under PLAN_LAUNCH_LIMIT
PLAN_LENS = re.compile(r'[a-z][a-z0-9-]{0,31}')  # a reviewer's lens, as prvseats() (lib/planreview.sh) takes it
PLAN_FINDING = re.compile(r'F[1-9][0-9]{0,5}')  # a finding's id, as prvreview() names it
PLAN_ROUND_MAX = 999999  # the highest review round `plan decide --round` takes, and its highest --decided (prvdecide())
PLAN_READ_LIMIT = 20  # seconds a list or a log read may take
PLAN_STOP_LIMIT = 60  # a stop ends the run's CLI and drops its worktree
PLAN_PREFLIGHT_LIMIT = 120  # a preflight checks each issue of the batch and reads gh's repository
PLAN_FILE_LIMIT = 300  # a filing makes each issue of the plan on GitHub
PLAN_LOG_LINES = 200  # the most events one log read gives; the page reads on from the cursor it is given
PLAN_ARTIFACT = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,63}')  # an artifact's name, as prvartifact() (lib/planreview.sh) takes it
PLAN_SHA = re.compile(r'[0-9a-f]{64}')  # a mockup version's sha256, as planmockups() (lib/planrun.sh) gives it
PLAN_MOCKUP_CSP = ("default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; script-src 'none'; "
                   "connect-src 'none'; form-action 'none'; object-src 'none'; frame-ancestors 'self'; sandbox")
PLAN_MESSAGE_MAX = 20000  # the most characters of one message to the planner
# The most bytes of a POST's body read: each character of a message up to 12 bytes as JSON writes it (4 of UTF-8, a
# control character's \u001f escape, or a character out of the BMP as an escaped surrogate pair, 😀, as
# Python's default json.dumps writes it), and room for the rest of the body.
PLAN_BODY = 12 * PLAN_MESSAGE_MAX + 4096
PLAN_SHOT_MAX = 5 << 20
PLAN_SHOT_COUNT = 8
PLAN_SHOT_BODY = 4 * ((PLAN_SHOT_MAX + 2) // 3) + 4096
PLAN_CHANGES = ('archive', 'unarchive', 'purge', 'update-issue')
PLAN_KEYS = {'start': ({'repo', 'cli', 'model', 'effort', 'message'}, {'usd', 'issue', 'shots'}), 'step': ({'repo', 'rev', 'message'}, {'seat'}),
             'resume': ({'repo', 'rev'}, {'seat'}), 'stop': ({'repo', 'rev'}, {'run', 'round'}),
             'draft': ({'repo', 'rev'}, {'message', 'seat'}), 'preflight': ({'repo', 'rev'}, set()),
             'file': ({'repo', 'rev'}, {'journalSha', 'at', 'resolution', 'url', 'queue'}),
             'review': ({'repo', 'rev', 'seats'}, {'judge'}), 'decide': ({'repo', 'finding', 'how', 'round'}, {'reason', 'decided'}),
             'delete': ({'repo', 'rev'}, set()), 'restore': ({'repo', 'rev'}, set()),
             'rename': ({'repo', 'rev', 'name'}, {'description'}),
             'edit': ({'repo', 'rev', 'markdown', 'issues'}, set()),
             'copy': ({'repo', 'rev', 'name'}, set()),
             'move': ({'repo', 'to', 'rev'}, set()),
             'pick': ({'repo', 'decision', 'option', 'rev'}, set()),
             'budget': ({'repo', 'rev', 'usd'}, set()),
             **{act: ({'repo', 'rev'}, set()) for act in PLAN_CHANGES},
             'shots': ({'repo', 'name', 'data'}, set()), 'remove': ({'repo'}, set())}
PLAN_REV_MAX = 999999999  # the largest planRev `plan <act> --rev` takes (plancmd(), lib/planrun.sh)
PLAN_LIMITS = {'start': PLAN_LAUNCH_LIMIT, 'step': PLAN_LAUNCH_LIMIT, 'resume': PLAN_LAUNCH_LIMIT,
               'edit': PLAN_PREFLIGHT_LIMIT, 'draft': PLAN_LAUNCH_LIMIT, 'stop': PLAN_STOP_LIMIT, 'preflight': PLAN_PREFLIGHT_LIMIT, 'file': PLAN_FILE_LIMIT, 'review': PLAN_LAUNCH_LIMIT,
               'decide': PLAN_READ_LIMIT, 'rename': PLAN_READ_LIMIT, 'copy': PLAN_READ_LIMIT, 'move': PLAN_READ_LIMIT, 'delete': PLAN_READ_LIMIT, 'restore': PLAN_READ_LIMIT,
               'pick': PLAN_READ_LIMIT, 'budget': PLAN_READ_LIMIT, 'shots': PLAN_READ_LIMIT, 'remove': PLAN_READ_LIMIT, **dict.fromkeys(PLAN_CHANGES, PLAN_READ_LIMIT)}
PLAN_ANSWERS = ('edit', 'stop', 'preflight', 'file', 'decide', 'rename', 'copy', 'move', 'delete', 'restore', 'pick', 'budget', 'shots', 'remove', *PLAN_CHANGES)  # the acts whose reply is the host's answer, with no run started
PLAN_REVIEW_LENS = 'general'  # the lens of the one seat of a review of the {repo, rev, reviewer, judge} form (plan_review_body())
PLAN_RUN_MAX = 999999999  # the most a run's number may be, as plancmd() (lib/planrun.sh) takes a stop's run


def plan_message_ok(x):
    return isinstance(x, str) and 1 <= len(x) <= PLAN_MESSAGE_MAX and not x.isspace() and '\x00' not in x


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
            and re.fullmatch(r'https://[\w.-]+(?::[0-9]+)?/[\w.-]+/[\w.-]+/issues/[1-9][0-9]*', url, re.ASCII) is not None)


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


def plan_body_ok(act, body):
    """Whether body is the JSON object act takes (PLAN_KEYS): each key it needs, no other, each value of its shape. A
    review's count of seats is the host's to check (prvseats()): the cap is its PRVSEATS."""
    if (not plan_keys_ok(act, body) or (act == 'edit' and not plan_edit_ok(body))
            or (act == 'file' and not plan_file_ok(body))
            or (act == 'budget' and not plan_usd_ok(body['usd']))):
        return False
    if act == 'shots':
        return plan_shot_ok({'name': body['name'], 'data': body['data']})
    if act in ('rename', 'copy'):
        name = body['name']
        desc = body.get('description', '')
        return (isinstance(desc, str) and not re.search(r'[\x00\ud800-\udfff]', desc)
                and isinstance(name, str) and not re.search(r'[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]', name)
                and 1 <= len(name.strip()) <= 80)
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
        f, how, why, n, k = body['finding'], body['how'], body.get('reason'), body['round'], body.get('decided', 0)
        return (isinstance(f, str) and PLAN_FINDING.fullmatch(f) is not None and how in ('accept', 'defer', 'decline', 'open')
                and type(n) is int and 1 <= n <= PLAN_ROUND_MAX and type(k) is int and 0 <= k <= PLAN_ROUND_MAX
                and (why is None if how != 'decline' else plan_message_ok(why)))
    if act == 'pick':  # a decision's saved name, and an option or the engine's clear command
        d = body['decision']
        return isinstance(d, str) and PLAN_ARTIFACT.fullmatch(d) is not None and body['option'] in (*'ABCDEFGH', 'none')
    return act != 'start' or plan_start_ok(body)


def plan_usd_ok(usd):
    return type(usd) in (int, float) and not isinstance(usd, bool) and usd > 0 and PLAN_USD.fullmatch(str(usd)) is not None


def plan_start_ok(body):
    shots = body.get('shots', [])
    if not isinstance(shots, list) or len(shots) > PLAN_SHOT_COUNT or not all(map(plan_shot_ok, shots)):
        return False
    if 'issue' in body and not (type(body['issue']) is int and 0 < body['issue'] < 10**10):
        return False
    usd, cli, model, effort = body.get('usd', 1), body['cli'], body['model'], body['effort']
    return (all(isinstance(x, str) for x in (cli, model, effort)) and cli in _base.SEAT_CLIS and _base.MODEL.fullmatch(model) is not None
            and effort in _base.EFFORTS and plan_usd_ok(usd))


def plan_rev_args(act, body):
    rev = f'--rev {int(body["rev"])}'
    if act == 'file':
        if 'resolution' in body:
            answer = f'--found {shlex.quote(body["url"])}' if body['resolution'] == 'found' else '--not-filed'
            rev = f'{rev} --journal-sha {body["journalSha"]} --at {body["at"]} {answer}'
        if body.get('queue') is True:
            rev += ' --queue'
        return rev
    return rev + (' -' if act in ('edit', 'rename', 'copy') else '')


def plan_upload_script(act, conv, plan, body):
    q = shlex.quote
    shots = [body] if act == 'shots' else body.get('shots', [])
    prep = ''
    if shots:
        # Keep image bytes off argv and stage them on the host, including over SSH.
        unpack = """import base64, pathlib, sys
for i in range(int(sys.argv[2])):
    (pathlib.Path(sys.argv[1]) / str(i)).write_bytes(base64.b64decode(sys.stdin.buffer.readline()))
(pathlib.Path(sys.argv[1]) / 'message').write_bytes(sys.stdin.buffer.read())
"""
        prep = ('t=$(mktemp -d) || exit 1; trap \'rm -rf "$t"\' EXIT; '
                f'python3 -c {q(unpack)} "$t" {len(shots)} || exit 1; ')
    if act == 'shots':
        return prep + f'{conv} plan shots add {plan} {q(body["name"])} "$t/0"'
    args = f' --usd {q(str(body["usd"]))}' if 'usd' in body else ''
    if 'issue' in body:
        args += f' --issue {body["issue"]}'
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
    if act in ('preflight', 'file', 'edit', 'rename', 'copy', 'delete', 'restore', *PLAN_CHANGES):  # on the planRev the owner confirmed
        desc = f' --description {q(body["description"])}' if 'description' in body else ''
        return f'{conv} plan {act} {q(plan)} {plan_rev_args(act, body)}{desc}'
    if act == 'decide':
        # The reason file `-` only with a reason to give on stdin: a null reason of an accept or a defer has none, and
        # `plan decide` read stdin the server never gave it.
        return (f'{conv} plan decide {q(plan)} {q(body["finding"])} {q(body["how"])}{" -" if body.get("reason") is not None else ""} --round {body["round"]}'
                + (f' --decided {body["decided"]}' if 'decided' in body else ''))
    if act == 'remove':
        return f'{conv} plan shots remove {plan} {body["shotId"]}'
    if act == 'pick':
        return f'{conv} plan pick {q(plan)} {q(body["decision"])} {q(body["option"])} --rev {int(body["rev"])}'
    if act == 'budget':
        return f'{conv} plan budget {q(plan)} {q(str(body["usd"]))} --rev {int(body["rev"])}'
    if act == 'review':
        return plan_review_script(conv, plan, body, main)
    return plan_launch_script(act, conv, plan, body, main)


def plan_launch_script(act, conv, plan, body, main):
    q = shlex.quote
    if act in ('start', 'shots'):
        head = plan_upload_script(act, conv, plan, body)
        if act == 'shots':
            return head
    else:
        arg = f' --rev {int(body["rev"])}'
        if 'seat' in body:
            arg = f' --cli {q(body["seat"]["cli"])} --model {q(body["seat"]["model"])} --effort {q(body["seat"]["effort"])}{arg}'
        if 'message' in body:
            arg += ' -'
        head = f'{conv} plan {act} {q(plan)}{arg} || exit; id={q(plan)}'
    return (_base.portable_path(main) + head + f'; [[ $id =~ ^[0-9a-f]{{12}}$ ]] || {{ echo "the host gave no plan id" >&2; exit 1; }}; '
            f'd=$({conv} state-dir) && printf "%s\\n" "$id" && jq -r .run "$d/plans/$id/plan.json"')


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


def plan_dir_script(conv, plan):
    """The start of the host's command for a read of one plan's files: p set to the plan's folder. Exit 4 when the
    record has no such plan."""
    p = shlex.quote(plan)
    return (f'd=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; '
            f'p="$d/plans/"{p}; [ -f "$p/plan.json" ] || {{ echo "conveyor: no plan "{p}" on this host" >&2; exit 4; }}; ')


def plan_log_script(conv, plan, cursor):
    """The host's command for a log read: the lines of the plan's events.jsonl after its first cursor lines, at most
    PLAN_LOG_LINES; none while it has no events. Exit 4 when the record has no such plan."""
    return (plan_dir_script(conv, plan)
            + f'[ ! -f "$p/events.jsonl" ] || tail -n +{int(cursor) + 1} "$p/events.jsonl" | head -n {PLAN_LOG_LINES}')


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


def plan_mockup_limit(conv, main):
    j = shlex.quote(main + '/conveyor/lib/mockup-max.json')
    return (f'{_base.portable_path(main)}'
            f'j={j}; '
            'max=$(jq -ces \'select(length == 1) | .[0] | select(type == "object" and keys == ["bytes"] and '
            '(.bytes | type == "number" and floor == . and . > 0 and isfinite and . <= 9007199254740991)) | .bytes\' "$j" 2>/dev/null) '
            '|| { echo "$j: expected JSON object {\\"bytes\\": <positive integer>}" >&2; exit 1; }; '
            f'd=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; ')


def plan_preview_script(conv, main, plan, run, seq):
    # plan list reads the descriptor once, only for the live mockup. Read the page once even across a rename.
    return plan_mockup_limit(conv, main) + (
        f'p="$d/plans/{plan}"; f="$p/runs/{run}.preview"; '
        'for a in "$d/plans" "$p" "$p/runs" "$f.json" "$f.html"; do [[ ! -L $a ]] || exit 4; done; '
        '[[ -f $f.json && -f $f.html ]] || exit 4; '
        f'list=$({conv} plan list) || exit 1; '
        f"""v=$(jq -ce '[.[] | select(.id == "{plan}") | .live | select(.kind == "mockup" and .alive == true
            and .run == {run}) | .preview] | select(length == 1) | .[0] // empty' <<<"$list") || exit 4; """
        f"""jq -e '.seq == {seq} and .bytes > 0 and .bytes <= '"$max" <<<"$v" >/dev/null || exit 1; """
        't=$(mktemp) || exit 1; trap \'rm -f "$t"\' EXIT; '
        'head -c "$((max+1))" "$f.html" > "$t" && h=$(p_sha256 < "$t") || exit 1; '
        """jq -e --arg h "$h" --argjson n "$(($(wc -c < "$t")))" '.sha256 == $h and .bytes == $n' """
        '<<<"$v" >/dev/null || exit 1; cat "$t"')


def plan_mockup_script(conv, main, plan, name, sha):
    """The host's command for a mockup read: the file artifacts/mockup/<name> of the plan, only when it is a file and
    no link, in a folder under the state folder's plans/, and at most MOCKUP_MAX bytes, the limit by which
    `conveyor.sh mockup` stores an issue's mockup (a plan's mockup is not held to it as it is stored, so the Board
    holds it to it here): read from main's shared conveyor/lib/mockup-max.json, as mockup-diff.mjs's limitOf() reads
    it; missing or invalid JSON is refused. Exit 4 when there is no such mockup. The file is read once, to a temp file, and given only
    when its sha256 (p_sha256(), as planmockups() in lib/planrun.sh names a version) is sha: the Mockup lab keys its
    pins by that digest, so a version saved again under the same name is refused, never shown under the old pins."""
    p, n = shlex.quote(plan), shlex.quote(name)
    return plan_mockup_limit(conv, main) + (
            f'f="$d/plans/"{p}"/artifacts/mockup/"{n}; '
            'r=$(cd "$d/plans" 2>/dev/null && pwd -P) && a=$(cd "${f%/*}" 2>/dev/null && pwd -P) '
            '&& [[ $a == "$r"/* ]] && [ -f "$f" ] && [ ! -L "$f" ] '
            f'|| {{ echo "conveyor: plan "{p}" has no mockup "{n}" on this host" >&2; exit 4; }}; '
            '[ "$(($(wc -c < "$f")))" -le "$max" ] || { echo "the mockup is over $max bytes" >&2; exit 1; }; '
            't=$(mktemp) || exit 1; trap \'rm -f "$t"\' EXIT; head -c "$max" "$f" > "$t" && h=$(p_sha256 < "$t") || exit 1; '
            f'[ "$h" = {shlex.quote(sha)} ] || {{ echo "conveyor: mockup "{n}" of plan "{p}" was saved again; '
            'read the plan again to see it" >&2; exit 1; }; cat "$t"')


# The mockup's HTML is parsed and written out again (mockup_clean()), so only what these lists name reaches the page:
# a tag of no list is left out with its text kept; a tag of MOCKUP_DROP is left out with all it holds.
MOCKUP_VOID = {'br', 'hr', 'img', 'input', 'col', 'wbr'}
MOCKUP_TAGS = MOCKUP_VOID | {
    'html', 'head', 'body', 'title', 'main', 'header', 'footer', 'nav', 'section', 'article', 'aside', 'div', 'span', 'p',
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'li', 'dl', 'dt', 'dd', 'table', 'thead', 'tbody', 'tfoot', 'tr', 'th',
    'td', 'caption', 'colgroup', 'pre', 'code', 'kbd', 'samp', 'var', 'blockquote', 'figure', 'figcaption', 'em', 'strong',
    'b', 'i', 'u', 's', 'small', 'sub', 'sup', 'mark', 'abbr', 'time', 'a', 'button', 'label', 'select', 'option',
    'optgroup', 'textarea', 'fieldset', 'legend', 'details', 'summary', 'progress', 'meter'}
MOCKUP_DROP = {'script', 'iframe', 'object', 'embed', 'noscript', 'noembed', 'noframes', 'template', 'svg', 'math',
               'frameset', 'applet', 'xmp', 'plaintext'}
MOCKUP_DROP_VOID = {'embed'}  # a tag of MOCKUP_DROP with no end tag: it holds nothing, so only the tag is left out
MOCKUP_ATTRS = {'class', 'id', 'title', 'lang', 'dir', 'style', 'role', 'hidden'}  # on any tag, with aria-* and data-*
MOCKUP_TAG_ATTRS = {
    'a': {'href'}, 'img': {'src', 'alt', 'width', 'height'}, 'td': {'colspan', 'rowspan'}, 'th': {'colspan', 'rowspan', 'scope'},
    'col': {'span'}, 'colgroup': {'span'}, 'ol': {'start', 'reversed'}, 'label': {'for'}, 'button': {'type', 'disabled'},
    'input': {'type', 'value', 'placeholder', 'checked', 'disabled', 'readonly', 'name'}, 'select': {'disabled', 'multiple'},
    'option': {'value', 'selected', 'disabled'}, 'optgroup': {'label', 'disabled'}, 'details': {'open'},
    'textarea': {'rows', 'cols', 'placeholder', 'disabled', 'readonly'}, 'time': {'datetime'},
    'progress': {'value', 'max'}, 'meter': {'value', 'min', 'max', 'low', 'high', 'optimum'}}
MOCKUP_DATA_IMAGE = re.compile(r'\s*data:image/(png|gif|jpeg|webp);base64,[A-Za-z0-9+/=\s]*')  # the one URL an image keeps
MOCKUP_CSS_AT = {'media', 'supports', 'keyframes', '-webkit-keyframes', 'layer', 'container'}  # the at-rules kept
MOCKUP_CSS_FUNCS = {  # the CSS functions kept, with url() of a data image; any other one drops its declaration
    '', 'rgb', 'rgba', 'hsl', 'hsla', 'hwb', 'lab', 'lch', 'oklab', 'oklch', 'color-mix', 'calc', 'var', 'min', 'max',
    'clamp', 'linear-gradient', 'radial-gradient', 'conic-gradient', 'repeating-linear-gradient',
    'repeating-radial-gradient', 'repeating-conic-gradient', 'translate', 'translatex', 'translatey', 'translate3d',
    'rotate', 'rotatex', 'rotatey', 'rotatez', 'scale', 'scalex', 'scaley', 'skew', 'skewx', 'skewy', 'matrix',
    'perspective', 'cubic-bezier', 'steps', 'minmax', 'repeat', 'fit-content', 'blur', 'brightness', 'contrast',
    'drop-shadow', 'grayscale', 'hue-rotate', 'invert', 'opacity', 'saturate', 'sepia', 'counter', 'counters', 'attr',
    'not', 'is', 'where', 'has', 'nth-child', 'nth-last-child', 'nth-of-type', 'nth-last-of-type', 'lang', 'dir'}
# A CSS text's tokens: a comment (written out as /**/), one with no end (it and all after it left out), a string, a string with
# no end, { } ;, a url() with no quotes, a url( before a quoted one, other text up to the next of these, a lone /.
MOCKUP_CSS_STRING = r'''"(?:[^"\n\\]|\\[^\n])*"|'(?:[^'\n\\]|\\[^\n])*\''''
MOCKUP_CSS_TOKEN = re.compile(rf'''/\*.*?\*/|/\*.*|{MOCKUP_CSS_STRING}|["'][^\n]*|[{{}};]'''
                              r'''|(?i:url)\(\s*[^)"'\s]*\s*\)|(?i:url)\(|(?:(?!(?i:url)\()[^{};"'/])+|/''', re.DOTALL)


def mockup_css_tokens(css):
    """css's tokens. A comment is written out again as an empty one, /**/: the browser then parts the tokens on each
    side just as the first one did (`url/**/(` is no url(, and `.card/**/.active` no descendant selector). A string's
    < is written \\3c, so no string ends the <style> early."""
    out = []
    for m in MOCKUP_CSS_TOKEN.finditer(css):
        t = m.group()
        if t.startswith('/*'):
            if not t.endswith('*/') or len(t) < 4:
                break  # a comment with no end: the browser reads all after it as the comment
            out.append('/**/')
            continue
        out.append(t.replace('<', '\\3c ') if t[0] in '"\'' else t)
    return out


def mockup_css_ok(toks):
    """Whether these tokens (a declaration, or a rule's prelude) load nothing and a browser reads them as they are read
    here: each string ended on its line, no backslash outside a string (it can spell any name), each ( and [ closed,
    each function of MOCKUP_CSS_FUNCS, and each url() a data image."""
    depth = {'(': 0, '[': 0}
    for i, t in enumerate(toks):
        if t[0] in '"\'':
            if not re.fullmatch(MOCKUP_CSS_STRING, t):
                return False
        elif t[:4].lower() == 'url(':
            url = t[4:-1] if t.endswith(')') and len(t) > 4 else mockup_css_quoted(toks, i)
            if url is None or '\\' in url or not MOCKUP_DATA_IMAGE.fullmatch(url):
                return False
            depth['('] += not t.endswith(')')  # a quoted url's ) is in the text after its string
        elif '\\' in t or any(f.lower() not in MOCKUP_CSS_FUNCS for f in re.findall(r'([-\w]*)\(', t)):
            return False
        else:
            for c in t:
                if c in '([)]':
                    depth['(' if c in '()' else '['] += 1 if c in '([' else -1
                    if min(depth.values()) < 0:
                        return False
    return not any(depth.values()) and not mockup_css_split(toks)


def mockup_css_split(toks):
    """Whether a comment (a /**/ token) stands between a name and a (, as in url/**/(: no function in the browser, and
    no valid CSS, so its declaration or rule is left out with the URL it may hold."""
    return any(t == '/**/' and re.search(r'[-\w]$', toks[i - 1]) and toks[i + 1].lstrip().startswith('(')
               for i, t in enumerate(toks[1:-1], 1))


def mockup_css_quoted(toks, i):
    """The text of the string just after the url( at toks[i], or None when no string ended on its line is there."""
    if i + 1 < len(toks) and re.fullmatch(MOCKUP_CSS_STRING, toks[i + 1]):
        return toks[i + 1][1:-1]
    return None


def mockup_css_block(toks, i):
    """The declarations from toks[i] to the } that ends them (or the end): (the ones kept, joined by ;, the index after
    the }). A declaration is kept when it is a name, a colon and a value mockup_css_ok() takes; one that holds a block
    is left out with the block."""
    kept, decl = [], []
    while i < len(toks) and toks[i] != '}':
        t = toks[i]
        i += 1
        if t == '{':
            i, decl = mockup_css_skip(toks, i), [None]  # a nested rule: left out, and the declaration it is in
            continue
        if t != ';':
            decl.append(t)
            continue
        kept.append(decl)
        decl = []
    kept.append(decl)
    out = []
    for d in kept:
        d = mockup_css_lead(d)
        if None in d or not d:
            continue
        text = ''.join(d).strip()
        if re.match(r'(--[-\w]+|-?[A-Za-z][-A-Za-z0-9]*)\s*:', text) and mockup_css_ok(d):
            out.append(text)
    return ';'.join(out), i + 1


def mockup_css_lead(toks):
    """toks without the comments (/**/) and blanks at their start, so the checks anchored at the start read the name
    the browser reads: /**/@page is the at-rule @page, and /**/padding:1rem the declaration padding."""
    i = 0
    while i < len(toks) and toks[i] is not None and (toks[i] == '/**/' or not toks[i].strip()):
        i += 1
    return toks[i:]


def mockup_css_skip(toks, i):
    """The index after the } that closes the block whose { is just before toks[i]."""
    depth = 1
    while i < len(toks) and depth:
        depth += {'{': 1, '}': -1}.get(toks[i], 0)
        i += 1
    return i


def mockup_css_rules(toks, i, out, depth):
    """The rules from toks[i] to the } that ends them (depth > 0) or the end; each one kept appended to out. Returns
    the index after the }. A rule is kept when its prelude passes mockup_css_ok(); an at-rule only of MOCKUP_CSS_AT
    and with a block (an @import, @font-face or @charset is left out)."""
    while i < len(toks):
        if toks[i] in (';', '}'):
            i += 1
            if toks[i - 1] == '}' and depth:
                return i
            continue
        j = i
        while j < len(toks) and toks[j] not in ('{', ';', '}'):
            j += 1
        pre = mockup_css_lead(toks[i:j])
        if j == len(toks) or toks[j] != '{':
            i = j  # a statement (@import "x";) or text with no block: left out
            continue
        text = ''.join(pre).strip()
        at = re.match(r'@([-A-Za-z]+)', text)
        if not mockup_css_ok(pre) or text.startswith('@') and (not at or at.group(1).lower() not in MOCKUP_CSS_AT or depth > 8):
            i = mockup_css_skip(toks, j + 1)
        elif at:
            inner = []
            i = mockup_css_rules(toks, j + 1, inner, depth + 1)
            out.append(f'{text}{{{"".join(inner)}}}')
        else:
            decls, i = mockup_css_block(toks, j + 1)
            out.append(f'{text}{{{decls}}}')
    return i


def mockup_css(css, decls=False):
    """css written out again with only what mockup_css_ok() takes: a style sheet, or the declarations of a style
    attribute (decls). A < outside a string is kept (`@media (width < 600px)`), but never just before a /: no text
    ends the <style> early."""
    toks = mockup_css_tokens(css)
    if decls:
        text = mockup_css_block(toks, 0)[0]
    else:
        out = []
        mockup_css_rules(toks, 0, out, 0)
        text = '\n'.join(out)
    return text.replace('</', '< /')


class MockupClean(html.parser.HTMLParser):
    """The HTML parsed and written out again (out): only the tags of MOCKUP_TAGS and the attributes of MOCKUP_ATTRS,
    MOCKUP_TAG_ATTRS, aria-* and data-*; an href only to a #place on the page, an img src only a data image, CSS by
    mockup_css(); text and values escaped, each tag closed. No comment, no tag of MOCKUP_DROP and nothing in one."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.open, self.skip, self.css = [], [], None, None

    def handle_decl(self, decl):
        if decl.lower().startswith('doctype') and not self.out:
            self.out.append('<!DOCTYPE html>')

    def handle_starttag(self, tag, attrs):
        if self.skip:
            self.skip[1] += tag == self.skip[0]
            return
        if tag in MOCKUP_DROP:
            if tag not in MOCKUP_DROP_VOID:
                self.skip = [tag, 1]
        elif tag == 'style':
            self.css = []
        elif tag in MOCKUP_TAGS:
            self.out.append(f'<{tag}{mockup_attrs(tag, attrs)}>')
            if tag not in MOCKUP_VOID:
                self.open.append(tag)

    def handle_startendtag(self, tag, attrs):
        if tag in MOCKUP_DROP or tag == 'style':
            return
        self.handle_starttag(tag, attrs)
        if tag not in MOCKUP_VOID:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if self.skip:
            self.skip[1] -= tag == self.skip[0]
            if not self.skip[1]:
                self.skip = None
        elif tag == 'style' and self.css is not None:
            self.out.append(f'<style>{mockup_css("".join(self.css))}</style>')
            self.css = None
        elif tag in self.open:
            while self.open:
                t = self.open.pop()
                self.out.append(f'</{t}>')
                if t == tag:
                    break

    def handle_data(self, data):
        if self.skip:
            return
        if self.css is not None:
            self.css.append(data)
        else:
            self.out.append(html.escape(data, quote=False))


def mockup_attrs(tag, attrs):
    """The attributes of tag kept, written out: ' name="value"' each."""
    out = []
    for name, value in attrs:
        if name not in MOCKUP_ATTRS and name not in MOCKUP_TAG_ATTRS.get(tag, ()) and not re.fullmatch(r'(aria|data)-[a-z0-9-]+', name):
            continue
        value = value or ''
        if name == 'style':
            value = mockup_css(value, decls=True)
        elif (name == 'href' and not re.fullmatch(r'#[-\w.:]*', value)) or (name == 'src' and not MOCKUP_DATA_IMAGE.fullmatch(value)):
            continue
        out.append(f' {name}="{html.escape(value)}"')
    return ''.join(out)


def mockup_clean(text):
    """The mockup's HTML written out again by MockupClean: a <style> or tag left open at the end is closed."""
    p = MockupClean()
    p.feed(text)
    p.close()
    if p.css is not None and not p.skip:
        p.handle_endtag('style')
    p.skip = None
    while p.open:
        p.out.append(f'</{p.open.pop()}>')
    return ''.join(p.out)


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
        been sent (504 when it did not end in time, 502 when ssh did not reach the host, 404 for no such plan, 409 with
        the host's reason, each line of its error output, for any other refusal)."""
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
            return self.reply(404 if run.returncode == 4 else 409, why)
        return run

    def plan_shot(self, rec, plan, shot):
        script = plan_dir_script(rec[2], plan) + (
            'a="$p/attachments"; [[ ! -L $d/plans && ! -L $p && ! -L $a ]] || exit 4; '
            f'for f in "$a/{shot}".*; do [[ -f $f && ! -L $f ]] || continue; '
            f'head -c {PLAN_SHOT_MAX + 1} "$f" | base64; exit; done; exit 4')
        run = self.plan_host(rec[0], rec[1], script, PLAN_READ_LIMIT)
        if run is None:
            return
        image = plan_image(''.join(run.stdout.split()))
        if not image:
            return self.reply(400, 'Use a PNG, JPEG or WebP screenshot.')
        ext, data = image
        self.wfile.write(self.reply_head(200, _base.SHOT_TYPES[ext], data,
                                         {'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store'}))

    def plan_issues(self, rec):
        script = (f'cd -- {shlex.quote(rec[4])} || exit 1; {_base.portable_path(rec[3])}'
                  f'. {shlex.quote(rec[3] + "/conveyor/lib/grow.sh")} '
                  '&& ghissues open number,title,labels,body')
        run = self.plan_host(rec[0], rec[1], script, 15)
        if run is None:
            return
        try:
            rows = json.loads(run.stdout)
            if not isinstance(rows, list):
                raise TypeError
        except (TypeError, ValueError):
            return self.reply(502, 'GitHub gave no issue list')
        return self.json_reply(200, {'issues': rows}, {'Cache-Control': 'no-store'})

    def plans_get(self, path):
        """Read a list, issues, a screenshot, log, talk or draft for a logged-in user."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the plans')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, cursor = (query.get('repo') or [''])[0], (query.get('cursor') or [''])[0]
        log, talk = PLAN_LOG.fullmatch(path), PLAN_TALK.fullmatch(path)
        draft = PLAN_DRAFT.fullmatch(path)
        shot = PLAN_SHOT.fullmatch(path)
        issues = path == '/api/plans/issues'
        if path != '/api/plans' and not (issues or shot or log or talk or draft):
            return self.send_error(404)
        if (not _base.REPO.fullmatch(repo) or log and not (PLAN_ID.fullmatch(log.group(1)) and PLAN_CURSOR.fullmatch(cursor))
                or shot and not all(PLAN_ID.fullmatch(key) for key in shot.groups())
                or talk and not PLAN_ID.fullmatch(talk.group(1)) or draft and not PLAN_ID.fullmatch(draft.group(1))):
            return self.reply(400, 'no repo, plan id or cursor of the shape the Board names')
        rec = self.plan_record(repo)
        if rec is None:
            return None
        if shot:
            return self.plan_shot(rec, *shot.groups())
        if issues:
            return self.plan_issues(rec)
        script = (plan_log_script(rec[2], log.group(1), cursor) if log else plan_talk_script(rec[2], talk.group(1)) if talk
                  else f'{rec[2]} plan read-draft {draft.group(1)}' if draft
                  else f'{rec[2]} plan list' + (' --all' if query.get('includeTrash') == ['1'] else ''))
        run = self.plan_host(rec[0], rec[1], script, PLAN_READ_LIMIT)
        if run is None:
            return None
        if log:
            return self.json_reply(200, plan_events(run.stdout, int(cursor)), {'Cache-Control': 'no-store'})
        if talk:  # each whole line of messages.jsonl, as a log read gives its events
            return self.json_reply(200, {'messages': plan_events(run.stdout, 0)['events']}, {'Cache-Control': 'no-store'})
        return self.plan_list_reply(run.stdout, draft, user)

    def plan_list_reply(self, text, draft, user):
        try:
            plans = json.loads(text)
        except ValueError:
            return self.reply(502, 'the host gave no draft' if draft else 'the host gave no list of plans')
        return self.json_reply(200, plans, {'Cache-Control': 'no-store',
                                            'X-Plan-Access': 'write' if _auth.is_admin(user) else 'read',
                                            'X-Plan-Release': 'write' if can_release(user) else 'read'})

    def plan_preview(self):
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the mockup')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
        repo, plan, run, seq = (query[k][0] if len(query.get(k, [])) == 1 else '' for k in ('repo', 'id', 'run', 'seq'))
        if not (_base.REPO.fullmatch(repo) and PLAN_ID.fullmatch(plan)
                and all(PLAN_CURSOR.fullmatch(n) and n != '0' for n in (run, seq))):
            return self.reply(400, 'check the project, plan, run and preview number')
        rec = self.plan_record(repo)
        if rec is None:
            return
        page = self.plan_host(rec[0], rec[1], plan_preview_script(rec[2], rec[3], plan, run, seq), PLAN_READ_LIMIT)
        if page is not None:
            self.mockup_reply(page.stdout, seq=seq)

    def plan_mockup(self):
        """GET /plan/mockup?repo=<repo>&id=<id>&name=<name>&sha256=<sha256>: any logged-in user's, and no own_page(),
        as an iframe sends it; the version's text only while its sha256 is the one asked for (plan_mockup_script()).
        The mockup is model-written HTML: as a page it goes out only as mockup_clean() writes it; with source=1, as the
        stored text, as text/plain under nosniff, which no browser runs. Both go under PLAN_MOCKUP_CSP (no script, no
        fetch, a sandbox of its own), and the page's address goes to no other site."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the plan\'s mockup')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, plan, name, sha = ((query.get(k) or [''])[0] for k in ('repo', 'id', 'name', 'sha256'))
        source = query.get('source')
        if not (_base.REPO.fullmatch(repo) and PLAN_ID.fullmatch(plan) and PLAN_ARTIFACT.fullmatch(name)
                and PLAN_SHA.fullmatch(sha) and (source is None or source == ['1'] and 'frame' not in query)):
            return self.reply(400, 'check the project, plan, mockup name, sha256 and source')
        rec = self.plan_record(repo)
        if rec is None:
            return
        run = self.plan_host(rec[0], rec[1], plan_mockup_script(rec[2], rec[3], plan, name, sha), PLAN_READ_LIMIT)
        if run is None:
            return
        self.mockup_reply(run.stdout, source is not None)

    def mockup_reply(self, text, source=False, seq=None):
        body = (text if source else mockup_clean(text)).encode()
        self.send_response(200)
        if seq:
            self.send_header('X-Preview-Seq', seq)
        for k, v in (('Content-Type', f'text/{"plain" if source else "html"}; charset=utf-8'), ('Content-Length', str(len(body))),
                     ('Content-Security-Policy', PLAN_MOCKUP_CSP), ('X-Content-Type-Options', 'nosniff'),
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
        if not m and (delete or path != '/api/plans'):
            return self.send_error(404)
        act, plan = (('remove' if delete else m.group(2)), m.group(1)) if m else ('start', None)
        if (delete and not PLAN_ID.fullmatch(m.group(2))) or (plan is not None and not PLAN_ID.fullmatch(plan)):
            return self.reply(400, 'check the plan and screenshot ids')
        limits = {'edit': 16 << 20, 'start': PLAN_BODY + PLAN_SHOT_COUNT * PLAN_SHOT_BODY, 'shots': PLAN_SHOT_BODY,
                  'rename': 4096, 'copy': 4096, 'move': 4096, 'delete': 4096, 'restore': 4096}
        body = self.json_body(limits.get(act, PLAN_BODY))
        if body is None:
            return None
        body = plan_review_body(act, body)
        if not plan_body_ok(act, body):
            return self.send_error(400)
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
        return self.plan_act(act, plan, body, user)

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
        if act == 'edit':
            given = json.dumps({k: body[k] for k in ('markdown', 'issues')}, separators=(',', ':'), ensure_ascii=False)
        run = self.plan_host(rec[0], rec[1], plan_script(act, rec[2], plan, body, rec[3]), PLAN_LIMITS[act], given)
        if run is None:
            return None
        if act == 'copy' and not PLAN_ID.fullmatch(run.stdout.strip()):
            return self.reply(502, 'the host gave no copy id')
        if act in PLAN_ANSWERS:
            return self.plan_answer(act, plan, body, user, run.stdout.strip() or 'done', queued=queued_filing)
        if act == 'review':
            return self.reply(202, run.stdout.strip() or 'started')
        got = run.stdout.split()
        if len(got) != 2 or not PLAN_ID.fullmatch(got[0]) or not got[1].isdigit():
            return self.reply(502, 'the host gave no plan id and run')
        return self.json_reply(202, {'plan': got[0], 'run': int(got[1]), 'runId': f'{got[0]}.{got[1]}'})

    def plan_answer(self, act, plan, body, user, out, queued=False):
        if act == 'file' and (queued or body.get('queue') is True):
            said = (out.splitlines() or ['done'])[-1]
            try:
                _control.log_ruling(f'Board plan: file {plan} --queue', said, user)
            except OSError:
                return self.reply(500, f'{said}; ruling NOT logged')
        return self.reply(200, out)
