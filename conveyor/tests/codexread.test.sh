#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

codexreadok() {
  local want=$1 got
  shift
  got=$(printf '%s\n' "$@" | jq -Rn --arg m cx-1 --arg e low --argjson s 1 --argjson run null "$CPDEFS$(<"$SRC/jq/codexusage.jq")$(<"$SRC/jq/codexread.jq") | .ok")
  [ "$got" = "$want" ] || fail "Codex ok was $got, expected $want for $*"
}

# A recovered disconnect blocked a completed build. Only a later completion clears a reconnect.
t_codexreadreconnect() {
  local reconnect='{"type":"error","message":"Reconnecting... 1/5 (stream disconnected before completion)"}'
  local done='{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":1}}'
  local failed='{"type":"turn.failed"}'
  codexreadok true "$reconnect" "$done"
  codexreadok false '{"type":"error","message":"quota exceeded"}' "$done"
  codexreadok false "$done" "$reconnect"
  codexreadok false "$reconnect" "$failed"
  codexreadok false "$done" "$failed"
}

# Writes used to count as fresh input. An overfull turn must not reduce another turn's fresh input.
t_codexreadwrites() {
  setup '[]'
  local d=$T/$CASE
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":6,"output_tokens":1}}' > "$d/absent"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":5,"cached_input_tokens":4,"cache_write_input_tokens":3,"output_tokens":2}}' \
    '{"type":"turn.completed","usage":{"input_tokens":13,"cached_input_tokens":6,"cache_write_input_tokens":2,"output_tokens":3}}' > "$d/writes"
  fx_in 'for reader in "$CODEXREAD" "$REVIEWREAD"; do
    for file in absent writes; do
      jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run null "$reader | [.usage.input,.usage.write,.tokens.codex,.stats.cacheHit]" "$T/$CASE/$file"
    done
  done'
  local want='[4,0,5,0.6]
[5,5,15,0.5]'
  [ "$(cat "$d/run.out")" = "$want"$'\n'"$want" ] || fail "Codex session and review [input,write,tokens,hit] without and with writes: $(cat "$d/run.out")"
}
