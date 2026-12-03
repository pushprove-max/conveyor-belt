#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1902): the cap of the rule Split large issues (SPLITREAD, 2 to 6 slices; the judge told each slice's
# split.partFiles) and the growth check of a split part (growcheck(), growpart(), growparts(), lib/slices.sh and
# lib/grow.sh), each with the stub judge. What must stay true: a split part (issue 0, "Split part of #<n>", the
# follow-up label) whose change holds more than split.partFiles files (*.md left out) goes to the judge before its
# review, and On is cut into cards made as a split's parts are; a main-red fix card, and a card of a GitHub issue under
# split.growFiles, are not asked. The helpers (slices, big, judged) are slices.test.sh's, in helpers/slices.sh, which
# this file sources. Each case calls the engine function as card() calls it; no card runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# Issue 8, of six Done-when items (D1 to D6), and a judge answer of <n> slices that covers D1 to D6 (slice 6 takes D6
# and each later one too).
six() { jq -cn '{number: 8, title: "six", body: "Change src/app.sh.\n\nDone when:\n- a\n- b\n- c\n- d\n- e\n- f", milestone: null,
  createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}'; }
cover() { # <n>
  jq -cn --argjson n "$1" '{verdict: "split", why: "parts", slices: [range($n) | {title: "s\(. + 1)", doneWhen: ["done \(. + 1)"], covers: (if . < 5 then [. + 1] else [] end)}]}
    | .slices[5].covers = [6] | .slices[6:] |= map(.covers = [6])'
}

# Bug caught: the split cap stayed 3, so a six-part answer was refused and the issue was built whole. Six slices, each
# Done-when item covered once, give a split line of 6 slices; the judge is told each slice's file cap, the pack's
# split.partFiles (12 here, not the default 10: a cap written into the prompt would not follow the pack).
t_slicecapsix() {
  slices shadow "$(cover 6)" "[$(six)]"; tune '.split.partFiles = 12'
  fx_in 'splitcheck c1-8 8'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "split") | [.split.verdict, (.split.slices | length)] | @json')" = '["split",6]' ] \
    || fail "splitcheck c1-8 8 with a judge answer of 6 slices did not record a split of 6 (exit $RC): $(cat "$ST/cards.jsonl" "$T/$CASE/run.out" 2>/dev/null)"
  grep -qF 'Each slice changes at most 12 files, documentation (*.md) left out.' "$STUB/prompt" \
    || fail "the prompt of splitcheck c1-8 8 with split.partFiles 12 does not give the judge the cap of 12: $(grep -n 'slice' "$STUB/prompt")"
}
# Seven slices break the cap: verdict invalid, and the issue is kept whole. Bug caught: no cap, so a split into many
# tiny parts cost a card each.
t_slicecapseven() {
  slices shadow "$(cover 7)" "[$(six)]"
  fx_in 'splitcheck c1-8 8'
  [ "$(st 'select(.step == "split") | [.result, .split.verdict, .split.why] | @json')" = '["kept","invalid","7 slices, not 2 to 6"]' ] \
    || fail "splitcheck c1-8 8 with a judge answer of 7 slices was not refused as 7 slices, not 2 to 6 (exit $RC): $(cat "$ST/cards.jsonl" "$T/$CASE/run.out" 2>/dev/null)"
}

# The stand-in issue of split part c7 (testcardissue()): issue 0, with the follow-up label.
partissue() { jq -cn --arg f "$FOLLOWUP" '{number: 0, title: "part one", body: "Do part one.", milestone: null, labels: [{name: $f}]}'; }
# The shell before card <card> (c7)'s growcheck: its picked line, <picked json>, as testpick() writes one.
partpicked() { printf 'cd "$R" || exit 8; append "$(line %s 0 picked ok %q)" || exit 8; ' "${2:-c7}" "$1"; }
PART='{"title":"part one","noIssue":"Split part of #5"}'
# A change of <n> new files under src/ and four *.md files (left out of the count).
many() { printf 'for i in $(seq 1 %s); do echo "$i" > "src/f$i.sh"; done; for i in 1 2 3 4; do echo d > "d$i.md"; done' "$1"; }

# A split part of 11 files (and 4 *.md) is past split.partFiles 10: the judge is asked, and the grown line names the
# limit 10. Bug caught (#1902): growcheck() returned at issue 0 and at the follow-up label, so no split part was ever
# checked; one of 24 files went to review whole.
t_slicecappart() {
  slices shadow '{"verdict":"keep","why":"one piece"}' "[$(big 7)]"; fx_wt "$(many 11)" src/s1.sh 'main s1'
  fx_in "$(partpicked "$PART")"'growcheck c7 0 "$FXWT" "$(partissue)" brief'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] && [ "$(st 'select(.step == "grown") | [.result, .grown.files, .grown.limit] | @json')" = '["kept",11,10]' ] \
    || fail "growcheck of split part c7 (picked $PART, 11 files and 4 *.md) did not ask the judge once against split.partFiles 10 (exit $RC, $(judged) calls): $(cat "$ST/cards.jsonl" "$T/$CASE/run.out" 2>/dev/null)"
  recok "$ST/cards.jsonl" "a split part's grown line"
}
# Ten files are not past split.partFiles 10: no judge call and no line. Bug caught: a part at its cap cost a judge call.
t_slicecappartsmall() {
  slices shadow '{"verdict":"keep","why":"one piece"}' "[$(big 7)]"; fx_wt "$(many 10)" src/s1.sh 'main s1'
  fx_in "$(partpicked "$PART")"'growcheck c7 0 "$FXWT" "$(partissue)" brief'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] && [ -z "$(st 'select(.step == "grown")')" ] \
    || fail "growcheck of split part c7 (picked $PART, 10 files) asked the judge (exit $RC, $(judged) calls): $(cat "$ST/cards.jsonl" 2>/dev/null)"
}
# On, a core of five files and two slices: two cards named "Split part of #5" (parent 5, the follow-up label, the
# second waiting on the first and both on c7), their files back to HEAD (src/s1.sh restored, the added ones gone), and
# one fix session. Bug caught: a grown part had nowhere to put its slices (growprior() and splitfile() read GitHub
# follow-ups, which a part has none of). Stop (halt(), lib/run.sh) asked right after the first slice's card is made
# leaves c7 to finish (its stand-in process, a sleep, is not killed). Bug caught: a part wrote no filing start line, so
# stop ended it there and left that slice queued with no grown line to name it.
t_slicecapparton() {
  local sp a
  slices on '{"verdict":"split","why":"apart","core":["src/f1.sh","src/f2.sh","src/f3.sh","src/f4.sh","src/f5.sh"],"slices":[{"title":"tail one","doneWhen":["a"],"files":["src/f6.sh","src/f7.sh","src/f8.sh"]},{"title":"tail two","doneWhen":["b"],"files":["src/f9.sh","src/f10.sh","src/s1.sh"],"dependsOn":[1]}]}' "[$(big 7)]"
  fx_wt "$(many 10); echo more >> src/s1.sh" src/s1.sh 'main s1'
  sleep 60 & sp=$! # sleep: the stand-in for card c7's process, until halt() or this case kills it
  fx_in "$(partpicked "$PART")"'session() { echo x >> "$STUB/sessions"; echo "{}"; }; checked() { :; }
    eval "real$(declare -f tcadd)"; tcadd() { local r; r=$(realtcadd "$@") || return; [ -e "$STUB/halted" ] || echo "'"$sp"' c7" | halt > "$STUB/halted"; echo "$r"; }
    growcheck c7 0 "$FXWT" "$(partissue)" brief; r=$?; cp "$TACARDS" "$STUB/tacards.json"; exit $r'
  kill -KILL "$sp" 2>/dev/null; wait "$sp" 2>/dev/null; a=$? # halt() sends TERM (143) to a card it ends; one it left is killed here (137)
  [ -e "$STUB/halted" ] && [ ! -s "$STUB/halted" ] && [ "$a" = 137 ] \
    || fail "stop, asked after the first slice card of split part c7 was made, ended c7 (exit $a): $(cat "$STUB/halted" 2>&1) $(cat "$ST/cards.jsonl")"
  [ "$RC" = 2 ] && [ "$(wc -l < "$STUB/sessions" 2>/dev/null | tr -d ' ')" = 1 ] \
    || fail "growcheck On of split part c7 (11 files, a core and 2 slices) did not go on split with one fix session (exit $RC, sessions $(cat "$STUB/sessions" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '[.cards[] | [.title, .label, .parent, (.labels | index("conveyor-followup") != null)]]' "$STUB/tacards.json")" = '[["tail one","Split part of #5",5,true],["tail two","Split part of #5",5,true]]' ] \
    || fail "the slices of split part c7 are not two cards named Split part of #5 with the follow-up label: $(cat "$STUB/tacards.json")"
  local one; one=$(jq -r '.cards[0].id' "$STUB/tacards.json")
  [ "$(jq -r '.cards[1].body | split("\n") | map(select(startswith("Depends on:"))) | join("|")' "$STUB/tacards.json")" = "Depends on: c7|Depends on: $one" ] \
    || fail "slice 2 of split part c7 does not wait on c7 and on slice 1 ($one): $(jq -r '.cards[1].body' "$STUB/tacards.json")"
  [ "$(cat "$FXWT/src/s1.sh")" = 'main s1' ] && [ ! -e "$FXWT/src/f6.sh" ] && [ ! -e "$FXWT/src/f10.sh" ] && [ -e "$FXWT/src/f5.sh" ] \
    || fail "the slices' files of split part c7 were not put back to HEAD: $(git -C "$FXWT" status --short)"
  [ "$(st 'select(.step == "grown") | [.result, .grown.filed, (.grown.cards | length), .grown.after] | @json')" = '["split",[],2,5]' ] \
    || fail "the grown line of split part c7 does not name its 2 cards and 5 files after: $(st 'select(.step == "grown")')"
  recok "$ST/cards.jsonl" "a split part cut for its size"
}
# A main-red fix card is a card of issue 0 too, but no split part: 30 files ask no judge. Bug caught: the split-part
# check took every card of issue 0. Its issue is as redissue() (lib/redfix.sh) makes it: type and priority labels, no
# follow-up label, so only the split-part test keeps the judge away.
t_slicecapred() {
  slices shadow '{"verdict":"keep","why":"one piece"}' "[$(big 7)]"; fx_wt "$(many 30)" src/s1.sh 'main s1'
  fx_in "$(partpicked '{"mainRed":"1111111111111111111111111111111111111111"}')"'growcheck c7 0 "$FXWT" "$(jq -cn --arg t "$TYPE" --argjson p "$PRIOS" "{number: 0, title: \"Main is red\", body: \"Fix main.\", milestone: null, labels: [{name: \$t}, {name: \$p[0]}]}")" brief'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] || fail "growcheck of main-red fix card c7 (30 files) asked the judge (exit $RC, $(judged) calls): $(cat "$ST/cards.jsonl" 2>/dev/null)"
}
# A card of a GitHub issue keeps split.growFiles (25 by default): 11 files ask no judge. Bug caught: split.partFiles
# taken for every card.
t_slicecapissue() {
  slices shadow '{"verdict":"keep","why":"one piece"}' "[$(big 7)]"; fx_wt "$(many 11)" src/s1.sh 'main s1'
  fx_in 'growcheck c7 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] || fail "growcheck of card c7 of issue 7 (11 files) asked the judge (exit $RC, $(judged) calls): $(cat "$ST/cards.jsonl" 2>/dev/null)"
}

# A grown change is cut into a core and at most 5 slices (GROWREAD), so a part makes 6 parts at most: an answer of 5
# slices is a split, one of 6 is refused. split.partFiles 9 (not the default 10) makes a part of 10 files ask: the
# limit is the pack's. Bugs caught: the old cap of 3 refused a five-slice answer; a limit written into the code.
t_slicecapgrowfive() {
  growans() { jq -cn --argjson c "$1" '{verdict: "split", why: "apart", core: [range(1; $c + 1) | "src/f\(.).sh"],
    slices: [range($c + 1; 11) | {title: "t\(.)", doneWhen: ["d\(.)"], files: ["src/f\(.).sh"]}]}'; } # a core of <n> files, a slice for each other one
  slices shadow "$(growans 5)" "[$(big 7)]"; tune '.split.partFiles = 9'; fx_wt "$(many 10)" src/s1.sh 'main s1'
  fx_in "$(partpicked "$PART")"'growcheck c7 0 "$FXWT" "$(partissue)" brief || exit 7; printf "%s\n" '"'$(growans 4)'"' > "$STUB/answer"
    '"$(partpicked "$PART" c8)"'growcheck c8 0 "$FXWT" "$(partissue)" brief'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "grown") | [.card, .result, .grown.verdict, (.grown.slices // [] | length), .grown.limit, (.grown.why | if startswith("not") then . else "" end)] | @json' | tr '\n' ' ')" \
    = '["c7","split","split",5,9,""] ["c8","kept","invalid",0,9,"not 1 to 5 slices"] ' ] \
    || fail "growcheck of split parts c7 (an answer of 5 slices) and c8 (6 slices), 10 files with split.partFiles 9, did not split c7 and refuse c8 (exit $RC): $(cat "$ST/cards.jsonl" "$T/$CASE/run.out" 2>/dev/null)"
}

# #7 split into slice cards a and b; a grew and was cut into a core and slice g (its grown line's cards), and g grew
# again and was cut into a core and slice k. a and b landed, g and k are held: umbrellas() leaves #7 open and the
# snapshot's sliceCards shows g and k waiting; g lands and #7 stays open while k is held; k lands, and #7 closes.
# Bugs caught: the umbrella read only the split line's cards, so #7 closed (and the Board's wait list ended) while g
# was still held; a splitgrown() that follows one grown level only closed #7 while k, the slice of grown slice g, was
# still held.
t_slicecapumbrella() {
  local a b g k h
  setup "[$(issue 7 2026-01-01)]"; loop control hold 7 > /dev/null || fail "control hold 7 failed"
  h=$(git -C "$R" rev-parse HEAD)
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[1]}]'"'"' 1 > /dev/null || exit 7
    tcadd "" "Grown slice" "the grown slice" held "Split part of #7" "[]" 7 > /dev/null || exit 8
    tcadd "" "Regrown slice" "the slice of the grown slice" held "Split part of #7" "[]" 7 > /dev/null || exit 9'
  a=$(jq -r '.cards[0].id' "$(nicards)"); b=$(jq -r '.cards[1].id' "$(nicards)"); g=$(jq -r '.cards[2].id' "$(nicards)"); k=$(jq -r '.cards[3].id' "$(nicards)")
  fx_in 'append "$(line c1-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"'"$a"'\",\"'"$b"'\"],\"filed\":[]}}")"
    append "$(line c1-7 7 closed ok "{\"reason\":\"split\"}")"
    append "$(line '"$a"' 0 grown split "{\"grown\":{\"mode\":\"on\",\"files\":11,\"limit\":10,\"verdict\":\"split\",\"why\":\"w\",\"core\":[\"a.sh\"],\"slices\":[{\"title\":\"Grown slice\",\"doneWhen\":[\"g\"],\"files\":[\"g.sh\"],\"dependsOn\":[]}],\"filed\":[],\"cards\":[\"'"$g"'\"],\"after\":1}}")"
    append "$(line '"$g"' 0 grown split "{\"grown\":{\"mode\":\"on\",\"files\":11,\"limit\":10,\"verdict\":\"split\",\"why\":\"w\",\"core\":[\"g.sh\"],\"slices\":[{\"title\":\"Regrown slice\",\"doneWhen\":[\"k\"],\"files\":[\"k.sh\"],\"dependsOn\":[]}],\"filed\":[],\"cards\":[\"'"$k"'\"],\"after\":1}}")"
    append "$(line '"$a"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"
    append "$(line '"$b"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"; umbrellas "$(asked)"'
  [ ! -e "$STUB/closed" ] || fail "the umbrella #7 closed with slice $g of grown part $a still held: $(cat "$STUB/closed") $(cat "$T/$CASE/run.out")"
  [ "$(loop snapshot --fresh | jq -c '.open.held[] | select(.issue == 7) | .sliceCards | map([.card, .state])')" = "[[\"$a\",\"landed\"],[\"$b\",\"landed\"],[\"$g\",\"waiting\"],[\"$k\",\"waiting\"]]" ] \
    || fail "the snapshot's sliceCards of #7 does not name $g, the slice of grown part $a, and $k, the slice of grown slice $g, as waiting: $(loop snapshot --fresh | jq -c '.open.held')"
  fx_in 'append "$(line '"$g"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"; umbrellas "$(asked)"'
  [ ! -e "$STUB/closed" ] || fail "the umbrella #7 closed with slice $k of grown slice $g still held: $(cat "$STUB/closed") $(cat "$T/$CASE/run.out")"
  # Bug (#2040): a plain shut of k, a grown slice that `retry 7` does not give back (umbrellaback() reads the split
  # line's cards only), ended it, so #7 closed with a comment that told the owner to run that retry.
  fx_in 'append "$(line '"$k"' 0 closed ok "$(jq -cn --arg r "$OWNSHUT" "{reason: \$r}")")"; umbrellas "$(asked)"'
  [ ! -e "$STUB/closed" ] && [ "$(loop snapshot --fresh | jq -c '.open.held[] | select(.issue == 7) | .sliceCards | map([.card, .state])')" = "[[\"$a\",\"landed\"],[\"$b\",\"landed\"],[\"$g\",\"landed\"],[\"$k\",\"shut\"]]" ] \
    || fail "with grown slice $k plainly shut, #7 closed or the snapshot did not name $k shut (still waited for):$(cat "$STUB/closed" "$STUB/close-comments" 2>&1) $(loop snapshot --fresh | jq -c '.open.held')"
  fx_in 'append "$(line '"$k"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"; umbrellas "$(asked)"'
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] || fail "the umbrella #7 was not closed once $a, $b and the grown slices $g and $k landed: $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
}

# #7 split into slice cards a and b; a was released and picked, grew, was cut into a core and slice g (held), and then
# blocked. `retry a` moves a's lines, its grown line among them, to the retried records; testpick() picks a's entry
# again under a new card n, and n and b land. umbrellas() leaves #7 open and the snapshot's sliceCards shows a landed
# (through n) and g waiting; g lands, and #7 closes.
# Bugs caught: umbrellas() and the snapshot read grown lines from the live and ended records only, so after the retry
# #7 closed (and the Board's wait list dropped g) while g was still held; a reader that does not follow a's entry to
# its new card n counts a as not landed, so the snapshot shows a waiting and #7 never closes.
t_slicecapretry() {
  local a b g h n out
  setup "[$(issue 7 2026-01-01)]"; loop control hold 7 > /dev/null || fail "control hold 7 failed"
  h=$(git -C "$R" rev-parse HEAD)
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"First part","doneWhen":["a"],"covers":[1],"dependsOn":[]},{"title":"Second part","doneWhen":["b"],"covers":[2],"dependsOn":[1]}]'"'"' 1 > /dev/null || exit 7
    tcadd "" "Grown slice" "the grown slice" held "Split part of #7" "[]" 7 > /dev/null || exit 8'
  a=$(jq -r '.cards[0].id' "$(nicards)"); b=$(jq -r '.cards[1].id' "$(nicards)"); g=$(jq -r '.cards[2].id' "$(nicards)")
  loop control release "$a" > /dev/null || fail "control release $a failed"
  fx_in "locked testpick '[]'"
  [ "$RC" = 0 ] && [ "$(cut -d' ' -f1 "$T/$CASE/run.out")" = "$a" ] || fail "testpick did not pick released part $a under its own id (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'append "$(line c1-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"'"$a"'\",\"'"$b"'\"],\"filed\":[]}}")"
    append "$(line c1-7 7 closed ok "{\"reason\":\"split\"}")"
    append "$(line '"$a"' 0 grown split "{\"grown\":{\"mode\":\"on\",\"files\":11,\"limit\":10,\"verdict\":\"split\",\"why\":\"w\",\"core\":[\"a.sh\"],\"slices\":[{\"title\":\"Grown slice\",\"doneWhen\":[\"g\"],\"files\":[\"g.sh\"],\"dependsOn\":[]}],\"filed\":[],\"cards\":[\"'"$g"'\"],\"after\":1}}")"
    append "$(line '"$a"' 0 blocked blocked "{\"reason\":\"tests failed\"}")"'
  out=$(loop retry "$a" 2>&1) || fail "retry $a failed: $out"
  [ -z "$(st "select(.card == \"$a\" and .step == \"grown\")")" ] || fail "retry $a left its grown line in the card records, so this case does not read it from the retried records: $out"
  fx_in "locked testpick '[]'"; n=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$n" ] && [ "$n" != "$a" ] || fail "testpick did not pick retried part $a again under a new card id (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'append "$(line '"$n"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"
    append "$(line '"$b"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"; umbrellas "$(asked)"'
  [ ! -e "$STUB/closed" ] || fail "the umbrella #7 closed after retry $a with slice $g of its grown line (now in the retried records) still held: $(cat "$STUB/closed") $(cat "$T/$CASE/run.out")"
  [ "$(loop snapshot --fresh | jq -c '.open.held[] | select(.issue == 7) | .sliceCards | map([.card, .state])')" = "[[\"$a\",\"landed\"],[\"$b\",\"landed\"],[\"$g\",\"waiting\"]]" ] \
    || fail "after retry $a, the snapshot's sliceCards of #7 does not name $a landed (through its new card $n) and $g, the slice of a's retried grown line, as waiting: $(loop snapshot --fresh | jq -c '.open.held')"
  # The rows of a's new card and of the grown slice, with their parts ($b, which this case never picks, has no name on
  # its landed row). Bug caught: places numbered the split line's cards alone, so $g had no part and $n was "1 of 2",
  # while sliceCards above listed three.
  out=$(loop snapshot --fresh | jq -c --arg n "$n" --arg g "$g" '[.belt[], .queue.cards[], .landed[], .needsYou.blocked[]] | map(select(.card | IN($n, $g)) | [.card, .part]) | sort')
  [ "$out" = "$(jq -cn --arg n "$n" --arg g "$g" '[[$n, {n: 1, of: 3}], [$g, {n: 3, of: 3}]] | sort')" ] \
    || fail "after retry $a, the snapshot's rows of $n (a's new card) and the grown slice $g are not parts 1 and 3 of 3: $out"
  fx_in 'append "$(line '"$g"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"; umbrellas "$(asked)"'
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] || fail "the umbrella #7 was not closed once $n (the new card of retried part $a), $b and the grown slice $g landed: $(cat "$STUB/closed" 2>&1) $(cat "$T/$CASE/run.out")"
}
