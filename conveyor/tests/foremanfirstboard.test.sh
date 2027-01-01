# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The Board answers the Foreman's question that it shows, and no other one (lib/foremanfirst.sh).
. "$(dirname "${BASH_SOURCE[0]}")/helpers/evhold.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/foremanfirst.sh"

# ffrowset <card> <jq filter>: the card's rows of the ledger changed, $at being FFAT.
ffrowset() {
  local l=$R/.claude/metrics/decisions.jsonl
  jq -c --arg id "blocked-$1" --arg at "$FFAT" "if .id == \$id then $2 else . end" "$l" > "$l.new" && mv "$l.new" "$l" || fail "the row of $1 could not be changed"
}
# ffold [<question>]: card 7 in FFC, blocked, with fftry's question of 30 seconds ago (FFAT), so a time of now differs from its.
ffold() {
  local f
  setup '[]'; issue 7 2026-11-01 P2 > "$STUB/filed"; : > "$STUB/list-filed"
  ffcard 7 60; fftry "$FFC" retry Try "${1:-}"; f=$ST/auto/asked/blocked-$FFC.ask.json
  FFAT=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' $((EPOCHSECONDS - 30)))
  jq -c --arg at "$FFAT" '.at = $at' "$f" > "$f.new" && mv "$f.new" "$f" || fail "the question could not be made older"
  ffrowset "$FFC" '.askedAt = $at | .source |= sub("steps of [^;]+"; "steps of \($at)")'
}
FFSTOP='[{"label": "Try", "does": "Stops.", "step": "stop", "recommended": true}, {"label": "Land", "does": "Lands.", "step": "land", "recommended": false}]'
# ffreopened: the answer Try to FFC's question fails, as its folder is not writable, so the question is asked again.
ffreopened() {
  loop foreman note board "$FFC" --answer Try --asked "$FFAT" > /dev/null || fail "the first tab's answer was refused"
  chmod 555 "$ST/auto/asked"; fx_in needsask; chmod 755 "$ST/auto/asked"
  ffrow "$FFC" | jq -e '.answer == null and (.question | contains("could not be written"))' > /dev/null || fail "the question is not open again with its reason: $(ffrow "$FFC") $(cat "$T/$CASE/run.out")"
}
# ffshown: of a snapshot on stdin, the time of the question the Board shows and the step of its first answer.
ffshown() { jq -c '.needsYou.blocked[0].foreman | [.since, .question.answers[0].step]'; }

# Bug: a snapshot between the ledger's write of a new question and the rename of its steps gave the old steps the new time,
# when the new question began with the old one: a click on the old Try then ran the new Try, a stop. The new question here
# has even the words of a failure. The real `foreman note` is held at that rename.
t_foremanboardgap() {
  local pid shown out
  ffold
  # shellcheck disable=SC2016 # read by the program ev_hold() writes
  ev_hold mv '[ "$1" = -f ] && [[ $2 == *.ask.new ]]'
  ZYG_LOOP='' PATH=$T/$CASE/bin:$PATH ffask "$FFC" "$FFSTOP" "What now for $FFC? (The answer \"Try\" failed: no)" > "$T/$CASE/note.out" 2>&1 & pid=$!
  ev_wait held 60 || fail "the new question did not reach the rename: $(cat "$T/$CASE/note.out")"
  out=$(ffrow "$FFC" | jq -r .question); shown=$(loop snapshot --fresh | ffshown)
  ev_signal go; wait "$pid" || fail "the new question was refused: $(cat "$T/$CASE/note.out")"
  [[ $out == *'failed: no)' ]] || fail "the snapshot was not read after the ledger's write: $out"
  [ "$shown" = "[\"$FFAT\",\"retry\"]" ] || fail "the old steps are not shown with their own time $FFAT: $shown"
  out=$(loop foreman note board "$FFC" --answer Try --asked "$FFAT" 2>&1); [ $? = 3 ] && [ "$(ffrow "$FFC" | jq .answer)" = null ] \
    || fail "a click on the old option answered the new question: $out; $(ffrow "$FFC")"
}

# Bug: a snapshot that read the ledger before a new question and the steps after it gave the new steps the time of the old
# question's failure, so a click on them was refused. The real snapshot is held between its two reads.
t_foremanboardswap() {
  local pid shown out
  ffold 'What now for c20261101T000000-main-7? (close this card)'; ffreopened; ffrowset "$FFC" '.askedAt = $at'
  # shellcheck disable=SC2016 # read by the program ev_hold() writes
  ev_hold cat '[ "$1" = -- ] && [[ "$*" == *.ask.json* ]]'
  ZYG_LOOP='' PATH=$T/$CASE/bin:$PATH loop snapshot --fresh > "$T/$CASE/snap" 2> "$T/$CASE/snap.err" & pid=$!
  ev_wait held 60 || fail "the snapshot did not reach the steps: $(cat "$T/$CASE/snap.err")"
  out=$(ffask "$FFC" "$FFSTOP" 2>&1) || fail "the new question was refused: $out"
  ev_signal go; wait "$pid" || fail "the snapshot failed: $(cat "$T/$CASE/snap.err")"
  shown=$(ffshown < "$T/$CASE/snap"); [[ $shown == *'"stop"]' ]] || fail "the snapshot does not have the new steps: $shown"
  out=$(loop foreman note board "$FFC" --answer Try --asked "$(jq -r '.[0]' <<<"$shown")" 2>&1) && [ "$(ffrow "$FFC" | jq -r .answer)" = Try ] \
    || fail "a click on the new option shown was refused: $shown; $out"
}

# ffstale: a click in a tab from before the failure is refused, and one on the question the Board shows now is taken.
ffstale() {
  local new out
  out=$(loop foreman note board "$FFC" --answer Stop --asked "$FFAT" 2>&1); [ $? = 3 ] && [[ $out == *'changed or ended after you read it'* ]] && [ "$(ffrow "$FFC" | jq .answer)" = null ] \
    || fail "the answer of the tab from before the failure was taken: $out; $(ffrow "$FFC")"
  new=$(loop snapshot --fresh | ffshown | jq -r '.[0]')
  loop foreman note board "$FFC" --answer Try --asked "$new" > /dev/null && [ "$(ffrow "$FFC" | jq -r .answer)" = Try ] \
    || fail "the answer to the question the Board shows now ($new) was refused: $(ffrow "$FFC")"
}
# Bug: with the folder of the question not writable, the question asked again kept its old time, so a tab of the Board that
# showed it before the failure could still answer it.
t_foremanboardstale() { ffold; ffreopened; ffstale; }
# Bug: the same, for a question that an engine from before the fix asked again: its row names no steps.
t_foremanboardold() { ffold; ffreopened; ffrowset "$FFC" '.source |= sub(", steps of [^;]+"; "")'; ffstale; }
