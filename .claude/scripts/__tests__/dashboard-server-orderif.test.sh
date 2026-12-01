#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Board's Undo of a change to the pins sends a whole order through POST /control action order, after
# --was <the pins it was worked out from, a JSON list>: the host refuses it when the pins changed since
# (t_cardorderif, conveyor/tests/cardorder.test.sh), so it drops no pin another tab set. The other shapes of --was are
# in dashboard-handlers-control.test.py (ACTIONS and BAD, the refused bodies).
# Bug each case catches: the server let through a shape the host does not take, so the Board's Undo ran as other words
# or failed on the host: the old --if form (alone, or after --was, as the Board sent it), --was twice, --was on unpin.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
"$PY" -I - "$HERE/.." <<'EOF'
import json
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


A, B = 'c20261101T000001-alpha-0', 'c20261101T000002-alpha-0'
ok = lambda action, args: ds.control_ok({'action': action, 'args': args, 'repo': 'project'})
was = json.dumps(['22', B], separators=(',', ':'))
for args in (['--if', '22,' + B, '22', A, B], ['--if', '-', '9'], ['--was', was, '--if', '22,' + B, '22', A, B],
             ['--was', was, '--was', was, '22']):
    check('order_refuses_%s' % ' '.join(args[:4]), not ok('order', args), args)
check('unpin_refuses_was', not ok('unpin', ['--was', was, '22']), ['--was', was, '22'])
print('dashboard-server-orderif: %d passed' % passed)
EOF
