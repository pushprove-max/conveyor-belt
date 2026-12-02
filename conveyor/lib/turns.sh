# SPDX-License-Identifier: Apache-2.0
# The seconds of each part of a loop turn (run(), lib/run.sh), one line a turn in TURNLOG (lib/paths.sh):
# {time, sec, parts: {open, ended, side, count, ask, restart, picks, overlap, wait}, picked, end}. time: the turn's start;
# sec: the whole turn; picked: the cards it started; end: why its picks stopped (TURNEND, set by turnpicks(),
# lib/pick.sh: full, api, wake, stale, judged, empty or none), nopick for a turn that made no pick. run() names each part as it begins (turnmark): the seconds since
# the last mark go to the part named before, so a part a turn leaves early (a continue) keeps its time, and every part
# the turn did not reach is 0. overlap is the same-file check of the turn's picks (overlap(), in turnpick()), left out
# of picks. The line is written as the next turn opens, as the loop ends, before its exit mid-turn and before a restart's exec (turnlog). Only
# the loop writes it, under its run lock; the archive run moves lines over ARCHIVE_DAYS days old to the archive
# (archturns(), lib/archive.sh). `conveyor.sh history turns` reads it (turnstats()).
# shellcheck disable=SC2154 # started: run()'s own count of the cards it started (lib/run.sh)
TURNPARTS='open ended side count ask restart picks overlap wait'
# The part of the turn that begins now, in run()'s own variables (started); open begins a turn, after the line of the last.
turnmark() { # <part>
  local t=${EPOCHREALTIME/[.,]/}
  if [ -n "${TURN_AT:-}" ] && [ -n "${TURN_PART:-}" ]; then TURN_US[$TURN_PART]=$((${TURN_US[$TURN_PART]:-0} + t - TURN_MARK)); fi
  TURN_PART=$1 TURN_MARK=$t
  [ "$1" = open ] || return 0
  # The previous turn ends at t; this one opens after its line is written, so neither turn counts the write.
  [ -z "${TURN_AT:-}" ] || { turnlog "$t"; t=${EPOCHREALTIME/[.,]/}; }
  unset TURN_US; declare -gA TURN_US=(); TURN_PART=open TURN_MARK=$t TURN_AT=$t TURN_STARTED=$started TURNEND=nopick
}
# The open turn's line, appended to TURNLOG (nothing when no turn is open); a line that cannot be written is left out.
turnlog() { # [<its end, in microseconds>]
  [ -n "${TURN_AT:-}" ] || return 0
  local t=${1:-${EPOCHREALTIME/[.,]/}} p us=''
  [ -z "${TURN_PART:-}" ] || TURN_US[$TURN_PART]=$((${TURN_US[$TURN_PART]:-0} + t - TURN_MARK))
  for p in $TURNPARTS; do us+="${TURN_US[$p]:-0} "; done
  jq -cn --argjson at "$TURN_AT" --argjson end "$t" --arg k "$TURNPARTS" --arg us "$us" --argjson n "$((started - TURN_STARTED))" --arg e "${TURNEND:-nopick}" '
    def s: . / 1000 | round / 1000;
    [$k | splits(" ")] as $k | [$us | splits(" ") | select(. != "") | tonumber | s] as $v
    | {time: ($at / 1000000 | floor | todate), sec: ($end - $at | s), parts: ([range($k | length) | {key: $k[.], value: $v[.]}] | from_entries), picked: $n, "end": $e}' \
    >> "$TURNLOG" 2>/dev/null || :
  TURN_AT='' TURN_PART=''
}
# `conveyor.sh history turns [--last <n>]`: the median and p90 seconds (spread, jq/metrics.jq, to the millisecond) of
# each part over the last <n> turns of TURNLOG. A line that is no turn line is passed over; a part a line does not
# hold is left out of that part's figures ("-" when no line holds it).
turnstats() { # <n>
  local d out a b c
  [[ $1 =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: history turns --last takes a whole number over 0, not '$1'" >&2; return 2; }
  [ -s "$TURNLOG" ] || { echo "conveyor: no turn is recorded in $TURNLOG" >&2; return 1; }
  d=$(<"${BASH_SOURCE[0]%/*}/../jq/metrics.jq") || return 1
  out=$(jq -nrR --argjson n "$1" --arg k "$TURNPARTS" "$d"'
    [inputs | fromjson? | objects | select((.parts | type) == "object")] | .[-$n:] as $l
    | if $l == [] then empty else
        "the last \($l | length) turns",
        "part\tmedian\tp90",
        ($k | splits(" ") as $p | [$l[] | .parts[$p] | numbers] as $x
          | if $x == [] then "\($p)\t-\t-" else ($x | map(. * 1000) | spread) as $s | "\($p)\t\($s.p50 / 1000)\t\($s.p90 / 1000)" end)
      end' "$TURNLOG") || { echo "conveyor: $TURNLOG does not read" >&2; return 1; }
  [ -n "$out" ] || { echo "conveyor: no turn is recorded in $TURNLOG" >&2; return 1; }
  head -n 1 <<<"$out"
  tail -n +2 <<<"$out" | while IFS=$'\t' read -r a b c; do printf '%-8s %8s %8s\n' "$a" "$b" "$c"; done
}
