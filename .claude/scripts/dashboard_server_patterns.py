# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the Tests page's Commit Pattern Scan, an admin's alone as the suite plan is (the handler's check), each value
# checked here in the shape conveyor.sh takes it (patternscan() and tamodel(), lib/patternscan.sh and lib/testdebug.sh),
# before any command is built from it; the host checks again what only it can see (a commit, a path, an installed CLI).
# pattern-scan [--since <sha|tag|Nd|all>] [--area <path>] [--diff <spec>] [--diffs <none|hotspots|all>] [--source
# <commits|selfheals|both>] [--model <cli>:<model>:<effort>] starts `testaction pattern-scan`, each flag at most once and never --since with --diff;
# pattern-scan stop <id> stops it (`testaction pattern-scan stop`); pattern-scan-file <id> [--cards <n>,...] [--edit <n>
# <title> <body>]... files its cards (`pattern-scan file`, as suite-plan-file: suite_plan_script()); and
# pattern-scan-dismiss <id> <pattern id> --why <reason> marks one of its patterns an accepted limit (`pattern-scan dismiss`).
# The Tests tab's Diff Scan (parts/release-scan.js), any Board user's, as the Release panel's Release is: release-scan-dismiss
# <pattern id> <file> <line> --why <reason> --sha <commit> --base <tag> marks a warning of release-prep's diff scan a
# false hit (`release-scan dismiss`, commands/release-scan.sh) and release-scan-keep <pattern id> <file> <line> --sha
# <commit> --base <tag> takes that back (`release-scan keep`); the commit and tag are the scan's the Board drew, which
# the command checks are the last's; release-scan-file <pattern id>:<file>:<line>... (1 to RS_FILE_MAX of them:
# relscan_max()) files one fix card for those warnings (`release-scan file`).
import json
import os
import re
import shlex

import dashboard_server_base as _base
import dashboard_server_control as _control


def lib_max(root, name, var):
    """The number var=<N> of root's conveyor/lib/<name>, read there so a limit of the Board and the engine's never
    differ. Any other shape than one var=<N> is a ValueError that names the file, so the server does not start with a
    limit it cannot read (plan_spec_max() refuses the request instead). A Board run from its release
    folder (no such file) has none: None."""
    path = os.path.join(root, 'conveyor', 'lib', name)
    if not os.path.lexists(path):
        return None
    with open(path, encoding='utf-8') as f:
        found = re.findall(rf'(?<![A-Za-z0-9_]){var}=([^\s;]*)', f.read())
    if len(found) != 1 or not re.fullmatch(r'[1-9][0-9]{0,8}', found[0]):
        raise ValueError(f'{path}: one {var}=<N> expected, found {found}')
    return int(found[0])


def ps_file_body(cards):
    """The Board sends at most PS_MAX_CARDS per pattern-scan-file request, each with an edited title
    of up to TEST_ISSUE_TITLE characters (the Board's TITLE_MAX) and a text of up to TEST_ISSUE_BODY (the Board's
    BODY_MAX), each character 3 bytes at most in the JSON, and room for the rest of the request. A Board run from its
    release folder (cards None: no patternscan.sh) takes MAX_TEST_LIST_BODY, the most of a Tests page list action, and
    the host checks the cards."""
    if cards is None:
        return _control.MAX_TEST_LIST_BODY
    return cards * (_control.TEST_ISSUE_TITLE + _control.TEST_ISSUE_BODY) * 3 + _base.MAX_CONTROL_BODY


PS_MAX_CARDS = lib_max(_control.PLUGIN_ROOT, 'patternscan.sh', 'PSFILEMAX')
PS_FILE_BODY = ps_file_body(PS_MAX_CARDS)
AUDIT_FILE_BODY = ps_file_body(40)  # ssotaudit.MAX_GROUPS per wave. Release Boards ship without conveyor/tools.
RS_SHA = re.compile(r'[0-9a-f]{40,64}')  # the commit a diff scan read (release-scan's --sha), as the Board draws it
RS_TAG = re.compile(r'v[0-9]+\.[0-9]+\.[0-9]+')  # the tag it read from (release-scan's --base), a vX.Y.Z as release-prep's lasttag()
PS_PATH = re.compile(r'[A-Za-z0-9_./-]{1,200}')  # --area: a path of the project, 1 to 200 characters (ps_area_ok())
PS_SIDE = re.compile(r'(?!-)[A-Za-z0-9_./^~:-]+')  # one side of --diff: a commit's name, never from - (a flag of git)
# --since: a SHA or tag (the host takes a tag under refs/tags alone), never from - or with `..` in it; all and <N>d
# are taken by ps_since_ok().
PS_SINCE = re.compile(r'(?!.*\.\.)[A-Za-z0-9][A-Za-z0-9_./-]{0,119}')
PS_PATTERN = re.compile(r'[a-z0-9][a-z0-9-]{0,63}')  # a pattern's id, as psdismiss() takes it
# Detector IDs from the conveyor/tools/*audit_scan.py scanners.
CODE_AUDITS = {
    'ssot': ('ssot-audit', re.compile(r'(duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}')),
    'fallback': ('fallback-audit', re.compile(r'(swallowed-error|default-fallback|error-coerced|silent-degrade):[0-9a-f]{16}')),
    'guard': ('guard-audit', re.compile(r'(guard-blocks-feature|guard-contradiction|guard-false-positive|guard-breaks-recovery):[0-9a-f]{16}')),
    'deadcode': ('deadcode-audit', re.compile(r'(test-only-symbol|unreferenced-symbol|orphan-module):[0-9a-f]{16}')),
    'contract': ('contract-audit', re.compile(r'(route-drift|payload-key-drift|cli-flag-drift|env-name-drift):[0-9a-f]{16}')),
    'security': ('security-audit', re.compile(r'(untrusted-command|untrusted-query|untrusted-markup|untrusted-path|untrusted-url|unsafe-decode|authz-parity|weak-verification|exposed-secret|ci-privilege):[0-9a-f]{16}')),
    'leak': ('leak-audit', re.compile(r'(undisposed-listener|unreleased-handle|unreaped-child-temp|unbounded-growth):[0-9a-f]{16}')),
    'concurrency': ('concurrency-audit', re.compile(r'(missing-timeout|unsafe-write|blocking-lock|stale-async):[0-9a-f]{16}')),
    'perf': ('perf-audit', re.compile(r'(quadratic-lookup|growing-copy|db-n-plus-one|repeated-full-read|late-limit|process-fanout|eager-startup):[0-9a-f]{16}')),
}
PS_DIFFS = frozenset({'none', 'hotspots', 'all'})
PS_SOURCES = frozenset({'commits', 'selfheals', 'both'})  # --source, as patternscan() takes it


def cli_efforts_list(path):
    """The ordered efforts of each CLI, from conveyor/lib/efforts.json at path (paths.sh reads the same), as
    {cli: [effort, ...]}. Any missing, unreadable, malformed, or invalid JSON raises ValueError naming path."""
    try:
        with open(path, encoding='utf-8') as f:
            got = json.load(f)
    except (OSError, ValueError) as e:
        raise ValueError(f'{path}: cannot read efforts JSON: {e}') from e
    if not (isinstance(got, dict) and got and all(isinstance(c, str) and c and isinstance(e, list) and e and all(isinstance(x, str) and x for x in e)
                                                   for c, e in got.items())):
        raise ValueError(f'{path}: EFFORTS must be a non-empty JSON object of each CLI to a non-empty list of effort strings')
    return {c: list(e) for c, e in got.items()}


def cli_efforts(path):
    """The efforts of each CLI, from conveyor/lib/efforts.json at path (paths.sh reads the same), as
    {cli: frozenset of efforts}. Any missing, unreadable, malformed, or invalid JSON raises ValueError naming path,
    so the server does not start with a list it cannot read."""
    return {c: frozenset(e) for c, e in cli_efforts_list(path).items()}


def plugin_efforts_list(root):
    """cli_efforts_list() of root's conveyor/lib/efforts.json, preserving each CLI's effort order."""
    return cli_efforts_list(os.path.join(root, 'conveyor', 'lib', 'efforts.json'))


def plugin_efforts(root):
    """cli_efforts() of root's conveyor/lib/efforts.json, bundled with checkouts and standalone Board installs.
    Fails closed if missing or invalid rather than falling back to guessed efforts."""
    return cli_efforts(os.path.join(root, 'conveyor', 'lib', 'efforts.json'))


PS_EFFORTS = plugin_efforts(_control.PLUGIN_ROOT)
PS_EFFORTS_LIST = plugin_efforts_list(_control.PLUGIN_ROOT)


def relscan_max(root):
    """release-scan-file's most warnings: the most a diff scan keeps, RELSCANMAX of root's conveyor/lib/relscan.sh
    (lib_max()). A Board run from its release folder (no relscan.sh) has no limit here: None, and the host refuses each
    warning its last scan does not hold."""
    return lib_max(root, 'relscan.sh', 'RELSCANMAX')


RS_FILE_MAX = relscan_max(_control.PLUGIN_ROOT)


def pattern_scan_model_ok(x):
    """Whether x is <cli>:<model>:<effort>: a CLI of the engine's list, a model as that CLI names it (it may hold :), and
    an effort of PS_EFFORTS for that CLI (conveyor/lib/efforts.json)."""
    cli, _, rest = x.partition(':')
    model, _, effort = rest.rpartition(':')
    return effort in PS_EFFORTS.get(cli, ()) and _base.MODEL.fullmatch(model) is not None


def ps_area_ok(x, pattern=PS_PATH):
    """--area: never from / or -, no empty, . or .. part (a trailing / is kept, as the host takes it), nor .. anywhere:
    no way out of the checkout."""
    return pattern.fullmatch(x) is not None and x[0] not in '/-' and '..' not in x and '//' not in x and '.' not in x.split('/')


def ps_diff_ok(x):
    """--diff: <base>..<head> or <sha>, 1 to 120 characters, each side a name that is not empty and not from -, and no
    ... (git's symmetric range, which the host refuses)."""
    sides = x.split('..', 1)
    return len(x) <= 120 and '...' not in x and '..' not in sides[-1] and all(PS_SIDE.fullmatch(s) for s in sides)


def ps_since_ok(x):
    """--since: all, <N>d with N from 1 to 3650, or a SHA or tag; any other <digits>d is refused, as the host does."""
    if re.fullmatch(r'[0-9]+d', x):
        return re.fullmatch(r'[1-9][0-9]{0,3}d', x) is not None and int(x[:-1]) <= 3650
    return PS_SINCE.fullmatch(x) is not None


def audit_skeptic_ok(x):
    return x == 'off' or pattern_scan_model_ok(x)


PS_FLAGS = {'--since': ps_since_ok, '--area': ps_area_ok, '--diff': ps_diff_ok, '--diffs': PS_DIFFS.__contains__, '--source': PS_SOURCES.__contains__, '--model': pattern_scan_model_ok}
AUDIT_PATH = re.compile(r'[A-Za-z0-9_./[\]-]{1,200}')
AUDIT_CONFIG_KEY = re.compile(r'default|[a-z][a-z0-9-]{0,31}')
AUDIT_FLAGS = {'--area': lambda x: ps_area_ok(x, AUDIT_PATH), '--model': pattern_scan_model_ok, '--fallback': pattern_scan_model_ok, '--skeptic': audit_skeptic_ok}
CONTROL_AUDITS_ACTION = 'control-audits'
# What each flag takes, as the checks above read it (PS_PATH, PS_SIDE, PS_SINCE and the ps_*_ok() checks): the 400
# of a value they refuse says it (ps_fault()).
PS_TAKES = {'--since': 'all, <N>d with N from 1 to 3650, or a commit or tag of 1 to 120 letters, digits and _ . / -, from a letter or digit, with no ..',
            '--area': 'a path inside the project of 1 to 200 letters, digits and _ . / -, not from / or -, with no .. or // anywhere and no part that is .',
            '--diff': '<base>..<head> or one commit, of at most 120 letters, digits and _ . / ^ ~ : -, each side not empty and not from -, with no ... and no other ..',
            '--diffs': 'none, hotspots or all', '--source': 'commits, selfheals or both',
            '--model': '<cli>:<model>:<effort>, of a CLI the engine runs and an effort that CLI takes',
            '--fallback': '<cli>:<model>:<effort>, of a CLI the engine runs and an effort that CLI takes',
            '--skeptic': '<cli>:<model>:<effort> of a CLI the engine runs and an effort that CLI takes, or off'}


def _flags_fault(v, flags):
    """Why alternating --flag value args v fail flags: None when valid, '' for structural error, or flag reason."""
    if len(v) % 2:
        return ''
    seen = set()
    fallbacks = 0
    for k, x in zip(v[0::2], v[1::2]):
        if k not in flags:
            return ''
        if flags is AUDIT_FLAGS and k == '--fallback':
            fallbacks += 1
            if fallbacks > 2:
                return 'at most 2 --fallback models may be given; nothing ran'
        elif k in seen:
            return f'{k} goes once; nothing ran'
        if not flags[k](x):
            extra = ' (brackets are also allowed)' if flags is AUDIT_FLAGS and k == '--area' else ''
            return f'{k} takes {PS_TAKES[k]}{extra}; nothing ran'
        seen.add(k)
    return '--since and --diff do not go together; nothing ran' if {'--since', '--diff'} <= seen else None


def is_control_audits(a):
    return a == CONTROL_AUDITS_ACTION


def control_audits_fault(v):
    """Validate `control-audits <scanner|default> [--model <spec>] [--fallback <spec>]... [--skeptic <spec>|off] [--reset]`."""
    if not v or not AUDIT_CONFIG_KEY.fullmatch(v[0]):
        return ''
    rest = v[1:]
    if rest == ['--reset']:
        return None
    if not rest or len(rest) % 2:
        return ''
    primary = 0
    fallbacks = 0
    skeptic = 0
    for k, x in zip(rest[0::2], rest[1::2]):
        if k == '--model':
            primary += 1
            if primary > 1:
                return '--model goes once; nothing changed'
        elif k == '--fallback':
            fallbacks += 1
            if fallbacks > 2:
                return 'at most 2 --fallback models may be given; nothing changed'
        elif k == '--skeptic':
            skeptic += 1
            if skeptic > 1:
                return '--skeptic goes once; nothing changed'
        else:
            return ''
        ok = audit_skeptic_ok(x) if k == '--skeptic' else pattern_scan_model_ok(x)
        if not ok:
            return f'{k} takes {PS_TAKES[k]}; nothing changed'
    if primary == 1 or (skeptic == 1 and fallbacks == 0):
        return None
    return '--model is required unless --reset is given; nothing changed'


AUDIT_ACTIONS = frozenset(f'{family}-{verb}' for family in CODE_AUDITS
                          for verb in ('audit', 'audit-stop', 'dismiss', 'restore', 'file'))


def findings_query(q):
    audit = q['audit']
    if q['status'] == 'progress':
        return (len(q) == 4 and (audit in CODE_AUDITS or audit == 'patterns')
                and _base.REPO.fullmatch(q['repo']) and _base.RUN_ID.fullmatch(q.get('id', '')))
    if q['status'] == 'skips':
        return (len(q) == 6 and audit in CODE_AUDITS
                and _base.REPO.fullmatch(q['repo']) and _base.RUN_ID.fullmatch(q.get('id', ''))
                and RS_SHA.fullmatch(q.get('sha', '')) is not None
                and re.fullmatch('[1-9][0-9]{0,8}', q.get('page', '')) is not None)
    if audit not in CODE_AUDITS or not _base.REPO.fullmatch(q['repo']) or q['status'] not in ('open', 'filed', 'dismissed'):
        return False
    if 'id' in q or 'version' in q:
        return (len(q) == 5 and CODE_AUDITS[audit][1].fullmatch(q.get('id', '')) is not None
                and re.fullmatch('[a-f0-9]{64}', q.get('version', '')) is not None)
    if not re.fullmatch('[1-9][0-9]{0,8}', q.get('page', '')):
        return False
    if 'revision' in q and not re.fullmatch('[a-f0-9]{64}', q['revision']):
        return False
    if 'q' in q and (len(q['q']) > 500 or _base.CONTROL_CHAR.search(q['q'])):
        return False
    if q['status'] != 'open':
        return not set(q).intersection(('condition', 'resource', 'hot', 'disputed'))
    if audit == 'perf':
        return ('condition' not in q and q.get('hot') in (None, '1') and q.get('disputed') in (None, 'only')
                and len(q.get('resource', '')) <= 64)
    return ('hot' not in q and 'resource' not in q and q.get('disputed') in (None, 'hide')
            and ('condition' not in q or re.fullmatch('[A-Za-z][A-Za-z /-]{0,63}', q['condition']) is not None))


def is_audit_action(a):
    return isinstance(a, str) and a in AUDIT_ACTIONS


def is_audit_file_action(a):
    return is_audit_action(a) and a.endswith('-file')


def is_audit_stop_action(a):
    return is_audit_action(a) and a.endswith('-audit-stop')


def audit_cli(a):
    return CODE_AUDITS[a.partition('-')[0]][0]


def _preview_id_fault(v):
    """Strip and validate at most one --preview-id <12-hex> from scan/audit args."""
    out, seen, i = [], False, 0
    while i < len(v):
        if v[i] == '--preview-id':
            if seen:
                return None, '--preview-id goes once; nothing ran'
            if i + 1 >= len(v) or _base.RUN_ID.fullmatch(v[i + 1]) is None:
                return None, ''
            seen = True
            i += 2
        else:
            out.append(v[i])
            i += 1
    return out, None


def preview_args(qs):
    """Validate GET /api/audit-preview query dict (from parse_qs) and return (cli_action, args, error)."""
    def single(k):
        vals = qs.get(k)
        if vals is None:
            return None, None
        if len(vals) != 1 or not vals[0]:
            return None, f'{k} must be given once with a value'
        return vals[0], None

    repo, err = single('repo')
    if err or not repo or not _base.REPO.fullmatch(repo):
        return None, None, err or 'Invalid project name.'
    audit, err = single('audit')
    if err or not audit or (audit not in CODE_AUDITS and audit != 'patterns'):
        return None, None, err or 'Invalid audit name.'
    is_pat = audit == 'patterns'
    allowed = {'repo', 'audit'} | ({'since', 'area', 'diff', 'diffs', 'source', 'model'} if is_pat
                                   else {'area', 'model', 'fallback', 'skeptic'})
    extra = sorted(set(qs) - allowed)
    if extra:
        return None, None, f'Unknown preview option: {extra[0]}'
    args = []
    for key in ('since', 'area', 'diff', 'diffs', 'source', 'model', 'skeptic'):
        if key not in qs:
            continue
        val, err = single(key)
        if err:
            return None, None, err
        args.extend([f'--{key}', val])
    for fb in qs.get('fallback', []):
        if not fb:
            return None, None, 'fallback has no value'
        args.extend(['--fallback', fb])
    fault = _flags_fault(args, PS_FLAGS if is_pat else AUDIT_FLAGS)
    if fault is not None:
        return None, None, fault or 'Check the preview options.'
    cli_action = 'pattern-scan' if is_pat else CODE_AUDITS[audit][0]
    return cli_action, ['--preview', *args], None


def preview_script(engine, record, cli_action, args):
    """Build the read-only host command for GET /api/audit-preview."""
    conv = f'{_base.OWNER_ENV}CONVEYOR_MAIN={shlex.quote(record)} bash {shlex.quote(engine + "/conveyor/conveyor.sh")}'
    return f'{_base.portable_path(engine)}{conv} testaction {shlex.quote(cli_action)} {shlex.join(args)}'


def ps_fault(a, v):
    """Flag or reason error for a scan or dismissal. Empty text for a malformed request, None on success."""
    if is_control_audits(a):
        return control_audits_fault(v)
    if a == 'pattern-scan' or a.endswith('-audit'):
        rest, pid_err = _preview_id_fault(v)
        if pid_err is not None:
            return pid_err
        has_pid = len(rest) != len(v)
        if rest[:1] == ['--retry']:
            if has_pid:
                return ''
            family = a.partition('-')[0]
            if family not in CODE_AUDITS or not 5 <= len(rest) <= 404:
                return ''
            ids = rest[4:]
            if (_base.RUN_ID.fullmatch(rest[1]) and rest[2] == '--model' and pattern_scan_model_ok(rest[3])
                    and len(set(ids)) == len(ids) and all(CODE_AUDITS[family][1].fullmatch(i) for i in ids)):
                return None
            return ''
        if len(rest) == 2 and rest[0] == '--continue':
            if has_pid:
                return ''
            return None if _base.RUN_ID.fullmatch(rest[1]) else ''
        return _flags_fault(rest, PS_FLAGS if a == 'pattern-scan' else AUDIT_FLAGS)
    if is_audit_action(a):
        _, pair_id = CODE_AUDITS[a.partition('-')[0]]
        if not (len(v) == 3 and pair_id.fullmatch(v[0]) and v[1] == '--why'):
            return ''
        return None if _base.said_ok(v, 2) else f'--why takes one line of 1 to {_base.MAX_SAID} printable characters, with no space at its start or end; nothing changed'
    if not (len(v) == 4 and _base.RUN_ID.fullmatch(v[0]) and PS_PATTERN.fullmatch(v[1]) and v[2] == '--why'):
        return ''
    return None if _base.said_ok(v, 3) else f'--why takes one line of 1 to {_base.MAX_SAID} printable characters, with no space at its start or end; nothing changed'


def pattern_scan_why(a, v):
    """Only scans and dismissals have a specific refusal text."""
    if a in ('pattern-scan', 'pattern-scan-dismiss') or is_control_audits(a) or is_audit_action(a) and a.endswith(('-audit', '-dismiss')):
        return ps_fault(a, v) or None
    return None


def pattern_scan_ok(a, v):
    """Check a pattern scan, Diff Scan or code audit request."""
    if a in ('release-scan-dismiss', 'release-scan-keep'):  # <pattern id> <file> <line>, then --why <reason> of 200 characters at most for a dismiss, then --sha <the scan's commit> --base <its tag>
        return (len(v) == (9 if a == 'release-scan-dismiss' else 7) and PS_PATTERN.fullmatch(v[0]) is not None and _control.TEST_FILE.fullmatch(v[1]) is not None
                and _base.ISSUE.fullmatch(v[2]) is not None and (len(v) == 7 or (v[3] == '--why' and _base.said_ok(v, 4, 200)))
                and v[-4] == '--sha' and RS_SHA.fullmatch(v[-3]) is not None and v[-2] == '--base' and RS_TAG.fullmatch(v[-1]) is not None)
    if a == 'release-scan-file':  # each <pattern id>:<file>:<line> (RSWARN, commands/release-scan.sh); TEST_FILE has no colon
        return 1 <= len(v) <= (RS_FILE_MAX or len(v)) and all(len(w) == 3 and PS_PATTERN.fullmatch(w[0]) is not None and _control.TEST_FILE.fullmatch(w[1]) is not None
                                                  and _base.ISSUE.fullmatch(w[2]) is not None for w in (x.split(':') for x in v))
    if is_control_audits(a):
        return control_audits_fault(v) is None
    if a == 'pattern-scan':
        if len(v) == 2 and v[0] == 'stop':
            return _base.RUN_ID.fullmatch(v[1]) is not None
        return ps_fault(a, v) is None
    if a == 'pattern-scan-file' or is_audit_file_action(a):
        # profile: perf-audit alone takes one (CA_PROFILE, conveyor/lib/codeaudit.sh).
        return (len(v) >= 1 and _base.RUN_ID.fullmatch(v[0]) is not None
                and _base.suite_file_rest_ok(v, start=1, ssot=is_audit_file_action(a), profile=a == 'perf-file',
                                             pattern=a == 'pattern-scan-file'))
    if is_audit_stop_action(a):
        return len(v) == 1 and _base.RUN_ID.fullmatch(v[0]) is not None
    if is_audit_action(a) and a.endswith('-restore'):
        _, pair_id = CODE_AUDITS[a.partition('-')[0]]
        return (len(v) == 1 or (a == 'ssot-restore' and len(v) == 2 and v[1] == '--legacy')) and pair_id.fullmatch(v[0]) is not None
    return (a == 'pattern-scan-dismiss' or is_audit_action(a)) and ps_fault(a, v) is None


def file_stdin(action, args):
    """The stdin of the host's command of a filing (suite-plan-file, pattern-scan-file or a code audit filing, suite_plan_script()):
    its arguments, each ended by a NUL, which no checked value holds. They never go in the command, which bash -c and ssh
    take as one argument of at most 128 KiB on Linux, less than a filing's texts may be once quoted. None for any other action."""
    return ''.join(x + '\0' for x in args) if action in ('suite-plan-file', 'pattern-scan-file') or is_audit_file_action(action) else None


def pattern_scan_script(action, args, conv, home, main):
    """The command of one checked pattern scan, Diff Scan or code audit action; a filing's is suite-plan-file's
    (suite_plan_script(), the base part's)."""
    if action == 'pattern-scan-file' or is_audit_file_action(action):
        return _base.suite_plan_script(action, args, conv, home, main)
    words = ' '.join(shlex.quote(x) for x in args)
    if action == 'pattern-scan':
        return f'{conv} testaction pattern-scan {words}'.rstrip()
    if is_control_audits(action):
        return f'{conv} control audits {words}'
    if is_audit_action(action):
        cli = audit_cli(action)
        if is_audit_stop_action(action):
            return f'{conv} testaction {cli} stop {words}'
        if action == cli:
            return f'{conv} testaction {cli} {words}'.rstrip()
        return f'{conv} {cli} {action.partition("-")[2]} {words}'
    if action.startswith('release-scan-'):  # the Diff Scan's Dismiss, Keep and File a fix card
        return f'{conv} release-scan {action.removeprefix("release-scan-")} {words}'
    return f'{conv} pattern-scan dismiss {words}'
