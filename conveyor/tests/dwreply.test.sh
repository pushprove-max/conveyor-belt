#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the Done-when check and the kept `Cause:` lines read the build's reply as the fix session is given it
# (lastreply(), lib/followups.sh), in each CLI's stream form.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: donewhen() (lib/donewhen.sh) read only `result` events, so a Codex build (an `item.completed`
# agent_message) or an OpenCode build (`text` parts) that changed a file and met every Done-when item was read as an
# empty reply and failed, while the fix session was given the real reply. The engine's own donewhen(), called on one
# worktree with a staged change, as checked() calls it after each build, once for each stream.
t_dwclireply() {
  setup '[]'
  local i
  fx_wt 'echo one > n.txt' base.txt base
  # shellcheck disable=SC2034 # read by fx_in's eval
  i=$(issue 9 2026-01-01 | jq -c '.body = "## Done when\n- the thing"')
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'said() { donewhen "$FXWT" "$i" | jq -c "{items, met, failed}"; }
    jq -cn "{type: \"thread.started\"}, {type: \"item.completed\", item: {type: \"reasoning\", text: \"thinking\"}},
      {type: \"item.completed\", item: {type: \"agent_message\", text: \"Done.\n\n## Done when\nD1 met: n.txt:1 holds the line\"}},
      {type: \"turn.completed\"}" > "$FXWT.out"; echo "codex $(said)"
    jq -cn "{type: \"item.completed\", item: {type: \"agent_message\", text: \"Done.\n\n## Done when\nD1 met: n.txt:1\"}},
      {type: \"item.completed\", item: {type: \"agent_message\", text: \"Done.\n\n## Done when\nD1 not met: no time\"}}" > "$FXWT.out"; echo "codex two $(said)"
    jq -cn "{type: \"step_start\"}, {type: \"text\", part: {text: \"Done.\n\n## Done when\"}},
      {type: \"text\", part: {text: \"D1 met: n.txt:1 holds the line\"}}, {type: \"step_finish\"}" > "$FXWT.out"; echo "opencode $(said)"
    jq -cn "{type: \"thread.started\"}, {type: \"turn.completed\"}" > "$FXWT.out"; echo "codex none $(said)"'
  local out; out=$(grep -E '^(codex|opencode)' "$T/$CASE/run.out")
  grep -qx 'codex {"items":1,"met":1,"failed":\[\]}' <<<"$out" \
    || fail "a Codex stream whose agent_message holds 'D1 met: n.txt:1 holds the line' was not met: $(cat "$T/$CASE/run.out")"
  # An explicit `D1 not met` leaves failed empty; a reply read as none (both messages dropped) fails D1 for want of a line.
  grep -qx 'codex two {"items":1,"met":0,"failed":\[\]}' <<<"$out" \
    || fail "a Codex stream whose last agent_message holds 'D1 not met: no time' was read from the earlier message, or as no reply: $(cat "$T/$CASE/run.out")"
  grep -qx 'opencode {"items":1,"met":1,"failed":\[\]}' <<<"$out" \
    || fail "an OpenCode step whose text parts end with 'D1 met: n.txt:1 holds the line' was not met: $(cat "$T/$CASE/run.out")"
  grep -q '^codex none {"items":1,"met":0,' <<<"$out" \
    || fail "a Codex stream with no agent_message was met: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: causekept() (lib/bugproof.sh) read the build's reply as donewhen() did, from `result` events alone,
# so the review of a Codex or OpenCode bug build was shown no `Cause:` line the reply holds.
t_causeclireply() {
  setup '[]'
  local wt=$T/$CASE/wt b
  # shellcheck disable=SC2034 # read by fx_in's eval
  b=$(issue 7 2026-01-01 bug); mkdir -p "$wt"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'jq -cn "{type: \"item.completed\", item: {type: \"agent_message\", text: \"Fixed.\nCause: a.sh:1 codex\"}}" > "$wt.out"
    causekept "$wt" "$b"; echo "codex $(cat "$wt.briefs/cause" 2>/dev/null)"
    jq -cn "{type: \"step_start\"}, {type: \"text\", part: {text: \"Fixed.\"}}, {type: \"text\", part: {text: \"Cause: a.sh:2 opencode\"}}" > "$wt.out"
    causekept "$wt" "$b"; echo "opencode $(cat "$wt.briefs/cause" 2>/dev/null)"'
  grep -qx 'codex Cause: a.sh:1 codex' "$T/$CASE/run.out" \
    || fail "causekept() on a Codex agent_message 'Fixed.\nCause: a.sh:1 codex' kept no Cause: line: $(cat "$T/$CASE/run.out")"
  grep -qx 'opencode Cause: a.sh:2 opencode' "$T/$CASE/run.out" \
    || fail "causekept() on OpenCode text parts 'Fixed.' and 'Cause: a.sh:2 opencode' kept no Cause: line: $(cat "$T/$CASE/run.out")"
}
