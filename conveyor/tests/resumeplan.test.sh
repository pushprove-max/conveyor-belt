#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: how a card takes up kept work (resumedecide()) and which fix rounds a review answered (roundstate()),
# lib/resumeplan.sh, and their callers in lib/card.sh and lib/donewhen.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/nobypasseslimit.sh" # and, through it, helpers/review.sh

# decides <what> <facts that differ from FACTS> <fields that differ from DECIDED>: resumedecide()'s whole answer, so a field
# a branch sets by mistake fails too. A later key of one object wins, in both.
FACTS='"patch":"applied","from":"c1","owner":"Owner","rland":"","keptVerdict":"GO","keptReviewOwn":true,"keptway":"wait","inhFrom":"","yeskept":false,"testkept":false,
  "dwunmetkept":false,"wasRebaseConflict":false,"m3":false,"sameyes":false,"conditional":false,"heldto":false,"visibleMatches":false,"mockupSame":true,"inhPart":false,"hasNotes":false'
DECIDED='"mode":"","fin":"","tland":false,"dwtest":false,"mg":false,"rland":"","resetPatch":false,"clearFinEnd":false,"note":""'
decides() {
  local got
  got=$(resumedecide "{$FACTS,$2}") && jq -e --argjson want "{$DECIDED,$3}" '. == $want' <<<"$got" > /dev/null || fail "$1: facts $2 gave $got, not $3"
}

# The patch's own state, before any gate. Bugs: a card sent to a build it does not need, or landed with no review it does.
t_resumedecidestart() {
  . "$SRC/lib/resumeplan.sh"
  decides 'no kept patch' '"patch":"none","from":""' '"mode":""'
  decides 'plain apply' '"yeskept":false' '"mode":"session","note":"resumed from the kept patch of card c1: one session, then review"'
  decides 'three-way try' '"m3":true' '"mode":"session","note":"merged the kept patch of card c1 onto main: one session, then review"'
  decides 'yeskept' '"yeskept":true' '"mode":"land","note":"landing from the kept patch of card c1: no build and no review"'
  decides 'testkept' '"testkept":true' '"mode":"land","tland":true,"note":"starting at the tests from the kept patch of card c1: no build and no review"'
  decides 'dwunmetkept' '"dwunmetkept":true' '"mode":"review","dwtest":true,"note":"starting at the tests from the kept patch of card c1: no build, one review after"'
  decides 'dwunmetkept, merged' '"dwunmetkept":true,"m3":true' '"mode":"session","note":"merged the kept patch of card c1 onto main: one session, then review"'
  decides 'owner-land' '"rland":"owner-land"' '"mode":"land","rland":"owner-land","note":"landing from the kept patch of card c1: no build and no review, its review'\''s findings filed as follow-ups"'
  decides 'review-land' '"rland":"review-land","keptVerdict":"NO-GO"' '"mode":"land","rland":"review-land","note":"landing from the kept patch of card c1: no build and no review, its review'\''s findings filed as follow-ups"'
  decides 'stale drops the order to land' '"patch":"stale","rland":"owner-land"' '"mode":"stale","note":"the kept patch of card c1 cannot be read: built from nothing"'
}

MERGED='"note":"merged the kept patch of card c1 onto main: no session, one review of the merged change"'
PORT='"note":"the kept patch of card c1 no longer applies to main: one session brings it onto main, then review"'
PORTFIN='"note":"the kept patch of card c1 finished its review loop and no longer applies to main: one session brings it onto main, then one review of that port alone"'
# A merge git made alone and a port. Bugs: a merge landed with no review of it; a port of a finished loop went round the
# full loop, or one of a patch that would not land unreviewed got the one short review.
t_resumedecidemerge() {
  . "$SRC/lib/resumeplan.sh"
  local m='"patch":"merged","m3":true' p='"patch":"port"' why
  decides 'merge, loop finished' "$m,\"wasRebaseConflict\":true,\"keptVerdict\":\"NO-GO\"" '"mode":"merge","mg":true,"fin":"NO-GO",'"$MERGED"
  decides 'merge, yeskept' "$m,\"yeskept\":true" '"mode":"merge","mg":true,"fin":"GO",'"$MERGED"
  decides 'merge, testkept: not at its tests' "$m,\"testkept\":true" '"mode":"merge","mg":true,"fin":"GO",'"$MERGED"
  decides 'merge, owner-land' "$m,\"rland\":\"owner-land\"" '"mode":"merge","mg":true,"fin":"GO","rland":"owner-land",'"$MERGED"
  decides 'merge sent to a review: full loop' "$m,\"yeskept\":true,\"conditional\":true" \
    '"mode":"review","mg":true,"clearFinEnd":true,"note":"reviewing the kept patch of card c1 against the condition of Owner'\''s yes: no build"'
  decides 'merge, issue changed' "$m,\"yeskept\":true,\"keptway\":\"review\"" '"mode":"session","mg":true,"clearFinEnd":true,"note":"merged the kept patch of card c1 onto main: one session, then review"'
  decides 'port' "$p" '"mode":"port",'"$PORT"
  decides 'port, testkept' "$p,\"testkept\":true" '"mode":"port",'"$PORT"
  decides 'port, loop finished' "$p,\"wasRebaseConflict\":true,\"keptVerdict\":\"NO-GO\"" '"mode":"port","fin":"NO-GO",'"$PORTFIN"
  decides 'port, review-land' "$p,\"rland\":\"review-land\"" '"mode":"port","fin":"GO","rland":"review-land",'"$PORTFIN"
  decides 'port, another card'\''s review' "$p,\"wasRebaseConflict\":true,\"keptReviewOwn\":false" '"mode":"port",'"$PORT"
  decides 'port, no verdict' "$p,\"wasRebaseConflict\":true,\"keptVerdict\":\"none\"" '"mode":"port",'"$PORT"
  decides 'port, yeskept' "$p,\"yeskept\":true" '"mode":"port","fin":"GO",'"$PORTFIN"
  decides 'port, yeskept, each gate met' "$p,\"yeskept\":true,\"heldto\":true,\"visibleMatches\":true,\"inhFrom\":\"5\",\"inhPart\":true" '"mode":"port","fin":"GO",'"$PORTFIN"
  for why in '"keptway":"review"' '"conditional":true' '"heldto":true' '"inhFrom":"5"'; do
    decides "port, yeskept, $why: full loop" "$p,\"yeskept\":true,$why" '"mode":"port","clearFinEnd":true,'"$PORT"
    decides "port after a landing conflict, $why: still one review" "$p,\"wasRebaseConflict\":true,$why" '"mode":"port","fin":"GO",'"$PORTFIN"
  done
}

# The gates of a patch that would land with no review. Bugs: one landed against an issue, condition, approved section,
# mockup or inherited yes its review never read; an order to land was held by one of them.
t_resumedecidegates() {
  . "$SRC/lib/resumeplan.sh"
  local y='"yeskept":true' t='"testkept":true' o='"rland":"owner-land"' r='"rland":"review-land"' at='reviewing the kept patch of card c1' p
  local land='"mode":"land","note":"landing from the kept patch of card c1: no build and no review"' tests='"mode":"land","tland":true,"note":"starting at the tests from the kept patch of card c1: no build and no review"'
  local filed='"mode":"land","note":"landing from the kept patch of card c1: no build and no review, its review'\''s findings filed as follow-ups"'
  local cond='"mode":"review","note":"'$at' against the condition of Owner'\''s yes: no build"'
  local held='"mode":"review","note":"'$at' against the change Owner approved before the build: no build"'
  local inh='"mode":"review","note":"'$at': is its visible change part of the yes of #5? No build"'
  decides 'issue changed' "$y,\"keptway\":\"review\"" '"mode":"session","note":"resumed from the kept patch of card c1: the issue changed since its review: one session, then review"'
  decides 'issue changed, three-way try' "$y,\"m3\":true,\"keptway\":\"review\"" '"mode":"session","note":"merged the kept patch of card c1 onto main: one session, then review"'
  decides 'section changed, a session anyway' '"keptway":"build"' '"mode":"session","note":"resumed from the kept patch of card c1: one session, then review"'
  for p in '"patch":"applied"' '"patch":"port"' '"patch":"merged","m3":true'; do
    decides "section changed, $p" "$p,$y,\"keptway\":\"build\"" '"resetPatch":true,"clearFinEnd":true,"mg":'"$([[ $p != *merged* ]] && echo false || echo true)"',"note":"the issue'\''s section of what customers or staff will see changed since the review of the kept patch of card c1: built from nothing"'
  done
  decides 'yes with a condition' "$y,\"conditional\":true" "$cond"
  decides 'condition its review read' "$t,\"conditional\":true,\"sameyes\":true" "$tests"
  decides 'condition edited since' "$t,\"conditional\":true" '"tland":true,'"$cond"
  decides 'yes counted since' "$t,\"conditional\":true,\"sameyes\":true,\"keptway\":\"land\"" '"tland":true,'"$cond"
  decides 'sameyes, not a Test-step block' "$y,\"conditional\":true,\"sameyes\":true" "$cond"
  decides 'review-land, condition' "$r,\"conditional\":true" '"rland":"review-land",'"$cond"
  decides 'held' "$y,\"heldto\":true" "$held"
  decides 'held, matches' "$y,\"heldto\":true,\"visibleMatches\":true" "$land"
  decides 'another mockup' "$y,\"mockupSame\":false" '"mode":"review","note":"'"$at"' against the approved mockup stored since its review: no build"'
  decides 'another mockup, review-land' "$r,\"mockupSame\":false" '"rland":"review-land",'"$filed"
  decides 'inherited yes' "$y,\"inhFrom\":\"5\"" "$inh"
  decides 'inherited yes, part' "$y,\"inhFrom\":\"5\",\"inhPart\":true" "$land"
  decides 'owner-land passes each gate' "$o,\"conditional\":true,\"heldto\":true,\"mockupSame\":false,\"inhFrom\":\"5\"" '"rland":"owner-land",'"$filed"
}

# The owner's feedback on a retry. Bug: a card that would land or be reviewed never read it, as only a session does.
t_resumedecidenotes() {
  . "$SRC/lib/resumeplan.sh"
  local s='"mode":"session","clearFinEnd":true,"note":"resumed from the kept patch of card c1 with owner retry feedback: one session, then review"'
  decides 'notes, session' '"hasNotes":true' '"mode":"session","clearFinEnd":true,"note":"resumed from the kept patch of card c1: one session, then review"'
  decides 'notes, land at the tests' '"hasNotes":true,"testkept":true' "$s"
  decides 'notes, review' '"hasNotes":true,"dwunmetkept":true' "$s"
  decides 'notes, owner-land' '"hasNotes":true,"rland":"owner-land"' "$s"
  decides 'notes, merge' '"hasNotes":true,"patch":"merged","m3":true,"yeskept":true' "${s/resumed from the kept patch of card c1/merged the kept patch of card c1 onto main}"
  decides 'notes, port' '"hasNotes":true,"patch":"port"' '"mode":"port",'"$PORT"
  decides 'notes, port of a finished loop' '"hasNotes":true,"patch":"port","rland":"owner-land"' '"mode":"port","clearFinEnd":true,"note":"the kept patch of card c1 no longer applies to main: one session brings it onto main with owner retry feedback, then review"'
  decides 'notes, stale' '"hasNotes":true,"patch":"stale"' '"mode":"stale","note":"the kept patch of card c1 cannot be read: built from nothing"'
}

R1='{"event":"round","round":1}' R2='{"event":"round","round":2}' TOLD='{"event":"reviewed","reused":false}' REUSED='{"event":"reviewed","reused":true}'
# Bug: a reused review, written before the round, counted as told it, so a retry's first review lost the round.
t_roundstate() {
  . "$SRC/lib/resumeplan.sh"
  state() { # <what> <answered> <untold> <round> <event>...
    local got; got=$(roundstate "$(printf '%s\n' "${@:5}")") && [ "$got" = "{\"answered\":$2,\"untold\":$3,\"round\":$4}" ] || fail "$1: $got"
  }
  state 'no event' false true null
  state 'new round' false true 1 "$R1"
  state 'a review' true false 1 "$R1" "$TOLD"
  state 'a reused review' true true 1 "$R1" "$REUSED"
  state 'a new round after a review' false true 2 "$R1" "$TOLD" "$R2"
  state 'a review after a reused one' true false 1 "$R1" "$REUSED" "$TOLD"
  state 'a reused review after a review' true false 1 "$R1" "$TOLD" "$REUSED"
  state 'a review with no round' true false null "$TOLD"
  ! roundstate '{"event":"reviewed"}' > /dev/null 2>&1 || fail "a review event that does not say if it was reused was read"
}

# cardreview() and rounded() write the ledger and keptrep() reads it. Bugs: a review left the ledger unwritten, or wrote
# the old empty files; a ledger that could not be written was passed over, so a retry told the round again.
t_roundledger() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo changed >> a.txt' a.txt first
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$(declare -f told)"'
    c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=1 rounds=0 rv=$REVIEW prv="" refix="" fixtree="" reviewcount=0
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; minor() { :; }; judgeon() { echo "[]"; }; block() { echo "block: $4"; }
    reusable() { [ -n "${REUSE:-}" ] && echo "{\"reused\":\"x\"}"; }
    reviewed() { printf "%s\n" "[P1] a.txt:1 wrong word" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    judgecall() { echo "{\"failed\": \"stub\"}"; return 1; }
    now() { keptrep; echo "$1: $(cat "$wt.rounds/events.jsonl" 2>/dev/null | tr "\n" " ")rep=${rep:+yes}"; }
    cardreview; now first
    mkdir -p "$wt.rounds"; : > "$wt.rounds/told"; : > "$wt.rounds/answered" # as copied from a card kept before the ledger
    told 1 "echo more >> b.txt" && refix=1; now round
    REUSE=1; cardreview; now reused
    REUSE=""; pass=2 refix=1; cardreview; now reviewed
    ls "$wt.rounds"
    rm "$wt.rounds/events.jsonl" && mkdir "$wt.rounds/events.jsonl" && pass=3 && cardreview'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qxF 'first: rep=' <<<"$out" || fail "a first review, with no fix round yet, wrote an event or found a repeat: $out"
  grep -qxF "round: $R1 rep=" <<<"$out" || fail "the fix round was not recorded as unanswered: $out"
  grep -qxF "reused: $R1 $REUSED rep=yes" <<<"$out" || fail "a reused review did not answer the round, or its repeat was lost: $out"
  grep -qxF "reviewed: $R1 $REUSED $TOLD rep=yes" <<<"$out" || fail "a review after the round was not recorded as told it: $out"
  ! grep -qxE 'told|answered' <<<"$out" || fail "the rounds folder holds an old empty file: $out"
  grep -q '^block: review 3: .*events.jsonl' <<<"$out" || fail "a review whose event could not be written did not block the card: $out"
}

# cardfix() with a ledger, then a findings file, it cannot write (a folder has its name). Bug: the card went on to its
# next review (go=next) with no refix, so that review was not told the fix round.
t_roundunwritten() {
  nogo_onereview
  mixedreview "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LIMITSTATE"'
    session() { echo fixed >> "$1/a.txt"; mkdir -p "$1.rounds/$f.jsonl"; echo "{}"; } # after the reads before the session
    checked() { :; }; block() { echo "block: $4"; }
    for f in none events findings; do
      rm -rf "$wt.rounds"
      ( go=end; cardfix; echo "$f: go=$go refix=$refix" )
    done'
  local out; out=$(sed "s|$FXWT|\$wt|g" "$T/$CASE/run.out")
  grep -qxF 'none: go=next refix=1' <<<"$out" || fail "a recorded fix round did not go on to its review: $out"
  [ "$(grep -cxF 'block: fix: the engine could not record fix round 1 in $wt.rounds' <<<"$out")" = 2 ] \
    && grep -qxF 'events: go=end refix=' <<<"$out" && grep -qxF 'findings: go=end refix=' <<<"$out" \
    || fail "a fix round whose event or findings could not be written did not block the card: $out"
}

# A second fix round whose findings, then whose event, cannot be written, through cardfix(), the real block() and the
# retry's resumeplan(). What must stay true: the kept ledger and findings.jsonl both have a round or neither has; the other
# reader is the retry. Bug: the ledger kept round 2 with no findings, so the retry's review was told its diff with no ids.
# findings.2.jsonl, which may stay, counts for nothing without the ledger's line: the retry at the end shows it.
t_roundhalfkept() {
  nogo_onereview
  mixedreview "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LIMITSTATE"'
    session() { echo fixed >> "$1/a.txt"; echo "{}"; }
    checked() { :; }
    cardfix && [ "$go" = next ] && roundreviewed "$wt" false && command cp -R "$wt.rounds" "$STUB/rounds" || exit 3
    refix="" p1fix="" # the next review, with a finding of its own, goes to round 2 (roundno())
    printf "%s\n" "[P1] b.txt:1 loses the name" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    ( roundrecorded() { return 1; }; block() { echo "event: $4"; }; go=end; cardfix )
    diff -r -x "*.diff" -x findings.2.jsonl "$STUB/rounds" "$wt.rounds" && echo "event: as before"
    rm "$wt.rounds/2.diff" # so the next round is 2 again (roundno())
    jq() { case " $* " in *" rvs "*) printf "{\"id\":"; return 1 ;; esac; command jq "$@"; } # a full disk: half a line, then the failure
    go=end; cardfix; echo "findings: go=$go"'
  local k=$ST/kept/c7 out; out=$(cat "$T/$CASE/run.out")
  grep -q '^event: fix: .*could not record fix round 2' <<<"$out" && grep -qxF 'event: as before' <<<"$out" || fail "a round whose event could not be written left its findings: $out"
  grep -qxF 'findings: go=end' <<<"$out" && [ -n "$(st 'select(.card == "c7" and .step == "blocked" and (.reason | contains("could not record fix round 2")))')" ] \
    || fail "a round whose findings could not be written did not block the card: $out $(st 'select(.card == "c7") | "\(.step) \(.reason)"')"
  diff -r -x '*.diff' -x findings.2.jsonl "$STUB/rounds" "$k/c7.rounds" || fail "the kept rounds folder has part of round 2 (diff above)"
  loop retry 7 >/dev/null || fail "retry of #7 exited non-zero"
  # shellcheck disable=SC2016 # expanded where resumed() runs it, with the engine loaded
  resumed 7 'echo "retry: $mode refix=${refix:-}"'
  grep -qxF 'retry: session refix=' "$T/$CASE/run.out" || fail "the retry's review is told a round that was not recorded: $(cat "$T/$CASE/run.out")"
}

# A card killed in cardfix() after round 2 is in the ledger and before its findings are in findings.jsonl, then ended as
# `conveyor.sh shut` ends it (endcard()) and retried. What must stay true: once the retry took the folder up, both files
# have the round; the other reader is the retry. Bug: its review was told round 2's diff with no finding ids.
t_roundkilled() {
  nogo_onereview
  mixedreview "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LIMITSTATE"'
    session() { echo fixed >> "$1/a.txt"; echo "{}"; }
    checked() { :; }
    cardfix && [ "$go" = next ] && roundreviewed "$wt" false || exit 3
    refix="" p1fix=""
    printf "%s\n" "[P1] b.txt:1 loses the name" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    ( mv() { case "$*" in *"/findings.jsonl") kill -KILL "$BASHPID" ;; esac; command mv "$@"; }; go=end; cardfix ); echo "killed: $?"
    echo "ledger: $(tail -n 1 "$wt.rounds/events.jsonl") findings: $(jq -s "last.round" "$wt.rounds/findings.jsonl")"
    endcard "$c" "$n" "" fix "$OWNSHUT"; echo "ended: $?"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qxF 'killed: 137' <<<"$out" && grep -qxF "ledger: $R2 findings: 1" <<<"$out" && grep -qxF 'ended: 0' <<<"$out" \
    || fail "the card was not killed between its two writes and then ended: $out"
  loop retry 7 >/dev/null || fail "retry of #7 exited non-zero"
  # shellcheck disable=SC2016 # expanded where resumed() runs it, with the engine loaded
  resumed 7 'echo "retry: refix=${refix:-}"; echo "round 1: $(jq -s "any(.[]; .round == 1)" "$wt.rounds/findings.jsonl")"; rereview c9 "$wt" "$refix"'
  out=$(cat "$T/$CASE/run.out")
  grep -qxF 'retry: refix=2' <<<"$out" && grep -qE '^E[0-9]+ \[P1\] b\.txt:1 loses the name$' <<<"$out" && grep -qxF 'round 1: true' <<<"$out" \
    || fail "the retry did not take up round 2 with its findings: $out"
}

# cardfix() after a fix session that left a name of the rounds folder, or the folder, as a symlink to the outside.
# Bug: the engine wrote through it, over a file outside the worktree.
t_roundlinked() {
  nogo_onereview
  mixedreview "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LIMITSTATE"'
    mkdir "$STUB/out"
    session() {
      echo fixed >> "$1/a.txt"
      rm -rf "$1.rounds"
      if [ "$f" = folder ]; then ln -s "$STUB/out" "$1.rounds"; else mkdir "$1.rounds" && ln -s "$STUB/out/file" "$1.rounds/$f"; fi || exit 3
      echo "{}"
    }
    checked() { :; }; block() { echo "block: $4"; }
    for f in findings.1.jsonl events.jsonl findings.jsonl folder; do
      rm -rf "$wt.rounds"; echo theirs > "$STUB/out/file"
      ( go=end; cardfix; echo "$f: go=$go" )
      [ "$f" != events.jsonl ] || roundreviewed "$wt" false || echo "$f: review not recorded"
      echo "$f: outside $(ls "$STUB/out") $(cat "$STUB/out/file")"
      [ "$f" != findings.1.jsonl ] || [ -L "$wt.rounds/findings.jsonl" ] || echo "$f: findings of round $(jq -s "last.round" "$wt.rounds/findings.jsonl")"
    done'
  diff - <(sed "/^conveyor: /d; s|$FXWT|\$wt|g" "$T/$CASE/run.out") <<'EOF' || fail "a fix round was written through a symlink, or not refused (diff above: < wanted, > got)"
findings.1.jsonl: go=next
findings.1.jsonl: outside file theirs
findings.1.jsonl: findings of round 1
block: fix: the engine could not record fix round 1 in $wt.rounds
events.jsonl: go=end
events.jsonl: review not recorded
events.jsonl: outside file theirs
block: fix: the engine could not record fix round 1 in $wt.rounds
findings.jsonl: go=end
findings.jsonl: outside file theirs
block: fix: the engine could not record fix round 1 in $wt.rounds
folder: go=end
folder: outside file theirs
EOF
}

# cardfix() while a process its fix session left running swaps the rounds folder for a symlink after the engine checked
# it: at the write of the deferred findings (1), the diff (2), the findings (3) and the event (4), and at the last
# rename; or puts a symlink where the diff's new file goes, to a file (link) or to a FIFO with a reader (fifo). Then a
# round with no swap, and savedeferred() and healstree(), with a symlink left at a name each wrote through.
# What must stay true: no file outside changes or goes, a FIFO is sent nothing, a round is recorded only where the next
# review reads it, and only the owner can read its files. Bugs: each step resolved the path again, so the engine replaced
# files of the same name in the linked folder; the diff went to the FIFO's reader; a swap at the last rename went on to
# a review (go=next) that found no findings; the files had the umask's mode (644).
t_roundswapped() {
  nogo_onereview
  mixedreview "$FXWT.review"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LIMITSTATE"'
    export LC_ALL=C # The diff below reads the exclusive open error from dd.
    mkdir "$STUB/out"
    for f in 1.diff findings.1.jsonl findings.jsonl events.jsonl told file; do echo "{\"id\":\"E9\"}" > "$STUB/out/$f"; done
    cp -R "$STUB/out" "$STUB/before"
    outside() { diff -r "$STUB/before" "$STUB/out" && echo "$1: outside as before"; rm -rf "$STUB/out"; cp -R "$STUB/before" "$STUB/out"; }
    session() { echo fixed >> "$1/a.txt"; echo "{}"; }
    checked() { :; }; block() { echo "block: $4"; }
    swap() { command mv -- "$wt.rounds" "$wt.was" && ln -s "$STUB/out" "$wt.rounds" && : > "$STUB/swapped"; }
    mktemp() {
      case "$*" in *new.XXXXXX) ;; *) command mktemp "$@"; return ;; esac
      echo >> "$STUB/writes"
      [ "$(wc -l < "$STUB/writes")" != "$at" ] || swap
      local p; p=$(command mktemp "$@") || return 1
      case "$at $(wc -l < "$STUB/writes")" in
        "link 2") ln -sfn "$STUB/out/file" "$p" && : > "$STUB/swapped" ;;
        "fifo 2") ln -sfn "$STUB/fifo" "$p" && : > "$STUB/swapped" ;;
      esac
      echo "$p"
    }
    # The second pattern: a FIFO that was written and then renamed to 1.diff would hold the next read of it for ever.
    mv() { case "$at $*" in "rename "*"/findings.jsonl") swap ;; "fifo "*"/1.diff") return 1 ;; esac; command mv "$@"; }
    mkfifo "$STUB/fifo" && exec {reader}<>"$STUB/fifo" || exit 3
    for at in 1 2 3 4 rename link fifo; do
      rm -rf "$wt.rounds" "$wt.was" "$STUB/writes" "$STUB/swapped"
      ( go=end; cardfix; echo "$at: go=$go" )
      [ -e "$STUB/swapped" ] || echo "$at: no swap"
      outside "$at"
    done
    read -t 0 -u "$reader" && echo "fifo: the reader was sent data"
    exec {reader}>&-
    at=""; rm -rf "$wt.rounds"
    ( umask 022; go=end; cardfix; echo "plain: go=$go, $(find "$wt.rounds" -type f -perm 600 | wc -l) of $(find "$wt.rounds" -type f | wc -l) files mode 600" )
    rm -rf "$wt.rounds"; mkdir "$wt.rounds"; ln -s "$STUB/out/file" "$wt.rounds/deferred.new"; ln -s "$STUB/out/file" "$wt.rounds/heals.jsonl"
    earlier="[P2] a.txt:1 kept"; savedeferred && echo "deferred: $(cat "$wt.rounds/deferred")"
    healstree "$wt" "[P3] a.txt:1 wrong" || echo "heals: refused"
    rm "$wt.rounds/heals.jsonl"; healstree "$wt" "one" && healstree "$wt" "two" && echo "heals: $(wc -l < "$wt.rounds/heals.jsonl") lines"
    outside others'
  diff - <(sed "/^conveyor: /d; /^dd: failed to open .*File exists$/d; s|$FXWT|\$wt|g" "$T/$CASE/run.out") <<'EOF' || fail "a rounds folder or file swapped for a symlink let the engine write outside or lose the round, or its files are not the owner's only (diff above: < wanted, > got)"
block: fix: could not separate the findings for follow-ups
1: go=end
1: outside as before
block: fix: the engine could not record fix round 1 in $wt.rounds
2: go=end
2: outside as before
block: fix: the engine could not record fix round 1 in $wt.rounds
3: go=end
3: outside as before
block: fix: the engine could not record fix round 1 in $wt.rounds
4: go=end
4: outside as before
block: fix: the engine could not record fix round 1 in $wt.rounds
rename: go=end
rename: outside as before
block: fix: the engine could not record fix round 1 in $wt.rounds
link: go=end
link: outside as before
block: fix: the engine could not record fix round 1 in $wt.rounds
fifo: go=end
fifo: outside as before
plain: go=next, 4 of 4 files mode 600
deferred: [P2] a.txt:1 kept
heals: refused
heals: 2 lines
others: outside as before
EOF
}

# A card with rounds kept before the ledger, killed in cardreview() as it writes the ledger's first event, then ended and
# retried. What must stay true: the old empty files count until an event is there; the other reader is the retry. Bug:
# the kill left an empty ledger, so a round a review had been told was told again, and its answer was lost.
t_roundfirstkilled() {
  nogo_onereview
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$LIMITSTATE"'
    mkdir "$wt.rounds" && : > "$wt.rounds/told" && : > "$wt.rounds/answered" || exit 3
    echo "{\"id\":\"E1\",\"round\":1,\"line\":\"[P1] a.txt:1 wrong word\",\"level\":\"P1\",\"mkey\":\"a.txt:1 wrong word\"}" > "$wt.rounds/findings.jsonl"
    ( printf() { case "$*" in *"{\"event\":"*) kill -KILL "$BASHPID" ;; esac; builtin printf "$@"; }
      limitreview "[P1] a.txt:1 wrong word" "USER-VISIBLE: no" "VERDICT: NO-GO" ); echo "killed: $?"
    endcard "$c" "$n" "" review "$OWNSHUT"; echo "ended: $?"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qxF 'killed: 137' <<<"$out" && grep -qxF 'ended: 0' <<<"$out" || fail "the card was not killed in the ledger's first write and then ended: $out"
  loop retry 7 >/dev/null || fail "retry of #7 exited non-zero"
  # shellcheck disable=SC2016 # expanded where resumed() runs it, with the engine loaded
  resumed 7 'roundanswered "$wt"; echo "retry: answered $? refix=${refix:-} $(ls "$wt.rounds/findings.jsonl" > /dev/null && echo kept)"'
  grep -qxF 'retry: answered 0 refix= kept' "$T/$CASE/run.out" || fail "the retry is told a round a review saw, or lost its answer: $(cat "$T/$CASE/run.out")"
}

# resumeplan() over the rounds a blocked card kept. Bugs: the retry's first review was not told an unanswered round, or
# was told one again; a folder kept before the ledger lost what its empty files say, also once a reused review starts a
# ledger there, or got two events for one fresh review; a ledger that is broken, or that fails as it is read (a folder
# here) or copied, was read as no rounds.
t_roundsresumed() {
  resumesetup 9
  portkept 9 c1-9 'the build failed (exit 3)' 'echo uno > a.txt' "$NOGO"
  mkdir -p "$K/c1-9.rounds"
  printf '%s\n' '{"id":"E1","round":1,"line":"[P1] a.txt:1 wrong word","level":"P1","mkey":"a.txt:1 wrong word"}' \
    '{"id":"E1","round":2,"line":"[P1] a.txt:1 wrong word","level":"P1","mkey":"a.txt:1 wrong word"}' > "$K/c1-9.rounds/findings.jsonl"
  loop retry 9 >/dev/null || fail "retry of #9 exited non-zero"
  # shellcheck disable=SC2016 # expanded where resumed() runs it, with the engine loaded
  resumed 9 '
    take() { # <what> <old files> <event>...: the next card takes up the kept rounds in that state
      local w=$1 f; rm -f "$fromk/$from.rounds"/{events.jsonl,told,answered}
      for f in $2; do : > "$fromk/$from.rounds/$f"; done
      shift 2; [ $# = 0 ] || printf "%s\n" "$@" > "$fromk/$from.rounds/events.jsonl"
      git -C "$wt" reset -q --hard; rm -rf "$wt".*; refix="" err=""
      resumeplan || { echo "$w: err=$err"; return 0; }
      keptrep; echo "$w: $mode refix=$refix rep=${rep:+yes}"
    }
    '"R1='$R1' R2='$R2' TOLD='$TOLD' REUSED='$REUSED'"'
    take unanswered "" "$R1" "$TOLD" "$R2"
    take reviewed "" "$R1" "$R2" "$TOLD"
    take reused "" "$R1" "$R2" "$REUSED"
    take ledgerfirst "told answered" "$R2"
    take oldunanswered ""
    take oldreviewed "told answered"
    roundreviewed "$wt" true; rounduntold "$wt" > /dev/null; echo "oldreviewed, then reused: untold $?"
    take oldreviewed "told answered"
    roundreviewed "$wt" false; echo "oldreviewed, then fresh: $(cat "$wt.rounds/events.jsonl")"
    take oldreused answered
    take broken "" "{\"event\""
    rm "$fromk/$from.rounds/events.jsonl"; mkdir "$fromk/$from.rounds/events.jsonl"
    take unreadable "" 2>/dev/null # its rm leaves the folder
    keptrep 2>/dev/null; echo "unreadable: keptrep $?"
    rmdir "$fromk/$from.rounds/events.jsonl"
    cp() { [ "$1" != -R ] && command cp "$@"; }; take uncopied "" "$R2"; unset -f cp
    echo "{" > "$fromk/$from.rounds/findings.jsonl"; take oldbroken ""'
  diff - <(sed "/^jq: /d; s|$T/$CASE/cards/c9|\$wt|; s|$K|\$K|" "$T/$CASE/run.out") <<'EOF' || fail "the kept rounds were not taken up as their ledger or old files say (diff above: < wanted, > got)"
unanswered: session refix=2 rep=
reviewed: session refix= rep=yes
reused: session refix=2 rep=yes
ledgerfirst: session refix=2 rep=
oldunanswered: session refix=2 rep=
oldreviewed: session refix= rep=yes
oldreviewed, then reused: untold 1
oldreviewed: session refix= rep=yes
oldreviewed, then fresh: {"event":"reviewed","reused":false}
oldreused: session refix=2 rep=yes
broken: err=worktree: the engine could not take up the fix rounds kept from card c1-9 ($wt.rounds)
unreadable: err=worktree: the engine could not take up the fix rounds kept from card c1-9 ($wt.rounds)
unreadable: keptrep 1
uncopied: err=worktree: the engine could not copy the fix rounds kept from card c1-9 ($K/c1-9.rounds)
oldbroken: err=worktree: the engine could not take up the fix rounds kept from card c1-9 ($wt.rounds)
EOF
}
