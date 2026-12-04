#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a snapshot the live feed (pylib/watch.py) runs past its time limit (SNAPSHOT_LIMIT): a call that waits
# for a build does not build again after it, and a build killed at the limit leaves no file and says why.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (#2863): a `conveyor.sh snapshot` with no kept snapshot that found a build running waited for it, then built its
# own, as the build it waited for began before it asked: two builds of 78 s each against the feed's one limit of 120 s,
# so the feed killed it again and again. Here the build the call waits for runs for 2/3 of the limit (80 s of 120 s)
# from the call's start, and a build of the call's own would take the whole limit: the call, through the feed's own
# runner (run_snapshot), must print the snapshot that build kept, build nothing, and not be killed.
t_snapkillwait() {
  local bin=$T/$CASE/bin slow=$T/$CASE/slow real rflock lim lk t0 left at res=$T/$CASE/res.json
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST" "$bin"; real=$(type -P python3) && rflock=$(type -P flock) || fail "no python3 or flock on PATH"
  lim=$(loadlimit 9)
  # A python3 on PATH whose snapshot build (the module pylib.snapshot.__main__), while <slow> is there, logs itself to
  # builds and takes the whole limit first; a flock on PATH that, while <slow> is there and asked for the kept
  # snapshot's lock on fd 9 (the call's wait for the build), signals `waits` first.
  local own='if [ -e "$slow" ]; then for a in "$@"; do [ "$a" != pylib.snapshot.__main__ ] || { echo build >> "$slow.builds"; sleep "$(cat "$slow")"; }; done; fi' # sleep: a build of the call's own takes the whole limit
  printf '%s\n' '#!/usr/bin/env bash' "slow=$(printf '%q' "$slow") real=$(printf '%q' "$real")" "$own" 'exec "$real" "$@"' > "$bin/python3" \
    && printf '%s\n' '#!/usr/bin/env bash' "slow=$(printf '%q' "$slow") lock=$(printf '%q' "$ST/snapshot.json.lock") ev=$(printf '%q' "$T/$CASE/ev/waits") real=$(printf '%q' "$rflock")" \
      '[ ! -e "$slow" ] || [ ! /dev/fd/9 -ef "$lock" ] || echo waits > "$ev"' 'exec "$real" "$@"' > "$bin/flock" \
    && chmod +x "$bin/python3" "$bin/flock" || fail "the python3 and flock shims were not made"
  ev_pipe waits || fail "the event pipe was not made"
  at=$(PATH=$bin:$PATH loop snapshot --fresh | jq -r .snapshotAt) && [[ $at == 20*Z ]] || fail "the first snapshot failed: $at"
  # The build the call waits for: its snapshot, dated when it began, before the call asks.
  mv "$ST/snapshot.json" "$T/$CASE/kept.json" && echo "$lim" > "$slow" || fail "the kept snapshot could not be set aside"
  exec {lk}>>"$ST/snapshot.json.lock" && "$rflock" "$lk" || fail "the kept lock could not be held"
  t0=$EPOCHREALTIME
  python3 -I - "$SRC" "$ST" "$R" "$T/$CASE/cards" "$bin" "$lim" "$res" {lk}>&- <<'PY' & # the lock's fd closed: it holds the lock while open
import json, os, subprocess, sys, time
src, st, main, cards, bin_, lim, res = sys.argv[1:]
sys.path.insert(0, src)
import pylib.watch as watch
watch.SNAPSHOT_LIMIT = float(lim)
env = dict(os.environ, CONVEYOR_MAIN=main, CONVEYOR_CARDS=cards, PATH=bin_ + os.pathsep + os.environ['PATH'])
t = time.monotonic()
try:
    run = watch.run_snapshot(env, st)
    out = {'rc': run.returncode, 'out': run.stdout, 'err': run.stderr[-300:]}
except subprocess.TimeoutExpired:
    out = {'killed': True}
out['took'] = round(time.monotonic() - t, 2)
with open(res, 'w') as f:
    json.dump(out, f)
PY
  local py=$!
  ev_wait waits "$(loadlimit 30)" || { kill "$py"; fail "the call did not wait for the kept snapshot's lock"; }
  left=$(awk -v t0="${t0/,/.}" -v now="${EPOCHREALTIME/,/.}" -v l="$lim" 'BEGIN { s = t0 + l * 2 / 3 - now; print (s > 0 ? s : 0) }')
  sleep "$left" # sleep: the build the call waits for runs on until 2/3 of the limit from the call's start
  mv "$T/$CASE/kept.json" "$ST/snapshot.json" && exec {lk}>&- || fail "the build the call waited for could not be put in place"
  wait "$py" || fail "the feed's runner failed"
  [ ! -e "$slow.builds" ] || fail "the call that waited for a build made one of its own ($(wc -l < "$slow.builds") builds): $(head -c 300 "$res")"
  jq -e '.killed != true' "$res" > /dev/null || fail "a call that waited $lim*2/3 s for a build was killed at its $lim s limit: $(cat "$res")"
  jq -e '.rc == 0' "$res" > /dev/null || fail "the call that waited for a build failed: $(head -c 400 "$res")"
  [ "$(jq -r '.out | fromjson | .snapshotAt' "$res")" = "$at" ] \
    || fail "the call did not print the snapshot of the build it waited for ($at): $(head -c 400 "$res")"
}

# Bug (#2863): a snapshot build the feed killed at its limit left snapshot.json.<pid> and snapshot.json.records.<pid>
# (53 of them on one host) and recorded nothing, so the feed was 90 minutes behind with no reason anywhere. Through the
# feed's own snapshot thread (Stream.snapshots), a stub snapshot writes the two files of its own shell and of a child
# of its group (as the background writer), then hangs: past the limit, those files and a dead pid's are removed, a live
# build of another caller keeps its files, other files beside the kept snapshot stay, and snapshot.json.failed holds
# {since: the kept snapshot's time, error: "timed out after <limit> s"} as snapfailed writes it, and the lag line has
# that record as snapshotFailed. The next build within the limit gives a snapshot line with its snap, which ends the
# reader's rebuilding note (dashboard_stream.py take()).
# Bug it catches too: a build killed at the limit got no line in snapshot.json.times (its shell never reaches its
# own), so the times left out the slowest builds of all; the feed's record adds it.
# Odd data: an empty kept snapshot, or none, gives since null; a state folder that is gone records nothing.
t_snapkillfiles() {
  local d=$T/$CASE/files q
  mkdir -p "$d/state" "$d/cards" "$d/main" && q=$(printf '%q' "$d") || fail "the case's folders could not be made"
  {
    echo "n=\$(cat $q/calls 2>/dev/null || echo 0); echo \$((n + 1)) > $q/calls"
    echo "[ \"\$n\" = 0 ] || { echo '{\"snapshotAge\":0}'; exit 0; }"
    echo ": > $q/state/snapshot.json.\$\$; : > $q/state/snapshot.json.records.\$\$"
    echo "( : > $q/state/snapshot.json.\$BASHPID; : > $q/state/snapshot.json.records.\$BASHPID; exec sleep 600 ) &" # sleep: a writer of the group that hangs
    echo "echo \$\$ > $q/stub"
    echo 'while :; do sleep 0.2; done' # sleep: a snapshot that hangs
  } > "$d/conveyor.sh" || fail "the snapshot stub could not be written"
  python3 -I - "$SRC" "$d" "$(loadlimit 30)" <<'PY' || fail "a snapshot killed at its limit left its files or recorded no failure (above)"
import io, json, os, sys, threading, time
sys.path.insert(0, sys.argv[1])
import pylib.watch as watch
d, limit = sys.argv[2], float(sys.argv[3])
st = os.path.join(d, 'state')
watch.SNAPSHOT_LIMIT, watch.KILL_GRACE = 1, 0.5
watch.SH = os.path.join(d, 'conveyor.sh')
kept = os.path.join(st, 'snapshot.json')
with open(kept, 'w') as f:
    f.write('{}\n')
was = time.time() - 300
os.utime(kept, (was, was))
me = os.getpid()  # a live build of another caller: a process of another group
stay = ['snapshot.json.%d' % me, 'snapshot.json.records.%d' % me, 'snapshot.json.records', 'snapshot.json.4242.asked',
        'snapshot.json.err', 'snapshot.json.x1', 'snapshot.json.records.1.new']
gone = ['snapshot.json.2147483647', 'snapshot.json.records.2147483647']  # a dead pid's, from an earlier kill
for n in stay + gone:
    open(os.path.join(st, n), 'w').close()
out = io.StringIO()
sys.stdout = out
s = watch.Stream(st, os.path.join(d, 'cards'), os.path.join(d, 'main'))
threading.Thread(target=s.snapshots, daemon=True).start()
def snaps():
    return [x for x in map(json.loads, out.getvalue().splitlines()) if x.get('type') == 'snapshot']
def answer(why, n):
    # Polls the feed's own snapshot thread: the line it sends after the real timeout and group kill, or after the
    # snapshot it read, is the outside action.
    s.ask(why)
    ceiling = time.monotonic() + limit
    while len(snaps()) < n:
        if time.monotonic() > ceiling:
            sys.stdout = sys.__stdout__
            sys.exit('no snapshot line %d in %d s after the ask %s: %s' % (n, limit, why, out.getvalue()[:400]))
        time.sleep(0.05)
answer('record', 1)
with open(os.path.join(d, 'stub')) as f:
    stub = int(f.read())
names = sorted(os.listdir(st))
left = [n for n in names if watch.SNAP_TEMP.fullmatch(n) and n not in stay]
if left:
    sys.exit('after the snapshot was killed at its limit, its build files are left: %s (all: %s)' % (left, names))
if 'snapshot.json.%d' % stub in names or [n for n in stay if n not in names]:
    sys.exit('the stub %d killed; files kept %s, not %s' % (stub, names, stay))
with open(os.path.join(st, 'snapshot.json.failed')) as f:
    rec = f.read()
want = '{"since":"%s","error":"timed out after 1 s"}\n' % watch.iso(os.stat(kept).st_mtime)
if rec != want:
    sys.exit('the snapshot killed at its limit recorded %r, not %r' % (rec, want))
# With no times file yet, the feed's record adds the one failed line, its total from the start to the kill.
with open(os.path.join(st, 'snapshot.json.times')) as f:
    tl = [json.loads(x) for x in f.read().splitlines()]
if len(tl) != 1 or {k: tl[0].get(k) for k in ('fresh', 'ok', 'why')} != {'fresh': False, 'ok': False, 'why': 'timed out after 1 s'} \
        or list(tl[0].get('s', {})) != ['total'] or tl[0]['s']['total'] < 1:
    sys.exit('the snapshot killed at its limit gave the times lines %s, not one failed line with its total of 1 s or more' % tl)
if 'snap' in snaps()[0] or not isinstance(snaps()[0].get('lag'), int):
    sys.exit('the killed snapshot gave %s, not a line with its lag' % snaps()[0])
# The lag line carries the record: the next build removes snapshot.json.failed before the reader can read it again.
if snaps()[0].get('snapshotFailed') != json.loads(want):
    sys.exit('the killed snapshot gave %s, not a lag line with snapshotFailed %s' % (snaps()[0], want.strip()))
answer('again', 2)
sys.stdout = sys.__stdout__
if snaps()[1].get('snap') != {'snapshotAge': 0} or 'lag' in snaps()[1]:
    sys.exit('a build within the limit after a killed one gave %s, not a snapshot line with its snap' % snaps()[1])
# Odd data, by direct call: an empty kept snapshot, and none, give since null; a folder that is gone, no record. Each
# record is removed after it is read, so the next call must write its own.
failed = os.path.join(st, 'snapshot.json.failed')
def record():
    with open(failed) as f:
        rec = f.read()
    os.remove(failed)
    return rec
open(kept, 'w').close()
watch.snapshot_timed_out(st, -1, watch.kept_key(st))
empty = record()
os.remove(kept)
watch.snapshot_timed_out(st, -1, watch.kept_key(st))
none = record() if os.path.exists(failed) else None
null = '{"since":null,"error":"timed out after 1 s"}\n'
if (empty, none) != (null, null):
    sys.exit('an empty kept snapshot and none recorded %r and %r, not since null' % (empty, none))
watch.snapshot_timed_out(os.path.join(d, 'gone'), -1, None)
if os.path.exists(os.path.join(d, 'gone')):
    sys.exit('a state folder that is gone was made by the timeout record')
PY
}

# Bug (#2863): the feed wrote its timeout record with no lock and no look at the kept snapshot. A call that waited for
# the lock (`conveyor.sh snapshot --fresh`) took it when the killed build let it go and kept a good snapshot, and the
# record written after that made the next read show that snapshot as failed. Here the other caller acts at the weak
# point, after the kill (end_group) and before the record, through the real callers: the feed's run_snapshot, and a real
# `conveyor.sh snapshot --fresh` that keeps a snapshot; then a build that holds the kept snapshot's lock there. Neither
# gets a record, and the real read after them shows no snapshotFailed.
# Bug it catches too (#2865 review): the killed build's line in snapshot.json.times was written only under that same
# lock and look, so a `snapshot --fresh` that took the lock at the kill left the killed build with no times line; and
# a line left to a thread of the feed was lost when the feed ended before the holder let the lock go. The feed runs
# in a process of its own that ends (os._exit, as Out.end) with the lock still held: its line is there after the kept
# snapshot's call, and after the holder lets go and a real build runs under the lock (no pending line left).
t_snapkillother() {
  local d=$T/$CASE/feed
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST" "$d" || fail "the case's folders could not be made"
  loop snapshot --fresh > /dev/null || fail "the first snapshot failed"
  echo 'while :; do sleep 0.2; done' > "$d/conveyor.sh" || fail "the snapshot stub could not be written" # sleep: the feed's build that hangs
  python3 -I - "$SRC" "$ST" "$R" "$T/$CASE/cards" "$d/conveyor.sh" <<'PY' || fail "a timeout record was written over another caller's outcome (above)"
import fcntl, json, os, subprocess, sys
src, st, main, cards, stub = sys.argv[1:]
sys.path.insert(0, src)
import pylib.watch as watch
watch.SNAPSHOT_LIMIT, watch.KILL_GRACE = 1, 0.5
env = dict(os.environ, CONVEYOR_MAIN=main, CONVEYOR_CARDS=cards)
real_sh, watch.SH = watch.SH, stub
failed, held = os.path.join(st, 'snapshot.json.failed'), []
def conveyor(*args):
    run = subprocess.run(['bash', real_sh, 'snapshot', *args], env=env, capture_output=True, text=True, timeout=120)
    if run.returncode != 0:
        sys.exit('conveyor.sh snapshot %s failed: %s' % (' '.join(args), run.stderr[-300:]))
    return json.loads(run.stdout)
def fresh():  # the call that waited for the lock keeps its snapshot
    conveyor('--fresh')
def hold():  # a build of another call holds the lock: on the file the test opened before the feed's fork, so it
    fcntl.flock(held[0], fcntl.LOCK_EX)  # outlives the feed's process, as that build's would
real_end = watch.end_group
def pending():
    return [x for x in os.listdir(st) if x.startswith('snapshot.json.times.') and x.endswith('.pending')]
def killed_lines():  # the feed's lines for builds killed at the limit, in snapshot.json.times
    try:
        with open(os.path.join(st, 'snapshot.json.times')) as f:
            ls = [json.loads(x) for x in f.read().splitlines()]
    except FileNotFoundError:
        ls = []
    return [x for x in ls if x.get('why') == 'timed out after 1 s' and x.get('ok') is False and x.get('fresh') is False]
def feed(other):
    """The feed's process: run_snapshot, with <other> acting after the kill, then its end as Out.end ends it
    (os._exit): nothing of the feed lives on after it. Exit 1 with a record written."""
    def end_then_other(p):
        real_end(p)
        other()
    watch.end_group = end_then_other
    try:
        watch.run_snapshot(env, st)
        print('the hanging snapshot was not killed at its limit', file=sys.stderr)
        return 1
    except subprocess.TimeoutExpired as e:
        if getattr(e, 'failed', None) is not None or os.path.exists(failed):
            print('with %s at the kill, the feed recorded %s (file there: %s)' % (other.__name__, getattr(e, 'failed', None), os.path.exists(failed)), file=sys.stderr)
            return 1
    return 0
for n, other in enumerate((fresh, hold), 1):
    held[:] = [os.open(os.path.join(st, 'snapshot.json.lock'), os.O_WRONLY | os.O_APPEND | os.O_CREAT)]
    pid = os.fork()
    if pid == 0:
        rc = 1
        try:
            rc = feed(other)
        except SystemExit as x:
            print(x, file=sys.stderr)
        finally:
            sys.stderr.flush()
            os._exit(rc)
    if os.waitpid(pid, 0)[1] != 0:
        sys.exit('the feed with %s at the kill failed (above)' % other.__name__)
    if other is hold and (len(killed_lines()) != n - 1 or len(pending()) != 1):
        sys.exit('with the lock held at the kill, the feed wrote its times line under that lock (%s), or left no pending line (%s)' % (killed_lines(), pending()))
    os.close(held[0])  # the build that held the lock ends; the next build under it adds the killed build's line
    if other is hold:
        conveyor('--fresh')
    if pending():
        sys.exit('with %s at the kill, the pending lines %s were not taken by the next build' % (other.__name__, pending()))
    if len(killed_lines()) != n:
        sys.exit('with %s at the kill, snapshot.json.times has the killed builds\' lines %s, not %d' % (other.__name__, killed_lines(), n))
    snap = conveyor()
    if 'snapshotFailed' in snap:
        sys.exit('with %s at the kill, the next read showed snapshotFailed %s' % (other.__name__, snap['snapshotFailed']))
PY
}

# Bug (#2865 review): the feed's line for a build killed at its limit had total alone. The shell kept its stage times
# in memory only, and the Python build gave its own only at its end, so the stages the killed build had finished
# (github, lockWait, facts; records, inside Python) were lost with it. Here a real `conveyor.sh snapshot` with no kept
# snapshot builds in the foreground, and its pause point rows (after records) hangs. The feed's run_snapshot kills it
# there: the wait is ended at the hook's event, not after the whole limit. Its line has those stages before total, and
# no python or rows stage (ones it did not finish).
t_snapkillstages() {
  local hook=$T/$CASE/hook hang=$T/$CASE/hang evp
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST" && rm -f "$ST/snapshot.json" && mkfifo "$hang" || fail "the case's folders could not be made"
  ev_pipe inrows || fail "the event pipe was not made"
  # The build's pause point rows (procs.snaphook(), after its records stage ends) signals inrows, then reads a pipe
  # that no one writes until the feed's kill; the other points go on at once.
  printf '%s\n' '#!/usr/bin/env bash' "ev=$(printf '%q' "$evp") hang=$(printf '%q' "$hang")" \
    '[ "$1" = rows ] || exit 0' 'echo inrows > "$ev"' 'exec cat "$hang"' > "$hook" && chmod +x "$hook" || fail "the pause hook was not made"
  python3 -I - "$SRC" "$ST" "$R" "$T/$CASE/cards" "$hook" "$evp" <<'PY' || fail "a build killed in its Python stage lost the stages it had finished (above)"
import json, os, select, subprocess, sys
src, st, main, cards, hook, ev = sys.argv[1:]
sys.path.insert(0, src)
import pylib.watch as watch
watch.KILL_GRACE = 0.5
env = dict(os.environ, CONVEYOR_MAIN=main, CONVEYOR_CARDS=cards, CONVEYOR_SNAP_HOOK=hook, CONVEYOR_STDB_DIRECT='1')
real, asked = subprocess.Popen.communicate, []
def at_python(self, input=None, timeout=None):
    # The feed's wait for its build ends at the limit once the build is at its rows point (the hook's event);
    # end_group's own wait after the kill runs as it is.
    if not asked:
        asked.append(1)
        fd = os.open(ev, os.O_RDWR)
        try:
            if not select.select([fd], [], [], 60)[0]:
                sys.exit('the snapshot build did not reach its rows point in 60 s')
        finally:
            os.close(fd)
        timeout = 0.01
    return real(self, input, timeout)
subprocess.Popen.communicate = at_python
try:
    watch.run_snapshot(env, st)
    sys.exit('the hanging Python build was not killed')
except subprocess.TimeoutExpired:
    pass
finally:
    subprocess.Popen.communicate = real
with open(os.path.join(st, 'snapshot.json.times')) as f:
    lines = [json.loads(x) for x in f.read().splitlines()]
s = lines[-1].get('s', {}) if len(lines) == 1 else {}
if list(s) != ['lockWait', 'github', 'facts', 'records', 'total'] or not all(isinstance(v, float) and v >= 0 for v in s.values()) \
        or s['total'] < s['facts'] + s['records']:
    sys.exit('the killed build gave the times lines %s, not one line with lockWait, github, facts, records and total' % lines)
PY
}
