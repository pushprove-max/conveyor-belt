#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a Done-when check that could not run says which step failed and what it printed (issue 2110).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# dwchecked() (lib/donewhen.sh), the Done-when part of checked(), called on one worktree of main ($W) with a staged
# change of a.txt and a reply that meets the issue's one item, as checked() calls it after a build. The steps around it
# are stubbed: block() keeps its reason in $STUB/blocked, record() and ownerwait() do nothing. <stubs> (bash code) runs
# after the libs load, to make one step of donewhen() fail. Prints dwchecked's exit code to $STUB/rc.
dwerrcall() { # <stubs>
  setup '[]'
  W=$T/$CASE/w
  git -C "$R" worktree add -q --detach "$W" && echo two >> "$W/a.txt" || fail "the worktree could not be made"
  jq -cn '{type: "result", is_error: false, result: "Done.\n\n## Done when\nD1 met: a.txt:2 holds the line"}' > "$W.out"
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/prompts.sh" && . "$SRC/lib/issues.sh" || exit 1
    STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"
    eval "$(sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh")" # donewhen() reads the reply as the loop loads it
    record() { :; }; ownerwait() { :; }; began() { :; }
    block() { echo "$4" > "$STUB/blocked"; }
    eval "$1"
    dwchecked c1 12 "$W" "$(issue 12 2026-01-06 | jq -c '.body = "## Done when\n- the line"')" prompt build '{"model":"m"}'
    echo $? > "$STUB/rc" )
}

# Bug it catches: a testtracked() that failed blocked the card with the bare "could not run the Done-when check", its
# step and its stderr kept nowhere, so the block could not be told apart from a real failure. The engine is loaded as
# the loop loads it (fx_in), so the real block() writes card c7's blocked line and moves <worktree>.dwerr to its kept folder.
t_dwerrtracked() {
  setup "$(issue 7 2026-01-01 | jq -c '.body = "## Done when\n- the line" | [.]')"
  fx_wt 'echo two >> a.txt' x.txt x
  jq -cn '{type: "result", is_error: false, result: "Done.\n\n## Done when\nD1 met: a.txt:2 holds the line"}' > "$FXWT.out"
  fx_in 'testtracked() { echo boom >&2; return 3; }
    dwchecked c7 7 "$FXWT" "$(issue 7 2026-01-01 | jq -c ".body = \"## Done when\\n- the line\"")" prompt build "{}"; echo "rc $?"'
  local r; r=$(st 'select(.card == "c7" and .step == "blocked") | .reason')
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'rc 1' ] && [[ $r == 'the engine could not run the Done-when check: testtracked (index)'* ]] && [[ $r == *boom* ]] \
    || fail "dwchecked, given a testtracked stub that prints boom and exits 3, did not block c7 with the step and its stderr: $r $(cat "$T/$CASE/run.out")"
  grep -qx boom "$ST/kept/c7/c7.dwerr" && [ ! -e "$FXWT.dwerr" ] \
    || fail "the blocked card's kept work has no c7.dwerr with the step's stderr boom: $(ls "$ST/kept/c7" 2>&1)"
}

# Bug it catches: names() failed with its stderr sent to /dev/null, so the block reason could not say why. And: a
# session that left <worktree>.dwerr as a symlink to a file outside the worktree had that file overwritten by the
# check's stderr; the kept <worktree>.dwerr must be the engine's own file, the link replaced.
t_dwerrnames() {
  mkdir -p "$T/$CASE" && echo pack > "$T/$CASE/outside" || fail "the outside file"
  dwerrcall 'ln -s "$T/$CASE/outside" "$W.dwerr"; names() { echo "the pack is unreadable" >&2; return 4; }'
  local r; r=$(cat "$STUB/blocked" 2>&1)
  [ "$r" = 'the engine could not run the Done-when check: names: exit 4: the pack is unreadable' ] \
    || fail "dwchecked, given a names stub that prints 'the pack is unreadable' and exits 4, did not name the step and its stderr: $r"
  [ "$(cat "$T/$CASE/outside")" = pack ] && [ ! -L "$W.dwerr" ] && [ "$(tail -n 1 "$W.dwerr")" = 'names: exit 4' ] \
    || fail "dwchecked, with $W.dwerr a symlink to $T/$CASE/outside, wrote through it or did not replace it: outside $(cat "$T/$CASE/outside"), $(ls -l "$W.dwerr" 2>&1)"
  [ -z "$(compgen -G "$W.dwerr.*")" ] || fail "dwchecked left its stderr file: $(compgen -G "$W.dwerr.*")"
}

# Bug it catches: a check that passes leaves <worktree>.dwerr behind, or blocks; or, with <worktree>.dwerr a symlink a
# session left to a file outside the worktree, empties that file or leaves the link. The other blocks of dwchecked()
# keep their reasons: t_dwblock (donewhen.test.sh) checks the "failed again" one.
t_dwerrpass() {
  mkdir -p "$T/$CASE" && echo pack > "$T/$CASE/outside" || fail "the outside file"
  dwerrcall 'ln -s "$T/$CASE/outside" "$W.dwerr"'
  [ "$(cat "$STUB/rc")" = 0 ] && [ ! -e "$STUB/blocked" ] && [ ! -e "$W.dwerr" ] && [ ! -L "$W.dwerr" ] \
    && [ -z "$(compgen -G "$W.dwerr.*")" ] \
    || fail "a Done-when check that passes blocked or left $W.dwerr or its stderr file (exit $(cat "$STUB/rc")): $(cat "$STUB/blocked" 2>&1; ls -l "$W".dwerr* 2>&1)"
  [ "$(cat "$T/$CASE/outside")" = pack ] || fail "a Done-when check with $W.dwerr a symlink to $T/$CASE/outside wrote through it: $(cat "$T/$CASE/outside")"
}

# Bug it catches: a check that failed with no step line (a donewhen() that printed nothing, as before the step was
# kept) has a reason other than the fixed text, such as one that ends in ": " with nothing after it.
t_dwerrempty() {
  dwerrcall 'donewhen() { return 1; }'
  [ "$(cat "$STUB/blocked" 2>&1)" = 'the engine could not run the Done-when check' ] \
    || fail "a donewhen that failed and printed nothing did not block with the fixed text alone: $(cat "$STUB/blocked" 2>&1)"
}

# Bug it catches: the reason of a check whose step printed many lines kept a newline (block() keeps a reason's first
# line only), cut the step's line, or kept more than the last 300 characters of what the step printed; a missing
# file gave more than the fixed text. dwwhy() alone, on files in the case's folder.
t_dwerrcut() {
  local w=$T/$CASE/w x r
  mkdir -p "$T/$CASE" || fail "the case folder"
  . "$SRC/lib/dwwhy.sh" || fail "lib/dwwhy.sh could not be loaded"
  [ "$(dwwhy "$w.dwerr")" = 'the engine could not run the Done-when check' ] || fail "dwwhy with no $w.dwerr: $(dwwhy "$w.dwerr")"
  x=$(printf 'y%.0s' {1..400})
  printf 'first\nsecond\n%s\nnames: exit 2\n' "$x" > "$w.dwerr"
  r=$(dwwhy "$w.dwerr")
  [ "$r" = "the engine could not run the Done-when check: names: exit 2: ${x: -300}" ] \
    || fail "dwwhy of first, second, 400 y and 'names: exit 2' did not keep the step line and the last 300 characters: $r"
  printf 'first\nsecond\nnames: exit 2\n' > "$w.dwerr"
  r=$(dwwhy "$w.dwerr")
  [ "$r" = 'the engine could not run the Done-when check: names: exit 2: first; second' ] \
    || fail "dwwhy of first, second and 'names: exit 2' did not join the lines with '; ': $r"
}

# Bug it catches: testtracked() (lib/issues.sh) sent Git's stderr to /dev/null, so a real failed git ls-files (the
# index read) or git ls-tree (the HEAD read) left the Done-when block reason and <worktree>.dwerr with the step and its
# exit code alone, not Git's error. t_dwerrtracked shows dwchecked() keeps what testtracked() prints; this case runs the
# real Git: a folder that is no checkout, and a commit that is not in one.
t_dwerrgit() {
  local d=$T/$CASE r
  mkdir -p "$d/none" && git init -q "$d/repo" || fail "the case's folders"
  # Each call prints its exit code and its stderr; the libs load in a subshell, so the runner's process stays as it was.
  tt() { ( export CONVEYOR_MAIN=$d/repo CONVEYOR_CARDS=$d/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/prompts.sh" \
    && . "$SRC/lib/issues.sh" || { echo 'the libs could not be loaded'; exit 0; }; { testtracked "$@" > /dev/null; } 2>&1; echo "rc $?" ); }
  r=$(tt -z "$d/none")
  [[ $r == *'not a git repository'*'rc 1' ]] || fail "testtracked -z $d/none (no checkout) did not fail with Git's error: '$r'"
  r=$(tt -z "$d/repo" HEAD)
  [[ $r == *'Not a valid object name'*'rc 1' ]] || fail "testtracked -z $d/repo HEAD (no commit) did not fail with Git's error: '$r'"
  unset -f tt
}
