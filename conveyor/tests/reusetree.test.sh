#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: on the main commit a review or a test pass was made on, a review is reused (reusable(), lib/review.sh)
# and a test pass stands (testedhere(), lib/claim.sh) only for the exact staged tree it read; after main moved, the
# test pass still stands on the same patch-id. The two functions are called alone, and through the real review step
# (cardreview(), lib/card.sh) and test step (cardtest(), lib/cardland.sh) that skip their session or run on a reuse.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A repository at $T/<name> whose f.sh holds two functions that each return 0, the two reuse functions and what they
# call, and a stub of the card's last review line: the patch, main and tree it kept (KP, KM, KT; KT unset: no tree).
rt_setup() { # <name>
  eval "$(sed -n '/^cardpatch() {/p; /^tested() {/,/} # <worktree>$/p; /^readyput() {/,/^}/p; /^testedhere() {/p' "$SRC/lib/claim.sh"; sed -n '/^reusable() {/,/^}/p' "$SRC/lib/review.sh")"
  D=$T/$1; mkdir "$D" && git -C "$D" init -q && git -C "$D" config user.email t@example.com && git -C "$D" config user.name t || fail "no repo"
  printf 'a() {\n  return 0\n}\nb() {\n  return 0\n}\n' > "$D/f.sh"; git -C "$D" add f.sh; git -C "$D" commit -qm base || fail "no base commit"
  echo '{}' > "$D.ready"
  # shellcheck disable=SC2317 # reusable() calls it
  stdb() { jq -cn --arg p "$KP" --arg m "$KM" --arg t "${KT-}" --arg has "${KT+1}" '{step: "review", result: "GO", patch: $p, main: $m, seen: "s", time: "t"} + if $has == "" then {} else {tree: $t} end'; }
}
# f.sh at main's HEAD with `return 0` made `return 1` in function <a|b>, staged.
rt_edit() { # <a|b>
  git -C "$D" reset -q --hard
  awk -v f="$1" '$0 ~ "^" f "\\(\\)" {in_f=1} in_f && /return 0/ {sub(/return 0/, "return 1"); in_f=0} {print}' "$D/f.sh" > "$D.f" && cat "$D.f" > "$D/f.sh" && git -C "$D" add f.sh || fail "could not edit function $1"
}
rt_reuse() { reusable c "$(cardpatch "$D")" "$(git -C "$D" rev-parse HEAD)" s "$(git -C "$D" write-tree)" >/dev/null; } # the last review is reused

# Bug: diffid() drops the hunk headers, so the same one-line edit moved from a() to b() on the same main has the
# patch-id of the first; a fix round that moved it kept the GO review and the test pass of the other code.
t_reusetreemoved() {
  rt_setup moved; rt_edit a; tested "$D"; KP=$(cardpatch "$D") KM=$(git -C "$D" rev-parse HEAD) KT=$(git -C "$D" write-tree)
  testedhere "$D" && rt_reuse || fail "the exact staged tree on the same main lost its test pass or its review"
  rt_edit b
  [ "$(cardpatch "$D")" = "$KP" ] || fail "the test needs the moved edit to keep the patch-id; it gave $(cardpatch "$D"), not $KP"
  ! testedhere "$D" || fail "the edit moved from a() to b() on the same main kept the test pass of a() (tree $(git -C "$D" write-tree), pass on $KT)"
  ! rt_reuse || fail "the edit moved from a() to b() on the same main kept the review of a() (tree $(git -C "$D" write-tree), review on $KT)"
}

# Card c7's worktree on a main whose f.sh holds a() and b(), each returning 0, with a() made to return 1, staged.
rt_card() { setup "[$(issue 7 2026-01-01)]"; fx_wt 'sed -i 2s/0/1/ f.sh' f.sh $'a() {\n  return 0\n}\nb() {\n  return 0\n}'; }
# The edit moved from a() to b() in c7's worktree on the same main (fx_in commands).
RT_MOVE='git -C "$wt" reset -q --hard && sed -i 5s/0/1/ "$wt/f.sh" && git -C "$wt" add -A || exit 3'

# Bug: a fix round that moved the edit from a() to b() on the same main took the GO review of a() (card(), lib/card.sh:
# the review step after a fix), so the moved code landed with no review. The real cardreview() runs three passes, its
# review line written after each as card() writes it (reviewlines()); the review session is stubbed to count itself.
# Pass 2, on the same tree, must reuse pass 1 (so the case runs the reuse path); pass 3, after the move, must not.
t_reusetreereview() {
  rt_card
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" ps="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=1 rounds=0 rv=$REVIEW prv="" refix="" fixtree="" go=""
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; trialflag() { :; }; lintgate() { return 0; }; minor() { :; }; judgeon() { echo "[]"; }
    reviewed() { echo "$pass" >> "$T/$CASE/sessions"; printf "%s\n" "USER-VISIBLE: no" "VERDICT: GO" > "$1.review"; echo "{}"; }
    pass1() { cardreview && reviewlines "$c" "$n" "$res" "$rline" && rline="" || exit 4; }
    pass1; pass=2; pass1; pass=3; '"$RT_MOVE"'; pass1'
  [ "$RC" = 0 ] || fail "the three review passes of c7 did not run (exit $RC): $(tail -n 5 "$T/$CASE/run.out")"
  [ "$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)" = '1 3' ] \
    || fail "review sessions ran on passes [$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)], not [1 3]: pass 2 (the same tree) must reuse pass 1, pass 3 (the edit moved from a() to b() on the same main) must run a review"
}

# Bug: a fix round that moved the edit from a() to b() on the same main kept the test pass of a() (cardtest(),
# lib/cardland.sh: testedhere()), so the moved code landed with no test run. The real cardtest() and tested() run three
# times on c7's worktree (its <worktree>.ready made as the build makes it); the gates before the tests are stubbed to
# pass, and the test run (tests()) to count itself. Run 2, on the same tree, must reuse run 1; run 3, after the move, must not.
t_reusetreetest() {
  rt_card
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" issue="" tmain="" parsecheck="" away=1 mates=() pass=1
    echo "{\"issue\":7}" > "$wt.ready"
    mergeparse() { return 0; }; lintgate() { return 0; }; contractgate() { return 0; }; pushgate() { return 0; }; checks() { return 0; }
    began() { :; }; orderfix() { :; }; treecheck() { return 0; }; ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }
    stepwait() { :; }; slowtests() { :; }; mutstep() { return 0; }; tests() { echo "$pass" >> "$T/$CASE/runs"; return 0; }
    run1() { cardtest && [ "$rc" = 0 ] || exit 4; }
    run1; pass=2; run1; pass=3; '"$RT_MOVE"'; run1'
  [ "$RC" = 0 ] || fail "the three test steps of c7 did not run (exit $RC): $(tail -n 5 "$T/$CASE/run.out")"
  [ "$(paste -sd' ' "$T/$CASE/runs" 2>/dev/null)" = '1 3' ] \
    || fail "tests ran on steps [$(paste -sd' ' "$T/$CASE/runs" 2>/dev/null)], not [1 3]: step 2 (the same tree) must reuse step 1's pass, step 3 (the edit moved from a() to b() on the same main) must run the tests"
}

# Bug: a record from before trees were kept (a review line or a ready marker on the same main with no tree) still
# matched on its patch-id alone, so a moved edit took it. And where git write-tree fails, the tree kept (tested() writes
# "") and the tree asked about are both empty: two empty trees matched, and any change on that main took the pass.
t_reusetreenone() {
  rt_setup none; rt_edit a; tested "$D"; KP=$(cardpatch "$D") KM=$(git -C "$D" rev-parse HEAD); unset KT
  jq -c 'del(.tree)' "$D.ready" > "$D.r" && cat "$D.r" > "$D.ready" || fail "could not drop the tree of the ready marker"
  ! testedhere "$D" || fail "a ready marker on the same main with no tree kept its test pass: $(cat "$D.ready")"
  ! rt_reuse || fail "a review line on the same main with no tree was reused: $(stdb)"
  # A git first on PATH whose `git -C <dir> write-tree` fails, as on a broken index; any other call is the real git's.
  local b=$T/none.bin; mkdir -p "$b" && printf '#!/usr/bin/env bash\n[ "${3:-}" != write-tree ] || exit 1\nexec %q "$@"\n' "$(command -v git)" > "$b/git" && chmod +x "$b/git" || fail "no git wrapper"
  PATH=$b:$PATH tested "$D"; KT=''
  jq -e '.tree == ""' "$D.ready" >/dev/null || fail "the case needs tested() to keep an empty tree when write-tree fails: $(cat "$D.ready")"
  ! PATH=$b:$PATH testedhere "$D" || fail "an empty kept tree matched an empty current tree on the same main: $(cat "$D.ready")"
  ! PATH=$b:$PATH rt_reuse || fail "a review line with an empty tree was reused for an empty current tree: $(stdb)"
}

# Bug: requiring the tree after main moved (an unrelated commit under the card, the card's edit the same) would take the
# test pass off every card that waits while another lands, and serialize the landings.
t_reusetreemain() {
  rt_setup main; rt_edit a; tested "$D"; KP=$(cardpatch "$D") KT=$(git -C "$D" write-tree)
  git -C "$D" reset -q --hard; printf 'x\n' > "$D/other"; git -C "$D" add other; git -C "$D" commit -qm unrelated || fail "no commit on main"
  rt_edit a
  [ "$(git -C "$D" write-tree)" != "$KT" ] || fail "the test needs main's move to change the staged tree"
  testedhere "$D" || fail "an unrelated commit on main took the test pass off the same edit (ready: $(cat "$D.ready"))"
}
