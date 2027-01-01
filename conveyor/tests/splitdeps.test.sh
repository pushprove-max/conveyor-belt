#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the split before the build (splitcheck(), lib/slices.sh) of an issue that gets a `Depends on:` line
# after its pick (depsback(), lib/pick.sh), and the close of a split's umbrella or a parent once its parts are done
# (umbrellas(), lib/slices.sh), a review follow-up's wait on its issue's split parts (testpick()), the give-back of a
# part whose sibling landed (partfree(), lib/partwait.sh) and the labels a part's retry reads (partlabels()). What must stay true: no slice is freed to build while its parent waits on an open
# dependency, the split judge's usage stays on a line when the card is given back, and a parent closes only when each
# part is closed or landed with all its Done-when items met. The helpers (slices, big, SPLIT2) are slices.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitresume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitusd.sh"

# A replacement used to put the switch and deletion in one card. Check the prompt and the wait on the switch card.
t_splitreplace() {
  local answer p
  answer=$(jq -c '.slices[0].title = "Move all callers to the new reader" | .slices[0].doneWhen = ["Only the new reader runs"]
    | .slices[1].title = "Remove the old reader and its tests" | .slices[1].doneWhen = ["The old reader is gone"]' <<<"$SPLIT2")
  slices on "$answer" "[$(big 7 | jq -c '.body |= sub("first\n- second\n- third"; "Move all callers\n- Only the new reader runs\n- Remove the old reader and its tests")')]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the rule could not be set"
  fx_in 'splitcheck c1-7 7'
  p=$(tr '\n' ' ' < "$STUB/prompt")
  [[ $p == *'fits in one slice under that limit'*'move all callers to the new code in one slice'*'Only the new code runs as soon as that slice lands'*'no callers and no fallback'* ]] &&
    [[ $p == *'A later slice must depend on the first and remove'*'the old code and its tests'*'later slice the Done-when items about the old code'* ]] ||
    fail "splitcheck did not tell the judge when to separate the switch and deletion or which slice covers removal"
  [ "$RC" = 1 ] && jq -e --argjson answer "$answer" '.cards | map(.title) == ($answer.slices | map(.title))
    and (.[0].id as $id | .[1].body | split("\n") | index("Depends on: \($id)"))' "$ST/testactions/cards.json" >/dev/null ||
    fail "splitcheck did not make the removal card wait for the switch card (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A slice that needs live approval cannot meet its Done-when items in Build.
t_splitpostbuild() {
  slices shadow "$SPLIT2" "[$(big 7)]"
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 0 ] || fail "splitcheck of #7 failed: $(cat "$T/$CASE/run.out")"
  [[ $(<"$STUB/prompt") == *'Every slice doneWhen item must be verifiable during build and test.'*'Never add or copy'*'live owner approval'*'review sign-off'*'merge or landing'* ]] \
      || fail "split prompt allows post-build gates in slice doneWhen items"
}

# A withdrawal alone made Health show a Split check row with zero checks.
t_splitwithdrawhealth() {
  setup '[]'
  fx_in 'record c7 7 split ended "{\"split\":{\"verdict\":\"ended\",\"resumed\":\"c6\",\"why\":\"Off\"}}"'
  [ "$RC" = 0 ] || fail "record withdrawal: $(cat "$T/$CASE/run.out")"
  loop health | jq -e 'has("split") and .split == null' >/dev/null \
    || fail "Health counted a withdrawal as a split check"
}

# The edit that adds `Depends on: #6` to #7 on GitHub (the stub's issues), once.
DEPS6='grep -q "Depends on: #6" "$STUB/issues.json" || { jq -c "map(if .number == 7 then .body += \"\nDepends on: #6\" else . end)" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"; }'

# Bug caught (self-heals): #7 got `Depends on: #6` while the judge split it; depsback() gave the card back, and the
# judge's usage, which only the split line carries, was on no line, so the Board priced the call at $0. The judge
# (splitcall(), stubbed with a usage) adds the line as it answers: the card is given back, and its lines in the retried
# file hold a judge line of the split with the call's tokens.
t_splitdepsjudge() {
  slices on "$SPLIT2" "[$(big 7)]"
  fx_in 'splitcall() { ans=$(cat "$STUB/answer"); model=m1; use="{\"model\":\"m1\",\"effort\":\"medium\",\"sec\":3,\"tokens\":{\"claude\":10,\"codex\":0}}"; '"$DEPS6"'; }
    read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && echo "$c" > "$STUB/card" || exit 8; splitcheck "$c" 7'
  local c; c=$(cat "$STUB/card" 2>/dev/null)
  [ "$RC" = 1 ] && grep -qF "conveyor: card $c: #7 got a Depends on line for #6 after the pick; the card is given back" "$T/$CASE/run.out" \
    || fail "splitcheck of card '$c' of #7, with Depends on: #6 added as the judge split it, did not give the card back (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c --arg c "$c" 'select(.card == $c and .step == "judge") | {of, result, model, sec, tokens}' "$ST/retried.jsonl" 2>/dev/null)" \
    = '{"of":"split","result":"ok","model":"m1","sec":3,"tokens":{"claude":10,"codex":0}}' ] \
    || fail "card $c, given back after the split judge answered, kept no judge line with the call's usage: retried $(cat "$ST/retried.jsonl" 2>&1)"
}

# The card of #7 picked and its split check run, the slices filed or made by <how> (issues or cards); the check is to
# give the card back after the filing: no split line, #7 not held, its plan unrecorded in the retried file.
givenback() { # <how>
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && echo "$c" > "$STUB/card" || exit 8; splitcheck "$c" 7'
  local c; c=$(cat "$STUB/card" 2>/dev/null)
  [ "$RC" = 1 ] && grep -qF "conveyor: card $c: #7 got a Depends on line for #6 after the pick; the card is given back" "$T/$CASE/run.out" \
    || fail "splitcheck of card '$c' of #7, with Depends on: #6 added as its first slice was made ($1), did not give the card back (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '.held // []' "$ST/control.json")" = '[]' ] && ! grep -qs '"step":"split"' "$ST/cards.jsonl" "$ST/retried.jsonl" \
    || fail "splitcheck $c 7 ($1), with Depends on: #6 added during the filing, recorded the split or held #7: held $(jq -c .held "$ST/control.json"); cards $(cat "$ST/cards.jsonl")"
  [ -n "$(jq -c --arg c "$c" 'select(.card == $c and .step == "start" and .plan != null)' "$ST/retried.jsonl" 2>/dev/null)" ] && [ -z "$(st "select(.card == \"$c\") | .step")" ] \
    || fail "card $c of #7 ($1) was not given back with its plan unrecorded: cards $(st "select(.card == \"$c\") | .step" | tr '\n' ' '); retried $(cat "$ST/retried.jsonl" 2>&1)"
}
# The next pick, as the loop's: the open issues are #7 (with its `Depends on: #6`), #6 (held by the owner, so it is not
# picked itself, and open, so #7 waits on it) and the slices the stub filed. Prints the issues of the picked lines.
repick() {
  jq -c '.held = ((.held // []) + [6] | unique)' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "#6 could not be held"
  { cat "$STUB/issues.json"; jq -cs 'map(.authorAssociation = "OWNER")' "$STUB/filed" 2>/dev/null || echo '[]'
    jq -cn '[{number: 6, title: "six", body: "x", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}]'; } | jq -cs 'add' > "$STUB/pick.json"
  fx_in 'locked pick "" "" "$(cat "$STUB/pick.json")" > /dev/null; true'
  st 'select(.step == "picked") | .issue' | tr '\n' ' '
}
# The split line #7's next card writes as it records the plan (here, the plan of card <card> itself, from its start
# line in the retried file) with the slices <split json> names.
recorded() { # <card> <split json>
  jq -c --arg c "$1" --argjson s "$2" 'select(.card == $c and .step == "start" and .plan != null) | {card: $c, issue: 7, step: "split", time: "2026-11-01T00:00:09Z",
    tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: (.plan.split + $s)}' "$ST/retried.jsonl" >> "$ST/cards.jsonl"
}

# Bug caught (self-heals): #7 got `Depends on: #6` after its first slice was filed; splitcheck() read the dependency
# only before the filing, recorded the split and held #7, so the first slice, which names no dependency of #7, could
# build while #6 was open. The stub's issue create adds the line as the first slice is filed: the card is given back
# after the filing, and the next pick (splitwait in snapshot/upnext/) takes no slice while #6 is open. Once a card of #7 records
# the plan, the pick takes the first slice: the hold was the unrecorded plan's.
t_splitdepsfiling() {
  slices on "$SPLIT2" "[$(big 7)]"
  printf '%s\n' "$DEPS6" > "$STUB/create-cmd"
  givenback issues
  [ "$(jq -s length "$STUB/filed" 2>/dev/null)" = 2 ] || fail "the split of #7 did not file its two slices: $(cat "$STUB/filed" 2>&1)"
  local p; p=$(repick)
  [ -z "$p" ] || fail "the pick after card $(cat "$STUB/card") of #7 was given back took issue(s) $p, a slice of #7 while #6, #7's new dependency, is open: $(cat "$T/$CASE/run.out")"
  recorded "$(cat "$STUB/card")" '{"filed": [100101, 100102]}'; p=$(repick)
  [ "$p" = '100101 ' ] || fail "the pick after #7's plan was recorded did not take its first slice #100101: picked '$p' $(cat "$T/$CASE/run.out")"
}

# Bugs caught (self-heals from #1724, h671e9b63eaad): after a restart moved c6's unrecorded plan to the retried records
# with #100101 and #100102 filed, holding parent #7 and closing #100101 as not planned left only the closed dependency on
# #100102, so the pick ($filing alone) could start #100102 before recovery filed #100103 and edited #100102; after
# recovery recorded split.resumed, a stale read from before the edit could still start #100102. The Board must show
# the same hold. An issue that only quotes the slice note in a fence or blockquote stays free.
t_splitresumeheld() {
  local open stale quote held='"the split of #7 that card c6 stopped filing, until a card of #7 records it or withdraws this slice"'
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopline
  loop control hold 7 >/dev/null || fail "control hold 7 failed"
  echo 100101 >> "$STUB/closed"
  # Each opened by the owner (the stub's have no author, and the pick holds those): only the split's hold keeps one back.
  quote=$(jq -c '{number: 100200, title: "Quotes a slice", body: ("```\n" + .body + "\n```\n> " + .body), labels: []}' <<<"$(sed -n 2p "$STUB/filed")")
  stale=$(jq -sc --argjson q "$quote" 'map(select(.number == 100102) | .body = "Owner note.\n" + .body) + [$q] | map(. + {authorAssociation: "OWNER"})' "$STUB/filed")
  splitboard() {
    local board expected="[[100102,$held],[100200,null]]"
    fx_in "upnext '$stale' '' all | jq -c 'map([.number, .rule]) | sort'"
    [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$expected" ] || fail "pick expected $expected: $(cat "$T/$CASE/run.out")"
    # Give the Board the same pre-edit feed even after recovery changes the live issue.
    printf '%s\n' "$stale" > "$T/$CASE/issues" || fail "could not save the stale issue list"
    board=$(CONVEYOR_GITHUB=$T/$CASE loop snapshot --fresh) || fail "snapshot of the stale issues failed"
    board=$(jq -c '.queue | (.skipped + .order) | map([.issue, .rule]) | sort' <<<"$board")
    [ "$board" = "$expected" ] || fail "Board expected $expected: $board"
  }
  splitboard
  fx_in "ONLY='[100102]' locked pick '' '' '$stale'"
  [ "$RC" = 0 ] && [ -z "$(st 'select(.step == "picked") | .issue')" ] \
    || fail "pick of #100102 while #7 is held and #100101 is closed as not planned started it before recovery (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked") | .issue')"
  loop control release 7 >/dev/null || fail "control release 7 failed"
  fx_in 'splitcheck c7-7 7'
  [ "$RC" = 1 ] && [ "$(splitline)" = '[[100103,100102],null,"c6"]' ] || fail "splitcheck c7-7 7 did not finish c6's plan (exit $RC): $(cat "$T/$CASE/run.out")"
  # The pick itself, with the open issues read before c7-7's edit: #100102 there names only the closed #100101.
  fx_in "ONLY='[100102]' locked pick '' '' '$stale'"
  [ "$RC" = 0 ] && [ -z "$(st 'select(.step == "picked") | .issue')" ] \
    || fail "pick of #100102 with $stale, read before c7-7 made it wait on #100103, started it (exit $RC): $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked") | .issue')"
  held='"the split that a later card finished, until this issue'"'"'s Depends on: lines name #100103"'
  splitboard
  open=$(jq -sc 'map(select(.number != 100101))' "$STUB/filed")
  fx_in "upnext '$open' '' all | jq -c 'map([.number, .waits, .rule])'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[100103,[],null],[100102,[100103],null]]' ] \
    || fail "upnext of $open, after c7-7 recorded the split, does not offer #100103 and #100102 waiting on it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught (self-heals): the same with Split parts' Cards with no GitHub issue (rules.splitissues false): the parts are
# cards, which testpick() (lib/testaction.sh) picks, and it read no unrecorded plan, so the first part card built while
# #6 was open. tcadd() adds the line as the first part card is made; the next pick takes no part card until a card of #7
# records the plan.
t_splitdepscards() {
  slices on "$SPLIT2" "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the rule could not be set"
  export SPLITDEPS6=$DEPS6
  fx_in 'eval "$(declare -f tcadd | sed "1s/^tcadd /sdtcadd /")"; tcadd() { sdtcadd "$@" || return; eval "$SPLITDEPS6"; }
    read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && echo "$c" > "$STUB/card" || exit 8; splitcheck "$c" 7'
  unset SPLITDEPS6
  local c ids p; c=$(cat "$STUB/card" 2>/dev/null); ids=$(jq -c '[.cards[]? | .id]' "$ST/testactions/cards.json" 2>/dev/null)
  [ "$RC" = 1 ] && [ "$(jq length <<<"$ids")" = 2 ] && grep -qF "conveyor: card $c: #7 got a Depends on line for #6 after the pick; the card is given back" "$T/$CASE/run.out" \
    || fail "splitcheck of card '$c' of #7 ($ids), with Depends on: #6 added as its first part card was made, did not make both and give the card back (exit $RC): $(cat "$T/$CASE/run.out")"
  p=$(repick)
  [ -z "$p" ] || fail "the pick after card $c of #7 was given back took issue(s) $p, a part card of #7 while #6, #7's new dependency, is open: $(cat "$T/$CASE/run.out")"
  recorded "$c" "$(jq -c '{filed: [], cards: .}' <<<"$ids")"; p=$(repick)
  [ "$p" = '0 ' ] || fail "the pick after #7's plan was recorded did not take its first part card: picked '$p' $(cat "$T/$CASE/run.out")"
}

# Bug caught (self-heals): a part (#8) landed with D2 not met keeps its issue open (Refs, the landed line's open), but
# umbrellas() read any landed line as done and closed the parent #7; so too for a split whose filed slices were never
# attached as parts. A later card of #8 that lands with every item met closes #7, so the fixture can close it.
t_splitdepsunmet() {
  setup '[]'
  landed 8 | jq -c '.open = ["D2: second"]' >> "$ST/cards.jsonl"
  fx_in "umbrellas '[{\"number\":7,\"parts\":[{\"number\":8,\"open\":true,\"ref\":\"#8\"}]}]'"
  [ ! -e "$STUB/closed" ] || fail "umbrellas closed parent #7 while its part #8 landed with D2 not met (exit $RC): $(cat "$STUB/closed") $(cat "$T/$CASE/run.out")"
  jq -cn '{card: "c1-7", issue: 7, step: "split", time: "2026-11-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {verdict: "split", why: "two parts", filed: [8]}}' >> "$ST/cards.jsonl"
  fx_in "umbrellas '[{\"number\":7}]'"
  [ ! -e "$STUB/closed" ] || fail "umbrellas closed umbrella #7 while its slice #8 landed with D2 not met (exit $RC): $(cat "$STUB/closed") $(cat "$T/$CASE/run.out")"
  landed 8 | jq -c '.card = "c2-8" | .time = "2026-11-02T00:00:00Z"' >> "$ST/cards.jsonl"
  fx_in "umbrellas '[{\"number\":7}]'"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] || fail "umbrellas did not close #7 once a later card of #8 landed with every item met (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The cards testpick() can take now, by entry id, with the open issues #7 and #8 (a look: TCPROBE=id).
# <the entry json> added to the record of the cards with no GitHub issue.
sdadd() { jq --argjson e "$1" '.cards += [$e]' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json" || fail "the entry $1 could not be added"; }
sdprobe() { fx_in "$1"'; LOCKHELD="" TCPROBE=id testpick "$(cat "$T/$CASE/iss")" | sed -n "s/^c:\([^ ]*\) .*/\1/p" | sort | tr "\n" " "'; cat "$T/$CASE/run.out"; }
# Bug caught (#3119): a review follow-up F of #7 was picked while a split part of #7 was on the belt, built beside it
# and waited at its landing on that part. F waits while part P (picked, no landed line) is in flight, and is taken
# once P lands; part Q, blocked, holds nothing; a part S queued and ready holds F too. G, a follow-up of #8, which has
# no split part, is taken all along.
t_splitdepsfollowup() {
  local p=c20261201T000000-ex-1 q=c20261201T000000-ex-2 h got
  setup '[]'; h=$(git -C "$R" rev-parse HEAD) || fail "main's head could not be read"
  printf '[%s,%s]' "$(issue 7 2026-01-01)" "$(issue 8 2026-01-01)" > "$T/$CASE/iss"
  mkdir -p "$ST/testactions" && jq -cn --arg p "$p" '{cards: [{id: $p, card: $p, title: "p", body: "Do p.", label: "Split part of #7"},
    {id: "F", title: "f", body: "Fix f.", label: "Review follow-up of #7", parent: 7}, {id: "G", title: "g", body: "Fix g.", label: "Review follow-up of #8", parent: 8}]}' \
    > "$ST/testactions/cards.json" || fail "the record of the cards with no GitHub issue could not be written"
  got=$(sdprobe 'append "$(line '"$p"' 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"')
  [ "$got" = "G " ] || fail "testpick took F, a review follow-up of #7, while its split part $p was in flight, or did not take G: $got $(cat "$T/$CASE/err" 2>/dev/null)"
  got=$(sdprobe 'append "$(line '"$p"' 0 landed ok "{\"sha\":\"'"$h"'\"}")"')
  [ "$got" = "F G " ] || fail "testpick did not take F once the split part $p of #7 landed: $got"
  # Q was given back once before (was), so its block waits on the owner, not on a retry the pick gives it (tcfirst()).
  sdadd "$(jq -cn --arg q "$q" '{id: $q, card: $q, was: ["c20261130T000000-ex-2"], title: "q", body: "Do q.", label: "Split part of #7"}')"
  got=$(sdprobe 'append "$(line '"$q"' 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"; append "$(line '"$q"' 0 blocked failed "{}")"')
  [ "$got" = "F G " ] || fail "testpick held F on the split part $q of #7, which is blocked: $got"
  sdadd '{"id": "S", "title": "s", "body": "Do s.", "label": "Split part of #7"}'
  got=$(sdprobe ':')
  [ "$got" = "G S " ] || fail "testpick took F while S, a split part of #7, was ready to be picked: $got"
}

# The record lines of issue 7 given as <jq program> (a stream of {card, step, time, ...}), added to the card records;
# and the record of the cards with no GitHub issue holding D alone, which depends on #<n>.
sdgrown() { # <jq program> <n>
  jq -cn "$1"' | {issue: 7, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .' >> "$ST/cards.jsonl" || fail "the lines of #7 could not be written"
  mkdir -p "$ST/testactions" && jq -cn --arg n "$2" '{cards: [{id: "D", title: "d", body: "Do d.\n\nDepends on: #\($n)"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue could not be written"
}
# Bug caught (self-heals): card X of #7 closed #101 (a.sh) and filed #102 in its place; later card Y of #7 grew again
# and filed #104 for a.sh, replacing nothing. testpick() read every grown line of #7 as filed in #101's place, so D
# (`Depends on: #101`) waited on #104 too. D waits on #102 while it is open, and not on #104.
t_splitdepsregrow() {
  local got
  setup '[]'
  sdgrown '{card: "cX", step: "start", time: "2026-11-01T00:00:01Z", replaces: [{n: 101, files: ["a.sh"], open: true}]},
    {card: "cX", step: "grown", time: "2026-11-01T00:00:02Z", grown: {filed: [102], slices: [{files: ["a.sh"]}]}},
    {card: "cY", step: "start", time: "2026-11-02T00:00:01Z", replaces: []},
    {card: "cY", step: "grown", time: "2026-11-02T00:00:02Z", grown: {filed: [104], slices: [{files: ["a.sh"]}]}}' 101
  printf '[%s]' "$(issue 104 2026-01-01)" > "$T/$CASE/iss"; got=$(sdprobe ':')
  [ "$got" = "D " ] || fail "testpick held D (Depends on: #101) on #104, which a later card of #7 filed and which replaced nothing: '$got'"
  printf '[%s]' "$(issue 102 2026-01-01)" > "$T/$CASE/iss"; got=$(sdprobe ':')
  [ "$got" = "" ] || fail "testpick took D (Depends on: #101) while #102, filed in #101's place, was open: '$got'"
}
# A later filing for b.sh held D even though cY had already handed that part of #101 to #102.
t_splitdepspartialhandoff() {
  local got n
  setup '[]'
  sdgrown '{card: "cX", step: "start", time: "2026-11-01T00:00:01Z", replaces: [{n: 101, files: ["a.sh","b.sh"], open: true}]},
    {card: "cY", step: "start", time: "2026-11-02T00:00:01Z", handed: [{n: 101, files: ["b.sh"], to: [102]}]},
    {card: "cZ", step: "start", time: "2026-11-03T00:00:01Z", replaces: [{n: 101, files: ["a.sh"], open: false}]},
    {card: "cZ", step: "grown", time: "2026-11-03T00:00:02Z", grown: {filed: [103,104], slices: [{files: ["a.sh"]},{files: ["b.sh"]}]}}' 101
  for n in 102 103 104; do
    printf '[%s]' "$(issue "$n" 2026-01-01)" > "$T/$CASE/iss"
    got=$(sdprobe ':')
    if [ "$n" = 104 ]; then
      [ "$got" = "D " ] || fail "testpick held D on new work for b.sh after #102 replaced it: '$got'"
    else
      [ "$got" = "" ] || fail "testpick took D while #$n still replaced part of #101: '$got'"
    fi
  done
}
# Bug caught (self-heals): c7 recorded #100101 (src/s1.sh) as replaced and stopped; the owner edited #100101 to take
# src/s2.sh; c8 closed it (src/s2.sh) and stopped; c9 filed #100102 (src/s1.sh) and #100103 (src/s2.sh). testpick()
# joined c7's stale src/s1.sh, so D (`Depends on: #100101`) waited on #100102. D waits on #100103 alone, as growgone()
# takes the files of the last start line that saw #100101 open.
t_splitdepsstalefiles() {
  local got
  setup '[]'
  sdgrown '{card: "c7", step: "start", time: "2026-11-01T00:00:01Z", replaces: [{n: 100101, files: ["src/s1.sh"], open: true}]},
    {card: "c8", step: "start", time: "2026-11-01T00:00:02Z", replaces: [{n: 100101, files: ["src/s2.sh"], open: true}]},
    {card: "c9", step: "start", time: "2026-11-01T00:00:03Z", replaces: [{n: 100101, files: ["src/s2.sh"], open: false}]},
    {card: "c9", step: "grown", time: "2026-11-01T00:00:04Z", grown: {filed: [100102, 100103], slices: [{files: ["src/s1.sh"]}, {files: ["src/s2.sh"]}]}}' 100101
  printf '[%s]' "$(issue 100102 2026-01-01)" > "$T/$CASE/iss"; got=$(sdprobe ':')
  [ "$got" = "D " ] || fail "testpick held D (Depends on: #100101) on #100102 by c7's stale src/s1.sh: '$got'"
  printf '[%s]' "$(issue 100103 2026-01-01)" > "$T/$CASE/iss"; got=$(sdprobe ':')
  [ "$got" = "" ] || fail "testpick took D (Depends on: #100101) while #100103, filed for its src/s2.sh, was open: '$got'"
}

# Bug caught: the warning for an umbrella whose slice landed off main said each slice landed or was closed as done,
# though slice c2-71's card was plainly shut (`shut`, OWNSHUT), which does neither. Slice c2-72 landed as a commit that
# main does not hold. The warning names c2-71 as shut without landing.
t_splitunlandedshut() {
  local off
  setup "[$(issue 7 2026-01-01)]"
  off=$(git -C "$R" commit-tree "$(git -C "$R" rev-parse "HEAD^{tree}")" -m off) || fail "the off-main commit could not be made"
  fx_in 'append "$(line c1-7 7 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":3,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"c2-71\",\"c2-72\"],\"filed\":[]}}")"
    append "$(line c2-71 0 closed ok "{\"reason\":\"$OWNSHUT\"}")"
    append "$(line c2-72 0 landed ok "{\"sha\":\"'"$off"'\",\"product\":false}")"; umbrellas "[{\"number\":7}]"'
  [ ! -e "$STUB/closed" ] && grep -qF "conveyor: #7 is not closed: each of its slices landed, was closed as done or was shut without landing (c2-71), but the landed commit of c2-72 is not on main (" "$T/$CASE/run.out" \
    || fail "umbrellas with c2-71 shut and c2-72 landed off main closed #7 or did not name c2-71 as shut (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# Bugs caught: testpick() read the off-main commits (offlanded()) twice in one pick, once itself and once in partfree();
# and partfree() gave them to jq as an argument, which Linux refuses over 128 KiB, so with a long off-main history
# split part B, blocked waiting on sibling A, stayed blocked though A landed on main. A's commit is main's head; the
# off-main read is 4,000 other commits (164 KB). The pick, under the lock, gives B back (its blocked line is gone),
# with one such read.
t_splitdepsoffbig() {
  local a=c20261128T000100-ex-0 b=c20261128T000200-ex-0 h got
  setup '[]'; h=$(git -C "$R" rev-parse HEAD) || fail "main's head could not be read"
  printf '[%s]' "$(issue 5 2026-01-01)" > "$T/$CASE/iss"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg b "$b" '{cards: [{id: $a, card: $a, title: "a", body: "Do a.", label: "Split part of #5"},
    {id: $b, card: $b, title: "b", body: "Do b.", label: "Split part of #5"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue could not be written"
  seq -f '%040g' 4000 > "$STUB/off"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  # The pick under the lock (LOCKHELD, as the loop's pick holds it), so partfree() gives B back (retry()), not a look.
  # The jq builtin (tools/sh-accel/load.sh) is off, so jq runs as a program, as on a host with no builtin: only a
  # program's arguments have the limit.
  fx_in 'enable -n jq 2>/dev/null; append "$(line '"$a"' 0 landed ok "{\"sha\":\"'"$h"'\"}")" && append "$(line '"$b"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$b"' 0 blocked fail "{\"waitsOn\":\"'"$a"'\"}")"
    offlanded() { echo read >> "$STUB/offreads"; cat "$STUB/off"; }; LOCKHELD=1 TCPROBE=id testpick "$(cat "$T/$CASE/iss")"'
  got=$(st "select(.card == \"$b\" and .step == \"blocked\") | .card")
  [ -z "$got" ] && [ "$(wc -l < "$STUB/offreads")" = 1 ] \
    || fail "testpick with A landed on main and 4,000 off-main commits did not give B back (its blocked line: $got), or read those commits other than once ($(wc -l < "$STUB/offreads" 2>&1) reads; exit $RC): $(cut -c1-600 "$T/$CASE/run.out")"
}

# Bug caught (#3181): no command dropped a split part whose work the owner moved out of its issue. A plain `shut` of
# part A left part B, which waits on A, blocked, and `shut A --done` wrote a landed line though A's work never ran.
# `shut A --moved` closes A with no landed line; the pick under the lock gives B back and picks it; a retry of A does
# not say it landed; once B lands, the umbrella's close comment names A as not built, not each Done-when item as built,
# with GitHub parts too (the comment left A out there). The real command runs once: its flag parse in
# commands/shut.sh is what a direct call of partdone() cannot show.
t_splitdepsmoved() {
  local a=c20261210T000100-ex-0 b=c20261210T000200-ex-0 h got u p k
  setup '[]'; h=$(git -C "$R" rev-parse HEAD) || fail "main's head could not be read"
  printf '[%s]' "$(issue 5 2026-01-01)" > "$T/$CASE/iss"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg b "$b" '{cards: [{id: $a, card: $a, title: "a", body: "Do a.", label: "Split part of #5"},
    {id: $b, card: $b, title: "b", body: "Do b.\n\nDepends on: \($a)", label: "Split part of #5"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue could not be written"
  fx_in 'append "$(line '"$a"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$a"' 0 closed ok "{\"reason\":\"$OWNSHUT\"}")"
    append "$(line '"$b"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$b"' 0 blocked fail "{\"waitsOn\":\"'"$a"'\"}")"'
  loop shut "$a" --moved > "$T/$CASE/shut.out" 2>&1; RC=$?
  got=$(st "select(.card == \"$a\" and (.step | IN(\"landed\", \"closed\"))) | \"\(.step): \(.reason)\"" | tr '\n' '|')
  [ "$RC" = 0 ] && [ "$got" = "closed: shut by the owner|closed: moved out of its issue by the owner: not built|" ] \
    || fail "shut $a --moved did not close A as moved out with no landed line (exit $RC; A's end lines: $got): $(cat "$T/$CASE/shut.out")"
  # The pick itself (no TCPROBE): B is given back and taken, not only listed as one it could take.
  fx_in 'LOCKHELD=1 testpick "$(cat "$T/$CASE/iss")"'
  got=$(st "select(.card == \"$b\" and .step == \"blocked\") | .card")
  p=$(sed -n 's/^\(c[^ ]*\) 0 false$/\1/p' "$T/$CASE/run.out")
  [ -z "$got" ] && [ -n "$p" ] && [ "$(jq -r --arg b "$b" '.cards[] | select(.id == $b) | .card' "$ST/testactions/cards.json")" = "$p" ] \
    || fail "testpick did not give back and pick B, which waits on A dropped as moved out (exit $RC; B's blocked line: $got; card picked: $p): $(cut -c1-600 "$T/$CASE/run.out")"
  # The pick used to say A landed when the owner moved its work out.
  grep -Fx "conveyor: card $b no longer waits on a shut sibling and is given back" "$T/$CASE/run.out" >/dev/null \
    || fail "testpick gave B back after A was moved out but misreported the wait: $(cut -c1-600 "$T/$CASE/run.out")"
  # Retry of A says it was dropped as moved out, not that it landed (retry(), lib/issues.sh).
  fx_in "retry $a"
  grep -F "was dropped as moved out" "$T/$CASE/run.out" >/dev/null || fail "retry $a did not say A was dropped as moved out (exit $RC): $(cut -c1-600 "$T/$CASE/run.out")"
  # The close comment names A as not built, for an umbrella with no parts and for one with GitHub parts (sub-issues).
  fx_in 'append "$(line c1-5 5 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":2,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"'"$a"'\",\"'"$b"'\"],\"filed\":[]}}")"
    append "$(line '"$b"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"'
  # k: the start of each shape's comment, so the parts shape is read through its own branch of umbrellas().
  for u in '[{"number":5}]' '[{"number":5,"parts":[{"number":9,"open":false,"ref":"#9"}]}]'; do
    k='Conveyor: each follow-up of this issue ended'; [[ $u != *parts* ]] || k='Conveyor: each part of this issue is closed or landed'
    rm -f "$STUB/closed" "$STUB/close-comments"; fx_in "umbrellas '$u'"
    got=$(cat "$STUB/close-comments" 2>/dev/null)
    [ "$(cat "$STUB/closed" 2>/dev/null)" = 5 ] && [[ $got == *"$k"* ]] && [[ $got == *"moved out of this issue by the owner and did not land, so their Done-when items are not built here: $a."* ]] && [[ $got != *"each of its Done-when items is built"* ]] \
      || fail "umbrellas $u did not close #5 with a comment that names A as moved out and not built (exit $RC; comment: $got): $(cat "$T/$CASE/run.out")"
  done
}

# Bug caught: a parent with GitHub parts (sub-issues) whose split part A grew and was cut into G1 and G2 (A's grown
# line): the owner dropped G1 as moved out and G2 landed. The close check counts G1 (splitgrown()), but the close
# comment looked for moved-out slices in the split line's cards alone, so it left G1 out.
t_splitdepsmovedgrown() {
  local a=c20261210T000100-ex-0 g1=c20261210T000300-ex-0 g2=c20261210T000400-ex-0 h got
  setup '[]'; h=$(git -C "$R" rev-parse HEAD) || fail "main's head could not be read"
  fx_in 'append "$(line c1-5 5 split split "{\"split\":{\"mode\":\"on\",\"hash\":\"h\",\"size\":{\"areas\":1,\"chars\":10,\"doneWhen\":2,\"files\":1},\"verdict\":\"split\",\"why\":\"w\",\"cards\":[\"'"$a"'\"],\"filed\":[]}}")"
    append "$(line '"$a"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$a"' 0 grown split "{\"grown\":{\"files\":9,\"limit\":6,\"mode\":\"on\",\"verdict\":\"split\",\"why\":\"w\",\"filed\":[],\"cards\":[\"'"$g1"'\",\"'"$g2"'\"]}}")"
    append "$(line '"$a"' 0 closed ok "{\"reason\":\"split into '"$g1"', '"$g2"'\"}")"
    append "$(line '"$g1"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$g1"' 0 closed ok "{\"reason\":\"$MOVEDOUT\"}")"
    append "$(line '"$g2"' 0 picked ok "{\"noIssue\":\"Split part of #5\"}")" && append "$(line '"$g2"' 0 landed ok "{\"sha\":\"'"$h"'\",\"product\":false}")"'
  rm -f "$STUB/closed" "$STUB/close-comments"; fx_in "umbrellas '[{\"number\":5,\"parts\":[{\"number\":9,\"open\":false,\"ref\":\"#9\"}]}]'"
  got=$(cat "$STUB/close-comments" 2>/dev/null)
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 5 ] && [[ $got == *"Conveyor: each part of this issue is closed or landed"* ]] \
    && [[ $got == *"moved out of this issue by the owner and did not land, so their Done-when items are not built here: $g1."* ]] \
    || fail "umbrellas did not close #5, a parent with parts, with a comment that names G1 (cut from grown part A) as moved out (exit $RC; comment: $got): $(cat "$T/$CASE/run.out")"
}

# Bug caught: `retry 05 --fresh` (#5, a closed umbrella) keyed the labels it read of #5 before the lock "05"
# (partlabels(), lib/partwait.sh), but partrestore() looks up "5", the split line's number, so it refused to give
# back the part whose split line keeps no labels. The real command runs, so the case also fails when retry stops
# passing the issue it read of GitHub to partlabels(): closed #5's json is the gh stub's (closed-issues.json).
t_splitdepslabelszero() {
  local c=c20261128T000100-r-0 e=c20261128T000000-r-0
  setup '[]'; tune '.labels.areaPrefix = "area:"'
  echo '[{"number": 5, "title": "u", "body": "", "labels": [{"name": "area:engine"}], "milestone": null}]' > "$STUB/closed-issues.json"
  jq -cn --arg e "$e" '{card: "c5-5", issue: 5, step: "split", time: "2026-11-28T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {hash: "h", mode: "on", size: {areas: 1, chars: 1, doneWhen: 1, files: 1}, verdict: "split", why: "big", cards: [$e],
      slices: [{title: "s1", doneWhen: ["d1"], covers: [1], dependsOn: []}]}}' >> "$ST/cards.jsonl"
  # The part, given back once and its entry lost: its lines are in the retried file, so retry() puts the entry back.
  jq -cn --arg c "$c" --arg e "$e" '{card: $c, issue: 0, time: "2026-11-28T00:01:00Z", tokens: {claude: 0, codex: 0}, sha: "", repo: "r"} as $b
    | ($b + {step: "picked", result: "ok", reason: "", title: "s1", noIssue: "Split part of #5", entry: $e}), ($b + {step: "blocked", result: "fail", reason: "build: it failed"})' > "$ST/retried.jsonl"
  loop retry 05 --fresh > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && jq -e --arg c "$c" 'any(.cards[]; .card == $c and (.labels | index("area:engine")))' "$ST/testactions/cards.json" > /dev/null \
    || fail "retry 05 --fresh of closed umbrella #5 did not put its blocked part's entry back with #5's label area:engine (exit $RC): $(cat "$T/$CASE/run.out" "$ST/testactions/cards.json" 2>&1)"
}

# Bug caught: the split judge got the issue's body alone, never the owner's decisions on it, so it ordered the parts
# against the numbered steps of the newest decision (replay first, the value change last). #7 has an older answer
# (replay first) and a newer one (value change first) kept by `retry` on its blocked line (saidbody(), lib/lane.sh),
# and a decision kept for it (decidedpart(), lib/decision.sh). The judge's prompt (the stub keeps it) must hold the
# order rule, and each decision, the newer answer after the older, between the body and the Done-when items.
# The kept decision (00:03) is older than the newest answer (00:04) but comes after it in the prompt, so the rule must
# name the newest by its time, not by its place (bug: "the last heading" sent the judge to the older order); and it
# must make each later step's slice depend on the one before (bug: slices of other files were filed with no dependsOn).
# Bug caught too (self-heals list h7d3aac6a33bd): the split read no comment of the issue, so an owner's comment posted
# before the first split (00:05, tok-c5) never reached the judge. The owner's comment of 00:04, which `retry` kept as
# the answer of 00:04, is in the prompt once; an outside account's comment (tok-x6) and the engine's own block comment
# (tok-b7) are none of the owner's decisions. The comment of the account gh is signed in as (the stub's viewer m), of
# the MEMBER association and in no pack owners list (tok-m8), is the owner's, as `retry` reads it (ownersaid()): bug,
# the split gave the comment filter the pack's owners alone, so it never reached the judge.
# Bug caught too (self-heals list h1c4ae8217ebe): splitprompt gave jq the kept decision as an argument, which other
# local accounts read in the process list. A jq on PATH ahead of the real one, for splitcheck alone, keeps each call's
# arguments: the decision's text and the comment's are in none of them.
# Bug caught too: splitcheck gave jq the size json, which holds the Done-when item texts, as an argument when it recorded
# the split, so the third item's token (tok-d9) must be in none of the arguments either.
t_splitownerorder() {
  local p j a=$T/$CASE/args
  slices shadow "$SPLIT2" "[$(big 7 | jq -c '.body |= sub("- third"; "- third tok-d9") | .comments = [
    {author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:04:00Z", body: "1. value change\n2. replay"},
    {author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:05:00Z", body: "tok-c5: publish last"},
    {author: {login: "m"}, authorAssociation: "MEMBER", createdAt: "2026-11-01T00:05:30Z", body: "tok-m8: publish with docs"},
    {author: {login: "x"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-11-01T00:06:00Z", body: "tok-x6: replay first"},
    {author: {login: "o"}, authorAssociation: "OWNER", createdAt: "2026-11-01T00:07:00Z", body: "**Blocked: tok-b7**"}]')]" # Shadow: the judge is asked, nothing is filed and the card goes on (exit 0)
  jq -cn '{card: "c1-7", issue: 7, step: "blocked", time: "2026-11-01T00:01:00Z", result: "blocked", reason: "r",
    ownerSaid: [{at: "2026-11-01T00:02:00Z", text: "1. replay\n2. value change"}, {at: "2026-11-01T00:04:00Z", text: "1. value change\n2. replay"}]}' > "$ST/retried.jsonl"
  mkdir -p "$ST/decided" && printf '\n\n## Owner decisions\n\n### The owner'"'"'s decision of 2026-11-01T00:03:00Z\n\n> Keep the publish step second.\n' > "$ST/decided/7.md"
  argjq; j=$(type -P jq) || fail "no jq on PATH"
  local gh='#!/usr/bin/env bash\nif [ "$1 $2 $4" = "issue view --json" ]; then %q "$@" | %q -c --arg f "$5" %q; exit "${PIPESTATUS[0]}"; fi\nexec %q "$@"\n'
  # stub: the shared gh stub gives an open issue's every field; this one, ahead of it, gives `issue view <n> --json <fields>` those fields alone, as gh does, so a split that asks no comments gets none.
  printf "$gh" "$STUB/gh" "$j" '($f | split(",")) as $k | with_entries(select(.key | IN($k[])))' "$STUB/gh" > "$T/$CASE/bin/gh" && chmod +x "$T/$CASE/bin/gh" \
    || fail "the gh that gives the fields asked was not made"
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") || exit 8; PATH='"$(printf %q "$T/$CASE/bin")"':$PATH; splitcheck "$c" 7'
  p=$(cat "$STUB/prompt" 2>/dev/null)
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] && [[ $p == *'the slices follow that order (slice 1 does the first step)'*'the one with
  the latest time, wherever it stands'*'the slice of each later step depends on the slice of the step before it, even when
  they change different code'*'- third'*"of 2026-11-01T00:02:00Z"$'\n\n> 1. replay\n> 2. value change'*"of 2026-11-01T00:04:00Z"$'\n\n> 1. value change\n> 2. replay'*'> Keep the publish step second.'*'# Its Done-when items'* ]] \
    || fail "splitcheck of #7, with the owner's numbered steps kept as answers and a kept decision, did not give the judge the order rule (newest decision by its time, later steps depend on earlier ones) and those decisions (exit $RC, judged $(judged)): $p $(cat "$T/$CASE/run.out")"
  [[ $p == *"of 2026-11-01T00:05:00Z"$'\n\n> tok-c5: publish last'*"of 2026-11-01T00:05:30Z"$'\n\n> tok-m8: publish with docs'* && $p != *tok-x6* && $p != *tok-b7* ]] \
    && [ "$(grep -c 'of 2026-11-01T00:04:00Z' <<<"$p")" = 1 ] \
    || fail "splitcheck of #7 did not give the judge the owner's comments of 00:05 and of the signed-in account (00:05:30) as decisions, once the comment retry kept, and no outside or block comment: $p"
  [ -s "$a" ] && ! grep -qF -e 'Keep the publish step second' -e tok-c5 -e tok-d9 "$a" \
    || fail "splitcheck of #7 ran no jq, or gave jq the owner's decisions or a Done-when item as an argument: $(grep -F -e 'Keep the publish step second' -e tok-c5 -e tok-d9 "$a" | cut -c1-300)"
}

# Bug caught: the splitter copied full-suite certification commands (such as local-checks.sh --full or test.full)
# onto split slices as sandbox-enforced Done-when items or allowed standalone full-suite slices.
t_splitfullsuite() {
  local body ans
  body=$'Change src/a.sh and src/b.sh.\n\n## Done when\n- First behavior works\n- Second behavior works\n- Third behavior works\n- `scripts/ci/local-checks.sh --full` passes'
  ans='{"verdict":"split","why":"two parts","slices":[{"title":"part one","files":["src/a.sh"],"doneWhen":["First behavior works"],"covers":[1]},{"title":"part two","files":["src/b.sh"],"doneWhen":["Second behavior works","Third behavior works","`scripts/ci/local-checks.sh --full` passes","`scripts/verify-all.sh` passes"],"covers":[2,3,4],"dependsOn":[1]}]}'
  slices on "$ans" "[$(big 7 | jq -c --arg b "$body" '.body = $b')]"
  tune '.test.full = "bash scripts/verify-all.sh"'
  fx_in 'read -r c _ < <(locked pick "" "" "$(cat "$STUB/issues.json")") && splitcheck "$c" 7'
  [ "$RC" = 1 ] || fail "splitcheck did not split #7 (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -q 'local-checks.sh --full.*Conveyor-owned' "$STUB/prompt" \
    || fail "splitprompt did not mark full-suite item Conveyor-owned: $(cat "$STUB/prompt")"
  jq -se 'length == 2
    and (.[0].body | split("## Done when\n")[1] == "- First behavior works")
    and (.[1].body | split("## Done when\n")[1] == "- Second behavior works\n- Third behavior works")
    and (.[1].body | contains("local-checks.sh --full") | not)
    and (.[1].body | contains("verify-all.sh") | not)' "$STUB/filed" >/dev/null \
    || fail "splitcheck propagated full-suite commands into filed slices: $(cat "$STUB/filed")"
  grep -qF 'D4 (`scripts/ci/local-checks.sh --full` passes): Conveyor-owned' "$STUB/comments" \
    || fail "umbrella comment did not note D4 as Conveyor-owned: $(cat "$STUB/comments")"
  printf '%s\n' '{"verdict":"split","why":"bad","slices":[{"title":"work","files":["src/a.sh"],"doneWhen":["First","Second","Third"],"covers":[1,2,3]},{"title":"cert","files":["src/b.sh"],"doneWhen":["scripts/ci/local-checks.sh --full passes"],"covers":[4],"dependsOn":[1]}]}' > "$STUB/solo"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'fc=$(fullsuitecmds) || exit 1
    v1=$(jq -Rsc --argjson n 4 --argjson owned "[4]" --argjson fullcmds "$fc" --argjson limit 3 --argjson retry false "$SPLITREAD" "$STUB/solo") || exit 2
    jq -e ".verdict == \"invalid\"" <<<"$v1" >/dev/null || { echo "v1=$v1"; exit 3; }
    # Bug caught: splitprompt() used to fall back to [] on a broken pack instead of surfacing packget'\''s error.
    printf "{bad\n" > "$MAIN/.conveyor/project.json"
    i=$(jq -c ".[0]" "$STUB/issues.json")
    s=$(jq -c --arg area "$AREA" "$SPLITSIZE" <<<"$i")
    err=$(splitprompt "$i" "$s" "" 3 2>&1) && { echo "splitprompt succeeded on broken pack: $err"; exit 8; }
    [[ $err == *"conveyor pack:"* ]] || { echo "splitprompt missing pack error: $err"; exit 9; }'
  [ "$RC" = 0 ] || fail "SPLITREAD full-suite handling failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: usdparts() read the whole ended list on each turn of its loop and once more after it. With the reads
# indexed, a part or a pick that only one of the ended, retried and live lines holds must still count, at any depth of
# the split, and one of another repo must not.
t_splitusdparts() {
  local want='{"cards":["p5","p7","pA","pA9","pL","pR","pText"],"issues":[5,7,8,9]}'
  setup '[]'; mkdir -p "$ST/archive"
  usdrows 'split(5; "split"; [7]; ["p5"]; {}), split(5; "split"; [66]; ["x66"]; {card: "cx", repo: "other"}),
    picked("pA"; {parent: 7, rootIssue: 5}), picked("pA9"; {parent: 9}), picked("xA"; {parent: 7, repo: "other"}),
    picked("xRoot"; {parent: 7, rootIssue: 77}), picked("xNone"; {}), row("xBuild"; 0; "build"; {parent: 7})' > "$ST/archive/ended.jsonl"
  echo '{"card":"bad"' >> "$ST/archive/ended.jsonl"
  usdrows 'split(7; "grown"; [8]; ["p7"]; {}), picked("pR"; {parent: 8})' >> "$ST/retried.jsonl"
  usdrows 'split(8; "split"; [9]; []; {}), split(9; "split"; [67]; []; {result: "kept"}), picked("pL"; {parent: 99, rootIssue: 9}),
    picked("pText"; {parent: 7, rootIssue: "x"}), picked("xL"; {parent: 7, repo: "other"}), picked("xU"; {parent: 77})' >> "$ST/cards.jsonl"
  fx_in 'endedrecs() { echo x >> "$STUB/endedreads"; cat -- "$ENDED"; }; usdparts 5'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = "$want" ] \
    || fail "usdparts 5 did not give $want (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/endedreads" | tr -d ' ')" = 1 ] || fail "usdparts read the ended list $(wc -l < "$STUB/endedreads") times, not once"
}

# Bug caught: a retry of an archived follow-up between usdparts()'s read of the live and retried picks and its read of
# the ended list moved the pick from the second to the first, so neither read held it and its spend was not counted.
# The hook starts the real `conveyor.sh retry` after the first read, and reads the ended list once the retry has ended
# or waits at the lock. The flock stand-in tells of that wait on the pipe race. The retry gets no lock of usdparts() (fd 5).
# ev_open keeps that pipe open. Bug: each read opened it anew; the second could open it before the stand-in closed its
# write, and that close ended the read with no line. `read -t 0` looks in that gap: it succeeds only at such an end.
t_splitusdretryrace() {
  local s=$T/$CASE c=c20261101T000000-x-0
  setup '[]'; mkdir -p "$ST/archive" || fail "the archive folder could not be made"
  raceflock
  usdrows 'picked("'"$c"'"; {parent: 5, rootIssue: 5, noIssue: "Review follow-up of #5", title: "fu"}),
    row("'"$c"'"; 0;"closed"; {result: "closed", reason: "shut by the owner"})' > "$ST/archive/ended.jsonl"
  RACE_CARD=$c RACE_DIR=$s RACE_SRC=$SRC RACE_MAIN=$R fx_in 'ev_open go && ev_open race || exit 8
    endedrecs() {
      ( PATH=$RACE_DIR/bin:$PATH CONVEYOR_MAIN=$RACE_MAIN CONVEYOR_CARDS=$RACE_DIR/cards bash "$RACE_SRC/conveyor.sh" retry "$RACE_CARD" > "$RACE_DIR/retry.out" 2>&1
        echo "end $?" > "$evp" ) < /dev/null > /dev/null 2>&1 5>&- 9>&- &
      read -r ev <&"${EV_FD[$evp]}"; echo "$ev" > "$RACE_DIR/first"; cat -- "$ENDED"
    }
    usdparts 5; rc=$?
    ev=$(< "$RACE_DIR/first"); [ "$ev" != blocked ] || {
      ev_signal go && ev_wait gap || exit 8; ev=; ! read -t 0 || ev="the FIFO ended between its writers"
      ev_signal go; [ -n "$ev" ] || read -r ev
    } <&"${EV_FD[$evp]}"
    echo "$ev" > "$RACE_DIR/last"; exit "$rc"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$s/run.out")" = '{"cards":["'"$c"'"],"issues":[5]}' ] \
    || fail "usdparts 5 lost the follow-up a retry moved (exit $RC): $(cat "$s/run.out")"
  [ "$(<"$s/last")" = "end 0" ] && grep -q "$c" "$ST/retried.jsonl" && ! grep -q "$c" "$ST/archive/ended.jsonl" \
    || fail "the retry did not move the archived follow-up ($(<"$s/last")): $(cat "$s/retry.out")"
}

# Bug caught: a host record that names its repo -- made each of the two asks of usdparts() fail.
t_splitusdreponame() {
  setup '[]'
  usdrows 'split(5; "split"; [7]; []; {repo: "--"}), picked("pL"; {parent: 7, repo: "--"})' >> "$ST/cards.jsonl"
  fx_in 'REPO=--; usdparts 5'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{"cards":["pL"],"issues":[5,7]}' ] \
    || fail "usdparts failed for a repo named -- (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught: a card's earlier ids (.was) or its entry id dropped out of its issue's parts, or a broken TACARDS counted
# as no cards, so the dollar limit saw less than was spent.
t_splitusdtacards() {
  local f bad
  setup '[]'; f=$ST/testactions/cards.json; mkdir -p "$ST/testactions"; rm -f "$f"
  fx_in 'usdparts 5'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{"cards":[],"issues":[5]}' ] \
    || fail "usdparts failed or found cards with no TACARDS (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -cn '{cards: [{id: "e1", card: "k1", was: ["w1", "w2"], label: "Split part of #5", parent: 5},
    {id: "e2", card: null, label: "Review follow-up of #5", parent: 5}, {id: "x1", card: "x2", label: "Split part of #6", parent: 6},
    {id: "x3", label: "Other", parent: 5}, {id: "x4"}]}' > "$f"
  fx_in 'usdparts 5'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{"cards":["e1","e2","k1","w1","w2"],"issues":[5]}' ] \
    || fail "usdparts missed an id, card or was alias of TACARDS (exit $RC): $(cat "$T/$CASE/run.out")"
  for bad in '{' '{"cards":{}}'; do
    printf '%s\n' "$bad" > "$f"
    fx_in 'usdparts 5'
    [ "$RC" != 0 ] && ! grep -q '"issues"' "$T/$CASE/run.out" || fail "usdparts took the malformed TACARDS $bad (exit $RC): $(cat "$T/$CASE/run.out")"
  done
}

# Bugs caught: the daemon prices a step, a floor or a basis otherwise than dashboard_limit.py work does, or a
# call prices nothing when no daemon listens.
t_splitworkserved() {
  setup '[]'; tune '.prices = {"m-pack": {input: 1, output: 10, cacheRead: 0.5, cacheWrite: 3, aliases: ["m-alias"]}}'
  usdways 'u() { echo "{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":$1}"; }
    for s in "[]" "[{\"step\":\"build\",\"model\":\"claude-opus-5-5\",\"usage\":$(u 99502)},{\"step\":\"fix\",\"model\":\"m-alias\",\"usage\":$(u 7)}]" \
      "[{\"step\":\"build\",\"model\":\"claude-opus-5-5\",\"usage\":$(u 99502),\"unread\":\"x\",\"alsoUsed\":[{\"model\":\"m-pack\",\"usage\":$(u 1)}]}]" \
      "[{\"step\":\"build\",\"model\":\"m-none\",\"usage\":$(u 5)},{\"step\":\"build\",\"model\":\"m-pack\",\"usage\":$(u 100000)}]"; do
      stepswork <<<"$s"; echo; stepswork floor <<<"$s"; echo
    done
    unset CONVEYOR_STDB_DIRECT; unset -f python3; CONVEYOR_STDB_SOCK=/nonexistent/s; stepswork <<<"$s"; echo'
  # The floor keeps each part of a cent, and prices the unread step and its other try, which the plain call leaves out.
  [ "$(jq -r '"\(.usd | numbers += 0) \(.state) \(.unpriced) \(.basis["m-pack"].cacheWrite)"' "$T/$CASE/direct" | tr '\n' ',')" = \
    '0 known 0 null,0 known 0 null,1.9901 known 0 3,1.99011 known 0 3,null unknown 1 null,1.99005 known 0 3,1 partial 1 3,1 partial 1 3,1 partial 1 3,' ] \
    || fail "stepswork gave other totals: $(cat "$T/$CASE/direct")"
}

# Bug caught: two calls of two packs share the daemon's price tables, so the second pack's rate prices the first's step.
t_splitworklock() {
  zyg_ok && type -t stdb_rpc > /dev/null || return 0 # no daemon client on this host
  local d=$T/$CASE
  setup '[]'; usdoverlap
  [ "$(cat "$d/run.out")" = held ] && [ "$(jq -r '"\(.usd + 0) at \(.basis.m.output)"' "$d/10" "$d/30" | tr '\n' ',')" = '1 at 10,3 at 30,' ] \
    || fail "overlapping calls at 10 and 30 dollars did not each keep their own pack's rate: $(cat "$d/run.out" "$d/10" "$d/30" "$d/hold.err")"
}

# Bugs caught: through the daemon a part of the issue (usdissue) is not counted, an unknown price reads as $0, or a cent
# moves the stop. SPENTMORE adds no line, less than half a cent, a cent, a dollar, an unpriced model, an unread step.
t_splitusdserved() {
  setup '[]'; loop control rules issueusd=64 cardusd=10 > /dev/null && usdissue || fail "the issue could not be made"
  usdrows 'row("c5"; 5; "fix"; {model: "claude-opus-5-5", usage: {input: 0, write: 0, write1h: 0, read: 0, output: 200}}) | ., .usage.output = 500,
    .usage.output = 50000, .model = "m-none", .unread = "x"' > "$T/$CASE/more"
  # The first usdparts makes the pick index, and says so.
  usdways 'usdparts 5 > /dev/null 2>&1; eval "real_$(declare -f spent)"; spent() { local v; v=$(real_spent "$@") && echo "$v" >&2 && echo "$v"; }
    while IFS= read -r SPENTMORE; do USDISSUE=5 usdstop /x/c5; echo "rc=$? left=$USDLEFT"; done < <(echo; cat "$T/$CASE/more")'
  [ "$(sed 's/.*"issue":\(.*\)}/issue \1/; s/.* its cards \(.*\) of $64.*/\1/; /^conveyor:/d' "$T/$CASE/direct" | tr '\n' ',')" = \
    'issue 63,rc=0 left=1,issue 63,rc=0 left=1,issue 63.01,have $0.99,rc=1 left=0.99,issue 64,spent $64,rc=1 left=,issue null,rc=0 left=9,issue null,rc=0 left=9,' ] \
    || fail "spent() or usdstop() gave other totals or stops: $(cat "$T/$CASE/direct")"
}
