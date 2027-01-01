# SPDX-License-Identifier: Apache-2.0
# What the Foreman writes on this record's blocked cards, on the machine that prints its snapshot (snapprint,
# commands/snapshot.sh), so /pulse and the Board show it wherever the Foreman runs. The Foreman runs each by its ask
# (foreman/lib.sh), from its own machine: `foreman.sh note` (foreman/note.sh) the first four, its Conveyor watcher
# (watch-conveyor.sh renewnotes) the last one at each poll, while the terminal or Claude session holds the role.
#   conveyor.sh foreman note <session> <card> --does | --ask <text>: a note (NOTES, lib/foremanfirst.sh). --does ends the
#     Foreman's open question on the card too, as the Foreman acts on it.
#   conveyor.sh foreman note <session> <card> --ask <question> --options -: the question with its answers, the JSON object
#     {does, wrong, answers} on stdin, checked by pylib/foreman/note.py. It takes the place of the open decision
#     blocked-<card>. Refused, naming who answered and when, while an answer waits for its step (exit 3).
#   conveyor.sh foreman note <session> <card> --answer <text> --question <text>: the owner's answer from the Foreman's own
#     picker, with its ruling id, and the question it answers, which must be the card's. When the question is answered already, by the Board, say, it changes nothing and says so (exit 3).
#   conveyor.sh foreman note board <card> --answer <text> --asked <at> [--typed]: the owner's answer from the Board's
#     Needs You, which runs it on this machine as any control. <at> names the question the owner saw
#     (foreman.since in the snapshot). --typed: the owner's own words, which go to the Foreman also when they read as one
#     of the answers. A question put again since, closed or answered is refused, saying so (exit 3). Prints the question
#     on line 1 and, on line 2, what the Board's server gives the Foreman's picker of that question.
#   conveyor.sh foreman note <session> <card> --asks: prints open while the engine keeps the steps of the Foreman's
#     question on the card, else ended, so note.py knows when another card's question can have the same text.
#   conveyor.sh foreman note <session> renew: the Foreman runs (FOREMANLIVE), and its notes stand. Prints each answer of
#     the owner's that waits for the Foreman, a JSON object {card, at, question, answer} a line.
# snapprint shows the notes only while renewed is at most NOTELEASE seconds old: once the session is gone, nothing renews
# them, and a renewal or a note after that (the same session resumed) does not bring them back: they are dropped.
# A note is written only for a card the records hold blocked (its last closing line), under the records' lock that a
# retry, a landing and a shut take to write their lines: a card landed or shut before the note is refused (exit 3), and
# so is one blocked for the owner's yes (its reason starts with YES or LINTYES, yesforms(), lib/records.sh), which the
# views list as waiting, not blocked, so no view would show its note; one the records have no line of is refused
# too (exit 4: a card retried, as retry takes its lines out, or a card of another project with the same tag,
# foreman/note.sh), and one retried after it leaves the blocked cards, where snapprint no longer shows its note. Each write keeps only the notes
# of cards the records still hold blocked, so the file does not grow with the cards the Foreman had. A note of another
# session than the one kept, or a renew by another session, ends the kept notes: the role moved. Sourced by
# commands/foreman.sh.
. "$HERE/lib/foremanfirst.sh" || exit 1
sid=${1:-} card=${2:-} kind=${3:-} opts=''
{ [[ $sid =~ ^[A-Za-z0-9-]+$ ]] && { { [ "$card" = renew ] && [ $# = 2 ]; } \
    || { [[ $card =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+$ ]] && [ "$kind" = --asks ] && [ $# = 3 ]; } \
    || { [[ $card =~ ^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+$ ]] && [ -n "${4:-}" ] \
      && { { [[ $kind =~ ^--(does|ask)$ ]] && [ $# = 4 ]; } || { [ "$kind" = --ask ] && [ $# = 6 ] && [ "$5 $6" = '--options -' ]; } \
        || { [ "$kind" = --answer ] && [ -n "${6:-}" ] && { { [ $# = 6 ] && [[ $5 =~ ^--(question|asked)$ ]]; } || { [ $# = 7 ] && [ "$5 $7" = '--asked --typed' ]; }; }; }; }; }; }; } \
  || { echo "usage: conveyor.sh foreman note <session> <card> --does | --ask <text> | conveyor.sh foreman note <session> <card> --answer <text> --question <text> | --asked <at> [--typed] | conveyor.sh foreman note <session> <card> --ask <question> --options - | conveyor.sh foreman note <session> <card> --asks | conveyor.sh foreman note <session> renew" >&2; exit 2; }
text=${4:-} how=${5:-} asks=${6:-} typed=${7:-}
if [ "${5:-}" = --options ]; then
  # The rules of `foreman.sh note`, read again here, as this command can be run with no foreman.sh. Bug: a blank
  # instruction was kept as the owner's decision of the card.
  opts=$(PYTHONPATH="$HERE" python3 -S -c 'import json, sys
from pylib.foreman.note import options
try:
    print(json.dumps(options(json.load(sys.stdin))))
except ValueError as e:
    sys.exit(f"conveyor: --options - takes one JSON object {{does, wrong, answers}} on stdin: {e}; nothing changed")') || exit 2
fi
# The forms of a block for the owner's yes, from the pack's owner (as recordsnow() reads it); none when it names none.
YES='' LINTYES='' o=$(jq -er '.owner.name | strings' "$MAIN/.conveyor/project.json" 2>/dev/null) && yesforms "$o"
# notesaid <the ledger's row>: foremansaid() of its answer. Fails when the mark file cannot be read.
notesaid() {
  local by
  by=$(askedby "${CONVEYOR_LEDGER:-$MAIN/.claude/metrics/decisions.jsonl}" "[$1]" | jq -er '.[0]._by') && foremansaid "$(jq -r '.answer // ""' <<<"$1")" "$by"
}
# noteanswered <the ledger's row>: that the question on the card has its answer, by whom and when. 3, or 1 when the
# ledger or the question cannot be read. An answer that reaches the Foreman as a wake (foremanback()) is not quoted: the
# owner's words would come to it twice. It is one of the Board's that is no answer of the Foreman's question; one that
# went there already; or, to noteask(), the owner's own words to the engine's question.
noteanswered() {
  local w step='' f=$ASKED/blocked-$card
  notesaid "$1" && w=$(foremandec said "blocked-$card") || return 1
  if [ -e "$f.ask.json" ]; then
    [ "$FSAIDBY:$FSAIDSEEN" != owner:false ] || step=$(jq -r --arg l "$FSAID" "$FOREMANSTEPJQ | .step" "$f.ask.json") || return 1
  else
    # back.json can be that of an earlier answer on the card.
    [ ! -e "$f.back.json" ] || step=$(jq -r --argjson r "$1" 'if .at == $r.answeredAt and .seen != true then "foreman" else "" end' "$f.back.json") || return 1
    if [ "$kind:$FSAIDBY:$FSAIDSEEN" = --ask:owner:false ]; then
      case $FSAID in "$NEEDSASK_RETRY" | "$NEEDSASK_FRESH") ;; *) step=foreman ;; esac
    fi
  fi
  if [ "$step" = foreman ]; then
    echo "conveyor: the question on $card is answered already, ${w#"\"$(jq -r .answer <<<"$1")\", "}. The answer comes to you one time, as a wake. Do nothing on that question before that wake" >&2
    return 3
  fi
  echo "conveyor: the question on $card is answered already: $w. The engine takes that answer. Do nothing else on that question" >&2
  return 3
}
# noteask: the question with its answers, put to the owner. An answer the engine has not taken yet stands: one to the
# Foreman's question while its steps are kept, else any but NEEDSASK_HELD that did not go to the Foreman.
noteask() {
  local row ans at back='' f=$ASKED/blocked-$card.back.json
  row=$(foremanrow "$card") && ans=$(jq -r '.answer // ""' <<<"$row") && at=$(jq -r '.answeredAt // ""' <<<"$row") && notesaid "$row" \
    || { echo "conveyor: the decision ledger could not be read; nothing changed" >&2; return 1; }
  [ ! -e "$f" ] || back=$(jq -r .at "$f") || { echo "conveyor: $f could not be read; nothing changed" >&2; return 1; }
  if [ -n "$ans" ] && ! foremanended && { [ -e "$ASKED/blocked-$card.ask.json" ] || [[ $FSAID != "$NEEDSASK_HELD" && $at != "$back" ]]; }; then
    noteanswered "$row"; return
  fi
  # The times of the decisions of its earlier question stay (decided, foremandecide()): the card keeps each one once.
  f=$ASKED/blocked-$card.ask.json; [ -e "$f" ] || f=/dev/null
  ans=$(jq -c --arg c "$card" --arg q "$text" --slurpfile was "$f" \
    '{card: $c, does, wrong, question: $q, answers} + ($was[0] // {} | {decided} | map_values(values))' <<<"$opts") \
    || { echo "conveyor: the question on $card could not be read; nothing changed" >&2; return 1; }
  foremanput "$ans" "$row"
}
# boardanswer: the owner's answer from the Board, marked as the owner's (--by owner). Held by the records' lock, as
# noteask() is, so the question the owner saw (its time) cannot be replaced between the check and the answer. Typed words
# are kept as typed before the answer is in the ledger: the engine's pass reads that answer without this lock, and must
# never take the words for a label. An answer for the Foreman reaches it as a wake alone, so its picker only points there.
boardanswer() {
  local rows row e step at='' f=$ASKED/blocked-$card.ask.json pick=$text
  rows=$(foremanrows --all) && row=$(jq -c --arg id "blocked-$card" 'map(select(.id == $id)) | last' <<<"$rows") \
    && { [ ! -e "$f" ] || at=$(jq -er --slurpfile r <(printf '%s' "$rows") "$FOREMANWHYJQ"' foremanwhy($r[0]) | .token | strings' "$f"); } \
    || { echo "conveyor: the question on $card could not be read; nothing changed" >&2; return 1; }
  if jq -e '. != null and .answer != null' <<<"$row" >/dev/null; then
    e=$(foremandec said "blocked-$card") || { echo "conveyor: the decision ledger could not be read; nothing changed" >&2; return 1; }
    echo "conveyor: the question on $card is answered already: $e; nothing changed" >&2; return 3
  fi
  [ "$row" != null ] && [ -n "$at" ] && [ "$at" = "$asks" ] \
    || { echo "conveyor: the question on $card changed or ended after you read it; nothing changed. Read the card again" >&2; return 3; }
  e=$(jq -c --arg a "$text" --arg t "$typed" 'del(.typed) | if $t != "" then .typed = $a else . end' "$f") && askput "blocked-$card.ask.json" "$e" \
    && step=$(jq -r --arg l "$text" "$FOREMANSTEPJQ | .step" <<<"$e") \
    || { echo "conveyor: the question on $card could not be read or kept in $ASKED; nothing changed" >&2; return 1; }
  [ "$step" != foreman ] || pick='I answered on the Board. My answer comes to you as a wake. Do nothing on this question until then.'
  e=$(foremandec answer "blocked-$card" "$text" --asked-at "$(jq -r .askedAt <<<"$row")" --by owner 2>&1 >/dev/null) \
    || { echo "conveyor: ${e//$'\n'/ }; nothing changed" >&2; return 3; }
  jq -r --arg p "$pick" '.question, $p | gsub("[\r\n]+"; " ")' <<<"$row"
  echo "conveyor: your answer on $card is recorded; the belt takes it in its next pass"
}
# noteshut <the ledger's row>: the session's picker of that question ended after the question had its answer, so the
# Board can say that it closed in the session too. The end of a picker of an earlier question does not count. A mark that
# cannot be kept changes no answer: the Board then says only that the question closed.
noteshut() {
  local at
  at=$(jq -r --arg q "$asks" 'select(.question == $q) | .answeredAt' <<<"$1") || return 1
  [ -z "$at" ] || askput "blocked-$card.shut.json" "$(jq -cn --arg c "$card" --arg at "$at" '{card: $c, shut: true, at: $at}')" \
    || echo "conveyor: the end of the session's question on $card could not be kept in $ASKED, so Needs you does not show it" >&2
}
noteanswer() {
  local row e
  [ "$how" != --asked ] || { boardanswer; return; }
  row=$(foremanrow "$card") || { echo "conveyor: the decision ledger could not be read; nothing changed" >&2; return 1; }
  [ "$row" != null ] || { echo "conveyor: this record has no question on $card; nothing changed" >&2; return 4; }
  # The hook of a session on this machine recorded this same answer already.
  ! jq -e --arg a "$text" '.answer == $a' <<<"$row" >/dev/null || return 0
  jq -e '.answer == null' <<<"$row" >/dev/null || { noteshut "$row" || return; noteanswered "$row"; return; }
  e=$(foremandec answer "blocked-$card" "$text" --asked-at "$(jq -r .askedAt <<<"$row")" --question "$asks" 2>&1 >/dev/null) \
    || { echo "conveyor: ${e//$'\n'/ }. Do nothing else on that question" >&2; return 3; }
}
noteput() {
  local s='' t='' kept='' live='' on f
  [ "$kind" != --answer ] || { noteanswer; return; }
  if [ "$kind" = --asks ]; then
    if [ -e "$ASKED/blocked-$card.ask.json" ]; then echo open; else echo ended; fi
    return
  fi
  printf '%s %s\n' "$sid" "$EPOCHSECONDS" > "$FOREMANLIVE.$$" && mv -f "$FOREMANLIVE.$$" "$FOREMANLIVE" || { rm -f "$FOREMANLIVE.$$"; return 1; }
  { { read -r s t; IFS= read -r kept; } < "$NOTES"; } 2>/dev/null
  [ -n "$s" ] && [ "$s" = "$sid" ] && [[ $t =~ ^[0-9]+$ ]] && [ $((EPOCHSECONDS - t)) -le "$NOTELEASE" ] && live=1
  if [ "$card" = renew ]; then
    for f in "$ASKED"/blocked-*.back.json; do
      [ ! -e "$f" ] || jq -c 'select(.seen != true) | {card, at, question, answer}' "$f" || return 1
    done
    [ -n "$s" ] || return 0
    [ -n "$live" ] || { rm -f "$NOTES"; return 0; }
  else
    [ -n "$live" ] || kept=''
    # The kept cards and this one, each with its last closing line: the notes are passed by file, not as an argument,
    # which a long line would make too long to run.
    on=$(jq -rR --arg c "$card" '[(try fromjson catch null | objects | keys[]), $c] | unique[] | "\"\(.)\""' <<<"$kept") || return 1
    # "none": the records have no line of the card (exit 4): the Foreman asks the next of its projects with the same tag.
    kept=$(grep -F -f <(printf '%s\n' "$on") "$STATE" 2>/dev/null | jq -sc --rawfile k <(printf '%s' "$kept") --arg c "$card" \
      --argjson a "$([ "$kind" = --ask ] && echo true || echo false)" --arg n "$text" --arg t "$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)" \
      --arg yes "$YES" --arg lintyes "$LINTYES" '
      (reduce (.[] | objects | select((.card | type) == "string" and (.step | IN("landed", "closed", "blocked", "pushed")))) as $l
        ({}; .[$l.card] = $l.step)) as $on
      | (([.[] | objects | select(.card == $c and .step == "blocked")] | last | .reason | strings) // "") as $why
      | if any(.[]; objects | .card == $c) | not then "none" elif $on[$c] != "blocked" then "open"
        elif $yes != "" and ($why | startswith($yes) or startswith($lintyes)) then "yes"
        else (($k | try fromjson catch null | objects) // {}) | with_entries(select($on[.key] == "blocked")) | .[$c] = {note: $n, ask: $a, since: $t} end')
    case $kept in
      '{'*) ;;
      '"none"') echo "conveyor: this record has no card $card (retried, or a card of another project): no note is kept" >&2; return 4 ;;
      '"open"') echo "conveyor: $card is not blocked now (landed, shut or not ended): no note is kept" >&2; return 3 ;;
      '"yes"') echo "conveyor: $card waits for the owner's yes, which Needs you shows: no note is kept" >&2; return 3 ;;
      *) echo "conveyor: the records could not be read: no note is kept" >&2; return 1 ;;
    esac
    if [ -n "$opts" ]; then noteask || return; elif [ "$kind" = --does ]; then foremanclosed "$card" 'Closed: the Foreman acts on the card' || return; fi
  fi
  printf '%s %s\n%s\n' "$sid" "$EPOCHSECONDS" "$kept" > "$NOTES.$$" && mv -f "$NOTES.$$" "$NOTES" || { rm -f "$NOTES.$$"; return 1; }
}
locked noteput
