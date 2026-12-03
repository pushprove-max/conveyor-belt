#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `control now <issue>` puts one issue on the belt at the loop's next pick, beyond the cap when no slot is
# free (control(), nowrefuse(), nowroom(), nowclosed(), nowof(), nowjoined(), pickedput() and adopted() in lib/control.sh; turnask() and
# turnpick() in lib/run.sh; pick() in lib/pick.sh; pickbranch() in lib/lane.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

nowsetup() { # <issues json>
  setup "$1"
  S=$ST; C=$S/control.json
  ctl() { loop control "$@" 2>&1; }
}

# Bug it catches: with every slot under the cap held, the loop neither asked for the open issues (turnask()) nor
# picked (turnpick()), so an issue the owner wanted now waited for a card to end. Cap 1, card c1 of #1 on the belt,
# #6 queued ahead of #5 (older), #5 held. `control now 5` releases #5 and puts it in now; the loop's next turn (turnask()
# then turnpick(), with run()'s variables as a turn sets them; cardrun() only says) starts #5 in a slot beyond the cap,
# its picked line says why, and #5 leaves now. #6 does not start: the queue still waits for a free slot.
t_controlnowbeyond() {
  nowsetup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 6 2026-01-02 P1) <(issue 5 2026-01-05 P1))"
  ctl cap 1 >/dev/null && ctl hold 5 >/dev/null || fail "cap 1 or hold 5 was refused"
  out=$(ctl now 5) || fail "control now 5, held, open, with no dependency, was refused: $out"
  [ "$(jq -c '. as $c | [.now, (5 | IN($c.held[]))]' "$C")" = '[[5],false]' ] \
    || fail "control now 5 did not put #5 in now and release its hold: $(cat "$C")"
  fx_in 'cd "$R" || exit 8; append "$(line c1 1 picked ok "{}")" || exit 8
    cardrun() { echo "started: issue $2"; }
    declare -A shuts=() mine=() took=(); cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= ctl=$(ctl)
    left=5 pct= serve=1 pusher= started=0
    turnask >/dev/null 2>&1; echo "asking: $asking"
    turnpick; wait'
  [ "$(cat "$T/$CASE/run.out")" = $'asking: 1\nstarted: issue 5' ] \
    || fail "the turn at the cap (cap 1, c1 of #1 on the belt) with #5 in now did not ask and start #5 alone: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked" and .issue == 5) | .beyond')" = 'control now' ] \
    || fail "the picked line of #5 does not say it took the slot beyond the cap for control now: $(st 'select(.step == "picked")' | tr '\n' ' ')"
  [ "$(jq -c .now "$C")" = '[]' ] || fail "#5 stayed in now after its card was picked: $(jq -c .now "$C")"
  loop check >/dev/null || fail "the record check refuses a picked line with beyond \"control now\""
}

# Bug it catches: the beyond-cap pick of the now list (NOWONLY) passed the daily dollar limit by. The rule dayusd at
# $10 and the turn's reading of today's spend (dayspend, its file as turnopen() leaves it) at $9.50: the turn of
# t_controlnowbeyond starts nothing and #5 stays in now. With the reading at $8.99, under 90%, the next turn starts #5.
t_controlnowdayusd() {
  nowsetup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 5 2026-01-05 P1))"
  ctl cap 1 >/dev/null && ctl rules dayusd=10 >/dev/null && ctl now 5 >/dev/null || fail "cap 1, dayusd=10 or now 5 was refused"
  fx_in 'cd "$R" || exit 8; append "$(line c1 1 picked ok "{}")" || exit 8
    cardrun() { echo "started: issue $2"; }
    declare -A shuts=() mine=() took=(); cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= ctl=$(ctl)
    left=5 pct= serve=1 pusher= started=0 dayspend=$T/$CASE/day
    for usd in 9.5 8.99; do echo "{\"usd\": $usd, \"unpriced\": 0}" > "$dayspend"; echo "spent: $usd"
      turnask >/dev/null 2>&1; turnpick; wait; done'
  [ "$(cat "$T/$CASE/run.out")" = $'spent: 9.5\nspent: 8.99\nstarted: issue 5' ] \
    || fail "the turn at the cap with #5 in now and dayusd 10 started a card at \$9.50 spent today, or none at \$8.99: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with the cap and the NOWMAX slots beyond it full, the turn asked for no open issues (turnask()), so
# no pick dropped #7, closed since `control now 7`, from now, and #7 kept its now priority once opened again. Cap 1,
# the loop's own c1 under the cap and c2, c3 and c4 beyond it for control now; the turn read the record with now [7]
# (nowAsked 1), and #8 joined now after that read (its nowAt 2: `control now` while the turn ran). Only #6 is open: the turn asks for no pick,
# #7 leaves now, and #8, which the list was not read after, stays. Then nowclosed() alone: an empty now list asks
# GitHub nothing (no read at every turn of a full cap), and an open issues read that fails changes nothing and says so.
t_controlnowfull() {
  nowsetup "[$(issue 6 2026-01-01)]"
  echo '{"now": [7, 8], "nowAsked": 2, "nowAt": {"7": 1, "8": 2}}' > "$C"
  for c in c1:'{}' c2:'{"beyond":"control now"}' c3:'{"beyond":"control now"}' c4:'{"beyond":"control now"}'; do
    jq -cn --arg c "${c%%:*}" --argjson m "${c#*:}" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m' >> "$ST/cards.jsonl"
  done
  fx_in 'cd "$R" || exit 8
    declare -A shuts=() mine=([101]="c1 1" [102]="c2 2" [103]="c3 3" [104]="c4 4") took=(); cap=1 building=4 now=running inuse=4 running=4 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= left=5 pct= serve=1 pusher= started=0
    ctl=$(ctl | jq -c ".now = [7] | .nowAsked = 1 | .nowAt = {\"7\": 1}"); turnask >/dev/null 2>&1; echo "asking: ${asking:-no}"; echo "now: $(ctl | jq -c .now)"
    asked() { echo "asked" >&2; return 1; }; nowclosed "{\"now\":[]}" 2>&1; echo "empty: $?"; nowclosed "{\"now\":[8]}" 2>&1; echo "now: $(ctl | jq -c .now)"'
  [ "$(cat "$T/$CASE/run.out")" = 'asking: no
now: [8]
empty: 0
asked
conveyor: the open issues could not be read or adopted, so a closed issue of the control record'\''s now list stays there until a later turn
now: [8]' ] || fail "the turn at the full cap (cap 1, c2 to c4 beyond it for control now, turn record now [7], record now [7, 8], only #6 open), then nowclosed() of now [] and of now [8] with a failed read, gave: $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: a fresh `control now 7` came while the turn read the open issues, after their list left out #7
# (closed then, opened again since), and the adopt after it dropped #7 from now as the old entry: a `control now` of an
# issue in now already changes no now list. And a `control now 8` there kept #7, closed when the list was read and
# asked for before it, in now: the adopt dropped none once any issue was asked. Each issue's own ask decides
# (adopted(): its nowAt against the turn record's nowAsked). The weak point is inside the read (openissues(): the list is
# read, the adopt not yet locked), where the stand-in opens #7 again and runs the real `control now <ASK>`. Both readers
# of the turn's record are forced there: the turn with no pick (turnask(), nowclosed()) at the full cap, then the pick
# (pick(), the record's mode stop, so it only adopts). With `control now 7`, #7 stays each time, and a turn after that,
# with #7 closed and no ask since, drops it. With `control now 8`, #7 leaves and #8 stays. The record check keeps only a
# whole nowAsked and nowAt of 1 or more, nowAt keyed by issue numbers: a record with any other is not a record (ctlcheck()).
t_controlnowreask() {
  nowsetup "[$(issue 6 2026-01-01)]"
  echo '{"now": [7], "mode": "stop"}' > "$C"
  for c in c1:'{}' c2:'{"beyond":"control now"}' c3:'{"beyond":"control now"}' c4:'{"beyond":"control now"}'; do
    jq -cn --arg c "${c%%:*}" --argjson m "${c#*:}" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m' >> "$ST/cards.jsonl"
  done
  fx_in 'cd "$R" || exit 8
    declare -A shuts=() mine=([101]="c1 1" [102]="c2 2" [103]="c3 3" [104]="c4 4") took=(); cap=1 building=4 now=running inuse=4 running=4 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= left=5 pct= serve=1 pusher= started=0
    shut7() { jq -c "map(select(.number != 7))" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"; }
    open7() { jq -c ". + [.[0] | .number = 7]" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"; }
    eval "readopen() $(declare -f openissues | tail -n +2)"
    openissues() { local i; i=$(readopen "$@") || return; open7; bash "$SRC/conveyor.sh" control now "$ASK" >/dev/null 2>&1; printf "%s\n" "$i"; }
    ASK=7; ctl=$(ctl); turnask >/dev/null 2>&1; echo "turn: $(ctl | jq -c "[.now, .nowAsked]")"
    shut7; t=$(ctl); i=$(asked); pick "" "" "$i" "$t" >/dev/null 2>&1; echo "pick: $(ctl | jq -c "[.now, .nowAsked]")"
    eval "openissues() $(declare -f readopen | tail -n +2)"; shut7
    ctl=$(ctl); turnask >/dev/null 2>&1; echo "turn: $(ctl | jq -c "[.now, .nowAsked]")"
    jq -c ". + [.[0] | .number = 8]" "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
    open7; bash "$SRC/conveyor.sh" control now 7 >/dev/null 2>&1 || echo "control now 7 was refused"; shut7
    openissues() { local i; i=$(readopen "$@") || return; open7; bash "$SRC/conveyor.sh" control now "$ASK" >/dev/null 2>&1; printf "%s\n" "$i"; }
    ASK=8; ctl=$(ctl); turnask >/dev/null 2>&1; echo "other: $(ctl | jq -c "[.now, .nowAsked, .nowAt]")"
    for v in "{\"nowAsked\":3,\"nowAt\":{\"7\":3}}" "{\"nowAsked\":0}" "{\"nowAsked\":1.5}" "{\"nowAsked\":\"2\"}" "{\"nowAt\":{\"x\":1}}" "{\"nowAt\":{\"7\":0}}" "{\"nowAt\":[7]}"; do
      ctlcheck <<<"$v" >/dev/null 2>&1 && echo "$v: kept" || echo "$v: refused"; done'
  [ "$(cat "$T/$CASE/run.out")" = 'turn: [[7],1]
pick: [[7],2]
turn: [[],2]
other: [[8],4,{"8":4}]
{"nowAsked":3,"nowAt":{"7":3}}: kept
{"nowAsked":0}: refused
{"nowAsked":1.5}: refused
{"nowAsked":"2"}: refused
{"nowAt":{"x":1}}: refused
{"nowAt":{"7":0}}: refused
{"nowAt":[7]}: refused' ] || fail "control now 7 run inside the open issues read that left out closed #7 (the full-cap turn, then the pick), a turn with #7 closed, then control now 8 run inside the read that left out #7 (asked before it), and the record check of nowAsked and nowAt, gave: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: an issue the pick can never take stayed in now, so the loop asked at every turn at the cap and the
# list stayed full. Each refusal exits 2, says why (an open dependency by number), and leaves the record as it was: #3
# depends on open #2; #4 is the umbrella of a split (its slices filed); #6 is the parent of GitHub sub-issue #2; #7
# has card c7 in the records; #99 is not open; #8 has a `Depends on:` line the queue cannot read (baddeps: it was
# taken into now, which the queue never picks from); #9, open, has only an owner-shut card c9 in the ended list (the
# archive run moved it: a check of the live records alone took #9 into now, and the queue never picks it); and #2 is
# refused while 3 other open issues are in now.
t_controlnowrefuse() {
  nowsetup "$(jq -cs . <(issue 2 2026-01-01) <(issue 3 2026-01-02) <(issue 4 2026-01-03) <(issue 6 2026-01-04) <(issue 7 2026-01-05) <(issue 8 2026-01-06) <(issue 9 2026-01-07))"
  mkdir -p "$ST/archive" && for s in picked closed; do
    jq -cn --arg s "$s" '{card: "c9", issue: 9, step: $s, time: "2026-11-01T00:00:09Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: (if $s == "closed" then "shut by the owner" else "" end)}'
  done > "$ST/archive/ended.jsonl"
  jq -c 'map(if .number == 3 then .body = "body of 3\n\nDepends on: #2, #99" elif .number == 8 then .body = "body of 8\n\nDepends on: # 2 3" else . end)' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
  echo '6 2' > "$STUB/subs"
  ctl hold 4 >/dev/null || fail "hold 4 was refused"
  jq -cn '{card: "c1-4", issue: 4, step: "split", time: "2026-11-01T00:00:04Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "", split: {verdict: "split", filed: [101, 102]}}' >> "$ST/cards.jsonl"
  jq -cn '{card: "c7", issue: 7, step: "picked", time: "2026-11-01T00:00:07Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  local n want rc err before
  for n in 3 4 6 7 99 8 9 2; do
    case $n in
      3) want='conveyor: control now: #3 depends on open issues: #2; nothing changed' ;;
      4) want='conveyor: #4 is the umbrella of the split of card c1-4: the split holds it until each of its slices lands, is done on main or has its current card shut by you (a slice cut from a grown slice must land), and then Conveyor closes it; queue its slices instead; nothing changed' ;;
      6) want='conveyor: control now: #6 is the parent of GitHub sub-issues (#2), which are built in its place; nothing changed' ;;
      7) want='conveyor: control now: #7 already has a card (c7), so the pick does not take it again; nothing changed' ;;
      9) want='conveyor: control now: #9 already has a card (c9), so the pick does not take it again; nothing changed' ;;
      99) want='conveyor: control now: #99 is not an open issue; nothing changed' ;;
      8) want='conveyor: control now: #8 is left out of the pick: the line "Depends on: # 2 3", not a list of issues in the form #N; nothing changed' ;;
      2) jq -c '.now = [3, 4, 6]' "$C" > "$C.new" && mv "$C.new" "$C"
        want='conveyor: control now: 3 issues are in now already (#3, #4, #6); nothing changed' ;;
    esac
    before=$(cat "$C"); rc=0; err=$(loop control now "$n" 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 2 ] && [ "$err" = "$want" ] || fail "control now $n exited $rc, not 2 with \"$want\": $err"
    [ "$(cat "$C")" = "$before" ] || fail "the refused control now $n changed the record: $(cat "$C")"
  done
}

# Bug it catches: `control now` sent the running loop nothing, so the issue waited for the loop's turn timer. The
# stand-in loop, named by loop.json with its own start time, counts each URG it is sent.
t_controlnowwake() {
  nowsetup "[$(issue 4 2026-01-01)]"
  # The TERM trap ends the stand-in's sleep with it, so no sleep outlives the case.
  bash -c 'trap "echo urg >> \"\$0.urg\"" URG; : > "$0.ready"; sleep 60 & s=$!; trap "kill \"\$s\" 2>/dev/null; exit 0" TERM; while kill -0 "$s" 2>/dev/null; do wait "$s"; done' "$STUB/loop" & e=$! # sleep: the stand-in loop's own wait
  wait_until '[ -e "$STUB/loop.ready" ]' || fail "the stand-in loop did not start"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$S/loop.json"
  out=$(ctl now 4) || fail "control now 4 was refused: $out"
  WAIT_CEILING=$(loadlimit 10) wait_until '[ -s "$STUB/loop.urg" ]' || fail "control now 4 did not wake the loop loop.json names: $(cat "$S/loop.json")"
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null; return 0
}

# Bugs it catches: an issue of now that closed stayed there for good when its number was above every open issue (#7:
# it kept its now place if it reopened), or one the owner put in now after the open issues were read (filed or reopened
# since) was dropped from now as closed (adopted()); the loop asked for a now pick with no issue in now,
# at cap 0, or with NOWMAX of its own cards beyond the cap for control now already, or counted the other cards beyond
# the cap (a main-red fix) or under it against NOWMAX (nowroom()). Only #6 is open, and the loop is stopped, so pick()
# only adopts the list its turn asked for after reading <the control record>: first a turn record of now [5, 6] and nowAsked 2
# (#7 joined later, its nowAt 3: it stays), then one of now [6, 7] and nowAsked 3 (#7 closed since: it leaves). A list of unknown age (no turn record:
# the snapshot) drops none. Cap 1 and the loop's own cards: c1 (under the cap),
# c2 (beyond it: main is red), c3 and c4 (beyond it: control now); c9, beyond it for control now, is not the loop's.
t_controlnowroom() {
  nowsetup "[$(issue 6 2026-01-01)]"
  echo '{"now": [5, 6, 7], "nowAsked": 3, "nowAt": {"5": 1, "6": 2, "7": 3}, "mode": "stop"}' > "$C"
  for c in c1:'{}' c2:'{"beyond":"main is red"}' c3:'{"beyond":"control now"}' c4:'{"beyond":"control now"}' c5:'{"beyond":"control now"}' c9:'{"beyond":"control now"}'; do
    jq -cn --arg c "${c%%:*}" --argjson m "${c#*:}" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m' >> "$ST/cards.jsonl"
  done
  fx_in 'i=$(cat "$STUB/issues.json"); adopted "$(ctl)" "$i" | jq -c .now
    for s in "[5,6]:2" "[6,7]:3"; do pick "" "" "$i" "$(ctl | jq -c --argjson s "${s%:*}" --argjson k "${s#*:}" ".now = \$s | .nowAsked = \$k")" >/dev/null; ctl | jq -c .now; done
    for a in "{\"now\":[5]}|0|1|" "{\"now\":[5]}|4|1|c1 c2 c3 c4" "{\"now\":[5]}|5|1|c1 c2 c3 c4 c5" "{\"now\":[]}|0|1|" "{\"now\":[5]}|0|0|" "|0|1|"; do
      IFS="|" read -r r b k o <<<"$a"; if nowroom "$r" "$b" "$k" "${o// /$'\''\n'\''}"; then echo "$a: yes"; else echo "$a: no"; fi; done'
  [ "$(cat "$T/$CASE/run.out")" = '[5,6,7]
[6,7]
[6]
{"now":[5]}|0|1|: yes
{"now":[5]}|4|1|c1 c2 c3 c4: yes
{"now":[5]}|5|1|c1 c2 c3 c4 c5: no
{"now":[]}|0|1|: no
{"now":[5]}|0|0|: no
|0|1|: no' ] || fail "adopted() (now [5,6,7], #6 open, no turn record), pick() after turn records of now [5,6] then [6,7], or nowroom() (record, cards counted, cap, own cards) gave: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the loop's pick below the cap started an ordinary issue ahead of a ready issue of now. The turn read
# its record (now empty, so no now pick), then `control now 5` came while the same-file check ran (overlap(), the weak
# point: outside the lock, after the turn's record read), and the pick after it started #6, first in the queue, with no
# look at now again. Cap 2, card c1 of #1 on the belt, #6 queued, #5 held. Now the turn starts nothing, and the next
# turn (`control now` woke it) starts #5 first; #5 leaves now.
t_controlnowrace() {
  nowsetup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 6 2026-01-02 P1) <(issue 5 2026-01-05 P1))"
  ctl cap 2 >/dev/null && ctl hold 5 >/dev/null || fail "cap 2 or hold 5 was refused"
  fx_in 'cd "$R" || exit 8; append "$(line c1 1 picked ok "{}")" || exit 8
    cardrun() { echo "started: issue $2"; }
    overlap() { bash "$SRC/conveyor.sh" control now 5 >/dev/null 2>&1 || echo "control now 5 was refused"; OVL=$1 OVLREL=- OVLN=${4:-1}; }
    declare -A shuts=() mine=() took=(); cap=2 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= left=5 pct= serve=1 pusher= started=0
    for t in 1 2; do echo "turn $t"; ctl=$(ctl); turnask >/dev/null 2>&1; turnpick 2>/dev/null; wait; done'
  [ "$(cat "$T/$CASE/run.out")" = $'turn 1\nturn 2\nstarted: issue 5' ] \
    || fail "with control now 5 run during the same-file check of turn 1 (cap 2, c1 on the belt, #6 queued), the turns started: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c .now "$C")" = '[]' ] || fail "#5 stayed in now after its card was picked: $(jq -c .now "$C")"
}

# Bug it catches: a card recorded by `land-branch` (pickbranch(), lib/lane.sh), not by pick(), left its issue in now,
# so the loop kept a place of NOWMAX and a now priority for an issue that already had a card. #5 is in now, and a
# branch of #5 is recorded.
t_controlnowbranch() {
  nowsetup "[$(issue 5 2026-01-01)]"
  echo '{"now": [5]}' > "$C"
  fx_in 'cd "$R" || exit 8; locked pickbranch b5 5 "branch of five" "$(git rev-parse HEAD)" >/dev/null || echo "pickbranch failed"'
  [ "$(st 'select(.step == "picked" and .issue == 5) | .branch')" = b5 ] || fail "pickbranch did not record the picked line of #5: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c .now "$C")" = '[]' ] || fail "#5 stayed in now after land-branch recorded a card of it: $(jq -c .now "$C") $(cat "$T/$CASE/run.out")"
}

# Bug it catches: pickedput() takes the issue out of now before it appends the picked line (the line is the pick's
# last write under the lock, lockstamp()); an append that fails then left #5 out of now with no card of it. Here the
# append fails: pickedput fails, and #5 is back in now beside #6.
t_controlnowappendfail() {
  nowsetup "[$(issue 5 2026-01-01)]"
  echo '{"now": [5, 6]}' > "$C"
  fx_in 'append() { return 1; }; pickedput "{\"card\":\"c5\",\"issue\":5,\"step\":\"picked\"}" 5 c5; echo "pickedput: $?"'
  grep -q '^pickedput: 1$' "$T/$CASE/run.out" || fail "pickedput of #5 with a failing append did not fail: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '.now | sort' "$C")" = '[5,6]' ] || fail "#5 left now though its picked line was not appended (now 5, 6): $(jq -c .now "$C") $(cat "$T/$CASE/run.out")"
}

# Bug it catches: closed issues kept in now (the loop stopped, so no pick dropped them) filled its NOWMAX places, so
# `control now` on an open issue was refused. The now record lists closed #10, #11 and #12; `control now 5` takes #5
# and drops them, so the record stays within NOWMAX.
t_controlnowclosed() {
  nowsetup "[$(issue 5 2026-01-01)]"
  echo '{"now": [10, 11, 12]}' > "$C"
  out=$(ctl now 5) || fail "control now 5 was refused while only closed issues were in now: $out"
  [ "$(jq -c .now "$C")" = '[5]' ] || fail "control now 5, with closed #10, #11 and #12 in now, left: $(jq -c .now "$C")"
}

# Bug it catches: nowrefuse() gave jq the queue (upnext(), with the issues' bodies) as one argument (--argjson); a
# queue over 128 KiB fails to start jq on Linux, so control now could not check an issue. Three open issues with
# 50 KiB bodies each: #3 depends on open #2 and is refused for that, and #2 is taken into now.
t_controlnowbig() {
  nowsetup "$(jq -cs . <(issue 1 2026-01-01) <(issue 2 2026-01-02) <(issue 3 2026-01-03))"
  jq -c 'map(.body = ("x" * 51200) + (if .number == 3 then "\n\nDepends on: #2" else "" end))' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
  [ "$(wc -c < "$STUB/issues.json")" -gt 131072 ] || fail "the open list over 128 KiB was not made"
  # A jq first on PATH that runs the jq file: the sh-accel jq builtin runs a call in-process, where no argument limit
  # applies, and hands it to the first jq on PATH when that is not the system jq, so each call is a real exec.
  printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$(type -P jq)" > "$STUB/jq" && chmod +x "$STUB/jq"
  rc=0; err=$(loop control now 3 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ "$err" = 'conveyor: control now: #3 depends on open issues: #2; nothing changed' ] \
    || fail "control now 3, with three 50 KiB bodies and #3 depending on open #2, exited $rc, not 2 with its dependency: $err"
  out=$(ctl now 2) || fail "control now 2, with three 50 KiB bodies, was refused: $out"
  rm -f "$STUB/jq"
  [ "$(jq -c .now "$C")" = '[2]' ] || fail "control now 2, with three 50 KiB bodies, left now as: $(jq -c .now "$C")"
}
