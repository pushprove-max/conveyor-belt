#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the review loop, landing and follow-ups.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"
# A page of the repository says <text> (lines joined, spaces folded). A case that has just run the behaviour a page describes
# calls this with what the run showed, so the page and the run cannot disagree. Each case file that calls it defines its own,
# named after the file: the bug check puts only the card's test files on main's code, where a helper in lib.sh is missing,
# and the runner sources the case files into one shell, where one name cannot be defined twice.
pagesays_review() { grep -qF -- "$2" <<<"$(tr '\n' ' ' < "$SRC/../$1" | tr -s ' ')" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: a merge after NO-GO; a card given up before its review cap instead of going round fix and review until
# GO; a finding outside the issue dropped from the record; a GO card that never reaches main or lands with no record
# line; cached tokens counted as fresh; a huge issue body cut from the brief; the brief carrying another area's
# rulings or none.
# Bug it catches too (#1698 D4): a card with a review round still to come started its Test step before that round, so
# the fix round after the review changed the files the step had tested and the step ran again. The stub test command
# writes how many review lines the card had when it ran: no test line or start of a test run comes between the first
# review and the last, and the Test step's come after the last.
t_nogo() {
  # Not a bug card (its proof on main adds a step); its build adds a test file (provenbug), so its tests run before the review.
  setup "$(issue 7 2026-01-01 area:billing P2 | jq -c '[. + {body: ("x" * 300000 + "END")}]')"; provenbug
  echo "$NOGO" > "$STUB/review.1"; moved 2 "$NOGO" > "$STUB/review.2"; echo "$GO" > "$STUB/review.3"
  { printf 'a%.0s' {1..1500}; echo; cat "$STUB/review.1"; } > "$STUB/review.0"; mv "$STUB/review.0" "$STUB/review.1"
  echo 'jq -s "[.[] | select(.issue == 7 and .step == \"review\")] | length" "$ST/cards.jsonl" >> "$STUB/testat"' > "$STUB/test-cmd"
  # Each review's line (its tail, counts, excerpts and reason) is written in cardreview(), and the fix sessions' flags are session()'s: afterreview gives neither.
  # loop: no direct call shows these checks: the order of the pick, build, review rounds, fix rounds, Test step, landing and push, each step's tokens on its line, is card()'s own
  loop run >/dev/null || fail "run exited non-zero"
  [ -s "$STUB/testat" ] && [ -z "$(grep -vx 3 "$STUB/testat")" ] \
    || fail "the test command ran with fewer than the card's 3 reviews done (review lines at each run): $(tr '\n' ' ' < "$STUB/testat" 2>&1)"
  jq -se '[.[] | select(.issue == 7)] | [to_entries[] | select(.value.step == "review") | .key] as $r
    | [to_entries[] | select(.value.step == "test" or (.value.step == "start" and .value.of == "test"))] as $t
    | ($r | length) == 3 and ($t | map(select(.value.before == null)) | length > 0 and all(.key > $r[2]))
      and ($t | all(.key < $r[0] or .key > $r[2]))' "$ST/cards.jsonl" > /dev/null \
    || fail "a test run started before the card's last review: $(st 'select(.issue == 7) | [.step, .of, .before, .result] | tojson' | tr '\n' ' ')"
  # Bug: a session in any other mode cannot write under .claude/, so a tooling card left no change.
  grep -q -- "--permission-mode bypassPermissions" "$STUB/sessions" || fail "the build session was not started in bypass mode"
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/main)" = "$(git -C "$R" rev-parse HEAD)" ] && [ -z "$(st 'select(.step == "push")')" ] \
    || fail "run did not push the landing to origin"
  # The landing's commit carries the card's subject (cardsubject(), lib/card.sh), whose type is fix for a bug card.
  grep -q 'feat(billing): title 7 (#7)' <<<"$(git -C "$R" log -1 --format=%B)" || fail "commit subject: $(git -C "$R" log -1 --format=%s)"
  ISSUE=$(issue 7 2026-01-01 bug area:billing P2) fx_in 'cardsubject c7 "$ISSUE"'
  grep -qx 'fix(billing): title 7 (#7)' "$T/$CASE/run.out" || fail "a bug card's commit subject: $(cat "$T/$CASE/run.out")"
  grep -qx two "$R/a.txt" && [ -z "$(git -C "$R" status --porcelain)" ] || fail "main lacks the change or is left dirty"
  [ "$(st 'select(.step == "build") | .tokens.claude')" = 35 ] && [ "$(st 'select(.step == "review") | .tokens.codex' | sed -n 1p)" = 47 ] || fail "fresh tokens wrong"
  # Bugs: the dashboard's row has no issue title, or no token split to price a step with: the build, the test run
  # before the review (pretest(), lib/cardland.sh), the review and, last, the Test step, in that order.
  [ "$(st 'select(.step == "picked") | .title')" = "title 7" ] || fail "the picked line lacks the issue title"
  [ "$(st 'select(.usage) | .usage | map(tostring) | join(" ")' | sed -n '1,3p;$p' | tr '\n' ,)" = "10 20 0 999 5,0 0 0 0 0,40 0 60 7,0 0 0 0 0," ] \
    || fail "token split: $(st 'select(.usage) | [.step, .usage] | tojson')"
  [ "$(wc -c < "$STUB/brief")" -gt 300000 ] && grep -q 'END$' "$STUB/brief" || fail "issue body cut from the brief"
  grep -q '"r-1"' "$STUB/brief" && ! grep -q '"r-2"' "$STUB/brief" || fail "brief rulings are not the billing ones"
  # A NO-GO keeps its findings whole in its line's tail (the Board's output of that step): a long line before them in
  # the review does not cut them off, as the reason's length cap would.
  [ "$(st 'select(.step == "review" and .result == "NO-GO") | .tail | split("\n") | [(.[0] | length), (any(. == "[P1] a.txt:1 wrong word"))] | tojson' | sed -n 1p)" = '[1500,true]' ] \
    || fail "a NO-GO review's line does not keep its findings whole: $(st 'select(.step == "review") | .tail' | head -c 300)"
  # Its counts are taken from the whole review (card.sh), so the P1 finding past the reason's cut is counted: the
  # line of 1500 a's, which has no mark, is one P1 and that finding the other (the reason alone gives 1).
  [ "$(st 'select(.step == "review") | .counts.P1' | sed -n 1p)" = 2 ] || fail "the P1 finding past the reason's cut is not counted: $(st 'select(.step == "review") | .counts | tojson' | sed -n 1p)"
  [ "$(wc -l < "$STUB/reviews")" = 3 ] && [ "$(wc -l < "$STUB/sessions")" = 3 ] || fail "not a fix session and a new review after each NO-GO"
  # #307: each review's line keeps the line its finding cites as that review read it, so the Board shows it after the
  # worktree is gone (the case's last check): the first review read a.txt's first line, "one".
  [ "$(st 'select(.step == "review") | .excerpts // [] | map([.at, .side, .lines]) | tojson' | sed -n 1p)" = '[["a.txt:1","new",["one"]]]' ] \
    || fail "a review's line does not keep the line its finding cites: $(st 'select(.step == "review") | .excerpts | tojson')"
  # Bug: a build or fix session loaded the account's connectors (their instructions and tools), which no card uses.
  [ "$(grep -c -- ' --strict-mcp-config ' "$STUB/sessions")" = 3 ] || fail "a build or fix session started without --strict-mcp-config: $(cat "$STUB/sessions")"
  [ "$(st 'select(.step == "review") | .result' | tr '\n' ' ')" = "NO-GO NO-GO GO " ] || fail "review results: $(st 'select(.step == "review") | .result' | tr '\n' ' ')"
  grep -q 'NEW CARD: b.txt is stale' <<<"$(st 'select(.step == "review") | .reason')" || fail "out-of-scope finding not recorded"
  [ "$(st 'select(.step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ] && [ -z "$(ls "$T/$CASE/cards")" ] || fail "not landed after the GO, or the worktree is left"
  [ ! -e "$STUB/filed" ] && [ "$(st 'select(.step == "landed") | has("leftover") or has("followups")')" = false ] || fail "a card that landed on a GO filed follow-ups or is recorded as leftover"
}

# Bug it catches: a last review whose NO-GO holds an UNPROVEN line and no finding (it ends the loop before its
# nofinding check, afterreview()) blocked the card with no word of what the reviewer said. The block reason the filing
# gives (followups(); cardland() gives the same one for a follow-up at the depth cap, nofiling(): t_capnogounproven)
# quotes that line.
t_lastnogounproven() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'UNPROVEN: b.txt may be read before it is written' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" != 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'the last review said NO-GO and named no finding to file: UNPROVEN: b.txt may be read before it is written' ] \
    && [ ! -e "$STUB/filed" ] || fail "a last NO-GO with only an UNPROVEN line did not block with that line (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a card whose issue is a follow-up at the depth cap (isfu) files nothing, so cardland() blocks a last
# NO-GO with no finding itself; that block said "named no finding to file" with no word of the reviewer's UNPROVEN line.
t_capnogounproven() {
  ckpt after_build
  printf '%s\n' 'UNPROVEN: b.txt may be read before it is written' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  ISSUE=$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up to #5.\n\nFollow-up depth: 3"') fx_in 'releasewait() { :; }; landwait() { :; }
    c=c7 n=7 wt=$FXWT issue=$ISSUE last=1 isfu=1 res=NO-GO merged="" earlier="" br="" mates=(); cardland'
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason')" = 'the last review said NO-GO and named no finding to file: UNPROVEN: b.txt may be read before it is written' ] \
    && [ ! -e "$STUB/filed" ] || fail "a last NO-GO at the depth cap with only an UNPROVEN line did not block with that line (exit $RC): $(st 'select(.issue == 7)') $(cat "$T/$CASE/run.out")"
}

# Bugs: an UNPROVEN line holds a GO, is counted as a finding, or is dropped from the review's record; the reviewer is
# not asked for a proof or the three angles.
t_unproven() {
  setup "[$(issue 8 2026-01-01)]"
  printf '%s\n' 'UNPROVEN: b.txt may be read before it is written' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/r.review"
  # The verdict, the counts and the finding lines the loop reads of the review; the lines its record keeps (UNRECORDED,
  # as the review's reason); the review prompt as names() puts it together.
  fx_in 'verdict "$STUB/r.review"; counts "$STUB/r.review"; echo "[$(leftovers "$STUB/r.review")]"; grep -Ev "$UNRECORDED" "$STUB/r.review"; echo ---
    printf "%s\n" "$REVIEW" > "$STUB/asked"'
  [ "$RC" = 0 ] && [ "$(sed -n 1,3p "$T/$CASE/run.out" | tr '\n' ' ')" = 'GO {"P0":0,"P1":0,"P2":0,"P3":0} [] ' ] \
    || fail "a review whose only other line is UNPROVEN is not a GO with no finding counted: $(cat "$T/$CASE/run.out")"
  [ "$(sed -n '4,/^---$/p' "$T/$CASE/run.out" | sed -n 1p)" = 'UNPROVEN: b.txt may be read before it is written' ] || fail "the UNPROVEN line is not in the review's record"
  # The prompt's sentences wrap across lines: the UNPROVEN one is read with its lines joined.
  grep -q 'Proof: <proof>' "$STUB/asked" && grep -qF 'A problem you cannot prove that way is one line `UNPROVEN: what`' <<<"$(tr '\n' ' ' < "$STUB/asked")" \
    && grep -q 'look for the same mistake elsewhere in the staged change' "$STUB/asked" && grep -q '^- bypass and trust:' "$STUB/asked" \
    && grep -q '^- behaviour:' "$STUB/asked" && grep -q '^- tests and words:' "$STUB/asked" && grep -q 'is a P1 finding' "$STUB/asked" \
    && grep -q 'a smaller change that fully solves the issue is a finding' "$STUB/asked" || fail "the reviewer is not asked for proofs, the same mistake elsewhere, the angles or the checks"
}

# Bugs: an UNPROVEN line is counted as a finding, or filed as a follow-up after a last NO-GO; a proven finding beside a
# GO lets the card land; the fix session is not given the proven finding, or not told to fix the same mistake elsewhere
# in the change.
t_proven() {
  # A proven finding beside a GO is a NO-GO, with one P1 counted; the follow-ups of a last NO-GO are the proven
  # finding alone.
  ckpt after_build
  F='[P1] a.txt:1 wrong word. Proof: a.txt line 2 reads "two"'
  printf '%s\n' "$F" 'UNPROVEN: b.txt may be stale' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/r.review"
  fx_once 'verdict "$STUB/r.review"; counts "$STUB/r.review" | jq .P1; followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = 'NO-GO 1 [100101] ' ] \
    || fail "a proven finding beside a GO did not make it a NO-GO, or the UNPROVEN line was counted or filed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r .title "$STUB/filed")" = "$F" ] || fail "follow-ups filed after the last NO-GO are not the proven finding alone: $(cat "$STUB/filed")"
  # That review as the card's first goes to a fix round, whose brief (fixprompt() of the findings with their ids,
  # donewhen.sh fixlines(), as card() gives it to session()) has the proven finding, with its id, under the same-mistake instruction.
  cp "$STUB/r.review" "$FXWT.review"
  afterrun "$(jq -c '.[0]' "$STUB/issues.json")" '' 'fixprompt "" "$(fixlines "$wt" "$(numbered "$wt")")" > "$T/$CASE/fix"'
  [ "$AFTER" = '{"res":"NO-GO","after":"fix","last":"","stop":"","hard":"","last0":"","isfu":"","priv":"","why":""}' ] || fail "a proven finding beside a GO on the first review did not go to a fix round: $AFTER"
  grep -qx '# Reviewer findings: fix these findings, and every other place in this change that makes the same mistake; nothing else' "$T/$CASE/fix" \
    && grep -qxF "E1 $F" "$T/$CASE/fix" \
    || fail "the fix session's brief lacks the same-mistake instruction or the proven finding: $(grep -n -e '^# Reviewer findings' -e 'wrong word' "$T/$CASE/fix")"
}

# Bug (#1020): a NO-GO with no finding, only an UNPROVEN line, blocked with "the engine could not give the review's
# findings their ids", which says nothing of what the reviewer said. It blocks with that line, and starts no fix session.
# cardfix() runs on c7's first review as card() runs it, the session replaced by one that notes it ran.
t_nogounproven() {
  ckpt after_build
  U="UNPROVEN: the sandbox could not start git diff $(printf 'x%.0s' {1..300})"
  printf '%s\n' "$U" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") mode="" rounds=0 fin="" finend="{}" c=c7 n=7 rline="" fixed=0 sprompt="" br="" go=end; '"$FIRSTPASS"'
    session() { echo "$*" >> "$STUB/fixes"; }; res=$(verdict "$wt.review"); cardfix'
  [ ! -e "$STUB/fixes" ] || fail "a fix session was started for a NO-GO with no finding: $(cat "$STUB/fixes")"
  [ "$(st 'select(.step == "blocked") | .reason')" = "review 1 is NO-GO with no finding to fix: ${U:0:200}" ] \
    || fail "the block does not quote the review's UNPROVEN line: $(st 'select(.step == "blocked") | .reason')"
  # Bug (#1436): the guide's list of how the fix loop ends had no block for a NO-GO with no finding; the call above blocked on review 1.
  pagesays_review docs/cards.md 'review <n> is NO-GO with no finding to fix:' "the card blocked with: $(st 'select(.step == "blocked") | .reason' | cut -c1-80)"
  pagesays_review docs/cards.md 'blocks the card when none of the reasons above ends the loop at that review' "a NO-GO of an unproven line alone blocked the card"
}

# Bugs: a leftover finding is not filed, or filed with the wrong mark, depth, labels or milestone; a NEW CARD line is
# filed as one; a depth-1 follow-up (under the cap, MAX_DEPTH, 3 by default) has its findings declined instead of filed at
# depth 2, so a true finding of a follow-up's card is lost. Its P2 goes on the self-heals list (FULOW), not filed.
t_leftover() {
  setup "[$(issue 7 2026-01-01 area:billing P3 | jq -c '.milestone = {title: "M1"}')]"
  echo "$NOGO3" > "$STUB/r.review"
  # The last NO-GO's findings of #7, and then those of the card of its first follow-up (#100101, its review the same),
  # each filed as the card files them; the depth the card reads of each issue first (fudepth()), to file or decline.
  fx_in 'i=$(jq -c ".[0]" "$STUB/issues.json"); fudepth "$i"; followups c1-7 "$i" "$STUB/r.review"
    i=$(jq -c "select(.number == 100101)" "$STUB/filed"); fudepth "$i"; echo "$MAX_DEPTH"; followups c2-100101 "$i" "$STUB/r.review"'
  # Each card's findings share one follow-up: #7's three (#100101), and the P0 and the unmarked P1 of #100101's card
  # (#100102), numbered as the gh stub files them.
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = '0 [100101] 1 3 [100102] ' ] \
    || fail "the follow-ups of #7, or those of its depth-1 follow-up under the cap of 3, were not filed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -rs '.[:1][] | [.title, (.labels | map(.name) | join(" ")), .milestone.title] | join(" | ")' "$STUB/filed")" = 'Review follow-ups of #7: 3 findings | conveyor-followup bug P0 area:billing | M1' ] \
    && [ "$(jq -rs '.[0].body | split("\n")[] | select(startswith("Finding: "))' "$STUB/filed" | tr '\n' '|')" = 'Finding: [P0] a.txt:1 wrong word|Finding: b.txt:22 no mark here|Finding: [P2] c.txt:3 a nit|' ] \
    || fail "follow-ups filed: $(cat "$STUB/filed")"
  [ "$(jq -rs --arg c c1-7 '.[:1] | map(select((.body | contains("#7")) and (.body | contains($c)) and (.body | test("(^|\n)Follow-up depth: 1(\n|$)")))) | length' "$STUB/filed")" = 1 ] \
    && grep -qx 'Where: b.txt:22' <<<"$(jq -rs '.[0].body' "$STUB/filed")" || fail "a follow-up's body lacks the parent, the card, the file:line or the depth line: $(cat "$STUB/filed")"
  [ "$(jq -rs --arg c c2-100101 '.[1:] | map(select((.body | contains("Follow-up to #100101 (Conveyor card \($c))")) and (.body | test("(^|\n)Follow-up depth: 2(\n|$)")) and (.body | [scan("(?:^|\n)Finding: ")] | length == 2))) | length' "$STUB/filed")" = 1 ] \
    || fail "a depth-1 follow-up's follow-up does not name its parent, hold its two findings, or carry depth 2: $(tail -n 1 "$STUB/filed")"
  [ ! -e "$ST/declined.jsonl" ] || fail "a follow-up's card declined a finding: $(cat "$ST/declined.jsonl")"
}
# Bugs: with one card in flight and nothing else to pick, the run stops picking, and the follow-ups that
# card files wait for another run; a follow-up is picked before its parent has filed it (here #8's card ends while
# #7's second follow-up is still being filed, after #7 landed, so the loop picks again with #100101 open and #7's
# filed line not written).
t_chain() {
  setup "$(jq -cs . <(issue 7 2026-01-01 P1) <(issue 8 2026-01-02 P2))"; : > "$STUB/list-filed"
  # The filing of the second follow-up goes on until #8's card has ended and the loop has taken a whole turn after it
  # (two of its waits begun, lib.sh), the turn in which it would pick #100101. Each wait is on an event, a FIFO: #8's
  # build ends once #100101 is filed (f8), and the loop's turn hook (atturn) tells the filing (turned) at its second
  # wait after #8's blocked line; the hook stays set (exit 1) until then.
  # #7's review is the same P2 and P3 each time: back after its one fix round, it is the last review (card.sh), filed
  # as a third NO-GO is, in two reviews. The follow-ups need only be picked: their builds change nothing, so each ends
  # after its build (blocked: no change to review), with no review, tests or landing.
  tune '.tunables.poll = 1'; watchturns; mkfifo "$STUB/f8" "$STUB/turned" || fail "the case's FIFOs could not be made"
  # shellcheck disable=SC2016 # expanded where the loop's turn hook runs
  # A signal opens its FIFO read-write, so it never waits for a reader; each waiter opens its FIFO before it looks for
  # the signal's mark, so a signal given before it reads stays in the FIFO, and one given before it opened is the mark.
  atturn 'jq -e "select(.issue == 8 and .step == \"blocked\")" "$ST/cards.jsonl" > /dev/null || exit 1
    echo >> "$STUB/after8"; [ "$(wc -l < "$STUB/after8")" -ge 2 ] || exit 1; exec 4<> "$STUB/turned"; echo >&4'
  echo '[ "$n" != 100102 ] || { exec 5<> "$STUB/turned"; : > "$STUB/f8.done"; exec 4<> "$STUB/f8"; echo >&4; exec 4>&-; read -r -u 5 _; exec 5>&-; }' > "$STUB/create-cmd"
  # stub: #8's build waits for #100101's filing (f8, or its mark f8.done), then fails; #7's makes its change
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
case $(cat) in *'# Issue #8:'*) exec 3<> "$STUB/f8"; [ -e "$STUB/f8.done" ] || read -r -u 3 _; exit 1 ;; *'# Issue #7:'*) . "$STUB/build" ;; esac
echo '{"type":"result","is_error":false,"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":999,"output_tokens":5}}'
EOF
  # Every review's answer: nine findings, so its follow-ups are two (FUMAX, 8 a follow-up: #1893).
  { for i in 1 2 3 4 5 6 7 8; do printf '[P2] a.txt:%s a nit %s\n' "$i" "$i"; done; printf '[P3] c.txt:3 a style nit\nUSER-VISIBLE: no\nVERDICT: NO-GO\n'; } > "$STUB/codex-answer"
  # loop: when the loop picks again, across two cards and the follow-ups one files, is run()'s own turn order
  loop run >/dev/null || fail "run exited non-zero"
  steps=$(st 'select(.step | IN("picked", "landed", "filed", "blocked")) | "\(.issue) \(.step)"')
  at() { grep -nx "$1" <<<"$steps" | cut -d: -f1; }
  [ "$(st 'select(.step == "filed") | [.issue, .followups] | tojson' | tr '\n' ' ')" = '[7,[100101,100102]] ' ] \
    && [ "$(st 'select(.step == "picked" and .issue > 100000) | .issue' | sort | tr '\n' ' ')" = '100101 100102 ' ] \
    || fail "the follow-ups were not picked in the run that filed them: $(tr '\n' ',' <<<"$steps")"
  [ "$(at '7 landed')" -lt "$(at '8 blocked')" ] && [ "$(at '8 blocked')" -lt "$(at '7 filed')" ] \
    || fail "the test made no pick while #7's follow-ups were being filed after its landing: $(tr '\n' ',' <<<"$steps")"
  [ "$(at '7 filed')" -lt "$(at '100101 picked')" ] || fail "follow-up #100101 was picked before its parent filed it: $(tr '\n' ',' <<<"$steps")"
}

# #2745 D2: the follow-ups are filed after the landing (landfile(), lib/cardland.sh), so a filing that fails leaves the
# change on main, and the card blocked saying the card landed but its follow-ups could not be filed. Bugs: the landing
# was undone or the card ended landed and clean; the follow-ups already filed stay open beside the findings the kept
# review holds; a card blocked after a review does not post that review's findings.
# Bug: a blocked card's session output, error output and last review were deleted with its worktree.
t_filefail() {
  # The last review holds no P0 and no P1 (a P1 gets its own fix round first: t_p1lastnew), so its findings are filed.
  setup "[$(issue 7 2026-01-01)]"; for i in 1 2; do moved $i "$NOGO3" > "$STUB/review.$i"; done; head=$(git -C "$R" rev-parse HEAD)
  # Nine findings, so the ninth (b.txt:22) is a follow-up of its own (FUMAX, 8 a follow-up: #1893), filed after the first eight.
  { for i in 1 2 3 4 5 6 7 8; do printf '[P2] a.txt:%s wrong word %s\n' "$i" "$i"; done; printf '%s\n' '[P2] b.txt:22 no mark here' 'USER-VISIBLE: no' 'VERDICT: NO-GO'; } > "$STUB/review.3"
  echo '[ "$n" != 100102 ] || { echo "could not add label" >&2; exit 1; }' > "$STUB/create-cmd"
  # loop: only a whole card run lands, then files a last review's findings, then withdraws them when a filing fails
  loop run >/dev/null || fail "run exited non-zero"
  grep -q '^the card landed, but the engine could not file its follow-ups.*follow-up not filed.*b.txt:22.*could not add label' <<<"$(st 'select(.step == "blocked") | .reason')" \
    || fail "failed filing did not block with its reason: $(st 'select(.step == "blocked") | .reason')"
  # Bug: the blocked line had no filing, so a pushed line after it showed the card landed on the Board (jq/rows.jq).
  [ "$(st 'select(.step == "blocked") | .filing')" = true ] || fail "the blocked line of a failed filing after the landing has no filing: $(st 'select(.step == "blocked")')"
  [ "$(st 'select(.step | IN("landed", "filed", "blocked")) | .step' | tr '\n' ' ')" = 'landed blocked ' ] && [ "$(git -C "$R" rev-parse HEAD)" = "$(st 'select(.step == "landed") | .sha')" ] \
    && [ "$(git -C "$R" rev-parse HEAD^)" = "$head" ] && [ -z "$(ls "$T/$CASE/cards")" ] || fail "the change did not stay on main, landed then blocked, after a failed filing, or the worktree is left: $(st 'select(.step | IN("landed", "filed", "blocked")) | .step' | tr '\n' ' ')"
  [ "$(cat "$STUB/closed")" = 100101 ] || fail "the follow-up already filed was not withdrawn: $(cat "$STUB/closed" 2>&1)"
  grep -q '^7 --body \*\*Blocked: ' "$STUB/comments" && grep -q 'no mark here' "$STUB/comments" || fail "the review's findings were not posted on the issue: $(cat "$STUB/comments" 2>&1)"
  # The kept folder is under the state folder, and the blocked line names it relative to that folder.
  k=$(st 'select(.step == "blocked") | "\(.kept) \(.card)"'); [ "${k% *}" = "kept/${k#* }" ] && [ -d "$ST/${k% *}" ] || fail "blocked line names no kept folder under the state folder: $k"
  k=$ST/${k% *}
  # rerun: what its tests passed, for a retried card to keep (issue 460); keptat: the commit of the run that passed
  # each test (testlist.sh keptadd()), which the test record of a later reuse names (testcache.sh reusedrec()).
  [ "$(ls "$k" | sed 's/.*\.//' | sort | tr '\n' ' ')" = "base err keptat out patch rerun review rounds test testlog withdrawn " ] && grep -q 'wrong word' "$k"/*.review || fail "evidence not kept: $(ls "$k")"
  # Bugs: the blocked card's change went with its worktree; the withdrawn follow-up closed as completed, its finding kept nowhere.
  grep -qx '+two' "$k"/*.patch && [ "$(cat "$k"/*.base)" = "$head" ] || fail "the blocked card's change was not kept as a patch with the commit it was built on: $(ls "$k")"
  [ "$(cat "$k"/*.withdrawn)" = "$(for i in 1 2 3 4 5 6 7 8; do echo "#100101 [P2] a.txt:$i wrong word $i"; done)" ] && grep -q -- '--reason not planned --comment .*#7 ' "$STUB/close-comments" \
    || fail "the withdrawn follow-up was not closed as not planned naming #7, or its finding was not kept: $(cat "$STUB/close-comments" "$k"/*.withdrawn 2>&1)"
}

# A private key header, put together the same way: a hit of several words, which no one word of it makes.
KX="-----BEGIN PRIVATE"" KEY-----"
# Bug: in a public repository, a last finding that quotes a home path (here also as an escaped string)
# could not be filed, as the privacy check refused its text, so the whole card was blocked; one that quotes a private
# key header still was, as each of its words passes the check alone.
t_privmask() {
  setup "[$(issue 7 2026-01-01)]"; echo PUBLIC > "$STUB/visibility"
  printf '%s\n' "[P2] b.txt:3 reads $HX/notes, and ${HX//\//\\/} and $KX too" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] || fail "the follow-up was not filed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r .title "$STUB/filed")" = '[P2] b.txt:3 reads <home path> and <home path> and <token> too' ] && grep -q 'Conveyor masked the parts' <<<"$(jq -r .body "$STUB/filed")" \
    && ! grep -qF -e "${HX#/}" -e "${KX#-----}" "$STUB/filed" || fail "the follow-up's text is not masked, or does not say so: $(cat "$STUB/filed")"
}

# Bug: a last finding that is a privacy hit in the card's own change (a line the card added holds a home path) was
# filed as a follow-up, which would land the hit on main, instead of going to a fix round.
# privown() is what sends the card to that fix round (card.sh); a hit the change does not add (here one on another
# path) is no hit of the card's own, and goes to a follow-up as before.
# c7 of the checkpoint after_build (its a.txt: one, two) with the line `cd <home>/bench` added as line 3, staged.
benchwt() { ckpt after_build; printf 'cd %s/bench\n' "$1" >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || fail "c7's line 3 could not be staged"; } # <home>
t_privfix() {
  benchwt "$HX"
  printf '%s\n' "[P0] a.txt:3 flags $HX/bench" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'privown "$FXWT"; echo ---; printf "%s\n" "[P0] b.txt:3 flags $HX/other" "VERDICT: NO-GO" > "$FXWT.review"; privown "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[P0] a.txt:3 flags $HX/bench
---" ] || fail "the privacy finding on the card's own line is not found as one, or one on a line the card did not add is: $(cat "$T/$CASE/run.out")"
}
# Bug: afterreview() does not join privown() to the fix round: a last-review privacy hit on a line the card added is
# filed as a follow-up (landing the hit on main) or blocks the card as a last P0, or its fix round is not given, or
# that round is not told the hit. The third review (the last) of a card whose change adds the line. Bug (#2814): the
# stop ran in a private repository too, whose main is not published: there the hit lands as a last P0 (its one P0 or P1 fix round spent), with no privacy fix round.
t_privfixrun() {
  benchwt "$HX"
  printf '%s\n' "[P0] a.txt:3 flags $HX/bench" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  [ ! -e "$STUB/visibility" ] || fail "the case's repository is not the gh stub's default, private"
  afterrun "$(issue 7 2026-01-01)" 'pass=3 p1fix=1' # its one P0 or P1 fix round given, so the P0 lands
  [ "$(jq -c '[.after, .priv, .last0]' <<<"$AFTER")" = "$(jq -cn --arg p "[P0] a.txt:3 flags $HX/bench" '["last", "", $p]')" ] \
    || fail "in a private repository, the privacy finding on the card's own line on its last review did not land as a last P0: $AFTER"
  echo PUBLIC > "$STUB/visibility" # the private read above is kept for an hour: the run clears it (PRIVVIS)
  afterrun "$(issue 7 2026-01-01)" 'rm -f "$PRIVVIS"; pass=3' 'fixlines "$wt" "$(numbered "$wt")" > "$T/$CASE/fix"'
  [ "$AFTER" = "$(jq -cn --arg p "[P0] a.txt:3 flags $HX/bench" '{res: "NO-GO", after: "fix", last: "", stop: "", hard: "", last0: "", isfu: "", priv: $p, why: ""}')" ] \
    || fail "the privacy finding on the card's own line on its last review did not go to a fix round: $AFTER"
  grep -qxF "E1 [P0] a.txt:3 flags $HX/bench" "$T/$CASE/fix" || fail "the fix round is not told the privacy finding: $(cat "$T/$CASE/fix")"
}
# Bug (#1502): privwords() fails when the host file names a terms file that cannot be read, and privown() took that
# for "the check could not be made" and found nothing: the privacy gate of the card's own change was off for a home path.
# It still finds the built-in hit now, with a terms file that is missing.
t_privownterms() {
  benchwt "$HX"; mkdir -p "$XDG_CONFIG_HOME/conveyor"
  jq -n --arg t "$STUB/none" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  printf '%s\n' "[P0] a.txt:3 flags $HX/bench" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'privown "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[P0] a.txt:3 flags $HX/bench" ] \
    || fail "privown with a host file naming a missing terms file ($STUB/none) did not find the home path the card adds (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug (#1502): the same with a terms file that passes the readable test but cannot be opened (a socket). The built-in
# check was handed that file again and failed again, so privown() found nothing: it must not use the terms file at all.
t_privownsocket() {
  benchwt "$HX"; mkdir -p "$XDG_CONFIG_HOME/conveyor"
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/$CASE/sock" || fail "no socket made"
  jq -n --arg t "$T/$CASE/sock" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  printf '%s\n' "[P0] a.txt:3 flags $HX/bench" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'privown "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "[P0] a.txt:3 flags $HX/bench" ] \
    || fail "privown with a host file naming a terms file that cannot be opened ($T/$CASE/sock) did not find the home path the card adds (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Issue 1670: a privacy hit in the card's own change on a last review gets fix sessions until a last review finds none,
# then the card lands: here the hit ($HY, a home path the change adds) takes two. Review 3 names it: fix session 1
# leaves it; review 4 names it again: fix session 2 takes the line out; review 5 holds a P2 alone: the card goes on to
# land (go ''). cardfix() runs as card() runs it, the session replaced. Bugs: the hit found again after the first fix
# session blocked the card for the owner; privown() was not asked again after it (#1385), so a hit landed with a follow-up.
t_privfixagain() {
  local HY=/hom"e"/y # a home path, put together as HX is
  benchwt "$HY"; echo PUBLIC > "$STUB/visibility"
  printf '%s\n' "[P2] a.txt:3 flags $HY/bench" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  ISSUE=$(issue 7 2026-01-01) fx_in 'wt=$FXWT issue=$ISSUE mode="" rounds=0 fin="" finend="{}" c=c7 n=7 rline="" fixed=0 sprompt="" br="" go=end; '"$FIRSTPASS"'; privfix=0
    block() { printf "%s\n" "$4" >> "$T/$CASE/blocked"; }; checked() { :; }
    session() { [ "$fixed" = 0 ] || sed -i "/bench/d" "$1/a.txt"; }
    for pass in 3 4 5; do
      [ "$pass" != 5 ] || printf "%s\n" "[P2] c.txt:3 a nit" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
      res=$(verdict "$wt.review"); go=end; cardfix; echo "$pass $after [$go] $privfix" >> "$T/$CASE/after"
    done'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/after" 2>/dev/null)" = $'3 fix [next] 1\n4 fix [next] 2\n5 last [] 2' ] && [ ! -e "$T/$CASE/blocked" ] \
    || fail "a privacy hit (review: [P2] a.txt:3 flags \$HY/bench) that a second fix session takes out did not get two fix sessions and then land: $(cat "$T/$CASE/after" "$T/$CASE/blocked" "$T/$CASE/run.out" 2>&1)"
  # Bug (#1436): the guide said a card has at most three reviews, but a fourth review follows the privacy fix round.
  pagesays_review docs/cards.md 'at most three times, once more after each fix of a privacy hit on the last review' "review 4 and 5 came after the privacy fixes: $(cat "$T/$CASE/after")"
}
# Issue 1670: a privacy hit still there after PRIVFIXES (3) fix sessions shuts the card with its work kept and puts
# the hit on the self-heals list as a possible false hit of the privacy check: no Needs you entry, nothing landed.
# cardfix() runs as card() runs it, from the first last review (3) with no privacy round given, the session replaced
# by one that leaves the hit; block() and shut() are real. Bugs it catches: the card blocked and waited for the owner;
# it was shut after fewer than 3 fix sessions; review 6, which holds the hit and a new P1, gave the P1 a fix round and
# so the hit a fourth one; needsask(), the job that runs beside the card, read the block before the shut (the lock
# taken for shut() runs it here first) and put the card to the owner; the closed line said the owner shut it.
t_privshut() {
  local HY=/hom"e"/y # a home path, put together as HX is
  benchwt "$HY"; echo PUBLIC > "$STUB/visibility" # c7's picked line is the checkpoint's
  printf '%s\n' "[P2] a.txt:3 flags $HY/bench" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  ISSUE=$(issue 7 2026-01-01) fx_in 'wt=$FXWT issue=$ISSUE mode="" rounds=0 fin="" finend="{}" c=c7 n=7 rline="" fixed=0 sprompt="" br="" go=end; '"$FIRSTPASS"'; privfix=0
    checked() { :; }; session() { :; }
    eval "real$(declare -f locked)"; locked() { [ "$1" != shut ] || needsask; reallocked "$@"; }
    for pass in 3 4 5 6; do
      [ "$pass" != 6 ] || printf "%s\n" "[P2] a.txt:3 flags $HY/bench" "[P1] c.txt:9 drops what the issue asks" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
      res=$(verdict "$wt.review"); go=end; cardfix; echo "$pass $after [$go] $privfix" >> "$T/$CASE/after"
    done'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/after" 2>/dev/null)" = $'3 fix [next] 1\n4 fix [next] 2\n5 fix [next] 3\n6 priv [end] 3' ] \
    || fail "a privacy hit that no fix session takes out (review: [P2] a.txt:3 flags \$HY/bench; review 6 adds [P1] c.txt:9) did not get exactly 3 fix sessions and then shut the card: $(cat "$T/$CASE/after" "$T/$CASE/run.out" 2>&1)"
  [ "$(st 'select(.card == "c7") | .step' | tail -n 1)" = closed ] && [ "$(st 'select(.card == "c7" and .step == "closed") | .reason')" = 'shut by the engine' ] \
    && grep -qF "after its 3 fix rounds: review 6 still holds it, so the card is shut with its work kept" <<<"$(st 'select(.card == "c7" and .step == "blocked") | .reason')" \
    && grep -qF bench "$ST/kept/c7/c7.patch" || fail "the card (review 6: [P2] a.txt:3 flags \$HY/bench) did not end shut by the engine with its patch kept: $(st 'select(.card == "c7")') $(ls "$ST/kept/c7" 2>&1)"
  [ "$(jq -c 'select(.card == "c7") | [.issue, .effect, .finding, (.why | startswith("a possible false hit of the privacy check"))]' "$ST/selfheals.jsonl" 2>&1)" = "[7,\"self-heals\",\"[P2] a.txt:3 flags $HY/bench\",true]" ] \
    || fail "the hit (review 6: [P2] a.txt:3 flags \$HY/bench) is not on the self-heals list as a possible false hit: $(cat "$ST/selfheals.jsonl" 2>&1)"
  ! grep -qF '"blocked-c7"' "$CONVEYOR_LEDGER" 2>/dev/null && [ "$(loop snapshot --fresh | jq -c '[.needsYou.blocked[], .needsYou.waiting[]] | map(.issue)')" = '[]' ] \
    || fail "the shut card (review 6: [P2] a.txt:3 flags \$HY/bench) is in Needs you, or needsask() put it to the owner before the shut: $(cat "$CONVEYOR_LEDGER" 2>&1) $(loop snapshot --fresh | jq -c .needsYou)"
}

# Bug: a P1 that is new in a last review (the fix-only review after its one fix round finds another, not the one fixed,
# so repeats() does not see it) landed as a follow-up. The first last review with a P1 goes to a fix round (after fix, no
# stop); once that round is given (p1fix) a last review that holds a P1 lands with it as a follow-up (issue 1670: it
# blocked), as one with only a P2 does.
t_p1lastnew() {
  ckpt after_build
  printf '%s\n' '[P1] a.txt:3 drops what the issue asks' '[P2] c.txt:3 a nit' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 'pass=3'
  [ "$(jq -c '[.after, .stop, .last]' <<<"$AFTER")" = '["fix","",""]' ] || fail "a new P1 on the last review did not go to one fix round: $AFTER"
  afterrun "$(issue 7 2026-01-01)" 'pass=4 p1fix=1'
  [ "$(jq -c '[.after, .stop, .last]' <<<"$AFTER")" = '["last","max-reviews","1"]' ] || fail "a new P1 after the P1 fix round (review 4: [P1] a.txt:3 drops what the issue asks) did not land: $AFTER"
  printf '%s\n' '[P2] c.txt:3 a nit' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 'pass=4 p1fix=1'
  [ "$(jq -c '[.after, .stop, .last]' <<<"$AFTER")" = '["last","max-reviews","1"]' ] || fail "a last review with only a P2 after the P1 fix round did not land: $AFTER"
}

# Issue 2902: a third review (the last) that says NO-GO with a P0 first gets the one fix round a P1 gets (cardfix()
# goes on to the fix, go next, and spends the card's one such round, p1fix). Bug: the card landed at once with the P0
# filed, so a known P0 went to main unfixed.
# Issue 1670: the review after that round (p1fix given) that still holds a P0 lands the card: cardfix() writes no
# blocked line and goes on to land (go ''), and the card files each finding as a follow-up, the P0 too (followups(), as
# card() calls it). A finding the judge declined (its DECLINED line) is not filed. Bugs: the card blocked for the owner
# on the P0 ("review 3 is the last review and still holds a P0 finding") and filed nothing; a declined finding was filed.
t_lastp0() {
  ckpt after_build
  printf '%s\n' '[P0] a.txt:3 drops the payment' '[P2] c.txt:3 a nit' 'DECLINED: [P1] b.txt:1 a matter of taste (judge: no defect)' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 'pass=3' 'c=c7 n=7 rline="" fixed=0 sprompt="" br="" t=0; checked() { :; }; session() { :; }; cardfix; echo "[$go] $p1fix" > "$T/$CASE/go"'
  [ "$AFTER" = '{"res":"NO-GO","after":"fix","last":"","stop":"","hard":"","last0":"","isfu":"","priv":"","why":""}' ] && [ "$(cat "$T/$CASE/go" 2>&1)" = '[next] 1' ] \
    && grep -qF 'its last review holds a P0 or P1 finding, so it goes to one fix round and a review of that fix: [P0] a.txt:3 drops the payment' "$T/$CASE/run.out" \
    || fail "a last NO-GO with a P0 (review 3: [P0] a.txt:3 drops the payment) did not go to its one fix round: $AFTER go $(cat "$T/$CASE/go" "$T/$CASE/run.out" 2>&1)"
  rm -rf "$FXWT.rounds" # the review after the round finds the P0 again as a new one, not a repeat (stop max-reviews)
  afterrun "$(issue 7 2026-01-01)" 'pass=4 p1fix=1' 'c=c7 n=7 rline=""; cardfix; echo "[$go]" > "$T/$CASE/go"
    [ "$after" != last ] || [ -n "$isfu" ] || followups c7 "$issue" "$wt.review" > "$T/$CASE/ups"'
  [ "$AFTER" = '{"res":"NO-GO","after":"last","last":"1","stop":"max-reviews","hard":"","last0":"[P0] a.txt:3 drops the payment","isfu":"","priv":"","why":""}' ] \
    && [ "$(cat "$T/$CASE/go" 2>&1)" = '[]' ] && [ -z "$(st 'select(.step == "blocked")' 2>/dev/null)" ] \
    || fail "a last NO-GO with a P0 after its one fix round (review 4: [P0] a.txt:3 drops the payment) did not go on to land: $AFTER go $(cat "$T/$CASE/go" 2>&1) $(st 'select(.step == "blocked")' 2>&1)"
  [ "$(cat "$T/$CASE/ups" 2>&1)" = '[100101]' ] && [ "$(jq -r '.body | split("\n")[] | select(startswith("Finding: "))' "$STUB/filed" | tr '\n' '|')" = 'Finding: [P0] a.txt:3 drops the payment|Finding: [P2] c.txt:3 a nit|' ] \
    || fail "the last review's P0 and P2 were not filed as follow-ups, or its declined [P1] b.txt:1 was: $(cat "$T/$CASE/ups" "$STUB/filed" 2>&1)"
}

# Bug (#1436): the guide gave one more review for the fix of a P1 or of a privacy hit, as if the two shared it. Each has its
# own fix round (privfix, p1fix): review 4, which follows a privacy fix round (privfix=1), holds a P1 that is no privacy
# hit, and it still goes to its own fix round (and a review 5), and does not land first.
t_privfixthenp1() {
  ckpt after_build
  printf '%s\n' '[P1] a.txt:3 drops what the issue asks' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 'pass=4 privfix=1'
  [ "$(jq -c '[.after, .stop, .last]' <<<"$AFTER")" = '["fix","",""]' ] || fail "a P1 on review 4, after a privacy fix round, did not go to its own fix round: $AFTER"
  pagesays_review docs/cards.md 'once more after each fix of a privacy hit on the last review and once more after the fix of a P1 on a last review' "review 4 held a P1 after the privacy fix and got a fix round: $AFTER"
}

# Bug: a follow-up chain goes past the cap: a card whose issue is a follow-up at the cap (MAX_DEPTH, 3 by default) files another
# level on its last NO-GO, or its leftover finding is on no list, or its reason does not name the cap. Issue 1670: the
# finding went to the declined list, where nothing builds it; it goes on the self-heals list instead.
# Its last NO-GO is a P2 back after its one fix round (afterreview(): the last review, as a third NO-GO is), in two
# reviews; card() puts the findings of a card at the cap (isfu) on the self-heals list with capheals(), as called here.
# Bug it catches too: the parked finding was written as self-heals, so the list hid a harm finding no judge sorted.
t_deep() {
  ckpt after_build
  # The second review names a.txt:12, where the fix's one appended line moves a.txt:11 (donewhen.sh rounded()), so it is the same
  # finding back; its text differs from the first's, so the listed one is known to come from the last review.
  for i in 1 2; do printf '%s\n' "[P2] a.txt:1$i wrong word" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.$i"; done; cp "$STUB/review.1" "$FXWT.review"
  afterrun "$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up to #5.\n\nFollow-up depth: 3"')" 'told 1 "echo two >> a.txt" && cp "$STUB/review.2" "$wt.review" && pass=2' \
    '[ -z "$isfu" ] || leftovers "$wt.review" | capheals c7 7 "$ISSUE"'
  [ "$AFTER" = '{"res":"NO-GO","after":"last","last":"1","stop":"repeat","hard":"","last0":"","isfu":"1","priv":"","why":""}' ] \
    || fail "a depth-3 card's last review did not land with its findings listed, not filed: $AFTER"
  [ "$(jq -c '[.issue, .finding, .effect, .why]' "$ST/selfheals.jsonl")" = '[7,"[P2] a.txt:12 wrong word","harm","its issue is a follow-up at the depth cap of 3, so no deeper follow-up is filed"]' ] \
    && [ ! -e "$ST/declined.jsonl" ] || fail "the depth-3 card's leftover finding is not on the self-heals list once, with why, and off the declined list: $(cat "$ST/selfheals.jsonl" "$ST/declined.jsonl" 2>&1)"
}

# Bug: a follow-up is known only by its depth line, so one with the follow-up label and no such line (a slice of a
# split) counts as depth 0, and its follow-ups as depth 1, so the chain reaches the cap one level late.
t_fuknown() {
  setup "[$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up to #5"')]"; echo "$NOGO" > "$STUB/r.review"
  fx_in 'i=$(jq -c ".[0]" "$STUB/issues.json"); fudepth "$i"; followups c1-7 "$i" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = '1 [100101] ' ] || fail "a labelled issue with no depth line is not at depth 1: $(cat "$T/$CASE/run.out")"
  grep -qx 'Follow-up depth: 2' <<<"$(jq -r .body "$STUB/filed")" || fail "a follow-up of a labelled issue with no depth line is not at depth 2: $(cat "$STUB/filed")"
}
# Bug: a body past a pipe's 64 KiB (#8's, long lines: 6500 short ones took 100 s) hides its depth line (its read ends
# early), so a card at the cap files another level.
t_fuknownlong() {
  local i; i=$(issue 8 2026-01-02 bug P1 | jq -c '.body = "Follow-up depth: 2\n" + (("filler text " * 70 + "\n") * 100)')
  [ "$(jq -r .body <<<"$i" | wc -c)" -gt 65536 ] || fail "#8's body fits a pipe"
  setup "[$i]"
  fx_in 'fudepth "$(jq -c ".[0]" "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 2 ] || fail "the depth line of a body past 64 KiB is not read: $(cat "$T/$CASE/run.out")"
}

# Bug: a self-heals list that cannot be written (here a folder is in its place) loses the findings at the depth cap:
# capheals() says it wrote them, so the card ends as landed and clean, and its review goes with its worktree. On its failure (exit
# non-zero) the card ends blocked, its review kept (card.sh).
t_declinefail() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$ST/selfheals.jsonl"
  fx_in 'printf "%s\n" "[P1] a.txt:1 wrong word" | capheals c1-7 7 "$(jq -c ".[0]" "$STUB/issues.json")"'
  [ "$RC" != 0 ] && grep -q '^conveyor: card c1-7: its findings at the follow-up depth cap could not be written to ' "$T/$CASE/run.out" \
    || fail "a self-heals list that cannot be written did not fail capheals() saying so: exit $RC, $(cat "$T/$CASE/run.out")"
}
# Bug: card() ignores capheals()'s failure after the landing: the depth-capped card ends landed and clean, and its review
# goes with its worktree. The landing, then capheals(), then the block that keeps the review are joined in cardland()
# (cardland.sh): c7 ready to land with a last NO-GO, its issue a follow-up at the depth cap (isfu), claims again (the
# checkpoint's claim is of an ended process) and runs cardland() with card()'s variables, as landturn.test.sh does.
t_declinefailrun() {
  ckpt ready_to_land; mkdir -p "$ST/selfheals.jsonl"
  # Review 2 gives the same finding (its id mark, E1) in words of its own: the review the card holds as it lands, so the
  # kept one is shown to be the card's last.
  printf '%s\n' '[P2] [E1] a.txt:1 wrong word, seen again in review 2' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  ISSUE=$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up depth: 3"') fx_in 'releasewait() { :; }; landwait() { :; }
    claim c7 "$FXWT" "$BASHPID" > /dev/null || exit 3
    c=c7 n=7 wt=$FXWT issue=$ISSUE last=1 isfu=1 res=NO-GO merged="" earlier="" br="" sprompt="" go="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived=""
    cmsg=$(jq -r .msg "$wt.ready"); cardland'
  [ "$(st 'select(.step | IN("landed", "blocked")) | .step' | tr '\n' ' ')" = 'landed blocked ' ] \
    && grep -q 'could not write its leftover findings to the self-heals list' <<<"$(st 'select(.step == "blocked") | .reason')" || fail "a card whose findings could not be listed did not end landed, then blocked saying so: $(st 'select(.step | IN("landed", "blocked"))')"
  k=$ST/$(st 'select(.step == "blocked") | .kept'); grep -q 'seen again in review 2' "$k"/*.review || fail "the last review, of the findings that could not be listed, was not kept: $(ls "$k" 2>&1)"
}

# Bug it catches: cardreview() did not give judged() the tree before the last fix round (fixtree), so the judge's
# message after that fix lost the cited line the fix deleted (f2), though judgefindings() keeps it when given the tree.
# cardreview() is called in the state card() holds after fix round 1 (told(); refix and fixtree both set, as card()
# sets them), with the real judged(); the review session and the judge's call are stubbed, the judge's call keeping
# the message it is given.
# c7 of the checkpoint after_build with the new file f.txt (f1, f2, f3) added to its change, staged.
fwt() { ckpt after_build; printf '%s\n' f1 f2 f3 > "$FXWT/f.txt" && git -C "$FXWT" add f.txt || fail "c7's f.txt could not be staged"; }
t_judgedfixtree() {
  fwt
  printf '%s\n' '[P1] f.txt:2 f2 is wrong' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=2 rounds=0 rv=$REVIEW prv=""
    issue=$(jq -c ".[0]" "$STUB/issues.json"); fixtree=$(git -C "$wt" write-tree) && told 1 "printf \"%s\n\" f1 f3 > f.txt" && refix=1 || exit 3
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { echo "[]"; }
    reviewed() { printf "%s\n" "[P1] f.txt:2 the fix deleted f2" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; printf "%s\n" "$2" > "$T/$CASE/brief"; echo "{}"; }
    judgecall() { printf "%s\n" "$3" > "$T/$CASE/judged"; echo "{\"failed\": \"stub\"}"; return 1; }
    cardreview'
  # The review was told about fix round 1 (rereview()), so the case ran the path card() takes after a fix round.
  [ "$RC" = 0 ] && grep -qF "$FXWT.rounds/1.diff" "$T/$CASE/brief" 2>/dev/null \
    || fail "the review after fix round 1 (refix=1) was not told that round, so the case missed card()'s path after a fix round (exit $RC): $(cat "$T/$CASE/run.out" 2>&1)"
  [ "$RC" = 0 ] && [ "$(grep -A3 -xF '  Lines at f.txt:2 (the code before the last fix round):' "$T/$CASE/judged" 2>/dev/null)" = '  Lines at f.txt:2 (the code before the last fix round):
    1: f1
    2: f2
    3: f3' ] || fail "the judge's message after fix round 1 (review: [P1] f.txt:2 the fix deleted f2) lost the lines before that fix (exit $RC): $(cat "$T/$CASE/judged" "$T/$CASE/run.out" 2>&1)"
}

# Three reviews of card c7 as card() runs them, a fix round between each two: the real cardreview() and judged(), with
# the review session and the judge's call stubbed. The arguments are the findings each review reads, the judge's answers
# to the first two, and the change each of the first two fix rounds makes (told(), with fixtree and refix set as
# cardfix() sets them). The third review's judge has no answer: its message is kept, $T/$CASE/judged. card() keeps in
# ftree each ruled citation's first-ruling tree.
judgedthree() { # <review 1> <review 2> <review 3> <judge 1> <judge 2> <fix 1> <fix 2>
  fwt
  RV1=$1 RV2=$2 RV3=$3 JA1=$4 JA2=$5 FX1=$6 FX2=$7 fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=1 rounds=0 rv=$REVIEW prv="" refix="" fixtree=""
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { echo "[]"; }
    reviewed() { local k=RV$pass; printf "%s\n" "${!k}" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; echo "{}"; }
    judgecall() { local k=JA$pass; [ -z "${!k:-}" ] || { printf "%s\n" "${!k}" > "$1.judge"; echo "{}"; return 0; }; printf "%s\n" "$3" > "$T/$CASE/judged"; echo "{\"failed\": \"stub\"}"; return 1; }
    cardreview && fixtree=$(git -C "$wt" write-tree) && told 1 "$FX1" && refix=1 && pass=2 && cardreview \
      && fixtree=$(git -C "$wt" write-tree) && told 2 "$FX2" && refix=2 && pass=3 && cardreview || exit 3'
  [ "$RC" = 0 ] && [ -s "$T/$CASE/judged" ] || fail "the three reviews of the card did not reach the judge of the third (exit $RC): $(cat "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches (#1734): after two fix rounds the judge could not tell that round 1 changed the lines a repeated finding
# names after its ruling, as it was given the tree before round 2 alone (round 2 changes b.txt only). Review 1's judge
# rules the note at f.txt:2 not this change and accepts b.txt:1, which makes round 1 rewrite f.txt:2; review 2's judge
# declines an unrelated finding (b.txt:1), which must not replace the tree of the first ruling with one that holds round 1's rewrite.
t_judgedrulingtree() {
  judgedthree $'[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a real defect' $'[P2] b.txt:1 an unrelated note\n[P2] b.txt:1 a second real defect' '[P2] f.txt:2 the note is cut at 32 columns' \
    $'F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none' $'F1 DECLINE: other: unrelated\nF2 ACCEPT: harm: it is real. Cost to every card: none' \
    'printf "%s\n" f1 g2 f3 > f.txt; echo x >> b.txt' 'echo y >> b.txt'
  [ "$(grep -A3 -xF '  Lines at f.txt:2 (the code at the first ruling):' "$T/$CASE/judged")" = '  Lines at f.txt:2 (the code at the first ruling):
    1: f1
    2: f2
    3: f3' ] && ! grep -qxF '  Lines at f.txt:2 (the code before the last fix round):' "$T/$CASE/judged" \
    || fail "the judge's message after fix round 2 (round 1 rewrote f.txt:2 after the ruling, review 2 ruled an unrelated finding, round 2 changed b.txt) does not hold the lines as the first ruling saw them: $(cat "$T/$CASE/judged")"
}
# Bug it catches (#1734): a fix round made before the ruling made the ruling look stale, as the judge was given the tree
# before the card's first fix round. Review 1 rules nothing and round 1 rewrites f.txt:2; review 2 rules the note at
# f.txt:2 not this change, so the review after round 2 (b.txt only) has no change to f.txt:2 since the ruling. The judge
# reads f.txt:2 as staged from the inlined diff (+g2), which holds f.txt whole, so no staged block of it is added (#2939).
t_judgedrulingafter() {
  judgedthree '[P2] b.txt:1 a real defect' $'[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a second real defect' '[P2] f.txt:2 the note is cut at 32 columns' \
    'F1 ACCEPT: harm: it is real. Cost to every card: none' $'F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none' \
    'printf "%s\n" f1 g2 f3 > f.txt; echo x >> b.txt' 'echo y >> b.txt'
  grep -qxF '+g2' "$T/$CASE/judged" && ! grep -qE '^  Lines at f.txt:2 \(the code ' "$T/$CASE/judged" \
    || fail "the judge's message holds the lines as they were before a change that came before the ruling, so it would rule from the code on a repeat that keeps its ruling: $(cat "$T/$CASE/judged")"
}
# Bug it catches (hc04dbc8aa9ff): an unrelated ruling in review 1 set one card-wide ftree before fix round 1 rewrote
# f.txt:2, so review 3 got pre-fix-1 lines under `the code at the first ruling` though f.txt:2 was first ruled in review 2.
t_judgedrulingother() {
  judgedthree $'[P2] b.txt:1 an unrelated note\n[P2] b.txt:1 a real defect' $'[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a second real defect' '[P2] f.txt:2 the note is cut at 32 columns' \
    $'F1 DECLINE: other: unrelated\nF2 ACCEPT: harm: it is real. Cost to every card: none' $'F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none' \
    'printf "%s\n" f1 g2 f3 > f.txt; echo x >> b.txt' 'echo y >> b.txt'
  grep -qxF '+g2' "$T/$CASE/judged" && ! grep -qE '^  Lines at f.txt:2 \(the code ' "$T/$CASE/judged" \
    || fail "review 3 showed pre-fix-1 lines for f.txt:2 though it was first ruled in review 2 and unchanged after it: $(cat "$T/$CASE/judged")"
}
# Bug it catches (#1734): the judge was given the tree before the card's first fix round in place of the one before the
# last, so a line that round 1 added and round 2 deleted (z4) was not in its message. Review 1's judge rules f.txt:2
# (the ruling tree is from before round 1); round 1 appends z4; review 2 rules nothing; round 2 deletes z4.
t_judgeddeleted() {
  judgedthree $'[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a real defect' '[P2] b.txt:1 a second real defect' '[P1] f.txt:4 the fix deleted z4' \
    $'F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none' 'F1 ACCEPT: harm: it is real. Cost to every card: none' \
    'echo z4 >> f.txt' 'printf "%s\n" f1 f2 f3 > f.txt; echo y >> b.txt'
  [ "$(grep -A4 -xF '  Lines at f.txt:4 (the code before the last fix round):' "$T/$CASE/judged")" = '  Lines at f.txt:4 (the code before the last fix round):
    1: f1
    2: f2
    3: f3
    4: z4' ] || fail "the judge's message after fix round 2 does not hold the line round 1 added and round 2 deleted: $(cat "$T/$CASE/judged")"
}
# Bug it catches (#2649): a reviewer seat lookup that failed (modelsallowed(), or the ctlask seats that seat() runs
# through seatpy()) blocked the card as "the pack's models.allowed lists no reviewer model", a false configuration fault that
# sent the owner to a pack that was fine, and lost the real cause. Each entry (<stand-in>|<step>|<error>) forces one
# failure with a stand-in for one step of the lookup; the last call is the real lookup on a pack with no reviewer model.
t_reviewseatfail() {
  local f stub step err
  setup "[$(issue 7 2026-01-01)]"
  for f in 'seatpy() { echo "pylib.control: the seats broke" >&2; return 4; }|ctlask seats) failed with exit 4|the seats broke' \
    'seatpy() { :; }|gave 0 parts, not 5|' 'seatpy() { printf "%s\0" a b c d; }|gave 4 parts, not 5|' \
    'seatpy() { printf "%s\0" a b c d e; }|seat is not one this engine reads: b|' \
    'modelsallowed() { echo "packget broke" >&2; return 1; }|modelsallowed() failed|packget broke'; do
    IFS='|' read -r stub step err <<<"$f"
    fx_once "$stub"'; review "$CARDS/c7" brief'
    [ "$RC" != 0 ] && [ "$(wc -l < "$T/$CASE/run.out")" = 1 ] && grep -qF -- "$err" <<<"$(grep -F -- "$step" "$T/$CASE/run.out")" \
      && ! grep -q 'lists no reviewer model' "$T/$CASE/run.out" \
      || fail "review() with the lookup stand-in '$stub' gave no one-line reason naming the step ('$step') and its error ('$err'): exit $RC, $(cat "$T/$CASE/run.out")"
  done
  tune '.models.allowed = {claude: ["m"], "claude-reviewer": [], codex: []}'
  fx_once 'review "$CARDS/c7" brief'
  [ "$RC" != 0 ] && [ "$(cat "$T/$CASE/run.out")" = "the pack's models.allowed lists no reviewer model" ] \
    || fail "review() on a pack whose models.allowed is {claude: [m], claude-reviewer: [], codex: []} did not say it lists no reviewer model: exit $RC, $(cat "$T/$CASE/run.out")"
}
