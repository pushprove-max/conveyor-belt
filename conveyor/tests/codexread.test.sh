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

# A turn hid the first request's cache miss and both judges lost cacheFirst on the way to the record.
t_reviewcachefirst() {
  setup '[]'
  echo GO > "$STUB/codex-answer"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":7}}' \
    '{"type":"turn.completed","usage":{"input_tokens":20,"cached_input_tokens":10,"output_tokens":2}}' > "$STUB/codex-usage"
  echo '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":120,"cached_input_tokens":70,"output_tokens":9}}}}' > "$STUB/total"
  printf '%s\n' '{"type":"token_usage_record","payload":{"usage":{"input_tokens":30,"cached_input_tokens":0}}}' \
    '{"type":"token_usage_record","payload":{"usage":{"input_tokens":70,"cached_input_tokens":60}}}' > "$STUB/requests"
  printf '%s\n' '{"type":"assistant","message":{"model":"m","usage":{"input_tokens":2,"cache_read_input_tokens":8,"cache_creation_input_tokens":3,"output_tokens":1}}}' \
    '{"type":"result","subtype":"success","usage":{"input_tokens":8,"cache_read_input_tokens":18,"cache_creation_input_tokens":3,"output_tokens":4}}' > "$STUB/claude-usage"
  fx_in 'w=$CARDS/c7
    git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    rollout() {
      [ "$source" != missing ] || return 0
      if [ "$source" = partial ]; then cat "$STUB/requests" > "$w.roll"
      else
        cat "$STUB/total" > "$w.roll"
        if [ "$source" = requests ]; then cat "$STUB/requests" >> "$w.roll"; fi
      fi
      echo "$w.roll"
    }
    judgerun() { cat "$STUB/$agent-usage" > "$1.judge.events"; }
    model=cx-1 effort=low agent=codex s0=$SECONDS REVIEW_TIMEOUT=60
    for source in requests missing total stopped partial claude; do
      if [ "$source" = claude ]; then agent=claude model=m
      else
        if [ "$source" = stopped ]; then : > "$STUB/codex-usage"; fi
        codexreview "$w" brief instructions cx-1 low > "$w.result" || {
          [ ! -s "$STUB/codex-usage" ] || exit 1
          cat "$w.spent" > "$w.result"
        }
        jq -c "if has(\"cacheFirst\") then .cacheFirst else false end" "$w.result" >> "$STUB/first"
      fi
      judgetry "$w" instructions brief || exit 1
      reviewlines c7 7 ok "$(jq -cn --argjson j "$f" "{judge: \$j}")" || exit 1
    done'
  [ "$RC" = 0 ] || fail "review or judge failed: $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "reviewlines with Codex and Claude judges"
  local want='[{"input":30,"cached":0},{"input":100,"cached":60},{"input":100,"cached":60},false,{"input":30,"cached":0}]'
  jq -se --argjson want "$want" '. == $want' "$STUB/first" >/dev/null || fail "Codex review first requests: $(cat "$STUB/first")"
  jq -se --argjson want "$want" '[.[] | select(.step == "judge") | if has("cacheFirst") then .cacheFirst else false end] == $want + [{read:8,write:3}]' "$ST/cards.jsonl" >/dev/null \
    || fail "judge first requests: $(st 'select(.step == "judge")')"
}

# A review lost its sign-in after spending tokens, but the last error never reached the pause or resume record.
t_reviewrefresh() {
  setup '[]'
  : > "$STUB/codex-answer"
  echo 1 > "$STUB/codex-rc"
  printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":7}}' \
    '{"type":"turn.failed","error":{"message":"Your access token could not be refreshed. Please sign in again."}}' > "$STUB/codex-usage"
  fx_in 'w=$CARDS/c7-7
    git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    rc=0
    REVIEW_TIMEOUT=60 codexreview "$w" brief instructions cx-1 low || rc=$?
    [ "$rc" = 2 ]'
  [ "$RC" = 0 ] && grep -q '^the Codex sign-in was refused' "$T/$CASE/run.out" \
    && jq -e '.start.signin and .start.seat == "reviewer"' "$T/$CASE/cards/c7-7.spent" >/dev/null \
    && jq -e '.mode == "pause" and .signin != null' "$ST/control.json" >/dev/null \
    || fail "Codex review did not pause for sign-in: $(cat "$T/$CASE/run.out")"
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

# Self-heals entry hf1f9d740291d. Bug it catches: watch() subtracted only cached_input_tokens and hardcoded write: 0 for
# both Codex turn.completed events and rollout running totals, disagreeing with CODEXREAD when cache_write_input_tokens
# is reported.
t_codexwatchwrites() {
  setup '[]'
  local d=$T/$CASE
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'd="'"$d"'"; LIVE=0.01
    mkfifo "$d/go" || exit 3
    sleep() { if [ -e "$d/stop" ]; then rm -f "$d/stop"; echo ok > "$d/go"; else : > "$d/stop"; fi; }
    cat > "$d/roll.jsonl" <<EOF
{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":13,"cached_input_tokens":6,"cache_write_input_tokens":2,"output_tokens":3}}}}
EOF
    rollout() { echo "$d/roll.jsonl"; }
    : > "$d/out"; rm -f "$d/stop"
    ( read -r _ < "$d/go" ) & p=$!
    watch "$p" "$d/out" "$d/live1" build cx-1 codex low codex
    u1=$(jq -c ".usage" <<<"$WATCHED")
    rollout() { :; }
    printf "%s\n" "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":13,\"cached_input_tokens\":6,\"cache_write_input_tokens\":2,\"output_tokens\":3}}" > "$d/out2"
    rm -f "$d/stop"
    ( read -r _ < "$d/go" ) & p=$!
    watch "$p" "$d/out2" "$d/live2" build cx-1 codex low codex
    u2=$(jq -c ".usage" <<<"$WATCHED")
    u3=$(liveusage | jq -c "$CODEXUSAGE[.] | codexusage | {input, write, write1h: 0, read, output}")
    printf "%s\n%s\n%s\n" "$u1" "$u2" "$u3"'
  local want='{"input":5,"write":2,"write1h":0,"read":6,"output":3}'
  [ "$RC" = 0 ] && [ "$(cat "$d/run.out")" = "$want"$'\n'"$want"$'\n'"$want" ] \
    || fail "watch() or liveusage() for Codex rollout and turn.completed disagreed with codexusage (exit $RC): $(cat "$d/run.out")"
}
