#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The loop reads fresh priorities and holds at each turn.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards(), ppgh(), ppturn(), ppcount()

# Filing and pitfalls used to discard the usage. Both calls must count once without adding cards to the belt.
t_contractaskspend() {
  setup '[]'
  tune '.prices["cx-1"] = {input:100, output:100, cacheRead:100}' || fail "could not set prices"
  ctlset '.judge = {cli:"codex",model:"cx-1",effort:"medium"}'
  echo 'project: local change' > "$STUB/codex-answer"
  loop plugin-issue --judge <<<"Local change" || fail "filing judge failed"
  echo '- Check the input.' > "$STUB/codex-answer"
  fx_in '. "$HERE/lib/pitfalls.sh" && pitfallrule "{\"examples\":[]}" "$(ctl)" && dayspent'
  [ "$RC" = 0 ] && tail -1 "$T/$CASE/run.out" | jq -e '.usd == 0.0214 and .unpriced == 0' >/dev/null \
    || fail "daily spend lost a judge call: $(cat "$T/$CASE/run.out") $(st .)"
  loop snapshot --fresh > "$STUB/ask-snap" && jq -e '
    .belt == [] and .cost.today == 0.0214 and .cost.week == .cost.today
    and .cost.todayExact == .cost.today
    # Rates once omitted both calls, so the forecast used a lower spend than the day total.
    and .metrics.projection.dayUsd == .cost.today
    and all(.metrics.rates.h24, .metrics.rates.d7;
      .usd == 0.0214 and .byStep.judge.usd == .usd and ([.byOrigin[].cards] | add) == 0)' "$STUB/ask-snap" >/dev/null \
    || fail "judge spend or belt changed: $(jq -c '{belt, cost, rates: [.metrics.rates.h24, .metrics.rates.d7] | map({usd, byStep, byOrigin})}' "$STUB/ask-snap")"
  # Only the weekly report can show whether it lists standalone calls as unfinished cards.
  local report
  report=$(CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/report.sh") || fail "report failed: $report"
  [[ $report != *"open (no closing line): ask-"* ]] || fail "report left a judge call open: $report"
}

busyturn() {
  local n
  setup "[$(issue 7 2026-01-01)]"
  ctlset '.cap = 6 | .lanes = [["issue"],["issue"],["issue"],["issue"],["red"],["hand"]]'
  for n in 1 2 3 4; do heldline "c$n" "$n" "$n"; done
  case $1 in
    release)
      ctlset '.lanes[5] = ["release"]'
      printf '%s\n' 'cA 2026-11-01T00:00:00Z Release fix: v1' | ppcards
      ppback cA
      ppgh : '' '{"state":"CLOSED"}'
      jq '.cards[0].body += "\nDepends on: other/repo#5\nDepends on: #8" | .cards[0].ovlDeps = [8]' "$ST/testactions/cards.json" > "$STUB/c.new" &&
        mv "$STUB/c.new" "$ST/testactions/cards.json" || fail "could not set the release dependency" ;;
    red) jq -cn '{reds: [{sha: "deadbeef0000", cases: [{case: "a.test.sh: t", file: "a.test.sh"}]}]}' > "$ST/mainred.json" ;;
    now) loop control now 7 >/dev/null || fail "control now 7 was refused" ;;
  esac
  fx_in 'asking=1 building=4 cap=6 left=5 pct="" running=4 serve=1 started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    runcards="c1 c2 c3 c4"
    cardrun() { echo "started $2"; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /fullpick /")"
    turnpick() { echo pick; fullpick; }
    if [ '"$1"' = edit ]; then
      lanes=$(jq -c ".lanes[4] = [\"issue\"] | .lanes" <<<"$ctl")
      locked control lanes "$lanes" >/dev/null || exit 8
    fi
    if [ '"$1"' = late ]; then locked control now 7 >/dev/null || exit 8; fi
    if [ '"$1"' = land ]; then
      # A full set of issue lanes used to leave a landed wait behind without a queued card file.
      echo "{\"#7\":null}" > "$ST/overlap-waits.json"
      turnpicked
      [ ! -e "$ST/overlap-waits.json" ] || { echo "busy lanes kept the landed wait"; exit 8; }
      echo "{\"#7\":\"c1\",\"#8\":\"c4\"}" > "$ST/overlap-waits.json"
      locked append "$(line c4 4 landed ok "{\"sha\":\"$(git rev-parse HEAD)\",\"product\":false}")" || exit 1
      echo landed
      runcards="c1 c2 c3" building=3 running=3
      turnpicked; wait
      jq -e ". == {\"#7\":\"c1\"}" "$ST/overlap-waits.json" >/dev/null || exit 8
      locked append "$(line c1 1 landed ok "{\"sha\":\"$(git rev-parse HEAD)\",\"product\":false}")" || exit 1
      echo covered
      runcards="c2 c3" building=2 running=2
    fi
    turnpicked; wait'
}

# A free lane must not start #7 while its covering card c1 is still building.
t_pickturnbusy() {
  busyturn land
  [ "$(cat "$T/$CASE/run.out")" = $'landed\npick\ncovered\npick\nstarted 7' ] || fail "expected #7 only after c1 landed: $(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/overlap-waits.json" ] || fail "the pick left a retired covering wait on #7"
}

# The early lane check used to refuse a lane that opened after the turn read control.
t_pickturnbusyedit() {
  busyturn edit
  grep -qx 'started 7' "$T/$CASE/run.out" || fail "new issue lane did not start #7: $(cat "$T/$CASE/run.out")"
}

# A lane check must still let a main-red fix use the free red lane.
t_pickturnbusyred() {
  busyturn red
  grep -qx 'started 0' "$T/$CASE/run.out" || fail "red fix did not start: $(cat "$T/$CASE/run.out")"
}

# An issue named by control now needs no issue lane.
t_pickturnbusynow() {
  busyturn now
  grep -qx 'started 7' "$T/$CASE/run.out" || fail "control now 7 did not start: $(cat "$T/$CASE/run.out")"
}

# The early lane check discarded a new now request when no issue lane was free.
t_pickturnbusylate() {
  busyturn late
  grep -qx 'started 7' "$T/$CASE/run.out" || fail "late control now 7 waited for a lane: $(cat "$T/$CASE/run.out")"
}

# The lane check used to miss a release retry after its remote dependency closed.
t_pickturnbusyrelease() {
  busyturn release
  grep -qx 'started 0' "$T/$CASE/run.out" &&
    jq -e '.cards[0] | .was == ["cA"] and .ovlDeps == null' "$ST/testactions/cards.json" >/dev/null ||
    fail "release retry did not start after its waits ended: $(cat "$T/$CASE/run.out")"
}

# A retried-only question must not limit the next ordinary pick.
t_pickturnurgent() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  fx_in '
    i=$(cat "$STUB/issues.json")
    for p in 1 2; do echo "urgent: $(ONLY="[9]" pick retried "" "$i")"; echo "below: $(pick "" "" "$i" | cut -d " " -f 2)"; done'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(sed -n 's/^below: //p' <<<"$out" | tr '\n' ' ')" = '7 8 ' ] || fail "the picks below the cap did not take #7 and #8: $out"
}

latepick() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03), $(issue 10 2026-01-04)]"
  ctlset '.cap = 1'
  [ "${2:-}" != full ] || heldline cBusy 6 1
  fx_in 'asking=1 building=0 cap=1 left=5 pct="" running=0 serve=1 started=0 ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=() ranon=()
    cardrun() { echo "started $2"; }
    '"$1"
}

# A request between the server answer and the lock used to drop the pick.
t_pickturnlate() {
  latepick 'eval "saved_$(declare -f picklocked)"
    picklocked() {
      if [ "$1" = pickstart ] && [ ! -e "$STUB/added" ]; then
        locked control now 8 > "$STUB/added" || exit 8
      fi
      saved_picklocked "$@"
    }
    turnpick; wait'
  grep -qx 'started 8' "$T/$CASE/run.out" && [ "$(st 'select(.step == "picked") | .issue')" = 8 ] \
    || fail "late #8 did not start before #7: $(cat "$T/$CASE/run.out")"
}

# A second writer used to discard the ready now choice and sort the lower issue number ahead of it.
t_pickturnnowappend() {
  latepick 'mkdir -p "${ENDED%/*}" "${TACARDS%/*}" || exit 8
    # Enough ended cards to expose a full history transfer at each queued retry check.
    jq -cn "range(40000) | {card:(\"c-old-\" + tostring),issue:0,step:\"landed\",time:\"2026-01-01T00:00:00Z\",reason:(\"x\" * 350)}" > "$ENDED" || exit 8
    echo "{\"cards\":[]}" > "$TACARDS"
    recorddir=$(mktemp -d /tmp/conveyor-records.XXXXXXXX) || exit 8
    CONVEYOR_STDB_SOCK=$recorddir/sock
    recordstart || exit 8
    cap=3 left=3 runcards="" nudged=0 ISSUESWOKE=0
    locked control cap 3 >/dev/null || exit 8
    eventat=${EPOCHREALTIME/[.,]/}
    locked control now 8 >/dev/null && locked control now 9 >/dev/null || exit 8
    picktrace=$recorddir/pick.times
    echo "start $eventat" > "$picktrace"
    ctl=$(ctl)
    eval "saved_$(declare -f picklocked)"
    picklocked() {
      if [ "$1" = pickstart ] && [ ! -e "$STUB/added" ]; then
        locked control now 7 > "$STUB/added" || exit 8
        echo "${EPOCHREALTIME/[.,]/}" > "$STUB/second"
        before=$(ctl)
        wakeloop() { echo duplicate >&2; }
        locked control now 8 >/dev/null && [ "$(ctl)" = "$before" ] || exit 9
        echo "$before" > "$STUB/requests"
        archiveat=0 archiver="" new=""
        archiverun() { echo early >&2; }
        archivejob || exit 10
      fi
      saved_picklocked "$@"
    }
    turnpick
    jq -c "{elapsed: ((.choice - .event) / 1000000), seconds}" "$DISPATCHLOG"
    recordend; wait'
  jq -se --slurpfile second "$STUB/second" 'length == 3 and all(.[]; .started - .event <= 20000000)
    and (.[2].choice - $second[0] <= 20000000)' "$ST/dispatch.jsonl" >/dev/null &&
    jq -e '.now == [8,9,7] and .nowSince["8"] != null' "$STUB/requests" >/dev/null &&
    [ "$(st 'select(.step == "picked") | .issue')" = $'8\n9\n7' ] &&
    [ "$(grep -c '^started ' "$T/$CASE/run.out")" = 3 ] &&
    ! grep -Eq 'Dropped|duplicate|early|joined the now list' "$T/$CASE/run.out" &&
    jq -e '.now == [] and .nowSince == {}' "$ST/control.json" >/dev/null \
    || fail "adding #7 or repeating #8 delayed the pick past 20 s, restarted it, woke the loop or let the archive run: $(cat "$T/$CASE/run.out")"
}

# With one free slot a batch must leave the next requests in order. On the next
# pick a dependency and a large file overlap must both let a later card pass.
t_pickturnnowroom() {
  latepick 'issues=$(jq -c "map(if .number == 7 then .body += \"\\nDepends on: #10\"
    elif .number == 8 or .number == 9 then .body += \"\\n## Files\\n- same.js\" else . end)" <<<"$issues")
    for id in 9 7 8 10; do locked control now "$id" >/dev/null || exit 8; done
    ctl=$(ctl)
    turnpick; wait
    echo "left $(nowof "$(ctl)")"
    runcards=$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)
    locked control cap 4 >/dev/null || exit 8
    cap=4 building=1 ctl=$(ctl)
    turnpick; wait'
  grep -qxF 'left [7,8,10]' "$T/$CASE/run.out" &&
    [ "$(st 'select(.step == "picked") | .issue')" = $'9\n10' ] &&
    jq -e '.now == [7,8]' "$ST/control.json" >/dev/null ||
    fail "a full slot lost requests or a waiting card blocked #10: $(cat "$T/$CASE/run.out")"
}

# An issue-only pick lost the files of a running no-issue card. Neither that
# overlap nor a held Start now request may block the next ready issue.
t_pickturnnowentry() {
  latepick 'id=c20261201T000001-t-0
    mkdir -p "${TACARDS%/*}" || exit 8
    jq -cn --arg id "$id" "{cards:[{id:\$id,card:null,title:\"Local card\",body:\"## Files\\n- same.js\",label:\"Card\",time:\"2026-12-01T00:00:01Z\"}]}" > "$TACARDS" || exit 8
    locked control now "$id" >/dev/null || exit 8
    ctl=$(ctl)
    turnpick; wait
    runcards=$(for p in "${!mine[@]}"; do echo "${mine[$p]% *}"; done)
    issues=$(jq -c "map(if .number == 8 then .body += \"\\n## Files\\n- same.js\" else . end)" <<<"$issues")
    locked control cap 4 >/dev/null || exit 8
    for id in 7 8 9; do locked control now "$id" >/dev/null || exit 8; done
    locked control hold 7 >/dev/null || exit 8
    cap=4 building=1 ctl=$(ctl)
    turnpick; wait'
  [ "$(st 'select(.step == "picked" and .now) | .issue')" = $'0\n9' ] &&
    jq -e '.held == [7] and .now == [7,8]' "$ST/control.json" >/dev/null ||
    fail "held #7 and overlapping #8 must wait while #9 starts: $(cat "$T/$CASE/run.out")"
}

# At capacity the old empty now list could prevent the turn from asking at all.
t_pickturnlateask() {
  latepick 'building=1 running=1 inuse=1 mine[1]="cBusy 6" now=running old="" nopack="" nocli="" mhold="" bhold="" guard="" waits=""
    declare -A shuts=() took=()
    cp "$STUB/issues.json" "$ISSUES" || exit 8
    locked control now 8 >/dev/null || exit 8
    turneligible && turnpick; wait' full
  grep -qx 'started 8' "$T/$CASE/run.out" && [ "$(st 'select(.issue == 8) | .beyond')" = "control now" ] \
    || fail "full turn skipped the new now request: $(cat "$T/$CASE/run.out")"
}

# A full pick with an empty answer missed Start now. Only NOWMAX such starts (3 here) may run beyond the cap.
t_pickturnlatecap() {
  latepick 'NOWMAX=3 building=1 running=1 mine[1]="cBusy 6"
    eval "saved_$(declare -f pickquery)"
    pickquery() {
      saved_pickquery "$@" || return 1
      if [ ! -e "$STUB/added" ]; then locked control now 7 > "$STUB/added" || exit 8; fi
    }
    turnpick; wait
    for id in 8 9 10; do
      locked control now "$id" >/dev/null || exit 8
      ctl=$(ctl)
      turnpick; wait
    done' full
  [ "$(st 'select(.step == "picked" and .beyond == "control now") | .issue')" = $'7\n8\n9' ] &&
    [ "$(grep '^started ' "$T/$CASE/run.out")" = $'started 7\nstarted 8\nstarted 9' ] && jq -e '.now == [10]' "$ST/control.json" >/dev/null \
    || fail "expected only #7 through #9 beyond the cap: $(cat "$T/$CASE/run.out")"
}

# A wake for #10 missing from this read used to leave the second slot empty.
t_pickturnmissingnow() {
  latepick 'locked control cap 2 >/dev/null || exit 8
    cap=2 ctl=$(ctl) runcards="" nudged=0 ISSUESWOKE=0
    full=$issues issues=$(jq -c "map(select(.number != 10))" <<<"$issues")
    cardsbusy() {
      building=$started inuse=$started
      if [ "$started" = 1 ]; then
        locked control now 10 >/dev/null || exit 8
        nudged=1
      fi
    }
    turnsay() { :; }
    turnpicks; wait
    echo "turn starts $started"
    issues=$full ctl=$(ctl)
    turnpick; wait'
  grep -qx 'turn starts 2' "$T/$CASE/run.out" && [ "$(st 'select(.step == "picked") | .issue')" = $'7\n8\n10' ] \
    || fail "expected #7 and #8 in one turn, then #10 ahead of #9 on the next list: $(cat "$T/$CASE/run.out")"
}

# A waiting entry must not take another retry for each queue card.
t_pickturnlatewait() {
  latepick 'locked control cap 2 >/dev/null || exit 8
    cap=2 ctl=$(ctl) tries=0 runcards=""
    issues=$(jq -c "map(if .number == 10 then .body += \"\\nDepends on: #9\" else . end)" <<<"$issues")
    eval "saved_$(declare -f pickentries)"
    pickentries() {
      saved_pickentries "$@" || return 1
      tries=$((tries + 1))
      [ "$tries" != 1 ] || locked control now 10 >/dev/null || exit 8
    }
    cardsbusy() { building=$started inuse=$started; }
    turnsay() { :; }
    turnpicks; wait
    echo "tries $tries"'
  grep -qx 'tries 3' "$T/$CASE/run.out" && [ "$(st 'select(.step == "picked") | .issue')" = $'9\n7' ] \
    || fail "expected one retry for waiting #10, its dependency #9 then #7: $(cat "$T/$CASE/run.out")"
}

# A retry with the old cap missed that the new now issue needed a slot beyond the cap.
t_pickturnlowercap() {
  latepick 'locked control cap 2 >/dev/null || exit 8
    cap=2 ctl=$(ctl) building=1 running=1 mine[1]="cBusy 6"
    eval "saved_$(declare -f pickentries)"
    pickentries() {
      saved_pickentries "$@" || return 1
      locked control cap 1 >/dev/null && locked control now 8 >/dev/null || exit 8
    }
    turnpick; wait' full
  [ "$(grep "^started " "$T/$CASE/run.out")" = "started 8" ] && [ "$(st 'select(.issue == 8) | .beyond')" = "control now" ] \
    || fail "the retry did not count #8 beyond the lower cap: $(cat "$T/$CASE/run.out")"
}

# Five parked cards are off a cap of 3, but only four are off a cap of 1. A cap lowered to 1 during the pick still
# compared the old count of 0, and #7 started beside the fifth parked card.
t_pickturnparkedcap() {
  local i pids=()
  for i in 1 2 3 4 5; do sleep 60 & pids+=($!); done # sleep: live stand-ins for the parked cards' processes
  latepick 'locked control cap 3 >/dev/null || exit 8
    declare -A took=(); cap=3 ctl=$(ctl); mkdir -p "$CARDS"
    for p in '"${pids[*]}"'; do mine[$p]="c$p 0" took[$p]=1; echo decision > "$CARDS/c$p.nocap"; : > "$CARDS/c$p.idle"; done
    cardsbusy; echo "building $building"
    eval "saved_$(declare -f pickentries)"
    pickentries() {
      saved_pickentries "$@" || return 1
      locked control cap 1 >/dev/null || exit 8
    }
    turnpick; wait %% 2>/dev/null'
  kill "${pids[@]}" 2>/dev/null; wait "${pids[@]}" 2>/dev/null
  grep -qx 'building 0' "$T/$CASE/run.out" && [ "$(grep -c 'Dropped #7 .*cap' "$T/$CASE/run.out")" = 1 ] && [ -z "$(st 'select(.step == "picked")')" ] \
    || fail "a card started beside the parked card that fills the lower cap: $(cat "$T/$CASE/run.out")"
}

# A locked re-query after a hold must count toward the same limit as a lost slot.
t_pickturnholdcap() {
  latepick 'others=0
    eval "saved_$(declare -f pickquery)"
    pickquery() {
      saved_pickquery "$@" || return 1
      [ -n "${stamp:-}" ] || return 0
      jq -r ".ready[0].id" <<<"$answer" >> "$STUB/choices"
      if [ ! -e "$STUB/held" ]; then locked control hold 7 > "$STUB/held" || exit 8; fi
    }
    cardsother() { if [ -n "${LOCKHELD:-}" ]; then echo cBranch; fi; }
    turnpick; wait'
  [ "$(tr '\n' ' ' < "$STUB/choices")" = '7 8 8 ' ] && [ "$(grep -c 'Dropped #8 .*cap' "$T/$CASE/run.out")" = 1 ] \
    && grep -q 'No card started after 3 tries' "$T/$CASE/run.out" && ! grep -q '^started ' "$T/$CASE/run.out" && [ -z "$(st 'select(.step == "picked")')" ] \
    || fail "hold and lost slot did not stop the third choice: $(cat "$STUB/choices" "$T/$CASE/run.out")"
}

# An addition during each plan used to exhaust the retry budget without starting the first ready request.
t_pickturnlatelimit() {
  latepick 'tries=0 nudged=1 ISSUESWOKE=0 runcards=""
    eval "saved_$(declare -f pickentries)"
    pickentries() {
      saved_pickentries "$@" || return 1
      tries=$((tries + 1))
      locked control now "$((tries + 6))" >/dev/null || exit 8
    }
    cardsbusy() { building=$started inuse=$started; }
    turnsay() { :; }
    turnpicks; wait
    echo "tries $tries"'
  grep -qx 'tries 2' "$T/$CASE/run.out" && grep -qx 'started 7' "$T/$CASE/run.out" &&
    jq -e '.now == [8]' "$ST/control.json" >/dev/null || fail "a second request discarded the first ready one: $(cat "$T/$CASE/run.out")"
}

# Each now pick must leave the next card available.
t_pickturnnow() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03), $(issue 10 2026-01-04), $(issue 11 2026-01-05)]"
  fx_in 'i=$(cat "$STUB/issues.json")
    pick "" "" "$i" | cut -d " " -f 2
    for n in 8 9 10; do locked control now "$n" > /dev/null || echo "control now $n refused"; done
    for p in 1 2 3; do pick "" "" "$i" | cut -d " " -f 2; done
    pick "" "" "$i" | cut -d " " -f 2'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$(grep -x '[0-9][0-9]*' <<<"$out" | tr '\n' ' ')" = '7 8 9 10 11 ' ] \
    || fail "after the now picks took #8, #9 and #10, the turn's shared plan did not start #11: $out"
}

# Bug it catches: the commit on a kept plan took its queue in the plan's order, so a `control order` given during the
# turn was not seen and the turn started the issue the owner put second. Here `control order 8 7` runs during the
# plan's GitHub read: #7 is not started, and the pick plans again (a second read).
t_pickturnorder() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control order 8 7 > /dev/null; echo "order: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^order: 0$' <<<"$out" || fail "control order 8 7 during the plan failed: $out"
  [ "$(ppcount 7)" = 0 ] && [ "$(cat "$T/$CASE/started")" = 8 ] || fail "control order did not put #8 first: $out"
}

# Bug it catches: the empty-queue look in the commit (pickempty(), TCPROBE) counted a card with no GitHub issue that
# the commit's check refused (held since the plan) as ready, so the turn ended `none`, not `empty`. Here no issue is
# open, cF waits on other/repo#5 and cA is ready at the plan; `control hold cA` runs during the plan's GitHub read:
# nothing is started and the turn says empty.
t_pickturnprobe() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn '. "$SRC/lib/testcardact.sh" && testcardact hold cA > /dev/null 2>&1; echo "hold: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^hold: 0$' <<<"$out" || fail "the hold of cA during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && grep -qx 'why: empty' <<<"$out" \
    || fail "with cA held during the plan and nothing else ready, the turn did not end empty: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# An unrelated rule change during the GitHub read must not make a ready queue look empty.
t_pickturnrules() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' 'cA 2026-11-01T00:00:01Z' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules P2=off > /dev/null; echo "rules: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rules: 0$' <<<"$out" || fail "control rules P2=off during the plan failed: $out"
  grep -q '^why: ' <<<"$out" && ! grep -qx 'why: empty' <<<"$out" \
    || fail "with cA still ready after control rules P2=off during the plan, the turn ended empty (or gave no why): $out"
}

# Self-heals entry he8fafa0ea610. Bug it catches: pickempty() returned false on any rule change since the plan before
# checking whether the plan had a ready candidate to reject, so a genuinely empty queue (no open issues, only waiting
# cF) reported `none` instead of `empty` after `control rules P2=off`.
t_pickturnrulesempty() {
  setup '[]'
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control rules P2=off > /dev/null; echo "rules: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^rules: 0$' <<<"$out" || fail "control rules P2=off during the plan failed: $out"
  grep -qx 'why: empty' <<<"$out" \
    || fail "with no ready candidate in the plan and control rules P2=off during the plan, the turn did not end empty: $out"
}

# Bug it catches (#3119): the commit compared a review follow-up's split parts by their entries alone, and `retry` of
# a part blocked twice moves its card's lines out and leaves its entry as it was, so the part was ready again and the
# follow-up started beside it. Here part cP of #7 (card $a, blocked, given back once before) and follow-up cU of #7 are
# in the plan; `retry $a` runs during the plan's GitHub read: no card of cU is picked.
t_pickturnpart() {
  local a=c20261101T000000-main-0 out
  setup '[]'
  printf '%s\n' '[{"number": 7, "body": "Fix it.\n"}]' > "$STUB/closed-issues.json" && mkdir -p "$ST/testactions" && jq -n --arg a "$a" '{cards: [
    {id: "cF", title: "f", body: "Depends on: other/repo#5", time: "2026-11-01T00:00:00Z", card: null, label: "Card"},
    {id: "cP", title: "p", body: "Do p.", time: "2026-11-01T00:00:01Z", card: $a, was: ["c20261031T000000-main-0"], label: "Split part of #7"},
    {id: "cU", title: "u", body: "Fix u.", time: "2026-11-01T00:00:02Z", card: null, label: "Review follow-up of #7", parent: 7}]}' > "$ST/testactions/cards.json" \
    && jq -cn --arg a "$a" '{card: $a, issue: 0, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
      | (. + {step: "picked", reason: "", title: "p", noIssue: "Split part of #7", entry: "cP"}), (. + {step: "blocked", reason: "the build failed"})' >> "$ST/cards.jsonl" \
    || fail "the record of the cards with no GitHub issue, #7's body or part cP's lines were not written"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'lockedfor "a retry" retry '"$a"' > /dev/null 2>&1; echo "retry: $?"'
  out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^retry: 0$' <<<"$out" && grep -qF "\"card\":\"$a\"" "$ST/retried.jsonl" || fail "the retry of part cP's card during the plan failed: $out"
  [ "$(jq -s '[.[] | select(.step == "picked" and .entry == "cU")] | length' "$ST/cards.jsonl")" = 0 ] \
    || fail "cU, a review follow-up of #7, was picked though its split part cP was given back during the plan: started $(cat "$T/$CASE/started" 2>&1): $out"
}

# Changing other issues during the GitHub read must not block #7. Pin it ahead of #9, a named dependency.
t_pickturnother() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02 | jq -c '.body = "Depends on: #9"'), $(issue 9 2026-01-03)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control dep-guard off > /dev/null || fail "control dep-guard off was refused"
  jq -c '.startSeen = [7, 8, 9] | .order = [7]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" \
    || fail "startSeen was not seeded"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'c=$(ctl) && ctlput "$c" "$(jq -c ".startSeen -= [9]" <<<"$c")"; echo "drop: $?"
    locked control force 8 > /dev/null; echo "force: $?"'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^drop: 0$' <<<"$out" && grep -q '^force: 0$' <<<"$out" || fail "dropping #9 from startSeen or forcing #8 during the read failed: $out"
  jq -e '(.startSeen | index(9) == null) and (.forced | index(8) != null)' "$ST/control.json" >/dev/null \
    || fail "control.json did not record #9 leaving startSeen and #8 forced: $(jq -c '{startSeen, forced}' "$ST/control.json")"
  [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] && [ "$(ppcount 7)" = 1 ] \
    || fail "with only #9 leaving startSeen and #8 forced during the read, #7 did not start: started $(cat "$T/$CASE/started" 2>&1), picked $(ppcount 7): $out"
  [ "$(cat "$STUB/ghreads")" = 1 ] \
    || fail "the pick read again after another issue left startSeen or was forced (GitHub read $(cat "$STUB/ghreads") times): $out"
}

# Holding the only ready issue during the GitHub read must leave the turn empty.
t_pickturnownhold() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control hold 7 > /dev/null; echo "hold: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^hold: 0$' <<<"$out" || fail "control hold 7 during the plan failed: $out"
  [ ! -e "$T/$CASE/started" ] && [ "$(ppcount 7)" = 0 ] \
    || fail "#7, held after the plan, was not refused: started $(cat "$T/$CASE/started" 2>&1), picked $(ppcount 7): $out"
  grep -qx 'why: empty' <<<"$out" \
    || fail "with #7 held after the plan and nothing else ready, the turn did not end empty: $out"
}

# Force during the external read must be visible to the server.
t_pickturnownrule() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' 'cF 2026-11-01T00:00:00Z Depends on: other/repo#5' | ppcards
  loop control dep-guard off > /dev/null || fail "control dep-guard off was refused"
  ppgh 'read -r -t '"$(loadlimit 20)"' -u 3 _'
  ppturn 'locked control force 7 > /dev/null; echo "force: $?"' \
    'eval "$(declare -f turnpick | sed "1s/^turnpick /ptturnpick /")"; turnpick() { ptturnpick; local r=$?; echo "why: ${TURNWHY:-}"; return "$r"; }'
  local out; out=$(cat "$T/$CASE/run.out" "$T/$CASE/turn.out" 2>&1)
  grep -q '^force: 0$' <<<"$out" || fail "control force 7 during the plan failed: $out"
  [ "$(cat "$T/$CASE/started")" = 7 ] || fail "the newly forced issue did not start: $out"
  grep -q '^why: ' <<<"$out" && ! grep -qx 'why: empty' <<<"$out" \
    || fail "with #7 still ready after control force 7 during the plan, the turn ended empty (or gave no why): $out"
}

# Priority picks must precede the ordinary queue.
t_pickturnshare() {
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  loop control cap 4 > /dev/null && loop control now 8 > /dev/null || fail "cap 4 or control now 8 was refused"
  jq -cn '{card: "c20261031T000000-main-7", issue: 7, time: "2026-10-31T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: ""}
    | (. + {step: "picked", reason: ""}), (. + {step: "blocked", reason: "the build failed"})' > "$ST/retried.jsonl" || fail "#7 retried lines not written"
  jq -cn '{reds: [{sha: "deadbeef0000", cases: [{case: "a.test.sh: t", file: "a.test.sh"}], card: null}]}' > "$ST/mainred.json" || fail "mainred.json not written"
  fx_in 'locked append "$(line cWaiting 11 picked ok "{\"title\":\"Waiting\"}")" || exit 1
    live() { echo "{\"cWaiting\":{\"waits\":{\"on\":\"retry-7\"}}}"; }
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    asking=1 urgent="[7]" red="deadbeef0000" redtc="" building=0 others=0 cap=4 left=5 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json") ONLY=""
    self= why= blockrun=0 rev=0 tst=0 said=
    declare -A mine=()
    turnpicks; wait
    echo "order: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'order: 0 7 8 9' <<<"$out" \
    || fail "turnpicks did not start main-red, urgent, now, and queue in order (0 7 8 9): $out"
}

# Without DAYSPENT the unlocked pick priced the day again instead of saving it for the next pick.
t_pickturnspent() {
  setup "[$(issue 7 2026-01-01)]"
  loop control rules dayusd=10 >/dev/null || fail "dayusd=10 was refused"
  fx_in 'dayspend=$STATE.day; : > "$dayspend"
    asking=1 building=0 cap=1 left=1 pct="" running=0 serve=1 started=0 ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=() ranon=()
    cardrun() { echo started; }
    turnpick; wait'
  grep -qx started "$T/$CASE/run.out" && [ -s "$ST/cards.jsonl.day" ] \
    || fail "the pick did not share the daily spend with the turn: $(cat "$T/$CASE/run.out")"
}

# A wake that releases a held issue into now must change the next choice.
t_pickturnwakenow() {
  setup "[$(issue 8 2026-01-01), $(issue 9 2026-01-02), $(issue 12 2026-01-03)]"
  loop control hold 12 > /dev/null && loop control cap 2 > /dev/null || fail "hold 12 or cap 2 was refused"
  fx_in 'i=$(jq -c "map(. + {readAt: \"2026-12-21T00:00:01Z\"})" "$STUB/issues.json"); c=$(ctl)
    cardrun() { echo "$2" >> "$T/$CASE/started"; }
    cardsbusy() {
      building=${#mine[@]}; inuse=$building
      if [ "${did_wake:-}" != 1 ]; then did_wake=1; locked control now 12 > /dev/null; nudged=$((nudged + 1)); fi
    }
    asking=1 urgent="" red="" redtc="" building=0 others=0 cap=2 left=5 pct="" now=running inuse=0 running=0
    serve=1 pusher="" started=0 waits="" ctl="$c" issues="$i" ONLY=""
    self= why= blockrun=0 bhold="" idles=0 rev=0 tst=0 said= nudged=0 ISSUESWOKE=0 did_wake=0
    declare -A mine=()
    turnpicks; wait
    echo "order: $(paste -sd " " "$T/$CASE/started" 2>/dev/null)"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'order: 8 12' <<<"$out" \
    || fail "after wake and control now 12 releasing a hold, #12 did not start ahead of #9: $out"
}
