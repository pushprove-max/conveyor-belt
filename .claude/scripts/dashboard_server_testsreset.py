# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after the base and control parts, not a module of its
# own: the Tests page's Suite reset view (.claude/dashboard/parts/tests-reset.js, #3006). POST control {action:
# tests-reset, args} takes three shapes, each one call of `conveyor.sh tests reset` (conveyor/commands/tests-reset.sh),
# which checks each value again and is the one writer of the plan file:
#   [report]               the view's open: `tests reset report --board` builds the report the snapshot's tests.reset reads;
#   [plan, <plan json>]    Save plan: `tests reset save <plan json>` writes .conveyor/tests-reset.plan.json, the file
#                          `tests reset plan` writes, then the report is built again, so the view shows the plan saved;
#   [apply, --plan, <id>]  Review and apply's second press: `tests reset apply --plan <id>`, with the blob id of the
#                          committed plan the view reviewed (the report's committedId), which tags main's head, makes the
#                          branch and changes nothing on main. Its refusals (another plan committed since the review, no
#                          committed plan, no replay, a tag or branch that exists, a remove list over 80%) are its
#                          answer, with their reason.
# plan and apply are an admin's alone (the handler part). The answer is the command's output.
import json  # already in the namespace run_part() gives; named here so ruff finds the names the code below uses
import re
import shlex

RESET_LISTS = ('spine', 'keep', 'remove', 'undecided')
# The longest plan text taken: the command is one argument of the host's shell, which takes up to 128 KiB.
RESET_PLAN_MAX = 100_000
RESET_BODY = 14 * globals()['MAX_CONTROL_BODY']  # the most a tests-reset request may be: a plan of RESET_PLAN_MAX, quoted
RESET_BLOB = re.compile(r'[0-9a-f]{40}(?:[0-9a-f]{24})?')  # a git blob id (SHA-1 or SHA-256): apply's --plan


def tests_reset_plan(text):
    """The plan of Save plan's text: an object of the four lists (RESET_LISTS) and no other key, each a list of paths of
    the shape a test file's path is sent in (TEST_FILE, the control part's) with no `..` part, no path twice in the
    four. None for any other shape."""
    if not isinstance(text, str) or len(text) > RESET_PLAN_MAX:
        return None
    try:
        v = json.loads(text)
    except ValueError:
        return None
    if not isinstance(v, dict) or set(v) != set(RESET_LISTS) or not all(isinstance(v[k], list) for k in RESET_LISTS):
        return None
    fs = [x for k in RESET_LISTS for x in v[k]]
    ok = all(isinstance(x, str) and globals()['TEST_FILE'].fullmatch(x) and '..' not in x.split('/') for x in fs)
    return {k: v[k] for k in RESET_LISTS} if ok and len(set(fs)) == len(fs) else None


def tests_reset_ok(v):
    """Whether v is the arguments of one tests-reset action: [report], [plan, <plan json>] or [apply, --plan, <blob id>]."""
    return (v == ['report'] or (len(v) == 2 and v[0] == 'plan' and tests_reset_plan(v[1]) is not None)
            or (len(v) == 3 and v[:2] == ['apply', '--plan'] and isinstance(v[2], str) and RESET_BLOB.fullmatch(v[2]) is not None))


def tests_reset_script(args, conv):
    """The command of a checked tests-reset action (tests_reset_ok())."""
    if args == ['report']:
        return f'{conv} tests reset report --board'
    if args[0] == 'apply':
        return f'{conv} tests reset apply --plan {args[2]}'
    plan = json.dumps(tests_reset_plan(args[1]), separators=(',', ':'))
    return f'{conv} tests reset save {shlex.quote(plan)} && {{ {conv} tests reset report --board > /dev/null || :; }}'
