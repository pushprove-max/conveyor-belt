#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""control_cli.py <action> <repo> [<arg>...] -- the command the Board's server runs for one action, printed for
hooks/units-fetch.sh act to run on the host, so the /units pane and the Board send the same command.

The action is an id of .claude/dashboard/actions.json, or the action an id's Undo sends. Each is the POST /control
action of the same name, with these exceptions: full-test-push is full-test push (Push landed), retry-fresh is retry
<card> --fresh (Retry fresh), fix is retry <issue> with the fix's arguments (Fix, which has at least one),
release-skip is release-run skip <version> (Release without tests), and
machine-pause and machine-resume are POST /machine's pause and resume, which name no project. The body is checked
as the server checks it (control_ok, machine_ok), the repo must be a record of the host file, and the command is the
server's own (control_script, machine_script), for the Board user "this device" (LOCAL), as a request from the
Board's own machine is. The host file is read for CONVEYOR_MAIN, else for this checkout (board_main()).
Exit 0 with the command on stdout; exit 2 with the reason on stderr when the action is refused. With --timeout first,
the command comes after one line: the seconds the server gives the action (control_timeout). It imports the Board's
server, so it runs with the Board's python (its virtualenv), as dashboard.sh runs the server.
"""
import datetime
import importlib.util
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ACTIONS = os.path.join(HERE, '..', 'dashboard', 'actions.json')
ENTRY_KEYS = {'id', 'presses', 'undo', 'key'}
# The ids the Board posts as another action: (that action, the arguments it adds after the ones given).
POSTS = {'full-test-push': ('full-test', ['push']), 'retry-fresh': ('retry', ['--fresh']), 'fix': ('retry', [])}
# The ids the Board posts as another action with arguments before the ones given: (that action, those arguments).
LEADS = {'release-skip': ('release-run', ['skip'])}
MACHINE = {'machine-pause': 'pause', 'machine-resume': 'resume'}


class Refused(Exception):
    pass


def server():
    spec = importlib.util.spec_from_file_location('dashboard_server', os.path.join(HERE, 'dashboard_server.py'))
    ds = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(ds)
    return ds


def known_actions():
    """The ids of actions.json and the actions their Undo sends. Refused, naming the entry, when an entry is not
    {id, presses, undo, key} with an id and an undo (or null) that are text."""
    try:
        with open(ACTIONS, encoding='utf-8') as f:
            acts = json.load(f)
    except (OSError, ValueError) as e:
        raise Refused(f'.claude/dashboard/actions.json does not read: {e}') from e
    if not isinstance(acts, list):
        raise Refused('.claude/dashboard/actions.json is not a list')
    for i, a in enumerate(acts, 1):
        if not (isinstance(a, dict) and set(a) == ENTRY_KEYS and isinstance(a['id'], str) and (a['undo'] is None or isinstance(a['undo'], str))):
            raise Refused(f'.claude/dashboard/actions.json entry {i} is not {{id, presses, undo, key}}')
    return {a['id'] for a in acts} | {a['undo'] for a in acts if a['undo']}


def command(ds, name, repo, args):
    """The command for one action of actions.json on the record repo. Refused, with the reason, as the server refuses it."""
    if name not in known_actions():
        raise Refused(f'{name} is not an action of .claude/dashboard/actions.json')
    try:
        _, target, main, records = ds.conveyor_host()
    except ValueError as e:
        raise Refused(str(e)) from e
    record = records.get(repo)
    if record is None:
        raise Refused(f'conveyor/host.json has no record {repo}')
    if name in MACHINE:
        if args or not ds.machine_ok({'action': MACHINE[name]}):
            raise Refused(f'the Board does not send {name} with arguments')
        try:
            return ds.machine_script(MACHINE[name], main, target)
        except ValueError as e:
            raise Refused(str(e)) from e
    action, more = POSTS.get(name, (name, []))
    action, lead = LEADS.get(name, (action, []))
    body = {'action': action, 'args': lead + args + more, 'repo': repo}
    if not ds.control_ok(body) or (name == 'fix' and len(args) < 2):
        raise Refused(f'the Board does not send {" ".join([name, *args])}')
    today = datetime.datetime.now(ds.ET).strftime('%Y-%m-%d')
    return ds.control_script(action, body['args'], main, today, record, ds.LOCAL)


def limit(ds, name):
    """The seconds the server gives the action (control_timeout), by the action it posts as."""
    if name in MACHINE:
        return ds.control_timeout('machine')
    action = POSTS.get(name, (name, []))[0]
    return ds.control_timeout(LEADS.get(name, (action, []))[0])


def main(argv):
    wait = argv[:1] == ['--timeout']
    argv = argv[1:] if wait else argv
    if len(argv) < 2:
        print('usage: control_cli.py [--timeout] <action> <repo> [<arg>...]', file=sys.stderr)
        return 2
    try:
        ds = server()
        c = command(ds, argv[0], argv[1], argv[2:])
        if wait:
            print(limit(ds, argv[0]))
        print(c)
    except Refused as e:
        print(f'control_cli.py: {e}; nothing changed', file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
