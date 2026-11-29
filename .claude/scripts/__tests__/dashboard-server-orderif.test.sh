#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Board's Undo of a change to the pins sends a whole order through POST /control action order, after
# --if <the pins it was worked out from, joined by commas; - for none>: the host refuses it when the pins changed since
# (t_cardorderif, conveyor/tests/cardorder.test.sh), so it drops no pin another tab set.
# Bug each case catches: the server refused the --if form, so no Undo that puts a pin back could be sent; or it let a
# shape through that the host would read as other words (an --if with no issue, an --if on unpin, odd pins).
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


A, B = 'c20261101T000001-alpha-0', 'c20261101T000002-alpha-0'
ok = lambda action, args: ds.control_ok({'action': action, 'args': args, 'repo': 'project'})
for args in (['--if', '22,' + B, '22', A, B], ['--if', '-', '9'], ['--if', '22', '22'], ['22', A, B], []):
    check('order_takes_%s' % ' '.join(args), ok('order', args), args)
for args in (['--if'], ['--if', '22,' + B], ['--if', '', '22'], ['--if', '22,', '22'], ['--if', ',22', '22'],
             ['--if', '22;id', '22'], ['--if', '22 23', '22'], ['--if', '-,22', '22'], ['--if', '22', '--if', '22', '22'],
             ['22', '--if', '22'], ['--if', '22'] + [str(n) for n in range(1, 502)]):
    check('order_refuses_%s' % ' '.join(args[:6]), not ok('order', args), args)
check('unpin_refuses_if', not ok('unpin', ['--if', '22', '22']), 'unpin --if 22 22')
cmd = ds.control_script('order', ['--if', '22,' + B, '22', A, B], '/m', '2026-11-20', '/r', 'u')
check('runs_order_if', cmd.endswith(' control order --if 22,%s 22 %s %s' % (B, A, B)), cmd)
print('dashboard-server-orderif: %d passed' % passed)
EOF
