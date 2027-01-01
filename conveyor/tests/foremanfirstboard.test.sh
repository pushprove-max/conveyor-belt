# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The Board answers the Foreman's question that it shows, and no other one (lib/foremanfirst.sh).
. "$(dirname "${BASH_SOURCE[0]}")/helpers/evhold.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/foremanfirst.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fftabs.sh"

FFSTOP='[{"label": "Try", "does": "Stops.", "step": "stop", "recommended": true}, {"label": "Land", "does": "Lands.", "step": "land", "recommended": false}]'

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

# Bug: with the folder of the question not writable, the question asked again kept its old time, so a tab of the Board that
# showed it before the failure could still answer it.
t_foremanboardstale() { ffold; ffreopened; ffstale; }
# Bug: the same, for a question that an engine from before the fix asked again: its row names no steps.
t_foremanboardold() { ffold; ffreopened; ffrowset "$FFC" '.source |= sub(", steps of [^;]+"; "")'; ffstale; }
# Bug: a question asked in the second of the card's block, and asked again by that engine at an earlier time as the clock
# moved back, counted as older than the block, so the Board showed it with no answers.
t_foremanboardblock() {
  ffold; ffreopened; ffback
  jq -c --arg at "$FFAT" '.time = $at' "$ST/cards.jsonl" > "$ST/cards.new" && mv "$ST/cards.new" "$ST/cards.jsonl" || fail "the time of the block could not be changed"
  ffstale
}
# Bug: a question asked again after a failed step got the time of a question that it had replaced, so a tab that still
# showed the replaced one could answer it. In the second case only the steps of the replaced one have that time: the clock
# moved back before its row was written.
t_foremanboardpast() { ffold; ffreplaced; ffstale; }
t_foremanboardpaststep() { ffold; ffback; ffreplaced; ffstale; }
# Bug: the same, for an engine whose rows name no steps: both rows have the time of the new question, so the ledger no
# longer has the one the tab holds. And the fix for it changed the time the Board shows: that is the time of the step's
# failure, 1 second after the new question's, which is FFAT.
t_foremanboardpastold() {
  local shown
  ffold; ffreplaced '.askedAt = $at | .source |= sub(", steps of [^;]+"; "")'
  shown=$(loop snapshot --fresh | jq -r '.needsYou.blocked[0].foreman.askedAt')
  [ "$shown" = "$FFAT" ] || fail "the question asked again at $FFAT shows the time $shown"
  ffstale
}
