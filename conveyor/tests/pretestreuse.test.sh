#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Test step's reuse of the pass of the card's changed tests before its first review (cardland.sh
# pretest(), card(): reused), and what stops that reuse (a merge in doubt, a fix that changed the tree, a file not run).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# A page of the repository says <text> (lines joined, spaces folded). Each case file that calls it defines its own,
# named after the file, as reuse.test.sh does.
pagesays_pretestreuse() { tr '\n' ' ' < "$SRC/../$1" | tr -s ' ' | grep -qF -- "$2" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# #7's build changes a.txt and its review says GO (fix: a fix session after a P1 NO-GO adds a line; whole: the review
# finds <worktree>.whole, a merge in doubt), with batches on (the pack's default, 8); <test> is the Test step's line.
# A product check copies #7's <worktree>.ready, as its landing gates read it at its turn, to $STUB/ready.seen.
# Prints <test line> <runs of $STUB/test-cmd>.
pretestrun() {
  setup "[$(issue 7 2026-01-01)]"; [ "$1" = norun ] || : > "$STUB/pretests"; echo "$GO" > "$STUB/review.1"
  tune --arg h "$STUB/seeready" '.landBatch = 8 | .checks = [$h]'
  printf '%s\n' 'for r in "$CONVEYOR_CARDS"/*-7.ready; do [ ! -e "$r" ] || cp "$r" "$STUB/ready.seen"; done' > "$STUB/seeready"; chmod +x "$STUB/seeready"
  echo 'case $(wc -l < "$STUB/sessions") in 1) echo two >> a.txt ;; 2) echo three >> a.txt ;; esac' > "$STUB/build"
  [ "$1" != fix ] || { printf '%s\n' '[P1] a.txt:2 drops the count. Proof: line 2 reads two' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"; }
  [ "$1" != whole ] || echo 'for w in "$CONVEYOR_CARDS"/*-7; do [ ! -d "$w" ] || echo "merge in doubt" > "$w.whole"; done' > "$STUB/review-cmd"
  echo 'echo x >> "$STUB/tests"' > "$STUB/test-cmd"
  # loop: only card()'s loop runs the tests before the review, the review and the Test step that may reuse that pass
  loop run --only 7 >/dev/null || fail "run of #7 ($1) exited non-zero"
  cp "$STUB/ready.seen" "$T/$CASE/ready.seen" 2>/dev/null || :
  echo "$(st 'select(.issue == 7 and .step == "test" and .before == null) | {result, reused}' | jq -sc .) $(wc -l < "$STUB/tests" 2>/dev/null || echo 0)"
}
# Issue 1744 D2. Bug it catches: the Test step runs the tests again on the change whose tests passed before its GO review.
t_pretestreuse() {
  pretestrun go > "$T/$CASE/pretest.out"; t=$(<"$T/$CASE/pretest.out") # in this shell: the gather() check below needs its main ($R)
  [ "$t" = '[{"result":"pass","reused":true}] 1' ] || fail "the GO review's change, tested before it, did not reuse that pass at the Test step: $t"
  # Bug it catches: the reused pass marked the card tested before its landing gates ran, with batches on, so settle()
  # skipped its lint, contract and push gates while it waited and a batch could take it (gather() takes no alone card),
  # or it led a batch that ran its test files again.
  jq -e '.tested == true and .alone == true' "$T/$CASE/ready.seen" > /dev/null \
    || fail "the reused pass did not keep #7 out of batches (alone) at its turn: $(cat "$T/$CASE/ready.seen" 2>/dev/null)"
  # The run above has #7 alone, so no batch can form there: another card's gather() is called on that ready record.
  # r7 waits with it, r9 with the same record less alone, each a live claim on a.txt; c8, ready on a.txt, makes its
  # batch. Bug it catches: gather() took a candidate whose ready record says alone (its `.ready.alone != true`).
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; for w in r7 r9 c8; do echo "{\"pid\":$$,\"paths\":[\"a.txt\"]}" > "$CARDS/$w.claim"; done; rm -f "$CARDS/land.turn"
    cp "$T/$CASE/ready.seen" "$CARDS/r7.ready"; jq -c "del(.alone)" "$T/$CASE/ready.seen" > "$CARDS/r9.ready"; jq -c ".issue = 8" "$CARDS/r9.ready" > "$CARDS/c8.ready"
    gather c8 "$CARDS/c8" $$ | sed "s/^/took /"'
  [ "$(grep '^took ' "$T/$CASE/run.out" | sort | paste -sd , -)" = 'took c8,took r9' ] \
    || fail "#8's batch (gather c8, with r7 ready alone and r9 ready, all on a.txt) did not take r9 alone: $(cat "$T/$CASE/run.out")"
  pagesays_pretestreuse docs/cards.md 'its Test step runs no test and its line says `reused: true`' "$t"
}
# Bug it catches: the Test step reuses the pass from before the review when a merge put it in doubt (<worktree>.whole).
# Its run is tests()'s own: on a tree that has not changed since that pass, it keeps the files that passed there
# (rerunsince()), so the test command runs once in all.
t_pretestwhole() {
  t=$(pretestrun whole); [ "$t" = '[{"result":"pass","reused":null}] 1' ] || fail "a <worktree>.whole written during the review did not stop the Test step reusing the pass from before it: $t"
}
# Issue 1744 D3. Bug it catches: the Test step reuses the pass from before a NO-GO whose fix changed the tree.
t_pretestfixrun() {
  t=$(pretestrun fix); [ "$t" = '[{"result":"pass","reused":null}] 2' ] || fail "the fix after a NO-GO changed the tree, and the Test step did not run its tests again: $t"
}
# A run before the review in which a file did not run (testfails() notRun: the shared stub's default) keeps no pass of
# it. Bug it catches: pretest() wrote <worktree>.pretest anyway, and the Test step ran no test of that file.
t_pretestnotrun() {
  t=$(pretestrun norun); [ "$t" = '[{"result":"pass","reused":null}] 1' ] || fail "a run before the review with a file not run was reused at the Test step: $t"
}
