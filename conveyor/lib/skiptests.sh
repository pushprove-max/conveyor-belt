# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The owner's `conveyor.sh skip-tests <card id> land|fix`: it ends a card's Test step while the card's test run runs.
# skiptests() writes land or fix to <worktree>.skiptests and sends TERM to the run; the Test step reads and removes the
# file once its runner ends (ownskip(), from tests() in lib/testrun.sh). With land, the step's test line has result
# skipped, skipped "owner" and the reason TESTSKIPOWNER, and the card lands (cardtest(), lib/cardland.sh): its landed
# line's reason is OWNSKIPLANDED, and its pull request line says the same (landpr(), lib/push.sh). With fix, the card
# goes to a fix round with the failures its run found so far, or blocks after its TESTFIXES fix rounds or when they
# repeat a run's from before an earlier fix round on the same base commit, main commit and staged tree (cardfailed(),
# lib/cardland.sh: testroute()). The run is the card's
# own at its turn (cardtest()). Sourced by lib/testrun.sh.
# shellcheck disable=SC2034 # both read by lib/cardland.sh
TESTSKIPOWNER='the owner ended the Test step with skip-tests land: no more test ran' OWNSKIPLANDED='Tests: skipped by the owner'

# Refused with exit 4, nothing changed, when the card is not in its Test step's run: its last start line is not of the
# Test step (the run before its first review, marked before, is not the Test step), it ended since (landed, closed or
# blocked), or its live record (watch(), lib/session.sh) names no test run that still runs (a card that waits for a test
# slot has none yet). fix is refused the same way while the run has no failure to fix (ownfailed()). A run that ended
# before TERM reached it is refused too, and its file removed. Wrong arguments: exit 2.
skiptests() { # <card id> <land|fix>
  local wt pid
  [ $# = 2 ] && [[ $1 =~ ^c[A-Za-z0-9._-]+$ ]] && [[ $2 =~ ^(land|fix)$ ]] \
    || { echo "usage: conveyor.sh skip-tests <card id> land|fix" >&2; return 2; }
  wt=$CARDS/$1
  pid=$(skiprun "$1") || { echo "conveyor: card $1 is not in its Test step with a test run that runs; nothing changed" >&2; return 4; }
  [ "$2" != fix ] || ownfailed "$wt" \
    || { echo "conveyor: no test file of card $1's run has failed yet, so a fix round would have nothing to fix; nothing changed" >&2; return 4; }
  printf '%s\n' "$2" > "$wt.skiptests" || { rm -f "$wt.skiptests"; echo "conveyor: $wt.skiptests could not be written; nothing changed" >&2; return 1; }
  kill -TERM "$pid" 2>/dev/null || { rm -f "$wt.skiptests"; echo "conveyor: card $1's test run ended before it could be stopped; nothing changed" >&2; return 4; }
  if [ "$2" = land ]; then echo "conveyor: card $1's test run is stopped: its Test step ends as skipped by the owner, and the card goes on to land"
  # The fix rounds the card has had are its own process's (cardfailed(), lib/cardland.sh: testroute()), so this says
  # both ways. Bug: it said a fix round follows, and a card past its last one, or whose failures repeat a run's from
  # before an earlier fix round (testroute(): repeat), was blocked.
  else echo "conveyor: card $1's test run is stopped: the card goes to a fix round with the failures its run found so far; it is blocked with them instead if it has had its $TESTFIXES fix rounds for failed tests, or if they repeat those of a run before an earlier fix round on the same base commit, main commit and staged tree"; fi
}
# The pid of the test run of the card's Test step, the run skiptests() stops; fails when there is none (the checks
# above skiptests()).
skiprun() { # <card id>
  local pid
  stdb ask card "$1" 2>/dev/null | jq -se 'map(select(.step == "start" or (.step | IN("landed", "closed", "blocked")))) | last
      | .step == "start" and .of == "test" and (.before // "") == ""' > /dev/null \
    && pid=$(jq -er 'select(.step == "test") | .pid | numbers' "$CARDS/$1.live" 2>/dev/null) && kill -0 "$pid" 2>/dev/null && echo "$pid"
}
# The modes skiptests() takes for the card now, one a line: land while its Test step's run runs, and fix too once that
# run has a failure to fix (ownfailed()); none otherwise. The Board shows a Skip tests button for each (actsnap(),
# lib/snapshot.sh).
skipmodes() { # <card id>
  skiprun "$1" > /dev/null || return 0
  echo land
  ! ownfailed "$CARDS/$1" || echo fix
}

# Read and removed once a card's own run (tests() with no field and no mode) ends: TEST_OWNSKIP is land or fix when the
# run did not pass. A run that passed before the TERM came keeps its pass. Any other line in the file is refused,
# named on stderr, and the run goes on as it ended.
ownskip() { # <worktree> <the run's exit> <tests()'s field and mode, empty for a card's own run>
  local s
  [ -z "$3" ] && [ -e "$1.skiptests" ] || return 0
  s=$(head -n 1 "$1.skiptests" 2>/dev/null); rm -f "$1.skiptests"
  [[ $s =~ ^(land|fix)$ ]] || { echo "conveyor: $1.skiptests line 1 is not land or fix: ${s:0:80}; the test run goes on as it ended" >&2; return 0; }
  # shellcheck disable=SC2034 # read by tests() (lib/testrun.sh), cardtest() and cardfailed() (lib/cardland.sh)
  [ "$2" = 0 ] || TEST_OWNSKIP=$s
}

# The failures a fix round is given for a run the owner's skip-tests fix ended: the run's own (testfails() json, or
# null), with each file the run's first try failed (<worktree>.first: testagain(), lib/testrun.sh, moved them there
# and cleared the logs for the run again) that the run again does not name, and the files a time limit of their own
# stopped (ownLimit) of both.
ownfails() { # <worktree> <testfails() json, or null>
  jq -c --slurpfile p <(jq -c '.failures | objects' "$1.first" 2>/dev/null) '($p[0] // {}) as $p | (objects // {files: [], of: null, timeout: null}) as $o
    | $o + {files: (($o.files // []) + [($p.files // [])[] | select(.file as $f | [$o.files[]?.file] | index($f) | not)])}
    + (($o.ownLimit // []) + ($p.ownLimit // []) | unique | if . == [] then {} else {ownLimit: .} end)' <<<"${2:-null}"
}
# Whether the run of <worktree> has a failure to fix so far: a case or a file failed, or a file ran past its own
# time limit (NOTPASSED, lib/testrun.sh), in this run or in its first try before the run again (ownfails()).
ownfailed() { # <worktree>
  ownfails "$1" "$(testfails "$1.test" 1 2>/dev/null || echo null)" | jq -e "$NOTPASSED"'{failures: .} | notpassed != []' > /dev/null 2>&1
}
# The owner's skip-tests land holds while the card's change is the one it was given for (<worktree>.ownland holds its
# cardpatch(), lib/claim.sh: the same change on whatever commit): a later pass of the Test step, after main moved or
# after its wait at its claim, runs no test and lands the card as skipped by the owner (cardtest()), and a card that
# waits runs none either (settle()). A session that changes the change ends it.
ownland() { local p; p=$(cardpatch "$1") && [ -n "$p" ] && [ "$(head -n 1 "$1.ownland" 2>/dev/null)" = "$p" ]; } # <worktree>
ownlandkeep() { cardpatch "$1" > "$1.ownland" || rm -f "$1.ownland"; } # <worktree>
# A test line's fields for a Test step that ran no test (result skipped): the rule Skip the Test step's (TESTSKIPPED,
# sec 0), or the owner's skip-tests land (TESTSKIPOWNER: skipped "owner" and the seconds its run took).
skiprec() { # <reason> <seconds>
  jq -cn --arg r "$1" --arg o "$TESTSKIPOWNER" --argjson s "${2:-0}" \
    '{reason: $r, sec: (if $r == $o then $s else 0 end), usage: {input:0,write:0,write1h:0,read:0,output:0}} + if $r == $o then {skipped: "owner"} else {} end'
}
