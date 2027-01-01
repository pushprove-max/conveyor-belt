# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh full-test stop` (commands/full-test.sh): the full test run under way ended, with its test command.
# Sourced by lib/fulltest.sh.
# The run is a process group of its own (fulltest()), but its test command is not in it: testonce() (lib/testrun.sh)
# starts it under timeout, which makes a group of its own. So each group of a process under the run's pid (its
# $FULLTEST.running marker's pid, which must still run conveyor.sh) is stopped, then sent TERM, then KILL when the run's lock is
# still held 10 s on. Every process of the run holds that lock to its end, so the lock is how the stop knows they ended.
# With the lock, the run is recorded as an error line "stopped by the owner" (or <reason>, which anywaysuite() gives,
# lib/pushanyway.sh) and its marker removed, as fullreap()
# does for a run that died (fullgone(), lib/fulltest.sh): only while the marker is still the stopped run's (its pid and start).
# 2: no run is under way (no marker with a pid, or its process is gone: the loop's fullreap() records that one);
# 1: the run's lock is still held 15 s on, or its line could not be written (the marker is left for fullreap()).
fullstop() { # [<reason>]
  local m p since g gs='' new me lk
  m=$(jq -ce 'objects | select(.pid | type == "number")' "$FULLTEST.running" 2>/dev/null) && p=$(jq -r .pid <<<"$m") && since=$(jq -r '.since // ""' <<<"$m") \
    && kill -0 "$p" 2>/dev/null && [[ $(ps -o args= -p "$p" 2>/dev/null) == *conveyor.sh* ]] \
    || { echo "conveyor: full-test stop: no full test run is under way; nothing stopped" >&2; return 2; }
  me=$(ps -o pgid= -p $$ | tr -d ' ')
  # Each group listed is sent STOP, and the run's processes listed again, until a list finds no group not yet stopped:
  # a group the run starts after a list (testonce()'s timeout) is found by the next one, and a stopped process starts
  # none. Then each group is sent TERM and CONT.
  while :; do
    new=''
    for g in $(ps -o pgid= -p "$(tree "$p" | paste -sd, -)" 2>/dev/null | tr -d ' ' | sort -u); do
      [ "$g" = "$me" ] || [ "$g" -le 1 ] || [[ "$gs " == *" $g "* ]] || new+=" $g"
    done
    [ -n "$new" ] || break
    for g in $new; do kill -STOP -- "-$g" 2>/dev/null; done
    gs+=$new
  done
  for g in $gs; do kill -TERM -- "-$g" 2>/dev/null; done
  for g in $gs; do kill -CONT -- "-$g" 2>/dev/null; done
  { exec {lk}>>"$FULLTEST.lock"; } 2>/dev/null || { echo "conveyor: full-test stop: the full test's lock could not be opened; the run was told to end" >&2; return 1; }
  if ! flock -w 10 "$lk"; then
    for g in $gs; do kill -KILL -- "-$g" 2>/dev/null; done
    flock -w 5 "$lk" || { exec {lk}>&-; echo "conveyor: full-test stop: a process of the run still holds $FULLTEST.lock; the run is not recorded as stopped" >&2; return 1; }
  fi
  if jq -e --argjson p "$p" --arg s "$since" '.pid == $p and (.since // "") == $s' "$FULLTEST.running" > /dev/null 2>&1; then
    m=$(fulldead | jq -c --arg r "${1:-stopped by the owner}" '.reason = $r') && fullgone "$m" \
      || { exec {lk}>&-; echo "conveyor: full-test stop: the run is stopped, but its line could not be written; its marker is left" >&2; return 1; }
  fi
  exec {lk}>&-
  echo "conveyor: full-test stop: the full test run of $since is stopped"
}
