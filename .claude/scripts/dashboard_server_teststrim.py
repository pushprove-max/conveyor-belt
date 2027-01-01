# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the Tests page's Trim Tests view (.claude/dashboard/parts/tests-trim.js). POST control
# {action: tests-trim, args} takes five shapes, each one call of `conveyor.sh tests trim` (conveyor/commands/tests-trim.sh):
#   [scan, <test file>...]            Find unneeded tests: one session of the Tests model for each file that changed;
#   [stop]                            Stop, while a scan runs;
#   [save, <choices json>]            Save for later;
#   [cards, <choices json>]           Trim tests: the cards, one for each group of files;
#   [back, <card entry id>, <test file>, <case>]  Put back: a card that restores one removed case.
# Each starts sessions or makes cards, so all are an admin's alone (the handler part). The engine checks the choices
# themselves (pylib/trimtests.py draft()). The answer is the command's output.
import json
import re
import shlex

import dashboard_server_base as _base
import dashboard_server_control as _control

TRIM_FILES_MAX = 300  # the files of one scan
# The longest text of the choices: the command is one argument of the host's shell, which takes up to 128 KiB.
TRIM_JSON_MAX = 100_000
TRIM_BODY = 14 * _base.MAX_CONTROL_BODY  # the most a tests-trim request may be: choices of TRIM_JSON_MAX, quoted
TRIM_ID = re.compile(r'[0-9a-f]{12}')
TRIM_CASE = re.compile(r'[^\x00-\x1f\x7f]{1,1000}')


def trim_file(x):
    return _control.TEST_FILE.fullmatch(x) is not None and '..' not in x.split('/')


def trim_choices(text):
    """The choices of Save for later or Trim tests as an object; None for any other text."""
    if len(text) > TRIM_JSON_MAX:
        return None
    try:
        v = json.loads(text)
    except ValueError:
        return None
    return v if isinstance(v, dict) and set(v) == {'groups'} else None


def tests_trim_ok(v):
    """Whether v is the arguments of one tests-trim action (the module's list of shapes)."""
    if not v or not all(isinstance(x, str) for x in v):
        return False
    if v[0] == 'scan':
        return 2 <= len(v) <= TRIM_FILES_MAX + 1 and len(set(v)) == len(v) and all(trim_file(x) for x in v[1:])
    if v[0] in ('save', 'cards'):
        return len(v) == 2 and trim_choices(v[1]) is not None
    if v[0] == 'back':
        return len(v) == 4 and TRIM_ID.fullmatch(v[1]) is not None and trim_file(v[2]) and TRIM_CASE.fullmatch(v[3]) is not None
    return v == ['stop']


def tests_trim_script(args, conv):
    """The command of a checked tests-trim action (tests_trim_ok())."""
    if args[0] in ('save', 'cards'):
        args = [args[0], json.dumps(trim_choices(args[1]), separators=(',', ':'))]
    return f'{conv} tests trim {shlex.join(args)}'
