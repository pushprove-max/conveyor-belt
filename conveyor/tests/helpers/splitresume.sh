# SPDX-License-Identifier: Apache-2.0
# Case helpers from splitresume.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# The next loop takes up card c6, its process gone, as run() does: revive() blocks it and gives #7 back (retry), and
# the plan c6 left is in the retried records alone. c6 has no worktree line, as card() calls splitcheck() before
# cardopen() writes one: revive() finds it by the pid on its split check's start line. Bugs caught: revive() read the
# pid from a worktree line only, so a card stopped in its split was never taken up; and a splitplan() that read the
# active records only did not see c6's plan after a real restart, so the next card filed its slices again.
# With a card (c7-7: a card that files the plan's missing slices, whose own start lines hold no plan), its lines moved.
restart() { # [<card>, c6 when none]
  local c=${1:-c6}
  fx_in 'revive ""'
  grep -qF "card $c had an open record and its process was gone" "$T/$CASE/run.out" || fail "revive did not take up card $c, its process gone (exit $RC): $(cat "$T/$CASE/run.out")"
  [ -z "$(st 'select(.card == "'"$c"'") | .step')" ] && [ "$(jq -c 'select(.card == "c6" and .step == "start" and .plan != null) | .issue' "$ST/retried.jsonl")" = 7 ] \
    || fail "$c's lines, or c6's plan, did not move to the retried records: $(cat "$ST/cards.jsonl") $(cat "$ST/retried.jsonl" 2>&1)"
}
splitline() { st 'select(.step == "split" and .card == "c7-7") | [.split.filed, .split.cards, .split.resumed] | @json'; }
# The card whose process is in $STUB/cardpid is killed once, as gh files an issue while $STUB/filed holds <n>.
killatfile() { # <n>
  # stub: the card's process and the subshells it runs gh in are killed as gh files the issue, as a restart would;
  # Stop the card first so a dying child cannot wake it to record a failed split before the kill.
  printf '%s\n' '[ "$(cat "$STUB/filed" 2>/dev/null | wc -l | tr -d " ")" = '"$1"' ] && [ ! -e "$STUB/killed" ] && { c=$(cat "$STUB/cardpid"); p=$PPID; k=()
    while [ "${p:-1}" -gt 1 ] && [ "$p" != "$c" ]; do k=("$p" "${k[@]}"); p=$(ps -o ppid= -p "$p" | tr -d " "); done
    [ "$p" = "$c" ] && touch "$STUB/killed" && kill -9 "$c" "${k[@]}"; exit 1; } || :' > "$STUB/create-cmd"
}
# Card c6 splits #7 and is killed as gh files its second slice: #100101 is filed and nothing else.
stopfiling() {
  killatfile 1
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; splitcheck c6 7'
  [ "$RC" = 137 ] && [ -e "$STUB/killed" ] && [ "$(jq -sc 'map(.number)' "$STUB/filed")" = '[100101]' ] || fail "card c6 was not stopped after its first slice (exit $RC): $(cat "$STUB/filed" 2>/dev/null)"
  restart
}
# Card c6 splits #7 and is killed as it writes its split line, after every slice is filed and placed.
stopline() {
  fx_in 'eval "c6_$(declare -f record)"; record() { [ "$3" != split ] || kill -9 "$BASHPID"; c6_record "$@"; }; splitcheck c6 7'
  [ "$RC" = 137 ] && [ -z "$(st 'select(.step == "split") | .card')" ] || fail "card c6 was not stopped at its split line (exit $RC): $(cat "$T/$CASE/run.out")"
  restart
}

# The card records' append as a failing disk's: a line asked on disk (state.py append cards sync) is written and its
# sync fails (3). A power cut cannot be made here.
SYNCFAIL='eval "real_$(declare -f stdb)"; stdb() { [ "$1 $2 ${3:-}" != "append cards sync" ] || { real_stdb append cards; return 3; }; real_stdb "$@"; }; '
