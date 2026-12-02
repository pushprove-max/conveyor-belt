#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# GET /tuning and dashboard.sh --tuning [--local]: the Health panel's Machine tuning, `conveyor.sh tuning --json` of
# the Conveyor host (over ssh to a build machine, or here on one machine), or with --local of the Board's own machine.
# Bugs each case catches: the host read runs on this machine, or the local read goes over ssh; localAvailable says a
# second machine is there on one machine, or none with a build machine; a host that gives no reading, or a reading of
# another shape, is passed off as a machine with nothing to change; the route runs a target it does not know, runs
# with no login, runs a script other than this folder's dashboard.sh, or hangs or hides the reason when the read fails;
# a collect cycle or the live feed's build (--publish) runs the scan.
# dashboard.sh runs from a copy of its folder (each file a link) beside a stand-in conveyor/conveyor.sh, so the
# --local read and the one-machine read run that stand-in and never scan the real machine.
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
mkdir -p "$CO/.claude/scripts" "$CO/conveyor" "$MAIN/conveyor" "$BIN" "$OUT" "$T/config" "$T/userhome" "$T/ws" "$T/scratch" || exit 1
for f in "$SRC"/*.sh "$SRC"/*.py "$SRC"/*.jq "$SRC"/*.json; do ln -s "$f" "$CO/.claude/scripts/${f##*/}" || exit 1; done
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
# The engine checkout (the file's main) and the first record's checkout differ, so a command that puts one in the other's
# place fails the checks below.
remote() { jq -cn '{host: "devbox", ssh: "user@devbox", main: "/srv/engine", records: [{repo: "sample", main: "/srv/main"}, {repo: "other", main: "/srv/other"}]}' > "$MAIN/conveyor/host.json"; }
onemachine() { jq -cn '{host: "devbox", main: "/srv/engine", records: [{repo: "sample", main: "/srv/main"}]}' > "$MAIN/conveyor/host.json"; }
reading() { # <host> <os>: a tuning reading with one field more than the reply keeps
  jq -cn --arg h "$1" --arg o "$2" '{host: $h, os: $o, summary: {items: 1}, scannedMs: 812, items: [{id: "swap"}], fine: [{id: "dns"}, {id: "git"}], extra: 1}'; }
dash() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" XDG_CONFIG_HOME="$T/config" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux \
  CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$T/ws" CONVEYOR_SCRATCH="$T/scratch" CONVEYOR_DASHBOARD_DIR="$OUT" \
  timeout "$(loadlimit 30)" bash "$CO/.claude/scripts/dashboard.sh" "$@"; }
clear() { rm -f "$T/ssh-calls" "$T/local-calls" "$T/ssh-err" "$T/ssh-rc"; }
KEEP='[.target, .localAvailable, .host, .os, .summary.items, .scannedMs, (.items | length), (.fine | length), has("extra")]'

# A build machine: the host read is one ssh command for the first record, and the Board's machine is another one.
remote; clear; reading devbox linux > "$T/ssh-out"; reading laptop macos > "$T/local-out"
got=$(dash --tuning) || fail "--tuning with a build machine exited non-zero"
[ "$(jq -c "$KEEP" <<<"$got")" = '["host",true,"devbox","linux",1,812,1,2,false]' ] || fail "--tuning gave the wrong host reading: $got"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -qF "CONVEYOR_MAIN='/srv/main' bash '/srv/engine/conveyor/conveyor.sh' tuning --json" "$T/ssh-calls" \
  && [ ! -e "$T/local-calls" ] || fail "--tuning did not ask the build machine once, for the first record: $(cat "$T/ssh-calls" 2>&1)"
# Bug: the agent prompt's before and after scan, with no CONVEYOR_MAIN, read the engine checkout, not the one scanned.
[ "$(jq -r .command <<<"$got")" = "CONVEYOR_MAIN='/srv/main' bash '/srv/engine/conveyor/conveyor.sh' tuning --json" ] \
  || fail "--tuning did not give the command it ran on the build machine: $got"
clear
got=$(dash --tuning --local) || fail "--tuning --local exited non-zero"
[ "$(jq -c "$KEEP" <<<"$got")" = '["local",true,"laptop","macos",1,812,1,2,false]' ] || fail "--tuning --local gave the wrong reading: $got"
[ ! -e "$T/ssh-calls" ] && [ "$(cat "$T/local-calls")" = "CONVEYOR_MAIN=$MAIN tuning --json" ] \
  || fail "--tuning --local did not run this machine's conveyor.sh alone: ssh $(cat "$T/ssh-calls" 2>&1), here $(cat "$T/local-calls" 2>&1)"
[ "$(jq -r .command <<<"$got")" = "CONVEYOR_MAIN='$MAIN' bash '$CO/conveyor/conveyor.sh' tuning --json" ] \
  || fail "--tuning --local did not give the command it ran here: $got"
# A host that fails, one that answers with no reading, and a reading of another shape: no reply, the reason on stderr.
clear; echo 'ssh: connect to host devbox port 22: Connection refused' > "$T/ssh-err"; echo 255 > "$T/ssh-rc"
got=$(dash --tuning 2>"$T/err") && fail "--tuning passed off a host it could not reach: $got"
[ -z "$got" ] && grep -q 'devbox gave no tuning reading: ssh: connect to host devbox port 22: Connection refused' "$T/err" \
  || fail "--tuning with ssh failing gave '$got' and no reason: $(cat "$T/err")"
for bad in '' 'not json' '{"host": "devbox", "items": [], "fine": {}}' '{"host": "devbox", "fine": []}' '[1]'; do
  clear; printf '%s\n' "$bad" > "$T/ssh-out"
  got=$(dash --tuning 2>"$T/err") && fail "--tuning passed off the answer '$bad' as a reading: $got"
  [ -z "$got" ] && grep -q 'devbox gave no tuning reading' "$T/err" || fail "--tuning on the answer '$bad' gave '$got': $(cat "$T/err")"
done
got=$(dash --tuning --remote 2>"$T/err"); rc=$?
[ "$rc" = 2 ] && [ -z "$got" ] && grep -q 'usage: dashboard.sh --tuning \[--local\]' "$T/err" || fail "--tuning --remote was not refused (exit $rc): $got"

# One machine: the host read runs here, by the host file's engine (this copy), and there is no second machine.
onemachine; clear; reading devbox linux > "$T/local-out"
got=$(dash --tuning) || fail "--tuning on one machine exited non-zero"
[ "$(jq -c '[.target, .localAvailable, .host]' <<<"$got")" = '["host",false,"devbox"]' ] && [ ! -e "$T/ssh-calls" ] \
  && [ "$(cat "$T/local-calls")" = 'CONVEYOR_MAIN=/srv/main tuning --json' ] || fail "--tuning on one machine: $got, here $(cat "$T/local-calls" 2>&1)"

# A collect cycle runs the whole snapshot read, so it is run once here: only a whole cycle shows that none of its reads
# (snapshot, decisions, limit, lanes, Foremen) asks for the tuning scan, on the host or here. Its own result is not
# checked: the data contract is dashboard.test.sh's.
remote; clear; : > "$T/ssh-out"
dash > /dev/null 2>&1
[ -s "$T/ssh-calls" ] || fail "the collect cycle asked the host nothing, so it did not read at all"
! grep -q tuning "$T/ssh-calls" "$T/local-calls" 2>/dev/null || fail "a collect cycle ran the tuning scan: $(grep -h tuning "$T/ssh-calls" "$T/local-calls" 2>/dev/null)"
# The live feed's build (dashboard_stream.py runs dashboard.sh --publish on each change): it must not scan either. The
# feed writes a fresh stream.json first, and --publish with none stops before it builds anything, so it gets one here
# and a new data.js proves the whole build ran.
clear; rm -f "$OUT/data.js"
jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{host: "devbox", reachable: true, error: null, records: [],
  stream: {live: true, heardAt: $at, since: null, error: null}}' > "$OUT/stream.json"
dash --publish > "$T/err" 2>&1; rc=$?
! grep -q tuning "$T/ssh-calls" "$T/local-calls" 2>/dev/null || fail "dashboard.sh --publish ran the tuning scan: $(grep -h tuning "$T/ssh-calls" "$T/local-calls" 2>/dev/null)"
[ "$rc" = 0 ] || fail "--publish with a fresh stream.json failed (exit $rc): $(cat "$T/err")"
[ -s "$OUT/data.js" ] || fail "--publish with a fresh stream.json built no data.js, so its whole build did not run"
echo "PASS: dashboard.sh --tuning"

# GET /tuning: the server runs in this process over plain HTTP, its dashboard.sh call stood in for (run_script), so a
# case can give the request any peer address and the read any answer.
CONVEYOR_DASHBOARD_AUTH=$T/auth.json CONVEYOR_RULING_LOG=$T/rulings.jsonl XDG_CONFIG_HOME=$T/config \
  HOME=$T/userhome CONVEYOR_MAIN=$MAIN "$PY" -I - "$SRC" "$OUT" <<'EOF'
import functools, http.client, json, os, subprocess, sys, threading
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
READING = '{"target":"host","localAvailable":true,"host":"devbox","os":"linux","summary":{},"scannedMs":5,"items":[],"fine":[]}\n'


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
for path, args in (('/tuning', ['--tuning']), ('/tuning?target=host', ['--tuning']), ('/tuning?target=local', ['--tuning', '--local'])):
    got = get(path)
    check('reads_' + path, got == (200, 'application/json', READING) and ran() == [(args, ds.TUNING_LIMIT)], '%s: %s' % (path, got))
for q in ('target=remote', 'target=', 'target=LOCAL', 'target=host&target=local', 'target=local;id'):
    got = get('/tuning?' + q)
    check('refuses_' + q, got[0] == 400 and ran() == [], '/tuning?%s: HTTP %d %s, ran %s' % (q, got[0], got[2], RAN))
got = get('/tuning?target=local', peer='192.0.2.7')
check('needs_a_login', got[0] == 401 and ran() == [], 'GET /tuning?target=local from another device: HTTP %d %s' % (got[0], got[2]))
ANSWER[0] = subprocess.TimeoutExpired('dashboard.sh', ds.TUNING_LIMIT)
got = get('/tuning')
check('timeout_502', got[0] == 502 and got[2] == 'the tuning reading did not come in %d s' % ds.TUNING_LIMIT, 'GET /tuning timing out: %s' % (got,))
ANSWER[0] = (1, '', 'dashboard: devbox gave no tuning reading: one\ndashboard: devbox gave no tuning reading\n')
got = get('/tuning?target=host')
check('error_502', got[0] == 502 and got[2] == 'dashboard: devbox gave no tuning reading', 'GET /tuning?target=host failing: %s' % (got,))
ran()
srv.shutdown()
print('PASS: dashboard-server-tuning (%d checks)' % passed[0])
EOF
