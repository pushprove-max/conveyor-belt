# SPDX-License-Identifier: Apache-2.0
# One test slot's Zygote (tests/lib.sh zyg_up() starts it, once a run for each slot a case runs on), started as
#   bash -c '. "$0"' <this file> <sock> <owner pid> <ready file> <engine folder> <room>
# in a bash that has loaded the builtins (tools/sh-accel/load.sh, through BASH_ENV), in a process group of its own and
# pinned to the slot's core, as the worker that starts it is. It is sourced, not run as a script: bash then holds no
# descriptor of this file, whose read offset each fork would share. It makes itself the subreaper of what it starts,
# once; starts the slot's state daemon (pylib.state --daemon on <sock>.stdb, its pid in <sock>.stdb.pid); writes 0 to
# <ready file> once it listens
# (anything else: it did not start, and its error output says why); and serves zygote_call on <sock>
# (tools/sh-accel/conveyor_builtins.c) until <owner pid>, the runner, has ended. <room> is room alone: a fork shows its
# caller's command line in the space this shell's own takes.
# Each call runs in a fork, from the line after zygote_serve on: with each variable this shell exported unset, no trap,
# a new $RANDOM and SECONDS, it sources the call's file (ZYG_REQ) and exits with what that returns. A fork is a copy:
# nothing a call sets reaches this shell or the next call.
zy_s=$1 zy_o=$2 zy_r=$3
{ type zygote_serve > /dev/null 2>&1 && subreaper; } \
  || { echo "zygote: the builtins are not loaded, or this shell could not be made the subreaper" >&2; echo 1 > "$zy_r"; exit 1; }
# The daemon's first line says it listens. Its pipe stays open: a daemon that writes to its stdout later is not ended
# by a closed pipe. A fork does not hold it (zygote_call closes each descriptor that is not the caller's).
# It runs in the engine folder: -m puts the folder it runs in first on the path, so a pylib/ elsewhere is never run.
exec {zy_d}< <(cd "$4" && PYTHONPATH="$4" exec python3 -S -m pylib.state --daemon "$zy_s.stdb")
zy_p=$!
# Its pid, for the CPU time of each case (tests/zygcall.sh zyg_ticks).
{ read -r -u "$zy_d" zy_v && [ "$zy_v" = ready ] && echo "$zy_p" > "$zy_s.stdb.pid"; } \
  || { echo "zygote: the state daemon did not start" >&2; echo 1 > "$zy_r"; exit 1; }
zygote_serve "$zy_s" "$zy_o" ZYG_REQ "$zy_p" "$zy_r"; zy_v=$?
[ "$zy_v" = 0 ] || exit "$zy_v"
# A call's fork, from here on.
for zy_v in $(compgen -e); do unset "$zy_v"; done 2> /dev/null
trap - EXIT INT TERM HUP QUIT
SECONDS=0 RANDOM=$BASHPID
unset zy_s zy_o zy_r zy_d zy_p zy_v
# shellcheck disable=SC1090 # the call's file, written by its caller (tests/lib.sh loop() and fx_in())
. "$ZYG_REQ"
exit
