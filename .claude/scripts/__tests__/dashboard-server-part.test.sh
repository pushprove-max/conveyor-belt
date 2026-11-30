#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Needs you's Change Done-when and Retry fresh on a blocked split part go through POST /control: action part
# (<card id> amend <items>) runs `conveyor.sh part <card id> amend --done-when <file>` with the items in a file of its
# own, removed after, and retry <card id> --fresh runs `conveyor.sh retry <card id> --fresh`.
# Bug each case catches: the server refused part (control_ok had no part branch) and refused retry --fresh with a
# split part's card id (it took an issue number only), so the Board could neither amend a part nor retry it fresh;
# a shape that reaches the host's shell unchecked; items the host's command did not get whole, or whose file was left.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/m/conveyor" "$W/tmp"
# stub: the host's conveyor.sh, which prints its arguments, the Done-when file and whether it is there, and fails on a card named bad
printf '%s\n' 'echo "args: $*"; cat "$5"; echo "file: $5"; [ "$2" != c20261130T010000-bad-0 ]' > "$W/m/conveyor/conveyor.sh"
"$PY" -I - "$HERE/.." "$W" <<'EOF'
import os, subprocess, sys
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
w = sys.argv[2]
passed = 0
PART = 'c20261130T010000-project-0'


def check(case, ok, why=''):
    global passed
    if not ok:
        print('FAIL [%s]: %s' % (case, why), file=sys.stderr)
        sys.exit(1)
    passed += 1


ok = lambda action, args: ds.control_ok({'action': action, 'args': args, 'repo': 'project'})
# The finding's proof inputs: retry --fresh by a split part's card id, and part amend.
check('takes retry fresh of a split part', ok('retry', [PART, '--fresh']), ['retry', PART, '--fresh'])
cmd = ds.control_script('retry', [PART, '--fresh'], '/m', '2026-11-30', '/r', 'u')
check('runs retry fresh by the card id', cmd.endswith(' retry %s --fresh' % PART) and 'CONVEYOR_MAIN=/r ' in cmd, cmd)
check('still takes retry fresh of an issue', ok('retry', ['13', '--fresh']), ['retry', '13', '--fresh'])
for args in (['c20261130T010000-project-12', '--fresh'], [PART, '--again'], ['c20261130T010000-pro;id-0', '--fresh']):
    check('refuses retry %s' % args, not ok('retry', args), ['retry'] + args)
for items in ('- The page loads.', '- The page loads.\n- It shows the total.\n', '\n- One\n\n- Two\n', '- ' + 'x' * 2000):
    check('takes part amend %r' % items[:40], ok('part', [PART, 'amend', items]), ['part', PART, 'amend', items])
for args in ([], [PART], [PART, 'amend'], [PART, 'amend', ''], [PART, 'amend', '\n  \n'], [PART, 'amend', 'The page loads.'],
             [PART, 'amend', '- One\nTwo'], [PART, 'amend', '-One'], [PART, 'amend', '- '], [PART, 'amend', '- One\t'],
             [PART, 'amend', '- One\r'], [PART, 'amend', '- ' + 'x' * 2500], [PART, 'change', '- One'],
             [PART, 'amend', '- One', '- Two'], ['c20261130T010000-project-12', 'amend', '- One'], ['13', 'amend', '- One'],
             ['c20261130T010000-pro;id-0', 'amend', '- One'], ['-' + PART, 'amend', '- One'], [PART, 'amend', ['- One']]):
    check('refuses part %r' % args, not ok('part', args), ['part'] + args)
items = "- It's $(id) `x`\n- Two"
run = lambda card: subprocess.run(['bash', '-c', ds.control_script('part', [card, 'amend', items], w + '/m', '2026-11-30', '/r', 'u')],
                                  capture_output=True, text=True, env=dict(os.environ, TMPDIR=w + '/tmp'))
r = run(PART)
out = r.stdout.split('\n')
check('part runs part amend --done-when on the record', r.returncode == 0 and out[0].startswith('args: part %s amend --done-when %s/tmp/' % (PART, w)), (r.stdout, r.stderr))
check('part gives the items whole', out[1:3] == ["- It's $(id) `x`", '- Two'], out)
check('part removes its file', out[3].startswith('file: ' + w + '/tmp/') and os.listdir(w + '/tmp') == [], (out, os.listdir(w + '/tmp')))
r = run('c20261130T010000-bad-0')
check('a refused amend fails the action, its file removed', r.returncode != 0 and os.listdir(w + '/tmp') == [], (r.returncode, r.stdout, os.listdir(w + '/tmp')))
print('dashboard-server-part: %d passed' % passed)
EOF
