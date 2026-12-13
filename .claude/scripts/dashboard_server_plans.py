# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after the pages part, not a module of its own: the
# planner's routes, `conveyor.sh plan` (commands/plan.sh) of one record of conveyor/host.json, run on the Conveyor host
# over ssh, or here on one machine. Handler (dashboard_server_handler.py) takes them from Plans. Every route needs a
# login (401 with none). A POST or PUT is taken from the Board's own page only (own_page(), 403), and only from an admin (403
# for a member): each starts a model's run or a review, stops one, stores a pick, records a finding's disposition or files cards. A GET (the list, a run's log by its cursor, the
# saved talk, a mockup) is any logged-in user's, and needs no own_page(): a browser sends it with no JSON type.
#   GET  /api/plans?repo=<repo>[&includeTrash=1]         the plans, newest first (`plan list`)
#   GET  /api/plans/<id>/log?repo=<repo>&cursor=<n>      the plan's events after its first n lines (events.jsonl)
#   GET  /api/plans/<id>/talk?repo=<repo>                the plan's saved talk, {messages} (messages.jsonl)
#   POST /api/plans {repo, cli, model, effort, message[, usd]}   `plan start`, the message on stdin
#   POST /api/plans/<id>/step {repo, message[, seat]}    `plan step [--cli --model --effort]`, the message on stdin
#   POST /api/plans/<id>/mockup {repo, message}          `plan mockup`: a step whose answer is saved as the mockup
#   POST /api/plans/<id>/draft {repo, rev}               `plan draft --rev <rev>`: the batch of issues drafted again
#   POST /api/plans/<id>/resume {repo, rev}              `plan resume --rev <rev>`
#   POST /api/plans/<id>/edit {repo, rev, markdown, issues}       `plan edit <id> --rev <rev> -`
#   POST /api/plans/<id>/rename or /copy {repo, rev, name}        `plan rename | copy <id> --rev <rev> -`
#   POST /api/plans/<id>/stop {repo, rev, run | round}   `plan stop --rev <rev>` requires exactly one target,
#                                                        a run number or a review round (`--round <round>`)
#   POST /api/plans/<id>/preflight {repo}                `plan preflight`: each check of a filing, nothing filed
#   POST /api/plans/<id>/file {repo, rev}                recovery adds journalSha, at, resolution and a found issue's url
#   POST /api/plans/<id>/review {repo, seats[, judge]}   `plan review`, each seat {cli, model, effort, lens} a --seat,
#                                                        the judge {cli, model, effort} the --judge (plan_review_script())
#   POST /api/plans/<id>/review {repo, reviewer, judge}  the same with one seat: the reviewer {cli, model, effort}, with
#                                                        the lens general (plan_review_body())
#   POST /api/plans/<id>/decide {repo, finding, how, round[, decided][, reason]}   `plan decide ... --round <round>
#                                                        [--decided <decided>]`, the reason on stdin
#   POST /api/plans/<id>/pick {repo, decision, option, rev}   `plan pick <id> <decision> <option> --rev <rev>`
#   PUT  /api/plans/<id>/pins {repo, pins, base}         `plan pins <id> -`, {pins, base} on stdin, each a JSON array of
#                                                        objects: the Mockup lab's pins and boxes (plan-mockup.js), kept
#                                                        only while the host's pins are still base (the list the lab last
#                                                        read), with the checks of a POST (plans_post())
#   GET  /plan/mockup?repo=<repo>&id=<id>&name=<name>&sha256=<sha256>
#                                                        the plan's mockup <name> (`plan artifact <id> mockup`) while
#                                                        its sha256 is <sha256>, for the page's iframe: rewritten by
#                                                        mockup_clean(), with PLAN_MOCKUP_CSP; with &frame=<token>
#                                                        (PLAN_FRAME), the token is noted once the version is served
#                                                        (plan_frame_note(): in memory and in PLAN_FRAMES_FILE); with
#                                                        &source=1 (no frame), its text as stored, as text/plain under
#                                                        the same CSP, for stage 5's Mockup control map (plan-file.js)
#   GET  /plan/mockup-seen?frame=<token>                 200 when the same user's GET of /plan/mockup with that token
#                                                        was served the version, before a restart of the Board too, 404
#                                                        if not (or not yet), for Save of a pin or box put on that
#                                                        frame (plan-mockup.js)
# A start, step, mockup, draft or resume starts the run in the background on the host and returns: the reply is 202 {plan, run,
# runId} once the host has the run, within PLAN_LAUNCH_LIMIT, before the handler's own timeout. The page then reads
# the run's output by its log route, from the cursor each reply gives.
import contextlib  # plan_frame_busy()
import html  # the mockup's text and attribute values escaped again (mockup_clean())
import html.parser
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import os  # already in the namespace run_part() gives, as json above
import re  # already in the namespace run_part() gives, as json above
import shlex  # already in the namespace run_part() gives, as json above
import subprocess  # already in the namespace run_part() gives, as json above
import sys  # already in the namespace run_part() gives, as json above
import threading  # PLAN_FRAMES is written by each request's thread
import urllib.parse  # already in the namespace run_part() gives, as json above

PLAN_ID = re.compile(r'[0-9a-f]{12}')  # a plan's id, as planok() (lib/planrun.sh) takes it
PLAN_CURSOR = re.compile(r'0|[1-9][0-9]{0,8}')  # the count of events.jsonl lines the page has read
PLAN_USD = re.compile(r'[0-9]{1,6}(\.[0-9]{1,6})?')  # a plan's cap in dollars, as planstart() takes --usd
PLAN_LOG = re.compile(r'/api/plans/([^/]*)/log')
PLAN_DRAFT = re.compile(r'/api/plans/([^/]*)/draft')
PLAN_TALK = re.compile(r'/api/plans/([^/]*)/talk')
PLAN_ACT = re.compile(r'/api/plans/([^/]*)/(step|mockup|draft|edit|resume|stop|preflight|file|review|decide|rename|copy|delete|restore|pick)')
PLAN_PINS = re.compile(r'/api/plans/([^/]*)/(pins)')  # the one PUT route: a POST of pins is no route (404)
PLAN_LAUNCH_LIMIT = 20  # seconds a start, step, mockup, draft, resume or review may take on the host: under the handler's timeout of 30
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
PLAN_FRAME = re.compile(r'[0-9a-f]{32}')  # a lab frame's token, as plan-mockup.js makes one for each frame it draws
PLAN_FRAMES, PLAN_FRAMES_LOCK, PLAN_FRAMES_MAX = {}, threading.Lock(), 4096  # (user, token) of each frame served, oldest first
PLAN_FRAMES_BUSY = {}  # (user, token) -> a threading.Event for each GET plan/mockup of that frame not yet ended
# Each frame served as a [user, token] JSON line (mode 0600), beside the login store, so a restart of the Board keeps
# them: a pin put on a frame served before `dashboard.sh --restart` is still saved (plan_frame_seen()).
PLAN_FRAMES_FILE = os.path.join(os.path.dirname(globals()['AUTH']), 'dashboard-frames.jsonl')
PLAN_MOCKUP_CSP = ("default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; script-src 'none'; "
                   "connect-src 'none'; form-action 'none'; object-src 'none'; frame-ancestors 'self'; sandbox")
PLAN_MESSAGE_MAX = 20000  # the most characters of one message to the planner
# The most bytes of a POST's body read: each character of a message up to 12 bytes as JSON writes it (4 of UTF-8, a
# control character's \u001f escape, or a character out of the BMP as an escaped surrogate pair, 😀, as
# Python's default json.dumps writes it), and room for the rest of the body.
PLAN_BODY = 12 * PLAN_MESSAGE_MAX + 4096
# The most bytes of a pins PUT's body read: a bound of the transport alone, above the host's own limit of the pins file
# (PLANPINSB, lib/planpins.sh), whose refusal names it.
PLAN_PINS_BODY = 1 << 20
PLAN_KEYS = {'start': ({'repo', 'cli', 'model', 'effort', 'message'}, {'usd'}), 'step': ({'repo', 'message'}, {'seat'}),
             'mockup': ({'repo', 'message'}, set()), 'resume': ({'repo', 'rev'}, set()), 'stop': ({'repo', 'rev'}, {'run', 'round'}),
             'draft': ({'repo', 'rev'}, set()), 'preflight': ({'repo'}, set()),
             'file': ({'repo', 'rev'}, {'journalSha', 'at', 'resolution', 'url'}),
             'review': ({'repo', 'seats'}, {'judge'}), 'decide': ({'repo', 'finding', 'how', 'round'}, {'reason', 'decided'}),
             'delete': ({'repo', 'rev'}, set()), 'restore': ({'repo', 'rev'}, set()),
             'rename': ({'repo', 'rev', 'name'}, set()),
             'edit': ({'repo', 'rev', 'markdown', 'issues'}, set()),
             'copy': ({'repo', 'rev', 'name'}, set()),
             'pick': ({'repo', 'decision', 'option', 'rev'}, set()), 'pins': ({'repo', 'pins', 'base'}, set())}
PLAN_REV_MAX = 999999999  # the largest planRev `plan stop|resume|draft|file --rev` takes (plancmd(), lib/planrun.sh)
PLAN_LIMITS = {'start': PLAN_LAUNCH_LIMIT, 'step': PLAN_LAUNCH_LIMIT, 'mockup': PLAN_LAUNCH_LIMIT, 'resume': PLAN_LAUNCH_LIMIT,
               'edit': PLAN_PREFLIGHT_LIMIT, 'draft': PLAN_LAUNCH_LIMIT, 'stop': PLAN_STOP_LIMIT, 'preflight': PLAN_PREFLIGHT_LIMIT, 'file': PLAN_FILE_LIMIT, 'review': PLAN_LAUNCH_LIMIT,
               'decide': PLAN_READ_LIMIT, 'rename': PLAN_READ_LIMIT, 'copy': PLAN_READ_LIMIT, 'delete': PLAN_READ_LIMIT, 'restore': PLAN_READ_LIMIT,
               'pick': PLAN_READ_LIMIT, 'pins': PLAN_READ_LIMIT}
PLAN_ANSWERS = ('edit', 'stop', 'preflight', 'file', 'decide', 'rename', 'copy', 'delete', 'restore', 'pick', 'pins')  # the acts whose reply is the host's answer, with no run started
PLAN_REVIEW_LENS = 'general'  # the lens of the one seat of a review of the {repo, reviewer, judge} form (plan_review_body())
PLAN_RUN_MAX = 999999999  # the most a run's number may be, as plancmd() (lib/planrun.sh) takes a stop's run


def plan_message_ok(x):
    return isinstance(x, str) and 1 <= len(x) <= PLAN_MESSAGE_MAX and not x.isspace() and '\x00' not in x


def plan_seat_ok(s, keys):
    """Whether s is a seat of exactly keys ({cli, model, effort}, and lens for a reviewer), each of its shape."""
    g = globals()  # SEAT_CLIS, MODEL and EFFORTS: the base part's, run in this namespace
    return (isinstance(s, dict) and set(s) == keys and all(isinstance(v, str) for v in s.values()) and s['cli'] in g['SEAT_CLIS']
            and g['MODEL'].fullmatch(s['model']) is not None and s['effort'] in g['EFFORTS']
            and ('lens' not in keys or PLAN_LENS.fullmatch(s['lens']) is not None))


def plan_review_body(act, body):
    """A review's body of the one-seat form, {repo, reviewer, judge}, as the {repo, seats, judge} of stage 4's Review
    plan: one --seat, the Reviewer's with the lens PLAN_REVIEW_LENS. Any other act's or body's body as it came, for
    plan_body_ok() to check."""
    if (act == 'review' and isinstance(body, dict) and set(body) == {'repo', 'reviewer', 'judge'} and isinstance(body['reviewer'], dict)
            and 'lens' not in body['reviewer']):
        return {'repo': body['repo'], 'seats': [{**body['reviewer'], 'lens': PLAN_REVIEW_LENS}], 'judge': body['judge']}
    return body


def plan_stop_ok(body):
    """Whether the request names exactly one valid run or review round."""
    if 'round' in body:
        return 'run' not in body and type(body['round']) is int and 1 <= body['round'] <= PLAN_ROUND_MAX
    return type(body.get('run')) is int and 1 <= body['run'] <= PLAN_RUN_MAX


def plan_keys_ok(act, body):
    """Whether body has each key act needs (PLAN_KEYS) and no other, and its repo, message and rev are of their shape."""
    need, may = PLAN_KEYS[act]
    if not (need <= set(body) <= need | may) or not isinstance(body['repo'], str) or not globals()['REPO'].fullmatch(body['repo']):
        return False
    return (('message' not in need or plan_message_ok(body['message']))
            and ('rev' not in need or (type(body['rev']) is int and 0 <= body['rev'] <= PLAN_REV_MAX)))


def plan_edit_ok(body):
    issues = body['issues']
    return (isinstance(issues, list) and 2 <= len(issues) <= 40
            and all(isinstance(x, dict) and x.keys() == {'title', 'body'} for x in issues)
            and all(isinstance(s, str) and s.strip() and not re.search(r'[\x00\ud800-\udfff]', s)
                    and len(s.encode('utf-8')) <= 131071
                    for s in [body['markdown'], *(v for x in issues for v in x.values())]))


def plan_file_ok(body):
    if len(body) == 2:  # plan_keys_ok already checked repo and rev
        return True
    sha, at, url = body.get('journalSha'), body.get('at'), body.get('url')
    if not (isinstance(sha, str) and PLAN_SHA.fullmatch(sha) and type(at) is int and 1 <= at <= 40):
        return False
    if body.get('resolution') == 'absent':
        return 'url' not in body
    return (body.get('resolution') == 'found' and isinstance(url, str) and len(url) <= 2048
            and re.fullmatch(r'https://[\w.-]+(?::[0-9]+)?/[\w.-]+/[\w.-]+/issues/[1-9][0-9]*', url, re.ASCII) is not None)


def plan_body_ok(act, body):
    """Whether body is the JSON object act takes (PLAN_KEYS): each key it needs, no other, each value of its shape. A
    review's count of seats is the host's to check (prvseats()): the cap is its PRVSEATS."""
    g = globals()  # REPO, SEAT_CLIS, MODEL and EFFORTS: the base part's, run in this namespace
    if (not plan_keys_ok(act, body) or (act == 'edit' and not plan_edit_ok(body))
            or (act == 'file' and not plan_file_ok(body))):
        return False
    if act in ('rename', 'copy'):
        name = body['name']
        return (isinstance(name, str) and not re.search(r'[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]', name)
                and 1 <= len(name.strip()) <= 80)
    if act == 'stop':
        return plan_stop_ok(body)
    if act == 'step':  # the seat /model gave the plan in view, which the turn runs on (`plan step --cli`)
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
    if act == 'pins':  # two arrays of objects; their count and bytes are the host's to check (planpinsput())
        return all(isinstance(body[k], list) and all(isinstance(x, dict) for x in body[k]) for k in ('pins', 'base'))
    if act == 'pick':  # a decision's saved name, and an option or the engine's clear command
        d = body['decision']
        return isinstance(d, str) and PLAN_ARTIFACT.fullmatch(d) is not None and body['option'] in ('A', 'B', 'C', 'D', 'none')
    if act != 'start':
        return True
    usd, cli, model, effort = body.get('usd', 1), body['cli'], body['model'], body['effort']
    return (all(isinstance(x, str) for x in (cli, model, effort)) and cli in g['SEAT_CLIS'] and g['MODEL'].fullmatch(model) is not None
            and effort in g['EFFORTS'] and type(usd) in (int, float) and usd > 0 and PLAN_USD.fullmatch(str(usd)) is not None)


def plan_rev_args(act, body):
    rev = f'--rev {int(body["rev"])}'
    if act == 'file' and 'resolution' in body:
        answer = f'--found {shlex.quote(body["url"])}' if body['resolution'] == 'found' else '--not-filed'
        return f'{rev} --journal-sha {body["journalSha"]} --at {body["at"]} {answer}'
    return rev + (' -' if act in ('edit', 'rename', 'copy') else '')


def plan_script(act, conv, plan, body):
    """The host's command for a checked act of the plan (None for a start). conv is the record's conveyor.sh. A start,
    step, mockup, draft or resume then prints the plan's id and the number of the run it started, from the plan's record in the
    state folder (`conveyor.sh state-dir`, lib/planrun.sh's PLANS)."""
    q = shlex.quote
    if act == 'stop':
        return (f'{conv} plan stop {q(plan)} --rev {int(body["rev"])}' + (f' {int(body["run"])}' if 'run' in body else '')
                + (f' --round {int(body["round"])}' if 'round' in body else ''))
    if act == 'preflight':
        return f'{conv} plan preflight {q(plan)}'
    if act in ('file', 'edit', 'rename', 'copy', 'delete', 'restore'):  # on the planRev the owner confirmed
        return f'{conv} plan {act} {q(plan)} {plan_rev_args(act, body)}'
    if act == 'decide':
        # The reason file `-` only with a reason to give on stdin: a null reason of an accept or a defer has none, and
        # `plan decide` read stdin the server never gave it.
        return (f'{conv} plan decide {q(plan)} {q(body["finding"])} {q(body["how"])}{" -" if body.get("reason") is not None else ""} --round {body["round"]}'
                + (f' --decided {body["decided"]}' if 'decided' in body else ''))
    if act == 'pins':
        return f'{conv} plan pins {q(plan)} -'
    if act == 'pick':
        return f'{conv} plan pick {q(plan)} {q(body["decision"])} {q(body["option"])} --rev {int(body["rev"])}'
    if act == 'review':
        return plan_review_script(conv, plan, body)
    if act == 'start':
        usd = f' --usd {q(str(body["usd"]))}' if 'usd' in body else ''
        head = f'id=$({conv} plan start --cli {q(body["cli"])} --model {q(body["model"])} --effort {q(body["effort"])}{usd} -) || exit'
    else:
        arg = ' -' if act in ('step', 'mockup') else f' --rev {int(body["rev"])}'
        if 'seat' in body:  # a step's (plan_body_ok())
            arg = f' --cli {q(body["seat"]["cli"])} --model {q(body["seat"]["model"])} --effort {q(body["seat"]["effort"])}{arg}'
        head = f'{conv} plan {act} {q(plan)}{arg} || exit; id={q(plan)}'
    return (head + f'; [[ $id =~ ^[0-9a-f]{{12}}$ ]] || {{ echo "the host gave no plan id" >&2; exit 1; }}; '
            f'd=$({conv} state-dir) && printf "%s\\n" "$id" && jq -r .run "$d/plans/$id/plan.json"')


def plan_review_script(conv, plan, body):
    """The host's command for a checked review: `plan review` started in the background, as its round runs to its end
    (prvreview(), minutes), with HUP ignored so it outlives the ssh session. The command waits, at most
    PLAN_REVIEW_WAIT checks, for the round.json that names the review's pid (prvfreeze() writes it, as the round
    starts) and prints that round's number. If the review ends before the poll sees its pid, keep its exit status."""
    q = shlex.quote
    seats = ' '.join(f'--seat {q(",".join((s["cli"], s["model"], s["effort"], s["lens"])))}' for s in body['seats'])
    j = body.get('judge')
    judge = f' --judge {q(",".join((j["cli"], j["model"], j["effort"])))}' if j else ''
    return (f'trap "" HUP; d=$({conv} state-dir) && [ -n "$d" ] || {{ echo "the state folder could not be named" >&2; exit 1; }}; '
            f'p="$d/plans/"{q(plan)}; e=$(mktemp) || exit 1; '
            f'{conv} plan review {q(plan)} {seats}{judge} > /dev/null 2> "$e" < /dev/null & k=$!; '
            f'for _ in $(seq {PLAN_REVIEW_WAIT}); do kill -0 "$k" 2> /dev/null; a=$?; '
            'n=$(jq -r --argjson k "$k" \'select(.pid == $k) | .round\' "$p"/reviews/*/round.json 2> /dev/null | head -n 1); '
            f'[ -z "$n" ] || {{ rm -f "$e"; echo "conveyor: plan "{q(plan)}": review round $n started"; exit 0; }}; '
            '[ "$a" = 0 ] || { wait "$k"; r=$?; cat "$e" >&2; rm -f "$e"; exit "$r"; }; sleep 0.2; done; '
            f'rm -f "$e"; echo "conveyor: plan "{q(plan)}": the review has no round after {PLAN_REVIEW_WAIT // 5} s; it may start yet" >&2; exit 1')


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
    s = shlex.quote(main + '/conveyor/commands/mockup.sh')
    return (f'. {shlex.quote(main + "/conveyor/lib/portable.sh")} || exit 1; '
            f's={s}; l=$(grep -n "^MOCKUP_MAX=" "$s"); '
            r"re='^[0-9]+:MOCKUP_MAX=(\$\(\(([0-9]+( \* [0-9]+)*)\)\)|([0-9]+))$'; [[ $l =~ $re ]] "
            '|| { echo "$s: one MOCKUP_MAX line of a known shape expected, not: ${l:-no line}" >&2; exit 1; }; '
            'max=$((${BASH_REMATCH[2]:-${BASH_REMATCH[4]}})); '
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
    holds it to it here): read from its one line `MOCKUP_MAX=$((<n> * <n> ...))` (or `MOCKUP_MAX=<n>`) of main's
    conveyor/commands/mockup.sh, as mockup-diff.mjs's limitOf() reads it; any other shape, or no line, or two, is
    refused with the line. Exit 4 when there is no such mockup. The file is read once, to a temp file, and given only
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


def plan_frame_note(user, token, seq=None):
    """Note that user's lab frame of token was served its version: in PLAN_FRAMES, and as a line of PLAN_FRAMES_FILE,
    which is cut to its last PLAN_FRAMES_MAX lines once it holds twice as many. A file that cannot be written leaves
    the note in memory alone, and says so."""
    with PLAN_FRAMES_LOCK:
        key = (user, token, 'preview') if seq else (user, token)
        PLAN_FRAMES[key] = seq or True
        while len(PLAN_FRAMES) > PLAN_FRAMES_MAX:
            del PLAN_FRAMES[next(iter(PLAN_FRAMES))]
        if seq:  # A disposable preview never counts as a saved version or goes to disk.
            return
        line = json.dumps([user, token]) + '\n'
        try:
            with os.fdopen(os.open(PLAN_FRAMES_FILE, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600), 'a', encoding='utf-8') as f:
                f.write(line)
                big = f.tell() > 2 * PLAN_FRAMES_MAX * len(line)
            if big:
                with open(PLAN_FRAMES_FILE, encoding='utf-8') as f:
                    keep = f.readlines()[-PLAN_FRAMES_MAX:]
                tmp = PLAN_FRAMES_FILE + '.tmp'
                with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w', encoding='utf-8') as f:
                    f.writelines(keep)
                os.replace(tmp, PLAN_FRAMES_FILE)
        except OSError as e:
            print(f'dashboard: {PLAN_FRAMES_FILE}: {e}; a restart of the Board forgets this frame', file=sys.stderr)


@contextlib.contextmanager
def plan_frame_busy(user, token):
    """While user's GET plan/mockup of the frame of token runs: plan_frame_wait() waits for it to end, noted or not."""
    done = threading.Event()
    with PLAN_FRAMES_LOCK:
        PLAN_FRAMES_BUSY.setdefault((user, token), []).append(done)
    try:
        yield
    finally:
        with PLAN_FRAMES_LOCK:
            busy = PLAN_FRAMES_BUSY.get((user, token), [])
            busy.remove(done)
            if not busy:
                del PLAN_FRAMES_BUSY[(user, token)]
        done.set()


def plan_frame_wait(user, token):
    """Wait for each active GET of this frame to finish. The body can take longer than the host read limit. The
    browser has the whole page before that GET notes the frame (plan_frame_note()), so a frame's load, or a Save on a
    frame that still loads, could ask plan/mockup-seen first. Bug: it then got 404 and the Board drew a good frame new."""
    with PLAN_FRAMES_LOCK:
        busy = list(PLAN_FRAMES_BUSY.get((user, token), ()))
    for done in busy:
        done.wait()


def plan_frame_seen(user, token):
    """Whether user's lab frame of token was served its version: noted in PLAN_FRAMES, or on a line of
    PLAN_FRAMES_FILE (noted before a restart). Only a [user, token] line counts: a line of any other shape is
    refused, with its line number said."""
    with PLAN_FRAMES_LOCK:
        if (user, token) in PLAN_FRAMES:
            return True
        try:
            with open(PLAN_FRAMES_FILE, encoding='utf-8') as f:
                for n, line in enumerate(f, 1):
                    try:
                        got = json.loads(line)
                    except ValueError:
                        got = None
                    if not (isinstance(got, list) and len(got) == 2 and all(isinstance(x, str) for x in got)
                            and PLAN_FRAME.fullmatch(got[1])):
                        print(f'dashboard: {PLAN_FRAMES_FILE}:{n} is not a [user, token] line; refused', file=sys.stderr)
                    elif got == [user, token]:
                        return True
        except FileNotFoundError:
            return False
        except (OSError, UnicodeDecodeError) as e:
            print(f'dashboard: {PLAN_FRAMES_FILE}: {e}; no frame of it is taken as served', file=sys.stderr)
    return False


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
    """Handler's methods for the planner's routes. Handler puts Plans after Pages and before
    SimpleHTTPRequestHandler: Handler's do_GET and do_POST hand a path they do not serve here."""

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/plans' or path.startswith('/api/plans/'):
            return self.plans_get(path)
        if path == '/plan/mockup':
            return self.plan_mockup()
        if path == '/plan/mockup-live':
            return self.plan_preview()
        if path == '/plan/mockup-seen':
            return self.plan_mockup_seen()
        return super().do_GET()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/plans' or path.startswith('/api/plans/'):
            return self.plans_post(path)
        return self.send_error(403)

    def do_PUT(self):
        path = urllib.parse.urlsplit(self.path).path
        if PLAN_PINS.fullmatch(path):
            return self.plans_post(path, put=True)
        return self.send_error(404)

    def plan_record(self, repo):
        """(host, ssh target, the record's conveyor.sh command, the host's Conveyor checkout) for repo, or None when the
        reply has been sent."""
        try:
            host, target, main, records = globals()['conveyor_host']()  # the control part's
        except ValueError as e:
            return self.reply(503, str(e))
        if repo not in records:
            return self.reply(409, f'conveyor/host.json has no record {repo}; nothing changed')
        q = shlex.quote
        return host, target, f'CONVEYOR_MAIN={q(records[repo])} bash {q(main + "/conveyor/conveyor.sh")}', main

    def plan_host(self, host, target, script, limit, stdin=None):
        """The host's run of script (host_argv(), run_script(), bounded by limit): the run, or None when the reply has
        been sent (504 when it did not end in time, 502 when ssh did not reach the host, 404 for no such plan, 409 with
        the host's reason, each line of its error output, for any other refusal)."""
        g = globals()  # host_argv and run_script: the pages and control parts'
        argv = g['host_argv'](target, script)
        try:
            run = g['run_script'](argv, limit, **({} if stdin is None else {'stdin': stdin}))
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

    def plans_get(self, path):
        """GET /api/plans (the list), GET /api/plans/<id>/log (a run's events from the cursor) and GET
        /api/plans/<id>/talk (the saved talk) or /api/plans/<id>/draft (saved Markdown): any logged-in user's."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the plans')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, cursor = (query.get('repo') or [''])[0], (query.get('cursor') or [''])[0]
        log, talk = PLAN_LOG.fullmatch(path), PLAN_TALK.fullmatch(path)
        draft = PLAN_DRAFT.fullmatch(path)
        if path != '/api/plans' and not log and not talk and not draft:
            return self.send_error(404)
        if (not globals()['REPO'].fullmatch(repo) or log and not (PLAN_ID.fullmatch(log.group(1)) and PLAN_CURSOR.fullmatch(cursor))
                or talk and not PLAN_ID.fullmatch(talk.group(1)) or draft and not PLAN_ID.fullmatch(draft.group(1))):
            return self.reply(400, 'no repo, plan id or cursor of the shape the Board names')
        rec = self.plan_record(repo)
        if rec is None:
            return None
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
        try:
            plans = json.loads(run.stdout)
        except ValueError:
            return self.reply(502, 'the host gave no draft' if draft else 'the host gave no list of plans')
        return self.json_reply(200, plans, {'Cache-Control': 'no-store', 'X-Plan-Access': 'write' if globals()['is_admin'](user) else 'read'})

    def plan_preview(self):
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the mockup')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
        repo, plan, run, seq = (query[k][0] if len(query.get(k, [])) == 1 else '' for k in ('repo', 'id', 'run', 'seq'))
        frame = query.get('frame')
        if not (globals()['REPO'].fullmatch(repo) and PLAN_ID.fullmatch(plan)
                and (frame is None or len(frame) == 1 and PLAN_FRAME.fullmatch(frame[0]))
                and all(PLAN_CURSOR.fullmatch(n) and n != '0' for n in (run, seq))):
            return self.reply(400, 'check the project, plan, run, frame and preview number')
        rec = self.plan_record(repo)
        if rec is None:
            return
        with plan_frame_busy(user, frame[0]) if frame else contextlib.nullcontext():
            page = self.plan_host(rec[0], rec[1], plan_preview_script(rec[2], rec[3], plan, run, seq), PLAN_READ_LIMIT)
            if page is not None:
                self.mockup_reply(page.stdout, seq=seq)
                if frame:
                    plan_frame_note(user, frame[0], seq)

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
        frame, source = query.get('frame'), query.get('source')
        if not (globals()['REPO'].fullmatch(repo) and PLAN_ID.fullmatch(plan) and PLAN_ARTIFACT.fullmatch(name)
                and PLAN_SHA.fullmatch(sha) and (frame is None or len(frame) == 1 and PLAN_FRAME.fullmatch(frame[0]))
                and (source is None or source == ['1'] and frame is None)):
            return self.reply(400, 'no repo, plan id, mockup name, sha256, frame token or source=1 of the shape the Board names')
        with plan_frame_busy(user, frame[0]) if frame else contextlib.nullcontext():
            self.plan_mockup_serve(user, repo, plan, name, sha, frame, source is not None)

    def plan_mockup_serve(self, user, repo, plan, name, sha, frame, source=False):
        """plan_mockup() once its query is checked: the page of the version, and then the frame's token noted; with
        source, the version's text as it is stored, as text/plain: stage 5's Mockup control map counts the lines of the
        source, as the filing does (a line that draws a control can be in a script mockup_clean() drops)."""
        rec = self.plan_record(repo)
        if rec is None:
            return
        run = self.plan_host(rec[0], rec[1], plan_mockup_script(rec[2], rec[3], plan, name, sha), PLAN_READ_LIMIT)
        if run is None:
            return
        self.mockup_reply(run.stdout, source)
        if frame:  # noted only once served: a frame refused (409) or cut off is never taken as showing the version
            plan_frame_note(user, frame[0])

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

    def plan_mockup_seen(self):
        """GET /plan/mockup-seen?frame=<token>: 200 when this user's lab frame of that token was served its version
        (plan_mockup()), 404 when not; a GET plan/mockup of it that still runs is waited for (plan_frame_wait()). The Board cannot read a sandboxed frame, and a read of the version
        apart from it can see the version back at its sha256 after the frame got the 409 of another; so Save of a pin
        asks this of the frame the pin was put on. Bug: Save kept a pin put on the 409 page."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the plan\'s mockup')
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        frame = query.get('frame')
        if not (frame and len(frame) == 1 and PLAN_FRAME.fullmatch(frame[0])):
            return self.reply(400, 'no frame token of the shape the Board names')
        plan_frame_wait(user, frame[0])
        if query.get('preview') == ['1']:
            with PLAN_FRAMES_LOCK:
                seq = PLAN_FRAMES.get((user, frame[0], 'preview'))
            if not seq:
                return self.reply(404, 'that frame was not served its preview')
            return self.json_reply(200, {'served': True}, {'Cache-Control': 'no-store', 'X-Preview-Seq': seq})
        if not plan_frame_seen(user, frame[0]):
            return self.reply(404, 'that frame was not served its version')
        return self.json_reply(200, {'served': True}, {'Cache-Control': 'no-store'})

    def plans_post(self, path, put=False):
        """POST /api/plans (a start) and /api/plans/<id>/<step|mockup|draft|edit|resume|stop|preflight|file|review|decide|rename|copy|delete|restore|pick>,
        and with put, PUT /api/plans/<id>/pins: an admin's, from the Board's page."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to plan')
        if not globals()['is_admin'](user):  # the auth part's
            return self.reply(403, 'only an admin starts, stops or files a plan')
        m = PLAN_PINS.fullmatch(path) if put else None if path == '/api/plans' else PLAN_ACT.fullmatch(path)
        if path != '/api/plans' and not m:
            return self.send_error(404)
        act, plan = (m.group(2), m.group(1)) if m else ('start', None)
        if plan is not None and not PLAN_ID.fullmatch(plan):
            return self.reply(400, 'no plan id of the shape the Board names')
        body = self.json_body(16 << 20 if act == 'edit' else PLAN_PINS_BODY if put else 4096 if act in ('rename', 'copy', 'delete', 'restore') else PLAN_BODY)
        if body is None:
            return None
        body = plan_review_body(act, body)
        if not plan_body_ok(act, body):
            return self.send_error(400)
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, 'log in to plan')
        if not globals()['is_admin'](user):  # made a member while the body was on its way: a trusted device still lets them in
            return self.reply(403, 'only an admin starts, stops or files a plan')
        return self.plan_act(act, plan, body, user)

    def plan_act(self, act, plan, body, user):
        """The checked act run on the host: a launch's (a start's, a step's, a mockup's, a draft's or a resume's) 202 {plan, run,
        runId}; a review's 202 with its round when known; a stop's, a preflight's, a decision's or a filing's 200
        with the host's answer."""
        rec = self.plan_record(body['repo'])
        if rec is None:
            return None
        print(f'dashboard: plan {act} {plan or "new"} by {user} from {self.client_address[0]}', file=sys.stderr, flush=True)
        given = json.dumps({'pins': body['pins'], 'base': body['base']}, separators=(',', ':'), ensure_ascii=False) if act == 'pins' else body.get('message', body.get('reason', body.get('name')))
        if act == 'edit':
            given = json.dumps({k: body[k] for k in ('markdown', 'issues')}, separators=(',', ':'), ensure_ascii=False)
        run = self.plan_host(rec[0], rec[1], plan_script(act, rec[2], plan, body), PLAN_LIMITS[act], given)
        if run is None:
            return None
        if act == 'copy' and not PLAN_ID.fullmatch(run.stdout.strip()):
            return self.reply(502, 'the host gave no copy id')
        if act in PLAN_ANSWERS:
            return self.reply(200, run.stdout.strip() or 'done')
        if act == 'review':
            return self.reply(202, run.stdout.strip() or 'started')
        got = run.stdout.split()
        if len(got) != 2 or not PLAN_ID.fullmatch(got[0]) or not got[1].isdigit():
            return self.reply(502, 'the host gave no plan id and run')
        return self.json_reply(202, {'plan': got[0], 'run': int(got[1]), 'runId': f'{got[0]}.{got[1]}'})
