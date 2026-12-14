#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the grouping of failed cases by the area of their test file (lib/areabatch.sh), through the full test's
# fix issues (fullfix(), lib/fulltest.sh) and the flaky test issues (flakyfile(), lib/flaky.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pick.sh" # pickfn()

# Bug it catches: a bundle of one area must hold at most 10 cases, in the order fullfix() is given them. A grouping
# that put all 11 cases of the area other in one issue, lost the eleventh, or did not keep that order files other
# issues than fullfix() filed before the grouping moved to lib/areabatch.sh.
t_fullfixbatch() {
  setup '[]'
  fx_in 'for i in $(seq -w 1 11); do jq -cn --arg c "c$i.test: breaks" '\''{case: $c, line: "x", runs: ["failed"], cause: "c"}'\''; done > "$STUB/fix" && fullfix 0123456789abcdef "$STUB/fix"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Full test suite fails: 10 cases in other at 0123456789ab","Full test suite fails: 1 cases in other at 0123456789ab"]' ] \
    && [ "$(jq -sc 'map([.body | scan("(?m)^Case: (c[0-9]+)") | .[0]] | join(","))' "$STUB/filed")" = '["c01,c02,c03,c04,c05,c06,c07,c08,c09,c10","c11"]' ] \
    && [ "$(jq -c 'map(.issue) | unique' "$T/$CASE/run.out")" = '[100101,100102]' ] \
    || fail "11 failed cases of the area other did not go to 2 issues of 10 and 1 in their order (rc $RC): $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

# Bug it catches: flakyfile() (lib/flaky.sh) filed one issue for each flaky case, so a second flaky case of an area
# whose flaky issue (#9) is open got an issue of its own. It must go on #9: a comment with its entries, a Done-when
# line for it in #9's body, and its filed item on #9 with its area, so card test steps keep it off; no issue filed.
# The line goes at the end of the Done when section, before the heading after it (#9's Notes): appended to the body,
# it landed under Notes, out of the section the Done-when readers take (dwsect, lib/slices.sh).
t_flakybundle() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n## Done when\n- The case fails no more.\n\n## Notes\nSee the logs.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/filed")" = 1 ] || fail "the second flaky case of the area other got an issue of its own: $(cat "$STUB/filed")"
  grep -qF "9 --body The test case \`$c\` of the area other" "$STUB/comments" 2>/dev/null && grep -qxF -- "- $e s1" "$STUB/comments" && grep -qE -- '^- [0-9TZ:-]+ s3: failed, then passed$' "$STUB/comments" \
    || fail "#9 got no comment with the case and its entries: $(cat "$STUB/comments" 2>&1)"
  [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.\n\n## Notes\nSee the logs.' ] \
    || fail "#9's body did not get the case's Done-when line: $(jq -r .body "$STUB/filed")"
  [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[{"case":"b.test.sh: two","issue":9,"area":"other"}]' ] \
    || fail "the record does not keep the case on #9 with its area: $(cat "$ST/flaky.json")"
}

# Bug it catches: flakyfile() (lib/flaky.sh) looked only at the area's newest filed issue, and only at items that keep
# an area. #9, open with room, was filed before items kept an area (no area); #12, newer and of the same area, is
# closed. The new case must go on #9, and #9's item gets its area; no issue filed.
# Bug it catches too: a push's item (#7, the pre-push issue, open and newest; it has a time and no area) was given an
# area, so the case went on the pre-push issue. It stays as it was, and #7 gets no comment.
t_flakybundleold() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9}, {case: "d.test.sh: four", issue: 12, area: "other"}, {case: "c.test.sh", issue: 7, time: $t}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && echo CLOSED > "$STUB/state.12" && echo OPEN > "$STUB/state.7" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/filed")" = 1 ] && grep -qF "9 --body The test case \`$c\` of the area other" "$STUB/comments" 2>/dev/null \
    || fail "the case did not go on #9, the open older issue of the area other (comments: $(cat "$STUB/comments" 2>&1)): $(cat "$STUB/filed")"
  [ "$(jq -c '[.filed[] | select(.issue == 9)] | sort_by(.case)' "$ST/flaky.json")" = '[{"case":"a.test.sh: one","issue":9,"area":"other"},{"case":"b.test.sh: two","issue":9,"area":"other"}]' ] \
    || fail "the record does not keep both cases on #9 with their area: $(cat "$ST/flaky.json")"
  [ "$(jq -c '[.filed[] | select(.issue == 7) | keys]' "$ST/flaky.json")" = '[["case","issue","time"]]' ] && ! grep -q '^7 ' "$STUB/comments" \
    || fail "the pre-push issue #7 was taken as a bundle of the area other (comments: $(cat "$STUB/comments")): $(cat "$ST/flaky.json")"
}

# Bug it catches: flakybundle() (lib/flaky.sh) kept the case on #9 before #9's body got its Done-when line, so a body
# edit that GitHub's write path refused (gh_write) left the case on #9 with no Done-when line for good: later entries
# saw it filed on an open issue and did nothing. A refused edit keeps nothing and posts no comment; the next entry,
# once the edit goes through, adds the line, the comment and the item.
t_flakybundleedit() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n## Done when\n- The case fails no more.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/edit-cmd" # stub: a body edit the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" != 0 ] && [ ! -s "$STUB/comments" ] && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[]' ] \
    || fail "a refused body edit of #9 still kept the case or posted a comment (rc $RC; comments: $(cat "$STUB/comments" 2>&1)): $(cat "$ST/flaky.json")"
  rm -f "$STUB/edit-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s4 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.' ] \
    && [ "$(grep -c "^9 --body The test case \`$c\`" "$STUB/comments")" = 1 ] \
    && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[{"case":"b.test.sh: two","issue":9,"area":"other"}]' ] \
    || fail "the next entry did not add the case to #9 with its line, one comment and its item (rc $RC; comments: $(cat "$STUB/comments" 2>&1)): $(jq -r .body "$STUB/filed"; cat "$ST/flaky.json")"
}

# Bug it catches: flakyprune() (lib/flaky.sh) closed the open issue last filed for a case gone from main, so a bundle
# (#9) that still holds another case (a.test.sh, a whole file, never pruned) was closed and that case no longer kept
# off. #9 gets a comment that names the dropped case and stays open; the dropped case leaves the record.
t_flakyprunebundle() {
  setup '[]'
  jq -cn '{entries: [], filed: [{case: "a.test.sh", issue: 9, area: "other"}, {case: "gone.test.sh: x", issue: 9, area: "other"}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" || fail "the fixture could not be written"
  fx_in 'flakyprune'
  [ "$RC" = 0 ] || fail "flakyprune() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/closed" ] && grep -qF "9 --body Conveyor: the flaky-test record dropped the case \`gone.test.sh: x\`" "$STUB/comments" 2>/dev/null \
    || fail "#9, which still holds a.test.sh, was closed or got no comment (closed: $(cat "$STUB/closed" 2>&1); comments: $(cat "$STUB/comments" 2>&1)): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '.filed' "$ST/flaky.json")" = '[{"case":"a.test.sh","issue":9,"area":"other"}]' ] || fail "the record did not drop only the gone case: $(cat "$ST/flaky.json")"
}

# Self-heals entry h22eef41395c4. Bug it catches: flakyprune() dropped a case added to the bundle #9 (it holds
# a.test.sh too) but left the case's Done-when line in #9's body, so the builder was still asked to make the removed
# case reliable. The line goes; the other lines stay.
# Pruning must leave an identical line above the Done-when section alone.
t_flakyprunebundleline() {
  setup '[]'
  jq -cn '{entries: [], filed: [{case: "a.test.sh", issue: 9, area: "other"}, {case: "gone.test.sh: x", issue: 9, area: "other"}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh fails at random", body: "Fix it.\n- `gone.test.sh: x` fails no more for the cause found, and a case forces that cause.\n\n## Done when\n- The case fails no more.\n- `gone.test.sh: x` fails no more for the cause found, and a case forces that cause.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  fx_in 'flakyprune'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n- `gone.test.sh: x` fails no more for the cause found, and a case forces that cause.\n\n## Done when\n- The case fails no more.' ] \
    || fail "#9 kept the Done-when line of the dropped case (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
}

# Self-heals entry h53cbe434e58e. Bug it catches: flakybundle() found only a "## Done when" heading, though the card
# reads a "# Done when" one too (DWSECT, lib/issueform.sh): #9's section was missed, and a second section was added
# at the end, which the card does not read. The line goes at the end of #9's "# Done when" section.
# A duplicate in Notes must not suppress insertion, and an example heading must not trap it in code.
t_flakybundlehash() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n# Done when\n- The case fails no more.\n~~~\n## Example\n~~~\n\n## Notes\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n# Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.\n~~~\n## Example\n~~~\n\n## Notes\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause.' ] \
    || fail "#9's \"# Done when\" section did not get the case's line (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
}

# Self-heals entry h7d94d660679a. Bug it catches: flakybundle() wrote the case's Done-when line into #9's body, then
# the write path refused the comment (a note the privacy check refuses is in it at each ask), so the line stayed on #9
# with no filed item. The body is put back as it was, and the case is not on #9.
t_flakybundlecomment() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", body: "Fix it.\n\n## Done when\n- The case fails no more.", labels: []}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/comment-cmd" # stub: a comment the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" != 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.' ] \
    && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[]' ] \
    || fail "a refused comment left the case's line on #9, or the case on it (rc $RC): $(jq -r .body "$STUB/filed"; cat "$ST/flaky.json" "$T/$CASE/run.out")"
}

# Bug it catches: an area's flaky issue (#9) that holds 10 cases still took an eleventh. The eleventh gets a new issue
# titled "Flaky tests: <area>", and #9 gets no comment.
t_flakybundlefull() {
  setup '[]'
  local c='k.test.sh: eleven' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [range(1; 11) | {case: "f\(.).test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map(.title)' "$STUB/filed" 2>/dev/null)" = '["Flaky tests: other"]' ] && [ ! -s "$STUB/comments" ] \
    || fail "the eleventh flaky case of the area other did not get one new issue \"Flaky tests: other\" (comments: $(cat "$STUB/comments" 2>&1)): $(cat "$STUB/filed" 2>&1)"
  [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[{"case":"k.test.sh: eleven","issue":100101,"area":"other"}]' ] \
    || fail "the record does not keep the eleventh case on its new issue: $(cat "$ST/flaky.json")"
}

# Bug it catches: the lanes (cardkind(), lib/cardlanes.sh) knew only the title "Flaky test: ", so an issue "Flaky tests:
# <area>" was a plain issue to the loop's pick. With Card 1 held and Card 2 for test fixes only, the pick starts #6, the
# flaky issue of an area, on Card 2 as a test card; the older plain #5 waits.
t_flakybundlelane() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01 | jq -c '.title = "Flaky tests: area:engine/tests"'))"; : > "$ST/cards.jsonl"
  jq -c '.cap = 2 | .lanes = [[], ["test"]]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  LANESHELD='[1]' pickfn pick '' '' "$(cat "$STUB/issues.json")" > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(st 'select(.step == "picked")' | jq -sc 'last | {issue, lane, cardKind}')" = '{"issue":6,"lane":2,"cardKind":"test"}' ] \
    || fail "Card 2 (test fixes) did not start #6 \"Flaky tests: area:engine/tests\" as a test card: $(st 'select(.step == "picked")') $(cat "$T/$CASE/err")"
}
