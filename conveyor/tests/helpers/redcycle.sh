# SPDX-License-Identifier: Apache-2.0
# Case helpers from redcycle.test.sh that other case files use too: each file that uses one sources this file.

# cardfailed() for main-red fix card cA (issue 0, no branch), its run failing only <case> (or the cases of
# "<case>|<case>...", a verdict each in that order), which fails on main too (verdicts() stubbed to say so), its run's testfails() {files: []} with the fields of <testfails json> (default
# none) added. <commands> (default none) run in the engine before cardfailed(). The main-red record
# holds entry A (case a.test: one, and b.test: two and c.test: three, which cA's own run found on entry A's commit:
# by cA; no other entry holds c.test: three) and entry B
# (case b.test: two, d.test, a file that failed naming no case, as a push's run names it, card cB, whose own run
# failed a.test: one, which joined it). Each step around the route is
# stubbed; the wait for main (mainwaited() <worktree> <main's commit> <case>...) only says it ran, with the cases it
# waits on, and settle() after it says main changed; the fix session only says it ran. The card is fitted onto main
# already (tmain), so a failure of its own goes to a fix round (testroute()). Prints go, rc and repaired, through fx_in's
# run.out.
redcycle() { # <case>[|<case>...] [<testfails json>] [<commands>]
  # shellcheck disable=SC2034 # FXWT is read by fx_in, a fix card's worktree; this case has none
  local FXWT=$T/$CASE/none
  setup '[]'
  printf '%s' "${2:-"{}"}" > "$T/$CASE/tf"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'c=cA n=0 br="" wt=$T/$CASE/cA rc=1 own="" sec=1 mainsec=0 sprompt="" issue="" tmain=1 repaired="" go="" fixed=0 MUTWHY="" # MUTWHY: no mutation check ran (cardfailed() reads it)
    jq -cn "{reds: [{sha: \"1111\", cases: [{case: \"a.test: one\", by: \"c1\"}, {case: \"b.test: two\", by: \"cA\"}, {case: \"c.test: three\", by: \"cA\"}], card: \"cA\"}, {sha: \"2222\", cases: [{case: \"b.test: two\", by: \"c2\"}, {case: \"d.test\", by: \"c2\"}, {case: \"a.test: one\", by: \"cB\"}], card: \"cB\"}]}" > "$MAINRED"
    depsmissing() { :; }; voidrun() { return 1; }; testfails() { jq -c "{files: []} + ." "$T/$CASE/tf"; }; record() { :; }; failline() { :; }; testrulespass() { :; }
    verdicts() { jq -cn --arg c "'"$1"'" "{mainRun: {sha: \"2222\"}, verdicts: [\$c | split(\"|\")[] | {case: ., verdict: \"main\"}]}"; }
    locked() { :; }; began() { :; }; unmate() { :; }; redbrief() { :; }; settle() { return 0; }; mainwaited() { echo "waited for main on ${*:3}"; }
    testfixprompt() { :; }; session() { echo "a fix session ran" >&2; }; checked() { :; }
    '"${3:-}"'
    cardfailed || :; echo "go=$go rc=$rc repaired=$repaired"'
}

# The run of redcycle() for fix card cA, <what>, went to a fix round: a fix session ran, and the card neither waited
# for main (only its own landing would end that wait: its own entry holds main red, and no other fix card starts while
# it is open) nor went on as passed.
fixround() { # <what>
  ! grep -q '^waited for main' "$T/$CASE/run.out" || fail "fix card cA, $1, waited for main, which only its own landing would end: $(tr '\n' '|' < "$T/$CASE/run.out")"
  grep -qx 'a fix session ran' "$T/$CASE/run.out" && grep -qx 'go=next rc=1 repaired=' "$T/$CASE/run.out" \
    || fail "fix card cA, $1, did not go to a fix round, or went on as passed: $(tr '\n' '|' < "$T/$CASE/run.out")"
}
