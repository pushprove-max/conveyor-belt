#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: health's longWait list (health(), lib/views.sh, and the snapshot's port of it, waitlong() in
# pylib/snapshot/stuck.py) and the Foreman's needs-you item for it (PROBLEMS, pylib/foreman/watch_jq.py).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()
lwlive() { # <card> <holder> <wait began> <seconds waited before> <cards waited on, json>: its live record in its build step
  mkdir -p "$T/$CASE/cards" && jq -cn --arg h "$2" --arg at "$3" --arg now "$LWNOW" --argjson b "$4" --argjson bh "$5" \
    '{step: "build", at: $at, last: $now, turns: 0, waits: {on: $h, paths: ["a.txt"]}, waited: {before: $b, behind: $bh}}' > "$T/$CASE/cards/$1.live" \
    || fail "the live record of $1 could not be written"
}

# Bug (issue 3152) it catches: a card that waited its turn on live cards for more than waitLimitMin minutes in all was
# put in health's stuck list, so the Foreman's watcher and `foreman status` said "<card> is stuck: it has waited on
# other cards ...", though issue 1802 says a card that waits on another card is never stuck. Card #1 has waited 31
# minutes in all (10 before, 21 now) on #2 and #3, both open, with waitLimitMin 30: `conveyor.sh health` and the
# snapshot (its Python port) list it in longWait and not in stuck, and the Foreman's needs-you item for it is a wait
# (kind waiting, key waiting:<card>) with no word "stuck", its text the card's name and ID first. Card #4 has waited as
# long on #5, whose process is gone: it stays in stuck, its item names the wait on #5, and it is not in longWait. Card
# #6 has waited 29 minutes before and 2 now on #7, whose process just died: the bug that put it in longWait, as the
# check for a gone holder asks for STUCK seconds on the current wait, is caught here; it is in stuck. CONVEYOR_NOW
# holds the clock, so the minutes are 31 exactly.
t_longwait() {
  setup '[]'
  local now c1=c20261209T000000-r-1 c2=c20261209T000000-r-2 c3=c20261209T000000-r-3 c4=c20261209T000000-r-4 c5=c20261209T000000-r-5
  local c6=c20261209T000000-r-6 c7=c20261209T000000-r-7 c h s n rows row LWNOW
  tune '.tunables.waitLimitMin = 30'
  n=$(date +%s); now=$(jq -rn --argjson n "$n" '$n | todate'); LWNOW=$now
  for c in "$c1" "$c2" "$c3" "$c4" "$c5" "$c6" "$c7"; do
    # A name for #1, so its item's text shows the name and the card ID (who), not the issue alone (ref).
    s='{}'; [ "$c" != "$c1" ] || s='{"noIssue": "Tidy the docs"}'
    cardrecline "$c" "${c##*-}" picked "$now" "$s"; cardrecline "$c" "${c##*-}" start "$now" '{"of": "build"}'
  done
  for c in "$c5" "$c7"; do
    cardrecline "$c" "${c##*-}" worktree "$now" '{"pid": 999999999, "started": "Thu Jan  1 00:00:00 1970"}'
  done
  lwlive "$c1" "$c3" "$(jq -rn --argjson n "$n" '$n - 1260 | todate')" 600 "[\"$c2\", \"$c3\"]"
  lwlive "$c4" "$c5" "$(jq -rn --argjson n "$n" '$n - 1860 | todate')" 0 "[\"$c5\"]"
  lwlive "$c6" "$c7" "$(jq -rn --argjson n "$n" '$n - 120 | todate')" 1740 "[\"$c7\"]"
  # The lists as one line: the cards of stuck, then each longWait entry's card, waitedMin and the cards of waitedOn.
  local want="[[\"$c4\",\"$c5\",\"$c6\",\"$c7\"],[[\"$c1\",31,[\"$c2\",\"$c3\"]]]]"
  local view='[([.stuck[].card] | sort), [.longWait[] | [.card, .waitedMin, [.waitedOn[].card]]]]'
  h=$(CONVEYOR_NOW=$n loop health) && s=$(jq -c "$view" <<<"$h") || fail "conveyor.sh health failed: $h"
  [ "$s" = "$want" ] || fail "conveyor.sh health's [stuck cards, longWait]: $s, not $want"
  CONVEYOR_NOW=$n loop snapshot --fresh > "$T/$CASE/snap.json" && s=$(jq -c ".health | $view" "$T/$CASE/snap.json") \
    || fail "the snapshot failed: $(cat "$T/$CASE/snap.json")"
  [ "$s" = "$want" ] || fail "the snapshot's health [stuck cards, longWait]: $s, not $want"
  # The Foreman's needs-you rows of that snapshot, as its watcher and `foreman status` make them: key TAB kind TAB
  # issues TAB text.
  rows=$(PYTHONPATH=$SRC python3 -S -c '
import sys
from pylib.foreman import watch_jq, watch_record as R
R.PROBLEMS = watch_jq.problems()
rc, out = R.problems(open(sys.argv[1], encoding="utf-8").read(), "--argjson", "push", "600", "--argjson", "now", sys.argv[2],
                     "--argjson", "poll", "60", "--argjson", "await", "[]", "--argjson", "kept", "[]", "--argjson", "owed", "[]",
                     "--argjson", "hist", "[null]", "--slurpfile", "kinds", sys.argv[3])
print("\n".join(out))
sys.exit(rc)' "$T/$CASE/snap.json" "$n" "$SRC/../.claude/scripts/dashboard_needs.json" 2>&1) || fail "the Foreman's problems did not read the snapshot: $rows"
  row=$(grep -F "$c1" <<<"$rows")
  [[ $row == "waiting:$c1"$'\t'"waiting"$'\t'"Tidy the docs"$'\t'"Tidy the docs (card $c1) has waited 31 minutes on #2, #3" ]] \
    && [[ $row != *stuck* ]] \
    || fail "the Foreman's needs-you row of $c1 (longWait, 31 minutes on #2 and #3) is not the wait item: $row; all rows: $rows"
  # #4's stuck item names the card it waits on and its wait, not "no new step and no output".
  row=$(grep -F "stuck:$c4" <<<"$rows")
  [[ $row == *"#4 is stuck: it waits on #5, which is gone, since "*"; it has waited 31 minutes in all on #5" ]] \
    || fail "the Foreman's stuck row of $c4 (a wait on #5, whose process is gone) does not name the wait: $row; all rows: $rows"
}
