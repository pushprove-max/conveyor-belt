#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Board's Approve and Decline of a card with no GitHub issue (issue 0) held for the owner's yes to a
# visible change (#1853). The Board writes the line with `conveyor.sh cardyes <card id> <line>` (cardyes(),
# lib/testcardact.sh), on the body that stands in for the card's issue (testcardissue(), lib/testaction.sh), then
# retries (Approve) or shuts (Decline) the card by its card id (control_script(), dashboard_server_control.py; the
# Board's commands are pinned in .claude/scripts/__tests__/dashboard-handlers-control.test.py).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"

# A Foreman order (a card with no GitHub issue: rules.foremanissues off), released, whose build changes the product
# file web/pay.ts and whose review says guests see it: with the rule "visible changes need the owner's yes" on (setup's
# control record), it stops for Dana's yes. Made once per run of this file (template, under a lock: the cases start side
# by side) and copied into each case's folder. CYCARD is the card that waits for the yes.
# Why the real loop: the hold is a card's whole turn (its build, review, the stop and its kept patch and body); the
# cases then prove that the next card, a real turn too, lands from that kept patch on the line cardyes wrote, or that
# none comes. No one engine function holds that path.
cyblockmake() { # <folder>
  ( CASE=${1#"$T/"}; setup '[]'
    loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
    loop card 'Add a Pay button' 'Add it.' > /dev/null 2>&1 || fail "the Foreman order could not be queued"
    loop control release "$(jq -r '.cards[0].id' "$ST/testactions/cards.json")" > /dev/null || fail "the Foreman order could not be released"
    # A feature, not a bug card, so its change is not held to the bug-card check (the new tests fail without the fix).
    jq -c '.cards[0].labels = ["feature", "P2"]' "$ST/testactions/cards.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "the order's labels"
    echo 'echo two >> a.txt; mkdir -p web; echo pay >> web/pay.ts' > "$STUB/build"
    printf '%s\n' 'USER-VISIBLE: yes: guests see a new Pay button' 'VERDICT: GO' > "$STUB/review.1"
    # loop: the block the cases start from is the loop's own stop for the yes, with what it keeps for the next card
    loop run > /dev/null 2>&1 || fail "run of the Foreman order exited non-zero" )
}
cyblocked() {
  { flock 9 && template cyblock cyblockmake; } 9> "$FIXTURE.cyblock.lock" || fail "the held card with no issue could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state; mkdir -p "$T/$CASE" && cp -a "$FIXTURE.cyblock/." "$T/$CASE/" \
    && git -C "$R" remote set-url origin "$T/$CASE/origin" && tune --arg l "$STUB/rulings" '.rulings.log = $l' || fail "the held card with no issue could not be copied"
  PATH=$STUB:$PATH
  CYCARD=$(loop health | jq -r '[.waiting[] | select(.issue == 0) | .card] | if length == 1 then .[0] else empty end')
  [ -n "$CYCARD" ] || fail "the Foreman order did not stop for the owner's yes as one waiting card of issue 0: $(loop health | jq -c '{waiting, blocked}')"
}

# D1. Bug it catches: the Board's Approve had no way to answer a held card with no issue (it edits a GitHub issue,
# and the card has none), so the card stayed blocked. cardyes puts the approval line on the card's body, and the retry
# by its card id lands it from its kept patch, with no build.
t_cardyesland() {
  cyblocked; local l='Visible change approved: Dana, 2026-11-28 (Board user max)' out rec
  # Another entry, held so no turn picks it: the line goes on the waiting card's body alone (bug: a writer that checks
  # the card id, then adds the line to every entry).
  jq -c '.cards += [{id: "c20261128T000009-main-0", card: null, held: true, title: "Other", body: "Other."}]' "$ST/testactions/cards.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "the other entry could not be added"
  out=$(loop cardyes "$CYCARD" "$l" 2>&1) || fail "cardyes $CYCARD '$l' failed: $out"
  [ "$(jq -r --arg c "$CYCARD" '.cards[] | select(.card == $c) | .body' "$ST/testactions/cards.json")" = $'Add it.\n\n'"$l" ] \
    && [ "$(jq -r '.cards[] | select(.id == "c20261128T000009-main-0") | .body' "$ST/testactions/cards.json")" = Other. ] \
    || fail "cardyes $CYCARD '$l' did not add the line to that card's body alone, after a blank line: $(cat "$ST/testactions/cards.json")"
  out=$(loop retry "$CYCARD" 2>&1) || fail "retry $CYCARD failed: $out"
  # Bug it catches: an answer written on a card the Board read as waiting, once another request gave it back: its
  # entry is still there, but the card waits no more, so nothing changes.
  rec=$(cat "$ST/testactions/cards.json")
  out=$(loop cardyes "$CYCARD" "$l" 2>&1); [ $? = 2 ] && [ "$(cat "$ST/testactions/cards.json")" = "$rec" ] \
    || fail "cardyes $CYCARD '$l' on a card given back was not refused with exit 2, or changed the record: $out $(cat "$ST/testactions/cards.json")"
  rm -f "$STUB/review.1"
  # loop: only the next card's own turn shows that it reads the line from its body and lands its kept patch
  loop run > /dev/null 2>&1 || fail "run after the approval exited non-zero: $(st 'select(.step | IN("blocked", "landed")) | [.card, .step, .reason] | @json')"
  [ "$(st 'select(.step == "landed") | .issue')" = 0 ] && [ "$(git -C "$R" show HEAD:web/pay.ts 2>&1)" = pay ] \
    || fail "after cardyes $CYCARD '$l' and retry $CYCARD, the card with no issue did not land: $(st 'select(.step | IN("worktree", "blocked", "landed")) | [.card, .step, .reason] | @json')"
  [ "$(loop health | jq -c '.waiting')" = '[]' ] || fail "a card still waits for the yes after the approved card landed: $(loop health | jq -c .waiting)"
  # Bug it catches: a landed card whose entry File on GitHub still reads was given the line too.
  rec=$(cat "$ST/testactions/cards.json")
  out=$(loop cardyes "$CYCARD" "$l" 2>&1); [ $? = 2 ] && [ "$(cat "$ST/testactions/cards.json")" = "$rec" ] \
    || fail "cardyes $CYCARD '$l' on a landed card was not refused with exit 2, or changed the record: $out $(cat "$ST/testactions/cards.json")"
}

# D1. What must stay true: cardyes writes the line only on a card that still waits for the yes, so it holds the
# records' lock from its wait check through its write (locked cardyeson). The other writer is retry, which gives the
# card back under that lock. cylock pauses the real cardyes at one end of that span (check: just after the jq of its
# wait check; write: just before it moves the new cards record into place), starts the real retry there, and asserts
# that retry finds the records' lock busy: its flock on the records first tries the lock without waiting, and marks
# whether it found it free. Once retry has the lock, it marks whether the line was on the card's body then: it must
# be, as retry can take the lock only once cardyes's one hold has ended. In check mode, each take of the records' lock
# by cardyes after its wait check waits until retry has taken it: a cardyes that let the lock go between its check and
# its write (two locked calls, each probe still busy) gives retry that gap at once, and retry gets the lock before the
# line is written. Bug it catches: a wait check outside the lock (check), a lock let go before the write (write), or
# a lock let go and taken again between the two (check), lets retry give the card back in the gap, and the line is
# written on a card that waits no more. Why real runs: only the real cardyes and retry, each through its own command,
# show whose lock the other waits at; the retry is polled until it marks the lock busy or free, or ends.
cylock() { # <check | write>
  cyblocked; local at=$1 l='Visible change approved: Dana, 2026-11-28 (Board user max)' h yp rp rc
  # held: cardyes says it is at the pause (opened both ways here, so its write never waits); go: the case lets it on.
  : > "$STUB/pause"; mkfifo "$STUB/go" "$STUB/held" && exec {h}<>"$STUB/held" || fail "the case could not make its pipes"
  # checked: cardyes is past its wait check; got: retry has the records' lock; after: the line was written by then.
  ( cypause() { rm "$STUB/pause" 2>/dev/null && { echo > "$STUB/held"; read -r _ < "$STUB/go"; }; return 0; }
    jq() { local rc=0; command jq "$@" || rc=$?; [ "$at" != check ] || [[ $* != *'startswith($y)'* ]] || { cypause; : > "$STUB/checked"; }; return "$rc"; }
    mv() { [ "$at" != write ] || [ "$*" != "-f $TACARDS.new $TACARDS" ] || cypause; command mv "$@"; }
    flock() { if [ "$*" = 9 ] && [ -e "$STUB/checked" ] && [ /dev/fd/9 -ef "$ST/cards.jsonl" ]; then
        wait_until "[ -e \"$STUB/got\" ]" || return 1; fi; command flock "$@"; }
    export at STUB; export -f cypause jq mv flock wait_until wait_run; loop cardyes "$CYCARD" "$l" > "$STUB/yes.out" 2>&1 ) & yp=$!
  read -r -t 120 -u "$h" _ || fail "cardyes $CYCARD '$l' did not reach its $at pause: $(cat "$STUB/yes.out")"
  ( flock() { if [ "$1" = 9 ] && [ /dev/fd/9 -ef "$ST/cards.jsonl" ] && [ ! -e "$STUB/got" ]; then
        if command flock -n 9; then : > "$STUB/free"; else : > "$STUB/busy"; command flock "$@" || return; fi
        ! command jq -e --arg c "$CYCARD" --arg l "$l" 'any(.cards[]; .card == $c and (.body | contains($l)))' "$ST/testactions/cards.json" > /dev/null \
          || : > "$STUB/after"; : > "$STUB/got"; return 0; fi; command flock "$@"; }
    export CYCARD l; export -f flock; loop retry "$CYCARD" > "$STUB/retry.out" 2>&1 ) & rp=$!
  wait_until "[ -e \"$STUB/busy\" ] || [ -e \"$STUB/free\" ] || ! kill -0 $rp 2>/dev/null" || fail "retry $CYCARD neither reached the records' lock nor ended"
  echo > "$STUB/go"; exec {h}>&-
  wait "$yp"; rc=$?
  wait "$rp" || fail "retry $CYCARD was refused: $(cat "$STUB/retry.out")"
  [ -e "$STUB/busy" ] && [ ! -e "$STUB/free" ] \
    || fail "retry $CYCARD, run while cardyes $CYCARD '$l' was at its $at pause, did not wait at the records' lock (found it free: $([ -e "$STUB/free" ] && echo yes || echo no))"
  [ -e "$STUB/after" ] || fail "retry $CYCARD, run while cardyes $CYCARD '$l' was at its $at pause, took the records' lock before cardyes had written the line"
  [ "$rc" = 0 ] && grep -qxF "$l" <<<"$(jq -r --arg c "$CYCARD" '.cards[] | select(.card == $c) | .body' "$ST/testactions/cards.json")" \
    || fail "cardyes $CYCARD '$l', with retry $CYCARD waiting at the lock, ended $rc ($(cat "$STUB/yes.out")) and left: $(cat "$ST/testactions/cards.json")"
}
t_cardyeslockcheck() { cylock check; }
t_cardyeslockwrite() { cylock write; }

# E1. Bug it catches: a land-branch card of a branch that names no issue, held for the yes at its first landing, has
# no entry of the record of the cards with no GitHub issue yet, so cardyes refused it and the Board could not answer.
# The entry it joins now carries the line; the retry by its card id keeps it (branchback()), and the next card lands.
t_cardyesbranch() {
  branchsetup; local l='Visible change approved: Dana, 2026-11-28 (Board user max)' out c
  for i in 1 2; do printf 'USER-VISIBLE: yes: a new button\nVERDICT: GO\n' > "$STUB/review.$i"; done
  lane fast-seen web/f.txt eff
  out=$(loop land-branch fast-seen) && fail "a visible change landed without the owner's yes: $out"
  c=$(newest); [ "$(loop health | jq -r '[.waiting[].card] | join(" ")')" = "$c" ] || fail "the branch card $c does not wait for the yes: $(loop health | jq -c .waiting)"
  out=$(loop cardyes "$c" "$l" 2>&1) || fail "cardyes $c '$l' on a branch card failed: $out"
  [ "$(jq -r --arg c "$c" --arg l "$l" '[.cards[] | select(.card == $c) | .body | endswith("\n\n" + $l + "\n")] | map(tostring) | join(" ")' "$ST/testactions/cards.json")" = true ] \
    || fail "cardyes $c '$l' did not give the branch card one entry whose body ends with the line: $(cat "$ST/testactions/cards.json" 2>&1)"
  out=$(loop retry "$c" 2>&1) || fail "retry $c failed: $out"
  [ "$(jq -c --arg c "$c" '[.cards[] | select(.card == $c)] | length' "$ST/testactions/cards.json")" = 1 ] || fail "retry $c added a second entry: $(cat "$ST/testactions/cards.json")"
  # loop: only the next card's own turn, its review again saying the change is visible, shows that it reads the yes from the entry
  loop run > /dev/null 2>&1 || fail "run after the approval of the branch card exited non-zero"
  [ "$(cat "$R/web/f.txt" 2>&1)" = eff ] && [ "$(loop health | jq -c '.waiting')" = '[]' ] \
    || fail "after cardyes $c '$l' and retry $c, the branch's change did not land: $(st 'select(.step | IN("blocked", "landed")) | [.card, .step, .reason] | @json')"
}

# E1. Bug it catches: a main-red fix card held for the yes has no entry of the record of the cards with no GitHub
# issue: its stand-in is its main-red entry (redissue()), so cardyes refused it. The line goes on that entry alone,
# and its next fix card reads it in the body. One function is under test: cardyes() then redissue(), in the engine.
t_cardyesred() {
  setup '[]'; local l='Visible change approved: Dana, 2026-11-28 (Board user max)' c=c20261128T000000-main-0
  fx_in 'jq -cn --arg c '"$c"' '\''{reds: [{sha: "abc", card: $c, cases: [{case: "x.test.sh: t_one", files: ["x.test.sh"], by: "c1", last: ""}]},
      {sha: "def", card: "c20261128T000001-main-0", cases: [{case: "y.test.sh: t_two", files: ["y.test.sh"], by: "c1", last: ""}]}]}'\'' > "$MAINRED" \
    && append "$(line '"$c"' 0 picked ok "{\"title\": \"Main is red: x\", \"mainRed\": \"abc\"}")" && append "$(line '"$c"' 0 blocked fail "$(jq -cn --arg r "${YES}a new button" "{reason: \$r}")")" \
    && . "$SRC/lib/testcardact.sh" && cardyes '"$c"' "'"$l"'" > /dev/null && redissue '"$c"' | jq -r .body | tail -n 1 && jq -c "[.reds[].yes]" "$MAINRED"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$l"$'\n'"[[\"$l\"],null]" ] \
    || fail "cardyes $c '$l' on a waiting main-red fix card did not put the line on its entry alone, at the end of the body its next card reads (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card with no GitHub issue held only for the yes to a lint policy change (its block reason starts
# with LINTYES, cardready()) is listed as waiting, but cardyes accepted only a YES block and refused it with exit 2, so
# the Board could neither approve nor decline it. A card blocked for another lint reason still does not wait for a yes
# and is refused. One function is under test: cardyes(), in the engine.
t_cardyeslint() {
  setup '[]'; mkdir -p "$ST/testactions"; local l='Visible change approved: Dana, 2026-11-28 (Board user max)' c=c20261128T000000-main-0 o=c20261128T000001-main-0
  jq -cn --arg c "$c" --arg o "$o" '{cards: [{id: $c, card: $c, title: "t", body: "Do it."}, {id: $o, card: $o, title: "u", body: "Do that."}]}' > "$ST/testactions/cards.json"
  fx_in 'append "$(line '"$c"' 0 picked ok "{\"title\": \"t\"}")" && append "$(line '"$c"' 0 blocked fail "$(jq -cn --arg r "${LINTYES}it changes lint policy: .conveyor/size-exempt.txt" "{reason: \$r}")")" \
    && append "$(line '"$o"' 0 picked ok "{\"title\": \"u\"}")" && append "$(line '"$o"' 0 blocked fail "{\"reason\": \"lint: the engine could not read the lint policy files that the change changes, so nothing landed\"}")" \
    && . "$SRC/lib/testcardact.sh" && cardyes '"$c"' "'"$l"'" > /dev/null && { cardyes '"$o"' "'"$l"'" 2> /dev/null; echo "rc $?"; } && jq -c "[.cards[].body]" "$TACARDS"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "rc 2"$'\n'"$(jq -cn --arg l "$l" '["Do it.\n\n" + $l + "\n", "Do that."]')" ] \
    || fail "cardyes $c '$l' on a card held for a lint policy yes did not put the line on its body, or cardyes $o '$l' on a card blocked for another lint reason was not refused with exit 2 (rc $RC): $(cat "$T/$CASE/run.out")"
}

# D2. Bug it catches: the Board's Decline had no way to answer a held card with no issue. Its reason goes on the card's
# body, the card is shut by its card id, and the loop lands nothing of it.
t_cardyesdecline() {
  cyblocked; local l='Visible change declined: Dana, 2026-11-28 (Board user max): not for guests' out head
  head=$(git -C "$R" rev-parse HEAD)
  out=$(loop cardyes "$CYCARD" "$l" 2>&1) && out=$(loop shut "$CYCARD" 2>&1) || fail "cardyes $CYCARD '$l' then shut $CYCARD failed: $out"
  grep -qxF "$l" <<<"$(jq -r --arg c "$CYCARD" '.cards[] | select(.card == $c) | .body' "$ST/testactions/cards.json")" \
    || fail "cardyes $CYCARD '$l' did not put the line on the card's body: $(cat "$ST/testactions/cards.json")"
  [ "$(st "select(.card == \"$CYCARD\") | .step" | tail -n 1)" = closed ] || fail "shut $CYCARD did not close the declined card: $out"
  # loop: only a turn of the loop shows that nothing picks the declined card again
  loop run > /dev/null 2>&1 || fail "run after the decline exited non-zero"
  [ -z "$(st 'select(.step == "landed")')" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] && [ "$(loop health | jq -c '.waiting')" = '[]' ] \
    || fail "after cardyes $CYCARD '$l' and shut $CYCARD, something landed or still waits: $(st 'select(.step | IN("picked", "blocked", "landed", "closed")) | [.card, .step] | @json') $(loop health | jq -c .waiting)"
}

# Bug it catches: a line written on another card's body, or a line of another form (a second paragraph, any other text)
# written through the Board's command. A card id the record does not keep, or a line not of the form, changes nothing.
t_cardyesrefused() {
  setup '[]'; mkdir -p "$ST/testactions"; local rec out a
  rec='{"cards":[{"id":"c20261128T000000-main-0","card":"c20261128T000000-main-0","title":"t","body":"Do it."}]}'
  echo "$rec" > "$ST/testactions/cards.json"
  for a in 'c20261128T000001-main-0|Visible change approved: Dana' 'c20261128T000000-main-0|Make it red.' \
    "c20261128T000000-main-0|Visible change approved: Dana"$'\n\nMake it red.'; do
    out=$(loop cardyes "${a%%|*}" "${a#*|}" 2>&1); [ $? = 2 ] && [ "$(cat "$ST/testactions/cards.json")" = "$rec" ] \
      || fail "cardyes ${a%%|*} '${a#*|}' was not refused with exit 2, or changed the record: $out $(cat "$ST/testactions/cards.json")"
  done
}
