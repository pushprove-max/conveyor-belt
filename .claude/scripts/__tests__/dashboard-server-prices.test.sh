#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Rules tab's Model prices save through POST /control (action prices), which runs `conveyor.sh prices` on the
# record's main: here the host is this machine and its main a fixture checkout with a pack of its own, so the case
# reads the override back from the pack the engine wrote. A bad value (negative, a word) is refused with the engine's
# message and leaves the pack as it was; a shape the engine does not take is refused by the server and runs nothing.
# Bug each case catches: an override, added model, display name or alias that never reaches the pack, or a bad price
# saved, or refused with no reason.
# The server runs in this process, over plain HTTP, from this device (no login: dashboard-server-local.test.sh).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/out" "$T/auth" "$T/main/.conveyor" "$T/main/conveyor/state" && echo page > "$T/out/index.html"
# The record's main: its pack (the engine's test pack) and a conveyor.sh that runs this checkout's engine on it.
git -C "$T/main" init -q -b main || exit 1
cp "$HERE/../../../conveyor/lib/test-pack.json" "$T/main/.conveyor/project.json"
printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$(cd "$HERE/../../../conveyor" && pwd -P)/conveyor.sh" > "$T/main/conveyor/conveyor.sh"
# Another tab's save at an Undo's weak point: once the file $PRICES_HOOK is there, the first flock packset asks for
# (the pack's lock) first saves claude-opus-5-5:fast at 7/30/0.3 through the engine's own priceset, then locks. An
# exported function, as the engine's bash runs it ahead of the flock on PATH (Homebrew's first on macOS).
flock() {
  if [ "${FUNCNAME[1]:-}" = packset ] && rm "$PRICES_HOOK" 2> /dev/null; then priceset set claude-opus-5-5:fast 7 30 0.3 || return 1; fi
  command flock "$@"
}
export -f flock
export PRICES_HOOK=$T/hook
CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl XDG_CONFIG_HOME=$T/config \
  HOME=$T CONVEYOR_MAIN=$T "$PY" -I - "$HERE/.." "$T/out" "$T/main" <<'EOF'
import functools, http.client, json, os, sys, threading
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

MAIN = sys.argv[3]
PACK = MAIN + '/.conveyor/project.json'
srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=sys.argv[2]))
PORT = srv.server_address[1]
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
# The host is this machine: the ssh command's script runs here, by bash, as the host would run it.
ds.conveyor_host = lambda: ('buildhost', 'user@buildhost', MAIN, {'project': MAIN})
RAN = []
real = ds.run_script
ds.run_script = lambda args, timeout, env=None: RAN.append(args) or real(['bash', '-c', args[-1]], timeout, env)


def fail(case, why):
    sys.exit('FAIL: %s: %s' % (case, why))


def control(*args):
    c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=60)
    c.request('POST', '/control', body=json.dumps({'action': 'prices', 'args': list(args), 'repo': 'project'}),
              headers={'Host': 'localhost:%d' % PORT, 'Origin': 'https://localhost:%d' % PORT, 'Content-Type': 'application/json'})
    r = c.getresponse()
    out = (r.status, r.read().decode())
    c.close()
    return out


def prices():
    with open(PACK) as f:
        return json.load(f).get('prices')


r = control('set', 'claude-new-9', '3', '15', '0.3')
if r[0] != 200 or prices() != {'claude-new-9': {'input': 3, 'output': 15, 'cacheRead': 0.3}}:
    fail('override_saved_in_the_pack', '%s, the pack holds %s' % (r, prices()))
with open(PACK) as f:
    before = f.read()
for bad, said in ((('-1', '15', '0.3'), 'the input price is dollars per million tokens'), (('3', 'fifteen', '0.3'), 'the output price is dollars per million tokens')):
    r = control('set', 'claude-new-9', *bad)
    if r[0] != 409 or said not in r[1] or 'nothing changed' not in r[1]:
        fail('bad_price_refused_with_why', '%s answered %s' % (bad, r))
with open(PACK) as f:
    if f.read() != before:
        fail('bad_price_refused_with_why', 'a refused price changed the pack: %s' % prices())
n = len(RAN)
for bad in (('set', 'claude-new-9', '3', '15'), ('set', '-x', '1', '2', '3'), ('clear', 'claude-new-9', 'x'),
            ('add', 'm', 'gemini', 'M', '1', '2', '3'), ('add', 'm', 'other', 'a\nb', '1', '2', '3'), ('name', 'm', 'x' * 61),
            ('alias', 'm', 'rename', 'x'), ('alias', 'm', 'add', '-x'), ('remove', 'm', 'x')):
    r = control(*bad)
    if r[0] != 400 or len(RAN) != n:
        fail('shape_refused_by_the_server', '%s answered %s, ran %s' % (bad, r, RAN[n:]))
r = control('clear', 'claude-new-9')
if r[0] != 200 or prices() is not None:
    fail('override_cleared', '%s, the pack holds %s' % (r, prices()))
# The Model prices panel's other changes reach the pack: Add model, a display name, an alias (This is…), Remove. An
# agy model is added under antigravity (bug caught: the server refused that provider, so the Board could not price one).
for args in (('add', 'my-model', 'other', 'My model', '1', '2', '0.1', '1.5'), ('name', 'claude-opus-5-5', 'Opus (proxy)'),
             ('alias', 'claude-opus-5-5', 'add', 'proxy/opus'), ('remove', 'my-model'),
             ('add', 'gemini-9-x', 'antigravity', 'Gemini 9 X', '1', '2', '0.1'), ('remove', 'gemini-9-x')):
    r = control(*args)
    if r[0] != 200:
        fail('model_changes_saved_in_the_pack', '%s answered %s' % (args, r))
if prices() != {'claude-opus-5-5': {'name': 'Opus (proxy)', 'aliases': ['proxy/opus']}}:
    fail('model_changes_saved_in_the_pack', 'the pack holds %s' % prices())
# Bug (F2): an Undo sent the `prices set` it captured with no check, so a price saved in another tab after the change
# it puts back was overwritten. Tab 1 removes its fast price (clear: Undo `set ... from null`); tab 2's save lands at
# the Undo's weak point, after the Undo was sent and just before it holds the pack's lock (the flock hook above), so an
# Undo that compared the entry before the lock would write over it. The Undo is refused with why; tab 2's price stays.
FAST = 'claude-opus-5-5:fast'
for args in (('set', FAST, '9', '40', '0.4'), ('clear', FAST)):
    r = control(*args)
    if r[0] != 200:
        fail('undo_refused_over_a_newer_save', '%s answered %s' % (args, r))
open(os.environ['PRICES_HOOK'], 'w').close()
r = control('set', FAST, '9', '40', '0.4', 'from', 'null')
if os.path.exists(os.environ['PRICES_HOOK']):
    fail('undo_refused_over_a_newer_save', 'the Undo never asked for the pack lock, so tab 2 never saved: %s' % (r,))
if r[0] != 409 or 'changed after the change this Undo puts back' not in r[1] or prices().get(FAST) != {'input': 7, 'output': 30, 'cacheRead': 0.3}:
    fail('undo_refused_over_a_newer_save', 'the Undo answered %s, the pack holds %s' % (r, prices()))
# With no save between, the same Undo is made; an entry's from is compared by content (its keys in any order).
r1, r2 = control('clear', FAST), control('set', FAST, '9', '40', '0.4', 'from', 'null')
r3 = control('name', FAST, 'Fast', 'from', json.dumps({'cacheRead': 0.4, 'output': 40, 'input': 9}))
if [r1[0], r2[0], r3[0]] != [200, 200, 200] or prices().get(FAST) != {'input': 9, 'output': 40, 'cacheRead': 0.4, 'name': 'Fast'}:
    fail('undo_saved_while_the_entry_holds', 'answered %s, the pack holds %s' % ([r1, r2, r3], prices()))
# A from the server does not know (not null or one JSON object, or with no entry after it) runs nothing.
n = len(RAN)
for bad in (('clear', FAST, 'from', '[1]'), ('clear', FAST, 'from', 'nope'), ('clear', FAST, 'from', '1'), ('clear', FAST, 'from')):
    r = control(*bad)
    if r[0] != 400 or len(RAN) != n:
        fail('undo_from_shape_refused_by_the_server', '%s answered %s, ran %s' % (bad, r, RAN[n:]))
srv.shutdown()
print('PASS: dashboard-server-prices (8 checks)')
EOF
