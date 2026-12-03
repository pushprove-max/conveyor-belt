#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's state stop (stop.sh state, overlines()): the wait phrasings a line of state.md can use beyond
# "after #<n> lands" and "close #<n>" (those, the snapshots' limits and the paths are in foreman-session.test.sh).
# Bug caught (#2042): "after it lands", "after both land", "after each lands", "after #<a>, #<b> and #<c> land" and
# "once origin has <sha>" were never read, so such a line stayed open in state.md after its wait was over.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../tests/wait.sh"
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# fixture <case> [away]: a Foreman of its own in $B/<case> (T, its folder FD) for the one record alpha, a git checkout
# ($M) with one commit; the launcher's CONVEYOR_FOREMAN=1 makes the hook act with no session marked. With away, the
# Foreman runs on the owner's machine and the belt on a host (docs/foreman.md): the record's main is the host's path,
# not on this machine, and $M is a clone whose origin is that repository.
fixture() {
  CASE=$1 T=$B/$1
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate HOME=$T/home CONVEYOR_FOREMAN=1 \
    CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$T/alpha
  FD=$CONVEYOR_FOREMAN_DIR M=$T/alpha
  local main=$M
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$FD" && git init -q "$M" \
    && git -C "$M" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m one || exit 1
  if [ "${2:-}" = away ]; then main=$T/away/alpha; git -C "$M" remote add origin https://github.com/example/alpha.git || exit 1; fi
  jq -n --arg a "$main" '{records: [{repo: "alpha", main: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || exit 1
}
# over <state.md lines...>: the reason the first stop is refused with, for these open lines; empty when it passes.
over() {
  printf '%s\n' "$@" > "$FD/state.md"
  echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state | jq -r 'select(.decision == "block") | .reason'
}

# A line that names its issues and waits on them all ("after it lands", "after both land", "after each lands", a list)
# is named once every issue it names is closed, and not while one is open; one that names no issue never is. The
# snapshot is built after each line (10:00 ET), and names #9, so every issue up to 9 is judged.
t_waits() {
  local r l lines
  fixture waits
  lines=('- 2026-11-27 10:00 ET: OWED: tell the readers of #3 after it lands.'
    '- 2026-11-27 10:00 ET: OWED: #3 and #4: after both land, fix the pages.'
    '- 2026-11-27 10:00 ET: OWED after each lands (#6, #7): fix the archive.'
    '- 2026-11-27 10:00 ET: OWED after #3, #4 and #6 land: fix the board.'
    '- 2026-11-27 10:00 ET: OWED after it lands: tell its readers.')
  # Before: #3 and #6 are still open, so no wait is over.
  jq -n '{snapshotAt: "2026-11-27T16:00:00Z", open: {issues: [{issue: 3}, {issue: 6}]}, landed: [{issue: 9}]}' > "$FD/conveyor-snapshot-alpha.json"
  r=$(over "${lines[@]}")
  [ -z "$r" ] || fail "state.md lines [${lines[*]}], with #3 and #6 open, refused the stop: $r"
  # #3 closes: the lines on #3 alone or on #3 and #4 are over; those that name #6 still wait.
  jq -n '{snapshotAt: "2026-11-27T16:00:00Z", open: {issues: [{issue: 6}]}, landed: [{issue: 9}]}' > "$FD/conveyor-snapshot-alpha.json"
  r=$(over "${lines[@]}")
  for l in "${lines[0]}" "${lines[1]}"; do
    grep -qF "\"${l:0:50}\": #3 is no longer open" <<<"$r" || fail "state.md line [$l], #3 closed, did not refuse the stop with the line and why: $r"
  done
  grep -qF "\"${lines[1]:0:50}\": #3 is no longer open, #4 is no longer open" <<<"$r" \
    || fail "state.md line [${lines[1]}], #3 and #4 closed, did not name both: $r"
  for l in "${lines[2]}" "${lines[3]}" "${lines[4]}"; do
    ! grep -qF "\"${l:0:50}\"" <<<"$r" || fail "state.md line [$l], with #6 open or no issue named, was named: $r"
  done
  # #6 closes too: the lines on #6 and #7, and on the list #3, #4 and #6, are over; the one that names no issue is not.
  jq -n '{snapshotAt: "2026-11-27T16:00:00Z", open: {issues: []}, landed: [{issue: 9}]}' > "$FD/conveyor-snapshot-alpha.json"
  r=$(over "${lines[@]}")
  grep -qF "\"${lines[2]:0:50}\": #6 is no longer open, #7 is no longer open" <<<"$r" \
    || fail "state.md line [${lines[2]}], #6 and #7 closed, did not refuse the stop with both: $r"
  grep -qF "\"${lines[3]:0:50}\": #3 is no longer open, #4 is no longer open, #6 is no longer open" <<<"$r" \
    || fail "state.md line [${lines[3]}], the listed issues closed, did not refuse the stop with each: $r"
  ! grep -qF "\"${lines[4]:0:50}\"" <<<"$r" || fail "state.md line [${lines[4]}], which names no issue, was named: $r"
}

# "once origin has <sha>" is named once a branch of origin, as the main checkout last fetched it, holds the commit,
# and not before; a sha the checkout does not have, and a line that names no commit, never are. The sha is read with
# words after it (bug: the space after it was kept in the match, so the sha read empty), and in backticks.
t_origin() {
  local r a b l lines
  fixture origin
  a=$(git -C "$M" rev-parse HEAD)
  git -C "$M" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m two || fail "the second commit failed"
  b=$(git -C "$M" rev-parse HEAD)
  git -C "$M" update-ref refs/remotes/origin/main "$a" || fail "the origin ref was not set"
  lines=("- 2026-11-27 10:00 ET: once origin has ${b:0:12} check the release."
    '- 2026-11-27 10:00 ET: OWED: tell the owner once origin has 0123456789ab.'
    '- 2026-11-27 10:00 ET: OWED: once origin has it, tag the release.'
    "- 2026-11-27 10:00 ET: OWED: once origin has \`${b:0:12}\`."
    "- 2026-11-27 10:00 ET: OWED: tag once origin has ${b:0:12}.") # a period right after the sha: it was not read
  # Before: origin's main is at the first commit, so the second is not on origin.
  r=$(over "${lines[@]}")
  [ -z "$r" ] || fail "state.md lines [${lines[*]}], origin/main at ${a:0:12} (before ${b:0:12}), refused the stop: $r"
  # After the fetch moves origin's main to the second commit, the line on it is over.
  git -C "$M" update-ref refs/remotes/origin/main "$b" || fail "the origin ref was not moved"
  r=$(over "${lines[@]}")
  for l in "${lines[0]}" "${lines[3]}" "${lines[4]}"; do
    grep -qF "\"${l:0:50}\": ${b:0:12} is on origin" <<<"$r" \
      || fail "state.md line [$l], origin/main at ${b:0:12}, did not refuse the stop with the line and why: $r"
  done
  ! grep -qF "\"${lines[1]:0:50}\"" <<<"$r" || fail "state.md line [${lines[1]}], a commit the checkout does not have, was named: $r"
  ! grep -qF "\"${lines[2]:0:50}\"" <<<"$r" || fail "state.md line [${lines[2]}], which names no commit, was named: $r"
}

# Bug: with the Foreman on the owner's machine and the belt on a host, the record's main is the host's path, so no
# checkout was read and "once origin has <sha>" was never named. The clone here, whose origin is the record's
# repository, is read (ledger()).
t_origin_away() {
  local r a l
  fixture origin_away away
  a=$(git -C "$M" rev-parse HEAD)
  git -C "$M" update-ref refs/remotes/origin/main "$a" || fail "the origin ref was not set"
  l="- 2026-11-27 10:00 ET: OWED: once origin has ${a:0:12} tag the release."
  r=$(over "$l")
  grep -qF "\"${l:0:50}\": ${a:0:12} is on origin" <<<"$r" \
    || fail "state.md line [$l], record main $T/away/alpha, the clone $M with origin/main at ${a:0:12}, did not refuse the stop: $r"
}

# An owed-check line (OWED and "check", "beside", "compare" or "list differences", common.py owed_is) is never named when its
# issue closes, and stays in state.md until the Foreman marks it done ('- DONE' here). Bug (#2042): such a line was named as
# over once its issue landed, so the check it owed was marked done and archived, never made. A line with OWED and none
# of those words is still named, so the stop did judge #3. Each term is on a line of its own, so each is shown to
# count alone; "checklist" holds "check" in a longer word, and names no check (bug: such a line was kept as owed).
t_owed() {
  local r l p stop lines plains
  fixture owed
  lines=('- 2026-11-27 10:00 ET: OWED after #3 lands: check its readers.'
    '- 2026-11-27 10:00 ET: OWED: compare the pages of #3 with the old ones after it lands.'
    '- 2026-11-27 10:00 ET: OWED after #3 lands: put its pages beside the old ones.'
    '- 2026-11-27 10:00 ET: OWED after #3 lands: list differences in the archive.')
  plains=('- 2026-11-27 10:00 ET: OWED after #3 lands: tell its readers.'
    '- 2026-11-27 10:00 ET: OWED after #3 lands: update the checklist.')
  jq -n '{snapshotAt: "2026-11-27T16:00:00Z", open: {issues: []}, landed: [{issue: 9}]}' > "$FD/conveyor-snapshot-alpha.json"
  r=$(over "${lines[@]}" "${plains[@]}")
  for p in "${plains[@]}"; do
    grep -qF "\"${p:0:50}\": #3 is no longer open" <<<"$r" || fail "state.md line [$p], #3 closed, did not refuse the stop: $r"
  done
  for l in "${lines[@]}"; do
    ! grep -qF "\"${l:0:50}\"" <<<"$r" || fail "state.md owed-check line [$l], #3 closed, was named as over: $r"
  done
  stop=$(echo '{"stop_hook_active": true}' | bash "$SRC/stop.sh" state)
  [ -z "$stop" ] || fail "the second stop, state.md lines [${lines[*]}], was refused: $stop"
  for l in "${lines[@]}"; do
    grep -qxF -- "$l" "$FD/state.md" || fail "state.md owed-check line [$l], #3 closed, was not kept by the stops: $(cat "$FD/state.md")"
  done
  # The Foreman marks the first one done itself: the next stop archives it alone.
  printf '%s\n' "- DONE ${lines[0]#- }" "${lines[@]:1}" > "$FD/state.md"
  echo '{"stop_hook_active": true}' | bash "$SRC/stop.sh" state >/dev/null
  ! grep -qF "${lines[0]#- }" "$FD/state.md" || fail "state.md line [- DONE ${lines[0]#- }] was not archived: $(cat "$FD/state.md")"
  grep -qF "${lines[0]#- }" "$FD"/state-archive-*.md || fail "the archive of state.md does not hold [- DONE ${lines[0]#- }]"
  for l in "${lines[@]:1}"; do
    grep -qxF -- "$l" "$FD/state.md" || fail "state.md owed-check line [$l], not marked done, was archived with the done one: $(cat "$FD/state.md")"
  done
}

cases=(waits origin origin_away owed)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
# side_<case>: the case, its output in $B/<case>.out, and $B/<case>.passed once it passed; cases_side runs them side by
# side. Each name is one of the cases above, checked, so the eval runs no text from outside.
for c in "${cases[@]}"; do eval "side_$c() { (t_$c && : > \"\$B/$c.passed\") > \"\$B/$c.out\" 2>&1; }"; done
cases_side side_ "${cases[@]}"
bad=0
for c in "${cases[@]}"; do
  cat "$B/$c.out" >&2
  if [ -e "$B/$c.passed" ]; then echo "ok $c"; else bad=1; [ -s "$B/$c.out" ] || echo "FAIL [$c]: ended with no word" >&2; fi
done
[ "$bad" = 0 ] || exit 1
