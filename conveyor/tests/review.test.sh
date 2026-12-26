#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the review loop, landing and follow-ups.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"
# An old match outside the last 2,000 rows used to require reading every declined finding.
t_declinedtail() {
  setup '[]'
  fx_wt 'echo changed >> a.txt' a.txt first
  jq -cn 'range(2001) | {finding:"a.txt:1 line \(.)",why:"reason-\(.)",kind:(if . == 0 or . == 1 then "fixed" else "other" end)}' > "$ST/declined.jsonl"
  fx_in "donotraise $(printf %q "$FXWT") '{}'"
  [ "$RC" = 0 ] && grep -q reason-1 "$T/$CASE/run.out" && ! grep -q reason-0 "$T/$CASE/run.out" \
    || fail "review did not use the last 2,000 declined rows: $(cat "$T/$CASE/run.out")"
}

# A page of the repository says <text> (lines joined, spaces folded). A case that has just run the behaviour a page describes
# calls this with what the run showed, so the page and the run cannot disagree. Each case file that calls it defines its own,
# named after the file: the bug check puts only the card's test files on main's code, where a helper in lib.sh is missing,
# and the runner sources the case files into one shell, where one name cannot be defined twice.
pagesays_review() { grep -qF -- "$2" <<<"$(tr '\n' ' ' < "$SRC/../$1" | tr -s ' ')" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# A private key header, put together the same way: a hit of several words, which no one word of it makes.
KX="-----BEGIN PRIVATE"" KEY-----"
# c7 of the checkpoint after_build (its a.txt: one, two) with the line `cd <home>/bench` added as line 3, staged.
benchwt() { ckpt after_build; printf 'cd %s/bench\n' "$1" >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || fail "c7's line 3 could not be staged"; } # <home>
# c7 of the checkpoint after_build with the new file f.txt (f1, f2, f3) added to its change, staged.
fwt() { ckpt after_build; printf '%s\n' f1 f2 f3 > "$FXWT/f.txt" && git -C "$FXWT" add f.txt || fail "c7's f.txt could not be staged"; }
rev_die() { printf '%s\n' "$1" > "$T/$CASE/fail.msg"; exit 1; } # <message>, called inside rev_in
rev_in() { # <commands>: Zygote-backed fx_in with clean per-assertion failure reporting via rev_die
  rm -f "$T/$CASE/fail.msg"
  fx_in "$1"
  [ "$RC" = 0 ] || { [ -s "$T/$CASE/fail.msg" ] && fail "$(<"$T/$CASE/fail.msg")"; fail "exit $RC: $(cat "$T/$CASE/run.out")"; }
}
# Runs afterreview() in a subshell inside an already-loaded Zygote fx_in shell, preserving card()'s first-pass
# inputs, <before>/<after> hooks, and the serialized $AFTER JSON.
rev_after() { # <issue json> [<before>] [<after>]
  rm -f "$T/$CASE/after.json"
  # shellcheck disable=SC2034 # dynamic-scope variables read by afterreview() and caller <after> hooks
  ( wt=$FXWT ISSUE=$1 issue=$1 mode="" rounds=0 fin="" finend="{}"
    eval "$FIRSTPASS" || exit $?
    eval "${2:-:}" || exit $?
    eval "$AFTERREVIEW" || exit $?
    eval "${3:-:}" )
  local rc=$?
  AFTER=$(cat "$T/$CASE/after.json" 2>/dev/null)
  [ "$rc" = 0 ] && [ -n "$AFTER" ] || rev_die "afterreview could not be called, or the commands around it failed (exit $rc)"
}
# Resets $FXWT to <tree> via Git and removes $FXWT.* sidecars so grouped cases stay isolated.
rev_resetwt() { git -C "$FXWT" read-tree --reset -u "$1" && git -C "$FXWT" clean -fdq && rm -rf "$FXWT".*; } # <tree>
# Three reviews of card <card> (issue <issue>) on $FXWT as card() runs them, a fix round between each two, inside an
# already-loaded Zygote fx_in shell: the third judge's message is written to <out file>.
rev_judgedthree() { # <card> <issue num> <out file> <rv1> <rv2> <rv3> <ja1> <ja2> <fx1> <fx2>
  # shellcheck disable=SC2034 # dynamic-scope variables read by cardreview(), judged() and indirect ${!k}
  ( c=$1 n=$2 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=1 rounds=0 rv=$REVIEW prv="" refix="" fixtree=""
    RV1=$4 RV2=$5 RV3=$6 JA1=$7 JA2=$8 FX1=$9 FX2=${10} JOUT=$3
    issue=$(issue "$2" 2026-01-01)
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { echo "[]"; }
    reviewed() { local k=RV$pass; printf '%s\n' "${!k}" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$1.review"; echo "{}"; }
    judgecall() { local k=JA$pass; [ -z "${!k:-}" ] || { printf '%s\n' "${!k}" > "$1.judge"; echo "{}"; return 0; }; printf '%s\n' "$3" > "$JOUT"; echo '{"failed": "stub"}'; return 1; }
    cardreview && fixtree=$(git -C "$wt" write-tree) && told 1 "$FX1" && refix=1 && pass=2 && cardreview \
      && fixtree=$(git -C "$wt" write-tree) && told 2 "$FX2" && refix=2 && pass=3 && cardreview ) \
    && [ -s "$3" ] || rev_die "the three reviews of card $1 did not reach the judge of the third"
}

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
  { printf '[P1] '; printf 'a%.0s' {1..1495}; echo; cat "$STUB/review.1"; } > "$STUB/review.0"; mv "$STUB/review.0" "$STUB/review.1"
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
  # marked 1500-character line is one P1 and that finding the other (the reason alone gives 1).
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

# Bugs: an UNPROVEN line holds a GO, is counted as a finding, or is dropped from the review's record; the reviewer is
# not asked for a proof or the three angles; a last NO-GO with only an UNPROVEN line (below or at the depth cap) blocks
# without quoting that line; a proven finding beside a GO lets the card land or files UNPROVEN or omits the fix brief's
# same-mistake instruction; a review-1 NO-GO with only UNPROVEN (#1020) starts a fix session or drops its line (#1436).
t_unproven() {
  ckpt after_build
  local F='[P1] a.txt:1 wrong word. Proof: a.txt line 2 reads "two"' U cap
  U="UNPROVEN: the sandbox could not start git diff $(printf 'x%.0s' {1..300})"
  cap=$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up to #5.\n\nFollow-up depth: 3"')
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  F=$F U=$U CAPISSUE=$cap rev_in '
    i7=$(jq -c ".[0]" "$STUB/issues.json")
    # 1. UNPROVEN beside GO + review prompt checks (unproven).
    printf "%s\n" "UNPROVEN: b.txt may be read before it is written" "USER-VISIBLE: no" "VERDICT: GO" > "$STUB/r.review"
    out=$(verdict "$STUB/r.review"; counts "$STUB/r.review"; echo "[$(leftovers "$STUB/r.review")]"; grep -Ev "$UNRECORDED" "$STUB/r.review"; echo ---)
    [ "$(sed -n 1,3p <<<"$out" | tr "\n" " ")" = "GO {\"P0\":0,\"P1\":0,\"P2\":0,\"P3\":0} [] " ] || rev_die "a review whose only other line is UNPROVEN is not a GO with no finding counted: $out"
    [ "$(sed -n "4,/^---$/p" <<<"$out" | sed -n 1p)" = "UNPROVEN: b.txt may be read before it is written" ] || rev_die "the UNPROVEN line is not in the review'\''s record"
    grep -q "Proof: <proof>" <<<"$REVIEW" && grep -qF "A problem you cannot prove that way is one line \`UNPROVEN: what\`" <<<"$(tr "\n" " " <<<"$REVIEW")" \
      && grep -q "look for the same mistake elsewhere in the staged change" <<<"$REVIEW" && grep -q "^- bypass and trust:" <<<"$REVIEW" \
      && grep -q "^- behaviour:" <<<"$REVIEW" && grep -q "^- tests and words:" <<<"$REVIEW" && grep -q "is a P1 finding" <<<"$REVIEW" \
      && grep -q "a smaller change that fully solves the issue is a finding" <<<"$REVIEW" || rev_die "the reviewer is not asked for proofs, the same mistake elsewhere, the angles or the checks"
    # 2. Last NO-GO with only UNPROVEN (lastnogounproven).
    printf "%s\n" "UNPROVEN: b.txt may be read before it is written" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$STUB/r.review"
    out=$(followups c1-7 "$i7" "$STUB/r.review" 2>&1); rc=$?
    [ "$rc" != 0 ] && [ "$out" = "the last review said NO-GO and named no finding to file: UNPROVEN: b.txt may be read before it is written" ] && [ ! -e "$STUB/filed" ] \
      || rev_die "a last NO-GO with only an UNPROVEN line did not block with that line (exit $rc): $out"
    # 3. Proven finding beside GO + fix brief (proven).
    printf "%s\n" "$F" "UNPROVEN: b.txt may be stale" "USER-VISIBLE: no" "VERDICT: GO" > "$STUB/r.review"
    out=$(verdict "$STUB/r.review"; counts "$STUB/r.review" | jq .P1; followups c1-7 "$i7" "$STUB/r.review")
    [ "$(tr "\n" " " <<<"$out")" = "NO-GO 1 [100101] " ] || rev_die "a proven finding beside a GO did not make it a NO-GO, or the UNPROVEN line was counted or filed: $out"
    [ "$(jq -r .title "$STUB/filed")" = "$F" ] || rev_die "follow-ups filed after the last NO-GO are not the proven finding alone: $(cat "$STUB/filed")"
    rm -f "$STUB/filed" && cp "$STUB/r.review" "$FXWT.review"
    rev_after "$i7" "" '\''fixprompt "" "$(fixlines "$wt" "$(numbered "$wt")")" > "$T/$CASE/fix"'\''
    [ "$AFTER" = "{\"res\":\"NO-GO\",\"after\":\"fix\",\"last\":\"\",\"stop\":\"\",\"hard\":\"\",\"last0\":\"\",\"isfu\":\"\",\"priv\":\"\",\"why\":\"\"}" ] || rev_die "a proven finding beside a GO on the first review did not go to a fix round: $AFTER"
    grep -qx "# Reviewer findings: fix these findings, and every other place in this change that makes the same mistake; nothing else" "$T/$CASE/fix" && grep -qxF "E1 $F" "$T/$CASE/fix" \
      || rev_die "the fix session'\''s brief lacks the same-mistake instruction or the proven finding: $(cat "$T/$CASE/fix")"
    # 4. Review-1 NO-GO with only UNPROVEN blocks without a fix session (nogounproven).
    printf "%s\n" "$U" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    ( wt=$FXWT issue=$i7 mode="" rounds=0 fin="" finend="{}" c=c7 n=7 rline="" fixed=0 sprompt="" br="" go=end
      eval "$FIRSTPASS"; session() { echo "$*" >> "$STUB/fixes"; }; res=$(verdict "$wt.review"); cardfix )
    [ ! -e "$STUB/fixes" ] || rev_die "a fix session was started for a NO-GO with no finding: $(cat "$STUB/fixes")"
    # 5. Last NO-GO with only UNPROVEN at depth cap (capnogounproven), on a clean Git worktree removed via Git.
    git -C "$R" worktree add -q --detach "$CARDS/c7cap" && echo two >> "$CARDS/c7cap/a.txt" && git -C "$CARDS/c7cap" add a.txt || rev_die "c7cap worktree failed"
    printf "%s\n" "UNPROVEN: b.txt may be read before it is written" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$CARDS/c7cap.review"
    ( releasewait() { :; };
      c=c7cap n=7 wt=$CARDS/c7cap issue=$CAPISSUE last=1 isfu=1 res=NO-GO merged="" earlier="" br="" mates=(); cardland )
    [ ! -e "$CARDS/c7cap" ] || git -C "$R" worktree remove --force "$CARDS/c7cap" 2>/dev/null
    rm -rf "$CARDS/c7cap".*; git -C "$R" worktree prune'
  [ "$(st 'select(.card == "c7" and .step == "blocked") | .reason')" = "review 1 is NO-GO with no finding to fix: ${U:0:200}" ] \
    || fail "the block does not quote the review's UNPROVEN line: $(st 'select(.card == "c7" and .step == "blocked") | .reason')"
  # Bug (#1436): the guide's list of how the fix loop ends had no block for a NO-GO with no finding; the call above blocked on review 1.
  pagesays_review docs/cards.md 'review <n> is NO-GO with no finding to fix:' "the card blocked with: $(st 'select(.card == "c7" and .step == "blocked") | .reason' | cut -c1-80)"
  pagesays_review docs/cards.md 'blocks the card when none of the reasons above ends the loop at that review' "a NO-GO of an unproven line alone blocked the card"
  [ "$(st 'select(.card == "c7cap" and .issue == 7 and .step == "blocked") | .reason')" = 'the last review said NO-GO and named no finding to file: UNPROVEN: b.txt may be read before it is written' ] \
    && [ ! -e "$STUB/filed" ] || fail "a last NO-GO at the depth cap with only an UNPROVEN line did not block with that line: $(st 'select(.card == "c7cap")')"
}

# Bugs: a leftover finding is not filed, or filed with the wrong mark, depth, labels or milestone; a NEW CARD line is
# filed as one; a depth-1 follow-up under MAX_DEPTH declines findings instead of filing at depth 2; a labelled follow-up
# with no depth line counts as depth 0 (fuknown); a body past a pipe's 64 KiB hides its depth line (fuknownlong); an
# unwritable self-heals list fails silently in capheals() (declinefail).
t_leftover() {
  setup "[$(issue 7 2026-01-01 area:billing P3 | jq -c '.milestone = {title: "M1"}')]"
  local flong fknown
  flong=$(issue 8 2026-01-02 bug P1 | jq -c '.body = "Follow-up depth: 2\n" + (("filler text " * 70 + "\n") * 100)')
  [ "$(jq -r .body <<<"$flong" | wc -c)" -gt 65536 ] || fail "#8's body fits a pipe"
  fknown=$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up to #5"')
  echo "$NOGO3" > "$STUB/r.review"
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  FKNOWN=$fknown FLONG=$flong rev_in '
    # 1. Leftover follow-up filing across depths 0 and 1 (leftover).
    i7=$(jq -c ".[0]" "$STUB/issues.json")
    out=$(fudepth "$i7"; followups c1-7 "$i7" "$STUB/r.review"; i1=$(jq -c "select(.number == 100101)" "$STUB/filed"); fudepth "$i1"; echo "$MAX_DEPTH"; followups c2-100101 "$i1" "$STUB/r.review")
    [ "$(tr "\n" " " <<<"$out")" = "0 [100101] 1 3 [100102] " ] || rev_die "the follow-ups of #7, or those of its depth-1 follow-up under the cap of 3, were not filed: $out"
    [ "$(jq -rs ".[:1][] | [.title, (.labels | map(.name) | join(\" \")), .milestone.title] | join(\" | \")" "$STUB/filed")" = "Review follow-ups of #7: 3 findings | conveyor-followup bug P0 area:billing | M1" ] \
      && [ "$(jq -rs ".[0].body | split(\"\n\")[] | select(startswith(\"Finding: \"))" "$STUB/filed" | tr "\n" "|")" = "Finding: [P0] a.txt:1 wrong word|Finding: b.txt:22 no mark here|Finding: [P2] c.txt:3 a nit|" ] \
      || rev_die "follow-ups filed: $(cat "$STUB/filed")"
    [ "$(jq -rs --arg c c1-7 ".[:1] | map(select((.body | contains(\"#7\")) and (.body | contains(\$c)) and (.body | test(\"(^|\n)Follow-up depth: 1(\n|$)\")))) | length" "$STUB/filed")" = 1 ] \
      && grep -qx "Where: b.txt:22" <<<"$(jq -rs ".[0].body" "$STUB/filed")" || rev_die "a follow-up'\''s body lacks the parent, the card, the file:line or the depth line: $(cat "$STUB/filed")"
    [ "$(jq -rs --arg c c2-100101 ".[1:] | map(select((.body | contains(\"Follow-up to #100101 (Conveyor card \(\$c))\")) and (.body | test(\"(^|\n)Follow-up depth: 2(\n|$)\")) and (.body | [scan(\"(?:^|\n)Finding: \")] | length == 2))) | length" "$STUB/filed")" = 1 ] \
      || rev_die "a depth-1 follow-up'\''s follow-up does not name its parent, hold its two findings, or carry depth 2: $(tail -n 1 "$STUB/filed")"
    [ ! -e "$ST/declined.jsonl" ] || rev_die "a follow-up'\''s card declined a finding: $(cat "$ST/declined.jsonl")"
    # 2. Labelled follow-up with no depth line counts as depth 1 and files depth 2 (fuknown).
    rm -f "$STUB/filed" "$STUB/next"; echo "$NOGO" > "$STUB/r.review"
    out=$(fudepth "$FKNOWN"; followups c1-7 "$FKNOWN" "$STUB/r.review")
    [ "$(tr "\n" " " <<<"$out")" = "1 [100101] " ] || rev_die "a labelled issue with no depth line is not at depth 1: $out"
    grep -qx "Follow-up depth: 2" <<<"$(jq -r .body "$STUB/filed")" || rev_die "a follow-up of a labelled issue with no depth line is not at depth 2: $(cat "$STUB/filed")"
    # 3. Body past 64 KiB pipe buffer still reads depth 2 (fuknownlong).
    out=$(fudepth "$FLONG")
    [ "$out" = 2 ] || rev_die "the depth line of a body past 64 KiB is not read: $out"
    # 4. Unwritable selfheals.jsonl fails capheals() naming the path (declinefail).
    mkdir -p "$ST/selfheals.jsonl"
    out=$(printf "%s\n" "[P1] a.txt:1 wrong word" | capheals c1-7 7 "$i7" 2>&1); rc=$?
    [ "$rc" != 0 ] && grep -q "^conveyor: card c1-7: its findings at the follow-up depth cap could not be written to " <<<"$out" \
      || rev_die "a self-heals list that cannot be written did not fail capheals() saying so: exit $rc, $out"'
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
  # as a third NO-GO is, in two reviews. The follow-ups need only be picked: their builds fail terminally with tokens
  # (no API retry, no-start, auto-return or review), and rules.testskip skips the Test step.
  ctlset '.rules.testskip = true | .rules.p3fix = true'
  tune '.tunables.poll = 1'; watchturns; mkfifo "$STUB/f8" "$STUB/turned" || fail "the case's FIFOs could not be made"
  # Two loop turns under load can outlast gh's 60 s. The case deadline bounds the FIFO wait.
  timeout() {
    if [[ ${*:2:3} == 'gh issue create' ]]; then "${@:2}"; else command timeout "$@"; fi
  }
  export -f timeout
  # shellcheck disable=SC2016 # expanded where the loop's turn hook runs
  # A signal opens its FIFO read-write, so it never waits for a reader; each waiter opens its FIFO before it looks for
  # the signal's mark, so a signal given before it reads stays in the FIFO, and one given before it opened is the mark.
  atturn 'jq -e "select(.issue == 8 and .step == \"blocked\")" "$ST/cards.jsonl" > /dev/null || exit 1
    echo >> "$STUB/after8"; [ "$(wc -l < "$STUB/after8")" -ge 2 ] || exit 1; exec 4<> "$STUB/turned"; echo >&4'
  echo '[ "$n" != 100102 ] || { exec 5<> "$STUB/turned"; : > "$STUB/f8.done"; exec 4<> "$STUB/f8"; echo >&4; exec 4>&-; read -r -u 5 _; exec 5>&-; }' > "$STUB/create-cmd"
  # stub: #8 waits for #100101's filing (f8/f8.done) then fails terminally; #7 builds; follow-ups fail terminally with tokens (no API-retry, no-start, auto-return or empty-change review paths)
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo '2.1.337 (Claude Code)'; exit 0; }
[ "${1:-}" != --help ] || { echo 'Usage: claude [options] [command] [prompt]'; exit 0; }
fail='{"type":"result","is_error":true,"result":"build failed","num_turns":2,"usage":{"input_tokens":10,"output_tokens":5}}'
case $(cat) in
  *'# Issue #8:'*) exec 3<> "$STUB/f8"; [ -e "$STUB/f8.done" ] || read -r -u 3 _; printf '%s\n' "$fail"; exit 1 ;;
  *'# Issue #7:'*) . "$STUB/build"; echo '{"type":"result","is_error":false,"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":999,"output_tokens":5}}' ;;
  *) printf '%s\n' "$fail"; exit 1 ;;
esac
EOF
  # Every review's answer: nine findings, so its follow-ups are two (FUMAX, 8 a follow-up: #1893).
  { for i in 1 2 3 4 5 6 7 8; do printf '[P2] a.txt:%s a nit %s\n' "$i" "$i"; done; printf '[P3] c.txt:3 a style nit\nUSER-VISIBLE: no\nVERDICT: NO-GO\n'; } > "$STUB/codex-answer"
  # loop: when the loop picks again, across two cards and the follow-ups one files, is run()'s own turn order
  loop run >/dev/null || fail "run exited non-zero"
  steps=$(st 'select(.step | IN("picked", "landed", "filed", "blocked")) | "\(.issue) \(.step)"')
  at() { grep -nx "$1" <<<"$steps" | cut -d: -f1; }
  [ "$(st 'select(.step == "filed") | [.issue, .followups] | tojson' | tr '\n' ' ')" = '[7,[100101,100102]] ' ] \
    && [ "$(st 'select(.step == "picked" and .issue > 100000) | .issue' | sort | tr '\n' ' ')" = '100101 100102 ' ] \
    || fail "the follow-ups were not picked in the run that filed them: $(tr '\n' ',' <<<"$steps") $(st 'select(.issue == 7 and .step == "blocked") | .reason, .tail? // empty')"
  [ "$(at '7 landed')" -lt "$(at '8 blocked')" ] && [ "$(at '8 blocked')" -lt "$(at '7 filed')" ] \
    || fail "the test made no pick while #7's follow-ups were being filed after its landing: $(tr '\n' ',' <<<"$steps")"
  [ "$(at '7 filed')" -lt "$(at '100101 picked')" ] || fail "follow-up #100101 was picked before its parent filed it: $(tr '\n' ',' <<<"$steps")"
}

# #2745 D2: the follow-ups are filed after the landing (landfile(), lib/cardland.sh), so a filing that fails leaves the
# change on main, and the card blocked saying the card landed but its follow-ups could not be filed. Bugs: the landing
# was undone or the card ended landed and clean; the follow-ups already filed stay open beside the findings the kept
# review holds; a card blocked after a review does not post that review's findings; a blocked card's kept artifacts were
# deleted with its worktree.
t_filefail() {
  # Under maxReviews=2, review 1 triggers 1 fix round (creating rounds) and review 2 (9 P2s, no P0/P1) is terminal.
  setup "[$(issue 7 2026-01-01)]"; tune '.review.maxReviews = 2'; moved 1 "$NOGO3" > "$STUB/review.1"; head=$(git -C "$R" rev-parse HEAD)
  # Nine findings, so the ninth (b.txt:22) is a follow-up of its own (FUMAX, 8 a follow-up: #1893), filed after the first eight.
  { for i in 1 2 3 4 5 6 7 8; do printf '[P2] a.txt:%s wrong word %s\n' "$i" "$i"; done; printf '%s\n' '[P2] b.txt:22 no mark here' 'USER-VISIBLE: no' 'VERDICT: NO-GO'; } > "$STUB/review.2"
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

# Bugs: in a public repo, a follow-up quoting a home path/escaped path/private key header is refused unmasked (privmask);
# a privacy hit on the card's own added line is not detected by privown() or another file's is (privfix); afterreview()
# fails to land a last P0 in a private repo (#2814) or send a public own-line hit to a fix round with fixlines
# (privfixrun); a missing or unopenable socket terms file in host.json disables privown()'s built-in hit (#1502).
t_privmask() {
  benchwt "$HX"
  [ ! -e "$STUB/visibility" ] || fail "the case's repository is not the gh stub's default, private"
  python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/$CASE/sock" || fail "no socket made"
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  KX=$KX rev_in '
    i7=$(jq -c ".[0]" "$STUB/issues.json")
    # 1. afterreview() private repo lands last P0 (#2814), public repo sends own-line hit to fix round (privfixrun).
    printf "%s\n" "[P0] a.txt:3 flags $HX/bench" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    rev_after "$i7" "pass=3 p1fix=1"
    [ "$(jq -c "[.after, .priv, .last0]" <<<"$AFTER")" = "$(jq -cn --arg p "[P0] a.txt:3 flags $HX/bench" "[\"last\", \"\", \$p]")" ] \
      || rev_die "in a private repository, the privacy finding on the card'\''s own line on its last review did not land as a last P0: $AFTER"
    echo PUBLIC > "$STUB/visibility" # the private read above is kept for an hour: the run clears it (PRIVVIS)
    rev_after "$i7" "rm -f \"\$PRIVVIS\"; pass=3" '\''fixlines "$wt" "$(numbered "$wt")" > "$T/$CASE/fix"'\''
    [ "$AFTER" = "$(jq -cn --arg p "[P0] a.txt:3 flags $HX/bench" "{res: \"NO-GO\", after: \"fix\", last: \"\", stop: \"\", hard: \"\", last0: \"\", isfu: \"\", priv: \$p, why: \"\"}")" ] \
      || rev_die "the privacy finding on the card'\''s own line on its last review did not go to a fix round: $AFTER"
    grep -qxF "E1 [P0] a.txt:3 flags $HX/bench" "$T/$CASE/fix" || rev_die "the fix round is not told the privacy finding: $(cat "$T/$CASE/fix")"
    # 2. Public follow-up masks home path, escaped home path, and private key header (privmask).
    printf "%s\n" "[P2] b.txt:3 reads $HX/notes, and ${HX//\//\\/} and $KX too" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$STUB/r.review"
    out=$(followups c1-7 "$i7" "$STUB/r.review") && [ "$out" = "[100101]" ] || rev_die "the follow-up was not filed: $out"
    [ "$(jq -r .title "$STUB/filed")" = "[P2] b.txt:3 reads <home path> and <home path> and <token> too" ] && grep -q "Conveyor masked the parts" <<<"$(jq -r .body "$STUB/filed")" \
      && ! grep -qF -e "${HX#/}" -e "${KX#-----}" "$STUB/filed" || rev_die "the follow-up'\''s text is not masked, or does not say so: $(cat "$STUB/filed")"
    # 3. privown() flags own added line and ignores another path (privfix).
    out=$(privown "$FXWT" 2>&1; echo ---; printf "%s\n" "[P0] b.txt:3 flags $HX/other" "VERDICT: NO-GO" > "$FXWT.review"; privown "$FXWT" 2>&1)
    [ "$out" = "[P0] a.txt:3 flags $HX/bench
---" ] || rev_die "the privacy finding on the card'\''s own line is not found as one, or one on a line the card did not add is: $out"
    # 4 & 5. Missing and socket terms files in host.json still detect built-in home path (#1502: privownterms, privownsocket).
    printf "%s\n" "[P0] a.txt:3 flags $HX/bench" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    mkdir -p "${HOST%/*}"
    for t in "$STUB/none" "$T/$CASE/sock"; do
      jq -n --arg t "$t" "{terms: \$t}" > "$HOST"
      out=$(privown "$FXWT" 2>&1); rc=$?
      [ "$rc" = 0 ] && [ "$out" = "[P0] a.txt:3 flags $HX/bench" ] || { rm -f "$HOST"; rev_die "privown with a host file naming unreadable terms file ($t) did not find the home path the card adds (exit $rc): $out"; }
    done
    rm -f "$HOST"'
}

# Issue 1670: a privacy hit on a last review gets fix sessions until cleared (#1385, #1436: privfixagain), and one still
# present after PRIVFIXES (3) fix rounds shuts the card with its patch kept and logs it as a possible false hit on
# selfheals.jsonl without entering Needs you or giving a new P1 on review 6 a 4th round (privshut).
t_privshut() {
  local HY=/hom"e"/y # a home path, put together as HX is
  benchwt "$HY"; echo PUBLIC > "$STUB/visibility" # c7's picked line is the checkpoint's
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  HY=$HY ISSUE=$(issue 7 2026-01-01) rev_in '
    base=$(git -C "$FXWT" write-tree) || rev_die "write-tree failed"
    # 1. Hit removed on second fix session lands on review 5 (privfixagain).
    printf "%s\n" "[P2] a.txt:3 flags $HY/bench" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    ( wt=$FXWT issue=$ISSUE mode="" rounds=0 fin="" finend="{}" c=c7 n=7 rline="" fixed=0 sprompt="" br="" go=end; eval "$FIRSTPASS"; privfix=0
      block() { printf "%s\n" "$4" >> "$T/$CASE/blocked1"; }; checked() { :; }
      session() { [ "$fixed" = 0 ] || sed -i "/bench/d" "$1/a.txt"; }
      for pass in 3 4 5; do
        [ "$pass" != 5 ] || printf "%s\n" "[P2] c.txt:3 a nit" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
        res=$(verdict "$wt.review"); go=end; cardfix; echo "$pass $after [$go] $privfix" >> "$T/$CASE/after1"
      done ) || rev_die "privfixagain failed"
    # 2. Reset worktree via Git and verify hit surviving 3 fix rounds shuts the card cleanly (privshut).
    rev_resetwt "$base" || rev_die "resetwt failed"
    printf "%s\n" "[P2] a.txt:3 flags $HY/bench" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    ( wt=$FXWT issue=$ISSUE mode="" rounds=0 fin="" finend="{}" c=c7 n=7 rline="" fixed=0 sprompt="" br="" go=end; eval "$FIRSTPASS"; privfix=0
      checked() { :; }; session() { :; }
      eval "real$(declare -f locked)"; locked() { [ "$1" != shut ] || needsask; reallocked "$@"; }
      for pass in 3 4 5 6; do
        [ "$pass" != 6 ] || printf "%s\n" "[P2] a.txt:3 flags $HY/bench" "[P1] c.txt:9 drops what the issue asks" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
        res=$(verdict "$wt.review"); go=end; cardfix; echo "$pass $after [$go] $privfix" >> "$T/$CASE/after2"
      done )'
  [ "$(cat "$T/$CASE/after1" 2>/dev/null)" = $'3 fix [next] 1\n4 fix [next] 2\n5 last [] 2' ] && [ ! -e "$T/$CASE/blocked1" ] \
    || fail "a privacy hit (review: [P2] a.txt:3 flags \$HY/bench) that a second fix session takes out did not get two fix sessions and then land: $(cat "$T/$CASE/after1" "$T/$CASE/blocked1" 2>&1)"
  # Bug (#1436): the guide said a card has at most three reviews, but a fourth review follows the privacy fix round.
  pagesays_review docs/cards.md 'at most three times. One more review follows each fix of a privacy hit on the last review' "review 4 and 5 came after the privacy fixes: $(cat "$T/$CASE/after1")"
  [ "$(cat "$T/$CASE/after2" 2>/dev/null)" = $'3 fix [next] 1\n4 fix [next] 2\n5 fix [next] 3\n6 priv [end] 3' ] \
    || fail "a privacy hit that no fix session takes out (review: [P2] a.txt:3 flags \$HY/bench; review 6 adds [P1] c.txt:9) did not get exactly 3 fix sessions and then shut the card: $(cat "$T/$CASE/after2" 2>&1)"
  [ "$(st 'select(.card == "c7") | .step' | tail -n 1)" = closed ] && [ "$(st 'select(.card == "c7" and .step == "closed") | .reason')" = 'shut by the engine' ] \
    && grep -qF "after its 3 fix rounds: review 6 still holds it, so the card is shut with its work kept" <<<"$(st 'select(.card == "c7" and .step == "blocked") | .reason')" \
    && grep -qF bench "$ST/kept/c7/c7.patch" || fail "the card (review 6: [P2] a.txt:3 flags \$HY/bench) did not end shut by the engine with its patch kept: $(st 'select(.card == "c7")') $(ls "$ST/kept/c7" 2>&1)"
  [ "$(jq -c 'select(.card == "c7") | [.issue, .effect, .finding, (.why | startswith("a possible false hit of the privacy check"))]' "$ST/selfheals.jsonl" 2>&1)" = "[7,\"self-heals\",\"[P2] a.txt:3 flags $HY/bench\",true]" ] \
    || fail "the hit (review 6: [P2] a.txt:3 flags \$HY/bench) is not on the self-heals list as a possible false hit: $(cat "$ST/selfheals.jsonl" 2>&1)"
  ! grep -qF '"blocked-c7"' "$CONVEYOR_LEDGER" 2>/dev/null && [ "$(loop snapshot --fresh | jq -c '[.needsYou.blocked[], .needsYou.waiting[]] | map(.issue)')" = '[]' ] \
    || fail "the shut card (review 6: [P2] a.txt:3 flags \$HY/bench) is in Needs you, or needsask() put it to the owner before the shut: $(cat "$CONVEYOR_LEDGER" 2>&1) $(loop snapshot --fresh | jq -c .needsYou)"
  unset CONVEYOR_LEDGER
}

# Fix-discipline and depth-cap afterreview() checks on one Zygote-backed fx_in:
# - p1lastnew: new P1 on last review gets 1 fix round; after p1fix=1, P1 or P2 alone lands (#1670).
# - lastp0: P0 on last review gets 1 fix round (#2902); after p1fix=1, lands and files P0/P2 without declined P1 (#1670).
# - privfixthenp1: P1 after a privacy fix round still gets its own fix round (#1436, docs/cards.md).
# - deep: depth-3 follow-up repeat lands and parks finding as harm on selfheals.jsonl, never declined.jsonl (#1670).
t_fixdiscipline() {
  ckpt after_build
  local i7 deepi
  i7=$(issue 7 2026-01-01)
  deepi=$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up to #5.\n\nFollow-up depth: 3"')
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  I7=$i7 DEEPI=$deepi rev_in '
    base=$(git -C "$FXWT" write-tree) || rev_die "write-tree failed"
    # 1. p1lastnew
    printf "%s\n" "[P1] a.txt:3 drops what the issue asks" "[P2] c.txt:3 a nit" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    rev_after "$I7" "pass=3"
    [ "$(jq -c "[.after, .stop, .last]" <<<"$AFTER")" = "[\"fix\",\"\",\"\"]" ] || rev_die "a new P1 on the last review did not go to one fix round: $AFTER"
    rev_after "$I7" "pass=4 p1fix=1"
    [ "$(jq -c "[.after, .stop, .last]" <<<"$AFTER")" = "[\"last\",\"max-reviews\",\"1\"]" ] || rev_die "a new P1 after the P1 fix round (review 4: [P1] a.txt:3 drops what the issue asks) did not land: $AFTER"
    printf "%s\n" "[P2] c.txt:3 a nit" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    rev_after "$I7" "pass=4 p1fix=1"
    [ "$(jq -c "[.after, .stop, .last]" <<<"$AFTER")" = "[\"last\",\"max-reviews\",\"1\"]" ] || rev_die "a last review with only a P2 after the P1 fix round did not land: $AFTER"
    # 2. lastp0
    printf "%s\n" "[P0] a.txt:3 drops the payment" "[P2] c.txt:3 a nit" "DECLINED: [P1] b.txt:1 a matter of taste (judge: no defect)" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    rev_after "$I7" "pass=3" '\''c=c7 n=7 rline="" fixed=0 sprompt="" br="" t=0; checked() { :; }; session() { :; }; cardfix; echo "[$go] $p1fix" > "$T/$CASE/go"'\'' > "$T/$CASE/p0.out" 2>&1
    [ "$AFTER" = "{\"res\":\"NO-GO\",\"after\":\"fix\",\"last\":\"\",\"stop\":\"\",\"hard\":\"\",\"last0\":\"\",\"isfu\":\"\",\"priv\":\"\",\"why\":\"\"}" ] && [ "$(cat "$T/$CASE/go" 2>&1)" = "[next] 1" ] \
      && grep -qF "its last review holds a P0 or P1 finding, so it goes to one fix round and a review of that fix: [P0] a.txt:3 drops the payment" "$T/$CASE/p0.out" \
      || rev_die "a last NO-GO with a P0 (review 3: [P0] a.txt:3 drops the payment) did not go to its one fix round: $AFTER go $(cat "$T/$CASE/go" "$T/$CASE/p0.out" 2>&1)"
    rm -rf "$FXWT.rounds" # the review after the round finds the P0 again as a new one, not a repeat (stop max-reviews)
    rev_after "$I7" "pass=4 p1fix=1" '\''c=c7 n=7 rline=""; cardfix; echo "[$go]" > "$T/$CASE/go"; [ "$after" != last ] || [ -n "$isfu" ] || followups c7 "$issue" "$wt.review" > "$T/$CASE/ups"'\''
    [ "$AFTER" = "{\"res\":\"NO-GO\",\"after\":\"last\",\"last\":\"1\",\"stop\":\"max-reviews\",\"hard\":\"\",\"last0\":\"[P0] a.txt:3 drops the payment\",\"isfu\":\"\",\"priv\":\"\",\"why\":\"\"}" ] \
      && [ "$(cat "$T/$CASE/go" 2>&1)" = "[]" ] && [ -z "$(st "select(.step == \"blocked\")" 2>/dev/null)" ] \
      || rev_die "a last NO-GO with a P0 after its one fix round (review 4: [P0] a.txt:3 drops the payment) did not go on to land: $AFTER go $(cat "$T/$CASE/go" 2>&1)"
    [ "$(cat "$T/$CASE/ups" 2>&1)" = "[100101]" ] && [ "$(jq -r ".body | split(\"\n\")[] | select(startswith(\"Finding: \"))" "$STUB/filed" | tr "\n" "|")" = "Finding: [P0] a.txt:3 drops the payment|Finding: [P2] c.txt:3 a nit|" ] \
      || rev_die "the last review'\''s P0 and P2 were not filed as follow-ups, or its declined [P1] b.txt:1 was: $(cat "$T/$CASE/ups" "$STUB/filed" 2>&1)"
    # 3. privfixthenp1
    printf "%s\n" "[P1] a.txt:3 drops what the issue asks" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    rev_after "$I7" "pass=4 privfix=1"
    [ "$(jq -c "[.after, .stop, .last]" <<<"$AFTER")" = "[\"fix\",\"\",\"\"]" ] || rev_die "a P1 on review 4, after a privacy fix round, did not go to its own fix round: $AFTER"
    printf "%s\n" "$AFTER" > "$T/$CASE/pp1.4"
    # 4. deep (depth-3 follow-up repeat -> selfheals.jsonl as harm, not declined.jsonl)
    # The second review names a.txt:12, where the one appended line moves a.txt:11 (donewhen.sh rounded()), so it is the
    # same finding back; its text differs from review 1, so the listed one is known to come from the last review.
    rev_resetwt "$base" || rev_die "resetwt failed"
    for i in 1 2; do printf "%s\n" "[P2] a.txt:1$i wrong word" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$STUB/review.$i"; done
    cp "$STUB/review.1" "$FXWT.review"
    rev_after "$DEEPI" '\''told 1 "echo two >> a.txt" && cp "$STUB/review.2" "$wt.review" && pass=2'\'' \
      '\''[ -z "$isfu" ] || leftovers "$wt.review" | capheals c7 7 "$ISSUE"'\''
    [ "$AFTER" = "{\"res\":\"NO-GO\",\"after\":\"last\",\"last\":\"1\",\"stop\":\"repeat\",\"hard\":\"\",\"last0\":\"\",\"isfu\":\"1\",\"priv\":\"\",\"why\":\"\"}" ] \
      || rev_die "a depth-3 card'\''s last review did not land with its findings listed, not filed: $AFTER"
    [ "$(jq -c "[.issue, .finding, .effect, .why]" "$ST/selfheals.jsonl")" = "[7,\"[P2] a.txt:12 wrong word\",\"harm\",\"its issue is a follow-up at the depth cap of 3, so no deeper follow-up is filed\"]" ] \
      && [ ! -e "$ST/declined.jsonl" ] || rev_die "the depth-3 card'\''s leftover finding is not on the self-heals list once, with why, and off the declined list: $(cat "$ST/selfheals.jsonl" "$ST/declined.jsonl" 2>&1)"'
  pagesays_review docs/cards.md 'One more review follows each fix of a privacy hit on the last review, and one more follows the fix of a P0 or P1 on a last review' "review 4 held a P1 after the privacy fix and got a fix round: $(cat "$T/$CASE/pp1.4")"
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
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  ISSUE=$(issue 7 2026-01-01 conveyor-followup bug P1 | jq -c '.body = "Follow-up depth: 3"') fx_in 'releasewait() { :; };
    claim c7 "$FXWT" "$BASHPID" > /dev/null || exit 3
    c=c7 n=7 wt=$FXWT issue=$ISSUE last=1 isfu=1 res=NO-GO merged="" earlier="" br="" sprompt="" go="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived=""
    cmsg=$(jq -r .msg "$wt.ready"); cardland'
  [ "$(st 'select(.step | IN("landed", "blocked")) | .step' | tr '\n' ' ')" = 'landed blocked ' ] \
    && grep -q 'could not write its leftover findings to the self-heals list' <<<"$(st 'select(.step == "blocked") | .reason')" || fail "a card whose findings could not be listed did not end landed, then blocked saying so: $(st 'select(.step | IN("landed", "blocked"))')"
  k=$ST/$(st 'select(.step == "blocked") | .kept'); grep -q 'seen again in review 2' "$k"/*.review || fail "the last review, of the findings that could not be listed, was not kept: $(ls "$k" 2>&1)"
}

# Judgment-tree checks on one fwt worktree and one Zygote-backed fx_in (each scenario uses its own card/issue id and
# resets $FXWT via Git between runs):
# - judgedfixtree: cardreview() passes fixtree to judged() so deleted line f2 stays in the judge message.
# - judgedrulingtree (#1734): after 2 fix rounds, judge keeps first-ruling lines for f.txt:2, not pre-fix-2 lines.
# - judgedrulingafter (#1734, #2939): fix round before ruling does not show pre-fix-1 lines; staged +g2 suffices.
# - judgedrulingother (hc04dbc8aa9ff): unrelated review-1 ruling does not pin f.txt:2's tree before review-2 ruling.
# - judgeddeleted (#1734): line z4 added in round 1 and deleted in round 2 stays in pre-last-fix-round lines.
t_judgedtrees() {
  fwt
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  rev_in '
    base=$(git -C "$FXWT" write-tree) || rev_die "write-tree failed"
    # 1. judgedfixtree
    printf "%s\n" "[P1] f.txt:2 f2 is wrong" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    ( c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" pass=2 rounds=0 rv=$REVIEW prv=""
      issue=$(jq -c ".[0]" "$STUB/issues.json"); fixtree=$(git -C "$wt" write-tree) && told 1 "printf \"%s\n\" f1 f3 > f.txt" && refix=1 || exit 3
      redbrief() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }; minor() { :; }; judgeon() { echo "[]"; }
      reviewed() { printf "%s\n" "[P1] f.txt:2 the fix deleted f2" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$1.review"; printf "%s\n" "$2" > "$T/$CASE/brief"; echo "{}"; }
      judgecall() { printf "%s\n" "$3" > "$T/$CASE/j.fixtree"; echo "{\"failed\": \"stub\"}"; return 1; }
      cardreview ) || rev_die "judgedfixtree failed"
    grep -qF "$FXWT.rounds/1.diff" "$T/$CASE/brief" 2>/dev/null || rev_die "the review after fix round 1 (refix=1) was not told that round, so the case missed card()'\''s path after a fix round"
    [ "$(grep -A3 -xF "  Lines at f.txt:2 (the code before the last fix round):" "$T/$CASE/j.fixtree" 2>/dev/null)" = "  Lines at f.txt:2 (the code before the last fix round):
    1: f1
    2: f2
    3: f3" ] || rev_die "the judge'\''s message after fix round 1 (review: [P1] f.txt:2 the fix deleted f2) lost the lines before that fix: $(cat "$T/$CASE/j.fixtree" 2>&1)"
    # 2. judgedrulingtree
    rev_resetwt "$base" && rev_judgedthree c8 8 "$T/$CASE/j.rulingtree" \
      $'\''[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a real defect'\'' $'\''[P2] b.txt:1 an unrelated note\n[P2] b.txt:1 a second real defect'\'' "[P2] f.txt:2 the note is cut at 32 columns" \
      $'\''F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none'\'' $'\''F1 DECLINE: other: unrelated\nF2 ACCEPT: harm: it is real. Cost to every card: none'\'' \
      "printf \"%s\n\" f1 g2 f3 > f.txt; echo x >> b.txt" "echo y >> b.txt"
    [ "$(grep -A3 -xF "  Lines at f.txt:2 (the code at the first ruling):" "$T/$CASE/j.rulingtree")" = "  Lines at f.txt:2 (the code at the first ruling):
    1: f1
    2: f2
    3: f3" ] && ! grep -qxF "  Lines at f.txt:2 (the code before the last fix round):" "$T/$CASE/j.rulingtree" \
      || rev_die "the judge'\''s message after fix round 2 (round 1 rewrote f.txt:2 after the ruling, review 2 ruled an unrelated finding, round 2 changed b.txt) does not hold the lines as the first ruling saw them: $(cat "$T/$CASE/j.rulingtree")"
    # 3. judgedrulingafter
    rev_resetwt "$base" && rev_judgedthree c9 9 "$T/$CASE/j.rulingafter" \
      "[P2] b.txt:1 a real defect" $'\''[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a second real defect'\'' "[P2] f.txt:2 the note is cut at 32 columns" \
      "F1 ACCEPT: harm: it is real. Cost to every card: none" $'\''F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none'\'' \
      "printf \"%s\n\" f1 g2 f3 > f.txt; echo x >> b.txt" "echo y >> b.txt"
    grep -qxF "+g2" "$T/$CASE/j.rulingafter" && ! grep -qE "^  Lines at f.txt:2 \(the code " "$T/$CASE/j.rulingafter" \
      || rev_die "the judge'\''s message holds the lines as they were before a change that came before the ruling, so it would rule from the code on a repeat that keeps its ruling: $(cat "$T/$CASE/j.rulingafter")"
    # 4. judgedrulingother
    rev_resetwt "$base" && rev_judgedthree c10 10 "$T/$CASE/j.rulingother" \
      $'\''[P2] b.txt:1 an unrelated note\n[P2] b.txt:1 a real defect'\'' $'\''[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a second real defect'\'' "[P2] f.txt:2 the note is cut at 32 columns" \
      $'\''F1 DECLINE: other: unrelated\nF2 ACCEPT: harm: it is real. Cost to every card: none'\'' $'\''F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none'\'' \
      "printf \"%s\n\" f1 g2 f3 > f.txt; echo x >> b.txt" "echo y >> b.txt"
    grep -qxF "+g2" "$T/$CASE/j.rulingother" && ! grep -qE "^  Lines at f.txt:2 \(the code " "$T/$CASE/j.rulingother" \
      || rev_die "review 3 showed pre-fix-1 lines for f.txt:2 though it was first ruled in review 2 and unchanged after it: $(cat "$T/$CASE/j.rulingother")"
    # 5. judgeddeleted
    rev_resetwt "$base" && rev_judgedthree c11 11 "$T/$CASE/j.deleted" \
      $'\''[P2] f.txt:2 the note is cut at 24 columns\n[P2] b.txt:1 a real defect'\'' "[P2] b.txt:1 a second real defect" "[P1] f.txt:4 the fix deleted z4" \
      $'\''F1 DECLINE: not this change: the code before the change cuts it too\nF2 ACCEPT: harm: it is real. Cost to every card: none'\'' "F1 ACCEPT: harm: it is real. Cost to every card: none" \
      "echo z4 >> f.txt" "printf \"%s\n\" f1 f2 f3 > f.txt; echo y >> b.txt"
    [ "$(grep -A4 -xF "  Lines at f.txt:4 (the code before the last fix round):" "$T/$CASE/j.deleted")" = "  Lines at f.txt:4 (the code before the last fix round):
    1: f1
    2: f2
    3: f3
    4: z4" ] || rev_die "the judge'\''s message after fix round 2 does not hold the line round 1 added and round 2 deleted: $(cat "$T/$CASE/j.deleted")"'
}

# Bug it catches (#2649): a reviewer seat lookup that failed (modelcatalog(), or the ctlask seats that seat() runs
# through seatpy()) blocked the card as "no reviewer model could be resolved", hiding the real cause.
t_reviewseatfail() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  rev_in '
    for f in \
      '\''seatpy() { echo "pylib.control: the seats broke" >&2; return 4; }|ctlask seats) failed with exit 4|the seats broke'\'' \
      '\''seatpy() { :; }|gave 0 parts, not 5|'\'' \
      '\''seatpy() { printf "%s\0" a b c d; }|gave 4 parts, not 5|'\'' \
      '\''seatpy() { printf "%s\0" a b c d e; }|seat is not one this engine reads: b|'\'' \
      '\''modelcatalog() { echo "catalog broke" >&2; return 1; }|modelcatalog() failed|catalog broke'\''; do
      IFS="|" read -r stub step err <<<"$f"
      out=$(eval "$stub"; review "$CARDS/c7" brief 2>&1); rc=$?
      [ "$rc" != 0 ] && [ -n "$out" ] && [ "$(wc -l <<<"$out")" = 1 ] && grep -qF -- "$err" <<<"$(grep -F -- "$step" <<<"$out")" \
        && ! grep -q "no reviewer model could be resolved" <<<"$out" \
        || rev_die "review() with the lookup stand-in '\''$stub'\'' gave no one-line reason naming the step ('\''$step'\'') and its error ('\''$err'\''): exit $rc, $out"
    done'
}

# Bug (#3973): a plain opening sentence above the first marked finding counted as a P1 finding and became a follow-up
# item. Runs review() with a stand-in claudereview for opening prose, file:line, no marked line, trailing unmarked line,
# reviewer-written NOTE:/DECLINED: prefixes, and level/id/Proof: marks above the first [P1].
t_reviewopening() {
  ckpt after_build
  local O="I'\''ve traced the fix and this is the finished review." F='[P1] a.txt:1 wrong word. Proof: a.txt line 2 reads "two"'
  # shellcheck disable=SC2016 # expanded inside Zygote-backed fx_in
  O=$O F=$F rev_in '
    i7=$(jq -c ".[0]" "$STUB/issues.json"); issue=$i7
    seat() { echo "{\"model\":\"claude-test\",\"effort\":\"low\",\"agent\":\"claude\"}"; }
    seatwait() { :; }
    claudereview() { printf "%s\n" "$REVBODY" > "$1.review"; echo "{\"model\":\"claude-test\",\"effort\":\"low\",\"sec\":1}"; }
    runrev() { REVBODY=$1; rm -f "$FXWT.review" "$STUB/filed"; review "$FXWT" brief "$REVIEW" >/dev/null || rev_die "review failed"; }
    # 1. Opening sentence + one [P1] finding: marked NOTE:, kept in UNRECORDED, left out of fixlines(), counts 1 P1, NO-GO, 1 follow-up.
    runrev "$O"$'\''\n\n'\''"$F"$'\''\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
    grep -qxF "NOTE: $O" "$FXWT.review" || rev_die "opening line not marked NOTE:: $(cat "$FXWT.review")"
    grep -qxF "NOTE: $O" <<<"$(grep -Ev "$UNRECORDED" "$FXWT.review")" || rev_die "NOTE: line dropped from UNRECORDED"
    # Bug (#3973 E1): fixlines() passed NOTE: opening lines to the fix session.
    ! grep -q "^NOTE:" <<<"$(fixlines "$FXWT" "$(numbered "$FXWT")")" || rev_die "NOTE: line passed to fixlines()"
    [ "$(verdict "$FXWT.review")" = NO-GO ] && [ "$(counts "$FXWT.review")" = "{\"P0\":0,\"P1\":1,\"P2\":0,\"P3\":0}" ] \
      && [ "$(leftovers "$FXWT.review" | wc -l)" = 1 ] || rev_die "opening + [P1]: $(counts "$FXWT.review") / $(leftovers "$FXWT.review")"
    followups c1-7 "$i7" "$FXWT.review" >/dev/null || rev_die "followups failed"
    [ "$(jq -s length "$STUB/filed")" = 1 ] && [ "$(jq -r .title "$STUB/filed")" = "$F" ] || rev_die "expected 1 follow-up: $(cat "$STUB/filed")"
    # 2. Unmarked line naming file:line above [P1]: stays unmarked, counts 2 P1.
    runrev "a.txt:2 misses empty input"$'\''\n'\''"$F"$'\''\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
    ! grep -q "^NOTE:" "$FXWT.review" && [ "$(counts "$FXWT.review" | jq .P1)" = 2 ] || rev_die "file:line above [P1]: $(cat "$FXWT.review")"
    # 3. One unmarked line and no marked finding: stays unmarked, counts 1 P1, NO-GO.
    runrev "Drops empty input."$'\''\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
    ! grep -q "^NOTE:" "$FXWT.review" && [ "$(verdict "$FXWT.review")" = NO-GO ] && [ "$(counts "$FXWT.review" | jq .P1)" = 1 ] || rev_die "no marked finding: $(cat "$FXWT.review")"
    # 4. Unmarked line below [P1]: stays unmarked, counts 2 P1.
    runrev "$F"$'\''\nAlso forgot header check.\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
    ! grep -q "^NOTE:" "$FXWT.review" && [ "$(counts "$FXWT.review" | jq .P1)" = 2 ] || rev_die "unmarked below [P1]: $(cat "$FXWT.review")"
    # 5. Reviewer-written NOTE: (above, indented above, below, alone) and DECLINED: above [P1] stay findings, never re-wrapped.
    for body in "NOTE: hidden above"$'\''\n'\''"$F" "  NOTE: indented above"$'\''\n'\''"$F" "$F"$'\''\nNOTE: hidden below'\'' "DECLINED: hidden above"$'\''\n'\''"$F"; do
      runrev "$body"$'\''\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
      ! grep -q "^NOTE:" "$FXWT.review" && [ "$(counts "$FXWT.review" | jq .P1)" = 2 ] || rev_die "spoofed prefix ($body): $(cat "$FXWT.review")"
    done
    runrev "NOTE: hidden alone"$'\''\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
    ! grep -q "^NOTE:" "$FXWT.review" && [ "$(counts "$FXWT.review" | jq .P1)" = 1 ] || rev_die "NOTE: alone: $(cat "$FXWT.review")"
    # 6. Opening sentence with leading NOTE: spoof beside it, and [E1]/Proof:/[P2] above [P1].
    runrev "$O"$'\''\nNOTE: spoofed line\nSee [E1] regression\nMissing guard. Proof: empty input\n[P2] minor note\n'\''"$F"$'\''\nUSER-VISIBLE: no\nVERDICT: NO-GO'\''
    [ "$(grep -c "^NOTE:" "$FXWT.review")" = 1 ] && grep -qxF "NOTE: $O" "$FXWT.review" \
      && [ "$(counts "$FXWT.review")" = "{\"P0\":0,\"P1\":4,\"P2\":1,\"P3\":0}" ] || rev_die "mixed header lines: $(cat "$FXWT.review")"'
}
