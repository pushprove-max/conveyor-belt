#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the issues read together in one GraphQL question for each 100 (issuesread(), lib/partwait.sh) by the
# flaky-test record's writers (flakyclosed() through flaky(), flakyoff(); lib/flaky.sh) and by the release notes'
# issues (relnotes(), commands/release-prep.sh), each by a direct call.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh" # utcat(): a time in UTC, as the record keeps it
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"

# Test rules used to ask for each filed issue separately under the log lock.
t_ibtestrules() {
  setup '[]'
  tune '.test.rules.on = true'
  echo OPEN > "$STUB/state.9"
  echo CLOSED > "$STUB/state.10"
  echo 2020-01-01T00:00:00Z > "$STUB/closedAt.10"
  jq -cn '9,10 | {event:"filed",file:"\(.).test",issue:.,time:"2020-01-01T00:00:00Z"}' > "$ST/testrules.jsonl"
  fx_in 'testrulesmatches() { jq -cn "[9,10 | {file:(tostring + \".test\"),rule:\"failures\",measure:\"failed\",limit:1,values:{count:2,days:7},cards:[]}]"; }
    testrulespass preview'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/state-batch")" = "9 10" ] && [ ! -s "$STUB/state-viewed" ] &&
    grep -q "9.test: .*stopped by open" "$T/$CASE/run.out" && grep -q "10.test: .*would file" "$T/$CASE/run.out" ||
    fail "test rules did not use one batch for open and closed issues: $(cat "$T/$CASE/run.out")"
}

# A failed history query after a good list erased the owner's saved approval.
t_ibqueuehistory() {
  out5
  edits5 '[["n5","body of 5"],["o","body of 5\nVisible change approved: yes"]]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'asked >/dev/null || exit 1
    saved=$(<"$ISSUES")
    [[ $(jq -r ".[].queueYes.extra" "$ISSUES") == *"Visible change approved: yes"* ]] || exit 2
    gh() {
      if [[ $* == *userContentEdits* ]]; then echo history >&2; return 1; fi
      command gh "$@"
    }
    ! asked >/dev/null && [ "$saved" = "$(<"$ISSUES")" ] || exit 3
    ! relrev 5 "$RELBODIES/5.md"'
  [ "$RC" = 0 ] && grep -q "who wrote its approval lines" "$T/$CASE/run.out" &&
    grep -q "the issue reader tries again" "$T/$CASE/run.out" ||
    fail "failed history refresh replaced #5 or named the wrong retry: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3202): flakyclosed() read the issue of each case with one `gh issue view` after the other under the
# flaky-test record's lock. Sightings of two cases whose issues #9 and #10 closed ask GitHub one question naming both,
# and each closing time is kept; #10's answer is null with a timeout beside it, so #10 alone is read again (a fallback
# that took the null as unread would leave its time off; one that read #9 again would not save its call).
t_ibflakyclosed() {
  setup '[]'
  local a b
  a=$(utcat "$((EPOCHSECONDS - 7200))"); b=$(utcat "$((EPOCHSECONDS - 3600))")
  jq -cn '{entries: [], filed: [{case: "a.test.sh: one", issue: 9}, {case: "b.test.sh: two", issue: 10}]}' > "$ST/flaky.json" \
    && echo CLOSED > "$STUB/state.9" && echo "$a" > "$STUB/closedAt.9" && echo CLOSED > "$STUB/state.10" && echo "$b" > "$STUB/closedAt.10" \
    && echo 10 > "$STUB/state-batch-null" || fail "the fixture could not be written"
  fx_in 'flaky s1 "[{\"case\": \"a.test.sh: one\"}, {\"case\": \"b.test.sh: two\"}]" nofile'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/state-batch" 2>&1)" = '9 10' ] || fail "GitHub was not asked one question naming #9 and #10: $(cat "$STUB/state-batch" 2>&1)"
  [ "$(cat "$STUB/state-viewed" 2>&1)" = 10 ] || fail "#10 (null in the answer) was not the one issue read alone: $(cat "$STUB/state-viewed" 2>&1)"
  [ "$(jq -c '[.filed[] | [.issue, .closedAt]]' "$ST/flaky.json")" = "[[9,\"$a\"],[10,\"$b\"]]" ] \
    || fail "the closing times of #9 (batched) and #10 (read alone after a null answer) were not kept: $(cat "$ST/flaky.json")"
}

# Bug it catches (#3202): flakyoff() ran one `gh issue view` for each flaky case on every card test step. Card c7
# changes c.test.sh; a.test.sh's #9 is open, b.test.sh's #10 closed before its newest entry, d.test.sh's #12 closed
# after it, its answer null. One question names #9, #10 and #12, not #11 (c.test.sh's: the card's own file runs); a
# and b are kept off, and #10's closing time goes on the record. #12 is read alone after the null: closed, d runs (a
# null taken as unread would keep d off) and its closing time goes on the record too; no other issue is read alone.
t_ibflakyoff() {
  setup '[]'
  local a e d
  a=$(utcat "$((EPOCHSECONDS - 7200))"); e=$(utcat "$((EPOCHSECONDS - 60))"); d=$(utcat "$((EPOCHSECONDS - 10))")
  jq -cn --arg e "$e" '{entries: ([["a.test.sh: one"], ["b.test.sh: two"], ["c.test.sh: three"], ["d.test.sh: four"]] | map({case: .[0], source: "s1", time: $e})),
    filed: [{case: "a.test.sh: one", issue: 9}, {case: "b.test.sh: two", issue: 10}, {case: "c.test.sh: three", issue: 11}, {case: "d.test.sh: four", issue: 12}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && echo CLOSED > "$STUB/state.10" && echo "$a" > "$STUB/closedAt.10" && echo OPEN > "$STUB/state.11" \
    && echo CLOSED > "$STUB/state.12" && echo "$d" > "$STUB/closedAt.12" && echo 12 > "$STUB/state-batch-null" || fail "the fixture could not be written"
  fx_wt 'echo new > c.test.sh' c.test.sh old
  fx_in "flakyoff '$FXWT'"
  [ "$RC" = 0 ] || fail "flakyoff failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/state-batch" 2>&1)" = '9 10 12' ] || fail "GitHub was not asked one question naming #9, #10 and #12 alone: $(cat "$STUB/state-batch" 2>&1)"
  [ "$(cat "$STUB/state-viewed" 2>&1)" = 12 ] || fail "#12 (null in the answer) was not the one issue read alone: $(cat "$STUB/state-viewed" 2>&1)"
  [ "$(sort "$FXWT.rerun" 2>&1)" = $'off\ta.test.sh\tone\noff\tb.test.sh\ttwo\nok\ta.test.sh\tone\nok\tb.test.sh\ttwo' ] \
    || fail "a and b were not kept off alone (c is the card's own file; d's #12 closed after its entry): $(cat "$FXWT.rerun" 2>&1)"
  [ "$(jq -c '[.filed[] | select(.closedAt) | [.issue, .closedAt]]' "$ST/flaky.json")" = "[[10,\"$a\"],[12,\"$d\"]]" ] \
    || fail "the closing times of #10 and #12 (read alone after a null answer) did not go on the record: $(cat "$ST/flaky.json")"
}

# Card c7 changes c.test.sh and e.test.sh. The record names a case of a.test.sh (#9, open), of b.test.sh (#10, closed at
# $1 before the case's entry) and of c.test.sh (#11), and the whole file e.test.sh (#13).
ibscope() { # <closing time of #10>
  setup '[]'
  jq -cn --arg e "$(utcat "$((EPOCHSECONDS - 60))")" '{entries: (["a.test.sh: one", "b.test.sh: two", "c.test.sh: three"] | map({case: ., source: "s1", time: $e})),
    filed: [{case: "a.test.sh: one", issue: 9}, {case: "b.test.sh: two", issue: 10}, {case: "c.test.sh: three", issue: 11}, {case: "e.test.sh", issue: 13}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state" && echo CLOSED > "$STUB/state.10" && echo "$1" > "$STUB/closedAt.10" || fail "the fixture could not be written"
  fx_wt 'echo new | tee c.test.sh > e.test.sh' c.test.sh old e.test.sh old
}

# Bug it catches (#4708): testkeep() gave flakyoff() no list, so a card's test step read the issue of every flaky case.
# The card runs b.test.sh and c.test.sh: GitHub is asked for #10 alone, its closing time is kept, and only b's case is
# kept off (its entry is newer than the closing).
t_ibflakyscope() {
  local a; a=$(utcat "$((EPOCHSECONDS - 7200))")
  ibscope "$a"
  fx_in "p='' b='' t='' mw='' ob='' o='' TEST_FILES=\$'b.test.sh\nc.test.sh'; testkeep '$FXWT'"
  [ "$RC" = 0 ] || fail "testkeep failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/state-batch" ] && [ "$(cat "$STUB/state-viewed" 2>&1)" = 10 ] \
    || fail "GitHub was not asked for #10 alone, the one issue of the selected files: $(cat "$STUB/state-batch" "$STUB/state-viewed" 2>&1)"
  [ "$(sort "$FXWT.rerun" 2>&1)" = $'off\tb.test.sh\ttwo\nok\tb.test.sh\ttwo' ] || fail "b's case was not the one kept off: $(cat "$FXWT.rerun" 2>&1)"
  [ "$(jq -c '[.filed[] | select(.closedAt) | [.issue, .closedAt]]' "$ST/flaky.json")" = "[[10,\"$a\"]]" ] \
    || fail "the closing time of #10 did not go on the record: $(cat "$ST/flaky.json")"
}

# Bugs it catches (#4708): a selection with no flaky file still called flakyghall() (the real one, each call noted in
# $STUB/ghall) or asked GitHub; or the filter also left out the rows of
# the card's own files, so the `ok` line of c's case and the `pass` line of e.test.sh, each with no `off` line beside it
# to name it, kept them from running (#2906). The `off` line of c's aged-out case goes too; the `pass`
# line of z.test.sh, no flaky file, stays.
t_ibflakydisjoint() {
  ibscope "$(utcat "$((EPOCHSECONDS - 7200))")"
  printf '%s\n' $'ok\tc.test.sh\tthree' $'off\tc.test.sh\taged' $'pass\te.test.sh' $'pass\tz.test.sh' > "$FXWT.rerun"
  fx_in "eval \"real\$(declare -f flakyghall)\"; flakyghall() { echo \"\$2\" >> '$STUB/ghall'; realflakyghall \"\$@\"; }
    flakyoff '$FXWT' z.test.sh"
  [ "$RC" = 0 ] || fail "flakyoff failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/ghall" ] || fail "flakyghall was called with no flaky file selected, for: '$(cat "$STUB/ghall")'"
  [ ! -e "$STUB/state-batch" ] && [ ! -e "$STUB/state-viewed" ] || fail "GitHub was asked with no flaky file selected: $(cat "$STUB/state-batch" "$STUB/state-viewed" 2>&1)"
  [ "$(cat "$FXWT.rerun")" = $'pass\tz.test.sh' ] || fail "the lines of the card's own files did not go, or z's did: $(cat "$FXWT.rerun")"
}

# Bug it catches (#3202): relnotes() read each landed issue with one `gh issue view` after the other while it held the
# release. The commits since tag rb0 close #7, #5 and #9 (9 deleted): relnotes() asks them in one question and reads
# #9 alone, the one null; its issues are #5 and #7, and #9 is said unread, as each issue gh could not read was before.
# relstyle(), the next step, is replaced to print the issues relnotes() read and stop it there. relissues() given 7, 5
# and 9 gives 7 then 5, in the order given, not the answer's.
t_ibrelnotes() {
  setup '[]'
  local out=$T/$CASE/notes
  jq -cn '[{number: 5, title: "five", body: "b5"}, {number: 7, title: "seven", body: "b7"}]' > "$STUB/closed-issues.json" && echo 9 > "$STUB/deleted" \
    && git -C "$R" tag rb0 && git -C "$R" commit -q --allow-empty -m 'fix: a (#7)' && git -C "$R" commit -q --allow-empty -m $'fix: b\n\nCloses #5' \
    && git -C "$R" commit -q --allow-empty -m $'fix: c\n\nCloses #9' || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # $HERE and $iss are expanded in fx_in's shell
  fx_in 'eval "$(sed -n -e "/^relnotes() {/,/^}/p" -e "/^relissues() {/,/^}/p" "$HERE/commands/release-prep.sh")"
    # Release notes must ignore an old queue that disagrees with the tracker.
    echo "[{\"number\":7,\"title\":\"old\",\"body\":\"old\"}]" > "$ISSUES" && touch -d "1 hour ago" "$ISSUES" || exit 3
    relstyle() { printf "%s\n" "$iss"; return 1; }; relissues "$(printf "7\n5\n9")" > "'"$out"'.direct" || exit 3
    cd "'"$R"'" && relnotes 1.1.0 rb0 HEAD "'"$out"'"'
  [ "$RC" = 1 ] || fail "relnotes did not stop at the replaced relstyle (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/view-batch" 2>&1)" = $'5 7 9\n5 7 9' ] || fail "relissues and relnotes did not each ask one question: $(cat "$STUB/view-batch" 2>&1)"
  [ "$(cat "$STUB/viewed" 2>&1)" = $'9\n9' ] || fail "#9 (null in the answer) was not the one issue read alone: $(cat "$STUB/viewed" 2>&1)"
  [ "$(grep -v '^conveyor: ' "$T/$CASE/run.out")" = '[{"number":5,"title":"five","body":"b5"},{"number":7,"title":"seven","body":"b7"}]' ] \
    || fail "relnotes did not read #5 and #7 from the answer: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$out.direct" 2>&1)" = '[{"number":7,"title":"seven","body":"b7"},{"number":5,"title":"five","body":"b5"}]' ] \
    || fail "the issues are not 7 then 5: $(cat "$out.direct" 2>&1)"
  [ "$(grep -c '^conveyor: release-prep: issue #9 could not be read; the notes are written without it$' "$T/$CASE/run.out")" = 2 ] \
    || fail "deleted #9 was not said unread once a read: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E1): putting non-GitHub tracker dispatch inside shared issuesread() sent GitHub flaky issue numbers
# to tracker_call get_issue on a linear pack, where the real driver fails, leaving st[7] empty so closed flaky issues
# stayed kept off every card test step.
t_ibflakylinear() {
  setup '[]'
  local at out
  at=$(utcat "$((EPOCHSECONDS - 3600))")
  tune '.tracker = {"type": "linear"}' \
    && echo CLOSED > "$STUB/state.7" && echo "$at" > "$STUB/closedAt.7" || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # $R is expanded before fx_in runs; st is expanded inside fx_in's shell
  fx_in 'declare -A st=()
    cd "'"$R"'" && flakyghall st "7" && printf "%s\n" "${st[7]:-}"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = $'CLOSED\t'"$at" ] \
    || fail "flakyghall did not read closed GitHub flaky issue #7 on linear pack (rc=$RC): $out"
  [ "$(cat "$STUB/state-viewed" 2>&1)" = 7 ] \
    || fail "flakyghall did not query GitHub for flaky issue #7: $(cat "$STUB/state-viewed" 2>&1)"
}
