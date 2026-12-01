# SPDX-License-Identifier: Apache-2.0
# Case helpers from turnstarts.test.sh that other case files use too: each file that uses one sources this file.

# <issues json> [<cap>]: #1's card on the belt (picked, not ended), the open issues, the control record's cap (5 when
# not given), and a same-file check that answers NONE unless the case sets its own (CONVEYOR_OVERLAP_CMD).
turnsetup() {
  setup "$1"
  echo '{"card":"c1-1","issue":1,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  jq -c --argjson c "${2:-5}" '.cap = $c' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json" || fail "the control record could not be written"
  export CONVEYOR_OVERLAP_CMD='cat > /dev/null; echo NONE'
}
# The issues of <issue body>...: #1, then #2 on, each its own body, created a day apart in that order.
turnissues() {
  local n=1 b; for b in "$@"; do issue "$n" "2026-01-0$n" | jq -c --arg b "$b" '.body = $b'; n=$((n + 1)); done | jq -cs .
}
# One turn's picks (turnpicks), after the records are kept as turnopen() keeps them (stdbkeeps: a later pick reads
# them only when the turn keeps them again), with run()'s variables of a turn that asks with room below the cap (the
# control record's, turnsetup) and #1's card in flight (building, inuse, RUNNING: 1; mine: the shell's own live process standing for it). cardrun, the card's start, only notes the
# issue. The issues are read as turnask() reads them (the wakes before the read in ISSUESWOKE).
# <commands> run first (a case's stubs). Prints "status <n>".
turnrun() { # [<commands>]
  fx_in 'cardrun() { echo "$2" >> "$T/$CASE/started"; }
    '"${1:-}"'
    stdbkeeps; asking=1 urgent="" red="" redtc="" building=1 inuse=1 RUNNING=1 cap=$(ctl | jq .cap) lim="" left=-1 pct="" running=1 serve=1 pusher="" started=0 waits="" ctl=$(ctl) ISSUESWOKE=${nudged:-} issues=$(cat "$STUB/issues.json")
    declare -A mine=() ranon=(); mine[$BASHPID]="c1-1 1"
    turnpicks; echo "status $?"; wait'
}
started() { tr '\n' ' ' < "$T/$CASE/started" 2>/dev/null; }
