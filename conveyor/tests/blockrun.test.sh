#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: the pause of the loop's picks after cards blocked in a row (issue 2076, lib/blockrun.sh). Bug: the loop
# picked the next card after each block, so a broken rule, prompt or tool that blocked every card blocked the whole
# queue, one card after another, and burned the day's dollar limit while nobody watched.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# A card's closing line, written in an fx_in shell as the engine writes one (append(), under the records' lock):
# <card> <issue> <step> [reason]. bln: the count's issues, as a json list.
BLOCKREC='rec() { locked append "$(line "$1" "$2" "$3" ok "$(jq -cn --arg r "${4:-}" "{reason: \$r}")")"; }
bln() { blockledger | jq -c "map(.show)"; }
'

# Three cards blocked in a row (each build changes nothing, so each card ends blocked) pause the picks: the fourth
# issue is not picked, the loop log says why, and health gives the reason to the Foreman once the loop has ended too.
# Bugs it catches: without the count, #10 was picked and blocked too; health read the reason only while a loop ran.
t_blockrun() {
  local out
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-02-01),$(issue 9 2026-03-01),$(issue 10 2026-04-01)]"
  loop control cap 1 >/dev/null || fail "cap 1 was refused" # one card at a time: each ends before the next is picked
  # loop: the count is read at run()'s turn after each card ends, and the pause holds that turn's pick; no function call short of the loop runs both
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ "$(st 'select(.step == "blocked") | .issue' | tr '\n' ,)" = "7,8,9," ] || fail "#7, #8 and #9 did not each end blocked: $(st '[.issue, .step, .reason] | @tsv')"
  [ -z "$(st 'select(.issue == 10)')" ] || fail "#10 was picked after three cards in a row blocked: $(st 'select(.issue == 10) | .step' | tr '\n' ,)"
  grep -qxF 'conveyor: picks paused: 3 cards in a row blocked: #7, #8, #9; `conveyor.sh control resume` clears the count' <<<"$out" \
    || fail "the loop log does not say the picks are paused, and why: $out"
  [ "$(loop health | jq -r .blockPause)" = '3 cards in a row blocked: #7, #8, #9' ] \
    || fail "health with no loop running does not give the pause's reason: $(loop health | jq -c .blockPause)"
  # A loop started again counts the same records and picks nothing, saying why; after a resume it picks #10.
  # loop: the count read at run()'s first turn and the refusal at its end are run()'s own; no function call short of the loop runs them
  out=$(loop run 2>&1) && fail "a run with the pause standing exited 0: $out"
  grep -qxF 'conveyor: picks paused: 3 cards in a row blocked: #7, #8, #9; nothing recorded' <<<"$out" && [ -z "$(st 'select(.issue == 10)')" ] \
    || fail "a run started again after #7, #8 and #9 blocked did not pause its picks and say why: $out"
  loop control resume >/dev/null || fail "control resume was refused"
  [ "$(loop health | jq -c .blockPause)" = null ] || fail "health still gives a pause after control resume: $(loop health | jq -c .blockPause)"
  # loop: as above, the resume's clear is read at run()'s turn
  out=$(loop run 2>&1) || fail "run after the resume exited non-zero: $out"
  [ -n "$(st 'select(.issue == 10 and .step == "picked")')" ] || fail "after control resume, #10 was not picked: $out"
}

# The count after each closing line as append() writes it (blockstep()), and the pause it makes (blocknow()). Bugs it
# catches: a card the owner shuts counted (its block shut's own, $OWNSHUT); a hold for the owner's yes counted; archiving
# a landing's lines, or moving a given-back card's lines out of the records, changed the count; a block written in the
# same second as a clear (blockclear()) not counted; a count file that does not read let the picks go on.
t_blockruncount() {
  setup '[]'
  fx_in "$BLOCKREC"'end() { rec "$@"; echo "$1 $3: $(bln)"; }
    end c7 7 blocked "build: failed"; end c8 8 landed; end c9 9 blocked "review: NO-GO"; end c10 10 blocked "tests: failed"
    end c4 4 blocked "$OWNSHUT"; end c4 4 closed "$OWNSHUT"; end c3 3 blocked "build: failed"; end c3 3 closed "$OWNSHUT"
    end c5 5 blocked "${YES}a new button"; end c6 6 blocked "${LINTYES}x"; end c0-red 0 blocked "build: failed"
    c=$(ctl)
    echo "rule 3: [$(blocknow "$c")]"; echo "rule 4: [$(blocknow "$(jq -c ".rules.blockrun = 4" <<<"$c")")]"
    echo "rule 0: [$(blocknow "$(jq -c ".rules.blockrun = 0" <<<"$c")")]"; echo "no record: [$(blocknow null)]"
    locked moveout "(.card == \$c)" --arg c c10 >/dev/null 2>&1; echo "c10 given back ($(stdb ask card c10 | grep -c .) lines left): $(bln)"
    blockclear; end c11 11 blocked "build: failed"; end c12 12 landed
    stdb ask lines cards | grep -vF "\"card\":\"c12\"" | stdb rewrite cards; echo "landing archived: $(bln)"
    echo "{\"x\": 1}" > "$BLOCKRUNF"; echo "count unread: [$(blocknow "$c")] $(bln 2>&1 >/dev/null)"
    end c13 13 blocked "build: failed"'
  [ "$RC" = 0 ] || fail "the calls failed: $(cat "$T/$CASE/run.out")"
  local want="c7 blocked: [7]|c8 landed: []|c9 blocked: [9]|c10 blocked: [9,10]|c4 blocked: [9,10]|c4 closed: [9,10]|c3 blocked: [9,10,3]|c3 closed: [9,10]|c5 blocked: [9,10]|c6 blocked: [9,10]|c0-red blocked: [9,10,\"c0-red\"]|rule 3: [3 cards in a row blocked: #9, #10, c0-red]|rule 4: []|rule 0: []|no record: []|c10 given back (0 lines left): [9,10,\"c0-red\"]|c11 blocked: [11]|c12 landed: []|landing archived: []|count unread: [the count of the cards blocked in a row does not read ($ST/blockrun.json)] conveyor: $ST/blockrun.json holds no list of the cards blocked in a row; \`conveyor.sh control resume\` starts the count again|conveyor: $ST/blockrun.json holds no list of the cards blocked in a row; \`conveyor.sh control resume\` starts the count again|c13 blocked: [13]|"
  [ "$(tr '\n' '|' < "$T/$CASE/run.out")" = "$want" ] \
    || fail "the count after each closing line (blocked #7, landed #8, blocked #9 and #10, #4 shut, #3 blocked then shut, #5 and #6 held for the owner's yes, c0-red of no issue blocked), the pause at the rule blockrun 3, 4, 0 and with no control record, after #10's lines moved out, a block after a clear, a landing archived while the blocks before it stay, and a count file that does not read, is not $want: $(cat "$T/$CASE/run.out")"
}

# The count's file as blockstep() writes it: three blocks in a row count three and leave no temp file; a write that
# fails after its temp file is opened (jq refuses the issue) returns 1 and removes that temp file; a write to a folder
# it cannot write to returns 1, and append() says so and still returns 0; a write removes the temp files left over 1
# hour old, and keeps a newer one and the lock as old, through a state folder reached by a symbolic link. Bugs it
# catches: the temp path was built again outside the subshell, with another $BASHPID, so a failed write left its temp
# file; a failed write returned 0; leftovers were never removed; find did not follow a linked state folder; an old lock
# was removed with the leftovers.
t_blockrunwrite() {
  setup '[]'
  fx_in "$BLOCKREC"'files() { (cd "${BLOCKRUNF%/*}" && ls -d blockrun.json* | tr "\n" " "); }
    rec c1 1 blocked x; rec c2 2 blocked x; rec c3 3 blocked x; echo "three: $(bln) $(files)"
    blockstep c4 x blocked "{}" 2>/dev/null; echo "jq fails: $? $(bln) $(files)"
    ro=${BLOCKRUNF%/*}/ro; mkdir "$ro" && : > "$ro/blockrun.json.lock" && chmod 555 "$ro" || exit 7
    BLOCKRUNF=$ro/blockrun.json blockstep c5 5 blocked "{}"; echo "unwritable: $?"
    BLOCKRUNF=$ro/blockrun.json rec c6 6 blocked x; echo "append: $?"; chmod 755 "$ro"
    : > "$BLOCKRUNF.111" && : > "$BLOCKRUNF.222" && touch -t 202601010000 "$BLOCKRUNF.111" "$BLOCKRUNF.lock" || exit 7
    link=${BLOCKRUNF%/*}.link; ln -s "${BLOCKRUNF%/*}" "$link" || exit 7
    BLOCKRUNF=$link/blockrun.json rec c7 7 blocked x; echo "leftovers: $(bln) $(files)"'
  [ "$RC" = 0 ] || fail "the calls failed: $(cat "$T/$CASE/run.out")"
  local want="three: [1,2,3] blockrun.json blockrun.json.lock |jq fails: 1 [1,2,3] blockrun.json blockrun.json.lock |unwritable: 1|conveyor: card c6: the count of the cards blocked in a row could not be written to $ST/ro/blockrun.json|append: 0|leftovers: [1,2,3,7] blockrun.json blockrun.json.222 blockrun.json.lock |"
  # bash's own line for the refused redirect (its wording differs by platform) is left out.
  [ "$(grep -v ': Permission denied$' "$T/$CASE/run.out" | tr '\n' '|')" = "$want" ] \
    || fail "three blocks in a row, a write jq fails, a write to a folder that cannot be written (blockstep, then append), and a write with a temp file of 2026-01-01 and a new one beside it, are not $want: $(cat "$T/$CASE/run.out")"
}

# blockstep() under set -u in a shell with no OWNSHUT (lib/issues.sh not sourced): a blocked line is refused, saying
# so, and the count of two cards is left as it was; a landed line still sets the count back to none, with no word on
# stderr. Bugs it catches (#2730): OWNSHUT was read bare, so the landed line died with "OWNSHUT: unbound variable" and
# the count stood; with a plain default, an empty OWNSHUT would make every blocked reason start with it, so no block
# would count. The blocked line runs first, while the count holds [1,2], so a refusal that also cleared or changed the
# count fails here.
t_blockrununset() {
  setup '[]'
  fx_in "$BLOCKREC"'rec c1 1 blocked x; rec c2 2 blocked x; unset OWNSHUT; set -u
    blockstep c4 4 blocked "{\"reason\":\"x\"}"; echo "blocked: $? $(bln)"
    blockstep c3 3 landed "{}"; echo "landed: $? $(bln)"; set +u'
  local want="conveyor: card c4: its blocked line has no YES, LINTYES or OWNSHUT to read (names() did not run, or lib/issues.sh was not sourced)|blocked: 1 [1,2]|landed: 0 []|"
  [ "$RC" = 0 ] && [ "$(tr '\n' '|' < "$T/$CASE/run.out")" = "$want" ] \
    || fail "blockstep of a blocked line over a count of two, then of a landed line, under set -u with OWNSHUT unset, is not $want (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The loop log says the pause once as it begins and once as it ends (blockhold(), at each turn). Bug it catches: a log
# line at every turn of a loop held for hours.
t_blockrunlog() {
  setup '[]'
  fx_in "$BLOCKREC"'rec c1 1 blocked x; rec c2 2 blocked x; rec c3 3 blocked x
    ctl=$(ctl) blockrun="[]" bhold=""; blockhold; blockhold; echo "held: [$bhold] $blockrun"
    ctl=$(jq -c ".rules.blockrun = 0" <<<"$ctl"); blockhold; blockhold; echo "rule 0: [$bhold]"'
  [ "$(tr '\n' '|' < "$T/$CASE/run.out")" = 'conveyor: picks paused: 3 cards in a row blocked: #1, #2, #3; `conveyor.sh control resume` clears the count|held: [3 cards in a row blocked: #1, #2, #3] [1,2,3]|conveyor: picks go on: the count of the cards blocked in a row is under the rule blockrun|rule 0: []|' ] \
    || fail "two turns paused then two at the rule 0 do not log the pause once and its end once: $(cat "$T/$CASE/run.out")"
}

# The loop's turn (turnpick(), with run()'s variables as a turn sets them; cardrun() only says) after a card wrote the
# third block once the turn had read two (blockhold()): pick() reads the count again under the records' lock, so the
# turn starts nothing and waits. Bug it catches: the turn's read alone let its pick start #10 after the third block.
t_blockrunpick() {
  setup "[$(issue 10 2026-04-01)]"
  fx_in "$BLOCKREC"'cd "$R" || exit 8; rec c7 7 blocked x; rec c8 8 blocked x
    cardrun() { echo "started: issue $2"; }
    declare -A mine=() took=() ranon=(); cap=1 building=0 running=0 now=running asking=1 urgent= red= redtc= left=-1 pct= serve=1 pusher= started=0 waits=
    ctl=$(ctl) issues=$(cat "$STUB/issues.json") blockrun="[]" bhold=""; blockhold; echo "turn: [$bhold]"
    rec c9 9 blocked x
    turnpick; echo "turnpick: $? waits: $waits"; wait'
  [ "$(grep -v "^conveyor:" "$T/$CASE/run.out" | tr '\n' '|')" = 'turn: []|turnpick: 1 waits: 1|' ] && [ -z "$(st 'select(.issue == 10)')" ] \
    || fail "with #9 blocked after the turn read two blocks, the turn's pick did not wait, or #10 was picked: $(cat "$T/$CASE/run.out") $(st 'select(.issue == 10) | .step')"
}

# Under `control pause`, pick() lets the release's notes card alone through (pausepick(), lib/relfix.sh): with three
# cards blocked in a row it does not, and once the count is cleared it does. Bug it catches: the paused pick reached
# pausepick() before the count was read, so the notes card started after the third block.
t_blockrunpaused() {
  local x=c20261130T035131-x-0
  setup '[]'
  mkdir -p "$ST/testactions" "$T/$CASE/cards/release" && jq -cn --arg x "$x" '{cards: [{file: null, title: "Release notes 1.1.0: add them", body: "Add the notes.",
    time: "2026-11-30T03:51:31Z", id: $x, card: null, label: "Release notes"}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg x "$x" '{kind: "release", step: "release-prep", version: "1.1.0", ended: "2026-11-30T03:51:31Z", state: "waiting", restarted: null,
      notes: {card: $x, then: "prep", mode: null, machine: null}}' > "$T/$CASE/cards/release/run.json" || fail "the fixture could not be made"
  loop control pause >/dev/null || fail "control pause was refused"
  fx_in "$BLOCKREC"'rec c7 7 blocked x; rec c8 8 blocked x; rec c9 9 blocked x
    echo "three blocks: [$(locked pick "" "" "" 2>/dev/null)]"; blockclear; echo "cleared: [$(locked pick "" "" "" 2>/dev/null)]"'
  [ "$(tr '\n' '|' < "$T/$CASE/run.out")" = "three blocks: []|cleared: [$x 0 false]|" ] \
    || fail "under control pause, with release 1.1.0 waiting on notes card $x, the pick after three blocks took it, or after the clear did not: $(cat "$T/$CASE/run.out")"
}

# `shut` of a running card (shutopen(), lib/run.sh) while the loop writes the card's own block first, as turnended()
# does once its process is killed: that block is written while shut holds the card's mark, so it does not count.
# endcard() is wrapped so the loop's block lands at that point, between shut's mark and shut's own block. Bug it
# catches: the loop's block of a card the owner shut counted as the third, and paused the picks.
t_blockrunshut() {
  local p
  setup '[]'
  sleep 600 & p=$! # sleep: a stand-in for the card's process, which shut kills
  mkdir -p "$T/$CASE/cards" && jq -cn --argjson p "$p" --arg s "$(p_started "$p")" '{card: "c2-2", issue: 2, step: "worktree", pid: $p, started: $s, time: "2026-11-01T00:00:00Z",
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl" || fail "the fixture could not be made"
  fx_in "$BLOCKREC"'rec c7 7 blocked x; rec c8 8 blocked x
    eval "$(declare -f endcard | sed "1s/endcard/endcard0/")"
    endcard() { ( block "$1" "$2" "$CARDS/$1" "build: its process ended" ); endcard0 "$@"; }
    shutopen 2 > "$T/$CASE/shut.out" 2>&1; echo "count: $(bln) [$(blocknow "$(ctl)")]"'
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$(tr '\n' '|' < "$T/$CASE/run.out")" = 'count: [7,8] []|' ] && [ "$(st 'select(.card == "c2-2" and .step == "blocked") | .reason' | head -n 1)" = 'build: its process ended' ] \
    || fail "after #7 and #8 blocked, shut 2 with the loop's block of c2-2 written first did not leave the count at #7, #8 with no pause: $(cat "$T/$CASE/run.out") $(st 'select(.card == "c2-2") | [.step, .reason] | @tsv') $(cat "$T/$CASE/shut.out" 2>&1)"
}

# A split part that waits on a sibling shut without landing is blocked by the pick itself (partshut(), testpick()):
# that block waits on the owner and does not count, so after two blocks the same pick goes on to #10, and the count
# stays at two. Bug it catches: the part's block counted as the third, written by a pick that had passed the count's
# check, so that pick started a card after the third block.
t_blockrunpart() {
  local a=c20261101T000000-main-0 b=c20261101T000001-main-0
  setup "[$(issue 10 2026-04-01)]"
  mkdir -p "$ST/testactions" && jq -cn --arg a "$a" --arg b "$b" '{cards: [
    {title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $a, card: $a, label: "Split part of #7", parent: 7},
    {title: "Part two", body: "Do b.\n\nDepends on: \($a)", time: "2026-11-01T00:00:01Z", id: $b, card: null, label: "Split part of #7", parent: 7}]}' \
    > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  fx_in "$BLOCKREC"'rec c7 7 blocked x; rec c8 8 blocked x; append "$(line '"$a"' 0 picked ok "{}")"; rec '"$a"' 0 closed "$OWNSHUT"
    p=$(locked pick "" "" "$(cat "$STUB/issues.json")" 2>/dev/null); echo "pick: ${p#* }"; echo "count: $(bln) [$(blocknow "$(ctl)")]"'
  [ "$(tr '\n' '|' < "$T/$CASE/run.out")" = 'pick: 10 false|count: [7,8] []|' ] && [ -n "$(st 'select(.step == "blocked" and (.waitsOn | type) == "string")')" ] \
    || fail "after #7 and #8 blocked, the pick that blocked part two on its shut sibling did not pick #10 with the count left at #7, #8: $(cat "$T/$CASE/run.out") $(st 'select(.issue == 0) | [.card, .step, .reason] | @tsv')"
}

# A resume and the owner's release set the count back to none; the engine's own release (CONVEYOR_RELEASEBY) and a
# hold leave it. Bug it catches: with no way to clear it, the pause stood for good.
t_blockrunclear() {
  local a
  setup "[$(issue 3 2026-01-01)]"
  for a in hold engine-release resume hold release; do
    echo '[{"card":"c9","show":9}]' > "$ST/blockrun.json"
    case $a in
      engine-release) CONVEYOR_RELEASEBY=retry loop control release 3 ;;
      hold | release) loop control "$a" 3 ;;
      *) loop control "$a" ;;
    esac >/dev/null 2>&1 || fail "control $a was refused"
    case $a in
      resume | release) [ "$(jq -c . "$ST/blockrun.json")" = '[]' ] || fail "control $a left the count: $(cat "$ST/blockrun.json")" ;;
      *) [ "$(jq -c . "$ST/blockrun.json")" = '[{"card":"c9","show":9}]' ] || fail "control $a changed the count: $(cat "$ST/blockrun.json")" ;;
    esac
  done
}

# `control release <card id>` of a held card with no GitHub issue (commands/control.sh) sets the count back to none, as
# a release of an issue does. Bug it catches: that release ended before control(), and the pause stood.
t_blockrunclearcard() {
  local id
  tcsetup; tcask f.test.sh 'Optimize the test file f.test.sh' 'Make it cheaper.'
  id=$(jq -r '.cards[] | select(.file == "f.test.sh") | .id' "$ST/testactions/cards.json")
  loop control hold "$id" >/dev/null 2>&1 || fail "control hold $id was refused"
  echo '[{"card":"c9","show":9}]' > "$ST/blockrun.json"
  loop control release "$id" >/dev/null 2>&1 || fail "control release $id was refused"
  [ "$(jq -c . "$ST/blockrun.json")" = '[]' ] || fail "control release $id left the count: $(cat "$ST/blockrun.json")"
}
