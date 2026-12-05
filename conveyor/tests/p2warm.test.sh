#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the one fix round a card's P2 findings get, at any review, while the build session is warm
# (afterreview(), lib/card.sh: p2warm, p2warmed), when that session goes cold before the fix session starts (session1(), lib/session.sh: <worktree>.p2warm).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# Issue 2903: afterreview() gives review 1's P2 a fix round as the build session is warm, and then the wait for the
# model API before the fix session (apihold(), stubbed here to age the session's record by 400 seconds, past
# FIXRESUMEAGE's 280, as a pause that long does) lets that session go cold, through the real cardfix(), session() and
# session1(). Bug it catches: a fresh, cold fix session ran on findings that were to be filed; the card must run no
# session, and go on to land with the findings filed (last, new-p2), its .p2warm and .p2cold marks gone. Review
# 1's line is in the records, with no stop, when the API wait starts. Bug it catches too (review of #2903's fix): that
# line held back until the session was known warm, so a stop in the wait lost the review, and the dollar limit and
# the review's bookSec read the records without it. And (review of #2903, F1): review 1 kept no stop in the records,
# so `history reviews` (revdetail()) gave it loopEnd null and the Board's new-p2 count (reviewStops, which
# test_snapshot_reviewstops.py runs on such lines) left the card out unless a filed line came: the card writes one
# loopend line with the stop, which revdetail() gives review 1 as its loopEnd.
t_p2warmcold() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt base; echo '{}' > "$FXWT.settings"
  printf '%s\n' '[P2] a.txt:2 the count is one short' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 's=$(seat fix) && jq -cn --argjson s "$s" --argjson e "$EPOCHSECONDS" "{id: \"b1-2\", agent: \$s.agent, model: \$s.model, account: \"\", end: \$e, ctx: 60000}" > "$wt.claudelast"' \
    'c=c7 n=7 rline="{}" fixed=0 sprompt="" br=""
     apihold() { jq -r "select(.card == \"c7\" and .step == \"review\") | .stop // \"none\"" "'"$ST"'/cards.jsonl" > "$T/$CASE/atwait"; jq -c ".end -= 400" "$1.claudelast" > "$1.cl" && mv "$1.cl" "$1.claudelast"; }
     cardfix; jq -cn --arg g "$go" --arg a "$after" --arg l "$last" --argjson e "$ended" "{go: \$g, after: \$a, last: \$l, ended: \$e}" > "$T/$CASE/fix"; revdetail c7 > "$T/$CASE/rev"'
  [ "$(jq -c '[.after, .stop]' <<<"$AFTER")" = '["fix",""]' ] || fail "warm review 1 ([P2] a.txt:2 the count is one short) did not go to a fix round: $AFTER"
  [ "$(jq -c '[.reviews[] | .loopEnd]' "$T/$CASE/rev" 2>&1)" = '[{"stop":"new-p2","own":1,"rounds":0}]' ] \
    && [ "$(jq -c 'select(.card == "c7" and .step == "loopend") | [.result, .stop, .pass, .rounds]' "$ST/cards.jsonl" 2>&1)" = '["ok","new-p2",1,0]' ] \
    || fail "after its warm fix found the session cold, review 1 of c7 has no stop in the records: revdetail $(cat "$T/$CASE/rev" 2>&1); lines $(jq -c 'select(.card == "c7") | [.step, .stop]' "$ST/cards.jsonl" 2>&1 | tr '\n' ' ')"
  [ "$(jq -c . "$T/$CASE/fix" 2>&1)" = '{"go":"","after":"last","last":"1","ended":{"stop":"new-p2","pass":1,"rounds":0}}' ] && [ ! -s "$STUB/sessions" ] \
    && [ ! -e "$FXWT.p2warm" ] && [ ! -e "$FXWT.p2cold" ] \
    || fail "cardfix() after a 400-second API wait ran a cold fix, or did not go on to land as new-p2, or left .p2warm or .p2cold: $(cat "$T/$CASE/fix" 2>&1); sessions: $(cat "$STUB/sessions" 2>&1); $(ls "$FXWT".p2* 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/atwait" 2>&1)" = none ] \
    || fail "cardfix() with rline {} had not written review 1's one line, with no stop, when the API wait started: $(cat "$T/$CASE/atwait" 2>&1)"
}

# Review of #2903, F2: while the build session stays warm through the API wait, the fix round of review 1's P2 resumes
# that session (--resume with the id in <worktree>.claudelast), through the real cardfix(), session() and session1().
# Bug it catches: session1() found the session warm but started the fix fresh, without its id. The record holds the
# tools and route a Claude build records (cltools(), lib/claudelast.sh), as a Claude fix resumes only a session of the same.
t_p2warmresume() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt base; echo '{}' > "$FXWT.settings"
  printf '%s\n' '[P2] a.txt:2 the count is one short' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 's=$(seat fix) && jq -cn --argjson s "$s" --argjson e "$EPOCHSECONDS" --argjson t "$(cltools "$wt")" "{id: \"b1-2\", agent: \$s.agent, model: \$s.model, account: \"\", end: \$e, ctx: 60000} + \$t" > "$wt.claudelast"' \
    'c=c7 n=7 rline="{}" fixed=0 sprompt="" br=""; apihold() { :; }; cardfix || :'
  local s; s=$(head -n 1 "$STUB/sessions" 2>&1)
  [[ " $s " == *" --resume b1-2 "* ]] || fail "the warm fix of review 1's P2 did not resume the build session b1-2: ${s:-no session} $(cat "$T/$CASE/run.out")"
}

# Card c7's review 2, after review 1's P1 had its fix round (told 1), with the build session warm (<worktree>.claudelast
# <age> seconds old). P2WARM: review 1's P1, then review 2's one new harm P2.
P2WARM=('[P1] a.txt:1 the total is wrong' '[P2] a.txt:2 the count is one short')
# The record holds the tools and route a Claude build records (cltools()), as fixresume() resumes only a session of the same.
warmrec() { # <age>: the command, for afterrun's shell, that writes the build session's record <age> seconds old
  echo 's=$(seat fix) && jq -cn --argjson s "$s" --argjson e "$((EPOCHSECONDS - '"$1"'))" --argjson t "$(cltools "$wt")" "{id: \"b1-2\", agent: \$s.agent, model: \$s.model, account: \"\", end: \$e, ctx: 60000} + \$t" > "$wt.claudelast"'
}
review2() { # <age> [<after>]
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt base; echo '{}' > "$FXWT.settings"
  printf '%s\n' "${P2WARM[0]}" 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" "$(warmrec "$1")"'
    told 1 "echo fix1 >> a.txt" && printf "%s\n" "'"${P2WARM[1]}"'" "VERDICT: NO-GO" > "$wt.review" && pass=2' "${2:-}"
}

# Issue 2934: review 2 on gets the card's one warm P2 fix round too, and only one. Bug it catches: afterreview() gave
# that round to review 1 alone (pass 1, no rounds), so review 2's P2 ended the loop as new-p2 and was filed as a cold
# follow-up card while the warm session could fix it. Then the real cardfix() runs that round, and review 3
# (reviewsmax raised to 5, so max-reviews does not end it first) has a new harm P2 with the session warm again (the
# stub fix session leaves no record, so the case writes the one a real fix session leaves, and checks fixcanresume()):
# bug it catches, a warm round on each review (no once-a-card cap, p2warmed), the loop going on with P2 fixes that were
# to be filed.
t_p2warmreview2() {
  review2 0 'c=c7 n=7 rline="{}" fixed=0 sprompt="" br=""; apihold() { :; }; cardfix || :
    '"$(warmrec 0)"'; fixcanresume "$wt" || echo "review 3: the session is not warm" > "$T/$CASE/r2cold"
    echo "warmed=${p2warmed:-}" > "$T/$CASE/r2"; reviewsnow() { echo "5 1 on"; }
    told 2 "echo fix2 >> a.txt" && printf "%s\n" "[P2] b.txt:1 a new leak" "VERDICT: NO-GO" > "$wt.review" && pass=3
    res=$(verdict "$wt.review"); afterreview; echo "$after $stop $p2warm" >> "$T/$CASE/r2"'
  [ "$(jq -c '[.after, .stop]' <<<"$AFTER")" = '["fix",""]' ] || fail "warm review 2 (${P2WARM[1]}) after a P1 fix round did not go to a fix round: $AFTER"
  # Bug it catches: cardfix() set p2warmed at review 2 but ran no fix session, or a fresh one (told runs none, so the
  # one session logged is review 2's warm round).
  local s; s=$(cat "$STUB/sessions" 2>&1)
  [ "$(wc -l <<<"$s")" -eq 1 ] && [[ " $s " == *" --resume b1-2 "* ]] \
    || fail "cardfix() at warm review 2 (${P2WARM[1]}) did not run one fix session that resumes the build session b1-2: ${s:-no session} $(cat "$T/$CASE/run.out" 2>&1)"
  [ ! -e "$T/$CASE/r2cold" ] && [ "$(cat "$T/$CASE/r2" 2>&1)" = $'warmed=1\nlast new-p2 ' ] \
    || fail "review 3 ([P2] b.txt:1 a new leak), with the session warm after review 2's warm P2 round, did not end the loop as new-p2 (want 'warmed=1', 'last new-p2 '): $(cat "$T/$CASE/r2" "$T/$CASE/r2cold" 2>&1)"
}

# Issue 2934: review 2's P2 with the build session gone cold (its record 400 seconds old, past FIXRESUMEAGE's 280).
# Bug it catches: the warm round given at review 2 with no fixcanresume() check, so a cold fix session ran on
# findings that were to be filed.
t_p2warmcold2() {
  review2 400
  [ "$(jq -c '[.after, .last, .stop]' <<<"$AFTER")" = '["last","1","new-p2"]' ] \
    || fail "review 2 (${P2WARM[1]}) with the build session 400 seconds cold did not end the loop as new-p2: $AFTER"
}

# Self-heals list, of #2903's cold fallback. Bug it catches: card c7's loop ended as the warm session went cold, so
# its one stop is on its loopend line (review 1's line has none); it blocked on a landing conflict, and the retry c9
# ports its kept patch, which no longer applies. resumeplan() read the stop from filed and NO-GO review lines alone,
# so finend was {} and the port's filed line lost new-p2. Called as card() calls it, on c7's retried lines.
t_p2coldport() {
  setup '[]'
  jq -cn '{card: "c7", issue: 7, step: "review", result: "NO-GO", time: "2026-01-01T00:01:00Z", reason: "[P2] a.txt:1 a leak"},
      {card: "c7", issue: 7, step: "loopend", result: "ok", time: "2026-01-01T00:02:00Z", reason: "", stop: "new-p2", pass: 1, rounds: 0}
    | . + {tokens: {claude: 0, codex: 0}, sha: ""}' >> "$ST/cards.jsonl"
  mkdir -p "$ST/kept/c7"
  printf '%s\n' 'diff --git a/a.txt b/a.txt' '--- a/a.txt' '+++ b/a.txt' '@@ -1 +1 @@' '-not on main' '+new' > "$ST/kept/c7/c7.patch"
  printf '%s\n' '[P2] a.txt:1 a leak' 'VERDICT: NO-GO' > "$ST/kept/c7/c7.review"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'moveout ".card == \$c" --arg c c7 || exit 3
    n=7 c=c9 br="" wt=$CARDS/c9 issue="" vrule=off heldto="" inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err=""
    git -C "$R" worktree add -q --detach "$wt" HEAD || exit 3
    prior() { jq -cn --arg k "$ST/kept/c7" "{card: \"c7\", kept: \$k, reason: \"rebase onto main conflicts: a.txt\", by: \"\", review: (\$k + \"/c7.review\")}"; }
    resumeplan || exit 4; echo "mode $mode fin $fin finend $finend"'
  grep -qxF 'mode port fin NO-GO finend {"stop":"new-p2","pass":1,"rounds":0}' "$T/$CASE/run.out" \
    || fail "the port of c7's kept patch, whose loop ended on its loopend line (new-p2), did not take that stop: $(cat "$T/$CASE/run.out")"
}
