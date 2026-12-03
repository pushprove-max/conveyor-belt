#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Mutation checks off withdraws each Done-when item that asks for a mutation target
# (mutitem(), lib/donewhen.sh) from the brief (issuepart(), lib/session.sh) and from the Done-when check (donewhen(),
# dwform() for precheck): with no check run, such an item could never be met, and the card went to a fix session. A
# card whose every item is withdrawn closes before its build step (dwallgone(), goneclose(), lib/dwgone.sh).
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
  # The line under the heading: the issue's own Done-when section holds the same item, so a heading with no item passed.
  [ "$(grep -xF -A1 "$DMWHY" <<<"$out" | sed -n 2p)" = '- tests catch at least 70% of mutants' ] \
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
# Bug it catches too: a precheck that skipped the Done-when form (dwform()) passed the case: it must pass the reply that
# answers D1 and still refuse one that answers no item, for its D1 alone.
t_dwmutprecheck() {
  local out rc=0
  setup "[$(issue 7 2026-01-01 | jq -c --arg b "$DMBODY" '.body = $b')]"
  loop control rules mutwhen=off > /dev/null || fail "control rules mutwhen=off was refused"
  fx_wt 'echo two >> a.txt' b.txt one
  printf '%s\n' "$DMREPLY" > "$T/$CASE/reply"
  out=$(cd "$FXWT" && CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" precheck 7 "$T/$CASE/reply" 2>&1) || rc=$?
  [ "$rc" = 0 ] && grep -qxF 'precheck: passed' <<<"$out" && ! grep -q 'D2' <<<"$out" && ! grep -q 'conveyor precheck:' <<<"$out" \
    || fail "precheck 7 on a reply that answers D1 alone, D2 withdrawn, asked for D2 or did not pass (exit $rc): $out"
  printf 'Done.\n' > "$T/$CASE/reply"; rc=0
  out=$(cd "$FXWT" && CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" precheck 7 "$T/$CASE/reply" 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -qF 'D1: no `D1 met:`' <<<"$out" && ! grep -q 'D2' <<<"$out" \
    || fail "precheck 7 on a reply that answers no item, D2 withdrawn, did not fail for D1 alone (exit $rc): $out"
}

DMGONE='every Done-when item asks for a mutation result, and the rule Mutation checks is off'
DMONLY=$'Follow-up of #7: slice 2 of 2.\n\n## Done when\n- tests catch at least 70% of mutants'
# A split part of #7 with no GitHub issue (a card of issue 0, as splitcards() files it), whose body is <body>, with the
# rule Mutation checks at <mutwhen>; its pick, then card() as the loop runs it (cardrun(), lib/run.sh). The build
# session makes no change, so a card that builds blocks with nothing to review. DMPART: the part's entry id.
dmpart() { # <mutwhen> <body>
  setup "[$(issue 7 2026-01-01)]"
  loop control rules "mutwhen=$1" > /dev/null || fail "control rules mutwhen=$1 was refused"
  : > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  DMB=$2 fx_in 'tcadd "" "Part" "$DMB" "" "Split part of #7" "[\"follow-up\"]" 7'
  DMPART=$(cat "$T/$CASE/run.out"); [ "$RC" = 0 ] && [ -n "$DMPART" ] || fail "the split part was not queued (exit $RC): $DMPART"
  fx_in 'read -r c _ < <(locked pick "" "" "[]") && [ "$c" = "'"$DMPART"'" ] && card "$c" 0'
}

# D2. Bug it catches: with the rule off, a split part whose only item asks for a mutation score still ran a session,
# which changed nothing and blocked the card; nor did the part count as done, so a part after it waited for ever.
t_dwmutgone() {
  dmpart off "$DMONLY"
  [ "$RC" = 0 ] || fail "card() of the part exited non-zero (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$DMPART\" and .step == \"closed\") | .reason")" = "$DMGONE" ] \
    || fail "the part whose only item is withdrawn did not close with the reason: $(st "select(.card == \"$DMPART\") | [.step, .reason] | @json")"
  [ ! -s "$STUB/sessions" ] || fail "the withdrawn part started a session: $(cat "$STUB/sessions")"
  [ ! -e "$T/$CASE/cards/$DMPART" ] || fail "the closed part kept its worktree"
  # Done for its parent: a sibling whose `Depends on:` names the part is picked (TADONE, the reading the parent's close uses too).
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  DMB="Depends on: $DMPART"$'\n\n## Done when\n- the parser handles empty input' fx_in 'tcadd "" "Next" "$DMB" "" "Split part of #7" "[\"follow-up\"]" 7'
  local next; next=$(cat "$T/$CASE/run.out")
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && [ "$(cut -d ' ' -f 1 "$T/$CASE/run.out" | grep '^c[0-9]')" = "$next" ] || fail "the part that depends on the closed part $DMPART was not picked: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals list): dwallgone() lost its guard for a card with no Done-when items (no heading, or a
# heading with no item), which then closed unbuilt; or it held that exactly one item is withdrawn, so a card whose two
# items are both withdrawn was built; or it closed a card with one of two items kept.
t_dwmutallgone() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules mutwhen=off > /dev/null || fail "control rules mutwhen=off was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  DMB=$DMBODY fx_in 'for b in "A fault." $'"'"'A fault.\n\n## Done when\n'"'"' $'"'"'A fault.\n\n## Done when\n- tests catch at least 70% of mutants\n- tests catch at least 80% of mutants in lib/b.sh'"'"' "$DMB"; do
      dwallgone "$(jq -cn --arg b "$b" "{number: 7, title: \"t\", body: \$b}")" && echo gone || echo kept; done'
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = 'kept kept gone kept ' ] \
    || fail "dwallgone with the rule off, on no Done when, a Done when with no item, two mutation targets, and one of two (want kept kept gone kept; exit $RC): $(cat "$T/$CASE/run.out")"
}

# D2. Bug it catches: the close ran with the rule on too, so a mutation target no check withdrew was dropped unbuilt.
t_dwmuttest() {
  dmpart test "$DMONLY"
  [ -s "$STUB/sessions" ] || fail "with the rule test, the part did not start its build: $(st "select(.card == \"$DMPART\") | [.step, .reason] | @json")"
  [ -z "$(st 'select(.step == "closed")')" ] || fail "with the rule test, the part was closed: $(st 'select(.step == "closed")')"
}

# D4. Bug it catches: an item about the mutation check's own code (no level to reach) closed its card unbuilt.
t_dwmutbuilds() {
  dmpart off $'Part.\n\n## Done when\n- a `.mut.*` file written 30 s ago keeps the card off the stuck list\n- mutation checks run on a test slot'
  [ -s "$STUB/sessions" ] || fail "the part with no mutation target did not start its build: $(st "select(.card == \"$DMPART\") | [.step, .reason] | @json")"
  [ -z "$(st 'select(.step == "closed")')" ] || fail "the part with no mutation target was closed: $(st 'select(.step == "closed")')"
}

# D3. Bug it catches: a card of a GitHub issue closed this way left its issue open, so the belt picked it again.
t_dwmutissue() {
  setup "[$(issue 7 2026-01-01 | jq -c --arg b "$DMONLY" '.body = $b')]"
  loop control rules mutwhen=off > /dev/null || fail "control rules mutwhen=off was refused"
  fx_in 'read -r c n _ < <(locked pick "" "" "$(asked)") && [ "$n" = 7 ] && card "$c" 7'
  [ "$RC" = 0 ] || fail "the pick and card() of #7 exited non-zero (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && grep -qF "$DMGONE" "$STUB/close-comments" \
    || fail "#7 was not closed with the reason as its comment: $(cat "$STUB/closed" "$STUB/close-comments" 2>&1)"
  [ "$(st 'select(.step == "closed") | .reason')" = "$DMGONE" ] && [ ! -s "$STUB/sessions" ] \
    || fail "card of #7 did not close before a session: $(st 'select(.step | IN("closed", "blocked")) | .reason'); $(cat "$STUB/sessions" 2>&1)"
}
