#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the test slots' Zygotes (tests/zygote.sh, started by tests/lib.sh zyg_up, through the builtins
# zygote_serve and zygote_call of tools/sh-accel/conveyor_builtins.c): which calls of a case run in a fork of its
# slot's Zygote, and that nothing one call or case sets is there for the next. They run on Linux with gcc, where the
# builtins build, and with test.shellAccel on in the checkout's pack; elsewhere they pass with no check.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# Whether the case's slot should have a Zygote: on a host that builds the builtins, with test.shellAccel on. A case
# whose slot should have one and has none fails, naming the Zygotes' logs.
zyg_case() {
  shaccel_host && [ "$(bash "$SRC/lib/pack.sh" get test.shellAccel "$SRC/../.conveyor/project.json" 2>/dev/null)" = true ] || return 1
  [ -n "${CONVEYOR_ZYGOTE:-}" ] && [ -S "$CONVEYOR_ZYGOTE" ] \
    || fail "test.shellAccel is on and this host builds the builtins, but the case's slot has no Zygote: $(tail -n 5 "$T"/zyg/*.log 2>/dev/null)"
}

# Bugs caught: `loop control` or fx_in still starts a `bash conveyor.sh` (or runs in a subshell of the case) where the
# case's slot has a Zygote, so each call pays a whole engine start; a call in the Zygote answers other than the real
# engine does; fx_in's fork has not the case's $$, as the subshell it stands in for has; a call in the Zygote asks the
# slot's state daemon where the case hooks python3, so the hook never sees the engine's state.py calls (the snapshot
# cases that hold a build at its `since` question); or the Zygote takes a call it must not: `loop doctor`, or any call
# of a case with a host file of its own, which must start the real engine.
t_zygoteloop() {
  zyg_case || return 0
  local d=$T/$CASE b=$T/$CASE/bin log=$T/$CASE/bash.log zp out real pp
  setup '[]'
  # A bash first on PATH that notes each start (its arguments) and runs the real one.
  mkdir -p "$b" && printf '#!%s\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$(type -P bash)" "$log" "$(type -P bash)" > "$b/bash" \
    && chmod +x "$b/bash" && : > "$log" || fail "the bash that notes its starts could not be made"
  PATH=$b:$PATH
  read -r zp < "$CONVEYOR_ZYGOTE.pid" || fail "the Zygote's pid file $CONVEYOR_ZYGOTE.pid could not be read"
  # A BASH_ENV that notes the parent of the shell that runs the engine (each bash sources it, and a Zygote call as a
  # new bash would), then hands BASH_ENV back to the builtins' loader: the first line is the engine's own shell.
  printf 'read -r _ _ _ pp _ < /proc/$BASHPID/stat; echo "$pp" >> %q\nexport BASH_ENV=%q\n. "$BASH_ENV"\n' "$d/env.log" "$BASH_ENV" > "$d/env"
  out=$(export BASH_ENV=$d/env; loop control 2>&1) || fail "loop control in the Zygote failed: $out"
  ! grep -q "conveyor\.sh control" "$log" || fail "loop control started bash conveyor.sh where the case's slot has a Zygote: $(cat "$log")"
  { read -r pp < "$d/env.log"; } 2> /dev/null; [ "${pp:-}" = "$zp" ] \
    || fail "loop control did not run in a fork of the Zygote $zp: the engine's shell had the parent ${pp:-none} ($(cat "$d/env.log" 2>/dev/null))"
  real=$(CONVEYOR_ZYGOTE='' loop control 2>&1) || fail "loop control on the real engine failed: $real"
  [ "$out" = "$real" ] || fail "loop control in the Zygote printed $out, not what the real engine prints: $real"
  fx_in 'read -r _ _ _ pp _ < /proc/$BASHPID/stat; echo "pp=$pp pid=$$ stdb=${CONVEYOR_STDB_SOCK-}"'
  [ "$RC" = 0 ] && [ "$(cat "$d/run.out")" = "pp=$zp pid=$$ stdb=$CONVEYOR_ZYGOTE.stdb" ] \
    || fail "fx_in 'echo its parent, \$\$ and the state daemon' did not run in a fork of the Zygote $zp with the case's \$\$ $$ and the slot's daemon (exit $RC): $(cat "$d/run.out")"
  # Bug caught (#2186): fx_in's fork lost the case's BASH_ENV (zyg_fx took it for one of bash's own variables) but kept
  # the slot's daemon socket, so a bash it started (`loop shut`, which no Zygote runs) had no stdb_rpc builtin and each
  # state call of that engine failed: picktrialrules (modelpick.test.sh) found no blocked line.
  fx_in 'bash -c "type -t stdb_rpc"'
  [ "$RC" = 0 ] && [ "$(cat "$d/run.out")" = builtin ] \
    || fail "fx_in 'bash -c \"type -t stdb_rpc\"', the case's BASH_ENV $BASH_ENV, found no stdb_rpc builtin in the bash it started, which asks the slot's daemon through it (exit $RC): $(cat "$d/run.out")"
  # A python3 hook, as the snapshot cases have: each state.py call goes through it, in fx_in and in loop alike.
  eval "python3() { printf '%s\n' \"\$*\" >> $(printf %q "$d/py.log"); command python3 \"\$@\"; }"; export -f python3
  # One card record: with none, stdb answers the records' lines as none and asks nothing.
  landed 4 >> "$ST/cards.jsonl" || fail "the card record could not be written"
  fx_in 'stdb ask lines cards > /dev/null'
  grep -q 'pylib\.state .* ask lines cards' "$d/py.log" 2>/dev/null \
    || fail "fx_in 'stdb ask lines cards', with python3 hooked, asked the slot's state daemon, not the hook (exit $RC): $(cat "$d/run.out")"
  : > "$d/py.log"; out=$(loop cards 2>&1) || fail "loop cards, with python3 hooked, failed: $out"
  grep -q 'pylib\.state .* ask ' "$d/py.log" || fail "loop cards, with python3 hooked, asked the slot's state daemon, not the hook: $out"
  unset -f python3
  : > "$log"
  loop doctor > /dev/null 2>&1
  grep -qx "$SRC/conveyor\.sh doctor" "$log" || fail "loop doctor did not start the real bash conveyor.sh: $(cat "$log")"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the case's host file could not be written"
  : > "$log"
  loop control > /dev/null 2>&1
  grep -qx "$SRC/conveyor\.sh control" "$log" || fail "loop control, with a host file of the case's own, did not start the real bash conveyor.sh: $(cat "$log")"
  fx_in 'read -r _ _ _ pp _ < /proc/$BASHPID/stat; echo "pp=$pp"'
  [ "$(cat "$T/$CASE/run.out")" = "pp=$BASHPID" ] \
    || fail "fx_in, with a host file of the case's own, did not run in a subshell of the case $BASHPID: $(cat "$T/$CASE/run.out")"
}

# The file of a Zygote call that leaves a process in a session of its own (so no process group of the case holds it),
# writes its pid to <file> and returns once that process runs: the call waits on a FIFO the process writes, not a poll.
zyg_leave() { # <call's file> <file>
  printf 'PATH=%q\n%s\n' "$PATH" "mkfifo '$1.up' && exec {u}<> '$1.up' || exit 1
setsid sh -c 'echo \$\$ > \"\$1\"; exec tail -f /dev/null' _ '$1.up' > /dev/null 2>&1 < /dev/null &
read -r -t 30 -u \$u zl && echo \"\$zl\" > '$2'" > "$1"
}

# Bugs caught: what one case's call in its slot's Zygote sets (a variable, an exported one, a function, an option, a
# trap, the folder, the umask) is there in the next case's call on the same slot, as it would be if the Zygote ran its
# calls in itself and not in forks; a process a case's call left outlives that case and is there when the next case on
# the slot starts, as the case's keeper does not end it (its end call, case_keep); the end call ends the slot's state
# daemon, which the next case asks; or a call whose caller is told to end (TERM) runs on.
# The two cases run as the runner runs them, one after the other in this worker (run_case), so on this case's slot and
# its Zygote: only the real keeper between them shows what one case leaves the next.
t_zygoteleak() {
  zyg_case || return 0
  local d=$T/$CASE zp before p rc f left
  mkdir -p "$d" || fail "the case's folder could not be made"
  read -r zp < "$CONVEYOR_ZYGOTE.pid" || fail "the Zygote's pid file $CONVEYOR_ZYGOTE.pid could not be read"
  # The calls' files: one that reads what a fork starts with, and one that changes it all and leaves a process. A
  # fork starts with no variable exported: each file names the programs' folders itself.
  { printf 'PATH=%q\n' "$PATH"; printf '%s\n' 'read -r _ _ _ pp _ < /proc/$BASHPID/stat' \
    'echo "pp=$pp v=${zleak-}${ZLEAKX-} f=$(declare -F zleakf) $(shopt -po noglob) trap=$(trap -p USR1) umask=$(umask) pwd=$(pwd -P)"'; } > "$d/look"
  zyg_leave "$d/leave" "$d/left"
  { printf 'zleak=1; export ZLEAKX=1; zleakf() { :; }; set -o noglob; trap "echo trapped" USR1; umask 077; cd /\n'; cat "$d/leave"; } > "$d/change"
  t_zyg_one() {
    local d=$T/zygoteleak left
    zygote_call "$CONVEYOR_ZYGOTE" "$d/look" > "$d/before" 2>&1 || fail "the first look in the Zygote failed: $(cat "$d/before")"
    zygote_call "$CONVEYOR_ZYGOTE" "$d/change" || fail "the call that changes the fork's state failed"
    read -r left < "$d/left" && kill -0 "$left" || fail "the call that changes the fork's state did not leave a running process"
  }
  t_zyg_two() {
    local d=$T/zygoteleak left after
    read -r left < "$d/left" || fail "the case before named no process it left"
    ! kill -0 "$left" 2> /dev/null || fail "the process the case before left in the Zygote ($left, a session of its own) was there when this case started"
    after=$(zygote_call "$CONVEYOR_ZYGOTE" "$d/look" 2>&1) || fail "the look in this case failed: $after"
    [ "$after" = "$(cat "$d/before")" ] || fail "what the case before set in a call was there for this case's: $after, not $(cat "$d/before")"
  }
  ( CASE=zyg_one; run_case ) > "$d/out" 2>&1
  grep -qx 'ok zyg_one' "$d/out" || fail "the case that changes a call's state did not pass: $(cat "$d/out")"
  ( CASE=zyg_two; run_case ) > "$d/out" 2>&1
  grep -qx 'ok zyg_two' "$d/out" || fail "$(cat "$d/out")"
  before=$(cat "$d/before")
  [[ $before == "pp=$zp v= f= set +o noglob trap= "* ]] || fail "a fork of the Zygote $zp did not start clean: $before"
  stdb_rpc "$CONVEYOR_ZYGOTE.stdb" "$d" ask lines cards < /dev/null > /dev/null || fail "the slot's state daemon did not answer after the cases' end calls"
  # A caller told to end passes it on, and ends once its call has. The call writes its pid on a FIFO this case holds.
  mkfifo "$d/p" && exec {f}<> "$d/p" || fail "the FIFO $d/p could not be made"
  printf 'PATH=%q\n%s\n' "$PATH" "echo \$BASHPID > '$d/p'; exec tail -f /dev/null" > "$d/hold"
  zygote_call "$CONVEYOR_ZYGOTE" "$d/hold" & p=$!
  read -r -t 60 -u "$f" left || fail "the call that holds did not start"
  exec {f}<&-
  kill -TERM "$p"; wait "$p"; rc=$?
  [ "$rc" = 143 ] && ! kill -0 "$left" 2> /dev/null || fail "a caller told to end (exit $rc) left its call $left running"
}

# Bug caught: a case told to end (the runner's TERM, as a cancelled run sends it) left what its calls left in its
# slot's Zygote running: its keeper ends the case's processes (case_end), which do not include those the Zygote took
# in, and exited with no end call. The case runs as the runner runs it (run_case), and its worker is told to end:
# only the real keeper's TERM trap shows it.
t_zygotecancel() {
  zyg_case || return 0
  local d=$T/$CASE w f left
  mkdir -p "$d" && mkfifo "$d/at" && exec {f}<> "$d/at" || fail "the FIFO $d/at could not be made"
  zyg_leave "$d/leave" "$d/at"
  t_zyg_held() { zygote_call "$CONVEYOR_ZYGOTE" "$T/zygotecancel/leave" || fail "the call that leaves a process failed"; tail -f /dev/null; }
  ( CASE=zyg_held; run_case ) > "$d/out" 2>&1 & w=$!
  read -r -t 60 -u "$f" left || fail "the case did not reach its call: $(cat "$d/out")"
  exec {f}<&-
  kill -TERM "$w"; wait "$w"
  ! kill -0 "$left" 2> /dev/null || fail "the process a cancelled case left in the Zygote ($left, a session of its own) ran on after its keeper ended: $(cat "$d/out")"
}

# Bug caught: a case's calls in its slot's Zygote took no part in its CPU time (run_case, case_cpu), so the CPU
# seconds the run records of its file (case_times) left out its fx_in and loop calls: the Zygote, not the case's
# keeper, reaps them. The case runs as the runner runs it (run_case), which is what times it.
t_zygotecpu() {
  zyg_case || return 0
  local d=$T/$CASE
  # Some 0.4 s of CPU in the call, well past the keeper's own (some 30 ms), so only the call's CPU passes the 200 ms.
  mkdir -p "$d" && printf 'i=0; while [ $i -lt 400000 ]; do i=$((i + 1)); done\n' > "$d/burn" || fail "the call's file could not be written"
  t_zyg_burn() { zygote_call "$CONVEYOR_ZYGOTE" "$T/zygotecpu/burn" || fail "the call that burns CPU failed"; }
  ( CASE=zyg_burn; run_case ) > "$d/out" 2>&1
  grep -qx 'ok zyg_burn' "$d/out" || fail "the case that burns CPU in the Zygote did not pass: $(cat "$d/out")"
  CASE_CPU=''; case_cpu "$T/zyg_burn.cpu" && [ "$CASE_CPU" -ge 200 ] \
    || fail "run_case did not count the CPU of the case's call in the Zygote: '$CASE_CPU' ms: $(cat "$T/zyg_burn.cpu" 2>&1)"
  # A fifth line other than `zygote <ms>`, or a sixth, makes the file unread, not a time with a line left out.
  local l
  for l in 'zygote 1.5' 'zygote' $'zygote 5\nzygote 5'; do
    head -n 4 "$T/zyg_burn.cpu" > "$d/odd.cpu" && printf '%s\n' "$l" >> "$d/odd.cpu"
    ! case_cpu "$d/odd.cpu" || fail "case_cpu read a file whose fifth line on is '$l' as $CASE_CPU ms"
  done
}
