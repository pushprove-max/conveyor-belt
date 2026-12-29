# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# The share of the temp space each test file gets, for the runners of test files that source this file: the full
# suite (.conveyor/test-full.sh) and the one-file runner (.conveyor/test-file.sh). A run with no
# share filled a 31 GB /tmp, and 155 files failed with "Disk quota exceeded" (#1238). Each file runs with a TMPDIR of
# its own, removed when it ends (share_run), and a file that writes past its share there (the host file's testTmpMB,
# docs/setup.md) fails alone, with the reason: the other files and the belt keep their space. Writes in the checkout
# count to the share too, once the file has ended (share_run). A file starts only when
# the space holds a share for it beside the shares of the files that run there, in this run or in another one
# (share_noroom, share_take). Without a shares folder, testTmpWaitSec bounds the wait.

# share_tmpbase: the folder a run makes its temp folder in, printed: TMPDIR, else /tmp; /tmp too when TMPDIR is under
# $HOME, as a test file's folder under $HOME is not removed when its run is killed (.conveyor/test-full.sh).
share_tmpbase() {
  local tb=${TMPDIR:-/tmp}
  case $tb/ in "${HOME:-/nonexistent}"/*) tb=/tmp ;; esac
  echo "$tb"
}

# casepat <case>: the pattern of node's --test-name-pattern or --test-skip-pattern that matches the case name <case>
# whole, its special characters escaped; the full suite (.conveyor/test-full.sh) and the one-file runner
# (.conveyor/test-file.sh) both use it.
# The four @tsv escapes already match their original characters in a Node regular expression.
casepat() { printf '^%s$' "$(sed 's#[][*.+?^${}()|/]#\\&#g' <<<"$1")"; }

# share_casefile <file>: whether <file> is an engine case file, whose runner, run on it alone, writes its time to the
# file CONVEYOR_TEST_TIMES names (case_times(), conveyor/tests/lib.sh). Both runners above time such a file so.
share_casefile() { [[ $1 =~ ^conveyor/tests/[a-z0-9]+(-[a-z0-9]+)*\.test\.sh$ ]]; }
# share_casetime <file> <times file>: the runner's time of the engine case file <file> in <times file>, printed as
# `<seconds><TAB><CPU seconds>`, only from a line in the form case_times() writes; nothing when there is none (a case
# of the file not run or not timed) or the file is missing.
share_casetime() {
  awk -F'\t' -v n="${1##*/}" 'NF == 3 && $1 == n && $2 ~ /^[0-9]+\.[0-9]$/ && $3 ~ /^[0-9]+\.[0-9]$/ { print $2 "\t" $3; exit }' "$2" 2>/dev/null
}

# share_pyunit <file>: whether <file> is a Python unit module under conveyor/pylib/tests/ or
# conveyor/pylib/foreman/tests/, run by both runners via `python3 -S -m unittest` from conveyor/.
share_pyunit() { [[ $1 =~ ^conveyor/pylib/(tests|foreman/tests)/([A-Za-z0-9_]+/)*test_[A-Za-z0-9_]+\.py$ ]]; }

# share_pyunit_cmd <file> [<unittest-arg>...]: sets SHARE_PYUNIT_CMD to the unittest command for <file>, run from
# conveyor/ with PYTHONPATH=$PWD (matching conveyor/unit/unit.sh).
share_pyunit_cmd() {
  local m=${1#conveyor/}; shift; m=${m%.py}
  # shellcheck disable=SC2034 # read by .conveyor/test-file.sh and .conveyor/test-full.sh
  SHARE_PYUNIT_CMD=(bash -c 'cd conveyor && PYTHONPATH=$PWD exec python3 -S -m unittest "$@"' _ "$@" "${m//\//.}")
}

# share_init <folder>: SHARE (the share in MB), LIMKB (in KB), SHARE_WAIT (the host file's testTmpWaitSec, 300 when
# unset: share_take), SPACE (the mount point of the space <folder> is in) and SHARE_DIR (below); when the host file's
# testTmpMB is not a whole number of MB from 1, or its testTmpWaitSec not a whole number of seconds, it prints why and
# fails.
share_init() {
  local host=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
  SHARE=2048; SHARE_WAIT=300
  [ ! -e "$host" ] || { SHARE=$(jq -r '.testTmpMB // 2048' "$host" 2>/dev/null); SHARE_WAIT=$(jq -r '.testTmpWaitSec // 300' "$host" 2>/dev/null); }
  [[ $SHARE =~ ^[1-9][0-9]{0,6}$ ]] || { echo "the host file's testTmpMB ($host) is '$SHARE', or the file cannot be read: it must be a whole number of MB from 1"; return 1; }
  [[ $SHARE_WAIT =~ ^(0|[1-9][0-9]{0,6})$ ]] || { echo "the host file's testTmpWaitSec ($host) is '$SHARE_WAIT', or the file cannot be read: it must be a whole number of seconds"; return 1; }
  LIMKB=$((SHARE * 1024))
  RESERVEKB=$LIMKB SHARE_TIMES=''
  SPACE=$(df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print $NF }'); SPACE=${SPACE:-$1}
  # The shares folder (share_others): shares/ in the machine's test slots' folder (conveyor/lib/slots.sh,
  # the library CONVEYOR_TEST_SLOTS names, else the checkout's), found here, as a serial suite reads no slots; empty
  # when the library cannot be read. A run under the read-manifest tracer is given it in CONVEYOR_TEST_SHARES
  # (fileeach(), conveyor/lib/fileeach.sh), set and maybe empty, and loads the checkout's library, not the engine's
  # outside it. A shares folder is used only once a library is loaded: share_room() and share_others() need its
  # slot_held, and with none every share looked held by no process, so another file's live share was removed.
  local lib=${CONVEYOR_TEST_SLOTS:-conveyor/lib/slots.sh}
  [ -z "${CONVEYOR_TEST_SHARES+set}" ] || lib=conveyor/lib/slots.sh
  SHARE_DIR=''
  # shellcheck source=/dev/null
  . "$lib" 2>/dev/null || return 0
  if [ -n "${CONVEYOR_TEST_SHARES+set}" ]; then SHARE_DIR=$CONVEYOR_TEST_SHARES
  else SHARE_DIR=$(slot_pool > /dev/null 2>&1 && echo "$SLOT_DIR/shares"); fi
  return 0
}

# share_quota <folder>: the KB left of this user's block quota on the space <folder> is in, printed; fails when the
# space has no quota for the user (or no hard limit), or it cannot be read (macOS, a kernel before quotactl_fd: Linux
# 5.14, tmpfs from 6.6).
share_quota() {
  [[ $OSTYPE == linux* ]] || return 1
  # df and stat omit user quotas. Read Linux if_dqblk directly (Q_GETQUOTA, USRQUOTA).
  perl -e '
    open my $dir, "<", $ARGV[0] or exit 1;
    my $buf = "\0" x 72;
    syscall(443, fileno($dir), 0x80000700, $< + 0, $buf) == 0 or exit 1;
    my ($hard, $bytes, $valid) = unpack "Qx8Qx40L", $buf;
    exit 1 unless ($valid & 1) && $hard;
    my $left = $hard - int(($bytes + 1023) / 1024);
    print $left > 0 ? $left : 0;
  ' "$1"
}

# share_free <folder>: the KB this user can still write under <folder>, printed: the space's free blocks (df), or what
# is left of the user's block quota there (share_quota) when that is less: a /tmp mounted with usrquota fails a write
# at the quota while df still shows free space. Fails when df gives no number.
share_free() {
  local f q
  f=$(df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print $4 }')
  [[ $f =~ ^[0-9]+$ ]] || return 1
  q=$(share_quota "$1") && [[ $q =~ ^[0-9]+$ ]] && [ "$q" -lt "$f" ] && f=$q
  echo "$f"
}

# share_others <folder> [locked]: remove stale shares only under the lock. Print the KB held (share_take), less those of
# the run whose folder is <folder> (a file's temp folder is in its run's) and those of a file whose temp folder holds
# <folder> (a run started inside a test file writes in that file's share). A share is a file of the shares folder,
# SHARE_DIR (share_init), so the runs of every checkout count each other's files: two runs that each counted only their
# own files started more than the space held (#1394). A share no process holds an flock on (slot_held: its run was
# killed) counts for nothing. 0 for a run with no shares folder.
share_others() {
  local f k s ft n=0
  [ -n "${SHARE_DIR:-}" ] || { echo 0; return 0; }
  for f in "$SHARE_DIR"/r.*; do
    [ -f "$f" ] || continue
    if ! slot_held "$f"; then
      [ "${2:-}" != locked ] || rm -f "$f" || return 1
      continue
    fi
    { IFS=$'\t' read -r k s ft < "$f"; } 2>/dev/null || continue
    [[ $k =~ ^[0-9]+$ ]] && [ "$s" = "$SPACE" ] && [ "${ft%/*}" != "$1" ] && [[ $1/ != "$ft"/* ]] && n=$((n + k))
  done
  echo "$n"
}

# share_plan <file>: one times record across worktrees, newest ten runs (end time and peak KB).
# A batch has one folder for many files and no per-file measurement.
share_plan() {
  local key peak
  RESERVEKB=$LIMKB SHARE_TIMES=''
  [ -n "$SHARE_DIR" ] && [ -n "$1" ] || return 0
  # A custom slots library need only supply the slot functions.
  # shellcheck source=conveyor/lib/portable.sh
  declare -F p_sha256 > /dev/null || . "${BASH_SOURCE[0]%/*}/../conveyor/lib/portable.sh" || return 1
  key=$(printf '%s' "$1" | p_sha256) || return 1
  SHARE_TIMES=$SHARE_DIR/times.$key
  [ -e "$SHARE_TIMES" ] || return 0
  peak=$(awk -F '\t' '
    NF != 2 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || length($2) > 15 || NR > 10 {
      print FILENAME ": invalid temp measurement at line " NR > "/dev/stderr"; exit 1
    }
    $2 > peak { peak = $2 }
    END { if (!NR) exit 1; printf "%.0f", peak + 0 }
  ' "$SHARE_TIMES") || { echo "cannot read temp history for $1 from $SHARE_TIMES" >&2; return 1; }
  RESERVEKB=$((peak * 2))
  [ "$RESERVEKB" -ge $((128 * 1024)) ] || RESERVEKB=$((128 * 1024))
  [ "$RESERVEKB" -le "$LIMKB" ] || RESERVEKB=$LIMKB
}

# A partial run uses the whole file's reservation but must not displace its peaks.
share_partial() { SHARE_TIMES=''; }

# Serialize concurrent finishes. Readers see a complete record even while another run updates it.
share_record() (
  local next
  exec 9>> "$SHARE_DIR/lock" && flock -w 60 9 || return 1
  next=$(mktemp "$SHARE_TIMES.XXXXXX") || return 1
  trap 'rm -f "$next"' EXIT
  if [ -e "$SHARE_TIMES" ]; then tail -n 9 "$SHARE_TIMES" > "$next" || return 1; fi
  printf '%s\t%s\n' "$EPOCHSECONDS" "$1" >> "$next" && mv "$next" "$SHARE_TIMES"
)

# share_noroom <folder> <running KB> [<other KB>]: keep one full share for the belt.
share_noroom() {
  local f o=${3:-0} need
  need=$((LIMKB + RESERVEKB + $2 + o))
  SHARE_WAITWHY=''
  f=$(share_free "$1") || { SHARE_WHY="the free space under $SPACE could not be read (df), so it is not known to hold the file's share"; echo "$SHARE_WHY"; return 0; }
  [ "$f" -lt "$need" ] || return 1
  SHARE_WAITWHY="waits for room in the temp folder: $((f / 1024)) MB free, $(((need + 1023) / 1024)) MB needed"
  SHARE_WHY="$((f / 1024)) MB is free to this user under $SPACE (its free space, or what is left of the user's quota there when that is less), and it needs $(((need + 1023) / 1024)) MB there: $(((RESERVEKB + 1023) / 1024)) MB for this file, $SHARE MB kept for the belt (the host file's testTmpMB) and $((($2 + o + 1023) / 1024)) MB for running files"
  echo "$SHARE_WHY"
}

# share_take <temp folder>: takes the share of the file that runs in <temp folder>, a file of the shares folder
# (share_others) that this shell holds an flock on through SHARE_FD, named in SHARE_RES; what the file starts inherits
# the descriptor, so the share is held until the last of them ends. The room, beside the shares the other files hold
# there, of this run or of another, is checked and the share taken under the folder's lock, so two runs never both
# take the last room. A file can give back both its reservation and the space it wrote. Wait while any share is
# held, even if giving back its reservation alone would not be enough. With no shares folder the runner cannot
# tell whether a file runs, so it waits up to testTmpWaitSec. SHARE_WHY says why a file could not start.
# Its wait goes to the wait file CONVEYOR_TEST_SLOTWAIT names (a file's run of its own, conveyor/lib/fileeach.sh), in
# the form of the runner's wait for a test slot (conveyor/conveyor.test.sh), the seconds already there added:
# `<seconds> <epoch second it began>` while it waits (share_waitbegin), `<seconds>` once it ends. The file's time limit
# leaves it out (fe_clock: the owner, 2026-12-07: the limit counts only the time the cases run). Bug #3085: the wait
# was written nowhere, and a file that waited for room timed out with no case failed. With no such variable (a file
# run by hand), nothing is written. A file refused for want of room after a wait has `; it waited <n> s for room`
# at the end of SHARE_WHY: the result names the wait.
share_take() {
  local r
  SHARE_WAITAT=''; SHARE_WAITBASE=0
  [ -z "${CONVEYOR_TEST_SLOTWAIT:-}" ] || { read -r SHARE_WAITBASE _ < "$CONVEYOR_TEST_SLOTWAIT"; } 2>/dev/null
  [[ $SHARE_WAITBASE =~ ^(0|[1-9][0-9]{0,8})$ ]] || SHARE_WAITBASE=0
  share_room "$@"; r=$?
  [ -z "${SHARE_MARK:-}" ] || rm -f "$SHARE_MARK"
  [ -n "$SHARE_WAITAT" ] || return "$r"
  [ -z "${CONVEYOR_TEST_SLOTWAIT:-}" ] || { echo "$((SHARE_WAITBASE + EPOCHSECONDS - SHARE_WAITAT))" > "$CONVEYOR_TEST_SLOTWAIT"; } 2>/dev/null
  [ "$r" = 0 ] || [ -z "$SHARE_NOROOM" ] || SHARE_WHY+="; it waited $((EPOCHSECONDS - SHARE_WAITAT)) s for room"
  return "$r"
}

# share_waitbegin: the start of share_take's wait, once for each share_take (SHARE_WAITAT), written to the wait file.
share_waitbegin() {
  [ -z "$SHARE_WAITAT" ] || return 0
  if [ -n "${SHARE_LOG:-}" ]; then
    SHARE_MARK=${SHARE_LOG%/*}/room/$BASHPID
    mkdir -p "${SHARE_MARK%/*}" && echo "$SHARE_WAITWHY" > "$SHARE_MARK" || { SHARE_WHY="could not write the wait to $SHARE_MARK"; return 1; }
  fi
  SHARE_WAITAT=$EPOCHSECONDS
  [ -z "${CONVEYOR_TEST_SLOTWAIT:-}" ] || { echo "$SHARE_WAITBASE $SHARE_WAITAT" > "$CONVEYOR_TEST_SLOTWAIT"; } 2>/dev/null
}

# share_room <temp folder>: share_take's own wait and take of the share, as share_take describes them.
share_room() {
  local d=${SHARE_DIR:-} l o end
  SHARE_RES=''; SHARE_NOROOM=''; SHARE_WAITED=''
  if [ -z "$d" ]; then
    end=$((SECONDS + SHARE_WAIT))
    while share_noroom "$1" 0 >/dev/null; do
      [ -n "$SHARE_WAITWHY" ] || return 1
      [ "$SECONDS" -lt "$end" ] || { share_stuck "$1"; return 1; }
      share_waitlog
      share_waitbegin || return 1
      sleep 1
    done
    return 0
  fi
  mkdir -p "$d" 2>/dev/null || { SHARE_WHY="the shares folder $d could not be made"; return 1; }
  while :; do
    { exec {l}>> "$d/lock" && flock -w 60 "$l"; } 2>/dev/null || { SHARE_WHY="the lock of the shares folder $d could not be taken"; return 1; }
    # A share no process holds is left by a run that was killed: it is removed, under the lock, as none is made then.
    o=$(share_others "$1" locked) || { SHARE_WHY="a stale share in $d could not be removed"; exec {l}>&-; return 1; }
    if ! share_noroom "$1" 0 "$o" >/dev/null; then
      { SHARE_RES=$(mktemp "$d/r.XXXXXX") && exec {SHARE_FD}>> "$SHARE_RES" && flock "$SHARE_FD" \
        && printf '%s\t%s\t%s\n' "$RESERVEKB" "$SPACE" "$1" > "$SHARE_RES"; } 2>/dev/null \
        || { SHARE_WHY="its share could not be kept in $d"; exec {l}>&-; return 1; }
      exec {l}>&-; return 0
    fi
    exec {l}>&-
    [ -n "$SHARE_WAITWHY" ] || return 1
    [ "$o" != 0 ] || { share_stuck "$1"; return 1; }
    share_waitlog
    share_waitbegin || return 1
    sleep 0.5
  done
}

# The card's runner makes its own run folder under the temp base. Never scan the mount point (often /).
share_stuck() {
  SHARE_NOROOM=1
  SHARE_WHY+=$(share_quotanote "$1")
  [ -n "${SHARE_LOG:-}" ] || return 0
  local base biggest
  base=$(share_tmpbase)
  biggest=$(set -o pipefail
    find "$base" -mindepth 1 -maxdepth 1 -exec du -sk {} + | sort -rn |
      awk 'NR <= 5 { sub(/^[0-9]+[[:space:]]/, ""); gsub(/[[:cntrl:]]/, "?"); printf "%s%s", (NR > 1 ? ", " : ""), $0 }') ||
    biggest="${biggest:+$biggest, }could not measure all entries under $base with du"
  SHARE_WHY+="; largest entries in the temp folder: $biggest"
}

# Log the wait once for share_take. The start line closes it when the file starts.
share_waitlog() {
  [ -z "$SHARE_WAITED" ] || return 0
  SHARE_WAITED=1
  [ -z "${SHARE_LOG:-}" ] || [ -z "${SHARE_FILE:-}" ] || printf 'TESTRUN wait\t%s\n' "$SHARE_FILE" >> "$SHARE_LOG"
}

# share_quotanote <folder>: explain when the user's quota limits free space.
share_quotanote() {
  local f q
  f=$(df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print $4 }'); q=$(share_quota "$1") || return 0
  [[ $f =~ ^[0-9]+$ ]] && [[ $q =~ ^[0-9]+$ ]] && [ "$q" -lt "$f" ] || return 0
  echo "; the room missing is this user's quota on $SPACE ($((q / 1024)) MB left of it), not the space ($((f / 1024)) MB free): the user's own files there fill it"
}

# The engine makes one run folder under TMPDIR. Count each entry in it, including each whole case folder, before TERM.
share_largest() {
  find "$1" -mindepth 2 -maxdepth 2 -exec du -sk {} + | sort -rn | sed -n '1,5p' > "$1.largest"
}

# share_guard <temp folder> <pid file> <mark>: stops the test file that <pid file> names once its temp folder holds its
# share or more, as the size limit (ulimit -f, share_run) caps one file but not many: TERM to it and its children,
# KILL 10 s later. It first stops the file (STOP, a builtin) and lets it go on (CONT) only once the TERM is sent: the
# pkill that finds its children reads every process, 0.2 s and more on a busy machine, and a file wrote two shares in
# that time. <mark> records each new peak for share_run, even if the test removes its files. It looks once the file has started and
# waits 0.5 s below half the share, 0.1 s otherwise. Keep the first look prompt (#1394). It first closes
# every descriptor from 3 up it inherited: its `sleep` runs on for up to 0.5 s after share_run kills it, and held the
# test file's slot (the lock its worker inherits, conveyor/lib/slots.sh) that long, so the suite's next file waited.
share_guard() {
  local p='' k f peak=0 delay
  for f in /dev/fd/*; do f=${f##*/}; [[ $f =~ ^[0-9]+$ ]] && [ "$f" -ge 3 ] && eval "exec $f>&-" 2>/dev/null; done
  while :; do
    delay=0.1
    if [ -n "$p" ] || read -r p < "$2"; then
      k=$(du -sk "$1"); k=${k%%[[:space:]]*}
      if [[ $k =~ ^[0-9]+$ ]] && (( k * 2 < LIMKB )); then delay=0.5; fi
      if [ "${k:-0}" -gt "$peak" ]; then
        echo "$k" >> "$3" && peak=$k
      fi
      if [ "${k:-0}" -ge "$LIMKB" ]; then
        kill -STOP "$p"
        [ -z "${CONVEYOR_PFR_WORKERS:-}" ] || share_largest "$1"
        pkill -TERM -P "$p"; kill -TERM "$p"; kill -CONT "$p"
        sleep 10; pkill -KILL -P "$p"; kill -KILL "$p"; return 0
      fi
    fi
    sleep "$delay" || return 0
  done 2>/dev/null
}

# share_run <label> <folder> <command>...: runs one test file's command (a function, or a program it execs) with
# TMPDIR <folder>, made here and removed when it ends, no one file it writes larger than its share (ulimit -f, in KB
# in bash) and stopped once the folder holds its share (share_guard). It prints the command's output, then, when the
# folder reached its share (also when the command ended by itself between the guard's looks), `<label> wrote ...`
# with the share and the space, and exits with the command's status, or 1 then. The same when the files new in the
# checkout ($PWD) and the folder hold its share together, or one new file there is at the size limit: these are seen
# only once the command has ended, and a file run beside it in a parallel suite that wrote them while it ran fails it
# too, as nothing tells which file wrote them. The command starts only once its share is taken (share_take, which
# waits for room): when it cannot be, `<label> did not start: <why>` and exit 1, and when that is for want of room
# (share_take's SHARE_NOROOM: a host problem, not a failed test) <folder>.noroom holds the line too, for the caller to
# tell such a file from one that failed. When <folder> or that .noroom file cannot be made (a full space, or one out
# of inodes), `<label> did not start: ...` and exit SHARE_NOSTART (75), for the caller to
# tell such a file from one that failed: no command's exit is 75 here, as a command's own 75 is 1. A TERM, INT or HUP
# to it is passed to the command, and the folder is still removed; a run stopped with KILL leaves the folder to its
# caller's own temp folder, which <folder> is in. It runs in a subshell of its own, so its traps are not its caller's.
# SHARE_CPU, when the caller names a file in it: the CPU seconds (user plus system, one decimal) of the command and
# all it started, written there: this subshell's children's times (`times`) when the command has ended, less those
# before it started. The guard is not in them: it still runs then, and a child's time is counted when it is waited
# for. Bug: the caller took the time from its own children's times around this call, so the guard's `du` and `sleep`
# every 0.1 s of clock time, and this function's own `du` and `find`, were counted as the file's: a file's CPU
# seconds rose with its clock time and with the host's load (a start-up that burns 0.6 CPU s was timed 0.8 to 0.9).
# SHARE_LOG and SHARE_FILE, when the caller sets both (a run's test log and the test file): `TESTRUN wait<TAB><file>`
# goes to that log once the file waits for its share
# (share_waitlog), and `TESTRUN start<TAB><file>` when the command starts after such a wait line: a start with no wait
# before it tells no reader anything, so a run with no wait logs neither line. Then a run that ran out of
# time while the file still waited does not name that file as the one that ran out of time (testfails(),
# conveyor/lib/testrun.sh). The file did not start, so a run again that passes it does not make it flaky.
SHARE_NOSTART=75
share_run() (
  local SHARE_MARK='' label=$1 ft=$2 g c='' k st o f pr peak sample; shift 2
  mkdir "$ft" || { echo "$label did not start: its temp folder $ft could not be made"; return "$SHARE_NOSTART"; }
  trap 'rm -rf "$ft"; exit 143' TERM INT HUP
  share_take "$ft" || { echo "$label did not start: $SHARE_WHY"; rm -rf "$ft"; [ -z "$SHARE_NOROOM" ] && return 1
    { echo "$label did not start: $SHARE_WHY" > "$ft.noroom"; } 2>/dev/null && return 1; return "$SHARE_NOSTART"; }
  # Keep only one belt share in share_take. The batch may write its full reservation.
  local limit="$LIMKB KB (the host file's testTmpMB, $SHARE MB)"
  if [ -n "${CONVEYOR_PFR_WORKERS:-}" ]; then
    LIMKB=$RESERVEKB
    limit="$LIMKB KB ($CONVEYOR_PFR_WORKERS workers at $SHARE MB each, the host file's testTmpMB)"
  fi
  trap '[ -z "$c" ] || kill -TERM "$c" 2>/dev/null' TERM INT HUP
  [ -z "$SHARE_WAITED" ] || [ -z "${SHARE_LOG:-}" ] || [ -z "${SHARE_FILE:-}" ] || printf 'TESTRUN start\t%s\n' "$SHARE_FILE" >> "$SHARE_LOG"
  share_guard "$ft" "$ft.pid" "$ft.over" > /dev/null 2>&1 < /dev/null & g=$!
  [ -z "${SHARE_CPU:-}" ] || times > "$ft.cpu"
  ( echo "$BASHPID" > "$ft.pid"; ulimit -f "$LIMKB" 2>/dev/null; export TMPDIR=$ft
    # test-full sets DEPSDIR even without tracing. Card and push files already have a private home.
    if [ -n "${DEPSDIR+x}" ]; then
      . "${BASH_SOURCE[0]%/*}/../conveyor/lib/testgit.sh" && testhome "$ft/home" || exit 1
    fi
    if [ "$(type -t "$1")" = function ]; then "$@"; else exec "$@"; fi ) & c=$!
  # A wait a signal cut short is waited again until the command has ended.
  while wait "$c"; st=$?; kill -0 "$c" 2>/dev/null; do :; done
  [ -z "${SHARE_CPU:-}" ] || { times >> "$ft.cpu"
    awk 'function c(x, a) { sub(/s$/, "", x); split(x, a, "m"); return a[1] * 60 + a[2] } { gsub(/,/, ".") }
      NR == 2 || NR == 4 { n[NR] = c($1) + c($2) } END { printf "%.1f\n", n[4] - n[2] }' "$ft.cpu" > "$SHARE_CPU"; rm -f "$ft.cpu"; } 2>/dev/null
  [ "$st" != "$SHARE_NOSTART" ] || st=1
  kill "$g" 2>/dev/null; wait "$g" 2>/dev/null
  k=$(du -sk "$ft"); k=${k%%[[:space:]]*}
  if ! [[ $k =~ ^[0-9]+$ ]]; then
    echo "$label could not measure its temp folder $ft with du"; st=1
  else
    peak=$k
    if [ -s "$ft.over" ]; then
      while read -r sample; do [ "$sample" -le "$peak" ] || peak=$sample; done < "$ft.over"
    fi
    # Only the final size overlaps the checkout files counted below.
    [ "$peak" -lt "$LIMKB" ] || k=$peak
    if [ -n "$SHARE_TIMES" ] && ! share_record "$peak"; then
      echo "$label could not write its temp history to $SHARE_TIMES"; st=1
    fi
  fi
  # Count new checkout files outside Git, dependencies, engine state and the temp folder's parent.
  # the size limit kills only the command that writes, so a test whose last command passes exits 0 with a file cut at
  # its share there, and a test can write many files there that each stay under the limit (#1394).
  pr=(find "$PWD" \( -path "$PWD/.git" -o -path "$PWD/node_modules" -o -path "$PWD/conveyor/state"
    -o -path "${ft%/*}" \) -prune -o -type f -newer "$ft.pid")
  # Only find prints absolute paths. du prefixes its lines with the allocated KB.
  while IFS= read -r f; do
    if [[ $f != /* ]]; then o=$f; continue; fi
    echo "$label wrote a file larger than its share, or one the size limit (ulimit -f) cut at its share of $limit: $f: it fails, or a file run beside it wrote it"; st=1
  done < <(unset CONVEYOR_DEPS_OUT
    "${pr[@]}" -exec du -k {} + -size +$((LIMKB * 1024 - 1))c -print 2>/dev/null |
      awk '/^\// { print; next } { s += $1 } END { print s + 0 }')
  if [ "${k:-0}" -ge "$LIMKB" ]; then
    if [ -n "${CONVEYOR_PFR_WORKERS:-}" ]; then
      [ -e "$ft.largest" ] || share_largest "$ft"
      echo "$label: largest temp entries by case (KB)"
      cat "$ft.largest"
    fi
    echo "$label wrote $k KB in its temp folder, and its share of the space under $SPACE is $limit: it fails"; st=1
  elif [ $((${k:-0} + o)) -ge "$LIMKB" ]; then
    echo "$label wrote $o KB in $PWD, outside its temp folder, and ${k:-0} KB in it, and its share of the space is $limit: it fails, or a file run beside it wrote them"; st=1
  fi
  # u+w: the folder may hold read-only folders (an install), which rm cannot empty.
  chmod -R u+w "$ft" 2>/dev/null; rm -rf "$ft" "$ft.pid" "$ft.over" ${SHARE_RES:+"$SHARE_RES"}
  return "$st"
)
