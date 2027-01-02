#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The run of test files, each alone, through the pack's test.fileCommand (filecmd(), lib/testrun.sh): side by side
# on test slots for a card's list, else one at a time. Sourced, never
# run: filecmd() puts this function's text in the command it makes, so the command needs no file of the engine's where
# it runs.
# closefds (descriptor closing) is slots.sh's: a caller that sources this file alone gets it here.
declare -F closefds > /dev/null || . "${BASH_SOURCE[0]%/*}/slots.sh" || return 1
declare -F testhome > /dev/null || . "${BASH_SOURCE[0]%/*}/testgit.sh" || return 1

# fileeach <side|one> <test.fileCommand> <FILELIMIT> <LOADSCALE> <log> [file...]: runs each file alone with the
# command, the file's path added as its last argument and in CONVEYOR_TEST_FILE, its place in the run (1, 2 and so on)
# in CONVEYOR_TEST_N. It logs each to <log> (the run's log `files`) as a runner does: `TESTRUN files=<n>` before the
# first begins (#433: a file's own run prints its own count), `== <file>` as it begins, `-- ok <file>` or
# `-- FAIL <file>` as it ends; and before each file after the first begins, a `=@ <bytes> <log>` line for each other
# log in its folder then: watch() (wideeach(), lib/testlist.sh) reads what the files begun before it reported from
# those, and k - 1 files begun can report no more than k - 1 files, side by side or not; side by side, a file the
# other logs together name more times than its `== <file>` lines was run by another file's run too (wideeach() reads
# that as well). A file's end line is logged by the file's own process as its command ends, as a run one at a time
# logs it, never later by the run (which can be waiting for a slot then): a run stopped after a file passed keeps that
# pass in the log. Exits 1 when a file failed. A command the launch shell could not run (126 or 127) has a line
# `TESTRUN cannotrun<TAB><file><TAB><exit>` after its `-- FAIL` line.
# side (a card's list, filecmd() files): the files run side by side, each in its own process on a test slot of its own
# (lib/slots.sh, the library CONVEYOR_TEST_SLOTS names): the run's home slot when no other file of the run is on it
# (slot_take), else a slot of the pool, waited for, so a card never runs more files at once than it holds slots and
# never waits on the pool for its first. Each file is pinned to its slot's core (slot_mine), and a file that cannot be
# pinned fails. Each file's output goes to a file of its own (<log>.out/<n>), printed whole, `== <file>` first and its
# end line last, once it and every file before it have ended: the output has the files in the list's order, as a run
# one at a time has it, so a case's line is read under its own file (testfails()). Its end line goes to <log> as it
# ends. one (a run of a list's `fail` lines), or a run that cannot read the slots (no CONVEYOR_TEST_SLOTS, or
# slot_pool fails): each file runs once the one before it has ended, its output straight to the run's.
# Each file runs in a process group of its own (timeout's), with the file's own time limit, its `# timeout: <seconds>`
# line (FILELIMIT), times the run's load factor (CONVEYOR_LOAD_FACTOR: loadfactor(), LOADSCALE, rounded up), and the
# file's command gets the epoch second that limit ends at in CONVEYOR_TEST_END (empty with no such line), so a wait of
# its own can end before it. At that limit, a load factor read again that is higher grows it (fe_grow: with
# CONVEYOR_LOAD_LIVE=1 alone, never past the line's seconds times 3). The limit counts only the time the file's
# cases run (the owner, 2026-12-01): the seconds its runner of cases waits for a test slot, which it writes to the
# file CONVEYOR_TEST_SLOTWAIT names (conveyor/conveyor.test.sh), and the seconds its runner waits for room in the temp
# space, which it writes there too (share_take, .conveyor/test-share.sh: the owner, 2026-12-07), move its end on (fe_clock; a pool worker's file,
# fe_pool, the same), so CONVEYOR_TEST_END is its end with no such wait. Past it,
# timeout ends the file and everything it started, and the output says it timed out, and with a factor over 1, the
# line's own seconds and the factor. Its log keeps it begun with no `-- ok|FAIL` line, and a `-- timeout <file>` line
# in the log alone (testclock() reads it, so the run's limit is never said to have stopped it, and testfails() names
# the file in ownLimit), and the run, once its other files ran, exits 124, as a run that ran out of time does: testfails() names it as
# the run's timeout. It lists failed cases when every selected case has a result or a timeout. A timeout alone
# on main does not count as a failure there (mainred.sh verdicts()). Both
# the mutation check and the Board's Run action read the exit as timed out. A file with no such line has the run's
# limit (testTimeout: testlist.sh testclock()). When the run itself is ended (TERM, as at that limit), each file still
# running is ended with it, its process group too, and every file begun is printed with no end line, then the run
# exits 143. A process a file's run leaves running, in that group, is out of the test command's group, which the
# runner watches to give the home slot back (slot_left(), lib/slots.sh): a process of the run's own, in the command's
# group, that holds no descriptor it inherited but the file's slot, stays while the file's group has one, so the
# file's slot, and the home slot, stay taken until it has ended.
# With CONVEYOR_TEST_FAILFAST=1 (side only: a card's run with the rule Stop a card's tests at the first failure on,
# filecmd() fast), the first file that fails (or times out; not one its runner did not start for a problem of the host,
# fe_ended) ends the run: no further file starts, each file still
# running is ended as at the run's end (its output printed with no end line), and each file not run or not finished is
# logged `-- notrun <file>` (testfails() notRun) and named in the output as not run, never as passed. Each file's command
# gets the mark too, so a runner of cases (conveyor/conveyor.test.sh) stops at its first failed case as well.
# On slots, each file's command is also given CONVEYOR_TEST_RED, a full path of its own (<log>.out/<n>.red, red): a
# runner of cases makes that file as soon as a case fails, before it ends what the case left (case_keep,
# conveyor/tests/lib.sh). The run reads it as that file's failure, as it reads a file's failed exit: no further file
# starts, and each other file still running is ended then, not once the failed file has ended. The file that made it
# is not ended: it ends on its own, and its exit and output say what failed. A run so stopped fails, though that file
# then passes, as files were not run. A pool worker (fe_pool) is given one of its own (<log>.out/w<k>.red), which
# its runner of cases makes for the file it runs: the run reads it as that file's mark (fp_one).
# Each file's command is given CONVEYOR_TEST_STOP, a path of its own: the run makes that file before it ends the file
# at its first failure or at the run's end (not at the file's own time limit), so a runner of cases does not name a
# case so stopped as timed out (case_stopped, conveyor/tests/casemarks.sh), and removes it once the file has ended. One
# that an earlier process of the same id left is removed before the file starts.
# With CONVEYOR_TEST_POOLCMD, the pack's test.poolCommand (side only: filecmd() files), the files run through that
# command's persistent workers in place of the command each (fe_pool, below), with the same output, log lines, time
# limits, fast stop and end; a run of a list's `fail` lines (one) runs each file alone with the command it is given.
# With CONVEYOR_DEPS_DIR (a folder) and CONVEYOR_DEPS_LIB (the read-manifest tracer, lib/testcache.sh cachedeps()) both
# set (a full suite run with the test cache: fullcached(); a card's run: tests() and cardtrace(), lib/fullcache.sh),
# each file's command runs with the tracer loaded, its read manifest CONVEYOR_DEPS_DIR/<its path, each / as :>, and
# the two names unset, so a run of fileeach() that the file starts writes no manifest of its own in place of this
# one's. The pool's workers (fe_pool) run many files in one process, so no manifest is made there.
# Such a command also runs with no read of the user's home or a PATH folder the tracer would record (the owner's
# choice): PATH a folder of links to the other folders' programs and the /usr folders (fe_tracepath, removed at the
# run's end; each name finds the program it found before), so a program looked for is not missed in a home folder;
# Each file gets private settings and state under /tmp, outside the recorded inputs.
# Existing ~/.cargo and ~/.rustup stay
# named in CARGO_HOME and RUSTUP_HOME when unset, so Rust tests still find them after HOME moves.
# The runner's shares folder
# (share_init) is found here, with the tracer not loaded, and given as CONVEYOR_TEST_SHARES: the test slots' library
# that CONVEYOR_TEST_SLOTS names is the engine's, outside the checkout, and a read of it would keep the pass out.
fileeach() { # <side|one> <test.fileCommand> <FILELIMIT> <LOADSCALE> <log> [file...]
  local fc=$2 fl=$3 ls=$4 l=$5 o=$5.out f g n s i=0 nx=1 r=0 to='' sl='' ff='' fast='' red='' pc='' he pd='' pdq sd='' ce=''
  pd=$(mktemp -d /tmp/conveyor-path.XXXXXXXX) || exit 1
  printf -v pdq %q "$pd"
  # shellcheck disable=SC2064 # pdq holds the path now so EXIT removes it on every exit of the run's shell
  trap "rm -rf -- $pdq" EXIT
  [ -z "${CONVEYOR_DEPS_DIR:-}" ] || [ -z "${CONVEYOR_DEPS_LIB:-}" ] || fe_traceenv
  local -A job=() wp=() wi=() wt=() wl=() wd=() # wp to wd: fe_pool's workers, still read by fe_halt after it returns
  local -a fs=("${@:6}") ex=() fn=() fsec=() fgf=() # fgf: the load factor a file's limit grew by (fe_grow), when it grew
  local gf=${TMPDIR:-/tmp}/conveyor-grown.$$ # gf.<n>: file <n>'s grown limit and factor, as its clock (fe_clock) wrote them
  echo "TESTRUN files=${#fs[@]}" >> "$l"
  [ "$1" != side ] || [ "${CONVEYOR_TEST_FAILFAST:-}" != 1 ] || fast=1
  [ "$1" != side ] || pc=${CONVEYOR_TEST_POOLCMD:-} # one (a run of a list's `fail` lines) runs each file alone
  # shellcheck source=/dev/null
  if [ "$1" = side ] && [ -n "${CONVEYOR_TEST_SLOTS:-}" ] && . "$CONVEYOR_TEST_SLOTS" && slot_pool; then sl=1; mkdir -p "$o" || exit 1; fi
  [ -z "$pc" ] || mkdir -p "$o" || exit 1
  [ -z "$fast" ] || [ -z "$sl" ] || { red=$(cd "$o" && pwd -P) || exit 1; rm -f "$red"/*.red; }
  # The end of file <pid>'s run, its exit <x> (K: it was ended with the run; N: the first failure ended it), for
  # fe_shown: its process logged it. A failure of a fast run is its first failure (ff), not a file logged not started (TESTRUN host).
  # <pid> a pool worker (fe_stop, fe_halt ended it): fp_stopped reads the file's end, or its output so far, from it.
  fe_ended() { # <pid> <x>
    local k=${job[$1]} w; ex[k]=$2; unset "job[$1]"
    [ -z "$pc" ] || for w in "${!wp[@]}"; do [ "${wp[$w]}" != "$1" ] || ! fp_stopped "$w" || return 0; done
    [ -z "$fast" ] || [ "$2" = 0 ] || [ "$2" = K ] || [ "$2" = N ] || grep -qsF "TESTRUN host"$'\t'"${fs[k - 1]}"$'\t' "${l%/*}"/* || ff=1
  }
  # The first failure of a fast run: each file still running is ended (its own trap ends its group) and, as each
  # file not begun, logged as not run. A file that made its failed mark (CONVEYOR_TEST_RED) is waited for, not ended.
  fe_halt() {
    local q x k; local -A kept=()
    for q in "${!job[@]}"; do if [ -n "$red" ] && [ -e "$red/${job[$q]}.red" ]; then kept[$q]=1; else kill -TERM "$q" 2>/dev/null; fi; done
    for q in "${!job[@]}"; do
      [ -z "$pc" ] || [ -z "${kept[$q]:-}" ] || continue; k=${job[$q]}; wait "$q"; x=$? # a pool worker's marked file: fe_kept
      [ -n "${kept[$q]:-}" ] || [ "$x" != 143 ] || x=N
      fe_ended "$q" "$x"; [ "${ex[k]}" != N ] || echo "-- notrun ${fs[k - 1]}" >> "$l" # a pool file's late end line is its end (fe_ended)
    done; [ -z "$pc" ] || fe_kept "${!kept[@]}"
    for ((k = 1; k <= ${#fs[@]}; k++)); do
      [ -z "${fn[k]+x}" ] && [ -z "${ex[k]+x}" ] || continue
      ex[k]=S; echo "-- notrun ${fs[k - 1]}" >> "$l"
    done
  }
  # Each file that has ended, logged, then printed as fe_shown prints it. A file's failed mark is a failure (ff).
  fe_reap() {
    local q
    for q in "${!job[@]}"; do kill -0 "$q" 2>/dev/null || { wait "$q"; fe_ended "$q" $?; }; done
    [ -z "$red" ] || for q in "${!job[@]}"; do [ ! -e "$red/${job[$q]}.red" ] || ff=1; done
    fe_shown
  }
  # True once a fast run has failed, each file that ended read first (fe_reap).
  fe_red() { fe_reap; [ -n "$ff" ]; }
  # The run is ended: each file still running is ended (its own trap ends its group), and every file begun is printed.
  fe_stop() {
    local q x
    for q in "${!job[@]}"; do kill -TERM "$q" 2>/dev/null; done
    for q in "${!job[@]}"; do wait "$q"; x=$?; [ "$x" != 143 ] || x=K; fe_ended "$q" "$x"; done
    fe_shown; [ -z "$pc" ] || rm -f "$o"/w*.in "$o"/w*.out "$o"/w*.wait "$o"/w*.red; rmdir "$o" 2>/dev/null; [ -z "$pd" ] || rm -rf "$pd"; exit 143
  }
  trap fe_stop TERM INT
  [ -z "$pc" ] || { fe_pool; fe_end; }
  for f in "${fs[@]}"; do
    i=$((i + 1))
    # A fast run's wait for a slot reads the files that ended as it waits (SLOT_STOP: fe_red): a push that takes each
    # slot coming free would else hold it there while the files still running go on after a failure.
    if [ -n "$sl" ]; then
      SLOT_STOP=${fast:+fe_red} slot_take || { [ "$?" != 2 ] || r=1; break; }
    else for g in "${!job[@]}"; do wait "$g"; fe_ended "$g" $?; done; fi
    fe_reap
    [ -z "$ff" ] || { [ -z "$sl" ] || slot_free; break; }
    fe_begin "$i" "$f"
    # The file's own process: its trap makes its stop mark (st), ends its clock (c: fe_clock) and the file's group when the run is ended, before the file's run has begun too.
    # shellcheck disable=SC2030,SC2031 # p and c are the subshell's own
    ( p='' c='' st=${TMPDIR:-/tmp}/conveyor-stop.$BASHPID; wf=${TMPDIR:-/tmp}/conveyor-slotwait.$BASHPID; trap '[ -z "$c" ] || kill "$c" 2>/dev/null; [ -z "$p" ] || { : > "$st"; kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null; rm -f "$st"; }; [ ! -e "$wf" ] || rm -f "$wf"; exit 143' TERM
      # The runner reads its own slot timer after it switches TMPDIR. Keep it in the traced run's private /tmp folder.
      [ -z "$pd" ] || wf=$pd/conveyor-slotwait.$BASHPID
      [ ! -e "$st" ] || rm -f "$st"; [ ! -e "$wf" ] || rm -f "$wf"; [ -z "$sl" ] || { exec > "$o/$i" 2>&1; slot_mine; }
      tf=$(mktemp "${TMPDIR:-/tmp}/conveyor-times.XXXXXXXX") || exit 1
      trap 'rm -f "$tf"' EXIT
      testhome "$pd/$i.home" || exit 1
      # A push keeps its outer timeout, but a file can start long after the batch sampled the load. The push's search
      # gives a case that ran out of time this factor again (pushsidelimits(), lib/pushrun.sh).
      if [ "${push_load_live:-}" = 1 ]; then
        CONVEYOR_LOAD_FACTOR=$(CONVEYOR_LOAD_FACTOR='' loadfactor) && echo "$CONVEYOR_LOAD_FACTOR" > "${l%/*}/factor/$i" || exit 1
      fi
      times > "$tf" || exit 1
      ts=${EPOCHREALTIME/,/.}
      CONVEYOR_TEST_SLOTWAIT=$wf CONVEYOR_TEST_STOP=$st CONVEYOR_TEST_FILE=$f CONVEYOR_TEST_N=$i CONVEYOR_TEST_RED=${red:+$red/$i.red} CONVEYOR_TEST_END=$([ "$s" = 0 ] || echo $((EPOCHSECONDS + s))) timeout --kill-after=10 0 bash -c "$fc"' "$CONVEYOR_TEST_FILE"' "conveyor-file-$i" < /dev/null & p=$!
      [ "$s" = 0 ] || { fe_clock "$p" "$s" "$wf" "$n" "$gf.$i" < /dev/null > /dev/null 2>&1 & c=$!; }; wait "$p"; x=$?
      te=${EPOCHREALTIME/,/.}
      times >> "$tf" || exit 1
      [ -z "$c" ] || kill "$c" 2>/dev/null; [ ! -e "$wf" ] || rm -f "$wf"
      if slot_grouplive "$p"; then
        ( closefds ${SLOT_FD:+"$SLOT_FD"} ${SLOT_CAPFD:+"$SLOT_CAPFD"}
          while slot_grouplive "$p"; do sleep 0.5; done ) < /dev/null > /dev/null 2>&1 &
      fi
      # Its end line, logged here at once: the run reads its exit only once it is free (fe_reap). Ended with the run
      # from now on, it exits with its own exit, so the output and the log both have the end line.
      trap '' TERM
      fe_finish >> "$l" || exit 1
      exit "$x" ) < /dev/null &
    job[$!]=$i
    [ -z "$sl" ] || slot_free
  done
  # sleep: a file that ended is asked for by itself (fe_reap), as `wait -n` before bash 5.3 misses one that ended first
  while [ ${#job[@]} -gt 0 ]; do fe_reap; [ -z "$ff" ] || fe_halt; [ ${#job[@]} = 0 ] || { sleep 0.2; } 2> /dev/null; done
  fe_end
}
# Prefer the runner's log, then its captured output. Append timing and result together across slots.
fe_finish() {
  local log logs=() timing end=ok
  for log in "${l%/*}"/*; do [ ! -f "$log" ] || logs+=("$log"); done
  [ -z "$sl" ] || logs+=("$o/$i")
  timing=$(LC_ALL=C FE_FILE="$f" awk -F '\t' -v a="$ts" -v b="$te" -v out="$o/$i" '
    function sec(x, m) { sub(/s$/, "", x); split(x, m, "m"); return m[1] * 60 + m[2] }
    # A whole-file retry overrides named cases, but never cases kept off.
    BEGIN { selected = index("\n" ENVIRON["CONVEYOR_TEST_CASES"], "\n" ENVIRON["FE_FILE"] "\t") }
    NR == FNR {
      gsub(/,/, ".")
      split($0, t, " ")
      n[NR] = sec(t[1]) + sec(t[2])
      next
    }
    FILENAME == ARGV[2] {
      if ($2 == ENVIRON["FE_FILE"]) {
        if ($1 == "off") partial = 1
        if ($1 == "fail" && $3 == "") whole = 1
        if ($1 == "fail" && $3 != "") selected = 1
      }
      next
    }
    $1 == "TESTRUN case" && $2 == ENVIRON["FE_FILE"] { partial = 1 }
    NF == 4 && index($0, "TESTRUN sec\t" ENVIRON["FE_FILE"] "\t") == 1 &&
      $3 ~ /^[0-9]+([.][0-9]+)?$/ && $4 ~ /^[0-9]+([.][0-9]+)?$/ {
      if (FILENAME != out) { logged = 1; exit }
      line = $0
    }
    END {
      if (logged) exit
      if (line) print line
      else if (!partial && (whole || !selected))
        printf "TESTRUN sec\t%s\t%.3f\t%.3f\n", ENVIRON["FE_FILE"], (b > a ? b-a : 0), (n[4] > n[2] ? n[4]-n[2] : 0)
    }' "$tf" "${CONVEYOR_TEST_RERUN:-/dev/null}" "${logs[@]}") || return 1
  if [ "$x" = 124 ] && [ "$n" != 0 ]; then end=timeout
  elif [ "$x" != 0 ]; then end=FAIL; fi
  printf '%s-- %s %s\n' "${timing:+$timing$'\n'}" "$end" "$f" || return 1
  # Bash prefixes its own diagnostics with $0. A missing function inside the test also exits 127.
  if [ "$x" = 126 ] || [ "$x" = 127 ]; then
    local output=${CONVEYOR_TEST_LOG%log}
    [ -z "$sl" ] || output=$o/$i
    if grep -q "^conveyor-file-$i:" "$output"; then
      printf 'TESTRUN cannotrun\t%s\t%s\n' "$f" "$x"
    elif [ "$?" != 1 ]; then return 1; fi
  fi
}
# fileeach()'s own parts, called by it alone (they read and set its variables), so filecmd() puts their text in its
# command too. File <n>'s begin, logged (and printed, when the run prints as it goes), and its time limit read (fn,
# fsec; n and s).
# Preserve the named tools and slot paths before HOME moves.
fe_traceenv() {
  local node
  he=$(fe_tracepath "$pd" "$PATH") \
    || { echo "conveyor: the test run's PATH folder ${pd:-in /tmp} cannot be made" >&2; [ -z "$pd" ] || rm -rf "$pd"; exit 1; }
  # shellcheck source=/dev/null
  [ -z "${CONVEYOR_TEST_SLOTS:-}" ] || sd=$(. "$CONVEYOR_TEST_SLOTS" && slot_pool > /dev/null 2>&1 && echo "$SLOT_DIR/shares") || sd=''
  if node=$(type -P node); then printf -v ce '%s CONVEYOR_DEPS_NODE=%q' "$ce" "$node"; fi
  printf -v he 'PATH=%q CONVEYOR_TEST_SHARES=%q%s' "$he" "$sd" "$ce"
  fc='export LD_PRELOAD="$CONVEYOR_DEPS_LIB" CONVEYOR_DEPS_ROOT="$PWD" CONVEYOR_DEPS_OUT="$CONVEYOR_DEPS_DIR/${CONVEYOR_TEST_FILE//\//:}" '$he'; unset CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB; '$fc
}
# The PATH of a traced run, printed: <link folder>, made here, then the folders of <PATH> under /usr, in their order,
# then the relative entries (an empty one: the current folder). The link folder holds a link to each program of the
# other absolute folders that a lookup of <PATH> finds there, not in an earlier folder: each name still finds the
# program it found. A program looked for and not found is then missed only in folders the tracer does not record. Exit
# 1 when the folder or a link cannot be made.
fe_tracepath() { # <link folder> <PATH>
  local d f u all us=() rel=() new
  IFS=: read -ra all <<<"$2:"
  mkdir -p "$1" || return 1
  for d in "${all[@]}"; do
    case $d in /usr | /usr/*) us+=("$d"); continue ;; /*) ;; *) rel+=("$d"); continue ;; esac
    new=()
    for f in "$d"/*; do
      [ -x "$f" ] && [ ! -d "$f" ] && [ ! -L "$1/${f##*/}" ] || continue
      for u in "${us[@]}"; do [ ! -x "$u/${f##*/}" ] || continue 2; done
      new+=("$f")
    done
    [ ${#new[@]} = 0 ] || ln -s -- "${new[@]}" "$1/" || return 1
  done
  all=("$1" "${us[@]}" "${rel[@]}")
  (IFS=:; printf '%s\n' "${all[*]}")
}
fe_begin() { # <n> <file>
  [ "$1" = 1 ] || for g in "${l%/*}"/*; do [ ! -f "$g" ] || [ "$g" = "$l" ] || echo "=@ $(($(wc -c < "$g"))) ${g##*/}"; done >> "$l"
  echo "== $2" >> "$l"; [ -n "$sl$pc" ] || echo "== $2"
  n=$(awk "$fl" "$2" 2>/dev/null); [ "${n:-0}" -gt 0 ] 2>/dev/null || n=0
  s=$n; [ "$n" = 0 ] || s=$(awk -v n="$n" -v f="${CONVEYOR_LOAD_FACTOR:-1}" "$ls")
  fn[$1]=$n; fsec[$1]=$s; fgf[$1]=''; rm -f "$gf.$1"
}
# Each file that ended and every file before it: printed, in order. A limit its clock grew (<gf>.<n>: fe_clock) is
# the one the line of a file that timed out names.
fe_shown() {
  local f x w
  while [ -n "${ex[nx]+x}" ]; do
    f=${fs[nx - 1]}; x=${ex[nx]}
    [ ! -s "$gf.$nx" ] || { read -r "fsec[nx]" "fgf[nx]" < "$gf.$nx"; } 2>/dev/null; rm -f "$gf.$nx"
    [ -z "$sl$pc" ] || [ "$x" = S ] || { echo "== $f"; cat "$o/$nx" 2>/dev/null; rm -f "$o/$nx" "$o/$nx.red"; }
    if [ "$x" = K ]; then :; elif [ "$x" = 0 ]; then echo "-- ok $f"
    elif [ "$x" = N ]; then echo "conveyor: $f did not finish, and is not run: the run stopped at its first failure"
    elif [ "$x" = S ]; then echo "conveyor: $f is not run: the run stopped at its first failure"
    elif [ "$x" = 124 ] && [ "${fn[nx]}" != 0 ]; then w=; [ "${fsec[nx]}" = "${fn[nx]}" ] || w="; the limit is its # timeout: line's ${fn[nx]} s times the load factor ${fgf[nx]:-$CONVEYOR_LOAD_FACTOR}"
        [ -z "${fgf[nx]}" ] || w+=", read as the file ran"
      echo "conveyor: $f timed out: it ran past its time limit, ${fsec[nx]} s, and it was stopped there$w"; to=124
    else echo "-- FAIL $f"; r=1; fi
    nx=$((nx + 1))
  done
}
# The run's end: a fast run's stop (fe_halt), every file printed, the run's folders gone, and its exit.
fe_end() {
  [ -z "$ff" ] || fe_halt
  fe_shown; [ -z "$pc" ] || rm -f "$o"/w*.in "$o"/w*.out "$o"/w*.wait "$o"/w*.red; [ -z "$sl$pc" ] || rmdir "$o" 2>/dev/null
  [ -z "$pd" ] || rm -rf "$pd" # the traced run's PATH folder (fe_tracepath)
  [ -z "$ff" ] || [ -n "$to" ] || r=1; exit "${to:-$r}" # a stopped run fails, though a marked file passed
}
# The seconds a file's runner of cases waited for test slots, and its runner for room in the temp space, in FE_W, read
# from <wait file> (the file's CONVEYOR_TEST_SLOTWAIT, written by the runner, conveyor/conveyor.test.sh, and by
# share_take, .conveyor/test-share.sh): `<seconds>`, or `<seconds> <epoch second>`
# while a wait that began at that second goes on, its seconds so far added. No such file is 0. False, FE_W 0, for any
# other shape, as the file is while the runner writes it (empty): the reader reads it again later.
fe_waited() { # <wait file>
  local a=''; FE_W=0
  [ -e "$1" ] || return 0
  { read -r FE_W a < "$1"; } 2>/dev/null
  [[ $FE_W =~ ^[0-9]{1,9}$ ]] && [[ $a =~ ^([0-9]{1,12})?$ ]] || { FE_W=0; return 1; }
  [ -z "$a" ] || [ "$EPOCHSECONDS" -le "$a" ] || FE_W=$((FE_W + EPOCHSECONDS - a))
}
# A file's clock (fileeach()'s file process): the file's limit, <seconds> from now, counts only the time its cases run,
# not the time its runner waits for a test slot (fe_waited: the owner, 2026-12-01). Past that, it sends ALRM to
# <timeout's pid> (timeout started with no limit of its own), its own timer's signal, so timeout ends the file as on
# its own limit: TERM to its group, KILL 10 s later, exit 124. It sleeps to the limit, reads the waits again and sleeps
# on for each second they grew; a wait file it cannot read it reads again a second later. It holds no descriptor of
# the run's (a slot) while it waits, and told to end (TERM), it ends its sleep too. At the limit, a limit the load
# grew (fe_grow: <n>, the file's # timeout: seconds) moves the end on, and is written to <grown file> for the line
# that says the file timed out (fe_shown).
fe_clock() { # <timeout's pid> <seconds> <wait file> <n> <grown file>
  local b=$EPOCHSECONDS z='' s=$2 g
  closefds
  trap '[ -z "$z" ] || kill "$z" 2>/dev/null; exit 0' TERM
  while :; do
    if ! fe_waited "$3"; then sleep 1 & z=$!; wait "$z"; z=''; continue; fi
    if [ "$EPOCHSECONDS" -ge $((b + s + FE_W)) ]; then
      g=$(fe_grow "$4" "$s") || { kill -ALRM "$1" 2>/dev/null; return 0; }
      s=${g%% *}; printf '%s\n' "$g" > "$5" 2>/dev/null; continue
    fi
    sleep $((b + s + FE_W - EPOCHSECONDS)) & z=$!; wait "$z"; z=''
  done
}
# A file's time limit, grown by the load the machine has when the file reaches it: with CONVEYOR_LOAD_LIVE=1 (the
# run's caller read its factor from the machine: loadlive(), lib/loadfactor.sh), <n> (the file's # timeout: seconds)
# times the load factor read now (loadfactor(), at most 3: LOADSCALE), printed with that factor, when it is longer than
# <seconds>, the limit so far. False when it is not longer, or in a run inside a test case, whose factor stays fixed:
# the file is then stopped. Bug (#3145): the factor was read once, as the run began, so a file that a machine that got
# busier as it ran slowed 4 times was stopped, and passed when run again.
fe_grow() { # <n> <seconds>
  local f g
  [ "${CONVEYOR_LOAD_LIVE:-}" = 1 ] && f=$(CONVEYOR_LOAD_FACTOR='' loadfactor) && g=$(awk -v n="$1" -v f="$f" "$ls") \
    && [ "$g" -gt "$2" ] 2>/dev/null || return 1
  printf '%s %s\n' "$g" "$f"
}

# The run of fileeach()'s files through the pool command (pc: CONVEYOR_TEST_POOLCMD, the pack's test.poolCommand),
# called by fileeach() alone: it reads and sets fileeach()'s own variables. A worker is one process of that command,
# started with `bash -c` in a process group of its own (timeout's, with no limit of its own), that reads a file's
# path a line on its stdin and prints, for each, `== <file>`, the file's output, a `TESTRUN sec` line and
# `-- ok <file>` or `-- FAIL <file>` on its stdout. A file goes to a worker that has none; with none free, a new worker
# starts, on a slot of its own (slot_take, as a file takes one in fileeach() side, its wait ended as a worker comes
# free: fp_idle), up to CONVEYOR_TEST_POOLMAX workers when set. With no slots one worker runs them all. The worker's
# output (<log>.out/w<k>.out) is cut at each end line: the lines since the one before, but the worker's own
# `== <file>`, are the file's output (<log>.out/<n>), which fe_shown prints as it prints a file run alone, and its end
# line goes to <log>, after the file's `TESTRUN sec` line (fp_done). A file past its time limit (fe_begin) is logged `-- timeout <file>` as a file run alone is, and
# its worker alone is ended, its group with it; a worker that ends before a file's end line fails that file, its
# output says so. Either worker is gone, so the next file starts a new one. Once every file has ended, or the run
# stops at its first failure (fe_halt ends each busy worker but one whose file made its failed mark), each idle worker
# is ended: its input closes, and one that still runs 30 s later is stopped (fp_drop). Its files keep their results.
fe_pool() {
  local k q e i=0 nw=0 max=${CONVEYOR_TEST_POOLMAX:-0}
  trap '' PIPE # a write to a worker that just ended fails, and the next read sees it ended
  # Worker <k>'s output of its file, up to its end line (line <b>; else all of it), but its `== <file>`: the file's own.
  fp_cut() { # <k> [b]
    local w=$1 j=${wi[$1]} b=${2:-}
    [ -n "$b" ] || b=$(awk 'END { print NR + 1 }' "$o/w$w.out")
    awk -v a="${wl[$w]}" -v b="$b" -v f="${fs[j - 1]}" 'NR > a && NR < b && $0 != "== " f' "$o/w$w.out" > "$o/$j"
  }
  # Worker <k>'s file ended, its exit <x>: 0 or 1 by its end line (on line <b>), 124 past its limit, D its worker ended.
  # Each `TESTRUN sec` line of the file's output that names this file goes to <log> before its end line, as the
  # worker printed it: the worker prints it on its stdout, and timed() (lib/testlist.sh) reads times from the logs.
  fp_done() { # <k> <x> <b>: the line fp_end gave
    local w=$1 x=$2 j=${wi[$1]} b=$3
    fp_cut "$w" "$b"
    awk -v f="${fs[j - 1]}" 'index($0, "TESTRUN sec\t" f "\t") == 1' "$o/$j" >> "$l"
    [ "$x" != D ] || { echo "conveyor: the pool worker ended while it ran ${fs[j - 1]}, so the file failed"; x=1; } >> "$o/$j"
    case $x in 0) echo "-- ok ${fs[j - 1]}" ;; 124) echo "-- timeout ${fs[j - 1]}" ;; *) echo "-- FAIL ${fs[j - 1]}" ;; esac >> "$l"
    wl[$w]=$b; wi[$w]=''; unset "job[${wp[$w]}]"; ex[j]=$x
    [ -z "$fast" ] || [ "$x" = 0 ] || ff=1
  }
  # Worker <k>'s end line of its file, as `<line> <exit 0|1>`; while it has none, `<line>` alone, the line after the
  # last one this read saw: a file ended with no end line (past its limit, its worker gone) is cut there, so a line
  # the worker writes after this read is never the file's (an end line then would print a pass the log has not).
  fp_end() { # <k>
    awk -v a="${wl[$1]}" -v f="${fs[wi[$1] - 1]}" 'NR > a && ($0 == "-- ok " f || $0 == "-- FAIL " f) { print NR, ($2 == "ok" ? 0 : 1); e = 1; exit } END { if (!e) print NR + 1 }' "$o/w$1.out"
  }
  # Worker <k>, its file not yet ended, was ended by the run (fe_ended): an end line it wrote after the run's last read
  # of it (fp_read) ends the file as that read would have (fp_done: logged, its exit), and is true; else the
  # worker's output so far is the file's (fp_cut).
  fp_stopped() { # <k>
    local e; e=$(fp_end "$1")
    [ "${e#* }" != "$e" ] || { fp_cut "$1"; return 1; }
    fp_done "$1" "${e#* }" "${e% *}"
  }
  # Worker <k> is told to end: TERM, and the end of its input. The Rust coreutils' timeout (Ubuntu 26.04) ignores a TERM
  # when it has no limit of its own, and its worker then ends at the end of its input alone. Bug (#4824): the run waited
  # for the worker with that input still open, so neither ended.
  fp_close() { kill -TERM "${wp[$1]}" 2>/dev/null; eval "exec ${wd[$1]}>&-"; } # <k>
  # Worker <k> is waited for and forgotten. One told to end (fp_close) at <microseconds>, read from $EPOCHREALTIME, that
  # still runs 30 s later is stopped, its group with it: whole seconds would stop it up to a second early.
  fp_drop() { # <k> [microseconds]
    local p=${wp[$1]}
    if [ -n "${2:-}" ]; then
      while kill -0 "$p" 2>/dev/null && [ "${EPOCHREALTIME//[!0-9]/}" -lt $(($2 + 30000000)) ]; do { sleep 0.2; } 2> /dev/null; done # sleep: a wait for a process has no time limit
      if kill -0 "$p" 2>/dev/null; then
        echo "conveyor: a pool worker still ran 30 s after its input closed, so it was stopped; the files that ended keep their results"
        kill -KILL -- "-$p" 2>/dev/null || kill -KILL "$p" 2>/dev/null
      fi
    fi
    wait "$p" 2>/dev/null; eval "exec ${wd[$1]}>&-"
    unset "wp[$1]" "wi[$1]" "wt[$1]" "wl[$1]" "wd[$1]"
  }
  # Each busy worker's file that ended, ran past its limit or lost its worker, then printed (fe_shown); an idle
  # worker that ended is forgotten.
  fp_read() {
    local w
    for w in "${!wp[@]}"; do fp_one "$w"; done
    fe_shown
  }
  # Worker <k>, as fp_read reads it. A failed mark it made (CONVEYOR_TEST_RED, <log>.out/w<k>.red) becomes its file's
  # (<n>.red), which fe_halt keeps running as it keeps a file run alone, and fails a fast run (ff); its input is closed,
  # so it is sent no next file and ends after this one.
  fp_one() { # <k>
    local w=$1 e up g j
    [ -n "${wi[$w]}" ] || { kill -0 "${wp[$w]}" 2>/dev/null || fp_drop "$w"; return 0; }
    [ -z "$red" ] || [ ! -e "$red/w$w.red" ] || { mv -f "$red/w$w.red" "$red/${wi[$w]}.red"; eval "exec ${wd[$w]}>&-"; ff=1; }
    # Asked before the read: a worker gone by then wrote all it will, so the read sees its end line if it wrote one.
    up=1; kill -0 "${wp[$w]}" 2>/dev/null || up=''
    e=$(fp_end "$w")
    if [ "${e#* }" != "$e" ]; then fp_done "$w" "${e#* }" "${e% *}"
    elif [ -z "$up" ]; then fp_done "$w" D "$e"; fp_drop "$w"
    elif [ "${wt[$w]}" != 0 ] && fe_waited "$o/w$w.wait" && [ "$EPOCHSECONDS" -ge $((wt[$w] + FE_W)) ]; then
      # At its limit: a limit the load grew (fe_grow, as fe_clock grows a file's run alone) moves its end on.
      j=${wi[$w]}
      if g=$(fe_grow "${fn[j]}" "${fsec[j]}"); then wt[$w]=$((wt[$w] + ${g%% *} - fsec[j])); fsec[j]=${g%% *}; fgf[j]=${g#* }
      else fp_done "$w" 124 "$e"; fp_close "$w"; fp_drop "$w" "${EPOCHREALTIME//[!0-9]/}"; fi
    fi
  }
  # True once a worker is free, or a fast run has failed (fe_red's part for slot_take, SLOT_STOP).
  fp_idle() { local w; fp_read; [ -z "$ff" ] || return 0; for w in "${!wp[@]}"; do [ -n "${wi[$w]}" ] || return 0; done; return 1; }
  # A new worker, k: on the slot the run holds now (slot_mine), its stdin a FIFO the run writes to; no other
  # worker's FIFO is open in it, so each worker sees the end of its own.
  fp_spawn() {
    local d
    nw=$((nw + 1)); k=$nw; mkfifo "$o/w$k.in" || { echo "conveyor: the pool worker's input $o/w$k.in could not be made" >&2; exit 1; }
    # trap - PIPE: the worker and its tests get SIGPIPE as any process does, not the run's own ignore of it.
    ( trap - PIPE; for d in "${wd[@]}"; do eval "exec $d>&-"; done; [ -z "$sl" ] || slot_mine || exit 1
      export CONVEYOR_TEST_SLOTWAIT=$o/w$k.wait CONVEYOR_TEST_RED=${red:+$red/w$k.red}
      exec timeout --kill-after=10 0 bash -c "$pc" ) < "$o/w$k.in" > "$o/w$k.out" 2>&1 &
    wp[$k]=$!; exec {d}> "$o/w$k.in"; wd[$k]=$d; wl[$k]=0; wi[$k]=''
  }
  while :; do
    fp_read; [ -z "$ff" ] || break
    if [ "$i" -ge ${#fs[@]} ]; then [ ${#job[@]} != 0 ] || break; { sleep 0.2; } 2> /dev/null; continue; fi # sleep: a worker's end line is read as it comes
    k=''; for q in "${!wp[@]}"; do [ -n "${wi[$q]}" ] || { k=$q; break; }; done
    if [ -z "$k" ]; then
      if { [ "$max" = 0 ] || [ ${#wp[@]} -lt "$max" ]; } && { [ -n "$sl" ] || [ ${#wp[@]} = 0 ]; }; then
        if [ -z "$sl" ]; then fp_spawn
        elif SLOT_STOP=fp_idle slot_take; then fp_spawn; slot_free
        elif [ "$?" = 2 ]; then r=1; i=${#fs[@]}; continue
        else continue; fi # a worker came free, or the run failed, while it waited for a slot
      else { sleep 0.2; } 2> /dev/null; continue; fi # sleep: as above, while each worker it may have is busy
    fi
    i=$((i + 1)); fe_begin "$i" "${fs[i - 1]}"
    e=${fs[i - 1]}; wi[$k]=$i; wt[$k]=0; [ ! -e "$o/w$k.wait" ] || rm -f "$o/w$k.wait"; [ "${fsec[i]}" = 0 ] || wt[$k]=$((EPOCHSECONDS + fsec[i])); job[${wp[$k]}]=$i
    printf '%s\n' "$e" 1>&"${wd[$k]}" 2> /dev/null
  done
  for q in "${!wp[@]}"; do [ -n "${wi[$q]}" ] || fp_close "$q"; done; e=${EPOCHREALTIME//[!0-9]/} # all told first: one 30 s for all
  for q in "${!wp[@]}"; do [ -n "${wi[$q]}" ] || fp_drop "$q" "$e"; done
}

# The pool workers <pid>... whose file made its failed mark, kept running by fe_halt (called by it alone: it reads and
# sets fileeach()'s and fe_pool's variables): each read as fp_read reads it (fp_one), to its file's end line, its time
# limit or its worker's end. Its worker is sent no next file, so a wait for its process would wait for no end.
fe_kept() { # <pid>...
  local q w
  for q in "$@"; do
    for w in "${!wp[@]}"; do
      [ "${wp[$w]}" = "$q" ] || continue
      while [ -n "${job[$q]+x}" ]; do fp_one "$w"; [ -z "${job[$q]+x}" ] || { sleep 0.2; } 2> /dev/null; done # sleep: an end line is read as it comes
    done
  done
}
