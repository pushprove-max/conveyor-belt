#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what the owner does with one entry of the self-heals list from the Board's Self-heals page: "Move up to
# harm" (`conveyor.sh heals harm <id>...`, healsharm(), lib/heals.sh) files its own follow-up card at once and takes it
# off the list; "Drop now" (`heals drop <id>...`, healsdiscard()) takes it off the list into the dropped record. And
# the count of sightings each entry keeps (healsagain(), lib/healslist.sh), which the page shows as "seen N×".
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ownfiles.sh"

# Two open entries of area:engine and one a batch card holds, on the list.
actlist() {
  jq -cn '{id: "h00000000a1", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "[P2] a.sh:1 a slow poll. Proof: a.sh:1", why: "the next turn picks it up", effect: "self-heals", from: "review", freed: [90]},
    {id: "h00000000a2", time: "2026-11-21T00:00:00Z", card: "c6", issue: 6, repo: "main", area: "area:engine", finding: "[P3] b.sh:2 a stale label", why: "the next poll corrects it", effect: "cleanup", from: "review"},
    {id: "h00000000a3", time: "2026-11-21T00:00:00Z", card: "c6", issue: 6, repo: "main", area: "area:engine", finding: "[P2] c.sh:3 a late redraw", why: "it heals", effect: "self-heals", from: "review", batched: 77}' >> "$ST/selfheals.jsonl"
}
actids() { jq -rs 'map(objects | .id) | join(" ")' "$1" 2>/dev/null; } # the ids of a list file, in file order

# Bugs: "Move up to harm" filed nothing, or filed the finding without the follow-up label, its level or its area, so
# it was not built as a harm follow-up; the entry stayed on the list (a batch card would fix it a second time) or was
# lost (no trace of why it left); a second ask filed it again; an entry a batch card holds was filed beside that card;
# its freed mark stayed, so a retry of the batch card that gave it back took it back to the list.
t_healsharm() {
  local out
  setup '[]'; actlist
  out=$(loop heals harm h00000000a1 2>&1) || fail "heals harm h00000000a1 failed: $out"
  [ "$(jq -c '[.title, (.labels | map(.name))]' "$STUB/filed")" = '["[P2] a.sh:1 a slow poll. Proof: a.sh:1",["conveyor-followup","bug","P2","area:engine"]]' ] \
    && jq -r .body "$STUB/filed" | grep -qxF 'Finding: [P2] a.sh:1 a slow poll. Proof: a.sh:1' \
    && jq -r .body "$STUB/filed" | grep -qxF 'Kind: harm (moved up from the self-heals list, where the judge had sorted it as self-heals: the next turn picks it up)' \
    && jq -r .body "$STUB/filed" | grep -qF '(list entry h00000000a1)' \
    || fail "heals harm h00000000a1 did not file the finding as a harm follow-up with its level and area: $(cat "$STUB/filed" 2>&1)"
  [ "$(actids "$ST/selfheals.jsonl")" = 'h00000000a2 h00000000a3' ] \
    && [ "$(jq -c '[.id, .dropped.why, .dropped.filed, has("freed")]' "$ST/healsdropped.jsonl")" = '["h00000000a1","harm",100101,false]' ] \
    || fail "the entry moved up to harm did not leave the list for the dropped record with the card it was filed as, its freed mark gone: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
  out=$(loop heals harm h00000000a1 2>&1); rc=$?
  [ $rc = 2 ] && [ "$(wc -l < "$STUB/filed")" = 1 ] && grep -qF 'has no open entry h00000000a1' <<<"$out" \
    || fail "a second heals harm of the same entry filed again, or did not exit 2 naming it (exit $rc): $out"
  out=$(loop heals harm h00000000a2 h00000000a3 2>&1); rc=$?
  [ $rc = 2 ] && [ "$(wc -l < "$STUB/filed")" = 1 ] && [ "$(actids "$ST/selfheals.jsonl")" = 'h00000000a2 h00000000a3' ] \
    || fail "heals harm of an open entry beside one a batch card holds filed or changed something (exit $rc): $out"
  # A cleanup entry is filed with no type label, as followups() files a cleanup finding: no test can fail on main for it.
  out=$(loop heals harm h00000000a2 2>&1) && [ "$(sed -n 2p "$STUB/filed" | jq -c '.labels | map(.name)')" = '["conveyor-followup","area:engine"]' ] \
    || fail "the cleanup entry moved up to harm was not filed without the type label (a P3 in a pack of three priorities gets none): $out $(sed -n 2p "$STUB/filed" 2>&1)"
}

# Bugs: with rules.followupissues off, "Move up to harm" opened a GitHub issue anyway, or filed no card; a finding that
# names a pipeline file was queued with no hold, so the engine's own code changed with no yes from the owner, as
# followups() holds such a finding.
t_healsharmnoissue() {
  local out
  setup '[]'; actlist; pipeentry
  loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  out=$(loop heals harm h00000000a1 h00000000a4 2>&1) || fail "heals harm h00000000a1 h00000000a4 with followupissues off failed: $out"
  [ ! -e "$STUB/filed" ] && [ "$(jq -c '[.cards[] | [.held, (.body | test("\nCost to every card: not assessed"))]]' "$ST/testactions/cards.json" 2>/dev/null)" = '[[null,false],[true,true]]' ] \
    && [ "$(jq -rs 'map(.dropped.filed) | join(" ")' "$ST/healsdropped.jsonl")" = "$(jq -r '.cards | map(.id) | join(" ")' "$ST/testactions/cards.json")" ] \
    || fail "heals harm h00000000a1 h00000000a4 with followupissues off opened a GitHub issue, filed no card with none, did not hold only the card of the finding on conveyor/lib/run.sh, or the dropped entries do not name them: $out $(cat "$STUB/filed" "$ST/testactions/cards.json" "$ST/healsdropped.jsonl" 2>&1)"
}

# An entry whose finding names conveyor/lib/run.sh, with conveyor/lib/ the pack's pipeline files.
pipeentry() {
  ownfiles conveyor/lib/run.sh; tune '.pipelineFiles = ["conveyor/lib/"]'
  jq -cn '{id: "h00000000a4", time: "2026-11-21T00:00:00Z", card: "c7", issue: 7, repo: "main", area: "area:engine", finding: "[P2] conveyor/lib/run.sh:680 a late retry. Proof: run.sh:680", why: "the next turn retries", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
}

# Bug: "Move up to harm" filed the follow-up of a finding on a pipeline file as an issue with no hold, so the loop
# could build a change to the engine's own code before the owner said yes (followups() holds such a finding). The issue
# is made with the built label, which the pick skips, until the hold is in the control record. Bugs: the issue was made
# with no built label, or the label was taken off before the hold was saved, so the picker could take it unheld; the
# final labels cannot show either, so gh's label removal ($STUB/edit-cmd) notes, as it runs, the control record's holds
# and whether the issue still has the label (only that removal takes it off). awaiting-deploy is the fixture pack's
# built label.
t_healsharmpipe() {
  local out
  setup '[]'; actlist; pipeentry
  # stub: the holds and the issue's labels at the label's removal, which the final state cannot show
  { printf 'C=%q\n' "$ST/control.json"
    # shellcheck disable=SC2016 # expanded when gh sources it
    echo 'jq -nc --argjson n "$n" --slurpfile c "$C" "[\$n, \$c[0].held, ([inputs | select(.number == \$n)][0].labels | map(.name) | index(\"awaiting-deploy\") != null)]" "$STUB/filed" >> "$STUB/edits"'
  } > "$STUB/edit-cmd"
  out=$(loop heals harm h00000000a4 h00000000a1 2>&1) || fail "heals harm h00000000a4 h00000000a1 failed: $out"
  [ "$(cat "$STUB/edits" 2>&1)" = '[100101,[100101],true]' ] \
    || fail "heals harm h00000000a4 h00000000a1 did not keep the built label (awaiting-deploy) on #100101 (the finding on conveyor/lib/run.sh) from its create until its hold was saved, so the picker could take it unheld; [issue, held, label still on] at each label removal: $(cat "$STUB/edits" 2>&1) $out"
  [ "$(loop control | jq -c .held)" = '[100101]' ] \
    && [ "$(jq -sc 'map([.number, (.labels | map(.name) | index("awaiting-deploy") != null), (.body | test("\nCost to every card: not assessed"))])' "$STUB/filed")" = '[[100101,false,true],[100102,false,false]]' ] \
    || fail "heals harm h00000000a4 h00000000a1 did not hold only #100101 (the finding on conveyor/lib/run.sh) with its cost line, or left the built label on it: $out $(loop control | jq -c .held) $(cat "$STUB/filed")"
}

# Bug: "Move up to harm" read the list, filed the card and moved the entry with no lock held across the three, so a
# "Drop now" or a second "Move up to harm" of the same entry that came while the card was being filed acted on an
# entry already filed: dropped as the owner's (the harm card lost from the record) or filed twice. Both run inside gh's
# issue create ($STUB/create-cmd), the point between the list's read and its write, under a 3 s timeout (times the load factor): a real process
# given time, as only a wait shows that they wait for the list's lock and do not get in first.
t_healsharmlock() {
  local out
  setup '[]'; actlist
  # shellcheck disable=SC2016 # expanded when gh sources it
  printf '%s\n' 'rm -f "$STUB/create-cmd"' \
    "timeout $(loadlimit 3) env CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' heals drop h00000000a1 > '$STUB/drop-out' 2>&1 & d=\$!" \
    "timeout $(loadlimit 3) env CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' heals harm h00000000a1 > '$STUB/harm-out' 2>&1; echo \$? > '$STUB/harm-rc'" \
    "wait \$d; echo \$? > '$STUB/drop-rc'" > "$STUB/create-cmd"
  out=$(loop heals harm h00000000a1 2>&1) || fail "heals harm h00000000a1 failed: $out"
  [ "$(cat "$STUB/drop-rc" "$STUB/harm-rc" 2>&1 | tr '\n' ' ')" = '124 124 ' ] \
    || fail "a heals drop and a heals harm of h00000000a1 asked while its card was being filed did not wait for it (exit $(cat "$STUB/drop-rc" "$STUB/harm-rc" 2>&1 | tr '\n' ' ')): $(cat "$STUB/drop-out" "$STUB/harm-out" 2>&1)"
  [ "$(wc -l < "$STUB/filed")" = 1 ] && [ "$(jq -sc 'map([.id, .dropped.why])' "$ST/healsdropped.jsonl")" = '[["h00000000a1","harm"]]' ] \
    || fail "a heals drop or heals harm of h00000000a1 asked while its card was being filed filed it again or dropped it: $(cat "$STUB/filed" "$ST/healsdropped.jsonl" 2>&1)"
}

# Bug: "Move up to harm" of a finding on a pipeline file asked for its hold (`control hold`, the records' lock) with the
# list's lock still held, while `retry` of a shut batch card takes the records' lock and then the list's (healstake(),
# lib/followups.sh): each waited for the other. The retry of #90 (h00000000a1 is freed by it) starts inside gh's issue
# create ($STUB/create-cmd), between the list's read and its write, under a 5 s timeout (times the load factor): a real process, as only a wait
# shows the two do not deadlock. The create waits (polls, at most 5 s) until the retry holds the records' lock: retry
# takes it once, in `locked again`, and keeps it until it has the list's lock, so the hold is asked behind it. The
# retry's own output goes to /dev/null: the promotion reads gh's output to its end, so an open pipe would stall it.
# The wait's result is kept in $STUB/retry-locked and checked: gh files the issue even when the wait gives up, so a
# retry that started late (after the promotion had ended) would otherwise pass without the two ever meeting.
t_healsharmretry() {
  local out
  setup '[]'; actlist; pipeentry
  landed 90 | jq -c '.card = "c90" | (.step = "picked"), (.step = "blocked" | .result = "blocked" | .reason = "build: it failed")' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded when gh sources it
  printf '%s\n' 'rm -f "$STUB/create-cmd"' \
    "(timeout $(loadlimit 5) env CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' retry 90 > '$STUB/retry-out' 2>&1; echo \$? > '$STUB/retry-rc') 9>&- > /dev/null 2>&1 &" \
    ". '$SRC/tests/wait.sh'; WAIT_CEILING=$(loadlimit 5) wait_until \"! flock -n '$ST/cards.jsonl' true\"; echo \$? > '$STUB/retry-locked'" > "$STUB/create-cmd"
  out=$(timeout "$(loadlimit 20)" env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" heals harm h00000000a4 2>&1) || fail "heals harm h00000000a4 failed: $out"
  wait_until '[ -s "$STUB/retry-rc" ]' # the retry's exit, written as it ends
  [ "$(cat "$STUB/retry-locked" 2>&1)" = 0 ] || fail "heals harm h00000000a4: gh's issue create never saw the retry 90 hold the records' lock (wait exit $(cat "$STUB/retry-locked" 2>&1)), so the two did not meet: $out $(cat "$STUB/retry-out" 2>&1)"
  [ "$(cat "$STUB/retry-rc" 2>&1)" = 0 ] && [ "$(loop control | jq -c .held)" = '[100101]' ] \
    && [ "$(jq -rs 'map(select(.id == "h00000000a1") | .batched) | join(" ")' "$ST/selfheals.jsonl")" = 90 ] \
    || fail "heals harm h00000000a4 (a pipeline finding, so it asks control hold) and a retry 90 that holds the records' lock waited for each other, or one did not do its work (retry exit $(cat "$STUB/retry-rc" 2>&1)): $out $(cat "$STUB/retry-out" 2>&1) held $(loop control | jq -c .held) $(cat "$ST/selfheals.jsonl")"
}

# Bugs: the Board's batch sheet filed every entry of the area, not only the entries it kept, so one the owner left out
# left the list; an entry added from another area was not filed; its title, its level or File held was not kept (the
# card queued with the pack's last priority); an id that is not an open entry was filed anyway or let the others file;
# a named entry whose card is in flight (c9) was filed, or left the list unsaid; File held made the issue with no built
# label, so the picker could take it before its hold was saved; a level the sheet never offers (P0, P1) was taken.
t_healsbatchsheet() {
  local out rc p
  setup '[]'; actlist
  jq -cn '{id: "h00000000a5", time: "2026-11-21T00:00:00Z", card: "c8", issue: 8, repo: "main", area: "area:board", finding: "[P2] d.js:4 a late tile", why: "the next poll redraws it", effect: "self-heals", from: "review"},
    {id: "h00000000a6", time: "2026-11-21T00:00:00Z", card: "c9", issue: 9, repo: "main", area: "area:board", finding: "[P2] e.js:5 a late chip", why: "it heals", effect: "self-heals", from: "review"}' >> "$ST/selfheals.jsonl"
  landed 9 | jq -c '.card = "c9" | .step = "picked"' >> "$ST/cards.jsonl"
  out=$(loop heals batch area:engine h00000000a1 h00000000a3 2>&1); rc=$?
  [ $rc = 2 ] && [ ! -e "$STUB/filed" ] && grep -qF 'has no open entry h00000000a3' <<<"$out" \
    || fail "heals batch area:engine h00000000a1 h00000000a3 (a3 held by a batch card) filed something, or did not exit 2 naming a3 (exit $rc): $out"
  for p in P0 P1; do
    out=$(loop heals batch area:engine --prio "$p" h00000000a1 2>&1); rc=$?
    [ $rc = 2 ] && [ ! -e "$STUB/filed" ] || fail "heals batch area:engine --prio $p h00000000a1 filed a card, or did not exit 2 (exit $rc): $out"
  done
  # stub: the create's arguments, as the label the issue was made with is taken off it later
  echo 'printf "%s\n" "$*" >> "$STUB/create-args"' > "$STUB/create-cmd"
  out=$(loop heals batch area:engine --held --prio P3 --title 'Self-heals batch: engine (2 entries)' h00000000a1 h00000000a5 h00000000a6 2>&1) \
    && grep -qF '; 1 wait for their card to land or close and stay on the list' <<<"$out" \
    || fail "heals batch area:engine --held --prio P3 --title ... h00000000a1 h00000000a5 h00000000a6 failed, or did not say that a6 waits: $out"
  # awaiting-deploy: the fixture pack's built label, which the picker skips
  head -n 1 "$STUB/create-args" | grep -qF -- '--label awaiting-deploy --body' \
    || fail "heals batch area:engine --held ... made its issue with no built label (awaiting-deploy), so the picker could take it before the hold: $(head -c 300 "$STUB/create-args")"
  rm -f "$STUB/create-cmd"
  [ "$(jq -c '[.title, (.labels | map(.name))]' "$STUB/filed")" = '["Self-heals batch: engine (2 entries)",["bug","area:engine"]]' ] \
    && jq -r .body "$STUB/filed" | grep -qF 'list entry h00000000a5' && ! jq -r .body "$STUB/filed" | grep -qF 'list entry h00000000a2' \
    && [ "$(loop control | jq -c .held)" = '[100101]' ] \
    || fail "heals batch area:engine --held --prio P3 --title ... h00000000a1 h00000000a5 did not file only a1 and a5 under its title, with no priority label (P3 of three), held and the built label off: $out $(cat "$STUB/filed") $(loop control | jq -c .held)"
  [ "$(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl")" = 'h00000000a1=100101 h00000000a2=null h00000000a3=77 h00000000a5=100101 h00000000a6=null' ] \
    || fail "after heals batch ... h00000000a1 h00000000a5, the entries kept are not marked with the card, or a2, left out, or a6, waiting, left the list: $(cat "$ST/selfheals.jsonl")"
  out=$(loop heals batch area:engine --prio P2 h00000000a2 2>&1) && [ "$(sed -n 2p "$STUB/filed" | jq -c '[.title, (.labels | map(.name))]')" = '["Self-heals batch: 1 finding of area:engine",["P2","area:engine"]]' ] \
    && [ "$(loop control | jq -c .held)" = '[100101]' ] \
    || fail "heals batch area:engine --prio P2 h00000000a2 did not file the cleanup entry queued, with the P2 label: $out $(sed -n 2p "$STUB/filed" 2>&1) $(loop control | jq -c .held)"
}

# Bug: File and queue filed an ordinary issue, so a project whose new issues start held (`control start held`) held
# it at its first sight (adopted(), lib/control.sh) though the owner asked to queue it. The real picker's adopt reads
# the open issues with the filed one (list-filed) and must pick it.
t_healsbatchqueue() {
  local out p
  setup '[]'; actlist
  loop control start held > /dev/null || fail "control start held was refused"
  touch "$STUB/list-filed"
  out=$(loop heals batch area:engine --queue --prio P2 h00000000a1 2>&1) || fail "heals batch area:engine --queue --prio P2 h00000000a1 failed: $out"
  jq -s '.' "$STUB/filed" > "$STUB/open.json"
  p=$(loop pick --dry --issues "$STUB/open.json" --state "$ST" 2>&1)
  [ "$p" = 100101 ] && [ "$(loop control | jq -c '[.held, (.startSeen | index(100101) != null)]')" = '[[],true]' ] \
    || fail "after heals batch area:engine --queue ... with new issues held, #100101 was held or not picked (pick: $p): $out $(loop control)"
}

# Bug: with rules.followupissues off, File held started the batch card with no GitHub issue unheld (healsbatch() did
# not pass --held to tcput(), lib/heals.sh), so the loop built a card the owner filed held; or File and queue held it.
t_healsbatchheldnoissue() {
  local out
  setup '[]'; actlist
  loop control rules followupissues=off > /dev/null || fail "control rules followupissues=off was refused"
  out=$(loop heals batch area:engine --held h00000000a1 2>&1) && out+=$(loop heals batch area:engine --queue h00000000a2 2>&1) \
    || fail "heals batch area:engine --held h00000000a1, then --queue h00000000a2, with followupissues off failed: $out"
  [ ! -e "$STUB/filed" ] && [ "$(jq -c '[.cards[] | [.label, .held]]' "$ST/testactions/cards.json" 2>&1)" = '[["Self-heals batch: area:engine",true],["Self-heals batch: area:engine",null]]' ] \
    || fail "heals batch area:engine --held h00000000a1 with followupissues off did not start its card held with no GitHub issue, or --queue h00000000a2 started its card held: $out $(cat "$STUB/filed" "$ST/testactions/cards.json" 2>&1)"
}

# Bug: a docs sweep from the Board's sheet filed every entry of its area, also the one the owner left out, which left
# the docs list unfixed.
t_healsdocssheet() {
  local out
  setup '[]'
  jq -cn '{id: "d00000000d1", time: "2026-11-21T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:docs", finding: "[P3] docs/a.md:1 omits a", why: "drift", effect: "docs drift", from: "review"},
    {id: "d00000000d2", time: "2026-11-21T00:00:00Z", card: "c6", issue: 6, repo: "main", area: "area:docs", finding: "[P3] docs/b.md:2 omits b", why: "drift", effect: "docs drift", from: "review"}' > "$ST/docsdrift.jsonl"
  out=$(loop heals docs area:docs --queue --title 'Docs sweep: docs (1 entry)' d00000000d2 2>&1) || fail "heals docs area:docs --queue --title ... d00000000d2 failed: $out"
  [ "$(jq -r .title "$STUB/filed")" = 'Docs sweep: docs (1 entry)' ] && jq -r .body "$STUB/filed" | grep -qF 'list entry d00000000d2' \
    && ! jq -r .body "$STUB/filed" | grep -qF 'list entry d00000000d1' \
    && [ "$(jq -rs 'map("\(.id)=\(.batched)") | join(" ")' "$ST/docsdrift.jsonl")" = 'd00000000d1=null d00000000d2=100101' ] \
    || fail "heals docs area:docs ... d00000000d2 did not file d2 alone, or a1 left the docs list: $out $(cat "$STUB/filed" "$ST/docsdrift.jsonl")"
  # Bug: a docs sweep's Done-when item asked for a test of a self-heal it does not name.
  jq -r .body "$STUB/filed" | grep -qxF -- '- Each finding above that still holds is fixed: the docs say what the code does.' \
    || fail "heals docs area:docs ... d00000000d2 filed no Done-when item about the docs: $(cat "$STUB/filed")"
}

# Bugs: "Drop now" erased the entry (no trace of it), left it on the list, or dropped some entries of an ask that named
# one it could not drop; a dropped finding a review lists again stayed dropped, so it was lost.
t_healsdrop() {
  local out
  setup '[]'; actlist
  out=$(loop heals drop h00000000a1 h-none 2>&1); rc=$?
  [ $rc = 2 ] && [ "$(actids "$ST/selfheals.jsonl")" = 'h00000000a1 h00000000a2 h00000000a3' ] && [ ! -s "$ST/healsdropped.jsonl" ] \
    || fail "heals drop of an entry the list does not have beside one it has dropped something, or did not exit 2 (exit $rc): $out"
  out=$(loop heals drop h00000000a1 2>&1) || fail "heals drop h00000000a1 failed: $out"
  [ "$(actids "$ST/selfheals.jsonl")" = 'h00000000a2 h00000000a3' ] && [ "$(jq -c '[.id, .dropped.why, .finding]' "$ST/healsdropped.jsonl")" = '["h00000000a1","dropped","[P2] a.sh:1 a slow poll. Proof: a.sh:1"]' ] \
    || fail "the entry dropped now did not leave the list for the dropped record: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
  fx_in "healsadd c9 9 area:engine 'it heals' '[P2] a.sh:1 a slow poll. Proof: a.sh:1' review self-heals" > /dev/null
  [ "$(actids "$ST/selfheals.jsonl")" = 'h00000000a2 h00000000a3 h00000000a1' ] && [ ! -s "$ST/healsdropped.jsonl" ] \
    || fail "the dropped finding a review listed again did not take its entry back to the list: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}

# Bug: an entry moved up to harm that a review listed again keeps that move only in its expired mark, and "Drop now"
# (healsgone()) and the expiry (healsexpiry()) erased the mark with its filed card, so the Board's harm tile stopped
# counting the move. An expired mark that is no move up to harm still goes.
t_healsdropharm() {
  local out mark='{"time": "2026-11-22T00:00:00Z", "why": "harm", "filed": 811}'
  setup '[]'
  jq -cn --argjson m "$mark" '{id: "h00000000b1", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "F-b1", why: "w", effect: "self-heals", from: "review", expired: $m},
    {id: "h00000000b2", time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "F-b2", why: "w", effect: "self-heals", from: "review", expired: {time: "2026-11-21T00:00:00Z", why: "expired"}},
    {id: "h00000000b3", time: "2000-01-01T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", finding: "F-b3", why: "w", effect: "self-heals", from: "review", expired: $m}' > "$ST/selfheals.jsonl"
  out=$(loop heals drop h00000000b1 h00000000b2 2>&1) || fail "heals drop h00000000b1 h00000000b2 failed: $out"
  fx_in healsexpire > /dev/null
  [ "$(jq -sc 'map([.id, .dropped.why, .expired])' "$ST/healsdropped.jsonl")" = "$(jq -cn --argjson m "$mark" '[["h00000000b1", "dropped", $m], ["h00000000b2", "dropped", null], ["h00000000b3", "expired", $m]]')" ] \
    || fail "heals drop h00000000b1 h00000000b2 and healsexpire (h00000000b3, listed in 2000) did not keep the move up to harm (expired why harm) and drop the other expired mark: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}
# Bug: the dropped rows that t_healsdropharm leaves lost the move up to harm when they came back: a second review that
# listed h00000000c1 (dropped now) again made the Drop now mark its expired one (healsagain()), and a retry of the batch
# card that gave back h00000000c2 (then expired) made the expiry mark its expired one (healstake()), so the Board's harm
# tile stopped counting the move. h00000000c3's expired mark is no move up to harm, so the later drop still replaces it.
t_healsdropharmagain() {
  local mark='{"time": "2026-11-22T00:00:00Z", "why": "harm", "filed": 811}' got want
  setup '[]'; : > "$ST/selfheals.jsonl"
  jq -cn --argjson m "$mark" '{id: "h00000000c1", finding: "[P2] a.sh:1 a slow poll. Proof: a.sh:1", expired: $m, dropped: {time: "2026-11-23T00:00:00Z", why: "dropped"}},
    {id: "h00000000c2", finding: "[P2] b.sh:2 a late redraw. Proof: b.sh:2", expired: $m, dropped: {time: "2026-11-24T00:00:00Z", why: "expired"}, freed: [100101]},
    {id: "h00000000c3", finding: "[P2] c.sh:3 a stale label. Proof: c.sh:3", expired: {time: "2026-11-21T00:00:00Z", why: "expired"}, dropped: {time: "2026-11-23T00:00:00Z", why: "dropped"}}
    | . + {time: "2026-11-20T00:00:00Z", card: "c5", issue: 5, repo: "main", area: "area:engine", why: "w", effect: "self-heals", from: "review"}' > "$ST/healsdropped.jsonl"
  fx_in "healsadd c9 9 area:engine 'it heals' '[P2] a.sh:1 a slow poll. Proof: a.sh:1' review self-heals" > /dev/null
  fx_in "healsadd c9 9 area:engine 'it heals' '[P2] c.sh:3 a stale label. Proof: c.sh:3' review self-heals" > /dev/null
  fx_in 'healstake "" 100101' > /dev/null
  # Each entry's dropped mark that waits in keptdrop for its later withdrawal is read too: a healstake() that kept the
  # expired mark of h00000000c2 but deleted its keptdrop left the withdrawal no drop to give back.
  got=$(jq -sc 'map([.id, (.expired | del(.was)), (.keptdrop | del(.was)?)])' "$ST/selfheals.jsonl" 2>&1)
  want=$(jq -cn --argjson m "$mark" '[["h00000000c1", $m, {time: "2026-11-23T00:00:00Z", why: "dropped"}], ["h00000000c3", {time: "2026-11-23T00:00:00Z", why: "dropped"}, null],
    ["h00000000c2", $m, {time: "2026-11-24T00:00:00Z", why: "expired"}]]')
  [ "$got" = "$want" ] && [ ! -s "$ST/healsdropped.jsonl" ] \
    || fail "healsadd of h00000000c1 and h00000000c3 again, and healstake of h00000000c2, gave the expired and keptdrop marks $got, not $want: $(cat "$ST/healsdropped.jsonl" 2>&1)"
}
# Bug: a review that listed again an entry moved up to harm and then dropped now kept the harm mark but lost the Drop now
# mark and the fields it had then, so when the review withdrew it (healsunput()) its dropped mark was the move up to harm
# (why harm) and its card, issue and reason the ones before that move: the Board showed the move, not the later drop.
t_healsdropharmunput() {
  local f='[P2] a.sh:1 a slow poll. Proof: a.sh:1' row got
  setup '[]'; : > "$ST/selfheals.jsonl"
  row=$(jq -cn --arg f "$f" '{id: "h00000000d1", time: "2026-11-20T00:00:00Z", card: "c7", issue: 7, repo: "main", area: "area:engine", finding: $f, why: "w7", effect: "self-heals", from: "review",
    expired: {time: "2026-11-22T00:00:00Z", why: "harm", filed: 811, was: {card: "c5", issue: 5, area: "area:engine", effect: "self-heals", why: "w5", finding: $f}},
    dropped: {time: "2026-11-23T00:00:00Z", why: "dropped"}}')
  printf '%s\n' "$row" > "$ST/healsdropped.jsonl"
  fx_in "healsadd c9 9 area:engine 'it heals' '$f' review self-heals" > /dev/null
  [ "$(jq -c '[.id, .card, .expired.why]' "$ST/selfheals.jsonl")" = '["h00000000d1","c9","harm"]' ] \
    || fail "healsadd c9 9 of '$f' did not take h00000000d1 back with its harm mark: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
  jq -cn --arg f "$f" '{d: [{n: 1, finding: $f}]}' > "$T/$CASE/decisions.json"
  fx_in "healsunput c9 '$T/$CASE/decisions.json' all"
  got=$(jq -Sc '[.id, .dropped, .expired, .card, .issue, .why, .keptdrop]' "$ST/healsdropped.jsonl" 2>&1)
  [ "$RC" = 0 ] && [ ! -s "$ST/selfheals.jsonl" ] && [ "$got" = "$(jq -Sc '[.id, .dropped, .expired, .card, .issue, .why, .keptdrop]' <<<"$row")" ] \
    || fail "healsunput c9 of '$f' after healsadd c9 9 restored it did not put back h00000000d1 as it was ($row), with its Drop now mark and card c7 (exit $RC): $got"
}

# Bug: an entry kept no count of its sightings, so the Self-heals page could not say how often a finding came back.
# Each sighting counts one: a listing again, and a sighting of an entry that already expired, in the dropped record.
t_healssightings() {
  setup '[]'; : > "$ST/selfheals.jsonl"
  fx_in "healsadd c1 1 area:engine w 'F-one Proof: a.sh:2' review self-heals" > /dev/null
  [ "$(jq -c .sightings "$ST/selfheals.jsonl")" = null ] || fail "a new entry counts a sighting: $(cat "$ST/selfheals.jsonl")"
  fx_in "healsadd c2 2 area:engine w 'F-one Proof: a.sh:2' review self-heals" > /dev/null
  fx_in "healsadd c3 3 area:engine w 'F-one Proof: a.sh:2' review self-heals" > /dev/null
  [ "$(jq -c .sightings "$ST/selfheals.jsonl")" = 2 ] || fail "two listings again did not count two sightings: $(cat "$ST/selfheals.jsonl")"
  jq -c '. + {dropped: {time: "2026-11-01T00:00:00Z", why: "expired"}}' "$ST/selfheals.jsonl" > "$ST/healsdropped.jsonl"; : > "$ST/selfheals.jsonl"
  fx_in "healsseen c4 4 'F-one Proof: a.sh:2'" > /dev/null
  [ "$(jq -c .sightings "$ST/healsdropped.jsonl")" = 3 ] || fail "a sighting of an expired entry did not count: $(cat "$ST/healsdropped.jsonl")"
}

# Bug (issue 1919): `heals batch` filed one card with every open entry of its area, so an area of 23 entries gave one
# card too large to build and review. Here 23 entries of z.sh (12), m.sh (7) and a.sh (4), written to the list newest
# file first: the cards hold at most 10 entries, grouped by file, the groups and their entries soonest to leave first
# (z.sh's z00, seen again late, leaves last of its file); z.sh is cut into 10 and 2, the 2 share a card with m.sh, a.sh
# does not fit there and starts the third. In file order (a, m, z) the batch gives four cards. Only the a.sh card,
# all cleanup, has the Cleanup: line and no type label; the mixed one keeps the type label and no Cleanup: line.
t_healsbatchsplit() {
  local out exp='' x
  setup '[]'
  jq -cn '(range(4) | {id: "h-a0\(.)", time: "2026-11-2\(.)T00:00:00Z", file: "a.sh", effect: "cleanup"}),
    (range(7) | {id: "h-m0\(.)", time: "2026-11-1\(. + 3)T00:00:00Z", file: "m.sh", effect: "cleanup"}),
    (range(12) | {id: "h-z\(if . < 10 then "0" else "" end)\(.)", time: "2026-11-\(if . < 9 then "0" else "" end)\(. + 1)T00:00:00Z", file: "z.sh", effect: "self-heals"}
      | if .id == "h-z00" then .seen = "2026-11-28T00:00:00Z" else . end)
    | . + {card: "c5", issue: 5, repo: "r", area: "area:engine", finding: "[P2] \(.file):1 entry \(.id)", why: "it heals", from: "review"} | del(.file)' >> "$ST/selfheals.jsonl"
  out=$(loop heals batch area:engine 2>&1) || fail "heals batch area:engine of 23 entries failed: $out"
  [ "$(wc -l <<<"$out")" = 4 ] && [ "$(tail -n 1 <<<"$out")" = 'conveyor: filed 3 batch cards for 23 entries of area:engine' ] \
    || fail "heals batch area:engine of 23 entries did not print a line for each of 3 cards, then the line of them all: $out"
  [ "$(jq -sc 'map([.title, (.labels | map(.name))])' "$STUB/filed")" = '[["Self-heals batch: area:engine (1 of 3, 10 findings)",["bug","P2","area:engine"]],["Self-heals batch: area:engine (2 of 3, 9 findings)",["bug","P2","area:engine"]],["Self-heals batch: area:engine (3 of 3, 4 findings)",["P2","area:engine"]]]' ] \
    || fail "heals batch area:engine of 23 entries did not file 3 cards of 10, 9 and 4 with their titles and labels: $(jq -sc 'map([.title, (.labels | map(.name))])' "$STUB/filed")"
  [ "$(jq -sc 'map(.body | contains("\nCleanup: "))' "$STUB/filed")" = '[false,false,true]' ] \
    || fail "heals batch area:engine of 23 entries: only the all-cleanup third card must have the Cleanup: line: $(jq -sc 'map(.body | contains("\nCleanup: "))' "$STUB/filed")"
  for x in a00=100103 a01=100103 a02=100103 a03=100103 m00=100102 m01=100102 m02=100102 m03=100102 m04=100102 m05=100102 m06=100102 \
    z00=100102 z01=100101 z02=100101 z03=100101 z04=100101 z05=100101 z06=100101 z07=100101 z08=100101 z09=100101 z10=100101 z11=100102; do exp+="h-$x "; done
  [ "$(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl") " = "$exp" ] \
    || fail "heals batch area:engine of 23 entries did not mark each entry with the card it went into: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl")"
  # Each body names its own entries, each once, in the order they leave the list (not only the marks above).
  x=$(jq -r '.body | [match("\\(list entry (h-[a-z0-9]+)\\)"; "g").captures[0].string] | join(" ")' "$STUB/filed")
  [ "$x" = $'h-z01 h-z02 h-z03 h-z04 h-z05 h-z06 h-z07 h-z08 h-z09 h-z10\nh-z11 h-z00 h-m00 h-m01 h-m02 h-m03 h-m04 h-m05 h-m06\nh-a00 h-a01 h-a02 h-a03' ] \
    || fail "heals batch area:engine of 23 entries: a card body lacks an entry, names one twice or out of the order they leave the list: $x"
}

# Bug (issue 1919): a batch of more than 10 entries cut into cards lost the sheet's --title and File held on its later
# cards, or put an entry with no time (written before the list was dated) in the first card, though it leaves the list
# last. 11 entries that name no file are one group, cut into 10 and 1.
t_healsbatchsplittitle() {
  local out
  setup '[]'
  jq -cn 'range(11) | {id: "h-b\(.)", time: "2026-11-\(10 + .)T00:00:00Z", card: "c5", issue: 5, repo: "r", area: "area:board", finding: "[P3] a late redraw \(.)", why: "it heals", effect: "self-heals", from: "review"}
    | if .id == "h-b0" then del(.time) else . end' >> "$ST/selfheals.jsonl"
  out=$(loop heals batch area:board --held --title 'Board batch' 2>&1) || fail "heals batch area:board --held --title 'Board batch' of 11 entries failed: $out"
  [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Board batch (1 of 2)","Board batch (2 of 2)"]' ] && [ "$(loop control | jq -c .held)" = '[100101,100102]' ] \
    || fail "heals batch area:board --held --title 'Board batch' of 11 entries did not file 2 cards with the title and its number, both held: $(jq -sc 'map(.title)' "$STUB/filed") $(loop control | jq -c .held) $out"
  [ "$(jq -rs 'map(objects | select(.batched == 100102) | .id) | join(" ")' "$ST/selfheals.jsonl")" = h-b0 ] \
    || fail "heals batch area:board ... of 11 entries did not put h-b0, with no time, alone in the second card: $(jq -rs 'map(objects | "\(.id)=\(.batched)") | join(" ")' "$ST/selfheals.jsonl")"
}
