#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Rules tab's lanes send POST /control action lanes: the lanes as one JSON array (at most 100 lanes, each a list of
# kinds with none twice), the lanes an edit changes (`edit`, null for a lane kept), each with from <the lanes held> or not, or lend on|off, each run as `conveyor.sh control lanes ...` on the host, which checks again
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
             ['[[1]]'], ['[[]]; id'], ['not json'], ['[[]]', '[[]]'], ['[null]']):
    check('refuses %s' % ' '.join(map(str, args)), not ok(args), args)
# Bug: a Lanes edit sent only the lanes drawn and the host replaced the saved list, so Card 3's kinds past the cap (or
# saved after the snapshot) were lost. The edit now sends only the lanes it changes, null for each other (t_lanesedit).
for args in (['edit', '[["issue"],null]'], ['edit', '[null,[]]'], ['edit', '[' + ','.join(['null'] * 100) + ']']):
    check('takes %s' % ' '.join(args), ok(args), args)
for args in (['edit'], ['edit', '[]'], ['edit', 'null'], ['edit', '[["nope"]]'], ['edit', '[["test","test"]]'], ['edit', '[1]'], ['edit', '{"a":1}'],
             ['edit', '[' + ','.join(['null'] * 101) + ']'], ['edit', '[[]]', '[[]]'], ['edit', '[[]]; id']):
    check('refuses %s' % ' '.join(args), not ok(args), args)
# Bug: an edit that sent two whole lists went over the body limit at 100 lanes of every kind (HTTP 413). The most an
# edit sends, every lane changed and each of every kind, is the whole list, and the server takes it.
lanes = [list(ds.LANE_KINDS)] * 100
body = ds.json.dumps({'action': 'lanes', 'args': ['edit', ds.json.dumps(lanes, separators=(',', ':'))], 'repo': 'project'}, separators=(',', ':'))
check('the largest edit fits the control body limit (%d bytes)' % len(body), len(body.encode()) <= ds.MAX_CONTROL_BODY and ok(ds.json.loads(body)['args']), len(body))
cmd = ds.control_script('lanes', ['edit', '[["issue"],null]'], '/m', '2026-11-20', '/r', 'u')
# The action c runs, then `control`: the action prints one line, and the page reads the record from the last.
ran = lambda cmd, c: (c + ' && ') in cmd and cmd.endswith('/conveyor.sh control')
check('runs control lanes edit, quoted', ran(cmd, """ control lanes edit '[["issue"],null]'"""), cmd)
# Bug: the Undo of an edit, `lanes edit <list> from <the lanes held>`, was refused here, so it could not reach the host's
# check under the lock (t_laneseditfrom).
for args in (['edit', '[[],null]', 'from', '[["issue"],[],["test"]]'], ['edit', '[null]', 'from', '[]']):
    check('takes %s' % ' '.join(args), ok(args), args)
for args in (['edit', '[[]]', 'from'], ['edit', '[[]]', 'to', '[[]]'], ['edit', '[[]]', 'from', '[null]'], ['edit', '[[]]', 'from', '[["nope"]]'],
             ['edit', '[]', 'from', '[[]]'], ['edit', '[[]]', 'from', '[[]]; id'], ['edit', '[[]]', 'from', '[[]]', '[[]]']):
    check('refuses %s' % ' '.join(args), not ok(args), args)
cmd = ds.control_script('lanes', ['edit', '[[],null]', 'from', '[["test"]]'], '/m', '2026-11-20', '/r', 'u')
check('runs control lanes edit from, quoted', ran(cmd, """ control lanes edit '[[],null]' from '[["test"]]'"""), cmd)
cmd = ds.control_script('lanes', ['[[],["test","red"]]'], '/m', '2026-11-20', '/r', 'u')
check('runs control lanes, quoted', ran(cmd, """ control lanes '[[],["test","red"]]'"""), cmd)
# Bug: the Rules tab's Undo of a Lanes change overwrote lanes saved since; it now sends `<lanes> from <the lanes its
# change left>` (t_lanesfrom), so the server takes that shape, both lists checked, and no other third word.
for args in (['[[],[],["test"]]', 'from', '[["issue"],[],["test"]]'], ['[]', 'from', '[]']):
    check('takes %s' % ' '.join(args), ok(args), args)
for args in (['[[]]', 'from'], ['[[]]', 'to', '[[]]'], ['[[]]', 'from', '[["nope"]]'], ['[["nope"]]', 'from', '[[]]'], ['[[]]', 'from', '[[]]', '[[]]'],
             ['[[]]', 'from', '[[]]; id']):
    check('refuses %s' % ' '.join(args), not ok(args), args)
cmd = ds.control_script('lanes', ['[[]]', 'from', '[["test"]]'], '/m', '2026-11-20', '/r', 'u')
check('runs control lanes from, quoted', ran(cmd, """ control lanes '[[]]' from '[["test"]]'"""), cmd)
# Bug: the setup's Next sends `cap off keep`, so the host refuses a cap that cuts a lane given kinds after the Board's
# snapshot (t_capkeep); a server that refused keep left Next unable to save the default of Cards at once.
cap = lambda args: ds.control_ok({'action': 'cap', 'args': args, 'repo': 'project'})
for args in (['off'], ['8'], ['off', 'keep'], ['100', 'keep']):
    check('cap takes %s' % ' '.join(args), cap(args), args)
for args in ([], ['keep'], ['keep', 'off'], ['off', 'kept'], ['off', 'keep', 'keep'], ['0', 'keep'], ['off', 'keep; id']):
    check('cap refuses %s' % ' '.join(args), not cap(args), args)
cmd = ds.control_script('cap', ['off', 'keep'], '/m', '2026-11-20', '/r', 'u')
check('runs control cap off keep', ran(cmd, ' control cap off keep'), cmd)
print('dashboard-server-lanes: %d passed' % passed)
EOF
