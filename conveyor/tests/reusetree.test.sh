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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh" # FIRSTPASS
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

# Card c7 (rt_card) on an issue whose `## Done when` has one item, its build's reply `D1 met: f.sh:2 returns 1` checked
# by the real donewhen(). Then the real cardreview() (review 1, NO-GO with one P1), cardfix() with its fix session
# stubbed to change nothing and reply <reply> (its tree before and Assumed: lines kept as session() keeps them), its real
# checks, then <after> (by default: no block, and cardreview() again). block() keeps its reason in $T/$CASE/blocked.
# Review sessions go to $T/$CASE/sessions, the evidence before and after to $T/$CASE/held, after.
rt_dwfix() { # <the fix's reply> [<after>]
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "## Done when\n- a() returns 1"')]"
  fx_wt 'sed -i 2s/0/1/ f.sh' f.sh $'a() {\n  return 0\n}\nb() {\n  return 0\n}'
  RT_REPLY=$1 fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" ps="" mode="" kept="" grown=1 fin="" finend="{}" pretold="" vmode="" rounds=0 rv=$REVIEW prv="" refix="" fixtree="" go="" rline="" fixed=0 '"$FIRSTPASS"'
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; trialflag() { :; }; lintgate() { return 0; }; minor() { :; }; judgeon() { echo "[]"; }; treecheck() { return 0; }; docschecked() { return 0; }; warmon() { :; }
    block() { printf "%s\n" "$4" >> "$T/$CASE/blocked"; }; askhold() { :; }
    reviewed() { echo "$pass" >> "$T/$CASE/sessions"; printf "%s\n" "USER-VISIBLE: no" "[P1] f.sh:2 a finding" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    session() { treeof "$1" > "$1.before"; jq -cn --arg r "$RT_REPLY" "{type: \"result\", result: \$r}" > "$1.out"; assumedkeep "$1"; echo "{}"; }
    jq -cn "{type: \"result\", result: \"Built.\n\n## Done when\nD1 met: f.sh:2 returns 1\"}" > "$wt.out"
    donewhen "$wt" "$issue" > /dev/null && cp "$wt.donewhen" "$T/$CASE/held" || exit 5
    cardreview || exit 4; cardfix; '"${2:-$RT_REVIEW2}"'; cp "$wt.donewhen" "$T/$CASE/after"'
  [ "$RC" = 0 ] || fail "review 1, its fix and what follows of c7 did not run (exit $RC): $(tail -n 5 "$T/$CASE/run.out") $(cat "$T/$CASE/blocked" 2>/dev/null)"
}
# rt_dwfix's default <after>: the fix went on with no block, and review 2 runs or reuses review 1.
RT_REVIEW2='[ "$go" = next ] && [ ! -e "$T/$CASE/blocked" ] || exit 6; pass=2; cardreview || exit 7'

# Bug the keep must not cause: a fix that changed nothing and asks the owner a question must stop for the owner with
# the fix's own evidence (dwchecked()'s ownerwait() blocks before dwheld() runs), never with review 1's lines.
t_reusetreedwowner() {
  rt_dwfix $'Which function is meant?\nNEEDS-OWNER: a() or b()\n\n## Done when\nD1 met: a() in f.sh:2 now returns 1' \
    '[ -s "$T/$CASE/blocked" ] || exit 6'
  grep -q 'a() or b()' "$T/$CASE/blocked" && [ "$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)" = 1 ] && grep -q '^D1 met: a() in f.sh:2' "$T/$CASE/after" \
    || fail "a fix that changed nothing and replied NEEDS-OWNER did not stop for the owner with its own evidence: blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)], review passes [$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)], evidence: $(cat "$T/$CASE/after")"
}

# dwhold() of $FXWT (rt_card) with <held> as its evidence, then <new> written as donewhen() writes it, and dwheld() on
# the same tree, HEAD and issue (no reply: no owner question), after <commands>. The evidence then goes to $T/$CASE/after.
rt_held() { # <held> <new> [<commands>]
  rt_card
  RT_HELD=$1 RT_NEW=$2 fx_in 'wt=$FXWT; t=$(git -C "$wt" write-tree) || exit 3; printf "%s\n" "$RT_HELD" > "$wt.donewhen"; h=$(dwhold "$wt" "$t" "{}")
    printf "%s\n" "$RT_NEW" > "$wt.donewhen"; '"${3:-}"'
    dwheld "$wt" "$h" "$t" "{}" || exit 4; cp "$wt.donewhen" "$T/$CASE/after"'
  [ "$RC" = 0 ] || fail "dwhold() and dwheld() did not run (exit $RC): $(tail -n 5 "$T/$CASE/run.out")"
}

# Bug: dwnotmet() read the item number as text, so `D01 not met` beside a held `D1 not met` (one item to DONEWHEN)
# counted as a new contradiction and sent a fix that changed nothing back to review.
t_reusetreedwnum() {
  rt_held 'D1 not met: the guard is open' 'D01 not met: the guard is still open'
  [ "$(cat "$T/$CASE/after")" = 'D1 not met: the guard is open' ] || fail "D01 not met against a held D1 not met dropped the held evidence: $(cat "$T/$CASE/after")"
}

# Bug: dwheld() wrote the held evidence through <worktree>.donewhen.new, so a symlink a session left there (to a file
# outside the worktree) had that file overwritten; a symlink at <worktree>.donewhen itself is replaced, not written through.
t_reusetreedwlink() {
  local o=$T/$CASE-out; printf 'OUTSIDE\n' > "$o.1" && printf 'OUTSIDE\n' > "$o.2" || fail "no outside files"
  rt_held 'D1 met: f.sh:2 returns 1' 'D1 met: reworded' 'rm -f "$wt.donewhen" && ln -s "$T/$CASE-out.1" "$wt.donewhen" && ln -s "$T/$CASE-out.2" "$wt.donewhen.new" || exit 5'
  [ "$(cat "$o.1")$(cat "$o.2")" = 'OUTSIDEOUTSIDE' ] || fail "dwheld() wrote through a symlink to a file outside the worktree: $(cat "$o.1") / $(cat "$o.2")"
  [ ! -L "$FXWT.donewhen" ] && [ "$(cat "$FXWT.donewhen")" = 'D1 met: f.sh:2 returns 1' ] || fail "the held evidence is not a plain <worktree>.donewhen: $(ls -l "$FXWT.donewhen")"
}

# Bug: a review fix that changed nothing replied with its D1 line reworded; donewhen() wrote that line over the evidence
# review 1 read, so what reviewseen() shows (cseen) changed, reusable() missed and a second review and judge ran on the
# same tree, main and issue.
t_reusetreedw() {
  rt_dwfix $'Nothing to change.\n\n## Done when\nD1 met: a() in f.sh:2 now returns 1'
  [ "$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)" = 1 ] \
    || fail "review sessions ran on passes [$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)], not [1]: a fix that changed nothing must keep review 1's Done-when evidence, so review 2 reuses review 1"
  cmp -s "$T/$CASE/held" "$T/$CASE/after" || fail "the evidence after the fix that changed nothing is not the one review 1 read: $(cat "$T/$CASE/after")"
}

# Bug the keep must not cause: a fix that changed nothing but says an item is now not met kept the old `met` line, so
# review 2 was skipped on evidence the fix's own reply contradicts.
t_reusetreedwnotmet() {
  rt_dwfix $'f.sh:2 does not hold it.\n\n## Done when\nD1 not met: a() still returns 0 on some paths'
  [ "$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)" = '1 2' ] && grep -q '^D1 not met: ' "$T/$CASE/after" \
    || fail "after a fix replying 'D1 not met', review sessions ran on passes [$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)], not [1 2], with the evidence: $(cat "$T/$CASE/after")"
}

# Bug the keep must not cause: a fix that changed nothing but added an `Assumed: ` line kept the old evidence, and
# review 2 must still read that guess.
t_reusetreedwassumed() {
  rt_dwfix $'Nothing to change.\nAssumed: a() is the only caller: the issue names no other\n\n## Done when\nD1 met: a() in f.sh:2 now returns 1'
  [ "$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)" = '1 2' ] && grep -q '^D1 met: a() in f.sh:2' "$T/$CASE/after" \
    || fail "after a fix adding an Assumed: line, review sessions ran on passes [$(paste -sd' ' "$T/$CASE/sessions" 2>/dev/null)], not [1 2], with the evidence: $(cat "$T/$CASE/after")"
}

# Card c7 (an issue with one Done-when item) after its build, which changed f.sh and g.sh: the reply
# `D1 met: f.sh:2 returns 1` (g.sh not cited) through the real checked() (its project and docs checks stubbed to pass),
# then <before>, then <gate>, a real gate as card() calls it.
# Its fix session runs <fix> in the worktree and replies as a gate fix does, with no D<n> line. Each session's prompt
# goes to $T/$CASE/prompts after a line `session`; block() reasons to $T/$CASE/blocked; run.out ends `gate <exit>`.
rt_gate() { # <gate> <fix> [<before>]
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "## Done when\n- a() returns 1"')]"
  tune '.lint = {commands: [{files: ["*.sh"], run: "true {files}"}]}'
  fx_wt 'sed -i 2s/0/1/ f.sh g.sh' f.sh $'a() {\n  return 0\n}\nb() {\n  return 0\n}' g.sh $'c() {\n  return 0\n}'
  RT_FIX=$2 fx_in 'c=c7 n=7 wt=$FXWT cfix="" lfix=""; issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; trialflag() { :; }; treecheck() { return 0; }; docschecked() { return 0; }; warmon() { :; }; giveway() { :; }; readyrm() { :; }; askhold() { :; }
    block() { printf "%s\n" "$4" >> "$T/$CASE/blocked"; }
    session() { printf "session\n%s\n" "$2" >> "$T/$CASE/prompts"; (cd "$1" && eval "$RT_FIX") || exit 8; jq -cn "{type: \"result\", result: \"Fixed the finding.\"}" > "$1.out"; echo "{}"; }
    jq -cn "{type: \"result\", result: \"Built.\n\n## Done when\nD1 met: f.sh:2 returns 1\"}" > "$wt.out"
    checked "$c" "$n" "$wt" "$issue" brief build "{}" || exit 5
    '"${3:-}"'
    '"$1"'; echo "gate $?"'
  [ "$RC" = 0 ] || fail "the build's check and the gate of c7 did not run (exit $RC): $(tail -n 5 "$T/$CASE/run.out") $(cat "$T/$CASE/blocked" 2>/dev/null)"
}
# The contract gate of rt_gate, its check refusing the change once (contractrun() exit 2).
RT_CONTRACT='contractrun() { CONTRACT_OUT="BLOCKED: f.sh writes the record with no test"; return 2; }; contractwaived() { return 1; }; contractgate "$c" "$n" "$wt" "$issue" brief br'
# rt_gate's sessions, and those told the Done-when check failed (DWFIX).
rt_sessions() { printf '%s %s' "$(grep -c '^session$' "$T/$CASE/prompts" 2>/dev/null)" "$(grep -c '^# The Done-when check failed' "$T/$CASE/prompts" 2>/dev/null)"; }

# Bug (#2932): a contract gate's fix replies with the fix alone (no D<n> line); checked() ran the Done-when check on
# that reply, every item failed, and a second, cold DWFIX session ran only to say the build's evidence again.
t_reusetreegatecontract() {
  rt_gate "$RT_CONTRACT" 'echo "# a test now covers the writer" >> g.sh'
  [ "$(rt_sessions)" = '1 0' ] && grep -qx 'gate 2' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/blocked" ] \
    && [ "$(st 'select(.step == "fix") | .doneWhen.met' | paste -sd' ')" = 1 ] && grep -qx 'D1 met: f.sh:2 returns 1' "$FXWT.donewhen" \
    || fail "the contract fix took [sessions, DWFIX sessions] [$(rt_sessions)], not [1 0], or its line lost the build's evidence: $(tail -n 1 "$T/$CASE/run.out"), blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)], fix lines $(st 'select(.step == "fix") | .doneWhen' | paste -sd' ')"
}

# Bug (#2932) at the lint landing gate: its fix's reply has no D<n> line either, and checked() sent it to a DWFIX session.
t_reusetreegatelint() {
  rt_gate 'lintrule() { return 0; }; lintstands() { return 1; }; lintline() { :; }; lintfound() { :; }
    lintrun() { echo "{\"n\": 1, \"run\": \"x\", \"reported\": [{\"file\": \"g.sh\", \"line\": 2, \"text\": \"bad\"}]}" > "$4"; return 1; }
    lintgate "$c" "$n" "$wt" "$issue" brief br land' 'echo "# lint fixed" >> g.sh'
  [ "$(rt_sessions)" = '1 0' ] && grep -qx 'gate 2' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/blocked" ] \
    && [ "$(st 'select(.step == "fix") | .doneWhen.met' | paste -sd' ')" = 1 ] \
    || fail "the lint fix took [sessions, DWFIX sessions] [$(rt_sessions)], not [1 0]: $(tail -n 1 "$T/$CASE/run.out"), blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)]"
}

# Bug the change must not cause: with no saved reply (here removed before the gate), a gate fix's change would go
# unchecked; it falls back to checked(), whose check of the fix's reply goes to its DWFIX session.
t_reusetreegatenone() {
  rt_gate "$RT_CONTRACT" 'echo "# fixed" >> f.sh' 'rm -f "$wt.dwreply"'
  [ "$(rt_sessions)" = '2 1' ] || fail "with no saved reply, the contract fix took [sessions, DWFIX sessions] [$(rt_sessions)], not [2 1]"
}

# Bug (#2932) at the trailer gate of cardready(): its fix writes the trailers alone and replies with no D<n> line, and
# checked() sent that reply to a DWFIX session.
t_reusetreegatetrailer() {
  rt_gate 'tsess="" sprompt=brief br="" go=""; lintkept() { :; }; vislines() { echo null; }; lintrule() { return 1; }; visgate() { return 0; }; cardhung() { return 1; }
    owing() { echo "{\"token\": \"Rollout-Note\", \"ask\": \"Say how it rolls out.\", \"paths\": [\"g.sh\"]}"; }
    cardready; [ "$go" = next ]' 'echo "Rollout-Note: none" > "$1.trailers"'
  [ "$(rt_sessions)" = '1 0' ] && grep -qx 'gate 0' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/blocked" ] \
    && [ "$(st 'select(.step == "fix") | .doneWhen.met' | paste -sd' ')" = 1 ] \
    || fail "the trailer fix took [sessions, DWFIX sessions] [$(rt_sessions)], not [1 0], or did not go round: $(tail -n 1 "$T/$CASE/run.out"), blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)]"
}

# Bug the change must not cause: a gate fix that removes the cited file, or changes it while it stays, leaves the
# saved evidence untrue (dwagain() checks only that a cited path is there), so the fix's own reply goes to the
# Done-when check and its DWFIX session, as checked() does.
t_reusetreegatebroke() {
  rt_gate "$RT_CONTRACT" 'rm f.sh'
  [ "$(rt_sessions)" = '2 1' ] || fail "after a contract fix removed the cited f.sh, [sessions, DWFIX sessions] were [$(rt_sessions)], not [2 1]: blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)]"
}
t_reusetreegatecited() {
  rt_gate "$RT_CONTRACT" 'sed -i 2s/1/0/ f.sh'
  [ "$(rt_sessions)" = '2 1' ] || fail "after a contract fix put a() in the cited f.sh back to return 0, [sessions, DWFIX sessions] were [$(rt_sessions)], not [2 1]: blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)]"
}
# Bug the change must not cause: the saved evidence is checked again on the tree the gate fix left, so a fix that
# adds a TODO the reply does not name, in a file it does not cite, blocks the card with no DWFIX session.
t_reusetreegatemark() {
  rt_gate "$RT_CONTRACT" 'echo "# TODO cover c()" >> g.sh'
  [ "$(rt_sessions)" = '1 0' ] && grep -qx 'gate 1' "$T/$CASE/run.out" && grep -q '^the Done-when check failed after a fix session: TODO added in g.sh is not named in the reply' "$T/$CASE/blocked" \
    || fail "a contract fix that added a TODO took [sessions, DWFIX sessions] [$(rt_sessions)], not [1 0], or did not block with it: $(tail -n 1 "$T/$CASE/run.out"), blocked [$(cat "$T/$CASE/blocked" 2>/dev/null)]"
}

# Bug: dwsaved() read a reply that is not the one saved for this issue: a symlink a session left at <worktree>.dwreply,
# one saved before the issue was edited, an empty one, or one whose first line has no tree (so dwcited() has no tree
# to compare). Each fails, so the gate falls back to checked(); the one it keeps gives the tree its check read.
t_reusetreedwsaved() {
  rt_card
  fx_in 'wt=$FXWT; h="$(cksum <<<"{\"body\": 1}" | tr " " :)"; dwsave "$wt" "{\"body\": 1}" "the reply"
    [ "$(dwsaved "$wt" "{\"body\": 1}")" = "$(treeof "$wt")"$'"'"'\nthe reply'"'"' ] && echo same
    dwsaved "$wt" "{\"body\": 2}" || echo "edited: none"
    dwsave "$wt" "{\"body\": 1}" ""; dwsaved "$wt" "{\"body\": 1}" || echo "empty: none"
    printf "%s\n" "$h" "no tree" > "$wt.dwreply"; dwsaved "$wt" "{\"body\": 1}" || echo "no tree: none"
    printf "%s\n" "$h $(treeof "$wt")" "forged" > "$T/$CASE-out"; rm -f "$wt.dwreply"; ln -s "$T/$CASE-out" "$wt.dwreply"
    dwsaved "$wt" "{\"body\": 1}" || echo "symlink: none"; rm -f "$T/$CASE-out"'
  [ "$(cat "$T/$CASE/run.out")" = $'same\nedited: none\nempty: none\nno tree: none\nsymlink: none' ] || fail "dwsaved() read a reply it must refuse: $(cat "$T/$CASE/run.out")"
}
