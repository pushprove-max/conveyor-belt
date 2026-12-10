#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the lanes of the cap (lib/cardlanes.sh): what kinds of card each card at once may start, and the pick
# that follows them.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # heldline()

# <command> [<arg>...] in a shell with the engine's functions, sourced as the loop's turn sources them
# (commands/run.sh): a case of one function calls it, not the whole program. Its stderr goes to $T/$CASE/err.
lanefn() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && "$@" ) 2> "$T/$CASE/err"
}
# The control record with <jq filter> applied (the lanes a case sets).
ctlset() { jq -c "$1" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"; }
# The loop's pick below the cap, as turnpick() (lib/run.sh) calls it: with the lanes its cards hold, <held>.
lanepick() { LANESHELD=$1 lanefn pick '' '' "$(cat "$STUB/issues.json")"; }
# The newest picked line's <fields>, as one compact JSON object.
pickline() { st 'select(.step == "picked")' | jq -sc "last | {$1}"; }
# Issues of each kind an issue can be: #5 a plain one (the oldest), #6 a flaky-test issue, #7 a release fix.
kindsqueue() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01 | jq -c '.title = "Flaky test: a.test.sh fails at random"') \
    <(issue 7 2026-03-01 | jq -c '.body = "Fix it.\n\nRelease fix: 1.2.0"'))"
  : > "$ST/cards.jsonl"
}

# Bug: a card of two kinds was counted as either. Each kind is told by what its issue, its entry or its picked line
# says, and one of two kinds counts as the first from the bottom of the list: heal, hand, release, red, test, followup.
# A review follow-up is a card with no GitHub issue: a GitHub issue with the follow-up label (followups() files some),
# and a split part with no GitHub issue (splitcards() gives it the label), are issues.
t_laneskinds() {
  eval "$(grep '^LANE' "$SRC/lib/control.sh")"; . "$SRC/lib/cardlanes.sh"
  local got want='["issue","test","followup","red","release","hand","hand","heal","heal","hand","release","test","issue","issue"]'
  got=$(jq -nc --arg fu conveyor-followup "$CARDKIND"'[{title: "x", labels: [{name: "bug"}]}, {title: "Flaky test: a fails at random"},
    {label: "Review follow-up of #4", labels: ["conveyor-followup"]}, {mainRed: "abc"}, {body: "Do it.\n  Release fix: 1.2.0\n"}, {branch: "b"}, {label: "Branch: b"},
    {label: "Self-heals batch: area:engine"}, {body: "Conveyor'"'"'s self-heals list holds the findings below, of x."},
    {label: "Branch: b", body: "Release fix: 1.0"}, {body: "Release fix: 1.0", labels: ["conveyor-followup"], file: "a.test.sh"},
    {file: "a.test.sh", labels: ["conveyor-followup"]}, {number: 3, labels: [{name: "conveyor-followup"}]},
    {label: "Split part of #4", labels: ["conveyor-followup"]}] | map(cardkind($fu))')
  [ "$got" = "$want" ] || fail "the kinds were $got, not $want"
}

# Bug: a free lane took a card its kinds do not name, or one of a later kind in its order while one of its first was
# queued. laneplan() is called with the record, the lanes held and the kinds queued, as the pick calls it.
t_laneplan() {
  eval "$(grep '^LANE' "$SRC/lib/control.sh")"; export CAP0=6; . "$SRC/lib/cardlanes.sh" # CAP0: the seed's cap, read by lanejq()
  local r rec
  lplan() { r=$(lanejq "$1" "$2" "$3" | jq -c "$4") || fail "laneplan failed for $1 $2 $3"; }
  rec='{"cap":3,"lanes":[[],["test","red"]]}'
  # A kind a lane names starts there, not on the open lane 1; the lane's first kind queued goes before its second.
  lplan "$rec" '[]' '["issue","red","test"]' '[.of.test, .of.red, .of.issue, .take]'
  [ "$r" = '[2,1,1,["issue","followup","test","red","release","hand","heal"]]' ] || fail "$rec with test and red queued: $r, not test on Card 2 and the rest on the open Card 1"
  [ "$(jq -c '.of.red' <<<"$(lanejq "$rec" '[1,3]' '["red","test"]')")" = null ] || fail "$rec, Card 2 alone free, test and red queued: red was started, not test first"
  [ "$(jq -c '.of.red' <<<"$(lanejq "$rec" '[1,3]' '["red","issue"]')")" = 2 ] || fail "$rec, Card 2 alone free, red queued and no test: red did not start on Card 2"
  # Its kinds not queued: it stays free, or with laneLend it lends itself, after an open lane.
  lplan "$rec" '[1,3]' '["issue"]' '.take'; [ "$r" = '[]' ] || fail "$rec, Card 2 alone free, only an issue queued: it started $r"
  lplan '{"cap":3,"lanes":[[],["test"]],"laneLend":true}' '[1,3]' '["issue"]' '.of.issue'; [ "$r" = 2 ] || fail "lend on, Card 2 alone free, only an issue queued: the issue went to $r"
  lplan '{"cap":3,"lanes":[[],["test"]],"laneLend":true}' '[]' '["issue"]' '.of.issue'; [ "$r" = 1 ] || fail "lend on, every lane free: the issue went to $r, not the open Card 1"
  # No lanes: every lane open, nothing read of the queue; one card at once, or a lane past the record's list, is open too.
  lplan '{"cap":3}' '[1]' null '[.narrow, .of.issue]'; [ "$r" = '[false,2]' ] || fail "no lanes, Card 1 held: $r"
  lplan '{"cap":1,"lanes":[["test"]]}' '[]' null '[.narrow, .of.issue]'; [ "$r" = '[false,1]' ] || fail "one card at once with lanes: $r, not the one lane open"
  # Every lane held (a card that lands keeps its lane, off the cap's count): with kinds on a lane nothing starts; with
  # every lane open the pick is today's.
  lplan '{"cap":2,"lanes":[["issue"],["test"]]}' '[1,2]' null '.narrow'; [ "$r" = true ] || fail "lanes set, both held: narrow $r, so a card would start on no lane"
  lplan '{"cap":2}' '[1,2]' null '.narrow'; [ "$r" = false ] || fail "no lanes, both held: narrow $r"
  lplan '{"cap":10,"lanes":[["test"],["test"],["test"],["test"],["test"],["test"],["test"],["test"]]}' '[]' '["issue"]' '.of.issue'
  [ "$r" = 9 ] || fail "10 cards at once, the 8 lanes test only: the issue went to $r, not the open Card 9"
}

# The command the Board sends: lanes are written in the order given, a bad list changes nothing, lend turns on and
# off, and a lower cap drops the lanes past it.
t_lanesctl() {
  setup '[]'
  local out
  loop control lanes '[[],["test","red"],["issue"]]' > /dev/null || fail "control lanes refused a good list"
  [ "$(jq -c .lanes "$ST/control.json")" = '[[],["test","red"],["issue"]]' ] || fail "lanes not written as given: $(jq -c .lanes "$ST/control.json")"
  for bad in '[["test","test"]]' '[["nope"]]' "$(jq -nc '[range(101) | []]')" '{"a":1}' '[[]] [[]]' '[[1]]'; do
    out=$(loop control lanes "$bad" 2>&1); [ $? = 2 ] && grep -q 'nothing changed' <<<"$out" || fail "control lanes $bad was not refused: $out"
  done
  [ "$(jq -c .lanes "$ST/control.json")" = '[[],["test","red"],["issue"]]' ] || fail "a refused list changed the lanes: $(jq -c .lanes "$ST/control.json")"
  loop control lanes lend on > /dev/null && [ "$(jq -c .laneLend "$ST/control.json")" = true ] || fail "control lanes lend on did not set laneLend"
  loop control lanes lend off > /dev/null && [ "$(jq -c .laneLend "$ST/control.json")" = false ] || fail "control lanes lend off did not clear laneLend"
  loop control cap 2 > /dev/null && [ "$(jq -c .lanes "$ST/control.json")" = '[[],["test","red"]]' ] || fail "cap 2 kept the lanes past it: $(jq -c .lanes "$ST/control.json")"
  loop control cap 4 > /dev/null && [ "$(jq -c .lanes "$ST/control.json")" = '[[],["test","red"]]' ] || fail "cap 4 changed the lanes: $(jq -c .lanes "$ST/control.json")"
}

# Bug: the Board's setup Next checked the lanes of its snapshot, then sent cap off. A `control lanes` saved after that
# snapshot gave Card 8 kinds, and cap off cut it to six lanes. Next now sends `cap off keep`: the host checks the
# record it holds and changes nothing when the cap would cut a lane with kinds; open lanes past it are cut as before.
t_capkeep() {
  setup '[]'
  local out x
  loop control cap 8 > /dev/null && loop control lanes '[[],[],[],[],[],[],[],["test"]]' > /dev/null || fail "cap 8 and the lanes were refused"
  for x in off 7; do
    out=$(loop control cap "$x" keep 2>&1); [ $? = 2 ] && grep -q 'it would cut the kinds of Card 8 (control lanes); nothing changed' <<<"$out" \
      || fail "control cap $x keep with Card 8 at test was not refused: $out"
  done
  [ "$(jq -c '[.cap, .lanes]' "$ST/control.json")" = '[8,[[],[],[],[],[],[],[],["test"]]]' ] || fail "a refused cap keep changed the record: $(jq -c '[.cap, .lanes]' "$ST/control.json")"
  for x in 'off kept' 'off keep keep' 'keep off'; do
    # shellcheck disable=SC2086 # each word is one argument
    out=$(loop control cap $x 2>&1); [ $? = 2 ] && grep -q usage <<<"$out" || fail "control cap $x was not refused with the usage: $out"
  done
  loop control cap 8 keep > /dev/null || fail "control cap 8 keep, which cuts nothing, was refused"
  loop control lanes '[[],[],[],[],[],[],[],[]]' > /dev/null && loop control cap off keep > /dev/null || fail "control cap off keep with open lanes was refused"
  [ "$(jq -c '[.cap, (.lanes | length)]' "$ST/control.json")" = '[null,6]' ] || fail "cap off keep with open lanes did not cut them to six: $(jq -c '[.cap, .lanes]' "$ST/control.json")"
  loop control lanes '[]' > /dev/null && loop control cap 3 keep > /dev/null || fail "control cap 3 keep with no lanes listed was refused"
  # Bug it catches: a check that read .lanes with no default failed on a new project's record, whose defaults have no lanes key.
  jq -c 'del(.lanes)' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the lanes key could not be taken out"
  out=$(loop control cap off keep 2>&1) && [ "$(jq -c '[.cap, has("lanes")]' "$ST/control.json")" = '[null,false]' ] \
    || fail "control cap off keep on a control record with no lanes key was refused, or wrote lanes: $out $(cat "$ST/control.json")"
}

# Bug: the Rules tab's Undo of a Lanes change sent the lanes from before it, and the host wrote them whole, so a
# `control lanes` saved after the change (Card 3 to red) was overwritten, even one the Board had not read yet. The Undo
# now sends `lanes <list> from <the lanes its change left>`: the host checks the record it holds under the lock and
# changes nothing when the lanes changed since.
t_lanesfrom() {
  setup '[]'
  local out x
  loop control cap 2 > /dev/null && loop control lanes '[["issue"],[],["test"]]' > /dev/null || fail "cap 2 and the lanes were refused"
  loop control lanes '[["issue"],[],["red"]]' > /dev/null || fail "control lanes after the Board's change was refused"
  out=$(loop control lanes '[[],[],["test"]]' from '[["issue"],[],["test"]]' 2>&1); [ $? = 2 ] && grep -q 'they changed since; nothing changed' <<<"$out" \
    || fail "control lanes '[[],[],[\"test\"]]' from '[[\"issue\"],[],[\"test\"]]' over [[\"issue\"],[],[\"red\"]] was not refused: $out"
  [ "$(jq -c .lanes "$ST/control.json")" = '[["issue"],[],["red"]]' ] || fail "a refused lanes from changed the lanes: $(jq -c .lanes "$ST/control.json")"
  loop control lanes '[[],[],["red"]]' from '[["issue"],[],["red"]]' > /dev/null && [ "$(jq -c .lanes "$ST/control.json")" = '[[],[],["red"]]' ] \
    || fail "control lanes '[[],[],[\"red\"]]' from the lanes held did not write them: $(jq -c .lanes "$ST/control.json")"
  # A record that lists no lanes holds [] (all open).
  jq 'del(.lanes)' "$ST/control.json" > "$T/$CASE/c" && mv "$T/$CASE/c" "$ST/control.json"
  loop control lanes '[["test"]]' from '[]' > /dev/null && [ "$(jq -c .lanes "$ST/control.json")" = '[["test"]]' ] \
    || fail "control lanes '[[\"test\"]]' from '[]' over a record with no lanes did not write them: $(jq -c .lanes "$ST/control.json")"
  out=$(loop control lanes '[[]]' from '[["nope"]]' 2>&1); [ $? = 2 ] || fail "control lanes '[[]]' from '[[\"nope\"]]' was not refused: $out"
  out=$(loop control lanes '[[]]' from 2>&1); [ $? = 2 ] || fail "control lanes '[[]]' from was not refused: $out"
  out=$(loop control lanes '[[]]' to '[["test"]]' 2>&1); [ $? = 2 ] || fail "control lanes '[[]]' to '[[\"test\"]]' was not refused: $out"
  out=$(loop control lanes '[[]]' from '[["test"]]' '[[]]' 2>&1); [ $? = 2 ] || fail "control lanes '[[]]' from '[[\"test\"]]' '[[]]' was not refused: $out"
  [ "$(jq -c .lanes "$ST/control.json")" = '[["test"]]' ] || fail "a refused shape changed the lanes: $(jq -c .lanes "$ST/control.json")"
}

# Bug: a Board Lanes edit sent the whole list it drew, and `control lanes` replaced the saved list with it. At cap 2
# with `[[],[],["test"]]` saved, GitHub issues on Card 1 sent two lanes and Card 3's Test fixes was lost; at cap 3, a
# `control lanes` saved after the Board's snapshot was lost the same way. The Board now sends only the lanes it
# changes (`control lanes edit`, null for each other lane): the host keeps each other lane as the record it holds has it.
t_lanesedit() {
  setup '[]'
  local out x
  # shellcheck disable=SC2329 # called below
  lanes() { jq -c .lanes "$ST/control.json"; }
  loop control cap 2 > /dev/null && loop control lanes '[[],[],["test"]]' > /dev/null || fail "cap 2 and the lanes were refused"
  loop control lanes edit '[["issue"],null]' > /dev/null && [ "$(lanes)" = '[["issue"],[],["test"]]' ] \
    || fail "at cap 2, control lanes edit '[[\"issue\"],null]' did not keep Card 3's Test fixes: $(lanes)"
  loop control lanes edit '[[],null]' > /dev/null && [ "$(lanes)" = '[[],[],["test"]]' ] \
    || fail "the Undo, control lanes edit '[[],null]', did not keep Card 3's Test fixes: $(lanes)"
  # The snapshot the Board drew at cap 3 has three open lanes; Card 3 gets Test fixes after it, before the edit.
  loop control cap 3 > /dev/null && loop control lanes '[[],[],[]]' > /dev/null && loop control lanes '[[],[],["test"]]' > /dev/null || fail "cap 3 and the lanes were refused"
  loop control lanes edit '[["issue"],null,null]' > /dev/null && [ "$(lanes)" = '[["issue"],[],["test"]]' ] \
    || fail "control lanes edit '[[\"issue\"],null,null]', from a snapshot older than Card 3's Test fixes, lost it: $(lanes)"
  # A move changes both lanes; lanes past the record's are open, and the open ones sent past it are saved.
  loop control lanes '[["red"],["issue"],["test"]]' > /dev/null
  loop control lanes edit '[["issue"],["red"]]' > /dev/null && [ "$(lanes)" = '[["issue"],["red"],["test"]]' ] || fail "a move from Card 1 to Card 2 was not saved: $(lanes)"
  loop control lanes '[]' > /dev/null && loop control lanes edit '[null,["heal"],[]]' > /dev/null && [ "$(lanes)" = '[[],["heal"],[]]' ] || fail "an edit with no lanes saved did not save it: $(lanes)"
  loop control lanes '[["test"]]' > /dev/null
  for x in '[]' '[["nope"]]' '[["test","test"]]' '[1]' '{"a":1}' 'null' 'not json' "[$(printf 'null,%.0s' {1..100})null]"; do
    out=$(loop control lanes edit "$x" 2>&1); [ $? = 2 ] || fail "control lanes edit $x was not refused: $out"
  done
  for x in 'edit' 'edit [[]] [[]]' '[[]] [[]]'; do
    # shellcheck disable=SC2086 # each word is one argument
    out=$(loop control lanes $x 2>&1); [ $? = 2 ] && grep -q usage <<<"$out" || fail "control lanes $x was not refused with the usage: $out"
  done
  [ "$(lanes)" = '[["test"]]' ] || fail "a refused control lanes edit changed the lanes: $(lanes)"
}

# Bug: the Rules tab's Undo of a Lanes edit (`lanes edit`) was sent as `lanes edit from <lanes>`, with its lanes lost,
# as the host took `from` only after a whole list. The Undo is `lanes edit <list> from <the lanes its edit left>`: the
# host saves it only while it holds those lanes, so a `control lanes` saved since (Card 1 to red) is not overwritten.
t_laneseditfrom() {
  setup '[]'
  local out x
  # shellcheck disable=SC2329 # called below
  lanes() { jq -c .lanes "$ST/control.json"; }
  loop control cap 2 > /dev/null && loop control lanes '[["issue"],[],["test"]]' > /dev/null || fail "cap 2 and the lanes were refused"
  loop control lanes '[["red"],[],["test"]]' > /dev/null || fail "control lanes after the Board's edit was refused"
  out=$(loop control lanes edit '[[],null]' from '[["issue"],[],["test"]]' 2>&1); [ $? = 2 ] && grep -q 'they changed since; nothing changed' <<<"$out" \
    || fail "control lanes edit '[[],null]' from '[[\"issue\"],[],[\"test\"]]' over [[\"red\"],[],[\"test\"]] was not refused: $out"
  [ "$(lanes)" = '[["red"],[],["test"]]' ] || fail "a refused lanes edit from changed the lanes: $(lanes)"
  loop control lanes edit '[[],null]' from '[["red"],[],["test"]]' > /dev/null && [ "$(lanes)" = '[[],[],["test"]]' ] \
    || fail "control lanes edit '[[],null]' from the lanes held did not save Card 1 and keep Card 3: $(lanes)"
  out=$(loop control lanes edit '[[]]' from '[["nope"]]' 2>&1); [ $? = 2 ] || fail "control lanes edit '[[]]' from '[[\"nope\"]]' was not refused: $out"
  for x in 'edit [[]] from not-json' 'edit [[]] from' 'edit [[]] to [[]]' 'edit [[]] from [[]] [[]]'; do
    # shellcheck disable=SC2086 # each word is one argument
    out=$(loop control lanes $x 2>&1); [ $? = 2 ] || fail "control lanes $x was not refused: $out"
  done
  [ "$(lanes)" = '[[],[],["test"]]' ] || fail "a refused lanes edit from changed the lanes: $(lanes)"
}

# Bug: every place on the belt took the next card of any kind. With Card 1 held, the free Card 2 runs test fixes, then
# release fixes: the flaky-test issue #6 starts on it before the older #5 and the release fix #7. With the order
# turned round, #7 starts there. Each picked line names its lane and kind, and passes the record check.
t_lanespick() {
  kindsqueue
  ctlset '.cap = 2 | .lanes = [[], ["test", "release"]]'
  lanepick '[1]' > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(pickline 'issue, lane, cardKind')" = '{"issue":6,"lane":2,"cardKind":"test"}' ] || fail "Card 2 (test, release) started $(pickline 'issue, lane, cardKind'), not #6 on lane 2"
  ctlset '.lanes = [[], ["release", "test"]]'
  lanepick '[1]' > /dev/null || fail "the second pick failed: $(cat "$T/$CASE/err")"
  [ "$(pickline 'issue, lane, cardKind')" = '{"issue":7,"lane":2,"cardKind":"release"}' ] || fail "Card 2 (release, test) started $(pickline 'issue, lane, cardKind'), not #7"
  # Nothing of its kinds left: Card 2 stays free, and the plain #5 waits for its lane.
  [ -z "$(lanepick '[1]')" ] && [ "$(st 'select(.step == "picked") | .issue' | wc -l)" = 2 ] || fail "Card 2 started a card no kind of it names: $(st 'select(.step == "picked") | .issue')"
  recok "$ST/cards.jsonl" "the pick with lanes"
}

# Bug: the record kept at most 8 lanes, so with 9 cards at once `control lanes` refused a 9th lane and the pick took
# Card 9 as open: with Cards 1 to 8 held, it started the plain #5 there, not the flaky-test #6 its kind names.
t_lanesnine() {
  kindsqueue
  loop control cap 9 > /dev/null || fail "control cap 9 failed"
  loop control lanes '[[],[],[],[],[],[],[],[],["test"]]' > /dev/null 2> "$T/$CASE/ctlerr" || fail "control lanes refused 9 lanes at a cap of 9: $(cat "$T/$CASE/ctlerr")"
  [ "$(jq -c '.lanes[8]' "$ST/control.json")" = '["test"]' ] || fail "Card 9's kinds were not written: $(jq -c .lanes "$ST/control.json")"
  lanepick '[1,2,3,4,5,6,7,8]' > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(pickline 'issue, lane, cardKind')" = '{"issue":6,"lane":9,"cardKind":"test"}' ] || fail "Card 9 (test) started $(pickline 'issue, lane, cardKind'), not #6 on lane 9"
}

# With laneLend off, a lane none of whose kinds is queued stays free; with it on, it starts the next card of any kind.
t_laneslend() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  ctlset '.cap = 2 | .lanes = [[], ["test"]]'
  [ -z "$(lanepick '[1]')" ] || fail "Card 2 (test fixes) started #5 with laneLend off"
  ctlset '.laneLend = true'
  lanepick '[1]' > /dev/null && [ "$(pickline 'issue, lane')" = '{"issue":5,"lane":2}' ] || fail "laneLend on: Card 2 did not lend itself to #5: $(pickline 'issue, lane') $(cat "$T/$CASE/err")"
}

# No lanes key: the pick is today's, the first issue in pick order on the first free lane; a pick outside the loop's
# lanes (no LANESHELD: past the cap, a run by hand) names no lane.
t_lanesopen() {
  kindsqueue
  lanepick '[1,2]' > /dev/null && [ "$(pickline 'issue, lane, cardKind')" = '{"issue":5,"lane":3,"cardKind":"issue"}' ] || fail "no lanes, Cards 1 and 2 held: $(pickline 'issue, lane, cardKind') $(cat "$T/$CASE/err")"
  lanefn pick '' '' "$(cat "$STUB/issues.json")" > /dev/null && [ "$(pickline 'issue, lane, cardKind')" = '{"issue":6,"lane":null,"cardKind":null}' ] \
    || fail "a pick with no lanes given named a lane: $(pickline 'issue, lane, cardKind') $(cat "$T/$CASE/err")"
}

# A card with no GitHub issue starts only on a lane of its kind: the Tests page card (test) waits while Card 1 (GitHub
# issues) is the free one, and #5 starts there; with Card 2 (test fixes) free, the card starts on it.
t_lanescards() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", card: null}]}' > "$ST/testactions/cards.json"
  ctlset '.cap = 2 | .lanes = [["issue"], ["test"]]'
  lanepick '[2]' > /dev/null && [ "$(pickline 'issue, lane, cardKind')" = '{"issue":5,"lane":1,"cardKind":"issue"}' ] || fail "Card 1 (issues) free: $(pickline 'issue, lane, cardKind') $(cat "$T/$CASE/err")"
  lanepick '[1]' > /dev/null && [ "$(pickline 'issue, lane, cardKind, testFile')" = '{"issue":0,"lane":2,"cardKind":"test","testFile":"f.test.sh"}' ] \
    || fail "Card 2 (test fixes) free: $(pickline 'issue, lane, cardKind, testFile') $(cat "$T/$CASE/err")"
}

# Bug it catches: the Board could not show where a card runs, or work out where a queued card would start: the
# snapshot gave no lane and kind of a card on the belt, and no kind of a queued issue or card with no GitHub issue.
t_lanessnap() {
  kindsqueue
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", id: "c20261101T000050-p-0", card: null},
    {title: "Land branch b", body: "Land it.", label: "Branch: b", time: "2026-11-01T00:00:01Z", id: "c20261101T000100-p-0", card: null},
    {title: "Land branch b", body: "Land it again.", label: "Branch: b", time: "2026-11-01T00:00:02Z", id: "c20261101T000101-p-0", card: null}]}' > "$ST/testactions/cards.json"
  ctlset '.cap = 2 | .lanes = [[], ["test"]]'
  lanepick '[1]' > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  # The picked line names the entry it was picked from, which the snapshot reads below.
  [ "$(pickline 'entry')" = '{"entry":"c20261101T000050-p-0"}' ] || fail "the Tests page card's picked line: $(pickline 'entry, title')"
  local out
  # A main-red fix no lane started (Card 1, open, held): the pick starts it ahead of the queue once a lane is free, so
  # the snapshot lists it (queue.red) for the Rules tab's lanes. One whose card is on the belt is not listed; one whose
  # card was given back (retried: no line of it is left) is. Bug it catches: that one emptied the whole list.
  jq -cn --arg c "$(st 'select(.step == "picked") | .card' | tail -n 1)" '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]},
    {sha: "2222222222222222222222222222222222222222", cases: [{case: "y.test.sh: t_y", file: "y.test.sh"}], card: $c},
    {sha: "3333333333333333333333333333333333333333", cases: [{case: "z.test.sh: t_z", file: "z.test.sh"}], card: "c20261101T000000-p-0"}]}' > "$ST/mainred.json"
  out=$(loop snapshot --fresh) || fail "no snapshot"
  [ "$(jq -c '.queue.red' <<<"$out")" = '[{"title":"Main is red: x.test.sh: t_x","sha":"1111111111111111111111111111111111111111"},{"title":"Main is red: z.test.sh: t_z","sha":"3333333333333333333333333333333333333333"}]' ] || fail "the snapshot's main-red fixes queued: $(jq -c '.queue.red' <<<"$out")"
  [ "$(jq -c '[.belt[] | [.lane, .cardKind]], [.queue.order[] | [.issue, .cardKind]], [.queue.cards[] | [.title, .cardKind]]' <<<"$out" | jq -sc .)" \
    = '[[[2,"test"]],[[5,"issue"],[6,"test"],[7,"release"]],[["Land branch b","hand"],["Land branch b","hand"]]]' ] \
    || fail "the snapshot's lanes and kinds: belt $(jq -c '.belt' <<<"$out") queue $(jq -c '.queue.order, .queue.cards' <<<"$out")"
  # Bug it catches: a card with no GitHub issue picked after the kept snapshot joined its belt and stayed in its
  # waiting cards (queue.cards) or main-red fixes (queue.red), so the Rules tab gave it a second lane. The first
  # land-branch entry starts now under a new id, and the fix of x with a case more in its title (one failed on its
  # commit after the build); the kept snapshot is read (its lock held: no build replaces it) with them. Bug it catches:
  # by title, the fix of x stayed queued, and the second land-branch entry (the same title, not started) left.
  local t lk now; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
  jq -cn --arg t "$now" '{card: "c20261101T000200-p-0", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Land branch b", noIssue: "Branch: b", entry: "c20261101T000100-p-0", lane: 1},
    {card: "c20261101T000300-p-0", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Main is red: x.test.sh: t_x, x.test.sh: t_w", mainRed: "1111111111111111111111111111111111111111"}' >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(loop snapshot) || fail "the reader exited non-zero"
  exec {lk}>&-
  [ "$(jq -c '[(.recordsNow.started | length), [.queue.cards[].card], [.queue.red[].sha]]' <<<"$out")" = '[2,["c20261101T000101-p-0"],["3333333333333333333333333333333333333333"]]' ] \
    || fail "the kept snapshot with the land-branch card and the fix of x started since: started $(jq -c '.recordsNow.started' <<<"$out") queue $(jq -c '.queue.cards, .queue.red' <<<"$out")"
  loop snapshot --fresh > /dev/null || fail "the snapshot after the read exited non-zero"
}

# The main-red fix card goes ahead of the queue only on a lane that runs main-red fixes.
t_lanesred() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]}]}' > "$ST/mainred.json"
  ctlset '.cap = 2 | .lanes = [["issue"], ["red"]]'
  lanepick '[2]' > /dev/null && [ "$(pickline 'issue, lane')" = '{"issue":5,"lane":1}' ] || fail "Card 1 (issues) free with main red: $(pickline 'issue, lane, mainRed') $(cat "$T/$CASE/err")"
  lanepick '[1]' > /dev/null && [ "$(pickline 'lane, cardKind, red: (.mainRed != null)')" = '{"lane":2,"cardKind":"red","red":true}' ] \
    || fail "Card 2 (main-red fixes) free: $(pickline 'issue, lane, cardKind, mainRed') $(cat "$T/$CASE/err")"
}
# Bug it catches: a push block's entry (no case) stayed in queue.red, and so in queue.unserved as a red card no lane
# takes, after its commit was pushed by hand, while redpick() drops that entry and starts no card. Commit a is on
# origin, b is not: only b's push block is queued.
t_lanesredpushed() {
  local a b
  setup '[]'; : > "$ST/cards.jsonl"
  a=$(git -C "$R" rev-parse HEAD) && git -C "$R" commit -q --allow-empty -m b && b=$(git -C "$R" rev-parse HEAD) || fail "commit b could not be made"
  jq -cn --arg a "$a" --arg b "$b" '{reds: [{sha: $a, cases: [], push: {check: "typecheck", card: "c1", issue: 1}}, {sha: $b, cases: [], push: {check: "typecheck", card: "c2", issue: 2}}]}' > "$ST/mainred.json"
  fx_in 'cd "$R" && redqueued | jq -c "map(.sha)"'
  [ "$(cat "$T/$CASE/run.out")" = "[\"$b\"]" ] || fail "redqueued with push blocks at $a (on origin) and $b (not pushed): $(cat "$T/$CASE/run.out")"
}

# The loop's pick turn (turnpick(), lib/run.sh, with run()'s variables as t_locklimit sets them; cardrun() only says
# what it starts) below the cap 2: cA, of #9, holds Card 1 and waits on #5 (urgent: the urgent pick takes only a
# retried issue, and #5's earlier card was retried). The lanes are <lanes>, else Card 1 GitHub issues and Card 2 test
# fixes. The same-file check's model is LANECMD, else a command that keeps the prompt and answers NONE. With LANDING
# set, cC, of #8, holds Card 2 and lands: offcap() leaves it out of the cap's count (building), not out of mine. With
# TURNONLY set, the run is limited by --only to it (ONLY, set after the engine's files are sourced: lib/paths.sh sets it '').
laneturn() { # <urgent> [<lanes>]
  local a b='' m lanes=${2:-'[["issue"], ["test"]]'}
  ctlset ".cap = 2 | .lanes = $lanes"; heldline cA 9 1; heldline c20261101T000000-p-5 5 1 "$ST/retried.jsonl"
  sleep 60 & a=$! # sleep: a live process stands in for cA (lanestaken() asks kill -0); it is killed, not waited on
  m="['$a']='cA 9'"
  if [ -n "${LANDING:-}" ]; then
    heldline cC 8 2; mkdir -p "$T/$CASE/cards" && echo land > "$T/$CASE/cards/cC.nocap"
    sleep 60 & b=$! # sleep: a live process stands in for cC, as for cA
    m+=" ['$b']='cC 8'"
  fi
  fx_in 'CONVEYOR_OVERLAP_CMD=${LANECMD:-$(asknone)}; cardrun() { echo "started: $2"; }
    ONLY='"${TURNONLY:-}"' asking=1 urgent='"$1"' red="" building=1 cap=2 left=5 pct="" running=1 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=('"$m"'); turnpick; wait'
  kill "$a" $b 2>/dev/null
}
# Bugs it catches: the turn gave the lanes its cards hold to its pick below the cap and to nothing else. The urgent
# pick started the plain #5 while only the test lane was free, and the same-file check judged #5, the oldest, not the
# flaky-test #6 the free lane starts, which the pick then started unjudged. With lend on, the urgent pick saw only
# the urgent #5 queued, so Card 2 lent itself to #5 while #6, a test fix, was queued. The turn starts #6 on Card 2,
# judged.
t_lanesturn() {
  kindsqueue; ctlset '.laneLend = true'; laneturn '[5]'
  [ "$(cat "$T/$CASE/run.out")" = 'started: 6' ] && [ "$(pickline 'issue, lane')" = '{"issue":6,"lane":2}' ] \
    || fail "Card 1 (issues) held by cA waiting on #5, Card 2 (test fixes) free: $(cat "$T/$CASE/run.out") $(pickline 'issue, lane')"
  grep -q '^#6 Flaky test' "$T/$CASE/asked" && ! grep -q '^#5 ' "$T/$CASE/asked" || fail "the same-file check did not judge #6 alone: $(cat "$T/$CASE/asked" 2>&1)"
}
# Bug it catches: an urgent card no free lane runs never started while the free lanes had nothing to start, and the
# card that waits on it waited for ever. With only #5 queued, the turn starts #5 past the lanes, on none.
t_lanesurgent() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  laneturn '[5]'
  [ "$(cat "$T/$CASE/run.out")" = 'started: 5' ] && [ "$(pickline 'issue, lane')" = '{"issue":5,"lane":null}' ] \
    || fail "cA waits on #5, no other card queued, Card 2 (test fixes) free: $(cat "$T/$CASE/run.out") $(pickline 'issue, lane')"
}
# Bug it catches: a card gave up its lane when it began to land, so the turn gave the lane to a second card, and a
# landing that failed (main moved) sent the first back to work (caphold(), lib/cardland.sh) on it too: two cards named
# Card 2. cA holds Card 1 (test fixes, none queued) and cC lands on Card 2 (GitHub issues): the queued #5 waits.
t_lanesheld() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  LANDING=1 laneturn '' '[["test"], ["issue"]]'
  ! grep -q '^started:' "$T/$CASE/run.out" && [ "$(st 'select(.step == "picked") | .issue' | tr '\n' ' ')" = '9 8 ' ] \
    || fail "cC lands on Card 2 (issues), cA on Card 1 (test fixes), #5 queued: $(cat "$T/$CASE/run.out") $(pickline 'issue, lane')"
}
# Bug it catches: the lanes changed while the same-file check's model judged the issue the free lane starts, and the
# pick after it read the new order and started an issue the check never judged. The model turns Card 2's order round
# (test fixes, then GitHub issues, to GitHub issues first) before it answers: the check judged the flaky-test #6, and
# the plain #5 would start unjudged. Nothing starts this turn.
t_laneschanged() {
  kindsqueue
  LANECMD="cat > /dev/null; jq -c '.lanes = [[\"issue\"], [\"issue\", \"test\"]]' \"$ST/control.json\" > \"$ST/control.new\" && mv \"$ST/control.new\" \"$ST/control.json\"; echo NONE" \
    laneturn '' '[["issue"], ["test", "issue"]]'
  [ "$(jq -c '.lanes[1]' "$ST/control.json")" = '["issue","test"]' ] || fail "the model's command did not change the lanes: $(jq -c .lanes "$ST/control.json")"
  ! grep -q '^started:' "$T/$CASE/run.out" && [ "$(st 'select(.step == "picked") | .issue')" = 9 ] && grep -q 'the lanes changed after the same-file check' "$T/$CASE/run.out" \
    || fail "the lanes turned round during the check of #6: $(cat "$T/$CASE/run.out") $(pickline 'issue, lane')"
}
# Bug it catches: the same-file check, outside the records' lock, gave back a blocked Tests page card due for its retry
# (retry() rewrites the card records) as it read the kinds queued for a free lane: a line another card added between
# the copy and the rewrite was lost. The check leaves the records as they were; the pick, under the lock, gives it back.
t_lanesprobe() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  local before c=c20261101T000100-p-0
  ctlset '.cap = 2 | .lanes = [[], ["test"]]'; heldline cA 9 1; heldline "$c" 0 2
  jq -c --arg c "$c" 'if .card == $c then .testFile = "f.test.sh" else . end' "$ST/cards.jsonl" > "$ST/cards.new" && mv "$ST/cards.new" "$ST/cards.jsonl" || fail "the picked line could not be written"
  jq -cn --arg c "$c" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "tests: failed"}' >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$c" '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", card: $c}]}' > "$ST/testactions/cards.json"
  before=$(cat "$ST/cards.jsonl")
  LANESHELD='[1]' lanefn overlap "$(cat "$STUB/issues.json")" '' "$(cat "$ST/control.json")"
  [ "$(cat "$ST/cards.jsonl")" = "$before" ] || fail "the same-file check (Card 2 for test fixes free, $c blocked) changed the card records: $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/err")"
  LANESHELD='[1]' lanefn lockedfor pick pick '' '' "$(cat "$STUB/issues.json")" > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  ! grep -q "\"card\":\"$c\"" "$ST/cards.jsonl" && [ "$(pickline 'lane, testFile')" = '{"lane":2,"testFile":"f.test.sh"}' ] \
    || fail "the pick under the lock did not give $c back and start it on Card 2: $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/err")"
}
# Bug it catches: the same-file check, which gives back no card, read the queue with no test fix in it, while the pick
# under the lock gave back a Tests page card due for its retry and so read one. Card 2 (test fixes, then GitHub issues)
# then went to the test card, Card 3 started the release fix #7, and the check had judged the plain #5. The check now
# reads the card due for its retry as given back: Card 2 starts it, and the check judges #7, the issue the pick starts.
# Bug it catches too: the pick's plan (lib/pickplan.sh), outside the lock, read that card as it was, not given back, so
# its commit gave Card 2 to GitHub issues and started #5, which the check never judged. The loop's pick starts the
# card on Card 2, and its lines move out after.
t_lanesretry() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 7 2026-03-01 | jq -c '.body = "Fix it.\n\nRelease fix: 1.2.0"'))"; : > "$ST/cards.jsonl"
  local c=c20261101T000100-p-0
  ctlset '.cap = 3 | .lanes = [["issue"], ["test", "issue"], ["release"]]'; heldline cA 9 1; heldline "$c" 0 2
  jq -cn --arg c "$c" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "tests: failed"}' >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg c "$c" '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", id: $c, card: $c}]}' > "$ST/testactions/cards.json"
  CONVEYOR_OVERLAP_CMD=$(asknone) LANESHELD='[1]' lanefn overlap "$(cat "$STUB/issues.json")" '' "$(cat "$ST/control.json")"
  grep -q '^#7 ' "$T/$CASE/asked" && ! grep -q '^#5 ' "$T/$CASE/asked" \
    || fail "Card 1 held, $c due for its retry: the same-file check did not judge #7 alone: $(cat "$T/$CASE/asked" 2>&1) $(cat "$T/$CASE/err")"
  # The picked line as the engine writes a Tests page card's (testFile): retry() gives back no other card with no issue.
  jq -c --arg c "$c" 'if .card == $c and .step == "picked" then .testFile = "f.test.sh" else . end' "$ST/cards.jsonl" > "$ST/cards.new" && mv "$ST/cards.new" "$ST/cards.jsonl" || fail "the picked line could not be written"
  lanepick '[1]' > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(pickline 'lane, testFile, issue')" = '{"lane":2,"testFile":"f.test.sh","issue":0}' ] && ! grep -q "\"card\":\"$c\"" "$ST/cards.jsonl" \
    || fail "Card 1 held, $c due for its retry: the loop's pick did not start it on Card 2 and give its lines back: $(pickline 'lane, testFile, issue') $(cat "$T/$CASE/err")"
}
# --only 5's queue: #5 a plain issue, #6 a flaky-test issue outside it, a main-red fix and a Tests page card of #6.
onlyfixture() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01 | jq -c '.title = "Flaky test: a.test.sh fails at random"'))"; : > "$ST/cards.jsonl"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]}]}' > "$ST/mainred.json"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file: "a.test.sh", title: "Split the test file a.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", parent: 6}]}' > "$ST/testactions/cards.json"
}
# Bugs it catches: a run limited by --only read the kinds queued from the whole queue, the main-red fix and the Tests
# page cards it cannot start too. With both lanes for test fixes, then main-red fixes, and lend on, the flaky-test #6
# outside --only 5, a main-red fix, or a Tests page card of #6 (the look at the Tests page cards in lanequeue() read
# with ONLY cleared) kept both lanes for them, and #5 never started.
t_lanesonly() {
  onlyfixture; ctlset '.cap = 2 | .laneLend = true | .lanes = [["test", "red"], ["test", "red"]]'
  # ONLY is set after the engine's files are sourced (in the helpers lanefn calls): they set it '' (lib/paths.sh).
  onlypick() { ONLY='[5]' LANESHELD='[]' pick "$@"; }
  lanefn onlypick '' '' "$(cat "$STUB/issues.json")" > /dev/null && [ "$(pickline 'issue, lane')" = '{"issue":5,"lane":1}' ] \
    || fail "--only 5 with #6, a main-red fix and a Tests page card of #6 outside it: $(pickline 'issue, lane') $(cat "$T/$CASE/err")"
}
# Bug it catches: the loop's turn (turnpick()) did not give its urgent pick the run's --only (LANEONLY), so that pick
# read the kinds queued from the whole queue: Card 2 (test fixes, then main-red fixes, lend on) kept itself for #6 and
# the main-red fix outside --only 5, and the urgent #5 was left to the pick below the cap, after the same-file check
# (that pick reads --only, so it starts #5 on Card 2 too: the case checks that the check never ran). The turn's urgent
# pick starts #5 on Card 2.
t_lanesonlyturn() {
  onlyfixture; ctlset '.laneLend = true'
  TURNONLY='[5]' laneturn '[5]' '[["issue"], ["test", "red"]]'
  [ "$(cat "$T/$CASE/run.out")" = 'started: 5' ] && [ "$(pickline 'issue, lane')" = '{"issue":5,"lane":2}' ] && [ ! -e "$T/$CASE/asked" ] \
    || fail "--only 5, cA on Card 1 waiting on #5, Card 2 (test fixes, main-red fixes) free: the urgent pick did not start #5 on Card 2: $(cat "$T/$CASE/run.out") $(pickline 'issue, lane'), the same-file check asked: $([ -e "$T/$CASE/asked" ] && echo yes || echo no)"
}

# The queue of #1890's case: 10 lanes, none of which takes "test", two Tests page cards and one review follow-up
# queued; laneLend <true or false>.
unservedqueue() {
  setup '[]'; : > "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file: "a.test.sh", title: "Split the test file a.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", id: "c20261101T000000-p-0", card: null},
    {file: "b.test.sh", title: "Split the test file b.test.sh", body: "Split it.", time: "2026-11-01T00:00:01Z", id: "c20261101T000001-p-0", card: null},
    {title: "Review follow-up of #4", body: "Fix it.", label: "Review follow-up of #4", labels: ["conveyor-followup"], time: "2026-11-01T00:00:02Z", id: "c20261101T000002-p-0", card: null}]}' > "$ST/testactions/cards.json"
  ctlset ".cap = 10 | .lanes = [range(10) | [\"issue\", \"followup\"]] | .laneLend = $1"
}
# #1890 D1, D3. Bug it catches: 17 Tests page cards sat queued for good, as no lane took "test" and laneLend was off,
# and nothing said so. The snapshot names the kind with its count and cards (queue.unserved), and `foreman status`
# (watch-conveyor.sh --status on that snapshot) prints its line; the follow-up, which the lanes take, is not named.
t_lanesunserved() {
  local snap out want='[{"kind":"test","count":2,"cards":["c20261101T000000-p-0","c20261101T000001-p-0"]}]'
  unservedqueue false
  snap=$T/$CASE/snap.json; loop snapshot --fresh > "$snap" || fail "the snapshot failed"
  [ "$(jq -c '[.queue.cards[].cardKind]' "$snap")" = '["test","test","followup"]' ] || fail "the queued cards' kinds: $(jq -c '.queue.cards' "$snap")"
  [ "$(jq -c '.queue.unserved' "$snap")" = "$want" ] || fail "10 lanes of issue and followup, laneLend off: queue.unserved $(jq -c '.queue.unserved' "$snap"), not $want"
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  out=$(XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
  # Once: the queue's line, with no second "needs you:" copy of it from the wake's list of Needs you kinds.
  grep -qxF 'no lane takes test cards: 2 queued (Rules, Lanes)' <<<"$out" && [ "$(grep -cF 'no lane takes test cards' <<<"$out")" = 1 ] \
    && ! grep -qF 'no lane takes followup' <<<"$out" \
    || fail "foreman status (watch-conveyor.sh --status on a snapshot with queue.unserved $want) does not print the test kind's line once and alone: $out"
}
# Bug it catches: lanesunserved() named a kind an open lane takes, or the lanes past the record's list (open, at the
# default cap), or a record that does not read named nothing and said nothing.
t_lanesunfn() {
  eval "$(grep '^LANE' "$SRC/lib/control.sh")"; . "$SRC/lib/cardlanes.sh"
  local CAP0=6 got q='[{"id":"c1","kind":"test"},{"id":"c2","kind":"test"},{"id":3,"kind":"issue"}]'
  got=$(lanesunserved '{"cap":2,"lanes":[["issue"],["followup"]]}' "$q")
  [ "$got" = $'test\t2' ] || fail "lanesunserved on lanes issue and followup, queue $q: '$got', not 'test<TAB>2'"
  got=$(lanesunserved '{"cap":2,"lanes":[["issue"],[]]}' "$q")$(lanesunserved '{"lanes":[["issue"],["issue"]]}' "$q")
  [ -z "$got" ] || fail "lanesunserved with an open lane (Card 2, or Cards 3 to 6 past the list at the default cap), queue $q: '$got', not nothing"
  got=$(lanesunserved '{"lanes":' "$q" 2>&1)
  [ "$got" = 'lanesunserved: the control record does not read: no kind is named unserved' ] || fail "lanesunserved on the record '{\"lanes\":', queue $q: '$got'"
}
# #1890 D2. Bug it catches: a kind no lane names was called stuck while laneLend lets a free lane start it.
t_lanesunlend() {
  local out
  unservedqueue true
  out=$(loop snapshot --fresh) || fail "the snapshot failed"
  [ "$(jq -c '.queue.unserved' <<<"$out")" = '[]' ] || fail "10 lanes of issue and followup, laneLend on: queue.unserved $(jq -c '.queue.unserved' <<<"$out"), not []"
}
# Bug it catches: queue.unserved left out the queued GitHub issues (queue.order) and the main-red fixes (queue.red),
# so a flaky-test issue, a release fix or a main-red fix no lane takes was not named. And the kept snapshot, read while
# a new build runs, still counted the cards started since (recordsNow's started) as queued. Lanes for issues and
# follow-ups, lend off: #6 (test) and #7 (release) of the issues, the Tests page card and a main-red fix are named.
t_lanesunkept() {
  local out t lk now c=c20261101T000400-p-0 r=1111111111111111111111111111111111111111
  kindsqueue
  mkdir -p "$ST/testactions" && jq -cn --arg c "$c" '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", id: $c, card: null}]}' > "$ST/testactions/cards.json"
  jq -cn --arg r "$r" '{reds: [{sha: $r, cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]}]}' > "$ST/mainred.json"
  ctlset '.cap = 2 | .lanes = [["issue"], ["followup"]] | .laneLend = false'
  out=$(loop snapshot --fresh) || fail "no snapshot"
  [ "$(jq -c '.queue.unserved' <<<"$out")" = '[{"kind":"red","count":1,"cards":["'"$r"'"]},{"kind":"release","count":1,"cards":[7]},{"kind":"test","count":2,"cards":[6,"'"$c"'"]}]' ] \
    || fail "lanes issue and followup, lend off, issues #5 #6 #7, card $c and the fix of $r queued: queue.unserved $(jq -c '.queue.unserved' <<<"$out")"
  # #6, the Tests page card and the main-red fix start after the build; the kept snapshot is read (its lock held: no
  # build replaces it) with them. Only #7 is still queued.
  printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20)); now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
  jq -cn --arg t "$now" --arg c "$c" --arg r "$r" '{card: "c20261101T000500-p-0", issue: 6, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Flaky test: a.test.sh fails at random"},
    {card: "c20261101T000600-p-0", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Split the test file f.test.sh", testFile: "f.test.sh", entry: $c},
    {card: "c20261101T000700-p-0", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Main is red: x.test.sh: t_x", mainRed: $r}' >> "$ST/cards.jsonl"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  out=$(loop snapshot) || fail "the reader exited non-zero"
  exec {lk}>&-
  [ "$(jq -c '[(.recordsNow.started | length), .queue.unserved]' <<<"$out")" = '[3,[{"kind":"release","count":1,"cards":[7]}]]' ] \
    || fail "the kept snapshot with #6, card $c and the fix of $r started since: started $(jq -c '.recordsNow.started' <<<"$out") queue.unserved $(jq -c '.queue.unserved' <<<"$out")"
}
# Bug (issue 1906): the turn's one same-file check judged only the first issue a free lane starts, so the picks after
# it started the next ones unjudged. And (self-heals list): each issue whose kind a free lane starts was counted, with
# no lane left for it, so #5 and #6 (plain) filled a count of 2 with one issue lane free, and the turn's second pick
# started #7 (`Flaky test:`) on the test lane, unjudged. The check, as overlap() calls it (laneovl()), gives the
# issues the turn's picks take in queue order: #5 on the issue lane, then #7 on the test lane, passing over #8
# (release) and #6, whose lane #5 holds.
t_lanefirstcount() {
  setup "$(jq -cs . <(issue 5 2025-12-01) <(issue 8 2026-01-01 | jq -c '.body = "Fix it.\n\nRelease fix: 1.2.0"') <(issue 6 2026-01-02) \
    <(issue 7 2026-02-01 | jq -c '.title = "Flaky test: a.test.sh fails at random"'))"; : > "$ST/cards.jsonl"
  ctlset '.cap = 2 | .lanes = [["issue"], ["test"]]'
  local got
  got=$(LANESHELD='[]' lanefn laneovl "$(cat "$ST/control.json")" '[]' "$(cat "$STUB/issues.json")" '' 2 | tail -n +2 | tr '\n' ' ')
  [ "$got" = '5 7 ' ] || fail "laneovl ... 2 on #5 (issue), #8 (release), #6 (issue), #7 (test) with one issue and one test lane free gave '$got', not #5 and #7; $(cat "$T/$CASE/err")"
}

# <command> [<arg>...] with each reading of the queue of cards with no GitHub issue (testpick() reads it with one
# tcparents() call) written to $T/$CASE/reads, and each `card` ask of the state store, with its arguments, to $T/$CASE/asks.
tcount() {
  eval "tcparents0() $(declare -f tcparents | tail -n +2)"; eval "stdb0() $(declare -f stdb | tail -n +2)"
  tcparents() { echo read >> "$T/$CASE/reads"; tcparents0 "$@"; }
  stdb() { [ "${1:-} ${2:-}" != 'ask card' ] || echo "$*" >> "$T/$CASE/asks"; stdb0 "$@"; }
  "$@"
}
# Bugs it catches (#2096): with the lanes narrow, a pick read the queue of cards with no GitHub issue twice (in
# lanequeue() and again for its own pick), and asked the state store once for each card a `Depends on:` line names, a
# held card's too: each pick took over a minute. Three ready-looking cards whose `Depends on:` lines name cards of
# GitHub issues (#12's blocked, #11's and #13's landed), a held card that names #14's and a picked one that names
# #15's: the pick reads the queue once, asks for #11's, #12's and #13's cards in one ask and never for #14's or
# #15's, and takes a.test.sh, as it did before.
t_lanesdepsonce() {
  setup "$(issue 5 2026-01-01 | jq -cs .)"; : > "$ST/cards.jsonl"
  local d=c20261101T000000-p n asks
  ctlset '.cap = 2 | .lanes = [[], ["test"]]'; heldline cA 9 1
  for n in 11 13; do landed "$n" | jq -c --arg c "$d-$n" '.card = $c'; done >> "$ST/cards.jsonl"
  jq -cn --arg c "$d-12" '{card: $c, issue: 12, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "tests: failed"}' >> "$ST/cards.jsonl"
  # e.test.sh is picked already: its card c20261101T000300-p-0 has its lines (picked, then landed), so its `Depends on:` line is not read.
  jq -cn '{card: "c20261101T000300-p-0", issue: 0, step: "picked", time: "2026-11-01T00:03:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", title: "Split e.test.sh", testFile: "e.test.sh"},
    {card: "c20261101T000300-p-0", issue: 0, step: "landed", time: "2026-11-01T00:04:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: "", product: false}' >> "$ST/cards.jsonl"
  mkdir -p "$ST/testactions" && jq -cn --arg d "$d" '{cards: ([["b", 12], ["a", 11], ["c", 13]] | map({file: "\(.[0]).test.sh", title: "Split \(.[0]).test.sh", body: "Split it.\n\nDepends on: \($d)-\(.[1])", time: "2026-11-01T00:00:00Z"}))
    + [{file: "d.test.sh", title: "Split d.test.sh", body: "Split it.\n\nDepends on: \($d)-14", time: "2026-11-01T00:00:00Z", held: true},
       {file: "e.test.sh", title: "Split e.test.sh", body: "Split it.\n\nDepends on: \($d)-15", time: "2026-11-01T00:00:00Z", card: "c20261101T000300-p-0"}]}' > "$ST/testactions/cards.json"
  LANESHELD='[1]' lanefn lockedfor pick tcount pick '' '' "$(cat "$STUB/issues.json")" > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(pickline 'lane, testFile')" = '{"lane":2,"testFile":"a.test.sh"}' ] \
    || fail "b.test.sh waits on $d-12 (not landed), a.test.sh on $d-11 (landed): the pick took $(pickline 'lane, testFile'), not a.test.sh on Card 2; $(cat "$T/$CASE/err")"
  [ "$(wc -l < "$T/$CASE/reads")" = 1 ] || fail "one pick with the lanes narrow read the queue of cards with no GitHub issue $(wc -l < "$T/$CASE/reads") times, not once"
  asks=$(grep -e "$d-1[1-5]" "$T/$CASE/asks")
  [ "$asks" = "ask card $d-11 -- card $d-12 -- card $d-13" ] || fail "the pick asked for the cards the \`Depends on:\` lines name in these asks, not in one ask without the held card's $d-14 and the picked card's $d-15: $asks"
}
# Bug it catches (#2096): with the lanes narrow and no GitHub issue queued, the same-file check read the queue of cards
# with no GitHub issue for the lanes (lanequeue(), testpick()) before it knew that it had no issue to judge. Since
# #3113 it judges those cards itself, and read that queue again for them (self-heals entry he86739e78e10): it reads it
# once, for the kinds the free lanes start and the cards the pick starts, and the pick still takes the ready card.
t_lanesnoissue() {
  setup '[]'; : > "$ST/cards.jsonl"
  ctlset '.cap = 2 | .lanes = [[], ["test"]]'; heldline cA 9 1
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file: "a.test.sh", title: "Split a.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z"}]}' > "$ST/testactions/cards.json"
  LANESHELD='[1]' lanefn tcount overlap '[]' '' "$(cat "$ST/control.json")" || fail "the same-file check with no issue queued failed: $(cat "$T/$CASE/err")"
  [ "$(wc -l < "$T/$CASE/reads")" = 1 ] || fail "the same-file check with no issue queued read the queue of cards with no GitHub issue $(wc -l < "$T/$CASE/reads") times, not once"
  LANESHELD='[1]' lanefn lockedfor pick pick '' '' '[]' > /dev/null || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "$(pickline 'lane, testFile')" = '{"lane":2,"testFile":"a.test.sh"}' ] || fail "the pick with no issue queued took $(pickline 'lane, testFile'), not a.test.sh on Card 2; $(cat "$T/$CASE/err")"
}
# Bug it catches (#2096 review): with the lanes narrow, the same-file check judged from the card records the loop kept
# for its turn (turncards(): ASKED_K, ASKED_V) whether an issue was queued. #9 landed after they were kept: they still
# showed it on the belt and #5 waiting on it, so the check returned and the pick then started #5, unjudged beside #8.
# The check reads the live records, as the pick does, and judges #5 against #8.
# #8 is an open issue too (#2096 review): else overlapcall() cannot show it in the prompt's belt section, and a check
# that left #8 out of the prompt would pass as well.
t_lanesovllive() {
  local beltpart
  setup "$(jq -cs . <(issue 5 2026-01-01 | jq -c '.body = "Fix it.\n\nDepends on: #9"') <(issue 8 2026-01-01) <(issue 9 2026-01-01))"; : > "$ST/cards.jsonl"
  ctlset '.cap = 2 | .lanes = [[], ["issue"]]'; heldline cA 8 1; heldline cB 9 1
  # The turn keeps its records (stdbkeeps, as run() does), then #9's card lands; its issue is still open.
  # Each read of the issue queue (upread(), lib/pick.sh) is a line of $T/$CASE/reads.
  kept() { stdbkeeps; landed 9 | jq -c '.card = "cB"' >> "$ST/cards.jsonl"
    eval "upread0() $(declare -f upread | tail -n +2)"; upread() { echo read >> "$T/$CASE/reads"; upread0 "$@"; }; "$@"; }
  CONVEYOR_OVERLAP_CMD=$(asknone) LANESHELD='[1]' lanefn kept overlap "$(cat "$STUB/issues.json")" '' "$(cat "$ST/control.json")"
  grep -q '^#5 ' "$T/$CASE/asked" \
    || fail "#9 landed after the turn kept its records: the same-file check did not judge #5 beside #8: $(cat "$T/$CASE/asked" 2>&1) $(cat "$T/$CASE/err")"
  # Bug it catches: laneovl() did not key its queue (upkey UPKEY), so lanequeue() read the issue queue again.
  [ "$(wc -l < "$T/$CASE/reads")" = 1 ] || fail "the same-file check with the lanes narrow read the issue queue $(wc -l < "$T/$CASE/reads") times, not once"
  # #5 is judged against #8: the prompt's belt section shows #8, still on the belt.
  beltpart=$(sed -n '/^# The cards on the belt$/,$p' "$T/$CASE/asked")
  grep -q '^#8 ' <<<"$beltpart" \
    || fail "#9 landed after the turn kept its records: the prompt's belt section does not show #8: $beltpart"
}
