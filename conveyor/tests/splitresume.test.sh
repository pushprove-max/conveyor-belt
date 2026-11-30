#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The limit is the whole file's in a card's test step (lib/fileeach.sh), and each of its cases waits there for a test
# The limit is the whole file's in a card's test step (lib/fileeach.sh), and each of its 23 cases waits there for a test
# slot of its own. Their own times added up to 154 s (119 s of CPU) on a busy machine, so on a busy step the waits for
# slots took the file past 120 s (times the load factor: 126 s once) with no case failed: all 3 flaky sightings were
# that time-out (#1826).
# Engine cases: a split before the build whose card stopped after it filed slices and before its split line was
# recorded (splitplan(), splitmade(), splitend(), lib/slices.sh). What must stay true: each slice of the split is filed
# once; while the rule is On and the issue's text is the plan's, none that the earlier card filed is closed or taken out
# of the queue (the loop can have picked it already), and the next card of the issue files only the slices that are
# missing (a slice kept waits on one filed in place of a slice it depends on) and records the split; with the rule
# Shadow or Off, or the issue edited, made a follow-up or not read, the next card files none of the plan's slices, gives the issue back their place
# in the order, withdraws those filed, and checks the issue anew (Off: builds it whole). Slices that cannot be read, or
# one that may stay in the queue, block the card: the issue is never built whole beside them. The earlier card is
# stopped inside its own splitcheck() at the point named in each case, as a restart would stop it, and the next loop
# takes up its gone process (revive(), lib/run.sh): its `retry` moves the card's lines, the plan's too, to the retried
# records before the next card runs. The fixtures (slices, big, SPLIT2, nicards) are those of slices.test.sh and
# testcards.test.sh, editfiled and listbylabel slicesgrownedit.test.sh's: the runner sources every case file into one shell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The next loop takes up card c6, its process gone, as run() does: revive() blocks it and gives #7 back (retry), and
# the plan c6 left is in the retried records alone. c6 has no worktree line, as card() calls splitcheck() before
# cardopen() writes one: revive() finds it by the pid on its split check's start line. Bugs caught: revive() read the
# pid from a worktree line only, so a card stopped in its split was never taken up; and a splitplan() that read the
# active records only did not see c6's plan after a real restart, so the next card filed its slices again.
# With a card (c7-7: a card that files the plan's missing slices, whose own start lines hold no plan), its lines moved.
restart() { # [<card>, c6 when none]
  local c=${1:-c6}
  fx_in 'revive ""'
  grep -qF "card $c had an open record and its process was gone" "$T/$CASE/run.out" || fail "revive did not take up card $c, its process gone (exit $RC): $(cat "$T/$CASE/run.out")"
  [ -z "$(st 'select(.card == "'"$c"'") | .step')" ] && [ "$(jq -c 'select(.card == "c6" and .step == "start" and .plan != null) | .issue' "$ST/retried.jsonl")" = 7 ] \
    || fail "$c's lines, or c6's plan, did not move to the retried records: $(cat "$ST/cards.jsonl") $(cat "$ST/retried.jsonl" 2>&1)"
}
splitline() { st 'select(.step == "split" and .card == "c7-7") | [.split.filed, .split.cards, .split.resumed] | @json'; }
# The card whose process is in $STUB/cardpid is killed once, as gh files an issue while $STUB/filed holds <n>.
killatfile() { # <n>
  # stub: the card's process and the subshells it runs gh in are killed as gh files the issue, as a restart would;
  # only the processes from gh up to the card's are killed, and none when the card's is not among them.
  printf '%s\n' '[ "$(cat "$STUB/filed" 2>/dev/null | wc -l | tr -d " ")" = '"$1"' ] && [ ! -e "$STUB/killed" ] && { touch "$STUB/killed"; c=$(cat "$STUB/cardpid"); p=$PPID; k=()
    while [ "${p:-1}" -gt 1 ] && [ "$p" != "$c" ]; do k+=("$p"); p=$(ps -o ppid= -p "$p" | tr -d " "); done; [ "$p" != "$c" ] || kill -9 "${k[@]}" "$c"; exit 1; } || :' > "$STUB/create-cmd"
}
# Card c6 splits #7 and is killed as gh files its second slice: #100101 is filed and nothing else.
stopfiling() {
  killatfile 1
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; splitcheck c6 7'
  [ -e "$STUB/killed" ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101]' ] || fail "card c6 was not stopped after its first slice (exit $RC): $(cat "$STUB/filed" 2>/dev/null)"
  restart
}
# Card c6 splits #7 and is killed as it writes its split line, after every slice is filed and placed.
stopline() {
  fx_in 'eval "c6_$(declare -f record)"; record() { [ "$3" != split ] || kill -9 "$BASHPID"; c6_record "$@"; }; splitcheck c6 7'
  [ "$RC" = 137 ] && [ -z "$(st 'select(.step == "split") | .card')" ] || fail "card c6 was not stopped at its split line (exit $RC): $(cat "$T/$CASE/run.out")"
  restart
}

# Card c6 splits #7, pinned first in the pick order, and is killed as it files its second slice. Card c7-7 then checks
# #7. Bug caught: c6 left no split line for the hash check, so c7-7 asked the judge again and filed both slices again,
# and #7 had two open sets of them. c7-7 files only slice 2 (#100102, depending on #100101; slice 1 depends on none),
# closes nothing, puts both slices in #7's place in the order and records the split as c6's, resumed.
t_splitresume() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  loop control order 7 > /dev/null || fail "the order 7 could not be set"
  stopfiling
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ ! -e "$STUB/closed" ] && [ "$(judged)" = 1 ] || fail "splitcheck c7-7 7 asked the judge again or closed c6's slice (exit $RC, judged $(judged)): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map([.number, (.body | test("Conveyor card c6 split #7")), (.body | test("Depends on: #100101"))])' "$STUB/filed")" = '[[100101,true,false],[100102,true,true]]' ] \
    || fail "splitcheck c7-7 7 did not file only slice 2, on c6's plan and after #100101: $(cat "$STUB/filed")"
  [ "$(splitline)" = '[[100101,100102],null,"c6"]' ] || fail "c7-7's split line does not name c6's slices and the plan it finished: $(cat "$ST/cards.jsonl")"
  [ "$(jq -c .order "$ST/control.json")" = '[100101,100102]' ] || fail "#7's place in the order did not go to its slices: $(cat "$ST/control.json")"
  recok "$ST/cards.jsonl" "a split that finished an earlier card's plan"
}

# The same with card c6 stopped after splitplace() put its slices #100101 and #100102 in #7's place in the order, before
# its split line. Bug caught: the next card withdrew them and filed new slices, and #7 was no longer in the order to give
# them its place, so the owner's order was lost. c7-7 files nothing, closes nothing and leaves the order as it is.
t_splitresumeplaced() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  loop control order 7 > /dev/null || fail "the order 7 could not be set"
  stopline
  [ "$(jq -c .order "$ST/control.json")" = '[100101,100102]' ] || fail "card c6's slices did not take #7's place: $(cat "$ST/control.json")"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ ! -e "$STUB/closed" ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 2 ] && [ "$(judged)" = 1 ] \
    || fail "splitcheck c7-7 7 filed, closed or judged again (exit $RC, judged $(judged)): $(cat "$STUB/closed" 2>/dev/null) $(cat "$STUB/filed") $(cat "$T/$CASE/run.out")"
  [ "$(splitline)" = '[[100101,100102],null,"c6"]' ] || fail "c7-7's split line does not name c6's slices: $(cat "$ST/cards.jsonl")"
  [ "$(jq -c .order "$ST/control.json")" = '[100101,100102]' ] || fail "the order changed: $(cat "$ST/control.json")"
}

# The same with the slices as cards with no GitHub issue (rules.splitissues off: splitcards()). Card c6 made both and
# stopped at its split line; the loop then picked the first. Bug caught: the next card took c6's cards out of the queue
# (a picked one too) and made two more, so the parts were built twice. c7-7 makes none, keeps both in the queue,
# picked or not, and records them as the split's cards.
t_splitresumecards() {
  local old
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off > /dev/null || fail "control rules splitissues=off failed"
  stopline
  old=$(jq -c '[.cards[].id]' "$(nicards)")
  [ "$(jq length <<<"$old")" = 2 ] || fail "card c6 did not make two parts: $(cat "$(nicards)")"
  jq -c '.cards[0].card = "c-picked"' "$(nicards)" > "$STUB/n.new" && mv "$STUB/n.new" "$(nicards)" || fail "the first part could not be marked picked"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(jq -c '[.cards[].id]' "$(nicards)")" = "$old" ] && [ "$(judged)" = 1 ] \
    || fail "splitcheck c7-7 7 with splitissues off changed c6's parts $old in the queue or judged again (exit $RC): $(cat "$(nicards)") $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "split" and .card == "c7-7") | [.split.cards, .split.resumed] | @json')" = "[$old,\"c6\"]" ] \
    || fail "c7-7's split line does not name c6's parts $old and the plan it finished: $(cat "$ST/cards.jsonl")"
  # Bug it catches: the split line kept no labels of the parts (partrestore() put a part of a closed #7 back with none),
  # or kept them in a shape the record check refuses, which set the split line aside.
  [ "$(st 'select(.step == "split" and .card == "c7-7") | .split.labels | @json')" = "$(jq -c '[.cards[] | {(.id): .labels}] | add' "$(nicards)")" ] \
    || fail "c7-7's split line does not keep each part's labels: $(st 'select(.step == "split") | .split.labels') $(cat "$(nicards)")"
  recok "$ST/cards.jsonl" "a split whose parts are cards with no GitHub issue"
}

# The same, and c6's first part landed and then had 200 newer picked cards after it before another card was queued.
# Bug caught: the queue's trim (tcput(), lib/testaction.sh) dropped the landed part, the only place splitmade() finds
# it, so c7-7 made it again and the part was built twice. The trim keeps both parts, and c7-7 makes none.
t_splitresumecardstrim() {
  local old
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off > /dev/null || fail "control rules splitissues=off failed"
  stopline
  old=$(jq -c '[.cards[].id]' "$(nicards)")
  [ "$(jq length <<<"$old")" = 2 ] || fail "card c6 did not make two parts: $(cat "$(nicards)")"
  jq -c '.cards[0].card = "c-part1" | .cards += [range(1; 201) | {file: "d.test.sh", title: "t", body: "b", time: "2026-11-01T00:00:00Z", card: "c\(.)"}]' "$(nicards)" > "$STUB/n.new" \
    && mv "$STUB/n.new" "$(nicards)" || fail "the first part could not be marked picked"
  fx_in 'append "$(line c-part1 0 landed ok)" && tcadd "" "Another card" "Its body." ""'
  [ "$RC" = 0 ] && [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id]' "$(nicards)")" = "$old" ] \
    || fail "tcadd after c6's first part c-part1 landed, with 200 newer picked cards, did not keep both parts $old (exit $RC): $(jq -c '[.cards[] | [.id, .card, .label]] | .[:3]' "$(nicards)") $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c7-7 7'
  [ "$(jq -c '[.cards[] | select(.label == "Split part of #7") | .id]' "$(nicards)")" = "$old" ] \
    || fail "splitcheck c7-7 7, with c6's first part landed and past the newest 200, made a part again (exit $RC): $(jq -c '[.cards[] | select(.label != null) | [.id, .card, .label]]' "$(nicards)") $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice with the rule On; the owner then sets Split large issues to Shadow. Bug caught
# (review E6): c7-7 finished c6's plan as if the rule were On and filed slice 2, though Shadow builds the issue as one
# card. c7-7 files nothing, withdraws #100101, asks the judge, records a shadow split that ends c6's plan, and goes on (0).
t_splitresumeshadow() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  loop control rules split=shadow > /dev/null || fail "control rules split=shadow failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(judged)" = 2 ] \
    || fail "splitcheck c7-7 7 under Shadow filed a slice, did not withdraw #100101 or did not check #7 anew (exit $RC, judged $(judged)): $(cat "$STUB/filed") $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "split" and .card == "c7-7") | [.result, .split.mode, .split.filed, .split.resumed, (.split.why | test("#100101 are withdrawn"))] | @json')" = '["split","shadow",null,"c6",true]' ] \
    || fail "c7-7's split line is not a shadow split that ends c6's plan and names #100101: $(cat "$ST/cards.jsonl")"
  recok "$ST/cards.jsonl" "a shadow split that ended an earlier card's plan"
}

# Card c6 is killed after its first slice (#100101: D1 and D2); the owner then swaps D1 and D3 of #7. Bug caught
# (review E7): c7-7 kept c6's slices and item numbers and read the new items' text, so the umbrella said slice 1
# covers "third". c7-7 withdraws #100101, asks the judge on the new text, files its slices #100102 and #100103, and the
# comment and slice bodies give each item its own text.
t_splitresumeedited() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  jq -c 'map(if .number == 7 then .body = "Change src/app.sh.\n\nDone when:\n- third\n- second\n- first" else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#7 could not be edited"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(judged)" = 2 ] \
    || fail "splitcheck c7-7 7 on the edited #7 did not withdraw #100101 or did not ask the judge again (exit $RC, judged $(judged)): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  [ "$(jq -sc 'map([.number, (.body | test("Conveyor card c7-7 split #7") and test("- D1: third\n- D2: second"))]) | .[1:]' "$STUB/filed")" = '[[100102,true],[100103,false]]' ] \
    || fail "c7-7 did not file new slices for the edited items: $(cat "$STUB/filed")"
  grep -qF 'D1 (third): #100102' "$STUB/comments" && grep -qF 'D3 (first): #100103' "$STUB/comments" \
    || fail "the umbrella comment does not give the edited items to the new slices: $(cat "$STUB/comments" 2>/dev/null)"
  [ "$(splitline)" = '[[100102,100103],null,"c6"]' ] || fail "c7-7's split line does not end c6's plan with the new slices: $(cat "$ST/cards.jsonl")"
}

# Card c6 files slice 1 of #7; GitHub saves slice 2 as #100102 but its answer is lost, so c6 withdraws #100101 and
# #100102 (closed as not planned; a failed create no open issue shows blocks the card instead) and is killed as it
# writes its split line. Bug caught: c7-7 took the closed #100101 for slice 1 and filed slice 2 alone, so the umbrella
# could close once slice 2 landed, with slice 1's work never built. c7-7 files both slices anew.
t_splitresumewithdrawn() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  # stub: GitHub saves the second slice once, as c6 files it, and gh fails with no URL.
  printf '%s\n' '[ -e "$STUB/refused" ] || [ "$(cat "$STUB/filed" 2>/dev/null | wc -l | tr -d " ")" != 1 ] || { touch "$STUB/refused"; "$0" issue create "$@" > /dev/null; exit 1; }' > "$STUB/create-cmd"
  stopline
  [ "$(sort "$STUB/closed" 2>/dev/null | tr '\n' ' ')" = '100101 100102 ' ] || fail "card c6 did not withdraw #100101 and the saved #100102 when slice 2's answer was lost: $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100104],null,"c6"]' ] \
    || fail "splitcheck c7-7 7 did not file both slices anew in place of the withdrawn #100101 (exit $RC): $(jq -sc 'map(.number)' "$STUB/filed") $(cat "$ST/cards.jsonl")"
}

# Card c6 is killed after its first slice; then GitHub's list of follow-ups fails. Bug caught: c7-7 built #7 whole,
# and its split line ended c6's plan, while #100101 stayed in the queue to build part of #7 again. c7-7 is blocked,
# files and closes nothing, and writes no split line, so the next card reads the plan again.
t_splitresumeunread() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  echo '[ "$4" != all ] || exit 1' > "$STUB/list-cmd"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'start blocked ' ] && [ ! -e "$STUB/closed" ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] \
    || fail "splitcheck c7-7 7, with c6's slices unread, did not block with no split line, or filed or closed a slice (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -q 'card c6 planned a split of #7 and stopped before it was recorded, and the issues could not be read' \
    || fail "c7-7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# Card c6 is killed after its first slice, and its plan moves to the retried records; then those records cannot be read
# (olds() fails, as a failed read of the state store does). Bug caught: splitplan() failed and splitcheck() returned 0,
# so c7-7 built #7 whole while #100101 stayed in the queue to build part of it again. c7-7 is blocked and files,
# closes and records nothing else.
t_splitresumeplanunread() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'olds() { return 1; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'blocked ' ] && [ ! -e "$STUB/closed" ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] \
    || fail "splitcheck c7-7 7, with the retried records unread, did not block with no split line, or filed or closed a slice (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -q 'split: the records could not be read, so a split that an earlier card planned for #7' \
    || fail "c7-7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# Card c6 is killed after its first slice; then GitHub's list of open issues fails, so c7-7 cannot tell whether a grown
# slice of #7 is open and files no slice. Bug caught: its split line ended c6's plan and left #100101 in the queue
# beside the whole issue. c7-7 withdraws #100101, records why, and goes on to build #7 whole (0).
t_splitresumeopenunread() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  echo '[ "$4" != open ] || exit 1' > "$STUB/list-cmd"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] \
    || fail "splitcheck c7-7 7, with the open issues unread, did not withdraw #100101 and build #7 whole (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "split" and .card == "c7-7") | [.split.filed, .split.resumed, (.split.why | test("could not be read, so no slice is filed.*#100101 are withdrawn"))] | @json')" = '[null,"c6",true]' ] \
    || fail "c7-7's split line does not say #100101 was withdrawn: $(cat "$ST/cards.jsonl")"
}

# Card c6 is killed after its first slice; then #7 gets the follow-up label and the rule is Shadow. Bug caught: the
# label check returned 0 before splitend(), so c7-7 built #7 whole with #100101 open beside it. c7-7 files nothing,
# withdraws #100101, asks no judge and goes on (0).
t_splitresumefollowup() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  loop control rules split=shadow > /dev/null || fail "control rules split=shadow failed"
  fx_in 'jq -c --arg fu "$FOLLOWUP" "map(if .number == 7 then .labels += [{name: \$fu}] else . end)" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json" && splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] && [ "$(judged)" = 1 ] \
    || fail "splitcheck c7-7 7, #7 labelled a follow-up under Shadow, did not withdraw #100101 and go on with no filing or judge call (exit $RC, judged $(judged)): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  grep -qF 'card c7-7: #7 is a follow-up or is not split; card c6 stopped' "$T/$CASE/run.out" || fail "c7-7 did not say #7 is a follow-up and name card c6: $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; then GitHub fails to give #7 itself. Bug caught: the failed read returned 0
# before splitend(), so the card built #7 whole once it read #7 again, with #100101 open beside it. c7-7 is blocked,
# files and closes nothing, and writes no split line, so the next card reads the plan again.
t_splitresumeviewfail() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'gh() { [ "$1 $2 $3" != "issue view 7" ] || return 1; command gh "$@"; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'start blocked ' ] && [ ! -e "$STUB/closed" ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] \
    || fail "splitcheck c7-7 7, with gh issue view 7 failing, did not block with no split line, or filed or closed a slice (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -qF 'card c6 planned a split of #7 and stopped before it was recorded, and #7 could not be read' \
    || fail "c7-7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# Card c6 is killed after its first slice; then 1000 newer follow-ups are filed. Bug caught: the list of follow-ups
# stopped at the newest 1000, #100101 was not among them, and c7-7 filed slice 1 a second time. c7-7 files slice 2 alone.
t_splitresumemany() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  jq -c '. + [range(200000; 201000) | {number: ., title: "other", body: "", labels: [{name: "conveyor-followup"}]}]' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "the newer follow-ups could not be added"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100101,100102],null,"c6"]' ] \
    || fail "splitcheck c7-7 7, behind 1000 newer follow-ups, did not file slice 2 alone (exit $RC): $(jq -sc 'map(.number)' "$STUB/filed") $(cat "$T/$CASE/run.out")"
}

# Card c6 splits #7, first in the pick order, and is killed at its split line, after its slices took #7's place there;
# the owner then edits #7. As c7-7 closes #100102, a Board refresh (adopt()) reads #7 and the newer #100300 open. Bugs
# caught: c7-7 withdrew #100101 and #100102, which kept #7's place, so its new slices could not take it and the
# owner's order for #7 was lost; the place went back only after the closes, and the refresh between them dropped the
# closed slices' pins and the place with them. The new slices #100103 and #100104 stand in that place.
t_splitresumeslot() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  loop control order 7 > /dev/null || fail "the order 7 could not be set"
  stopline
  jq -c 'map(if .number == 7 then .body = "Change src/app.sh.\n\nDone when:\n- third\n- second\n- first" else . end)' "$STUB/issues.json" > "$STUB/i.new" \
    && mv "$STUB/i.new" "$STUB/issues.json" || fail "#7 could not be edited"
  fx_in 'eval "real_$(declare -f gh_write)"; gh_write() { real_gh_write "$@" || return; [ "$1 $2 $3" != "issue close 100102" ] || locked adopt '\''[{"number":7},{"number":100300}]'\''; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100104],null,"c6"]' ] && [ "$(jq -c .order "$ST/control.json")" = '[100103,100104]' ] \
    || fail "the new slices of the edited #7 did not take its place in the order (exit $RC): $(jq -c .order "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; the owner then sets Split large issues to Off. Bug caught: Off returned
# before the plan was read, so #100101 stayed in the queue beside the whole issue. c7-7 withdraws it, writes only the
# start line that names its process (splitpid()), and goes on to build #7 whole (0).
t_splitresumeoff() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(st 'select(.card == "c7-7") | [.step, .of] | @json')" = '["start","split"]' ] && [ "$(judged)" = 1 ] \
    || fail "splitcheck c7-7 7 under Off did not withdraw #100101, or wrote a line or asked the judge (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# The same with the slices as cards with no GitHub issue (rules.splitissues off): c6 made both and was killed at its
# split line. Bug caught: Off left both cards in the queue beside the whole issue. c7-7 takes them out.
t_splitresumeoffcards() {
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off > /dev/null || fail "control rules splitissues=off failed"
  stopline
  [ "$(jq '.cards | length' "$(nicards)")" = 2 ] || fail "card c6 did not make two parts: $(cat "$(nicards)")"
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(jq '.cards | length' "$(nicards)")" = 0 ] \
    || fail "splitcheck c7-7 7 under Off left c6's parts in the queue (exit $RC): $(cat "$(nicards)") $(cat "$T/$CASE/run.out")"
}

# The same, and the loop picked c6's first part before the owner set the rule Off. Bug caught (review of #1684): the
# picked part stayed in the queue (tcdrop() keeps a picked one) while c7-7 built #7 whole. c7-7 takes the other part
# out and is blocked (1), with no split line.
t_splitresumeoffpicked() {
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off > /dev/null || fail "control rules splitissues=off failed"
  stopline
  jq -c '.cards[0].card = "c-picked"' "$(nicards)" > "$STUB/n.new" && mv "$STUB/n.new" "$(nicards)" || fail "the first part could not be marked picked"
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(jq -c '[.cards[].card]' "$(nicards)")" = '["c-picked"]' ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'start blocked ' ] \
    || fail "splitcheck c7-7 7 under Off, with c6's first part picked, did not take the other out and block (exit $RC): $(cat "$(nicards)") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; the owner sets the rule Off, and GitHub refuses to close #100101. Bug caught
# (review of #1684): c7-7 only said so and built #7 whole beside the open #100101. c7-7 is blocked (1), with the reason.
t_splitresumeoffrefused() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100101" ] || return 1; real_gh_write "$@"; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'start blocked ' ] \
    || fail "splitcheck c7-7 7 under Off, with the close of #100101 refused, did not block (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -q 'Conveyor could not confirm that GitHub closed #100101: they may still be open; built whole beside them, #7 could build their work twice' \
    || fail "c7-7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# Card c6 splits #7; GitHub saves slice 2 as #100102 but its answer is lost, so the lookup finds it and #100102 closes,
# then GitHub refuses the close of #100101 that withdraws slice 1: only that failed close can block the card. Bug
# caught (review of #1684): c6 recorded a split not filed and built #7 whole beside the open #100101. c6 is blocked (1)
# with no split line, so the next card reads its plan again.
t_splitresumestuck() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  # stub: GitHub saves the second slice once, as c6 files it, and gh fails with no URL.
  printf '%s\n' '[ -e "$STUB/refused" ] || [ "$(cat "$STUB/filed" 2>/dev/null | wc -l | tr -d " ")" != 1 ] || { touch "$STUB/refused"; "$0" issue create "$@" > /dev/null; exit 1; }' > "$STUB/create-cmd"
  fx_in 'eval "real_$(declare -f gh_write)"; gh_write() { [ "$1 $2 $3" != "issue close 100101" ] || return 1; real_gh_write "$@"; }; splitcheck c6 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.card == "c6") | .step' | tail -n 1)" = blocked ] && [ -z "$(st 'select(.step == "split") | .card')" ] \
    || fail "splitcheck c6 7, with slice 2 and the close of #100101 refused, did not block with no split line (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -q 'could not be filed whole: slice 2 was not filed.*(#100101): they may still be open; built whole beside them' \
    || fail "c6's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 100102 ] || fail "c6 did not find and withdraw the saved #100102, so its block may not come from the refused close of #100101: closed $(cat "$STUB/closed" 2>/dev/null)"
}

# Card c6 is killed after its first slice; the owner takes the follow-up label off #100101 and writes a heading above
# its first line. Bug caught (review of #1684): the list of follow-ups left #100101 out, or its first line no longer
# opened the body, so c7-7 filed slice 1 again. c7-7 files slice 2 alone.
t_splitresumelabel() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  listbylabel
  editfiled 100101 '"## Status\nStill wanted.\n\n" + .' 'map(select(.name != "conveyor-followup"))'
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100101,100102],null,"c6"]' ] && [ ! -e "$STUB/closed" ] \
    || fail "splitcheck c7-7 7, with #100101 edited, did not file slice 2 alone (exit $RC): $(jq -sc 'map(.number)' "$STUB/filed") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Card c6 files #100101 and #100102 (which depends on #100101) and is killed at its split line; the owner closes
# #100101 as not planned. Bug caught (review of #1684): c7-7 filed #100103 in its place and kept #100102, which named
# only the closed #100101, so it could start before #100103 landed. #100102 waits on #100103 too.
t_splitresumereplaced() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100102],null,"c6"]' ] \
    || fail "splitcheck c7-7 7 did not file #100103 in place of the closed #100101 and keep #100102 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/filed")" = 'Depends on: #100101, #100103' ] \
    || fail "#100102, kept, does not wait on #100103, filed in place of the #100101 it depends on: $(jq -r 'select(.number == 100102) | .body' "$STUB/filed")"
}

# The same stop and close, and #100102 is read before #7's next card. Bugs caught: after `retry` moved c6's lines to
# the retried records, nothing held #100102 (its only dependency, #100101, is closed), so it started before c7-7 made
# it wait on #100103; a pick that read the open issues before c7-7's edit and the records after its split line still
# started it; the Board, from the records' summaries (HEALTHLINE), listed it as ready; the hold dropped it from the list
# of all issues, so a run limited to it named a label; an issue that quoted its note in a code block was held too.
# #100102, with a line the owner wrote above its note, is listed with the split as its rule, in the pick's list and the
# Board's alike, until c7-7 records the split and the issues read show it waits on #100103.
t_splitresumeheld() {
  local open stale quote held='"the split of #7 that card c6 stopped filing, until a card of #7 records it or withdraws this slice"'
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  # Each opened by the owner (the stub's have no author, and the pick holds those): only the split's hold keeps one back.
  quote=$(jq -c '{number: 100200, title: "Quotes a slice", body: ("```\n" + .body + "\n```\n> " + .body), labels: []}' <<<"$(sed -n 2p "$STUB/filed")")
  stale=$(jq -sc --argjson q "$quote" 'map(select(.number == 100102) | .body = "Owner note.\n" + .body) + [$q] | map(. + {authorAssociation: "OWNER"})' "$STUB/filed")
  # The pick's records (recs, olds) and the Board's (their HEALTHLINE summaries, as snapshot() gives them: UPREC, UPOLD).
  local rows="upnext '$stale' '' all | jq -c 'map([.number, .rule]) | sort'; recs | jq -cR \"\$HEALTHLINE\" > '$T/$CASE/hrec'; olds | jq -cR \"\$HEALTHLINE\" > '$T/$CASE/hold'
    UPREC='$T/$CASE/hrec' UPOLD='$T/$CASE/hold' upnext '$stale' '' all | jq -c 'map([.number, .rule]) | sort'"
  fx_in "$rows"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[[100102,$held],[100200,null]]"$'\n'"[[100102,$held],[100200,null]]" ] \
    || fail "upnext of $stale (pick, then Board), c6's plan not recorded and its lines retried, does not hold #100102 by the split and leave #100200 free (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100102],null,"c6"]' ] || fail "splitcheck c7-7 7 did not finish c6's plan (exit $RC): $(cat "$T/$CASE/run.out")"
  # The pick itself, with the open issues read before c7-7's edit: #100102 there names only the closed #100101.
  fx_in "ONLY='[100102]' locked pick '' '' '$stale'"
  [ "$RC" = 0 ] && [ -z "$(st 'select(.step == "picked") | .issue')" ] \
    || fail "pick of #100102 with $stale, read before c7-7 made it wait on #100103, started it (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked") | .issue')"
  held='"the split that a later card finished, until this issue'"'"'s Depends on: lines name #100103"'
  fx_in "$rows"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[[100102,$held],[100200,null]]"$'\n'"[[100102,$held],[100200,null]]" ] \
    || fail "upnext of $stale (pick, then Board), read before c7-7's edit, does not hold #100102 until it names #100103 (exit $RC): $(cat "$T/$CASE/run.out")"
  open=$(jq -sc 'map(select(.number != 100101))' "$STUB/filed")
  fx_in "upnext '$open' '' all | jq -c 'map([.number, .waits, .rule])'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[100103,[],null],[100102,[100103],null]]' ] \
    || fail "upnext of $open, after c7-7 recorded the split, does not offer #100103 and #100102 waiting on it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Card c6 files #100101 and #100102 and is killed at its split line; the owner closes #100101 as not planned. c7-7
# files #100103 in its place and is killed as it makes #100102 wait on #100103 (`control depends`), as a second
# restart would stop it, and the next loop takes up c7-7 (revive()). Bugs caught: c7-7 made no judge call and has no
# worktree line, so no line named its process, revive() did not find it and #7 stayed taken; (review of #1684) c8-7
# kept both #100103 and #100102 (neither filed in its own run), so #100102 still named only the closed #100101 and
# could start before #100103 landed. c8-7 files nothing and makes #100102 wait on #100103.
t_splitresumetwice() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  echo 100101 >> "$STUB/closed"
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; depends() { kill -9 "$(cat "$STUB/cardpid")"; sleep 5; }; splitcheck c7-7 7' # sleep: the subshell waits for the card's kill, so it never returns into a card that goes on
  [ "$RC" = 137 ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101,100102,100103]' ] \
    || fail "c7-7 was not killed after it filed #100103 and before #100102's edit (exit $RC): $(cat "$T/$CASE/run.out")"
  restart c7-7
  fx_in 'splitcheck c8-7 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.step == "split" and .card == "c8-7") | .split.filed | @json')" = '[100103,100102]' ] && [ "$(jq -s length "$STUB/filed")" = 3 ] \
    || fail "splitcheck c8-7 7 did not keep #100103 and #100102 with nothing filed (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.number == 100102) | .body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/filed")" = 'Depends on: #100101, #100103' ] \
    || fail "#100102, kept by c8-7, does not wait on #100103, filed in place of the #100101 it depends on: $(jq -r 'select(.number == 100102) | .body' "$STUB/filed")"
}

# Card c6 files #100101 and #100102 and is killed at its split line; c7-7, taking up c6's plan, is killed as gh lists
# the issues to find which of the plan's slices are filed (splitmade()), its first GitHub call, as a second restart
# would stop it. Bug caught (review of this fix): c7-7 named its process only once it knew the slices, so at this point
# it had no line with its pid, revive() did not take it up and #7 stayed taken. The next loop takes up c7-7, and c8-7
# files nothing and records c6's two slices.
# Card c7-7, taking up c6's plan, is killed as gh lists every issue (splitmade(), its first GitHub call); the next loop
# takes it up (revive()).
stoplisted() {
  # stub: the card's process and the subshells it runs gh in are killed as gh lists every issue, as killatfile() does.
  printf '%s\n' '[ "$4" = all ] && [ ! -e "$STUB/killed" ] && { touch "$STUB/killed"; c=$(cat "$STUB/cardpid"); p=$PPID; k=()
    while [ "${p:-1}" -gt 1 ] && [ "$p" != "$c" ]; do k+=("$p"); p=$(ps -o ppid= -p "$p" | tr -d " "); done; [ "$p" != "$c" ] || kill -9 "${k[@]}" "$c"; exit 1; } || :' > "$STUB/list-cmd"
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; splitcheck c7-7 7'
  [ "$RC" = 137 ] && [ -e "$STUB/killed" ] && [ "$(jq -s length "$STUB/filed")" = 2 ] \
    || fail "c7-7 was not killed as gh listed the issues, before it filed anything (exit $RC): $(cat "$T/$CASE/run.out")"
  restart c7-7
}
t_splitresumelisted() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  stoplisted
  fx_in 'splitcheck c8-7 7'
  [ "$RC" = 1 ] && [ "$(st 'select(.step == "split" and .card == "c8-7") | .split.filed | @json')" = '[100101,100102]' ] && [ "$(jq -s length "$STUB/filed")" = 2 ] \
    || fail "splitcheck c8-7 7 did not record c6's #100101 and #100102 with nothing filed (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# The same with the rule Off set before c7-7 starts. Bug caught (review of this fix): only On and Shadow named the
# card's process before splitmade(), so under Off revive() did not take up c7-7 and #7 stayed taken. c8-7 withdraws
# both of c6's slices and goes on to build #7 whole (0).
t_splitresumelistedoff() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  stoplisted
  fx_in 'splitcheck c8-7 7'
  [ "$RC" = 0 ] && [ "$(sort "$STUB/closed" 2>/dev/null | tr '\n' ' ')" = '100101 100102 ' ] && [ "$(jq -s length "$STUB/filed")" = 2 ] \
    || fail "splitcheck c8-7 7 under Off did not withdraw c6's #100101 and #100102 with nothing filed (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; c7-7 takes up its plan under the rule <rule>, and the start line that names
# its process cannot be synced to disk (SYNCFAIL). A power cut cannot be made here: the case asks that the line is on
# disk before the card's first GitHub call, which is splitmade()'s list of the slices filed ($STUB/listed). Bug caught
# (review of the split retry): splitpid() appended it with no sync, or after that list, so a power cut could keep the
# card's picked line and lose this one, and revive() never found the card: #7 stayed taken. c7-7 lists, files and
# closes nothing and ends (1).
splitpidsync() { # <rule>
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  loop control rules split="$1" > /dev/null || fail "control rules split=$1 failed"
  # stub: gh's issue list logs each call, so the case sees whether c7-7 called GitHub before its start line failed.
  echo 'echo "$*" >> "$STUB/listed"' > "$STUB/list-cmd"
  fx_in "$SYNCFAIL"'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ ! -e "$STUB/listed" ] && [ "$(jq -s length "$STUB/filed")" = 1 ] && [ ! -e "$STUB/closed" ] && grep -q 'conveyor: cannot record c7-7 start' "$T/$CASE/run.out" \
    || fail "splitcheck c7-7 7 under $1, with its start line not synced, went on to GitHub or did not end (exit $RC): $(cat "$STUB/listed" "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}
t_splitpidsyncon() { splitpidsync on; }
t_splitpidsyncoff() { splitpidsync off; }

# Card c6 splits #7 and is killed as it writes its split line (stopline), and the next loop gives #7 back (revive()).
# Bug caught (review of the split retry): #7 was held before that line, so it went back held with its plan unrecorded:
# the pick skipped it, no card took up the plan, and its slices waited for it. #7 is not held.
t_splitresumelineunheld() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  [ "$(jq -c '.held // []' "$ST/control.json")" = '[]' ] || fail "#7, given back after c6 stopped before its split line, is held: $(jq -c .held "$ST/control.json")"
}

# Card c6 is killed after its first slice #100101, and the loop picks #100101 (a card of its own starts); the owner
# then sets the rule Off. Bug caught (review of #1684): c7-7 closed #100101, which does not stop that card, and built #7
# whole beside it. c7-7 closes nothing and is blocked (1), with the reason.
t_splitresumetaken() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'record c9-100101 100101 picked ok'
  [ "$RC" = 0 ] || fail "the pick of #100101 could not be recorded (exit $RC): $(cat "$T/$CASE/run.out")"
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ ! -e "$STUB/closed" ] && [ "$(st 'select(.card == "c7-7") | .step' | tr '\n' ' ')" = 'start blocked ' ] \
    || fail "splitcheck c7-7 7 under Off, with #100101 picked, closed it or did not block (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked" and .card == "c7-7") | .reason' | grep -q 'a card took #100101 already, so none is withdrawn' \
    || fail "c7-7's blocked line does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# Card c6 is killed after its first slice #100101; a loop turn asks for the open issues (#100101 among them), the owner
# sets the rule Off, and c7-7 withdraws #100101; then the turn picks, under the lock, from the list it asked before the
# close (turnask() and turnpick(), lib/run.sh). Bug caught (review of #1684): c7-7's last check for a card of #100101
# came before that pick, so the pick took #100101 while #7 built whole. #100101 is held before it closes, so the pick
# does not take it. The plan is ended with no line, so the split keeps it back too: once the owner releases it, the
# pick's order shows it no longer held, and still kept back by the split c6 did not record.
t_splitresumestale() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  # The slices as GitHub lists them: opened by Conveyor's own account (the stub's have no author, and the pick holds
  # an issue opened from outside the project).
  jq -cs '.[0] + (.[1:] | map(. + {authorAssociation: "OWNER"}))' "$STUB/issues.json" "$STUB/filed" > "$STUB/asked.json" || fail "the open list could not be made"
  loop control rules split=off > /dev/null || fail "control rules split=off failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] || fail "splitcheck c7-7 7 under Off did not withdraw #100101 (exit $RC): $(cat "$T/$CASE/run.out")"
  # The dry pick is the pick's order (upnext()) on the same card records and control record, and writes nothing.
  p=$(loop pick --dry --issues "$STUB/asked.json" --state "$ST") && [ "$p" != 100101 ] \
    || fail "the pick from the open list asked before #100101 closed ($(jq -c 'map(.number)' "$STUB/asked.json")) took the withdrawn #100101 (exit $?): $p"
  local held='"the split of #7 that card c6 stopped filing, until a card of #7 records it or withdraws this slice"'
  fx_in "upnext \"\$(cat '$STUB/asked.json')\" '' all | jq -c 'map(select(.number == 100101) | [.hold, .rule])'"
  [ "$(cat "$T/$CASE/run.out")" = "[[true,$held]]" ] \
    || fail "upnext of the open list $(jq -c 'map(.number)' "$STUB/asked.json") does not show #100101 held by the control record and by the split (exit $RC): $(cat "$T/$CASE/run.out")"
  loop control release 100101 > /dev/null || fail "control release 100101 failed"
  fx_in "upnext \"\$(cat '$STUB/asked.json')\" '' all | jq -c 'map(select(.number == 100101) | [.hold, .rule])'"
  [ "$(cat "$T/$CASE/run.out")" = "[[false,$held]]" ] && [ "$(loop pick --dry --issues "$STUB/asked.json" --state "$ST")" != 100101 ] \
    || fail "with #100101 released, upnext of the open list $(jq -c 'map(.number)' "$STUB/asked.json") does not show it released and still kept back by the split, or the dry pick took it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The card records' append as a failing disk's: a line asked on disk (state.py append cards sync) is written and its
# sync fails (3). A power cut cannot be made here.
SYNCFAIL='eval "real_$(declare -f stdb)"; stdb() { [ "$1 $2 ${3:-}" != "append cards sync" ] || { real_stdb append cards; return 3; }; real_stdb "$@"; }; '

# Card c6 is killed after its first slice; the next loop's `retry` moves its lines, the synced plan too, and the retried
# file cannot be synced to disk. Bug caught: the move appended to the retried file with no sync and then rewrote the
# records, so a power cut that kept the rewrite lost the plan from both files. Here the records keep the plan, and the
# retry says so. A power cut cannot be made here: the case asks that the move waits on the sync. Bug caught too: the
# failed sync left c6's moved lines in the retried file, so review-retry saw the blocked card as given back, and a
# later retry moved its history there again (spent() counted it twice); the retried file holds no c6 line now. Bug
# caught too: that rollback rewrote the retried file with no sync, so a power cut could lose it and keep c6's lines
# there; it is asked on disk (rewrite retried sync).
t_splitresumeretrysync() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  killatfile 1
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; splitcheck c6 7'
  [ -e "$STUB/killed" ] || fail "card c6 was not stopped after its first slice (exit $RC): $(cat "$STUB/filed" 2>/dev/null)"
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { [ "$1 $2" != "rewrite retried" ] || echo "$*" >> "$STUB/rollback"; [ "$1 $2 ${3:-}" != "append retried sync" ] || { real_stdb append retried; return 3; }; real_stdb "$@"; }; revive ""'
  [ "$(cat "$STUB/rollback" 2>/dev/null)" = 'rewrite retried sync' ] \
    || fail "revive \"\", with the retried file not synced, did not roll the retried file back once with a sync (rewrite retried sync): $(cat "$STUB/rollback" 2>&1)"
  [ "$(st 'select(.card == "c6" and .step == "start" and .plan != null) | .issue')" = 7 ] \
    && grep -qF 'could not be synced to disk and were taken out of' "$T/$CASE/run.out" \
    && ! grep -qF '"card":"c6"' "$ST/retried.jsonl" 2>/dev/null \
    || fail "revive \"\", with the retried file not synced, took c6's plan out of the card records, left c6's lines in the retried file or said nothing (exit $RC): $(cat "$ST/cards.jsonl") retried: $(cat "$ST/retried.jsonl" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Card c6 splits #7, and the start line that holds its plan cannot be synced to disk. Bug caught (review of #1684): the
# plan was appended with no sync, so a power cut after a slice was filed could lose it, and the next card filed that
# slice again. c6 files no slice and ends (record(): a card with a worktree folder is blocked too; this one has none),
# its plan line written once. Only the plan line's sync fails: the judge call's start line before it is synced too.
t_splitresumesync() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { local l; [ "$1 $2 ${3:-}" = "append cards sync" ] || { real_stdb "$@"; return; }; l=$(cat)
    case $l in *\"plan\":*) printf "%s\n" "$l" | real_stdb append cards; return 3 ;; *) printf "%s\n" "$l" | real_stdb "$@" ;; esac; }; splitcheck c6 7'
  [ "$RC" = 1 ] && [ ! -s "$STUB/filed" ] && [ "$(st 'select(.plan != null) | .card')" = c6 ] && grep -q 'conveyor: cannot record c6 start' "$T/$CASE/run.out" \
    || fail "splitcheck c6 7, with the plan line not synced, filed a slice or did not end (exit $RC): $(cat "$STUB/filed" 2>/dev/null) $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; the owner then adds the follow-up label to #7, and the rule stays On.
# Bug caught: splitcheck() returned at the follow-up check before the plan was ended, so #100101 stayed in the queue
# beside the whole issue. c7-7 withdraws #100101, files no slice, asks no judge, and goes on to build #7 whole (0).
# (A second case of this name, above, is the same fault under Shadow; one name hid the other.)
t_splitresumefollowupon() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  jq -c 'map(if .number == 7 then .labels += [{name: "conveyor-followup"}] else . end)' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json" || fail "#7 could not be labelled"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed" 2>/dev/null)" = 100101 ] && [ "$(wc -l < "$STUB/filed" | tr -d ' ')" = 1 ] && [ "$(judged)" = 1 ] \
    || fail "splitcheck c7-7 7, with #7 now a follow-up, did not withdraw #100101 and build #7 whole (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}
