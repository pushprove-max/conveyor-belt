#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine case of `conveyor.sh push-anyway` and the Foreman: what its reply may say of the check that the push skipped.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushanyway.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"

# A script of the Foreman, as its session runs it, with its state in $T/$CASE/fm.
paforeman() { # <script> [<argument>...]
  local script=$1; shift
  CONVEYOR_MAIN=$R CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/$CASE/fm bash "$SRC/foreman/$script" "$@"
}
# One poll of the Foreman's watcher. Sets wake to the text it wakes the session with, and takes it from pending.
papoll() {
  local out
  out=$(paforeman watch-conveyor.sh --once 2>&1)
  wake=$(cat "$T/$CASE/fm/pending/"*.wake 2>/dev/null) || fail "the watcher gave no wake: $out"
  rm -f "$T/$CASE/fm/pending/"*.wake
  head -n 1 <<<"$wake" > "$T/$CASE/fm/last-wake.txt"
}
# What the Stop hook says to this reply to $wake: its reason, or nothing when the reply passes.
pareply() { # <reply>
  local t=$T/$CASE/transcript.jsonl
  turn=$((${turn:-0} + 1))
  jq -cn --arg u "u$turn" --arg w "$wake" --arg r "$1" '{type: "user", uuid: $u, isMeta: true, message: {content: $w}},
    {type: "assistant", uuid: ("a" + $u), message: {content: [{type: "text", text: $r}]}}' > "$t"
  said=$(jq -cn --arg t "$t" '{session_id: "s1", transcript_path: $t}' | paforeman stop.sh reply) || fail "the Stop hook failed on: $1"
  said=$(jq -r 'select(.decision == "block") | .reason' <<<"$said")
}

# Bug it catches: after the Foreman reported a blocked push, Push anyway sent it with the check still red, and the Stop
# hook told the Foreman to say that the check passes, or took a reply that says so.
t_anywayreply() {
  local base l1 l2 out wake said turn=0 check=lib/cart.test.js cleared
  cleared="Push went through: the push block of $check is cleared."
  pafailed; taalpha
  papoll
  [[ $wake == *"push blocked: $check failed after #2"* ]] || fail "the Foreman was not told of the blocked push: $wake"
  out=$(loop push-anyway 2>&1) || fail "push-anyway failed: $out"
  paended
  [ "$(ftorigin)" = "$l2" ] && [ ! -e "$STUB/ran" ] && [ ! -e "$STUB/hookruns" ] || fail "push-anyway did not push with the check skipped: $out $(paout)"
  papoll
  [[ $wake == *"the push went through: the push block of $check failed after #2"* ]] || fail "the Foreman was not told that the push went through: $wake"
  pareply Idle
  [[ $said == *"\"$cleared\""* && $said != *"$check passes"* ]] || fail "the Foreman is not told to say only that the block is cleared: $said"
  pareply "Push went through: $check passes."
  [[ $said == *"Do not say that the check passes"* ]] || fail "the reply that the skipped check passes was not refused: $said"
  pareply "$cleared"
  [ -z "$said" ] || fail "the true reply was refused: $said"
}
