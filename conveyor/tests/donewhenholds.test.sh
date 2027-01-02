#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: DONE-WHEN holds lines with trailing evidence and wrong-form retry quoting.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug caught: DWHOLD rejected evidence after `holds.` or `holds:`, so reviewed() retried and blocked valid GO reviews
# where the reviewer confirmed D1, D2 and D3 and added evidence on the same line.
t_dwholdevidence() {
  setup '[]'
  fx_wt 'echo new > a.txt' a.txt old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'wt=$FXWT REVIEW_PAUSE=0
    issue="{\"body\":\"## Done when\\n- First\\n- Second\\n- Third\"}"
    rm -f "$wt.tries"
    review() {
      echo try >> "$wt.tries"
      printf "%s\n" "$3" > "$wt.ins"
      cat <<'\''REV'\'' > "$1.review"
DONE-WHEN: D1 holds. `healthy_batch_publishes_results_in_request_order` exists (src/simulation.rs:1027). Not run in this review.
DONE-WHEN: D2 holds: second item checked in diff (a.txt:1) with [P4] note.
- **DONE-WHEN: D3 holds.** Evidence with [P10] and trailing [P1
USER-VISIBLE: no
VERDICT: GO
REV
      echo "{}"
    }
    reviewed "$wt" brief "" "[1,2,3]" >/dev/null || { echo "reviewed failed"; exit 1; }
    [ "$(wc -l < "$wt.tries")" = 1 ] || { echo "unexpected retry: $(wc -l < "$wt.tries")"; exit 2; }
    grep -qF "End each line right after \`holds\`, and put evidence on a \`NOTE:\` line." "$wt.ins" || { echo "missing end-after-holds/NOTE guidance: $(cat "$wt.ins")"; exit 3; }
    [ "$(reviewholds "$wt.review")" = "[1,2,3]" ] || { echo "holds: $(reviewholds "$wt.review")"; exit 4; }
    [ "$(reviewverdict "$wt.review" "[1,2,3]")" = GO ] || { echo "reviewverdict failed"; exit 5; }
    [ "$(verdict "$wt.review")" = GO ] || { echo "verdict failed"; exit 6; }
    [ "$(counts "$wt.review")" = "{\"P0\":0,\"P1\":0,\"P2\":0,\"P3\":0}" ] || { echo "counts: $(counts "$wt.review")"; exit 7; }
    [ -z "$(findings "$wt.review")" ] || { echo "findings: $(findings "$wt.review")"; exit 8; }
    [ -z "$(grep -Ev "$UNRECORDED" "$wt.review")" ] || { echo "UNRECORDED leaked: $(grep -Ev "$UNRECORDED" "$wt.review")"; exit 9; }
    rec=$(reviewbook "$wt" "" GO whole "" --argjson t "{}" --arg v no --arg p p1 --arg ct t1 --arg m m1 --arg s s1 --argjson sv "[]" --argjson sc false --argjson tr false) || exit 10
    jq -e ".doneWhenHolds == [1,2,3] and .counts == {P0:0,P1:0,P2:0,P3:0} and .reason == \"\"" <<<"$rec" >/dev/null || { echo "reviewbook: $rec"; exit 11; }
    # All balanced Markdown wrapper forms accept period or colon + space + evidence.
    while IFS= read -r line; do
      printf "USER-VISIBLE: no\n%s\nVERDICT: GO\n" "$line" > "$wt.review"
      [ "$(reviewholds "$wt.review")" = "[2]" ] || { echo "wrapper reviewholds ($line)"; exit 12; }
      [ "$(reviewverdict "$wt.review" "[2]")" = GO ] || { echo "wrapper reviewverdict ($line)"; exit 13; }
      [ -z "$(grep -Ev "$NOTFINDING" "$wt.review")" ] || { echo "wrapper grep NOTFINDING ($line)"; exit 14; }
    done <<'\''GOOD'\''
DONE-WHEN: D2 holds. Evidence
DONE-WHEN: D2 holds: Evidence
DONE-WHEN: D2 holds: x
DONE-WHEN: D2 holds: [P1
`DONE-WHEN: D2 holds.` Evidence
`DONE-WHEN: D2 holds:` Evidence
`DONE-WHEN: D2 holds`. Evidence
`DONE-WHEN: D2 holds`: Evidence
**DONE-WHEN: D2 holds.** Evidence
**DONE-WHEN: D2 holds:** Evidence
**DONE-WHEN: D2 holds**. Evidence
**DONE-WHEN: D2 holds**: Evidence
**`DONE-WHEN: D2 holds.`** Evidence
**`DONE-WHEN: D2 holds:`** Evidence
**`DONE-WHEN: D2 holds`**. Evidence
**`DONE-WHEN: D2 holds`**: Evidence
- **DONE-WHEN: D2 holds.** Evidence
* `DONE-WHEN: D2 holds:` Evidence
GOOD'
  [ "$RC" = 0 ] || fail "t_dwholdevidence failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: lines without punctuation, negations, mismatched markers or [P0]-[P3] marks must stay rejected;
# a missing hold still retries and blocks; wrong-form DONE-WHEN lines are quoted in attempt 2 instructions.
t_dwholdrefuse() {
  setup '[]'
  fx_wt 'echo new > a.txt' a.txt old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'wt=$FXWT REVIEW_PAUSE=0
    issue="{\"body\":\"## Done when\\n- First\\n- Second\\n- Third\\n- Fourth\\n- Fifth\"}"
    while IFS= read -r line; do
      printf "USER-VISIBLE: no\n%s\nVERDICT: GO\n" "$line" > "$wt.review"
      [ "$(reviewholds "$wt.review")" = "[]" ] || { echo "bad reviewholds ($line)"; exit 1; }
      exp=none
      [[ $line =~ \[P[0-3]\] ]] && exp=NO-GO
      [ "$(reviewverdict "$wt.review" "[5]")" = "$exp" ] || { echo "bad reviewverdict ($line): $(reviewverdict "$wt.review" "[5]") != $exp"; exit 2; }
      [ -n "$(grep -Ev "$NOTFINDING" "$wt.review")" ] || { echo "bad grep NOTFINDING ($line)"; exit 3; }
    done <<'\''BAD'\''
DONE-WHEN: D5 holds (maybe)
DONE-WHEN: D5 holds except on Linux
DONE-WHEN: D5 holds only if X
DONE-WHEN: D5 does not hold
DONE-WHEN: D5 holds. [P1] broken
DONE-WHEN: D5 holds: note [P2] bug
DONE-WHEN: D5 holds. [P0]x
DONE-WHEN: D5 holds. [P3] minor
DONE-WHEN: D5 holds. [[P1]] nested
DONE-WHEN: D5 holds. [P[P1] nested
DONE-WHEN: D5 holds. [P1[P1] nested
**DONE-WHEN: D5 holds** Evidence
`DONE-WHEN: D5 holds` Evidence
**`DONE-WHEN: D5 holds`** Evidence
`DONE-WHEN: D5 holds.** Evidence
`DONE-WHEN: D5 holds. Evidence
DONE-WHEN: D5 holds.. Evidence
DONE-WHEN: D5 holds.: Evidence
DONE-WHEN: D5 holds:. Evidence
DONE-WHEN: D5 holds:: Evidence
DONE-WHEN: D5 holds:
BAD
    # Whitespace-only tails after a colon (such as Markdown hard breaks) must stay rejected.
    while IFS= read -r line; do
      printf "USER-VISIBLE: no\n%s\nVERDICT: GO\n" "$line" > "$wt.review"
      [ "$(reviewholds "$wt.review")" = "[]" ] || { echo "ws reviewholds (<$line>)"; exit 1; }
      exp=none
      [[ $line =~ \[P[0-3]\] ]] && exp=NO-GO
      [ "$(reviewverdict "$wt.review" "[5]")" = "$exp" ] || { echo "ws reviewverdict (<$line>): $(reviewverdict "$wt.review" "[5]") != $exp"; exit 2; }
      [ -n "$(grep -Ev "$NOTFINDING" "$wt.review")" ] || { echo "ws grep NOTFINDING (<$line>)"; exit 3; }
    done < <(printf "%s\n" "DONE-WHEN: D5 holds: " "DONE-WHEN: D5 holds:  " "DONE-WHEN: D5 holds:"$'\t' "**DONE-WHEN: D5 holds:**  " "\`DONE-WHEN: D5 holds:\`  " "DONE-WHEN: D5 holds:   [P1]")
    # A line with [P1] in its evidence turns GO into NO-GO and counts as P1.
    printf "DONE-WHEN: D5 holds. [P1] broken\nUSER-VISIBLE: no\nVERDICT: GO\n" > "$wt.review"
    [ "$(verdict "$wt.review")" = NO-GO ] && [ "$(counts "$wt.review")" = "{\"P0\":0,\"P1\":1,\"P2\":0,\"P3\":0}" ] || { echo "P1 line not a finding"; exit 4; }
    # Missing active item with a wrong-form line runs attempt 2 quoting that line and blocks when still missing.
    rm -f "$wt.tries"
    review() {
      echo try >> "$wt.tries"
      printf "%s\n" "$3" > "$wt.ins.$(wc -l < "$wt.tries" | tr -d " ")"
      if [ "$(wc -l < "$wt.tries")" = 1 ]; then
        printf "DONE-WHEN: D1 holds\nDONE-WHEN: D5 holds (maybe)\nDONE-WHEN: D5 holds (maybe)\nUSER-VISIBLE: no\nVERDICT: GO\n" > "$1.review"
      else
        printf "USER-VISIBLE: no\nVERDICT: GO\n" > "$1.review"
      fi
      echo "{}"
    }
    why=$(reviewed "$wt" brief "" "[1,5]") && { echo "expected block"; exit 5; }
    [ "$(wc -l < "$wt.tries")" = 2 ] || { echo "tries: $(wc -l < "$wt.tries")"; exit 6; }
    [ "$(grep -cF "DONE-WHEN: D5 holds (maybe)" "$wt.ins.2")" = 1 ] || { echo "attempt 2 did not quote bad line once: $(cat "$wt.ins.2")"; exit 7; }
    grep -qF "write exactly \`DONE-WHEN: D5 holds\`" "$wt.ins.2" || { echo "attempt 2 missing exact form: $(cat "$wt.ins.2")"; exit 8; }
    ! grep -qF "wrote \"DONE-WHEN: D1" "$wt.ins.2" || { echo "attempt 2 quoted valid D1: $(cat "$wt.ins.2")"; exit 9; }
    [[ $why == *"the GO is missing DONE-WHEN: D5 holds"*"run again after 0s: the GO is missing DONE-WHEN: D5 holds"* ]] || { echo "why: $why"; exit 10; }
    # A first review with no clear verdict still quotes wrong-form lines for missing items on attempt 2.
    rm -f "$wt.tries"
    review() {
      echo try >> "$wt.tries"
      printf "%s\n" "$3" > "$wt.ins.nv.$(wc -l < "$wt.tries" | tr -d " ")"
      printf "DONE-WHEN: D1 holds\nDONE-WHEN: D5 holds (maybe)\nUSER-VISIBLE: no\n" > "$1.review"
      echo "{}"
    }
    reviewed "$wt" brief "" "[1,5]" && { echo "expected no-verdict block"; exit 11; }
    [ "$(wc -l < "$wt.tries")" = 2 ] || { echo "no-verdict tries: $(wc -l < "$wt.tries")"; exit 12; }
    grep -qF "DONE-WHEN: D5 holds (maybe)" "$wt.ins.nv.2" && grep -qF "write exactly \`DONE-WHEN: D5 holds\`" "$wt.ins.nv.2" || { echo "no-verdict ins: $(cat "$wt.ins.nv.2")"; exit 13; }
    ! grep -qF "wrote \"DONE-WHEN: D1" "$wt.ins.nv.2" || { echo "no-verdict quoted valid D1: $(cat "$wt.ins.nv.2")"; exit 14; }
    # Promoted GO retry ($5) after reviewnotes() prefixed a line above a declined finding still quotes the wrong-form line.
    printf "DONE-WHEN: D1 holds\n- DONE-WHEN: D5 holds except on Linux\n[P2] a.txt:1 nit\nUSER-VISIBLE: no\nVERDICT: NO-GO\n" > "$wt.review"
    reviewnotes "$wt.review" || exit 15
    grep -qF "NOTE: - DONE-WHEN: D5 holds except on Linux" "$wt.review" || { echo "expected NOTE prefix: $(cat "$wt.review")"; exit 16; }
    printf "%s\n" "{\"d\":[{\"finding\":\"[P2] a.txt:1 nit\",\"accept\":false,\"outside\":false,\"reason\":\"not a bug\"}]}" > "$wt.judge.said"
    judgerewrite "$wt" "$wt.review" "$wt.judge.said" || exit 17
    review() {
      printf "%s\n" "$3" > "$wt.ins.prom"
      printf "USER-VISIBLE: no\nVERDICT: GO\n" > "$1.review"
      echo "{}"
    }
    reviewed "$wt" brief "" "[1,5]" "{\"model\":\"m\"}" && { echo "expected promoted block"; exit 18; }
    grep -qF "wrote \"- DONE-WHEN: D5 holds except on Linux\"" "$wt.ins.prom" && grep -qF "write exactly \`DONE-WHEN: D5 holds\`" "$wt.ins.prom" || { echo "promoted ins: $(cat "$wt.ins.prom")"; exit 19; }'
  [ "$RC" = 0 ] || fail "t_dwholdrefuse failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
