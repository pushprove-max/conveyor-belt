#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Mutation checks off withdraws each Done-when item that asks for a mutation target
# (mutitem(), lib/donewhen.sh) from the brief (issuepart(), lib/session.sh) and from the Done-when check (donewhen(),
# dwform() for precheck): with no check run, such an item could never be met, and the card went to a fix session.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

DMWHY='Withdrawn: the rule Mutation checks is off. Do not work on these and do not ask about them.'
# Issue 7 with <body>, the rule Mutation checks at <mutwhen>, and c7's worktree with a change staged, whose session
# reply (<worktree>.out, as a Claude result) is <reply>. Prints the brief's issue part (issuepart(), which the build
# session and the review are both given: card.sh passes the same sprompt to reviewed()), a line `CHECK <donewhen()'s
# {items, met, failed}>`, the lines it kept in <worktree>.donewhen for the review, and `FORM <line>` for each line
# dwform() (precheck) prints.
dmrun() { # <mutwhen> <body> <reply>
  setup "[$(issue 7 2026-01-01 | jq -c --arg b "$2" '.body = $b')]"
  loop control rules "mutwhen=$1" > /dev/null || fail "control rules mutwhen=$1 was refused"
  fx_wt 'echo two >> a.txt' b.txt one
  jq -cn --arg r "$3" '{type: "result", is_error: false, result: $r}' > "$FXWT.out"
  printf '%s\n' "$3" > "$T/$CASE/reply"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  DMI=$(issue 7 2026-01-01 | jq -c --arg b "$2" '.body = $b') DMR=$T/$CASE/reply fx_in 'issuepart "$DMI" || exit 3
    echo "CHECK $(donewhen "$FXWT" "$DMI" | jq -c "{items, met, failed}")"; cat "$FXWT.donewhen"
    dwform "$FXWT" "$DMI" "$DMR" | sed "s/^/FORM /"'
  [ "$RC" = 0 ] || fail "issuepart, donewhen or dwform failed (exit $RC): $(cat "$T/$CASE/run.out")"
  cat "$T/$CASE/run.out"
}
DMBODY=$'A fault.\n\n## Done when\n- the parser handles empty input\n- tests catch at least 70% of mutants'
DMREPLY=$'Done.\n\n## Done when\nD1 met: t.test.sh case empty'

# Bug it catches: mutitem() took an item that only names mutation (no level to reach), or `.mut.` in a file name, for
# a mutation target and withdrew it; or missed one of the levels the rule names (a % number, percent, score, kill
# rate, at least <number>, all mutants) in any case.
t_dwmutitem() {
  local t bad=''
  . "$SRC/lib/donewhen.sh" || fail "lib/donewhen.sh could not be loaded"
  for t in 'tests catch at least 70% of mutants' 'the mutation score is 80 or more' 'MUTANTS: 90 percent are killed' \
    'the kill rate of mutants is over the minimum' 'a mutation check kills at least 3 of them' 'all mutants are killed' \
    'Mutation coverage reaches 75 %'; do
    mutitem "$t" || bad+=" [$t: not taken]"
  done
  for t in 'the parser handles empty input' 'a `.mut.*` file written 30 s ago keeps the card off the stuck list' \
    'mutation checks run on a test slot' 'mutants are listed in the log' 'the score reaches 80%' ''; do
    ! mutitem "$t" || bad+=" [$t: taken]"
  done
  [ -z "$bad" ] || fail "mutitem() read these items wrong:$bad"
}

# Bug it catches: with the rule Mutation checks off, an item asking for a mutation score stayed in the brief with no
# word, and the Done-when check failed the card for its missing D2 line (a fix session for a target no check measures).
t_dwmutoff() {
  local out
  out=$(dmrun off "$DMBODY" "$DMREPLY")
  grep -qxF "$DMWHY" <<<"$out" && grep -qxF -- '- tests catch at least 70% of mutants' <<<"$out" \
    || fail "the brief does not list the 70% item under Withdrawn: $out"
  ! grep -qx -- '- the parser handles empty input' <<<"$(sed -n "/^$DMWHY\$/,\$p" <<<"$out")" \
    || fail "the brief withdrew the parser item too: $out"
  grep -qxF 'CHECK {"items":2,"met":2,"failed":[]}' <<<"$out" || fail "donewhen() did not count the withdrawn D2 as met: $out"
  grep -qxF 'D2 met: withdrawn: the rule Mutation checks is off' <<<"$out" || fail "the review is not given D2's reason: $out"
  ! grep -q '^FORM ' <<<"$out" || fail "precheck's dwform() asked for the withdrawn D2: $out"
  ! grep -q 'D2 cites no test file' <<<"$out" || fail "the withdrawn D2 got a note that it cites no test file: $out"
}

# Bug it catches: the rule at both (checks run) still withdrew the mutation item, so a card landed with its score unmet.
t_dwmutboth() {
  local out
  out=$(dmrun both "$DMBODY" "$DMREPLY")
  ! grep -q '^Withdrawn' <<<"$out" || fail "the brief withdrew an item with the rule at both: $out"
  grep -qxF 'CHECK {"items":2,"met":1,"failed":["D2: no `D2 met:` or `D2 not met:` line in the `## Done when` section that ends the reply"]}' <<<"$out" \
    || fail "donewhen() did not ask for D2 with the rule at both: $out"
  grep -qxF 'FORM D2: no `D2 met:` or `D2 not met:` line in the `## Done when` section that ends the reply' <<<"$out" \
    || fail "precheck's dwform() did not ask for D2 with the rule at both: $out"
}

# Bug it catches: with the rule off, items that are about mutation checks but set no level to reach (a `.mut.*` file,
# a test slot) were withdrawn, and a mutation target the card's owner decisions name was withdrawn against the owner's
# decision; an item under `## Owner decisions` alone was listed as withdrawn.
t_dwmutkept() {
  local out
  out=$(dmrun off $'## Done when\n- a `.mut.*` file written 30 s ago keeps the card off the stuck list\n- mutation checks run on a test slot\n- tests catch at least 70% of mutants\n\n## Owner decisions\n- Keep the item: tests catch at least 70% of mutants\n- all mutants are killed' $'## Done when\nD1 met: t.test.sh case stuck')
  ! grep -q '^Withdrawn' <<<"$out" || fail "the brief withdrew an item that sets no level, or one the owner decided on: $out"
  grep -qF 'CHECK {"items":3,"met":1,"failed":["D2: no `D2 met:` or `D2 not met:` line in the `## Done when` section that ends the reply","D3: no `D3 met:` or `D3 not met:` line in the `## Done when` section that ends the reply"]}' <<<"$out" \
    || fail "donewhen() withdrew D2 or D3: $out"
  ! grep -q 'withdrawn: the rule' <<<"$out" || fail "the review was given a withdrawn line: $out"
}

# Bug it catches: `conveyor.sh precheck` did not load the rule (mutwhen()) and asked a session for the withdrawn D2
# that the engine counts as met. A CLI smoke: what is under test is the command's own loading of the engine files.
t_dwmutprecheck() {
  local out
  setup "[$(issue 7 2026-01-01 | jq -c --arg b "$DMBODY" '.body = $b')]"
  loop control rules mutwhen=off > /dev/null || fail "control rules mutwhen=off was refused"
  fx_wt 'echo two >> a.txt' b.txt one
  printf '%s\n' "$DMREPLY" > "$T/$CASE/reply"
  out=$(cd "$FXWT" && CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" precheck 7 "$T/$CASE/reply" 2>&1)
  ! grep -q 'D2' <<<"$out" && ! grep -q 'conveyor precheck:' <<<"$out" \
    || fail "precheck 7 on a reply that answers D1 alone, D2 withdrawn, asked for D2 or did not run: $out"
}
