#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the card records' line for each refused landing (land refused: landrefused(), lib/claim.sh, from
# cardland(), lib/cardland.sh) and for each fit of a card's change onto a main that moved (fit: fitrec(), from settle()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The land and fit lines of card <card>, "<step> <result> <reason or kind>" each, joined by commas.
fitlines() { st "select(.card == \"$1\" and ((.step == \"land\" and .result == \"refused\") or .step == \"fit\")) | \"\(.step) \(.result) \(if .step == \"fit\" then .fitKind else .reason end)\"" | tr '\n' ,; }

# Bug it catches: a refused landing and the fit after it wrote no record line, so a card's landing attempts could only
# be guessed from its repeated start lines. Two cards change a.txt: c8 (a worktree of its own) changes its first line,
# c7 (fx_wt) adds a line at its end, both made on the same main. c8 lands through cardland() on its first try and
# writes no refused line. c7's cardland() is then refused as STALE (main moved under it); settle(), as card() calls it
# next, fits c7's change onto c8's commit with no conflict; its next cardland() lands it. c7's records hold one land
# refused line with reason stale and sec, then one fit ok line of kind clean or threeway, and no other refused line.
t_fitrecstale() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo\nthree\nfour\nfive\nsix'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" main && printf 'ONE\ntwo\nthree\nfour\nfive\nsix\n' > "$T/$CASE/cards/c8/a.txt" \
    && git -C "$T/$CASE/cards/c8" add -A || fail "c8's change could not be staged"
  # cardland()'s variables, as card() sets them (lib/card.sh); its waits, the reading and the room under the cap are
  # stand-ins: no release run, no landing turn and no cap here.
  fx_in 'cd "$R" || exit 9
    releasewait() { :; }; landwait() { :; }; redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    go="" br="" sprompt="" issue="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" fileup="" cwaived=""
    c=c8 n=8 wt=${FXWT%/*}/c8 cmsg=$'"'"'title 8 (#8)\n\nCloses #8'"'"'; cardland; echo "c8 $go"
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'; cardland; echo "c7 $go"
    caught="" trc="" sec="" waitsec=0 behind="[]" parsecheck="" ph="" vl=""
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"
    cardland; echo "c7 $go"'
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = "c8 landed c7 again settle 0 c7 landed " ] \
    || fail "c8 did not land, then c7 be refused, fitted and landed: $(cat "$T/$CASE/run.out")"
  [ "$(tr '\n' ' ' < "$R/a.txt")" = "ONE two three four five six seven " ] || fail "main does not hold both changes: $(cat "$R/a.txt")"
  [[ $(fitlines c7) =~ ^'land refused stale,fit ok '(clean|threeway),$ ]] \
    || fail "c7's records do not hold one land refused stale line, then one fit ok clean or threeway line: $(fitlines c7)"
  [ "$(st 'select(.card == "c7" and .step == "land") | .sec | type == "number" and . >= 0')" = true ] \
    && [ "$(st 'select(.card == "c7" and .step == "fit") | .sec | type == "number" and . >= 0')" = true ] \
    || fail "c7's land refused or fit line has no seconds: $(st 'select(.card == "c7" and (.step == "land" or .step == "fit"))')"
  # D3: the card that landed on its first try.
  [ -z "$(fitlines c8)" ] && [ -n "$(st 'select(.card == "c8" and .step == "landed") | .card')" ] \
    || fail "c8, landed on its first try, wrote a land refused or fit line, or no landed line: $(fitlines c8)"
}

# Bug it catches: each refusal land() gives is a reason of its own on the land refused line; a reason left out of
# landrefused()'s list (or one read as another) wrote no line, or the wrong reason. Each of land()'s five refusals of
# card c7 alone (its claim says it was passed, as land() reads it), then a conflict (no refusal: no line).
t_fitrecreasons() {
  setup "[$(issue 7 2026-01-01)]"; local CARDS=$T/$CASE/cards; mkdir -p "$CARDS"; echo '{"passed":true}' > "$CARDS/c7.claim"
  fx_in 'w=$CARDS/c7
    for a in "$STALE" "$PASSED" "$RELHELD" "$TURNHELD" "${CONTRACTNO}c7'"'"'s change on the commit it would land on" "rebase onto main conflicts: a.txt"; do
      landrefused "$a" "$SECONDS" c7 7 "$w" "msg" "{}"; done'
  [ "$RC" = 0 ] && [ "$(fitlines c7)" = "land refused stale,land refused passed,land refused release,land refused turn,land refused contract," ] \
    || fail "land()'s refusals did not each write one land refused line with their reason, and a conflict none: $(fitlines c7) $(cat "$T/$CASE/run.out")"
}

# Batch cards c7 then c8 (worktrees of main, each a change of its own), c8's ready record as a batch keeps it.
batchcards() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  for n in 7 8; do
    git -C "$R" worktree add -q --detach "$CARDS/c$n" main && echo "$n" > "$CARDS/c$n/f$n.txt" && git -C "$CARDS/c$n" add -A || fail "the change of card $n"
    git -C "$CARDS/c$n" diff --cached --binary --no-renames > "$CARDS/c$n.bpatch"
  done
  echo '{"issue":8,"msg":"title 8 (#8)","extra":{}}' > "$CARDS/c8.ready"
}

# Bug it catches: a refusal of a batch's landing went on the records of the card that leads it (cardland()), whichever
# card it refused: the persisted-contract check that refuses c8, the batch's later card, on the commit it would land on
# wrote land refused contract on c7. Through c7's cardland() with the batch (mates: c7, c8; the check a stand-in that
# refuses the second commit; its waits and the room under the cap stand-ins, as in t_fitrecstale): c8 gets the line, c7
# none. Then main moves and the batch tries again: each of its cards gets land refused stale. Bug it catches too:
# cardland() that gave landrefused() the leader's five alone, not the batch's (t5), wrote c8's refusals on no card.
t_fitrecbatchcard() {
  local CARDS; batchcards; cp "$CARDS/c8.ready" "$T/$CASE/c8.ready"
  fx_in 'cd "$R" || exit 9; contractrange() { [ "$2" = "$(git rev-parse main)" ]; }; CONTRACT_OUT=""
    releasewait() { :; }; landwait() { :; }; redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    go="" br="" sprompt="" issue="" last="" ups="" left="" dec="" yesfrom="" ro="[]" tskip="" cland="" fileup="" cwaived=""
    c=c7 n=7 wt=$CARDS/c7 cmsg="title 7 (#7)"
    mates=(c7 c8); cardland; echo "land: $go ${#mates[@]}"
    echo other > other.txt && git add other.txt && git commit -qm "another card" || exit 9
    cp "$T/$CASE/c8.ready" "$CARDS/c8.ready"; mates=(c7 c8); cardland; echo "land: $go"'
  grep -q "^conveyor: card c7: its batch did not land, so it is tested alone: contract: .* card c8's " "$T/$CASE/run.out" \
    && [ "$(grep '^land: ' "$T/$CASE/run.out" | tr '\n' ,)" = "land: again 0,land: again," ] \
    || fail "cardland() did not have c8 refused by the contract check, then the batch as main moved: $(cat "$T/$CASE/run.out")"
  [ "$(fitlines c7)" = "land refused stale," ] && [ "$(fitlines c8)" = "land refused contract,land refused stale," ] \
    || fail "the contract refusal of c8 did not go on c8's records alone, or main moving not on both: c7 $(fitlines c7) c8 $(fitlines c8)"
}

# Bug it catches: the landing of a batch's cards without the card whose turn it is (matesland(), from cardtest()) wrote
# no refusal: c8, which an ordered card went past, is refused (PASSED) and gets land refused passed; c7, the card that
# lands them, none; c8 leaves the batch.
t_fitrecmates() {
  local CARDS; batchcards; echo '{"passed":true}' > "$CARDS/c8.claim"; : > "$CARDS/c8.batch"
  fx_in 'cd "$R" || exit 9; mates=(c7 c8); matesland c7 7 "$CARDS/c7" "title 7 (#7)"; echo "mates: ${mates[*]}"'
  grep -qx 'mates: ' "$T/$CASE/run.out" && grep -q '^conveyor: card c7: the cards of its batch that passed did not land: an ordered or ready card went past it' "$T/$CASE/run.out" \
    && [ ! -e "$CARDS/c8.batch" ] || fail "matesland() did not report c8's refusal and take it out of the batch: $(cat "$T/$CASE/run.out")"
  [ "$(fitlines c8)" = "land refused passed," ] && [ -z "$(fitlines c7)" ] \
    || fail "c8's refused landing is not one land refused passed line on c8 alone: c7 $(fitlines c7) c8 $(fitlines c8)"
}

# Bug it catches: a batch that lands on the run it passed, after main moved during it (rebatch()), put each card's
# change onto that main with no fit line. Main gets other.txt; c7's and c8's changes still apply: each gets fit ok clean.
t_fitrecrebatch() {
  local CARDS; batchcards
  fx_in 'cd "$R" || exit 9; echo other > other.txt && git add other.txt && git commit -qm "another card" || exit 9
    mates=(c7 c8); rebatch c7 "$CARDS/c7" 7; echo "rebatch: $? mates=${mates[*]}"'
  grep -qx 'rebatch: 0 mates=c7 c8' "$T/$CASE/run.out" || fail "rebatch() did not land the batch on its run: $(cat "$T/$CASE/run.out")"
  [ "$(fitlines c7)" = "fit ok clean," ] && [ "$(fitlines c8)" = "fit ok clean," ] \
    || fail "the batch fitted onto main did not write one fit ok clean line for each card: c7 $(fitlines c7) c8 $(fitlines c8)"
}

# Bug it catches: a card stacked on another card (stackto()) is put on main plus that card's change, while main stays
# where it was: that went on its records as a fit onto a main that moved (fit ok clean). c7 adds a line at a.txt's end,
# c8's change (the stack's base, a stand-in commit on main) changes its first line: the patch applies as it is, and
# no fit line is written. The claim and the stack are stand-ins: c7 waits on c8 for a.txt.
t_fitrecstacked() {
  local b s=$T/$CASE/s8
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo'
  git -C "$R" worktree add -q --detach "$s" main && printf 'ONE\ntwo\n' > "$s/a.txt" && git -C "$s" commit -qam c8 && b=$(git -C "$s" rev-parse HEAD) \
    || fail "the stack's base could not be made"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" ph="" vl=""
    claim() { echo "{\"on\":\"c8\",\"paths\":[\"a.txt\"]}"; }; stackto() { echo '"$b"'; }
    session() { echo session >> "$STUB/sessions"; return 1; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  grep -qx 'settle: 2' "$T/$CASE/run.out" && [ ! -e "$STUB/sessions" ] && [ "$(tr '\n' ' ' < "$FXWT/a.txt")" = "ONE two seven " ] \
    || fail "c7 was not fitted onto its stack's base: $(cat "$T/$CASE/run.out")"
  [ -z "$(fitlines c7)" ] || fail "a stacked card's fit onto another card's change wrote a fit line: $(fitlines c7)"
}

# c7 stacked on c8: its worktree on the stack's base (c8's change ONE on a.txt's first line, a commit on main), its
# change ONE-seven there. The claim is real (no other card: c7 waits no more, and leaves its stack for main).
stackleft() {
  local b s=$T/$CASE/s8
  setup "[$(issue 7 2026-01-01)]"; fx_wt ':' a.txt $'one\ntwo'
  git -C "$R" worktree add -q --detach "$s" main && printf 'ONE\ntwo\n' > "$s/a.txt" && git -C "$s" commit -qam c8 && b=$(git -C "$s" rev-parse HEAD) \
    && git -C "$FXWT" reset -q --hard "$b" && printf 'ONE-seven\ntwo\n' > "$FXWT/a.txt" && git -C "$FXWT" add -A \
    && jq -cn --arg b "$b" '{on: "c8", id: "x", base: $b, restacks: 0}' > "$FXWT.stack" || fail "c7 could not be stacked on c8"
}

# Bug it catches (F1 of #2744's review): a card that left its stack for the main it was stacked on, main not moved,
# wrote fit ok session, as if it had been fitted onto a newer main. c7's change does not apply on main without c8's:
# the session brings it there (the fast resolver off); main did not move, so no fit line.
t_fitrecstackleft() {
  stackleft
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    judgeon() { return 1; }; session() { printf "one-seven\ntwo\n" > "$1/a.txt" && echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ "$(git -C "$FXWT" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ] && [ "$(tr '\n' ' ' < "$FXWT/a.txt")" = "one-seven two " ] \
    || fail "c7 did not leave its stack for main through the session: $(cat "$T/$CASE/run.out")"
  [ -z "$(fitlines c7)" ] || fail "c7 left its stack for the main it was on, and wrote a fit line: $(fitlines c7)"
}

# The other side of t_fitrecstackleft: main moved after the stack was made (another card's other.txt), so leaving the
# stack fits c7 onto a newer main, and its one fit line stays (fit ok session).
t_fitrecstackmoved() {
  stackleft; echo other > "$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "another card" || fail "main could not move"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    judgeon() { return 1; }; session() { printf "one-seven\ntwo\n" > "$1/a.txt" && echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ "$(fitlines c7)" = "fit ok session," ] || fail "c7 left its stack for a main that moved, and did not write fit ok session: $(fitlines c7) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with the judge off, the fast resolver (fastfit(), its real self) does not run, and settle() wrote fit
# failed judge for it all the same. A non-test file conflicts: the session fits it, and fit ok session is its one line.
t_fitrecjudgeoff() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven > a.txt' a.txt main
  echo eight > "$R/a.txt"; git -C "$R" commit -qam "title 8 (#8)" || fail "#8 could not land"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    judgeon() { return 1; }; judgecall() { : > "$STUB/judged"; return 1; }
    session() { printf "eight\nseven\n" > "$1/a.txt" && echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ ! -e "$STUB/judged" ] && [ "$(fitlines c7)" = "fit ok session," ] \
    || fail "with the judge off, settle() did not write fit ok session alone: $(fitlines c7) $(cat "$T/$CASE/run.out")"
}

# Bug it catches (F3 of #2744's review): a conflict with no conflict markers (both sides change a binary a.png) gives
# the fast resolver (fastfit(), its real self, the judge on) nothing to ask, so it never calls the judge; settle() wrote
# fit failed judge all the same. No judge call, no fit failed judge line: the session fits it, fit ok session alone.
t_fitrecbinary() {
  setup "[$(issue 7 2026-01-01)]"; printf 'base\0png\n' > "$R/a.png"; git -C "$R" add a.png
  fx_wt 'printf "seven\0png\n" > a.png'
  printf 'eight\0png\n' > "$R/a.png"; git -C "$R" commit -qam "title 8 (#8)" || fail "#8 could not land"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    judgeon() { return 0; }; judgecall() { : > "$STUB/judged"; return 1; }
    session() { printf "eight\0seven\n" > "$1/a.png" && echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ ! -e "$STUB/judged" ] && [ "$(fitlines c7)" = "fit ok session," ] \
    || fail "a binary conflict, with no judge call, did not write fit ok session alone: $(fitlines c7) $(cat "$T/$CASE/run.out")"
}

# Main's test file a.test.sh, one case; c7 adds case7 at its end; main then lands case8 at its end. The two additions
# conflict in a three-way merge.
unionsetup() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo case7 >> a.test.sh' a.test.sh case1
  echo case8 >> "$R/a.test.sh"; git -C "$R" commit -qam "title 8 (#8)" || fail "#8 could not land"
}

# D2. Bug it catches: settle()'s union merge of a test file wrote no fit line, so how often it fits could not be
# counted. c7's change is fitted onto #8's commit by the union merge (no session); its records hold one fit ok union line.
t_fitrecunion() {
  unionsetup
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck=""
    session() { echo session >> "$STUB/sessions"; return 1; }
    settle c7 7 "$FXWT" "Build the issue." land "$(issue 7 2026-01-01)"; echo "settle: $?"'
  [ ! -e "$STUB/sessions" ] && [ "$(tr '\n' ' ' < "$FXWT/a.test.sh")" = "case1 case8 case7 " ] \
    || fail "c7 was not fitted onto #8's commit by the union merge: $(cat "$T/$CASE/run.out")"
  [ "$(fitlines c7)" = "fit ok union," ] || fail "c7's union merge did not write one fit ok union line: $(fitlines c7)"
}

# Bug it catches: the fast resolver (fastfit()) and the session that fit a change with a conflict wrote no fit line, so
# how often the judge's conflict call works could not be measured. A non-test file conflicts (no union merge): the fast
# resolver runs and does not fit (a stand-in: 1), so one fit failed judge line, then the session fits it: fit ok session.
t_fitrecsession() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven > a.txt' a.txt main
  echo eight > "$R/a.txt"; git -C "$R" commit -qam "title 8 (#8)" || fail "#8 could not land"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    fastfit() { git -C "$1" reset -q --hard "$3"; return 1; }
    session() { printf "eight\nseven\n" > "$1/a.txt" && echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ "$(fitlines c7)" = "fit failed judge,fit ok session," ] \
    || fail "the fast resolver that did not fit, then the session, did not write fit failed judge and fit ok session: $(fitlines c7) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a fast resolver merge that fitted wrote no fit line. The stand-in fits (0): one fit ok judge line.
# (A fast resolver that did not run exits 2 and writes no line: merge.test.sh t_fastfitoff.)
t_fitrecjudge() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven > a.txt' a.txt main
  echo eight > "$R/a.txt"; git -C "$R" commit -qam "title 8 (#8)" || fail "#8 could not land"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" ph="" vl=""
    fastfit() { return 0; }; session() { echo session >> "$STUB/sessions"; return 1; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ ! -e "$STUB/sessions" ] && [ "$(fitlines c7)" = "fit ok judge," ] \
    || fail "a fast resolver merge that fitted did not write one fit ok judge line, or a session ran: $(fitlines c7) $(cat "$T/$CASE/run.out")"
}

# The fast resolver's stand-in, as fastfit() sets fj when its judge call ran: asked for claude-sonnet-5-5, its stats
# say claude-opus-5-5 ran it, 50000 output tokens ($1 at Opus's list price, $0.50 at Sonnet's), its own sec 4. It
# exits <exit>; the worktree goes back on main when it does not fit.
FITJUDGE='{"model":"claude-sonnet-5-5","effort":"high","sec":4,"tokens":{"claude":50000,"codex":0},"usage":{"input":0,"write":0,"write1h":0,"read":0,"output":50000},"stats":{"models":["claude-opus-5-5"]}}'
fitjudge() { echo "fastfit() { fj='$FITJUDGE'; [ $1 = 0 ] || git -C \"\$1\" reset -q --hard \"\$3\"; return $1; }"; }

# Issue 2942 (D1). Bug it catches: the fast resolver's judge call that ran and did not fit, a paid call, left no usage
# on the card's records, so spent() and the card's dollar limit (cardusd) left it out. Its fit failed judge line holds
# the call's model, effort, tokens and usage, and the fit's own sec; the session's fit ok session line holds none; the
# steps spent() prices (cardsteps()) hold the fit line, at that call's $1.
# Bug it catches (review E1): the fit line left out the judge's stats, so a call asked for Sonnet that ran on Opus was
# priced at Sonnet's $0.50, not the $1 of the model that ran it.
t_fitrecusage() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven > a.txt' a.txt main
  echo eight > "$R/a.txt"; git -C "$R" commit -qam "title 8 (#8)" || fail "#8 could not land"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    '"$(fitjudge 1)"'; session() { printf "eight\nseven\n" > "$1/a.txt" && echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"; cardsteps c7 > "$STUB/steps"
    jq -c "map(.step)" "$STUB/steps"; jq -c "map(select(.step == \"fit\"))" "$STUB/steps" | stepsusd'
  local got; got=$(st 'select(.card == "c7" and .step == "fit") | [.result, .fitKind, .model, .stats.models, .effort, .tokens.claude, .usage.output, .sec < 4] | @json' | tr '\n' ' ')
  [ "$got" = '["failed","judge","claude-sonnet-5-5",["claude-opus-5-5"],"high",50000,50000,true] ["ok","session",null,null,null,0,null,true] ' ] \
    || fail "the fit lines of a fast resolver's call that ran and did not fit, then the session's, are not the call's usage then none: $got $(cat "$T/$CASE/run.out")"
  # The stand-in session's own step line holds no usage, so the card's whole total has no price: the fit step's is read.
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = '["fit","fix"] 1.0 ' ] \
    || fail "spent()'s steps of c7 (cardsteps()) do not hold the fit line of its fast resolver's call at \$1: $(cat "$T/$CASE/run.out")"
}

# Issue 2942 (D1). Bug it catches: a stacked card's fit writes no fit line (t_fitrecstacked), so a fast resolver's judge
# call that ran there, paid for, was on no record. c7 and its stack's base (c8) both change a.txt's first line: the
# conflict goes to the stand-in, which fits; one fit ok judge line holds the call's usage, its sec the call's 4.
t_fitrecstackeduse() {
  local b s=$T/$CASE/s8
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven > a.txt' a.txt $'one\ntwo'
  git -C "$R" worktree add -q --detach "$s" main && printf 'ONE\ntwo\n' > "$s/a.txt" && git -C "$s" commit -qam c8 && b=$(git -C "$s" rev-parse HEAD) \
    || fail "the stack's base could not be made"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" ph="" vl=""
    claim() { echo "{\"on\":\"c8\",\"paths\":[\"a.txt\"]}"; }; stackto() { echo '"$b"'; }
    '"$(fitjudge 0)"'; session() { echo session >> "$STUB/sessions"; return 1; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  local got; got=$(st 'select(.card == "c7" and .step == "fit") | [.result, .fitKind, .sec, .usage.output] | @json' | tr '\n' ' ')
  [ "$got" = '["ok","judge",4,50000] ' ] && [ ! -e "$STUB/sessions" ] \
    || fail "a stacked card's fast resolver call that ran did not write one fit ok judge line with its usage and sec: $got $(cat "$T/$CASE/run.out")"
}
