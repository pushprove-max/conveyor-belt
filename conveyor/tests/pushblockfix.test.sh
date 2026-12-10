#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 1683, slice 2): a push that its pre-push hook refused (kind check: it will not pass on a retry)
# gets a fix card made by the engine as a red main's is (redfix.sh pushred()), picked ahead of the queue and with the
# cap reached (redpick(), run.sh redfix()); its landing is pushed at once (push.sh pushturn(): pushfixowed()); and
# the owner's Needs you item for the block is there only while the owner has something to do, naming the fix card; a
# block origin no longer has gets no card; and a fix card's cases passing on main does not close it while its push
# check fails (card.sh cardbuild(), bugproof.sh bugproof(), followups.sh nochange()).
# The fixtures are pushflaky.test.sh's (pfix, pnow), pushtests.test.sh's (pushfix, pushnow, PUSHTURN, STUBPUSH),
# mainredproof.test.sh's (redsetup, redbuild, redcheck), mainredreplaced.test.sh's (replfix) and mainred.test.sh's (eng), each in its helpers/ file,
# which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredreplaced.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushflaky.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# pfix's landing c1 (issue 1) pushed through main's pre-push hook, which fails the check typecheck-web (no test file):
# the real push (pnow) holds it as a failed check. Sets base and l1.
blockedpush() {
  pfix; echo 'push-checks: FAILED typecheck-web' > "$STUB/hook-says"; pnow
  [ "$(st 'select(.step == "push") | "\(.kind) \(.check) \(.sha)"')" = "check typecheck-web $l1" ] \
    || fail "the hook's failed check was not recorded as one on c1's commit: $(st 'select(.step == "push")') $(cat "$T/$CASE/push.out")"
}

# Done when 1. Bug it catches: a push held by a failed check got no fix card, so with the belt full (the cap reached)
# the next card picked was a queued issue, or none, and the owner had to order the fix. The real push files the block;
# #5 is queued and the loop's own card of #7 fills its one slot (cap 1). The loop's turn (turnask(), then turnpick())
# runs as run() runs it, with cardrun() stubbed to say what it was given, as the card's run is not under test: the card
# it starts is the block's fix card, of issue 0, titled after the check, in the slot beyond the cap; not #5. A turn
# that stopped asking redfix() at the cap starts nothing. Its brief names the check, the landing and the hook's output.
# took and bhold are run()'s, as in t_redtestsretried (redcap.test.sh): with the runner's own `took` (a number) or no
# bhold, turnask() stopped under set -u (`${#took[@]}` in bash 5.3; bhold unbound), and the turn started nothing.
t_pushblockpick() {
  local l1 out c
  blockedpush
  jq -cs . <(issue 5 2026-01-05 P1) > "$STUB/issues.json"
  jq -cn '{card: "c20260101T000000-x-7", issue: 7, step: "picked", time: "2026-11-18T10:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  fx_in 'cd "$R" && declare -A shuts=() mine=([1]="c20260101T000000-x-7 7") ranon=() took=()
    cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= ctl=$(ctl) left=-1 started=0 pct= serve= pusher= picked=
    cardrun() { echo "started $1 $2"; }
    turnask >/dev/null 2>&1; echo "red $red"; turnpick || :; wait'
  out=$(cat "$T/$CASE/run.out"); c=$(tail -n 1 <<<"$out"); c=${c#started }; c=${c%% *}
  [ "$(head -n 1 <<<"$out")" = "red $l1" ] && [[ $(tail -n 1 <<<"$out") =~ ^started\ c[0-9]{8}T[0-9]{6}-.*-0\ 0$ ]] \
    || fail "with the belt full (cap 1, #7 on it) and #5 queued, the loop's turn did not start the push block's fix card (turnask, turnpick; exit $RC): $out"
  [ "$(st "select(.card == \"$c\" and .step == \"picked\") | [.title, .mainRed, .beyond] | join(\"|\")")" = "Push blocked: typecheck-web fails on main|$l1|main is red" ] \
    && [ -z "$(st 'select(.issue == 5) | .card')" ] || fail "the fix card's picked line does not name the check, main's commit and the slot beyond the cap, or #5 was picked: $(st 'select(.step == "picked")')"
  fx_in "redissue $c"
  jq -e '.title == "Push blocked: typecheck-web fails on main" and (.body | contains("failed its check typecheck-web") and contains("The push was for card c1 (#1)")
    and contains("push-checks: FAILED typecheck-web") and contains("Done when: the check typecheck-web passes on main."))' "$T/$CASE/run.out" >/dev/null \
    || fail "the fix card's brief (redissue $c) does not name the check, the landing and the hook's output: $(cat "$T/$CASE/run.out")"
  # The same check failing again while that card is open makes no second card.
  fx_in "pushred $(printf 'b%.0s' {1..40}) typecheck-web c2 2 && jq -c '[.reds[] | .card]' \"\$MAINRED\""
  [ "$(cat "$T/$CASE/run.out")" = "[\"$c\"]" ] || fail "a second failure of typecheck-web while its fix card $c is open made another entry: $(cat "$T/$CASE/run.out")"
}

# Done when 2. Bug it catches: the fix card's landing waited for the rule Push after a combined test run (set for 5
# landings, 3 landed), so the landings the block held stayed unpushed after their fix was in. c2's push failed its check
# (pushred(), as the push files it), the fix card cf was picked (redpick()) and lands l3: the next turn (pushturn())
# pushes it. Before cf lands, the same turn holds the push for the rule: only the fix card's landing goes past it.
t_pushblockland() {
  local l1 l2 l3 c
  pushfix false
  loop control rules push=on pushbatch=on pushbatchwhen=5 > /dev/null || fail "control rules push=on pushbatch=on pushbatchwhen=5 failed"
  fx_in "cd \"\$R\" && pushred $l2 typecheck-web c2 2 && locked redpick"
  c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the push block's fix card was not picked (pushred $l2 typecheck-web c2 2, then redpick): $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ ! -e "$STUB/pushcalls" ] && [ "$(cat "$T/$CASE/push.out")" = 'the rule Push after a combined test run holds the push until its run is due (pushbatchwhen)' ] || fail "before the fix card landed, the turn did not hold the push for the rule: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
  echo good > "$R/lib/cart.js" && git -C "$R" commit -qam fix && l3=$(git -C "$R" rev-parse HEAD) || fail "the fix could not be committed"
  fx_in "append \"\$(line $c 0 landed ok '{\"sha\":\"$l3\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "the fix card's landed line could not be written: $(cat "$T/$CASE/run.out")"
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls" 2>&1)" = "$c 0" ] && [ "$(cat "$T/$CASE/push.out")" = null ] \
    || fail "the landed fix card $c of the push block was not pushed at the next turn: $(cat "$STUB/pushcalls" "$T/$CASE/push.out" 2>&1)"
}

# Done when 3. Bug it catches: Needs you said "push blocked" with nothing for the owner to do while the engine's fix
# card was queued, on the belt or landed and waiting for its push (the review of the first try: the item came back in
# that last gap), and did not name the fix card once it did need the owner. Health names the fix card and where it
# is (pushError.fix); the snapshot's Needs you has no push item while the card is on the belt, nor once it has landed
# with the rule Push when a card lands on (the loop pushes it); blocked, or landed with that rule off (the owner must
# push: the second review's finding), the item names it. Third review, E8: with no loop running, the fix card not
# picked yet needs the owner too (nothing picks it or pushes main), so health's needsYou is true and Needs you has the
# block. Health reads a loop as running while the loop's run lock is held: the case holds it, as a running loop does.
t_pushblockneeds() {
  local l1 c s l3 lk
  blockedpush
  loop control rules push=on > /dev/null || fail "control rules push=on failed"
  [ "$(loop health | jq -c '[.loop, (.pushError.fix | [.card, .state, .needsYou])]')" = '[false,[null,"queued",true]]' ] \
    || fail "with no loop running and the fix card not picked, health does not say the owner must act: $(loop health | jq -c '{loop, pushError}')"
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push) | [.fix.state, (.reason | contains("Its fix card is not picked yet, and no loop is running"))]]' <<<"$s")" = '[["queued",true]]' ] \
    || fail "with no loop running and the fix card not picked, Needs you does not list the push block: $(jq -c .needsYou.blocked <<<"$s")"
  exec {lk}>>"$ST/cards.jsonl.run" && flock -n "$lk" || fail "the loop's run lock could not be taken"
  [ "$(loop health | jq -c '[.loop, (.pushError.fix | [.card, .state, .needsYou])]')" = '[true,[null,"queued",false]]' ] \
    || fail "with a loop running, health says the owner must act on the queued fix card: $(loop health | jq -c '{loop, pushError}')"
  # Review finding E12: a paused loop runs but picks no card (pick(), lib/pick.sh), so the queued fix card needs the
  # owner to resume it, and Needs you says so.
  loop control pause > /dev/null || fail "control pause failed"
  [ "$(loop health | jq -c '[.loop, .state, (.pushError.fix | [.state, .needsYou])]')" = '[true,"paused",["queued",true]]' ] \
    || fail "with the loop running but paused and the fix card not picked, health does not say the owner must act: $(loop health | jq -c '{loop, state, pushError}')"
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push) | .reason | contains("the loop is paused, so it picks no card: resume the loop")]' <<<"$s")" = '[true]' ] \
    || fail "with the loop paused and the fix card not picked, Needs you does not list the push block saying resume: $(jq -c .needsYou.blocked <<<"$s")"
  loop control resume > /dev/null || fail "control resume failed"
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the push block's fix card was not picked: $(cat "$T/$CASE/run.out")"
  [ "$(loop health | jq -c '.pushError.fix | [.card, .state, .needsYou]')" = "[\"$c\",\"picked\",false]" ] || fail "health does not name the fix card on the belt: $(loop health | jq -c .pushError)"
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push)]' <<<"$s")" = '[]' ] || fail "with fix card $c on the belt, Needs you lists the push block: $(jq -c .needsYou.blocked <<<"$s")"
  fx_in "append \"\$(line $c 0 blocked fail '{\"reason\":\"build: no change\"}')\""; [ "$RC" = 0 ] || fail "the fix card's blocked line could not be written: $(cat "$T/$CASE/run.out")"
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push) | [.fix.card, .fix.state, (.reason | contains("Its fix card \($c) is blocked"))]]' --arg c "$c" <<<"$s")" = "[[\"$c\",\"blocked\",true]]" ] \
    || fail "with fix card $c blocked, Needs you does not list the push block naming it: $(jq -c .needsYou.blocked <<<"$s")"
  echo fixed > "$R/fixed.txt" && git -C "$R" add fixed.txt && git -C "$R" commit -qm fix && l3=$(git -C "$R" rev-parse HEAD) || fail "the fix could not be committed"
  fx_in "append \"\$(line $c 0 landed ok '{\"sha\":\"$l3\",\"product\":true}')\""; [ "$RC" = 0 ] || fail "the fix card's landed line could not be written: $(cat "$T/$CASE/run.out")"
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push)]' <<<"$s")" = '[]' ] || fail "with fix card $c landed and push=on, Needs you lists the push block: $(jq -c .needsYou.blocked <<<"$s")"
  loop control rules push=off > /dev/null || fail "control rules push=off failed"
  # Fourth review: with the rule off and the loop stopped too, the item said "start the loop", which a started loop
  # does not answer (owed(), lib/push.sh): the run lock is let go, and the item must still say Push now.
  exec {lk}>&-
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push) | [.fix.card, .fix.state, (.reason | contains("Its fix card \($c) landed") and contains("Push now") and (contains("start the loop") | not) and (contains("waits until a fix lands") | not))]]' --arg c "$c" <<<"$s")" = "[[\"$c\",\"landed\",true]]" ] \
    || fail "with fix card $c landed, push=off and no loop running, Needs you does not list the push block naming it with Push now, or still says the push waits for a fix that is on main: $(jq -c .needsYou.blocked <<<"$s")"
}

# Self-heals entry h4ed5e3021a09. Bug it catches: a running loop limited by --only picks no fix card (pick(),
# lib/pick.sh), but health's needsYou was false for the queued fix card, so status hid the push block while it ran.
# The case holds the run lock; the real turnsay() writes loop.json with run()'s variables of `run --only 5`, and its
# process is then made the case's own shell, which holds the lock.
t_pushblockonly() {
  local l1 lk t s
  blockedpush
  exec {lk}>>"$ST/cards.jsonl.run" && flock -n "$lk" && t=$( . "$SRC/lib/portable.sh"; p_started $$) && [ -n "$t" ] || fail "the loop's run lock or start time"
  fx_in 'ONLY="[5]" self=x now=running why="" building=0 idles=0 rev=0 tst=0 running=0 runcards="" blockrun=0 bhold="" said=""; turnsay'
  jq -c --argjson p $$ --arg t "$t" '.pid = $p | .started = $t' "$ST/loop.json" > "$ST/loop.json.new" && mv "$ST/loop.json.new" "$ST/loop.json" \
    && [ "$(jq -c .only "$ST/loop.json")" = '[5]' ] || fail "turnsay did not write the run's --only list: $(cat "$T/$CASE/run.out" "$ST/loop.json")"
  [ "$(loop health | jq -c '[.loop, (.pushError.fix | [.state, .needsYou, .only])]')" = '[true,["queued",true,true]]' ] \
    || fail "with a loop of --only running and the fix card not picked, health does not say the owner must act: $(loop health | jq -c '{loop, pushError}')"
  s=$(loop snapshot --fresh 2>/dev/null)
  [ "$(jq -c '[.needsYou.blocked[] | select(.push) | .reason | contains("picks no fix card: stop it and start the loop without --only")]' <<<"$s")" = '[true]' ] \
    || fail "with a loop of --only running, Needs you does not list the push block saying why: $(jq -c .needsYou.blocked <<<"$s")"
  exec {lk}>&-
}

# Self-heals entry h52246cb30949. Bug it catches: `conveyor.sh health` read the fix card's last line as its state, so a
# fit line (fitrec(), lib/claim.sh), which leaves a card at its stage, showed as the state "fit".
t_pushblockfit() {
  local l1 c
  blockedpush
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  fx_in "append \"\$(line $c 0 fit ok '{\"fitKind\":\"clean\",\"sec\":1}')\""; [ "$RC" = 0 ] || fail "the fit line could not be written: $(cat "$T/$CASE/run.out")"
  [ "$(loop health | jq -r .pushError.fix.state)" = picked ] || fail "health reads fix card $c's fit line as its state: $(loop health | jq -c .pushError.fix)"
}

# Issue 2061. What must stay true: the main-red record's push entries and the card records health reads are of one
# time (redheld(), lib/views.sh). The other writer is the real pick (redpick()), which names the fix card in the record
# and then appends its picked line, both under the record's lock.
# Bug it catches: a snapshot read the main-red record and the card records apart, so a fix card picked between the two
# reads was named by the record with no line in the copy, and health's pushError.fix read it as gone: the Foreman's
# push-blocked wake told the owner to act on a card between its brief and its build step. The pick is stopped between
# its two writes, the real snapshot is started, and the pick goes on only once the snapshot is at the record's lock
# (or has ended). The pick's stop is a stub of append in its own process: no other way holds the call at its point in
# the real pick. The snapshot's point is seen from outside: it holds the records' checked lock, which pylib.snapshot
# takes just before its wait on the record's lock (records.copy()); a stub of the shell's flock, as this case had, is
# never called by it, so the case waited out the lock's limit (LOCKLIMIT) and was stopped. Then the card's lines
# through its brief and the start of its build, a real snapshot and the real watcher (watchpoll): the wake names the card in its build step, asking nothing.
t_pushblockinflight() {
  local l1 c lk pp sp f=$T/$CASE wake=''
  blockedpush
  exec {lk}>>"$ST/cards.jsonl.run" && flock -n "$lk" || fail "the loop's run lock could not be taken"
  mkfifo "$f/go" || fail "the case's fifo was not made"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in 'eval "$(declare -f append | sed "1s/^append /realappend /")"
    append() { case $1 in *"\"step\":\"picked\""*) : > "$T/$CASE/atpick"; read -r < "$T/$CASE/go" ;; esac; realappend "$@"; }
    locked redpick; echo "exit $?"' & pp=$!
  wait_until "[ -e '$f/atpick' ] || ! kill -0 $pp 2>/dev/null" || fail "the pick neither reached its picked line nor ended"
  [ -e "$f/atpick" ] || fail "the pick ended before its picked line: $(cat "$f/run.out")"
  loop snapshot --fresh > "$f/snap" 2> "$f/snap.err" & sp=$!
  # The records' checked lock is held (the snapshot's, taken just before it waits on the record's lock), or it ended.
  wait_until "! flock -n -x '$ST/cards.jsonl.checked.lock' true || ! kill -0 $sp 2>/dev/null" || fail "the snapshot neither reached the main-red record's lock nor ended"
  echo > "$f/go"; wait "$pp"
  [ "$(tail -n 1 "$f/run.out")" = 'exit 0' ] && c=$(head -n 1 "$f/run.out") && c=${c%% *} && [ -n "$c" ] || fail "the pick failed: $(cat "$f/run.out")"
  wait "$sp" || fail "the snapshot failed: $(cat "$f/snap.err")"
  [ "$(jq -c '.health.pushError.fix | [.card, .state, .needsYou]' "$f/snap")" = "[\"$c\",\"picked\",false]" ] \
    || fail "a snapshot made while the pick of fix card $c had named it in the main-red record but not yet written its picked line does not read the card in flight: $(jq -c .health.pushError "$f/snap")"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in 'for s in split worktree deps brief; do append "$(line '"$c"' 0 "$s" ok)" || exit 1; done && append "$(line '"$c"' 0 start ok "{\"of\":\"build\"}")"'
  [ "$RC" = 0 ] || fail "the fix card's lines up to the start of its build were not written: $(cat "$f/run.out")"
  loop snapshot --fresh > "$f/snap" 2> "$f/snap.err" || fail "the snapshot after the brief of $c failed: $(cat "$f/snap.err")"
  [ "$(jq -c '.health.pushError.fix | [.card, .state, .needsYou]' "$f/snap")" = "[\"$c\",\"build\",false]" ] \
    || fail "a snapshot of fix card $c past its brief does not read it in its build step: $(jq -c .health.pushError "$f/snap")"
  watchpoll 0
  grep -qF "its fix card $c is in flight, in its build step: the push waits until it lands on main, and nothing is asked of you" <<<"$wake" \
    && ! grep -qE 'is gone|start the loop|resume the loop|Push now' <<<"$wake" \
    || fail "the watcher's wake on a snapshot of fix card $c past its brief (pushError $(jq -c .health.pushError "$f/snap")) does not name it in its build step asking for nothing: ${wake:-no wake} $(cat "$f/watch.err" 2>/dev/null)"
  # A card the main-red record names with no line of it in the records is still gone, for the owner.
  fx_in 'jq -c ".reds |= map(if .push != null then .card = \"c20261130T000001-alpha-0\" else . end)" "$MAINRED" > "$MAINRED.new" && mv -f "$MAINRED.new" "$MAINRED"'
  [ "$RC" = 0 ] || fail "the main-red record could not name a card with no lines: $(cat "$f/run.out")"
  [ "$(loop health | jq -c '.pushError.fix | [.card, .state, .needsYou]')" = '["c20261130T000001-alpha-0","gone",true]' ] \
    || fail "a fix card with no line in the records: health does not read it gone: $(loop health | jq -c .pushError)"
  exec {lk}>&-
}

# Issue 2710, Done when 3. What must stay true: under a live loop, health and the snapshot the Foreman reads both read
# the loop as running: each reads loop.json beside the run lock (saysloop(), lib/paths.sh; healthin.loopruns()).
# Bug it catches: a reader that took the live loop's own loop.json (the shape turnsay() writes) for a gone loop, so
# the push wake for a fix card that had just moved from its build step to its bugproof step said no loop runs to pick
# it: start the loop. A stand-in for the loop's process holds the run lock and loop.json names it, as turnsay()
# writes it; the fix card's lines run through its build's ok line, the point where its bug-card check (bugproof.sh)
# runs, which writes no start line; the real snapshot and the real watcher (watchpoll) then name the card in flight,
# asking nothing.
t_pushblocklive() {
  local l1 c t f=$T/$CASE wake=''
  blockedpush
  fx_in 'locked redpick; echo "exit $?"'
  [ "$(tail -n 1 "$f/run.out")" = 'exit 0' ] && c=$(head -n 1 "$f/run.out") && c=${c%% *} && [ -n "$c" ] || fail "the pick failed: $(cat "$f/run.out")"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in 'for s in split worktree deps brief; do append "$(line '"$c"' 0 "$s" ok)" || exit 1; done && append "$(line '"$c"' 0 start ok "{\"of\":\"build\"}")" \
    && append "$(line '"$c"' 0 build ok)"'
  [ "$RC" = 0 ] || fail "the fix card's lines through its build were not written: $(cat "$f/run.out")"
  mkfifo "$f/hold" || fail "the case's fifo was not made"
  # The loop's process: it holds the run lock until it is killed. h is not local: the EXIT trap reads it.
  ( exec 8>>"$ST/cards.jsonl.run" && flock 8 && read -r _ < "$f/hold" ) & h=$!
  trap 'kill $h 2>/dev/null' EXIT
  # A poll of the stand-in: its lock taken shows only in the lock, as a loop's does.
  wait_until "! kill -0 $h 2>/dev/null || ! flock -n '$ST/cards.jsonl.run' true" || fail "the loop's stand-in did not take the run lock"
  t=$( . "$SRC/lib/portable.sh"; p_started "$h") && [ -n "$t" ] || fail "ps gave no start time for the loop's stand-in $h"
  jq -cn --argjson p "$h" --arg t "$t" '{pid: $p, started: $t, state: "running", reason: null, commit: null, checkout: null, building: 1, waiting: 0, reviewing: 0, testing: 0, running: 1}' > "$ST/loop.json" \
    || fail "loop.json could not be written"
  [ "$(loop health | jq -c .loop)" = true ] || fail "health does not read the live loop of loop.json $(cat "$ST/loop.json") as running"
  loop snapshot --fresh > "$f/snap" 2> "$f/snap.err" || fail "the snapshot failed: $(cat "$f/snap.err")"
  [ "$(jq -c '[.health.loop, (.health.pushError.fix | .card, .state, .needsYou)]' "$f/snap")" = "[true,\"$c\",\"build\",false]" ] \
    || fail "the snapshot under the live loop does not read the loop running and fix card $c in flight past its build: $(jq -c '[.health.loop, .health.pushError]' "$f/snap")"
  watchpoll 0
  grep -qF "its fix card $c is in flight, in its build step: the push waits until it lands on main, and nothing is asked of you" <<<"$wake" \
    && ! grep -qE 'is gone|start the loop|resume the loop|Push now' <<<"$wake" \
    || fail "the watcher's wake under a live loop (pushError $(jq -c .health.pushError "$f/snap")) does not say fix card $c is worked past its build: ${wake:-no wake} $(cat "$f/watch.err" 2>/dev/null)"
  kill "$h"; wait "$h" 2>/dev/null; trap - EXIT
}

# Issue 2061, the other order, of the same fact as t_pushblockinflight. Bug it catches: a fix card picked after the
# snapshot read the main-red record (no fix card yet) was on the printed belt (in the copy of the card records, or in
# recordsNow's started) while the push block read its card as not picked, and the watcher sent no wake for it. The
# real snapshot is stopped after its read of the record, at the copy (the build's pause hook, CONVEYOR_SNAP_HOOK, at
# its point copied: no other way holds the real snapshot there); the real pick is started and the
# snapshot goes on once the pick has ended. The printed snapshot
# names the card on the belt and as the fix card, in the step health reads (picked: its one line, as a build of the
# same records reads it in t_pushblockinflight), and the real watcher's wake names it (snapboth and
# loop, helpers/snapboth.sh and lib.sh). Bug it catches too: pylib.snapshot read the pause hook from its own environment, which
# the daemon's build has not, so it never stopped at copied and the snapshot ended before the pick.
t_pushblockpickafter() { snapboth pickaftercase; }
pickaftercase() {
  local l1 c lk pp sp f=$T/$CASE wake=''
  blockedpush
  exec {lk}>>"$ST/cards.jsonl.run" && flock -n "$lk" || fail "the loop's run lock could not be taken"
  mkfifo "$f/go" || fail "the case's fifo was not made"
  printf '#!/bin/sh\n[ "$1" != copied ] || { : > %q; read -r _ < %q; }\n' "$f/atcopy" "$f/go" > "$f/hook" && chmod +x "$f/hook" || fail "the case's hook was not written"
  ( CONVEYOR_SNAP_HOOK=$f/hook loop snapshot --fresh > "$f/snap" 2> "$f/snap.err" ) & sp=$!
  wait_until "[ -e '$f/atcopy' ] || ! kill -0 $sp 2>/dev/null" || fail "the snapshot neither reached its copy nor ended"
  [ -e "$f/atcopy" ] || fail "the snapshot ended before its copy: $(cat "$f/snap.err")"
  fx_in 'locked redpick; echo "exit $?"' & pp=$!
  # The pick ended (it wrote both its record name and its picked line). Bug it catches: a wait that also ended on the
  # record's lock held shared let the snapshot go on before the pick wrote its line, failing a correct snapshot; the
  # snapshot holds that lock only while it reads the push entries, not at its copy, so the pick is not held back here.
  wait_until "! kill -0 $pp 2>/dev/null" || fail "the pick did not end while the snapshot was stopped at its copy"
  echo > "$f/go"; wait "$sp" || fail "the snapshot failed: $(cat "$f/snap.err")"
  wait "$pp"; [ "$(tail -n 1 "$f/run.out")" = 'exit 0' ] && c=$(head -n 1 "$f/run.out") && c=${c%% *} && [ -n "$c" ] || fail "the pick failed: $(cat "$f/run.out")"
  [ "$(jq -c --arg c "$c" '[.health.pushError.fix | .card, .state, .needsYou], [.belt[]? | select(.card == $c) | .card]' "$f/snap" | tr -d '\n')" = "[\"$c\",\"picked\",false][\"$c\"]" ] \
    || fail "a snapshot whose read of the main-red record came before the pick of fix card $c does not show the card on the belt and name it the push block's fix card in its step: $(jq -c --arg c "$c" '{fix: .health.pushError.fix, belt: [.belt[]? | select(.card == $c)]}' "$f/snap")"
  watchpoll 0
  grep -qF "its fix card $c is in flight, in its picked step: the push waits until it lands on main, and nothing is asked of you" <<<"$wake" \
    || fail "the watcher's wake on that snapshot (pushError $(jq -c .health.pushError "$f/snap")) does not name fix card $c in its step: ${wake:-no wake} $(cat "$f/watch.err" 2>/dev/null)"
  exec {lk}>&-
}

# Second review, E2. Bug it catches: a push block's queued fix card was picked though origin already held the blocked
# commit (pushed by hand once main was fixed), a card for a block that no longer was. The real push files the block;
# the commit is pushed to origin past the hook; redpick() picks nothing and drops the entry.
t_pushblockgone() {
  local l1
  blockedpush
  git -C "$R" push -q --no-verify origin "$l1:refs/heads/main" || fail "the blocked commit could not be pushed by hand"
  fx_in 'cd "$R" && locked redpick && jq -c .reds "$MAINRED"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[]' ] && [ -z "$(st 'select(.step == "picked" and .issue == 0)')" ] \
    || fail "with the blocked commit $l1 at origin, redpick picked its fix card or kept its entry (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Review finding E10. Bug it catches: a queued fix card's entry whose commit was then pushed by hand still stood for its
# check, so pushred() made no entry for a later commit the same check blocked, and redpick() dropped the old one: no
# fix card at all. c1's push is blocked (A, queued), A is pushed by hand, B lands and its real push fails the same check:
# the pick takes B's fix card.
t_pushblockmoved() {
  local l1 l2 c
  blockedpush
  git -C "$R" push -q --no-verify origin "$l1:refs/heads/main" || fail "the blocked commit could not be pushed by hand"
  echo b > "$R/b.txt" && git -C "$R" add b.txt && git -C "$R" commit -qm c2 && l2=$(git -C "$R" rev-parse HEAD) || fail "B could not be committed"
  jq -cn --arg s "$l2" '{card: "c2", issue: 2, step: "landed", time: "2026-11-18T10:05:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl"
  pnow
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] && [ "$(st "select(.card == \"$c\" and .step == \"picked\") | .mainRed")" = "$l2" ] \
    || fail "with A ($l1) pushed by hand and B ($l2) blocked by typecheck-web, redpick did not pick B's fix card: $(cat "$T/$CASE/run.out" "$ST/mainred.json" "$T/$CASE/push.out")"
}

# Review follow-up of #1683, finding 2. Bug it catches: a blocked fix card of A's push block stood for its check after A
# was pushed by hand (pushred() did not ask origin of a card with records), so B's block of the same check got no entry,
# and no fix card. c1's push is blocked (A), its fix card is picked and blocks, A is pushed by hand, B lands and its
# real push fails the same check: the pick takes B's fix card.
t_pushblockblockedmoved() {
  local l1 l2 ca c
  blockedpush
  fx_in 'cd "$R" && locked redpick'; ca=$(cat "$T/$CASE/run.out"); ca=${ca%% *}
  [[ $ca =~ -0$ ]] || fail "A's fix card was not picked (redpick): $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$ca" '{card: $c, issue: 0, step: "blocked", time: "2026-11-18T10:03:00Z", tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "tests failed"}' >> "$ST/cards.jsonl"
  git -C "$R" push -q --no-verify origin "$l1:refs/heads/main" || fail "the blocked commit could not be pushed by hand"
  echo b > "$R/b.txt" && git -C "$R" add b.txt && git -C "$R" commit -qm c2 && l2=$(git -C "$R" rev-parse HEAD) || fail "B could not be committed"
  jq -cn --arg s "$l2" '{card: "c2", issue: 2, step: "landed", time: "2026-11-18T10:05:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", product: false}' >> "$ST/cards.jsonl"
  pnow
  fx_in 'cd "$R" && locked redpick'; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] && [ "$c" != "$ca" ] && [ "$(st "select(.card == \"$c\" and .step == \"picked\") | .mainRed")" = "$l2" ] \
    || fail "with A ($l1) pushed by hand, its fix card $ca blocked, and B ($l2) blocked by typecheck-web, redpick did not pick B's fix card: $(cat "$T/$CASE/run.out" "$ST/mainred.json" "$T/$CASE/push.out")"
}

# Review follow-up of #1683, finding 1. Bug it catches: a push block at a commit whose main-red fix card had blocked was
# added to that card's entry, which kept the blocked card, so redpick() made no fix card for the block until a person
# retried it. Main is red at c1's commit, its fix card cx blocked; the push of that commit fails typecheck-web
# (pushred(), as the push files it): the entry is given a new fix card, named in the record. Bugs it catches too: cx,
# closed as replaced outside the records' lock, was given back by a `retry cx` between redswapped()'s read and write
# (paused at line(); the retry waits at the lock); retry then said cx closed as already fixed, though main is red.
t_pushblockblockedred() {
  local l1 c p r
  pfix
  jq -cn --arg s "$l1" '{reds: [{sha: $s, cases: [{case: "lib/a.test.sh: adds", file: "lib/a.test.sh", by: "c9", files: ["lib/a.test.sh"], last: ""}], card: "cx"}]}' > "$ST/mainred.json"
  jq -cn '{card: "cx", issue: 0, step: "picked", time: "2026-11-18T10:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", mainRed: "x"}, {card: "cx", issue: 0, step: "blocked", time: "2026-11-18T10:02:00Z", tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "tests failed"}' >> "$ST/cards.jsonl"
  # at is signalled again as pushred ends: one that never reaches redswapped() fails at once (no swapped mark), not at timeout.
  { ( eng "eval \"\$(declare -f line | sed '1s/^line /swapline /')\"; line() { [ \"\${FUNCNAME[1]}\" != redswapped ] || { : > \"\$T/\$CASE/swapped\" && ev_signal at && ev_wait go; }; swapline \"\$@\"; }; pushred $l1 typecheck-web c1 1" ) > "$T/$CASE/red.out" 2>&1; ev_signal at; } & p=$!
  ev_wait at && [ -e "$T/$CASE/swapped" ] || fail "pushred $l1 typecheck-web c1 1 did not close cx: $(cat "$T/$CASE/red.out")"; ( eng 'locked retry cx' ) > "$T/$CASE/retry.out" 2>&1 & r=$!
  wait_until 'lockwaits "$r" || ! kill -0 "$r" 2>/dev/null'; ev_signal go; wait "$p"; wait "$r"
  [[ $(< "$T/$CASE/retry.out") == *'cx closed as replaced'* ]] && [ "$(st 'select(.card == "cx") | "\(.step) \(.reason)"' | tail -n 1 | cut -c1-16)" = 'closed Replaced:' ] \
    || fail "retry cx, run while pushred closed cx as replaced: cx was given back, or retry did not say it was replaced: $(cat "$T/$CASE/retry.out" "$T/$CASE/red.out") $(st 'select(.card == "cx")')"
  fx_in "cd \"\$R\" && locked redpick"; c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] && [ "$(jq -r .reds[0].card "$ST/mainred.json")" = "$c" ] && [ "$(jq -r .reds[0].push.check "$ST/mainred.json")" = typecheck-web ] \
    || fail "with main red at $l1 and its fix card cx blocked, pushred $l1 typecheck-web c1 1 then redpick did not give the entry a new fix card: $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}

# Second review, E1: a main-red entry with cases and a push block (pushred() on a commit main is red at). Its cases pass
# on main (redsetup's ok.txt), its push check does not.
pushredcases() {
  redsetup $'one\nc.test'
  jq -c '.reds[0].push = {check: "typecheck-web", card: "c1", issue: 1}' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" \
    || fail "the push block could not be added to the entry"
}
# Bug it catches: cardbuild() closed the fix card before its build (redgreen(): its cases pass on main) while the push
# check it was made for still failed. The build session starts, and the card is not closed.
t_pushredbuild() {
  local out
  pushredcases; out=$(redbuild)
  [ "$(wc -l < "$STUB/sessions" 2>/dev/null)" = 1 ] && [ -z "$(st 'select(.step == "closed")')" ] \
    || fail "cardbuild on fix card cfix (cases pass on main, push block typecheck-web) closed it, or started no build session: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}
# Bug it catches: nochange() ran the cases of a fix card with no change again on main, found them passing and closed it
# as not needed while the push check still failed. With no pre-push hook in main (the fixture has none), the check
# cannot run on this machine (redpushrun()): it is blocked, saying so.
t_pushrednochange() {
  local out
  pushredcases
  jq -c '.reds[0].card = "cfix"' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" \
    && git -C "$R" worktree add -q --detach "$T/$CASE/cards/cfix" HEAD || fail "the fix card's worktree could not be made"
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    && [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason') == *'The push check typecheck-web cannot run on this machine'*'no pre-push hook'* ]] \
    || fail "nochange on fix card cfix (no change; cases pass on main, push block typecheck-web, no pre-push hook) closed it, or did not block it saying the check cannot run: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}
# Issue 2724. A push block's entry alone (pushred() on main's commit, no case), its fix card cfix's session making no
# change and ending with an ALREADY-DONE line. Land as is pr, and push.env alone sets the remote's two push URLs,
# ../../pushed.git then ../../second.git (from the card's worktree): the first holds LANDING at main's commit before it
# moves (land), the second has no LANDING, and origin's copy of LANDING here is a commit of its own (track). The card's
# worktree is made, then main moves a commit on. Main's pre-push hook, a stand-in, adds a line of its stdin to
# $STUB/hookin, and to $STUB/hookat its folder, that folder's commit, its arguments and whether the card's live record
# is there, at each run; then, with $STUB/hook-sleep, it sleeps that many seconds times the load factor it is given; it
# names 4 tests, of which 2 fail and it exits 1 when its second argument is <the URL that fails> ($STUB/hook-fails),
# else none fail and it exits 0. Sets sha, main's commit, land and track (pushnochangeset). Then nochange() on cfix,
# as the build ends it, its output in out (pushnochange).
pushnochangeset() { # [the URL that fails]
  local nap='[ ! -e "$STUB/hook-sleep" ] || sleep "$(awk -v s="$(cat "$STUB/hook-sleep")" -v f="${CONVEYOR_LOAD_FACTOR:-1}" "BEGIN { print s * f }")"' # sleep: the check's own time, which a time limit cuts
  setup '[]'
  [ -z "${1:-}" ] || echo "$1" > "$STUB/hook-fails"
  tune '.push.landAs = "pr" | .push.env = {GIT_CONFIG_COUNT: "2", GIT_CONFIG_KEY_0: "remote.origin.pushurl", GIT_CONFIG_VALUE_0: "../../pushed.git", GIT_CONFIG_KEY_1: "remote.origin.pushurl", GIT_CONFIG_VALUE_1: "../../second.git"}'
  git init -q --bare "$T/$CASE/pushed.git" && git init -q --bare "$T/$CASE/second.git" && land=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q --no-verify "$T/$CASE/pushed.git" "$land:refs/heads/conveyor/landing" || fail "the push URLs' repositories could not be made"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >> "$STUB/hookin"; f=PASSED; [ "$2" != "$(cat "$STUB/hook-fails" 2>/dev/null)" ] || f=FAILED' \
    'printf "%s\n" "$(pwd -P)" "$(git rev-parse HEAD)" "$1 $2" "$([ -e "$PWD.live" ] && echo live || echo none)" >> "$STUB/hookat"' \
    "$nap" \
    'printf "%s\n" "PASSED tests/a_test.py::test_one" "$f tests/b_test.py::test_two" "PASSED tests/c_test.py::test_three" "$f tests/d_test.py::test_four"' \
    '[ "$f" = PASSED ]' > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" \
    && track=$(git -C "$R" commit-tree 'HEAD^{tree}' -m landing) && git -C "$R" update-ref refs/remotes/origin/conveyor/landing "$track" \
    && git -C "$R" worktree add -q --detach "$T/$CASE/cards/cfix" HEAD && echo '{"type":"result","result":"ALREADY-DONE: main fixes it"}' > "$T/$CASE/cards/cfix.out" \
    && git -C "$R" commit -q --allow-empty -m 'main moves' && sha=$(git -C "$R" rev-parse HEAD) \
    && eng "pushred $sha typecheck-web c1 1" && jq -c '.reds[0].card = "cfix"' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" \
    || fail "the push block's entry, its hook or the fix card's worktree could not be made"
}
pushnochange() { # [the URL that fails]
  pushnochangeset "$@"
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
}
# Done when 1. Bug it catches: the fix card went to the ALREADY-DONE review, which read only the session's claim, and
# closed while main still failed the push check, leaving the push blocked with no fix card. It is blocked naming the 2
# failing tests of the check's run on main, with no review, and the entry keeps the block and the card.
# The hook is run as git runs it for the push: in the card's worktree moved to main as it is now, not at the commit the
# card started on nor in main's checkout; given main's commit as the local ref (review of #2724, F2: pushone() pushes
# `<commit>:refs/heads/<branch>`, so git gives the commit there, not refs/heads/main); once for each of push.env's
# push URLs, not the fetch URL (F1: git runs the hook for each, and the rerun ran it for the first alone, which passes
# here, so the card closed while the second failed); each run given that URL's own LANDING (Land as pr), not origin's
# main nor origin's copy of LANDING here (track), as the remote's commit: land for the first, none (zeros) for the
# second (review E1: the rerun gave every URL the same commit); with the card's live record there while it runs, so
# the loop does not stop the card as one with no process, and gone after.
t_pushrednochangefails() {
  local out sha land track wt
  pushnochange ../../second.git; wt=$(cd "$T/$CASE/cards" && pwd -P)/cfix
  [ "$(cat "$STUB/hookin" 2>&1)" = "$sha $sha refs/heads/conveyor/landing $land"$'\n'"$sha $sha refs/heads/conveyor/landing ${sha//?/0}" ] \
    && [ "$(cat "$STUB/hookat" 2>&1)" = "$wt"$'\n'"$sha"$'\n'"origin ../../pushed.git"$'\n'live$'\n'"$wt"$'\n'"$sha"$'\n'"origin ../../second.git"$'\n'live ] \
    && [ ! -e "$T/$CASE/cards/cfix.live" ] \
    && [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason' | sed -n 1p) == *"The push check typecheck-web still fails on main at ${sha:0:12} (exit 1), failing \`tests/b_test.py::test_two\`, \`tests/d_test.py::test_four\`."* ]] \
    && [ -z "$(st 'select(.card == "cfix" and (.step | IN("closed", "review")))')" ] \
    && [ "$(jq -r '.reds[0] | "\(.card) \(.push.check)"' "$ST/mainred.json")" = "cfix typecheck-web" ] \
    || fail "nochange on cfix (no change, ALREADY-DONE; the hook fails 2 of 4 tests on main at $sha for the second push URL, given $(cat "$STUB/hookin" 2>&1), run as $(cat "$STUB/hookat" 2>&1), live record left: $(ls "$T/$CASE/cards/cfix.live" 2>&1)) did not run the hook as git does, did not block it naming the 2 tests, went to review, or the entry lost the block: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,) $(cat "$ST/mainred.json")"
}
# Done when 2. Bug it catches: a fix card whose push check passes on main went to the ALREADY-DONE review or was
# blocked, as no case shows main red. It closes as not needed, its closed line naming the check and main's commit.
t_pushrednochangepasses() {
  local out sha land track
  pushnochange
  [ "$(st 'select(.card == "cfix" and .step == "closed") | .reason')" = "Not needed: the session made no change, and the push check typecheck-web passed on main at ${sha:0:12}." ] \
    && [ -z "$(st 'select(.card == "cfix" and (.step | IN("blocked", "review")))')" ] \
    || fail "nochange on cfix (no change, ALREADY-DONE; the hook passes on main at $sha) did not close it as not needed: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}
# Review of #2724, E2. Bug it catches: the rerun gave the hook's run for each push URL a pushTimeout of its own, where
# the push gives one to all its runs together (pushone()). With pushTimeout 2, each run takes 1.2 s (times the load
# factor, as the limit is): each is under the limit, the two together are past it, so the card is blocked as past its
# time limit, after the run for the second URL began. The sleep is the check's own time: a limit is real time.
# noCache: true (this file's test.files entry, .conveyor/project.json): the case reads the clock, so a kept pass of a
# faster run says nothing of this one.
t_pushrednochangelimit() {
  local out sha land track
  pushnochangeset; echo 1.2 > "$STUB/hook-sleep"; tune '.tunables.pushTimeout = 2'
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason' | sed -n 1p) == *"The push check typecheck-web ran past its time limit of "*"s on main at ${sha:0:12}"* ]] \
    && [ "$(grep -c '^origin ' "$STUB/hookat" 2>&1)" = 2 ] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "nochange on cfix (pushTimeout 2; the hook takes 1.2 s for each of 2 push URLs) was not blocked as past its time limit after both runs began: $out: $(cat "$STUB/hookat" 2>&1) $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}
# Bug it catches: this repository's pack did not mark this file noCache, so a card's run (cacheoff(), lib/testcache.sh)
# kept off this file on a pass the cache held from a faster run, and t_pushrednochangelimit's clock was never read
# again. The real cacheoff() runs with this repository's pack (in $SRC/..) and a kept pass of this file at commit abc
# (cachehits(), as the cache gives one): it runs the file, saying why, and writes no pass or off line to keep it off.
t_pushblockfixnocache() {
  local f=conveyor/tests/pushblockfix.test.sh w=$T/$CASE/wt
  setup '[]'
  fx_in 'PACK='"$(printf %q "$SRC/../.conveyor/project.json")"'; cachehits() { printf "%s\tabc\n" '"$f"'; }; TEST_FILES='"$f"' cacheoff '"$(printf %q "$w")"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "TESTRUN why"$'\t'"$f"$'\t'"its test.files entry sets noCache, so no kept pass of it is used and the test runs" ] \
    && ! grep -q "$f" "$w.rerun" 2>/dev/null \
    || fail "cacheoff with this repository's pack and a kept pass of $f did not run it as noCache (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$w.rerun" 2>/dev/null)"
}
# Bug it catches: a dry run of the push that failed with no hook failing (the second push URL holds a LANDING commit
# main lacks, so it refuses the push and git gives the hook no line for it) was read as the check failing, with no
# failing test, or as it passing. The card is blocked saying the dry run failed with no hook failing, and is not closed.
t_pushrednochangerefused() {
  local out sha land track o
  pushnochangeset
  o=$(git -C "$R" commit-tree 'HEAD^{tree}' -m other) && git -C "$R" push -q --no-verify "$T/$CASE/second.git" "$o:refs/heads/conveyor/landing" \
    || fail "the second push URL's LANDING could not be made"
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason' | sed -n 1p) == *"The push check typecheck-web did not show it passes on main at ${sha:0:12}: the dry run of the push failed with no pre-push hook failing"* ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "nochange on cfix (the hook passes; the second push URL refuses the push) was not blocked saying the dry run failed with no hook failing: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}
# Review of #2724, F3. Bug it catches: the push check's wait for a test slot left the card's live record unwritten, so
# the loop took a card that waits long for one as a card with no process of its step and stopped it (stuckcard()).
# With a pool of one slot, held by another test run, nochange() on cfix waits, its live record saying so, and the hook
# has not run; once the slot is given back, the hook runs and the card closes. The slot is held by a real process and
# the wait is the engine's own (slot_wait()): a direct call cannot show the record is written while that wait goes on.
t_pushrednochangeslot() {
  local sha land track p=$T/$CASE/slots hp gp
  pushnochangeset
  mkdir -p "$p" && : >> "$p/1" || fail "the test slot"
  # The other test run: it holds the slot until ev_signal slotfree (no poll), past both waits below, so it reads that.
  ( exec 8>>"$p/1" && flock 8 && ev_wait slotfree $((3 * ${WAIT_CEILING:-120})) ) & hp=$!
  # The path is put in here: wait_run() has a local p of its own, so "$p" in the condition would read that one.
  wait_until "! flock -n $(printf %q "$p/1") true" || { kill "$hp"; wait "$hp"; fail "the one test slot was not held"; }
  # shellcheck disable=SC2016 # expanded in eng's shell
  eng 'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:'"$p"'; nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' > "$T/$CASE/run.out" 2>&1 & gp=$!
  wait_until '[ "$(jq -r .action "$T/$CASE/cards/cfix.live" 2>/dev/null)" = "waiting for a test slot (1 of 1 in use)" ]' 'cat "$T/$CASE/cards/cfix.live"' \
    || { wait_end "$hp"; wait "$hp" "$gp"; fail "nochange on cfix did not wait for the one test slot, held by another run, with its live record saying so: $(cat "$T/$CASE/cards/cfix.live" "$T/$CASE/run.out" 2>&1)"; }
  [ ! -e "$STUB/hookin" ] || { wait_end "$hp"; wait "$hp" "$gp"; fail "main's hook ran while the one test slot was held by another run: $(cat "$STUB/hookin")"; }
  ev_signal slotfree; wait "$hp" "$gp"
  [ "$(st 'select(.card == "cfix" and .step == "closed") | .reason')" = "Not needed: the session made no change, and the push check typecheck-web passed on main at ${sha:0:12}." ] \
    && [ "$(grep -c '^live$' "$STUB/hookat" 2>&1)" = 2 ] && [ ! -e "$T/$CASE/cards/cfix.live" ] \
    || fail "nochange on cfix did not run the hook with its live record there once the test slot was given back, did not close it, or left the record: $(cat "$T/$CASE/run.out" "$STUB/hookat" 2>&1) $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}
# Bug it catches: bugproof() proved the fix card's change by its cases (redproof()), which pass on main without it, so
# exit 3 closed the card as already done while the push check still failed. It is checked as any bug card.
t_pushredproof() {
  local got
  pushredcases; got=$(redcheck changed)
  [ "$(head -n 1 <<<"$got")" != "exit 3" ] && [[ $got != *"closes as already done"* ]] \
    || fail "bugproof on fix card cfix (cases pass on main, push block typecheck-web) closed it as already done: $got"
}

# A push block that joins fix card cfix's entry while its cases run. The callers read `.push == null` before the cases
# run (cardbuild(), nochange()), and the other writer, the real pushred() (under the main-red record's lock, as the
# push files it), adds the block at the weak point: after the cases ran and the closer (redclosed(), redreplaced())
# began, just before it takes the main-red record's lock (flock, wrapped, when the closer itself calls it). So the close
# sees the block only if it reads `.push` under that lock: a closer that read it before the lock would close the card.
# What must stay true: a fix card whose entry holds a push block does not close, and the entry keeps the block and
# names the card (redpick() skips a card with lines; a closed one would leave the block with no fix).
PUSHJOIN='flock() { case ${FUNCNAME[1]} in redclosed | redreplaced) pushred "$(jq -r .reds[0].sha "$MAINRED")" typecheck-web c1 1 > /dev/null 2>&1 ;; esac; command flock "$@"; }'
pushjoinkept() { # <the call that was checked>
  [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] && [ -n "$(st 'select(.card == "cfix" and .step == "blocked")')" ] \
    && [ "$(jq -r '.reds[0] | "\(.card) \(.push.check)"' "$ST/mainred.json")" = "cfix typecheck-web" ] \
    || fail "$1, with a push block of typecheck-web joining cfix's entry while its cases ran, closed cfix, did not block it, or the entry lost the block or the card: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,) $(cat "$ST/mainred.json")"
}
# Bug it catches: cardbuild() read no push block, redgreen() found the cases passing, and greenclose() closed the card
# as already done (redclosed() checked only for new cases) after pushred() added the block. It is blocked, naming why.
t_pushredjoinbuild() {
  local out
  replfix '[]' '[]' $'one\nc.test'
  out=$(eng "$PUSHJOIN"'
    session() { echo x >> "$STUB/sessions"; return 1; }
    c=cfix n=0 br="" mode="" wt=$CONVEYOR_CARDS/cfix sprompt=brief sf="" waitsec=4 mainsec=0 go=end; issue=$(redissue cfix) && cardbuild' 2>&1)
  pushjoinkept "cardbuild on cfix (cases pass on main): $out"
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason') == *'a push block joined its entry'* ]] \
    || fail "cardbuild on cfix: the blocked reason does not say a push block joined its entry: $(st 'select(.card == "cfix") | .reason')"
}
# Bug it catches: nochange() read no push block, redproof() found the cases passing (exit 3), and the card closed as not
# needed after pushred() added the block. Also: the blocked reason started with "Not needed" though the card was blocked.
t_pushredjoinnochange() {
  local out r
  replfix '[]' '[]' $'one\nc.test'
  out=$(eng "$PUSHJOIN"'; nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  pushjoinkept "nochange on cfix (no change; cases pass on main): $out"
  r=$(st 'select(.card == "cfix" and .step == "blocked") | .reason')
  [[ $r == 'the session made no change, so there is nothing to review. Its cases on main as it is now: Main is no longer red for '*'a push block joined its entry'* && $r != *'closes as already done'* ]] \
    || fail "nochange on cfix (no change; cases pass on main; a push block joined): the blocked reason does not start as a blocked card's, or does not say a push block joined: $r"
}
# Bug it catches: nochange() read no push block, the cases still failed on main, and redreplaced() closed the card as
# replaced by cnew1 and cnew2 (they hold its cases, not the push check) after pushred() added the block. The fixture is
# mainredreplaced.test.sh's replfix().
t_pushredjoinreplaced() {
  local out
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}], "card": "cnew1"},
    {"sha": "new2", "cases": [{"case": "c.test", "file": "c.test"}], "card": "cnew2"}]' \
    '[{"card": "cnew1", "step": "picked"}, {"card": "cnew2", "step": "picked"}]'
  out=$(eng "$PUSHJOIN"'; nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  pushjoinkept "nochange on cfix (no change; cases fail on main, held by cnew1 and cnew2 on the belt): $out"
}

# The weak point after the closer's `.push` read: the real pushred() acts just before the closer writes the closed line
# (append, wrapped, when the closer itself calls it), taking the main-red record's lock without waiting (a wait there
# would never end, as the closer holds it). Bug it catches: the closer let go of that lock before append, so the block
# joined after its read and the card closed with a push block in its entry, which no fix card then clears. What must
# stay true: pushred() is refused there, and cfix closes with no block in its entry.
PUSHLATE='eval "real$(declare -f append)"; append() { case ${FUNCNAME[1]} in redclosed | redreplaced) : > "$STUB/pushtried"; (flock() { command flock -n "$@"; }; pushred "$(jq -r .reds[0].sha "$MAINRED")" typecheck-web c1 1 > /dev/null) 2> /dev/null || echo "push block refused" >&2 ;; esac; realappend "$@"; }'
pushlatekept() { # <the call that was checked> <its output>
  [ -e "$STUB/pushtried" ] && [[ $2 == *"push block refused"* ]] && [ -n "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    && jq -e 'all(.reds[]; .push == null)' "$ST/mainred.json" > /dev/null \
    || fail "$1, with pushred() of typecheck-web tried just before cfix's closed line, let the block join an entry it closed, or did not close cfix: $2 $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,) $(cat "$ST/mainred.json")"
}
t_pushredlateclosed() {
  local out
  replfix '[]' '[]' $'one\nc.test'
  out=$(eng "$PUSHLATE"'; nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  pushlatekept "nochange on cfix (no change; cases pass on main: redclosed())" "$out"
}
t_pushredlatereplaced() {
  local out
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "cnew1"}]' \
    '[{"card": "cnew1", "step": "picked"}]'
  out=$(eng "$PUSHLATE"'; nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  pushlatekept "nochange on cfix (no change; cases fail on main, held by cnew1 on the belt: redreplaced())" "$out"
}

# Bug it catches: the run before a push (pushtests(), lib/pushrun.sh) that failed a test file wrote its push record
# with no excerpt, so the Foreman's push blocked wake and `foreman status` had none of the file's output to show, as
# they have for a failed pre-push hook (hookexcerpt()). lib/cart.test.js fails on main, printing why: the record's
# excerpt is that output under the file's `== ` line.
t_pushtestsexcerpt() {
  pushfix true
  # shellcheck disable=SC2016 # expanded by the stand-in runner
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; bash "$1" || { echo "cart.js does not hold good"; exit 1; }' > "$STUB/one"
  pushnow
  [ "$(jq -r 'select(.step == "push" and .result == "fail" and .kind == "check") | .excerpt' "$ST/cards.jsonl" 2>/dev/null)" \
    = "$(printf '%s\n' '== lib/cart.test.js' 'cart.js does not hold good')" ] \
    || fail "the push record of the failed run before the push has no excerpt of lib/cart.test.js's output: $(grep '"step":"push"' "$ST/cards.jsonl") $(cat "$T/$CASE/push.out")"
}
