#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a decision's answer that starts the build again (askowner(), lib/decision.sh) after Conveyor took a
# commit that changes no engine file (switchcode(), lib/card.sh): the resumed build runs on the new rules. The same
# answer after a commit that changes an engine file: t_decisionswitchsub (decision.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdcard: a card's worktree and its picked line
. "$(dirname "${BASH_SOURCE[0]}")/helpers/decision.sh" # askdirect: askowner() run as cardbuild() runs it

# Bug it catches: a switchcode() that skips a commit which changes no engine file when a decision's answer starts the
# build again in askowner()'s $(...) subshell: the resumed build session ran on the card's old settings, without the
# hook the project's .conveyor/hooks.json gained. The new commit is $R's HEAD and noengine() says it changes no engine
# file (the light path); codeuse() records a call, as a light move loads nothing. The card's settings file holds the
# old settings ({}) before the answer; the stub copies the file that the resumed session's --settings names. The
# card's own shell then takes the commit at its review step, and its rules hold the rule card-rules.md gained.
t_decisionswitchlight() {
  local c=c20260101T000000-belt-7 p
  setup '[]'; usdcard 7 "$c"; p=$(git -C "$R" rev-parse HEAD)
  # shellcheck disable=SC2016 # expanded by the stub, with the claude arguments in $@
  echo 'case " $* " in *" --resume "*) ( while [ $# -gt 1 ]; do [ "$1" != --settings ] || cp "$2" "$STUB/resumed.settings"; shift; done ) ;; esac; echo two >> a.txt' > "$STUB/build"
  printf '\nA rule the project added.\n' >> "$R/.conveyor/card-rules.md" \
    && echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo lighthook"}]}]}}' > "$R/.conveyor/hooks.json" \
    || fail "the project's new rule and hook were not written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  askdirect "$c" 'OWN="" RAN=old1 issue='"'$(issue 7 2026-01-01)'"' vrule="" rules="the old rules" hdr=""
    noengine() { return 0; }; codeuse() { echo codeuse >> "$STUB/calls"; return 1; }
    echo "{}" > "$CARDS/$ASKC.settings" || exit 1
    jq -cn --argjson p "$$" --arg c "$(git -C "$R" rev-parse HEAD)" --arg d "$R" '\''{pid: $p, commit: $c, checkout: $d}'\'' > "$SAYS" || exit 1' \
    'began "$ASKC" 7 review && [[ $rules == *"A rule the project added."* ]] && echo "review rules new"'
  grep -q '^ask: 0$' "$T/$CASE/run.out" || fail "askowner() failed: $(cat "$T/$CASE/run.out")"
  grep -qxF "conveyor: card $c: Conveyor took commit $p, which changes no engine file; the card goes on from its build step with no reload" "$T/$CASE/run.out" \
    || fail "the answer's build in askowner()'s subshell did not take commit $p, which changes no engine file: $(cat "$T/$CASE/run.out")"
  grep -qF lighthook "$STUB/resumed.settings" 2>/dev/null \
    || fail "the resumed build session ran on the card's old settings, not the project's new hook: $(cat "$STUB/resumed.settings" 2>&1) $(cat "$T/$CASE/run.out")"
  grep -qxF 'review rules new' "$T/$CASE/run.out" \
    || fail "the card's own shell kept its old rules at its review step after commit $p: $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/calls" ] || fail "the move to $p, a commit with no engine file, loaded code: $(cat "$STUB/calls")"
}
