#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: failed sessions and reviews, the landing and the record.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: a failed or hung session or review leaves a card with no closing line, waits out the hang, lands anyway, or
# leaves its worktree. Each card's step runs as card() runs it (flfail, below), with no loop run.
t_fail() {
  setup '[]'; echo '{ echo "FAIL schema mismatch"; printf "a%.0s" {1..300}; echo; } >&2; exit 3' > "$STUB/build"; head=$(git -C "$R" rev-parse HEAD)
  flcard 7 :; flfail 7 build
  st 'select(.step == "blocked") | .reason' | grep -q 'build: .*exit 3' || fail "failed session not blocked with its exit: $(cat "$T/$CASE/run.out")"
  # The end of a failed session's errors is kept in whole lines: a long last line does not push the failing line out.
  st 'select(.step == "blocked") | .tail' | grep -qx 'FAIL schema mismatch' || fail "a failed session's errors lost their failing line: $(st 'select(.step == "blocked") | .tail')"
  echo 'exec sleep 30' > "$STUB/build"; start=$SECONDS # sleep: a build that hangs, cut by buildTimeout
  flcard 8 :; chmod a-w "$ST/kept"; tuned '.tunables.buildTimeout = 1' flfail 8 build; chmod u+w "$ST/kept"
  # Bug: every failed session's reason said "124 is the 3600s timeout", which misled on an exit 1. The timeout is
  # named only on the timeout's exit.
  st 'select(.issue == 7 and .step == "blocked") | .reason' | grep -q timeout && fail "a failed session's reason names the timeout on exit 3: $(st 'select(.issue == 7 and .step == "blocked") | .reason')"
  st 'select(.issue == 8 and .step == "blocked") | .reason' | grep -q '^build: session failed (exit 124, the 1s timeout)' || fail "hung session not blocked as timed out: $(st 'select(.issue == 8 and .step == "blocked") | .reason')"
  # Bug: a kept folder that cannot be written loses the evidence, and the blocked line names a folder that holds none.
  [ "$(st 'select(.issue == 8 and .step == "blocked") | .kept + (.reason | sub(".*evidence not moved.*"; "left"; "s"))')" = left ] \
    && [ "$(ls "$T/$CASE/cards" | sed 's/.*\.//' | tr '\n' ' ')" = "err out " ] || fail "evidence deleted, or a folder named, when it could not be kept: $(ls "$T/$CASE/cards")"
  rm -f "$T/$CASE"/cards/*.out "$T/$CASE"/cards/*.err
  echo '{ echo "FAIL schema mismatch"; printf "a%.0s" {1..300}; echo; } >&2; exit 3' > "$STUB/review-cmd"
  flcard 9 'echo two >> a.txt'; flfail 9 review
  st 'select(.issue == 9 and .step == "blocked") | .reason' | grep -q 'review 1: .*exit 3' || fail "failed review not blocked with its exit: $(cat "$T/$CASE/run.out")"
  # The reviewer's own words never reach a reason (it goes to a GitHub comment): its err is kept, the reason names the events file.
  # Bug: it said its words were in the kept events file, which is empty when the CLI wrote them to stderr alone, as here.
  [ "$(st 'select(.issue == 9 and .step == "blocked") | .tail')" = null ] && grep -qx 'FAIL schema mismatch' "$ST"/kept/c9-9/c9-9.review.err \
    && st 'select(.issue == 9 and .step == "blocked") | .reason' | grep -qF 'what its words in the kept events or err file say' \
    && st 'select(.issue == 9 and .step == "blocked") | .reason' | grep -qF 'its events are kept in c9-9.review.events' \
    || fail "a failed review's errors are in the blocked line, or not kept: $(st 'select(.issue == 9 and .step == "blocked") | [.reason, .tail]') $(ls "$ST"/kept/c9-9)"
  echo 'exec sleep 30' > "$STUB/review-cmd" # sleep: a review that hangs, cut by reviewTimeout
  flcard 10 'echo two >> a.txt'; tuned '.tunables.reviewTimeout = 1' flfail 10 review
  # The reason names the timeout, as the build's does (#1435: a reason with no timeout text passed).
  st 'select(.issue == 10 and .step == "blocked") | .reason' | grep -q 'review 1: .*exit 124, the 1s timeout' || fail "hung review not blocked as timed out: $(cat "$T/$CASE/run.out")"
  # Bug: a review that timed out with no readable usage wrote no spent, losing its model and seconds and
  # leaving the failed review out of the unpriced steps.
  [ "$(st 'select(.issue == 10 and .step == "blocked") | [.spent.step, (.spent.model | type), (.spent.sec | type), (.spent.unread | type), .spent.stats.turns] | tojson')" = '["review","string","number","string",0]' ] \
    || fail "a review that timed out with no usage wrote no spent: $(st 'select(.issue == 10 and .step == "blocked") | .spent')"
  lim=$(loadlimit 25 30) # under the review's 30 s hang
  [ $((SECONDS - start)) -lt "$lim" ] && [ -z "$(ls "$T/$CASE/cards")" ] || fail "a hang was waited out ($((SECONDS - start)) s; limit $lim s: 25 s times the load factor $CASE_LOAD), or a worktree is left: $(ls "$T/$CASE/cards")"
  [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] && [ -z "$(git -C "$R" status --porcelain)" ] || fail "main moved after a failed step"
  # Bug: these cards are off the belt, and nothing showed the step each failed in or how long it ran. From
  # the lines card()'s steps wrote above: the build that hung ran its second, and a failed review is the review's step.
  out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.needsYou.blocked[] | [.issue, (.track.detail | map(select(.state == "failed") | .name) | join(","))]] | sort' <<<"$out")" = '[[7,"building"],[8,"building"],[9,"review 1"],[10,"review 1"]]' ] \
    && [ "$(jq -c '[.needsYou.blocked[] | select(.issue == 8 or .issue == 10) | .track.detail[] | select(.state == "failed") | .sec >= 1] | all' <<<"$out")" = true ] \
    && [ "$(jq -c '[.needsYou.blocked[] | [.issue, (.track.steps | map(select(.state == "failed") | .name) | join(","))]] | sort' <<<"$out")" = '[[7,"Build"],[8,"Build"],[9,"Review"],[10,"Review"]]' ] \
    && [ "$(jq -c '.belt | length' <<<"$out")" = 0 ] || fail "the failed step of a blocked card, or its seconds: $(jq -c '[.needsYou.blocked[] | [.issue, (.track.detail | map(select(.state != "todo")))]]' <<<"$out")"
}
# flfail <issue> <build|review>: that card's (flcard, below) build or first review in the engine shell (fx_in, lib.sh),
# as card() runs it: its start line (began()), the session (session()) or the review (reviewed()), and the card
# blocked with what that printed when it fails (block()). run.out ends with "step: <its exit>".
flfail() {
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  FLN=$1 FLS=$2
  fx_in 'c=c$FLN-$FLN; w=$CARDS/$c; cd "$R" && began "$c" "$FLN" "$FLS" || { echo "began failed"; exit 1; }
    if [ "$FLS" = build ]; then t=$(session "$w" "Build the issue."); else t=$(reviewed "$w" "Build the issue."); fi; rc=$?
    [ $rc = 0 ] || block "$c" "$FLN" "$w" "$([ "$FLS" = build ] && echo build || echo "review 1"): $t"; echo "step: $rc"'
}

# Bug: a review that ended with no verdict (a timeout, a reviewer's network fault) blocked its card at once, though
# the same review run again went on; a review that gave a verdict must never run twice.
t_reviewretry() {
  setup '[]'
  # Twice with no verdict: the card blocks at its first review round, with both reasons and both attempts' spending
  # (flfail: reviewed() and block() as card() runs them; t_fail shows such a card failed at review 1 on the Board).
  # The second attempt fails otherwise, with much output: the reason still names both failures, and that output is kept.
  : > "$STUB/reviews"
  echo '[ "$(wc -l < "$STUB/reviews")" = 1 ] && exit 3; seq 1 70 >&2; exit 4' > "$STUB/review-cmd"
  flcard 8 'echo two >> a.txt'; flfail 8 review
  [ "$(wc -l < "$STUB/reviews")" = 2 ] && st 'select(.issue == 8 and .step == "blocked") | .reason' \
    | grep -q '^review 1: the codex CLI stopped before any work (exit 3): .*run again after 0s: the codex CLI stopped before any work (exit 4): ' \
    && [ "$(st 'select(.issue == 8 and .step == "blocked") | .tail')" = null ] && [ "$(tail -n 1 "$ST"/kept/c8-8/c8-8.review-2.err)" = 70 ] \
    || fail "two failed reviews did not block with both reasons and the second's output: $(st 'select(.issue == 8)') $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "a card that failed its review twice"
  [ "$(st 'select(.issue == 8 and .step == "blocked") | [.spent.step, (.spent.firstTry.reason | test("exit 3")), (.spent.firstTry.spent.sec | type)] | tojson')" = '["review",true,"number"]' ] \
    || fail "a card that failed its review twice is not blocked with both attempts: $(st 'select(.issue == 8 and .step == "blocked")')"
  # The reviews below call reviewed() (lib/review.sh) as card() calls it (flreview): the card above shows that its
  # answer reaches the card's blocked line. A first review that hangs, cut by reviewTimeout, is run again, and the
  # GO of the second goes on, the failed attempt in its answer with its reason and what it spent.
  flcard 11 'echo two >> a.txt'; echo "$GO" > "$STUB/review.2"
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || exec sleep 30' > "$STUB/review-cmd" # sleep: a first review that hangs, cut by reviewTimeout
  tuned '.tunables.reviewTimeout = 1' flreview 11; rm "$STUB/review-cmd"
  [ "$(wc -l < "$STUB/reviews")" = 2 ] && [ "$(flout)" = "reviewed: 0 GO" ] \
    && [ "$(head -n 1 "$T/$CASE/run.out" | jq -c '.firstTry | [(.reason | test("review failed \\(exit 124")), .spent.model, (.spent.sec | type)]')" = '[true,"x","number"]' ] \
    || fail "a review that timed out once was not run again, or its failed attempt is not in its answer with its reason and what it spent: $(cat "$T/$CASE/run.out")"
  # An answer with no verdict, the reviewer's exit clean, is no verdict too: it runs once more.
  # shellcheck disable=SC2016 # expanded in the codex stub
  echo 'echo "stderr: try $(wc -l < "$STUB/reviews")" >&2' > "$STUB/review-cmd" # each try's err says which try it is
  echo 'Review interrupted' > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"; flreview 11
  local r k; r=$(head -n 1 "$T/$CASE/run.out" | jq -r .firstTry.reason); k=${r##*; its events are kept in }
  [ "$(wc -l < "$STUB/reviews")" = 2 ] && [ "$(flout)" = "reviewed: 0 GO" ] && [[ $r == 'the review ended without one clear verdict; its events are kept in c11-11.review'*.events ]] \
    || fail "an answer with no verdict was not run again, or its reason names no kept events file: $(cat "$T/$CASE/run.out")"
  # Bug (#1718): a review that read its usage but gave no verdict lost its events (reviewed() removes them before the run
  # again) and its err (the run again writes it again), so why it gave none could not be read.
  grep -q turn.completed "$ST/kept/c11-11/$k" && grep -qx 'stderr: try 1' "$ST/kept/c11-11/${k%.events}.err" \
    || fail "the events or err of the first of two tries with no verdict were not kept as $k: $(ls "$ST/kept/c11-11" 2>&1)"
  # The same for the second try with no verdict: the reason the card blocks with names its own kept files.
  echo 'Review interrupted' > "$STUB/review.2"; flreview 11; rm "$STUB/review-cmd"; r=$(head -n 1 "$T/$CASE/run.out"); k=${r##*; its events are kept in }; k=${k%% *}
  [[ $(flout) == "reviewed: 1 "* && $r == *'run again after 0s: the review ended without one clear verdict; its events are kept in '* ]] && grep -q turn.completed "$ST/kept/c11-11/$k" \
    && grep -qx 'stderr: try 2' "$ST/kept/c11-11/${k%.events}.err" \
    || fail "the events or err of a second try with no verdict were not kept, or the reason does not name them: $r $(ls "$ST/kept/c11-11" 2>&1)"
  echo "$GO" > "$STUB/review.2"
  # The same, the answer's events holding no usage either: it runs once more.
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { echo "Review interrupted" > "$out"; echo "stderr: no usage" >&2; exit 0; }' > "$STUB/review-cmd"; flreview 11; rm "$STUB/review-cmd"
  local r k; r=$(head -n 1 "$T/$CASE/run.out" | jq -r .firstTry.reason); k=${r##*; its events are kept in }
  [ "$(wc -l < "$STUB/reviews")" = 2 ] && [ "$(flout)" = "reviewed: 0 GO" ] && [[ $r == 'review reported no token usage; its events are kept in c11-11.review'*.events ]] \
    || fail "an answer with no verdict and no usage was not run again, or its reason names no kept events file: $(cat "$T/$CASE/run.out")"
  # Bug (#1585): a review whose token usage could not be read lost its events and err with the card, so why it read
  # none could not be checked: they are kept, as a failed review's are.
  [ -e "$ST/kept/c11-11/$k" ] && grep -qx 'stderr: no usage' "$ST/kept/c11-11/${k%.events}.err" \
    || fail "the events or err of a review that reported no token usage were not kept as $k: $(ls "$ST/kept/c11-11" 2>&1)"
  # A NO-GO is a verdict: that review runs once, and the fix goes to the next review (portauto.test.sh t_autoport: three
  # NO-GOs and a GO are four reviews).
  # A review that wrote its NO-GO and then exited non-zero gave a verdict: it is not run again.
  echo "$NOGO" > "$STUB/review.1"; echo 'cat "$STUB/review.1" > "$out"; exit 3' > "$STUB/review-cmd"; flreview 11; rm "$STUB/review-cmd"
  [ "$(wc -l < "$STUB/reviews")" = 1 ] && [[ $(flout) == "reviewed: 1 "* ]] && head -n 1 "$T/$CASE/run.out" | grep -q '^review failed (exit 3)' \
    || fail "a review that wrote a verdict and exited non-zero was run again: $(wc -l < "$STUB/reviews") reviews, $(cat "$T/$CASE/run.out")"
  # The reviewer's model changed between the attempts: one model cannot price both attempts' usage, so the step says
  # unread (an estimate, each attempt's count at its own model: t_triesusage), never priced whole at the second's model.
  echo "$GO" > "$STUB/review.2"
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { jq -c ".reviewer.model = \"gpt-6-astra\"" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"; exit 3; }' > "$STUB/review-cmd"
  flreview 11; rm "$STUB/review-cmd"
  [ "$(flout)" = "reviewed: 0 GO" ] && [ "$(head -n 1 "$T/$CASE/run.out" | jq -c '[.model, .firstTry.spent.model, (.unread | test("another model \\(x\\)"))]')" = '["gpt-6-astra","x",true]' ] \
    || fail "a retried review whose model changed between its attempts is priced at one model: $(cat "$T/$CASE/run.out")"
}
# flreview <issue>: reviewed() of that card's worktree (flcard, below) in the engine shell (fx_in, lib.sh), its review
# count ($STUB/reviews) from 0: run.out holds what it printed on one line, then "reviewed: <its exit> <the verdict of
# the answer it left>".
flreview() {
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  FLN=$1; : > "$STUB/reviews"
  fx_in 'w=$CARDS/c$FLN-$FLN; cd "$R" && t=$(reviewed "$w" "Build the issue."); rc=$?; printf "%s\n" "$t" | tr "\n" " "; echo; echo "reviewed: $rc $(verdict "$w.review")"'
}

# Bug: a failed Codex review left no trace of why: its events (holding Codex's error event), its err and its session
# file went with the card, and the reason held only the exit status, so the cause of a run of failed reviews could not be
# read. Its files are kept in the card's kept folder, and the reason names the events file but never copies Codex's words
# (a credential in a URL of them would reach the GitHub comment of the block).
t_reviewkeep() {
  setup '[]'; flcard 11 'echo two >> a.txt'; echo "$GO" > "$STUB/review.2"
  # shellcheck disable=SC2016 # expanded in the codex stub
  # The review's session file (rollout(), lib/claudelast.sh), named by the thread its events open with.
  export CODEX_HOME=$T/$CASE/codex; mkdir -p "$CODEX_HOME/sessions/d"
  echo '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1}}}}' > "$CODEX_HOME/sessions/d/rollout-1-th1.jsonl"
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { echo "{\"type\":\"thread.started\",\"thread_id\":\"th1\"}"; echo "{\"type\":\"error\",\"message\":\"failed to connect to https://demo:pw123@example.com/\"}"; echo "stderr: https://demo:pw123@example.com/" >&2; exit 1; }' > "$STUB/review-cmd"
  flreview 11; rm "$STUB/review-cmd"
  local k=$ST/kept/c11-11 r
  r=$(head -n 1 "$T/$CASE/run.out")
  grep -qF 'pw123@example.com' "$k/c11-11.review.events" && grep -qF 'pw123@example.com' "$k/c11-11.review.err" \
    || fail "the failed review's events or err were not kept in $k: $(ls "$k" 2>&1)"
  # Bug: the session file was deleted without a copy in the kept folder.
  grep -qF token_count "$k/c11-11.review.session" && [ ! -e "$CODEX_HOME/sessions/d/rollout-1-th1.jsonl" ] \
    || fail "the failed review's session file was not moved to $k: $(ls "$k" 2>&1) $(ls "$CODEX_HOME/sessions/d")"
  # Bug: nothing in the kept folder named the review Codex's, so the range readings (perf_streamread(), lib/perf.sh)
  # could not read a Codex review's empty events, the API's refusal said on its err alone.
  [ -e "$k/c11-11.review.events.codex" ] || fail "the failed Codex review kept no c11-11.review.events.codex in $k: $(ls "$k" 2>&1)"
  [[ $r == *'review failed (exit 1); its events are kept in c11-11.review.events'* ]] && [[ $r != *pw123* && $r != *example.com* ]] \
    || fail "the reason does not name the kept events file, or copies Codex's words: $r"
  [ ! -e "$k/c11-11.review-2.events" ] || fail "the review that answered GO kept its events: $(ls "$k")"
}
# Bug: a kept folder that cannot be written lost the evidence: the failed review's session file was deleted all the same,
# and its reason named an events file that was not there.
t_reviewkeepfull() {
  setup '[]'; flcard 11 'echo two >> a.txt'; echo "$GO" > "$STUB/review.2"
  export CODEX_HOME=$T/$CASE/codex; mkdir -p "$CODEX_HOME/sessions/d"
  echo '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1}}}}' > "$CODEX_HOME/sessions/d/rollout-1-th1.jsonl"
  # shellcheck disable=SC2016 # expanded in the codex stub
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { echo "{\"type\":\"thread.started\",\"thread_id\":\"th1\"}"; exit 1; }' > "$STUB/review-cmd"
  mkdir -p "$ST/kept"; chmod a-w "$ST/kept"; flreview 11; chmod u+w "$ST/kept"; rm "$STUB/review-cmd"
  [ -s "$CODEX_HOME/sessions/d/rollout-1-th1.jsonl" ] && ! grep -qE 'its events are kept in|its words below|kept events' "$T/$CASE/run.out" \
    || fail "a failed review that could not be kept lost its session file, or named an events file, or sent staff to words that are not there: $(ls "$CODEX_HOME/sessions/d") $(cat "$T/$CASE/run.out")"
}
# Bug: an err file that could not be copied (a full disk) made reviewkeep() print no note, though the events file was
# already kept: the reason did not name it, and nostartsaid() said the CLI's words could not be kept. A read-only err
# already in the kept folder stands in for the full disk; the events copy before it works.
# Bug: nostartsaid() then sent staff to the kept err file for the CLI's words, though the err (where Codex may write them
# alone) was not kept; and then to the kept events file alone, which may not hold words Codex wrote to stderr only.
t_reviewkeeperr() {
  setup '[]'; local w=$T/$CASE/c11-11 k=$ST/kept/c11-11
  echo '{"type":"error"}' > "$w.events"; echo 'stderr' > "$w.err"
  mkdir -p "$k"; : > "$k/c11-11.review.err"; chmod a-w "$k/c11-11.review.err"
  fx_in "n=\$(reviewkeep '$w' ''); echo \"rc \$?\"; NOSTART_WHY='fix what its words below say' nostartsaid \"\$n\" '$w'"
  chmod u+w "$k/c11-11.review.err" 2>/dev/null
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -qF '; its events are kept in c11-11.review.events' "$T/$CASE/run.out" && grep -qF '"error"' "$k/c11-11.review.events" \
    || fail "reviewkeep $w '' with an err that could not be copied did not fail with 1 and name the kept events file: $(cat "$T/$CASE/run.out")"
  grep -qF 'fix what its words, in the kept events file or only in its err that could not be kept, say; its events are kept in c11-11.review.events' "$T/$CASE/run.out" \
    && ! grep -qF 'events or err file' "$T/$CASE/run.out" \
    || fail "nostartsaid on reviewkeep's note, its err not kept, named a kept file alone for the words: $(cat "$T/$CASE/run.out")"
}
# Bug: a review that never began its work (nostart()), whose words could not be kept, told staff to "fix what its words,
# which could not be kept, say": a step they cannot take, with no place to read the words and no way to get them. Then it
# sent staff to make kept/c11-11 writable when only kept was there (t_reviewkeepfull's unwritable kept folder): a folder
# that does not exist. The second call, once kept/c11-11 is there, names that folder.
t_reviewkeepfullsaid() {
  setup '[]'; mkdir -p "$ST/kept"
  fx_in 'NOSTART_WHY="the codex CLI stopped before any work (exit 1): fix what its words below say"$'"'"'\n'"'"'"pw123@example.com"
    nostartsaid "" "$CARDS/c11-11"; echo; mkdir "$ST/kept/c11-11"; nostartsaid "" "$CARDS/c11-11"'
  local s='the codex CLI stopped before any work (exit 1): fix what its words say; its words could not be kept in kept/c11-11 in the state folder: make'
  [ "$(cat "$T/$CASE/run.out")" = "$s kept in the state folder writable, so that the next try keeps them"$'\n'"$s kept/c11-11 in the state folder writable, so that the next try keeps them" ] \
    || fail "a review whose words could not be kept sent staff to a folder that is not there, or to none, for nostartsaid \"\" c11-11 with kept alone, then with kept/c11-11: $(cat "$T/$CASE/run.out")"
}
# Bug: a review that stalled twice replaced its reason with one that dropped the kept events file's name (reviewed(), the
# second stall). Its own review() is stood in for by one that stalls with the reason codexreview() gives.
t_reviewkeepstall() {
  setup '[]'; flcard 11 'echo two >> a.txt'; FLN=11
  fx_in 'w=$CARDS/c$FLN-$FLN; REVIEW_PAUSE=0; review() { date -u +%FT%TZ > "$1.stalled"; echo "stalled at review: no progress since T; its events are kept in c11-11.review-2.events"; return 2; }; reviewed "$w" "Build the issue." | head -n 1 > "$T/$CASE/run.out"'
  [[ $(cat "$T/$CASE/run.out") == 'stalled twice at review: no progress since '*'; its events are kept in c11-11.review-2.events' ]] \
    || fail "the reason of a review that stalled twice lost the kept events file: $(cat "$T/$CASE/run.out")"
}
# Bug: as t_reviewkeep, for a failed review that did its work (it spent tokens): its reason is the plain "review failed",
# which held the last 60 lines of Codex's stderr.
t_reviewkeepwork() {
  setup '[]'; flcard 11 'echo two >> a.txt'; echo "$GO" > "$STUB/review.2"
  # shellcheck disable=SC2016 # expanded in the codex stub
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":100,\"cached_input_tokens\":60,\"output_tokens\":7}}"; echo "stderr: https://demo:pw123@example.com/" >&2; exit 1; }' > "$STUB/review-cmd"
  flreview 11; rm "$STUB/review-cmd"
  local k=$ST/kept/c11-11 r
  r=$(head -n 1 "$T/$CASE/run.out")
  grep -qF 'pw123@example.com' "$k/c11-11.review.err" && grep -qF turn.completed "$k/c11-11.review.events" \
    || fail "the failed review's events or err were not kept in $k: $(ls "$k" 2>&1)"
  [[ $r == *'review failed (exit 1); its events are kept in c11-11.review.events'* ]] && [[ $r != *pw123* && $r != *example.com* ]] \
    || fail "the reason does not name the kept events file, or copies Codex's words: $r"
}
# Bug (#1585): a Codex review that timed out before its turn completed, its session file then holding no total, was
# recorded unread though its live record had been given the running total while it ran: the merged review step was
# unpriced. It takes that last total, as stopped() does. The first try writes its session file, waits until watch()
# has put that total on its live record (a direct check cannot show watch()'s last record reaching codexreview(), as
# the live file is gone when the review ends), removes the file and ends as a timeout does (exit 124).
t_reviewliveusage() {
  setup '[]'; flcard 12 'echo two >> a.txt'; echo "$GO" > "$STUB/review.2"
  export CODEX_HOME=$T/$CASE/codex; mkdir -p "$CODEX_HOME/sessions/d"
  # shellcheck disable=SC2016 # expanded in the codex stub
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { s=$CODEX_HOME/sessions/d/rollout-1-th2.jsonl; echo "{\"type\":\"thread.started\",\"thread_id\":\"th2\"}"
    echo "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":5000,\"cached_input_tokens\":3000,\"output_tokens\":400}}}}" > "$s"
    i=0; until grep -q "\"usage\"" "$PWD.live" 2>/dev/null || [ $i -ge 150 ]; do sleep 0.1; i=$((i + 1)); done; rm -f "$s"; exit 124; }' > "$STUB/review-cmd" # sleep: in the stub, until watch() on its own timer has read the session file into the live record
  flreview 12; rm "$STUB/review-cmd"
  local out p
  out=$(head -n 1 "$T/$CASE/run.out")
  # Both tries' tokens: the first's 2000 fresh, 3000 cached and 400 out, the second's (the stub's usage) 40, 60 and 7.
  [ "$(flout)" = "reviewed: 0 GO" ] && [ "$(jq -c '[.firstTry.spent.usage, .firstTry.spent.unread, .usage, .unread]' <<<"$out")" = '[{"input":2000,"read":3000,"output":400},null,{"input":2040,"read":3060,"output":407},null]' ] \
    || fail "a review that timed out with no total in its session file did not take its live record's last total: $(cat "$T/$CASE/run.out")"
  # The review step is priced, at its whole count: not left out, and no estimate.
  p=$(jq -c '{cards: [{steps: [{step: "review"} + .]}], prices: {x: {input: 1, output: 1, cacheRead: 0.1}}}' <<<"$out" \
    | python3 "$SRC/../.claude/scripts/dashboard_limit.py" cards | jq -c '.cards[0].steps[0] | [.usd, .estimate, .unpriced]')
  [ "$p" = '[0.0028,null,null]' ] || fail "the review step of that review is not priced at its tokens: $p"
}
# Bugs: a review that answers both ways, or says GO beside an open finding (in the asked format or any other, here
# numbered), lands as a clean GO; a review that says GO twice (once mid-way, once at the end) blocks as having no
# clear verdict. Read as the engine reads a review (followups.sh's verdict()): a review with no clear verdict blocks
# its card (visible.test.sh t_unclearnogo), and a NO-GO goes to a fix round (portauto.test.sh t_autoport), so no card run is
# needed for the answers.
verdictof() { # <the review's lines...>
  # shellcheck disable=SC2034 # ROLLOUT is read by the eval'd NOTFINDING line of prompts.sh
  local ROLLOUT NOTFINDING; eval "$(grep -E '^(ROLLOUT|NOTFINDING)=' "$SRC/lib/prompts.sh")"; eval "$(sed -n '/^verdict() {/,/^}/p' "$SRC/lib/followups.sh")"
  [ -n "$NOTFINDING" ] && declare -F verdict >/dev/null || fail "the engine no longer defines verdict() or NOTFINDING where this case reads them"
  mkdir -p "$T/$CASE"; printf '%s\n' "$@" > "$T/$CASE/review"; verdict "$T/$CASE/review"
}
t_contra() {
  [ "$(verdictof 'USER-VISIBLE: no' 'VERDICT: GO')" = GO ] || fail "a clean GO is not a GO, so this case's other answers prove nothing"
  [ "$(verdictof 'USER-VISIBLE: no' 'VERDICT: NO-GO' 'VERDICT: GO')" = none ] || fail "two verdicts were accepted"
  [ "$(verdictof '[P1] a.txt:1 unresolved defect' 'USER-VISIBLE: no' 'VERDICT: GO')" = NO-GO ] || fail "GO beside an open finding was accepted"
  [ "$(verdictof '1. [P1] a.txt:1 numbered defect' 'USER-VISIBLE: no' 'VERDICT: GO')" = NO-GO ] || fail "GO beside an open numbered finding was accepted"
  [ "$(verdictof 'VERDICT: GO' '' 'USER-VISIBLE: no' 'VERDICT: GO')" = GO ] || fail "a review that said GO twice was not a GO"
}

# Bugs: a review that says the same verdict twice (once mid-way, once at the end, its findings repeated) blocks as
# having no clear verdict; a finding the review repeats word for word is filed as two follow-ups. Read as the engine
# reads such a review (verdict(), above), its findings counted (counts(), lib/donewhen.sh) and filed as card() files a
# last NO-GO review's findings (followups(), lib/followups.sh), with no card run.
t_repeat() {
  setup '[]'
  F='[P2] a.txt:1 wrong word. Proof: a.txt line 2 reads "two"'
  [ "$(verdictof "$F" 'VERDICT: NO-GO' "  $F" 'USER-VISIBLE: no' 'VERDICT: NO-GO')" = NO-GO ] || fail "a review that said NO-GO twice is not a NO-GO"
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  ISSUE=$(issue 8 2026-02-01)
  fx_in 'counts "$T/$CASE/review" | jq .P2 > "$T/$CASE/p2" && followups c7 "$ISSUE" "$T/$CASE/review" > "$T/$CASE/ups"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/p2")" = 1 ] || fail "a repeated finding was counted twice, or could not be filed: P2 $(cat "$T/$CASE/p2") $(cat "$T/$CASE/run.out")"
  [ "$(jq -s 'length' "$STUB/filed")" = 1 ] && [ "$(jq -r .title "$STUB/filed")" = "$F" ] \
    && [ "$(cat "$T/$CASE/ups")" = '[100101]' ] || fail "a repeated finding was not filed once: $(cat "$STUB/filed")"
}

# The landing cases call land() (lib/claim.sh), as card() calls it once a card passed its review and tests, on a card
# worktree made here, with no loop run: card() blocks a card with what land() printed.
# flcard <issue> <change>: card c<issue>-<issue>'s worktree on main as main is now, <change> made in it and staged,
# its picked line in the card records.
flcard() {
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/c$1-$1" refs/heads/main && (cd "$CARDS/c$1-$1" && eval "$2") && git -C "$CARDS/c$1-$1" add -A \
    || fail "the change of card $1 could not be staged"
  landed "$1" | jq -c --arg c "c$1-$1" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
}
# flland <issue>: land() of that card in the engine shell (fx_in, lib.sh); run.out ends with "land: <its exit>". The
# shell forgets where it found git (hash -r), so a $STUB/git a case wrote since is the git land() runs.
flland() {
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  FLN=$1
  fx_in 'hash -r; cd "$R" && land "c$FLN-$FLN" "$FLN" "$CARDS/c$FLN-$FLN" "title $FLN (#$FLN)"; echo "land: $?"'
}
flout() { tail -n 1 "$T/$CASE/run.out"; }

# Bugs: a change another writer staged in main, or wrote to a card file during the landing, is committed inside a
# card's landing; a commit that is not exactly the reviewed diff reaches main.
t_index() {
  setup '[]'; echo other > "$R/other.txt"; git -C "$R" add other.txt
  flcard 7 'echo two >> a.txt'; flland 7
  [ "$(flout)" = "land: 0" ] && [ "$(git -C "$R" show --name-only --format= HEAD)" = a.txt ] \
    || fail "landing commit holds: $(git -C "$R" show --name-only --format= HEAD | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" status --porcelain)" = 'A  other.txt' ] || fail "the other writer's staged file was disturbed: $(git -C "$R" status --porcelain)"
  printf '%s\n' '#!/bin/sh' 'echo x > sneak.txt; git add sneak.txt' > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
  flcard 8 'echo two >> a.txt'; head=$(git -C "$R" rev-parse HEAD); flland 8; rm "$R/.git/hooks/pre-commit"
  grep -q 'not exactly the reviewed diff' "$T/$CASE/run.out" && [ "$(flout)" = "land: 1" ] || fail "a commit holding more than the reviewed diff was not refused: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] || fail "the commit holding more than the reviewed diff reached main"
  # Another writer edits a card file in main's checkout at the moment of the commit.
  flcard 9 'echo two >> a.txt'
  real=$(command -v git); printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" commit "*|*" update-ref "*) [ -f "$STUB/raced" ] || { : > "$STUB/raced"; echo unreviewed >> "$R/a.txt"; } ;; esac' "exec $real \"\$@\"" > "$STUB/git"; chmod +x "$STUB/git"
  flland 9; rm "$STUB/git"
  [ -f "$STUB/raced" ] || fail "the other writer's edit was never made, so this part proves nothing"
  git -C "$R" show HEAD:a.txt | grep -q unreviewed && fail "the other writer's unreviewed line was committed to main"
  [ "$(st 'select(.issue == 9 and .step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ] && [ "$(git -C "$R" show HEAD:a.txt | tr '\n' ' ')" = "one two two " ] || fail "the reviewed diff did not land as it was reviewed"
  [ "$(git -C "$R" diff HEAD -- a.txt | grep '^[+-][^+-]')" = +unreviewed ] || fail "main's checkout does not hold exactly the other writer's edit on top of the landing"
}

# Bug: git apply's whitespace warning (a file ending in a blank line) was read as part of the tree id, so a
# card no hook touched was blocked as "hooks changed what would be committed". A hook that does change the index
# still blocks the card.
t_blankeof() {
  setup '[]'; flcard 7 'printf "x\n\n" > blank.jq'; flland 7
  [ "$(flout)" = "land: 0" ] || fail "not landed: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.issue == 7 and .step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ] && [ "$(git -C "$R" show HEAD:blank.jq | wc -l)" = 2 ] \
    || fail "the card adding a file that ends in a blank line did not land"
  printf '%s\n' '#!/bin/sh' 'echo x > sneak.txt; git add sneak.txt' > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
  flcard 8 'printf "y\n\n" > blank2.jq'; head=$(git -C "$R" rev-parse HEAD); flland 8; rm "$R/.git/hooks/pre-commit"
  grep -q "main's hooks changed what would be committed" "$T/$CASE/run.out" && [ "$(flout)" = "land: 1" ] || fail "a hook that changed the index did not block the card: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] || fail "the commit a hook changed reached main"
}

# Bug (issue 1022): on git before 2.36 (Ubuntu 22.04's 2.34) there is no `git hook`, so every landing was refused
# with "git: 'hook' is not a git command". Here a git with no `hook` command lands a card when main has no hooks; with
# main's hooks it runs pre-commit on the landing's index and commit-msg on its message, and a failing hook refuses the
# landing with its output. Neither hook gets the loop's run lock (fd 8), which a hook left running would hold open
# after the loop exits.
t_oldgithooks() {
  setup '[]'
  real=$(command -v git); printf '%s\n' '#!/usr/bin/env bash' \
    "[ \"\$1\" != hook ] || { echo \"git: 'hook' is not a git command. See 'git --help'.\" >&2; exit 1; }" "exec $real \"\$@\"" > "$STUB/git"; chmod +x "$STUB/git"
  flcard 7 'echo two >> a.txt'; flland 7
  [ "$(flout)" = "land: 0" ] && [ "$(st 'select(.issue == 7 and .step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "with no git hook command and no hooks, the card did not land: $(cat "$T/$CASE/run.out")"
  printf '%s\n' '#!/bin/sh' "git diff --cached --name-only > '$STUB/pre'; ! (: >&8) 2>/dev/null || echo pre >> '$STUB/fd8'" > "$R/.git/hooks/pre-commit"
  printf '%s\n' '#!/bin/sh' "cat \"\$1\" > '$STUB/msg'; ! (: >&8) 2>/dev/null || echo msg >> '$STUB/fd8'; ! grep -q '#8' \"\$1\" || { echo 'no #8 here'; exit 1; }" > "$R/.git/hooks/commit-msg"
  chmod +x "$R/.git/hooks/pre-commit" "$R/.git/hooks/commit-msg"
  flcard 8 'echo eight > eight.txt'; head=$(git -C "$R" rev-parse HEAD); flland 8
  [ "$(cat "$STUB/pre" 2>/dev/null)" = eight.txt ] || fail "pre-commit did not run on the landing's index: $(cat "$STUB/pre" 2>&1)"
  grep -q 'commit refused: no #8 here' "$T/$CASE/run.out" && [ "$(flout)" = "land: 1" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] \
    || fail "a failing commit-msg hook did not refuse the landing with its output: $(cat "$T/$CASE/run.out")"
  flcard 9 'echo nine > nine.txt'; flland 9 8>"$STUB/lock"
  [ ! -e "$STUB/fd8" ] || fail "a hook got the loop's run lock (fd 8): $(cat "$STUB/fd8")"
  [ "$(flout)" = "land: 0" ] && [ "$(cat "$STUB/msg")" = 'title 9 (#9)' ] && [ "$(cat "$STUB/pre")" = nine.txt ] \
    || fail "with passing hooks the card did not land, or commit-msg did not get its message: $(cat "$T/$CASE/run.out") $(cat "$STUB/msg")"
}

# Git 2.36 or newer runs main's commit hooks itself, with `git hook run` (issue 1022 keeps that path as it was). An
# older git (Ubuntu 22.04's 2.34) has no `git hook` (`git hook -h` exits 129 where it is there): the landing runs the
# hook files itself (t_oldgithooks), so there only the landing is checked.
t_githookrun() {
  setup '[]'
  real=$(command -v git); printf '%s\n' '#!/usr/bin/env bash' "[ \"\$1\" != hook ] || echo \"\$*\" >> '$STUB/hookcalls'" "exec $real \"\$@\"" > "$STUB/git"; chmod +x "$STUB/git"
  flcard 7 'echo two >> a.txt'; flland 7
  "$real" hook -h >/dev/null 2>&1
  if [ $? != 129 ]; then [ "$(flout)" = "land: 0" ] || fail "with a git that has no git hook the card did not land: $(cat "$T/$CASE/run.out")"; return; fi
  [ "$(flout)" = "land: 0" ] && grep -qx 'hook run --ignore-missing pre-commit --' "$STUB/hookcalls" \
    && grep -q '^hook run --ignore-missing commit-msg -- .*c7-7\.msg$' "$STUB/hookcalls" \
    || fail "the landing did not run its hooks with git hook run: $(cat "$STUB/hookcalls" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bugs: a card whose diff no longer applies to main is merged by force or leaves main half-applied; when another
# writer commits in the middle of a landing, the loop undoes part of that writer's commit in main's checkout; when
# main's checkout is on another branch, or is switched to one mid-landing, that branch moves and the card is
# recorded landed though main never got it.
t_conflict() {
  setup '[]'
  # Main changed the card's line since the card was made: land() refuses it (card()'s rebuild after that is t_rebase's).
  flcard 7 'echo card > a.txt'; echo other > "$R/a.txt"; git -C "$R" commit -qam other; flland 7
  [ "$(head -n 1 "$T/$CASE/run.out" | cut -d: -f1)" = "rebase onto main conflicts" ] && [ "$(flout)" = "land: 1" ] || fail "conflict not refused: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" log -1 --format=%s)" = other ] && [ -z "$(git -C "$R" status --porcelain)" ] || fail "main moved or is left dirty"
  flcard 8 'echo two >> a.txt'
  real=$(command -v git); printf '%s\n' '#!/usr/bin/env bash' "case \" \$* \" in *' update-ref '*) $real -C \"\$R\" commit -qm racer ;; esac" "exec $real \"\$@\"" > "$STUB/git"; chmod +x "$STUB/git"
  flland 8; rm "$STUB/git"
  grep -q 'main moved' "$T/$CASE/run.out" && [ "$(flout)" = "land: 1" ] || fail "a landing onto a moved main was not refused: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" log -1 --format=%s)" = racer ] && [ -z "$(git -C "$R" status --porcelain)" ] || fail "the other writer's commit was undone in main's checkout: $(git -C "$R" status --porcelain)"
  flcard 9 'echo two >> a.txt'
  printf '%s\n' '#!/usr/bin/env bash' "case \" \$* \" in *' update-ref '*) $real -C \"\$R\" switch -q -c side ;; esac" "exec $real \"\$@\"" > "$STUB/git"; chmod +x "$STUB/git"
  flland 9; rm "$STUB/git"; landed=$(st 'select(.issue == 9 and .step == "landed") | .sha')
  [ "$(git -C "$R" branch --show-current)" = side ] || fail "main's checkout was not switched mid-landing, so this part proves nothing"
  [ -n "$landed" ] && [ "$landed" = "$(git -C "$R" rev-parse refs/heads/main)" ] || fail "recorded landed ($landed) but main is at $(git -C "$R" rev-parse refs/heads/main)"
  flcard 10 'echo two >> a.txt'; flland 10
  grep -q 'not on the main branch' "$T/$CASE/run.out" && [ "$(flout)" = "land: 1" ] && [ "$(git -C "$R" rev-parse refs/heads/main)" = "$landed" ] || fail "a landing ran with main's checkout on another branch: $(cat "$T/$CASE/run.out")"
}

# Bug (#254): a main checkout set to bare (core.bare=true) fails each git command that needs a work tree, and the landing read the
# failed git diff as the checkout's own changes, so the card was blocked for changes that did not exist.
t_barelanding() {
  setup '[]'; flcard 7 'echo two >> a.txt'; head=$(git -C "$R" rev-parse HEAD)
  git -C "$R" config core.bare true; flland 7; git -C "$R" config core.bare false
  [ "$(head -n 1 "$T/$CASE/run.out")" = "the main checkout is not a working checkout (core.bare is true): set core.bare to false" ] && [ "$(flout)" = "land: 1" ] \
    || fail "a bare main checkout was not refused as one: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] || fail "the card landed on a bare main checkout"
}

# Bug (#254): a git diff that failed in the landing's check for main's own changes was read as a change, so its error
# was lost behind "changes of its own".
t_diffcheckfails() {
  setup '[]'; flcard 7 'echo two >> a.txt'; head=$(git -C "$R" rev-parse HEAD)
  real=$(command -v git); printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" diff --quiet "*) echo "fatal: index file corrupt" >&2; exit 128 ;; esac' "exec $real \"\$@\"" > "$STUB/git"; chmod +x "$STUB/git"
  flland 7; rm "$STUB/git"; why=$(cat "$T/$CASE/run.out")
  # land() failing is what makes card() block the card with this text; a success would land it instead.
  [[ $why == *"git diff failed (exit 128): fatal: index file corrupt"* && $why != *"changes of its own to"* ]] && [ "$(flout)" = "land: 1" ] \
    || fail "a failed git diff in the landing's check was not refused with its own error: $why"
  [ "$(git -C "$R" rev-parse HEAD)" = "$head" ] || fail "the card landed although the landing's check of main failed"
}

# Bugs (#157): a line that does not parse, or parses but is not a whole record of a known step (a landing with no
# commit, a required field missing), stopped the loop and every snapshot until a hand fixed it; or,
# before that, was skipped or trusted. Now each is set aside: moved out of the records to quarantined.jsonl with its
# line number and the field the check refused, so no reader trusts it and every reader goes on with the rest. (A step
# the check does not know stays in the records: t_recunknown, recwriters.test.sh.)
t_corrupt() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$ST"
  good='{"card":"c0-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}'
  S=$ST/cards.jsonl Q=$ST/quarantined.jsonl
  # Set aside: the check goes on and names the line and field, the records keep only good lines, the quarantine has it last.
  aside() { # <line> <field> <what>
    out=$(loop check 2>&1) || fail "the check stopped on $3: $out"
    grep -qF "line $1 is not a whole record of a known step (the check refused $2)" <<<"$out" || fail "the check did not name line $1 and $2 for $3: $out"
    [ "$(grep -c . "$S")" = "$(grep -cxF "$good" "$S")" ] || fail "a bad line is still in the records after $3: $(cat "$S")"
    jq -se --argjson l "$1" --arg f "$2" 'last | .line == $l and .field == $f and (.record | type == "string")' "$Q" > /dev/null \
      || fail "the quarantine does not name line $1 and $2 for $3: $(cat "$Q" 2>&1)"
  }
  # A bugproof line only says the bug-card check was skipped: one with another result is not a record of it. A pick
  # marked promoted (pickpromote(), lib/modelpick.sh) is no trial: a line that holds both is not one the engine writes;
  # nor is a trial marked judged (a card on the judge's builder, pickjudge()), which the Board would credit to the Judge.
  while IFS='|' read -r field bad; do
    printf '%s\n' "$good" "$bad" > "$S"; aside 2 "$field" "$bad"
    out=$(loop cards 2>&1) && [ "$(jq -c '.cards | map(.card)' <<<"$out")" = '["c0-4"]' ] || fail "cards did not answer with the good line after $bad: $out"
  done <<EOT
(not JSON)|{"card":"c0-5","iss
reason|{"card":"c","issue":7,"step":"landed"}
step|${good/picked/landed}
step|${good/picked/bugproof}
pick|${good%\}},"pick":{"group":"small docs","choice":{"model":"m","effort":null},"by":"auto","trial":true,"mode":"on","promoted":true}}
pick|${good%\}},"pick":{"group":"small docs","choice":{"model":"m","effort":null},"by":"auto","trial":true,"mode":"on","judged":true}}
EOT
  # A reader of a copy (cards, as the snapshot) that meets the line first sets it aside too, and reads its copy without it.
  printf '%s\n' "$good" "${good/picked/landed}" > "$S"
  out=$(loop cards 2>/dev/null) && [ "$(jq -c '.cards | map(.card)' <<<"$out")" = '["c0-4"]' ] || fail "cards did not read its copy without the bad line: $out"
  [ "$(grep -c . "$S")" = 1 ] && [ "$(jq -sc 'last | [.line, .field]' "$Q")" = '[2,"step"]' ] || fail "cards did not set the line aside: $(cat "$S" "$Q")"
  # A check reads only the lines no check has passed, so the records can grow without every pick slowing down. What
  # it skips must still be what it passed: a bad line written later and a passed line changed by hand are both set aside.
  printf '%s\n' "$good" "$good" > "$S"
  loop check || fail "two whole records did not check"
  [ "$(head -n 1 "$S.checked" | cut -d' ' -f1)" = "$(wc -c < "$S")" ] || fail "the check did not note how far it has read: $(cat "$S.checked" 2>&1)"
  echo "${good/picked/landed}" >> "$S"; aside 3 step "a bad line written after a check passed"
  printf '%s\n' "${good/picked/landed}" "$good" > "$S"; aside 1 step "a passed line changed by hand"
  # Bug: the check reads without the records' lock, so it can see a long line another process is still writing; a
  # half-written last line stopped the loop for minutes though it was whole a moment later.
  printf '%s\n' "$good" > "$S"; printf '%s' "${good:0:40}" >> "$S"
  out=$(loop check 2>&1) || fail "a half-written last line stopped the check: $out"
  [ "$(head -n 1 "$S.checked" | cut -d' ' -f1-2)" = "$(($(wc -c < "$S") - 40)) 1" ] || fail "the check did not stop at the last whole line: $(cat "$S.checked" 2>&1)"
  # What reads the records after the check, holding no lock, reads only those whole lines too.
  out=$(loop cards 2>&1) && [ "$(jq -c '.cards | map(.card)' <<<"$out")" = '["c0-4"]' ] || fail "cards stopped on a half-written last line: $out"
  out=$(loop health 2>&1) && jq -e 'type == "object"' <<<"$out" >/dev/null || fail "no health record with a half-written last line: $out"
  out=$(loop pushable 2>&1) || fail "pushable stopped on a half-written last line: $out"
  printf '%s\n' "${good:40}" >> "$S"
  loop check || fail "the line, once whole, did not check"
  [ "$(head -n 1 "$S.checked" | cut -d' ' -f1-2)" = "$(wc -c < "$S") 2" ] || fail "the check did not pass the line once whole: $(cat "$S.checked" 2>&1)"
  # The dry pick leaves a bad whole line out, as the loop sets it aside, and stops on it no more.
  mkdir -p "$STUB/dry"; { cat "$S"; echo "${good/picked/future}"; printf '%s' "${good:0:40}"; } > "$STUB/dry/cards.jsonl"; echo '[]' > "$STUB/dry/issues.json"
  cp "$STUB/dry/cards.jsonl" "$STUB/dry.was"
  # The dry pick writes nothing (t_dry), so it reads those whole lines without copying them anywhere either.
  mkdir -p "$STUB/drytmp"; chmod 500 "$STUB/drytmp"
  out=$(TMPDIR=$STUB/drytmp loop pick --dry --issues "$STUB/dry/issues.json" --state "$STUB/dry" 2>&1) || fail "a bad line or a half-written last line stopped the dry pick, or it needed somewhere to write: $out"
  chmod 700 "$STUB/drytmp"
  cmp -s "$STUB/dry/cards.jsonl" "$STUB/dry.was" || fail "the dry pick changed the records it read"
  echo "${good/picked/landed}" >> "$S"; aside 3 step "a whole bad line"
}

# Bug: a session whose CLI was not logged in ended in 2 s with no token, and its card was blocked with "session failed
# (exit 1; 124 is the 3600s timeout)": no cause, and a timeout that was not the cause. Its reason now names the cause
# from the CLI's own words, with no credential and nothing the privacy check's patterns hit, and says what to do;
# the card is put back once, at the resume of the loop its sign-in failure paused, and only once.
# The cases below call nostart() on a session's output files and block the card as card() does (nsblk), then put it
# back as the loop does: signinback() at `control resume`, startagain() (startnow(), startcheck()) at a turn.
# nsblk <card> [issue, 7 if not given]: in the engine shell (fx_in), nostart() of a claude build session of the issue on the model m that exited
# 1 with <card>.out and <card>.err in the cards folder, its fields (turns, tokens) read from <card>.out with
# SESSIONREAD as session() reads them and calls it, and the card blocked with its reason (block(), lib/push.sh), its
# spent holding the start nostart() set, as session() writes it.
nsblk() {
  local w=$CARDS/$1 f
  f=$(jq -cRn --arg m m --arg e "" --argjson s 2 "$SESSIONREAD" "$w.out" 2>/dev/null | tail -n 1)
  nostart 1 "$f" "$w.out" "$w.err" claude m builder "" "$w" || { echo "nostart: not a session that never began, on $1: $f"; return 1; }
  jq -cn --argjson s "$NOSTART_START" '{step: "build", start: $s}' > "$w.spent" && block "$1" "${2:-7}" "$w" "build: $NOSTART_WHY"
}
# nsagain: startagain() at a turn of the loop, issue 7 open.
nsagain() { fx_in 'startagain "[{\"number\": 7}]"'; }
# nsback: signinback() under the lock, as `control resume` calls it (control(), lib/control.sh).
nsback() { fx_in 'locked signinback'; }
t_nostart() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.apiPause = 0'; C=$T/$CASE/cards; mkdir -p "$C"; echo PUBLIC > "$STUB/visibility" # public: the address's line is left out there alone (privmode())
  # A credential and an address, made here so that this file holds neither.
  printf 'sk-ant-oat01-%s\n' "$(printf 'Ab9x%.0s' {1..10})" > "$STUB/secret"; echo "contact: ops${AT}corp-mail.test" > "$STUB/mail"
  # A check session fails while not logged in.
  echo 'echo x >> "$STUB/checks"; [ ! -e "$STUB/loggedout" ] || exit 1' > "$STUB/build"; touch "$STUB/loggedout"; : > "$STUB/checks"
  # A session fails as Claude Code does when not logged in.
  echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1,"usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}' > "$C/c20260101T000000-p-7.out"
  { echo "Authorization: Bearer $(cat "$STUB/secret")"; cat "$STUB/mail"; } > "$C/c20260101T000000-p-7.err"
  fx_in 'nsblk c20260101T000000-p-7'; [ "$RC" = 0 ] || fail "the card was not blocked: $(cat "$T/$CASE/run.out")"
  b=$(st 'select(.issue == 7 and .step == "blocked")')
  [ "$(jq -r .reason <<<"$b")" = "build: Claude Code's own sign-in is missing (exit 1): run claude /login (or set up the proxy route), then conveyor.sh control resume. The card is put back once by itself on resume" ] \
    || fail "a session that was not logged in is not blocked naming the cause: $(jq -r .reason <<<"$b")"
  [ "$(jq -r .tail <<<"$b")" = $'Not logged in · Please run /login\nAuthorization: Bearer [left out]\n[a line left out: email]' ] \
    || fail "the CLI's words are not kept, or kept with a credential or an address: $(jq -r .tail <<<"$b")"
  ! grep -qF -e "$(cat "$STUB/secret")" -e "corp-mail" <<<"$b" || fail "the blocked line holds the credential or the address"
  # Not resumed: the card stays blocked, its check session at a turn failing while still not logged in.
  nsagain
  [ "$(wc -l < "$STUB/checks")" = 1 ] && [ ! -s "$ST/retried.jsonl" ] || fail "the card was put back before the loop was resumed, or no check session ran: $(wc -l < "$STUB/checks") checks"
  # Logged in and resumed, but the next session stops on a settings error: the card is put back once, and
  # blocked again it says to retry it, and is not put back again.
  rm "$STUB/loggedout"
  nsback
  [ "$(jq -r 'select(.issue == 7 and .step == "blocked") | .spent.start | "\(.cli) \(.model)"' "$ST/retried.jsonl")" = "claude m" ] \
    || fail "the card was not put back at the resume: $(cat "$ST/retried.jsonl" 2>&1)"
  : > "$C/c20260101T000001-p-7.out"
  { echo 'Settings error: {"password":"short-secret"}'; echo "Settings error in $HOME/.claude/settings.json: permissions.allow is not an array"; } > "$C/c20260101T000001-p-7.err"
  fx_in 'nsblk c20260101T000001-p-7'; [ "$RC" = 0 ] || fail "the card was not blocked again: $(cat "$T/$CASE/run.out")"
  n=$(wc -l < "$STUB/checks")
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason')" = 'build: the claude CLI stopped on a settings error (exit 1): fix the setting its words below name, then retry the card (conveyor.sh retry 7, or Retry on the Board)' ] \
    || fail "the card put back and blocked again does not say to retry it: $(st 'select(.issue == 7) | [.step, .reason] | join(" ")' | tr '\n' ,)"
  st 'select(.issue == 7 and .step == "blocked") | .tail' | grep -qxF 'Settings error in ~/.claude/settings.json: permissions.allow is not an array' \
    || fail "the settings error's words are not kept with the home written ~: $(st 'select(.issue == 7 and .step == "blocked") | .tail')"
  # A quoted value (JSON) after password is a credential too: an opening quote does not let it through.
  st 'select(.issue == 7 and .step == "blocked") | .tail' | grep -qxF 'Settings error: {"password":[left out]}' && ! st 'select(.issue == 7)' | grep -qF short-secret \
    || fail "a quoted credential is kept in the reason: $(st 'select(.issue == 7 and .step == "blocked") | .tail')"
  nsback; nsagain
  [ "$(wc -l < "$STUB/checks")" = "$n" ] && [ "$(jq -c 'select(.step == "blocked")' "$ST/retried.jsonl" | wc -l)" = 1 ] \
    || fail "the card was put back more than once, or by a check session: $((n)) checks before, $(wc -l < "$STUB/checks") after"
}
t_nostartmodel() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.apiPause = 0 | .models.allowed.claude += ["m2"]'; mkdir -p "$T/$CASE/cards"
  # The account has no model m: a session and a check session on it fail; on m2 a check session runs.
  echo 'echo "$*" >> "$STUB/checks"; case " $* " in *" --model m "*) exit 1 ;; esac' > "$STUB/build"
  : > "$T/$CASE/cards/c20260101T000000-p-7.out"; echo "API Error: model m is not available on this account" > "$T/$CASE/cards/c20260101T000000-p-7.err"
  fx_in 'nsblk c20260101T000000-p-7'
  st 'select(.issue == 7 and .step == "blocked") | .reason' | grep -q '^build: the claude CLI cannot run the model m on this account (exit 1): set the builder to a model' \
    || fail "a session on a model the account lacks is not blocked naming it: $(st 'select(.issue == 7) | .reason') $(cat "$T/$CASE/run.out")"
  # The owner sets the builder to m2, as the reason says: the check runs on m2, not on the refused m, and the card is
  # put back. Checking the saved model would keep the card blocked whatever the owner set.
  seatset model m2; : > "$STUB/checks"
  nsagain
  grep -qE -- '--model m2( |$)' "$STUB/checks" && ! grep -qE -- '--model m( |$)' "$STUB/checks" && [ -s "$ST/retried.jsonl" ] \
    || fail "the check session did not run on the model set now, or the card was not put back: $(cat "$STUB/checks")"
}
# Bug: a main-red fix card (issue 0) blocked by a sign-in failure was never put back at the resume: startonce()
# refused issue 0, and retry takes no issue 0. It is put back by its card id, once.
t_nostartred() {
  setup '[]'; mkdir -p "$T/$CASE/cards"; c=c20260101T000000-p-0
  landed 0 | jq -c --arg c "$c" '.card = $c | .step = "picked" | .mainRed = "abc1234"' >> "$ST/cards.jsonl"
  echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1}' > "$T/$CASE/cards/$c.out"; : > "$T/$CASE/cards/$c.err"
  fx_in "nsblk $c 0"; [ "$RC" = 0 ] || fail "the main-red card was not blocked: $(cat "$T/$CASE/run.out")"
  st 'select(.step == "blocked") | .reason' | grep -q 'The card is put back once by itself on resume$' \
    || fail "the main-red card's reason does not say a resume puts it back: $(st 'select(.step == "blocked") | .reason')"
  nsback
  [ "$(jq -r 'select(.step == "blocked") | .card' "$ST/retried.jsonl" 2>/dev/null)" = "$c" ] && ! st 'select(.step == "blocked")' | grep -q . \
    || fail "the main-red card blocked by a sign-in failure was not put back at the resume: $(cat "$T/$CASE/run.out")"
  # Bug (E4): the retry of the same main commit's fix comes back as a new card (redpick() gives it its own id), and it
  # blocked so too was put back at a second resume, as the once-only check read the new id alone, not its mainRed.
  c2=c20260101T000100-p-0
  landed 0 | jq -c --arg c "$c2" '.card = $c | .step = "picked" | .mainRed = "abc1234"' >> "$ST/cards.jsonl"
  echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1}' > "$T/$CASE/cards/$c2.out"; : > "$T/$CASE/cards/$c2.err"
  fx_in "nsblk $c2 0"; [ "$RC" = 0 ] || fail "the second main-red card was not blocked: $(cat "$T/$CASE/run.out")"
  nsback
  [ "$(jq -c 'select(.step == "blocked")' "$ST/retried.jsonl" | wc -l)" = 1 ] && [ "$(st "select(.step == \"blocked\") | .card")" = "$c2" ] \
    || fail "the second fix card of main's commit abc1234 was put back at a second resume: $(cat "$T/$CASE/run.out")"
  # Bug (E7): a Tests page card (issue 0, no mainRed), whose one retry testpick() gives, blocked by a sign-in failure
  # was put back at the resume too, a retry beyond testpick()'s; it says to retry it by hand and stays blocked.
  c3=c20260101T000200-p-0
  landed 0 | jq -c --arg c "$c3" '.card = $c | .step = "picked" | .testFile = "t.test.sh"' >> "$ST/cards.jsonl"
  echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login","num_turns":1}' > "$T/$CASE/cards/$c3.out"; : > "$T/$CASE/cards/$c3.err"
  fx_in "nsblk $c3 0"; [ "$RC" = 0 ] || fail "the Tests page card was not blocked: $(cat "$T/$CASE/run.out")"
  st "select(.card == \"$c3\" and .step == \"blocked\") | .reason" | grep -qF "then retry the card (conveyor.sh retry $c3, or Retry on the Board)" \
    || fail "the Tests page card's reason does not say to retry it: $(st "select(.card == \"$c3\" and .step == \"blocked\") | .reason")"
  nsback
  [ "$(jq -c 'select(.step == "blocked")' "$ST/retried.jsonl" | wc -l)" = 1 ] && st "select(.card == \"$c3\" and .step == \"blocked\")" | grep -q . \
    || fail "the Tests page card blocked by a sign-in failure was put back at the resume: $(cat "$T/$CASE/run.out")"
}
