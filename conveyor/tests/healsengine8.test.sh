#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, one a fault, each by a direct call of the function that had it:
# the heals sort's last read of an issue (healsnow(), lib/heals.sh), the pack check of review.screenshots (pack.sh),
# the Stop hook's lint line (lintbrief(), lib/lint.sh; lintstop.sh), a finding only about a commit's trailers
# (commitonly(), lib/followups.sh), the test-speed survey's file list (surveytimes(), lib/survey.sh) and a main-red fix
# card's closed line after its keep-warm pings (greenclose(), lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: healsnow() read an issue without stateReason, so adopted() did not see an issue closed and opened
# again (REOPENED, not in startSeen) as held, and the sort moved its finding and closed it. #7 reopened is refused;
# #8, open and never closed, is printed.
t_h8reopened() {
  setup "[$(issue 7 2026-01-01 | jq -c '.state = "OPEN" | .stateReason = "REOPENED"'),$(issue 8 2026-01-01 | jq -c '.state = "OPEN" | .stateReason = null')]"
  local g
  mkdir -p "$T/$CASE/bin" || fail "the bin folder could not be made"
  g=$(printf '%s\n' '#!/usr/bin/env bash' 'j=; for a; do [ "$j" != 1 ] || { j=$a; break; }; [ "$a" != --json ] || j=1; done' \
    "\"$STUB/gh\" \"\$@\" | jq -c --arg f \"\$j\" 'if \$f == \"\" then . else (\$f | split(\",\")) as \$k | with_entries(select(.key | IN(\$k[]))) end'")
  # stub: the shared gh stub gives an issue view whole; gh gives only the --json fields asked for, which this case reads.
  printf '%s\n' "$g" > "$T/$CASE/bin/gh" && chmod +x "$T/$CASE/bin/gh" || fail "the gh field filter could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'PATH=$T/$CASE/bin:$PATH; healsnow 7 && echo "now 7"; healsnow 8 | jq -r "\"now \(.number)\""'
  [ "$(grep '^now' "$T/$CASE/run.out")" = 'now 8' ] \
    || fail "healsnow() took the reopened #7 as not held, or refused the open #8: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the pack check passed review.screenshots {dir, before: true} with no command, and the Before capture
# then ran nothing and said nothing. With a command it passes.
t_h8shotsbefore() {
  setup '[]'
  jq '.review.screenshots = {dir: "shots", before: true}' "$R/.conveyor/project.json" > "$T/$CASE/pack.json" \
    && jq '.review.screenshots = {dir: "shots", before: true, command: "true"}' "$R/.conveyor/project.json" > "$T/$CASE/packcmd.json" || fail "the packs could not be made"
  out=$(bash "$SRC/lib/pack.sh" check "$T/$CASE/pack.json" 2>&1) && fail "pack.sh check passed review.screenshots before true with no command"
  grep -qF 'review.screenshots: before is true but no command is set' <<<"$out" || fail "pack.sh check did not name review.screenshots: $out"
  out=$(bash "$SRC/lib/pack.sh" check "$T/$CASE/packcmd.json" 2>&1) || fail "pack.sh check refused review.screenshots before true with a command: $out"
}

# Bug it catches: lintbrief() wrote `bash <HERE>/conveyor.sh lint` to lint.cmd while the card's hooks run from its copy
# of the engine (CODE), so the Stop hook refused the line and let a session with findings end. A copy's hook keeps it
# going (exit 2). The copy: lintstop.sh, and a conveyor.sh whose lint finds one finding (exit 1).
# Bug it catches too: a hook that kept the session going after a lint that passed (exit 0), which no case reached. The
# copy's lint then passes (exit 0, in the worktree, where it leaves lint.ran): the hook lets the session end (exit 0).
t_h8lintstopcode() {
  setup '[]'
  tune '.lint = {commands: [{files: ["*.txt"], run: "true"}]}'
  mkdir -p "$T/$CASE/code/conveyor" "$T/$CASE/wt" && cp "$SRC/lintstop.sh" "$T/$CASE/code/conveyor/" \
    && printf '%s\n' 'echo "a.txt:1: a finding"; exit 1' > "$T/$CASE/code/conveyor/conveyor.sh" || fail "the engine copy could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CODE=$T/$CASE/code/conveyor; lintbrief "$T/$CASE/wt" > /dev/null || exit 3
    (cd "$T/$CASE/wt" && CLAUDE_PROJECT_DIR=$T/$CASE/wt bash "$CODE/lintstop.sh" <<<"{\"stop_hook_active\":false}" 2> "$T/$CASE/hook"); echo "hook=$?"
    printf "%s\n" ": > lint.ran; echo clean; exit 0" > "$CODE/conveyor.sh" || exit 4
    (cd "$T/$CASE/wt" && CLAUDE_PROJECT_DIR=$T/$CASE/wt bash "$CODE/lintstop.sh" <<<"{\"stop_hook_active\":false}" 2> "$T/$CASE/hookpass"); echo "pass=$?"'
  grep -qx 'hook=2' "$T/$CASE/run.out" && grep -qF 'a.txt:1: a finding' "$T/$CASE/hook" \
    || fail "the Stop hook of the card's engine copy ran no lint on the lint.cmd lintbrief() wrote: $(cat "$T/$CASE/run.out" "$T/$CASE/hook" 2>&1)"
  grep -qx 'pass=0' "$T/$CASE/run.out" && [ -e "$T/$CASE/wt/lint.ran" ] && [ ! -s "$T/$CASE/hookpass" ] \
    || fail "the Stop hook on {stop_hook_active: false}, with a lint that ran and passed (exit 0), did not let the session end at once (exit 0, nothing on stderr): $(cat "$T/$CASE/run.out" "$T/$CASE/hookpass" 2>&1)"
}

# Bug it catches: commitonly() read the location every finding starts with (`<file>:<line>`) as a file the claim
# names, so a finding only about a landed commit's trailer, in the review's form, was filed as a card. One about the
# trailer code (no commit named) is still no commitonly finding.
t_h8commitonly() {
  setup '[]'
  fx_in 'commitonly "[P1] [E1] conveyor/lib/followups.sh:768 Commit 49bcb6e20 still lacks the Rollout trailer. Proof: followups.sh:768 reads it." && echo "only 1"
    commitonly "[P1] conveyor/lib/cardtrail.sh:12 The trailer reader drops the Rollout line. Proof: cardtrail.sh:12." && echo "only 2"; :'
  [ "$(grep '^only' "$T/$CASE/run.out")" = 'only 1' ] \
    || fail "commitonly() did not take the trailer-only finding with its file:line, or took the one about trailer code: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the survey listed the test files by the schema's default patterns, which take in a helper such as
# tests/lib.sh, and timed it as a test file. It lists the project's one list (testtracked()): tests/a.test.sh alone.
t_h8surveyfiles() {
  setup '[]'
  mkdir -p "$R/tests" && echo : > "$R/tests/lib.sh" && echo : > "$R/tests/a.test.sh" \
    && git -C "$R" add tests && git -C "$R" commit -qm 'tests' || fail "main's test files"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'tests() { cut -f2 "$1.rerun" > "$T/$CASE/listed"; }
    surveytimes "$(jq -cn --arg t "$SURVEYTITLE" "{title: \$t}")" "$R" > /dev/null; :'
  grep -qx 'tests/a.test.sh' "$T/$CASE/listed" && ! grep -qx 'tests/lib.sh' "$T/$CASE/listed" \
    || fail "the survey did not list tests/a.test.sh alone of tests/: $(cat "$T/$CASE/listed" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: greenclose() wrote a main-red fix card's closed line through append, not record(), so its pending
# keep-warm ping was recorded later (clean()) and the card's last step read warm. The warm line comes first. The ping:
# a background `tail -f /dev/null` as kwp's process, with its line in <worktree>.warm; warmstop() ends it. redclosed() (the main-red
# lock's checks) appends the line; clean() is a no-op, so only greenclose() can write the warm line.
t_h8greenwarm() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$T/$CASE/wt; tail -f /dev/null & kwp="$! $BASHPID c9 0 $w"
    printf "%s\n" "{\"ok\":true,\"pingedAt\":\"2026-11-01T00:00:01Z\"}" > "$w.warm"
    echo "Main is no longer red for t_x, so the card closes as already done." > "$w.unfixed"
    redclosed() { append "$2"; }; clean() { :; }; greenclose c9 0 "$w"'
  [ "$(st 'select(.card == "c9") | .step' | tr '\n' ' ')" = 'warm closed ' ] \
    || fail "greenclose() with a pending keep-warm ping did not write its warm line before its closed line: $(st 'select(.card == "c9") | .step' | tr '\n' ,) $(cat "$T/$CASE/run.out")"
}
