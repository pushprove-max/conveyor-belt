#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the snapshot's read of the archive files (rowsio.archived(), pylib/snapshot) when the real writers of
# the archive act between its copy of the card records and that read.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # qrec()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapwriter.sh" # daymid()

# Only the history command joins the component the snapshot writes for the Board.
t_snaphistoryrest() {
  setup '[]'
  echo '{"card":"c1","id":"hidden","time":"2000-01-01T00:00:00Z","finding":"old"}' > "$ST/declined.jsonl"
  loop history > "$T/$CASE/history" && jq -e '.declinedRest | type == "string"' "$ST/history.json" >/dev/null &&
    jq -e '[.declinedRest[].id] == ["hidden"]' "$T/$CASE/history" >/dev/null \
    || fail "history did not return the snapshot's full declined list"
}

# Bug it catches (review E1, and E2 of its follow-up): after the snapshot's copy, the archive run moved landed card
# c0-6's lines into this month's archive file, and `conveyor.sh check` wrote that file whole (a new inode) with c0-6's
# set-aside record put back among them (qarchput(), lib/qsplit.sh). The snapshot read the new file whole, so c0-6 came
# from the archive and from the copy's live records, and the put-back line alone made a second row: an open c0-6 on
# the belt. What must stay true: each card is one row, as the copy holds it: c0-6 stays landed, and no filter of the
# rewritten file drops it (the archive file also holds c0-1, archived before the copy, so the copy notes its size and
# inode). The real writers act at the weak point: the real
# snapshot is held at its pause point copied
# (CONVEYOR_SNAP_HOOK: no other way holds it between its copy and its archive read) while the real archive run and the
# real check run.
t_snaparchrewrite() {
  local f=$T/$CASE sp r1 r5 r6 tm a evp
  local -x TZ
  export CONVEYOR_STDB_DIRECT=1 # the archive run and the check read state.db on disk, as the held snapshot does
  setup '[]'
  # c0-1 and c0-6 land a minute before the case: the snapshot's landed list keeps the newest landings, and the archive
  # run with ARCHIVE_DAYS=0 moves a landed, pushed card whose last line is older than now, into the archive file of
  # that line's month ($a), the file c0-1 is in. Bug it catches (self-heal): the landed list keeps only the landings of
  # the snapshot's local day, so run in the first minute after local midnight, or across it, the case failed with the
  # code right. In a TZ where now is noon, a minute ago and the snapshot share one local day.
  TZ=$(daymid)
  tm=$(jq -nr 'now - 60 | floor | todate'); a=$ST/archive/cards-${tm:0:7}.jsonl.gz
  r5=$(qrec 5); r6=$(qrec 6)
  printf '%s\n' "${r6/T06/T04}" "$r5" "$(jq -c --arg t "$tm" '.time = $t | .step = "landed" | .sha = ("d" * 40) | .product = true' <<<"$r6")" \
    "$(jq -c --arg t "$tm" '.time = $t | .step = "pushed"' <<<"$r6")" "$(jq -c --arg t "$tm" '.time = $t | .step = "issue"' <<<"$r6")" > "$ST/cards.jsonl"
  r1=$(qrec 1 | jq -c --arg t "$tm" '.time = $t')
  mkdir -p "$ST/archive" && printf '%s\n' "$r1" "$(jq -c '.step = "landed" | .sha = ("c" * 40) | .product = true' <<<"$r1")" \
    | gzip -c > "$a" || fail "the archive file of c0-1 was not written"
  # The event snapat: the hook signals it at the copy, and the snapshot's shell when the snapshot ends, so a snapshot
  # that ends before its copy fails the case at once. The pipe is made first, so the hook's write finds a pipe.
  # Bug it catches (self-heal): the case polled a file the hook wrote at its copy, 0.1 s a check. The hook now writes
  # no file, and only an ended snapshot writes snap.rc, so a poll restored in place of ev_wait finds nothing while the
  # hook holds the copy, and fails at its ceiling.
  mkfifo "$f/go" && ev_pipe snapat || fail "the case's fifos were not made"
  printf '#!/bin/sh\n[ "$1" != copied ] || { echo copied > %q; read -r _ < %q; }\n' "$evp" "$f/go" > "$f/hook" && chmod +x "$f/hook" \
    || fail "the case's hook was not written"
  ( CONVEYOR_SNAP_HOOK=$f/hook loop snapshot --fresh > "$f/snap" 2> "$f/snap.err"; rc=$?; echo "$rc" > "$f/snap.rc"; ev_signal snapat; exit "$rc" ) & sp=$!
  ev_wait snapat 50 || fail "the snapshot neither reached its copy nor ended"
  [ ! -e "$f/snap.rc" ] || fail "the snapshot ended (exit $(cat "$f/snap.rc")) before its copy: $(cat "$f/snap.err")"
  jq -cn --arg r "${r6/picked/deps}" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  fx_in 'ARCHIVE_DAYS=0; rm -f "$ARCHLAST"; archiverun'
  grep -qF '"card":"c0-6"' "$ST/cards.jsonl" && { : > "$f/go"; wait "$sp"; fail "the archive run did not move c0-6 (exit $RC): $(cat "$f/run.out")"; }
  loop check > "$f/check.out" 2>&1
  grep -qF '"card":"c0-6","issue":6,"step":"deps"' <<<"$(gzip -dc "$a")" \
    || { : > "$f/go"; wait "$sp"; fail "the check did not put c0-6's record back in the archive file: $(cat "$f/check.out")"; }
  : > "$f/go"; wait "$sp" || fail "the snapshot failed: $(cat "$f/snap.err")"
  [ "$(jq -c '[.belt[].card]' "$f/snap")" = '["c0-5"]' ] \
    || fail "the snapshot read after the archive run and the check's rewrite of the archive file has a belt of $(jq -c '[.belt[] | [.card, .step]]' "$f/snap"), not c0-5 alone"
  # c0-6, moved after the copy, stays one landed row; c0-1, archived before the copy, is read once from the archive.
  [ "$(jq -c '[.landed[].card] | sort' "$f/snap")" = '["c0-1","c0-6"]' ] \
    || fail "the snapshot's landed cards are $(jq -c '[.landed[].card]' "$f/snap"), not c0-1 and c0-6 once each"
}
