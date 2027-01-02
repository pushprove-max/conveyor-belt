# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the shared paths, host cache, request limits, login settings, benchmark checks,
# compressed files and kept history.
import gzip
import hashlib
import json
import os
import re
import shlex
import sys
import threading
import time
import unicodedata
import zoneinfo

import dashboard_hostcache as HOSTCACHE  # noqa: F401

HERE = os.path.dirname(os.path.abspath(__file__))

REFUSALS = {
    400: 'Check the JSON and the required fields.',
    403: 'Check the POST address and send the request as application/json.',
    404: 'The Board could not find that page, file or action.',
    413: 'The request is too large or has no valid length.',
}

# An answer is {id, answer, askedAt, repo}, each checked before decision.sh sees it; repo is the host file's record
# whose ledger holds the decision.
MAX_ANSWER_BODY = 4096
MAX_TIME_BODY = 64     # POST /time: {"time": "24-hour"}
MAX_OPEN_BODY = 64     # POST /open-at-start: {"openAtStart": false}
MAX_DISMISS_BODY = 16384  # POST /plugin-dismiss and /plugin-preview: {file, line}, one note of plugin-bugs.md
MAX_FILE_BODY = 65536  # POST /plugin-file: {file, line, title, body, accepted?}, the note, edited issue and optional accepted hits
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
DONEWHEN_LIMIT = 90    # GET /donewhen, /excerpts, /reviews and /diff: dashboard.sh's one ssh command (its SSH_LIMIT, 60 s) and its check
SHOT_LIMIT = 90        # GET /shot: dashboard.sh --shot's one ssh command (its SSH_LIMIT, 60 s)
# GET /shot: a screenshot a card kept, named by its content (keepshots(), lib/push.sh); the card is a CARD id.
SHOT = re.compile(r'([0-9a-f]{40,64})\.(png|jpg|gif|webp)')
SHOT_TYPES = {'png': 'image/png', 'jpg': 'image/jpeg', 'gif': 'image/gif', 'webp': 'image/webp'}
TERM_MEDIA_MAX_BYTES = 25 * 1024 * 1024  # 25 MiB limit for pasted, uploaded, displayed, and transcript media
BENCH_LIMIT = 90       # GET /bench: dashboard.sh --bench's one ssh command (its SSH_LIMIT, 60 s) and its check
ANSWER_KEYS = {'id', 'answer', 'askedAt', 'repo'}
DECISION_ID = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,119}$')
ASKED_AT = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')
# Keep login and unsent records in their original folder when the ruling log moves.
_LOG_OVERRIDE = os.environ.get('CONVEYOR_RULING_LOG')
_BOARD_STORE = os.path.dirname(_LOG_OVERRIDE) if _LOG_OVERRIDE else os.path.expanduser('~/.claude/rulings')


def _ensure_conveyor_path():
    conveyor_dir = os.path.join(os.path.dirname(os.path.dirname(HERE)), 'conveyor')
    if conveyor_dir not in sys.path:
        sys.path.insert(0, conveyor_dir)


def retrynotes():
    """Import conveyor/pylib/retrynotes.py directly as the single source of truth for strict JSON and notes validation."""
    _ensure_conveyor_path()
    from pylib import retrynotes as rn
    return rn


def rulings_path(board_main):
    """Resolve the picker log only when the Board writes a ruling."""
    if _LOG_OVERRIDE:
        return _LOG_OVERRIDE
    _ensure_conveyor_path()
    from pylib.control.core import rulings_log
    try:
        path = rulings_log(board_main())
    except ValueError as e:
        raise OSError(f'cannot locate the ruling log: {e}') from e
    os.makedirs(os.path.dirname(path), exist_ok=True)
    return path


def load_auth_store(path):
    """Parse the login store JSON object strictly; raise OSError when unreadable or invalid."""
    rn = retrynotes()
    with open(path, encoding='utf-8') as f:
        try:
            store = json.load(f, parse_constant=rn._reject_constant)
        except (ValueError, RecursionError) as e:
            raise OSError(f'login store {path} is not valid JSON ({e})') from e
    if not isinstance(store, dict):
        raise OSError(f'login store {path} is not a JSON object')
    return store


# Records an earlier version kept for an answer it could not pass on to main; none is written now.
UNSENT = os.path.join(_BOARD_STORE, 'dashboard-unsent')
ET = zoneinfo.ZoneInfo('America/New_York')
# The login store and certificate stay outside the served folder.
AUTH = os.environ.get('CONVEYOR_DASHBOARD_AUTH') or os.path.join(_BOARD_STORE, 'dashboard-auth.json')
TLS = os.path.join(os.path.dirname(AUTH), 'dashboard-tls')
CERT, KEY = os.path.join(TLS, 'cert.pem'), os.path.join(TLS, 'key.pem')
AUDIT = os.path.join(os.path.dirname(AUTH), 'dashboard-audit.jsonl')
# The only routes a caller without a login may use (the login, and the setup link's page), and POST /logout, which
# ends only the login its own cookies name. Every other method and path is behind authed().
PUBLIC = frozenset({(m, p) for p in ('/login', '/setup') for m in ('GET', 'HEAD', 'POST')}
                   | {(m, '/login.html') for m in ('GET', 'HEAD')})
# The files the login and password setup pages load before there is a login.
LOGIN_FILES = frozenset({'/login.css', '/icon.svg', '/icon-180.png', '/icon-192.png', '/icon-512.png',
                         '/manifest.webmanifest', '/login.js', '/focus.js', '/refusals.js', '/parts/ct-push.js'})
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
<script src="/refusals.js"></script>
<script>f.onsubmit = async e => {
  e.preventDefault(); const d = new FormData(f);
  if (d.get('password') !== d.get('again')) { m.textContent = 'the two passwords differ'; return; }
  const r = await fetch('/setup', {method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({token: location.hash.slice(1), password: d.get('password')})});
  if (r.ok) location = '/login';
  else m.textContent = await r.text();
};</script>
'''
# POST /control is {action, args, repo}: an action of `conveyor.sh control`, or record (no args: `conveyor.sh control`
# alone, the record as it is now; no ruling row), decide, comment-retry, shut, skip-tests, undo-auto,
# skip-github of a card that waits on GitHub (the belt's Land without it, an admin's alone: `conveyor.sh github-checks skip <card> --by <Board user>`),
# or approve, decline, retry (also with --land, --usd or --no-decision; with --fresh:
# a blocked card's Fix, by its issue, or a blocked split part's Retry fresh, by its card id), unblock (a blocked card's Hold: `conveyor.sh unblock <issue> --hold`) or close of a card, or close-issue of one issue (the Queue page's Close issue),
# or build of a declined finding (the Declined panel's "File as issue": the id of its line in the record's declined list),
# or dismiss of declined findings (its "Dismiss" and "Dismiss all shown": the ids of their lines),
# or heals batch of an area's entries of the self-heals list (its Self-heals list's "File a batch card": the area, - for none),
# or heals docs of an area's entries of the docs list (its Docs list's "File a docs sweep card": the area, - for none),
# or heals <step> <model> [<effort>] | default (the Rules tab's Self-heals rows: `conveyor.sh control heals`), or heals harm or heals drop of entries of the self-heals list (the Self-heals page's "Move up to harm" and "Drop now": their ids),or heals fixed or heals keep of entries a check marked fixed-unchanged (the Last check's "Drop as fixed" and "Keep (clear the mark)": `heals fixed`, `heals check keep`), or heals-check or heals-check-stop (the Self-heals tab's "Check which are fixed" and "Stop check": `heals check`, `heals check stop <run id>`), or heals-fix or heals-fix-stop (its "Fix comments with Haiku" and "Stop the fix run": `heals fix`, `heals fix stop <run id>`),
# or depends (the Board's "Depends on…": `conveyor.sh control depends`, which writes the issue's Depends on: line on GitHub),
# or card (a card's Settings: `conveyor.sh control card`, one issue's own builder, reviewer or judge; and its Pick for
# me, `control card <issue> pick`, whose answer is the judge's settings, changing nothing),
# or full-test (the Rules tab's Run full test suite and Push landed: `conveyor.sh full-test [push]`),
# or push-now (the Control tab's Push now: `conveyor.sh push-now`, what landed pushed with no full test run),
# or push-anyway (Push anyway: `conveyor.sh push-anyway --at <commit>`, the newest landed commit the page showed, pushed
# with no test run, a running push or the full suite of Push landed stopped first),
# or replay (the Cost panel's judge replay study: `conveyor.sh pick replay judge <model> [<effort>] [--last <n>]
# [--estimate]`; the estimate answers its JSON, a run starts on the host and answers that it started),
# or merge-pr (the Control tab's Merge: `conveyor.sh pr merge <n> [--time <zone>]`, the open pull request of Land as pr
# merged now; the browser's time zone, which a refusal by GitHub's limit gives its reset time in),
# or release-run (the Release panel's buttons and Stop: `conveyor.sh release-run [prep] <version> | release-run stop <version> | release-run stop <since>`,
# Run it again: `release-run deploy again <version>`, File a fix card: `release-run fixcards <version> deploy <release run>`, and Release anyway: `release-run anyway <version> --by <Board user>`),
# or test-settings (the Tests page's limits, and one file's "slow on purpose" mark: `conveyor.sh test-settings`),
# or standing (the Rules tab's Done without asking: one standing kind of routine yes on or off, `conveyor.sh auto standing`),
# or prices (the Rules tab's Model prices: one model's price set or cleared, a model added or removed, its display name
# or an alias: `conveyor.sh prices`),
# or pick-models (the Rules tab's Pick settings: one seat's models, each with its effort range, set or cleared,
# `conveyor.sh pick models`),
# or split-limits (the Rules tab's limit rows under Split large issues: one to five of the limits set to a whole number
# or to the schema's default, `conveyor.sh split-limits`),
# or testmap (the Tests page's Build the test map, Update the test map and its Stop: `conveyor.sh testmap build | update | stop`; an admin's alone),
# or bench (the Benchmarks tab: Start, Stop, List versions, an arm's preflight, an arm saved, Compare, and Archive,
# Restore and Delete of runs: `conveyor.sh bench swe <n> [--solo | [--arm <arm>]... [--task <id>] [--engine <version>]] [--settings
# <json>] [--again] | stop [<run id>] | runs archive|restore|delete <run id>... | versions | arms check
# [--settings <json>] <arm>... | arms save <name> <spec json> | diff <A> <B> [--json] [--no-readings | --readings <task>...]`, an arm being a host arm's name or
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
# an admin's alone: suite_plan_ok(), below), pattern-scan, pattern-scan-file and pattern-scan-dismiss (the Commit Pattern Scan, an admin's alone: dashboard_server_patterns.py), release-scan-dismiss, release-scan-keep and release-scan-file (the Diff Scan's Dismiss, Keep and File a fix card: `conveyor.sh release-scan dismiss | keep | file`, dashboard_server_patterns.py), spine (the Rules tab's Card Spine: `conveyor.sh tests spine add|remove`, dashboard_server_spine.py), tests-reset (the Tests page's Suite reset: `conveyor.sh tests reset report --board | save | apply`; save and apply an admin's alone: dashboard_server_testsreset.py), tests-trim (the Tests page's Trim Tests: `conveyor.sh tests trim scan | stop | save | cards | back`, an admin's alone: dashboard_server_teststrim.py),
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
                        'dep-guard', 'land-as', 'pr-merge', 'push-check', 'push-tests-on', 'push-ci', 'fix-session', 'build-prompt'})
# The engine's default rules file, read once per path by setup_rule_names() so a rule added to control-defaults.json
# needs no edit here. Any name not in its rules object (nor in SETUP_PACK_RULES) is an area of the row Never build.
CONTROL_DEFAULTS = os.path.join(os.path.dirname(os.path.dirname(HERE)), 'conveyor', 'lib', 'control-defaults.json')
# The pack-backed review rules are not keys of rules in control-defaults.json (their defaults live in pack.schema.json),
# so keep them named explicitly rather than mapping them to never.
SETUP_PACK_RULES = frozenset({'reviewsmax', 'reviewsmin', 'minorstop'})
_SETUP_RULES = None  # (path, frozenset[str]) once read from CONTROL_DEFAULTS


def setup_rule_names():
    """The rule keys of rules in CONTROL_DEFAULTS, read once per path; raises ValueError when the file cannot be read
    or does not hold a non-empty rules object of non-empty string keys."""
    global _SETUP_RULES
    path = CONTROL_DEFAULTS
    cached = _SETUP_RULES
    if cached is not None and cached[0] == path:
        return cached[1]
    try:
        with open(path, encoding='utf-8') as f:
            data = json.load(f)
    except (OSError, ValueError) as e:
        raise ValueError(f'cannot read {path}: {e}') from e
    rules = data.get('rules') if isinstance(data, dict) else None
    if not isinstance(rules, dict) or not rules or not all(isinstance(k, str) and k for k in rules):
        raise ValueError(f'cannot read {path}: expected a non-empty "rules" object of string keys')
    names = frozenset(rules)
    _SETUP_RULES = (path, names)
    return names


def setup_rules(action, args):
    """The Setup box's rule keys, as onboarded.rules names them, that the action (checked by control_ok) changes, in
    its order: [] for onboarded, the setup's own record; None for an action the Setup box never sends."""
    if action == 'cap':  # a cap without keep drops the lanes past it, their kinds with them (`control cap`)
        return ['cap'] if args[1:] == ['keep'] else ['cap', 'lanes']
    one = {'onboarded': [], 'guard-5h': ['guard5h'], 'codex-guard': ['codexGuard'], 'codex-guard-5h': ['codexGuard5h'], 'model': ['builder'], 'suite-machine': ['suite'], 'pick-models': ['pick']}.get(action)
    if one is not None or action in SETUP_SAME:
        return [action] if one is None else one
    if action == 'start':
        return ['start-collaborator' if args[:1] == ['collaborator'] else 'start']
    if action == 'standing':
        return ['standing-' + args[0]]
    if action not in ('split-limits', 'rules'):
        return None
    names = [x.split('=', 1)[0] for x in args]
    if action == 'split-limits':
        keys = ['split-' + k.lower() for k in names]
    else:
        known = setup_rule_names()
        keys = [setup_rule_row(k, known) for k in names]
    return [k for i, k in enumerate(keys) if k not in keys[:i]]


def setup_rule_row(k, known):
    """The row of the rule k of `control rules <k>=<value>`."""
    if k in ('P0', 'P1', 'P2', 'P3', 'followups'):
        return 'build'
    if k in ('pushbatchwhen', 'pushbatchtests'):
        return 'pushbatch'
    return k if k in known or k in SETUP_PACK_RULES else 'never'


def setup_script(keys, script):
    """The host's script of a setup action whose rules are keys: conveyor.sh is given them (CONVEYOR_SETUP_KEYS) and,
    under the records' lock, refuses the action when the record's onboarded.rules holds one of them (exit 1, its reason
    last on stderr: setupkept(), lib/control.sh), so the check and the write see one record."""
    return f'export CONVEYOR_SETUP_KEYS={shlex.quote(json.dumps(keys))}; {script}'


# A Rules Undo of a setting also carries undoes: the steps of settings of the change it undoes, each [action, args]
# (undoRun, panels/rules.js). Only the actions of a setting take it, as the engine checks them (UNDOACTS,
# lib/control.sh), each step one the route takes (control_ok); never with setup: true. The Board's UNDO_CHECKED
# (panels/rules.js) matches this list.
UNDO_ACTIONS = frozenset({'rules', 'cap', 'lanes', 'guard', 'guard-5h', 'codex-guard', 'codex-guard-5h', 'atonce', 'suite-mode', 'fix-session', 'build-prompt', 'suite-machine', 'judge', 'model',
                          'reviewer', 'heals', 'account', 'review-account', 'start', 'dep-guard', 'land-as', 'pr-merge', 'push-check', 'push-tests-on', 'push-ci', 'standing', 'split-limits',
                          'pick-models', 'relnotes', 'card-checks', 'deploy-checks', 'push-checks'})


def _undo_target_ok(action, args, _control):
    """Whether (action, args) is a setting action Undo may carry: `heals` only for step-model calls, not batch/harm/drop/fixed/keep/docs."""
    return action in UNDO_ACTIONS and (action != 'heals' or (isinstance(args, list) and len(args) >= 2 and args[0] in _control.HEALS_STEPS))


def undoes_ok(body):
    """Whether the body's undoes, if it has one, is of the shape undoes_script() passes on: else it is refused."""
    if 'undoes' not in body:
        return True
    import dashboard_server_control as _control
    u = body['undoes']
    return (_undo_target_ok(body['action'], body['args'], _control) and 'setup' not in body
            and isinstance(u, list) and 1 <= len(u) <= 100 and all(
                isinstance(x, list) and len(x) == 2 and _undo_target_ok(x[0], x[1], _control)
                and _control.control_ok({'action': x[0], 'args': x[1], 'repo': body['repo']})
                for x in u))


def undoes_script(undoes, script):
    """The host's script of an Undo with undoes: conveyor.sh is given it (CONVEYOR_UNDOES) and, under the lock of the
    Undo's write, refuses the Undo with exit 3 when that change, made again now, would leave a value the Undo changes
    as another (undokept(), lib/control.sh), so a save made since the change is never overwritten."""
    return f'export CONVEYOR_UNDOES={shlex.quote(json.dumps(undoes))}; {script}'


REPO = re.compile(r'[A-Za-z0-9._-]+')  # a record's repo, as dashboard.sh checks it
ISSUE = re.compile(r'[1-9][0-9]{0,8}')
REDCARD = re.compile(r'c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-0')  # a main-red fix card, which has no issue, as conveyor.sh's retry and shut take it
CARD = re.compile(r'c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]{1,200}')  # any card id, as the engine makes it
LANDED_CARDS = re.compile(f'{CARD.pattern}(?:,{CARD.pattern}){{0,19}}')  # GET /landed: up to 20 card ids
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
EFFORTS = frozenset({'default', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max'})  # claude's, codex's and opencode's, as conveyor.sh's EFFORTS
REPLAY_LAST = re.compile(r'[1-9][0-9]{0,3}')  # the reviews a judge replay takes, as conveyor.sh's pick replay --last takes them
KIND = re.compile(r'[A-Za-z0-9][A-Za-z0-9_-]{0,39}')  # a finding kind the judge always accepts, as conveyor.sh's control takes it
CARD_SEATS = frozenset({'builder', 'reviewer', 'judge'})  # the seats one issue keeps of its own (`conveyor.sh control card`)
KINDS_MAX = 20
# The standing kinds of routine yes, as conveyor.sh's auto standing takes them (conveyor/lib/standing.sh).
STANDING = frozenset({'asked-fix', 'review-followup', 'release-check', 'fixed-block', 'review-retry', 'shut-on-main', 'push-retry', 'first-test-retry'})
# One limit of the rule Split large issues, as conveyor.sh's split-limits takes it: a whole number of 1 or more, or default.
SPLIT_LIMIT = re.compile(r'(doneWhen|files|areas|chars|partFiles)=(default|[1-9][0-9]{0,8})')
# An area rule is the pack's area prefix and a name: any label here; conveyor.sh checks the prefix.
# Split takes off, shadow or on. Pick settings takes off or on. The run of Push after a combined
# test run starts after 1 to 100 landings or at a UTC time HH:MM (pushbatchwhen), on the linked or all test files (pushbatchtests).
# The rule Test step (teststep) is
# on, or solo: no Test step while Cards at once is 1. The rule Follow-up depth (followupdepth) is a whole number from 1 to 5,
# and Batch card size (batchsize) one from 1 to 20. Most and Least reviews per card (reviewsmax, reviewsmin): 1 to 50.
RULE = re.compile(r'split=(off|shadow|on)|pick=(off|on)|pushbatchwhen=(100|[1-9][0-9]?|([01][0-9]|2[0-3]):[0-5][0-9])|pushbatchtests=(linked|all)|teststep=(on|solo)|followupdepth=[1-5]|batchsize=(20|1[0-9]|[1-9])'
                  r'|reviews(max|min)=(50|[1-4][0-9]|[1-9])'
                  r'|(P[0-3]|followups|(?!P[0-9]+=|reviewsm(ax|in)=|batchsize=|quiet=|serena=)[A-Za-z0-9][A-Za-z0-9._:/-]{0,79})=(on|off)')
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
# the engine still checks what only the build machine knows (its CPUs and memory, its installed CLIs and efforts).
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


def bench_args_ok(v):
    """Validate a Benchmarks tab command before building its host script."""
    n = len(v)
    if v in (['stop'], ['versions']):
        return True
    if v[:1] == ['stop']:  # Stop of the run the tab shows, by its id: a late one never stops the run after it
        return n == 2 and BENCH_RUN.fullmatch(v[1]) is not None
    if v[:1] == ['runs']:  # Archive, Restore and Delete of the runs named (one, or the runs selected)
        return (3 <= n <= 2 + BENCH_RUNS_MAX and v[1] in ('archive', 'restore', 'delete')
                and all(BENCH_RUN.fullmatch(x) for x in v[2:]))
    if v[:1] == ['diff']:
        if n < 3 or not all(BENCH_SIDE.fullmatch(x) for x in v[1:3]):
            return False
        rest = v[4:] if v[3:4] == ['--json'] else v[3:]
        return rest in ([], ['--no-readings']) or (
            rest[0] == '--readings' and len(rest) > 1 and all(BENCH_SIDE.fullmatch(t) for t in rest[1:]))
    if v[:2] == ['arms', 'save']:
        return n == 4 and bench_spec_ok(v[2], v[3])
    if v[:2] == ['arms', 'check']:
        arms = v[2:]
        if arms[:1] == ['--settings']:
            if not (len(arms) >= 2 and bench_settings_ok(arms[1])):
                return False
            arms = arms[2:]
        return 1 <= len(arms) <= BENCH_ARMS_MAX and all(BENCH_ARM.fullmatch(x) for x in arms)
    return bench_run_ok(v)


def bench_run_ok(v):
    n = len(v)
    if not (n >= 2 and v[0] == 'run' and BENCH_N.fullmatch(v[1]) is not None and int(v[1]) <= 500):
        return False
    rest, arms = v[2:], 0
    if rest[-1:] == ['--again']:  # a task's Run again: its results are kept apart from the saved ones
        rest = rest[:-1]
    if rest[-2:-1] == ['--settings']:
        if not bench_settings_ok(rest[-1]):
            return False
        rest = rest[:-2]
    if rest == ['--solo']:
        return True
    while rest[:1] == ['--arm'] and len(rest) >= 2 and BENCH_ARM.fullmatch(rest[1]) is not None:
        rest, arms = rest[2:], arms + 1
    if rest[:1] == ['--task']:  # a task's Run again: that one task, never the first n (n is then 1)
        t = rest[1] if len(rest) >= 2 else ''  # an id: ASCII letters, digits, . _ -, up to 120, never starting with -
        if not (v[1] == '1' and 1 <= len(t) <= 120 and t.isascii() and t[0].isalnum() and all(c.isalnum() or c in '._-' for c in t)):
            return False
        rest = rest[2:]
    return arms <= BENCH_ARMS_MAX and (rest == [] or (len(rest) == 2 and rest[0] == '--engine' and BENCH_ENGINE.fullmatch(rest[1]) is not None))


def bench_script(args, conv):
    if args[0] == 'run' or args[:2] == ['arms', 'check']:
        # A run takes hours, and an arm's preflight minutes: it starts on the host and goes on after the answer. The
        # answer is its receipt, the lines the engine prints once it has recorded the admission: a run's
        # "conveyor: run <id> started", and for each arm checked "<arm>: checking <check id>" (or "<arm>: waiting
        # ...", behind another request's check). One the engine ends before that (a run already going, the usage
        # guard reached, an arm or saved revision not there, a version it cannot take) answers its refusal on
        # stderr, the stream the handler reads when a script fails; one that ends well with no receipt (a run that
        # reuses each task's saved result prints none) answers its output on stdout, the stream the handler reads
        # when a script succeeds. Once the receipt is printed, the answer is the receipt alone, whether or not the
        # work has ended since: its end is in its record, so the answer does not depend on when the poll reads the log.
        if args[0] == 'run':
            rest, said = args[1:], "grep -E '^conveyor: run r[0-9]{8}T[0-9]{6}-[0-9]+ started$' \"$l\""
        else:
            names = args[4:] if args[2:3] == ['--settings'] else args[2:]
            rest, said = args, ' && '.join(f"grep -E '^{x}: (checking|waiting) ' \"$l\"" for x in dict.fromkeys(names))
        return (f'l=$(mktemp) || exit 1; {conv} bench swe {shlex.join(rest)} > "$l" 2>&1 < /dev/null & p=$!; '
                f'while kill -0 "$p" 2>/dev/null && ! {{ {said}; }} > /dev/null; do sleep 0.2; done; '
                f'if a=$({said}); then printf "%s\\n" "$a"; rm -f "$l"; '
                'else wait "$p"; r=$?; if [ "$r" = 0 ]; then cat "$l"; else cat "$l" >&2; fi; rm -f "$l"; exit "$r"; fi')
    return f'{conv} bench swe {shlex.join(args)}'


# every other action: 30 s. start outlasts conveyor.sh's 60 s `timeout 60 gh issue list` (control start), so the
# panel gets the record and not a 504 while GitHub is slow; raise it with that timeout.
DECLINED_ID = re.compile(r'd[0-9a-f]{12}')  # a line of the declined list, as conveyor.sh's declined() names it
HEALS_ID = re.compile(r'h[0-9a-f]{12}')  # an entry of the self-heals list, as conveyor.sh's healsadd() names it
DOCS_ID = re.compile(r'd[0-9a-f]{12}')  # an entry of the docs list, likewise
HEALS_HARM_MAX = 10  # the most entries one heals harm files (one card each, within the heals call limit)
# depends reads the open issues and writes the issue's body, each through gh (the write under gh-write's 60 s timeout).
CONTROL_TIMEOUT = {'approve': 120, 'decline': 120, 'retry': 60, 'unblock': 60, 'close': 60, 'close-issue': 120, 'start': 90, 'build': 60, 'heals': 60, 'depends': 120,
                   'testaction': 60, 'optimize-plan': 60, 'testmap': 60, 'test-close': 60, 'test-issue': 60, 'card-issue': 150,  # card-issue files and closes, each under gh-write's 60 s; testaction and testmap stop wait up to 40 s for the end
                   'suite-plan': 60, 'suite-plan-apply': 60, 'pattern-scan': 60,  # suite-plan, pattern-scan and audit stop wait as testaction stop; apply waits for the control lock
                   'suite-plan-file': 600, 'pattern-scan-file': 600,  # one gh-write of up to 60 s a card filed, one after another in wave order
                   'tests-trim': 600,  # a scan puts each file in the queue, its stop waits for each session's end, and a gh-write of up to 60 s makes each card
                   'suite-machine-check': 240,  # an ssh box's check waits for its connect, then its facts; a devbox's, for its login, its list and a box leased and given back
                   'suite-workflow-show': 30, 'suite-workflow-add': 120, 'suite-workflow-merge': 120,
                   'replay': 60, 'heals-check': 120, 'heals-check-stop': 60, 'heals-fix-land': 120, 'heals-fix': 120, 'heals-fix-stop': 960,  # heals-check: a copy of main (git archive); its stop waits for the runner to end. heals-fix reads the list against main's files; its stop waits up to 900 s for the run to land what passed (healsfixstop()). replay: the judge replay's estimate reads every review line of the records
                   'bench': 600,  # bench diff makes one model call a flipped task; its stop waits up to 90 s (another Stop, then the run's end)
                   'shut': 60, 'stop-card': 60, 'start-over': 120,  # shut ends the card's processes; Start over then retries it
                   'comment-retry': 120,  # gh-write and retry can each take 60 s
                   'push-anyway': 180,  # the two quick checks (the engine's is cut at 60 s), then the stop of a running push
                   'merge-pr': 1050,  # prmerge(): landingprs (20 s), gh_write pr merge (60 s), then prmain()/prfetch() under default PUSH_TIMEOUT (900 s + 30 s kill-after) and issue closes
                   'card': 360}  # Pick for me (card <issue> pick) waits up to conveyor.sh's PICK_TIMEOUT, 300 s, for the judge
# A control waits first for the card records lock, and the loop's idle merge holds that lock while its merge runs,
# up to gh_write()'s `timeout 60 gh` (conveyor/lib/issues.sh). Each action gets that wait on top of its own time: without
# it, a slow merge made a hold, a release, Merge PR or Land as a 504 before the change was saved. Raise it with that timeout.
LOCK_WAIT = 70


def control_timeout(action):
    import dashboard_server_patterns as _patterns
    if _patterns.is_audit_file_action(action):
        return 600 + LOCK_WAIT
    if _patterns.is_control_audits(action) or _patterns.is_audit_action(action) and action.endswith(('-audit', '-audit-stop')):
        return 60 + LOCK_WAIT
    return CONTROL_TIMEOUT.get(action, 30) + LOCK_WAIT


DEPENDS_MAX = 20  # the issues one `control depends` names (mirrored by DEPENDS_MAX in .claude/dashboard/app.js)
# The condition the owner gives with their yes, or why they say no: one line of plain text.
MAX_SAID = 300


def plain_spaces(text):
    return ''.join(' ' if c == '\t' or unicodedata.category(c) == 'Zs' else c for c in text)


def printable_line(text):
    # Keep emoji joiners in the saved text.
    return text.replace('\u200d', ' ').isprintable()


def said_ok(args, index, limit=MAX_SAID):
    """Check and normalize the same argument the host will receive."""
    x = args[index]
    if not isinstance(x, str) or not 1 <= len(x) <= limit:
        return False
    args[index] = x = plain_spaces(x)
    return x == x.strip() and printable_line(x)


def check_extra(body, allowed, label=''):
    extra = set(body) - set(allowed)
    if extra:
        prefix = f'unknown {label}field(s): ' if label else 'unknown field(s): '
        return f'{prefix}{", ".join(sorted(extra))}'
    return None


# The files sent gzip-compressed to a browser that takes gzip; GZIPPED: path -> (version, its compressed bytes) (gzipped).
GZIP_TYPES = ('.js', '.css', '.html', '.json', '.wasm')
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
LEDGER_LOCK = threading.Lock()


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
    body = gzip.compress(body, compresslevel=6, mtime=0)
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


def _history_hit(directory, prefix, st, inm, zipped):
    """ETag for st under prefix and any 304 or cached-bytes hit in HISTORY_SENT, else (None, tag)."""
    tag = f'"{prefix}-{etag(st, zipped)[1:]}'
    if etag_matches(inm, tag):  # the copy (tens of MB) is not read
        return (None, tag), tag
    import dashboard_server_history as _history
    cached = _history.history_cached(directory, tag, f'"{prefix}-{etag(st, not zipped)[1:]}')
    return ((cached, tag) if cached is not None else None), tag


def kept_history(directory, inm=None, zipped=False):
    """dashboard.sh --history's kept copy (cache/history.json) and its ETag, while that script would print it with no
    host read: its kept key (cache/history.key) is the live feed's ledger key, or, with no key, the copy is under
    HISTORY_TTL seconds old. Else None. An If-None-Match inm that names the ETag: (None, tag), with no read of the copy.
    Validated bytes already in HISTORY_SENT for this folder and copy stat are reused with no disk read or json.loads."""
    copy = os.path.join(directory, 'cache', 'history.json')
    key = ledger_key(directory)
    try:
        if key is None:
            kept = b''
            st = os.stat(copy)
            if time.time() - st.st_mtime >= HISTORY_TTL:
                return None
        else:
            # The key before the copy: dashboard.sh writes the copy, then its key, and a drop removes the key first,
            # so a copy read after a matching key is never one from before it.
            with open(os.path.join(directory, 'cache', 'history.key'), 'rb') as f:
                kept = f.read()
            if json.loads(kept) != key:
                return None
            st = os.stat(copy)
        prefix = hashlib.sha256(kept).hexdigest()[:16]
        found, tag = _history_hit(directory, prefix, st, inm, zipped)
        if found is not None:
            return found
        with open(copy, 'rb') as f:  # the key and the etag() of the bytes read: each copy is moved in, with a new one
            fst = os.fstat(f.fileno())
            if (fst.st_mtime_ns, fst.st_size, fst.st_ino) != (st.st_mtime_ns, st.st_size, st.st_ino):
                if key is None and time.time() - fst.st_mtime >= HISTORY_TTL:
                    return None
                found, tag = _history_hit(directory, prefix, fst, inm, zipped)
                if found is not None:
                    return found
            body = f.read()
        if not isinstance(json.loads(body), dict):
            return None
        import dashboard_server_history as _history
        _history.history_remember(directory, tag, body)
    except (OSError, ValueError):
        return None
    return body, tag


def pick_model_ok(x):
    """Whether x is one model of a seat's pick list as `conveyor.sh pick models` takes it: <model>, or
    <model>=<min>-<max> with either bound empty (none on that side) or an effort word. The command checks that its
    program resolves and takes the efforts."""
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
    q = shlex.quote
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
    return a == 'suite-plan-file' and len(v) >= 1 and RUN_ID.fullmatch(v[0]) is not None and suite_file_rest_ok(v, start=1)


def suite_file_rest_ok(args, ssot=False, start=0, profile=False, pattern=False):
    """Check args[start:] and normalize each edited title in args as it is checked.
    Allow --cards <n>,... at most once and --edit <n> <title> <body> at most once a card: a title of one line
    as a test-issue's, a text of printable lines (tabs allowed) with a character that is not a space. With ssot, also
    allows --batch once, --held or --queue once and --prio P0..P3 once, and bounds each edited body to TEST_ISSUE_BODY
    characters. With profile too (an audit that takes a profile), also allows --auto <n>,... once, with --prio and with
    each of its cards in --cards, as spfileargs() does."""
    import dashboard_server_control as _control
    cards, edited, held, prio, batch, auto = set(), set(), False, False, False, set()
    while start < len(args):
        v = args[start:]
        if v[0] == '--cards' and not cards and len(v) >= 2 and SUITE_CARDS.fullmatch(v[1]):
            cards = set(v[1].split(','))
            start += 2
        elif (v[0] == '--edit' and len(v) >= 4 and re.fullmatch(r'[1-9][0-9]{0,2}', v[1]) and v[1] not in edited
              and said_ok(args, start + 2) and len(v[2]) <= _control.TEST_ISSUE_TITLE and v[3].strip()
              and (not ssot or len(v[3]) <= _control.TEST_ISSUE_BODY)
              and all(c in ('\n', '\t') or c.isprintable() for c in v[3])):
            edited.add(v[1])
            start += 4
        elif ssot and v[0] == '--batch' and not batch:
            batch = True
            start += 1
        elif not held and ((ssot and v[0] in ('--held', '--queue')) or (pattern and v[0] == '--queue')):
            held = True
            start += 1
        elif ssot and v[0] == '--prio' and not prio and len(v) >= 2 and v[1] in ('P0', 'P1', 'P2', 'P3'):
            prio = True
            start += 2
        elif ssot and profile and v[0] == '--auto' and not auto and len(v) >= 2 and SUITE_CARDS.fullmatch(v[1]):
            auto = set(v[1].split(','))
            start += 2
        else:
            return False
    return not auto or (prio and auto <= cards)


def portable_path(main):
    """Shell prefix putting Homebrew's tools (bash 5.1+, jq, gh) first on macOS SSH hosts whose PATH lacks them."""
    return f'. {shlex.quote(main + "/conveyor/lib/portable.sh")} && p_path || exit 1; '


# The Board user owns the command even if a Foreman session launched the server.
OWNER_ENV = 'CONVEYOR_FOREMAN= CLAUDE_CODE_SESSION_ID= CONVEYOR_LANE= '


def suite_plan_script(action, args, conv, home, main):
    """The command of one checked suite plan action, or of a pattern scan or code audit filing. Filing runs in the
    record's checkout <home> (gh finds its repository there), with no Foreman mark, as test-issue's: the owner pressed
    the button. Reads NUL-delimited stdin without mapfile so macOS SSH /bin/bash 3.2 succeeds."""
    q = shlex.quote
    if action == 'suite-plan':  # stop <id> too: testaction suite-plan stop <id>
        return f'{conv} testaction suite-plan {" ".join(q(x) for x in args)}'.rstrip()
    if action == 'suite-plan-apply':
        return f'{conv} suite-plan apply {" ".join(q(x) for x in args)}'
    import dashboard_server_patterns as _patterns
    cmd = _patterns.audit_cli(action) if _patterns.is_audit_file_action(action) else action.removesuffix('-file')
    return (f'cd {q(home)} || exit 1; {portable_path(main)}'
            'a=(); while IFS= read -r -d "" x; do a+=("$x"); done; [ -z "${x:-}" ] || exit 1; '
            f'{OWNER_ENV}{conv} {cmd} file "${{a[@]}}"')  # suite-plan-file, pattern-scan-file or a code audit filing (pattern_scan_script()); its arguments on stdin (file_stdin(), the patterns part)


def preset_script(args, conv):
    """The command of one checked `conveyor.sh preset` action (the Rules tab's presets). An import's file is the text
    the page read: put in a file of its own on the host for the command, then removed."""
    q = shlex.quote
    if args[0] == 'import':
        return f'f=$(mktemp) || exit 1; printf %s {q(args[1])} > "$f"; {conv} preset import "$f"; rc=$?; rm -f "$f"; exit $rc'
    return f'{conv} preset ' + ' '.join(q(x) for x in args)
