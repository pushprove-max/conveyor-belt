#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the Bash builtins for Linux test runs (tools/sh-accel/): the loader that compiles and enables them,
# load.sh, and the builtins subreaper, stdb_rpc and jq (conveyor_builtins.c). Linux only, with gcc (and, for jq,
# /usr/bin/jq and its libjq.so.1): elsewhere the loader loads nothing, which t_shaccelload checks on any host.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# A replacement listener owned by another uid must get no request, and fallback must still have stdin.
t_shaccelpeer() {
  shaccel_host || return 0
  local d=$T/$CASE
  mkdir -p "$d" || fail "cannot make the socket folder"
  # Give only the client a different effective uid, without changing accounts on the host.
  gcc -shared -fPIC -Wl,--wrap=geteuid -o "$d/client.so" "$SRC/tools/sh-accel/conveyor_builtins.c" -x c - <<'C' || fail "cannot build the test client"
#include <unistd.h>
uid_t __real_geteuid(void);
uid_t __wrap_geteuid(void) { return __real_geteuid() + 1; }
C
  ( cd "$d" && shaccel_env python3 -I -c '
import socket, subprocess, sys
with socket.socket(socket.AF_UNIX) as server:
    server.bind("sock")
    server.listen()
    subprocess.run([sys.argv[1], "-c", """
        enable -f ./client.so stdb_rpc || exit 1
        stdb_rpc sock folder arg
        [ "$?" = 69 ] && read -r line && [ "$line" = left ]
    """], input=b"left\n", timeout=5, check=True)
    server.settimeout(5)
    with server.accept()[0] as peer:
        assert peer.recv(1) == b""
' "$BASH" ) || fail "stdb_rpc sent data, consumed stdin or did not return 69 for a different peer uid"
}

# Bugs caught: the loader fails or loads on a host it cannot load on (not Linux, no gcc, a compile that fails), so a
# test run there stops; it compiles to a file whose name does not carry the arch, the bash version and the C file's
# hash, so a changed C file or another bash loads a stale build; it compiles again on each load, the cost it is there
# to cut; child bash scripts do not get the builtins (BASH_ENV not set), or lose the BASH_ENV file they had, or the
# shell that loads them runs that file a second time.
t_shaccelload() {
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out so sum f left=
  mkdir -p "$d/fail" && printf '#!/bin/sh\necho "gcc: no" >&2; exit 1\n' > "$d/fail/gcc" && chmod +x "$d/fail/gcc" \
    && printf 'echo prev\n' > "$d/prev.sh" || fail "the fixture could not be made"
  # Not Linux: nothing loaded, nothing compiled, no BASH_ENV, status 0.
  out=$(shaccel_env OSTYPE=darwin23 XDG_CACHE_HOME=$d/c bash -c '. "$1"; echo "rc=$? t=$(type -t stdb_rpc) env=${BASH_ENV:-}"' _ "$L" 2>&1)
  [ "$out" = "rc=0 t= env=" ] || fail "sourced with OSTYPE=darwin23, load.sh did not return 0 with nothing loaded: $out"
  [ ! -e "$d/c" ] || fail "sourced with OSTYPE=darwin23, load.sh made the cache folder: $(ls -R "$d/c")"
  shaccel_host || return 0
  # No gcc on PATH: the same.
  out=$(shaccel_env PATH=$d/empty XDG_CACHE_HOME=$d/c "$BASH" -c '. "$1"; echo "rc=$? t=$(type -t stdb_rpc) env=${BASH_ENV:-}"' _ "$L" 2>&1)
  [ "$out" = "rc=0 t= env=" ] || fail "sourced with PATH=$d/empty (no gcc), load.sh did not return 0 with nothing loaded: $out"
  # A compile that fails: 0, nothing loaded, the reason on stderr.
  out=$(shaccel_env PATH=$d/fail:$PATH XDG_CACHE_HOME=$d/c bash -c '. "$1"; echo "rc=$? t=$(type -t stdb_rpc) env=${BASH_ENV:-}"' _ "$L" 2>&1)
  [[ $out == *"could not compile"*"gcc: no"*"rc=0 t= env=" ]] || fail "sourced with a gcc that fails, load.sh did not say why and return 0 with nothing loaded: $out"
  # The build's lock file stays (a lock file removed while another shell waits on it lets two shells compile at once).
  for f in "$d/c/conveyor"/* "$d/c/conveyor"/.[!.]*; do [ ! -e "$f" ] || [[ $f == *.so.lock ]] || left+=" ${f##*/}"; done
  [ -z "$left" ] || fail "a failed compile left a file in the cache:$left"
  # The real compile: the file's name, the builtins here and in a child, BASH_ENV; the old BASH_ENV file runs once in
  # this shell (as it started) and once in the child (through load.sh).
  sum=$(p_sha256 < "$SRC/tools/sh-accel/conveyor_builtins.c") || fail "the C file could not be hashed"
  so=$d/c/conveyor/builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-${sum:0:16}.so
  out=$(shaccel_env BASH_ENV=$d/prev.sh XDG_CACHE_HOME=$d/c bash -c '. "$1"; echo "rc=$? $(type -t subreaper stdb_rpc | tr "\n" " ")env=$BASH_ENV"; bash -c "type -t stdb_rpc"' _ "$L" 2>&1)
  [ "$out" = "prev
rc=0 builtin builtin env=$L
prev
builtin" ] || fail "sourced with BASH_ENV=$d/prev.sh and gcc, load.sh did not load the builtins here and in a child, with prev.sh run once in each: $out"
  [ -f "$so" ] || fail "no build at $so: $(ls "$d/c/conveyor")"
  # Loaded again with the build in the cache: no compile (the gcc that fails is first on PATH), the same file.
  out=$(shaccel_env PATH=$d/fail:$PATH XDG_CACHE_HOME=$d/c bash -c '. "$1"; echo "rc=$? t=$(type -t stdb_rpc) so=$CONVEYOR_SH_ACCEL_SO"' _ "$L" 2>&1)
  [ "$out" = "rc=0 t=builtin so=$so" ] || fail "sourced with $so in the cache and a gcc that fails, load.sh did not load the cached build: $out"
  # Bug caught: a second copy of load.sh (a card's <worktree>.code copy, sourced --cached-only by its guard-dispatch.sh
  # where the checkout's copy is BASH_ENV) kept the first copy as the file to run after, so each child bash ran the two
  # copies one after the other with no end and crashed (exit 139): every guard hook of the card refused its call. The
  # child runs the copy and then prev.sh, the file the first copy kept; prev.sh also runs as this shell starts and
  # again when the copy is sourced here, as it does when one copy is sourced.
  mkdir -p "$d/copy" && cp "$L" "$d/copy/load.sh" || fail "the fixture could not be made"
  out=$(shaccel_env BASH_ENV=$d/prev.sh XDG_CACHE_HOME=$d/c bash -c '. "$1"; . "$2" --cached-only; bash -c "echo \"child \$(type -t stdb_rpc) env=\$BASH_ENV\""; echo "rc=$?"' _ "$L" "$d/copy/load.sh" 2>&1)
  [ "$out" = "prev
prev
prev
child builtin env=$d/copy/load.sh
rc=0" ] || fail "with BASH_ENV=$d/prev.sh, load.sh and then its copy $d/copy/load.sh --cached-only sourced: a child bash did not run the copy and prev.sh once each: $out"
  # A child of another bash: the build CONVEYOR_SH_ACCEL_SO names is that bash's, so this one loads its own.
  mkdir -p "$d/other" && cp "$so" "$d/other/builtins-$HOSTTYPE-bash3.2-0000000000000000.so" || fail "the fixture could not be made"
  out=$(shaccel_env CONVEYOR_SH_ACCEL_SO=$d/other/builtins-$HOSTTYPE-bash3.2-0000000000000000.so XDG_CACHE_HOME=$d/c bash -c '. "$1"; echo "rc=$? so=$CONVEYOR_SH_ACCEL_SO"' _ "$L" 2>&1)
  [ "$out" = "rc=0 so=$so" ] || fail "sourced with CONVEYOR_SH_ACCEL_SO naming a bash 3.2 build, load.sh did not load this bash's own build $so: $out"
}

# A legacy loop's cached-only export must not pin the old builtins after exec.
t_shaccelrestart() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh so old
  so=$(shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; echo "$CONVEYOR_SH_ACCEL_SO"' _ "$L") && [ -f "$so" ] \
    || fail "load.sh did not build the restart fixture"
  old=$d/${so##*/}
  old=${old%-*}-old.so
  mkdir -p "$d" && cp "$so" "$old" || fail "cannot stage the previous build"
  shaccel_env XDG_CACHE_HOME="$d/cache" BASH_ENV="$L" CONVEYOR_SH_ACCEL_LOADER="$L" \
    CONVEYOR_SH_ACCEL_SO="$old" CONVEYOR_SH_ACCEL_CACHED_ONLY=1 CONVEYOR_SH_ACCEL_CMDS=1 bash -c '
      [ "$(type -t stdb_rpc)" = builtin ] && [ "$(type -t flock)" = builtin ] || exit 1
      # Bash can keep the library mapped after enable -d. Check the commands before loading the new build.
      gcc() {
        local name
        for name in jq subreaper stdb_rpc flock rm cat mkdir zygote_serve zygote_call; do
          [ "$(type -t "$name")" != builtin ] || return 1
        done
        command gcc "$@"
      }
      . "$1" --startup
      [ -z "${CONVEYOR_SH_ACCEL_CACHED_ONLY+x}${CONVEYOR_SH_ACCEL_CACHED_BY_LOADER+x}${CONVEYOR_SH_ACCEL_CMDS+x}" ] &&
        [ "$CONVEYOR_SH_ACCEL_SO" = "$2" ] && [ -f "$2" ] && [ "$(type -t stdb_rpc)" = builtin ] || exit 1
      for name in flock rm cat mkdir; do
        [ "$(type -t "$name")" != builtin ] || exit 1
      done
    ' _ "$L" "$d/cache/conveyor/${so##*/}" || fail "startup kept the old build, left test builtins on, or failed to compile and load the current one"
  # A hook must mark its restriction so startup can clear it even without the loader path.
  shaccel_env XDG_CACHE_HOME="$d/cache" bash -c '
    . "$1" --cached-only
    [ "$CONVEYOR_SH_ACCEL_CACHED_BY_LOADER" = 1 ] && [ "$CONVEYOR_SH_ACCEL_CACHED_ONLY" = 1 ] || exit 1
    unset CONVEYOR_SH_ACCEL_LOADER
    . "$1" --startup
    [ -z "${CONVEYOR_SH_ACCEL_CACHED_ONLY+x}${CONVEYOR_SH_ACCEL_CACHED_BY_LOADER+x}" ]
  ' _ "$L" || fail "startup did not recognize the hook restriction"
}

# A cold cache must stay empty for an owner opt-out, a hook, or a legacy loader with an explicit compile ban.
t_shaccelnocompile() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh
  shaccel_env XDG_CACHE_HOME="$d/cache" bash -c '
    . "$1" --cached-only
    [ ! -e "$XDG_CACHE_HOME" ] || exit 1
    export CONVEYOR_SH_ACCEL_CACHED_ONLY=1
    . "$1" --startup
    [ "$CONVEYOR_SH_ACCEL_CACHED_ONLY" = 1 ] && [ ! -e "$XDG_CACHE_HOME" ] || exit 2
    export CONVEYOR_SH_ACCEL_LOADER=$1 CONVEYOR_SH_ACCEL_NO_COMPILE=1
    . "$1" --startup
    [ ! -e "$XDG_CACHE_HOME" ]
  ' _ "$L" || fail "a hook or explicit opt-out allowed a build (step $?)"
}

# Bugs caught: two copies of the loader, as when a test run's BASH_ENV names this checkout's and guard-dispatch.sh runs
# from a card's copy of the engine, source each other in each child bash until it runs out of stack (exit 139, so
# every guarded call of an OpenCode session was refused); or the copy drops the BASH_ENV file the first one kept.
t_shaccelchain() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh C A out
  C=$d/code/conveyor/tools/sh-accel/load.sh
  mkdir -p "${C%/*}" && cp "$L" "$C" && printf 'echo prev\n' > "$d/prev.sh" || fail "the fixture could not be made"
  # Started with BASH_ENV=prev.sh (its first prev), the shell sources this loader, then the copy as guard-dispatch.sh
  # does (what that prints is not read): a child runs prev.sh once and has the builtins.
  out=$(shaccel_env BASH_ENV=$d/prev.sh XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; . "$2" --cached-only > /dev/null; bash -c "type -t stdb_rpc"; echo "rc=$?"' _ "$L" "$C" 2>&1)
  [ "$out" = "$(printf '%s\n' prev prev builtin rc=0)" ] \
    || fail "BASH_ENV=$d/prev.sh, load.sh then its copy $C --cached-only: a child did not run prev.sh once and load the builtins: $out"
  # A copy that kept the other loader as the file to run after (an older load.sh, or the engine of an older card):
  # the child loads the builtins and sources neither loader again.
  out=$(shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; CONVEYOR_SH_ACCEL_NEXT=$1 BASH_ENV=$2 bash -c "type -t stdb_rpc"; echo "rc=$?"' _ "$L" "$C" 2>&1)
  [ "$out" = "$(printf '%s\n' builtin rc=0)" ] \
    || fail "BASH_ENV=$C with CONVEYOR_SH_ACCEL_NEXT=$L: a child did not load the builtins once: $out"
  # Bug caught: a copy of the loader whose path is not */tools/sh-accel/load.sh (so the name checks do not match it) is
  # BASH_ENV when the checkout's loader is sourced: the loader kept the copy as the file to run after, so a child ran
  # the copy, which sourced itself with no end (exit 139). It is passed over as CONVEYOR_SH_ACCEL_LOADER: prev.sh runs
  # as the shell starts, again from the second source, and once in the child. The copy has the C file and portable.sh
  # where it looks for them, so it loads the cached build as the checkout's loader does.
  A=$d/alt/conveyor/tools/sh-accel/copy.sh
  mkdir -p "${A%/*}" "$d/alt/conveyor/lib" && cp "$L" "$A" && cp "${L%/*}/conveyor_builtins.c" "${A%/*}/" \
    && cp "$SRC/lib/portable.sh" "$d/alt/conveyor/lib/" || fail "the fixture could not be made"
  out=$(shaccel_env BASH_ENV=$d/prev.sh XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1" --cached-only; . "$2" --cached-only; bash -c "type -t stdb_rpc"; echo "rc=$?"' _ "$A" "$L" 2>&1)
  [ "$out" = "$(printf '%s\n' prev prev prev builtin rc=0)" ] \
    || fail "BASH_ENV=$d/prev.sh, the copy $A then load.sh, each --cached-only: a child did not run prev.sh once and load the builtins: $out"
}

# Bug caught: two shells that start at once with no build in the cache both compile it (test cases side by side share
# one cache). What must stay true: one gcc run for each build. The other writer is a second load.sh: it is held just
# past its check that the build is not there (its mkdir of the cache folder) while the first is held in gcc, and only
# then is the first let go. FIFOs are the barriers; a step that never comes ends at the file's timeout.
t_shaccelonce() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh a b ra rb
  mkdir -p "$d/bin" && mkfifo "$d/mk" "$d/started" "$d/go" \
    && printf '#!/bin/sh\necho mkdir > "%s"; exec %s "$@"\n' "$d/mk" "$(type -P mkdir)" > "$d/bin/mkdir" \
    && printf '#!/bin/sh\necho gcc >> "%s"\nif [ ! -e "%s" ]; then : > "%s"; echo in > "%s"; read -r _ < "%s"; fi\nexec %s "$@"\n' \
      "$d/calls" "$d/held" "$d/held" "$d/started" "$d/go" "$(command -v gcc)" > "$d/bin/gcc" \
    && chmod +x "$d/bin/mkdir" "$d/bin/gcc" || fail "the fixture could not be made"
  shaccel_env PATH="$d/bin:$PATH" XDG_CACHE_HOME="$d/c" bash -c '. "$1"; type -t stdb_rpc' _ "$L" > "$d/a" 2>&1 & a=$!
  read -r _ < "$d/mk"; read -r _ < "$d/started"
  shaccel_env PATH="$d/bin:$PATH" XDG_CACHE_HOME="$d/c" bash -c '. "$1"; type -t stdb_rpc' _ "$L" > "$d/b" 2>&1 & b=$!
  read -r _ < "$d/mk"; echo go > "$d/go"
  wait "$a"; ra=$?; wait "$b"; rb=$?
  [ "$ra $rb $(cat "$d/a") $(cat "$d/b")" = "0 0 builtin builtin" ] || fail "two load.sh at once did not both load the builtins: $ra $rb; first: $(cat "$d/a"); second: $(cat "$d/b")"
  [ "$(wc -l < "$d/calls")" = 1 ] || fail "two load.sh at once with no build in the cache ran gcc $(wc -l < "$d/calls") times, not once"
}

# Bugs caught: subreaper does not make the shell the child subreaper (PR_SET_CHILD_SUBREAPER), so a process whose
# parent ends goes to init or to a reaper further up, and the shell cannot find and stop it. A subshell starts a sleep
# and ends: once the subshell is waited for, the kernel has given the sleep its new parent, which must be this shell.
t_shaccelsubreaper() {
  shaccel_host || return 0
  local d=$T/$CASE out; mkdir -p "$d" || fail "the fixture could not be made"
  out=$(shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1" || exit 9; subreaper || exit 8; d=$2; shift 2
    ( "$@" > /dev/null 2>&1 & echo $! > "$d/orphan" ); read -r p < "$d/orphan"
    pp=$(awk "/^PPid:/ { print \$2 }" "/proc/$p/status"); kill "$p"; echo "$pp $$"' _ "$SRC/tools/sh-accel/load.sh" "$d" \
    sleep 30 2>&1) # sleep: no wait: the orphan whose new parent is read, killed once read
  [[ $out =~ ^([0-9]+)\ ([0-9]+)$ ]] || fail "the shell that ran subreaper printed no parent and pid: $out"
  [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] || fail "after subreaper, the orphaned sleep's parent is ${BASH_REMATCH[1]}, not the shell ${BASH_REMATCH[2]}"
  out=$(shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; subreaper extra; echo "rc=$?"' _ "$SRC/tools/sh-accel/load.sh" 2>&1)
  [[ $out == *"usage"*"rc=2" ]] || fail "subreaper with an argument did not refuse it with status 2: $out"
}

# The stand-in daemon: on <sock>, it reads the 'F', 'A' and 'D' frames, then stdin ('I', 'E'), and answers by the first arg: a number N
# echoes the folder, the args and stdin to stdout in 1000-byte frames, says stdin's size on stderr and exits N;
# `early` answers and exits 3 before it reads stdin; `noexit` ends with no exit code; `badtype` sends an unknown frame.
# It says `ready` on <ready> (a FIFO) once it listens.
shaccel_daemon() { # <file>
  cat > "$1" << 'EOF'
import socket, struct, sys
path, ready = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX)
s.bind(path)
s.listen(8)
with open(ready, 'w') as f:
    f.write('ready\n')
def readn(c, n):
    b = b''
    while len(b) < n:
        k = c.recv(n - len(b))
        if not k:
            raise EOFError
        b += k
    return b
def recv(c):
    t = readn(c, 1)
    return t, readn(c, struct.unpack('>I', readn(c, 4))[0])
def send(c, t, b):
    c.sendall(t + struct.pack('>I', len(b)) + b)
while True:
    c, _ = s.accept()
    with c:
        folder, args = None, []
        t, p = recv(c)
        while t != b'D':
            if t == b'F':
                folder = p
            elif t == b'A':
                args.append(p)
            else:
                raise ValueError('frame %r before D' % t)
            t, p = recv(c)
        mode = args[0].decode()
        if mode == 'early':
            send(c, b'O', b'early\n')
            send(c, b'X', struct.pack('>I', 3))
            continue
        if mode == 'noexit':
            send(c, b'O', b'partial\n')
            continue
        if mode == 'badtype':
            c.sendall(b'Z' + struct.pack('>I', 0))
            continue
        data = b''
        t, p = recv(c)
        while t != b'E':
            if t != b'I':
                raise ValueError('frame %r in stdin' % t)
            data += p
            t, p = recv(c)
        send(c, b'O', b'folder=' + folder + b'\n')
        for a in args:
            send(c, b'O', b'arg=' + a + b'\n')
        for i in range(0, len(data), 1000):
            send(c, b'O', data[i:i + 1000])
        send(c, b'R', b'stdin %d\n' % len(data))
        send(c, b'X', struct.pack('>I', int(mode)))
EOF
}

# Bugs caught: stdb_rpc loses or changes bytes of stdin, stdout or stderr (NUL bytes, a last newline, a stdin larger
# than one read or one frame), sends stdin in frames of a type other than 'I' (the stand-in refuses them), mixes stderr into stdout, returns another exit code than the daemon's, or passes the folder and args out of
# order or split at spaces; it waits for the end of a stdin that never ends when the daemon has already answered; it
# returns 0, or hangs, when the daemon ends with no exit code or sends a frame it does not know; it returns other than
# 69, says why, or reads stdin when no daemon listens (no socket file, or one a killed daemon left).
t_shaccelrpc() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh pid out hold; mkdir -p "$d" || fail "the fixture could not be made"
  shaccel_daemon "$d/daemon.py" && mkfifo "$d/ready" "$d/never" || fail "the fixture could not be made"
  # A socket file bound and never listened on: what a daemon killed leaves.
  python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$d/stale" || fail "the fixture could not be made"
  python3 -I "$d/daemon.py" "$d/sock" "$d/ready" & pid=$!
  read -r out < "$d/ready"; [ "$out" = ready ] || { kill "$pid"; fail "the stand-in daemon did not start"; }
  # Stdin of 300 000 bytes, each byte value from 0 (NUL) to 255 in turn: over one 64 KiB read and many frames each way.
  # The answers are compared whole as files, so a lost or added last newline fails too.
  # shellcheck disable=SC2059 # the format is the 256 octal escapes made here, used once for each arg
  printf "$(printf '\\%03o' {0..255})%.0s" {1..1172} | head -c 300000 > "$d/in" \
    && { printf 'folder=%s\narg=7\narg=a b\narg=\n' "$d/f d"; cat "$d/in"; } > "$d/want" \
    && printf 'stdin 300000\n' > "$d/want.err" && printf 'folder=%s\narg=0\n' "$d/f" > "$d/want0" && printf 'stdin 0\n' > "$d/want0.err" \
    || fail "the fixture could not be made"
  shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1" && type -t stdb_rpc > /dev/null || exit 99
    stdb_rpc "$2/sock" "$2/f d" 7 "a b" "" < "$2/in" > "$2/out" 2> "$2/err"; echo "big=$?"
    stdb_rpc "$2/sock" "$2/f" 0 < /dev/null > "$2/out0" 2> "$2/err0"; echo "empty=$?"
    stdb_rpc "$2/sock" "$2/f" 255 < /dev/null > /dev/null 2>&1; echo "max=$?"
    exec {hold}<> "$2/never"; stdb_rpc "$2/sock" "$2/f" early <&"$hold"; echo "early=$?"
    stdb_rpc "$2/sock" "$2/f" noexit < /dev/null; echo "noexit=$?"
    stdb_rpc "$2/sock" "$2/f" badtype < /dev/null; echo "badtype=$?"
    printf "left\n" | { stdb_rpc "$2/none" "$2/f" 0; echo "nosock=$?"; read -r x; echo "nosock stdin=$x"; }
    stdb_rpc "$2/stale" "$2/f" 0 < /dev/null; echo "stale=$?"' _ "$L" "$d" > "$d/res" 2>&1
  hold=$?; kill "$pid"; wait "$pid" 2> /dev/null
  [ "$hold" = 0 ] || fail "the shell that ran stdb_rpc exited $hold: $(cat "$d/res")"
  grep -qx 'big=7' "$d/res" && cmp -s "$d/want" "$d/out" && cmp -s "$d/want.err" "$d/err" \
    || fail "stdb_rpc with 300000 bytes of stdin and args 7, 'a b', '': not the daemon's stdout, stderr and exit 7: $(head -c 300 "$d/res"); stderr: $(head -c 300 "$d/err" | od -c | head -3); cmp: $(cmp "$d/want" "$d/out" 2>&1)"
  grep -qx 'empty=0' "$d/res" && cmp -s "$d/want0" "$d/out0" && cmp -s "$d/want0.err" "$d/err0" || fail "stdb_rpc with an empty stdin and arg 0: not the daemon's answer: $(cat "$d/res"); stdout: $(cat "$d/out0"); stderr: $(cat "$d/err0")"
  grep -qx 'max=255' "$d/res" || fail "stdb_rpc with arg 255 did not return 255: $(cat "$d/res")"
  grep -qx 'early' "$d/res" && grep -qx 'early=3' "$d/res" || fail "stdb_rpc with arg early and a stdin that never ends did not return the daemon's 3: $(cat "$d/res")"
  grep -q 'closed the connection before its exit code' "$d/res" && grep -qx 'noexit=1' "$d/res" || fail "stdb_rpc with a daemon that ends with no exit code did not fail with 1: $(cat "$d/res")"
  grep -q 'unknown type 0x5a' "$d/res" && grep -qx 'badtype=1' "$d/res" || fail "stdb_rpc with a daemon frame of type Z did not fail with 1: $(cat "$d/res")"
  # 69 and no stdin read where no daemon listens: the caller (stdbrpc(), lib/records.sh) then runs the module itself.
  ! grep -q 'could not connect' "$d/res" && grep -qx 'nosock=69' "$d/res" && grep -qx 'nosock stdin=left' "$d/res" \
    || fail "stdb_rpc with no socket at $d/none did not return 69 with no message and its stdin unread: $(cat "$d/res")"
  grep -qx 'stale=69' "$d/res" || fail "stdb_rpc on the socket file $d/stale that no daemon listens on (one killed) did not return 69: $(cat "$d/res")"
}

# The calls of t_shacceljq that the builtin runs itself, one a line: the words after `jq`, as bash reads them.
shaccel_jq_cases() {
  cat << 'EOF'
. < in.json
-c . < in.json
-r .c < in.json
-j '.c, .a' < in.json
-S . < unsorted.json
-cS . < unsorted.json
-s -c . < in.json
-sc 'map(.a)' < in.json
-n '1 + 1'
-rn '"a\u0000b"'
-e '.b[1]' < one.json
-e .a < one.json
-e empty < in.json
-e '.b[0], .b[1]' < one.json
-en false
-R . < raw.txt
-Rs . < raw.txt
-Rr . < raw.txt
-Rnc '[inputs]' < raw.txt
-f prog.jq < in.json
-cf prog.jq in.json
--arg x v -n '$x'
--arg x 1 --arg x 2 -n '$x'
--argjson x '{"k":[1]}' -nc '$x'
--slurpfile s in.json -nc '$s'
--rawfile r raw.txt -n '$r'
--slurpfile s bad.json -n '$s'
--rawfile r nofile.txt -n '$r'
--slurpfile s nofile.json --slurpfile s bad.json -n 1
-nc '$ARGS' --args a 'b c'
-nc --arg k v '$ARGS' --args a -- -x
-c -- . in.json
. < bad.json
-c . in.json bad.json
-e . < bad.json
.a.b < in.json
.a.b in.json
'.a |' < in.json
-e '.a |' < in.json
. nofile.json
-n '"bye\n" | halt_error(1)'
-n '{"a":1} | halt_error'
-n halt
-n 'error({"x":1})'
-n 'error(null)'
-n input < empty.json
-c 'debug | stderr | .a' < in.json
-nc '[limit(1; inputs)]' < in.json
EOF
}

# The calls of t_shacceljq that the builtin gives to the jq on PATH: another flag, a flag with a bad or missing
# argument, no filter, a filter that reads the environment, a -f file that is not a regular file. A filter that reads
# the time zone goes there too: t_shacceljqtz checks it. A --slurpfile,
# --rawfile or -f file from a process substitution is read only by the jq that runs the call.
shaccel_jq_delegated() {
  cat << 'EOF'
--tab . < one.json
--indent 1 . < one.json
-C . < one.json
-a -n '"é"'
--raw-output .c < one.json
--jsonargs -nc '$ARGS' 1 '{"a":2}'
--argjson x '{' -n '$x'
--slurpfile s <(echo 1 2) -nc '[$s, $ENV.SHACCEL_X]'
--rawfile r <(echo hi) -nc '[$r, env.SHACCEL_X]'
--slurpfile s <(echo 3) --argjson x '{' -nc '$s'
-nc -f <(echo '[1]')
-n --arg x
-c < one.json
-n '$ENV.SHACCEL_X'
-n 'env.SHACCEL_X'
EOF
}

# Bugs caught: the jq builtin's stdout, stderr or exit code is not the system jq's for a flag it runs (-r -c -n -e -s
# -R -j -S -f, --arg, --argjson, --slurpfile, --rawfile, --args, --), for invalid JSON input, a runtime or compile
# error, a file it cannot open, halt and halt_error, or -e's codes; a filter run a second time, from the cache of
# compiled filters, gives another answer (a halt or an input left from the run before); a filter dropped from the full
# cache breaks a later run; a call with another flag or that reads the environment does not give what the system jq
# gives; -S does not sort keys (unsorted.json's are not sorted); a --slurpfile, --rawfile or -f pipe is read by the
# builtin before it gives the call to the jq on PATH, which then reads it empty. Each call runs in a shell with the builtins and in one without, and the files are compared. The calls the
# builtin runs itself run under `ulimit -u 1`, so a call it gave to /usr/bin/jq instead fails to fork and fails the
# compare (as root the limit does not hold, and the compare then shows only that the answers are the same).
t_shacceljq() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh run list p n c f out
  mkdir -p "$d/o" || fail "the fixture could not be made"
  printf '{"a":1,"b":[true,null],"c":"x\\ty"}\n{"a":2,"b":[false]}\n' > "$d/in.json" \
    && printf '{"a":0,"b":[1,null]}\n' > "$d/one.json" && printf '{"a":1} {' > "$d/bad.json" \
    && printf 'line 1\nline 2\n' > "$d/raw.txt" && printf '.a\n' > "$d/prog.jq" && : > "$d/empty.json" \
    && printf '{"b":{"d":1,"c":[{"z":0,"y":2}]},"a":null}\n' > "$d/unsorted.json" \
    && shaccel_jq_cases > "$d/supported" && shaccel_jq_delegated > "$d/delegated" || fail "the fixture could not be made"
  # $1: r (the system jq), b (the builtin, with no fork allowed) or d (the builtin); $2: the folder; $3: load.sh; $4:
  # the list of calls. With the builtin, each call runs twice: the second run takes the filter from the cache.
  # shellcheck disable=SC2016 # the child shell's script
  run='cd "$2" || exit 9; n=0
    if [ "$1" != r ]; then . "$3"; [ "$(type -t jq)" = builtin ] || exit 8; fi
    if [ "$1" = b ]; then ulimit -u 1 || exit 7; fi
    while IFS= read -r c; do n=$((n + 1))
      eval "jq $c" > "o/$1$4$n" 2> "o/$1$4$n.err"; echo $? > "o/$1$4$n.rc"
      [ "$1" = r ] || { eval "jq $c" > "o/$1$4$n.2" 2> "o/$1$4$n.2.err"; echo $? > "o/$1$4$n.2.rc"; }
    done < "$4"
    if [ "$1" = b ]; then for i in {1..200} {1..200}; do jq -n "$i + 0"; done > o/lru 2>&1; fi'
  for p in "r supported" "r delegated" "b supported" "d delegated"; do
    shaccel_env PATH=/usr/bin:$PATH XDG_CACHE_HOME=$T/shaccel-cache SHACCEL_X=set bash -c "$run" _ "${p% *}" "$d" "$L" "${p#* }" \
      < /dev/null > "$d/o/run-${p/ /}" 2>&1 || fail "the run '$p' exited $?: $(cat "$d/o/run-${p/ /}")"
  done
  for list in supported delegated; do
    [ "$list" = supported ] && p=b || p=d
    n=0
    while IFS= read -r c; do
      n=$((n + 1))
      for f in "" .2; do
        for out in "" .err .rc; do
          cmp -s "$d/o/r$list$n$out" "$d/o/$p$list$n$f$out" \
            || fail "jq $c, run ${f:-.1} with the builtin: its ${out:-.out} is not /usr/bin/jq's: want: $(head -c 400 "$d/o/r$list$n$out"); got: $(head -c 400 "$d/o/$p$list$n$f$out")"
        done
      done
    done < "$d/$list"
  done
  [ "$(cat "$d/o/lru")" = "$(printf '%s\n' {1..200} {1..200})" ] \
    || fail "jq -n '\$i + 0' for i 1 to 200, twice, over the 128 filters the cache keeps: not each i: $(head -c 400 "$d/o/lru")"
}

# Bugs caught: the jq builtin runs in place of a jq shim that a test puts earlier on PATH, by a PATH=... on the call or
# by an exported PATH; the shim does not get the call's own variables (FOO=a), its args or its exit code; with
# /usr/bin first on PATH again, the call does not run in the builtin (under `ulimit -u 1`, a call given to a jq on
# PATH fails to fork; as root the limit does not hold).
t_shacceljqshim() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out
  # stub: the jq a test puts earlier on PATH; it says that it ran, with FOO and its args
  mkdir -p "$d/shim" && printf '#!/bin/sh\necho "shim FOO=$FOO $*"; exit 3\n' > "$d/shim/jq" && chmod +x "$d/shim/jq" \
    || fail "the fixture could not be made"
  out=$(shaccel_env PATH=/usr/bin:$PATH XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; [ "$(type -t jq)" = builtin ] || exit 9
    FOO=a PATH=$2:$PATH jq -n 1; echo "rc=$?"
    export PATH=$2:$PATH; jq -cn "[1]"; echo "rc=$?"
    ulimit -u 1; PATH=/usr/bin:$PATH jq -cn "[2]"; echo "rc=$?"' _ "$L" "$d/shim" 2>&1)
  [ "$out" = "shim FOO=a -n 1
rc=3
shim FOO= -cn [1]
rc=3
[2]
rc=0" ] || fail "with the builtin loaded: FOO=a PATH=$d/shim:\$PATH jq -n 1, then jq -cn [1] after export PATH=$d/shim:\$PATH, then PATH=/usr/bin:\$PATH jq -cn [2] under ulimit -u 1: not the shim twice (its FOO, args and exit 3), then the builtin: $out"
}

# Bugs caught: the jq builtin compiles a filter again on each call (no cache), or drops the oldest filter, not the
# least recently used one, from the full cache of 128. The log of CONVEYOR_SH_ACCEL_JQ_LOG names each compile and drop.
t_shacceljqcache() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out want
  mkdir -p "$d" || fail "the fixture could not be made"
  out=$(shaccel_env PATH=/usr/bin:$PATH XDG_CACHE_HOME=$T/shaccel-cache CONVEYOR_SH_ACCEL_JQ_LOG="$d/log" bash -c '. "$1"
    [ "$(type -t jq)" = builtin ] || exit 9
    for i in {1..128}; do jq -n "$i + 0"; done; jq -n "1 + 0"; jq -n null; jq -n "1 + 0"; jq -n "2 + 0"' _ "$L" 2>&1) \
    || fail "the run exited $?: $out"
  want=$(printf 'compile %s + 0\n' {1..128}; printf '%s\n' 'compile null' 'drop 2 + 0' 'compile 2 + 0' 'drop 3 + 0')
  [ "$(cat "$d/log")" = "$want" ] && [ "$out" = "$(printf '%s\n' {1..128} 1 null 1 2)" ] \
    || fail "jq -n '\$i + 0' for i 1 to 128, then '1 + 0', null, '1 + 0', '2 + 0': not one compile each and the least recently used dropped: log: $(tail -n 6 "$d/log"); out: $(tail -n 5 <<< "$out")"
}

# Bug caught: the jq builtin runs in the shell's own process, where glibc reads TZ once, so a local-time filter
# (strflocaltime, localtime) run after a shell with no TZ exports one answered in this machine's zone, not the one a
# jq process sees: `conveyor.sh pr merge --time Asia/Tokyo` gave GitHub's reset time in this machine's zone
# (ghresetsay(), which exports TZ in a subshell so). The first call reads the machine's zone; its answer is not kept.
t_shacceljqtz() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local out L=$SRC/tools/sh-accel/load.sh
  # shellcheck disable=SC2016 # the child shell's script
  out=$(shaccel_env -u TZ PATH=/usr/bin:$PATH XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"
    [ "$(type -t jq)" = builtin ] || exit 9
    jq -nr "0 | strflocaltime(\"%H\")" > /dev/null
    echo "$(export TZ=Asia/Tokyo; jq -nr "0 | strflocaltime(\"%H\")") $(export TZ=Etc/GMT+5; jq -n "0 | localtime | .[3]") $(export TZ=Etc/GMT-7; jq -n "0 | localtime | .[3]")"' _ "$L" 2>&1) \
    || fail "the run exited $?: $out"
  # localtime runs in two zones 12 hours apart (hours 19 and 7): a localtime that answers in this machine's zone
  # gives one hour twice, so it fails on every host, also one in UTC-5, where one zone alone would pass.
  [ "$out" = '09 19 7' ] \
    || fail "with no TZ, then export TZ=Asia/Tokyo (jq -nr '0 | strflocaltime(\"%H\")'), TZ=Etc/GMT+5 and TZ=Etc/GMT-7 (jq -n '0 | localtime | .[3]') in subshells: want 09 19 7; got: $out"
}

# Bug caught: a filter that stops before the end of a named input file (first(inputs)) leaves the file open in the
# shell, one more open file each call. A run that reads to the end must not close a file twice.
t_shacceljqclose() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out
  mkdir -p "$d" && printf '{"a":1}\n{"a":2}\n' > "$d/two.json" || fail "the fixture could not be made"
  out=$(shaccel_env PATH=/usr/bin:$PATH XDG_CACHE_HOME=$T/shaccel-cache CONVEYOR_SH_ACCEL_JQ_LOG="$d/log" bash -c '. "$1"
    [ "$(type -t jq)" = builtin ] || exit 9
    jq -nc "first(inputs)" "$2" "$2"; jq -nc "[inputs]" "$2"
    for f in /proc/$$/fd/*; do [ ! "$f" -ef "$2" ] || echo "open: $f"; done' _ "$L" "$d/two.json" 2>&1)
  [ "$out" = '{"a":1}
[{"a":1},{"a":2}]' ] && [ "$(wc -l < "$d/log")" = 2 ] \
    || fail "with the builtin: jq -nc 'first(inputs)' with $d/two.json named twice, then jq -nc '[inputs]' on it: not both results, run in the builtin (log: $(cat "$d/log" 2>&1)), with the file closed after: $out"
}

# Bug caught (issue 2184): the jq builtin writes its output a line a write, through the shell's line-buffered stdout,
# where jq writes it once at its end: in `jq -r .body f | grep -qx 'a line'` under pipefail, grep ends at its line and
# the next line's write fails, so a check fails now and then (heals.test.sh t_healsfollowup did). A debug line, which
# goes to stderr at once, shows it: it comes before all of jq's output, not after the first line. The shell's own
# output before and after the call keeps its place.
t_shacceljqbuffer() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out want
  mkdir -p "$d" || fail "the fixture could not be made"
  want=$({ printf p; /usr/bin/jq -rn '"a", ("x" | debug | empty), "b"'; echo e; } 2>&1)
  out=$(shaccel_env PATH=/usr/bin:$PATH XDG_CACHE_HOME=$T/shaccel-cache CONVEYOR_SH_ACCEL_JQ_LOG="$d/log" bash -c '. "$1"
    [ "$(type -t jq)" = builtin ] || exit 9
    printf p; jq -rn "\"a\", (\"x\" | debug | empty), \"b\""; echo e' _ "$L" 2>&1)
  [ "$want" = 'p["DEBUG:","x"]
a
b
e' ] && [ "$out" = "$want" ] && [ "$(wc -l < "$d/log")" = 1 ] \
    || fail "with the builtin, after printf p: jq -rn '\"a\", (\"x\" | debug | empty), \"b\"', then echo e, stdout and stderr in one: not the system jq's order ($want), run in the builtin (log: $(cat "$d/log" 2>&1)): $out"
}

# Bug caught: on a host where libjq.so.1 does not open, load.sh fails, says so, or leaves out the other builtins,
# here or in a child bash; or jq stays a builtin that cannot run. An empty libjq.so.1 first on LD_LIBRARY_PATH is
# one that dlopen cannot open.
t_shacceljqnolib() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out
  mkdir -p "$d/lib" && : > "$d/lib/libjq.so.1" || fail "the fixture could not be made"
  out=$(shaccel_env LD_LIBRARY_PATH=$d/lib XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; echo "rc=$? $(type -t subreaper stdb_rpc jq | tr "\n" ,)"
    bash -c "type -t stdb_rpc jq | tr \"\n\" ,"' _ "$L" 2>&1)
  [ "$out" = "rc=0 builtin,builtin,file,
builtin,file," ] || fail "sourced with an empty libjq.so.1 first on LD_LIBRARY_PATH, load.sh did not load subreaper and stdb_rpc with no message and leave jq to PATH, here and in a child bash: $out"
}

# Bug caught (zygote.test.sh t_zygoteloop, red only in a full test run): a shell that comes with a build already loaded
# (CONVEYOR_SH_ACCEL_SO) and a BASH_ENV that is not this loader (a relative path, or a card's copy of the engine that
# is gone) sources load.sh, which enables the build but keeps that BASH_ENV: a bash it starts from another folder
# loads no builtins, so fx_in's `bash -c "type -t stdb_rpc"` found none. The child must have them, and BASH_ENV must
# be this loader's full path.
t_shaccelinherit() {
  shaccel_host || return 0
  local d=$T/$CASE L=$SRC/tools/sh-accel/load.sh out so env
  so=$(shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash -c '. "$1"; echo "$CONVEYOR_SH_ACCEL_SO"' _ "$L") && [ -f "$so" ] \
    || fail "load.sh did not build or name the builtins: $so"
  for env in conveyor/tools/sh-accel/load.sh "$d/gone.code/conveyor/tools/sh-accel/load.sh"; do
    out=$(shaccel_env BASH_ENV=$env CONVEYOR_SH_ACCEL_LOADER=$env CONVEYOR_SH_ACCEL_SO=$so XDG_CACHE_HOME=$d/none \
      bash -c '. "$1"; cd / && bash -c "type -t stdb_rpc"; echo "rc=$? env=$BASH_ENV"' _ "$L" 2> /dev/null)
    [ "$out" = "$(printf '%s\n' builtin "rc=0 env=$L")" ] \
      || fail "BASH_ENV=$env CONVEYOR_SH_ACCEL_SO=$so, then load.sh sourced: a child bash in / did not load the builtins through $L: $out"
  done
}

# Bug caught (self-heals h4a46c98ba3cc): runaccel() called bare load.sh --startup even inside a test loop, unsetting
# CONVEYOR_SH_ACCEL_CMDS and unloading flock, rm, cat and mkdir; live loops without CONVEYOR_TEST_CASE_ID must still clear them.
t_shacceltestloop() {
  shaccel_host || return 0
  setup '[]'
  fx_in '
    CONVEYOR_TEST_CASE_ID=test-case-1
    . "$HERE/tools/sh-accel/load.sh" --test-cmds
    runaccel
    [ "${CONVEYOR_SH_ACCEL_CMDS:-}" = 1 ] && [ "$(type -t flock)" = builtin ] && [ "$(type -t rm)" = builtin ] && [ "$(type -t cat)" = builtin ] && [ "$(type -t mkdir)" = builtin ] || exit 1
    unset CONVEYOR_TEST_CASE_ID
    runaccel
    [ -z "${CONVEYOR_SH_ACCEL_CMDS+x}" ] && [ "$(type -t flock)" != builtin ] && [ "$(type -t rm)" != builtin ] && [ "$(type -t cat)" != builtin ] && [ "$(type -t mkdir)" != builtin ] || exit 2
    CONVEYOR_TEST_CASE_ID=test-case-2
    runaccel
    [ -z "${CONVEYOR_SH_ACCEL_CMDS+x}" ] && [ "$(type -t flock)" != builtin ] || exit 3'
  [ "$RC" = 0 ] || fail "runaccel did not preserve test builtins for test loops or clear them for live loops (rc=$RC): $(cat "$T/$CASE/run.out")"
}
