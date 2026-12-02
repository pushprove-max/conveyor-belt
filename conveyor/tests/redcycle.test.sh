#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a main-red fix card whose failures are all main's goes on as passed when each is a case an open other
# entry holds; else (a case of its own entry or one no open other entry holds, or its run left some files not run or
# a file ran out of time) its failure goes to a fix round, and it never waits for main (cardland.sh cardfailed(),
# redelse()). So does a Tests page card about the file of a case it fails on main (redfix.sh redtacard()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/redcycle.sh"

# Bug it catches: fix card cA failed only b.test: two, entry B's case, and waited for main; cB, entry B's fix card,
# failed only a.test: one, cA's case, and waited too. Each waited for the other to land, and the belt stood still. A
# fix card whose failures are all other entries' cases makes main no worse: it goes on as passed, and does not wait.
# Also catches: b.test: two joined entry A when cA's own run found it on entry A's commit; read as entry A's own case,
# it held cA waiting all the same.
t_redcycle() {
  redcycle 'b.test: two'
  ! grep -q '^waited for main' "$T/$CASE/run.out" || fail "fix card cA, failing only b.test: two (entry B's case, which fails on main), waited for main: $(tr '\n' '|' < "$T/$CASE/run.out")"
  grep -qx 'go= rc=0 repaired=every case it still fails fails on main too, and each is a case of another entry, none a case it fixes (b.test: two): it does not wait for main; their own fix cards fix them' "$T/$CASE/run.out" \
    || fail "fix card cA, failing only b.test: two (entry B's case), did not go on as passed with its reason: $(tr '\n' '|' < "$T/$CASE/run.out")"
}

# Bug it catches: a fix card that still fails a case of its own entry goes on as passed, and lands with its own case
# not fixed. Also catches: it waited for main, which its own entry holds red, for good.
t_redcycleown() {
  redcycle 'a.test: one'
  fixround "failing a.test: one (its own entry's case, which fails on main)"
}

# Bug it catches: a run that stopped at its first failure (rules.failfast) left c.test.sh not run, so no verdict names
# its cases; the card went on as passed and landed with a failure its test step never reached.
t_redcyclenotrun() {
  redcycle 'b.test: two' '{"notRun": ["c.test.sh"]}'
  fixround 'failing only b.test: two with c.test.sh not run'
}

# Bug it catches: a problem of the host kept c.test.sh from starting (testfails() host, which it leaves out of
# notRun), so no verdict names its cases; the card went on as passed and landed with a selected file that never ran.
t_redcyclehost() {
  redcycle 'b.test: two' '{"host": ["c.test.sh"]}'
  fixround 'failing only b.test: two with c.test.sh not started for a host problem'
}

# Bug it catches: c.test: three, which cA's own run found failing on entry A's commit (by cA), was read as another
# entry's case though no other entry holds it; cA went on as passed and landed with it unfixed, and no fix card was
# left to fix it.
t_redcycleonly() {
  redcycle 'c.test: three'
  fixround "failing c.test: three (found by cA on its own entry's commit, held by no other entry)"
}

# Bug it catches: b.test: two failed on main again after entry B's fix card cB landed, and cA's own run found it on
# entry A's commit (by cA). Entry B, landed, stays in the record and still names the case, so cA went on as passed
# and landed with b.test: two failing and no open fix card left for it. Also catches: it waited for main for good, as
# no other card was left to change main.
t_redcyclelanded() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'b.test: two' '' 'append "$(line cB 0 landed ok "{\"sha\":\"2222\"}")" || echo "the landed line of cB could not be written"'
  fixround 'failing b.test: two (found by cA, held by no other entry but B, whose card cB landed)'
}

# Bug it catches: cA's run ran out of time in d.test, and main failed a case of d.test, so the time-out's verdict was
# main, its case the bare file name d.test, which entry B holds as a push's run named it. cA went on as passed (rc 0
# on a run that timed out) and could land a change that makes d.test run past its limit.
t_redcycletimeout() {
  redcycle 'd.test' '{"timeout": {"sec": 60, "file": "d.test"}, "stopped": ["d.test"]}'
  fixround "its run out of time in d.test (entry B's case, failing on main)"
}

# Bug it catches (follow-up of #1813): the Foreman's fix for a red main is a Tests page card ($TACARDS) that no entry
# of the main-red record names. Its first patch left a.test: one failing on main and in its worktree, so redelse()
# returned 1 and it waited for main: for its own repair, with nothing to end that wait. Card cT, the Tests page card
# about a.test (and a.test listed for another card too), goes to a fix round.
t_redcycletests() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'a.test: one' '' 'c=cT; mkdir -p "${TACARDS%/*}"; echo "{\"cards\": [{\"file\": \"a.test\", \"card\": \"c9\"}, {\"file\": \"a.test\", \"card\": \"cT\"}]}" > "$TACARDS"'
  fixround 'the Tests page card cT about a.test, failing a.test: one (on main too)'
}

# Bug it catches (a self-heals finding): redelse() read only the first verdict. Card cT, the Tests page card about
# b.test, fails a.test: one and b.test: two, both on main too, a.test's verdict first: read so, it waited for main on
# its own repair.
t_redcycletestssecond() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'a.test: one|b.test: two' '' 'c=cT; mkdir -p "${TACARDS%/*}"; echo "{\"cards\": [{\"file\": \"b.test\", \"card\": \"cT\"}]}" > "$TACARDS"'
  fixround 'the Tests page card cT about b.test, failing a.test: one, then b.test: two (both on main too)'
}

# Bug it catches (a self-heals finding): redelse() read only the first verdict. Fix card cA fails b.test: two (entry
# B's case), then a.test: one (its own entry's case), both on main too: read so, it went on as passed and landed with
# its own case not fixed.
t_redcycleownsecond() {
  redcycle 'b.test: two|a.test: one'
  fixround 'failing b.test: two (entry B'"'"'s case), then a.test: one (its own entry'"'"'s case), both on main too'
}

# Bug it catches: the exemption of t_redcycletests taken too wide. Card cT, a Tests page card about z.test, failing
# only a.test: one (on main too), is not the fix for that case: it waits for main to change on it, with no fix round.
t_redcycletestsother() {
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  redcycle 'a.test: one' '' 'c=cT; mkdir -p "${TACARDS%/*}"; echo "{\"cards\": [{\"file\": \"z.test\", \"card\": \"cT\"}, {\"file\": \"a.test\", \"card\": \"c9\"}]}" > "$TACARDS"'
  grep -qx 'waited for main on a.test: one' "$T/$CASE/run.out" && ! grep -qx 'a fix session ran' "$T/$CASE/run.out" \
    || fail "the Tests page card cT about z.test, failing only a.test: one (on main too), did not wait for main, or had a fix round: $(tr '\n' '|' < "$T/$CASE/run.out")"
}
