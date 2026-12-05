#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the picks of one turn of the loop (turnpicks(), lib/pick.sh), a card in every free slot, and the
# queue that one pick reads once (pick() and upnext(), lib/pick.sh).
# t_turnsamefile and t_turndepplan call ghedits(), from helpers/deps.sh; turnsetup, turnissues, turnrun and started are in
# helpers/turnstarts.sh, as machinerestart.test.sh calls them too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/turnstarts.sh"
# turnline: the commands that give turnpicks() a turn of its own, as run() does (turnmark open before, the turn's line in
# TURNLOG after); turnend: the end of each line written, in order (issue 2566: why the turn's picks stopped).
turnline='eval "$(declare -f turnpicks | sed "1s/^turnpicks /realturnpicks /")"
  turnpicks() { local r; turnmark open; realturnpicks; r=$?; turnlog; return $r; }
'
turnend() { jq -r '.end' "$ST/turns.jsonl" 2>/dev/null | tr '\n' ' '; }

# Bug (issue 1874): a turn started one card at most, so with slots free and issues queued the loop filled one slot a
# turn, about 87 s apart. Bug (issue 1888): a turn then stopped after 3 starts, and about half the
# slot-minutes of a busy belt were empty. With a cap of 7 and #1 in flight, one turn starts #2 to #7 (each on its own
# file): every free slot.
t_turnstarts() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh' 'Change e() in e.sh' 'Change f() in f.sh' 'Change g() in g.sh')" 7
  turnrun
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 4 5 6 7 " ] \
    || fail "one turn with a cap of 7, #1 in flight and #2 to #7 queued on their own files did not start #2 to #7: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked" and .issue != 1) | .issue' | tr '\n' ' ')" = "2 3 4 5 6 7 " ] || fail "the picked lines are not those of #2 to #7: $(st 'select(.step == "picked") | .issue' | tr '\n' ' ')"
}
# Bug (issue 1888): with the limit of 3 starts a turn gone, the cap alone must end the turn. With a cap of 4, #1 in
# flight and #2 to #6 queued, one turn starts #2, #3 and #4 and no more: the belt is then at the cap. Bug (issue 2566):
# the turn line did not say why the picks stopped (end full), and a turn after it with no pick must not keep that end
# (end nopick): a second turn opens and ends with no pick.
t_turnfillcap() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh' 'Change e() in e.sh' 'Change f() in f.sh')" 4
  turnrun "$turnline"'
    eval "$(declare -f turnpicks | sed "1s/^turnpicks /onepicks /")"
    turnpicks() { local r; onepicks; r=$?; turnmark open; turnlog; return $r; }
'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 4 " ] \
    || fail "one turn with a cap of 4, #1 in flight and #2 to #6 queued did not start #2, #3 and #4 alone: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "full nopick " ] || fail "the turn that filled the cap of 4, then a turn with no pick, did not write end full, then end nopick: ends $(turnend)"
  [ "$(st 'select(.step == "picked" and (.issue == 5 or .issue == 6)) | .issue' | tr '\n' ' ')" = "" ] || fail "#5 or #6 was picked past the cap of 4: $(st 'select(.step == "picked") | .issue' | tr '\n' ' ')"
}
# Bug (issue 1888): with no limit of 3 starts, only the cap read again after each start holds a long turn to a
# `control cap` set during it. Cap 6, #1 in flight and #2 to #6 queued; the cap is set to 3 as the first pick returns:
# the turn starts #2 and #3 and stops with 3 on the belt.
t_turncapfill() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh' 'Change e() in e.sh' 'Change f() in f.sh')" 6
  turnrun 'eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; jq -c ".cap = 3" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"; return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 " ] \
    || fail "a turn of cap 6 whose cap was set to 3 after its first start (#1 in flight, #2 to #6 queued) did not stop at #2 and #3: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug (issue 1906): a turn made one same-file model call for each start, about 60 to 90 s each, so 7 free slots filled
# over 7 to 10 minutes. With a cap of 5, #1 in flight and #2 to #5 queued on their own files (4 free slots), one turn
# makes one call that lists all 4, and starts all 4.
t_turnonecheck() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh' 'Change e() in e.sh')"
  export CONVEYOR_OVERLAP_CMD='p=$(cat); sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/calls"; echo >> "$STUB/calls"; echo NONE'
  turnrun
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 4 5 " ] \
    || fail "one turn with 4 free slots and #2 to #5 queued on their own files did not start all 4: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/calls" 2>/dev/null)" = '#2 #3 #4 #5 ' ] || fail "the turn did not make one same-file call judging #2 to #5; its calls, one a line: $(cat "$STUB/calls" 2>/dev/null)"
}
# Bug (issue 2103): a turn made no pick after its first once its issue list was 60 s old, and a pick takes about a
# minute, so each turn started one card and free slots filled one a turn. With a cap of 4, #1 in flight and #2 to #4
# queued (3 free slots), each pick moves the shell's clock 61 s on: the one turn still starts all 3. ISSUESAT is the
# issue read's time as run() set it before the fix: with it unset, the old age stop read the current clock and never fired.
t_turnslowpicks() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh')" 4
  turnrun 'ISSUESAT=$SECONDS
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; SECONDS=$((SECONDS + 61)); return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 4 " ] \
    || fail "one turn with 3 free slots, #2 to #4 queued and picks of 61 s each on the shell's clock did not start #2, #3 and #4: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug (issue 1874): a further pick of the turn judged #3 beside #1 alone and started it beside #2, which changes the
# same file. Bug (issue 1906): with one call a turn, #3 must be judged against #2, queued before it in the same call.
# The model answers that #3 waits on #2 when both are queued in the call: #3 gets `Depends on: #2` and only #2 starts.
t_turnsamefile() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change f() in x.sh' 'Change f() in x.sh too')"
  ghedits
  export CONVEYOR_OVERLAP_CMD='p=$(cat); echo call >> "$STUB/calls"; if sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p" | grep -q "^#2 " && sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p" | grep -q "^#3 "; then echo "#3 DEPENDS #2: x.sh"; else echo NONE; fi'
  turnrun
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 " ] \
    || fail "one turn with #2 and #3 queued on the same file started other than #2 alone: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(jq -r '.[] | select(.number == 3) | .body' "$STUB/issues.json")" = $'Change f() in x.sh too\nDepends on: #2' ] \
    || fail "#3 did not get Depends on: #2: $(jq -c '.[] | select(.number == 3)' "$STUB/issues.json")"
  [ "$(wc -l < "$STUB/calls")" = 1 ] || fail "the turn made $(wc -l < "$STUB/calls") same-file calls, not one"
}
# Bug (issue 1874): a turn whose pick after its first start found the loop's code stale picked again, or ended as a
# turn that started nothing (the loop then waits before it restarts). It stops picking, with status 2: run() starts the
# next turn at once, which restarts on the new code as a stale pick did before. The code goes stale as the first pick
# returns, before turnpicks() asks for the next one. Bug (issue 2565): that stop holds only while the restart is not
# due by its rule (turndue() leaves due empty): here a loop from an install whose pinned commit's install is not there
# yet. A turn that picked on past such a stale answer would start a card on code the loop may not pick on. Bug (issue
# 2566): the turn line did not say the picks stopped there (end stale).
t_turnstale() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh')"
  turnrun "$turnline"'stale() { [ -e "$T/$CASE/stale" ]; }; FOLLOW=""; enginepin() { printf -v "$1" %s 0123456789012345678901234567890123456789; }; installed() { return 1; }
    eval "$(declare -f turndue | sed "1s/^turndue /realturndue /")"; turndue() { realturndue; echo "due [$due]" >> "$T/$CASE/picks"; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; echo pick >> "$T/$CASE/picks"; realturnpick; r=$?; : > "$T/$CASE/stale"; return $r; }'
  grep -qx 'status 2' "$T/$CASE/run.out" && [ "$(started)" = "2 " ] && [ "$(tr '\n' ' ' < "$T/$CASE/picks")" = "pick pick due [] " ] \
    || fail "a turn that found the code stale after its first start, with no install of the pinned commit (due left empty), did not stop there with status 2: started $(started), picks and due: $(tr '\n' ' ' < "$T/$CASE/picks" 2>&1); $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "stale " ] || fail "the turn that stopped on a stale pick did not write one turn line with end stale: ends $(turnend)"
}
# Bug (issue 2565): a `serve` from an install (FOLLOW empty) whose code went stale during a turn, with its pinned
# commit's install there and verified (installed() and machined() say yes), ended the turn as a loop with no install
# does; the next turn then picked on the same stale code. turndue() sets due to the pin's conveyor.sh, and turnpicked()
# picks again in the same turn: with cap 3 and #1 in flight, the turn starts #2 and #3. Catches a turnpicked() that
# retries only for a loop from its checkout (FOLLOW set).
t_turnstalepin() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 3
  local pin=0123456789012345678901234567890123456789
  turnrun 'stale() { [ -e "$T/$CASE/stale" ]; }; FOLLOW=""; enginepin() { printf -v "$1" %s '"$pin"'; }
    installed() { [ "$1" = '"$pin"' ] && [ "$2" = ro ]; }; machined() { [ "$1" = "$VERSIONS/'"$pin"'/conveyor/conveyor.sh" ]; }
    eval "$(declare -f turndue | sed "1s/^turndue /realturndue /")"; turndue() { realturndue; echo "due [$due]" >> "$T/$CASE/picks"; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; echo pick >> "$T/$CASE/picks"; realturnpick; r=$?; : > "$T/$CASE/stale"; return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 " ] && grep -qx "due \[/.*/$pin/conveyor/conveyor\.sh\]" "$T/$CASE/picks" \
    || fail "a serve from an install whose code went stale after the turn's first start, with the pinned commit installed and verified, did not start #3 in the same turn on the pin's conveyor.sh: started $(started), picks and due: $(tr '\n' ' ' < "$T/$CASE/picks" 2>&1); $(cat "$T/$CASE/run.out")"
}
# Bug caught (issue 2689): a wake while turndue() verified the pin, after a stale answer, ended the turn, so #3, on
# the turn's plan, waited for the next turn with a slot free. A wake has the turn start the rest of its plan, and no
# new plan from the turn's old issue list. As t_turnstalepin, with a wake during turndue(): the turn starts #3 on its
# one plan, and ends full.
t_turnstalewake() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 3
  local pin=0123456789012345678901234567890123456789
  turnrun "$turnline$turncount"'
    stale() { [ -e "$T/$CASE/stale" ]; }; FOLLOW=""; enginepin() { printf -v "$1" %s '"$pin"'; }
    installed() { [ "$1" = '"$pin"' ] && [ "$2" = ro ]; }; machined() { [ "$1" = "$VERSIONS/'"$pin"'/conveyor/conveyor.sh" ]; }
    eval "$(declare -f turndue | sed "1s/^turndue /realturndue /")"; turndue() { realturndue; nudged=${nudged:-0}1; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; : > "$T/$CASE/stale"; return $r; }'
  [ "$(started)" = "check 2 3 " ] && [ "$(plans)" = 1 ] && [ "$(turnend)" = "full " ] \
    || fail "a wake while turndue() verified the pin did not have the turn's pick again after its stale answer start #3 on its one plan: started $(started), $(plans) plans, ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Bug (issue 2565): engine code that landed in the checkout of a `serve` loop run from it (FOLLOW) during a turn made
# the turn's next pick answer stale and end the turn; the next turn then set due and picked on the same stale code
# anyway, after its start-up (85 to 145 s more for the free slots). The checkout's HEAD moves to a commit that changes
# an engine file as the first pick returns; with cap 3 and #1 in flight (two free slots), the same turn starts #2 and
# #3, its picks on the stale code as the next turn's would be (due: the checkout's conveyor.sh).
t_turnstaledue() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 3
  local ck=$T/$CASE/checkout
  mkdir -p "$ck/conveyor" && git init -q "$ck" && echo a > "$ck/conveyor/x.sh" && git -C "$ck" add -A && git -C "$ck" commit -qm A \
    || fail "the checkout was not made"
  turnrun 'HERE='"$ck"'/conveyor FOLLOW=serve RAN=$(git -C "$HERE" rev-parse HEAD)
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; echo pick >> "$T/$CASE/picks"; realturnpick; r=$?; [ -e "$T/$CASE/landed" ] || { : > "$T/$CASE/landed"
      echo b > "$HERE/x.sh" && git -C "$HERE" commit -qam B || echo "the engine commit was not made"; }; return $r; }
    trap '\''echo "due [${due:-}]"'\'' EXIT'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 " ] && grep -qxF "due [$ck/conveyor/conveyor.sh]" "$T/$CASE/run.out" \
    || fail "a serve from its checkout whose HEAD moved to an engine commit after the turn's first start did not start #3 in the same turn on the stale code: started $(started), $(wc -l < "$T/$CASE/picks" 2>&1) picks; $(cat "$T/$CASE/run.out")"
}
# Bug (issue 2095): a turn filled every free slot from the issues it read once at its start, so an issue filed and
# released while its picks ran (about a minute each) waited for the whole fill. #1 is in flight, #2 queued; after the
# first pick starts #2, as the turn reads the card records again (stdbkeeps), #4 is filed and released: the real
# release wakes the loop (wakeloop(), a URG to run()'s trap). The turn's one pick after it commits on the turn's plan
# alone (issue 2689), which has no #4, and run() starts the next turn at once (no turnwait()), whose real turnask()
# reads the issues again: it starts #4. run() is called whole, with the turn's other steps as stubs: a call of
# turnpicks() alone cannot show that the next turn reads the issues with no wait.
t_turnfresh() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')"
  loop control hold 4 > /dev/null || fail "control hold 4 was refused"
  issue 4 2026-01-04 | jq -c '.body = "Change d() in d.sh"' > "$STUB/issue4.json"
  # The stubs' counters are named apart from run()'s own locals, which would hide them.
  fx_in 'cardrun() { echo "$2" >> "$T/$CASE/started"; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"; eval "$(declare -f stdbkeeps | sed "1s/^stdbkeeps /realstdbkeeps /")"
    turnpick() { echo pick >> "$T/$CASE/picks"; realturnpick; }
    stdbkeeps() { realstdbkeeps; grep -qx pick "$T/$CASE/picks" 2>/dev/null && [ ! -e "$T/$CASE/filed" ] || return 0; : > "$T/$CASE/filed"
      jq -c --slurpfile n "$STUB/issue4.json" ". + \$n" "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json"
      bash "$SRC/conveyor.sh" control release 4 > /dev/null || echo "release 4 was refused"; }
    tfturns=0; turnopen() { tfturns=$((tfturns + 1)); echo turn >> "$T/$CASE/picks"; [ "$tfturns" != 2 ] || echo "turn 2 began; waited: ${tfwaited:-no}"
      [ "$tfturns" -le 2 ] || exit 0; stdbkeeps; ctl=$(ctl); cap=$(jq .cap <<<"$ctl"); pct="" now=running why="" nopack="" nocli="" mhold="" guard=""; }
    turncount() { building=$(($(cat "$T/$CASE/started" 2>/dev/null | wc -l) + 1)); inuse=$building RUNNING=$building running=$building; }
    turnwait() { tfwaited=yes; }; turnended() { :; }; turnside() { :; }; archiverun() { :; }; runends() { return 1; }; speedretry() { :; }
    # The loop runs in the subshell of fx_in, where $$ (what sayself() records) is the runner: the record names this shell, so the release wakes run() itself.
    sayself() { local p=$BASHPID; jq -cn --argjson p "$p" --arg t "$(p_started "$p")" "{pid: \$p, started: \$t}" > "$SAYS"; }
    POLL=0 IDLE=0 run "" serve'
  [ "$(sed -n '2,/^turn$/p' "$T/$CASE/picks" 2>/dev/null | tr '\n' ' ')" = "pick pick turn " ] \
    || fail "the turn woken by the release of #4, filed during its picks, did not make its one pick on its plan and end; turns and picks: $(tr '\n' ' ' < "$T/$CASE/picks" 2>&1); $(cat "$T/$CASE/run.out")"
  grep -qx 'turn 2 began; waited: no' "$T/$CASE/run.out" && [ "$(started)" = "2 4 " ] \
    || fail "run() did not start the next turn at once, or that turn did not read the issues again and start #4: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug (issue 2689): a wake (wakeloop(): a release, a hold, an order, a card's end) after a turn began its issue read
# ended the slot fill, so with 5 slots free and 5 cards on the turn's plan the turn started 1 or 2 and the others
# waited for the next turn's reads (about a minute each). A wake after the read now has the turn start the rest of
# its plan, with no new plan (PLANONLY, pick(), lib/pickplan.sh); one from before the read (nudged, run()'s URG trap,
# counts the wakes) is no wake of this turn. Cap 6, #1 in flight, #2 to #6 queued on their own files: a wake comes in
# the second of the read, before it, and another as the turn reads the records (stdbkeeps) after its second pick. The
# turn starts all 5 on its one plan and one same-file check, and ends full.
t_turnnudged() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh' 'Change e() in e.sh' 'Change f() in f.sh')" 6
  turnrun "$turnline$turncount"'
    SECONDS=100 nudged=100 tnkeeps=0
    eval "$(declare -f stdbkeeps | sed "1s/^stdbkeeps /realstdbkeeps /")"
    stdbkeeps() { realstdbkeeps; tnkeeps=$((tnkeeps + 1)); [ "$tnkeeps" != 3 ] || nudged=$((nudged + 1)); }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 2 3 4 5 6 " ] && [ "$(plans)" = 1 ] \
    || fail "a turn with 5 free slots and #2 to #6 on its plan, woken after its second pick, did not start all 5 on one plan and one check: started $(started), $(plans) plans; $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "full " ] || fail "the turn that filled its 5 free slots after a wake did not write one turn line with end full: ends $(turnend)"
}
# Bug (issue 2689): a `control now` during a turn's pick passed over the turn's planned cards: its commit refused to
# pick below the now card (nowjoined()), and the commit after it found the record's startSeen grown by the issue now
# released ("a rule of the control record changed"), so the turn ended with slots free. Cap 6, #1 in flight, #2 to #4
# queued and #5 held; between the first pick's plan and its commit, `control now 5` releases #5 and wakes the loop. The
# turn starts #5 (its now pick), then #2, #3 and #4 on its plan, and passes none over.
t_turnnowplan() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh' 'Change e() in e.sh')" 6
  loop control hold 5 > /dev/null || fail "control hold 5 was refused"
  turnrun "$turnline"'eval "$(declare -f pickrun | sed "1s/^pickrun /realpickrun /")"
    pickrun() { local r; realpickrun "$@"; r=$?; [ "${PICKPASS:-}" = plan ] && [ ! -e "$T/$CASE/nowed" ] || return $r
      : > "$T/$CASE/nowed"; bash "$SRC/conveyor.sh" control now 5 > /dev/null || echo "control now 5 was refused" >&2; return $r; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; [ ! -e "$T/$CASE/nowed" ] || [ -e "$T/$CASE/woke" ] || { : > "$T/$CASE/woke"; nudged=$((${nudged:-0} + 1)); }; return $r; }'
  [ "$(started)" = "5 2 3 4 " ] && ! grep -q 'passed over\|was refused' "$T/$CASE/run.out" \
    || fail "a turn given control now 5 between its first plan and its commit did not start #5, then #2, #3 and #4 of its plan, with none passed over: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "wake " ] || fail "the turn woken by control now, whose plan then ran out with a slot free, did not write end wake: ends $(turnend)"
}
# Bug (issue 2095 review): run()'s URG trap must count each wake (nudged), as turnpicks() compares the count with the
# one at the turn's issue read (ISSUESWOKE). A trap that set nudged=1 ended a fill at the first wake alone: a turn that
# began after a wake, with no turnwait() to clear it, read ISSUESWOKE=1, and its own wake left nudged at 1. Each turn
# here gets a real URG, sent to the loop's own shell after its first pick, with #2 and #3 queued: turn 1 starts #2,
# then #3 on its plan (issue 2689) and ends wake; turn 2 (at once, with no wait) finds nothing, makes its one pick on
# its plan after the wake, and ends wake too (a trap that missed its wake ends it empty, with no such pick). run() is
# called whole, with the turn's other steps as stubs: only the real run() sets the trap, and only its next turn shows
# the count the wake left.
t_turnwoke() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')"
  # The stubs' counter is named apart from run()'s own locals, which would hide it.
  fx_in 'cardrun() { echo "$2" >> "$T/$CASE/started"; }
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; echo pick >> "$T/$CASE/picks"; realturnpick; r=$?; [ "$(tail -n 2 "$T/$CASE/picks" | tr "\n" " ")" != "turn pick " ] || kill -URG "$BASHPID"; return $r; }
    twturns=0; turnopen() { twturns=$((twturns + 1)); echo turn >> "$T/$CASE/picks"; [ "$twturns" -le 2 ] || exit 0
      stdbkeeps; ctl=$(ctl); cap=$(jq .cap <<<"$ctl"); pct="" now=running why="" nopack="" nocli="" mhold="" guard="" new="" idles=0; }
    turncount() { building=$(($(cat "$T/$CASE/started" 2>/dev/null | wc -l) + 1)); inuse=$building RUNNING=$building running=$building; }
    turnwait() { echo wait >> "$T/$CASE/picks"; }; turnended() { :; }; turnside() { :; }; archiverun() { :; }; runends() { return 1; }; sayself() { :; }; speedretry() { :; }
    POLL=0 IDLE=0 run "" serve'
  [ "$(started)" = "2 3 " ] && [ "$(tr '\n' ' ' < "$T/$CASE/picks" 2>&1)" = "turn pick pick pick turn pick pick wait turn " ] \
    || fail "two turns, each sent a real URG after its first pick, did not start #2 and #3 in turn 1, go on to turn 2 at once, and make turn 2's pick on its plan after its wake: started $(started); turns and picks: $(tr '\n' ' ' < "$T/$CASE/picks" 2>&1); $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "wake wake " ] || fail "the two turns, each woken after its first pick, did not each write end wake: ends $(turnend)"
}
# Bug (issue 1874): run() sent a stale result of a later pick (turnpicks() status 2) down the path of a turn that
# picked nothing, so the loop waited (turnwait(), POLL or IDLE seconds) before the turn that restarts it. It starts
# the next turn at once. The turn's other steps are stubs: only run()'s choice after turnpicks() is under test, and
# the second turnopen() says whether the loop waited before it.
t_turnstalerun() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')"
  # The stubs' counters are named apart from run()'s own locals (n, t, w), which would hide them.
  fx_in 'tsrpicks=0; turnpick() { tsrpicks=$((tsrpicks + 1)); [ "$tsrpicks" = 1 ] || return 2; }
    tsrturns=0; turnopen() { tsrturns=$((tsrturns + 1)); [ "$tsrturns" = 1 ] || { echo "turn 2 began; waited: ${tsrwaited:-no}"; exit 0; }; }
    turnwait() { tsrwaited=yes; }; turnended() { :; }; turnside() { :; }; turncount() { building=1 inuse=1 RUNNING=1 running=1; }
    archiverun() { :; }; turnask() { asking=1; }; runends() { return 1; }; sayself() { :; }; speedretry() { :; }
    POLL=0 IDLE=0 run "" serve'
  grep -qx 'turn 2 began; waited: no' "$T/$CASE/run.out" \
    || fail "run() did not start the next turn at once after the second pick of the turn found the code stale: $(cat "$T/$CASE/run.out")"
}
# Bug (issue 1992): loop.json was written only by the turn's count (turncount()), before its picks, so the cards a
# turn started were left out of it until the next turn, POLL or IDLE seconds later, and the Board and the Foreman read
# 0 building meanwhile. Cap 3, an empty belt and #1 to #3 queued: the real picks start all 3 in one turn, and
# loop.json read as the next turn opens (before its count) gives 3 building, none waiting and the 3 cards. The turn's
# other steps are stubs; the count says 0 building, as it did before the picks.
t_turnsaypicks() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 3
  : > "$ST/cards.jsonl"
  # The stubs' counter is named apart from run()'s own locals, which would hide it. Each card stands as a sleep that the
  # case ends with the turn: its job must still run for cardsrun() to count it.
  fx_in "$(cat <<'EOF'
  cardrun() { echo "$2" >> "$T/$CASE/started"; exec sleep 30; } # sleep: a card that still builds, ended with the turn
  tspturns=0; turnopen() { tspturns=$((tspturns + 1)); [ "$tspturns" = 1 ] || { jq -c '{building, waiting, running, cards: [.cards[] | sub(".*-"; "")]}' "$SAYS"; kill $(jobs -p) 2>/dev/null; exit 0; }
    stdbkeeps; ctl=$(ctl); cap=$(jq .cap <<<"$ctl"); pct="" now=running why=""; }
  turnwait() { :; }; turnended() { :; }; turnside() { :; }; turncount() { cardsrun; building=0 idles=0 inuse=0 RUNNING=0 rev=0 tst=0; turnsay; }
  archiverun() { :; }; turnask() { asking=1 urgent="" red="" redtc="" issues=$(cat "$STUB/issues.json"); }; runends() { return 1; }; sayself() { :; }; speedretry() { :; }
  POLL=0 IDLE=0 run "" serve
EOF
)"
  [ "$(started)" = "1 2 3 " ] || fail "one turn with a cap of 3, an empty belt and #1 to #3 queued did not start #1 to #3: started $(started); $(cat "$T/$CASE/run.out")"
  grep -qxF '{"building":3,"waiting":0,"running":3,"cards":["1","2","3"]}' "$T/$CASE/run.out" \
    || fail "after a turn that picked #1 to #3 into 3 empty slots, loop.json as the next turn opened did not give 3 building, none waiting and the 3 cards: $(cat "$T/$CASE/run.out")"
}
# Bug (issue 1874, review): a later pick of the turn read the cap the turn began with, so a `control cap 2` set after
# the first start let the turn fill the belt to the old cap of 5. The cap is set to 2 as the first pick returns: with
# #1 and #2 on the belt, the turn starts no more.
t_turncap() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh')"
  turnrun 'eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; jq -c ".cap = 2" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"; return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 " ] \
    || fail "a turn whose cap was set to 2 after its first start (#1 and #2 then on the belt) started other than #2 alone: started $(started); $(cat "$T/$CASE/run.out")"
}
# A review follow-up (a card with no GitHub issue) that the pick's commit takes once, at the first pick of the turn,
# ahead of the queue as pick() asks it; cardrun notes its issue, 0. The commit takes it from the plan's reading
# (tcplanned(), lib/pickplan.sh), not from testpick(), so that is the stand-in; a look (TCPROBE) gets none. Its entry
# list only has to be there for pick() to ask.
turnfollowup='mkdir -p "${TACARDS%/*}" && echo "[]" > "$TACARDS"; tcplanned() { [ -z "${TCPROBE:-}" ] && [ ! -e "$T/$CASE/fu" ] || return 0; : > "$T/$CASE/fu"; echo "c9-fu 0 false"; }'
# Bug (issue 2031): a follow-up started in a turn took one off the count of judged issues (OVLN, overlap()), which it
# was never one of, so with one issue queued the turn started the follow-up and no issue though the belt had room. With
# room for 2 cards (#1 in flight, cap 3), one turn starts the follow-up and #2.
t_turnfollowup() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 3
  turnrun "$turnfollowup"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "0 2 " ] \
    || fail "one turn with room for 2, a ready follow-up and #2 queued did not start the follow-up and #2: started $(started); $(cat "$T/$CASE/run.out")"
}
# With room for 1 card (#1 in flight, cap 2) the follow-up still takes the one slot under the cap: #2 waits.
t_turnfollowupcap() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 2
  turnrun "$turnfollowup"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "0 " ] \
    || fail "one turn with room for 1, a ready follow-up and #2 queued started other than the follow-up alone: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a turn that started more issues than the same-file check judged (OVLN) started one never judged
# beside the others; and (issue 2564) a turn ended once its judged issues had started, with slots free. Room for 1
# (cap 2) judges #2 alone; the cap is raised to 3 after each start, so a slot is free after #2: the turn asks the
# model about #3 (the stub notes each issue it is asked about, beside the starts) before it starts it.
t_turnjudgedcount() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 2
  export CONVEYOR_OVERLAP_CMD='p=$(cat); sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p" | grep -oE "^#[0-9]+" | sed "s/^/judged /" >> "$STUB/../started"; echo NONE'
  turnrun 'eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; jq -c ".cap = 3" "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"; return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "judged #2 2 judged #3 3 " ] \
    || fail "one turn that judged #2 alone (room for 1, cap raised to 3 after each start) did not ask the model about #2, start it, ask about #3, then start #3: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug (issue 2031, review): the follow-up a turn started took a lane, so the next pick's free lane started an issue the
# same-file check never judged. Lanes [issue], [followup, test], [followup, test], [issue] at cap 4, #1 on Card 1, a
# ready review follow-up (the real testpick() and its entry), the flaky-test #2 queued before the plain #3: the first
# check judges #3 alone, as Cards 2 and 3 go to the follow-up. After the follow-up starts on Card 2, Card 3 starts #2:
# the turn judges again, #2 with #3, before it starts #2 on Card 3 and #3 on Card 4.
t_turnfollowuplanes() {
  fulanes "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 4 '[["issue"], ["followup", "test"], ["followup", "test"], ["issue"]]'
  furun
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "0 2 3 " ] \
    || fail "one turn with lanes [issue] [followup,test] [followup,test] [issue], #1 on Card 1, a ready follow-up, #2 (flaky test) and #3 queued did not start the follow-up, #2 and #3: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/calls" 2>/dev/null)" = $'#3 \n#2 #3 ' ] \
    || fail "the turn did not judge #3, then #2 with #3 after the follow-up took Card 2; its same-file calls, one a line: $(cat "$STUB/calls" 2>/dev/null)"
  [ "$(st 'select(.step == "picked" and .issue != 1) | "\(.issue):\(.lane)"' | tr '\n' ' ')" = "0:2 2:3 3:4 " ] \
    || fail "the cards did not start on their lanes (follow-up Card 2, #2 Card 3, #3 Card 4): $(st 'select(.step == "picked") | "\(.issue):\(.lane)"' | tr '\n' ' ')"
}
# Bug (follow-up of issue 2031, review): when no issue fitted a free lane before the follow-up started (the free lanes
# all took the follow-up kind), the check judged nothing and left its count empty, and the empty count kept the turn
# from judging again: the next free lane started the flaky-test #2 unjudged. Lanes [issue], [followup, test],
# [followup, test] at cap 3, #1 on Card 1, a ready follow-up and #2 alone queued: the turn judges #2 after the
# follow-up takes Card 2, before it starts #2 on Card 3.
t_turnfollowupnofit() {
  fulanes "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 3 '[["issue"], ["followup", "test"], ["followup", "test"]]'
  furun
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "0 2 " ] \
    || fail "one turn with lanes [issue] [followup,test] [followup,test], #1 on Card 1, a ready follow-up and #2 (flaky test) queued did not start the follow-up and #2: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/calls" 2>/dev/null)" = '#2 ' ] \
    || fail "the turn did not judge #2 after the follow-up took Card 2; its same-file calls, one a line: $(cat "$STUB/calls" 2>/dev/null)"
  [ "$(st 'select(.step == "picked" and .issue != 1) | "\(.issue):\(.lane)"' | tr '\n' ' ')" = "0:2 2:3 " ] \
    || fail "the cards did not start on their lanes (follow-up Card 2, #2 Card 3): $(st 'select(.step == "picked") | "\(.issue):\(.lane)"' | tr '\n' ' ')"
}
# fulanes <issues json> <cap> <lanes json>: the follow-up lanes cases' belt. #1 on Card 1, the lanes, #2 retitled as a
# flaky test (a test lane takes it), a ready review follow-up (the real testpick() and its entry), and a same-file
# check stub that writes the issues it judges, one call a line, and answers NONE.
fulanes() {
  turnsetup "$(jq -c '.[1].title = "Flaky test: a.test.sh fails at random"' <<<"$1")" "$2"
  jq -c '.lane = 1' "$ST/cards.jsonl" > "$ST/cards.new" && mv "$ST/cards.new" "$ST/cards.jsonl" \
    && jq -c --argjson l "$3" '.lanes = $l' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" \
    && mkdir -p "$ST/testactions" && jq -cn '{cards: [{title: "Review follow-up of #1", body: "Fix it.", label: "Review follow-up of #1", labels: ["conveyor-followup"], time: "2026-11-01T00:00:02Z", id: "c20261101T000002-p-0", card: null}]}' > "$ST/testactions/cards.json" \
    || fail "the lanes, #1's lane or the follow-up's entry could not be written"
  export CONVEYOR_OVERLAP_CMD='p=$(cat); sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/calls"; echo >> "$STUB/calls"; echo NONE'
}
# furun: one turn of the loop for the follow-up lanes cases. The follow-up's card stays live while the turn picks, as a
# card that builds does (lanestaken() asks kill -0), and ends with the turn: it is killed as the turn's picks return,
# not waited on.
furun() { # [<commands>]
  local live='exec sleep 30' # sleep: the follow-up still builds while the turn picks
  turnrun "${1:-}"'
    cardrun() { echo "$2" >> "$T/$CASE/started"; [ "$2" != 0 ] || '"$live"'; }
    eval "$(declare -f turnpicks | sed "1s/^turnpicks /furunturnpicks /")"
    turnpicks() { local r; furunturnpicks; r=$?; kill $(jobs -p) 2>/dev/null; return $r; }'
} # furunturnpicks: its own name, as $turnline's wrapper (realturnpicks) may come first
# Bug (issue 1874, review): a later pick of the turn passed over the hold of an API-side error (apifresh()), which
# only turnask() read: a session that met a 429 after the first start, and wrote APIERR, did not stop the turn taking
# more issues during the outage. The error is written as the first pick returns: the turn starts no more. Bug (issue
# 2566): the turn line did not say the error stopped the picks (end api).
t_turnapierr() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh' 'Change d() in d.sh')"
  turnrun "$turnline"'eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; echo $(($(date +%s) + 600)) > "$APIERR"; return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 " ] \
    || fail "a turn whose session wrote a fresh API-side error after its first start started other than #2 alone: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "api " ] || fail "the turn held by a fresh API-side error after its first start did not write one turn line with end api: ends $(turnend)"
}
# Bug (issue 1874): a pick with the lanes read the queue twice under the records' lock (upnext(): once for lanequeue(),
# once for its own pick), 5 to 7 s each on a busy belt. A stub of upread(), upnext()'s reading of the queue, logs each
# reading: one pick of #5 with a lane that has kinds reads it once.
t_pickupnext() {
  setup "[$(issue 5 2026-01-01)]"
  : > "$ST/cards.jsonl"
  jq -c '.cap = 2 | .lanes = [[], ["test"]]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  fx_in 'eval "$(declare -f upread | sed "1s/^upread /realupread /")"; upread() { echo read >> "$T/$CASE/reads"; realupread "$@"; }
    LANESHELD="[]" pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "picked") | .issue')" = 5 ] || fail "the pick with a lane of kinds did not pick #5 (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$T/$CASE/reads")" = 1 ] || fail "one pick read the queue $(wc -l < "$T/$CASE/reads") times, not once: $(cat "$T/$CASE/run.out")"
}
# turnnoissue <n>: <n> ready review follow-ups of #1 (cards with no GitHub issue, c20261101T00000<i>-p-0 queued in that
# order) in the Tests page's record, for the real testpick() to pick, one a pick.
turnnoissue() {
  mkdir -p "$ST/testactions" && jq -cn --argjson n "$1" '{cards: [range(1; $n + 1) | {title: "Review follow-up \(.) of #1", body: "Fix it.",
    label: "Review follow-up of #1", labels: ["conveyor-followup"], time: "2026-11-01T00:00:0\(.)Z", id: "c20261101T00000\(.)-p-0", card: null}]}' > "$ST/testactions/cards.json" \
    || fail "the follow-ups' entries could not be written"
}
# The shared plan cases' counters: pickrun() writes each plan it makes (PICKPASS plan) to plans, and overlap() writes
# check to started at each run, beside the cards cardrun starts.
turncount='eval "$(declare -f pickrun | sed "1s/^pickrun /realpickrun /")"; pickrun() { [ "${PICKPASS:-}" != plan ] || echo plan >> "$T/$CASE/plans"; realpickrun "$@"; }
  eval "$(declare -f overlap | sed "1s/^overlap /realoverlap /")"; overlap() { echo check >> "$T/$CASE/started"; realoverlap "$@"; }'
plans() { wc -l < "$T/$CASE/plans" 2>/dev/null || echo 0; }
fupicked() { st 'select(.step == "picked" and .issue == 0) | .card' | tr '\n' ' '; } # the picked cards with no GitHub issue, in order
# Bug it catches: each pick of a turn made its own plan (all its GitHub reads, outside the lock), so each card of a
# burst waited a whole plan. With 4 free slots (cap 5, #1 in flight) and 4 ready cards with no GitHub issue, the turn
# plans once and starts all 4, and runs the same-file check once, before the first.
t_turnoneplan() {
  turnsetup "$(turnissues 'Change a() in a.sh')"
  turnnoissue 4
  turnrun "$turncount"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 0 0 0 0 " ] \
    || fail "one turn with 4 free slots and 4 ready cards with no GitHub issue did not check once and start all 4: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(fupicked)" = "c20261101T000001-p-0 c20261101T000002-p-0 c20261101T000003-p-0 c20261101T000004-p-0 " ] \
    || fail "the turn's picked lines are not those of the 4 follow-ups in queue order: $(fupicked)"
  [ "$(plans)" = 1 ] || fail "the turn that started 4 cards with no GitHub issue made $(plans) plans, not 1: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: after a card with no GitHub issue started, a pick with no next card at all (no such card, no issue
# queued) still ran the same-file check. Cap 3 (room for 2), #1 in flight, one ready follow-up and no queued issue:
# the turn checks once, starts the follow-up, and ends with no second check. Bug (issue 2566): the turn line did not
# say the queue had no next card (end empty).
t_turnnonenext() {
  turnsetup "$(turnissues 'Change a() in a.sh')" 3
  turnnoissue 1
  turnrun "$turnline$turncount"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 0 " ] \
    || fail "one turn with room for 2, one ready follow-up and no queued issue did not check once and start the follow-up alone: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(turnend)" = "empty " ] || fail "the turn whose queue had nothing after its one follow-up did not write one turn line with end empty: ends $(turnend)"
}
# Bug it catches: the same-file check's `Depends on` line, written during the turn, changed the open issues the pick
# was given, so the next pick threw the turn's plan away and planned again. The lanes of t_turnfollowuplanes with #2
# and #3 on the same file: after the follow-up takes Card 2, the check judges #2 with #3 and gives #3 `Depends on: #2`;
# #2 then starts on the turn's one plan.
t_turndepplan() {
  fulanes "$(turnissues 'Change a() in a.sh' 'Change f() in x.sh' 'Change f() in x.sh too')" 4 '[["issue"], ["followup", "test"], ["followup", "test"], ["issue"]]'
  ghedits
  export CONVEYOR_OVERLAP_CMD='p=$(cat); if sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" <<<"$p" | grep -q "^#2 "; then echo "#3 DEPENDS #2: x.sh"; else echo NONE; fi'
  furun "$turnline$turncount"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 0 check 2 " ] \
    || fail "one turn with lanes, a ready follow-up and #2 and #3 on the same file did not check, start the follow-up, check, then start #2 alone: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(jq -r '.[] | select(.number == 3) | .body' "$STUB/issues.json")" = $'Change f() in x.sh too\nDepends on: #2' ] \
    || fail "#3 did not get Depends on: #2: $(jq -c '.[] | select(.number == 3)' "$STUB/issues.json")"
  [ "$(plans)" = 1 ] || fail "the turn whose check added Depends on: #2 to #3 made $(plans) plans, not 1: $(cat "$T/$CASE/run.out")"
  # Bug it catches: the check's Depends on line is what left #3 out, but the pick said nothing, so the turn ended none.
  [ "$(turnend)" = "judged " ] || fail "the turn the same-file check stopped (#3 now waits on #2) did not end judged: ends $(turnend)"
}
# Bug it catches: after a card with no GitHub issue started, the next pick ran the same-file check again (overlap())
# even when the next card had no GitHub issue either. Cap 4, #1 in flight, 2 ready cards with no GitHub issue and #2
# queued: the check runs before the first card, not before the second (no issue next), and again before #2 (an issue).
t_turnnoissuecheck() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 4
  turnnoissue 2
  turnrun "$turncount"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 0 0 check 2 " ] \
    || fail "one turn with room for 3, 2 ready cards with no GitHub issue and #2 queued did not check, start both cards, check, then start #2: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug it catches (issue 2564): once the last issue the same-file check judged had started (OVLN 0), the turn picked
# nothing more, so cards with no GitHub issue waited a turn with slots free. Cap 4 (room for 3), #1 in flight, #2 first
# in the control record's order, 2 ready cards with no GitHub issue after it: one turn checks, starts #2, then both.
t_turnissuefirst() {
  issuefirst
  turnrun "$turncount"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 2 0 0 " ] \
    || fail "one turn with room for 3, #2 first in the order and 2 ready cards with no GitHub issue did not check, start #2, then both cards: started $(started); $(cat "$T/$CASE/run.out")"
}
# Bug it catches (issue 2564): the same stop in a turn with no shared plan (a release run under way, the release lock
# held: each pick plans its own and judges again after each start). The belt of t_turnissuefirst: the turn checks,
# starts #2, then checks before each card with no GitHub issue (no issue queued, so nothing to judge) and starts both.
t_turnissuefirstrel() {
  issuefirst
  turnrun "$turncount"'
    mkdir -p "$CARDS/release" && exec 7>>"$CARDS/release/lock" && flock 7 || exit 1'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 2 check 0 check 0 " ] \
    || fail "a release-run turn with room for 3, #2 first in the order and 2 ready cards with no GitHub issue did not start #2, then both cards, each after a check: started $(started); $(cat "$T/$CASE/run.out")"
}
# issuefirst: the belt of the issue-first cases. Cap 4 (room for 3), #1 in flight, #2 first in the control record's
# order, 2 ready cards with no GitHub issue after it, and the same-file check stub of turnsetup (NONE).
issuefirst() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 4
  turnnoissue 2
  jq -c '.order = [2]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
}
# Bug it catches: a turn that began while a release run was under way (the release lock held) shared one plan and
# skipped the same-file check after a card with no GitHub issue, against the release turn's own rules. The setup of
# t_turnnoissuecheck, with the lock held: each pick plans its own, and the check runs again after each such card.
t_turnrelplan() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 4
  turnnoissue 2
  turnrun "$turncount"'
    mkdir -p "$CARDS/release" && exec 7>>"$CARDS/release/lock" && flock 7 || exit 1'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "check 0 check 0 check 2 " ] \
    || fail "a release-run turn with room for 3, 2 ready cards with no GitHub issue and #2 queued did not check before each start: started $(started); $(cat "$T/$CASE/run.out")"
  [ "$(plans)" = 3 ] || fail "a release-run turn that started 3 cards made $(plans) plans, not one a pick: $(cat "$T/$CASE/run.out")"
}
# Bug it catches (issue 2566, review): a turn whose first pick found nothing ready (the regular pick's empty answer,
# with no card with no GitHub issue before it) wrote end none, so empty queues went uncounted. #1 in flight, no issue
# queued: the turn starts nothing, and its line ends empty.
t_turnendfirstempty() {
  turnsetup "$(turnissues 'Change a() in a.sh')" 3
  turnrun "$turnline"
  grep -qx 'status 1' "$T/$CASE/run.out" && [ ! -s "$T/$CASE/started" ] && [ "$(turnend)" = "empty " ] \
    || fail "a turn with room for 2 and no queued issue did not write one turn line with end empty: started $(started), ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Bug it catches (issue 2566, review): a turn whose same-file check left no judged issue to start (OVLN 0) wrote end
# none. #2 changes the file of #1, in flight; the check gives #2 `Depends on: #1`, so the turn starts nothing and its
# line ends judged.
t_turnendjudged() {
  turnsetup "$(turnissues 'Change f() in x.sh' 'Change f() in x.sh too')" 3
  ghedits
  export CONVEYOR_OVERLAP_CMD='cat > /dev/null; echo "#2 DEPENDS #1: x.sh"'
  turnrun "$turnline"
  grep -qx 'status 1' "$T/$CASE/run.out" && [ ! -s "$T/$CASE/started" ] && [ "$(turnend)" = "judged " ] \
    || fail "a turn whose same-file check gave its one queued issue a dependency did not write one turn line with end judged: started $(started), ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Bug it catches (issue 2566, review): a pick that said nothing for another reason than an empty queue (here a pause,
# as the day's spend limit pauses: pick() returns with no card) was logged empty with #2 ready. The real pick under a
# pause, #2 queued: the turn starts nothing, and its line ends none.
t_turnendnone() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh')" 3
  loop control pause > /dev/null || fail "control pause was refused"
  turnrun "$turnline"
  grep -qx 'status 1' "$T/$CASE/run.out" && [ ! -s "$T/$CASE/started" ] && [ "$(turnend)" = "none " ] \
    || fail "a paused turn with #2 ready did not write one turn line with end none: started $(started), ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: once the turn had started the last issue the same-file check judged (OVLN 0), a pick that then
# found nothing for a pause read since was logged judged, with a card with no GitHub issue ready. The belt of
# t_turnissuefirst; `control pause` runs once the pick that starts #2 ends, before the next pick reads the control
# record: the turn starts #2 alone, and its line ends none.
t_turnendpause() {
  issuefirst
  turnrun "$turnline"'
    eval "$(declare -f turnpick | sed "1s/^turnpick /realturnpick /")"
    turnpick() { local r; realturnpick; r=$?; [ "$r" != 0 ] || [ -n "${pausedonce:-}" ] || { pausedonce=1; loop control pause > /dev/null || exit 7; }; return $r; }'
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 " ] && [ "$(turnend)" = "none " ] \
    || fail "a turn that started #2, the last issue it judged, then read a pause with a card with no GitHub issue ready did not write one turn line with end none: started $(started), ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Lanes that take no "test" card (3 lanes of issue and followup, lend off), #1 in flight and no issue queued, two
# Tests page cards queued and, given <follow-up>, a review follow-up after them; one turn's picks.
unservedturn() { # [follow-up]
  turnsetup "$(turnissues 'Change a() in a.sh')" 3
  mkdir -p "$ST/testactions" && jq -cn --argjson f "$([ -n "${1:-}" ] && echo true || echo false)" '{cards: ([{file: "a.test.sh", title: "Split the test file a.test.sh", body: "Split it.", time: "2026-11-01T00:00:00Z", id: "c20261101T000000-p-0", card: null},
    {file: "b.test.sh", title: "Split the test file b.test.sh", body: "Split it.", time: "2026-11-01T00:00:01Z", id: "c20261101T000001-p-0", card: null}]
    + if $f then [{title: "Review follow-up of #1", body: "Fix it.", label: "Review follow-up of #1", labels: ["conveyor-followup"], time: "2026-11-01T00:00:02Z", id: "c20261101T000002-p-0", card: null}] else [] end)}' > "$ST/testactions/cards.json" \
    && jq -c '.lanes = [range(3) | ["issue", "followup"]] | .laneLend = false' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" \
    || fail "the Tests page cards or the lanes could not be written"
  turnrun "$turnline"
}
# Bug it catches: the pick that follows a card with no GitHub issue (NOISSUE) said empty when no lane took the Tests
# page cards left, as it read the GitHub issues alone: the turn starts the follow-up, and its line ends none.
t_turnendunserved() {
  unservedturn follow-up
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "0 " ] && [ "$(turnend)" = "none " ] \
    || fail "a turn whose lanes take a review follow-up but not the two Tests page cards queued did not start the follow-up and write end none: started $(started), ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the same in the regular pick at a turn's start, with the two Tests page cards the only entries: the
# turn starts nothing, and its line ends none.
t_turnendunservedfirst() {
  unservedturn
  grep -qx 'status 1' "$T/$CASE/run.out" && [ ! -s "$T/$CASE/started" ] && [ "$(turnend)" = "none " ] \
    || fail "a turn whose lanes take neither of the two Tests page cards queued, and no issue queued, did not write end none: started $(started), ends $(turnend); $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a pick of the now list (NOWONLY) committed on the plan a regular pick of the turn kept (PICKTURN),
# not on its own reads, or put its plan in that one's place. #3 in now; in one turn's folder, as turnpick() makes the
# picks: a regular pick (it plans, and starts #2), the now pick (it plans its own, and starts #3), and a regular pick
# again (it commits on the first plan, kept): 2 plans.
t_picknowplan() {
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')"
  jq -c '.now = [3]' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  fx_in "$turncount"'
    PICKTURN=$(mktemp -d) && issues=$(cat "$STUB/issues.json") && c=$(ctl) || exit 1
    pick "" "" "$issues" "$c"; NOWONLY=1 pick "" "" "$issues" "$c"; pick "" "" "$issues" "$c"; rm -rf "$PICKTURN"'
  [ "$(st 'select(.step == "picked" and .issue != 1) | .issue' | tr '\n' ' ')" = "2 3 " ] \
    || fail "the regular pick and the now pick (#3 in now) did not pick #2, then #3: $(st 'select(.step == "picked") | .issue' | tr '\n' ' '); $(cat "$T/$CASE/run.out")"
  [ "$(plans)" = 2 ] || fail "a regular pick, a now pick (NOWONLY) and a regular pick in one turn made $(plans) plans, not 2 (the now pick's own, and one the regular picks share): $(cat "$T/$CASE/run.out")"
}
