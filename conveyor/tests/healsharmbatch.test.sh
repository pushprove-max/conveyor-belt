#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# The limit is harmbatchloop's: its two real loop runs build four cards on one core, and on a machine at load 40 to 50
# they took over 120 s times the load factor (188 s and 233 s), with no wait of the loop's own to blame.
# Engine cases: the rule Harm batches (rules.harmbatch, off at first). With it on, the loop files the parked harm
# entries of the self-heals list (effect harm, no batch card holds them) as one queued harm batch card an area
# (healsharmbatch(), lib/healsharmbatch.sh, which run() calls after the pick at a turn with a free slot, lib/run.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Three parked harm entries of area:engine and one self-heals entry of that area, each of the ended card c5, on the list.
harmlist() {
  jq -cn '(range(1; 4) as $i | {id: "h00000000b\($i)", time: "2026-11-2\($i)T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] lib/a\($i).sh:\($i) a lost write. Proof: lib/a\($i).sh:\($i)", why: "parked at the cap", effect: "harm", from: "review"}),
    {id: "h00000000b9", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P3] lib/z.sh:1 a slow poll", why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
}
hbatched() { jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl"; } # each entry's id and its batch card

# Bugs: parked P2/P3 harm entries stayed on the list until the owner filed a batch by hand; a second card of the area
# was filed while the first was open, so two cards fixed one fault; the open check never let go, so a new harm entry
# was never filed once that card closed; a self-heals entry rode along in the harm card.
t_harmbatch() {
  local out
  setup '[]'; harmlist
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  fx_in 'healsharmbatch'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/filed")" = 1 ] && [ "$(jq -r .title "$STUB/filed")" = 'Harm batch: area:engine' ] \
    && [ "$(jq -r .body "$STUB/filed" | grep -c '^- \[P2\] lib/a[123]\.sh')" = 3 ] && ! jq -r .body "$STUB/filed" | grep -qF 'lib/z.sh' \
    && [ "$(hbatched)" = 'h00000000b1=100101 h00000000b2=100101 h00000000b3=100101 h00000000b9=null' ] && [ "$(loop control | jq -c .held)" = '[]' ] \
    || fail "healsharmbatch with harmbatch on and 3 parked harm entries of area:engine did not file one queued card of the 3 alone (rc $RC): $out $(cat "$STUB/filed" 2>&1) $(hbatched)"
  # A new harm entry of the area: the open card #100101 files none; within the minute of the last ask none either, even
  # once #100101 is closed; a minute on, the closed card no longer holds the area back.
  jq -cn '{id: "h00000000b4", time: "2026-11-25T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] lib/a4.sh:4 a lost write", why: "parked at the cap", effect: "harm", from: "review"}' >> "$ST/selfheals.jsonl"
  fx_in 'healsharmbatch; echo "[{\"number\": 100101}]" > "$STUB/closed-issues.json"; healsharmbatch; echo second; HEALSHARMED=$((SECONDS - 60)); healsharmbatch'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/filed")" = 2 ] && [ "$(head -n 1 <<<"$out")" = second ] && [ "$(sed -n 2p "$STUB/filed" | jq -r .title)" = 'Harm batch: area:engine' ] \
    && [ "$(hbatched)" = 'h00000000b1=100101 h00000000b2=100101 h00000000b3=100101 h00000000b9=null h00000000b4=100102' ] \
    || fail "healsharmbatch filed a second card of area:engine while #100101 was open or within the minute, or none once it closed (rc $RC): $out $(cat "$STUB/filed" 2>&1) $(hbatched)"
  # Bug: a batch card that landed with Push on landing off keeps its issue open on GitHub, and held the area back until
  # someone closed it. #100102's card has landed in the card records; GitHub still has it open.
  jq -cn '{id: "h00000000b5", time: "2026-11-26T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] lib/a5.sh:5 a lost write", why: "parked at the cap", effect: "harm", from: "review"}' >> "$ST/selfheals.jsonl"
  jq -cn '("picked", "landed") as $s | {card: "c100102", issue: 100102, step: $s, time: "2026-11-27T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}' >> "$ST/cards.jsonl"
  fx_in 'HEALSHARMED=$((SECONDS - 60)); healsharmbatch'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/filed")" = 3 ] && [ "$(jq -r 'select(.id == "h00000000b5") | .batched' "$ST/selfheals.jsonl")" = 100103 ] \
    || fail "healsharmbatch filed no card of area:engine while the only card holding it, #100102, had landed in the card records but was open on GitHub (rc $RC): $(cat "$T/$CASE/run.out") $(hbatched)"
}

# Bug: the open check read the live card records alone, so once the archive run moved a landed batch card's lines to
# the ended list, an issue GitHub had open again (reopened) held the area back for good, and no new harm card was filed.
# The docs sweep (healssweep()) asks the same check.
t_harmbatcharchived() {
  setup '[]'; harmlist
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  fx_in 'healsharmbatch'
  [ "$RC" = 0 ] && [ "$(jq -r 'select(.id == "h00000000b1") | .batched' "$ST/selfheals.jsonl")" = 100101 ] \
    || fail "healsharmbatch did not file the first harm batch #100101 (rc $RC): $(cat "$T/$CASE/run.out") $(hbatched)"
  jq -cn '("picked", "landed", "pushed", "issue") as $s | {card: "c100101", issue: 100101, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: "", repo: "main"}' >> "$ST/cards.jsonl"
  fx_in 'ARCHIVE_DAYS=-1; archiverun'
  ! grep -qF '"card":"c100101"' "$ST/cards.jsonl" && grep -qF '"card":"c100101"' "$ST/archive/ended.jsonl" \
    || fail "archiverun did not move c100101's lines to the ended list (rc $RC): $(cat "$T/$CASE/run.out")"
  # #100101 is open on GitHub (no closed-issues stub): reopened after its push.
  jq -cn '{id: "h00000000b4", time: "2026-11-25T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] lib/a4.sh:4 a lost write", why: "parked at the cap", effect: "harm", from: "review"}' >> "$ST/selfheals.jsonl"
  fx_in 'HEALSHARMED=$((SECONDS - 60)); healsharmbatch'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/filed")" = 2 ] && [ "$(jq -r 'select(.id == "h00000000b4") | .batched' "$ST/selfheals.jsonl")" = 100102 ] \
    || fail "healsharmbatch filed no card of area:engine while the only card holding it, #100101 (open on GitHub), had landed and its lines were in the ended list (rc $RC): $(cat "$T/$CASE/run.out") $(hbatched)"
}

# Bug: the area's first HEALSBATCHMAX (10) entries were the only ones offered, so ten entries waiting for a card not
# yet landed hid the ready eleventh, and no card was filed.
t_harmbatchwait() {
  setup '[]'
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  jq -cn '(range(1; 11) as $i | {id: "h000000000\(100 + $i)", time: "2026-11-01T00:00:00Z", card: "c6", issue: 6, repo: "main", area: "area:engine", finding: "[P3] lib/w\($i).sh:\($i) a lost write", why: "parked at the cap", effect: "harm", from: "review"}),
    {id: "h00000000r1", time: "2026-11-02T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] lib/r.sh:1 a lost write", why: "parked at the cap", effect: "harm", from: "review"}' > "$ST/selfheals.jsonl"
  jq -cn '{card: "c6", issue: 6, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"}' >> "$ST/cards.jsonl"
  fx_in 'healsharmbatch'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/filed" 2>/dev/null)" = 1 ] \
    && [ "$(jq -rs 'map(objects | select(.batched != null) | .id) | join(" ")' "$ST/selfheals.jsonl")" = h00000000r1 ] \
    || fail "healsharmbatch with 10 harm entries of the in-flight card c6 ahead of 1 ready one did not file one card of the ready one (rc $RC): $(cat "$T/$CASE/run.out") $(cat "$STUB/filed" 2>&1) $(hbatched)"
}

# Bugs: the loop filed harm batches only at a turn whose pick started nothing, so a turn that started a card with a slot
# still free filed none (a serve that picks at each turn never filed one); a `run` filed the batch and ended at once,
# so its card was never built.
t_harmbatchloop() {
  setup "[$(issue 4 2000-01-01T00:00:00Z P2)]"; harmlist; touch "$STUB/list-filed"
  # The first run's cards all block (#4 and #6 at review 1, as no review stub is written; #100101 at its Done-when
  # check): 3 blocked in a row, the default rule blockrun, which paused the picks, so the second run ended before it
  # picked #100102 (blockhold(), lib/blockrun.sh). This case is not about that pause, so it is off.
  loop control rules harmbatch=on blockrun=0 > /dev/null || fail "control rules harmbatch=on blockrun=0 was refused"
  # #4 and #6 block as their review CLI stopped before any work, so a turn apiPause (60 s at first) after the block
  # puts them back and picks them again (startagain(), lib/issues.sh): a slow run builds them twice (with apiPause 0
  # the first run took 136 s). No such put-back within the case: apiPause is an hour.
  tune '.tunables.idle = 100 | .tunables.poll = 100 | .tunables.apiPause = 3600'
  # Each card writes a file of its own, so the cards land side by side.
  echo 'n=$(grep -o "Issue #[0-9]*" "$STUB/brief" | head -n 1 | tr -dc 0-9); echo "$n" > "f$n.txt"' > "$STUB/build"
  # Issue #6 is opened once #4 is picked, so the turn after that pick starts a card too: a loop that files only at a
  # turn that picked nothing files after #6 is picked. Each filing notes the issues picked by then.
  issue 6 2000-01-02T00:00:00Z P2 > "$STUB/six.json"
  echo '[ ! -e "$STUB/six.json" ] || ! jq -e "select(.issue == 4 and .step == \"picked\")" "$ST/cards.jsonl" > /dev/null 2>&1 || { jq -c ". + \$s" --slurpfile s "$STUB/six.json" "$STUB/issues.json" > "$STUB/issues.new" && mv -f "$STUB/issues.new" "$STUB/issues.json" && rm -f "$STUB/six.json"; }' > "$STUB/list-cmd"
  echo 'jq -r "select(.step == \"picked\") | .issue" "$ST/cards.jsonl" | tr "\n" " " >> "$STUB/picked-at-filing"; echo >> "$STUB/picked-at-filing"' > "$STUB/create-cmd"
  loop run > "$T/$CASE/loop.out" 2>&1 || fail "run exited non-zero: $(tail -n 20 "$T/$CASE/loop.out")" # loop: only run()'s own turns show where the filing sits beside the pick, and that a `run` takes the turn that picks the card it filed
  [ "$(cat "$STUB/picked-at-filing" 2>&1)" = '4 ' ] && [ "$(st 'select(.step == "picked") | .issue' | sort -n | tr '\n' ' ')" = '4 6 100101 ' ] \
    || fail "with harmbatch on, the run did not file the harm batch in the turn that picked #4, or did not pick it before it ended: picked at the filing: $(cat "$STUB/picked-at-filing" 2>&1), picked: $(st 'select(.step == "picked") | .issue' | tr '\n' ' '), $(tail -n 20 "$T/$CASE/loop.out")"
  # Nothing else open (#4 and #6 blocked, #100101 closed): the run's turn picks nothing and files the batch of a new harm
  # entry; it must not end there.
  echo '[{"number": 100101}]' > "$STUB/closed-issues.json"
  jq -cn '{id: "h00000000b4", time: "2026-11-25T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] lib/a4.sh:4 a lost write", why: "parked at the cap", effect: "harm", from: "review"}' >> "$ST/selfheals.jsonl"
  loop run > "$T/$CASE/loop.out" 2>&1 || fail "the second run exited non-zero: $(tail -n 20 "$T/$CASE/loop.out")" # loop: only run()'s own turns show that a `run` whose turn filed a batch takes one more turn before it ends
  [ "$(jq -r 'select(.id == "h00000000b4") | .batched' "$ST/selfheals.jsonl")" = 100102 ] && st 'select(.step == "picked") | .issue' | grep -qx 100102 \
    || fail "with harmbatch on and no other work, the run filed no batch of h00000000b4 or ended before it picked #100102: picked: $(st 'select(.step == "picked") | .issue' | tr '\n' ' '), $(tail -n 20 "$T/$CASE/loop.out")"
}

# Bug (self-heals list entry h8f7ec9224eb3): the loop filed a harm batch at a turn whose pick took the last slot, so
# its card was queued while no slot was free. With a cap of 1, the turn that picks #4 fills it: the batch is filed
# only at a later turn, once #4's card has ended. Each filing notes #4's last step by then.
t_harmbatchfull() {
  setup "[$(issue 4 2000-01-01T00:00:00Z P2)]"; harmlist; touch "$STUB/list-filed"
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  loop control cap 1 > /dev/null || fail "control cap 1 was refused"
  tune '.tunables.idle = 100 | .tunables.poll = 100'
  echo 'n=$(grep -o "Issue #[0-9]*" "$STUB/brief" | head -n 1 | tr -dc 0-9); echo "$n" > "f$n.txt"' > "$STUB/build"
  echo 'jq -r "select(.issue == 4) | .step" "$ST/cards.jsonl" | tail -n 1 >> "$STUB/step-at-filing"' > "$STUB/create-cmd"
  loop run > "$T/$CASE/loop.out" 2>&1 || fail "run exited non-zero: $(tail -n 20 "$T/$CASE/loop.out")" # loop: only run()'s own turn shows whether the filing sits after a pick that filled the cap
  [ "$(jq -r 'select(.id == "h00000000b1") | .batched' "$ST/selfheals.jsonl")" = 100101 ] && [ "$(wc -l < "$STUB/step-at-filing")" = 1 ] \
    && ! grep -qxE 'picked|worktree|deps|build' "$STUB/step-at-filing" \
    || fail "with harmbatch on and a cap of 1, the run filed the harm batch #100101 while #4's card held the only slot, or not once: #4's last step at each filing: $(cat "$STUB/step-at-filing" 2>&1), $(hbatched), $(tail -n 20 "$T/$CASE/loop.out")"
}

# Bugs: the loop filed harm batch cards nobody turned on (the rule is off at first), or a control record written before
# the rule existed (no rules.harmbatch) read as on.
t_harmbatchoff() {
  setup '[]'; harmlist
  [ "$(loop control | jq .rules.harmbatch)" = false ] || fail "rules.harmbatch is not false at first: $(loop control)"
  fx_in 'healsharmbatch'
  [ "$RC" = 1 ] && [ ! -e "$STUB/filed" ] || fail "healsharmbatch with harmbatch off (the default) filed a card, or did not exit 1 for none (rc $RC): $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
  echo '{"rules": {"P1": false}}' > "$ST/control.json"
  fx_in 'healsharmbatch'
  [ "$RC" = 1 ] && [ ! -e "$STUB/filed" ] && [ "$(hbatched)" = 'h00000000b1=null h00000000b2=null h00000000b3=null h00000000b9=null' ] \
    || fail "healsharmbatch with the control record {\"rules\": {\"P1\": false}} (no harmbatch) filed a card (rc $RC): $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
}

# Bugs: a harm card held more than HEALSBATCHMAX (10) entries; the entries with no area were read as an area named by
# their ids (an empty first field lost to a whitespace separator), so they got no card; a missing list failed the turn.
t_harmbatchareas() {
  setup '[]'
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  fx_in 'healsharmbatch'
  [ "$RC" = 1 ] && [ ! -e "$STUB/filed" ] || fail "healsharmbatch with no self-heals list did not exit 1 (filed none) or filed a card (rc $RC): $(cat "$T/$CASE/run.out")"
  jq -cn '(range(1; 12) as $i | {id: "h000000000\(100 + $i)", time: "2026-11-01T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P3] lib/e\($i).sh:\($i) a lost write", why: "parked at the cap", effect: "harm", from: "review"}),
    {id: "h00000000n1", time: "2026-11-01T00:00:00Z", card: "c5", issue: 5, repo: "main", finding: "[P2] lib/n.sh:1 a lost write", why: "parked at the cap", effect: "harm", from: "review"}' > "$ST/selfheals.jsonl"
  fx_in 'healsharmbatch'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Harm batch: no area","Harm batch: area:engine"]' ] \
    && [ "$(jq -rsc 'map(objects | select(.batched != null)) | group_by(.batched) | map([.[0].batched, length])' "$ST/selfheals.jsonl")" = '[[100101,1],[100102,10]]' ] \
    && [ "$(jq -r 'select(.id == "h000000000111") | .batched' "$ST/selfheals.jsonl")" = null ] \
    || fail "healsharmbatch with 11 harm entries of area:engine and 1 of no area did not file one card of no area and one of the first 10 (rc $RC): $(cat "$T/$CASE/run.out") $(jq -sc 'map(.title)' "$STUB/filed" 2>&1) $(hbatched)"
}

# Bugs: a [cleanup] finding parked in place of a follow-up (effect cleanup, P2BATCH or FUCAP at any cap) was never filed
# by the loop, so with p2followups batch and harmbatch on it waited for a batch by hand; and a card holding only such
# entries did not hold its area back, so a second card was filed while it was open. Odd data: a cleanup entry the judge
# sorted (not parked) stays for a batch by hand. The card has no type label and its Cleanup: line, as healsbatch()
# files a batch of cleanup entries alone.
t_harmbatchclean() {
  local out
  setup '[]'
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'e() { jq -cn --arg i "$1" --arg f "$2" --arg w "$3" "{id: \$i, time: \"2026-11-01T00:00:00Z\", card: \"c5\", issue: 5, repo: \"main\", area: \"area:engine\", finding: \$f, why: \$w, effect: \"cleanup\", from: \"review\"}" >> "$SELFHEALS"; }
    printf -v cap "$FUCAPAT" 5
    e h00000000c1 "[P3][cleanup] lib/c1.sh:1 the comment is stale" "$P2BATCH"; e h00000000c2 "[P3][cleanup] lib/c2.sh:2 the name is old" "$cap"
    e h00000000j1 "[P3] lib/j1.sh:1 a dead branch" "its fix changes no behaviour"
    healsharmbatch; echo "rc $? type=$TYPE"
    e h00000000c3 "[P2][cleanup] lib/c3.sh:3 the helper is copied" "$P2BATCH"; HEALSHARMED=$((SECONDS - 60)); healsharmbatch; echo "rc $?"'
  out=$(cat "$T/$CASE/run.out")
  [ "$(grep -c '^rc ' <<<"$out")" = 2 ] && grep -q '^rc 0 type=.' <<<"$out" && grep -qx 'rc 1' <<<"$out" && [ "$(wc -l < "$STUB/filed")" = 1 ] \
    && [ "$(hbatched)" = 'h00000000c1=100101 h00000000c2=100101 h00000000j1=null h00000000c3=null' ] \
    && jq -r .body "$STUB/filed" | grep -q '^Cleanup: ' && ! jq -e --arg t "$(sed -n 's/^rc 0 type=//p' <<<"$out")" 'any(.labels[]?; .name == $t)' "$STUB/filed" > /dev/null \
    || fail "healsharmbatch with harmbatch on and the parked cleanup entries c1 (P2BATCH) and c2 (FUCAP at cap 5) beside the judge's cleanup j1 did not file one card of c1 and c2 alone, with no type label and its Cleanup: line, then none for c3 while it was open: $out $(cat "$STUB/filed" 2>&1) $(hbatched)"
}

# Bug it catches: [cleanup] P2 and P3 findings parked before followups() and capheals() wrote them as cleanup (effect
# harm, or self-heals from older code; P2BATCH, FULOW, PIPEHEAL) kept that effect after the upgrade, so their batch was
# filed as a bug with no Cleanup: line. The loop's turn (healsparked(), its mark already written) sets them cleanup and
# says so; their batch then has no type label and its Cleanup: line. Odd data (area:board, each left as it was): a harm
# entry with no mark (k1), one with another why (k2), one a batch card holds (k3) and a [P1][cleanup] (k4).
t_harmbatchparkedold() {
  local out
  setup '[]'
  loop control rules harmbatch=on > /dev/null || fail "control rules harmbatch=on was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'e() { jq -cn --arg i "$1" --arg a "$2" --arg f "$3" --arg w "$4" --arg e "$5" --argjson m "${6:-null}" "{id: \$i, time: \"2026-11-01T00:00:00Z\", card: \"c5\", issue: 5, repo: \"main\", area: \$a, finding: \$f, why: \$w, effect: \$e, from: \"review\"} + (\$m // {})" >> "$SELFHEALS"; }
    e h00000000c1 area:engine "[P3][cleanup] lib/c1.sh:1 the comment is stale" "$P2BATCH" harm
    e h00000000c2 area:engine "[P2] [cleanup] lib/c2.sh:2 the helper is copied" "$PIPEHEAL" harm
    e h00000000c3 area:engine "[P3][Cleanup] lib/c3.sh:3 the name is old" "$FULOW" self-heals
    e h00000000k1 area:board "[P3] lib/k1.sh:1 a lost write" "$P2BATCH" harm
    e h00000000k2 area:board "[P3][cleanup] lib/k2.sh:1 the comment is stale" "it names a file" harm
    e h00000000k3 area:board "[P3][cleanup] lib/k3.sh:1 the comment is stale" "$P2BATCH" harm "{\"batched\": 9}"
    e h00000000k4 area:board "[P1][cleanup] lib/k4.sh:1 the gate is open" "$PIPEHEAL" harm
    echo "$HEALSPARKEDAS" > "$HEALSPARKED" && healsparked 0 2>&1 && jq -r "\"\(.id) \(.effect)\"" "$SELFHEALS" && healsharmbatch >/dev/null; echo "rc $? type=$TYPE"'
  out=$(cat "$T/$CASE/run.out")
  [ "$(sed '$d' <<<"$out")" = 'conveyor: marked 3 parked findings marked [cleanup] on the self-heals list as cleanup
h00000000c1 cleanup
h00000000c2 cleanup
h00000000c3 cleanup
h00000000k1 harm
h00000000k2 harm
h00000000k3 harm
h00000000k4 harm' ] && grep -q '^rc 0 type=.' <<<"$out" \
    && jq -se --arg t "$(sed -n 's/^rc 0 type=//p' <<<"$out")" 'map(select(.title == "Harm batch: area:engine")) | length == 1 and (.[0] | (.body | test("\nCleanup: ")) and all(.labels[]?; .name != $t))' "$STUB/filed" > /dev/null \
    || fail "healsparked then healsharmbatch on old parked entries (c1 P2BATCH harm, c2 PIPEHEAL harm, c3 FULOW self-heals, each a [cleanup] P2 or P3; k1 to k4 not to change) did not set c1 to c3 alone to cleanup and file their batch with no type label and a Cleanup: line: $out $(cat "$STUB/filed" 2>&1)"
}

# Bug it catches: the owner's `heals batch` run before any loop turn since the upgrade (healsparked() has not run) filed
# old parked [cleanup] entries (c1 P2BATCH harm, c2 FULOW self-heals) as a bug card with no Cleanup: line. A parked
# harm entry with no [cleanup] mark (k1, area:board) still files as a bug.
t_harmbatchparkednoturn() {
  local out
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'e() { jq -cn --arg i "$1" --arg a "$2" --arg f "$3" --arg w "$4" --arg e "$5" "{id: \$i, time: \"2026-11-01T00:00:00Z\", card: \"c5\", issue: 5, repo: \"main\", area: \$a, finding: \$f, why: \$w, effect: \$e, from: \"review\"}" >> "$SELFHEALS"; }
    e h00000000c1 area:engine "[P3][cleanup] lib/c1.sh:1 the comment is stale" "$P2BATCH" harm
    e h00000000c2 area:engine "[P2] [cleanup] lib/c2.sh:2 the helper is copied" "$FULOW" self-heals
    e h00000000k1 area:board "[P3] lib/k1.sh:1 a lost write" "$P2BATCH" harm'
  out=$(loop heals batch area:engine 2>&1) && out+=$(loop heals batch area:board 2>&1) \
    && jq -se 'length == 2 and (.[0] | (.body | test("\nCleanup: ")) and all(.labels[]; .name != "bug"))
      and (.[1] | (.body | test("\nCleanup: ") | not) and any(.labels[]; .name == "bug"))' "$STUB/filed" > /dev/null \
    || fail "heals batch area:engine with no loop turn since the upgrade, on old parked [cleanup] entries (c1 P2BATCH harm, c2 FULOW self-heals), did not file them with no bug label and a Cleanup: line, or heals batch area:board filed the [P3] harm entry k1 as no bug: $out $(cat "$STUB/filed" 2>&1)"
}
