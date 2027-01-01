# SPDX-License-Identifier: Apache-2.0
# The group GitHub checks of the Rules tab: the checks of its POST /control actions (dashboard_server_control.py) and the
# host commands of its reads, GET /api/github-checks/<what> (dashboard_server_handler.py). The host checks each value again.
import re
import shlex

import dashboard_server_base as _base

# github-checks starts a background job on the host; the others are settings of the control record.
ACTIONS = frozenset({'github-checks', 'card-checks', 'deploy-checks', 'push-checks'})
ADMIN_WHY = 'only an admin changes the GitHub checks'
PATH = '/api/github-checks/'
WORKFLOW = re.compile(r'\.github/workflows/[A-Za-z0-9._-]+\.(yml|yaml)')
OS_LIST = re.compile(r'(linux|windows|macos)(,(linux|windows|macos)){0,2}')
DRAFT = re.compile(r'[0-9a-f]{64}')  # the hash of the agent's workflow that the admin saw
CONTROL_CHARS = re.compile(r'[\x00-\x1f\x7f]')
# Each read: the query keys it takes with the project, the seconds it may take, and if its answer is JSON.
READS = {
    'state': ((), 30, True),
    'list': ((), 150, True),  # a GitHub read a workflow file, one after another
    'paths': ((), 30, True),
    'secrets': (('use',), 90, True),
    'show': (('purpose', 'use', 'os'), 90, False),
}


def _names_ok(v):
    """Whether v is a list of names or paths for the engine: each a line of text, at most 500 characters long."""
    return 1 <= len(v) <= 200 and all(0 < len(x) <= 500 and not CONTROL_CHARS.search(x) for x in v)


def _workflow_ok(x):
    return WORKFLOW.fullmatch(x) is not None


def control_ok(a, v):
    """Whether (a, v) is an action of this group with its arguments; None for another action."""
    if a == 'github-checks':
        return (v == ['write']
                or len(v) == 5 and v[:4] == ['setup', 'deploy', 'write', '--draft'] and DRAFT.fullmatch(v[4]) is not None
                or len(v) == 5 and v[:4] == ['setup', 'card', 'new', '--os'] and OS_LIST.fullmatch(v[4]) is not None
                or len(v) == 4 and v[0] == 'setup' and v[1] in ('card', 'deploy') and v[2] == 'use' and _workflow_ok(v[3]))
    if a == 'push-checks':
        return _names_ok(v)
    if a in ('card-checks', 'deploy-checks') and v[:1] == ['workflow']:
        return len(v) == 2 and (v[1] == 'clear' or _workflow_ok(v[1]))
    if a == 'card-checks':
        return (v[:1] == ['paths'] and _names_ok(v[1:])
                or len(v) == 2 and (v[0] == 'wait' and re.fullmatch(r'[1-9]|1[0-9]|20', v[1]) is not None or v[0] == 'repair' and v[1] in ('on', 'off')))
    return False if a in ACTIONS else None


def read_args(what, qs):
    """The arguments of github-checks for the read what with the query qs, or None when the two do not go together."""
    use = qs.get('use')
    if use is not None and not _workflow_ok(use):
        return None
    if what == 'secrets':
        return ['secrets', 'deploy', *(['use', use] if use else ['write']), '--json']
    if what == 'show':
        purpose, os_list = qs.get('purpose'), qs.get('os')
        if use and purpose in ('card', 'deploy') and os_list is None:
            return ['show', purpose, 'use', use]
        if not use and purpose == 'card' and os_list and OS_LIST.fullmatch(os_list):
            return ['show', 'card', 'new', '--os', os_list]
        return None
    return [what, '--json']


def script(args, main, record):
    """The host's command conveyor.sh github-checks <args> on the record's checkout."""
    q = shlex.quote
    return (f'{_base.portable_path(main)}{_base.OWNER_ENV}CONVEYOR_MAIN={q(record or main)} bash {q(main + "/conveyor/conveyor.sh")} '
            f'github-checks {" ".join(q(x) for x in args)}')
