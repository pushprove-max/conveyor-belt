#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The record server chooses again on every pick, including the last retried cards of a run.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppgh(), ppturn()

# The loop used its local queue even when the record server chose a different issue.
serverturn() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  fx_in 'recorddir=$(mktemp -d /tmp/conveyor-records.XXXXXXXX) || exit 1
    CONVEYOR_STDB_SOCK=$recorddir/sock
    '"${2:-:}"'
    recordstart || exit 1
    cardrun() { echo "started $2"; }
    upnext() { echo "local issue queue ran" >&2; return 1; }
    testpick() { echo "local card queue ran" >&2; return 1; }
    eval "real_$(declare -f recordask)"
    recordask() {
      if [ "$1" != upnext ] || [ -z "${stamp:-}" ]; then real_recordask "$@"; return; fi
      local answer
      answer=$(jq ".ctl.order = [8]" | real_recordask "$@") || return 1
      if [ -n "${LOCKHELD:-}" ]; then echo rechecked >&2; echo "$answer"; return; fi
      if [ "$(jq -r .ready[0].id <<<"$answer")" = 7 ]; then echo "$answer"; return; fi
      [ "$(jq -r .ready[0].id <<<"$answer")" = 8 ] || exit 3
      echo chosen >&2
      '"$1"'
      echo "$answer"
    }
    asking=1 building=0 cap=1 left=1 pct="" running=0 serve=1 started=0 ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=() ranon=()
    turnpick
    if [ -n "${revivepid:-}" ]; then
      wait "$revivepid" && [ ! -e "$recorddir/failed" ] && echo "revive answered"
    fi
    recordend; wait'
  grep -qx chosen "$T/$CASE/run.out" && ! grep -q 'local .* queue ran' "$T/$CASE/run.out" \
    || fail "the loop did not use the record server alone: $(cat "$T/$CASE/run.out")"
}
t_pickserver() {
  serverturn :
  grep -qx "started 8" "$T/$CASE/run.out" && jq -se 'map(select(.step=="picked")) | length == 1 and .[0].issue == 8 and (.[0].serverSec | numbers > 0)' "$ST/cards.jsonl" >/dev/null \
    || fail "the loop missed the server choice or its duration: $(cat "$T/$CASE/run.out")"
}

# Only the real pick shows that progress frames leave the answer intact and start the chosen card.
t_pickserverbusy() {
  serverturn : "$(recordclock busy)"'
    mkfifo "$STUB/picking" || exit 1
    ( read -rt 30 ready <> "$STUB/picking" && recordask revive ) &
    revivepid=$!'
  grep -qx 'started 8' "$T/$CASE/run.out" && grep -qx 'revive answered' "$T/$CASE/run.out" \
    && ! grep -q 'restarting the record server' "$T/$CASE/run.out" \
    || fail "a busy record server lost the pick: $(cat "$T/$CASE/run.out")"
}

recordclock() {
  echo "export RECORD_CASE=$1"
  echo 'PYMOD="${PYMOD%import runpy*}$(<"$HERE/tests/helpers/recordclock.py")
import runpy${PYMOD#*import runpy}"'
}

recordlost() {
  setup '[]'
  fx_in "$(recordclock "$1")"'
    recorddir=$(mktemp -d /tmp/conveyor-records.XXXXXXXX) || exit 1
    CONVEYOR_STDB_SOCK=$recorddir/sock
    trap recordend EXIT
    recordstart || exit 2
    before=$recordpid
    recordask upnext <<< "{}"
    [ "$?" = 69 ] || exit 3
    recordtried=""
    dispatchretry pick
    [ "$before" != "$recordpid" ] && recordask turncards'
  [ "$RC" = 0 ] && grep -qx 'reading ended' "$T/$CASE/run.out" && grep -q 'restarting the record server' "$T/$CASE/run.out" \
    || fail "the loop did not replace the $1 record server: $(cat "$T/$CASE/run.out")"
}

# A blocked step must not keep its own server alive.
t_pickserverstuck() {
  recordlost stuck
  grep -q 'timed out' "$T/$CASE/run.out" || fail "the stalled question did not time out"
}

# EOF during a question must cause an immediate restart without waiting for silence.
t_pickserverkilled() {
  recordlost killed
  ! grep -q 'timed out' "$T/$CASE/run.out" || fail "the loop waited for a killed server"
}
# A hold after the answer used to waste the turn instead of starting #7.
t_pickserverheld() {
  serverturn 'locked control hold 8 >/dev/null || exit 4'
  jq -e '.held | index(8)' "$ST/control.json" >/dev/null && grep -qx rechecked "$T/$CASE/run.out" && ! grep -qx 'started 8' "$T/$CASE/run.out" && [ "$(ppcount 8)" = 0 ] \
    && grep -qx 'started 7' "$T/$CASE/run.out" && [ "$(ppcount 7)" = 1 ] && [ "$(grep -c 'Dropped #8 .*held' "$T/$CASE/run.out")" = 1 ] \
    || fail "expected one logged hold of #8 and one start of #7: $(cat "$T/$CASE/run.out")"
}
# An unrelated setting used to lose the turn even when the server still chose #8.
t_pickserversetting() {
  serverturn 'locked control rules cardusd=7 >/dev/null || exit 4'
  grep -qx rechecked "$T/$CASE/run.out" && grep -qx 'started 8' "$T/$CASE/run.out" && [ "$(ppcount 8)" = 1 ] \
    || fail "the card budget edit lost or duplicated #8: $(cat "$T/$CASE/run.out")"
}
# A failed question must never fall through to the local first issue.
t_pickserverfault() {
  serverturn 'return 69'
  grep -q 'record server.*failed' "$T/$CASE/run.out" && ! grep -q '^started ' "$T/$CASE/run.out" \
    || fail "the loop hid a record server failure or started a card"
}
# An unknown kind used to start the issue without a valid lane kind.
t_pickserverkind() {
  serverturn 'answer=$(jq ".ready[0].kind = \"\"" <<<"$answer")'
  grep -q 'invalid pick answer' "$T/$CASE/run.out" && ! grep -q '^started ' "$T/$CASE/run.out" && [ "$(ppcount 8)" = 0 ] \
    || fail "the loop accepted an empty card kind or hid the invalid answer"
}

# The same-file check stalled a retried entry when now named its later card instead of its entry id.
servernowretry() { # <building> <expected beyond reason>
  local id=c20261101T000001-p-0 later=c20261102T000001-p-0
  setup "[$(issue 7 2026-01-01)]"
  mkdir -p "$ST/testactions" && jq -cn --arg id "$id" --arg card "$later" \
    '{cards:[{$id, $card, was:[$id], title:"Retry", body:"Do it.", label:"Card", time:"2026-11-01T00:00:01Z"}]}' \
    > "$ST/testactions/cards.json" || fail "could not write the retried entry"
  loop control cap 1 >/dev/null && loop control now "$later" >/dev/null || fail "cap 1 or control now $later was refused"
  fx_in 'asking=1 building='"$1"' cap=1 left=1 pct="" running=0 serve=1 started=0 ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    if [ "$building" = 1 ]; then runcards=cBusy; fi
    declare -A mine=() ranon=()
    cardrun() { echo "started $2"; }
    turnpick; wait'
  grep -qx "started 0" "$T/$CASE/run.out" && jq -se --arg id "$id" --arg why "$2" \
    'any(.[]; .step == "picked" and .entry == $id and (.beyond // "") == $why)' "$ST/cards.jsonl" >/dev/null \
    || fail "control now $later did not start entry $id ahead of #7: $(cat "$T/$CASE/run.out")"
}
t_pickservernowretry() { servernowretry 0 ""; }
# At the cap the same id mismatch charged the start to main red, bypassing the now limit.
t_pickservernowcap() { servernowretry 1 "control now"; }

# Bug it catches: a running card's own progress line, or the same issue list written anew, gave up each pick made in that
# time, so free slots stayed empty while cards ran. A landing or block must ask again without losing the slot.
stampturn() { # <step> <issue to start>
  local line='{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}'
  if [ "$2" = 0 ]; then
    setup '[]'
    echo 'c20261101T000001-p-0 2026-11-01T00:00:01Z' | ppcards
  else
    setup "[$(issue 7 2026-01-01)]"
  fi
  printf '%s\n' "$line" > "$ST/cards.jsonl"
  case $1 in
    landed) jq -c '.step = "landed" | .sha = "aaa" | .product = false' <<<"$line" ;;
    # A blocked line holds the step of its failed session, which is no progress line.
    blocked) jq -c '.step = "blocked" | .result = "blocked" | .reason = "fix: failed" | .spent = {step: "fix"}' <<<"$line" ;;
    test) jq -c '(.step = "start" | .of = "test"), (.step = "test" | .result = "pass")' <<<"$line" ;;
  esac > "$STUB/lines"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local run='i=$(cat "$STUB/issues.json"); printf "%s\n" "$i" > "$ISSUES"
    eval "asked_$(declare -f pickquery)"
    pickquery() {
      asked_pickquery "$@" || return 1
      if [ -n "${LOCKHELD:-}" ]; then echo rechecked >&2; return; fi
      jq -c "map(.readAt = \"2026-11-01T00:01:00Z\")" "$ISSUES" > "$ISSUES.new" && mv "$ISSUES.new" "$ISSUES" || return 1
      [ -s "$TACARDS" ] || cat "$STUB/lines" >> "$STATE"
    }
    # Reach the second stamp check by appending after the records stamp and before the queue lock.
    eval "saved_$(declare -f pickstamp)"
    pickstamp() {
      saved_pickstamp || return 1
      if [ -s "$TACARDS" ] && [ -n "${LOCKHELD:-}" ] && [ ! -e "$STUB/added" ]; then
        cat "$STUB/lines" >> "$STATE" && touch "$STUB/added"
      fi
    }
    echo "got: $(pick "" "" "$i")"'
  fx_in "$run"
  local checks=1
  [ "$1" != test ] || checks=0
  grep -q "^got: c.*-$2 $2 " "$T/$CASE/run.out" && [ "$(ppcount "$2")" = 1 ] && [ "$(grep -cx rechecked "$T/$CASE/run.out")" = "$checks" ] \
    || fail "$1 changed the start of issue $2 or the locked question count: $(cat "$T/$CASE/run.out")"
}
t_pickstampinert() { stampturn test 7; }
t_pickstampblocked() { stampturn blocked 7; }
t_pickstamplanded() { stampturn landed 7; }
t_pickstampqueued() { stampturn landed 0; }

# An older Tests page entry can keep the same position while its file changes.
t_pickstampfile() {
  setup '[]'
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{file:"a.test.sh", title:"Split", body:"Split it.", time:"2026-11-01T00:00:00Z", card:null}]}' \
    > "$ST/testactions/cards.json" || fail "could not write the Tests page entry"
  fx_in 'eval "saved_$(declare -f pickquery)"
    pickquery() {
      saved_pickquery "$@" || return 1
      if [ -n "${LOCKHELD:-}" ]; then jq -r ".ready[0].id" <<<"$answer" >&2; return; fi
      jq -c ".cards[0].file = \"b.test.sh\"" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS"
    }
    echo "got: $(pick "" "" "[]")"'
  grep -qx '@0' "$T/$CASE/run.out" && grep -qx 'got: wait' "$T/$CASE/run.out" && [ "$(ppcount 0)" = 0 ] \
    || fail "the replacement file took the old pick or skipped its recheck: $(cat "$T/$CASE/run.out")"
}

# At the run limit a fresh pick must pass over #8 for retried #9.
t_pickturnleft() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -cn '{card: "c20261031T000000-main-9", issue: 9, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#9's retried lines were not written"
  fx_in 'i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" || fail "the pick did not take #7, then the retried pick #9: $out"
}

# Lane restrictions must also apply to the retried pick.
t_pickturnlanes() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  jq -cn '{card: "c20261031T000000-main-9", issue: 9, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#9's retried lines were not written"
  fx_in 'locked control cap 3 > /dev/null && locked control lanes '"'"'[["issue"],["issue"],["test"]]'"'"' > /dev/null || echo "control refused"
    i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"; echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"'
  local out; out=$(cat "$T/$CASE/run.out")
  ! grep -q 'control refused' <<<"$out" || fail "control cap 3 or control lanes was refused: $out"
  grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" || fail "with lanes, the pick did not take #7, then the retried pick #9: $out"
}

# Bug it catches: the commit compared a review follow-up's split parts' cards by their lines in the card records alone,
# and `retry` of a part whose lines the archive moved to the ended list moves them to the retried file: none in the
# card records before and after, so the part was ready again and the follow-up started beside it. Here part cP of #7
# (card $a, blocked, given back once before, its lines in the ended list) and follow-up cU of #7 are in the plan;
# `retry $a` runs during the plan's GitHub read: no card of cU is picked.
t_pickturnended() {
  local a=c20261101T000000-main-0 out
  setup '[]'
  printf '%s\n' '[{"number": 7, "body": "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: $a, was: ["c20261031T000000-main-0"], label: "Split part of #7"},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg a "$a" '{card: $a, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
      | (. + {step: "picked", reason: "", title: "p", noIssue: "Split part of #7", entry: "cP"}), (. + {step: "blocked", reason: "the build failed"})' > "$T/$CASE.ended" \
    || fail "the record of the cards with no GitHub issue, #7's body or part cP's lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "a retry" retry '"$a"' > /dev/null 2>&1; echo "retry: $?"' 'mkdir -p "${ENDED%/*}" && cp "$T/$CASE.ended" "$ENDED"'
  out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^retry: 0$' <<<"$out" && grep -qF "\"card\":\"$a\"" "$ST/retried.jsonl" && ! grep -qF "\"card\":\"$a\"" "$ST/cards.jsonl" \
    || fail "the retry of part cP's archived card during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its archived split part cP was given back during the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Only retries can give another issue priority in retried mode.
t_pickturnretriedorder() {
  setup "[$(issue 7 2026-01-01 P0), $(issue 8 2026-01-02 P1), $(issue 9 2026-01-03 P1), $(issue 10 2026-01-04 P1 | jq -c '.body = "Depends on: #9"')]"
  jq -cn '8, 9 | {card: "c20261031T000000-main-\(.)", issue: ., time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "retried lines were not written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"
    echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 8 true' <<<"$out" \
    || fail "non-retried #10 gave #9 priority over older #8: $out"
  # When #10 is retried its dependency must go first.
  : > "$ST/cards.jsonl"
  jq -cn '{card: "c20261031T000000-main-10", issue: 10, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' >> "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'i=$(cat "$STUB/issues.json")
    echo "first: $(pick "" "" "$i" | cut -d " " -f 2)"
    echo "retried: $(pick retried "" "$i" | cut -d " " -f 2-)"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'first: 7' <<<"$out" && grep -qx 'retried: 9 true' <<<"$out" \
    || fail "with retried #10 waiting on #9, the server did not pick #9 ahead of #8 (exit $RC): $out"
}
