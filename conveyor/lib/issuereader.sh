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
