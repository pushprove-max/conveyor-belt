# SPDX-License-Identifier: Apache-2.0
# The projects of this machine, "<repo> TAB <main> TAB <engine>" one a line: the host file's records (as the Foreman
# reads them, foreman/lib.sh records), or, when it has no records key, this checkout alone; none when its records are
# an empty list (the last project was removed). <engine> is "checkout" for a record run from its own checkout's code
# (its "engine": "checkout": the plugin's own belt, whose pack names no plugin to follow or pin), else empty. Fails,
# saying why, when they do not read: the whole file is read, so one cut short or with anything after its one value is
# not taken for a file with no records; an engine other than "checkout" does not read either, so a record mistyped is
# never run on another engine than the one it names.
projects() {
  jq -rs --arg r "$REPO" --arg m "$MAIN" 'if length == 1 then .[0] else error("not one value") end | (.records // [{repo: $r, main: $m}])
    | if type == "array" and all(type == "object" and (.repo | type == "string" and test("^[A-Za-z0-9._-]+$"))
        and (.main | type == "string" and startswith("/")) and (.engine | . == null or . == "checkout")) and (map(.repo) | unique | length) == length then .[] else error("records") end
    | "\(.repo)\t\(.main)\t\(.engine // "")"' "$HOST" 2>/dev/null \
    || { [ ! -e "$HOST" ] && printf '%s\t%s\t\n' "$REPO" "$MAIN"; } || { echo "conveyor: the records of $HOST are not understood" >&2; return 1; }
}
# <main>: the cards folder of the record whose main checkout that is, as its own commands find it (the name its state
# folder keeps, beside the checkout); fails when it has no name kept (it made no folder).
reccards() {
  local st k
  st=$(env -u CONVEYOR_CARDS CONVEYOR_MAIN="$1" "$BASH" "$HERE/conveyor.sh" state-dir 2>/dev/null) && k=$(keptcards "$st/cards-folder") || return 1
  printf '%s\n' "$(dirname "$1")/$k"
}
# conveyor.sh machine: the machine's one Conveyor (docs/setup.md, Run). One a machine (MACH/run's lock; MACH/loop.json names
# it, for doctor): it keeps one loop running for each project of the host file's records, each `serve` in its own
# main checkout, on its own state folder, cards folder, pack, pin, issue repo and push, so nothing of one project is
# read or written by another's card; the machine's cap and room (room()) are over them all. A record added is
# served from the next check; a loop whose record is gone is stopped; a loop that ends is started again after
# MACHINE_RESTART seconds. Each loop's output is its lines with its repo in front. TERM ends every loop and all under
# it (its cards, their sessions, reviews and tests), then this, within seconds (machinestop); a TERM sent while its
# service runs, by no stop of it, ends nothing (machinenostop). Any other end (INT too) says why, on its last line
# (machineend).
# A loop runs the machine's own Conveyor (this file's), which restarts it on its project's pin or taken commit; a
# record run from its own checkout ("engine": "checkout") runs that checkout's conveyor.sh instead, which restarts on
# the checkout's new code as its HEAD moves to a commit that changes engine code (stale(), lib/install.sh). A record
# whose engine changes is a record gone and one added: its loop is stopped and started again on the other.
MACHINE_POLL=5 MACHINE_RESTART=10
# <pid>...: ends each of them and every process under it. Each is stopped before the processes under it are listed
# (freeze), so none starts another unseen; all are then told TERM and go on, and those still there 3 s later are
# killed, with all they started since. One started on TERM by a process that then ended is under none of them any
# more: it is still in its starter's process group, and every group of theirs is killed whole. Each loop is a group
# of its own (machineloop), and so is each session, review and test (timeout's), so none of those groups holds a
# process the machine's Conveyor did not start; its own group is never one of them. They go on from the last listed
# to the first, each before the one that started it: a group whose members are stopped as the process over it ends is
# given HUP by the system, and a session would end on that before it has handled its TERM.
# One started on TERM in a group of its own (setsid) by a process that then ended is in none of those groups either:
# it is found as machineleft finds it, and killed with all under it, again until none is left. Then the loops'
# output, which nothing writes to any more, is given a moment to be written out by its readers (MACHINE_READERS).
# Each process it stops is told to its guard (machineguard) as it is stopped, and the guard is told "done" only once
# the stop is over: a caller ended part way (a service manager's kill, a hook at its time limit) leaves no process
# stopped (state T) for good, as the guard ends them. Bug: such a caller left the loops and their cards stopped until
# the owner sent them CONT by hand.
machinestop() {
  local all grp i=0 p left k g='' gp='' f=$MACH/stop.$BASHPID
  # The guard: a process group of its own (so a kill of the caller's group misses it), without the machine's lock
  # (fd 8), so a next machine starts while it ends the stop. Without one, the stop goes on unguarded.
  rm -f "$f"; if mkfifo "$f" 2>/dev/null; then
    set -m; machineguard < "$f" 8>&- & gp=$!; set +m
    exec {g}>"$f"; rm -f "$f"
  fi
  all=$(machinefreeze "$g" "$@")
  if [ -n "$all" ]; then
    grp=$(ps -o pgid= -p "$(paste -sd, - <<<"$all")" 2>/dev/null | tr -d ' ' | sort -u | grep -vx "$(ps -o pgid= -p $$ | tr -d ' ')")
    machineends "$g" $all
    for p in $grp; do kill -KILL -- "-$p" 2>/dev/null; done
  fi
  i=0; while left=$(MACHINE_GUARD=$gp machineleft); [ -n "$left" ] && [ $((i++)) -lt 20 ]; do mapfile -t k < <(machinefreeze "$g" $left); kill -KILL "${k[@]}" 2>/dev/null; done
  [ -z "$g" ] || { echo 'done' >&"$g"; exec {g}>&-; wait "$gp" 2>/dev/null; }
  i=0; while kill -0 $MACHINE_READERS 2>/dev/null && [ $((i++)) -lt 10 ]; do sleep 0.1; done
}
# <fd of the guard, or ""> <pid>...: freeze's of each, one a line, each also written to the guard as it is stopped. A
# guard gone (killed) takes none, and the stop goes on.
machinefreeze() {
  local p k g=$1; shift
  for p in "$@"; do freeze "$p"; done | { trap '' PIPE; while read -r k; do echo "$k"; [ -z "$g" ] || { echo "$k" >&"$g"; } 2>/dev/null; done; }
}
# <fd of the guard, or ""> <pid>...: each, all stopped, told TERM, then let go on, the last listed first; those still
# there 3 s later are killed, with all they started since.
machineends() {
  local p k g=$1 back='' i=0; shift
  for p in "$@"; do back="$p $back"; done
  kill -TERM "$@" 2>/dev/null; kill -CONT $back 2>/dev/null
  # One that has ended and is not waited for yet is still listed (Z): it is gone.
  while [ -n "$(ps -o stat= -p "$(IFS=,; echo "$*")" 2>/dev/null | grep -v Z)" ] && [ $((i++)) -lt 30 ]; do sleep 0.1; done
  mapfile -t k < <(machinefreeze "$g" "$@"); kill -KILL "${k[@]}" 2>/dev/null
}
# machinestop's guard, on its input: the pids it stops, one a line, then "done". An input that ends with no "done"
# (its caller ended part way) has the stop ended here as machinestop ends it (machineends): no process it stopped is
# left stopped. It ignores the signals that end the machine, so it outlives a caller ended by one.
machineguard() {
  local p all=()
  trap '' TERM INT HUP QUIT USR1 USR2 ALRM PIPE
  while read -r p; do [ "$p" != 'done' ] || return 0; [[ ! $p =~ ^[0-9]+$ ]] || all+=("$p"); done
  [ ${#all[@]} = 0 ] || machineends '' "${all[@]}"
}
# What the machine's Conveyor before this one left when it ended: every process that carries its mark (MACH/loop.json's
# mark; an engine of before that field wrote none, and its mark was CONVEYOR_MACHINE_ID=<its pid>.<a number>) is ended
# as machinestop ends what it stopped (machineends). Called by the next machine under the machine's lock, before it
# writes loop.json; nothing when none ran before, or it still runs. Bug (#2709): on the first plugin update to the stop's
# guard (machineguard), install-service's restart stopped an engine of before it, the service manager's kill cut that
# stop short after its freeze, and its loop and card stayed stopped (T), the loop holding its project's run lock, so
# the new machine's loop never ran.
machinegone() {
  local p t m all
  IFS=$'\t' read -r p t m < <(jq -r '[.pid, .started, .mark // ""] | @tsv' "$MACH/loop.json" 2>/dev/null) \
    && [[ $p =~ ^[1-9][0-9]*$ ]] && ! p_alive "$p" "$t" || return 0
  all=$(ps axeww -o pid=,args= | awk -v m="$m" -v pre="CONVEYOR_MACHINE_ID=$p." -v me=$$ \
    '$1 != me && (m != "" ? index($0 " ", " " m " ") : index($0, " " pre)) { print $1 }')
  [ -n "$all" ] || return 0
  echo "conveyor: the machine's Conveyor before this one (pid $p) left processes of its own ($(grep -c . <<<"$all")): they are ended" >&2
  machineends '' $all; return 0 # its status is its last kill's, of none when all ended on TERM
}
# What this process started that is under nothing it knows any more (its parent ended): on Linux its own children
# (it is their subreaper: machineloop), but the readers of its loops' output; and every process that carries its mark
# in its environment (MACHINE_MARK: all it started and all those started, where they kept it; the only way to find
# one where no process can be made a subreaper, macOS). Asked in a $( ): the mark is taken out there, or the programs
# that look for it would carry it themselves. One that has ended and is not waited for yet (Z) is gone. The reader of
# its own stderr (machineerr, MACHINE_ERRPID) is never one: it ends with this process, once it has written this
# process's last line (machineend, which waits for it) or, on the stop, which says nothing, once that stderr closes.
# Nor is machinestop's guard (MACHINE_GUARD, its pid, set for this call): it ends once that stop is over.
machineleft() {
  local me=$BASHPID m=$MACHINE_MARK
  unset "${m%%=*}"
  { ps -axo pid=,ppid=,stat= | awk -v p=$$ -v me="$me" -v rd="$MACHINE_READERS " '$2 == p && $1 != me && $3 !~ /^Z/ && !index(rd, " " $1 " ") { print $1 }'
    ps axeww -o pid=,args= | awk -v m="$m" 'index($0 " ", " " m " ") { print $1 }'; } | sort -u | grep -vxF -e "${MACHINE_ERRPID:-}" -e "${MACHINE_GUARD:-}"
}
# The run lock held while loop.json names a loop that is gone (saysloop(), lib/paths.sh): that loop was killed alone (a
# stop of it, as after an update), and what holds its lock is its cards' processes (forks of it, so still `conveyor.sh
# serve` or `run`), which go on with no loop over them (issue 2710). Each process that holds the run file open and
# runs conveyor.sh run or serve is ended with all under it (freeze(), lib/runjobs.sh: TERM, then KILL for one still there
# 3 s later, as machinestop() above), and the lock taken on fd 8: one engine runs after it. A process that only tries
# the lock (health) is none of them. In run() (lib/run.sh), under its start lock, with fd 8 open on the run file and
# refused; 1 when loop.json names no gone loop, or the lock is still held 10 s later.
runreap() {
  local h all left p i=0
  saysloop; [ $? = 1 ] || return 1
  exec 8>&- # this shell's own fd on the run file, then no holder
  h=$(p_holders "$STATE.run" | grep -vxF "$$") && [ -n "$h" ] \
    && h=$(p_procs | awk -v h=" $(paste -sd' ' - <<<"$h") " 'index(h, " " $1 " ") && $0 ~ /conveyor\.sh (run|serve)( |$)/ { print $1 }') || h=''
  all=$(for p in $h; do freeze "$p"; done)
  if [ -n "$all" ]; then
    echo "conveyor: the loop loop.json names is gone, and its cards' processes ($(paste -sd' ' - <<<"$h")) still held its run lock: they are ended, with all under them" >&2
    kill -TERM $all 2>/dev/null; kill -CONT $all 2>/dev/null
    # ps fails once one of them is gone, after the lines of the others: no failure here, under the engine's pipefail.
    while left=$({ ps -o pid=,stat= -p "$(paste -sd, - <<<"$all")" 2>/dev/null || :; } | awk '$2 !~ /Z/ { print $1 }') && [ -n "$left" ] && [ $((i++)) -lt 30 ]; do sleep 0.1; done
    [ -z "$left" ] || kill -KILL $left 2>/dev/null
  fi
  exec 8>>"$STATE.run" && flock -w 10 8
}
# Whether this process is the child subreaper of what it starts (Linux). No process can read that of itself but by
# prctl, which bash cannot call, so it is tried: a process whose parent has ended has this process as its parent
# only when it is that (or is the first process of its PID namespace, which is the same to those under it).
subreaper() {
  [ "$(python3 -I -c 'import os, sys, time
p = os.getpid()
if os.fork(): os._exit(0)
while os.getppid() == p: time.sleep(0.001)
print(int(os.getppid() == int(sys.argv[1])))' $$)" = 1 ]
}
# Whether a TERM is no stop: this process is the main process of its service (conveyor-machine, as install-service
# names it: its MainPID) and the service is active, so no stop or restart of it sent the TERM (either has the service
# deactivating before the TERM is handled). Such a TERM came from a process on this machine: a card's build session
# killed the parent of a process it had started in the background, and that process had outlived its shell, so its
# parent was this one (the reaper of all it starts, machineloop); the machine then ended with every loop and card
# (#1332). It says so, and the machine goes on. Anywhere else (no systemd, a process that is not the service's own, a
# service that is stopping or that systemctl does not answer for) a TERM is a stop.
machinenostop() {
  local o
  command -v systemctl >/dev/null && o=$(timeout 10 systemctl --user show -p MainPID -p ActiveState conveyor-machine.service 2>/dev/null) \
    && grep -qx "MainPID=$$" <<<"$o" && grep -qx 'ActiveState=active' <<<"$o" || return 1
  echo "conveyor: the machine's Conveyor was sent TERM while its service conveyor-machine runs, so by no stop of the service: it goes on (systemctl --user stop conveyor-machine stops it)" >&2
}
# The machine's stop, on TERM (but one machinenostop takes for none): its loops and all under them are ended
# (machinestop), then it, with no line. Called in machineloop's traps, as machinesig, in its variables (kid, nap).
machinedown() { trap '' TERM INT; trap - EXIT; machinestop "${!kid[@]}" $nap; exit 0; }
# Its end on a signal other than TERM (INT, as Ctrl+C sends, too): its loops and all under them are ended as on its
# stop, and its last line names the signal (machineend).
machinesig() { # <signal>
  trap '' TERM INT; MACHINE_WHY="it was sent SIG$1"; machinestop "${!kid[@]}" $nap; exit $((128 + $(kill -l "$1")))
}
# The machine's last line when it ends, but on its stop: why it ends. A signal (machinesig), else its exit status and
# the command it ended at, with the error the shell ended on (a variable not set, under set -u), which the shell
# writes on the line before: its reader (machineerr) puts that error on this line. It waits (2 s at most) until the
# reader has written it, so this line is out before the process ends.
machineend() { # <exit status> <the command>
  local i=0
  echo "conveyor: the machine's Conveyor ends: ${MACHINE_WHY:-"exit status $1 at the command: $2"}" >&2
  while ps -o stat= -p "${MACHINE_ERRPID:-0}" 2>/dev/null | grep -qv Z && [ $((i++)) -lt 20 ]; do sleep 0.1; done
}
# The reader of the machine's own stderr (machineloop): each line goes on as it is, at once. Its last line
# (machineend) ends it; when that line gives an exit status and the line before it is the shell's own error
# ("<file>: line <n>: <error>"), the error that ended the shell, the line names that error first. It ignores the
# signals that end the machine (Ctrl+C sends INT to the whole group; a service manager can send USR1 to the whole unit), so it is still there to write that line, which
# the machine waits for before it ends (machineend). It holds no lock (fd 8), so a reader that outlives that wait
# keeps no next machine from starting.
machineerr() {
  local l='' p
  trap '' TERM INT HUP QUIT USR1 USR2 ALRM; exec 8>&-
  while IFS= read -r p; do
    [[ $p != "conveyor: the machine's Conveyor ends: exit status "* || ! $l =~ :\ line\ [0-9]+:\ (.+)$ ]] \
      || p="conveyor: the machine's Conveyor ends: the shell's error \"${BASH_REMATCH[1]}\", ${p#"conveyor: the machine's Conveyor ends: "}"
    printf '%s\n' "$p" >&2
    [[ $p != "conveyor: the machine's Conveyor ends: "* ]] || exit 0
    l=$p
  done
}
machineloop() {
  local -A kid=() at=() rec=(); local recs known r m e p o nap='' why told=''
  # On Linux this process is the child subreaper of all it starts (prctl, set through python3 and kept by the bash it
  # then becomes: this file, run again): a process left with no parent, whatever group or session it made and
  # whatever it took out of its environment, is this process's own child, and is ended with it (machinestop).
  # Whether it is that already is asked of the kernel (subreaper), never read from its environment, which whoever
  # starts it sets: a variable that said so left it no subreaper, and the processes left with no parent ran on.
  # python3 starts with SIGPIPE and SIGXFSZ ignored, and every loop and session under it would run so: each is as
  # this process has it. This exec and each loop's start leave out the copy of stderr (LOGFD): the conveyor.sh each
  # becomes makes its own, so a copy kept is one more fd held for good by the machine, its loops and their cards.
  if [ "$(uname -s)" = Linux ] && command -v python3 >/dev/null && ! subreaper; then
    exec python3 -I -c 'import ctypes, os, signal, sys
if ctypes.CDLL(None).prctl(36, 1):  # PR_SET_CHILD_SUBREAPER
    sys.exit("conveyor: the machine\x27s Conveyor cannot be made the reaper of the processes it starts (prctl)")
for s in signal.SIGPIPE, signal.SIGXFSZ:
    if not int(sys.argv[1], 16) >> (s - 1) & 1: signal.signal(s, signal.SIG_DFL)
os.execvp(sys.argv[2], sys.argv[2:])' "$(sed -n 's/^SigIgn:[[:space:]]*//p' "/proc/$$/status")" "$BASH" "$HERE/conveyor.sh" machine {LOGFD}>&-
  fi
  runaccel
  MACHINE_MARK=CONVEYOR_MACHINE_ID=$$.$RANDOM$RANDOM MACHINE_READERS=''; export "$MACHINE_MARK"
  mkdir -p "$MACH" || return 1
  exec 8>>"$MACH/run"
  flock -n 8 || { echo "conveyor: the machine's Conveyor already runs ($(jq -r '"pid \(.pid)"' "$MACH/loop.json" 2>/dev/null)); a second one would pass the machine cap" >&2; exit 1; }
  machinegone
  # Its commit (none from a checkout), so no project's prune() removes the install the service runs; its mark, so the
  # next machine finds what it left (machinegone).
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" --arg c "$OWN" --arg m "$MACHINE_MARK" '{pid: $p, started: $t, mark: $m} + (if $c == "" then {} else {commit: $c} end)' > "$MACH/loop.json"
  # The stop (TERM) says nothing of itself; every other end says why (machineend, machinesig), its stderr read by
  # machineerr, which machineleft does not count as left.
  exec 2> >(machineerr); MACHINE_ERRPID=$!
  MACHINE_WHY=''; trap 'machinenostop || machinedown' TERM; trap 'machineend "$?" "$BASH_COMMAND"' EXIT
  trap 'machinesig INT' INT; trap 'machinesig HUP' HUP; trap 'machinesig QUIT' QUIT; trap 'machinesig USR1' USR1; trap 'machinesig USR2' USR2; trap 'machinesig ALRM' ALRM
  while :; do
    # Clear an expired machine-wide timed pause before checking records and starting loops.
    machinepauseend
    # Records that do not read stop no loop (the file may be half written); records read as none stop every loop.
    # Why they do not is said when it changes, never on each wake (as the loop's own reason is: run, told).
    known=1 why=''; recs=$(projects 2>/dev/null) || { known=''; why=$(projects 2>&1 >/dev/null) || :; why=${why:-$told}; }
    [ "$why" = "$told" ] || { told=$why; [ -z "$why" ] || printf '%s\n' "$why" >&2; }
    for p in "${!kid[@]}"; do
      r=${kid[$p]}
      if ! kill -0 "$p" 2>/dev/null; then wait "$p" 2>/dev/null; unset 'kid[$p]'; at[$r]=$SECONDS; echo "conveyor: the loop of $r ended; it starts again in ${MACHINE_RESTART}s"
      elif [ -n "$known" ] && ! grep -qxF "${rec[$r]}" <<<"$recs"; then kill -TERM "$p" 2>/dev/null; echo "conveyor: $r is no longer a record of $HOST: its loop is stopped"; fi
    done
    while IFS=$'\t' read -r r m e; do
      [ -n "$r" ] || continue
      for p in "${!kid[@]}"; do [ "${kid[$p]}" != "$r" ] || continue 2; done
      [ -z "${at[$r]:-}" ] || [ $((SECONDS - ${at[$r]})) -ge "$MACHINE_RESTART" ] || continue
      rec[$r]=$r$'\t'$m$'\t'$e
      # The reader of the loop's output is this process's own child, in its group: it is not ended with the loop,
      # and writes out the loop's last lines (machinestop).
      exec {o}> >(exec 8>&-; while IFS= read -r p; do printf '%s: %s\n' "$r" "$p"; done); MACHINE_READERS+=" $!"
      set -m # job control, for the loop's start alone: the loop is a process group of its own (machinestop)
      ( set +m; cd "$m" 2>/dev/null || { echo "conveyor: the checkout $m of $r is not there" >&2; exit 1; }
        unset CONVEYOR_CARDS CONVEYOR_ADOPT CONVEYOR_KIDS
        if [ "$e" = checkout ]; then e=$m/conveyor/conveyor.sh; else e=$HERE/conveyor.sh; fi
        CONVEYOR_MAIN=$m exec "$BASH" "$e" serve ) 8>&- {LOGFD}>&- >&"$o" 2>&1 {o}>&- &
      kid[$!]=$r; set +m; exec {o}>&-
    done <<<"$recs"
    sleep "$MACHINE_POLL" 8>&- & nap=$!; wait $nap
  done
}
# conveyor.sh machine pause [--for <duration> | --until <UTC|HH:MM>] | resume: the whole machine's pause, the host
# file's mode (mhost()) and pauseUntil: paused, no project starts a new card (room()); cards already running finish.
# No project's own control record is touched. Under the machine's lock, as hostput, and under the host file's own
# ($HOST.lock, which a lane's note holds while it reads and replaces the file: lanenote), so neither writes its older
# reading over the other's change: the host file read and written whole (made, as {}, when there is none); one that
# does not read as an object is left as it is.
hostset() { # <jq filter, given $a> <a>
  mkdir -p "${HOST%/*}" || return 1
  ( flock -w 30 9 || exit 1
    [ -e "$HOST" ] || echo '{}' > "$HOST" || exit 1
    jq -es 'length == 1 and (.[0] | type) == "object"' "$HOST" >/dev/null 2>&1 \
      || { echo "conveyor: the host file $HOST does not read as one object: the machine's Conveyor is not changed" >&2; exit 1; }
    t=$(mktemp "$HOST.XXXXXX") || exit 1
    jq --arg a "$2" "$1" "$HOST" > "$t" && mv "$t" "$HOST" || { rm -f "$t"; exit 1; }
  ) 9>>"$HOST.lock"
}
# The machine's list of model prices (the host file's prices), made once from the packs of its projects: at a loop's
# start (run(), lib/run.sh), and before the first save of conveyor.sh prices. pylib/hostprices.py shared() says which
# entries; no pack is changed. The key there, {} too, is the mark that it was made: looked at again under the lock, so
# a price another project saved meanwhile stays. A price copied counts in the other projects from now on, not for the
# steps they ran before (PRICESWAS).
pricesmigrate() {
  local l
  if nohost || jq -e 'has("prices")' "$HOST" > /dev/null 2>&1; then return 0; fi
  l=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.hostprices shared "$HOST" "$MAIN") \
    && hostset "$PRICESWAS"' if has("prices") then . else ($a | fromjson) as $l | .prices = $l | reduce ($l | keys[]) as $m (.; priceswas($m; null; false; $l[$m]; {})) end' "$l"
}
# jq: the host file with one change of a price entry kept in pricesWas (pylib/hostprices.py), so the cost of a step that
# ran before it stays: model $m had the entry $was (null: none) until the end of this second, as a record's time has no
# fraction. $at: {main: the checkout} for an entry of its pack, else {}. An Undo ($undo) whose entry ($new) is the one
# the last change replaced takes that change out again: what it priced is as it was before.
# shellcheck disable=SC2016 # jq's variables
PRICESWAS='def priceswas($m; $was; $undo; $new; $at): ([(.pricesWas // []) | to_entries[] | select(.value.model == $m and .value.main == $at.main) | .key] | last) as $i
    | if $was == $new then . elif $undo and $i != null and .pricesWas[$i].was == $new then del(.pricesWas[$i])
      else .pricesWas += [{until: ((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | floor + 1 | todate), model: $m, was: $was} + $at] end;'
# conveyor.sh machine daylimit <1-100000 | off>: the all-projects daily dollar limit, the host file's dayUsd (off
# writes 0), written as the mode is (hostset(), above); machinedaywhy() (lib/records.sh) holds the picks to it.
machinedaylimit() { # <1-100000 | off>
  local u=$1; [ "$u" != off ] || u=0
  [[ $u =~ ^(0|[1-9][0-9]{0,5})$ ]] && [ "$u" -le 100000 ] && [ "$u$1" != 00 ] \
    || { echo "conveyor: the all-projects daily limit is whole dollars from 1 to 100000, or off: $1" >&2; return 2; }
  hostset '.dayUsd = ($a | tonumber)' "$u" || return 1
  if [ "$u" = 0 ]; then echo "conveyor: the all-projects daily dollar limit is off"
  else echo "conveyor: the all-projects daily dollar limit is \$$u: at 90% of it no project starts a new card (cards running finish)"; fi
}
machinemode() { # <pause [--for <dur> | --until <UTC|HH:MM>] | resume>
  local pu=''
  if [ "$1" = pause ] && [ $# = 3 ]; then
    pu=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.control.__main__ "${STATE%/*}" ask pauseuntil flag="$2" val="$3" clock="${CONVEYOR_NOW:-}" cmd="machine pause") || return $?
    hostset '.mode = "pause" | .pauseUntil = $a' "$pu" || return 1
    echo "conveyor: the machine's Conveyor is paused until $pu: no project starts a new card (cards running finish)"
    return 0
  fi
  [ $# = 1 ] || { echo "usage: conveyor.sh machine [pause [--for <duration> | --until <UTC|HH:MM>] | resume | daylimit <1-100000 | off>]" >&2; return 2; }
  hostset 'if $a == "pause" then .mode = "pause" | del(.pauseUntil) else del(.mode, .pauseUntil) end' "$1" || return 1
  if [ "$1" = pause ]; then echo "conveyor: the machine's Conveyor is paused: no project starts a new card (cards running finish)"
  else echo "conveyor: the machine's Conveyor runs again: each project picks as its own record says"; fi
}
# Only the loop that cleared the pause gets a timestamp to log.
machinepauseend() {
  local pu
  if ! pu=$(machinepauseexpire); then echo "conveyor: could not clear the timed pause in $HOST" >&2
  elif [ -n "$pu" ]; then echo "conveyor: timed pause ended at $pu; resuming" >&2
  fi
}
# Under $HOST.lock: if host.json is in a timed pause (mode == "pause" and pauseUntil <= now), clear mode and
# pauseUntil atomically and print the ended pauseUntil timestamp.
machinepauseexpire() {
  local pu t
  [ -f "$HOST" ] || return 0
  grep -q '"pauseUntil"' "$HOST" 2>/dev/null || return 0
  ( flock -w 30 9 || exit 1
    [ -f "$HOST" ] || exit 0
    pu=$(jq -ers 'select(length == 1 and (.[0] | type) == "object") | .[0]
      | ((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | floor) as $now
      | select(.mode == "pause" and (.pauseUntil | type) == "string"
        and (try (.pauseUntil | fromdate) catch null) != null
        and (.pauseUntil | fromdate) <= $now)
      | .pauseUntil' "$HOST" 2>/dev/null) || exit 0
    t=$(mktemp "$HOST.XXXXXX") || exit 1
    jq 'del(.mode, .pauseUntil)' "$HOST" > "$t" && mv "$t" "$HOST" || { rm -f "$t"; exit 1; }
    printf '%s\n' "$pu"
  ) 9>>"$HOST.lock"
}
# conveyor.sh machine-restart [--now | --cancel] (docs/setup.md, Run): a restart of the machine's Conveyor that ends no
# card. It writes the restart's marker (RESTARTF, lib/pick.sh) under the machine's lock, where each current loop's room()
# reads it, so no project on a current engine starts a card from then on (an older pinned engine ignores the marker, and
# restartbusy() still counts and waits for its cards), and a card granted a slot before it is in its project's slot
# file. Every MACHINE_RESTART_POLL seconds it reads each project's cards and release run (restartbusy()); once none runs, it restarts
# the service once, then removes the marker, both under the machine's lock (restartgo()), so a loop of the old service
# starts no card in between.
# With a card still running at the limit (CONVEYOR_RESTART_LIMIT minutes, RESTART_LIMIT when unset), it removes the
# marker, restarts nothing, names each project with cards and fails. A marker taken away meanwhile (--cancel, or the
# one of --now) ends it the same way. --now restarts at once (the cards running end with the service, and are given
# back with their work kept: restartnowput(), below); --cancel removes the marker. A second machine-restart while one waits is refused.
# What must stay true: once --cancel says the restart is stopped, no restart follows, and a restart that has begun is
# never said to be stopped. The other writer is the other machine-restart: the go (restartgo()) and the cancel
# (restartcancel()) each read and write the marker under the machine's lock, and the go marks it {go: true} before
# the service is restarted; the cancel refuses a marker that is going. And no card a loop starts after the marker is
# stopped by the restart: the other writer is each loop's roomed() (lib/pick.sh), which takes its slot under the same
# lock. A loop on an older pin does not read the marker, so the go counts every project's cards again under the lock
# (restartbusy()) and keeps the lock until the service is restarted: such a loop cannot take a slot in between. And no
# release run a loop starts is stopped, nor its start lost: the other writer is the loop's relfixes()
# (lib/fulltest.sh), which marks the run and starts it in one hold of this same lock, and not while a restart waits.
# A loop on an older pin marks it and starts it with no hold of this lock, so no look can see its mark in time: the
# go takes each mark that no run took up off once the service is restarted (relrelost()), and the new loop starts it.
MACHINE_RESTART_POLL=15 RESTART_LIMIT=120
machinerestart() { # [--now | --cancel]
  local me=$BASHPID mine go end busy rc told='' lim=${CONVEYOR_RESTART_LIMIT:-$RESTART_LIMIT}
  case ${1:-} in
    --cancel) mlocked restartcancel; rc=$?
      [ "$rc" != 0 ] || { echo "conveyor: the machine's Conveyor is not restarted: each project starts new cards again"; return 0; }
      [ "$rc" = 2 ] || echo "conveyor: the machine's lock could not be taken (a restart may be running): nothing is stopped" >&2; return 1 ;;
    --now) go=$(restartme "$me" | jq -c '.go = true') && mlocked restartgo "" "$go"; return ;;
  esac
  ! nohost || { echo "conveyor: there is no host file ($HOST), so the machine's Conveyor is not installed: nothing is restarted" >&2; return 1; }
  [[ $lim =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: CONVEYOR_RESTART_LIMIT is \"$lim\", not a whole number of minutes" >&2; return 1; }
  mine=$(restartme "$me") && go=$(jq -c '.go = true' <<<"$mine") || return 1
  mlocked restartmark "$mine" || return 1
  end=$((SECONDS + lim * 60))
  while :; do
    busy=$(restartbusy) || { mlocked restartdrop "$mine"; return 1; }
    # No card at the look: the go, which counts the cards again under the lock (2: a card started since, so wait on),
    # then restarts the service.
    if [ -z "$busy" ]; then busy=$(mlocked restartgo "$mine" "$go"); rc=$?; [ "$rc" = 2 ] || break; fi
    [ "$(cat "$RESTARTF" 2>/dev/null)" = "$mine" ] || { echo "conveyor: the restart was canceled: the machine's Conveyor is not restarted" >&2; return 1; }
    if [ "$SECONDS" -ge "$end" ]; then
      mlocked restartdrop "$mine"
      echo "conveyor: the machine's Conveyor is not restarted: cards or a release run still run after $lim minute$([ "$lim" = 1 ] || echo s) in $busy; each project starts new cards again" >&2; return 1
    fi
    [ -n "$told" ] || { told=1; echo "conveyor: no project on a current engine starts a new card (older pinned engines ignore the marker); the machine's Conveyor restarts once the cards and release runs running end: $busy"; }
    sleep "$MACHINE_RESTART_POLL"
  done
  case $rc in
    0) echo "conveyor: no card was running: the machine's Conveyor is restarted" ;;
    3) return 1 ;; # the service's own error is out already
    *) echo "conveyor: the restart was canceled: the machine's Conveyor is not restarted" >&2; return 1 ;;
  esac
}
restartme() { jq -cn --argjson p "$1" --arg t "$(p_started "$1")" '{pid: $p, started: $t, since: (now | todate)}'; } # <pid>: its marker
# <marker>: under the machine's lock, the marker written, unless a machine-restart that lives waits already. One whose
# restart has begun (restartgoing()) is not named as one --cancel stops: restartcancel() refuses it.
restartmark() {
  local p; if p=$(restarting); then
    if restartgoing; then echo "conveyor: the machine's Conveyor restarts already (pid $p): the restart cannot be stopped" >&2
    else echo "conveyor: a restart of the machine's Conveyor already waits (pid $p); conveyor.sh machine-restart --cancel stops it" >&2; fi
    return 1; fi
  printf '%s\n' "$1" > "$RESTARTF.new" && mv -f "$RESTARTF.new" "$RESTARTF"
}
restartdrop() { [ "$(cat "$RESTARTF" 2>/dev/null)" != "$1" ] || rm -f "$RESTARTF"; } # <marker>: removed when it is still that one
# Under the machine's lock: true when the marker's restart has begun (go) and its machine-restart lives.
restartgoing() { restarting >/dev/null && [ "$(jq -r '.go // false' "$RESTARTF" 2>/dev/null)" = true ]; }
# <marker, or "" for --now> <going marker>: under the machine's lock, the restart: the marker replaced by the going
# one, so a cancel is refused, then the service restarted (machinekick()) and the marker removed, all before the lock
# opens. It fails when the marker is no longer <marker> (canceled), and for --now when another restart has begun
# already. With <marker>, it fails with 2 and names the projects when one has a card (restartbusy(), read again here)
# or when they cannot be read: a loop on a pin older than the marker reads no marker in its roomed(), but takes its
# slot under this lock, so a card it started after the last restartbusy() is seen here, and none starts until the old
# service is stopped. Such a card that waits by now has left its slot file's count, but its loop wrote it in
# loop.json (turncount(), lib/run.sh) before it wrote the slot file under this lock (slotturn()), so it is in one count
# or the other. A loop starts a release run (relfixes(), lib/fulltest.sh) under this lock too, so a run is seen here
# (its release lock held) or starts only after the service is restarted. An older pin's loop starts its run with no
# hold of this lock: the release locks, held from the last look to the end of the restart (relfreeze()), refuse it, and
# its mark, that the restart left with no run, is taken off after it (relrelost()). It fails with 3
# when the service could not be restarted.
restartgo() {
  local b rc
  if [ -n "$1" ]; then [ "$(cat "$RESTARTF" 2>/dev/null)" = "$1" ] || return 1
    b=$(restartbusy) && [ -z "$b" ] || { echo "${b:-the projects of the host file could not be read}"; return 2; }
    relfreeze || { b=$?; [ "$b" = 1 ] && echo "$RELBUSY (a release run is under way)" || echo "the projects of the host file could not be read"; return 2; }
  elif restartgoing; then echo "conveyor: the machine's Conveyor restarts already (pid $(restarting)): nothing more is restarted" >&2; return 1
  elif ! restartnowput; then echo "conveyor: the cards in flight could not be written to $RESTARTNOW, so the restart would leave them blocked: nothing is restarted" >&2; return 1; fi
  printf '%s\n' "$2" > "$RESTARTF.new" && mv -f "$RESTARTF.new" "$RESTARTF" || { relthaw; return 1; }
  machinekick; rc=$?; [ -n "$1" ] || [ "$rc" != 0 ] || restartnowafter; relthaw; relrelost; restartdrop "$2"; [ "$rc" = 0 ] || return 3
}
# Under the machine's lock: the marker removed, unless its restart has begun, or fails with 2. With no marker, nothing
# is stopped: a cancel that waited for the lock while the go restarted the service finds the marker removed.
restartcancel() {
  ! restartgoing || { echo "conveyor: the machine's Conveyor restarts already (pid $(restarting)): the restart cannot be stopped" >&2; return 2; }
  [ -e "$RESTARTF" ] || { echo "conveyor: no restart of the machine's Conveyor waits (it may have restarted already): nothing is stopped" >&2; return 2; }
  rm -f "$RESTARTF"
}
# The cards that `machine-restart --now` stopped (restart-now.json in the machine's folder): a list of {repo, card}.
# Under the machine's lock, before --now restarts the service (restartgo()), each project's cards in flight (each open
# card record whose process, as its worktree record names it, lives, or that names no process yet) are added to it.
# Once the service stopped, still under that lock, each open card whose process is gone, or that names none, is added
# too (restartnowafter()), unless the first read found its process gone (a crash's) or not run by the service (one
# that ends during the stop then ends by a crash), and each whose process still
# lives (one the service does not run, as a `land-branch` from a terminal) is taken out, as is each that a line marks
# outside the service (offService), its process gone or not. At each look, a project's loop
# reads the list under that lock (restartnowcards()) and gives back each of its cards there whose process is gone as
# `retry <card>` does,
# its work kept, in place of the block of a card that a crash stopped (revive(), lib/run.sh); a card not there is
# blocked as before. Bug: the cards --now stopped were blocked, and stayed so until someone ran `retry` on each.
RESTARTNOW=${HOST%/*}/machine/restart-now.json
# The list, when it reads as one: a list of objects, each with a string repo and a string card and nothing else.
restartnowread() { jq -ce 'if type == "array" and all(.[]; type == "object" and (keys == ["card", "repo"]) and (.card | type) == "string" and (.repo | type) == "string") then . else error("not a list of {repo, card}") end' "$RESTARTNOW" 2>/dev/null; }
# <state folder>: each open card of its records, as revive() reads them, "<card>\t<in|out>\t<pid>\t<started>" a line:
# out when a line that names its process marks it outside the machine's service (pidfields(), lib/records.sh), else
# in; the pid and start empty while no line names its process (the card still starts). Not loop.json's cards: they lag
# (turnrestart() writes none while it hands a live card on, and a card turnpick() started is listed only at the next
# turnsay()).
restartnowopen() {
  ( export STATE=$1/cards.jsonl; CONVEYOR_STDB_DIRECT=1 stdb ask lines cards 2>/dev/null | skipunknown \
      | jq -rs "$CARDGROUPS"' | [.[] | select(all(.step | IN("landed", "closed", "blocked") | not))
        | (map(select(.step == "worktree" or (.step == "start" and .of == "split"))) | any(.[]; .offService == true)) as $o
        | (map(select((.step == "worktree" or (.step == "start" and .of == "split")) and (.pid | type) == "number" and (.started | type) == "string"))
        | last) as $w | [.[0].card, (if $o then "out" else "in" end), ($w.pid // ""), ($w.started // "")] | @tsv] | .[]' 2>/dev/null )
}
# Before the stop: each project's cards in flight, its process alive or none named yet (a card still starting can
# write its worktree line after this read). A card whose process lives but does not run under the service (no
# CONVEYOR_MACHINE_ID, the machine's mark, in its environment: a `land-branch` from a terminal) is not one the stop
# ends. RNPROJ keeps each project read ("<repo>\t<state folder>" a line) and RNOUT each open card the stop does not
# end, its process gone already or not the service's ("<repo>\t<card>" a line), for restartnowafter().
restartnowput() {
  local recs r m s c p t e add=''
  RNPROJ='' RNOUT=''; recs=$(projects) || return 1
  while IFS=$'\t' read -r r m _; do
    [ -n "$r" ] || continue
    s=$(CONVEYOR_MAIN=$m bash "$HERE/conveyor.sh" state-dir 2>/dev/null) && [ -n "$s" ] \
      || { echo "conveyor: the state folder of $r could not be named: its cards in flight are blocked by the restart" >&2; continue; }
    RNPROJ+=$r$'\t'$s$'\n'
    while IFS=$'\t' read -r c _ p t; do
      [ -n "$c" ] || continue
      if [ -z "$p" ] || { p_alive "$p" "$t" && ! { e=$(p_env "$p" CONVEYOR_MACHINE_ID) && [ -z "$e" ]; }; }; then add+=$(jq -cn --arg r "$r" --arg c "$c" '{repo: $r, card: $c}')$'\n'; else RNOUT+=$r$'\t'$c$'\n'; fi
    done < <(restartnowopen "$s")
  done <<<"$recs"
  restartnowadd "$add"
}
# After the stop, under the machine's lock still: a card whose pick began after the first read (its slot taken,
# room(), lib/pick.sh, and its picked line not yet written) is in no line then, and is stopped all the same. So each
# project is read again, and each open card whose process is gone now, or that names none, is added, unless the
# first read put it in RNOUT (gone then, or not the service's). One whose process lives was not stopped by the service
# (a `land-branch` run from a terminal): it is taken out of the list, and so is one whose line marks its process
# outside the service (out), its process gone or not. Bugs: such a stopped card was not listed, and the next look left
# it blocked; a card that outlived the restart stayed listed, so when its process died later the look said --now
# stopped it; and so did one not the service's whose process died during the stop, also when it named that process
# only after the first read (still starting then, or not yet picked).
restartnowafter() {
  local r s c o p t add='' out=''
  while IFS=$'\t' read -r r s; do
    [ -n "$r" ] || continue
    while IFS=$'\t' read -r c o p t; do
      [ -n "$c" ] || continue
      if [ "$o" = out ] || { [ -n "$p" ] && p_alive "$p" "$t"; }; then out+=$(jq -cn --arg r "$r" --arg c "$c" '{repo: $r, card: $c}')$'\n'
      elif ! grep -qxF "$r"$'\t'"$c" <<<"$RNOUT"; then add+=$(jq -cn --arg r "$r" --arg c "$c" '{repo: $r, card: $c}')$'\n'; fi
    done < <(restartnowopen "$s")
  done <<<"${RNPROJ:-}"
  restartnowadd "$add" "$out" || echo "conveyor: the cards the restart stopped could not be written to $RESTARTNOW: one that started during the restart is blocked; \`retry <card>\` gives it back" >&2
}
restartnowadd() { # <{repo, card} objects, one a line>: added to the list [<such objects>: taken out of it]
  local old='[]' l
  [ -n "$1${2:-}" ] || return 0
  # Entries an earlier --now left (their loop has not read them yet) are kept; a file that does not read is replaced.
  [ ! -e "$RESTARTNOW" ] || old=$(restartnowread) || old='[]'
  l=$(jq -cn --argjson o "$old" --arg d "${2:-}" '($o + [inputs] | unique) - [$d | split("\n")[] | select(. != "") | fromjson]' <<<"$1") || return 1
  restartnowwrite "$l"
}
restartnowwrite() { if [ "$1" = '[]' ]; then rm -f "$RESTARTNOW"; else printf '%s\n' "$1" > "$RESTARTNOW.new" && mv -f "$RESTARTNOW.new" "$RESTARTNOW"; fi; } # <list>: the file, removed when empty
restartnowget() { if [ ! -e "$RESTARTNOW" ]; then echo '[]'; else restartnowread || echo unread; fi; } # the list, [] for none, or unread
# The cards of this loop's project (REPO) in the list, one a line. Read under the machine's lock: --now writes the
# list again after the stop under it (restartnowafter()), and the new service's loop can look before that. A list
# that does not read is named, and gives none: its cards are blocked as a crash's are.
restartnowcards() {
  local l
  l=$(mlocked restartnowget) || { [ ! -e "$RESTARTNOW" ] || echo "conveyor: the machine's lock could not be taken, so $RESTARTNOW is read without it" >&2; l=$(restartnowget); }
  [ "$l" != unread ] || { echo "conveyor: $RESTARTNOW does not read as a list of {repo, card}: the cards it names are blocked as for a stop of the machine" >&2; return 0; }
  jq -r --arg r "$REPO" '.[] | select(.repo == $r) | .card' <<<"$l"
}
# <the cards restartnowcards() gave>: each one a look blocked for its gone process (block(): its worktree gone, its
# change kept) but did not give back, as a stop between its blocked line and its `retry` (a second --now) leaves it, is
# given back as that look would have (revive(), lib/run.sh, before it writes a line: once its `retry` moved a card's
# lines, the card is not read here again). Bug: the next look skipped it as blocked and dropped its entry, so it stayed
# blocked.
restartnowback() {
  local c n
  [ -n "$1" ] || return 0
  while IFS=$'\t' read -r c n; do
    [ -n "$c" ] && [ ! -d "$CARDS/$c" ] || continue
    echo "conveyor: card $c was blocked when its process was gone, and the look that blocked it stopped before it gave it back: machine-restart --now stopped it; its work is kept, and it is given back"
    if [ "$n" = 0 ]; then locked retry "$c"; else locked retry "$n"; fi
    stdbkeeps
  done < <(jq -rs --arg b "$1" --arg g "$GONE" '($b | split("\n")) as $b | [group_by(.card)[] | select(.[0].card | IN($b[]))
      | select(last | .step == "blocked" and (.reason | type) == "string" and (.reason | startswith($g)))
      | select(any(.[]; .step == "split" and (.split.filed // false) != false) | not)
      | [.[0].card, .[0].issue] | @tsv] | .[]' < <(turncards history) 2>/dev/null)
}
# <the cards restartnowcards() gave>: each one that is open no more (blocked and given back, or ended) taken out of
# the list under the machine's lock, and the file once it is empty. One still open (its process alive, or still
# starting) keeps its entry for the next look.
restartnowdrop() {
  local c gone=''
  while read -r c; do
    [ -n "$c" ] || continue
    stdb ask card "$c" 2>/dev/null | jq -se 'length > 0 and all(.[]; .step | IN("landed", "closed", "blocked") | not)' > /dev/null || gone+=$c$'\n'
  done <<<"$1"
  [ -z "$gone" ] || mlocked restartnowtake "$gone"
}
restartnowtake() { # <cards, one a line>: under the machine's lock, this project's entries of them taken out
  local l; l=$(restartnowread) || return 0
  l=$(jq -c --arg r "$REPO" --arg g "$1" '($g | split("\n")) as $g | map(select(.repo != $r or (.card | IN($g[]) | not)))' <<<"$l") || return 1
  restartnowwrite "$l"
}
# Under the machine's lock, once the service was restarted (restartgo(), servicego()): each project's red release run
# whose loop marked it restarted (relfixes(), lib/fulltest.sh) but whose run never started has the mark taken off, so
# its next loop starts it. A loop on an older pin marks the record, lets the release lock go and only then starts
# release-run prep, all with no hold of the machine's lock: no look before the restart can see that mark in time, and
# a restart that ends the loop in that gap left a mark that nothing starts again. What must stay true: a marked run is
# started by a loop, and never twice. The other writers are release-run prep (relstart(), commands/release-prep.sh),
# which replaces the record once it holds the release lock, and a new loop's relfixes(), which marks only under the
# machine's lock, held here. So the mark is read and taken off only in a hold of the release lock: with the lock held
# past RELLOST_WAIT seconds, or the record no longer marked, a run took the mark up and nothing is changed. The wait:
# a loop's look whether a release run is under way (relunder(), lib/pick.sh, as a new loop's turnopen() makes) holds
# that lock for a moment and starts no run. Bug: a look that held it as this one tried kept the mark, and no run
# started. A project whose cards folder cannot be named, or with no record, is passed over.
RELLOST_WAIT=10
relrelost() {
  local r m d lk relmark='.kind == "release" and (.step | IN("release-prep", "release")) and .state == "failed"
    and (.ended | type) == "string" and (.restarted | type) == "string"'
  { declare -F relrunjq > /dev/null || . "${BASH_SOURCE[0]%/*}/relrun.sh"; } || return 1
  while IFS=$'\t' read -r r m _; do
    [ -n "$r" ] && d=$(reccards "$m") || continue
    d=$d/release
    [ -f "$d/run.json" ] && { exec {lk}>>"$d/lock"; } 2>/dev/null || continue
    if flock -w "$RELLOST_WAIT" "$lk" && jq -e "$relmark" "$d/run.json" > /dev/null 2>&1; then
      # Written under the record's own lock (relrunjq(), lib/relrun.sh), as each other writer of it does, the mark read
      # again there. Bug: a Board Dismiss, which takes no release lock, written between this read and its rename was lost.
      CARDS=${d%/release} relrunjq "if $relmark then .restarted = null else . end" \
        || echo "conveyor: the restart ended the loop of $r before it started its release run again, and $d/run.json could not be written: the run does not start by itself; run conveyor.sh release-run prep <version> in $m" >&2
    fi
    exec {lk}>&-
  done < <(projects 2>/dev/null)
}
# The projects with a card running, "<repo> (<n> card(s) running)" joined by ", "; nothing when none has. A project's
# count is the larger of its loop's (loop.json running: every card of it, in any step, waiting or not) and its slot
# file's (the cards granted since that count), each while its loop lives. A loop that lives and gives no count (its
# record during restart, sayself() in lib/run.sh, as it moves to another engine: a card that waits is in no count then)
# counts as busy. A loop that is gone counts while its run lock is held (its cards run on). A state folder that cannot
# be named counts as busy: its cards are not known. A record whose release run is under way (relunder(), lib/pick.sh,
# on the cards folder its state folder keeps) is named too, "<repo> (a release run is under way)".
# A slot file that no record names (its record renamed or removed, and its loop not yet stopped by machineloop()),
# or that a record names but whose run is another checkout's (the name given to a new record), counts too: while
# its loop lives, by its count, or at 0 by its loop.json's (busy when that loop.json is not the loop's: its
# cards are not known; a loop at 0, such as an idle `serve` started by hand, is not), and once its loop is gone,
# while its run lock (the file's run) is held, unless that run lock is a record's own, which its record's look has read.
# Such a file of a live loop counts for nothing while a newer slot file names that loop and its run lock (it restarted
# under another name and no longer writes the file), or while no process holds its run lock (no card is on it).
restartbusy() {
  local recs r m _e s n k p t f g gp gt gu u gone out='' seen=$'\n' runs=$'\n'
  recs=$(projects) || return 1
  while IFS=$'\t' read -r r m _e; do
    [ -n "$r" ] || continue
    s=$(CONVEYOR_MAIN=$m bash "$HERE/conveyor.sh" state-dir 2>/dev/null) && [ -n "$s" ] || { seen+="$r.json"$'\n'; out+=", $r (its state folder could not be named)"; continue; }
    runs+="$s/cards.jsonl.run"$'\n'
    # The slot file of the record's name is its own only when its run is the record's (or it names none).
    u=$(jq -r '.run // empty | tostring' "$MACH/slots/$r.json" 2>/dev/null) || u=''
    if [ -z "$u" ] || [ "$u" = "$s/cards.jsonl.run" ]; then seen+="$r.json"$'\n' u=$MACH/slots/$r.json; else u=''; fi
    n=0 gone=''
    for f in "$s/loop.json" ${u:+"$u"}; do
      IFS=$'\t' read -r p t k <<<"$(jq -r '[.pid, .started, .running] | map(tostring) | join("\t")' "$f" 2>/dev/null)"
      if p_alive "$p" "$t"; then
        if [[ $k =~ ^[0-9]+$ ]]; then [ "$k" -le "$n" ] || n=$k; elif [ "$f" = "$s/loop.json" ]; then gone=live; fi
      elif [ "$f" = "$s/loop.json" ] && [ -e "$s/cards.jsonl.run" ] && ! ( flock -n 5 ) 5>>"$s/cards.jsonl.run" 2>/dev/null; then gone=1; fi
    done
    if [ "$n" != 0 ]; then out+=", $r ($n card$([ "$n" = 1 ] || echo s) running)"
    elif [ "$gone" = live ]; then out+=", $r (its loop's cards are not known: it moves to another engine)"
    elif [ -n "$gone" ]; then out+=", $r (cards of a loop that ended)"; fi
    # A release run of the project holds it too, with no card running: its loop starts the run (relfixes(),
    # lib/fulltest.sh) and the restart would end it with the loop. Read as relanywhere() (lib/install.sh) reads it.
    if k=$(keptcards "$s/cards-folder") && CARDS=$(dirname "$m")/$k relunder; then out+=", $r (a release run is under way)"; fi
  done <<<"$recs"
  for f in "$MACH"/slots/*.json "$MACH"/slots/.*.json; do # a project's name can start with a dot
    [ -f "$f" ] && [[ $seen != *$'\n'"${f##*/}"$'\n'* ]] || continue
    r=${f##*/}; r=${r%.json}
    # Split on \037, as roomed() reads it: read joins tabs around an empty field.
    IFS=$'\037' read -r p t k u <<<"$(jq -r '[.pid, .started, .running, .run] | map(if . == null then "" else tostring end) | join("\u001f")' "$f" 2>/dev/null)"
    if p_alive "$p" "$t"; then
      # A loop restarted on new code keeps its pid (turnrestart(), lib/run.sh) and can take another name (REPO,
      # lib/paths.sh) and state folder (ST): its old file, which it no longer writes, keeps the count it had. What
      # holds: a card holds its loop's run lock until it ends (fd 8, run()), and one loop writes one file (MSLOT). So
      # an older file of the same pid, start and run lock is left to the newer one, which counts that lock's cards
      # (each adopted); and a run lock that no process holds has no card on it, whatever the file says. A run lock is
      # the file its path names, as run() adopts by it (-ef): two paths of one file are one lock.
      for g in "$MACH"/slots/*.json "$MACH"/slots/.*.json; do
        [ -f "$g" ] && [ "$g" != "$f" ] && [ "$g" -nt "$f" ] || continue
        IFS=$'\037' read -r gp gt gu <<<"$(jq -r '[.pid, .started, .run] | map(if . == null then "" else tostring end) | join("\u001f")' "$g" 2>/dev/null)"
        [ "$gp" != "$p" ] || [ "$gt" != "$t" ] || [ -z "$u" ] || [ ! "$gu" -ef "$u" ] || continue 2
      done
      ! { [ -n "$u" ] && [ -e "$u" ] && ( flock -n 5 ) 5>>"$u"; } 2>/dev/null || continue
      # A slot at 0 leaves out a card that waits: the count is then the loop's own loop.json, beside its run lock
      # (SAYS, lib/paths.sh), read only when it is that same loop's and its running a whole number.
      n=''; [[ ! $k =~ ^[1-9][0-9]*$ ]] || n=$k
      [ -n "$n" ] || [[ $u != /*/cards.jsonl.run ]] || n=$(jq -r --arg p "$p" --arg t "$t" 'select((.pid | tostring) == $p and .started == $t)
        | .running | select(type == "number" and . >= 0 and . == floor)' "${u%/*}/loop.json" 2>/dev/null) || n=''
      if [[ ! $n =~ ^[0-9]+$ ]]; then out+=", $r (a loop that no record of the host file names: its cards are not known)"
      elif [ "$n" != 0 ]; then out+=", $r ($n card$([ "$n" = 1 ] || echo s) running, of a loop that no record of the host file names)"; fi
    elif [ -n "$u" ] && [[ $runs != *$'\n'"$u"$'\n'* ]] && [ -e "$u" ] && ! ( flock -n 5 ) 5>>"$u" 2>/dev/null; then
      out+=", $r (cards of a loop that ended, of no record of the host file)"
    fi
  done
  [ -z "$out" ] || echo "${out#, }"
}
# The release lock (CARDS/release/lock, as relunder(), lib/pick.sh, reads it) of this project and of each record of the
# host file (projects()), taken and kept, their descriptors in RELFROZEN, until relthaw(). release-run takes that lock
# with no wait before it starts a run (releasego(), commands/release-prep.sh), in each Conveyor commit, so no run starts
# while they are held. A loop on an older pin starts its run with no hold of the machine's lock (relfixes(),
# lib/fulltest.sh): a look alone let it start the run after the look, and the restart then ended its suite; held from
# the look to the end of the restart, the lock refuses that run, and relrelost() takes its mark off after it. Fails
# with 1, none kept, when a run holds one (RELBUSY: its repo), or with 2 when the records do not read. A project whose
# cards folder cannot be named, or that has no release folder (no run.json, so no run for a loop to start), is passed
# over, as by relanywhere() (lib/install.sh). The lock of a release-prep beside a release (relbeside(),
# lib/reldeploy.sh), which can outlive the release, is taken the same way.
relfreeze() {
  local r m d h k fd recs dirs=()
  RELFROZEN=() RELBUSY=''
  recs=$(projects) || return 2
  [ -z "${CARDS:-}" ] || dirs+=("$REPO"$'\t'"$CARDS/release")
  while IFS=$'\t' read -r r m _; do
    [ -n "$r" ] && d=$(reccards "$m") || continue
    dirs+=("$r"$'\t'"$d/release")
  done <<<"$recs"
  for h in "${dirs[@]}"; do
    r=${h%%$'\t'*} d=${h#*$'\t'}
    [ -d "$d" ] || continue
    # One lock file is opened once: a second open of it would be refused by this shell's own hold. p_fdis, not a test
    # of /dev/fd/<n> against the file, which is false on macOS.
    for k in "$d/lock" "$d/prep.lock"; do
      for fd in ${RELFROZEN[@]+"${RELFROZEN[@]}"}; do ! p_fdis "$fd" "$k" || continue 2; done
      { exec {fd}>>"$k"; } 2>/dev/null || continue # release-run cannot make it either: no run starts there
      flock -n "$fd" || { exec {fd}>&-; relthaw; RELBUSY=$r; return 1; }
      RELFROZEN+=("$fd")
    done
  done
}
relthaw() { local fd; for fd in ${RELFROZEN[@]+"${RELFROZEN[@]}"}; do exec {fd}>&-; done; RELFROZEN=(); }
# [--idle] <command...>: install-service's write and restart of the machine's service on a newer commit (installservice(),
# lib/install.sh), run under the machine's lock (mlocked()) and the release lock of each project it serves (relfreeze()),
# or fails with 2 when a release run of any project it serves is under way, or when the host file's records do not
# read, so such a run cannot be ruled out: the restart would end the run's suite. With --idle, also refuses with 2 when
# restartbusy() reports any active card or release run (checked before relfreeze() because restartbusy() calls
# relunder(), which flocks the same release lock files). What must stay true: no restart ends a
# release run. The other writer is a loop's relfixes() (lib/fulltest.sh), which marks and starts a run in one hold of
# the machine's lock, also while the machine is paused, as for an upgrade (docs/setup.md, Run): so a run is seen here,
# or starts only after the restart. A loop on an older pin marks a run with no hold of that lock, and its release-run is
# refused by the release locks held here: a mark the restart left with no run is taken off after it (relrelost()), so
# the new loop starts that run.
servicego() {
  local r idle=0 b
  [ "${1:-}" != --idle ] || { idle=1; shift; }
  if [ "$idle" = 1 ]; then
    # Check restartbusy() before relfreeze(): restartbusy() calls relunder(), which flocks the same release lock files.
    if ! b=$(restartbusy); then
      echo "conveyor: the records of $HOST do not read, so a card or release run of one of their projects may be under way, and a restart of the machine's Conveyor would end it: correct them, then run conveyor.sh install-service in $MAIN again" >&2
      return 2
    elif [ -n "$b" ]; then
      if [[ $b == *'(a release run is under way)'* ]]; then
        echo "conveyor: a release run is under way ($b) and a restart of the machine's Conveyor would end it: once it ends, run conveyor.sh install-service in $MAIN again" >&2
      else
        echo "conveyor: cards are running ($b) and a restart of the machine's Conveyor would end them: once they end, run conveyor.sh install-service in $MAIN again" >&2
      fi
      return 2
    fi
  fi
  if relfreeze; then :
  elif [ $? = 1 ]; then
    echo "conveyor: a release run of $RELBUSY is under way and a restart of the machine's Conveyor would end it: once it ends, run conveyor.sh install-service in $MAIN again" >&2
    return 2
  else
    echo "conveyor: the records of $HOST do not read, so a release run of one of their projects may be under way, and a restart of the machine's Conveyor would end it: correct them, then run conveyor.sh install-service in $MAIN again" >&2
    return 2
  fi
  "$@"; r=$?; relthaw; relrelost # a loop on an older pin marks with no hold of the machine's lock: its mark the restart left
  [ "$r" = 0 ] || return 1 # 2 is the refusal's alone
}
# The machine's service started again: systemd's unit on Linux, launchd's agent on macOS (install-service).
machinekick() {
  if [ "$(uname -s)" = Darwin ]; then launchctl kickstart -k "gui/$(id -u)/conveyor-machine"
  else systemctl --user restart conveyor-machine.service; fi
}
