#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the run that names the landing that broke main (redfix.sh blamed()): the case runs alone on the
# landing's parent and on the landing, each in a worktree of its own (pushwt(), lib/pushrun.sh) that is gone after.
# The fixtures are mainredproof.test.sh's (redrunner), in helpers/mainredproof.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"

# Pause the first attribution until a second report contends or duplicates it. A repeat must skip discovery too.
t_redblameonce() {
  setup '[]'
  mkfifo "$STUB/ready" "$STUB/resume" || fail "attribution barriers"
  fx_in 'cd "$R" || exit 8
    s=$(git rev-parse HEAD)
    git() { [ "$1" != grep ] || echo grep >> "$STUB/discovery"; command git "$@"; }
    brokeby() { echo "{\"sha\":\"$2\",\"card\":\"c0\",\"issue\":1}"; }
    blamed() {
      echo "$1" >> "$STUB/blame"
      if [ "$1" = c1 ]; then
        echo ready > "$STUB/ready"
        read -r _ < "$STUB/resume"
      else
        echo duplicate > "$STUB/resume"
      fi
    }
    ( mainred c1 "a.test: one" a.test "$s"; rc=$?
      [ -s "$STUB/blame" ] || echo missing > "$STUB/ready"
      exit "$rc" ) &
    first=$!
    read -r event < "$STUB/ready"
    if [ "$event" != ready ]; then wait "$first"; exit 8; fi
    (
      flock() {
        command flock -n "$@" && return 0
        echo blocked > "$STUB/resume"
        command flock "$@"
      }
      mainred c2 "a.test: one" a.test "$s"
    ) && wait "$first" && mainred c3 "a.test: one" a.test "$s" &&
      jq -e "[.reds[].cases[].landing.card] == [\"c0\"]" "$MAINRED"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/blame")" = c1 ] || fail "concurrent reports repeated or lost attribution: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/discovery")" = grep ] || fail "duplicate reports repeated git grep"
}

# Bug it catches: the runs of blamed() lost their worktree (not made at the commit, or made with no dependency links),
# so no landing was named as the cause of a red main, or a worktree was left behind. `a.test: one` passes at the
# landing's parent p, whose ok.txt is a link into deps/, a dependency folder of main's checkout alone (linkFromMain)
# that names it: with no dependency links the link leads nowhere and the parent fails too. It fails at the landing l
# (ok.txt a file that names nothing), and main m is after l: the landing is named, and no worktree of the runs is left.
t_blamednames() {
  local l m wts
  redrunner ''
  tune '.linkFromMain = ["deps"]'; mkdir -p "$R/deps" && echo one > "$R/deps/ok.txt" || fail "main's dependency folder could not be made"
  echo 't_one() { :; }' > "$R/a.test" && ln -s deps/ok.txt "$R/ok.txt" && git -C "$R" add a.test ok.txt && git -C "$R" commit -qm a.test \
    && rm "$R/ok.txt" && : > "$R/ok.txt" && git -C "$R" commit -qam landing && l=$(git -C "$R" rev-parse HEAD) \
    && echo x > "$R/x.txt" && git -C "$R" add x.txt && git -C "$R" commit -qm later && m=$(git -C "$R" rev-parse HEAD) \
    || fail "main's commits could not be made"
  eng "blamed c1 'a.test: one' a.test one $m $l a.test" > "$T/$CASE/out" 2>&1 \
    || fail "blamed did not name landing $l, whose parent passes a.test: one and which fails it: $(cat "$T/$CASE/out")"
  wts=$(git -C "$R" worktree list)
  [ -z "$(compgen -G "$T/$CASE/cards/mainrun/c1.blame*")" ] && [[ $wts != *c1.blame* ]] \
    || fail "blamed left its run's worktree: $(ls -a "$T/$CASE/cards/mainrun" 2>&1) $wts"
}
