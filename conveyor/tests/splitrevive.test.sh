#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card that recorded its split line, slices filed, and stopped before it held its issue (splitcheck(),
# lib/slices.sh), and the loop that takes it up (revive(), lib/run.sh). What must stay true: after any stop, the issue
# is held as the umbrella of its slices, never free for a pick that builds it whole beside them, and its split line
# stays where umbrellas() reads it, so the issue closes and is released once its slices land. The other writer is the
# next revive(): it skips a card with a blocked line. The helpers (slices, big, SPLIT2) are slices.test.sh's, and
# stopfiling is splitresume.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"

# A split lost the parent's now request. Leave older #6 ready throughout both picks.
splitpriority() { # <issues true/false> <answer> <now|order|full|hold>
  slices on "$2" "[$(issue 6 2026-01-01),$(big 7)]"
  ctlset ".rules.splitissues = $1 | .order = [6]"
  if [ "$3" = order ]; then ctlset '.order = [7,6]'
  else loop control now 7 >/dev/null || fail "could not start #7 now"; fi
  # The owner changes the queue after the pick, before the last part is saved.
  local change=''
  case $3 in
    full) change='NOWMAX=3; locked control now 6 >/dev/null || exit 9' ;;
    hold) change='eval "orig_$(declare -f tcadd)"; tcadd() { orig_tcadd "$@" && locked control hold 7 >/dev/null; }' ;;
  esac
  fx_in 'read -r c n _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && [ "$n" = 7 ] || exit 8
    '"$change"'
    splitcheck "$c" 7'
  parts=$(st 'select(.step == "split") | (.split.cards // .split.filed) | @json')
  [ "$RC" = 1 ] && jq -e 'length >= 2' <<<"$parts" >/dev/null || fail "split of #7 ($3, exit $RC): $(cat "$T/$CASE/run.out")"
}

splitfirst() {
  local parts answer
  answer=$(jq -c 'del(.slices[1].dependsOn)' <<<"$SPLIT2")
  splitpriority "$1" "$answer" now
  jq -e --argjson p "$parts" '.now == $p' "$ST/control.json" >/dev/null || fail "parts $parts lost now"
  if [ "$1" = true ]; then
    jq -sc 'map(.authorAssociation = "OWNER")' "$STUB/filed" > "$STUB/children"
  else echo '[]' > "$STUB/children"; fi
  fx_in 'issues=$(jq -sc add "$STUB/issues.json" "$STUB/children")
    locked pick "" "" "$issues" && locked pick "" "" "$issues"'
  [ "$RC" = 0 ] && jq -se --argjson p "$parts" '[.[] | select(.step == "picked" and .now) | (.entry // .issue)] == [7] + $p' "$ST/cards.jsonl" >/dev/null \
    || fail "expected #7 then both parts $parts before #6: $(st 'select(.step == "picked") | [.issue,.entry,.now]') $(cat "$T/$CASE/run.out")"
}
t_splitnowcards() { splitfirst false; }
t_splitnowissues() { splitfirst true; }

# A dependent part must wait outside now. Withdrawal must remove both priority entries.
t_splitnowwait() {
  local parts
  splitpriority false "$SPLIT2" now
  jq -e --argjson p "$parts" '.now == [$p[0]] and .order == [$p[1],6]' "$ST/control.json" >/dev/null || fail "wrong placement for dependent parts $parts"
  fx_in "splitend c7 7 splitcards '$parts'"
  [ "$RC" = 0 ] && jq -e '.now == [] and .order == [7,6]' "$ST/control.json" >/dev/null || fail "withdrew $parts but kept their priority"
}

# Another request took one slot while the split was in progress.
t_splitnowfull() {
  local parts answer
  answer=$(jq -c 'del(.slices[1].dependsOn) | .slices[0].covers = [1] | .slices += [{title:"third",files:["src/c"],doneWhen:["third done"],covers:[2]}]' <<<"$SPLIT2")
  splitpriority true "$answer" full
  jq -e --argjson p "$parts" '.now == [6] + $p[:2] and .order[0] == $p[2] and .nowAt[($p[0]|tostring)] == .nowAsked' "$ST/control.json" >/dev/null || fail "now overflow misplaced $parts"
}

# A split part used to jump ahead of an earlier Start now issue.
t_splitnowfifo() {
  local parts
  splitpriority false "$SPLIT2" full
  fx_in 'issues=$(cat "$STUB/issues.json")
    locked pick "" "" "$issues" && locked pick "" "" "$issues"'
  [ "$RC" = 0 ] && jq -se --argjson p "$parts" \
    '[.[] | select(.step == "picked" and .now) | (.entry // .issue)] == [7,6,$p[0]]' "$ST/cards.jsonl" >/dev/null \
    || fail "expected #6 before split part $parts: $(cat "$T/$CASE/run.out")"
}

# Without now, card parts used to lose the parent's pin.
t_splitcardorder() {
  local parts
  splitpriority false "$SPLIT2" order
  jq -e --argjson p "$parts" '.now == [] and .order == $p + [6]' "$ST/control.json" >/dev/null || fail "lost #7's place for $parts"
}

# A hold during filing must reach even the first part, and release with the umbrella.
t_splitnowheld() {
  local parts
  splitpriority false "$SPLIT2" hold
  jq -e '.now == []' "$ST/control.json" >/dev/null && jq -e 'all(.cards[]; .held and .filedheld)' "$ST/testactions/cards.json" >/dev/null || fail "parent hold missed $parts"
}

splitnowstop() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  fx_in 'record c6 7 picked ok "{\"now\":true}"'
  stopline
  jq -e '.now == [100101]' "$ST/control.json" >/dev/null || fail "the first placement lost now"
}

# After a stop at the split line, a hold before recovery must cancel the first placement.
t_splitnowresume() {
  splitnowstop
  loop control hold 7 >/dev/null || fail "could not hold #7 during recovery"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && jq -e '.now == [] and .nowAt == {} and (.held | contains([7,100101,100102]))' "$ST/control.json" >/dev/null \
    || fail "recovery left a held issue in now: $(cat "$T/$CASE/run.out")"
}

splitnowretry() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  fx_in 'record c6 7 picked ok'
  stopfiling
  loop control now 7 >/dev/null || fail "could not start #7 now after restart"
}
splitnowpick() {
  fx_in "${1:-}"'
    read -r c n _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && [ "$n" = 7 ] || exit 8
    splitcheck "$c" 7'
}
splitnowfinish() {
  splitnowpick
  [ "$RC" = 1 ] && [ "$(st 'select(.step == "split") | .split.resumed')" = c6 ] \
    && jq -e '.now == [100101] and .order == [100102]' "$ST/control.json" >/dev/null \
    || fail "the new pick lost now on resuming c6 (exit $RC): $(cat "$T/$CASE/run.out") $(st '[.card,.step,.reason,.split.resumed] | @json') $(jq -c '{now,order}' "$ST/control.json")"
}

# A normal plan lost the owner's now request when a new card finished filing it.
t_splitnowrepick() {
  splitnowretry
  splitnowfinish
}

# A second stop lost now when only the middle pick was marked.
t_splitnowmiddle() {
  splitnowretry
  splitnowpick 'parent=$BASHPID; splitfile() { kill -9 "$parent"; }'
  [ "$RC" = 137 ] || fail "marked retry did not stop before placement: $(cat "$T/$CASE/run.out")"
  restart "$(st 'select(.step == "picked" and .now == true) | .card')"
  splitnowfinish
}

# A completed issue must give its slot to its successor when the original pick is in retried.
t_splitnowdone() {
  splitnowstop
  echo 100101 >> "$STUB/closed"
  echo 100101 >> "$STUB/completed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && jq -e '.now == [100102] and .order == []' "$ST/control.json" >/dev/null \
    || fail "recovery did not start the unblocked part: $(cat "$T/$CASE/run.out")"
}

# Bug caught: even with splitting off, each issue read both full histories to find an unfinished plan.
t_splitoffhistory() {
  setup '[]'
  fx_in 'eval "real_$(declare -f stdb)"
    stdb() {
      case "$*" in "ask lines cards"|"ask lines retried") echo "$*" >> "$STUB/scans" ;; esac
      real_stdb "$@"
    }
    CARDCTL="{\"rules\":{\"split\":\"off\"}}" splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ ! -s "$STUB/scans" ] \
    || fail "splitcheck c7-7 7 with splitting off exited $RC or read full histories: $(cat "$STUB/scans" 2>/dev/null)"
}

# Off withdrew the first slice but On reused the stopped plan without asking the judge again.
t_splitoffretry() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in "CARDCTL='{\"rules\":{\"split\":\"off\"}}' splitcheck c7-7 7"
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] && grep -q 100101 "$STUB/closed" \
    || fail "Off did not withdraw #100101 and build whole: $(cat "$T/$CASE/run.out")"
  echo '{"verdict":"keep","why":"one change"}' > "$STUB/answer"
  fx_in 'splitcheck c8-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] && [ "$(jq -s length "$STUB/filed")" = 1 ] \
    || fail "On reused the withdrawn plan for #7: $(cat "$T/$CASE/run.out")"
}

# A follow-up label also withdrew the slices without ending the plan.
t_splitfollowend() {
  slices on "$SPLIT2" "[$(big 7 later)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'FOLLOWUP=later splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "split") | .split.resumed')" = c6 ] \
    || fail "excluding #7 as a follow-up left c6's plan open: $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; c7-7 takes up its plan, files #100102, writes its split line and is killed
# as it holds #7. The next loop takes it up (revive()) and is killed as it blocks c7-7; the loop after it takes c7-7 up
# again. Then both slices land. Bugs caught (review of the split retry): revive() gave #7 back unheld, and the next pick
# built it whole beside its slices; it held #7 after c7-7's blocked line, so a stop between left #7 unheld, as the
# next revive() skips a blocked card; and it gave #7 back held, `retry` moved the split line to the retried records,
# and umbrellas() never closed #7 or released it after its slices landed.
t_splitreviveheld() {
  local n
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; eval "c7_$(declare -f locked)"
    locked() { [ "$1 $2" != "control hold" ] || { kill -9 "$(cat "$STUB/cardpid")"; exit 1; }; c7_locked "$@"; }; splitcheck c7-7 7'
  [ "$RC" = 137 ] && [ "$(st 'select(.step == "split") | .card')" = c7-7 ] && [ "$(jq -c '.held // []' "$ST/control.json")" = '[]' ] \
    || fail "c7-7 was not killed after its split line and before it held #7 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'me=$BASHPID; block() { kill -9 "$me"; }; revive ""'
  [ "$RC" = 137 ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] && [ -z "$(st 'select(.card == "c7-7" and .step == "blocked") | .card')" ] \
    || fail "revive \"\", killed as it blocked c7-7, had not held #7 first (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'revive ""'
  [ "$RC" = 0 ] && grep -qF 'card c7-7 had an open record and its process was gone after it split issue #7; it is blocked, and #7 stays held' "$T/$CASE/run.out" \
    && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] && [ "$(st 'select(.card == "c7-7") | .step' | tail -1)" = blocked ] \
    && [ "$(st 'select(.step == "split") | .card')" = c7-7 ] && [ -z "$(jq -c 'select(.card == "c7-7")' "$ST/retried.jsonl" 2>/dev/null)" ] \
    || fail "revive \"\" after c7-7's stop before the hold did not block c7-7 and keep #7 held with its split line (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  for n in $(st 'select(.step == "split") | .split.filed[]'); do landed "$n" >> "$ST/cards.jsonl"; done
  fx_in "umbrellas '[{\"number\":7}]'"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas '[{\"number\":7}]' did not close and release #7 once the slices c7-7 filed landed (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; c7-7 takes up its plan and files #100102, and its split line cannot be
# synced to disk (only that line fails: the stdb stub below). A power cut cannot be made here: the case asks that the
# line is on disk before #7 is held. Bug caught (review of the split retry): the split line was appended with no sync
# before the hold, so a power cut could lose it and keep the hold, and with no split line umbrellas() never closed #7.
# c7-7 ends (1) and holds nothing.
t_splitrevivelinesync() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { local l; [ "$1 $2 ${3:-}" = "append cards sync" ] || { real_stdb "$@"; return; }; l=$(cat)
    case $l in *\"step\":\"split\"*) printf "%s\n" "$l" | real_stdb append cards; return 3 ;; *) printf "%s\n" "$l" | real_stdb "$@" ;; esac; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && grep -q 'conveyor: cannot record c7-7 split' "$T/$CASE/run.out" && [ "$(jq -c '.held // []' "$ST/control.json")" = '[]' ] \
    || fail "splitcheck c7-7 7, with its split line not synced, held #7 or did not end (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# The records of card c7-7: it split #7, filed #100101 and #100102, wrote its split line, and its process is gone.
splitgone() {
  setup "[$(big 7)]"
  { landed 7 | jq -c '.card = "c7-7" | .step = "start" | .of = "split" | .pid = 999999 | .started = "Thu Jan  1 00:00:00 2026"'
    landed 7 | jq -c '.card = "c7-7" | .step = "split" | .result = "split"
      | .split = {verdict: "split", why: "", hash: "h", mode: "on", size: {areas: 1, chars: 1, doneWhen: 3, files: 1}, filed: [100101, 100102]}'; } > "$ST/cards.jsonl"
}

# Bug caught (review of #2605's follow-up): revive()'s hold of #7, the umbrella of c7-7's split, which the owner released
# with the sum of its body, took that released entry out, so the slices of #7 lost the text of the yes (relbody(),
# lib/pick.sh) and, once a later pick removed the kept body, read the text edited after it. The hold keeps the entry.
t_splitreviverelkept() {
  splitgone
  jq -c '.released["7"] = {at: "2026-11-01T00:00:00Z", sum: ("a" * 64)}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" \
    || fail "the released entry of #7 could not be written"
  fx_in 'revive ""'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held, .released["7"].sum == ("a" * 64)]' "$ST/control.json")" = '[[7],true]' ] \
    || fail "revive \"\" of c7-7, which split #7 released with a sum, did not hold #7 with its released entry kept (exit $RC): $(jq -c '[.held, .released]' "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Bug caught: the owner's `control hold 7` of #7, the umbrella c7-7's split holds, took its released entry out, so a
# retried slice of #7 later read the text edited after the yes. That hold keeps #7's entry; #8 in the same command, no
# umbrella, is held and loses its own.
t_splitholdownerrel() {
  splitgone
  jq -c '.released = {"7": {at: "2026-11-01T00:00:00Z", sum: ("a" * 64)}, "8": "2026-11-01T00:00:00Z"}' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the released entries of #7 and #8 could not be written"
  fx_in 'revive "" && control hold 7 >/dev/null && cp "$ST/control.json" "$STUB/one.json" && control hold 7 8 >/dev/null'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held, .released["7"].sum == ("a" * 64)]' "$STUB/one.json")" = '[[7],true]' ] \
    && [ "$(jq -c '[.held, (.released | keys), .released["7"].sum == ("a" * 64)]' "$ST/control.json")" = '[[7,8],["7"],true]' ] \
    || fail "control hold 7, then control hold 7 8, with #7 the umbrella of c7-7's split, did not keep #7's released entry or did not hold #8 (exit $RC): $(jq -c '[.held, .released]' "$STUB/one.json" "$ST/control.json" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Card c7-7 recorded its split line, slices filed, and its process is gone; revive() cannot hold #7, and the owner then
# presses Retry on c7-7 (retry 7). Bug caught (review of the split retry): a hold that failed was not read, and #7 went
# back to the pick unheld, built whole beside its slices. c7-7 is blocked, #7 is not given back, and the line names the
# failure and the hold to make. Bug caught (review of the split's revive): retry gave back #7, unheld too, with its
# split line moved out; it is refused (2).
t_splitreviveholdfails() {
  splitgone
  fx_in 'eval "real_$(declare -f locked)"; locked() { [ "$1 $2" != "control hold" ] || { echo "control.json is read-only" >&2; return 1; }; real_locked "$@"; }; revive "" && retry 7'
  [ "$RC" = 2 ] && grep -qF '#7 could not be held (control.json is read-only). Hold it with `conveyor.sh control hold 7`, and do not retry it' "$T/$CASE/run.out" \
    && grep -qF 'conveyor: #7 is the umbrella of the split of card c7-7' "$T/$CASE/run.out" \
    && [ "$(st 'select(.card == "c7-7") | .step' | tail -1)" = blocked ] && [ -z "$(jq -c 'select(.card == "c7-7")' "$ST/retried.jsonl" 2>/dev/null)" ] \
    || fail "revive \"\" then retry 7 of c7-7, which split #7, with control hold 7 failing, gave #7 back or did not name the failure (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Card c7-7 recorded its split line, slices filed, and its process is gone; #7 is not held. The loop holds #7 (a new
# write of control.json) and blocks c7-7 (revive()). Bug caught (review of the split's revive): the hold's rename was not
# synced before the blocked line was appended, so a second power cut could keep that line and lose the hold, and the
# next revive() skips a blocked card: #7 stayed blocked and unheld. control.json is synced, with #7 in it, before any
# blocked line is appended.
t_splitrevivenewhold() {
  splitgone
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { local l
      if [ "$1" = sync ]; then printf "sync %s\n" "$(jq -c .held "$2")" >> "$STUB/order"
      elif [ "$1 $2" = "append cards" ]; then l=$(cat); jq -r "\"append \" + .step" <<<"$l" >> "$STUB/order"; printf "%s\n" "$l" | real_stdb "$@"; return; fi
      real_stdb "$@"; }
    revive ""'
  [ "$RC" = 0 ] && [ "$(grep -m1 -E '^(sync|append blocked)' "$STUB/order" 2>/dev/null)" = 'sync [7]' ] && grep -qx 'append blocked' "$STUB/order" \
    && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    || fail "revive \"\" of c7-7, which split #7 with #7 not held, appended its blocked line before the hold of #7 was synced (exit $RC): $(cat "$STUB/order" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# Card c7-7 recorded its split line, slices filed, and its process is gone; #7 is held already, by a write that may not
# be on disk. The loop holds #7 again and blocks c7-7 (revive()), and the owner presses Retry on c7-7 (retry 7, as the
# Board's Retry runs it). Bugs caught (review of the split's revive): retry moved the split line to the retried file,
# so umbrellas() never closed #7 once its slices landed; and revive()'s hold of an issue held already was not synced, so
# a power cut could lose it. The hold is synced (state.py sync of control.json, with #7 in it), retry 7 is refused (2)
# with the split line kept, and umbrellas() closes and releases #7 once its slices land.
t_splitreviveretry() {
  splitgone; jq -c '.held = [7]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { [ "$1" != sync ] || printf "%s\t%s\n" "$2" "$(jq -c .held "$2")" >> "$STUB/synced"; real_stdb "$@"; }
    revive "" && retry 7'
  [ "$RC" = 2 ] && grep -qF 'it is blocked, and #7 stays held as the umbrella' "$T/$CASE/run.out" && grep -qF 'conveyor: #7 is the umbrella of the split of card c7-7' "$T/$CASE/run.out" \
    && [ "$(cat "$STUB/synced" 2>/dev/null)" = "$ST/control.json"$'\t[7]' ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    && [ "$(st 'select(.step == "split") | .card')" = c7-7 ] && [ -z "$(jq -c 'select(.card == "c7-7")' "$ST/retried.jsonl" 2>/dev/null)" ] \
    || fail "revive \"\" then retry 7 of c7-7, which split #7, did not sync the hold or did not refuse the retry with the split line kept (exit $RC): $(cat "$STUB/synced" 2>/dev/null) $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  landed 100101 >> "$ST/cards.jsonl"; landed 100102 >> "$ST/cards.jsonl"
  fx_in "umbrellas '[{\"number\":7}]'"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas '[{\"number\":7}]' did not close and release #7 once its slices landed, after retry 7 was refused (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# Card c7-7 splits #7, files both slices and holds #7, and the owner's Queue of #7 (control release 7, as the Board
# sends it) gets the lock just after that hold. Bug caught (review of the split's revive): the hold came before the
# split line, so the Queue found no split line and released #7, and a restart before attachparts() left it free to
# build beside its slices. The split line is there first: the Queue is refused (2), and #7 stays held.
# Private Done-when text must reach the issues and comment without appearing in jq or gh arguments.
t_splitholdqueue() {
  slices on "$SPLIT2" "[$(big 7 | jq -c '.body |= sub("- third"; "- third tok-d9")')]"; argjq
  tune '.labels.areaPaths = {paths: {"src/": "area:engine"}, other: "area:other"}'
  fx_in 'timeout() {
      if [[ " $* " == *" gh "* ]]; then echo "$*" >> "$T/$CASE/args"; PATH=${PATH#*:} command timeout "$@"
      else command timeout "$@"; fi
    }
    eval "c7_$(declare -f locked)"; locked() { c7_locked "$@" || return; [ "$1 $2" != "control hold" ] || {
      CONVEYOR_RELEASEBY="" c7_locked control release 7 >/dev/null 2> "$STUB/queue.err"; echo $? > "$STUB/queue.rc"; }; }; PATH='"$(printf %q "$T/$CASE/bin")"':$PATH; splitcheck c7-7 7'
  [ -s "$T/$CASE/args" ] && ! grep -qF 'third tok-d9' "$T/$CASE/args" && grep -qF -- '- D3 (third tok-d9): #' "$STUB/comments" \
    || fail "splitcheck leaked a Done-when item in jq or gh arguments or omitted D3 from the comment"
  [ "$RC" = 1 ] && [ "$(cat "$STUB/queue.rc" 2>/dev/null)" = 2 ] && grep -qF 'conveyor: #7 is the umbrella of the split of card c7-7' "$STUB/queue.err" \
    && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] \
    || fail "splitcheck c7-7 7, with control release 7 run just after its hold, let the release clear #7 (exit $RC, release exit $(cat "$STUB/queue.rc" 2>/dev/null)): $(cat "$STUB/queue.err" 2>/dev/null) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Card c7-7 splits #7 and files both slices, and control.json cannot be synced to disk (state.py sync fails, 3). A power
# cut cannot be made here: the case asks that the hold is synced, with #7 in the file, before the hold returns. Bug
# caught (review of the split's revive): ctlput() wrote the hold with no sync, so a power cut could keep the synced split
# line and lose the hold, and revive() then gave #7 back to build whole. The card names the failed sync. state.py sync
# of a path that is not a file fails (1).
t_splitholdsync() {
  slices on "$SPLIT2" "[$(big 7)]"
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { [ "$1" = sync ] || { real_stdb "$@"; return; }; printf "%s\t%s\n" "$2" "$(jq -c .held "$2")" >> "$STUB/synced"; return 3; }
    splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(cat "$STUB/synced" 2>/dev/null)" = "$ST/control.json"$'\t[7]' ] \
    && grep -qF "conveyor: card c7-7: #7 was split, and could not be held: conveyor: $ST/control.json could not be synced to disk" "$T/$CASE/run.out" \
    || fail "splitcheck c7-7 7, with control.json's sync failing, did not sync the hold or did not name the failure (exit $RC): $(cat "$STUB/synced" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  PYTHONPATH="$SRC" python3 -S -m pylib.state "$ST" sync "$ST/none.json" 2> "$STUB/sync.err"; RC=$?
  [ "$RC" = 1 ] && grep -qF "$ST/none.json is not a regular file" "$STUB/sync.err" || fail "state.py $ST sync $ST/none.json did not fail (1) for a missing file (exit $RC): $(cat "$STUB/sync.err")"
}

# Bug caught: with no earlier plan, the split check read the issue from GitHub (`gh issue view`, splitread()) before
# its start line named the card's process (splitpid()), so `shut 7` in that request found no pid and changed nothing.
# Each `gh issue view` here notes whether c7-7's start line with a pid is already on record.
t_splitpidread() {
  slices on '{"verdict":"keep","why":"one change"}' "[$(big 7)]"
  fx_in 'gh() { [ "$1 $2" != "issue view" ] || { stdb ask card c7-7 | jq -se '"'"'any(.[]; .card == "c7-7" and .step == "start" and .of == "split" and (.pid | type) == "number")'"'"' >> "$STUB/pidseen"; }
      command gh "$@"; }; splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ -s "$STUB/pidseen" ] && [ "$(sort -u "$STUB/pidseen")" = true ] \
    || fail "splitcheck c7-7 7 asked GitHub for #7 before its start line named its process (exit $RC): $(cat "$STUB/pidseen" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# Bug caught: the warning for an umbrella whose slice landed off main said each slice has a landed line, though slice
# c2-71 only has a closed line (ALREADY-DONE). Slice c2-72 landed as a commit that main does not hold.
t_splitunlandedsay() {
  local off
  setup "[$(issue 7 2026-01-01)]"
  off=$(git -C "$R" commit-tree "$(git -C "$R" rev-parse "HEAD^{tree}")" -m off) || fail "the off-main commit could not be made"
  fx_in 'append "$(line c1-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"c2-71\",\"c2-72\"],\"filed\":[]}}")"
    append "$(line c2-71 0 closed ok "{\"reason\":\"ALREADY-DONE: main does it\"}")"
    append "$(line c2-72 0 landed ok "{\"sha\":\"'"$off"'\",\"product\":false}")"; umbrellas "[{\"number\":7}]"'
  [ ! -e "$STUB/closed" ] && grep -qF "conveyor: #7 is not closed: each of its slices landed or was closed as done, but the landed commit of c2-72 is not on main (" "$T/$CASE/run.out" \
    || fail "umbrellas with c2-71 ALREADY-DONE and c2-72 landed off main closed #7 or did not say so rightly (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}
