# SPDX-License-Identifier: Apache-2.0
# The loop forwards wakes to this job. A wake during a read asks for one more read.
# WINCH wakes the loop without sending its own notification back to the reader.
issuereader() { # <loop pid>
  local timer='' pending='' gap err=$ISSUES.err msg until began
  trap 'pending=1; [ -z "$timer" ] || kill "$timer" 2>/dev/null' URG
  while kill -0 "$1" 2>/dev/null; do
    pending='' gap=$POLL
    if ! ghwait >/dev/null; then
      began=$SECONDS
      if asked >/dev/null 2>"$err"; then
        [ ! -s "$err" ] || cat "$err" >&2
        kill -WINCH "$1" || return 1
        # A wake during the read needs no timer to start and then cancel.
        [ -z "$pending" ] || continue
        if [ -n "$serve" ] && jq -e '.running == 0' "$SAYS" >/dev/null; then gap=$IDLE; fi
        # Count from the start of the read. Leave a second before the saved list expires.
        (( gap < SAMPLE )) || gap=$((SAMPLE > 1 ? SAMPLE - 1 : 1))
        gap=$((gap - (SECONDS - began)))
        (( gap > 0 )) || continue
      else
        msg=$(<"$err")
        echo "conveyor: the open issues could not be read. $msg" >&2
        if ghlimited "$msg"; then
          until=$(ghreset "$(ghretryafter "$msg")") && ghlimitput "$until" || echo "conveyor: cannot save GitHub's reset time" >&2
        elif [ -z "$serve" ] && jq -e '.running == 0' "$SAYS" >/dev/null && ! p_newer "$ISSUES" "$SAMPLE"; then
          return 1
        fi
      fi
    fi
    sleep "$gap" & timer=$!
    [ -z "$pending" ] || kill "$timer" 2>/dev/null
    wait "$timer" 2>/dev/null
    timer=''
  done
}

issuesend() {
  [ -n "${reader:-}" ] || return 0
  if p_jobruns "$reader"; then
    # The reader shares the loop's process group. Stop only its tree.
    local -a frozen
    mapfile -t frozen < <(freeze "$reader")
    kill -KILL "${frozen[@]}" 2>/dev/null
  fi
  wait "$reader" 2>/dev/null || :
  reader=''
}

issuesstart() { # <loop pid> <running cards>
  # The first turn without cards needs a read that can see their follow-ups.
  if [ -z "$serve$nopack" ] && [ "$2" = 0 ] && [ -z "${!mine[*]}" ] && [ -z "$issueafter" ]; then
    issueafter=${EPOCHREALTIME//[!0-9]/}
    [ -z "$reader" ] || kill -URG "$reader"
  fi
  if [ -n "$nopack" ]; then
    issuesend
  elif [ -z "$reader" ]; then
    issuereader "$1" 8>&- </dev/null & reader=$!
  elif ! p_jobruns "$reader"; then
    echo "conveyor: the issue reader stopped" >&2
    exit 1
  fi
}
onlyreport() { # <issues> what a run limited by --only will not build by itself, said at its start
  local issues=${1-}
  local q w # q goes to jq as a file: as an argument it is over the kernel limit with a few hundred open issues
  if w=$(ghwait); then
    echo "conveyor: $w; the dependencies of the listed issues are not checked" >&2; return 0
  fi
  q=$(upnext "$issues" '' all) \
    || { echo "conveyor: the open issues could not be read: the dependencies of the listed issues are not checked" >&2; return 0; }
  jq -r --argjson only "$ONLY" --slurpfile qs <(printf '%s\n' "$q") --slurpfile cards <(recs) "$DEPS"'$qs[0] as $q |
    map(.number) as $open | (cycles($cards) | add // []) as $cyc | ($q | INDEX(.number)) as $in | ($cards | map(.issue)) as $taken
    | ($only[] | select(IN($open[]) | not) | "conveyor: #\(.) is not open: nothing to build"),
      (.[] | select(.number | IN($only[])) | .number as $n | $in[$n | tostring] as $e
        | ([needs[] | select(IN($open[]) and (IN($only[]) | not)) | "#\(.)"] + [farneeds[] as $r | select(.far[$r].open != false) | $r]) as $out
        | (select($out != []) | "conveyor: #\($n) depends on \($out | join(", ")), outside this run: it waits until \(if ($out | length) == 1 then "that issue closes" else "those close" end)"),
          (select($n | IN($cyc[])) | "conveyor: #\($n) is in a dependency cycle: it will not be picked"),
          (select($n | IN($taken[]) | not) | if (.parts // []) != [] then "conveyor: #\($n) is a parent: it is not built, " + ([.parts[] | select(.open) | .ref]
              | if . == [] then "and its parts are all closed: the loop closes it at its next turn" else "its open parts \(join(", ")) are built in its place, and it closes when each is closed or landed" end)
            elif $e == null then "conveyor: #\($n) is kept off the belt by a label: it will not be picked"
            elif $e.hold then "conveyor: #\($n) is held: the run waits until it is released"
            elif $e.rule != null then "conveyor: #\($n) is excluded by the rule \($e.rule): it will not be picked" else empty end))' <<<"$issues"
}
