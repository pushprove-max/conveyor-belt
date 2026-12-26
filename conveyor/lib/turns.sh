# SPDX-License-Identifier: Apache-2.0
# Idle mode: an empty turn of a `serve` (the loop running, the saved issues read this turn, no card of the loop's in
# progress) whose pick inputs are the kept line's (PICKINPUTS) makes no pick while that line's full pick is under
# PICKFULL seconds old: the pick would read what the last one read, which found nothing ready. In run()'s own
# variables; sets PICKIN, the turn's inputs, which pickkept() keeps after the full pick (empty in a turn that is not
# empty, which keeps nothing).
pickidle() {
  PICKIN=''
  [ -n "$serve" ] && [ "${asking:-}" = 1 ] && [ "${now:-}" = running ] && [ "${running:-}" = 0 ] && [ -z "${!mine[*]}" ] || return 1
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
# Read the last n dispatches, newest first across chunk boundaries.
turnstats() { # <n>
  local out
  [[ $1 =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: history turns --last takes a whole number over 0, not '$1'" >&2; return 2; }
  out=$(set -o pipefail
    python3 -I -S -u - "$DISPATCHLOG" <<'PY' | jq -nrR --argjson n "$1" '
    [limit($n; inputs | select(length > 0) | try (
      fromjson | if type == "object" and (.action == "start" or .action == "push")
        and ([.card, .kind] | all(type == "string"))
        and ([.event, .choice, .started] | all(type == "number"))
      then . else error("missing or invalid dispatch fields") end
    ) catch ("conveyor: history turns: skipped a dispatch: \(.)\n" | stderr | empty))] | reverse |
    if length > 0 then
      "action\tcard\tevent\tto choice (s)\tafter choice (s)\twait (s)",
      (.[] | [.action, .card, .kind, ((.choice - .event) / 1000000),
        ((.started - .choice) / 1000000), ((.started - .event) / 1000000)] | @tsv)
    else empty end'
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
except FileNotFoundError:
    pass  # The first start or push creates the log.
except BrokenPipeError:
    pass  # jq reached its limit.
except OSError as exc:
    sys.exit(str(exc))
PY
  ) || { echo "conveyor: $DISPATCHLOG does not read" >&2; return 1; }
  [ -n "$out" ] || { echo "conveyor: no dispatch is recorded in $DISPATCHLOG" >&2; return 1; }
  printf '%s\n' "$out"
}
