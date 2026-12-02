#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the line each loop turn writes to turns.jsonl with the seconds of each of its parts (turnmark() and
# turnlog(), lib/turns.sh, from run(), lib/run.sh), its move to the archive (archturns(), lib/archive.sh) and
# `conveyor.sh history turns` (turnstats(), lib/turns.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs: a turn writes no line, or a line that leaves out a part, or gives a part's seconds to another part (the same-file
# check counted in picks, a part a turn spends in kept by none), or a sec that is not the sum of its parts; the line of
# the turn that ends the loop is lost; picked does not count the cards the turn started. run() is called directly, with
# its side jobs, same-file check and wait standing in for seconds each part can be told by; a `run` with nothing queued
# makes one turn, so runends() lets it end at the second.
tlside() { sleep 0.2; } # sleep: the side part's seconds, which the turn line must give to side
# shellcheck disable=SC2034 # OVL: the issues the check leaves, read by turnpick() (lib/run.sh)
tlovl() { sleep 0.1; OVL=$1; } # sleep: the same-file check's seconds, which the turn line must give to overlap
tlwait() { sleep 0.1; } # sleep: the wait's seconds, which the turn line must give to wait
# Bug: the second turn's open counts the write of the first turn's line (turnmark open took its start before turnlog).
# The first write is made 0.5 s slower, so a second open of 0.5 s or more is that write.
tlslow() { [ -n "${TLSLOWED:-}" ] || { TLSLOWED=1; sleep 0.5; }; } # sleep: a slow write of the first turn's line
t_turnline() {
  local l
  setup '[]'
  fx_in "$(declare -f tlside tlovl tlwait tlslow)"'
    turnside() { tlside; }; overlap() { tlovl "$@"; }; turnwait() { tlwait; }
    eval "real$(declare -f turnlog)"; turnlog() { realturnlog "$@"; tlslow; }
    TURNSRUN=0; runends() { TURNSRUN=$((TURNSRUN + 1)); [ "$TURNSRUN" -ge 2 ]; }
    eval "real$(declare -f turnpicks)"; turnpicks() { realturnpicks; [ "$TURNSRUN" != 0 ] || started=$((started + 1)); return 1; }
    run'
  [ "$(wc -l < "$ST/turns.jsonl" 2>/dev/null)" = 2 ] || fail "two turns did not write two lines to turns.jsonl: $(cat "$ST/turns.jsonl" 2>/dev/null); $(cat "$T/$CASE/run.out")"
  l=$(jq -sc 'map({k: (.parts | keys), n: ([.parts[]] | all(type == "number" and . >= 0)), t: (.time | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")),
      d: ((([.parts[]] | add) - .sec) | fabs < 0.006), side: (.parts.side >= 0.2), ovl: (.parts.overlap >= 0.1), wait: .parts.wait, picked})' "$ST/turns.jsonl")
  [ "$(jq -c '.[0] | .k' <<<"$l")" = '["ask","count","ended","open","overlap","picks","restart","side","wait"]' ] \
    || fail "a turn line does not name each of the 9 parts: $(cat "$ST/turns.jsonl")"
  [ "$(jq -c '.[0].k as $k | map([.k == $k, .n, .t, .d, .side, .ovl]) | flatten | all' <<<"$l")" = true ] \
    || fail "a turn line's parts are not seconds, its time is no UTC time, its sec is not the sum of its parts, or the side part's 0.2 s or the same-file check's 0.1 s went to another part: $l; $(cat "$ST/turns.jsonl")"
  [ "$(jq -c 'map([(.wait >= 0.1), .picked])' <<<"$l")" = '[[true,1],[false,0]]' ] \
    || fail "the first turn's wait is not its 0.1 s, the last turn (which ends the loop before its wait) has wait seconds, or picked is not 1 then 0: $l"
  [ "$(jq -s '.[1].parts.open < 0.5' "$ST/turns.jsonl")" = true ] || fail "the second turn's open counts the 0.5 s write of the first turn's line: $(cat "$ST/turns.jsonl")"
}

# Bug: the loop exits mid-turn with no line for that turn: a `serve` whose pin is not installed, or is installed with no
# machine's Conveyor, and a `run` whose pick fails with nothing of its own running. Each run() exits in a subshell of
# its own; each must leave one line, which holds the seconds up to its exit.
t_turnexit() {
  setup '[]'
  fx_in '
    turnside() { :; }; eval "real$(declare -f turncount)"; turncount() { realturncount; old=held new="" FOLLOW=""; }
    enginepin() { printf -v "$1" %s abc; [ $# -lt 2 ] || printf -v "$2" %s ""; }; installed() { return 1; }
    ( run -1 serve ); echo "rc $?"
    installed() { return 0; }; machined() { return 1; }; mkdir -p "$VERSIONS/abc/conveyor" && : > "$VERSIONS/abc/conveyor/conveyor.sh"
    ( run -1 serve ); echo "rc $?"
    eval "$(declare -f realturncount | sed 1s/realturncount/turncount/)"; overlap() { OVL=$1; }; fresh() { return 1; }
    ( run ); echo "rc $?"'
  [ "$(grep -c '^rc 1$' "$T/$CASE/run.out")" = 3 ] || fail "the three runs did not each exit 1: $(cat "$T/$CASE/run.out")"
  [ "$(jq -s 'map(select(.sec > 0 and (.parts | length) == 9)) | length' "$ST/turns.jsonl" 2>/dev/null)" = 3 ] \
    || fail "the three runs that exit mid-turn did not each write their turn's line: $(cat "$ST/turns.jsonl" 2>/dev/null); $(cat "$T/$CASE/run.out")"
}

# turnfix <open> <ended> <picks> <wait>: a turn line with those seconds, the others fixed, and no overlap part.
turnfix() {
  jq -cn --argjson o "$1" --argjson e "$2" --argjson p "$3" --argjson w "$4" \
    '{time: "2026-12-01T00:00:00Z", sec: 1, parts: {open: $o, ended: $e, side: 0, count: 2, ask: 0.5, restart: 0, picks: $p, wait: $w}, picked: 0}'
}
# Bugs: `history turns --last 10` reads more or fewer than the last 10 turns, counts a line that is no turn line, gives
# a wrong median (of an even count: the mean of the two middle values) or p90, prints a number for a part no line holds;
# with no --last it does not read the last 100; it takes a --last that is no whole number over 0, or another option;
# or with no turn recorded it prints an empty table.
t_turnstats() {
  local k out
  setup '[]'
  { turnfix 100 100 100 100; turnfix 100 100 100 100
    for k in 1 2 3 4 5; do turnfix "$k" "0.$k" "$((2 * k))" 30; done
    echo 'not json'; echo '{"time": "2026-12-01T00:00:00Z"}'
    for k in 6 7 8 9; do turnfix "$k" "0.$k" "$((2 * k))" 30; done; turnfix 10 1 20 30; } > "$ST/turns.jsonl"
  out=$(loop history turns --last 10 | tr -s ' ') || fail "history turns --last 10 failed: $out"
  [ "$out" = "$(printf '%s\n' 'the last 10 turns' 'part median p90' 'open 5.5 9' 'ended 0.55 0.9' 'side 0 0' 'count 2 2' \
    'ask 0.5 0.5' 'restart 0 0' 'picks 11 18' 'overlap - -' 'wait 30 30')" ] || fail "history turns --last 10 over 12 turns and 2 odd lines printed: $out"
  out=$(loop history turns | head -n 3 | tr -s ' ') && [ "$out" = "$(printf '%s\n' 'the last 12 turns' 'part median p90' 'open 6.5 100')" ] \
    || fail "history turns with no --last did not read all 12 turns (the default is the last 100): $out"
  # Bug: the default is not the last 100 turns: a first turn of open 1000 before 100 of open 1 shows in the p90.
  out=$(turnfix 1 1 1 1); { turnfix 1000 1 1 1; for k in $(seq 100); do echo "$out"; done; } > "$ST/turns.jsonl"
  out=$(loop history turns | head -n 3 | tr -s ' ') && [ "$out" = "$(printf '%s\n' 'the last 100 turns' 'part median p90' 'open 1 1')" ] \
    || fail "history turns with no --last over 101 turns did not read only the last 100: $out"
  for k in 'turns --last 0' 'turns --last x' 'turns --first 3'; do
    # shellcheck disable=SC2086 # the arguments, split
    out=$(loop history $k 2>&1); [ $? = 2 ] || fail "history $k did not exit 2 as a usage error: $out"
  done
  : > "$ST/turns.jsonl"
  out=$(loop history turns 2>&1); [ $? = 1 ] && [[ $out == *"no turn is recorded"* ]] || fail "history turns with an empty turns.jsonl did not say no turn is recorded: $out"
}

# Bugs: the archive run leaves a turn line over ARCHIVE_DAYS days old live, or moves a newer one or a line with no time;
# writes the moved lines to no month's file, or out of order; or rewrites turns.jsonl when it has nothing to move.
t_turnarchive() {
  local old new m sums
  setup '[]'
  old=$(jq -rn 'now - 3 * 86400 | todate') new=$(jq -rn 'now - 86400 | todate'); m=${old:0:7}
  printf '{"time":"%s","n":1}\n{"time":"%s","n":2}\n{"n":3}\n{"time":"%s","n":4}\n' "$old" "$old" "$new" > "$ST/turns.jsonl"
  fx_in archiverun
  [ "$(jq -c .n "$ST/turns.jsonl" | paste -sd' ' -)" = '3 4' ] || fail "turns.jsonl holds '$(cat "$ST/turns.jsonl")', not the line with no time and the 1-day line: $(cat "$T/$CASE/run.out")"
  [ "$(gzip -dc "$ST/archive/turns-$m.jsonl.gz" | jq -c .n | paste -sd' ' -)" = '1 2' ] \
    || fail "turns-$m.jsonl.gz does not hold the two 3-day lines in order: $(gzip -dc "$ST/archive/turns-$m.jsonl.gz" 2>&1)"
  # A rewrite is a new file put in its place (cp and mv): its inode changes.
  touch -t 200001010000 "$ST/archive/last"; sums=$(cksum < "$ST/turns.jsonl"; ls -i "$ST/turns.jsonl" | awk '{print $1}')
  fx_in archiverun
  [ "$(cksum < "$ST/turns.jsonl"; ls -i "$ST/turns.jsonl" | awk '{print $1}')" = "$sums" ] || fail "an archive run with no turn line to move rewrote turns.jsonl: $(cat "$T/$CASE/run.out")"
}
