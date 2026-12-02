#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a test run started inside a card's build, fix or rebase session (its mark, CONVEYOR_CARD) holds at
# most the pack's tunables.sessionTestSlots of the machine's test slots at once (lib/slots.sh slot_session,
# slot_permit, slot_take). One session's run of 342 cases held about 12 slots while five other cards built, and the
# machine's load went from about 10 to 46. A run with no mark (the loop's test step) keeps its share.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"

# Six workers of a run, taken as the runner takes them (../conveyor.test.sh: slot_take, slot_mine in the worker,
# slot_free), from a free pool of 10 slots of the case's own (fewer on a machine with fewer cores), each holding its
# slot for 1 s, in the session of card <card> (none: no session's mark). Prints the most slots of the pool held at
# once, sampled every 0.05 s while the workers run; each worker that ran writes a line in $T/$CASE/ran. A machine of
# fewer than 4 cores cannot show a run above a cap of 2 or 3: it prints "few".
sixrun() { # [<card>] [whole]
  local d=$T/$CASE n p=0 i=0
  export XDG_CONFIG_HOME=$d/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 10, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the case's host file could not be written"
  CONVEYOR_CARD=${1:-} slot_pool || fail "the pool could not be read"
  [ "$SLOT_N" -ge 4 ] || { echo few; return 0; }
  # whole: the run is a whole suite's, which takes its turn, and a home slot of the pool, before its first worker.
  [ "${2:-}" != whole ] || slot_whole 2>/dev/null || fail "the whole-suite run could not take its turn"
  ( for _ in 1 2 3 4 5 6; do
      slot_take
      ( slot_mine; sleep 1; echo x >> "$d/ran" ) & # sleep: the worker holds its slot long enough to be counted
      slot_free
    done; wait; : > "$d/done" ) &
  while [ ! -e "$d/done" ] && [ $i -lt 600 ]; do n=$(slot_used); [ "$n" -le "$p" ] || p=$n; i=$((i + 1)); sleep 0.05; done
  [ -e "$d/done" ] || fail "the run's six workers did not end in 30 s"
  echo "$p"
}

# The issue's run: with the session's mark and the cap's default (no pack in the case's folder), never more than 2 slots at
# once, and all six workers still run. Without the cap this run held all six.
t_sessionslots() {
  local p
  p=$(sixrun c20261118T000000-test-1) || exit 1
  [ "$p" != few ] || return 0
  [ "$p" -le 2 ] || fail "a run in a card's session held $p test slots at once, not at most 2"
  [ "$p" -ge 1 ] || fail "a run in a card's session held no slot"
  [ "$(wc -l < "$T/$CASE/ran")" = 6 ] || fail "not every worker of the session's run ran: $(wc -l < "$T/$CASE/ran") of 6"
}

# A whole-suite run in a session (the issue's run: bash conveyor/conveyor.test.sh with no case named) holds at most 2
# slots too. Without a permit for the home slot slot_whole takes, its home turns and two permitted pool slots held 3.
t_sessionslotswhole() {
  local p
  p=$(sixrun c20261118T000000-test-1 whole) || exit 1
  [ "$p" != few ] || return 0
  [ "$p" -le 2 ] || fail "a whole-suite run in a card's session held $p test slots at once, not at most 2"
  [ "$(wc -l < "$T/$CASE/ran")" = 6 ] || fail "not every worker of the session's whole-suite run ran: $(wc -l < "$T/$CASE/ran") of 6"
}

# A run with no session's mark (the loop's own test step, the check on main, a release) keeps its share: the same run
# holds more than 2 slots at once. Without this, a cap on every run would pass t_sessionslots.
t_sessionslotsoff() {
  local p
  p=$(sixrun) || exit 1
  [ "$p" != few ] || return 0
  [ "$p" -gt 2 ] || fail "a run with no session's mark held at most $p test slots at once: it lost its share"
}

# The cap is the pack's tunables.sessionTestSlots, read from the checkout the run starts in: set to 3 there, the run
# holds 3 at once, not the default 2.
t_sessionslotspack() {
  local p d=$T/$CASE/p
  git init -q "$d" && mkdir -p "$d/.conveyor" && jq '.tunables.sessionTestSlots = 3' "$SRC/lib/test-pack.json" > "$d/.conveyor/project.json" \
    || fail "the case's checkout could not be made"
  cd "$d" || fail "no checkout"
  p=$(sixrun c20261118T000000-test-1) || exit 1
  [ "$p" != few ] || return 0
  [ "$p" = 3 ] || fail "a run in a session whose pack sets sessionTestSlots to 3 held $p test slots at once, not 3"
}

# A whole-suite run in a session that waits for a permit of its session's (both held by other runs of the session)
# makes no other run wait: a whole-suite run with no mark that asks after it (the check on main) takes its turn at once.
# When the session's run asked for its turn before it had a permit, its empty ticket held the check on main back
# until the session's other runs ended, while turns and slots were free.
t_sessionslotsqueue() {
  local d=$T/$CASE c=$T/$CASE/slots/session/c20261118T000000-test-1 i=0
  export XDG_CONFIG_HOME=$d/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$c" && echo "{\"testSlots\": 10, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && : > "$c/1" && : > "$c/2" || fail "the case's host file or permits could not be made"
  # The session's other runs: a process of its own holds both permits, so the runs below do not inherit their locks.
  ( exec 7>>"$c/1" 8>>"$c/2"; flock 7 && flock 8 && : > "$d/held"; wait_until '[ -e "$d/release" ]' ) &
  while [ ! -e "$d/held" ] && [ $i -lt 100 ]; do i=$((i + 1)); sleep 0.05; done
  [ -e "$d/held" ] || fail "the session's permits could not be held"
  ( CONVEYOR_CARD=c20261118T000000-test-1 slot_pool && slot_whole 2>/dev/null && : > "$d/session" ) &
  sleep 1 # sleep: the session's run asks first; it waits on a permit and leaves nothing to see while it waits
  ( slot_pool && slot_whole 2>/dev/null && : > "$d/main" ) &
  i=0; while [ ! -e "$d/main" ] && [ $i -lt 200 ]; do i=$((i + 1)); sleep 0.05; done
  : > "$d/release"
  [ -e "$d/main" ] || fail "a whole-suite run with no mark waited for its turn behind a session's run that waited for a permit"
  i=0; while [ ! -e "$d/session" ] && [ $i -lt 200 ]; do i=$((i + 1)); sleep 0.05; done
  [ -e "$d/session" ] || fail "the session's whole-suite run did not take its turn once a permit was free"
}

# Bug: the Board's full test run (lib/fulltest.sh fullrun()) held the control record's suiteAtOnce of files at most,
# but the engine's runner took a slot of the free pool for each case of its case files, so a run with suiteAtOnce 4
# held every slot of the pool. fullrun() runs here, called direct, the real suite (.conveyor/test-full.sh) on a fixture
# checkout of the real engine with two case files of six cases each, with the pack's test settings of this project
# (the test cache and a run of each file alone, as the Board's run has them). The run holds its home slot (tests())
# from before its first case to after its last, and its cases each hold a slot of the pool or a turn on the home slot.
# Each case counts the pool's slots held as it starts and again before it ends, under one lock, and a case on a slot of
# the pool gives that slot back (flock -u) under that lock: no slot is given back while a count runs, so each slot a
# count sees was held when the count ended, and a count is never above the slots held at one time. Without the run's
# budget it held 6: the suite runs one file at a time, and each of a file's six cases held a slot (one a turn on the
# home slot).
# The real suite and engine runner: the budget is read where they take their slots (lib.sh's slot_pool, run_case's
# slot_take), which no direct call of those functions shows to keep to it.
t_fullslots() {
  local d=$T/$CASE p f i c
  export XDG_CONFIG_HOME=$d/config FSLOTS=$d
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 10, \"testSlotsDir\": \"$d/slots\", \"testTmpMB\": 256}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the case's host file could not be written"
  slot_pool || fail "the pool could not be read"
  [ "$SLOT_N" -ge 5 ] || return 0 # a pool of 4 slots or fewer cannot show a run above 4
  setup '[]'
  ftengine "$R" || fail "the suite and engine could not be put in the fixture"
  # fxcount: the slots held, counted under the lock. A case's slot is a descriptor (CONVEYOR_TEST_SLOT), given back by
  # the case itself, or a turn on the run's home slot (<descriptor>.t, slots.sh slot_take), which the run gives back at its end.
  c='fxcount() { exec {l}>>"$FSLOTS/count.lock" && flock "$l" && slot_used >> "$FSLOTS/used"; }'
  c+=$'\nfxhold() { fxcount && exec {l}>&- && sleep 1 && fxcount && { [[ $CONVEYOR_TEST_SLOT =~ ^[0-9]+(\.t)+$ ]] || { [[ $CONVEYOR_TEST_SLOT =~ ^[0-9]+$ ]] && flock -u "$CONVEYOR_TEST_SLOT"; }; } || fail "the case could not count the slots held or give its own slot ($CONVEYOR_TEST_SLOT) back"; exec {l}>&-; }' # sleep: each case holds its slot 1 s, so the cases run side by side and are counted together
  # Each case file starts as this one does, so it runs its cases when the suite runs it alone (test.fullPerFile).
  for f in a b; do
    { echo '# timeout: 60'; grep -A1 '^\[ "${BASH_SOURCE\[0\]}" != "$0" \]' "$SRC/tests/sessionslots.test.sh"; echo "$c"
      for i in 1 2 3 4 5 6; do echo "t_fx$f$i() { fxhold; }"; done; } > "$R/conveyor/tests/$f.test.sh"
  done
  # conveyor/ and .conveyor/ are ignored in the fixture's main (lib.sh fixture): the suite's files are added by name.
  git -C "$R" add -f conveyor .conveyor/test-full.sh .conveyor/test-share.sh && git -C "$R" commit -qm 'the suite and engine' \
    && jq -c '.suiteAtOnce = 4' "$ST/control.json" > "$d/c.new" && mv "$d/c.new" "$ST/control.json" \
    && tune ".test += $(jq -c '.test | {full, cache, fullPerFile}' "$SRC/../.conveyor/project.json")" || fail "the case's suite could not be written"
  # With no slot of the outer run's (CONVEYOR_TEST_SLOT and the rest unset), as the Board's run holds none.
  ( unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_TEST_POOL CONVEYOR_TEST_LOG; cd "$R" \
    && fx_load 'deps() { :; }; suitereuse() { return 1; }; suiterec() { :; }; suitekeep() { return 1; }
      fullrun run "$(git rev-parse HEAD)" "bash .conveyor/test-full.sh" ""' ) > "$d/run.out" 2>&1
  [ "$(ftl .state)" = '"passed"' ] || fail "the full run did not pass: $(ftl .) $(tail -c 2000 "$d/run.out")"
  [ "$(wc -l < "$d/used")" = 24 ] || fail "not every case of the run's two case files counted twice: $(wc -l < "$d/used") of 24"
  p=$(sort -n "$d/used" | tail -n 1)
  [ "$p" -le 4 ] || fail "a full run with suiteAtOnce 4 held $p test slots at once, not at most 4: $(tr '\n' ' ' < "$d/used")"
  [ "$p" -ge 2 ] || fail "a full run with suiteAtOnce 4 held one test slot at most: its budget gave it no slot of the pool"
}

# A run's budget it cannot read is refused, with the value it was given, and no slot is taken: a run that took a value
# it half read (no tag, a count with a sign, no pool folder) as no budget would hold the whole pool again. A budget of
# 0 permits (a run with suiteAtOnce 1) is read: its workers keep to its home slot. Bug it catches too: a full run's
# budget held a test's pool of its own (.conveyor/test-full-pool.test.sh, CONVEYOR_TEST_POOL) to the run's permits, so
# that test's two-slot pool ran one worker at a time; a budget of another pool's folder holds this one to nothing.
t_fullslotsbad() {
  local d=$T/$CASE v out
  export XDG_CONFIG_HOME=$d/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 2, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the case's host file could not be written"
  for v in '' 3 '3:' ':run' '-1:run' '3:a/b' '3:run x' '3:run' '3:run:' '3:run:slots' ":run:$d/slots" "3:a/b:$d/slots"; do
    out=$(CONVEYOR_TEST_BUDGET=$v slot_pool 2>&1) && fail "slot_pool with CONVEYOR_TEST_BUDGET='$v' did not fail"
    [[ $out == *"CONVEYOR_TEST_BUDGET is '$v'"* ]] || fail "slot_pool with CONVEYOR_TEST_BUDGET='$v' did not name it: $out"
  done
  CONVEYOR_TEST_BUDGET=0:run:$d/slots slot_pool || fail "slot_pool with CONVEYOR_TEST_BUDGET='0:run:$d/slots' failed"
  [ "$SLOT_CAP" = "$d/slots/budget/run" ] && [ "$SLOT_CAPN" = 0 ] || fail "CONVEYOR_TEST_BUDGET='0:run:$d/slots' gave the permits $SLOT_CAP, $SLOT_CAPN of them"
  ! slot_permit || fail "CONVEYOR_TEST_BUDGET='0:run:$d/slots' gave a permit for a slot of the pool"
  CONVEYOR_CARD='' CONVEYOR_TEST_BUDGET=0:run:$d/other slot_pool || fail "slot_pool with CONVEYOR_TEST_BUDGET='0:run:$d/other' failed"
  [ -z "$SLOT_CAP" ] && [ "$SLOT_CAPN" = 0 ] || fail "CONVEYOR_TEST_BUDGET='0:run:$d/other', of another pool, held the pool $d/slots to the permits $SLOT_CAP"
  # slot_budget, fullrun()'s budget: a slot count it cannot read stops the run, never runs it with no budget or none
  # to take; a good one is read with no budget set (a bad one set does not stop it) and cuts the tag to a name.
  for v in '' 0 x 4.5 '4 4'; do
    out=$(slot_budget "$v" run) && fail "slot_budget with the slot count '$v' did not fail: $out"
    [[ $out == *"'$v'"* ]] || fail "slot_budget with the slot count '$v' did not name it: $out"
  done
  out=$(CONVEYOR_TEST_BUDGET=bad slot_budget 4 'a/b') && [ "$out" = "3:a_b:$d/slots" ] || fail "slot_budget 4 a/b gave '$out', not 3:a_b:$d/slots"
}

# Bug caught (#2529): the Board's full run started its next file while a card's test run waited for a slot, so the
# card waited behind the whole suite. A test run's ask (slot_ask) says whose it is (its budget's tag) and, once the run
# holds its slot, that it is served (slot_served); slot_askwaits is the full run's check before each file. It waits
# only for an ask held, not served and not of its own tag; an ask it cannot read is named by its line and waits.
t_fullasks() {
  local d=$T/$CASE a fd c want f
  unset CONVEYOR_TEST_BUDGET CONVEYOR_CARD
  export XDG_CONFIG_HOME=$d/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 2, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the case's host file could not be written"
  slot_pool || fail "the pool could not be read"
  ! slot_askwaits full 2> "$d/err" && [ ! -s "$d/err" ] || fail "with no ask, the full run waited: $(cat "$d/err")"
  # A card's ask (no budget: its tag is empty) waits until it is served.
  slot_ask && a=$SLOT_ASKF || fail "slot_ask made no ask"
  [ "$(cat "$a")" = $'tag\t' ] || fail "the card's ask $a holds '$(cat "$a")', not its empty tag"
  slot_askwaits full || fail "a card's ask with no slot yet did not make the full run (tag full) wait"
  slot_served
  [ "$(cat "$a")" = $'tag\t\nserved' ] || fail "the served ask $a holds '$(cat "$a")'"
  ! slot_askwaits full || fail "a served ask still made the full run wait"
  slot_unask
  # The full run's own ask (its tests(), its runs alone) carries its tag and never makes it wait.
  CONVEYOR_TEST_BUDGET=1:full:$d/slots slot_pool && [ "$SLOT_TAG" = full ] && slot_ask || fail "the full run's ask could not be made (tag '$SLOT_TAG')"
  [ "$(cat "$SLOT_ASKF")" = $'tag\tfull' ] || fail "the full run's ask holds '$(cat "$SLOT_ASKF")', not its tag"
  ! slot_askwaits full || fail "the full run waited for its own ask"
  slot_askwaits other || fail "another budget's run (tag other) did not wait for the full run's ask"
  slot_unask
  # An ask no process holds (its run was killed) counts for nothing.
  f=$d/slots/asks/99999999; printf 'tag\t\n' > "$f"
  ! slot_askwaits full || fail "an ask no process holds made the full run wait"
  # Held asks in shapes it cannot read: each named by its line, and each waits.
  exec {fd}>> "$f"; flock "$fd"
  for c in '' $'x\n' $'tag\ta/b\n' $'tag\tfull\nlater\n' $'tag\tfull\nserved\nmore\n'; do
    case $c in '') want="$f is empty" ;; x*) want="$f, line 1, is 'x'" ;; *a/b*) want="$f, line 1, is 'tag"$'\t'"a/b'" ;;
      *later*) want="$f, line 2, is 'later'" ;; *) want="$f, line 3, is 'more'" ;; esac
    printf '%s' "$c" > "$f"
    slot_askwaits full 2> "$d/err" && grep -qF "$want" "$d/err" || fail "the held ask '$c' did not wait, named by its line ($want): $(cat "$d/err")"
  done
  exec {fd}>&-
}
