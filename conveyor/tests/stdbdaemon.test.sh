#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the state database's daemon (state.py --daemon), asked through stdb() (lib/records.sh) and the stdb_rpc
# builtin (tools/sh-accel/). Its end-to-end case runs on Linux with gcc alone, where the builtin builds.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# The calls a run of the engine makes of stdb(), in the state folder $3 (the builtins' loader $1, the engine folder $2):
# each answer, then its exit. Each state.py started is logged to $3.calls.
# shellcheck disable=SC2016 # the script is run by bash -c, with its own args
STDBD_CALLS='. "$1"; [ "$(type -t stdb_rpc)" = builtin ] || exit 99
  HERE=$2 STATE=$3/cards.jsonl
  eval "$(sed -n "/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p; /^declare -A ASKED_K/p; /^stdb() {/,/^}/p" "$2/lib/records.sh"; sed -n "/^p_filekey() {/p" "$2/lib/portable.sh")"
  python3() { echo "python3 $*" >> "${STATE%/*}.calls"; command python3 "$@"; }
  c() { printf "{\"card\":\"%s\",\"issue\":%d,\"step\":\"%s\",\"time\":\"2026-03-01T00:0%d:00Z\"}\n" "$@"; }
  c c3 3 picked 3 | stdb append cards; echo "append=$?"
  stdb append cards < /dev/null; echo "empty append=$?"
  c c1 1 picked 0 | stdb append retried sync; echo "append sync=$?"
  stdb ask lines cards; echo "ask one=$?"
  stdb ask card c1 -- last c2 -- ended c2 -- tested c1 -- pushes -- tail cards 2 -- issue cards 1 -- since cards 0 x; echo "ask many=$?"
  grep -v "\"c1\"" "$STATE" > "$3/rest"; stdb rewrite cards < "$3/rest"; echo "rewrite=$?"
  stdb ask -o "$3/o" lines cards -- lines retried; echo "ask -o=$?"; cat "$3/o"
  c c4 4 picked 4 >> "$STATE"; stdb ask lines cards; echo "a line added by hand=$?"
  stdb keep cards 2 1; echo "keep=$?"
  stdb ask lines cards -- lines declined; echo "kept=$?"
  stdb sync "$STATE"; echo "sync=$?"
  printf "c9\nc8\n" > "$3/next"
  { stdb ask tail cards 1; stdb ask -o "$3/o2" lines cards; stdb keep cards 9 9; read -r x; echo "stdin left=$x"; } < "$3/next"
  stdb ask nosuch; echo "no question=$?"'

# Bugs caught: the daemon answers an append, a rewrite, a keep or a question otherwise than state.py run on its own
# (stdout, stderr or exit: an error sent to stdout), or leaves other bytes in the .jsonl files, which stay the truth; it
# misses a line added to a file by hand since its last call; stdb() sends the daemon its caller's stdin on a call
# other than append or rewrite (control resume's list of cards to retry, read line by line); stdb() does not ask the daemon when CONVEYOR_STDB_SOCK is set (a python3 is
# started, or a state.db is written), or asks it with CONVEYOR_STDB_DIRECT set; the daemon writes an -o file given as a
# relative path (the caller's working folder, which it has not) or takes frames out of order; a call whose answer is
# not read yet holds the folder's lock, so the next call of that folder waits on it.
t_stdbdaemon() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh pid out m
  mkdir -p "$d/direct" "$d/daemon" "$d/big" && mkfifo "$d/ready" || fail "the fixture could not be made"
  printf '%s\n' '{"card":"c1","issue":1,"step":"picked","time":"2026-03-01T00:00:00Z"}' \
    '{"card":"c2","issue":2,"step":"picked","time":"2026-03-01T00:01:00Z"}' \
    '{"card":"c1","issue":1,"step":"test","time":"2026-03-01T00:02:00Z"}' \
    '{"card":"c1","issue":1,"step":"push","time":"2026-03-01T00:03:00Z","sec":4,"head":"a1"}' \
    '{"card":"c2","issue":2,"step":"blocked","time":"2026-03-01T00:04:00Z","reason":"build: failed"}' > "$d/direct/cards.jsonl"
  cp "$d/direct/cards.jsonl" "$d/daemon/cards.jsonl"
  # Over the socket's and the pipe's buffers, so the answer's send waits on its reader.
  awk 'BEGIN { for (i = 1; i <= 20000; i++) printf "{\"card\":\"c%05d\",\"issue\":%d,\"step\":\"picked\",\"time\":\"2026-03-01T00:00:00Z\"}\n", i, i }' > "$d/big/cards.jsonl"
  PYTHONPATH="$SRC" python3 -S -m pylib.state --daemon "$d/sock" > "$d/ready" 2> "$d/daemon.err" & pid=$!
  read -r out < "$d/ready"; [ "$out" = ready ] || { kill "$pid"; fail "the daemon did not start: $(cat "$d/daemon.err")"; }
  # Both with the socket named: CONVEYOR_STDB_DIRECT=1 alone keeps the direct run off the daemon.
  for m in direct daemon; do
    shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" CONVEYOR_STDB_DIRECT="$([ "$m" = daemon ] || echo 1)" \
      bash -c "$STDBD_CALLS" _ "$L" "$SRC" "$d/$m" > "$d/$m.out" 2> "$d/$m.stderr"
    echo "$m=$?" >> "$d/rc"
  done
  # Through the daemon alone: a relative -o file; one call's answer left unread while another call of its folder asks.
  # shellcheck disable=SC2016 # the script is run by bash -c, with its own args
  shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" bash -c '. "$1"; s=$2/sock; cd "$2/daemon" || exit 1
    stdb_rpc "$s" "$2/daemon" ask -o rel lines cards 2> "$2/rel.err"; echo "relative=$? $([ -e rel ] && echo written)"
    exec 3< <(stdb_rpc "$s" "$2/big" ask lines cards); read -r -u 3 _
    echo "second=$(timeout "$3" bash -c ". \"\$1\"; stdb_rpc \"\$2\" \"\$3\" ask ended c00001" _ "$1" "$s" "$2/big" 2>&1)"
    echo "first=$(cat <&3 | wc -l)"' _ "$L" "$d" "$(loadlimit 10)" > "$d/only.out" 2>&1
  # A frame out of order: an arg before the folder.
  python3 -I -c 'import socket, struct, sys
c = socket.socket(socket.AF_UNIX); c.connect(sys.argv[1]); c.sendall(b"A" + struct.pack(">I", 3) + b"ask")
b = b""
while (x := c.recv(65536)): b += x
sys.stdout.write(repr(b))' "$d/sock" > "$d/order.out" 2>&1
  kill "$pid"; wait "$pid" 2> /dev/null
  [ "$(cat "$d/rc")" = $'direct=0\ndaemon=0' ] || fail "the calls did not run in both folders: $(cat "$d/rc" "$d/direct.out" "$d/daemon.out" | head -c 600)"
  cmp -s "$d/direct.out" "$d/daemon.out" || fail "the daemon's answers differ from state.py's own: $(diff "$d/direct.out" "$d/daemon.out" | head -n 8)"
  cmp -s "$d/direct.stderr" "$d/daemon.stderr" || fail "the daemon's stderr differs from state.py's own: $(diff "$d/direct.stderr" "$d/daemon.stderr" | head -n 8)"
  grep -qx 'no question=2' "$d/daemon.out" && grep -q 'not a question: nosuch' "$d/daemon.stderr" && ! grep -q 'not a question' "$d/daemon.out" \
    && grep -qx 'kept=0' "$d/daemon.out" && grep -qx 'stdin left=c9' "$d/daemon.out" \
    || fail "the calls did not give the answers they are there to compare (the error on stderr alone; a question, an -o question and a keep leave the caller's stdin unread): $(head -c 600 "$d/daemon.out"; head -c 300 "$d/daemon.stderr")"
  for m in cards.jsonl retried.jsonl o; do
    cmp -s "$d/direct/$m" "$d/daemon/$m" || fail "$m holds other bytes after the daemon's calls than after state.py's own: $(diff "$d/direct/$m" "$d/daemon/$m" | head -n 6)"
  done
  [ ! -e "$d/daemon.calls" ] && [ ! -e "$d/daemon/state.db" ] || fail "stdb() with CONVEYOR_STDB_SOCK set started a state.py, or the daemon wrote a state.db: $(cat "$d/daemon.calls" 2>/dev/null; ls "$d/daemon")"
  [ -s "$d/direct.calls" ] && [ -e "$d/direct/state.db" ] || fail "stdb() with CONVEYOR_STDB_DIRECT=1 did not run state.py itself, with its state.db on disk: $(ls "$d/direct")"
  grep -q 'not an absolute path outside /dev and /proc: rel' "$d/rel.err" && grep -qx 'relative=2 ' "$d/only.out" \
    || fail "the daemon, asked for the -o file rel, did not refuse it with 2 on stderr and write nothing: $(head -c 400 "$d/only.out"; head -c 300 "$d/rel.err")"
  grep -qx 'second=false' "$d/only.out" && grep -qx 'first=19999' "$d/only.out" \
    || fail "a call of the big folder waited on a call whose 20000 lines were not read yet, or that answer was cut: $(head -c 400 "$d/only.out")"
  grep -q "got the frame b'A' where the state folder belongs" "$d/order.out" && grep -q 'X\\x00\\x00\\x00\\x04\\x00\\x00\\x00\\x02' "$d/order.out" \
    || fail "the daemon, sent an arg before the folder, did not refuse it with 2: $(head -c 400 "$d/order.out")"
  grep -q Traceback "$d/daemon.err" && fail "the daemon wrote a traceback: $(head -c 600 "$d/daemon.err")"
  return 0
}

# control() (lib/control.sh) of a core action, its record in the folder $3 (the builtins' loader $1, the engine
# folder $2), with its reads of GitHub and its side effects stubbed: once as CONVEYOR_STDB_SOCK has it, once with
# CONVEYOR_STDB_DIRECT=1. Each python3 started is logged to $3.calls.
# shellcheck disable=SC2016 # the script is run by bash -c, with its own args
STDBD_CONTROL='. "$1"; [ "$(type -t stdb_rpc)" = builtin ] || exit 99
  HERE=$2 CODE=$2 STATE=$3/cards.jsonl CONTROL=$3/control.json HOLDLOG=$3/holds-dropped.jsonl
  eval "$(sed -n "/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p" "$2/lib/records.sh")"; eval "$(grep "^CAP0=" "$2/lib/paths.sh")"
  . "$2/lib/control.sh" || exit 98
  names() { :; }; openissues() { echo "[]"; }; endedrecs() { :; }; turncards() { :; }; movedlocked() { :; }; blockclear() { :; }
  wakeloop() { :; }; signinback() { :; }; splitunnote() { :; }; stdb() { :; }
  CALLS=$3.calls; python3() { echo "python3 $*" >> "$CALLS"; command python3 "$@"; }
  control guard 40 > /dev/null; echo "daemon=$? guard=$(jq .guard "$CONTROL") started=$(cat "$CALLS" 2> /dev/null | grep -c pylib.control)"
  CONVEYOR_STDB_DIRECT=1 control guard 41 > /dev/null; echo "direct=$? guard=$(jq .guard "$CONTROL") started=$(grep -c pylib.control "$CALLS")"'

# Bugs caught: control() starts a python3 for a core action (control guard) while CONVEYOR_STDB_SOCK names a live
# daemon, in place of asking that daemon's module control through stdb_rpc -m; or asks the daemon with
# CONVEYOR_STDB_DIRECT set; or the daemon's change is not the one written to control.json.
t_stdbdaemonctl() {
  shaccel_host || return 0
  local d=$T/$CASE pid out
  mkdir -p "$d/s" && mkfifo "$d/ready" || fail "the fixture could not be made"
  PYTHONPATH="$SRC" python3 -S -m pylib.state --daemon "$d/sock" > "$d/ready" 2> "$d/daemon.err" & pid=$!
  read -r out < "$d/ready"; [ "$out" = ready ] || { kill "$pid"; fail "the daemon did not start: $(cat "$d/daemon.err")"; }
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" bash -c "$STDBD_CONTROL" _ "$SRC/tools/sh-accel/load.sh" "$SRC" "$d/s" 2>&1)
  kill "$pid"; wait "$pid" 2> /dev/null
  [ "$out" = $'daemon=0 guard=40 started=0\ndirect=0 guard=41 started=1' ] \
    || fail "control guard 40 with CONVEYOR_STDB_SOCK set to a live daemon, then control guard 41 with CONVEYOR_STDB_DIRECT=1: not 40 written by the daemon with no python3 started, then 41 by one python3: $out; $(cat "$d/s.calls" 2> /dev/null | head -c 300); $(head -c 300 "$d/daemon.err")"
}

# Bugs caught: with CONVEYOR_STDB_SOCK naming a socket file no daemon listens on (a daemon killed leaves it), control
# guard (ctlrun()), stdb() and pyview() fail as stdb_rpc cannot connect, in place of running their module in a python3
# of their own (stdbrpc(), lib/records.sh); or that run loses the caller's stdin (an append's lines, a view's card
# lines) or gives pylib.views the folder it takes only from the daemon; claimpy() (lib/claim.sh) fails the same way
# (it calls stdb_rpc, not stdbrpc()), or does not run pylib.claim.__main__, control's way, in its python3.
t_stdbdaemongone() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out rc line
  line='{"card":"c1","issue":5,"step":"build","time":"2026-11-01T06:00:00Z","repo":"r","model":"m","usage":{"output":1.50}}'
  mkdir -p "$d/s" "$d/st" "$d/v" && printf '%s\n' "$line" > "$d/lines" || fail "the fixture could not be made"
  python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$d/sock" || fail "the stale socket could not be made"
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" bash -c "$STDBD_CONTROL" _ "$L" "$SRC" "$d/s" 2>&1)
  [ "$out" = $'daemon=0 guard=40 started=1\ndirect=0 guard=41 started=2' ] \
    || fail "control guard 40 with CONVEYOR_STDB_SOCK set to $d/sock, a socket file no daemon listens on: not 40 written by a python3 of its own, then 41 with CONVEYOR_STDB_DIRECT=1: $out"
  shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" bash -c "$STDBD_CALLS" _ "$L" "$SRC" "$d/st" > "$d/st.out" 2> "$d/st.err"; rc=$?
  [ "$rc" = 0 ] && grep -qx 'append=0' "$d/st.out" && grep -qx 'ask one=0' "$d/st.out" && grep -q '"card":"c3"' "$d/st.out" \
    && grep -qx 'stdin left=c9' "$d/st.out" && [ -s "$d/st.calls" ] && ! grep -q 'could not connect' "$d/st.err" \
    || fail "stdb() with CONVEYOR_STDB_SOCK set to $d/sock, a socket file no daemon listens on: the append of c3 and the questions did not run in a state.py of its own (exit $rc): $(head -c 400 "$d/st.out"); $(head -c 300 "$d/st.err")"
  # shellcheck disable=SC2016 # the script is run by bash -c, with its own args
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" bash -c '. "$1"; HERE=$2 STATE=$3/v/cards.jsonl
    eval "$(sed -n "/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p; /^pyview() {/,/^}/p" "$2/lib/records.sh")"
    pyview steps < "$3/lines"; echo "rc=$?"' _ "$L" "$SRC" "$d" 2>&1)
  [ "$out" = "$(PYTHONPATH="$SRC" python3 -S -m pylib.views steps < "$d/lines")"$'\nrc=0' ] \
    || fail "pyview steps with CONVEYOR_STDB_SOCK set to $d/sock, a socket file no daemon listens on: not the view pylib.views gives on its own, with exit 0: $out"
  # claimpy() (lib/claim.sh) asks stdb_rpc's caller stdbrpc(), not stdb_rpc itself: else the landing claim's merge
  # checks fail while a dead daemon's socket stays. inconflicts gives 0 for a worktree that stages nothing past its
  # tree, 1 for one that stages a.txt outside the conflict list: both answers, so neither is the exit of a failed call.
  git init -q "$d/w" && git -C "$d/w" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base \
    && echo a > "$d/w/a.txt" || fail "the claim fixture could not be made"
  # shellcheck disable=SC2016 # the script is run by bash -c, with its own args
  out=$(shaccel_env XDG_CACHE_HOME="$T/shaccel-cache" CONVEYOR_STDB_SOCK="$d/sock" bash -c '. "$1"; CODE=$2 w=$3/w
    eval "$(sed -n "/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p" "$2/lib/records.sh"; sed -n "/^claimpy() {/,/^}/p" "$2/lib/claim.sh")"
    t=$(git -C "$w" write-tree); claimpy inconflicts "$w" "$t" ""; echo "same=$?"
    git -C "$w" add a.txt; claimpy inconflicts "$w" "$t" b.txt; echo "outside=$?"' _ "$L" "$SRC" "$d" 2>&1)
  [ "$out" = $'same=0\noutside=1' ] \
    || fail "claimpy inconflicts with CONVEYOR_STDB_SOCK set to $d/sock, a socket file no daemon listens on: not same=0 then outside=1 from pylib.claim run in a python3 of its own: $out"
}

# Bugs caught: the daemon's databases in memory grow past 32 state folders (a long run serves a new folder for each
# test case), drop the folder used most lately instead of the one used least lately, or drop one a request is using.
t_stdbdaemonlru() {
  local out
  out=$(python3 -S -c 'import sys; sys.path.insert(0, sys.argv[1]); from pylib import state
for i in range(33):
    state.memory("/f%d" % i)
print(len(state.MEMS), "/f0" in state.MEMS, "/f32" in state.MEMS)
state.memory("/f1", 1)
for i in range(33, 70):
    state.memory("/f%d" % i)
state.memory("/f2")
print(len(state.MEMS), "/f1" in state.MEMS, list(state.MEMS)[-1])' "$SRC" 2>&1)
  [ "$out" = $'32 False True\n32 True /f2' ] \
    || fail "33 folders, then /f1 in use and 37 more, then /f2 again: not 32 kept, /f0 dropped, /f1 kept, /f2 last: $out"
}

# Bugs caught: connect() with CONVEYOR_STDB_MEM=1 opens a new database in memory on each call (each request then loads
# every file again, and a commit is lost), or keeps a dropped folder's database open, or hands it out again.
t_stdbdaemonreuse() {
  local out
  out=$(CONVEYOR_STDB_MEM=1 python3 -S -c 'import sys; sys.path.insert(0, sys.argv[1]); from pylib import state
db = state.connect("/m")
db.execute("INSERT INTO files VALUES (?, 1, ?)", ("x", "s"))
again = state.connect("/m")
print(again is db, again.execute("SELECT count(*) FROM files").fetchone()[0])
for i in range(32):
    state.connect("/g%d" % i)
try:
    db.execute("SELECT 1")
    print("open")
except state.sqlite3.ProgrammingError:
    print("closed")
new = state.connect("/m")
print(new is db, new.execute("SELECT count(*) FROM files").fetchone()[0])' "$SRC" 2>&1)
  [ "$out" = $'True 1\nclosed\nFalse 0' ] \
    || fail "/m connected twice, then 32 other folders, then /m again: not the same database with its row, then closed, then a new empty one: $out"
}
