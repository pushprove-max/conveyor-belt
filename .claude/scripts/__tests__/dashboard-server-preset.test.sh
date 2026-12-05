#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Rules tab's presets go through POST /control action preset: the server takes the shapes `conveyor.sh preset`
# takes (list, show, diff, apply with --skip, undo, save, export, import, delete) and runs them on the host; an import
# sends the text of the file the page read, which the host's command reads from a file of its own, removed after.
# The rule Test step's teststep=on|solo, the rule Follow-up depth's followupdepth=<1-5> and the rule Mutation checks'
# mutwhen=<off|test|build|both> and mutmin=<1-100>, and the Reviews rows' reviewsmax=<1-50> and reviewsmin=<1-50>, go
# through action rules.
# Bug each case catches: a shape that reaches the host's shell unchecked, a preset action the Board sends that the
# server refuses, or an import whose text the host's command did not get whole, or whose file was left behind.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
W=$(mktemp -d) || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/m/conveyor" "$W/tmp"
# stub: the host's conveyor.sh, which prints the import's file and says whether it is there
printf '%s\n' 'cat "$3"; echo; echo "file: $3"' > "$W/m/conveyor/conveyor.sh"
"$PY" -I - "$HERE/.." "$W" <<'EOF'
import os, subprocess, sys
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
w = sys.argv[2]
passed = 0


def check(case, ok, why=''):
    global passed
    if not ok:
        print('FAIL [%s]: %s' % (case, why), file=sys.stderr)
        sys.exit(1)
    passed += 1


ok = lambda args, action='preset': ds.control_ok({'action': action, 'args': args, 'repo': 'project'})
for args in (['list'], ['undo'], ['export'], ['export', 'solo'], ['show', 'night-shift'], ['diff', 'solo'], ['delete', 'night-shift-2'],
             ['apply', 'solo'], ['apply', 'solo', '--skip', 'cap', '--skip', 'teststep'], ['apply', 'solo', '--version', '3', '--skip', 'cap'],
             ['putback'], ['putback', 'cap', 'teststep'], ['import', '{"conveyorPreset": 1}'],
             ['save', 'Night shift'], ['save', 'Night shift', '--id', 'night-shift', '--what', 'At night.', '--from', 'overnight', '--set', '{"cap": 4}'],
             # undo --at: the Board's Undo of one apply, refused by the host when another apply came since
             ['save', 'Copy', '--from', ''], ['undo', '--at', '2026-11-28T19:19:01Z'],
             # save --version: the editor's version opened, so the host refuses a stale draft (bug: refused here, so no save went)
             ['save', 'Night shift', '--set', '{"cap": 4}', '--id', 'night-shift', '--version', '3']):
    check('takes %s' % args, ok(args), args)
for args in ([], ['list', 'x'], ['show'], ['show', 'Solo'], ['show', '-rf'], ['apply', 'solo', '--skip'], ['apply', 'solo', '--keep', 'cap'],
             ['apply', 'solo', '--skip', 'cap;id'], ['apply', 'solo', '--version', '0'], ['apply', 'solo', '--version'],
             ['apply', 'solo', '--skip', 'cap', '--version', '2'], ['putback', '--all'],['import', 'not json'], ['import', '[1]'], ['save'], ['save', ''], ['save', 'a\nb'],
             ['save', 'x', '--set', '[]'], ['save', 'x', '--id', 'A'], ['save', 'x', '--what'], ['save', 'x', '--id', 'a', '--id', 'b'], ['rename', 'solo'],
             ['undo', '--at', '2026-11-28 19:19:01'], ['undo', '--at'], ['undo', '--at', '2026-11-28T19:19:01Z;id'],
             ['save', 'x', '--version', '3'], ['save', 'x', '--id', 'a', '--version', '0'], ['save', 'x', '--id', 'a', '--version', '3;id'],
             ['save', 'x', '--id', 'a', '--version', '']):
    check('refuses %s' % args, not ok(args), args)
check('takes teststep=solo', ok(['teststep=solo'], 'rules'))
# The rule Follow-up depth: bug it catches, the Rules row's followupdepth=<1-5> refused as no rule, or a value the
# engine refuses (0, 6, 10, a leading zero, text, a fraction, shell text, a line end) passed to the host.
for args in (['followupdepth=1'], ['followupdepth=5'], ['followupdepth=3', 'P0=on']):
    check('takes rules %s' % args, ok(args, 'rules'), args)
for args in (['followupdepth=0'], ['followupdepth=6'], ['followupdepth=10'], ['followupdepth=03'], ['followupdepth=x'], ['followupdepth='],
             ['followupdepth=2.5'], ['followupdepth=3;id'], ['followupdepth=3\n']):
    check('refuses rules %s' % args, not ok(args, 'rules'), args)
# The rule Mutation checks: bug it catches, the Rules row's mutwhen=test|build|both and mutmin=<1-100> refused by the
# server before the host saw them (only mutwhen=off got through, read as an area rule), or a value conveyor.sh refuses.
for args in (['mutwhen=off'], ['mutwhen=test'], ['mutwhen=build'], ['mutwhen=both'], ['mutmin=1'], ['mutmin=50'], ['mutmin=90'],
             ['mutmin=100'], ['mutwhen=test', 'mutmin=70']):
    check('takes rules %s' % args, ok(args, 'rules'), args)
for args in (['mutwhen=always'], ['mutwhen=on'], ['mutwhen='], ['mutmin=0'], ['mutmin=101'], ['mutmin=070'], ['mutmin='],
             ['mutmin=7.5'], ['mutmin=on'], ['mutmin=70;id'], ['mutwhen=test\n']):
    check('refuses rules %s' % args, not ok(args, 'rules'), args)
# Most and Least reviews per card: bug it catches, the Reviews rows' Custom Set (reviewsmax=12) and a Least button
# (reviewsmin=8) refused by the server (HTTP 400) before conveyor.sh saw them, or a value conveyor.sh refuses passed on.
for args in (['reviewsmax=1'], ['reviewsmax=12'], ['reviewsmax=50'], ['reviewsmin=8'], ['reviewsmax=4', 'reviewsmin=2'], ['minorstop=off']):
    check('takes rules %s' % args, ok(args, 'rules'), args)
for args in (['reviewsmax=0'], ['reviewsmax=51'], ['reviewsmin=012'], ['reviewsmax='], ['reviewsmax=2.5'], ['reviewsmin=on'],
             ['reviewsmax=3;id'], ['reviewsmin=3\n']):
    check('refuses rules %s' % args, not ok(args, 'rules'), args)
cmd = ds.control_script('preset', ['apply', 'solo', '--skip', 'cap'], '/m', '2026-11-28', '/r', 'u')
check('runs preset apply', cmd.endswith(" preset apply solo --skip cap") and 'CONVEYOR_MAIN=/r ' in cmd, cmd)
text = '{"conveyorPreset": 1, "name": "It\'s $(id) `x`", "set": {}}'
cmd = ds.control_script('preset', ['import', text], w + '/m', '2026-11-28', '/r', 'u')
run = subprocess.run(['bash', '-c', cmd], capture_output=True, text=True, env=dict(os.environ, TMPDIR=w + '/tmp'))
out = run.stdout.split('\n')
check('import gives the text whole', run.returncode == 0 and out[0] == text, (cmd, run.stdout, run.stderr))
check('import removes its file', out[1].startswith('file: ' + w + '/tmp/') and os.listdir(w + '/tmp') == [], (out, os.listdir(w + '/tmp')))
print('dashboard-server-preset: %d passed' % passed)
EOF
