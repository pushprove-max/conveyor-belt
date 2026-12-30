#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases (#157): the records the engine's own writers write pass the record check (pylib/schema.py), and a record
# that does not is set aside while the loop goes on. Bug caught: #147 added a list field to test lines (testrec()) but
# not to the record check; the first card that wrote one stopped the loop and every snapshot, and no test had run the
# check on a line the real writers made.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # qrec()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/recwriters.sh" # snapfeed(), mkflock(), holdlock(), checkwait(), qmoved(), qmovedok()

# recok (lib.sh) fails on each line the check refuses. The writers the cases here do not reach are checked by recok in
# the cases that already make their lines: the rebase line (port.test.sh t_rebase), the filed line and a landed line
# with leftover and followups (portfix.test.sh t_portfix, resume.test.sh t_resume), a land-branch card's picked line with branch
# (branch.test.sh t_branch) and a landed line with yesFrom (visibleinherit.test.sh t_inheritpart).
# Fails unless the records hold a line of each step named.
recsteps() { # <what wrote them> <step>...
  local s have; have=$(jq -r .step "$ST/cards.jsonl" | sort -u)
  for s in "${@:2}"; do grep -qxF "$s" <<<"$have" || fail "$1 wrote no $s line, so its fields went unchecked: $(tr '\n' ' ' <<<"$have")"; done
}

# A whole card of the loop, with a NO-GO review, a fix and the GO after it, its changed tests (the test line's list:
# the test file linked to its change, run alone) and its landing and push: each line it writes, with the fields each
# writer adds (picked's title and created, worktree's pid and account, a session's model, effort and usage, a review's
# counts and visible, the test line's list, selected and why, landed's diff and product, pushed's head), checks.
# The records start with a line whose reason is not a text: it is set aside, named with its line and field,
# and the loop still picks and lands the card (the loop did not stop for it).
t_recloop() {
  setup "[$(issue 7 2026-01-01)]"; echo "$NOGO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  G=$STUB sandboxstubs
  good='{"card":"c0-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}'
  printf '%s\n' "$good" "${good/\"reason\":\"\"/\"reason\":1}" > "$ST/cards.jsonl"
  # loop: only a whole card of the real loop runs every writer of its lines, and shows the loop goes on past the line set aside.
  out=$(loop run --only 7 1 2>&1) || fail "the loop stopped on a line whose reason is not a text: $out"
  jq -se 'length == 1 and (.[0] | .line == 2 and .field == "reason" and (.record | fromjson | .reason == 1))' "$ST/quarantined.jsonl" > /dev/null \
    || fail "the line was not set aside with its line number and field: $(cat "$ST/quarantined.jsonl" 2>&1)"
  grep -qF '"reason":1' "$ST/cards.jsonl" && fail "the line set aside is still in the card records"
  [ "$(st 'select(.issue == 7 and .step == "picked") | .issue')" = 7 ] || fail "the loop did not pick #7 after the line was set aside: $out"
  loop health | jq -e '.quarantined == [{line: 2, field: "reason", time: .quarantined[0].time}]' > /dev/null || fail "health does not name the line set aside: $(loop health)"
  recsteps "a card of the loop" picked worktree brief start build review fix test landed pushed
  [ "$(st 'select(.issue == 7 and .step == "test" and .before == null) | .list.mode')" = changed ] || fail "the test line has no list of the changed tests: $(st 'select(.step == "test")')"
  recok "$ST/cards.jsonl" "a card of the loop"
}

# Self-heals entry hda47b0b9cd40. Bug it catches: a snapshot build that set a bad line aside and then failed recorded
# the set-aside notice as its error (snapfailed(), commands/snapshot-failure.sh, kept its first stderr line), so the Board and
# `foreman status` showed the notice, not why the build failed. The build's pause hook (CONVEYOR_SNAP_HOOK, at health,
# after the line is set aside) removes the build's `watch` feed folder, which fails the build.
t_recsetasidefail() {
  local f=$T/$CASE/feed
  setup '[]'
  printf '%s\n' "$(qrec 4)" "$(qrec 4 | sed 's/"reason":""/"reason":1/')" > "$ST/cards.jsonl"
  snapfeed "$f" || fail "the feed could not be made"
  printf '#!/bin/sh\n[ "$1" != health ] || rm -rf "%s"\n' "$f" > "$T/$CASE/hook" && chmod +x "$T/$CASE/hook" || fail "the hook could not be written"
  CONVEYOR_GITHUB=$f CONVEYOR_SNAP_HOOK=$T/$CASE/hook loop snapshot --fresh > /dev/null 2> "$T/$CASE/snap.err"
  [ -s "$ST/quarantined.jsonl" ] || fail "the build did not set the bad line aside: $(cat "$T/$CASE/snap.err")"
  jq -e '.error | startswith("conveyor: the watch feed folder ")' "$ST/snapshot.json.failed" > /dev/null \
    || fail "the failed build's error is not the feed's removal: $(cat "$ST/snapshot.json.failed" 2>&1)"
}

# Bug it catches (self-heals, review E1): on a belt with no open issue, each poll of the feed (`conveyor.sh github`)
# wrote [] to its issues file again, newer than the kept snapshot (snapinputs, commands/snapshot-inputs.sh), so each poll
# made a build due. The file of the first poll is dated back; a second poll of the same empty list leaves it so.
t_recghsame() {
  local f=$T/$CASE/feed
  setup '[]'
  fx_in 'f=$T/$CASE/feed; GITHUB=""
    mkdir -p "$f" && github "$f" || { echo "the first poll failed"; exit 1; }
    [ "$(cat "$f/issues")" = "[]" ] || { echo "the first poll did not write the empty list: $(cat "$f/issues" 2>&1)"; exit 1; }
    touch -t 202001010000.00 "$f/issues" && touch "$T/$CASE/kept" || { echo "the poll'\''s file could not be dated"; exit 1; }
    github "$f" || { echo "the second poll failed"; exit 1; }'
  [ "$RC" = 0 ] || fail "$(cat "$T/$CASE/run.out")"
  [ ! "$f/issues" -nt "$T/$CASE/kept" ] || fail "a poll of the same empty list wrote the feed's issues file again"
}

# Bug (#1791): a writer and the check learn a new field in separate commits, and a valid line written between them
# was set aside for good: nothing tested $QUARANTINE again, so health said "needs you" after the check caught up and
# the history lost the step. Now the check puts back each set-aside record it accepts, at its time place, and keeps
# the one it still refuses, which health still names.
# Bug (#1791, review): the put-back dropped a record with no time (the record check then had nothing to set aside); it
# put back a Test line of a card whose lines `retry` had moved to the retried file, so that card looked open again;
# and `cards` answered from the copy it took before the put-back, so it left out the record it had just put back.
# Bug (#1791, review 2): the cards whose lines left went to jq as one argument, so once the ended list's map passed
# the kernel's limit for one argument (128 KiB on Linux), jq could not start and nothing was put back.
# Bug (#2614): a record the check accepts now, of a card whose lines `retry` had moved to the retried file, stayed set
# aside for good, its step gone from the history; it now joins its card's lines in the retried file. Bug (#2614,
# review): it went to the end of that file, after a later line of its card, and the rows (rows.jq, which read each
# card's lines in the file's order) gave that step a negative time; it goes before its card's first later line, not
# before a later line of another card that comes before its card's earlier one (c0-6 here).
# The record put back to the card records is a review line with proofLines: the check before #1749 refused that form,
# as it did not know the field (its check, run on this line, named proofLines), and this check accepts it.
t_recputback() {
  local r2 r5
  setup '[]'
  printf '%s\n' "$(qrec 1)" '{"card":"c","issue":7,"step":"landed"}' "$(qrec 3)" > "$ST/cards.jsonl"
  r5=$(qrec 5); printf '%s\n' "$(qrec 6)" "${r5/T05/T04}" "$(sed 's/T05/T07/; s/picked/blocked/' <<<"$r5")" > "$ST/retried.jsonl"
  mkdir -p "$ST/archive" && awk 'BEGIN { for (i = 0; i < 4000; i++) printf "{\"card\":\"c20261101T000000-conveyor-belt-%d\",\"issue\":%d,\"step\":\"landed\"}\n", i, i }' > "$ST/archive/ended.jsonl"
  r2=$(qrec 2 ',"counts":{"P0":0,"P1":1,"P2":0,"P3":0},"visible":"no","proofLines":{"differs":1,"match":1,"none":0}'); r2=${r2/picked/review}
  jq -cn --arg ok "$r2" --arg bad "$(qrec 4 ',"later":1')" --arg gone "${r5/picked/deps}" '{line: 2, field: "proofLines", time: "2026-11-02T00:00:00Z", record: $ok},
    {line: 3, field: "later", time: "2026-11-02T00:00:00Z", record: $bad}, {line: 5, field: "rerun", time: "2026-11-02T00:00:00Z", record: $gone}' > "$ST/quarantined.jsonl"
  snapfeed "$T/$CASE/feed" || fail "the feed could not be made"
  fx_in '( whole && cards ) > "$T/$CASE/cards.out" 2> "$STUB/cards.err" || exit 1
    ( GITHUB=$T/$CASE/feed; whole && health ) > "$T/$CASE/health.out" 2> /dev/null || exit 2'
  [ "$RC" = 0 ] || fail "cards or health failed (exit $RC): $(cat "$STUB/cards.err" "$T/$CASE/run.out")"
  jq -e '.cards | any(.card == "c0-2")' "$T/$CASE/cards.out" > /dev/null || fail "cards left out the record its own check put back: $(cat "$T/$CASE/cards.out")"
  [ "$(jq -r .card "$ST/cards.jsonl" | tr '\n' ' ')" = 'c0-1 c0-2 c0-3 ' ] || fail "the accepted record is not back in the records at its time place: $(cat "$ST/cards.jsonl")"
  grep -qF 'a set-aside record of card c0-2 passes the record check now' "$STUB/cards.err" || fail "the check did not name the record it put back: $(cat "$STUB/cards.err")"
  grep -qF "a set-aside record of card c0-5 passes the record check now; it is back with the card's lines in $ST/retried.jsonl" "$STUB/cards.err" \
    || fail "the check did not name the record it put back in the retried file: $(cat "$STUB/cards.err")"
  [ "$(jq -c '[.card, .step]' "$ST/retried.jsonl" | tr '\n' ' ')" = '["c0-6","picked"] ["c0-5","picked"] ["c0-5","deps"] ["c0-5","blocked"] ' ] \
    || fail "the moved card's accepted record (c0-5 deps, 05:00) is not in the retried file before its card's later line (blocked, 07:00): $(cat "$ST/retried.jsonl")"
  [ "$(jq -sc 'map(.record | fromjson | .card)' "$ST/quarantined.jsonl")" = '["c0-4","c"]' ] \
    || fail "the quarantine does not hold only the refused record and the line with no time: $(cat "$ST/quarantined.jsonl")"
  jq -e '.quarantined | map(.line) == [3, 2]' "$T/$CASE/health.out" > /dev/null || fail "health does not name only the records still set aside: $(cat "$T/$CASE/health.out")"
}

# Bug (#2614): a record the check accepts now, of a card whose lines the archive run had moved to the archive, stayed
# set aside for good. It now joins its card's lines in the archive file that holds them (the newer
# file holds a line that names the card only inside another card's line, so it is not that file). A card that the
# ended list names but no archive file holds stays set aside, and is named. Bug (#2614, review): the ended list, which
# the Tests page and `history test` read for an archived card (testlines()), had no line of a test line put back, so
# its run stayed out of the test history; it gets the archive run's form of it, before its card's later landed line.
# Bug (#2614, review 2): it went to the end of the archive file, after its card's later landed line, and the rows gave
# that test step a negative time; it goes before that line. The file is written whole then, so a snapshot that noted
# its size before (archrecs() with the keys) reads it whole, not a cut gzip stream.
t_recputbackarch() {
  local a r6 t6
  setup '[]'; a=$ST/archive
  qrec 1 > "$ST/cards.jsonl"; r6=$(qrec 6); t6=$(qrec 6 ',"sec":3,"times":{"a.test.sh":3}' | sed 's/"picked"/"test"/; s/"ok"/"pass"/')
  mkdir -p "$a" && printf '%s\n' "$(sed 's/T06/T08/; s/picked/landed/' <<<"$r6")" "$(qrec 7 | sed 's/picked/landed/')" > "$a/ended.jsonl"
  printf '%s\n' "$(qrec 3)" "$r6" "$(sed 's/T06/T08/; s/picked/landed/' <<<"$r6")" | gzip -c > "$a/cards-2026-10.jsonl.gz"
  qrec 8 ",\"was\":{\"card\":\"c0-6\",\"step\":\"picked\"}" | gzip -c > "$a/cards-2026-11.jsonl.gz"
  jq -cn --arg r "$t6" --arg s "$(qrec 7)" '{line: 2, field: "times", time: "2026-11-02T00:00:00Z", record: $r},
    {line: 3, field: "cardKind", time: "2026-11-02T00:00:00Z", record: $s}' > "$ST/quarantined.jsonl"
  fx_in 'for f in "$ARCHIVE"/cards-*.jsonl.gz; do p_filekey "$f"; done > "$T/$CASE/keys" && putback && testlines | jq -sc "[.[] | select(.times != null) | .card]" \
    && archrecs "$T/$CASE/keys" | jq -sc "map(.step)"'
  [ "$RC" = 0 ] || fail "putback failed with an archived card's record set aside: $(cat "$T/$CASE/run.out")"
  [ "$(gzip -dc "$a/cards-2026-10.jsonl.gz" | jq -c '[.card, .step]' | tr '\n' ' ')" = '["c0-3","picked"] ["c0-6","picked"] ["c0-6","test"] ["c0-6","landed"] ' ] \
    || fail "the archived card's accepted record (test, 06:00) is not in the archive file that holds its lines before its card's later landed line (08:00): $(gzip -dc "$a/cards-2026-10.jsonl.gz")"
  grep -qxF '["picked","picked","test","landed","picked"]' "$T/$CASE/run.out" \
    || fail "archrecs, with the archive files' keys noted before the put-back rewrote one, did not read that file whole: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c '[.card, .step, .times]' "$a/ended.jsonl" | tr '\n' ' ')" = '["c0-6","test",{"a.test.sh":3}] ["c0-6","landed",null] ["c0-7","landed",null] ' ] \
    || fail "the ended list has no line of the archived card's test line put back, before its card's later landed line: $(cat "$a/ended.jsonl")"
  grep -qx '\["c0-6"\]' "$T/$CASE/run.out" || fail "testlines (the Tests page's history) left out the archived card's test run put back: $(cat "$T/$CASE/run.out")"
  [ "$(gzip -dc "$a/cards-2026-11.jsonl.gz" | wc -l)" = 1 ] || fail "the record went to an archive file that holds no line of its card: $(gzip -dc "$a/cards-2026-11.jsonl.gz")"
  [ "$(jq -sc 'map(.record | fromjson | .card)' "$ST/quarantined.jsonl")" = '["c0-7"]' ] \
    || fail "the quarantine does not hold only the record whose card no archive file holds: $(cat "$ST/quarantined.jsonl")"
  grep -qF "card c0-6 passes the record check now; it is back with the card's lines in $a/cards-2026-10.jsonl.gz" "$T/$CASE/run.out" \
    && grep -qF "card c0-7 passes the record check now, but the card's lines have left" "$T/$CASE/run.out" \
    || fail "putback did not name the record it put back in the archive, or the one it kept: $(cat "$T/$CASE/run.out")"
}

# Bug (#1791, review 2): the snapshot put the record back after snapcopy() had read the pushes, so a push line put back
# was in the card rows but not in the day's push count.
t_recputbacksnap() {
  local now r out
  setup '[]'; now=$(date -u +%FT%TZ)
  r="{\"card\":\"cP\",\"issue\":9,\"step\":\"picked\",\"time\":\"$now\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"\",\"reason\":\"\"}"
  echo "$r" > "$ST/cards.jsonl"
  r=${r/picked/pushed}; jq -cn --arg ok "${r%\}},\"head\":\"cP\"}" '{line: 2, field: "head", time: "2026-11-02T00:00:00Z", record: $ok}' > "$ST/quarantined.jsonl"
  snapfeed "$T/$CASE/feed" || fail "the feed could not be made"
  out=$(CONVEYOR_GITHUB=$T/$CASE/feed loop snapshot --fresh 2> "$T/$CASE/snap.err" | jq -c '.metrics.today.pushes.ok') && [ "$out" = 1 ] \
    || fail "the snapshot's push count of today is $out, not 1, with the push line it put back: $(cat "$T/$CASE/snap.err")"
  [ "$(jq -r .step "$ST/cards.jsonl" | tr '\n' ' ')" = 'picked pushed ' ] || fail "the push line is not back in the records: $(cat "$ST/cards.jsonl")"
}

# Bug (#2558): a set-aside record whose card's lines had left the records stays in $QUARANTINE, and each read of the
# records said its note again: one `retry` printed it 9 times, and every later command again. It is said once in all,
# and the entry stays set aside; a second such entry set aside later is said once too, and the first not again. The
# cases of the note set the record's card in the ended list, with no archive file that holds its lines: the one case
# where such a record stays set aside (#2614).
t_recmovedonce() {
  local r5 r6 n
  setup '[]'
  qrec 1 > "$ST/cards.jsonl"
  r5=$(qrec 5); r6=$(qrec 6); mkdir -p "$ST/archive" && printf '%s\n' "${r5/picked/blocked}" "${r6/picked/blocked}" > "$ST/archive/ended.jsonl"
  jq -cn --arg r "$r5" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  # Bug (#2558, review): a check whose stderr is /dev/null marked the note said, and
  # no reader ever saw it. Zygote passes caller descriptors via SCM_RIGHTS, so fd 2 stays /dev/null in the fork too.
  loop check > /dev/null 2>&1 || fail "a check with no stderr failed"
  jq -cn --arg r "$r6" '{line: 3, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$T/$CASE/q2"
  # Two engine subshells, each checking the records twice: the check each read of the records themselves makes (check()).
  fx_in '( check && check ) >> "$T/$CASE/1.err" 2>&1 && ( check && check ) >> "$T/$CASE/1.err" 2>&1 \
      || { echo "a check of the records failed with a moved record set aside"; exit 1; }
    [ "$(jq -sc "map(.record | fromjson | .card)" "$ST/quarantined.jsonl")" = "[\"c0-5\"]" ] \
      || { echo "the moved record left the quarantine: $(cat "$ST/quarantined.jsonl")"; exit 1; }
    cat "$T/$CASE/q2" >> "$ST/quarantined.jsonl"
    ( check && check ) >> "$T/$CASE/2.err" 2>&1 && ( check && check ) >> "$T/$CASE/2.err" 2>&1 \
      || { echo "a check of the records failed with two moved records set aside"; exit 1; }'
  [ "$RC" = 0 ] || fail "$(cat "$T/$CASE/run.out"): $(cat "$T/$CASE/1.err" "$T/$CASE/2.err" 2>/dev/null)"
  n=$(grep -cF "card c0-5 passes the record check now, but the card's lines have left" "$T/$CASE/1.err")
  [ "$n" = 1 ] || fail "four checks of the records, after one with no stderr, said the moved record's note $n times, not once: $(cat "$T/$CASE/1.err")"
  n=$(grep -cF "card c0-6 passes the record check now, but the card's lines have left" "$T/$CASE/2.err")
  [ "$n" = 1 ] && ! grep -qF 'card c0-5 ' "$T/$CASE/2.err" || fail "the second moved record was said $n times, not once, or the first was said again: $(cat "$T/$CASE/2.err")"
}

# Bug (#2609 slice 2): a snapshot build's stderr goes to a file (snapkeep, commands/snapshot.sh, which records a failed
# build's error), so a build whose caller's stderr is /dev/null no longer looked like one to
# qsay, and marked the moved record's note said: no reader ever saw it. A build with stderr then says it once.
t_recmovedsnapquiet() {
  local r5 n f=$T/$CASE/feed
  setup '[]'
  qrec 1 > "$ST/cards.jsonl"
  r5=$(qrec 5); mkdir -p "$ST/archive" && printf '%s\n' "${r5/picked/blocked}" > "$ST/archive/ended.jsonl"
  jq -cn --arg r "$r5" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  snapfeed "$f" || fail "the feed could not be made"
  CONVEYOR_GITHUB=$f loop snapshot --fresh > /dev/null 2>&1 || fail "a snapshot build with no stderr failed"
  [ ! -s "$ST/quarantined.jsonl.said" ] || fail "a snapshot build with stderr /dev/null marked the moved record's note said: $(cat "$ST/quarantined.jsonl.said")"
  CONVEYOR_GITHUB=$f loop snapshot --fresh > /dev/null 2> "$T/$CASE/err" || fail "the snapshot build with stderr failed: $(head -c 300 "$T/$CASE/err")"
  n=$(grep -cF "card c0-5 passes the record check now, but the card's lines have left" "$T/$CASE/err")
  [ "$n" = 1 ] || fail "the snapshot build with stderr, after one with none, said the moved record's note $n times, not once: $(cat "$T/$CASE/err")"
}

# Bug (#2558): $QUARANTINE.said kept the line of an entry put back, so the same record set aside again for its card's
# move was never said. A put-back keeps only the lines of the entries that stay, and removes the file with $QUARANTINE.
# Bug (#2558, review): a put-back that dropped the lines of the entries that stay said their notes again.
t_recsaidprune() {
  local r2 r5
  setup '[]'
  qrec 1 > "$ST/cards.jsonl"; r2=$(qrec 2); r5=$(qrec 5); mkdir -p "$ST/archive" && echo "${r5/picked/blocked}" > "$ST/archive/ended.jsonl"
  jq -cn --arg r "$r5" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  jq -cn --arg r "$r2" '{line: 3, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$T/$CASE/q2"
  fx_in '( check ) 2> "$T/$CASE/1.err" \
      || { echo "check failed with a moved record set aside: $(cat "$T/$CASE/1.err")"; exit 1; }
    grep -qF "card c0-5 " "$T/$CASE/1.err" \
      || { echo "the first read did not say the moved record'\''s note: $(cat "$T/$CASE/1.err")"; exit 1; }
    printf "%s\n" "stale 1" >> "$ST/quarantined.jsonl.said"
    cat "$T/$CASE/q2" >> "$ST/quarantined.jsonl"
    ( check ) 2> "$T/$CASE/2.err" \
      || { echo "check failed with a record to put back: $(cat "$T/$CASE/2.err")"; exit 1; }
    grep -qF "card c0-2 " "$T/$CASE/2.err" && ! grep -qF "card c0-5 " "$T/$CASE/2.err" \
      || { echo "the put-back did not name the record put back, or said the note of the record that stays again: $(cat "$T/$CASE/2.err")"; exit 1; }
    [ "$(wc -l < "$ST/quarantined.jsonl.said")" = 1 ] && ! grep -q stale "$ST/quarantined.jsonl.said" \
      || { echo "the put-back kept a said line of an entry that left the quarantine: $(cat "$ST/quarantined.jsonl.said")"; exit 1; }
    rm -f "$ST/archive/ended.jsonl"
    ( check ) 2> "$T/$CASE/3.err" \
      || { echo "check failed with the moved record now back: $(cat "$T/$CASE/3.err")"; exit 1; }'
  [ "$RC" = 0 ] || fail "$(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/quarantined.jsonl" ] && [ ! -e "$ST/quarantined.jsonl.said" ] || fail "the put-back of the last entry left \$QUARANTINE or its said file: $(ls "$ST")"
}

# Bug (#2558, review): two checks at once each read $QUARANTINE.said before either added the moved record's line, and
# both said its note. What must stay true: the note is said once. The other reader and writer: a second `conveyor.sh
# check`. The first is held at the weak point (its cksum of the entry's line: it has read the said lines, and not added
# its own); the second then runs until it approaches that file's lock (mkflock signals it), or ends.
t_recmovedrace() {
  local d=$T/$CASE r5 n evp held go
  setup '[]'
  qrec 1 > "$ST/cards.jsonl"; r5=$(qrec 5); mkdir -p "$ST/archive" && echo "${r5/picked/blocked}" > "$ST/archive/ended.jsonl"
  jq -cn --arg r "$r5" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  mkdir -p "$d/bin" && ev_open held && held=$evp && ev_pipe go && go=$evp || fail "the test's wrappers"
  printf '#!/usr/bin/env bash\n[ $# = 0 ] && [ -n "${HOLD:-}" ] && [ ! -e "$HOLD.done" ] || exec %q "$@"\nt=$(mktemp) && cat > "$t" || exit 1\n%s\n%q < "$t"; rc=$?; rm -f "$t"; exit $rc\n' \
    "$(command -v cksum)" 'if grep -q "\"field\":\"rerun\"" "$t"; then : > "$HOLD.done"; exec 3<> "$GO"; echo held > "$HOLD"; read -r -t 120 _ <&3; fi' "$(command -v cksum)" > "$d/bin/cksum" && chmod +x "$d/bin/cksum"
  (PATH=$d/bin:$PATH HOLD=$held GO=$go loop check > "$d/a.out" 2>&1; echo $? > "$d/a.rc"; ev_signal held) &
  ev_wait held && [ ! -s "$d/a.rc" ] || { printf 'go\n' 1<> "$go"; wait; fail "the first check never reached its cksum of the entry: $(cat "$d/a.out")"; }
  checkwait b7 7 "$ST/quarantined.jsonl.said" "$d/b" "$go" allow
  printf 'go\n' 1<> "$go"; wait
  [ "$(cat "$d/a.rc") $(cat "$d/b.rc")" = '0 0' ] || fail "a check failed: $(cat "$d/a.out" "$d/b.out")"
  n=$(cat "$d/a.out" "$d/b.out" | grep -cF "card c0-5 passes the record check now, but the card's lines have left")
  [ "$n" = 1 ] || fail "two checks at once said the moved record's note $n times, not once: $(cat "$d/a.out" "$d/b.out")"
}

# Bug (#1791, review 2): two checks at once shared the put-back's files ($STATE.qkeep among them). What must stay true:
# a refused record stays in $QUARANTINE, whatever another check does. The other writer: a second `conveyor.sh check`,
# whose first pass removed and wrote those files with no lock. The first check is held at the weak point (it has split
# the set-aside records under the records' lock and waits for $STATE.checked.lock, which this test holds); the second
# then runs its first pass, made to fail by an ended list it cannot read, and waits for the same lock. The first then
# put back the accepted record and removed $QUARANTINE, as its list of those to keep was gone. Real processes, as only
# two checks at once show it.
t_recputbackrace() {
  local d=$T/$CASE HL_GO=''
  setup '[]'
  printf '%s\n' "$(qrec 1)" "$(qrec 3)" > "$ST/cards.jsonl"
  jq -cn --arg ok "$(qrec 2)" --arg bad "$(qrec 4 ',"later":1')" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $ok},
    {line: 3, field: "later", time: "2026-11-02T00:00:00Z", record: $bad}' > "$ST/quarantined.jsonl"
  holdlock "$ST/cards.jsonl.checked.lock"
  checkwait a5 5 "$ST/cards.jsonl.checked.lock" "$d/a" "$HL_GO"
  mkdir -p "$ST/archive/ended.jsonl"
  checkwait b5 5 "$ST/cards.jsonl.checked.lock" "$d/b" "$HL_GO" allow
  rmdir "$ST/archive/ended.jsonl"; printf 'go\n' 1<> "$HL_GO"; wait
  [ "$(cat "$d/a.rc")" = 0 ] || fail "the first check failed (exit $(cat "$d/a.rc")): $(cat "$d/a.out")"
  [ "$(jq -r .card "$ST/cards.jsonl" | tr '\n' ' ')" = 'c0-1 c0-2 c0-3 ' ] || fail "the accepted record is not back in the records at its time place: $(cat "$ST/cards.jsonl")"
  [ "$(jq -sc 'map(.record | fromjson | .card)' "$ST/quarantined.jsonl" 2>&1)" = '["c0-4"]' ] \
    || fail "the refused record is not kept in the quarantine after a second check ran beside the put-back: $(cat "$ST/quarantined.jsonl" 2>&1); second check: $(cat "$d/b.out")"
}

# Bug (#1791, review 2): the put-back's first pass wrote three files even when every set-aside record was still
# refused. With the state folder made read-only after a first check, a second check that has nothing to put back must
# still pass, with no complaint that it cannot test the records.
t_recputbackread() {
  setup '[]'
  printf '%s\n' "$(qrec 1)" > "$ST/cards.jsonl"
  jq -cn --arg bad "$(qrec 4 ',"later":1')" '{line: 2, field: "later", time: "2026-11-02T00:00:00Z", record: $bad}' > "$ST/quarantined.jsonl"
  fx_in 'out=$(check 2>&1) || { echo "the first check failed: $out"; exit 1; }
    chmod a-w "$ST"; out=$(check 2>&1); rc=$?; chmod u+w "$ST"
    [ $rc = 0 ] && [ -z "$out" ] || { echo "a check with nothing to put back, in a read-only state folder, failed or wrote something (exit $rc): $out"; exit 2; }'
  chmod u+w "$ST" 2>/dev/null || :
  [ "$RC" = 0 ] || fail "$(cat "$T/$CASE/run.out")"
}

# Bug (#1791, review): what is set aside can change while the put-back waits for the records' lock (a quarantine()
# under that lock): a put-back that wrote $QUARANTINE from its read before the lock lost what was added. Another
# process holds the records' lock and adds an entry once the check approaches the lock (mkflock signals it): a real
# process, as only two processes at once show what the waiting one reads. The entry added is put back too, and with
# none left, $QUARANTINE is removed.
t_recputbacklock() {
  local d=$T/$CASE HL_GO=''
  setup '[]'
  printf '%s\n' "$(qrec 1)" "$(qrec 3)" > "$ST/cards.jsonl"
  jq -cn --arg ok "$(qrec 2)" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $ok}' > "$ST/quarantined.jsonl"
  holdlock "$ST/cards.jsonl" 'jq -cn --arg ok "$(qrec 4)" '\''{line: 3, field: "rerun", time: "2026-11-02T00:00:00Z", record: $ok}'\'' >> "$ST/quarantined.jsonl"'
  checkwait at9 9 "$ST/cards.jsonl" "$d/check" "$HL_GO"
  printf 'go\n' 1<> "$HL_GO"; wait
  [ "$(cat "$d/check.rc")" = 0 ] || fail "the check failed (exit $(cat "$d/check.rc")): $(cat "$d/check.out")"
  [ "$(jq -r .card "$ST/cards.jsonl" | tr '\n' ' ')" = 'c0-1 c0-2 c0-3 c0-4 ' ] || fail "the records do not hold both records put back, at their time place: $(cat "$ST/cards.jsonl")"
  [ ! -e "$ST/quarantined.jsonl" ] || fail "the quarantine file is left with nothing set aside: $(cat "$ST/quarantined.jsonl")"
}

# Self-heals entry h4cea65d8e5da. Bug it catches: a check that waited for the records' lock read $QUARANTINE again
# after the check that held the lock had put every record back and removed it, and exited 1. The holder of the lock
# removes the file as that first check does, once this check approaches the lock (real processes, as in
# t_recputbacklock): the check passes.
t_recputbackgone() {
  local d=$T/$CASE HL_GO=''
  setup '[]'
  printf '%s\n' "$(qrec 1)" "$(qrec 3)" > "$ST/cards.jsonl"
  jq -cn --arg ok "$(qrec 2)" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $ok}' > "$ST/quarantined.jsonl"
  holdlock "$ST/cards.jsonl" 'rm -f "$ST/quarantined.jsonl"'
  checkwait at9 9 "$ST/cards.jsonl" "$d/check" "$HL_GO"
  printf 'go\n' 1<> "$HL_GO"; wait
  [ "$(cat "$d/check.rc")" = 0 ] || fail "a check that waited while another put every set-aside record back failed (exit $(cat "$d/check.rc")): $(cat "$d/check.out")"
}

# Bug (#2614, review): the cards' lines can move while the put-back waits for the records' lock (`retry` to the retried
# file, the archive run to the archive), and a put-back that used its split from before the lock wrote their records
# back into the card records, so those cards looked open again. What must stay true: each record goes to where its
# card's lines are once the lock is taken. The other writers: the real movers, the archive run (archiverun(), its
# archwrite() under the records' lock) and moveout() (lib/issues.sh: a stopped card back in the queue, turnended(),
# lib/run.sh, with the same arguments; `retry` puts the set-aside records back itself before it moves), held after the
# archive run took the lock and before either moved a line; they move once the put-back has made its first split and
# waits for the lock. Real processes, as only two processes at once show what the waiting one reads.
t_recputbackmoved() {
  local d=$T/$CASE
  qmoved
  checkwait at9 9 "$ST/cards.jsonl" "$d/check" "$QM_GO"
  printf 'go\n' 1<> "$QM_GO"; wait
  [ "$(cat "$d/check.rc")" = 0 ] || fail "the check failed (exit $(cat "$d/check.rc")): $(cat "$d/check.out")"
  qmovedok "$d/check.out"
}
# The same for the snapshot's put-back (records.putback(), pylib/snapshot/records.py): its waited() signals the split
# event pipe, then waits for the lock as it does in the snapshot.
t_recputbackmovedpy() {
  local d=$T/$CASE evp split
  qmoved
  ev_open split && split=$evp || fail "the split event pipe"
  (PYTHONPATH=$SRC python3 -c 'import contextlib, sys, types
from pylib.snapshot import records
st, real = sys.argv[1], records.waited
@contextlib.contextmanager
def waited(*a, **k):
    with open(sys.argv[2], "w") as s:
        s.write("split\n")
    with real(*a, **k) as fd:
        yield fd
records.waited = waited
f = types.SimpleNamespace(state=st + "/cards.jsonl", st=st, locklimit=60, o={}, path={"QUARANTINE": st + "/quarantined.jsonl", "RETRIED": st + "/retried.jsonl"}.get)
sys.exit(0 if records.putback(f, sys.stderr) else 1)' "$ST" "$split" > "$d/py.out" 2>&1; echo $? > "$d/py.rc"; ev_signal split) &
  ev_wait split && [ ! -s "$d/py.rc" ] || { printf 'go\n' 1<> "$QM_GO"; wait; fail "the snapshot's put-back never waited for the records' lock: $(cat "$d/py.out")"; }
  printf 'go\n' 1<> "$QM_GO"; wait
  [ "$(cat "$d/py.rc")" = 0 ] || fail "the snapshot's put-back failed (exit $(cat "$d/py.rc")): $(cat "$d/py.out")"
  qmovedok "$d/py.out"
}

# A card whose build session fails after changing a file: its blocked line, with its kept patch, the files it changed,
# the end of what the session said and what it spent, checks.
t_recblocked() {
  local wt=$T/$CASE/cards/c7
  setup "[$(issue 7 2026-01-01)]"; echo 'echo two >> a.txt; echo "FAIL schema mismatch" >&2; exit 3' > "$STUB/build"
  git -C "$R" worktree add -q --detach "$wt" refs/heads/main || fail "c7's worktree could not be made"
  fx_in 'SEATCARD=7; wt=$CARDS/c7; cd "$R" && cardsettings "$wt.settings" && began c7 7 build || exit 1
    t=$(session "$wt" "Do it." build) && exit 2
    BLOCKCLASS=$(failclass "$t") block c7 7 "$wt" "build: $t"'
  [ "$RC" = 0 ] || fail "the blocked card step failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.issue == 7 and .step == "blocked") | [.kept != "", (.paths | length), (.tail | length > 0), (.spent | type == "object")] | tojson')" = '[true,1,true,true]' ] \
    || fail "the blocked line has no kept patch, files, tail or spent, so they went unchecked: $(st 'select(.step == "blocked")')"
  recok "$ST/cards.jsonl" "a blocked card"
}

# A card whose first test run fails a.test.sh's flaky, as does the run again, and main's run of it passes: its failed test
# line (cardland.sh cardfailed() / failline.sh failline()) with its failures, the end of the run's output, each case's verdict
# and main's run, then its passing run after the fix, checks. Bug it catches: no case above wrote a failed test line, so a
# field only that writer adds (failures, tail, verdicts, mainRun) went unchecked.
t_recfailed() {
  local wt=$T/$CASE/cards/c7
  setup "[$(issue 7 2026-01-01)]"
  git -C "$R" worktree add -q --detach "$wt" refs/heads/main && echo two >> "$wt/a.txt" && git -C "$wt" add -A || fail "c7's worktree"
  printf '%s\n' 'L=$CONVEYOR_TEST_LOG/run.log; echo "== a.test.sh"; echo "== a.test.sh" >> "$L"' \
    'if [ -e "$STUB/pass" ]; then echo "ok flaky"; echo "-- ok a.test.sh" >> "$L"; echo "TESTRUN cases=1 of=1" >> "$L"; exit 0; fi' \
    'echo "FAIL [flaky]: wrong"; echo "-- FAIL a.test.sh" >> "$L"; echo "TESTRUN cases=1 of=1" >> "$L"; exit 1' > "$STUB/test-cmd"
  printf '%s\n' 'L=$CONVEYOR_TEST_LOG/run.log; echo "== a.test.sh"; echo "== a.test.sh" >> "$L"; echo "ok flaky"; echo "-- ok a.test.sh" >> "$L"; echo "TESTRUN cases=1 of=1" >> "$L"' > "$STUB/mainrun-cmd"
  fx_in 'SEATCARD=7; c=c7 n=7 br="" wt=$CARDS/c7 own=1 sec=1 tmain="" repaired="" tfix=$TESTFIXES tbefore="" voids=0 fixed=0 MUTWHY="" MUTLINE="[]"; issue=$(jq -c ".[0]" "$STUB/issues.json")
    cd "$R" && record "$c" "$n" picked ok "{\"title\":\"title 7\"}" || exit 1
    tests "$wt"; rc=$?; [ "$rc" != 0 ] || exit 2
    BLOCKLEAVE=1 cardfailed || exit 3
    : > "$STUB/pass" && tests "$wt" && slowtests "$wt" && record "$c" "$n" test pass "$(passrec "$wt" 1 1)" || exit 4'
  [ "$RC" = 0 ] || fail "failed/passing test writer path failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "test" and .result == "fail") | [(.failures.files | length > 0), (.tail | length > 0), .verdicts[0].verdict, (.mainRun.sha | length > 0)] | tojson')" = '[true,true,"card",true]' ] \
    || fail "the failed test line has no failures, tail, verdicts or main's run, so they went unchecked: $(st 'select(.step == "test")')"
  [ "$(st 'select(.step == "test" and .result == "pass") | .result')" = pass ] || fail "the passing test line after the fix was not written: $(st 'select(.step == "test")')"
  recok "$ST/cards.jsonl" "a card whose test run failed"
}

# A card's test line when its change narrows the run (test.list args): its list is the changed tests, how many and by
# what. Written as card.sh writes a passing first run: testrec(), firstrun() and testlist.sh slowrec() of the run tests() made,
# through record().
t_reclist() {
  local wt=$T/$CASE/cards/c7
  setup '[]'
  mkdir -p "$R/lib" && echo x > "$R/lib/cartsum.js" && echo x > "$R/lib/cartsum.test.js" && git -C "$R" add -A && git -C "$R" commit -qm files || fail "main's files"
  printf '%s\n' 'echo "$*" > "$STUB/got"' > "$STUB/list-cmd"
  tune '.test.list = "args" | .test.command = "bash \"$STUB/list-cmd\""'
  git -C "$R" worktree add -q --detach "$wt" && echo y >> "$wt/lib/cartsum.js" && git -C "$wt" add -A || fail "the card's change could not be staged"
  fx_in 'wt=$CARDS/c7; cd "$CONVEYOR_MAIN" && tests "$wt" || exit 1
    record c7 7 test pass "$(jq -cn --argjson x "$(testrec "$wt" 0 1)" --argjson r "$(firstrun "$wt" pass)" --argjson s "$(slowrec "$wt")" "\$x + \$r + \$s")"'
  [ "$RC" = 0 ] || fail "the test step failed: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "test") | .list | tojson')" = '{"mode":"changed","files":1,"by":"name","reasons":{"lib/cartsum.test.js":"cov:lib/cartsum.js"}}' ] || fail "the test line has no list of the changed tests: $(cat "$ST/cards.jsonl")"
  recok "$ST/cards.jsonl" "a card's narrowed test run"
}

# The writers no card above reaches, each called as the engine calls it, on one card whose change speeds up f.test.sh:
# its test line, whose list is its own changed test file (testrec()), the speed-up check's bugproof line with its speed
# (speedproof.sh speedproof(): 10 CPU s on main's code, 4 now), a push its pre-push hook refuses (push(): kind check, naming the check) and
# the closed line of a card main already fixes (closed()).
t_recother() {
  local wt=$T/$CASE/cards/c7
  setup '[]'
  echo slow > "$R/f.test.sh" && git -C "$R" add f.test.sh && git -C "$R" commit -qm 'a slow test' || fail "main's file"
  tctimes f.test.sh 9 10 11
  # The file costs 10 CPU s on main's code (speedproof()'s run of it there, #1864) and 4 with the change.
  echo 'printf "TESTRUN sec\tf.test.sh\t1\t%s\n" "$(grep -q fast f.test.sh && echo 4 || echo 10)" > "$CONVEYOR_TEST_LOG/r"' > "$STUB/mainrun-cmd"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "push-checks: FAILED fast-checks" >&2; exit 1' > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push"
  git -C "$R" worktree add -q --detach "$wt" && echo fast > "$wt/f.test.sh" && git -C "$wt" add -A || fail "the card's change could not be staged"
  fx_in 'wt=$CARDS/c7; cd "$CONVEYOR_MAIN" && tests "$wt" || exit 1
    record c7 7 test pass "$(jq -cn --argjson x "$(testrec "$wt" 0 1)" --argjson r "$(firstrun "$wt" pass)" --argjson s "$(slowrec "$wt")" "\$x + \$r + \$s")"
    speedproof c7 "$wt" "{\"number\":7}" f.test.sh || exit 1
    push c7 7; closed c7 7 "$wt" "ALREADY-DONE: f.test.sh is fast"'
  [ "$RC" = 0 ] || fail "a writer failed: $(cat "$T/$CASE/run.out")"
  recsteps "the other writers" test bugproof push closed
  [ "$(st 'select(.step == "test") | .list | tojson')" = '{"mode":"changed","files":1,"by":"own","reasons":{"f.test.sh":"own"}}' ] || fail "the test line's list is not the card's own test file: $(st 'select(.step == "test")')"
  [ "$(st 'select(.step == "bugproof") | .speed | tojson')" = '{"file":"f.test.sh","before":10,"after":4,"fix":"sped up","into":[]}' ] \
    || fail "the bugproof line has no speed with both CPU numbers: $(st 'select(.step == "bugproof")')"
  # Bug it catches (#4535): speedproof() omitted integer sec on its bugproof record.
  jq -e 'select(.step == "bugproof") | .sec | (type == "number" and . == floor and . >= 0)' "$ST/cards.jsonl" >/dev/null \
    || fail "the speedproof bugproof line has no integer sec: $(st 'select(.step == "bugproof")')"
  [ "$(st 'select(.step == "push") | [.result, .kind, .check] | join(" ")')" = 'fail check fast-checks' ] || fail "the push line has no kind and check: $(st 'select(.step == "push")')"
  recok "$ST/cards.jsonl" "the other writers"
}

# Bug: the indexed split lookup resumed a plan the record check rejected on live line 3 (issue line 2).
t_splitunknownplan() {
  setup '[]'
  qrec 1 > "$ST/cards.jsonl"
  qrec 7 | jq -c '. + {step:"start", of:"file", plan:{cards:false, split:{verdict:"split", slices:[]}}}
    | ., (. + {card:"c8", zzzNew:1})' >> "$ST/cards.jsonl"
  fx_in 'checkpart || [ "$?" = 4 ] || exit 1
    splitmade() { echo "$1" > "$STUB/resumed"; echo "[]"; }
    CARDCTL="{\"rules\":{\"split\":\"off\"}}" splitcheck c7-7 7'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/resumed")" = c0-7 ] || fail "expected c0-7, not c8: $(cat "$T/$CASE/run.out" "$STUB/resumed")"
}

# A rewrite can replace a skipped line. Only a failure before dispatch permits a direct read.
t_recturncards() {
  setup '[]'
  qrec 6 ',"zzzNew":1' > "$ST/cards.jsonl"
  fx_in 'checkpart || [ "$?" = 4 ] || exit 1
    stdbkeeps && [ -z "$(turncards)" ] || exit 2
    qrec 6 > "$STATE"
    stdbkeeps && turncards | jq -e -s "map(.issue) == [6]" || exit 3
    unset TURNOPEN CONVEYOR_STDB_DIRECT
    cd "$T/$CASE" || exit 6
    CONVEYOR_STDB_SOCK=./missing
    turncards | jq -es "map(.issue) == [6]" || exit 5
    stdb_rpc() { return 1; }
    if turncards 2>"$T/$CASE/err"; then exit 4; fi
    grep -q "failed to answer turncards" "$T/$CASE/err"'
  [ "$RC" = 0 ] || fail "turncards missed a rewrite or mishandled a socket failure (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug (#2062): with no $STATE.checked file (a fresh state folder: no check has run yet), skipunknown() opened the file
# before its 2>/dev/null was set, so "No such file or directory" reached the stderr of each reader of the card records
# (recs(), turncards()). It passes its input through and writes nothing to stderr.
t_recnochecked() {
  setup "[]"
  rm -f "$ST/cards.jsonl.checked"
  fx_in 'printf "%s\n" "$(qrec 1)" "$(qrec 2)" | skipunknown 2> "$T/$CASE/err"'
  # cmp, not $(...): command substitution drops trailing newlines, so a blank line added after the records would pass.
  [ "$RC" = 0 ] && cmp -s <(qrec 1; qrec 2) "$T/$CASE/run.out" \
    || fail "skipunknown with no $ST/cards.jsonl.checked, given the records of c0-1 and c0-2, did not pass them through (exit $RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$T/$CASE/err" ] || fail "skipunknown with no $ST/cards.jsonl.checked, given the records of c0-1 and c0-2, wrote to stderr: $(cat "$T/$CASE/err")"
}

# Bug (#2015): a line refused only for a field or a step the record check does not know (a newer engine copy wrote it)
# was set aside by an older engine copy, out of the card records every reader reads, until a newer copy put it back.
# Now it stays in the records; the reader's copy (cards, as the snapshot) leaves it out, health counts it, and a line
# that is not JSON is still set aside. Also caught: a checked file another engine copy's check wrote last (it knows
# those names, so it counted none) made this copy trust its count and read the lines in its copy; the loop's pick,
# which reads the records themselves, took #6 as picked by its line of zzzNew; a newer snapshot's checked file of
# another engine copy hid the count from health; and records emptied since kept the old count in health.
t_recunknown() {
  local u5 u6
  setup "[$(issue 6 2026-01-01)]"
  u6=$(qrec 6 ',"zzzNew":1') u5=$(qrec 5); u5=${u5/picked/future}
  printf '%s\n' "$(qrec 1)" "$u6" "$u5" > "$ST/cards.jsonl"
  snapfeed "$T/$CASE/feed" "$STUB/issues.json" || fail "the feed could not be made"
  fx_in 'die() { echo "$*"; exit 1; }
    want="2 card records have fields or steps this engine does not know (newest 2026-11-01T06:00:00Z): a newer engine wrote them; this engine skips them"
    read_as() { # <what was done before>
      local out h
      out=$( ( whole && cards ) 2>&1 ) && [ "$(jq -c ".cards | map(.card)" <<<"$out")" = "[\"c0-1\"]" ] \
        || die "after $1, cards on records of c0-1, c0-6 (zzzNew) and c0-5 (step future) did not read c0-1 alone: $out"
      h=$( ( GITHUB=$T/$CASE/feed; whole && health ) 2>&1 ) && jq -e --arg w "$want" ".unknownRecords == {count: 2, newest: \"2026-11-01T06:00:00Z\", line: \$w}" <<<"$h" > /dev/null \
        || die "after $1, health on records of c0-1, c0-6 (zzzNew) and c0-5 (step future) does not count the 2 lines: $(jq -c .unknownRecords <<<"$h" 2>&1)"
      [ "$(jq -r .card "$ST/cards.jsonl" | tr "\n" " ")" = "c0-1 c0-6 c0-5 " ] \
        || die "after $1, a line of zzzNew or of step future left the records: $(cat "$ST/cards.jsonl" "$ST/quarantined.jsonl" 2>&1)"
    }
    out=$( ( check ) 2>&1 ) || die "the check stopped on a line of zzzNew and one of step future: $out"
    [ ! -e "$ST/quarantined.jsonl" ] || die "the check set aside a line of zzzNew or of step future: $(cat "$ST/quarantined.jsonl")"
    read_as "the check"
    # The loop'\''s pick: its check, then the queue read from the records themselves (READ is STATE, recs()).
    pick=$( ( check || exit 1; upnext "$(cat "$STUB/issues.json")" | jq -c "map(.number)" ) 2>&1 ) && [ "$pick" = "[6]" ] \
      || die "the pick on open #6, whose only line is c0-6 of zzzNew, did not queue #6: $pick"
    printf "%s\n%s\n" "$(head -n 1 "$ST/cards.jsonl.checked")" "{\"check\":\"1 1\",\"unknown\":{\"count\":0,\"newest\":null,\"lines\":[]}}" > "$ST/cards.jsonl.checked"
    read_as "a check of other record check rules that counted none"
    # Even a stale snapshot from this engine must not hide unknown records.
    for version in "1 1" "$(checkver)"; do
      printf "%s\n%s\n" "0 0 g1" "{\"check\":\"$version\",\"unknown\":{\"count\":0,\"newest\":null,\"lines\":[]}}" > "$ST/cards.jsonl.copy.checked" \
        && touch -t 209901010000 "$ST/cards.jsonl.copy.checked" || die "the stale check"
      read_as "a newer snapshot check with version $version that counted none"
    done
    echo "{\"card\":\"c0-7\",\"iss" >> "$ST/cards.jsonl"
    out=$( ( check ) 2>&1 ) || die "the check stopped on a line that is not JSON: $out"
    [ "$(jq -sc "map([.line, .field, .record])" "$ST/quarantined.jsonl" 2>&1)" = "[[4,\"(not JSON)\",\"{\\\"card\\\":\\\"c0-7\\\",\\\"iss\"]]" ] \
      || die "the line that is not JSON is not set aside alone: $(cat "$ST/quarantined.jsonl" 2>&1)"
    read_as "a line that is not JSON was set aside"
    : > "$ST/cards.jsonl"
    out=$( ( GITHUB=$T/$CASE/feed; whole && health ) 2>&1 ) && [ "$(jq -c .unknownRecords <<<"$out")" = null ] \
      || die "health on card records emptied since its last count of 2 did not drop the count: $(jq -c .unknownRecords <<<"$out" 2>&1)"'
  [ "$RC" = 0 ] || fail "$(cat "$T/$CASE/run.out")"
}

# Bug (#2039): an engine copy older than the one that wrote its records set aside card lines for cardKind, cacheFirst,
# before, a step it did not know and proofLines, so the status, the Board and the cost counts left those cards' steps
# out. Each line here has its field as the engine writes it: the picked line's kind and lane (pick.sh), a session's
# cacheFirst (session.sh), the run before the first review's start and test lines (cardland.sh pretest()) and a
# review's proofLines (card.sh). The check takes each one (it fails when the record check's known fields lack one), and the
# next read puts back each one set aside for that field, at its time place.
t_recenginefields() {
  local l=() r out
  setup '[]'
  l[0]=$(qrec 1 ',"title":"T1","created":"2026-10-30T00:00:00Z","cardKind":"followup","lane":2')
  r=$(qrec 2 ',"model":"m","effort":"high","usage":{"input":100,"write":5000,"write1h":0,"read":20000,"output":800},"cacheFirst":{"read":20000,"write":5000}')
  l[1]=${r/picked/build}
  r=$(qrec 3 ',"of":"test","before":"review"'); l[2]=${r/picked/start}
  r=$(qrec 4 ',"sec":3,"before":"review"'); l[3]=${r/\"picked\"/\"test\"}; l[3]=${l[3]/\"ok\"/\"pass\"}
  r=$(qrec 5 ',"counts":{"P0":0,"P1":1,"P2":0,"P3":0},"visible":"no","proofLines":{"differs":1,"match":1,"none":0}'); l[4]=${r/picked/review}
  printf '%s\n' "${l[@]}" > "$T/$CASE/lines"
  recok "$T/$CASE/lines" "the picked, build, start, test and review lines with cardKind, cacheFirst, before and proofLines"
  # c0-3's picked line stays in the records: a card's start line never comes before its picked line.
  printf '%s\n' "$(qrec 3)" "$(qrec 6)" > "$ST/cards.jsonl"
  jq -Rnc --argjson f '["cardKind","cacheFirst","step","before","proofLines"]' \
    '[inputs] | to_entries[] | {line: (.key + 1), field: $f[.key], time: "2026-11-02T00:00:00Z", record: .value}' < "$T/$CASE/lines" > "$ST/quarantined.jsonl"
  out=$(loop cards 2>&1) || fail "cards failed with the set-aside lines of cardKind, cacheFirst, step, before and proofLines: $out"
  # Whole records, not card ids: a second copy of c0-3's picked line in place of its start line has the same ids.
  printf '%s\n' "${l[0]}" "${l[1]}" "$(qrec 3)" "${l[2]}" "${l[3]}" "${l[4]}" "$(qrec 6)" | jq -c . > "$T/$CASE/want"
  [ "$(jq -c . "$ST/cards.jsonl" 2>&1)" = "$(cat "$T/$CASE/want")" ] \
    || fail "the lines set aside for cardKind, cacheFirst, step, before and proofLines are not back whole at their time place: $(cat "$ST/cards.jsonl")"
  [ ! -e "$ST/quarantined.jsonl" ] || fail "lines the check takes are still set aside: $(cat "$ST/quarantined.jsonl")"
}

# Self-heals entry he44bff9180ab. Bug it catches: cards() read jq/metrics.jq from the checkout as it ran, so a landing
# that moved the checkout's file since the engine's commit (RAN) paired the new rules with the old shell. It reads the
# file at RAN (jqran(), lib/paths.sh): here the commit's text is the one kept for RAN, and the checkout (CODE) holds a
# metrics.jq whose landed fails, as one that needs a def this shell does not give.
t_reccardsran() {
  local d=$T/$CASE/code x
  setup '[]'; qrec 1 > "$ST/cards.jsonl"
  mkdir -p "$d/jq" && for x in "$SRC"/*; do [ "${x##*/}" = jq ] || ln -s "$x" "$d/"; done && for x in "$SRC"/jq/*; do ln -s "$x" "$d/jq/"; done \
    && rm "$d/jq/metrics.jq" && echo 'def landed: error("the checkout'"'"'s metrics.jq");' > "$d/jq/metrics.jq" || fail "the moved checkout could not be made"
  fx_in 'JQRAN["$RAN:metrics.jq"]=$(<"$CODE/jq/metrics.jq") && CODE='"$d"' && cards | jq -c "[.landed, .open]"'
  [ "$(cat "$T/$CASE/run.out")" = '[0,1]' ] || fail "cards read metrics.jq from the moved checkout, not at the engine's commit: $(cat "$T/$CASE/run.out")"
}
