# SPDX-License-Identifier: Apache-2.0
# The records lock serializes a landing with the worker's last look at main. Only the
# handoff runs under it. In particular, a card that lands during a run need not signal it.
poststart() { # <pass base> <parent> <landing>
  pushbatch && return 0
  local post=${STATE%/*}/postcheck pid='' started base=$1 good=$1
  [ "$1" != "$2" ] || [ -e "$post.running" ] || [ -e "$post.error" ] || return 0
  if [ -e "$post.running" ]; then
    read -r pid started < "$post.running" && p_alive "$pid" "$started" && return 0
    posterror "The previous run stopped before it finished (process $pid)."
  fi
  if [ -e "$post.base" ]; then
    read -r base good < "$post.base" && [[ $base =~ ^[0-9a-f]+$ && $good =~ ^[0-9a-f]+$ ]] ||
      { posterror "Cannot read the two commits in $post.base."; return 1; }
  else
    echo "$base $good" > "$post.base" || { posterror "Cannot write $post.base."; return 1; }
  fi
  # Close the machine, loop and records descriptors and the pipe that returns land's answer.
  ( postworker "$base" "$good" "$3" ) </dev/null >&2 4>&- 8>&- 9>&- &
  pid=$!
  started=$(p_started "$pid") && echo "$pid $started" > "$post.running" ||
    posterror "Could not start or track the run on $3."
}

posterror() {
  echo "conveyor: checks after landing on main: $*" >&2
  printf '%s\n' "$*" > "$post.error" && rm -f "$post.running"
}

# Compare under the same lock as land(), so the next landing either joins this run or starts its own.
postfinish() { # <tip> <last good>
  local tip
  tip=$(git rev-parse "refs/heads/$BRANCH") &&
    echo "$1 $2" > "$post.new" && mv -f "$post.new" "$post.base" &&
    rm -f "$post.error" || return 1
  if [ "$tip" = "$1" ]; then rm -f "$post.running"
  else echo "$tip"; fi
}

# Keep lint on stdout, product checks on fd 3 and test.checkCommand on fd 4 until checkred assigns them.
postchecks() { # <worktree> <base> <tip> <lint worktree name>
  local rc
  POSTFAIL=()
  if lintrule; then
    lintrun "$1" "$2" "$4" "$1.lint"; rc=$?
    if [ "$rc" = 1 ]; then
      jq -r '.reported[] | "\(.file):\(.line): \(.text)"' "$1.lint" || return 2
      POSTFAIL+=(lint)
    elif [ "$rc" != 0 ]; then echo "Lint could not run: $LINT_WHY"; return 2; fi
  fi
  checks "$1" "$2" "$3" >&3 2>&1; rc=$?
  [ "$rc" -lt 2 ] || return 2
  [ "$rc" = 0 ] || POSTFAIL+=(checks)
  CONVEYOR_CHECKS_BASE=$2 treecheck "$1" post >&4 2>&1; rc=$?
  [ "$rc" -lt 2 ] || return 2
  [ "$rc" = 0 ] || POSTFAIL+=(test.checkCommand)
  [ "${#POSTFAIL[@]}" = 0 ]
}

postreport() { # <base> <last good> <tip> <worktree> <output folder> <lint name> [<batch landings>]
  local wt=$4 dir=$5 rc=2 entry
  { postchecks "$wt" "$1" "$3" "$6"; rc=$?; } 3>"$dir/checks" 4>"$dir/command" >"$dir/lint" 2>&1
  if [ "$rc" = 1 ]; then
    if [ "$#" = 7 ]; then
      pushshut pushclosing true # the push's own run: its fix card is made next, and push-stop must not end it part way
      awk 'NF {print substr($1,1,12) " card " $2 " (#" $3 ")"}' <<<"$7" > "$dir/landings"
    else
      git rev-list "$2..$3" > "$dir/commits" &&
        { endedrecs && recs; } | jq -r --rawfile ids "$dir/commits" '
          select(.step == "landed" and (.sha as $s | $ids | split("\n") | index($s))) |
          "\(.sha[:12]) card \(.card) (#\(.issue))"' > "$dir/landings"
    fi &&
      entry=$(jq -cn --arg base "$1" --rawfile landings "$dir/landings" --rawfile lint "$dir/lint" \
        --rawfile checks "$dir/checks" --rawfile command "$dir/command" --args '
        {checks: $ARGS.positional, base: $base, landings: $landings,
         output: {lint: $lint, checks: $checks, "test.checkCommand": $command}}' "${POSTFAIL[@]}") &&
      checkred "$3" "${POSTFAIL[*]}" post "$entry" || rc=2
  fi
  [ "$rc" -lt 2 ] || cat "$dir/lint" "$dir/checks" "$dir/command" >&2
  return "$rc"
}

postrun() { # <base> <last good> <tip>
  local dir=$CARDS/mainrun/postcheck wt rc POSTFAIL=()
  wt=$dir/tree
  # Only the registered worker gets here. Clear a killed worker's checkout outside the landing lock.
  if [ -d "$dir" ]; then
    [ ! -e "$wt/.git" ] || git worktree remove --force "$wt" || return 2
    rm -rf "$dir" || return 2
  fi
  mkdir -p "$dir" || return 2
  git worktree add -q --detach "$wt" "$3" || { rmdir "$dir"; return 2; }
  rc=2
  if deps "$wt"; then
    postreport "$1" "$2" "$3" "$wt" "$dir" postcheck
    rc=$?
  fi
  git worktree remove --force "$wt" && rm -rf "$dir" || return 2
  return "$rc"
}

postworker() {
  local base=$1 good=$2 tip=$3 rc next
  unset CONVEYOR_CARDRUN LOCKHELD CARDCTL
  # Keep the loop's record socket in the shell for checkred/stdb, not in check or deps subprocesses.
  export -n CONVEYOR_STDB_SOCK
  # Wait for land() to publish this PID. A worker it could not register must never run untracked.
  locked grep -q "^$BASHPID " "$post.running" || { echo "conveyor: checks on $tip could not register" >&2; return 1; }
  while [ -n "$tip" ]; do
    ( postrun "$base" "$good" "$tip" ); rc=$?
    if [ "$rc" -gt 1 ]; then
      locked posterror "The run on $tip could not start or stopped before it finished (exit $rc)."
      return 1
    fi
    [ "$rc" != 0 ] || good=$tip
    next=$(locked postfinish "$tip" "$good") || { locked posterror "Could not save the result on $tip."; return 1; }
    base=$tip tip=$next
  done
}
