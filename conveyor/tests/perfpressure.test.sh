#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A forward grep parsed the entire history and missed the last answer with
# extra JSON whitespace. Neither a later tool child nor a partial event counts.
t_busycontexttail() {
  setup '[]'
  local d=$T/$CASE/cards
  mkdir -p "$d"
  echo '{"card":"c1-7","step":"worktree","pid":42,"started":"then"}' > "$ST/cards.jsonl"
  {
    echo '{"type":"system","subtype":"init"}'
    echo '{"type":"assistant","message":{"usage":{"input_tokens":1,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
    printf '{"type":  "assistant","message":{"text":"%070000d","usage":{"input_tokens":30,"cache_read_input_tokens":60,"cache_creation_input_tokens":10}}}\n' 0
    echo '{"type":"assistant","parent_tool_use_id":"child","message":{"usage":{"input_tokens":9,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
    echo '{"type":"assistant","message":{}}'
    printf '{"type":"assistant","message":{"usage":'
  } > "$d/c1-7.events"
  fx_in '. "$HERE/lib/busy.sh" || exit 9
    p_alive() { return 0; }
    busy_cards "$CARDS" "$STATE" c1-7'
  [ "$RC" = 0 ] && jq -e '."c1-7".context == {tokens:100,cacheHitPct:60}' "$T/$CASE/run.out" >/dev/null ||
    fail "wrong last main-session context: $(head -c 500 "$T/$CASE/run.out")"
}

# Bug it catches (#4588): busy_cards only read .live, so an active card without a .live file showed "unknown step"
# in Top Consumers Now, and a stale .live could override an active start line from the card's record.
t_busycardstep() {
  setup '[]'
  local d=$T/$CASE/cards
  mkdir -p "$d"
  jq -cn '
    {card:"c1-1",step:"picked"},{card:"c1-1",step:"worktree",pid:42,started:"then"},{card:"c1-1",step:"start",of:"build"},
    {card:"c1-2",step:"picked"},{card:"c1-2",step:"worktree",pid:42,started:"then"},{card:"c1-2",step:"start",of:"build"},
    {card:"c1-3",step:"picked"},{card:"c1-3",step:"worktree",pid:42,started:"then"},
    {card:"c1-4",step:"picked"},{card:"c1-4",step:"worktree",pid:42,started:"then"},{card:"c1-4",step:"start",of:"build"},{card:"c1-4",step:"landed"}' > "$ST/cards.jsonl"
  echo '{"step":"fix"}' > "$d/c1-2.live"
  echo '{"step":"test"}' > "$d/c1-3.live"
  fx_in '. "$HERE/lib/busy.sh" || exit 9
    p_alive() { return 0; }
    busy_cards "$CARDS" "$STATE" c1-1 c1-2 c1-3 c1-4'
  [ "$RC" = 0 ] && jq -e '
    ."c1-1".step == "build" and ."c1-1".closed == false
    and ."c1-2".step == "build" and ."c1-2".closed == false
    and ."c1-3".step == "tests" and ."c1-3".closed == false
    and ."c1-4".step == null and ."c1-4".closed == true' "$T/$CASE/run.out" >/dev/null \
    || fail "wrong busy_cards step from record or live file: $(head -c 600 "$T/$CASE/run.out")"
}

# A short trend window or a tuning marker must not cut a ten-minute warning short.
t_perfpressure() {
  setup '[]'
  local start=$((EPOCHSECONDS - 600))
  jq -cn --argjson s "$start" 'range(11) as $i | {t: ($s + 60*$i), ram: 9, ramT: 10, swap: 0.25}
    | (select($i == 5) | {t, tuning: "changed"}), (if $i == 10 then . + {ram: 9.5, swap: 1} else . end)' > "$ST/perf.jsonl"
  fx_in '. "$HERE/lib/busy.sh" && . "$HERE/lib/tuning.sh" && . "$HERE/lib/perf.sh" || exit 9
    perf_json() { echo "{}"; }
    CONVEYOR_HOOK_FIRE_LOG="$CARDS/hooks.jsonl" perf_rangejson 5m "$ST/perf.jsonl"'
  [ "$RC" = 0 ] && jq -e --argjson s "$start" '
    .pressure.memory == {level:"warning", since:$s, durationSec:600, samples:11, ramPct:95, swapGB:1}
    and (.trend.points | length | . > 0 and . <= 6)' "$T/$CASE/run.out" >/dev/null \
    || fail "wrong pressure or trend for 5m: $(head -c 800 "$T/$CASE/run.out")"
}

# Only the fresh, uninterrupted tail can reach critical. Missing readings must break it like recovery.
t_perfpressuretail() {
  (
    . "$SRC/lib/perf.sh" || exit 1
    jq -ne "$PERF_ROUND$PERF_PRESSURE"'
      [range(0; 3601; 60) | {t:., ram:9, ramT:10, swap:0.25}] as $run
      | ($run | perf_pressure(3900).memory) == {level:"critical", since:0, durationSec:3600,
          samples:61, ramPct:90, swapGB:0.25}
        and ($run | perf_pressure(3901) == null)
        and all(([], $run[-1:], $run[-10:], ($run | .[-1].ram = 8.9), ($run | .[-1].swap = 0.24),
                 ($run | del(.[-1].swap)), ($run | del(.[-1].ramT)), ($run | .[-1].ramT = 0),
                 ($run | map(. + {tuning:"changed"})), ($run[:-4] + $run[-1:]));
                [perf_pressure(3600)] == [null])' >/dev/null
  ) || fail "wrong critical threshold or pressure after a spike, recovery, stale sample, marker, gap or missing reading"
}
