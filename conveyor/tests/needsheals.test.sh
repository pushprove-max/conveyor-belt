#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, one a fault: the needs job's read of the card records
# (needsask(), lib/needsask.sh), its approval read of an issue (yescards()), the job in a `run` (askjob(), lib/run.sh) and the
# rest of the review-retry rule (standinghow(), lib/standing.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branchretry.sh" # brsetup(), brnext()

# The case's own decision ledger (decision.sh's test seam).
nhdec() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@"; }

# Bug caught: add recorded buttons the Board could never accept, or counted bytes instead of characters.
t_decisiondefaults() {
  setup '[]'
  local limit msg
  printf -v limit '%0499dé' 0
  msg=$(nhdec add lines 'Lines?' $'a\nb' test 2>&1) && fail "accepted a two-line default"
  [[ $msg == *"default answer"*"one line"* ]] || fail "missing line limit: $msg"
  msg=$(nhdec add long 'Long?' "$limit!" test --options '["a","b"]' 2>&1) && fail "options hid a long default"
  [[ $msg == *"default answer"*"500 characters"* ]] || fail "missing length limit: $msg"
  msg=$(nhdec add empty 'Empty?' '' test 2>&1) && fail "accepted an empty default"
  [[ $msg == *"at least 1 character"* ]] || fail "missing minimum length: $msg"
  msg=$(nhdec add control 'Control?' $'a\ab' test 2>&1) && fail "accepted a control character"
  [[ $msg == *printable* ]] || fail "missing printable limit: $msg"
  msg=$(nhdec add option 'Option?' yes test --options '["a\nb","yes"]' 2>&1) && fail "accepted a two-line option"
  [[ $msg == *option*"one line"* ]] || fail "missing option line limit: $msg"
  nhdec add valid 'Valid?' "$limit" test >/dev/null || fail "refused a 500-character default"
  jq -es --arg d "$limit" 'length == 1 and .[0].proposedDefault == $d and (.[0] | has("options") | not)' \
    "$T/$CASE/ledger.jsonl" >/dev/null || fail "ledger did not keep just the valid default"
}

# An unusable picker label must not lose the question or discard a different, valid recommendation.
t_pickerdefaults() {
  setup '[]'
  CLAUDE_PROJECT_DIR=$R CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman \
    bash "$SRC/../.claude/hooks/ask-records-decision.sh" <<'JSON' || fail "picker hook failed"
{"tool_input":{"questions":[
  {"header":"Pair","question":"Who should work on this?","options":[{"label":"👩‍💻 Pair on it (Recommended)"},{"label":"Wait"}]},
  {"header":"Publish","question":"Publish today?","options":[{"label":"Yes (Recommended)"},{"label":"Later\n"}]}
]}}
JSON
  jq -es 'map([.question, .proposedDefault, has("options")]) ==
    [["Who should work on this?", "none", false], ["Publish today?", "Yes", false]]' \
    "$T/$CASE/ledger.jsonl" >/dev/null || fail "picker lost a question or recorded an unusable button"
}

# A line of <card> of issue 7 at step <step>, as JSON, with the fields of <extra> (a jq object) added.
nhline() { # <card> <step> [<extra>]
  jq -cn --arg c "$1" --arg s "$2" "{card: \$c, issue: 7, step: \$s, time: \"2026-11-01T00:01:00Z\", tokens: {claude: 0, codex: 0},
    result: \"ok\", sha: \"\", reason: \"\", repo: \"main\"} + ${3:-{\}}"
}

# A failed pass must run again, but the next idle job must not read both histories.
t_needsidle() {
  setup '[]'
  nhline c1 landed > "$STUB/line"
  fx_in 'export CONVEYOR_LEDGER=$STUB/ledger.jsonl
    eval "real$(declare -f recsboth)"
    recsboth() {
      echo read >> "$STUB/reads"
      realrecsboth "$@"
    }
    ( askcards() { return 1; }; needsask )
    for f in "$STATE" "$RETRIED" "$CONVEYOR_LEDGER" "$STUB/ledger.answeredby.jsonl"; do
      ( needsask ) && ( needsask ) || exit 2
      case $f in
        "$STATE"|"$RETRIED") cat "$STUB/line" >> "$f" ;;
        *) touch "$f" ;;
      esac
    done
    needsask'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/reads")" -eq 6 ] || fail "wrong number of needs reads after failure, idle passes or input changes: $(cat "$STUB/reads" "$T/$CASE/run.out")"
}

# The issue check used to load every card on each pick, even with no record change.
t_issueidle() {
  setup '[]'
  nhline c1 blocked > "$ST/cards.jsonl"
  nhline c1 pushed > "$STUB/push"
  fx_in 'declare -A shuts=()
    asking=0 issues=""
    redstale() { :; }
    eval "real$(declare -f turncards)"
    turncards() { echo read >> "$STUB/reads"; realturncards "$@"; }
    closedissues() { echo "ask $1" >> "$STUB/checks"; }
    ( issuework ) && ( issuework ) || exit 2
    cat "$STUB/push" >> "$STATE"
    issuework'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/reads")" -eq 2 ] && [ "$(xargs < "$STUB/checks")" = "ask 7 ask 7 ask" ] \
    || fail "idle issue check rescanned history, skipped the tracker or kept a pushed card: $(cat "$STUB"/{reads,checks} "$T/$CASE/run.out")"
}

# A retried parent was told to redo a landed follow-up after archival.
t_carriedarchive() {
  setup '[]'
  nhline c1 blocked > "$ST/retried.jsonl"
  mkdir -p "$ST/archive"
  nhline c2 landed '{issue: 8}' > "$ST/archive/ended.jsonl"
  nhline c3 landed '{issue: 9}' > "$ST/cards.jsonl"
  jq -cn '[range(8;11) | {number: ., title: "finding", body: "Follow-up to #7 (review)"}]' > "$STUB/closed-issues.json"
  fx_in 'carried 7 "$STUB/parent"'
  [ "$RC" = 0 ] && [ "$(grep finding$ "$T/$CASE/run.out")" = "#10 finding" ] \
    || fail "retried parent should carry only the unlanded finding: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h485df14821b2. Bug it catches: needsask() read the card records and the retried file in two reads
# with no lock, so a review-retry that moved the blocked card's lines between them (moveout(), lib/issues.sh) left the
# card blocked in the one and retried in the other, and the card was asked as blocked by its review again, with its
# own reason as both blocks. What must stay true: no move falls between the two reads. The other writer, a real
# review-retry move (locked moveout), starts right after needsask's read of the card records, and needsask waits on its
# event (the FIFO): "held" when the lock it moves under was taken (it then waits for the lock and moves), "free" and
# "moved" when it was not, or "moved" alone when moveout takes no lock at all. The case waits for the move to end.
t_needsaskreadsboth() {
  setup '[]'
  local c=c20261101T000000-main-7 q
  nhline "$c" blocked '{result: "blocked", reason: "the fix for [P1] a.txt did not hold after 3 rounds", kept: "kept/c0"}' > "$ST/cards.jsonl"
  mkdir -p "$ST/kept/c0" && echo patch > "$ST/kept/c0/$c.patch" && mkfifo "$T/$CASE/ev" || fail "the kept patch or the FIFO could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'exec {ev}<>"$T/$CASE/ev"; eval "real$(declare -f stdb)"
    say() { echo "$1" >> "$T/$CASE/events"; echo "$1" >&"$ev"; }
    stdb() {
      realstdb "$@" || return
      [ "$*" = "ask lines cards" ] && [ ! -e "$T/$CASE/tried" ] || return 0
      : > "$T/$CASE/tried"
      ( flock() { if [ "$1" = 5 ]; then if command flock -n 5; then say free; else say held; command flock 5; fi; else command flock "$@"; fi; }
        if MOVETAG=". + {retriedAt: \$at, retriedBy: \"review-retry\"}" locked moveout ".card == \$c" --arg c '"$c"'; then say moved; else say failed; fi
      ) 5>&- > /dev/null 2>&1 &
      local e; read -r -u "$ev" e; [ "$e" != free ] || read -r -u "$ev" e
    }
    CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl needsask
    grep -qxE "moved|failed" "$T/$CASE/events" || read -r -u "$ev" _'
  [ -e "$T/$CASE/tried" ] || fail "needsask did not read the card records: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/events")" = $'held\nmoved' ] \
    || fail "the review-retry move was not held by needsask's read and then made (events: $(tr '\n' ' ' < "$T/$CASE/events")): $(cat "$T/$CASE/run.out")"
  jq -e --arg c "$c" 'select(.card == $c and .retriedBy == "review-retry")' "$ST/retried.jsonl" > /dev/null \
    || fail "the review-retry move of $c is not in the retried file"
  q=$(nhdec list | jq -r --arg id "blocked-$c" '.[] | select(.id == $id) | .question')
  [ -n "$q" ] || fail "card $c was not put to the owner: $(cat "$T/$CASE/run.out")"
  [[ $q != *'blocked by its review again'* ]] || fail "a review-retry between needsask's two reads made card $c its own earlier block: $q"
}

# A missing standing kind can be refused, left out of the Foreman's rules or lost when another kind changes.
t_needsstanding() {
  setup '[]'
  local out kind
  for kind in shut-on-main push-retry first-test-retry; do
    loop auto standing "$kind" on >/dev/null || fail "could not enable $kind"
  done
  out=$(loop auto standing) || fail "could not list standing rules"
  [[ $out == *'- push-retry:'*'`push-now` once per failed head'*'`auto act push-retry '* ]] || fail "missing saved push retry or log: $out"
  # Plain shut strands dependent parts. A retry needs a separate comment command and the right target.
  [[ $out == *'- shut-on-main:'*'`shut <card> --done`'*'`shut <card>`'* ]] || fail "wrong split or ordinary shut: $out"
  # Retry ends a card note, so the ruling log must keep the failure even without an issue.
  [[ $out == *'- first-test-retry:'*'`gh-write issue comment <issue> --body "<failure>"`'*'`retry <issue>`'* \
    && $out == *'`retry <card>`'*'`auto act first-test-retry "Retried <card> after <failure>"`'* ]] || fail "missing comment, retry or failure log: $out"
  loop auto standing shut-on-main off >/dev/null || fail "could not disable shut-on-main"
  out=$(loop auto standing) || fail "could not list remaining rules"
  [[ $out != *'- shut-on-main:'* && $out == *'- first-test-retry:'* ]] || fail "wrong remaining rules: $out"
  loop auto standing first-test-retry off >/dev/null || fail "could not disable first-test-retry"
  loop auto standing push-retry off >/dev/null || fail "could not disable push-retry"
  loop auto standing push-stop off >/dev/null || fail "could not disable push-stop" # the one kind that is on by default
  out=$(loop auto standing) || fail "could not list disabled rules"
  [ -z "$out" ] || fail "rules still on: $out"
}

# Self-heals entry h499bc4b1b477. Bug it catches: the rest of the review-retry rule told the Foreman to log a retry with
# a bare `auto act review-retry`, which auto refuses (it names no <what>), while the rule says to log nothing.
t_reviewretryhow() {
  setup '[]'
  local out
  out=$(loop auto standing review-retry how 2>&1) || fail "auto standing review-retry how failed: $out"
  [[ $out == *'failed retry'* ]] || fail "auto standing review-retry how printed no rule: $out"
  [[ $out != *'the engine lands it instead'* ]] || fail "review-retry promises to land a second block: $out"
  [[ $out != *'auto act review-retry`'* ]] || fail "the review-retry rule names an auto act command that auto refuses: $out"
}

# Self-heals entry h2df34d2a4b45. Bugs it catches: the turn's needs job (askjob(), lib/run.sh) ran only under serve, so
# a card of a `run` (run --only 7) that waits on the owner's answer to its question never got its ledger decision; and
# a run that ran the whole needs job acted on another issue: issue 8's answered approval gave its card back.
t_runaskjob() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-01)]"
  local ca=c20261101T000000-main-7 cy=c20261101T000300-main-8 o
  fx_in 'packget owner.name o && printf %s "$o"'; o=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$o" ] || fail "the pack's owner.name could not be read: $o"
  { nhline "$ca" build; nhline "$ca" decision '{decision: {question: "Which?", options: ["a", "b"]}}'
    nhline "$cy" picked '{issue: 8}'; nhline "$cy" blocked "{issue: 8, result: \"blocked\", reason: \"visible to customers or staff: needs $o's yes: a.txt changes\"}"; } > "$ST/cards.jsonl"
  nhdec add "yes-$cy" "Card $cy (#8) needs your yes on a visible change: a.txt changes." 'Approve and retry' "conveyor engine: card held" \
    --options '["Approve and retry","Leave it held"]' > /dev/null 2>&1 && nhdec answer "yes-$cy" 'Approve and retry' > /dev/null 2>&1 \
    || fail "decision yes-$cy could not be added and answered"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl; serve="" nopack="" asker="" atried=-1000000 runcards='"$ca"'
    askjob; [ -n "$asker" ] || { echo "askjob started no job"; exit 1; }; wait "$asker"'
  [ "$RC" = 0 ] || fail "the run's needs job failed: $(cat "$T/$CASE/run.out")"
  nhdec list | jq -e --arg id "ask-$ca" 'any(.[]; .id == $id)' > /dev/null \
    || fail "a run's card $ca that waits on its question got no ledger decision: $(cat "$T/$CASE/run.out")"
  ! jq -e --arg c "$cy" 'select(.card == $c)' "$ST/retried.jsonl" > /dev/null 2>&1 \
    || fail "a run of issue 7 gave back card $cy of issue 8 on its answered approval: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hbbb5ca60af3b. Bug it catches: the approval of a card held for the yes read the issue's body with a
# gh read of its own, not ghissue() (lib/ghlimit.sh), so a read GitHub's limit refused was not said as such.
t_yesapprovelimit() {
  setup "[$(issue 7 2026-01-01)]"
  local c=c20261101T000300-main-7 o
  fx_in 'packget owner.name o && printf %s "$o"'; o=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$o" ] || fail "the pack's owner.name could not be read: $o"
  { nhline "$c" picked; nhline "$c" blocked "{result: \"blocked\", reason: \"visible to customers or staff: needs $o's yes: a.txt changes\"}"; } > "$ST/cards.jsonl"
  nhdec add "yes-$c" "Card $c (#7) needs your yes on a visible change: a.txt changes." 'Approve and retry' "conveyor engine: card held" \
    --options '["Approve and retry","Leave it held"]' > /dev/null 2>&1 && nhdec answer "yes-$c" 'Approve and retry' > /dev/null 2>&1 \
    || fail "decision yes-$c could not be added and answered"
  : > "$STUB/view-limit.7"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl yescards "$(stdb ask lines cards)"'
  grep -qF "GitHub's limit for this account is used up, so the body of #7 could not be read" "$T/$CASE/run.out" \
    || fail "the approval did not say that GitHub's limit refused the read of #7: $(cat "$T/$CASE/run.out")"
}

# A second finding outside the approved table used to disappear from the block, so both automatic paths retried it.
t_reviewapprovalheld() {
  ckpt after_build
  local marked='[P2] [visible-unapproved] a.txt:2 The approved table omits this sentence.'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on >/dev/null && loop auto standing review-retry on >/dev/null || fail "could not enable review-retry"
  mkdir -p "$FXWT.rounds"
  echo '{"id":"E1","round":1,"line":"[P1] a.txt:1 wrong value"}' > "$FXWT.rounds/findings.jsonl"
  printf '%s\n' '[P1] [E1] a.txt:1 wrong value' "$marked" 'USER-VISIBLE: differs: extra sentence' 'VERDICT: NO-GO' > "$FXWT.review"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '[[ $REVIEWT == *"outside the approved table"*"[visible-unapproved]"* ]] || exit 1
    c=c7 n=7 wt=$FXWT issue="{}" mode=build pass=3 rounds=1 res=NO-GO fin="" earlier="" rline=""
    cardfix'
  jq -es --arg mark "$marked" 'any(.[]; .card == "c7" and .step == "blocked" and (.reason | contains($mark) and contains("wrong value")))' "$ST/cards.jsonl" >/dev/null \
    || fail "review prompt or block lost the unapproved finding: $(cat "$T/$CASE/run.out")"
  fx_in 'needsretry; needsask'
  [ ! -s "$ST/auto/review-retry.cards" ] || fail "needsretry attempted the marked card"
  loop auto decide >/dev/null || fail "auto decide failed"
  nhdec list | jq -e 'any(.[]; .id == "blocked-c7" and .answeredAt == null)' >/dev/null || fail "auto did not leave the card for the owner"
  local out
  out=$(CONVEYOR_REVIEWRETRY=c7 loop retry 7 2>&1)
  [[ $out == *"a visible change is not approved"* && ! -s "$ST/retried.jsonl" ]] || fail "review-retry gave back the marked card: $out"
  # A previous retry must not let legacy review-land bypass the approval either.
  nhline c6 blocked '{retriedBy:"review-retry", retriedAt:"2026-11-01T00:02:00Z"}' > "$ST/retried.jsonl"
  out=$(CONVEYOR_REVIEWLAND=1 loop retry 7 2>&1)
  [[ $out == *"a visible change is not approved"* ]] || fail "review-land missed the approval mark: $out"
}

# Auto on with review-retry must give the first review block back once.
t_automodegates() {
  setup "[$(issue 7 2026-01-01)]"
  local c1=c20261101T000000-main-7 rv='the fix for [P1] a.txt did not hold after 3 rounds'
  CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl loop auto on > /dev/null 2>&1 && loop auto standing review-retry on > /dev/null 2>&1 \
    || fail "auto or its standing review-retry could not be turned on"
  nhline "$c1" blocked "{result: \"blocked\", reason: \"$rv\", kept: \"kept/c1\"}" > "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl needsretry'
  jq -e --arg c "$c1" 'select(.card == $c and .retriedBy == "review-retry")' "$ST/retried.jsonl" > /dev/null 2>&1 \
    || fail "needsretry did not give back $c1 while auto was on: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a split part (issue 0) that its review blocked was never given back by review-retry; and as each retry
# gives a part a new card id, `retry <card>` as review-retry had no count of the part, so it gave each later card back.
# Another part's block for an unapproved change ($x), or such a block of an earlier card of the same part ($o), left in
# place when land-branch took the part over, must not stop the retry of the part's card now.
t_partreviewretry() {
  setup '[]'
  local e=c20261101T000000-main-0 c2=c20261101T000300-main-0 x=c20261101T000100-main-0 o=c20261031T000000-main-0 out rc
  local rv='the fix for [P1] a.txt did not hold after 1 round' part='{issue: 0, noIssue: "Split part of #7"'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  { nhline "$o" picked "$part, entry: \"$e\"}"
    nhline "$o" blocked "{issue: 0, result: \"blocked\", reason: \"${rv/a.txt/[visible-unapproved] a.txt}\"}"
    nhline "$e" picked "$part, entry: \"$e\"}"; nhline "$e" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}"
    nhline "$x" picked "$part, entry: \"$x\"}"
    nhline "$x" blocked "{issue: 0, result: \"blocked\", reason: \"${rv/a.txt/[visible-unapproved] a.txt}\"}"; } > "$ST/cards.jsonl"
  [ "$(loop health | jq -c '[.blocked[] | [.card, .reviewRetried]]')" = "[[\"$o\",false],[\"$e\",false],[\"$x\",false]]" ] || fail "health did not show the first blocks as not retried: $(loop health)"
  fx_in needsretry
  jq -es --arg c "$e" '[.[] | select(.retriedBy != null) | [.card, .retriedBy]] == [[$c, "review-retry"]]' "$ST/retried.jsonl" > /dev/null \
    || fail "review-retry did not give back the part's first card alone: $(cat "$T/$CASE/run.out" "$ST/retried.jsonl")"
  grep -qF "retried Split part of #7 (card $e): it was blocked by its review" "$CONVEYOR_RULING_LOG" || fail "the retry of $e was not logged: $(cat "$T/$CASE/run.out")"
  # The watcher's retry of the same card, late: done already, so its status is 3 and it logs no second act.
  out=$(CONVEYOR_REVIEWRETRY=$e loop retry "$e" 2>&1); rc=$?
  [ "$rc" = 3 ] && [[ $out == *"review-retry already gave back card $e;"* ]] || fail "the second runner's retry of $e (exit $rc) was not read as done: $out"
  { nhline "$c2" picked "$part, entry: \"$e\"}"; nhline "$c2" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}"; } >> "$ST/cards.jsonl"
  loop health | jq -e --arg c "$c2" 'any(.blocked[]; .card == $c and .reviewRetried == true)' > /dev/null || fail "health did not show $c2 as the part's second block: $(loop health)"
  out=$(CONVEYOR_REVIEWRETRY=$c2 loop retry "$c2" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"already gave the work of card $c2 back once (its card $e "* ]] || fail "review-retry (exit $rc) gave the part back a second time: $out"
  fx_in needsretry
  ! grep -qF "$c2" "$ST/auto/review-retry.cards" || fail "needsretry tried the part's second block"
}

# Bug it catches: a land-branch card of a branch that names no issue has no entry before its first retry, so health gave it
# no reviewRetried and review-retry never took it. Its next card, picked by the entry that retry makes, is its second.
t_branchreviewretry() {
  brsetup keep
  local c2 rv='the fix for [P1] s.txt did not hold after 1 round'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  jq -c --arg r "$rv" 'if .step == "blocked" then .reason = $r else . end' "$ST/cards.jsonl" > "$T/$CASE/blocked.jsonl" && mv "$T/$CASE/blocked.jsonl" "$ST/cards.jsonl" \
    || fail "the block reason of $BRC could not be set"
  loop health | jq -e --arg c "$BRC" 'any(.blocked[]; .card == $c and .reviewRetried == false and .name == "Branch: lb")' > /dev/null \
    || fail "health did not show $BRC as the first block of branch lb: $(loop health)"
  fx_in needsretry
  jq -es --arg c "$BRC" 'any(.[]; .card == $c and .retriedBy == "review-retry")' "$ST/retried.jsonl" > /dev/null \
    || fail "review-retry did not give back $BRC: $(cat "$T/$CASE/run.out")"
  grep -qF "retried Branch: lb (card $BRC): it was blocked by its review" "$CONVEYOR_RULING_LOG" || fail "the retry of $BRC was not logged by its name: $(cat "$T/$CASE/run.out")"
  brnext; c2=$(head -n 1 "$T/$CASE/run.out")
  nhline "$c2" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}" >> "$ST/cards.jsonl"
  loop health | jq -e --arg c "$c2" 'any(.blocked[]; .card == $c and .reviewRetried == true)' > /dev/null || fail "health did not show $c2 as the second block of branch lb: $(loop health)"
  fx_in needsretry
  ! grep -qF "$c2" "$ST/auto/review-retry.cards" || fail "needsretry tried the second block of branch lb"
  # Bug: the retries were counted by the branch's name, so a new branch lb of another change had none left.
  local c3
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'names && brcommit lb main u.txt other && locked pickbranch lb 0 "another change" "$(branchtip "$BRANCH")" "" "$(branchtip lb)"'
  c3=$(tail -n 1 "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $c3 == c*-0 ]] || fail "the new branch lb was not picked: $(cat "$T/$CASE/run.out")"
  nhline "$c3" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}" >> "$ST/cards.jsonl"
  loop health | jq -e --arg c "$c3" 'any(.blocked[]; .card == $c and .reviewRetried == false)' > /dev/null \
    || fail "health counted the old branch lb's retry against $c3 of the new branch lb: $(loop health)"
  fx_in needsretry
  jq -es --arg c "$c3" 'any(.[]; .card == $c and .retriedBy == "review-retry")' "$ST/retried.jsonl" > /dev/null \
    || fail "review-retry did not give back $c3 of the new branch lb: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the pick gave a part's first review block back itself (tcretry(), no retriedBy) before the watcher's
# poll, and that retry was not counted, so review-retry gave the part's second review block back too. The pick runs here
# between the first block and review-retry's first read.
t_partpickretry() {
  brsetup "" part
  local c2 out rc rv='the fix for [P1] s.txt did not hold after 1 round'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  jq -c --arg r "$rv" 'if .step == "blocked" then .reason = $r else . end' "$ST/cards.jsonl" > "$T/$CASE/blocked.jsonl" && mv "$T/$CASE/blocked.jsonl" "$ST/cards.jsonl" \
    || fail "the block reason of $BRC could not be set"
  fx_in 'locked pick "" "" "[]"'
  read -r c2 _ < <(tail -n 1 "$T/$CASE/run.out")
  [[ $c2 == c*-0 ]] && [ "$c2" != "$BRC" ] && jq -es --arg c "$BRC" 'any(.[]; .card == $c and .step == "blocked" and .retriedAt != null and .retriedBy == null)' "$ST/retried.jsonl" > /dev/null \
    || fail "the pick did not give $BRC back itself: $(cat "$T/$CASE/run.out")"
  nhline "$c2" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}" >> "$ST/cards.jsonl"
  loop health | jq -e --arg c "$c2" 'any(.blocked[]; .card == $c and .reviewRetried == true)' > /dev/null || fail "health did not show $c2 as the part's second block: $(loop health)"
  out=$(CONVEYOR_REVIEWRETRY=$c2 loop retry "$c2" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"a retry already gave the work of card $c2 back once (its card $BRC "* ]] || fail "review-retry (exit $rc) gave the part back a second time: $out"
}

# Bug it catches: the switch was read once for a whole list of cards, so a card after the first was given back though
# the owner had turned review-retry off; and `auto act` refused to log the first card's retry, as the kind was off by
# then, so a retry that took place had no row in the ruling log. The owner's command runs here right after that retry.
t_reviewretryoff() {
  setup '[]'
  local a=c20261101T000000-main-0 b=c20261101T000100-main-0 c out rv='the fix for [P1] a.txt did not hold after 1 round'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  for c in "$a" "$b"; do
    nhline "$c" picked "{issue: 0, noIssue: \"Split part of #7\", entry: \"$c\"}"; nhline "$c" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}"
  done > "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'bash() { command bash "$@"; local rc=$?
      [[ " $* " != *" retry "* ]] || command bash "$HERE/conveyor.sh" auto standing review-retry off > /dev/null < /dev/null || echo "the switch stayed on"
      return "$rc"; }
    needsretry'
  jq -es --arg a "$a" --arg b "$b" 'any(.[]; .card == $a and .retriedBy == "review-retry") and all(.[]; .card != $b)' "$ST/retried.jsonl" > /dev/null \
    || fail "review-retry did not give back $a alone: $(cat "$T/$CASE/run.out" "$ST/retried.jsonl")"
  grep -qF "$b is not given back" "$T/$CASE/run.out" && [ -n "$(st "select(.card == \"$b\" and .step == \"blocked\")")" ] \
    || fail "$b did not stay blocked with the reason told: $(cat "$T/$CASE/run.out")"
  grep -qF "retried Split part of #7 (card $a): it was blocked by its review" "$CONVEYOR_RULING_LOG" || fail "the retry of $a was not logged once the kind was off: $(cat "$T/$CASE/run.out")"
  CONVEYOR_REVIEWRETRY=$b loop auto act review-retry "retried $b" > /dev/null 2>&1 && fail "auto act logged a retry of $b, which review-retry did not give back"
  # Bugs it catches: the retry of $a, logged already (by this engine, or by one before the field card, in either text),
  # got a second ruling when its act was asked for again; and the receipt told the new text, which the log does not have.
  # A row with no card counts only from a later second than the retry, so it gets one here.
  for c in . 'del(.card) | .utc |= (fromdate + 1 | todate)' "del(.card) | .answer = \"retried #7: its card $a was blocked by its review\""; do
    c=$(jq -c "$c" "$CONVEYOR_RULING_LOG"); printf '%s\n' "$c" > "$CONVEYOR_RULING_LOG"; out=$(CONVEYOR_REVIEWRETRY=$a loop auto act review-retry "retried $a again" 2>&1)
    [ "$(cat "$CONVEYOR_RULING_LOG")" = "$c" ] && [ "$out" = "$(jq -r '"Done without asking (review-retry): \(.answer); logged as \(.id)."' <<<"$c")" ] || fail "the retry of $a, logged as $c, was logged again or told wrongly: $out"
  done
  # Bug it catches: the log was read before its lock, so the act of a second runner that came in between was not seen.
  # The flock on PATH runs that whole act right before the first act takes the lock. The log has an old row of $b alone.
  printf '%s\n' "${c//$a/$b}" > "$CONVEYOR_RULING_LOG"
  printf '%s\n' '#!/usr/bin/env bash' "[ \"\$*\" != '-w 10 9' ] || ! mkdir '$T/$CASE/once' 2>/dev/null || CONVEYOR_MAIN='$R' bash '$SRC/conveyor.sh' auto act review-retry second > /dev/null" \
    "exec '$(type -P flock)' \"\$@\"" > "$STUB/flock"; chmod +x "$STUB/flock"
  CONVEYOR_REVIEWRETRY=$a loop auto act review-retry first > /dev/null 2>&1 || fail "the first act of two failed"
  rm -f "$STUB/flock"
  [ "$(jq -r .answer "$CONVEYOR_RULING_LOG")" = "retried #7: its card $b was blocked by its review"$'\nsecond' ] || fail "two runners' acts of one retry are not one ruling: $(cat "$CONVEYOR_RULING_LOG")"
}

# Bug it catches: the words that wait for the owner were read once, before the retry, so a card whose block reason holds
# a word the owner reserved after that read was given back. The owner's command runs here between the read and the retry.
t_reviewretryreserved() {
  setup '[]'
  local a=c20261101T000000-main-0 rv='the fix for [P1] billing.txt did not hold after 1 round'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  { nhline "$a" picked "{issue: 0, noIssue: \"Split part of #7\", entry: \"$a\"}"; nhline "$a" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}"; } > "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'bash() { [[ " $* " != *" retry "* ]] || command bash "$HERE/conveyor.sh" auto reserved add billing > /dev/null < /dev/null || echo "the word was not reserved"
      command bash "$@"; }
    needsretry'
  grep -qF "review-retry left the work of card $a for the owner: its block reason names billing" "$T/$CASE/run.out" \
    && [ -n "$(st "select(.card == \"$a\" and .step == \"blocked\")")" ] || fail "$a did not stay blocked for the reserved word: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: land-branch took a split part over from its blocked card ($BRC), and review-retry gave that old card
# back all the same, which spent the one retry of the part's card now ($c2). health leaves the old card out.
t_partsuperseded() {
  brsetup "" part
  local c2 out rc rv='the fix for [P1] s.txt did not hold after 1 round'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto on > /dev/null && loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  jq -c --arg r "$rv" 'if .step == "blocked" then .reason = $r else . end' "$ST/cards.jsonl" > "$T/$CASE/blocked.jsonl" && mv "$T/$CASE/blocked.jsonl" "$ST/cards.jsonl" \
    || fail "the block reason of $BRC could not be set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'names && locked pickbranch "$PART" 0 "A part" "$(branchtip "$BRANCH")" "$PART" "$(branchtip "$PART")"'
  c2=$(tail -n 1 "$T/$CASE/run.out"); [ "$RC" = 0 ] && [[ $c2 == c*-0 ]] || fail "land-branch did not take the part over: $(cat "$T/$CASE/run.out")"
  nhline "$c2" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}" >> "$ST/cards.jsonl"
  out=$(CONVEYOR_REVIEWRETRY=$BRC loop retry "$BRC" 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"a later card took over the work of card $BRC,"* ]] || fail "a late review-retry (exit $rc) of the superseded card was not refused: $out"
  fx_in needsretry
  jq -es --arg c "$c2" '[.[] | select(.retriedBy != null) | [.card, .retriedBy]] == [[$c, "review-retry"]]' "$ST/retried.jsonl" > /dev/null \
    || fail "review-retry did not give back the part's card now alone: $(cat "$T/$CASE/run.out" "$ST/retried.jsonl")"
}

# nhrace <file> <stdin> <auto's words>...: a review-retry of a split part's card, blocked for billing.txt, that waits
# before its card's lines move (for a snapshot's copy, on fd 5: moveout(), lib/issues.sh) while the owner's `auto`
# command runs. The flock on PATH stops the retry at that lock till that command has ended or waits for a lock, then
# keeps <file>, which the command changes, as it is at the move: $T/$CASE/ev/file.atmove.
nhrace() {
  local a=c20261101T000000-main-0 evp off rc rv='the fix for [P1] billing.txt did not hold after 1 round' file=$1 in=$2; shift 2
  { nhline "$a" picked "{issue: 0, noIssue: \"Split part of #7\", entry: \"$a\"}"; nhline "$a" blocked "{issue: 0, result: \"blocked\", reason: \"$rv\"}"; } > "$ST/cards.jsonl"
  ev_open atmove; ev_open offstate # both pipes stay open here, so no signal waits for its reader
  export NHREAL NHEV=$T/$CASE/ev NHFILE=$file; NHREAL=$(type -P flock)
  cat > "$STUB/flock" <<'SH'
#!/usr/bin/env bash
if [ -n "${NHOFF:-}" ]; then "$NHREAL" -n "$@" && exit; echo waits > "$NHEV/offstate"
elif [ "$*" = 5 ] && mkdir "$NHEV/once" 2>/dev/null; then
  echo go > "$NHEV/atmove"; read -r -t 60 _ < "$NHEV/offstate" || exit 1
  cp "$NHFILE" "$NHEV/file.atmove"
fi
exec "$NHREAL" "$@"
SH
  chmod +x "$STUB/flock"
  ( ev_wait atmove 60 && NHOFF=1 CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" auto "$@" <<<"$in"; rc=$?; ev_signal offstate; exit "$rc" ) > "$T/$CASE/off.out" 2>&1 & off=$!
  CONVEYOR_REVIEWRETRY=$a CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" retry "$a" > "$T/$CASE/retry.out" 2>&1; rc=$?
  wait "$off" || fail "the owner's auto $* failed: $(cat "$T/$CASE/off.out")"
  rm -f "$STUB/flock"; unset NHREAL NHEV NHFILE
  [ "$rc" = 0 ] && jq -es --arg a "$a" 'any(.[]; .card == $a and .retriedBy == "review-retry")' "$ST/retried.jsonl" > /dev/null || fail "$a was not given back (exit $rc): $(cat "$T/$CASE/retry.out")"
}

# Bug it catches: the owner's `off` ended after the retry had read the switch and before the card's lines moved, so the
# card went back with the kind off.
t_reviewretryoffrace() {
  setup '[]'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto standing review-retry on > /dev/null || fail "review-retry could not be turned on"
  nhrace "$R/.conveyor/project.json" '' standing review-retry off
  jq -e '.auto.standing | index("review-retry") != null' "$T/$CASE/ev/file.atmove" > /dev/null || fail "the card was given back after the owner's off had ended"
  jq -e '.auto.standing | index("review-retry") == null' "$R/.conveyor/project.json" > /dev/null || fail "the owner's off was lost: $(cat "$T/$CASE/off.out")"
}

# Bug it catches: `auto rulings` on a build host saved the owner's new profile item (billing) without the pack's lock,
# after the retry had read the items and before the card's lines moved, so a card whose block names the item went back.
t_reviewretryprofilerace() {
  setup '[]'
  export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  loop auto standing review-retry on > /dev/null && echo '{"source":"profile","held":["Keep"]}' | loop auto rulings > /dev/null || fail "review-retry or the profile could not be set"
  nhrace "$ST/auto/rulings.jsonl" '{"source":"profile","held":["billing"]}' rulings
  jq -se '.[0].held == ["Keep"]' "$T/$CASE/ev/file.atmove" > /dev/null || fail "the card was given back after the owner's profile item had been saved"
  jq -se '.[0].held == ["billing"]' "$ST/auto/rulings.jsonl" > /dev/null || fail "the owner's profile item was lost: $(cat "$T/$CASE/off.out")"
}

# Bug it catches: recsboth() read the card records and the retried lines as one text and split it with bash pattern
# removal (${l%%<separator>*} and ${l#*<separator>}), whose time grows with the square of the records' size: each needs
# job (needsjob(), a fork of `serve`) spun on a core with no child and never ended on 18 MB of records. Here 100 KB
# took about 15 s of the shell's own processor time (bash's `times`, so a busy machine does not fail the case); two
# reads take a fraction of one. What must stay true: each variable holds exactly its file's lines.
t_recsbothbig() {
  setup '[]'
  local u
  jq -cn 'range(450) | {card: "c20261101T000000-main-\(.)", issue: 7, step: "landed", time: "2026-11-01T00:01:00Z",
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ("a reason " * 20), repo: "main"}' > "$ST/cards.jsonl"
  jq -cn 'range(3) | {card: "c20261001T000000-main-\(.)", issue: 7, step: "blocked", time: "2026-10-01T00:01:00Z",
    tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "r", repo: "main"}' > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'times > "$T/$CASE/t0"; recsboth cs old || exit 1; times > "$T/$CASE/t1"
    printf "%s\n" "$cs" > "$T/$CASE/cs"; printf "%s\n" "$old" > "$T/$CASE/old"'
  [ "$RC" = 0 ] || fail "recsboth failed on 100 KB of records: $(cat "$T/$CASE/run.out")"
  # The shell's own user time is the first field of the first line `times` prints (<m>m<s>s).
  u=$(cat "$T/$CASE/t0" "$T/$CASE/t1" | awk 'NR % 2 == 1 { split($1, a, /[ms]/); t[NR] = a[1] * 60 + a[2] } END { printf "%.2f", t[3] - t[1] }')
  awk -v u="$u" 'BEGIN { exit !(u < 2) }' || fail "recsboth used $u s of its shell's own processor time on 100 KB of records (2 s at most)"
  cmp -s <(jq -c . "$ST/cards.jsonl") <(jq -c . "$T/$CASE/cs") || fail "recsboth's card records are not the card records file's lines"
  cmp -s <(jq -c . "$ST/retried.jsonl") <(jq -c . "$T/$CASE/old") || fail "recsboth's retried lines are not the retried file's lines"
}

# A bounded wake picked from the fresh list before checking owner approvals, then exited.
t_wakeapproval() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'eventkind=wake left=1 serve="" running=0 scanner="" sampled=$SECONDS loopid=$BASHPID building=0 cap=1 recorddir=$STUB
    declare -A mine=() shuts=()
    pushensure() { :; }; packturn() { :; }; pickcontrol() { :; }; turnended() { :; }
    cardsbusy() { :; }; blockhold() { :; }; turnsay() { :; }; issuesstart() { :; }
    turneligible() { asking=1 now=running issues=$(<"$STUB/issues.json"); }
    reopened() { :; }; startagain() { :; }; redstale() { :; }
    approved() { jq -er ".[0].number" <<<"$1" > "$STUB/approved"; }
    turnpickstep() { cat "$STUB/approved"; return 1; }
    healsharmbatch() { return 1; }; healsselfbatch() { return 1; }
    dispatchpick'
  grep -qx 7 "$T/$CASE/run.out" || fail "wake pick missed approval for #7: $(cat "$T/$CASE/run.out")"
}

# A full belt used to start a background overlap check after reading saved issues.
t_fullpicknoworker() {
  setup '[]'
  fx_in 'building=1 cap=1 inuse=1 now=running left=1 ovlfile=$STUB/early
    nopack="" old="" nocli="" mhold="" bhold="" ctl=$(ctl)
    declare -A mine=()
    urgent() { :; }; redfix() { :; }; redtests() { :; }
    ghwait() { return 1; }; apifresh() { return 1; }
    issuesaved() { issues="[]" issueseen="{}"; }
    nowclosed() { echo checked; }; slotturn() { :; }
    ovlahead() { echo worker; }
    turneligible || exit 1
    wait'
  [ "$RC" = 0 ] && grep -qx checked "$T/$CASE/run.out" && ! grep -qx worker "$T/$CASE/run.out" ||
    fail "full belt should check closed issues without starting a worker: $(cat "$T/$CASE/run.out")"
}

# A failed control refresh or slot update at capacity counted toward ending the loop.
t_fullpickretry() {
  setup '[]'
  fx_in 'building=1 cap=1 inuse=1 now=running nopack=1
    declare -A mine=()
    urgent() { :; }; redfix() { :; }; redtests() { :; }
    echo "{\"mode\":\"sideways\"}" > "$CONTROL"
    slotturn() { echo slot; return 1; }
    turneligible && [ -z "$asking" ]'
  [ "$RC" = 0 ] && grep -qx slot "$T/$CASE/run.out" || fail "full belt failed a pick check: $(cat "$T/$CASE/run.out")"
}

# A slow batch filing must let dispatch return before GitHub answers.
t_slowbatchpick() {
  setup '[]'
  fx_in 'eventkind=wake left=1 serve=1 running=1 scanner="" loopid=$BASHPID building=0 cap=1 recorddir=$STUB
    declare -A mine=()
    pushensure() { :; }; packturn() { :; }; pickcontrol() { :; }; turnended() { :; }
    cardsbusy() { :; }; blockhold() { :; }; turnsay() { :; }; issuesstart() { :; }
    turneligible() { asking=1 now=running; }
    turnpickstep() { return 1; }
    ev_open picked
    echo "{}" > "$SELFHEALS"
    healsharmbatch() { ev_wait picked 5 && echo released > "$STUB/checked"; return 1; }
    healsselfbatch() { return 1; }
    dispatchpick && ev_signal picked
    wait'
  [ -s "$STUB/checked" ] || fail "batch filing blocked dispatch: $(cat "$T/$CASE/run.out")"
}

# A slow closed-issue read used to hold the next pick in the loop shell.
t_slowissuepick() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'serve=1 running=1 ktried=$SECONDS sampled=$SECONDS now=running
    declare -A shuts=()
    turneligible() { asking="" issues=""; }
    redstale() { :; }
    ev_open picked
    closedissues() { ev_wait picked 5 && echo released > "$STUB/checked"; }
    turnask && ev_signal picked
    wait'
  [ -s "$STUB/checked" ] || fail "turnask waited on closedissues before picking: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h6892756af742. Bug it catches: a standalone `run --only 7` wrote ask-<card> to the ledger via
# askjob(), then when the card was shut before the next IDLE interval the run skipped the next ledger pass and exited
# after reaping the card, leaving ask-<card> open. Uses run() itself because the closing pass runs when run() exits.
t_runaskshut() {
  setup "[$(issue 7 2026-01-01)]"
  local ca=c20261101T000000-main-7 ans
  { nhline "$ca" picked; nhline "$ca" decision '{decision: {question: "Which?", options: ["a", "b"]}}'; } > "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  serveeng "$SRC" 'nojobs; export CONVEYOR_LEDGER="'"$T/$CASE/ledger.jsonl"'"
    IDLE=60 POLL=1; onlyreport() { :; }; turnask() { asking=""; }; ONLY="[7]"
    eval "orig_$(declare -f turnopen)"
    turnopen() {
      if [ -z "${injected:-}" ]; then
        ev_wait c7 & p7=$!; mine[$p7]="'"$ca"' 7"; runcards="'"$ca"'"; injected=1
      elif [ "${injected:-}" = 1 ]; then
        [ -z "$asker" ] || wait "$asker" 2>/dev/null
        append "$(line "'"$ca"'" 7 blocked ok "{\"reason\":\"stopped by the owner\"}")" || exit 8
        ev_signal c7; wait "$p7"; injected=2
      fi
      orig_turnopen
    }
    run' > "$STUB/run.out" 2>&1
  ans=$(nhdec list | jq -r --arg id "ask-$ca" 'first(.[] | select(.id == $id) | .answer) // ""')
  [ "$ans" = 'Closed: the card no longer waits on this decision' ] \
    || fail "standalone run exited after $ca was shut within IDLE leaving ask-$ca open (answer='$ans'): $(nhdec list 2>&1) $(cat "$STUB/run.out")"
}
