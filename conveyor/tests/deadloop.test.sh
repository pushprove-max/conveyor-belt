#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 2710): a loop killed alone, as after an update, leaves loop.json naming it and its cards'
# processes holding its run lock. health, the snapshot the Foreman reads and run() read that as no loop
# (saysloop(), lib/paths.sh), and run() ends those processes before it takes the lock (runreap(), lib/machine.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A loop killed alone: a stand-in for it, run as `conveyor.sh serve` as the loop is, takes the run lock, writes
# loop.json as the loop does (pid and started first, jq -c), starts one card's process (a fork of it, so it holds the
# lock and runs `conveyor.sh serve` as a card's does; it waits on a fifo no one writes) and ends. Sets D (the gone
# loop's pid) and K (its card's process). K is not local: the EXIT trap reads it.
deadloop() {
  local f=$T/$CASE
  mkdir -p "$f/bin" && mkfifo "$f/hold" || fail "the case's folder was not made"
  # shellcheck disable=SC2016 # expanded by the stand-in
  printf '%s\n' '. "$DL_SRC/lib/portable.sh" || exit 1' 'exec 8>>"$DL_ST/cards.jsonl.run" && flock -n 8 || exit 1' \
    'jq -cn --argjson p "$$" --arg t "$(p_started $$)" '\''{pid: $p, started: $t, state: "running", reason: null}'\'' > "$DL_ST/loop.json" || exit 1' \
    '( read -r _ < "$DL_HOLD" ) & echo "$!" > "$DL_KID"' > "$f/bin/conveyor.sh" || fail "the loop's stand-in was not written"
  # loop: no loop runs here: the case's stand-in, run as `conveyor.sh serve` so its card's process has a loop's command line
  DL_SRC=$SRC DL_ST=$ST DL_HOLD=$f/hold DL_KID=$f/kid bash "$f/bin/conveyor.sh" serve & D=$!
  wait "$D" || fail "the loop's stand-in failed"
  K=$(cat "$f/kid") && [[ $K =~ ^[0-9]+$ ]] && kill -0 "$K" || fail "the stand-in's card process did not start"
  trap 'kill $K 2>/dev/null' EXIT
  ! flock -n "$ST/cards.jsonl.run" true || fail "the card process $K of the gone loop $D does not hold the run lock"
}
# What `foreman status` prints of the snapshot <file>.
deadloop_status() {
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $1" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1
}

# Done when 1 and 2. Bug it catches: health read the run lock alone, so the lock a gone loop's card process held read
# as a live loop (health "loop": true) while the snapshot, by loop.json, said none, and `run` refused with "a loop is
# already running here" while the card process went on with no loop over it. Both loop.json shapes of a gone loop are
# read: its pid gone, and its pid now a process started at another time.
t_deadloopreap() {
  local D out f=$T/$CASE
  setup '[]'; mkdir -p "$ST"
  deadloop
  cp "$ST/loop.json" "$f/gone.json" || fail "loop.json was not written"
  jq -cn --argjson p "$K" '{pid: $p, started: "Thu Jan  1 00:00:00 1970", state: "running", reason: null}' > "$ST/loop.json" || fail "loop.json could not be written"
  [ "$(loop health | jq -c .loop)" = false ] || fail "with loop.json naming pid $K, now a process started at another time, and the run lock held, health reads a loop running"
  cp "$f/gone.json" "$ST/loop.json" || fail "loop.json could not be put back"
  [ "$(loop health | jq -c .loop)" = false ] || fail "with loop.json naming the gone pid $D and its card process $K holding the run lock, health reads a loop running"
  loop snapshot --fresh > "$f/snap" 2> "$f/snap.err" || fail "the snapshot failed: $(cat "$f/snap.err")"
  [ "$(jq -c .health.loop "$f/snap")" = false ] || fail "the snapshot reads a loop running under the gone loop $D: $(jq -c .health.loop "$f/snap")"
  out=$(deadloop_status "$f/snap")
  grep -qF 'no loop is running' <<<"$out" || fail "foreman status does not say no loop is running, as health does: $out"
  # loop: the run lock's take and the end of the gone loop's processes are in run()'s own start, before any turn
  out=$(loop run 2>&1) || fail "run refused with the gone loop $D's card process $K holding the run lock: $out"
  grep -qF "its cards' processes ($K) still held its run lock: they are ended" <<<"$out" || fail "run did not say it ended the gone loop's card process $K: $out"
  ! kill -0 "$K" 2>/dev/null || fail "the gone loop's card process $K still runs after the next loop's start"
  trap - EXIT
}

# What must stay true: a loop that has just taken the run lock, and not yet written loop.json, is never taken for one a
# gone loop left (runreap() runs under the start lock, which a loop holds from before the lock to its loop.json). The
# other writer is a second `run`. Both are real runs, with loop.json naming the gone loop D. A ps stub first on their
# PATH holds the first run (A) at its own start time's read (p_started $$), the last step before its sayself() writes
# loop.json, once it has the run lock (after it ends D's card process K); a flock stub says whether the second run (B)
# finds the start lock held as it asks for it; A is then let go. Bug it catches: a run that lets go of its start lock
# before sayself(): B finds the start lock free, takes loop.json's gone loop for A's, and ends A.
t_deadloopstart() {
  local D ap arc rp f=$T/$CASE b word fl ps
  setup '[]'; mkdir -p "$ST"
  deadloop
  b=$f/fbin; fl=$(command -v flock) && ps=$(command -v ps) || fail "flock or ps is not on PATH"
  mkdir -p "$b" && mkfifo "$f/paused" "$f/start" "$f/go" && : > "$f/pause" || fail "the case's fifos were not made"
  # shellcheck disable=SC2016 # expanded by the stubs
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "$1 $2 $3" = "-o lstart= -p" ] && [ -e "$DLF/pause" ]; then' \
    '  q=$PPID; while [ "${q:-0}" -gt 1 ] && [ "$q" != "$4" ]; do q=$("$DLF_PS" -o ppid= -p "$q" | tr -d " "); done' \
    '  [ "$q" != "$4" ] || ! rm "$DLF/pause" 2>/dev/null || { echo > "$DLF/paused"; read -r _ < "$DLF/go"; }' \
    'fi' 'exec "$DLF_PS" "$@"' > "$b/ps" && chmod +x "$b/ps" || fail "the ps stub was not written"
  # shellcheck disable=SC2016 # expanded by the stubs
  printf '%s\n' '#!/usr/bin/env bash' 'fd=${!#}' \
    'if [ "$*" = "-w 30 $fd" ] && [ "/dev/fd/$fd" -ef "$DLF_ST/cards.jsonl.runstart" ] && rm "$DLF/ask" 2>/dev/null; then' \
    '  if "$DLF_FLOCK" -n "$fd"; then echo free > "$DLF/start"; exit 0; fi; echo held > "$DLF/start"' \
    'fi' 'exec "$DLF_FLOCK" "$@"' > "$b/flock" && chmod +x "$b/flock" || fail "the flock stub was not written"
  # loop: the start lock's hold is in run()'s own start, from before the run lock to sayself(), which no direct call reaches
  PATH=$b:$PATH DLF=$f DLF_ST=$ST DLF_FLOCK=$fl DLF_PS=$ps loop run > "$f/a.out" 2>&1 & ap=$!
  timeout "$(loadlimit 60)" bash -c 'read -r _ < "$1"' _ "$f/paused" || fail "the first run was not held with the run lock taken: $(cat "$f/a.out")"
  : > "$f/ask" || fail "the stub's ask flag was not made"
  # loop: as above, for the second run's ask for the start lock
  PATH=$b:$PATH DLF=$f DLF_ST=$ST DLF_FLOCK=$fl DLF_PS=$ps loop run > "$f/b.out" 2>&1 & rp=$!
  word=$(timeout "$(loadlimit 60)" bash -c 'read -r w < "$1" && echo "$w"' _ "$f/start")
  timeout "$(loadlimit 10)" bash -c 'echo > "$1"' _ "$f/go"
  wait "$ap"; arc=$?; wait "$rp"
  [ "$word" = held ] || fail "the second run found the start lock ${word:-not asked for} while the first run held the run lock and had not written loop.json: $(cat "$f/b.out")"
  ! grep -qF 'still held its run lock' "$f/b.out" || fail "the second run ended the first, a loop that had just taken the run lock: $(cat "$f/b.out")"
  [ "$arc" = 0 ] || fail "the first run ended with $arc: $(cat "$f/a.out")"
  trap - EXIT
}
