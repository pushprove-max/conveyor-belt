# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# Case helpers of foremanfirst.test.sh and foremanfirstboard.test.sh: a question of the Foreman open in two tabs of the
# Board, asked again after its step failed. Uses ffcard, fftry and ffrow of helpers/foremanfirst.sh.

# ffrowset <card> <jq filter>: the card's rows of the ledger changed, $at being FFAT.
ffrowset() {
  local l=$R/.claude/metrics/decisions.jsonl
  jq -c --arg id "blocked-$1" --arg at "$FFAT" "if .id == \$id then $2 else . end" "$l" > "$l.new" && mv "$l.new" "$l" || fail "the row of $1 could not be changed"
}
# ffold [<question>] [<seconds>]: card 7 in FFC, blocked, with fftry's question of 30 seconds ago (FFAT), so a time of now
# differs from its; with 30, its time is 30 seconds ahead, as when the host clock moved back after it.
ffold() {
  local f
  setup '[]'; issue 7 2026-11-01 P2 > "$STUB/filed"; : > "$STUB/list-filed"
  ffcard 7 60; fftry "$FFC" retry Try "${1:-}"; f=$ST/auto/asked/blocked-$FFC.ask.json
  FFAT=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' $((EPOCHSECONDS + ${2:--30})))
  jq -c --arg at "$FFAT" '.at = $at' "$f" > "$f.new" && mv "$f.new" "$f" || fail "the question could not be made older"
  ffrowset "$FFC" '.askedAt = $at | .source |= sub("steps of [^;]+"; "steps of \($at)")'
}
# ffback: the ledger's time of FFC's question is 2 seconds before FFAT, the time of its steps, which the source still names.
ffback() { ffrowset "$FFC" '.askedAt = ($at | fromdateiso8601 - 2 | todateiso8601)'; }
# ffreopened: the answer Try to FFC's question fails, as its folder is not writable, so the question is asked again.
ffreopened() {
  loop foreman note board "$FFC" --answer Try --asked "$FFAT" > /dev/null || fail "the first tab's answer was refused"
  chmod 555 "$ST/auto/asked"; fx_in needsask; chmod 755 "$ST/auto/asked"
  ffrow "$FFC" | jq -e '.answer == null and (.question | contains("could not be written"))' > /dev/null || fail "the question is not open again with its reason: $(ffrow "$FFC") $(cat "$T/$CASE/run.out")"
}
# ffshown: of a snapshot on stdin, the time of the question the Board shows and the step of its first answer.
ffshown() { jq -c '.needsYou.blocked[0].foreman | [.since, .question.answers[0].step]'; }
# ffstale: a click in a tab from before the failure is refused, and one on the question the Board shows now is taken.
ffstale() {
  local new out
  out=$(loop foreman note board "$FFC" --answer Stop --asked "$FFAT" 2>&1); [ $? = 3 ] && [[ $out == *'changed or ended after you read it'* ]] && [ "$(ffrow "$FFC" | jq .answer)" = null ] \
    || fail "the answer of the tab from before the failure was taken: $out; $(ffrow "$FFC")"
  new=$(loop snapshot --fresh | ffshown | jq -r '.[0]')
  loop foreman note board "$FFC" --answer Try --asked "$new" > /dev/null && [ "$(ffrow "$FFC" | jq -r .answer)" = Try ] \
    || fail "the answer to the question the Board shows now ($new) was refused: $(ffrow "$FFC")"
}
