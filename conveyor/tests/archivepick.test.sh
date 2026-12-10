#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: which finished cards the archive run (archiverun(), ARCHPICK, lib/archive.sh) moves out of the live
# records, and which it keeps there.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h94146350fe71. Bug it catches: a card that landed, then blocked as its filing of follow-ups failed
# (filing: true on the blocked line), then was pushed and its issue checked, read as finished: the archive run moved it
# out once old, and the Foreman's blocked list lost the failure nobody had resolved. Card c1-1 is so; card c2-2, landed,
# pushed and checked with no failed filing, is moved, so the run did run.
t_archfilingfail() {
  setup '[]'
  local t c
  t=$(jq -rn 'now - 100 * 86400 | todate')
  for c in c1-1:1 c2-2:2; do
    jq -cn --arg c "${c%:*}" --argjson n "${c#*:}" --arg t "$t" '{card: $c, issue: $n, time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: ""} as $b
      | ($b + {step: "picked", result: "ok"}), ($b + {step: "landed", result: "ok", sha: "abc1234"}),
        (if $n == 1 then $b + {step: "blocked", result: "blocked", filing: true, reason: "the card landed, but the engine could not file its follow-ups. The findings are in the kept review: x"} else empty end),
        ($b + {step: "pushed", result: "ok"}), ($b + {step: "issue", result: "ok"})' >> "$ST/cards.jsonl"
  done
  fx_in 'rm -f "$ARCHLAST"; archiverun'
  [ "$RC" = 0 ] && ! grep -qF '"card":"c2-2"' "$ST/cards.jsonl" || fail "the archive run did not move the finished card c2-2 (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -sr 'map(select(.card == "c1-1")) | length' "$ST/cards.jsonl")" = 5 ] \
    || fail "the archive run moved card c1-1, whose failed filing nobody resolved, out of the live records: $(cat "$ST/cards.jsonl" "$T/$CASE/run.out")"
}

# Bug it catches: one old card waiting on a follow-up made the archive run ask GitHub about every open follow-up, also
# those only recent cards wait on, which cannot free a card this run. Old c5-5 waits on #50, recent c8-8 on #80, both
# open: the run asks about #50 alone.
t_archaskold() {
  setup '[]'
  local c t
  for c in 5:100 8:1; do
    t=$(jq -rn --argjson d "${c#*:}" 'now - $d * 86400 | todate')
    jq -cn --arg c "c${c%:*}-${c%:*}" --argjson n "${c%:*}" --arg t "$t" '{card: $c, issue: $n, time: $t, tokens: {claude: 0, codex: 0}, sha: "", reason: ""} as $b
      | ($b + {step: "picked", result: "ok"}), ($b + {step: "landed", result: "ok", sha: "abc1234"}), ($b + {step: "filed", result: "ok", followups: [$n * 10]}),
        ($b + {step: "pushed", result: "ok"}), ($b + {step: "issue", result: "ok"})' >> "$ST/cards.jsonl"
  done
  fx_in 'rm -f "$ARCHLAST"; archiverun'
  [ "$RC" = 0 ] && grep -qw 50 "$STUB/closed-batch" && ! grep -qw 80 "$STUB/closed-batch" \
    || fail "the archive run did not ask GitHub about #50 alone, the follow-up the old card c5-5 waits on (exit $RC): $(cat "$STUB/closed-batch" "$T/$CASE/run.out" 2>&1)"
}
