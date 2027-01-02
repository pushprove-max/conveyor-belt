# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh push-stop [--job <id>] [--why <text>]`: ends the push job that the push record ($PUSHING, pushing() in lib/push.sh)
# names, with each process it started, and records the push as stopped. Exit 2: refused, with the reason and nothing
# signaled; 1: a process did not end, or the stop could not be recorded. Sourced by conveyor.sh.
# A Foreman's stop (one from its session or its ask, pylib/foreman/common.py ask_line(), or one with --job) ends a push
# only while the standing kind push-stop (lib/standing.sh) is on and the act it logs holds nothing that waits for the
# owner (heldlist()): there is no other way for it, so else the owner runs this command, or turns a kind that is off on.
# It holds the pack's lock, which each write of these takes, from its read of them until the push has ended, so once
# `auto standing push-stop off` or `auto reserved add` returns, no stop it forbids signals a process.
# It needs --why and --job, the id of the push it looked at (pushing.job of health), and is refused unless the record has
# that id, so a stop decided for one push ends no later one, also one that got the same pid. It writes its reason to the
# ruling log before the first signal: a stop that cannot be logged stops nothing.
# Whether one of the two allowed cases holds is the Foreman's to judge (foreman/procedures.md, A slow push).
# It holds the push's lock (pushshut(), lib/pushrun.sh) from its read of the record to its end. The push writes the
# stage hook (push for Push anyway) under that lock before it starts `git push`, so it waits there and is ended, or has started it and is left.
# A new push and the worker's next decision wait for the lock too.
# --in-hook, which Push anyway alone gives (anywaystop(), lib/pushanyway.sh), ends a push in its pre-push hook too. git
# push sends nothing while the hook runs, so the push is frozen first, then the hook must still run (hookruns(),
# lib/push.sh), else it goes on. Exit 3: it could not be ended for that, or as it writes its result; it can be tried again.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1 # taheld(): whether a Foreman session runs this
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
names || exit 1

# The caller's at holds the start time of each process found, by pid. A start time names one process, so a pid used
# again is not taken for it (p_started(), lib/portable.sh).
# stopalive: those of at that still run, one a line. A zombie has ended.
stopalive() {
  local p st s
  LC_ALL=C ps -A -o pid= -o stat= -o lstart= | while read -r p st s; do
    [[ $st == *Z* || ${at[$p]:-} != "$s" ]] || echo "$p"
  done
}
# Freezes <pid> and every process under it, and adds them to at. Each one's start time is read as it is found and checked
# again just before its signal, so a pid that another process has by then gets none. Not freeze() (lib/runjobs.sh),
# which signals each pid it finds unchecked. A process is frozen before those under it are looked for, so it starts no more.
stopfreeze() { # <pid> <its start>
  local p pp s
  p_alive "$1" "$2" && kill -STOP "$1" 2>/dev/null || return 0
  at[$1]=$2
  while read -r p pp s; do
    [ "$pp" != "$1" ] || stopfreeze "$p" "$s"
  done < <(LC_ALL=C ps -A -o pid= -o ppid= -o lstart=)
}
# Freezes each process that carries the push's mark in its environment and is not in at yet: one that a process of the
# push left behind as it ended is under none of them. Its environment is read again just before the signal.
stopmarked() { # CONVEYOR_PUSH_JOB=<the push's job>
  local p s
  for p in $(ps axeww -o pid=,args= | awk -v m="$1" 'index($0 " ", " " m " ") { print $1 }'); do
    [ -z "${at[$p]:-}" ] && [ "$p" != "$$" ] && s=$(p_started "$p") && p_envhas "$p" "$1" && stopfreeze "$p" "$s"
  done
}
stopsignal() { # <signal>: to each process of at that still runs, one by one, never to a process group
  local p
  for p in $(stopalive); do kill "-$1" "$p" 2>/dev/null; done
}
# Whether each process of at is frozen or has ended, within 2 s: a signal sent is not yet one that took effect.
stopfrozen() {
  local i p st s left
  for ((i = 0; i < 40; i++)); do
    left=''
    while read -r p st s; do [[ $st == *[ZTt]* || ${at[$p]:-} != "$s" ]] || left=1; done < <(LC_ALL=C ps -A -o pid= -o stat= -o lstart=)
    [ -n "$left" ] || return 0
    sleep 0.05 # sleep: a process that another shell started gives no event as it stops
  done
  return 1
}
# Ends the job: all frozen, told TERM and let go on, so a test can remove what it made; those still there 3 s later are
# killed, with all they started since. Prints each process that is left, and fails, when one does not end. With a hook's
# trace, the job goes on and the exit is 3 unless that hook runs while all are frozen.
stopjob() { # <pid> <its start> CONVEYOR_PUSH_JOB=<its job> [<trace2 event file>]
  local -A at=()
  local i left=''
  p_alive "$1" "$2" || return 1
  stopfreeze "$1" "$2"
  stopmarked "$3"
  if [ -n "${4:-}" ] && ! { stopfrozen && hookruns "$4"; }; then stopsignal CONT; return 3; fi
  stopsignal TERM
  stopsignal CONT
  for ((i = 0; i < 30; i++)); do
    left=$(stopalive)
    [ -n "$left" ] || break
    sleep 0.1 # sleep: an ended process that is not this shell's child gives no event to wait on
  done
  for ((i = 0; i < 20; i++)); do
    for left in $(stopalive); do stopfreeze "$left" "${at[$left]}"; done
    stopmarked "$3"
    left=$(stopalive)
    [ -n "$left" ] || return 0
    stopsignal KILL
    sleep 0.1 # sleep: as above
  done
  echo "$left"
  return 1
}

pushstop() { # <why, or ""> <the job of the one push to stop, or ""> <1 with --in-hook, or "">
  local late=2 trace='' gate pack='' r pid start job sha card issue by stage closing since plog=null arun='' arun_id='' aslug='' abran='' aremote='' rc=0 left wt who why='' fm='' act id=''
  { exec {gate}>>"$PUSHED.gate"; } 2>/dev/null && flock "$gate" || { echo "conveyor: push-stop: the lock $PUSHED.gate could not be taken; nothing stopped" >&2; return 1; }
  [ -e "$PUSHING" ] || { echo "conveyor: push-stop: no push runs; nothing stopped" >&2; return 2; }
  r=$(jq -ce 'select(.pid | type == "number") | .log //= "" | .closing //= false | .actionsRun //= "" | .actionsRunId //= "" | .actionsSlug //= "" | .actionsBranch //= "" | .actionsRemote //= ""' "$PUSHING" 2>/dev/null) \
    && jqget "$r" pid pid procStarted start job job sha sha card card issue issue by by stage stage closing closing started since log plog actionsRun arun actionsRunId arun_id actionsSlug aslug actionsBranch abran actionsRemote aremote \
    || { echo "conveyor: push-stop: the push record $PUSHING could not be read; nothing stopped" >&2; return 1; }
  [ "$start" != null ] && [ -n "$start" ] && [ "$job" != null ] \
    || { echo "conveyor: push-stop: the push record does not say when process $pid started, so it cannot be checked; nothing stopped" >&2; return 2; }
  p_alive "$pid" "$start" \
    || { echo "conveyor: push-stop: no push runs: the process of the push record ($pid, started $start) has ended; nothing stopped" >&2; return 2; }
  [ -z "$3" ] || late=3
  [ "$late:$stage" != 3:hook ] || ! hookruns "$CARDS/push.trace" || trace=$CARDS/push.trace
  case $trace:$stage in :hook | :push | :pushed | :ended)
    echo "conveyor: push-stop: git push to $REMOTE has started for ${sha:0:12}, so the push cannot be stopped safely; nothing stopped" >&2; return $late ;;
  esac
  [ "$closing" != true ] || { echo "conveyor: push-stop: the push of ${sha:0:12} is writing its result; nothing stopped" >&2; return $late; }
  taheld '{}' # sets fm in a Foreman session, and a why that is not this command's
  [ -z "$2" ] || fm=1
  who=${fm:+the Foreman}; who=${who:-${USER:-cli}}; why=${1:-no reason given}
  if [ -n "$fm" ]; then
    [ -n "$1" ] && [ -n "$2" ] || { echo "conveyor: push-stop: a stop by the Foreman needs --job <pushing.job of health> and --why <reason>; nothing stopped" >&2; return 2; }
    [ "$job" = "$2" ] || { echo "conveyor: push-stop: the push that runs is job $job, of ${sha:0:12}, not $2; nothing stopped" >&2; return 2; }
    act="Stop the push of ${sha:0:12}: $why"
    stopallowed "$act" || return # lib/pushanyway.sh; it sets pack
  fi
  # Ended part way, this command would leave the push frozen or its record behind.
  trap '' INT TERM HUP
  if [ -n "$fm" ]; then
    id=$(standinglog push-stop "$act") \
      || { echo "conveyor: push-stop: the reason is not in the ruling log; nothing stopped" >&2; return 1; }
  fi
  left=$(stopjob "$pid" "$start" "CONVEYOR_PUSH_JOB=$job" "$trace") || rc=$?
  [ $rc != 3 ] || { echo "conveyor: push-stop: the pre-push hook of ${sha:0:12} has just ended, so the push cannot be stopped safely; nothing stopped${id:+, though its reason is logged as $id}" >&2; return 3; }
  [ $rc = 0 ] \
    || { echo "conveyor: push-stop: these processes of the push did not end: ${left:-none could be checked}; the push is not recorded as stopped${id:+, though its reason is logged as $id}" >&2; return 1; }
  # Let go before record() below takes the records' lock: a retry takes that one first, then the pack's (commands/retry.sh).
  [ -z "$pack" ] || exec {pack}>&-
  [ -z "$id" ] || echo "Done without asking (push-stop): Stopped the push of ${sha:0:12}: $why; logged as $id."
  if [ -n "$aslug" ]; then
    if [ -n "$arun" ]; then
      sa_cancel_run "$aslug" "$arun" >&2 || :
    elif [ -n "$arun_id" ]; then
      sa_cancel_run_id "$aslug" "$arun_id" >&2 || :
    fi
  fi
  if [ -n "$abran" ]; then
    if [ -n "$aremote" ]; then
      pushactions_delete_branch "$MAIN" "$aremote" || rc=1
    else
      echo "conveyor: push-stop: the push record $PUSHING does not name the repository that holds $abran, so it was not deleted" >&2
      rc=1
    fi
  fi
  for wt in "$CARDS/push" "$CARDS/pushtest" "$CARDS/pushtest.at" "$CARDS/pushhook" "$CARDS/pushquick"; do
    git worktree remove --force --force "$wt" 2>/dev/null # twice: git keeps a worktree locked while it makes it
    pushwt "$wt"
    [ ! -e "$wt" ] || { echo "conveyor: push-stop: the push worktree $wt could not be removed" >&2; rc=1; }
  done
  rm -rf "$CARDS/pushtest.checks" "$CARDS/pushtest.lint" "$CARDS/push.trace" "$CARDS/push.limit" "$CARDS/push.held" "$PUSHING".[0-9]*
  jq -cn --arg s "$sha" '{sha: $s, time: (now | todate)}' > "$PUSHSTOP.new" && mv -f "$PUSHSTOP.new" "$PUSHSTOP" \
    || { echo "conveyor: push-stop: $PUSHSTOP could not be written, so the next push may start at once" >&2; rc=1; }
  # record() exits when it cannot write the line. The push's result is written all the same.
  ( record "$card" "$issue" push stopped "$(jq -cn --arg s "$sha" --arg r "by $who: $why" --arg at "$since" --arg l "$plog" \
    '{sha: $s, reason: $r, sec: (now - ($at | fromdate) | floor)} + (if $l == "" then {} else {log: $l} end)')" ) || rc=1
  ( pproc=$pid pwhy='' pcheck='' PUSHBY=$by; [ "$by" != loop ] || PUSHBY=''
    pstopped=$(jq -cn --arg by "$who" --arg why "$why" '{by: $by, why: $why}'); pushlast "$card" "$issue" ) || rc=1
  [ ! -e "$PUSHING" ] || { echo "conveyor: push-stop: the push record $PUSHING is not cleared" >&2; rc=1; }
  [ "$rc" = 0 ] || { echo "conveyor: push-stop: the push of ${sha:0:12} is ended, but its stop is not fully recorded" >&2; return 1; }
  echo "conveyor: push-stop: the push of ${sha:0:12} is stopped by $who: $why"
}

shift
stopwhy='' stopid='' inhook=''
while [ $# != 0 ]; do
  case $1 in
    --in-hook) inhook=1; shift; continue ;;
    --job) [[ ${2:-} =~ ^[1-9][0-9]*\.[0-9]+$ ]] || { echo "conveyor: push-stop: --job needs the push's id (pushing.job of health); nothing stopped" >&2; exit 2; }
      stopid=$2 ;;
    --why) [[ ${2:-} == *[![:space:]]* && $2 != *$'\n'* ]] || { echo "conveyor: push-stop: --why needs one line of text; nothing stopped" >&2; exit 2; }
      stopwhy=$2 ;;
    *) echo "usage: conveyor.sh push-stop [--job <id>] [--why <text>]" >&2; exit 2 ;;
  esac
  shift 2
done
pushstop "$stopwhy" "$stopid" "$inhook"
