#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the release limit on the pick (rellimit(), lib/pick.sh). While a release run is under way, or a red one
# waits on an open fix card (its record's fixes, relfixes(), lib/fulltest.sh), pick() takes only that release's fix
# issues and fix cards, their review follow-ups and a main-red fix card; once each fix has landed or closed, only a
# main-red fix card until the run starts again (restarted). `release-run stop` (relstopwaiting()) ends it.
# Each case calls pick() as the loop's turn does, under the records' lock, or the turn's pick itself (turnpick(): the
# same-file check, then the pick). The record's fixes are never written ahead: the pick reads them itself.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaselimit.sh"
# rlpick: one pick, as the loop's turn asks it, of the open issues of the stub; prints the number of the issue it took
# (0 for a card with no issue) and its card id, or nothing. A pick that fails fails the case. Its log lines are in $T/$CASE/run.out.
# RLPRE, when the case sets it: shell run first in the pick's shell (the loop's tunables, as IDLE).
rlpick() {
  fx_in "${RLPRE:-}"'cd "$R" && locked pick "" "" "$(jq -c "map(select(.state != \"CLOSED\"))" "$STUB/issues.json")"'
  [ "$RC" = 0 ] || fail "the pick failed (exit $RC): $(cat "$T/$CASE/run.out")"
  sed -n 's/^\(c[0-9]\{8\}T[0-9]\{6\}-[^ ]*\) \([0-9]*\) .*/\2 \1/p' "$T/$CASE/run.out"
}

# Bug: while a red release waited on its fix issue #21, the pick took the oldest queued issue (#5), and the next one
# (#31, a review follow-up of #41, a card of no release), so the fix waited behind the queue. Also when the record had
# no fixes yet (only `serve` read them, in a job beside the pick), and when the landed fix #20's record, which names its
# follow-up #30, had gone to the ended list. #30 and #31 are review follow-ups as followups() files them (the follow-up
# label, and a body that starts "Follow-up to #<n> (Conveyor card "): a limit that let in no issue with that label
# would leave #30 out. The pick takes #30 (a follow-up goes first), then #21, then nothing. `release-run stop` ends the
# wait and the limit: the next pick takes #31, then #5, and the log says why at each change.
t_rellimitissues() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(issue 31 2026-01-02 P1) <(rlfix 21 OPEN) <(issue 30 2026-11-19T12:00:00Z P1) <(rlfix 20 CLOSED))"
  mkdir -p "$ST/archive" && landed 20 '[30]' >> "$ST/archive/ended.jsonl"; landed 41 '[31]' >> "$ST/cards.jsonl"
  local got n out fu
  fx_in 'printf "%s\n" "$FOLLOWUP"'; fu=$(cat "$T/$CASE/run.out")
  jq -c --arg fu "$fu" 'map(if .number | IN(30, 31) then (if .number == 30 then 20 else 41 end) as $p
    | .labels += [{name: $fu}] | .body = "Follow-up to #\($p) (Conveyor card c0-\($p)). The last review of that card said NO-GO." else . end)' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "the fixture could not be made"
  rlrun .
  for n in 30 21 ''; do
    got=$(rlpick) || exit 1; [ "${got%% *}" = "$n" ] || fail "release 1.1.0 waits on fix #21: the pick took '${got%% *}', not '$n': $(cat "$T/$CASE/run.out")"
  done
  out=$(loop release-run stop 2>&1) && grep -q 'no longer waits on its fix cards' <<<"$out" && jq -e '.state == "failed" and (.waitStopped | type) == "string"' "$RUN" > /dev/null \
    || fail "release-run stop did not end the wait on the fix cards: $out: $(cat "$RUN")"
  got=$(rlpick) || exit 1; [ "${got%% *}" = 31 ] || fail "with release 1.1.0's wait stopped, the pick took '${got%% *}', not #31: $(cat "$T/$CASE/run.out")"
  grep -q 'the release limit is off: release-prep 1.1.0 failed, and its wait on its fix cards was stopped' "$T/$CASE/run.out" || fail "the log did not say why the limit is off: $(cat "$T/$CASE/run.out")"
  got=$(rlpick) || exit 1; [ "${got%% *}" = 5 ] || fail "with release 1.1.0's wait stopped, the pick took '${got%% *}', not #5: $(cat "$T/$CASE/run.out")"
}

# Bug: between the release-prep and the release of one `release-run`, the record says release-prep passed and ended,
# and release has not written its start, but the run still holds the release hold (relhold(), lib/push.sh): a free
# turn read the limit as off and took the queued #7. The hold is taken here as relhold() takes it. While it is held, the
# pick takes nothing and the log says why; once the run lets it go, the pick takes #7.
t_rellimitheld() {
  setup "[$(issue 7 2026-01-01)]"
  rlrun '.state = "passed"'
  local hold h got
  fx_in 'printf "%s\n" "$RELHOLD"'; hold=$(cat "$T/$CASE/run.out")
  { exec {h}>>"$hold"; } && flock -x "$h" || fail "the release hold $hold could not be taken"
  got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: a release run holds the release hold (release-prep 1.1.0 passed' "$T/$CASE/run.out" \
    || fail "with release-prep 1.1.0 passed and its release-run's hold held, the pick took '$got', or the log did not say why: $(cat "$T/$CASE/run.out")"
  exec {h}>&-
  got=$(rlpick) || exit 1; [ "${got%% *}" = 7 ] || fail "with the release hold let go, the pick did not take #7: $(cat "$T/$CASE/run.out")"
}

# Bug: the record's fixes (the last `relfixes record`) named #21 and #22 open; the owner then took the line
# `Release fix: 1.1.0` out of #21. #22 kept the limit on, and the record's old list still let #21 start first. The
# record is read within IDLE, so it is not read again: the pick takes #22, then nothing.
t_rellimitunfix() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 21 OPEN | jq -c '.body = "Fix it."') <(rlfix 22 OPEN))"
  rlrun ".fixes = [{issue: 21, state: \"open\"}, {issue: 22, state: \"open\"}] | .fixesRead = $(date +%s)"
  local got n RLPRE='IDLE=3600; '
  for n in 22 ''; do
    got=$(rlpick) || exit 1; [ "${got%% *}" = "$n" ] || fail "#21 no longer says Release fix: 1.1.0, and #22 does: the pick took '${got%% *}', not '$n': $(cat "$T/$CASE/run.out")"
  done
}

# Bug: the release's only open fix, #21, has a GitHub sub-issue, #22, with no `Release fix:` line of its own. upnext()
# never takes a parent, and the limit did not let its part in: the queue held, and nothing fixed the release. The pick
# takes #22, then nothing.
t_rellimitparts() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 21 OPEN | jq -c '.parts = [{number: 22}]') <(issue 22 2026-11-19T11:30:00Z P1 | jq -c '.umbrella = 21'))"
  rlrun .
  local got n
  for n in 22 ''; do
    got=$(rlpick) || exit 1; [ "${got%% *}" = "$n" ] || fail "release 1.1.0 waits on fix #21, whose sub-issue is #22: the pick took '${got%% *}', not '$n': $(cat "$T/$CASE/run.out")"
  done
}

# Bug: the same, for cards with no GitHub issue (rules.releaseissues false): a review follow-up of another card (the
# oldest queued card) was taken ahead of the release's open fix card, and so was an ordinary card (no follow-up label)
# whose Depends on: names the release's landed fix card. The pick takes the fix card, then the review follow-up of the
# release's landed fix card (its Depends on: names that card), then nothing: neither of those cards nor #5.
t_rellimitcards() {
  setup "[$(issue 5 2026-01-01 P1)]"
  local x1=c20261119T090000-p-0 y1=c20261119T100100-p-0 z=c20261119T100000-p-0 a=c20261119T110000-p-0 x2=c20261119T110100-p-0 b=c20261119T110200-p-0 o=c20261119T110300-p-0 fu got n
  fx_in 'printf "%s\n" "$FOLLOWUP"'; fu=$(cat "$T/$CASE/run.out")
  mkdir -p "$ST/testactions" && jq -n --arg x1 "$x1" --arg y1 "$y1" --arg z "$z" --arg a "$a" --arg x2 "$x2" --arg b "$b" --arg o "$o" --arg fu "$fu" \
    'def e($id; $t; $body; $l): {file: null, label: $t, labels: $l, parent: null, title: $t, body: $body, time: "2026-11-19T11:00:00Z", id: $id, card: null, held: false};
    {cards: [e($a; "follow-up of another card"; "Fix it.\nDepends on: \($z)"; [$fu]), e($o; "ordinary card"; "Do it.\nDepends on: \($y1)"; []),
      e($x2; "fix b"; "Fix b.\n\nRelease fix: 1.1.0"; []), e($b; "follow-up of fix a"; "Fix it.\nDepends on: \($y1)"; [$fu]),
      (e($x1; "fix a"; "Fix a.\n\nRelease fix: 1.1.0"; []) | .card = $y1)]}' > "$ST/testactions/cards.json" \
    || fail "the fixture could not be made"
  rlline 0 "$z" picked; rlline 0 "$z" landed; rlline 0 "$y1" picked; rlline 0 "$y1" landed
  rlrun .
  for n in "0 $x2" "0 $b" ''; do
    got=$(rlpick) || exit 1; [ "$got" = "$n" ] || fail "release 1.1.0 waits on fix card $x2: the pick took '$got', not '$n': $(cat "$T/$CASE/run.out")"
  done
}

# Bug: the same-file check judged the oldest queued issue, #5, found no clash and stopped; the release limit then dropped
# #5 and the pick started fix #21 unchecked beside #1's card on the belt. And when the check judged #21 and `release-run
# stop` ended the wait while the model answered, the pick read the limit again and started #5, never judged. The turn's
# pick (turnpick(), as run() runs it, cardrun() stubbed to say what it was given) judges #21; the stop comes in the
# model's answer, NONE; the turn starts nothing. The next turn judges #5, then starts it. #1's card in flight (a stand-in
# in mine) runs on, with no new step: runs() refuses a process freeze() stopped (p_stopped: kill -0 passes on one), proven below.
t_rellimitturn() {
  setup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 5 2026-01-02 P1) <(rlfix 21 OPEN))"
  rlline 1 c1-1 picked; rlrun .
  sleep 60 & local c1=$!; echo "$c1" > "$STUB/card1" # sleep: the stand-in process of #1's card in flight, which the turns must leave running; killed below
  export CONVEYOR_OVERLAP_CMD='p=$(cat); n=$(sed -n "/^# The queued issues$/{n;p;q}" <<<"$p" | grep -oE "^#[0-9]+"); echo "$n" >> "$STUB/judged"
    [ "$n" != "#21" ] || bash "'"$SRC"'/conveyor.sh" release-run stop >> "$STUB/stop.out" 2>&1; echo NONE'
  fx_in 'cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $2"; }; pushmid() { :; }; c1=$(cat "$STUB/card1"); s1=$(p_started "$c1"); mine[$c1]="c1-1 1"
    asking=1 urgent= red= building=1 cap=3 left=-1 pct= running=0 serve=1 pusher= started=0 ctl=$(ctl) issues=$(cat "$STUB/issues.json"); runs() { p_alive "$c1" "$s1" && ! p_stopped "$c1" && [ "${mine[$c1]:-}" = "c1-1 1" ]; }
    for t in 1 2; do waits="" picked=""; turnpick || :; wait; echo "turn $t: waits=$waits"; done; runs && echo "c1-1 runs"; freeze "$c1" > /dev/null; runs && echo "frozen c1-1 runs"'
  kill -KILL "$c1" 2>/dev/null; [ "$(tr '\n' ' ' < "$STUB/judged" 2>/dev/null)" = '#21 #5 ' ] && jq -e '(.waitStopped | type) == "string"' "$RUN" > /dev/null \
    || fail "with release 1.1.0 waiting on #21, #1 on the belt and the wait stopped during the check, the checks (exit $RC) judged '$(cat "$STUB/judged" 2>/dev/null)', not #21 then #5, or the stop failed: $(cat "$STUB/stop.out" "$T/$CASE/run.out")"
  [ "$(grep -E '^(started|turn) ' "$T/$CASE/run.out" | tr '\n' ' ')" = 'turn 1: waits=1 started 5 turn 2: waits= ' ] && [ -z "$(st 'select(.issue == 21) | .card')" ] \
    || fail "after the limit changed during the check of #21, the turn did not start nothing, then #5 once checked: $(cat "$T/$CASE/run.out")"
  grep -qx 'c1-1 runs' "$T/$CASE/run.out" && ! grep -q 'frozen c1-1 runs' "$T/$CASE/run.out" && [ "$(st 'select(.card == "c1-1") | .step' | tr '\n' ' ')" = 'picked ' ] \
    || fail "#1's card c1-1, in flight through both turns of the release limit, was stopped, dropped from the loop's own or given a step: $(st 'select(.card == "c1-1") | .step' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
}

# Bug: while release-prep ran, the pick took the queued #7. A main-red fix card is still taken; then nothing, and the
# log says the run is under way. So did the dry pick (`pick --dry`): it printed #7 while the pick took none. And once
# the suite passed, release-prep wrote its end before it made the coverage map (coverage: "running"), and the pick took
# #7 while the map was made. Once the release is out, the dry pick and the next pick take #7.
t_rellimitred() {
  setup "[$(issue 7 2026-01-01)]"
  local s got
  ( exec -a "bash conveyor.sh release-run 1.1.0" sleep 60 ) & FAKE=$! # sleep: the stand-in run under way, ended at the case's end
  rlrun '.ended = null | .state = "running" | .pid = '"$FAKE"
  s=$(git -C "$R" rev-parse HEAD)
  fx_in 'cd "$R" && mainred c1 "a.test: one" a.test '"$s"
  got=$(rlpick) || exit 1; [ "${got%% *}" = 0 ] && [ "$(st "select(.card == \"${got#* }\") | .title")" = "Main is red: a.test: one" ] \
    || fail "with release-prep 1.1.0 running, the main-red fix card was not picked: $(cat "$T/$CASE/run.out")"
  got=$(rlpick) || exit 1; [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 is under way' "$T/$CASE/run.out" \
    || fail "with release-prep 1.1.0 running, the pick took '$got', or the log did not say why: $(cat "$T/$CASE/run.out")"
  got=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1) && [ -z "$got" ] \
    || fail "with release-prep 1.1.0 running, the dry pick failed or printed '$got', not nothing"
  rlrun '.state = "passed" | .ended = "2026-11-19T11:00:00Z" | .coverage = "running" | .pid = '"$FAKE"
  got=$(rlpick) || exit 1; [ -z "$got" ] || fail "with release-prep 1.1.0 making its coverage map, the pick took '$got': $(cat "$T/$CASE/run.out")"
  rlrun '.step = "release" | .state = "passed" | .ended = "2026-11-19T11:00:00Z" | .pid = '"$FAKE"
  got=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1) && [ "$got" = 7 ] || fail "with release 1.1.0 out, the dry pick printed '$got', not 7"
  got=$(rlpick) || exit 1; kill "$FAKE" 2>/dev/null
  [ "${got%% *}" = 7 ] || fail "with release 1.1.0 out, the pick did not take #7: $(cat "$T/$CASE/run.out")"
}

# Bug: after release-prep 1.1.0 failed with no open fix, someone outside the project filed #21 with the line
# `Release fix: 1.1.0`. adopted() holds it until the owner releases it, but the release limit still counted it as an
# open fix: the limit let in only #21, which cannot start, so the queue stopped until `release-run stop`. The dry pick
# (its hold read, never saved) and the pick both take #5, and the log says the limit is off.
t_rellimitoutsider() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 21 OPEN | jq -c '.authorAssociation = "NONE"'))"
  rlrun .
  local got
  got=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1) && [ "$got" = 5 ] \
    || fail "with only an outsider's held #21 saying Release fix: 1.1.0, the dry pick of $STUB/issues.json printed '$got', not 5"
  got=$(rlpick) || exit 1
  [ "${got%% *}" = 5 ] && grep -q 'the release limit is off: release-prep 1.1.0 failed;' "$T/$CASE/run.out" \
    || fail "with only an outsider's held #21 saying Release fix: 1.1.0, the pick took '${got%% *}', not #5, or the log did not say the limit is off: $(cat "$T/$CASE/run.out")"
}

# Bug: a release record that does not read held the queue. The pick takes #5, and the log says the limit is off and why.
t_rellimitunread() {
  setup "[$(issue 5 2026-01-01 P1)]"
  mkdir -p "$T/$CASE/cards/release" && echo 'not json' > "$T/$CASE/cards/release/run.json"
  local got; got=$(rlpick) || exit 1
  [ "${got%% *}" = 5 ] && grep -q 'the release limit is off: the release record .* could not be read' "$T/$CASE/run.out" \
    || fail "with a release record that does not read, the pick did not take #5, or the log did not say why: $(cat "$T/$CASE/run.out")"
}

# Bug: the loop's background read (relfixes()) had just written no fixes for the red release (fixesRead, within the
# loop's IDLE seconds), so a fix card (`conveyor.sh card --release`) and a fix issue filed after that read left the limit
# off until the next read: the pick took the older card of no release, then #5. The pick reads them now: it takes the
# fix card, then #21, then nothing.
t_rellimitfresh() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 21 OPEN))"
  rlcards 'c20261119T100000-p-0|another card|Do it.||2026-11-19T09:30:00Z' 'c20261119T110000-p-0|fix a|Fix a.\n\nRelease fix: 1.1.0||2026-11-19T11:00:00Z'
  rlrun ".fixes = [] | .fixesRead = $(date +%s)"
  local got n RLPRE='IDLE=3600; '
  for n in '0 c20261119T110000-p-0' 21 ''; do
    got=$(rlpick) || exit 1; [ "$(if [ "${n%% *}" = 0 ]; then echo "$got"; else echo "${got%% *}"; fi)" = "$n" ] \
      || fail "release 1.1.0's fixes were read with none open just before fix card c20261119T110000-p-0 and #21 were filed: the pick took '$got', not '$n': $(cat "$T/$CASE/run.out")"
  done
}

# Bug: the landing of the release's only fix card (no GitHub issue) had gone to the ended list, so the fix list read it
# as open again: the limit held #5 for ever, as the pick never took the landed card again. The record's fixes say the
# card landed, and the pick takes nothing, as the release waits to run again (issue 1846).
t_rellimitarchived() {
  setup "[$(issue 5 2026-01-01 P1)]"
  rlcards 'c20261119T110000-p-0|fix a|Release fix: 1.1.0|c20261119T110100-p-0|2026-11-19T11:00:00Z'
  mkdir -p "$ST/archive" && jq -cn '{card: "c20261119T110100-p-0", issue: 0, step: "landed", time: "2026-11-19T12:00:00Z", tokens: {claude: 0, codex: 0},
    result: "ok", sha: "abc", reason: "", product: false}' >> "$ST/archive/ended.jsonl"
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    && jq -e '.fixes == [{issue: null, card: "c20261119T110000-p-0", ids: ["c20261119T110000-p-0", "c20261119T110100-p-0"], state: "landed"}]' "$RUN" > /dev/null \
    || fail "with release 1.1.0's only fix card landed and its lines in the ended list, the pick took '$got', or the limit did not read it landed, or the fixes are wrong: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug (issue 1846): once the last fix of red release-prep 1.1.0 (#20) had landed, the limit went off before relfixes()
# started the run again, and the next pick took the queued #5 while the release still had to run its suite. The pick
# takes nothing and the log says the release waits to run again; once the record says restarted, the pick takes #5.
t_rellimitwait() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 20 CLOSED))"
  landed 20 >> "$ST/cards.jsonl"
  rlrun .
  local got
  got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards; pick takes only a main-red fix card' "$T/$CASE/run.out" \
    && jq -e '.fixes == [{issue: 20, state: "landed"}]' "$RUN" > /dev/null \
    || fail "with release 1.1.0's only fix #20 landed and no new run, the pick took '$got', or the log did not say why: $(cat "$RUN" "$T/$CASE/run.out")"
  jq '.restarted = "2026-11-19T13:00:00Z"' "$RUN" > "$RUN.new" && mv "$RUN.new" "$RUN" || fail "the record could not be marked restarted"
  got=$(rlpick) || exit 1; [ "${got%% *}" = 5 ] || fail "with release 1.1.0 restarted, the pick did not take #5: $(cat "$T/$CASE/run.out")"
}

# Bug (issue 1846): the last fix of red release-prep 1.1.0 (#20, built by a card) closed with no landing, and the limit
# went off, so the queue started while the release still waited. The pick takes nothing, and the fixes say #20 closed.
t_rellimitclosed() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 20 CLOSED))"
  rlline 20 c20261119T113000-p-20 picked; rlline 20 c20261119T113000-p-20 closed
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    && jq -e '.fixes == [{issue: 20, state: "closed"}]' "$RUN" > /dev/null \
    || fail "with release 1.1.0's only fix #20 closed with no landing and no new run, the pick took '$got', or the log did not say why: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: an outsider's issue #22 that says `Release fix: 1.1.0` closed before adopted() could hold it, so it reached the
# record's fixes, and the wait to run again held the whole queue with no fix of the owner's. No card built #22: the
# limit stays off, and the pick takes #5. (Its own name: under t_rellimitoutsider's, it hid the case of the open #21.)
t_rellimitoutclosed() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 22 CLOSED | jq -c '.authorAssociation = "NONE"'))"
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ "${got%% *}" = 5 ] && jq -e '.fixes == [{issue: 22, state: "closed"}]' "$RUN" > /dev/null \
    || fail "with an outsider's closed #22 the only fix of release 1.1.0, the pick took '$got', not #5: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: the owner's fix #20 of red release-prep 1.1.0 closed before any card took it, so no card record named it, and
# the limit went off: the pick took #5 while the closed fix still kept the run from starting again. The record's
# fixesOwn lists #20 (read through GraphQL, relissue(): gh issue list has no authorAssociation, and the stub refuses it as gh
# does), not the outsider's closed #22, and the pick takes nothing.
t_rellimitownclosed() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 20 CLOSED) <(rlfix 22 CLOSED | jq -c '.authorAssociation = "NONE"'))"
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    && jq -e '.fixes == [{issue: 20, state: "closed"}, {issue: 22, state: "closed"}] and .fixesOwn == [20]' "$RUN" > /dev/null \
    || fail "with the owner's #20 and an outsider's #22 the fixes of release 1.1.0, both closed before a card took them, the pick took '$got', or the record is wrong: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: the last read of the record's fixes found none (fixesRead now, so the pick does not read them again within
# IDLE). The owner then opened fix #20: a pick saw it open and the limit went on, but no slot took it. The owner closed
# it before the next read, so neither the open issues nor the record's fixes had it, and the next pick took #5. That
# pick, seeing the limit go off just after it was on, reads the fixes again: they say #20 closed and the owner's, and
# the pick takes nothing. The first call is rellimit() itself, as the pick calls it, so no card starts #20.
t_rellimitownbetween() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 20 OPEN))"
  rlrun '.fixes = [] | .fixesOwn = [] | .fixesRead = (now | floor)'
  fx_in 'IDLE=100000; cd "$R" && rellimit "$(jq -c "map(select(.state != \"CLOSED\"))" "$STUB/issues.json")"'
  [ "$RC" = 0 ] && grep -q 'the release limit is on: release-prep 1.1.0 waits on its fix cards' "$T/$CASE/run.out" \
    || fail "with the owner's #20 open, the release limit did not go on (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -c 'map(if .number == 20 then .state = "CLOSED" else . end)' "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json" \
    || fail "the fixture could not be changed"
  local got; RLPRE='IDLE=100000; '
  got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    && jq -e '.fixes == [{issue: 20, state: "closed"}] and .fixesOwn == [20]' "$RUN" > /dev/null \
    || fail "with the owner's #20 closed between two reads of release 1.1.0's fixes, the pick took '$got', or the record is wrong: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: `run` read the record's fixes in the background (no pick ran) while the owner's #20 was open and every slot was
# full, so the record listed #20 open and fixesOwn empty, and no pick wrote that the limit was on. The owner closed #20
# before the next read, and the next pick, once a slot freed, took #5. The record's open #20 is no longer open, so the
# pick reads the fixes again: they say #20 closed and the owner's, and the pick takes nothing.
t_rellimitownrecorded() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 20 CLOSED))"
  rlrun '.fixes = [{issue: 20, state: "open"}] | .fixesOwn = [] | .fixesRead = (now | floor)'
  local got; RLPRE='IDLE=100000; '
  got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    && jq -e '.fixes == [{issue: 20, state: "closed"}] and .fixesOwn == [20]' "$RUN" > /dev/null \
    || fail "with the owner's #20 recorded open by a background read and closed before the next, the pick took '$got', or the record is wrong: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: the release limit read any fixesOwn as a list, so a record with another shape there could turn the wait on or
# off by chance. A fixesOwn that is not a list of issue numbers stops the pick, and the log names it.
t_rellimitownbad() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 20 CLOSED))"
  rlrun '.fixes = [{issue: 20, state: "closed"}] | .fixesOwn = ["20"] | .fixesRead = (now | floor)'
  fx_in 'IDLE=100000; cd "$R" && locked pick "" "" "$(jq -c "map(select(.state != \"CLOSED\"))" "$STUB/issues.json")"'
  [ "$RC" != 0 ] && grep -q 'fixesOwn is not a list of issue numbers' "$T/$CASE/run.out" && ! grep -q '^c[0-9]\{8\}T' "$T/$CASE/run.out" \
    || fail "with fixesOwn [\"20\"] in the record of release 1.1.0, the pick did not stop (exit $RC) or the log did not say why: $(cat "$T/$CASE/run.out")"
}

# Bug: after red release-prep 1.1.0 with no fix, the owner released an outsider's #23 ("Fix it.") for other work, and a
# card of it closed with no landing. The author then added `Release fix: 1.1.0` to the closed issue: the read took it
# as a closed fix the loop built, and the wait to run again held the queue until `release-run stop`. The text the owner
# said yes to has no such line: #23 is no fix, and the pick takes #5. #24, released with the line in it, still counts.
t_rellimitedited() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 23 CLOSED | jq -c '.authorAssociation = "NONE"'))"
  rlyes 23 'Fix it.'; rlline 23 c20261119T113000-p-23 picked; rlline 23 c20261119T113000-p-23 closed
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ "${got%% *}" = 5 ] && jq -e '.fixes == []' "$RUN" > /dev/null \
    || fail "with the owner's yes to #23 as 'Fix it.' and its closed body now saying Release fix: 1.1.0 ($(cat "$STUB/issues.json")), the pick took '$got', not #5: $(cat "$RUN" "$T/$CASE/run.out")"
  jq -c '. + [.[1] | .number = 24]' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json" || fail "the fixture could not be made"
  rlyes 24 $'Fix it.\n\nRelease fix: 1.1.0'; rlline 24 c20261119T113100-p-24 picked; rlline 24 c20261119T113100-p-24 closed
  rlrun .; got=$(rlpick) || exit 1
  [ -z "$got" ] && jq -e '.fixes == [{issue: 24, state: "closed"}]' "$RUN" > /dev/null \
    || fail "with the owner's yes to #24 as it says Release fix: 1.1.0 and a card of it closed, the pick took '$got', not nothing: $(cat "$RUN" "$T/$CASE/run.out")"
}

# relfixtexts() on odd input. Bug it catches: a reader that judged a changed issue by its body now, not the text of the yes,
# kept one whose text of the yes is not known, dropped the owner's own released with the time alone, or took a shape
# it does not know. No issues give none. Of #23 (changed since its yes, its text then kept), #24 (as it was), #25 and
# #5 (the owner's, the time alone; #5 with no authorAssociation, asked of GitHub), #27 (an outsider's, the time alone),
# #28 (changed, its text then not kept), #30 (never released, no authorAssociation), and a sum for #26 (no longer
# listed), it keeps #23 with its text then, #24, #25, #5 and #30, asking GitHub of #5 alone. An object, the text of no json, and an issue whose opener GitHub does not give (#29) fail.
t_relfixtexts() {
  setup "[$(issue 5 2026-01-01 P1)]"
  rlyes 23 'old'; rlyes 24 'body of 24'; rlyes 26 'body of 26'; rlyes 28 'old 28'; rm -f "$ST/released-bodies/28.md"
  local n; for n in 5 25 27 29; do rlyes "$n" ''; done
  local is; is=$(jq -cs '.[:5] + [.[5] | .authorAssociation = "NONE"] + [.[6] | del(.authorAssociation)]' <(issue 23 2026-11-19T11:00:00Z) <(issue 24 2026-11-19T11:00:00Z) \
    <(issue 25 2026-11-19T11:00:00Z) <(issue 5 2026-01-01 | jq -c 'del(.authorAssociation)') <(issue 28 2026-11-19T11:00:00Z) <(issue 27 2026-11-19T11:00:00Z) <(issue 30 2026-11-19T11:00:00Z))
  fx_in 'relfixtexts "[]"'; [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[]' ] || fail "relfixtexts '[]' (exit $RC) printed: $(cat "$T/$CASE/run.out")"
  fx_in "relfixtexts '$is' | jq -c 'map([.number, .body])'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[23,"old"],[24,"body of 24"],[25,"body of 25"],[5,"body of 5"],[30,"body of 30"]]' ] \
    && grep -q 'issues/5$' "$STUB/issue-asked" && [ "$(wc -l < "$STUB/issue-asked")" = 1 ] \
    || fail "relfixtexts '$is' (exit $RC) printed: $(cat "$T/$CASE/run.out"), not #23 as 'old', #24, #25, #5 and #30, or asked GitHub of other than #5: $(cat "$STUB/issue-asked" 2>&1)"
  local bad; for bad in '{"number": 24}' 'not json' '[{"number": 29, "body": "x"}]'; do
    fx_in "relfixtexts '$bad'"; [ "$RC" != 0 ] || fail "relfixtexts '$bad' did not fail: $(cat "$T/$CASE/run.out")"
  done
}

# Bug (E1): the owner released an outsider's #23 when it was already closed (or with an older engine), so its entry is
# the time alone. A card of it had closed with no landing; the author then added `Release fix: 1.1.0`, and the read
# kept #23 as a released issue with no sum (taken for the owner's), so the wait to run again held the queue. GitHub
# says an outsider opened #23 (gh issue list gives no authorAssociation): it is no fix, and the pick takes #5.
t_rellimityestime() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 23 CLOSED | jq -c '.authorAssociation = "NONE"'))"
  rlyes 23 ''; rlline 23 c20261119T113000-p-23 picked; rlline 23 c20261119T113000-p-23 closed
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ "${got%% *}" = 5 ] && jq -e '.fixes == []' "$RUN" > /dev/null && grep -q 'issues/23$' "$STUB/issue-asked" \
    || fail "with an outsider's closed #23 released with the time alone and its body now saying Release fix: 1.1.0, the pick took '$got', not #5, or GitHub was not asked who opened it: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug (E2): the owner released an outsider's #24 with `Release fix: 1.1.0` in it; after its card started, the author
# fixed a typo and kept the line. The card landed, but the read dropped #24 for its body's new sum, and once #24 closed
# the pick removed its kept text: the release never ran again by itself. The text of the yes is kept, and #24 is read
# landed on each pick: the pick takes nothing, as the release waits to run again.
t_rellimityestypo() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 24 CLOSED | jq -c '.authorAssociation = "NONE" | .body = "Fix it, now.\n\nRelease fix: 1.1.0"'))"
  rlyes 24 $'Fix it.\n\nRelease fix: 1.1.0'; rlline 24 c20261119T113000-p-24 picked; rlline 24 c20261119T113000-p-24 landed
  rlrun .
  local got i; for i in 1 2; do
    got=$(rlpick) || exit 1
    [ -z "$got" ] && jq -e '.fixes == [{issue: 24, state: "landed"}]' "$RUN" > /dev/null && [ -f "$ST/released-bodies/24.md" ] \
      || fail "pick $i: with the owner's yes to #24 saying Release fix: 1.1.0, a typo fixed since and its card landed, the pick took '$got', or #24 is not a landed fix, or its kept text is gone: $(cat "$RUN" "$T/$CASE/run.out")"
  done
}

# Bug (E3): the owner released an outsider's #24 with `Release fix: 1.1.0` in it; after its card started, the author
# took the line out. The card landed, but GitHub's search for the line (it reads the body now) left #24 out, so the
# red release had no fix and never ran again by itself. #24 is read from its kept text: a landed fix, and the pick
# takes nothing, as the release waits to run again.
t_rellimityesgone() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 24 CLOSED | jq -c '.authorAssociation = "NONE" | .body = "Fix it, now."'))"
  rlyes 24 $'Fix it.\n\nRelease fix: 1.1.0'; rlline 24 c20261119T113000-p-24 picked; rlline 24 c20261119T113000-p-24 landed
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && jq -e '.fixes == [{issue: 24, state: "landed"}]' "$RUN" > /dev/null && grep -q 'issues/24$' "$STUB/issue-asked" \
    || fail "with the owner's yes to #24 saying Release fix: 1.1.0, the line taken out since and its card landed, the pick took '$got', or #24 is not a landed fix: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: the owner released two outsider fixes of 1.1.0, #24 and #25. Before #25 got a card, its author took the line
# out: the pick held #25 again (edited()), but relkept() still read it from its kept text, so the read found an open fix
# no card could close while #24 landed, and the release never ran again by itself. #25 is no fix: the only fix is the
# landed #24, the pick takes nothing (the release waits to run again), and #25 stays held, not asked of GitHub.
t_rellimityesheld() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 24 CLOSED | jq -c '.authorAssociation = "NONE"') <(rlfix 25 OPEN | jq -c '.authorAssociation = "NONE" | .body = "Fix it."'))"
  rlyes 24 $'Fix it.\n\nRelease fix: 1.1.0'; rlyes 25 $'Fix it.\n\nRelease fix: 1.1.0'
  rlline 24 c20261119T113000-p-24 picked; rlline 24 c20261119T113000-p-24 landed
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && jq -e '.fixes == [{issue: 24, state: "landed"}]' "$RUN" > /dev/null && jq -e '.held | index(25)' "$ST/control.json" > /dev/null \
    && ! grep -q 'issues/25$' "$STUB/issue-asked" 2>/dev/null \
    || fail "with #24 a landed fix and #25 held again after its Release fix: 1.1.0 line was taken out, the pick took '$got', or the fixes are not only the landed #24, or #25 is not held or was asked of GitHub: $(cat "$RUN" "$ST/control.json" "$T/$CASE/run.out")"
}

# Bug (E1): as above, but #25's body now has the words inside other text ("This is not a Release fix: 1.1.0"), so
# GitHub's search still finds it, and relfixtexts() gave it back the text of the yes: an open fix no card could close.
# The line is gone, so #25 is no fix: the only fix is the landed #24, and the pick takes nothing.
t_rellimityesheldfound() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 24 CLOSED | jq -c '.authorAssociation = "NONE"') <(rlfix 25 OPEN | jq -c '.authorAssociation = "NONE" | .body = "This is not a Release fix: 1.1.0"'))"
  rlyes 24 $'Fix it.\n\nRelease fix: 1.1.0'; rlyes 25 $'Fix it.\n\nRelease fix: 1.1.0'
  rlline 24 c20261119T113000-p-24 picked; rlline 24 c20261119T113000-p-24 landed
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && jq -e '.fixes == [{issue: 24, state: "landed"}]' "$RUN" > /dev/null && jq -e '.held | index(25)' "$ST/control.json" > /dev/null \
    || fail "with #24 a landed fix and #25 held again, its body now 'This is not a Release fix: 1.1.0', the pick took '$got', or the fixes are not only the landed #24, or #25 is not held: $(cat "$RUN" "$ST/control.json" "$T/$CASE/run.out")"
}

# relkept() on odd input. Bug it catches: a reader that asked GitHub of an issue the search already found, of one
# released before the run ended (no fix), or of one whose kept text has no such line, or that added only one of two.
# Of #31 and #32 (released after the run ended, the line in their kept text, not found), #33 (kept text with no line),
# #34 (released before the end) and #35 (found already), it adds #31 and #32 as GitHub gives them, and asks of no
# other. No issues found give #31, #32 and #35; issues that are not json, and a kept fix GitHub cannot give (#36), fail.
t_relkept() {
  local n; setup "$(for n in 31 32 33 34 35; do rlfix "$n" CLOSED; done | jq -cs 'map(.body = "now")')"
  for n in 31 32 34 35; do rlyes "$n" $'Fix it.\n\nRelease fix: 1.1.0'; done; rlyes 33 'Fix it.'
  jq -c '.released["34"].at = "2026-11-19T09:30:00Z"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
  local found; found=$(jq -c '[.[] | select(.number == 35)]' "$STUB/issues.json")
  fx_in "relkept 1.1.0 2026-11-19T10:00:00Z '$found' | jq -c 'map([.number, .state, .body, .authorAssociation])'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[35,"CLOSED","now","OWNER"],[31,"CLOSED","now","OWNER"],[32,"CLOSED","now","OWNER"]]' ] \
    && [ "$(sed 's/.*issues\///' "$STUB/issue-asked" | sort | tr '\n' ' ')" = '31 32 ' ] \
    || fail "relkept 1.1.0 (exit $RC) of $found printed: $(cat "$T/$CASE/run.out"), not #35, #31 and #32, or asked GitHub of other than #31 and #32: $(cat "$STUB/issue-asked" 2>&1)"
  fx_in "relkept 1.1.0 2026-11-19T10:00:00Z '[]' | jq -c 'map(.number)'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[31,32,35]' ] || fail "relkept 1.1.0 (exit $RC) of [] printed: $(cat "$T/$CASE/run.out"), not [31,32,35]"
  fx_in "relkept 1.1.0 2026-11-19T10:00:00Z 'not json'"; [ "$RC" != 0 ] || fail "relkept 1.1.0 of 'not json' did not fail: $(cat "$T/$CASE/run.out")"
  rlyes 36 $'Fix it.\n\nRelease fix: 1.1.0'
  fx_in "relkept 1.1.0 2026-11-19T10:00:00Z '[]'"; [ "$RC" != 0 ] && grep -q '#36, released with the line Release fix: 1.1.0, cannot be read' "$T/$CASE/run.out" \
    || fail "relkept 1.1.0 (exit $RC) with #36 kept and not on GitHub did not fail and say so: $(cat "$T/$CASE/run.out")"
  # Bug (E5): a kept fix deleted on GitHub (NOT_FOUND) failed the read on every pass. #31 and #36 deleted: one the last
  # read's fixes name is a closed fix with its kept text and its release time; one they do not name, or with no
  # fixes given, is left out; fixes that are not a list of objects fail.
  printf '31\n36\n' > "$STUB/deleted"
  local fx want=$'[[31,"CLOSED","Fix it.\\n\\nRelease fix: 1.1.0","2026-11-19T10:30:00Z"],32,35,[36,"CLOSED","Fix it.\\n\\nRelease fix: 1.1.0","2026-11-19T10:30:00Z"]]'
  fx='[{"issue":31,"state":"landed"},{"issue":36,"state":"closed"}]'
  fx_in "relkept 1.1.0 2026-11-19T10:00:00Z '[]' '$fx' | jq -c 'map(if .number | IN(31, 36) then [.number, .state, .body, .createdAt] else .number end)'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] || fail "relkept 1.1.0 (exit $RC) with #31 and #36 deleted and $fx printed: $(cat "$T/$CASE/run.out"), not $want"
  for fx in '[{"issue":32,"state":"closed"}]' ''; do
    fx_in "relkept 1.1.0 2026-11-19T10:00:00Z '[]' '$fx' | jq -c 'map(.number)'"
    [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '[32,35]' ] && grep -q '#31, released with the line Release fix: 1.1.0, was deleted on GitHub before a read found it a fix' "$T/$CASE/run.out" || fail "relkept 1.1.0 (exit $RC) with #31 and #36 deleted and fixes '$fx' printed: $(cat "$T/$CASE/run.out"), not [32,35]"
  done
  for fx in '{"issue":31}' '[31]'; do
    fx_in "relkept 1.1.0 2026-11-19T10:00:00Z '[]' '$fx'"; [ "$RC" != 0 ] && grep -q 'is not a list of fixes' "$T/$CASE/run.out" \
      || fail "relkept 1.1.0 (exit $RC) with #31 deleted and fixes '$fx' did not fail and say so: $(cat "$T/$CASE/run.out")"
  done
}

# Bug (E5): the owner released an outsider's #24 with `Release fix: 1.1.0` in it; its card landed, and a read of the
# fixes found it landed. The author then deleted #24 on GitHub: the search left it out, its kept text made the read ask
# GitHub of it, GitHub said it was deleted, and each read failed, so the pick took nothing and the release never ran
# again by itself. #24 stays a landed fix: the pick takes nothing (the release waits to run again), and does not fail.
t_rellimityesdeleted() {
  setup "[$(issue 5 2026-01-01 P1)]"
  rlyes 24 $'Fix it.\n\nRelease fix: 1.1.0'; rlline 24 c20261119T113000-p-24 picked; rlline 24 c20261119T113000-p-24 landed
  echo 24 > "$STUB/deleted"; rlrun '.fixes = [{issue: 24, state: "landed"}] | .fixesRead = 0'
  local got; got=$(rlpick) || exit 1
  [ -z "$got" ] && jq -e '.fixes == [{issue: 24, state: "landed"}] and .fixesRead > 0' "$RUN" > /dev/null && grep -q 'issues/24$' "$STUB/issue-asked" \
    || fail "with #24 a landed fix of the last read and deleted on GitHub since, the pick took '$got', or the read did not keep #24 a landed fix: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug (E4): relfixtexts() put each text of the yes it read back into one jq argument, and three of 50 KiB (shortened since)
# were over Linux's 128 KiB for one argument: jq could not start, so the pick and the release's restart failed.
# Each of the three comes back whole, with the text of the yes.
t_relfixtextslong() {
  local n; setup "$(for n in 41 42 43; do issue "$n" 2026-11-19T11:00:00Z; done | jq -cs 'map(.body = "short" | .authorAssociation = "NONE")')"
  local long; long=$(printf 'x%.0s' $(seq 51200))
  for n in 41 42 43; do rlyes "$n" "$long $n"; done
  fx_in "relfixtexts \"\$(cat \"\$STUB/issues.json\")\" | jq -c 'map([.number, (.body | length)])'"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[[41,51203],[42,51203],[43,51203]]' ] \
    || fail "relfixtexts of #41, #42 and #43, each shortened since a yes to 50 KiB, (exit $RC) printed: $(head -c 600 "$T/$CASE/run.out")"
}

# Bug: the same edit on an open #23 a card is building: the limit read it as an open fix, and let in only #23 and its
# follow-ups, so the queue stopped behind it. It is no fix: the limit stays off, and the pick takes #5.
t_rellimiteditopen() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 23 OPEN | jq -c '.authorAssociation = "NONE"'))"
  rlyes 23 'Fix it.'; rlline 23 c20261119T113000-p-23 picked
  rlrun .
  local got; got=$(rlpick) || exit 1
  [ "${got%% *}" = 5 ] && grep -q 'the release limit is off: release-prep 1.1.0 failed;' "$T/$CASE/run.out" \
    || fail "with the owner's yes to the open #23 as 'Fix it.' and its body now saying Release fix: 1.1.0 ($(cat "$STUB/issues.json")), the pick took '$got', not #5: $(cat "$RUN" "$T/$CASE/run.out")"
}

# Bug: `release-run stop` refused a red release whose fix #21 was filed but not yet read into its record: "no release
# run is under way". The stop ends the wait, and the pick takes #5.
t_rellimitstop() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 21 OPEN))"
  rlrun .
  local out got
  out=$(loop release-run stop 2>&1) && jq -e '.state == "failed" and (.waitStopped | type) == "string" and (.fixes == null)' "$RUN" > /dev/null \
    || fail "release-run stop did not stop red release 1.1.0 before its fixes were read: $out: $(cat "$RUN")"
  got=$(rlpick) || exit 1; [ "${got%% *}" = 5 ] || fail "with release 1.1.0 stopped, the pick did not take #5: $(cat "$T/$CASE/run.out")"
}

# Bug (#1711): while release 1.1.0 waited on its fix #21, the pick left #5 alone, but the snapshot listed #5 as queued
# with no reason, so the Board, /units and `foreman status` did not say why it was not built. The snapshot gives #5
# release "1.1.0" in order and next (#21, the release's own fix, none), and `foreman status` says it waits for the
# release. Once `release-run stop` ends the wait, no issue has release, and the status no longer says so. A card with no
# GitHub issue that is not the release's gets release too (queue.cards): the Rules tab's lanes leave it out of the queue
# while the pick does (#1839).
t_rellimitsnap() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(rlfix 21 OPEN))"
  mkdir -p "$ST/testactions" && jq -n '{cards: [{file: null, label: "Card", labels: [], parent: null, title: "ordinary card", body: "Do it.", time: "2026-11-19T11:00:00Z",
    id: "c20261119T110300-p-0", card: null, held: false}]}' > "$ST/testactions/cards.json" || fail "the card fixture could not be written"
  rlrun .
  local snap=$T/$CASE/snap.json got out state
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  for state in waiting stopped; do
    if [ "$state" = stopped ]; then out=$(loop release-run stop 2>&1) || fail "release-run stop failed: $out"; fi
    loop snapshot --fresh > "$snap" || fail "the snapshot failed with release 1.1.0 $state"
    got=$(jq -c '[.queue.order, .queue.next] | map(map([.issue, .release]) | sort)' "$snap")
    [ "$(jq -c '.queue.cards | map([.title, .release])' "$snap")" = "$([ "$state" = waiting ] && echo '[["ordinary card","1.1.0"]]' || echo '[["ordinary card",null]]')" ] \
      || fail "release 1.1.0 $state: the card with no GitHub issue that is not the release's: $(jq -c '.queue.cards' "$snap")"
    out=$(XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $snap" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1)
    if [ "$state" = waiting ]; then
      [ "$got" = '[[[5,"1.1.0"],[21,null]],[[5,"1.1.0"],[21,null]]]' ] || fail "release 1.1.0 waits on fix #21: the snapshot's queue (order, next) does not say #5 alone waits for it: $got"
      grep -qxF 'waits for release 1.1.0: #5' <<<"$out" || fail "release 1.1.0 waits on fix #21: foreman status (watch-conveyor.sh --status on the snapshot) does not say #5 waits for it: $out"
    else
      [ "$got" = '[[[5,null],[21,null]],[[5,null],[21,null]]]' ] || fail "release 1.1.0's wait stopped: the snapshot's queue (order, next) still says an issue waits for it: $got"
      ! grep -qF 'waits for release' <<<"$out" || fail "release 1.1.0's wait stopped: foreman status (watch-conveyor.sh --status on the snapshot) still says an issue waits for it: $out"
    fi
  done
}

# Bug (issue 1868): the process of release-prep 1.1.0 was killed with the loop that ran it, and its record kept
# state running and no end for a pid that was gone, for good: the Board and status read a run no process ran, and no
# reason said what became of it. The pick, which finds the run gone, writes it ended (stopped), with why, and takes #7.
t_rellimitgone() {
  setup "[$(issue 7 2026-01-01)]"
  local dead got
  true & dead=$!; wait "$dead"
  rlrun '.ended = null | .state = "running" | .counts = {done: 3} | .pid = '"$dead"
  got=$(rlpick) || exit 1; [ "${got%% *}" = 7 ] || fail "with the run's process $dead gone, the pick did not take #7: $(cat "$T/$CASE/run.out")"
  jq -e '.state == "stopped" and (.ended | type) == "string" and .done == 3 and .counts == null
    and (.reasons | index("its process ended before it wrote its end: the run was lost, and must start again") != null)' "$RUN" > /dev/null \
    || fail "the record of release-prep 1.1.0, whose process $dead is gone, was not written ended (stopped) with its reason and counts: $(cat "$RUN")"
}
# Bug (review of the slice that keeps the suite's state while the map runs): a run that wrote its end (refused: its
# status could not be posted) before the map and was killed with the map's mark on lost the mark alone in the pick, and
# its record read passed for good. The pick makes the state the one the end held.
t_rellimitgonemap() {
  setup "[$(issue 7 2026-01-01)]"
  local dead
  true & dead=$!; wait "$dead"
  rlrun '.state = "passed" | .endState = "refused" | .coverage = "running" | .pid = '"$dead"
  rlpick > /dev/null || exit 1
  jq -e '.state == "refused" and has("coverage") == false and has("endState") == false' "$RUN" > /dev/null \
    || fail "the pick took the map's mark off the record of pid $dead and did not make its state the end's refused: $(cat "$RUN")"
}
# Bug the guard of relgone() catches: a record whose pid is gone while a process holds the release lock is a run that
# is starting (release-run took the lock, and its release-prep has not written its own record yet): writing it ended
# would be written over that run's start. With the lock held, the pick leaves the record as it is.
t_rellimitgonelocked() {
  setup "[$(issue 7 2026-01-01)]"
  local dead lk
  true & dead=$!; wait "$dead"
  rlrun '.ended = null | .state = "running" | .pid = '"$dead"
  { exec {lk}>>"${RUN%/*}/lock"; } && flock -n "$lk" || fail "the release lock could not be taken"
  rlpick > /dev/null || exit 1
  exec {lk}>&-
  jq -e '.state == "running" and .ended == null' "$RUN" > /dev/null \
    || fail "with the release lock held, the pick wrote the record of pid $dead ended: $(cat "$RUN")"
}

# Bug (#3685): after every fix card of failed release-prep 1.1.0 landed (#20 closed on GitHub and TACARDS fix x1/y1),
# rellimit() and the snapshot skipped grow and entered "wait", blocking open unheld review follow-ups (#30 of #20 and
# TACARDS follow-up b of y1) and marking them release: "1.1.0". Unheld follow-ups b and #30 are unmarked in the
# snapshot and picked (while control pause still holds them and unrelated #5, #31, a, o stay held); once b lands and
# #30 blocks, held follow-ups #32 and b2 do not prevent the transition to "wait".
t_rellimitlandedfu() {
  local RLFU_B='' got cb c30 snap=$T/$CASE/snap.json
  rlfufix
  fx_in 'cd "$R" && relfixes record'; [ "$RC" = 0 ] || fail "relfixes record failed: $(cat "$T/$CASE/run.out")"
  loop snapshot --fresh > "$snap" || fail "snapshot failed"
  [ "$(jq -c '.queue.order | map([.issue, .release]) | sort' "$snap")" = '[[5,"1.1.0"],[30,null],[31,"1.1.0"]]' ] \
    && [ "$(jq -c '.queue.cards | map([.title, .release]) | sort' "$snap")" = '[["follow-up of another card","1.1.0"],["follow-up of fix a",null],["held follow-up of fix a",null],["ordinary card","1.1.0"]]' ] \
    || fail "snapshot did not keep follow-ups #30 and $RLFU_B unmarked while holding #5, #31, a, o: $(jq -c '{order: .queue.order, cards: .queue.cards}' "$snap")"
  loop control pause > /dev/null && got=$(rlpick) && [ -z "$got" ] && loop control resume > /dev/null \
    || fail "control pause did not hold review follow-ups of landed fixes: '$got'"
  got=$(rlpick) || exit 1; [ "$got" = "0 $RLFU_B" ] || fail "expected TACARDS follow-up $RLFU_B, got '$got': $(cat "$T/$CASE/run.out")"; cb=${got#* }
  got=$(rlpick) || exit 1; [ "${got%% *}" = 30 ] || fail "expected follow-up issue #30, got '$got': $(cat "$T/$CASE/run.out")"; c30=${got#* }
  got=$(rlpick) || exit 1; [ -z "$got" ] || fail "unrelated work was picked while follow-ups were in flight: '$got': $(cat "$T/$CASE/run.out")"
  rlline 0 "$cb" landed; rlline 30 "$c30" blocked
  got=$(rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    || fail "after follow-ups landed/blocked with only held #32 and b2 left, pick took '$got' or did not enter wait: $(cat "$T/$CASE/run.out")"
  loop snapshot --fresh > "$snap" || fail "snapshot after wait failed"
  [ "$(jq -c '.queue.order | map([.issue, .release]) | sort' "$snap")" = '[[5,"1.1.0"],[31,"1.1.0"]]' ] \
    && [ "$(jq -c '[.queue.cards[] | select(.held | not) | [.title, .release]] | sort' "$snap")" = '[["follow-up of another card","1.1.0"],["ordinary card","1.1.0"]]' ] \
    || fail "snapshot did not transition to wait after follow-ups ended: $(jq -c '{order: .queue.order, cards: .queue.cards}' "$snap")"
}
