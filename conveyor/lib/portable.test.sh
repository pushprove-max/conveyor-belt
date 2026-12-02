#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The portability helpers (portable.sh, plan section 4), on this host and on a macOS stood in for by stubs on PATH.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
# The helpers and this file's touch -d are GNU calls: on macOS they run Homebrew's, as the engine's do.
. "$SRC/portable.sh"; p_tools
. "$SRC/../tests/wait.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
p() { bash -c '. "$0/portable.sh" && "$@"' "$SRC" "$@"; } # <helper> [args]: one helper, in a fresh bash

# Bug: an older bash runs on and fails later on `wait -n -p` (5.1), or a new enough one is refused.
t_bash() {
  out=$(p require_bash 99.0 2>&1) && fail "bash 99.0 was not refused"
  grep -q "needs bash 99.0 or newer" <<<"$out" || fail "the refusal does not say what it needs: $out"
  out=$(p require_bash "${BASH_VERSINFO[0]}.$((BASH_VERSINFO[1] + 1))" 2>&1) && fail "a newer minor of this major was not refused"
  p require_bash "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}" || fail "this bash's own version was refused"
  p require_bash 4.4 || fail "an older major was refused"
  # Bug caught (#110): `/usr/bin/env bash` found macOS's /bin/bash 3.2 ahead of the bash setup installed, and the engine
  # stopped. A bash too old runs the script again in the bash first on PATH, with its arguments; when that bash is this
  # one, it is refused as before, not run again.
  mkdir -p "$T/newbash" && printf '#!/bin/sh\necho "again: $*"\n' > "$T/newbash/bash" && chmod +x "$T/newbash/bash"
  out=$(PATH=$T/newbash:$PATH "$BASH" -c '. "$0/portable.sh" && "$@"' "$SRC" p_bash 99.0 /x/conveyor.sh doctor 'a b' 2>&1); [ "$out" = 'again: /x/conveyor.sh doctor a b' ] || fail "an old bash did not run the script in PATH's bash: $out"
  out=$(PATH=$(dirname "$BASH"):$PATH p p_bash 99.0 /x/conveyor.sh 2>&1) && fail "p_bash ran on with this bash first on PATH: $out"
  grep -q "needs bash 99.0 or newer" <<<"$out" || fail "p_bash with this bash first on PATH did not refuse it: $out"
}

# Bug: on macOS the BSD tools answer GNU calls wrongly (or not at all), or a missing GNU tool or flock goes unsaid.
t_darwin() {
  B=$T/darwin; mkdir -p "$B/bin" "$B/os"
  printf '#!/bin/sh\necho Darwin\n' > "$B/os/uname"
  for t in timeout date stat find sed grep flock; do printf '#!/bin/sh\necho gnu-%s\n' "$t" > "$B/os/$t"; done
  chmod +x "$B/os"/*
  for g in coreutils:timeout coreutils:date coreutils:stat findutils:find gnu-sed:sed grep:grep; do
    mkdir -p "$B/opt/${g%%:*}/libexec/gnubin"; printf '#!/bin/sh\necho brew-%s\n' "${g#*:}" > "$B/opt/${g%%:*}/libexec/gnubin/${g#*:}"
  done
  printf '#!/bin/sh\n' > "$B/bin/gtimeout"; chmod +x "$B/bin/gtimeout" "$B"/opt/*/libexec/gnubin/*
  # Bug caught (#110): Apple's jq 1.7.1 in /usr/bin, ahead of Homebrew's bin on PATH, ran in place of Homebrew's jq 1.8,
  # and the engine's code failed. Here the system's folder is first: Homebrew's jq is the one run.
  printf '#!/bin/sh\necho apple-jq\n' > "$B/os/jq"; printf '#!/bin/sh\necho brew-jq\n' > "$B/bin/jq"; chmod +x "$B/os/jq" "$B/bin/jq"
  out=$(PATH=$B/os:$B/bin:$PATH bash -c '. "$0/portable.sh" && p_tools && for t in timeout date stat find sed grep jq; do "$t"; done' "$SRC" 2>&1) \
    || fail "p_tools refused a complete Homebrew: $out"
  [ "$(tr '\n' ' ' <<<"$out")" = "brew-timeout brew-date brew-stat brew-find brew-sed brew-grep brew-jq " ] || fail "a call did not reach Homebrew's tool: $out"
  # This host's own flock is not on that PATH: only what p_tools runs besides the stubs.
  rm "$B/opt/gnu-sed/libexec/gnubin/sed" "$B/os/flock"; ln -s "$(command -v dirname)" "$B/os/dirname"
  out=$(PATH=$B/bin:$B/os "$BASH" -c '. "$0/portable.sh" && p_tools && echo went on' "$SRC" 2>&1) && fail "a missing gsed and flock were not refused: $out"
  grep -q 'missing: gsed flock' <<<"$out" || fail "the refusal does not name what is missing: $out"
}

# Bug: a host reading comes back in another shape than the sample expects, or a process is known by its pid alone.
t_host() {
  [[ $(p p_load) =~ ^[0-9]+(\.[0-9]+)?$ ]] || fail "load: $(p p_load)"
  read -r u t <<<"$(p p_mem)"; [[ $u =~ ^[0-9]+$ && $t =~ ^[0-9]+$ ]] && [ "$u" -le "$t" ] || fail "memory: $(p p_mem)"
  printf abc > "$T/f"; touch -d @1700000000 "$T/f"
  [ "$(p p_stat "$T/f" "$T/none")" = "3 1700000000" ] || fail "stat: $(p p_stat "$T/f" "$T/none")"
  # The state store's answers are kept while this key is unchanged (stdb, records.sh): a file written again to the same
  # size and the same mtime gives another key, and a file not there gives none.
  k=$(p p_filekey "$T/f") && [ -n "$k" ] || fail "no key of a file: $k"
  printf xyz > "$T/f"; touch -d @1700000000 "$T/f"
  [ "$(p p_filekey "$T/f")" != "$k" ] || fail "a file written again to the same size and mtime kept its key: $k"
  ! p p_filekey "$T/none" >/dev/null || fail "a file not there has a key"
  # A screenshot is kept only when newer than the change (keepshots, push.sh): a file written later in the same second
  # has the larger nanosecond mtime.
  touch -d @1700000000.25 "$T/f"; touch -d @1700000000.75 "$T/g"
  [ "$(p p_mtimens "$T/f" "$T/none" "$T/g")" = $'1700000000250000000\n1700000000750000000' ] || fail "mtimens: $(p p_mtimens "$T/f" "$T/none" "$T/g")"
  # In a locale with a decimal comma stat wrote "1700000000,250000000", not a number, and every screenshot was left out.
  l=$(locale -a 2>/dev/null | grep -iE '^(de_DE|en_DK|fr_FR|nl_NL)\.utf-?8$' | head -1)
  [ -z "$l" ] || [ "$(LC_ALL=$l p p_mtimens "$T/f")" = 1700000000250000000 ] || fail "mtimens in $l: $(LC_ALL=$l p p_mtimens "$T/f")"
  [ "$(TZ=UTC p p_date 2026-11-10 +%s)" = 1794268800 ] || fail "date: $(TZ=UTC p p_date 2026-11-10 +%s)"
  # The snapshot reads its three days, each with its midnight, from one p_dates: a line each, in order.
  k=$(printf '%s\n' 2026-11-10 '2026-11-10 6 days ago' | TZ=UTC p p_dates '+%F %s' | paste -sd ' ' -)
  [ "$k" = "2026-11-10 1794268800 2026-11-04 1793750400" ] || fail "dates: $k"
  p p_newer "$T/f" 60 && fail "a file changed long ago is new"
  touch "$T/f"; p p_newer "$T/f" 60 || fail "a file changed now is not new"
  sleep 30 & k=$!; s=$(p p_started $k) # sleep: a stand-in for a running process
  [ -n "$s" ] && p p_alive $k "$s" || fail "a running process with its start time is not alive: $s"
  p p_alive $k "Thu Jan  1 00:00:00 1970" && fail "a pid with another start time is alive"
  p p_alive $k "" && fail "a pid with no start time is alive"
  # A CPU reading below the kept one (a process under it ended) is no use, and is kept in its place: else a session
  # that once ran a busy command had to use as much again before watch() dated a use (issue 1524).
  s2=$(p p_cpurose $k 5) && fail "p_cpurose $k 5: a reading below the kept one is a use"
  [ "$s2" = 0 ] || fail "p_cpurose $k 5: the reading of a sleep that used no CPU is not kept in place of 5: $s2"
  # A process is found with its parent and command line, the folder it runs in and what its environment held: doctor
  # tells a loop of another project, and of another host file, by them.
  grep -qx " *$k  *$BASHPID  *[a-z/]* 30" <<<"$(p p_procs)" || fail "the process list does not hold the process: $(p p_procs | grep " $k ")"
  ( cd "$T" && P_T='a b' exec sleep 30 ) & e=$! # sleep: a stand-in for a running process, in a folder and with a variable of its own
  wait_until '[ "$(p p_cwd $e)" -ef "$T" ]' || fail "the folder a process runs in: $(p p_cwd $e)"
  # Every process with its folder: retry finds what a gone card left running in its folders by it (leftin(), lib/run.sh).
  grep -qx "$e"$'\t'"$(cd "$T" && pwd -P)" <<<"$(p p_cwds)" || fail "the list of every process's folder does not hold $e in $T: $(p p_cwds | grep "^$e"$'\t')"
  [ "$(p p_env $e P_T)" = 'a b' ] || fail "a variable of a process: $(p p_env $e P_T)"
  s2=$(p p_env $e P_NONE) && [ -z "$s2" ] || fail "a variable a process does not have: $s2"
  # Its arguments come apart where the system keeps them so (Linux), a space inside one kept: doctor tells a loop from
  # a process that only has the engine's path among its arguments by them.
  c='sleep 30 & echo $!; wait'; bash -c "$c" 'a b' c > "$T/argv" & s2=$! # sleep: keeps the bash, whose arguments are read, running
  wait_until '[ -s "$T/argv" ]' || fail "the process with arguments did not start"
  [ "$(uname -s)" = Darwin ] || [ "$(p p_argv $s2 | tr '\0' '\n')" = $'bash\n-c\n'"$c"$'\na b\nc' ] || fail "the arguments of a process: $(p p_argv $s2 | tr '\0' '|')"
  kill "$(cat "$T/argv")" $s2; wait $s2 2>/dev/null
  kill $e; wait $e 2>/dev/null; p p_env $e P_T >/dev/null && fail "an ended process has an environment"
  kill $k; wait $k 2>/dev/null; p p_alive $k "$s" && fail "an ended process is alive"
  s2=$(p p_cpurose $k 5) && fail "p_cpurose $k 5: an ended process used CPU"
  [ "$s2" = 5 ] || fail "p_cpurose $k 5: an ended process did not keep the kept reading: $s2"
  # A process whose parent never reaps it stays a zombie, with its start time: it is not alive.
  bash -c 'sleep 0.2 & echo $!; exec sleep 30' > "$T/z" & k=$! # sleep: a child that ends, and a parent that goes on without reaping it
  wait_until '[ "$(ps -o stat= -p "$(cat "$T/z")" | tr -d " ")" = Z ]' || fail "no zombie: $(ps -o stat= -p "$(cat "$T/z")")"
  z=$(cat "$T/z")
  s=$(p p_started "$z"); [ -n "$s" ] || fail "a zombie has no start time"
  p p_alive "$z" "$s" && fail "a zombie is alive"
  kill $k; wait $k 2>/dev/null
  :
}

# Issue 2585: the CPU use of the whole tree under a card's own process (watch()'s treeCpuAt) counts the processes under
# the watching shell it skips, but neither that shell's own use nor a process stopped by a signal: a stopped program
# runs no more, so a card held so is not read as working. Without the skip argument the reading is as it was.
t_cputree() {
  local r b k
  bash -c 'bash -c "while :; do :; done" & echo $! > "$0/busy"; wait' "$T" & r=$! # the root, and under it a program that uses CPU until killed below
  # ps's time on macOS has hundredths (0:00.50): they are cut, so the wait holds for a whole second there too.
  wait_until '[ -s "$T/busy" ] && [ "$(LC_ALL=C ps -o time= -p "$(cat "$T/busy")" | sed "s/\..*//" | tr -d " :0")" != "" ]' || fail "the busy program did not use a second of CPU"
  b=$(cat "$T/busy")
  k=$(p p_cpurose "$r" 0 "$r") || { kill "$b" "$r"; fail "p_cpurose $r 0 $r: the use of a running program under the root is not counted: $k"; }
  kill -STOP "$b"; wait_until '[[ $(ps -o stat= -p '"$b"') =~ ^[[:space:]]*T ]]' || { kill -9 "$b" "$r"; fail "the busy program did not stop"; }
  k=$(p p_cpurose "$r" 0 "$r") && { kill -9 "$b" "$r"; fail "p_cpurose $r 0 $r: a program stopped by a signal is counted: $k"; }
  p p_cpurose "$r" 0 >/dev/null || { kill -9 "$b" "$r"; fail "p_cpurose $r 0: with no skip argument, the stopped program is no longer counted"; }
  kill -CONT "$b"
  k=$(p p_cpurose "$r" 0 "$b") && { kill "$b" "$r"; fail "p_cpurose $r 0 $b: the skipped process's own use is counted: $k"; }
  kill "$b" "$r"; wait "$r" 2>/dev/null || : # the root's status is the kill's
}

ALL="bash darwin host cputree"
SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }
for CASE in $SEL; do case " $ALL " in *" $CASE "*) ;; *) echo "unknown case $CASE" >&2; exit 2 ;; esac; done
for CASE in $SEL; do ( "t_$CASE" ) || exit 1; echo "ok $CASE"; done
