#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#1954): the reproduce-first text of a bug card's build brief (bugproof.sh bugfirst(), BUGFIRST and
# BUGFIRSTSTEP in lib/prompts.sh), and the build reply's `Cause:` lines its reviews are shown (bugproof.sh causekept(),
# card.sh reviewseen()). The build brief through cardbuild() is in bugproof.test.sh (t_bugpasses, t_notbug).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"

# Bug it catches: the bug text given to a card that bugproof() does not check after its build, or kept from one it
# does. bugfirst() on each kind of issue, its exit in order: two labels with bug (0), no labels (1), a Speed up and a
# Make it run alone card of a test file, labelled bug (1: speedproof.sh checks them), an empty issue and one that is
# not JSON (1).
t_bugfirstkinds() {
  setup '[]'
  local b iss=()
  b=$(issue 7 2026-01-01 area:billing bug)
  iss=("$b" "$(issue 8 2026-01-01)" "$(jq -c '.title = "Speed up the test file a.test.sh"' <<<"$b")"
    "$(jq -c '.title = "Make the test file a.test.sh run alone"' <<<"$b")" '' 'not json')
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'for i in "${iss[@]}"; do bugfirst "$i" > /dev/null; echo "$?"; done'
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = '0 1 1 1 1 1 ' ] || fail "bugfirst() on the issues ${iss[*]}: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with the rule Only the Test step runs tests on, the bug text told the session to run the failing
# case, which the brief and the command guard then refuse. The card's control record (CARDCTL) with the rule on gives
# BUGFIRSTSTEP, which asks for no run; with it off, BUGFIRST, which asks for the run.
t_bugfirststep() {
  setup '[]'
  local b
  b=$(issue 7 2026-01-01 bug)
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'for r in true false; do t=$(CARDCTL="{\"rules\": {\"teststeponly\": $r}}" bugfirst "$b") || echo "exit $?"
    case $t in "$BUGFIRSTSTEP") echo step ;; "$BUGFIRST") echo run ;; *) echo "other: $t" ;; esac; done'
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = 'step run ' ] || fail "bugfirst() with teststeponly true, then false: $(cat "$T/$CASE/run.out")"
  [[ $(eng 'printf %s "$BUGFIRSTSTEP"') != *'and run it'* ]] || fail "BUGFIRSTSTEP still asks the session to run the case"
  # Bug (#1954 review): the cases compared with the variable only, so a BUGFIRSTSTEP without its cause instruction passed.
  # shellcheck disable=SC2016 # the backticks are the brief's own text
  [[ $(eng 'printf %s "$BUGFIRSTSTEP"') == *'Name the cause in your reply as `Cause: <file>:<line> <what is wrong>`.'* ]] \
    || fail "BUGFIRSTSTEP does not ask the session to name the cause: $(eng 'printf %s "$BUGFIRSTSTEP"')"
}

# Bug it catches: the review was not shown the `Cause:` line that BUGFIRST asks the build reply for. causekept() on
# each build reply, then reviewseen() as the review reads it. A reply with seven `Cause:` lines (one of 400
# characters, one indented) keeps the first five that start the line, cut to 300 characters; a later reply with none,
# a card that is not a bug and no stream at all each leave no stale line from the earlier reply.
t_causereview() {
  setup '[]'
  local wt=$T/$CASE/wt b long
  b=$(issue 7 2026-01-01 bug); long="Cause: a.sh:9 $(printf 'x%.0s' {1..386})"
  mkdir -p "$wt"
  # A build's stream as session() keeps it in <worktree>.out: an init event, then the result with the reply.
  jq -cn --arg l "$long" '{type: "system", subtype: "init"}, {type: "result", is_error: false,
    result: ("Fixed.\nCause: a.sh:1 one\n  Cause: a.sh:2 indented\n" + $l + "\nCause: a.sh:3 three\nCause: a.sh:4 four\nCause: a.sh:5 five\nCause: a.sh:6 six\nCause: a.sh:7 seven")}' > "$wt.out"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'causekept "$wt" "$b"; reviewseen "$wt" "# Proof"; echo; echo "---"
    jq -cn "{type: \"result\", result: \"Fixed, no cause line.\"}" > "$wt.out"; causekept "$wt" "$b"; [ -e "$wt.briefs/cause" ] && [ -s "$wt.briefs/cause" ] && echo "kept after a reply with none"
    printf "%s\n" "{\"type\": \"result\", \"result\": \"Cause: a.sh:1 one\"}" > "$wt.out"; causekept "$wt" "$(issue 8 2026-01-01)"; [ ! -s "$wt.briefs/cause" ] || echo "kept for a card that is not a bug"
    printf "%s\n" "{\"type\": \"result\", \"result\": \"Cause: a.sh:1 one\"}" > "$wt.out"; causekept "$wt" "$b"; rm -f "$wt.out"; causekept "$wt" "$b"; [ ! -s "$wt.briefs/cause" ] || echo "kept with no stream"
    reviewseen "$wt" "# Proof" | grep -q "cause the build named" && echo "shown with none kept"; :'
  local out want
  out=$(sed -n '/^# The cause the build named$/,/^---$/p' "$T/$CASE/run.out" | sed '1,/fixes it:$/d' | sed '$d')
  want=$(printf '%s\n' 'Cause: a.sh:1 one' "${long:0:300}" 'Cause: a.sh:3 three' 'Cause: a.sh:4 four' 'Cause: a.sh:5 five')
  grep -qx '# The cause the build named' "$T/$CASE/run.out" && [ "$out" = "$want" ] \
    || fail "reviewseen() after a reply with seven Cause: lines did not show the first five that start a line, cut to 300 characters: $(cat "$T/$CASE/run.out")"
  [ "$(sed -n '/^---$/,$p' "$T/$CASE/run.out")" = '---' ] || fail "a stale or wrong Cause: line was kept: $(sed -n '/^---$/,$p' "$T/$CASE/run.out")"
}
