# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The Foreman gets each blocked card first, and its question's answer does the whole job (lib/foremanfirst.sh).
. "$(dirname "${BASH_SOURCE[0]}")/helpers/evhold.sh"

ffdec() { CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@"; }
ffrow() { ffdec list | jq -c --arg id "blocked-$1" '.[] | select(.id == $id)'; }
# ffcard <issue> <seconds since its block> [<verdict of its kept review>]: a blocked card with its work kept; its id in FFC.
ffcard() {
  local t k; printf -v t '%(%s)T' -1; t=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' $((t - $2)))
  FFC=c20261101T000000-main-$1 k=$ST/kept/c20261101T000000-main-$1
  jq -cn --arg c "$FFC" --argjson n "$1" --arg t "$t" '{card: $c, issue: $n, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}
    | ., (. + {step: "blocked", result: "blocked", reason: "build: it changed nothing", kept: "kept/\($c)"})' >> "$ST/cards.jsonl" \
    && mkdir -p "$k" && printf '%s\n' 'diff --git a/a.txt b/a.txt' '--- a/a.txt' '+++ b/a.txt' '@@ -1 +1,2 @@' ' one' '+two' > "$k/$FFC.patch" || fail "card $FFC could not be written"
  [ -z "${3:-}" ] || printf '%s\n' '[P1] a.txt:2 a finding' 'USER-VISIBLE: no' "VERDICT: $3" > "$k/$FFC.review"
}
# ffask <card> <answers, a JSON array> [<question>]: the Foreman's question, as foreman.sh note sends it (pylib/foreman/note.py).
ffask() { jq -cn --argjson a "$2" '{does: "Adds a line.", wrong: "The build changed nothing.", answers: $a}' | loop foreman note s1 "$1" --ask "${3:-What now for $1?}" --options -; }
ffpass() { fx_in needsask; [ "$RC" = 0 ] || fail "needsask failed: $(cat "$T/$CASE/run.out")"; }
# ffstatus: what `foreman status` prints of the snapshot in $T/$CASE/read.
ffstatus() {
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "no host"
  XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $T/$CASE/read" loop foreman status 2>&1
}

# Bugs: a card that blocked while a Foreman ran counted as the owner's at once, in the snapshot or as an open decision; a
# card the Foreman never looked at waited for ever; and one with no Foreman gave no reason.
t_foremanhasfirst() {
  local new old s
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2))"
  ffcard 7 5; new=$FFC; ffcard 8 700; old=$FFC
  loop foreman note s1 renew || fail "the Foreman's renewal failed"
  s=$(loop snapshot --fresh) || fail "the snapshot failed: $s"
  jq -e --arg c "$new" '.needsYou.blocked[] | select(.card == $c) | .foreman.ask == false and .foreman.waits == true and .foremanWhy == null' <<<"$s" >/dev/null \
    || fail "a card blocked 5 s ago is not the Foreman's: $(jq -c '[.needsYou.blocked[] | {card, foreman, foremanWhy}]' <<<"$s")"
  jq -e --arg c "$old" '.needsYou.blocked[] | select(.card == $c) | .foreman == null and .foremanWhy == "the Foreman did not respond"' <<<"$s" >/dev/null \
    || fail "a card blocked 700 s ago with no response is not the owner's: $(jq -c '[.needsYou.blocked[] | {card, foreman, foremanWhy}]' <<<"$s")"
  ffpass
  [ -z "$(ffrow "$new")" ] && [ "$(ffrow "$old" | jq .answer)" = null ] || fail "the open decisions are not that of $old alone: $(ffdec list)"
  # A note is a response, also a late one: the open question of the engine goes.
  loop foreman note s1 "$old" --does "Reading its log" || fail "the note failed"
  ffpass
  [ "$(ffrow "$old" | jq -r .answer)" = 'Closed: the Foreman has the card' ] || fail "the engine's question stayed open beside the Foreman's note: $(ffrow "$old")"
  # The session is gone: nothing renewed its lease.
  echo "s1 $(($(date +%s) - 301))" > "$ST/foreman-live"; sed -i "1s/.*/$(cat "$ST/foreman-live")/" "$ST/foreman-notes"
  s=$(loop snapshot --fresh) && jq -e '[.needsYou.blocked[] | .foreman == null and .foremanWhy == "no Foreman runs"] == [true, true]' <<<"$s" >/dev/null \
    || fail "with no Foreman, the cards do not say so: $(jq -c '[.needsYou.blocked[] | {card, foreman, foremanWhy}]' <<<"$s")"
  ffpass
  [ "$(ffrow "$new" | jq .answer),$(ffrow "$old" | jq .answer)" = null,null ] || fail "with no Foreman, a card is not put to the owner: $(ffdec list)"
}

# Bug: `foreman status`, which a note --ask past its time limit names, showed only why the card blocked, not whether the
# host stored the question.
t_foremanstatusask() {
  local c=c20261101T000000-main out n
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  for n in 7 8 9; do ffcard "$n" 5; done
  loop foreman note s1 renew && loop snapshot --fresh > /dev/null || fail "the snapshot before the questions failed"
  ffask "$c-7" '[{"label":"Land it","does":"Lands.","step":"land","recommended":true},{"label":"Stop","does":"Closes the card.","step":"stop"}]' \
    && loop foreman note s1 "$c-8" --ask "Which table?" && loop foreman note s1 "$c-9" --does "Reading its log" || fail "a note failed"
  loop snapshot > "$T/$CASE/read" || fail "the kept snapshot failed"
  out=$(ffstatus)
  [ "$(grep '^asked the owner' <<<"$out" | sed -E 's/ at 20[0-9TZ:-]+:/:/' | sort)" = "asked the owner on $c-7: What now for $c-7?
asked the owner on $c-8: Which table?" ] || fail "foreman status does not show the two stored questions alone: $out"
}

# Bug: `foreman status` left out a stored question once the owner's answer on the Board had given the card back, so a
# Foreman whose note --ask passed its time limit read that the host had not stored it.
t_foremanstatusanswered() {
  local c=c20261101T000000-main-7 at out
  setup "$(jq -cs . <(issue 7 2026-11-01 P2))"
  ffcard 7 5
  ffask "$c" '[{"label":"Retry","does":"Builds again.","step":"retry","instruction":"Add a limit","recommended":true},{"label":"Stop","does":"Closes the card.","step":"stop"}]' || fail "the question was refused"
  at=$(loop snapshot --fresh | jq -r '.needsYou.blocked[0].foreman.since') && loop foreman note board "$c" --answer Retry --asked "$at" > /dev/null || fail "the answer was refused"
  ffpass
  loop snapshot --fresh > "$T/$CASE/read" || fail "the snapshot after the answer failed"
  jq -e '.needsYou.blocked == []' "$T/$CASE/read" > /dev/null || fail "the answer did not give the card back: $(jq -c .needsYou "$T/$CASE/read")"
  out=$(ffstatus)
  [ "$(grep 'the owner' <<<"$out" | sed -E 's/ at 20[0-9TZ:-]+:/:/')" = "the owner answered \"Retry\" on $c: What now for $c?" ] || fail "foreman status does not show the answered question once: $out"
}

# Bugs: an answer's instruction read by a shell, cut at a line break or run twice; a step run for the wrong card; two
# answers at one time both taken, or the second refused with no word of the first.
t_foremansteps() {
  local n c evil said body answers out ok=0 i
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2) <(issue 9 2026-11-01 P2) <(issue 10 2026-11-01 P2) <(issue 11 2026-11-01 P2))"
  { issue 7 2026-11-01 P2; issue 8 2026-11-01 P2; } > "$STUB/filed" # the stub writes the body of an issue edit here
  evil=$'Say "it\'s" done;\n$(touch '"$T/$CASE"$'/evil) `id` \\ $HOME'; said="> ${evil/$'\n'/$'\n'> }"
  answers=$(jq -cn --arg i "$evil" '[{label: "Do it", does: "Does it.", step: "stop", recommended: true}, {label: "Other", does: "Other.", step: "foreman", recommended: false}] | .[0].i = $i')
  for n in 7:retry 8:fresh 9:land 10:stop 11:foreman; do
    ffcard "${n%:*}" 5 NO-GO
    out=$(ffask "$FFC" "$(jq -c --arg s "${n#*:}" '.[0] |= (.step = $s | (if $s | IN("retry", "fresh") then .instruction = .i else . end) | del(.i))' <<<"$answers")" 2>&1) \
      || fail "the question on $FFC (${n#*:}) was refused: $out"
  done
  c=c20261101T000000-main
  out=$(loop snapshot --fresh) && jq -e --arg c "$c-7" --arg i "$evil" '.needsYou.blocked[] | select(.card == $c) | .foreman | .ask == true and .question.does == "Adds a line."
    and .question.wrong == "The build changed nothing." and .question.question == "What now for \($c)?" and [.question.answers[].label] == ["Do it", "Other"] and .question.answers[0].instruction == $i' <<<"$out" >/dev/null \
    || fail "the snapshot does not give the question with its answers: $(jq -c '[.needsYou.blocked[] | {card, foreman}]' <<<"$out")"
  for n in 8 9 10 11; do ffdec answer "blocked-$c-$n" 'Do it' --by owner >/dev/null || fail "the answer on $n was refused"; done
  # Two answers at one time, held at a barrier until both run.
  mkfifo "$T/$CASE/go"
  for i in 1 2; do ( read -r _ < "$T/$CASE/go"; ffdec answer "blocked-$c-7" 'Do it' --by owner > /dev/null 2> "$T/$CASE/answer$i"; echo $? > "$T/$CASE/rc$i" ) & done
  exec {i}<>"$T/$CASE/go"; printf 'go\ngo\n' >&"$i"; wait; exec {i}>&-
  for i in 1 2; do [ "$(cat "$T/$CASE/rc$i")" != 0 ] || ok=$((ok + 1)); done
  [ "$ok" = 1 ] && grep -Eq 'already answered: "Do it", by the owner on the Board at 20[0-9TZ:-]+' "$T/$CASE/answer1" "$T/$CASE/answer2" \
    || fail "of two answers at one time, $ok were taken, or the other was not told who answered and when: $(cat "$T/$CASE/answer1" "$T/$CASE/answer2")"
  ffpass; ffpass
  [ ! -e "$T/$CASE/evil" ] || fail "a shell ran the instruction"
  for n in 7 8; do
    # The issue's body has it, each line quoted, and the build's note names that decision by its time.
    body=$(jq -r --argjson n "$n" 'select(.number == $n).body' "$STUB/filed")
    [[ $body =~ "### The owner's decision of "([0-9TZ:-]+)$'\n\n'(.*)$ ]] && [ "${BASH_REMATCH[2]}" = "$said" ] \
      && [[ $(jq -r '.notes[0].text' "$ST/kept/$c-$n/feedback/$c-$n.notes.json") == *"their decision of ${BASH_REMATCH[1]}, under"* ]] || fail "the next card of #$n does not get the exact instruction: $body $(cat "$T/$CASE/run.out")"
    [ "$(jq -s --arg c "$c-$n" 'map(select(.card == $c and .step == "blocked" and .retriedBy == "owner")) | length' "$ST/retried.jsonl")" = 1 ] || fail "#$n was not given back once: $(cat "$ST/retried.jsonl")"
  done
  [ -s "$ST/kept/$c-7/$c-7.patch" ] && [ ! -e "$ST/kept/$c-8/$c-8.patch" ] || fail "retry dropped the kept work, or start over kept it"
  jq -se --arg c "$c-9" 'map(select(.card == $c and .retriedBy == "owner-land")) | length == 1' "$ST/retried.jsonl" >/dev/null || fail "the kept work of $c-9 was not given back to land: $(cat "$T/$CASE/run.out")"
  jq -se --arg c "$c-10" 'map(select(.card == $c and .step == "closed")) | length == 1' "$ST/cards.jsonl" >/dev/null || fail "$c-10 was not shut once"
  out=$(loop foreman note s1 renew) && [ "$(jq -c '[.card, .answer]' <<<"$out")" = "[\"$c-11\",\"Do it\"]" ] || fail "the answer for the Foreman does not reach it alone: $out"
}

FFSAID=$'Set the rule.\n\nNo fix round and no block for it.'
# fftry <card> <step> [<label> [<question>]]: the Foreman's question, whose answer Try, or <label>, takes <step> with the instruction FFSAID.
fftry() {
  ffask "$1" "$(jq -cn --arg s "$2" --arg i "$FFSAID" --arg l "${3:-Try}" '[{label: $l, does: "Builds.", step: $s, instruction: $i, recommended: true}, {label: "Stop", does: "Stops.", step: "stop", recommended: false}]')" "${4:-}" > /dev/null \
    || fail "the question on $1 was refused"
}
# ffnext <card>: it was given back with its notes, its next card is built and reviewed, and the prompts of the build and
# the review ($STUB/brief and $STUB/review-prompt) each have FFSAID once, as the owner's decision.
ffnext() {
  local f n
  ! grep -qF "\"$1\"" "$ST/cards.jsonl" && [ -s "$ST/kept/$1/feedback/$1.notes.json" ] || fail "$1 was not given back with its notes: $(cat "$T/$CASE/run.out")"
  # stub: the shared codex stub, but it keeps the review's prompt.
  sed 's|^cat > /dev/null; echo x|cat > "$STUB/review-prompt"; echo x|' "$STUB/codex" > "$STUB/codex.new" && chmod +x "$STUB/codex.new" && mv "$STUB/codex.new" "$STUB/codex"
  echo 'echo three >> a.txt' > "$STUB/build"; echo "$GO" > "$STUB/review.1"
  # The real pick, build and review of the card, which ends before its tests and its landing.
  G=$STUB sandboxstubs
  fx_in 'cardready() { go=end; }
    locked pick "" "" "$(asked)" >"$T/$CASE/picked" && read -r c n _ < "$T/$CASE/picked" && card "$c" "$n"'
  for f in brief review-prompt; do
    n=$(grep -c 'No fix round and no block for it' "$STUB/$f") || fail "the $f of the next card does not have the instruction: $(cat "$T/$CASE/run.out" "$ST/cards.jsonl")"
    [ "$n" = 1 ] && [[ $(tr -d '\r' < "$STUB/$f") == *$'\n## Owner decisions\n'*"### The owner's decision of 20"*$'\n\n> Set the rule.\n>\n> No fix round and no block for it.\n'* ]] \
      || fail "the $f of the next card has the instruction $n times, or not as the owner's decision: $(grep -n -B6 'No fix round' "$STUB/$f")"
  done
}

# Bug (#4835): the instruction of the owner's answer went to the next build alone, so its review blocked the card again for
# what the owner had accepted. Here a card with no GitHub issue, given back with its work.
t_foremandecided() {
  local c k
  setup '[]'
  fx_in 'tcadd "" "Add a line" "Add a line to a.txt." "" "Suite plan"'; fx_in 'locked pick "" "" "[]"'; c=$(cut -d' ' -f1 "$T/$CASE/run.out"); k=$ST/kept/$c
  [[ $c =~ -0$ ]] || fail "the pick took no card: $(cat "$T/$CASE/run.out")"
  ffcard 7 5 NO-GO # its kept work and its blocked line, moved to the card with no issue
  mv "$ST/kept/$FFC" "$k" && mv "$k/$FFC.patch" "$k/$c.patch" && mv "$k/$FFC.review" "$k/$c.review" || fail "the kept work could not be moved"
  jq -c --arg o "$FFC" --arg c "$c" 'if .card != $o then . elif .step == "blocked" then .card = $c | .issue = 0 | .kept = "kept/\($c)" else empty end' "$ST/cards.jsonl" > "$T/$CASE/lines" && cp "$T/$CASE/lines" "$ST/cards.jsonl"
  fftry "$c" retry; ffdec answer "blocked-$c" Try --by owner > /dev/null || fail "the answer was refused"
  ffpass; ffnext "$c"
}

# Bug (#4835): as above, for a card of a GitHub issue that starts over: the instruction is in the issue's body. It has CRLF
# line ends, and the body shows a later decision in a fenced example: for each, the brief had it a second time, as a note.
t_foremandecidedissue() {
  local FFSAID=${FFSAID//$'\n'/$'\r\n'}
  setup '[]'; : > "$STUB/list-filed"
  issue 7 2026-11-01 P2 | jq -c --arg b $'Add a line.\n\n```\n### The owner\'s decision of 2099-01-01T00:00:00Z\n\n> An example.\n```' '.body = $b' > "$STUB/filed"
  ffcard 7 5; fftry "$FFC" fresh; ffdec answer "blocked-$FFC" Try --by owner > /dev/null || fail "the answer was refused"
  ffpass; ffnext "$FFC"
}

# ffagain <card> <text>: the pass took the owner's answer, and its step failed: the card is still blocked, with its
# question open and a reason with <text>, in the snapshot that the Board shows too. The owner then gives the answer again.
ffagain() {
  local s
  s=$(loop snapshot --fresh) || fail "the snapshot failed: $s"
  grep -qF "\"$1\"" "$ST/cards.jsonl" && ffrow "$1" | jq -e --arg t "$2" '.answer == null and (.question | contains($t))' > /dev/null \
    && jq -e --arg c "$1" --arg t "$2" '.needsYou.blocked[] | select(.card == $c) | .foreman.question.failed | contains($t)' <<<"$s" > /dev/null \
    || fail "$1 is not blocked with its question open and the reason \"$2\": $(ffrow "$1") $(jq -c .needsYou.blocked <<<"$s") $(cat "$T/$CASE/run.out")"
  ffdec answer "blocked-$1" Try --by owner > /dev/null || fail "the answer was refused the second time"
}

# Bugs (#4835): with the folder of the question not writable, the question stayed answered, and the Board gave no reason;
# and a write that GitHub saved, whose end came after the time limit, was added a second time by the same answer.
t_foremandecideonce() {
  setup '[]'; issue 7 2026-11-01 P2 > "$STUB/filed"; : > "$STUB/list-filed"
  ffcard 7 5; fftry "$FFC" retry; ffdec answer "blocked-$FFC" Try --by owner > /dev/null || fail "the answer was refused"
  chmod 555 "$ST/auto/asked"; fx_in needsask
  [ "$(jq -r .body "$STUB/filed")" = 'body of 7' ] || fail "the decision was written with its time not kept: $(jq -r .body "$STUB/filed")"
  ffagain "$FFC" 'could not be written, so the instruction is not kept'; chmod 755 "$ST/auto/asked"
  echo "trap 'echo timed out >&2; exit 124' EXIT" > "$STUB/edit-cmd" # stub: GitHub saves the edit, and its client fails
  ffpass; ffagain "$FFC" 'its write was not confirmed'
  rm "$STUB/edit-cmd"; ffpass; ffnext "$FFC"
}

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

# Bug (#4835): the issue got the decision, but the released text that the next card reads did not, and the same answer
# given again gave the card back with no decision in its review.
t_foremandecidereleased() {
  local b
  setup '[]'; : > "$STUB/list-filed"; issue 7 2026-11-01 P2 > "$STUB/filed"; b=$ST/released-bodies
  ffcard 7 5; fftry "$FFC" retry
  mkdir -p "$b" && printf 'body of 7' > "$b/7.md" && jq -j .title "$STUB/filed" > "$b/7.title" \
    && jq -n --arg s "$(printf 'body of 7' | p_sha256)" '{released: {"7": {at: "2026-11-01T00:00:00Z", sum: $s}}}' > "$ST/control.json" || fail "the release could not be written"
  ffdec answer "blocked-$FFC" Try --by owner > /dev/null || fail "the answer was refused"
  chmod 555 "$b"; ffpass; chmod 755 "$b"
  ffagain "$FFC" 'its released text could not be kept with it'
  ffpass; ffnext "$FFC"
}

# Bugs (#4835): the question asked again was cut before the reason when the answer's label was long; and a reason over the
# length Linux takes in one argument left the question answered, with no reason. Here the privacy check of a public
# repository refuses the decision, with a hit for each line of the issue's body: 60,000 bytes, which GitHub takes.
t_foremandecidedlong() {
  local H=/home l # the home path is put together here, so this file holds none itself
  l=$(printf 'x%.0s' {1..300})
  setup '[]'; issue 7 2026-11-01 P2 | jq -c --arg p "$H/u" '.body = ([range(7500) | $p] | join("\n"))' > "$STUB/filed"
  : > "$STUB/list-filed"; echo PUBLIC > "$STUB/visibility"
  ffcard 7 5; fftry "$FFC" retry "$l"; ffdec answer "blocked-$FFC" "$l" --by owner > /dev/null && ffpass || fail "the answer was refused"
  [ "$(wc -c < "$T/$CASE/run.out")" -gt 131072 ] || fail "the reason is not over 128 KiB: $(wc -c < "$T/$CASE/run.out")"
  ffrow "$FFC" | jq -e '.answer == null and (.question | test("privacy: nothing posted.*home path.*\\[cut here: .*home path.*the body of issue #7 could not be written"))' > /dev/null \
    || fail "the question is not open with the privacy check's reason: $(ffrow "$FFC") $(tail -c 1500 "$T/$CASE/run.out")"
}

# Bug (#4835): a blank instruction, sent with no foreman.sh, gave the card back with a blank decision of the owner.
t_foremanblank() {
  local out i
  setup "$(issue 7 2026-11-01 P2 | jq -s .)"; ffcard 7 5
  for i in '" "' null; do
    out=$(ffask "$FFC" "[{\"label\": \"Try\", \"does\": \"Builds.\", \"step\": \"retry\", \"instruction\": $i, \"recommended\": true}, {\"label\": \"Stop\", \"does\": \"Stops.\", \"step\": \"stop\"}]" 2>&1) \
      && fail "a retry with the instruction $i was put to the owner"
    [[ $out == *"answer 1 has the step retry and no instruction"* ]] && [ -z "$(ffrow "$FFC")" ] || fail "the instruction $i is not refused with its reason: $out $(ffrow "$FFC")"
  done
}

# Bugs (#4835): a card given back with no decision kept, when GitHub did not take it; a question asked again that did not say
# what refused the write; a second copy of the decision when the retry failed after it, the Foreman asked again and the
# owner gave the same answer; and an answer of auto mode kept as the owner's decision.
t_foremandecidefails() {
  local c q=$T/$CASE/q
  setup '[]'; issue 7 2026-11-01 P2 > "$STUB/filed"; issue 8 2026-11-01 P2 >> "$STUB/filed"; : > "$STUB/list-filed"
  ffcard 7 5; c=$FFC; fftry "$c" retry
  echo 'echo "HTTP 502: Bad Gateway" >&2; exit 1' > "$STUB/edit-cmd"
  ffdec answer "blocked-$c" Try --by owner > /dev/null && ffpass || fail "the answer was refused"
  jq -se --arg c "$c" 'last(.[] | select(.card == $c)).step == "blocked"' "$ST/cards.jsonl" > /dev/null || fail "the card was given back with no decision kept: $(cat "$T/$CASE/run.out")"
  ffrow "$c" > "$q"; jq -e '.answer == null and (.question | contains("The answer \"Try\" failed: HTTP 502: Bad Gateway; the body of issue #7 could not be written"))' "$q" > /dev/null \
    || fail "the question is not open with the reason: $(cat "$q")"
  # The decision is kept now, and then the retry fails: the kept work is not one it can store notes in.
  rm "$STUB/edit-cmd"; mv "$ST/kept/$c" "$ST/kept/was" && : > "$ST/kept/$c"
  ffdec answer "blocked-$c" Try --by owner > /dev/null && ffpass || fail "the second answer was refused"
  ffrow "$c" | jq -e '.answer == null and (.question | contains("failed"))' > /dev/null || fail "the retry did not fail: $(cat "$T/$CASE/run.out")"
  rm "$ST/kept/$c" && mv "$ST/kept/was" "$ST/kept/$c"; fftry "$c" retry
  ffdec answer "blocked-$c" Try --by owner > /dev/null && ffpass || fail "the third answer was refused"
  ! grep -qF "\"$c\"" "$ST/cards.jsonl" || fail "the third answer did not give the card back: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.number == 7).body' "$STUB/filed" | grep -c "^### The owner's decision of ")" = 1 ] || fail "the decision is not kept once: $(jq -r .body "$STUB/filed")"
  ffcard 8 5; fftry "$FFC" retry; ffdec answer "blocked-$FFC" Try > /dev/null && ffpass || fail "auto mode's answer was refused"
  [ -s "$ST/kept/$FFC/feedback/$FFC.notes.json" ] && [ "$(jq -r 'select(.number == 8).body' "$STUB/filed")" = 'body of 8' ] \
    || fail "auto mode's answer is not for the build alone: $(jq -r 'select(.number == 8).body' "$STUB/filed") $(cat "$T/$CASE/run.out")"
}

# ffhook <hook> <event> <question> [<answer> [typed]]: a hook of a Claude Foreman's picker, in main's session s1.
ffhook() {
  jq -cn --arg e "$2" --arg q "$3" --arg a "${4:-}" --arg t "${5:-}" '{hook_event_name: $e, tool_name: "AskUserQuestion", session_id: "s1", tool_input: {questions: [{header: "Card", question: $q,
      options: [{label: "Try the old table"}, {label: "Stop (Recommended)"}]}]}} + (if $a == "" then {} else {tool_response: ({answers: {($q): $a}} + if $t == "" then {} else {response: $a} end)} end)' \
    | CLAUDE_PROJECT_DIR=$R CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CLAUDE_CONFIG_DIR=$T/$CASE/cc XDG_CONFIG_HOME=$T/$CASE/xdg bash "$SRC/../.claude/hooks/$1"
}

# Bugs: the picker of a Claude Foreman made its recommended answer the ledger's default, so auto mode could stop a card;
# it opened a second decision when the card is another project's; and its answer waited for the Foreman's next step, so a
# later one on the Board could win.
t_foremanpicker() {
  local two q out fd=$T/$CASE/foreman
  setup "[$(issue 7 2026-11-01 P2)]"
  two='[{"label": "Try the old table", "does": "Builds.", "step": "retry", "instruction": "Use the old table", "recommended": false}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": true}]'
  ffcard 7 5; ffask "$FFC" "$two" > /dev/null || fail "the question was refused"
  # Asked in other words, the picker asks the card's decision, and never widens what auto mode may take.
  ffhook ask-records-decision.sh PreToolUse "Now what for the card $FFC?" || fail "the picker's question was refused"
  [ "$(ffrow "$FFC" | jq -c '[.source[:15], .proposedDefault]')" = '["AskUserQuestion","none"]' ] || fail "the picker made an answer to stop the card auto mode's: $(ffdec list)"
  # The card of another project, as note.py keeps its question: no row here, and the answer goes to its record at once.
  q='Which table does the export of the shop read?'
  mkdir -p "$fd" "$T/$CASE/cc/sessions" "$T/$CASE/xdg/conveyor" && echo s1 > "$fd/session" && echo '{"sessionId": "s1"}' > "$T/$CASE/cc/sessions/$BASHPID.json"
  jq -n --arg m "$R" '{records: [{repo: "main", main: $m}, {repo: "other", main: "/nowhere/other"}], foreman: {groups: [["main", "other"]]}}' > "$T/$CASE/xdg/conveyor/host.json"
  jq -n --arg q "$q" '{"c20261101T000000-other-9": {question: $q, at: "2026-11-01T00:00:00Z", after: ""}}' > "$fd/cards-asked.json"
  ffhook ask-records-decision.sh PreToolUse "$q" && [ "$(ffdec list | jq length)" = 1 ] || fail "the picker opened a second decision for another project's card: $(ffdec list)"
  # shellcheck disable=SC2016 # expanded by the ask
  out=$(export CONVEYOR_FOREMAN_ASK='printf "%s %s\n" "$CONVEYOR_REPO" "$CONVEYOR_CMD" >> "'"$T/$CASE/asks"'"; echo "conveyor: the question is answered already: \"Stop\", by the owner on the Board at 2026-11-01"; exit 3'
    ffhook ruling-log.sh PostToolUse "$q" 'Try the old table') || fail "the hook failed: $out"
  [[ $(cat "$T/$CASE/asks") =~ ^'other foreman note s1 c20261101T000000-other-9 --answer Try the old table (may be typed, r-'[0-9a-f-]+') --question '"$q"$ ]] \
    || fail "the picker's answer did not go to the card's own record once: $(cat "$T/$CASE/asks"); $out"
  [[ $(jq -r .hookSpecificOutput.additionalContext <<<"$out") == *'"Stop", by the owner on the Board at 2026-11-01'* ]] || fail "the Foreman is not told who answered first and when: $out"
  # Bug: of two questions with one text, both open since an older version, the picker of either answered the later one.
  jq --arg q "What now for $FFC?" --arg c "$FFC" '.[$c] = .["c20261101T000000-other-9"] | map_values(.question = $q)' "$fd/cards-asked.json" > "$fd/both" && mv "$fd/both" "$fd/cards-asked.json"
  ffask "$FFC" "$two" > /dev/null; : > "$T/$CASE/asks"
  # shellcheck disable=SC2016 # expanded by the ask
  out=$(export CONVEYOR_FOREMAN_ASK='echo "$CONVEYOR_CMD" >> "'"$T/$CASE/asks"'"'; ffhook ruling-log.sh PostToolUse "What now for $FFC?" 'Stop (Recommended)') || fail "the hook failed: $out"
  [ ! -s "$T/$CASE/asks" ] && [ "$(ffrow "$FFC" | jq -c '[.question, .answer]')" = "[\"What now for $FFC?\",null]" ] || fail "an answer to a text of two cards went to one of them: $(ffrow "$FFC"); $(cat "$T/$CASE/asks")"
  [[ $out == *'went to none of them'* ]] || fail "the Foreman is not told that the answer went to no card: $out"
  # Bug: once another session took the role and posted one of the two again in other words, the old picker's answer went to the other card.
  jq '.["c20261101T000000-other-9"].question = "Which table for the other card?"' "$fd/cards-asked.json" > "$fd/one" && mv "$fd/one" "$fd/cards-asked.json" && echo s2 > "$fd/session"
  # shellcheck disable=SC2016 # expanded by the ask
  out=$(export CONVEYOR_FOREMAN_ASK='echo "$CONVEYOR_CMD" >> "'"$T/$CASE/asks"'"'; ffhook ruling-log.sh PostToolUse "What now for $FFC?" 'Stop (Recommended)') || fail "the hook failed: $out"
  [ ! -s "$T/$CASE/asks" ] && [ "$(ffrow "$FFC" | jq .answer)" = null ] || fail "the old picker's answer went to the other card: $(ffrow "$FFC"); $(cat "$T/$CASE/asks")"
  [[ $out == *'only that session writes a note'* ]] || fail "the old session is not told that its answer is not taken: $out"
  # Kept true: the answer in the picker of the session that holds the role goes to that card.
  echo s1 > "$fd/session"
  # shellcheck disable=SC2016 # expanded by the ask
  out=$(export CONVEYOR_FOREMAN_ASK='echo "$CONVEYOR_CMD" >> "'"$T/$CASE/asks"'"'; ffhook ruling-log.sh PostToolUse "What now for $FFC?" 'Stop (Recommended)') || fail "the hook failed: $out"
  [[ $(cat "$T/$CASE/asks") == "foreman note s1 $FFC --answer Stop (may be typed, r-"*") --question What now for $FFC?" ]] || fail "the holder's answer did not go to its card: $(cat "$T/$CASE/asks"); $out"
}

# Bugs: words the owner typed in a picker ran the step of the label they hold, with the picker's mark at the end or as they
# are; typed as the picker shows it, "Stop (Recommended)" stopped the card, as Claude's event did not say that it was typed;
# and an answer on the Board that ends in a ruling id was dropped, as one the Foreman's session had seen.
t_foremantyped() {
  local n c=c20261101T000000-main two out words='Do as in (r-20261101-000000-1-abcdef)'
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2) <(issue 9 2026-11-01 P2) <(issue 10 2026-11-01 P2) <(issue 11 2026-11-01 P2) <(issue 12 2026-11-01 P2))"
  two='[{"label": "Try the old table", "does": "Builds.", "step": "stop", "recommended": false}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": true}]'
  for n in 7 8 9 10; do ffcard "$n" 5; ffask "$FFC" "$two" > /dev/null || fail "the question on $FFC was refused"; done
  for n in 11:retry 12:land; do
    ffcard "${n%:*}" 5 NO-GO
    ffask "$FFC" "$(jq -c --arg s "${n#*:}" '.[0].step = $s | if $s == "retry" then .[0].instruction = "Use it" else . end' <<<"$two")" > /dev/null || fail "the question on $FFC was refused"
    ffhook ruling-log.sh PostToolUse "What now for $FFC?" 'Try the old table' > /dev/null || fail "the picker's hook failed"
  done
  : > "$T/$CASE/foreman/rulings.jsonl"
  # The picker of ffhook() shows "Try the old table" with no mark, and "Stop (Recommended)".
  ffhook ruling-log.sh PostToolUse "What now for $c-7?" 'Try the old table (Recommended)' > /dev/null \
    && ffhook ruling-log.sh PostToolUse "What now for $c-8?" 'Stop (Recommended)' > /dev/null \
    && ffhook ruling-log.sh PostToolUse "What now for $c-10?" 'Try the old table' typed > /dev/null || fail "the picker's hook failed"
  [ "$(jq -r .pick "$T/$CASE/foreman/rulings.jsonl" | paste -sd,)" = typed,recommended,typed ] || fail "the ruling log does not tell typed words from a label: $(cat "$T/$CASE/foreman/rulings.jsonl")"
  ffdec answer "blocked-$c-9" "$words" --by owner > /dev/null || fail "the Board's answer was refused"
  ffpass
  out=$(jq -r --arg c "$c" 'select(.step == "closed") | .card' "$ST/cards.jsonl")
  [ -z "$out" ] || fail "words that may be typed stopped a card: \"$out\"; $(cat "$T/$CASE/run.out")"
  # Kept true: the same kind of answer runs a retry, which auto mode may take too. It never lands a card.
  out=$(jq -r 'select(.retriedBy != null) | .card + " " + .retriedBy' "$ST/retried.jsonl" | sort -u)
  [ "$out" = "$c-11 owner" ] || fail "not the card to retry alone was given back: \"$out\"; $(cat "$T/$CASE/run.out")"
  jq -se 'map(.answer) | (.[0] | startswith("Try the old table (Recommended) (typed, r-")) and (.[1] | startswith("Try the old table (typed, r-"))' \
    "$ST/auto/asked/blocked-$c-7.back.json" "$ST/auto/asked/blocked-$c-10.back.json" > /dev/null || fail "the typed words did not go to the Foreman"
  out=$(loop foreman note s1 renew | jq -r '.card + " " + (.answer | sub("r-[0-9]{8}-[0-9]{6}-1-[0-9a-f]{6}\\)$"; "<id>)"))' | sort)
  [ "$out" = "$(printf '%s\n' "$c-12 Try the old table (may be typed, <id>)" "$c-8 Stop (may be typed, <id>)" "$c-9 Do as in (<id>)" | sort)" ] \
    || fail "the Board's answer with a ruling id at its end, or one that may be typed, does not wake the Foreman: $out"
}

# ffrace <condition>: runs each command that ends a blocked card (a split part marked done or moved out, a shut, a retry).
# Each bash and rm of the real command first lets the Board answer Try, once, when the bash condition holds, through a PATH
# of the case. Then the card must have its end; ffraced <card> <the command's arguments> <the exit code of the Board's answer> <its output file> checks the rest.
ffrace() {
  local n c b=$T/$CASE/bin real p rc out two='[{"label": "Try", "does": "Builds.", "step": "retry", "instruction": "Use it", "recommended": true}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": false}]'
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2))"
  mkdir -p "$b" "$ST/testactions"
  for p in bash rm; do
    real=$(type -P "$p") || fail "$p not found"
    printf '%s\n' '#!/bin/bash' "last=\$(grep -F \"\\\"\$RACE_CARD\\\"\" '$ST/cards.jsonl' | tail -n 1)" \
      "if $1 && mkdir \"\$RACE_OUT.d\" 2>/dev/null; then" \
      "  CONVEYOR_MAIN='$R' PATH=\${PATH#*:} '$(type -P bash)' '$SRC/../.claude/scripts/decision.sh' answer \"blocked-\$RACE_CARD\" Try --by owner > \"\$RACE_OUT\" 2>&1; echo \$? > \"\$RACE_OUT.rc\"" \
      'fi' "exec '$real' \"\$@\"" > "$b/$p" && chmod +x "$b/$p" || fail "the $p of the case could not be written"
  done
  for n in 1:--done 2:--moved 7:shut 8:retry; do
    if [ "${n%%:*}" -lt 7 ]; then
      c=c20261101T00010${n%%:*}-ex-0
      jq -cn --arg c "$c" '{cards: [{id: $c, card: $c, title: "a", body: "Do a.", label: "Split part of #5"}]}' > "$ST/testactions/cards.json"
      fx_in 'append "$(line '"$c"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$c"' 0 blocked fail "{\"reason\":\"build: no\"}")"'
    else ffcard "${n%%:*}" 5; c=$FFC; fi
    ffask "$c" "$two" > /dev/null || fail "the question on $c was refused"
    case ${n#*:} in --*) set -- shut "$c" "${n#*:}" ;; shut) set -- shut "$c" ;; *) set -- retry 8 ;; esac
    out=$T/$CASE/late.${n%%:*}
    # ZYG_LOOP='': a process of its own, which takes the PATH of the case.
    ZYG_LOOP='' RACE_CARD=$c RACE_OUT=$out PATH=$b:$PATH loop "$@" > "$out.cmd" 2>&1 || fail "$* failed: $(cat "$out.cmd")"
    rc=$(cat "$out.rc") || fail "no Board answer came during $*"
    [[ $(grep -F "\"$c\"" "$ST/cards.jsonl" | tail -n 1) != *'"step":"blocked"'* ]] || fail "$* left $c blocked: $(cat "$out.cmd")"
    [ ! -e "$ST/auto/asked/blocked-$c.ask.json" ] || fail "$* left the steps of the question on $c"
    ffraced "$c" "$*" "$rc" "$out"
  done
}

# Bug: the Board's answer was taken after the card had its end line and before its question was closed, for nothing.
t_foremanendrace() {
  local c two='[{"label": "Try", "does": "Builds.", "step": "stop", "recommended": true}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": false}]'
  ffraced() { [ "$3" != 0 ] && [[ $(ffrow "$1" | jq -r .answer) == 'Closed: '* ]] || fail "an answer was taken after $2 ended $1: $(ffrow "$1"); $(cat "$4")"; }
  # shellcheck disable=SC2016 # read by the programs ffrace() writes
  ffrace '[[ $last != *'\''"step":"blocked"'\''* ]]'
  # An end that is not written leaves the question to the owner, with its steps.
  ffcard 7 5; c=$FFC; ffask "$c" "$two" > /dev/null || fail "the question on $c was refused"
  fx_in "foremanclosing $c 'Closed: the card was shut' false"
  [ "$RC" != 0 ] && [ "$(ffrow "$c" | jq .answer)" = null ] && [ -e "$ST/auto/asked/blocked-$c.ask.json" ] || fail "a failed end took the question away: $(ffrow "$c")"
}

# Bug: a Board answer between the engine's read of the open question and its close made the shut or the retry fail, and the
# card stayed blocked. The answer comes as the engine starts decision.sh to close the question.
t_foremananswerfirst() {
  ffraced() { [ "$3" = 0 ] && [ "$(ffrow "$1" | jq -r .answer)" = Try ] || fail "$2 did not keep the owner's answer on $1, which came first: $(ffrow "$1"); $(cat "$4")"; }
  # shellcheck disable=SC2016 # read by the programs ffrace() writes
  ffrace '[[ "$*" == *"decision.sh answer "*"--by engine" ]]'
}

# Bugs: the answer the owner picked in a session went back to the Foreman; an answer to land or
# stop a card that is not the owner's ran; the owner's own words were dropped as the engine's, or also retried the card.
t_foremanwhosaid() {
  local n c=c20261101T000000-main two out
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2) <(issue 9 2026-11-01 P2) <(issue 10 2026-11-01 P2) <(issue 11 2026-11-01 P2))"
  two='[{"label": "Try the old table", "does": "Builds.", "step": "retry", "instruction": "Use the old table", "recommended": true}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": false}]'
  for n in 7 8 9 10 11; do ffcard "$n" 5; ffask "$FFC" "$two" > /dev/null || fail "the question on $FFC was refused"; done
  ffdec answer "blocked-$c-7" 'Try the old table (r-20261101-000000-1-abcdef)' > /dev/null \
    && ffdec answer "blocked-$c-8" 'Closed: use the other table' --by owner > /dev/null \
    && ffdec answer "blocked-$c-9" 'Retry keeping the work' --by owner > /dev/null \
    && ffdec answer "blocked-$c-10" 'declined: ask me tomorrow' --by owner > /dev/null \
    && ffdec answer "blocked-$c-11" Stop > /dev/null || fail "an answer was refused"
  ffask "$c-8" "$two" > /dev/null 2>&1 && fail "a question replaced the owner's own words before the Foreman got them"
  ffpass; ffpass
  jq -se --arg c "$c-7" 'any(.[]; .card == $c and .retriedBy == "owner")' "$ST/retried.jsonl" > /dev/null || fail "the picker's answer did not run its step: $(cat "$T/$CASE/run.out")"
  # Bug: an answer given in the session was not said to be closed there.
  out=$(loop snapshot --fresh | jq -c '[.needsYou.answered[] | [.card, .session]]'); [ "$out" = "[[\"$c-7\",true]]" ] || fail "the picker's answer is not closed in its session: $out"
  [ "$(jq -r .card "$ST/retried.jsonl" | sort -u)" = "$c-7" ] || fail "a typed answer retried its card: $(cat "$ST/retried.jsonl")"
  out=$(loop foreman note s1 renew | jq -r '.card + " " + .answer' | sort)
  [ "$out" = "$(printf '%s\n' "$c-10 declined: ask me tomorrow" "$c-8 Closed: use the other table" "$c-9 Retry keeping the work" | sort)" ] || fail "the owner's own words did not all go to the Foreman once: $out"
  [ "$(ffrow "$c-11" | jq .answer)" = null ] && ! jq -se --arg c "$c-11" 'any(.[]; .card == $c and .step == "closed")' "$ST/cards.jsonl" > /dev/null || fail "an answer that is not the owner's stopped a card: $(ffrow "$c-11")"
  ffask "$c-9" "$two" > /dev/null || fail "the Foreman cannot ask again after the owner's words came to it"
}

# Bug: a split part marked done or moved out left its question open, so an answer was taken for nothing. Kept true: a card
# that blocked after the kept snapshot was built says why it needs the owner (NOTESNOW and ENDEDNOW each add its row).
t_foremanlate() {
  local n c s t lk out two='[{"label": "Try", "does": "Builds.", "step": "retry", "instruction": "Use it", "recommended": true}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": false}]'
  setup "[$(issue 7 2026-11-01 P2)]"
  loop snapshot --fresh > /dev/null || fail "no snapshot"
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
  ffcard 7 5
  # The kept snapshot is read with its lock held, so no build replaces it.
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  s=$(loop snapshot); exec {lk}>&-
  jq -e --arg c "$FFC" '.needsYou.blocked[] | select(.card == $c) | .foremanWhy == "no Foreman runs" and .fromRecords' <<<"$s" > /dev/null \
    || fail "a card blocked since the build does not say why it needs the owner: $(jq -c '.needsYou.blocked, .recordsNow.blocked' <<<"$s")"
  mkdir -p "$ST/testactions"
  for n in 1:--done 2:--moved; do
    c=c20261101T00010${n%%:*}-ex-0
    jq -cn --arg c "$c" '{cards: [{id: $c, card: $c, title: "a", body: "Do a.", label: "Split part of #5"}]}' > "$ST/testactions/cards.json"
    fx_in 'append "$(line '"$c"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$c"' 0 blocked fail "{\"reason\":\"build: no\"}")"'
    ffask "$c" "$two" > /dev/null || fail "the question on $c was refused"
    s=$(loop foreman note s1 "$c" --asks); loop shut "$c" "${n#*:}" > /dev/null || fail "the shut ${n#*:} of $c was refused"
    # Bug: the Foreman never learned that a closed card's question had ended, so its text stayed taken (note.py _ended()).
    [ "$s,$(loop foreman note s1 "$c" --asks)" = open,ended ] || fail "the engine does not say that the question on $c was open, then ended by the shut: $s"
    out=$(ffdec answer "blocked-$c" Try --by owner 2>&1) && fail "an answer was taken after shut ${n#*:}"
    [[ $out == *'"Closed: the card was shut", by the engine at 20'* ]] || fail "the late answer is not told who closed the question and when: $out"
  done
}

# Bugs: a step that failed left the card with no question; the owner's own words were dropped; and an answer after the
# card was given back by hand, or a new question over an answer whose step had not run, was taken.
t_foremananswers() {
  local c d e out two
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  two='[{"label": "Land it", "does": "Lands.", "step": "land", "recommended": true}, {"label": "Stop", "does": "Stops.", "step": "stop", "recommended": false}]'
  ffcard 7 5; c=$FFC; ffcard 8 5; d=$FFC; ffcard 9 5; e=$FFC
  for out in "$c" "$d" "$e"; do ffask "$out" "$two" > /dev/null || fail "the question on $out was refused"; done
  [ "$(ffrow "$c" | jq -r .proposedDefault)" = none ] || fail "auto mode may land a card for the owner"
  loop retry 9 > /dev/null 2>&1 || fail "the retry of 9 by hand failed"
  out=$(ffdec answer "blocked-$e" Stop --by owner 2>&1) && fail "an answer on a card given back was taken"
  [[ $out == *'"Closed: the card was given back", by the engine at 20'* ]] || fail "the late answer is not told who closed the question and when: $out"
  ffdec answer "blocked-$c" 'Land it' --by owner > /dev/null && ffdec answer "blocked-$d" 'Use the other table' --by owner > /dev/null || fail "an answer was refused"
  out=$(ffask "$c" "$two" 2>&1) && fail "a question replaced an answer whose step had not run"
  [[ $out == *'"Land it", by the owner on the Board at 20'* ]] || fail "the Foreman is not told who answered and when: $out"
  ffpass
  # c has no kept review, so its landing is refused.
  [ "$(ffrow "$c" | jq .answer)" = null ] && [[ $(ffrow "$c" | jq -r .question) == *'The answer "Land it" failed: '*'no kept review'* ]] || fail "a failed step did not leave its question open with the reason: $(ffrow "$c")"
  loop snapshot --fresh | jq -e --arg c "$c" --arg d "$d" '(.needsYou.blocked[] | select(.card == $c) | .foreman.question.failed | contains("no kept review")) and (.needsYou.blocked[] | select(.card == $d) | .foreman.ask == false)' > /dev/null \
    || fail "the snapshot does not show the failed step, or that the owner's words went to the Foreman"
  [ "$(loop foreman note s1 renew | jq -r '.card + " " + .answer')" = "$d Use the other table" ] || fail "the owner's own words did not go to the Foreman"
}

# Bugs: the Board's answer to a question the Foreman had put again since was taken for the new one, whose label can name
# another step; a second answer was not told who answered first; and a card the answer gave back left Needs you with no
# word of what was done. Words typed on the Board that read as an answer ran its step; and words for the Foreman went to
# its picker and, as a wake, to its session again. Kept true: an old line of the answers, and a step that failed, show
# nothing under Answered. Also a bug: the answer was said to be closed in the session too before the session reported the
# end of its picker, after the end of an earlier question's picker, or never, also when that report came after the step.
t_foremanboardanswer() {
  local c=c20261101T000000-main two at out n q
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  two='[{"label": "Retry with a limit", "does": "Builds.", "step": "retry", "instruction": "Add a limit", "adds": "limit", "recommended": true}, {"label": "Land it", "does": "Lands.", "step": "land", "recommended": false}]'
  for n in 7 8; do ffcard "$n" 5; ffask "$FFC" "$two" > /dev/null || fail "the question on $FFC was refused"; done
  ffcard 9 5; ffask "$FFC" '[{"label": "Stop it", "does": "Stops.", "step": "stop", "recommended": true}, {"label": "Land it", "does": "Lands.", "step": "land", "recommended": false}]' > /dev/null || fail "the question on $FFC was refused"
  jq -cn --arg at "$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' $((EPOCHSECONDS - 3700)))" \
    '{done: true, card: "c20261101T000000-main-5", issue: 5, title: null, at: $at, question: "q", answer: "a", step: "stop", instruction: false}' > "$ST/foreman-done.jsonl"
  at=$(loop snapshot --fresh | jq -r --arg c "$c-7" '.needsYou.blocked[] | select(.card == $c) | .foreman.since')
  out=$(loop foreman note board "$c-7" --answer 'Retry with a limit' --asked 2026-11-01T00:00:00Z 2>&1); [ $? = 3 ] && [[ $out == *'changed or ended after you read it'* ]] && [ "$(ffrow "$c-7" | jq .answer)" = null ] \
    || fail "an answer to an earlier question was taken: $out; $(ffrow "$c-7")"
  loop foreman note board "$c-7" --answer 'Retry with a limit' --asked "$at" > /dev/null || fail "the answer to the question shown was refused"
  out=$(loop foreman note board "$c-7" --answer 'Land it' --asked "$at" 2>&1); [ $? = 3 ] && [[ $out == *'"Retry with a limit", by the owner on the Board at 20'* ]] || fail "the second answer is not told who answered first: $out"
  at=$(loop snapshot --fresh | jq -r --arg c "$c-8" '.needsYou.blocked[] | select(.card == $c) | .foreman.since')
  out=$(loop foreman note board "$c-8" --answer 'Land it' --asked "$at") && [ "$(sed -n 2p <<<"$out")" = 'Land it' ] || fail "the answer on $c-8 was refused, or is not what its picker gets: $out"
  at=$(loop snapshot --fresh | jq -r --arg c "$c-9" '.needsYou.blocked[] | select(.card == $c) | .foreman.since')
  out=$(loop foreman note board "$c-9" --answer 'Stop it' --asked "$at" --typed) && [[ $(sed -n 2p <<<"$out") == 'I answered on the Board.'* && $out != *'Stop it'* ]] || fail "the typed answer on $c-9 was refused, or its picker gets the words the wake brings: $out"
  ffpass
  jq -se --arg c "$c-9" 'map(select(.card == $c)) | last | .step == "blocked"' "$ST/cards.jsonl" > /dev/null || fail "words typed on the Board stopped $c-9"
  [ "$(loop foreman note s1 renew | jq -c '[.card, .answer]')" = "[\"$c-9\",\"Stop it\"]" ] || fail "the words typed on the Board do not reach the Foreman, once"
  jq -se --arg c "$c-7" 'map(select(.card == $c and .retriedBy == "owner")) | length == 1' "$ST/retried.jsonl" > /dev/null || fail "the owner's answer did not give the card back once: $(cat "$T/$CASE/run.out")"
  out=$(loop snapshot --fresh | jq -c '[.needsYou.answered[] | [.card, .issue, .answer, .step, .instruction, .adds, .question]]')
  # Bug: the record dropped what the instruction is, so the receipt could not tell a limit from a requirement.
  [ "$out" = "[[\"$c-7\",7,\"Retry with a limit\",\"retry\",true,\"limit\",\"What now for $c-7?\"]]" ] || fail "the snapshot does not say what the one answer that worked did: $out"
  for q in none "An earlier question" "What now for $c-7?"; do
    [ "$q" = none ] || { loop foreman note s1 "$c-7" --answer 'Retry with a limit (may be typed, main-20261101-000000-1-abcdef)' --question "$q" > /dev/null 2>&1; [ $? = 3 ] || fail "the end of the picker of \"$q\" was not told of the first answer"; }
    out=$(loop snapshot --fresh | jq -c '[.needsYou.answered[].session]')
    [ "$out" = "[$([ "$q" = "What now for $c-7?" ] && echo true || echo false)]" ] || fail "after the end of the picker of \"$q\", the answer's session is $out"
  done
}

# Bug: the step of an answer ran hours after the session's picker ended (the loop was stopped), and the pass deleted the
# mark of that end by its age before it wrote the answer's line, so the Board said that the question can still be open.
# Kept true: a mark goes once its card has no question and no line, so the marks do not pile up.
t_foremanlateshut() {
  local c=c20261101T000000-main-7 at out
  setup "$(jq -cs . <(issue 7 2026-11-01 P2))"
  ffcard 7 5
  ffask "$c" '[{"label": "Try", "does": "Builds.", "step": "retry", "instruction": "Add a limit", "recommended": true}, {"label": "Land it", "does": "Lands.", "step": "land", "recommended": false}]' > /dev/null || fail "the question was refused"
  at=$(loop snapshot --fresh | jq -r '.needsYou.blocked[0].foreman.since')
  loop foreman note board "$c" --answer Try --asked "$at" > /dev/null || fail "the answer was refused"
  loop foreman note s1 "$c" --answer 'Try (may be typed, main-20261101-000000-1-abcdef)' --question "What now for $c?" > /dev/null 2>&1; [ $? = 3 ] || fail "the end of the picker was not told of the first answer"
  jq -c '.card = "c20261101T000000-main-5"' "$ST/auto/asked/blocked-$c.shut.json" > "$ST/auto/asked/blocked-c20261101T000000-main-5.shut.json" || fail "the end of the picker left no mark"
  touch -t 202611010000 "$ST/auto/asked/"*.shut.json || fail "the age of the marks could not be set"
  ffpass
  out=$(loop snapshot --fresh | jq -c '[.needsYou.answered[] | [.card, .session]]')
  [ "$out" = "[[\"$c\",true]]" ] || fail "an answer whose step ran late is not closed in its session: $out"
  out=$(cd "$ST/auto/asked" && echo *.shut.json); [ "$out" = "blocked-$c.shut.json" ] || fail "the marks left are not that of the one answer shown: $out"
}
