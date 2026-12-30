# SPDX-License-Identifier: Apache-2.0
# Main-red wait, eligibility and pass-through helpers for cardland.sh (cardtest(), cardfailed()).
# Reads and sets card()'s locals (bash's dynamic scope), as cardland.sh does.
# shellcheck disable=SC2154,SC2034
# Main is red at its commit as the card's test step starts (mainred.sh redhere()). A qualifying review lets it
# run and judge its failures. Otherwise, as after a failed run whose failures are all main's
# (cardfailed()), the card waits, holding no files, until main changes (redholdwait(); its seconds go to mainsec and are
# noted as its wait main, as mainwaited() does), then is fitted onto main and tested again. Its ready file stays, with any pass it holds,
# and a pass of its tests after the wait is marked on that file (tested()). Its worktree is
# still on the red commit while it waits on a claim, and settle() runs no test of the card while it waits,
# so it is fitted onto main first. It gives its files way for the wait even when it did so
# GIVEWAY times (giveway() red): the main-red fix card may need them, and both would wait. One whose claim could not be
# given way does not wait. Returns 9 when the step goes on (main is not red, or the card does not wait); else sets go
# and returns as cardfailed() does.
mainredhold() {
  local mwon rc hw
  mapfile -t mwon < <(redhere "$c") && [ ${#mwon[@]} -gt 1 ] || return 9
  mainreviewed && return 9
  if ! locked giveway "$c" "$wt" red; then
    claimflag test held; rc=$?; [ $rc != 2 ] || return 1; [ $rc != 0 ] || return 9
  fi
  echo "conveyor: card $c: main is red at ${mwon[0]:0:12} (${mwon[*]:1}): its tests do not start; it waits for main to change"
  hw=$SECONDS; redholdwait "$wt" "$c"; mainsec=$((mainsec + SECONDS - hw))
  [ $((SECONDS - hw)) = 0 ] || waitnote "$c" main "$((SECONDS - hw))" || :
  away=''; caught=''
  redbrief "$c" "$n" "$br"; settle "$c" "$n" "$wt" "$sprompt" land "$issue"; rc=$?
  [ $rc != 1 ] || return 1
  [ $rc = 0 ] || { readyrm "$wt"; locked giveway "$c" "$wt"; go=next; return 0; }
  go=again; return 0
}
# A last review can leave findings even when no further fix round is allowed.
mainreviewed() {
  [ -z "${tbefore:-}" ] || return 1
  [ "${res:-}" = GO ] || { [ "${res:-}" = NO-GO ] && [ -n "${last:-}" ] && [ -s "$wt.review" ] &&
    counts "$wt.review" | jq -e '.P0 == 0 and .P1 == 0' > /dev/null; }
}
# A main-red fix card (issue 0, including a hand landing) must pass its own cases, even a slow one. Each remaining main failure must be
# a case another entry of the main-red record holds, and none a case of its own entry: those cases are other entries',
# for their fix cards to fix (mainred() gives a case that fails on a commit no open entry holds it for an entry of its
# own). Were it to wait for main, two fix cards that each fail only the other's cases would wait for good, with
# nothing landing to change main. Its change makes main no worse, so it goes on as passed: prints why. A case of its
# entry that it found itself (by: verdicts() adds each case its run fails on main to the entry of that commit,
# mainred(), which can be its own) is not one it fixes when another entry holds it too: else its own failure of
# another entry's case would hold it. Only an entry whose fix card is open (redopen()) holds a case: one whose card
# landed or closed stays in the record, but no card is left to fix a case that fails there again. Fails with 1 for
# any other card, with 3 when the record cannot be read, and with 2 for a Tests
# page repair the Foreman filed for the failing file (redfix.sh redtacard()): the fix a Foreman files for main,
# which no entry names, would wait for its own repair, and nothing would end that wait. Fails with 2, the
# failure the fix card's own to fix, for a case of its own entry, for a case no open other entry holds (one it found
# itself on its own entry's commit is for it to fix), for a run that stopped before some files ran (testfails()
# notRun: rules.failfast, which a fix card's run does not keep: cardlist.sh listcmd()), whose cases no verdict names,
# and for a step limit or a file limit without a named timeout.
# A run in which a file did not start for a problem of the host (testfails() host) never comes here:
# it has no result (voidrun(), lib/testrun.sh: hostonly()), and cardfailed() returns before its verdicts.
redelse() { # <card> <issue> <branch> <verdicts() json> <testfails() of its run>
  local o=() l owner=false
  if [ "$2" = 0 ]; then
    owner=$(jq -r --arg c "$1" 'any(.reds[]; .card == $c)' "$MAINRED") && [ -n "$owner" ] || return 3
  fi
  if [ "$owner" = false ]; then
    jq -r '.verdicts[]? | select(.verdict | IN("main", "slow")) | .case' <<<"${4:-null}" 2>/dev/null | redtacard "$1" && return 2; return 1
  fi
  redcomplete "${5:-null}" || return 2
  while IFS= read -r l; do ! redopen "$l" || o+=("$l"); done < <(jq -r --arg c "$1" '[.reds[] | select(.card != $c) | .card // ""] | unique[]' "$MAINRED" 2>/dev/null)
  jq -re --arg c "$1" --slurpfile v <(printf '%s' "$4") --argjson o "$(jq -cn '$ARGS.positional' --args "${o[@]}")" '[.reds[] | select(.card == $c) | .cases[] | select(.by != $c) | .case] as $own
    | [.reds[] | select(.card != $c and ((.card // "") | IN($o[]))) | .cases[].case] as $held
    | [$v[0].verdicts[] | select(.verdict | IN("main", "slow"))]
    | select(length > 0 and all(.[]; (.case | IN($own[]) | not) and (.verdict == "slow" or (.case | IN($held[])))))
    | map(.case)
    | "each remaining failure belongs to another repair or ran out of time (\(join(", "))). This card passed the cases it repairs."' "$MAINRED" 2>/dev/null || return 2
}
# A complete run can go to review. Landing still needs a qualifying review.
maincanpass() {
  { [ "${tbefore:-}" = review ] || mainreviewed; } && redcomplete "$out" "$@"
}
# Only repair cards need another open entry to hold their remaining failures at landing.
mainfailure() {
  local redrc=0
  repaired=$(redelse "$c" "$n" "$br" "$t" "${out:-null}") || redrc=$?
  if [ "$redrc" = 0 ]; then
    echo "conveyor: card $c: $repaired"
    redt=$t redout=${out:-null}
  elif [ "$redrc" = 3 ]; then
    block "$c" "$n" "$wt" "could not read the main-red record to check which cases this card must repair"
    return 1
  elif [ "$redrc" = 2 ]; then
    route=$(testroute "$wt" "${out:-null}" "$t")
    # Where it goes is testroute()'s: a fix round, else a run on main as it is now (moved, below), else a block once its fix rounds are used or its failure repeats.
    echo "conveyor: card $c: this repair must pass its cases and finish its run. $(case $route in fix) echo 'Its failure goes to a fix round' ;; moved) echo 'Main moved, so what failed runs again on main as it is now' ;; repeat) echo 'Its failure repeats one from before a fix round, so it is blocked' ;; *) echo 'Its fix rounds are used up, so it is blocked' ;; esac)"
    return 0
  elif ! maincanpass; then
    if [ -z "${nofast:-}" ] && maincanpass retry &&
      jq -e '.verdicts | length > 0 and all(.[]; .verdict == "main")' <<<"$t" >/dev/null; then
      nofast=$wt; go=again; return 0
    fi
    echo "conveyor: card $c: every case it still fails fails on main too: it waits for main to change"
    # A card at the give-way limit gives its files way too (giveway() red): the main-red fix card may need them.
    untested "$wt"; locked giveway "$c" "$wt" red; began "$c" "$n" test
    mapfile -t mwon < <(jq -r '.mainRun.sha, (.verdicts[] | select(.verdict == "main") | .case)' <<<"$t")
    mainwaited "$wt" "${mwon[@]}"; held=1
    return 0
  fi
  if [ "${tbefore:-}" = review ]; then
    mainreason=$(jq -er '[.verdicts[] | "\(.case): \(.verdict)"] | join(", ")' <<<"$t") ||
      { block "$c" "$n" "$wt" "could not list the failed cases for review"; return 1; }
  else
    mainreason=$(jq -er '[.verdicts[] | if .verdict == "main" then "\(.case) (fails on main too)"
        elif .verdict == "slow" then "\(.case) (ran out of time)" else empty end]
      | "Tests: landed with " + join(", ")' <<<"$t") || { block "$c" "$n" "$wt" "could not list the failed cases"; return 1; }
  fi
  repaired=${repaired:-$mainreason}
  rc=0
  tmain=''
  # cardfailed() already recorded this run's duration and slot wait on the fail line.
  carriedsec=1
  sec=0
  stepwait none
  TEST_WAIT=0
  TEST_RUN=0
  TEST_STEPWAIT=0
}
