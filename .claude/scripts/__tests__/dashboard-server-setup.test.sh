#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# POST /control with setup: true, the Rules tab's Setup box's actions (issue 1968). Bug caught: reviewing two new rules
# saved Land as main over the owner's pr, a rule already confirmed in the record's onboarded.rules; the server took any
# setup action. Now a setup action for a confirmed rule is refused with "<rule> is already set; the setup does not
# change it" and the record stays as it was; an action without setup is taken as before.
# The server runs in this process, over plain HTTP, from this device (no login: dashboard-server-local.test.sh), on one
# machine: each action runs the real engine on a project of its own here, as the stored record is what must not change.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/out" "$T/auth" "$T/config/conveyor" "$T/proj" "$T/new" && echo page > "$T/out/index.html"
git -C "$T/proj" init -q && git -C "$T/new" init -q || exit 1
jq -n --arg m "$T/proj" --arg n "$T/new" '{records: [{repo: "proj", main: $m}, {repo: "new", main: $n}]}' > "$T/config/conveyor/host.json" || exit 1
export HOME=$T XDG_CONFIG_HOME=$T/config
CONV=$HERE/../../../conveyor/conveyor.sh
# proj: Land as pr and Merge PR button, both confirmed with Start, Lanes and the standing kind asked-fix; new: never set
# up (onboarded null). (No pack here, but for the one standing case that saves to it: a rules action reads the pack's
# area prefix, so the setup's rules actions are checked by setup_rules below.)
for a in 'land-as pr' 'pr-merge button' 'onboarded start land-as pr-merge lanes standing-asked-fix'; do
  # shellcheck disable=SC2086 # each is an action and its words
  CONVEYOR_MAIN=$T/proj bash "$CONV" control $a > /dev/null || { echo "FAIL: setup: control $a on proj" >&2; exit 1; }
done
CONVEYOR_DASHBOARD_AUTH=$T/auth/dashboard-auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl \
  CONVEYOR_MAIN="$T/proj" "$PY" -I - "$HERE/.." "$T/out" "$T" <<'EOF'
import fcntl, functools, http.client, json, os, shutil, subprocess, sys, threading, time
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

T = sys.argv[3]
srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=sys.argv[2]))
PORT = srv.server_address[1]
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
passed = 0


def post(body):
    c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=60)
    c.request('POST', '/control', body=json.dumps(body),
              headers={'Host': 'localhost:%d' % PORT, 'Origin': 'https://localhost:%d' % PORT, 'Content-Type': 'application/json'})
    r = c.getresponse()
    out = (r.status, r.read().decode())
    c.close()
    return out


def record(repo):
    with open('%s/%s/conveyor/state/control.json' % (T, repo), 'rb') as f:
        return f.read()


def check(case, ok, body, *got):
    global passed
    if not ok:
        sys.exit('FAIL: %s: POST /control %s gave %s' % (case, json.dumps(body), got))
    passed += 1


# D3: Land as is confirmed: the setup's land-as is refused, by name, and the stored record is byte for byte the same.
# Merge PR is the last of the three rules confirmed: each one of onboarded.rules is read, not only the first.
for case, body, why in (('confirmed_land_as_refused', {'action': 'land-as', 'args': ['main'], 'repo': 'proj', 'setup': True}, 'land-as'),
                        ('confirmed_pr_merge_refused', {'action': 'pr-merge', 'args': ['release'], 'repo': 'proj', 'setup': True}, 'pr-merge')):
    was = record('proj')
    r = post(body)
    check(case, r[0] == 409 and r[1].strip() == '%s is already set; the setup does not change it' % why and record('proj') == was, body, r, record('proj'))
# Bug caught: a setup cap without keep cut the confirmed Lanes, as the cap was checked alone; one with keep, which
# never cuts a lane with kinds, changes the unconfirmed cap. And a setup action of the pack (standing, run by
# conveyor.sh under the records' lock, not by control) is refused too when its rule is confirmed.
for case, body, why in (('cap_cuts_confirmed_lanes', {'action': 'cap', 'args': ['1'], 'repo': 'proj', 'setup': True}, 'lanes'),
                        ('confirmed_standing_refused', {'action': 'standing', 'args': ['asked-fix', 'off'], 'repo': 'proj', 'setup': True}, 'standing-asked-fix')):
    was = record('proj')
    r = post(body)
    check(case, r[0] == 409 and r[1].strip() == '%s is already set; the setup does not change it' % why and record('proj') == was, body, r, record('proj'))
# Bug caught: setupthen() (conveyor.sh) that stopped after setupkept() and never ran the pack's command still refused a
# confirmed standing kind, but saved no unconfirmed one: review-followup, not confirmed, is saved in the pack.
PACK = '%s/proj/.conveyor/project.json' % T
os.makedirs(os.path.dirname(PACK))
shutil.copy('%s/../../conveyor/lib/test-pack.json' % sys.argv[1], PACK)
body = {'action': 'standing', 'args': ['review-followup', 'on'], 'repo': 'proj', 'setup': True}
r = post(body)
with open(PACK) as f:
    standing = json.load(f).get('auto', {}).get('standing')
check('asked_standing_saved', r[0] == 200 and standing == ['review-followup'], body, r, standing)
os.remove(PACK)  # the cases below run with no pack, as the setup at the top made proj
body = {'action': 'cap', 'args': ['2', 'keep'], 'repo': 'proj', 'setup': True}
r = post(body)
check('cap_keep_saved', r[0] == 200 and json.loads(record('proj'))['cap'] == 2, body, r)
# A rule the setup asks (not confirmed) is saved, and so is the setup's own record: only confirmed rules are refused.
body = {'action': 'dep-guard', 'args': ['off'], 'repo': 'proj', 'setup': True}
r = post(body)
check('asked_rule_saved', r[0] == 200 and json.loads(record('proj'))['depGuard'] is False, body, r)
body = {'action': 'onboarded', 'args': ['start', 'land-as', 'pr-merge', 'dep-guard'], 'repo': 'proj', 'setup': True}
r = post(body)
check('onboarded_saved', r[0] == 200 and json.loads(record('proj'))['onboarded']['rules'][-1] == 'dep-guard', body, r)
# Bug caught: `control onboarded` replaced the whole list, so a Finish built from a snapshot taken before Land as was
# confirmed dropped land-as, and the next setup's land-as main overwrote the owner's pr. Now the Finish adds its rules
# to the ones the record holds, and that setup is refused.
body = {'action': 'onboarded', 'args': ['start', 'pr-merge', 'dep-guard'], 'repo': 'proj', 'setup': True}
r = post(body)
check('stale_finish_keeps_confirmed', r[0] == 200 and 'land-as' in json.loads(record('proj'))['onboarded']['rules'], body, r, record('proj'))
body = {'action': 'land-as', 'args': ['main'], 'repo': 'proj', 'setup': True}
was = record('proj')
r = post(body)
check('after_stale_finish_land_as_refused', r[0] == 409 and record('proj') == was and json.loads(was)['landAs'] == 'pr', body, r, record('proj'))
# A record never set up (onboarded null) has nothing confirmed: its setup's land-as is saved.
body = {'action': 'land-as', 'args': ['main'], 'repo': 'new', 'setup': True}
r = post(body)
check('not_set_up_saved', r[0] == 200 and json.loads(record('new'))['landAs'] == 'main', body, r)
# Bug caught: the setup read the record before the write lock, so a confirmation saved while it waited for that lock
# (`control onboarded` behind `control start`'s GitHub read) was overwritten. Here this process holds the records'
# lock, as that writer would; once the setup waits for the lock (seen in /proc/locks: a direct check cannot see a
# process wait for a lock, so this polls it, with a ceiling), Land as is confirmed in the record, then the lock is let
# go. The setup must read the record again under the lock and refuse. (No /proc/locks, as on macOS: not checked here.)
if os.path.exists('/proc/locks'):
    st = '%s/new/conveyor/state/cards.jsonl' % T
    body = {'action': 'land-as', 'args': ['pr'], 'repo': 'new', 'setup': True}
    with open(st, 'a') as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        got = []
        w = threading.Thread(target=lambda: got.append(post(body)))
        w.start()
        dev = ':%d ' % os.fstat(lk.fileno()).st_ino
        end = time.monotonic() + 30
        while w.is_alive() and time.monotonic() < end and not any(' -> ' in x and dev in x for x in open('/proc/locks')):
            time.sleep(0.02)
        waited = w.is_alive()
        c = json.loads(record('new'))
        c['onboarded'] = {'at': '2026-11-29T00:00:00Z', 'rules': ['land-as']}
        with open('%s/new/conveyor/state/control.json' % T, 'w') as f:
            json.dump(c, f)
        was = record('new')
        fcntl.flock(lk, fcntl.LOCK_UN)
    w.join(60)
    check('confirmed_while_waiting_refused', waited and got and got[0][0] == 409 and record('new') == was, body, got, record('new'))
# Without setup the action is the Rules tab's own, as before: a confirmed rule is changed.
body = {'action': 'land-as', 'args': ['main'], 'repo': 'proj'}
r = post(body)
check('no_setup_changes_confirmed', r[0] == 200 and json.loads(record('proj'))['landAs'] == 'main', body, r)
# Only setup: true is read: another value, or an action the Setup box never sends, is refused and runs nothing.
for case, body, code in (('setup_false_refused', {'action': 'land-as', 'args': ['pr'], 'repo': 'proj', 'setup': False}, 400),
                         ('setup_string_refused', {'action': 'land-as', 'args': ['pr'], 'repo': 'proj', 'setup': 'true'}, 400),
                         ('setup_pause_refused', {'action': 'pause', 'args': [], 'repo': 'proj', 'setup': True}, 400)):
    was = record('proj')
    r = post(body)
    check(case, r[0] == code and record('proj') == was, body, r)
# The engine reads only the shapes the server sends: rules not given as a JSON array of names, or a command the Setup
# box never sends, is refused and changes nothing.
CONV = '%s/../../conveyor/conveyor.sh' % sys.argv[1]
for case, keys, cmd, code in (('keys_not_array_refused', '"land-as"', ['control', 'dep-guard', 'on'], 1),
                              ('keys_bad_json_refused', '[land-as', ['control', 'dep-guard', 'on'], 1),
                              ('keys_not_names_refused', '[1]', ['control', 'dep-guard', 'on'], 1),
                              ('other_command_refused', '[]', ['shut', '5'], 2)):
    was = record('proj')
    p = subprocess.run(['bash', CONV] + cmd, env=dict(os.environ, CONVEYOR_MAIN='%s/proj' % T, CONVEYOR_SETUP_KEYS=keys),
                       capture_output=True, text=True, timeout=60)
    check(case, p.returncode == code and 'nothing changed' in p.stderr and record('proj') == was,
          {'CONVEYOR_SETUP_KEYS': keys, 'command': cmd}, p.returncode, p.stderr)
ds.Server.shutdown(srv)
# The rules each action of the Setup box changes, as onboarded.rules names them (ROWKEYS, parts/rules-moves.js).
for action, args, want in (('model', ['default'], ['builder']), ('start', ['collaborator', 'held'], ['start-collaborator']),
                           ('start', ['queue'], ['start']), ('rules', ['pushbatchwhen=5', 'pushbatch=on', 'area:x=on'], ['pushbatch', 'never']),
                           # Bug caught: a rules action for What to build (P0 to P3, followups) named no confirmed row.
                           ('rules', ['P1=on', 'followups=off', 'P3=off'], ['build']),
                           # Bug caught: the Setup box's P0 or P2 button sends its key alone; a build row that left
                           # either out let that one button change a confirmed What to build.
                           ('rules', ['P0=on'], ['build']), ('rules', ['P2=off'], ['build']),
                           # Bug caught: the Setup box's daily limit (the row Project daily dollar limit) was named never.
                           ('rules', ['dayusd=off'], ['dayusd']),
                           # Bug caught: the row Mutation checks (mutwhen, mutmin) was named never, so a confirmed
                           # Never build refused a change of Mutation checks in the setup.
                           ('rules', ['mutwhen=off'], ['mutation']), ('rules', ['mutmin=80'], ['mutation']),
                           # Bug caught: the three review rules were named never, so a confirmed Never build refused
                           # the setup's Most and Least reviews per card and Minor findings end the reviews.
                           ('rules', ['reviewsmax=4'], ['reviewsmax']), ('rules', ['reviewsmin=2'], ['reviewsmin']),
                           ('rules', ['minorstop=off'], ['minorstop']),
                           ('cap', ['3'], ['cap', 'lanes']), ('cap', ['3', 'keep'], ['cap']),
                           ('split-limits', ['doneWhen=4'], ['split-donewhen']), ('standing', ['asked-fix', 'on'], ['standing-asked-fix']),
                           ('suite-machine', ['local'], ['suite']), ('onboarded', ['build'], []), ('prices', ['clear', 'x'], None)):
    got = ds.setup_rules(action, args)
    if got != want:
        sys.exit('FAIL: setup_rules: %s %s names %s, not %s' % (action, args, got, want))
    passed += 1
print('PASS: dashboard-server-setup (%d checks)' % passed)
EOF
