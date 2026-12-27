#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the loop's docs sweeps (healssweep(), lib/heals.sh) and of a batch card's merged findings
# (healsbatchone()): each calls the engine function it tests through fx_in, in one shell, as the loop's own process
# keeps its state (HEALSSWEPT, HEALSENDED) between calls. kturn() in helpers/heals.sh starts a fresh shell each time.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/sigurg.sh" # sigurg_wrap()

swdocs() { jq -rc "$1" "$ST/docsdrift.jsonl" 2>/dev/null; } # <jq filter>: of each line of the docs list
swcards() { jq -c '[.cards[]? | .title]' "$ST/testactions/cards.json" 2>/dev/null || echo '[]'; } # the titles of the cards with no GitHub issue
# swentry <id> <area> [<jq object to add>]: a docs list entry of card c5 (no record, so it waits for no card)
swentry() {
  local x=${3:-'{}'}
  jq -cn --arg i "$1" --arg a "$2" '{id: $i, time: "2026-11-22T00:00:00Z", card: "c5", issue: 5, repo: "r", area: $a, finding: "[P3] docs/x.md:3 an old word. Proof: docs/x.md:3", why: "stale", effect: "docs drift", from: "review"} + '"$x"
}

# Bug: HEALSENDED kept an issue GitHub once said was closed as ended for the life of the loop, so a sweep issue that a
# person closed and then reopened no longer held its area open, and the loop filed a second sweep of that area.
t_sweepreopen() {
  setup '[]'
  swentry d00000000000c area:board '{batched: 41}' > "$ST/docsdrift.jsonl"
  echo '[{"number": 41}]' > "$STUB/closed-issues.json"
  fx_in 'healssweepopen area:board && echo "closed 0" || echo "closed 1"; echo "[]" > "'"$STUB"'/closed-issues.json"
    healssweepopen area:board && echo "reopened 0" || echo "reopened 1"'
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = 'closed 1 reopened 0 ' ] \
    || fail "healssweepopen area:board, asked again in the same shell after #41 was reopened, did not say the area's sweep is open: $(cat "$T/$CASE/run.out")"
}

# Bug: HEALSENDED kept an issue whose every card had landed as ended for the life of the loop, so a new card on that
# issue (reopened, or a `land-branch` card named for it) no longer held its area open, and the loop filed a second sweep.
t_sweepissuenewcard() {
  local l
  setup '[]'
  swentry d00000000000c area:board '{batched: 41}' > "$ST/docsdrift.jsonl"
  landed 41 >> "$ST/cards.jsonl"
  l=$(landed 41 | jq -c '.card = "c41-2" | .step = "picked"')
  fx_in 'healssweepopen area:board && echo "landed 0" || echo "landed 1"; printf "%s\n" '"'$l'"' >> "'"$ST"'/cards.jsonl"
    healssweepopen area:board && echo "new card 0" || echo "new card 1"'
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = 'landed 1 new card 0 ' ] \
    || fail "healssweepopen area:board, asked again in the same shell after #41 got a new card c41-2, did not say the area's sweep is open: $(cat "$T/$CASE/run.out")"
}

# Bug: the minute between sweep checks (HEALSSWEPT) held back the last turn of a foreground `conveyor.sh run`, so the
# run ended with a docs entry ready and no sweep filed. Here the run's variables say this turn is its last (runends()).
t_sweeplastturn() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  swentry d00000000000a area:board > "$ST/docsdrift.jsonl"
  fx_in 'declare -A mine=(); running=0 serve="" pusher="" waits="" prober=""; HEALSSWEPT=$SECONDS; healssweep'
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:board"]' ] \
    || fail "healssweep on a run's last turn, 0 seconds after the last check, filed no docs sweep: $(swcards) $(cat "$T/$CASE/run.out")"
}

# Bug: a turn with the rule Docs sweeps off started the minute between checks, so the first turn after the owner
# turned the rule on, within that minute, filed no sweep.
t_sweepruleon() {
  setup '[]'
  loop control rules followupissues=off >/dev/null || fail "control rules did not take followupissues=off"
  swentry d00000000000a area:board > "$ST/docsdrift.jsonl"
  fx_in 'healssweep; jq -c ".rules.docsweeps = true" "'"$ST"'/control.json" > "'"$STUB"'/control.new" && mv "'"$STUB"'/control.new" "'"$ST"'/control.json"; healssweep'
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:board"]' ] \
    || fail "healssweep with the rule just turned on, after a turn with it off, filed no docs sweep: $(swcards) $(cat "$T/$CASE/run.out")"
}

# Bug: healssweep() checked the area outside the docs list's lock, and healsbatch() took the area's open entries
# under it without a second check, so a Board sweep of some of the area's entries that ended in that gap was followed
# by a loop sweep of the rest. The Board's filing (healsbatch() with the ids, as `heals docs` calls it) ends just
# before the loop's healsbatch() takes the list's lock (healslocks()), the weak point no call of the two functions in
# turn can reach: a check of the loop's before it takes that lock, as well as its first open check, misses it.
t_sweeprace() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  { swentry d00000000000a area:board; swentry d00000000000b area:board; } > "$ST/docsdrift.jsonl"
  fx_in 'eval "$(declare -f healslocks | sed "1s/^healslocks/swreallocks/")"
    healslocks() { [ -e "'"$STUB"'/boarded" ] || { : > "'"$STUB"'/boarded"; ( healsbatch area:board docs d00000000000a ) > /dev/null 2>&1; }; swreallocks; }
    healssweep'
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:board"]' ] && [ "$(swdocs 'select(.id == "d00000000000b") | .batched')" = null ] \
    || fail "the loop filed a second sweep of area:board after the Board's sweep of d00000000000a ended while it checked: $(swcards) $(cat "$ST/docsdrift.jsonl" "$T/$CASE/run.out")"
}

# Bug: healssweepopen() read only an entry's own area, so the Board's open area:board sweep that holds only an
# area:engine entry (swept.area area:board) did not hold area:board open, and after a day the loop filed a second.
t_sweepcardarea() {
  setup '[]'
  { swentry d00000000000c area:engine '{batched: 41, swept: {area: "area:board", time: (now - 90000 | todate)}}'; swentry d00000000000d area:board; } > "$ST/docsdrift.jsonl"
  fx_in 'healssweepopen area:board && echo "open 0" || echo "open 1"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'open 0' ] \
    || fail "healssweepopen area:board did not see the open sweep #41 that holds an area:engine entry for area:board: $(cat "$T/$CASE/run.out")"
}

# Bug: a sweep of another area wrote over an entry's swept, so an area:board sweep shut 2 hours ago (its entry given
# back) lost its only time stamp once the Board put that entry in an area:engine sweep, and area:board was swept again
# within the day.
t_sweptkeep() {
  setup '[]'
  loop control rules followupissues=off >/dev/null || fail "control rules did not take followupissues=off"
  swentry d00000000000c area:board '{freed: [41], swept: {area: "area:board", time: (now - 7200 | todate)}}' > "$ST/docsdrift.jsonl"
  fx_in 'healsbatch area:engine docs d00000000000c > /dev/null && healssweptnow'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["area:board","area:engine"]' ] \
    || fail "after an area:engine sweep took the entry of a shut area:board sweep, healssweptnow did not name both areas: $(cat "$T/$CASE/run.out" "$ST/docsdrift.jsonl")"
}

# Bug: a retry of a shut area:board sweep #41 (healstake()) gave its area:engine entry #41 back, but the entry's swept
# still named the area:engine sweep shut after it, so the open check of area:board missed #41 and, with both filing
# times over a day old, the loop filed a second area:board sweep while #41 was held.
t_sweepretry() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  { swentry d00000000000c area:engine '{freed: [41], swept: {area: "area:board", time: (now - 90000 | todate), batched: 41}}'; swentry d00000000000d area:board; } > "$ST/docsdrift.jsonl"
  fx_in 'healsbatch area:engine docs d00000000000c > /dev/null && b=$(jq -r ".cards[0].id" "$TACARDS") && healsfree "$b" 0 && healstake "" 41 \
    && jq -c "if .id == \"d00000000000c\" then .swept.time = (now - 90000 | todate) else . end" "$DOCSDRIFT" > "$DOCSDRIFT.new" && mv "$DOCSDRIFT.new" "$DOCSDRIFT" && healssweep'
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:engine"]' ] && [ "$(swdocs 'select(.id == "d00000000000d") | .batched')" = null ] \
    || fail "with the retried area:board sweep #41 held, healssweep filed a second area:board sweep: $(swcards) $(cat "$ST/docsdrift.jsonl" "$T/$CASE/run.out")"
}

# Self-heals entry h602d1b70fc9d. Bug it catches: sweptwas stored only one batched id per area and only across areas,
# so filing and shutting two area:board sweeps A and B, then an area:engine sweep C, overwrote A with B; retrying A
# left healssweepopen area:board blind to A and filed a second area:board sweep after 24 hours.
t_sweepretryolder() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  { swentry d00000000000c area:engine; swentry d00000000000d area:board; } > "$ST/docsdrift.jsonl"
  fx_in 'healsbatch area:board docs d00000000000c > /dev/null && a=$(jq -r ".cards[0].id" "$TACARDS") && healsfree "$a" 0 \
    && healsbatch area:board docs d00000000000c > /dev/null && b=$(jq -r ".cards[1].id" "$TACARDS") && healsfree "$b" 0 \
    && healsbatch area:engine docs d00000000000c > /dev/null && c=$(jq -r ".cards[2].id" "$TACARDS") && healsfree "$c" 0 \
    && healstake "$a" 0 \
    && jq -c "if .id == \"d00000000000c\" then .swept.time = (now - 90000 | todate) | if .sweptwas then .sweptwas |= with_entries(.value.time = (now - 90000 | todate)) else . end else . end" "$DOCSDRIFT" > "$DOCSDRIFT.new" && mv "$DOCSDRIFT.new" "$DOCSDRIFT" \
    && healssweep'
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:board","Docs sweep: 1 finding of area:board","Docs sweep: 1 finding of area:engine"]' ] \
    && [ "$(swdocs 'select(.id == "d00000000000d") | .batched')" = null ] \
    || fail "with the first retried area:board sweep open, healssweep filed a second area:board sweep: $(swcards) $(cat "$ST/docsdrift.jsonl" "$T/$CASE/run.out")"
}

# Self-heals entry h602d1b70fc9d (pre-upgrade entry). Bug it catches: a sweep stamped before the upgrade had no
# .batched field in .swept, so once another area swept the entry and the pre-upgrade area:board sweep #41 was retried,
# healssweepopen area:board missed #41 (while retrying area:engine's own sweep #43 must not hold area:board open).
t_sweepretrylegacy() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  { swentry d00000000000c area:engine '{freed: [41], swept: {area: "area:board", time: (now - 90000 | todate)}}'; swentry d00000000000d area:board; } > "$ST/docsdrift.jsonl"
  fx_in 'healsbatch area:engine docs d00000000000c > /dev/null && b=$(jq -r ".cards[0].id" "$TACARDS") && healsfree "$b" 0 && healstake "" 41 \
    && jq -c "if .id == \"d00000000000c\" then .swept.time = (now - 90000 | todate) else . end" "$DOCSDRIFT" > "$DOCSDRIFT.new" && mv "$DOCSDRIFT.new" "$DOCSDRIFT" \
    && healssweepopen area:board && echo "board41=open" || echo "board41=closed"
    healsfree "" 41 && healstake "$b" 0 && { healssweepopen area:board && echo "boardEng=open" || echo "boardEng=closed"; }'
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = 'board41=open boardEng=closed ' ] \
    || fail "legacy swept stamp without batched: want board41=open boardEng=closed, got: $(cat "$T/$CASE/run.out" "$ST/docsdrift.jsonl")"
}

# Issue 3164. Bug it catches: with the docs sweep moved to the Self-heals upkeep job, which starts at most once in
# UPKEEPGAP seconds, a `run` whose last card added docs drift in the seconds after the last job started ended with
# that sweep ready and not filed. Here the turn of a `run` that may end (runends()) comes just after a job started
# (ktried) and ended: the turn itself files the sweep, and starts no second job.
t_sweeprunend() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  swentry d00000000000e area:board > "$ST/docsdrift.jsonl"
  fx_in 'declare -A shuts=() mine=() took=(); cap=1 building=1 now=running inuse=1 running=0 sampled=$SECONDS old= nopack= nocli= mhold= guard= waits= issues= ctl=$(ctl)
    idles=0 self= why= blockrun=0 rev=0 tst=0 said= runcards= bhold=
    serve= pusher= prober= keeper= new= ktried=$SECONDS; turnask >/dev/null; echo "keeper [$keeper]"'
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:board"]' ] && grep -qxF 'keeper []' "$T/$CASE/run.out" \
    || fail "the last turn of a run, in the upkeep job's 60 s, did not file the ready area:board sweep in the turn, or started a job: $(swcards) $(cat "$T/$CASE/run.out")"
}

# Bug: a batch card merged duplicate findings only at a path repopath (lib/areas.sh) reads, with a / or an extension,
# so the same finding at the tracked root file LICENSE, once in lowercase, was two finding lines.
t_sweepduproot() {
  local b out
  setup '[]'
  loop control rules followupissues=off >/dev/null || fail "control rules did not take followupissues=off"
  echo x > "$R/LICENSE" && git -C "$R" add LICENSE && git -C "$R" commit -qm license || fail "LICENSE could not be committed in main"
  jq -cn '{id: "h00000000000a", time: "2026-11-22T00:00:00Z", card: "c5", issue: 5, repo: "r", area: "area:engine", finding: "[P2] LICENSE:1 The heading is wrong. Proof: Read the first line.", why: "w", effect: "self-heals", from: "review"},
    {id: "h00000000000b", time: "2026-11-22T00:00:00Z", card: "c5", issue: 5, repo: "r", area: "area:engine", finding: "[P2] LICENSE:1 the heading is wrong. proof: read the first line", why: "w", effect: "self-heals", from: "review"}' > "$ST/selfheals.jsonl"
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch area:engine failed: $out"
  b=$(jq -r '.cards[0].body' "$ST/testactions/cards.json")
  [ "$(grep -c '^- \[P2\] LICENSE:1' <<<"$b")" = 1 ] && grep -qF '(list entries h00000000000a, h00000000000b)' <<<"$b" \
    || fail "heals batch of the same finding at LICENSE:1 twice did not give one finding line with both ids: $b"
}

# Issue 3539. Bug it catches: healsbatch() packed the docs list as a single card (`jq -c '[.]'`), ignoring
# rules.batchsize and healsgroups(), so a large Docs sweep built one oversized prompt and `heals docs --count` always
# printed 1. With batchsize=2 and 5 entries across docs/a.md (3) and docs/b.md (2), both --count and `heals docs` must
# split them into 3 file-grouped cards of at most 2 entries each, with (i of 3) titles and .batched/.swept on every entry.
t_sweepbatchsplit() {
  local cnt out titles bodies marks
  setup '[]'
  loop control rules followupissues=off batchsize=2 >/dev/null || fail "control rules did not take followupissues=off batchsize=2"
  { swentry d0000000000a1 area:board '{time: "2026-11-20T00:00:00Z", finding: "[P3] docs/a.md:1 a1. Proof: docs/a.md:1"}'
    swentry d0000000000a2 area:board '{time: "2026-11-20T00:01:00Z", finding: "[P3] docs/a.md:2 a2. Proof: docs/a.md:2"}'
    swentry d0000000000a3 area:board '{time: "2026-11-20T00:02:00Z", finding: "[P3] docs/a.md:3 a3. Proof: docs/a.md:3"}'
    swentry d0000000000b1 area:board '{time: "2026-11-21T00:00:00Z", finding: "[P3] docs/b.md:1 b1. Proof: docs/b.md:1"}'
    swentry d0000000000b2 area:board '{time: "2026-11-21T00:01:00Z", finding: "[P3] docs/b.md:2 b2. Proof: docs/b.md:2"}'; } > "$ST/docsdrift.jsonl"
  cnt=$(loop heals docs area:board --count 2>&1) || fail "heals docs area:board --count failed: $cnt"
  [ "$cnt" = 3 ] || fail "heals docs area:board --count with 5 entries and batchsize 2 printed [$cnt], not 3"
  out=$(loop heals docs area:board 2>&1) || fail "heals docs area:board failed: $out"
  titles=$(swcards)
  [ "$titles" = '["Docs sweep: area:board (1 of 3, 2 findings)","Docs sweep: area:board (2 of 3, 1 finding)","Docs sweep: area:board (3 of 3, 2 findings)"]' ] \
    || fail "heals docs area:board did not file 3 split cards with (i of 3) titles: $titles ($out)"
  # File grouping: docs/b.md's 2 entries stay together on card 3, and every card holds at most 2 entries.
  bodies=$(jq -c '[.cards[] | [(.body | scan("list entry (d[0-9a-z]+)")[0])]]' "$ST/testactions/cards.json")
  [ "$bodies" = '[["d0000000000a1","d0000000000a2"],["d0000000000a3"],["d0000000000b1","d0000000000b2"]]' ] \
    || fail "heals docs area:board did not group entries by file within batchsize 2: $bodies"
  marks=$(jq -cs 'length == 5 and all(.[]; .batched != null and (.swept | type) == "object" and .swept.area == "area:board" and .swept.batched == .batched and (.swept.time | type) == "string") and ([.[].batched] | unique | length) == 3 and ([group_by(.batched)[] | length] | max) <= 2' "$ST/docsdrift.jsonl")
  [ "$marks" = true ] || fail "heals docs area:board did not mark .batched and .swept on all 5 entries across 3 cards: $(cat "$ST/docsdrift.jsonl")"
}

# Issue 3539. Bug it catches: healssweep() filed one oversized card instead of splitting by rules.batchsize, or a
# multi-card sweep failed to block duplicate sweeps while any of its cards remained open or within HEALSSWEEPGAP.
t_sweepmultiopen() {
  local c1 c2
  setup '[]'
  loop control rules followupissues=off docsweeps=on batchsize=2 >/dev/null || fail "control rules did not take followupissues=off docsweeps=on batchsize=2"
  { swentry d0000000000a1 area:board '{time: "2026-11-20T00:00:00Z", finding: "[P3] docs/a.md:1 a1. Proof: docs/a.md:1"}'
    swentry d0000000000a2 area:board '{time: "2026-11-20T00:01:00Z", finding: "[P3] docs/a.md:2 a2. Proof: docs/a.md:2"}'
    swentry d0000000000b1 area:board '{time: "2026-11-21T00:00:00Z", finding: "[P3] docs/b.md:1 b1. Proof: docs/b.md:1"}'; } > "$ST/docsdrift.jsonl"
  fx_in 'healssweep'
  [ "$(swcards)" = '["Docs sweep: area:board (1 of 2, 2 findings)","Docs sweep: area:board (2 of 2, 1 finding)"]' ] \
    || fail "healssweep with 3 entries and batchsize 2 did not file 2 split docs sweep cards: $(swcards) $(cat "$T/$CASE/run.out")"
  # A new entry within HEALSSWEEPGAP files no second sweep.
  swentry d0000000000c1 area:board '{time: "2026-11-22T00:00:00Z", finding: "[P3] docs/c.md:1 c1. Proof: docs/c.md:1"}' >> "$ST/docsdrift.jsonl"
  fx_in 'healssweep'
  [ "$(jq '.cards | length' "$ST/testactions/cards.json")" = 2 ] && [ "$(swdocs 'select(.id == "d0000000000c1") | .batched')" = null ] \
    || fail "healssweep filed a duplicate sweep within HEALSSWEEPGAP: $(swcards) $(cat "$ST/docsdrift.jsonl")"
  # Past HEALSSWEEPGAP, with card 1 landed and card 2 still open, healssweepopen() still holds the area open.
  c1=$(jq -r '.cards[0].id' "$ST/testactions/cards.json") c2=$(jq -r '.cards[1].id' "$ST/testactions/cards.json")
  jq -c '.cards |= map(.card = .id)' "$ST/testactions/cards.json" > "$ST/testactions/cards.new" && mv "$ST/testactions/cards.new" "$ST/testactions/cards.json"
  jq -c 'if .swept then .swept.time = (now - 90000 | todate) else . end' "$ST/docsdrift.jsonl" > "$ST/docsdrift.new" && mv "$ST/docsdrift.new" "$ST/docsdrift.jsonl"
  landed 0 | jq -c --arg c "$c1" '.card = $c' >> "$ST/cards.jsonl"
  fx_in 'healssweepopen area:board && echo "open 0" || echo "open 1"; healssweep'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = 'open 0' ] && [ "$(jq '.cards | length' "$ST/testactions/cards.json")" = 2 ] \
    || fail "with 1 of 2 docs sweep cards still open past HEALSSWEEPGAP, healssweepopen/healssweep did not hold area:board: $(cat "$T/$CASE/run.out") $(swcards)"
  # Once card 2 also lands, healssweepopen() clears and healssweep() files the new entry.
  landed 0 | jq -c --arg c "$c2" '.card = $c' >> "$ST/cards.jsonl"
  fx_in 'healssweepopen area:board && echo "open 0" || echo "open 1"; healssweep'
  grep -qxF 'open 1' "$T/$CASE/run.out" && [ "$(jq '.cards | length' "$ST/testactions/cards.json")" = 3 ] && [ "$(swdocs 'select(.id == "d0000000000c1") | .batched')" != null ] \
    || fail "once both cards of the multi-card sweep landed past HEALSSWEEPGAP, healssweep did not file the new entry: $(cat "$T/$CASE/run.out") $(swcards)"
}

# Self-heals entry h70b219e76a7c. Bug it catches: in a foreground `run` with docsweeps on, when upkeep checked the docs
# list (empty) and was still waiting on its judge while the last card added docs drift and ended, turnask() skipped
# healssweep because upkeeps was still true; then the judge finished during the issue read and runends() broke out of
# the loop without filing the ready sweep. Uses run() itself because the bug spans turnask() and the loop's exit.
t_sweeprunupkeep() {
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  local drift; drift=$(swentry d00000000000f area:board)
  mkfifo "$T/$CASE/upkeep.alive"
  # shellcheck disable=SC2016 # expanded in the engine shell
  serveeng "$SRC" 'nojobs; POLL=1 IDLE=1
    healsrejudgeturn() { ( ev_wait judge 20 ) & }
    healsfixedturn() { :; }; healscheck1203() { :; }; healsexpire() { :; }
    eval "orig_$(declare -f turnupkeep)"
    turnupkeep() { exec 7> "$T/$CASE/upkeep.alive"; orig_turnupkeep "$@"; }
    eval "orig_$(declare -f healssweep)"
    healssweep() { orig_healssweep "$@"; [ -e "$T/$CASE/swept1" ] || { : > "$T/$CASE/swept1"; ev_signal checked; }; }
    eval "orig_$(declare -f asked)"
    asked() {
      if [ ! -e "$T/$CASE/done" ] && [ -n "${keeper:-}" ]; then
        exec {u}< "$T/$CASE/upkeep.alive"
        ev_wait checked 10 || :
        printf "%s\n" '"'$drift'"' > "$DOCSDRIFT"
        ev_signal judge
        timeout "$(loadlimit 10 20)" cat <&"$u" > /dev/null; exec {u}<&-
        : > "$T/$CASE/done"
      fi
      orig_asked "$@"
    }
    run 1' > "$STUB/run.out" 2>&1
  [ "$(swcards)" = '["Docs sweep: 1 finding of area:board"]' ] \
    || fail "foreground run whose upkeep judge ended during the last turn's issue read exited without filing the ready docs sweep: $(swcards) $(cat "$STUB/run.out")"
}

# Bug it catches (#3912): in bash 5.3, a caught signal (the loop's URG trap) arriving during setup of the bare pipeline
# in healssweepopen() (lib/heals.sh) leaves the loop waiting on endedrecs while holding the read end, so endedrecs
# blocks on a full 64 KiB pipe and jq never starts. Wrapping the pipeline in a subshell resets caught traps before bash
# sets up the pipe, so healssweep() finishes with > 64 KiB of ended records, still holds the area open, and still
# counts wakes.
t_sweepsigurg() {
  local pad i n
  setup '[]'
  loop control rules followupissues=off docsweeps=on >/dev/null || fail "control rules did not take followupissues=off docsweeps=on"
  { swentry d00000000000c area:board '{batched: 41}'; swentry d00000000000d area:board; } > "$ST/docsdrift.jsonl"
  landed 41 | jq -c '.card = "c41-2" | .step = "picked"' >> "$ST/cards.jsonl"
  mkdir -p "$ST/archive"
  printf -v pad '%0300d' 0
  # Add valid ended lines so endedrecs exceeds the 64 KiB Linux pipe buffer, plus #41's landed line.
  {
    for i in $(seq 1 300); do
      printf '{"card":"pad-%d","issue":%d,"step":"picked","time":"2026-11-18T09:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","repo":"r","title":"%s"}\n' "$i" "$((1000 + i))" "$pad"
    done
    landed 41
  } > "$ST/archive/ended.jsonl"
  # shellcheck disable=SC2016 # expanded inside fx_in's shell
  fx_in "$(sigurg_wrap 'for _ in $(seq 1 40); do
  HEALSSWEPT=-1000000
  healssweep
done')"
  [ "$RC" = 0 ] || fail "healssweep deadlocked or failed under SIGURG with > 64 KiB ended records (exit $RC): $(tail -n 20 "$T/$CASE/run.out")"
  n=$(sed -n 's/^nudged=//p' "$T/$CASE/run.out")
  [[ $n =~ ^[1-9][0-9]*$ ]] || fail "the loop's URG trap did not record any wakes during healssweep: $(cat "$T/$CASE/run.out")"
  [ "$(swcards)" = '[]' ] || fail "healssweep filed a second docs sweep while #41 still had open card c41-2: $(swcards)"
}
