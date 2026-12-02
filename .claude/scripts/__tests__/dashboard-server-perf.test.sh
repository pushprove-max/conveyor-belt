#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# GET /perf and dashboard.sh --perf --range <range> [--local]: the Health panel's Performance tab, `conveyor.sh perf
# --range <range> --json` of the Conveyor host (over ssh to a build machine, or here on one machine), or with --local
# of the Board's own machine.
# Bugs each case catches: the host read runs on this machine, or the local read goes over ssh; the range asked is not
# the range run; localAvailable says a second machine is there on one machine, or none with a build machine; a host
# that gives no reading, a reading of another range or of another shape is passed off as a reading; a range or
# argument dashboard.sh does not know is run; the route runs a range or target it does not know, runs with no login,
# runs a script other than this folder's dashboard.sh, or hangs or hides the reason when the read fails; a collect
# cycle or the live feed's build (--publish) runs the read, so the closed tab still costs a read each minute.
# dashboard.sh runs from a copy of its folder (each file a link) beside a stand-in conveyor/conveyor.sh, so the
# --local read and the one-machine read run that stand-in and never read the real machine.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "$HERE/.." && pwd)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
CO=$T/co MAIN=$T/main BIN=$T/bin OUT=$T/out
mkdir -p "$CO/.claude/scripts" "$CO/conveyor/lib" "$CO/conveyor/jq" "$MAIN/conveyor" "$BIN" "$OUT" "$T/config" "$T/userhome" "$T/ws" "$T/scratch" || exit 1
for f in "$SRC"/*.sh "$SRC"/*.py "$SRC"/*.jq "$SRC"/*.json; do ln -s "$f" "$CO/.claude/scripts/${f##*/}" || exit 1; done
# The engine's list of ranges, which --perf checks a range against (PERF_RANGES and perf_range, lib/perf.sh).
for f in lib/perf.sh jq/metrics.jq; do ln -s "$SRC/../../conveyor/$f" "$CO/conveyor/$f" || exit 1; done
git -C "$MAIN" init -q -b main && git -C "$MAIN" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base || exit 1
REALPY=$(command -v python3)
# The stand-in for this copy's conveyor.sh: it keeps each call with its CONVEYOR_MAIN and prints $T/local-out.
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "CONVEYOR_MAIN=$CONVEYOR_MAIN $*" >> %q\ncat %q\n' "$T/local-calls" "$T/local-out" > "$CO/conveyor/conveyor.sh"
# The build machine: ssh keeps each command and answers with $T/ssh-out, $T/ssh-err and the exit code in $T/ssh-rc.
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\ncat %q 2>/dev/null\ncat %q >&2 2>/dev/null\nexit "$(cat %q 2>/dev/null || echo 0)"\n' \
  "$T/ssh-calls" "$T/ssh-out" "$T/ssh-err" "$T/ssh-rc" > "$BIN/ssh"
# The usage limit read (dashboard_limit.py) of the collect case fails at once, so it reads no account of this machine.
printf '#!/usr/bin/env bash\ncase "${1-}" in */dashboard_limit.py) exit 1 ;; esac\nexec %q "$@"\n' "$REALPY" > "$BIN/python3"
chmod +x "$BIN/ssh" "$BIN/python3" || exit 1
# The host file's main is its second record, so a read of the first record's state (its samples) shows.
remote() { jq -cn '{host: "devbox", ssh: "user@devbox", main: "/srv/other", records: [{repo: "sample", main: "/srv/main"}, {repo: "other", main: "/srv/other"}]}' > "$MAIN/conveyor/host.json"; }
onemachine() { jq -cn '{host: "devbox", main: "/srv/other", records: [{repo: "sample", main: "/srv/main"}, {repo: "other", main: "/srv/other"}]}' > "$MAIN/conveyor/host.json"; }
reading() { # <range> <os>: a perf reading of that range, as perf_rangejson gives it
  jq -cn --arg r "$1" --arg o "$2" '{time: "2026-12-02T06:00:00Z", os: $o, lookSec: 2, cpu: {usr: 3}, range: $r,
    since: "2026-12-02T05:00:00Z", ai: {claude: {sessions: 2}}, pipeline: {activeCards: 1}, trend: {stepSec: 60, points: []}}'; }
dash() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" XDG_CONFIG_HOME="$T/config" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux \
  CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$T/ws" CONVEYOR_SCRATCH="$T/scratch" CONVEYOR_DASHBOARD_DIR="$OUT" \
  timeout "$(loadlimit 30)" bash "$CO/.claude/scripts/dashboard.sh" "$@"; }
clear() { rm -f "$T/ssh-calls" "$T/local-calls" "$T/ssh-err" "$T/ssh-rc"; }
KEEP='[.target, .localAvailable, .host, .os, .range, .cpu.usr, .ai.claude.sessions, .pipeline.activeCards, .trend.stepSec]'

# A build machine: the host read is one ssh command for the host file's main (whose state keeps the samples), not the
# first record, of the range asked, and the Board's machine is another one.
remote; clear; reading 1h linux > "$T/ssh-out"; reading 1h macOS > "$T/local-out"
got=$(dash --perf --range 1h) || fail "--perf --range 1h with a build machine exited non-zero"
[ "$(jq -c "$KEEP" <<<"$got")" = '["host",true,"devbox","linux","1h",3,2,1,60]' ] || fail "--perf --range 1h gave the wrong host reading: $got"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -qF "user@devbox CONVEYOR_MAIN='/srv/other' bash '/srv/other/conveyor/conveyor.sh' perf --range 1h --json" "$T/ssh-calls" \
  && [ ! -e "$T/local-calls" ] || fail "--perf --range 1h did not ask the build machine once, for the host file's main: $(cat "$T/ssh-calls" 2>&1)"
[ "$(jq -r .command <<<"$got")" = "CONVEYOR_MAIN='/srv/other' bash '/srv/other/conveyor/conveyor.sh' perf --range 1h --json" ] \
  || fail "--perf --range 1h did not give the command it ran on the build machine: $got"
clear
got=$(dash --perf --range 1h --local) || fail "--perf --range 1h --local exited non-zero"
[ "$(jq -c "$KEEP" <<<"$got")" = '["local",true,"this machine","macOS","1h",3,2,1,60]' ] || fail "--perf --range 1h --local gave the wrong reading: $got"
[ ! -e "$T/ssh-calls" ] && [ "$(cat "$T/local-calls")" = "CONVEYOR_MAIN=$MAIN perf --range 1h --json" ] \
  || fail "--perf --range 1h --local did not run this machine's conveyor.sh alone: ssh $(cat "$T/ssh-calls" 2>&1), here $(cat "$T/local-calls" 2>&1)"
# A host that fails, and answers that are no reading of the range asked: no reply, the reason on stderr.
clear; echo 'ssh: connect to host devbox port 22: Connection refused' > "$T/ssh-err"; echo 255 > "$T/ssh-rc"
got=$(dash --perf --range 7d 2>"$T/err") && fail "--perf --range 7d passed off a host it could not reach: $got"
[ -z "$got" ] && grep -q 'devbox gave no perf reading: ssh: connect to host devbox port 22: Connection refused' "$T/err" \
  || fail "--perf --range 7d with ssh failing gave '$got' and no reason: $(cat "$T/err")"
for bad in '' 'not json' '[1]' "$(reading 5m linux)" "$(reading 7d linux | jq -c '.trend = []')" "$(reading 7d linux | jq -c 'del(.ai)')" \
    "$(reading 7d linux | jq -c '.time = 5')" "$(reading 7d linux)$(reading 7d linux)"; do
  clear; printf '%s\n' "$bad" > "$T/ssh-out"
  got=$(dash --perf --range 7d 2>"$T/err") && fail "--perf --range 7d passed off the answer '$bad' as a reading: $got"
  [ -z "$got" ] && grep -q 'devbox gave no perf reading' "$T/err" || fail "--perf --range 7d on the answer '$bad' gave '$got': $(cat "$T/err")"
done
clear
for args in '' '--range' '--range 5m --remote' '--local --range 5m' '--range 5m --local x'; do
  # shellcheck disable=SC2086 # each case is split into its words on purpose
  got=$(dash --perf $args 2>"$T/err"); rc=$?
  [ "$rc" = 2 ] && [ -z "$got" ] && grep -q 'usage: dashboard.sh --perf --range <range> \[--local\]' "$T/err" \
    || fail "--perf $args was not refused (exit $rc): $got $(cat "$T/err")"
done
# A range that is not one of the engine's: refused by perf_range, whose reason names the ranges (and the server's 400).
for r in 2h 5M '5m;id' '' --local; do
  got=$(dash --perf --range "$r" 2>"$T/err"); rc=$?
  [ "$rc" = 2 ] && [ -z "$got" ] && grep -qF "the range '$r' is not one of 5m, 1h, 24h, 7d" "$T/err" \
    || fail "--perf --range '$r' was not refused by the engine's ranges (exit $rc): $got $(cat "$T/err")"
done
[ ! -e "$T/ssh-calls" ] && [ ! -e "$T/local-calls" ] || fail "a refused --perf read something: $(cat "$T/ssh-calls" "$T/local-calls" 2>&1)"

# One machine: the host read runs here, by the host file's engine (this copy), and there is no second machine.
onemachine; clear; reading 24h linux > "$T/local-out"
got=$(dash --perf --range 24h) || fail "--perf --range 24h on one machine exited non-zero"
[ "$(jq -c '[.target, .localAvailable, .host, .range]' <<<"$got")" = '["host",false,"devbox","24h"]' ] && [ ! -e "$T/ssh-calls" ] \
  && [ "$(cat "$T/local-calls")" = 'CONVEYOR_MAIN=/srv/other perf --range 24h --json' ] || fail "--perf on one machine: $got, here $(cat "$T/local-calls" 2>&1)"

# A collect cycle runs the whole snapshot read, so it is run once here: only a whole cycle shows that none of its reads
# (snapshot, decisions, limit, lanes, Foremen) asks for the perf read, on the host or here. Its own result is not
# checked: the data contract is dashboard.test.sh's.
# The host answers the snapshot of both records (the clock line, then a snapshot, origin and push time a record), so
# the cycle goes on past a good snapshot: a perf read that runs only after one is caught too.
SNAP=$(jq -cn --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{time: $now, day: ($now[:10]), needsYou: {waiting: [], blocked: [], before: []},
  belt: [], queue: {next: []}, landed: [], landedCount: 0,
  health: {time: $now, loop: true, newest: $now, blocked: [], waiting: [], stuck: [], unpushed: [], pushError: null, pushFailingSince: null,
    gh: true, ghReached: false, diskFreeKb: 500000000, builderCap: 3, models: {claude: "claude-x", codex: "gpt-x"}},
  cost: {today: 0, week: 0, perLanded: null, landedAfter: {"1": 0, "2": 0, "3": 0, more: 0}, unpricedSteps: 0, cards: []}}')
remote; clear; printf '%s\n' "$(date +%s)" "$SNAP" '' 0 "$SNAP" '' 0 @@end > "$T/ssh-out"
dash > /dev/null 2>"$T/err"
[ -s "$T/ssh-calls" ] || fail "the collect cycle asked the host nothing, so it did not read at all"
sed '1s/^window\.DASH = //; $s/;$//' "$OUT/data.js" | jq -e '.panels.health.data | .host.reachable == true and (.records | length) == 2' > /dev/null \
  || fail "the collect cycle did not read the host's snapshot, so the rest of its cycle went untested: $(cut -c1-600 "$OUT/data.js" "$T/err" 2>&1)"
! grep -qw perf "$T/ssh-calls" "$T/local-calls" 2>/dev/null || fail "a collect cycle ran the perf read: $(grep -hw perf "$T/ssh-calls" "$T/local-calls" 2>/dev/null)"
# The live feed's build (dashboard_stream.py runs dashboard.sh --publish on each change): it must not read either. The
# feed writes a fresh stream.json first, and --publish with none stops before it builds anything, so it gets one here
# and a new data.js proves the whole build ran.
clear; rm -f "$OUT/data.js"
jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{host: "devbox", reachable: true, error: null, records: [],
  stream: {live: true, heardAt: $at, since: null, error: null}}' > "$OUT/stream.json"
dash --publish > "$T/err" 2>&1; rc=$?
! grep -qw perf "$T/ssh-calls" "$T/local-calls" 2>/dev/null || fail "dashboard.sh --publish ran the perf read: $(grep -hw perf "$T/ssh-calls" "$T/local-calls" 2>/dev/null)"
[ "$rc" = 0 ] || fail "--publish with a fresh stream.json failed (exit $rc): $(cat "$T/err")"
[ -s "$OUT/data.js" ] || fail "--publish with a fresh stream.json built no data.js, so its whole build did not run"
echo "PASS: dashboard.sh --perf"

# GET /perf: the server runs in this process over plain HTTP, its dashboard.sh call stood in for (run_script), so a
# case can give the request any peer address and the read any answer.
CONVEYOR_DASHBOARD_AUTH=$T/auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl XDG_CONFIG_HOME=$T/config \
  HOME=$T/userhome CONVEYOR_MAIN=$MAIN "$PY" -I - "$SRC" "$OUT" <<'EOF'
import functools, http.client, os, subprocess, sys, threading
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds

PEER = ['127.0.0.1']


class Server(ds.Server):
    def get_request(self):
        sock, addr = super().get_request()
        return sock, (PEER[0], addr[1])


srv = Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=sys.argv[2]))
PORT = srv.server_address[1]
threading.Thread(target=srv.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
RAN, ANSWER = [], [None]
READING = '{"target":"host","localAvailable":true,"host":"devbox","command":"c","range":"5m","ai":{},"pipeline":{},"trend":{}}\n'


def run_script(args, timeout, env=None):
    RAN.append((args, timeout))
    if isinstance(ANSWER[0], Exception):
        raise ANSWER[0]
    return subprocess.CompletedProcess(args, *ANSWER[0])


ds.run_script = run_script
passed = [0]


def check(case, ok, why=''):
    if not ok:
        sys.exit('FAIL: %s: %s' % (case, why))
    passed[0] += 1


def get(path, peer='127.0.0.1'):
    PEER[0] = peer
    c = http.client.HTTPConnection('127.0.0.1', PORT, timeout=30)
    c.request('GET', path, headers={'Host': 'localhost:%d' % PORT})
    r = c.getresponse()
    out = (r.status, r.getheader('Content-Type'), r.read().decode())
    c.close()
    return out


DASH = os.path.join(sys.argv[1], 'dashboard.sh')


def ran():
    """The dashboard.sh arguments of each read since the last call, and its time limit. Each read must run this
    folder's dashboard.sh with bash: a handler that runs another script, or one that is not there, fails here."""
    for a, t in RAN:
        check('runs_dashboard_sh', a[:2] == ['bash', DASH] and os.path.isfile(a[1]), 'a read ran %s, not bash %s' % (a, DASH))
    out = [(a[2:], t) for a, t in RAN]
    del RAN[:]
    return out


ANSWER[0] = (0, READING, '')
for path, args in (('/perf', ['--range', '5m']), ('/perf?range=1h', ['--range', '1h']),
                   ('/perf?range=24h&target=host', ['--range', '24h']), ('/perf?target=local&range=7d', ['--range', '7d', '--local']),
                   ('/perf?target=local', ['--range', '5m', '--local'])):
    got = get(path)
    check('reads_' + path, got == (200, 'application/json', READING) and ran() == [(['--perf'] + args, ds.PERF_LIMIT)], '%s: %s' % (path, got))
for q in ('range=5m&range=1h', 'target=remote', 'target=', 'target=LOCAL', 'target=host&target=local', 'range=1h&target=other'):
    got = get('/perf?' + q)
    check('refuses_' + q, got[0] == 400 and ran() == [], '/perf?%s: HTTP %d %s, ran %s' % (q, got[0], got[2], RAN))
# A range dashboard.sh refuses (exit 2, perf_range's reason: the engine's list of ranges, which the server does not copy)
# is a 400 with that reason, not a 502 as a read that failed.
ANSWER[0] = (2, '', "conveyor: perf: the range '2h' is not one of 5m, 1h, 24h, 7d\n")
got = get('/perf?range=2h&target=local')
check('refuses_engine_range', got[0] == 400 and got[2] == "conveyor: perf: the range '2h' is not one of 5m, 1h, 24h, 7d"
      and ran() == [(['--perf', '--range', '2h', '--local'], ds.PERF_LIMIT)], 'GET /perf?range=2h&target=local: %s' % (got,))
got = get('/perf?range=1h&target=local', peer='192.0.2.7')
check('needs_a_login', got[0] == 401 and ran() == [], 'GET /perf?range=1h&target=local from another device: HTTP %d %s' % (got[0], got[2]))
ANSWER[0] = subprocess.TimeoutExpired('dashboard.sh', ds.PERF_LIMIT)
got = get('/perf?range=7d')
check('timeout_502', got[0] == 502 and got[2] == 'the performance reading did not come in %d s' % ds.PERF_LIMIT, 'GET /perf?range=7d timing out: %s' % (got,))
ANSWER[0] = (1, '', 'dashboard: devbox gave no perf reading: one\ndashboard: devbox gave no perf reading\n')
ds.drop_reads()  # 1 hour was read above: with its copy kept, the ask would not run
got = get('/perf?range=1h')
check('error_502', got[0] == 502 and got[2] == 'dashboard: devbox gave no perf reading', 'GET /perf?range=1h failing: %s' % (got,))
ran()

# Bug (#2627): each GET /perf ran dashboard.sh --perf (7 to 9 s on the host), so Live and each range waited that long
# on each ask. A copy under its fresh time is the reply with no run; a failed read keeps none.
ANSWER[0] = (0, READING, '')
got = [get('/perf?range=24h'), get('/perf?range=24h')]
check('perf_kept_while_fresh', got == [(200, 'application/json', READING)] * 2 and ran() == [(['--perf', '--range', '24h'], ds.PERF_LIMIT)],
      'GET /perf?range=24h twice: %s' % (got,))
ANSWER[0] = (1, '', 'dashboard: devbox gave no perf reading\n')
got = [get('/perf?range=1h')[0], get('/perf?range=1h')[0]]
check('perf_keeps_no_failure', got == [502, 502] and len(ran()) == 2, 'GET /perf?range=1h failing twice: %s' % (got,))
# Bug (#2627 review): each key asked kept its lock for good, even when the host refused the read, so asks of many
# ranges the host refuses grew the server's memory with no end. No ask runs now: no hold is left.
check('perf_keeps_no_hold', ds.READ_HOLDS == {}, 'GET /perf?range=24h twice and /perf?range=1h failing twice: holds left %s' % (ds.READ_HOLDS,))
# Bug (#2627 review): a range other than Live is read once when picked, so a stale copy given while a read in the
# background made the next stayed on the page. A 24 hours copy past its fresh time is read again before the reply.
AGAIN = READING.replace('devbox', 'devbox3')
ANSWER[0] = (0, AGAIN, '')
with ds.READS_LOCK:
    k = ('perf', '24h', 'host')
    ds.READS[k] = (ds.READS[k][0] - ds.PERF_KEEP[0] - 1,) + ds.READS[k][1:]
got = get('/perf?range=24h')
check('perf_range_gets_no_stale_copy', got == (200, 'application/json', AGAIN) and len(ran()) == 1,
      'GET /perf?range=24h with its copy past PERF_KEEP\'s fresh time: %s' % (got,))
# A stale copy is the reply at once while one read in the background makes the next: the read here waits on gate, so
# a reply that waited for it would not come before gate is set. kept is set when that read's copy is kept or refused.
gate, kept, NEW = threading.Event(), threading.Event(), READING.replace('devbox', 'devbox2')
plain_run, plain_keep, plain_perf_keep = ds.run_script, ds.keep_read, ds.PERF_KEEP


def held_run(args, timeout, env=None):
    gate.wait(30)
    return plain_run(args, timeout, env)


def told_keep(*a):
    try:
        return plain_keep(*a)
    finally:
        kept.set()


ds.run_script, ds.keep_read, ds.PERF_KEEP = held_run, told_keep, (0, 600)
ANSWER[0] = (0, NEW, '')
got = get('/perf?range=24h')
check('perf_stale_copy_at_once', got == (200, 'application/json', AGAIN) and not gate.is_set(), 'GET /perf?range=24h with a stale copy: %s' % (got,))
gate.set()
kept.wait(30)
kept.clear()
got = get('/perf?range=24h')
kept.wait(30)  # the read this ask started in the background
kept.clear()
check('perf_background_read_kept', got == (200, 'application/json', NEW) and len(ran()) == 2, 'GET /perf?range=24h after its background read: %s' % (got,))
# A drop (a POST /control action, drop_reads()) while a read runs: that read's copy, from before the action, is not kept.
gate.clear()
ANSWER[0] = (0, READING, '')
got = get('/perf?range=24h')
ds.drop_reads()
gate.set()
kept.wait(30)
ds.run_script, ds.keep_read, ds.PERF_KEEP = plain_run, plain_keep, plain_perf_keep
got = (got, get('/perf?range=24h'))
check('perf_drop_wins_over_a_read_in_flight', got == ((200, 'application/json', NEW), (200, 'application/json', READING)) and len(ran()) == 2,
      'GET /perf?range=24h, a drop while its background read ran, then GET again: %s' % (got,))
srv.shutdown()
print('PASS: dashboard-server-perf (%d checks)' % passed[0])
EOF
