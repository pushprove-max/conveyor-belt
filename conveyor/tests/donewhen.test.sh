#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Done-when check of a session's reply.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The Done-when check: a card that says it is done without showing each line of the issue's `## Done when` holds
# leaves the review to find the missing item. Most of its cases (dw*) each run one issue's card, side by side.
# A Done-when case's main and stubs: its one issue (a JSON object), the review prompt kept in $STUB/asked, and each
# session's reply read from $STUB/reply.<its number>. No case here checks a push, so the rule "Push when a card lands"
# that setup turns on is off, as it is by default (a card still lands on main, its landed line keeping its sha): the
# push was about a tenth of the processes a landing case starts.
DW=$'## Done when\n- the first thing\n- the second thing'
dwsetup() { # <issue json>
  setup "[$1]"
  jq -c '.rules.push = false' "$ST/control.json" > "$STUB/c.new" \
    && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > "$STUB/brief"; echo "$*" >> "$STUB/sessions"; . "$STUB/build"
r=$(cat "$STUB/reply.$(wc -l < "$STUB/sessions")" 2>/dev/null)
jq -cn --arg r "$r" '{type: "result", is_error: false, result: $r, usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}'
EOF
}
# dwsaid <issue> <jq update>: the owner's answer on <issue> after its card blocked, the update of its GitHub issue in
# the gh stub, $at a second after the blocked line.
dwsaid() {
  local at; at=$(st "select(.issue == $1 and .step == \"blocked\") | .time | fromdate + 1 | todate")
  [ -n "$at" ] && jq -c --argjson n "$1" --arg at "$at" "map(if .number == \$n then $2 else . end)" "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the owner's answer on #$1 could not be put in the gh stub"
}

# Bugs: a reply with every item met and real evidence fails; its D<n> lines not kept on the build line; the reviewer
# is not given the D<n> lines, or its `DONE-WHEN: D<n> holds` line is read as a finding; the snapshot (the Board's card detail) lacks a landed card's check.
t_dwland() {
  dwsetup "$(issue 7 2026-01-01 | jq -c --arg b "body of 7"$'\n\n'"$DW" '.body = $b')"
  # #7: every item met, with evidence that holds (a test file the change adds, a root file and its line): one
  # session, review, landed.
  echo 'mkdir -p lib && echo x > lib/t.test.sh && echo two >> a.txt' > "$STUB/build"
  printf 'Done.\n\n## Done when\nD1 met: lib/t.test.sh case one passes\nD2 met: a.txt:2 holds the second thing\n' > "$STUB/reply.1"
  printf '%s\n' 'DONE-WHEN: D1 holds' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review.1"
  loop run --only 7 >/dev/null || fail "run of #7 exited non-zero"
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ "$(st 'select(.issue == 7 and .step == "build") | .doneWhen | tojson')" = '{"items":2,"met":2,"failed":[]}' ] \
    || fail "a reply with every item and real evidence did not pass the check in one session: $(st 'select(.issue == 7 and .step == "build")')"
  # The build line keeps the reply's D<n> lines with their state: the pull request of Land as pr lists them.
  [ "$(st 'select(.issue == 7 and .step == "build") | .doneLines | tojson')" = '["D1 met: lib/t.test.sh case one passes","D2 met: a.txt:2 holds the second thing"]' ] \
    || fail "the build line does not carry the reply's D<n> lines: $(st 'select(.issue == 7 and .step == "build")')"
  [ "$(st 'select(.issue == 7 and .step == "review") | .result')" = GO ] && [ -n "$(st 'select(.issue == 7 and .step == "landed") | .sha')" ] \
    || fail "a DONE-WHEN holds line was read as a finding, or #7 did not land: $(st 'select(.issue == 7 and .step == "review")')"
  grep -q "^# The card's Done-when lines$" "$STUB/asked" && grep -qx 'D1 met: lib/t.test.sh case one passes' "$STUB/asked" \
    && grep -qx 'D2 met: a.txt:2 holds the second thing' "$STUB/asked" || fail "the reviewer was not given the D<n> lines: $(cat "$STUB/asked")"
  # The Board's card detail reads the last check from the snapshot: Landed today carries it.
  snap=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '.landed[] | select(.issue == 7) | .doneWhen' <<<"$snap")" = '{"items":2,"met":2,"failed":[]}' ] \
    || fail "the snapshot does not carry the landed card's Done-when check: $(jq -c '.landed | map({issue, doneWhen})' <<<"$snap")"
  # #305. Bugs: the Board's Done-when detail (each item's text, the build's D<n> line, the review's answer) is not kept,
  # or is carried in the snapshot (its size budget) instead of read on demand (history donewhen); a line keeping it is
  # refused by the record check.
  ! grep -q 'doneWhenItems\|doneWhenHolds\|case one passes' <<<"$snap" || fail "the snapshot carries the Done-when detail"
  recok "$ST/cards.jsonl" "#7's run"
  [ "$(loop history donewhen "$(st 'select(.issue == 7 and .step == "build") | .card')" | jq -c .items)" \
    = '[{"n":1,"text":"the first thing","builder":"D1 met: lib/t.test.sh case one passes","reviewer":"holds"},{"n":2,"text":"the second thing","builder":"D2 met: a.txt:2 holds the second thing","reviewer":null}]' ] \
    || fail "history donewhen does not give each item with its text, the build's line and the review's answer: $(loop history donewhen "$(st 'select(.issue == 7) | .card' | head -n 1)")"
}

# #305. Bugs: history donewhen takes the reviewer's answer from a review before the last check (an earlier round's), or
# drops a finding that names the item, or one past the reason's cut that only the tail keeps (c1's D10); a finding
# about D10 is given to D1 too; a finding the judge declined (a DECLINED line, c4) is shown as the reviewer's answer
# (#1444), or an OUTSIDE line is given to D2 as the judge's reason on it names D2 (#1444 review E4): an OUTSIDE line
# is the reviewer's, shown without the judge's reason; or one whose finding quotes ` (judge: ` before it names D1 loses
# D1, cut at that quote and not at the judge's own (review E8). c4's last review is a reused one: the judge's record of
# its OUTSIDE lines is on the line of the review it reuses, before the fix. The reader is called on record lines alone.
t_dwdetail() {
  setup '[]'
  jq -c . >> "$ST/cards.jsonl" <<'EOF'
{"card":"c1","issue":5,"step":"build","doneWhenItems":[{"n":1,"text":"old","said":"D1 met: old"}]}
{"card":"c1","issue":5,"step":"review","reason":"","doneWhenHolds":[1]}
{"card":"c1","issue":5,"step":"fix","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: a.test.sh case a"},{"n":2,"text":"two","said":null},{"n":10,"text":"ten","said":"D10 met: b.c:3"}]}
{"card":"c2","issue":6,"step":"review","reason":"","doneWhenHolds":[1,2,10]}
{"card":"c1","issue":5,"step":"review","reason":"[P1] D1's evidence: a.test.sh has no case a\n[P2] D10's evid","tail":"[P1] D1's evidence: a.test.sh has no case a\n[P2] D10's evidence: b.c:3 does not hold it","doneWhenHolds":[2]}
{"card":"c3","issue":7,"step":"build","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: old"}]}
{"card":"c3","issue":7,"step":"review","reason":"[P1] D1 is not met","doneWhenHolds":[]}
{"card":"c3","issue":7,"step":"fix","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: new"}]}
{"card":"c4","issue":8,"step":"build","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: c.test.sh case c"},{"n":2,"text":"two","said":"D2 met: d.sh:1"}]}
{"card":"c4","issue":8,"step":"review","time":"2026-01-01T00:00:00Z","result":"NO-GO","reason":"DECLINED: [P2] D1's case c misses a rare input (judge: a rare case)\nOUTSIDE: [P2] lib/x.sh:3 an old typo (judge: outside the change, and D2 does not need it)\nOUTSIDE: [P3] lib/review.sh:483 the suffix (judge: ...) hides D1's words (judge: main has it)\n[P1] D1's evidence: c.test.sh has no case c","judge":{"outside":[{"n":2,"finding":"[P2] lib/x.sh:3 an old typo","place":"outside","reason":"outside the change, and D2 does not need it"},{"n":3,"finding":"[P3] lib/review.sh:483 the suffix (judge: ...) hides D1's words","place":"outside","reason":"main has it"}]},"doneWhenHolds":[]}
{"card":"c4","issue":8,"step":"fix","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: c.test.sh case c"},{"n":2,"text":"two","said":"D2 met: d.sh:1"}]}
{"card":"c4","issue":8,"step":"review","result":"NO-GO","reused":"2026-01-01T00:00:00Z","reason":"DECLINED: [P2] D1's case c misses a rare input (judge: a rare case)\nOUTSIDE: [P2] lib/x.sh:3 an old typo (judge: outside the change, and D2 does not need it)\nOUTSIDE: [P3] lib/review.sh:483 the suffix (judge: ...) hides D1's words (judge: main has it)\n[P1] D1's evidence: c.test.sh has no case c","doneWhenHolds":[]}
{"card":"c5","issue":9,"step":"build","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: e.sh:1"}]}
{"card":"c5","issue":9,"step":"review","result":"NO-GO","reason":"OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1. (judge: on main))","judge":{"outside":[{"finding":"[P2] lib/review.sh:483 The suffix is ambiguous.","reason":"the text hides D1. (judge: on main)"}]},"doneWhenHolds":[]}
{"card":"c5","issue":9,"step":"fix","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: e.sh:1"}]}
{"card":"c5","issue":9,"step":"review","result":"NO-GO","reason":"OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1. (judge: on main)","judge":{"outside":[{"finding":"[P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1.","reason":"on main"}]},"doneWhenHolds":[]}
{"card":"c6","issue":10,"step":"build","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: e.sh:1"}]}
{"card":"c6","issue":10,"step":"review","result":"NO-GO","reason":"OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1. (judge: on main)","judge":{"outside":[{"finding":"[P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1.","reason":"on main"},{"finding":"[P2] lib/review.sh:483 The suffix is ambiguous.","reason":"the text hides D1. (judge: on main)"}]},"doneWhenHolds":[]}
{"card":"c7","issue":11,"step":"build","doneWhenItems":[{"n":1,"text":"one","said":"D1 met: e.sh:1"}]}
{"card":"c7","issue":11,"step":"review","result":"NO-GO","reason":"OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1. (judge: on main))\nOUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1. (judge: on main)","judge":{"outside":[{"finding":"[P2] lib/review.sh:483 The suffix is ambiguous.","reason":"the text hides D1. (judge: on main)"},{"finding":"[P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1.","reason":"on main"}]},"doneWhenHolds":[]}
EOF
  # c3's last check has no review after it: the review of the build before it is not its answer.
  [ "$(loop history donewhen c3 | jq -c .items)" = '[{"n":1,"text":"one","builder":"D1 met: new","reviewer":null}]' ] \
    || fail "history donewhen gave the last check a review from before it: $(loop history donewhen c3)"
  [ "$(loop history donewhen c1 | jq -c .items)" = '[{"n":1,"text":"one","builder":"D1 met: a.test.sh case a","reviewer":"[P1] D1'"'"'s evidence: a.test.sh has no case a"},{"n":2,"text":"two","builder":null,"reviewer":"holds"},{"n":10,"text":"ten","builder":"D10 met: b.c:3","reviewer":"[P2] D10'"'"'s evidence: b.c:3 does not hold it"}]' ] \
    || fail "history donewhen did not pair the last check with the review after it: $(loop history donewhen c1)"
  [ "$(loop history donewhen c4 | jq -c '.items | map(.reviewer)')" = "[\"OUTSIDE: [P3] lib/review.sh:483 the suffix (judge: ...) hides D1's words\\n[P1] D1's evidence: c.test.sh has no case c\",null]" ] \
    || fail "history donewhen gave the judge's words (a DECLINED line, or the reason on an OUTSIDE line, which alone names D2) as the reviewer's answer, or cut an OUTSIDE finding at the '(judge: ' it quotes: $(loop history donewhen c4)"
  # c5 (review E8 of the follow-up): its older review's judge record renders a line that starts with the latest's
  # OUTSIDE line, but cut before ` (judge: the text hides D1.`; the latest review's own record keeps D1 in the finding.
  [ "$(loop history donewhen c5 | jq -c '.items | map(.reviewer)')" = '["OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1."]' ] \
    || fail "history donewhen cut the latest review's OUTSIDE line by an older review's judge record, losing D1: $(loop history donewhen c5)"
  # c6 (review E1): c5's two records in one review, the one that keeps D1 first: reversing every record, not the
  # reviews, tried the second first and cut D1.
  [ "$(loop history donewhen c6 | jq -c '.items | map(.reviewer)')" = '["OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1."]' ] \
    || fail "history donewhen tried a review's judge records out of their order and cut D1: $(loop history donewhen c6)"
  # c7 (review E1 of #1444's follow-up): c6's two records in the other order, with both lines judged() writes. The
  # first record renders the longer line, which starts with the shorter one: tried first, it cut D1 from the shorter.
  [ "$(loop history donewhen c7 | jq -c '.items | map(.reviewer)')" = '["OUTSIDE: [P2] lib/review.sh:483 The suffix is ambiguous. (judge: the text hides D1."]' ] \
    || fail "history donewhen cut an OUTSIDE line by a record of the same review that renders a longer line, losing D1: $(loop history donewhen c7)"
  [ "$(loop history donewhen c9)" = '{"card":"c9","items":[]}' ] || fail "a card with no check is not an empty list: $(loop history donewhen c9)"
}

# Bugs: a missing D<n> line, an empty evidence, or an added TODO the reply hides (naming another file that ends in the
# same path) passes, or fails without that item named; a named file that is not there fails its item instead of being
# a note; indented bullets are not items; a failed check blocks at once, or sends no fix session.
t_dwfix() {
  # #8 (its bullets indented, one nested under another): a missing D3, an empty evidence and an added TODO named only
  # beside another file each fail by name, and a named root test file that is not there is a note; one fix session is told them,
  # and its reply passes: review, landed.
  dwsetup "$(issue 8 2026-01-02 | jq -c '.body = "## Done when\n  - the first thing\n    - a detail of it\n  - the second thing\n  - the third thing\n\n## Notes\n- not an item"')"
  echo "echo 'TODO later' >> a.txt" > "$STUB/build"
  printf '## Done when\nD1 met: none\nD2 met: missing.test.sh case_two passes\nThe TODO in other/a.txt is old.\n' > "$STUB/reply.1"
  printf 'The TODO in a.txt is left for a later card.\n\n## Done when\nD1 met: a.txt:2 holds the line\nD2 met: `git diff --cached a.txt` shows it\nD3 not met: no test here\n' > "$STUB/reply.2"
  echo "$GO" > "$STUB/review.1"
  loop run --only 8 >/dev/null || fail "run of #8 exited non-zero"
  [ "$(st 'select(.issue == 8 and .step == "build") | .doneWhen | [.items, .met, (.failed | sort | join(" | "))] | tojson')" \
    = '[3,1,"D1: met, with no evidence | D3: no `D3 met:` or `D3 not met:` line in the `## Done when` section that ends the reply | TODO added in a.txt is not named in the reply"]' ] \
    && [ "$(st 'select(.issue == 8 and .step == "build") | .doneWhen.notes | tojson')" = '["D2: names missing.test.sh, which is not in this worktree"]' ] \
    || fail "the failed items are not each named, or a missing file failed its item instead of being a note: $(st 'select(.issue == 8 and .step == "build") | .doneWhen')"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -q '^# The Done-when check failed' "$STUB/brief" && grep -qx -- '- D1: met, with no evidence' "$STUB/brief" \
    && grep -qx -- '- TODO added in a.txt is not named in the reply' "$STUB/brief" || fail "no one fix session told the failed items: $(cat "$STUB/brief")"
  [ "$(st 'select(.issue == 8 and .step == "fix") | [(.reason | startswith("the Done-when check failed: ")), .doneWhen] | tojson')" = '[true,{"items":3,"met":2,"failed":[]}]' ] \
    && [ -n "$(st 'select(.issue == 8 and .step == "landed") | .sha')" ] || fail "the fix line does not carry the second check, or #8 did not land: $(st 'select(.issue == 8)')"
}

# Bug (#2019): the Done-when fix session, a new one, was told to end its reply with the Done-when section "again" but
# never given the reply the check read, so it asked the owner what reply was meant. It gets that reply, cut to 4000
# characters, under its own heading, and is told to end with every item. The reply's character 4000 ends CUT-END-2019
# and LATE-TAIL-2019 follows it: a shorter cut loses the one, a longer cut keeps the other.
t_dwfixreply() {
  dwsetup "$(issue 8 2026-01-02 | jq -c '.body = "## Done when\n- the first thing\n- the second thing\n- the third thing"')"
  echo "echo one >> a.txt" > "$STUB/build"
  { echo 'MARKER-2019 the build reply'; printf 'x%.0s' $(seq 3960); printf 'CUT-END-2019LATE-TAIL-2019\n\n## Done when\nD1 met: a.txt:2\nD2 met: a.txt:2\n'; } > "$STUB/reply.1"
  printf '## Done when\nD1 met: a.txt:2\nD2 met: a.txt:2\nD3 met: a.txt:2\n' > "$STUB/reply.2"
  echo "$GO" > "$STUB/review.1"
  # loop: the fix session's brief is built inside checked() of a real card run; only its stub sees the whole prompt.
  loop run --only 8 >/dev/null || fail "run of #8 exited non-zero"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -q '^# The Done-when check failed' "$STUB/brief" \
    || fail "no Done-when fix session ran: $(cat "$STUB/sessions" 2>&1)"
  sed -n '/^## The reply the check read/,$p' "$STUB/brief" | grep -qx 'MARKER-2019 the build reply' \
    || fail "the fix brief does not hold the build's reply under '## The reply the check read': $(cat "$STUB/brief")"
  grep -q 'xCUT-END-2019$' "$STUB/brief" && ! grep -q 'LATE-TAIL-2019' "$STUB/brief" \
    || fail "the fix brief does not hold exactly the build reply's first 4000 characters: $(tail -c 300 "$STUB/brief")"
  ! grep -q 'section again' "$STUB/brief" && grep -q 'end your reply with the whole `## Done when` section, every item, not only the failed ones' "$STUB/brief" \
    || fail "the fix brief does not tell the session to end with every Done-when item: $(head -c 2000 "$STUB/brief")"
}

# Bugs: a second failure lands, or is reviewed; the snapshot (the Board's card detail) lacks a blocked card's check.
t_dwblock() {
  # #9: the fix session's reply fails too: blocked, with the item listed, and never reviewed.
  dwsetup "$(issue 9 2026-01-03 | jq -c --arg b "$DW" '.body = $b')"
  echo 'echo three >> a.txt' > "$STUB/build"
  printf '## Done when\nD1 met: a.txt:3\n' | tee "$STUB/reply.1" > "$STUB/reply.2"
  loop run --only 9 >/dev/null
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [ ! -e "$STUB/reviews" ] \
    && st 'select(.issue == 9 and .step == "blocked") | .reason' | grep -q '^the Done-when check failed again after its one fix session: D2: no `D2 met:`' \
    || fail "a second failure did not block #9 with the item named, before any review: $(st 'select(.issue == 9)')"
  # The Board's card detail reads the last check from the snapshot: Needs you carries it.
  snap=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '.needsYou.blocked[] | select(.issue == 9) | .doneWhen | [.items, .met, (.failed | length)]' <<<"$snap")" = '[2,1,1]' ] \
    || fail "the snapshot does not carry the blocked card's Done-when check: $(jq -c '.needsYou.blocked | map({issue, doneWhen})' <<<"$snap")"
}

# Bug (#466): a build that ends with a question for the owner and changes nothing is blocked with a reason that hides
# the question ("nothing to review"), or goes on to a fix session that answers it in the owner's place, or to review.
# The card is blocked at once with the question (its last paragraph, on one line) as its reason, with no fix or review.
t_dwasks() {
  local out rc
  dwsetup "$(issue 12 2026-01-06 | jq -c --arg b "$DW" '.body = $b')"
  echo : > "$STUB/build"
  printf 'I read the issue and changed nothing.\n\nShould the new word go in a.txt\nor in b.txt?\n' > "$STUB/reply.1"
  # loop: the block before any fix or review, and the hold after it, come from the card's real build and block steps
  loop run --only 12 >/dev/null
  [ "$(st 'select(.issue == 12 and .step == "blocked") | .reason')" = "build: the session changed nothing and asks the owner: Should the new word go in a.txt or in b.txt?" ] \
    || fail "#12 was not blocked with the build's question as its reason: $(st 'select(.issue == 12) | [.step, .reason] | join(" ")')"
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ ! -e "$STUB/reviews" ] && [ -z "$(st 'select(.issue == 12 and (.step == "review" or (.step == "start" and .of == "review")))')" ] \
    || fail "#12 had a fix session or a review after its question: $(wc -l < "$STUB/sessions") session(s), $(st 'select(.issue == 12) | .of // .step' | tr '\n' ' ')"
  # Bug (#466 review): the tree session() keeps before each session (<worktree>.before) was left in the cards folder.
  [ -z "$(find "$T/$CASE/cards" -maxdepth 1 -name '*.before' 2>/dev/null)" ] || fail "a .before file was left after the card ended: $(ls "$T/$CASE/cards")"
  # Bug (#2017): the blocked card left its issue unheld, so a retry built the issue again with no answer from the owner.
  [ "$(jq -c '.held' "$ST/control.json")" = '[12]' ] || fail "#12, blocked by its build's question, is not held: $(jq -c '.held' "$ST/control.json")"
  # Bug (#2017 review): the comment sent the owner to the Board's Queue, which releases the hold but leaves the card
  # blocked, so the picker still skipped #12. The Retry it names now (the owner's `retry`), once the owner answered in
  # the issue (a comment of the owner after the block: ownerdecided(), commands/retry.sh), must free both. Before that
  # answer it refuses with exit 2, naming --no-decision, and leaves #12 held and blocked (D1 of #2586).
  out=$(loop retry 12 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"waits for the owner's decision"*"\`conveyor.sh retry 12 --no-decision\`"* ]] && [ "$(jq -c '.held' "$ST/control.json")" = '[12]' ] \
    || fail "the owner's retry of #12 with no answer in the issue since its block did not refuse with exit 2 naming --no-decision, or freed #12: exit $rc: $out"
  dwsaid 12 '.comments = [{author: {login: "o"}, authorAssociation: "OWNER", createdAt: $at, body: "In a.txt."}]'
  loop retry 12 >/dev/null 2>&1 || fail "the owner's retry of #12 failed"
  [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] && [ -z "$(st 'select(.issue == 12 and .step == "blocked")')" ] \
    || fail "the owner's Retry left #12 held or blocked: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 12) | .step' | tr '\n' ' ')"
}

# Bug (#2017): a session that needs the owner's decision had no line to say so but a closing question, so a reply that
# writes `NEEDS-OWNER: <the decision>` before its `## Done when` section went on to a Done-when fix session that chose in
# the owner's place; and the blocked card left its issue unheld, so a Foreman's retry built it again with no answer.
t_dwneedsowner() {
  dwsetup "$(issue 14 2026-01-06 | jq -c --arg b "$DW" '.body = $b')"
  echo : > "$STUB/build"
  printf 'Changed nothing.\nNEEDS-OWNER: a.txt or b.txt\n\n## Done when\n- D1 not met: the owner decides\n- D2 not met: the owner decides\n' > "$STUB/reply.1"
  # loop: the block and the hold come from the card's real build, Done-when check and block steps, in their order
  loop run --only 14 >/dev/null
  [ "$(st 'select(.issue == 14 and .step == "blocked") | .reason')" = "build: the session changed nothing and waits for the owner's decision: a.txt or b.txt" ] \
    || fail "#14 (reply: Changed nothing. / NEEDS-OWNER: a.txt or b.txt / ## Done when) was not blocked with the owner's decision: $(st 'select(.issue == 14) | [.step, .reason] | join(" ")')"
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ ! -e "$STUB/reviews" ] \
    || fail "#14 had a fix session or a review after its NEEDS-OWNER line: $(wc -l < "$STUB/sessions") session(s), $(st 'select(.issue == 14) | .of // .step' | tr '\n' ' ')"
  [ "$(jq -c '.held' "$ST/control.json")" = '[14]' ] || fail "#14, blocked for the owner's decision, is not held: $(jq -c '.held' "$ST/control.json")"
  # The issue comment tells the owner to answer in the issue and free it on the Board (t_dwasks proves its Retry
  # does), not to run the `retry` command.
  grep -qF "Blocked: the session waits for the owner's decision" "$STUB/comments" 2>/dev/null \
    && grep -qF "Answer in this issue, then click Retry on its card in Needs you on the Board" "$STUB/comments" && ! grep -q retry "$STUB/comments" \
    || fail "#14's block comment does not tell the owner to answer in the issue and free it on the Board, or names retry: $(cat "$STUB/comments" 2>&1)"
  # The owner has not answered: the Foreman gives the card back with --no-decision, which leaves the question's hold
  # (47ca20993, #2723: a retry not the owner's releases that hold only after the owner's answer, and not with --no-decision).
  local out; out=$(CONVEYOR_RETRYBY=foreman loop retry 14 --no-decision 2>&1) || fail "the Foreman's retry 14 --no-decision failed: $out"
  # Bug (review): a retry that exits 0 but leaves the card blocked, or frees #14, passed, as the one-session check below
  # holds for a blocked card too. The card must be given back (no blocked record) with the hold in place.
  [ -z "$(st 'select(.issue == 14 and .step == "blocked")')" ] && [ "$(jq -c '.held' "$ST/control.json")" = '[14]' ] && [[ $out == *"issue #14 is held, and stays held"* ]] \
    || fail "the Foreman's retry 14 --no-decision left #14 blocked or freed its hold: held $(jq -c '.held' "$ST/control.json"), $(st 'select(.issue == 14) | .step' | tr '\n' ' '), output: $out"
  # With no --only (which waits for its issue), the run ends when it has nothing to pick.
  # loop: a turn's own pick, after the retry gave the card back, is what must leave the held issue alone
  loop run >/dev/null
  [ "$(wc -l < "$STUB/sessions")" = 1 ] || fail "a turn of the loop after the Foreman's retry built the held #14 again: $(wc -l < "$STUB/sessions") session(s)"
}

# Bug (#2017): the rules make a reply end with its `## Done when` section, so a question comes just before it; asks()
# read the section's last D<n> line, found no question, and the card went on to a fix session in the owner's place.
# A reply that is only that section, or has no question before it, asks nothing.
# Bug (#2017): a `NEEDS-OWNER: <the decision>` line just before that section was not read. It is read only as the last
# line before the section, with a decision (its spaces trimmed), the last of two; not with no decision, nor followed
# by more text, nor inside the section.
t_asksdw() {
  setup '[]'; mkdir -p "$T/$CASE/cards"; git -C "$R" worktree add -q --detach "$T/$CASE/cards/c0-1" || fail "the worktree"
  local reply out
  for reply in $'I changed nothing.\n\nShould the word go in a.txt\nor in b.txt?\n\n## Done when\n- D1 not met: I ask first\n' \
    $'I changed nothing.\n\n## Done when\n- D1 not met: is it a.txt or b.txt?' $'## Done when\n- D1 not met: which file?\n' \
    $'Changed nothing.\n  NEEDS-OWNER:  a.txt or b.txt  \n\n## Done when\n- D1 not met: the owner decides\n' \
    $'NEEDS-OWNER: a.txt\nNEEDS-OWNER: b.txt or c.txt?\n' $'Changed nothing.\nNEEDS-OWNER:\n\n## Done when\n- D1 not met: x\n' \
    $'NEEDS-OWNER: a.txt or b.txt\n\nI will wait.\n' $'## Done when\n- D1 not met: NEEDS-OWNER: a.txt\n'; do
    jq -cn --arg r "$reply" '{type: "result", is_error: false, result: $r}' > "$T/$CASE/cards/c0-1.out"
    fx_in 'treeof "$CONVEYOR_CARDS/c0-1" > "$CONVEYOR_CARDS/c0-1.before" && asks "$CONVEYOR_CARDS/c0-1"'
    case $reply in
      *'b.txt?'$'\n\n'*) out=$'Should the word go in a.txt or in b.txt?' ;;
      *'  NEEDS-OWNER:  a.txt or b.txt  '*) out='NEEDS-OWNER: a.txt or b.txt' ;;
      *'NEEDS-OWNER: b.txt or c.txt?'*) out='NEEDS-OWNER: b.txt or c.txt?' ;;
      *) out='' ;;
    esac
    # Bug (#2017 review): only the text was checked when asks() found a question, but ownerwait() acts on it only when
    # asks() exits 0; so a question must exit 0, and no question must exit non-zero.
    [ "$(cat "$T/$CASE/run.out")" = "$out" ] && { { [ -n "$out" ] && [ "$RC" = 0 ]; } || { [ -z "$out" ] && [ "$RC" != 0 ]; }; } \
      || fail "asks() on the reply <$reply> gave exit $RC and <$(cat "$T/$CASE/run.out")>, not <$out>"
  done
  # Bug (#2017 review): ownerwait() skipped every card of issue 0, so a split part with no GitHub issue that waits for
  # the owner's decision lost its reason to nochange()'s. Only a main-red fix card is skipped (nochange() runs its cases
  # again); another card of issue 0 is blocked with the decision and holds nothing.
  jq -cn '{type: "result", is_error: false, result: "Changed nothing.\nNEEDS-OWNER: a.txt or b.txt\n"}' > "$T/$CASE/cards/c0-1.out"
  jq -cn '{reds: [{card: "c0-1", push: null}]}' > "$ST/mainred.json"
  fx_in 'treeof "$CONVEYOR_CARDS/c0-1" > "$CONVEYOR_CARDS/c0-1.before" && ownerwait c0-1 0 "$CONVEYOR_CARDS/c0-1" build'
  [ "$RC" = 0 ] && [ -z "$(st 'select(.step == "blocked")' 2>/dev/null)" ] \
    || fail "ownerwait() on main-red card c0-1 (reply NEEDS-OWNER: a.txt or b.txt) blocked it, not left it to nochange(): exit $RC, $(cat "$T/$CASE/run.out")"
  echo '{"reds": []}' > "$ST/mainred.json"
  fx_in 'ownerwait c0-1 0 "$CONVEYOR_CARDS/c0-1" build'
  [ "$RC" != 0 ] && [ "$(st 'select(.card == "c0-1" and .step == "blocked") | .reason')" = "build: the session changed nothing and waits for the owner's decision: a.txt or b.txt" ] \
    && [ "$(jq -c '.held' "$ST/control.json")" = '[]' ] \
    || fail "ownerwait() on issue-0 card c0-1 (reply NEEDS-OWNER: a.txt or b.txt) did not block it with the decision, or held something: exit $RC, held $(jq -c '.held' "$ST/control.json"), $(st 'select(.card == "c0-1") | [.step, .reason] | join(" ")' 2>&1), $(cat "$T/$CASE/run.out")"
}

# Bug (#2017 review): a card with no GitHub issue (a split part, a Tests page card) blocked because its session waits
# for the owner was given back by the next pick (testpick(), its one retry), so a new build chose in the owner's place.
# Its two owner reasons stay blocked; a block whose reason only quotes that text after another reason is still retried.
# It blocks 3 cards in a row, so blockrun (lib/blockrun.sh, 3 by default) is off: else the last pick prints `wait`.
t_dwnoissue() {
  setup '[]'; mkdir -p "$ST/testactions"; local why c
  jq -c '.rules.blockrun = 0' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record"
  for why in "build: the session changed nothing and waits for the owner's decision: a.txt or b.txt" \
    'fix: the session changed nothing and asks the owner: a.txt or b.txt?' 'build: it failed: the session changed nothing and asks the owner: x?'; do
    jq -cn '{cards: [{file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", card: null}]}' > "$ST/testactions/cards.json"
    OWHY=$why fx_in 'c=$(locked pick "" "" "[]") && c=${c%% *} && echo "$c" && append "$(line "$c" 0 blocked ok "$(jq -cn --arg r "$OWHY" "{reason: \$r}")")"'
    c=$(head -n 1 "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $c == c*-0 ]] || fail "the card with no issue was not picked and blocked ($why): $(cat "$T/$CASE/run.out")"
    fx_in 'locked pick "" "" "[]"'
    case $why in
      *'it failed'*) [ -n "$(jq -r --arg c "$c" 'select(.card == $c and .step == "blocked") | .card' "$ST/retried.jsonl" 2>/dev/null)" ] \
        || fail "card $c, blocked with <$why>, was not given back once: $(cat "$T/$CASE/run.out")" ;;
      *) [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] && [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = blocked ] \
        || fail "card $c, blocked with <$why>, was given back and built again before the owner answered: $(cat "$T/$CASE/run.out")" ;;
    esac
  done
}

# Bug (#466): a fix session that changes nothing and only asks the owner a question is not caught: the build's change
# is still in the worktree, so it reads as a change, and the fixes inside donewhen.sh checked() never looked. Here the Done-when
# fix asks: the card is blocked with its question, with no review.
t_dwfixasks() {
  dwsetup "$(issue 13 2026-01-07 | jq -c --arg b "$DW" '.body = $b')"
  echo '[ "$(wc -l < "$STUB/sessions")" != 1 ] || echo two >> a.txt' > "$STUB/build" # the build changes a.txt, the fix nothing
  printf 'Done.\n' > "$STUB/reply.1"
  printf 'Which file should I edit?\n' > "$STUB/reply.2"
  loop run --only 13 >/dev/null
  [ "$(st 'select(.issue == 13 and .step == "blocked") | .reason')" = "fix: the session changed nothing and asks the owner: Which file should I edit?" ] \
    && [ "$(wc -l < "$STUB/sessions")" = 2 ] && [ ! -e "$STUB/reviews" ] \
    || fail "#13's fix question did not block it before any review: $(wc -l < "$STUB/sessions") session(s), $(st 'select(.issue == 13) | [.step, .reason] | map(strings) | join(" ")' | tr '\n' ,)"
}

# Bugs (#466): asks() reads a Claude reply only, so a Codex or OpenCode builder's question goes on to review; and it
# counts a change already in the worktree before the session (a fix after a NO-GO) as the session's. asks()
# (lib/donewhen.sh) is called on one worktree with each builder's stream in <worktree>.out, as checked() calls it.
t_asksreply() {
  setup '[]'
  local w=$T/$CASE/w q
  git -C "$R" worktree add -q --detach "$w" && echo earlier >> "$w/a.txt" && git -C "$w" add -A || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...)
  # asks() reads the reply with lastreply() (lib/followups.sh), which the engine sources beside lib/testrun.sh.
  # shellcheck source=/dev/null
  q=$( ( STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"; . <(sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh")
    treeof "$w" > "$w.before" || exit 1 # session() keeps this before each session: here, with the earlier change staged
    jq -cn '{type: "item.completed", item: {type: "agent_message", text: "I changed nothing.\n\nWhich file should I edit?"}}' > "$w.out"; asks "$w" || echo 'codex: none'
    jq -cn '{type: "step_start"}, {type: "text", part: {text: "I changed nothing.\n\nWhich file, a.txt or b.txt?"}}, {type: "step_finish"}' > "$w.out"; asks "$w" || echo 'opencode: none'
    # R19: one step whose reply is in two text parts: the question is both parts, not the last part alone.
    jq -cn '{type: "step_start"}, {type: "text", part: {text: "Should I edit a.txt"}}, {type: "text", part: {text: "or b.txt?"}}, {type: "step_finish"}' > "$w.out"; asks "$w" || echo 'opencode parts: none'
    echo more >> "$w/a.txt"; ! asks "$w" || echo 'asked after a change' ) ) || fail "asks() could not be run"
  [ "$q" = $'Which file should I edit?\nWhich file, a.txt or b.txt?\nShould I edit a.txt or b.txt?' ] \
    || fail "asks() did not read a Codex and an OpenCode question past an earlier change, read an OpenCode step's last text part alone, or read one after a change: $q"
}

# Bug: a rebuild after a landing conflict goes to review unchecked, with the build's D<n> lines.
t_dwrebase() {
  # #11: the landing conflicts and the rebuild's reply has no D<n> line: the rebase line carries the failed check, one
  # fix session is told the items, and the review after it gets that session's D<n> lines, not the build's.
  # landconflict() (lib/cardland.sh) on card c7 as card() holds it when land() says its change no longer applies to
  # main, with no card run: its worktree (fx_wt) with the build's change, the build's D<n> lines kept for the review
  # (<worktree>.donewhen), main's a.txt then changed. What the review after it is shown is reviewseen()'s (lib/card.sh).
  dwsetup "$(issue 11 2026-01-05 | jq -c --arg b "$DW" '.body = $b')"
  echo 'if grep -q "^# Landing conflict" "$STUB/brief"; then printf "ONE\nfive\n" > a.txt; fi' > "$STUB/build"
  echo 'Rebuilt.' > "$STUB/reply.1"; printf '## Done when\nD1 met: a.txt holds five\nD2 met: a.txt:2 after the rebuild\n' > "$STUB/reply.2"
  fx_wt 'echo five >> a.txt' b.txt b
  echo ONE > "$R/a.txt"; git -C "$R" commit -qam other || fail "main could not be moved"
  fx_in 'cd "$R" || exit 3; n=11 c=c7 br="" wt=$CARDS/c7
    issue=$(gh issue view 11 --json number,title,body,labels,milestone) || exit 3
    printf "D1 met: a.txt holds five\nD2 met: a.txt:1 is the build\n" > "$wt.donewhen"; git -C "$wt" diff --cached --binary --no-renames > "$wt.patch" || exit 3
    sprompt="the card prompt" t="rebase onto main conflicts: CONFLICT (content): Merge conflict in a.txt"
    was="" res=GO ended="{}" rebased="" ported="" ups="" dec="" left="" tfix="" caught="" pass=1 rounds=0 docs="" docpass="" kept="" parsecheck="" fin="" finend="{}" kp="" why="" old="" err=""
    go=end; landconflict; echo "$go $rebased" > "$T/$CASE/go"; reviewseen "$wt" proof > "$T/$CASE/seen"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/go")" = "next 1" ] || fail "#11's landing conflict after a GO was not rebuilt and sent to review (exit $RC): $(cat "$T/$CASE/go" "$T/$CASE/run.out" 2>&1)"
  [ "$(st 'select(.issue == 11 and .step == "rebase") | .doneWhen | [.items, .met, (.failed | length)] | tojson')" = '[2,0,2]' ] && [ "$(wc -l < "$STUB/sessions")" = 2 ] \
    && [ "$(st 'select(.issue == 11 and .step == "fix") | .doneWhen | tojson')" = '{"items":2,"met":2,"failed":[]}' ] \
    || fail "the rebuild's reply was not checked, or not fixed by one session: $(st 'select(.issue == 11)')"
  grep -qx 'D2 met: a.txt:2 after the rebuild' "$T/$CASE/seen" && ! grep -q 'is the build' "$T/$CASE/seen" || fail "the review after the rebuild had stale D<n> lines: $(cat "$T/$CASE/seen")"
}

# dwchecked() (lib/donewhen.sh), the Done-when part of donewhen.sh checked(), called on one worktree as donewhen.sh checked() calls it after
# a build whose reply is in <worktree>.out, with the steps around it stubbed: record() appends the line with the
# fields the record check needs, session() is the one fix session (its reply $STUB/reply.2, one line in
# $STUB/sessions), block() keeps its reason in $STUB/blocked. Then reviewseen() (lib/card.sh, with its heading
# DONEWHENREVIEW from lib/prompts.sh, lastreply() from lib/followups.sh, and no commit trailers) writes what the review is shown to <worktree>.seen. A
# whole card run of this cost the case about 4 CPU s more; dwland and dwfix land one.
dwcall() { # <worktree> <issue json> <the build session's fields>
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...), DWFIX (the fix
  # prompt's heading, which dwfix checks) by donewhen.sh dwchecked()
  # testpaths() (lib/issues.sh, with names() of lib/prompts.sh), which donewhen() asks, is loaded as the loop (commands/run.sh) loads it.
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/prompts.sh" && . "$SRC/lib/issues.sh" || exit 1
    STATE=$ST/cards.jsonl DWFIX='# The Done-when check failed'; . "$SRC/lib/testrun.sh"
    eval "$(sed -n "/^ASSUMEDREVIEW='/,/'\$/p; /^DONEWHENREVIEW='/,/'\$/p" "$SRC/lib/prompts.sh"; sed -n '/^reviewseen() {/,/^}/p' "$SRC/lib/card.sh"; sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh")"
    trailerview() { :; }
    record() { local x=${5:-}; [ -n "$x" ] || x='{}'
      jq -c --arg c "$1" --argjson i "$2" --arg s "$3" --arg r "$4" \
        '{card: $c, issue: $i, step: $s, result: $r, sha: "", reason: "", time: "2026-01-06T00:00:00Z", tokens: {claude: 0, codex: 0}} + .' <<<"$x" >> "$STATE"; }
    began() { :; }
    block() { echo "$4" > "$STUB/blocked"; }
    session() { echo "$3" >> "$STUB/sessions"; jq -cn --rawfile r "$STUB/reply.2" '{type: "result", is_error: false, result: $r}' > "$1.out"; echo '{"model":"m"}'; }
    dwchecked c1 "$(jq .number <<<"$2")" "$1" "$2" prompt build "$3" || exit 1
    reviewseen "$1" proof > "$1.seen" )
}

# Bugs: a named file that is not there (a bare root name too, or two on one line) fails its item, or is not a note
# shown to the review; the record check takes notes that are not a list of strings (it sets that line aside).
t_dwnotes() {
  # #12: a pytest case after a missing path, a missing name with a one-letter extension and a :line, and one with no
  # :line and a one-letter extension (beside an e.g., which names no file), a missing path with no extension and a
  # :line, an absolute path outside the worktree, and a TODO added in a file whose name git quotes in a diff header are
  # each noted by name, not failed; the TODO fails, the fix reply names it (beside an i.e.), and the card goes on.
  setup '[]'
  local w=$T/$CASE/w
  git -C "$R" worktree add -q --detach "$w" \
    && (cd "$w" && mkdir -p src && echo all: > src/Makefile && echo int > x.c && echo int > ok.h && echo 'TODO later' > café.py) || fail "the worktree could not be made"
  jq -cn --arg r "$(printf '## Done when\nD1 met: tests/missing.py::test_case passed\nD2 met: missing.c:1\nD3 met: lib/Makefile:1\nD4 met: %s:1 passes\nD5 met: y.c implements the requirement, e.g. as asked\n' "$STUB/x.py")" \
    '{type: "result", is_error: false, result: $r}' > "$w.out"
  printf 'The TODO in café.py stays.\n\n## Done when\nD1 met: tests/missing.py::test_case and tests/gone.py passed\nD2 met: x.c:1\nD3 met: src/Makefile:1\nD4 met: x.c:1 holds\nD5 met: x.c and ok.h implement it, i.e. as asked\n' > "$STUB/reply.2"
  dwcall "$w" "$(issue 12 2026-01-06 | jq -c '.body = "## Done when\n- one\n- two\n- three\n- four\n- five"')" '{"model":"m"}' \
    || fail "dwchecked blocked #12 or failed: $(cat "$STUB/blocked" 2>&1)"
  [ "$(wc -l < "$STUB/sessions")" = 1 ] && [ ! -e "$STUB/blocked" ] || fail "#12 did not have one fix session, or was blocked: $(cat "$STUB/blocked" 2>&1)"
  [ "$(st 'select(.issue == 12 and .step == "build") | .doneWhen | [.items, .met, (.failed | sort | join(" | "))] | tojson')" \
    = '[5,5,"TODO added in café.py is not named in the reply"]' ] \
    && [ "$(st 'select(.issue == 12 and .step == "build") | .doneWhen.notes | join(" | ")')" = "D1: names tests/missing.py, which is not in this worktree | D2: names missing.c, which is not in this worktree | D3: names lib/Makefile, which is not in this worktree | D4: names $STUB/x.py, which is not in this worktree | D5: names y.c, which is not in this worktree" ] \
    || fail "a file reference was not noted, failed its item, or a quoted-name TODO slipped past the check: $(st 'select(.issue == 12 and .step == "build") | .doneWhen')"
  # The fix reply still names two missing files on one line: the card is not blocked for them, and the review is shown
  # a note for each.
  [ "$(st 'select(.issue == 12 and .step == "fix") | .doneWhen | tojson')" = '{"items":5,"met":5,"failed":[],"notes":["D1: names tests/gone.py, which is not in this worktree","D1: names tests/missing.py, which is not in this worktree"]}' ] \
    && grep -qx 'Note: D1: names tests/missing.py, which is not in this worktree' "$w.seen" && grep -qx 'Note: D1: names tests/gone.py, which is not in this worktree' "$w.seen" \
    || fail "#12's fix reply did not pass with its missing file as a note shown to the review: $(st 'select(.issue == 12)') $(cat "$w.seen")"
  recok "$ST/cards.jsonl" "#12's build and fix lines"
  local bad; bad=$(jq -c 'select(.issue == 12 and .step == "fix") | .doneWhen.notes = false' "$ST/cards.jsonl"); echo "$bad" >> "$ST/cards.jsonl"
  # A refused line is set aside (#157), not passed: it leaves the records for the quarantine, named by its field.
  local n; n=$(wc -l < "$ST/cards.jsonl")
  loop check >/dev/null 2>&1 && jq -se --argjson n "$n" 'last | .line == $n and .field == "doneWhen"' "$ST/quarantined.jsonl" >/dev/null \
    && ! grep -qF '"notes":false' "$ST/cards.jsonl" || fail "the record check took doneWhen notes that are not a list of strings: $(cat "$ST/quarantined.jsonl" 2>&1)"
}

# Bugs: an issue with no `## Done when` is checked, or its reviewer is given Done-when lines; its build line loses the
# session's model, tokens and stats (with no Done-when file, the reply's D<n> lines read as two JSON arrays, which jq's
# --argjson refuses, and the line was written bare, the loop's log showing only jq's own error: the build and fix lines
# of the cards the engine files, which have no Done-when, were left unpriced on the Board, issue 452).
t_dwnone() {
  # #10: no `## Done when`: no check and no fix session, and the card goes on (an issue with no such section lands in
  # the landing cases of other files, issue() giving none).
  setup '[]'
  local w=$T/$CASE/w
  git -C "$R" worktree add -q --detach "$w" && echo four >> "$w/b.txt" || fail "the worktree could not be made"
  jq -cn '{type: "result", is_error: false, result: "Done."}' > "$w.out"
  dwcall "$w" "$(issue 10 2026-01-04)" '{"model":"m","usage":{"read":999},"tokens":{"claude":5}}' 2> "$STUB/run.err" \
    || fail "dwchecked blocked #10 or failed: $(cat "$STUB/blocked" "$STUB/run.err" 2>&1)"
  [ ! -e "$STUB/sessions" ] && [ "$(st 'select(.issue == 10) | select(has("doneWhen"))')" = '' ] \
    || fail "an issue with no Done when section was checked, or had a fix session: $(st 'select(.issue == 10)')"
  [ "$(st 'select(.issue == 10 and .step == "build") | .model == "m" and .usage.read == 999 and .tokens.claude > 0')" = true ] && ! grep -q 'invalid JSON text' "$STUB/run.err" \
    || fail "the build line of an issue with no Done when section lost the session's fields: $(st 'select(.issue == 10 and .step == "build")') $(cat "$STUB/run.err")"
  ! grep -q "Done-when lines" "$w.seen" || fail "the reviewer of #10 was given Done-when lines"
}

# The reply check counts a TODO or [VERIFY] marker as added only when the change adds more lines holding it than it
# removes. Bugs: a line holding one moved from one file to another fails a reply that does not name it (a split of a
# file then costs fix sessions); a new line holding TODO passes unnamed. The check is the engine's own donewhen()
# (lib/donewhen.sh), called on a card's worktree with the build's edit in it and the session's reply in <worktree>.out,
# as checked() calls it after each build: three card runs cost the case about 13 CPU s, for that one function.
t_movedmarker() {
  setup '[]'
  printf 'TODO later\n' > "$R/t.txt"; printf '[VERIFY] the limit\n' > "$R/v.txt"; git -C "$R" add t.txt v.txt; git -C "$R" commit -qm markers
  local k
  marked() { # <issue> <the build's edit>: the check of a reply that names no file, on a worktree of main with that edit
    local w=$T/$CASE/cards/c$1
    git -C "$R" worktree add -q --detach "$w" && (cd "$w" && eval "$2") || { echo "the worktree of #$1 could not be made"; return; }
    jq -cn '{type: "result", is_error: false, result: "Done.\n\n## Done when\nD1 met: the change holds it"}' > "$w.out"
    # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...)
    # testpaths() (lib/issues.sh, with names() of lib/prompts.sh) and lastreply() (lib/followups.sh), which donewhen() asks, are loaded as the loop (commands/run.sh) loads them.
    ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/prompts.sh" && . "$SRC/lib/issues.sh" || exit 1
      STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"; eval "$(sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh")"; donewhen "$w" "$(issue "$1" 2026-01-01 | jq -c '.body = "## Done when\n- the thing"')" | jq -c 'del(.detail)' ) || echo "the check of #$1 failed to run"
  }
  k=$(marked 7 "rm t.txt; echo 'TODO later' > t2.txt"); [ "$k" = '{"items":1,"met":1,"failed":[]}' ] || fail "a TODO line moved to another file failed the reply check: $k"
  k=$(marked 8 ": > v.txt; echo '[VERIFY] the limit' > v2.txt"); [ "$k" = '{"items":1,"met":1,"failed":[]}' ] || fail "a [VERIFY] line moved to another file failed the reply check: $k"
  k=$(marked 9 "echo 'TODO again' > n.txt"); [ "$(jq -c .failed <<<"$k")" = '["TODO added in n.txt is not named in the reply"]' ] || fail "a new TODO line passed the reply check unnamed: $k"
}

# #876. Bug: a D<n> line with a bracketed tag before its colon (`D1 met [uncertain: not run]: ...`), as the card rules
# invite a session to tag what it did not verify, is not read, so the item fails as having no line and the card is
# blocked. The untagged forms are read as before. DONEWHEN (lib/donewhen.sh) is run as donewhen.sh donewhen() runs it.
t_dwtagged() {
  setup '[]'
  local out r=$'Done.\n\n## Done when\nD1 met [uncertain: not run]: evidence in a.txt\nD2 not met [likely]: why\nD3 met: plain evidence\nD4 not met: plain why\nD5 met [likely]:'
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...)
  out=$( ( STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"
    jq -c --arg r "$r" --argjson m '[]' --arg wt "$T/$CASE" "$DONEWHEN" <<<"$(jq -cn '{body: "## Done when\n- one\n- two\n- three\n- four\n- five"}')" ) ) \
    || fail "the Done-when check failed to run"
  [ "$(jq -c '{met, failed}' <<<"$out")" = '{"met":[1,3],"failed":["D5: met, with no evidence"]}' ] \
    || fail "a tagged D<n> line was not read as its state, or an untagged one changed: $out"
  [ "$(jq -c '[.detail[].said]' <<<"$out")" = '["D1 met [uncertain: not run]: evidence in a.txt","D2 not met [likely]: why","D3 met: plain evidence","D4 not met: plain why","D5 met [likely]:"]' ] \
    || fail "the D<n> lines the review sees lost their text or tag: $out"
}

# Bug (#1903): an issue in the old inline form ("Done when: <a>; and <b>") gave DONEWHEN nothing, so a reply that
# answered only D1 was not checked at all. Its 2 items are now read (dwinline, lib/issueform.sh) and the missing D2
# fails; an issue with no Done-when text at all is still checked for nothing.
t_dwinline() {
  setup '[]'
  local out r=$'Done.\n\n## Done when\nD1 met: evidence in a.txt'
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...)
  out=$( ( STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"
    jq -c --arg r "$r" --argjson m '[]' --arg wt "$T/$CASE" "$DONEWHEN | {items, met, failed}" <<<'{"body": "A fault.\n\nDone when: the first thing holds; and the second thing holds.\n\nEvidence: a log."}' ) ) \
    || fail "the Done-when check failed to run on an inline-form issue"
  [ "$out" = '{"items":2,"met":[1],"failed":["D2: no `D2 met:` or `D2 not met:` line in the `## Done when` section that ends the reply"]}' ] \
    || fail "a reply with only a D1 line, to an issue whose body has 'Done when: the first thing holds; and the second thing holds.', did not fail on D2: $out"
  out=$( ( STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"
    jq -c --arg r "$r" --argjson m '[]' --arg wt "$T/$CASE" "$DONEWHEN" <<<'{"body": "A fault.\n\nThe run is lost when it is done.\n\nBenefit: no lost runs."}' ) ) \
    || fail "the Done-when check failed to run on an issue with no Done-when text"
  [ -z "$out" ] || fail "an issue with no Done-when text at all ('A fault. The run is lost when it is done. Benefit: no lost runs.') was checked: $out"
}

# Bug: a session's fields that cannot be put on its line (not JSON) leave the line bare with nothing in the log but
# jq's own error, which names no card and no step. dwfields() (lib/donewhen.sh) is called as donewhen.sh checked() calls it.
t_dwfields() {
  setup '[]'
  local out err
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh (SUITERUNS=${STATE%/*}/...)
  out=$( ( STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"; dwfields c7 "$T/$CASE/c7" build '' '.' <<<'not json' ) 2> "$T/$CASE/err") \
    || fail "dwfields failed on fields that are not JSON"
  err=$(cat "$T/$CASE/err")
  [ -z "$out" ] && grep -qF "conveyor: card c7: the build session's fields (its tokens, stats and Done-when check) could not be put on its build line; the line is written without them" <<<"$err" \
    || fail "fields that are not JSON were not left out with the card and step named: out=$out err=$err"
  # The reply's D<n> lines given to jq as --argjson d, not JSON (donelines() made to print bad text), with good fields
  # on stdin: the failure of an --argjson value, not of the input, is logged with the card and the step too.
  out=$( ( STATE=$ST/cards.jsonl; . "$SRC/lib/testrun.sh"; donelines() { echo 'not json'; }; dwfields c7 "$T/$CASE/c7" build '' '.' <<<'{}' ) 2> "$T/$CASE/err") \
    || fail "dwfields failed on a --argjson d that is not JSON"
  err=$(cat "$T/$CASE/err")
  [ -z "$out" ] && grep -qF "conveyor: card c7: the build session's fields (its tokens, stats and Done-when check) could not be put on its build line; the line is written without them" <<<"$err" \
    || fail "dwfields with --argjson d 'not json' and fields {} was not left out with the card and step named: out=$out err=$err"
}

# checked() (lib/donewhen.sh), as the card calls it after a build of #12 (no Done-when section), whose change removes
# foo(), which docs/x.md:3 names, and whose reply <reply> is in <worktree>.out. The steps around it are stubbed as in
# dwcall(): session() keeps its prompt in $STUB/prompt and a line in $STUB/sessions, record() the step and reason of a
# fix in $STUB/records, block() its reason in $STUB/blocked; the project's checks (treecheck()) pass.
docscall() { # <reply>
  setup '[]'
  W=$T/$CASE/w
  git -C "$R" worktree add -q --detach "$W" && mkdir -p "$W/lib" "$W/docs" && printf 'foo() {\n  :\n}\n' > "$W/lib/f.sh" \
    && printf '# X\n\nCall foo to start.\n' > "$W/docs/x.md" && git -C "$W" add -f lib/f.sh docs/x.md && git -C "$W" commit -qm pages \
    && echo ': no function here' > "$W/lib/f.sh" && git -C "$W" add -A || fail "the worktree could not be made"
  jq -cn --arg r "$1" '{type: "result", is_error: false, result: $r}' > "$W.out"
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/testrun.sh, DOCSFIX (the fix prompt's heading) by docschecked()
  ( STATE=$ST/cards.jsonl DOCSFIX='# Docs lines that name a changed name'; . "$SRC/lib/testrun.sh"
    eval "$(sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh")"
    record() { [ "$3" != fix ] || jq -r --arg s "$3" '"\($s): \(.reason)"' <<<"$5" >> "$STUB/records"; }
    began() { :; }
    block() { echo "$4" > "$STUB/blocked"; }
    treecheck() { :; }
    session() { printf '%s\n' "$2" > "$STUB/prompt"; echo "$3" >> "$STUB/sessions"; echo '{"model":"m"}'; }
    checked c1 12 "$W" "$(issue 12 2026-01-06)" prompt build '{"model":"m"}' ) || fail "checked blocked #12 or failed: $(cat "$STUB/blocked" 2>&1)"
}

# Bug it catches: a reply that keeps its one docs hit with a `Docs kept:` line still gets a fix session for it.
t_docskept() {
  docscall $'Done.\n\nDocs kept: docs/x.md:3 the page names the old name on purpose'
  [ ! -e "$STUB/sessions" ] && [ ! -e "$STUB/blocked" ] \
    || fail "checked, given a reply with 'Docs kept: docs/x.md:3', started a fix session or blocked: $(cat "$STUB/sessions" "$STUB/blocked" 2>&1)"
}

# Bug it catches: a change that removes foo() while docs/x.md:3 still names it goes to review with no fix session, so
# only a model review finds the untrue page; or the fix session is not told the line.
t_docsfix() {
  docscall 'Done.'
  [ "$(cat "$STUB/sessions" 2>&1)" = fix ] && [ ! -e "$STUB/blocked" ] && grep -qx '# Docs lines that name a changed name' "$STUB/prompt" \
    && grep -qxF 'docs/x.md:3: names foo, which this change removed' "$STUB/prompt" \
    && [ "$(cat "$STUB/records")" = 'fix: docs lines name a changed name: docs/x.md:3: names foo, which this change removed' ] \
    || fail "checked, given the reply 'Done.' with the hit docs/x.md:3 unanswered, did not run one fix session told the hit, or blocked: $(cat "$STUB/sessions" "$STUB/prompt" "$STUB/records" "$STUB/blocked" 2>&1)"
}

# Bug it catches (#2081): a met Done-when item whose evidence names no test file, on a change that has code, reached
# the review with nothing to say so, and "implemented, never tested" passed unseen. The note is for the review alone:
# a docs-only change gets none, a D<n> citing a test file gets none, and the item stays met. The check is the engine's
# own donewhen(), called on one worktree of main as checked() calls it after each build, first with a docs-only change.
t_dwnotest() {
  setup '[]'
  local w=$T/$CASE/cards/c9 out i
  i=$(issue 9 2026-01-01 | jq -c '.body = "## Done when\n- the code\n- the test\n- the rest"')
  # The card's base has a test file the change deletes later, and a runner the pack's test command runs, run.test.sh
  # (names() lists it in TESTRUNNERS): it runs the test files and holds no case.
  mkdir -p "$R/t"; echo 't_o() { :; }' > "$R/t/old.test.sh"; echo '. t/*.test.sh' > "$R/run.test.sh"
  git -C "$R" add t/old.test.sh run.test.sh && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm base \
    && tune '.test.command = "bash run.test.sh"' || fail "the base of #9 could not be made"
  git -C "$R" worktree add -q --detach "$w" || fail "the worktree of #9 could not be made"
  said() { # <the reply's Done-when lines>: the check's {items, met, failed} and the notes the review is given
    jq -cn --arg r "Done."$'\n\n## Done when\n'"$1" '{type: "result", is_error: false, result: $r}' > "$w.out"
    # testpaths() (lib/issues.sh, with names() of lib/prompts.sh) tells the test files, and lastreply() (lib/followups.sh)
    # reads the reply, as the loop (commands/run.sh) has them.
    ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/prompts.sh" \
        && . "$SRC/lib/issues.sh" && . "$SRC/lib/testrun.sh" || exit 1
      eval "$(sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh")"; donewhen "$w" "$i" | jq -c '{items, met, failed}' ) || echo "the check of #9 failed to run"
    grep '^Note: ' "$w.donewhen" 2>/dev/null
  }
  mkdir -p "$w/docs"; echo page > "$w/docs/x.txt"; echo page > "$w/notes.md"
  out=$(said $'D1 met: docs/x.txt\nD2 met: notes.md\nD3 met: all of it')
  [ "$out" = '{"items":3,"met":3,"failed":[]}' ] || fail "a docs-only change, whose D<n> lines cite no test file, was given a note or not met: $out"
  # A change of test files alone has no code, a deleted one too (not in the index, so read from the base): its D<n>
  # citing no file gets no note.
  echo 't_x() { x; }' > "$w/t/x.test.sh"; rm "$w/t/old.test.sh"
  out=$(said $'D1 met: in the tests\nD2 met: docs/x.txt\nD3 met: all of it')
  [ "$out" = '{"items":3,"met":3,"failed":[]}' ] || fail "a change of t/x.test.sh, the deletion of t/old.test.sh and docs alone was taken for code and given a note: $out"
  # The runner is code, not a test file: a change of it alone gets the note on D1, which cites only the runner, while
  # D2 citing ./t/x.test.sh (a leading ./ of the same test file) gets none.
  echo '. t/*.test.sh; exit' > "$w/run.test.sh"
  out=$(said $'D1 met: bash run.test.sh x\nD2 met: bash ./t/x.test.sh\nD3 met: t/x.test.sh')
  [ "$out" = $'{"items":3,"met":3,"failed":[]}\nNote: D1 cites no test file.' ] \
    || fail "on a change of the runner run.test.sh, D1 citing only the runner got no note, or D2 citing ./t/x.test.sh got one: $out"
  # A test helper (t/lib.sh, no *.test.* file: no test run starts it) is code, and citing it, or a test path that is
  # not there (t/gone.test.sh), is no test: each item gets the note. The runner goes back to its base text first, and
  # the helper goes before the x.sh step, so each step has one code file: a detector that counts only the runner, or
  # only the helper, as code gives no note there and fails.
  echo '. t/*.test.sh' > "$w/run.test.sh"
  echo 'h() { :; }' > "$w/t/lib.sh"
  out=$(said $'D1 met: t/lib.sh:1\nD2 met: t/gone.test.sh\nD3 met: t/x.test.sh')
  [ "$out" = $'{"items":3,"met":3,"failed":[]}\nNote: D2: names t/gone.test.sh, which is not in this worktree\nNote: D1 cites no test file.\nNote: D2 cites no test file.' ] \
    || fail "on a change of the helper t/lib.sh, D1 citing t/lib.sh or D2 citing the missing t/gone.test.sh got no note, or D3 citing t/x.test.sh got one: $out"
  rm "$w/t/lib.sh"; echo 'x() { :; }' > "$w/x.sh"
  out=$(said $'D1 met: x.sh:1\nD2 met: t/x.test.sh:1 and x.sh\nD3 not met: later')
  [ "$out" = $'{"items":3,"met":2,"failed":[]}\nNote: D1 cites no test file.' ] \
    || fail "a code change whose D1 cites only x.sh and whose D2 cites t/x.test.sh did not note D1 alone, or not as met: $out"
  out=$(said $'D1 met: x.test.sh\nD2 met: t/x.test.sh\nD3 met: in the code')
  [ "$out" = $'{"items":3,"met":3,"failed":[]}\nNote: D3 cites no test file.' ] \
    || fail "on a code change, D1 citing the bare name x.test.sh or D2 citing t/x.test.sh got a note, or D3 citing no file got none: $out"
}
