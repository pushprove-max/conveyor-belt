#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: timed pause (--for / --until), concurrent pauseUntil preservation, turnopen() auto-resume
# (including signin-pause protection), and machine pause/auto-resume (lib/control.sh, lib/run.sh, lib/machine.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # named for tools/closure.sh
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/recwriters.sh" # mkflock()

# Bug it catches: `conveyor.sh control pause --for/--until` failed to save pauseUntil, accepted invalid arguments, or
# plain pause / resume / stop failed to clear pauseUntil to null.
t_timedpausecontrol() {
  local before out
  setup '[]'
  # 1767225600 == 2026-01-01T00:00:00Z
  CONVEYOR_NOW=1767225600 loop control pause --for 30m >/dev/null || fail "control pause --for 30m failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["pause","2026-01-01T00:30:00Z"]' ] \
    || fail "pause --for 30m saved wrong fields: $(cat "$ST/control.json")"
  CONVEYOR_NOW=1767225600 loop control pause --until 2026-01-02T03:04:05Z >/dev/null || fail "control pause --until ISO failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["pause","2026-01-02T03:04:05Z"]' ] \
    || fail "pause --until ISO saved wrong fields: $(cat "$ST/control.json")"
  CONVEYOR_NOW=1767225630 loop control pause --until 00:00 >/dev/null || fail "control pause --until HH:MM failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["pause","2026-01-02T00:00:00Z"]' ] \
    || fail "pause --until 00:00 at 00:00:30Z did not wrap to next UTC day: $(cat "$ST/control.json")"
  before=$(cat "$ST/control.json")
  for bad in "--for 0m" "--for 1441m" "--for 169h" "--until 2025-12-31T00:00:00Z" "--until 2026-01-09T00:00:00Z" "--until 2026-02-30T00:00:00Z" "--bad 1h"; do
    # shellcheck disable=SC2086 # intentional word split for flag + value
    if out=$(CONVEYOR_NOW=1767225600 loop control pause $bad 2>&1); then
      fail "control pause $bad unexpectedly succeeded: $out"
    fi
    [ "$(cat "$ST/control.json")" = "$before" ] || fail "rejected control pause $bad changed control.json"
  done
  loop control pause >/dev/null || fail "plain control pause failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["pause",null]' ] \
    || fail "plain pause did not clear pauseUntil: $(cat "$ST/control.json")"
  loop control pause --for 10m >/dev/null || fail "control pause --for 10m failed"
  loop control stop >/dev/null || fail "control stop failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["stop",null]' ] \
    || fail "stop did not clear pauseUntil: $(cat "$ST/control.json")"
  loop control pause --for 10m >/dev/null || fail "control pause --for 10m failed"
  loop control resume >/dev/null || fail "control resume failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["run",null]' ] \
    || fail "resume did not clear pauseUntil: $(cat "$ST/control.json")"
}

# Bug it catches: ctlput() / ctlwrite() under CONTROL.lock dropped a concurrent pauseUntil change (when transitioning
# run -> timed pause, extending pauseUntil while paused, or clearing pauseUntil with plain pause), or overrode a
# writer that changed mode itself.
t_timedpausekeep() {
  setup '[]'
  # Case 1: real `control pause --for 1h` switches run -> timed pause after read
  CONVEYOR_NOW=1767225600 fx_in 'c=$(ctl); n=$(jq -c ".cap = 2" <<<"$c")
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" control pause --for 1h >/dev/null || exit 1
    ctlput "$c" "$n"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.cap, .mode, .pauseUntil]' "$ST/control.json")" = '[2,"pause","2026-01-01T01:00:00Z"]' ] \
    || fail "ctlput lost concurrent mode+pauseUntil: rc=$RC $(cat "$ST/control.json") $(cat "$T/$CASE/run.out")"
  # Case 2: real `control pause --for 2h` extends pauseUntil while already paused
  CONVEYOR_NOW=1767225600 fx_in 'c=$(ctl); n=$(jq -c ".cap = 3" <<<"$c")
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" control pause --for 2h >/dev/null || exit 1
    ctlput "$c" "$n"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.cap, .mode, .pauseUntil]' "$ST/control.json")" = '[3,"pause","2026-01-01T02:00:00Z"]' ] \
    || fail "ctlput lost concurrent extended pauseUntil: rc=$RC $(cat "$ST/control.json") $(cat "$T/$CASE/run.out")"
  # Case 3: real plain `control pause` clears pauseUntil while already paused
  fx_in 'c=$(ctl); n=$(jq -c ".cap = 4" <<<"$c")
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" control pause >/dev/null || exit 1
    ctlput "$c" "$n"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.cap, .mode, .pauseUntil]' "$ST/control.json")" = '[4,"pause",null]' ] \
    || fail "ctlput lost concurrent plain-pause clear of pauseUntil: rc=$RC $(cat "$ST/control.json") $(cat "$T/$CASE/run.out")"
  # Case 4: writer setting mode itself wins over concurrent timed pause on disk
  CONVEYOR_NOW=1767225600 fx_in 'c=$(ctl); n=$(jq -c ".mode = \"stop\" | .pauseUntil = null" <<<"$c")
    CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" control pause --for 3h >/dev/null || exit 1
    ctlput "$c" "$n"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["stop",null]' ] \
    || fail "ctlput let disk timed pause override stop writer: rc=$RC $(cat "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Bug it catches: turnopen() failed to auto-resume an expired timed pause (or failed to log the exact line or update
# now=running on the same turn), resumed early before pauseUntil, cleared a signin pause, or clobbered a pauseUntil
# extended by `control pause` between the unlocked ctlread and ctllocked taking CONTROL.lock.
t_timedpauseturnopen() {
  local setup_env='nopack=1 pusher="" FOLLOW="" serve="" lim="" base=6 cap=6 htold="" told="" ttook=0 rtried=0 atried=0 mhold=""; pushturn() { :; }; askjob() { :; }'
  setup '[]'
  # Future pauseUntil stays paused and logs nothing.
  : > "$ST/cards.jsonl"
  jq -cn '{mode: "pause", pauseUntil: "2026-01-01T01:00:00Z", signin: null}' > "$ST/control.json"
  CONVEYOR_NOW=1767225600 fx_in "$setup_env; turnopen 2>\"\$T/\$CASE/err.future\"; echo \"now=\$now\""
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["pause","2026-01-01T01:00:00Z"]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'now=paused' ] && [ ! -s "$T/$CASE/err.future" ] \
    || fail "future timed pause did not stay paused: $(cat "$ST/control.json") $(cat "$T/$CASE/run.out") $(cat "$T/$CASE/err.future")"
  # Expired pauseUntil with signin null resumes atomically, updates now=running, and logs the resume line.
  CONVEYOR_NOW=1767229200 fx_in "$setup_env; turnopen 2>\"\$T/\$CASE/err.exp\"; echo \"now=\$now\""
  [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["run",null]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'now=running' ] \
    && grep -qF 'conveyor: timed pause ended at 2026-01-01T01:00:00Z; resuming' "$T/$CASE/err.exp" \
    || fail "expired timed pause did not auto-resume: $(cat "$ST/control.json") $(cat "$T/$CASE/run.out") $(cat "$T/$CASE/err.exp")"
  # Expired pauseUntil with signin non-null stays paused and preserves signin.
  jq -cn '{mode: "pause", pauseUntil: "2026-01-01T01:00:00Z", signin: "auth expired"}' > "$ST/control.json"
  CONVEYOR_NOW=1767229200 fx_in "$setup_env; turnopen 2>\"\$T/\$CASE/err.signin\"; echo \"now=\$now\""
  [ "$(jq -c '[.mode, .pauseUntil, .signin]' "$ST/control.json")" = '["pause","2026-01-01T01:00:00Z","auth expired"]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'now=paused' ] && [ ! -s "$T/$CASE/err.signin" ] \
    || fail "turnopen auto-resumed a signin pause: $(cat "$ST/control.json") $(cat "$T/$CASE/run.out") $(cat "$T/$CASE/err.signin")"
  # Race: pause turnopen() right before ctllocked takes CONTROL.lock (after its unlocked ctlread), run the real
  # `loop control pause --for 4h`, then resume turnopen().
  local evp at go rpid d=$T/$CASE
  jq -cn '{mode: "pause", pauseUntil: "2026-01-01T01:00:00Z", signin: null}' > "$ST/control.json"
  mkflock "$d/bin" && ev_open pauseat && at=$evp && ev_pipe pausego && go=$evp || fail "race barrier setup failed"
  ( PATH=$d/bin:$PATH FLOCK_FD='*' FLOCK_AT=$at FLOCK_OF=$ST/control.json.lock FLOCK_GO=$go \
      CONVEYOR_NOW=1767229200 fx_in "$setup_env; turnopen 2>\"\$T/\$CASE/err.race\"; echo \"now=\$now\""
    echo "$RC" > "$d/race.rc" ) &
  rpid=$!
  ev_wait pauseat && [ ! -s "$d/race.rc" ] \
    || { printf 'go\n' 1<> "$go"; wait "$rpid"; fail "turnopen never paused before CONTROL.lock: $(cat "$d/run.out" "$d/err.race" 2>/dev/null)"; }
  CONVEYOR_NOW=1767229200 loop control pause --for 4h >/dev/null \
    || { printf 'go\n' 1<> "$go"; wait "$rpid"; fail "concurrent control pause --for 4h failed"; }
  printf 'go\n' 1<> "$go"
  wait "$rpid"
  [ "$(cat "$d/race.rc")" = 0 ] && [ "$(jq -c '[.mode, .pauseUntil]' "$ST/control.json")" = '["pause","2026-01-01T05:00:00Z"]' ] \
    && [ "$(cat "$d/run.out")" = 'now=paused' ] && [ ! -s "$d/err.race" ] \
    || fail "turnopen overwrote pauseUntil extended before lock: rc=$(cat "$d/race.rc") $(cat "$ST/control.json") $(cat "$d/run.out") $(cat "$d/err.race")"
}

# Bug it catches: `conveyor.sh machine pause --for/--until` failed to store pauseUntil in host.json, accepted bad
# args, failed to clear pauseUntil on plain pause/resume, or machinepauseexpire() resumed early or failed to clear an
# expired machine-wide timed pause.
t_machinepause() {
  local host before out
  setup '[]'
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$(dirname "$host")" && jq -cn --arg m "$R" '{records: [{repo: "belt", main: $m}]}' > "$host"
  CONVEYOR_NOW=1767225600 loop machine pause --for 45m >/dev/null || fail "machine pause --for 45m failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$host")" = '["pause","2026-01-01T00:45:00Z"]' ] \
    || fail "machine pause --for 45m wrote wrong host.json: $(cat "$host")"
  CONVEYOR_NOW=1767225600 loop machine pause --until 02:15 >/dev/null || fail "machine pause --until 02:15 failed"
  [ "$(jq -c '[.mode, .pauseUntil]' "$host")" = '["pause","2026-01-01T02:15:00Z"]' ] \
    || fail "machine pause --until 02:15 wrote wrong host.json: $(cat "$host")"
  before=$(cat "$host")
  for bad in "--for 0m" "--for 169h" "--until 2025-01-01T00:00:00Z" "--bad 10m" "--for"; do
    # shellcheck disable=SC2086 # intentional word split for flag + value
    if out=$(CONVEYOR_NOW=1767225600 loop machine pause $bad 2>&1); then
      fail "machine pause $bad unexpectedly succeeded: $out"
    fi
    [ "$(cat "$host")" = "$before" ] || fail "rejected machine pause $bad changed host.json"
  done
  # Future pause stays paused; expired pause clears mode and pauseUntil and prints the ended timestamp.
  CONVEYOR_NOW=1767225600 fx_in 'out=$(machinepauseexpire); echo "got=[$out]"'
  [ "$(jq -c '[.mode, .pauseUntil]' "$host")" = '["pause","2026-01-01T02:15:00Z"]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'got=[]' ] \
    || fail "machinepauseexpire cleared future pause: $(cat "$host") $(cat "$T/$CASE/run.out")"
  CONVEYOR_NOW=1767233700 fx_in 'out=$(machinepauseexpire); echo "got=[$out]"'
  [ "$(jq -c '[has("mode"), has("pauseUntil")]' "$host")" = '[false,false]' ] \
    && [ "$(cat "$T/$CASE/run.out")" = 'got=[2026-01-01T02:15:00Z]' ] \
    || fail "machinepauseexpire did not clear expired pause: $(cat "$host") $(cat "$T/$CASE/run.out")"
  # Plain machine pause clears pauseUntil; machine resume clears both.
  CONVEYOR_NOW=1767225600 loop machine pause --for 1h >/dev/null || fail "machine pause --for 1h failed"
  loop machine pause >/dev/null || fail "plain machine pause failed"
  [ "$(jq -c '[.mode, has("pauseUntil")]' "$host")" = '["pause",false]' ] \
    || fail "plain machine pause did not clear pauseUntil: $(cat "$host")"
  loop machine resume >/dev/null || fail "machine resume failed"
  [ "$(jq -c '[has("mode"), has("pauseUntil")]' "$host")" = '[false,false]' ] \
    || fail "machine resume did not clear mode and pauseUntil: $(cat "$host")"
}

# Bug it catches: control pause/resume/stop failed to patch existing snapshot.json before the next snapshot run
# (updating mode, pauseUntil, health.state, health.reason, keeping held/order), dated snapshot.json at patch time
# instead of +1 ms from build start (hiding newer records/control changes), or triggered a snapshot build.
t_snapmodecontrol() {
  local m0 m1 m2 m3
  setup '[]'
  jq -cn '{mode: "run", pauseUntil: null, guard: 98, held: [7], order: [3], signin: null}' > "$ST/control.json"
  jq -cn '{control: {mode: "run", pauseUntil: null, guard: 98, held: [7], order: [3], signin: null}, health: {state: "running", reason: null, time: "2026-01-01T00:00:00Z", guard: null, diskFreeKb: 10000000}, cost: {todayExact: 0}}' > "$ST/snapshot.json"
  touch -d '2026-01-01T00:00:00Z' "$ST/snapshot.json"
  touch -d '2026-01-01T00:00:10Z' "$ST/cards.jsonl"
  m0=$(p_filekey "$ST/snapshot.json")
  CONVEYOR_NOW=1767225600 loop control pause --for 30m >/dev/null || fail "control pause --for 30m failed"
  m1=$(p_filekey "$ST/snapshot.json")
  [ "$m1" != "$m0" ] || fail "control pause did not move snapshot.json mtime: $m0 -> $m1"
  [ "$(cut -d' ' -f2 <<<"$m1")" = '1767225600.001000000' ] \
    || fail "control pause did not step snapshot.json mtime by +1 ms: $m0 -> $m1"
  [ "$(jq -c '[.control.mode, .control.pauseUntil, .control.held, .control.order, .health.state, .health.reason]' "$ST/snapshot.json")" = '["pause","2026-01-01T00:30:00Z",[7],[3],"paused",null]' ] \
    || fail "control pause patched wrong snapshot fields: $(cat "$ST/snapshot.json")"
  # Newer records and control changes remain newer than the patched snapshot.json, and no build was triggered.
  [ "$ST/cards.jsonl" -nt "$ST/snapshot.json" ] || fail "patched snapshot.json hid newer card records"
  [ "$ST/control.json" -nt "$ST/snapshot.json" ] || fail "patched snapshot.json hid newer control.json"
  [ ! -e "$ST/snapshot.json.times" ] || fail "control pause unexpectedly triggered a snapshot build"
  CONVEYOR_NOW=1767225600 loop control resume >/dev/null || fail "control resume failed"
  m2=$(p_filekey "$ST/snapshot.json")
  [ "$m2" != "$m1" ] && [ "$(cut -d' ' -f2 <<<"$m2")" = '1767225600.002000000' ] \
    || fail "control resume did not step snapshot.json mtime by +1 ms: $m1 -> $m2"
  [ "$(jq -c '[.control.mode, .control.pauseUntil, .control.held, .control.order, .health.state, .health.reason]' "$ST/snapshot.json")" = '["run",null,[7],[3],"running",null]' ] \
    || fail "control resume patched wrong snapshot fields: $(cat "$ST/snapshot.json")"
  CONVEYOR_NOW=1767225600 loop control stop >/dev/null || fail "control stop failed"
  m3=$(p_filekey "$ST/snapshot.json")
  [ "$m3" != "$m2" ] && [ "$(cut -d' ' -f2 <<<"$m3")" = '1767225600.003000000' ] \
    || fail "control stop did not step snapshot.json mtime by +1 ms: $m2 -> $m3"
  [ "$(jq -c '[.control.mode, .control.pauseUntil, .control.held, .control.order, .health.state, .health.reason]' "$ST/snapshot.json")" = '["stop",null,[7],[3],"stopped",null]' ] \
    || fail "control stop patched wrong snapshot fields: $(cat "$ST/snapshot.json")"
}

# Bug it catches: pauseexpire() via turnopen() failed to patch existing snapshot.json back to run/running with +1 ms
# mtime stepping when a timed pause expired.
t_snapmodeexpire() {
  local setup_env='nopack=1 pusher="" FOLLOW="" serve="" lim="" base=6 cap=6 htold="" told="" ttook=0 rtried=0 atried=0 mhold=""; pushturn() { :; }; askjob() { :; }'
  local m0 m1
  setup '[]'
  : > "$ST/cards.jsonl"
  jq -cn '{mode: "pause", pauseUntil: "2026-01-01T01:00:00Z", guard: 98, held: [7], order: [3], signin: null}' > "$ST/control.json"
  jq -cn '{control: {mode: "pause", pauseUntil: "2026-01-01T01:00:00Z", guard: 98, held: [7], order: [3], signin: null}, health: {state: "paused", reason: null, time: "2026-01-01T00:00:00Z", guard: null, diskFreeKb: 10000000}, cost: {todayExact: 0}}' > "$ST/snapshot.json"
  touch -d '2026-01-01T00:00:00Z' "$ST/snapshot.json"
  m0=$(p_filekey "$ST/snapshot.json")
  CONVEYOR_NOW=1767229200 fx_in "$setup_env; turnopen 2>/dev/null"
  [ "$RC" = 0 ] || fail "turnopen pauseexpire failed: rc=$RC"
  m1=$(p_filekey "$ST/snapshot.json")
  [ "$m1" != "$m0" ] && [ "$(cut -d' ' -f2 <<<"$m1")" = '1767225600.001000000' ] \
    || fail "pauseexpire did not step snapshot.json mtime by +1 ms: $m0 -> $m1"
  [ "$(jq -c '[.control.mode, .control.pauseUntil, .control.held, .control.order, .health.state, .health.reason]' "$ST/snapshot.json")" = '["run",null,[7],[3],"running",null]' ] \
    || fail "pauseexpire patched wrong snapshot fields: $(cat "$ST/snapshot.json")"
}

# Bug it catches: a subsequent control pause over the same kept snapshot resurrected a cleared signin reason.
t_snapmodesignin() {
  setup '[]'
  jq -cn '{mode: "pause", pauseUntil: null, guard: 98, held: [7], order: [3], signin: "auth failed"}' > "$ST/control.json"
  jq -cn '{control: {mode: "pause", pauseUntil: null, guard: 98, held: [7], order: [3], signin: "auth failed"}, health: {state: "paused", reason: "auth failed", time: "2026-01-01T00:00:00Z", guard: null, diskFreeKb: 10000000}, cost: {todayExact: 0}}' > "$ST/snapshot.json"
  touch -d '2026-01-01T00:00:00Z' "$ST/snapshot.json"
  CONVEYOR_NOW=1767229200 loop control resume >/dev/null || fail "control resume after signin pause failed"
  CONVEYOR_NOW=1767229200 loop control pause >/dev/null || fail "control pause after cleared signin failed"
  [ "$(jq -c '[.control.mode, .health.state, .health.reason]' "$ST/snapshot.json")" = '["pause","paused",null]' ] \
    || fail "control pause resurrected cleared signin reason: $(cat "$ST/snapshot.json")"
}

# Bug it catches: control resume failed or overwrote snapshot.json when snapshot.json was corrupt.
t_snapmodecorrupt() {
  setup '[]'
  jq -cn '{mode: "pause", pauseUntil: null, guard: 98, held: [7], order: [3], signin: null}' > "$ST/control.json"
  printf '{not json\n' > "$ST/snapshot.json"
  CONVEYOR_NOW=1767229200 loop control resume >/dev/null || fail "control resume failed with corrupt snapshot.json"
  [ "$(cat "$ST/snapshot.json")" = '{not json' ] || fail "control resume modified corrupt snapshot.json"
}

# Bug it catches: snapkeep() skipped snapmode "$n" under snapshot.json.pub.lock so a resume saved after snapbuild's
# final control read (assemble.py:179) and before the rename was overwritten with the stale paused mode, or control
# resume waited for/skipped patching while the build held snapshot.json.lock.
t_snapmodepublish() {
  local d=$T/$CASE evp at go sp
  setup '[]'
  jq -cn '{mode: "pause", pauseUntil: null, guard: 98, held: [7], order: [3], signin: null}' > "$ST/control.json"
  jq -cn '{control: {mode: "pause", pauseUntil: null, guard: 98, held: [7], order: [3], signin: null}, health: {state: "paused", reason: null, time: "2026-01-01T00:00:00Z", guard: null, diskFreeKb: 10000000}, cost: {todayExact: 0}}' > "$ST/snapshot.json"
  mkflock "$d/bin" && ev_open pubat && at=$evp && ev_pipe pubgo && go=$evp || fail "could not create publish race barriers"
  ( PATH=$d/bin:$PATH FLOCK_FD=7 FLOCK_AT=$at FLOCK_OF=$ST/snapshot.json.pub.lock FLOCK_GO=$go \
      loop snapshot --fresh > "$d/snap" 2> "$d/snap.err"
    rc=$?; echo "$rc" > "$d/snap.rc"; ev_signal pubat; exit "$rc" ) & sp=$!
  ev_wait pubat 50 || { printf 'go\n' 1<> "$go"; wait "$sp" 2>/dev/null || :; fail "snapshot did not reach pub.lock"; }
  [ ! -e "$d/snap.rc" ] || fail "snapshot ended early (exit $(cat "$d/snap.rc")): $(cat "$d/snap.err")"
  CONVEYOR_NOW=1767225600 loop control resume >/dev/null || { printf 'go\n' 1<> "$go"; wait "$sp" 2>/dev/null || :; fail "control resume failed during snapshot publish"; }
  [ "$(jq -c '[.control.mode, .health.state, .health.reason]' "$ST/snapshot.json")" = '["run","running",null]' ] \
    || { printf 'go\n' 1<> "$go"; wait "$sp" 2>/dev/null || :; fail "control resume did not patch snapshot.json while build held snapshot.json.lock: $(cat "$ST/snapshot.json")"; }
  printf 'go\n' 1<> "$go"
  wait "$sp" || fail "snapshot build failed: $(cat "$d/snap.err")"
  [ "$(jq -c '[.control.mode, .health.state, .health.reason]' "$ST/snapshot.json")" = '["run","running",null]' ] \
    || fail "snapkeep publish restored paused mode over resumed control.json: $(cat "$ST/snapshot.json")"
}
