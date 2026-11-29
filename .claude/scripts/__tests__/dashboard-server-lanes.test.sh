#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Rules tab's lanes send POST /control action lanes: the lanes as one JSON array (at most 100 lanes, each a list of
# kinds with none twice), or lend on|off, each run as `conveyor.sh control lanes ...` on the host, which checks again
# (t_lanesctl, conveyor/tests/cardlanes.test.sh). Also POST /control action cap, with keep: `control cap <n|off> [keep]`
# (t_capkeep).
# Bug each case catches: a list the Board sends that the server refuses, or a shape that reaches the host's shell
# unchecked or unquoted.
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


ok = lambda args: ds.control_ok({'action': 'lanes', 'args': args, 'repo': 'project'})
# 9 and 100 lanes: a lane for each card at once up to the cap's most (8 were the most before, and card 9 had no lane).
for args in (['[]'], ['[[],["test","red"]]'], ['[["issue"],["followup"],["test","red"],["release","hand","heal"]]'], ['lend', 'on'], ['lend', 'off'],
             ['[[],[],[],[],[],[],[],[],["test"]]'], ['[' + ','.join(['[]'] * 100) + ']']):
    check('takes %s' % ' '.join(args), ok(args), args)
for args in ([], ['lend'], ['lend', 'yes'], ['[["test","test"]]'], ['[["nope"]]'], ['[' + ','.join(['[]'] * 101) + ']'], ['{"a":1}'],
             ['[[1]]'], ['[[]]; id'], ['[[]]', '[[]]'], ['not json']):
    check('refuses %s' % ' '.join(map(str, args)), not ok(args), args)
cmd = ds.control_script('lanes', ['[[],["test","red"]]'], '/m', '2026-11-20', '/r', 'u')
check('runs control lanes, quoted', cmd.endswith(""" control lanes '[[],["test","red"]]'"""), cmd)
# Bug: the Rules tab's Undo of a Lanes change overwrote lanes saved since; it now sends `<lanes> from <the lanes its
# change left>` (t_lanesfrom), so the server takes that shape, both lists checked, and no other third word.
for args in (['[[],[],["test"]]', 'from', '[["issue"],[],["test"]]'], ['[]', 'from', '[]']):
    check('takes %s' % ' '.join(args), ok(args), args)
for args in (['[[]]', 'from'], ['[[]]', 'to', '[[]]'], ['[[]]', 'from', '[["nope"]]'], ['[["nope"]]', 'from', '[[]]'], ['[[]]', 'from', '[[]]', '[[]]'],
             ['[[]]', 'from', '[[]]; id']):
    check('refuses %s' % ' '.join(args), not ok(args), args)
cmd = ds.control_script('lanes', ['[[]]', 'from', '[["test"]]'], '/m', '2026-11-20', '/r', 'u')
check('runs control lanes from, quoted', cmd.endswith(""" control lanes '[[]]' from '[["test"]]'"""), cmd)
# Bug: the setup's Next sends `cap off keep`, so the host refuses a cap that cuts a lane given kinds after the Board's
# snapshot (t_capkeep); a server that refused keep left Next unable to save the default of Cards at once.
cap = lambda args: ds.control_ok({'action': 'cap', 'args': args, 'repo': 'project'})
for args in (['off'], ['8'], ['off', 'keep'], ['100', 'keep']):
    check('cap takes %s' % ' '.join(args), cap(args), args)
for args in ([], ['keep'], ['keep', 'off'], ['off', 'kept'], ['off', 'keep', 'keep'], ['0', 'keep'], ['off', 'keep; id']):
    check('cap refuses %s' % ' '.join(args), not cap(args), args)
cmd = ds.control_script('cap', ['off', 'keep'], '/m', '2026-11-20', '/r', 'u')
check('runs control cap off keep', cmd.endswith(' control cap off keep'), cmd)
print('dashboard-server-lanes: %d passed' % passed)
EOF
