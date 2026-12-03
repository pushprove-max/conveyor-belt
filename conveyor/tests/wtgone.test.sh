#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card step that finds the card's work folder gone (cardfix(), lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# #2713: an engine restart removed the work folder of a card in flight while its record still named it; the card's fix
# step then ran its session in an empty place, made no change and blocked with a reason that said nothing of the
# folder. Here c7's NO-GO goes to a fix round, and its worktree is removed (as git worktree remove does) before the fix
# step starts. Bugs: a fix session starts (the session() stub marks it), or the card blocks with another reason, or
# not at all. It blocks at once, its reason naming the folder.
t_wtgonefix() {
  ckpt after_nogo
  afterrun "$(issue 7 2026-01-01)" '' \
    'c=c7 n=7 rline="" fixed=0 br="" sprompt="Conveyor card c7."
    git -C "$R" worktree remove --force "$FXWT" || exit 4
    session() { : > "$T/$CASE/ran"; echo "{}"; }; cardfix; exit 0' # exit 0: what cardfix did is judged below, not by its exit
  local r; r=$(jq -r 'select(.card == "c7" and .step == "blocked") | .reason' "$ST/cards.jsonl" 2>/dev/null)
  [ ! -e "$T/$CASE/ran" ] || fail "a fix session started in the missing work folder: $(cat "$T/$CASE/run.out")"
  [ "$r" = "fix: the card's work folder $FXWT is gone, so the step did not start" ] \
    || fail "c7 is not blocked with a reason that names its missing work folder: '$r' @@ $(cat "$T/$CASE/run.out")"
}
