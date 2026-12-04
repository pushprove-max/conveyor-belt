#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Rules row "Collaborators' issues start in" sends POST /control action start with collaborator queue|held: the
# server takes those two shapes and runs them as `conveyor.sh control start collaborator <queue|held>`.
# Bug each case catches: the row's click refused as a bad value (the server took only start queue|held), or a third
# word, another word after collaborator, or a shape that reaches the host's shell unchecked taken.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
"$PY" -I - "$HERE/.." <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

passed = 0


def check(case, ok, why=''):
    global passed
    if not ok:
        print('FAIL [%s]: %s' % (case, why), file=sys.stderr)
        sys.exit(1)
    passed += 1


ok = lambda args: ds.control_ok({'action': 'start', 'args': args, 'repo': 'project'})
for args in (['queue'], ['held'], ['collaborator', 'queue'], ['collaborator', 'held']):
    check('takes_start_%s' % '_'.join(args), ok(args), args)
for args in (['collaborator'], ['collaborator', 'maybe'], ['outside', 'queue'], ['collaborator', 'queue', 'held'], ['collaborator', 'held;id']):
    check('refuses_start_%s' % '_'.join(args), not ok(args), args)
cmd = ds.control_script('start', ['collaborator', 'queue'], '/m', '2026-11-28', '/r', 'u')
check('runs_control_start_collaborator', ' control start collaborator queue && ' in cmd and cmd.endswith('/conveyor.sh control'), cmd)
print('dashboard-server-startcollab: %d passed' % passed)
EOF
