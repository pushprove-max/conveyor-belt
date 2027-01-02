#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the Done-when line of a case on an area's flaky issue (flakyunline(), lib/flaky.sh), taken out when the
# case leaves the issue: dropped by flakyprune(), or not added by flakybundle() as its comment was refused.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (review E5 of self-heals entry h22eef41395c4): #9 was filed for `gone.test.sh: x` (its body opens with
# that case), whose Done-when line names no case; a.test.sh was added to it later. flakyprune() dropped the gone case
# but left its unnamed line on #9, so the builder was still asked to make the removed case reliable. The line goes;
# a.test.sh's line stays. The body of t_flakybundleleft has the line as it was filed before #4813.
t_flakyprunefirst() {
  setup '[]'
  local f="- The case fails no more for the cause found." a='- `a.test.sh` fails no more for the cause found.'
  jq -cn '{entries: [], filed: [{case: "gone.test.sh: x", issue: 9, area: "other"}, {case: "a.test.sh", issue: 9, area: "other"}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn --arg f "$f" --arg a "$a" '{number: 9, title: "Flaky test: gone.test.sh: x fails at random", labels: [],
      body: "The test case `gone.test.sh: x` failed and then passed.\n\n## Done when\n\($f)\n\($a)"}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  fx_in 'flakyprune'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = "The test case \`gone.test.sh: x\` failed and then passed."$'\n\n## Done when\n'"$a" ] \
    || fail "#9 kept the unnamed Done-when line of the dropped first case, or lost a.test.sh's (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
}

# Bug it catches (review E4 of self-heals entry h7d94d660679a): an earlier ask left `b.test.sh: two`'s Done-when line on
# #9, its comment refused (a note the privacy check refuses). The next ask found the line there, so it wrote no body,
# and when the comment was refused again it put back the body as it read it, line and all: the line stayed on #9 with
# no filed item. The line goes, and the case is not on #9. Neither body editor may expose the body in jq's arguments.
t_flakybundleleft() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", labels: [],
      body: "Fix it.\n\n## Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause."}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/comment-cmd" # stub: a comment the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq() { local a; for a; do [[ $a != *"Fix it."* ]] || printf "%s\n" "$a" >> "$T/$CASE/argv"; done; command jq "$@"; }
    flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ ! -e "$T/$CASE/argv" ] || fail "#9's body was given to jq as an argument: $(cat "$T/$CASE/argv")"
  [ "$RC" != 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.' ] \
    && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[]' ] \
    || fail "a refused comment left the line an earlier ask wrote on #9, or the case on it (rc $RC): $(jq -r .body "$STUB/filed"; cat "$ST/flaky.json" "$T/$CASE/run.out")"
}

# Bug it catches (self-heals h25795a1c5319): redclosed() called flaky() -> flakyfile() while locked() still held the
# card records lock ($STATE), blocking every other card from writing records during GitHub issue creation. Both real
# callers (greenclose and rednochange) must release $STATE's lock before flakyfile() calls gh.
t_redflakylock() {
  setup '[]'
  local c='a.test.sh: one' t sha w1 w2
  printf -v t '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  sha=$(git -C "$R" rev-parse HEAD)
  w1="$T/$CASE/w1" w2="$T/$CASE/w2"
  git -C "$R" worktree add -q --detach "$w2" HEAD || fail "worktree could not be made"
  echo 'if flock -n "$STATE" true 2>/dev/null; then echo free >> "$STUB/lock-during-gh"; else echo held >> "$STUB/lock-during-gh"; fi' > "$STUB/create-cmd" # stub: probes $STATE lock during gh issue create
  # Caller 1: greenclose() (lib/card.sh)
  jq -cn --arg c "$c" --arg t "$t" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}], filed: []}' > "$ST/flaky.json" \
    && jq -cn --arg s "$sha" --arg c "$c" '{reds: [{sha: $s, card: "c1", cases: [{case: $c, file: "a.test.sh"}]}]}' > "$ST/mainred.json" \
    && echo "Main is no longer red for a.test.sh: one: it passes on main at ${sha:0:12}, so the card closes as already done." > "$w1.unfixed" \
    || fail "the greenclose fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export STATE
    REDSHA="'"$sha"'" REDRAN=$(redcases c1) REDPASS='\''["'"$c"'"]'\''
    clean() { :; }
    greenclose c1 0 "'"$w1"'"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/lock-during-gh" 2>/dev/null)" = free ] \
    || fail "greenclose() held \$STATE lock while flakyfile() called gh (rc $RC): $(cat "$STUB/lock-during-gh" 2>&1; cat "$T/$CASE/run.out")"
  # Caller 2: rednochange() (lib/redfix.sh)
  rm -f "$STUB/lock-during-gh" "$STUB/filed"
  jq -cn --arg c "$c" --arg t "$t" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}], filed: []}' > "$ST/flaky.json" \
    && jq -cn --arg s "$sha" --arg c "$c" '{reds: [{sha: $s, card: "c2", cases: [{case: $c, file: "a.test.sh"}]}]}' > "$ST/mainred.json" \
    || fail "the rednochange fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export STATE
    redproof() { REDSHA="'"$sha"'" REDRAN=$(redcases c2) REDPASS='\''["'"$c"'"]'\''
      echo "Main is no longer red for a.test.sh: one: it passes on main at '"${sha:0:12}"', so the card closes as already done." > "$2.unfixed"; return 3; }
    clean() { :; }
    rednochange c2 0 "'"$w2"'" "no change" "words"'
  git -C "$R" worktree remove -f "$w2" 2>/dev/null || :
  [ "$RC" = 0 ] && [ "$(cat "$STUB/lock-during-gh" 2>/dev/null)" = free ] \
    || fail "rednochange() held \$STATE lock while flakyfile() called gh (rc $RC): $(cat "$STUB/lock-during-gh" 2>&1; cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals h92cb1c1a0381): redclosed() logged two write errors when flaky() could not write $FLAKY,
# and wrongly logged "the flaky-test record could not be written" when flakyput() saved the entries and only gh failed.
t_redflakyerr() {
  setup '[]'
  local c='a.test.sh: one' t sha w out
  printf -v t '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  sha=$(git -C "$R" rev-parse HEAD)
  w="$T/$CASE/w"
  # Case 1: flaky() cannot lock/write $FLAKY -> exactly one write-error line on stderr.
  rm -rf "$ST/flaky.json.lock" && mkdir -p "$ST/flaky.json.lock" \
    && jq -cn --arg s "$sha" --arg c "$c" '{reds: [{sha: $s, card: "c1", cases: [{case: $c, file: "a.test.sh"}]}]}' > "$ST/mainred.json" \
    && echo "Main is no longer red for a.test.sh: one, so the card closes as already done." > "$w.unfixed" \
    || fail "the unwritable flaky fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'REDSHA="'"$sha"'" REDRAN=$(redcases c1) REDPASS='\''["'"$c"'"]'\''
    clean() { :; }
    greenclose c1 0 "'"$w"'"'
  rmdir "$ST/flaky.json.lock" 2>/dev/null || :
  out=$(grep 'flaky-test record' "$T/$CASE/run.out" || :)
  [ "$RC" = 0 ] && [ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] \
    && [[ $out == *"conveyor: card c1: the flaky-test record could not be written: $c"* ]] \
    || fail "write failure did not log exactly one card write-error line (rc $RC): $out"
  # Case 2: flakyput() saves entries, then gh issue create fails -> entries saved, no "could not be written" line.
  echo 'echo "HTTP 500: Internal Server Error" >&2; exit 1' > "$STUB/create-cmd" # stub: gh refuses issue creation after entries are saved
  jq -cn --arg c "$c" --arg t "$t" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}], filed: []}' > "$ST/flaky.json" \
    && jq -cn --arg s "$sha" --arg c "$c" '{reds: [{sha: $s, card: "c2", cases: [{case: $c, file: "a.test.sh"}]}]}' > "$ST/mainred.json" \
    || fail "the gh-fail fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'REDSHA="'"$sha"'" REDRAN=$(redcases c2) REDPASS='\''["'"$c"'"]'\''
    clean() { :; }
    greenclose c2 0 "'"$w"'"'
  [ "$RC" = 0 ] && [ "$(jq -r '[.entries[] | select(.source == "c2")] | length' "$ST/flaky.json")" = 1 ] \
    && ! grep -q 'could not be written' "$T/$CASE/run.out" \
    && grep -q 'flaky' "$T/$CASE/run.out" \
    || fail "gh filing failure misreported a write error or dropped saved entries (rc $RC): $(cat "$T/$CASE/run.out"; cat "$ST/flaky.json")"
}

# Bug it catches (F1): flaky() treated a damaged or non-object flaky.json as {}, overwriting earlier entries and filed
# issues. Damaged files must fail with a message and keep their bytes; a missing file still creates the record.
t_flakybadrecord() {
  setup '[]'
  local bad
  for bad in '{broken' '[]'; do
    printf '%s\n' "$bad" > "$ST/flaky.json" || fail "could not write damaged flaky.json"
    fx_in 'flaky s1 '\''[{"case":"a.test.sh: one"}]'\'' nofile'
    [ "$RC" != 0 ] && grep -q 'flaky-test record could not be read' "$T/$CASE/run.out" \
      && [ "$(cat "$ST/flaky.json")" = "$bad" ] \
      || fail "flaky() did not refuse damaged record ($bad) or changed it (rc $RC): $(cat "$ST/flaky.json"; cat "$T/$CASE/run.out")"
  done
  rm -f "$ST/flaky.json"
  fx_in 'flaky s1 '\''[{"case":"a.test.sh: one"}]'\'' nofile'
  [ "$RC" = 0 ] && [ "$(jq -r '[.entries[].case] | join(",")' "$ST/flaky.json")" = 'a.test.sh: one' ] \
    || fail "flaky() did not create flaky.json when missing (rc $RC): $(cat "$ST/flaky.json" 2>&1; cat "$T/$CASE/run.out")"
  # Bug it catches (E10): a FIFO at flaky.json must fail immediately instead of blocking in jq under lock.
  rm -f "$ST/flaky.json" && mkfifo "$ST/flaky.json" || fail "could not create FIFO flaky.json"
  fx_in 'flaky s1 '\''[{"case":"a.test.sh: one"}]'\'' nofile'
  rm -f "$ST/flaky.json"
  [ "$RC" != 0 ] && grep -q 'flaky-test record could not be read' "$T/$CASE/run.out" \
    || fail "flaky() did not fail fast on FIFO flaky.json (rc $RC): $(cat "$T/$CASE/run.out")"
}
