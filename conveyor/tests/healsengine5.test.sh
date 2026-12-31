#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases of one self-heals batch of area:engine (5 of 69), each through the snapshot's real caller (`conveyor.sh
# snapshot`, `health`) or the engine function that had the fault: the release a queued issue waits for while a new run
# holds the release hold (relhold(), lib/push.sh), a flaky issue reopened on GitHub (flakyreopened(), lib/flaky.sh),
# the kept snapshot's control.held after a release (snapheld(), commands/snapshot.sh), the refresh log
# (SNAPLOG) and a card blocked to be shut for a privacy hit (PRIVSHUT) in the blocked lists.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapwriter.sh" # writersetup(), writerkept(), hourmid()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # keptsnap(), keptread()

# Bug it catches: release 1.8.0 has ended (its run left 1.8.0 in the hold file), and `release-run 1.9.0` takes the
# release hold while a push holds its share, before relstart() writes 1.9.0 in run.json: a snapshot made once the hold
# was taken said the queued #5 waits for release 1.8.0, also in the moment between the hold and the write of 1.9.0.
# relhold() is run as release-run runs it (releasego(): the release lock held, then relhold release-run <version>),
# not `release-run` itself, which would go on to run the suite; its flock is paused (a FIFO, not a sleep) the moment
# the hold is taken, and the snapshot is built there. The push's share is let go only once the run says on the FIFO
# that it waits for the landing lock ("wait") or that relhold() returned ("end"): let go at once, the run could take
# the landing lock with no wait, and the case would pass or fail by the order of the two.
t_h5relholdver() {
  setup "[$(issue 5 2026-01-01)]"
  local f=$T/$CASE hp got snap p r
  mkdir -p "$f/cards/release" && jq -n '{kind: "release", step: "release", version: "1.8.0", since: "2026-11-19T09:00:00Z",
    ended: "2026-11-19T10:00:00Z", state: "released", restarted: null, sha: "abc", pid: 1, reasons: []}' > "$f/cards/release/run.json" \
    && echo 1.8.0 > "$ST/release.hold" && mkfifo "$f/ready" "$f/go" || fail "the fixture could not be made"
  # The push under way: its share of the landing lock, as holdtake() takes it.
  exec {p}>>"$ST/release.landing" && flock -s "$p" || fail "the push's share could not be held"
  # Read-write, and open until the run ends: the run's writes to the FIFO never wait for a reader.
  exec {r}<>"$f/ready" || fail "the FIFO could not be opened"
  # The run's shell closes the push's descriptor, which it would inherit: else its share outlives the push's end.
  { exec {p}>&- {r}>&-; fx_in "exec {k}>>\"\$CARDS/release/lock\" && command flock -n \"\$k\" || exit 3
    flock() { [ \"\$1\" != -x ] || [ ! /dev/fd/\$2 -ef \"\$RELLANDING\" ] || echo wait > '$f/ready'
      command flock \"\$@\" || return; [ \"\$1\" != -x ] || [ ! /dev/fd/\$2 -ef \"\$RELHOLD\" ] || { echo held > '$f/ready'; read -r _ < '$f/go'; }; }
    relhold release-run 1.9.0; rc=\$?; echo end > '$f/ready'; exit \"\$rc\""; exit "$RC"; } & hp=$!
  # A time limit: a run that fails before the hold ends the wait, and the case fails here.
  read -t "$(loadlimit 60)" -r got <&"$r"
  [ "$got" = held ] || fail "relhold release-run 1.9.0 did not take the release hold: $(cat "$f/run.out")"
  snap=$(loop snapshot --fresh | jq -c '[.queue.order[] | [.issue, .release]]')
  echo go > "$f/go"; read -t "$(loadlimit 60)" -r got <&"$r"; exec {p}>&-
  wait "$hp" || fail "relhold release-run 1.9.0 failed: $(cat "$f/run.out")"; exec {r}>&-
  [ "$snap" = '[[5,"1.9.0"]]' ] || fail "with release-run 1.9.0 holding the release hold, the queue's #5 waits for: $snap"
  [ "$got" = wait ] && grep -qF 'a card lands on' "$f/run.out" || fail "the run did not wait for the push under way ($got): $(cat "$f/run.out")"
}

# Bug it catches: Put back closed #9 (closedAt kept), Keep a case off added an entry, then #9 was reopened and closed
# again on GitHub: the snapshot still compared the entry with the first closing and showed the case off. The
# snapshot's GitHub step sees #9 open and takes the kept closedAt off; after the second close the case is not off.
t_h5flakyreopen() {
  setup "[$(issue 9 2026-01-01)]"
  local c='tests/a.test.sh: one' now got
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  jq -cn --arg c "$c" --arg t "$now" '{entries: [{case: $c, source: "board", note: "kept off", time: $t}],
    filed: [{case: $c, issue: 9, closedAt: "2026-01-02T00:00:00Z"}]}' > "$ST/flaky.json" || fail "the flaky record could not be written"
  loop snapshot --fresh > /dev/null || fail "the snapshot with #9 open failed"
  got=$(jq -c '.filed[0]' "$ST/flaky.json")
  [ "$got" = "{\"case\":\"$c\",\"issue\":9}" ] || fail "with #9 open again, the kept closing time stayed: $got"
  echo '[]' > "$STUB/issues.json"
  got=$(loop snapshot --fresh | jq -c --arg c "$c" '[.flaky[] | select(.case == $c) | [.closed, .off]]')
  [ "$got" = '[[true,false]]' ] || fail "after #9 closed again, the case's closed and off: $got"
}

# Bug it catches: as above, but #9 was reopened and closed again between two GitHub reads, so no read listed it open:
# the snapshot still compared the entry with the first closing and showed the case off. The GitHub step reads the
# closing of #9 again, as its kept closedAt is older than the entry, and keeps the second one.
t_h5flakyreclose() {
  setup '[]'
  local c='tests/a.test.sh: one' e a got
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  printf -v a '%(%Y-%m-%dT%H:%M:%SZ)T' "$EPOCHSECONDS"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "board", note: "kept off", time: $t}],
    filed: [{case: $c, issue: 9, closedAt: "2026-01-02T00:00:00Z"}]}' > "$ST/flaky.json" \
    && echo CLOSED > "$STUB/state.9" && echo "$a" > "$STUB/closedAt.9" || fail "the fixture could not be written"
  got=$(loop snapshot --fresh | jq -c --arg c "$c" '[.flaky[] | select(.case == $c) | [.closed, .off]]')
  [ "$got" = '[[true,false]]' ] || fail "after #9 closed again at $a, unseen open, the case's closed and off: $got"
  got=$(jq -r '.filed[0].closedAt' "$ST/flaky.json")
  [ "$got" = "$a" ] || fail "the kept closing time of #9 is not its second one ($a): $got"
}

# Bug it catches: `control release 51` and a pick of #51 fell between the build's copy of the control record and its
# read of the records: the kept snapshot's control.held still named #51, and the Board's All open issues offered Queue
# for it. A reader takes the holds gone from the record newer than the build out of control.held. And a hold added
# since (#60: splitcheck() held a split umbrella after the build read the cards, so the build has no split line for
# it): copied in, it gave the Board the hold without the split, and Queue was offered, which `control release`
# refuses. It stays out until the next build.
t_h5keptheld() {
  setup '[]'
  local got
  keptsnap '{"control": {"held": [51, 52]}}'
  jq -cn '{held: [52, 60]}' > "$ST/control.json" || fail "the fixture could not be written"
  got=$(keptread | jq -c '.control.held')
  [ "$got" = '[52]' ] || fail "after control release 51 and a new hold of #60, the kept snapshot's control.held: $got"
}

# A refresh lost the set-aside record notice. The log must keep it without marking it said.
t_h5writerlog() {
  setup '[]'
  local r5 n='card c0-5 passes the record check now, but the card'"'"'s lines have left'
  h5q() { echo "{\"card\":\"c0-$1\",\"issue\":$1,\"step\":\"picked\",\"time\":\"2026-11-01T0$1:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"\",\"reason\":\"\"}"; }
  h5q 1 > "$ST/cards.jsonl"
  r5=$(h5q 5); mkdir -p "$ST/archive" && printf '%s\n' "${r5/picked/blocked}" > "$ST/archive/ended.jsonl"
  jq -cn --arg r "$r5" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl" || fail "the set-aside record"
  # The first build's stderr /dev/null, so it marks nothing said (t_recmovedsnapquiet).
  # A full export reads the records again for its panels and says the notice to the caller.
  CONVEYOR_ZYGOTE='' loop snapshot --live --fresh > /dev/null 2>&1 || fail "the first snapshot failed"
  touch "$ST/control.json" && rm "$ST/snapshot.live.json.rest" || fail "cannot make the snapshot due"
  ZYG_LOOP='' CONVEYOR_STDB_DIRECT=1 loop snapshot --live > /dev/null || fail "the reader of the kept snapshot failed"
  grep -qF "$n" "$ST/snapshot.live.json.log" || fail "the refresh lost the notice: $(cat "$ST/snapshot.live.json.log" 2>&1)"
  [ ! -s "$ST/quarantined.jsonl.said" ] || fail "the refresh marked the note said: $(cat "$ST/quarantined.jsonl.said")"
}

# Bug it catches: a card blocked by privshut() (PRIVSHUT), which the engine shuts at once, was listed blocked by the
# snapshot (needsYou.blocked, health.blocked) and by `conveyor.sh health` in the gap before the shut, so the owner and
# the Foreman were asked to act on it. The card blocked for a failed test is still listed.
t_h5privshut() {
  setup '[]'
  local p got now
  fx_in 'printf "%s\n" "$PRIVSHUT"'; p=$(cat "$T/$CASE/run.out")
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  cardrecline c20261117T100000-r-1 1 picked "$now"
  cardrecline c20261117T100000-r-1 1 blocked "$now" "$(jq -cn --arg r "$p: review 3 still holds it" '{reason: $r}')"
  cardrecline c20261117T100000-r-2 2 picked "$now"
  cardrecline c20261117T100000-r-2 2 blocked "$now" '{"reason": "test: the tests failed"}'
  got=$(loop snapshot --fresh | jq -c '[(.needsYou.blocked | map(.card)), (.health.blocked | map(.card))]')
  [ "$got" = '[["c20261117T100000-r-2"],["c20261117T100000-r-2"]]' ] || fail "the snapshot's needsYou.blocked and health.blocked: $got"
  got=$(loop health | jq -c '.blocked | map(.card)')
  [ "$got" = '["c20261117T100000-r-2"]' ] || fail "conveyor.sh health's blocked: $got"
}

# Bug it catches: the PRIVSHUT block was written after the kept snapshot's build began, before the shut: a regular
# `snapshot` read it into recordsNow.blocked (recordsnow()), which the Foreman uses in place of health.blocked
# (pylib/foreman/common_wake.py), so it named the card the engine shuts. The card blocked for a failed test since is
# still listed. keptread holds both locks so the refresh cannot replace the kept snapshot.
t_h5privkept() {
  setup '[]'
  local p got now
  fx_in 'printf "%s\n" "$PRIVSHUT"'; p=$(cat "$T/$CASE/run.out")
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  cardrecline c20261117T100000-r-1 1 picked "$now"
  cardrecline c20261117T100000-r-2 2 picked "$now"
  loop snapshot --fresh > /dev/null || fail "the first snapshot failed"
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  cardrecline c20261117T100000-r-1 1 blocked "$now" "$(jq -cn --arg r "$p: review 3 still holds it" '{reason: $r}')"
  cardrecline c20261117T100000-r-2 2 blocked "$now" '{"reason": "test: the tests failed"}'
  got=$(keptread | jq -c '.recordsNow.blocked | map(.card)')
  [ "$got" = '["c20261117T100000-r-2"]' ] || fail "the kept snapshot's recordsNow.blocked after the blocks: $got"
}

# Bug it catches: a card that `shut` ended, whose closed line is not written yet, was listed blocked: by the kept
# snapshot's recordsNow (the Foreman's wakes), by a built one (needsYou.blocked, health.blocked), by `conveyor.sh health`
# and, as a question to the owner, by needsask(). -1 is of issue 1, -0 of no issue, -3 shut by the engine; -2, blocked
# for a failed test, is still listed by each.
t_h5shutgap() {
  setup '[]'
  local p=c20261117T100000-r got now n
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  for n in 1 2 3; do cardrecline "$p-$n" "$n" picked "$now"; done
  cardrecline "$p-0" 0 picked "$now" '{"noIssue": "Card", "title": "t"}'
  loop snapshot --fresh > /dev/null || fail "the first snapshot failed"
  mkdir -p "$ST/kept/k" && echo patch | tee "$ST/kept/k/$p-1.patch" "$ST/kept/k/$p-2.patch" > "$ST/kept/k/$p-3.patch" || fail "the kept patches could not be made"
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  cardrecline "$p-0" 0 blocked "$now" '{"reason": "shut by the owner"}'
  cardrecline "$p-1" 1 blocked "$now" '{"reason": "shut by the owner; git status in its worktree did not end in 60 s", "kept": "kept/k"}'
  cardrecline "$p-2" 2 blocked "$now" '{"reason": "test: the tests failed", "kept": "kept/k"}'
  cardrecline "$p-3" 3 blocked "$now" '{"reason": "shut by the engine", "kept": "kept/k"}'
  got=$(keptread | jq -c '.recordsNow.blocked | map(.card)')
  [ "$got" = "[\"$p-2\"]" ] || fail "the kept snapshot's recordsNow.blocked between the two steps of a shut: $got"
  got=$(loop snapshot --fresh | jq -c '[(.needsYou.blocked | map(.card)), (.health.blocked | map(.card))]')
  [ "$got" = "[[\"$p-2\"],[\"$p-2\"]]" ] || fail "the snapshot's needsYou.blocked and health.blocked between the two steps of a shut: $got"
  got=$(loop health | jq -c '.blocked | map(.card)')
  [ "$got" = "[\"$p-2\"]" ] || fail "conveyor.sh health's blocked between the two steps of a shut: $got"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl needsaskpass'
  got=$(jq -rs 'map(.id | strings | select(startswith("blocked-"))) | unique | join(" ")' "$T/$CASE/ledger.jsonl" 2>&1)
  [ "$got" = "blocked-$p-2" ] || fail "needsask() asked the owner about: $got: $(cat "$T/$CASE/run.out")"
}

h5writer() { ZYG_LOOP='' loop snapshot > /dev/null || fail "snapshot refresh failed"; }

# Bug it catches: flaky.json (flakyreopened(), lib/flaky.sh) and release.hold (relhold(), lib/push.sh) are written
# with no input folder dated, and snapinputs() did not name them: on an idle belt the refresh kept the
# snapshot that showed the case off, or the queue with no release wait, for up to SNAPIDLE seconds.
t_h5inputs() {
  local -x TZ
  TZ=$(hourmid)
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  writerkept 120
  echo '{}' > "$ST/flaky.json" || fail "flaky.json could not be written"
  h5writer; [ "$(jq -r '.kept // false' "$ST/snapshot.json")" = false ] || fail "the writer kept the snapshot after flaky.json changed"
  writerkept 120
  echo 1.9.0 > "$ST/release.hold" || fail "release.hold could not be written"
  h5writer; [ "$(jq -r '.kept // false' "$ST/snapshot.json")" = false ] || fail "the writer kept the snapshot after release.hold changed"
}

# Bug it catches: a case kept off since its flaky issue closed has an entry newer than the kept closing, so each
# GitHub ask (flakyreopened()) reads that closing again, finds the same one, and wrote the same record: flaky.json, an
# input of the kept snapshot, then made each ask's snapshot due. A record that reads the same is not written.
t_h5flakysame() {
  setup '[]'
  local c='tests/a.test.sh: one' at='2026-01-02T00:00:00Z' i
  jq -cn --arg c "$c" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg at "$at" '{entries: [{case: $c, source: "board", note: "kept off", time: $t}],
    filed: [{case: $c, issue: 9, closedAt: $at}]}' > "$ST/flaky.json" \
    && echo CLOSED > "$STUB/state.9" && echo "$at" > "$STUB/closedAt.9" || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # sourced by the stub's issue view: it marks that GitHub was asked for an issue's state
  printf '%s\n' ': > "$STUB/viewed"' > "$STUB/view-cmd" || fail "the view hook could not be written"
  i=$(ls -i "$ST/flaky.json")
  loop snapshot --fresh > /dev/null || fail "the snapshot failed"
  [ -e "$STUB/viewed" ] || fail "the GitHub ask did not read #9's closing again"
  [ "$(ls -i "$ST/flaky.json")" = "$i" ] || fail "the GitHub ask wrote flaky.json again with the same record: $(cat "$ST/flaky.json")"
}

# Bug it catches: a refresh cut SNAPLOG (snaplogkeep()) while a build or a GitHub ask, which write to it,
# went on: a line one appended between that writer's read and its rewrite (an adopt that ran out of time) was lost.
# The case holds the build lock, as a build does, then the GitHub ask's lock, as an ask does: the writer cuts
# nothing. With no lock held, the next writer cuts it.
t_h5logkeep() {
  local a n
  writersetup
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  seq 600 > "$ST/snapshot.json.log" || fail "the log could not be written"
  writerkept 120
  exec {a}>>"$ST/snapshot.json.lock" && flock "$a" || fail "the build lock could not be held"
  h5writer; exec {a}>&-
  n=$(wc -l < "$ST/snapshot.json.log")
  [ "$n" -ge 600 ] || fail "the writer cut the log to $n lines while a build held the lock"
  writerkept 120
  exec {a}>>"$ST/snapgh.lock" && flock "$a" || fail "the GitHub ask's lock could not be held"
  h5writer; exec {a}>&-
  n=$(wc -l < "$ST/snapshot.json.log")
  [ "$n" -ge 600 ] || fail "the writer cut the log to $n lines while a GitHub ask held its lock"
  writerkept 120
  h5writer
  n=$(wc -l < "$ST/snapshot.json.log")
  [ "$n" -le 500 ] || fail "with no lock held, the writer left the log at $n lines"
}
