#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# control_cli.py, the /units pane's way to the Board's actions (hooks/units-fetch.sh act): for each action of
# .claude/dashboard/actions.json (each id, and each action an id's Undo sends) it gives the command the Board's server
# builds for the same body (control_script, or machine_script for the machine's pause and resume), and it refuses a
# body the server refuses (control_ok), an action the list does not name and a repo the host file has no record of.
# Bugs it catches: the pane runs a command the Board would not run for the same press (another action, other
# arguments, another checkout), or runs one the Board refuses; an id added to the list with no command here.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
# One machine: the host file names no ssh target, so the engine is this copy of Conveyor and the machine is steered
# as CONVEYOR_MAIN's checkout.
mkdir -p "$T/cfg/conveyor" "$T/main"
printf '%s\n' '{"records": [{"repo": "alpha", "main": "/srv/alpha"}, {"repo": "beta", "main": "/srv/beta"}]}' > "$T/cfg/conveyor/host.json"
XDG_CONFIG_HOME=$T/cfg CONVEYOR_MAIN=$T/main "$PY" -I - "$HERE/.." "$T" <<'EOF'
import contextlib
import datetime
import importlib.util
import io
import json
import os
import sys

SCRIPTS, T = sys.argv[1], sys.argv[2]
sys.path.insert(0, SCRIPTS)
import dashboard_server as ds  # noqa: E402

spec = importlib.util.spec_from_file_location('control_cli', os.path.join(SCRIPTS, 'control_cli.py'))
cli = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cli)
passed = 0


def check(case, ok, why=''):
    global passed
    if not ok:
        print('FAIL [%s]: %s' % (case, why), file=sys.stderr)
        sys.exit(1)
    passed += 1


def run(argv):
    """control_cli.py's main on argv: (exit status, stdout, stderr)."""
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = cli.main(argv)
    return rc, out.getvalue(), err.getvalue()


with open(os.path.join(SCRIPTS, '..', 'dashboard', 'actions.json')) as f:
    acts = json.load(f)
host, target, main, records = ds.conveyor_host()
today = datetime.datetime.now(ds.ET).strftime('%Y-%m-%d')
card = 'c20261130T142444-alpha-0'  # a split part's card id: issue 0
# Each action as the pane sends it (its arguments) and as the Board posts it: the action and the arguments of its body.
SENT = {
    'pause': ([], 'pause', []), 'resume': ([], 'resume', []), 'stop': ([], 'stop', []),
    'full-test-push': ([], 'full-test', ['push']), 'push-now': ([], 'push-now', []), 'full-test': ([], 'full-test', []),
    'merge-pr': (['2011'], 'merge-pr', ['2011']), 'retry': (['12'], 'retry', ['12']), 'retry-fresh': ([card], 'retry', [card, '--fresh']),
    'fix': (['12', '--fresh'], 'retry', ['12', '--fresh']), 'unblock': (['12'], 'unblock', ['12']),
    'close': (['12'], 'close', ['12']), 'approve': (['12', 'after the release'], 'approve', ['12', 'after the release']),
    'decline': (['12', 'not this one'], 'decline', ['12', 'not this one']), 'release': (['12'], 'release', ['12']),
    'hold': (['12'], 'hold', ['12']), 'release-skip': (['1.2.0'], 'release-run', ['skip', '1.2.0']),
    # The buttons of a card on the belt, which only the Board offers: each by its card id.
    'skip-tests-land': ([card], 'skip-tests-land', [card]), 'skip-tests-fix': ([card], 'skip-tests-fix', [card]),
    'stop-card': ([card], 'stop-card', [card]), 'start-over': ([card], 'start-over', [card]),
}
MACHINE = {'machine-pause': 'pause', 'machine-resume': 'resume'}
# Bug caught: the cases below run for each id the list has, so an id taken out of actions.json (stop) dropped its own
# case, and a changed press count or key changed no case. The list must hold each id with the presses, Undo and key
# docs/units.md gives it (two presses for a step that cannot be undone, one with an Undo for the others).
DESIGN = {
    'pause': (1, 'resume', 'p'), 'resume': (1, 'pause', 'p'), 'stop': (2, None, 's'),
    'machine-pause': (1, 'machine-resume', 'a'), 'machine-resume': (1, 'machine-pause', 'a'),
    'full-test-push': (2, None, 'l'), 'push-now': (2, None, 'n'), 'full-test': (2, None, 't'), 'merge-pr': (2, None, 'g'),
    'retry': (2, None, None), 'retry-fresh': (2, None, None), 'fix': (2, None, None), 'unblock': (1, 'release', None),
    'close': (2, None, None), 'approve': (2, None, None), 'decline': (2, None, None), 'release': (1, 'hold', None),
    'release-skip': (2, None, None), 'skip-tests-land': (2, None, None), 'skip-tests-fix': (2, None, None),
    'stop-card': (2, None, None), 'start-over': (2, None, None),
}
got = {a['id']: (a['presses'], a['undo'], a['key']) for a in acts}
check('actions_list_is_the_design', got == DESIGN,
      'actions.json differs from the design: missing %s, extra %s, changed %s' % (
          sorted(set(DESIGN) - set(got)), sorted(set(got) - set(DESIGN)),
          sorted((k, got[k], DESIGN[k]) for k in set(got) & set(DESIGN) if got[k] != DESIGN[k])))
names =[a['id'] for a in acts] + [a['undo'] for a in acts if a['undo']]
for name in dict.fromkeys(names):
    if name in MACHINE:
        want = ds.machine_script(MACHINE[name], main, target)
        check('machine_%s_is_the_machine_route' % name, want.endswith(' machine ' + MACHINE[name]) and want.startswith('CONVEYOR_MAIN=' + T + '/main '), want)
        argv, action = [name, 'alpha'], 'machine'
        rc, out, err = run(argv)
    else:
        check('has_a_body_%s' % name, name in SENT, 'actions.json names %s, which this test sends no body for' % name)
        given, action, args = SENT[name]
        check('server_takes_%s' % name, ds.control_ok({'action': action, 'args': args, 'repo': 'beta'}), (action, args))
        want = ds.control_script(action, args, main, today, '/srv/beta', ds.LOCAL)
        argv = [name, 'beta'] + given
        rc, out, err = run(argv)
    check('prints_%s' % name, (rc, out) == (0, want + '\n'), 'control_cli.py %s: exit %s, printed %r, said %r; the server runs %r' % (name, rc, out, err, want))
    # Bug caught: units-fetch.sh act waited 200 s for every action, where the server waits control_timeout() of the
    # action it posts as (100 s for pause): --timeout prints that wait first, then the same command.
    rc, out, err = run(['--timeout'] + argv)
    check('timeout_%s' % name, (rc, out) == (0, '%d\n%s\n' % (ds.control_timeout(action), want)),
          'control_cli.py --timeout %s: exit %s, printed %r, said %r; the server waits %s s' % (' '.join(argv), rc, out, err, ds.control_timeout(action)))

# Refused as the server refuses it, or as no action of the list: exit 2, nothing printed, the reason said.
for case, argv in (('server_refuses_retry_of_no_issue', ['retry', 'alpha', 'x']), ('server_refuses_pause_with_args', ['pause', 'alpha', '1']),
                   ('fix_needs_its_arguments', ['fix', 'alpha', '12']), ('machine_takes_no_args', ['machine-pause', 'alpha', 'x']),
                   ('not_in_the_list', ['cap', 'alpha', '5']), ('no_such_record', ['pause', 'gamma']), ('no_repo', ['pause']),
                   # Bug: release-skip sent `release-run skip` with no version, or a suite mode a release with no suite cannot take.
                   ('release_skip_needs_a_version', ['release-skip', 'alpha']), ('release_skip_takes_no_mode', ['release-skip', 'alpha', '1.2.0', '--serial']),
                   # Bug: --timeout printed a wait for a refused action, which units-fetch.sh would then run.
                   ('timeout_of_a_refused_action', ['--timeout', 'retry', 'alpha', 'x']), ('timeout_with_no_repo', ['--timeout', 'pause']), ('timeout_alone', ['--timeout'])):
    if argv[0] in SENT and case.startswith('server_'):
        check('control_ok_refuses_' + case, not ds.control_ok({'action': argv[0], 'args': argv[2:], 'repo': argv[1]}), argv)
    rc, out, err = run(argv)
    check(case, rc == 2 and out == '' and err.strip() != '', 'control_cli.py %s: exit %s, printed %r, said %r' % (' '.join(argv), rc, out, err))
check('cap_is_a_server_action', ds.control_ok({'action': 'cap', 'args': ['5'], 'repo': 'alpha'}), 'the not-in-the-list case must be one only the list refuses')
# Order first's release goes as `release --plain <issue>...` (at most 50 issues), so the host keeps a hold set again
# after an edit; the server refused it, or took --plain with no issue, a word that is no issue, or one too many.
fifty = [str(n) for n in range(1000, 1050)]
for args, want in ((['--plain', '12'], True), (['--plain'] + fifty, True), (['--plain'], False), (['--plain', 'x'], False),
                   (['--plain'] + fifty + ['1050'], False), (['12', '--plain'], False), (['--plain', '--plain', '12'], False)):
    check('release_plain_%d_%s' % (len(args), want), ds.control_ok({'action': 'release', 'args': args, 'repo': 'beta'}) is want, args)

# A build machine: the machine is steered as the host's main, which the server's /machine route ran before.
with open(os.path.join(T, 'cfg', 'conveyor', 'host.json'), 'w') as f:
    json.dump({'host': 'far', 'ssh': 'me@far', 'main': '/srv/m', 'records': [{'repo': 'alpha', 'main': '/srv/a'}]}, f)
rc, out, err = run(['machine-pause', 'alpha'])
check('machine_pause_on_a_build_machine', (rc, out) == (0, 'CONVEYOR_MAIN=/srv/m bash /srv/m/conveyor/conveyor.sh machine pause\n'), (rc, out, err))
print('control-cli: %d passed' % passed)
EOF
