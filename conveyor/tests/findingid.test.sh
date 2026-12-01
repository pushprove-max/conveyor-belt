#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the id a review finding keeps across fix rounds (lib/donewhen.sh numbered(), rounded(), repeats()), and
# the self-heals entries a GO takes off after a fix moved their lines (fixedheals()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A finding was the same as an earlier one only when its first file:line and first six words were: lines added above
# the defect, or other words, made it look new after a fix that did not hold, and a finding whose lines the fix
# replaced was joined to whatever code now sat at that line. Each case calls the engine's own functions, as card.sh
# calls them around one fix round, on a worktree whose fix is a real git diff; no card runs.
# fid_eng runs engine functions in a subshell with lib/testrun.sh and the engine's NOTFINDING (and ROLLOUT, which it reads). fid_round makes the
# worktree $W, a.txt holding "line 1" to "line 20", and gives the first review's findings their ids (IDS) and the
# lines its fix session is told (FL); the edit is fix round 1, its git diff recorded with those ids; then the second
# review is written beside $W.
fid_eng() { # <commands>
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...)
  ( STATE=$T/$CASE/cards.jsonl; eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; . "$SRC/lib/testrun.sh"
    stdb() { :; }; REREVIEW='' REREVIEWALL=''; eval "$1" )
}
fid_round() { # <first review> <fix edit (a command run in the worktree)> <second review> [more files (a command run in the worktree)]
  W=$T/$CASE/w; mkdir -p "$W" "$W.rounds"
  git -C "$W" init -q && seq 1 20 | sed 's/^/line /' > "$W/a.txt" && (cd "$W" && eval "${4:-:}") && git -C "$W" add -A \
    && git -C "$W" -c user.name=t -c user.email=t@example.com commit -qm a || fail "the worktree could not be made"
  local old; old=$(git -C "$W" write-tree)
  printf '%s\n' "$1" 'VERDICT: NO-GO' > "$W.review"
  IDS=$(fid_eng 'numbered "$W"') && [ -n "$IDS" ] && FL=$(fid_eng 'fixlines "$W" "$IDS"') || fail "the first review's findings were not numbered: $IDS"
  (cd "$W" && eval "$2") && git -C "$W" add -A && git -C "$W" diff "$old" "$(git -C "$W" write-tree)" > "$W.rounds/1.diff" \
    && fid_eng 'rounded "$W" 1 "$IDS"' || fail "fix round 1 could not be recorded"
  printf '%s\n' "$3" 'VERDICT: NO-GO' > "$W.review"
}

# Bug: two lines added above the defect gave the same finding a new key, so it came back as new after its fix.
t_fidmoved() {
  fid_round '[P1] a.txt:10 the guard is wrong. Proof: line 10 reads x' '{ printf "new 1\nnew 2\n"; cat a.txt; } > a.new && mv a.new a.txt' \
    '[P1] a.txt:12 the guard is wrong. Proof: line 12 still reads x'
  [ "$(jq -r '[.id, .moved] | join(" ")' "$W.rounds/findings.jsonl")" = 'E1 a.txt:12' ] || fail "the finding's location was not followed through the diff: $(cat "$W.rounds/findings.jsonl")"
  grep -qx '  The fix moved its location to a.txt:12.' <<<"$(fid_eng 'rereview c "$W" 1')" || fail "the next review was not told where the finding is now"
  local rep; rep=$(fid_eng 'repeats "$W"')
  [ "$(jq -r '[.id, .rounds, .before] | join("|")' <<<"$rep")" = 'E1|1|[P1] a.txt:10 the guard is wrong. Proof: line 10 reads x' ] \
    || fail "a finding whose lines moved was not known as the one its fix round was told: $rep"
  # Recorded for the next round, it keeps its id and its first location and proof beside the later answer.
  IDS=$(fid_eng 'numbered "$W"'); : > "$W.rounds/2.diff"; fid_eng 'rounded "$W" 2 "$IDS"'
  [ "$(jq -sc 'map(select(.round == 2) | [.id, .line, .first.at, .first.line])' "$W.rounds/findings.jsonl")" \
    = '[["E1","[P1] a.txt:12 the guard is wrong. Proof: line 12 still reads x","a.txt:10","[P1] a.txt:10 the guard is wrong. Proof: line 10 reads x"]]' ] \
    || fail "the later record lacks the finding's id or its first location and proof: $(cat "$W.rounds/findings.jsonl")"
}

# Bug: a reviewer that worded the finding again, at another line, made it a new finding; its id names it, and the fix
# session is given that id.
t_fidreworded() {
  fid_round $'[P2] a.txt:5 a nit here\n[P1] a.txt:9 another bug' 'echo more >> a.txt' '[P2] [E1] a.txt:6 The name still reads badly. Proof: line 6'
  grep -qx 'E1 \[P2\] a.txt:5 a nit here' <<<"$FL" && grep -qx 'E2 \[P1\] a.txt:9 another bug' <<<"$FL" || fail "the fix session is not given the findings' ids: $FL"
  local rep; rep=$(fid_eng 'repeats "$W"')
  [ "$(jq -r '[.id, .level, .before] | join("|")' <<<"$rep")" = 'E1|P2|[P2] a.txt:5 a nit here' ] || fail "a reworded finding with its id was not the same finding: $rep"
  [ "$(fid_eng 'numbered "$W"' | jq -r .id)" = E1 ] || fail "the reworded finding did not keep its id"
}

# Bug (#2082): two LIMIT CONFLICT findings that quote the same listed line had the same key (its first six words), so a
# new conflict after the first one's fix took its id, and the loop stopped on a "repeat" in place of a fix round. The
# same conflict raised again still keeps its id.
t_fidlimitconflict() {
  local l='LIMIT CONFLICT: - Two changes that each pass alone can fail together on main.'
  fid_round "[P1] $l | empty queue -> wrong count" 'echo more >> a.txt' "[P1] $l | two cards -> missing card"$'\n'"[P1] $l | empty queue -> wrong count"
  local ids; ids=$(fid_eng 'numbered "$W"' | jq -r '[.id, .seen, (.line | split(" | ")[-1])] | join("|")')
  [ "$ids" = $'E2|false|two cards -> missing card\nE1|true|empty queue -> wrong count' ] \
    || fail "a new LIMIT CONFLICT on the same listed line did not get its own id, or the same one again lost its id: $ids"
}

# Bug: a listed decline quotes its finding, `Proof:` and a file:line with it, and the key reader stopped at that
# `Proof:`, short of the ` | ` that ends the listed line: two conflicts that quote one decline shared the quote's
# file:line and words as their key, so after a fix that left that line alone the new one took the old id (a repeat).
t_fidlimitquoted() {
  local l='LIMIT CONFLICT: - rare case (the finding: [P2] a.txt:3 slow path | twice. Proof: At a.txt:3: `line 3`)'
  fid_round "[P1] $l | empty queue -> wrong count. Proof: At a.txt:5: \`line 5\`" 'echo more >> a.txt' \
    "[P1] $l | two cards -> missing card. Proof: At a.txt:9: \`line 9 | x\`"$'\n'"[P1] $l | empty queue -> wrong count. Proof: At a.txt:5: \`line 5\`"
  local ids; ids=$(fid_eng 'numbered "$W"' | jq -r '[.id, .seen, .at] | join("|")')
  [ "$ids" = $'E2|false|a.txt:9\nE1|true|a.txt:5' ] \
    || fail "a new LIMIT CONFLICT quoting a decline with a proof took the old id, or its key came from the quote: $ids"
}

# Bug: a fix that replaced the finding's line left its key on that line, so a later finding there, about other code,
# was joined to it silently.
t_fidreplaced() {
  fid_round '[P1] a.txt:7 bad value. Proof: line 7' 'awk "NR == 7 {\$0 = \"something else\"} 1" a.txt > a.new && mv a.new a.txt' '[P1] a.txt:7 bad value. Proof: the new line 7'
  [ "$(jq -c '[.id, .location, .moved, .line]' "$W.rounds/findings.jsonl")" = '["E1","needs review",null,"[P1] a.txt:7 bad value. Proof: line 7"]' ] \
    || fail "a finding whose lines were replaced was not marked, or lost its first evidence: $(cat "$W.rounds/findings.jsonl")"
  grep -q '^  Its location needs review' <<<"$(fid_eng 'rereview c "$W" 1')" || fail "the next review was not told the location needs review"
  [ -z "$(fid_eng 'repeats "$W"')" ] && [ "$(fid_eng 'numbered "$W"' | jq -r .id)" = E2 ] || fail "a finding on the replaced line was joined to the earlier one"
}

# Bug: a fix that moved the finding's line unchanged (the diff removes it and adds it again) marked its location as
# needing review, as if the line were replaced, so the finding at its new place came back as new.
t_fidmovedline() {
  fid_round '[P1] a.txt:10 bad value. Proof: line 10' '{ sed 10d a.txt; sed -n 10p a.txt; } > a.new && mv a.new a.txt' '[P1] a.txt:20 bad value. Proof: line 20'
  grep -qx -- '-line 10' "$W.rounds/1.diff" && grep -qx -- '+line 10' "$W.rounds/1.diff" || fail "the fix (line 10 put last) did not show line 10 removed and added: $(cat "$W.rounds/1.diff")"
  [ "$(jq -c '[.id, .location, .moved]' "$W.rounds/findings.jsonl")" = '["E1",null,"a.txt:20"]' ] \
    || fail "a finding whose line 10 moved unchanged to line 20 was not followed there: $(cat "$W.rounds/findings.jsonl")"
}

# Bug (review of the move fix): moveto() looked for the moved line in its own file's diff alone, so a line moved
# unchanged to another file read as removed, and a GO took its open entry off the list (fixedheals()).
t_fidmovedfile() {
  fid_round '[P1] a.txt:10 bad value. Proof: line 10' 'sed 10d a.txt > a.new && mv a.new a.txt && echo "line 10" > b.txt' '[P1] b.txt:1 bad value. Proof: line 1'
  [ "$(jq -c '[.id, .location, .moved]' "$W.rounds/findings.jsonl")" = '["E1",null,"b.txt:1"]' ] \
    || fail "a finding whose a.txt:10 moved unchanged to b.txt:1 was not followed there: $(cat "$W.rounds/findings.jsonl")"
}

# Bug (self-heals list): moveto() read every line of a deleted file as removed, before it looked for the line among
# the added ones, so a fix that moved a.txt:10 into the existing b.txt and deleted a.txt made a GO take the open entry
# at a.txt:10 off the list (fixedheals()). A line of the deleted file that went nowhere, a.txt:5, still leaves it.
t_fidmovedgone() {
  fid_round $'[P1] a.txt:10 bad value. Proof: line 10\n[P2] a.txt:5 odd name. Proof: line 5' 'sed -n 10p a.txt >> b.txt && rm a.txt' \
    '[P1] b.txt:2 bad value. Proof: line 2' 'echo b > b.txt'
  grep -qx 'deleted file mode .*' "$W.rounds/1.diff" && grep -qx -- '+line 10' "$W.rounds/1.diff" || fail "the fix did not show a.txt deleted and line 10 added to b.txt: $(cat "$W.rounds/1.diff")"
  [ "$(jq -sc 'map([.id, .location, .moved])' "$W.rounds/findings.jsonl")" = '[["E1",null,"b.txt:2"],["E2","needs review",null]]' ] \
    || fail "after a.txt:10 moved into b.txt:2 and a.txt was deleted, the findings at a.txt:10 and a.txt:5 were not followed to b.txt:2 and needs review: $(cat "$W.rounds/findings.jsonl")"
  jq -cn --arg t "$(git -C "$W" rev-parse 'HEAD^{tree}')" '{finding: "[P3] a.txt:10 x. Proof: line 10", tree: $t}, {finding: "[P3] a.txt:5 y. Proof: line 5", tree: $t}' > "$W.rounds/heals.jsonl"
  jq -cn '{card: "c", from: "review", finding: "[P3] a.txt:10 x. Proof: line 10"}, {card: "c", from: "review", finding: "[P3] a.txt:5 y. Proof: line 5"}' > "$T/$CASE/selfheals.jsonl"
  local gone; gone=$(fid_eng 'SELFHEALS=$T/$CASE/selfheals.jsonl DOCSDRIFT=/dev/null fixedheals c "$W"')
  [ "$gone" = '["[P3] a.txt:5 y. Proof: line 5"]' ] \
    || fail "fixedheals c on entries at a.txt:10 (moved into b.txt:2) and a.txt:5 (gone) after a.txt was deleted did not take off a.txt:5 alone: $gone"
}

# Bug (review of the move fix): one added line with the text of two removed ones made both look moved, so the one the
# fix replaced was followed to the other's new place. a.txt:10 and a.txt:15 both read "line 10"; the fix moves 10 to
# the end and replaces 15: which one moved is not known, so a.txt:15 needs review.
t_fidmovedtwin() {
  fid_round '[P1] a.txt:15 bad value. Proof: line 15' "{ sed -e 10d -e '15s/.*/line 10 fixed/' a.txt; echo 'line 10'; } > a.new && mv a.new a.txt" \
    '[P1] a.txt:14 bad value. Proof: line 14' "sed 's/^line 15\$/line 10/' a.txt > a.new && mv a.new a.txt"
  [ "$(grep -cx -- '-line 10' "$W.rounds/1.diff")$(grep -cx -- '+line 10' "$W.rounds/1.diff")" = 21 ] \
    || fail "the fix (a.txt:10 put last, a.txt:15 replaced) did not show line 10 removed twice and added once: $(cat "$W.rounds/1.diff")"
  [ "$(jq -c '[.id, .location, .moved]' "$W.rounds/findings.jsonl")" = '["E1","needs review",null]' ] \
    || fail "a finding whose a.txt:15 the fix replaced was followed to the line its twin a.txt:10 moved to: $(cat "$W.rounds/findings.jsonl")"
}

# Bug: findings() read the id mark from the whole line, so a new finding whose text or proof quoted [E1] took E1's
# id: repeats() listed it as one that came back, and the fix session was told so (again(), FIXBACK). The id mark is
# only the one in the marks the line starts with.
t_fidproofquote() {
  fid_round '[P2] a.txt:1 a nit. Proof: line 1' 'true' '[P2] a.txt:3 The output quotes [E1]. Proof: line 3 shows [E1]'
  [ -z "$(fid_eng 'repeats "$W"')" ] && [ "$(fid_eng 'numbered "$W"' | jq -r '[.id, .seen] | join(" ")')" = 'E2 false' ] \
    || fail "a new finding that quotes [E1] in its text and proof was taken as E1 back: $(fid_eng 'numbered "$W"')"
}

# Bugs: a review's answers (a finding again, or `EARLIER: E1 holds`) were kept beside the first proof only when
# another fix ran; and a finding the review said holds kept its key from the round before, so when the next fix
# replaced its line, a later finding there, about other code, was joined to it.
t_fidheld() {
  fid_round $'[P1] a.txt:7 bad value. Proof: line 7\n[P2] a.txt:12 a nit' 'true' $'EARLIER: E1 holds\n[P2] [E2] a.txt:12 a nit still. Proof: line 12'
  [ "$(fid_eng 'answers "$W"' | jq -c 'map([.id, .answer, .first.at, .first.line])')" \
    = '[["E2","[P2] [E2] a.txt:12 a nit still. Proof: line 12","a.txt:12","[P2] a.txt:12 a nit"],["E1","holds","a.txt:7","[P1] a.txt:7 bad value. Proof: line 7"]]' ] \
    || fail "the review's answers were not given beside each finding's first location and proof: $(fid_eng 'answers "$W"')"
  # Fix round 2 is told E2 alone, and replaces line 7, E1's.
  local old; old=$(git -C "$W" write-tree); IDS=$(fid_eng 'numbered "$W"')
  (cd "$W" && awk 'NR == 7 {$0 = "other code"} 1' a.txt > a.new && mv a.new a.txt) && git -C "$W" add -A \
    && git -C "$W" diff "$old" "$(git -C "$W" write-tree)" > "$W.rounds/2.diff" && fid_eng 'rounded "$W" 2 "$IDS"' || fail "fix round 2 could not be recorded"
  ! grep -q '^E1 ' <<<"$(fid_eng 'rereview c "$W" 2')" || fail "the review after round 2 was told E1 as a finding round 2 was told to fix"
  printf '%s\n' '[P1] a.txt:7 bad value. Proof: the other code' 'VERDICT: NO-GO' > "$W.review"
  [ "$(fid_eng 'numbered "$W"' | jq -r .id)" = E3 ] && [ -z "$(fid_eng 'repeats "$W"')" ] || fail "a finding on the line that replaced a held finding's was joined to it: $(fid_eng 'numbered "$W"')"
}

# Bug: a finding at README.md:5 followed conveyor/README.md, another file of the same name, when the fix changed
# only that one, so the finding was marked as needing review.
t_fidsamename() {
  fid_round '[P1] README.md:5 wrong text. Proof: line 5' 'awk "NR == 5 {\$0 = \"new\"} 1" sub/README.md > r.new && mv r.new sub/README.md' \
    '[P1] README.md:5 wrong text. Proof: still' 'seq 1 9 > README.md && mkdir sub && cp README.md sub/'
  [ "$(jq -c '[.id, .moved, .location]' "$W.rounds/findings.jsonl")" = '["E1","README.md:5",null]' ] || fail "the finding followed another file of the same name: $(cat "$W.rounds/findings.jsonl")"
}

# Bug: moveto() gave null (the line was removed) when the diff removes a text more times than it adds it, so a GO
# (fixedheals()) took off the self-heals entry of a line that still stands. The fix moves a.txt:3 (guard) unchanged
# to the end and replaces the same text at a.txt:6: the diff removes guard twice and adds it once, so which one moved
# is not known and both entries stay. The entry at a.txt:9, whose unique line the fix replaced, still goes. The entry
# at b.txt:1 stays: two files end in that path (x/b.txt and y/b.txt), so which file it names is not known.
t_fidhealsmovedtwin() {
  W=$T/$CASE/w; mkdir -p "$W/x" "$W/y" "$W.rounds"
  local old ent='' f out
  printf '%s\n' one two guard four five guard seven eight nine > "$W/a.txt" && echo b > "$W/x/b.txt" && echo b > "$W/y/b.txt" \
    && git -C "$W" init -q && git -C "$W" add -A && old=$(git -C "$W" write-tree) || fail "the worktree could not be made"
  printf '%s\n' one two four five 'guard fixed' seven eight NINE guard > "$W/a.txt" && echo B > "$W/x/b.txt" && git -C "$W" add -A || fail "the fix could not be staged"
  [ "$(git -C "$W" diff "$old" "$(git -C "$W" write-tree)" | grep -cx -- '-guard')" = 2 ] || fail "the fix did not remove guard twice: $(git -C "$W" diff "$old")"
  for f in a.txt:3 a.txt:6 a.txt:9 b.txt:1; do
    ent+=$(jq -cn --arg f "[P3] $f the guard says too little. Proof: $f" '{card: "c0", from: "review", finding: $f}')$'\n'
    jq -cn --arg f "[P3] $f the guard says too little. Proof: $f" --arg t "$old" '{finding: $f, tree: $t}' >> "$W.rounds/heals.jsonl"
  done
  printf '%s' "$ent" > "$T/$CASE/selfheals.jsonl"
  out=$(fid_eng 'SELFHEALS=$T/$CASE/selfheals.jsonl DOCSDRIFT=$T/$CASE/none fixedheals c0 "$W"') || fail "fixedheals failed: $out"
  [ "$(jq -c 'map(capture("(?<p>[a-z./]+:[0-9]+)").p)' <<<"$out")" = '["a.txt:9"]' ] \
    || fail "after a fix that moved a.txt:3 (guard), replaced a.txt:6 (guard) and a.txt:9 and changed x/b.txt, fixedheals took off other entries than a.txt:9: $out"
}

# Bug: moveto() gave null for any removed line of a file the diff deletes, before it counted the removed and added
# lines, so a GO (fixedheals()) took off the self-heals entry of a line that only moved out of that file. The fix moves
# a.txt:3 (guard) unchanged into the existing h.txt, replaces the same text at a.txt:6 and moves the other lines into
# the existing r.txt, so Git shows a.txt as deleted: guard is removed twice and added once, so which one moved is not
# known and both entries stay. The entry at a.txt:1, whose unique line the fix dropped, still goes.
t_fidhealsmovedgone() {
  W=$T/$CASE/w; mkdir -p "$W" "$W.rounds"
  local old ent='' f out d
  printf '%s\n' one two guard four five guard seven > "$W/a.txt" && echo h > "$W/h.txt" && echo r > "$W/r.txt" \
    && git -C "$W" init -q && git -C "$W" add -A && old=$(git -C "$W" write-tree) || fail "the worktree could not be made"
  rm "$W/a.txt" && printf '%s\n' h guard > "$W/h.txt" && printf '%s\n' r two four five call seven > "$W/r.txt" \
    && git -C "$W" add -A || fail "the fix could not be staged"
  d=$(git -C "$W" diff "$old" "$(git -C "$W" write-tree)")
  { grep -qx -- '+++ /dev/null' <<<"$d" && [ "$(grep -cx -- '-guard' <<<"$d")" = 2 ] && [ "$(grep -cx -- '+guard' <<<"$d")" = 1 ]; } \
    || fail "the fix did not delete a.txt with guard removed twice and added once: $d"
  for f in a.txt:1 a.txt:3 a.txt:6; do
    ent+=$(jq -cn --arg f "[P3] $f the guard says too little. Proof: $f" '{card: "c0", from: "review", finding: $f}')$'\n'
    jq -cn --arg f "[P3] $f the guard says too little. Proof: $f" --arg t "$old" '{finding: $f, tree: $t}' >> "$W.rounds/heals.jsonl"
  done
  printf '%s' "$ent" > "$T/$CASE/selfheals.jsonl"
  out=$(fid_eng 'SELFHEALS=$T/$CASE/selfheals.jsonl DOCSDRIFT=$T/$CASE/none fixedheals c0 "$W"') || fail "fixedheals failed: $out"
  [ "$(jq -c 'map(capture("(?<p>[a-z./]+:[0-9]+)").p)' <<<"$out")" = '["a.txt:1"]' ] \
    || fail "after a fix that deleted a.txt, moved a.txt:3 (guard) to h.txt, replaced a.txt:6 (guard) and dropped a.txt:1, fixedheals took off other entries than a.txt:1: $out"
}

# Bug: the review line went to jq as one argument, and a long review (its full text in both reason and tail) passed
# Linux's 128 KiB limit for one argument, so jq could not start and the fix round kept no findings and no ids.
t_fidlongreview() {
  fid_round '[P1] a.txt:3 bad value. Proof: line 3' 'true' '[P1] a.txt:3 bad value. Proof: line 3 still'
  IDS=$(fid_eng 'numbered "$W"'); : > "$W.rounds/2.diff"
  local rv; rv=$(jq -cn --arg f '[P1] a.txt:3 bad value. Proof: line 3 still' '"[P1] a.txt:1 finding, \("x" * 650)" as $l
    | ([limit(100; repeat($l))] | join("\n")) as $r | {reason: $r, tail: $r, judge: {accepted: [{finding: $f, reason: "the judge kept it", cost: "small"}]}}')
  [ "${#rv}" -gt 131072 ] || fail "the review line is too short to pass the limit: ${#rv} bytes"
  fid_eng 'rounded "$W" 2 "$IDS" "$rv"' || fail "rounded failed on a review line of ${#rv} bytes"
  [ "$(jq -sc 'map(select(.round == 2) | [.id, .reason])' "$W.rounds/findings.jsonl")" = '[["E1","the judge kept it"]]' ] \
    || fail "a long review's fix round kept no finding or no judge reason: $(cut -c1-300 "$W.rounds/findings.jsonl")"
}

# Bug (#1590): a fix session was told nothing of what a returned finding means, so each fix made the same guess
# narrower and the reviewer found the next, narrower case. The fix session's prompt carries the rule (FIXBACK) when
# the engine's repeats() lists a finding that came back, and not when every finding is new. Both prompts are the ones
# cardfix() (card.sh) gives session() after a real review beside a worktree, its session stubbed to keep the prompt;
# no card runs.
# Bug caught: the prompts were made here with fixprompt() and the repeats given by hand, so cardfix() could drop its
# repeats from its fixprompt() call, or pass the findings in their place, and the case still passed.
# fid_fix <file>: $W.review is review 2; afterreview() and cardfix() follow it, and the fix prompt goes to <file>.
fid_fix() {
  rm -f "${T:?}/${CASE:?}/go"
  FXWT=$W afterrun "$(issue 7 2026-01-01)" 'pass=2' \
    'c=c7 n=7 rline="" fixed=0 sprompt="" br=""; session() { printf "%s\n" "$2" > "'"$1"'"; }; checked() { :; }; cardfix; echo "$go" > "$T/$CASE/go"'
  [ "$(cat "$T/$CASE/go" 2>/dev/null)" = next ] && [ -s "$1" ] || fail "cardfix() on the review '$(tr '\n' ' ' < "$W.review")' started no fix session: $AFTER $(cat "$T/$CASE/run.out")"
}
t_fidbackrule() {
  setup "[$(issue 7 2026-01-01)]"
  # A review with only a new finding goes first: the fix round its cardfix() records makes that finding a repeat.
  fid_round $'[P2] a.txt:5 a nit here\n[P1] a.txt:9 another bug' 'echo more >> a.txt' '[P1] a.txt:12 a new bug'
  fid_fix "$T/$CASE/fresh"
  grep -qx 'E3 \[P1\] a.txt:12 a new bug' "$T/$CASE/fresh" || fail "the new finding is not led by its own id: $(cat "$T/$CASE/fresh")"
  # Then a review that brings E1 back, with a new finding so the loop goes on (a review of repeats alone ends it).
  printf '%s\n' '[P2] [E1] a.txt:6 The name still reads badly. Proof: line 6' '[P1] a.txt:15 a third bug' 'VERDICT: NO-GO' > "$W.review"
  fid_fix "$T/$CASE/back"
  grep -qx 'E1 \[P2\] \[E1\] a.txt:6 .*' "$T/$CASE/back" || fail "the returned finding is not led by its id: $(cat "$T/$CASE/back")"
  # Each line of the rule is checked: the order to not narrow the guess, both actions it allows, and the reply it asks for.
  local l
  for l in 'Do not make the same guess' 'Either record the fact where it is written, so the reader no longer has to infer it' \
    'take the safe path (ask again, refuse, or keep both)' 'Say in your reply which of the two the fix did.'; do
    grep -qF "$l" "$T/$CASE/back" || fail "a fix session given a returned finding is not told '$l': $(cat "$T/$CASE/back")"
  done
  ! grep -qF 'Do not make the same guess' "$T/$CASE/fresh" || fail "a fix session given only new findings is told the returned-finding rule: $(cat "$T/$CASE/fresh")"
}

# sameclass() (donewhen.sh, issue 1950) on the review after fix round 1, whose fix changed a.txt alone; b.txt is a
# file the fix did not touch. sc_is <want> <review lines> writes that review and checks sameclass() prints <want>.
sc_is() { # <true|false> <review lines>
  local got; printf '%s\n' "$2" 'VERDICT: NO-GO' > "$W.review"; got=$(fid_eng 'sameclass "$W"')
  [ "$got" = "$1" ] || fail "sameclass after a fix of a.txt, on the review '$(tr '\n' ' ' < "$W.review")', printed '$got', not $1"
}
# Bug it catches: after a fix, new findings of one kind in the file the fix changed each got one more point fix, as
# the loop reacted only to a finding that came back. A declined line is no accepted finding, and a file the fix did not change does not count.
t_sameclassfile() {
  fid_round $'[P1] a.txt:3 bug one\n[P1] a.txt:9 bug two\n[P1] a.txt:12 bug three' 'echo more >> a.txt' '' 'echo b > b.txt'
  sc_is true $'[P2] a.txt:5 the same slip here\n[P2] a.txt:7 and the same slip there'
  sc_is false $'[P2] a.txt:5 the same slip here\nDECLINED: [P2] a.txt:7 and the same slip there\n[P2] b.txt:1 a slip in another file'
  sc_is false 'USER-VISIBLE: no'
}
# Bug it catches: a review after a fix with as many P0 and P1 findings as the review before it got point fixes again,
# though the fix did not lower them. Fewer of them, or none, is no same kind. The findings are in b.txt, which the fix did not change.
t_sameclasslevel() {
  fid_round $'[P1] a.txt:3 bug one\n[P0] a.txt:9 bug two' 'echo more >> a.txt' '' 'echo b > b.txt'
  sc_is true $'[P1] b.txt:1 a new bug\n[P1] b.txt:1 another new bug'
  sc_is false $'[P1] b.txt:1 a new bug\n[P2] b.txt:1 a nit'
  rm -f "$W.rounds/1.diff"; sc_is false $'[P1] b.txt:1 a new bug\n[P1] b.txt:1 another new bug' # no diff of the round: no mark
}

# Bug it catches: the fix session after a review that found more of the same kind was not told to remove the kind
# with one change (FIXCLASS), or the review line did not carry sameClass. Review 2 holds two P1 findings in a.txt,
# which fix round 1 changed; review 1, with no fix round before it, has no mark and its fix brief no FIXCLASS.
t_fidclassrule() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P1] a.txt:1 wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"
  printf '%s\n' '[P1] a.txt:2 another wrong word' '[P1] a.txt:3 a third wrong word' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.2"
  echo "$GO" > "$STUB/review.3"; echo 'echo "$RANDOM" >> a.txt; cp "$STUB/brief" "$STUB/brief.$(wc -l < "$STUB/sessions")"' > "$STUB/build"
  : > "$STUB/sessions"; loop run >/dev/null || fail "run exited non-zero" # loop: the mark is written on the review line by cardreview() and read by the next cardfix(), two passes of the real loop
  [ "$(st 'select(.step == "review") | .sameClass' | jq -sc .)" = '[null,true,null]' ] \
    || fail "after reviews 1 (no fix before it), 2 (two P1 findings in a.txt after a fix of a.txt) and 3 (GO), the review lines' sameClass is not [null,true,null]: $(st 'select(.step == "review") | {reason, sameClass}')"
  grep -qF 'make one change that' "$STUB/brief.3" && grep -qF 'Do not add a guard for each finding.' "$STUB/brief.3" \
    || fail "the fix brief after review 2 ('$(tr '\n' ' ' < "$STUB/review.2")') lacks the FIXCLASS text: $(cat "$STUB/brief.3" 2>&1)"
  ! grep -qF 'Do not add a guard for each finding.' "$STUB/brief.2" || fail "the fix brief after review 1 ('$(tr '\n' ' ' < "$STUB/review.1")'), whose line has no sameClass, holds the FIXCLASS text"
}
# Bug it catches: the record check (jq/check.jq) did not know sameClass, so the review line that held it was set aside
# and the next fix brief lost the mark; or it let a sameClass that is not true pass.
t_sameclasscheck() {
  local b='{"card":"c1","issue":1,"reason":"","result":"ok","sha":"","step":"review","time":"2026-11-01T00:00:00Z","tokens":{"claude":1,"codex":0}' bad
  bad=$(printf '%s\n' "$b,\"sameClass\":true}" "$b,\"sameClass\":false}" "$b,\"sameClass\":\"true\"}" "$b,\"sameClass\":null}" \
    | jq -Rrn -f "$SRC/jq/check.jq") || fail "the record check did not run"
  [ "$(cut -f1 <<<"$bad" | tr '\n' ' ')" = '2 3 4 ' ] || fail "the check does not pass sameClass true (line 1) and refuse false, a text and null (lines 2 to 4); it refused: $bad"
}
