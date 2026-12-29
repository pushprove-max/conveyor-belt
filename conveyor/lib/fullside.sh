# SPDX-License-Identifier: Apache-2.0
# The one rerun alone of each of a red run's failed cases, as fulljudge() (lib/fulltest.sh) reads it, and the reruns
# side by side in parallel mode (fullside()). Sourced by lib/fulltest.sh.
# One run of <unit> alone in <worktree> (fullalone()), printed as `<result><TAB><what it says>`: empty when it passed,
# code when it failed with no words outside the code (FULL_OUTSIDE) in its output, else why it failed or is unknown.
# With [release] set (release-prep's rerun), keep pre-#4498 behavior: any failed rerun without FULL_OUTSIDE returns
# failed\tcode without reclassifying own-limit timeouts or not-started reruns through testfails().
fullonce() { # <worktree> <testfails() of the run> <unit> [release]
  local r v='' tf why gr=0
  r=$(fullalone "$1" "$2" "$3") || {
    [ -n "${4:-}" ] || { printf 'failed\tnot known: could not start the isolated rerun\n'; return; }
    r=failed
  }
  case $r in
    timeout) v="it timed out alone, under load" ;;
    killed) v="it was killed" ;;
    failed)
      if v=$(grep -Eio -m 1 "$FULL_OUTSIDE" "$1.test" 2>/dev/null); then
        v="the machine, the network or a missing program: ${v%%$'\n'*}"
      else
        gr=$?
        if [ -n "${4:-}" ]; then v=code
        elif [ "$gr" != 1 ]; then v="not known: could not read the isolated rerun output"
        elif ! tf=$(testfails "$1.test" 1 test.full 2>/dev/null) \
          || ! why=$(jq -r 'if (.notRun // []) != [] or (.host // []) != [] then "notstart"
            elif (.ownLimit // []) != [] or any(.files[]?.cases[]?; .timedOut == true) then "timeout"
            else "code" end' <<<"$tf"); then
          v="not known: could not read the isolated rerun result"
        else
          case $why in
            timeout) r=timeout; v="it timed out alone, under load" ;;
            notstart) v="not known: the isolated rerun did not start" ;;
            *) v=code ;;
          esac
        fi
      fi ;;
  esac
  printf '%s\t%s\n' "$r" "$v"
}
# A case's one rerun that fullside() ran, from <file>: its fullonce() line. A case whose job was killed before its
# rerun ended left no line: a line of a run killed stands in, so the case is not judged flaky or a code bug.
fullsideread() { # <file>
  local l
  l=$(grep -m 1 . "$1" 2>/dev/null) || l=$'killed\tit was killed'
  printf '%s\n' "$l"
}
# The reruns of a red run's failed cases side by side, in parallel mode (fulljudge(); issue #2717: 106 failed cases
# ran one at a time for hours while most of the machine's test slots were free). At most CONVEYOR_SUITE_AT_ONCE cases
# run at once (the first pass's limit, which fullrun() and release-prep give the suite; 1 when it is not a whole
# number from 1). Each run takes a test slot of its own and waits while none is free (tests()), so no more run than the
# pool has free; no run waits for the machine's load. Each case runs again one time, in a worktree copy of its own at
# <commit>, <worktree>.alone/<k> (k: its line of <units>, fulljudge()'s us), so no two runs share a log; its rerun goes
# to <worktree>.alone/<k>.runs, its fullonce() line, which fulljudge() reads (fullsideread()), or one `failed` line
# with why when the copy could not be made. With <release>, the record's rerun is null and the worktree's logs go
# first, as before each pass; then, as each case's rerun ends, the rerun names how many cases' reruns have ended of
# <total>, and no case.
fullside() { # <worktree> <commit> <testfails() of the run> <units, a line each> <total> [release]
  local at=${CONVEYOR_SUITE_AT_ONCE:-} d=$1.alone k=0 u c out j=0 since
  local -A job=()
  [[ $at =~ ^[1-9][0-9]{0,5}$ ]] || at=1
  # No failed case to run again: no rerun record.
  grep -q . <<<"$4" || return 0
  rm -rf "$d"; mkdir -p "$d" || return 1
  [ -z "${6:-}" ] || { relrec '.rerun = null'; rm -rf "$1.testlog" "$1.test"; }
  since=$(clock); [ -z "${6:-}" ] || fullsiderec "$j" "$5" "$since"
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k=$((k + 1))
    while [ ${#job[@]} -ge "$at" ]; do fullsidewait || break 2; j=$((j + 1)); [ -z "${6:-}" ] || fullsiderec "$j" "$5" "$since"; done
    ( c=$d/$k
      out=$({ git worktree add -q --detach "$c" "$2" && deps "$c"; } 2>&1 < /dev/null) \
        || { printf 'failed\tits worktree copy could not be made: %s\n' "$(tr '\t\n' '  ' <<<"${out:0:300}")" > "$c.runs"; exit 0; }
      fullonce "$c" "$3" "$u" "${6:-}" > "$c.runs"
      git worktree remove --force "$c" ) > /dev/null 2>&1 < /dev/null &
    job[$!]=$k
  done <<<"$4"
  while [ ${#job[@]} -gt 0 ]; do fullsidewait || break; j=$((j + 1)); [ -z "${6:-}" ] || fullsiderec "$j" "$5" "$since"; done
  git worktree prune 2>/dev/null || :
}
# A release record's rerun while fullside() runs: the cases whose reruns have ended of them all, no one case.
fullsiderec() { relrec --argjson j "$1" --argjson n "$2" --arg s "$3" '.rerun = {round: 1, case: null, since: $s, judged: $j, total: $n}'; } # <judged> <total> <since>
# One case of fullside()'s (its job, an array of the caller's) whose runs ended, waited for and taken off job. A job that
# ended before `wait -n` began is not one a bash before 5.3 waits for, so it is asked for by itself (as
# .conveyor/test-full.sh reap does). `wait -n` only blocks until some job ends: it names none, and returns 127 at once
# when the last job ended between the look and the wait; the look again then finds that job. A job's own exit is not
# read: its runs are in its file. Fails when job is empty.
fullsidewait() {
  local p='' q
  while [ ${#job[@]} -gt 0 ]; do
    for q in "${!job[@]}"; do kill -0 "$q" 2>/dev/null || { p=$q; break; }; done
    [ -z "$p" ] || { wait "$p" 2>/dev/null || :; unset "job[$p]"; return 0; }
    wait -n "${!job[@]}" 2>/dev/null || :
  done
  return 1
}
