# SPDX-License-Identifier: Apache-2.0
# The list ONLY is for a run limited by --only that asks for the open issues (turnask(), lib/run.sh): the
# issues the run names (ONLYNAMED, given) and the closed GitHub sub-issues of this repository under them now, at any
# depth, printed. The pick grows ONLY from the open issues alone (snapshot/upnext/, testpick(): the parts of an open one,
# and each whose parent, its umbrella, is in ONLY), so a closed part gave no follow-up and no part of its own. Read
# again at each refresh: a part that closes during the run (landed and closed by its push) is taken in, and one moved to
# another parent is let go. An open part is left to that pick, which reads its parent as GitHub has it then. A deleted
# issue (gh fails, its answer on stdout: the repository, the issue NOT_FOUND) has no parts, so the others are still read;
# any other read that fails prints nothing and fails, so ONLY stays as it is, and says so.
onlyparts() { # <the named issues json>
  local n p r i=0 walk=$1 only=$1
  # The walk, by index: the named issues and each part found under them, open or closed, read in turn and none twice.
  while n=$(jq -r --argjson i "$i" '.[$i] // empty' <<<"$walk") && [ -n "$n" ]; do i=$((i + 1))
    r=$(gh_run api graphql -F owner='{owner}' -F repo='{repo}' -F n="$n" -f query='query onlyParts($owner: String!, $repo: String!, $n: Int!) {
      repository(owner: $owner, name: $repo) { nameWithOwner issue(number: $n) { subIssues(first: 100) { nodes { number state repository { nameWithOwner } } } } } }' 2>/dev/null) || :
    p=$(jq -ce --argjson q "$walk" 'if (.errors // []) == [] then .data.repository | .nameWithOwner as $me | [.issue.subIssues.nodes[] | select(.repository.nameWithOwner == $me and (.number | numbers | IN($q[]) | not)) | {number, state}] elif (.data.repository.nameWithOwner | strings) and .data.repository.issue == null and all(.errors[]; .type == "NOT_FOUND") then [] else empty end' <<<"$r" 2>/dev/null) \
      && walk=$(jq -c --argjson p "$p" '. + [$p[].number]' <<<"$walk") \
      && only=$(jq -c --argjson p "$p" '. + [$p[] | select(.state == "CLOSED") | .number]' <<<"$only") \
      || { echo "conveyor: the parts of #$n could not be read: the run keeps the parts it read before" >&2; return 1; }
  done
  printf '%s\n' "$only"
}

# The loop forwards wakes to this job. A wake during a read asks for one more read.
# WINCH wakes the loop without sending its own notification back to the reader.
issuereader() { # <loop pid>
  local timer='' pending='' gap err=$ISSUES.err msg until began nopack told=''
  [ -e "$ISSUES" ] || touch "$ISSUES.waiting" || return 1
  trap 'pending=1; [ -z "$timer" ] || kill "$timer" 2>/dev/null' URG
  while kill -0 "$1" 2>/dev/null; do
    pending=''
    packturn
    gap=$POLL
    if [ -z "$nopack" ] && ! ghwait >/dev/null; then
      began=$SECONDS
      # Keep the last failure visible to the Board while the next read waits for GitHub.
      if asked >/dev/null 2>"$err.new"; then
        [ ! -s "$err.new" ] || cat "$err.new" >&2
        rm -f "$err" "$err.new" "$ISSUES.waiting" || return 1
        kill -WINCH "$1" || return 1
        # A retry can predate the wake handler. If this read missed it, read again before sleeping.
        [ -z "$pending" ] && [ ! -s "$ISSUES.retry" ] || continue
        if [ -n "$serve" ] && jq -e '.running == 0' "$SAYS" >/dev/null; then gap=$IDLE; fi
        # Count from the start of the read. Leave a second before the sample expires.
        (( gap < SAMPLE )) || gap=$((SAMPLE > 1 ? SAMPLE - 1 : 1))
        gap=$((gap - (SECONDS - began)))
        (( gap > 0 )) || continue
      else
        mv -f "$err.new" "$err" || return 1
        msg=$(<"$err")
        echo "conveyor: the open issues could not be read. $msg" >&2
        if ghlimited "$msg"; then
          until=$(ghreset "$(ghretryafter "$msg")") && ghlimitput "$until" || echo "conveyor: cannot save GitHub's reset time" >&2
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
  # The first check without cards needs a read that can see their follow-ups.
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
              | if . == [] then "and its parts are all closed: the loop closes it when it checks the parts" else "its open parts \(join(", ")) are built in its place, and it closes when each is closed or landed" end)
            elif $e == null then "conveyor: #\($n) is kept off the belt by a label: it will not be picked"
            elif $e.hold then "conveyor: #\($n) is held: the run waits until it is released"
            elif $e.rule != null then "conveyor: #\($n) is excluded by the rule \($e.rule): it will not be picked" else empty end))' <<<"$issues"
}
