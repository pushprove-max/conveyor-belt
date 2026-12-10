#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a loop turn's plan (PICKTURN, pick(), lib/pickplan.sh) whose queue is large, as pick() is called by
# turnpick() (lib/run.sh) once `left` is 0: a pick and then `pick retried` on one turn's folder.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: with the lanes on, the retried pick's commit (planupretried()) gave the plan's queue (pick.up) to jq
# as one argument. The queue keeps the issues' bodies, so with three 48 KiB bodies (over Linux's 128 KiB for one
# argument) jq could not start and the retried pick took nothing. Cap 3 and lanes issue, issue, test; #8, the second
# issue, was given back: the pick takes #7, then the retried pick on the same plan takes #8. `enable -n jq` turns off
# the test runs' jq builtin (tools/sh-accel/), which has no argument limit, so the engine runs /usr/bin/jq as in use.
t_pickplanbigretried() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -c 'map(.body += ("x" * 49152))' "$STUB/issues.json" > "$STUB/issues.big" && mv "$STUB/issues.big" "$STUB/issues.json" \
    || fail "the issues' 48 KiB bodies were not written"
  jq -cn '{card: "c20261031T000000-main-8", issue: 8, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#8's retried lines were not written"
  fx_in 'enable -n jq 2> /dev/null; [ "$(type -t jq)" = file ] || echo "jq is no file"
    locked control cap 3 > /dev/null && locked control lanes '"'"'[["issue"],["issue"],["test"]]'"'"' > /dev/null || echo "control refused"
    PICKTURN=$(mktemp -d); i=$(cat "$STUB/issues.json"); export LANESHELD="[]"
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"
    echo "queue bytes: $(wc -c < "$PICKTURN"/plan.*/reads/pick.up)"; rm -rf "$PICKTURN"'
  local out; out=$(cat "$T/$CASE/run.out")
  ! grep -q 'control refused\|jq is no file' <<<"$out" || fail "control cap 3 or control lanes was refused, or jq stayed a builtin: $(head -c 3000 <<<"$out")"
  [ "$(sed -n 's/^queue bytes: //p' <<<"$out")" -gt 131072 ] || fail "the plan's queue was not over 128 KiB, so the case proves nothing: $(head -c 3000 <<<"$out")"
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 8 true' <<<"$out" \
    || fail "with lanes and 48 KiB bodies, the pick did not take #7, then the retried pick #8: $(head -c 3000 <<<"$out")"
}
