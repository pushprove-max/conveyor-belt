#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Helpers of the kept snapshot's writer cases (snapshot.test.sh) and of other snapshot cases, which source this file.

# The writer cases build a snapshot, then run a reader, whose background writer (snapwriter) finds the kept
# snapshot due on the clock. writerkept <seconds>: marks the kept snapshot (a field kept, which no build writes), dates
# every file of the case and the state folder <seconds> ago and the GitHub answers' sum (KEPT.gh) now, as a build that
# ended now leaves them. writerend: runs the reader, waits for its writer to end (it dated KEPT.checked under the build
# lock and let go of the lock), and prints true when the kept snapshot is still the one marked: the writer built none.
# writersetup: the case's setup with one open issue: an empty issues list dates ISSUESREAD at each ask of GitHub, an
# input, so the writer would build every time.
writersetup() { setup "$(jq -cs . <(issue 1 2026-11-01 P2))"; }
writerkept() {
  local t
  jq -c '. + {kept: true}' "$ST/snapshot.json" > "$ST/snapshot.json.new" && mv -f "$ST/snapshot.json.new" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be marked"
  printf -v t '%(%Y%m%d%H%M.%S)T' $((EPOCHSECONDS - $1))
  find "$T/$CASE" "$ST" -exec touch -h -t "$t" {} + && touch "$ST/snapshot.json.gh" || fail "the case's files could not be dated $1 s ago"
  # The last writer's look: writerend waits for the next writer's.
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
  # wait: the writer runs in the background of the reader; its end is seen only from outside, as its lock let go.
  wait_until "[ -e '$ST/snapshot.json.checked' ] && flock -n '$ST/snapshot.json.lock' true" || fail "the writer did not end"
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
# snapwrote <what changed>: a plain read of the kept snapshot must start the writer, and the writer must build. The
# build's pause hook at its copy signals the event `built`; the build lock is then taken, so no writer outlives the case.
# The real reader and its writer, not a call of snapinputs or snapsame: only they show that the change is seen.
snapwrote() {
  local h=$T/$CASE/hook evp lk
  ev_pipe built && printf '#!/bin/sh\n[ "$1" = copied ] || exit 0\necho built > %q\n' "$evp" > "$h" && chmod +x "$h" || fail "the hook could not be written"
  CONVEYOR_SNAP_HOOK=$h loop snapshot > /dev/null || fail "the read after $1 exited non-zero"
  ev_wait built 30 || fail "the kept snapshot was not built again after $1"
  exec {lk}>>"$ST/snapshot.json.lock" && flock -w 120 "$lk"; exec {lk}>&-
}

# The feed asks once after the change. Its writer inherits fd 6, so EOF waits for publication without another read.
writerwaitcase() {
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  local k=$ST/snapshot.json got
  writerkept 10
  echo $((EPOCHSECONDS + 240)) > "$k.rest"
  touch "$T/$CASE/cards/late.answered" || fail "no answer during rest"
  sleep() {
    flock -n "$KEPT.lock" true && echo 0 > "$KEPT.rest" || return 1
    echo waited >&6
  }
  export -f sleep
  got=$(ZYG_LOOP='' CONVEYOR_GITHUB=$ST/snapgh loop snapshot 6>&1 > /dev/null)
  [ "$got" = waited ] && jq -e '.kept == null' "$k" > /dev/null || fail "one read during rest did not wait and rebuild: $got"

  # An answer after the rename but before the deadline was lost even when the feed read it immediately.
  local evp
  ev_open joining || fail "no writer barrier"
  export JOINING=$evp
  mv() {
    command mv "$@" || return 1
    # The runs flag moves after the snapshot and after the build closes its stderr pipe.
    [ -n "$fresh" ] && [ "${!#}" = "$KEPTRUNS" ] || return 0
    touch "$CARDS/during.answered" || return 1
    bash "$HERE/conveyor.sh" snapshot 7>&- 8>&- 9>&- > /dev/null || return 1
    read -r -t 30 _ <> "$JOINING"
  }
  flock() {
    if [ "${3:-}" = 8 ] && [ "$1" = -w ]; then echo joining > "$JOINING"; fi
    command flock "$@"
  }
  export -f mv flock
  got=$(ZYG_LOOP='' CONVEYOR_GITHUB=$ST/snapgh loop snapshot --fresh 6>&1 > /dev/null) || fail "fresh build did not meet the waiter"
  [ "$got" = waited ] && [ ! "$T/$CASE/cards/during.answered" -nt "$k" ] || fail "the read during publication lost the answer: $got"
}

writerclockrun() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_GITHUB=$ST/snapgh
    trap writerclock EXIT
    . "$SRC/conveyor.sh" snapshot --times > /dev/null ) 3>&1
}
# Use a virtual clock for slow and failed builds. Only the writer can show whether its lock spans the wait.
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
  sleep() {
    flock -n "$KEPT.lock" true || exit 1
    snapdue && exit 1
    # The build advanced its subshell's clock only. The parent sleeps from its own clock to the same deadline.
    EPOCHSECONDS=$((EPOCHSECONDS + $1))
    echo "wake $EPOCHSECONDS" >&3
  }
  snapwriter
  cat "$KEPT.rest" >&3
  # A failed long build must also rest, capped at five minutes.
  snapbuild() { EPOCHSECONDS=$((EPOCHSECONDS + 120)); return 1; }
  EPOCHSECONDS=2000
  snapwriter
  cat "$KEPT.rest" >&3
}
