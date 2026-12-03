#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the standing kinds of routine yes (the pack's auto.standing, lib/standing.sh): the Rules tab's switch
# (`conveyor.sh auto standing`), the Foreman's log of an act (`auto act`), and the follow-up the engine itself does not
# hold under review-followup (followups(), lib/followups.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: a kind turned on in the Rules tab is not in the pack, or not in what the Foreman is told (auto standing); an act
# under a kind that is on is not logged in the ruling log with its kind and source "standing", or gives the owner no
# line; an act under a kind that is off is logged, so the Foreman takes a step the owner never said yes to.
t_standing() {
  local out id; setup '[]'; export CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  out=$(cd "$R" && loop auto standing) && [ -z "$out" ] || fail "auto standing with no kind on: $out"
  out=$(cd "$R" && loop auto standing fixed-block on && loop auto standing asked-fix on && loop auto standing asked-fix on) || fail "standing on failed: $out"
  [ "$(jq -c .auto.standing "$R/.conveyor/project.json")" = '["asked-fix","fixed-block"]' ] || fail "the pack's kinds: $(jq -c .auto "$R/.conveyor/project.json")"
  # The Rules tab reads the kinds from the snapshot, and the pack's push.check (#395, Test before a push): one it is
  # not given shows the owner the wrong switch. And the pack's lint commands (#261), which the tab lists beside the rule
  # Lint check: without them the owner cannot see what the rule runs.
  tune '.push.check = false | .lint = {commands: [{files: ["*.sh"], run: "shellcheck {files}", triggers: [".shellcheckrc"]}]}'
  [ "$(cd "$R" && loop snapshot | jq -c '[.standing, .pushCheck, .lintCommands]')" = '[["asked-fix","fixed-block"],false,[{"run":"shellcheck {files}","files":["*.sh"]}]]' ] \
    || fail "the snapshot's kinds, push.check and lint commands: $(cd "$R" && loop snapshot | jq -c '[.standing, .pushCheck, .lintCommands]')"
  out=$(cd "$R" && loop auto standing)
  grep -qF -- '- asked-fix: ' <<<"$out" && grep -qF -- '- fixed-block: ' <<<"$out" && ! grep -qF -- '- release-check: ' <<<"$out" \
    && grep -qF -- '- Still ask the owner, whatever the kind: ' <<<"$out" || fail "auto standing does not list the kinds on, with their limits: $out"
  # The Foreman reads this line as its rule: "the owner did not ask for" holds for an engine change as for a release
  # (docs/foreman.md), so an engine change the owner asked for, as asked-fix files it, does not go back for a yes.
  grep -qF -- 'lands or pushes) or a release, each one the owner did not ask for;' <<<"$out" \
    || fail "auto standing's still-ask line does not tie 'the owner did not ask for' to engine changes as to releases: $(grep -F 'Still ask' <<<"$out")"
  # auto rules is this machine's auto mode only: the kinds of this checkout's pack in it would overrule those of the
  # host's pack, which the Foreman's start asks for (foreman.sh), in the setup where the belt runs on another host.
  out=$(cd "$R" && loop auto rules) && [ -z "$out" ] || fail "auto rules with auto off names this checkout's kinds: $out"
  out=$(cd "$R" && loop auto act asked-fix 'filed #12 as the owner asked, and released it') || fail "act failed: $out"
  id=$(jq -r 'select(.source == "standing" and .kind == "asked-fix" and .answer == "filed #12 as the owner asked, and released it") | .id' "$CONVEYOR_RULING_LOG")
  [[ $id == *-s-* ]] && [ "$out" = "Done without asking (asked-fix): filed #12 as the owner asked, and released it; logged as $id." ] \
    || fail "the act's log row or its line for the owner: $out; $(cat "$CONVEYOR_RULING_LOG")"
  out=$(cd "$R" && loop auto act release-check 'filed a fix card' 2>&1) && fail "an act under a kind that is off passed: $out"
  out=$(cd "$R" && loop auto standing asked-fix off && loop auto act asked-fix 'filed #13' 2>&1) && fail "an act under a kind turned off passed: $out"
  [ "$(wc -l < "$CONVEYOR_RULING_LOG")" = 1 ] && [ "$(jq -c .auto.standing "$R/.conveyor/project.json")" = '["fixed-block"]' ] \
    || fail "a kind that is off logged an act, or was not turned off: $(cat "$CONVEYOR_RULING_LOG") $(jq -c .auto "$R/.conveyor/project.json")"
}

# Bug (#758): the Foreman filed a red release run's fix cards with no line the engine reads, so nothing knew they were
# that run's fixes and release-prep never started again once they landed (relfixes(), lib/fulltest.sh).
t_standingrelfix() {
  local out; setup '[]'
  tune '.auto.standing = ["release-check"]'
  out=$(cd "$R" && loop auto standing) || fail "auto standing failed: $out"
  grep -F -- '- release-check: ' <<<"$out" | grep -qF 'with the line `Release fix: <version>` in its body' \
    || fail "release-check does not tell the Foreman to write the Release fix line in each fix card: $out"
  # Bug it catches (review of #1638): the rule left out how a release goes on once its fix cards land, and named no
  # command that prints it, so the Foreman did not know that the engine starts release-prep again for a red test file.
  grep -F -- '- release-check: ' <<<"$out" | grep -qF 'Then do what `auto standing release-check how` prints.' \
    || fail "release-check does not name the command that prints how the release goes on: $out"
  out=$(cd "$R" && loop auto standing release-check how) \
    && grep -qF 'Once every fix card has landed, the engine starts `release-run prep <version>` for a red test file; for another check, go on with the release.' <<<"$out" \
    || fail "auto standing release-check how does not say how the release goes on once its fix cards land: $out"
}

# Bug: when `auto reserved` fails on the card's host (an owner's profile there that cannot be read), the watcher wakes
# the Foreman with the block's own reason and runs no retry (retryable(), pylib/foreman/common_wake.py). A review-retry rule that
# names only a failed retry and a reserved-word block lets the Foreman tell the owner a retry failed when none ran.
# Bug: reviewretry() (foreman/watch-conveyor.sh) also wakes the Foreman after a retry that worked when
# `auto act review-retry` fails ("was retried (review-retry), but the act was not logged"); a rule that calls every
# wake a failed retry lets the Foreman tell the owner that retry failed.
t_standingretry() {
  local out; setup '[]'
  tune '.auto.standing = ["review-retry"]'
  out=$(cd "$R" && loop auto standing) || fail "auto standing failed: $out"
  out=$(grep -F -- '- review-retry: ' <<<"$out")
  # The wakes of review-retry are the rest of its rule (`auto standing review-retry how`), so the start stays under its
  # limit: the line names that command, and the command prints the rule's words.
  grep -qF 'you take no step for it, log nothing and tell the owner nothing of it. On a wake for such a card, do what `auto standing review-retry how` prints' <<<"$out" \
    || fail "review-retry does not name the command that prints what to do on its wakes: $out"
  out=$(cd "$R" && loop auto standing review-retry how) || fail "auto standing review-retry how failed: $out"
  grep -qF 'a block the watcher did not retry, as it could not read auto.reserved' <<<"$out" && grep -qF 'do not say that a retry failed' <<<"$out" \
    || fail "review-retry does not tell the Foreman of a block the watcher could not retry: $out"
  grep -qF 'was retried (review-retry), but the act was not logged' <<<"$out" && grep -qF 'do not say that the retry failed' <<<"$out" \
    || fail "review-retry calls a retry that worked but was not logged a failed retry: $out"
  # Bug (#1589): the watcher gives an issue back once and leaves its second review block blocked, with no note; a
  # rule that does not name that wake lets the Foreman retry it by hand, or tell the owner a retry failed. The rule is
  # the Foreman's instruction text, so its words are what can be checked. The engine gives the issue back too while
  # the watcher is down, and the host refuses the watcher's late retry of a second block: the rule names both.
  grep -qF 'a second such block of an issue that review-retry already gave back once (the watcher, or the engine while the watcher was down)' <<<"$out" \
    && grep -qF 'one that says review-retry already gave the issue back once is such a second block' <<<"$out" \
    && grep -qF 'Ask the owner for the last three, do not retry them' <<<"$out" \
    || fail "review-retry does not tell the Foreman to leave an issue's second review block to the owner: $out"
}

# A card's worktree beside main, its change to the pipeline file a.txt staged, and its NO-GO review with three findings
# on a.txt: one names only a.txt, one names lib/b.sh too (another pipeline file, not in the change), and one names only
# a.txt but holds "security", a word of the default auto.reserved. followups()
# files them, as a landing card does; the pack's kinds are <auto.standing json>. The held findings share one
# follow-up, the others another (#1893): it prints <the follow-ups json>. With <findings> (one a line), the review has
# those in place of the three; with "card", the rule followupissues is off, so each follow-up is a card with no issue.
# STLOG, when set, is the ruling log in place of rulings.jsonl.
stfu() { # <auto.standing json> <the follow-ups json> [<findings> [card]]
  local w=$T/$CASE/wt
  setup "[$(issue 7 2026-01-01 P1)]"; tune --argjson k "$1" '.pipelineFiles = ["a.txt", "lib/"] | .auto.standing = $k'
  [ "${4:-}" != card ] || loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  export CONVEYOR_RULING_LOG=${STLOG:-$T/$CASE/rulings.jsonl}
  git -C "$R" worktree add -q --detach "$w" && echo two >> "$w/a.txt" && git -C "$w" add a.txt || fail "the card's worktree"
  printf '%s\n' "${3:-[P1] a.txt:2 the new line is wrong
[P1] a.txt:2 does not match lib/b.sh:3
[P1] a.txt:2 Fix the Security check}" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$w.review"
  out=$( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && followups c1-7 "$(issue 7 2026-01-01 P1)" "$w.review" ) \
    && [ "$out" = "$2" ] || fail "the follow-ups $2 were not filed: $out"
}
# Bugs: with review-followup on, a follow-up that only corrects its parent card's change waits held for the owner's
# yes, or is not held but not logged; one that names another file of the pipeline, or holds a word of auto.reserved,
# is let through. #2542 D2: those two file no card: each goes on the self-heals list as harm, the one on lib/b.sh with
# PIPEHEAL, the one with the reserved word with PIPERES. Bug: each was a held card that waited in Needs you.
t_standingfu() {
  stfu '["review-followup"]' '[100101]'
  [ "$(jq -c .held "$ST/control.json")" = '[]' ] && [ "$(jq -sc 'map([.body | split("\n")[] | select(startswith("Finding: "))])' "$STUB/filed")" = '[["Finding: [P1] a.txt:2 the new line is wrong"]]' ] \
    || fail "with the kind on, held $(jq -c .held "$ST/control.json"), or not one card #100101 of the finding on a.txt alone: $(cat "$STUB/filed")"
  [ "$(jq -c -s 'map([.finding, (.why | test("names a pipeline file")), (.why | test("auto.reserved")), .effect])' "$ST/selfheals.jsonl")" \
    = '[["[P1] a.txt:2 does not match lib/b.sh:3",true,false,"harm"],["[P1] a.txt:2 Fix the Security check",false,true,"harm"]]' ] \
    || fail "with the kind on, the findings that name lib/b.sh and the reserved word Security are not on the self-heals list as harm with PIPEHEAL and PIPERES: $(cat "$ST/selfheals.jsonl" 2>&1)"
  [ "$(jq -r 'select(.source == "standing" and .kind == "review-followup") | .answer | test("^#100101, a follow-up of #7 \\(card c1-7\\), was not held: its finding names only files")' "$CONVEYOR_RULING_LOG")" = true ] \
    || fail "the follow-up not held was not logged once: $(cat "$CONVEYOR_RULING_LOG" 2>&1)"
}
# Bug it catches: a [cleanup] P3 that a word of auto.reserved (Security) stops (PIPERES) went on the self-heals list as
# harm, so its batch was built as a bug with no Cleanup: line. Odd data: the P3 with no mark beside it stays harm.
t_standingfuresclean() {
  stfu '["review-followup"]' '[]' '[P3][cleanup] a.txt:2 Fix the Security comment
[P3] a.txt:2 Fix the Security check'
  [ "$(jq -c -s 'map([.finding, (.why | test("auto.reserved")), .effect])' "$ST/selfheals.jsonl")" \
    = '[["[P3][cleanup] a.txt:2 Fix the Security comment",true,"cleanup"],["[P3] a.txt:2 Fix the Security check",true,"harm"]]' ] \
    || fail "with review-followup on, the findings '[P3][cleanup] a.txt:2 Fix the Security comment' and '[P3] a.txt:2 Fix the Security check' were not listed with PIPERES as cleanup and harm: $(cat "$ST/selfheals.jsonl" 2>&1)"
}
# Two findings that name only the card's own file a.txt, which one follow-up holds.
STFU2='[P1] a.txt:2 the new line is wrong
[P2] a.txt:3 the old line is gone'
STFU2LOG="was not held: its 2 findings name only files of that card's change: F1: [P1] a.txt:2 the new line is wrong; F2: [P2] a.txt:3 the old line is gone"
# Bug: the log of a grouped follow-up let through said "its findings" with no count and named only the first finding.
t_standingfugroup() {
  stfu '["review-followup"]' '[100101]' "$STFU2"
  [ "$(jq -c .held "$ST/control.json")" = '[]' ] || fail "the follow-up of two findings on a.txt alone was held: $(jq -c .held "$ST/control.json")"
  [ "$(jq -r 'select(.source == "standing") | .answer' "$CONVEYOR_RULING_LOG")" = "#100101, a follow-up of #7 (card c1-7), $STFU2LOG" ] \
    || fail "the log of the follow-up of the findings \"$STFU2\" does not count and name both: $(cat "$CONVEYOR_RULING_LOG" 2>&1)"
}
# Bug: the log of a follow-up that groups a finding off the pipeline (docs/x.md) with one the standing order lets
# through counted neither: it must say 1 of the 2, and name the freed one by its place in the body (F2).
t_standingfupart() {
  stfu '["review-followup"]' '[100101]' '[P2] docs/x.md:1 the word is wrong
[P1] a.txt:2 the new line is wrong'
  [ "$(jq -c .held "$ST/control.json")" = '[]' ] || fail "the follow-up of a finding on docs/x.md and one on a.txt alone was held: $(jq -c .held "$ST/control.json")"
  [ "$(jq -r 'select(.source == "standing") | .answer' "$CONVEYOR_RULING_LOG")" = "#100101, a follow-up of #7 (card c1-7), was not held: 1 of its 2 findings name only files of that card's change: F2: [P1] a.txt:2 the new line is wrong" ] \
    || fail "the log of the follow-up of a finding on docs/x.md and one on a.txt alone does not count 1 of 2 and name F2: $(cat "$CONVEYOR_RULING_LOG" 2>&1)"
  # Bug: the row was not marked the engine's, so the Foreman's stop check (foreman/stop.sh) took it for an act on any
  # blocked card a quoted finding cites (foreman/stop-blocked.test.sh t_fake shows that check skips a row by "engine").
  [ "$(jq -r 'select(.source == "standing") | .by' "$CONVEYOR_RULING_LOG")" = engine ] \
    || fail "the log of the follow-up of the findings on docs/x.md and a.txt is not by \"engine\": $(cat "$CONVEYOR_RULING_LOG" 2>&1)"
}
# Bug: the log of a follow-up card with no GitHub issue did not name the card's id, or was not marked by "engine".
t_standingfucard() {
  local id
  stfu '["review-followup"]' '[]' "$STFU2" card
  id=$(jq -r '[.cards[] | .id] | if length == 1 then .[0] else "not one card: \(.)" end' "$ST/testactions/cards.json")
  [ "$(jq -r 'select(.source == "standing") | .answer' "$CONVEYOR_RULING_LOG")" = "card $id, a follow-up of #7 (card c1-7), $STFU2LOG" ] \
    && [ "$(jq -r 'select(.source == "standing") | .by' "$CONVEYOR_RULING_LOG")" = engine ] \
    && [ "$(jq -c '[.cards[] | .held // false]' "$ST/testactions/cards.json")" = '[false]' ] \
    || fail "the follow-up card $id of the findings \"$STFU2\" was held, or its log does not name it: $(cat "$CONVEYOR_RULING_LOG" 2>&1) $(cat "$ST/testactions/cards.json")"
}
# Bug: a follow-up card with no GitHub issue whose standing yes cannot be logged (the ruling log is under a file, so it
# cannot be written) goes unheld, with no record that the standing order let it through.
t_standingfucardnolog() {
  STLOG=$T/$CASE/wt.review/rulings.jsonl stfu '["review-followup"]' '[]' "$STFU2" card
  [ "$(jq -c '[.cards[] | .held // false]' "$ST/testactions/cards.json")" = '[true]' ] && [ ! -e "$CONVEYOR_RULING_LOG" ] \
    || fail "the follow-up card of the findings \"$STFU2\" whose log $CONVEYOR_RULING_LOG could not be written was not held: $(cat "$ST/testactions/cards.json")"
}
# Bug: with the kind off (as setup writes the pack), a follow-up on a pipeline file goes unheld with no one asked.
# #2542: each of the three findings goes on the self-heals list with PIPEHEAL, and no card is filed or let through.
t_standingfuoff() {
  stfu '[]' '[]'
  [ ! -s "$STUB/filed" ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] && [ ! -s "$CONVEYOR_RULING_LOG" ] \
    && [ "$(jq -s 'length == 3 and all((.why | test("names a pipeline file")) and .effect == "harm")' "$ST/selfheals.jsonl")" = true ] \
    || fail "with the kind off: filed $(cat "$STUB/filed" 2>&1); held $(jq -c .held "$ST/control.json"); log $(cat "$CONVEYOR_RULING_LOG" 2>&1); list $(cat "$ST/selfheals.jsonl" 2>&1)"
}
