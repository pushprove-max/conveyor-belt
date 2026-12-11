#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: which finished cards the archive run (archiverun(), ARCHPICK, lib/archive.sh) moves out of the live
# records, and which it keeps there; and a reader of the moved lines (control depends' cycle check).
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

# Bug it catches (self-heals list): #5's card filed #50, and the archive moved its lines to the ended list once #50
# closed. With #5 and #50 open again and #50 depending on #70, `control depends 70 add 5` read the live records alone,
# saw no cycle and saved it, while the pick, which reads the ended list too, held #70 and #50 for good. It is refused.
t_archdepcycle() {
  setup "[$(issue 5 2026-01-01), $(issue 50 2026-01-02 | jq -c '.body = "Depends on: #70"'), $(issue 70 2026-01-03)]"
  mkdir -p "$ST/archive" && jq -cn '{card: "c5-5", issue: 5, time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: ""} as $b
    | ($b + {step: "picked", result: "ok"}), ($b + {step: "landed", result: "ok", sha: "abc1234", filing: true}),
      ($b + {step: "filed", result: "ok", followups: [50]})' > "$ST/archive/ended.jsonl" || fail "the ended list could not be written"
  fx_in 'depends 70 add 5; echo "rc: $?"'
  grep -qx 'rc: 2' "$T/$CASE/run.out" && grep -q 'would make a dependency cycle' "$T/$CASE/run.out" \
    || fail "control depends 70 add 5, with #5's follow-up #50 named only in the ended list, was not refused as a cycle: $(cat "$T/$CASE/run.out")"
}
