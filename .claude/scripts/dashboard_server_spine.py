# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after the base and control parts, not a module of its
# own: the Rules tab's Card Spine row (parts/rules-spine.js). Its Save sends the difference between the Spine and the
# files picked as one action, spine [add <test file>...] [remove <test file>...], and the host runs it as one
# `conveyor.sh tests spine add <file>... remove <file>...` (or `tests spine remove <file>...`), the one writer of
# test.cardSpine (conveyor/commands/tests.sh), which checks each file again and writes both parts in one write under the
# pack's lock: a file it refuses in either part, as one another tab took out already, changes nothing.
# Each run is told --commit no, as the Board's other pack changes (test-settings, testrules) leave the pack in main's
# checkout and commit nothing.
import shlex  # already in the namespace run_part() gives; named here so ruff finds the name the code below uses

SPINE_FILES_MAX = 2000  # the most files one save names, both lists together
# The most a spine request may be: SPINE_FILES_MAX paths of up to 300 characters is more than a Board sends; this is
# room for the picks of a large project, with the rest of the request.
SPINE_BODY = 8 * globals()['MAX_CONTROL_BODY']


def spine_lists(v):
    """The (add, remove) lists of spine's arguments v: `add` then one file or more, `remove` then one file or more,
    either part left out but not both, add first; each file a test file's path as the Tests page sends one
    (TEST_FILE, the control part's) with no `..` part, never twice in the two lists. None for any other shape."""
    add, remove, rest = [], [], list(v)
    if rest[:1] == ['add']:
        i = rest.index('remove') if 'remove' in rest else len(rest)
        add, rest = rest[1:i], rest[i:]
        if not add:
            return None
    if rest[:1] == ['remove']:
        remove, rest = rest[1:], []
        if not remove:
            return None
    files = add + remove
    # The words add and remove are no file: a second remove, or add after remove, is a shape not taken.
    if rest or not files or len(files) > SPINE_FILES_MAX or len(set(files)) != len(files) or {'add', 'remove'} & set(files):
        return None
    return (add, remove) if all(globals()['TEST_FILE'].fullmatch(x) and '..' not in x.split('/') for x in files) else None


def spine_ok(v):
    """Whether v is the arguments of one spine action (spine_lists())."""
    return spine_lists(v) is not None


def spine_script(args, conv):
    """The command of a checked spine action: one `tests spine` call, `add` with the files to add, then `remove` with
    the files to take out, each part only when it has files."""
    add, remove = spine_lists(args)
    return f'{conv} tests spine ' + ' '.join(f'{op} ' + ' '.join(shlex.quote(x) for x in fs)
                                             for op, fs in (('add', add), ('remove', remove)) if fs) + ' --commit no'
