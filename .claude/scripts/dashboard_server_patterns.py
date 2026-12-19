# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after the base and control parts, not a module of its
# own: the Tests page's Commit Pattern Scan, an admin's alone as the suite plan is (the handler's check), each value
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
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import os  # already in the namespace run_part() gives, as json above
import re  # likewise
import shlex  # likewise


def lib_max(root, name, var):
    """The number var=<N> of root's conveyor/lib/<name>, read there so a limit of the Board and the engine's never
    differ. Any other shape than one var=<N> is a ValueError that names the file, so the server does not start with a
    limit it cannot read. A Board run from its release folder (no such file) has none: None."""
    path = os.path.join(root, 'conveyor', 'lib', name)
    if not os.path.lexists(path):
        return None
    with open(path, encoding='utf-8') as f:
        found = re.findall(rf'(?<![A-Za-z0-9_]){var}=([^\s;]*)', f.read())
    if len(found) != 1 or not re.fullmatch(r'[1-9][0-9]{0,3}', found[0]):
        raise ValueError(f'{path}: one {var}=<N> expected, found {found}')
    return int(found[0])


def ps_file_body(cards):
    """The most a pattern-scan-file request may be: the Board sends a File press whole, as one request (the host checks
    every edit before it files one card), and a scan has at most cards cards (PS_MAX_CARDS), each with an edited title
    of up to TEST_ISSUE_TITLE characters (the Board's TITLE_MAX) and a text of up to TEST_ISSUE_BODY (the Board's
    BODY_MAX), each character 3 bytes at most in the JSON, and room for the rest of the request. A Board run from its
    release folder (cards None: no patternscan.sh) takes MAX_TEST_LIST_BODY, the most of a Tests page list action, and
    the host checks the cards."""
    g = globals()  # the base and control parts' limits, run in this namespace
    if cards is None:
        return g['MAX_TEST_LIST_BODY']
    return cards * (g['TEST_ISSUE_TITLE'] + g['TEST_ISSUE_BODY']) * 3 + g['MAX_CONTROL_BODY']


PS_MAX_CARDS = lib_max(globals()['PLUGIN_ROOT'], 'patternscan.sh', 'PSMAXCARDS')  # PLUGIN_ROOT: the control part's
PS_FILE_BODY = ps_file_body(PS_MAX_CARDS)
SSOT_FILE_BODY = PS_FILE_BODY
RS_SHA = re.compile(r'[0-9a-f]{40,64}')  # the commit a diff scan read (release-scan's --sha), as the Board draws it
RS_TAG = re.compile(r'v[0-9]+\.[0-9]+\.[0-9]+')  # the tag it read from (release-scan's --base), a vX.Y.Z as release-prep's lasttag()
PS_PATH = re.compile(r'[A-Za-z0-9_./-]{1,200}')  # --area: a path of the project, 1 to 200 characters (ps_area_ok())
PS_SIDE = re.compile(r'(?!-)[A-Za-z0-9_./^~:-]+')  # one side of --diff: a commit's name, never from - (a flag of git)
# --since: a SHA or tag (the host takes a tag under refs/tags alone), never from - or with `..` in it; all and <N>d
# are taken by ps_since_ok().
PS_SINCE = re.compile(r'(?!.*\.\.)[A-Za-z0-9][A-Za-z0-9_./-]{0,119}')
PS_PATTERN = re.compile(r'[a-z0-9][a-z0-9-]{0,63}')  # a pattern's id, as psdismiss() takes it
SSOT_PAIR_ID = re.compile(r'(duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}')  # SSOTPAIRRX, lib/ssotaudit.sh
PS_DIFFS = frozenset({'none', 'hotspots', 'all'})
PS_SOURCES = frozenset({'commits', 'selfheals', 'both'})  # --source, as patternscan() takes it
PS_EFFORTS_LINE = re.compile(r"EFFORTS='(\{.*\})'")


def cli_efforts(path):
    """The efforts of each CLI, from the one EFFORTS='<JSON>' line of conveyor/lib/paths.sh at path (tamodel() reads
    the same), as {cli: frozenset of efforts}. Any other shape of that line, or no such line, is a ValueError that names
    the file and line, so the server does not start with a list it cannot read."""
    with open(path, encoding='utf-8') as f:
        found = [(i, line.rstrip('\n')) for i, line in enumerate(f, 1) if line.startswith('EFFORTS=')]
    if len(found) != 1:
        raise ValueError(f"{path}: one EFFORTS='<JSON>' line expected, found {len(found)} (lines {[i for i, _ in found]})")
    i, line = found[0]
    m = PS_EFFORTS_LINE.fullmatch(line)
    try:
        got = json.loads(m.group(1)) if m else None
    except ValueError:
        got = None
    if not (isinstance(got, dict) and got and all(isinstance(c, str) and c and isinstance(e, list) and e and all(isinstance(x, str) and x for x in e)
                                                   for c, e in got.items())):
        raise ValueError(f'{path}:{i}: EFFORTS is not a JSON object of each CLI to a list of its efforts')
    return {c: frozenset(e) for c, e in got.items()}


def plugin_efforts(root):
    """cli_efforts() of root's conveyor/lib/paths.sh. A Board run from its release folder holds its own files alone (no
    paths.sh): it takes each seat CLI with any effort of the base part's list (SEAT_CLIS and EFFORTS, as a seat's model
    check does), and the host's tamodel() checks the effort that CLI takes."""
    path = os.path.join(root, 'conveyor', 'lib', 'paths.sh')
    if os.path.lexists(path):
        return cli_efforts(path)
    g = globals()  # SEAT_CLIS and EFFORTS: the base part's, run in this namespace
    return {c: g['EFFORTS'] for c in g['SEAT_CLIS']}


PS_EFFORTS = plugin_efforts(globals()['PLUGIN_ROOT'])  # PLUGIN_ROOT: the control part's


def relscan_max(root):
    """release-scan-file's most warnings: the most a diff scan keeps, RELSCANMAX of root's conveyor/lib/relscan.sh
    (lib_max()). A Board run from its release folder (no relscan.sh) has no limit here: None, and the host refuses each
    warning its last scan does not hold."""
    return lib_max(root, 'relscan.sh', 'RELSCANMAX')


RS_FILE_MAX = relscan_max(globals()['PLUGIN_ROOT'])


def pattern_scan_model_ok(x):
    """Whether x is <cli>:<model>:<effort>: a CLI of the engine's list, a model as that CLI names it (it may hold :), and
    an effort of PS_EFFORTS for that CLI: one that CLI takes, as paths.sh lists it; a Board run from its release folder
    (no paths.sh) takes any effort of the shared list for each seat CLI, and the host's tamodel() refuses one that CLI
    does not take (plugin_efforts())."""
    cli, _, rest = x.partition(':')
    model, _, effort = rest.rpartition(':')
    return effort in PS_EFFORTS.get(cli, ()) and globals()['MODEL'].fullmatch(model) is not None  # MODEL: the base part's


def ps_area_ok(x):
    """--area: never from / or -, no empty, . or .. part (a trailing / is kept, as the host takes it), nor .. anywhere:
    no way out of the checkout."""
    return PS_PATH.fullmatch(x) is not None and x[0] not in '/-' and '..' not in x and '//' not in x and '.' not in x.split('/')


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


PS_FLAGS = {'--since': ps_since_ok, '--area': ps_area_ok, '--diff': ps_diff_ok, '--diffs': PS_DIFFS.__contains__, '--source': PS_SOURCES.__contains__, '--model': pattern_scan_model_ok}
SSOT_FLAGS = {'--area': ps_area_ok, '--model': pattern_scan_model_ok}
# What each flag takes, as the checks above read it (PS_PATH, PS_SIDE, PS_SINCE and the ps_*_ok() checks): the 400
# of a value they refuse says it (ps_fault()).
PS_TAKES = {'--since': 'all, <N>d with N from 1 to 3650, or a commit or tag of 1 to 120 letters, digits and _ . / -, from a letter or digit, with no ..',
            '--area': 'a path inside the project of 1 to 200 letters, digits and _ . / -, not from / or -, with no .. or // anywhere and no part that is .',
            '--diff': '<base>..<head> or one commit, of at most 120 letters, digits and _ . / ^ ~ : -, each side not empty and not from -, with no ... and no other ..',
            '--diffs': 'none, hotspots or all', '--source': 'commits, selfheals or both',
            '--model': '<cli>:<model>:<effort>, of a CLI the engine runs and an effort that CLI takes'}


def _flags_fault(v, flags):
    """Why alternating --flag value args v fail flags: None when valid, '' for structural error, or flag reason."""
    if len(v) % 2:
        return ''
    seen = set()
    for k, x in zip(v[0::2], v[1::2]):
        if k not in flags:
            return ''
        if k in seen:
            return f'{k} goes once; nothing ran'
        if not flags[k](x):
            return f'{k} takes {PS_TAKES[k]}; nothing ran'
        seen.add(k)
    return '--since and --diff do not go together; nothing ran' if {'--since', '--diff'} <= seen else None


def ps_fault(a, v):
    """Why the args v of a pattern-scan, ssot-audit, pattern-scan-dismiss or ssot-dismiss (a) are refused: None when
    they pass; else the 400's text, the flag at fault and what it takes, never the value sent; '' for a shape with no
    flag to name. pattern_scan_ok() reads it too."""
    g = globals()  # RUN_ID, said_ok() and MAX_SAID are the base part's, run in this namespace
    if a in ('pattern-scan', 'ssot-audit'):
        return _flags_fault(v, PS_FLAGS if a == 'pattern-scan' else SSOT_FLAGS)
    if a == 'ssot-dismiss':
        if not (len(v) == 3 and SSOT_PAIR_ID.fullmatch(v[0]) and v[1] == '--why'):
            return ''
        return None if g['said_ok'](v[2]) else f'--why takes one line of 1 to {g["MAX_SAID"]} printable characters, with no space at its start or end; nothing changed'
    if not (len(v) == 4 and g['RUN_ID'].fullmatch(v[0]) and PS_PATTERN.fullmatch(v[1]) and v[2] == '--why'):
        return ''
    return None if g['said_ok'](v[3]) else f'--why takes one line of 1 to {g["MAX_SAID"]} printable characters, with no space at its start or end; nothing changed'


def pattern_scan_why(a, v):
    """The 400's text of the pattern-scan, pattern-scan-dismiss, ssot-audit or ssot-dismiss args v that
    pattern_scan_ok() refuses (ps_fault()). None for any other action or shape, which gets the plain 400."""
    return (ps_fault(a, v) or None) if a in ('pattern-scan', 'pattern-scan-dismiss', 'ssot-audit', 'ssot-dismiss') else None


def pattern_scan_ok(a, v):
    """Whether the args are one pattern scan action's (a: pattern-scan, pattern-scan-file or pattern-scan-dismiss),
    one of the Diff Scan's (release-scan-dismiss, release-scan-keep or release-scan-file), or one of the SSOT audit's
    (ssot-audit, ssot-audit-stop, ssot-dismiss, ssot-restore or ssot-file)."""
    g = globals()  # RUN_ID, said_ok() and suite_file_rest_ok() are the base part's, run in this namespace
    if a in ('release-scan-dismiss', 'release-scan-keep'):  # <pattern id> <file> <line>, then --why <reason> of 200 characters at most for a dismiss, then --sha <the scan's commit> --base <its tag>
        return (len(v) == (9 if a == 'release-scan-dismiss' else 7) and PS_PATTERN.fullmatch(v[0]) is not None and g['TEST_FILE'].fullmatch(v[1]) is not None
                and g['ISSUE'].fullmatch(v[2]) is not None and (len(v) == 7 or (v[3] == '--why' and g['said_ok'](v[4]) and len(v[4]) <= 200))
                and v[-4] == '--sha' and RS_SHA.fullmatch(v[-3]) is not None and v[-2] == '--base' and RS_TAG.fullmatch(v[-1]) is not None)
    if a == 'release-scan-file':  # each <pattern id>:<file>:<line> (RSWARN, commands/release-scan.sh); TEST_FILE has no colon
        return 1 <= len(v) <= (RS_FILE_MAX or len(v)) and all(len(w) == 3 and PS_PATTERN.fullmatch(w[0]) is not None and g['TEST_FILE'].fullmatch(w[1]) is not None
                                                  and g['ISSUE'].fullmatch(w[2]) is not None for w in (x.split(':') for x in v))
    if a == 'pattern-scan':
        if len(v) == 2 and v[0] == 'stop':
            return g['RUN_ID'].fullmatch(v[1]) is not None
        return ps_fault(a, v) is None
    if a == 'pattern-scan-file':
        return len(v) >= 1 and g['RUN_ID'].fullmatch(v[0]) is not None and g['suite_file_rest_ok'](v[1:])
    if a == 'ssot-audit-stop':
        return len(v) == 1 and g['RUN_ID'].fullmatch(v[0]) is not None
    if a == 'ssot-restore':
        return len(v) == 1 and SSOT_PAIR_ID.fullmatch(v[0]) is not None
    if a == 'ssot-file':
        return len(v) >= 1 and g['RUN_ID'].fullmatch(v[0]) is not None and g['suite_file_rest_ok'](v[1:], ssot=True)
    return a in ('pattern-scan-dismiss', 'ssot-audit', 'ssot-dismiss') and ps_fault(a, v) is None


def file_stdin(action, args):
    """The stdin of the host's command of a filing (suite-plan-file, pattern-scan-file or ssot-file, suite_plan_script()):
    its arguments, each ended by a NUL, which no checked value holds. They never go in the command, which bash -c and ssh
    take as one argument of at most 128 KiB on Linux, less than a filing's texts may be once quoted. None for any other action."""
    return ''.join(x + '\0' for x in args) if action in ('suite-plan-file', 'pattern-scan-file', 'ssot-file') else None


def pattern_scan_script(action, args, conv, home, main):
    """The command of one checked pattern scan, Diff Scan or SSOT audit action; a filing's is suite-plan-file's
    (suite_plan_script(), the base part's)."""
    if action in ('pattern-scan-file', 'ssot-file'):
        return globals()['suite_plan_script'](action, args, conv, home, main)
    words = ' '.join(shlex.quote(x) for x in args)
    if action in ('pattern-scan', 'ssot-audit'):
        return f'{conv} testaction {action} {words}'.rstrip()
    if action == 'ssot-audit-stop':
        return f'{conv} testaction ssot-audit stop {words}'
    if action in ('ssot-dismiss', 'ssot-restore'):
        return f'{conv} ssot-audit {action.removeprefix("ssot-")} {words}'
    if action.startswith('release-scan-'):  # the Diff Scan's Dismiss, Keep and File a fix card
        return f'{conv} release-scan {action.removeprefix("release-scan-")} {words}'
    return f'{conv} pattern-scan dismiss {words}'
