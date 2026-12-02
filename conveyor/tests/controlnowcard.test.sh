#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `control now <card id>` puts a card with no GitHub issue on the belt at the loop's next pick, as
# `control now <issue>` does an issue (control(), nowrefuse(), nowcardwhy(), nowroom(), nowof(), nowpicked() and
# adopted() in lib/control.sh; testpick() in lib/testaction.sh; pick() in lib/pick.sh; turnpick() in lib/run.sh;
# pylib/control's now).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named nc*: every case file is sourced into one shell.
# ncsetup <issues json> <entries json>: setup with those open issues, and the record of the cards with no GitHub issue
# holding those entries (each {id, title} and what it adds), as tcadd() writes them: not picked yet (card null).
NCA=c20261101T000001-cb-0 NCB=c20261101T000002-cb-0
ncsetup() {
  setup "$1"
  C=$ST/control.json TC=$ST/testactions/cards.json
  mkdir -p "$ST/testactions" && jq -c '{cards: map({file: null, body: "Body.", time: "2026-11-01T00:00:00Z", card: null} + .)}' <<<"$2" > "$TC" \
    || fail "the record of the cards with no GitHub issue could not be written"
}
nctl() { loop control "$@" 2>&1; }
# ncbelt <card:picked line's extra json>...: picked lines of the loop's cards on the belt (issue 0).
ncbelt() {
  local c
  for c; do
    jq -cn --arg c "${c%%:*}" --argjson m "${c#*:}" '{card: $c, issue: 0, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $m' >> "$ST/cards.jsonl"
  done
}

# D1. Bug it catches: `control now` took only an issue number, so a ready review follow-up (a card with no GitHub issue)
# waited behind the pinned issue and the older card. Cap 2, c1 of #1 on the belt, #6 pinned first (`control order`),
# an older card queued ahead of the follow-up B of #7. `control now B` (both writers, CONVEYOR_PY_VERIFY: they must
# agree) puts B in now; the loop's next turn (turnask() then turnpick(); cardrun() only says) starts B, and B leaves now.
t_controlnowcardfirst() {
  ncsetup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 6 2026-01-02 P1) <(issue 7 2026-01-03 P1))" \
    "[{\"id\": \"$NCA\", \"title\": \"Older card\"}, {\"id\": \"$NCB\", \"title\": \"Finding\", \"label\": \"Review follow-up of #7\", \"labels\": [\"follow-up\"], \"parent\": 7}]"
  nctl cap 2 >/dev/null && nctl order 6 >/dev/null || fail "cap 2 or order 6 was refused"
  out=$(CONVEYOR_PY_VERIFY=1 nctl now "$NCB") || fail "control now $NCB, a ready review follow-up, was refused, or the two writers differ: $out"
  [ "$(jq -c .now "$C")" = "[\"$NCB\"]" ] || fail "control now $NCB did not put the card id in now: $(cat "$C")"
  fx_in 'cd "$R" || exit 8; append "$(line c1 1 picked ok "{}")" || exit 8
    cardrun() { echo "started: $1 of issue $2"; }
    declare -A shuts=() mine=() took=(); cap=2 building=1 now=running inuse=1 running=1 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= ctl=$(ctl)
    left=5 pct= serve=1 pusher= started=0
    turnask >/dev/null 2>&1; echo "asking: $asking"
    turnpick; wait'
  [ "$(cat "$T/$CASE/run.out")" = "asking: 1
started: $NCB of issue 0" ] || fail "the turn under the cap (cap 2, c1 on the belt, #6 pinned, an older card queued) with $NCB in now did not start $NCB first: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c .now "$C")" = '[]' ] || fail "$NCB stayed in now after its card was picked: $(jq -c .now "$C")"
}

# D2. Bug it catches: a card id in now never took a slot beyond the cap, or more than NOWMAX cards ran beyond it. Cap 1,
# the loop's own c1 under the cap and c2 and c3 beyond it for control now; A and B in now. The first turn starts A
# beyond the cap, its picked line says why, and A leaves now; the second turn, with 3 cards beyond the cap for control
# now (A among them), asks for no pick, and B waits in now.
t_controlnowcardbeyond() {
  ncsetup "[$(issue 6 2026-01-01)]" "[{\"id\": \"$NCA\", \"title\": \"Card A\"}, {\"id\": \"$NCB\", \"title\": \"Card B\"}]"
  echo "{\"now\": [\"$NCA\", \"$NCB\"], \"cap\": 1}" > "$C"
  ncbelt c1:'{}' c2:'{"beyond":"control now"}' c3:'{"beyond":"control now"}'
  fx_in 'cd "$R" || exit 8
    cardrun() { echo "started: $1"; }
    declare -A shuts=() mine=([101]="c1 1" [102]="c2 2" [103]="c3 3") took=(); cap=1 building=3 now=running inuse=3 running=3 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard= waits= issues= left=5 pct= serve=1 pusher= started=0
    for turn in 1 2; do ctl=$(ctl); asking=; turnask >/dev/null 2>&1; echo "turn $turn asking: ${asking:-no}"; turnpick; wait; building=4; done'
  [ "$(cat "$T/$CASE/run.out")" = "turn 1 asking: 1
started: $NCA
turn 2 asking: no" ] || fail "two turns at the cap (cap 1, c2 and c3 beyond it for control now, now [A, B]) gave: $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.step == \"picked\" and .card == \"$NCA\") | .beyond")" = 'control now' ] \
    || fail "the picked line of $NCA does not say it took the slot beyond the cap for control now: $(st 'select(.step == "picked")' | tr '\n' ' ')"
  [ "$(jq -c .now "$C")" = "[\"$NCB\"]" ] || fail "after the two turns, now is not [B]: $(jq -c .now "$C")"
}

# D3. Bugs it catches: `control now` on a held card with no GitHub issue left it held, so the now pick passed it over;
# and it left the count of the cards blocked in a row, which `control release A` clears, so the paused picks stayed
# paused. A is held after 3 cards blocked in a row; `control now A` releases it as `control release A` does (its line on
# stderr, the count cleared) and the now pick starts it.
t_controlnowcardheld() {
  ncsetup "[$(issue 6 2026-01-01)]" "[{\"id\": \"$NCA\", \"title\": \"Card A\", \"held\": true}]"
  echo '[{"card":"c7","show":7},{"card":"c8","show":8},{"card":"c9","show":9}]' > "$ST/blockrun.json"
  out=$(nctl now "$NCA") || fail "control now $NCA, held, was refused: $out"
  [[ $out == *"conveyor: card $NCA is released: it is picked in its turn"* ]] || fail "control now $NCA did not say it released the held card: $out"
  [ "$(jq -c . "$ST/blockrun.json")" = '[]' ] || fail "control now $NCA, held, left the count of the cards blocked in a row: $(cat "$ST/blockrun.json")"
  jq -e --arg a "$NCA" '.cards[0] | .id == $a and has("held") == false' "$TC" >/dev/null || fail "control now $NCA left it held: $(cat "$TC")"
  [ "$(jq -c .now "$C")" = "[\"$NCA\"]" ] || fail "control now $NCA did not put it in now: $(cat "$C")"
  fx_in 'NOWONLY=1 locked pick "" "" "$(asked)"'
  [ "$(cat "$T/$CASE/run.out")" = "$NCA 0 false" ] || fail "the now pick after control now $NCA (held before) did not start it: $(cat "$T/$CASE/run.out")"
}

# D4. Bug it catches: a card id the pick can never take went into now, so the loop asked at every turn and the list
# stayed full. Each refusal exits 2, says why and changes neither record: an unknown card id; W1 depends on open #2; W2
# on a card that has not landed; W3 on #2 of another repository (the refusal named this repository's open #2); W4 on
# closed other/repo#4 and open other/repo#3 on separate lines (the refusal named the closed one too, which the pick does
# not wait on); P, whose card c..04 is picked and live; card c..05, ended (only in the ended list); N with a label set
# to never build; and the ready R while 3 issues and cards are in now.
t_controlnowcardrefuse() {
  local w1=c20261101T000011-cb-0 w2=c20261101T000012-cb-0 w3=c20261101T000015-cb-0 w4=c20261101T000016-cb-0 p=c20261101T000003-cb-0 n=c20261101T000013-cb-0 r=c20261101T000014-cb-0
  ncsetup "$(jq -cs . <(issue 2 2026-01-01) <(issue 6 2026-01-02))" "$(jq -cn --arg w1 "$w1" --arg w2 "$w2" --arg w3 "$w3" --arg w4 "$w4" --arg p "$p" --arg n "$n" --arg r "$r" '[
    {id: $w1, title: "W1", body: "Body.\n\nDepends on: #2"}, {id: $w2, title: "W2", body: "Body.\n\nDepends on: c20261101T000009-cb-5"},
    {id: $w3, title: "W3", body: "Body.\n\nDepends on: other/repo#2"}, {id: $w4, title: "W4", body: "Body.\n\nDepends on: other/repo#4\nDepends on: other/repo#3"},
    {id: $p, title: "P", card: "c20261101T000004-cb-0"}, {id: $n, title: "N", labels: ["never-me"]}, {id: $r, title: "R"}]')"
  echo '{"rules": {"never": ["never-me"]}}' > "$C"
  ncbelt c20261101T000004-cb-0:'{}'
  echo OPEN > "$STUB/repo.other_repo.2" # other/repo#2 is open, as gh issue view says (the gh stub)
  echo OPEN > "$STUB/repo.other_repo.3"; echo CLOSED > "$STUB/repo.other_repo.4"
  mkdir -p "$ST/archive" && jq -cn '{card: "c20261101T000005-cb-0", issue: 0, step: "picked", time: "2026-11-01T00:00:05Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' > "$ST/archive/ended.jsonl"
  local x id want rc err before cards
  for x in unknown w1 w2 w3 w4 p ended n r; do
    case $x in
      unknown) id=c20261101T000006-cb-0; want="conveyor: control now: $id is no card with no GitHub issue that waits to be picked; nothing changed" ;;
      w1) id=$w1; want="conveyor: control now: $id waits on what its \`Depends on:\` lines name (#2) until each lands or closes; nothing changed" ;;
      w2) id=$w2; want="conveyor: control now: $id waits on what its \`Depends on:\` lines name (c20261101T000009-cb-5) until each lands or closes; nothing changed" ;;
      w3) id=$w3; want="conveyor: control now: $id waits on what its \`Depends on:\` lines name (other/repo#2) until each lands or closes; nothing changed" ;;
      w4) id=$w4; want="conveyor: control now: $id waits on what its \`Depends on:\` lines name (other/repo#3) until each lands or closes; nothing changed" ;;
      p) id=$p; want="conveyor: control now: $id was picked already (card c20261101T000004-cb-0), so the pick does not take it again; nothing changed" ;;
      ended) id=c20261101T000005-cb-0; want="conveyor: control now: $id was picked already (card $id), so the pick does not take it again; nothing changed" ;;
      n) id=$n; want="conveyor: control now: $id has a label you set to never build (never-me); nothing changed" ;;
      # The card ids of now are entries of the record of the cards with no GitHub issue: a shut card's takes no place.
      r) id=$r; jq -c --arg a "$w1" --arg b "$w2" '.now = [2, $a, $b]' "$C" > "$C.new" && mv "$C.new" "$C"
        want="conveyor: control now: 3 issues and cards are in now already (#2, $w1, $w2); nothing changed" ;;
    esac
    before=$(cat "$C"); cards=$(cat "$TC"); rc=0; err=$(loop control now "$id" 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 2 ] && [ "$err" = "$want" ] || fail "control now $id ($x) exited $rc, not 2 with \"$want\": $err"
    [ "$(cat "$C")" = "$before" ] && [ "$(cat "$TC")" = "$cards" ] || fail "the refused control now $id ($x) changed a record: $(cat "$C") $(cat "$TC")"
  done
}

# D4. Bugs it catches: a shut card's id still took a place in a full now list, so `control now` of a fourth ready card
# was refused; and a repeat of an issue or card id already in a full now list was refused as if it needed a fourth
# place. now [2, A, B]: `control now 2` and `control now A` (both writers) are taken, now unchanged; once B is shut,
# `control now C` is taken, and B leaves now.
t_controlnowcardroom() {
  local nc=c20261101T000021-cb-0 rc=0 err x
  ncsetup "[$(issue 2 2026-01-01)]" "[{\"id\": \"$NCA\", \"title\": \"Card A\"}, {\"id\": \"$NCB\", \"title\": \"Card B\"}, {\"id\": \"$nc\", \"title\": \"Card C\"}]"
  echo "{\"now\": [2, \"$NCA\", \"$NCB\"]}" > "$C"
  for x in 2 "$NCA"; do
    out=$(CONVEYOR_PY_VERIFY=1 nctl now "$x") || fail "control now $x, already in the full now list [2, A, B], was refused, or the two writers differ: $out"
  done
  [ "$(jq -c '[.now, .nowAsked]' "$C")" = "[[2,\"$NCA\",\"$NCB\"],2]" ] || fail "the two repeats changed now, or were not counted as asks: $(cat "$C")"
  loop shut "$NCB" >/dev/null 2>&1 || fail "shut $NCB was refused"
  err=$(CONVEYOR_PY_VERIFY=1 loop control now "$nc" 2>&1 >/dev/null) || rc=$?
  [ "$rc" = 0 ] || fail "control now $nc, with now [2, A, B] and B shut, exited $rc: $err"
  [ "$(jq -c .now "$C")" = "[2,\"$NCA\",\"$nc\"]" ] || fail "control now $nc after B was shut did not make now [2, A, C]: $(jq -c .now "$C")"
}

# D5. Bugs it catches: a card id stayed in now after its card was shut (so the loop asked at every turn), and
# `control now <issue>` dropped the card ids of now as closed issues. now [A, B]: `control now 5` (both writers) keeps
# both; once A is shut, adopted() drops A, keeps B and #5; with TACARDS unreadable it keeps each, and with no TACARDS
# file it drops each card id. The record check keeps a card id that ends in -0 and refuses one of an issue's card.
t_controlnowcardgone() {
  ncsetup "[$(issue 5 2026-01-01)]" "[{\"id\": \"$NCA\", \"title\": \"Card A\"}, {\"id\": \"$NCB\", \"title\": \"Card B\"}]"
  echo "{\"now\": [\"$NCA\", \"$NCB\"]}" > "$C"
  out=$(CONVEYOR_PY_VERIFY=1 nctl now 5) || fail "control now 5 with two card ids in now was refused, or the two writers differ: $out"
  [ "$(jq -c .now "$C")" = "[5,\"$NCA\",\"$NCB\"]" ] || fail "control now 5 did not keep the card ids of now: $(jq -c .now "$C")"
  loop shut "$NCA" >/dev/null 2>&1 || fail "shut $NCA was refused"
  fx_in 'i=$(cat "$STUB/issues.json"); adopted "$(ctl)" "$i" | jq -c .now
    echo "not json" > "$STUB/bad.json"; TACARDS=$STUB/bad.json adopted "$(ctl)" "$i" | jq -c .now
    TACARDS=$STUB/none.json adopted "$(ctl)" "$i" | jq -c .now
    for v in "{\"now\":[\"c20261101T000001-cb-0\"]}" "{\"now\":[\"c20261101T000001-cb-5\"]}"; do ctlcheck <<<"$v" >/dev/null 2>&1 && echo kept || echo refused; done'
  [ "$(cat "$T/$CASE/run.out")" = "[5,\"$NCB\"]
[5,\"$NCA\",\"$NCB\"]
[5]
kept
refused" ] || fail "adopted() after shut $NCA (now [5, A, B]), with TACARDS unreadable, with no TACARDS, and the record check of a card id of no issue and of an issue's card gave: $(cat "$T/$CASE/run.out")"
}
