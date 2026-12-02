#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a snapshot build that fails is recorded (snapfailed(), commands/snapshot.sh), and `foreman status`
# says so while it stands.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (#2609): every snapshot build failed for an hour (jq: Argument list too long), and the Board and `foreman status`
# showed the last good snapshot, which said the belt was paused, with no reason. Here the snapshot's main jq run fails
# while a flag file is there: the failure must be recorded with the last good snapshot's time and the error's first
# line, the kept snapshot a reader gets must carry it (snapshotFailed), `foreman status` must say it, and a build kept
# again must clear it. The whole snapshot command runs (a fresh build, then a reader): the failure is caught where the
# build's stderr goes, in snapkeep, which no direct call of snapshot() passes through.
t_snapfail() {
  local bin=$T/$CASE/bin flag=$T/$CASE/fail real out at rec lk snap=$T/$CASE/snap.json st
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST" "$bin"; real=$(type -P jq) || fail "no jq on PATH"
  # A jq on PATH that, while the flag is there, fails on the snapshot's main program (-f <scratch>/snapshot.jq) as
  # exec failed in #2609, after a blank line and before a second line the record must both leave out (a flag that is
  # not empty: with no message); else the real jq.
  printf '%s\n' '#!/usr/bin/env bash' "flag=$(printf '%q' "$flag") real=$(printf '%q' "$real")" \
    'if [ -e "$flag" ]; then for a in "$@"; do [[ $a != */snapshot.jq ]] || { [ -s "$flag" ] || printf "%s\n" "" "/usr/bin/jq: Argument list too long" "second line" >&2; exit 126; }; done; fi
    exec "$real" "$@"' > "$bin/jq" && chmod +x "$bin/jq" || fail "the jq shim was not made"
  landed 1 >> "$ST/cards.jsonl" || fail "the card record was not written"
  out=$(PATH=$bin:$PATH loop snapshot --fresh) || fail "the first snapshot, with no flag, failed"
  at=$(jq -r .snapshotAt <<<"$out") && [[ $at == 20*Z ]] || fail "the first snapshot has no snapshotAt: ${out:0:200}"
  [ ! -e "$ST/snapshot.json.failed" ] || fail "a snapshot that was made left a failure record: $(cat "$ST/snapshot.json.failed")"
  # The rows' summary gone, the failing build first says it is made from the whole card records: a notice, which
  # reaches the caller's stderr and is never recorded as the error (it was the record's line while notices went to
  # the same stderr as the build's errors).
  : > "$flag"; rm -f "$ST/cards.jsonl.rows"
  PATH=$bin:$PATH loop snapshot --fresh > /dev/null 2> "$T/$CASE/err" && fail "the snapshot with its main jq failing exited 0"
  grep -qF 'Argument list too long' "$T/$CASE/err" || fail "the failed build's error no longer reaches the caller's stderr: $(head -c 300 "$T/$CASE/err")"
  grep -qF 'made from the whole card records' "$T/$CASE/err" || fail "the build's notice did not reach the caller's stderr: $(head -c 300 "$T/$CASE/err")"
  rec=$(jq -c . "$ST/snapshot.json.failed" 2>&1) || fail "the failed build left no failure record: $rec"
  [ "$rec" = "$(jq -cn --arg s "$at" '{since: $s, error: "/usr/bin/jq: Argument list too long"}')" ] \
    || fail "the failure record does not name the last good snapshot's time ($at) and the error's first line: $rec"
  # The kept snapshot as a reader gets it (its lock held: no writer replaces it while it is read).
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  PATH=$bin:$PATH loop snapshot > "$snap" 2> "$T/$CASE/err"; st=$?
  exec {lk}>&-
  [ "$st" = 0 ] || fail "the reader exited $st: $(head -c 300 "$T/$CASE/err")"
  [ "$(jq -c .snapshotFailed "$snap")" = "$rec" ] || fail "the reader's snapshot does not carry the failure: $(jq -c .snapshotFailed "$snap")"
  [ "$(jq -r .snapshotAt "$snap")" = "$at" ] || fail "the reader's snapshot is not the last good one ($at): $(jq -r .snapshotAt "$snap")"
  local said="the snapshot could not be made since $at: /usr/bin/jq: Argument list too long"
  fstatus "$snap"; grep -qxF "$said" <<<"$out" || fail "foreman status (on the reader's snapshot) does not say \"$said\": $out"
  # A build kept again clears it.
  rm -f "$flag"
  out=$(PATH=$bin:$PATH loop snapshot --fresh) || fail "the snapshot with the flag gone failed"
  [ "$(jq -c .snapshotFailed <<<"$out")" = null ] || fail "the snapshot made again still carries the failure: $(jq -c .snapshotFailed <<<"$out")"
  [ ! -e "$ST/snapshot.json.failed" ] || fail "the snapshot made again left the failure record: $(cat "$ST/snapshot.json.failed")"
  printf '%s\n' "$out" > "$snap"; fstatus "$snap"
  [[ $out != *'could not be made'* ]] || fail "foreman status still says the snapshot could not be made once one was: $out"
  # Odd data: a build that fails with no message and no kept snapshot before it is recorded with since null and the
  # exit status; a record not in the shape a failed build writes is refused, with its file and line, and left out.
  echo quiet > "$flag"; rm -f "$ST/snapshot.json"
  PATH=$bin:$PATH loop snapshot --fresh > /dev/null 2>&1 && fail "the snapshot with its main jq failing with no message exited 0"
  rec=$(jq -c . "$ST/snapshot.json.failed" 2>&1)
  [ "$rec" = '{"since":null,"error":"the snapshot build exited 1 with no error message"}' ] \
    || fail "a failure with no message and no kept snapshot is not recorded with since null and the exit status: $rec"
  rm -f "$flag"; PATH=$bin:$PATH loop snapshot --fresh > /dev/null 2>&1 || fail "the snapshot with the flag gone failed"
  echo '{"since":null,"error":"x","more":1}' > "$ST/snapshot.json.failed"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  PATH=$bin:$PATH loop snapshot > "$snap" 2> "$T/$CASE/err"; st=$?
  exec {lk}>&-
  [ "$st" = 0 ] && [ "$(jq -c .snapshotFailed "$snap")" = null ] || fail "a failure record of another shape reached the reader's snapshot (exit $st): $(jq -c .snapshotFailed "$snap")"
  grep -qF "$ST/snapshot.json.failed line 1 is not" "$T/$CASE/err" || fail "the refused failure record is not named with its line on stderr: $(head -c 300 "$T/$CASE/err")"
}
# fstatus <snapshot file>: `foreman status` (watch-conveyor.sh --status) of one record whose snapshot is that file; its
# output in out.
fstatus() {
  local c=$T/$CASE/fconfig
  mkdir -p "$c/conveyor" && jq -n --arg s "$T/$CASE/fstate" --arg m "$R" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$c/conveyor/host.json" \
    || fail "the Foreman's host file was not made"
  out=$(XDG_CONFIG_HOME=$c CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $(printf '%q' "$1")" CONVEYOR_MAIN=$R \
    bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1) || fail "foreman status failed: $out"
}
