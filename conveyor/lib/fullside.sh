# SPDX-License-Identifier: Apache-2.0
# The runs alone of a red run's failed cases, as fulljudge() (lib/fulltest.sh) reads them, and their run side by side
# in parallel mode (fullside()). Sourced by lib/fulltest.sh.
# True when <unit> passed when a release's failed cases ran again together: <again> (fullagain()'s units that failed
# again there, or null when they did not run together) does not name it.
fulltogether() { [ "$1" != null ] && ! jq -e --slurpfile a <(printf '%s' "$1") '[.file, .case] as $k | any($a[0][]; [.file, .case] == $k)' <<<"$2" > /dev/null; } # <again> <unit>
# One run of <unit> alone in <worktree> (fullalone()), printed as `<result><TAB><what it says>`: empty when it passed,
# code when it failed with no words outside the code (FULL_OUTSIDE) in its output, else why it failed outside the code.
fullonce() { # <worktree> <testfails() of the run> <unit>
  local r v=''
  r=$(fullalone "$1" "$2" "$3") || r=failed
  case $r in
    timeout) v="it timed out alone, under load" ;;
    killed) v="it was killed" ;;
    failed) if v=$(grep -Eio -m 1 "$FULL_OUTSIDE" "$1.test" 2>/dev/null) && v=${v%%$'\n'*} && [ -n "$v" ]; then v="the machine, the network or a missing program: $v"; else v=code; fi ;;
  esac
  printf '%s\t%s\n' "$r" "$v"
}
# A case's runs alone that fullside() ran, from <file>: its fullonce() lines. A case whose job was killed before its
# last run left fewer lines than FULL_ALONE, or none: with no run outside the code among them, a line of a run killed
# follows, so the case is not judged flaky or a code bug on the runs that ended.
fullsideread() { # <file>
  local l
  l=$(grep . "$1" 2>/dev/null)
  [ -z "$l" ] || printf '%s\n' "$l"
  awk -F'\t' -v n="$FULL_ALONE" '$2 != "" && $2 != "code" { o = 1 } END { exit !(!o && NR < n) }' <<<"$l" && printf 'killed\tit was killed\n'
}
# The runs alone of a red run's failed cases side by side, in parallel mode (fulljudge(); issue #2717: 106 failed cases
# ran one at a time for hours while most of the machine's test slots were free). At most CONVEYOR_SUITE_AT_ONCE cases
# run at once (the first pass's limit, which fullrun() and release-prep give the suite; 1 when it is not a whole
# number from 1). Each run takes a test slot of its own and waits while none is free (tests()), so no more run than the
# pool has free. A case's own FULL_ALONE runs stay one after another, so "passed alone 3 of 3" keeps its meaning. A
# case that passed when a release's failed cases ran again together (<again>, fulltogether()) does not run. Each case
# runs in a worktree copy of its own at <commit>, <worktree>.alone/<k> (k: its line of <units>, fulljudge()'s us), so
# no two runs share a log; its runs go to <worktree>.alone/<k>.runs, a fullonce() line each, which fulljudge() reads
# (fullsideread()), or one `failed` line with why when the copy could not be made. The machine's quiet wait
# (fullquiet()) comes once, before the first: the runs make their own load. With <release>, the record's rerun is null
# and the worktree's logs go first, as before each pass; then, as each case's runs end, the rerun names how many cases'
# runs have ended of <total>, and no case.
fullside() { # <worktree> <commit> <testfails() of the run> <units, a line each> <again> <judged> <total> [release]
  local at=${CONVEYOR_SUITE_AT_ONCE:-} d=$1.alone k=0 u c x out j=$6 since
  local -A job=()
  [[ $at =~ ^[1-9][0-9]{0,5}$ ]] || at=1
  # No case left to run alone (each passed together, or none failed): no quiet wait and no rerun record.
  while IFS= read -r u; do [ -n "$u" ] && ! fulltogether "$5" "$u" && break; done <<<"$4" || return 0
  rm -rf "$d"; mkdir -p "$d" || return 1
  [ -z "${8:-}" ] || { relrec '.rerun = null'; rm -rf "$1.testlog" "$1.test"; }
  since=$(clock); [ -z "${8:-}" ] || fullsiderec "$j" "$7" "$since"
  fullquiet || :
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    k=$((k + 1)); ! fulltogether "$5" "$u" || continue
    while [ ${#job[@]} -ge "$at" ]; do fullsidewait || break 2; j=$((j + 1)); [ -z "${8:-}" ] || fullsiderec "$j" "$7" "$since"; done
    ( c=$d/$k
      out=$({ git worktree add -q --detach "$c" "$2" && deps "$c"; } 2>&1 < /dev/null) \
        || { printf 'failed\tits worktree copy could not be made: %s\n' "$(tr '\t\n' '  ' <<<"${out:0:300}")" > "$c.runs"; exit 0; }
      for ((x = 0; x < FULL_ALONE; x++)); do fullonce "$c" "$3" "$u" >> "$c.runs"; done
      git worktree remove --force "$c" ) > /dev/null 2>&1 < /dev/null &
    job[$!]=$k
  done <<<"$4"
  while [ ${#job[@]} -gt 0 ]; do fullsidewait || break; j=$((j + 1)); [ -z "${8:-}" ] || fullsiderec "$j" "$7" "$since"; done
  git worktree prune 2>/dev/null || :
}
# A release record's rerun while fullside() runs: the cases whose runs alone have ended of them all, no one case.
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
