#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `control now <issue>` puts one issue on the belt at the loop's next pick, beyond the cap when no slot is
# free (control(), nowrefuse(), nowroom(), nowof(), nowjoined(), pickedput() and adopted() in lib/control.sh; turnask() and
# turnpick() in lib/run.sh; pick() in lib/pick.sh; pickbranch() in lib/lane.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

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
    declare -A shuts=() mine=(); cap=1 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= guard= waits= issues= ctl=$(ctl)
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
      4) want='conveyor: #4 is the umbrella of the split of card c1-4: the split holds it until each of its slices lands, and then Conveyor closes it; queue its slices instead; nothing changed' ;;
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
# only adopts the list its turn asked for after reading <the control record>: first a turn record of now [5, 6] (#7
# joined later: it stays), then one of now [6, 7] (#7 closed since: it leaves). A list of unknown age (no turn record:
# the snapshot) drops none. Cap 1 and the loop's own cards: c1 (under the cap),
# c2 (beyond it: main is red), c3 and c4 (beyond it: control now); c9, beyond it for control now, is not the loop's.
t_controlnowroom() {
  nowsetup "[$(issue 6 2026-01-01)]"
  echo '{"now": [5, 6, 7], "mode": "stop"}' > "$C"
  for c in c1:'{}' c2:'{"beyond":"main is red"}' c3:'{"beyond":"control now"}' c4:'{"beyond":"control now"}' c5:'{"beyond":"control now"}' c9:'{"beyond":"control now"}'; do
    jq -cn --arg c "${c%%:*}" --argjson m "${c#*:}" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m' >> "$ST/cards.jsonl"
  done
  fx_in 'i=$(cat "$STUB/issues.json"); adopted "$(ctl)" "$i" | jq -c .now
    for s in "[5,6]" "[6,7]"; do pick "" "" "$i" "$(ctl | jq -c --argjson s "$s" ".now = \$s")" >/dev/null; ctl | jq -c .now; done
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
    declare -A shuts=() mine=(); cap=2 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= guard= waits= issues= left=5 pct= serve=1 pusher= started=0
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

# Bug it catches: closed issues kept in now (the loop stopped, so no pick dropped them) filled its NOWMAX places, so
# `control now` on an open issue was refused. The now record lists closed #10, #11 and #12; `control now 5` takes #5
# and drops them, so the record stays within NOWMAX.
t_controlnowclosed() {
  nowsetup "[$(issue 5 2026-01-01)]"
  echo '{"now": [10, 11, 12]}' > "$C"
  out=$(ctl now 5) || fail "control now 5 was refused while only closed issues were in now: $out"
  [ "$(jq -c .now "$C")" = '[5]' ] || fail "control now 5, with closed #10, #11 and #12 in now, left: $(jq -c .now "$C")"
}
