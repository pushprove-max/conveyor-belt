#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the stage checkpoints (tests/ckpt.sh), made once a run and copied into a case's folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs each case catches: a checkpoint's copy still points at the folder it was made in (main's origin, the pack's
# stub folder, c7's worktree, which git names by whole path), so a case's push, stub or git call reaches the template
# and not its own copy; a checkpoint whose records the record check refuses (recok), so a case starts from a state the
# engine never writes.
ckptown() { # <name>: the copy of checkpoint <name> is the case's own, and its records pass the check
  [ "$(git -C "$R" remote get-url origin)" = "$T/$CASE/origin" ] || fail "ckpt $1: main's origin is $(git -C "$R" remote get-url origin), not the case's"
  [ "$(jq -r .rulings.log "$R/.conveyor/project.json")" = "$STUB/rulings" ] || fail "ckpt $1: the pack does not name the case's stub folder: $(jq -c .rulings "$R/.conveyor/project.json")"
  recok "$ST/cards.jsonl" "ckpt $1"
  [ "$(jq -r '[.card, .issue] | join(" ")' "$ST/cards.jsonl" | sort -u)" = 'c7 7' ] || fail "ckpt $1: lines of another card: $(cat "$ST/cards.jsonl")"
}
ckptsteps() { jq -r '.step + " " + .result' "$ST/cards.jsonl" | paste -sd, -; }
# The worktree copied is the case's: git finds it from main and main from it, and its change is still staged. Git
# names each path physically (macOS: /tmp is /private/tmp), so the case's paths are compared physically too.
ckptwt() { # <name>
  local r w; r=$(cd "$R" && pwd -P) && w=$(cd "$FXWT" && pwd -P) || fail "ckpt $1: main or c7's worktree is not there"
  [ "$(git -C "$FXWT" rev-parse --path-format=absolute --git-common-dir)" = "$r/.git" ] && git -C "$R" worktree list --porcelain | grep -qx "worktree $w" \
    || fail "ckpt $1: c7's worktree is not the case's: $(git -C "$R" worktree list --porcelain 2>&1)"
  [ "$(git -C "$FXWT" diff --cached --name-only)" = a.txt ] && git -C "$FXWT" diff --cached | grep -qx '+two' || fail "ckpt $1: c7's change is not staged: $(git -C "$FXWT" status --short 2>&1)"
}

# Also the bug: the checkpoints are made by every run, or all four when a case asks for one, though most cases copy
# none. The run's own startup made its fixture before this case began, and another case may copy a checkpoint into it
# at the same time, so this case reads a startup of its own (the shared setup sourced again, in a subshell: its own
# scratch folder and fixture, removed as it ends), then copies one into a fixture of its own.
t_ckptbuild() {
  local s; s=$( (. "$SRC/tests/lib.sh"; [ -d "$FIXTURE/main" ] || echo "no fixture at $FIXTURE"; compgen -G "$FIXTURE.ckpt*") 2>&1)
  [ -z "$s" ] || fail "the shared setup's startup made a checkpoint, or no fixture: $s"
  FIXTURE=$T/$CASE.fixture; ( fixture "$FIXTURE" ) || fail "the case's own fixture could not be made in $FIXTURE"
  ckpt after_build
  [ -e "$FIXTURE.ckpt_after_build" ] && [ "$(compgen -G "$FIXTURE.ckpt_*[!0-9]" | wc -l)" = 1 ] || fail "ckpt after_build made: $(ls -d "$FIXTURE".ckpt* 2>&1)"
  ckptown after_build; ckptwt after_build
  [ "$(ckptsteps)" = 'picked ok,worktree ok,brief ok,build ok' ] || fail "ckpt after_build: the steps are $(ckptsteps)"
  [ "$(git -C "$R" rev-parse main)" = "$(git -C "$T/$CASE/origin" rev-parse main)" ] || fail "ckpt after_build: main is not pushed to origin"
  ! ( ckpt bogus ) 2> "$T/$CASE/bogus.err" && grep -q "ckpt: no checkpoint is named 'bogus'" "$T/$CASE/bogus.err" || fail "ckpt bogus was not refused by name: $(cat "$T/$CASE/bogus.err")"
}
t_ckptnogo() {
  ckpt after_nogo; ckptown after_nogo; ckptwt after_nogo
  [ "$(ckptsteps)" = 'picked ok,worktree ok,brief ok,build ok,review NO-GO' ] || fail "ckpt after_nogo: the steps are $(ckptsteps)"
  [ "$(jq -c 'select(.step == "review") | [.counts.P1, (.tail | startswith("[P1] a.txt:2")), (.excerpts[0].at)]' "$ST/cards.jsonl")" = '[1,true,"a.txt:2"]' ] && [ -s "$FXWT.review" ] \
    || fail "ckpt after_nogo: the review line has no counted, kept or cited finding: $(jq -c 'select(.step == "review")' "$ST/cards.jsonl")"
}
t_ckptready() {
  ckpt ready_to_land; ckptown ready_to_land; ckptwt ready_to_land
  [ "$(ckptsteps)" = 'picked ok,worktree ok,brief ok,build ok,review GO' ] || fail "ckpt ready_to_land: the steps are $(ckptsteps)"
  jq -e '.paths == ["a.txt"]' "$FXWT.claim" > /dev/null && grep -qx '+two' "$FXWT.cpatch" && [ "$(jq -c '[.issue, .extra.waitSec]' "$FXWT.ready")" = '[7,0]' ] \
    || fail "ckpt ready_to_land: claim $(cat "$FXWT.claim"), ready $(cat "$FXWT.ready"), cpatch $(cat "$FXWT.cpatch")"
  # Bugs: the claim's pid was the case's own live shell, so claim() took the copied claim as live; the message was a
  # copy of the card's format with no card line (cardsubject(), lib/card.sh).
  ! kill -0 "$(jq -r .pid "$FXWT.claim")" 2> /dev/null || fail "ckpt ready_to_land: the claim's pid is alive: $(cat "$FXWT.claim")"
  [ "$(jq -r .msg "$FXWT.ready")" = $'feat(product): title 7 (#7)\n\nCloses #7\nConveyor card c7' ] || fail "ckpt ready_to_land: the message is not the card's: $(jq -r .msg "$FXWT.ready")"
}
t_ckptblocked() {
  ckpt blocked_kept; ckptown blocked_kept; local k
  [ "$(ckptsteps)" = 'picked ok,worktree ok,brief ok,build ok,review NO-GO,blocked blocked' ] || fail "ckpt blocked_kept: the steps are $(ckptsteps)"
  k=$ST/$(jq -r 'select(.step == "blocked") | .kept' "$ST/cards.jsonl")
  grep -qx '+two' "$k/c7.patch" && [ -s "$k/c7.review" ] && [ ! -e "$FXWT" ] && [ -z "$(git -C "$R" worktree list --porcelain | grep "^worktree $FXWT$")" ] \
    || fail "ckpt blocked_kept: the kept folder $k holds $(ls "$k" 2>&1), or c7's worktree is left"
}
