# SPDX-License-Identifier: Apache-2.0
# The seconds of each part of a loop turn (run(), lib/run.sh), one line a turn in TURNLOG (lib/paths.sh):
# {time, sec, parts: {open, ended, side, count, restart, healsparked, issues, healsrejudge, healsfixed, healscheck,
# healsexpire, healssweep, picks, overlap, wait}, picked, end}. time: the turn's start;
# sec: the whole turn; picked: the cards it started; end: why its picks stopped (TURNEND, set by turnpicks(),
# lib/pick.sh: full, api, wake, stale, judged, empty or none), nopick for a turn that made no pick. run() names each part as it begins (turnmark): the seconds since
# the last mark go to the part named before, so a part a turn leaves early (a continue) keeps its time, and every part
# the turn did not reach is 0. overlap is the same-file check of the turn's picks (overlap(), in turnpick()), left out
# of picks. issues covers the open issues and the seats. healsparked, healsrejudge, healsfixed, healscheck, healsexpire and healssweep are the steps of the
# upkeep job (turnupkeep(), lib/run.sh), which runs beside the turns: their seconds go to the turn that finds the job
# ended (turnkept()), and are not in that turn's sec. A line written before these parts has ask for the whole of
# healsparked, the upkeep and issues. The line is written as the next turn opens, as the loop ends, before its exit mid-turn and before a restart's exec (turnlog). Only
# the loop writes it, under its run lock; the archive run moves lines over ARCHIVE_DAYS days old to the archive
# (archturns(), lib/archive.sh). `conveyor.sh history turns` reads it (turnstats()).
# shellcheck disable=SC2154 # started: run()'s own count of the cards it started (lib/run.sh)
TURNPARTS='open ended side count restart healsparked issues healsrejudge healsfixed healscheck healsexpire healssweep picks overlap wait'
# The parts of the upkeep job (turnupkeep(), lib/run.sh), the ones turnkept() reads.
TURNKEPT='healsparked healsrejudge healsfixed healscheck healsexpire healssweep'
# Idle mode: an empty turn of a `serve` (the loop running, the saved issues read this turn, no card of the loop's in
# progress) whose pick inputs are the kept line's (PICKINPUTS) makes no pick while that line's full pick is under
# PICKFULL seconds old: the pick would read what the last one read, which found nothing ready. In run()'s own
# variables; sets PICKIN, the turn's inputs, which pickkept() keeps after the full pick (empty in a turn that is not
# empty, which keeps nothing).
pickidle() {
  PICKIN=''
  [ -n "$serve" ] && [ "$asking" = 1 ] && [ "$now" = running ] && [ "$running" = 0 ] && [ -z "${!mine[*]}" ] || return 1
  PICKIN=$(pickinputs "${issues:-}") || { PICKIN=''; return 1; }
  pickfresh "$PICKIN"
}
# The pick inputs, one sha256: GitHub's answer for the open issues (the one the pick reads) less each issue's readAt,
# then the size and the modification time (to the nanosecond, p_filekey()) of the card records, the control record and
# the record of the cards with no GitHub issue, `none` for one that is not there. readAt (when the read began,
# openissues(), lib/issues.sh) is new at each read of the same answer, so it stays out of the hash. A pick weighs it
# only against the card records' lines (upnext.py holds a split slice until a read in a later second than its split
# line), so a read that is not in a later second than the card records' last write fails here: the turn makes a full
# pick and keeps nothing. An answer that is not a list of issues fails too, and so do inputs while a card with no GitHub
# issue waits on an issue of another repository (pickfar()), whose state no input holds.
pickinputs() { # <open issues json>
  local f l m
  ! pickfar "$1" || return 1
  m=$(p_stat "$STATE") && [ -n "$m" ] && m=${m#* } || m=0
  # An empty list has no readAt: the pick reads the time of a full read that found none (ISSUESREAD,
  # lib/paths.sh: the last one, or an older one that was after the records' last write when newer empty reads were skipped), weighed the same.
  l=$(ISSUESREADAT=$(issuesreadat) jq -ce --argjson m "$m" 'if type != "array" or any(.[]; type != "object") then error("not a list of issues")
      elif any(if length == 0 then $ENV.ISSUESREADAT // "" | select(. != "") else .[].readAt end; type == "string" and fromdateiso8601 <= $m) then error("read in the second of the card records last write")
      else map(del(.readAt)) end' <<<"$1" 2>/dev/null) || return 1
  { printf '%s\n' "$l"; for f in "$STATE" "$CONTROL" "$TACARDS"; do p_filekey "$f" || echo "none $f"; done; } | p_sha256
}
# 0 when an entry of TACARDS that testpick() (lib/testaction.sh) can take may wait on an issue of another repository:
# one not held whose card is none yet or has no line (in the card records or the ended list; a card started, blocked
# or landed is not taken again but by a retry, which writes the card records), which names such an issue on its
# `Depends on:` lines (farneeds), or is a review follow-up whose parent issue names one: an open parent in <open
# issues>, a closed one in the lines the last pick read (PICKPARENTS: they are asked of GitHub at the pick,
# tcparentskeep(), lib/partwait.sh), a closed parent whose lines could not be read (absent from PICKPARENTS) counting
# as one that names one, while one read with an invalid `Depends on:` line (false) does not. The full
# pick asks GitHub for that issue's state (farstates() in testpick()), so its closing changes no pick input. 0 too
# when the records do not read; 1 with no such entry, or no TACARDS that reads (testpick() reads no card then).
pickfar() { # <open issues json>
  local ids l
  [ -s "${TACARDS:-}" ] || return 1
  ids=$(jq -c --slurpfile o <(printf '%s' "${1:-[]}") --rawfile k <(cat "$PICKPARENTS" 2>/dev/null) "$DEPS"'($o[0] | if type == "array" then . else [] end
      | map(objects | {key: (.number | tostring), value: .}) | from_entries) as $open | (($k | try fromjson catch null | objects) // {}) as $kept
    | [.cards | arrays | .[] | objects | select((.held | not) and (farneeds != [] or (((.label | strings) // "" | startswith("Review follow-up of "))
        and (.parent | type == "number") and ((.parent | tostring) as $p | $open[$p] // ($kept[$p] | if type == "string" then {body: .} elif . == false then {body: ""} else null end) // null
          | . == null or farneeds != [])))) | .card]' "$TACARDS" 2>/dev/null) || return 1
  [ "$ids" != '[]' ] || return 1
  l=$({ stdb ask issue cards 0 && echo && endedrecs; } 2>/dev/null) || return 0
  l=$(jq -Rn --argjson ids "$ids" '([inputs | fromjson? | objects | .card | strings] | INDEX(.)) as $have
    | any($ids[]; (type == "string" | not) or $have[.] == null)' <<<"$l") || return 0
  [ "$l" != false ]
}
# 0 when the kept line is `<epoch seconds> <sha256>` with these inputs, written under PICKFULL seconds ago. Any other
# file (empty, two lines, another shape) is refused with its first line named, and the turn makes a full pick.
pickfresh() { # <pick inputs>
  local l=() a
  [ -e "$PICKINPUTS" ] || return 1
  mapfile -t l < "$PICKINPUTS" 2>/dev/null || l=()
  if [ "${#l[@]}" != 1 ] || ! [[ ${l[0]} =~ ^([0-9]{1,12})\ ([0-9a-f]{64})$ ]]; then
    echo "conveyor: $PICKINPUTS is not one line \"<epoch seconds> <sha256>\" (line 1: \"${l[0]:0:100}\", ${#l[@]} line(s)): this turn makes a full pick" >&2
    return 1
  fi
  a=$((EPOCHSECONDS - 10#${BASH_REMATCH[1]}))
  [ "${BASH_REMATCH[2]}" = "$1" ] && [ "$a" -ge 0 ] && [ "$a" -lt "$PICKFULL" ]
}
# After the full pick of an empty turn (PICKIN, pickidle()): one that found nothing ready (TURNEND empty, turnpicks(),
# lib/pick.sh) keeps its inputs with its time; any other (it started a card, failed or was cut short) drops the kept
# line, so the next empty turn picks again.
pickkept() { # <the status of turnpicks()>
  [ -n "${PICKIN:-}" ] || return 0
  if [ "$1" = 1 ] && [ "${TURNEND:-}" = empty ]; then
    { printf '%s %s\n' "$EPOCHSECONDS" "$PICKIN" > "$PICKINPUTS.new" && mv -f "$PICKINPUTS.new" "$PICKINPUTS"; } 2>/dev/null || rm -f "$PICKINPUTS.new"
  else rm -f "$PICKINPUTS"; fi
}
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
  local t=${1:-${EPOCHREALTIME/[.,]/}} p row us=''
  [ -z "${TURN_PART:-}" ] || TURN_US[$TURN_PART]=$((${TURN_US[$TURN_PART]:-0} + t - TURN_MARK))
  for p in $TURNPARTS; do us+="${TURN_US[$p]:-0} "; done
  row=$(jq -cn --argjson at "$TURN_AT" --argjson end "$t" --arg k "$TURNPARTS" --arg us "$us" --argjson n "$((started - TURN_STARTED))" --arg e "${TURNEND:-nopick}" '
    def s: . / 1000 | round / 1000;
    [$k | splits(" ")] as $k | [$us | splits(" ") | select(. != "") | tonumber | s] as $v
    | {time: ($at / 1000000 | floor | todate), sec: ($end - $at | s), parts: ([range($k | length) | {key: $k[.], value: $v[.]}] | from_entries), picked: $n, "end": $e}') &&
    archline "$TURNLOG" "$row" || echo "conveyor: could not write the turn to $TURNLOG" >&2
  TURN_AT='' TURN_PART=''
}
# The seconds of the upkeep job that ended (UPKEEPPARTS, written by turnupkeep(), lib/run.sh), added to the open turn's
# parts, then the file is removed. Each line is `<part> <microseconds>`, the part one of TURNKEPT; a file with any
# other line adds nothing, and the line is named. With no turn open (a call outside run()), the file is only removed.
turnkept() {
  local l=() i p us=()
  [ -e "$UPKEEPPARTS" ] || return 0
  mapfile -t l < "$UPKEEPPARTS" 2>/dev/null || l=(unreadable)
  rm -f "$UPKEEPPARTS"
  for i in "${!l[@]}"; do
    [[ ${l[$i]} =~ ^([a-z]+)\ ([0-9]{1,15})$ ]] && [[ " $TURNKEPT " == *" ${BASH_REMATCH[1]} "* ]] \
      || { echo "conveyor: $UPKEEPPARTS line $((i + 1)) is not \"<upkeep part> <microseconds>\" (\"${l[$i]:0:100}\"): the turn log leaves out the upkeep job's seconds" >&2; return 0; }
    us+=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
  done
  [ -n "${TURN_AT:-}" ] || return 0
  for ((i = 0; i < ${#us[@]}; i += 2)); do p=${us[$i]}; TURN_US[$p]=$((${TURN_US[$p]:-0} + 10#${us[$((i + 1))]})); done
}
# `conveyor.sh history turns [--last <n>]`: the median and p90 seconds (spread, jq/metrics.jq, to the millisecond) of
# each part over the last <n> turns of TURNLOG. A line that is no turn line is passed over; a part a line does not
# hold is left out of that part's figures ("-" when no line holds it). ask, the part of lines written before the
# Self-heals parts (healsparked to healssweep, TURNPARTS), is read too.
turnstats() { # <n>
  local d out a b c
  [[ $1 =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: history turns --last takes a whole number over 0, not '$1'" >&2; return 2; }
  [ -s "$TURNLOG" ] || { echo "conveyor: no turn is recorded in $TURNLOG" >&2; return 1; }
  d=$(<"${BASH_SOURCE[0]%/*}/../jq/metrics.jq") || return 1
  # Feed newest lines first. jq stops the reader after n valid turns, even across torn lines.
  out=$(set -o pipefail
    python3 -I -S -u - "$TURNLOG" <<'PY' | jq -nrR --argjson n "$1" --arg k "$TURNPARTS ask" "$d"'
    [limit($n; inputs | fromjson? | objects | select((.parts | type) == "object"))] | reverse as $l
    | if $l == [] then empty else
        "the last \($l | length) turns",
        "part\tmedian\tp90",
        ($k | splits(" ") as $p | [$l[] | .parts[$p] | numbers] as $x
          | if $x == [] then "\($p)\t-\t-" else ($x | map(. * 1000) | spread) as $s | "\($p)\t\($s.p50 / 1000)\t\($s.p90 / 1000)" end)
      end'
import sys

try:
    with open(sys.argv[1], "rb") as log:
        pos = log.seek(0, 2)
        carry = b""
        while pos:
            size = min(pos, 65536)
            pos -= size
            log.seek(pos)
            lines = (log.read(size) + carry).split(b"\n")
            carry = lines.pop(0)
            if lines:
                sys.stdout.buffer.write(b"\n".join(reversed(lines)) + b"\n")
        sys.stdout.buffer.write(carry + b"\n")
except BrokenPipeError:
    pass  # jq reached its limit.
PY
  ) || { echo "conveyor: $TURNLOG does not read" >&2; return 1; }
  [ -n "$out" ] || { echo "conveyor: no turn is recorded in $TURNLOG" >&2; return 1; }
  head -n 1 <<<"$out"
  tail -n +2 <<<"$out" | while IFS=$'\t' read -r a b c; do printf '%-8s %8s %8s\n' "$a" "$b" "$c"; done
}
