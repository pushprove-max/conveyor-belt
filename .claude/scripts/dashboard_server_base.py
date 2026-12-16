# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()), not a module of its own: the limits of what a
# request sends, the login's settings, the checks of a benchmark's arguments, the live feed, the compressed files and
# the kept history.
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import os  # already in the namespace run_part() gives, as json above
import re
import shlex
import time  # already in the namespace run_part() gives, as json above

# An answer is {id, answer, askedAt, repo}, each checked before decision.sh sees it; repo is the host file's record
# whose ledger holds the decision.
MAX_ANSWER_BODY = 4096
MAX_TIME_BODY = 64     # POST /time: {"time": "24-hour"}
MAX_OPEN_BODY = 64     # POST /open-at-start: {"openAtStart": false}
MAX_DISMISS_BODY = 16384  # POST /plugin-dismiss and /plugin-preview: {file, line}, one note of plugin-bugs.md
MAX_FILE_BODY = 65536  # POST /plugin-file: {file, line, title, body}, the note and the issue the owner edited
MAX_NOTES_BODY = 65536  # POST /release-notes: {repo, version, text}, the release notes the owner edited
NOTES_LIMIT = 60       # GET and POST /release-notes: the one command on the host that reads, or writes and checks, the notes
GH_LIMIT = 90          # POST /plugin-file: its one conveyor.sh gh-write, whose gh call gh_write stops at 60 s (lib/issues.sh)
RESTART_COOLDOWN = 60  # seconds between restarts; the stamp is a file because the restart kills this server
HISTORY_TTL = 60       # GET /history with no live feed gives the kept copy while it is this young (dashboard.sh's HISTORY_TTL)
STREAM_FRESH = 60      # stream.json and stream-alive.json older than this: no live feed, so no ledger key (dashboard_panels.sh's STREAM_FRESH)
HISTORY_LIMIT = 90    # GET /history: dashboard.sh --history's one ssh command (its SSH_LIMIT, 60 s) and the build
WORK_LIMIT = 90        # GET /work: dashboard.sh --work's one ssh command (its SSH_LIMIT, 60 s) and the merge
TUNING_LIMIT = 90      # GET /tuning: dashboard.sh --tuning's one command (its SSH_LIMIT, 60 s) and the cut
PERF_LIMIT = 90        # GET /perf: dashboard.sh --perf's one command (its SSH_LIMIT, 60 s) and the check
OLDER_LIMIT = 90       # GET /older: dashboard.sh --older's one ssh command (its SSH_LIMIT, 60 s) and the tagging
DONEWHEN_LIMIT = 90    # GET /donewhen, /excerpts and /reviews: dashboard.sh --donewhen's, --excerpts's or --reviews's one ssh command (its SSH_LIMIT, 60 s) and its check
SHOT_LIMIT = 90        # GET /shot: dashboard.sh --shot's one ssh command (its SSH_LIMIT, 60 s)
# GET /shot: a screenshot a card kept, named by its content (keepshots(), lib/push.sh); the card is a CARD id.
SHOT = re.compile(r'([0-9a-f]{40,64})\.(png|jpg|gif|webp)')
SHOT_TYPES = {'png': 'image/png', 'jpg': 'image/jpeg', 'gif': 'image/gif', 'webp': 'image/webp'}
BENCH_LIMIT = 90       # GET /bench: dashboard.sh --bench's one ssh command (its SSH_LIMIT, 60 s) and its check
ANSWER_KEYS = {'id', 'answer', 'askedAt', 'repo'}
DECISION_ID = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,119}$')
ASKED_AT = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')
# The same log ruling-log.sh appends to, under the same flock(2) lock on the file.
RULINGS = os.environ.get('CONVEYOR_RULING_LOG') or os.path.expanduser('~/.claude/rulings/conveyor.jsonl')
# Records an earlier version kept for an answer it could not pass on to main; none is written now.
UNSENT = os.path.join(os.path.dirname(RULINGS), 'dashboard-unsent')
ET = zoneinfo.ZoneInfo('America/New_York')
# The login. The store and the certificate sit beside the ruling log, outside the served folder.
AUTH = os.environ.get('CONVEYOR_DASHBOARD_AUTH') or os.path.join(os.path.dirname(RULINGS), 'dashboard-auth.json')
TLS = os.path.join(os.path.dirname(AUTH), 'dashboard-tls')
CERT, KEY = os.path.join(TLS, 'cert.pem'), os.path.join(TLS, 'key.pem')
AUDIT = os.path.join(os.path.dirname(AUTH), 'dashboard-audit.jsonl')
# The only routes a caller without a login may use (the login, and the setup link's page), and POST /logout, which
# ends only the login its own cookies name. Every other method and path is behind authed().
PUBLIC = frozenset({(m, p) for p in ('/login', '/setup') for m in ('GET', 'HEAD', 'POST')})
# The served files the login page loads before there is a login: its own CSS and script, focus.js and the icon.
LOGIN_FILES = frozenset({'/login.css', '/icon.svg', '/login.js', '/focus.js'})
MFA_KEY = os.path.join(os.path.dirname(AUTH), 'dashboard-mfa.key')
MFA_ISSUER = 'Conveyor'
MFA_TTL = 300  # seconds a login whose password passed waits for its code
RECOVERY_CODES = 10
NO_PASSWORD = 'no dashboard user: run dashboard_server.py add-user <user> --admin'
ROLES = ('admin', 'member')
# "No login on this device": a request from the machine the Board runs on (Handler.this_device) needs no login while
# the store's NO_LOGIN_HERE is not false (no value reads as on). It acts as an admin named LOCAL, a name no user can
# have (USER takes no space).
NO_LOGIN_HERE = 'noLoginHere'
LOCAL = 'this device'
SETUP_TTL = 86400  # a setup link works once, for a day
MAX_USERS_BODY = 1024
# scrypt N=2^14, r=8, p=5: an OWASP password-storage configuration (16 MiB, inside hashlib.scrypt's default cap).
SCRYPT = {'n': 2 ** 14, 'r': 8, 'p': 5}
USER = re.compile(r'^[A-Za-z0-9._-]{1,40}$')
SESSION_TTL, DEVICE_TTL = 43200, 31536000  # the cookies' max-age,enforced here as well
DEVICE_USED_EVERY = 600  # a device's last use is written to the store at most this often, not on every request
LOCK_AFTER, LOCK_WINDOW = 5, 900  # failed logins, and the seconds they count over and the lockout lasts
MAX_LOGIN_BODY = 4096
# One lock holds the lockout check, the scrypt compare, the failure record and session start/end together, so parallel
# attempts cannot pass the count or race SESSIONS mutations. Sessions: sha256(cookie) -> {exp, epoch, device}; memory
# only, so a restart logs them out.
LOGIN = threading.Lock()
SESSIONS = {}
FAILS = []
LOCKED = [0.0]
# Logins whose password passed and that wait for their code: sha256(pp_mfa cookie) -> {user, epoch, trust, label,
# exp}; memory only.
MFA_PENDING = {}
# The page a setup link opens: the token is the link's fragment, so it never travels in a request line or a Referer.
SETUP_PAGE = b'''<!doctype html><meta charset=utf-8><title>Conveyor Board: set your password</title>
<form id=f><p>Set the password you will log in with (at least 8 characters).
<p><input name=password type=password placeholder=password autocomplete=new-password minlength=8 required>
<p><input name=again type=password placeholder="password again" autocomplete=new-password minlength=8 required>
<p><button>Set password</button> <span id=m></span></form>
<script>f.onsubmit = async e => {
  e.preventDefault(); const d = new FormData(f);
  if (d.get('password') !== d.get('again')) { m.textContent = 'the two passwords differ'; return; }
  const r = await fetch('/setup', {method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({token: location.hash.slice(1), password: d.get('password')})});
  if (r.ok) location = '/login'; else m.textContent = await r.text();
};</script>
'''
# POST /control is {action, args, repo}: an action of `conveyor.sh control`, or record (no args: `conveyor.sh control`
# alone, the record as it is now; no ruling row), decide, comment-retry, shut, skip-tests, undo-auto,
# or approve, decline, retry (also with --usd or --no-decision; with --fresh:
# a blocked card's Fix, by its issue, or a blocked split part's Retry fresh, by its card id), unblock (a blocked card's Hold: `conveyor.sh unblock <issue> --hold`) or close of a card, or close-issue of one issue (the Queue page's Close issue),
# or build of a declined finding (the Declined panel's "File as issue": the id of its line in the record's declined list),
# or dismiss of declined findings (its "Dismiss" and "Dismiss all shown": the ids of their lines),
# or heals batch of an area's entries of the self-heals list (its Self-heals list's "File a batch card": the area, - for none),
# or heals docs of an area's entries of the docs list (its Docs list's "File a docs sweep card": the area, - for none),
# or heals <step> <model> [<effort>] | default (the Rules tab's Self-heals rows: `conveyor.sh control heals`), or heals harm or heals drop of entries of the self-heals list (the Self-heals page's "Move up to harm" and "Drop now": their ids),or heals fixed or heals keep of entries a check marked fixed-unchanged (the Last check's "Drop as fixed" and "Keep (clear the mark)": `heals fixed`, `heals check keep`), or heals-check or heals-check-stop (the Self-heals tab's "Check which are fixed" and "Stop check": `heals check`, `heals check stop <run id>`), or heals-fix or heals-fix-stop (its "Fix comments with Haiku" and "Stop the fix run": `heals fix`, `heals fix stop <run id>`),
# or depends (the Board's "Depends on…": `conveyor.sh control depends`, which writes the issue's Depends on: line on GitHub),
# or card (a card's Settings: `conveyor.sh control card`, one issue's own builder, reviewer or judge; and its Pick for
# me, `control card <issue> pick`, whose answer is the judge's settings, changing nothing),
# or full-test (the Rules tab's Run full test suite, Push landed and Push anyway: `conveyor.sh full-test [push | anyway <run id>]`),
# or push-now (the Control tab's Push now: `conveyor.sh push-now`, what landed pushed with no full test run),
# or replay (the Cost panel's judge replay study: `conveyor.sh pick replay judge <model> [<effort>] [--last <n>]
# [--estimate]`; the estimate answers its JSON, a run starts on the host and answers that it started),
# or merge-pr (the Control tab's Merge: `conveyor.sh pr merge <n> [--time <zone>]`, the open pull request of Land as pr
# merged now; the browser's time zone, which a refusal by GitHub's limit gives its reset time in),
# or release-run (the Release panel's buttons and Stop: `conveyor.sh release-run [prep] <version> | release-run stop <version> | release-run stop <since>`,
# and Release anyway: `release-run anyway <version> --by <Board user>`),
# or test-settings (the Tests page's limits, and one file's "slow on purpose" mark: `conveyor.sh test-settings`),
# or standing (the Rules tab's Done without asking: one standing kind of routine yes on or off, `conveyor.sh auto standing`),
# or prices (the Rules tab's Model prices: one model's price set or cleared, a model added or removed, its display name
# or an alias: `conveyor.sh prices`),
# or pick-models (the Rules tab's Pick settings: one seat's models, each with its effort range, set or cleared,
# `conveyor.sh pick models`),
# or split-limits (the Rules tab's limit rows under Split large issues: one to four of the limits set to a whole number
# or to the schema's default, `conveyor.sh split-limits`),
# or testmap (the Tests page's Build the test map, Update the test map and its Stop: `conveyor.sh testmap build | update | stop`; an admin's alone),
# or bench (the Benchmarks tab: Start, Stop, List versions, an arm's preflight, an arm saved, Compare, and Archive,
# Restore and Delete of runs: `conveyor.sh bench swe <n> [--solo | [--arm <arm>]... [--task <id>] [--engine <version>]] [--settings
# <json>] [--again] | stop [<run id>] | runs archive|restore|delete <run id>... | versions | arms check
# [--settings <json>] <arm>... | arms save <name> <spec json> | diff <A> <B> [--json]`, an arm being a host arm's name or
# a saved revision's ID; Start and a check answer their receipt; an admin's alone),
# or card-issue (Landed today's File on GitHub on a landed card with no GitHub issue, by its card id: `conveyor.sh
# cardissue <card id>`, which answers the issue's address),
# or part (Needs you's Change Done-when on a blocked split part: `conveyor.sh part <card id> amend --done-when <file>`,
# the file holding the items sent, one `- <text>` a line; part_ok(), part_script()),
# or the Tests page's actions: testaction (`conveyor.sh testaction`: judge, explain or run one file, stop one, debug
# one case of a file with 1 to 3 debuggers, each <cli>:<model>:<effort> from the seat CLIs; an
# explain sends --time <zone> <12-hour | 24-hour>, the browser's time zone and its Time setting, first), tests
# (its seat), mutate (Mutation check: `conveyor.sh mutate ask <file>...`, one ask for a list of files), testrules (Auto-file: `conveyor.sh testrules on|off|guard|set`), flaky-off (Keep a case off: `conveyor.sh
# flaky off`, which files no issue), test-close (an issue closed with a comment, then `conveyor.sh flaky closed`) and test-issue (`conveyor.sh testissue`: an issue filed about a file with the title and body sent,
# such as an Optimize issue, "Optimize the test file <file>"); testaction judge, explain or run and test-issue also take a list of
# files (test-issue: a file, title and body each), one action or issue a file, and answer JSON {results: [{file, id} or
# {file, refused}]}, one a file in the list's order; suite-plan, suite-plan-apply and suite-plan-file (the suite plan,
# an admin's alone: suite_plan_ok(), below), pattern-scan, pattern-scan-file and pattern-scan-dismiss (the Commit Pattern Scan, an admin's alone: dashboard_server_patterns.py), release-scan-dismiss, release-scan-keep and release-scan-file (the Diff Scan's Dismiss, Keep and File a fix card: `conveyor.sh release-scan dismiss | keep | file`, dashboard_server_patterns.py), spine (the Rules tab's Card Spine: `conveyor.sh tests spine add|remove`, dashboard_server_spine.py), tests-reset (the Tests page's Suite reset: `conveyor.sh tests reset report --board | save | apply`; save and apply an admin's alone: dashboard_server_testsreset.py),
# with its arguments as strings, each checked here before any command is built from it. Every action carries repo:
# the record of conveyor/host.json it is for (the Board and the Rules tab steer every record on the host, and Needs you
# lists every record's cards); the command then runs on that record's checkout, so an issue number is never read as
# another repository's. One with no repo (a page loaded before repo was sent) is refused, never taken as main's, and
# so is a repo the host file does not list.
# An action of the Rules tab's Setup box also carries setup: true (and only true): setup_rules() then names the rules
# it changes, and the host refuses it when one of them is in the record's onboarded.rules (setup_script()).
MAX_CONTROL_BODY = 8192
CONTROL_KEYS = {'action', 'args', 'repo'}
# The Setup box's rules (the Rules tab's rows, ROWKEYS in parts/rules-moves.js) that are one action of the same name.
SETUP_SAME = frozenset({'cap', 'lanes', 'guard', 'atonce', 'suite-mode', 'reviewer', 'judge', 'account', 'review-account',
                        'dep-guard', 'land-as', 'pr-merge', 'push-check', 'fix-session', 'build-prompt'})
# The named rules of `control rules <name>=<value>` (lib/control.sh), each its own row; any other name is an area of
# the row Never build.
SETUP_NAMED = frozenset({'push', 'visible', 'lint', 'failfast', 'teststeponly', 'testskip', 'pushbatch', 'flakyheld',
                         'docsweeps', 'harmbatch', 'healbatch', 'nightly', 'testissues', 'foremanissues', 'followupissues', 'releaseissues',
                         'splitissues', 'split', 'pick', 'healsdays', 'batchsize', 'followupdepth', 'cardusd', 'issueusd', 'dayusd', 'serena', 'teststep', 'reviewsmax', 'reviewsmin', 'minorstop'})


def setup_rules(action, args):
    """The Setup box's rule keys, as onboarded.rules names them, that the action (checked by control_ok) changes, in
    its order: [] for onboarded, the setup's own record; None for an action the Setup box never sends."""
    if action == 'cap':  # a cap without keep drops the lanes past it, their kinds with them (`control cap`)
        return ['cap'] if args[1:] == ['keep'] else ['cap', 'lanes']
    one = {'onboarded': [], 'guard-5h': ['guard5h'], 'model': ['builder'], 'suite-machine': ['suite'], 'pick-models': ['pick']}.get(action)
    if one is not None or action in SETUP_SAME:
        return [action] if one is None else one
    if action == 'start':
        return ['start-collaborator' if args[:1] == ['collaborator'] else 'start']
    if action == 'standing':
        return ['standing-' + args[0]]
    if action not in ('split-limits', 'rules'):
        return None
    names = [x.split('=', 1)[0] for x in args]
    keys = (['split-' + k.lower() for k in names] if action == 'split-limits' else
            [setup_rule_row(k) for k in names])
    return [k for i, k in enumerate(keys) if k not in keys[:i]]


def setup_rule_row(k):
    """The row of the rule k of `control rules <k>=<value>`."""
    if k in ('P0', 'P1', 'P2', 'P3', 'followups'):
        return 'build'
    if k in ('pushbatchwhen', 'pushbatchtests'):
        return 'pushbatch'
    if k in ('mutwhen', 'mutmin'):
        return 'mutation'
    return k if k in SETUP_NAMED else 'never'


def setup_script(keys, script):
    """The host's script of a setup action whose rules are keys: conveyor.sh is given them (CONVEYOR_SETUP_KEYS) and,
    under the records' lock, refuses the action when the record's onboarded.rules holds one of them (exit 1, its reason
    last on stderr: setupkept(), lib/control.sh), so the check and the write see one record."""
    return f'export CONVEYOR_SETUP_KEYS={shlex.quote(json.dumps(keys))}; {script}'


# A Rules Undo of a setting also carries undoes: the steps of settings of the change it undoes, each [action, args]
# (undoRun, panels/rules.js). Only the actions of a setting take it, as the engine checks them (UNDOACTS,
# lib/control.sh; UNDO_CHECKED, panels/rules.js), each step one the route takes (control_ok); never with setup: true.
UNDO_ACTIONS = frozenset({'rules', 'cap', 'lanes', 'guard', 'guard-5h', 'atonce', 'suite-mode', 'fix-session', 'build-prompt', 'suite-machine', 'judge', 'model',
                          'reviewer', 'account', 'review-account', 'start', 'dep-guard', 'land-as', 'pr-merge', 'push-check', 'standing', 'split-limits',
                          'pick-models'})


def undoes_ok(body):
    """Whether the body's undoes, if it has one, is of the shape undoes_script() passes on: else it is refused."""
    if 'undoes' not in body:
        return True
    u = body['undoes']
    return body['action'] in UNDO_ACTIONS and 'setup' not in body and isinstance(u, list) and 1 <= len(u) <= 100 and all(
        isinstance(x, list) and len(x) == 2 and x[0] in UNDO_ACTIONS and globals()['control_ok']({'action': x[0], 'args': x[1], 'repo': body['repo']})
        for x in u)


def undoes_script(undoes, script):
    """The host's script of an Undo with undoes: conveyor.sh is given it (CONVEYOR_UNDOES) and, under the lock of the
    Undo's write, refuses the Undo with exit 3 when that change, made again now, would leave a value the Undo changes
    as another (undokept(), lib/control.sh), so a save made since the change is never overwritten."""
    return f'export CONVEYOR_UNDOES={shlex.quote(json.dumps(undoes))}; {script}'


REPO = re.compile(r'[A-Za-z0-9._-]+')  # a record's repo, as dashboard.sh checks it
ISSUE = re.compile(r'[1-9][0-9]{0,8}')
REDCARD = re.compile(r'c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0')  # a main-red fix card, which has no issue, as conveyor.sh's retry and shut take it
CARD = re.compile(r'c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]{1,200}')  # any card id, as the engine makes it
# The buttons of a card on the belt (On the belt, actions.json), each sent with its card id (BELTCARD) alone: the
# conveyor.sh commands each runs, in order, a command only once the one before it passed. Each names the card by its
# id, but retry: it takes the card id of a card with no GitHub issue (issue 0, the id's last part) and the issue of any
# other (commands/retry.sh), as shut.sh reads the issue from the id.
BELTCARD = re.compile(r'c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+')  # a card id as conveyor.sh shut takes it
CARD_ACTS = {'skip-tests-land': (('skip-tests', 'land'),), 'skip-tests-fix': (('skip-tests', 'fix'),), 'stop-card': (('shut',),),
             'start-over': (('shut',), ('retry', '--fresh'))}


def retry_target(card):
    issue = card.rpartition('-')[2]
    return card if issue == '0' else issue


def card_act_script(conv, action, card):
    """The command of a card's button on the belt (CARD_ACTS): Start over is shut <card> && retry <card, or its issue> --fresh."""
    of = {'retry': retry_target(card)}
    return ' && '.join(' '.join([conv, c[0], shlex.quote(of.get(c[0], card)), *c[1:]]) for c in CARD_ACTS[action])


def order_ok(a, v):
    """`control order` (at most 500) and `unpin` (1 to 50) take issue numbers and card ids. Each order the Board sends,
    and its Undo, is `order --was <pins> <issue>...`: pins is the list it was worked out from, a JSON list of at most 500 issue numbers
    and card ids, each a string, and the host saves the order only while its record holds those pins."""
    def pin(x):
        return isinstance(x, str) and (ISSUE.fullmatch(x) or CARD.fullmatch(x)) is not None
    w = 2 if a == 'order' and v[:1] == ['--was'] else 0
    if w:
        try:
            was = json.loads(v[1]) if len(v) > 1 else None
        except ValueError:
            return False
        if not (isinstance(was, list) and len(was) <= 500 and all(pin(x) for x in was)):
            return False
    return (0 if a == 'order' and not w else 1) <= len(v) - w <= (500 if a == 'order' else 50) and all(pin(x) for x in v[w:])
# A seat: the CLI that runs it, then a model as that CLI names it (OpenCode's <provider>/<model> may hold / and :; a
# Claude alias may hold [1m]), one word that starts with a letter or a digit, as conveyor.sh's control takes it.
CLIS = frozenset({'claude', 'codex', 'opencode'})
SEAT_CLIS = CLIS | {'antigravity'}  # antigravity (agy) runs every seat, as conveyor.sh's control takes it; CLIS: the bench's
MODEL = re.compile(r'[A-Za-z0-9][A-Za-z0-9._:/@\[\]-]{0,191}')
ACCOUNT = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,63}')  # an account name, as conveyor.sh's control takes it
EFFORTS = frozenset({'minimal', 'low', 'medium', 'high', 'xhigh', 'max'})  # claude's, codex's and opencode's, as conveyor.sh's EFFORTS
REPLAY_LAST = re.compile(r'[1-9][0-9]{0,3}')  # the reviews a judge replay takes, as conveyor.sh's pick replay --last takes them
KIND = re.compile(r'[A-Za-z0-9][A-Za-z0-9_-]{0,39}')  # a finding kind the judge always accepts, as conveyor.sh's control takes it
CARD_SEATS = frozenset({'builder', 'reviewer', 'judge'})  # the seats one issue keeps of its own (`conveyor.sh control card`)
KINDS_MAX = 20
# The standing kinds of routine yes, as conveyor.sh's auto standing takes them (conveyor/lib/standing.sh).
STANDING = frozenset({'asked-fix', 'review-followup', 'release-check', 'fixed-block', 'review-retry', 'shut-on-main', 'push-retry', 'first-test-retry'})
# One limit of the rule Split large issues, as conveyor.sh's split-limits takes it: a whole number of 1 or more, or default.
SPLIT_LIMIT = re.compile(r'(doneWhen|files|areas|chars)=(default|[1-9][0-9]{0,8})')
# An area rule is the pack's area prefix and a name: any label here; conveyor.sh checks the prefix.
# The rules Split large issues (split) and Pick settings (pick) take off, shadow or on. The run of Push after a combined
# test run starts after 1 to 100 landings or at a UTC time HH:MM (pushbatchwhen), on the linked or all test files (pushbatchtests).
# The rule Serena (serena) names the card sessions that start with Serena, or is off. The rule Test step (teststep) is
# on, or solo: no Test step while Cards at once is 1. The rule Follow-up depth (followupdepth) is a whole number from 1 to 5,
# and Batch card size (batchsize) one from 1 to 20. The rule Mutation checks (mutwhen) is off, test, build or both, and its minimum score (mutmin) a whole number from 1 to 100. Most and Least reviews per card (reviewsmax, reviewsmin): 1 to 50.
RULE =re.compile(r'(split|pick)=(off|shadow|on)|pushbatchwhen=(100|[1-9][0-9]?|([01][0-9]|2[0-3]):[0-5][0-9])|pushbatchtests=(linked|all)|teststep=(on|solo)|followupdepth=[1-5]|batchsize=(20|1[0-9]|[1-9])'
                  r'|mutwhen=(off|test|build|both)|mutmin=(100|[1-9][0-9]?)|reviews(max|min)=(50|[1-4][0-9]|[1-9])'
                  r'|serena=(off|(build|fix|testfix|review|judge)(,(build|fix|testfix|review|judge)){0,4})'
                  r'|(P[0-3]|followups|(?!P[0-9]+=|mut(when|min)=|reviewsm(ax|in)=|batchsize=)[A-Za-z0-9][A-Za-z0-9._:/-]{0,79})=(on|off)')
LABEL = re.compile(r'[A-Za-z0-9][A-Za-z0-9._:/-]{0,59}')
PRESET_ID = re.compile(r'[a-z0-9][a-z0-9-]{0,63}')  # a Rules preset's id, as conveyor/lib/preset.sh makes it
PRESET_VERSION = re.compile(r'[1-9][0-9]{0,8}')  # a preset's version (preset apply|save --version), as preset.sh's PRESETVER
PRESET_RULE = re.compile(r'[A-Za-z][A-Za-z0-9]{0,39}')  # a rule a preset sets, as its preview names it (preset apply --skip)
RUN_ID = re.compile(r'[0-9a-f]{12}')  # a full test run's id, as conveyor.sh's full-test anyway takes it
VERSION = re.compile(r'(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})')  # a release's, as conveyor.sh's release-run takes it
# An engine a SWE-bench run builds with, and the number of its tasks, as conveyor.sh's bench swe takes them.
BENCH_ENGINE = re.compile(r'main|v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})|[0-9a-f]{40}')
BENCH_N = re.compile(r'[1-9][0-9]{0,2}')
# One side of a Compare, as `bench swe diff` takes it: a version, or a column's results key (an arm's name, solo-<model>,
# <arm>-<engine commit>), so two arms on one engine commit are each their own side; never one that starts with -.
BENCH_SIDE = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,119}')
BENCH_ARM = re.compile(r'[a-z0-9][a-z0-9-]{0,63}')  # an arm's name, as bench swe's swe_arm takes it
BENCH_ARMS_MAX = 20  # the arms one Start or one preflight check names
BENCH_RUN = re.compile(r'r[0-9]{8}T[0-9]{6}-[0-9]{1,10}')  # a run's id, as bench swe show takes it (GET /bench)
BENCH_RUNS_MAX = 100  # the runs one Archive, Restore or Delete names
BENCH_ARMID = re.compile(r'arm-[0-9a-f]{12}')  # a saved arm's revision ID, as bench swe arms save prints it
# A Start's or a check's --settings and a saved arm's spec are each one JSON object sent as one argument, of at most
# BENCH_JSON_MAX characters. Their fields are checked here as bench swe's swe_settings and swe_armsave check their shape;
# the engine still checks what only the build machine knows (its CPUs and memory, the models the project allows).
BENCH_JSON_MAX = 4096
BENCH_CPUS_MAX = 1024
BENCH_MEMORY = re.compile(r'([1-9][0-9]{0,6})([mg])')
BENCH_SETTINGS = frozenset({'revision', 'seed', 'cpus', 'memory', 'taskTimeout'})
BENCH_SEATS = frozenset({'model', 'reviewer', 'judge', 'fix', 'testFix'})
BENCH_POLICY = frozenset({'judgeOn', 'judgeAlways', 'P0', 'P1', 'P2', 'P3'})
CONTROL_CHAR = re.compile(r'[\x00-\x1f\x7f]')


def bench_json(x):
    """The JSON object one argument holds, or None: another value, NaN or Infinity, or over BENCH_JSON_MAX characters."""
    def refuse(c):
        raise ValueError(c)
    if not isinstance(x, str) or len(x) > BENCH_JSON_MAX:
        return None
    try:
        v = json.loads(x, parse_constant=refuse)
    except (ValueError, RecursionError):
        return None
    return v if isinstance(v, dict) else None


def bench_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def bench_settings_ok(x):
    """Whether x is the settings a Start or a check shares (swe_settings): an object of revision (a full commit id),
    seed (1 to 80 characters, no control character), cpus (above 0), memory (<n>m or <n>g, 512m or more) and
    taskTimeout (a whole number of seconds, 60 to 86400), each optional, and nothing else."""
    s = bench_json(x)
    if s is None or not set(s) <= BENCH_SETTINGS:
        return False
    m = BENCH_MEMORY.fullmatch(s['memory']) if isinstance(s.get('memory'), str) else None
    t = s.get('taskTimeout', 60)
    return (('revision' not in s or (isinstance(s['revision'], str) and re.fullmatch(r'[0-9a-f]{40}', s['revision']) is not None))
            and ('seed' not in s or (isinstance(s['seed'], str) and 1 <= len(s['seed']) <= 80 and not CONTROL_CHAR.search(s['seed'])))
            and ('cpus' not in s or (bench_number(s['cpus']) and 0 < s['cpus'] <= BENCH_CPUS_MAX))
            and ('memory' not in s or (m is not None and int(m[1]) * (1024 if m[2] == 'g' else 1) >= 512))
            and bench_number(t) and 60 <= t <= 86400 and t == int(t))


def bench_one_of(v, words):
    """Whether v is one of the words (a list or an object is none of them, never a TypeError)."""
    return isinstance(v, str) and v in words


def bench_seat_ok(v):
    """One seat of a saved Conveyor arm: {cli, model, effort}, effort optional."""
    return (isinstance(v, dict) and set(v) <= {'cli', 'model', 'effort'} and bench_one_of(v.get('cli'), CLIS)
            and isinstance(v.get('model'), str) and MODEL.fullmatch(v['model']) is not None and bench_one_of(v.get('effort', 'low'), EFFORTS))


def bench_spec_ok(name, x):
    """Whether name and x are a saved arm's (`bench swe arms save`, swe_armsave): a name of 1 to 80 characters with no
    control character and no space at either end, and a spec of {kind: "conveyor", seats, rules, policy} or {kind:
    "agent", recipe, cli, model, effort}, with no other field."""
    if not (isinstance(name, str) and 1 <= len(name) <= 80 and name == name.strip() and not CONTROL_CHAR.search(name)):
        return False
    s = bench_json(x)
    if s is None:
        return False
    if s.get('kind') == 'conveyor':
        seats, policy = s.get('seats', {}), s.get('policy', {})
        return (set(s) <= {'kind', 'seats', 'rules', 'policy'} and s.get('rules', 'engine') in ('engine', 'project')
                and isinstance(seats, dict) and set(seats) <= BENCH_SEATS and all(bench_seat_ok(v) for v in seats.values())
                and isinstance(policy, dict) and set(policy) <= BENCH_POLICY
                and all(isinstance(v, bool) for k, v in policy.items() if k != 'judgeAlways')
                and (lambda j: isinstance(j, list) and len(j) <= KINDS_MAX and all(isinstance(w, str) and KIND.fullmatch(w) for w in j))(policy.get('judgeAlways', [])))
    if s.get('kind') == 'agent':
        return (set(s) <= {'kind', 'recipe', 'cli', 'model', 'effort'} and isinstance(s.get('recipe'), str)
                and BENCH_ARM.fullmatch(s['recipe']) is not None and BENCH_ARMID.fullmatch(s['recipe']) is None
                and s.get('cli') in ('claude', 'codex') and isinstance(s.get('model'), str) and MODEL.fullmatch(s['model']) is not None
                and bench_one_of(s.get('effort', 'low'), EFFORTS))
    return False
# every other action: 30 s. start outlasts conveyor.sh's 60 s `timeout 60 gh issue list` (control start), so the
# panel gets the record and not a 504 while GitHub is slow; raise it with that timeout.
DECLINED_ID = re.compile(r'd[0-9a-f]{12}')  # a line of the declined list, as conveyor.sh's declined() names it
HEALS_ID = re.compile(r'h[0-9a-f]{12}')  # an entry of the self-heals list, as conveyor.sh's healsadd() names it
DOCS_ID = re.compile(r'd[0-9a-f]{12}')  # an entry of the docs list, likewise
HEALS_HARM_MAX = 10  # the most entries one heals harm files (one card each, within the heals call limit)
# depends reads the open issues and writes the issue's body, each through gh (the write under gh-write's 60 s timeout).
CONTROL_TIMEOUT = {'approve': 120, 'decline': 120, 'retry': 60, 'unblock': 60, 'close': 60, 'close-issue': 120, 'start': 90, 'build': 60, 'heals': 60, 'depends': 120,
                   'testaction': 60, 'testmap': 60, 'test-close': 60, 'test-issue': 60, 'card-issue': 150,  # card-issue files and closes, each under gh-write's 60 s; testaction and testmap stop wait up to 40 s for the end
                   'suite-plan': 60, 'suite-plan-apply': 60, 'pattern-scan': 60,  # suite-plan and pattern-scan stop wait as testaction stop; apply waits for the control lock
                   'suite-plan-file': 600, 'pattern-scan-file': 600,  # one gh-write of up to 60 s a card filed, one after another in wave order
                   'suite-machine-check': 240,  # an ssh box's check waits for its connect, then its facts; a devbox's, for its login, its list and a box leased and given back
                   'replay': 60, 'heals-check': 120, 'heals-check-stop': 60, 'heals-fix': 120, 'heals-fix-stop': 960,  # heals-check: a copy of main (git archive); its stop waits for the runner to end. heals-fix reads the list against main's files; its stop waits up to 900 s for the run to land what passed (healsfixstop()). replay: the judge replay's estimate reads every review line of the records
                   'bench': 600,  # bench diff makes one model call a flipped task; its stop waits up to 90 s (another Stop, then the run's end)
                   'shut': 60, 'stop-card': 60, 'start-over': 120,  # shut ends the card's processes; Start over then retries it
                   'comment-retry': 120,  # gh-write and retry can each take 60 s
                   'merge-pr': 1050,  # prmerge(): landingprs (20 s), gh_write pr merge (60 s), then prmain()/prfetch() under default PUSH_TIMEOUT (900 s + 30 s kill-after) and issue closes
                   'card': 360}  # Pick for me (card <issue> pick) waits up to conveyor.sh's PICK_TIMEOUT, 300 s, for the judge
# A control waits first for the card records lock, and the loop's idle merge holds that lock while its merge runs,
# up to gh_write()'s `timeout 60 gh` (conveyor/lib/issues.sh). Each action gets that wait on top of its own time: without
# it, a slow merge made a hold, a release, Merge PR or Land as a 504 before the change was saved. Raise it with that timeout.
LOCK_WAIT = 70


def control_timeout(action):
    return CONTROL_TIMEOUT.get(action, 30) + LOCK_WAIT


DEPENDS_MAX = 20  # the issues one `control depends` names
# The condition the owner gives with their yes, or why they say no: one line of plain text.
MAX_SAID = 300


def said_ok(x, limit=MAX_SAID):
    return isinstance(x, str) and x == x.strip() and 1 <= len(x) <= limit and x.isprintable()


# GET /events.
PING = float(os.environ.get('CONVEYOR_DASHBOARD_PING') or 15)
MAX_FOLLOWERS = 20
# The feed sends each panel at most once in SEND_GAP seconds: a panel that changes again sooner is sent once, with its
# newest data, SEND_GAP seconds after its last send.
SEND_GAP = 1.0
# The parts that hold every project of the host ({repo, ..., repos, others: {repo: the same part}}, dashboard_panels.sh):
# the snapshot event holds only the shown project's (others empty; rules adds every project's model names,
# modelNames), and declined omits the full Self-heals list (heals) in favor of its compact active summary (healsSummary).
# GET /part gives the rest, one project's parts of one tab at a time (PART_TABS: the tab, then the parts it gives).
PROJECT_PARTS = ('board', 'rules', 'tests', 'bench')
PART_TABS = {'overview': ('board', 'rules'), 'rules': ('rules',), 'tests': ('tests',), 'bench': ('bench',), 'heals': ('declined',)}
# The fields such a part has at its top for the whole host, beside the steered project's own: its project list, and
# the Rules part's cores (the machine's reserved cores and test slots). Each project's data carries them.
HOST_FIELDS = ('repos', 'cores')


def part_data(p):
    """A part's data when the part could be read ({error, data} with data an object), else None."""
    return p['data'] if isinstance(p, dict) and isinstance(p.get('data'), dict) else None


def one_project(d, repo):
    """Project repo's data of a part's data d that holds every project, in the shape of the part itself: its host fields
    (HOST_FIELDS, those d has) and no others. None when d holds no such project."""
    if d.get('repo') == repo:
        return dict(d, others={})
    o = d.get('others')
    if not isinstance(o, dict) or not isinstance(o.get(repo), dict):
        return None
    return dict(o[repo], **{k: d[k] for k in HOST_FIELDS if k in d}, others={})


def heals_summary(heals):
    """Compact active-entry counts of the declined part's heals list ({active, byRepo: {repo: count}}): counts each
    project's live Self-heals entries (not docs or dropped), so cut snapshots paint the badge without fetching heals."""
    active, by_repo = 0, {}
    for x in heals:
        if not isinstance(x, dict):
            continue
        entries = x.get('entries')
        n = sum(1 for e in entries if isinstance(e, dict)) if isinstance(entries, list) else 0
        active += n
        r = x.get('repo')
        if isinstance(r, str) and r:
            by_repo[r] = by_repo.get(r, 0) + n
    return {'active': active, 'byRepo': by_repo}


def shown_only(panels, repo=None):
    """data.js's panels as the snapshot event sends them to a page that shows project repo (None: the part itself, the
    project the Board steers): each part of PROJECT_PARTS with that project's data alone (one_project; the part itself
    when it holds no such project), with every project's model names on rules (model_names), and declined with no
    heals plus its compact healsSummary when heals is a list. Every other part, and a part not read, as it is."""
    out = dict(panels)
    for k in PROJECT_PARTS + ('declined',):
        d = part_data(out.get(k))
        if d is not None and k == 'declined':
            cut = {x: v for x, v in d.items() if x not in ('heals', 'healsSummary')}
            if isinstance(d.get('heals'), list):
                cut['healsSummary'] = heals_summary(d['heals'])
            out[k] = dict(out[k], data=cut)
        elif d is not None and 'others' in d:
            out[k] = dict(out[k], data=(repo and one_project(d, repo)) or dict(d, others={}))
            if k == 'rules':
                out[k]['data'] = dict(out[k]['data'], modelNames=model_names(d))
    return out


def model_names(d):
    """Each project's model names of the Rules part's data d ({repo: {overrides, names}}, from its prices): the page
    names a card's model by its own project's pack (app-text.js modelName), and the Belt shows every project's cards
    while the snapshot holds the shown project's prices alone."""
    o = d.get('others') if isinstance(d.get('others'), dict) else {}
    every = [(d.get('repo'), d)] + list(o.items())
    return {r: {x: v['prices'].get(x) for x in ('overrides', 'names')} for r, v in every
            if isinstance(r, str) and isinstance(v, dict) and isinstance(v.get('prices'), dict)}


def part_of(panels, repo, tab):
    """GET /part's panels for one project's tab (PART_TABS), each part in the snapshot event's shape: a project's part
    as the shown project's is (its repos, no others); heals, the declined part's Self-heals list of every project (the
    Self-heals tab lists each project's entries). A part that could not be read is given as it is. None when the
    project is not one of the host's (the repos the parts of PROJECT_PARTS name), or a part does not hold it."""
    lists = [part_data(panels.get(k)) for k in PROJECT_PARTS]
    if not any(isinstance(d, dict) and isinstance(d.get('repos'), list) and repo in d['repos'] for d in lists):
        return None
    out = {}
    for k in PART_TABS[tab]:
        p, d = panels.get(k), part_data(panels.get(k))
        if d is None:
            out[k] = p if isinstance(p, dict) else {'error': f'data.js has no {k} part', 'data': None}
        elif k == 'declined':
            heals = d.get('heals')
            out[k] = {'error': None, 'data': {'heals': heals}} if isinstance(heals, list) else {'error': 'the declined part has no Self-heals list', 'data': None}
        elif (v := one_project(d, repo)) is not None:
            out[k] = {'error': p.get('error'), 'data': v}
        else:
            return None
    return out


class Events:
    """One feed version's events as the bytes sent: each is encoded by the first follower that sends it and kept for
    every other follower of that version."""

    def __init__(self, data, revs, run=None):
        # threading is the server's, run in this namespace: globals() names it where a linter reads this file alone.
        self.data, self.revs, self.run, self.done, self.lock = data, revs, run, {}, globals()['threading'].Lock()

    def event(self, kind, key=None):
        """The snapshot, a panel's event (key: its id) or the updated event, encoded once. The snapshot adds `revs`
        (panel id -> rev) beside the panels, and `revsRun`, the Feed's run they count in (revs of two runs name
        different parts); a panel event its panel's `rev`: the panels keep data.js's shape. The snapshot (key: the
        project the page shows, or None) holds only that project's parts (shown_only): the page asks GET /part for
        another's."""
        with self.lock:
            if (kind, key) not in self.done:
                d = self.data
                body = (dict(d, panels=shown_only(d['panels'], key), revs=self.revs, revsRun=self.run) if kind == 'snapshot' else
                        {'id': key, 'part': d['panels'][key], 'rev': self.revs[key],'updatedAt': d.get('updatedAt')}
                        if kind == 'panel' else
                        {'updatedAt': d.get('updatedAt')})
                self.done[(kind, key)] = ('event: %s\ndata: %s\n\n' % (kind, json.dumps(body, separators=(',', ':')))).encode()
            return self.done[(kind, key)]


class Feed:
    """data.js as the page's live feed: one thread looks at the file every 0.2 s while at least one /events follower
    is connected (sleeping when none are, so an idle server skips parsing and panel serialization) and, when it
    changed, reads it whole; on-demand callers (GET /part, GET /bench, and each new /events follower) refresh
    synchronously via look(), and every /events client waits on the one condition for a newer version. Each panel's
    text (sorted keys), which a client compares to find the panels that changed, is worked out here once a version,
    not once a client; so is each event a client sends (Events). Each panel id has a rev, 1 at its first load and
    raised by 1 at each load where its text differs from the last load's (or the last load had no such panel): ranks
    holds the last rev of every id seen, so a panel that comes back never gets a rev a page has seen."""

    def __init__(self, directory):
        self.path = os.path.join(directory, 'data.js')
        self.cond = threading.Condition()
        self.version, self.data, self.texts, self.events, self.seen = 0, None, None, None, None
        self.ranks = {}
        # revs_run: names this Feed's revs, which count from 1 again in a server started again (Events, revsRun).
        self.revs_run = os.urandom(8).hex()
        # read: each panel's text at the last load. texts: the text a follower was last sent, which lags read for a
        # panel held. sent: panel id -> time.monotonic() of its last send. gap: the seconds a panel waits after a send
        # before it is sent again; run() sets it to SEND_GAP, and a caller that only looks sends every change at once.
        self.read, self.sent, self.gap = None, {}, 0.0
        self.followers = 0
        self.stopped = False
        # threading is the server's, run in this namespace: globals() names it where a linter reads this file alone.
        self.loading = globals()['threading'].Lock()

    def follow(self):
        """Registers one SSE follower (up to MAX_FOLLOWERS) and wakes run() when the first attaches; False at cap."""
        with self.cond:
            if self.followers >= MAX_FOLLOWERS:
                return False
            self.followers += 1
            if self.followers == 1:
                self.cond.notify_all()
            return True

    def unfollow(self):
        """Removes one SSE follower and wakes run() when the last leaves so it sleeps while idle."""
        with self.cond:
            self.followers -= 1
            if self.followers == 0:
                self.cond.notify_all()

    def stop(self):
        """Stops the background loop (run()), waking it if idle or sleeping between ticks."""
        with self.cond:
            self.stopped = True
            self.cond.notify_all()

    def look(self):
        # The feed's thread, GET /part, bench_tag() and each new /events page look: under one lock, a second look at a
        # new data.js waits for the first and finds it read, so the file is parsed and its version counted once, not
        # once a caller.
        with self.loading:
            self.load()

    def load(self):
        try:
            st = os.stat(self.path)
            key = (st.st_mtime_ns, st.st_size, st.st_ino)
        except OSError:
            return
        if key == self.seen:
            return
        try:
            with open(self.path, encoding='utf-8') as f:
                # The key of the file read: one put in place since the stat above is not saved under the old file's key,
                # which would read the same data again at the next look.
                st = os.fstat(f.fileno())
                key = (st.st_mtime_ns, st.st_size, st.st_ino)
                if key == self.seen:
                    return
                text = f.read()
            data = json.loads(text[text.index('{'):text.rindex('}') + 1])
        except (OSError, ValueError):
            return  # half a file, or none: the next look reads it again
        if not isinstance(data, dict) or not isinstance(data.get('panels'), dict):
            return
        texts = {k: json.dumps(v, sort_keys=True) for k, v in data['panels'].items()}
        last = self.read or {}
        for k, t in texts.items():
            if last.get(k) != t:
                self.ranks[k] = self.ranks.get(k, 0) + 1
        revs = {k: self.ranks[k] for k in texts}
        with self.cond:
            self.seen, self.data, self.events, self.read = key, data, Events(data, revs, self.revs_run), texts
            self.texts, self.version = self.publish(time.monotonic()), self.version + 1
            self.cond.notify_all()

    def publish(self, now):
        """The texts a follower compares, from the last load's: a panel sent less than `gap` seconds ago keeps the text
        it was sent with, so it is held and not sent again; any other changed panel is sent now. A panel's event
        carries its part from the newest load, so a held panel is sent at the end of its gap with its newest data."""
        last, out = self.texts or {}, {}
        for k, t in self.read.items():
            if k in last and last[k] != t and now - self.sent[k] < self.gap:
                out[k] = last[k]
                continue
            if last.get(k) != t:
                self.sent[k] = now
            out[k] = t
        return out

    def release(self):
        """Sends the held panels whose gap has ended, as a new version of the same load. The seconds until the next
        held panel's gap ends, or None when no panel is held."""
        with self.loading, self.cond:
            if not self.texts or self.texts == self.read:
                return None
            now = time.monotonic()
            texts = self.publish(now)
            if texts != self.texts:
                self.texts, self.version = texts, self.version + 1
                self.cond.notify_all()
            held = [self.sent[k] + self.gap - now for k, t in texts.items() if self.read.get(k) != t]
            return max(0.0, min(held)) if held else None

    def run(self):
        self.gap = SEND_GAP
        while True:
            with self.cond:
                self.cond.wait_for(lambda: self.followers > 0 or self.stopped)
                if self.stopped:
                    return
            self.look()
            due = self.release()
            delay = 0.2 if due is None else min(0.2, due)
            with self.cond:
                self.cond.wait_for(lambda: self.stopped or self.followers == 0, delay)

    def wait(self, version, timeout):
        """(version, data, texts, events, read): the newest, once it is newer than `version` or `timeout` seconds have
        gone; texts holds each panel's text as last sent, events its Events, and read each panel's text in data, as the
        snapshot sends it (it differs from texts for a panel held)."""
        with self.cond:
            self.cond.wait_for(lambda: self.version != version, timeout)
            return self.version, self.data, self.texts, self.events, self.read


FEED = [None]

# The files sent gzip-compressed to a browser that takes gzip; GZIPPED: path -> (version, its compressed bytes) (gzipped).
GZIP_TYPES = ('.js', '.css', '.html', '.json')
GZIPPED = {}
GZIP_LOCK = threading.Lock()

# GET /history: one dashboard.sh --history at a time per served folder (a second ask waits for it, then gets the copy
# it kept, with no host read): folder -> its lock. And each folder's count of POST /control actions taken: a build that
# one was taken beside drops the key it kept, as its copy may be from before the action.
HISTORY_LOCKS = {}
HISTORY_DROPS = {}
HISTORY_LOCK = threading.Lock()
# ledger_key(): cached live-feed ledger key per served folder, keyed by stream.json's stat identity
# (st_mtime_ns, st_size, st_ino): folder -> (sig, key).
LEDGER_KEYS = {}
LEDGER_LOCK = globals()['threading'].Lock()


def accepts_gzip(header):
    """Whether an Accept-Encoding header takes gzip: named with a q that is not 0, or, when gzip is not named, `*` so."""
    qs = {}
    for item in (header or '').split(','):
        name, _, params = item.partition(';')
        q = params.strip().lower()
        try:
            qs[name.strip().lower()] = float(q[2:]) if q.startswith('q=') else 1.0
        except ValueError:
            qs[name.strip().lower()] = 0.0
    return qs.get('gzip', qs.get('*', 0.0)) > 0


def etag(st, zipped):
    """A served file's ETag, from its os.stat st: a rewrite changes it even within the second Last-Modified counts in.
    The gzip-compressed copy is another representation of the file, so it has its own tag."""
    return '"%x-%x-%x%s"' % (st.st_mtime_ns, st.st_size, st.st_ino, '-gz' if zipped else '')


def etag_matches(header, tag):
    """Whether an If-None-Match header names tag (or is `*`), by the weak comparison that header uses."""
    for item in (header or '').split(','):
        item = item.strip()
        if item == '*' or (item[2:] if item.startswith('W/') else item) == tag:
            return True
    return False


def gzipped(path, version, body=None):
    """The gzip bytes of the file at path in its version, or of body (its text): kept while it holds, never for path None."""
    if path is not None:
        with GZIP_LOCK:
            kept = GZIPPED.get(path)
        if kept and kept[0] == version:
            return kept[1]
    if body is None:
        with open(path, 'rb') as f:
            body = f.read()
    body = globals()['gzip'].compress(body, compresslevel=6, mtime=0)  # the server's gzip: this part runs in its namespace
    if path is not None:
        with GZIP_LOCK:
            GZIPPED[path] = (version, body)
    return body


def history_lock(directory):
    """The lock of GET /history's builds for the served folder directory, and its count of POST /control actions taken."""
    d = os.path.realpath(directory)
    with HISTORY_LOCK:
        return HISTORY_LOCKS.setdefault(d, threading.Lock()), HISTORY_DROPS.get(d, 0)


def drop_history_key(directory):
    """POST /control took an action: dashboard.sh --history's kept copy and its ledger key (cache/history.json and
    cache/history.key in the served folder, its OUT) are dropped, so the next GET /history builds the history again,
    with the live feed or without it."""
    d = os.path.realpath(directory)
    with HISTORY_LOCK:
        HISTORY_DROPS[d] = HISTORY_DROPS.get(d, 0) + 1
    for name in ('history.key', 'history.json'):  # the key first: a reader takes the key before the copy (kept_history)
        try:
            os.remove(os.path.join(directory, 'cache', name))
        except OSError:
            pass


def _parse_ledger_key(f):
    """Extract the ledger key from an open stream.json file, or None when invalid."""
    feed = json.load(f)
    if not isinstance(feed.get('stream'), dict):
        return None
    key = [{'repo': r.get('repo'), 'h': (r.get('snap') or {}).get('historySum'), 'day': (r.get('snap') or {}).get('day')}
           for r in feed['records']]
    return key if all(isinstance(r['h'], str) for r in key) else None


def ledger_key(directory):
    """dashboard.sh's ledger_key of the live feed (stream.json in the served folder), as a list: each record's repo,
    snapshot historySum and day. None when the feed is not fresh (its stream_conv: the newer of stream.json and stream-alive.json is past STREAM_FRESH) or a record has no historySum.
    The extracted key is cached per served folder by stream.json's stat identity (mtime_ns, size, inode)."""
    d = os.path.realpath(directory)
    path = os.path.join(directory, 'stream.json')
    try:
        st = os.stat(path)
    except OSError:
        with LEDGER_LOCK:
            LEDGER_KEYS.pop(d, None)
        return None
    alive = 0
    try:
        alive = os.stat(os.path.join(directory, 'stream-alive.json')).st_mtime
    except OSError:
        pass
    if time.time() - max(st.st_mtime, alive) > STREAM_FRESH:
        return None
    sig = (st.st_mtime_ns, st.st_size, st.st_ino)
    with LEDGER_LOCK:
        kept = LEDGER_KEYS.get(d)
    if kept is not None and kept[0] == sig:
        return [dict(r) for r in kept[1]]
    try:
        with open(path, 'rb') as f:
            fst = os.fstat(f.fileno())
            fsig = (fst.st_mtime_ns, fst.st_size, fst.st_ino)
            if fsig != sig and time.time() - max(fst.st_mtime, alive) > STREAM_FRESH:
                return None
            with LEDGER_LOCK:
                kept = LEDGER_KEYS.get(d)
            if kept is not None and kept[0] == fsig:
                return [dict(r) for r in kept[1]]
            key = _parse_ledger_key(f)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        key = None
    if key is None:
        with LEDGER_LOCK:
            LEDGER_KEYS.pop(d, None)
        return None
    with LEDGER_LOCK:
        LEDGER_KEYS[d] = (fsig, key)
    return [dict(r) for r in key]


def kept_history(directory, inm=None, zipped=False):
    """dashboard.sh --history's kept copy (cache/history.json) and its ETag, while that script would print it with no
    host read: its kept key (cache/history.key) is the live feed's ledger key, or, with no key, the copy is under
    HISTORY_TTL seconds old. Else None. An If-None-Match inm that names the ETag: (None, tag), with no read of the copy."""
    copy = os.path.join(directory, 'cache', 'history.json')
    key = ledger_key(directory)
    try:
        if key is None:
            kept = b''
            if time.time() - os.stat(copy).st_mtime >= HISTORY_TTL:
                return None
        else:
            # The key before the copy: dashboard.sh writes the copy, then its key, and a drop removes the key first,
            # so a copy read after a matching key is never one from before it.
            with open(os.path.join(directory, 'cache', 'history.key'), 'rb') as f:
                kept = f.read()
            if json.loads(kept) != key:
                return None
        with open(copy, 'rb') as f:  # the key and the etag() of the bytes read: each copy is moved in, with a new one
            tag = f'"{globals()["hashlib"].sha256(kept).hexdigest()[:16]}-{etag(os.fstat(f.fileno()), zipped)[1:]}'
            if etag_matches(inm, tag):  # the copy (tens of MB) is not read
                return None, tag
            body = f.read()
        if not isinstance(json.loads(body), dict):
            return None
    except (OSError, ValueError):
        return None
    return body, tag


def pick_model_ok(x):
    """Whether x is one model of a seat's pick list as `conveyor.sh pick models` takes it: <model>, or
    <model>=<min>-<max> with either bound empty (none on that side) or an effort word. The command checks that the seat
    allows the model and that its program takes the efforts."""
    if not isinstance(x, str):
        return False
    m, eq, r = x.partition('=')
    if MODEL.fullmatch(m) is None:
        return False
    if not eq:
        return True
    lo, dash, hi = r.partition('-')
    return dash == '-' and all(e == '' or e in EFFORTS for e in (lo, hi))


PART_DONE_WHEN = 2500  # the most characters of the Done-when items Needs you sends for a split part: 3 bytes each still fit MAX_CONTROL_BODY
PART_ITEM = re.compile(r'- \S.*')  # one Done-when item, as partamend() (conveyor/lib/partwait.sh) reads it


def part_ok(v):
    """Whether v is the one shape of POST /control action part: <card id of no issue> amend <items>, the items one
    `- <text>` a line (blank lines between them allowed), printable, at most PART_DONE_WHEN characters. Any other
    shape is refused; partamend() checks the items again (their count and length) and the card."""
    if len(v) != 3 or REDCARD.fullmatch(v[0]) is None or v[1] != 'amend':
        return False
    lines = [x for x in v[2].split('\n') if x.strip()]
    return 0 < len(lines) and len(v[2]) <= PART_DONE_WHEN and all(x.isprintable() and PART_ITEM.fullmatch(x) for x in lines)


def part_script(args, conv):
    """The command of one checked part action: the items put in a file of their own on the host for `conveyor.sh part
    <card id> amend --done-when <file>`, then removed."""
    q = globals()['shlex'].quote  # the server's import: this part runs in its namespace
    return (f'f=$(mktemp) || exit 1; printf "%s\\n" {q(args[2])} > "$f"; {conv} part {q(args[0])} amend --done-when "$f"; '
            'rc=$?; rm -f "$f"; exit $rc')


# The Tests page's suite plan (an admin's alone; conveyor/lib/suiteplan.sh checks each value again): suite-plan [--target
# <min>] starts `testaction suite-plan`, suite-plan stop <id> stops it (`testaction suite-plan stop`: testaction stop,
# a member's, refuses a plan); suite-plan-apply <id> <setting>... sets the
# plan's TOGGLE values of the settings checked (`suite-plan apply`: the values are the record's, never sent);
# suite-plan-file <id> [--cards <n>,...] [--edit <n> <title> <body>]... files the cards selected, each edited one with
# the title and text sent (`suite-plan file`). Its edited texts may pass MAX_CONTROL_BODY, up to SUITE_FILE_BODY; the
# host reads them on stdin (file_stdin(), the patterns part).
SUITE_FILE_BODY = 4 * MAX_CONTROL_BODY
SUITE_CARDS = re.compile(r'[1-9][0-9]{0,2}(,[1-9][0-9]{0,2})*')  # the card numbers of a plan, as spfile() takes them
SUITE_SETTING = re.compile(r'[A-Za-z][A-Za-z.]{0,39}')  # a setting's name; the host takes only the ones a plan can set


def suite_plan_ok(a, v):
    """Whether the args are one suite plan action's (a: suite-plan, suite-plan-apply or suite-plan-file)."""
    if a == 'suite-plan':
        return v == [] or (len(v) == 2 and ((v[0] == '--target' and re.fullmatch(r'[1-9][0-9]{0,3}', v[1]) is not None)
                                            or (v[0] == 'stop' and RUN_ID.fullmatch(v[1]) is not None)))
    if a == 'suite-plan-apply':
        return len(v) >= 2 and RUN_ID.fullmatch(v[0]) is not None and len(set(v[1:])) == len(v) - 1 and all(SUITE_SETTING.fullmatch(x) for x in v[1:])
    return a == 'suite-plan-file' and len(v) >= 1 and RUN_ID.fullmatch(v[0]) is not None and suite_file_rest_ok(v[1:])


def suite_file_rest_ok(v):
    """Whether v is --cards <n>,... at most once and --edit <n> <title> <body> at most once a card: a title of one line
    as a test-issue's, a text of printable lines with a character that is not a space."""
    cards, edited = False, set()
    while v:
        if v[0] == '--cards' and not cards and len(v) >= 2 and SUITE_CARDS.fullmatch(v[1]):
            cards, v = True, v[2:]
        elif (v[0] == '--edit' and len(v) >= 4 and re.fullmatch(r'[1-9][0-9]{0,2}', v[1]) and v[1] not in edited
              and said_ok(v[2]) and len(v[2]) <= globals()['TEST_ISSUE_TITLE'] and v[3].strip() and all(x.isprintable() for x in v[3].split('\n'))):
            edited.add(v[1])
            v = v[4:]
        else:
            return False
    return True


def suite_plan_script(action, args, conv, home):
    """The command of one checked suite plan action, or of a pattern scan's filing. Filing runs in the record's checkout <home> (gh finds its
    repository there), with no Foreman mark, as test-issue's: the owner pressed the button."""
    q = globals()['shlex'].quote  # the server's import: this part runs in its namespace
    if action == 'suite-plan':  # stop <id> too: testaction suite-plan stop <id>
        return f'{conv} testaction suite-plan {" ".join(q(x) for x in args)}'.rstrip()
    if action == 'suite-plan-apply':
        return f'{conv} suite-plan apply {" ".join(q(x) for x in args)}'
    return f'cd {q(home)} || exit 1; mapfile -d "" -t a || exit 1; CONVEYOR_FOREMAN= CLAUDE_CODE_SESSION_ID= {conv} {action.removesuffix("-file")} file "${{a[@]}}"'  # suite-plan-file, or pattern-scan-file (pattern_scan_script()); its arguments on stdin (file_stdin(), the patterns part)


def preset_script(args, conv):
    """The command of one checked `conveyor.sh preset` action (the Rules tab's presets). An import's file is the text
    the page read: put in a file of its own on the host for the command, then removed."""
    q = globals()['shlex'].quote  # the server's import: this part runs in its namespace
    if args[0] == 'import':
        return f'f=$(mktemp) || exit 1; printf %s {q(args[1])} > "$f"; {conv} preset import "$f"; rc=$?; rm -f "$f"; exit $rc'
    return f'{conv} preset ' + ' '.join(q(x) for x in args)
