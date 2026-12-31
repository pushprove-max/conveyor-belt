#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Helpers of the kept snapshot's writer cases (snapshot.test.sh) and of other snapshot cases, which source this file.

snapliveprobe() {
  # Instrument the real CLI build so a forbidden call fails even if it leaves no file.
  cat > "$STUB/python3" <<'EOF'
#!/bin/bash
if [ "${4-}" = pylib.snapshot.__main__ ]; then
  exec "$REALPY" -S -c '
import sys
if sys.path[:1] == [""]: del sys.path[0]
from pylib.snapshot import assemble as a
def forbidden(*args, **kwargs):
    raise AssertionError("live snapshot ran history or panel code")
a.rowsio.archrows = a.testkeys.keys = forbidden
a.tests.parts = a.suite.parts = a.snaptail.history = forbidden
def check_read(event, args):
    if event == "open" and str(args[0]).endswith("/history.json"):
        forbidden()
sys.addaudithook(check_read)
open(sys.argv[2] + "/instrumented", "a").close()
'"$3" "${@:4}"
fi
exec "$REALPY" "$@"
EOF
  chmod +x "$STUB/python3"
}

# writerkept marks and ages the kept snapshot and its inputs, leaving the GitHub sum current.
# writerend prints true if the plain reader reused the marked snapshot.
# writersetup: the case's setup with one open issue: an empty issues list dates ISSUESREAD at each ask of GitHub, an
# input, so the writer would build every time.
writersetup() {
  # Keep update-check.json inside the files writerkept dates with the snapshot.
  export XDG_CACHE_HOME=$T/$CASE/cache
  setup "$(jq -cs . <(issue 1 2026-11-01 P2))"
}
writerkept() {
  local t
  jq -c '. + {kept: true}' "$ST/snapshot.json" > "$ST/snapshot.json.new" && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be marked"
  printf -v t '%(%Y%m%d%H%M.%S)T' $((EPOCHSECONDS - $1))
  find "$T/$CASE" "$ST" -exec touch -h -t "$t" {} + && touch "$ST/snapshot.json.gh" || fail "the case's files could not be dated $1 s ago"
  # Let the next reader check the inputs immediately.
  rm -f "$ST/snapshot.json.checked" "$ST/snapshot.json.rest" || fail "the last writer's check and rest could not be cleared"
}
# hourmid: a TZ whose local time now is mid-hour (minute 30), so a time minutes ago and the writer's look share one
# local hour: snapsame() builds an idle snapshot of an earlier hour again for that alone (with the survey on), so a
# case of another input that crossed the hour would pass with no check of that input.
hourmid() { local m=$(((90 - 10#$(export TZ=UTC; printf '%(%M)T' -1)) % 60)); printf '<+00%02d>-00:%02d' "$m" "$m"; }
# daymid: a TZ whose local time now is noon (to the minute), so a time minutes ago and a snapshot a case makes share
# one local day: the snapshot's landed list keeps only the landings of its local day (landedpart(), snapmain.py), so a
# case run near local midnight would fail with no fault in the code.
daymid() {
  local m o
  m=$(export TZ=UTC; printf '%(%H %M)T' -1); m=$((10#${m% *} * 60 + 10#${m#* })); o=$(((720 - m + 1440) % 1440))
  # o minutes east of UTC; a POSIX TZ names the offset west of UTC, so east is "-". Over 12 hours east is west.
  if [ "$o" -gt 720 ]; then o=$((1440 - o)); printf 'XDM+%02d:%02d' $((o / 60)) $((o % 60)); else printf 'XDM-%02d:%02d' $((o / 60)) $((o % 60)); fi
}
writerend() {
  loop snapshot > /dev/null || fail "the reader failed"
  jq -r '.kept // false' "$ST/snapshot.json"
}

# snapage <seconds>: the kept snapshot and its build's start dated that many seconds back, and every file of the state,
# cards and .conveyor folders that the setup and the build wrote dated in 2000, so a change
# the case makes next is the one input newer than the kept snapshot. KEPT.gh, its GitHub sum, stays as its build dated
# it, so the writer may still keep it as current (snapsame).
snapage() {
  rm -f "$ST/snapshot.json.rest" || fail "the snapshot's rest could not be cleared"
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - $1))
  find "$ST" "$T/$CASE/cards" "$R/.conveyor" -maxdepth 1 ! -name 'snapshot.json*' -exec touch -t 200001010000 {} + \
    && touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot or its inputs could not be dated"
}
# The real reader must rebuild for a changed input. Its build adds a times line.
snapwrote() {
  local times=$ST/snapshot.json.times n
  n=$(wc -l < "$times")
  loop snapshot > /dev/null || fail "the read after $1 exited non-zero"
  [ "$(wc -l < "$times")" -eq "$((n+1))" ] || fail "expected one build after $1"
}

# A publication alone must never build, even when the clock check would see a stale view.
# A change after the copy must survive contention and the rename before the lock is released.
writerwaitcase() {
  local -x CONVEYOR_STDB_DIRECT=1
  local evp go sp d=$T/$CASE k
  setup '[]'
  k=$ST/snapshot.live.json
  loop snapshot --live > /dev/null || fail "no live view"
  rm "$k.rest" || fail "cannot end rest"
  ev_open resume && go=$evp && ev_open copied &&
    printf '#!/bin/sh\n[ "$1" != copied ] || { echo copied > %q; read -r _ < %q; }\n' "$evp" "$go" > "$d/pause" &&
    chmod +x "$d/pause" || fail "cannot set the copy barrier"
  ( CONVEYOR_SNAP_HOOK=$d/pause loop snapshot --live --fresh > "$d/before" || { ev_signal copied; exit 1; } ) & sp=$!
  ev_wait copied 50 || { kill "$sp"; wait "$sp"; fail "no live copy"; }
  echo '{"held":[7]}' > "$ST/control.json"
  # Only the real feed thread and snapshot command exercise the lock handoff and publication together.
  PYTHONPATH=$SRC timeout 90 python3 -S - "$ST" "$d/cards" "$R" "$go" "$evp" "$d/pause" <<'PY' || { ev_signal resume; wait "$sp"; fail "feed missed the trailing build"; }
import json, os, queue, shutil, sys, threading
from pathlib import Path
from pylib import watch

state, cards, main, go, copied, hook = sys.argv[1:]
stream = watch.Stream(state, cards, main)
stream.env['CONVEYOR_SNAP_HOOK'] = hook
kept = Path(state, 'snapshot.live.json')
times = Path(state, 'snapshot.json.times')
refreshes = queue.Queue()
run = watch.run_snapshot
def observe(env, state):
    result, delay = run(env, state)
    if env.get('CONVEYOR_SNAPREFRESH'):
        refreshes.put((threading.current_thread(), delay, env['CONVEYOR_SNAPWHY']))
    return result, delay
watch.run_snapshot = observe

class Done(Exception):
    pass

def views():
    assert (yield) == []
    worker, delay, reason = refreshes.get(timeout=15)
    assert delay == 0, 'the feed did not find the other build busy'
    assert reason == 'github', 'a simultaneous record dropped the GitHub check'
    stream.ask('record')
    assert (yield) == []
    # A lock wait must not block a mode patch on the read thread.
    stream.ask('kept')
    assert (yield) == []
    Path(go).write_text('resume\n')
    _, delay, reason = refreshes.get(timeout=15)
    assert delay > 0 and reason == 'github', 'a record displaced the GitHub check owed across the lock'
    stream.ask('kept')
    assert (yield) == [] and len(times.read_text().splitlines()) == 2
    # The feed's own trailing build has copied its inputs and cannot finish until this read.
    with open(copied) as f:
        assert f.readline().strip() == 'copied'
    stream.ask('record')
    assert (yield) == [], 'a record waited for the feed build'
    Path(go).write_text('resume\n')
    worker.join(20)
    assert not worker.is_alive() and json.loads(kept.read_text())['control']['held'] == [7]
    # Make a normal read due so the rest deadline cannot mask a publication loop.
    Path(state, 'snapshot.live.json.rest').unlink()
    os.utime(kept, (1, 1))
    stream.ask('kept')
    assert (yield) == [7]
    assert not stream.refreshing and len(times.read_text().splitlines()) == 3, 'publication started another build'
    raise Done

checks = views()
next(checks)
stream.send_snapshot = lambda why, began, snap: checks.send(snap['control']['held'])
Path(stream.github, 'issues').write_text('[]\n')
stream.ask('github')
stream.ask('record')
try:
    stream.snapshots()
except Done:
    pass
finally:
    shutil.rmtree(stream.github)
PY
  wait "$sp" || fail "the paused build failed"
  jq -e '.control.held == []' "$d/before" >/dev/null || fail "the paused build saw the later hold"
}

# Two cold callers used to ask GitHub twice when the second arrived after the first ask began.
snapsharecase() {
  local evp sp second rc=0 d=$T/$CASE
  setup '[]'
  ev_open asking && ev_open resume && ev_open joining || fail "no ask barriers"
  printf 'if [ ! -s "$STUB/asks" ]; then echo asking > %q; read -r _ < %q; fi\necho ask >> "$STUB/asks"\n' "$d/ev/asking" "$d/ev/resume" > "$STUB/list-cmd"
  ( ZYG_LOOP='' loop snapshot --live > "$d/first" ) & sp=$!
  ev_wait asking 30 || { ev_signal resume; wait "$sp"; fail "no GitHub ask"; }
  # Observe the second reader joining before letting the first finish its ask.
  local -x JOINING=$evp
  flock() {
    if [ "$1" = -w ] && [ "$2" = 600 ]; then echo joining > "$JOINING"; fi
    command flock "$@"
  }
  export -f flock
  ( ZYG_LOOP='' loop snapshot --live > "$d/second" ) & second=$!
  ev_wait joining 30 || { ev_signal resume; wait "$sp" "$second"; fail "second reader never joined"; }
  ev_signal resume
  wait "$sp" || rc=1
  wait "$second" || rc=1
  [ "$rc" = 0 ] || fail "a cold live read failed"
  [ "$(wc -l < "$STUB/asks")" -eq 1 ] && [ "$(wc -l < "$ST/snapshot.json.times")" -eq 1 ] &&
    jq -es 'length == 2 and .[0].snapshotAt == .[1].snapshotAt' "$d/first" "$d/second" >/dev/null ||
    fail "concurrent live reads did not share one ask and one build"
}

writerclockrun() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_GITHUB=$ST/snapgh
    trap writerclock EXIT
    . "$SRC/conveyor.sh" snapshot --times > /dev/null ) 3>&1
}
# Use a virtual clock for slow and failed builds. A reader during rest must not build.
writerclock() {
  snaplibs || exit 1
  unset EPOCHSECONDS
  EPOCHSECONDS=1000
  snapbuild() {
    echo "build $EPOCHSECONDS" >&3
    # A real answer arrives after the writer took the start stamp, even on the trailing build.
    touch -t 203701010000 "$CARDS/next.answered" || return 1
    EPOCHSECONDS=$((EPOCHSECONDS + 24))
    echo '{}'
  }
  snaprefresh
  cat "$KEPT.rest" >&3
  snaprefresh
  EPOCHSECONDS=1096
  snaprefresh
  cat "$KEPT.rest" >&3
  # Build and rest stay within 200 s, never under SNAPGAP: 40 s rests 120 s, 90 s rests 110 s, failed 250 s rests SNAPGAP.
  snapbuild() { EPOCHSECONDS=$((EPOCHSECONDS + 40)); echo '{}'; }
  EPOCHSECONDS=2000
  snaprefresh
  cat "$KEPT.rest" >&3
  snapbuild() { EPOCHSECONDS=$((EPOCHSECONDS + 90)); echo '{}'; }
  EPOCHSECONDS=3000
  snaprefresh
  cat "$KEPT.rest" >&3
  snapbuild() { EPOCHSECONDS=$((EPOCHSECONDS + 250)); return 1; }
  EPOCHSECONDS=4000
  snaprefresh
  cat "$KEPT.rest" >&3
}

# Bug it catches: snapsame() never kept an idle snapshot built in an earlier hour, so with the test-speed survey off
# (the setup's pack), the snapshot was built again each hour. Now it keeps it while the survey, whose next date moves
# at the hour, is off. With a weekly survey at 03:00 it still builds again: kept at 03:30 on a Monday (CONVEYOR_NOW, read in UTC), the
# snapshot names that Monday, and at 04:30 the next Monday; a writer that kept it would name a date already gone.
snapwritehourcase() {
  local -x TZ=UTC
  local mon s
  mon=$(jq -n '"2026-11-30T03:30:00Z" | fromdate') || fail "Monday 03:30 could not be read"
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  writerkept 7200
  [ "$(writerend)" = true ] || fail "the writer built an idle snapshot of an earlier hour with the survey off"
  loop test-settings survey weekly > /dev/null && loop test-settings survey-hour 3 > /dev/null || fail "the weekly survey at 03:00 could not be set"
  s=$(CONVEYOR_NOW=$mon loop snapshot --fresh | jq -r '.tests.settings.survey.next')
  [ "$s" = 2026-11-30 ] || fail "the survey's next date of a snapshot at Monday 03:30: $s"
  writerkept 7200
  s=$(CONVEYOR_NOW=$((mon + 3600)) writerend)
  [ "$s" = false ] || fail "the writer kept an idle snapshot of an earlier hour with the weekly survey on"
  # The writer must advance the live survey date without publishing the Tests panel.
  s=$(jq -er 'select(has("tests") == false and has("testActions") == false and .partRevs.tests) | .testSummary.survey.next' "$ST/snapshot.json")
  [ "$s" = 2026-12-07 ] || fail "the survey's next date of the snapshot the writer built at Monday 04:30: $s"
}

# Bug it catches: GitHub's limit (GHLIMIT) ended after the kept snapshot's build, and no input changed, so the writer
# kept the snapshot whose health said picking waits for GitHub's limit until the next GitHub answer changed.
snapwriteghlimitcase() {
  local -x TZ
  TZ=$(hourmid)
  writersetup
  jq -cn --arg u "$(utcat $((EPOCHSECONDS + 3600)))" '{until: $u}' > "$ST/ghlimit" || fail "ghlimit could not be written"
  loop snapshot --fresh | jq -e '.health.reason | strings | contains("GitHub")' > /dev/null || fail "the snapshot's reason does not name GitHub's limit"
  jq -cn --arg u "$(utcat $((EPOCHSECONDS - 10)))" '{until: $u}' > "$ST/ghlimit" || fail "ghlimit could not be written"
  writerkept 120
  [ "$(writerend)" = false ] || fail "the writer kept a snapshot whose GitHub limit ended after its build"
  jq -e '(.health.reason // "") | contains("GitHub") | not' "$ST/snapshot.json" > /dev/null && return
  fail "the snapshot built after GitHub's limit ended still names it: $(jq -c .health.reason "$ST/snapshot.json")"
}

# Bug it catches (#2627): `bench swe runs archive` changes only bench/swe/runs.jsonl, which snapinputs() did not
# watch, so an idle belt kept a snapshot with the old bench.runsKey and the Board went on counting the archived run.
# `bench swe runs delete` of the last run removes the file, which is newer than nothing: the deleted run was kept.
snapwriterunscase() {
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  mkdir -p "$ST/bench/swe" || fail "the bench folder could not be made"
  writerkept 120
  echo '{}' > "$ST/bench/swe/runs.jsonl" || fail "runs.jsonl could not be written"
  [ "$(writerend)" = false ] || fail "the writer kept the snapshot after runs.jsonl changed"
  writerkept 120
  rm "$ST/bench/swe/runs.jsonl" || fail "runs.jsonl could not be removed"
  [ "$(writerend)" = false ] || fail "the writer kept the snapshot after runs.jsonl was removed"
}
