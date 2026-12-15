#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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
