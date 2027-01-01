# SPDX-License-Identifier: Apache-2.0
# The Foreman gets each blocked card first, on every project. This file says who has a blocked card now, keeps the
# question the Foreman puts to the owner about it, and runs the step the owner's answer names. Sourced by
# lib/needsask.sh (the engine's own question and the answers), commands/snapshot.sh (what the Board and /pulse show),
# commands/foreman-note.sh (what the Foreman writes) and lib/issues.sh (a retry and a shut close the question).
#
# From its block, or from an answer of the owner's sent back to the Foreman, a card is the Foreman's while a Foreman runs
# and FOREMANWAIT has not passed, and for as long as a note of the Foreman's stands (commands/foreman-note.sh). It is the
# owner's once the Foreman asks about it, with the reason "no Foreman runs", or with "the Foreman did not respond".
#
#   NOTES         the Foreman's notes: line 1 "<session> <renewed: epoch seconds>", line 2 {<card>: {note, ask, since}}.
#   FOREMANLIVE   "<session> <epoch seconds>": the Foreman's watcher writes it at each poll (foreman note <session> renew).
#                 Not in NOTES: the live feed reads the snapshot again at each change of NOTES.
#   NOTELEASE     how long, in seconds, each of the two counts after its last renewal.
#   ASKED         the folder of what goes with a decision of the ledger. blocked-<card>.ask.json: the steps of the
#                 Foreman's question, {card, at, does, wrong, question, answers: [{label, does, step, instruction,
#                 adds, recommended}], typed, decided}, at the time these steps were asked first, typed the words the
#                 owner typed on the Board, decided {<instruction>: <time>}, from before the first write of an
#                 instruction as the owner's decision of the card, the time each write of it has (foremandecide()). The
#                 question and its answer are the ledger's row blocked-<card>, whose readers
#                 refuse a key they do not know, so the steps are kept beside it. blocked-<card>.back.json: the owner's
#                 answer that goes to the Foreman, {card, back: true, at, question, answer, seen}. blocked-<card>.shut.json:
#                 the session's picker of a question that had its answer already ended, {card, shut: true, at}, at the
#                 time of that answer (noteshut(), commands/foreman-note.sh).
#   FOREMANDONE   the owner's answers whose step worked, for DONEKEEP seconds, one JSON object a line: {done: true, card,
#                 issue, title, at, question, answer, step, instruction, adds, answeredAt, session}, instruction true when the
#                 card got one, adds what the question said it is (limit, requirement; null: not said), session true when
#                 the answer came from the session's picker. The step takes the card off the blocked cards, so the
#                 snapshot's needsYou.answered says what was done.
NOTES=$ST/foreman-notes NOTELEASE=300 FOREMANLIVE=$ST/foreman-live FOREMANWAIT=600 ASKED=$ST/auto/asked
FOREMANDONE=$ST/foreman-done.jsonl DONEKEEP=3600
# shellcheck disable=SC2034 # read by lib/needsask.sh
NEEDSASK_RETRY='Retry keeping the work' NEEDSASK_FRESH='Fresh retry' NEEDSASK_HELD='Leave it held'
# shellcheck disable=SC2034 # read by lib/needsask.sh
NEEDSASK_GONE='Closed: the card is no longer blocked with its work kept' NEEDSASK_FOREMAN='Closed: the Foreman has the card'
# foremanhas($f): a blocked card's row ({card, since}) with who has it, $f being foremanstate()'s object: foreman
# {note, ask, since}, with question for a question that has answers (since is then what an answer to it names, and askedAt
# the time it was asked: foremanwhy()) and waits: true while the Foreman has not responded yet; else foremanWhy, why the card needs the owner. A push that failed with no blocked fix is no blocked card.
FOREMANJQ='def foremanhas($f):
    if (.card | type) != "string" or (.push == true and .fix.state? != "blocked" and $f.note[.card] == null) then . else
      .card as $c | (((if .push == true then .fix.since? // .since else .since end) | strings) // "") as $b | ([$b, ($f.back[$c] // "")] | max) as $s
      | $f.ask[$c] as $q | $f.note[$c] as $n
      | if $q != null and ([$q.at, $q.stepsAt] | max) >= $s then . + {foreman: {note: $q.question, ask: true, since: $q.token, askedAt: $q.at, question: ($q | del(.card, .at, .token, .stepsAt, .typed, .decided))}}
        elif $n != null and (($n.since | strings) // "") >= $s then . + {foreman: {note: (($n.note | strings) // ""), ask: ($n.ask == true), since: (($n.since | strings) // null)}}
        elif $f.live | not then . + {foremanWhy: "no Foreman runs"}
        elif $f.now - ($s | try fromdateiso8601 catch 0) < $f.wait then . + {foreman: {note: "The Foreman has this card", ask: false, since: $s, waits: true}}
        else . + {foremanWhy: "the Foreman did not respond"} end
    end;'
# FOREMANSTEPJQ: of ask.json, what the answer $l does: the answer of that label, else the Foreman's step. Words the
# owner typed on the Board (typed) are never a label, also when they read the same.
# shellcheck disable=SC2016 # jq reads $l
FOREMANSTEPJQ='(if .typed == $l then null else first(.answers[] | select(.label == $l)) end) // {step: "foreman"}'
# FOREMANWHYJQ: stepsof: the time of the steps that a row of the ledger names, none when it names none. foremanwhy($rows):
# ask.json's object, and when the step of its answer failed, why (failed) and the time the question was asked again (at),
# from the ledger's open row, with the time of its steps as stepsAt: an older engine could ask again at a time before
# theirs, and foremanhas() then took the question for one from before the card's block. The snapshot and boardanswer()
# (commands/foreman-note.sh) both read token here, so an answer from before the failure is refused. The two files are read
# one after the other, with no lock, so a row counts only for the steps it was asked with: its source names them by the
# at of ask.json (foremanput()), which a failure does not change. Bugs: a snapshot between two writes gave the steps of one question
# the time of another. A row of an engine that named no steps counts when it is not older than the steps; one that names
# them counts whatever its time, as an older engine could give it a time before theirs when the clock moved back.
# $rows is each row ever written (foremanrows --all); the last one of the card is its row now. token is what an answer to
# the question names, at unless a row of the card names no steps: the engine of that row kept the time a tab holds in
# ask.json alone, which the next question replaced, so at can be a time such a tab holds. The token is then at with 24
# added to its hour: the same form, one for each at, and no clock gives it, so no such tab holds it. It is never kept or
# shown as a time. Bug: a time changed so in the ledger was also the age the Board showed.
# shellcheck disable=SC2016 # jq reads $rows
FOREMANWHYJQ='def stepsof: .source | capture(" blocked, steps of (?<at>[^;]+);").at;
  def foremanwhy($rows): . as $q | [$rows[] | objects | select(.id == "blocked-" + $q.card)] as $r
    | (first($r | last | objects | select(.answer == null)
      | select((stepsof // null) as $s | if $s then $s == $q.at else .askedAt >= $q.at end)
      | select(.question | startswith($q.question + " (The answer \""))
      | {failed: .question[($q.question | length) + 2:-1], at: .askedAt, stepsAt: $q.at}) // {}) as $w | . + $w
    | .token = if any($r[]; (.source | startswith("the Foreman: ")) and ([stepsof] == [])) then .at[:11] + (.at[11:13] | tonumber + 24 | tostring) + .at[13:] else .at end;'
# foremanstate: FOREMANNOW, the object foremanhas() reads: {live, now, wait, note, ask, back, done}, note the notes whose
# lease stands, done the lines of FOREMANDONE that are not over DONEKEEP, session also true where the session reported
# its picker's end for that answer (shut.json, read first), and FOREMANRAW, line 2 of NOTES whatever its lease. No
# program runs while there is no note, no question and no answer. Fails, saying which, when a kept question or answer,
# or the ledger with a question kept, cannot be read.
foremanstate() {
  local s='' t='' j='' live=false f files=() rows='[]'
  FOREMANNOW='' FOREMANRAW=''
  { { read -r s t; IFS= read -r j; } < "$NOTES"; } 2>/dev/null
  if [ -n "$s" ] && [[ $t =~ ^[0-9]+$ ]]; then
    # shellcheck disable=SC2034 # read by snapprint() (commands/snapshot.sh)
    FOREMANRAW=$j
    if [ $((EPOCHSECONDS - t)) -le "$NOTELEASE" ]; then live=true; else j=''; fi
  else j=''; fi
  t=''; { read -r s t < "$FOREMANLIVE"; } 2>/dev/null
  [[ ! $t =~ ^[0-9]+$ ]] || [ $((EPOCHSECONDS - t)) -gt "$NOTELEASE" ] || live=true
  [ ! -e "$FOREMANDONE" ] || for f in "$ASKED"/blocked-*.shut.json; do [ ! -e "$f" ] || files+=("$f"); done
  for f in "$ASKED"/blocked-*.ask.json "$ASKED"/blocked-*.back.json "$FOREMANDONE"; do [ ! -e "$f" ] || files+=("$f"); done
  if [ -z "$j" ] && [ ${#files[@]} = 0 ]; then
    FOREMANNOW="{\"live\":$live,\"now\":$EPOCHSECONDS,\"wait\":$FOREMANWAIT,\"note\":{},\"ask\":{},\"back\":{},\"done\":[]}"; return 0
  fi
  if [[ "${files[*]-}" == *.ask.json* ]]; then rows=$(foremanrows --all) || { echo "conveyor: the decision ledger could not be read, so the Foreman's questions are not shown" >&2; return 1; }; fi
  FOREMANNOW=$({ [ ${#files[@]} = 0 ] || cat -- "${files[@]}"; } | jq -cn --argjson live "$live" --argjson now "$EPOCHSECONDS" --argjson wait "$FOREMANWAIT" --argjson keep "$DONEKEEP" --rawfile n <(printf '%s' "$j") --slurpfile rows <(printf '%s' "$rows") "$FOREMANWHYJQ"'
    reduce inputs as $x ({live: $live, now: $now, wait: $wait, note: (($n | try fromjson catch null | objects | map_values(objects)) // {}), ask: {}, back: {}, done: [], shut: {}};
      if $x.done == true then (if $now - ($x.at | fromdateiso8601) < $keep then .shut[$x.card] as $s
        | .done += [$x | del(.done) | .session = (.session == true or ($s != null and $s == .answeredAt))] else . end)
      elif $x.shut == true then .shut[$x.card] = $x.at
      elif $x.back == true then .back[$x.card] = $x.at else .ask[$x.card] = ($x | foremanwhy($rows[0])) end) | del(.shut)') \
    || { echo "conveyor: the Foreman's questions or the answers to them in $ASKED could not be read" >&2; return 1; }
}
# askput <file name> <text>: the text in $ASKED/<file name>, written to a new file, then renamed: auto decide and the
# snapshot may read the file at the same time, and must never read it empty or in part.
askput() {
  local f=$ASKED/$1
  mkdir -p "$ASKED" && printf %s "$2" > "$f.$$.new" && mv "$f.$$.new" "$f" || { rm -f "$f.$$.new"; return 1; }
}
foremandec() { CONVEYOR_MAIN=$MAIN bash "$HERE/../.claude/scripts/decision.sh" "$@"; }
# foremanrows [--all]: the rows of the ledger, a JSON array: the last of each decision, or with --all each one ever
# written. Fails when it cannot be read.
foremanrows() { if [ -e "${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}" ]; then foremandec list "$@"; else echo '[]'; fi; }
# foremanrow <card>: the ledger's row of the card's decision, or null with none. Fails when the ledger cannot be read.
foremanrow() {
  local rows
  rows=$(foremanrows) || return 1
  jq -c --arg id "blocked-$1" 'first(.[] | select(.id == $id)) // null' <<<"$rows"
}
# foremanat <card>: the time of a new asking of the card's question: now, but at least one second after each time a tab of
# the Board can hold: of every row the ledger ever had for the card, of the steps each names, and of the kept steps
# (ask.json). They differ when the clock moved between their writes, and with an older engine a question could replace one
# of a later time. Each asking of it takes its time here, so no two have the same one. Bug: a clock that moved back, or a
# second asking in one second, gave a time at which a tab of an earlier asking could still answer.
# A time that only a replaced ask.json had is not known here: foremanwhy()'s token is for that.
foremanat() {
  local rows f=$ASKED/blocked-$1.ask.json; [ -e "$f" ] || f=/dev/null
  rows=$(foremanrows --all) || return 1
  jq -r --arg id "blocked-$1" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --slurpfile q "$f" "$FOREMANWHYJQ"'
    map(select(.id == $id)) as $r | [$now, (($r[] | .askedAt, stepsof), $q[0].at | values | fromdateiso8601 + 1 | todateiso8601)] | max' <<<"$rows"
}
# foremanreopen <card>: the answer to the card's question does not stand, so the question is open again.
foremanreopen() {
  local at
  at=$(foremanat "$1") && foremandec reopen "blocked-$1" --at "$at"
}
# foremanput <question: ask.json's object, with no at for a new one> <the row it replaces, or null>: the question becomes
# the open decision of its card, its steps kept beside it, both with the time of foremanat(). decision.sh compares the
# row under its lock (--prev), so an answer that came since is never replaced; the steps are renamed into place only after
# that. The recommended answer is the ledger's default, which auto mode may take, only when it is a retry: it is never
# auto's to land or stop a card, to send the Foreman its own question, or to take a step again that failed. auto decide
# reads the whole text (<id>.txt) for a word it must leave.
# A question asked again as its step failed (failed) has its files already, and they stay as they are: the ledger's row
# alone gets the reason and the new time (foremanwhy() reads them there). Bug: with ASKED not writable, the question
# stayed answered, with no reason.
foremanput() {
  local id f d opts e at new failed
  id=blocked-$(jq -r .card <<<"$1") && f=$ASKED/$id.ask.json && new=$(foremanat "${id#blocked-}") && failed=$(jq -r '.failed // ""' <<<"$1") \
    && at=$(jq -er --arg new "$new" 'if .failed then .at else $new end' <<<"$1") \
    && d=$(jq -r 'if .failed then "none" else first(.answers[] | select(.recommended == true and (.step | IN("retry", "fresh"))) | .label) // "none" end' <<<"$1") \
    && opts=$(jq -c '[.answers[].label]' <<<"$1") \
    || { echo "conveyor: the question to put to the owner could not be read; nothing changed" >&2; return 1; }
  [ -n "$failed" ] || { askput "$id.ask.new" "$(jq -c --arg at "$at" '.at = $at' <<<"$1")" \
    && askput "$id.txt" "$(jq -r '[.does, .wrong, .question, (.answers[] | .label, .does, .instruction // "")] | join(" ") | gsub("\\s+"; " ")' <<<"$1")"; } \
    || { echo "conveyor: the question on ${id#blocked-} could not be kept in $ASKED; nothing changed" >&2; return 1; }
  e=$(foremandec add "$id" "$(jq -r '.question + (if .failed then " (\(.failed))" else "" end)' <<<"$1")" "$d" "the Foreman: card ${id#blocked-} blocked, steps of $at" \
    --options "$opts" --reask "the Foreman asks about card ${id#blocked-}" --prev "$2" --at "$new" 2>&1 >/dev/null) \
    || { rm -f "$ASKED/$id.ask.new"; echo "conveyor: the question on ${id#blocked-} is not put to the owner: ${e//$'\n'/ }" >&2; return 1; }
  [ -n "$failed" ] || mv -f "$ASKED/$id.ask.new" "$f"
}
# foremanclear <card>: the steps of its question and its whole text go, once the question has its end.
foremanclear() { rm -f "$ASKED/blocked-$1.ask.json" "$ASKED/blocked-$1.txt"; }
# foremanclose <card> <text>: the card's open question is answered <text>, so a later answer is refused and told who
# answered and when. FCLOSED is 1 when this call closed it: a question answered already stays so, also by an answer that
# came after this read of the row (the Board takes the ledger's lock alone), which decision.sh keeps.
foremanclose() {
  local row e
  FCLOSED=''
  row=$(foremanrow "$1") || { echo "conveyor: the decision ledger could not be read, so the question on $1 is still open" >&2; return 1; }
  jq -e '. != null and .answer == null' <<<"$row" >/dev/null || return 0
  if e=$(foremandec answer "blocked-$1" "$2" --by engine 2>&1 >/dev/null); then FCLOSED=1; return 0; fi
  row=$(foremanrow "$1") && jq -e '. != null and .answer != null' <<<"$row" >/dev/null && return 0
  echo "conveyor: the question on $1 could not be closed: ${e//$'\n'/ }" >&2; return 1
}
# foremanclosed <card> <text>: the Foreman acts on the card, so its question ends.
foremanclosed() {
  [ -e "$ASKED/blocked-$1.ask.json" ] || return 0
  foremanclose "$1" "$2" && foremanclear "$1"
}
# foremanclosing <cards> <text> <command>...: runs the command that writes the end of the blocked cards (a shut, a retry),
# under the records' lock, with the Foreman's questions on them closed first: the Board takes only the ledger's lock, so
# a question closed after the end takes an answer in between, for nothing. Fails, with the questions it closed open
# again, when a question cannot be closed or the command fails. The command sees these locals, so each starts with fc_.
foremanclosing() {
  local fc_cards=$1 fc_text=$2 fc_c fc_e fc_ok=1 fc_had=() fc_shut=()
  shift 2
  for fc_c in $fc_cards; do
    [ -e "$ASKED/blocked-$fc_c.ask.json" ] || continue
    foremanclose "$fc_c" "$fc_text" || { fc_ok=''; break; }
    fc_had+=("$fc_c"); [ -z "$FCLOSED" ] || fc_shut+=("$fc_c")
  done
  if [ -n "$fc_ok" ] && "$@"; then
    for fc_c in ${fc_had[@]+"${fc_had[@]}"}; do foremanclear "$fc_c"; done
    return 0
  fi
  for fc_c in ${fc_shut[@]+"${fc_shut[@]}"}; do
    fc_e=$(foremanreopen "$fc_c" 2>&1 >/dev/null) || echo "conveyor: the question on $fc_c could not be opened again: ${fc_e//$'\n'/ }" >&2
  done
  return 1
}
# FOREMANPICK: the end of an answer the owner gave in a session's picker, " (<ruling id>)", or " (typed, <ruling id>)" for
# their own words, or " (may be typed, <ruling id>)" for a label of Claude's picker, which does not say whether the owner
# picked it or typed it: the hooks and the terminal's picker write it with the ruling log's row
# (.claude/hooks/ruling-log.sh), and foreman.sh note --answer only for a row that is there. Twin of decision.sh's PICKED.
FOREMANPICK=' \((typed, |may be typed, )?[A-Za-z0-9]+-[0-9]{8}-[0-9]{6}-[0-9]+-[0-9a-f]{6}\)$'
# askedby <ledger> <rows: decision.sh list's array>: the rows, each with _by "owner" when decision.sh marked that row as
# the owner's answer (answer --by owner, the Board's) in the mark file beside the ledger, else "decision" (auto decide's,
# a Foreman's), the one owner check of needsask(), askcards() and the Foreman's question. jq reads the mark file itself (--slurpfile): as one
# argument, a long history of marks passes the length an argument may have. Fails when either cannot be read.
askedby() {
  local mk=${1%.jsonl}.answeredby.jsonl; [ -e "$mk" ] || mk=/dev/null
  jq -c --slurpfile m "$mk" '[$m[] | select(.by == "owner") | .row] as $o | map(. as $r | . + {_by: (if any($o[]; . == $r) then "owner" else "decision" end)})' <<<"$2"
}
# foremansaid <answer> <owner | decision, askedby()'s>: FSAID, the answer without the ruling id a session's picker adds,
# FSAIDBY (a picker's answer is the owner's) and FSAIDSEEN, true for a picker's answer. An answer marked as the owner's
# is the Board's, whatever its end: no word of it goes. The ruling log knows what the owner picked, and its writers take
# the mark off a label and write "typed" after their own words (ruled(), pylib/foreman/note.py; ruling-log.sh). Typed
# words keep that end in FSAID, so they are never one of the labels, also when they read the same. FSAIDUNSURE is 1 for a
# label that may be typed.
foremansaid() {
  FSAID=$1 FSAIDBY=$2 FSAIDSEEN=false FSAIDUNSURE=''
  [ "$2" != owner ] && [[ $1 =~ $FOREMANPICK ]] || return 0
  FSAIDBY=owner FSAIDSEEN=true
  [ "${BASH_REMATCH[1]}" != 'may be typed, ' ] || FSAIDUNSURE=1
  [ "${BASH_REMATCH[1]}" = 'typed, ' ] || FSAID=${1% (*}
}
# foremanended <answer>: whether an answer that is not the owner's says only that no one answered: the engine closed the
# question (Closed: ...), or the owner wrote a message in the session in place of an answer (declined: ...). FSAID and
# FSAIDBY are set (foremansaid()): the same words from the owner are an answer.
foremanended() { [ "$FSAIDBY" != owner ] && [[ $FSAID == 'Closed: '* || $FSAID == 'declined: '* ]]; }
# foremanback <card> <answer> <answered at> <question>: the owner's answer goes to the Foreman, once: its watcher takes
# it from the next renewal (commands/foreman-note.sh) and wakes the session. An answer given in the Foreman's own
# session is seen there already (FSAIDSEEN is set: foremansaid()). The card is the Foreman's again from that time.
foremanback() {
  askput "blocked-$1.back.json" "$(jq -cn --arg c "$1" --arg a "$2" --arg at "$3" --arg q "$4" --argjson s "$FSAIDSEEN" \
    '{card: $c, back: true, at: $at, question: $q, answer: $a, seen: $s}')" \
    || { echo "conveyor: the answer on card $1 could not be kept in $ASKED for the Foreman" >&2; return 1; }
  foremanclear "$1"
  echo "conveyor: the answer to decision blocked-$1 goes to the Foreman" >&2
}
# foremandoing <card> <issue> <answer's label> <its object in ask.json> <ask.json> <answered at>: the line of FOREMANDONE
# for the step about to run, with no time yet, read now: the step takes the question and the card's lines (its title)
# away. FSAIDSEEN is set: foremansaid().
foremandoing() {
  { grep -F "\"$1\"" "$STATE" || [ $? = 1 ]; } | jq -sc --arg c "$1" --argjson n "$2" --arg l "$3" --argjson a "$4" --slurpfile q "$5" --arg aa "$6" --argjson s "$FSAIDSEEN" '
    {done: true, card: $c, issue: $n, title: ([.[] | select(.card == $c) | .title | strings] | last), at: null,
      question: $q[0].question, answer: $l, step: $a.step, instruction: (($a.instruction // "") != ""), adds: $a.adds, answeredAt: $aa, session: $s}'
}
# foremandid <foremandoing()'s line>: the step worked. The needsask pass alone writes the file. Once the line is in, each
# shut.json goes whose card has no line and no question: a loop that was stopped can run the step long after the picker
# ended, so its age does not say that no line needs it.
foremandid() {
  local t f c; t=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)
  { [ ! -e "$FOREMANDONE" ] || cat -- "$FOREMANDONE"; printf '%s\n' "$1"; } \
    | jq -c --arg t "$t" --argjson keep "$DONEKEEP" '.at //= $t | select(($t | fromdateiso8601) - (.at | fromdateiso8601) < $keep)' > "$FOREMANDONE.$$" \
    && mv -f "$FOREMANDONE.$$" "$FOREMANDONE" || { rm -f "$FOREMANDONE.$$"; echo "conveyor: the step of your answer ran, but $FOREMANDONE could not be written, so Needs you does not show it under Answered" >&2; return; }
  for f in "$ASKED"/blocked-*.shut.json; do
    c=${f##*/blocked-} c=${c%.shut.json}
    [ ! -e "$f" ] || [ -e "$ASKED/blocked-$c.ask.json" ] || grep -qF "\"$c\"" "$FOREMANDONE" || rm -f "$f"
  done
}
# foremandecide <card> <its object in ask.json> <ask.json>: the
# instruction of the owner's answer is kept as the owner's decision of the card, as `conveyor.sh decide` keeps one
# (carddecidekeep(), lib/testcardact.sh), so each review and fix gets it with the card's text, not the next build alone.
# Bug: the review did not see the answer, and blocked the card again for what the owner had accepted. Its time goes in
# ask.json (decided) before the first write, and each later try writes the decision of that same time: one that reached
# the text is not added again, and what the earlier try did not get to is done. Bugs: a write that GitHub saved after
# the time limit was added a second time; a try that did not keep the released text with it gave the card back without.
# Prints the decision's time, last. Fails, saying why, when it is not known to be kept.
foremandecide() {
  local k at
  at=$(jq -r --argjson a "$2" '.decided[$a.instruction] // empty' "$3") || return
  declare -F carddecidekeep >/dev/null || . "$HERE/lib/testcardact.sh" || return 1
  if [ -z "$at" ]; then
    at=$(clock) && k=$(jq -c --argjson a "$2" --arg at "$at" '.decided[$a.instruction] = $at' "$3") && askput "${3##*/}" "$k" \
      || { echo "conveyor: $3 could not be written, so the instruction is not kept as the owner's decision of card $1" >&2; return 1; }
  fi
  carddecidekeep "$1" "$(jq -r .instruction <<<"$2")" "$at" >&2 || return
  echo "$at"
}
# foremanstep <card> <issue> <answer> <owner | decision> <answered at>: the step of the answer to the Foreman's question,
# once: a step that worked leaves the card not blocked. An answer that is none of its labels is the owner's own text and
# goes to the Foreman. The instruction is JSON on the retry's input, never a word of a command line; the owner's is kept
# as the card's decision first (foremandecide()), and the card is not given back when it is not. The note then names that
# decision in place of the instruction, so the build's brief has it once. An owner's answer
# is the decision a card that asked one waits for (--no-decision: the instruction holds it). A step that failed leaves
# the card blocked: the question is asked again with the reason. Only the owner's answer lands or stops a card, whatever
# the ledger's default was: another's leaves the question open. A label that may be typed never lands or stops one
# either: it goes to the Foreman with a wake, as the owner's own words do.
foremanstep() {
  local c=$1 ref=$2 ans by f=$ASKED/blocked-$1.ask.json a s e rc row own=() did='' unkept='' at=''
  foremansaid "$3" "$4"; ans=$FSAID by=$FSAIDBY
  if foremanended; then
    [[ $ans != 'Closed: '* ]] || { foremanclear "$c"; return; }
    s=reopen # the question is still the owner's
  else
    a=$(jq -c --arg l "$ans" "$FOREMANSTEPJQ" "$f") && s=$(jq -r .step <<<"$a") \
      || { echo "conveyor: the steps of decision blocked-$c in $f could not be read" >&2; return 1; }
    [ "$by" = owner ] || case $s in
      land | stop) echo "conveyor: decision blocked-$c is answered \"$ans\", but not by the owner: only the owner's answer can $s a card, so it is asked again" >&2; s=reopen ;;
    esac
    [ -z "$FSAIDUNSURE" ] || case $s in land | stop) s=foreman FSAIDSEEN=false ;; esac
  fi
  if [ "$s" = reopen ]; then
    e=$(foremanreopen "$c" 2>&1 >/dev/null) || echo "conveyor: decision blocked-$c could not be reopened: ${e//$'\n'/ }" >&2
    return
  fi
  if [ "$by" = owner ] && [ "$s" != foreman ]; then
    did=$(foremandoing "$c" "$ref" "$ans" "$a" "$f" "$5") || { echo "conveyor: the records or the question of $c could not be read; its answer waits for the next pass" >&2; return 1; }
  fi
  [ "$ref" != 0 ] || ref=$c
  [ "$by" != owner ] || own=(--no-decision)
  [ "$s" = foreman ] || echo "conveyor: decision blocked-$c is answered \"$ans\": $s" >&2
  case $s in
    retry | fresh) [ "$s" = retry ] || own+=(--fresh)
      e='' rc=0
      # The rule the question was put with (note.py), read again. Bug: a question an older engine had kept, with a blank
      # instruction, gave the card back with a blank decision of the owner.
      e=$(PYTHONPATH="$HERE" python3 -S -c "$PYMOD" pylib.foreman.answer_rule <<<"$a" 2>&1) || rc=$?
      if [ "$rc" = 0 ] && [ "$by" = owner ]; then
        # Its last line is the decision's time; what comes before it is for the log.
        if e=$(foremandecide "$c" "$a" "$f" 2>&1 < /dev/null); then at=${e##*$'\n'} e=${e%"${e##*$'\n'}"} e=${e%$'\n'}; else rc=$? unkept=1; fi
      fi
      if [ "$rc" = 0 ]; then
        [ -z "$e" ] || printf '%s\n' "$e" >&2
        e=$(jq -c --arg c "$c" --arg at "$at" '{card: $c, notes: [{kind: "text", text: (if $at == "" then .instruction
            else "The owner gave this card back with their decision of \($at), under `## Owner decisions` in the card'"'"'s text: do what it says." end)}]}' <<<"$a" \
          | CONVEYOR_RETRYBY=$by bash "$HERE/conveyor.sh" retry "$ref" "${own[@]}" --notes - 2>&1 >/dev/null); rc=$?
      fi ;;
    land) e=$(CONVEYOR_RETRYBY=$by bash "$HERE/conveyor.sh" retry "$ref" --land 2>&1 >/dev/null < /dev/null); rc=$? ;;
    stop) e=$(bash "$HERE/conveyor.sh" shut "$c" 2>&1 >/dev/null < /dev/null); rc=$? ;;
    foreman) foremanback "$c" "$3" "$5" "$(jq -r .question "$f")"; return ;;
    *) e="the step \"$s\" is not known" rc=1 ;;
  esac
  [ -z "$e" ] || printf '%s\n' "$e" >&2
  [ "$rc" != 0 ] || [ -z "$did" ] || foremandid "$did"
  # The retry or the shut took the question away with the block (foremanclosing()), also when it then failed.
  [ "$rc" != 0 ] && [ -e "$f" ] || return 0
  # A decision that was not kept: every line, as what refused the write (the privacy check, GitHub) is said before the last.
  [ -n "$unkept" ] || e=${e##*$'\n'}
  # A reason over 2000 characters keeps its start and its end, and says so: the ledger takes the question as one argument,
  # and Linux refuses one over 128 KiB (bug: the question stayed answered, with no reason). The label, at most 500
  # characters, is not cut with it: a cut of the two together took the reason away behind a long label.
  e=${e#conveyor: }; e=${e//$'\n'"conveyor: "/; }; e=${e//$'\n'/; }
  row=$(foremanrow "$c") && foremanput "$(jq -c --arg l "$ans" --rawfile e <(printf %s "${e:-exit $rc}") '
    .failed = ("The answer \"\($l)\" failed: " + ($e | if length > 2000 then .[:1000] + " [cut here: the loop'"'"'s log has the whole reason] " + .[-1000:] else . end)
      | gsub("[\\s\\p{C}]+"; " "))' "$f")" "$row"
}
