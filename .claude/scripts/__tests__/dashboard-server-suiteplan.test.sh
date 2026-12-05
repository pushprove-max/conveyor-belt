#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Tests page's suite plan sends POST /control actions suite-plan (start with --target, or stop), suite-plan-apply
# (the settings checked) and suite-plan-file (the cards chosen, each edited one's title and text): an admin's alone,
# each run on the host as `conveyor.sh testaction suite-plan`, `testaction suite-plan stop`, `suite-plan apply` and `suite-plan
# file`. Bugs each case catches: a member or a caller with no login who starts a Tests seat session, changes the pack
# or files issues; a shape that reaches the host's shell unchecked; an action that runs another command, or loses an
# edited text on the way; a filing whose edited texts pass MAX_CONTROL_BODY refused as too large.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
D=$(mktemp -d) || exit 1; trap 'rm -rf "$D"' EXIT
# A stub main checkout: its conveyor.sh logs the folder it ran in and its arguments, one JSON line a call, and says done.
# The project's record checkout ($D/r) is another folder than the engine's ($D/m), so a filing run in the engine's
# checkout, not the record's, fails the filing check below.
mkdir -p "$D/m/conveyor" "$D/r"
cat > "$D/m/conveyor/conveyor.sh" <<'EOF'
printf '%s\0' "$PWD" "$@" | jq -sRc 'split("\u0000")[:-1]' >> "$STUBD/calls"; echo done
EOF
# One machine's host file (dashboard-server-onemachine.test.sh) whose project's records are in $D/r, not the stub
# engine checkout ($D/m).
mkdir -p "$D/config/conveyor" "$D/auth" "$D/out" && echo page > "$D/out/index.html" \
  && jq -n --arg m "$D/r" '{records: [{repo: "proj", main: $m}]}' > "$D/config/conveyor/host.json" || exit 1
LIMIT30=$(loadlimit 30) STUBD=$D CONVEYOR_DASHBOARD_AUTH=$D/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$D/rulings.jsonl CONVEYOR_MAIN=$D/m \
  XDG_CONFIG_HOME=$D/config HOME=$D "$PY" -I - "$HERE/.." "$D" <<'EOF'
import functools, http.client, json, os, sys, threading
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
d = sys.argv[2]
ID = '0123456789ab'
BODY = 'Make it once.\n\n## Done when\n- once'

passed = 0


def check(case, ok, why=''):
    global passed
    if not ok:
        print('FAIL [%s]: %s' % (case, why), file=sys.stderr)
        sys.exit(1)
    passed += 1


for a, args in (('suite-plan', []), ('suite-plan', ['--target', '10']), ('suite-plan', ['stop', ID]),
                ('suite-plan-apply', [ID, 'test.cache']), ('suite-plan-apply', [ID, 'testTmpfs', 'suiteAtOnce']),
                ('suite-plan-file', [ID]), ('suite-plan-file', [ID, '--cards', '1,3']), ('suite-plan-file', [ID, '--edit', '2', 'A title', BODY, '--cards', '2'])):
    check('takes %s %s' % (a, args), ds.control_ok({'action': a, 'args': args, 'repo': 'proj'}), args)
for a, args in (('suite-plan', ['--target']), ('suite-plan', ['--target', '0']), ('suite-plan', ['--target', '5;id']), ('suite-plan', ['stop', 'x']),
                ('suite-plan', ['stop']), ('suite-plan-apply', [ID]), ('suite-plan-apply', [ID, 'test.cache', 'test.cache']),
                ('suite-plan-apply', [ID, 'test.cache;id']), ('suite-plan-apply', ['nope', 'test.cache']), ('suite-plan-file', []),
                ('suite-plan-file', [ID, '--cards', '0']), ('suite-plan-file', [ID, '--cards', '1', '--cards', '2']),
                ('suite-plan-file', [ID, '--edit', '2', 'A title']), ('suite-plan-file', [ID, '--edit', '2', 'Two\nlines', BODY]),
                ('suite-plan-file', [ID, '--edit', '2', 'A title', '  ']), ('suite-plan-file', [ID, '--edit', '2', 'T', BODY, '--edit', '2', 'T', BODY]),
                ('suite-plan-file', [ID, '--edit', '2', 'T', 'a\x1bb']), ('suite-plan-file', [ID, '--other']), ('suite-planx', [])):
    check('refuses %s %s' % (a, args), not ds.control_ok({'action': a, 'args': args, 'repo': 'proj'}), args)

# Sent through the handler, as POST /control from the page's own address.
read_host = ds.conveyor_host
ds.conveyor_host = lambda: (lambda h: h[:2] + (d + '/m',) + h[3:])(read_host())
srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=d + '/out'))
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()


def post(action, args):
    c = http.client.HTTPConnection('127.0.0.1', srv.server_address[1], timeout=int(os.environ['LIMIT30']))
    c.request('POST', '/control', body=json.dumps({'action': action, 'args': args, 'repo': 'proj'}),
              headers={'Host': 'localhost:%d' % srv.server_address[1], 'Origin': 'https://localhost:%d' % srv.server_address[1], 'Content-Type': 'application/json'})
    r = c.getresponse()
    return r.status, r.read().decode()


def calls():
    try:
        with open(os.path.join(d, 'calls')) as f:
            return [json.loads(x) for x in f]
    except OSError:
        return []
    finally:
        try:
            os.unlink(os.path.join(d, 'calls'))
        except OSError:
            pass


BIG = 'x' * (ds.MAX_CONTROL_BODY + 100) + '\n\n## Done when\n- once'  # an edited text past MAX_CONTROL_BODY, under SUITE_FILE_BODY
SENT = (('suite-plan', ['--target', '10'], ['testaction', 'suite-plan', '--target', '10']),
        # A plan's stop runs testaction suite-plan stop, which stops a plan alone: testaction stop, a member's, refuses one.
        ('suite-plan', ['stop', ID], ['testaction', 'suite-plan', 'stop', ID]),
        ('suite-plan-apply', [ID, 'test.cache', 'suiteAtOnce'], ['suite-plan', 'apply', ID, 'test.cache', 'suiteAtOnce']),
        ('suite-plan-file', [ID, '--cards', '1,2', '--edit', '2', 'A title', BIG], ['suite-plan', 'file', ID, '--cards', '1,2', '--edit', '2', 'A title', BIG]))
real_role, real_authed = ds.role_of, ds.Handler.authed
try:
    # A caller with no login is refused before the host is asked.
    ds.Handler.authed = lambda self, store=None: None
    for a, args, _ in SENT:
        said = post(a, args)
        check('logged-out %s %s' % (a, args[:1]), said[0] == 401 and calls() == [], (said, calls()))
    ds.Handler.authed = real_authed
    # A member (this device's caller, with the member's role) is refused before the host is asked.
    ds.role_of = lambda store, name: 'member'
    for a, args, _ in SENT:
        said = post(a, args)
        check('member %s %s' % (a, args[:1]), said[0] == 403 and 'only an admin' in said[1] and calls() == [], (said, calls()))
    # An admin's runs its conveyor.sh command, filing in the record's checkout.
    ds.role_of = lambda store, name: 'admin'
    for a, args, want in SENT:
        said = post(a, args)
        got = calls()
        check('admin %s %s' % (a, args[:1]), said == (200, 'done') and [c[1:] for c in got] == [want], (a, args[:3], said, [c[:6] for c in got]))
        if a == 'suite-plan-file':
            check('filing runs in the record checkout, not the engine\'s', got[0][0] == d + '/r', got[0][0])
finally:
    ds.role_of, ds.Handler.authed = real_role, real_authed
print('dashboard-server-suiteplan: %d passed' % passed)
EOF
