#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2001): a review follow-up is a card with no GitHub issue, so it has no issue body of its own to carry a
# `Depends on:` line. The pick (testpick(), lib/testaction.sh) holds it on each open issue its parent issue's lines
# name, read at each pick (tcparents(), lib/partwait.sh); the snapshot's queue.cards names those waits (fromParent).
# The runner, ../conveyor.test.sh, sources this file after lib.sh and runs its cases; run alone, it runs them through it.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The helpers are named fp*: every case file is sourced into one shell.
# fpsetup <open|closed> <body of #7>: #8 and #9 open on GitHub, #7 with that body (open, or closed as once its card
# landed: GitHub gives its body on a view, $STUB/body.7), and a review follow-up of #7 queued as a card with no GitHub
# issue, not held; its entry id in FPID.
fpsetup() {
  if [ "$1" = open ]; then setup "[$(issue 7 2026-01-01 | jq -c --arg b "$2" '.body = $b'), $(issue 8 2026-01-02), $(issue 9 2026-01-02)]"
  else setup "[$(issue 8 2026-01-02), $(issue 9 2026-01-02)]"; printf '%s' "$2" > "$STUB/body.7"; fi
  fx_in 'tcadd "" "Finding" "Body." "" "Review follow-up of #7" "[\"follow-up\"]" 7 > /dev/null'
  FPID=$(jq -r '.cards[0].id' "$ST/testactions/cards.json")
  [ "$RC" = 0 ] && [ -n "$FPID" ] && [ "$FPID" != null ] || fail "the review follow-up of #7 could not be queued: $(cat "$T/$CASE/run.out")"
}
# fppick <open issues json>: testpick() under the lock, given those open issues; its output in $T/$CASE/run.out.
fppick() { fx_in "locked testpick '$1'"; [ "$RC" = 0 ] || fail "testpick given $1 failed: $(cat "$T/$CASE/run.out")"; }
# fpclose <n>: issue n closed on GitHub (gone from its open issues).
fpclose() { jq -c --argjson n "$1" 'map(select(.number != $n))' "$STUB/issues.json" > "$STUB/i.json" && mv -f "$STUB/i.json" "$STUB/issues.json" || fail "#$1 could not be closed"; }

# D1. Bug it catches: a review follow-up of #7, whose body says "Depends on: #8, #9", was picked while #8 or #9 was
# open, as testpick() read only the card's own body; and the snapshot listed it as ready, with no wait the Foreman's
# status could name. #7 is closed, so its body is asked of GitHub. Each of the two holds it alone: a reader of the first
# or of the last issue only lets it through while the other is open.
t_fupdeps() {
  fpsetup closed $'Fix it.\n\nDepends on: #8, #9'
  local out
  fppick "$(cat "$STUB/issues.json")"
  [ ! -s "$T/$CASE/run.out" ] || fail "testpick given open issues $(cat "$STUB/issues.json") took the review follow-up $FPID of #7 (Depends on: #8, #9) while both are open: $(cat "$T/$CASE/run.out")"
  jq -e '.cards[0] | .card == null and has("pdeps") == false' "$ST/testactions/cards.json" > /dev/null \
    || fail "testpick picked $FPID or kept its parent's lines in the record: $(cat "$ST/testactions/cards.json")"
  out=$(loop snapshot --fresh) || fail "no snapshot"
  [ "$(jq -c --arg c "$FPID" '.queue.cards[] | select(.card == $c) | [.waitsFor, .fromParent]' <<<"$out")" = '[[8,9],{"parent":7,"waitsFor":[8,9]}]' ] \
    || fail "the snapshot of the follow-up $FPID of #7 (Depends on: #8, #9) does not wait on #8 and #9 from #7: $(jq -c .queue.cards <<<"$out")"
  local one
  for one in 8 9; do
    fppick "[$(issue "$one" 2026-01-02)]"
    [ ! -s "$T/$CASE/run.out" ] || fail "testpick given open issue #$one alone took the follow-up $FPID of #7 (Depends on: #8, #9): $(cat "$T/$CASE/run.out")"
  done
  fppick '[]'
  [ "$(cat "$T/$CASE/run.out")" = "$FPID 0 false" ] || fail "testpick given open issues [] (#8, #9 closed) did not take the review follow-up $FPID of #7: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a parent whose body GitHub cannot give let its follow-up through, and a parent line that is not a list
# of #N ("Depends on: # 8 9", which the issue pick refuses, t_dependsforms) counted as no dependency. Each holds the
# follow-up, with an error that names the parent, and the line. And (E5) the pick of a ready Tests page card queued after
# it saved the record without the held follow-up, so it was lost for good; (E6) the snapshot listed it as ready, with no
# wait for the Board or the Foreman's status.
t_fupunread() {
  fpsetup closed $'Fix it.\n\nDepends on: # 8 9'
  local out
  fx_in 'tcadd "tests/x.test.sh" "Fix x" "Body." "" > /dev/null'
  fppick '[]'
  ! grep -q "^$FPID " "$T/$CASE/run.out" && grep -qF '#7 has the line "Depends on: # 8 9", not a list of issues in the form #N' "$T/$CASE/run.out" \
    || fail "testpick given open issues [] took the follow-up $FPID of #7, or did not name the line, for the line \"Depends on: # 8 9\": $(cat "$T/$CASE/run.out")"
  jq -e --arg f "$FPID" '(.cards | length) == 2 and .cards[0].id == $f and .cards[0].card == null and .cards[1].file == "tests/x.test.sh" and (.cards[1].card | strings)' "$ST/testactions/cards.json" > /dev/null \
    || fail "after testpick given open issues [] with #7's line \"Depends on: # 8 9\", the record does not keep the held follow-up $FPID and the picked Tests page card in place: $(cat "$ST/testactions/cards.json")"
  out=$(loop snapshot --fresh) || fail "no snapshot"
  [ "$(jq -c --arg c "$FPID" '.queue.cards[] | select(.card == $c) | [.waitsFor, .fromParent]' <<<"$out")" = '[[7],{"parent":7,"waitsFor":[],"unread":true}]' ] \
    || fail "the snapshot of the follow-up $FPID of #7 (line \"Depends on: # 8 9\") does not wait on #7's lines: $(jq -c .queue.cards <<<"$out")"
  printf 'Fix it.' > "$STUB/body.7"; : > "$STUB/body-fail.7"; fppick '[]'
  ! grep -q "^$FPID " "$T/$CASE/run.out" && grep -q 'Depends on: lines of #7 could not be read' "$T/$CASE/run.out" \
    || fail "testpick given open issues [], #7 unreadable on GitHub, took the follow-up $FPID or did not say why it waits: $(cat "$T/$CASE/run.out")"
}

# D2. Bug it catches: a "Depends on: #8" line the owner added to the parent #7 after its review follow-up was queued did
# not hold the follow-up, as nothing read the parent's body again. #7 is open: its body is the one the pick's list has.
t_fupdepslate() {
  fpsetup open 'Fix it.'
  local before after
  before=$(jq -c . "$STUB/issues.json"); after=$(jq -c 'map(if .number == 7 then .body += "\n\nDepends on: #8" else . end)' <<<"$before")
  fx_in "TCPROBE=1 testpick '$before'"
  [ "$RC" = 0 ] && [ -s "$T/$CASE/run.out" ] || fail "a look of testpick given open issues $before found no ready card: the follow-up $FPID of #7 should be ready before the edit: $(cat "$T/$CASE/run.out")"
  fppick "$after"
  [ ! -s "$T/$CASE/run.out" ] || fail "testpick given open issues $after took the review follow-up $FPID after its parent #7 gained \"Depends on: #8\", #8 open: $(cat "$T/$CASE/run.out")"
}

# D1. Bug it catches: a "Depends on: <card id>" line the owner added to the parent #7 after its review follow-up was
# queued did not hold the follow-up while that card waited to land: testpick() read the parent's issue numbers and
# other repositories' references only, so the follow-up started early; and neither snapshot build (pylib.snapshot,
# and the bash one CONVEYOR_PY_VERIFY=1 checks it against) showed the wait. Once that card lands, the follow-up is picked.
t_fupcarddep() {
  fpsetup open 'Fix it.'
  local b after out
  fx_in 'tcadd "" "Blocker" "Body." ""'; b=$(cat "$T/$CASE/run.out")
  after=$(jq -c --arg b "$b" 'map(if .number == 7 then .body += "\n\nDepends on: \($b)" else . end)' "$STUB/issues.json")
  printf '%s\n' "$after" > "$STUB/issues.json"
  fx_in "TCPROBE=id testpick '$after'"
  grep -q "^c:$b " "$T/$CASE/run.out" && ! grep -q "^c:$FPID " "$T/$CASE/run.out" \
    || fail "a look of testpick given open issues $after (#7: Depends on: $b, not landed) did not hold the follow-up $FPID while $b is ready: $(cat "$T/$CASE/run.out")"
  out=$(CONVEYOR_PY_VERIFY=1 loop snapshot --fresh) || fail "no snapshot, or its two builds differ"
  [ "$(jq -c --arg c "$FPID" '.queue.cards[] | select(.card == $c) | [.waitsFor, .fromParent]' <<<"$out")" = "[[\"$b\"],{\"parent\":7,\"waitsFor\":[\"$b\"]}]" ] \
    || fail "the snapshot of the follow-up $FPID of #7 (Depends on: $b, not landed) does not wait on $b from #7: $(jq -c .queue.cards <<<"$out")"
  jq -cn --arg c "$b" '{card: $c, issue: 0, step: "landed", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  fppick "$after"
  [ "$(cat "$T/$CASE/run.out")" = "$FPID 0 false" ] || fail "testpick given open issues $after did not take the follow-up $FPID of #7 once $b landed: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the Foreman's `retry --fresh` of a blocked follow-up put it straight back on the belt although its
# parent #7 had since gained "Depends on: #8, #9" (the owner's fix for the cause it blocked on), so it blocked again.
# The card given back waits behind both issues and is picked as a new card once they close.
t_fupretry() {
  fpsetup closed 'Fix it.'
  local c out
  fppick '[]'; c=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$c" = "$FPID" ] || fail "the first pick did not take the follow-up $FPID: $(cat "$T/$CASE/run.out")"
  jq -cn --arg c "$c" '{card: $c, issue: 0, step: "blocked", time: "2026-11-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: the cause is #8"}' >> "$ST/cards.jsonl"
  printf 'Fix it.\n\nDepends on: #8, #9' > "$STUB/body.7"
  out=$(loop retry "$c" --fresh 2>&1) || fail "retry $c --fresh of the blocked follow-up failed: $out"
  fpclose 9; fppick "$(cat "$STUB/issues.json")"
  [ ! -s "$T/$CASE/run.out" ] || fail "after retry $c --fresh, testpick given open issues $(cat "$STUB/issues.json") took the follow-up while #8, named by its parent #7, is open: $(cat "$T/$CASE/run.out")"
  fpclose 8; fppick '[]'
  [[ $(cat "$T/$CASE/run.out") =~ ^c[0-9T]+-.*-0\ 0\ false$ ]] && [ "$(cut -d' ' -f1 "$T/$CASE/run.out")" != "$c" ] \
    || fail "after retry $c --fresh, with #8 and #9 closed, testpick did not take the follow-up as a new card: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the snapshot asked GitHub again for the body of an open parent its open issues already hold, so a
# failed second read showed the follow-up's parent as unread while the pick read its lines. #7 is open with
# "Depends on: #8" and GitHub's answer for #7 fails: the snapshot still waits on #8 from #7, and GitHub is not asked
# for #7's body at all (bug: a parentlines() that asked for every parent again, and still took the open body, passed).
t_fupopenparent() {
  fpsetup open $'Fix it.\n\nDepends on: #8'
  : > "$STUB/body-fail.7"
  local out
  out=$(loop snapshot --fresh) || fail "no snapshot"
  ! grep -qx 7 "$STUB/body-asked" 2>/dev/null || fail "the snapshot asked GitHub for the body of the open parent #7, which its open issues hold: $(cat "$STUB/body-asked")"
  [ "$(jq -c --arg c "$FPID" '.queue.cards[] | select(.card == $c) | [.waitsFor, .fromParent]' <<<"$out")" = '[[8],{"parent":7,"waitsFor":[8]}]' ] \
    || fail "the snapshot of the follow-up $FPID of the open #7 (Depends on: #8), with GitHub's read of #7 failing, does not wait on #8 from #7: $(jq -c .queue.cards <<<"$out")"
}

# Bug it catches (#2563): parentlines() works its answer out in one jq run, not about five for each parent, and could
# drop or change a parent's answer or stderr line on the way: four parents, #7 open with "Depends on: #8", #10 closed
# with its body from the GraphQL answer, #11 closed with a line that is not a list of #N, #12 that the answer lacks.
t_fupparentlines() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Fix it.\n\nDepends on: #8"'), $(issue 8 2026-01-02)]"
  printf 'Fix.\n\nDepends on: #8, #9' > "$STUB/body.10"; printf 'Fix.\n\nDepends on: # 8 9' > "$STUB/body.11"; : > "$STUB/body-fail.12"
  local rec open want
  rec=$(jq -cn '[7, 10, 11, 12] | map({id: "e\(.)", label: "Review follow-up of #\(.)", parent: .})')
  open=$(jq -c . "$STUB/issues.json")
  fx_in "parentlines '$rec' '$open' '' 2> '$T/$CASE/err'"
  want='{"7":"Depends on: #8","10":"Depends on: #8, #9","11":null,"12":null}'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "parentlines given the follow-ups $rec and open issues $open did not print $want (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/err")" = 'conveyor: #11 has the line "Depends on: # 8 9", not a list of issues in the form #N; its review follow-ups wait
conveyor: the Depends on: lines of #12 could not be read; its review follow-ups wait' ] \
    || fail "parentlines given the follow-ups $rec and open issues $open did not say on stderr #11's bad line and #12 unread, in that order: $(cat "$T/$CASE/err")"
}
