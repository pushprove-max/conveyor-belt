#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card whose grown change is split (growcheck(), lib/slices.sh), and whose lint fix after that split
# adds a file of an open slice that a stopped grown filing left (growbeside(), lib/grow.sh). What must stay true: the
# change that the review gate's lint fix left is checked against those slices before the review reads it (card.sh
# cardreview(), the growbeside() after the second lintgate()), so it never lands beside them. The helpers (grownagain,
# GROWN, big, judged) are slices.test.sh's and openonly is slicesgrownedit.test.sh's, each in its helpers/ file,
# which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slicesgrownedit.sh"

# c7 is killed after it filed #100102 (src/s1.sh, src/s2.sh) and before growafter(), as in slicesgrownedit.test.sh. The
# rule stays On, with a lint command (a stub finding each line with BAD in src/*.sh). The retried card resumes from c7's
# core-only patch (src/c1.sh to src/c4.sh, past split.growFiles 3); the judge keeps src/c1.sh to src/c3.sh and files
# #100103 for src/c4.sh, so #100102 stays open and growcheck() returns 2. The split's fix session adds BAD to src/c1.sh,
# and the lint fix that follows removes it and edits src/s1.sh. Bug caught (review): with slices filed, only
# growcheck()'s own growbeside() ran, before the lint fix; a test that called growcheck() alone, or ran Shadow (no
# slice filed), passed with the growbeside() after the second lintgate() removed, and the change went to review and
# landed beside #100102. The card is blocked before its review, naming #100102 (src/s1.sh), and does not land.
t_slicesgrownlintbeside() {
  grownagain '' 'echo "$BASHPID" > "$STUB/cardpid"; growafter() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; ' '["src/s1.sh","src/s2.sh"]' # sleep: the kill lands before growafter() returns
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102]' ] \
    || fail "c7 was not killed after it filed #100102 and before growafter() (exit $RC): $(cat "$T/$CASE/run.out")"
  openonly
  printf '%s\n' 'r=0; for f; do grep -q BAD "$f" && { echo "$f:1: E1 a bad word"; r=1; }; done; exit $r' > "$STUB/lint"
  tune --arg r "bash $STUB/lint {files}" '.lint = {commands: [{files: ["src/*.sh"], run: $r}]}'
  git -C "$FXWT" reset -q --hard HEAD && git -C "$FXWT" clean -qfd && (cd "$FXWT" && for f in c1 c2 c3 c4; do echo "$f" > "src/$f.sh"; done) \
    && git -C "$FXWT" add -A || fail "c7's core-only change could not be staged"
  fx_in 'block c7 7 "$FXWT" "file: its process is gone"'
  local out; out=$(loop retry 7 2>&1) || fail "retry 7 did not give back the blocked c7: $out"
  jq -c '.core = ["src/c1.sh","src/c2.sh","src/c3.sh"] | .slices[0].files = ["src/c4.sh"]' <<<"$GROWN" > "$STUB/answer"
  # The resumed card's build session builds nothing; the split's fix session adds the finding; the lint fix removes it
  # and edits src/s1.sh of the open #100102.
  echo "if grep -q '^# Lint findings: fix them' \"\$STUB/brief\"; then echo c1 > src/c1.sh; echo more >> src/s1.sh
    elif grep -q '^# The change was split for its size' \"\$STUB/brief\"; then echo BAD >> src/c1.sh; fi" > "$STUB/build"
  printf '%s\n' "$GO" > "$STUB/review.1"
  # loop: only cardreview() runs the review gate again after growcheck()'s split; a direct growcheck() call never reaches it.
  loop run 1 > "$T/$CASE/run.out" 2>&1
  local steps; steps=$(st 'select(.issue == 7 and (.step | IN("grown", "lint", "review", "landed", "blocked"))) | "\(.step):\(.result)"' | tr '\n' ' ')
  [ -z "$(st 'select(.step == "landed" and .issue == 7) | .card')" ] && [[ $steps == *'grown:split lint:findings lint:pass blocked:'* ]] && [[ $steps != *review:* ]] \
    && st 'select(.issue == 7 and .step == "blocked") | .reason' | grep -qF 'this change builds their files too: #100102 (src/s1.sh)' \
    || fail "under On, the lint fix after the split adding src/s1.sh of the open #100102, the card of #7 was not blocked before its review (steps $steps): $(st 'select(.issue == 7) | [.step, .reason] | @json') $(cat "$T/$CASE/run.out")"
}
