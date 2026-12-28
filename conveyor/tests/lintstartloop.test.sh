#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the lint gate's start line before the card's first review (lintgate(), lib/lint.sh), as the review loop
# (card(), lib/card.sh) marks it and as the Board's snapshot reads it (jq/rows.jq, pylib/rowsview.py, snapshot/track.py).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/lintgate.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lint.sh"

lintfixstart() {
  ckpt after_build
  lintstub
  lintcmds '[{"files":["*.txt"],"run":"$L {files}"}]'
  echo BAD >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || fail "stage the first finding"
}

# Moving the original finding down a line and adding another must not earn a second session.
t_lintmovedblocks() {
  lintfixstart
  fx_in 'session() { echo fix >> "$STUB/did"; printf "BIG\nclean\nBAD\n" > "$1/a.txt"; echo "{}"; }
    checkedgate() { :; }
    block() { echo "$4"; }
    lintgate c7 7 "$FXWT" "{}" prompt br'
  [ "$RC" = 1 ] && [ "$(did)" = fix ] && grep -q "2 findings left after 1 fix session" "$T/$CASE/run.out" ||
    fail "moved finding and new finding did not block after one fix: $(did), $(cat "$T/$CASE/run.out")"
}

# At landing a new message in the same file merits a second fix, but a third message must block.
t_lintthirdblocks() {
  lintfixstart
  fx_in 'session() {
      echo fix >> "$STUB/did"
      if grep -q BAD "$1/a.txt"; then echo BIG > "$1/a.txt"; else echo @use > "$1/a.txt"; fi
      echo "{}"
    }
    checkedgate() { :; }
    block() { echo "$4"; }
    for pass in 1 2 3; do
      lintgate c7 7 "$FXWT" "{}" prompt br land
      rc=$?
      [ "$rc" = 2 ] || exit "$rc"
    done'
  [ "$RC" = 1 ] && [ "$(did)" = "fix fix" ] && grep -q "1 findings left after 2 fix sessions" "$T/$CASE/run.out" &&
    grep -q "E2 not defined" "$T/$CASE/run.out" ||
    fail "third finding did not block after two landing fixes: $(did), $(cat "$T/$CASE/run.out")"
}

# A finding with the same text in another file used to block the card after the first fix.
t_lintnewlands() {
  gatesetup "[$(issue 7 2026-01-01)]"
  echo "$GO" > "$STUB/review.1"
  gatesessions 'echo BAD >> a.txt' 'if grep -q BAD a.txt; then echo seven > a.txt; echo BAD > other.txt; else echo clean > other.txt; fi'
  fx_in 'cd "$R" || exit 1
    session() { cd "$1" || exit 1; echo "$2" > "$STUB/brief"; . "$STUB/build"; echo "{}"; }
    review() { cat "$STUB/review.1" > "$1.review"; echo "{}"; }
    card c7 7'
  [ "$(did)" = "build lintfix lintfix" ] && [ "$(git -C "$R" show main:other.txt)" = clean ] &&
    [ "$(st 'select(.issue == 7 and .step == "landed") | .issue')" = 7 ] ||
    fail "new lint finding did not get a second fix and land: $(did), $(st 'select(.step == "blocked") | .reason'), $(tail "$T/$CASE/run.out")"
}

# Bug it catches: card() set lrelint after each first pass of its review loop, also when pretest()'s run failed and its
# fix sent the loop on (go=next) before any review, so the review gate's lint of the next pass was not marked before
# "review" and the Board placed a card with no review at Land. card() runs with its steps before the review stubbed:
# pretest() sends the loop on in its first pass and ends the card in its second; lintgate() is the real one.
t_lintpretestpass() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'P=0
    cardtree() { go=""; }; splitcheck() { return 0; }; modelpick() { :; }; cardopen() { issue="{}" sprompt=prompt go=""; }; cardbuild() { go=""; }
    cardsubject() { echo subject; }; redbrief() { :; }; emptychange() { return 1; }; growbeside() { return 0; }
    reviewseen() { echo; }; reusable() { return 1; }; prereview() { go=""; }; checkedgate() { return 0; }
    lintrun() { LINT_WHY=""; : > "$4"; return 0; }
    pretest() {
      P=$((P + 1))
      if [ $P = 1 ]; then
        echo fix > "$FXWT/later"; git -C "$FXWT" add later || exit 1
        go=next
      else go=end; fi
    }
    card c7 7; echo "card rc=$? passes=$P"'
  local got
  got=$(jq -sc '[.[] | select(.card == "c7" and .step == "start" and .of == "lint") | .before // "none"]' "$ST/cards.jsonl" 2>&1)
  grep -qx 'card rc=0 passes=2' "$T/$CASE/run.out" && [ "$got" = '["review","review"]' ] \
    || fail "lint start lines of two passes with no review between them (want [review,review]): $got (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the snapshot's readers of the card's lines (jq/rows.jq, pylib/rowsview.py) kept a before mark on a
# test's lines alone, so the lint start line lost it and the Board drew Land running, its Review skipped, while the
# review gate's lint ran right after the build. The snapshot is the Board's real reader of the lines lintgate() wrote.
t_lintprereviewboard() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'checkedgate() { return 0; }; lintrun() { LINT_WHY=""; : > "$4"; return 0; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "lint rc=$?"'
  local s
  s=$(loop snapshot --fresh | jq -c '.belt[] | select(.card == "c7") | .track | [.label, .at, ([.steps[].state] | join(","))]')
  grep -qx 'lint rc=0' "$T/$CASE/run.out" && [ "$s" = '["lint",0,"now,todo,todo,todo,todo,todo"]' ] \
    || fail "the Board's track of a card in the lint before its first review: $s (exit $RC): $(cat "$T/$CASE/run.out")"
}
