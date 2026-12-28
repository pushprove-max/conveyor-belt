# SPDX-License-Identifier: Apache-2.0
# One live runner per wait. Ignore a mark left by a killed runner.
testroom() {
  local mark pid
  for mark in "$1.testlog/room/"*; do
    pid=${mark##*/}
    [[ $pid =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null && [ -s "$mark" ] || continue
    IFS= read -r ROOM_ACTION < "$mark" && return 0
  done
  ROOM_ACTION=''
  return 1
}
# The cases of a test run that are running now: a runner may keep, in the folder `cases` of that folder, an empty file
# named after each case from when the case starts until it ends. Each as {name, since: when its file was written}; the
# live record of the test step holds them (cases), so `health` names a case that has run past CASE_STUCK while the
# others still print.
testcases() { # <worktree>; prints a JSON array
  local fs=() ts
  mapfile -t fs < <(find "$1.testlog/cases" -maxdepth 1 -type f 2>/dev/null | sort)
  [ ${#fs[@]} -gt 0 ] || { echo '[]'; return; }
  # A case that ended between the two readings has no line here: it is left out, by its name, and the others stay
  # (the reading fails then, and what it read is used all the same).
  ts=$(p_mtimes "${fs[@]}") || :
  jq -cRn '[inputs | capture("^(?<t>[0-9]+) .*/(?<name>[^/]+)$") | {name, since: (.t | tonumber | todate)}]' <<<"$ts" 2>/dev/null || echo '[]'
}
# The cases of a test run that have ended: a runner may name each, as it ends, by an empty file in cases/ok (it passed) or cases/failed of that folder.
testdone() { # <worktree>; prints {done, failed}
  local ok bad
  ok=$(find "$1.testlog/cases/ok" -maxdepth 1 -type f 2>/dev/null | wc -l); bad=$(find "$1.testlog/cases/failed" -maxdepth 1 -type f 2>/dev/null | wc -l)
  printf '{"done":%d,"failed":%d}\n' $((ok + bad)) $((bad))
}
