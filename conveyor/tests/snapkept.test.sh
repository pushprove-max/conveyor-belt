#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the kept snapshot (commands/snapshot.sh): readers print it at once, one writer rebuilds it, and the
# rebuild reads only the record lines past the kept summaries (#398).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The fixture (snapkept_setup, snapkept_line, snapkept_new, snapkept_quiet), the build's pause hook (snapkept_hook),
# the writers' pipes (snapkept_pipe, snapkept_ended), the held stub (snapkept_hold), the waits on the kept snapshot
# (snapkept_building, snapkept_built, snapkept_ino), snapkept_says and snapkept_board are in helpers/snapkept.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapkept.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# Bug: every reader (the Board, /units, each watcher) built its own snapshot, a minute of jq on a long history, and
# gave up waiting before it ended. With a kept snapshot whose inputs did not change, the reader prints it, with its
# age first, and neither it nor the writer it starts builds one (the hook notes each build at its pause point copied).
# Every case of this file runs by snapboth and snaploop (helpers/snapboth.sh): each run builds the kept snapshot
# (snapkept_setup) and reads and rebuilds it.
t_snapkeptread() { snapboth snapkeptreadcase; }
snapkeptreadcase() {
  local log=$T/$CASE/builds out at
  snapkept_setup; snapkept_quiet 20; snapkept_hook "echo build >> '$log'"; snapkept_pipe writers
  # The project's .conveyor folder is an input too (snapinputs): dated as the rest, so no writer is due.
  touch -t 200001010000 "$R/.conveyor" || fail "the project's .conveyor folder could not be dated"
  out=$(CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot < /dev/null 7> "$T/$CASE/writers.pipe") || fail "the reader exited non-zero"
  snapkept_ended writers
  [ ! -s "$log" ] || fail "the reader or its writer built a snapshot $(wc -l < "$log") times while the kept one was current"
  printf -v at '%(%s)T' -1
  jq -e --argjson now "$at" '.snapshotAge >= 20 and .snapshotAge <= 25 and (.snapshotAt | fromdate) >= $now - .snapshotAge - 1' <<<"$out" > /dev/null \
    || fail "the reader did not say the kept snapshot's age (20 s): $(jq -c '{snapshotAt, snapshotAge}' <<<"$out" 2>&1)"
  [ "$(jq -cS 'del(.snapshotAt, .snapshotAge, .recordsNewer, .controlNewer)' <<<"$out")" = "$(jq -cS . "$ST/snapshot.json")" ] || fail "the reader did not print the kept snapshot"
  [ "$(jq .recordsNewer <<<"$out")" = false ] || fail "the reader said the records changed after the kept snapshot, and none did: $(jq .recordsNewer <<<"$out")"
}

# Bug: readers that found the snapshot out of date each built one, so 12 to 35 builds ran at once. Two readers at once
# after a new record line start one build between them (the hook counts the builds: each runs its pause point copied
# once), and the kept snapshot then shows the new card. Bug: each of their writers asked GitHub for that one build
# before either took the lock: the issue list is asked once between them too (the gh stub counts the asks).
t_snapkeptonce() { snapboth snapkeptoncecase; }
snapkeptoncecase() {
  local log=$T/$CASE/builds w
  snapkept_setup; snapkept_quiet 1; snapkept_new; snapkept_pipe wa; snapkept_pipe wb
  # The stub GitHub holds the first ask until the other reader's writer ended, so the two writers overlap; a later ask
  # is counted and goes on.
  snapkept_hook "echo build >> '$log'"; echo "echo ask >> '$T/$CASE/asks'; $(snapkept_hold ask)" > "$STUB/list-cmd"
  CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot > "$T/$CASE/a" 7> "$T/$CASE/wa.pipe" & CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot > "$T/$CASE/b" 7> "$T/$CASE/wb.pipe"; wait
  jq -e .belt "$T/$CASE/a" > /dev/null && jq -e .belt "$T/$CASE/b" > /dev/null || fail "a reader printed no snapshot"
  ev_wait ask_held || fail "no writer of the two readers asked GitHub for the issues"
  # Bug: the held ask was let go at once, and a second writer that ran only after the first one built found the
  # snapshot current and asked nothing: one ask passed with writers that each ask. The held writer cannot end, so the
  # first of the two to end is the other one: it found the ask under way, or asked too and built, while this was held.
  { cat <&"${SNAPKEPT_END[wa]}" & cat <&"${SNAPKEPT_END[wb]}" & wait -n; ev_signal one_ended; } > /dev/null & w=$!
  ev_wait one_ended || { kill "$w"; fail "neither reader's writer ended while the first ask was held"; }
  # A second writer, had it built, has built or noted its build once every writer ended.
  ev_signal ask_go; snapkept_ended wa; snapkept_built wb; wait "$w"
  [ "$(wc -l < "$log")" = 1 ] || fail "two readers at once ran $(wc -l < "$log") builds, not one"
  [ "$(wc -l < "$T/$CASE/asks")" = 1 ] || fail "two readers at once asked GitHub for the issues $(wc -l < "$T/$CASE/asks") times, not once"
}

# A --fresh call (out0) whose build is held (the hook, at its pause point copied) until the case signals build_go,
# after it read the records, and then a new card (c9) in the records: a call that asks now needs a build that begins
# after its ask to show it. Only the first build is held. The builds are noted in builds, one line each.
snapkept_held() {
  local g=$T/$CASE/github
  snapkept_setup; mkdir -p "$g" && loop github "$g" || fail "the stream's GitHub folder could not be filled"
  snapkept_hook "echo build >> '$T/$CASE/builds'; $(snapkept_hold build)"
  # The real command: the bug is between calls of it while one holds the lock; a function call cannot hold a build
  # open in a second process.
  CONVEYOR_GITHUB=$g CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot --fresh > "$T/$CASE/out0" &
  ev_wait build_held || fail "the held call's build did not begin"
  snapkept_new
}
snapkept_fresh() { CONVEYOR_GITHUB=$T/$CASE/github CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot --fresh > "$T/$CASE/out$1"; }
# c9 on the belt of the build the call printed: a card the reader adds from the records (fromRecords: c9's line came
# after that build counted the records) is left out, as it shows c9 whichever build was printed.
snapkept_c9() { jq -e '.belt | map(select(.fromRecords != true) | .card) | index("c9")' "$T/$CASE/out$1" > /dev/null; }

# Bug (#1101): under five starting cards, six `snapshot --fresh` calls ran at once and none replaced the snapshot.
# Bug: a call that came while a build ran printed that build, which read the records before the caller's change
# (/units then waited for its next change with the old belt). Six calls at once while a build runs start one build
# between them after it, and each prints the new card; the held build, from before the card, shows it not.
t_snapkeptfresh() { snapboth snapkeptfreshcase; }
snapkeptfreshcase() {
  local i
  snapkept_held
  for i in 1 2 3 4 5 6; do snapkept_fresh "$i" & done
  # wait: the bug is six processes asking at once while a build runs; only their live markers show each asked before
  # the held build ends, so the case polls for them rather than calling a function
  wait_until "m=('$ST'/snapshot.json.*.asked); [ \${#m[@]} -ge 7 ]" || fail "the six calls did not all ask"
  ev_signal build_go; wait
  [ "$(wc -l < "$T/$CASE/builds")" = 2 ] || fail "six fresh calls at once while a build ran ran $(($(wc -l < "$T/$CASE/builds") - 1)) builds, not one"
  ! snapkept_c9 0 || fail "the held build read the records after the new card: the case shows nothing"
  for i in 1 2 3 4 5 6; do
    snapkept_c9 "$i" || fail "fresh call $i printed a snapshot without the card added before it asked: $(head -c 300 "$T/$CASE/out$i")"
  done
}

# Bug: a build removes the asked marker of a pid it cannot signal (gone, or another user's), and a waiting call whose
# marker was gone took any kept snapshot as begun after its ask (test -nt with no second file): it printed the held
# build, from before its change. With its marker removed as it waits, the call builds its own.
t_snapkeptgone() { snapboth snapkeptgonecase; }
snapkeptgonecase() {
  local held m
  snapkept_held; held=$(echo "$ST"/snapshot.json.*.asked)
  # wait: the bug is a running call whose marker is removed while it waits on the lock; a direct call cannot be
  # paused there, so the case polls until the live call wrote its marker
  snapkept_fresh 1 & wait_until "m=('$ST'/snapshot.json.*.asked); [ \${#m[@]} -ge 2 ]" || fail "the call did not ask"
  for m in "$ST"/snapshot.json.*.asked; do [ "$m" = "$held" ] || rm -f -- "$m"; done
  ev_signal build_go; wait
  snapkept_c9 1 || fail "the call whose marker was removed printed a snapshot without the card added before it asked: $(head -c 300 "$T/$CASE/out1")"
}

# Bug (#1101): a --fresh call killed at its caller's time limit left its <pid>.asked marker in the state folder, and
# nothing removed it (25 of them, 24 of gone processes). The next build removes the marker of a pid that is gone and
# keeps the one of a call still running (here this shell).
t_snapkeptasked() { snapboth snapkeptaskedcase; }
snapkeptaskedcase() {
  local gone
  snapkept_setup
  sh -c 'exit 0' & gone=$!; wait "$gone"
  : > "$ST/snapshot.json.$gone.asked" && : > "$ST/snapshot.json.$$.asked" || fail "the markers could not be written"
  snaploop snapshot --fresh | jq -e .belt > /dev/null || fail "the fresh snapshot printed no snapshot"
  [ ! -e "$ST/snapshot.json.$gone.asked" ] || fail "the build left the asked marker of the gone pid $gone"
  [ -e "$ST/snapshot.json.$$.asked" ] || fail "the build removed the asked marker of a call still running"
}

# Bug: a build with no `watch` feed read GitHub from a folder it set as GITHUB, so reading() took it for the feed's
# build and asked no Claude usage reading: with a guard set and no reading yet, the snapshot said the reading was
# missing and the loop running while the account was over the guard.
t_snapkeptguard() { snapboth snapkeptguardcase; }
snapkeptguardcase() {
  local out
  snapkept_setup; tune '.tunables.limitTtl = 0'; loop control guard 50 > /dev/null || fail "the guard could not be set"
  out=$(CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":60}}"' snaploop snapshot --fresh) || fail "the fresh snapshot exited non-zero"
  [ "$(jq -c '.health | [.state, .guard.reading, .guard.missing]' <<<"$out")" = '["paused by guard",60,false]' ] \
    || fail "the fresh snapshot did not ask the usage reading: $(jq -c '.health | {state, guard}' <<<"$out")"
}

# Bug: a writer that wrote the new snapshot over the kept one left a reader half a file while it built. Here the build
# is held (the hook waits for build_go at its pause point copied): while it runs, the kept file is the old one, whole,
# and the new one is renamed into its place (a new inode), not written into it. And the reader that started the writer ends at once, its
# output read to its end (as watch.py reads it): a writer that kept one of its descriptors open (the engine's stderr
# copy, LOGFD) held that read until the build ended.
t_snapkeptrename() { snapboth snapkeptrenamecase; }
snapkeptrenamecase() {
  local ino t0 out
  snapkept_setup; snapkept_quiet 1; snapkept_new; snapkept_pipe writers
  ino=$(snapkept_ino); snapkept_hook "$(snapkept_hold build)"
  t0=${EPOCHREALTIME/[.,]/}
  out=$(CONVEYOR_SNAP_HOOK=$T/$CASE/hook snaploop snapshot 2>&1 7> "$T/$CASE/writers.pipe") && jq -e .belt <<<"$out" > /dev/null || fail "the reader printed no snapshot: ${out:0:300}"
  t0=$(( (${EPOCHREALTIME/[.,]/} - t0) / 1000 ))
  lim=$(loadlimit 2000 3000) # under 3 s: the build is held until the case lets it go
  [ "$t0" -lt "$lim" ] || fail "the reader's output ended ${t0} ms after it began: it waited for the writer's build (limit $lim ms: 2000 ms times the load factor $CASE_LOAD)"
  # Bug (#1032): the old snapshot, its belt without c9, did not say the records changed after it, so the Foreman's
  # watcher took its empty belt for an idle Conveyor while c9 was in flight. (c9 joins the reader's belt from the
  # records, fromRecords, as a card picked since: the old snapshot's own belt is the rest.)
  jq -e '.recordsNewer == true and (.belt | map(select(.fromRecords != true) | .card) | index("c9") | not)' <<<"$out" > /dev/null \
    || fail "the old snapshot did not say the records changed after it: $(jq -c '{recordsNewer, belt: [.belt[] | [.card, .fromRecords]]}' <<<"$out")"
  ev_wait build_held && snapkept_building || fail "no writer was building after the reader"
  jq -e '.belt | map(.card) | index("c9") | not' "$ST/snapshot.json" > /dev/null || fail "while the writer built, the kept file was not the old snapshot whole"
  snaploop snapshot 7> "$T/$CASE/writers.pipe" | jq -e .belt > /dev/null || fail "while the writer built, a reader did not print a whole snapshot"
  ev_signal build_go; snapkept_built writers
  [ "$(snapkept_ino)" != "$ino" ] || fail "the writer wrote into the kept file, not a new one renamed into its place"
  out=$(snaploop snapshot) && jq -e '.recordsNewer == false and (.belt | map(.card) | index("c9"))' <<<"$out" > /dev/null \
    || fail "the new snapshot, with c9 on its belt, still said the records changed after it: $(jq -c '{recordsNewer, belt: [.belt[].card]}' <<<"$out")"
}

# Bug: the rebuild ran jq on every line of the card records (the pick order, the Declined part: 54 s of a minute's
# build). After one new record line, the rebuild makes only the new card's row from the records, and takes each other
# card's row from the rows kept beside them (cards.jsonl.rows, snaprows()). The build's pause hook at rows
# (CONVEYOR_SNAP_HOOK, snaphook(), lib/views.sh), just before the rows are made, gives c2's kept row a title no record
# line has: the rebuild shows that title, and the new card (snapboth, helpers/snapboth.sh).
t_snapkeptlines() { snapboth snapkeptlinescase; }
snapkeptlinescase() {
  local out hook=$T/$CASE/hook
  snapkept_setup; snapkept_new
  # shellcheck disable=SC2016 # the hook's own variables
  printf '#!/bin/sh\n[ "$1" = rows ] || exit 0\nawk %q %q > %q && mv -f %q %q\n' \
    'BEGIN { FS = OFS = "\t" } $1 == "\"c2\"" { sub(/"title":"two"/, "\"title\":\"kept two\"", $2) } { print }' \
    "$ST/cards.jsonl.rows" "$T/$CASE/rows.new" "$T/$CASE/rows.new" "$ST/cards.jsonl.rows" > "$hook" && chmod +x "$hook" \
    || fail "the hook could not be written"
  grep -q '^"c2"	.*"title":"two"' "$ST/cards.jsonl.rows" || fail "the kept rows have no row of c2 titled two: $(cut -c1-200 "$ST/cards.jsonl.rows")"
  out=$(CONVEYOR_SNAP_HOOK=$hook snapfresh < /dev/null) || fail "the rebuild exited non-zero"
  jq -e '.belt | map(.card) | index("c9")' <<<"$out" > /dev/null || fail "the rebuild does not show the new card: $(jq -c '[.belt[].card]' <<<"$out")"
  [ "$(jq -r '.belt[] | select(.card == "c2") | .title' <<<"$out")" = "kept two" ] \
    || fail "the rebuild made c2's row again from the records before the new line, not from the kept rows: $(jq -c '[.belt[] | {card, title}]' <<<"$out")"
}

# Bug: a writer with no `watch` feed (a Foreman watcher's plain `snapshot`) asked GitHub while it held the lock, so
# the stream's writer (its own GitHub folder) found the lock held and ended: the Board got no new snapshot until GitHub
# answered. Here GitHub holds its list of the issues until the case lets it go: while the plain writer waits on it,
# the lock is free, and the stream's writer puts the new card in place before GitHub answers.
t_snapkeptgithub() { snapboth snapkeptgithubcase; }
snapkeptgithubcase() {
  local g=$T/$CASE/github
  snapkept_setup; mkdir -p "$g" && loop github "$g" || fail "the stream's GitHub folder could not be filled"
  snapkept_quiet 10; snapkept_new; snapkept_pipe plain; snapkept_pipe stream
  echo "$(snapkept_hold gh); touch \"\$STUB/answered\"" > "$STUB/list-cmd"
  snaploop snapshot > /dev/null 7> "$T/$CASE/plain.pipe" || fail "the plain reader exited non-zero"
  ev_wait gh_held || fail "the plain reader's writer did not ask GitHub"
  flock -n "$ST/snapshot.json.lock" true || fail "the plain writer held the lock while it asked GitHub"
  CONVEYOR_GITHUB=$g snaploop snapshot > /dev/null 7> "$T/$CASE/stream.pipe" || fail "the stream's reader exited non-zero"
  snapkept_built stream
  [ ! -e "$STUB/answered" ] || fail "the stream's writer put no snapshot in place before GitHub answered the plain writer"
  # The plain writer ends within the case: it finds the kept snapshot up to date once GitHub answers.
  ev_signal gh_go; snapkept_built plain
}

# Bug (#468): a snapshot with no `watch` feed asked GitHub whether gh is signed in, but not whether GitHub answers, so
# its health said ghReached false with gh auth status succeeding. The stub's gh is signed in and answers; then its gh
# auth status times out ($STUB/unreached): signed in, not reached.
t_snapkeptreach() { snapboth snapkeptreachcase; }
snapkeptreachcase() {
  setup "[$(issue 1 2026-11-01)]"; mkdir -p "$ST"
  [ "$(snaploop snapshot --fresh | jq -c '.health | [.gh, .ghReached]')" = '[true,true]' ] || fail "a signed-in gh that GitHub answers is not reached: $(ls "$ST/snapgh")"
  : > "$STUB/unreached"
  [ "$(snaploop snapshot --fresh | jq -c '.health | [.gh, .ghReached]')" = '[true,false]' ] || fail "a gh auth status that timed out reads as GitHub reached"
  # Bug (#490): a snapshot's gh false came with no reason. Its own GitHub folder keeps why (ghwhy): here a timed-out gh auth token. Bug: pylib.snapshot kept ghwhy's newline.
  : > "$STUB/token-timeout"
  [ "$(snaploop snapshot --fresh | jq -c '.health | [.gh, .ghWhy]')" = '[false,"gh auth token timed out after 20 s"]' ] || fail "the snapshot does not give why gh is signed out: $(cat "$ST/snapgh/ghwhy")"
}

# Bug (#1101): while a new build took minutes, the reader printed the old snapshot alone, so the Board and the
# Foreman's status showed nothing blocked and nothing building while cards blocked and built. The kept snapshot here
# holds c2, c4 and c5 blocked; since it was made c2 landed, c4 was retried (its lines are gone) and the main-red card
# c3 blocked, and loop.json counts 2 building. The reader's recordsNow, from the records and loop.json, holds c5 and
# c3 (by its name), and the loop's count while its process lives, null once it is gone. The kept lock is held while
# it reads, so no writer replaces the kept snapshot under it.
t_snapkeptnow() { snapboth snapkeptnowcase; }
snapkeptnowcase() {
  local out now dead lk
  snapkept_setup
  snapkept_line c5 5 picked ok 07 '{"title": "five"}' >> "$ST/cards.jsonl" && snapkept_line c5 5 blocked blocked 08 '{"reason": "old block"}' >> "$ST/cards.jsonl" \
    && jq -c '.health.blocked = [{card: "c2", issue: 2, reason: "r2", since: "2026-11-17T10:04:00Z"}, {card: "c4", issue: 4, reason: "r4", since: "2026-11-17T10:04:00Z"},
      {card: "c5", issue: 5, reason: "old block", since: "2026-11-17T10:08:00Z"}]' "$ST/snapshot.json" > "$T/$CASE/kept" && mv "$T/$CASE/kept" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be set"
  snapkept_quiet 20; now=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  { snapkept_line c2 2 landed ok 09 "{\"time\": \"$now\", \"sha\": \"abd\", \"product\": false}"; snapkept_line c3 0 blocked blocked 09 "{\"time\": \"$now\", \"reason\": \"the session made no change\"}"
    snapkept_line c6 6 picked ok 09 "{\"time\": \"$now\", \"title\": \"six\"}"; snapkept_line c6 6 blocked blocked 09 "{\"time\": \"$now\", \"reason\": \"visible to customers or staff: needs Dana's yes: a new button\"}"; } >> "$ST/cards.jsonl"
  jq -cn --argjson p "$$" '{pid: $p, state: "running", building: 2, waiting: 1, running: 4}' > "$ST/loop.json"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  # Bug: c6, stopped for the owner's yes since (the pack's owner, Dana), was one of blocked, so the Board showed it
  # with no Approve and the status named it an ordinary block: the readers' list of those waiting was the old one.
  # Bug (#1123): c6, picked since, is on no belt of the kept snapshot, and Needs you showed it untitled: its title is
  # the one its picked line gives (c5 is on no belt and its picked line is older than the snapshot: null).
  # Bug (#1107): the loop's count left out c2, landed since and on the belt until it pushes, so the status said fewer
  # cards on the belt than it held: landed counts it.
  # Bug (#1305): the count left out a card in review or in its Test step: running is loop.json's count of every card
  # in progress. lines names c2, c3 and c6, each with a line since, and not c5, whose lines are older: the Foreman's
  # watcher drops a card it names stuck from the kept snapshot when that card has a line since (#1784). gone names c4,
  # blocked in the kept snapshot and retried since (no line left): the reader drops it from Needs you at once (#2699).
  jq -e --arg now "$now" '.recordsNewer == true and .recordsNow == {building: 2, waitingCount: 1, running: 4, landed: 1, blocked: [
      {card: "c5", issue: 5, name: null, title: null, reason: "old block", since: "2026-11-17T10:08:00Z", waitsOn: null},
      {card: "c3", issue: 0, name: "Main is red (abcdef012345)", title: "red", reason: "the session made no change", since: $now, waitsOn: null}],
      waiting: [{card: "c6", issue: 6, name: null, title: "six", reason: "visible to customers or staff: needs Dana'"'"'s yes: a new button", since: $now, waitsOn: null, sentence: "a new button"}], started: [], lines: ["c2", "c3", "c6"], gone: ["c4"]}' <<<"$out" > /dev/null \
    || fail "the reader did not give what the records and loop.json say now: $(jq -c '{recordsNewer, recordsNow}' <<<"$out")"
  dead=$(sh -c 'echo $$'); jq -cn --argjson p "$dead" '{pid: $p, state: "running", building: 2, waiting: 1, running: 4}' > "$ST/loop.json"
  out=$(snaploop snapshot) && jq -e '.recordsNow | .building == null and .waitingCount == null and .running == null' <<<"$out" > /dev/null \
    || fail "the reader gave the count of a loop whose process is gone: $(jq -c .recordsNow <<<"$out")"
  # One build after the lock is let go: a writer the reads started finds nothing due, so none builds after the case.
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the reads exited non-zero"
}

# Bug caught: loop.json, written at the loop's last turn, still counts a card that landed after it as running, and
# landed counted that card too, so the Foreman's status read "2 on the belt now" for one card. A card loop.json's
# cards name is left to running; one landed before its turn, as in t_snapkeptnow, is counted in landed. c2 lands in
# the second loop.json is written (or the one before): a test of the two times could not tell which came first.
t_snapkeptlanding() { snapboth snapkeptlandingcase; }
snapkeptlandingcase() {
  local out now
  snapkept_setup
  snapkept_quiet 20
  now=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  jq -cn --argjson p "$$" '{pid: $p, state: "running", building: 1, waiting: 0, running: 1, cards: ["c2"]}' > "$ST/loop.json"
  snapkept_line c2 2 landed ok 09 "{\"time\": \"$now\", \"sha\": \"abd\", \"product\": false}" >> "$ST/cards.jsonl"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  jq -e '.recordsNewer == true and .recordsNow.running == 1 and .recordsNow.landed == 0' <<<"$out" > /dev/null \
    || fail "with loop.json (running 1, cards [c2]) written in the second c2 landed, $now, the reader does not count c2 once: $(jq -c '{recordsNewer, recordsNow}' <<<"$out")"
  snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug caught: the kept snapshot's belt already shows c2 landed and waiting for its push, loop.json still names c2, and
# another card (c9) writes a newer record: landed counted c2 from the kept belt and running counted it too, so the
# status read two cards on the belt for one. A card loop.json's cards name is left to running in both lists. The kept
# lock is held while it reads, so the writer the due snapshot starts cannot replace the kept one under the read.
t_snapkeptkeptlanded() { snapboth snapkeptkeptlandedcase; }
snapkeptkeptlandedcase() {
  local out lk
  snapkept_setup
  jq -c '.belt |= map(if .card == "c2" then .landed = true else . end)' "$ST/snapshot.json" > "$T/$CASE/kept" && mv "$T/$CASE/kept" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be set"
  snapkept_quiet 20
  jq -cn --argjson p "$$" '{pid: $p, state: "running", building: 0, waiting: 0, running: 1, cards: ["c2"]}' > "$ST/loop.json"
  snapkept_new
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  # c9 was picked before loop.json was written, which does not name it: not this loop's card (t_snapkeptpicked).
  jq -e '.recordsNewer == true and .recordsNow.running == 1 and .recordsNow.landed == 0' <<<"$out" > /dev/null \
    || fail "with the kept belt showing c2 landed, loop.json (running 1, cards [c2]) and c9's newer line, the reader does not count c2 once: $(jq -c '{recordsNewer, recordsNow}' <<<"$out")"
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug caught (R220): loop.json is written before its turn picks, so a card picked in that turn (c9, picked since the
# kept snapshot) was in neither its running nor its cards, and the Foreman's status read "0 on the belt now" while it
# built. running counts a card of started that loop.json's cards do not name, picked at or after loop.json's last
# write (10:05:30 here; c9 at 10:06, c2 and c3 on the kept belt before it), and only once when they name it.
t_snapkeptpicked() { snapboth snapkeptpickedcase; }
snapkeptpickedcase() {
  local out lk
  snapkept_setup
  snapkept_quiet 20
  snapkept_says 0 '[]'
  snapkept_new
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  jq -e '.recordsNow.running == 1 and (.recordsNow.started | map(.card)) == ["c9"]' <<<"$out" > /dev/null \
    || fail "with loop.json (running 0, cards []) and c9 picked since, running is not 1: $(jq -c .recordsNow <<<"$out")"
  snapkept_says 1 '["c9"]'
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  jq -e '.recordsNow.running == 1' <<<"$out" > /dev/null \
    || fail "with loop.json (running 1, cards [c9]) and c9 picked since, c9 is not counted once: $(jq -c .recordsNow <<<"$out")"
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}
# Bug caught (#1839): a card picked since the kept snapshot showed no lane on the Board's belt until a full build: its
# row in started dropped the lane and kind its picked line names.
t_snapkeptlane() { snapboth snapkeptlanecase; }
snapkeptlanecase() {
  local out lk
  snapkept_setup
  snapkept_quiet 20
  snapkept_line c9 3 picked ok 06 '{"title": "three", "lane": 2, "cardKind": "test"}' >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  jq -e '.recordsNow.started | map([.card, .lane, .cardKind]) == [["c9", 2, "test"]]' <<<"$out" > /dev/null \
    || fail "c9, picked on Card 2 as a test fix since the kept snapshot: $(jq -c .recordsNow.started <<<"$out")"
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug caught: the kept snapshot was built after c9's picked line, so c9 is on its belt and not in started; a later
# line of c9 makes the records newer, and running stayed loop.json's 0, so the status read "0 on the belt now" while
# c9 built. A kept belt card not landed, picked after loop.json's last write and not in its cards, is counted.
t_snapkeptonbelt() { snapboth snapkeptonbeltcase; }
snapkeptonbeltcase() {
  local out lk
  snapkept_setup
  snapkept_new; snaploop snapshot --fresh > /dev/null || fail "the snapshot with c9 exited non-zero"
  jq -e '.belt | map(.card) | index("c9")' "$ST/snapshot.json" > /dev/null || fail "the kept snapshot does not hold c9: $(jq -c '.belt | map(.card)' "$ST/snapshot.json")"
  snapkept_quiet 20
  snapkept_says 0 '[]'
  snapkept_line c9 3 worktree ok 07 >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  jq -e '.recordsNewer == true and .recordsNow.started == [] and .recordsNow.running == 1' <<<"$out" > /dev/null \
    || fail "with c9 on the kept belt, picked after loop.json (running 0, cards []) and with a newer line, running is not 1: $(jq -c '{recordsNewer, recordsNow}' <<<"$out")"
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug (#1334): the snapshot read the open issues only from the stream's copy, which `watch` asks of GitHub once a
# minute, so an issue the loop's own list (issues.json, asked of GitHub before each pick) already held waited up to that
# minute to show in Queue. Here the stream's copy holds #1 to #3 and the loop's list, written after the kept snapshot,
# holds #4 too: a plain reader starts a build (issues.json is one of its inputs), and that build lists #4 in Queue with
# no question to GitHub. The wait is on the background writer the reader starts: only it shows the reader saw the change.
t_snapkeptissues() { snapboth snapkeptissuescase; }
snapkeptissuescase() {
  local g=$T/$CASE/github
  snapkept_setup; mkdir -p "$g" && loop github "$g" || fail "the stream's GitHub folder could not be filled"
  snapkept_quiet 1; touch -t 200001010000 "$g/issues" || fail "the stream's copy could not be dated"
  echo ': > "$STUB/listed"' > "$STUB/list-cmd"
  jq -c ". + [$(issue 4 2026-11-04)]" "$STUB/issues.json" > "$ST/issues.json" || fail "the loop's issues list could not be written"
  snapkept_pipe writers; CONVEYOR_GITHUB=$g snaploop snapshot > /dev/null 7> "$T/$CASE/writers.pipe" || fail "the reader exited non-zero"
  snapkept_ended writers
  ! snapkept_building && jq -e '.queue.next | map(.issue) | index(4)' "$ST/snapshot.json" > /dev/null \
    || fail "no build after the loop wrote issues.json listed #4 in Queue: $(jq -c '[.queue.next[].issue]' "$ST/snapshot.json")"
  [ ! -e "$STUB/listed" ] || fail "the build asked GitHub for the issues, though the loop's list was newer than the stream's copy"
}

# Bug (#1334): a card picked after the kept snapshot's build began was on no belt until a new build ended, which takes
# minutes on a long history, so the Board and /units showed the belt without it. The kept lock is held, so no build
# ends meanwhile: the reader adds c7, picked and briefed since, to the belt from the records (fromRecords: in no full
# build yet), and units-feed.json (put(), dashboard_stream.py, the file /units reads) keeps it on the belt.
t_snapkeptstarted() { snapboth snapkeptstartedcase; }
snapkeptstartedcase() {
  local out now lk want
  snapkept_setup; snapkept_quiet 20; now=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  { snapkept_line c7 3 picked ok 09 "{\"time\": \"$now\", \"title\": \"seven\"}"; snapkept_line c7 3 brief ok 09 "{\"time\": \"$now\"}"; } >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  # lane and cardKind (#1839): c7's picked line names neither, so both are null. by (#1807): who opened #3, as the
  # kept snapshot's open issues have it; the records do not say, so a row with no by lost it. followup: #3 is no
  # follow-up, so false, as a build gives it.
  want='[{card: "c7", issue: 3, name: null, title: "seven", lane: null, cardKind: null, step: "build", stepAt: $now, landed: false, fromRecords: true, by: {login: "o", role: "you", pastContributor: false}, followup: false}]'
  jq -e --arg now "$now" ".belt | map(select(.card == \"c7\")) == $want" <<<"$out" > /dev/null \
    || fail "the reader's belt did not show c7, picked since the kept snapshot: $(jq -c '.belt | map({card, step, fromRecords})' <<<"$out")"
  jq -e '.belt | map(.card) | index("c2")' <<<"$out" > /dev/null || fail "the reader's belt lost the kept snapshot's own card c2"
  # The kept Queue held #3 before c7 picked it: shown in Queue and on the belt at once, it would be counted twice.
  jq -e '.queue.next | map(.issue) | index(3)' "$ST/snapshot.json" > /dev/null || fail "the kept snapshot did not queue #3, so the check below proves nothing"
  jq -e '[.queue | (.next, .order, .waiting) | arrays | .[].issue] | index(3) == null' <<<"$out" > /dev/null \
    || fail "the reader still listed #3 in Queue though c7 holds it on the belt: $(jq -c '.queue | {next: [.next[]?.issue], order: [.order[]?.issue]}' <<<"$out")"
  # Bug it catches (#2981): #3 left Queue but stayed in the queued count, so the Board's count filters (they read
  # open.issues' countIn) showed it under neither queued nor on the belt, and the split's numbers did not move.
  jq -e --slurpfile k "$ST/snapshot.json" '[$k[0].open.issues[] | select(.issue == 3) | .countIn] == ["queued"]
      and [.open.issues[] | select(.issue == 3) | .countIn] == ["belt"] and .open.split == ($k[0].open.split | .queued -= 1 | .belt += 1)' <<<"$out" > /dev/null \
    || fail "the reader did not move #3, queued in the kept snapshot and picked since, to the belt's count: $(jq -c '{s: .open.split, i: [.open.issues[] | {issue, countIn}]}' <<<"$out")"
  python3 -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import dashboard_stream as s; s.put(sys.argv[2], {"records": [{"repo": "r", "snap": json.load(sys.stdin)}]})' \
    "$SRC/../.claude/scripts" "$T/$CASE" <<<"$out" || fail "the stream's files could not be written"
  jq -e --arg now "$now" ".records[0].snap.belt | map(select(.card == \"c7\")) == $want" "$T/$CASE/units-feed.json" > /dev/null \
    || fail "units-feed.json did not show c7 on the belt: $(jq -c '.records[0].snap.belt' "$T/$CASE/units-feed.json" 2>&1)"
  # One build after the lock is let go: a writer the read started finds nothing due, so none builds after the case.
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug (R29): recordsNow's landed read the rule "Push when a card lands" from the kept snapshot, so a card that landed
# after the owner turned the rule on was left out of the count until a new build ended. The kept snapshot holds the
# rule off; c8 lands since; the count with the rule still off, then with the control record's rule on: one more.
t_snapkeptpush() { snapboth snapkeptpushcase; }
snapkeptpushcase() {
  local lk off on now
  snapkept_setup; loop control rules push=off > /dev/null || fail "the rule could not be turned off"
  jq -c '.control.rules.push = false' "$ST/snapshot.json" > "$T/$CASE/kept" && mv "$T/$CASE/kept" "$ST/snapshot.json" || fail "the kept snapshot could not be set"
  snapkept_quiet 20; now=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  { snapkept_line c8 3 picked ok 09 "{\"time\": \"$now\", \"title\": \"eight\"}"; snapkept_line c8 3 landed ok 09 "{\"time\": \"$now\", \"sha\": \"abe\", \"product\": false}"; } >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  off=$(snaploop snapshot | jq '.recordsNow.landed') || fail "the reader exited non-zero with the rule off"
  loop control rules push=on > /dev/null || fail "the rule could not be turned on"
  on=$(snaploop snapshot | jq '.recordsNow.landed') || fail "the reader exited non-zero with the rule on"
  [[ $off =~ ^[0-9]+$ ]] && [ "$on" = $((off + 1)) ] \
    || fail "with the rule turned on since the kept snapshot (off there), c8 landed since is not counted: landed $off with the rule off, $on with it on"
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the reads exited non-zero"
}

# Bug (R52): a line stamped before a build began, which waited for the records' lock, was appended after the build
# copied the records: the snapshot did not hold it, and recordsNow, which read only the lines stamped since the build
# began, left it out too, so c8's block showed nowhere until the next build. Here the records' lock is held while c8's
# blocked line, stamped 5 s before, waits for it, and the snapshot is built; then the lock is let go.
# Bug (E1): the build kept the records' size, and a line past it was taken as since; a retry of another card then
# took that card's lines out (moveout(), lib/issues.sh), and c8's late line, now before that size, was left out again.
# Here c1's lines are taken out after the build, as `retry` takes out every line of the cards it gives back.
t_snapkeptlate() { snapboth snapkeptlatecase; }
snapkeptlatecase() {
  local rl lk ap t out
  snapkept_setup
  t=$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' $(($(date +%s) - 5)))
  exec {rl}>>"$ST/cards.jsonl" && flock "$rl" || fail "the records' lock could not be held"
  # The append as record() makes it (locked append, lib/records.sh): the line is stamped, then waits for the lock.
  # Neither the appender nor the build keeps a copy of the case's lock descriptor: one would hold the lock on.
  ( exec {rl}>&-; flock 9 && snapkept_line c8 3 blocked blocked 09 "{\"time\": \"$t\", \"reason\": \"late\"}" >> "$ST/cards.jsonl" ) 9>>"$ST/cards.jsonl" & ap=$!
  snaploop snapshot --fresh > /dev/null {rl}>&- || fail "the snapshot built under the records' lock exited non-zero"
  exec {rl}>&-; wait "$ap" || fail "the blocked line was not appended once the lock was let go"
  jq -e '.health.blocked | map(.card) | index("c8") | not' "$ST/snapshot.json" > /dev/null || fail "the kept snapshot holds c8's block, so the case proves nothing"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  jq -e '.recordsNewer == true and (.recordsNow.blocked | map(.card) | index("c8"))' <<<"$out" > /dev/null \
    || fail "the reader did not list c8, blocked by a line appended after the build: $(jq -c '{snapshotAt, recordsNewer, recordsNow}' <<<"$out")"
  grep -vF '"card":"c1"' "$ST/cards.jsonl" > "$T/$CASE/rest" && mv "$T/$CASE/rest" "$ST/cards.jsonl" || fail "c1's lines could not be taken out"
  out=$(snaploop snapshot) || fail "the reader after the rewrite exited non-zero"
  jq -e '.recordsNow.blocked | map(.card) | index("c8")' <<<"$out" > /dev/null \
    || fail "after c1's lines were taken out of the records, the reader did not list c8, blocked by a line appended after the build: $(jq -c '{snapshotAt, recordsNewer, recordsNow}' <<<"$out")"
  exec {lk}>&-; snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug (R67): recordsNow, with loop.json's counts, was given only when the card records changed after the kept
# snapshot, so when loop.json alone changed the Foreman's status gave the snapshot's old building count. The kept
# snapshot says building 1; loop.json, written since, says 2; the status of what the reader prints says 2.
t_snapkeptloop() { snapboth snapkeptloopcase; }
snapkeptloopcase() {
  local lk out c=$T/$CASE/config
  snapkept_setup
  jq -c '.health += {building: 1, builderCap: 4, waitingCount: 0}' "$ST/snapshot.json" > "$T/$CASE/kept" && mv "$T/$CASE/kept" "$ST/snapshot.json" \
    || fail "the kept snapshot could not be set"
  snapkept_quiet 20
  jq -cn --argjson p "$$" '{pid: $p, state: "running", building: 2, waiting: 0, running: 2}' > "$ST/loop.json"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  snaploop snapshot > "$T/$CASE/snap" || fail "the reader exited non-zero"
  exec {lk}>&-
  mkdir -p "$c/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$c/conveyor/host.json" || fail "the host file could not be written"
  out=$(XDG_CONFIG_HOME=$c CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_MAIN=$R CONVEYOR_FOREMAN_ASK="cat $T/$CASE/snap" bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
  grep -qF '2 of the cap 4' <<<"$out" \
    || fail "the status of a snapshot older than loop.json did not give loop.json's count: $out $(jq -c '{recordsNewer, recordsNow}' "$T/$CASE/snap")"
  snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug (#1583): with no loop.json (the loop does not run on this machine), a snapshot behind newer card records gave
# recordsNow.building as null, a count no reader could read, and /units took it in place of the snapshot's own. The
# counts read from loop.json (building, waitingCount, running) are left out; the rest of recordsNow is still given.
# t_snapkeptnow keeps the count read from a live loop's loop.json.
t_snapkeptnoloop() { snapboth snapkeptnoloopcase; }
snapkeptnoloopcase() {
  local lk out
  snapkept_setup
  rm -f "$ST/loop.json"; snapkept_quiet 20; snapkept_new
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(snaploop snapshot) || fail "the reader with no loop.json exited non-zero"
  exec {lk}>&-
  jq -e '.recordsNewer == true and (.recordsNow | type == "object" and (.started | map(.card)) == ["c9"]
      and (has("building") or has("waitingCount") or has("running") | not))' <<<"$out" > /dev/null \
    || fail "with no loop.json and c9 picked since, the reader gave a loop count it cannot read: $(jq -c '{recordsNewer, recordsNow}' <<<"$out")"
  snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug (#1633): a card stopped for the owner's yes (c5, issue 3), then `retry 3 --fresh` and a new card of the issue
# picked by the loop's pick before the kept snapshot was built again: the reader added the new card to the belt but
# kept issue 3 among the held issues ("card blocked: retry" on the Foreman's status) and c5 in Needs you, so the owner
# saw a card that was building as blocked and needing them. Bug: the held count (open.split, the Board's "held"
# total) still counted issue 3 once it left the held list. Bug: a land-branch card of issue 1, picked beside c7 of
# issue 1 still stopped for the yes, took c7 out of Needs you, which the next build lists again. The kept lock is held
# from the retry on, as a build that takes minutes leaves the kept snapshot behind.
t_snapkeptretried() { snapboth snapkeptretriedcase; }
snapkeptretriedcase() {
  local lk out st c9 c8 n
  snapkept_setup
  { snapkept_line c5 3 picked ok 04 '{"title": "three"}'
    snapkept_line c5 3 blocked blocked 05 '{"reason": "visible to customers or staff: needs Dana'"'"'s yes: a new button"}'
    snapkept_line c7 1 picked ok 06 '{"title": "one again"}'
    snapkept_line c7 1 blocked blocked 07 '{"reason": "visible to customers or staff: needs Dana'"'"'s yes: a new page"}'; } >> "$ST/cards.jsonl"
  snaploop snapshot --fresh > /dev/null || fail "the snapshot with c5 and c7 blocked exited non-zero"
  jq -e '(.needsYou.waiting | map(.card) | index("c5") and index("c7")) and any(.open.held[]; .issue == 3 and any(.reasons[]; .kind == "card" and .step == "blocked"))' \
    "$ST/snapshot.json" > /dev/null || fail "the kept snapshot does not hold c5 and c7 waiting for the yes and issue 3 held by c5: $(jq -c '{w: .needsYou.waiting, h: .open.held}' "$ST/snapshot.json")"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  loop retry 3 --fresh > "$T/$CASE/retry.out" 2>&1 || fail "retry 3 --fresh exited non-zero: $(cat "$T/$CASE/retry.out")"
  snapkept_quiet 20
  # The new card of issue 3 as the loop starts it (pick(), lib/pick.sh, given issue 3 alone as the open issues), then
  # a land-branch card of issue 1 (pickbranch(), lib/lane.sh), which c7, blocked, does not stop.
  fx_in 'locked pick "" "" "$(jq -c "map(select(.number == 3))" "$STUB/issues.json")" && locked pickbranch one-again 1 "one again" "$(git -C "$R" rev-parse HEAD)"'
  { read -r c9 n _ && [ "$n" = 3 ] && read -r c8 && [ -n "$c8" ]; } < "$T/$CASE/run.out" || fail "the pick of issue 3 or the land-branch card of issue 1 failed: $(cat "$T/$CASE/run.out")"
  out=$(snaploop snapshot) || fail "the reader exited non-zero"
  exec {lk}>&-
  printf '%s\n' "$out" > "$T/$CASE/snap"
  jq -e --arg c9 "$c9" --arg c8 "$c8" '(.belt | map(.card) | index($c9) and index($c8)) and all(.open.held[]; .issue != 3)
      and (.open | .split.you + .split.labelOrRule + .split.landed + .split.landedOpen == (.held | length))
      and ([.open.issues[] | select(.issue == 3) | .countIn] == ["belt"])
      and (.needsYou.waiting | map(.card) | index("c7") and (index("c5") | not))' <<<"$out" > /dev/null \
    || fail "after retry 3 --fresh, $c9 of issue 3 picked and $c8 of issue 1 begun, the reader has issue 3 held, a held count that is not the held list's, issue 3's countIn (the Board's count filters) not belt, or c5 in Needs you or c7 not: $(jq -c '{belt: [.belt[].card], w: .needsYou.waiting, h: .open.held, s: .open.split, i: .open.issues}' <<<"$out")"
  # The Board's Needs you, built from that read as the Board builds it: its waiting and blocked cards, and every kind
  # it lists (entries).
  snapkept_board "$T/$CASE/snap" > "$T/$CASE/panels" || fail "the Board's panels did not build: $(cat "$T/$CASE/panels")"
  jq -e '.panels.needs.data | ([.cards.waiting[], .cards.blocked[], (.entries[] | .[]) | select(.issue == 3)] == [])
      and (.cards.waiting | map(.card) | index("c7"))' "$T/$CASE/panels" > /dev/null \
    || fail "after retry 3 --fresh and $c9 of issue 3 picked, the Board's Needs you lists issue 3 or not c7: $(jq -c '.panels.needs.data | {cards, entries}' "$T/$CASE/panels")"
  mkdir -p "$T/$CASE/config/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/config/conveyor/host.json" || fail "the host file could not be written"
  st=$(XDG_CONFIG_HOME=$T/$CASE/config CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_MAIN=$R CONVEYOR_FOREMAN_ASK="cat $T/$CASE/snap" bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
  grep -q '^  #3 ' <<<"$st" && ! grep -qE '#3 \(card blocked|needs you: .*#3\b' <<<"$st" \
    || fail "after retry 3 --fresh and $c9 of issue 3 picked, foreman status lists #3 off the belt, blocked or needing the owner: $st"
  snaploop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# Bug: a paused belt's snapshot was built again every 30 s on the clock alone, up to 10 s of a core each on a long
# history, with no input changed and GitHub answering the same. A reader of a 40 s old kept snapshot then starts a
# writer that dates it again and builds nothing (the hook counts the builds). With a card running (loop.json's
# cards), its times move with the clock: the same reader's writer builds.
# The fixture's times and the reader's wait are snapkeptidleold and snapkeptidlewait (helpers/snapkept.sh).
t_snapkeptidle() { snapboth snapkeptidlecase; }
snapkeptidlecase() {
  local log=$T/$CASE/builds at
  snapkept_setup; snapkept_hook "echo build >> '$log'"
  snapkeptidleold '{state: "paused", cards: []}'
  snapkeptidlewait || fail "the reader's writer left the kept snapshot 40 s old"
  [ ! -s "$log" ] || fail "an idle belt's snapshot, due on the clock alone, was built again $(wc -l < "$log") times"
  jq -e '.belt' "$ST/snapshot.json" > /dev/null || fail "the kept snapshot was not left in place"
  snapkeptidleold '{state: "running", cards: ["c2"]}'
  snapkeptidlewait && [ -s "$log" ] || fail "with a card running, the reader's writer did not build the 40 s old snapshot again"
}
# Bug: an idle belt's snapshot built at 03:59 was kept and dated again after 04:00, and the Board's Test-speed survey
# still gave that day as the next due date. A kept snapshot dated in an earlier hour (3700 s old) is built again.
t_snapkepthour() { snapboth snapkepthourcase; }
snapkepthourcase() {
  local log=$T/$CASE/builds at
  snapkept_setup; snapkept_hook "echo build >> '$log'"
  snapkeptidleold '{state: "paused", cards: []}' 3700
  snapkeptidlewait && [ -s "$log" ] || fail "an idle belt's snapshot dated in an earlier hour was kept, not built again"
}
# Bug: on a paused belt the Board kept a stale tmpfs chip after Apply (the host file), old suite timings
# (suiteruns.jsonl) and a suite plan with no progress (its output in the test actions' folder) for up to SNAPIDLE s:
# snapinputs() watched none of them. Each, written after the kept snapshot's build began, gets a build.
t_snapkeptidleinputs() { snapboth snapkeptidleinputscase; }
snapkeptidleinputscase() {
  local log=$T/$CASE/builds at f
  snapkept_setup; snapkept_hook "echo build >> '$log'"
  for f in "$XDG_CONFIG_HOME/conveyor/host.json" "$ST/suiteruns.jsonl" "$ST/testactions/0123456789ab.txt"; do
    snapkeptidleold '{state: "paused", cards: []}'; : > "$log"
    mkdir -p "${f%/*}" && touch -t 200001010000 "$ST/testactions" && printf '{"testTmpfs": false}\n' > "$f" || fail "$f could not be written"
    snapkeptidlewait && [ -s "$log" ] || fail "an idle belt's snapshot was kept, not built again, after $f changed"
    touch -t 200001010000 "$f" || fail "$f could not be dated"
  done
}
# Each self-heals entry reaches the Board with the file the snapshot groups it by (healssnap(), lib/snapshot.sh). Bug
# it catches: a projection that dropped `file` put every entry of the live Board in the no-file group, while the
# healssnap cases and the jsdom cases, which give `file` themselves, still passed.
t_snapkeptheals() { snapboth snapkepthealscase; }
snapkepthealscase() {
  local x id f
  snapkept_setup
  for x in 'h00000000001|[P2] lib/a.sh:3 a late read' 'h00000000002|a wrong word'; do
    IFS='|' read -r id f <<<"$x"
    jq -cn --arg id "$id" --arg f "$f" '{id: $id, time: "2026-11-30T00:00:00Z", card: "c5", issue: 5, repo: "r", area: null,
      finding: $f, why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
  done
  snaploop snapshot --fresh > "$T/$CASE/snap" || fail "the snapshot with two self-heals entries exited non-zero"
  [ "$(jq -c '.selfheals.entries | map([.id, .file]) | sort' "$T/$CASE/snap" 2>&1)" = '[["h00000000001","lib/a.sh"],["h00000000002",null]]' ] \
    || fail "the snapshot did not give h00000000001 the file lib/a.sh and h00000000002 none: $(jq -c '.selfheals' "$T/$CASE/snap" 2>&1 | head -c 2000)"
  snapkept_board "$T/$CASE/snap" > "$T/$CASE/panels" || fail "the Board's panels did not build: $(head -c 2000 "$T/$CASE/panels")"
  [ "$(jq -c '.panels.declined.data.heals[0].entries | map([.id, .file]) | sort' "$T/$CASE/panels" 2>&1)" = '[["h00000000001","lib/a.sh"],["h00000000002",null]]' ] \
    || fail "the Board's self-heals entries did not keep the snapshot's files (lib/a.sh, none): $(jq -c '.panels.declined.data.heals' "$T/$CASE/panels" 2>&1 | head -c 2000)"
}
